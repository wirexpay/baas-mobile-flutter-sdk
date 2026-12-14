/// The Trade screen hands `quote` the amount as typed: the engine converts it, not the example. Its open orders
/// read by themselves while Execute runs.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wirex_mobile_sdk/wirex_mobile_sdk.dart';
import 'package:wirex_mobile_sdk_example/live_config.dart';
import 'package:wirex_mobile_sdk_example/trade_screen.dart';
import 'package:wirex_mobile_sdk_example/trade_session.dart';

// The contract's synthetic test key 1; it holds nothing.
const String _key1 = '0x0101010101010101010101010101010101010101010101010101010101010101';

class _QuotingTrade implements WirexTrade {
  final List<String> amounts = <String>[];

  @override
  Future<WirexTradeQuote> quote({
    required WirexTradeMarket market,
    required WirexTradeSide side,
    required String symbol,
    required String amount,
  }) async {
    amounts.add(amount);
    return WirexTradeQuote(
      orderId: 'order-1',
      market: market,
      side: side,
      symbol: symbol,
      token: '0x0000000000000000000000000000000000000001',
      wallet: '0x0000000000000000000000000000000000000002',
      executionMethod: 'System',
      tokenIn: '0x0000000000000000000000000000000000000003',
      amountIn: '5000000',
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
    );
  }

  @override
  Future<void> dispose() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// An Execute that runs until the test ends it, and the open orders the test sets.
class _TradingTrade extends _QuotingTrade {
  final Completer<WirexTradeOrder> ended = Completer<WirexTradeOrder>();
  WirexTradeStepListener? onStep;
  List<WirexTradeOpenOrder> open = const <WirexTradeOpenOrder>[];
  int reads = 0;

  @override
  Future<WirexTradeOrder> execute(WirexTradeQuote quote, {WirexTradeStepListener? onStep}) {
    this.onStep = onStep;
    return ended.future;
  }

  @override
  Future<List<WirexTradeOpenOrder>> openOrders() async {
    reads++;
    return open;
  }
}

Map<String, Object?> _order(String status, {String? nextStep}) => <String, Object?>{
      'orderId': 'order-1',
      'market': 'stock',
      'side': 'buy',
      'token': '0x0000000000000000000000000000000000000001',
      'wallet': '0x0000000000000000000000000000000000000002',
      'status': status,
      'tokenIn': '0x0000000000000000000000000000000000000003',
      'amountIn': '5000000',
      'tokenInDecimals': 6,
      'tokenOut': '0x0000000000000000000000000000000000000004',
      'estimatedAmountOut': '1',
      'minimumAmountOut': '1',
      'amountOut': '0',
      'tokenOutDecimals': 18,
      'refundedAmount': '0',
      'feeAmount': '0',
      'recipient': '0x0000000000000000000000000000000000000005',
      'returnTo': '0x0000000000000000000000000000000000000006',
      'validUntil': '2026-01-01T00:00:00Z',
      'nextStep': nextStep,
    };

/// The Trade screen on a production config with a key and a pasted bearer, over [trade]. A rebuild after a Config
/// change gets [rebuilt] when the test gives one.
Future<void> _showScreen(WidgetTester tester, WirexTrade trade, {WirexTrade? rebuilt}) async {
  tester.view.physicalSize = const Size(1200, 4000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  LiveConfig.instance
    ..resetCredentials()
    ..applyCredentials(jsonEncode(<String, String>{
      'ownerKey': _key1, 'chainId': '8453', 'environment': 'production', 'bearer': 'fake-bearer',
    }));
  int created = 0;
  final TradeSession session = TradeSession(create: ({
    required bool testMode,
    required String chainId,
    required WirexTradeTokenProvider tokenProvider,
    required WirexTradeSigner signer,
  }) async =>
      created++ == 0 ? trade : (rebuilt ?? trade));
  await tester.pumpWidget(MaterialApp(home: Scaffold(body: TradeScreen(session: session))));
}

FilledButton _button(WidgetTester tester, String label) => tester.widget<FilledButton>(find.widgetWithText(FilledButton, label));

void main() {
  testWidgets('a typed "5" goes to quote as "5"', (WidgetTester tester) async {
    final _QuotingTrade trade = _QuotingTrade();
    await _showScreen(tester, trade);
    await tester.enterText(find.widgetWithText(TextField, 'Symbol'), 'AAPL');
    await tester.enterText(find.widgetWithText(TextField, 'Amount, USD'), ' 5 ');
    await tester.tap(find.widgetWithText(FilledButton, 'Get quote'));
    await tester.pumpAndSettle();

    expect(trade.amounts, <String>['5']);
  });

  testWidgets('the open orders read by themselves while Execute runs, and Load open orders stays on',
      (WidgetTester tester) async {
    final _TradingTrade trade = _TradingTrade();
    await _showScreen(tester, trade);
    await tester.pumpAndSettle();
    expect(trade.reads, 1, reason: 'the screen reads its open orders when it opens');

    await tester.enterText(find.widgetWithText(TextField, 'Symbol'), 'AAPL');
    await tester.enterText(find.widgetWithText(TextField, 'Amount, USD'), '5');
    await tester.tap(find.widgetWithText(FilledButton, 'Get quote'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Execute'));
    await tester.pump();
    expect(_button(tester, 'Execute').onPressed, isNull, reason: 'Execute runs');

    // The submit moves the order on: the list reads it without a tap.
    trade.open = <WirexTradeOpenOrder>[WirexTradeOpenOrder.fromChannel(_order('AwaitingFunds', nextStep: 'fundRequest'))];
    trade.onStep!(const WirexTradeStepEvent(
        step: WirexTradeStep.submit, state: WirexTradeStepState.done, orderId: 'order-1', status: 'AwaitingFunds'));
    await tester.pump();
    expect(trade.reads, 2);
    expect(find.textContaining('buy stock · AwaitingFunds · next fundRequest'), findsOneWidget);
    expect(find.textContaining('1 open · read '), findsOneWidget);
    expect(_button(tester, 'Load open orders').onPressed, isNotNull, reason: 'the list reads while Execute runs');
    expect(_button(tester, 'Resume').onPressed, isNull, reason: 'Resume waits for Execute');

    // While Execute runs, the list reads every 5 seconds.
    await tester.pump(const Duration(seconds: 5));
    expect(trade.reads, 3);

    // Execute ends: the list reads once more, and the ended order is gone from it.
    trade.open = const <WirexTradeOpenOrder>[];
    trade.ended.complete(WirexTradeOrder.fromChannel(_order('Completed')));
    await tester.pumpAndSettle();
    expect(trade.reads, 4);
    expect(find.textContaining('no open orders · read '), findsOneWidget);
    expect(find.textContaining('AwaitingFunds · next'), findsNothing);

    // With no order listed and no trade running, the timer reads no more.
    await tester.pump(const Duration(seconds: 15));
    expect(trade.reads, 4);
  });

  testWidgets("a Config change during Execute keeps the old trade's open orders off the screen",
      (WidgetTester tester) async {
    final _TradingTrade trade = _TradingTrade();
    final _TradingTrade rebuilt = _TradingTrade();
    await _showScreen(tester, trade, rebuilt: rebuilt);
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextField, 'Symbol'), 'AAPL');
    await tester.enterText(find.widgetWithText(TextField, 'Amount, USD'), '5');
    await tester.tap(find.widgetWithText(FilledButton, 'Get quote'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Execute'));
    await tester.pump();
    trade.open = <WirexTradeOpenOrder>[WirexTradeOpenOrder.fromChannel(_order('AwaitingFunds', nextStep: 'fundRequest'))];
    trade.onStep!(const WirexTradeStepEvent(
        step: WirexTradeStep.submit, state: WirexTradeStepState.done, orderId: 'order-1', status: 'AwaitingFunds'));
    await tester.pump();
    expect(find.textContaining('AwaitingFunds · next fundRequest'), findsOneWidget);
    final int reads = trade.reads;

    // Another bearer: the screen clears, and Execute goes on with the old Config's trade.
    LiveConfig.instance.setCredential('bearer', 'other-bearer');
    await tester.pump();
    expect(find.textContaining('AwaitingFunds · next'), findsNothing);

    // Neither the timer nor the tap reads through that trade, so its order does not come back.
    await tester.pump(const Duration(seconds: 5));
    await tester.tap(find.widgetWithText(FilledButton, 'Load open orders'));
    await tester.pump();
    expect(trade.reads, reads);
    expect(find.textContaining('AwaitingFunds · next'), findsNothing);
    expect(find.text('a call for the previous Config runs: tap again when it ends'), findsOneWidget);

    // Execute ends: the list reads through the trade of the new Config.
    trade.ended.complete(WirexTradeOrder.fromChannel(_order('Completed')));
    await tester.pumpAndSettle();
    expect(trade.reads, reads);
    expect(rebuilt.reads, 1);
    expect(find.textContaining('no open orders · read '), findsOneWidget);
  });
}
