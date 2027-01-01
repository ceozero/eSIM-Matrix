import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nlpa2/l10n/app_localizations.dart';
import 'package:nlpa2/pages/sms_relay_page.dart';
import 'package:nlpa2/services/network_status_service.dart';
import 'package:nlpa2/services/remote_gateway_service.dart';
import 'package:nlpa2/services/remote_profile_controller.dart';
import 'package:nlpa2/services/sms_relay_service.dart';
import 'package:nlpa2/services/vowifi_platform_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _StubRemoteProfileControl implements RemoteProfileControl {
  final StreamController<NetworkStatusUpdate> _networkController =
      StreamController<NetworkStatusUpdate>.broadcast();

  @override
  String? get selectedReaderId => 'reader_0';

  @override
  int? get networkSlotIndex => 0;

  @override
  Stream<NetworkStatusUpdate> get networkUpdates => _networkController.stream;

  @override
  Future<void> refreshNetworkStatus() async {}

  @override
  Future<List<RemoteProfileEntry>> listProfiles() async =>
      const <RemoteProfileEntry>[];

  @override
  Future<void> enableProfile(String iccid) async {}

  @override
  Future<String> downloadProfile(
    String activationCode, {
    String? confirmationCode,
    void Function(String message)? onStatus,
  }) async => '89012600000000009999';

  @override
  Future<void> deleteProfile(String iccid) async {}

  @override
  Future<void> purgeSwitchNotifications() async {}

  @override
  Future<RemoteCardResourceInfo> getCardResourceInfo() async =>
      const RemoteCardResourceInfo();

  @override
  Future<void> renameProfile(String iccid, String nickname) async {}

  @override
  Future<List<RemoteReaderEntry>> listReaders() async =>
      const <RemoteReaderEntry>[];

  @override
  Future<RemoteReaderEntry> selectReader(String selector) async =>
      const RemoteReaderEntry(id: 'reader_0', name: 'SIM 1', selected: true);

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
  Future<bool> reloadVowifi() async => true;

  void dispose() {
    _networkController.close();
  }
}

class _FakeGatewayService extends RemoteGatewayService {
  _FakeGatewayService(this._stubProfiles) : super(profiles: _stubProfiles);

  final _StubRemoteProfileControl _stubProfiles;

  String? defaultProfileName = 'Club Sim 香港';
  final List<Map<String, Object?>> fakeProfiles = <Map<String, Object?>>[
    {
      'iccid': '89852000000000005388',
      'alias': 'Club Sim 香港',
      'iccidSuffix': '5388',
      'enabled': true,
      'isDefault': true,
    },
    {
      'iccid': '89440000000000004344',
      'alias': 'VOXI-Vodafone UK eSIM',
      'iccidSuffix': '4344',
      'enabled': false,
      'isDefault': false,
    },
  ];

  @override
  bool get isRunning => true;

  @override
  String? get apiUrl => 'http://192.168.1.105:8787/';

  @override
  Future<void> resumeIfEnabled() async {}

  @override
  Future<void> stop() async {}

  @override
  Future<Map<String, Object?>> status() async => <String, Object?>{
    'running': true,
    'defaultProfile': defaultProfileName,
  };

  @override
  Future<List<Map<String, Object?>>> listProfiles() async =>
      List<Map<String, Object?>>.from(fakeProfiles);

  @override
  Future<Map<String, Object?>> setDefaultProfile() async => <String, Object?>{
    'defaultProfile': defaultProfileName,
  };

  @override
  Future<Map<String, Object?>> switchProfile(
    String selector, {
    Duration? duration,
  }) async => <String, Object?>{'switched': true};

  @override
  Future<Map<String, Object?>> downloadProfile(
    String activationCode, {
    String? confirmationCode,
    void Function(String message)? onStatus,
  }) async => <String, Object?>{'iccid': '89012600000000009999'};

  void dispose() {
    _stubProfiles.dispose();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const smsChannel = MethodChannel('ee.nekoko.sms_relay');
  final List<MethodCall> calls = <MethodCall>[];

  late Map<String, Object?> configState;
  late List<Map<String, Object?>> historyState;
  late _FakeGatewayService gateway;

  void setupMockChannel() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(smsChannel, (call) async {
          calls.add(call);
          switch (call.method) {
            case 'isAvailable':
              return true;
            case 'hasPermission':
            case 'hasCallPermission':
            case 'hasSendSmsPermission':
              return true;
            case 'loadConfiguration':
              return configState;
            case 'loadGatewayConfiguration':
              return <String, Object?>{
                'enabled': true,
                'apiToken': 'secret-gateway-token-9f8e',
                'telegramToken': null,
                'telegramChatId': null,
                'canScheduleExactAlarms': true,
              };
            case 'loadHistory':
              return historyState;
            case 'saveConfiguration':
              final args = Map<Object?, Object?>.from(call.arguments as Map);
              configState = {
                ...configState,
                'mode': args['mode'],
                'enabled': args['enabled'],
                if (args['endpoint'] != null) 'endpoint': args['endpoint'],
                if (args['mode'] == SmsRelayMode.webhook &&
                    args['endpoint'] != null)
                  'webhookEndpoint': args['endpoint'],
                if (args['telegramChatId'] != null)
                  'telegramChatId': args['telegramChatId'],
                if (args['cfChannelId'] != null)
                  'cfChannelId': args['cfChannelId'],
              };
              return null;
            case 'saveBarkConfiguration':
              final args = Map<Object?, Object?>.from(call.arguments as Map);
              configState = {
                ...configState,
                'barkEnabled': args['enabled'],
                if (args['serverUrl'] != null)
                  'barkServerUrl': args['serverUrl'],
                if (args['group'] != null) 'barkGroup': args['group'],
                'barkKeyConfigured': true,
                'barkPushSms': args['pushSms'],
                'barkPushCalls': args['pushCalls'],
                'barkPushSwitch': args['pushSwitch'],
                'barkPushBattery': args['pushBattery'],
              };
              return null;
            case 'testWebhook':
            case 'testBark':
            case 'testTelegram':
            case 'testCfWorker':
              return true;
            case 'retryFailedHistory':
              return 1;
            case 'clearHistory':
              historyState = <Map<String, Object?>>[];
              return null;
            case 'deleteHistoryItem':
              final args = Map<Object?, Object?>.from(call.arguments as Map);
              historyState = historyState
                  .where((e) => e['id'] != args['id'])
                  .toList();
              return null;
            default:
              return null;
          }
        });
  }

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    calls.clear();
    configState = <String, Object?>{
      'mode': SmsRelayMode.webhook,
      'enabled': true,
      'endpoint': 'http://192.168.1.13:9787/webhook/xia',
      'webhookEndpoint': 'http://192.168.1.13:9787/webhook/xia',
      'telegramChatId': null,
      'cfChannelId': null,
      'tokenConfigured': true,
      'webhookTokenConfigured': true,
      'telegramTokenConfigured': false,
      'cfTokenConfigured': false,
      'lastDeliveryAtMillis': DateTime(2027, 1, 1, 15, 25).millisecondsSinceEpoch,
      'lastDeliveryError': null,
      'barkEnabled': true,
      'barkServerUrl': 'https://bark.pool.ren',
      'barkKeyConfigured': true,
      'barkGroup': 'eSIM-Matrix',
      'barkPushSms': true,
      'barkPushCalls': true,
      'barkPushSwitch': true,
      'barkPushBattery': true,
      'barkLastDeliveryAtMillis':
          DateTime(2027, 1, 1, 15, 26).millisecondsSinceEpoch,
      'barkLastDeliveryError': null,
      'gatewayAvailable': true,
      'hasSmsPermission': true,
      'hasSendSmsPermission': true,
      'hasCallPermission': true,
    };
    historyState = <Map<String, Object?>>[
      {
        'id': 'msg-1',
        'sender': 'ClubSim',
        'body': 'Your verification code is 482910. Valid for 5 minutes.',
        'otp': '482910',
        'slotIndex': 0,
        'carrierName': 'Club Sim 香港',
        'receivedAtMillis': DateTime(2027, 1, 1, 15, 25).millisecondsSinceEpoch,
        'mode': SmsRelayMode.webhook,
        'delivered': true,
        'errorCode': null,
      },
      {
        'id': 'msg-2',
        'sender': 'BankAlert',
        'body': 'Payment alert: USD 12.00',
        'otp': null,
        'slotIndex': 1,
        'carrierName': 'VOXI UK',
        'receivedAtMillis': DateTime(2027, 1, 1, 14, 10).millisecondsSinceEpoch,
        'mode': SmsRelayMode.bark,
        'delivered': false,
        'errorCode': 'timeout',
      },
    ];
    setupMockChannel();
    gateway = _FakeGatewayService(_StubRemoteProfileControl());
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(smsChannel, null);
    gateway.dispose();
  });

  ThemeData buildAppLikeDarkTheme() {
    final base = ThemeData.dark(useMaterial3: true);
    return base.copyWith(
      // Mirror AppTheme's roomy global padding so the test asserts that
      // SmsRelayPage's scoped compact theme keeps buttons/inputs crisp.
      inputDecorationTheme: const InputDecorationTheme(
        filled: true,
        contentPadding: EdgeInsets.all(20),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 24),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 24),
        ),
      ),
    );
  }

  Future<void> pumpNarrowPage(WidgetTester tester) async {
    // Mi 9 SE logical width is 360dp (1080x2400 @ 3.0x).
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('zh'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: buildAppLikeDarkTheme(),
        home: SmsRelayPage(gatewayService: gateway),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('renders compact channel overview on 360dp dark screen', (
    tester,
  ) async {
    await pumpNarrowPage(tester);

    expect(find.textContaining('Webhook + Bark 运行中'), findsOneWidget);
    expect(find.text('转发通道'), findsOneWidget);
    expect(find.text('记录 (2)'), findsOneWidget);
    expect(find.text('网关设置'), findsOneWidget);

    expect(find.text('HTTPS Webhook'), findsOneWidget);
    expect(find.text('Bark 推送'), findsOneWidget);
    expect(find.text('192.168.1.13:9787/webhook/xia'), findsOneWidget);
    expect(find.text('bark.pool.ren · eSIM-Matrix'), findsOneWidget);

    expect(find.byKey(const Key('bark_full_url_field')), findsNothing);

    await tester.tap(find.byKey(const Key('sms_relay_privacy_button')));
    await tester.pumpAndSettle();
    expect(find.text('隐私与数据说明'), findsOneWidget);
    await tester.tap(find.text('我知道了'));
    await tester.pumpAndSettle();
  });

  testWidgets('edits Bark via modal sheet with mutually exclusive input modes', (
    tester,
  ) async {
    await pumpNarrowPage(tester);

    final barkEdit = find.byKey(const Key('bark_edit_button'));
    await tester.ensureVisible(barkEdit);
    await tester.pumpAndSettle();
    await tester.tap(barkEdit);
    await tester.pumpAndSettle();

    expect(find.text('配置 Bark 推送'), findsOneWidget);
    expect(find.byKey(const Key('bark_server_url_field')), findsOneWidget);
    expect(find.byKey(const Key('bark_full_url_field')), findsNothing);

    final saveButtonSize = tester.getSize(
      find.byKey(const Key('bark_sheet_save_button')),
    );
    expect(saveButtonSize.height, lessThanOrEqualTo(52));

    await tester.tap(find.text('完整链接导入'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('bark_full_url_field')), findsOneWidget);
    expect(find.byKey(const Key('bark_server_url_field')), findsNothing);

    await tester.tap(find.text('手动填写'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('bark_sheet_save_button')));
    await tester.pumpAndSettle();

    expect(calls.any((c) => c.method == 'saveBarkConfiguration'), isTrue);
  });

  testWidgets('edits primary channel in modal sheet and supports webhook test', (
    tester,
  ) async {
    await pumpNarrowPage(tester);

    await tester.tap(find.byKey(const Key('primary_test_button')));
    await tester.pumpAndSettle();
    expect(calls.any((c) => c.method == 'testWebhook'), isTrue);

    await tester.tap(find.byKey(const Key('primary_edit_button')));
    await tester.pumpAndSettle();
    expect(find.text('配置主转发通道'), findsOneWidget);
    expect(find.byKey(const Key('webhook_endpoint_field')), findsOneWidget);

    await tester.tap(find.text('CF 隧道'));
    await tester.pumpAndSettle();
    expect(find.text('专属接码看板链接'), findsOneWidget);

    await tester.tap(find.text('Webhook'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('primary_sheet_save_button')));
    await tester.pumpAndSettle();

    expect(calls.any((c) => c.method == 'saveConfiguration'), isTrue);
  });

  testWidgets('shows OTP highlight and failed filter in history tab', (
    tester,
  ) async {
    await pumpNarrowPage(tester);

    await tester.tap(find.text('记录 (2)'));
    await tester.pumpAndSettle();

    expect(find.text('ClubSim'), findsOneWidget);
    expect(find.text('482910'), findsOneWidget);
    expect(find.text('BankAlert'), findsOneWidget);

    await tester.tap(find.text('失败 (1)'));
    await tester.pumpAndSettle();
    expect(find.text('ClubSim'), findsNothing);
    expect(find.text('BankAlert'), findsOneWidget);
    expect(find.text('补发失败'), findsOneWidget);
  });

  testWidgets('renders streamlined gateway tab with sheet-based tools', (
    tester,
  ) async {
    await pumpNarrowPage(tester);

    await tester.tap(find.text('网关设置'));
    await tester.pumpAndSettle();

    expect(find.text('远程控制网关'), findsOneWidget);
    expect(find.text('http://192.168.1.105:8787/'), findsOneWidget);
    expect(find.text('••••••9f8e'), findsOneWidget);
    expect(find.text('Club Sim 香港'), findsOneWidget);
    expect(find.text('切卡自动化'), findsOneWidget);
    expect(find.text('快捷远程工具'), findsOneWidget);

    expect(find.text('一键下载 Speedtest 公开测试 eSIM'), findsNothing);
    expect(find.text('/list'), findsNothing);

    final tgTile = find.byKey(const Key('gateway_telegram_commands_tile'));
    await tester.ensureVisible(tgTile);
    await tester.pumpAndSettle();
    await tester.tap(tgTile);
    await tester.pumpAndSettle();
    expect(find.text('Telegram 远程指令速查'), findsNWidgets(2));
    expect(find.text('/list'), findsOneWidget);
    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();

    final changeDefault = find.byKey(const Key('gateway_change_default_button'));
    await tester.ensureVisible(changeDefault);
    await tester.pumpAndSettle();
    await tester.tap(changeDefault);
    await tester.pumpAndSettle();
    expect(find.text('VOXI-Vodafone UK eSIM'), findsOneWidget);
    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();

    final quickDownload = find.byKey(const Key('gateway_quick_download_tile'));
    await tester.ensureVisible(quickDownload);
    await tester.pumpAndSettle();
    await tester.tap(quickDownload);
    await tester.pumpAndSettle();
    expect(find.text('快捷下卡 (Download eSIM)'), findsOneWidget);
    expect(find.text('立即下载安装 eSIM'), findsOneWidget);
  });
}
