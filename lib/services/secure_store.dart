import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../core/platform/app_log.dart';

class SecureStore {
  static const _s = FlutterSecureStorage();
  static const _kToken = 'api_token';
  static const _kPhone = 'phone';
  static const _kIppanel = 'ippanel_api_key';

  Future<String?> readToken() => _read(_kToken);
  Future<String?> readPhone() => _read(_kPhone);

  /// کلید API پنل پیامک خودِ فروشگاه (IPPanel)؛ فقط روی همین کامپیوتر و رمزنگاری‌شده نگه‌داری می‌شود.
  Future<String?> readIppanelKey() => _read(_kIppanel);

  Future<void> saveSession(String token, String phone) async {
    try {
      await _s.write(key: _kToken, value: token);
      await _s.write(key: _kPhone, value: phone);
    } catch (e) {
      Log.error('secure storage write failed', e);
    }
  }

  Future<bool> saveIppanelKey(String key) async {
    try {
      await _s.write(key: _kIppanel, value: key);
      return true;
    } catch (e) {
      Log.error('secure storage write failed', e);
      return false;
    }
  }

  Future<void> clearIppanelKey() async {
    try {
      await _s.delete(key: _kIppanel);
    } catch (e) {
      Log.error('secure storage delete failed', e);
    }
  }

  Future<void> clearToken() async {
    try {
      await _s.delete(key: _kToken);
    } catch (e) {
      Log.error('secure storage delete failed', e);
    }
  }

  Future<String?> _read(String key) async {
    try {
      return await _s.read(key: key);
    } catch (e) {
      Log.error('secure storage read failed', e);
      return null;
    }
  }
}
