import '../core/utils/format.dart';
import '../data/database.dart';
import '../data/repos/sms_repo.dart';
import 'ippanel_client.dart';

/// info: اطلاع‌رسانی  |  promo: تبلیغاتی (فقط برای مشتریان دارای رضایت)
enum SmsKind { info, promo }

extension SmsKindX on SmsKind {
  String get db => name;
  String get label => switch (this) {
        SmsKind.info => 'اطلاع‌رسانی',
        SmsKind.promo => 'تبلیغاتی',
      };
  bool get needsConsent => this == SmsKind.promo;
}

String deliveryLabel(String? d) => switch (d) {
      null => 'در انتظار گزارش',
      '0' => 'ارسال به اپراتور',
      '1' => 'دریافت توسط اپراتور',
      '2' => 'تحویل شد',
      '3' => 'تحویل نشد',
      '4' => 'لیست سیاه',
      _ => d,
    };

class SmsRecipient {
  final int? partyId;
  final String name;
  final String mobile;
  final bool consent;
  final int balance;
  const SmsRecipient({
    this.partyId,
    required this.name,
    required this.mobile,
    required this.consent,
    this.balance = 0,
  });
}

class SmsOutcome {
  final int sent;
  final int failed;
  final int skippedNoConsent;
  final String batchId;
  final List<String> errors;
  final bool stoppedEarly;
  final bool scheduled;
  const SmsOutcome({
    required this.sent,
    required this.failed,
    required this.skippedNoConsent,
    required this.batchId,
    required this.errors,
    required this.stoppedEarly,
    this.scheduled = false,
  });
}

enum PatternSource { fixed, customerName, businessName, balance, mobile }

class PatternBinding {
  final PatternSource source;
  final String fixed;
  const PatternBinding(this.source, [this.fixed = '']);
}

class SmsSender {
  final IppanelClient client;
  final SmsRepo repo;
  SmsSender(this.client, this.repo);

  static const int maxPerRequest = 100;
  static const int maxLength = 600;

  static String personalize(String template, String name) => template.replaceAll(
        '{name}',
        name.trim().isEmpty ? 'مشتری گرامی' : name.trim(),
      );

  static String? validate(String template) {
    final t = template.trim();
    if (t.length < 2) return 'متن پیامک را وارد کنید.';
    if (t.length > maxLength) return 'متن پیامک بیش از $maxLength کاراکتر است.';
    return null;
  }

  static int parts(String text) {
    if (text.isEmpty) return 0;
    final unicode = text.runes.any((r) => r > 127);
    final single = unicode ? 70 : 160;
    final multi = unicode ? 67 : 153;
    return text.length <= single ? 1 : (text.length / multi).ceil();
  }

  /// حذف تکراری‌ها و رعایت رضایت مشتری.
  ({List<SmsRecipient> targets, int skipped}) _filter(
    List<SmsRecipient> recipients,
    SmsKind kind,
  ) {
    var skipped = 0;
    final seen = <String>{};
    final targets = <SmsRecipient>[];
    for (final r in recipients) {
      if (kind.needsConsent && !r.consent) {
        skipped++;
        continue;
      }
      if (seen.add(r.mobile)) targets.add(r);
    }
    if (targets.isEmpty) {
      throw DomainError(
        skipped > 0
            ? 'هیچ‌یک از گیرندگان انتخاب‌شده رضایت دریافت پیامک نداده‌اند.'
            : 'گیرنده‌ای انتخاب نشده است.',
      );
    }
    return (targets: targets, skipped: skipped);
  }

  /// ارسال متن آزاد با خط انتخابی؛ در صورت دادن sendAt، ارسال زمان‌بندی می‌شود.
  Future<SmsOutcome> sendText({
    required List<SmsRecipient> recipients,
    required String template,
    required SmsKind kind,
    required String line,
    DateTime? sendAt,
    void Function(int done, int total)? onProgress,
  }) async {
    final err = validate(template);
    if (err != null) throw DomainError(err);
    if (line.trim().isEmpty) throw DomainError('خط ارسال را انتخاب کنید.');
    if (sendAt != null &&
        sendAt.isBefore(DateTime.now().add(const Duration(minutes: 2)))) {
      throw DomainError('زمان ارسال باید حداقل چند دقیقه بعد از اکنون باشد.');
    }
    final f = _filter(recipients, kind);
    final targets = f.targets;
    final batch = '${DateTime.now().microsecondsSinceEpoch}';
    final sendTimeIso = sendAt?.toUtc().toIso8601String();

    var sent = 0, failed = 0, done = 0;
    var stopped = false;
    final errors = <String>[];

    void note(SmsRecipient r, String msg, String? outbox, String? e) {
      repo.log(
        partyId: r.partyId,
        mobile: r.mobile,
        message: msg,
        kind: kind.db,
        ok: e == null,
        error: e,
        batchId: batch,
        outboxId: outbox,
        line: line,
        sendTime: sendTimeIso,
      );
      if (e == null) {
        sent++;
      } else {
        failed++;
        if (!errors.contains(e) && errors.length < 5) errors.add(e);
      }
      done++;
      onProgress?.call(done, targets.length);
    }

    final personalized = template.contains('{name}');
    final groups = <List<SmsRecipient>>[];
    if (personalized) {
      for (final r in targets) {
        groups.add([r]);
      }
    } else {
      for (var i = 0; i < targets.length; i += maxPerRequest) {
        groups.add(
          targets.sublist(
            i,
            i + maxPerRequest > targets.length ? targets.length : i + maxPerRequest,
          ),
        );
      }
    }

    for (var gi = 0; gi < groups.length; gi++) {
      final g = groups[gi];
      final msg = personalized ? personalize(template, g.first.name) : template;
      try {
        final id = await client.sendText(
          line: line,
          message: msg,
          recipients: [for (final r in g) IppanelClient.toE164(r.mobile)],
          sendAt: sendAt,
        );
        for (final r in g) {
          note(r, msg, id, null);
        }
      } on IppanelException catch (e) {
        for (final r in g) {
          note(r, msg, null, e.message);
        }
        if (e.fatal) {
          stopped = true;
          for (var k = gi + 1; k < groups.length; k++) {
            for (final r in groups[k]) {
              note(
                r,
                personalized ? personalize(template, r.name) : template,
                null,
                e.message,
              );
            }
          }
          break;
        }
      }
    }
    return SmsOutcome(
      sent: sent,
      failed: failed,
      skippedNoConsent: f.skipped,
      batchId: batch,
      errors: errors,
      stoppedEarly: stopped,
      scheduled: sendAt != null,
    );
  }

  String _valueFor(
    PatternBinding b,
    SmsRecipient r,
    String businessName,
    int len,
  ) {
    var v = switch (b.source) {
      PatternSource.fixed => b.fixed.trim(),
      PatternSource.customerName =>
        r.name.trim().isEmpty ? 'مشتری گرامی' : r.name.trim(),
      PatternSource.businessName => businessName,
      PatternSource.balance => r.balance > 0 ? fmtMoney(r.balance) : '۰',
      PatternSource.mobile => faDigits(r.mobile),
    };
    if (v.isEmpty) v = '-';
    if (len > 0 && v.length > len) v = v.substring(0, len);
    return v;
  }

  /// ارسال با پترن (برای هر گیرنده یک درخواست جدا).
  Future<SmsOutcome> sendPattern({
    required List<SmsRecipient> recipients,
    required PanelPattern pattern,
    required Map<String, PatternBinding> bindings,
    required String line,
    required String businessName,
    SmsKind kind = SmsKind.info,
    int? phonebookId,
    void Function(int done, int total)? onProgress,
  }) async {
    if (!pattern.isActive) {
      throw DomainError('این پترن هنوز در IPPanel تأیید/فعال نشده است.');
    }
    if (line.trim().isEmpty) throw DomainError('خط ارسال پترن را در تنظیمات وارد کنید.');
    for (final v in pattern.vars) {
      if (!bindings.containsKey(v.name)) {
        throw DomainError('برای متغیر «${v.name}» مقدار تعیین نشده است.');
      }
    }
    final f = _filter(recipients, kind);
    final targets = f.targets;
    final batch = '${DateTime.now().microsecondsSinceEpoch}';

    var sent = 0, failed = 0, done = 0, consecutive = 0;
    var stopped = false;
    final errors = <String>[];

    for (var i = 0; i < targets.length; i++) {
      final r = targets[i];
      final params = <String, String>{
        for (final v in pattern.vars)
          v.name: _valueFor(bindings[v.name]!, r, businessName, v.len),
      };
      final text = pattern.render(params);
      String? outbox;
      String? error;
      try {
        outbox = await client.sendPattern(
          line: line,
          code: pattern.code,
          recipient: IppanelClient.toE164(r.mobile),
          params: params,
          phonebookId: phonebookId,
          contactName: r.name,
        );
      } on IppanelException catch (e) {
        error = e.message;
        if (e.fatal) stopped = true;
      }
      repo.log(
        partyId: r.partyId,
        mobile: r.mobile,
        message: text,
        kind: kind.db,
        ok: error == null,
        error: error,
        batchId: batch,
        outboxId: outbox,
        line: line,
        patternCode: pattern.code,
      );
      if (error == null) {
        sent++;
        consecutive = 0;
      } else {
        failed++;
        consecutive++;
        if (!errors.contains(error) && errors.length < 5) errors.add(error);
      }
      done++;
      onProgress?.call(done, targets.length);

      if (stopped || consecutive >= 5) {
        stopped = true;
        final msg = error ?? 'ارسال به‌دلیل خطاهای پیاپی متوقف شد.';
        for (var k = i + 1; k < targets.length; k++) {
          final rk = targets[k];
          repo.log(
            partyId: rk.partyId,
            mobile: rk.mobile,
            message: pattern.message,
            kind: kind.db,
            ok: false,
            error: msg,
            batchId: batch,
            line: line,
            patternCode: pattern.code,
          );
          failed++;
          done++;
        }
        onProgress?.call(done, targets.length);
        break;
      }
    }
    return SmsOutcome(
      sent: sent,
      failed: failed,
      skippedNoConsent: f.skipped,
      batchId: batch,
      errors: errors,
      stoppedEarly: stopped,
    );
  }
}

/// دریافت وضعیت تحویل و هزینه‌ی ارسال‌ها از پنل IPPanel.
class SmsTracker {
  final IppanelClient client;
  final SmsRepo repo;
  SmsTracker(this.client, this.repo);

  /// تعداد ارسال‌های بررسی‌شده را برمی‌گرداند.
  Future<int> refresh({int days = 7}) async {
    final ids = repo.openOutboxIds(days: days);
    var n = 0;
    for (final id in ids) {
      try {
        final rs = await client.recipients(id);
        for (final r in rs) {
          repo.setDelivery(id, r.mobile, r.status, r.parts);
        }
        final b = await client.bulk(id);
        final c = b.cost;
        if (c != null) repo.setCost(id, c);
        n++;
      } on IppanelException catch (e) {
        if (e.fatal) rethrow;
        // ارسال‌های زمان‌بندی‌شده یا بسیار تازه ممکن است هنوز گزارش نداشته باشند
      }
    }
    return n;
  }
}
