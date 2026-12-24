import 'dart:convert';

import 'package:flutter/material.dart';

import 'db.dart';
import 'logic.dart';
import 'main.dart' show platform;

const _labels = {
  'date': 'Date',
  'name': 'Name',
  'vendor': 'Vendor',
  'category': 'Category',
  'amount': 'Amount',
  'note': 'Note',
  'resolved': 'Resolved',
  'time': 'Time',
  'source': 'Source',
};
const _offAtFirst = {'time', 'source'};

typedef _Setup = ({DateTimeRange range, List<String> columns, bool header});

/// Asks for the dates and the columns, then saves the purchases as a CSV file.
Future<void> exportCsv(BuildContext context) async {
  final setup = await showDialog<_Setup>(context: context, builder: (_) => const _ExportDialog());
  if (setup == null || !context.mounted) return;
  final messenger = ScaffoldMessenger.of(context);
  String day(DateTime d) => d.toIso8601String().substring(0, 10);
  String two(int n) => n.toString().padLeft(2, '0');
  final (start, end) = (setup.range.start, setup.range.end);
  String? message;
  try {
    final list = await purchases(start, DateTime(end.year, end.month, end.day + 1), server: true);
    final (v, c) = (await vendors(), await categories());
    list.sort((a, b) => a.time.compareTo(b.time));
    Object? cell(String k, Purchase p) => switch (k) {
      'date' => day(p.time),
      'time' => '${two(p.time.hour)}:${two(p.time.minute)}',
      'name' => v[vendorKey(p.vendor)]?.displayName ?? p.vendor,
      'vendor' => p.vendor,
      'category' => c.where((c) => c.id == p.categoryId).firstOrNull?.name,
      'amount' => (p.cents / 100).toStringAsFixed(2),
      'note' => p.note,
      'resolved' => p.resolved,
      'source' => p.source,
      _ => null,
    };
    final csv = toCsv([
      if (setup.header) [for (final k in setup.columns) _labels[k]],
      for (final p in list) [for (final k in setup.columns) cell(k, p)],
    ]);
    final saved = await platform.invokeMethod<bool>('saveTextFile', {
      'name': 'purchases ${day(start)} to ${day(end)}.csv',
      'text': csv,
    });
    if (saved == true) message = 'Exported ${list.length} purchases.';
  } catch (_) {
    message = 'Could not export. Connect to the internet and try again.';
  }
  if (message != null) messenger.showSnackBar(SnackBar(content: Text(message)));
}

/// The dates, the columns in their order, and the header row. The columns and the header row stay for the next time.
class _ExportDialog extends StatefulWidget {
  const _ExportDialog();

  @override
  State<_ExportDialog> createState() => _ExportDialogState();
}

class _ExportDialogState extends State<_ExportDialog> {
  var _range = DateTimeRange(start: DateTime(DateTime.now().year), end: DateTime.now());
  var _columns = [for (final k in _labels.keys) (k, !_offAtFirst.contains(k))];
  var _header = true;

  @override
  void initState() {
    super.initState();
    exportSetup().then((json) {
      if (json == null || !mounted) return;
      final s = jsonDecode(json) as Map<String, dynamic>;
      final saved = [
        for (final c in (s['columns'] as List).cast<String>())
          if (_labels.containsKey(c.replaceFirst('-', ''))) (c.replaceFirst('-', ''), !c.startsWith('-')),
      ];
      setState(() {
        // A column that a later version adds comes at the end, turned off.
        _columns = [
          ...saved,
          for (final k in _labels.keys)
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
    if (range != null) setState(() => _range = range);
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
              const ListTile(dense: true, title: Text('Columns')),
            ],
          ),
          onReorderItem: (from, to) => setState(() => _columns.insert(to, _columns.removeAt(from))),
          children: [
            for (final (i, (k, on)) in _columns.indexed)
              CheckboxListTile(
                key: ValueKey(k),
                controlAffinity: ListTileControlAffinity.leading,
                value: on,
                title: Text(_labels[k]!),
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
