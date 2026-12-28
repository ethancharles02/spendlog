import 'package:flutter/material.dart';

import 'db.dart';
import 'incomes_page.dart';
import 'logic.dart';
import 'main.dart' show AccountButton, pushPage, shownTab;
import 'month_bar.dart';
import 'purchases_page.dart' show askText, PurchasesPage;
import 'spending_page.dart';
import 'spinner.dart';

enum BudgetSort {
  spent('Amount spent'),
  over('Over budget'),
  name('Name');

  const BudgetSort(this.label);
  final String label;
}

/// Compares two categories. For [BudgetSort.over], categories without a budget are always last.
int Function(Category, Category) sortCategories(
  BudgetSort sort, {
  required bool descending,
  required int Function(Category) spent,
  required int? Function(Category) budget,
}) {
  int name(Category a, Category b) => a.name.toLowerCase().compareTo(b.name.toLowerCase());
  int flip(int order) => descending ? -order : order;
  return (a, b) {
    final order = switch (sort) {
      BudgetSort.name => flip(name(a, b)),
      BudgetSort.over => switch ((budget(a), budget(b))) {
        (final x?, final y?) => flip((spent(a) - x).compareTo(spent(b) - y)),
        (final x, final y) => (x == null ? 1 : 0) - (y == null ? 1 : 0),
      },
      BudgetSort.spent => 0,
    };
    if (order != 0) return order;
    final bySpent = flip(spent(a).compareTo(spent(b)));
    return bySpent != 0 ? bySpent : name(a, b);
  };
}

// The sort and direction start as highest spending first each time the app opens.
var _sort = BudgetSort.spent;
var _descending = true;

// Kept outside the widget so they survive switching tabs. In whole-year mode, _month is January.
DateTime _month = thisMonth();
var _wholeYear = false;

/// Spending per category for one month or one year, against each category's monthly budget.
class BudgetPage extends StatefulWidget {
  const BudgetPage({super.key});

  @override
  State<BudgetPage> createState() => _BudgetPageState();
}

class _BudgetPageState extends State<BudgetPage> {
  late final AppLifecycleListener _lifecycle;
  List<Category> _categories = [];
  Map<int?, int> _totals = {};
  Map<(int, int), int> _monthBudgets = {};
  List<Income> _incomes = [];
  bool _loaded = false, _failed = false;
  String _profile = profileId; // the profile of the shown data

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onResume: _loadIfShown);
    shownTab.addListener(_loadIfShown);
    remoteChanges.addListener(_loadIfShown);
    _load();
  }

  void _loadIfShown() {
    if (shownTab.value != 1) return;
    // A change on another page or tab shows at once.
    _loaded && _profile == profileId ? afterSave(_load) : _load();
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    shownTab.removeListener(_loadIfShown);
    remoteChanges.removeListener(_loadIfShown);
    super.dispose();
  }

  int _newest = 0; // only the newest load shows, so a slow older one cannot show another month or profile

  Future<void> _refresh() {
    askServerAgain();
    return _load();
  }

  Future<void> _load() async {
    final load = ++_newest;
    watchProfile();
    if (_profile != profileId) {
      setState(() {
        _profile = profileId;
        _loaded = false;
      });
    }
    final List<Category> c;
    final Map<int?, int> t;
    final Map<(int, int), int> b;
    final List<Income> i;
    try {
      await importNotifications();
      (c, t, b, i) = (
        await categories(),
        await totals(_month, periodEnd(_month, _wholeYear)),
        await monthBudgets(),
        await incomes(),
      );
    } catch (e) {
      if (!mounted) return;
      if (loadFailed(e)) {
        _load();
      } else {
        setState(() => _failed = true);
      }
      return;
    }
    if (!mounted || load != _newest) return;
    setState(() {
      _categories = c;
      _totals = t;
      _monthBudgets = b;
      _incomes = i;
      _loaded = true;
      _failed = false;
    });
  }

  /// The shown months. A current year counts only the months up to this one.
  List<int> get _monthKeys {
    if (!_wholeYear) return [monthKey(_month)];
    final now = DateTime.now();
    return monthRange(_month.year * 100 + 1, _month.year == now.year ? monthKey(now) : _month.year * 100 + 12);
  }

  /// The budget of a category over the shown months: each month's own budget, else the default.
  int? _budget(Category c) {
    final values = [for (final m in _monthKeys) _monthBudgets[(c.id, m)] ?? c.budgetCents].nonNulls;
    return values.isEmpty ? null : values.reduce((a, b) => a + b);
  }

  Future<void> _editBudget(Category c) async {
    final key = monthKey(_month);
    final current = _monthBudgets[(c.id, key)] ?? c.budgetCents;
    final text = await askText(
      context,
      '${c.name} budget for ${formatMonth(_month)}',
      current == null ? '' : (current / 100).toStringAsFixed(2),
      prefix: r'$ ',
      hint: 'Leave empty to use the default budget',
      valid: (s) => s.trim().isEmpty || typedCents(s) != null,
    );
    if (text == null) return;
    final cents = typedCents(text);
    // A value equal to the default is not stored, so the month keeps following the default.
    await setMonthBudget(c.id, key, cents == c.budgetCents ? null : cents);
    afterSave(_load);
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final spent = _totals.values.fold(0, (a, b) => a + b);
    final budget = _categories.fold(0, (a, c) => a + (_budget(c) ?? 0));
    final uncategorized = _totals[null] ?? 0;
    final order = sortCategories(_sort, descending: _descending, spent: (c) => _totals[c.id] ?? 0, budget: _budget);
    // Show categories with spending or a budget.
    final shown = _categories.where((c) => (_totals[c.id] ?? 0) != 0 || _budget(c) != null).toList()..sort(order);
    final hidden = _categories.where((c) => !shown.contains(c)).toList()..sort(order);
    final bar = monthBar(
      context,
      _month,
      (m, year) {
        setState(() {
          _month = m;
          _wholeYear = year;
          _loaded = false;
        });
        _load();
      },
      wholeYear: _wholeYear,
      allowYear: true,
    );

    return Scaffold(
      appBar: AppBar(
        titleSpacing: 4,
        title: bar.title,
        actions: [
          ...bar.actions,
          sortMenu(
            _sort,
            {for (final s in BudgetSort.values) s: s.label},
            descending: _descending,
            onSort: (s) => setState(() {
              _sort = s;
              _descending = s != BudgetSort.name; // names start at A, amounts at the highest
            }),
            onDirection: (down) => setState(() => _descending = down),
          ),
          const AccountButton(),
        ],
      ),
      body: !_loaded
          // Pull down to try again if the load failed.
          ? RefreshIndicator(
              onRefresh: _refresh,
              child: ListView(
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 160),
                    child: Loading(
                      failed: _failed,
                      retry: () {
                        setState(() => _failed = false);
                        _load();
                      },
                    ),
                  ),
                ],
              ),
            )
          : RefreshIndicator(
              onRefresh: _refresh,
              child: ListView(
                children: [
                  ListTile(
                    title: Text(dollars(spent), style: text.headlineMedium),
                    subtitle: Text(
                      budget > 0
                          ? 'spent of ${dollars(budget)} budgeted'
                          : 'spent. Set default budgets in the Profile menu',
                    ),
                    trailing: const Icon(Icons.pie_chart_outline, semanticLabel: 'Show a pie chart'),
                    onTap: _openChart,
                  ),
                  _incomeTile(spent),
                  if (uncategorized != 0)
                    ListTile(
                      leading: Icon(Icons.help_outline, color: colors.error),
                      title: const Text('Uncategorized'),
                      subtitle: const Text('Tap to pick categories'),
                      trailing: _amount('${dollars(uncategorized)} spent', text.titleMedium),
                      onTap: () => _openList('Uncategorized', null),
                    ),
                  const Divider(),
                  for (final c in shown) _categoryTile(c, _totals[c.id] ?? 0),
                  if (hidden.isNotEmpty)
                    ExpansionTile(
                      title: Text('No spending (${hidden.length})'),
                      children: [for (final c in hidden) _categoryTile(c, 0)],
                    ),
                ],
              ),
            ),
    );
  }

  /// An amount at the end of a row. Leaves room for the name with a large font.
  Widget _amount(String amount, TextStyle? style) => ConstrainedBox(
    constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * 0.45),
    child: FittedBox(
      fit: BoxFit.scaleDown,
      child: Text(amount, style: style),
    ),
  );

  /// Income for the shown period, compared with the budget and the spending.
  Widget _incomeTile(int spent) {
    final income = periodIncome(_incomes, _monthKeys);
    return ListTile(
      leading: const Icon(Icons.payments_outlined),
      title: const Text('Income'),
      trailing: Text(dollars(income), style: Theme.of(context).textTheme.titleMedium),
      subtitle: Text.rich(
        TextSpan(
          children: [
            const TextSpan(text: 'After spending: '),
            TextSpan(
              text: signedDollars(income - spent),
              style: TextStyle(color: netColor(context, income - spent)),
            ),
          ],
        ),
      ),
      onTap: _wholeYear
          ? null
          : () async {
              await pushPage(context, IncomesPage(month: _month));
              afterSave(_load);
            },
    );
  }

  Future<void> _openChart() => pushPage(
    context,
    SpendingPage(
      period: _wholeYear ? '${_month.year}' : formatMonth(_month),
      totals: _totals,
      categories: _categories,
      load: () async => (await totals(_month, periodEnd(_month, _wholeYear)), await categories()),
      openCategory: _openList,
    ),
  );

  /// Shows the purchases of one category, or of no category, in the shown period.
  Future<void> _openList(String title, int? categoryId) async {
    await pushPage(
      context,
      PurchasesPage(
        only: (
          title: title,
          load: () async => [
            for (final p in await purchases(_month, periodEnd(_month, _wholeYear)))
              if (p.categoryId == categoryId) p,
          ],
        ),
      ),
    );
    afterSave(_load);
  }

  Widget _categoryTile(Category c, int spent) {
    final colors = Theme.of(context).colorScheme;
    final budget = _budget(c);
    final over = budget != null && spent > budget;
    return ListTile(
      title: Text(c.name),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _amount(
            budget == null ? '${dollars(spent)} spent' : '${dollars(spent)} / ${dollars(budget)}',
            over ? TextStyle(color: colors.error, fontWeight: FontWeight.bold) : null,
          ),
          if (!_wholeYear)
            IconButton(
              tooltip: 'Budget of this month',
              icon: const Icon(Icons.edit_outlined),
              onPressed: () => _editBudget(c),
            ),
        ],
      ),
      subtitle: budget == null
          ? null
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const SizedBox(height: 6),
                LinearProgressIndicator(
                  value: (spent >= budget ? 1.0 : spent / budget).clamp(0.0, 1.0), // a $0 budget is full
                  color: over ? colors.error : null,
                  semanticsLabel: '${c.name} budget used',
                ),
                const SizedBox(height: 4),
                Text(
                  over ? 'Over by ${dollars(spent - budget)}' : '${dollars(budget - spent)} left',
                  style: over ? TextStyle(color: colors.error) : null,
                ),
              ],
            ),
      onTap: () => _openList(c.name, c.id),
    );
  }
}
