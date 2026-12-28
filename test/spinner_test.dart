import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:spendlog/spinner.dart';

void main() {
  testWidgets('withSpinner blocks taps and Back, shows after a moment, and goes away after an error or closed routes', (
    t,
  ) async {
    final nav = GlobalKey<NavigatorState>();
    var taps = 0;
    t.binding.addObserver(SpinnerBlocksBack()); // before the app, as in main()
    late BuildContext page;
    await t.pumpWidget(MaterialApp(navigatorKey: nav, home: const Text('home')));
    nav.currentState!.push(
      MaterialPageRoute<void>(
        builder: (c) {
          page = c;
          return TextButton(onPressed: () => taps++, child: const Text('tap'));
        },
      ),
    );
    await t.pumpAndSettle();

    final work = Completer<void>();
    Object? error;
    withSpinner(page, 'Signing out…', () => work.future).catchError((Object e) => error = e);
    await t.pump();
    await t.tap(find.text('tap'), warnIfMissed: false);
    expect(taps, 0);
    await t.binding.handlePopRoute();
    await t.pump(const Duration(seconds: 1));
    expect(find.text('tap'), findsOneWidget);
    double opacity() =>
        t.widget<Opacity>(find.ancestor(of: find.text('Signing out…'), matching: find.byType(Opacity))).opacity;
    expect(opacity(), 1);

    nav.currentState!.popUntil((r) => r.isFirst); // as a sign-out does
    await t.pump(const Duration(seconds: 1));
    expect(find.text('Signing out…'), findsOneWidget);
    work.completeError('failed');
    await t.pumpAndSettle();
    expect(find.text('Signing out…'), findsNothing);
    expect(find.text('home'), findsOneWidget);
    expect(error, 'failed');
  });
}
