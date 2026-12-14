/// The Trade screen's 10 USD cap on `production`, and its amount maths.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:wirex_mobile_sdk/wirex_mobile_sdk.dart';
import 'package:wirex_mobile_sdk_example/trade_guard.dart';

BigInt? _worth(WirexTradeSide side, String amountIn, String out, {String? fee, int inDecimals = 6, int outDecimals = 6}) =>
    worthCents(
      side: side,
      amountIn: amountIn,
      tokenInDecimals: inDecimals,
      estimatedAmountOut: out,
      tokenOutDecimals: outDecimals,
      transferFee: fee,
    );

WirexTradeOrder _order(WirexTradeSide side, String amountIn, String out) => WirexTradeOrder(
      orderId: 'order-1',
      market: WirexTradeMarket.stock,
      side: side,
      token: '0x0000000000000000000000000000000000000001',
      wallet: '0x0000000000000000000000000000000000000002',
      status: 'AwaitingFunds',
      tokenIn: '0x0000000000000000000000000000000000000003',
      amountIn: amountIn,
      tokenInDecimals: side == WirexTradeSide.buy ? 6 : 18,
      tokenOut: '0x0000000000000000000000000000000000000004',
      estimatedAmountOut: out,
      minimumAmountOut: '0',
      amountOut: '0',
      tokenOutDecimals: side == WirexTradeSide.buy ? 18 : 6,
      refundedAmount: '0',
      feeAmount: '0',
      recipient: '0x0000000000000000000000000000000000000005',
      returnTo: '0x0000000000000000000000000000000000000006',
      validUntil: '2026-01-01T00:00:00Z',
    );

WirexTradeQuote _quote(String amountIn, String? transferFee, {String orderId = 'order-1'}) => WirexTradeQuote(
      orderId: orderId,
      market: WirexTradeMarket.stock,
      side: WirexTradeSide.buy,
      symbol: 'TEST',
      token: '0x0000000000000000000000000000000000000001',
      wallet: '0x0000000000000000000000000000000000000002',
      executionMethod: 'System',
      tokenIn: '0x0000000000000000000000000000000000000003',
      amountIn: amountIn,
      tokenInDecimals: 6,
      tokenOut: '0x0000000000000000000000000000000000000004',
      estimatedAmountOut: '1',
      minimumAmountOut: '1',
      tokenOutDecimals: 18,
      recipient: '0x0000000000000000000000000000000000000005',
      returnTo: '0x0000000000000000000000000000000000000006',
      validUntil: '2026-01-01T00:00:00Z',
      storeTo: '0x0000000000000000000000000000000000000007',
      storeData: '0x',
      feeAmount: '0',
      signBy: '2025-12-31T23:59:00Z',
      transferFee: transferFee,
    );

void main() {
  group('refuseResume', () {
    const String arc = '5042002';
    String? resume(String amountIn, WirexTradeStep? next, WirexTradeQuote? held, {String chain = arc, String env = 'production'}) =>
        refuseResume(environment: env, order: _order(WirexTradeSide.buy, amountIn, '1'), nextStep: next, heldQuote: held, chainId: chain);

    test("reserves Circle's largest fee while an Arc funding is ahead, with or without the held quote", () {
      expect(resume('5000000', WirexTradeStep.fundRequest, _quote('5000000', '20000')), isNull);
      expect(resume('5000001', WirexTradeStep.fundRequest, _quote('5000001', '20000')), contains('largest fee'));
      expect(resume('5000000', WirexTradeStep.store, null), isNull);
      expect(resume('9990000', WirexTradeStep.fundExecute, _quote('9990000', '0', orderId: 'order-2')), contains('largest fee'));
    });

    test('checks the held quote of the same order on Base, transfer fee included', () {
      expect(resume('9990000', WirexTradeStep.fundRequest, _quote('9990000', '20000'), chain: '8453'), isNotNull);
      expect(resume('9000000', WirexTradeStep.fundRequest, _quote('9000000', '20000'), chain: '8453'), isNull);
    });

    test('lets a Base buy, or a buy past its funding, resume on its own terms', () {
      expect(resume('9990000', WirexTradeStep.fundRequest, null, chain: '8453'), isNull);
      expect(resume('9990000', WirexTradeStep.fundRequest, null, chain: '08453'), isNull);
      expect(resume('9990000', WirexTradeStep.awaitOrder, null), isNull);
      expect(resume('10010000', WirexTradeStep.awaitOrder, null), isNotNull);
    });

    test('applies no cap off production', () {
      expect(resume('99990000', WirexTradeStep.fundRequest, null, env: 'test'), isNull);
    });
  });

  group('refuseBuyAmount', () {
    const String base = '8453';
    const String arc = '5042002';
    test('lets a buy of up to 10 USD through on production on Base', () {
      expect(refuseBuyAmount(environment: 'production', side: 'buy', amount: '10', chainId: base), isNull);
      expect(refuseBuyAmount(environment: 'production', side: 'buy', amount: '9.999999', chainId: base), isNull);
    });

    test('refuses more than 10 USD on production', () {
      expect(refuseBuyAmount(environment: 'production', side: 'buy', amount: '10.000001', chainId: base), contains('at most 10 USD'));
      expect(refuseBuyAmount(environment: 'production', side: 'buy', amount: '250', chainId: base), contains('at most 10 USD'));
    });

    test("reserves Circle's largest fee on Arc, and reads the chain as a number", () {
      expect(refuseBuyAmount(environment: 'production', side: 'buy', amount: '5', chainId: arc), isNull);
      expect(refuseBuyAmount(environment: 'production', side: 'buy', amount: '5.01', chainId: arc), contains('largest fee'));
      expect(refuseBuyAmount(environment: 'production', side: 'buy', amount: '10', chainId: '08453'), isNull);
    });

    test('refuses an amount it cannot read', () {
      expect(refuseBuyAmount(environment: 'production', side: 'buy', amount: '1e3', chainId: base), isNotNull);
      expect(refuseBuyAmount(environment: 'production', side: 'buy', amount: '1.0000001', chainId: base), isNotNull);
      expect(refuseBuyAmount(environment: 'production', side: 'buy', amount: '', chainId: base), isNotNull);
    });

    test('caps nothing on test, and leaves a sale to the quote', () {
      expect(refuseBuyAmount(environment: 'test', side: 'buy', amount: '250', chainId: arc), isNull);
      expect(refuseBuyAmount(environment: 'production', side: 'sell', amount: '250', chainId: arc), isNull);
    });
  });

  group('refuseQuote', () {
    test("on Arc counts Circle's largest fee, not the quote's estimate", () {
      expect(refuseQuote(environment: 'production', quote: _quote('5000000', '10000'), chainId: '5042002'), isNull);
      expect(refuseQuote(environment: 'production', quote: _quote('5000001', '10000'), chainId: '5042002'), contains('largest fee'));
      expect(refuseQuote(environment: 'production', quote: _quote('9990000', '10000'), chainId: '8453'), isNull);
      expect(refuseQuote(environment: 'production', quote: _quote('9990000', '20000'), chainId: '8453'), contains('at most 10 USD'));
      expect(refuseQuote(environment: 'test', quote: _quote('900000000', '10000'), chainId: '5042002'), isNull);
    });
  });

  group('worthCents', () {
    test('rounds up to the cent', () {
      expect(_worth(WirexTradeSide.buy, '10000000', '0'), BigInt.from(1000));
      expect(_worth(WirexTradeSide.buy, '10000001', '0'), BigInt.from(1001));
      expect(_worth(WirexTradeSide.buy, '1', '0'), BigInt.one);
      expect(_worth(WirexTradeSide.buy, '0', '0'), BigInt.zero);
    });

    test('a buy adds the Arc transfer fee; a sale is the USDC it pays', () {
      expect(_worth(WirexTradeSide.buy, '9990000', '0', fee: '10000'), BigInt.from(1000));
      expect(_worth(WirexTradeSide.sell, '5000000000000000000', '10000000', inDecimals: 18), BigInt.from(1000));
    });

    test('is null for amounts that are not base-unit integers', () {
      expect(_worth(WirexTradeSide.buy, '1.5', '0'), isNull);
      expect(_worth(WirexTradeSide.buy, '1', '0', fee: 'x'), isNull);
      expect(_worth(WirexTradeSide.sell, '1', ''), isNull);
    });
  });

  group('refuseWorth', () {
    test('lets 10.00 USD through and refuses 10.01 on production', () {
      expect(refuseWorth(environment: 'production', cents: BigInt.from(1000)), isNull);
      expect(refuseWorth(environment: 'production', cents: BigInt.from(1001)), contains('at most 10 USD'));
    });

    test('a buy of 10.000001 USD rounds up to 10.01 and is refused', () {
      expect(refuseWorth(environment: 'production', cents: _worth(WirexTradeSide.buy, '10000001', '0')), isNotNull);
    });

    test('refuses an unreadable worth on production, and caps nothing on test', () {
      expect(refuseWorth(environment: 'production', cents: null), isNotNull);
      expect(refuseWorth(environment: 'test', cents: null), isNull);
      expect(refuseWorth(environment: 'test', cents: BigInt.from(99999)), isNull);
    });
  });

  group('orderWorthCents', () {
    test('an open buy counts amountIn alone', () {
      expect(orderWorthCents(_order(WirexTradeSide.buy, '10000000', '1')), BigInt.from(1000));
      expect(orderWorthCents(_order(WirexTradeSide.buy, '10000001', '1')), BigInt.from(1001));
    });

    test('an open sale counts estimatedAmountOut', () {
      expect(orderWorthCents(_order(WirexTradeSide.sell, '1', '12345678')), BigInt.from(1235));
    });
  });

  group('amounts', () {
    test('parseUnits reads decimal text at the given decimals', () {
      expect(parseUnits('10', 6), BigInt.from(10000000));
      expect(parseUnits('0.5', 18), BigInt.parse('500000000000000000'));
      expect(parseUnits('3', 0), BigInt.from(3));
      expect(parseUnits('1.5', 0), isNull);
      expect(parseUnits('-1', 6), isNull);
    });

    test('typedAmount reads a decimal comma as a dot and leaves anything else as typed', () {
      expect(typedAmount(' 0,02 '), '0.02');
      expect(typedAmount('1,5'), '1.5');
      expect(typedAmount('0.02'), '0.02');
      expect(typedAmount('1,000.5'), '1,000.5');
      expect(typedAmount('1,0,0'), '1,0,0');
      expect(typedAmount('10'), '10');
      expect(parseUnits(typedAmount('0,02'), 6), BigInt.from(20000));
      expect(shortId('12345678-90ab-cdef-1234-567890abcdef'), '12345678…');
    });

    test('formatUnits and formatCents show what the screen shows', () {
      expect(formatUnits('12345678', 6), '12.345678');
      expect(formatUnits('10000000', 6), '10');
      expect(formatUnits('5', 6), '0.000005');
      expect(formatUnits('x', 6), 'x');
      expect(formatCents(BigInt.from(1235)), r'$12.35');
      expect(formatCents(BigInt.from(5)), r'$0.05');
      expect(formatCents(null), '—');
    });
  });
}
