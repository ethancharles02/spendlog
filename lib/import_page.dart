import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'db.dart';
import 'drag_select.dart';
import 'logic.dart';
import 'main.dart' show platform, pushPage;
import 'spinner.dart';

/// Reads purchases from a CSV file, such as one from Export to CSV, and shows them before they are added.
Future<void> importCsv(BuildContext context) async {
  final messenger = ScaffoldMessenger.of(context);
  void say(String s) => messenger.showSnackBar(SnackBar(content: Text(s)));
  final String? text;
  try {
    text = await withSpinner(context, 'Opening the file…', () => platform.invokeMethod<String>('pickTextFile'));
  } on PlatformException catch (e) {
    return say('Could not read that file: ${e.message}');
  }
  if (text == null || !context.mounted) return;
  final rows = parseCsv(text);
  if (rows.length < 2) return say('That file has no data rows.');
  final (:header, :data) = importTable(rows);
  int filled(List<String> r) => r.where((c) => c.trim().isNotEmpty).length;
  final saved = await importColumns(header);
  if (!context.mounted) return;
  final columns = await showDialog<Map<String, int>>(
    context: context,
    builder: (_) => _ColumnsDialog(
      header: header,
      // The row with the most filled cells shows the most.
      example: data.reduce((a, b) => filled(b) > filled(a) ? b : a),
      initial: saved == null ? guessImportColumns(header) : (jsonDecode(saved) as Map).cast<String, int>(),
    ),
  );
  if (columns == null || !context.mounted) return;
  await setImportColumns(header, jsonEncode(columns));
  final found = importRows(data, columns);
  if (found.isEmpty) return say('No purchases found. Check the Date and Amount columns.');
  if (context.mounted) await pushPage(context, _PreviewPage(found));
}

/// Picks the column of each field, with its text in the [example] row. Date and Amount are necessary.
class _ColumnsDialog extends StatefulWidget {
  const _ColumnsDialog({required this.header, required this.example, required this.initial});
  final List<String> header, example;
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
      insetPadding: const EdgeInsets.all(16), // three columns need the width
      title: const Text('Columns'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final MapEntry(key: f, value: label) in purchaseColumns.entries)
              Row(
                children: [
                  Expanded(flex: 3, child: Text(label)),
                  Expanded(
                    flex: 4,
                    child: DropdownButton<int?>(
                      isExpanded: true,
                      value: _columns[f],
                      items: [
                        const DropdownMenuItem(value: null, child: Text('None')),
                        for (final (i, h) in widget.header.indexed)
                          DropdownMenuItem(
                            value: i,
                            child: Text(h.isEmpty ? 'Column ${i + 1}' : h, overflow: TextOverflow.ellipsis),
                          ),
                      ],
                      onChanged: (i) => setState(() => i == null ? _columns.remove(f) : _columns[f] = i),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    flex: 4,
                    child: Text(
                      _columns[f] == null ? '' : csvCell(widget.example, _columns[f]) ?? '(empty)',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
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

/// The purchases of the file, newest first, all selected. Those already in the log are shown but not added.
class _PreviewPage extends StatefulWidget {
  const _PreviewPage(this.rows);
  final List<ImportRow> rows;

  @override
  State<_PreviewPage> createState() => _PreviewPageState();
}

class _PreviewPageState extends State<_PreviewPage> with DragSelect {
  Set<int>? _logged; // null while loading
  var _busy = false; // a second tap on Import must not add everything twice
  Set<String> _have = {}; // the lowercase names of the categories in the profile
  String? _error;

  late final _order = [for (var i = 0; i < widget.rows.length; i++) i]
    ..sort((a, b) => widget.rows[b].time.compareTo(widget.rows[a].time));

  // The rows that can be selected, by their index in the file.
  @override
  List<int> rowIds = [];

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
      _have = {for (final c in await categories(server: true)) c.name.toLowerCase()};
      final names = await vendors(server: true);
      if (!mounted) return;
      setState(() {
        _logged = alreadyLogged(widget.rows, [
          for (final p in log)
            (time: p.time, cents: p.cents, vendor: p.vendor, name: names[vendorKey(p.vendor)]?.displayName),
        ]);
        rowIds = [
          for (final i in _order)
            if (!_logged!.contains(i)) i,
        ];
        selected.addAll(rowIds);
      });
    } catch (e) {
      debugPrint('Import check failed: $e');
      final unshared = loadFailed(e, tell: false);
      if (!mounted) return;
      setState(
        () => _error = unshared
            ? 'This profile is no longer shared with you.'
            : 'Could not check your log. Connect to the internet and try again.',
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final logged = _logged;
    final count = '${selected.length} ${selected.length == 1 ? 'purchase' : 'purchases'}';
    final newCategories = {
      for (final i in selected)
        if (widget.rows[i].category case final c? when !_have.contains(c.toLowerCase())) c,
    }.toList()..sort();
    final allSelected = selected.length == rowIds.length;
    final colors = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: Text(logged == null ? 'Import purchases' : '${selected.length} selected'),
        actions: [
          IconButton(
            tooltip: allSelected ? 'Select none' : 'Select all',
            icon: Icon(allSelected ? Icons.deselect : Icons.select_all),
            onPressed: rowIds.isEmpty
                ? null
                : () => setState(() => allSelected ? selected.clear() : selected.addAll(rowIds)),
          ),
          TextButton(
            onPressed: selected.isEmpty || _busy
                ? null
                : () async {
                    setState(() => _busy = true);
                    final messenger = ScaffoldMessenger.of(context);
                    try {
                      await withSpinner(
                        context,
                        'Importing…',
                        () => importPurchases([
                          for (final (i, r) in widget.rows.indexed)
                            if (selected.contains(i)) r,
                        ]),
                      );
                    } catch (e) {
                      debugPrint('Import failed: $e');
                      messenger.showSnackBar(const SnackBar(content: Text('Could not import. Try again.')));
                      if (mounted) setState(() => _busy = false);
                      return;
                    }
                    messenger.showSnackBar(SnackBar(content: Text('Imported $count.')));
                    if (!context.mounted) return;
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
          : selectionGestures(
              ListView.separated(
                key: selectionListKey,
                controller: selectionScroll,
                itemCount: _order.length + 1,
                separatorBuilder: (_, _) => const Divider(height: 1),
                itemBuilder: (_, k) {
                  if (k == 0) {
                    return ListTile(
                      leading: const Icon(Icons.info_outline),
                      title: Text(
                        [
                          if (!isLocal && profileId != me) 'These go to a profile that is shared with you.',
                          if (logged.isNotEmpty) '${logged.length} already in your log are not added.',
                          if (newCategories.isNotEmpty) 'New categories: ${newCategories.join(', ')}.',
                          if (logged.isEmpty && newCategories.isEmpty) 'None of these are in your log yet.',
                        ].join('\n'),
                      ),
                    );
                  }
                  final i = _order[k - 1], r = widget.rows[i];
                  final skip = logged.contains(i);
                  final isSelected = selected.contains(i);
                  final row = ListTile(
                    enabled: !skip,
                    selected: isSelected,
                    leading: Icon(
                      isSelected ? Icons.check_circle : Icons.radio_button_unchecked,
                      semanticLabel: isSelected ? 'Selected' : 'Not selected',
                    ),
                    onTap: () => toggle(i),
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
                  return skip ? row : selectableRow(rowIds.indexOf(i), row);
                },
              ),
            ),
    );
  }
}
