import 'dart:convert';

import 'package:flutter/services.dart';

class PasskeyException implements Exception {
  const PasskeyException(this.code);

  final String code;

  String get message => switch (code) {
        'cancelled' => 'Выбор ключа отменён',
        'no_credentials' =>
          'Подходящий ключ не найден. Добавьте ключ в аккаунт на сайте или выберите другой менеджер паролей',
        'unsupported' =>
          'Вход с ключом доступа поддерживается на Android 9 и новее',
        'provider_configuration' =>
          'Не настроен менеджер ключей доступа. Включите его в настройках Android',
        'interrupted' => 'Выбор ключа прерван, попробуйте ещё раз',
        _ => 'Не удалось открыть выбор ключа доступа',
      };

  @override
  String toString() => message;
}

class PasskeyService {
  const PasskeyService();

  static const _channel = MethodChannel('com.epsiquad.tmps/passkeys');

  Future<bool> isSupported() async {
    try {
      return await _channel.invokeMethod<bool>('isSupported') ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  Future<Map<String, dynamic>> authenticate(
      Map<String, dynamic> options) async {
    try {
      final raw = await _channel.invokeMethod<String>(
        'get',
        {'requestJson': jsonEncode(options)},
      );
      if (raw == null || raw.isEmpty) throw const PasskeyException('failed');
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic> ||
          decoded['id'] is! String ||
          decoded['rawId'] is! String ||
          decoded['type'] != 'public-key' ||
          decoded['response'] is! Map<String, dynamic>) {
        throw const PasskeyException('failed');
      }
      return decoded;
    } on PlatformException catch (e) {
      throw PasskeyException(e.code);
    } on MissingPluginException {
      throw const PasskeyException('unsupported');
    } on FormatException {
      throw const PasskeyException('failed');
    }
  }
}
