import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../services/error_reporting.dart';

/// Where the session cookies are kept: whoever has them is signed in as the
/// account, so on a phone that's the Keystore or Keychain, not a plain
/// preferences file.
abstract class SessionSecrets {
  Future<String?> read(SharedPreferences prefs);
  Future<void> write(SharedPreferences prefs, String value);
  Future<void> delete(SharedPreferences prefs);
}

/// The preferences file, where older versions of the app kept the cookies:
/// what tests use, and what [SecureSessionSecrets] falls back to.
class PrefsSessionSecrets implements SessionSecrets {
  const PrefsSessionSecrets();

  static const key = 'cloud_session_cookies';

  @override
  Future<String?> read(SharedPreferences prefs) async => prefs.getString(key);

  @override
  Future<void> write(SharedPreferences prefs, String value) =>
      prefs.setString(key, value);

  @override
  Future<void> delete(SharedPreferences prefs) => prefs.remove(key);
}

/// The Android Keystore or iOS Keychain. A phone whose keystore fails keeps
/// the cookies in the preferences instead: signed in, as it was before this
/// existed, rather than signed out at every launch.
///
/// A copy in the preferences is always the newer one: it's either an older
/// version's, not moved yet, or written because the keystore failed.
class SecureSessionSecrets implements SessionSecrets {
  const SecureSessionSecrets({
    this.storage = const FlutterSecureStorage(
      // A read that fails once must not delete the session: the fallback
      // handles a keystore that stays broken.
      aOptions: AndroidOptions(resetOnError: false),
      // Readable by a background check after the first unlock, and never
      // carried to another phone by a backup.
      iOptions: IOSOptions(accessibility: KeychainAccessibility.first_unlock_this_device),
    ),
    this.fallback = const PrefsSessionSecrets(),
  });

  final FlutterSecureStorage storage;
  final SessionSecrets fallback;

  static const _key = 'cloud_session_cookies';

  /// Set while the secure store holds this install's session. The iOS
  /// Keychain outlives the app: without this a reinstall would find the
  /// old install's session in it.
  static const markerKey = 'cloud_session_secured';

  @override
  Future<String?> read(SharedPreferences prefs) async {
    final plain = await fallback.read(prefs);
    if (plain != null && plain.isNotEmpty) {
      await write(prefs, plain);
      return plain;
    }
    if (prefs.getBool(markerKey) != true) return null;
    try {
      return await storage.read(key: _key);
    } catch (e, st) {
      ErrorReporter.instance.report(e, st, operation: 'Reading the saved session');
      return null;
    }
  }

  @override
  Future<void> write(SharedPreferences prefs, String value) async {
    try {
      await storage.write(key: _key, value: value);
      // Only once it can be read back is the plain copy removed.
      if (await storage.read(key: _key) == value) {
        await prefs.setBool(markerKey, true);
        await fallback.delete(prefs);
        return;
      }
    } catch (e, st) {
      ErrorReporter.instance.report(e, st, operation: 'Saving the session securely');
    }
    await fallback.write(prefs, value);
  }

  @override
  Future<void> delete(SharedPreferences prefs) async {
    await fallback.delete(prefs);
    await prefs.remove(markerKey);
    try {
      await storage.delete(key: _key);
    } catch (e, st) {
      ErrorReporter.instance.report(e, st, operation: 'Deleting the saved session');
    }
  }
}
