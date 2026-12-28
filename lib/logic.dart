import 'dart:math';

// Pure functions: notification parsing, vendor names, money and month helpers, bank CSV import and matching.

// A minus right before or after the "$" marks a refund: "-$12.50", "−$12.50" or "$-12.50".
final _amount = RegExp(r'([-−])?\$\s?(-)?(\d[\d,]*(?:\.\d{2})?)');
final _at = RegExp(r'\bat\s+(.+?)(?:\s+on\s+[A-Z][a-z]+ \d{1,2}, \d{4}|$)', caseSensitive: false, multiLine: true);

/// Reads a dollar amount and vendor from a card alert. Null if no amount.
/// Refunds give negative cents.
({int cents, String vendor})? parseNotification(String? title, String? text) {
  title = title?.trim() ?? '';
  text = text?.trim() ?? '';
  final m = _amount.firstMatch(text) ?? _amount.firstMatch(title);
  if (m == null) return null;
  final cents = (m[1] != null || m[2] != null ? -1 : 1) * (double.parse(m[3]!.replaceAll(',', '')) * 100).round();
  // Discover: "A transaction of $4.50 has been initiated at COFFEE SHOP #12 on January 5, 2026."
  final vendor =
      _at.firstMatch(text)?[1] ?? (title.isNotEmpty && !_amount.hasMatch(title) ? title : _at.firstMatch(title)?[1]);
  return (cents: cents, vendor: vendor?.trim() ?? 'Unknown');
}

/// Reads an alert with the first matching pattern, like "A transaction of {amount} has been initiated at {vendor} on".
/// Without {vendor}, the title is the vendor. Without patterns, [parseNotification] reads it.
({int cents, String vendor})? parseAlert(String? title, String? text, List<String> patterns) {
  if (patterns.isEmpty) return parseNotification(title, text);
  for (final p in patterns) {
    for (final s in [text, title]) {
      final m = s == null ? null : patternRegExp(p).firstMatch(s);
      final cents = m == null ? null : parseAmount(m.namedGroup('amount')!);
      if (cents == null) continue;
      final vendor = p.contains('{vendor}') ? m!.namedGroup('vendor')!.trim() : title?.trim() ?? '';
      return (cents: cents, vendor: vendor.isEmpty ? 'Unknown' : vendor);
    }
  }
  return null;
}

/// The words of [pattern] in order, with any spaces between them. {vendor} at the end takes the rest of the line.
RegExp patternRegExp(String pattern) {
  // A $ written before {amount} is part of the amount.
  final p = pattern.trim().replaceAll(RegExp(r'\$\s*\{amount\}'), '{amount}');
  return RegExp(
    p
            .split(RegExp(r'\s+'))
            .map(RegExp.escape)
            .join(r'\s+')
            .replaceFirst(r'\{amount\}', r'(?<amount>[-−]?\$\s?-?\d[\d,]*(?:\.\d{2})?)')
            .replaceFirst(r'\{vendor\}', p.endsWith('{vendor}') ? r'(?<vendor>[^\n]+)' : r'(?<vendor>[^\n]+?)') +
        // The pattern ends at a word end: "at {vendor}." keeps "Amazon.com" whole.
        r'(?!\w)',
    caseSensitive: false,
  );
}

/// Groups variants of one vendor: "STARBUCKS #1234" and "Starbucks 55" both give "starbucks".
String vendorKey(String name) =>
    name.toLowerCase().replaceAll(RegExp("['’]"), '').replaceAll(RegExp(r'[^a-z]+'), ' ').trim();

typedef Vendor = ({String key, String? displayName, int? categoryId});

/// The category last saved for the same vendor, or else for the same name. Exact matches only.
int? suggestCategory(String vendor, String name, Iterable<Vendor> vendors) {
  final key = vendorKey(vendor), lower = name.trim().toLowerCase();
  final known = vendors.where((v) => v.categoryId != null);
  return (known.where((v) => key.isNotEmpty && v.key == key).firstOrNull ??
          known.where((v) => lower.isNotEmpty && v.displayName?.toLowerCase() == lower).firstOrNull)
      ?.categoryId;
}

/// Saved names to offer while the Name box holds [text]. Names found whole inside it come first
/// ("Kroger" in "KROGER #512"), then names that contain it. An exact match is not offered.
List<String> nameOptions(String text, Iterable<String> names) {
  final lower = text.trim().toLowerCase(), words = ' ${vendorKey(text)} ';
  final others = names.where((n) => n.toLowerCase() != lower);
  final inside = [
    for (final n in others)
      if (vendorKey(n).isNotEmpty && words.contains(' ${vendorKey(n)} ')) n,
  ];
  return [...inside, ...others.where((n) => !inside.contains(n) && n.toLowerCase().contains(lower))];
}

String dollars(int cents) {
  final s = (cents.abs() / 100).toStringAsFixed(2);
  final whole = s.split('.').first.replaceAllMapped(RegExp(r'\B(?=(\d{3})+$)'), (_) => ',');
  return '${cents < 0 ? '-' : ''}\$$whole.${s.split('.').last}';
}

/// Dollars with a sign: +\$1.00, -\$1.00, or \$0.00.
String signedDollars(int cents) => cents > 0 ? '+${dollars(cents)}' : dollars(cents);

const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

String formatDate(DateTime d) => '${months[d.month - 1]} ${d.day}, ${d.year}';

String formatMonth(DateTime d) => '${months[d.month - 1]} ${d.year}';

/// A month as one number, for example 202612 for December 2026.
int monthKey(DateTime d) => d.year * 100 + d.month;

/// A default monthly income (month null) or a one-time income in one month.
typedef Income = ({int id, int? month, int cents, String note});

/// Total income over [monthKeys]: each default income once per month, plus the one-time incomes in those months.
int periodIncome(List<Income> incomes, List<int> monthKeys) => incomes.fold(
  0,
  (sum, i) => sum + (i.month == null ? i.cents * monthKeys.length : (monthKeys.contains(i.month) ? i.cents : 0)),
);

/// Month keys from [from] to [to], both included.
List<int> monthRange(int from, int to) => [for (var m = from; m <= to; m = m % 100 == 12 ? m + 89 : m + 1) m];

// Purchase CSV export and import.

/// The columns of a purchase CSV file, with their header names.
const purchaseColumns = {
  'date': 'Date',
  'name': 'Name',
  'vendor': 'Vendor',
  'category': 'Category',
  'amount': 'Amount',
  'note': 'Note',
  'resolved': 'Resolved',
  'time': 'Time',
  'source': 'Source',
};

typedef ImportRow = ({
  DateTime time,
  int cents,
  String name,
  String vendor,
  String? category,
  String? note,
  bool resolved,
  String source,
});

/// The column of each field: a header with its export name, else a guess from the header names.
Map<String, int> guessImportColumns(List<String> header) {
  final h = [for (final s in header) s.trim().toLowerCase()];
  final g = guessColumns(header);
  return {
    for (final MapEntry(key: f, value: label) in purchaseColumns.entries)
      if (h.indexOf(label.toLowerCase()) case final i when i >= 0) f: i,
  }..addAll({
    if (g.date != null && !h.contains('date')) 'date': g.date!,
    if (g.amount != null && !h.contains('amount')) 'amount': g.amount!,
    if (g.description != null && !h.contains('name') && !h.contains('vendor')) 'name': g.description!,
  });
}

/// The purchases in [data], read with the [columns] of each field. A row without a date or an amount is skipped.
List<ImportRow> importRows(List<List<String>> data, Map<String, int> columns) => [
  for (final r in data)
    if ((parseDate(csvCell(r, columns['date']) ?? ''), parseAmount(csvCell(r, columns['amount']) ?? '')) case (
      final DateTime day,
      final int cents,
    ))
      if (cents != 0) _importRow(r, columns, day, cents),
];

/// The text of a cell, or null when it is empty. Drops the ' that [toCsv] puts before = + @.
String? csvCell(List<String> r, int? i) {
  final s = i != null && i < r.length ? r[i].trim().replaceFirst(RegExp("^'(?=[=+@])"), '') : '';
  return s.isEmpty ? null : s;
}

ImportRow _importRow(List<String> r, Map<String, int> c, DateTime day, int cents) {
  String? at(String f) => csvCell(r, c[f]);
  final t = RegExp(r'^(\d{1,2}):(\d{2})').firstMatch(at('time') ?? '');
  final name = at('name') ?? at('vendor') ?? 'Unknown';
  return (
    // Without a time, noon: then a time zone change does not move the purchase to another day.
    time: DateTime(day.year, day.month, day.day, t == null ? 12 : int.parse(t[1]!), t == null ? 0 : int.parse(t[2]!)),
    cents: cents,
    name: name,
    vendor: at('vendor') ?? name,
    category: at('category'),
    note: at('note'),
    resolved: const {'true', 'yes', 'y', '1', 'x'}.contains(at('resolved')?.toLowerCase()),
    source: switch (at('source')?.toLowerCase()) {
      final s? when const {'card', 'manual', 'bank'}.contains(s) => s,
      _ => 'manual',
    },
  );
}

/// The indexes of [rows] that are already in [log]: the same day and amount, and the same vendor or name.
/// Each purchase in the log covers one row, so two equal purchases on one day stay two.
Set<int> alreadyLogged(List<ImportRow> rows, List<({DateTime time, int cents, String vendor, String? name})> log) {
  bool sameDay(DateTime a, DateTime b) => a.year == b.year && a.month == b.month && a.day == b.day;
  // A name without letters a-z, such as "76", has an empty vendor key, so its text is compared.
  String key(String s) => vendorKey(s).isEmpty ? s.trim().toLowerCase() : vendorKey(s);
  final used = <int>{}, found = <int>{};
  for (final (i, r) in rows.indexed) {
    final keys = {key(r.vendor), key(r.name)}..remove('');
    for (final (j, p) in log.indexed) {
      if (used.contains(j) || p.cents != r.cents || !sameDay(p.time, r.time)) continue;
      if (!keys.contains(key(p.vendor)) && !keys.contains(key(p.name ?? ''))) continue;
      used.add(j);
      found.add(i);
      break;
    }
  }
  return found;
}

/// The header row of a purchase file and its data rows. A file without a header row gets empty names.
({List<String> header, List<List<String>> data}) importTable(List<List<String>> rows) {
  bool isData(List<String> r) => r.any((c) => parseDate(c) != null);
  final first = rows.first;
  if (isData(first)) {
    final width = rows.map((r) => r.length).reduce(max);
    return (header: List.filled(width, ''), data: rows);
  }
  final cols = guessImportColumns(first);
  var h = cols.containsKey('date') && cols.containsKey('amount') ? 0 : headerIndex(rows);
  if (isData(rows[h])) h = 0; // a purchase is never the header
  return (header: rows[h], data: rows.sublist(h + 1));
}

// Bank CSV import.

typedef BankLine = ({DateTime date, String description, int cents});
typedef CsvMapping = ({int date, int description, int amount, bool chargesNegative});

/// RFC 4180 CSV: quoted fields may hold commas, newlines and doubled quotes. Blank rows are dropped.
/// Writes [rows] as CSV. A field with a comma, a quote or a line break gets quotes.
String toCsv(List<List<Object?>> rows) => rows
    .map(
      (r) => r
          .map((v) {
            // Spreadsheets run text that starts with = + @ as a formula. A ' in front keeps it text.
            final s = switch ('${v ?? ''}') {
              final t when t.startsWith(RegExp('[=+@\t\r]')) => "'$t",
              final t => t,
            };
            return s.contains(RegExp('[",\n\r]')) ? '"${s.replaceAll('"', '""')}"' : s;
          })
          .join(','),
    )
    .join('\r\n');

List<List<String>> parseCsv(String input) {
  final rows = <List<String>>[];
  var row = <String>[];
  final field = StringBuffer();
  var quoted = false;
  void endField() {
    row.add(field.toString().trim());
    field.clear();
  }

  for (var i = 0; i < input.length; i++) {
    final c = input[i];
    if (quoted) {
      if (c != '"') {
        field.write(c);
      } else if (i + 1 < input.length && input[i + 1] == '"') {
        field.write('"');
        i++;
      } else {
        quoted = false;
      }
    } else if (c == '"') {
      quoted = true;
    } else if (c == ',') {
      endField();
    } else if (c == '\n' || c == '\r') {
      if (c == '\r' && i + 1 < input.length && input[i + 1] == '\n') i++;
      endField();
      rows.add(row);
      row = [];
    } else if (c != '\uFEFF') {
      field.write(c);
    }
  }
  if (field.isNotEmpty || row.isNotEmpty) {
    endField();
    rows.add(row);
  }
  return rows.where((r) => r.any((f) => f.isNotEmpty)).toList();
}

/// Index of the header row. Some banks put summary lines first; those are narrower than the table.
int headerIndex(List<List<String>> rows) {
  // Some banks end each data row, but not the header, with an empty field. It does not count.
  int width(List<String> r) {
    var n = r.length;
    while (n > 0 && r[n - 1].trim().isEmpty) {
      n--;
    }
    return n;
  }

  final counts = <int, int>{};
  for (final r in rows) {
    counts[width(r)] = (counts[width(r)] ?? 0) + 1;
  }
  final most = counts.entries.reduce((a, b) => b.value > a.value ? b : a).key;
  return rows.indexWhere((r) => width(r) == most);
}

/// Guesses the date, description and amount columns from header names.
({int? date, int? description, int? amount}) guessColumns(List<String> header) {
  final h = [for (final s in header) s.toLowerCase()];
  int? find(bool Function(String) test) {
    final i = h.indexWhere(test);
    return i < 0 ? null : i;
  }

  return (
    date: find((s) => s.contains('trans') && s.contains('date')) ?? find((s) => s.contains('date')),
    // Words in order of preference: Chase checking has both "Details" (DEBIT/CREDIT) and "Description".
    description: [
      'description',
      'merchant',
      'payee',
      'name',
      'memo',
      'details',
    ].map((k) => find((s) => s.contains(k))).nonNulls.firstOrNull,
    amount: find((s) => s.contains('amount')) ?? find((s) => s.contains('debit')),
  );
}

/// Reads US (M/D/YY or M/D/YYYY) and ISO (YYYY-MM-DD) dates.
DateTime? parseDate(String s) {
  s = s.trim();
  var m = RegExp(r'^(\d{4})-(\d{1,2})-(\d{1,2})').firstMatch(s);
  if (m != null) return DateTime(int.parse(m[1]!), int.parse(m[2]!), int.parse(m[3]!));
  m = RegExp(r'^(\d{1,2})/(\d{1,2})/(\d{4}|\d{2})\b').firstMatch(s);
  if (m == null) return null;
  final y = int.parse(m[3]!), month = int.parse(m[1]!), day = int.parse(m[2]!);
  final d = DateTime(y < 100 ? 2000 + y : y, month, day);
  // DateTime rolls over 13/01 into the next year. Such a date (day/month order) is not read.
  return d.month == month && d.day == day ? d : null;
}

/// Reads "-$1,234.56", "(12.50)" or "12.50" as signed cents.
int? parseAmount(String s) {
  s = s.trim();
  final digits = s.replaceAll(RegExp(r'[^\d.]'), '');
  final v = double.tryParse(digits);
  if (v == null) return null;
  final negative = s.contains('-') || s.contains('−') || (s.startsWith('(') && s.endsWith(')'));
  return (negative ? -1 : 1) * (v * 100).round();
}

/// Reads a typed amount that is zero or more, as cents. Null if the text is not such an amount.
int? typedCents(String s) {
  final v = double.tryParse(s.replaceAll(RegExp(r'[$,\s]'), ''));
  return v == null || !v.isFinite || v < 0 ? null : (v * 100).round();
}

/// True when most amounts in [column] are negative, so charges are probably negative.
bool guessChargesNegative(List<List<String>> rows, int column) {
  var neg = 0, pos = 0;
  for (final r in rows) {
    final c = column < r.length ? parseAmount(r[column]) : null;
    if (c == null || c == 0) continue;
    c < 0 ? neg++ : pos++;
  }
  return neg > pos;
}

/// Lines from data rows (no header), with charges positive and credits (refunds, payments) negative.
List<BankLine> bankLines(List<List<String>> rows, CsvMapping m) => [
  for (final r in rows)
    if ([m.date, m.description, m.amount].every((i) => i < r.length))
      if ((parseDate(r[m.date]), parseAmount(r[m.amount])) case (final DateTime date, final int cents))
        if (cents != 0) (date: date, description: r[m.description], cents: m.chargesNegative ? -cents : cents),
];

/// Matches bank lines to purchases: the same signed amount within [days] calendar days, so refunds
/// match refunds. Each purchase matches at most one line, and the closest date wins.
/// [skip] excludes pairs, for example pairs the user rejected.
/// Returns the unmatched lines and each matched line with the index of its purchase.
({List<BankLine> unmatched, List<(BankLine, int)> matched}) matchBank(
  List<BankLine> bank,
  List<({DateTime time, int cents})> purchases, {
  int days = 3,
  bool Function(BankLine line, int purchase)? skip,
}) {
  DateTime day(DateTime d) => DateTime.utc(d.year, d.month, d.day);
  final used = <int>{};
  final result = <BankLine>[];
  final matched = <(BankLine, int)>[];
  for (final b in [...bank]..sort((a, b) => a.date.compareTo(b.date))) {
    int? best;
    var bestGap = days + 1;
    for (var i = 0; i < purchases.length; i++) {
      if (used.contains(i) || purchases[i].cents != b.cents || (skip?.call(b, i) ?? false)) continue;
      final gap = day(b.date).difference(day(purchases[i].time)).inDays.abs();
      if (gap < bestGap) (best, bestGap) = (i, gap);
    }
    if (best == null) {
      result.add(b);
    } else {
      used.add(best);
      matched.add((b, best));
    }
  }
  return (unmatched: result, matched: matched);
}
