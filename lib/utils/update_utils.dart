import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../config.dart';
import '../l10n/app_localizations.dart';
import '../services/app_updater_service.dart';
import '../services/update_notifier.dart';
import '../services/update_service.dart';
import 'platform_adapter.dart';

Future<void> showUpdateDialog(BuildContext context, UpdateInfo update) async {
  await showDialog<void>(
    context: context,
    barrierDismissible: true,
    builder: (context) => _UpdateDialog(update: update),
  );
}

class _UpdateDialog extends StatefulWidget {
  const _UpdateDialog({required this.update});

  final UpdateInfo update;

  @override
  State<_UpdateDialog> createState() => _UpdateDialogState();
}

class _UpdateDialogState extends State<_UpdateDialog> {
  AppUpdateCapabilities _caps = const AppUpdateCapabilities.unsupported();
  AppUpdateJobState _job = const AppUpdateJobState();
  bool _loadingCaps = PlatformX.isAndroid;
  String? _localError;
  Timer? _pollTimer;

  @override
  void initState() {
    super.initState();
    if (PlatformX.isAndroid) {
      unawaited(_loadCapabilitiesAndState());
    }
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    super.dispose();
  }

  Future<void> _loadCapabilitiesAndState() async {
    final caps = await AppUpdaterService.instance.getCapabilities();
    final state = await AppUpdaterService.instance.getState();
    if (!mounted) return;
    setState(() {
      _caps = caps;
      _job = state;
      _loadingCaps = false;
    });
    if (state.isRunning) {
      _startPolling();
    }
  }

  void _startPolling() {
    _pollTimer?.cancel();
    _pollTimer = Timer.periodic(const Duration(milliseconds: 350), (_) async {
      final state = await AppUpdaterService.instance.getState();
      if (!mounted) return;
      setState(() {
        _job = state;
      });
      if (!state.isRunning) {
        _pollTimer?.cancel();
        _pollTimer = null;
      }
    });
  }

  Future<void> _openInBrowser() async {
    final targetUrl = widget.update.downloadUrl ?? widget.update.url;
    if (targetUrl.isNotEmpty) {
      final uri = Uri.parse(targetUrl);
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    }
    if (mounted) Navigator.pop(context);
  }

  Future<void> _startUpdate(String mode) async {
    setState(() {
      _localError = null;
    });
    if (mode == 'apk_system_installer' && !_caps.canRequestPackageInstalls) {
      try {
        await AppUpdaterService.instance.openUnknownSourcesSettings();
        if (mounted) {
          setState(() {
            _localError = '请在系统设置中允许「安装未知应用」后，返回再点一次更新。';
          });
        }
      } catch (e) {
        if (mounted) {
          setState(() {
            _localError = '无法打开权限设置：$e';
          });
        }
      }
      return;
    }

    try {
      final state = await AppUpdaterService.instance.startUpdate(
        update: widget.update,
        mode: mode,
        relaunchActivity: true,
      );
      if (!mounted) return;
      setState(() {
        _job = state;
      });
      _startPolling();
    } on PlatformException catch (e) {
      if (!mounted) return;
      setState(() {
        _localError = e.message ?? e.code;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _localError = e.toString();
      });
    }
  }

  Future<void> _confirmAndReboot() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('确认重启手机'),
        content: const Text('Magisk 模块已刷入就绪，是否立即重启手机使模块生效？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('稍后手动重启'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('立即重启'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      await AppUpdaterService.instance.rebootDevice();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _localError = '触发重启失败：$e';
      });
    }
  }

  Widget _buildSyncAdvisory(BuildContext context, MagiskModuleSyncStatus sync) {
    final theme = Theme.of(context);
    final (IconData icon, Color color, String text) = switch (sync) {
      MagiskModuleSyncStatus.upToDate => (
        Icons.bolt_rounded,
        Colors.green,
        'Magisk 模块脚本与权限白名单无变化，直接覆盖更新 APK 即可（保留特权权限、无需重启）。',
      ),
      MagiskModuleSyncStatus.templateChanged => (
        Icons.warning_amber_rounded,
        Colors.orange,
        _caps.canInstallMagiskModule
            ? '本次更新包含 Magisk 模块脚本或权限白名单变更，建议点击「刷入 Magisk 模块」并重启生效。'
            : '本次更新包含 Magisk 模块脚本或权限白名单变更，建议在 Magisk/KSU 中更新一次模块并重启生效（或授予 Root 后在此一键刷入）。',
      ),
      MagiskModuleSyncStatus.legacyModule => (
        Icons.info_outline_rounded,
        theme.colorScheme.primary,
        '当前面具模块尚未内置 updateJson；建议刷一次 Magisk 模块，之后面具内也能原生一键更新（日常仅更 APK 则无需重启）。',
      ),
      MagiskModuleSyncStatus.notApplicable => (
        Icons.info_outline_rounded,
        theme.colorScheme.primary,
        '',
      ),
    };
    if (text.isEmpty) return const SizedBox.shrink();
    return Container(
      margin: const EdgeInsets.only(top: 12),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.30)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 18, color: color),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: TextStyle(fontSize: 12.5, height: 1.4, color: color),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final update = widget.update;
    final theme = Theme.of(context);
    final canInAppUpdate =
        PlatformX.isAndroid &&
        _caps.supported &&
        update.downloadUrl != null &&
        update.downloadUrl!.isNotEmpty;
    final canMagiskUpdate =
        canInAppUpdate &&
        _caps.canInstallMagiskModule &&
        update.magiskZipUrl != null &&
        update.magiskZipUrl!.isNotEmpty;
    final syncStatus = evaluateMagiskModuleSync(
      capabilities: _caps,
      update: update,
    );
    final preferMagisk =
        canMagiskUpdate &&
        syncStatus == MagiskModuleSyncStatus.templateChanged;
    final errorMessage = _localError ?? (_job.isFailed ? _job.error : null);

    return AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      title: Row(
        children: [
          Icon(Icons.system_update_rounded, color: theme.primaryColor),
          const SizedBox(width: 12),
          Expanded(child: Text(l10n.updateAvailable)),
        ],
      ),
      content: SingleChildScrollView(
        child: ListBody(
          children: [
            Text(
              l10n.updateAvailableSubtitle(
                AppConfig.appName,
                update.version,
                update.build.toString(),
              ),
              style: const TextStyle(height: 1.5),
            ),
            if (!_loadingCaps && canInAppUpdate)
              _buildSyncAdvisory(context, syncStatus),
            if (update.changelog != null && update.changelog!.isNotEmpty) ...[
              const SizedBox(height: 16),
              Text(
                l10n.changelog,
                style: const TextStyle(
                  fontWeight: FontWeight.bold,
                  fontSize: 13,
                ),
              ),
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: theme.colorScheme.surfaceContainerHighest.withValues(
                    alpha: 0.3,
                  ),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  update.changelog!,
                  style: TextStyle(
                    fontSize: 13,
                    color: theme.colorScheme.onSurfaceVariant,
                    height: 1.4,
                  ),
                ),
              ),
            ],
            if (_job.isRunning) ...[
              const SizedBox(height: 16),
              LinearProgressIndicator(
                value:
                    (_job.phase == 'downloading' &&
                        _job.progress >= 0 &&
                        _job.progress <= 1)
                    ? _job.progress
                    : null,
                borderRadius: BorderRadius.circular(6),
              ),
              const SizedBox(height: 8),
              Text(
                _job.message.isNotEmpty ? _job.message : '正在处理更新…',
                style: TextStyle(
                  fontSize: 12.5,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
            if (_job.isInstallerOpened) ...[
              const SizedBox(height: 12),
              Text(
                _job.message.isNotEmpty ? _job.message : '已拉起系统安装器，请按提示完成安装。',
                style: const TextStyle(fontSize: 12.5, color: Colors.green),
              ),
            ],
            if (_job.isRebootRequired) ...[
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: Colors.green.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  _job.message.isNotEmpty
                      ? _job.message
                      : 'Magisk 模块已刷入，重启手机后生效。',
                  style: const TextStyle(fontSize: 12.5, color: Colors.green),
                ),
              ),
            ],
            if (errorMessage != null && errorMessage.isNotEmpty) ...[
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: theme.colorScheme.errorContainer.withValues(
                    alpha: 0.5,
                  ),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  errorMessage,
                  style: TextStyle(
                    fontSize: 12.5,
                    color: theme.colorScheme.error,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
      actions: [
        if (!_job.isRunning)
          TextButton(
            onPressed: () {
              unawaited(UpdateNotifier.markDismissed(update));
              Navigator.pop(context);
            },
            child: Text(l10n.later),
          ),
        if (!_job.isRunning && canInAppUpdate)
          TextButton(
            onPressed: _openInBrowser,
            child: const Text('浏览器打开'),
          ),
        if (_job.isRebootRequired)
          ElevatedButton(
            onPressed: _confirmAndReboot,
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.orange.shade700,
              foregroundColor: Colors.white,
            ),
            child: const Text('立即重启生效'),
          )
        else if (!_job.isRunning && canInAppUpdate) ...[
          if (canMagiskUpdate && !preferMagisk)
            OutlinedButton(
              onPressed: () => _startUpdate('magisk_module'),
              child: const Text('刷 Magisk 模块'),
            ),
          if (preferMagisk)
            OutlinedButton(
              onPressed: () => _startUpdate(_caps.preferredApkMode),
              child: const Text('仅更 APK'),
            ),
          ElevatedButton(
            onPressed: () => _startUpdate(
              preferMagisk ? 'magisk_module' : _caps.preferredApkMode,
            ),
            style: ElevatedButton.styleFrom(
              backgroundColor: theme.primaryColor,
              foregroundColor: Colors.white,
            ),
            child: Text(
              preferMagisk
                  ? '一键刷 Magisk 模块'
                  : (_caps.canSilentInstall ? '一键更新 (免重启)' : '一键下载安装'),
            ),
          ),
        ] else if (!_job.isRunning)
          ElevatedButton(
            onPressed: _openInBrowser,
            style: ElevatedButton.styleFrom(
              backgroundColor: theme.primaryColor,
              foregroundColor: Colors.white,
            ),
            child: Text(l10n.updateAction),
          ),
      ],
    );
  }
}
