import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:spendlog/db.dart';
import 'package:spendlog/month_bar.dart';
import 'package:spendlog/purchases_page.dart';

void main() {
  testWidgets('Save checks the fields that are scrolled away', (t) async {
    useCloud(FakeFirebaseFirestore(), 'u1');
    lastCategories = [for (var i = 0; i < 80; i++) (id: i, name: 'Category number $i', budgetCents: null)];
    await t.pumpWidget(const MaterialApp(home: PurchaseForm()));
    FocusManager.instance.primaryFocus?.unfocus();
    await t.pump();
    for (var i = 0; i < 20; i++) {
      await t.drag(find.byType(Scrollable).first, const Offset(0, -400));
      await t.pump();
    }
    await t.tap(find.byTooltip('Save'));
    await t.pump();
    expect(t.takeException(), isNull);
    expect(find.text('Enter an amount', skipOffstage: false), findsOneWidget);
    await t.pump(const Duration(seconds: 15)); // ends the loads
  });

  testWidgets('The month title stays readable on a narrow screen', (t) async {
    t.view.physicalSize = const Size(360, 700);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) {
            final bar = monthBar(context, DateTime(2026, 12), (_, _) {});
            return Scaffold(
              appBar: AppBar(
                titleSpacing: 4,
                title: bar.title,
                actions: [
                  ...bar.actions,
                  for (var i = 0; i < 3; i++) IconButton(onPressed: () {}, icon: const Icon(Icons.sort)),
                ],
              ),
            );
          },
        ),
      ),
    );
    final text = find.text('Dec 2026');
    // The test font is much wider than the real one, so this is the worst case.
    expect(t.getRect(text).height, greaterThan(8));
    expect(t.getRect(text).right, lessThan(t.getRect(find.byTooltip('Previous month')).left));
    debugPrint('title ${t.getRect(text)} of ${t.getSize(text)}');
  });

  testWidgets('Closing the form asks before it drops what the user typed', (t) async {
    useCloud(FakeFirebaseFirestore(), 'u1');
    await t.pumpWidget(const MaterialApp(home: Scaffold(body: Text('Home'))));
    Future<void> open() async {
      openPurchaseForm(t.element(find.text('Home'))).ignore();
      await t.pumpAndSettle();
    }

    await open();
    await t.tapAt(const Offset(5, 5)); // beside the form, nothing typed
    await t.pumpAndSettle();
    expect(find.byType(PurchaseForm), findsNothing);

    await open();
    await t.enterText(find.byType(TextFormField).first, '12');
    await t.tapAt(const Offset(5, 5));
    await t.pumpAndSettle();
    await t.tap(find.text('Keep editing'));
    await t.pumpAndSettle();
    expect(find.text('12'), findsOneWidget);
    await t.tap(find.byType(CloseButton));
    await t.pumpAndSettle();
    await t.tap(find.text('Discard'));
    await t.pumpAndSettle();
    expect(find.byType(PurchaseForm), findsNothing);
    await t.pump(const Duration(seconds: 15)); // ends the loads
  });

  testWidgets('A double tap on Save saves one purchase', (t) async {
    final cloud = FakeFirebaseFirestore();
    useCloud(cloud, 'u1');
    await t.pumpWidget(const MaterialApp(home: Scaffold(body: Text('Home'))));
    openPurchaseForm(t.element(find.text('Home'))).ignore();
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextFormField).at(0), '12');
    await t.enterText(find.byType(TextFormField).at(1), 'Cafe');
    await t.tap(find.byTooltip('Save'));
    await t.tap(find.byTooltip('Save'));
    await t.pumpAndSettle();
    expect(find.byType(PurchaseForm), findsNothing);
    expect(find.text('Home'), findsOneWidget);
    expect((await cloud.collection('profiles').doc('u1').collection('purchases').get()).size, 1);
    await t.pump(const Duration(seconds: 15)); // ends the loads
  });
}
