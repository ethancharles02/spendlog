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
      onPressed: () async {
        final picked = await showDialog<({DateTime month, bool wholeYear})>(
          context: context,
          builder: (_) => MonthPicker(initial: month, wholeYear: wholeYear, allowYear: allowYear),
        );
        if (picked != null) onChanged(picked.month, picked.wholeYear);
      },
      icon: const Icon(Icons.arrow_drop_down),
      iconAlignment: IconAlignment.end,
      label: Text(wholeYear ? '${month.year}' : formatMonth(month), style: Theme.of(context).textTheme.titleLarge),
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
                    ? FilledButton(onPressed: () => pick(DateTime(_year, m), false), child: Text(months[m - 1]))
                    : TextButton(
                        onPressed: DateTime(_year, m).isAfter(now) ? null : () => pick(DateTime(_year, m), false),
                        child: Text(months[m - 1]),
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
