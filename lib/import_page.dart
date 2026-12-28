import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'db.dart';
import 'logic.dart';
import 'main.dart' show platform, pushPage;

/// Reads purchases from a CSV file, such as one from Export to CSV, and shows them before they are added.
Future<void> importCsv(BuildContext context) async {
  final messenger = ScaffoldMessenger.of(context);
  void say(String s) => messenger.showSnackBar(SnackBar(content: Text(s)));
  final String? text;
  try {
    text = await platform.invokeMethod<String>('pickTextFile');
  } on PlatformException catch (e) {
    return say('Could not read that file: ${e.message}');
  }
  if (text == null || !context.mounted) return;
  final rows = parseCsv(text);
  if (rows.length < 2) return say('That file has no data rows.');
  final (:header, :data) = importTable(rows);
  final saved = await importColumns(header);
  if (!context.mounted) return;
  final columns = await showDialog<Map<String, int>>(
    context: context,
    builder: (_) => _ColumnsDialog(
      header: header,
      initial: saved == null ? guessImportColumns(header) : (jsonDecode(saved) as Map).cast<String, int>(),
    ),
  );
  if (columns == null || !context.mounted) return;
  await setImportColumns(header, jsonEncode(columns));
  final found = importRows(data, columns);
  if (found.isEmpty) return say('No purchases found. Check the Date and Amount columns.');
  if (context.mounted) await pushPage(context, _PreviewPage(found));
}

/// Picks the column of each field. Date and Amount are necessary.
class _ColumnsDialog extends StatefulWidget {
  const _ColumnsDialog({required this.header, required this.initial});
  final List<String> header;
  final Map<String, int> initial;

  @override
  State<_ColumnsDialog> createState() => _ColumnsDialogState();
}

class _ColumnsDialogState extends State<_ColumnsDialog> {
  late final _columns = {
    for (final e in widget.initial.entries)
      if (e.value < widget.header.length) e.key: e.value,
  };

  @override
  Widget build(BuildContext context) {
    final ready = _columns.containsKey('date') && _columns.containsKey('amount');
    return AlertDialog(
      title: const Text('Columns'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final MapEntry(key: f, value: label) in purchaseColumns.entries)
              Row(
                children: [
                  Expanded(child: Text(label)),
                  DropdownButton<int?>(
                    value: _columns[f],
                    items: [
                      const DropdownMenuItem(value: null, child: Text('None')),
                      for (final (i, h) in widget.header.indexed)
                        DropdownMenuItem(value: i, child: Text(h.isEmpty ? 'Column ${i + 1}' : h)),
                    ],
                    onChanged: (i) => setState(() => i == null ? _columns.remove(f) : _columns[f] = i),
                  ),
                ],
              ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        TextButton(onPressed: ready ? () => Navigator.pop(context, _columns) : null, child: const Text('Next')),
      ],
    );
  }
}

/// The purchases of the file, newest first. Those already in the log are shown but not added.
class _PreviewPage extends StatefulWidget {
  const _PreviewPage(this.rows);
  final List<ImportRow> rows;

  @override
  State<_PreviewPage> createState() => _PreviewPageState();
}

class _PreviewPageState extends State<_PreviewPage> {
  Set<int>? _logged; // null while loading
  var _busy = false; // a second tap on Import must not add everything twice
  Set<String> _newCategories = {};
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final times = widget.rows.map((r) => r.time);
    final from = times.reduce((a, b) => a.isBefore(b) ? a : b), to = times.reduce((a, b) => a.isAfter(b) ? a : b);
    try {
      // From the server: the phone's copy can miss months, and then old purchases would be added twice.
      final log = await purchases(
        DateTime(from.year, from.month, from.day),
        DateTime(to.year, to.month, to.day + 1),
        server: true,
      );
      final have = {for (final c in await categories()) c.name.toLowerCase()};
      final names = await vendors();
      if (!mounted) return;
      setState(() {
        _logged = alreadyLogged(widget.rows, [
          for (final p in log)
            (time: p.time, cents: p.cents, vendor: p.vendor, name: names[vendorKey(p.vendor)]?.displayName),
        ]);
        _newCategories = {
          for (final r in widget.rows)
            if (r.category case final c? when !have.contains(c.toLowerCase())) c,
        };
      });
    } catch (e) {
      debugPrint('Import check failed: $e');
      if (mounted) setState(() => _error = 'Could not check your log. Connect to the internet and try again.');
    }
  }

  @override
  Widget build(BuildContext context) {
    final logged = _logged;
    final adding = logged == null ? 0 : widget.rows.length - logged.length;
    final order = [for (var i = 0; i < widget.rows.length; i++) i]
      ..sort((a, b) => widget.rows[b].time.compareTo(widget.rows[a].time));
    final colors = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: Text(logged == null ? 'Import purchases' : 'Import $adding purchases'),
        actions: [
          TextButton(
            onPressed: adding == 0 || _busy
                ? null
                : () async {
                    setState(() => _busy = true);
                    await importPurchases([
                      for (final (i, r) in widget.rows.indexed)
                        if (!logged!.contains(i)) r,
                    ]);
                    if (!context.mounted) return;
                    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Imported $adding purchases.')));
                    Navigator.pop(context);
                  },
            child: const Text('Import'),
          ),
        ],
      ),
      body: _error != null
          ? Center(child: Text(_error!))
          : logged == null
          ? const Center(child: CircularProgressIndicator())
          : ListView.separated(
              itemCount: order.length + 1,
              separatorBuilder: (_, _) => const Divider(height: 1),
              itemBuilder: (_, k) {
                if (k == 0) {
                  return ListTile(
                    leading: const Icon(Icons.info_outline),
                    title: Text(
                      [
                        if (logged.isNotEmpty) '${logged.length} already in your log are not added.',
                        if (_newCategories.isNotEmpty)
                          'New categories: ${(_newCategories.toList()..sort()).join(', ')}.',
                        if (logged.isEmpty && _newCategories.isEmpty) 'None of these are in your log yet.',
                      ].join('\n'),
                    ),
                  );
                }
                final i = order[k - 1], r = widget.rows[i];
                final skip = logged.contains(i);
                return ListTile(
                  enabled: !skip,
                  leading: Icon(r.source == 'manual' ? Icons.edit_note : Icons.credit_card),
                  title: Text(r.name),
                  subtitle: Text.rich(
                    TextSpan(
                      children: [
                        TextSpan(
                          text:
                              '${skip ? 'Already in your log' : r.category ?? 'Uncategorized'} · ${formatDate(r.time)}',
                          style: !skip && r.category == null ? TextStyle(color: colors.error) : null,
                        ),
                        if (r.note != null) TextSpan(text: '\n${r.note}'),
                      ],
                    ),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  trailing: Text(
                    dollars(r.cents),
                    style: Theme.of(context).textTheme.titleMedium
                        ?.copyWith(color: skip ? colors.outline : (r.cents < 0 ? colors.tertiary : null)),
                  ),
                );
              },
            ),
    );
  }
}
