import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'bank_page.dart';
import 'budget_page.dart';

import 'db.dart';
import 'profile_page.dart';
import 'purchases_page.dart';

/// Calls into MainActivity.kt.
const platform = MethodChannel('platform');

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await openDb();
  runApp(
    MaterialApp(
      title: 'Finance Viewer',
      theme: ThemeData(colorSchemeSeed: Colors.teal),
      darkTheme: ThemeData(colorSchemeSeed: Colors.teal, brightness: Brightness.dark),
      home: const Home(),
    ),
  );
}

class Home extends StatefulWidget {
  const Home({super.key});

  @override
  State<Home> createState() => _HomeState();
}

class _HomeState extends State<Home> {
  int _tab = 0;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      // Pages rebuild on each tab switch, so each one reloads fresh data.
      body: [const PurchasesPage(), const BudgetPage(), const BankPage(), const ProfilePage()][_tab],
      bottomNavigationBar: NavigationBar(
        selectedIndex: _tab,
        onDestinationSelected: (i) => setState(() => _tab = i),
        destinations: const [
          NavigationDestination(icon: Icon(Icons.receipt_long), label: 'Purchases'),
          NavigationDestination(icon: Icon(Icons.pie_chart_outline), label: 'Budget'),
          NavigationDestination(icon: Icon(Icons.fact_check_outlined), label: 'Bank check'),
          NavigationDestination(icon: Icon(Icons.person_outline), label: 'Profile'),
        ],
      ),
    );
  }
}
