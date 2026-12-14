/// The Trade screen's one `WirexTrade`, built from the config and rebuilt, the old one disposed, when
/// the environment, the chain, the signer, the company, the host or the bearer changes. Its token provider keeps the
/// Config values it was built with. With a pasted bearer and no key it reads only.
library;

import 'package:wirex_mobile_sdk/wirex_mobile_sdk.dart';

import 'diag_log.dart';
import 'key_login.dart';
import 'live_config.dart';
import 'trade_identity.dart';

export 'trade_identity.dart' show ExampleTradeSigner;

/// Why there is no `WirexTrade`: a config field is missing or wrong. Names fields, never values.
class TradeUnavailable implements Exception {
  const TradeUnavailable(this.message);
  final String message;

  @override
  String toString() => message;
}

typedef TradeFactory = Future<WirexTrade> Function({
  required bool testMode,
  required String chainId,
  required WirexTradeTokenProvider tokenProvider,
  required WirexTradeSigner signer,
});

Future<WirexTrade> _createTrade({
  required bool testMode,
  required String chainId,
  required WirexTradeTokenProvider tokenProvider,
  required WirexTradeSigner signer,
}) =>
    WirexTrade.create(testMode: testMode, chainId: chainId, tokenProvider: tokenProvider, signer: signer);

class TradeSession {
  TradeSession({KeyLogin? login, TradeFactory? create})
      : login = login ?? exampleLogin,
        _create = create ?? _createTrade;

  final KeyLogin login;
  final TradeFactory _create;
  WirexTrade? _trade;
  String _key = '';
  bool _testMode = true;
  String _chainId = '';
  LoginSnapshot? _snapshot;

  /// The environment the trade [current] answered was built for. The caps read it, not the Config, which can
  /// change while a call runs.
  String get environment => _testMode ? 'test' : 'production';

  /// The chain the trade [current] answered was built for, which the caps read too.
  String get chainId => _chainId;

  /// The Config values the trade's bearer comes from. The market reads use them as well.
  LoginSnapshot get snapshot => _snapshot ?? LoginSnapshot.of(LiveConfig.instance);

  /// The key a `WirexTrade` is built for: test mode, chain and the signer's address.
  static String keyFor({required bool testMode, required String chainId, required String address}) =>
      '$testMode|$chainId|$address';

  /// What a screen's shown results belong to: the engine's key, and the company, the host and the bearer its token
  /// provider keeps. A screen clears what it shows, and drops what a running call answers, when this changes.
  static String resultsScopeOf(LiveConfig config) => '${scopeOf(config)}|${LoginSnapshot.of(config).binding}';

  /// The key [current] would build for, or `''` when the Config names no signer or chain. Builds nothing.
  static String scopeOf(LiveConfig config) {
    try {
      final (:WirexTradeSigner signer, :TradeIdentity identity) = identityOrThrow(config);
      return keyFor(
          testMode: config.isTestMode,
          chainId: identity.chainId,
          address: '${signer.address}|${identity.readOnly ? 'read-only' : 'key'}');
    } on TradeUnavailable {
      return '';
    }
  }

  /// The Config screen's signer and chain, or why there is none. Names fields, never values.
  static ({WirexTradeSigner signer, TradeIdentity identity}) identityOrThrow(LiveConfig config) {
    final TradeIdentity identity = TradeIdentity.from(config.credential);
    final WirexTradeSigner? signer = identity.signer;
    final String? problem = identity.problem;
    if (signer == null && problem != null && problem != 'ownerKey or a bearer') throw TradeUnavailable(problem);
    final List<String> missing = <String>[if (signer == null) 'ownerKey or a bearer', if (identity.chainId.isEmpty) 'chainId'];
    if (missing.isNotEmpty) throw TradeUnavailable('set ${missing.join(', ')} on the Config screen');
    return (signer: signer!, identity: identity);
  }

  /// The last [current] or [dispose]; the next one starts after it, so two callers never build two trades.
  Future<void> _turn = Future<void>.value();

  /// Runs [step] after the steps before it. A failed step fails only its own caller.
  Future<T> _inTurn<T>(Future<T> Function() step) {
    final Future<T> next = _turn.then((_) => step());
    _turn = next.then<void>((_) {}, onError: (Object _) {});
    return next;
  }

  /// The trade for the config as it stands, rebuilt when its key changed. Calls run one after another. A rebuild
  /// disposes the old trade, so call it only while no call uses that trade.
  Future<WirexTrade> current() => _inTurn(_current);

  Future<WirexTrade> _current() async {
    final LiveConfig config = LiveConfig.instance;
    final (:WirexTradeSigner signer, :TradeIdentity identity) = identityOrThrow(config);
    final String chainId = identity.chainId;
    // Everything the trade is built from is read once, before the await below: a Config change during the dispose
    // cannot mix one environment's host with another's bearer.
    final bool testMode = config.isTestMode;
    final LoginSnapshot snapshot = LoginSnapshot.of(config);
    final String key = '${keyFor(testMode: testMode, chainId: chainId, address: '${signer.address}|${identity.readOnly ? 'read-only' : 'key'}')}'
        '|${snapshot.binding}';
    final WirexTrade? existing = _trade;
    if (existing != null && key == _key) return existing;
    _trade = null;
    _key = '';
    if (existing != null) await existing.dispose();
    final WirexTrade trade = await _create(
      testMode: testMode,
      chainId: chainId,
      tokenProvider: BoundTokenProvider(login, snapshot),
      signer: signer,
    );
    _trade = trade;
    _key = key;
    _testMode = testMode;
    _chainId = chainId;
    _snapshot = snapshot;
    DiagLog.instance.sdk('trade created (testMode=$testMode, chainId ${chainId.length} chars)');
    return trade;
  }

  Future<void> dispose() => _inTurn(() async {
        final WirexTrade? trade = _trade;
        _trade = null;
        _key = '';
        await trade?.dispose();
      });
}
