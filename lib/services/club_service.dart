import '../data/database.dart';
import '../data/repos/settings_repo.dart';
import 'ippanel_client.dart';
import 'secure_store.dart';

const List<String> kClubTextLines = ['+98PRO', '+98EVENT', '+98clubs'];

const Map<String, String> kClubLineHelp = {
  '+98PRO': 'مناسب کمپین‌های تبلیغاتی و اطلاع‌رسانی',
  '+98EVENT': 'مناسب اطلاع‌رسانی به باشگاه مشتریان',
  '+98clubs': 'خط باشگاه مشتریان',
};

/// تنظیمات و اتصال باشگاه مشتریان؛ هر فروشگاه با کلید API خودش کار می‌کند.
/// کلید API در حافظه‌ی امن ویندوز و بقیه‌ی تنظیمات در پایگاه داده‌ی محلی نگه‌داری می‌شود.
class ClubService {
  final SecureStore secure;
  final SettingsRepo settings;
  ClubService(this.secure, this.settings);

  String _get(String key, String def) {
    final v = settings.get(key, def).trim();
    return v.isEmpty ? def : v;
  }

  /// خط ارسال متن آزاد (تبلیغاتی/متفرقه)
  String get textLine => _get('club_line_text', kClubTextLines.first);
  set textLine(String v) => settings.set('club_line_text', v.trim());

  /// خط ارسال پترن
  String get patternLine => _get('club_line_pattern', '+983000505');
  set patternLine(String v) => settings.set('club_line_pattern', v.trim());

  int? get phonebookId => int.tryParse(settings.get('club_phonebook_id'));
  String get phonebookTitle => settings.get('club_phonebook_title');
  void setPhonebook(int? id, String title) {
    settings.set('club_phonebook_id', id == null ? '' : '$id');
    settings.set('club_phonebook_title', title);
  }

  /// افزودن خودکار مشتری به دفترچه هنگام ارسال پترن
  bool get phonebookAuto => settings.getBool('club_phonebook_auto');
  set phonebookAuto(bool v) => settings.setBool('club_phonebook_auto', v);

  Future<bool> hasKey() async => ((await secure.readIppanelKey()) ?? '').trim().isNotEmpty;

  Future<IppanelClient?> client() async {
    final k = ((await secure.readIppanelKey()) ?? '').trim();
    return k.isEmpty ? null : IppanelClient(k);
  }

  /// اجرای یک عملیات با کلاینت IPPanel؛ بدون کلید، خطای قابل‌فهم می‌دهد.
  Future<T> withClient<T>(Future<T> Function(IppanelClient c) f) async {
    final c = await client();
    if (c == null) {
      throw DomainError('ابتدا کلید API پنل IPPanel را در «تنظیمات پیامک» وارد کنید.');
    }
    try {
      return await f(c);
    } finally {
      c.close();
    }
  }
}
