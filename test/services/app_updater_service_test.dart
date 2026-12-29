import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nlpa2/services/app_updater_service.dart';
import 'package:nlpa2/services/update_feed.dart';
import 'package:nlpa2/services/update_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const cert = 'C47350C7BA682B34A3E584A0D58463EA42B1AD73';
  const hashA =
      'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
  const hashB =
      'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';

  UpdateInfo sampleUpdate({String? templateSha256 = hashA}) => UpdateInfo(
    version: '1.4.9',
    build: 153,
    url: 'https://github.com/ceozero/eSIM-Matrix/releases/tag/v1.4.9%2B153',
    downloadUrl:
        'https://github.com/ceozero/eSIM-Matrix/releases/download/v1.4.9%2B153/app.apk',
    magiskZipUrl:
        'https://github.com/ceozero/eSIM-Matrix/releases/download/v1.4.9%2B153/module.zip',
    apkSha256: hashA,
    apkSize: 62794901,
    magiskZipSha256: hashB,
    magiskZipSize: 33260921,
    magiskTemplateSha256: templateSha256,
    changelog: 'Test release',
  );

  group('evaluateMagiskModuleSync', () {
    test('returns upToDate when installed template digest matches feed', () {
      const caps = AppUpdateCapabilities(
        supported: true,
        hasRoot: true,
        canInstallMagiskModule: true,
        isSystemApp: true,
        installedModuleVersionCode: 152,
        installedModuleUpdateJson:
            'https://github.com/ceozero/eSIM-Matrix/releases/latest/download/magisk_update.json',
        installedModuleTemplateSha256: hashA,
      );
      expect(
        evaluateMagiskModuleSync(capabilities: caps, update: sampleUpdate()),
        MagiskModuleSyncStatus.upToDate,
      );
    });

    test('returns templateChanged when magisk_template hash differs', () {
      const caps = AppUpdateCapabilities(
        supported: true,
        hasRoot: true,
        canInstallMagiskModule: true,
        isSystemApp: true,
        installedModuleVersionCode: 152,
        installedModuleTemplateSha256: hashA,
      );
      expect(
        evaluateMagiskModuleSync(
          capabilities: caps,
          update: sampleUpdate(templateSha256: hashB),
        ),
        MagiskModuleSyncStatus.templateChanged,
      );
    });

    test('returns legacyModule when existing module lacks updateJson and hash', () {
      const caps = AppUpdateCapabilities(
        supported: true,
        hasRoot: true,
        canInstallMagiskModule: true,
        isSystemApp: true,
        installedModuleVersionCode: 151,
      );
      expect(
        evaluateMagiskModuleSync(capabilities: caps, update: sampleUpdate()),
        MagiskModuleSyncStatus.legacyModule,
      );
    });

    test('returns notApplicable without root', () {
      const caps = AppUpdateCapabilities(supported: true, hasRoot: false);
      expect(
        evaluateMagiskModuleSync(capabilities: caps, update: sampleUpdate()),
        MagiskModuleSyncStatus.notApplicable,
      );
    });
  });

  group('privileged feed compatibility', () {
    test('UpdateFeed.selectAndroid selects community-rooted release with metadata', () {
      final selected = UpdateFeed.selectAndroid(
        {
          'community-rooted': [
            {
              'version': '1.4.9',
              'build': 153,
              'url':
                  'https://github.com/ceozero/eSIM-Matrix/releases/tag/v1.4.9%2B153',
              'download_url':
                  'https://github.com/ceozero/eSIM-Matrix/releases/download/v1.4.9%2B153/app.apk',
              'magisk_zip_url':
                  'https://github.com/ceozero/eSIM-Matrix/releases/download/v1.4.9%2B153/module.zip',
              'magisk_template_sha256': hashA,
              'signatures': [cert],
            },
          ],
        },
        variant: 'community-rooted',
        signatures: const [cert],
        currentBuild: 152,
      );
      expect(selected, isNotNull);
      expect(selected!['build'], 153);
      expect(selected['magisk_template_sha256'], hashA);
    });
  });

  group('AppUpdaterService MethodChannel bridge', () {
    const channel = MethodChannel('test.app_updater');
    final recordedCalls = <MethodCall>[];

    setUp(() {
      recordedCalls.clear();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        recordedCalls.add(call);
        return switch (call.method) {
          'getCapabilities' => <String, Object?>{
            'packageName': 'io.github.hg552.esimmatrix.privileged',
            'versionName': '1.4.8',
            'versionCode': 152,
            'canRequestPackageInstalls': true,
            'hasRoot': true,
            'rootManager': 'magisk',
            'canInstallMagiskModule': true,
            'isSystemApp': true,
            'isUpdatedSystemApp': false,
            'installedModuleVersion': 'v1.4.8',
            'installedModuleVersionCode': 152,
            'installedModuleTemplateSha256': hashA,
          },
          'startUpdate' => <String, Object?>{
            'phase': 'downloading',
            'mode': (call.arguments as Map)['mode'],
            'progress': 0.0,
            'targetVersion': '1.4.9',
            'targetBuild': 153,
          },
          'rebootDevice' => <String, Object?>{'rebooting': true},
          _ => null,
        };
      });
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    test('parses capabilities and dispatches APK vs Magisk URLs', () async {
      const updater = AppUpdaterService(
        channel: channel,
        isAndroidOverride: true,
      );
      final caps = await updater.getCapabilities();
      expect(caps.supported, isTrue);
      expect(caps.hasRoot, isTrue);
      expect(caps.rootManager, 'magisk');
      expect(caps.installedModuleVersionCode, 152);

      final update = sampleUpdate();
      final apkJob = await updater.startUpdate(
        update: update,
        mode: 'apk_root',
        relaunchActivity: true,
      );
      expect(apkJob.phase, 'downloading');
      expect(apkJob.mode, 'apk_root');
      final apkArgs = recordedCalls.last.arguments as Map;
      expect(apkArgs['url'], update.downloadUrl);
      expect(apkArgs['expectedSha256'], update.apkSha256);
      expect(apkArgs['relaunchActivity'], isTrue);

      final modJob = await updater.startUpdate(
        update: update,
        mode: 'magisk_module',
      );
      expect(modJob.mode, 'magisk_module');
      final modArgs = recordedCalls.last.arguments as Map;
      expect(modArgs['url'], update.magiskZipUrl);
      expect(modArgs['expectedSha256'], update.magiskZipSha256);

      expect(await updater.rebootDevice(), isTrue);
    });

    test('returns unsupported cleanly on non-Android hosts', () async {
      const updater = AppUpdaterService(
        channel: channel,
        isAndroidOverride: false,
      );
      final caps = await updater.getCapabilities();
      expect(caps.supported, isFalse);
      expect(await updater.rebootDevice(), isFalse);
    });
  });
}
