import 'package:flutter/material.dart';

import 'db.dart';
import 'drag_select.dart';
import 'logic.dart';
import 'main.dart' show AccountButton, InfoButton, platform, pushPage, say, shownTab;
import 'purchases_page.dart' show openPurchaseForm;
import 'spinner.dart';

/// Imports a bank CSV, lets the user confirm the matches, and lists the charges that match no purchase in the log.
class BankPage extends StatefulWidget {
  const BankPage({super.key});

  @override
  State<BankPage> createState() => _BankPageState();
}

class _BankPageState extends State<BankPage> with DragSelect {
  // The last import. The page stays alive while you use other tabs, and goes away on sign-out.
  List<String>? _header;
  List<List<String>> _data = [];
  CsvMapping? _mapping;
  final _rejected = <(BankLine, int)>{}; // (bank line, purchase id) pairs the user said do not match
  List<BankLine> _lines = [];
  final _offered = <int>{}; // purchase ids of matches shown before, so only new matches start selected
  List<BankLine> _unmatched = [];
  List<(BankLine, Purchase)> _pairs = [];
  Map<String, Vendor> _vendors = {};
  String? _matchedProfile; // the profile of the shown matches

  @override
  void initState() {
    super.initState();
    shownTab.addListener(_matchIfShown);
  }

  // Matches again against the selected profile, which can be another one since the last match.
  void _matchIfShown() {
    if (shownTab.value == 2) _match();
  }

  @override
  void dispose() {
    shownTab.removeListener(_matchIfShown);
    super.dispose();
  }

  Future<void> _import() async {
    final String? text;
    try {
      text = await withSpinner(context, 'Opening the file…', () => platform.invokeMethod<String>('pickTextFile'));
    } on Exception catch (e) {
      return say('Could not read that file: $e');
    }
    if (text == null) return;
    final rows = parseCsv(text);
    if (rows.length < 2) return say('That file has no data rows.');
    final h = headerIndex(rows);
    final header = rows[h], data = rows.sublist(h + 1);
    final mapping = await csvMapping(header) ?? await _chooseColumns(header, data, null);
    if (mapping == null || !mounted) return;
    setState(() {
      _header = header;
      _data = data;
      _mapping = mapping;
    });
    await withSpinner(context, 'Matching…', _match);
  }

  Future<CsvMapping?> _chooseColumns(List<String> header, List<List<String>> data, CsvMapping? initial) async {
    final m = await pushPage<CsvMapping>(context, ColumnsPage(header: header, data: data, initial: initial));
    if (m != null) await saveCsvMapping(header, m);
    return m;
  }

  Future<void> _changeColumns() async {
    final m = await _chooseColumns(_header!, _data, _mapping);
    if (m == null || !mounted) return;
    _mapping = m;
    await withSpinner(context, 'Matching…', _match);
  }

  int _newest = 0; // a slow older match must not undo a newer change

  Future<void> _match() async {
    if (_mapping == null) return;
    final match = ++_newest;
    final profile = profileId;
    if (_matchedProfile != null && _matchedProfile != profile) {
      // Purchase ids of another profile mean nothing here.
      setState(() {
        _matchedProfile = null;
        _offered.clear();
        _rejected.clear();
        selected.clear();
      });
    }
    final lines = bankLines(_data, _mapping!);
    // Matches are at most 3 days apart, so only purchases near the lines' dates are needed.
    final dates = [for (final l in lines) l.date]..sort();
    final List<Purchase> logged;
    final Map<String, Vendor> vendorMap;
    try {
      (logged, vendorMap) = (
        dates.isEmpty
            ? <Purchase>[]
            : await purchases(dates.first.subtract(const Duration(days: 4)), dates.last.add(const Duration(days: 5))),
        await vendors(),
      );
    } catch (e) {
      if (loadFailed(e) && mounted) _match(); // the shared profile is gone: matches against the own one
      return;
    }
    final r = matchBank(lines, [
      for (final p in logged) (time: p.time, cents: p.cents),
    ], skip: (b, i) => _rejected.contains((b, logged[i].id)));
    final unmatched = r.unmatched..sort((a, b) => b.date.compareTo(a.date));
    final pairs = [for (final (b, i) in r.matched) (b, logged[i])]..sort((x, y) => y.$1.date.compareTo(x.$1.date));
    if (!mounted || profile != profileId || match != _newest) return;
    setState(() {
      _matchedProfile = profile;
      _lines = lines;
      _unmatched = unmatched;
      _pairs = pairs;
      _vendors = vendorMap;
      final pending = rowIds;
      selected
        ..retainAll(pending)
        ..addAll(pending.where(_offered.add));
    });
  }

  @override
  List<int> get rowIds => [
    for (final (_, p) in _pairs)
      if (!p.resolved) p.id,
  ];

  Future<void> _confirmSelected() async {
    await markResolved(selected);
    afterSave(_match);
  }

  void _rejectSelected() {
    _rejected.addAll([
      for (final (b, p) in _pairs)
        if (selected.contains(p.id)) (b, p.id),
    ]);
    afterSave(_match);
  }

  /// The bank line and the logged purchase side by side. A match to check has a check mark that tap toggles.
  Widget _pairCard(BankLine b, Purchase p) {
    final text = Theme.of(context).textTheme, colors = Theme.of(context).colorScheme;
    final toCheck = !p.resolved, isSelected = selected.contains(p.id);
    Widget side(String label, String name, DateTime date, int cents) => Expanded(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: text.labelSmall?.copyWith(color: colors.primary)),
          Text(name, style: text.titleSmall),
          Text(formatDate(date), style: text.bodySmall),
          Text(dollars(cents), style: text.titleMedium),
        ],
      ),
    );
    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      color: isSelected ? colors.secondaryContainer : null,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: toCheck ? () => toggle(p.id) : null,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (toCheck)
                Padding(
                  padding: const EdgeInsets.only(right: 12, top: 16),
                  child: Icon(
                    isSelected ? Icons.check_circle : Icons.radio_button_unchecked,
                    color: isSelected ? colors.primary : null,
                    semanticLabel: isSelected ? 'Selected' : 'Not selected',
                  ),
                ),
              side('Bank', b.description, b.date, b.cents),
              const SizedBox(width: 12),
              side('Your log', _vendors[vendorKey(p.vendor)]?.displayName ?? p.vendor, p.time, p.cents),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _add(BankLine b) async {
    await openPurchaseForm(context, draft: b);
    afterSave(_match);
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final dates = _lines.map((l) => l.date).toList()..sort();
    final charges = _lines.where((l) => l.cents > 0).length;
    final missing = _unmatched.where((l) => l.cents > 0).toList();
    final toCheck = _pairs.where((m) => !m.$2.resolved).toList();
    final confirmed = _pairs.where((m) => m.$2.resolved).toList();
    final allSelected = toCheck.every((m) => selected.contains(m.$2.id));
    final credits = _unmatched.where((l) => l.cents < 0).toList();
    Widget tile(BankLine b) => ListTile(
      title: Text(b.description),
      subtitle: Text(formatDate(b.date)),
      trailing: Text(dollars(b.cents), style: text.titleMedium),
      onTap: () => _add(b),
    );
    return Scaffold(
      appBar: AppBar(
        title: const Text('Bank check'),
        actions: [
          const InfoButton(
            'Each bank line that matches a purchase shows next to that purchase.\n\n'
            'Not in your log: tap a charge that you made to add it. '
            'Check any charge that you do not recognize with your bank.',
          ),
          IconButton(tooltip: 'Import CSV', icon: const Icon(Icons.file_download_outlined), onPressed: _import),
          if (_header != null)
            IconButton(
              tooltip: 'Change columns',
              icon: const Icon(Icons.view_column_outlined),
              onPressed: _changeColumns,
            ),
          const AccountButton(),
        ],
      ),
      bottomNavigationBar: toCheck.isEmpty
          ? null
          : BottomAppBar(
              child: Align(
                alignment: Alignment.centerRight,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Row(
                    children: [
                      TextButton(
                        onPressed: selected.isEmpty ? null : _rejectSelected,
                        child: const Text('Not a match'),
                      ),
                      const SizedBox(width: 8),
                      FilledButton(
                        onPressed: selected.isEmpty ? null : _confirmSelected,
                        child: Text('Confirm resolved (${selected.length})'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
      body: _header == null
          ? Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Download a CSV of your transactions from your bank website, then import it here. '
                    'The app lists the charges that are not in your log.',
                  ),
                  const SizedBox(height: 16),
                  FilledButton.icon(
                    onPressed: _import,
                    icon: const Icon(Icons.file_download_outlined),
                    label: const Text('Import CSV'),
                  ),
                ],
              ),
            )
          : _matchedProfile != profileId
          ? const Center(child: CircularProgressIndicator())
          : selectionGestures(
              ListView(
                key: selectionListKey,
                controller: selectionScroll,
                padding: const EdgeInsets.only(bottom: 16),
                children: [
                  ListTile(
                    title: Text('${charges - missing.length} of $charges charges match your log'),
                    subtitle: dates.isEmpty
                        ? const Text('No charges found. Tap the columns button to check the columns.')
                        : Text(
                            '${formatDate(dates.first)} – ${formatDate(dates.last)}. '
                            'Confirming a match marks its purchase resolved.',
                          ),
                  ),
                  if (toCheck.isNotEmpty) ...[
                    ListTile(
                      title: Text('Check these matches (${toCheck.length})', style: text.titleSmall),
                      subtitle: const Text('Tap a match, or touch and hold and drag, to select it.'),
                      trailing: IconButton(
                        tooltip: allSelected ? 'Select none' : 'Select all',
                        icon: Icon(allSelected ? Icons.deselect : Icons.select_all),
                        onPressed: () => setState(() => allSelected ? selected.clear() : selected.addAll(rowIds)),
                      ),
                    ),
                    for (final (i, (b, p)) in toCheck.indexed) selectableRow(i, _pairCard(b, p)),
                  ],
                  if (charges > 0 && missing.isEmpty)
                    const ListTile(
                      leading: Icon(Icons.check_circle_outline),
                      title: Text('Every charge is in your log.'),
                    ),
                  if (missing.isNotEmpty) ...[
                    ListTile(title: Text('Not in your log (${missing.length})', style: text.titleSmall)),
                    for (final b in missing) tile(b),
                  ],
                  if (credits.isNotEmpty)
                    ExpansionTile(
                      title: Text('Credits not in your log (${credits.length})'),
                      subtitle: const Text('Refunds, card payments and deposits. Tap a refund to add it.'),
                      children: [for (final b in credits) tile(b)],
                    ),
                  if (confirmed.isNotEmpty)
                    ExpansionTile(
                      title: Text('Confirmed matches (${confirmed.length})'),
                      children: [for (final (b, p) in confirmed) _pairCard(b, p)],
                    ),
                ],
              ),
            ),
    );
  }
}

/// Lets the user pick which CSV columns hold the date, description and amount.
class ColumnsPage extends StatefulWidget {
  const ColumnsPage({super.key, required this.header, required this.data, this.initial});
  final List<String> header;
  final List<List<String>> data;
  final CsvMapping? initial;

  @override
  State<ColumnsPage> createState() => _ColumnsPageState();
}

class _ColumnsPageState extends State<ColumnsPage> {
  late final _guess = guessColumns(widget.header);
  late int? _date = widget.initial?.date ?? _guess.date;
  late int? _description = widget.initial?.description ?? _guess.description;
  late int? _amount = widget.initial?.amount ?? _guess.amount;
  late bool _negative =
      widget.initial?.chargesNegative ?? (_amount != null && guessChargesNegative(widget.data, _amount!));

  CsvMapping? get _mapping => _date != null && _description != null && _amount != null
      ? (date: _date!, description: _description!, amount: _amount!, chargesNegative: _negative)
      : null;

  Widget _column(String label, int? value, ValueChanged<int?> onChanged) {
    final sample = widget.data.isEmpty ? const <String>[] : widget.data.first;
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: DropdownButtonFormField<int>(
        initialValue: value,
        isExpanded: true,
        isDense: false, // with no item height, a long example wraps
        itemHeight: null,
        decoration: InputDecoration(labelText: label),
        items: [
          for (var i = 0; i < widget.header.length; i++)
            DropdownMenuItem(
              value: i,
              child: Text(
                '${widget.header[i].isEmpty ? 'Column ${i + 1}' : widget.header[i]}'
                '${i < sample.length && sample[i].isNotEmpty ? '  (e.g. ${sample[i]})' : ''}',
              ),
            ),
        ],
        onChanged: (v) => setState(() => onChanged(v)),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final m = _mapping;
    final preview = m == null ? const <BankLine>[] : bankLines(widget.data, m).take(3).toList();
    return Scaffold(
      appBar: AppBar(title: const Text('Choose columns')),
      body: ListView(
        padding: const EdgeInsets.all(16) + EdgeInsets.only(bottom: MediaQuery.paddingOf(context).bottom),
        children: [
          const Text('Pick the column that holds each value. The app remembers this for files from the same bank.'),
          const SizedBox(height: 16),
          _column('Date', _date, (v) => _date = v),
          _column('Description', _description, (v) => _description = v),
          _column('Amount', _amount, (v) {
            _amount = v;
            if (v != null) _negative = guessChargesNegative(widget.data, v);
          }),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Charges are negative numbers'),
            subtitle: const Text('Turn off if your bank shows charges as positive numbers'),
            value: _negative,
            onChanged: (v) => setState(() => _negative = v),
          ),
          const SizedBox(height: 8),
          Text('Preview', style: Theme.of(context).textTheme.titleSmall),
          if (m != null && preview.isEmpty) const ListTile(title: Text('No charges found with these columns.')),
          for (final b in preview)
            ListTile(title: Text(b.description), subtitle: Text(formatDate(b.date)), trailing: Text(dollars(b.cents))),
          const SizedBox(height: 16),
          FilledButton(
            onPressed: m == null || preview.isEmpty ? null : () => Navigator.pop(context, m),
            child: const Text('Use these columns'),
          ),
        ],
      ),
    );
  }
}
