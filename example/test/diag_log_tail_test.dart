/// What the Config screen's log box draws: the newest lines only, each cut short. Share and Copy keep the whole
/// log.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:wirex_mobile_sdk_example/diag_log.dart';

void main() {
  setUp(() => DiagLog.instance.clear());

  test('keeps only the newest lines', () {
    for (int n = 1; n <= 5; n++) {
      DiagLog.instance.app('line $n');
    }

    final List<String> tail = DiagLog.instance.tail(2, 300).split('\n');

    expect(tail, hasLength(2));
    expect(tail[0], endsWith('[app] line 4'));
    expect(tail[1], endsWith('[app] line 5'));
  });

  test('cuts a long line and marks the cut', () {
    DiagLog.instance.sdk('x' * 1000);

    final String line = DiagLog.instance.tail(10, 50);

    expect(line.length, 50 + ' …'.length);
    expect(line, endsWith(' …'));
  });

  test('keeps the whole log for Share and Copy', () {
    DiagLog.instance.sdk('y' * 1000);

    expect(DiagLog.instance.lines.join('\n'), contains('y' * 1000));
  });

  test('draws nothing for an empty log', () {
    expect(DiagLog.instance.tail(200, 300), isEmpty);
  });
}
