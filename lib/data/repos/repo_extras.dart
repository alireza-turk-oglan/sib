import '../../core/utils/format.dart';
import '../../core/utils/jalali.dart';
import '../../domain/invoice_calc.dart';
import '../../domain/pricing.dart';
import '../database.dart';
import 'invoices_repo.dart';
import 'items_repo.dart';
import 'parties_repo.dart';

const String _qDiscounts = r'''
SELECT d.id, d.item_id, d.mode, d.value, d.starts_on, d.ends_on, d.cancelled_at,
       it.name AS item_name, it.code AS item_code
FROM item_discounts d JOIN items it ON it.id = d.item_id
WHERE it.deleted_at IS NULL''';

/// قیمت‌گذاری گروهی، تخفیف‌های زمان‌دار و حذف ایمن دسته‌بندی.
extension ItemsPricing on ItemsRepo {
  /// تخفیف‌های جاری امروز، به‌تفکیک شناسه کالا.
  Map<int, ItemDiscount> activeDiscounts() {
    final today = isoDate(DateTime.now());
    final rows = db.query(
      '$_qDiscounts AND d.cancelled_at IS NULL AND ? BETWEEN d.starts_on AND d.ends_on ORDER BY d.id',
      [today],
    );
    return {
      for (final r in rows) r['item_id'] as int: ItemDiscount.fromRow(r),
    };
  }

  ItemDiscount? activeDiscountOf(int itemId) => activeDiscounts()[itemId];

  List<ItemDiscount> discountsOf(int itemId) => db
      .query('$_qDiscounts AND d.item_id = ? ORDER BY d.id DESC LIMIT 100',
          [itemId])
      .map(ItemDiscount.fromRow)
      .toList();

  /// تخفیف‌های لغو نشده که هنوز تمام نشده‌اند (جاری و آینده).
  List<ItemDiscount> openDiscounts() => db
      .query(
        '$_qDiscounts AND d.cancelled_at IS NULL AND d.ends_on >= ? ORDER BY d.ends_on, d.id',
        [isoDate(DateTime.now())],
      )
      .map(ItemDiscount.fromRow)
      .toList();

  int addDiscounts({
    required List<int> itemIds,
    required String mode,
    required int value,
    required String startsOn,
    required String endsOn,
  }) {
    if (mode != 'percent' && mode != 'amount') {
      throw DomainError('نوع تخفیف نامعتبر است.');
    }
    if (value <= 0) throw DomainError('مقدار تخفیف باید بیشتر از صفر باشد.');
    if (mode == 'percent' && value > 10000) {
      throw DomainError('درصد تخفیف نمی‌تواند بیشتر از ۱۰۰ باشد.');
    }
    if (mode == 'amount' && value > kMaxPrice) {
      throw DomainError('مبلغ تخفیف بیش از حد مجاز است.');
    }
    if (parseIso(startsOn) == null || parseIso(endsOn) == null) {
      throw DomainError('تاریخ نامعتبر است.');
    }
    if (endsOn.compareTo(startsOn) < 0) {
      throw DomainError('تاریخ پایان قبل از تاریخ شروع است.');
    }
    if (itemIds.isEmpty) {
      throw DomainError('موردی برای اعمال تخفیف پیدا نشد.');
    }
    final now = nowIsoUtc();
    return db.transaction(() {
      var n = 0;
      for (final id in itemIds) {
        // تخفیف‌های هم‌پوشان قبلی همین کالا با تخفیف جدید جایگزین می‌شوند
        db.exec(
          'UPDATE item_discounts SET cancelled_at=? WHERE item_id=? AND cancelled_at IS NULL AND starts_on <= ? AND ends_on >= ?',
          [now, id, endsOn, startsOn],
        );
        db.exec(
          'INSERT INTO item_discounts(item_id, mode, value, starts_on, ends_on, created_at) VALUES(?,?,?,?,?,?)',
          [id, mode, value, startsOn, endsOn, now],
        );
        n++;
      }
      return n;
    });
  }

  void cancelDiscount(int id) {
    final c = db.exec(
      'UPDATE item_discounts SET cancelled_at=? WHERE id=? AND cancelled_at IS NULL',
      [nowIsoUtc(), id],
    );
    if (c == 0) throw DomainError('تخفیف پیدا نشد.');
  }

  /// اعمال تغییر قیمت گروهی؛ تعداد کالاهای تغییرکرده را برمی‌گرداند.
  int applyPriceChanges(List<PriceChange> changes) {
    final now = nowIsoUtc();
    return db.transaction(() {
      var n = 0;
      for (final c in changes) {
        if (!c.changed) continue;
        final rows = db.exec(
          'UPDATE items SET sale_price=?, purchase_price=? WHERE id=? AND deleted_at IS NULL',
          [c.newSale, c.newPurchase, c.item.id],
        );
        if (rows == 0) continue;
        db.exec(
          "INSERT INTO price_history(item_id, sale_price, purchase_price, source, changed_at) VALUES(?,?,?,'bulk',?)",
          [c.item.id, c.newSale, c.newPurchase, now],
        );
        n++;
      }
      return n;
    });
  }

  /// نام کالا/خدمت‌های فعالی که در این دسته‌بندی هستند.
  List<String> itemNamesInCategory(int categoryId) => db
      .query(
        'SELECT name FROM items WHERE category_id=? AND deleted_at IS NULL ORDER BY name',
        [categoryId],
      )
      .map((r) => r['name'] as String)
      .toList();

  /// حذف دسته‌بندی. اگر detach=true، کالاهای آن «بدون دسته» می‌شوند.
  /// کالاهای حذف‌شده‌ی قدیمی هم از دسته جدا می‌شوند (علت خطای «وابسته به اطلاعات دیگر»).
  void deleteCategoryDetaching(int id, {required bool detach}) {
    db.transaction(() {
      final active = db.intScalar(
        'SELECT COUNT(*) FROM items WHERE category_id=? AND deleted_at IS NULL',
        [id],
      );
      if (active > 0 && !detach) {
        throw DomainError(
          'این دسته‌بندی در ${faDigits(active)} کالا/خدمت استفاده شده است.',
        );
      }
      db.exec('UPDATE items SET category_id=NULL WHERE category_id=?', [id]);
      db.exec('DELETE FROM categories WHERE id=?', [id]);
    });
  }
}

extension InvoicesCleanup on InvoicesRepo {
  /// حذف فاکتور همراه با پرداخت‌هایش (در یک تراکنش).
  void deleteWithPayments(int id) {
    db.transaction(() {
      db.exec(
        'UPDATE payments SET deleted_at=? WHERE invoice_id=? AND deleted_at IS NULL',
        [nowIsoUtc(), id],
      );
      delete(id);
    });
  }

  /// حذف همه فاکتورها و پرداخت‌های یک طرف‌حساب (برای حذف حسابِ دارای مانده).
  void deleteAllOfParty(int partyId) {
    db.transaction(() {
      db.exec(
        'UPDATE payments SET deleted_at=? WHERE party_id=? AND deleted_at IS NULL',
        [nowIsoUtc(), partyId],
      );
      final ids = db.query(
        'SELECT id FROM invoices WHERE party_id=? AND deleted_at IS NULL',
        [partyId],
      );
      for (final r in ids) {
        delete(r['id'] as int);
      }
    });
  }
}

extension PartiesActions on PartiesRepo {
  void setActive(int id, bool active) {
    final c = db.exec(
      'UPDATE parties SET is_active=? WHERE id=? AND deleted_at IS NULL',
      [active ? 1 : 0, id],
    );
    if (c == 0) throw DomainError('مورد پیدا نشد.');
  }
}
