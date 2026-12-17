import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../utils/format.dart';
import 'common.dart';

/// متن چسبانده‌شده از کلیپ‌بورد را پاک‌سازی می‌کند:
/// نویسه‌های نامرئی (جهت‌نماها، BOM و ...) حذف، فاصله‌ی سخت به فاصله و «ي/ك/ى» عربی به «ی/ک» تبدیل می‌شود.
/// نیم‌فاصله (ZWNJ) عمداً حفظ می‌شود.
String cleanPasted(String s) => s
    .replaceAll('\u00A0', ' ')
    .replaceAll(
        RegExp(r'[\u200B\u200E\u200F\u202A-\u202E\u2066-\u2069\uFEFF]'), '')
    .replaceAll('ي', 'ی')
    .replaceAll('ك', 'ک')
    .replaceAll('ى', 'ی');

int _clampInt(int v, int lo, int hi) => v < lo ? lo : (v > hi ? hi : v);

/// برای فیلدهای متنی عمومی (نام، توضیحات، ...): ورودی چسبانده‌شده را پاک‌سازی می‌کند.
class CleanTextFormatter extends TextInputFormatter {
  const CleanTextFormatter();

  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    final t = newValue.text;
    final c = cleanPasted(t);
    if (c == t) return newValue;
    final sel = newValue.selection;
    final off = sel.isValid
        ? cleanPasted(t.substring(0, _clampInt(sel.extentOffset, 0, t.length)))
            .length
        : c.length;
    return TextEditingValue(
      text: c,
      selection: TextSelection.collapsed(offset: _clampInt(off, 0, c.length)),
    );
  }
}

/// فقط ارقام (فارسی/عربی هم پذیرفته و به لاتین تبدیل می‌شود).
class DigitsInputFormatter extends TextInputFormatter {
  final int? maxLength;
  const DigitsInputFormatter({this.maxLength});

  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    var d = enDigits(newValue.text).replaceAll(RegExp(r'[^0-9]'), '');
    final m = maxLength;
    if (m != null && d.length > m) d = d.substring(0, m);
    return TextEditingValue(
      text: d,
      selection: TextSelection.collapsed(offset: d.length),
    );
  }
}

/// شماره موبایل: فاصله، خط تیره و نویسه‌های اضافه‌ی کپی‌شده حذف می‌شود؛ +98 و 0098 مجاز است.
class PhoneInputFormatter extends TextInputFormatter {
  const PhoneInputFormatter();

  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    var t = enDigits(newValue.text).replaceAll(RegExp(r'[^0-9+]'), '');
    final plus = t.startsWith('+');
    t = t.replaceAll('+', '');
    if (plus) t = '+$t';
    if (t.length > 14) t = t.substring(0, 14);
    return TextEditingValue(
      text: t,
      selection: TextSelection.collapsed(offset: t.length),
    );
  }
}

class MoneyInputFormatter extends TextInputFormatter {
  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    var raw = enDigits(newValue.text);
    // «1500.00» یا «1500٫0» (اعشار صفر) → بدون اعشار
    raw = raw.replaceAll(RegExp(r'[.٫]0{1,2}$'), '');
    final digits = raw.replaceAll(RegExp(r'[^0-9]'), '');
    if (digits.isEmpty) return const TextEditingValue(text: '');
    if (digits.length > 12) return oldValue;
    final text = groupThousands(int.parse(digits));
    return TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
  }
}

class QtyInputFormatter extends TextInputFormatter {
  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    var t = enDigits(newValue.text).trim();
    // «1,234» یا «۱٬۲۳۴» یعنی هزارگان، نه اعشار
    if (RegExp(r'^\d{1,3}([,٬]\d{3})+$').hasMatch(t)) {
      t = t.replaceAll(RegExp(r'[,٬]'), '');
    }
    t = t
        .replaceAll('٫', '.')
        .replaceAll('،', '.')
        .replaceAll(',', '.')
        .replaceAll('/', '.');
    t = t.replaceAll(RegExp(r'[^0-9.]'), '');
    final first = t.indexOf('.');
    if (first >= 0) {
      final dec = t.substring(first + 1).replaceAll('.', '');
      t = '${t.substring(0, first + 1)}${dec.length > 3 ? dec.substring(0, 3) : dec}';
    }
    if (!RegExp(r'^\d{0,6}(\.\d{0,3})?$').hasMatch(t)) return oldValue;
    return TextEditingValue(
      text: t,
      selection: TextSelection.collapsed(offset: t.length),
    );
  }
}

class MoneyField extends StatelessWidget {
  final TextEditingController controller;
  final String label;
  final bool required;
  final bool enabled;
  final ValueChanged<String>? onChanged;
  final String suffixText;

  const MoneyField({
    super.key,
    required this.controller,
    required this.label,
    this.required = true,
    this.enabled = true,
    this.onChanged,
    this.suffixText = 'تومان',
  });

  @override
  Widget build(BuildContext context) => TextFormField(
        controller: controller,
        enabled: enabled,
        keyboardType: TextInputType.number,
        textDirection: TextDirection.ltr,
        textAlign: TextAlign.right,
        inputFormatters: [MoneyInputFormatter()],
        decoration: deco(label, suffixText: suffixText),
        onChanged: onChanged,
        validator: (v) {
          if (v == null || v.trim().isEmpty) {
            return required ? 'مبلغ را وارد کنید.' : null;
          }
          return parseMoney(v) == null ? 'مبلغ نامعتبر است.' : null;
        },
      );
}

class QtyField extends StatelessWidget {
  final TextEditingController controller;
  final String label;
  final bool required;
  final bool enabled;
  final ValueChanged<String>? onChanged;

  const QtyField({
    super.key,
    required this.controller,
    required this.label,
    this.required = true,
    this.enabled = true,
    this.onChanged,
  });

  @override
  Widget build(BuildContext context) => TextFormField(
        controller: controller,
        enabled: enabled,
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        textDirection: TextDirection.ltr,
        textAlign: TextAlign.right,
        inputFormatters: [QtyInputFormatter()],
        decoration: deco(label),
        onChanged: onChanged,
        validator: (v) {
          if (v == null || v.trim().isEmpty) {
            return required ? 'مقدار را وارد کنید.' : null;
          }
          final q = parseQty(v);
          if (q == null) return 'مقدار نامعتبر است.';
          return null;
        },
      );
}

int moneyOf(TextEditingController c) => parseMoney(c.text) ?? 0;
