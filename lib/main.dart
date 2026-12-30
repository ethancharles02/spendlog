import 'dart:async';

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
import 'spinner.dart';

/// Calls into MainActivity.kt.
const platform = MethodChannel('platform');

/// The tab on screen. Pages reload when their tab is shown again.
final shownTab = ValueNotifier(0);

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized().addObserver(SpinnerBlocksBack());
  await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);
  await GoogleSignIn.instance.initialize(); // reads the web client id from google-services.json
  await openDb();
  await loadSkippedSignIn();
  runApp(
    MaterialApp(
      navigatorKey: navigator,
      scaffoldMessengerKey: _layers.first,
      debugShowCheckedModeBanner: false,
      title: 'Spendlog',
      theme: ThemeData(colorSchemeSeed: Colors.teal),
      darkTheme: ThemeData(colorSchemeSeed: Colors.teal, brightness: Brightness.dark),
      home: StreamBuilder(
        stream: FirebaseAuth.instance.authStateChanges(),
        builder: (context, snap) {
          if (snap.connectionState == ConnectionState.waiting) return const Scaffold();
          final user = snap.data;
          if (user?.uid != _shownUser) {
            // A new session closes the pages of the old one, such as the Profile menu.
            _shownUser = user?.uid;
            WidgetsBinding.instance.addPostFrameCallback((_) => closePages());
          }
          return ListenableBuilder(
            listenable: skippedSignIn,
            builder: (_, _) => user == null && !skippedSignIn.value
                ? const SignInPage()
                : Session(key: ValueKey(user?.uid ?? 'local'), user: user),
          );
        },
      ),
    ),
  );
}

/// Public for tests.
final navigator = GlobalKey<NavigatorState>();
String? _shownUser;

/// Closes all pages above the tabs.
void closePages() => navigator.currentState?.popUntil((r) => r.isFirst);

/// The messengers of the main screen and of the pages open above it, the front one last.
final _layers = [GlobalKey<ScaffoldMessengerState>()];

/// Opens [page] with its own messenger. With one messenger for all, a message shows on every open page.
Future<T?> onLayer<T>(Widget page, Future<T?> Function(Widget page) open) {
  final key = GlobalKey<ScaffoldMessengerState>();
  _layers.add(key);
  return open(ScaffoldMessenger(key: key, child: page)).whenComplete(() => _layers.remove(key));
}

/// Shows a message at the bottom of the front page. A page that closes at this moment does not count.
void say(String text, {SnackBarAction? action}) => Timer.run(() {
  final front = _layers.reversed.map((k) => k.currentState).nonNulls.firstOrNull;
  if (action != null) front?.clearSnackBars(); // its button is for the last thing that the user did
  front?.showSnackBar(
    SnackBar(
      content: Text(text),
      action: action,
      persist: false,
      duration: Duration(seconds: action == null ? 4 : 10), // time to read it and to reach the button
    ),
  );
});

/// An ⓘ button that shows the help of a page or a field, so the help stays out of the way.
class InfoButton extends StatelessWidget {
  const InfoButton(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: 'More information',
    icon: const Icon(Icons.info_outline),
    onPressed: () => showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        content: Text(text),
        actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('OK'))],
      ),
    ),
  );
}

/// Started by UploadJob.kt for each new alert, without the app's screen: sends new card purchases to the cloud.
@pragma('vm:entry-point')
Future<void> uploadInBackground() async {
  WidgetsFlutterBinding.ensureInitialized();
  var sent = false;
  try {
    await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);
    await openDb();
    sent = await uploadPurchases();
  } finally {
    await platform.invokeMethod('done', sent); // if false, Android tries again later
  }
}

bool _signingIn = false; // a second tap while signing in would start a second sign-in that fails

/// Signs in with Google. Android's account picker opens, then the picked account signs in to Firebase.
Future<void> signInWithGoogle() async {
  if (_signingIn) return;
  _signingIn = true;
  String? error;
  try {
    final account = await GoogleSignIn.instance.authenticate();
    await FirebaseAuth.instance.signInWithCredential(
      GoogleAuthProvider.credential(idToken: account.authentication.idToken),
    );
  } on GoogleSignInException catch (e) {
    if (e.code != GoogleSignInExceptionCode.canceled) error = e.description ?? e.code.name;
  } on FirebaseAuthException catch (e) {
    error = e.message ?? e.code;
  } finally {
    _signingIn = false;
  }
  // Signed in anyway, for example by an earlier attempt: no error to show.
  if (error == null || FirebaseAuth.instance.currentUser != null) return;
  say('Sign-in failed: $error');
}

/// Shown when nobody is signed in, until the user signs in or chooses to go on without an account.
class SignInPage extends StatefulWidget {
  const SignInPage({super.key});

  @override
  State<SignInPage> createState() => _SignInPageState();
}

class _SignInPageState extends State<SignInPage> {
  bool _busy = false;

  Future<void> _signIn() async {
    setState(() => _busy = true);
    try {
      await signInWithGoogle();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// The button as Google's branding guidelines describe it: the "G" logo and the colors of the theme.
  Widget _googleButton(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return OutlinedButton.icon(
      style: OutlinedButton.styleFrom(
        backgroundColor: dark ? const Color(0xFF131314) : Colors.white,
        foregroundColor: dark ? const Color(0xFFE3E3E3) : const Color(0xFF1F1F1F),
        side: BorderSide(color: dark ? const Color(0xFF8E918F) : const Color(0xFF747775)),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      ),
      icon: _busy
          ? const SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2))
          : Image.asset('assets/google_g.png', width: 20, height: 20),
      label: Text(_busy ? 'Signing in…' : 'Sign in with Google'),
      onPressed: _busy ? null : _signIn,
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    bottomNavigationBar: SafeArea(
      child: TextButton(onPressed: openPrivacyPolicy, child: const Text('Privacy policy')),
    ),
    body: Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Image.asset('assets/spendlog_icon.png', width: 48, height: 48),
              const SizedBox(width: 12),
              Text('Spendlog', style: Theme.of(context).textTheme.headlineMedium),
            ],
          ),
          const SizedBox(height: 24),
          _googleButton(context),
          const SizedBox(height: 8),
          TextButton(
            onPressed: _busy ? null : () => setSkippedSignIn(true),
            child: const Text('Continue without an account'),
          ),
        ],
      ),
    ),
  );
}

const privacyUrl = 'https://ethancharles02.github.io/spendlog/privacy.html';

Future<void> openPrivacyPolicy() => platform.invokeMethod('openUrl', privacyUrl);

/// Tells what the app does with notifications, as Play requires, before it opens the access setting.
Future<void> askNotificationAccess(BuildContext context) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('Allow Spendlog to read notifications?'),
      content: const Text(
        'Spendlog reads the notifications of the apps in its Notification listening list to log your card '
        'purchases, also when Spendlog is closed. '
        'At first, the list has Discover. You can change the list in the Profile menu. '
        'Spendlog keeps the notifications with a dollar amount on this phone. '
        'It saves the amount, vendor and time of each purchase. If you sign in, Spendlog sends them to the '
        'selected profile, also when Spendlog is closed. This can be your own profile or a profile that another '
        'person shares with you. All people in that profile can see and change these purchases. '
        'The apps in the list and their patterns also go to your account, for your other phones. '
        'Spendlog never reads text messages.',
      ),
      actions: [
        TextButton(onPressed: openPrivacyPolicy, child: const Text('Privacy policy')),
        TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('No thanks')),
        TextButton(onPressed: () => Navigator.pop(context, true), child: const Text('Agree')),
      ],
    ),
  );
  if (ok != true) return;
  await platform.invokeMethod('askPostNotifications'); // for the notice of new purchases
  await platform.invokeMethod('openSettings');
}

/// Opens the user's profile, or the phone-only profile without [user], then shows the app.
class Session extends StatefulWidget {
  const Session({super.key, required this.user});

  final User? user;

  @override
  State<Session> createState() => _SessionState();
}

class _SessionState extends State<Session> {
  late Future<void> _start = _open();
  // In the background nothing shows the changes of other phones, so the listeners stop. The pages start them again.
  final _lifecycle = AppLifecycleListener(onHide: stopWatching);

  @override
  void dispose() {
    _lifecycle.dispose();
    stopWatching();
    super.dispose();
  }

  Future<void> _open() async {
    final user = widget.user;
    if (user == null) return startLocal();
    final moved = await startSession(user);
    if (moved > 0) {
      say(moved == 1 ? 'Added 1 purchase from this phone.' : 'Added $moved purchases from this phone.');
    }
  }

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
              FilledButton(onPressed: () => setState(() => _start = _open()), child: const Text('Try again')),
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
  late final _lifecycle = AppLifecycleListener(onRestart: _checkUpdate);

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    _lifecycle; // starts to listen
    shownTab.value = 0; // a new session starts on the first tab
    _checkUpdate();
  }

  /// Google Play asks the user and downloads the update. A return to the app shows a missed message again.
  Future<void> _checkUpdate() async {
    try {
      if (await platform.invokeMethod('checkUpdate') != true) return;
      say(
        'An update is ready.',
        action: SnackBarAction(label: 'Restart', onPressed: () => platform.invokeMethod('installUpdate')),
      );
    } catch (e) {
      debugPrint('Update check failed: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      // All pages stay alive, so a tab shows its last data at once and then reloads.
      body: IndexedStack(index: _tab, children: const [PurchasesPage(), BudgetPage(), BankPage()]),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _tab,
        onDestinationSelected: (i) {
          ScaffoldMessenger.of(context).clearSnackBars(); // a message belongs to the tab that it came from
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
    return IconButton(
      tooltip: 'Profile',
      onPressed: () async {
        await openPanel(context, const ProfilePage());
        // The menu can switch the profile, so the shown tab loads again.
        final tab = shownTab.value;
        shownTab.value = -1;
        shownTab.value = tab;
      },
      icon: user == null ? const Icon(Icons.account_circle, size: 32) : Avatar(own: true, name: myName, radius: 16),
    );
  }
}

/// The user's Google picture if [own], or the first letter of [name] when there is none.
class Avatar extends StatelessWidget {
  const Avatar({super.key, required this.own, required this.name, this.radius = 20});

  final bool own;
  final String name;
  final double radius;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: ownPhoto,
    builder: (_, bytes, _) => CircleAvatar(
      radius: radius,
      foregroundImage: own && bytes != null ? MemoryImage(bytes) : null,
      onForegroundImageError: own && bytes != null ? (_, _) {} : null,
      child: Text(name.trim().isEmpty ? '?' : name.trim()[0].toUpperCase()),
    ),
  );
}

bool _pushing = false;

/// Opens [page] as a full page. A second tap while the page slides in does not open it again.
Future<T?> pushPage<T>(BuildContext context, Widget page) {
  if (_pushing) return Future.value();
  _pushing = true;
  return onLayer(page, (page) {
    final route = MaterialPageRoute<T>(builder: (_) => page);
    final result = Navigator.push(context, route);
    Future.delayed(route.transitionDuration, () => _pushing = false); // known only once pushed
    return result;
  });
}
