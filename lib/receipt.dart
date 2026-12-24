import 'dart:math';

import 'logic.dart' show Vendor;

/// One line of text that ML Kit found, with its box and angle in degrees.
class ReceiptLine {
  ReceiptLine(this.text, List box, num angle)
    : l = (box[0] as num).toDouble(),
      t = (box[1] as num).toDouble(),
      r = (box[2] as num).toDouble(),
      b = (box[3] as num).toDouble(),
      angle = angle.toDouble(),
      low = text.toLowerCase();
  final String text, low;
  final double l, t, r, b, angle;
  double get h => b - t;
  double get cx => (l + r) / 2;
  double get cy => (t + b) / 2;
}

typedef ReceiptData = ({int? cents, String? store, DateTime? date});

/// Reads the total, store and date from the lines of a receipt.
/// [known] maps compact names (lowercase letters and digits) of the user's vendors to the vendor text to use.
/// The rules were measured on the WildReceipt receipts: total 82%, date 87%, store 80%.
ReceiptData parseReceipt(List<ReceiptLine> lines, {Map<String, String> known = const {}}) =>
    (cents: _total(lines), store: _store(lines, known), date: _date(lines));

String _compact(String s) => s.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');

bool _sameRow(ReceiptLine a, ReceiptLine b) => min(a.b, b.b) - max(a.t, b.t) > 0.5 * min(a.h, b.h);

// ---------- total ----------

// At most 99,999,999 dollars: a longer number is an ID, and would not fit in an int.
final _amountRe = RegExp(r'(?<![\d.])-?\$?\s?(\d{1,3}(?:,\d{3}){1,2}|\d{1,8})\s?[.,]\s?(\d{2})(?![\d%])');

List<int> _amounts(String s) => [
  for (final m in _amountRe.allMatches(s)) int.parse(m[1]!.replaceAll(',', '')) * 100 + int.parse(m[2]!),
];

/// The slope of the text rows, from the median line angle. Rotated text counts as level.
double _tilt(List<ReceiptLine> lines) {
  final a = [
    for (final x in lines)
      if (x.angle.abs() <= 45) x.angle,
  ]..sort();
  return a.isEmpty ? 0 : tan(a[a.length ~/ 2] * pi / 180);
}

/// The amounts in [k], else in the line to its right whose centre is nearest the row of [k].
List<int> _rowAmounts(ReceiptLine k, List<ReceiptLine> lines, double slope) {
  final own = _amounts(k.text);
  if (own.isNotEmpty) return own;
  ReceiptLine? best;
  var bestD = double.infinity;
  for (final x in lines) {
    if (x == k || x.cx <= k.cx || _amounts(x.text).isEmpty) continue;
    final d = (x.cy - (k.cy + slope * (x.cx - k.cx))).abs();
    if (d < bestD) (best, bestD) = (x, d);
  }
  return best != null && bestD < 0.6 * max(k.h, best.h) ? _amounts(best.text) : [];
}

final _notTotal = RegExp(
  r'sub|tax|sav|disc|tip|item|qty|count|before|pre-?tax|point|change|chng|cash|tend|refund|remain',
);
final _due = RegExp(r'grand|(total|amount|balance)\s*due');
final _label3 = RegExp(
  r'grand\s*t|t[o0]ta[l1i]\s*due|a[mn][o0]u?nt\s*due|balance\s*due|t[o0]ta[l1i]\s*a[mn][o0]u?nt|a[mn][o0]u?nt\s*t[o0]ta[l1i]',
);
final _label2 = RegExp(r't\s?[o0]\s?t\s?a\s?[l1i]|tota|otal|\bttl\b');
final _label1 = RegExp(r'balance|a[mn][o0]u?nt|\bamt\b|\bdue\b');

int _labelScore(String s) {
  if (s.contains(_notTotal) && !s.contains(_due)) return 0;
  if (s.contains(_label3)) return 3;
  if (s.contains(_label2)) return 2;
  return s.contains(_label1) ? 1 : 0;
}

int? _total(List<ReceiptLine> lines) {
  final slope = _tilt(lines);
  final cands = <(int score, int cents)>[];
  int? sub;
  final taxes = <int>[];
  for (final k in lines) {
    if (k.low.contains('sub')) sub ??= _rowAmounts(k, lines, slope).lastOrNull;
    if (k.low.contains('tax') && !k.low.contains('sub')) taxes.addAll(_rowAmounts(k, lines, slope));
    final s = _labelScore(k.low);
    if (s == 0) continue;
    for (final c in _rowAmounts(k, lines, slope)) {
      cands.add((s, c));
    }
  }
  if (cands.isEmpty) {
    // No total label: the largest amount outside payment rows.
    final paid = RegExp(r'cash|change|tend|paid|visa|master|amex|card|chg|cng');
    final all = [
      for (final x in lines)
        if (!lines.any((k) => k.low.contains(paid) && (k == x || _sameRow(k, x)))) ..._amounts(x.text),
    ];
    return all.isEmpty ? null : all.reduce(max);
  }
  // Subtotal plus tax settles it when one candidate matches the sum.
  if (sub != null) {
    for (final c in cands) {
      if (taxes.any((t) => (sub! + t - c.$2).abs() <= 2)) return c.$2;
    }
  }
  final best = cands.map((c) => c.$1).reduce(max);
  return cands.where((c) => c.$1 == best).map((c) => c.$2).reduce(max);
}

// ---------- date ----------

const _months = ['jan', 'feb', 'mar', 'apr', 'may', 'jun', 'jul', 'aug', 'sep', 'oct', 'nov', 'dec'];
const _mon = '(jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*\\.?';
const _ap = "['´’`]?";
final _dateRes = [
  RegExp(r'(?<!\d)(\d{4})\s?([/.-])\s?(\d{1,2})\s?\2\s?(\d{1,2})(?![\d])'),
  RegExp(
    r'(?<![\d/.-])(\d{1,2})\s?([/.-])\s?(\d{1,2})\s?(?:\2|(?<=[/-]\d{1,2})\s)\s?(\d{4}|\d{2}\s\d{2}|\d{2})(?![\d:])',
  ),
  RegExp(
    '$_mon\\s*[/.-]?\\s*(\\d{1,2})(?:st|nd|rd|th)?\\s*[,/.-]?\\s*$_ap\\s*(\\d{4}|\\d{2})(?![\\d:])',
    caseSensitive: false,
  ),
  RegExp('(?<!\\d)(\\d{1,2})\\s*-?\\s*$_mon\\s*-?,?\\s*$_ap\\s*(\\d{4}|\\d{2})(?![\\d:])', caseSensitive: false),
];

DateTime? _asDate(RegExpMatch m, int kind) {
  int y, mo, d;
  int p(String s) => int.parse(s);
  switch (kind) {
    case 0:
      (y, mo, d) = (p(m[1]!), p(m[3]!), p(m[4]!));
    case 1:
      var (a, c) = (p(m[1]!), p(m[3]!));
      if (a > 12 && c <= 12) (a, c) = (c, a); // day first, as in 30/12/2016
      final ys = m[4]!.replaceAll(' ', '');
      y = p(ys);
      if (ys.length == 4 && m[4]!.contains(' ') && (y < 1990 || y > 2040)) y = p(ys.substring(0, 2)); // "1/5/17 12 PM"
      (mo, d) = (a, c);
    case 2:
      (y, mo, d) = (p(m[3]!), _months.indexOf(m[1]!.toLowerCase()) + 1, p(m[2]!));
    default:
      (y, mo, d) = (p(m[3]!), _months.indexOf(m[2]!.toLowerCase()) + 1, p(m[1]!));
  }
  if (y < 100) y += 2000;
  if (y > 2040 && y < 3000) y = 2000 + y % 100; // 2014 read as 2814
  if (mo < 1 || mo > 12 || d < 1 || d > DateTime(y, mo + 1, 0).day || y < 1990) return null;
  final date = DateTime(y, mo, d);
  return date.isAfter(DateTime.now().add(const Duration(days: 1))) ? null : date;
}

List<DateTime> _datesIn(String text) => [
  for (var k = 0; k < _dateRes.length; k++)
    for (final m in _dateRes[k].allMatches(text)) ?_asDate(m, k),
];

/// Undoes common misreads inside date-like text: O to 0, I or l to 1, B to 8, r between digits to /.
String _fixDigits(String s) {
  var out = s.replaceAllMapped(RegExp(r'(?<=\d)r(?=\d)'), (_) => '/');
  for (var i = 0; i < 3; i++) {
    out = out.replaceAllMapped(
      RegExp(r'(?<=[\d/-])[OoIlB]|[OoIlB](?=[\d/-])'),
      (m) => const {'O': '0', 'o': '0', 'I': '1', 'l': '1', 'B': '8'}[m[0]]!,
    );
  }
  return out;
}

DateTime? _date(List<ReceiptLine> lines) {
  final found = <(bool label, int pass, double top, DateTime d)>[];
  for (final x in lines) {
    final label = x.low.contains('date') || lines.any((o) => o != x && o.low.contains('date') && _sameRow(o, x));
    final plain = x.text.replaceAllMapped(RegExp(r'(?<=\d)[Oo]|[Oo](?=\d)'), (_) => '0');
    for (final d in _datesIn(plain)) {
      found.add((label, 0, x.t, d));
    }
    for (final d in _datesIn(_fixDigits(x.text))) {
      found.add((label, 1, x.t, d));
    }
  }
  if (found.isEmpty) return null;
  // A "date" label first, then text that needed no fixing, then the top of the receipt.
  found.sort(
    (a, c) => a.$1 != c.$1
        ? (a.$1 ? -1 : 1)
        : a.$2 != c.$2
        ? a.$2 - c.$2
        : a.$3.compareTo(c.$3),
  );
  return found.first.$4;
}

// ---------- store ----------

final _junk = RegExp(
  r'receipt|thank|invoice|order|table|server|guest|cashier|check|tel|phone|fax|www|\.com|http|^\W*$|'
  r'customer|copy|operator|served|dine in|take ?out|to go|^sales?\b|cash|^welcome\W*$|member|visa|duplicate',
);
final _cityState = RegExp(r',\s*[A-Za-z]{2}\.?(\s+\d{5}(-\d{4})?)?\W*$|\b[A-Z]{2}\s+\d{5}\b');

/// Drops "Welcome to" before a store name and a store number or phone after it.
String _clean(String s) => s
    .replaceFirst(RegExp(r'^\W*welcome\s*to\s*(the\s+)?', caseSensitive: false), '')
    .replaceFirst(RegExp(r'\s*(store\s*)?(#|no\.?\s*\d|phone|tel).*$', caseSensitive: false), '')
    .trim();

bool _nameLike(String raw) {
  final s = _clean(raw), low = s.toLowerCase();
  final letters = s.replaceAll(RegExp(r'[^A-Za-z]'), '').length;
  final digits = s.replaceAll(RegExp(r'[^0-9]'), '').length;
  if (letters < 3 || digits > letters) return false;
  if (low.contains(_junk) || _cityState.hasMatch(s)) return false;
  if (_datesIn(s).isNotEmpty || _amountRe.hasMatch(s)) return false;
  return !RegExp(r'^\d+\s+\w+').hasMatch(s); // a street address
}

int _lev(String a, String b) {
  var prev = List.generate(b.length + 1, (i) => i);
  for (var i = 1; i <= a.length; i++) {
    final cur = [i, ...List.filled(b.length, 0)];
    for (var j = 1; j <= b.length; j++) {
      cur[j] = min(min(prev[j] + 1, cur[j - 1] + 1), prev[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1));
    }
    prev = cur;
  }
  return prev[b.length];
}

bool _similar(String a, String b) => 1 - _lev(a, b) / max(a.length, b.length) >= 0.8;

String? _store(List<ReceiptLine> lines, Map<String, String> known) {
  final sorted = [...lines]..sort((a, b) => a.t.compareTo(b.t));
  // A vendor the user already has, in the top 40% of the receipt.
  for (final x in sorted.take((sorted.length * 0.4).ceil())) {
    final g = _compact(_clean(x.text));
    if (g.length < 3) continue;
    for (final MapEntry(key: k, value: v) in known.entries) {
      if (_similar(g, k) || (k.length >= 4 && g.contains(k))) return v;
    }
  }
  final x = sorted.where((x) => _nameLike(x.text)).firstOrNull;
  return x == null ? null : _clean(x.text);
}

/// Compact names of the user's vendors, mapped to the vendor text that brings up their saved name.
Map<String, String> knownVendors(Iterable<Vendor> vendors) => {
  for (final v in vendors) ...{
    if (_compact(v.key).length >= 3) _compact(v.key): v.key,
    if (v.displayName != null && _compact(v.displayName!).length >= 3) _compact(v.displayName!): v.key,
  },
};
