import 'package:flutter/material.dart';

import '../../app/app_scope.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/format.dart';
import '../../core/utils/jalali.dart';
import '../../core/widgets/common.dart';
import '../../core/widgets/inputs.dart';
import '../../core/widgets/jalali_picker.dart';
import '../../data/models.dart';
import '../../data/repos/items_repo.dart';
import '../../data/repos/repo_extras.dart';
import '../../domain/pricing.dart';

/// قیمت‌گذاری گروهی (افزایش/کاهش مبلغی یا درصدی) و تخفیف‌های زمان‌دار.
/// خروجی true یعنی داده‌ها تغییر کرده‌اند.
Future<bool> showPriceTools(BuildContext context, {required String kind}) async {
  final r = await showDialog<bool>(
    context: context,
    builder: (_) => _PriceTools(kind: kind),
  );
  return r ?? false;
}

class _Scope {
  final String label;
  final String kind;
  final int? categoryId;
  const _Scope(this.label, this.kind, this.categoryId);
}

List<_Scope> _buildScopes(ItemsRepo repo) => [
      const _Scope('همه کالاها و خدمات', '', null),
      const _Scope('همه کالاها', 'product', null),
      const _Scope('همه خدمات', 'service', null),
      for (final c in repo.categories('product'))
        _Scope('دسته کالا: ${c.name}', 'product', c.id),
      for (final c in repo.categories('service'))
        _Scope('دسته خدمت: ${c.name}', 'service', c.id),
    ];

int _initialScope(String kind) => kind == 'product' ? 1 : (kind == 'service' ? 2 : 0);

class _PriceTools extends StatefulWidget {
  final String kind;
  const _PriceTools({required this.kind});

  @override
  State<_PriceTools> createState() => _PriceToolsState();
}

class _PriceToolsState extends State<_PriceTools> {
  bool changed = false;

  @override
  Widget build(BuildContext context) => AppDialog(
        title: 'قیمت‌گذاری گروهی و تخفیف',
        width: 760,
        actions: [
          FilledButton(
            onPressed: () => Navigator.pop(context, changed),
            child: const Text('بستن'),
          ),
        ],
        child: SizedBox(
          height: 560,
          child: DefaultTabController(
            length: 3,
            child: Column(
              children: [
                const TabBar(
                  tabs: [
                    Tab(text: 'تغییر قیمت'),
                    Tab(text: 'تخفیف زمان‌دار'),
                    Tab(text: 'تخفیف‌های ثبت‌شده'),
                  ],
                ),
                Expanded(
                  child: TabBarView(
                    children: [
                      _PriceTab(kind: widget.kind, onChanged: () => changed = true),
                      _DiscountTab(kind: widget.kind, onChanged: () => changed = true),
                      _DiscountListTab(onChanged: () => changed = true),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      );
}

Widget _scopeDropdown(
  List<_Scope> scopes,
  int idx,
  int count,
  ValueChanged<int> onChanged,
) =>
    Row(
      children: [
        Expanded(
          child: DropdownField<int>(
            label: 'محدوده',
            value: idx,
            items: [
              for (var i = 0; i < scopes.length; i++)
                DropdownMenuItem(
                  value: i,
                  child: Text(scopes[i].label, overflow: TextOverflow.ellipsis),
                ),
            ],
            onChanged: (v) => onChanged(v ?? 0),
          ),
        ),
        const SizedBox(width: 12),
        Text('${faDigits(count)} مورد'),
      ],
    );

// ───────────────────────── تغییر قیمت ─────────────────────────

class _PriceTab extends StatefulWidget {
  final String kind;
  final VoidCallback onChanged;
  const _PriceTab({required this.kind, required this.onChanged});

  @override
  State<_PriceTab> createState() => _PriceTabState();
}

class _PriceTabState extends State<_PriceTab> {
  List<_Scope> scopes = [];
  List<Item> items = [];
  int scopeIdx = 0;
  bool applySale = true;
  bool applyPurchase = false;
  bool increase = true;
  ChangeMode mode = ChangeMode.percent;
  int roundStep = 1;
  final _percent = TextEditingController();
  final _amount = TextEditingController();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      scopes = _buildScopes(context.svc.items);
      scopeIdx = _initialScope(widget.kind);
      _loadItems();
    });
  }

  @override
  void dispose() {
    _percent.dispose();
    _amount.dispose();
    super.dispose();
  }

  void _loadItems() {
    final s = scopes[scopeIdx];
    final r = context.svc.items.list(
      kind: s.kind,
      categoryId: s.categoryId,
      includeInactive: true,
    );
    setState(() => items = r);
  }

  double get _pct => parseQty(_percent.text) ?? 0;
  int get _amt => parseMoney(_amount.text) ?? 0;

  bool get _valid =>
      (applySale || applyPurchase) &&
      (mode == ChangeMode.percent ? _pct > 0 : _amt > 0);

  List<PriceChange> get _changes => previewPriceChanges(
        items,
        applySale: applySale,
        applyPurchase: applyPurchase,
        increase: increase,
        mode: mode,
        percent: _pct,
        amount: _amt,
        roundStep: roundStep,
      );

  Future<void> _apply(List<PriceChange> changed) async {
    final desc = mode == ChangeMode.percent
        ? '${faDigits(_percent.text)}٪'
        : fmtToman(_amt);
    if (!await confirmDialog(
      context,
      title: 'اعمال تغییر قیمت',
      message:
          'قیمت ${faDigits(changed.length)} مورد (${scopes[scopeIdx].label}) به میزان $desc ${increase ? 'افزایش' : 'کاهش'} می‌یابد. '
          'فاکتورهای قبلی تغییر نمی‌کنند و تغییر در تاریخچه‌ی قیمت ثبت می‌شود. ادامه می‌دهید؟',
      confirmLabel: 'اعمال',
    )) {
      return;
    }
    if (!mounted) return;
    final n = tryValue<int>(context, () => context.svc.items.applyPriceChanges(changed));
    if (n == null || !mounted) return;
    widget.onChanged();
    toast(context, 'قیمت ${faDigits(n)} مورد تغییر کرد.');
    _loadItems();
  }

  @override
  Widget build(BuildContext context) {
    if (scopes.isEmpty) return const Center(child: CircularProgressIndicator());
    final changes = _changes.where((c) => c.changed).toList();
    final muted = AppColors.muted(context);
    return ListView(
      padding: const EdgeInsets.only(top: 12),
      children: [
        _scopeDropdown(scopes, scopeIdx, items.length, (v) {
          scopeIdx = v;
          _loadItems();
        }),
        const SizedBox(height: 10),
        Wrap(
          spacing: 12,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            FilterChip(
              label: const Text('قیمت فروش'),
              selected: applySale,
              onSelected: (v) => setState(() => applySale = v),
            ),
            FilterChip(
              label: const Text('قیمت خرید'),
              selected: applyPurchase,
              onSelected: (v) => setState(() => applyPurchase = v),
            ),
            SegmentedButton<bool>(
              segments: const [
                ButtonSegment(value: true, label: Text('افزایش')),
                ButtonSegment(value: false, label: Text('کاهش')),
              ],
              selected: {increase},
              onSelectionChanged: (s) => setState(() => increase = s.first),
            ),
            SegmentedButton<ChangeMode>(
              segments: const [
                ButtonSegment(value: ChangeMode.percent, label: Text('درصدی')),
                ButtonSegment(value: ChangeMode.amount, label: Text('مبلغی')),
              ],
              selected: {mode},
              onSelectionChanged: (s) => setState(() => mode = s.first),
            ),
          ],
        ),
        const SizedBox(height: 10),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: mode == ChangeMode.percent
                  ? QtyField(
                      controller: _percent,
                      label: 'درصد تغییر (مثلاً ۱۰ یا ۱۲٫۵)',
                      onChanged: (_) => setState(() {}),
                    )
                  : MoneyField(
                      controller: _amount,
                      label: 'مبلغ تغییر برای هر واحد',
                      onChanged: (_) => setState(() {}),
                    ),
            ),
            const SizedBox(width: 12),
            SizedBox(
              width: 220,
              child: DropdownField<int>(
                label: 'گرد کردن قیمت جدید',
                value: roundStep,
                items: const [
                  DropdownMenuItem(value: 1, child: Text('بدون گرد کردن')),
                  DropdownMenuItem(value: 10, child: Text('به نزدیک‌ترین ۱۰ تومان')),
                  DropdownMenuItem(value: 100, child: Text('به نزدیک‌ترین ۱۰۰ تومان')),
                  DropdownMenuItem(value: 1000, child: Text('به نزدیک‌ترین ۱٬۰۰۰ تومان')),
                ],
                onChanged: (v) => setState(() => roundStep = v ?? 1),
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        Text(
          'پیش‌نمایش',
          style: Theme.of(context).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 4),
        if (!_valid)
          Text('مقدار تغییر را وارد کنید.', style: TextStyle(color: muted))
        else if (changes.isEmpty)
          Text('هیچ قیمتی تغییر نمی‌کند.', style: TextStyle(color: muted))
        else ...[
          Text(
            '${faDigits(changes.length)} مورد تغییر می‌کند؛ نمونه:',
            style: TextStyle(color: muted),
          ),
          for (final c in changes.take(6))
            ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              title: Text(c.item.name),
              subtitle: Text(
                [
                  if (c.oldSale != c.newSale)
                    'فروش: ${fmtMoney(c.oldSale)} ← ${fmtMoney(c.newSale)}',
                  if (c.oldPurchase != c.newPurchase)
                    'خرید: ${fmtMoney(c.oldPurchase)} ← ${fmtMoney(c.newPurchase)}',
                ].join('   |   '),
              ),
            ),
        ],
        const SizedBox(height: 10),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: FilledButton.icon(
            onPressed: _valid && changes.isNotEmpty ? () => _apply(changes) : null,
            icon: const Icon(Icons.check),
            label: const Text('اعمال تغییر قیمت'),
          ),
        ),
      ],
    );
  }
}

// ───────────────────────── تخفیف زمان‌دار ─────────────────────────

class _DiscountTab extends StatefulWidget {
  final String kind;
  final VoidCallback onChanged;
  const _DiscountTab({required this.kind, required this.onChanged});

  @override
  State<_DiscountTab> createState() => _DiscountTabState();
}

class _DiscountTabState extends State<_DiscountTab> {
  List<_Scope> scopes = [];
  List<Item> items = [];
  int scopeIdx = 0;
  bool percent = true;
  bool byDays = true;
  DateTime start = DateTime.now();
  late DateTime until = DateTime.now().add(const Duration(days: 7));
  final _value = TextEditingController();
  final _amount = TextEditingController();
  final _days = TextEditingController(text: '7');

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      scopes = _buildScopes(context.svc.items);
      scopeIdx = _initialScope(widget.kind);
      _loadItems();
    });
  }

  @override
  void dispose() {
    _value.dispose();
    _amount.dispose();
    _days.dispose();
    super.dispose();
  }

  void _loadItems() {
    final s = scopes[scopeIdx];
    final r = context.svc.items.list(
      kind: s.kind,
      categoryId: s.categoryId,
      includeInactive: false,
    );
    setState(() => items = r);
  }

  int get _daysValue => int.tryParse(enDigits(_days.text.trim())) ?? 0;

  DateTime? get _end {
    final s = DateTime(start.year, start.month, start.day);
    if (byDays) {
      final d = _daysValue;
      if (d < 1) return null;
      return s.add(Duration(days: d - 1));
    }
    final u = DateTime(until.year, until.month, until.day);
    return u.isBefore(s) ? null : u;
  }

  /// مقدار ذخیره‌شده: درصد → صدم درصد، مبلغ → تومان
  int? get _stored {
    if (percent) {
      final p = parseQty(_value.text);
      if (p == null || p <= 0 || p > 100) return null;
      return (p * 100).round();
    }
    final m = parseMoney(_amount.text);
    return (m == null || m <= 0) ? null : m;
  }

  Future<void> _apply() async {
    final end = _end;
    final v = _stored;
    if (v == null) {
      toast(context, percent ? 'درصد تخفیف باید بین ۰ و ۱۰۰ باشد.' : 'مبلغ تخفیف را وارد کنید.', error: true);
      return;
    }
    if (end == null) {
      toast(context, 'مدت یا تاریخ پایان معتبر نیست.', error: true);
      return;
    }
    if (items.isEmpty) {
      toast(context, 'موردی در این محدوده وجود ندارد.', error: true);
      return;
    }
    final startIso = isoDate(start);
    final endIso = isoDate(end);
    final label = percent ? '${faDigits(_value.text)}٪' : fmtToman(v);
    if (!await confirmDialog(
      context,
      title: 'ثبت تخفیف',
      message:
          'تخفیف $label برای ${faDigits(items.length)} مورد (${scopes[scopeIdx].label}) از ${fmtJalali(startIso)} تا ${fmtJalali(endIso)} (شامل روز آخر) ثبت شود؟ '
          'تخفیف‌های هم‌پوشان قبلی همین کالاها جایگزین می‌شوند. تخفیف در فاکتور فروش به‌صورت خودکار اعمال می‌شود.',
      confirmLabel: 'ثبت تخفیف',
    )) {
      return;
    }
    if (!mounted) return;
    final n = tryValue<int>(
      context,
      () => context.svc.items.addDiscounts(
        itemIds: [for (final i in items) i.id],
        mode: percent ? 'percent' : 'amount',
        value: v,
        startsOn: startIso,
        endsOn: endIso,
      ),
    );
    if (n == null || !mounted) return;
    widget.onChanged();
    toast(context, 'تخفیف برای ${faDigits(n)} مورد ثبت شد.');
  }

  @override
  Widget build(BuildContext context) {
    if (scopes.isEmpty) return const Center(child: CircularProgressIndicator());
    final end = _end;
    return ListView(
      padding: const EdgeInsets.only(top: 12),
      children: [
        _scopeDropdown(scopes, scopeIdx, items.length, (v) {
          scopeIdx = v;
          _loadItems();
        }),
        const SizedBox(height: 10),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SegmentedButton<bool>(
              segments: const [
                ButtonSegment(value: true, label: Text('درصدی')),
                ButtonSegment(value: false, label: Text('مبلغی')),
              ],
              selected: {percent},
              onSelectionChanged: (s) => setState(() => percent = s.first),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: percent
                  ? QtyField(controller: _value, label: 'درصد تخفیف', onChanged: (_) => setState(() {}))
                  : MoneyField(
                      controller: _amount,
                      label: 'مبلغ تخفیف برای هر واحد',
                      onChanged: (_) => setState(() {}),
                    ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: JalaliDateField(
                label: 'شروع تخفیف',
                value: start,
                onChanged: (d) => setState(() => start = d ?? start),
              ),
            ),
            const SizedBox(width: 12),
            SegmentedButton<bool>(
              segments: const [
                ButtonSegment(value: true, label: Text('مدت (روز)')),
                ButtonSegment(value: false, label: Text('تا تاریخ')),
              ],
              selected: {byDays},
              onSelectionChanged: (s) => setState(() => byDays = s.first),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: byDays
                  ? TextField(
                      controller: _days,
                      textDirection: TextDirection.ltr,
                      keyboardType: TextInputType.number,
                      inputFormatters: const [DigitsInputFormatter(maxLength: 4)],
                      decoration: deco('تعداد روز'),
                      onChanged: (_) => setState(() {}),
                    )
                  : JalaliDateField(
                      label: 'پایان تخفیف',
                      value: until,
                      onChanged: (d) => setState(() => until = d ?? until),
                    ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        Text(
          end == null
              ? 'مدت یا تاریخ پایان معتبر نیست.'
              : 'تخفیف از ${fmtJalali(isoDate(start))} تا ${fmtJalali(isoDate(end))} (شامل روز آخر) اعمال می‌شود و پس از آن خودکار تمام می‌شود.',
          style: TextStyle(
            color: end == null ? AppColors.negative(context) : AppColors.muted(context),
          ),
        ),
        const SizedBox(height: 14),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: FilledButton.icon(
            onPressed: _apply,
            icon: const Icon(Icons.local_offer_outlined),
            label: const Text('ثبت تخفیف'),
          ),
        ),
      ],
    );
  }
}

// ───────────────────────── فهرست تخفیف‌ها ─────────────────────────

class _DiscountListTab extends StatefulWidget {
  final VoidCallback onChanged;
  const _DiscountListTab({required this.onChanged});

  @override
  State<_DiscountListTab> createState() => _DiscountListTabState();
}

class _DiscountListTabState extends State<_DiscountListTab> {
  List<ItemDiscount> list = [];
  bool loaded = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  void _load() {
    if (!mounted) return;
    final r = tryValue(context, () => context.svc.items.openDiscounts());
    setState(() {
      list = r ?? [];
      loaded = true;
    });
  }

  Future<void> _cancel(ItemDiscount d) async {
    if (!await confirmDialog(
      context,
      title: 'لغو تخفیف',
      message: 'تخفیف «${d.itemName}» لغو شود؟',
      confirmLabel: 'لغو تخفیف',
      danger: true,
    )) {
      return;
    }
    if (!mounted) return;
    if (tryRun(context, () => context.svc.items.cancelDiscount(d.id))) {
      widget.onChanged();
      _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!loaded) return const Center(child: CircularProgressIndicator());
    if (list.isEmpty) {
      return const EmptyState(
        icon: Icons.local_offer_outlined,
        text: 'تخفیف جاری یا زمان‌بندی‌شده‌ای وجود ندارد.',
      );
    }
    final today = isoDate(DateTime.now());
    return ListView.separated(
      padding: const EdgeInsets.only(top: 8),
      itemCount: list.length,
      separatorBuilder: (_, _) => const Divider(height: 1),
      itemBuilder: (context, i) {
        final d = list[i];
        final active = d.statusAt(today) == 'active';
        return ListTile(
          dense: true,
          title: Text('${d.itemName}  (${d.itemCode})'),
          subtitle: Text(
            'تخفیف ${d.label} • از ${fmtJalali(d.startsOn)} تا ${fmtJalali(d.endsOn)}',
          ),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              StatusChip(
                active ? 'جاری' : 'زمان‌بندی‌شده',
                active ? AppColors.positive(context) : AppColors.warning(context),
              ),
              IconButton(
                tooltip: 'لغو تخفیف',
                icon: const Icon(Icons.close),
                onPressed: () => _cancel(d),
              ),
            ],
          ),
        );
      },
    );
  }
}
