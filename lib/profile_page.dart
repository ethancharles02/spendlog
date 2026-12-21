import 'package:flutter/material.dart';

import 'db.dart';
import 'incomes_page.dart';
import 'logic.dart';
import 'purchases_page.dart' show askText, PurchasesPage;

/// Settings. Each entry opens its own page.
class ProfilePage extends StatelessWidget {
  const ProfilePage({super.key});

  @override
  Widget build(BuildContext context) {
    Widget entry(IconData icon, String title, Widget page) => ListTile(
      leading: Icon(icon),
      title: Text(title),
      trailing: const Icon(Icons.chevron_right),
      onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => page)),
    );
    return Scaffold(
      appBar: AppBar(title: const Text('Profile')),
      body: ListView(
        children: [
          entry(Icons.category_outlined, 'Manage categories', const CategoriesPage()),
          entry(Icons.savings_outlined, 'Budgets and income', const BudgetSettingsPage()),
        ],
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

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final (c, i) = (await categories(), await incomes());
    if (!mounted) return;
    setState(() {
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
    _load();
  }

  Future<void> _editBudget(Category c) async {
    final current = c.budgetCents;
    final text = await askText(
      context,
      '${c.name} default budget',
      current == null ? '' : (current / 100).toStringAsFixed(2),
      prefix: r'$ ',
      hint: 'Leave empty for no budget',
    );
    if (text == null) return;
    final value = double.tryParse(text.replaceAll(RegExp(r'[$,\s]'), ''));
    await setDefaultBudget(c.id, value == null || value <= 0 ? null : (value * 100).round());
    _load();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final income = _incomes.fold(0, (a, i) => a + i.cents);
    final budget = _categories.fold(0, (a, c) => a + (c.budgetCents ?? 0));
    final heading = TextStyle(color: colors.primary);
    return Scaffold(
      appBar: AppBar(title: const Text('Budgets and income')),
      body: ListView(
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
            trailing: IconButton(tooltip: 'Add monthly income', icon: const Icon(Icons.add), onPressed: _addIncome),
          ),
          for (final i in _incomes) incomeTile(context, i, _load),
          if (_incomes.isEmpty) const ListTile(title: Text('None. Tap + to add one.')),
          const Divider(),
          ListTile(
            title: Text('Category budgets', style: heading),
            subtitle: const Text(
              'Used for each month that does not have its own budget. A change also removes the own budgets of this month and later months.',
            ),
          ),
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

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final c = await categories();
    if (!mounted) return;
    setState(() => _categories = c);
  }

  /// Asks for a category name. Returns null when cancelled, empty, or already used by another category.
  Future<String?> _askName(String title, [Category? current, String? hint]) async {
    final name = (await askText(context, title, current?.name ?? '', hint: hint))?.trim();
    if (name == null || name.isEmpty || name == current?.name) return null;
    if (_categories.any((c) => c.id != current?.id && c.name.toLowerCase() == name.toLowerCase())) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$name already exists.')));
      return null;
    }
    return name;
  }

  Future<void> _add() async {
    final name = await _askName('New category');
    if (name == null) return;
    await addCategory(name);
    _load();
  }

  Future<void> _rename(Category c) async {
    final count = await purchaseCount(c.id);
    if (!mounted) return;
    final name = await _askName('Rename ${c.name}', c, 'This changes $count ${count == 1 ? 'purchase' : 'purchases'}');
    if (name == null) return;
    await renameCategory(c.id, name);
    _load();
  }

  Future<void> _delete(Category c) async {
    final count = await purchaseCount(c.id);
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
      await Navigator.push(
        context,
        MaterialPageRoute(builder: (_) => PurchasesPage(only: (title: c.name, test: (p) => p.categoryId == c.id))),
      );
      return _delete(c); // Asks again with the purchases that are left.
    }
    await deleteCategory(c.id, choice.id);
    _load();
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
      body: ListView(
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
