/// The Crypto screen's one `WirexCrypto`, built from the config and rebuilt, the old one disposed, when
/// the environment, the chain or the key's address changes.
library;

import 'package:wirex_mobile_sdk/wirex_mobile_sdk.dart';

import 'diag_log.dart';
import 'key_login.dart';
import 'live_config.dart';
import 'trade_identity.dart';
import 'trade_session.dart';

typedef CryptoFactory = Future<WirexCrypto> Function({
  required bool testMode,
  required String chainId,
  required WirexCryptoTokenProvider tokenProvider,
  required WirexCryptoSigner signer,
});

Future<WirexCrypto> _createCrypto({
  required bool testMode,
  required String chainId,
  required WirexCryptoTokenProvider tokenProvider,
  required WirexCryptoSigner signer,
}) =>
    WirexCrypto.create(testMode: testMode, chainId: chainId, tokenProvider: tokenProvider, signer: signer);

class CryptoSession {
  CryptoSession({KeyLogin? login, CryptoFactory? create})
      : login = login ?? exampleLogin,
        _create = create ?? _createCrypto;

  final KeyLogin login;
  final CryptoFactory _create;
  WirexCrypto? _crypto;
  String _key = '';
  bool _testMode = true;

  /// The environment the instance [current] answered was built for. The caps read it, not the Config, which can
  /// change while a call runs.
  String get environment => _testMode ? 'test' : 'production';

  /// The instance for the config as it stands, rebuilt when its key changed. Call it only between calls.
  Future<WirexCrypto> current() async {
    final LiveConfig config = LiveConfig.instance;
    final (:WirexTradeSigner signer, :TradeIdentity identity) = TradeSession.identityOrThrow(config);
    final String chainId = identity.chainId;
    final LoginSnapshot snapshot = LoginSnapshot.of(config);
    // The company, the host and the bearer the token provider keeps are part of the key, as for the trade.
    final String key = '${TradeSession.keyFor(testMode: config.isTestMode, chainId: chainId, address: '${signer.address}|${identity.readOnly ? 'read-only' : 'key'}')}'
        '|${snapshot.binding}';
    final WirexCrypto? existing = _crypto;
    if (existing != null && key == _key) return existing;
    _crypto = null;
    _key = '';
    if (existing != null) await existing.dispose();
    final WirexCrypto crypto = await _create(
      testMode: config.isTestMode,
      chainId: chainId,
      tokenProvider: BoundTokenProvider(login, snapshot),
      signer: signer,
    );
    _crypto = crypto;
    _key = key;
    _testMode = config.isTestMode;
    DiagLog.instance.sdk('crypto created (testMode=${config.isTestMode}, chainId ${chainId.length} chars)');
    return crypto;
  }

  Future<void> dispose() async {
    final WirexCrypto? crypto = _crypto;
    _crypto = null;
    _key = '';
    await crypto?.dispose();
  }
}
