import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tmps/models/storage.dart';
import 'package:tmps/services/api_client.dart';
import 'package:tmps/services/node_service.dart';
import 'package:tmps/services/update_service.dart';

Map<String, dynamic> schema(String server) {
  const operations = <String, List<String>>{
    'auth_logout': ['POST', '/api/v1/auth/logout'],
    'me': ['GET', '/api/v1/me'],
    'list_devices': ['GET', '/api/v1/devices'],
    'drop_device': ['DELETE', '/api/v1/devices/{device_pk}'],
    'list_plans': ['GET', '/api/v1/plans'],
    'my_storages': ['GET', '/api/v1/storages'],
    'create_storage': ['POST', '/api/v1/storages'],
    'one_storage': ['GET', '/api/v1/storages/{code}'],
    'storage_token': ['POST', '/api/v1/storages/{code}/token'],
    'extend': ['POST', '/api/v1/storages/{code}/extend'],
    'change_plan': ['POST', '/api/v1/storages/{code}/plan'],
    'rename': ['PATCH', '/api/v1/storages/{code}'],
    'set_access': ['PATCH', '/api/v1/storages/{code}/access'],
    'set_password': ['POST', '/api/v1/storages/{code}/password'],
    'rotate': ['POST', '/api/v1/storages/{code}/rotate'],
    'delete_storage': ['DELETE', '/api/v1/storages/{code}'],
  };
  final paths = <String, Map<String, dynamic>>{};
  for (final entry in operations.entries) {
    final methods = paths.putIfAbsent(
      entry.value[1],
      () => <String, dynamic>{},
    );
    methods[entry.value[0].toLowerCase()] = {
      'operationId': '${entry.key}_test',
    };
  }
  return {
    'openapi': '3.1.0',
    'servers': [
      {'url': server},
    ],
    'paths': paths,
  };
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('OpenAPI origin', () {
    test('чужой servers url не получает Bearer token', () async {
      final requests = <http.Request>[];
      final api = ApiClient(
        client: MockClient((request) async {
          requests.add(request);
          if (request.url.path == '/api/v1/openapi.json') {
            return http.Response(
                jsonEncode(schema('https://attacker.test/stolen')), 200);
          }
          expect(request.url.path, '/api/v1/me');
          return http.Response('{"ok":true}', 200);
        }),
        accessToken: () => 'secret-access-token',
        refresh: () async => false,
        baseUrl: 'https://example.test',
      );
      await api.discover();
      await api.operation('me');
      expect(api.baseUrl, 'https://example.test');
      expect(requests.map((r) => r.url.host).toSet(), {'example.test'});
      expect(requests.last.headers['Authorization'], 'Bearer secret-access-token');
      api.close();
    });

    test('same-origin canonical URL остаётся разрешённым', () async {
      final api = ApiClient(
        client: MockClient((request) async {
          if (request.url.path == '/api/v1/openapi.json') {
            return http.Response(
                jsonEncode(schema('https://example.test/canonical')), 200);
          }
          return http.Response('{"ok":true}', 200);
        }),
        accessToken: () => null,
        refresh: () async => false,
        baseUrl: 'https://example.test',
      );
      await api.discover();
      expect(api.baseUrl, 'https://example.test');
      api.close();
    });
  });

  test('owner grant не отправляется по HTTP', () async {
    var calls = 0;
    final node = NodeService(
      client: MockClient((request) async {
        calls++;
        return http.Response('{}', 200);
      }),
    );
    final grant = OwnerGrant.fromJson(const {
      'token': 'owner-secret',
      'header': 'X-Tmps-Owner',
      'base_url': 'http://node.example/root',
      'expires_in': 3600,
    });
    await expectLater(node.state('code', grant), throwsA(isA<ApiException>()));
    expect(calls, 0);
    node.close();
  });

  group('APK update', () {
    const pathChannel = MethodChannel('plugins.flutter.io/path_provider');

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(pathChannel, null);
    });

    test('слишком большой APK отклоняется до сетевого запроса', () async {
      var calls = 0;
      final service = UpdateService(
        client: MockClient((request) async {
          calls++;
          return http.Response('{}', 200);
        }),
      );
      const apk = ReleaseAsset(
        name: 'app.apk',
        url: 'https://example.test/app.apk',
        size: 512 * 1024 * 1024 + 1,
      );
      const checksum = ReleaseAsset(
        name: 'app.apk.sha256',
        url: 'https://example.test/app.apk.sha256',
        size: 64,
      );
      await expectLater(
        service.download(apk, checksum: checksum),
        throwsA(isA<UpdateFailure>().having(
            (e) => e.message, 'message', contains('допустимый размер'))),
      );
      expect(calls, 0);
      service.close();
    });

    test('пустая контрольная сумма возвращает понятную ошибку', () async {
      final dir = await Directory.systemTemp.createTemp('tmps-update-test');
      addTearDown(() async {
        await dir.delete(recursive: true);
      });
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(pathChannel, (call) async => dir.path);
      final service = UpdateService(
        client: MockClient((request) async {
          if (request.url.path.endsWith('.sha256')) {
            return http.Response(' \n ', 200);
          }
          return http.Response.bytes([1, 2, 3], 200);
        }),
      );
      const apk = ReleaseAsset(
        name: 'app.apk',
        url: 'https://example.test/app.apk',
        size: 3,
      );
      const checksum = ReleaseAsset(
        name: 'app.apk.sha256',
        url: 'https://example.test/app.apk.sha256',
        size: 3,
      );
      await expectLater(
        service.download(apk, checksum: checksum),
        throwsA(isA<UpdateFailure>().having(
            (e) => e.message, 'message', 'Контрольная сумма имеет неверный формат')),
      );
      expect(await File('${dir.path}/updates/app.apk').exists(), isFalse);
      service.close();
    });
  });
}
