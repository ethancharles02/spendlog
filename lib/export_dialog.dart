import 'dart:convert';

import 'package:flutter/material.dart';

import 'db.dart';
import 'logic.dart';
import 'main.dart' show platform;
import 'spinner.dart';

const _offAtFirst = {'time', 'source'};

typedef _Setup = ({DateTimeRange range, List<String> columns, bool header});

/// Asks for the dates and the columns, then saves the purchases as a CSV file.
Future<void> exportCsv(BuildContext context) async {
  final setup = await showDialog<_Setup>(context: context, builder: (_) => const _ExportDialog());
  if (setup == null || !context.mounted) return;
  final messenger = ScaffoldMessenger.of(context);
  final (start, end) = (setup.range.start, setup.range.end);
  String? message;
  try {
    final (list, v, c) = await withSpinner(
      context,
      'Exporting…',
      () async => (
        await purchases(start, DateTime(end.year, end.month, end.day + 1), server: true),
        await vendors(),
        await categories(),
      ),
    );
    list.sort((a, b) => a.time.compareTo(b.time));
    final csv = toCsv([
      if (setup.header) [for (final k in setup.columns) purchaseColumns[k]],
      for (final p in list) [for (final k in setup.columns) _cell(k, p, v, c)],
    ]);
    final saved = await platform.invokeMethod<bool>('saveTextFile', {
      'name': 'purchases ${_day(start)} to ${_day(end)}.csv',
      'text': csv,
    });
    if (saved == true) message = 'Exported ${list.length} purchases.';
  } catch (_) {
    message = 'Could not export. Connect to the internet and try again.';
  }
  if (message != null) messenger.showSnackBar(SnackBar(content: Text(message)));
}

String _day(DateTime d) => d.toIso8601String().substring(0, 10);

/// What column [k] holds for [p].
Object? _cell(String k, Purchase p, Map<String, Vendor> vendors, List<Category> categories) => switch (k) {
  'date' => _day(p.time),
  'time' => p.time.toIso8601String().substring(11, 16),
  'name' => vendors[vendorKey(p.vendor)]?.displayName ?? p.vendor,
  'vendor' => p.vendor,
  'category' => categories.where((c) => c.id == p.categoryId).firstOrNull?.name,
  'amount' => (p.cents / 100).toStringAsFixed(2),
  'note' => p.note,
  'resolved' => p.resolved,
  'source' => p.source,
  _ => null,
};

/// The dates, the columns in their order, and the header row. The columns and the header row stay for the next time.
class _ExportDialog extends StatefulWidget {
  const _ExportDialog();

  @override
  State<_ExportDialog> createState() => _ExportDialogState();
}

class _ExportDialogState extends State<_ExportDialog> {
  var _range = DateTimeRange(start: DateTime(DateTime.now().year), end: DateTime.now());
  var _columns = [for (final k in purchaseColumns.keys) (k, !_offAtFirst.contains(k))];
  var _header = true;
  var _loaded = false; // the example
  Object? Function(String column)? _example; // the newest purchase in the dates, or null when there is none

  Future<void> _loadExample() async {
    final range = _range, end = range.end;
    try {
      final p = await newestPurchase(range.start, DateTime(end.year, end.month, end.day + 1));
      final (v, c) = (await vendors(), await categories());
      if (!mounted || range != _range) return;
      setState(() {
        _loaded = true;
        _example = p == null ? null : (k) => _cell(k, p, v, c);
      });
    } catch (e) {
      debugPrint('Export example failed: $e'); // the export itself still works
    }
  }

  @override
  void initState() {
    super.initState();
    _loadExample();
    exportSetup().then((json) {
      if (json == null || !mounted) return;
      final s = jsonDecode(json) as Map<String, dynamic>;
      final saved = [
        for (final c in (s['columns'] as List).cast<String>())
          if (purchaseColumns.containsKey(c.replaceFirst('-', ''))) (c.replaceFirst('-', ''), !c.startsWith('-')),
      ];
      setState(() {
        // A column that a later version adds comes at the end, turned off.
        _columns = [
          ...saved,
          for (final k in purchaseColumns.keys)
            if (!saved.any((c) => c.$1 == k)) (k, false),
        ];
        _header = s['header'] as bool;
      });
    });
  }

  Future<void> _pickDates() async {
    final range = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2000),
      lastDate: DateTime.now(),
      initialDateRange: _range,
      helpText: 'Purchases to export',
      initialEntryMode: DatePickerEntryMode.input,
    );
    if (range == null) return;
    setState(() {
      _range = range;
      _loaded = false;
      _example = null;
    });
    _loadExample();
  }

  void _export() {
    setExportSetup(
      jsonEncode({
        'columns': [for (final (k, on) in _columns) on ? k : '-$k'],
        'header': _header,
      }),
    );
    Navigator.pop<_Setup>(context, (
      range: _range,
      columns: [
        for (final (k, on) in _columns)
          if (on) k,
      ],
      header: _header,
    ));
  }

  @override
  Widget build(BuildContext context) {
    final any = _columns.any((c) => c.$2);
    return AlertDialog(
      title: const Text('Export to CSV'),
      contentPadding: const EdgeInsets.symmetric(vertical: 16),
      content: SizedBox(
        width: double.maxFinite,
        child: ReorderableListView(
          shrinkWrap: true,
          buildDefaultDragHandles: false,
          header: Column(
            children: [
              ListTile(
                leading: const Icon(Icons.date_range),
                title: Text('${formatDate(_range.start)} – ${formatDate(_range.end)}'),
                onTap: _pickDates,
              ),
              CheckboxListTile(
                controlAffinity: ListTileControlAffinity.leading,
                value: _header,
                title: const Text('Header row'),
                onChanged: (v) => setState(() => _header = v!),
              ),
              const Divider(),
              ListTile(
                dense: true,
                title: const Text('Columns'),
                subtitle: _loaded && _example == null ? const Text('No purchases in these dates') : null,
              ),
            ],
          ),
          onReorderItem: (from, to) => setState(() => _columns.insert(to, _columns.removeAt(from))),
          children: [
            for (final (i, (k, on)) in _columns.indexed)
              CheckboxListTile(
                key: ValueKey(k),
                controlAffinity: ListTileControlAffinity.leading,
                value: on,
                title: Row(
                  children: [
                    Text(purchaseColumns[k]!),
                    const SizedBox(width: 12),
                    if (_example case final example? when on)
                      Expanded(
                        child: Text(
                          switch ('${example(k) ?? ''}') {
                            '' => '(empty)',
                            final s => s,
                          },
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.end,
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ),
                  ],
                ),
                secondary: ReorderableDragStartListener(index: i, child: const Icon(Icons.drag_handle)),
                onChanged: (v) => setState(() => _columns[i] = (k, v!)),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        TextButton(onPressed: any ? _export : null, child: const Text('Export')),
      ],
    );
  }
}
