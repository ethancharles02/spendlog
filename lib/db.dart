import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:cloud_firestore_platform_interface/cloud_firestore_platform_interface.dart'
    show FieldValueFactoryPlatform;
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:sqflite/sqflite.dart';

import 'logic.dart';
import 'main.dart' show closePages, platform, say;

// Profiles live in Firestore: profiles/{owner uid}/{purchases, categories, vendors, monthBudgets, incomes}.
// Without sign-in, an in-memory Firestore holds the profile 'local' and saves it to local_data.json on this phone.
// SQLite keeps what belongs to this phone: raw_notifications (written by the Kotlin CardListener), meta,
// csv_mappings and the listen settings. Its purchases and categories tables are from before Firestore, unused.
late final Database db;
FirebaseFirestore _fs = FirebaseFirestore.instance;

/// True while nobody is signed in: the data stays on this phone.
bool get isLocal => _local;
bool _local = false;

/// The fake swaps the FieldValue code of the whole app, so the cloud must get the real one back.
/// FieldValue keeps the code that its first use finds, so phone-only writes must never use FieldValue.
FieldValueFactoryPlatform? _realFieldValues;

const _profileCols = ['purchases', 'categories', 'vendors', 'monthBudgets', 'incomes'];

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

/// [email] is the owner's.
typedef Profile = ({String id, String name, String? email});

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

// The apps that CardListener.kt listens to, and the patterns that read their alerts.
// CardListener reads them here. A copy goes to users/{uid}, which no profile member can read.
Future<void> _v9(Database db) async {
  await db.execute('CREATE TABLE listen_apps (package TEXT PRIMARY KEY, label TEXT NOT NULL)');
  await db.execute(
    'CREATE TABLE listen_patterns (id INTEGER PRIMARY KEY, package TEXT NOT NULL, pattern TEXT NOT NULL)',
  );
  await _seedListening(db);
}

/// The listen settings of a new phone: Discover with its pattern.
Future<void> _seedListening(DatabaseExecutor db) async {
  await db.insert('listen_apps', {'package': _discover, 'label': 'Discover'});
  await db.insert('listen_patterns', {'package': _discover, 'pattern': _discoverPattern});
}

const _discover = 'com.discoverfinancial.mobile';
const _discoverPattern = 'A transaction of {amount} has been initiated at {vendor} on';

/// Whether [apps] is what [_seedListening] makes, so the user changed nothing on this phone.
bool _isSeed(List<ListenApp> apps) =>
    apps.length == 1 &&
    apps.first.package == _discover &&
    apps.first.enabled &&
    apps.first.patterns.map((p) => p.pattern).join('\n') == _discoverPattern;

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

Future<void> addListenApp(String package, String label) async {
  await db.insert('listen_apps', {'package': package, 'label': label}, conflictAlgorithm: ConflictAlgorithm.ignore);
  await _saveListening();
}

Future<void> setListenAppEnabled(String package, bool on) async {
  await db.update('listen_apps', {'enabled': on ? 1 : 0}, where: 'package = ?', whereArgs: [package]);
  await _saveListening();
}

Future<void> deleteListenApp(String package) async {
  await db.transaction((t) async {
    await t.delete('listen_patterns', where: 'package = ?', whereArgs: [package]);
    await t.delete('listen_apps', where: 'package = ?', whereArgs: [package]);
  });
  await _saveListening();
}

Future<void> savePattern(String package, int? id, String pattern) async {
  await (id == null
      ? db.insert('listen_patterns', {'package': package, 'pattern': pattern})
      : db.update('listen_patterns', {'pattern': pattern}, where: 'id = ?', whereArgs: [id]));
  await _saveListening();
}

Future<void> deletePattern(int id) async {
  await db.delete('listen_patterns', where: 'id = ?', whereArgs: [id]);
  await _saveListening();
}

Future<void> setListeningOff(bool off) async {
  await setMeta('listening_off', off ? 1 : 0);
  await _saveListening();
}

DocumentReference<Map<String, dynamic>> get _user => _fs.collection('users').doc(me);

/// Sends the listen settings to the user's own document, when signed in.
/// Before the first sync on this phone, they stay here: that sync merges them with the account's.
Future<void> _saveListening() async {
  if (_local || await metaValue('listening_synced') != 1) return;
  final off = await metaValue('listening_off') == 1;
  final apps = await listenApps();
  _send([
    (b) => b.set(_user, {
      'listening': {
        'off': off,
        'apps': [
          for (final a in apps)
            {
              'package': a.package,
              'label': a.label,
              'enabled': a.enabled,
              'patterns': [for (final p in a.patterns) p.pattern],
            },
        ],
      },
    }),
  ]);
}

/// Ends when the listen settings of the account are on this phone.
Future<void> listeningLoaded = Future.value();

/// At sign-in, the account's listen settings replace the phone's. The first time on this phone, the two merge,
/// so that a phone with only the default app does not replace the apps of another phone.
Future<void> _loadListening() async {
  final signOuts = _signOuts;
  final DocumentSnapshot<Map<String, dynamic>> d;
  try {
    d = await _user.get(_server).timeout(const Duration(seconds: 10));
  } catch (_) {
    return; // offline: the next start tries again
  }
  if (signOuts != _signOuts) return; // signed out meanwhile: the rules must not go to the next account
  final l = d.data()?['listening'] as Map?;
  final first = await metaValue('listening_synced') != 1;
  // Without own changes on this phone there is nothing to merge: what the user turned off or deleted stays so.
  final replace = !first || _isSeed(await listenApps());
  if (l != null) {
    await db.transaction((t) async {
      if (replace) {
        await t.delete('listen_patterns');
        await t.delete('listen_apps');
      }
      for (final a in (l['apps'] as List).cast<Map>()) {
        await t.insert('listen_apps', {
          'package': a['package'],
          'label': a['label'],
          'enabled': a['enabled'] == false ? 0 : 1,
        }, conflictAlgorithm: ConflictAlgorithm.ignore);
        for (final p in a['patterns'] as List) {
          final same = await t.query(
            'listen_patterns',
            where: 'package = ? AND pattern = ?',
            whereArgs: [a['package'], p],
          );
          if (same.isEmpty) {
            await t.insert('listen_patterns', {'package': a['package'], 'pattern': p});
          }
        }
      }
    });
    if (replace) await setMeta('listening_off', l['off'] == true ? 1 : 0);
  }
  await setMeta('listening_synced', 1);
  if (first || l == null) await _saveListening();
}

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

/// The CSV export setup of this phone, as JSON. It is not sent to the cloud.
Future<String?> exportSetup() => _pref('export_setup');
Future<void> setExportSetup(String json) => _setPref('export_setup', json);

/// The import columns chosen for files with this [header], as JSON.
Future<String?> importColumns(List<String> header) => _pref('import_columns ${header.join(',')}');
Future<void> setImportColumns(List<String> header, String json) => _setPref('import_columns ${header.join(',')}', json);

/// True after the user chose to use the app without an account. After sign-out, the app asks again.
final skippedSignIn = ValueNotifier(false);

Future<void> loadSkippedSignIn() async => skippedSignIn.value = await _pref('skip_sign_in') == '1';

Future<void> setSkippedSignIn(bool skip) async {
  skippedSignIn.value = skip;
  await _setPref('skip_sign_in', skip ? '1' : '0');
}

/// Opens [id] and remembers it, so the next start of the app opens it again.
Future<void> selectProfile(String id) async {
  profileId = id;
  lastVendors = {}; // they belong to the profile that was open
  lastCategories = [];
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
Future<S> _read<S>(Future<S> Function([GetOptions? options]) get, {bool server = false}) async {
  if (server) return get(_server).timeout(const Duration(seconds: 10));
  await _applied;
  if (Zone.current[#afterSave] case Completer(isCompleted: false)) return get(_cache);
  S result;
  if (DateTime.now().isBefore(_offlineUntil)) {
    result = await get(_cache);
  } else {
    try {
      // Online means slow at most, so wait longer: the copy can miss data. Some working networks look offline.
      result = await get().timeout(Duration(seconds: await isOnline() ? 10 : 3));
    } catch (e) {
      if (e is! TimeoutException && !(e is FirebaseException && e.code == 'unavailable')) rethrow;
      _offlineUntil = DateTime.now().add(const Duration(minutes: 1));
      result = await get(_cache);
    }
  }
  if (result is QuerySnapshot) showsCopy = !_local && result.metadata.isFromCache;
  return result;
}

const _cache = GetOptions(source: Source.cache);

/// Runs a page's [load] after a change on this phone. First from the phone's copy, so the change shows at once.
/// Then from the server, because the copy can miss data, or the profile is no longer shared.
Future<void> afterSave(Future<void> Function() load) async {
  final running = Completer<void>(); // timers that the load starts keep the zone, and must read the server again
  try {
    await runZoned(load, zoneValues: {#afterSave: running});
  } finally {
    running.complete();
  }
  await load();
}

/// Ends when the phone's copy has the writes so far. The plugin runs writes and reads on separate threads,
/// so a read right after a write can otherwise miss it.
Future<void> _applied = Future.value();

Future<void> _untilApplied(_Op op) async {
  bool same(Map<String, dynamic>? now) => op.data == null
      ? now == null
      : now != null &&
            op.data!.entries.every(
              (e) =>
                  e.key.contains('.') ||
                  (e.value is! num && e.value is! String && e.value is! bool?) ||
                  now[e.key] == e.value,
            );
  for (var i = 0; i < 50; i++) {
    Map<String, dynamic>? now;
    try {
      now = (await op.doc.get(_cache)).data();
    } catch (_) {} // not in the copy
    if (same(now)) return;
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

typedef _Op = ({DocumentReference<Map<String, dynamic>> doc, Map<String, dynamic>? data});

/// A batch that also remembers what it writes. Data null = a delete.
class _Recorder implements WriteBatch {
  _Recorder(this._batch);
  final WriteBatch _batch;
  final done = <_Op>[];

  void _add(DocumentReference doc, Object? data) =>
      done.add((doc: doc as DocumentReference<Map<String, dynamic>>, data: data as Map<String, dynamic>?));

  @override
  void delete(DocumentReference document) {
    _add(document, null);
    _batch.delete(document);
  }

  @override
  void set<T>(DocumentReference<T> document, T data, [SetOptions? options]) {
    _add(document, data);
    _batch.set(document, data, options);
  }

  @override
  void update<T>(DocumentReference<T> document, T data) {
    _add(document, data);
    _batch.update(document, data);
  }

  @override
  Future<void> commit() => _batch.commit();
}

/// Whether the last list came from the phone's copy, which has only what this phone opened before.
bool showsCopy = false;

/// Whether Android says that the internet works. Without an answer, the read itself finds out.
Future<bool> isOnline() async {
  try {
    return await platform.invokeMethod<bool>('online') ?? true;
  } catch (_) {
    return true;
  }
}

/// For a pull to refresh: the next read asks the server, also right after a slow answer.
void askServerAgain() => _offlineUntil = DateTime(0);

/// Deletes the phone's copy of the profiles, so that the next reads download everything again.
/// Returns an error message instead if the server cannot be reached or changes made offline are not sent yet,
/// because then the deleted copy would leave the app empty or lose those changes.
Future<String?> reloadFromCloud() async {
  final error = await _sendAll();
  if (error != null) return error;
  await _clearCopy();
  remoteChanges.value++; // a tab that loaded during this can have failed
  return null;
}

/// Deletes the phone's copy of all profiles. Changes not sent yet are lost.
Future<void> _clearCopy() async {
  stopWatching(); // terminate() ends the listeners
  await _applied; // its reads would start Firestore again
  await _fs.terminate();
  await _fs.clearPersistence();
  _offlineUntil = DateTime(0);
}

/// Set by tests, which have no databases folder.
@visibleForTesting
String? localDataPath;

Future<File> _localFile() async => File(localDataPath ?? '${await getDatabasesPath()}/local_data.json');

/// The user's own Google picture. Its file is next to the databases, so it shows offline and after "Clear cache".
final ownPhoto = ValueNotifier<Uint8List?>(null);

Future<File> _photoFile() async => File('${await getDatabasesPath()}/photo_$me');

/// Shows the saved picture, then gets the current one from Google without a wait.
Future<void> _loadPhoto(String? url) async {
  ownPhoto.value = null;
  final file = await _photoFile();
  try {
    // Another user's picture stays when Google ends a session without a sign-out in the app.
    for (final f in file.parent.listSync()) {
      if (f.path.startsWith('${file.parent.path}/photo_') && f.path != file.path) f.deleteSync();
    }
    if (file.existsSync()) ownPhoto.value = file.readAsBytesSync();
  } catch (e) {
    debugPrint('Picture not read: ${e.runtimeType}'); // the letter shows
  }
  if (url == null) return;
  _downloadPhoto(url, file).catchError((Object e) => debugPrint('Picture failed: ${e.runtimeType}')).ignore();
}

Future<void> _downloadPhoto(String url, File file) async {
  final (signOuts, owner) = (_signOuts, me);
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
  try {
    final response = await (await client.getUrl(Uri.parse(url))).close();
    if (response.statusCode != 200) return;
    final bytes = await consolidateHttpClientResponseBytes(response);
    if (signOuts != _signOuts || owner != me || listEquals(bytes, ownPhoto.value)) return; // another user, or no change
    file.writeAsBytesSync(bytes);
    ownPhoto.value = bytes;
  } finally {
    client.close();
  }
}

/// Lets tests use a fake Firestore as the cloud.
@visibleForTesting
void useCloud(FirebaseFirestore fs, String uid) {
  _fs = fs;
  _local = false;
  _queuedTo = 0; // like a restart of the app
  me = profileId = uid;
}

/// The saved data of the phone-only profile: collection, then document id, then fields. Null if there is none.
Future<Map<String, dynamic>?> _readLocal() async {
  final file = await _localFile();
  return file.existsSync() ? jsonDecode(await file.readAsString()) as Map<String, dynamic> : null;
}

var _saving = Future<void>.value();

/// A file save that has not started yet. It will have all changes until then, so they share it.
Future<void>? _nextSave;

/// Saves the phone-only profile. Saves run one after the other, and a save replaces the file only when complete.
Future<void> _saveLocal(FirebaseFirestore fs) =>
    _nextSave ??= _saving = _saving.catchError((Object _) {}).then((_) async {
      _nextSave = null;
      final data = {
        for (final c in _profileCols)
          c: {for (final d in (await fs.collection('profiles').doc('local').collection(c).get()).docs) d.id: d.data()},
      };
      final file = await _localFile();
      final tmp = File('${file.path}.tmp');
      await tmp.writeAsString(jsonEncode(data), flush: true);
      await tmp.rename(file.path);
    });

/// Opens the phone-only profile, for use without an account. The first start gets the default categories.
Future<void> startLocal() async {
  await _saving.catchError((Object _) {}); // reads the file after the last save
  stopWatching();
  _realFieldValues ??= FieldValueFactoryPlatform.instance;
  final fs = _fs = FakeFirebaseFirestore();
  _local = true;
  me = profileId = 'local';
  _deleting = false;
  _pending = 0;
  _earlierPending = false;
  _showPending();
  lastVendors = {};
  lastCategories = [];
  final data = await _readLocal();
  final docs = data == null
      ? [
          for (final name in _defaultCategories)
            (_col('categories').doc('${_newId()}'), {'name': name, 'budgetCents': null}),
        ]
      : [
          for (final MapEntry(key: c, value: docs) in data.entries)
            for (final MapEntry(key: id, value: d) in (docs as Map<String, dynamic>).entries)
              (_col(c).doc(id), d as Map<String, dynamic>),
        ];
  // A batch takes at most 500 writes.
  for (var i = 0; i < docs.length; i += 500) {
    final b = fs.batch();
    for (final (ref, d) in docs.skip(i).take(500)) {
      b.set(ref, d);
    }
    await b.commit();
  }
  if (data == null) await _saveLocal(fs);
}

var _signOuts = 0;

/// Deletes the column choices of CSV files. Their keys are the header text of a file, which can hold bank data.
Future<void> _clearCsvColumns(DatabaseExecutor t) async {
  await t.delete('prefs', where: "key LIKE 'import_columns %'");
  await t.delete('csv_mappings');
}

/// Removes the data of the user from the phone before sign-out, so that the next account does not see it.
/// Changes not sent yet are lost: after sign-out, Firestore can no longer send them.
Future<void> clearForSignOut() async {
  _signOuts++;
  await _clearCopy();
  // The alert text and the listen settings of this user must not go to the next user of the phone.
  await db.rawUpdate('UPDATE raw_notifications SET title = NULL, text = NULL, big_text = NULL');
  await db.transaction((t) async {
    final discover = await t.query('listen_apps', where: 'package = ? AND enabled = 1', whereArgs: [_discover]);
    await t.delete('listen_patterns');
    await t.delete('listen_apps');
    // 'listening_off' stays: the app must not start to read notifications again because of a sign-out.
    await t.delete('meta', where: "key = 'listening_synced'");
    await _seedListening(t);
    if (discover.isEmpty) await t.update('listen_apps', {'enabled': 0}); // the same for only Discover
    await _clearCsvColumns(t);
  });
  lastVendors = {};
  lastProfiles = [];
  lastCategories = [];
  _pending = 0;
  _showPending();
  await setSkippedSignIn(false);
  await setMeta('unseen', 0);
  await platform.invokeMethod('updateNotice');
  ownPhoto.value = null;
  final photo = await _photoFile();
  if (photo.existsSync()) photo.deleteSync();
}

DateTime? _leftProfile;

/// Opens the own profile, because the owner of the selected one no longer shares it.
/// Closes the pages above the tabs: they show the other profile, but would save to the own one.
Future<void> leaveProfile() async {
  _leftProfile = DateTime.now();
  final saved = selectProfile(me);
  closePages();
  remoteChanges.value++; // the open tab loads the own profile
  say('That profile is no longer shared with you. Your own profile is open now.');
  await saved;
}

/// Logs a page load that failed. A shared profile that refuses reads is no longer shared, so the own profile opens.
/// Returns true when the page can load again with the own profile.
bool loadFailed(Object e, {bool tell = true}) {
  debugPrint('Load failed: $e');
  if ('$e'.contains('already been terminated')) return false; // a sign-out ended it: nothing to tell the user
  final denied = e is FirebaseException && e.code == 'permission-denied';
  // Another load of the profile that was just left: it loads again without a message.
  if (denied && profileId == me && DateTime.now().difference(_leftProfile ?? DateTime(0)).inSeconds < 5) return true;
  if (!denied || profileId == me) {
    if (tell) {
      say('Could not load your data. Try again.');
    }
    return false;
  }
  leaveProfile();
  return true;
}

/// Queues writes without waiting for the server. Offline, Firestore keeps them on the phone and sends them
/// when the connection is back.
/// Returns void, not a Future: a caller that waits for it would hang offline.
void _send(List<void Function(WriteBatch)> ops) {
  final signOuts = _signOuts;
  _write(ops).then((saved) {
    if (saved || signOuts != _signOuts) return;
    say('Your last change was not saved. Try again.');
  });
}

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
    final batch = _Recorder(_fs.batch());
    for (final op in ops.skip(i).take(500)) {
      op(batch);
    }
    commits.add(batch.commit());
    if (_local) {
      _applied = Future.wait([_applied, commits.last]).then((_) {}, onError: (Object _) {});
      continue;
    }
    // A batch applies as a whole, so its first and last write stand for all of them.
    _applied = Future.wait([_applied, _untilApplied(batch.done.first), _untilApplied(batch.done.last)]);
  }
  _pending++;
  _showPending();
  final (fs, local) = (_fs, _local);
  try {
    await Future.wait(commits);
    if (local) await _saveLocal(fs);
    return true;
  } catch (e) {
    debugPrint('Firestore write failed: $e');
    return false;
  } finally {
    if (_pending > 0) _pending--; // sign-out resets the count while commits can still end
    _showPending();
  }
}

/// Opens the user's own profile, and moves the phone-only data into it. Returns the number of purchases moved.
Future<int> startSession(User user) async {
  await _saving.catchError((Object _) {}); // the last change of the phone-only profile is in the file
  stopWatching();
  _fs = FirebaseFirestore.instance;
  _local = false;
  if (_realFieldValues != null) FieldValueFactoryPlatform.instance = _realFieldValues!;
  me = profileId = user.uid;
  await _loadPhoto(user.photoURL);
  _deleting = false;
  lastVendors = {};
  lastProfiles = [];
  lastCategories = [];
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
  }
  final moved = await moveLocal(
    profile.exists
        ? null
        : {
            'name': myName,
            'members': [me],
            'emails': {me: myEmail},
          },
  );
  // The profile selected last time. If it is no longer shared, its first read fails and the own profile opens.
  if (profile.exists) profileId = await _pref('profile_$me') ?? me;
  // Not awaited, so an offline start stays fast.
  listeningLoaded = _loadListening().catchError((Object e) => debugPrint('Listen settings failed: $e'));
  return moved;
}

/// Moves the phone-only data into the profile [me], then deletes it from the phone. Returns the number of purchases.
/// [newProfile] creates the profile, which gets all the data. An existing profile gets the purchases and vendor names.
@visibleForTesting
Future<int> moveLocal(Map<String, Object>? newProfile) async {
  final local = await _readLocal();
  Map<String, dynamic> docs(String c) => (local?[c] as Map<String, dynamic>?) ?? {};
  final moved = docs('purchases').length;
  if (newProfile == null) {
    if (moved > 0) await _mergeLocal(docs);
  } else {
    // The profile goes last: after a stop halfway, the next start finds no profile and moves all again.
    final ops = <void Function(WriteBatch)>[
      for (final c in _profileCols)
        for (final MapEntry(key: id, value: d) in docs(c).entries)
          (b) => b.set(_col(c, me).doc(id), d as Map<String, dynamic>),
      if (local == null)
        for (final name in _defaultCategories)
          (b) => b.set(_col('categories', me).doc('${_newId()}'), {'name': name, 'budgetCents': null}),
    ];
    await _writeOrThrow(ops);
    await _writeOrThrow([(b) => b.set(_profile(me), newProfile)]);
  }
  final file = await _localFile();
  if (file.existsSync()) await file.delete();
  return moved;
}

/// Adds the phone-only purchases and vendor names to an existing profile. A category goes to the category
/// of the same name there; one that is missing is added. The profile keeps its own budgets and incomes.
Future<void> _mergeLocal(Map<String, dynamic> Function(String) docs) async {
  // From the server: the phone's copy can be empty, and then categories would be added twice.
  Future<List<QueryDocumentSnapshot<Map<String, dynamic>>>> read(String c) async =>
      (await _col(c).get(_server).timeout(const Duration(seconds: 15))).docs;
  final there = {for (final d in await read('categories')) (d['name'] as String).toLowerCase(): int.parse(d.id)};
  final theirVendors = {for (final d in await read('vendors')) d.id};
  final ops = <void Function(WriteBatch)>[];
  final ids = <String, int?>{}; // local category id to the profile's
  for (final MapEntry(key: id, value: c) in docs('categories').entries) {
    final name = (c as Map<String, dynamic>)['name'] as String;
    ids[id] = there[name.toLowerCase()];
  }
  int? category(Object? localId) {
    if (localId == null) return null;
    final key = '$localId';
    final c = docs('categories')[key];
    if (ids[key] == null && c is Map<String, dynamic>) {
      ids[key] = int.parse(key);
      ops.add((b) => b.set(_col('categories').doc(key), {'name': c['name'], 'budgetCents': null}));
    }
    return ids[key];
  }

  for (final MapEntry(key: id, value: p) in docs('purchases').entries) {
    final d = Map<String, dynamic>.from(p as Map);
    d['categoryId'] = category(d['categoryId']);
    ops.add((b) => b.set(_col('purchases').doc(id), d));
  }
  for (final MapEntry(key: key, value: v) in docs('vendors').entries) {
    if (theirVendors.contains(key)) continue;
    final d = Map<String, dynamic>.from(v as Map);
    d['categoryId'] = category(d['categoryId']);
    ops.add((b) => b.set(_col('vendors').doc(key), d));
  }
  await _writeOrThrow(ops);
}

/// Waits for the server, so that the phone-only data is deleted only after the cloud has it.
Future<void> _writeOrThrow(List<void Function(WriteBatch)> ops) async {
  if (!await _write(ops).timeout(const Duration(seconds: 30), onTimeout: () => false)) {
    throw StateError('Could not move the data from this phone. Connect to the internet and try again.');
  }
}

/// The last alert that this run of the app queued. An import must not repeat it before the server answers:
/// that would undo what the user changed in the purchase since then.
var _queuedTo = 0;

/// Ends when the server has answered for the alerts that this run of the app queued.
Future<void> _alertsSent = Future.value();

/// True if the write of an alert to [profile] waits for the server's answer, false if it needs no write,
/// or null if this phone never wrote it.
Future<bool?> _waits(String profile, int id) async {
  try {
    final d = await _col('purchases', profile).doc('$id').get(const GetOptions(source: Source.cache));
    return d.exists && d.metadata.hasPendingWrites; // not there: the user deleted or moved it
  } catch (_) {
    return null; // unknown to the phone's copy
  }
}

/// Turns raw notifications captured since the last run into purchases of the selected profile.
/// Each raw row is read once, so deleting a purchase does not bring it back.
Future<void> importNotifications() async {
  if (_deleting) return; // a write now would stay in the profile that is being deleted
  await _clearImported();
  final last = max(await metaValue('last_raw_id') ?? 0, _queuedTo);
  final rows = await db.query('raw_notifications', where: 'id > ?', whereArgs: [last], orderBy: 'id');
  if (rows.isEmpty) return;
  final patterns = {
    for (final a in await listenApps()) a.package: [for (final p in a.patterns) p.pattern],
  };
  final target = profileId;
  // The app can stop before a shared profile answers. Then these alerts are already written, and a second write
  // would undo what the members changed since then.
  final waits = {
    if (target != me)
      for (final r in rows) r['id']: await _waits(target, r['posted_at'] as int),
  };
  List<void Function(WriteBatch)> ops(String profile, {bool refused = false}) => [
    for (final r in rows)
      if (parseAlert(r['title'] as String?, (r['big_text'] ?? r['text']) as String?, patterns[r['package']] ?? [])
          case final p? when waits[r['id']] != false)
        // The post time is the id, so two imports that run at the same time write one purchase.
        if (waits[r['id']] == true && !refused)
          // Changes nothing, but the server answers it like the write that waits.
          (b) => b.update(_col('purchases', profile).doc('${r['posted_at']}'), {'source': 'card'})
        else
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
  final next = _queuedTo = rows.last['id'] as int;
  final sending = _write(ops(target)).then((sent) async {
    // A profile that is no longer shared refuses the write. These purchases go to the own profile instead.
    if (sent || target == me) return;
    _send(ops(me, refused: true));
    if (profileId == target) await leaveProfile();
  });
  // A refusal can come after this app stops, so the rows stay until the shared profile answers.
  _alertsSent = target == me ? sending : sending.then((_) => _advance(next));
  if (target == me) await _advance(next);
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

/// Sends new card purchases to the cloud while the app is closed. Returns false if some are not sent yet.
Future<bool> uploadPurchases() async {
  final user = await FirebaseAuth.instance.authStateChanges().first;
  if (user == null) return true;
  me = user.uid;
  profileId = await _pref('profile_$me') ?? me;
  await importNotifications();
  var sent = true;
  // The alerts first: right after the import, waitForPendingWrites() can miss them.
  await _alertsSent
      .then((_) => _fs.waitForPendingWrites())
      .timeout(const Duration(seconds: 30), onTimeout: () => sent = false);
  // Fails when the profile is no longer shared. Another try would not help.
  await updateNotice().catchError((Object e) => debugPrint('Notice not updated: ${e.runtimeType}'));
  return sent;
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
  final s = await _read(q.get, server: server);
  return [for (final d in s.docs) _purchase(d)];
}

/// The newest purchase from [from] until [to], or null when there is none.
Future<Purchase?> newestPurchase(DateTime from, DateTime to) async {
  final q = _col('purchases')
      .where('time', isGreaterThanOrEqualTo: from.millisecondsSinceEpoch)
      .where('time', isLessThan: to.millisecondsSinceEpoch)
      .orderBy('time', descending: true)
      .limit(1);
  return (await _read(q.get)).docs.map(_purchase).firstOrNull;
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

/// Goes up when another phone changes the open profile while the app is on screen.
final remoteChanges = ValueNotifier(0);
final _watches = <StreamSubscription<QuerySnapshot<Map<String, dynamic>>>>[];
String? _watching;
Timer? _bump;

/// Listens to the open profile: the server then sends only what another phone changes, in about a second.
/// That costs far fewer reads than asking again every few seconds. Older months are not watched.
void watchProfile() {
  if (_local || _watching == profileId) return;
  stopWatching();
  _watching = profileId;
  final now = DateTime.now();
  final since = DateTime(now.year, now.month - 1).millisecondsSinceEpoch;
  for (final q in <Query<Map<String, dynamic>>>[
    _col('purchases').where('time', isGreaterThanOrEqualTo: since),
    for (final c in ['categories', 'vendors', 'monthBudgets', 'incomes']) _col(c),
  ]) {
    _watches.add(
      q.snapshots().listen((s) {
        // Changes of this phone have pending writes, and the phone's copy is not news.
        if (s.docChanges.isEmpty || s.metadata.hasPendingWrites || s.metadata.isFromCache) return;
        _bump?.cancel();
        _bump = Timer(const Duration(milliseconds: 300), () => remoteChanges.value++);
      }, onError: (Object _) {}),
    ); // a profile no longer shared: the pages show that error
  }
}

void stopWatching() {
  _bump?.cancel();
  for (final w in _watches) {
    w.cancel();
  }
  _watches.clear();
  _watching = null;
}

/// The results of the last vendors() and categories(), for pages that show them before they load again.
var lastVendors = <String, Vendor>{};
var lastCategories = <Category>[];

/// The result of the last profiles(), so that the Profile menu opens with the picture and the name.
var lastProfiles = <Profile>[];

Future<Map<String, Vendor>> vendors({bool server = false}) async {
  final profile = profileId;
  final all = {
    for (final d in (await _read(_col('vendors').get, server: server)).docs)
      d.id: (key: d.id, displayName: d['displayName'] as String?, categoryId: d['categoryId'] as int?),
  };
  if (profile == profileId) lastVendors = all; // not after a switch to another profile
  return all;
}

Future<List<Category>> categories({bool server = false}) async {
  final profile = profileId;
  final all = [
    for (final d in (await _read(_col('categories').get, server: server)).docs)
      (id: int.parse(d.id), name: d['name'] as String, budgetCents: d['budgetCents'] as int?),
  ]..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
  if (profile == profileId) lastCategories = all;
  return all;
}

Future<void> deleteVendor(String key) async => _send([(b) => b.delete(_col('vendors').doc(key))]);

Future<void> saveVendor(Vendor v) async => _send([
  (b) => b.set(_col('vendors').doc(v.key), {'displayName': v.displayName, 'categoryId': v.categoryId}),
]);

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
      'refused': null, // the user has seen it. Not FieldValue.delete(), see _realFieldValues
      if (id == null) ...{'source': 'manual', 'seen': true},
    }, SetOptions(merge: true)),
    // A vendor without letters ("76", "#12") has an empty key, which would be shared by all such vendors.
    if (key.isNotEmpty) (b) => b.set(_col('vendors').doc(key), {'displayName': displayName, 'categoryId': categoryId}),
  ]);
}

/// Adds imported purchases to the selected profile. A category goes to the category of the same name,
/// which is added when missing. A vendor that the profile does not know yet gets the name and category.
Future<void> importPurchases(List<ImportRow> rows) async {
  final target = profileId; // the user can switch the profile while this reads
  final (cats, known) = await (categories(), vendors()).wait;
  final ids = {for (final c in cats) c.name.toLowerCase(): c.id};
  final ops = <void Function(WriteBatch)>[];
  final newVendors = <String, Map<String, Object?>>{};
  for (final r in [...rows]..sort((a, b) => a.time.compareTo(b.time))) {
    final name = r.category;
    if (name != null && !ids.containsKey(name.toLowerCase())) {
      final id = ids[name.toLowerCase()] = _newId();
      ops.add((b) => b.set(_col('categories', target).doc('$id'), {'name': name, 'budgetCents': null}));
    }
    final categoryId = name == null ? null : ids[name.toLowerCase()];
    ops.add(
      (b) => b.set(_col('purchases', target).doc('${_newId()}'), {
        'cents': r.cents,
        'vendor': r.vendor,
        'time': r.time.millisecondsSinceEpoch,
        'categoryId': categoryId,
        'source': r.source,
        'note': r.note,
        'resolved': r.resolved,
        'seen': true,
      }),
    );
    // A vendor in several rows gets the name and category of the newest one.
    final key = vendorKey(r.vendor);
    if (key.isNotEmpty && !known.containsKey(key)) newVendors[key] = {'displayName': r.name, 'categoryId': categoryId};
  }
  for (final MapEntry(:key, :value) in newVendors.entries) {
    ops.add((b) => b.set(_col('vendors', target).doc(key), value));
  }
  _send(ops);
  lastCategories = [];
  remoteChanges.value++; // the open pages load again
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
    b.delete(_user);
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
    await setMeta('listening_off', 1); // no more alerts on this phone until the user turns it on again
  } catch (_) {
    _deleting = false;
    rethrow;
  }
}

/// The parts of the own profile that [deleteData] can delete.
enum DataPart { purchases, names, vendorCategories, categories, budgets, incomes, listening }

/// Deletes [parts] of the own profile. Deleting categories also deletes their budgets and the vendors' categories.
/// Reads from the server first, so it fails offline before anything is deleted.
Future<void> deleteData(Set<DataPart> parts) async {
  const wait = Duration(seconds: 20);
  Future<List<QueryDocumentSnapshot<Map<String, dynamic>>>> all(String c) async =>
      (await _col(c, me).get(_local ? null : _server).timeout(wait)).docs;
  if (!_local) await _fs.waitForPendingWrites().timeout(wait); // so that no queued write comes back
  final has = parts.contains;
  final cats = has(DataPart.categories);
  final ops = <void Function(WriteBatch)>[];
  void drop(DocumentReference r) => ops.add((b) => b.delete(r));
  void dropAll(List<QueryDocumentSnapshot> docs) {
    for (final d in docs) {
      drop(d.reference);
    }
  }

  void change(DocumentReference r, Map<String, Object?> m) => ops.add((b) => b.set(r, m));

  if (has(DataPart.purchases)) {
    dropAll(await all('purchases'));
  } else if (cats) {
    for (final d in await all('purchases')) {
      if (d.data()['categoryId'] != null) ops.add((b) => b.update(d.reference, {'categoryId': null}));
    }
  }
  final names = has(DataPart.names), vendorCats = cats || has(DataPart.vendorCategories);
  if (names || vendorCats) {
    for (final d in await all('vendors')) {
      final v = d.data();
      final keep = {'displayName': names ? null : v['displayName'], 'categoryId': vendorCats ? null : v['categoryId']};
      keep.values.every((x) => x == null) ? drop(d.reference) : change(d.reference, keep);
    }
  }
  if (cats) {
    dropAll(await all('categories'));
  } else if (has(DataPart.budgets)) {
    for (final d in await all('categories')) {
      if (d.data()['budgetCents'] != null) ops.add((b) => b.update(d.reference, {'budgetCents': null}));
    }
  }
  if (cats || has(DataPart.budgets)) dropAll(await all('monthBudgets'));
  if (has(DataPart.incomes)) dropAll(await all('incomes'));
  if (!await _write(ops).timeout(wait, onTimeout: () => false)) throw StateError('The server did not answer.');

  if (has(DataPart.listening)) {
    if (!_local) await _user.delete().timeout(wait);
    await db.delete('listen_patterns');
    await db.delete('listen_apps');
    await db.delete('meta', where: 'key = ?', whereArgs: ['listening_off']);
    await db.rawUpdate('UPDATE raw_notifications SET title = NULL, text = NULL, big_text = NULL');
  }
  if (has(DataPart.purchases)) {
    await _clearCsvColumns(db);
    await setMeta('unseen', 0);
    await platform.invokeMethod('updateNotice');
  }
  lastVendors = {};
  lastCategories = [];
  remoteChanges.value++; // the open pages load again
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
  final target = profileId; // the user can switch the profile while this reads
  await _applied;
  Future<List<QueryDocumentSnapshot<Map<String, dynamic>>>> find(String col) async =>
      (await _col(col, target).where('categoryId', isEqualTo: id).get(_server).timeout(const Duration(seconds: 5)))
          .docs;
  final [purchases, vendors, budgets] = await Future.wait([find('purchases'), find('vendors'), find('monthBudgets')]);
  _send([
    for (final d in [...purchases, ...vendors]) (b) => b.update(d.reference, {'categoryId': replacement}),
    for (final d in budgets) (b) => b.delete(d.reference),
    (b) => b.delete(_col('categories', target).doc('$id')),
  ]);
  remoteChanges.value++; // the open pages load again
}

/// The budgets set for single months, by (category id, month key).
Future<Map<(int, int), int>> monthBudgets() async => {
  for (final d in (await _read(_col('monthBudgets').get)).docs)
    (d['categoryId'] as int, d['month'] as int): d['cents'] as int,
};

/// Sets the default budget. This month and later months lose their own budget, so they use the new default.
Future<void> setDefaultBudget(int categoryId, int? cents) async {
  final target = profileId; // the user can switch the profile while this reads
  final now = monthKey(DateTime.now());
  await _applied;
  // The phone's copy is enough: the tabs load all month budgets, and watchProfile() keeps them current.
  final budgets = (await _col('monthBudgets', target).where('categoryId', isEqualTo: categoryId).get(_cache)).docs;
  _send([
    (b) => b.update(_col('categories', target).doc('$categoryId'), {'budgetCents': cents}),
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
Future<List<Profile>> profiles() async => lastProfiles = [
  for (final d in (await _read(_fs.collection('profiles').where('members', arrayContains: me).get)).docs)
    _sharedProfile(d.id, d.data()),
]..sort((a, b) => a.id == me ? -1 : (b.id == me ? 1 : a.name.compareTo(b.name)));

/// The owner writes these fields, so a wrong type must not break the Profile menu of the members.
Profile _sharedProfile(String id, Map<String, dynamic> d) {
  final name = d['name'], emails = d['emails'];
  final email = emails is Map ? emails[id] : null;
  return (id: id, name: name is String ? name : '', email: email is String ? email : null);
}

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

/// Ends the user's access to a profile that another person shares. Returns an error message if that did not work.
/// Waits for the server, so that purchases on their way to that profile arrive before the access ends.
Future<String?> leaveShared(String id) async {
  final error = await _sendAll();
  if (error != null) return error;
  // First, or the open tabs would say that the owner stopped sharing.
  if (id == profileId) {
    await selectProfile(me);
    _leftProfile = DateTime.now();
  }
  final left = await _write([
    (b) => b.update(_profile(id), {
      'members': FieldValue.arrayRemove([me]),
      'emails.$me': FieldValue.delete(),
    }),
  ]).then<bool?>((ok) => ok).timeout(const Duration(seconds: 15), onTimeout: () => null);
  if (left == null) return 'The server has not answered yet. You will leave the profile when the phone is online.';
  if (left) return null;
  try {
    await _profile(id).get(_server).timeout(const Duration(seconds: 5));
  } on FirebaseException catch (e) {
    if (e.code == 'permission-denied') return null; // the owner ended the access first
  } catch (_) {}
  return 'Could not leave the profile. Try again.';
}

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

/// Joins the sender's profile. Returns false if Firestore refused, and null if it did not answer yet.
Future<bool?> acceptInvite(Invite i) => _write([
  (b) => b.update(_profile(i.from), {
    'members': FieldValue.arrayUnion([me]),
    'emails.$me': myEmail,
  }),
  (b) => b.delete(_inviteDoc(i.from, i.to)),
]).then<bool?>((ok) => ok).timeout(const Duration(seconds: 10), onTimeout: () => null);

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
