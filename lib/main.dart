import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_sign_in/google_sign_in.dart';

import 'bank_page.dart';
import 'budget_page.dart';

import 'db.dart';
import 'firebase_options.dart';
import 'profile_page.dart';
import 'purchases_page.dart';

/// Calls into MainActivity.kt.
const platform = MethodChannel('platform');

/// The tab on screen. Pages reload when their tab is shown again.
final shownTab = ValueNotifier(0);

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);
  await GoogleSignIn.instance.initialize(); // reads the web client id from google-services.json
  await openDb();
  runApp(
    MaterialApp(
      title: 'Finance Viewer',
      theme: ThemeData(colorSchemeSeed: Colors.teal),
      darkTheme: ThemeData(colorSchemeSeed: Colors.teal, brightness: Brightness.dark),
      home: StreamBuilder(
        stream: FirebaseAuth.instance.authStateChanges(),
        builder: (context, snap) => switch (snap.data) {
          _ when snap.connectionState == ConnectionState.waiting => const Scaffold(),
          null => const SignInPage(),
          final user => Session(key: ValueKey(user.uid), user: user),
        },
      ),
    ),
  );
}

class SignInPage extends StatelessWidget {
  const SignInPage({super.key});

  Future<void> _signIn(BuildContext context) async {
    String? error;
    try {
      // Android's account picker, then the picked account signs in to Firebase.
      final account = await GoogleSignIn.instance.authenticate();
      await FirebaseAuth.instance.signInWithCredential(
        GoogleAuthProvider.credential(idToken: account.authentication.idToken),
      );
    } on GoogleSignInException catch (e) {
      if (e.code != GoogleSignInExceptionCode.canceled) error = e.description ?? e.code.name;
    } on FirebaseAuthException catch (e) {
      error = e.message ?? e.code;
    }
    if (error == null || !context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Sign-in failed: $error')));
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text('Finance Viewer', style: Theme.of(context).textTheme.headlineMedium),
          const SizedBox(height: 24),
          FilledButton.icon(
            icon: const Icon(Icons.login),
            label: const Text('Sign in with Google'),
            onPressed: () => _signIn(context),
          ),
        ],
      ),
    ),
  );
}

/// Opens the user's profile, then shows the app.
class Session extends StatefulWidget {
  const Session({super.key, required this.user});

  final User user;

  @override
  State<Session> createState() => _SessionState();
}

class _SessionState extends State<Session> {
  late Future<void> _start = startSession(widget.user);

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: _start,
    builder: (context, snap) => switch (snap) {
      AsyncSnapshot(hasError: true) => Scaffold(
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(padding: const EdgeInsets.all(16), child: Text('Could not open your profile: ${snap.error}')),
              FilledButton(
                onPressed: () => setState(() => _start = startSession(widget.user)),
                child: const Text('Try again'),
              ),
            ],
          ),
        ),
      ),
      AsyncSnapshot(connectionState: ConnectionState.done) => const Home(),
      _ => const Scaffold(body: Center(child: CircularProgressIndicator())),
    },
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
  void initState() {
    super.initState();
    shownTab.value = 0; // a new session starts on the first tab
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      // All pages stay alive, so a tab shows its last data at once and then reloads.
      body: IndexedStack(index: _tab, children: const [PurchasesPage(), BudgetPage(), BankPage(), ProfilePage()]),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _tab,
        onDestinationSelected: (i) {
          setState(() => _tab = i);
          shownTab.value = i;
        },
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
