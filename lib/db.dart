import 'dart:async';
import 'dart:math';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:sqflite/sqflite.dart';

import 'logic.dart';
import 'main.dart' show platform;

// Profiles live in Firestore: profiles/{owner uid}/{purchases, categories, vendors, monthBudgets, incomes}.
// SQLite keeps what belongs to this phone: raw_notifications (written by the Kotlin CardListener), meta and
// csv_mappings. Its other tables hold the data from before sign-in, which goes up into a new profile.
late final Database db;
final _fs = FirebaseFirestore.instance;

/// The signed-in user's uid, and the profile on screen: the user's own, or one shared with them.
late String me;
late String profileId;

String get myEmail => FirebaseAuth.instance.currentUser!.email!.toLowerCase();

/// The user's name as others see it. Google can give an empty name, so the email stands in.
String get myName {
  final name = FirebaseAuth.instance.currentUser!.displayName?.trim() ?? '';
  return name.isEmpty ? myEmail : name;
}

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
  bool refused, // a shared profile refused it, so it came to the own profile
});
typedef Category = ({int id, String name, int? budgetCents});

typedef Profile = ({String id, String name});

/// [fromEmail] is checked by the security rules, so the receiver can trust it. Old invites do not have it.
typedef Invite = ({String from, String fromName, String? fromEmail, String to});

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
    version: 10,
    onCreate: (db, _) async {
      await _v1(db);
      await _v2(db);
      await _v3(db);
      await _v4(db);
      await _v5(db);
      await _v6(db);
      await _v7(db);
      await _v8(db);
      await _v9(db);
      await _v10(db);
    },
    onUpgrade: (db, from, _) async {
      if (from < 2) await _v2(db);
      if (from < 3) await _v3(db);
      if (from < 4) await _v4(db);
      if (from < 5) await _v5(db);
      if (from < 6) await _v6(db);
      if (from < 7) await _v7(db);
      if (from < 8) await _v8(db);
      if (from < 9) await _v9(db);
      if (from < 10) await _v10(db);
    },
  );
}

Future<void> _seedCategories(DatabaseExecutor db) async {
  for (final name in _defaultCategories) {
    await db.insert('categories', {'name': name});
  }
}

Future<void> _v1(Database db) async {
  await db.execute('''CREATE TABLE categories (
        id INTEGER PRIMARY KEY, name TEXT NOT NULL UNIQUE, budget_cents INTEGER)''');
  await db.execute('''CREATE TABLE purchases (
        id INTEGER PRIMARY KEY, amount_cents INTEGER NOT NULL, vendor TEXT NOT NULL, time INTEGER NOT NULL,
        category_id INTEGER REFERENCES categories(id), source TEXT NOT NULL, raw_id INTEGER UNIQUE)''');
  await db.execute('CREATE TABLE vendors (key TEXT PRIMARY KEY, display_name TEXT, category_id INTEGER)');
  await db.execute('CREATE TABLE meta (key TEXT PRIMARY KEY, value INTEGER NOT NULL)');
  await _seedCategories(db);
}

Future<void> _v2(Database db) => db.execute('''CREATE TABLE csv_mappings (
      header TEXT PRIMARY KEY, date_col INTEGER NOT NULL, description_col INTEGER NOT NULL,
      amount_col INTEGER NOT NULL, charges_negative INTEGER NOT NULL)''');

Future<void> _v3(Database db) => db.execute('ALTER TABLE purchases ADD COLUMN note TEXT');

Future<void> _v4(Database db) => db.execute('ALTER TABLE purchases ADD COLUMN resolved INTEGER NOT NULL DEFAULT 0');

Future<void> _v5(Database db) => db.execute('ALTER TABLE purchases ADD COLUMN seen INTEGER NOT NULL DEFAULT 1');

Future<void> _v6(Database db) => db.execute(
  '''CREATE TABLE month_budgets (
      category_id INTEGER NOT NULL, month INTEGER NOT NULL, cents INTEGER NOT NULL, PRIMARY KEY (category_id, month))''',
);

Future<void> _v7(Database db) => db.execute(
  'CREATE TABLE incomes (id INTEGER PRIMARY KEY, month INTEGER, cents INTEGER NOT NULL, note TEXT NOT NULL)',
);

Future<void> _v8(Database db) => db.execute('CREATE TABLE prefs (key TEXT PRIMARY KEY, value TEXT NOT NULL)');

// The apps that CardListener.kt listens to, and the patterns that read their alerts. These stay on the phone.
Future<void> _v9(Database db) async {
  await db.execute('CREATE TABLE listen_apps (package TEXT PRIMARY KEY, label TEXT NOT NULL)');
  await db.execute(
    'CREATE TABLE listen_patterns (id INTEGER PRIMARY KEY, package TEXT NOT NULL, pattern TEXT NOT NULL)',
  );
  const discover = 'com.discoverfinancial.mobile';
  await db.insert('listen_apps', {'package': discover, 'label': 'Discover'});
  await db.insert('listen_patterns', {
    'package': discover,
    'pattern': 'A transaction of {amount} has been initiated at {vendor} on',
  });
}

// An app that is turned off keeps its patterns.
Future<void> _v10(Database db) => db.execute('ALTER TABLE listen_apps ADD COLUMN enabled INTEGER NOT NULL DEFAULT 1');

typedef ListenApp = ({String package, String label, bool enabled, List<({int id, String pattern})> patterns});

Future<List<ListenApp>> listenApps() async {
  final apps = await db.query('listen_apps', orderBy: 'label COLLATE NOCASE');
  final patterns = await db.query('listen_patterns', orderBy: 'id');
  return [
    for (final a in apps)
      (
        package: a['package'] as String,
        label: a['label'] as String,
        enabled: a['enabled'] == 1,
        patterns: [
          for (final p in patterns)
            if (p['package'] == a['package']) (id: p['id'] as int, pattern: p['pattern'] as String),
        ],
      ),
  ];
}

Future<void> addListenApp(String package, String label) =>
    db.insert('listen_apps', {'package': package, 'label': label}, conflictAlgorithm: ConflictAlgorithm.ignore);

Future<void> setListenAppEnabled(String package, bool on) =>
    db.update('listen_apps', {'enabled': on ? 1 : 0}, where: 'package = ?', whereArgs: [package]);

Future<void> deleteListenApp(String package) => db.transaction((t) async {
  await t.delete('listen_patterns', where: 'package = ?', whereArgs: [package]);
  await t.delete('listen_apps', where: 'package = ?', whereArgs: [package]);
});

Future<void> savePattern(String package, int? id, String pattern) => id == null
    ? db.insert('listen_patterns', {'package': package, 'pattern': pattern})
    : db.update('listen_patterns', {'pattern': pattern}, where: 'id = ?', whereArgs: [id]);

Future<void> deletePattern(int id) => db.delete('listen_patterns', where: 'id = ?', whereArgs: [id]);

/// The newest saved notification of [package], to write a pattern against.
Future<({String? title, String? text})?> lastAlert(String package) async {
  final r = (await db.query(
    'raw_notifications',
    where: 'package = ?',
    whereArgs: [package],
    orderBy: 'id DESC',
    limit: 1,
  )).firstOrNull;
  return r == null ? null : (title: r['title'] as String?, text: (r['big_text'] ?? r['text']) as String?);
}

Future<String?> _pref(String key) async =>
    (await db.query('prefs', where: 'key = ?', whereArgs: [key])).firstOrNull?['value'] as String?;

Future<void> _setPref(String key, String value) =>
    db.insert('prefs', {'key': key, 'value': value}, conflictAlgorithm: ConflictAlgorithm.replace);

/// Opens [id] and remembers it, so the next start of the app opens it again.
Future<void> selectProfile(String id) async {
  profileId = id;
  await _setPref('profile_$me', id);
}

DocumentReference<Map<String, dynamic>> _profile(String id) => _fs.collection('profiles').doc(id);

CollectionReference<Map<String, dynamic>> _col(String name, [String? profile]) =>
    _profile(profile ?? profileId).collection(name);

final _random = Random.secure();

/// Ids are random, so that two phones that write to one profile never pick the same id.
int _newId() => _random.nextInt(1 << 32) * (1 << 20) + _random.nextInt(1 << 20);

var _offlineUntil = DateTime(0);

/// Reads from the server, or from the phone's copy if the server is not available or does not answer in 3 seconds.
/// After that, reads use the phone's copy directly for one minute.
Future<S> _read<S>(Future<S> Function([GetOptions? options]) get) async {
  const cache = GetOptions(source: Source.cache);
  if (DateTime.now().isBefore(_offlineUntil)) return get(cache);
  try {
    return await get().timeout(const Duration(seconds: 3));
  } catch (e) {
    if (e is! TimeoutException && !(e is FirebaseException && e.code == 'unavailable')) rethrow;
    _offlineUntil = DateTime.now().add(const Duration(minutes: 1));
    return get(cache);
  }
}

/// Deletes the phone's copy of the profiles, so that the next reads download everything again.
/// Returns an error message instead if the server cannot be reached or changes made offline are not sent yet,
/// because then the deleted copy would leave the app empty or lose those changes.
Future<String?> reloadFromCloud() async {
  final error = await _sendAll();
  if (error != null) return error;
  await _clearCopy();
  return null;
}

/// Deletes the phone's copy of all profiles. Changes not sent yet are lost.
Future<void> _clearCopy() async {
  await _fs.terminate();
  await _fs.clearPersistence();
  _offlineUntil = DateTime(0);
}

/// Removes the data of the user from the phone before sign-out, so that the next account does not see it.
/// Changes not sent yet are lost: after sign-out, Firestore can no longer send them.
Future<void> clearForSignOut() async {
  await _clearCopy();
  // The alert text of this user must not show to the next user of the phone.
  await db.rawUpdate('UPDATE raw_notifications SET title = NULL, text = NULL, big_text = NULL');
  lastVendors = {};
  lastCategories = [];
  _pending = 0;
  _showPending();
  await setMeta('unseen', 0);
  await platform.invokeMethod('updateNotice');
}

/// Logs a page load that failed. A shared profile that refuses reads is no longer shared, so the own profile opens.
/// Returns true when the page can load again with the own profile.
bool loadFailed(Object e) {
  debugPrint('Load failed: $e');
  if (e is! FirebaseException || e.code != 'permission-denied' || profileId == me) return false;
  selectProfile(me);
  return true;
}

/// Queues writes without waiting for the server. Offline, Firestore keeps them on the phone and sends them
/// when the connection is back.
void _send(List<void Function(WriteBatch)> ops) => _write(ops);

/// Connects again at once instead of after the next retry delay, and reads from the server again.
/// Returns an error message if the server cannot be reached or not all changes are sent.
Future<String?> syncNow() async {
  _offlineUntil = DateTime(0);
  await _fs.disableNetwork();
  await _fs.enableNetwork();
  return _sendAll();
}

/// Waits until the server answers and has all changes. Returns an error message if it does not.
Future<String?> _sendAll() async {
  try {
    await _profile(me).get(const GetOptions(source: Source.server)).timeout(const Duration(seconds: 5));
  } catch (_) {
    return 'The server is not available. Connect to the internet and try again.';
  }
  try {
    await _fs.waitForPendingWrites().timeout(const Duration(seconds: 10));
  } on TimeoutException {
    return 'Some changes are not sent yet. Try again in a moment.';
  }
  return null;
}

/// Changes that the server did not confirm yet. Null: changes from before the app started also wait, count unknown.
final unsynced = ValueNotifier<int?>(0);
var _pending = 0, _earlierPending = false;
void _showPending() => unsynced.value = _earlierPending ? null : _pending;

/// Sends writes and returns false if one failed. This waits for the server, so use it only for online actions.
Future<bool> _write(List<void Function(WriteBatch)> ops) async {
  final commits = <Future<void>>[];
  for (var i = 0; i < ops.length; i += 500) {
    final batch = _fs.batch();
    for (final op in ops.skip(i).take(500)) {
      op(batch);
    }
    commits.add(batch.commit());
  }
  _pending++;
  _showPending();
  try {
    await Future.wait(commits);
    return true;
  } catch (e) {
    debugPrint('Firestore write failed: $e');
    return false;
  } finally {
    if (_pending > 0) _pending--; // sign-out resets the count while commits can still end
    _showPending();
  }
}

/// Opens the user's own profile. A new profile gets the data that this phone has from before sign-in.
Future<void> startSession(User user) async {
  me = profileId = user.uid;
  _deleting = false;
  _earlierPending = true;
  _showPending();
  _fs.waitForPendingWrites().whenComplete(() {
    _earlierPending = false;
    _showPending();
  }).ignore();
  // Found in the phone's copy: opens at once, also offline. Not found there: only the server can say it is new.
  final cached = await _profile(me)
      .get(const GetOptions(source: Source.cache))
      .then<DocumentSnapshot<Map<String, dynamic>>?>((d) => d.exists ? d : null, onError: (_) => null);
  final profile = cached ?? await _profile(me).get();
  if (profile.exists) {
    // Profiles made before myName existed can have an empty name, which others would see.
    // Pictures are not shared: removes one that an earlier build saved.
    final data = profile.data()!;
    final changes = {
      if ((data['name'] as String? ?? '').trim().isEmpty) 'name': myName,
      if (data.containsKey('photo')) 'photo': FieldValue.delete(),
    };
    if (changes.isNotEmpty) _send([(b) => b.update(_profile(me), changes)]);
    // The profile selected last time. If it is no longer shared, its first read fails and the own profile opens.
    profileId = await _pref('profile_$me') ?? me;
    return;
  }
  await _uploadLocal({
    'name': myName,
    'members': [me],
    'emails': {me: myEmail},
  });
}

/// Creates the profile with the data from before sign-in. One write, so a stop halfway cannot upload twice.
Future<void> _uploadLocal(Map<String, Object> profile) async {
  final ops = <void Function(WriteBatch)>[(b) => b.set(_profile(me), profile)];
  void put(String col, Object id, Map<String, Object?> data) => ops.add((b) => b.set(_col(col, me).doc('$id'), data));
  for (final r in await db.query('categories')) {
    put('categories', r['id']!, {'name': r['name'], 'budgetCents': r['budget_cents']});
  }
  for (final r in await db.query('purchases')) {
    put('purchases', r['id']!, {
      'cents': r['amount_cents'],
      'vendor': r['vendor'],
      'time': r['time'],
      'categoryId': r['category_id'],
      'source': r['source'],
      'note': r['note'],
      'resolved': r['resolved'] == 1,
      'seen': r['seen'] == 1,
    });
  }
  for (final r in await db.query('vendors')) {
    if (r['key'] == '') continue; // Not a valid document id.
    put('vendors', r['key']!, {'displayName': r['display_name'], 'categoryId': r['category_id']});
  }
  for (final r in await db.query('month_budgets')) {
    put('monthBudgets', '${r['category_id']}_${r['month']}', {
      'categoryId': r['category_id'],
      'month': r['month'],
      'cents': r['cents'],
    });
  }
  for (final r in await db.query('incomes')) {
    put('incomes', r['id']!, {'month': r['month'], 'cents': r['cents'], 'note': r['note']});
  }
  if (!await _write(ops)) throw StateError('Could not upload the data of this phone.');
  // The phone keeps only the default categories, for the next new profile.
  await db.transaction((txn) async {
    for (final t in ['purchases', 'vendors', 'month_budgets', 'incomes', 'categories']) {
      await txn.delete(t);
    }
    await _seedCategories(txn);
  });
}

/// Turns raw notifications captured since the last run into purchases of the selected profile.
/// Each raw row is read once, so deleting a purchase does not bring it back.
Future<void> importNotifications() async {
  if (_deleting) return; // a write now would stay in the profile that is being deleted
  await _clearImported();
  final last = await metaValue('last_raw_id') ?? 0;
  final rows = await db.query('raw_notifications', where: 'id > ?', whereArgs: [last], orderBy: 'id');
  if (rows.isEmpty) return;
  final patterns = {
    for (final a in await listenApps()) a.package: [for (final p in a.patterns) p.pattern],
  };
  List<void Function(WriteBatch)> ops(String profile, {bool refused = false}) => [
    for (final r in rows)
      if (parseAlert(r['title'] as String?, (r['big_text'] ?? r['text']) as String?, patterns[r['package']] ?? [])
          case final p?)
        // The post time is the id, so two imports that run at the same time write one purchase.
        (b) => b.set(_col('purchases', profile).doc('${r['posted_at']}'), {
          'cents': p.cents,
          'vendor': p.vendor,
          'time': r['posted_at'],
          'categoryId': null,
          'source': 'card',
          'note': null,
          'resolved': false,
          'seen': false,
          if (refused) 'refused': true,
        }),
  ];
  final target = profileId;
  final next = rows.last['id'] as int;
  final sending = _write(ops(target)).then((sent) async {
    // A profile that is no longer shared refuses the write. These purchases go to the own profile instead.
    if (sent || target == me) return;
    _send(ops(me, refused: true));
    await selectProfile(me);
  });
  // A refusal can come after this app stops, so the rows stay until the shared profile answers.
  // Known limit: an offline edit to such a purchase before that answer can be overwritten by the next import.
  target == me ? await _advance(next) : sending.then((_) => _advance(next));
}

/// Moves the import cursor forward, never back.
Future<void> _advance(int next) async {
  if ((await metaValue('last_raw_id') ?? 0) < next) await setMeta('last_raw_id', next);
  await _clearImported();
}

/// Clears the text of the imported alerts. The newest alert of each app keeps its text for the pattern dialog.
/// The rows stay, so no alert imports twice.
Future<void> _clearImported() async => db.rawUpdate(
  'UPDATE raw_notifications SET title = NULL, text = NULL, big_text = NULL '
  'WHERE id <= ? AND id NOT IN (SELECT MAX(id) FROM raw_notifications GROUP BY package)',
  [await metaValue('last_raw_id') ?? 0],
);

/// Sends new card purchases to the cloud while the app is closed. Offline, Firestore keeps them and sends them later.
Future<void> uploadPurchases() async {
  final user = await FirebaseAuth.instance.authStateChanges().first;
  if (user == null) return;
  me = user.uid;
  profileId = await _pref('profile_$me') ?? me;
  await importNotifications();
  await _fs.waitForPendingWrites().timeout(const Duration(seconds: 30), onTimeout: () {});
  await updateNotice();
}

/// Counts the new purchases of the selected profile for the Kotlin notification, then updates it.
Future<void> updateNotice() async {
  final unseen = await _read(_col('purchases').where('seen', isEqualTo: false).get);
  await setMeta('unseen', unseen.size);
  await platform.invokeMethod('updateNotice');
}

Purchase _purchase(DocumentSnapshot<Map<String, dynamic>> d) {
  final r = d.data()!;
  return (
    id: int.parse(d.id),
    cents: r['cents'],
    vendor: r['vendor'],
    time: DateTime.fromMillisecondsSinceEpoch(r['time']),
    categoryId: r['categoryId'],
    source: r['source'] ?? 'manual', // missing if an edit saved a purchase that another phone deleted
    note: r['note'],
    resolved: r['resolved'] ?? false,
    seen: r['seen'] ?? true,
    refused: r['refused'] ?? false,
  );
}

/// Purchases from [from] (included) to [to] (excluded).
/// With [server], only the server answers, so a list that must be complete cannot miss months
/// that the phone's copy does not have.
Future<List<Purchase>> purchases(DateTime from, DateTime to, {bool server = false}) async {
  final q = _col('purchases')
      .where('time', isGreaterThanOrEqualTo: from.millisecondsSinceEpoch)
      .where('time', isLessThan: to.millisecondsSinceEpoch);
  final s = server ? await q.get(_server).timeout(const Duration(seconds: 10)) : await _read(q.get);
  return [for (final d in s.docs) _purchase(d)];
}

Future<List<Purchase>> categoryPurchases(int categoryId) async => [
  for (final d in (await _read(_col('purchases').where('categoryId', isEqualTo: categoryId).get)).docs) _purchase(d),
];

Future<int> purchaseCount(int categoryId) async => (await categoryPurchases(categoryId)).length;

const _server = GetOptions(source: Source.server);

/// Like [purchaseCount], but only from the server: the phone's copy has only the months already opened.
Future<int> serverPurchaseCount(int categoryId) async =>
    (await _col('purchases')
            .where('categoryId', isEqualTo: categoryId)
            .get(_server)
            .timeout(const Duration(seconds: 5)))
        .size;

/// The results of the last vendors() and categories(), for pages that show them before they load again.
var lastVendors = <String, Vendor>{};
var lastCategories = <Category>[];

Future<Map<String, Vendor>> vendors() async => lastVendors = {
  for (final d in (await _read(_col('vendors').get)).docs)
    d.id: (key: d.id, displayName: d['displayName'] as String?, categoryId: d['categoryId'] as int?),
};

Future<List<Category>> categories() async => lastCategories = [
  for (final d in (await _read(_col('categories').get)).docs)
    (id: int.parse(d.id), name: d['name'] as String, budgetCents: d['budgetCents'] as int?),
]..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));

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
  final key = vendorKey(vendor);
  _send([
    (b) => b.set(_col('purchases').doc('${id ?? _newId()}'), {
      'cents': cents,
      'vendor': vendor,
      'time': time.millisecondsSinceEpoch,
      'categoryId': categoryId,
      'note': note,
      'resolved': resolved,
      'refused': FieldValue.delete(), // the user has seen it
      if (id == null) ...{'source': 'manual', 'seen': true},
    }, SetOptions(merge: true)),
    // A vendor without letters ("76", "#12") has an empty key, which would be shared by all such vendors.
    if (key.isNotEmpty) (b) => b.set(_col('vendors').doc(key), {'displayName': displayName, 'categoryId': categoryId}),
  ]);
}

Future<void> markSeen(int id) async => _send([
  (b) => b.update(_col('purchases').doc('$id'), {'seen': true}),
]);

Future<void> markResolved(Iterable<int> ids, [bool resolved = true]) async => _send([
  for (final id in ids) (b) => b.update(_col('purchases').doc('$id'), {'resolved': resolved}),
]);

Future<void> deletePurchase(int id) => deletePurchases([id]);

Future<void> deletePurchases(List<int> ids) async =>
    _send([for (final id in ids) (b) => b.delete(_col('purchases').doc('$id'))]);

/// Moves purchases to the profile [to]. A category goes to the category of the same name there, else none.
/// The display name of a vendor goes along when [to] does not have one.
Future<void> movePurchases(List<Purchase> list, String to) async {
  final names = {for (final c in await categories()) c.id: c.name.toLowerCase()};
  final there = {
    for (final d in (await _read(_col('categories', to).get)).docs)
      (d['name'] as String).toLowerCase(): int.parse(d.id),
  };
  final mine = await vendors();
  final theirs = {for (final d in (await _read(_col('vendors', to).get)).docs) d.id};
  final ops = [
    for (final p in list)
      [
        (b) => b.set(_col('purchases', to).doc('${p.id}'), {
          'cents': p.cents,
          'vendor': p.vendor,
          'time': p.time.millisecondsSinceEpoch,
          'categoryId': there[names[p.categoryId]],
          'source': p.source,
          'note': p.note,
          'resolved': p.resolved,
          'seen': p.seen,
        }),
        (b) => b.delete(_col('purchases').doc('${p.id}')),
        if (mine[vendorKey(p.vendor)]?.displayName case final name? when !theirs.contains(vendorKey(p.vendor)))
          (b) => b.set(_col('vendors', to).doc(vendorKey(p.vendor)), {
            'displayName': name,
            'categoryId': there[names[p.categoryId]],
          }),
      ],
  ];
  // The copy and the delete of a purchase go in one batch, so a refused copy cannot lose the purchase.
  for (var i = 0; i < ops.length; i += 100) {
    _send([for (final o in ops.skip(i).take(100)) ...o]);
  }
}

/// Deletes the own profile with all its data, leaves the profiles of others, and deletes the invites.
/// Waits for the server, so it fails offline instead of leaving data behind.
Future<void> deleteAccountData() async {
  const wait = Duration(seconds: 20);
  Future<List<DocumentReference>> refs(Query<Map<String, dynamic>> q) async => [
    for (final d in (await q.get(_server).timeout(wait)).docs) d.reference,
  ];
  _deleting = true;
  try {
    await _fs.waitForPendingWrites().timeout(wait);
    // The profile goes first: then the rules refuse the writes of members, so nothing new comes in.
    final b = _fs.batch();
    for (final r in await refs(_fs.collection('profiles').where('members', arrayContains: me))) {
      if (r.id != me) {
        b.update(r, {
          'members': FieldValue.arrayRemove([me]),
          'emails.$me': FieldValue.delete(),
        });
      }
    }
    b.delete(_profile(me));
    await b.commit().timeout(wait);
    final gone = [
      for (final c in ['purchases', 'categories', 'vendors', 'monthBudgets', 'incomes']) ...await refs(_col(c, me)),
      ...await refs(_fs.collection('invites').where('from', isEqualTo: me)),
      ...await refs(_fs.collection('invites').where('to', isEqualTo: myEmail)),
    ];
    for (var i = 0; i < gone.length; i += 500) {
      final b = _fs.batch();
      for (final r in gone.skip(i).take(500)) {
        b.delete(r);
      }
      await b.commit().timeout(wait);
    }
  } catch (_) {
    _deleting = false;
    rethrow;
  }
}

bool _deleting = false;

Future<int> addCategory(String name) async {
  final id = _newId();
  _send([
    (b) => b.set(_col('categories').doc('$id'), {'name': name, 'budgetCents': null}),
  ]);
  return id;
}

Future<void> renameCategory(int id, String name) async => _send([
  (b) => b.update(_col('categories').doc('$id'), {'name': name}),
]);

/// Deletes a category. Its purchases and remembered vendors move to [replacement] (null = uncategorized).
/// Reads from the server, because the phone's copy can miss purchases of months not opened yet.
Future<void> deleteCategory(int id, int? replacement) async {
  Future<List<QueryDocumentSnapshot<Map<String, dynamic>>>> find(String col) async =>
      (await _col(col).where('categoryId', isEqualTo: id).get(_server).timeout(const Duration(seconds: 5))).docs;
  final inUse = [...await find('purchases'), ...await find('vendors')];
  final budgets = await find('monthBudgets');
  _send([
    for (final d in inUse) (b) => b.update(d.reference, {'categoryId': replacement}),
    for (final d in budgets) (b) => b.delete(d.reference),
    (b) => b.delete(_col('categories').doc('$id')),
  ]);
}

/// The budgets set for single months, by (category id, month key).
Future<Map<(int, int), int>> monthBudgets() async => {
  for (final d in (await _read(_col('monthBudgets').get)).docs)
    (d['categoryId'] as int, d['month'] as int): d['cents'] as int,
};

/// Sets the default budget. This month and later months lose their own budget, so they use the new default.
Future<void> setDefaultBudget(int categoryId, int? cents) async {
  final now = monthKey(DateTime.now());
  final budgets = (await _read(_col('monthBudgets').where('categoryId', isEqualTo: categoryId).get)).docs;
  _send([
    (b) => b.update(_col('categories').doc('$categoryId'), {'budgetCents': cents}),
    for (final d in budgets)
      if (d['month'] as int >= now) (b) => b.delete(d.reference),
  ]);
}

/// Sets the budget of one month. Null removes it, so that month uses the default.
Future<void> setMonthBudget(int categoryId, int month, int? cents) async {
  final doc = _col('monthBudgets').doc('${categoryId}_$month');
  _send([
    (b) => cents == null ? b.delete(doc) : b.set(doc, {'categoryId': categoryId, 'month': month, 'cents': cents}),
  ]);
}

/// Default incomes (month null) first, then one-time incomes by month.
Future<List<Income>> incomes() async => [
  for (final d in (await _read(_col('incomes').get)).docs)
    (id: int.parse(d.id), month: d['month'] as int?, cents: d['cents'] as int, note: d['note'] as String),
]..sort((a, b) => (a.month ?? 0) != (b.month ?? 0) ? (a.month ?? 0) - (b.month ?? 0) : a.id.compareTo(b.id));

/// Saves an income: new when [id] is null. A null [month] makes it a default income for every month.
Future<void> saveIncome({int? id, required int? month, required int cents, required String note}) async => _send([
  (b) => b.set(_col('incomes').doc('${id ?? _newId()}'), {'month': month, 'cents': cents, 'note': note}),
]);

Future<void> deleteIncome(int id) async => _send([(b) => b.delete(_col('incomes').doc('$id'))]);

/// Spending per category id from [from] (included) to [to] (excluded). Key null = uncategorized.
Future<Map<int?, int>> totals(DateTime from, DateTime to) async {
  final sums = <int?, int>{};
  for (final p in await purchases(from, to)) {
    sums[p.categoryId] = (sums[p.categoryId] ?? 0) + p.cents;
  }
  return sums;
}

/// The user's own profile first, then the profiles shared with them.
Future<List<Profile>> profiles() async => [
  for (final d in (await _read(_fs.collection('profiles').where('members', arrayContains: me).get)).docs)
    (id: d.id, name: d['name'] as String),
]..sort((a, b) => a.id == me ? -1 : (b.id == me ? 1 : a.name.compareTo(b.name)));

/// The people who can open the user's own profile, by uid, with their email.
Future<Map<String, String>> sharedWith() async {
  final emails = Map<String, String>.from((await _read(_profile(me).get))['emails'] as Map);
  return emails..remove(me);
}

Future<void> removeAccess(String uid) async => _send([
  (b) => b.update(_profile(me), {
    'members': FieldValue.arrayRemove([uid]),
    'emails.$uid': FieldValue.delete(),
  }),
]);

Invite _invite(DocumentSnapshot<Map<String, dynamic>> d) => (
  from: d['from'] as String,
  fromName: d['fromName'] as String,
  fromEmail: d.data()?['fromEmail'] as String?,
  to: d['to'] as String,
);

Future<List<Invite>> invitesToMe() async => [
  for (final d in (await _read(_fs.collection('invites').where('to', isEqualTo: myEmail).get)).docs) _invite(d),
];

Future<List<Invite>> invitesSent() async => [
  for (final d in (await _read(_fs.collection('invites').where('from', isEqualTo: me).get)).docs) _invite(d),
];

DocumentReference<Map<String, dynamic>> _inviteDoc(String from, String to) =>
    _fs.collection('invites').doc('${from}_$to');

/// One write for all emails: offline, two writes started at the same moment are not both kept on the phone.
Future<void> sendInvites(List<String> emails) async => _send([
  for (final email in emails)
    (b) => b.set(_inviteDoc(me, email), {'from': me, 'fromName': myName, 'fromEmail': myEmail, 'to': email}),
]);

/// Deletes an invite: the receiver declines it, or the sender takes it back.
Future<void> deleteInvite(Invite i) async => _send([(b) => b.delete(_inviteDoc(i.from, i.to))]);

/// Joins the sender's profile. Returns false if Firestore refused, for example while offline.
Future<bool> acceptInvite(Invite i) => _write([
  (b) => b.update(_profile(i.from), {
    'members': FieldValue.arrayUnion([me]),
    'emails.$me': myEmail,
  }),
  (b) => b.delete(_inviteDoc(i.from, i.to)),
]);

Future<int?> metaValue(String key) async =>
    Sqflite.firstIntValue(await db.query('meta', columns: ['value'], where: 'key = ?', whereArgs: [key]));

Future<void> setMeta(String key, int value) =>
    db.insert('meta', {'key': key, 'value': value}, conflictAlgorithm: ConflictAlgorithm.replace);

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
