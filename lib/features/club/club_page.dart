import 'package:flutter/material.dart';

import '../../app/app_scope.dart';
import '../../core/platform/app_log.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/format.dart';
import '../../core/utils/jalali.dart';
import '../../core/widgets/common.dart';
import '../../core/widgets/inputs.dart';
import '../../core/widgets/jalali_picker.dart';
import '../../data/database.dart' show DomainError;
import '../../data/models.dart';
import '../../data/repos/sms_repo.dart';
import '../../services/club_service.dart';
import '../../services/ippanel_client.dart';
import '../../services/sms_sender.dart';
import 'club_setup.dart';

const List<String> _textTemplates = [
  'سلام {name} عزیز، تخفیف ویژه ما برای شما! برای اطلاع از جزئیات تماس بگیرید.',
  'مشتری گرامی {name}، محصولات جدید رسید. منتظر دیدار شما هستیم.',
  'سلام {name} عزیز، فاکتور شما آماده است. با تشکر از خرید شما.',
];

const Map<PatternSource, String> _sourceLabels = {
  PatternSource.fixed: 'متن ثابت',
  PatternSource.customerName: 'نام مشتری',
  PatternSource.businessName: 'نام کسب‌وکار',
  PatternSource.balance: 'مانده حساب مشتری',
  PatternSource.mobile: 'شماره موبایل مشتری',
};

PatternSource _guessSource(String name) {
  final n = name.toLowerCase();
  if (n == 'name' || n.contains('customer') || n.contains('fullname')) {
    return PatternSource.customerName;
  }
  if (n == 'shop' || n == 'store' || n == 'company' || n.contains('business')) {
    return PatternSource.businessName;
  }
  if (n == 'amount' || n == 'debt' || n == 'balance') return PatternSource.balance;
  if (n == 'mobile' || n == 'phone') return PatternSource.mobile;
  return PatternSource.fixed;
}

/// نوشتن و ارسال پیامک: «پترن» (اطلاع‌رسانی) یا «متن آزاد» (تبلیغاتی/متفرقه با خط انتخابی و زمان‌بندی).
/// هم در صفحه‌ی باشگاه و هم در پیامک سریع استفاده می‌شود.
class SmsComposer extends StatefulWidget {
  final List<Party> Function() recipients;
  final ValueChanged<SmsKind>? onKindChanged;
  final ValueChanged<SmsOutcome>? onSent;
  final String initialText;
  final bool initialPatternMode;
  final bool initialPromo;

  const SmsComposer({
    super.key,
    required this.recipients,
    this.onKindChanged,
    this.onSent,
    this.initialText = '',
    this.initialPatternMode = true,
    this.initialPromo = true,
  });

  @override
  State<SmsComposer> createState() => SmsComposerState();
}

class SmsComposerState extends State<SmsComposer> {
  late bool patternMode = widget.initialPatternMode;
  late bool promo = widget.initialPromo;
  late final TextEditingController _msg = TextEditingController(text: widget.initialText);
  final _customLine = TextEditingController();
  String lineChoice = kClubTextLines.first;
  bool schedule = false;
  DateTime schedDate = DateTime.now().add(const Duration(days: 1));
  TimeOfDay schedTime = const TimeOfDay(hour: 10, minute: 0);

  bool hasKey = true;
  bool loadingPatterns = false;
  String? patternError;
  List<PanelPattern> patterns = [];
  String? patternCode;
  final Map<String, PatternSource> src = {};
  final Map<String, TextEditingController> fixed = {};

  bool sending = false;
  int done = 0;
  int total = 0;

  SmsKind get kind => patternMode ? SmsKind.info : (promo ? SmsKind.promo : SmsKind.info);

  PanelPattern? get pattern {
    for (final p in patterns) {
      if (p.code == patternCode) return p;
    }
    return null;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      reload();
      widget.onKindChanged?.call(kind);
    });
  }

  @override
  void dispose() {
    _msg.dispose();
    _customLine.dispose();
    for (final c in fixed.values) {
      c.dispose();
    }
    super.dispose();
  }

  /// بارگذاری وضعیت اتصال، خط ارسال و فهرست پترن‌های فعال.
  Future<void> reload() async {
    final club = clubOf(context);
    final has = await club.hasKey();
    if (!mounted) return;
    final line = club.textLine;
    setState(() {
      hasKey = has;
      if (kClubTextLines.contains(line)) {
        lineChoice = line;
      } else {
        lineChoice = 'custom';
        _customLine.text = line;
      }
    });
    if (!has) return;
    setState(() {
      loadingPatterns = true;
      patternError = null;
    });
    try {
      final r = await club.withClient((c) => c.patterns());
      if (!mounted) return;
      setState(() {
        patterns = r;
        final active = r.where((p) => p.isActive).toList();
        if (active.isNotEmpty && !active.any((p) => p.code == patternCode)) {
          _selectPattern(active.first.code);
        }
      });
    } catch (e) {
      if (mounted) setState(() => patternError = '$e');
    } finally {
      if (mounted) setState(() => loadingPatterns = false);
    }
  }

  void _selectPattern(String? code) {
    patternCode = code;
    final p = pattern;
    if (p == null) return;
    for (final v in p.vars) {
      src.putIfAbsent(v.name, () => _guessSource(v.name));
      fixed.putIfAbsent(v.name, () => TextEditingController());
    }
  }

  void _notify() => widget.onKindChanged?.call(kind);

  DateTime? get _sendAt => schedule
      ? DateTime(schedDate.year, schedDate.month, schedDate.day, schedTime.hour, schedTime.minute)
      : null;

  Future<void> _pickTime() async {
    final t = await showTimePicker(context: context, initialTime: schedTime);
    if (t != null) setState(() => schedTime = t);
  }

  Future<void> _send() async {
    final app = context.app;
    final svc = context.svc;
    final club = clubOf(context);
    final recs = [
      for (final p in widget.recipients())
        if (p.mobile != null)
          SmsRecipient(
            partyId: p.id,
            name: p.name,
            mobile: p.mobile!,
            consent: p.smsConsent,
            balance: p.balance,
          ),
    ];
    if (recs.isEmpty) {
      toast(context, 'گیرنده‌ای انتخاب نشده است.', error: true);
      return;
    }

    final String confirmMsg;
    final String line;
    final p = pattern;
    if (patternMode) {
      if (p == null || !p.isActive) {
        toast(context, 'یک پترن فعال انتخاب کنید.', error: true);
        return;
      }
      line = club.patternLine;
      confirmMsg = 'پیامک با پترن «${p.title}» برای ${faDigits(recs.length)} نفر ارسال می‌شود. ادامه می‌دهید؟';
    } else {
      final err = SmsSender.validate(_msg.text);
      if (err != null) {
        toast(context, err, error: true);
        return;
      }
      line = lineChoice == 'custom' ? _customLine.text.trim() : lineChoice;
      final at = _sendAt;
      if (at != null && at.isBefore(DateTime.now().add(const Duration(minutes: 2)))) {
        toast(context, 'زمان ارسال باید حداقل چند دقیقه بعد از اکنون باشد.', error: true);
        return;
      }
      confirmMsg =
          'پیامک ${kind.label} برای ${faDigits(recs.length)} نفر (حدود ${faDigits(SmsSender.parts(_msg.text))} بخش برای هر پیام) از خط $line '
          '${at == null ? 'همین الان ارسال می‌شود' : 'در ${fmtJalaliLong(isoDate(at))} ساعت ${faDigits('${at.hour.toString().padLeft(2, '0')}:${at.minute.toString().padLeft(2, '0')}')} ارسال می‌شود'}. ادامه می‌دهید؟';
    }
    if (!await confirmDialog(context, title: 'ارسال پیامک', message: confirmMsg, confirmLabel: 'ارسال')) {
      return;
    }
    if (!mounted) return;

    final client = await club.client();
    if (client == null) {
      if (mounted) toast(context, 'ابتدا کلید API پنل IPPanel را در «تنظیمات پیامک» وارد کنید.', error: true);
      return;
    }
    setState(() {
      sending = true;
      done = 0;
      total = recs.length;
    });
    SmsOutcome? out;
    try {
      final sender = SmsSender(client, svc.sms);
      void progress(int d, int t) {
        if (mounted) setState(() => done = d);
      }

      if (patternMode) {
        out = await sender.sendPattern(
          recipients: recs,
          pattern: p!,
          bindings: {
            for (final v in p.vars)
              v.name: PatternBinding(src[v.name] ?? PatternSource.fixed, fixed[v.name]?.text ?? ''),
          },
          line: line,
          businessName: app.profile.displayName,
          kind: kind,
          phonebookId: club.phonebookAuto ? club.phonebookId : null,
          onProgress: progress,
        );
      } else {
        club.textLine = line;
        out = await sender.sendText(
          recipients: recs,
          template: _msg.text,
          kind: kind,
          line: line,
          sendAt: _sendAt,
          onProgress: progress,
        );
      }
    } on DomainError catch (e) {
      if (mounted) toast(context, e.message, error: true);
    } catch (e, st) {
      Log.error('sms send failed', e, st);
      if (mounted) toast(context, 'خطای غیرمنتظره در ارسال: $e', error: true);
    } finally {
      client.close();
      if (mounted) setState(() => sending = false);
    }
    final o = out;
    if (o == null || !mounted) return;

    await messageDialog(
      context,
      'نتیجه ارسال',
      '${o.scheduled ? 'زمان‌بندی‌شده' : 'ارسال‌شده به پنل'}: ${faDigits(o.sent)}\n'
      'ناموفق: ${faDigits(o.failed)}'
      '${o.skippedNoConsent > 0 ? '\nبدون رضایت (ارسال نشد): ${faDigits(o.skippedNoConsent)}' : ''}'
      '${o.errors.isNotEmpty ? '\n\nعلت خطا:\n${o.errors.map((e) => '• $e').join('\n')}' : ''}'
      '${o.sent > 0 ? '\n\nوضعیت واقعی تحویل به گوشی را در «تاریخچه» با «بروزرسانی وضعیت تحویل» ببینید.' : ''}',
    );
    widget.onSent?.call(o);
  }

  @override
  Widget build(BuildContext context) {
    final muted = AppColors.muted(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!hasKey)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Text(
              'برای ارسال، ابتدا کلید API پنل IPPanel خودتان را در «تنظیمات پیامک» وارد کنید.',
              style: TextStyle(color: AppColors.warning(context)),
            ),
          ),
        SegmentedButton<bool>(
          segments: const [
            ButtonSegment(value: true, label: Text('پترن (اطلاع‌رسانی)')),
            ButtonSegment(value: false, label: Text('متن آزاد')),
          ],
          selected: {patternMode},
          onSelectionChanged: (s) {
            setState(() => patternMode = s.first);
            _notify();
          },
        ),
        const SizedBox(height: 12),
        if (patternMode) ..._patternSection(context, muted) else ..._textSection(context, muted),
        const SizedBox(height: 14),
        if (sending) ...[
          LinearProgressIndicator(value: total == 0 ? null : done / total),
          const SizedBox(height: 6),
          Text('در حال ارسال… ${faDigits(done)} از ${faDigits(total)}'),
        ] else
          FilledButton.icon(
            onPressed: hasKey ? _send : null,
            icon: const Icon(Icons.send),
            label: Text(schedule && !patternMode ? 'زمان‌بندی ارسال' : 'ارسال'),
          ),
      ],
    );
  }

  List<Widget> _patternSection(BuildContext context, Color muted) {
    final active = patterns.where((p) => p.isActive).toList();
    final p = pattern;
    return [
      if (loadingPatterns)
        const Padding(
          padding: EdgeInsets.all(8),
          child: Center(child: CircularProgressIndicator()),
        )
      else if (patternError != null)
        Text(patternError!, style: TextStyle(color: AppColors.negative(context)))
      else if (active.isEmpty)
        Text(
          hasKey
              ? 'پترن فعالی وجود ندارد. با «مدیریت پترن‌ها» یک پترن بسازید؛ پس از تأیید IPPanel اینجا ظاهر می‌شود.'
              : '',
          style: TextStyle(color: muted, height: 1.7),
        )
      else ...[
        DropdownField<String?>(
          label: 'پترن',
          value: active.any((x) => x.code == patternCode) ? patternCode : null,
          items: [
            for (final x in active)
              DropdownMenuItem<String?>(value: x.code, child: Text(x.title, overflow: TextOverflow.ellipsis)),
          ],
          onChanged: (v) => setState(() => _selectPattern(v)),
        ),
        if (p != null) ...[
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              border: Border.all(color: AppColors.line(context)),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Text(p.message, style: const TextStyle(height: 1.7)),
          ),
          const SizedBox(height: 8),
          for (final v in p.vars) ...[
            DropdownField<PatternSource>(
              label: 'مقدار %${v.name}%',
              value: src[v.name] ?? PatternSource.fixed,
              items: [
                for (final e in _sourceLabels.entries)
                  DropdownMenuItem(value: e.key, child: Text(e.value)),
              ],
              onChanged: (s) => setState(() => src[v.name] = s ?? PatternSource.fixed),
            ),
            if ((src[v.name] ?? PatternSource.fixed) == PatternSource.fixed)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: TextField(
                  controller: fixed[v.name],
                  inputFormatters: const [CleanTextFormatter()],
                  decoration: deco('متن ثابت برای %${v.name}%${v.len > 0 ? ' (حداکثر ${faDigits(v.len)} نویسه)' : ''}'),
                ),
              ),
            const SizedBox(height: 8),
          ],
        ],
      ],
      Align(
        alignment: AlignmentDirectional.centerStart,
        child: TextButton.icon(
          onPressed: hasKey
              ? () async {
                  await showPatternManager(context);
                  if (mounted) reload();
                }
              : null,
          icon: const Icon(Icons.text_snippet_outlined),
          label: const Text('مدیریت و ساخت پترن‌ها'),
        ),
      ),
      Text(
        'ارسال با پترن مناسب اطلاع‌رسانی‌های موردی (شروع/پایان خدمات، یادآوری بدهی و …) است.',
        style: TextStyle(fontSize: 12, color: muted),
      ),
    ];
  }

  List<Widget> _textSection(BuildContext context, Color muted) {
    final parts = SmsSender.parts(_msg.text);
    return [
      DropdownField<String>(
        label: 'خط ارسال',
        value: lineChoice,
        items: [
          for (final l in kClubTextLines)
            DropdownMenuItem(value: l, child: Text('$l — ${kClubLineHelp[l]}', overflow: TextOverflow.ellipsis)),
          const DropdownMenuItem(value: 'custom', child: Text('شماره‌ی دلخواه…')),
        ],
        onChanged: (v) => setState(() => lineChoice = v ?? kClubTextLines.first),
      ),
      if (lineChoice == 'custom')
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: TextField(
            controller: _customLine,
            textDirection: TextDirection.ltr,
            decoration: deco('شماره‌ی خط (مثل +983000XXXX)'),
          ),
        ),
      const SizedBox(height: 10),
      Wrap(
        spacing: 6,
        runSpacing: 6,
        children: [
          for (final t in _textTemplates)
            ActionChip(
              label: SizedBox(width: 280, child: Text(t, maxLines: 1, overflow: TextOverflow.ellipsis)),
              onPressed: () => setState(() => _msg.text = t),
            ),
        ],
      ),
      const SizedBox(height: 10),
      TextField(
        controller: _msg,
        maxLines: 6,
        maxLength: SmsSender.maxLength,
        inputFormatters: const [CleanTextFormatter()],
        onChanged: (_) => setState(() {}),
        decoration: deco('متن پیامک', hint: 'برای درج نام مشتری از {name} استفاده کنید'),
      ),
      Text(
        'تعداد بخش‌ها: ${faDigits(parts)}   •   {name} = نام مشتری (برای هر نفر جداگانه ارسال می‌شود)',
        style: TextStyle(fontSize: 12, color: muted),
      ),
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: const Text('پیام تبلیغاتی است'),
        subtitle: Text(
          promo
              ? 'فقط برای مشتریانی ارسال می‌شود که رضایت دریافت پیامک داده‌اند.'
              : 'اطلاع‌رسانی متفرقه (بدون نیاز به رضایت تبلیغاتی).',
          style: TextStyle(color: promo ? AppColors.warning(context) : muted, fontSize: 12),
        ),
        value: promo,
        onChanged: (v) {
          setState(() => promo = v);
          _notify();
        },
      ),
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: const Text('ارسال زمان‌بندی‌شده'),
        value: schedule,
        onChanged: (v) => setState(() => schedule = v),
      ),
      if (schedule)
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: JalaliDateField(
                label: 'تاریخ ارسال',
                value: schedDate,
                first: DateTime.now(),
                onChanged: (d) => setState(() => schedDate = d ?? schedDate),
              ),
            ),
            const SizedBox(width: 10),
            OutlinedButton.icon(
              onPressed: _pickTime,
              icon: const Icon(Icons.schedule),
              label: Text(
                faDigits('${schedTime.hour.toString().padLeft(2, '0')}:${schedTime.minute.toString().padLeft(2, '0')}'),
              ),
            ),
          ],
        ),
    ];
  }
}

// ───────────────────────── صفحه‌ی باشگاه ─────────────────────────

class ClubPage extends StatefulWidget {
  const ClubPage({super.key});

  @override
  State<ClubPage> createState() => _ClubPageState();
}

class _ClubPageState extends State<ClubPage> {
  final _composerKey = GlobalKey<SmsComposerState>();
  final _q = TextEditingController();
  List<Party> customers = [];
  final Set<int> selected = {};
  SmsKind kind = SmsKind.info;
  bool debtorsOnly = false;
  bool historyView = false;
  List<SmsEntry> history = [];

  bool hasKey = false;
  PanelCredit? credit;
  String? creditError;
  bool loadingCredit = false;
  bool refreshing = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _load();
      _loadCredit();
    });
  }

  @override
  void dispose() {
    _q.dispose();
    super.dispose();
  }

  void _load() {
    if (!mounted) return;
    final s = context.svc;
    setState(() {
      customers = s.parties
          .list('customer', query: _q.text)
          .where((p) => p.mobile != null && p.isActive)
          .toList();
      history = s.sms.history();
    });
  }

  Future<void> _loadCredit() async {
    final club = clubOf(context);
    final has = await club.hasKey();
    if (!mounted) return;
    setState(() {
      hasKey = has;
      credit = null;
      creditError = null;
      loadingCredit = has;
    });
    if (!has) return;
    try {
      final c = await club.withClient((c) => c.credit());
      if (mounted) setState(() => credit = c);
    } catch (e) {
      if (mounted) setState(() => creditError = '$e');
    } finally {
      if (mounted) setState(() => loadingCredit = false);
    }
  }

  Future<void> _refreshDelivery({bool silent = false}) async {
    if (refreshing) return;
    final svc = context.svc;
    final club = clubOf(context);
    setState(() => refreshing = true);
    try {
      final n = await club.withClient((c) => SmsTracker(c, svc.sms).refresh());
      if (!mounted) return;
      _load();
      if (!silent) toast(context, n == 0 ? 'ارسال بازی برای بروزرسانی وجود نداشت.' : 'وضعیت ${faDigits(n)} ارسال بروز شد.');
    } catch (e) {
      if (mounted && !silent) toastClubError(context, e);
    } finally {
      if (mounted) setState(() => refreshing = false);
    }
  }

  List<Party> get _shown => debtorsOnly ? customers.where((p) => p.balance > 0).toList() : customers;

  bool _eligible(Party p) => !kind.needsConsent || p.smsConsent;

  void _selectAll() => setState(() {
        for (final p in _shown) {
          if (_eligible(p)) selected.add(p.id);
        }
      });

  void _onKind(SmsKind k) {
    setState(() {
      kind = k;
      final ids = customers.where((p) => !_eligible(p)).map((p) => p.id).toSet();
      selected.removeAll(ids);
    });
  }

  void _onSent(SmsOutcome o) {
    final failed = context.svc.sms.failedPartyIds(o.batchId);
    _load();
    _loadCredit();
    setState(() {
      selected
        ..clear()
        ..addAll(failed);
    });
  }

  Future<void> _openSettings() async {
    await showClubSettings(context);
    if (!mounted) return;
    _loadCredit();
    _composerKey.currentState?.reload();
  }

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            PageHeader(
              title: 'باشگاه مشتریان',
              subtitle: 'ارسال پیامک با پنل IPPanel خودتان (پترن، متن آزاد، زمان‌بندی)',
              actions: [
                OutlinedButton.icon(
                  onPressed: _openSettings,
                  icon: const Icon(Icons.settings_outlined),
                  label: const Text('تنظیمات پیامک'),
                ),
                SegmentedButton<bool>(
                  segments: const [
                    ButtonSegment(value: false, label: Text('ارسال پیامک')),
                    ButtonSegment(value: true, label: Text('تاریخچه')),
                  ],
                  selected: {historyView},
                  onSelectionChanged: (s) {
                    setState(() => historyView = s.first);
                    _load();
                    if (historyView && hasKey) _refreshDelivery(silent: true);
                  },
                ),
              ],
            ),
            Expanded(child: historyView ? _history(context) : _compose(context)),
          ],
        ),
      );

  Widget _connectionCard(BuildContext context) {
    final muted = AppColors.muted(context);
    Widget body;
    if (!hasKey) {
      body = Text(
        'هنوز به پنل IPPanel وصل نشده‌اید. «تنظیمات پیامک» را باز کنید و کلید API خودتان را وارد کنید.',
        style: TextStyle(color: AppColors.warning(context), height: 1.7),
      );
    } else if (loadingCredit) {
      body = const LinearProgressIndicator();
    } else if (creditError != null) {
      body = Text(creditError!, style: TextStyle(color: AppColors.negative(context)));
    } else {
      body = Row(
        children: [
          Icon(Icons.account_balance_wallet_outlined, size: 20, color: AppColors.positive(context)),
          const SizedBox(width: 8),
          Text(
            'اعتبار پنل: ${fmtCredit(credit?.credit ?? 0)}',
            style: const TextStyle(fontWeight: FontWeight.w800),
          ),
          const SizedBox(width: 8),
          Text('(به واحد پنل IPPanel)', style: TextStyle(fontSize: 11.5, color: muted)),
        ],
      );
    }
    return AppCard(
      child: Row(
        children: [
          Expanded(child: body),
          IconButton(
            tooltip: 'بروزرسانی اعتبار',
            onPressed: hasKey ? _loadCredit : null,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
    );
  }

  Widget _compose(BuildContext context) => Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 420,
            child: ListView(
              children: [
                _connectionCard(context),
                const SizedBox(height: 12),
                AppCard(
                  child: SmsComposer(
                    key: _composerKey,
                    recipients: () => customers.where((p) => selected.contains(p.id)).toList(),
                    onKindChanged: _onKind,
                    onSent: _onSent,
                  ),
                ),
                const SizedBox(height: 12),
                Text(
                  'تعداد انتخاب‌شده: ${faDigits(selected.length)} نفر',
                  style: TextStyle(color: AppColors.muted(context)),
                ),
              ],
            ),
          ),
          const SizedBox(width: 16),
          Expanded(child: _recipients(context)),
        ],
      );

  Widget _recipients(BuildContext context) {
    final shown = _shown;
    return AppCard(
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _q,
                  decoration: deco('جست‌وجوی مشتری', suffix: const Icon(Icons.search)),
                  onChanged: (_) => _load(),
                ),
              ),
              const SizedBox(width: 10),
              FilterChip(
                label: const Text('فقط بدهکاران'),
                selected: debtorsOnly,
                onSelected: (v) => setState(() => debtorsOnly = v),
              ),
              const SizedBox(width: 6),
              TextButton(onPressed: _selectAll, child: const Text('انتخاب همه')),
              TextButton(onPressed: () => setState(selected.clear), child: const Text('هیچ‌کدام')),
            ],
          ),
          const SizedBox(height: 6),
          Expanded(
            child: shown.isEmpty
                ? const EmptyState(
                    icon: Icons.groups_outlined,
                    text: 'مشتری فعالی با شماره موبایل ثبت نشده است.',
                  )
                : ListView.separated(
                    itemCount: shown.length,
                    separatorBuilder: (_, _) => const Divider(height: 1),
                    itemBuilder: (context, i) {
                      final p = shown[i];
                      final ok = _eligible(p);
                      return InkWell(
                        onTap: ok
                            ? () => setState(
                                  () => selected.contains(p.id) ? selected.remove(p.id) : selected.add(p.id),
                                )
                            : null,
                        child: Opacity(
                          opacity: ok ? 1 : 0.45,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(vertical: 4),
                            child: Row(
                              children: [
                                Checkbox(
                                  value: selected.contains(p.id),
                                  onChanged: ok
                                      ? (v) => setState(
                                            () => v == true ? selected.add(p.id) : selected.remove(p.id),
                                          )
                                      : null,
                                ),
                                Expanded(child: Text(p.name)),
                                SizedBox(
                                  width: 120,
                                  child: Text(
                                    faDigits(p.mobile),
                                    textDirection: TextDirection.ltr,
                                    textAlign: TextAlign.end,
                                  ),
                                ),
                                const SizedBox(width: 12),
                                SizedBox(
                                  width: 90,
                                  child: p.smsConsent
                                      ? StatusChip('رضایت دارد', AppColors.positive(context))
                                      : StatusChip('بدون رضایت', AppColors.muted(context)),
                                ),
                                SizedBox(
                                  width: 110,
                                  child: Text(
                                    p.balance > 0 ? fmtMoney(p.balance) : '',
                                    textAlign: TextAlign.end,
                                    style: TextStyle(color: AppColors.negative(context)),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }

  Widget _history(BuildContext context) {
    final muted = AppColors.muted(context);
    final bar = Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(
        children: [
          FilledButton.tonalIcon(
            onPressed: !hasKey || refreshing ? null : () => _refreshDelivery(),
            icon: refreshing
                ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.sync),
            label: const Text('بروزرسانی وضعیت تحویل'),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              'وضعیت تحویل و هزینه از خود پنل IPPanel دریافت می‌شود؛ «ارسال به پنل» یعنی پنل پیام را پذیرفته، نه لزوماً رسیده به گوشی.',
              style: TextStyle(fontSize: 12, color: muted),
            ),
          ),
        ],
      ),
    );
    if (history.isEmpty) {
      return Column(
        children: [
          bar,
          const Expanded(child: EmptyState(icon: Icons.sms_outlined, text: 'هنوز پیامکی ارسال نشده است.')),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        bar,
        Expanded(
          child: AppCard(
            padding: EdgeInsets.zero,
            child: ListView.separated(
              itemCount: history.length,
              separatorBuilder: (_, _) => const Divider(height: 1),
              itemBuilder: (context, i) => _historyRow(context, history[i]),
            ),
          ),
        ),
      ],
    );
  }

  Widget _historyRow(BuildContext context, SmsEntry h) {
    final muted = AppColors.muted(context);
    final sent = h.status == 'sent';
    final kindLabel = switch (h.kind) {
      'promo' => 'تبلیغاتی',
      'occasion' => 'مناسبتی',
      _ => 'اطلاع‌رسانی',
    };
    final meta = [
      kindLabel,
      if (h.patternCode != null) 'پترن' else if (h.line != null) 'خط ${h.line}',
      if (h.sendTime != null) 'زمان‌بندی: ${fmtJalaliDateTime(h.sendTime)}',
      fmtJalaliDateTime(h.createdAt),
      if (h.parts != null && h.parts! > 1) '${faDigits(h.parts)} بخش',
      if (h.cost != null) 'هزینه کل این ارسال: ${fmtCredit(h.cost!)}',
    ].join(' • ');

    Widget deliveryChip() {
      if (!sent) return StatusChip('ناموفق', AppColors.negative(context));
      final d = h.delivery;
      final color = d == '2'
          ? AppColors.positive(context)
          : (d == '3' || d == '4' ? AppColors.negative(context) : AppColors.warning(context));
      return StatusChip(deliveryLabel(d), color);
    }

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${h.name.isEmpty ? '' : '${h.name} • '}${faDigits(h.mobile)}',
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 2),
                Text(h.message, maxLines: 3, overflow: TextOverflow.ellipsis),
                if (h.error != null)
                  Text('خطا: ${h.error}', style: TextStyle(color: AppColors.negative(context), fontSize: 12)),
                const SizedBox(height: 2),
                Text(meta, style: TextStyle(fontSize: 11.5, color: muted)),
              ],
            ),
          ),
          const SizedBox(width: 12),
          deliveryChip(),
        ],
      ),
    );
  }
}

Future<void> showQuickSms(BuildContext context, Party p) => showDialog<void>(
      context: context,
      builder: (_) => _QuickSms(party: p),
    );

class _QuickSms extends StatelessWidget {
  final Party party;
  const _QuickSms({required this.party});

  @override
  Widget build(BuildContext context) => AppDialog(
        title: 'پیامک به ${party.name}',
        width: 480,
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('بستن')),
        ],
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('شماره: ${faDigits(party.mobile)}', textDirection: TextDirection.rtl),
            const SizedBox(height: 10),
            SmsComposer(
              recipients: () => [party],
              initialPatternMode: false,
              initialPromo: false,
              initialText: party.balance > 0
                  ? 'سلام {name} عزیز، مانده حساب شما ${fmtToman(party.balance)} است. لطفاً در اولین فرصت اقدام فرمایید.'
                  : 'سلام {name} عزیز، ',
              onSent: (o) {
                if (o.sent > 0) Navigator.pop(context);
              },
            ),
          ],
        ),
      );
}
