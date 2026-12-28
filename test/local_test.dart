import 'dart:io';

import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:spendlog/db.dart';
import 'package:spendlog/logic.dart';
import 'package:flutter_test/flutter_test.dart';

/// Lets queued writes and the file saves after them finish.
Future<void> settle() => Future.delayed(const Duration(milliseconds: 200));

void main() {
  late Directory dir;
  setUp(() {
    dir = Directory.systemTemp.createTempSync('spendlog');
    localDataPath = '${dir.path}/local_data.json';
  });
  tearDown(() => dir.deleteSync(recursive: true));

  Future<int> categoryId(String name) async => (await categories()).firstWhere((c) => c.name == name).id;

  test('phone-only data stays after a restart', () async {
    await startLocal();
    expect((await categories()).length, 9);
    final groceries = await categoryId('Groceries');
    final pets = await addCategory('Pets');
    await settle();
    await savePurchase(
      cents: 8412,
      vendor: 'KROGER #512',
      time: DateTime(2026, 12, 5),
      categoryId: groceries,
      displayName: 'Kroger',
      note: 'milk',
      resolved: false,
    );
    await savePurchase(
      cents: 2500,
      vendor: 'PETCO',
      time: DateTime(2026, 12, 6),
      categoryId: pets,
      displayName: 'Petco',
      note: null,
      resolved: false,
    );
    await setDefaultBudget(groceries, 40000);
    await setMonthBudget(groceries, 202612, 45000);
    await saveIncome(month: null, cents: 300000, note: 'Pay');
    await renameCategory(pets, 'Pet care');
    await settle();
    final kroger = (await purchases(DateTime(2026, 12), DateTime(2027))).firstWhere((p) => p.vendor == 'KROGER #512');
    await markResolved([kroger.id]);
    await settle();

    await startLocal(); // reads everything back from the file
    final list = await purchases(DateTime(2026, 12), DateTime(2027));
    expect(list.length, 2);
    final k = list.firstWhere((p) => p.id == kroger.id);
    expect((k.cents, k.note, k.resolved, k.categoryId), (8412, 'milk', true, groceries));
    expect((await vendors())['kroger']?.displayName, 'Kroger');
    expect((await categories()).any((c) => c.name == 'Pet care'), isTrue);
    expect((await categories()).firstWhere((c) => c.id == groceries).budgetCents, 40000);
    expect((await monthBudgets())[(groceries, 202612)], 45000);
    expect((await incomes()).single.note, 'Pay');
    expect(await totals(DateTime(2026, 12), DateTime(2027)), {groceries: 8412, pets: 2500});

    await deleteCategory(pets, groceries); // its purchases move to Groceries
    await deletePurchases([kroger.id]);
    await settle();
    await startLocal();
    final left = await purchases(DateTime(2026, 12), DateTime(2027));
    expect(left.single.categoryId, groceries);
    expect((await categories()).any((c) => c.id == pets), isFalse);
  });

  test('sign-in to a new account moves everything', () async {
    await startLocal();
    final groceries = await categoryId('Groceries');
    await savePurchase(
      cents: 999,
      vendor: 'ALDI',
      time: DateTime(2026, 12, 1),
      categoryId: groceries,
      displayName: 'Aldi',
      note: null,
      resolved: false,
    );
    await saveIncome(month: 202612, cents: 5000, note: 'Gift');
    await setMonthBudget(groceries, 202612, 1000);
    await settle();

    final cloud = FakeFirebaseFirestore();
    useCloud(cloud, 'u1');
    expect(
      await moveLocal({
        'name': 'A',
        'members': ['u1'],
      }),
      1,
    );
    expect((await cloud.collection('profiles').doc('u1').get()).data()?['name'], 'A');
    expect((await purchases(DateTime(2026, 12), DateTime(2027))).single.categoryId, groceries);
    expect((await categories()).length, 9);
    expect((await incomes()).single.note, 'Gift');
    expect((await monthBudgets())[(groceries, 202612)], 1000);
    expect(File(localDataPath!).existsSync(), isFalse);
  });

  test('sign-in to an existing account adds the purchases', () async {
    await startLocal();
    final pets = await addCategory('Pets');
    await savePurchase(
      cents: 999,
      vendor: 'ALDI',
      time: DateTime(2026, 12, 1),
      categoryId: await categoryId('Groceries'),
      displayName: 'Aldi',
      note: null,
      resolved: false,
    );
    await savePurchase(
      cents: 2500,
      vendor: 'PETCO',
      time: DateTime(2026, 12, 2),
      categoryId: pets,
      displayName: 'Petco',
      note: null,
      resolved: false,
    );
    await saveIncome(month: null, cents: 5000, note: 'Phone income');
    await settle();

    final cloud = FakeFirebaseFirestore();
    final profile = cloud.collection('profiles').doc('u1');
    await profile.collection('categories').doc('7').set({'name': 'groceries', 'budgetCents': 100});
    await profile.collection('vendors').doc('aldi').set({'displayName': 'My Aldi', 'categoryId': 7});
    await profile.collection('incomes').doc('3').set({'month': null, 'cents': 1, 'note': 'Account income'});
    useCloud(cloud, 'u1');
    expect(await moveLocal(null), 2);
    final list = await purchases(DateTime(2026, 12), DateTime(2027));
    expect(list.firstWhere((p) => p.vendor == 'ALDI').categoryId, 7); // same name, other case
    expect(list.firstWhere((p) => p.vendor == 'PETCO').categoryId, pets); // added
    expect((await categories()).map((c) => c.name).toSet(), {'groceries', 'Pets'});
    expect((await vendors())['aldi']?.displayName, 'My Aldi'); // the account's name stays
    expect((await vendors())['petco']?.categoryId, pets);
    expect((await incomes()).single.note, 'Account income');
    expect(File(localDataPath!).existsSync(), isFalse);
  });

  test('phone-only data with more than 500 documents opens again', () async {
    await startLocal();
    for (var i = 0; i < 600; i++) {
      await saveIncome(month: 202612, cents: i, note: 'n$i');
    }
    await settle();
    await startLocal();
    expect((await incomes()).length, 600);
  });

  test('sign-in to an existing account without phone purchases changes nothing there', () async {
    await startLocal();
    await addCategory('Pets');
    await settle();
    final cloud = FakeFirebaseFirestore();
    await cloud.collection('profiles').doc('u1').collection('categories').doc('7').set({
      'name': 'Food',
      'budgetCents': null,
    });
    useCloud(cloud, 'u1');
    expect(await moveLocal(null), 0);
    expect((await categories()).map((c) => c.name), ['Food']);
    expect(File(localDataPath!).existsSync(), isFalse);
  });

  test('a change from another phone makes the open pages reload', () async {
    final cloud = FakeFirebaseFirestore();
    useCloud(cloud, 'u1');
    watchProfile();
    await settle();
    final before = remoteChanges.value;
    await cloud.collection('profiles').doc('u1').collection('purchases').doc('1').set({
      'cents': 500,
      'vendor': 'Other phone',
      'time': DateTime.now().millisecondsSinceEpoch,
    });
    await Future.delayed(const Duration(milliseconds: 500)); // the 300 ms grouping of changes
    expect(remoteChanges.value, before + 1);
    stopWatching();
  });

  test('deleting some parts keeps the others', () async {
    await startLocal();
    final groceries = await categoryId('Groceries');
    await savePurchase(
      cents: 8412,
      vendor: 'KROGER #512',
      time: DateTime(2026, 12, 5),
      categoryId: groceries,
      displayName: 'Kroger',
      note: null,
      resolved: false,
    );
    await setMonthBudget(groceries, 202612, 30000);
    await settle();

    await deleteData({DataPart.names});
    var v = (await vendors()).values.single;
    expect((v.displayName, v.categoryId), (null, groceries));

    await deleteData({DataPart.categories});
    final p = (await purchases(DateTime(2026, 12), DateTime(2027)));
    expect((p.single.cents, p.single.categoryId), (8412, null));
    expect(await categories(), isEmpty);
    expect(await vendors(), isEmpty); // its category went with the categories, and the name before
    expect(await monthBudgets(), isEmpty);

    await startLocal(); // the file has the deletions too
    expect((await purchases(DateTime(2026, 12), DateTime(2027))).length, 1);
    expect(await categories(), isEmpty);
  });

  test('an import adds purchases, new categories and vendor names', () async {
    await startLocal();
    final rows = importRows(
      parseCsv(
        'Date,Name,Vendor,Category,Amount\n2026-02-02,Game Shop,PAYPAL *GAME SHOP,Entertainment,12.34\n'
        '2026-02-03,Rent,ACME APTS,Housing,1000.00\n',
      ).sublist(1),
      {'date': 0, 'name': 1, 'vendor': 2, 'category': 3, 'amount': 4},
    );
    await importPurchases(rows);
    await settle();
    final p = await purchases(DateTime(2026, 2), DateTime(2026, 3));
    final names = {for (final c in await categories()) c.id: c.name};
    expect({for (final x in p) names[x.categoryId]}, {'Entertainment', 'Housing'});
    expect((await categories()).length, 10); // the 9 first ones and Housing
    expect((await vendors())[vendorKey('PAYPAL *GAME SHOP')]?.displayName, 'Game Shop');

    final newest = (await purchases(DateTime(2026), DateTime(2027))).reduce((a, b) => a.time.isAfter(b.time) ? a : b);
    expect((await newestPurchase(DateTime(2026), DateTime(2027)))?.id, newest.id);
    expect(await newestPurchase(DateTime(2020), DateTime(2021)), null);
    // A second import does not change what a vendor already remembers.
    await importPurchases(
      importRows(parseCsv('Date,Name,Vendor,Amount\n2026-02-09,Other Name,PAYPAL *GAME SHOP,5.00\n').sublist(1), {
        'date': 0,
        'name': 1,
        'vendor': 2,
        'amount': 3,
      }),
    );
    await settle();
    expect((await vendors())[vendorKey('PAYPAL *GAME SHOP')]?.displayName, 'Game Shop');
  });
}
