import 'dart:async';
import 'dart:io' show Platform;

import 'package:app_links/app_links.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show PlatformException, SystemChrome, SystemUiMode;
import 'package:wirex_mobile_sdk/wirex_mobile_sdk.dart';

import 'appearance_screen.dart';
import 'checkout_screen.dart';
import 'collect_screen.dart';
import 'config_screen.dart';
import 'crypto_screen.dart';
import 'diag_log.dart';
import 'example_config.dart';
import 'live_config.dart';
import 'memory_cache.dart';
import 'threeds_screen.dart';
import 'trade_screen.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  // Draw behind the system bars and let the framework report their insets, so the bottom of each
  // screen sits above the gesture pill / 3-button navigation bar rather than under it.
  // Edge-to-edge is the default from Android 15 (targetSdk 35+); this requests it on every version.
  SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  // The diagnostic log (Config screen, bottom): lifecycle, keyboard, every tap, every SDK event, every
  // deep link and why it was or was not applied. Shared with a bug report; never a value.
  DiagLog.instance.header.addAll(<String, String>{
    'stack': 'Flutter',
    'sdk': 'wirex_mobile_sdk $sdkVersion',
    'platform': '${Platform.operatingSystem} ${Platform.operatingSystemVersion}',
    'locale': WidgetsBinding.instance.platformDispatcher.locale.toString(),
  });
  DiagLog.instance.app('launch: ${DiagLog.instance.header.entries.map((e) => '${e.key}=${e.value}').join(' ')}');
  WidgetsBinding.instance.addObserver(DiagObserver());
  FlutterError.onError = (FlutterErrorDetails details) {
    FlutterError.presentError(details);
    DiagLog.instance.err('flutter: ${details.exceptionAsString()}');
  };
  runApp(const ExampleApp());
}

/// The SDK version this example was built against. Shown in the diagnostic log's header.
const String sdkVersion = '0.4.7';

/// What a partner application has to implement.
///
/// The entire integration contract for authentication: the SDK never manages a user session, so it
/// asks the host for a token whenever it needs one. A real app returns the token it already holds
/// and runs whatever action-token it uses.
class StubCredentials implements WirexCredentialProvider {
  StubCredentials();

  @override
  String? userEmail = 'cardholder@example.com';

  @override
  String? userWallet = '0x0000000000000000000000000000000000000001';

  /// Set from the UI to exercise the decline path.
  bool declineNextActionToken = false;

  @override
  Future<String> accessToken() async => LiveConfig.instance.credential('bearer');

  @override
  Future<String> actionToken(String scope) async {
    if (declineNextActionToken) {
      declineNextActionToken = false;
      // The SDK abandons the whole reveal rather than prompting again for the remaining fields.
      throw const WirexDeclined();
    }
    // `scope` is `cardData` or `pin`, so the PIN could demand a stronger prompt; the backend has one
    // `GetCardDetails` action type today, so both answer the same way.
    //
    // The token the host holds. A real application returns whatever its own flow produced; this one
    // returns what was pasted. What this deliberately does NOT show is how to obtain one: that is the
    // host's flow against the host's backend, and an example that picked one would be teaching a
    // choice the SDK does not make.
    final supplied = LiveConfig.instance.credential('actionToken');
    if (supplied.isEmpty) {
      // No token. Reported the way a host whose own flow failed would report it.
      throw StateError('no action token supplied');
    }
    return supplied;
  }
}

class ExampleApp extends StatelessWidget {
  const ExampleApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Wirex card SDK — Flutter',
    // The reveal / collect surfaces are themed from the OS brightness (platformBrightness). The app
    // chrome must follow the SAME brightness, or on a dark-mode device the chrome stays light while
    // the SDK draws dark-theme (light) text — the card value then renders invisibly on a light
    // background. A matching darkTheme keeps both on the OS theme (themeMode defaults to system).
    theme: ThemeData(colorSchemeSeed: const Color(0xFF7C3AED)),
    darkTheme: ThemeData(colorSchemeSeed: const Color(0xFF7C3AED), brightness: Brightness.dark),
    home: const _Home(),
  );
}

/// A list of the eight screens, one per package plus Config, Appearance, Trade and Crypto. A tap on a row
/// opens that screen; the back arrow and the system Back return to the list.
///
/// A list, not a bottom bar: eight destinations do not fit across a phone. Reveal DISPLAYS a card the user
/// owns; collect CAPTURES one they type; 3DS presents a step-up. No package imports another, and this
/// example takes all three only because it demonstrates them.
class _Home extends StatefulWidget {
  const _Home();

  @override
  State<_Home> createState() => _HomeState();
}

class _HomeState extends State<_Home> {
  /// The screens, in the order of the stack below. The list shows them in [_groups].
  static const List<String> _screenNames = <String>['Config', 'Reveal', 'Collect', '3DS', 'Wallet', 'Trade', 'Crypto', 'Appearance'];

  /// The list's groups: a title, then each screen's index in [_screenNames], its icon and what it shows.
  static const List<(String, List<(int, IconData, String)>)> _groups = <(String, List<(int, IconData, String)>)>[
    ('Setup', <(int, IconData, String)>[(0, Icons.tune, 'Environment, bearer, owner key, seed link')]),
    ('Cards', <(int, IconData, String)>[
      (1, Icons.credit_card, 'Card details in protected rows'),
      (2, Icons.keyboard, "A card typed into the SDK's form"),
      (3, Icons.verified_user, 'A 3-D Secure step-up'),
      (4, Icons.account_balance_wallet, 'Top-up through the hosted checkout'),
      (7, Icons.palette, 'Colors and fonts of Reveal and Collect'),
    ]),
    ('Trade and Crypto', <(int, IconData, String)>[
      (5, Icons.candlestick_chart, 'Account, catalog, quote, trade, orders'),
      (6, Icons.currency_exchange, 'Balances, sends, deposit addresses'),
    ]),
  ];

  /// The open screen's index in [_screenNames]; null shows the list.
  int? _index;
  bool _collectConfigured = false;

  // Wallet is bootstrapped async (it reads its environment name from wirex-wallet-sdk.json and the
  // native SDK resolves it). Until then the Wallet screen shows its status; on failure, the reason.
  final MemoryAvailabilityCache _walletCache = MemoryAvailabilityCache();
  WirexWalletConfig? _walletConfig;
  String? _walletError;

  @override
  void initState() {
    super.initState();
    // Appearance is a screen of its own and applies to BOTH surfaces, so the container listens once and
    // rebuilds them together. The native examples post a notification for the same reason.
    LiveConfig.instance.addListener(_restyle);
    // A value typed on the Config screen: reconfigure collect so the fresh environment / chainId /
    // bearer take effect. Reveal and 3DS observe the same revision for themselves.
    LiveConfig.instance.credentialsRevision.addListener(_onCredentialsChanged);
    // A `wirexqa://seed?d=<base64url(JSON)>` deep link prefills the Config, so a test device is set up
    // without typing — any parameter but `ownerKey`, the bearer included. The payload is one
    // base64 param (no `&`/`+` to mangle). A real integration mints these from its own auth and the
    // user's wallet; nothing is compiled into the binary. The
    // Config screen has a field for the same link, for a device where opening it is awkward.
    final AppLinks links = AppLinks();
    links.getInitialLink().then((Uri? uri) {
      if (uri == null) {
        DiagLog.instance.link('initial link: none');
      } else {
        _initialLink = uri.toString();
        _applySeedLink(uri, 'initial');
      }
    }, onError: (Object e) => DiagLog.instance.err('initial link: $e'));
    _seedSub = links.uriLinkStream.listen((Uri uri) {
      // On a cold start Android reports the launch link on BOTH paths; apply it once.
      if (uri.toString() == _initialLink) {
        _initialLink = null;
        DiagLog.instance.link('stream repeated the initial link — ignored');
        return;
      }
      _applySeedLink(uri, 'url');
    }, onError: (Object e) => DiagLog.instance.err('link stream: $e'));
    _configureCollect();
    _bootstrapWallet();
  }

  StreamSubscription<Uri>? _seedSub;
  String? _initialLink;

  /// Logs the link (scheme, host, LENGTH — never the payload) and what applying it did.
  void _applySeedLink(Uri uri, String source) {
    DiagLog.instance.link('received ${uri.scheme}://${uri.host} (${uri.toString().length} chars) source=$source');
    final SeedLinkOutcome outcome = LiveConfig.instance.applySeedLinkDetailed(uri);
    DiagLog.instance.link(outcome.isApplied
        ? 'applied ${outcome.keys.length} values: ${outcome.keys.join(',')}'
            '${outcome.skipped.isEmpty ? '' : ' skipped: ${outcome.skipped.join(',')}'}'
        : 'rejected: ${outcome.reason}');
  }

  String _collectConfigKey = '';
  String _walletEnvironment = '';

  /// A value typed on the Config screen. Collect is reconfigured only when the environment or chain id
  /// changed: the bearer is read per call, and a reconfigure would clear a half-typed card. The
  /// wallet is re-bootstrapped only when the environment changed.
  void _onCredentialsChanged() {
    final String key = '${LiveConfig.instance.isTestMode}|${LiveConfig.instance.credential('chainId')}|${LiveConfig.instance.disableScreenProtection}';
    if (key != _collectConfigKey) unawaited(_configureCollect());
    if (LiveConfig.instance.environment != _walletEnvironment) unawaited(_bootstrapWallet());
  }

  Future<void> _bootstrapWallet() async {
    _walletEnvironment = LiveConfig.instance.environment;
    if (mounted) setState(() { _walletConfig = null; _walletError = null; });
    final ExampleBootstrap result = await bootstrap(cache: _walletCache);
    if (!mounted) return;
    setState(() {
      switch (result) {
        case ExampleBootstrapReady(:final config):
          _walletConfig = config;
          DiagLog.instance.sdk('wallet environment resolved: ${config.environment.name}');
        case ExampleBootstrapFailed(:final reason):
          _walletError = reason;
          DiagLog.instance.err('wallet bootstrap failed: $reason');
      }
    });
  }

  @override
  void dispose() {
    LiveConfig.instance.removeListener(_restyle);
    LiveConfig.instance.credentialsRevision.removeListener(_onCredentialsChanged);
    _seedSub?.cancel();
    _walletCache.dispose();
    super.dispose();
  }

  void _restyle() {
    setState(() {});
  }

  /// The Wallet screen: the hosted Apple Pay / Google Pay checkout once the environment resolves, or the
  /// reason it could not (rendered, never a spinner forever).
  Widget _walletScreen() {
    final config = _walletConfig;
    if (config != null) return CheckoutScreen(key: ValueKey<String>(config.environment.name), config: config);
    return Padding(
      padding: const EdgeInsets.all(20),
      child: Center(
        child: Text(
          _walletError ?? 'Preparing wallet…',
          style: TextStyle(fontSize: 13, color: _walletError == null ? null : Colors.red),
        ),
      ),
    );
  }

  /// The collect SDK is configured separately from reveal's, because they are separate SDKs that
  /// happen to share a credential source. A partner integrating one calls one of these.
  Future<void> _configureCollect() async {
    _collectConfigKey = '${LiveConfig.instance.isTestMode}|${LiveConfig.instance.credential('chainId')}|${LiveConfig.instance.disableScreenProtection}';
    try {
      await WirexCollect.configure(
        testMode: LiveConfig.instance.isTestMode,
        chainId: LiveConfig.instance.credential('chainId'),
        // The same token the reveal screen's provider mints. Collect asks only for this one: entering
        // a card the user is holding is not an action token-gated action.
        accessToken: () async => LiveConfig.instance.credential('bearer'),
        dangerouslyDisableScreenProtection: LiveConfig.instance.disableScreenProtection,
      );
      DiagLog.instance.sdk('collect configured (testMode=${LiveConfig.instance.isTestMode}, chainId ${LiveConfig.instance.credential('chainId').length} chars, protection ${LiveConfig.instance.disableScreenProtection ? 'off' : 'on'})');
      if (mounted) setState(() => _collectConfigured = true);
    } on PlatformException catch (error) {
      DiagLog.instance.err('collect configure failed: ${error.code} ${error.message ?? ''}');
      if (mounted) setState(() => _collectConfigured = false);
    }
  }

  /// Opens a screen, or the list for null. A keyboard left open by a field would cover the next screen.
  void _open(int? index) {
    FocusManager.instance.primaryFocus?.unfocus();
    DiagLog.instance.app('screen: ${index == null ? 'list' : _screenNames[index]}');
    setState(() => _index = index);
  }

  Widget _list(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return ListView(
      padding: const EdgeInsets.only(bottom: 24),
      children: <Widget>[
        for (final (String title, List<(int, IconData, String)> rows) in _groups) ...<Widget>[
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
            child: Text(title, style: theme.textTheme.titleSmall?.copyWith(color: theme.colorScheme.primary)),
          ),
          for (final (int index, IconData icon, String detail) in rows)
            ListTile(
              leading: Icon(icon),
              title: Text(_screenNames[index]),
              subtitle: Text(detail),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => _open(index),
            ),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final int? index = _index;
    // On a screen, the system Back returns to the list instead of leaving the app.
    return PopScope(
      canPop: index == null,
      onPopInvokedWithResult: (bool didPop, Object? result) {
        if (!didPop) _open(null);
      },
      child: Scaffold(
        appBar: AppBar(
          leading: index == null ? null : BackButton(onPressed: () => _open(null)),
          title: Text(index == null ? 'Wirex SDK — Flutter' : '${_screenNames[index]} — Flutter'),
        ),
        // The reveal / collect / 3DS surfaces apply screen-capture protection (`FLAG_SECURE`) at the
        // WINDOW level while their native view is attached. In an `IndexedStack` every child stays in the
        // tree, so a reveal row attached on a hidden screen secured the WHOLE window — Config and every
        // other screen then captured black too. Keeping those three surfaces in the tree ONLY while their
        // screen is open scopes the protection to the screen the user is actually on. The other screens
        // carry no protected view, so they stay mounted and keep their state after a return to the list.
        // SafeArea keeps the bottom of each screen above the system's navigation bar.
        body: SafeArea(
          top: false,
          child: IndexedStack(
            index: index ?? _screenNames.length,
            children: <Widget>[
              ConfigScreen(isShown: index == _screenNames.indexOf('Config')),
              index == 1 ? RevealScreen() : const SizedBox.shrink(),
              index == 2 ? CollectScreen(configured: _collectConfigured) : const SizedBox.shrink(),
              index == 3 ? ThreeDSScreen() : const SizedBox.shrink(),
              _walletScreen(),
              TradeScreen(isShown: index == _screenNames.indexOf('Trade')),
              const CryptoScreen(),
              AppearanceScreen(),
              _list(context),
            ],
          ),
        ),
      ),
    );
  }
}

class RevealScreen extends StatefulWidget {
  const RevealScreen({super.key});

  @override
  State<RevealScreen> createState() => _RevealScreenState();
}

class _RevealScreenState extends State<RevealScreen> {
  /// What this screen hands the row, logged at the moment it hands it.
  WirexRevealAppearance _loggedAppearance(bool osIsDark, WirexRevealField field) {
    final appearance = LiveConfig.instance.appearance(osIsDark);
    return appearance;
  }


  /// `cardholderName` is not sensitive and is not fetched — the host already has it.
  static const List<WirexRevealField> fields = <WirexRevealField>[
    WirexRevealField.cardholderName,
    WirexRevealField.pan,
    WirexRevealField.expiry,
    WirexRevealField.cvv,
    WirexRevealField.pin,
  ];

  StubCredentials? _credentials;

  WirexRevealSession? _session;
  /// Null until the session has published one.
  ///
  /// A snapshot is READ, not built: the SDK gives no public constructor, deliberately, because a
  /// host that can build one can hand its own UI a state the session never reported. "Nothing yet"
  /// is the host's own concept and belongs here, as a null, rather than as a fabricated idle
  /// snapshot the SDK would have to allow everyone to make.
  WirexRevealSnapshot? _snapshot;

  /// PER FIELD, not one flag for the screen.
  ///
  /// A single flag made every row share one fate: when one row masked itself, its `onMaskedChange`
  /// flipped the flag and the prop masked the other three, which nothing had happened to. Coming
  /// back to the screen, the flag was still true, so a second Reveal was needed for rows that had never
  /// been refused. The React Native example carried the same defect and was split the same way.
  final Map<WirexRevealField, bool> _maskedByField = <WirexRevealField, bool>{};

  /// Fields whose reveal the row is currently REFUSING, which is not the same as masked.
  ///
  /// The request stands while this is set: the row reveals itself once capture protection is back,
  /// without the user asking again. So the host's intent — `_maskedByField` — is deliberately NOT
  /// changed when a refusal arrives. Setting it to masked there is what the example used to do, and
  /// it withdrew the very request the SDK was holding, so turning AirPlay off did nothing and the
  /// user had to press Reveal a second time.
  final Set<WirexRevealField> _refused = <WirexRevealField>{};

  bool _isMasked(WirexRevealField field) => _maskedByField[field] ?? true;

  /// `''` means the host supplied nothing, and the SDK's contract for "no cardholder name" is
  /// absence rather than an empty string.
  static String? _nullIfBlank(String value) => value.trim().isEmpty ? null : value;

  void _setMaskedAll(bool value) {
    for (final field in fields) {
      _maskedByField[field] = value;
    }
    // Masking WITHDRAWS a held request — it is the one thing that does — so nothing is still being
    // held once the user has pressed Mask. Revealing clears it too: the rows are about to answer for
    // themselves, and a stale entry would report a hold that had already been resolved.
    _refused.clear();
  }

  /// For the status line: revealed only when nothing is still masked.
  ///
  /// The host's INTENT, which is what the prop carries. A row can be intent-revealed and drawn
  /// masked at the same time — that is what `_refused` reports — so the two are shown separately
  /// rather than folded into one flag that would have to lie about one of them.
  bool get _masked => fields.any((field) => _maskedByField[field] != false);
  bool _configuring = false;
  String? _configureError;
  /// The testMode + chain id the SDK was last configured with. Both are read at CONFIGURE time, so a
  /// chain id typed on the Config screen after this screen appeared must reconfigure, not just rebuild
  /// the session.
  String _lastConfigKey = '';
  bool _protectionActive = false;
  String _note = '';

  /// What the live session was built from, so a re-apply can tell whether it is stale.
  String _sessionIdentity = '';

  @override
  void initState() {
    super.initState();
    // A value typed on the Config screen: rebuild the session only if the card it captured changed.
    LiveConfig.instance.credentialsRevision.addListener(_onCredentialsChanged);
    _configure();
  }

  void _onCredentialsChanged() {
    final key = '${LiveConfig.instance.isTestMode}|${LiveConfig.instance.credential('chainId')}|${LiveConfig.instance.disableScreenProtection}';
    // The chain id / environment are read at configure time: a change there (or recovering from a
    // failed configure, when there is no session) must reconfigure, not just rebuild the session.
    if (key != _lastConfigKey || _session == null) {
      unawaited(_configure());
    } else {
      unawaited(_recreateSessionIfIdentityChanged());
    }
  }

  @override
  void dispose() {
    LiveConfig.instance.credentialsRevision.removeListener(_onCredentialsChanged);
    _session?.destroy();
    super.dispose();
  }

  /// Shown in place of the rows while there is no session.
  ///
  /// Carries the reason and a way out rather than a spinner: the side can be switched, and
  /// the credentials panel below stays usable throughout.
  Widget _configureStatus() {
    final error = _configureError;
    return Container(
      padding: const EdgeInsets.all(12),
      margin: const EdgeInsets.only(bottom: 12),
      decoration: BoxDecoration(
        border: Border.all(color: error == null ? Colors.grey : Colors.red),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          if (_configuring)
            const Row(
              children: <Widget>[
                SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)),
                SizedBox(width: 8),
                Text('configuring…', style: TextStyle(fontSize: 12)),
              ],
            )
          else
            Text(
              error ?? 'No session yet.',
              style: TextStyle(fontSize: 12, color: error == null ? null : Colors.red),
            ),
          const SizedBox(height: 8),
          const Text(
            'Set the Chain ID (and a bearer and card id) on the Config screen, then press Configure. '
            '`missingChainId` means the environment is chosen but the chain id is still blank — the '
            'environment (test / production) is a side, never a URL, and the SDK holds both addresses.',
            style: TextStyle(fontSize: 10),
          ),
          const SizedBox(height: 6),
          Align(
            alignment: Alignment.centerLeft,
            child: FilledButton(
              onPressed: _configuring
                  ? null
                  : () {
                      DiagLog.instance.tap('Reveal: Configure tapped');
                      logged(_configure(), 'reveal configure');
                    },
              child: const Text('Configure'),
            ),
          ),
        ],
      ),
    );
  }

  /// Rebuilds the session when a credential the session CAPTURED has changed.
  ///
  /// Not unconditional: a rebuild drops loaded values and re-masks, so doing it for a pasted
  /// `actionToken` — read lazily, therefore already live — would throw away work for nothing.
  Future<void> _recreateSessionIfIdentityChanged() async {
    final identity =
        '${LiveConfig.instance.credential('cardId')}|'
        '${LiveConfig.instance.credential('cardholderName')}';
    if (identity == _sessionIdentity) return;
    _sessionIdentity = identity;
    await _createSession();
    setState(() => _note = 'session rebuilt — cardId or cardholderName changed');
  }

  /// Configures the SDK and opens a session.
  ///
  /// Everything is caught and surfaced. An uncaught failure leaves the screen on a spinner with no
  /// way forward — the worst mode available, because it is indistinguishable from a slow network.
  /// The panels stay reachable instead, and the side can be switched by hand.
  Future<void> _configure() async {
    setState(() {
      _configureError = null;
      _configuring = true;
    });
    try {
      final credentials = StubCredentials();
      _credentials = credentials;

      await WirexReveal.instance.configure(
        testMode: LiveConfig.instance.isTestMode,
        chainId: LiveConfig.instance.credential('chainId'),
        credentials: credentials,
        dangerouslyDisableScreenProtection: LiveConfig.instance.disableScreenProtection,
      );
      _lastConfigKey = '${LiveConfig.instance.isTestMode}|${LiveConfig.instance.credential('chainId')}|${LiveConfig.instance.disableScreenProtection}';
      DiagLog.instance.sdk('reveal configured (testMode=${LiveConfig.instance.isTestMode}, protection ${LiveConfig.instance.disableScreenProtection ? 'off' : 'on'})');
      await _createSession();
    } catch (error) {
      DiagLog.instance.err('reveal configure failed: ${error.runtimeType} $error');
      if (mounted) setState(() => _configureError = '$error');
    } finally {
      if (mounted) setState(() => _configuring = false);
    }
  }

  Future<void> _createSession() async {
    await _session?.destroy();
    _sessionIdentity =
        '${LiveConfig.instance.credential('cardId')}|'
        '${LiveConfig.instance.credential('cardholderName')}';
    final session = await WirexReveal.instance.createSession(
      cardId: LiveConfig.instance.credential('cardId'),
      fields: fields,
      // Host-supplied, never fetched: `source: cardsList`, and the web SDK does the same.
      // NULL, not the empty string. `credential()` returns `''` for a key nobody set, and the SDK
      // now trims the handed-over name and treats a blank one as NO NAME — so `''` makes the
      // cardholder row report `idle` rather than `loaded`. That is the honest outcome either way,
      // but saying "absent" by passing absent is what a host should copy from an example.
      cardholderName: _nullIfBlank(LiveConfig.instance.credential('cardholderName')),
    );
    session.onSnapshot((snapshot) {
      DiagLog.instance.sdk('reveal snapshot: ${snapshot.state.name} ${snapshot.fields.map((f) => '${f.field.wireName}=${f.outcome.name}').join(' ')}');
      setState(() => _snapshot = snapshot);
    });
    DiagLog.instance.sdk('reveal session created (cardId ${LiveConfig.instance.credential('cardId').length} chars)');
    setState(() {
      _session = session;
      _snapshot = session.snapshot;
      _setMaskedAll(true);
    });
  }

  /// Strings the SDK draws. It ships no locale packs on purpose — a card SDK must not invent copy a
  /// screen reader reads aloud.
  static const WirexRevealStrings _strings = WirexRevealStrings(
    fieldLabels: <WirexRevealField, String>{
      WirexRevealField.cardholderName: 'Cardholder',
      WirexRevealField.pan: 'Card number',
      WirexRevealField.expiry: 'Expires',
      WirexRevealField.cvv: 'CVV',
      WirexRevealField.pin: 'PIN',
    },
    copy: 'Copy',
    copied: 'Copied',
  );

  @override
  Widget build(BuildContext context) {
    final session = _session;
    // The EXAMPLE resolves its own `system` choice — the SDK is handed one map and told which mode
    // it is, never a policy to follow.
    final osIsDark = MediaQuery.platformBrightnessOf(context) == Brightness.dark;
    // No Scaffold of its own: this is one screen of the list, and the container owns the app bar.
    //
    // No `session == null` gate on the whole body either: that replaces every panel with a spinner
    // on a failed `configure`, putting the one thing that could fix it — pasting credentials or
    // switching the side by hand — out of reach. The rows section reports the problem instead.
    return SingleChildScrollView(
      // Scaffold already shrinks the body by the IME inset and Flutter scrolls the focused
      // field into view, so no inset arithmetic is needed here — unlike the native
      // examples. This only adds the missing exit: a multiline TextField has no return key.
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          const Text(
            'Each row below is a NATIVE view, inserted into this Flutter tree as a platform '
            'view. The value never enters the Dart VM.',
            style: TextStyle(fontSize: 12),
          ),
          const SizedBox(height: 16),
          if (session == null) _configureStatus(),
          if (session != null)
            for (final field in fields)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                // No height: the row reports its own, so the appearance tokens decide it.
                child: WirexRevealFieldView(
                  session: session,
                  field: field,
                  strings: _strings,
                  themeMode: LiveConfig.instance.isDarkMode(osIsDark)
                      ? WirexThemeMode.dark
                      : WirexThemeMode.light,
                  appearance: _loggedAppearance(osIsDark, field),
                  masked: _isMasked(field),
                  // The platform view leaves the window on every move away from this screen and back
                  // (measured on a tab switch: 8 detach events). Under the SDK's default that re-masks
                  // a row the user is coming straight back to. A detach here is a hand-off, not a loss
                  // of custody.
                  masksWhenDetached: false,
                  onCopyResult: (copied) {
                    DiagLog.instance.sdk('reveal copy ${field.wireName}: ${copied ? 'copied' : 'refused'}');
                    setState(() => _note = copied ? 'Copied ${field.wireName}' : 'Copy refused');
                  },
                  onMaskedChange: (masked, protectionActive) => setState(() {
                    DiagLog.instance.sdk('reveal ${field.wireName} masked=$masked protectionActive=$protectionActive');
                    // The host's intent is NOT touched here — see `_refused`. What arrived is "the
                    // row is masked right now", and the reason is outside the user's control: the
                    // screen is being recorded, mirrored or AirPlayed. The request is still held by
                    // the row and will be honoured when that stops.
                    if (masked) {
                      _refused.add(field);
                    } else {
                      _refused.remove(field);
                    }
                    _protectionActive = protectionActive;
                    _note = 'Reveal held for ${field.wireName} — '
                        'the screen is being captured. It will show when that stops.';
                  }),
                ),
              ),
          const SizedBox(height: 12),
          Text(
            'state: ${_snapshot?.state.name ?? 'no session'}\n'
            '${_snapshot?.fields.map((f) => '${f.field.wireName}: ${f.outcome.name}').join(', ') ?? ''}\n'
            'requested-masked: $_masked   capture-protected: $_protectionActive'
            '${_refused.isEmpty ? '' : '\nheld for: ${_refused.map((f) => f.wireName).join(', ')}'}',
            style: const TextStyle(fontFamily: 'monospace', fontSize: 11),
          ),
          if (_note.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(_note, style: const TextStyle(fontSize: 12, color: Colors.deepPurple)),
            ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            children: <Widget>[
              FilledButton(
                onPressed: session == null
                    ? null
                    : () {
                        DiagLog.instance.tap('Reveal: Load tapped');
                        logged(session.load(), 'reveal load');
                      },
                child: const Text('Load'),
              ),
              OutlinedButton(
                onPressed: () {
                  DiagLog.instance.tap('Reveal: Reveal tapped');
                  setState(() => _setMaskedAll(false));
                },
                child: const Text('Reveal'),
              ),
              OutlinedButton(
                onPressed: () {
                  DiagLog.instance.tap('Reveal: Mask tapped');
                  setState(() => _setMaskedAll(true));
                },
                child: const Text('Mask'),
              ),
              OutlinedButton(
                onPressed: session == null
                    ? null
                    : () {
                        DiagLog.instance.tap('Reveal: Clear tapped');
                        logged(session.clear(), 'reveal clear');
                      },
                child: const Text('Clear'),
              ),
              OutlinedButton(
                onPressed: () {
                  DiagLog.instance.tap('Reveal: New session tapped');
                  logged(_createSession(), 'reveal new session');
                },
                child: const Text('New session'),
              ),
              OutlinedButton(
                onPressed: () => setState(() {
                  DiagLog.instance.tap('Reveal: Decline next tapped');
                  _credentials?.declineNextActionToken = true;
                  _note = 'The next action-token will be declined';
                }),
                child: const Text('Decline next'),
              ),
            ],
          ),

          // Credentials and identity are entered on the Config screen now, shared by every surface.
        ],
      ),
    );
  }
}
