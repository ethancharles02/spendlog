import 'dart:async';

import 'package:flutter/material.dart';

import 'db.dart';
import 'logic.dart';
import 'main.dart' show InfoButton, say;
import 'spinner.dart';

/// The names and categories that the app remembers for vendors, with a button to delete each one.
class NamesPage extends StatefulWidget {
  const NamesPage({super.key});

  @override
  State<NamesPage> createState() => _NamesPageState();
}

class _NamesPageState extends State<NamesPage> {
  List<Vendor> _vendors = [];
  Map<int, String> _categories = {};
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
    final Map<String, Vendor> v;
    final List<Category> c;
    try {
      (v, c) = (await vendors(), await categories());
    } catch (e) {
      if (loadFailed(e) && mounted) return _load();
      if (mounted) setState(() => _failed = true);
      return;
    }
    if (!mounted || load != _newest) return;
    setState(() {
      _loaded = true;
      _vendors = [...v.values]..sort((a, b) => _name(a).toLowerCase().compareTo(_name(b).toLowerCase()));
      _categories = {for (final x in c) x.id: x.name};
    });
  }

  String _name(Vendor v) => v.displayName ?? v.key;

  bool _wait = false;

  Future<void> _delete(Vendor v) async {
    // The next row moves under the finger, so a double tap would delete that one too.
    if (_wait) return;
    _wait = true;
    Timer(const Duration(milliseconds: 400), () => _wait = false);
    final profile = profileId;
    await deleteVendor(v.key);
    afterSave(_load);
    say(
      'Deleted ${_name(v)}.',
      action: SnackBarAction(
        label: 'Undo',
        onPressed: () async {
          if (profile != profileId) return;
          await saveVendor(v);
          if (mounted) afterSave(_load);
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const FittedBox(fit: BoxFit.scaleDown, child: Text('Remembered names')),
      actions: const [
        InfoButton(
          'Spendlog remembers the name and the category that you give to a vendor, and suggests them for new purchases.'
          '\n\nIf you delete one, your purchases and their categories will stay. '
          'Purchases from that vendor will then show the vendor text instead of the name.',
        ),
      ],
    ),
    body: !_loaded
        ? Loading(failed: _failed, retry: _retry)
        : _vendors.isEmpty
        ? const Center(child: Text('No remembered names.'))
        : ListView.builder(
            padding: const EdgeInsets.only(bottom: 88), // room for the message
            itemCount: _vendors.length,
            itemBuilder: (_, i) {
              final v = _vendors[i];
              final details = [if (vendorKey(_name(v)) != v.key) v.key, ?_categories[v.categoryId]].join(' · ');
              return ListTile(
                title: Text(_name(v)),
                subtitle: details.isEmpty ? null : Text(details),
                trailing: IconButton(
                  tooltip: 'Delete ${_name(v)}',
                  icon: const Icon(Icons.delete_outline),
                  onPressed: () => _delete(v),
                ),
              );
            },
          ),
  );
}
