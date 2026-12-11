// The catalog's numbers: Wirex's rates, the token config and CoinMarketCap through the markets route, in the shapes the
// BaaS API answered in the test environment. No network.
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wirex_mobile_sdk_example/market_data.dart';
import 'package:wirex_mobile_sdk_example/trade_identity.dart';

Map<String, Object?> ok(Object? data) => <String, Object?>{
      'status': <String, Object?>{'error_code': '0', 'error_message': ''},
      'data': data,
    };

Map<String, Object?> listing(int id, String symbol, int? rank, double? price, double change) => <String, Object?>{
      'id': id,
      'symbol': symbol,
      'cmc_rank': rank,
      'quote': <Object?>[
        <String, Object?>{'symbol': 'USD', 'price': price, 'percent_change_24h': change},
      ],
    };

Map<String, Object?> day(String date, double close) => <String, Object?>{
      'time_close': '${date}T23:59:59.999Z',
      'quote': <String, Object?>{
        'USD': <String, Object?>{'close': close},
      },
    };

Map<String, Object?> token(String symbol, String type, String def) =>
    <String, Object?>{'symbol': symbol, 'token_type': type, 'default_symbol': def};

const MarketRequest request = MarketRequest(baseUrl: 'https://api.example.test', bearer: 'b', chainId: '5042');

/// A fake BaaS API: [answer] gives the status and the JSON body for each URL.
MockClient server(List<http.Request> calls, (int, String) Function(Uri url) answer) => MockClient((http.Request r) async {
      calls.add(r);
      final (int status, String body) = answer(r.url);
      return http.Response(body, status);
    });

void main() {
  test('the readers', () {
    final Map<String, Quote> quotes = readQuotes(ok(<Object?>[
      listing(7894, 'AAPLX', null, null, 0),
      listing(36994, 'AAPLX', 713, 346.74, 0.17),
    ]));
    expect(quotes['AAPLX']!.id, 36994);
    expect(quotes['AAPLX']!.change24h, 0.17);
    expect(
      () => readQuotes(<String, Object?>{
        'status': <String, Object?>{'error_code': 400, 'error_message': 'bad symbol'},
      }),
      throwsA(isA<MarketException>().having((MarketException e) => e.message, 'message', 'market data: 400 bad symbol')),
    );
    final Map<String, Rate> rates = readRates(<String, Object?>{
      'data': <Object?>[
        <String, Object?>{'ticker': 'AMZNc/USD', 'ask': 255.34, 'multiplier': 1},
        <String, Object?>{'ticker': 'ABTC/USD', 'ask': 47061.27},
      ],
    });
    expect(rates['AMZNC']!.ask, 255.34);
    expect(rates['AMZNC']!.multiplier, 1);
    expect(rates['ABTC']!.multiplier, isNull);
    final Map<String, TokenInfo> tokens = readTokens(<String, Object?>{
      'data': <Object?>[token('ABTC', 'DerivativeVolatile', 'BTC'), token('ANZD', 'DerivativeStable', 'NZD')],
    });
    expect(cmcSymbolFor('ABTC', tokens['ABTC'], 'coin'), 'BTC');
    expect(cmcSymbolFor('ANZD', tokens['ANZD'], 'coin'), isNull);
    expect(cmcSymbolFor('ABTC', null, 'coin'), isNull);
    expect(cmcSymbolFor('AMZNc', null, 'stock'), 'AMZNC');
    expect(<double>[
      for (final PricePoint p in readHistory(
          ok(<String, Object?>{
            'id': 1,
            'quotes': <Object?>[day('2026-12-05', 2), day('2026-12-04', 1)],
          }),
          1))
        p.close,
    ], <double>[1, 2]);
  });

  test('the price from the rates, the change from CoinMarketCap, a stock scale and repeated tickers', () async {
    final List<http.Request> calls = <http.Request>[];
    final MockClient client = server(calls, (Uri url) {
      if (url.path.endsWith('/config/tokens')) {
        return (200, '{"data":[{"symbol":"AMZNc","token_type":"Stock","default_symbol":"AMZNC"},'
            '{"symbol":"ABTC","token_type":"DerivativeVolatile","default_symbol":"BTC"}]}');
      }
      if (url.path.endsWith('/rates')) {
        return (200, '{"data":[{"ticker":"AMZNc/USD","ask":255.34,"multiplier":2},{"ticker":"ABTC/USD","ask":47061.27}]}');
      }
      return (
        200,
        '{"status":{"error_code":"0"},"data":[{"id":42425,"symbol":"AMZNc","cmc_rank":900,"quote":[{"symbol":"USD","price":253.58,"percent_change_24h":-0.65}]},'
            '{"id":1,"symbol":"BTC","cmc_rank":1,"quote":[{"symbol":"USD","price":47000,"percent_change_24h":3.1}]}]}'
      );
    });
    final CatalogPrices found = await loadPrices(client, request, <({String symbol, String market})>[
      (symbol: 'AMZNc', market: 'stock'),
      (symbol: 'ABTC', market: 'coin'),
    ]);
    expect(found.problems, isEmpty);
    expect(found.prices['AMZNC'], const MarketPrice(price: 255.34, change24h: -0.65, id: 42425, scale: 2));
    expect(found.prices['ABTC'], const MarketPrice(price: 47061.27, change24h: 3.1, id: 1));
    expect(calls[0].headers['X-Chain-Id'], '8453');
    expect(calls[1].url.toString(), 'https://api.example.test/api/v1/rates?tickers=AMZNc%2FUSD&tickers=ABTC%2FUSD');
    expect(calls[1].headers['X-Chain-Id'], '5042');
  });

  test('at most 50 symbols per markets request: the route refuses more than 100', () async {
    final List<http.Request> calls = <http.Request>[];
    final MockClient client =
        server(calls, (Uri url) => url.path.contains('/markets/') ? (200, '{"status":{"error_code":0},"data":[]}') : (200, '{"data":[]}'));
    await loadPrices(client, request, <({String symbol, String market})>[
      for (int i = 0; i < 110; i++) (symbol: 'S$i', market: 'stock'),
    ]);
    final List<http.Request> market = calls.where((http.Request r) => r.url.path.contains('/markets/')).toList();
    expect(market.map((http.Request r) => r.url.queryParameters['symbol']!.split(',').length), <int>[50, 50, 10]);
  });

  test('a failed read is named and the others count', () async {
    final List<http.Request> calls = <http.Request>[];
    final MockClient client = server(calls, (Uri url) {
      if (url.path.endsWith('/rates')) return (400, '{"error_reason":"ErrorInvalidField"}');
      if (url.path.endsWith('/config/tokens')) return (200, '{"data":[]}');
      return (200, '{"status":{"error_code":0},"data":[{"id":1,"symbol":"AMZNc","cmc_rank":5,"quote":[{"symbol":"USD","price":1,"percent_change_24h":1}]}]}');
    });
    final CatalogPrices found = await loadPrices(client, request, <({String symbol, String market})>[(symbol: 'AMZNc', market: 'stock')]);
    expect(found.problems, <String>['rates: GET /rates → HTTP 400 (ErrorInvalidField)']);
    expect(found.prices['AMZNC'], const MarketPrice(price: null, change24h: 1, id: 1));
  });

  test('the chart is scaled; the summary and the display', () async {
    final List<http.Request> calls = <http.Request>[];
    final MockClient client = server(
        calls,
        (Uri url) => (
              200,
              '{"status":{"error_code":0},"data":{"id":1,"quotes":[{"time_close":"2026-12-04T23:59:59.999Z","quote":{"USD":{"close":10}}},'
                  '{"time_close":"2026-12-05T23:59:59.999Z","quote":{"USD":{"close":11}}}]}}'
            ));
    final List<PricePoint> points = await loadHistory(client, request, 1, scale: 2);
    expect(<double>[for (final PricePoint p in points) p.close], <double>[20, 22]);
    expect(calls.single.url.queryParameters['count'], '30');
    final ChartSummary summary = chartSummary(<PricePoint>[
      for (final (int i, double close) in <(int, double)>[(0, 10), (1, 8), (2, 12), (3, 11)])
        PricePoint(DateTime.fromMillisecondsSinceEpoch(i), close),
    ])!;
    expect(<double?>[summary.low, summary.high, summary.changePct], <double>[8, 12, 10]);
    expect(showPrice(48404.933), '48,404.9330 USD');
    expect(showPrice(133.0865), '133.0865 USD');
    expect(showPrice(0.000676473), '0.000676473 USD');
    expect(showChange(-0.4), '-0.40%');
    expect(() => marketUri(const MarketRequest(baseUrl: 'http://x.test', bearer: 'b', chainId: ''), ratesPath, const <(String, String)>[]),
        throwsA(isA<MarketException>()));
  });

  test('the chart says why it is empty: no holdings, or holdings with no USD value', () {
    expect(holdingsNote(holdingsBars(const <({String symbol, String? valueCents})>[], (units: '0', decimals: 6))),
        'no holdings and no cash yet');
    expect(holdingsNote(holdingsBars(const <({String symbol, String? valueCents})>[(symbol: 'AMZNC', valueCents: null)], (units: '0', decimals: 6))),
        'no USD value for the holding: the SDK gives none for it');
    expect(holdingsNote(holdingsBars(const <({String symbol, String? valueCents})>[(symbol: 'A', valueCents: '0.92')], null)), isNull);
  });
}
