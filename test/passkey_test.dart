import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:tmps/models/config.dart';
import 'package:tmps/models/session.dart';
import 'package:tmps/providers/app_provider.dart';
import 'package:tmps/screens/login_screen.dart';
import 'package:tmps/services/api_client.dart';
import 'package:tmps/services/auth_service.dart';
import 'package:tmps/services/passkey_service.dart';
import 'package:tmps/theme.dart';

const channel = MethodChannel('com.epsiquad.tmps/passkeys');

const success = {
  'access_token': 'access',
  'refresh_token': 'refresh',
  'expires_in': 900,
  'user': {'id': 1, 'login': 'user'},
};

final credential = <String, dynamic>{
  'id': 'Y3JlZA',
  'rawId': 'Y3JlZA',
  'type': 'public-key',
  'response': {
    'clientDataJSON': 'Y2xpZW50',
    'authenticatorData': 'YXV0aA',
    'signature': 'c2ln',
  },
};

ServerConfig testConfig(List<String> features) => ServerConfig.fromJson({
      'api_version': 1,
      'server_version': '1.16.17',
      'min_app_version': '1.0.0',
      'public_url': 'https://example.test',
      'plans': const [],
      'extend_options': const [],
      'access_modes': const ['public'],
      'features': features,
    });

class FakeAppProvider extends AppProvider {
  FakeAppProvider({this.error});

  final Object? error;
  String? login;

  @override
  bool signedIn = false;

  @override
  ServerConfig? get config => testConfig(const ['passkey']);

  @override
  bool get passkeySupported => true;

  @override
  Future<LoginResult> loginWithPasskey(String value) async {
    login = value;
    final failure = error;
    if (failure != null) throw failure;
    return LoginResult(
      tokens: TokenPair.fromJson(success),
      user: AppUser.fromJson(success['user'] as Map<String, dynamic>),
    );
  }

  @override
  Future<void> signIn(LoginResult result) async {
    signedIn = true;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  test('системный запрос сохраняет allowCredentials и ответ ключа', () async {
    late Map<String, dynamic> nativeRequest;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'isSupported') return true;
      nativeRequest = jsonDecode(
          (call.arguments as Map)['requestJson'] as String) as Map<String, dynamic>;
      return jsonEncode(credential);
    });
    const service = PasskeyService();
    expect(await service.isSupported(), isTrue);
    final options = <String, dynamic>{
      'challenge': 'Y2hhbGxlbmdl',
      'rpId': 'example.test',
      'allowCredentials': [
        {'id': 'Y3JlZA', 'type': 'public-key', 'transports': ['internal']},
        {'id': 'b3RoZXI', 'type': 'public-key'},
      ],
      'userVerification': 'preferred',
    };
    expect(await service.authenticate(options), credential);
    expect(nativeRequest, options);
    expect(nativeRequest['allowCredentials'], options['allowCredentials']);
  });

  test('отмена и ошибки провайдера не раскрывают нативные детали', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      throw PlatformException(code: 'no_credentials', message: 'private payload');
    });
    await expectLater(
      const PasskeyService().authenticate(const {}),
      throwsA(isA<PasskeyException>()
          .having((e) => e.code, 'code', 'no_credentials')
          .having((e) => e.message, 'message', isNot(contains('private payload')))),
    );
  });

  group('AuthService passkey', () {
    test('отправляет credential и device, сохраняя токены устройства', () async {
      final bodies = <Map<String, dynamic>>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async => jsonEncode(credential));
      final api = ApiClient(
        client: MockClient((request) async {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          bodies.add(body);
          if (request.url.path == '/api/v1/auth/passkey/options') {
            return http.Response(jsonEncode({
              'ok': true,
              'token': 'challenge-token',
              'options': {
                'challenge': 'Y2hhbGxlbmdl',
                'rpId': 'example.test',
                'allowCredentials': [
                  {'id': 'Y3JlZA', 'type': 'public-key'},
                ],
              },
            }), 200);
          }
          expect(request.url.path, '/api/v1/auth/passkey');
          return http.Response(jsonEncode(success), 200);
        }),
        accessToken: () => null,
        refresh: () async => false,
        baseUrl: 'https://example.test',
      );
      final result = await AuthService(api).loginWithPasskey(
        login: ' user ',
        deviceId: 'device',
        deviceName: 'Phone',
        appVersion: '1.9.0',
      );
      expect(bodies[0]['login'], 'user');
      expect(bodies[1]['token'], 'challenge-token');
      expect(bodies[1]['credential'], credential);
      expect(bodies[1]['device'], {
        'id': 'device',
        'name': 'Phone',
        'platform': 'android',
        'app_version': '1.9.0',
      });
      expect(result.tokens.accessToken, 'access');
      expect(result.tokens.refreshToken, 'refresh');
      expect(result.user.login, 'user');
      api.close();
    });

    test('TOTP остаётся обязательным после проверки ключа', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async => jsonEncode(credential));
      final api = ApiClient(
        client: MockClient((request) async {
          if (request.url.path == '/api/v1/auth/passkey/options') {
            return http.Response(jsonEncode({
              'token': 'challenge-token',
              'options': {'challenge': 'Y2hhbGxlbmdl'},
            }), 200);
          }
          return http.Response(
              jsonEncode({'status': 'totp_required', 'challenge': 'totp-token'}), 200);
        }),
        accessToken: () => null,
        refresh: () async => false,
        baseUrl: 'https://example.test',
      );
      await expectLater(
        AuthService(api).loginWithPasskey(
          login: '',
          deviceId: 'device',
          deviceName: 'Phone',
          appVersion: '1.9.0',
        ),
        throwsA(isA<TotpRequiredException>()
            .having((e) => e.challenge, 'challenge', 'totp-token')),
      );
      api.close();
    });
  });

  testWidgets('кнопка входит через существующий signIn', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final app = FakeAppProvider();
    addTearDown(app.dispose);
    await tester.pumpWidget(ChangeNotifierProvider<AppProvider>.value(
      value: app,
      child: MaterialApp(theme: buildTheme(), home: const LoginScreen()),
    ));
    await tester.enterText(find.byType(TextFormField).first, 'user');
    await tester.ensureVisible(find.text('Войти с ключом доступа'));
    await tester.tap(find.text('Войти с ключом доступа'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(app.login, 'user');
    expect(app.signedIn, isTrue);
  });

  testWidgets('passkey открывает существующую форму TOTP', (tester) async {
    final app = FakeAppProvider(error: const TotpRequiredException('totp-token'));
    addTearDown(app.dispose);
    await tester.pumpWidget(ChangeNotifierProvider<AppProvider>.value(
      value: app,
      child: MaterialApp(theme: buildTheme(), home: const LoginScreen()),
    ));
    await tester.ensureVisible(find.text('Войти с ключом доступа'));
    await tester.tap(find.text('Войти с ключом доступа'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Двухфакторная аутентификация'), findsOneWidget);
    expect(find.text('Подтвердить вход'), findsOneWidget);
  });

  testWidgets('отмена системного выбора не показывает ошибку', (tester) async {
    final app = FakeAppProvider(error: const PasskeyException('cancelled'));
    addTearDown(app.dispose);
    await tester.pumpWidget(ChangeNotifierProvider<AppProvider>.value(
      value: app,
      child: MaterialApp(theme: buildTheme(), home: const LoginScreen()),
    ));
    await tester.ensureVisible(find.text('Войти с ключом доступа'));
    await tester.tap(find.text('Войти с ключом доступа'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Выбор ключа отменён'), findsNothing);
    expect(find.text('Войти с ключом доступа'), findsOneWidget);
  });

  test('feature сохраняется при обновлении тарифов', () {
    final config = testConfig(const ['passkey']);
    expect(config.passkeyAvailable, isTrue);
    expect(config.withPlans(const []).passkeyAvailable, isTrue);
  });
}
