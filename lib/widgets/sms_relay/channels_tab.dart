import 'package:flutter/material.dart';

import '../../l10n/app_localizations.dart';
import '../../services/sms_relay_service.dart';
import '../../theme/app_theme.dart';
import 'sms_relay_shared.dart';

class SmsRelayChannelsTab extends StatelessWidget {
  const SmsRelayChannelsTab({
    super.key,
    required this.mode,
    required this.enabled,
    required this.endpoint,
    required this.telegramChatId,
    required this.cfChannelId,
    required this.tokenConfigured,
    required this.lastDeliveryAtMillis,
    required this.lastDeliveryError,
    required this.primaryError,
    required this.primaryBusy,
    required this.primaryTesting,
    required this.onPrimaryToggle,
    required this.onEditPrimary,
    required this.onTestPrimary,
    required this.onCopyCfWebUrl,
    required this.barkEnabled,
    required this.barkServerUrl,
    required this.barkGroup,
    required this.barkKeyConfigured,
    required this.barkPushSms,
    required this.barkPushCalls,
    required this.barkPushSwitch,
    required this.barkPushBattery,
    required this.gatewayAvailable,
    required this.barkLastDeliveryAtMillis,
    required this.barkLastDeliveryError,
    required this.barkError,
    required this.barkBusy,
    required this.barkTesting,
    required this.onBarkToggle,
    required this.onEditBark,
    required this.onTestBark,
  });

  final String mode;
  final bool enabled;
  final String endpoint;
  final String telegramChatId;
  final String cfChannelId;
  final bool tokenConfigured;
  final int? lastDeliveryAtMillis;
  final String? lastDeliveryError;
  final String? primaryError;
  final bool primaryBusy;
  final bool primaryTesting;
  final ValueChanged<bool> onPrimaryToggle;
  final VoidCallback onEditPrimary;
  final VoidCallback? onTestPrimary;
  final VoidCallback? onCopyCfWebUrl;

  final bool barkEnabled;
  final String barkServerUrl;
  final String barkGroup;
  final bool barkKeyConfigured;
  final bool barkPushSms;
  final bool barkPushCalls;
  final bool barkPushSwitch;
  final bool barkPushBattery;
  final bool gatewayAvailable;
  final int? barkLastDeliveryAtMillis;
  final String? barkLastDeliveryError;
  final String? barkError;
  final bool barkBusy;
  final bool barkTesting;
  final ValueChanged<bool> onBarkToggle;
  final VoidCallback onEditBark;
  final VoidCallback? onTestBark;

  bool get _primaryConfigured {
    if (!tokenConfigured) return false;
    return switch (mode) {
      SmsRelayMode.telegram => telegramChatId.trim().isNotEmpty,
      SmsRelayMode.cfWorker =>
        cfChannelId.trim().isNotEmpty && endpoint.trim().isNotEmpty,
      _ => endpoint.trim().isNotEmpty,
    };
  }

  String _primaryTargetSummary() {
    switch (mode) {
      case SmsRelayMode.telegram:
        final chat = telegramChatId.trim();
        return chat.isEmpty ? '尚未配置 Telegram Chat ID' : 'Chat ID: $chat';
      case SmsRelayMode.cfWorker:
        final channel = cfChannelId.trim();
        final host = stripUrlScheme(endpoint);
        if (channel.isEmpty) return '尚未配置 Cloudflare 加密通道';
        return host.isEmpty ? '通道 $channel' : '$channel · $host';
      default:
        final host = stripUrlScheme(endpoint);
        return host.isEmpty ? '尚未配置 Webhook 地址' : host;
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
      children: [
        _buildPrimaryCard(context, l10n),
        const SizedBox(height: 12),
        _buildBarkCard(context),
      ],
    );
  }

  Widget _buildPrimaryCard(BuildContext context, AppLocalizations l10n) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final subtle = scheme.onSurfaceVariant;

    final statusColor = lastDeliveryError != null
        ? kErrorColor
        : enabled && _primaryConfigured
        ? kSuccessColor
        : subtle;
    final statusLabel = lastDeliveryError != null
        ? '投递异常'
        : enabled && _primaryConfigured
        ? '运行中'
        : _primaryConfigured
        ? '已停用'
        : '未配置';

    final deliveryText = lastDeliveryError != null
        ? '上次失败：$lastDeliveryError'
        : lastDeliveryAtMillis != null
        ? '最近送达：${formatRelayCompactTime(lastDeliveryAtMillis!)}'
        : '尚未发送过转发消息';

    return SmsRelayCard(
      accentColor: enabled && _primaryConfigured ? scheme.primary : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              _ChannelIconBox(
                icon: primaryModeIcon(mode),
                active: enabled && _primaryConfigured,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            primaryModeTitle(mode, l10n),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        SmsRelayStatusBadge(
                          label: statusLabel,
                          color: statusColor,
                        ),
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '主转发通道',
                      style: theme.textTheme.bodySmall?.copyWith(color: subtle),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Switch(
                key: const Key('primary_channel_switch'),
                value: enabled,
                onChanged: primaryBusy ? null : onPrimaryToggle,
              ),
            ],
          ),
          const SizedBox(height: 12),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: scheme.surfaceContainerHighest.withValues(alpha: 0.35),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        _primaryTargetSummary(),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w500,
                          color: _primaryConfigured ? scheme.onSurface : subtle,
                        ),
                      ),
                    ),
                    if (tokenConfigured) ...[
                      const SizedBox(width: 8),
                      const _EncryptedChip(label: 'Keystore'),
                    ],
                  ],
                ),
                const SizedBox(height: 6),
                Row(
                  children: [
                    Icon(
                      lastDeliveryError != null
                          ? Icons.error_outline_rounded
                          : lastDeliveryAtMillis != null
                          ? Icons.check_circle_outline_rounded
                          : Icons.schedule_outlined,
                      size: 14,
                      color: lastDeliveryError != null ? kErrorColor : subtle,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        deliveryText,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: lastDeliveryError != null
                              ? scheme.error
                              : subtle,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          if (primaryError != null) ...[
            const SizedBox(height: 10),
            SmsRelayErrorBanner(
              message: localizeSmsRelayError(primaryError!, mode, l10n),
            ),
          ],
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: FilledButton.tonalIcon(
                  key: const Key('primary_edit_button'),
                  onPressed: primaryBusy ? null : onEditPrimary,
                  icon: const Icon(Icons.tune_rounded, size: 17),
                  label: const Text(
                    '编辑配置',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: OutlinedButton.icon(
                  key: const Key('primary_test_button'),
                  onPressed:
                      primaryBusy || primaryTesting || !_primaryConfigured
                      ? null
                      : onTestPrimary,
                  icon: primaryTesting
                      ? const SizedBox(
                          width: 15,
                          height: 15,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.send_outlined, size: 17),
                  label: const Text(
                    '测试发送',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
              if (mode == SmsRelayMode.cfWorker &&
                  cfChannelId.trim().isNotEmpty &&
                  onCopyCfWebUrl != null) ...[
                const SizedBox(width: 6),
                IconButton.outlined(
                  tooltip: '复制接码看板链接',
                  onPressed: onCopyCfWebUrl,
                  icon: const Icon(Icons.link_rounded, size: 18),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildBarkCard(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final subtle = scheme.onSurfaceVariant;

    final statusColor = barkLastDeliveryError != null
        ? kErrorColor
        : barkEnabled && barkKeyConfigured
        ? kSuccessColor
        : subtle;
    final statusLabel = barkLastDeliveryError != null
        ? '推送异常'
        : barkEnabled && barkKeyConfigured
        ? '运行中'
        : barkKeyConfigured
        ? '已停用'
        : '未配置';

    final hostText = stripUrlScheme(barkServerUrl);
    final serverSummary = barkKeyConfigured
        ? '$hostText · $barkGroup'
        : '尚未绑定 iPhone Bark 设备';

    final deliveryText = barkLastDeliveryError != null
        ? '上次失败：$barkLastDeliveryError'
        : barkLastDeliveryAtMillis != null
        ? '最近送达：${formatRelayCompactTime(barkLastDeliveryAtMillis!)}'
        : '尚未发送过 Bark 推送';

    final enabledScopes = <(IconData, String)>[
      if (barkPushSms) (Icons.sms_outlined, '短信'),
      if (gatewayAvailable && barkPushCalls) (Icons.phone_in_talk_outlined, '来电'),
      if (gatewayAvailable && barkPushSwitch) (Icons.sim_card_outlined, '切卡'),
      if (gatewayAvailable && barkPushBattery)
        (Icons.battery_alert_outlined, '电量'),
    ];

    return SmsRelayCard(
      accentColor: barkEnabled && barkKeyConfigured ? scheme.primary : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              _ChannelIconBox(
                icon: Icons.notifications_active_outlined,
                active: barkEnabled && barkKeyConfigured,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            'Bark 推送',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        SmsRelayStatusBadge(
                          label: statusLabel,
                          color: statusColor,
                        ),
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'iOS 并行通道 · 支持自建服务',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(color: subtle),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Switch(
                key: const Key('bark_channel_switch'),
                value: barkEnabled,
                onChanged: barkBusy ? null : onBarkToggle,
              ),
            ],
          ),
          const SizedBox(height: 12),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: scheme.surfaceContainerHighest.withValues(alpha: 0.35),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        serverSummary,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w500,
                          color: barkKeyConfigured ? scheme.onSurface : subtle,
                        ),
                      ),
                    ),
                    if (barkKeyConfigured) ...[
                      const SizedBox(width: 8),
                      const _EncryptedChip(label: 'Key 已加密'),
                    ],
                  ],
                ),
                const SizedBox(height: 8),
                if (enabledScopes.isEmpty)
                  Text(
                    '未勾选推送事件',
                    style: theme.textTheme.bodySmall?.copyWith(color: subtle),
                  )
                else
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final scope in enabledScopes)
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: scheme.primary.withValues(alpha: 0.1),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(scope.$1, size: 12, color: scheme.primary),
                              const SizedBox(width: 4),
                              Text(
                                scope.$2,
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: scheme.onSurface,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ],
                          ),
                        ),
                    ],
                  ),
                const SizedBox(height: 6),
                Row(
                  children: [
                    Icon(
                      barkLastDeliveryError != null
                          ? Icons.error_outline_rounded
                          : barkLastDeliveryAtMillis != null
                          ? Icons.check_circle_outline_rounded
                          : Icons.schedule_outlined,
                      size: 14,
                      color: barkLastDeliveryError != null
                          ? kErrorColor
                          : subtle,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        deliveryText,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: barkLastDeliveryError != null
                              ? scheme.error
                              : subtle,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          if (barkError != null) ...[
            const SizedBox(height: 10),
            SmsRelayErrorBanner(message: localizeBarkError(barkError!)),
          ],
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: FilledButton.tonalIcon(
                  key: const Key('bark_edit_button'),
                  onPressed: barkBusy ? null : onEditBark,
                  icon: const Icon(Icons.tune_rounded, size: 17),
                  label: const Text(
                    '编辑配置',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: OutlinedButton.icon(
                  key: const Key('bark_test_button'),
                  onPressed: barkBusy || barkTesting || !barkKeyConfigured
                      ? null
                      : onTestBark,
                  icon: barkTesting
                      ? const SizedBox(
                          width: 15,
                          height: 15,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.send_outlined, size: 17),
                  label: const Text(
                    '测试推送',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _ChannelIconBox extends StatelessWidget {
  const _ChannelIconBox({required this.icon, required this.active});

  final IconData icon;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: 38,
      height: 38,
      decoration: BoxDecoration(
        color: active
            ? scheme.primary.withValues(alpha: 0.16)
            : scheme.surfaceContainerHighest.withValues(alpha: 0.6),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Icon(
        icon,
        size: 20,
        color: active ? scheme.primary : scheme.onSurfaceVariant,
      ),
    );
  }
}

class _EncryptedChip extends StatelessWidget {
  const _EncryptedChip({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: scheme.secondaryContainer.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.lock_outline_rounded,
            size: 11,
            color: scheme.onSecondaryContainer,
          ),
          const SizedBox(width: 3),
          Text(
            label,
            style: Theme.of(context).textTheme.labelSmall?.copyWith(
              fontSize: 10.5,
              color: scheme.onSecondaryContainer,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}
