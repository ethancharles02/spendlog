import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';

/// Multi-select for a list: tap to toggle, or touch and hold then drag to select a range.
/// The list scrolls while the finger is near its top or bottom edge.
/// Put [selectionScroll] and [selectionListKey] on the ListView, wrap it in [selectionGestures],
/// and wrap the row at index i of [rowIds] in [selectableRow].
mixin DragSelect<W extends StatefulWidget> on State<W> {
  final selected = <int>{};
  final selectionScroll = ScrollController();
  final selectionListKey = GlobalKey();

  /// The ids of the selectable rows, in the order that the list shows them.
  List<int> get rowIds;

  // Rows between the held row and the finger are added, or removed if the held row was selected.
  int? _dragStart; // the id of the held row, not its index: the list can reload during a drag
  Offset _dragAt = Offset.zero;
  Timer? _autoScroll;
  Set<int> _dragBase = {};
  bool _dragAdds = true;

  @override
  void dispose() {
    _autoScroll?.cancel();
    selectionScroll.dispose();
    super.dispose();
  }

  void toggle(int id) => setState(() => selected.remove(id) || selected.add(id));

  Widget selectableRow(int index, Widget row) => MetaData(
    metaData: index,
    behavior: HitTestBehavior.translucent,
    // A screen reader cannot drag, so its long press selects the one row.
    child: Semantics(onLongPress: () => toggle(rowIds[index]), child: row),
  );

  Widget selectionGestures(Widget list) => GestureDetector(
    onLongPressStart: _dragStarted,
    onLongPressMoveUpdate: (d) => _dragTo(_dragAt = d.globalPosition),
    onLongPressEnd: (_) => _dragEnded(),
    excludeFromSemantics: true,
    child: list,
  );

  int? _rowAt(Offset global) {
    final result = HitTestResult();
    WidgetsBinding.instance.hitTestInView(result, global, View.of(context).viewId);
    return result.path.map((e) => e.target).whereType<RenderMetaData>().firstOrNull?.metaData as int?;
  }

  void _dragStarted(LongPressStartDetails d) {
    final i = _rowAt(d.globalPosition);
    if (i == null) return;
    HapticFeedback.selectionClick();
    _dragStart = rowIds[i];
    _dragBase = {...selected};
    _dragAdds = !selected.contains(rowIds[i]);
    _dragAt = d.globalPosition;
    _dragTo(_dragAt);
    _autoScroll = Timer.periodic(const Duration(milliseconds: 16), (_) => _scrollNearEdge());
  }

  void _dragEnded() {
    _dragStart = null;
    _autoScroll?.cancel();
    _autoScroll = null;
  }

  /// Scrolls while the finger is near the top or bottom edge of the list, faster closer to the edge.
  void _scrollNearEdge() {
    final box = selectionListKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !selectionScroll.hasClients) return;
    const edge = 80.0;
    final at = box.globalToLocal(_dragAt), height = box.size.height;
    final speed = (at.dy < edge ? at.dy - edge : (at.dy > height - edge ? at.dy - height + edge : 0.0)).clamp(
      -edge,
      edge,
    );
    if (speed == 0) return;
    final p = selectionScroll.position;
    selectionScroll.jumpTo((p.pixels + speed / 4).clamp(p.minScrollExtent, p.maxScrollExtent));
    // A finger past the list's edge selects up to the row at that edge.
    _dragTo(box.localToGlobal(Offset(at.dx, at.dy.clamp(1, height - 1))));
  }

  void _dragTo(Offset global) {
    final start = _dragStart == null ? -1 : rowIds.indexOf(_dragStart!), end = _rowAt(global);
    if (start == -1 || end == null || end >= rowIds.length) return;
    final ids = rowIds.sublist(min(start, end), max(start, end) + 1);
    setState(() {
      selected
        ..clear()
        ..addAll(_dragBase);
      _dragAdds ? selected.addAll(ids) : selected.removeAll(ids);
    });
    // Unselecting everything ends the selection, so moving back does not select again.
    if (selected.isEmpty) _dragEnded();
  }
}
