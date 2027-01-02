import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nlpa2/services/app_updater_service.dart';
import 'package:nlpa2/services/network_status_service.dart';
import 'package:nlpa2/services/remote_gateway_service.dart';
import 'package:nlpa2/services/remote_profile_controller.dart';
import 'package:nlpa2/services/sms_relay_service.dart';
import 'package:nlpa2/services/update_service.dart';
import 'package:nlpa2/services/vowifi_platform_service.dart';
import 'package:nlpa2/settings/app_settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

const String _token = 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'; // 43 chars

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // The REST listener is a real socket; the test HTTP client must not be the
  // flutter_test override that answers 400 to everything.
  setUpAll(() {
    HttpOverrides.global = null;
  });

  group('Remote gateway REST surface', () {
    late _Profiles profiles;
    late _Relay relay;
    late _FakeUpdateService fakeUpdateService;
    late _FakeAppUpdater fakeAppUpdater;
    late RemoteGatewayService service;
    late HttpClient client;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      await AppSettings().setDataGuardEnabled(true);
      await AppSettings().setProxyLinkageEnabled(false);
      profiles = _Profiles();
      relay = _Relay();
      fakeUpdateService = _FakeUpdateService();
      fakeAppUpdater = _FakeAppUpdater();
      service = RemoteGatewayService(
        smsRelay: relay,
        profiles: profiles,
        updateService: fakeUpdateService,
        appUpdater: fakeAppUpdater,
        bindAddress: InternetAddress.loopbackIPv4,
      );
      client = HttpClient();
      await service.start();
      await Future<void>.delayed(const Duration(milliseconds: 120));
    });

    tearDown(() async {
      client.close(force: true);
      await service.stop();
    });

    Future<HttpClientResponse> get(String path, {bool auth = true}) async {
      final request = await client.getUrl(
        Uri.parse('http://127.0.0.1:${RemoteGatewayService.port}$path'),
      );
      if (auth) {
        request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $_token');
      }
      return request.close();
    }

    Future<({int status, Object? body})> post(
      String path, {
      Map<String, Object?>? payload,
      bool auth = true,
    }) async {
      final request = await client.postUrl(
        Uri.parse('http://127.0.0.1:${RemoteGatewayService.port}$path'),
      );
      if (auth) {
        request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $_token');
      }
      request.headers.contentType = ContentType.json;
      request.write(jsonEncode(payload ?? const <String, Object?>{}));
      final response = await request.close();
      final text = await response.transform(utf8.decoder).join();
      return (
        status: response.statusCode,
        body: text.isEmpty ? null : jsonDecode(text),
      );
    }

    test('dashboard root is served as HTML without a token', () async {
      final response = await get('/', auth: false);
      final body = await response.transform(utf8.decoder).join();
      expect(response.statusCode, HttpStatus.ok);
      expect(response.headers.contentType?.mimeType, 'text/html');
      // The console is useless if the token gate or the data-guard panel is
      // missing, so both are asserted as part of the served document.
      expect(body, contains('id="login"'));
      expect(body, contains('id="guardBox"'));
      expect(body, contains('id="barkBox"'));
      expect(body, contains('id="updateBox"'));
      expect(body, contains('/api/v1/dashboard'));
      expect(body, contains('/api/v1/update'));
      expect(body, contains('/jsqr.js'));
    });

    test('jsqr asset is served without a token', () async {
      final response = await get('/jsqr.js', auth: false);
      final body = await response.transform(utf8.decoder).join();
      expect(response.statusCode, HttpStatus.ok);
      expect(response.headers.contentType?.mimeType, 'application/javascript');
      expect(body, isNotEmpty);
      expect(body, contains('jsQR'));
    });

    test('dashboard endpoint rejects a missing token', () async {
      final response = await get('/api/v1/dashboard', auth: false);
      expect(response.statusCode, HttpStatus.unauthorized);
      await response.drain<void>();
    });

    test('dashboard endpoint returns status, profiles, messages and data guard', () async {
      final response = await get('/api/v1/dashboard');
      expect(response.statusCode, HttpStatus.ok);
      final body = jsonDecode(await response.transform(utf8.decoder).join()) as Map;

      final status = body['status'] as Map;
      expect(status['gateway'], 'running');
      expect((status['device'] as Map)['batteryPercent'], 96);
      expect(status['proxy'], isA<Map>());
      expect(status['dataGuard'], isA<Map>());
      expect((status['dataGuard'] as Map)['enabled'], isTrue);

      final profiles = (body['profiles'] as List).cast<Map>();
      expect(profiles.length, 2);
      expect(profiles.first['iccidPrefix'], '890100');

      final messages = (body['messages'] as List).cast<Map>();
      expect(messages.length, 2);
      expect(messages.first['otp'], '194820');

      final guard = body['dataGuard'] as Map;
      expect((guard['capabilities'] as Map)['canEnforce'], isFalse);
      expect(guard['subscriptions'], isA<List>());
    });

    test('sms history endpoint honours the limit and keeps otp', () async {
      final response = await get('/api/v1/sms/history?limit=1');
      expect(response.statusCode, HttpStatus.ok);
      final body = jsonDecode(await response.transform(utf8.decoder).join()) as Map;
      final messages = (body['messages'] as List).cast<Map>();
      expect(messages.length, 1);
      expect(messages.single['otp'], '194820');
      expect(messages.single['delivered'], isTrue);
    });

    test('data guard config toggles are persisted and echoed', () async {
      final result = await post(
        '/api/v1/dataguard',
        payload: {'enabled': false, 'restoreOnRevert': false},
      );
      expect(result.status, HttpStatus.ok);
      final body = result.body! as Map;
      expect(body['enabled'], isFalse);
      expect(body['restoreOnRevert'], isFalse);

      final status = (jsonDecode(
        await (await get('/api/v1/status')).transform(utf8.decoder).join(),
      ) as Map)['dataGuard'] as Map;
      expect(status['enabled'], isFalse);
      expect(status['restoreOnRevert'], isFalse);
    });

    test('data guard apply reports a missing subscription instead of faking success', () async {
      final result = await post('/api/v1/dataguard/apply');
      expect(result.status, HttpStatus.conflict);
      expect((result.body! as Map)['error'], 'subscription_not_found');
    });

    Future<({int status, Object? body})> delete(String path) async {
      final request = await client.deleteUrl(
        Uri.parse('http://127.0.0.1:${RemoteGatewayService.port}$path'),
      );
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $_token');
      final response = await request.close();
      final text = await response.transform(utf8.decoder).join();
      return (
        status: response.statusCode,
        body: text.isEmpty ? null : jsonDecode(text),
      );
    }

    void answerMockLocation(Map<String, Object?> Function() status) {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
        const MethodChannel('ee.nekoko.mock_location'),
        (call) async => switch (call.method) {
          'getStatus' => status(),
          'startMockLocation' || 'stopMockLocation' => true,
          _ => null,
        },
      );
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
          const MethodChannel('ee.nekoko.mock_location'),
          null,
        );
      });
    }

    Map<String, Object?> idleLocation() => <String, Object?>{
          'isMocking': false,
          'mode': 'system',
          'latitude': 0.0,
          'longitude': 0.0,
          'accuracy': 0.0,
          'isMockApp': true,
          'isShizukuAvailable': false,
          'providers': <String>[],
        };

    test('location endpoint reports the injection state', () async {
      answerMockLocation(idleLocation);
      final response = await get('/api/v1/location');
      expect(response.statusCode, HttpStatus.ok);
      final body = jsonDecode(await response.transform(utf8.decoder).join()) as Map;
      expect(body['injecting'], isFalse);
      expect(body['mode'], 'system');
      expect(body['isMockApp'], isTrue);
      expect(body['providers'], isEmpty);
    });

    test('location injection requires coordinates', () async {
      final result = await post('/api/v1/location', payload: {'label': '某地'});
      expect(result.status, HttpStatus.conflict);
      expect((result.body! as Map)['error'], 'coordinates_required');
    });

    test('location injection rejects an out-of-range latitude', () async {
      final result = await post(
        '/api/v1/location',
        payload: {'latitude': 91, 'longitude': 0},
      );
      expect(result.status, HttpStatus.conflict);
      expect((result.body! as Map)['error'], 'latitude_out_of_range');
    });

    test('location injection reports the native refusal instead of success',
        () async {
      // No mock app permission: the plugin registers no test provider and
      // answers false, which must surface as a failure, not a 200.
      answerMockLocation(idleLocation);
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
        const MethodChannel('ee.nekoko.mock_location'),
        (call) async => switch (call.method) {
          'getStatus' => idleLocation(),
          'startMockLocation' => false,
          _ => null,
        },
      );
      final result = await post(
        '/api/v1/location',
        payload: {'latitude': 22.3193, 'longitude': 114.1694},
      );
      expect(result.status, HttpStatus.conflict);
      expect((result.body! as Map)['success'], isFalse);
      expect((result.body! as Map)['error'], 'injection_failed');
    });

    test('location injection succeeds and shows up in the dashboard status',
        () async {
      answerMockLocation(() => <String, Object?>{
            'isMocking': true,
            'mode': 'system',
            'latitude': 22.3193,
            'longitude': 114.1694,
            'accuracy': 3.0,
            'isMockApp': true,
            'isShizukuAvailable': false,
            'providers': <String>['gps', 'network'],
          });
      final result = await post(
        '/api/v1/location',
        payload: {
          'latitude': 22.3193,
          'longitude': 114.1694,
          'label': '香港尖沙咀',
        },
      );
      expect(result.status, HttpStatus.ok);
      final body = result.body! as Map;
      expect(body['success'], isTrue);
      expect(body['injecting'], isTrue);
      expect(body['label'], '香港尖沙咀');

      final dashboard = jsonDecode(
        await (await get('/api/v1/dashboard')).transform(utf8.decoder).join(),
      ) as Map;
      final location = (dashboard['status'] as Map)['location'] as Map;
      expect(location['injecting'], isTrue);
      expect(location['providers'], ['gps', 'network']);
    });

    test('deleting the location stops the injection', () async {
      answerMockLocation(idleLocation);
      final result = await delete('/api/v1/location');
      expect(result.status, HttpStatus.ok);
      expect((result.body! as Map)['success'], isTrue);
      expect((result.body! as Map)['injecting'], isFalse);
    });

    Map<String, Object?> textCommand(String name, [String argument = '']) {
      final text = argument.isEmpty ? '/$name' : '/$name $argument';
      return {
        'update_id': 900,
        'message': {
          'message_id': 900,
          'from': {'id': 10000001, 'is_bot': false},
          'chat': {'id': 10000001, 'type': 'private'},
          'text': text,
        },
      };
    }

    test('guard command reports state and the real enforcement capability', () async {
      final payload = await service.handleTelegramUpdateForTesting(
        textCommand('guard'),
        '10000001',
      );
      final text = '${payload!['text']}';
      expect(text, contains('流量卫士'));
      expect(text, contains('强制能力'));
      // The test host has no MODIFY_PHONE_STATE and no root, so the reply must
      // state that enforcement is unavailable rather than imply it worked.
      expect(text, contains('不可用'));
      final rows = (payload['reply_markup'] as Map)['inline_keyboard'] as List;
      expect(rows, isNotEmpty);
    });

    test('guard_toggle flips the persisted setting', () async {
      final before = AppSettings().dataGuardEnabled;
      await service.handleTelegramUpdateForTesting(
        textCommand('guard_toggle'),
        '10000001',
      );
      expect(AppSettings().dataGuardEnabled, isNot(before));
    });

    test('proxy command explains the controller state and where to configure it', () async {
      final payload = await service.handleTelegramUpdateForTesting(
        textCommand('proxy'),
        '10000001',
      );
      final text = '${payload!['text']}';
      expect(text, contains('代理联动'));
      expect(text, contains('控制器'));
      expect(text, contains('配置入口'));
      // No Clash controller runs in the test host: it must say disconnected.
      expect(text, contains('未连接'));
    });

    test('status summary names the virtual location state', () async {
      answerMockLocation(() => <String, Object?>{
            'isMocking': true,
            'mode': 'system',
            'latitude': 22.3193,
            'longitude': 114.1694,
            'accuracy': 3.0,
            'isMockApp': true,
            'isShizukuAvailable': false,
            'providers': <String>['gps'],
          });
      await post(
        '/api/v1/location',
        payload: {'latitude': 22.3193, 'longitude': 114.1694, 'label': '香港尖沙咀'},
      );

      final payload = await service.handleTelegramUpdateForTesting(
        textCommand('status'),
        '10000001',
      );
      final text = '${payload!['text']}';
      expect(text, contains('虚拟定位'));
      expect(text, contains('正在注入'));
      expect(text, contains('香港尖沙咀'));
      expect(text, contains('22.3193'));
    });

    test('tunnel command surfaces the Cloudflare channel with a masked id', () async {
      final payload = await service.handleTelegramUpdateForTesting(
        textCommand('tunnel'),
        '10000001',
      );
      final text = '${payload!['text']}';
      expect(text, contains('Cloudflare 加密隧道'));
      expect(text, contains('通道 ID'));
      expect(text, contains('加密存储'));
      expect(text, contains('配置位置'));
      // The full channel id must never be printed back to the chat.
      expect(text, isNot(contains('ch_7a4c947e0aa1')));
      expect(text, contains('ch_7a4…0aa1'));
    });

    test('bark endpoints configure, test, and clear self-hosted Bark push', () async {
      final initial = jsonDecode(
        await (await get('/api/v1/bark')).transform(utf8.decoder).join(),
      ) as Map;
      expect(initial['enabled'], isFalse);
      expect(initial['serverUrl'], 'https://api.day.app');

      final bad = await post(
        '/api/v1/bark',
        payload: {'enabled': true, 'serverUrl': 'http://bark.example.com', 'deviceKey': 'k1'},
      );
      expect(bad.status, HttpStatus.conflict);
      expect((bad.body! as Map)['error'], 'invalid_endpoint');

      final badTypes = await post(
        '/api/v1/bark',
        payload: {'enabled': 'yes', 'serverUrl': 123},
      );
      expect(badTypes.status, HttpStatus.conflict);
      expect((badTypes.body! as Map)['error'], 'invalid_config');

      final conflict = await post(
        '/api/v1/bark',
        payload: {
          'enabled': true,
          'fullUrl': 'https://bark.selfhosted.net/sub/SecretKeyXYZ',
          'deviceKey': 'AnotherKey',
        },
      );
      expect(conflict.status, HttpStatus.conflict);
      expect((conflict.body! as Map)['error'], 'bark_input_conflict');

      final imported = await post(
        '/api/v1/bark',
        payload: {
          'enabled': true,
          'fullUrl': 'https://bark.selfhosted.net/sub/SecretKeyXYZ',
          'group': 'RouterSIM',
        },
      );
      expect(imported.status, HttpStatus.ok);
      final importedJson = jsonEncode(imported.body);
      expect(importedJson, isNot(contains('SecretKeyXYZ')));
      expect((imported.body! as Map)['serverUrl'], 'https://bark.selfhosted.net/sub');

      final saved = await post(
        '/api/v1/bark',
        payload: {
          'enabled': true,
          'serverUrl': 'https://bark.selfhosted.net',
          'deviceKey': 'MyKey123',
          'group': 'RouterSIM',
          'pushSms': true,
          'pushCalls': true,
          'pushSwitch': true,
          'pushBattery': true,
        },
      );
      expect(saved.status, HttpStatus.ok);
      final savedBody = saved.body! as Map;
      expect(savedBody['enabled'], isTrue);
      expect(savedBody['serverUrl'], 'https://bark.selfhosted.net');
      expect(savedBody['keyConfigured'], isTrue);
      expect(jsonEncode(savedBody), isNot(contains('MyKey123')));

      final tested = await post('/api/v1/bark/test');
      expect(tested.status, HttpStatus.ok);
      expect((tested.body! as Map)['success'], isTrue);
      expect(relay.barkTestCalls, 1);

      final cleared = await delete('/api/v1/bark');
      expect(cleared.status, HttpStatus.ok);
      expect((cleared.body! as Map)['enabled'], isFalse);
      expect((cleared.body! as Map)['keyConfigured'], isFalse);
    });

    test('delete request supports 1-based slot index and dashboard exposes enriched fields', () async {
      final dashboard = jsonDecode(
        await (await get('/api/v1/dashboard')).transform(utf8.decoder).join(),
      ) as Map;
      final profiles = (dashboard['profiles'] as List).cast<Map>();
      expect(profiles.first['iccid'], '8901000000000000001');
      expect(profiles.first['isDefault'], isA<bool>());
      expect(dashboard['keepAliveRules'], isA<List>());
      expect(dashboard['vowifi'], isA<Map>());

      final statusMap = dashboard['status'] as Map;
      expect(statusMap['switchCooldownSeconds'], RemoteGatewayService.switchCooldown.inSeconds);
      expect(statusMap['cooldownRemainingSeconds'], isA<int>());

      final reqByIdx = await post('/api/v1/delete/request', payload: {'profile': '2'});
      expect(reqByIdx.status, HttpStatus.ok);
      final reqBody = reqByIdx.body! as Map;
      expect(reqBody['state'], 'confirm_required');
      expect(reqBody['iccid'], '8901000000000000002');
      expect(reqBody['token'], isA<String>());
    });

    test('location config updates linkage settings, per-card rules, and rejects bad mode', () async {
      answerMockLocation(idleLocation);
      addTearDown(() async {
        await AppSettings().setMockLocationLinkageEnabled(false);
        await AppSettings().setMockLocationMode('system');
        await AppSettings().setMockLocationAutoRestore(true);
        await AppSettings().setMockLocationCustomRules(const {});
      });
      final bad = await post('/api/v1/location/config', payload: {'mode': 'root_magic'});
      expect(bad.status, HttpStatus.conflict);
      expect((bad.body! as Map)['error'], 'invalid_mode');

      final updated = await post(
        '/api/v1/location/config',
        payload: {
          'linkageEnabled': true,
          'mode': 'shizuku',
          'autoRestore': false,
          'iccid': '8901000000000000002',
          'rule': '22.2988,114.1722',
        },
      );
      expect(updated.status, HttpStatus.ok);
      final body = updated.body! as Map;
      expect(body['linkageEnabled'], isTrue);
      expect(body['configuredMode'], 'shizuku');
      expect(body['autoRestore'], isFalse);
      expect((body['customRules'] as Map)['8901000000000000002'], '22.2988,114.1722');
      expect(AppSettings().mockLocationMode, 'shizuku');

      final profiles = (jsonDecode(
        await (await get('/api/v1/profiles')).transform(utf8.decoder).join(),
      ) as Map)['profiles'] as List;
      expect((profiles[1] as Map)['locationRule'], '22.2988,114.1722');
    });

    test('keepalive supports custom dwellSeconds, enabled=false removal, and DELETE', () async {
      final created = await post(
        '/api/v1/keepalive',
        payload: {
          'profile': '2',
          'intervalDays': 45,
          'dwellSeconds': 300,
          'enabled': true,
        },
      );
      expect(created.status, HttpStatus.ok);
      final createdBody = created.body! as Map;
      expect(createdBody['state'], 'keepalive_set');
      expect(createdBody['intervalDays'], 45);
      expect(createdBody['dwellSeconds'], 300);

      final removedByFlag = await post(
        '/api/v1/keepalive',
        payload: {'profile': '2', 'enabled': false},
      );
      expect(removedByFlag.status, HttpStatus.ok);
      expect((removedByFlag.body! as Map)['state'], 'keepalive_removed');

      await post(
        '/api/v1/keepalive',
        payload: {'profile': '8901000000000000002', 'intervalDays': 60, 'dwellSeconds': 240},
      );
      final deleted = await delete('/api/v1/keepalive?iccid=8901000000000000002');
      expect(deleted.status, HttpStatus.ok);
      expect((deleted.body! as Map)['state'], 'keepalive_removed');

      final rules = (jsonDecode(
        await (await get('/api/v1/keepalive')).transform(utf8.decoder).join(),
      ) as Map)['rules'] as List;
      expect(rules, isEmpty);
    });

    test('sms retry forwards id and sms history delete removes one or clears all', () async {
      final retried = await post('/api/v1/sms/retry', payload: {'id': 'older'});
      expect(retried.status, HttpStatus.ok);
      expect((retried.body! as Map)['id'], 'older');
      expect(relay.lastRetriedId, 'older');

      final deletedOne = await delete('/api/v1/sms/history?id=older');
      expect(deletedOne.status, HttpStatus.ok);
      expect((deletedOne.body! as Map)['status'], 'deleted');
      var remaining = (jsonDecode(
        await (await get('/api/v1/sms/history?limit=10')).transform(utf8.decoder).join(),
      ) as Map)['messages'] as List;
      expect(remaining.length, 1);
      expect((remaining.single as Map)['id'], 'newest');

      final cleared = await delete('/api/v1/sms/history?all=1');
      expect(cleared.status, HttpStatus.ok);
      expect((cleared.body! as Map)['status'], 'cleared');
      remaining = (jsonDecode(
        await (await get('/api/v1/sms/history?limit=10')).transform(utf8.decoder).join(),
      ) as Map)['messages'] as List;
      expect(remaining, isEmpty);
    });

    test('relay endpoint masks identifiers and triggers channel test', () async {
      final res = await get('/api/v1/relay');
      expect(res.statusCode, HttpStatus.ok);
      final raw = await res.transform(utf8.decoder).join();
      expect(raw, isNot(contains('ch_7a4c947e0aa1')));
      final body = jsonDecode(raw) as Map;
      expect(body['mode'], SmsRelayMode.cfWorker);
      expect(body['cfChannelIdMasked'], 'ch_7a4…0aa1');
      expect(body['cfTokenConfigured'], isTrue);

      final testRes = await post('/api/v1/relay/test');
      expect(testRes.status, HttpStatus.ok);
      expect((testRes.body! as Map)['success'], isTrue);
      expect(relay.relayTestCalls, 1);
    });

    test('DELETE /api/v1/logs clears recorded failures', () async {
      final failRes = await post('/api/v1/location', payload: {'label': 'missing coords'});
      expect(failRes.status, HttpStatus.conflict);

      var logs = (jsonDecode(
        await (await get('/api/v1/logs')).transform(utf8.decoder).join(),
      ) as Map)['failures'] as List;
      expect(logs, isNotEmpty);

      final cleared = await delete('/api/v1/logs');
      expect(cleared.status, HttpStatus.ok);
      expect((cleared.body! as Map)['failures'], isEmpty);

      logs = (jsonDecode(
        await (await get('/api/v1/logs')).transform(utf8.decoder).join(),
      ) as Map)['failures'] as List;
      expect(logs, isEmpty);
    });

    test('update endpoints report release status, start APK/Magisk updates, and gate reboot', () async {
      final infoRes = await get('/api/v1/update?refresh=1');
      expect(infoRes.statusCode, HttpStatus.ok);
      final info = jsonDecode(await infoRes.transform(utf8.decoder).join()) as Map;
      expect((info['current'] as Map)['build'], 152);
      expect(info['updateAvailable'], isTrue);
      expect((info['available'] as Map)['version'], '1.4.9');
      expect(info['moduleSync'], 'upToDate');

      final badMode = await post('/api/v1/update/apply', payload: {'mode': 'bogus'});
      expect(badMode.status, HttpStatus.conflict);
      expect((badMode.body! as Map)['error'], 'invalid_mode');

      final privApply = await post(
        '/api/v1/update/apply',
        payload: {'mode': 'apk_privileged'},
      );
      expect(privApply.status, HttpStatus.ok);
      expect((privApply.body! as Map)['mode'], 'apk_privileged');
      expect(fakeAppUpdater.lastMode, 'apk_privileged');

      final apkApply = await post('/api/v1/update/apply', payload: {'mode': 'apk_root'});
      expect(apkApply.status, HttpStatus.ok);
      expect((apkApply.body! as Map)['mode'], 'apk_root');
      expect(fakeAppUpdater.lastMode, 'apk_root');

      final stateOnlyRes = await get('/api/v1/update?stateOnly=1');
      expect(stateOnlyRes.statusCode, HttpStatus.ok);
      final stateOnly =
          jsonDecode(await stateOnlyRes.transform(utf8.decoder).join()) as Map;
      expect((stateOnly['job'] as Map)['phase'], 'downloading');

      final modApply = await post(
        '/api/v1/update/apply',
        payload: {'mode': 'magisk_module'},
      );
      expect(modApply.status, HttpStatus.ok);
      expect(fakeAppUpdater.lastMode, 'magisk_module');

      final unconfirmedReboot = await post('/api/v1/update/reboot', payload: {});
      expect(unconfirmedReboot.status, HttpStatus.conflict);
      expect((unconfirmedReboot.body! as Map)['error'], 'confirm_required');

      final rebooted = await post(
        '/api/v1/update/reboot',
        payload: {'confirm': true},
      );
      expect(rebooted.status, HttpStatus.ok);
      expect((rebooted.body! as Map)['rebooting'], isTrue);
      expect(fakeAppUpdater.rebootCalls, 1);
    });

    test(
      'transient unsupported capability probe preserves previously detected capabilities',
      () async {
        final firstRes = await get('/api/v1/update');
        expect(firstRes.statusCode, HttpStatus.ok);
        final firstBody =
            jsonDecode(await firstRes.transform(utf8.decoder).join()) as Map;
        final firstCaps = firstBody['capabilities'] as Map;
        expect(firstCaps['supported'], isTrue);
        expect(firstCaps['canPrivilegedInstall'], isTrue);
        expect(firstCaps['hasRoot'], isTrue);

        // Simulate a transient timeout/error returning unsupported().
        fakeAppUpdater.capabilitiesOverride =
            const AppUpdateCapabilities.unsupported();

        final secondRes = await get('/api/v1/update');
        expect(secondRes.statusCode, HttpStatus.ok);
        final secondBody =
            jsonDecode(await secondRes.transform(utf8.decoder).join()) as Map;
        final secondCaps = secondBody['capabilities'] as Map;
        expect(secondCaps['supported'], isTrue);
        expect(secondCaps['canPrivilegedInstall'], isTrue);
        expect(secondCaps['hasRoot'], isTrue);
      },
    );
  });

  group('Reader timeout fallbacks', () {
    late _Profiles profiles;
    late _Relay relay;
    late RemoteGatewayService service;
    late HttpClient client;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      await AppSettings().setDataGuardEnabled(true);
      await AppSettings().setProxyLinkageEnabled(false);
      profiles = _Profiles();
      relay = _Relay();
      service = RemoteGatewayService(
        smsRelay: relay,
        profiles: profiles,
        bindAddress: InternetAddress.loopbackIPv4,
        statusProbeTimeout: const Duration(milliseconds: 120),
        readerOpTimeout: const Duration(milliseconds: 120),
        dashboardProfilesTimeout: const Duration(milliseconds: 120),
      );
      client = HttpClient();
      await service.start();
      await Future<void>.delayed(const Duration(milliseconds: 120));
    });

    tearDown(() async {
      client.close(force: true);
      await service.stop();
    });

    Future<HttpClientResponse> get(String path) async {
      final request = await client.getUrl(
        Uri.parse('http://127.0.0.1:${RemoteGatewayService.port}$path'),
      );
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $_token');
      return request.close();
    }

    test('hung OMAPI reader degrades gracefully with readerWarning and cached profiles', () async {
      // Warm snapshot while reader is healthy
      final warmRes = await get('/api/v1/dashboard');
      expect(warmRes.statusCode, HttpStatus.ok);
      final warmBody =
          jsonDecode(await warmRes.transform(utf8.decoder).join()) as Map;
      expect((warmBody['profiles'] as List).length, 2);
      expect(warmBody['readerWarning'], isNull);

      // Simulate wedged OMAPI reader (futures never complete)
      profiles.hangReader = true;

      final sw = Stopwatch()..start();
      final statusRes = await get('/api/v1/status');
      expect(statusRes.statusCode, HttpStatus.ok);
      final statusBody =
          jsonDecode(await statusRes.transform(utf8.decoder).join()) as Map;
      expect(statusBody['gateway'], 'running');
      expect((statusBody['device'] as Map)['batteryPercent'], 96);
      expect(statusBody['readerWarning'], isA<String>());

      final dashRes = await get('/api/v1/dashboard');
      expect(dashRes.statusCode, HttpStatus.ok);
      final dashBody =
          jsonDecode(await dashRes.transform(utf8.decoder).join()) as Map;
      expect(dashBody['readerWarning'], isA<String>());
      expect((dashBody['profiles'] as List).length, 2);
      expect((dashBody['readers'] as List).length, 1);
      expect((dashBody['messages'] as List).length, 2);
      expect(sw.elapsedMilliseconds, lessThan(3000));
    });
  });

  group('HTTP listener recovery', () {
    late _Profiles profiles;
    late _Relay relay;
    RemoteGatewayService? service;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      await AppSettings().setDataGuardEnabled(true);
      await AppSettings().setProxyLinkageEnabled(false);
      profiles = _Profiles();
      relay = _Relay();
    });

    tearDown(() async {
      await service?.stop();
      service = null;
    });

    Future<int> fetchRootStatus() async {
      final client = HttpClient();
      try {
        final request = await client.getUrl(
          Uri.parse('http://127.0.0.1:${RemoteGatewayService.port}/'),
        );
        request.headers.set(HttpHeaders.connectionHeader, 'close');
        final response = await request.close();
        await response.drain<void>();
        return response.statusCode;
      } finally {
        client.close(force: true);
      }
    }

    test(
      'unexpected socket close automatically rebinds on the same IP',
      () async {
        final gw = RemoteGatewayService(
          smsRelay: relay,
          profiles: profiles,
          bindAddress: InternetAddress.loopbackIPv4,
          unexpectedCloseRecoveryDelay: const Duration(milliseconds: 120),
        );
        service = gw;
        await gw.start();
        expect(await fetchRootStatus(), HttpStatus.ok);

        await gw.closeServerSocketUnexpectedlyForTesting();
        await Future<void>.delayed(const Duration(milliseconds: 10));
        expect(gw.apiUrl, isNull);

        var recovered = false;
        final deadline = DateTime.now().add(const Duration(seconds: 2));
        while (DateTime.now().isBefore(deadline)) {
          await Future<void>.delayed(const Duration(milliseconds: 40));
          try {
            if (await fetchRootStatus() == HttpStatus.ok) {
              recovered = true;
              break;
            }
          } catch (_) {}
        }
        expect(recovered, isTrue);
        expect(gw.apiUrl, 'http://127.0.0.1:${RemoteGatewayService.port}/');
      },
    );

    test(
      'silent zombie listener with unchanged IP is detected by liveness probe and rebound',
      () async {
        var simulateDead = false;
        var probeCalls = 0;
        final gw = RemoteGatewayService(
          smsRelay: relay,
          profiles: profiles,
          bindAddress: InternetAddress.loopbackIPv4,
          listenerLivenessProbe: (address, targetPort) async {
            probeCalls++;
            expect(address, InternetAddress.loopbackIPv4);
            expect(targetPort, RemoteGatewayService.port);
            return !simulateDead;
          },
        );
        service = gw;
        await gw.start();
        expect(probeCalls, 0);
        expect(await fetchRootStatus(), HttpStatus.ok);

        // Healthy refresh keeps the existing listener after probing.
        await gw.refreshHttpServerForTesting();
        expect(probeCalls, 1);
        expect(await fetchRootStatus(), HttpStatus.ok);

        // Failed liveness probe forces close + rebind even when IP is identical.
        simulateDead = true;
        await gw.refreshHttpServerForTesting();
        expect(probeCalls, 2);
        expect(gw.apiUrl, 'http://127.0.0.1:${RemoteGatewayService.port}/');
        expect(await fetchRootStatus(), HttpStatus.ok);
      },
    );

    test(
      'default TCP liveness probe keeps healthy listener alive and survives malformed client input',
      () async {
        final gw = RemoteGatewayService(
          smsRelay: relay,
          profiles: profiles,
          bindAddress: InternetAddress.loopbackIPv4,
        );
        service = gw;
        await gw.start();
        expect(await fetchRootStatus(), HttpStatus.ok);

        // Exercises the real Socket.connect liveness probe against loopback.
        await gw.refreshHttpServerForTesting();
        await gw.refreshHttpServerForTesting();
        expect(await fetchRootStatus(), HttpStatus.ok);

        // Send a raw TLS-like ClientHello to trigger HttpException on onError;
        // the listener must stay up and keep serving valid HTTP requests.
        final raw = await Socket.connect(
          InternetAddress.loopbackIPv4,
          RemoteGatewayService.port,
        );
        try {
          raw.add(const <int>[0x16, 0x03, 0x01, 0x00, 0x05, 0x01, 0x00, 0x00]);
          await raw.flush().catchError((Object _) {});
        } finally {
          raw.destroy();
        }
        await Future<void>.delayed(const Duration(milliseconds: 50));

        expect(await fetchRootStatus(), HttpStatus.ok);
      },
    );
  });
}

class _Profiles implements RemoteProfileControl {
  final List<RemoteProfileEntry> _entries = const [
    RemoteProfileEntry(
      iccid: '8901000000000000001',
      rawIccid: '8901000000000000001',
      alias: 'ClubSim HK (+852)',
      enabled: true,
    ),
    RemoteProfileEntry(
      iccid: '8901000000000000002',
      rawIccid: '8901000000000000002',
      alias: 'Saily US (+1 805)',
      enabled: false,
    ),
  ];
  final StreamController<NetworkStatusUpdate> _networks =
      StreamController<NetworkStatusUpdate>.broadcast();

  @override
  String? get selectedReaderId => 'reader_0';

  @override
  int? get networkSlotIndex => 1;

  @override
  Stream<NetworkStatusUpdate> get networkUpdates => _networks.stream;

  bool hangReader = false;

  @override
  Future<void> refreshNetworkStatus() async {}

  @override
  Future<List<RemoteProfileEntry>> listProfiles() async {
    if (hangReader) return Completer<List<RemoteProfileEntry>>().future;
    return _entries;
  }

  @override
  Future<void> enableProfile(String iccid) async {
    profilesEnabled = iccid;
  }

  String? profilesEnabled;

  @override
  Future<String> downloadProfile(
    String activationCode, {
    String? confirmationCode,
    void Function(String message)? onStatus,
  }) async => '';

  @override
  Future<void> deleteProfile(String iccid) async {}

  @override
  Future<void> purgeSwitchNotifications() async {}

  @override
  Future<void> renameProfile(String iccid, String nickname) async {}

  @override
  Future<RemoteCardResourceInfo> getCardResourceInfo() async {
    if (hangReader) return Completer<RemoteCardResourceInfo>().future;
    return const RemoteCardResourceInfo(eid: '89049032005008882600033148712345');
  }

  @override
  Future<List<RemoteReaderEntry>> listReaders() async {
    if (hangReader) return Completer<List<RemoteReaderEntry>>().future;
    return const [
      RemoteReaderEntry(id: 'reader_0', name: 'SIM2', selected: true),
    ];
  }

  @override
  Future<RemoteReaderEntry> selectReader(String selector) async =>
      const RemoteReaderEntry(id: 'reader_0', name: 'SIM2', selected: true);
  @override
  Future<bool> accelerateNetworkSearch() async => true;
  @override
  Future<VowifiStatus?> vowifiStatus() async => null;
  @override
  Future<VowifiStatus?> setVowifiEnabled(bool enabled) async => null;
  @override
  Future<VowifiStatus?> setVowifiMode(VowifiCallingMode mode) async => null;
  @override
  Future<VowifiStatus?> setVowifiRoamingEnabled(bool enabled) async => null;
  @override
  Future<bool> reloadVowifi() async => false;
}

class _Relay extends SmsRelayService {
  _Relay() {
    historyEntries = [
      SmsHistoryEntry(
        id: 'newest',
        sender: 'AuthBank',
        body: 'Your verification code is 194820.',
        otp: '194820',
        slotIndex: 1,
        carrierName: 'Elisa',
        receivedAtMillis: DateTime.now().millisecondsSinceEpoch,
        mode: SmsRelayMode.telegram,
        delivered: true,
        errorCode: null,
      ),
      SmsHistoryEntry(
        id: 'older',
        sender: 'ServiceAlert',
        body: 'No numeric code here.',
        otp: null,
        slotIndex: 1,
        carrierName: 'Elisa',
        receivedAtMillis: DateTime.now().millisecondsSinceEpoch - 60000,
        mode: SmsRelayMode.telegram,
        delivered: false,
        errorCode: 'network_error',
      ),
    ];
  }

  late List<SmsHistoryEntry> historyEntries;
  String? lastRetriedId;
  int relayTestCalls = 0;

  bool barkEnabled = false;
  String barkServerUrl = 'https://api.day.app';
  bool barkKeyConfigured = false;
  String barkGroup = 'eSIM-Matrix';
  bool barkPushSms = true;
  bool barkPushCalls = true;
  bool barkPushSwitch = true;
  bool barkPushBattery = true;
  int barkTestCalls = 0;

  @override
  Future<RemoteGatewayConfiguration> loadGatewayConfiguration() async {
    return RemoteGatewayConfiguration(
      enabled: true,
      apiToken: _token,
      telegramToken: null,
      telegramChatId: null,
      barkEnabled: barkEnabled,
      barkServerUrl: barkServerUrl,
      barkKeyConfigured: barkKeyConfigured,
      barkGroup: barkGroup,
      barkPushSms: barkPushSms,
      barkPushCalls: barkPushCalls,
      barkPushSwitch: barkPushSwitch,
      barkPushBattery: barkPushBattery,
      canScheduleExactAlarms: false,
    );
  }

  @override
  Future<void> startGateway() async {}

  @override
  Future<void> stopGateway() async {}

  @override
  Future<void> scheduleGatewayRevert(DateTime deadline) async {}

  @override
  Future<void> cancelGatewayRevert() async {}

  @override
  Future<DeviceHealthStatus> getDeviceHealth() async => const DeviceHealthStatus(
    batteryPercent: 96,
    charging: true,
    powerSource: 'AC',
    temperatureCelsius: 31.2,
    networkType: 'Wi-Fi',
  );

  @override
  Future<List<SmsHistoryEntry>> loadHistory() async =>
      List<SmsHistoryEntry>.unmodifiable(historyEntries);

  @override
  Future<void> deleteHistoryItem(String id) async {
    historyEntries.removeWhere((e) => e.id == id);
  }

  @override
  Future<void> clearHistory() async {
    historyEntries.clear();
  }

  @override
  Future<void> testTelegram() async {
    relayTestCalls++;
  }

  @override
  Future<void> testWebhook() async {
    relayTestCalls++;
  }

  @override
  Future<void> testCfWorker() async {
    relayTestCalls++;
  }

  @override
  Future<SmsRelayConfiguration> loadConfiguration() async =>
      SmsRelayConfiguration(
        mode: SmsRelayMode.cfWorker,
        enabled: true,
        endpoint: 'https://nexus-relay.example.workers.dev',
        telegramChatId: null,
        cfChannelId: 'ch_7a4c947e0aa1',
        tokenConfigured: true,
        webhookTokenConfigured: false,
        telegramTokenConfigured: false,
        cfTokenConfigured: true,
        lastDeliveryAtMillis: null,
        lastDeliveryError: null,
        barkEnabled: barkEnabled,
        barkServerUrl: barkServerUrl,
        barkKeyConfigured: barkKeyConfigured,
        barkGroup: barkGroup,
        barkPushSms: barkPushSms,
        barkPushCalls: barkPushCalls,
        barkPushSwitch: barkPushSwitch,
        barkPushBattery: barkPushBattery,
      );

  @override
  Future<void> saveBarkConfiguration({
    required bool enabled,
    String? serverUrl,
    String? deviceKey,
    String? fullUrl,
    String? group,
    bool pushSms = true,
    bool pushCalls = true,
    bool pushSwitch = true,
    bool pushBattery = true,
  }) async {
    barkEnabled = enabled;
    if (fullUrl != null && fullUrl.isNotEmpty) {
      final uri = Uri.parse(fullUrl);
      final segs = uri.pathSegments.where((s) => s.isNotEmpty).toList();
      final prefix = segs.length > 1 ? '/${segs.sublist(0, segs.length - 1).join('/')}' : '';
      barkServerUrl = '${uri.scheme}://${uri.authority}$prefix';
      barkKeyConfigured = true;
    } else {
      if (serverUrl != null && serverUrl.isNotEmpty) {
        barkServerUrl = serverUrl;
      }
      if (deviceKey != null && deviceKey.isNotEmpty) {
        barkKeyConfigured = true;
      }
    }
    if (group != null && group.isNotEmpty) {
      barkGroup = group;
    }
    barkPushSms = pushSms;
    barkPushCalls = pushCalls;
    barkPushSwitch = pushSwitch;
    barkPushBattery = pushBattery;
  }

  @override
  Future<void> testBark() async {
    barkTestCalls++;
  }

  @override
  Future<void> clearBarkConfiguration() async {
    barkEnabled = false;
    barkServerUrl = 'https://api.day.app';
    barkKeyConfigured = false;
    barkGroup = 'eSIM-Matrix';
  }

  @override
  Future<int> retryFailedHistory({String? id}) async {
    lastRetriedId = id;
    return 1;
  }
}

class _FakeUpdateService extends UpdateService {
  static const _tplHash =
      'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';

  UpdateInfo? nextUpdate = UpdateInfo(
    version: '1.4.9',
    build: 153,
    url: 'https://github.com/ceozero/eSIM-Matrix/releases/tag/v1.4.9%2B153',
    downloadUrl:
        'https://github.com/ceozero/eSIM-Matrix/releases/download/v1.4.9%2B153/app.apk',
    magiskZipUrl:
        'https://github.com/ceozero/eSIM-Matrix/releases/download/v1.4.9%2B153/module.zip',
    magiskTemplateSha256: _tplHash,
    changelog: 'Fixes and improvements',
  );

  @override
  Future<({String version, int build})> getCurrentVersionInfo() async =>
      (version: '1.4.8', build: 152);

  @override
  Future<UpdateInfo?> checkForUpdates() async => nextUpdate;
}

class _FakeAppUpdater extends AppUpdaterService {
  _FakeAppUpdater() : super(isAndroidOverride: true);

  String? lastMode;
  int rebootCalls = 0;
  AppUpdateCapabilities? capabilitiesOverride;
  AppUpdateJobState currentState = const AppUpdateJobState();

  @override
  Future<AppUpdateCapabilities> getCapabilities() async =>
      capabilitiesOverride ??
      const AppUpdateCapabilities(
        supported: true,
        packageName: 'io.github.hg552.esimmatrix.privileged',
        versionName: '1.4.8',
        versionCode: 152,
        canRequestPackageInstalls: true,
        canPrivilegedInstall: true,
        hasRoot: true,
        rootManager: 'magisk',
        canInstallMagiskModule: true,
        isSystemApp: true,
        installedModuleVersion: 'v1.4.8',
        installedModuleVersionCode: 152,
        installedModuleUpdateJson:
            'https://github.com/ceozero/eSIM-Matrix/releases/latest/download/magisk_update.json',
        installedModuleTemplateSha256: _FakeUpdateService._tplHash,
      );

  @override
  Future<AppUpdateJobState> getState() async => currentState;

  @override
  Future<AppUpdateJobState> startUpdate({
    required UpdateInfo update,
    String mode = 'auto',
    bool relaunchActivity = false,
  }) async {
    lastMode = mode;
    currentState = AppUpdateJobState(
      phase: 'downloading',
      mode: mode,
      progress: 0.25,
      message: '正在下载…',
      targetVersion: update.version,
      targetBuild: update.build,
    );
    return currentState;
  }

  @override
  Future<bool> rebootDevice() async {
    rebootCalls++;
    return true;
  }
}
