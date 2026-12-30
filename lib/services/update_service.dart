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
  final List<String> downloadUrls;
  final String? magiskZipUrl;
  final List<String> magiskZipUrls;
  final String? apkSha256;
  final int? apkSize;
  final String? magiskZipSha256;
  final int? magiskZipSize;
  final String? magiskTemplateSha256;
  final String? changelog;
  final String? source;

  UpdateInfo({
    required this.version,
    required this.build,
    required this.url,
    this.downloadUrl,
    this.downloadUrls = const <String>[],
    this.magiskZipUrl,
    this.magiskZipUrls = const <String>[],
    this.apkSha256,
    this.apkSize,
    this.magiskZipSha256,
    this.magiskZipSize,
    this.magiskTemplateSha256,
    this.changelog,
    this.source,
  });

  List<String> get effectiveDownloadUrls =>
      _mergeUrls(downloadUrls, downloadUrl);

  List<String> get effectiveMagiskZipUrls =>
      _mergeUrls(magiskZipUrls, magiskZipUrl);

  static List<String> _mergeUrls(List<String> list, String? single) {
    final result = <String>[];
    for (final item in list) {
      final trimmed = item.trim();
      if (trimmed.isNotEmpty && !result.contains(trimmed)) {
        result.add(trimmed);
      }
    }
    final fallback = single?.trim();
    if (fallback != null && fallback.isNotEmpty && !result.contains(fallback)) {
      result.add(fallback);
    }
    return result;
  }

  Map<String, Object?> toJson() {
    final dlUrls = effectiveDownloadUrls;
    final zipUrls = effectiveMagiskZipUrls;
    return {
      'version': version,
      'build': build,
      'url': url,
      'downloadUrl': ?downloadUrl,
      if (dlUrls.isNotEmpty) 'downloadUrls': dlUrls,
      'magiskZipUrl': ?magiskZipUrl,
      if (zipUrls.isNotEmpty) 'magiskZipUrls': zipUrls,
      'apkSha256': ?apkSha256,
      'apkSize': ?apkSize,
      'magiskZipSha256': ?magiskZipSha256,
      'magiskZipSize': ?magiskZipSize,
      'magiskTemplateSha256': ?magiskTemplateSha256,
      'changelog': ?changelog,
      'source': ?source,
    };
  }
}

class UpdateService {
  UpdateService({
    String? configUrlOverride,
    List<String>? configUrlsOverride,
    http.Client? httpClient,
    Duration? requestTimeout,
  }) : _configUrlOverride = configUrlOverride,
       _configUrlsOverride = configUrlsOverride,
       _httpClient = httpClient,
       _requestTimeout = requestTimeout ?? const Duration(seconds: 8);

  static final Logger _log = Logger('UpdateService');

  /// Standard multi-channel feed.
  static const String _defaultConfigUrl =
      'https://raw.githubusercontent.com/hg552/eSIM-Matrix/main/update_feed.json';

  /// Privileged Magisk/Rooted release feeds: prefer CNB (fast in mainland China)
  /// and automatically fall back to GitHub Releases if CNB is unreachable.
  static const String _defaultPrivilegedCnbConfigUrl =
      'https://cnb.cool/ceozero/eSIM-Matrix/-/releases/latest/download/privileged_update_feed.json';
  static const String _defaultPrivilegedGithubConfigUrl =
      'https://github.com/ceozero/eSIM-Matrix/releases/latest/download/privileged_update_feed.json';

  /// Set with `--dart-define=APP_UPDATE_FEED_URL=...` at build time.
  static const String _configuredConfigUrl = String.fromEnvironment(
    'APP_UPDATE_FEED_URL',
  );

  final String? _configUrlOverride;
  final List<String>? _configUrlsOverride;
  final http.Client? _httpClient;
  final Duration _requestTimeout;

  /// Ordered feed URLs this build tries (primary first, then fallbacks).
  static List<String> get configUrls {
    if (_configuredConfigUrl.isNotEmpty) return const [_configuredConfigUrl];
    if (kIsPrivileged) {
      return const [
        _defaultPrivilegedCnbConfigUrl,
        _defaultPrivilegedGithubConfigUrl,
      ];
    }
    return const [_defaultConfigUrl];
  }

  /// Primary feed URL this build reads first.
  static String get configUrl => configUrls.first;

  List<String> get effectiveConfigUrls {
    final listOverride = _configUrlsOverride;
    if (listOverride != null) {
      final clean = listOverride
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty)
          .toList(growable: false);
      if (clean.isNotEmpty) return clean;
    }
    final singleOverride = _configUrlOverride?.trim();
    if (singleOverride != null && singleOverride.isNotEmpty) {
      return <String>[singleOverride];
    }
    return configUrls;
  }

  String get effectiveConfigUrl => effectiveConfigUrls.first;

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
    final os = PlatformX.operatingSystem;

    // Update check only applies to Android, Windows and Linux
    if (os != 'android' && os != 'windows' && os != 'linux') {
      _log.info('Update check skipped for OS: $os');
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

    final urls = effectiveConfigUrls;
    for (var index = 0; index < urls.length; index++) {
      final feedUrl = urls[index];
      final hasFallback = index + 1 < urls.length;
      try {
        final uri = Uri.parse(feedUrl);
        final response = _httpClient != null
            ? await _httpClient.get(uri).timeout(_requestTimeout)
            : await http.get(uri).timeout(_requestTimeout);
        if (response.statusCode != 200) {
          _log.warning(
            'Failed to fetch update config from $feedUrl: HTTP ${response.statusCode}'
            '${hasFallback ? '; falling back to next mirror' : ''}',
          );
          continue;
        }

        final config = jsonDecode(response.body);
        if (config is! Map) {
          _log.warning('Update feed root from $feedUrl is not a JSON object');
          continue;
        }

        var selectedPlatformKey = platformKey;
        if (!config.containsKey(selectedPlatformKey)) {
          if (os == 'android' &&
              selectedPlatformKey != 'android' &&
              config.containsKey('android')) {
            selectedPlatformKey = 'android';
          } else {
            _log.info(
              'No update config for platform $selectedPlatformKey in $feedUrl',
            );
            continue;
          }
        }

        final osConfig = config[selectedPlatformKey];
        final sourceLabel = _sourceLabelForUrl(feedUrl);
        if (os == 'android') {
          return await _checkAndroidUpdate(osConfig, source: sourceLabel);
        } else {
          return await _checkGenericUpdate(osConfig, source: sourceLabel);
        }
      } catch (e) {
        _log.warning(
          'Error checking updates from $feedUrl: $e'
          '${hasFallback ? '; falling back to next mirror' : ''}',
        );
      }
    }
    return null;
  }

  static String _sourceLabelForUrl(String url) {
    final host = Uri.tryParse(url)?.host.toLowerCase() ?? '';
    if (host == 'cnb.cool' || host.endsWith('.cnb.cool')) return 'cnb';
    if (host == 'github.com' ||
        host.endsWith('.github.com') ||
        host.endsWith('.githubusercontent.com')) {
      return 'github';
    }
    return host.isEmpty ? 'custom' : host;
  }

  Future<UpdateInfo?> _checkAndroidUpdate(
    dynamic osConfig, {
    String? source,
  }) async {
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
    return selected == null ? null : _mapToUpdateInfo(selected, source: source);
  }

  Future<UpdateInfo?> _checkGenericUpdate(
    dynamic osConfig, {
    String? source,
  }) async {
    if (osConfig is! Map) return null;
    final selected = UpdateFeed.selectDesktop(
      osConfig,
      variant: AppSettings().variant,
      currentBuild: await _getCurrentBuild(),
    );
    return selected == null ? null : _mapToUpdateInfo(selected, source: source);
  }

  UpdateInfo _mapToUpdateInfo(Map<String, dynamic> data, {String? source}) {
    String? nonEmptyString(Object? value) {
      if (value is! String) return null;
      final trimmed = value.trim();
      return trimmed.isEmpty ? null : trimmed;
    }

    List<String> stringList(Object? value) {
      if (value is! List) return const <String>[];
      final out = <String>[];
      for (final item in value) {
        final s = nonEmptyString(item);
        if (s != null && !out.contains(s)) out.add(s);
      }
      return out;
    }

    int? positiveInt(Object? value) {
      if (value is int && value > 0) return value;
      if (value is num && value > 0) return value.toInt();
      return null;
    }

    final singleDownload = nonEmptyString(data['download_url']);
    final dlUrls = UpdateInfo._mergeUrls(
      stringList(data['download_urls']),
      singleDownload,
    );
    final singleZip = nonEmptyString(data['magisk_zip_url']);
    final zipUrls = UpdateInfo._mergeUrls(
      stringList(data['magisk_zip_urls']),
      singleZip,
    );

    return UpdateInfo(
      version: nonEmptyString(data['version']) ?? 'Unknown',
      build: data['build'] is num ? (data['build'] as num).toInt() : 0,
      url: nonEmptyString(data['url']) ?? '',
      downloadUrl: dlUrls.isNotEmpty ? dlUrls.first : singleDownload,
      downloadUrls: dlUrls,
      magiskZipUrl: zipUrls.isNotEmpty ? zipUrls.first : singleZip,
      magiskZipUrls: zipUrls,
      apkSha256: nonEmptyString(data['apk_sha256']),
      apkSize: positiveInt(data['apk_size']),
      magiskZipSha256: nonEmptyString(data['magisk_zip_sha256']),
      magiskZipSize: positiveInt(data['magisk_zip_size']),
      magiskTemplateSha256: nonEmptyString(data['magisk_template_sha256']),
      changelog: nonEmptyString(data['changelog']),
      source: source,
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
