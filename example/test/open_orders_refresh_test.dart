/// When the Trade screen's open orders read again: one read at a time, a timed read only when it can show
/// something new, and a log line only when the list changed.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:wirex_mobile_sdk_example/open_orders_refresh.dart';

void main() {
  test('one read at a time, and one more after it when something asked while it ran', () {
    final OpenOrdersRefresh refresh = OpenOrdersRefresh();
    expect(refresh.begin(), isTrue);
    expect(refresh.isLoading, isTrue);
    expect(refresh.begin(), isFalse);
    expect(refresh.begin(), isFalse);
    // Asked twice while it ran: one more read, not two.
    expect(refresh.end(listed: 1), isTrue);
    expect(refresh.isLoading, isFalse);
    expect(refresh.begin(), isTrue);
    expect(refresh.end(listed: 0), isFalse);
  });

  test('a timed read is due while the list shows an order or a trade runs, never while a read runs', () {
    final OpenOrdersRefresh refresh = OpenOrdersRefresh();
    expect(refresh.isDue(tradeRunning: false), isFalse);
    expect(refresh.isDue(tradeRunning: true), isTrue);
    refresh.begin();
    expect(refresh.isDue(tradeRunning: true), isFalse);
    refresh.end(listed: 2);
    expect(refresh.isDue(tradeRunning: false), isTrue);
    // A failed read keeps the list as it was.
    refresh.begin();
    refresh.end();
    expect(refresh.isDue(tradeRunning: false), isTrue);
    refresh.reset();
    expect(refresh.isDue(tradeRunning: false), isFalse);
  });

  test('the log takes a line once, until it changes or a tap logs it', () {
    final OpenOrdersRefresh refresh = OpenOrdersRefresh();
    expect(refresh.logLine('a'), 'a');
    expect(refresh.logLine('a'), isNull);
    expect(refresh.logLine('a', force: true), 'a');
    expect(refresh.logLine('b'), 'b');
    expect(refresh.logLine('a'), 'a');
    refresh.reset();
    expect(refresh.logLine('a'), 'a');
  });

  test('the read line names the count and the local time', () {
    final DateTime at = DateTime(2026, 12, 9, 7, 5, 3);
    expect(OpenOrdersRefresh.clock(at), '07:05:03');
    expect(OpenOrdersRefresh.readLine(0, at), 'no open orders · read 07:05:03');
    expect(OpenOrdersRefresh.readLine(2, at), '2 open · read 07:05:03');
  });
}
