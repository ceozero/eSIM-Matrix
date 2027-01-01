import 'package:flutter/material.dart';

import '../../l10n/app_localizations.dart';
import '../../services/sms_relay_service.dart';
import '../../settings/app_settings.dart';
import '../glass/glass_surface.dart';

enum SmsRelaySection { channels, history, gateway }

/// Applies compact form & button spacing scoped to the SMS Relay surface so
/// narrow screens (e.g. 360dp) never wrap button labels into tall blocks or
/// inflate TextFields to 64px+.
ThemeData smsRelayCompactTheme(ThemeData base) {
  final isDark = base.brightness == Brightness.dark;
  final scheme = base.colorScheme;
  final subtleBorder = isDark
      ? scheme.primary.withValues(alpha: 0.18)
      : Colors.black.withValues(alpha: 0.12);

  return base.copyWith(
    inputDecorationTheme: base.inputDecorationTheme.copyWith(
      isDense: true,
      filled: true,
      fillColor: isDark
          ? scheme.surfaceContainerHighest.withValues(alpha: 0.45)
          : scheme.surfaceContainerHighest.withValues(alpha: 0.55),
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
      helperMaxLines: 2,
      errorMaxLines: 2,
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: subtleBorder),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: subtleBorder),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: scheme.primary, width: 1.6),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
        minimumSize: const Size(0, 40),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        textStyle: base.textTheme.labelLarge?.copyWith(
          fontWeight: FontWeight.w600,
          fontSize: 13.5,
        ),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
        minimumSize: const Size(0, 40),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        side: BorderSide(
          color: isDark
              ? scheme.primary.withValues(alpha: 0.32)
              : scheme.outlineVariant,
        ),
        textStyle: base.textTheme.labelLarge?.copyWith(
          fontWeight: FontWeight.w600,
          fontSize: 13.5,
        ),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        minimumSize: const Size(0, 36),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        textStyle: base.textTheme.labelLarge?.copyWith(
          fontWeight: FontWeight.w600,
          fontSize: 13,
        ),
      ),
    ),
    segmentedButtonTheme: SegmentedButtonThemeData(
      style: ButtonStyle(
        visualDensity: VisualDensity.compact,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        padding: const WidgetStatePropertyAll(
          EdgeInsets.symmetric(horizontal: 6, vertical: 10),
        ),
        shape: WidgetStatePropertyAll(
          RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        ),
        textStyle: WidgetStatePropertyAll(
          base.textTheme.labelMedium?.copyWith(
            fontWeight: FontWeight.w600,
            fontSize: 12.5,
          ),
        ),
      ),
    ),
  );
}

class SmsRelayCard extends StatelessWidget {
  const SmsRelayCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(16),
    this.color,
    this.accentColor,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final Color? color;
  final Color? accentColor;

  @override
  Widget build(BuildContext context) {
    final glass = AppSettings().enableGlassUi;
    if (glass) {
      return GlassCard(
        radius: 18,
        padding: padding,
        accentColor: accentColor,
        child: child,
      );
    }
    return Card(
      color: color,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: accentColor != null
            ? BorderSide(color: accentColor!.withValues(alpha: 0.35))
            : BorderSide.none,
      ),
      child: Padding(padding: padding, child: child),
    );
  }
}

class SmsRelayStatusBadge extends StatelessWidget {
  const SmsRelayStatusBadge({
    super.key,
    required this.label,
    required this.color,
    this.showDot = true,
  });

  final String label;
  final Color color;
  final bool showDot;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: color.withValues(alpha: 0.3)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (showDot) ...[
            Container(
              width: 6,
              height: 6,
              decoration: BoxDecoration(color: color, shape: BoxShape.circle),
            ),
            const SizedBox(width: 5),
          ],
          Text(
            label,
            style: Theme.of(context).textTheme.labelSmall?.copyWith(
              color: color,
              fontWeight: FontWeight.w600,
              fontSize: 11,
            ),
          ),
        ],
      ),
    );
  }
}

class SmsRelayErrorBanner extends StatelessWidget {
  const SmsRelayErrorBanner({super.key, required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: scheme.errorContainer.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: scheme.error.withValues(alpha: 0.4)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.error_outline_rounded, size: 18, color: scheme.error),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: scheme.onSurface,
                height: 1.4,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

Future<T?> showSmsRelaySheet<T>({
  required BuildContext context,
  required WidgetBuilder builder,
}) {
  final parentTheme = Theme.of(context);
  final compact = smsRelayCompactTheme(parentTheme);
  final isDark = parentTheme.brightness == Brightness.dark;
  final sheetBg = isDark
      ? const Color(0xFF0F172A)
      : parentTheme.colorScheme.surface;

  return showModalBottomSheet<T>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: sheetBg,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
    ),
    builder: (sheetContext) {
      return Theme(
        data: compact,
        child: Padding(
          padding: EdgeInsets.only(
            bottom: MediaQuery.of(sheetContext).viewInsets.bottom,
          ),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.of(sheetContext).size.height * 0.88,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const SizedBox(height: 10),
                Container(
                  width: 36,
                  height: 4,
                  decoration: BoxDecoration(
                    color: parentTheme.colorScheme.onSurfaceVariant.withValues(
                      alpha: 0.35,
                    ),
                    borderRadius: BorderRadius.circular(999),
                  ),
                ),
                const SizedBox(height: 4),
                Flexible(child: builder(sheetContext)),
              ],
            ),
          ),
        ),
      );
    },
  );
}

String formatRelayFullTime(int millis) {
  if (millis <= 0) return '';
  final dt = DateTime.fromMillisecondsSinceEpoch(millis).toLocal();
  String two(int n) => n.toString().padLeft(2, '0');
  return '${dt.year}-${two(dt.month)}-${two(dt.day)} '
      '${two(dt.hour)}:${two(dt.minute)}:${two(dt.second)}';
}

String formatRelayCompactTime(int millis) {
  if (millis <= 0) return '';
  final dt = DateTime.fromMillisecondsSinceEpoch(millis).toLocal();
  final now = DateTime.now();
  String two(int n) => n.toString().padLeft(2, '0');
  final sameDay =
      dt.year == now.year && dt.month == now.month && dt.day == now.day;
  if (sameDay) {
    return '${two(dt.hour)}:${two(dt.minute)}';
  }
  return '${two(dt.month)}-${two(dt.day)} ${two(dt.hour)}:${two(dt.minute)}';
}

String maskRelaySecret(String value) {
  final trimmed = value.trim();
  if (trimmed.isEmpty) return '';
  if (trimmed.length <= 6) return '••••••';
  return '••••••${trimmed.substring(trimmed.length - 4)}';
}

String stripUrlScheme(String url) {
  final trimmed = url.trim();
  if (trimmed.startsWith('https://')) return trimmed.substring(8);
  if (trimmed.startsWith('http://')) return trimmed.substring(7);
  return trimmed;
}

String primaryModeTitle(String mode, AppLocalizations l10n) => switch (mode) {
  SmsRelayMode.telegram => l10n.smsRelayTelegram,
  SmsRelayMode.cfWorker => 'Cloudflare 加密隧道',
  _ => l10n.smsRelayWebhook,
};

String primaryModeShortLabel(String mode) => switch (mode) {
  SmsRelayMode.telegram => 'Telegram',
  SmsRelayMode.cfWorker => 'CF 隧道',
  _ => 'Webhook',
};

IconData primaryModeIcon(String mode) => switch (mode) {
  SmsRelayMode.telegram => Icons.send_outlined,
  SmsRelayMode.cfWorker => Icons.enhanced_encryption_outlined,
  _ => Icons.webhook_outlined,
};

String historyModeBadgeLabel(String mode) => switch (mode) {
  SmsRelayMode.telegram => 'Telegram',
  SmsRelayMode.cfWorker => 'CF 隧道',
  SmsRelayMode.bark => 'Bark',
  _ => 'Webhook',
};

String mapSmsRelayPlatformError(String code) {
  if (code.startsWith('http_')) return code;
  return switch (code) {
    'invalid_endpoint' || 'https_required' => 'invalid_endpoint',
    'token_required' ||
    'telegram_config_required' ||
    'webhook_config_required' ||
    'cf_config_required' => 'token_required',
    'invalid_chat_id' => 'invalid_chat_id',
    'invalid_channel_id' => 'invalid_channel_id',
    'invalid_cf_secret' => 'invalid_cf_secret',
    'permission_required' => 'permission_required',
    'private_chat_not_found' => 'private_chat_not_found',
    'network_error' => 'network_error',
    'invalid_bot_token' ||
    'telegram_api_error' ||
    'telegram_api_rejected' ||
    'telegram_invalid_response' ||
    'telegram_network_error' ||
    'telegram_response_too_large' ||
    'telegram_transport_error' ||
    'telegram_unavailable' => 'telegram_request_failed',
    _ => 'settings_unavailable',
  };
}

String localizeSmsRelayError(
  String code,
  String mode,
  AppLocalizations l10n,
) {
  if (code.startsWith('http_')) {
    return '目标接口返回 HTTP ${code.substring(5)}，请检查服务端配置或鉴权令牌。';
  }
  return switch (code) {
    'invalid_endpoint' => l10n.smsRelayInvalidEndpoint,
    'token_required' =>
      mode == SmsRelayMode.telegram
          ? l10n.smsRelayBotTokenRequired
          : mode == SmsRelayMode.cfWorker
          ? '请输入或生成 256 位隧道加密密钥'
          : l10n.smsRelayTokenRequired,
    'invalid_channel_id' => '请输入有效的通道 ID（4~64 位字母数字或下划线）',
    'invalid_cf_secret' => '隧道密钥格式无效，请提供 64 位 Hex 或 32 字节 Base64 密钥',
    'invalid_chat_id' => l10n.smsRelayInvalidPrivateChat,
    'private_chat_not_found' => l10n.smsRelayPrivateChatNotFound,
    'telegram_request_failed' => l10n.smsRelayTelegramRequestFailed,
    'network_error' => '网络请求失败，请检查设备网络与目标节点可达性。',
    'permission_required' ||
    'permission_denied' => l10n.smsRelayPermissionDenied,
    _ => l10n.smsRelaySettingsFailed,
  };
}

String localizeBarkError(String code) => switch (code) {
  'invalid_endpoint' || 'https_required' =>
    'Bark 地址无效：公网需使用 https://，内网 / Tailscale 可用 http://，官方地址请勿在服务器框拼接 Key',
  'bark_key_required' || 'bark_config_required' =>
    '请填写 Bark Device Key（更换服务器地址时也需重新提供新 Key），或切换到「完整链接导入」',
  'bark_input_conflict' => '「完整链接导入」与手动填写 Device Key 不能同时输入',
  'invalid_bark_key' => 'Bark Device Key 格式无效，请检查是否包含多余空格或斜杠',
  'permission_denied' => '请先授予短信接收权限以启用短信 Bark 推送',
  'call_permission_denied' => '请先授予读取电话状态权限以启用来电 Bark 推送',
  'bark_invalid_response' || 'bark_incomplete_response' =>
    'Bark 服务器返回了无效或不完整的响应，请确认地址为有效的 Bark 服务端',
  'network_error' => '连接 Bark 服务器失败，请检查网络或自建服务地址',
  _ => 'Bark 操作失败 ($code)',
};
