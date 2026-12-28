import 'package:flutter/material.dart';

import 'logic.dart';

DateTime thisMonth() => DateTime(DateTime.now().year, DateTime.now().month);

/// The end (exclusive) of the month that starts at [month], or of its whole year.
DateTime periodEnd(DateTime month, bool wholeYear) =>
    wholeYear ? DateTime(month.year + 1) : DateTime(month.year, month.month + 1);

typedef OnPeriod = void Function(DateTime month, bool wholeYear);

/// AppBar title and arrows for picking a month, or a whole year when [allowYear].
/// In whole-year mode, [month] is January of that year.
({Widget title, List<Widget> actions}) monthBar(
  BuildContext context,
  DateTime month,
  OnPeriod onChanged, {
  bool wholeYear = false,
  bool allowYear = false,
}) {
  final now = thisMonth();
  return (
    title: TextButton.icon(
      style: TextButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 8)),
      onPressed: () async {
        final picked = await showDialog<({DateTime month, bool wholeYear})>(
          context: context,
          builder: (_) => MonthPicker(initial: month, wholeYear: wholeYear, allowYear: allowYear),
        );
        if (picked != null) onChanged(picked.month, picked.wholeYear);
      },
      icon: const Icon(Icons.arrow_drop_down),
      iconAlignment: IconAlignment.end,
      // Smaller on a narrow screen, where the buttons leave little room.
      label: FittedBox(
        fit: BoxFit.scaleDown,
        child: Text(wholeYear ? '${month.year}' : formatMonth(month), style: Theme.of(context).textTheme.titleLarge),
      ),
    ),
    actions: [
      IconButton(
        tooltip: wholeYear ? 'Previous year' : 'Previous month',
        icon: const Icon(Icons.chevron_left),
        onPressed: () =>
            onChanged(wholeYear ? DateTime(month.year - 1) : DateTime(month.year, month.month - 1), wholeYear),
      ),
      IconButton(
        tooltip: wholeYear ? 'Next year' : 'Next month',
        icon: const Icon(Icons.chevron_right),
        onPressed: (wholeYear ? month.year == now.year : month == now)
            ? null
            : () => onChanged(wholeYear ? DateTime(month.year + 1) : DateTime(month.year, month.month + 1), wholeYear),
      ),
    ],
  );
}

/// AppBar button for a menu with the sorts and the two directions, with a check mark at the current ones.
Widget sortMenu<T>(
  T sort,
  Map<T, String> labels, {
  required bool descending,
  required ValueChanged<T> onSort,
  required ValueChanged<bool> onDirection,
}) => PopupMenuButton<VoidCallback>(
  tooltip: 'Sort',
  icon: const Icon(Icons.sort),
  onSelected: (choose) => choose(),
  itemBuilder: (_) => [
    for (final MapEntry(key: s, value: label) in labels.entries)
      CheckedPopupMenuItem(value: () => onSort(s), checked: s == sort, child: Text(label)),
    const PopupMenuDivider(),
    for (final (down, label) in [(false, 'Ascending'), (true, 'Descending')])
      CheckedPopupMenuItem(value: () => onDirection(down), checked: down == descending, child: Text(label)),
  ],
);

/// A year with arrows above a grid of its 12 months. Future months are disabled.
/// Pops `(month: m, wholeYear: false)`, or `(month: January, wholeYear: true)` for the whole year.
class MonthPicker extends StatefulWidget {
  const MonthPicker({super.key, required this.initial, this.wholeYear = false, this.allowYear = false});
  final DateTime initial;
  final bool wholeYear;
  final bool allowYear;

  @override
  State<MonthPicker> createState() => _MonthPickerState();
}

class _MonthPickerState extends State<MonthPicker> {
  late int _year = widget.initial.year;

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    Widget name(int m) => FittedBox(fit: BoxFit.scaleDown, child: Text(months[m - 1])); // fits with a large font
    void pick(DateTime m, bool wholeYear) => Navigator.pop(context, (month: m, wholeYear: wholeYear));
    final yearPicked = widget.wholeYear && widget.initial.year == _year;
    return AlertDialog(
      title: Row(
        children: [
          IconButton(
            tooltip: 'Previous year',
            icon: const Icon(Icons.chevron_left),
            onPressed: () => setState(() => _year--),
          ),
          Expanded(child: Text('$_year', textAlign: TextAlign.center)),
          IconButton(
            tooltip: 'Next year',
            icon: const Icon(Icons.chevron_right),
            onPressed: _year < now.year ? () => setState(() => _year++) : null,
          ),
        ],
      ),
      content: SizedBox(
        width: 300,
        child: GridView.count(
          shrinkWrap: true,
          crossAxisCount: 3,
          childAspectRatio: 2,
          children: [
            for (var m = 1; m <= 12; m++)
              Padding(
                padding: const EdgeInsets.all(4),
                child: !widget.wholeYear && DateTime(_year, m) == widget.initial
                    ? FilledButton(onPressed: () => pick(DateTime(_year, m), false), child: name(m))
                    : TextButton(
                        onPressed: DateTime(_year, m).isAfter(now) ? null : () => pick(DateTime(_year, m), false),
                        child: name(m),
                      ),
              ),
          ],
        ),
      ),
      actions: [
        if (widget.allowYear)
          yearPicked
              ? FilledButton(onPressed: () => pick(DateTime(_year), true), child: const Text('Whole year'))
              : TextButton(onPressed: () => pick(DateTime(_year), true), child: const Text('Whole year')),
      ],
    );
  }
}
