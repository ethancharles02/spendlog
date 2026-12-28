import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';

import 'db.dart';
import 'logic.dart';

/// Slice colors, largest category first. Each one differs from its neighbors for color-blind people too.
const _light = [
  Color(0xFF257DE0),
  Color(0xFFD9541A),
  Color(0xFF00977A),
  Color(0xFFB07A00),
  Color(0xFFD9568F),
  Color(0xFF008A17),
  Color(0xFF6A4CE2),
  Color(0xFFEC4647),
];
const _dark = [
  Color(0xFF338CED),
  Color(0xFFE76624),
  Color(0xFF00A888),
  Color(0xFFD28E05),
  Color(0xFFE24D8B),
  Color(0xFF0AAC23),
  Color(0xFF9887EF),
  Color(0xFFEB6263),
];

typedef Spending = ({int? id, String name, int cents});

/// The spending per category, highest first. The first [own] rows get their own slice, and the other rows above zero
/// share one. A category with more refunds than purchases has no slice.
({List<Spending> rows, int own, int sliced}) spendingRows(Map<int?, int> totals, List<Category> categories) {
  final names = {for (final c in categories) c.id: c.name};
  final rows = [
    for (final MapEntry(key: id, value: cents) in totals.entries)
      if (cents != 0) (id: id, name: id == null ? 'Uncategorized' : names[id] ?? 'Deleted category', cents: cents),
  ]..sort((a, b) => b.cents != a.cents ? b.cents.compareTo(a.cents) : a.name.compareTo(b.name));
  final sliced = rows.where((r) => r.cents > 0).length;
  return (rows: rows, own: sliced <= _light.length ? sliced : _light.length - 1, sliced: sliced);
}

/// A pie chart of the spending by category, with every category in a list below it.
class SpendingPage extends StatefulWidget {
  const SpendingPage({
    super.key,
    required this.period,
    required this.totals,
    required this.categories,
    required this.load,
    required this.openCategory,
  });

  /// The shown month or year, for the title.
  final String period;
  final Map<int?, int> totals;
  final List<Category> categories;
  final Future<(Map<int?, int>, List<Category>)> Function() load;
  final Future<void> Function(String name, int? id) openCategory;

  @override
  State<SpendingPage> createState() => _SpendingPageState();
}

class _SpendingPageState extends State<SpendingPage> {
  late var _totals = widget.totals;
  late var _categories = widget.categories;
  int? _picked; // the tapped slice

  @override
  void initState() {
    super.initState();
    remoteChanges.addListener(_load);
  }

  @override
  void dispose() {
    remoteChanges.removeListener(_load);
    super.dispose();
  }

  int _newest = 0; // a slow older load must not undo a newer change

  Future<void> _load() async {
    final load = ++_newest;
    try {
      final (t, c) = await widget.load();
      if (!mounted || load != _newest) return;
      setState(() {
        _totals = t;
        _categories = c;
        _picked = null; // the slices can have another order now
      });
    } catch (e) {
      loadFailed(e); // closes this page when the shared profile is gone
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme, text = Theme.of(context).textTheme;
    final palette = Theme.of(context).brightness == Brightness.dark ? _dark : _light;
    final (:rows, :own, :sliced) = spendingRows(_totals, _categories);
    final all = rows.take(sliced).fold(0, (a, r) => a + r.cents);
    final slices = [
      for (final r in rows.take(own)) (name: r.name, cents: r.cents),
      if (sliced > own)
        (name: '${sliced - own} smaller categories', cents: rows.take(sliced).skip(own).fold(0, (a, r) => a + r.cents)),
    ];
    Color color(int i) => i < own ? palette[i] : colors.outline;
    String share(int cents) {
      final percent = cents * 100 / all;
      return percent < 1 ? '<1%' : '${percent.round()}%';
    }

    final picked = _picked == null ? null : slices.elementAtOrNull(_picked!);
    final net = _totals.values.fold(0, (a, b) => a + b);
    return Scaffold(
      appBar: AppBar(
        title: FittedBox(fit: BoxFit.scaleDown, child: Text('Spending in ${widget.period}')),
      ),
      body: ListView(
        children: [
          if (slices.isEmpty)
            const Padding(
              padding: EdgeInsets.all(32),
              child: Center(child: Text('No spending.')),
            )
          else
            SizedBox(
              height: 280,
              child: Stack(
                alignment: Alignment.center,
                children: [
                  // The list below has the same numbers for a screen reader.
                  ExcludeSemantics(
                    child: PieChart(
                      PieChartData(
                        startDegreeOffset: -90,
                        sectionsSpace: 2,
                        centerSpaceRadius: 76,
                        pieTouchData: PieTouchData(
                          touchCallback: (event, response) {
                            if (event is! FlTapUpEvent) return;
                            final i = response?.touchedSection?.touchedSectionIndex ?? -1;
                            setState(() => _picked = i < 0 || i == _picked ? null : i);
                          },
                        ),
                        sections: [
                          for (final (i, s) in slices.indexed)
                            PieChartSectionData(
                              value: s.cents.toDouble(),
                              color: color(i),
                              radius: i == _picked ? 52 : 44,
                              showTitle: false,
                            ),
                        ],
                      ),
                    ),
                  ),
                  IgnorePointer(
                    child: SizedBox(
                      width: 124,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(dollars(picked?.cents ?? net), style: text.titleLarge),
                          ),
                          Text(
                            picked == null ? 'spent' : '${share(picked.cents)} · ${picked.name}',
                            style: text.bodySmall,
                            textAlign: TextAlign.center,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          for (final (i, r) in rows.indexed)
            ListTile(
              leading: Icon(Icons.circle, size: 16, color: i < sliced ? color(i) : Colors.transparent),
              minLeadingWidth: 16,
              title: Text(r.name),
              subtitle: i < sliced
                  ? Text(share(r.cents))
                  : Text(slices.isEmpty ? 'Refunds' : 'Refunds, not in the chart'),
              trailing: Text(dollars(r.cents), style: text.titleMedium),
              onTap: () async {
                await widget.openCategory(r.name, r.id);
                afterSave(_load);
              },
            ),
        ],
      ),
    );
  }
}
