/// The Trade screen's bearer: a pasted `bearer` wins; otherwise the test key logs in through
/// `POST /api/v1/user/authorize` in wallet-signature mode, and the token is kept in memory until it expires.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:pointycastle/export.dart' show SHA256Digest;
import 'package:wirex_mobile_sdk/wirex_mobile_sdk.dart' show WirexTradeTokenProvider;

import 'diag_log.dart';
import 'live_config.dart';
import 'test_signer.dart';

/// Why there is no bearer. Its message names fields and statuses, never a value.
class KeyLoginException implements Exception {
  const KeyLoginException(this.message);
  final String message;

  @override
  String toString() => message;
}

/// The login message the BaaS API checks, character for character.
String loginMessage({required String owner, required String companyId, required String chainId, required int nonce}) =>
    'I, owner of account $owner confirm that I request access token for company $companyId on chain $chainId at $nonce';

/// The one login the Trade and Crypto screens share, so the key signs in once for both.
final KeyLogin exampleLogin = KeyLogin();

/// The Config screen's values a bearer comes from, taken at one moment.
class LoginSnapshot {
  const LoginSnapshot({
    required this.bearer,
    required this.ownerKey,
    required this.companyId,
    required this.chainId,
    required this.baasApiUrl,
  });

  factory LoginSnapshot.of(LiveConfig config) => LoginSnapshot(
        bearer: config.credential('bearer'),
        ownerKey: config.credential('ownerKey'),
        companyId: config.credential('companyId'),
        chainId: config.credential('chainId'),
        baasApiUrl: config.credential('baasApiUrl'),
      );

  final String bearer;
  final String ownerKey;
  final String companyId;
  final String chainId;
  final String baasApiUrl;

  /// What a surface's key adds for this snapshot: the company, the host and the bearer its token provider keeps, the
  /// bearer as a short hash.
  String get binding => '$companyId|${baasApiUrl.trim()}|${bearerFingerprint(bearer)}';
}

/// A short hash of the bearer, so a key tells two bearers apart without holding either.
String bearerFingerprint(String bearer) {
  if (bearer.isEmpty) return '';
  final Uint8List digest = SHA256Digest().process(Uint8List.fromList(utf8.encode(bearer)));
  return digest.take(8).map((int byte) => byte.toRadixString(16).padLeft(2, '0')).join();
}

/// One `WirexTrade`'s or `WirexCrypto`'s bearer source: the login for the Config values it was built with. A call that
/// still runs after a Config change keeps them, so it never sends the new config's bearer to the old one's host.
class BoundTokenProvider implements WirexTradeTokenProvider {
  const BoundTokenProvider(this.login, this.snapshot);

  final KeyLogin login;
  final LoginSnapshot snapshot;

  @override
  Future<String> accessToken() => login.accessTokenFor(snapshot);
}

/// Answers the bearer the Trade and Crypto screens send: for one [LoginSnapshot], or from [LiveConfig] as it stands.
class KeyLogin implements WirexTradeTokenProvider {
  KeyLogin({http.Client? client, DateTime Function()? clock})
      : _client = client ?? http.Client(),
        _clock = clock ?? DateTime.now;

  final http.Client _client;
  final DateTime Function() _clock;

  /// The tokens held now, by login scope: a surface of one config never evicts the token of another that still runs.
  final Map<String, ({String token, int expiresAt})> _tokens = <String, ({String token, int expiresAt})>{};

  /// The logins running now, by scope: a second caller for the same scope waits for the running one. The login is
  /// rate-limited and each nonce is single-use, so two screens asking at once must not log in twice.
  final Map<String, Future<String>> _inFlight = <String, Future<String>>{};

  /// How long a login may take before it fails, so a server that never answers frees the screens.
  static const Duration timeout = Duration(seconds: 30);

  /// Drops the cached logins, so the next call logs in again.
  void reset() => _tokens.clear();

  /// The bearer the Config screen gives now, for a call outside the SDK surfaces.
  @override
  Future<String> accessToken() => accessTokenFor(LoginSnapshot.of(LiveConfig.instance));

  /// The bearer of one snapshot of the Config screen.
  Future<String> accessTokenFor(LoginSnapshot snapshot) async {
    final String pasted = snapshot.bearer;
    if (pasted.isNotEmpty) return pasted;

    final String key = snapshot.ownerKey;
    final String companyId = snapshot.companyId;
    final String chainId = snapshot.chainId;
    // The host comes from the Config screen only: the example names no host of its own.
    final String base = snapshot.baasApiUrl.trim().replaceAll(RegExp(r'/+$'), '');
    final List<String> missing = <String>[
      if (key.isEmpty) 'ownerKey',
      if (companyId.isEmpty) 'companyId',
      if (chainId.isEmpty) 'chainId',
      if (base.isEmpty) 'baasApiUrl',
    ];
    if (missing.isNotEmpty) throw KeyLoginException('no bearer: paste one, or set ${missing.join(', ')}');
    // SECURITY: the signed login and the token go to this host, so it must be https.
    if (!base.startsWith('https://')) throw const KeyLoginException('baasApiUrl must be https');

    final TestSigner signer;
    try {
      signer = TestSigner.fromHex(key);
    } on FormatException catch (error) {
      throw KeyLoginException(error.message);
    }

    final int nowSeconds = _clock().millisecondsSinceEpoch ~/ 1000;
    final String scope = '${signer.address}|$companyId|$chainId|$base';
    final ({String token, int expiresAt})? cached = _tokens[scope];
    if (cached != null && nowSeconds < cached.expiresAt - 30) return cached.token;

    final Future<String>? running = _inFlight[scope];
    if (running != null) return running;
    final Future<String> login = _login(signer, companyId, chainId, base, scope, nowSeconds);
    _inFlight[scope] = login;
    try {
      return await login;
    } finally {
      if (identical(_inFlight[scope], login)) _inFlight.remove(scope);
    }
  }

  Future<String> _login(TestSigner signer, String companyId, String chainId, String base, String scope, int nowSeconds) async {
    final String signature = hexOf(signer.signPersonalMessage(
        loginMessage(owner: signer.address, companyId: companyId, chainId: chainId, nonce: nowSeconds)));
    final http.Response response;
    try {
      response = await _client.post(
        Uri.parse('$base/api/v1/user/authorize'),
        headers: <String, String>{
          'Content-Type': 'application/json',
          'X-Company-Id': companyId,
          'X-Chain-Id': chainId,
        },
        body: jsonEncode(<String, Object>{
          'owner_address': signer.address,
          'message_signature': signature,
          'nonce': nowSeconds,
        }),
      ).timeout(timeout);
    } on TimeoutException {
      DiagLog.instance.err('key login: no answer in ${timeout.inSeconds} s');
      throw KeyLoginException('login failed: no answer in ${timeout.inSeconds} s');
    } on Exception catch (error) {
      DiagLog.instance.err('key login: ${error.runtimeType}');
      throw KeyLoginException('login failed: ${error.runtimeType}');
    }
    if (response.statusCode != 200) {
      final String reason = _errorReason(response.body);
      DiagLog.instance.err('key login: HTTP ${response.statusCode} $reason');
      throw KeyLoginException('login refused: HTTP ${response.statusCode} $reason'.trim());
    }
    final Object? body = _decode(response.body);
    final Object? token = body is Map<String, Object?> ? body['access_token'] : null;
    final Object? expiresAt = body is Map<String, Object?> ? body['expires_at'] : null;
    if (token is! String || token.isEmpty) throw const KeyLoginException('login answered no access_token');
    final int expires = expiresAt is int ? expiresAt : nowSeconds;
    _tokens[scope] = (token: token, expiresAt: expires);
    DiagLog.instance.app('key login ok: token ${token.length} chars, ${expires - nowSeconds}s');
    return token;
  }

  static Object? _decode(String text) {
    try {
      return jsonDecode(text);
    } on FormatException {
      return null;
    }
  }

  /// The route's `error_reason` and its first `error_details` key: names, never values.
  static String _errorReason(String text) {
    final Object? body = _decode(text);
    if (body is! Map<String, Object?>) return '';
    final Object? reason = body['error_reason'];
    final Object? details = body['error_details'];
    final Object? first = details is List && details.isNotEmpty ? details.first : null;
    final Object? key = first is Map ? first['key'] : null;
    return <String>[if (reason is String) reason, if (key is String) key].join(' ');
  }
}
