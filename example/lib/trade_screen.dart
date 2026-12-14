/// The Trade screen: a stock or coin trade end to end, signed by the test user's key on the Config screen.
/// Its panels, buttons and wording match the iOS, Android and React Native examples. With a pasted bearer
/// and no key it reads only.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:wirex_mobile_sdk/wirex_mobile_sdk.dart';

import 'diag_log.dart';
import 'key_login.dart' show KeyLoginException, LoginSnapshot;
import 'live_config.dart';
import 'market_data.dart';
import 'open_orders_refresh.dart';
import 'trade_error_line.dart';
import 'trade_guard.dart';
import 'trade_identity.dart';
import 'trade_session.dart';

class TradeScreen extends StatefulWidget {
  const TradeScreen({super.key, this.session, this.isShown = true});

  /// The trade source; a test passes a fake. Null builds the real one.
  final TradeSession? session;

  /// The screen is the one on top. The open orders read by themselves only while it is.
  final bool isShown;

  @override
  State<TradeScreen> createState() => _TradeScreenState();
}

class _TradeScreenState extends State<TradeScreen> {
  late final TradeSession _session = widget.session ?? TradeSession();
  final TextEditingController _symbol = TextEditingController();
  final TextEditingController _amount = TextEditingController();
  WirexTradeMarket _market = WirexTradeMarket.stock;
  WirexTradeSide _side = WirexTradeSide.buy;

  bool _busy = false;
  final Map<String, String> _status = <String, String>{};

  WirexTradeAccount? _account;
  List<WirexTradeCatalogItem> _catalog = const <WirexTradeCatalogItem>[];

  /// The catalog's prices from the BaaS API's markets route, by upper-case symbol. Not an SDK call.
  Map<String, MarketPrice>? _prices;
  ({String symbol, List<PricePoint>? points, String? line})? _chart;
  String? _pricesLine;
  WirexTradeMarket _catalogMarket = WirexTradeMarket.stock;
  final http.Client _http = http.Client();
  WirexTradeQuote? _quote;
  String? _quoteRefusal;
  final Map<WirexTradeStep, WirexTradeStepEvent> _steps = <WirexTradeStep, WirexTradeStepEvent>{};
  WirexTradeOrder? _ended;
  List<WirexTradeOpenOrder> _open = const <WirexTradeOpenOrder>[];

  /// The open orders' own state: they read while another call runs, one read at a time.
  final OpenOrdersRefresh _orders = OpenOrdersRefresh();
  Timer? _ordersTimer;

  /// The last read of the open orders: how many and when, or why it failed.
  String? _ordersLine;
  bool _ordersFailed = false;

  /// Moves when the identity, chain, environment, company or host changes, so a call or a read that started
  /// before shows nothing.
  int _epoch = 0;

  /// What the shown results belong to: see [TradeSession.resultsScopeOf].
  String _scope = '';

  /// Every quote this run made, in memory only, so Resume finds the quote of its own order: its transfer fee, and
  /// the terms the SDK carries the order on with.
  List<WirexTradeQuote> _madeQuotes = const <WirexTradeQuote>[];

  /// The trade the running call holds, and the [_epoch] it was taken at. The open orders read through it while the
  /// call runs: asking the session then could rebuild the trade under the call. After a Config change they do not:
  /// it is the old Config's trade, and its orders would show under the new Config.
  WirexTrade? _inUse;
  int _inUseEpoch = 0;

  /// Execute or Resume runs: the list reads on its timer even before it shows the order.
  bool _trading = false;

  @override
  void initState() {
    super.initState();
    _scope = TradeSession.resultsScopeOf(LiveConfig.instance);
    LiveConfig.instance.credentialsRevision.addListener(_configChanged);
    if (widget.isShown) _ordersShown();
  }

  @override
  void didUpdateWidget(TradeScreen old) {
    super.didUpdateWidget(old);
    if (widget.isShown == old.isShown) return;
    widget.isShown ? _ordersShown() : _ordersHidden();
  }

  @override
  void dispose() {
    _ordersHidden();
    LiveConfig.instance.credentialsRevision.removeListener(_configChanged);
    unawaited(_session.dispose());
    _symbol.dispose();
    _amount.dispose();
    _http.close();
    super.dispose();
  }

  /// A new identity, chain, environment, company or host: everything shown for the old one goes, and a call that
  /// started before shows nothing. The list reads again when the screen is next on top. Any other Config edit
  /// leaves the screen as it is.
  void _configChanged() {
    final String scope = TradeSession.resultsScopeOf(LiveConfig.instance);
    if (scope == _scope) return;
    _scope = scope;
    _epoch++;
    _orders.reset();
    _update(() {
      _account = null;
      _catalog = const <WirexTradeCatalogItem>[];
      _prices = null;
      _chart = null;
      _pricesLine = null;
      _quote = null;
      _quoteRefusal = null;
      _madeQuotes = const <WirexTradeQuote>[];
      _steps.clear();
      _ended = null;
      _status.clear();
      _open = const <WirexTradeOpenOrder>[];
      _ordersLine = null;
      _ordersFailed = false;
    });
  }

  /// The screen came on top: the list reads now, then every [OpenOrdersRefresh.interval] while a read is due.
  void _ordersShown() {
    _ordersTimer?.cancel();
    _ordersTimer = Timer.periodic(OpenOrdersRefresh.interval, (_) {
      if (_orders.isDue(tradeRunning: _trading)) unawaited(_readOrders());
    });
    unawaited(_readOrders());
  }

  void _ordersHidden() {
    _ordersTimer?.cancel();
    _ordersTimer = null;
  }

  String get _environment => LiveConfig.instance.environment;

  void _update(VoidCallback change) {
    if (mounted) setState(change);
  }

  /// Runs one call with every button disabled, and shows its failure as one line in [panel]. `live` turns false when
  /// the identity, chain, environment, company or host changes: the call's result, steps and failure then go to the
  /// log only. The screen stays busy until the call ends, so no other call rebuilds the trade under it.
  Future<void> _run(String panel, String button, Future<String?> Function(WirexTrade trade, bool Function() live) call) async {
    if (_busy) return;
    DiagLog.instance.tap('Trade: $button tapped');
    final int at = _epoch;
    bool live() => at == _epoch;
    _update(() {
      _busy = true;
      _status[panel] = '$button…';
    });
    String? outcome;
    try {
      final WirexTrade trade = await _session.current();
      // A change while the trade was built: the call would run for another identity.
      if (!live()) throw const TradeUnavailable('the Config changed: tap again');
      _inUse = trade;
      _inUseEpoch = at;
      // The login's own reason first: through the SDK it would read only as token_unavailable.
      await _session.login.accessToken();
      outcome = await call(trade, live);
    } catch (error) {
      outcome = tradeErrorLine(error);
      // The whole line, as the panel shows it: reason, step, route and HTTP status. It carries no key and no token.
      DiagLog.instance.err('Trade: $button failed: $outcome');
    }
    _inUse = null;
    final bool shown = live();
    if (!shown) DiagLog.instance.app('Trade: $button ended after a Config change, not shown');
    _update(() {
      _busy = false;
      if (shown) _status[panel] = outcome ?? '$button: done';
    });
  }

  /// The steps of a call. After a Config change they go to the log only.
  ValueChanged<WirexTradeStepEvent> _stepsFor(bool Function() live) => (WirexTradeStepEvent event) {
        DiagLog.instance.sdk('Trade step ${event.step.wire} ${event.state.wire}'
            '${event.status == null ? '' : ' status ${event.status}'}${event.reason == null ? '' : ' reason ${event.reason}'}');
        if (!live()) return;
        _update(() => _steps[event.step] = event);
        // A step of an order moves the order on: the list reads it again.
        if (event.orderId != null) unawaited(_readOrders());
      };

  /// Runs Execute or Resume: the open orders read on their timer while it runs, and once more when it ends.
  Future<void> _runTrade(String panel, String button, Future<String?> Function(WirexTrade trade, bool Function() live) call) async {
    _trading = true;
    try {
      await _run(panel, button, call);
    } finally {
      _trading = false;
      unawaited(_readOrders());
    }
  }

  Future<void> _readAccount() => _run('Account', 'Read account', (WirexTrade trade, bool Function() live) async {
        final WirexTradeAccount account = await trade.account();
        if (!live()) return null;
        _update(() => _account = account);
        final WirexTradeMoney? cash = account.cash;
        DiagLog.instance.sdk('Trade: account chain ${account.chainId}, set up ${account.isSetUp ? 'yes' : 'no'}, '
            '${account.holdings.length} holdings, cash ${cash == null ? 'none' : formatUnits(cash.units, cash.decimals)}');
        return null;
      });

  /// A pasted bearer with no key reads only: anything that signs is refused before the SDK is asked.
  bool _refuseReadOnly(String panel) {
    if (!TradeIdentity.from(LiveConfig.instance.credential).readOnly) return false;
    DiagLog.instance.app('Trade: refused, read-only');
    _update(() => _status[panel] = readOnlyLine);
    return true;
  }

  Future<void> _setUpAccount() async {
    if (_refuseReadOnly('Account')) return;
    await _setUpAccountSigned();
  }

  Future<void> _setUpAccountSigned() => _run('Account', 'Set up account', (WirexTrade trade, bool Function() live) async {
        _update(_steps.clear);
        final WirexTradeAccount account = await trade.setUpAccount(onStep: _stepsFor(live));
        if (live()) _update(() => _account = account);
        return null;
      });

  /// The host and bearer of the trade in use: the BaaS API URL and the bearer of the Config it was built from.
  Future<MarketRequest> _marketRequest() async {
    final LoginSnapshot snapshot = _session.snapshot;
    final String typed = snapshot.baasApiUrl.trim().replaceAll(RegExp(r'/+$'), '');
    if (typed.isEmpty) throw const KeyLoginException('set the BaaS API URL on the Config screen');
    return MarketRequest(
      baseUrl: typed,
      bearer: await _session.login.accessTokenFor(snapshot),
      chainId: _session.chainId,
    );
  }

  Future<void> _loadCatalog() => _run('Catalog', 'Load catalog', (WirexTrade trade, bool Function() live) async {
        final List<WirexTradeCatalogItem> catalog = await trade.catalog();
        if (!live()) return null;
        // Prices are not part of the SDK: a failed read, or no BaaS API URL to read from, leaves the catalog as it
        // is and says which read failed.
        CatalogPrices found;
        try {
          found = await loadPrices(_http, await _marketRequest(), <({String symbol, String market})>[
            for (final WirexTradeCatalogItem item in catalog) (symbol: item.symbol, market: item.market.wire),
          ]);
        } catch (error) {
          found = CatalogPrices(const <String, MarketPrice>{}, <String>[tradeErrorLine(error)]);
        }
        if (!live()) return null;
        final int priced = found.prices.values.where((MarketPrice p) => p.price != null).length;
        if (found.problems.isEmpty) {
          DiagLog.instance.sdk('market: prices for $priced of ${catalog.length}');
        } else {
          DiagLog.instance.err('market: prices for $priced of ${catalog.length}; ${found.problems.join(' · ')}');
        }
        _update(() {
          _catalog = catalog;
          _prices = found.prices;
          _pricesLine = found.problems.isEmpty ? null : 'prices: ${found.problems.join(' · ')}';
          _chart = null;
          _catalogMarket = catalog.any((WirexTradeCatalogItem i) => i.market == WirexTradeMarket.stock)
              ? WirexTradeMarket.stock
              : WirexTradeMarket.coin;
        });
        return catalog.isEmpty ? 'nothing to trade' : '${catalog.length} symbols: tap one to fill the quote and see its chart';
      });

  /// Fills the quote with [item] and shows its 30-day chart under its row.
  Future<void> _pick(WirexTradeCatalogItem item) async {
    DiagLog.instance.tap('Trade: catalog symbol picked');
    final MarketPrice? price = _prices?[marketSymbol(item.symbol)];
    final int? id = price?.id;
    _update(() {
      _symbol.text = item.symbol;
      _market = item.market;
      _chart = _prices == null
          ? null
          : (symbol: item.symbol, points: null, line: id == null ? 'no market data for ${item.symbol}' : 'loading the chart…');
    });
    if (price == null || id == null) return;
    await _run('Chart', 'Chart ${item.symbol}', (WirexTrade trade, bool Function() live) async {
      try {
        final List<PricePoint> points = await loadHistory(_http, await _marketRequest(), id, scale: price.scale);
        if (live()) _update(() => _chart = (symbol: item.symbol, points: points, line: null));
      } catch (error) {
        if (live()) _update(() => _chart = (symbol: item.symbol, points: null, line: 'chart: $error'));
      }
      return '';
    });
  }

  Future<void> _getQuote() async {
    final String symbol = _symbol.text.trim();
    // The typed decimal text, as the engine takes it: USD on a buy, the token on a sale. A decimal comma reads as a dot.
    final String typed = _amount.text.trim();
    final String amount = typedAmount(typed);
    if (amount != typed) DiagLog.instance.app('Trade: amount "$typed" read as $amount');
    // SECURITY: cap point 1, the typed buy amount, before anything is asked for.
    final String? refusal = refuseBuyAmount(
        environment: _environment, side: _side.wire, amount: amount, chainId: TradeIdentity.from(LiveConfig.instance.credential).chainId);
    String? problem = refusal;
    if (problem == null && symbol.isEmpty) problem = 'set a symbol';
    if (problem == null && amount.isEmpty) problem = 'set an amount';
    if (problem != null) {
      DiagLog.instance.tap('Trade: Get quote tapped');
      if (refusal != null) DiagLog.instance.app('Trade: quote refused by the cap');
      _update(() {
        // A refused or incomplete ask leaves nothing to execute: the last quote was for other terms. Resume still
        // finds it among the quotes this run made.
        _quote = null;
        _quoteRefusal = null;
        _status['Quote'] = problem!;
      });
      return;
    }
    await _run('Quote', 'Get quote', (WirexTrade trade, bool Function() live) async {
      _update(() {
        _quote = null;
        _quoteRefusal = null;
      });
      DiagLog.instance.sdk('Trade: quote ask ${_market.wire} ${_side.wire} $symbol amount $amount');
      final WirexTradeQuote quote = await trade.quote(market: _market, side: _side, symbol: symbol, amount: amount);
      DiagLog.instance.sdk('Trade: quote order ${shortId(quote.orderId)} in ${quote.amountIn}/${quote.tokenInDecimals} '
          'out ${quote.estimatedAmountOut} min ${quote.minimumAmountOut}/${quote.tokenOutDecimals} fee ${quote.feeAmount} '
          'transfer ${quote.transferFee ?? '-'} ${quote.executionMethod} until ${quote.validUntil}');
      if (!live()) return null;
      // SECURITY: cap point 2, the most the quote can spend in the environment and on the chain its trade was built
      // for, Circle's largest fee reserved on Arc; a refused quote leaves Execute disabled.
      final String? capped = refuseQuote(environment: _session.environment, quote: quote, chainId: _session.chainId);
      _update(() {
        _quote = quote;
        _quoteRefusal = capped;
        _madeQuotes = <WirexTradeQuote>[..._madeQuotes.where((WirexTradeQuote q) => q.orderId != quote.orderId), quote];
      });
      if (capped != null) DiagLog.instance.app('Trade: quote refused by the cap');
      return capped;
    });
  }

  Future<void> _execute() async {
    final WirexTradeQuote? quote = _quote;
    if (quote == null) return;
    if (_refuseReadOnly('Trade')) return;
    // SECURITY: cap point 3, the same check again at Execute, for the trade the quote was made on.
    final String? capped = refuseQuote(environment: _session.environment, quote: quote, chainId: _session.chainId);
    if (capped != null) {
      DiagLog.instance.app('Trade: execute refused by the cap');
      _update(() => _status['Trade'] = capped);
      return;
    }
    await _runTrade('Trade', 'Execute', (WirexTrade trade, bool Function() live) async {
      _update(() {
        _steps.clear();
        _ended = null;
      });
      final WirexTradeOrder order = await trade.execute(quote, onStep: _stepsFor(live));
      if (live()) _update(() => _ended = order);
      DiagLog.instance.sdk('Trade: order ended ${order.status}');
      return 'order ${order.status}';
    });
  }

  /// Reads the open orders once, apart from the screen's one call at a time: one read at a time, and one more
  /// after it when something asked while it ran. A failed read keeps the list as it was. [manual] is the tap: it
  /// logs even a line that did not change, and shows why there is no trade.
  Future<void> _readOrders({bool manual = false}) async {
    if (manual) DiagLog.instance.tap('Trade: Load open orders tapped');
    if (!_orders.begin()) return;
    final int at = _epoch;
    _update(() {});
    int? listed;
    String? line;
    bool failed = false;
    try {
      // While a call runs, its own trade; null while it is still getting one: the next step or tick reads. A call
      // that started before a Config change holds the old Config's trade: the list does not read through it.
      final bool oldConfig = _busy && _inUse != null && _inUseEpoch != at;
      if (oldConfig && manual) line = 'a call for the previous Config runs: tap again when it ends';
      final WirexTrade? trade = _busy ? (oldConfig ? null : _inUse) : await _session.current();
      if (trade != null) {
        await _session.login.accessToken();
        final List<WirexTradeOpenOrder> open = await trade.openOrders();
        if (at == _epoch) {
          listed = open.length;
          line = OpenOrdersRefresh.readLine(open.length, DateTime.now());
          final String? logged = _orders.logLine(
              'Trade: ${open.length} open orders${open.map((WirexTradeOpenOrder o) => '; ${shortId(o.orderId)} '
                  '${o.side.wire} ${o.status} next ${o.nextStep?.wire ?? '-'}').join()}',
              force: manual);
          if (logged != null) DiagLog.instance.sdk(logged);
          _update(() => _open = open);
        }
      }
    } on TradeUnavailable catch (error) {
      // No trade yet: the identity lines above say which field is missing, so only the tap shows it here.
      if (manual) {
        line = error.message;
        failed = true;
      }
    } catch (error) {
      final String reason = tradeErrorLine(error);
      final String? logged = _orders.logLine('Trade: open orders failed: $reason', force: manual);
      if (logged != null) DiagLog.instance.err(logged);
      line = '$reason · ${OpenOrdersRefresh.clock(DateTime.now())}';
      failed = true;
    }
    final bool again = _orders.end(listed: listed);
    _update(() {
      if (line != null && at == _epoch) {
        _ordersLine = line;
        _ordersFailed = failed;
      }
    });
    if (again && mounted) unawaited(_readOrders());
  }

  Future<void> _resume(WirexTradeOpenOrder order) async {
    if (_refuseReadOnly('Open orders')) return;
    final WirexTradeQuote? quote = _madeQuoteFor(order.orderId);
    // SECURITY: cap point 4, before Resume: the terms of the quote that made the order when this run holds it, with
    // Circle's largest fee reserved while an Arc funding is ahead (see refuseResume).
    final String? capped = refuseResume(
      environment: _session.environment,
      order: order,
      nextStep: order.nextStep,
      heldQuote: quote,
      chainId: _session.chainId,
    );
    if (capped != null) {
      DiagLog.instance.app('Trade: resume refused by the cap');
      _update(() => _status['Open orders'] = capped);
      return;
    }
    await _runTrade('Open orders', 'Resume', (WirexTrade trade, bool Function() live) async {
      _update(() {
        _steps.clear();
        _ended = null;
      });
      final WirexTradeOrder ended = await trade.resume(order.orderId, quote: quote, onStep: _stepsFor(live));
      if (live()) _update(() => _ended = ended);
      DiagLog.instance.sdk('Trade: order ended ${ended.status}');
      return 'order ${ended.status}';
    });
  }

  /// Who signs or reads, where, and the pasted bearer. An address shows; a key or a token never does.
  List<String> _identityLines() {
    final LiveConfig config = LiveConfig.instance;
    final TradeIdentity identity = TradeIdentity.from(config.credential);
    final String companyId = config.credential('companyId');
    return <String>[
      'Environment ${config.environment} · chain ${identity.chainId.isEmpty ? '—' : identity.chainId}'
          '${identity.bearerPasted ? '' : ' · company ${companyId.isEmpty ? '—' : companyId}'}',
      if (identity.signer == null) 'Signer: ${identity.problem ?? 'ownerKey or a bearer'} — set it on the Config screen',
      ...identity.summary(),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final LiveConfig config = LiveConfig.instance;
    final WirexTradeQuote? quote = _quote;
    final WirexTradeOrder? ended = _ended;
    return ListView(
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      padding: const EdgeInsets.all(16),
      children: <Widget>[
        Text(_identityLines().join('\n'), style: const TextStyle(fontSize: 12)),
        if (config.environment == 'production')
          const Padding(
            padding: EdgeInsets.only(top: 4),
            child: Text('Production: real money. The screen refuses a trade worth more than $productionCapUsd USD.',
                style: TextStyle(fontSize: 12, color: Colors.orange)),
          ),
        _panel(
          'Account',
          "The main account's chain, both addresses, and whether the investment account is ready",
          <Widget>[
            _button('Read account', _readAccount),
            _button('Set up account', _setUpAccount),
          ],
          body: _accountBody(),
        ),
        _panel(
          'Catalog',
          "Stock and coin symbols, with Wirex's price and the 24-hour change. A company with its own tokens lists no coins. "
              'Tap one to quote it and to see its 30-day chart. The numbers come from the BaaS API (rates, tokens and the '
              'markets route), not from the SDK.',
          <Widget>[_button('Load catalog', _loadCatalog)],
          body: <Widget>[
            if (_catalog.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Wrap(spacing: 8, children: <Widget>[
                  for (final WirexTradeMarket m in WirexTradeMarket.values)
                    ChoiceChip(
                      label: Text('${m == WirexTradeMarket.stock ? 'stocks' : 'coins'} · '
                          '${_catalog.where((WirexTradeCatalogItem i) => i.market == m).length}'),
                      selected: _catalogMarket == m,
                      onSelected: (_) {
                        DiagLog.instance.tap('Trade: catalog filter ${m.wire}');
                        _update(() => _catalogMarket = m);
                      },
                    ),
                ]),
              ),
            if (_pricesLine != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: SelectableText(_pricesLine!, style: const TextStyle(fontSize: 12, color: Colors.pinkAccent)),
              ),
            for (final WirexTradeCatalogItem item in _catalog.where((WirexTradeCatalogItem i) => i.market == _catalogMarket)) ...<Widget>[
              _symbolRow(item),
              if (_chart?.symbol == item.symbol && _chart?.points != null) _PriceChart(symbol: item.symbol, points: _chart!.points!),
              if (_chart?.symbol == item.symbol && _chart?.line != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(8, 4, 8, 8),
                  child: SelectableText(_chart!.line!, style: const TextStyle(fontSize: 12)),
                ),
            ],
          ],
        ),
        _panel(
          'Quote',
          'Market, side, symbol and amount go in. Amounts, fee and expiry come back.',
          <Widget>[_button('Get quote', _getQuote)],
          inputs: <Widget>[
            _choice<WirexTradeMarket>(WirexTradeMarket.values, _market, (WirexTradeMarket v) => _update(() => _market = v)),
            const SizedBox(height: 8),
            _choice<WirexTradeSide>(WirexTradeSide.values, _side, (WirexTradeSide v) => _update(() => _side = v)),
            const SizedBox(height: 8),
            TextField(
              controller: _symbol,
              autocorrect: false,
              textCapitalization: TextCapitalization.characters,
              decoration: const InputDecoration(labelText: 'Symbol', isDense: true),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _amount,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: InputDecoration(
                labelText: _side == WirexTradeSide.buy ? 'Amount, USD' : 'Amount, in the token',
                isDense: true,
              ),
            ),
          ],
          body: quote == null ? const <Widget>[] : _quoteBody(quote),
        ),
        _panel(
          'Trade',
          'Every step and its status, until the order ends',
          <Widget>[_button('Execute', quote == null || _quoteRefusal != null ? null : _execute)],
          body: <Widget>[
            if (_steps.isNotEmpty) _stepsTable(),
            if (ended != null) ..._orderLines(ended),
          ],
        ),
        _panel(
          'Open orders',
          'Orders that have not ended, to carry on after the app is killed. An ended order is not listed. The list '
              'reads by itself: when the screen opens, at each step of Execute or Resume, when they end, and every '
              '${OpenOrdersRefresh.interval.inSeconds} seconds while it shows an order or a trade runs.',
          <Widget>[
            // Not held by the screen's one call at a time: it reads while Execute or Resume runs.
            FilledButton(
              onPressed: _orders.isLoading ? null : () => unawaited(_readOrders(manual: true)),
              child: const Text('Load open orders'),
            ),
          ],
          body: <Widget>[
            if (_ordersLine != null)
              SelectableText(_ordersLine!, style: TextStyle(fontSize: 12, color: _ordersFailed ? Colors.pinkAccent : null)),
            for (final WirexTradeOpenOrder order in _open)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Row(children: <Widget>[
                  Expanded(
                    child: Text(
                      '${order.side.wire} ${order.market.wire} · ${order.status} · next ${order.nextStep?.wire ?? '—'}\n'
                      'worth ${formatCents(orderWorthCents(order))} · '
                      'created ${order.createdAt ?? '—'} · updated ${order.updatedAt ?? '—'}',
                      style: const TextStyle(fontSize: 12),
                    ),
                  ),
                  _button('Resume', () => _resume(order)),
                ]),
              ),
          ],
        ),
      ],
    );
  }

  List<Widget> _accountBody() {
    final WirexTradeAccount? account = _account;
    if (account == null) return const <Widget>[];
    final WirexTradeMoney? cash = account.cash;
    return <Widget>[
      _lines(<String>[
        'Chain ${account.chainId}',
        'Main account ${account.mainAccount}',
        'Investment account ${account.investmentAccount ?? '—'}',
        'Set up: ${account.isSetUp ? 'yes' : 'no'}',
        'Cash ${cash == null ? '—' : '${formatUnits(cash.units, cash.decimals)} USDC'}',
        for (final WirexTradeHolding holding in account.holdings)
          '${holding.symbol}: ${holding.sharesShown ?? formatUnits(holding.units, holding.decimals)}'
              ' · ${holding.valueCents == null ? '—' : '${holding.valueCents} USD'}',
      ]),
      const SizedBox(height: 8),
      _holdingsChart(account),
    ];
  }

  /// The quote this run made for [orderId], or null.
  WirexTradeQuote? _madeQuoteFor(String orderId) {
    for (final WirexTradeQuote made in _madeQuotes) {
      if (made.orderId == orderId) return made;
    }
    return null;
  }

  /// One row of the list: the symbol, the market, the price and the 24-hour change.
  Widget _symbolRow(WirexTradeCatalogItem item) {
    final MarketPrice? price = _prices?[marketSymbol(item.symbol)];
    final double? change = price?.change24h;
    final bool chosen = _symbol.text == item.symbol && _market == item.market;
    return Material(
      color: chosen ? Theme.of(context).colorScheme.primary.withValues(alpha: 0.12) : Colors.transparent,
      borderRadius: BorderRadius.circular(8),
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: _busy ? null : () => _pick(item),
        child: Semantics(
          button: true,
          // The row's own texts are replaced, so the label carries all of them: a screen reader reads the numbers too.
          label: '${item.symbol} ${item.market.wire}, ${showPrice(price?.price)}, ${showChange(change)}',
          excludeSemantics: true,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
            child: Row(children: <Widget>[
              SizedBox(width: 80, child: Text(item.symbol, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700))),
              SizedBox(width: 44, child: Text(item.market.wire, style: const TextStyle(fontSize: 12))),
              Expanded(child: Text(showPrice(price?.price), textAlign: TextAlign.right, style: const TextStyle(fontSize: 13))),
              SizedBox(
                width: 68,
                child: Text(
                  showChange(change),
                  textAlign: TextAlign.right,
                  style: TextStyle(fontSize: 12, color: change == null ? null : (change < 0 ? Colors.pinkAccent : Colors.green)),
                ),
              ),
            ]),
          ),
        ),
      ),
    );
  }

  /// The investment account as bars of USD value: each holding, largest first, then the cash. It draws
  /// `account()` and nothing else, as a partner's app can.
  Widget _holdingsChart(WirexTradeAccount account) {
    final WirexTradeMoney? cash = account.cash;
    final List<HoldingsBar> bars = holdingsBars(
      <({String symbol, String? valueCents})>[
        for (final WirexTradeHolding holding in account.holdings) (symbol: holding.symbol, valueCents: holding.valueCents),
      ],
      cash == null ? null : (units: cash.units, decimals: cash.decimals),
    );
    BigInt largest = BigInt.zero;
    for (final HoldingsBar bar in bars) {
      final BigInt? cents = bar.cents;
      if (cents != null && cents > largest) largest = cents;
    }
    final String? note = holdingsNote(bars);
    if (note != null || largest == BigInt.zero) {
      return Text(note ?? 'no holdings and no cash yet', style: const TextStyle(fontSize: 12));
    }
    return Column(children: <Widget>[
      for (final HoldingsBar bar in bars)
        Semantics(
          label: '${bar.name} ${showUsd(bar.cents)}',
          excludeSemantics: true,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 3),
            child: Row(children: <Widget>[
              SizedBox(width: 64, child: Text(bar.name, style: const TextStyle(fontSize: 12))),
              Expanded(
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(5),
                  // Display only: a share of the widest bar, in whole per mille.
                  child: LinearProgressIndicator(
                      value: bar.cents == null ? 0 : (bar.cents! * BigInt.from(1000) ~/ largest).toInt() / 1000, minHeight: 10),
                ),
              ),
              SizedBox(
                width: 104,
                child: Text(showUsd(bar.cents), textAlign: TextAlign.right, style: const TextStyle(fontSize: 12)),
              ),
            ]),
          ),
        ),
    ]);
  }

  List<Widget> _quoteBody(WirexTradeQuote quote) {
    // A stock's shares are at the stock token's decimals: what a buy gets, or what a sale spends.
    final int shareDecimals = quote.side == WirexTradeSide.buy ? quote.tokenOutDecimals : quote.tokenInDecimals;
    return <Widget>[
      _lines(<String>[
        'Order ${quote.orderId} · ${quote.side.wire} ${quote.symbol} · ${quote.executionMethod}',
        'In ${formatUnits(quote.amountIn, quote.tokenInDecimals)}',
        'Out about ${formatUnits(quote.estimatedAmountOut, quote.tokenOutDecimals)}, '
            'at least ${formatUnits(quote.minimumAmountOut, quote.tokenOutDecimals)}',
        if (quote.estimatedShares != null) 'Shares about ${formatUnits(quote.estimatedShares!, shareDecimals)}',
        'Fee ${quote.feeAmount} (base units)'
            '${quote.transferFee == null ? '' : ' · transfer fee ${formatUnits(quote.transferFee!, 6)} USDC'}',
        'Worth ${formatCents(quoteWorthCents(quote))}',
        // On Arc the SDK reads Circle's fee again at funding: the cap counts the largest fee it accepts.
        if (quoteCeilingCents(quote, chainId: _session.chainId) != quoteWorthCents(quote))
          "At most ${formatCents(quoteCeilingCents(quote, chainId: _session.chainId))}: Circle's fee is read again at funding, up to 5 USDC",
        'Valid until ${quote.validUntil} · sign by ${quote.signBy}',
      ]),
      if (_quoteRefusal != null) Text(_quoteRefusal!, style: const TextStyle(fontSize: 12, color: Colors.red)),
    ];
  }

  Widget _stepsTable() => Table(
        columnWidths: const <int, TableColumnWidth>{0: IntrinsicColumnWidth(), 1: IntrinsicColumnWidth()},
        children: <TableRow>[
          const TableRow(children: <Widget>[
            _Cell('step', bold: true),
            _Cell('state', bold: true),
            _Cell('status · reason · tx', bold: true),
          ]),
          for (final WirexTradeStepEvent event in _steps.values)
            TableRow(children: <Widget>[
              _Cell(event.step.wire),
              _Cell(event.state.wire),
              _Cell(<String>[
                ?event.status,
                ?event.reason,
                if (event.transactionHash != null) _short(event.transactionHash!),
              ].join(' · ')),
            ]),
        ],
      );

  List<Widget> _orderLines(WirexTradeOrder order) => <Widget>[
        const SizedBox(height: 8),
        _lines(<String>[
          'Order ${order.orderId}: ${order.status}${order.statusReason == null ? '' : ' (${order.statusReason})'}',
          'Out ${formatUnits(order.amountOut, order.tokenOutDecimals)}${order.shares == null ? '' : ' · shares ${order.shares}'}',
          'Refunded ${formatUnits(order.refundedAmount, order.tokenInDecimals)}',
          'Tx ${order.transactionHash == null ? '—' : _short(order.transactionHash!)}',
          'Created ${order.createdAt ?? '—'} · updated ${order.updatedAt ?? '—'}',
        ]),
      ];

  static String _short(String hash) =>
      hash.length > 14 ? '${hash.substring(0, 8)}…${hash.substring(hash.length - 4)}' : hash;

  Widget _lines(List<String> lines) => SelectableText(lines.join('\n'), style: const TextStyle(fontSize: 12));

  Widget _panel(
    String title,
    String hint,
    List<Widget> buttons, {
    List<Widget> inputs = const <Widget>[],
    List<Widget> body = const <Widget>[],
  }) =>
      Card(
        margin: const EdgeInsets.only(top: 16),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Text(title, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
              const SizedBox(height: 2),
              Text(hint, style: const TextStyle(fontSize: 12)),
              const SizedBox(height: 10),
              ...inputs,
              if (inputs.isNotEmpty) const SizedBox(height: 10),
              Wrap(spacing: 8, runSpacing: 8, children: buttons),
              if (_status[title] != null)
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: SelectableText(_status[title]!, style: const TextStyle(fontSize: 12)),
                ),
              if (body.isNotEmpty) const SizedBox(height: 8),
              ...body,
            ],
          ),
        ),
      );

  /// Disabled while any call runs, or when [onPressed] is null.
  Widget _button(String label, VoidCallback? onPressed) =>
      FilledButton(onPressed: _busy ? null : onPressed, child: Text(label));

  Widget _choice<T extends Enum>(List<T> values, T selected, ValueChanged<T> onChanged) => SegmentedButton<T>(
        segments: <ButtonSegment<T>>[
          for (final T value in values) ButtonSegment<T>(value: value, label: Text(value.name)),
        ],
        selected: <T>{selected},
        onSelectionChanged: _busy ? null : (Set<T> picked) => onChanged(picked.first),
      );
}

class _Cell extends StatelessWidget {
  const _Cell(this.text, {this.bold = false});
  final String text;
  final bool bold;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(right: 10, bottom: 4),
        child: Text(text, style: TextStyle(fontSize: 12, fontWeight: bold ? FontWeight.w700 : null)),
      );
}

/// A line through the daily closes of one symbol, with the low, the high and the change over the period.
class _PriceChart extends StatelessWidget {
  const _PriceChart({required this.symbol, required this.points});

  final String symbol;
  final List<PricePoint> points;

  @override
  Widget build(BuildContext context) {
    final ChartSummary? summary = chartSummary(points);
    if (summary == null) {
      return Padding(
          padding: const EdgeInsets.only(top: 8), child: Text('No price history for $symbol.', style: const TextStyle(fontSize: 12)));
    }
    final String change = showChange(summary.changePct);
    final Color color = (summary.changePct ?? 0) < 0 ? Colors.pinkAccent : Colors.green;
    return Semantics(
      // The texts below are replaced, so the label carries them: the change, and the low, high and last prices.
      label: '$symbol $chartDays days $change, low ${showPrice(summary.low)}, high ${showPrice(summary.high)}, '
          'last ${showPrice(summary.last)}',
      excludeSemantics: true,
      child: Padding(
        padding: const EdgeInsets.only(top: 10),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: <Widget>[
          Text('$symbol · $chartDays days · $change', style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
          const SizedBox(height: 8),
          SizedBox(height: 120, child: CustomPaint(painter: _LinePainter(<double>[for (final PricePoint p in points) p.close], color))),
          const SizedBox(height: 8),
          Text('low ${showPrice(summary.low)} · high ${showPrice(summary.high)} · last ${showPrice(summary.last)}',
              style: const TextStyle(fontSize: 12)),
        ]),
      ),
    );
  }
}

class _LinePainter extends CustomPainter {
  _LinePainter(this.closes, this.color);

  final List<double> closes;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final double low = closes.reduce((double a, double b) => a < b ? a : b);
    final double high = closes.reduce((double a, double b) => a > b ? a : b);
    final double span = high - low == 0 ? 1 : high - low;
    final Path path = Path();
    for (int index = 0; index < closes.length; index++) {
      final Offset point =
          Offset(size.width * index / (closes.length - 1), 1 + (size.height - 2) * (1 - (closes[index] - low) / span));
      index == 0 ? path.moveTo(point.dx, point.dy) : path.lineTo(point.dx, point.dy);
    }
    canvas.drawPath(
        path,
        Paint()
          ..color = color
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..strokeJoin = StrokeJoin.round);
  }

  @override
  bool shouldRepaint(_LinePainter old) => old.closes != closes || old.color != color;
}
