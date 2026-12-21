import 'package:sqflite/sqflite.dart';

import 'logic.dart';

// raw_notifications is created by the Kotlin CardListener. Flutter owns every other table.
late final Database db;

typedef Purchase = ({
  int id,
  int cents,
  String vendor,
  DateTime time,
  int? categoryId,
  String source,
  String? note,
  bool resolved,
  bool seen,
});
typedef Category = ({int id, String name, int? budgetCents});

const _defaultCategories = [
  'Groceries',
  'Dining',
  'Gas',
  'Shopping',
  'Bills',
  'Entertainment',
  'Transport',
  'Health',
  'Other',
];

Future<void> openDb() async {
  db = await openDatabase(
    '${await getDatabasesPath()}/finance.db',
    version: 7,
    onCreate: (db, _) async {
      await _v1(db);
      await _v2(db);
      await _v3(db);
      await _v4(db);
      await _v5(db);
      await _v6(db);
      await _v7(db);
    },
    onUpgrade: (db, from, _) async {
      if (from < 2) await _v2(db);
      if (from < 3) await _v3(db);
      if (from < 4) await _v4(db);
      if (from < 5) await _v5(db);
      if (from < 6) await _v6(db);
      if (from < 7) await _v7(db);
    },
  );
}

Future<void> _v1(Database db) async {
  await db.execute('''CREATE TABLE categories (
        id INTEGER PRIMARY KEY, name TEXT NOT NULL UNIQUE, budget_cents INTEGER)''');
  await db.execute('''CREATE TABLE purchases (
        id INTEGER PRIMARY KEY, amount_cents INTEGER NOT NULL, vendor TEXT NOT NULL, time INTEGER NOT NULL,
        category_id INTEGER REFERENCES categories(id), source TEXT NOT NULL, raw_id INTEGER UNIQUE)''');
  await db.execute('CREATE TABLE vendors (key TEXT PRIMARY KEY, display_name TEXT, category_id INTEGER)');
  await db.execute('CREATE TABLE meta (key TEXT PRIMARY KEY, value INTEGER NOT NULL)');
  for (final name in _defaultCategories) {
    await db.insert('categories', {'name': name});
  }
}

Future<void> _v2(Database db) => db.execute('''CREATE TABLE csv_mappings (
      header TEXT PRIMARY KEY, date_col INTEGER NOT NULL, description_col INTEGER NOT NULL,
      amount_col INTEGER NOT NULL, charges_negative INTEGER NOT NULL)''');

Future<void> _v3(Database db) => db.execute('ALTER TABLE purchases ADD COLUMN note TEXT');

// Resolved = confirmed by a bank check, or marked by hand.
Future<void> _v4(Database db) => db.execute('ALTER TABLE purchases ADD COLUMN resolved INTEGER NOT NULL DEFAULT 0');

// Seen = opened at least once. Only purchases added from notifications start unseen.
Future<void> _v5(Database db) => db.execute('ALTER TABLE purchases ADD COLUMN seen INTEGER NOT NULL DEFAULT 1');

// A month's own budget. A month without one uses the category's default, categories.budget_cents.
Future<void> _v6(Database db) => db.execute(
  '''CREATE TABLE month_budgets (
      category_id INTEGER NOT NULL, month INTEGER NOT NULL, cents INTEGER NOT NULL, PRIMARY KEY (category_id, month))''',
);

// month NULL = a default income for every month. Otherwise a one-time income in that month.
Future<void> _v7(Database db) => db.execute(
  'CREATE TABLE incomes (id INTEGER PRIMARY KEY, month INTEGER, cents INTEGER NOT NULL, note TEXT NOT NULL)',
);

/// Turns raw notifications captured since the last run into purchases.
/// Each raw row is read once, so deleting a purchase does not bring it back.
Future<void> importNotifications() async {
  final last = await metaValue('last_raw_id') ?? 0;
  final rows = await db.query('raw_notifications', where: 'id > ?', whereArgs: [last], orderBy: 'id');
  if (rows.isEmpty) return;
  await db.transaction((txn) async {
    for (final r in rows) {
      final p = parseNotification(r['title'] as String?, (r['big_text'] ?? r['text']) as String?);
      if (p == null) continue;
      await txn.insert('purchases', {
        'amount_cents': p.cents,
        'vendor': p.vendor,
        'time': r['posted_at'],
        'source': 'card',
        'raw_id': r['id'],
        'seen': 0,
      }, conflictAlgorithm: ConflictAlgorithm.ignore);
    }
    await txn.insert('meta', {
      'key': 'last_raw_id',
      'value': rows.last['id'],
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  });
}

Future<List<Purchase>> purchases() async => [
  for (final r in await db.query('purchases', orderBy: 'time DESC'))
    (
      id: r['id'] as int,
      cents: r['amount_cents'] as int,
      vendor: r['vendor'] as String,
      time: DateTime.fromMillisecondsSinceEpoch(r['time'] as int),
      categoryId: r['category_id'] as int?,
      source: r['source'] as String,
      note: r['note'] as String?,
      resolved: r['resolved'] == 1,
      seen: r['seen'] == 1,
    ),
];

Future<Map<String, Vendor>> vendors() async => {
  for (final r in await db.query('vendors'))
    r['key'] as String: (
      key: r['key'] as String,
      displayName: r['display_name'] as String?,
      categoryId: r['category_id'] as int?,
    ),
};

Future<List<Category>> categories() async => [
  for (final r in await db.query('categories', orderBy: 'name COLLATE NOCASE'))
    (id: r['id'] as int, name: r['name'] as String, budgetCents: r['budget_cents'] as int?),
];

/// Saves a purchase (new when [id] is null) and remembers the vendor's display name and category.
Future<void> savePurchase({
  int? id,
  required int cents,
  required String vendor,
  required DateTime time,
  required int? categoryId,
  required String displayName,
  required String? note,
  required bool resolved,
}) async {
  final values = {
    'amount_cents': cents,
    'vendor': vendor,
    'time': time.millisecondsSinceEpoch,
    'category_id': categoryId,
    'note': note,
    'resolved': resolved ? 1 : 0,
  };
  await db.transaction((txn) async {
    if (id == null) {
      await txn.insert('purchases', {...values, 'source': 'manual'});
    } else {
      await txn.update('purchases', values, where: 'id = ?', whereArgs: [id]);
    }
    // A vendor without letters ("76", "#12") has an empty key, which would be shared by all such vendors.
    final key = vendorKey(vendor);
    if (key.isEmpty) return;
    await txn.insert('vendors', {
      'key': key,
      'display_name': displayName,
      'category_id': categoryId,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  });
}

Future<void> markSeen(int id) => db.update('purchases', {'seen': 1}, where: 'id = ?', whereArgs: [id]);

Future<void> markResolved(Iterable<int> ids, [bool resolved = true]) async {
  if (ids.isEmpty) return;
  await db.rawUpdate('UPDATE purchases SET resolved = ? WHERE id IN (${List.filled(ids.length, '?').join(',')})', [
    resolved ? 1 : 0,
    ...ids,
  ]);
}

Future<int?> metaValue(String key) async =>
    Sqflite.firstIntValue(await db.query('meta', columns: ['value'], where: 'key = ?', whereArgs: [key]));

Future<void> deletePurchase(int id) => deletePurchases([id]);

Future<void> deletePurchases(List<int> ids) =>
    db.delete('purchases', where: 'id IN (${List.filled(ids.length, '?').join(',')})', whereArgs: ids);

Future<int> addCategory(String name) =>
    db.insert('categories', {'name': name}, conflictAlgorithm: ConflictAlgorithm.ignore);

Future<void> renameCategory(int id, String name) =>
    db.update('categories', {'name': name}, where: 'id = ?', whereArgs: [id]);

Future<int> purchaseCount(int categoryId) async =>
    Sqflite.firstIntValue(await db.rawQuery('SELECT COUNT(*) FROM purchases WHERE category_id = ?', [categoryId])) ?? 0;

/// Deletes a category. Its purchases and remembered vendors move to [replacement] (null = uncategorized).
Future<void> deleteCategory(int id, int? replacement) => db.transaction((txn) async {
  for (final table in ['purchases', 'vendors']) {
    await txn.update(table, {'category_id': replacement}, where: 'category_id = ?', whereArgs: [id]);
  }
  await txn.delete('month_budgets', where: 'category_id = ?', whereArgs: [id]);
  await txn.delete('categories', where: 'id = ?', whereArgs: [id]);
});

/// The budgets set for single months, by (category id, month key).
Future<Map<(int, int), int>> monthBudgets() async => {
  for (final r in await db.query('month_budgets')) (r['category_id'] as int, r['month'] as int): r['cents'] as int,
};

/// Sets the default budget. This month and later months lose their own budget, so they use the new default.
Future<void> setDefaultBudget(int categoryId, int? cents) => db.transaction((txn) async {
  await txn.update('categories', {'budget_cents': cents}, where: 'id = ?', whereArgs: [categoryId]);
  await txn.delete(
    'month_budgets',
    where: 'category_id = ? AND month >= ?',
    whereArgs: [categoryId, monthKey(DateTime.now())],
  );
});

/// Sets the budget of one month. Null removes it, so that month uses the default.
Future<void> setMonthBudget(int categoryId, int month, int? cents) => cents == null
    ? db.delete('month_budgets', where: 'category_id = ? AND month = ?', whereArgs: [categoryId, month])
    : db.insert('month_budgets', {
        'category_id': categoryId,
        'month': month,
        'cents': cents,
      }, conflictAlgorithm: ConflictAlgorithm.replace);

Future<List<Income>> incomes() async => [
  for (final r in await db.query('incomes', orderBy: 'month, id'))
    (id: r['id'] as int, month: r['month'] as int?, cents: r['cents'] as int, note: r['note'] as String),
];

/// Saves an income: new when [id] is null. A null [month] makes it a default income for every month.
Future<void> saveIncome({int? id, required int? month, required int cents, required String note}) {
  final values = {'month': month, 'cents': cents, 'note': note};
  return id == null ? db.insert('incomes', values) : db.update('incomes', values, where: 'id = ?', whereArgs: [id]);
}

Future<void> deleteIncome(int id) => db.delete('incomes', where: 'id = ?', whereArgs: [id]);

/// Spending per category id from [from] (included) to [to] (excluded). Key null = uncategorized.
Future<Map<int?, int>> totals(DateTime from, DateTime to) async {
  final rows = await db.rawQuery(
    'SELECT category_id, SUM(amount_cents) AS total FROM purchases WHERE time >= ? AND time < ? GROUP BY category_id',
    [from.millisecondsSinceEpoch, to.millisecondsSinceEpoch],
  );
  return {for (final r in rows) r['category_id'] as int?: r['total'] as int};
}

/// Column choices for a bank CSV, remembered per header row.
Future<CsvMapping?> csvMapping(List<String> header) async {
  final rows = await db.query('csv_mappings', where: 'header = ?', whereArgs: [header.join(',')]);
  if (rows.isEmpty) return null;
  final r = rows.first;
  return (
    date: r['date_col'] as int,
    description: r['description_col'] as int,
    amount: r['amount_col'] as int,
    chargesNegative: r['charges_negative'] == 1,
  );
}

Future<void> saveCsvMapping(List<String> header, CsvMapping m) => db.insert('csv_mappings', {
  'header': header.join(','),
  'date_col': m.date,
  'description_col': m.description,
  'amount_col': m.amount,
  'charges_negative': m.chargesNegative ? 1 : 0,
}, conflictAlgorithm: ConflictAlgorithm.replace);
