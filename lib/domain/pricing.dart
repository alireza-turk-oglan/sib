import '../core/utils/format.dart';
import '../data/models.dart';
import 'invoice_calc.dart';

enum ChangeMode { percent, amount }

/// تغییر قیمت یک کالا/خدمت (پیش‌نمایش یا اعمال‌شده).
class PriceChange {
  final Item item;
  final int oldSale;
  final int newSale;
  final int oldPurchase;
  final int newPurchase;

  const PriceChange({
    required this.item,
    required this.oldSale,
    required this.newSale,
    required this.oldPurchase,
    required this.newPurchase,
  });

  bool get changed => oldSale != newSale || oldPurchase != newPurchase;
}

int _roundTo(int v, int step) =>
    step <= 1 ? v : ((v + step ~/ 2) ~/ step) * step;

/// قیمت جدید پس از افزایش/کاهش مبلغی یا درصدی؛ همیشه بین ۰ و سقف مجاز.
int adjustPrice(
  int price, {
  required bool increase,
  required ChangeMode mode,
  required double percent,
  required int amount,
  required int roundStep,
}) {
  final delta = mode == ChangeMode.percent
      ? (price * (percent * 100).round() + 5000) ~/ 10000
      : amount;
  var v = increase ? price + delta : price - delta;
  v = _roundTo(v, roundStep);
  if (v < 0) v = 0;
  if (v > kMaxPrice) v = kMaxPrice;
  return v;
}

List<PriceChange> previewPriceChanges(
  List<Item> items, {
  required bool applySale,
  required bool applyPurchase,
  required bool increase,
  required ChangeMode mode,
  required double percent,
  required int amount,
  required int roundStep,
}) {
  int adj(int p) => adjustPrice(
        p,
        increase: increase,
        mode: mode,
        percent: percent,
        amount: amount,
        roundStep: roundStep,
      );
  return [
    for (final it in items)
      PriceChange(
        item: it,
        oldSale: it.salePrice,
        newSale: applySale ? adj(it.salePrice) : it.salePrice,
        oldPurchase: it.purchasePrice,
        // قیمت خرید صفر یعنی «ثبت نشده» و تغییر نمی‌کند
        newPurchase: (applyPurchase && it.purchasePrice > 0)
            ? adj(it.purchasePrice)
            : it.purchasePrice,
      ),
  ];
}

String _trimNum(double v) {
  var s = v.toStringAsFixed(2);
  if (s.contains('.')) {
    s = s.replaceFirst(RegExp(r'0+$'), '').replaceFirst(RegExp(r'\.$'), '');
  }
  return faDigits(s.replaceAll('.', '٫'));
}

/// تخفیف زمان‌دار یک کالا/خدمت.
/// value: برای درصد «صدم درصد» (۱۲٫۵٪ = ۱۲۵۰) و برای مبلغ، تومان به‌ازای هر واحد.
class ItemDiscount {
  final int id;
  final int itemId;
  final String itemName;
  final String itemCode;
  final String mode;
  final int value;
  final String startsOn;
  final String endsOn;
  final String? cancelledAt;

  const ItemDiscount({
    required this.id,
    required this.itemId,
    required this.itemName,
    required this.itemCode,
    required this.mode,
    required this.value,
    required this.startsOn,
    required this.endsOn,
    this.cancelledAt,
  });

  bool get isPercent => mode == 'percent';

  String get label => isPercent ? '${_trimNum(value / 100)}٪' : fmtToman(value);

  /// active | scheduled | expired | cancelled
  String statusAt(String today) {
    if (cancelledAt != null) return 'cancelled';
    if (today.compareTo(startsOn) < 0) return 'scheduled';
    if (today.compareTo(endsOn) > 0) return 'expired';
    return 'active';
  }

  /// مبلغ تخفیف برای تعداد و قیمت واحد داده‌شده (هرگز بیشتر از مبلغ ردیف نیست).
  int discountFor(double qty, int unitPrice) {
    final gross = lineGross(qty, unitPrice);
    final d = isPercent
        ? (gross * value + 5000) ~/ 10000
        : (qtyMilli(qty) * value + 500) ~/ 1000;
    return d > gross ? gross : d;
  }

  factory ItemDiscount.fromRow(Map<String, Object?> r) => ItemDiscount(
        id: r['id'] as int,
        itemId: r['item_id'] as int,
        itemName: (r['item_name'] as String?) ?? '',
        itemCode: (r['item_code'] as String?) ?? '',
        mode: r['mode'] as String,
        value: r['value'] as int,
        startsOn: r['starts_on'] as String,
        endsOn: r['ends_on'] as String,
        cancelledAt: r['cancelled_at'] as String?,
      );
}
