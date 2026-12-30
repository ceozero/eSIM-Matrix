import 'package:flutter/services.dart';

import '../utils/platform_adapter.dart';
import 'update_service.dart';

enum MagiskModuleSyncStatus {
  /// Not a rooted systemless module installation (or no module URL in feed).
  notApplicable,

  /// Module template files (`service.sh`, permission XMLs, `customize.sh`) are
  /// unchanged, so an in-place APK overwrite preserves privileged status
  /// without flashing the Magisk zip or rebooting.
  upToDate,

  /// The installed Magisk module predates `updateJson` / `template_sha256`;
  /// flashing the module once enables native Magisk one-click updates going
  /// forward.
  legacyModule,

  /// `magisk_template/` changed between the installed module and the release;
  /// updating the Magisk module and rebooting is recommended.
  templateChanged,
}

class AppUpdateCapabilities {
  const AppUpdateCapabilities({
    required this.supported,
    this.packageName = '',
    this.versionName = '',
    this.versionCode = 0,
    this.canRequestPackageInstalls = false,
    this.canPrivilegedInstall = false,
    this.hasRoot = false,
    this.rootManager,
    this.canInstallMagiskModule = false,
    this.isSystemApp = false,
    this.isUpdatedSystemApp = false,
    this.installedModuleVersion,
    this.installedModuleVersionCode,
    this.installedModuleUpdateJson,
    this.installedModuleTemplateSha256,
  });

  const AppUpdateCapabilities.unsupported() : this(supported: false);

  final bool supported;
  final String packageName;
  final String versionName;
  final int versionCode;
  final bool canRequestPackageInstalls;
  final bool canPrivilegedInstall;
  final bool hasRoot;
  final String? rootManager;

  /// True when the app can overwrite-install APKs silently without user tap
  /// (either via `/system/priv-app` `INSTALL_PACKAGES` or via Root `su`).
  bool get canSilentInstall => canPrivilegedInstall || hasRoot;

  /// Best APK install mode for this device, preferring `INSTALL_PACKAGES`
  /// (requires no Root grant), then Root, then system installer UI.
  String get preferredApkMode => canPrivilegedInstall
      ? 'apk_privileged'
      : (hasRoot ? 'apk_root' : 'apk_system_installer');
  final bool canInstallMagiskModule;
  final bool isSystemApp;
  final bool isUpdatedSystemApp;
  final String? installedModuleVersion;
  final int? installedModuleVersionCode;
  final String? installedModuleUpdateJson;
  final String? installedModuleTemplateSha256;

  factory AppUpdateCapabilities.fromMap(Map<Object?, Object?> map) {
    String? strOrNull(Object? value) {
      if (value is! String) return null;
      final trimmed = value.trim();
      return trimmed.isEmpty ? null : trimmed;
    }

    int? intOrNull(Object? value) => value is num ? value.toInt() : null;

    return AppUpdateCapabilities(
      supported: true,
      packageName: strOrNull(map['packageName']) ?? '',
      versionName: strOrNull(map['versionName']) ?? '',
      versionCode: intOrNull(map['versionCode']) ?? 0,
      canRequestPackageInstalls: map['canRequestPackageInstalls'] == true,
      canPrivilegedInstall: map['canPrivilegedInstall'] == true,
      hasRoot: map['hasRoot'] == true,
      rootManager: strOrNull(map['rootManager']),
      canInstallMagiskModule: map['canInstallMagiskModule'] == true,
      isSystemApp: map['isSystemApp'] == true,
      isUpdatedSystemApp: map['isUpdatedSystemApp'] == true,
      installedModuleVersion: strOrNull(map['installedModuleVersion']),
      installedModuleVersionCode: intOrNull(map['installedModuleVersionCode']),
      installedModuleUpdateJson: strOrNull(map['installedModuleUpdateJson']),
      installedModuleTemplateSha256: strOrNull(
        map['installedModuleTemplateSha256'],
      ),
    );
  }

  Map<String, Object?> toJson() => {
    'supported': supported,
    'packageName': packageName,
    'versionName': versionName,
    'versionCode': versionCode,
    'canRequestPackageInstalls': canRequestPackageInstalls,
    'canPrivilegedInstall': canPrivilegedInstall,
    'canSilentInstall': canSilentInstall,
    'hasRoot': hasRoot,
    'rootManager': ?rootManager,
    'canInstallMagiskModule': canInstallMagiskModule,
    'isSystemApp': isSystemApp,
    'isUpdatedSystemApp': isUpdatedSystemApp,
    'installedModuleVersion': ?installedModuleVersion,
    'installedModuleVersionCode': ?installedModuleVersionCode,
    'installedModuleUpdateJson': ?installedModuleUpdateJson,
    'installedModuleTemplateSha256': ?installedModuleTemplateSha256,
  };
}

class AppUpdateJobState {
  const AppUpdateJobState({
    this.phase = 'idle',
    this.mode = '',
    this.progress = 0.0,
    this.downloadedBytes = 0,
    this.totalBytes = -1,
    this.message = '',
    this.error,
    this.targetVersion = '',
    this.targetBuild = 0,
    this.updatedAtMillis = 0,
  });

  final String phase;
  final String mode;
  final double progress;
  final int downloadedBytes;
  final int totalBytes;
  final String message;
  final String? error;
  final String targetVersion;
  final int targetBuild;
  final int updatedAtMillis;

  bool get isRunning =>
      phase == 'downloading' || phase == 'verifying' || phase == 'installing';

  bool get isRebootRequired => phase == 'reboot_required';

  bool get isInstallerOpened => phase == 'installer_opened';

  bool get isFailed => phase == 'failed';

  factory AppUpdateJobState.fromMap(Map<Object?, Object?> map) {
    String str(Object? value) => value is String ? value : '';
    String? strOrNull(Object? value) {
      if (value is! String) return null;
      final trimmed = value.trim();
      return trimmed.isEmpty ? null : trimmed;
    }

    return AppUpdateJobState(
      phase: str(map['phase']).isEmpty ? 'idle' : str(map['phase']),
      mode: str(map['mode']),
      progress: map['progress'] is num
          ? (map['progress'] as num).toDouble()
          : 0.0,
      downloadedBytes: map['downloadedBytes'] is num
          ? (map['downloadedBytes'] as num).toInt()
          : 0,
      totalBytes: map['totalBytes'] is num
          ? (map['totalBytes'] as num).toInt()
          : -1,
      message: str(map['message']),
      error: strOrNull(map['error']),
      targetVersion: str(map['targetVersion']),
      targetBuild: map['targetBuild'] is num
          ? (map['targetBuild'] as num).toInt()
          : 0,
      updatedAtMillis: map['updatedAtMillis'] is num
          ? (map['updatedAtMillis'] as num).toInt()
          : 0,
    );
  }

  Map<String, Object?> toJson() => {
    'phase': phase,
    'mode': mode,
    'progress': progress,
    'downloadedBytes': downloadedBytes,
    'totalBytes': totalBytes,
    'message': message,
    'error': ?error,
    'targetVersion': targetVersion,
    'targetBuild': targetBuild,
    'updatedAtMillis': updatedAtMillis,
  };
}

/// Evaluates whether the installed Magisk module needs a zip flash or whether
/// a reboot-free in-place APK overwrite is sufficient.
MagiskModuleSyncStatus evaluateMagiskModuleSync({
  required AppUpdateCapabilities capabilities,
  required UpdateInfo? update,
}) {
  if (update == null ||
      update.magiskZipUrl == null ||
      update.magiskZipUrl!.isEmpty) {
    return MagiskModuleSyncStatus.notApplicable;
  }
  if (!capabilities.supported) {
    return MagiskModuleSyncStatus.notApplicable;
  }
  final hasInstalledModule =
      capabilities.installedModuleVersionCode != null ||
      capabilities.installedModuleTemplateSha256 != null ||
      capabilities.isSystemApp;
  if (!hasInstalledModule) {
    return MagiskModuleSyncStatus.notApplicable;
  }

  final remoteHash = update.magiskTemplateSha256?.trim().toLowerCase();
  final installedHash = capabilities.installedModuleTemplateSha256
      ?.trim()
      .toLowerCase();

  if (remoteHash != null &&
      remoteHash.isNotEmpty &&
      installedHash != null &&
      installedHash.isNotEmpty) {
    return remoteHash == installedHash
        ? MagiskModuleSyncStatus.upToDate
        : MagiskModuleSyncStatus.templateChanged;
  }

  if (!capabilities.hasRoot) {
    return MagiskModuleSyncStatus.notApplicable;
  }

  final hasUpdateJson =
      capabilities.installedModuleUpdateJson != null &&
      capabilities.installedModuleUpdateJson!.isNotEmpty;
  if (!hasUpdateJson) {
    return MagiskModuleSyncStatus.legacyModule;
  }

  return MagiskModuleSyncStatus.upToDate;
}

class AppUpdaterService {
  const AppUpdaterService({
    MethodChannel? channel,
    bool? isAndroidOverride,
  }) : _channel = channel ?? _defaultChannel,
       _isAndroidOverride = isAndroidOverride;

  static const AppUpdaterService instance = AppUpdaterService();
  static const MethodChannel _defaultChannel = MethodChannel(
    'io.github.hg552.esimmatrix/app_updater',
  );

  final MethodChannel _channel;
  final bool? _isAndroidOverride;

  bool get _isAndroid => _isAndroidOverride ?? PlatformX.isAndroid;

  Future<AppUpdateCapabilities> getCapabilities() async {
    if (!_isAndroid) return const AppUpdateCapabilities.unsupported();
    try {
      final map = await _channel.invokeMapMethod<Object?, Object?>(
        'getCapabilities',
      );
      if (map == null) return const AppUpdateCapabilities.unsupported();
      return AppUpdateCapabilities.fromMap(map);
    } on MissingPluginException {
      return const AppUpdateCapabilities.unsupported();
    } on PlatformException {
      return const AppUpdateCapabilities.unsupported();
    }
  }

  Future<AppUpdateJobState> getState() async {
    if (!_isAndroid) return const AppUpdateJobState();
    try {
      final map = await _channel.invokeMapMethod<Object?, Object?>('getState');
      if (map == null) return const AppUpdateJobState();
      return AppUpdateJobState.fromMap(map);
    } on MissingPluginException {
      return const AppUpdateJobState();
    } on PlatformException {
      return const AppUpdateJobState();
    }
  }

  Future<AppUpdateJobState> resetState() async {
    if (!_isAndroid) return const AppUpdateJobState();
    try {
      final map = await _channel.invokeMapMethod<Object?, Object?>(
        'resetState',
      );
      if (map == null) return const AppUpdateJobState();
      return AppUpdateJobState.fromMap(map);
    } on MissingPluginException {
      return const AppUpdateJobState();
    } on PlatformException {
      return const AppUpdateJobState();
    }
  }

  Future<String> openUnknownSourcesSettings() async {
    if (!_isAndroid) return 'not_supported';
    return await _channel.invokeMethod<String>('openUnknownSourcesSettings') ??
        'unknown';
  }

  Future<AppUpdateJobState> startUpdate({
    required UpdateInfo update,
    String mode = 'auto',
    bool relaunchActivity = false,
  }) async {
    if (!_isAndroid) {
      throw PlatformException(
        code: 'UNSUPPORTED_PLATFORM',
        message: '应用内一键更新仅支持 Android',
      );
    }
    final isMagisk = mode == 'magisk_module';
    final urls = isMagisk
        ? update.effectiveMagiskZipUrls
        : update.effectiveDownloadUrls;
    if (urls.isEmpty) {
      throw PlatformException(
        code: 'MISSING_DOWNLOAD_URL',
        message: isMagisk ? '更新源未提供 Magisk 模块包链接' : '更新源未提供 APK 下载链接',
      );
    }
    final expectedSha256 = isMagisk ? update.magiskZipSha256 : update.apkSha256;
    final map = await _channel.invokeMapMethod<Object?, Object?>(
      'startUpdate',
      <String, Object?>{
        'url': urls.first,
        'urls': urls,
        'mode': mode,
        if (expectedSha256 != null && expectedSha256.isNotEmpty)
          'expectedSha256': expectedSha256,
        'targetVersion': update.version,
        'targetBuild': update.build,
        'relaunchActivity': relaunchActivity,
      },
    );
    if (map == null) return const AppUpdateJobState();
    return AppUpdateJobState.fromMap(map);
  }

  Future<bool> rebootDevice() async {
    if (!_isAndroid) return false;
    final map = await _channel.invokeMapMethod<Object?, Object?>(
      'rebootDevice',
    );
    return map?['rebooting'] == true;
  }
}
