import 'dart:math';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:google_sign_in/google_sign_in.dart';

import 'db.dart';
import 'export_dialog.dart';
import 'import_page.dart';
import 'incomes_page.dart';
import 'listen_page.dart';
import 'logic.dart';
import 'main.dart' show Avatar, InfoButton, onLayer, openPrivacyPolicy, platform, pushPage, say, signInWithGoogle;
import 'names_page.dart';
import 'purchases_page.dart' show askText, PurchasesPage;
import 'spinner.dart';

/// Most of a phone's width, but not more than Material's maximum for a side sheet.
double _panelWidth(BuildContext context) => min(MediaQuery.sizeOf(context).width * 0.9, 400);

/// Opens [page] from the right. A tap beside it or a swipe to the right closes it.
Future<T?> openPanel<T>(BuildContext context, Widget page) => onLayer(
  page,
  (page) => showGeneralDialog<T>(
    context: context,
    barrierLabel: 'Close',
    barrierColor: Colors.black54,
    transitionDuration: const Duration(milliseconds: 250),
    transitionBuilder: (_, _, _, child) => child, // the panel slides itself, below
    pageBuilder: (ctx, animation, _) => Stack(
      children: [
        // Taps beside the panel close it only once it is open, so a double tap does not close it at once.
        Positioned.fill(
          child: Semantics(
            label: 'Close',
            button: true,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () {
                if (animation.isCompleted) Navigator.pop(ctx);
              },
            ),
          ),
        ),
        SlideTransition(
          position: Tween(
            begin: const Offset(1, 0),
            end: Offset.zero,
          ).animate(CurvedAnimation(parent: animation, curve: Curves.easeOutCubic)),
          child: Align(
            alignment: Alignment.centerRight,
            child: _SlideToClose(
              child: SizedBox(
                width: _panelWidth(ctx),
                child: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    // Off screen to the right. It covers the gap when a panel thrown open moves past its place.
                    Positioned(
                      top: 0,
                      bottom: 0,
                      left: _panelWidth(ctx),
                      width: MediaQuery.sizeOf(ctx).width * 0.5,
                      child: ColoredBox(color: Theme.of(ctx).scaffoldBackgroundColor),
                    ),
                    Material(
                      clipBehavior: Clip.antiAlias,
                      shape: const RoundedRectangleBorder(
                        borderRadius: BorderRadius.horizontal(left: Radius.circular(16)),
                      ),
                      child: SafeArea(top: false, child: page), // above the navigation bar
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    ),
  ),
);

/// Follows a finger that drags the panel to the right. A flick closes or reopens it by its direction;
/// a slow release closes it past a third of its width. A closing panel keeps the speed of the finger.
class _SlideToClose extends StatefulWidget {
  const _SlideToClose({required this.child});

  final Widget child;

  @override
  State<_SlideToClose> createState() => _SlideToCloseState();
}

class _SlideToCloseState extends State<_SlideToClose> with SingleTickerProviderStateMixin {
  late final _x = AnimationController.unbounded(vsync: this);
  static const _spring = SpringDescription(mass: 1, stiffness: 500, damping: 45); // no bounce

  void _end(double velocity) {
    final width = context.size!.width;
    final close = velocity.abs() > 300 ? velocity > 0 : _x.value > width / 3;
    if (!close) {
      _x.animateWith(SpringSimulation(_spring, _x.value, 0, velocity));
      return;
    }
    final speed = velocity < 1500 ? 1500 : velocity; // pixels per second
    _x.animateTo(width, duration: Duration(milliseconds: ((width - _x.value) / speed * 1000).round())).whenComplete(() {
      // Back or a tap beside the panel can close it first.
      if (mounted && ModalRoute.of(context)!.isCurrent) Navigator.pop(context);
    });
  }

  @override
  void dispose() {
    _x.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => GestureDetector(
    onHorizontalDragStart: (_) => _x.stop(), // a finger can catch a moving panel
    onHorizontalDragUpdate: (d) => _x.value = (_x.value + d.delta.dx).clamp(0, double.infinity),
    onHorizontalDragEnd: (d) => _end(d.primaryVelocity ?? 0),
    onHorizontalDragCancel: () => _end(0),
    child: AnimatedBuilder(
      animation: _x,
      builder: (_, child) => Transform.translate(offset: Offset(_x.value, 0), child: child),
      child: widget.child,
    ),
  );
}

class ProfilePage extends StatefulWidget {
  const ProfilePage({super.key});

  @override
  State<ProfilePage> createState() => _ProfilePageState();
}

class _ProfilePageState extends State<ProfilePage> {
  String? _busy; // 'syncing' or 'reloading' while the sync status shows a spinner
  List<Profile> _profiles = lastProfiles;
  List<Invite> _invites = [];
  List<Invite> _sent = [];
  Map<String, String> _people = {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  /// The name and the verified email of an invite's sender, without the email twice when the name is the email.
  String _sender(Invite i) {
    final name = i.fromName.trim(), email = i.fromEmail;
    if (email == null) return name.isEmpty ? 'Someone' : name;
    return name.isEmpty || name == email ? email : '$name ($email)';
  }

  /// The email of the owner of a shared profile, because two people can have the same name.
  Widget? _ownerEmail(String id) {
    final email = _profiles.where((p) => p.id == id).firstOrNull?.email;
    return id == me || email == null ? null : Text(email);
  }

  String _profileName(String id) {
    final p = _profiles.where((p) => p.id == id).firstOrNull;
    if (id == me) return 'Your profile';
    if (p == null) return 'Loading…';
    return p.name.trim().isEmpty ? 'Shared profile' : "${p.name}'s profile";
  }

  /// The user's own Google picture; other people's profiles show the first letter of the name only.
  Widget _avatar(Profile p) => Avatar(own: p.id == me, name: p.id == me ? myName : p.name);

  Future<void> _pickProfile() async {
    if (_profiles.isEmpty) {
      try {
        _profiles = await withSpinner(context, 'Loading profiles…', profiles);
      } catch (e) {
        loadFailed(e);
        return;
      }
      if (!mounted) return;
    }
    final id = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (context) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.5,
        maxChildSize: 0.9,
        builder: (context, scroll) => ListView(
          controller: scroll,
          children: [
            const ListTile(title: Text('Switch profile')),
            for (final p in _profiles)
              ListTile(
                leading: _avatar(p),
                title: Text(_profileName(p.id)),
                subtitle: _ownerEmail(p.id),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (p.id == profileId) const Icon(Icons.check),
                    if (p.id != me)
                      IconButton(
                        icon: const Icon(Icons.close),
                        tooltip: 'Leave ${_profileName(p.id)}',
                        onPressed: () {
                          Navigator.pop(context);
                          _leave(p);
                        },
                      ),
                  ],
                ),
                onTap: () => Navigator.pop(context, p.id),
              ),
          ],
        ),
      ),
    );
    if (id == null || id == profileId) return;
    await selectProfile(id);
    setState(() {});
  }

  Future<void> _leave(Profile p) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Leave ${_profileName(p.id)}?'),
        content: Text(
          'You will no longer be able to see it. The purchases that you added will stay in it. '
          '${p.id == profileId ? 'New card purchases will go to your own profile. ' : ''}'
          'To join again, you will need a new invite.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(context, true), child: const Text('Leave')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final error = await withSpinner(context, 'Leaving…', () => leaveShared(p.id));
    if (error != null) {
      say(error);
      return _show(() {}); // the own profile can be open already
    }
    _show(() => _profiles = [..._profiles]..remove(p));
  }

  /// Deletes the parts that the user picks. The Spendlog account takes all parts with it.
  Future<void> _deleteData() async {
    final picked = await showDialog<Set<String>>(context: context, builder: (context) => const DeleteDialog());
    if (picked == null || !mounted) return;
    if (picked.contains('account')) return _deleteAccount();
    try {
      await withSpinner(context, 'Deleting…', () => deleteData({for (final k in picked) DataPart.values.byName(k)}));
      if (mounted) Navigator.of(context).popUntil((r) => r.isFirst);
    } catch (e) {
      debugPrint('Delete data failed: $e');
      say('Could not delete the data. Connect to the internet and try again.');
    }
  }

  Future<void> _deleteAccount() async {
    final user = FirebaseAuth.instance.currentUser!;
    var dataGone = false;
    try {
      // Firebase deletes an account only after a recent sign-in.
      final account = await withSpinner(context, 'Opening Google…', GoogleSignIn.instance.authenticate);
      if (!mounted) return;
      await withSpinner(context, 'Deleting…', () async {
        await user.reauthenticateWithCredential(GoogleAuthProvider.credential(idToken: account.authentication.idToken));
        await deleteAccountData();
        dataGone = true;
        await clearForSignOut();
        await user.delete();
        await _googleSignOut();
      });
    } on GoogleSignInException catch (e) {
      if (e.code != GoogleSignInExceptionCode.canceled) {
        say('Could not delete the data: ${e.description ?? e.code.name}');
      }
    } on FirebaseAuthException catch (e) {
      say(
        dataGone
            ? 'Your data is deleted, but not your sign-in. Try again.'
            : e.code == 'user-mismatch'
            ? 'Choose the Google account that you signed in with.'
            : 'Could not delete the data: ${e.message ?? e.code}',
      );
    } catch (e) {
      debugPrint('Delete data failed: $e');
      say(
        dataGone
            ? 'Your data is deleted, but not your sign-in. Try again.'
            : 'Could not delete the data. Connect to the internet and try again.',
      );
    }
  }

  Future<void> _signOut() async {
    if (unsynced.value != 0) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Sign out anyway?'),
          content: const Text('Some changes are not sent to the cloud yet. If you sign out now, they will be lost.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
            TextButton(onPressed: () => Navigator.pop(context, true), child: const Text('Sign out')),
          ],
        ),
      );
      if (ok != true || !mounted) return;
    }
    try {
      await withSpinner(context, 'Signing out…', () async {
        await clearForSignOut();
        await _googleSignOut();
        await FirebaseAuth.instance.signOut();
      });
    } catch (e) {
      debugPrint('Sign-out failed: $e');
      say('Could not sign out. Try again.');
    }
  }

  /// Forgets the picked Google account. An error here must not stop the Spendlog sign-out.
  Future<void> _googleSignOut() async {
    try {
      await GoogleSignIn.instance.signOut();
    } catch (e) {
      debugPrint('Google sign-out failed: $e');
    }
  }

  Future<void> _syncNow() => _showBusy('syncing', syncNow);

  /// Shows [label] in the sync status while [action] runs, and its error message if it returns one.
  Future<void> _showBusy(String label, Future<String?> Function() action) async {
    setState(() => _busy = label);
    // Shown for at least a moment, so a fast action still shows that the tap did something.
    final minimum = Future.delayed(const Duration(milliseconds: 600));
    String? error;
    try {
      error = await action();
      await minimum;
      await _load();
    } catch (e) {
      error = 'Something went wrong: $e';
    } finally {
      if (mounted) setState(() => _busy = null);
    }
    if (error != null && mounted) say(error);
  }

  int _newest = 0; // a slow older load must not undo a newer change

  /// Shows no spinner: the menu works at once, and only new invites or shared profiles can appear later.
  Future<void> _load() async {
    if (isLocal) return; // no profiles or invites without an account
    final load = ++_newest;
    final (List<Profile>, List<Invite>, List<Invite>, Map<String, String>) r;
    try {
      r = (await profiles(), await invitesToMe(), await invitesSent(), await sharedWith());
    } catch (e) {
      loadFailed(e);
      return;
    }
    if (!mounted || load != _newest) return;
    if (!r.$1.any((p) => p.id == profileId)) leaveProfile();
    setState(() {
      _profiles = r.$1;
      _invites = r.$2;
      _sent = r.$3;
      _people = r.$4;
    });
  }

  /// Shows a change at once, then loads the menu again.
  void _show(VoidCallback change) {
    if (!mounted) return;
    setState(change);
    _load();
  }

  Future<void> _sendInvites() async {
    final emails = await openPanel<List<String>>(
      context,
      SharePage(skip: {myEmail, ..._people.values, for (final i in _sent) i.to}),
    );
    if (emails == null) return;
    await sendInvites(emails);
    _show(() => _sent = [..._sent, for (final e in emails) (from: me, fromName: myName, fromEmail: myEmail, to: e)]);
    final one = emails.length == 1, online = await isOnline();
    if (!mounted) return;
    say(
      online
          ? (one ? 'Invite sent.' : '${emails.length} invites sent.')
          : '${one ? 'The invite goes' : 'The invites go'} out when the phone is online.',
    );
  }

  Future<void> _reload() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Reload data from the cloud?'),
        content: const Text("The app will delete this phone's copy of your data and download it again from the cloud."),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(context, true), child: const Text('Reload')),
        ],
      ),
    );
    if (ok == true && mounted) await _showBusy('reloading', reloadFromCloud);
  }

  Future<void> _accept(Invite i) async {
    final joined = await withSpinner(context, 'Joining…', () => acceptInvite(i));
    if (joined != true && mounted) {
      say(joined == null ? 'No answer yet. You join when the phone is online.' : 'Could not accept.');
    }
    _load();
  }

  Future<void> _remove(String uid, String email) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Stop sharing with $email?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(context, true), child: const Text('Stop sharing')),
        ],
      ),
    );
    if (ok != true) return;
    await removeAccess(uid);
    _show(() => _people = {..._people}..remove(uid));
  }

  @override
  Widget build(BuildContext context) {
    final header = Theme.of(context).textTheme.titleSmall;
    Widget title(String text) => Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
      child: Text(text, style: header),
    );
    Widget entry(IconData icon, String title, Widget page) => ListTile(
      leading: Icon(icon),
      title: Text(title),
      trailing: const Icon(Icons.chevron_right),
      onTap: () => openPanel(context, page),
    );
    return Scaffold(
      appBar: AppBar(title: const Text('Profile')),
      body: RefreshIndicator(
        onRefresh: () {
          askServerAgain();
          return _load();
        },
        child: ListView(
          children: [
            if (isLocal)
              ListTile(
                leading: Image.asset('assets/google_g.png', width: 24, height: 24),
                title: const Text('Sign in with Google'),
                trailing: const InfoButton(
                  'Signed out, your data stays on this phone. Sign in to save it to your account, use it on '
                  'other phones, and share it. The purchases on this phone will then go to your account.',
                ),
                onTap: () => withSpinner(context, 'Signing in…', signInWithGoogle),
              )
            else
              ValueListenableBuilder(
                valueListenable: unsynced,
                builder: (_, n, _) => ListTile(
                  leading: Icon(
                    _busy != null
                        ? Icons.cloud_sync_outlined
                        : n == 0
                        ? Icons.cloud_done_outlined
                        : Icons.cloud_upload_outlined,
                  ),
                  title: Text(switch (n) {
                    _ when _busy != null => 'Sync status: $_busy…',
                    0 => 'Sync status: up to date',
                    null => 'Sync status: changes from earlier not sent yet',
                    1 => 'Sync status: 1 change not sent yet',
                    _ => 'Sync status: $n changes not sent yet',
                  }),
                  subtitle: n == 0 || _busy != null
                      ? null
                      : const Text('They go to the cloud when the phone is online'),
                  trailing: _busy != null
                      ? const Padding(padding: EdgeInsets.all(12), child: SmallSpinner())
                      : IconButton(tooltip: 'Sync now', icon: const Icon(Icons.sync), onPressed: _syncNow),
                ),
              ),
            for (final i in _invites)
              ListTile(
                leading: const Icon(Icons.mail_outline),
                title: Text('${_sender(i)} wants to share their profile with you'),
                subtitle: Row(
                  children: [
                    TextButton(onPressed: () => _accept(i), child: const Text('Accept')),
                    TextButton(
                      onPressed: () async {
                        await deleteInvite(i);
                        _show(() => _invites = [..._invites]..remove(i));
                      },
                      child: const Text('Decline'),
                    ),
                  ],
                ),
              ),
            if (!isLocal) ...[
              title('Selected profile'),
              ListTile(
                leading: switch (_profiles.where((p) => p.id == profileId).firstOrNull) {
                  final p? => _avatar(p),
                  null when profileId == me => _avatar((id: me, name: myName, email: null)),
                  null => const Icon(Icons.account_circle_outlined),
                },
                title: Text(_profileName(profileId)),
                subtitle: _ownerEmail(profileId) ?? (_profiles.length > 1 ? const Text('Tap to switch profile') : null),
                trailing: const Icon(Icons.unfold_more),
                onTap: _pickProfile,
              ),
            ],
            title('Settings'),
            entry(Icons.category_outlined, 'Manage categories', const CategoriesPage()),
            entry(Icons.label_outline, 'Remembered names', const NamesPage()),
            entry(Icons.savings_outlined, 'Budgets and income', const BudgetSettingsPage()),
            entry(Icons.notifications_active_outlined, 'Notification listening', const ListenAppsPage()),
            title('Purchase data'),
            ListTile(
              leading: const Icon(Icons.file_download_outlined),
              title: const Text('Import from CSV'),
              onTap: () => importCsv(context),
            ),
            ListTile(
              leading: const Icon(Icons.file_upload_outlined),
              title: const Text('Export to CSV'),
              onTap: () => exportCsv(context),
            ),
            if (!isLocal) ...[
              title('Sharing your profile'),
              ListTile(
                leading: const Icon(Icons.person_add_alt),
                title: const Text('Invite people'),
                onTap: _sendInvites,
              ),
              for (final MapEntry(key: uid, value: email) in _people.entries)
                ListTile(
                  leading: const Icon(Icons.person_outline),
                  title: Text(email),
                  subtitle: const Text('Can view and edit'),
                  trailing: IconButton(
                    icon: const Icon(Icons.close),
                    tooltip: 'Stop sharing',
                    onPressed: () => _remove(uid, email),
                  ),
                ),
              for (final i in _sent)
                ListTile(
                  leading: const Icon(Icons.schedule),
                  title: Text(i.to),
                  subtitle: const Text('Invite sent'),
                  trailing: IconButton(
                    icon: const Icon(Icons.close),
                    tooltip: 'Take back the invite',
                    onPressed: () async {
                      await deleteInvite(i);
                      _show(() => _sent = [..._sent]..remove(i));
                    },
                  ),
                ),
            ],
            const Divider(),
            if (!isLocal) ...[
              ListTile(
                leading: const Icon(Icons.cloud_sync_outlined),
                title: const Text('Reload data from the cloud'),
                trailing: _busy == 'reloading' ? const SmallSpinner() : null, // the sync status can be off the screen
                onTap: _busy != null ? null : _reload,
              ),
              ListTile(
                leading: const Icon(Icons.logout),
                title: const Text('Sign out'),
                subtitle: Text(myEmail),
                onTap: _busy != null ? null : _signOut,
              ),
            ],
            ListTile(
              leading: const Icon(Icons.info_outline),
              title: const Text('About'),
              onTap: () async {
                final version = await platform.invokeMethod<String>('version');
                if (!context.mounted) return;
                final icon = Image.asset('assets/spendlog_icon.png', width: 48, height: 48);
                showDialog<void>(
                  context: context,
                  builder: (context) => AlertDialog(
                    icon: icon,
                    title: Text('Spendlog\nVersion $version'),
                    content: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        TextButton(onPressed: openPrivacyPolicy, child: const Text('Privacy policy')),
                        TextButton(
                          onPressed: () =>
                              platform.invokeMethod('openUrl', 'https://github.com/ethancharles02/spendlog'),
                          child: const Text('Source code'),
                        ),
                        TextButton(
                          onPressed: () => showLicensePage(
                            context: context,
                            applicationName: 'Spendlog',
                            applicationVersion: 'Version $version',
                            applicationIcon: icon,
                          ),
                          child: const Text('View licenses'),
                        ),
                      ],
                    ),
                    actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close'))],
                  ),
                );
              },
            ),
            ListTile(
              leading: Icon(Icons.delete_forever_outlined, color: Theme.of(context).colorScheme.error),
              title: Text('Delete Spendlog data', style: TextStyle(color: Theme.of(context).colorScheme.error)),
              onTap: _busy != null ? null : _deleteData,
            ),
          ],
        ),
      ),
    );
  }
}

/// The default monthly incomes and the default monthly budget of each category, with how they compare.
class BudgetSettingsPage extends StatefulWidget {
  const BudgetSettingsPage({super.key});

  @override
  State<BudgetSettingsPage> createState() => _BudgetSettingsPageState();
}

class _BudgetSettingsPageState extends State<BudgetSettingsPage> {
  List<Category> _categories = [];
  List<Income> _incomes = [];
  bool _loaded = false, _failed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  int _newest = 0; // a slow older load must not undo a newer change

  void _retry() {
    setState(() => _failed = false);
    _load();
  }

  Future<void> _load() async {
    final load = ++_newest;
    final List<Category> c;
    final List<Income> i;
    try {
      (c, i) = (await categories(), await incomes());
      await monthBudgets(); // setDefaultBudget() reads them from the phone's copy
    } catch (e) {
      if (loadFailed(e) && mounted) return _load();
      if (mounted) setState(() => _failed = true);
      return;
    }
    if (!mounted || load != _newest) return;
    setState(() {
      _loaded = true;
      _categories = c;
      _incomes = [
        for (final x in i)
          if (x.month == null) x,
      ];
    });
  }

  Future<void> _addIncome() async {
    final r = await askIncome(context, 'Monthly income');
    if (r == null) return;
    await saveIncome(month: null, cents: r.cents, note: r.note);
    afterSave(_load);
  }

  Future<void> _editBudget(Category c) async {
    final current = c.budgetCents;
    final text = await askText(
      context,
      '${c.name} default budget',
      current == null ? '' : (current / 100).toStringAsFixed(2),
      prefix: r'$ ',
      hint: 'Leave empty for no budget',
      valid: (s) => s.trim().isEmpty || typedCents(s) != null,
    );
    if (text == null) return;
    final cents = typedCents(text);
    await setDefaultBudget(c.id, cents == 0 ? null : cents);
    afterSave(_load);
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final income = _incomes.fold(0, (a, i) => a + i.cents);
    final budget = _categories.fold(0, (a, c) => a + (c.budgetCents ?? 0));
    final heading = TextStyle(color: colors.primary);
    return Scaffold(
      appBar: AppBar(
        title: const FittedBox(fit: BoxFit.scaleDown, child: Text('Budgets and income')),
        actions: const [
          InfoButton(
            'A month uses these category budgets when it does not have its own budget. '
            'A change to a category budget will also remove the own budgets of this month and later months.',
          ),
        ],
      ),
      body: !_loaded
          ? Loading(failed: _failed, retry: _retry)
          : ListView(
              children: [
                ListTile(
                  title: Text(
                    '${signedDollars(income - budget)} per month',
                    style: text.titleLarge?.copyWith(color: netColor(context, income - budget)),
                  ),
                  subtitle: Text.rich(
                    TextSpan(
                      children: [
                        TextSpan(
                          text: '${signedDollars(12 * (income - budget))} per year\n',
                          style: TextStyle(color: netColor(context, income - budget)),
                        ),
                        TextSpan(text: '${dollars(income)} income minus ${dollars(budget)} budgeted each month'),
                      ],
                    ),
                  ),
                ),
                const Divider(),
                ListTile(
                  title: Text('Monthly income', style: heading),
                  trailing: IconButton(
                    tooltip: 'Add monthly income',
                    icon: const Icon(Icons.add),
                    onPressed: _addIncome,
                  ),
                ),
                for (final i in _incomes) incomeTile(context, i, () => afterSave(_load)),
                if (_incomes.isEmpty) const ListTile(title: Text('None. Tap + to add one.')),
                const Divider(),
                ListTile(title: Text('Category budgets', style: heading)),
                for (final c in _categories)
                  ListTile(
                    title: Text(c.name),
                    trailing: Text(c.budgetCents == null ? 'None' : dollars(c.budgetCents!)),
                    onTap: () => _editBudget(c),
                  ),
              ],
            ),
    );
  }
}

/// Add, rename and delete categories.
class CategoriesPage extends StatefulWidget {
  const CategoriesPage({super.key});

  @override
  State<CategoriesPage> createState() => _CategoriesPageState();
}

class _CategoriesPageState extends State<CategoriesPage> {
  List<Category> _categories = [];
  bool _loaded = false, _failed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  void _retry() {
    setState(() => _failed = false);
    _load();
  }

  Future<void> _load() async {
    final List<Category> c;
    try {
      c = await categories();
    } catch (e) {
      if (loadFailed(e) && mounted) return _load();
      if (mounted) setState(() => _failed = true);
      return;
    }
    if (!mounted) return;
    setState(() {
      _loaded = true;
      _categories = c;
    });
  }

  /// Shows a change at once, without waiting for the server.
  void _show(Iterable<Category> list) {
    if (!mounted) return;
    setState(() => _categories = [...list]..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase())));
  }

  /// Takes [c] off the list at once and moves its purchases to [replacement]. Puts it back if the server does not answer.
  Future<void> _remove(Category c, int? replacement, String action) async {
    _show(_categories.where((x) => x.id != c.id));
    try {
      await deleteCategory(c.id, replacement);
    } catch (_) {
      _show([..._categories, c]);
      say('Connect to the internet to $action.');
    }
  }

  /// Asks for a new category name. Returns null when cancelled, empty, or already used.
  Future<String?> _askName(String title) async {
    final name = (await askText(context, title, ''))?.trim();
    if (name == null || name.isEmpty) return null;
    if (_categories.any((c) => c.name.toLowerCase() == name.toLowerCase())) {
      if (mounted) say('$name already exists.');
      return null;
    }
    return name;
  }

  Future<void> _add() async {
    final name = await _askName('New category');
    if (name == null) return;
    final id = await addCategory(name);
    _show([..._categories, (id: id, name: name, budgetCents: null)]);
  }

  Future<void> _rename(Category c) async {
    final count = await withSpinner(context, 'Counting purchases…', () => purchaseCount(c.id));
    if (!mounted) return;
    final purchases = '$count ${count == 1 ? 'purchase' : 'purchases'}';
    final name = (await askText(context, 'Rename ${c.name}', c.name, hint: 'This will change $purchases'))?.trim();
    if (name == null || name.isEmpty || name == c.name || !mounted) return;
    final other = _categories.where((x) => x.id != c.id && x.name.toLowerCase() == name.toLowerCase()).firstOrNull;
    if (other == null) {
      await renameCategory(c.id, name);
      return _show([
        for (final x in _categories) x.id == c.id ? (id: x.id, name: name, budgetCents: x.budgetCents) : x,
      ]);
    }
    final merge = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Merge ${c.name} into ${other.name}?'),
        content: Text('$purchases will move to ${other.name}. ${c.name} and its budgets will be deleted.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Merge')),
        ],
      ),
    );
    if (merge == true) await _remove(c, other.id, 'merge categories');
  }

  Future<void> _delete(Category c) async {
    final int count;
    try {
      count = await withSpinner(context, 'Counting purchases…', () => serverPurchaseCount(c.id));
    } catch (_) {
      return say('Connect to the internet to delete a category.');
    }
    if (!mounted) return;
    // The dialog returns the replacement category: (id: null) means uncategorized, a null record means cancel.
    // (id: c.id) means the user picks a category for each purchase.
    final choice = count == 0
        ? await showDialog<({int? id})>(
            context: context,
            builder: (ctx) => AlertDialog(
              title: Text('Delete ${c.name}?'),
              actions: [
                TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
                TextButton(onPressed: () => Navigator.pop(ctx, (id: null)), child: const Text('Delete')),
              ],
            ),
          )
        : await showDialog<({int? id})>(
            context: context,
            builder: (ctx) => SimpleDialog(
              title: Text('Delete ${c.name}?'),
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
                  child: Text('Move its $count ${count == 1 ? 'purchase' : 'purchases'} to:'),
                ),
                for (final other in _categories)
                  if (other.id != c.id)
                    SimpleDialogOption(onPressed: () => Navigator.pop(ctx, (id: other.id)), child: Text(other.name)),
                SimpleDialogOption(onPressed: () => Navigator.pop(ctx, (id: null)), child: const Text('Uncategorized')),
                const Divider(),
                SimpleDialogOption(
                  onPressed: () => Navigator.pop(ctx, (id: c.id)),
                  child: Text(
                    'Pick a category for each purchase',
                    style: TextStyle(color: Theme.of(ctx).colorScheme.primary),
                  ),
                ),
              ],
            ),
          );
    if (choice == null || !mounted) return;
    if (choice.id == c.id) {
      await pushPage(context, PurchasesPage(only: (title: c.name, load: () => categoryPurchases(c.id))));
      if (!mounted) return;
      return _delete(c); // Asks again with the purchases that are left.
    }
    await _remove(c, choice.id, 'delete a category');
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Categories')),
      floatingActionButton: FloatingActionButton(
        tooltip: 'Add category',
        onPressed: _add,
        child: const Icon(Icons.add),
      ),
      body: !_loaded
          ? Loading(failed: _failed, retry: _retry)
          : ListView(
              padding: const EdgeInsets.only(bottom: 88),
              children: [
                for (final c in _categories)
                  ListTile(
                    title: Text(c.name),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          tooltip: 'Rename ${c.name}',
                          icon: const Icon(Icons.edit_outlined),
                          onPressed: () => _rename(c),
                        ),
                        IconButton(
                          tooltip: 'Delete ${c.name}',
                          icon: const Icon(Icons.delete_outline),
                          onPressed: () => _delete(c),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
    );
  }
}

/// A full-screen page like Google Drive sharing: each added email becomes a card that can be removed.
class SharePage extends StatefulWidget {
  const SharePage({super.key, required this.skip});

  /// Emails that cannot be added: the user's own, and people who already have access or an invite.
  final Set<String> skip;

  @override
  State<SharePage> createState() => _SharePageState();
}

class _SharePageState extends State<SharePage> {
  final _field = TextEditingController();
  final _emails = <String>[];
  String? _error;

  @override
  void initState() {
    super.initState();
    _field.addListener(() => setState(() {}));
  }

  /// Adds an email from the system contact picker, which needs no contacts permission.
  Future<void> _pickContact() async {
    final email = await platform.invokeMethod<String>('pickEmail');
    if (email == null || !mounted) return;
    _field.text = email;
    _add();
  }

  @override
  void dispose() {
    _field.dispose();
    super.dispose();
  }

  /// Adds the typed email as a card. Returns false if the text is not an email that can be added.
  bool _add() {
    final email = _field.text.trim().toLowerCase();
    if (email.isEmpty) return true;
    final error = !RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(email)
        ? 'Enter an email address.'
        : widget.skip.contains(email)
        ? 'This person already has access or an invite.'
        : null;
    setState(() {
      _error = error;
      if (error != null) return;
      if (!_emails.contains(email)) _emails.add(email);
      _field.clear();
    });
    return error == null;
  }

  void _send() {
    if (_add() && _emails.isNotEmpty) Navigator.pop(context, _emails);
  }

  @override
  Widget build(BuildContext context) {
    final canSend = _emails.isNotEmpty || _field.text.trim().isNotEmpty;
    return Scaffold(
      appBar: AppBar(
        leading: const CloseButton(),
        title: const Text('Share profile'),
        actions: [
          IconButton(
            icon: const Icon(Icons.contacts_outlined),
            tooltip: 'Choose from contacts',
            onPressed: _pickContact,
          ),
          IconButton(icon: const Icon(Icons.send), tooltip: 'Send', onPressed: canSend ? _send : null),
        ],
      ),
      body: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
              child: InputDecorator(
                decoration: InputDecoration(labelText: 'To', errorText: _error),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final e in _emails)
                      InputChip(
                        avatar: CircleAvatar(child: Text(e[0].toUpperCase())),
                        label: Text(e),
                        onDeleted: () => setState(() => _emails.remove(e)),
                      ),
                    TextField(
                      controller: _field,
                      autofocus: true,
                      autocorrect: false, // the normal keyboard, with the comma, but no changes to emails
                      enableSuggestions: false,
                      decoration: const InputDecoration.collapsed(hintText: 'Add Google emails'),
                      onChanged: (text) {
                        if (_error != null) setState(() => _error = null);
                        // A comma ends an email.
                        if (text.endsWith(',')) {
                          _field.text = text.substring(0, text.length - 1);
                          _add();
                        }
                      },
                      onSubmitted: (_) => _add(),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Asks what to delete, all of it at first. Returns the picked keys: the names of [DataPart], and 'account'.
class DeleteDialog extends StatefulWidget {
  const DeleteDialog({super.key});

  @override
  State<DeleteDialog> createState() => _DeleteDialogState();
}

class _DeleteDialogState extends State<DeleteDialog> {
  static const _labels = {
    'purchases': ('Purchases', null),
    'names': ('Remembered names', 'The name of each vendor'),
    'vendorCategories': ('Remembered categories', 'The category of each vendor'),
    'categories': ('Categories', 'Purchases will become uncategorized'),
    'budgets': ('Budgets', null),
    'incomes': ('Incomes', null),
    'listening': ('Notification listening rules', null),
    'account': ('Spendlog account', 'Sign-in, sharing and invites. Your Google account will stay.'),
  };
  final _keys = [
    for (final k in _labels.keys)
      if (k != 'account' || !isLocal) k,
  ];
  late final _picked = {..._keys};

  // The account takes all data with it, and categories take their budgets and the vendors' categories.
  bool _implied(String k) =>
      k != 'account' && _picked.contains('account') ||
      (k == 'budgets' || k == 'vendorCategories') && _picked.contains('categories');
  bool _on(String k) => _picked.contains(k) || _implied(k);

  @override
  Widget build(BuildContext context) {
    final on = _keys.where(_on).toSet();
    final error = Theme.of(context).colorScheme.error;
    return AlertDialog(
      title: const Text('Delete Spendlog data'),
      contentPadding: const EdgeInsets.symmetric(vertical: 16),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CheckboxListTile(
              tristate: true,
              value: on.length == _keys.length ? true : (on.isEmpty ? false : null),
              title: const Text('All'),
              onChanged: (_) => setState(() => on.length == _keys.length ? _picked.clear() : _picked.addAll(_keys)),
            ),
            const Divider(height: 1),
            for (final k in _keys)
              CheckboxListTile(
                value: on.contains(k),
                title: Text(_labels[k]!.$1),
                subtitle: _labels[k]!.$2 == null ? null : Text(_labels[k]!.$2!),
                onChanged: _implied(k) ? null : (v) => setState(() => v! ? _picked.add(k) : _picked.remove(k)),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 8, 24, 0),
              child: Text(
                [
                  if (!isLocal) 'This will delete from your own profile.',
                  'You will not be able to undo this.',
                  if (on.contains('account')) 'Choose your Google account again to confirm.',
                ].join(' '),
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        TextButton(
          onPressed: on.isEmpty ? null : () => Navigator.pop(context, on),
          child: Text('Delete', style: TextStyle(color: on.isEmpty ? null : error)),
        ),
      ],
    );
  }
}
