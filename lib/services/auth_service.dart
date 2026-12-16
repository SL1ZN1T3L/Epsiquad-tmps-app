import '../models/config.dart';
import '../models/session.dart';
import 'api_client.dart';
import 'passkey_service.dart';

class LoginResult {
  const LoginResult({required this.tokens, required this.user});

  final TokenPair tokens;
  final AppUser user;
}

class TotpRequiredException implements Exception {
  const TotpRequiredException(this.challenge);

  final String challenge;
}

class AuthService {
  AuthService(this._api, {PasskeyService? passkeys})
      : _passkeys = passkeys ?? const PasskeyService();

  final ApiClient _api;
  final PasskeyService _passkeys;

  Map<String, dynamic> _devicePayload(
          String id, String name, String appVersion) =>
      {
        'id': id,
        'name': name,
        'platform': 'android',
        'app_version': appVersion,
      };

  void _throwIfTotpRequired(Map<String, dynamic> data) {
    if (data['totp_required'] != true && data['status'] != 'totp_required') {
      return;
    }
    final challenge = data['challenge'] as String? ?? '';
    if (challenge.isEmpty) {
      throw ApiException('Сервер не вернул запрос двухфакторной защиты');
    }
    throw TotpRequiredException(challenge);
  }

  Future<ServerConfig> config() async {
    final data = await _api.get('$kApiPrefix/config', auth: false);
    return ServerConfig.fromJson(data);
  }

  Future<LoginResult> loginWithPassword({
    required String login,
    required String password,
    required String deviceId,
    required String deviceName,
    required String appVersion,
  }) async {
    final data = await _api.post(
      '$kApiPrefix/auth/password',
      auth: false,
      body: {
        'login': login,
        'password': password,
        'device': _devicePayload(deviceId, deviceName, appVersion),
      },
    );
    _throwIfTotpRequired(data);
    return LoginResult(
      tokens: TokenPair.fromJson(data),
      user:
          AppUser.fromJson((data['user'] as Map<String, dynamic>?) ?? const {}),
    );
  }

  Future<LoginResult> loginWithPasskey({
    required String login,
    required String deviceId,
    required String deviceName,
    required String appVersion,
  }) async {
    final challenge = await _api.post(
      '$kApiPrefix/auth/passkey/options',
      auth: false,
      body: {'login': login.trim()},
    );
    final token = challenge['token'] as String? ?? '';
    final options = challenge['options'];
    if (token.isEmpty || options is! Map<String, dynamic>) {
      throw ApiException('Сервер не вернул запрос для ключа доступа');
    }
    final credential = await _passkeys.authenticate(options);
    final data = await _api.post(
      '$kApiPrefix/auth/passkey',
      auth: false,
      body: {
        'token': token,
        'credential': credential,
        'device': _devicePayload(deviceId, deviceName, appVersion),
      },
    );
    _throwIfTotpRequired(data);
    return LoginResult(
      tokens: TokenPair.fromJson(data),
      user:
          AppUser.fromJson((data['user'] as Map<String, dynamic>?) ?? const {}),
    );
  }

  Future<LoginResult> loginWithTotp({
    required String challenge,
    required String code,
    required String deviceId,
    required String deviceName,
    required String appVersion,
  }) async {
    final data = await _api.post(
      '$kApiPrefix/auth/totp',
      auth: false,
      body: {
        'challenge': challenge,
        'code': code,
        'device': _devicePayload(deviceId, deviceName, appVersion),
      },
    );
    return LoginResult(
      tokens: TokenPair.fromJson(data),
      user:
          AppUser.fromJson((data['user'] as Map<String, dynamic>?) ?? const {}),
    );
  }

  Future<TelegramLogin> telegramStart({
    required String deviceId,
    required String deviceName,
    required String appVersion,
  }) async {
    final data = await _api.post(
      '$kApiPrefix/auth/tg/start',
      auth: false,
      body: {'device': _devicePayload(deviceId, deviceName, appVersion)},
    );
    return TelegramLogin.fromJson(data);
  }

  Future<LoginResult?> telegramClaim({
    required TelegramLogin login,
    required String deviceId,
    required String deviceName,
    required String appVersion,
  }) async {
    final data = await _api.post(
      '$kApiPrefix/auth/tg/claim',
      auth: false,
      body: {
        'token': login.token,
        'nonce': login.nonce,
        'device': _devicePayload(deviceId, deviceName, appVersion),
      },
    );
    _throwIfTotpRequired(data);
    final status = data['status'] as String? ?? 'pending';
    if (status == 'pending') return null;
    if (status != 'approved') {
      throw ApiException(
        status == 'declined'
            ? 'Вход отклонён в боте'
            : 'Срок подтверждения истёк, начните заново',
      );
    }
    return LoginResult(
      tokens: TokenPair.fromJson(data),
      user:
          AppUser.fromJson((data['user'] as Map<String, dynamic>?) ?? const {}),
    );
  }

  Future<TokenPair> refresh(
    String refreshToken, {
    String? deviceId,
    String? deviceName,
    String? appVersion,
  }) async {
    final body = <String, dynamic>{'refresh_token': refreshToken};
    if (deviceId != null && deviceName != null && appVersion != null) {
      body['device'] = _devicePayload(deviceId, deviceName, appVersion);
    }
    final data = await _api.post(
      '$kApiPrefix/auth/refresh',
      auth: false,
      body: body,
    );
    return TokenPair.fromJson(data);
  }

  Future<void> logout() => _api.operation('auth_logout');

  Future<Profile> me() async {
    final data = await _api.operation('me');
    return Profile.fromJson(data);
  }

  Future<List<DeviceEntry>> devices() async {
    final data = await _api.operation('list_devices');
    return ((data['devices'] as List?) ?? const [])
        .map((e) => DeviceEntry.fromJson(e as Map<String, dynamic>))
        .toList(growable: false);
  }

  Future<void> revokeDevice(int id) =>
      _api.operation('drop_device', parameters: {'device_pk': '$id'});
}
