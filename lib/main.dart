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
      title: 'Spendlog',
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

/// Started by CardListener.kt for each new alert, without the app's screen: sends new card purchases to the cloud.
@pragma('vm:entry-point')
Future<void> uploadInBackground() async {
  WidgetsFlutterBinding.ensureInitialized();
  try {
    await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);
    await openDb();
    await uploadPurchases();
  } finally {
    await platform.invokeMethod('done');
  }
}

class SignInPage extends StatefulWidget {
  const SignInPage({super.key});

  @override
  State<SignInPage> createState() => _SignInPageState();
}

class _SignInPageState extends State<SignInPage> {
  bool _busy = false; // a second tap while signing in would start a second sign-in that fails

  Future<void> _signIn(BuildContext context) async {
    if (_busy) return;
    setState(() => _busy = true);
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
    if (context.mounted) setState(() => _busy = false);
    // Signed in anyway, for example by an earlier attempt: no error to show.
    if (error == null || FirebaseAuth.instance.currentUser != null || !context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Sign-in failed: $error')));
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text('Spendlog', style: Theme.of(context).textTheme.headlineMedium),
          const SizedBox(height: 24),
          FilledButton.icon(
            icon: _busy
                ? const SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.login),
            label: Text(_busy ? 'Signing in…' : 'Sign in with Google'),
            onPressed: _busy ? null : () => _signIn(context),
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
      body: IndexedStack(index: _tab, children: const [PurchasesPage(), BudgetPage(), BankPage()]),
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
        ],
      ),
    );
  }
}

/// The Google profile picture, or the first letter of the name. A tap opens the Profile menu.
class AccountButton extends StatelessWidget {
  const AccountButton({super.key});

  @override
  Widget build(BuildContext context) {
    final user = FirebaseAuth.instance.currentUser;
    final photo = user?.photoURL;
    final name = user?.displayName ?? user?.email ?? '?';
    return IconButton(
      tooltip: 'Profile',
      onPressed: () async {
        await openPanel(context, const ProfilePage());
        // The menu can switch the profile, so the shown tab loads again.
        final tab = shownTab.value;
        shownTab.value = -1;
        shownTab.value = tab;
      },
      icon: Avatar(photo: photo, name: name, radius: 16),
    );
  }
}

/// A Google picture, or the first letter of [name] when there is none or it cannot load (offline).
class Avatar extends StatelessWidget {
  const Avatar({super.key, required this.photo, required this.name, this.radius = 20});

  final String? photo;
  final String name;
  final double radius;

  @override
  Widget build(BuildContext context) => CircleAvatar(
    radius: radius,
    foregroundImage: photo == null ? null : NetworkImage(photo!),
    onForegroundImageError: photo == null ? null : (_, _) {},
    child: Text(name.trim().isEmpty ? '?' : name.trim()[0].toUpperCase()),
  );
}

bool _pushing = false;

/// Opens [page] as a full page. A second tap while the page slides in does not open it again.
Future<T?> pushPage<T>(BuildContext context, Widget page) {
  if (_pushing) return Future.value();
  _pushing = true;
  final route = MaterialPageRoute<T>(builder: (_) => page);
  final result = Navigator.push(context, route);
  Future.delayed(route.transitionDuration, () => _pushing = false); // known only once pushed
  return result;
}
