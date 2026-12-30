import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'db.dart';
import 'drag_select.dart';
import 'logic.dart';
import 'main.dart' show AccountButton, onLayer, platform, say, shownTab;
import 'month_bar.dart';
import 'receipt.dart';
import 'spinner.dart';

enum PurchaseSort {
  date('Date'),
  resolved('Resolved'),
  amount('Amount');

  const PurchaseSort(this.label);
  final String label;
}

/// Ascending: oldest first; unresolved before resolved (then by date); or smallest amount first.
int Function(Purchase, Purchase) sortPurchases(PurchaseSort sort, {required bool descending}) {
  int ascending(Purchase a, Purchase b) => switch (sort) {
    PurchaseSort.date => a.time.compareTo(b.time),
    PurchaseSort.resolved => a.resolved != b.resolved ? (a.resolved ? 1 : -1) : a.time.compareTo(b.time),
    PurchaseSort.amount => a.cents.compareTo(b.cents),
  };
  return descending ? (a, b) => ascending(b, a) : ascending;
}

// Kept outside the widget so they survive switching tabs. They reset when the app starts.
DateTime _month = thisMonth();
var _sort = PurchaseSort.date;
var _descending = true;

class PurchasesPage extends StatefulWidget {
  const PurchasesPage({super.key, this.only});

  /// When set, shows the purchases that `load` returns, under `title`, with no month selector.
  final ({String title, Future<List<Purchase>> Function() load})? only;

  @override
  State<PurchasesPage> createState() => _PurchasesPageState();
}

class _PurchasesPageState extends State<PurchasesPage> with DragSelect {
  late final AppLifecycleListener _lifecycle;
  List<Purchase> _purchases = [];
  bool _loaded = false, _failed = false;
  String _profile = profileId; // the profile of the shown data
  Map<String, Vendor> _vendors = {};
  List<Category> _categories = [];
  Map<(int, int), int> _monthBudgets = {};

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onResume: _loadIfShown);
    shownTab.addListener(_loadIfShown);
    remoteChanges.addListener(_loadIfShown);
    _load();
  }

  void _loadIfShown() {
    if (widget.only == null && shownTab.value != 0) return;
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
        _purchases = [];
        _loaded = false;
      });
    }
    final month = _month;
    final List<Purchase> p;
    final Map<String, Vendor> v;
    final List<Category> c;
    final Map<(int, int), int> b;
    try {
      await importNotifications();
      updateNotice().catchError((Object e) => debugPrint('Notice not updated: $e'));
      final read = widget.only?.load ?? () => purchases(month, periodEnd(month, false));
      (p, v, c, b) = (await read(), await vendors(), await categories(), await monthBudgets());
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
      _purchases = p;
      _loaded = true;
      _failed = false;
      _vendors = v;
      _categories = c;
      _monthBudgets = b;
    });
  }

  Future<void> _edit(Purchase? p) async {
    if (p != null && !p.seen) markSeen(p.id);
    final time = await openPurchaseForm(context, purchase: p);
    // Before the first load ends, the phone's copy can miss purchases, so do not show it as the full list.
    _loaded ? afterSave(_load) : _load();
    if (time == null || !mounted || widget.only != null) return;
    final month = DateTime(time.year, time.month);
    if (month == _month) return;
    say(
      'Saved in ${formatMonth(month)}.',
      action: SnackBarAction(
        label: 'Show',
        onPressed: () {
          if (!mounted) return;
          setState(() {
            _month = month;
            _purchases = [];
            _loaded = false;
            selected.clear(); // Delete must not remove a purchase that is not on the screen
          });
          _load();
        },
      ),
    );
  }

  List<int> _shownIds = [];
  @override
  List<int> get rowIds => _shownIds;

  Future<void> _deleteSelected() async {
    final n = selected.length;
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Delete $n purchase${n == 1 ? '' : 's'}?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(context, true), child: const Text('Delete')),
        ],
      ),
    );
    if (ok != true) return;
    await deletePurchases(selected.toList());
    _dropSelected();
  }

  /// Takes the selected purchases off the list at once, then loads it again.
  void _dropSelected() {
    if (!mounted) return;
    setState(() {
      _purchases = [
        for (final p in _purchases)
          if (!selected.contains(p.id)) p,
      ];
      selected.clear();
    });
    afterSave(_load);
  }

  Future<void> _moveSelected() async {
    final moving = [
      for (final p in _purchases)
        if (selected.contains(p.id)) p,
    ];
    final others = [
      for (final p in await withSpinner(context, 'Loading profiles…', profiles))
        if (p.id != profileId) p,
    ];
    if (!mounted) return;
    if (others.isEmpty) {
      say('There are no other profiles.');
      return;
    }
    final n = moving.length;
    final to = await showDialog<String>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text('Move $n purchase${n == 1 ? '' : 's'} to'),
        children: [
          for (final p in others)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(context, p.id),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    p.id == me ? 'Your profile' : (p.name.trim().isEmpty ? 'Shared profile' : "${p.name}'s profile"),
                  ),
                  if (p.id != me && p.email != null) Text(p.email!, style: Theme.of(context).textTheme.bodySmall),
                ],
              ),
            ),
        ],
      ),
    );
    if (to == null || !mounted) return;
    try {
      await withSpinner(context, 'Moving…', () => movePurchases(moving, to));
    } catch (e) {
      debugPrint('Move failed: $e');
      say('Could not move the purchases. Try again.');
      return;
    }
    _dropSelected();
  }

  @override
  Widget build(BuildContext context) {
    final names = {for (final c in _categories) c.id: c.name};
    final colors = Theme.of(context).colorScheme;
    final only = widget.only;
    final shown = [..._purchases]..sort(sortPurchases(_sort, descending: _descending));
    final bar = monthBar(context, _month, (m, _) {
      setState(() {
        _month = m;
        _purchases = [];
        _loaded = false;
      });
      _load();
    });
    _shownIds = [for (final p in shown) p.id];
    // Budget use of each category this month. Lists from other places can span months, so they show none.
    final spent = <int, int>{};
    final budgets = <int, int>{};
    if (only == null) {
      for (final p in _purchases) {
        if (p.categoryId case final id?) spent[id] = (spent[id] ?? 0) + p.cents;
      }
      for (final c in _categories) {
        if (_monthBudgets[(c.id, monthKey(_month))] ?? c.budgetCents case final b?) budgets[c.id] = b;
      }
    }
    final allSelected = shown.every((p) => selected.contains(p.id));
    final selectBar = AppBar(
      leading: IconButton(
        tooltip: 'Cancel selection',
        icon: const Icon(Icons.close),
        onPressed: () => setState(selected.clear),
      ),
      title: Text('${selected.length} selected'),
      actions: [
        IconButton(
          tooltip: allSelected ? 'Select none' : 'Select all',
          icon: Icon(allSelected ? Icons.deselect : Icons.select_all),
          onPressed: () => setState(() => allSelected ? selected.clear() : selected.addAll(shown.map((p) => p.id))),
        ),
        if (!isLocal)
          IconButton(
            tooltip: 'Move to profile',
            icon: const Icon(Icons.drive_file_move_outline),
            onPressed: _moveSelected,
          ),
        IconButton(tooltip: 'Delete', icon: const Icon(Icons.delete_outline), onPressed: _deleteSelected),
      ],
    );
    return PopScope(
      canPop: selected.isEmpty,
      onPopInvokedWithResult: (didPop, _) => didPop ? null : setState(selected.clear),
      child: Scaffold(
        appBar: selected.isNotEmpty
            ? selectBar
            : AppBar(
                titleSpacing: only == null ? 4 : null,
                title: only == null ? bar.title : Text(only.title),
                actions: [
                  if (only == null) ...bar.actions,
                  sortMenu(
                    _sort,
                    {for (final s in PurchaseSort.values) s: s.label},
                    descending: _descending,
                    onSort: (s) => setState(() => _sort = s),
                    onDirection: (down) => setState(() => _descending = down),
                  ),
                  if (only == null) const AccountButton(),
                ],
              ),
        floatingActionButton: only != null || selected.isNotEmpty
            ? null
            : FloatingActionButton(tooltip: 'Add purchase', onPressed: () => _edit(null), child: const Icon(Icons.add)),
        body: Column(
          children: [
            Expanded(
              child: RefreshIndicator(
                onRefresh: _refresh,
                child: shown.isEmpty
                    // Scrollable, so that a pull still refreshes. The message stays in the center.
                    ? LayoutBuilder(
                        builder: (context, box) => SingleChildScrollView(
                          physics: const AlwaysScrollableScrollPhysics(),
                          child: SizedBox(
                            width: box.maxWidth,
                            height: box.maxHeight,
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                if (!_loaded)
                                  Loading(
                                    failed: _failed,
                                    retry: () {
                                      setState(() => _failed = false);
                                      _load();
                                    },
                                  )
                                else
                                  Icon(
                                    Icons.receipt_long_outlined,
                                    size: 72,
                                    color: Theme.of(context).colorScheme.outline,
                                  ),
                                const SizedBox(height: 16),
                                Text(
                                  !_loaded
                                      ? (_failed ? 'Could not load the purchases.' : 'Loading purchases…')
                                      : only != null
                                      ? 'No purchases left.'
                                      : 'No purchases in ${formatMonth(_month)}.',
                                  style: Theme.of(context).textTheme.titleMedium,
                                ),
                                if (_loaded && showsCopy) const Text('Connect to the internet to see all.'),
                              ],
                            ),
                          ),
                        ),
                      )
                    : selectionGestures(
                        ListView.separated(
                          key: selectionListKey,
                          controller: selectionScroll,
                          physics: const AlwaysScrollableScrollPhysics(), // a short list can also refresh
                          padding: const EdgeInsets.only(bottom: 88),
                          itemCount: shown.length,
                          separatorBuilder: (_, _) => const Divider(height: 1),
                          itemBuilder: (_, i) {
                            final p = shown[i];
                            final vendor = _vendors[vendorKey(p.vendor)];
                            final name = vendor?.displayName ?? p.vendor;
                            final suggested = p.categoryId == null
                                ? names[suggestCategory(p.vendor, name, _vendors.values)]
                                : null;
                            final isSelected = selected.contains(p.id);
                            final budget = budgets[p.categoryId];
                            final over = budget != null && spent[p.categoryId]! > budget;
                            return selectableRow(
                              i,
                              ListTile(
                                selected: isSelected,
                                leading: selected.isNotEmpty
                                    ? Icon(
                                        isSelected ? Icons.check_circle : Icons.radio_button_unchecked,
                                        semanticLabel: isSelected ? 'Selected' : 'Not selected',
                                      )
                                    : Badge(
                                        isLabelVisible: !p.seen,
                                        child: Icon(
                                          p.source == 'manual' ? Icons.edit_note : Icons.credit_card,
                                          semanticLabel: p.seen ? p.source : '${p.source}, new',
                                        ),
                                      ),
                                title: Text(name, style: p.seen ? null : const TextStyle(fontWeight: FontWeight.bold)),
                                subtitle: Text.rich(
                                  TextSpan(
                                    children: [
                                      TextSpan(
                                        text:
                                            '${names[p.categoryId] ?? (suggested == null ? 'Uncategorized' : 'Suggested: $suggested')} · ${formatDate(p.time)}',
                                        style: p.categoryId == null ? TextStyle(color: colors.error) : null,
                                      ),
                                      if (p.refused)
                                        TextSpan(
                                          text: '\nNot added to the shared profile',
                                          style: TextStyle(color: colors.error),
                                        ),
                                      if (p.note != null) TextSpan(text: '\n${p.note}'),
                                    ],
                                  ),
                                  maxLines: p.refused ? 3 : 2, // shortens only a long note
                                  overflow: TextOverflow.ellipsis,
                                ),
                                trailing: FittedBox(
                                  fit: BoxFit.scaleDown,
                                  child: Column(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    crossAxisAlignment: CrossAxisAlignment.end,
                                    children: [
                                      Row(
                                        children: [
                                          // Not by color only, for people who do not see the red.
                                          if (over)
                                            Padding(
                                              padding: const EdgeInsets.only(right: 4),
                                              child: Icon(
                                                Icons.warning_amber,
                                                size: 16,
                                                color: colors.error,
                                                semanticLabel: 'Over budget',
                                              ),
                                            ),
                                          Text(
                                            dollars(p.cents),
                                            style: Theme.of(context).textTheme.titleMedium?.copyWith(
                                              color: over
                                                  ? colors.error
                                                  : p.cents < 0
                                                  ? colors.tertiary
                                                  : null,
                                            ),
                                          ),
                                        ],
                                      ),
                                      if (budget != null)
                                        Padding(
                                          padding: const EdgeInsets.symmetric(vertical: 4),
                                          child: SizedBox(
                                            width: 64,
                                            child: LinearProgressIndicator(
                                              value: budget <= 0 ? 1 : (spent[p.categoryId]! / budget).clamp(0, 1),
                                              minHeight: 4,
                                              borderRadius: BorderRadius.circular(2),
                                              color: over ? colors.error : null,
                                              semanticsLabel: 'Budget used',
                                            ),
                                          ),
                                        ),
                                      if (p.resolved)
                                        Icon(
                                          Icons.check_circle,
                                          size: 18,
                                          color: colors.primary,
                                          semanticLabel: 'Resolved',
                                        ),
                                    ],
                                  ),
                                ),
                                onTap: () => selected.isNotEmpty ? toggle(p.id) : _edit(p),
                              ),
                            );
                          },
                        ),
                      ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Adds a purchase (when [purchase] is null, optionally pre-filled from [draft]) or edits one.
/// Opens the purchase form as a large dialog in the middle of the screen. Returns the date of a saved purchase.
Future<DateTime?> openPurchaseForm(BuildContext context, {Purchase? purchase, BankLine? draft}) => onLayer(
  PurchaseForm(purchase: purchase, draft: draft),
  (page) => showDialog(
    context: context,
    builder: (_) => Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 32),
      clipBehavior: Clip.antiAlias,
      child: page,
    ),
  ),
);

class PurchaseForm extends StatefulWidget {
  const PurchaseForm({super.key, this.purchase, this.draft});
  final Purchase? purchase;
  final BankLine? draft;

  @override
  State<PurchaseForm> createState() => _PurchaseFormState();
}

class _PurchaseFormState extends State<PurchaseForm> {
  final _form = GlobalKey<FormState>();
  late final _cents = widget.purchase?.cents ?? widget.draft?.cents;
  late final _amount = TextEditingController(text: _cents == null ? '' : (_cents / 100).toStringAsFixed(2));
  late final _vendor = TextEditingController(text: widget.purchase?.vendor ?? widget.draft?.description ?? '');
  final _displayName = TextEditingController();
  late final _note = TextEditingController(text: widget.purchase?.note ?? '');
  late bool _resolved = widget.purchase?.resolved ?? widget.draft != null; // a bank line is already confirmed
  final _nameFocus = FocusNode();
  bool _nameEdited = false; // stops the vendor field overwriting a name the user typed
  late DateTime _time = widget.purchase?.time ?? widget.draft?.date ?? DateTime.now();
  late int? _picked = widget.purchase?.categoryId;
  // The last loaded lookups show at once. _loadLookups then reloads them.
  Map<String, Vendor> _vendors = lastVendors;
  List<Category> _categories = lastCategories;
  bool _loaded = false;

  /// What the user entered, to see if closing the form loses something. A name that the app filled in does not count.
  List<Object?> get _typed => [
    _amount.text,
    _vendor.text,
    if (_nameEdited) _displayName.text,
    _note.text,
    _time,
    _picked,
    _resolved,
  ];
  late final List<Object?> _unchanged;

  Future<void> _close() async {
    if (listEquals(_typed, _unchanged)) return Navigator.pop(context);
    final discard = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Discard your changes?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Keep editing')),
          TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('Discard')),
        ],
      ),
    );
    if (discard == true && mounted) Navigator.pop(context);
  }

  @override
  void initState() {
    super.initState();
    _vendor.addListener(() {
      if (!_nameEdited) _displayName.text = _nameSuggestion() ?? _displayName.text;
    });
    _displayName.text = _nameSuggestion() ?? '';
    _displayName.addListener(() => setState(() {}));
    _unchanged = _typed;
    _loadLookups();
  }

  @override
  void dispose() {
    _nameFocus.dispose();
    super.dispose();
  }

  /// The name saved for this vendor, or else the vendor text itself.
  String? _nameSuggestion() {
    final vendor = _vendor.text.trim();
    if (vendor.isEmpty) return null;
    return _vendors[vendorKey(vendor)]?.displayName ?? vendor;
  }

  /// Names already used, for the autocomplete list.
  List<String> get _usedNames =>
      {for (final v in _vendors.values) ?v.displayName}.toList()
        ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));

  Future<void> _loadLookups() async {
    final Map<String, Vendor> v;
    final List<Category> c;
    try {
      (v, c) = (await vendors(), await categories());
    } catch (e) {
      loadFailed(e);
      if (mounted) setState(() => _loaded = true); // ends the spinner
      return;
    }
    if (!mounted) return;
    setState(() {
      _loaded = true;
      _vendors = v;
      _categories = c;
      if (!_nameEdited) _displayName.text = _nameSuggestion() ?? '';
    });
  }

  int? get _suggested => suggestCategory(_vendor.text, _displayName.text, _vendors.values);

  /// Scans a receipt with the camera and fills in the fields that were found.
  Future<void> _scan() async {
    final List? raw;
    try {
      raw = await withSpinner(context, 'Scanning…', () => platform.invokeMethod<List>('scanReceipt'));
    } on PlatformException catch (e) {
      if (mounted) say('Could not scan the receipt: ${e.message}');
      return;
    }
    if (raw == null || !mounted) return;
    final r = parseReceipt([
      for (final l in raw.cast<Map>()) ReceiptLine(l['text'] as String, l['box'] as List, l['angle'] as num),
    ], known: knownVendors(_vendors.values));
    setState(() {
      if (r.cents case final c?) _amount.text = (c / 100).toStringAsFixed(2);
      if (r.date case final d?) _time = DateTime(d.year, d.month, d.day, _time.hour, _time.minute);
    });
    if (r.store case final s?) {
      _nameEdited = false;
      _vendor.text = s; // the vendor listener fills in the name
    }
    final missing = [if (r.cents == null) 'total', if (r.store == null) 'store', if (r.date == null) 'date'];
    if (missing.isNotEmpty) say('Could not find the ${missing.join(', ')} on the receipt.');
  }

  Future<void> _newCategory() async {
    FocusManager.instance.primaryFocus?.unfocus(); // or the keyboard comes back after the dialog
    final name = await askText(context, 'New category', '');
    if (name == null || name.isEmpty) return;
    final existing = _categories.where((x) => x.name.toLowerCase() == name.toLowerCase()).firstOrNull;
    final id = existing?.id ?? await addCategory(name);
    if (!mounted) return;
    setState(() {
      if (existing == null) _categories = [..._categories, (id: id, name: name, budgetCents: null)];
      _picked = id;
    });
  }

  bool _saved = false;

  Future<void> _save() async {
    if (_saved) return; // a double tap must not save twice
    final wrong = _form.currentState!.validateGranularly();
    if (wrong.isNotEmpty) {
      await Scrollable.ensureVisible(wrong.first.context); // the field can be scrolled away
      return;
    }
    _saved = true;
    final name = _displayName.text.trim(), vendor = _vendor.text.trim(), note = _note.text.trim();
    await savePurchase(
      id: widget.purchase?.id,
      cents: (double.parse(_amount.text.replaceAll(RegExp(r'[$,\s]'), '')) * 100).round(),
      vendor: vendor.isEmpty ? name : vendor,
      time: _time,
      categoryId: _picked ?? _suggested,
      displayName: name,
      note: note.isEmpty ? null : note,
      resolved: _resolved,
    );
    if (mounted) Navigator.pop(context, _time);
  }

  Future<void> _delete() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Delete this purchase?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('Delete')),
        ],
      ),
    );
    if (ok != true) return;
    await deletePurchase(widget.purchase!.id);
    if (mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final selected = _picked ?? _suggested;
    // Back, the close button and a tap beside the form all come here.
    return PopScope<Object?>(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _close();
      },
      child: Scaffold(
        appBar: AppBar(
          leading: const CloseButton(),
          title: Text(widget.purchase == null ? 'Add purchase' : 'Edit'),
          actions: [
            if (widget.draft == null)
              IconButton(tooltip: 'Scan receipt', icon: const Icon(Icons.document_scanner_outlined), onPressed: _scan),
            if (widget.purchase != null)
              IconButton(tooltip: 'Delete', icon: const Icon(Icons.delete_outline), onPressed: _delete),
            // In the bar, so that it stays in view above the keyboard.
            IconButton.filled(
              tooltip: 'Save',
              icon: Icon(Icons.check, color: Theme.of(context).colorScheme.onPrimary), // else the bar's icon color
              onPressed: _save,
            ),
            const SizedBox(width: 8),
          ],
        ),
        body: Form(
          key: _form,
          // Not a ListView: that drops fields that are scrolled away, and Save would not check them.
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextFormField(
                  controller: _amount,
                  decoration: const InputDecoration(labelText: 'Amount', prefixText: r'$ '),
                  keyboardType: const TextInputType.numberWithOptions(signed: true, decimal: true),
                  autofocus: widget.purchase == null && widget.draft == null,
                  validator: (s) {
                    final v = double.tryParse(s?.replaceAll(RegExp(r'[$,\s]'), '') ?? '');
                    return v == null || !v.isFinite || (v * 100).round() == 0 ? 'Enter an amount' : null;
                  },
                ),
                RawAutocomplete<String>(
                  textEditingController: _displayName,
                  focusNode: _nameFocus,
                  optionsBuilder: (value) => nameOptions(value.text, _usedNames),
                  onSelected: (_) => _nameEdited = true,
                  fieldViewBuilder: (context, controller, focusNode, _) => TextFormField(
                    controller: controller,
                    focusNode: focusNode,
                    decoration: const InputDecoration(labelText: 'Name'),
                    textCapitalization: TextCapitalization.words,
                    onChanged: (_) => _nameEdited = true,
                    validator: (s) => s == null || s.trim().isEmpty ? 'Enter a name' : null,
                  ),
                  optionsViewBuilder: (context, onSelected, options) => Align(
                    alignment: Alignment.topLeft,
                    child: Material(
                      elevation: 4,
                      color: Theme.of(context).colorScheme.surfaceContainerHigh,
                      child: ConstrainedBox(
                        constraints: BoxConstraints(maxHeight: 240, maxWidth: MediaQuery.sizeOf(context).width - 32),
                        child: ListView(
                          padding: EdgeInsets.zero,
                          shrinkWrap: true,
                          children: [for (final n in options) ListTile(title: Text(n), onTap: () => onSelected(n))],
                        ),
                      ),
                    ),
                  ),
                ),
                TextFormField(
                  controller: _vendor,
                  decoration: const InputDecoration(labelText: 'Vendor (optional)'),
                ),
                InkWell(
                  onTap: () async {
                    FocusManager.instance.primaryFocus?.unfocus(); // or the keyboard comes back after the dialog
                    final d = await showDatePicker(
                      context: context,
                      initialDate: _time,
                      firstDate: DateTime(2000),
                      lastDate: DateTime.now(),
                    );
                    if (d != null) setState(() => _time = DateTime(d.year, d.month, d.day, _time.hour, _time.minute));
                  },
                  child: InputDecorator(
                    decoration: const InputDecoration(labelText: 'Date', suffixIcon: Icon(Icons.calendar_today)),
                    child: Text(formatDate(_time)),
                  ),
                ),
                const SizedBox(height: 16),
                Text('Category', style: Theme.of(context).textTheme.titleSmall),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    if (_categories.isEmpty && !_loaded) const SmallSpinner(),
                    for (final c in _categories)
                      ChoiceChip(
                        label: Text(c.name),
                        selected: c.id == selected,
                        onSelected: (_) => setState(() => _picked = c.id),
                      ),
                    ActionChip(
                      avatar: const Icon(Icons.add, size: 18),
                      label: const Text('New'),
                      onPressed: _newCategory,
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                TextFormField(
                  controller: _note,
                  decoration: const InputDecoration(labelText: 'Note (optional)', border: OutlineInputBorder()),
                  textCapitalization: TextCapitalization.sentences,
                  minLines: 2,
                  maxLines: 5,
                ),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Resolved'),
                  value: _resolved,
                  onChanged: (v) => setState(() => _resolved = v!),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// OK works only while the text is [valid].
Future<String?> askText(
  BuildContext context,
  String title,
  String initial, {
  String? prefix,
  String? hint,
  bool Function(String)? valid,
}) {
  final c = TextEditingController(text: initial);
  return showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      content: TextField(
        controller: c,
        autofocus: true,
        decoration: InputDecoration(prefixText: prefix, helperText: hint),
        keyboardType: prefix == null ? TextInputType.text : const TextInputType.numberWithOptions(decimal: true),
        onSubmitted: (v) => valid?.call(v) ?? true ? Navigator.pop(ctx, v.trim()) : null,
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
        ListenableBuilder(
          listenable: c,
          builder: (_, _) => TextButton(
            onPressed: valid?.call(c.text) ?? true ? () => Navigator.pop(ctx, c.text.trim()) : null,
            child: const Text('OK'),
          ),
        ),
      ],
    ),
  );
}
