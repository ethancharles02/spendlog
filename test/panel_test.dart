import 'package:spendlog/main.dart' show pushPage, say;
import 'package:spendlog/profile_page.dart' show openPanel;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

// The test screen is 800 wide, so the panel has its largest width, 400, and a third of it is 133.
void main() {
  Future<void> open(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => openPanel(context, const Scaffold(body: Center(child: Text('panel')))),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('panel'), findsOneWidget);
  }

  /// Drags slowly by [slow], then moves by [flick] in 16 ms steps of 10 pixels, and lets go.
  Future<void> drag(WidgetTester tester, double slow, double flick) async {
    var t = Duration.zero; // the finger's clock, which gives its speed
    final g = await tester.startGesture(tester.getCenter(find.text('panel')));
    for (var i = 0; i < 20; i++) {
      await g.moveBy(Offset(slow / 20, 0), timeStamp: t += const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 100));
    }
    for (var i = 0; i < (flick.abs() / 10).round(); i++) {
      await g.moveBy(Offset(flick.sign * 10, 0), timeStamp: t += const Duration(milliseconds: 16));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await g.up(timeStamp: t);
    await tester.pumpAndSettle();
  }

  testWidgets('a slow release closes past a third of the width', (tester) async {
    await open(tester);
    await drag(tester, 100, 0);
    expect(find.text('panel'), findsOneWidget);
    await drag(tester, 200, 0);
    expect(find.text('panel'), findsNothing);
  });

  testWidgets('a flick goes by its direction', (tester) async {
    await open(tester);
    await drag(tester, 0, 60); // short and quick to the right
    expect(find.text('panel'), findsNothing);
    await open(tester);
    await drag(tester, 250, -60); // past the third, then thrown back
    expect(find.text('panel'), findsOneWidget);
  });

  testWidgets('a closing panel keeps its speed', (tester) async {
    await open(tester);
    var t = Duration.zero;
    final g = await tester.startGesture(tester.getCenter(find.text('panel')));
    for (var i = 0; i < 10; i++) {
      await g.moveBy(const Offset(30, 0), timeStamp: t += const Duration(milliseconds: 16)); // about 1900 px/s
      await tester.pump(const Duration(milliseconds: 16));
    }
    await g.up(timeStamp: t);
    await tester.pump(); // the first frame of an animation has no time yet
    final x = tester.getCenter(find.text('panel')).dx;
    await tester.pump(const Duration(milliseconds: 16));
    // At least the speed of the finger, not slower as with an easing curve.
    expect(tester.getCenter(find.text('panel')).dx - x, greaterThanOrEqualTo(28));
  });

  testWidgets('A message shows only on the front page', (t) async {
    await t.pumpWidget(const MaterialApp(home: Scaffold(body: Text('Home'))));
    pushPage(t.element(find.text('Home')), const Scaffold(body: Text('Page')));
    await t.pumpAndSettle();
    openPanel(t.element(find.text('Page')), const Scaffold(body: Text('Panel')));
    await t.pumpAndSettle();
    Finder messageOn(String page) => find.descendant(
      of: find.ancestor(of: find.text(page), matching: find.byType(Scaffold)),
      matching: find.text('Hi'),
    );

    say('Hi');
    await t.pumpAndSettle();
    expect(find.text('Hi', skipOffstage: false), findsOneWidget);
    expect(messageOn('Panel'), findsOneWidget);

    Navigator.pop(t.element(find.text('Panel')));
    say('Hi'); // the panel closes at this moment, so the page gets it
    await t.pumpAndSettle();
    expect(find.text('Hi', skipOffstage: false), findsOneWidget);
    expect(messageOn('Page'), findsOneWidget);
  });
}
