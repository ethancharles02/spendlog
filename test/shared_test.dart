import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:spendlog/db.dart';
import 'package:spendlog/main.dart' show navigator, platform, pushPage;
import 'package:spendlog/names_page.dart';
import 'package:sqflite/sqflite.dart';

/// Has one card alert and forgets all writes, so the server's answer never moves the import cursor.
class _OneAlert implements Database {
  @override
  Future<List<Map<String, Object?>>> query(
    String table, {
    bool? distinct,
    List<String>? columns,
    String? where,
    List<Object?>? whereArgs,
    String? groupBy,
    String? having,
    String? orderBy,
    int? limit,
    int? offset,
  }) async => switch (table) {
    'raw_notifications' when (whereArgs!.first as int) < 1 => [
      {'id': 1, 'package': 'card.app', 'title': null, 'text': r'$12.34 at CAFE', 'big_text': null, 'posted_at': 1000},
    ],
    'listen_apps' => [
      {'package': 'card.app', 'label': 'Card', 'enabled': 1},
    ],
    'listen_patterns' => [
      {'id': 1, 'package': 'card.app', 'pattern': '{amount} at {vendor}'},
    ],
    _ => [],
  };

  @override
  Future<int> insert(
    String table,
    Map<String, Object?> values, {
    String? nullColumnHack,
    ConflictAlgorithm? conflictAlgorithm,
  }) async => 1;

  @override
  Future<int> rawUpdate(String sql, [List<Object?>? arguments]) async => 1;

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

void main() {
  setUpAll(() => db = _OneAlert());

  testWidgets('When sharing stops, the open pages close, so that no tap changes the own profile', (t) async {
    final cloud = FakeFirebaseFirestore();
    useCloud(cloud, 'u1');
    profileId = 'u2';
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(platform, (_) async => true); // online
    for (final p in ['u1', 'u2']) {
      await cloud.collection('profiles').doc(p).collection('vendors').doc('shop').set({
        'displayName': 'Shop of $p',
        'categoryId': null,
      });
    }
    await t.pumpWidget(
      MaterialApp(
        navigatorKey: navigator,
        home: const Scaffold(body: Text('Home')),
      ),
    );
    pushPage(t.element(find.text('Home')), const NamesPage());
    await t.pumpAndSettle();
    expect(find.text('Shop of u2'), findsOneWidget);
    await leaveProfile();
    await t.pumpAndSettle();
    expect(profileId, 'u1');
    expect(find.byType(NamesPage), findsNothing);
    expect(lastVendors, isEmpty);
  });

  test('A second import before the server answers keeps the changes to the purchase', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final cloud = FakeFirebaseFirestore();
    useCloud(cloud, 'u1');
    profileId = 'u2';
    final purchase = cloud.collection('profiles').doc('u2').collection('purchases').doc('1000');
    await importNotifications();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect((await purchase.get()).data()?['cents'], 1234);
    await purchase.update({'categoryId': 7});
    await importNotifications();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect((await purchase.get()).data()?['categoryId'], 7);
    // The same after a restart of the app.
    useCloud(cloud, 'u1');
    profileId = 'u2';
    await importNotifications();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect((await purchase.get()).data()?['categoryId'], 7);
  });

  test('Leaving a shared profile removes only this user and opens the own profile', () async {
    final cloud = FakeFirebaseFirestore();
    useCloud(cloud, 'u1');
    profileId = 'u2';
    final shared = cloud.collection('profiles').doc('u2');
    await cloud.collection('profiles').doc('u1').set({
      'members': ['u1'],
    });
    await shared.set({
      'name': 'Two',
      'members': ['u2', 'u1', 'u3'],
      'emails': {'u2': 'two@example.com', 'u1': 'one@example.com', 'u3': 'three@example.com'},
    });
    expect(await leaveShared('u2'), null);
    expect(profileId, 'u1');
    expect((await shared.get()).data(), {
      'name': 'Two',
      'members': ['u2', 'u3'],
      'emails': {'u2': 'two@example.com', 'u3': 'three@example.com'},
    });
  });
}
