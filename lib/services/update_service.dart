import 'dart:convert';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';
import '../config.dart';
import '../settings/app_settings.dart';
import '../utils/platform_adapter.dart';
import 'package:logging/logging.dart';
import 'update_feed.dart';

class UpdateInfo {
  final String version;
  final int build;
  final String url;
  final String? downloadUrl;
  final String? magiskZipUrl;
  final String? apkSha256;
  final int? apkSize;
  final String? magiskZipSha256;
  final int? magiskZipSize;
  final String? magiskTemplateSha256;
  final String? changelog;

  UpdateInfo({
    required this.version,
    required this.build,
    required this.url,
    this.downloadUrl,
    this.magiskZipUrl,
    this.apkSha256,
    this.apkSize,
    this.magiskZipSha256,
    this.magiskZipSize,
    this.magiskTemplateSha256,
    this.changelog,
  });

  Map<String, Object?> toJson() => {
    'version': version,
    'build': build,
    'url': url,
    'downloadUrl': ?downloadUrl,
    'magiskZipUrl': ?magiskZipUrl,
    'apkSha256': ?apkSha256,
    'apkSize': ?apkSize,
    'magiskZipSha256': ?magiskZipSha256,
    'magiskZipSize': ?magiskZipSize,
    'magiskTemplateSha256': ?magiskTemplateSha256,
    'changelog': ?changelog,
  };
}

class UpdateService {
  UpdateService({
    String? configUrlOverride,
    http.Client? httpClient,
  }) : _configUrlOverride = configUrlOverride,
       _httpClient = httpClient;

  static final Logger _log = Logger('UpdateService');

  /// Standard multi-channel feed.
  static const String _defaultConfigUrl =
      'https://raw.githubusercontent.com/hg552/eSIM-Matrix/main/update_feed.json';

  /// Privileged Magisk/Rooted release feed published directly on GitHub Releases
  /// (`releases/latest/download/...` avoids the 60 req/hr GitHub REST API cap).
  static const String _defaultPrivilegedConfigUrl =
      'https://github.com/ceozero/eSIM-Matrix/releases/latest/download/privileged_update_feed.json';

  /// Set with `--dart-define=APP_UPDATE_FEED_URL=...` at build time.
  static const String _configuredConfigUrl = String.fromEnvironment(
    'APP_UPDATE_FEED_URL',
  );

  final String? _configUrlOverride;
  final http.Client? _httpClient;

  /// The feed this build reads.
  static String get configUrl {
    if (_configuredConfigUrl.isNotEmpty) return _configuredConfigUrl;
    if (kIsPrivileged) return _defaultPrivilegedConfigUrl;
    return _defaultConfigUrl;
  }

  String get effectiveConfigUrl {
    final override = _configUrlOverride;
    if (override != null && override.isNotEmpty) return override;
    return configUrl;
  }

  static const _certChannel = MethodChannel('ee.nekoko.certificate_plugin');

  Future<({String version, int build})> getCurrentVersionInfo() async {
    final settings = AppSettings();
    final fallbackBuild = int.tryParse(settings.buildNumber) ?? 0;
    try {
      final packageInfo = await PackageInfo.fromPlatform();
      final pkgBuild = int.tryParse(packageInfo.buildNumber);
      final pkgVersion = packageInfo.version.trim();
      return (
        version: pkgVersion.isNotEmpty ? pkgVersion : settings.version,
        build: (pkgBuild != null && pkgBuild > 0) ? pkgBuild : fallbackBuild,
      );
    } catch (_) {
      return (version: settings.version, build: fallbackBuild);
    }
  }

  Future<UpdateInfo?> checkForUpdates() async {
    try {
      final os = PlatformX.operatingSystem;

      // Update check only applies to Android, Windows and Linux
      if (os != 'android' && os != 'windows' && os != 'linux') {
        _log.info('Update check skipped for OS: $os');
        return null;
      }

      final uri = Uri.parse(effectiveConfigUrl);
      final response = _httpClient != null
          ? await _httpClient.get(uri)
          : await http.get(uri);
      if (response.statusCode != 200) {
        _log.warning('Failed to fetch update config: ${response.statusCode}');
        return null;
      }

      final config = jsonDecode(response.body);
      if (config is! Map) {
        _log.warning('Update feed root is not a JSON object');
        return null;
      }

      String platformKey = os;
      if (os == 'android') {
        final abis = await _getAndroidSupportedAbis();
        if (abis.isNotEmpty) {
          final firstAbi = abis.first.toLowerCase();
          if (firstAbi == 'armeabi-v7a' || firstAbi == 'armeabi') {
            platformKey = 'android-armeabi-v7a';
          }
        }
      }

      if (!config.containsKey(platformKey)) {
        if (os == 'android' &&
            platformKey != 'android' &&
            config.containsKey('android')) {
          platformKey = 'android';
        } else {
          _log.info('No update config for current platform: $platformKey');
          return null;
        }
      }

      final osConfig = config[platformKey];

      if (os == 'android') {
        return await _checkAndroidUpdate(osConfig);
      } else {
        return await _checkGenericUpdate(osConfig);
      }
    } catch (e) {
      _log.warning('Error checking for updates: $e');
      return null;
    }
  }

  Future<UpdateInfo?> _checkAndroidUpdate(dynamic osConfig) async {
    // A separate package may share feature flags without sharing APK updates.
    const channel = String.fromEnvironment('APP_UPDATE_CHANNEL');
    final variant = channel.isEmpty ? AppSettings().variant : channel;

    // Check if configuration exists for Android
    if (osConfig is! Map) {
      _log.info('Invalid update config format for Android');
      return null;
    }

    final selected = UpdateFeed.selectAndroid(
      osConfig,
      variant: variant,
      signatures: await _getAndroidSignatures(),
      currentBuild: await _getCurrentBuild(),
    );
    return selected == null ? null : _mapToUpdateInfo(selected);
  }

  Future<UpdateInfo?> _checkGenericUpdate(dynamic osConfig) async {
    if (osConfig is! Map) return null;
    final selected = UpdateFeed.selectDesktop(
      osConfig,
      variant: AppSettings().variant,
      currentBuild: await _getCurrentBuild(),
    );
    return selected == null ? null : _mapToUpdateInfo(selected);
  }

  UpdateInfo _mapToUpdateInfo(Map<String, dynamic> data) {
    String? nonEmptyString(Object? value) {
      if (value is! String) return null;
      final trimmed = value.trim();
      return trimmed.isEmpty ? null : trimmed;
    }

    int? positiveInt(Object? value) {
      if (value is int && value > 0) return value;
      if (value is num && value > 0) return value.toInt();
      return null;
    }

    return UpdateInfo(
      version: nonEmptyString(data['version']) ?? 'Unknown',
      build: data['build'] is num ? (data['build'] as num).toInt() : 0,
      url: nonEmptyString(data['url']) ?? '',
      downloadUrl: nonEmptyString(data['download_url']),
      magiskZipUrl: nonEmptyString(data['magisk_zip_url']),
      apkSha256: nonEmptyString(data['apk_sha256']),
      apkSize: positiveInt(data['apk_size']),
      magiskZipSha256: nonEmptyString(data['magisk_zip_sha256']),
      magiskZipSize: positiveInt(data['magisk_zip_size']),
      magiskTemplateSha256: nonEmptyString(data['magisk_template_sha256']),
      changelog: nonEmptyString(data['changelog']),
    );
  }

  Future<int> _getCurrentBuild() async {
    final settingsBuild = int.tryParse(AppSettings().buildNumber) ?? 0;

    try {
      final packageInfo = await PackageInfo.fromPlatform();
      final packageBuild = int.tryParse(packageInfo.buildNumber);
      if (packageBuild != null && packageBuild > 0) {
        if (settingsBuild > 0 && packageBuild != settingsBuild) {
          _log.info(
            'Package build $packageBuild differs from embedded build $settingsBuild; using package build for update comparison',
          );
        }
        return packageBuild;
      }
    } catch (e) {
      _log.warning('Failed to get package build number: $e');
    }

    return settingsBuild;
  }

  Future<List<String>> _getAndroidSignatures() async {
    try {
      final Map<dynamic, dynamic>? result = await _certChannel.invokeMethod(
        'getCertificateHashes',
      );
      final List<dynamic>? sha1List = result?['sha1'];
      if (sha1List != null) {
        return sha1List.map((e) => e.toString().toUpperCase()).toList();
      }
    } catch (e) {
      _log.warning('Failed to get Android signatures: $e');
    }
    return [];
  }

  Future<List<String>> _getAndroidSupportedAbis() async {
    try {
      final List<dynamic>? result = await _certChannel.invokeMethod('getAbi');
      if (result != null) {
        return result.map((e) => e.toString()).toList();
      }
    } catch (e) {
      _log.warning('Failed to get Android ABIs: $e');
    }
    return [];
  }
}
