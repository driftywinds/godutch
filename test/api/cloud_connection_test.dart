import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:godutch/api/cloud_connection.dart';
import 'package:godutch/api/session_secrets.dart';
import 'package:godutch/api/spliit_client.dart';
import 'package:godutch/models/account.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/error_log.dart';

/// A keystore that fails, as some phones' do.
class BrokenStorage implements FlutterSecureStorage {
  const BrokenStorage();

  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('keystore');
}

const _cookie = {'better-auth.session_token': 'tok'};
const _me = CloudAccount(id: 'me', name: 'Ken', email: 'ken@example.test');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  Future<void> signIn() => CloudConnection(
          baseUrl: 'https://example.test', account: _me, cookies: _cookie)
      .save();

  group('a session that ended stays ended', () {
    test('a background check saving late does not sign back in', () async {
      await signIn();
      final app = await CloudConnection.load();
      final background = await CloudConnection.load();
      expect(background.hasSession, isTrue);

      await app.clearSession();
      await background.save();

      final next = await CloudConnection.load();
      expect(next.hasSession, isFalse);
      expect(next.account, isNull);
    });

    test('nor does the answer to a request made before signing out', () async {
      await signIn();
      final connection = await CloudConnection.load();
      final client = SpliitClient(
        baseUrl: connection.baseUrl,
        connection: connection,
        httpClient: MockClient((_) async {
          // Signed out while this was on its way.
          await connection.clearSession();
          return http.Response(jsonEncode({'user': _me.toJson()}), 200, headers: {
            'set-cookie': 'better-auth.session_token=rotated; Path=/; HttpOnly',
          });
        }),
      );

      expect(await client.restoreSession(), isNull);
      expect(connection.hasSession, isFalse);
      expect((await CloudConnection.load()).hasSession, isFalse);
    });

    test('ended by the server: whose it was is kept, to sign in again', () async {
      await signIn();
      final connection = await CloudConnection.load();
      await connection.expireSession();

      final next = await CloudConnection.load();
      expect(next.hasSession, isFalse);
      expect(next.account?.id, 'me');
      expect(next.isExpired, isTrue);
    });

    test('signing in again after it works, and is kept', () async {
      await signIn();
      final connection = await CloudConnection.load();
      await connection.clearSession();
      connection.absorb(http.Response('', 200,
          headers: {'set-cookie': 'better-auth.session_token=new; Path=/'}));
      await connection.save();
      expect((await CloudConnection.load()).cookieHeader,
          'better-auth.session_token=new');
    });
  });

  test('a server that is down is not a session that ended', () async {
    await signIn();
    final connection = await CloudConnection.load();
    final client = SpliitClient(
      baseUrl: connection.baseUrl,
      connection: connection,
      httpClient: MockClient((_) async => http.Response('down', 503)),
    );
    await expectLater(client.restoreSession(), throwsA(isA<CloudAuthException>()));
    expect(connection.hasSession, isTrue);
  });

  test('a session goes only to the server that issued it', () async {
    await signIn();
    final connection = await CloudConnection.load();
    await connection.setBaseUrl('https://other.test');
    expect(connection.hasSession, isFalse);
    expect(connection.account, isNull);
  });

  group('the Keystore or Keychain', () {
    const secrets = SecureSessionSecrets();

    setUp(() => FlutterSecureStorage.setMockInitialValues({}));

    test('a session from an older version is moved there, off the plain file',
        () async {
      await signIn();
      var prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(PrefsSessionSecrets.key), isNotNull);

      expect((await CloudConnection.load(secrets: secrets)).hasSession, isTrue);
      prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(PrefsSessionSecrets.key), isNull);
      expect([for (final key in prefs.getKeys()) '${prefs.get(key)}'].join(),
          isNot(contains('tok')));
      // And read back from there.
      expect((await CloudConnection.load(secrets: secrets)).cookieHeader,
          'better-auth.session_token=tok');
    });

    test('signing out empties it', () async {
      await signIn();
      await (await CloudConnection.load(secrets: secrets)).clearSession();
      expect(await const FlutterSecureStorage().readAll(), isEmpty);
      expect((await CloudConnection.load(secrets: secrets)).hasSession, isFalse);
    });

    test("an uninstalled app's session, which iOS keeps, is not picked up",
        () async {
      FlutterSecureStorage.setMockInitialValues(
          {'cloud_session_cookies': jsonEncode(_cookie)});
      expect((await CloudConnection.load(secrets: secrets)).hasSession, isFalse);
    });

    test('one that fails leaves the user signed in', () async {
      const broken = SecureSessionSecrets(storage: BrokenStorage());
      expectUnexpectedError<StateError>('Saving the session securely', times: 2);

      await signIn();
      expect((await CloudConnection.load(secrets: broken)).hasSession, isTrue);
      expect((await CloudConnection.load(secrets: broken)).hasSession, isTrue);
    });
  });

  group('plain http', () {
    test('only to a server on the local network', () {
      for (final local in [
        'http://localhost:3000',
        'http://192.168.1.20:3000',
        'http://10.0.2.2',
        'http://172.20.0.5',
        'http://100.101.102.103',
        'http://nas',
        'http://nas.local',
        'http://[fd00::1]:3000',
      ]) {
        expect(normalizeBaseUrl(local), isNotNull, reason: local);
      }
      for (final remote in [
        'http://spliit.example.com',
        'http://8.8.8.8',
        'http://172.32.0.1',
        'http://192.168.1.20.evil.test',
        'http://[2001:db8::1]',
      ]) {
        expect(normalizeBaseUrl(remote), isNull, reason: remote);
        expect(isInsecureServerUrl(remote), isTrue, reason: remote);
      }
      expect(normalizeBaseUrl('spliit.example.com'), 'https://spliit.example.com');
    });
  });
}
