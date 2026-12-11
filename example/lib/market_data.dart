// Prices, the 24-hour change and a 30-day chart for the catalog, from the Wirex BaaS API, with the same bearer as
// the Trade screen. This is NOT part of the SDK: the SDK gives symbols, not prices.
//
// - `GET /api/v1/rates`: Wirex's own price of each token, the one a trade uses. A stock's row also carries its
//   multiplier, the shares one token stands for.
// - `GET /api/v1/config/tokens` on Base, the chain the SDK's catalog reads: each token's `default_symbol`, the asset
//   it follows (ABTC follows BTC), and its type.
// - `GET /api/v1/markets/...`: market data in CoinMarketCap's format.
//   `v3/cryptocurrency/quotes/latest` gives the 24-hour change, by symbol; `v2/cryptocurrency/ohlcv/historical` the
//   daily closes, by CoinMarketCap id. The route refuses more than 100 symbols in one request.
import 'dart:convert';
import 'dart:math' as math;

import 'package:http/http.dart' as http;

const String quotesPath = '/api/v1/markets/v3/cryptocurrency/quotes/latest';
const String historyPath = '/api/v1/markets/v2/cryptocurrency/ohlcv/historical';
const String ratesPath = '/api/v1/rates';
const String tokensPath = '/api/v1/config/tokens';

/// The SDK's catalog reads Base's tokens, whatever the chain of the account.
const String catalogChain = '8453';

/// Symbols per request: the markets route refuses more than 100, and a short URL keeps the rates read safe.
const int chunkSize = 50;
const int chartDays = 30;

/// One catalog row's market numbers.
class MarketPrice {
  const MarketPrice({required this.price, required this.change24h, required this.id, this.scale = 1});

  /// USD for one token, from `/api/v1/rates`; null when Wirex has no rate.
  final double? price;

  /// The 24-hour change in percent, from CoinMarketCap; null with no listing.
  final double? change24h;

  /// CoinMarketCap's id for the chart; null with no listing.
  final int? id;

  /// What the chart's closes are multiplied by: a stock's shares per token, as CoinMarketCap prices a share.
  final double scale;

  @override
  bool operator ==(Object other) =>
      other is MarketPrice && other.price == price && other.change24h == change24h && other.id == id && other.scale == scale;

  @override
  int get hashCode => Object.hash(price, change24h, id, scale);

  @override
  String toString() => 'MarketPrice($price, $change24h, $id, $scale)';
}

/// What `/api/v1/config/tokens` says of a token.
class TokenInfo {
  const TokenInfo(this.type, this.defaultSymbol);

  final String type;
  final String defaultSymbol;
}

class Rate {
  const Rate(this.ask, this.multiplier);

  final double? ask;
  final double? multiplier;
}

class Quote {
  const Quote(this.id, this.price, this.change24h);

  final int id;
  final double? price;
  final double? change24h;
}

class PricePoint {
  const PricePoint(this.time, this.close);

  final DateTime time;
  final double close;
}

class ChartSummary {
  const ChartSummary({required this.low, required this.high, required this.first, required this.last, required this.changePct});

  final double low;
  final double high;
  final double first;
  final double last;

  /// The change from the first close to the last, in percent; null when the first close is 0.
  final double? changePct;
}

class MarketException implements Exception {
  const MarketException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Keys are upper case: CoinMarketCap and the rates read compare symbols without case.
String marketSymbol(String symbol) => symbol.trim().toUpperCase();

/// The rates route checks each ticker against `^[A-Za-z0-9]{2,10}/[A-Za-z0-9]{2,10}$`; one bad ticker fails the read.
bool _rateable(String symbol) => RegExp(r'^[A-Za-z0-9]{2,10}$').hasMatch(symbol);

/// CoinMarketCap fails a whole request on a symbol with other characters.
bool _listable(String symbol) => RegExp(r'^[A-Za-z0-9]{1,20}$').hasMatch(symbol);

List<List<T>> _chunks<T>(List<T> list, int size) =>
    <List<T>>[for (int i = 0; i < list.length; i += size) list.sublist(i, math.min(i + size, list.length))];

/// `data` from CoinMarketCap's envelope. A `status.error_code` other than 0 is an error; it comes as a number or text.
Object? openEnvelope(Object? body) {
  if (body is! Map) throw const MarketException('market data: the answer is not an object');
  final Object? status = body['status'];
  final int code = status is Map ? int.tryParse('${status['error_code'] ?? 0}') ?? 0 : 0;
  if (code != 0) {
    final Object? message = status is Map ? status['error_message'] : null;
    throw MarketException('market data: $code ${message is String && message.isNotEmpty ? message : 'no message'}');
  }
  return body['data'];
}

double? _number(Object? value) => value is num && value.isFinite ? value.toDouble() : null;

/// The USD values of an entry. v3 lists the conversions; v1 and v2 key them by currency.
Map<dynamic, dynamic>? _usd(Object? quote) {
  if (quote is List) {
    for (final Object? conversion in quote) {
      if (conversion is Map && conversion['symbol'] == 'USD') return conversion;
    }
    return null;
  }
  final Object? usd = quote is Map ? quote['USD'] : null;
  return usd is Map ? usd : null;
}

/// Entries of `data`: v3 sends a list; v1 and v2 key it by symbol, each key with one listing or a list of them.
List<Map<dynamic, dynamic>> _entries(Object? data) {
  if (data is List) return data.whereType<Map<dynamic, dynamic>>().toList();
  if (data is! Map) return const <Map<dynamic, dynamic>>[];
  return <Map<dynamic, dynamic>>[
    for (final Object? value in data.values)
      if (value is List) ...value.whereType<Map<dynamic, dynamic>>() else if (value is Map) value,
  ];
}

/// The rows of a Wirex list answer: `{data: [...]}` or the list itself.
List<Map<dynamic, dynamic>> _rows(Object? body) {
  final Object? data = body is Map ? body['data'] : body;
  return data is List ? data.whereType<Map<dynamic, dynamic>>().toList() : const <Map<dynamic, dynamic>>[];
}

/// CoinMarketCap's quote of each symbol, by upper-case symbol. When a symbol names several listings, the one with the
/// best rank wins; a listing with no rank comes last.
Map<String, Quote> readQuotes(Object? body) {
  final Map<String, (double, Quote)> best = <String, (double, Quote)>{};
  for (final Map<dynamic, dynamic> entry in _entries(openEnvelope(body))) {
    final double? id = _number(entry['id']);
    final Object? name = entry['symbol'];
    if (id == null || name is! String) continue;
    final double rank = _number(entry['cmc_rank']) ?? double.maxFinite;
    final Map<dynamic, dynamic>? usd = _usd(entry['quote']);
    final Quote quote = Quote(id.toInt(), _number(usd?['price']), _number(usd?['percent_change_24h']));
    final String key = marketSymbol(name);
    final (double, Quote)? held = best[key];
    if (held == null || rank < held.$1) best[key] = (rank, quote);
  }
  return best.map((String key, (double, Quote) value) => MapEntry<String, Quote>(key, value.$2));
}

/// `/api/v1/rates`: each ticker's USD ask and, for a stock, its multiplier, by upper-case symbol.
Map<String, Rate> readRates(Object? body) {
  final Map<String, Rate> rates = <String, Rate>{};
  for (final Map<dynamic, dynamic> row in _rows(body)) {
    final Object? ticker = row['ticker'];
    if (ticker is! String) continue;
    final List<String> parts = ticker.split('/');
    if (parts.length != 2 || parts[0].isEmpty || parts[1] != 'USD') continue;
    double? ask = _number(row['ask']);
    final Object? precise = row['ask_precise'];
    final double? decimals = _number(row['decimals']);
    if (ask == null && precise is String && RegExp(r'^\d+$').hasMatch(precise) && decimals != null) {
      ask = double.parse(precise) / math.pow(10, decimals);
    }
    rates[marketSymbol(parts[0])] = Rate(ask, _number(row['multiplier']));
  }
  return rates;
}

/// `/api/v1/config/tokens`: each token's type and the asset it follows, by upper-case symbol.
Map<String, TokenInfo> readTokens(Object? body) {
  final Map<String, TokenInfo> tokens = <String, TokenInfo>{};
  for (final Map<dynamic, dynamic> row in _rows(body)) {
    final Object? symbol = row['symbol'];
    if (symbol is! String) continue;
    final Object? type = row['token_type'];
    final Object? def = row['default_symbol'];
    tokens[marketSymbol(symbol)] = TokenInfo(type is String ? type : '', def is String && def.isNotEmpty ? def : symbol);
  }
  return tokens;
}

/// The symbol to ask CoinMarketCap for, or null for none. A stock is listed under its own symbol (AMZNc). A
/// derivative follows its `default_symbol` (ABTC is BTC). A stable derivative follows a fiat currency (ANZD is NZD),
/// which CoinMarketCap would match to an unrelated coin, so it gets none. With no token config, only a stock is asked
/// for: a coin's own symbol (ABTC) names another coin there.
String? cmcSymbolFor(String symbol, TokenInfo? info, String market) {
  if (info == null) return market == 'stock' ? marketSymbol(symbol) : null;
  if (info.type == 'DerivativeStable') return null;
  if (info.type == 'Stock') return marketSymbol(symbol);
  return marketSymbol(info.defaultSymbol);
}

/// The daily closes, oldest first. `data` is the series itself, or the series keyed by the id.
List<PricePoint> readHistory(Object? body, int id) {
  final Object? data = openEnvelope(body);
  Object? series = data;
  if (data is Map && data.containsKey('$id')) {
    final Object? keyed = data['$id'];
    series = keyed is List && keyed.isNotEmpty ? keyed.first : keyed;
  }
  final Object? quotes = series is Map ? series['quotes'] : null;
  final List<PricePoint> points = <PricePoint>[];
  for (final Object? row in quotes is List ? quotes : const <Object?>[]) {
    if (row is! Map) continue;
    final Object? stamp = row['time_close'] ?? row['time_open'];
    final DateTime? time = stamp is String ? DateTime.tryParse(stamp) : null;
    final double? close = _number(_usd(row['quote'])?['close']);
    if (time != null && close != null) points.add(PricePoint(time, close));
  }
  return points..sort((PricePoint a, PricePoint b) => a.time.compareTo(b.time));
}

ChartSummary? chartSummary(List<PricePoint> points) {
  if (points.length < 2) return null;
  final List<double> closes = <double>[for (final PricePoint p in points) p.close];
  final double first = closes.first;
  final double last = closes.last;
  return ChartSummary(
    low: closes.reduce(math.min),
    high: closes.reduce(math.max),
    first: first,
    last: last,
    changePct: first == 0 ? null : (last - first) / first * 100,
  );
}

/// Display only: a price in USD with 4 decimals, and 9 below 0.001.
String showPrice(double? price) {
  if (price == null) return '—';
  final List<String> parts = price.toStringAsFixed(price.abs() < 0.001 ? 9 : 4).split('.');
  final String whole = parts[0].replaceAllMapped(RegExp(r'\B(?=(\d{3})+(?!\d))'), (Match m) => ',');
  return '$whole.${parts[1]} USD';
}

/// Display only: "+1.23%" or "-0.40%".
String showChange(double? pct) => pct == null ? '—' : '${pct >= 0 ? '+' : ''}${pct.toStringAsFixed(2)}%';

class MarketRequest {
  const MarketRequest({required this.baseUrl, required this.bearer, required this.chainId});

  /// The BaaS API host, https, with no path.
  final String baseUrl;
  final String bearer;
  final String chainId;
}

/// The URL of a GET. `query` is a list, so a key can repeat: the rates read takes one `tickers` per ticker.
Uri marketUri(MarketRequest request, String path, List<(String, String)> query) {
  final String base = request.baseUrl.trim().replaceAll(RegExp(r'/+$'), '');
  // SECURITY: https only, because the bearer goes to whatever host is typed on the Config screen.
  if (!base.startsWith('https://')) throw const MarketException('Set an https BaaS API URL on the Config screen');
  final String search = query.map(((String, String) q) => '${q.$1}=${Uri.encodeQueryComponent(q.$2)}').join('&');
  return Uri.parse('$base$path${search.isEmpty ? '' : '?$search'}');
}

/// How long one market read may take before it counts as failed.
const Duration marketTimeout = Duration(seconds: 20);

Future<Object?> _getJson(http.Client client, MarketRequest request, String path, List<(String, String)> query,
    {String? chainId}) async {
  final String chain = chainId ?? request.chainId;
  // A read that never ends would hold Load catalog and the chart: it fails after [marketTimeout] instead.
  final http.Response response = await client.get(marketUri(request, path, query), headers: <String, String>{
    'Authorization': 'Bearer ${request.bearer}',
    if (chain.isNotEmpty) 'X-Chain-Id': chain,
  }).timeout(marketTimeout,
      onTimeout: () => throw MarketException(
          'GET ${path.replaceFirst('/api/v1', '')}: no answer in ${marketTimeout.inSeconds} s'));
  Object? body;
  try {
    body = jsonDecode(response.body);
  } on FormatException {
    body = null;
  }
  if (response.statusCode < 200 || response.statusCode > 299) {
    final Object? reason = body is Map ? body['error_reason'] : null;
    throw MarketException(
        'GET ${path.replaceFirst('/api/v1', '')} → HTTP ${response.statusCode}${reason is String ? ' ($reason)' : ''}');
  }
  return body;
}

/// The market numbers of the catalog and the reads that failed.
class CatalogPrices {
  const CatalogPrices(this.prices, this.problems);

  /// By upper-case symbol; every symbol has a row, with nulls for what is unknown.
  final Map<String, MarketPrice> prices;

  /// One line per read that failed. The other reads still count.
  final List<String> problems;
}

/// The market numbers of the catalog's symbols. Three reads, each on its own: a failed one leaves its numbers out and
/// adds a line to `problems`.
Future<CatalogPrices> loadPrices(http.Client client, MarketRequest request, List<({String symbol, String market})> items) async {
  final List<String> problems = <String>[];
  final List<String> symbols = <String>{
    for (final ({String symbol, String market}) item in items)
      if (item.symbol.trim().isNotEmpty) item.symbol.trim(),
  }.toList();
  if (symbols.isEmpty) return CatalogPrices(const <String, MarketPrice>{}, problems);
  final Map<String, String> marketOf = <String, String>{
    for (final ({String symbol, String market}) item in items) marketSymbol(item.symbol): item.market,
  };

  Map<String, TokenInfo> tokens = <String, TokenInfo>{};
  try {
    tokens = readTokens(await _getJson(client, request, tokensPath, const <(String, String)>[], chainId: catalogChain));
  } catch (error) {
    problems.add('tokens: $error');
  }

  final Map<String, Rate> rates = <String, Rate>{};
  for (final List<String> part in _chunks(symbols.where(_rateable).toList(), chunkSize)) {
    try {
      rates.addAll(readRates(await _getJson(client, request, ratesPath, <(String, String)>[
        for (final String s in part) ('tickers', '$s/USD'),
      ])));
    } catch (error) {
      problems.add('rates: $error');
    }
  }

  final Map<String, String> cmcSymbols = <String, String>{};
  for (final String symbol in symbols) {
    final String key = marketSymbol(symbol);
    final String? cmc = cmcSymbolFor(symbol, tokens[key], marketOf[key] ?? 'coin');
    if (cmc != null && _listable(cmc)) cmcSymbols[key] = cmc;
  }
  final Map<String, Quote> quotes = <String, Quote>{};
  for (final List<String> part in _chunks(cmcSymbols.values.toSet().toList(), chunkSize)) {
    try {
      quotes.addAll(readQuotes(await _getJson(client, request, quotesPath, <(String, String)>[
        ('symbol', part.join(',')),
        ('convert', 'USD'),
        ('skip_invalid', 'true'),
      ])));
    } catch (error) {
      problems.add('market data: $error');
    }
  }

  final Map<String, MarketPrice> prices = <String, MarketPrice>{};
  for (final String symbol in symbols) {
    final String key = marketSymbol(symbol);
    final Rate? rate = rates[key];
    final String? cmc = cmcSymbols[key];
    final Quote? quote = cmc == null ? null : quotes[cmc];
    final double? multiplier = rate?.multiplier;
    prices[key] = MarketPrice(
      price: rate?.ask,
      change24h: quote?.change24h,
      id: quote?.id,
      scale: marketOf[key] == 'stock' && multiplier != null && multiplier > 0 ? multiplier : 1,
    );
  }
  return CatalogPrices(prices, problems.toSet().toList());
}

/// The last 30 daily closes of one listing, times `scale`.
Future<List<PricePoint>> loadHistory(http.Client client, MarketRequest request, int id, {double scale = 1}) async {
  final List<PricePoint> points = readHistory(
      await _getJson(client, request, historyPath, <(String, String)>[
        ('id', '$id'),
        ('convert', 'USD'),
        ('time_period', 'daily'),
        ('interval', 'daily'),
        ('count', '$chartDays'),
      ]),
      id);
  return <PricePoint>[for (final PricePoint p in points) PricePoint(p.time, p.close * scale)];
}
