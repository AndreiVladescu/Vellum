/// Sort keys for a hand-ordered list that several devices reorder offline.
///
/// A key is a short text, and rows sort by comparing keys character by
/// character. There is always another key between two different ones ("V" and
/// "W" have "VV" between them), so moving a row means writing *that row* and no
/// other. With 1, 2, 3 a move renumbers everything after it, and two devices
/// doing that offline overwrite each other's whole order.
///
/// Read a key as the digits after a decimal point, in base 62: "V" is about
/// 0.5, "VV" a little more. That is also why a key never ends in '0': "V0" is
/// the same number as "V", and nothing fits between them.
library;

/// In the order both SQLite and Dart sort them, which is ASCII order.
const _digits =
    '0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz';

/// A key that sorts after [before] and ahead of [after]. Null means that end is
/// open: `sortKeyBetween(last, null)` puts a row at the end of the list.
///
/// [before] must sort ahead of [after]. Two equal keys have nothing between
/// them; the caller has to move one of them first (see `UpNextService.move`).
String sortKeyBetween(String? before, String? after) {
  assert(before == null || after == null || before.compareTo(after) < 0);
  // Going to an end is the common case. Stepping by one instead of halving what
  // is left keeps the keys short: they grow by a character every 61 times.
  if (after == null && before != null) {
    for (var i = 0; i < before.length; i++) {
      final digit = _digits.indexOf(before[i]);
      if (digit < _digits.length - 1) {
        return before.substring(0, i) + _digits[digit + 1];
      }
    }
    return '${before}1';
  }
  if (before == null && after != null) {
    for (var i = 0; i < after.length; i++) {
      final digit = _digits.indexOf(after[i]);
      if (digit > 1) return after.substring(0, i) + _digits[digit - 1];
      if (digit == 1) return '${after.substring(0, i)}0z';
    }
  }
  return _midpoint(before ?? '', after);
}

String _midpoint(String a, String? b) {
  if (b != null) {
    // What both start with stays; the difference is in what follows.
    var same = 0;
    while (same < b.length &&
        (same < a.length ? a[same] : _digits[0]) == b[same]) {
      same++;
    }
    if (same > 0) {
      return b.substring(0, same) +
          _midpoint(a.length > same ? a.substring(same) : '', b.substring(same));
    }
  }
  final low = a.isEmpty ? 0 : _digits.indexOf(a[0]);
  final high = b == null ? _digits.length : _digits.indexOf(b[0]);
  if (high - low > 1) return _digits[(low + high) ~/ 2];
  // Neighbouring digits: b's first digit alone is already smaller than b when
  // more follows it; otherwise go one digit deeper after a's.
  if (b != null && b.length > 1) return b[0];
  return _digits[low] + _midpoint(a.isEmpty ? '' : a.substring(1), null);
}
