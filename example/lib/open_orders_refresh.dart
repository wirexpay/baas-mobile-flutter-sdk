/// When the Trade screen's open orders read again. The list has its own state, apart from the screen's one call
/// at a time: it reads while Execute or Resume runs, so an order shows each status without a tap.
library;

class OpenOrdersRefresh {
  /// How often the list reads while it shows an order or a trade runs.
  static const Duration interval = Duration(seconds: 5);

  bool _loading = false;
  bool _again = false;
  int _listed = 0;
  String? _lastLine;

  /// A read runs now.
  bool get isLoading => _loading;

  /// True when a read may start now. While one runs, it asks for one more after it and answers false.
  bool begin() {
    if (_loading) {
      _again = true;
      return false;
    }
    _loading = true;
    return true;
  }

  /// The read ended: [listed] is how many orders it showed, or null when it failed and the list stays as it was.
  /// True when something asked for a read while this one ran: the caller starts it.
  bool end({int? listed}) {
    _loading = false;
    if (listed != null) _listed = listed;
    final bool again = _again;
    _again = false;
    return again;
  }

  /// A timed read is due: no read runs, and the list shows an order or a trade runs.
  bool isDue({required bool tradeRunning}) => !_loading && (_listed > 0 || tradeRunning);

  /// [line] for the log, or null when it is the line logged last. [force] logs it anyway: a tap.
  String? logLine(String line, {bool force = false}) {
    if (!force && line == _lastLine) return null;
    _lastLine = line;
    return line;
  }

  /// A new config: the old list and its last log line are gone. A read that runs goes on.
  void reset() {
    _listed = 0;
    _lastLine = null;
  }

  /// `HH:mm:ss` of [at], local time.
  static String clock(DateTime at) => <int>[at.hour, at.minute, at.second].map((int v) => '$v'.padLeft(2, '0')).join(':');

  /// The line under the button after a read: how many orders, and when.
  static String readLine(int listed, DateTime at) => '${listed == 0 ? 'no open orders' : '$listed open'} · read ${clock(at)}';
}
