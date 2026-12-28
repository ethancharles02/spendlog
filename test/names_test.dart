import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:spendlog/db.dart';
import 'package:spendlog/main.dart' show platform, pushPage;
import 'package:spendlog/names_page.dart';

void main() {
  testWidgets('A deleted name goes at once, Undo brings it back, and the message ends', (t) async {
    final cloud = FakeFirebaseFirestore();
    useCloud(cloud, 'u1');
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(platform, (_) async => true); // online
    final names = cloud.collection('profiles').doc('u1').collection('vendors');
    await names.doc('corner shop').set({'displayName': 'Corner', 'categoryId': 7});
    await names.doc('bistro').set({'displayName': 'Bistro', 'categoryId': null});
    await t.pumpWidget(const MaterialApp(home: Scaffold(body: Text('Home'))));
    pushPage(t.element(find.text('Home')), const NamesPage());
    await t.pumpAndSettle();
    expect(find.text('corner shop'), findsOneWidget); // the vendor text, when it is not the name

    await t.tap(find.byTooltip('Delete Corner'));
    await t.pumpAndSettle();
    expect(find.byTooltip('Delete Corner'), findsNothing);
    expect((await names.get()).docs.map((d) => d.id), ['bistro']);

    await t.tap(find.text('Undo'));
    await t.pumpAndSettle();
    expect(find.byTooltip('Delete Corner'), findsOneWidget);
    expect((await names.doc('corner shop').get()).data(), {'displayName': 'Corner', 'categoryId': 7});

    await t.tap(find.byTooltip('Delete Bistro'));
    await t.pumpAndSettle();
    await t.pump(const Duration(seconds: 11));
    await t.pumpAndSettle();
    expect(find.text('Undo'), findsNothing);
  });
}
