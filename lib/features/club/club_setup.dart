import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app/app_scope.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/format.dart';
import '../../core/widgets/common.dart';
import '../../core/widgets/inputs.dart';
import '../../data/database.dart' show DomainError;
import '../../services/club_service.dart';
import '../../services/ippanel_client.dart';

ClubService clubOf(BuildContext context) =>
    ClubService(context.app.secure, context.svc.settings);

String fmtCredit(double v) => faDigits(groupThousands(v.round(), sep: '٬'));

/// نمایش خطای IPPanel یا خطای دامنه به‌صورت پیام.
void toastClubError(BuildContext context, Object e) {
  if (e is IppanelException) return toast(context, e.message, error: true);
  if (e is DomainError) return toast(context, e.message, error: true);
  toast(context, 'خطای غیرمنتظره: $e', error: true);
}

// ───────────────────────── تنظیمات اتصال ─────────────────────────

Future<bool> showClubSettings(BuildContext context) async {
  final r = await showDialog<bool>(
    context: context,
    builder: (_) => const _ClubSettings(),
  );
  return r ?? false;
}

class _ClubSettings extends StatefulWidget {
  const _ClubSettings();

  @override
  State<_ClubSettings> createState() => _ClubSettingsState();
}

class _ClubSettingsState extends State<_ClubSettings> {
  final _key = TextEditingController();
  final _customLine = TextEditingController();
  final _patternLine = TextEditingController();
  bool _hasKey = false;
  bool _showKey = false;
  bool _busy = false;
  String? _status;
  bool _statusOk = true;
  String _lineChoice = kClubTextLines.first;
  int? _phonebookId;
  String _phonebookTitle = '';
  bool _auto = false;
  bool changed = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _init());
  }

  @override
  void dispose() {
    _key.dispose();
    _customLine.dispose();
    _patternLine.dispose();
    super.dispose();
  }

  Future<void> _init() async {
    final club = clubOf(context);
    final has = await club.hasKey();
    if (!mounted) return;
    final line = club.textLine;
    setState(() {
      _hasKey = has;
      if (kClubTextLines.contains(line)) {
        _lineChoice = line;
      } else {
        _lineChoice = 'custom';
        _customLine.text = line;
      }
      _patternLine.text = club.patternLine;
      _phonebookId = club.phonebookId;
      _phonebookTitle = club.phonebookTitle;
      _auto = club.phonebookAuto;
    });
  }

  Future<void> _saveKey() async {
    final k = _key.text.trim();
    if (k.length < 10) {
      toast(context, 'کلید API را کامل وارد کنید.', error: true);
      return;
    }
    final club = clubOf(context);
    setState(() {
      _busy = true;
      _status = null;
    });
    try {
      // ابتدا با همین کلید اتصال را تست می‌کنیم؛ فقط کلید معتبر ذخیره می‌شود
      final credit = await IppanelClient(k).credit();
      if (!await club.secure.saveIppanelKey(k)) {
        throw DomainError('ذخیره‌ی امن کلید روی این کامپیوتر ممکن نشد.');
      }
      changed = true;
      if (!mounted) return;
      setState(() {
        _hasKey = true;
        _statusOk = true;
        _status = 'اتصال برقرار شد. اعتبار پنل: ${fmtCredit(credit.credit)}';
        _key.clear();
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _statusOk = false;
        _status = e is IppanelException || e is DomainError ? '$e' : 'خطای غیرمنتظره: $e';
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _removeKey() async {
    if (!await confirmDialog(
      context,
      title: 'حذف کلید API',
      message: 'کلید از این کامپیوتر حذف می‌شود و تا وارد کردن دوباره، ارسال پیامک ممکن نیست.',
      confirmLabel: 'حذف',
      danger: true,
    )) {
      return;
    }
    if (!mounted) return;
    await clubOf(context).secure.clearIppanelKey();
    changed = true;
    if (!mounted) return;
    setState(() {
      _hasKey = false;
      _status = null;
    });
  }

  void _saveLines() {
    final club = clubOf(context);
    final text = _lineChoice == 'custom' ? _customLine.text.trim() : _lineChoice;
    final pat = _patternLine.text.trim();
    final re = RegExp(r'^\+?[A-Za-z0-9]{3,20}$');
    if (!re.hasMatch(text) || !re.hasMatch(pat)) {
      toast(context, 'شماره خط نامعتبر است (مثل +98PRO یا +983000505).', error: true);
      return;
    }
    if (tryRun(context, () {
      club.textLine = text;
      club.patternLine = pat;
    })) {
      changed = true;
      toast(context, 'خطوط ارسال ذخیره شد.');
    }
  }

  Future<void> _pickPhonebook() async {
    final club = clubOf(context);
    final picked = await showDialog<PanelPhonebook>(
      context: context,
      builder: (_) => const _PhonebookPicker(),
    );
    if (picked == null || !mounted) return;
    club.setPhonebook(picked.id, picked.title);
    changed = true;
    setState(() {
      _phonebookId = picked.id;
      _phonebookTitle = picked.title;
    });
  }

  Future<void> _sync() async {
    final id = _phonebookId;
    if (id == null) return;
    final svc = context.svc;
    final club = clubOf(context);
    final list = svc.parties
        .list('customer')
        .where((p) => p.isActive && p.mobile != null && p.smsConsent)
        .toList();
    if (list.isEmpty) {
      toast(context, 'مشتری فعالِ دارای موبایل و رضایت پیامک وجود ندارد.', error: true);
      return;
    }
    setState(() => _busy = true);
    try {
      final n = await club.withClient(
        (c) => c.addContacts(id, [
          for (final p in list) (mobile: p.mobile!, name: p.name),
        ]),
      );
      if (mounted) toast(context, '${faDigits(n)} مشتری به دفترچه‌ی «$_phonebookTitle» ارسال شد.');
    } catch (e) {
      if (mounted) toastClubError(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final muted = AppColors.muted(context);
    return AppDialog(
      title: 'تنظیمات پیامک باشگاه مشتریان',
      width: 560,
      actions: [
        FilledButton(
          onPressed: () => Navigator.pop(context, changed),
          child: const Text('بستن'),
        ),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          const SectionTitle('اتصال به IPPanel'),
          Text(
            'کلید API را از پنل IPPanel خودتان (بخش توکن/کلید API) بگیرید. '
            'هزینه‌ی پیامک‌ها از اعتبار همان پنل کسر می‌شود و کلید فقط روی همین کامپیوتر نگه‌داری می‌شود.',
            style: TextStyle(color: muted, height: 1.7, fontSize: 12.5),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Icon(
                _hasKey ? Icons.check_circle : Icons.error_outline,
                size: 18,
                color: _hasKey ? AppColors.positive(context) : AppColors.warning(context),
              ),
              const SizedBox(width: 6),
              Text(_hasKey ? 'کلید ذخیره شده است.' : 'کلیدی ذخیره نشده است.'),
              const Spacer(),
              if (_hasKey)
                TextButton(onPressed: _busy ? null : _removeKey, child: const Text('حذف کلید')),
            ],
          ),
          const SizedBox(height: 6),
          TextField(
            controller: _key,
            obscureText: !_showKey,
            textDirection: TextDirection.ltr,
            inputFormatters: [FilteringTextInputFormatterNoSpace()],
            decoration: deco(
              _hasKey ? 'کلید API جدید (برای تغییر)' : 'کلید API',
              suffix: IconButton(
                icon: Icon(_showKey ? Icons.visibility_off : Icons.visibility, size: 20),
                onPressed: () => setState(() => _showKey = !_showKey),
              ),
            ),
          ),
          const SizedBox(height: 8),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: FilledButton.icon(
              onPressed: _busy ? null : _saveKey,
              icon: _busy
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.link),
              label: const Text('ذخیره و تست اتصال'),
            ),
          ),
          if (_status != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                _status!,
                style: TextStyle(
                  color: _statusOk ? AppColors.positive(context) : AppColors.negative(context),
                ),
              ),
            ),
          const Divider(height: 28),
          const SectionTitle('خط ارسال'),
          DropdownField<String>(
            label: 'خط ارسال متن آزاد (تبلیغاتی / متفرقه)',
            value: _lineChoice,
            items: [
              for (final l in kClubTextLines)
                DropdownMenuItem(value: l, child: Text('$l — ${kClubLineHelp[l]}')),
              const DropdownMenuItem(value: 'custom', child: Text('شماره‌ی دلخواه…')),
            ],
            onChanged: (v) => setState(() => _lineChoice = v ?? kClubTextLines.first),
          ),
          if (_lineChoice == 'custom') ...[
            const SizedBox(height: 8),
            TextField(
              controller: _customLine,
              textDirection: TextDirection.ltr,
              decoration: deco('شماره‌ی خط (مثل +983000XXXX)'),
            ),
          ],
          const SizedBox(height: 10),
          TextField(
            controller: _patternLine,
            textDirection: TextDirection.ltr,
            decoration: deco('خط ارسال پترن‌ها (مثل +983000505)'),
          ),
          const SizedBox(height: 8),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: OutlinedButton(onPressed: _saveLines, child: const Text('ذخیره‌ی خطوط')),
          ),
          const Divider(height: 28),
          const SectionTitle('دفترچه‌ی تلفن در پنل IPPanel'),
          Text(
            _phonebookId == null
                ? 'دفترچه‌ای انتخاب نشده است.'
                : 'دفترچه‌ی فعلی: «$_phonebookTitle»',
            style: TextStyle(color: muted),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              OutlinedButton.icon(
                onPressed: _busy || !_hasKey ? null : _pickPhonebook,
                icon: const Icon(Icons.menu_book_outlined),
                label: const Text('انتخاب / ساخت دفترچه'),
              ),
              OutlinedButton.icon(
                onPressed: _busy || _phonebookId == null ? null : _sync,
                icon: const Icon(Icons.sync),
                label: const Text('ارسال مشتریان دارای رضایت به دفترچه'),
              ),
            ],
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('افزودن خودکار مشتری به دفترچه هنگام ارسال پترن'),
            value: _auto,
            onChanged: _phonebookId == null
                ? null
                : (v) {
                    clubOf(context).phonebookAuto = v;
                    changed = true;
                    setState(() => _auto = v);
                  },
          ),
        ],
      ),
    );
  }
}

/// فاصله و خط جدید را از کلید API حذف می‌کند (مشکل رایج هنگام چسباندن).
class FilteringTextInputFormatterNoSpace extends TextInputFormatter {
  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    final t = newValue.text.replaceAll(RegExp(r'\s'), '');
    return TextEditingValue(
      text: t,
      selection: TextSelection.collapsed(offset: t.length),
    );
  }
}

class _PhonebookPicker extends StatefulWidget {
  const _PhonebookPicker();

  @override
  State<_PhonebookPicker> createState() => _PhonebookPickerState();
}

class _PhonebookPickerState extends State<_PhonebookPicker> {
  List<PanelPhonebook>? books;
  final _title = TextEditingController();
  bool busy = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  @override
  void dispose() {
    _title.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final r = await clubOf(context).withClient((c) => c.phonebooks());
      if (mounted) setState(() => books = r);
    } catch (e) {
      if (mounted) {
        toastClubError(context, e);
        setState(() => books = []);
      }
    }
  }

  Future<void> _create() async {
    final t = _title.text.trim();
    if (t.isEmpty) return;
    setState(() => busy = true);
    try {
      final b = await clubOf(context).withClient((c) => c.createPhonebook(t));
      if (mounted) Navigator.pop(context, b);
    } catch (e) {
      if (mounted) {
        toastClubError(context, e);
        setState(() => busy = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) => AppDialog(
        title: 'دفترچه‌ی تلفن',
        width: 440,
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('انصراف')),
        ],
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _title,
                    inputFormatters: const [CleanTextFormatter()],
                    decoration: deco('نام دفترچه‌ی جدید (مثلاً باشگاه مشتریان)'),
                    onSubmitted: (_) => _create(),
                  ),
                ),
                const SizedBox(width: 8),
                IconButton.filled(
                  onPressed: busy ? null : _create,
                  icon: const Icon(Icons.add),
                  tooltip: 'ساخت دفترچه',
                ),
              ],
            ),
            const SizedBox(height: 10),
            if (books == null)
              const Padding(
                padding: EdgeInsets.all(20),
                child: Center(child: CircularProgressIndicator()),
              )
            else if (books!.isEmpty)
              const Padding(
                padding: EdgeInsets.all(12),
                child: Text('دفترچه‌ای در پنل پیدا نشد.'),
              )
            else
              for (final b in books!)
                ListTile(
                  dense: true,
                  title: Text(b.title),
                  subtitle: b.count > 0 ? Text('${faDigits(b.count)} شماره') : null,
                  onTap: () => Navigator.pop(context, b),
                ),
          ],
        ),
      );
}

// ───────────────────────── مدیریت پترن‌ها ─────────────────────────

Future<void> showPatternManager(BuildContext context) => showDialog<void>(
      context: context,
      builder: (_) => const _PatternManager(),
    );

class _PatternManager extends StatefulWidget {
  const _PatternManager();

  @override
  State<_PatternManager> createState() => _PatternManagerState();
}

class _PatternManagerState extends State<_PatternManager> {
  List<PanelPattern>? list;
  bool loading = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _load() async {
    setState(() => loading = true);
    try {
      final r = await clubOf(context).withClient((c) => c.patterns());
      if (mounted) setState(() => list = r);
    } catch (e) {
      if (mounted) {
        toastClubError(context, e);
        setState(() => list ??= []);
      }
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  Future<void> _new() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => const _NewPattern(),
    );
    if (ok == true) _load();
  }

  Color _color(BuildContext c, PanelPattern p) => p.isActive
      ? AppColors.positive(c)
      : (p.status == 'pending' ? AppColors.warning(c) : AppColors.negative(c));

  @override
  Widget build(BuildContext context) => AppDialog(
        title: 'پترن‌های پیامک',
        width: 640,
        actions: [
          TextButton.icon(
            onPressed: loading ? null : _load,
            icon: const Icon(Icons.refresh),
            label: const Text('بروزرسانی وضعیت'),
          ),
          OutlinedButton.icon(
            onPressed: _new,
            icon: const Icon(Icons.add),
            label: const Text('پترن جدید'),
          ),
          FilledButton(onPressed: () => Navigator.pop(context), child: const Text('بستن')),
        ],
        child: SizedBox(
          height: 420,
          child: list == null
              ? const Center(child: CircularProgressIndicator())
              : list!.isEmpty
                  ? const EmptyState(
                      icon: Icons.text_snippet_outlined,
                      text: 'پترنی وجود ندارد. با «پترن جدید» بسازید.',
                    )
                  : ListView.separated(
                      itemCount: list!.length,
                      separatorBuilder: (_, _) => const Divider(height: 1),
                      itemBuilder: (context, i) {
                        final p = list![i];
                        return ListTile(
                          dense: true,
                          title: Row(
                            children: [
                              Expanded(child: Text(p.title, overflow: TextOverflow.ellipsis)),
                              StatusChip(p.statusLabel, _color(context, p)),
                            ],
                          ),
                          subtitle: Text(
                            p.message,
                            maxLines: 3,
                            overflow: TextOverflow.ellipsis,
                          ),
                        );
                      },
                    ),
        ),
      );
}

class _Preset {
  final String title;
  final String message;
  const _Preset(this.title, this.message);
}

const List<_Preset> _presets = [
  _Preset('شروع خدمات',
      '%name% عزیز، خدمات %service% از تاریخ %date% برای شما شروع شد. %shop%'),
  _Preset('پایان خدمات',
      '%name% عزیز، خدمات %service% در تاریخ %date% به پایان رسید. %shop%'),
  _Preset('تخفیف',
      '%name% عزیز، تخفیف %percent% برای %title% تا تاریخ %date% در %shop% فعال است.'),
  _Preset('اطلاع‌رسانی', '%name% عزیز، %text% - %shop%'),
  _Preset('یادآوری بدهی',
      '%name% عزیز، مانده حساب شما نزد %shop% مبلغ %amount% تومان است. لطفاً در اولین فرصت اقدام فرمایید.'),
];

class _NewPattern extends StatefulWidget {
  const _NewPattern();

  @override
  State<_NewPattern> createState() => _NewPatternState();
}

class _NewPatternState extends State<_NewPattern> {
  int preset = 0;
  late final _title = TextEditingController(text: _presets[0].title);
  late final _msg = TextEditingController(text: _presets[0].message);
  final _site = TextEditingController();
  bool busy = false;

  @override
  void dispose() {
    _title.dispose();
    _msg.dispose();
    _site.dispose();
    super.dispose();
  }

  Future<void> _create() async {
    final title = _title.text.trim();
    final msg = _msg.text.trim();
    if (title.isEmpty || msg.length < 5) {
      toast(context, 'عنوان و متن پترن را وارد کنید.', error: true);
      return;
    }
    if (PanelPattern.variablesOf(msg).isEmpty) {
      toast(context, 'متن پترن باید حداقل یک متغیر مثل %name% داشته باشد.', error: true);
      return;
    }
    final shop = context.app.profile.displayName;
    setState(() => busy = true);
    try {
      await clubOf(context).withClient(
        (c) => c.createPattern(
          title: title,
          description: 'پیامک ${shop.isEmpty ? 'فروشگاه' : shop} به مشتریان: $title',
          message: msg,
          website: _site.text.trim(),
        ),
      );
      if (!mounted) return;
      toast(context, 'پترن ثبت شد؛ پس از تأیید IPPanel فعال می‌شود (وضعیت را بروزرسانی کنید).');
      Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        toastClubError(context, e);
        setState(() => busy = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final vars = PanelPattern.variablesOf(_msg.text);
    return AppDialog(
      title: 'پترن جدید',
      width: 560,
      actions: [
        TextButton(
          onPressed: busy ? null : () => Navigator.pop(context, false),
          child: const Text('انصراف'),
        ),
        FilledButton(onPressed: busy ? null : _create, child: const Text('ثبت پترن')),
      ],
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          DropdownField<int>(
            label: 'الگوی آماده',
            value: preset,
            items: [
              for (var i = 0; i < _presets.length; i++)
                DropdownMenuItem(value: i, child: Text(_presets[i].title)),
            ],
            onChanged: (v) => setState(() {
              preset = v ?? 0;
              _title.text = _presets[preset].title;
              _msg.text = _presets[preset].message;
            }),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _title,
            inputFormatters: const [CleanTextFormatter()],
            decoration: deco('عنوان پترن'),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _msg,
            maxLines: 4,
            inputFormatters: const [CleanTextFormatter()],
            decoration: deco('متن پترن (متغیرها را بین دو % بنویسید)'),
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: 6),
          Text(
            vars.isEmpty
                ? 'هنوز متغیری در متن نیست.'
                : 'متغیرها: ${vars.map((v) => '%$v%').join('  ')}',
            style: TextStyle(fontSize: 12, color: AppColors.muted(context)),
            textDirection: TextDirection.rtl,
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _site,
            textDirection: TextDirection.ltr,
            decoration: deco('آدرس سایت (اختیاری)'),
          ),
          const SizedBox(height: 10),
          Text(
            'IPPanel هر پترن را بررسی و تأیید می‌کند؛ نام کسب‌وکار (%shop%) را در متن نگه دارید تا راحت‌تر تأیید شود.',
            style: TextStyle(fontSize: 12, color: AppColors.muted(context), height: 1.7),
          ),
        ],
      ),
    );
  }
}
