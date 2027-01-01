import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../models/account.dart';
import 'session_secrets.dart';

/// The app's one Spliit Cloud instance, its Better Auth session cookies,
/// and the account those cookies belong to.
///
/// Spliit Cloud is account-bound: every group belongs to the account, not
/// to a URL. The old per-group `serverUrl` therefore becomes this one
/// instance address, and every request carries this cookie jar instead of
/// the old unauthenticated public group URL.
class CloudConnection {
  /// The public instance's API origin. The web app lives on
  /// `spliit.cloud`, but its API (tRPC and Better Auth) is served from
  /// `api.spliit.cloud`; invite links stay on the web origin.
  static const defaultBaseUrl = 'https://api.spliit.cloud';

  static const _keyBaseUrl = 'cloud_base_url';
  static const _keyAccount = 'cloud_session_account';
  static const _keyEpoch = 'cloud_session_epoch';

  /// The connection the current app session uses. Set by [load] before any
  /// screen is shown; tests construct their own.
  static CloudConnection? current;

  String baseUrl;

  /// Who is signed in. Kept when the server ends the session
  /// ([expireSession]), so their groups stay on screen until they sign in
  /// again or sign out.
  CloudAccount? account;

  final Map<String, String> _cookies;
  final SessionSecrets _secrets;

  CloudConnection({
    required this.baseUrl,
    this.account,
    Map<String, String>? cookies,
    SessionSecrets secrets = const PrefsSessionSecrets(),
    int epoch = 0,
  })  : _cookies = {...?cookies},
        _secrets = secrets,
        _epoch = epoch;

  bool get hasSession => _cookies.isNotEmpty;

  /// Signed in, until the server said the session is over.
  bool get isExpired => account != null && !hasSession;

  /// The user just signed out (or changed the server): nothing may be saved
  /// for the account any more, whatever is still on screen or on its way.
  bool get isSignedOut => _signedOut;
  bool _signedOut = false;

  /// Called when the server refuses a request for want of a session: the
  /// app root checks whether it's really over.
  void Function()? onUnauthorized;

  /// Which session this is, counted up each time one ends. The background
  /// check has its own [CloudConnection], and requests may be in flight
  /// when the user signs out: an answer to an older session's request must
  /// not bring that session back.
  int get epoch => _epoch;
  int _epoch;

  String? get cookieHeader {
    if (_cookies.isEmpty) return null;
    return _cookies.entries.map((e) => '${e.key}=${e.value}').join('; ');
  }

  /// Loads the persisted instance and session. Safe to call before any
  /// network request; a missing cookie simply means "signed out".
  static Future<CloudConnection> load(
      {SessionSecrets secrets = const PrefsSessionSecrets()}) async {
    final prefs = await SharedPreferences.getInstance();
    final rawBase = prefs.getString(_keyBaseUrl);
    // An address saved before plain http was limited to the local network
    // is kept: falling back to the default would send this session's
    // cookies to another server.
    final base = _parseBaseUrl(rawBase ?? defaultBaseUrl) ?? defaultBaseUrl;
    final epoch = prefs.getInt(_keyEpoch) ?? 0;
    Map<String, String> cookies = const {};
    final rawCookies = await secrets.read(prefs);
    if (rawCookies != null && rawCookies.isNotEmpty) {
      try {
        final decoded = jsonDecode(rawCookies) as Map<String, dynamic>;
        // Written by something that hadn't noticed its session had ended.
        final stale = (decoded[_epochEntry] as int? ?? epoch) != epoch;
        cookies = {
          if (!stale)
            for (final entry in decoded.entries)
              if (entry.value is String) entry.key: entry.value as String,
        };
      } catch (_) {
        // A corrupt cookie blob is a signed-out session, not a crash.
      }
    }
    CloudAccount? account;
    final rawAccount = prefs.getString(_keyAccount);
    if (rawAccount != null && rawAccount.isNotEmpty) {
      try {
        account = CloudAccount.fromJson(
            jsonDecode(rawAccount) as Map<String, dynamic>);
      } catch (_) {
        account = null;
      }
    }
    final connection = CloudConnection(
      baseUrl: base,
      account: account,
      cookies: cookies,
      secrets: secrets,
      epoch: epoch,
    );
    current = connection;
    return connection;
  }

  /// The session's number, stored beside its cookies.
  static const _epochEntry = 'epoch';

  Future<void> _tail = Future.value();

  /// One write at a time: an older state must not land after a newer one.
  Future<T> _exclusive<T>(Future<T> Function() action) {
    final result = _tail.then((_) => action());
    _tail = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  /// Stores the instance, the cookies and the account, unless this session
  /// has ended meanwhile, here or in another isolate.
  Future<void> save() {
    final epoch = _epoch;
    return _exclusive(() async {
      final prefs = await SharedPreferences.getInstance();
      // The other isolate's writes: preferences are cached per isolate.
      await prefs.reload();
      if (epoch != _epoch || (prefs.getInt(_keyEpoch) ?? 0) != epoch) return;
      await _write(prefs);
    });
  }

  Future<void> _write(SharedPreferences prefs) async {
    await prefs.setString(_keyBaseUrl, baseUrl);
    if (_cookies.isEmpty) {
      await _secrets.delete(prefs);
    } else {
      await _secrets.write(prefs, jsonEncode({..._cookies, _epochEntry: _epoch}));
    }
    final account = this.account;
    if (account == null) {
      await prefs.remove(_keyAccount);
    } else {
      await prefs.setString(_keyAccount, jsonEncode(account.toJson()));
    }
  }

  /// Forgets the cookies and starts a new [epoch], so nothing still holding
  /// the old session can store it again.
  Future<void> _endSession({required bool keepAccount}) {
    _cookies.clear();
    if (!keepAccount) {
      account = null;
      _signedOut = true;
    }
    _epoch++;
    return _exclusive(() async {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      final stored = prefs.getInt(_keyEpoch) ?? 0;
      if (_epoch <= stored) _epoch = stored + 1;
      await prefs.setInt(_keyEpoch, _epoch);
      await _write(prefs);
    });
  }

  Future<void> setBaseUrl(String value) async {
    final normalized = normalizeBaseUrl(value);
    if (normalized == null || normalized == baseUrl) return;
    baseUrl = normalized;
    // A session belongs to the instance that issued it.
    await _endSession(keepAccount: false);
  }

  /// Signed out: the session and whose it was are forgotten.
  Future<void> clearSession() => _endSession(keepAccount: false);

  /// The server ended the session. Whose it was is kept: their groups, and
  /// expenses not sent yet, are still on this phone ([isExpired]).
  Future<void> expireSession() => _endSession(keepAccount: true);

  /// Consumes every Better Auth cookie a response set. Session reads slide
  /// the expiry and rotate the token, so this must run on every response.
  /// Returns whether the jar changed -- the caller persists it, because a
  /// rotation that only lives in memory is lost on the next launch.
  bool absorb(http.Response response) {
    final raw = response.headers['set-cookie'] ??
        response.headers['Set-Cookie'] ??
        '';
    if (raw.isEmpty) return false;
    var changed = false;
    final pattern =
        RegExp(r'((?:__Secure-)?better-auth\.[A-Za-z0-9_.-]+)=([^;,\s]*)');
    for (final match in pattern.allMatches(raw)) {
      final name = match.group(1)!;
      final value = match.group(2)!;
      if (value.isEmpty) {
        changed = _cookies.remove(name) != null || changed;
      } else if (_cookies[name] != value) {
        _cookies[name] = value;
        _signedOut = false;
        changed = true;
      }
    }
    return changed;
  }

  /// The browser origin Better Auth expects. The public API is on
  /// `api.spliit.cloud` while the web app (and its trusted origin) is
  /// `spliit.cloud`; a self-hosted instance serves both from one host.
  String get origin {
    final uri = Uri.parse(baseUrl);
    final host = uri.host == 'api.spliit.cloud' ? 'spliit.cloud' : uri.host;
    return Uri(
      scheme: uri.scheme,
      host: host,
      port: uri.hasPort ? uri.port : null,
    ).toString();
  }
}

/// `spliit.example.com` or `https://example.com/spliit/` -> a base URL with
/// a scheme and no trailing slash. Null when it has no usable host, or is
/// plain http to anywhere but the local network ([isInsecureServerUrl]):
/// the session cookie and the password would cross the internet readable.
String? normalizeBaseUrl(String input) =>
    isInsecureServerUrl(input) ? null : _parseBaseUrl(input);

/// A usable address, but plain http to a server on the internet.
bool isInsecureServerUrl(String input) {
  final parsed = _parseBaseUrl(input);
  if (parsed == null) return false;
  final uri = Uri.parse(parsed);
  return uri.scheme == 'http' && !isLocalHost(uri.host);
}

/// Whether [host] is this device or one on a private network, where a
/// self-hosted server often has no certificate.
bool isLocalHost(String host) {
  final name = host.toLowerCase();
  if (name == 'localhost' ||
      name.endsWith('.localhost') ||
      name.endsWith('.local') ||
      name.endsWith('.lan') ||
      name.endsWith('.home.arpa') ||
      name.endsWith('.internal')) {
    return true;
  }
  if (name.contains(':')) {
    // IPv6: loopback, unique local (fc00::/7) and link-local (fe80::/10).
    return name == '::1' || RegExp(r'^(f[cd][0-9a-f]{2}|fe[89ab][0-9a-f]):').hasMatch(name);
  }
  final parts = name.split('.');
  final octets = [for (final part in parts) int.tryParse(part)];
  if (octets.length != 4 || octets.any((o) => o == null || o < 0 || o > 255)) {
    // A bare name ("nas") only resolves on the local network.
    return parts.length == 1;
  }
  final (a, b) = (octets[0]!, octets[1]!);
  return a == 10 ||
      a == 127 ||
      (a == 172 && b >= 16 && b <= 31) ||
      (a == 192 && b == 168) ||
      (a == 169 && b == 254) ||
      // Carrier-grade NAT, which Tailscale addresses its devices in.
      (a == 100 && b >= 64 && b <= 127);
}

String? _parseBaseUrl(String input) {
  final value = input.trim();
  if (value.isEmpty) return null;
  var uri = Uri.tryParse(value);
  if (uri == null || uri.host.isEmpty) {
    uri = Uri.tryParse('https://$value');
  }
  if (uri == null || uri.host.isEmpty) return null;
  if (uri.scheme != 'http' && uri.scheme != 'https') return null;
  // The public web app and its API live on different hosts; entering the
  // name people know should work.
  if (uri.host == 'spliit.cloud') {
    return 'https://api.spliit.cloud';
  }
  final path = uri.pathSegments.where((s) => s.isNotEmpty).toList();
  return Uri(
    scheme: uri.scheme,
    host: uri.host,
    port: uri.hasPort ? uri.port : null,
    pathSegments: path,
  ).toString();
}
