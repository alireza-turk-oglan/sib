import '../../core/utils/format.dart';
import '../database.dart';

/// یک ردیف تاریخچه‌ی پیامک، همراه با جزئیات ارسال و وضعیت تحویل.
class SmsEntry {
  final int id;
  final int? partyId;
  final String name;
  final String mobile;
  final String message;
  final String kind;
  final String status;
  final String? error;
  final String batchId;
  final String createdAt;
  final String? outboxId;
  final String? line;
  final String? patternCode;
  final String? sendTime;

  /// null = هنوز گزارش نگرفته‌ایم؛ 0..4 مطابق گزارش IPPanel
  final String? delivery;
  final int? parts;
  final double? cost;

  const SmsEntry({
    required this.id,
    this.partyId,
    required this.name,
    required this.mobile,
    required this.message,
    required this.kind,
    required this.status,
    this.error,
    required this.batchId,
    required this.createdAt,
    this.outboxId,
    this.line,
    this.patternCode,
    this.sendTime,
    this.delivery,
    this.parts,
    this.cost,
  });

  factory SmsEntry.fromRow(Map<String, Object?> r) => SmsEntry(
        id: r['id'] as int,
        partyId: r['party_id'] as int?,
        name: (r['name'] as String?) ?? '',
        mobile: r['mobile'] as String,
        message: r['message'] as String,
        kind: r['kind'] as String,
        status: r['status'] as String,
        error: r['error'] as String?,
        batchId: r['batch_id'] as String,
        createdAt: r['created_at'] as String,
        outboxId: r['outbox_id'] as String?,
        line: r['line'] as String?,
        patternCode: r['pattern_code'] as String?,
        sendTime: r['send_time'] as String?,
        delivery: r['delivery'] as String?,
        parts: r['parts'] as int?,
        cost: (r['cost'] as num?)?.toDouble(),
      );
}

const String _qHistory = r'''
SELECT s.id, s.party_id, s.mobile, s.message, s.kind, s.status, s.error, s.batch_id, s.created_at,
       s.outbox_id, s.line, s.pattern_code, s.send_time, s.delivery, s.parts, s.cost,
       COALESCE(p.name, '') AS name
FROM sms_log s LEFT JOIN parties p ON p.id = s.party_id
ORDER BY s.id DESC LIMIT ?''';

class SmsRepo {
  final AppDatabase db;
  SmsRepo(this.db);

  void log({
    int? partyId,
    required String mobile,
    required String message,
    required String kind,
    required bool ok,
    String? error,
    required String batchId,
    String? outboxId,
    String? line,
    String? patternCode,
    String? sendTime,
  }) {
    db.exec(
      'INSERT INTO sms_log(party_id, mobile, message, kind, status, error, batch_id, created_at, outbox_id, line, pattern_code, send_time) VALUES(?,?,?,?,?,?,?,?,?,?,?,?)',
      [
        partyId,
        mobile,
        message,
        kind,
        ok ? 'sent' : 'failed',
        ok ? null : error,
        batchId,
        nowIsoUtc(),
        outboxId,
        line,
        patternCode,
        sendTime,
      ],
    );
  }

  List<SmsEntry> history({int limit = 300}) =>
      db.query(_qHistory, [limit]).map(SmsEntry.fromRow).toList();

  int failedCount(String batchId) => db.intScalar(
        "SELECT COUNT(*) FROM sms_log WHERE batch_id=? AND status='failed'",
        [batchId],
      );

  List<int> failedPartyIds(String batchId) => db
      .query(
        "SELECT DISTINCT party_id FROM sms_log WHERE batch_id=? AND status='failed' AND party_id IS NOT NULL",
        [batchId],
      )
      .map((r) => r['party_id'] as int)
      .toList();

  /// شناسه‌ی ارسال‌هایی که وضعیت تحویل نهایی ندارند (در چند روز اخیر).
  List<String> openOutboxIds({int days = 7, int limit = 60}) {
    final cutoff = DateTime.now()
        .toUtc()
        .subtract(Duration(days: days))
        .toIso8601String();
    return db
        .query(
          "SELECT DISTINCT outbox_id FROM sms_log WHERE status='sent' AND outbox_id IS NOT NULL AND created_at >= ? AND (delivery IS NULL OR delivery IN ('0','1')) ORDER BY id DESC LIMIT ?",
          [cutoff, limit],
        )
        .map((r) => r['outbox_id'] as String)
        .toList();
  }

  void setDelivery(String outboxId, String mobile, int status, int parts) {
    db.exec(
      'UPDATE sms_log SET delivery=?, parts=?, checked_at=? WHERE outbox_id=? AND mobile=?',
      ['$status', parts, nowIsoUtc(), outboxId, mobile],
    );
  }

  void setCost(String outboxId, double cost) {
    db.exec('UPDATE sms_log SET cost=? WHERE outbox_id=?', [cost, outboxId]);
  }
}
