import 'package:flutter/material.dart';

import '../../app/app_scope.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/format.dart';
import '../../core/utils/jalali.dart';
import '../../core/widgets/common.dart';
import '../../core/widgets/inputs.dart';
import '../../core/widgets/jalali_picker.dart';
import '../../data/models.dart';

Future<bool> showPaymentDialog(
  BuildContext context, {
  int? invoiceId,
  int? partyId,
  required String partyName,
  required bool incoming,
  int? remaining,
  String? invoiceLabel,
}) async {
  final r = await showDialog<bool>(
    context: context,
    builder: (_) => _PaymentDialog(
      invoiceId: invoiceId,
      partyId: partyId,
      partyName: partyName,
      incoming: incoming,
      remaining: remaining,
      invoiceLabel: invoiceLabel,
    ),
  );
  return r ?? false;
}

class _PayRow {
  final TextEditingController amount;
  String method = 'cash';
  _PayRow({String text = ''}) : amount = TextEditingController(text: text);
}

class _PaymentDialog extends StatefulWidget {
  final int? invoiceId;
  final int? partyId;
  final String partyName;
  final bool incoming;
  final int? remaining;
  final String? invoiceLabel;

  const _PaymentDialog({
    this.invoiceId,
    this.partyId,
    required this.partyName,
    required this.incoming,
    this.remaining,
    this.invoiceLabel,
  });

  @override
  State<_PaymentDialog> createState() => _PaymentDialogState();
}

class _PaymentDialogState extends State<_PaymentDialog> {
  final _form = GlobalKey<FormState>();
  final _desc = TextEditingController();
  final List<_PayRow> _rows = [];
  List<PaymentRow> _existing = [];
  DateTime _date = DateTime.now();

  int? get _rem => widget.remaining;

  @override
  void initState() {
    super.initState();
    final rem = _rem;
    _rows.add(
      _PayRow(text: rem != null && rem > 0 ? groupThousands(rem) : ''),
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || widget.invoiceId == null) return;
      final r = tryValue(
        context,
        () => context.svc.payments.of(invoiceId: widget.invoiceId),
      );
      if (r != null) setState(() => _existing = r);
    });
  }

  @override
  void dispose() {
    for (final r in _rows) {
      r.amount.dispose();
    }
    _desc.dispose();
    super.dispose();
  }

  int get _sum => _rows.fold(0, (s, r) => s + (parseMoney(r.amount.text) ?? 0));

  void _addRow() {
    final rem = _rem;
    final left = rem == null ? 0 : rem - _sum;
    setState(
      () => _rows.add(_PayRow(text: left > 0 ? groupThousands(left) : '')),
    );
  }

  void _removeRow(_PayRow r) {
    if (_rows.length == 1) return;
    setState(() => _rows.remove(r));
    r.amount.dispose();
  }

  void _settleAll() {
    final rem = _rem;
    if (rem == null) return;
    final last = _rows.last;
    var others = 0;
    for (final r in _rows) {
      if (r != last) others += parseMoney(r.amount.text) ?? 0;
    }
    final v = rem - others;
    setState(() => last.amount.text = v > 0 ? groupThousands(v) : '');
  }

  void _save() {
    if (!_form.currentState!.validate()) return;
    final rem = _rem;
    final total = _sum;
    if (total <= 0) {
      toast(context, 'مبلغ باید بیشتر از صفر باشد.', error: true);
      return;
    }
    if (widget.invoiceId != null && rem != null && total > rem) {
      toast(
        context,
        'جمع مبالغ (${fmtToman(total)}) از مانده فاکتور (${fmtToman(rem)}) بیشتر است.',
        error: true,
      );
      return;
    }
    final svc = context.svc;
    final entries = [
      for (final r in _rows) (moneyOf(r.amount), r.method),
    ];
    final ok = tryRun(context, () {
      // همه ردیف‌ها در یک تراکنش ثبت می‌شوند؛ اگر یکی خطا بدهد هیچ‌کدام ثبت نمی‌شود
      svc.db.transaction(() {
        for (final e in entries) {
          svc.payments.add(
            invoiceId: widget.invoiceId,
            partyId: widget.partyId,
            method: e.$2,
            amount: e.$1,
            date: isoDate(_date),
            description: _desc.text,
          );
        }
      });
    });
    if (ok) {
      final n = entries.length;
      toast(
        context,
        widget.incoming
            ? (n > 1 ? '$n دریافت ثبت شد.' : 'دریافت ثبت شد.')
            : (n > 1 ? '$n پرداخت ثبت شد.' : 'پرداخت ثبت شد.'),
      );
      Navigator.pop(context, true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final rem = _rem;
    final sum = _sum;
    final left = rem == null ? null : rem - sum;
    final over = widget.invoiceId != null && left != null && left < 0;
    final prevSum = _existing.fold<int>(0, (a, p) => a + p.amount);
    return AppDialog(
      title: widget.incoming ? 'ثبت دریافت' : 'ثبت پرداخت',
      width: 520,
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: const Text('انصراف'),
        ),
        FilledButton(onPressed: _save, child: const Text('ثبت')),
      ],
      child: Form(
        key: _form,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '${widget.incoming ? 'از' : 'به'}: ${widget.partyName.isEmpty ? 'متفرقه' : widget.partyName}',
              style: const TextStyle(fontWeight: FontWeight.w700),
            ),
            if (widget.invoiceLabel != null) Text(widget.invoiceLabel!),
            if (widget.invoiceId == null)
              const Padding(
                padding: EdgeInsets.only(top: 4),
                child: Text(
                  'پرداخت عمومی (بدون فاکتور): در مانده حساب لحاظ می‌شود و بعداً می‌توان به فاکتور اختصاص داد.',
                  style: TextStyle(fontSize: 12),
                ),
              ),
            if (_existing.isNotEmpty) ...[
              const SizedBox(height: 12),
              Text(
                'پرداخت‌های ثبت‌شده برای این فاکتور (جمع: ${fmtToman(prevSum)})',
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                  color: AppColors.muted(context),
                ),
              ),
              Container(
                margin: const EdgeInsets.only(top: 4),
                decoration: BoxDecoration(
                  border: Border.all(color: AppColors.line(context)),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Column(
                  children: [
                    for (final p in _existing)
                      ListTile(
                        dense: true,
                        visualDensity: VisualDensity.compact,
                        title: Text(
                          '${fmtToman(p.amount)} — ${kMethodLabels[p.method] ?? p.method}',
                        ),
                        subtitle: Text(fmtJalali(p.date)),
                      ),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 14),
            for (var i = 0; i < _rows.length; i++)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: MoneyField(
                        controller: _rows[i].amount,
                        label: _rows.length > 1 ? 'مبلغ ${faDigits(i + 1)}' : 'مبلغ',
                        onChanged: (_) => setState(() {}),
                      ),
                    ),
                    const SizedBox(width: 8),
                    SizedBox(
                      width: 150,
                      child: DropdownField<String>(
                        label: 'روش',
                        value: _rows[i].method,
                        items: [
                          for (final e in kMethodLabels.entries)
                            DropdownMenuItem(value: e.key, child: Text(e.value)),
                        ],
                        onChanged: (v) =>
                            setState(() => _rows[i].method = v ?? 'cash'),
                      ),
                    ),
                    SizedBox(
                      width: 40,
                      child: _rows.length > 1
                          ? IconButton(
                              tooltip: 'حذف این ردیف',
                              icon: const Icon(Icons.close, size: 18),
                              onPressed: () => _removeRow(_rows[i]),
                            )
                          : null,
                    ),
                  ],
                ),
              ),
            Wrap(
              spacing: 8,
              children: [
                TextButton.icon(
                  onPressed: _addRow,
                  icon: const Icon(Icons.add),
                  label: const Text('افزودن روش پرداخت دیگر'),
                ),
                if (rem != null && rem > 0)
                  TextButton(
                    onPressed: _settleAll,
                    child: Text('تسویه کامل: ${fmtToman(rem)}'),
                  ),
              ],
            ),
            Text(
              rem == null
                  ? 'جمع مبالغ: ${fmtToman(sum)}'
                  : 'جمع مبالغ: ${fmtToman(sum)}  •  مانده پس از ثبت: ${fmtToman(left!)}',
              style: TextStyle(
                fontWeight: FontWeight.w700,
                color: over ? AppColors.negative(context) : null,
              ),
            ),
            const SizedBox(height: 12),
            JalaliDateField(
              label: 'تاریخ',
              value: _date,
              onChanged: (d) => setState(() => _date = d ?? _date),
            ),
            const SizedBox(height: 12),
            TextFormField(
              controller: _desc,
              maxLength: 300,
              inputFormatters: const [CleanTextFormatter()],
              decoration: deco('توضیحات (اختیاری)'),
            ),
          ],
        ),
      ),
    );
  }
}
