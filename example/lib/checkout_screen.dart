import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;

import 'package:app_links/app_links.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';
import 'package:wirex_mobile_sdk/wirex_mobile_sdk.dart';

import 'diag_log.dart';
import 'event_log.dart';
import 'live_config.dart';
import 'quote_fields.dart';
import 'sample_config.dart';

/// Demo App Link the Android checkout returns to. A real host uses its own verified domain
/// (assetlinks.json) so the tab hands straight back to the app; this declares the example's demo host
/// (see android/app/src/main/AndroidManifest.xml).
const String _walletReturnUrl = 'https://wirex-sdk-example.wirexapp.tech/wallet-return';

/// The Checkout screen: provider config in, quote in, `WirexWalletCheckoutView` mounted, every event
/// logged. What a partner's top-up screen does, minus the estimate and execute calls — the SDK
/// knows nothing about either, so this example has nothing to call.
class CheckoutScreen extends StatefulWidget {
  const CheckoutScreen({required this.config, super.key});

  final WirexWalletConfig config;

  @override
  State<CheckoutScreen> createState() => _CheckoutScreenState();
}

class _CheckoutScreenState extends State<CheckoutScreen> {
  final TextEditingController _providerJson = TextEditingController();
  final TextEditingController _estimationId = TextEditingController(text: defaultEstimationId);
  final TextEditingController _sourceAmount = TextEditingController(text: defaultSourceAmount);
  final TextEditingController _destinationAmount =
      TextEditingController(text: defaultDestinationAmount);
  final TextEditingController _fee = TextEditingController(text: defaultFee);
  final TextEditingController _currency = TextEditingController(text: defaultCurrency);
  final TextEditingController _ttlSeconds = TextEditingController(text: defaultTtlSeconds);

  // Android only: the checkout opens top-level in a Chrome Custom Tab, so the host supplies a
  // backend-minted checkout token and the estimate's provider name, and catches the return App Link.
  final TextEditingController _checkoutToken = TextEditingController();
  final TextEditingController _provider = TextEditingController(text: 'nuvei');

  // The user's chain for token mode and the Custom Tab. Defaults to the Config screen's chain id: the one "Fetch
  // estimate" prices on, so the token and the estimate it names live on it. Empty = the company's chain.
  final TextEditingController _chainId = TextEditingController();

  /// The token-mode auth the iOS checkout was MOUNTED with (null = legacy), captured like the quote.
  WirexWalletCheckoutAuth? _auth;
  StreamSubscription<Uri>? _linkSub;

  /// Never in a release build: it is the one switch that makes the payment web view inspectable.
  bool _debug = false;
  bool _branding = true;
  bool _buttons = false;

  /// What is MOUNTED — captured at mount, not read live from the fields, because a platform view
  /// takes its creation params at creation. Edits reach it through "Mount checkout" (a new view)
  /// or "New quote (rearm)" (the same view, re-armed).
  WirexWalletQuote? _quote;
  WirexWalletProviderConfig? _providerConfig;

  /// Forces a NEW platform view per "Mount checkout" press. A new price never needs this — that is
  /// what rearm is for; remounting reloads the page and, on iOS, drops the Apple Pay session.
  int _mountGeneration = 0;

  WirexWalletCheckoutController? _controller;
  final List<String> _events = <String>[];
  String _note = '';

  // A seed link (deep link or the Config screen's field) may carry the checkout token, estimation id and
  // provider: prefill those fields, so a test device needs no typing. They stay editable.
  void _syncFromConfig() {
    for (final MapEntry<TextEditingController, String> e in <TextEditingController, String>{
      _checkoutToken: 'checkoutToken',
      _estimationId: 'estimationId',
      _provider: 'walletProvider',
      _chainId: 'chainId',
    }.entries) {
      final String seeded = LiveConfig.instance.credential(e.value);
      if (seeded.isNotEmpty && e.key.text != seeded) e.key.text = seeded;
    }
  }

  @override
  void initState() {
    super.initState();
    _syncFromConfig();
    LiveConfig.instance.credentialsRevision.addListener(_syncFromConfig);
    // Android: the Custom Tab returns through an https App Link; listen for it and read the outcome.
    if (Platform.isAndroid) {
      final AppLinks links = AppLinks();
      _linkSub = links.uriLinkStream.listen((Uri uri) {
        final String url = uri.toString();
        if (!WirexWalletReturnLink.matches(url, _walletReturnUrl)) return;
        final WirexWalletReturnLink back = WirexWalletReturnLink.parse(url);
        if (!mounted) return;
        setState(() {
          _events.add(_stamp('return — estimationId=${back.estimationId} outcome=${back.outcome?.wire ?? 'unknown'}'));
        });
        closeInAppWebView();
      });
    }
  }

  @override
  void dispose() {
    LiveConfig.instance.credentialsRevision.removeListener(_syncFromConfig);
    _linkSub?.cancel();
    _providerJson.dispose();
    _estimationId.dispose();
    _sourceAmount.dispose();
    _destinationAmount.dispose();
    _fee.dispose();
    _currency.dispose();
    _ttlSeconds.dispose();
    _checkoutToken.dispose();
    _chainId.dispose();
    _provider.dispose();
    super.dispose();
  }

  /// Android: build the launch URL and open the checkout in a Chrome Custom Tab. Unlike the inline
  /// view, the launch URL carries only the quote + provider NAME — the hosted page resolves the
  /// provider block itself — so no provider-config JSON is needed here.
  Future<void> _launchCustomTab() async {
    DiagLog.instance.tap('Wallet: Launch in Custom Tab tapped');
    final QuoteParse quoteParse = parseQuoteFields(
      estimationId: _estimationId.text,
      sourceAmount: _sourceAmount.text,
      currency: _currency.text,
      destinationAmount: _destinationAmount.text,
      fee: _fee.text,
      ttlSeconds: _ttlSeconds.text,
    );
    if (quoteParse is QuoteParseError) {
      DiagLog.instance.err('wallet quote: ${quoteParse.message}');
      setState(() => _note = 'quote: ${quoteParse.message}');
      return;
    }
    final String token = _checkoutToken.text.trim();
    final String provider = _provider.text.trim();
    DiagLog.instance.app('wallet launch: checkout token ${token.length} chars, provider=$provider');
    if (token.isEmpty || provider.isEmpty) {
      DiagLog.instance.err('wallet launch: checkout token or provider missing');
      setState(() => _note = 'Custom Tab: set a checkout token and the estimate\'s provider name');
      return;
    }
    final String? chain = _chainOrNull();
    final String url;
    try {
      url = await WirexWalletLaunch.buildUrl(
        widget.config,
        WirexWalletLaunchParams(
          checkoutToken: token,
          quote: (quoteParse as QuoteParseOk).quote,
          provider: provider,
          returnUrl: _walletReturnUrl,
          chainId: chain,
        ),
      );
    } on ArgumentError catch (e) {
      // A chainId that is not a positive whole number of at most 12 digits.
      DiagLog.instance.err('wallet launch refused: ${e.message}');
      if (mounted) setState(() => _note = 'refused by the SDK: ${e.message}');
      return;
    }
    if (!mounted) return;
    // The fragment carries the token — log only the part before it. The chain id is not a secret.
    setState(() => _events.add(_stamp('opening Custom Tab: ${url.split('#').first}#<redacted> '
        '(chainId ${chain ?? 'none, the company\'s chain'})')));
    final bool ok = await launchUrl(Uri.parse(url), mode: LaunchMode.inAppBrowserView);
    DiagLog.instance.app('wallet Custom Tab ${ok ? 'opened' : 'could not open'}');
    if (!ok && mounted) setState(() => _note = 'could not open a Custom Tab on this device');
  }

  String _stamp(String line) {
    DiagLog.instance.sdk('wallet: $line');
    final DateTime now = DateTime.now();
    String pad(int value) => value.toString().padLeft(2, '0');
    return '${pad(now.hour)}:${pad(now.minute)}:${pad(now.second)}  $line';
  }

  ({WirexWalletQuote quote, WirexWalletProviderConfig config})? _parseInputs() {
    final TopupParse provider = parseTopup(_providerJson.text);
    if (provider is TopupParseError) {
      DiagLog.instance.err('wallet provider config: ${provider.message}');
      setState(() => _note = 'provider config: ${provider.message}');
      return null;
    }
    final QuoteParse quote = parseQuoteFields(
      estimationId: _estimationId.text,
      sourceAmount: _sourceAmount.text,
      currency: _currency.text,
      destinationAmount: _destinationAmount.text,
      fee: _fee.text,
      ttlSeconds: _ttlSeconds.text,
    );
    if (quote is QuoteParseError) {
      DiagLog.instance.err('wallet quote: ${quote.message}');
      setState(() => _note = 'quote: ${quote.message}');
      return null;
    }
    return (
      quote: (quote as QuoteParseOk).quote,
      config: (provider as TopupParseOk).config,
    );
  }

  // Prices a top-up with the documented Wirex BaaS API using the bearer on the Config screen, and fills
  // the estimation id. Pricing a top-up is the partner backend's job; this is a convenience to verify
  // a token and get a real id without a backend. The SDK only consumes the id.
  Future<void> _fetchEstimate() async {
    DiagLog.instance.tap('Wallet: Fetch estimate tapped');
    final String base =
        LiveConfig.instance.credential('baasApiUrl').trim().replaceAll(RegExp(r'/+$'), '');
    final String bearer = LiveConfig.instance.credential('bearer');
    final String chainId = LiveConfig.instance.credential('chainId');
    final String wallet = LiveConfig.instance.credential('wallet');
    final String email = LiveConfig.instance.credential('email');
    // https only: the bearer goes to whatever is typed here. The chain id is required by the API.
    if (!base.startsWith('https://') || bearer.isEmpty || chainId.isEmpty) {
      setState(() => _note = 'Fetch estimate: set an https BaaS API URL, a bearer and the chain id on the Config screen');
      return;
    }
    final Map<String, String> headers = <String, String>{
      'Authorization': 'Bearer $bearer',
      'X-Chain-Id': chainId,
      'Content-Type': 'application/json',
    };
    if (wallet.isNotEmpty) {
      headers['X-User-Wallet'] = wallet;
    } else if (email.isNotEmpty) {
      headers['X-User-Email'] = email;
    } else {
      setState(() => _note = 'Fetch estimate: set a user wallet or email on the Config screen');
      return;
    }
    final String currency = _currency.text.trim().isEmpty ? 'EUR' : _currency.text.trim();
    final String amount =
        _destinationAmount.text.trim().isEmpty ? '100.00' : _destinationAmount.text.trim();
    setState(() => _note = 'fetching estimate…');
    try {
      // settlement token for the currency — GET /api/v1/config/tokens (documented).
      final http.Response toks = await http.get(Uri.parse('$base/api/v1/config/tokens'), headers: headers);
      if (toks.statusCode != 200) throw 'GET /config/tokens → HTTP ${toks.statusCode}';
      final dynamic toksBody = jsonDecode(toks.body);
      final List<dynamic> rows =
          toksBody is List ? toksBody : (toksBody['data'] as List<dynamic>? ?? <dynamic>[]);
      final Map<String, dynamic> token = rows.cast<Map<String, dynamic>>().firstWhere(
            (Map<String, dynamic> t) =>
                ((t['equivalent_symbols'] as List<dynamic>?)?.contains(currency) ?? false) ||
                (t['symbol'] as String? ?? '').endsWith(currency),
            orElse: () => <String, dynamic>{},
          );
      if (token.isEmpty) throw 'no settlement token for $currency';
      final String address =
          (token['address'] as String?) ?? (token['contract_address'] as String?) ?? '';
      final int decimals = (token['decimals'] as int?) ?? 18;
      // price — POST /api/v1/cards/topup/estimate (documented).
      final http.Response est = await http.post(
        Uri.parse('$base/api/v1/cards/topup/estimate'),
        headers: headers,
        body: jsonEncode(<String, Object?>{
          'destination_amount': _toBaseUnits(amount, decimals),
          'destination_token_address': address,
          'payment_method': Platform.isIOS ? 'apple_pay' : 'google_pay',
        }),
      );
      if (est.statusCode != 200) {
        throw 'POST /cards/topup/estimate → HTTP ${est.statusCode}: ${est.body}';
      }
      final String id = (jsonDecode(est.body) as Map<String, dynamic>)['estimation_id'] as String;
      DiagLog.instance.app('wallet estimate ok: ${id.length} chars');
      setState(() {
        _estimationId.text = id;
        _note = 'estimate: $id';
      });
    } catch (e) {
      DiagLog.instance.err('wallet estimate failed: $e');
      setState(() => _note = 'estimate failed: $e');
    }
  }

  /// display amount (e.g. "100.00") → base-units string (amount * 10^decimals), without float loss.
  String _toBaseUnits(String amount, int decimals) {
    final List<String> parts = amount.split('.');
    final String whole = parts[0];
    final String frac = parts.length > 1 ? parts[1] : '';
    final String fracPadded = (frac + '0' * decimals).substring(0, decimals);
    final String scaled = (whole + fracPadded).replaceFirst(RegExp(r'^0+'), '');
    return scaled.isEmpty ? '0' : scaled;
  }

  String? _chainOrNull() {
    final String chain = _chainId.text.trim();
    return chain.isEmpty ? null : chain;
  }

  /// The token-mode auth from the fields: null without a token (legacy).
  WirexWalletCheckoutAuth? _currentAuth() {
    final String token = _checkoutToken.text.trim();
    return token.isEmpty ? null : WirexWalletCheckoutAuth(checkoutToken: token, chainId: _chainOrNull());
  }

  /// The SDK's own chain rule, before a platform view is built with the value: the view takes its creation
  /// params when it builds, and a refusal there would be a broken box instead of a message. The launch builder is
  /// pure and applies the same rule as the checkout view.
  String? _chainRefusal(WirexWalletQuote quote) {
    try {
      WirexWalletLaunch.buildFragment(
          WirexWalletLaunchParams(checkoutToken: 'check', quote: quote, provider: 'check', chainId: _chainOrNull()));
      return null;
    } on ArgumentError catch (e) {
      return '${e.message}';
    }
  }

  void _mount() {
    DiagLog.instance.tap('Wallet: Mount checkout tapped');
    final ({WirexWalletQuote quote, WirexWalletProviderConfig config})? parsed = _parseInputs();
    if (parsed == null) return;
    final WirexWalletCheckoutAuth? auth = _currentAuth();
    final String? refusal = auth == null ? null : _chainRefusal(parsed.quote);
    if (refusal != null) {
      DiagLog.instance.err('wallet mount refused: $refusal');
      setState(() => _note = 'refused by the SDK: $refusal');
      return;
    }
    setState(() {
      _quote = parsed.quote;
      _providerConfig = parsed.config;
      _auth = auth;
      _mountGeneration += 1;
      _controller = null;
      _events.clear();
      _note = 'mounted — the box is zero tall until the frame\'s first resize, then it sizes itself';
    });
  }

  Future<void> _rearm() async {
    DiagLog.instance.tap('Wallet: New quote (rearm) tapped');
    final WirexWalletCheckoutController? controller = _controller;
    if (controller == null || controller.isDestroyed) {
      setState(() => _note = 'nothing mounted — press "Mount checkout" first');
      return;
    }
    final ({WirexWalletQuote quote, WirexWalletProviderConfig config})? parsed = _parseInputs();
    if (parsed == null) return;
    // Through the CONTROLLER, deliberately: passing a changed quote to the widget makes the same
    // call, and doing both here would re-arm twice. Either way the buttons stay and the review
    // screen and countdown refresh — never remount for a new price.
    // TOKEN MODE: a fresh token travels with the fresh quote; one that names no chain keeps the current chain.
    try {
      await controller.rearm(parsed.quote, parsed.config,
          auth: _currentAuth(), provider: _provider.text.trim().isEmpty ? null : _provider.text.trim());
    } on ArgumentError catch (e) {
      DiagLog.instance.err('wallet rearm refused: ${e.message}');
      setState(() => _note = 'refused by the SDK: ${e.message}');
      return;
    }
    setState(() =>
        _note = 'rearmed with estimationId "${parsed.quote.estimationId}" — countdown restarted');
  }

  void _unmount() {
    DiagLog.instance.tap('Wallet: Unmount tapped');
    setState(() {
      _quote = null;
      _providerConfig = null;
      _controller = null;
      _note = 'unmounted — a real host keeps the view mounted until token, cancelled, '
          'attemptFailed or failed; tearing it down mid-attempt kills the payment sheet';
    });
  }

  void _onEvent(WirexWalletCheckoutEvent event) {
    if (!mounted) return;
    setState(() {
      _events.add(_stamp(describeCheckoutEvent(event)));
      if (_events.length > 200) _events.removeRange(0, _events.length - 200);
    });
  }

  @override
  Widget build(BuildContext context) {
    final WirexWalletQuote? quote = _quote;
    final WirexWalletProviderConfig? providerConfig = _providerConfig;
    return SingleChildScrollView(
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          const Text(
            'The checkout below is the NATIVE SDK\'s web view in a platform view: a Wirex-hosted '
            'page draws the review screen and the wallet button, and the sheet\'s encrypted '
            'payload comes back in ONE event. This example never calls estimate or execute — the '
            'SDK knows nothing about either.',
            style: TextStyle(fontSize: 12),
          ),
          _panel(
            title: 'Provider config (the app config\'s `topup` value, JSON)',
            initiallyExpanded: true,
            children: <Widget>[
              const Text(
                'Resolved through WirexWalletProviderConfigResolver before any view exists, then '
                'handed to the frame VERBATIM. The sample is SHAPE ONLY — paste a real '
                'environment\'s value for a live run.',
                style: TextStyle(fontSize: 10),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _providerJson,
                maxLines: 8,
                style: const TextStyle(fontFamily: 'monospace', fontSize: 11),
                decoration: const InputDecoration(border: OutlineInputBorder(), isDense: true),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                children: <Widget>[
                  OutlinedButton(
                    onPressed: () {
                      DiagLog.instance.tap('Wallet: Sample (shape only) tapped');
                      setState(() => _providerJson.text = sampleTopupJson);
                    },
                    child: const Text('Sample (shape only)'),
                  ),
                ],
              ),
            ],
          ),
          _panel(
            title: 'Quote (stands in for a real estimate)',
            children: <Widget>[
              _field('estimationId — what a re-arm compares', _estimationId),
              Row(
                children: <Widget>[
                  Expanded(child: _field('source amount', _sourceAmount)),
                  const SizedBox(width: 8),
                  Expanded(child: _field('currency', _currency)),
                ],
              ),
              Row(
                children: <Widget>[
                  Expanded(child: _field('destination amount (optional)', _destinationAmount)),
                  const SizedBox(width: 8),
                  Expanded(child: _field('fee (optional)', _fee)),
                ],
              ),
              _field('expires in (seconds; empty = no countdown)', _ttlSeconds),
              const Text(
                'Amounts are passed as strings, verbatim — the frame formats them. Expiry becomes '
                'expiresAtMs when the quote is built.',
                style: TextStyle(fontSize: 10),
              ),
            ],
          ),
          // Android opens the checkout in a Chrome Custom Tab — Google Pay validates the hosting app's
          // package, which a WebView cannot satisfy. iOS keeps the inline WirexWalletCheckoutView below.
          if (Platform.isAndroid) ...<Widget>[
            const SizedBox(height: 8),
            const Text(
              'Android opens the checkout top-level in a Chrome Custom Tab (not a WebView). Provide a '
              'backend-minted checkout token and the estimate\'s provider name; the tab returns through '
              'the https App Link.',
              style: TextStyle(fontSize: 11),
            ),
            const SizedBox(height: 8),
            _field('checkout token (minted by your backend)', _checkoutToken),
            _field('provider (estimate\'s provider name)', _provider),
            _field('chainId (the token\'s chain; empty = the company\'s)', _chainId),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: <Widget>[
                OutlinedButton(onPressed: _fetchEstimate, child: const Text('Fetch estimate')),
                FilledButton(onPressed: _launchCustomTab, child: const Text('Launch in Custom Tab')),
              ],
            ),
          ] else ...<Widget>[
            const SizedBox(height: 8),
            const Text(
              'Token mode: a backend-minted checkout token makes the frame execute the top-up itself. '
              'Empty token = legacy (the sheet returns a token to the app).',
              style: TextStyle(fontSize: 11),
            ),
            const SizedBox(height: 8),
            _field('checkout token (empty = legacy)', _checkoutToken),
            _field('provider (estimate\'s provider name)', _provider),
            _field('chainId (the token\'s chain; empty = the company\'s)', _chainId),
            SwitchListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              title: const Text('debug', style: TextStyle(fontSize: 13)),
              subtitle: const Text(
                'frame console relay + inspectable web view. NEVER in a release build.',
                style: TextStyle(fontSize: 10),
              ),
              value: _debug,
              onChanged: (bool value) => setState(() => _debug = value),
            ),
            SwitchListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              title: const Text('branding — partner name in the processing disclosure',
                  style: TextStyle(fontSize: 13)),
              value: _branding,
              onChanged: (bool value) => setState(() => _branding = value),
            ),
            SwitchListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              title: const Text('buttons — send explicit presets', style: TextStyle(fontSize: 13)),
              subtitle: const Text(
                'off = sent ABSENT, so the frame applies its own defaults — no binding substitutes '
                'one of its own.',
                style: TextStyle(fontSize: 10),
              ),
              value: _buttons,
              onChanged: (bool value) => setState(() => _buttons = value),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: <Widget>[
                OutlinedButton(onPressed: _fetchEstimate, child: const Text('Fetch estimate')),
                FilledButton(onPressed: _mount, child: const Text('Mount checkout')),
                OutlinedButton(onPressed: _rearm, child: const Text('New quote (rearm)')),
                OutlinedButton(onPressed: _unmount, child: const Text('Unmount')),
              ],
            ),
          ],
          if (_note.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(_note, style: const TextStyle(fontSize: 12, color: Colors.deepPurple)),
            ),
          if (!Platform.isAndroid && quote != null && providerConfig != null) ...<Widget>[
            const SizedBox(height: 12),
            // The web view is transparent and reports its own height; the host owns background and
            // padding — and the background is DARK on purpose: the frame's text is styled for a dark
            // host surface (the app renders it over #141414, the frame's popup mode boots on the same
            // colour), so a light box washes the review card out. No fixed height around it.
            ColoredBox(
              color: const Color(0xFF141414),
              child: WirexWalletCheckoutView(
                key: ValueKey<int>(_mountGeneration),
                config: widget.config,
                quote: quote,
                providerConfig: providerConfig,
                branding: _branding
                    ? const WirexWalletBranding(processingDisclosurePartnerName: 'Example Partner')
                    : null,
                buttons: _buttons
                    ? const WirexWalletButtons(
                        applePay: WirexWalletApplePayButton(),
                        googlePay: WirexWalletGooglePayButton(),
                      )
                    : null,
                auth: _auth,
                provider: _auth == null || _provider.text.trim().isEmpty ? null : _provider.text.trim(),
                debug: _debug,
                onCreated: (WirexWalletCheckoutController controller) => _controller = controller,
                onEvent: _onEvent,
              ),
            ),
          ],
          const SizedBox(height: 12),
          Text('Events (${_events.length})', style: Theme.of(context).textTheme.titleSmall),
          const SizedBox(height: 4),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              border: Border.all(color: Colors.grey),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Text(
              _events.isEmpty
                  ? 'nothing yet — press "Mount checkout". The token line carries metadata and the '
                      'payload\'s LENGTH, never the payload.'
                  : _events.reversed.join('\n'),
              style: const TextStyle(fontFamily: 'monospace', fontSize: 11),
            ),
          ),
        ],
      ),
    );
  }

  Widget _field(String label, TextEditingController controller) => Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: TextField(
          controller: controller,
          autocorrect: false,
          style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
          decoration: InputDecoration(
            labelText: label,
            border: const OutlineInputBorder(),
            isDense: true,
          ),
        ),
      );

  Widget _panel({
    required String title,
    required List<Widget> children,
    bool initiallyExpanded = false,
  }) =>
      ExpansionTile(
        title: Text(title, style: const TextStyle(fontSize: 14)),
        tilePadding: EdgeInsets.zero,
        childrenPadding: const EdgeInsets.only(bottom: 12),
        initiallyExpanded: initiallyExpanded,
        children: children,
      );
}
