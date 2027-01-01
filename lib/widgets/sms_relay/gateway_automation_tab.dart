import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../services/remote_gateway_service.dart';
import '../../theme/app_theme.dart';
import 'sms_relay_shared.dart';

typedef DownloadProfileAction = Future<String> Function({
  required String activationCode,
  String? confirmationCode,
  void Function(String msg)? onStatus,
});

typedef SwitchProfileAction = Future<String> Function(
  String iccid,
  String alias,
);

typedef SetDefaultProfileAction = Future<String> Function();

typedef RefreshGatewayProfilesAction =
    Future<({List<Map<String, Object?>> profiles, String? defaultProfile})>
    Function();

class SmsRelayGatewayTab extends StatelessWidget {
  const SmsRelayGatewayTab({
    super.key,
    required this.gatewayRunning,
    required this.apiUrl,
    required this.gatewayApiToken,
    required this.gatewayDefaultProfile,
    required this.gatewayProfiles,
    required this.loadingGatewayProfiles,
    required this.telegramConfigured,
    required this.guardEnabled,
    required this.guardRestoreOnRevert,
    required this.linkageBusy,
    required this.linkageStatus,
    required this.linkageStatusIsError,
    required this.proxyLinkageEnabled,
    required this.locationLinkageEnabled,
    required this.onRefreshGateway,
    required this.onGuardEnabledChanged,
    required this.onGuardRestoreChanged,
    required this.onOpenProxyConsole,
    required this.onOpenLocationConsole,
    required this.onDownloadProfile,
    required this.onSwitchProfile,
    required this.onSetDefaultProfile,
  });

  final bool gatewayRunning;
  final String? apiUrl;
  final String? gatewayApiToken;
  final String? gatewayDefaultProfile;
  final List<Map<String, Object?>> gatewayProfiles;
  final bool loadingGatewayProfiles;
  final bool telegramConfigured;

  final bool guardEnabled;
  final bool guardRestoreOnRevert;
  final bool linkageBusy;
  final String? linkageStatus;
  final bool linkageStatusIsError;
  final bool proxyLinkageEnabled;
  final bool locationLinkageEnabled;

  final RefreshGatewayProfilesAction onRefreshGateway;
  final ValueChanged<bool> onGuardEnabledChanged;
  final ValueChanged<bool> onGuardRestoreChanged;
  final VoidCallback onOpenProxyConsole;
  final VoidCallback onOpenLocationConsole;
  final DownloadProfileAction onDownloadProfile;
  final SwitchProfileAction onSwitchProfile;
  final SetDefaultProfileAction onSetDefaultProfile;

  void _openDefaultProfileSheet(BuildContext context) {
    showSmsRelaySheet<void>(
      context: context,
      builder: (_) => _DefaultFallbackProfileSheet(
        initialProfiles: gatewayProfiles,
        initialDefaultProfile: gatewayDefaultProfile,
        onRefresh: onRefreshGateway,
        onSetDefault: onSetDefaultProfile,
        onSwitchProfile: onSwitchProfile,
      ),
    );
  }

  void _openQuickDownloadSheet(BuildContext context) {
    showSmsRelaySheet<void>(
      context: context,
      builder: (_) => _QuickDownloadSheet(
        onDownload: onDownloadProfile,
      ),
    );
  }

  void _openTelegramCommandsSheet(BuildContext context) {
    showSmsRelaySheet<void>(
      context: context,
      builder: (_) => const _TelegramCommandsSheet(),
    );
  }

  @override
  Widget build(BuildContext context) {
    return RefreshIndicator(
      onRefresh: onRefreshGateway,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
        children: [
          _buildGatewayCard(context),
          const SizedBox(height: 12),
          _buildAutomationCard(context),
          const SizedBox(height: 12),
          _buildRemoteToolsCard(context),
        ],
      ),
    );
  }

  Widget _buildGatewayCard(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final subtle = scheme.onSurfaceVariant;
    final hasToken = gatewayApiToken != null && gatewayApiToken!.isNotEmpty;

    return SmsRelayCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.cloud_sync_outlined, color: scheme.primary, size: 20),
              const SizedBox(width: 8),
              Expanded(
                child: Row(
                  children: [
                    Flexible(
                      child: Text(
                        '远程控制网关',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    SmsRelayStatusBadge(
                      label: gatewayRunning ? '运行中' : '待命',
                      color: gatewayRunning ? kSuccessColor : subtle,
                    ),
                  ],
                ),
              ),
              IconButton(
                tooltip: '刷新网关状态',
                visualDensity: VisualDensity.compact,
                onPressed: loadingGatewayProfiles ? null : onRefreshGateway,
                icon: loadingGatewayProfiles
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.refresh_rounded, size: 20),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Container(
            decoration: BoxDecoration(
              color: scheme.surfaceContainerHighest.withValues(alpha: 0.35),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Column(
              children: [
                _KeyValueRow(
                  icon: Icons.language_rounded,
                  label: 'Web 面板',
                  value: apiUrl ?? '保存转发配置后自动启动',
                  isMonospace: apiUrl != null,
                  muted: apiUrl == null,
                  trailing: apiUrl == null
                      ? null
                      : Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            IconButton(
                              tooltip: '复制 Web 面板地址',
                              visualDensity: VisualDensity.compact,
                              onPressed: () {
                                Clipboard.setData(ClipboardData(text: apiUrl!));
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(
                                    content: Text('已复制 Web 面板地址：$apiUrl'),
                                  ),
                                );
                              },
                              icon: const Icon(Icons.copy_rounded, size: 17),
                            ),
                            IconButton(
                              tooltip: '在浏览器打开',
                              visualDensity: VisualDensity.compact,
                              onPressed: () async {
                                final uri = Uri.tryParse(apiUrl!);
                                if (uri != null) {
                                  await launchUrl(
                                    uri,
                                    mode: LaunchMode.externalApplication,
                                  );
                                }
                              },
                              icon: const Icon(
                                Icons.open_in_new_rounded,
                                size: 17,
                              ),
                            ),
                          ],
                        ),
                ),
                const Divider(height: 1, indent: 12, endIndent: 12),
                _KeyValueRow(
                  icon: Icons.key_outlined,
                  label: 'Web Token',
                  value: hasToken ? maskRelaySecret(gatewayApiToken!) : '未生成',
                  isMonospace: hasToken,
                  muted: !hasToken,
                  trailing: !hasToken
                      ? null
                      : IconButton(
                          tooltip: '复制 Web Token',
                          visualDensity: VisualDensity.compact,
                          onPressed: () {
                            Clipboard.setData(
                              ClipboardData(text: gatewayApiToken!),
                            );
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                content: Text('已复制 Web Bearer Token'),
                              ),
                            );
                          },
                          icon: const Icon(Icons.copy_rounded, size: 17),
                        ),
                ),
                const Divider(height: 1, indent: 12, endIndent: 12),
                _KeyValueRow(
                  icon: Icons.home_outlined,
                  label: '默认回滚主卡',
                  value: gatewayDefaultProfile ?? '未设定',
                  muted: gatewayDefaultProfile == null,
                  trailing: TextButton(
                    key: const Key('gateway_change_default_button'),
                    onPressed: () => _openDefaultProfileSheet(context),
                    child: const Text('更改'),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAutomationCard(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final subtle = scheme.onSurfaceVariant;

    return SmsRelayCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.bolt_outlined, color: scheme.primary, size: 20),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '切卡自动化',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              Text(
                linkageStatus ?? '即时生效',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: linkageStatusIsError
                      ? scheme.error
                      : linkageStatus != null
                      ? scheme.primary
                      : subtle,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            dense: true,
            title: const Text('流量卫士：切卡时关闭移动数据'),
            subtitle: Text(
              '防止漫游误扣费；无特权/Root 时仅提示',
              style: theme.textTheme.bodySmall?.copyWith(color: subtle),
            ),
            value: guardEnabled,
            onChanged: linkageBusy ? null : onGuardEnabledChanged,
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            dense: true,
            title: const Text('切回默认卡时恢复数据开关'),
            subtitle: Text(
              '按切卡前状态还原，不会永久关闭主卡数据',
              style: theme.textTheme.bodySmall?.copyWith(color: subtle),
            ),
            value: guardRestoreOnRevert,
            onChanged: linkageBusy ? null : onGuardRestoreChanged,
          ),
          const Divider(height: 18),
          Row(
            children: [
              Expanded(
                child: _LinkageStatusChip(
                  icon: Icons.wifi_tethering_outlined,
                  label: '代理联动',
                  enabled: proxyLinkageEnabled,
                  onTap: onOpenProxyConsole,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _LinkageStatusChip(
                  icon: Icons.my_location_outlined,
                  label: '定位联动',
                  enabled: locationLinkageEnabled,
                  onTap: onOpenLocationConsole,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildRemoteToolsCard(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return SmsRelayCard(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
            child: Row(
              children: [
                Icon(Icons.handyman_outlined, color: scheme.primary, size: 19),
                const SizedBox(width: 8),
                Text(
                  '快捷远程工具',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
          ),
          ListTile(
            key: const Key('gateway_quick_download_tile'),
            leading: const Icon(Icons.download_outlined),
            title: const Text('LPA 激活码快捷下卡'),
            subtitle: const Text('手动写入 eSIM Profile · 含测试卡菜单'),
            trailing: const Icon(Icons.chevron_right_rounded),
            onTap: () => _openQuickDownloadSheet(context),
          ),
          const Divider(height: 1, indent: 16, endIndent: 16),
          ListTile(
            key: const Key('gateway_telegram_commands_tile'),
            leading: const Icon(Icons.terminal_rounded),
            title: Row(
              children: [
                const Flexible(
                  child: Text(
                    'Telegram 远程指令速查',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                if (telegramConfigured) ...[
                  const SizedBox(width: 8),
                  const SmsRelayStatusBadge(
                    label: '已配置',
                    color: kSuccessColor,
                    showDot: false,
                  ),
                ],
              ],
            ),
            subtitle: const Text('查看并复制 /list、/use、/download 等指令'),
            trailing: const Icon(Icons.chevron_right_rounded),
            onTap: () => _openTelegramCommandsSheet(context),
          ),
        ],
      ),
    );
  }
}

class _KeyValueRow extends StatelessWidget {
  const _KeyValueRow({
    required this.icon,
    required this.label,
    required this.value,
    this.trailing,
    this.isMonospace = false,
    this.muted = false,
  });

  final IconData icon;
  final String label;
  final String value;
  final Widget? trailing;
  final bool isMonospace;
  final bool muted;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: Row(
        children: [
          Icon(icon, size: 17, color: scheme.onSurfaceVariant),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  value,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontFamily: isMonospace ? 'monospace' : null,
                    fontSize: isMonospace ? 12.5 : 13.5,
                    fontWeight: muted ? FontWeight.w400 : FontWeight.w600,
                    color: muted ? scheme.onSurfaceVariant : scheme.onSurface,
                  ),
                ),
              ],
            ),
          ),
          if (trailing != null) ...[
            const SizedBox(width: 4),
            trailing!,
          ],
        ],
      ),
    );
  }
}

class _LinkageStatusChip extends StatelessWidget {
  const _LinkageStatusChip({
    required this.icon,
    required this.label,
    required this.enabled,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final statusColor = enabled ? kSuccessColor : scheme.onSurfaceVariant;
    return Material(
      color: scheme.surfaceContainerHighest.withValues(alpha: 0.4),
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
          child: Row(
            children: [
              Icon(icon, size: 16, color: scheme.primary),
              const SizedBox(width: 6),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    Text(
                      enabled ? '已开启' : '未开启',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: statusColor,
                      ),
                    ),
                  ],
                ),
              ),
              Icon(
                Icons.chevron_right_rounded,
                size: 16,
                color: scheme.onSurfaceVariant,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _DefaultFallbackProfileSheet extends StatefulWidget {
  const _DefaultFallbackProfileSheet({
    required this.initialProfiles,
    required this.initialDefaultProfile,
    required this.onRefresh,
    required this.onSetDefault,
    required this.onSwitchProfile,
  });

  final List<Map<String, Object?>> initialProfiles;
  final String? initialDefaultProfile;
  final RefreshGatewayProfilesAction onRefresh;
  final SetDefaultProfileAction onSetDefault;
  final SwitchProfileAction onSwitchProfile;

  @override
  State<_DefaultFallbackProfileSheet> createState() =>
      _DefaultFallbackProfileSheetState();
}

class _DefaultFallbackProfileSheetState
    extends State<_DefaultFallbackProfileSheet> {
  late List<Map<String, Object?>> _profiles;
  String? _defaultProfile;
  bool _busy = false;
  String? _statusMessage;

  @override
  void initState() {
    super.initState();
    _profiles = List<Map<String, Object?>>.from(widget.initialProfiles);
    _defaultProfile = widget.initialDefaultProfile;
    if (_profiles.isEmpty) {
      _reload();
    }
  }

  Future<void> _reload() async {
    setState(() => _busy = true);
    try {
      final refreshed = await widget.onRefresh();
      if (!mounted) return;
      setState(() {
        _profiles = List<Map<String, Object?>>.from(refreshed.profiles);
        _defaultProfile = refreshed.defaultProfile;
      });
    } catch (_) {
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _setActiveAsDefault() async {
    setState(() {
      _busy = true;
      _statusMessage = '正在设定当前激活卡为默认回滚主卡...';
    });
    final message = await widget.onSetDefault();
    if (!mounted) return;
    setState(() => _statusMessage = message);
    await _reload();
  }

  Future<void> _switchTo(String iccid, String alias) async {
    setState(() {
      _busy = true;
      _statusMessage = '正在切换至「$alias」...';
    });
    final message = await widget.onSwitchProfile(iccid, alias);
    if (!mounted) return;
    setState(() => _statusMessage = message);
    await _reload();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final subtle = scheme.onSurfaceVariant;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 6, 12, 8),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  '默认回滚主卡',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              IconButton(
                tooltip: '刷新卡列表',
                onPressed: _busy ? null : _reload,
                icon: _busy
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.refresh_rounded, size: 20),
              ),
              IconButton(
                tooltip: '关闭',
                onPressed: () => Navigator.pop(context),
                icon: const Icon(Icons.close_rounded, size: 20),
              ),
            ],
          ),
        ),
        const Divider(height: 1),
        Flexible(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '远程切卡超时后将自动切回默认主卡；仅可将当前激活中的卡片设为主卡。日常管理与删卡请前往「管理」页。',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: subtle,
                    height: 1.45,
                  ),
                ),
                if (_statusMessage != null) ...[
                  const SizedBox(height: 10),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: scheme.secondaryContainer.withValues(alpha: 0.45),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      _statusMessage!,
                      style: theme.textTheme.bodySmall,
                    ),
                  ),
                ],
                const SizedBox(height: 12),
                if (_profiles.isEmpty)
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: scheme.surfaceContainerHighest.withValues(
                        alpha: 0.35,
                      ),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Text(
                      '暂无可读取的卡内 Profile，请点击右上角刷新重试。',
                      style: theme.textTheme.bodySmall?.copyWith(color: subtle),
                    ),
                  )
                else
                  ListView.separated(
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    itemCount: _profiles.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 8),
                    itemBuilder: (context, index) {
                      final p = _profiles[index];
                      final iccid = '${p['iccid'] ?? ''}';
                      final alias = '${p['alias'] ?? iccid}';
                      final suffix = '${p['iccidSuffix'] ?? ''}';
                      final active = p['enabled'] == true;
                      final isDefault =
                          p['isDefault'] == true ||
                          (_defaultProfile != null &&
                              _defaultProfile == alias);
                      return Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 10,
                        ),
                        decoration: BoxDecoration(
                          color: scheme.surfaceContainerHighest.withValues(
                            alpha: 0.38,
                          ),
                          borderRadius: BorderRadius.circular(12),
                          border: active
                              ? Border.all(
                                  color: scheme.primary.withValues(alpha: 0.45),
                                )
                              : null,
                        ),
                        child: Row(
                          children: [
                            Container(
                              width: 8,
                              height: 8,
                              decoration: BoxDecoration(
                                color: active ? kSuccessColor : subtle,
                                shape: BoxShape.circle,
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    alias,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: theme.textTheme.bodyMedium?.copyWith(
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    '尾号 $suffix · ${active ? "当前激活" : "未启用"}',
                                    style: theme.textTheme.bodySmall?.copyWith(
                                      color: subtle,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 8),
                            if (active && isDefault)
                              const SmsRelayStatusBadge(
                                label: '当前主卡',
                                color: kSuccessColor,
                                showDot: false,
                              )
                            else if (active)
                              FilledButton.tonal(
                                onPressed: _busy ? null : _setActiveAsDefault,
                                child: const Text('设为主卡'),
                              )
                            else
                              OutlinedButton(
                                onPressed: _busy
                                    ? null
                                    : () => _switchTo(iccid, alias),
                                child: const Text('切换'),
                              ),
                          ],
                        ),
                      );
                    },
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _QuickDownloadSheet extends StatefulWidget {
  const _QuickDownloadSheet({required this.onDownload});

  final DownloadProfileAction onDownload;

  @override
  State<_QuickDownloadSheet> createState() => _QuickDownloadSheetState();
}

class _QuickDownloadSheetState extends State<_QuickDownloadSheet> {
  static const String _speedtestCode =
      RemoteGatewayService.speedtestActivationCode;

  final TextEditingController _activationCodeController =
      TextEditingController();
  final TextEditingController _confirmationCodeController =
      TextEditingController();

  bool _downloading = false;
  String? _status;
  bool _isError = false;

  @override
  void dispose() {
    _activationCodeController.dispose();
    _confirmationCodeController.dispose();
    super.dispose();
  }

  Future<void> _submit({String? overrideCode}) async {
    final code = (overrideCode ?? _activationCodeController.text).trim();
    final cc = _confirmationCodeController.text.trim();
    if (code.isEmpty) {
      setState(() {
        _status = '请先输入 LPA:1\$... 激活码';
        _isError = true;
      });
      return;
    }
    setState(() {
      _downloading = true;
      _isError = false;
      _status = '正在连接 SM-DP+ 服务器下载并写入芯片（约需 15~45 秒）...';
    });
    final result = await widget.onDownload(
      activationCode: code,
      confirmationCode: cc.isEmpty ? null : cc,
      onStatus: (msg) {
        if (mounted) {
          setState(() {
            _status = msg;
            _isError = false;
          });
        }
      },
    );
    if (!mounted) return;
    final failed = result.startsWith('下卡失败');
    setState(() {
      _downloading = false;
      _status = result;
      _isError = failed;
      if (!failed && overrideCode == null) {
        _activationCodeController.clear();
        _confirmationCodeController.clear();
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 6, 8, 8),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  '快捷下卡 (Download eSIM)',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              PopupMenuButton<String>(
                tooltip: '测试卡工具',
                enabled: !_downloading,
                icon: const Icon(Icons.science_outlined, size: 20),
                onSelected: (value) {
                  if (value == 'fill_speedtest') {
                    _activationCodeController.text = _speedtestCode;
                  } else if (value == 'download_speedtest') {
                    _activationCodeController.text = _speedtestCode;
                    _submit(overrideCode: _speedtestCode);
                  }
                },
                itemBuilder: (_) => const [
                  PopupMenuItem<String>(
                    value: 'fill_speedtest',
                    child: Text('填入 Speedtest 公开测试激活码'),
                  ),
                  PopupMenuItem<String>(
                    value: 'download_speedtest',
                    child: Text('一键下载 Speedtest 公开测试 eSIM'),
                  ),
                ],
              ),
              IconButton(
                tooltip: '关闭',
                onPressed: _downloading ? null : () => Navigator.pop(context),
                icon: const Icon(Icons.close_rounded, size: 20),
              ),
            ],
          ),
        ),
        const Divider(height: 1),
        Flexible(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 14, 20, 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  controller: _activationCodeController,
                  enabled: !_downloading,
                  autocorrect: false,
                  decoration: const InputDecoration(
                    labelText: 'LPA 激活码',
                    hintText: 'LPA:1\$smdp.address\$matchingId',
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _confirmationCodeController,
                  enabled: !_downloading,
                  autocorrect: false,
                  decoration: const InputDecoration(
                    labelText: '确认码 Confirmation Code（选填）',
                  ),
                ),
                if (_status != null) ...[
                  const SizedBox(height: 12),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: _isError
                          ? scheme.errorContainer.withValues(alpha: 0.45)
                          : scheme.secondaryContainer.withValues(alpha: 0.45),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Text(
                      _status!,
                      style: theme.textTheme.bodySmall?.copyWith(height: 1.45),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
        const Divider(height: 1),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
          child: SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              onPressed: _downloading ? null : () => _submit(),
              icon: _downloading
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.download_outlined, size: 18),
              label: const Text('立即下载安装 eSIM'),
            ),
          ),
        ),
      ],
    );
  }
}

class _TelegramCommandsSheet extends StatelessWidget {
  const _TelegramCommandsSheet();

  static const List<(String cmd, String title, String desc)> _commands = [
    ('/help', '帮助菜单', '查看所有可用远程控制指令'),
    ('/list', '查看卡列表', '列出芯片内全部 eSIM Profile 与序号'),
    ('/status', '基带与状态', '查询当前激活卡、信号与剩余回滚时间'),
    ('/use 1', '远程切卡', '按序号启用目标卡片（示例：/use 1）'),
    ('/back', '切回主卡', '立即结束临时切卡并切回默认主卡'),
    ('/default', '设为默认主卡', '将当前激活的卡片设为自动回滚主卡'),
    ('/download LPA:1\$', '远程下卡', '通过 LPA 激活码写入新 Profile'),
    ('/download_test', '下载测试卡', '写入 Speedtest 公开测试 Profile'),
    ('/delete 2', '远程删卡', '按序号发起二步确认删卡（示例：/delete 2）'),
  ];

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final subtle = scheme.onSurfaceVariant;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 6, 12, 8),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  'Telegram 远程指令速查',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              IconButton(
                tooltip: '关闭',
                onPressed: () => Navigator.pop(context),
                icon: const Icon(Icons.close_rounded, size: 20),
              ),
            ],
          ),
        ),
        const Divider(height: 1),
        Flexible(
          child: ListView.separated(
            shrinkWrap: true,
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
            itemCount: _commands.length,
            separatorBuilder: (_, _) => const SizedBox(height: 8),
            itemBuilder: (context, index) {
              final item = _commands[index];
              return Material(
                color: scheme.surfaceContainerHighest.withValues(alpha: 0.35),
                borderRadius: BorderRadius.circular(12),
                child: InkWell(
                  borderRadius: BorderRadius.circular(12),
                  onTap: () {
                    Clipboard.setData(ClipboardData(text: item.$1));
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text('已复制指令：${item.$1}')),
                    );
                  },
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                    child: Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 4,
                          ),
                          decoration: BoxDecoration(
                            color: scheme.primary.withValues(alpha: 0.14),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Text(
                            item.$1,
                            style: theme.textTheme.labelSmall?.copyWith(
                              fontFamily: 'monospace',
                              fontWeight: FontWeight.w700,
                              color: scheme.primary,
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                item.$2,
                                style: theme.textTheme.bodyMedium?.copyWith(
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              Text(
                                item.$3,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: subtle,
                                ),
                              ),
                            ],
                          ),
                        ),
                        Icon(Icons.copy_rounded, size: 16, color: subtle),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}
