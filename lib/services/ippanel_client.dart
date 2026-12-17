import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

/// خطای ارتباط با IPPanel. fatal=true یعنی ادامه‌ی ارسال بی‌فایده است (مثلاً کلید نامعتبر).
class IppanelException implements Exception {
  final String message;
  final int? status;
  final bool fatal;
  const IppanelException(this.message, {this.status, this.fatal = false});

  @override
  String toString() => message;
}

class PanelCredit {
  final double credit;
  const PanelCredit(this.credit);
}

class PatternVar {
  final String name;
  final int len;
  const PatternVar(this.name, this.len);
}

class PanelPattern {
  final String code;
  final String title;
  final String message;
  final String status;
  final String statusLabel;
  final String delimiter;
  final List<PatternVar> vars;

  const PanelPattern({
    required this.code,
    required this.title,
    required this.message,
    required this.status,
    required this.statusLabel,
    required this.delimiter,
    required this.vars,
  });

  bool get isActive => status == 'active';

  static RegExp _re(String d) {
    final e = RegExp.escape(d);
    return RegExp('$e([A-Za-z_][A-Za-z0-9_]*)$e');
  }

  /// نام متغیرهای داخل متن پترن (مثل %name%) به‌ترتیب و بدون تکرار.
  static List<String> variablesOf(String message, [String delimiter = '%']) {
    final out = <String>[];
    for (final m in _re(delimiter).allMatches(message)) {
      final n = m.group(1)!;
      if (!out.contains(n)) out.add(n);
    }
    return out;
  }

  String render(Map<String, String> values) => message.replaceAllMapped(
        _re(delimiter),
        (m) => values[m.group(1)] ?? m.group(0)!,
      );

  static String _label(String s, String fa) {
    if (fa.isNotEmpty) return fa;
    return switch (s) {
      'active' => 'فعال',
      'pending' => 'در انتظار تأیید',
      'inactive' => 'غیرفعال/رد شده',
      _ => s,
    };
  }

  factory PanelPattern.fromJson(Map<String, dynamic> j) {
    final msg = '${j['pattern_message'] ?? j['message'] ?? ''}';
    final d = '${j['delimiter'] ?? '%'}';
    final vars = <PatternVar>[];
    final raw = j['variable'];
    if (raw is List) {
      for (final v in raw) {
        if (v is Map && '${v['name'] ?? ''}'.isNotEmpty) {
          vars.add(PatternVar('${v['name']}', (v['len'] as num?)?.toInt() ?? 0));
        }
      }
    }
    if (vars.isEmpty) {
      for (final n in variablesOf(msg, d)) {
        vars.add(PatternVar(n, 0));
      }
    }
    final st = '${j['pattern_status'] ?? j['status'] ?? ''}';
    return PanelPattern(
      code: '${j['code'] ?? ''}',
      title: '${j['title'] ?? ''}',
      message: msg,
      status: st,
      statusLabel: _label(st, '${j['pattern_status_fa'] ?? ''}'),
      delimiter: d.isEmpty ? '%' : d,
      vars: vars,
    );
  }
}

class PanelPhonebook {
  final int id;
  final String title;
  final int count;
  const PanelPhonebook(this.id, this.title, this.count);
}

class PanelRecipient {
  /// شماره به‌شکل 09xxxxxxxxx
  final String mobile;

  /// 0 ارسال به اپراتور، 1 دریافت توسط اپراتور، 2 تحویل شد، 3 تحویل نشد، 4 لیست سیاه
  final int status;
  final int parts;
  const PanelRecipient(this.mobile, this.status, this.parts);
}

class PanelBulk {
  final double? cost;
  const PanelBulk(this.cost);
}

class IppanelClient {
  static const String base = 'https://edge.ippanel.com/v1';

  final String apiKey;
  final http.Client _client;

  IppanelClient(this.apiKey, [http.Client? client])
      : _client = client ?? http.Client();

  void close() => _client.close();

  static String toE164(String mobile09) => '+98${mobile09.substring(1)}';

  static String fromE164(String s) {
    var d = s.replaceAll(RegExp(r'[^0-9]'), '');
    if (d.startsWith('98') && d.length == 12) d = '0${d.substring(2)}';
    return d;
  }

  static String _fmtUtc(DateTime t) {
    final u = t.toUtc();
    String p(int n, [int w = 2]) => n.toString().padLeft(w, '0');
    return '${p(u.year, 4)}-${p(u.month)}-${p(u.day)} ${p(u.hour)}:${p(u.minute)}:${p(u.second)}';
  }

  Future<Map<String, dynamic>> _call(
    String method,
    String path, {
    Map<String, String>? query,
    Map<String, Object?>? body,
  }) async {
    final uri = Uri.parse('$base$path').replace(queryParameters: query);
    final headers = <String, String>{
      'Authorization': apiKey,
      'Accept': 'application/json',
      'Content-Type': 'application/json; charset=utf-8',
    };
    final http.Response res;
    try {
      final f = method == 'GET'
          ? _client.get(uri, headers: headers)
          : _client.post(uri, headers: headers, body: jsonEncode(body ?? {}));
      res = await f.timeout(const Duration(seconds: 25));
    } on TimeoutException {
      throw const IppanelException(
        'پاسخی از IPPanel دریافت نشد. اتصال اینترنت را بررسی کنید.',
      );
    } catch (_) {
      throw const IppanelException(
        'اتصال به IPPanel برقرار نشد. اتصال اینترنت را بررسی کنید.',
      );
    }

    Map<String, dynamic>? j;
    try {
      final d = jsonDecode(utf8.decode(res.bodyBytes));
      if (d is Map<String, dynamic>) j = d;
    } catch (_) {}

    final meta = j?['meta'];
    final ok = res.statusCode >= 200 &&
        res.statusCode < 300 &&
        meta is Map &&
        meta['status'] == true;
    if (ok) return j!;

    if (res.statusCode == 401 || res.statusCode == 403) {
      throw IppanelException(
        'کلید API نامعتبر است یا اجازه‌ی این عملیات را ندارد.',
        status: res.statusCode,
        fatal: true,
      );
    }
    var msg = meta is Map ? '${meta['message'] ?? ''}'.trim() : '';
    if (meta is Map && meta['errors'] is Map) {
      final errs = (meta['errors'] as Map).values.expand((v) => v is List ? v : [v]);
      final first = errs.isEmpty ? '' : '${errs.first}';
      if (first.isNotEmpty) msg = msg.isEmpty ? first : '$msg: $first';
    }
    if (msg.isEmpty) msg = 'خطای IPPanel (کد ${res.statusCode}).';
    throw IppanelException(msg, status: res.statusCode);
  }

  Map<String, dynamic> _data(Map<String, dynamic> j) {
    final d = j['data'];
    return d is Map<String, dynamic> ? d : <String, dynamic>{};
  }

  double? _num(Object? v) => v == null ? null : double.tryParse('$v');

  // ── حساب ──
  Future<PanelCredit> credit() async {
    final j = await _call('GET', '/api/payment/credit/mine');
    return PanelCredit(_num(_data(j)['credit']) ?? 0);
  }

  // ── ارسال ──
  /// ارسال متن آزاد؛ شناسه‌ی ارسال (outbox) را برمی‌گرداند.
  Future<String?> sendText({
    required String line,
    required String message,
    required List<String> recipients,
    DateTime? sendAt,
  }) async {
    final j = await _call(
      'POST',
      '/api/send',
      body: {
        'sending_type': 'webservice',
        'from_number': line,
        'message': message,
        'params': {'recipients': recipients},
        if (sendAt != null) 'send_time': _fmtUtc(sendAt),
      },
    );
    return _firstId(j);
  }

  Future<String?> sendPattern({
    required String line,
    required String code,
    required String recipient,
    required Map<String, String> params,
    int? phonebookId,
    String? contactName,
  }) async {
    final j = await _call(
      'POST',
      '/api/send',
      body: {
        'sending_type': 'pattern',
        'from_number': line,
        'code': code,
        'recipients': [recipient],
        'params': params,
        if (phonebookId != null)
          'phonebook': {
            'id': phonebookId,
            if (contactName != null && contactName.isNotEmpty) 'name': contactName,
          },
      },
    );
    return _firstId(j);
  }

  String? _firstId(Map<String, dynamic> j) {
    final ids = _data(j)['message_outbox_ids'];
    if (ids is List && ids.isNotEmpty) return '${ids.first}';
    return null;
  }

  // ── پترن‌ها ──
  Future<List<PanelPattern>> patterns() async {
    final j = await _call(
      'GET',
      '/api/patterns',
      query: {'page': '1', 'per_page': '100'},
    );
    final d = j['data'];
    final list = d is List ? d : (d is Map ? (d['data'] ?? d['patterns']) : null);
    if (list is! List) return [];
    return [
      for (final p in list)
        if (p is Map<String, dynamic>) PanelPattern.fromJson(p),
    ];
  }

  Future<PanelPattern> createPattern({
    required String title,
    required String description,
    required String message,
    String website = '',
  }) async {
    final names = PanelPattern.variablesOf(message);
    final j = await _call(
      'POST',
      '/api/patterns/normal',
      body: {
        'title': title,
        'description': description,
        'is_share': false,
        'message': message,
        if (website.isNotEmpty) 'website': website,
        'variable': [
          for (final n in names) {'name': n, 'type': 'string'},
        ],
      },
    );
    final d = _data(j);
    return PanelPattern.fromJson({
      'title': title,
      'pattern_message': message,
      'pattern_status': 'pending',
      ...d,
    });
  }

  // ── دفترچه تلفن ──
  Future<List<PanelPhonebook>> phonebooks() async {
    final j = await _call(
      'GET',
      '/api/phonebooks/list-new',
      query: {'page': '1', 'per_page': '100'},
    );
    final d = j['data'];
    final list = d is List ? d : (d is Map ? d['data'] : null);
    if (list is! List) return [];
    return [
      for (final p in list)
        if (p is Map)
          PanelPhonebook(
            (p['id'] as num?)?.toInt() ?? int.tryParse('${p['id']}') ?? 0,
            '${p['title'] ?? p['name'] ?? ''}',
            (p['numbers_count'] as num?)?.toInt() ?? 0,
          ),
    ];
  }

  Future<PanelPhonebook> createPhonebook(String title) async {
    final j = await _call('POST', '/api/phonebooks', body: {'title': title});
    final d = _data(j);
    final id = (d['id'] as num?)?.toInt() ?? int.tryParse('${d['id']}') ?? 0;
    if (id == 0) {
      throw const IppanelException('ساخت دفترچه انجام نشد (شناسه دریافت نشد).');
    }
    return PanelPhonebook(id, title, 0);
  }

  /// افزودن شماره‌ها (09xxxxxxxxx) به دفترچه؛ تعداد ارسال‌شده را برمی‌گرداند.
  Future<int> addContacts(
    int phonebookId,
    List<({String mobile, String name})> contacts,
  ) async {
    var sent = 0;
    for (var i = 0; i < contacts.length; i += 200) {
      final chunk = contacts.sublist(
        i,
        i + 200 > contacts.length ? contacts.length : i + 200,
      );
      await _call(
        'POST',
        '/api/phonebooks/numbers/add-list-new',
        body: {
          'list': [
            for (final c in chunk)
              {
                'number': toE164(c.mobile),
                'name': c.name,
                'phonebook_id': '$phonebookId',
              },
          ],
        },
      );
      sent += chunk.length;
    }
    return sent;
  }

  // ── گزارش ارسال ──
  /// وضعیت تحویل هر گیرنده برای یک ارسال.
  Future<List<PanelRecipient>> recipients(String bulkId) async {
    final out = <PanelRecipient>[];
    var page = 1;
    while (page <= 20) {
      final j = await _call(
        'GET',
        '/api/report/recipients',
        query: {'page': '$page', 'per_page': '100', 'bulk_id': bulkId},
      );
      final d = j['data'];
      final list = d is List ? d : (d is Map ? d['data'] : null);
      if (list is List) {
        for (final r in list) {
          if (r is Map) {
            out.add(
              PanelRecipient(
                fromE164('${r['recipient'] ?? r['mobile'] ?? ''}'),
                int.tryParse('${r['message_status'] ?? r['status'] ?? ''}') ?? 0,
                (r['parts'] as num?)?.toInt() ?? int.tryParse('${r['parts']}') ?? 1,
              ),
            );
          }
        }
      }
      final meta = j['meta'];
      final last = meta is Map ? (meta['last_page'] as num?)?.toInt() : null;
      if (last == null || page >= last) break;
      page++;
    }
    return out;
  }

  /// هزینه‌ی کل یک ارسال (به همان واحدی که پنل گزارش می‌کند).
  Future<PanelBulk> bulk(String bulkId) async {
    final j = await _call(
      'GET',
      '/api/report/by_bulk',
      query: {'messages_outbox_id': bulkId},
    );
    return PanelBulk(_num(_data(j)['cost']));
  }
}
