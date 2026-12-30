import 'dart:typed_data';

import 'package:flutter/material.dart';

import 'db.dart';
import 'logic.dart';
import 'main.dart' show InfoButton, askNotificationAccess, platform, say;
import 'profile_page.dart' show openPanel;
import 'spinner.dart';

/// The apps whose notifications become purchases, each with the patterns that read them.
class ListenAppsPage extends StatefulWidget {
  const ListenAppsPage({super.key});

  @override
  State<ListenAppsPage> createState() => _ListenAppsPageState();
}

class _ListenAppsPageState extends State<ListenAppsPage> {
  List<ListenApp> _apps = [];
  bool _listening = true;
  bool _hasAccess = true;
  late final _lifecycle = AppLifecycleListener(onResume: _load); // back from the access setting

  @override
  void initState() {
    super.initState();
    _lifecycle;
    _load();
    // Right after a sign-in, the settings of the account can still be on their way.
    listeningLoaded.then((_) => _load());
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    // Text apps added before they were blocked: the listener ignores them, so they go.
    final sms = await platform.invokeListMethod<String>('smsApps') ?? [];
    for (final a in await listenApps()) {
      if (sms.contains(a.package)) await deleteListenApp(a.package);
    }
    final a = await listenApps();
    final off = await metaValue('listening_off') == 1;
    final access = await platform.invokeMethod<bool>('hasAccess') ?? false;
    if (mounted) {
      setState(() {
        _apps = a;
        _listening = !off;
        _hasAccess = access;
      });
    }
  }

  Future<void> _addApp() async {
    final all = await withSpinner(context, 'Loading apps…', () => platform.invokeListMethod<List>('apps'));
    final installed = [
      for (final a in all ?? [])
        if (!_apps.any((l) => l.package == a[0])) (package: a[0] as String, label: a[1] as String),
    ]..sort((a, b) => a.label.toLowerCase().compareTo(b.label.toLowerCase()));
    if (!mounted) return;
    final app = await openPanel<({String package, String label})>(context, _AppPicker(installed));
    if (app == null) return;
    await addListenApp(app.package, app.label);
    await _load();
    await _editPattern(_apps.firstWhere((a) => a.package == app.package));
  }

  Future<void> _deleteApp(ListenApp a) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Stop listening to ${a.label}?'),
        content: const Text('Its patterns will be deleted too. Purchases already logged will stay.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Stop listening')),
        ],
      ),
    );
    if (ok != true) return;
    await deleteListenApp(a.package);
    _load();
  }

  /// Asks for a pattern, and shows how it reads the newest notification of the app.
  Future<void> _editPattern(ListenApp app, [({int id, String pattern})? current]) async {
    final last = await lastAlert(app.package);
    final c = TextEditingController(text: current?.pattern ?? '');
    if (!mounted) return;
    final text = Theme.of(context).textTheme;
    final pattern = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialog) {
          final p = c.text.trim();
          final valid = p.contains('{amount}');
          final read = valid && last != null ? parseAlert(last.title, last.text, [p]) : null;
          return AlertDialog(
            title: Text(current == null ? 'New pattern for ${app.label}' : 'Edit pattern'),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  TextField(
                    controller: c,
                    autofocus: true,
                    maxLines: null,
                    onChanged: (_) => setDialog(() {}),
                    decoration: InputDecoration(
                      hintText: 'Spent {amount} at {vendor}',
                      suffixIcon: const InfoButton(
                        'Write the notification text with {amount} and {vendor} in their place. '
                        'The pattern can match any part of the notification.',
                      ),
                      errorText: p.isNotEmpty && !valid ? 'The pattern needs {amount}.' : null,
                    ),
                  ),
                  const SizedBox(height: 16),
                  Text('Newest notification of ${app.label}', style: text.labelMedium),
                  if (last == null)
                    Text('None yet.', style: text.bodySmall)
                  else
                    InkWell(
                      // Puts the notification text in the pattern, ready to edit.
                      onTap: () => setDialog(() {
                        c.text = (last.text ?? last.title ?? '').replaceAll(RegExp(r'\s+'), ' ').trim();
                        c.selection = TextSelection.collapsed(offset: c.text.length);
                      }),
                      child: Text([last.title, last.text].nonNulls.join('\n'), style: text.bodySmall),
                    ),
                  if (last != null && valid) ...[
                    const SizedBox(height: 8),
                    Text(
                      read == null
                          ? 'The pattern does not match it.'
                          : 'Reads ${dollars(read.cents)} at ${read.vendor}',
                      style: text.bodyMedium,
                    ),
                  ],
                ],
              ),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
              TextButton(onPressed: valid ? () => Navigator.pop(ctx, p) : null, child: const Text('Save')),
            ],
          );
        },
      ),
    );
    if (pattern == null) return;
    await savePattern(app.package, current?.id, pattern);
    _load();
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Notification listening'),
        actions: const [
          InfoButton(
            'The app logs a purchase when a notification of these apps matches one of its patterns. '
            'An app without patterns logs the first dollar amount of each notification.\n\n'
            'Spendlog never reads text messaging apps, so they are not in the list. '
            'If you sign in, the apps and patterns that you add are saved to your account.',
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _addApp,
        icon: const Icon(Icons.add),
        label: const Text('Add app'),
      ),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 88),
        children: [
          if (!_hasAccess)
            ListTile(
              leading: const Icon(Icons.notifications_off_outlined),
              title: const Text('Notification access is off'),
              subtitle: const Text('The app needs it to log card purchases.'),
              trailing: FilledButton(onPressed: () => askNotificationAccess(context), child: const Text('Grant')),
            ),
          SwitchListTile(
            title: const Text('Listen to notifications'),
            value: _listening,
            onChanged: (on) async {
              await setListeningOff(!on);
              _load();
            },
          ),
          for (final a in _apps) ...[
            ListTile(
              leading: _AppIcon(a.package),
              title: Text(a.label, style: text.titleMedium),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Semantics(
                    label: 'Listen to ${a.label}',
                    child: Switch(
                      value: a.enabled,
                      onChanged: _listening
                          ? (on) async {
                              await setListenAppEnabled(a.package, on);
                              _load();
                            }
                          : null,
                    ),
                  ),
                  IconButton(
                    tooltip: 'Stop listening',
                    icon: const Icon(Icons.delete_outline),
                    onPressed: () => _deleteApp(a),
                  ),
                ],
              ),
            ),
            for (final p in a.patterns)
              ListTile(
                contentPadding: const EdgeInsets.only(left: 72, right: 12),
                title: Text(p.pattern),
                onTap: () => _editPattern(a, p),
                trailing: IconButton(
                  tooltip: 'Delete pattern',
                  icon: const Icon(Icons.close),
                  onPressed: () async {
                    await deletePattern(p.id);
                    _load();
                    say(
                      'Deleted the pattern.',
                      action: SnackBarAction(
                        label: 'Undo',
                        onPressed: () async {
                          await savePattern(a.package, null, p.pattern);
                          if (mounted) _load();
                        },
                      ),
                    );
                  },
                ),
              ),
            Padding(
              padding: const EdgeInsets.only(left: 60),
              child: Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: () => _editPattern(a),
                  icon: const Icon(Icons.add),
                  label: const Text('Add pattern'),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// The installed apps, with a filter by name.
class _AppPicker extends StatefulWidget {
  const _AppPicker(this.apps);

  final List<({String package, String label})> apps;

  @override
  State<_AppPicker> createState() => _AppPickerState();
}

class _AppPickerState extends State<_AppPicker> {
  String _filter = '';

  @override
  Widget build(BuildContext context) {
    final shown = widget.apps.where((a) => a.label.toLowerCase().contains(_filter)).toList();
    return Scaffold(
      appBar: AppBar(title: const Text('Add app')),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: TextField(
              decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: 'Find an app'),
              onChanged: (v) => setState(() => _filter = v.trim().toLowerCase()),
            ),
          ),
          Expanded(
            child: ListView(
              children: [
                for (final a in shown)
                  ListTile(leading: _AppIcon(a.package), title: Text(a.label), onTap: () => Navigator.pop(context, a)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// The icon of an installed app, or a bell when the app is gone. Each icon loads once.
class _AppIcon extends StatelessWidget {
  const _AppIcon(this.package);

  final String package;
  static final _cache = <String, Future<Uint8List?>>{};

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: _cache[package] ??= platform.invokeMethod<Uint8List>('icon', package),
    builder: (_, s) => SizedBox.square(
      dimension: 40,
      child: s.data != null
          ? Image.memory(s.data!)
          : s.connectionState == ConnectionState.done
          ? const Icon(Icons.notifications_active_outlined)
          : null,
    ),
  );
}
