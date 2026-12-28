import 'package:flutter/material.dart';

import 'db.dart';
import 'logic.dart';
import 'main.dart' show say;
import 'spinner.dart';

/// Asks for an income amount and note. Returns null when cancelled. OK works only with an amount more than zero.
Future<({int cents, String note})?> askIncome(BuildContext context, String title, [Income? current]) async {
  final amount = TextEditingController(text: current == null ? '' : (current.cents / 100).toStringAsFixed(2));
  final note = TextEditingController(text: current?.note ?? '');
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      scrollable: true, // room for both fields above the keyboard with a large font
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: amount,
            autofocus: true,
            decoration: const InputDecoration(labelText: 'Amount', prefixText: r'$ '),
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
          ),
          TextField(
            controller: note,
            decoration: const InputDecoration(labelText: 'Note (optional)'),
            textCapitalization: TextCapitalization.sentences,
          ),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
        ListenableBuilder(
          listenable: amount,
          builder: (_, _) => TextButton(
            onPressed: (typedCents(amount.text) ?? 0) > 0 ? () => Navigator.pop(ctx, true) : null,
            child: const Text('OK'),
          ),
        ),
      ],
    ),
  );
  return ok == true ? (cents: typedCents(amount.text)!, note: note.text.trim()) : null;
}

/// Green for a gain, red for a loss, the normal text color for zero.
Color? netColor(BuildContext context, int cents) {
  if (cents == 0) return null;
  if (cents < 0) return Theme.of(context).colorScheme.error;
  return Theme.of(context).brightness == Brightness.dark ? Colors.green.shade300 : Colors.green.shade800;
}

/// A row for one income. Tap to edit, or use the bin to delete.
Widget incomeTile(BuildContext context, Income i, VoidCallback onChanged) => ListTile(
  title: Text(i.note.isEmpty ? 'Income' : i.note),
  trailing: Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Text(dollars(i.cents)),
      IconButton(
        tooltip: 'Delete income',
        icon: const Icon(Icons.delete_outline),
        onPressed: () async {
          final profile = profileId;
          await deleteIncome(i.id);
          onChanged();
          say(
            'Deleted ${i.note.isEmpty ? 'income' : i.note}.',
            action: SnackBarAction(
              label: 'Undo',
              onPressed: () async {
                if (profile != profileId) return;
                await saveIncome(id: i.id, month: i.month, cents: i.cents, note: i.note);
                onChanged();
              },
            ),
          );
        },
      ),
    ],
  ),
  onTap: () async {
    final r = await askIncome(context, 'Edit income', i);
    if (r == null) return;
    await saveIncome(id: i.id, month: i.month, cents: r.cents, note: r.note);
    onChanged();
  },
);

/// The incomes of one month: the default incomes, and one-time incomes that you can add, edit and delete.
class IncomesPage extends StatefulWidget {
  const IncomesPage({super.key, required this.month});
  final DateTime month;

  @override
  State<IncomesPage> createState() => _IncomesPageState();
}

class _IncomesPageState extends State<IncomesPage> {
  List<Income> _incomes = [];
  bool _loaded = false, _failed = false;

  int get _key => monthKey(widget.month);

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
    final List<Income> i;
    try {
      i = await incomes();
    } catch (e) {
      if (loadFailed(e) && mounted) return _load();
      if (mounted) setState(() => _failed = true);
      return;
    }
    if (!mounted || load != _newest) return;
    setState(() {
      _loaded = true;
      _incomes = i;
    });
  }

  Future<void> _add() async {
    final r = await askIncome(context, 'One-time income');
    if (r == null) return;
    await saveIncome(month: _key, cents: r.cents, note: r.note);
    afterSave(_load);
  }

  @override
  Widget build(BuildContext context) {
    final primary = TextStyle(color: Theme.of(context).colorScheme.primary);
    final defaults = _incomes.where((i) => i.month == null);
    final oneTime = _incomes.where((i) => i.month == _key);
    return Scaffold(
      appBar: AppBar(title: Text('Income for ${formatMonth(widget.month)}')),
      floatingActionButton: FloatingActionButton(
        tooltip: 'Add one-time income',
        onPressed: _add,
        child: const Icon(Icons.add),
      ),
      body: !_loaded
          ? Loading(failed: _failed, retry: _retry)
          : ListView(
              padding: const EdgeInsets.only(bottom: 88),
              children: [
                ListTile(
                  title: Text('Every month', style: primary),
                  subtitle: const Text('Change these in the Profile menu, in Budgets and income.'),
                ),
                for (final i in defaults)
                  ListTile(title: Text(i.note.isEmpty ? 'Income' : i.note), trailing: Text(dollars(i.cents))),
                if (defaults.isEmpty) const ListTile(title: Text('None')),
                const Divider(),
                ListTile(title: Text('This month only', style: primary)),
                for (final i in oneTime) incomeTile(context, i, () => afterSave(_load)),
                if (oneTime.isEmpty) const ListTile(title: Text('None. Tap + to add one.')),
              ],
            ),
    );
  }
}
