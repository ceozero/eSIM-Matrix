import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../l10n/app_localizations.dart';
import '../../services/sms_relay_service.dart';
import 'sms_relay_shared.dart';

typedef SavePrimaryChannelCallback = Future<String?> Function({
  required String mode,
  required bool enabled,
  required String endpoint,
  required String telegramChatId,
  required String cfChannelId,
  required String token,
});

typedef DiscoverTelegramChatCallback =
    Future<({TelegramPrivateChat? chat, String? error})> Function(String token);

class PrimaryChannelEditSheet extends StatefulWidget {
  const PrimaryChannelEditSheet({
    super.key,
    required this.initialMode,
    required this.initialEnabled,
    required this.initialEndpoint,
    required this.initialWebhookEndpoint,
    required this.initialTelegramChatId,
    required this.initialCfChannelId,
    required this.webhookTokenConfigured,
    required this.telegramTokenConfigured,
    required this.cfTokenConfigured,
    required this.onSave,
    required this.onClearToken,
    required this.onDiscoverTelegramChat,
  });

  final String initialMode;
  final bool initialEnabled;
  final String initialEndpoint;
  final String initialWebhookEndpoint;
  final String initialTelegramChatId;
  final String initialCfChannelId;
  final bool webhookTokenConfigured;
  final bool telegramTokenConfigured;
  final bool cfTokenConfigured;
  final SavePrimaryChannelCallback onSave;
  final Future<String?> Function() onClearToken;
  final DiscoverTelegramChatCallback onDiscoverTelegramChat;

  @override
  State<PrimaryChannelEditSheet> createState() =>
      _PrimaryChannelEditSheetState();
}

class _PrimaryChannelEditSheetState extends State<PrimaryChannelEditSheet> {
  static const String _defaultCfWorkerUrl =
      'https://nexus-relay.nexus-relay.workers.dev';

  late String _mode;
  late bool _enabled;
  late final TextEditingController _webhookEndpointController;
  late final TextEditingController _cfEndpointController;
  late final TextEditingController _tokenController;
  late final TextEditingController _chatIdController;
  late final TextEditingController _cfChannelController;

  bool _obscureToken = true;
  bool _saving = false;
  bool _discoveringChat = false;
  bool _showTelegramHelp = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _mode = widget.initialMode;
    _enabled = widget.initialEnabled;

    final initialWebhook = widget.initialWebhookEndpoint.trim().isNotEmpty
        ? widget.initialWebhookEndpoint.trim()
        : (widget.initialMode == SmsRelayMode.webhook
              ? widget.initialEndpoint.trim()
              : '');
    final initialCf = widget.initialMode == SmsRelayMode.cfWorker &&
            widget.initialEndpoint.trim().isNotEmpty
        ? widget.initialEndpoint.trim()
        : _defaultCfWorkerUrl;

    _webhookEndpointController = TextEditingController(text: initialWebhook);
    _cfEndpointController = TextEditingController(text: initialCf);
    _tokenController = TextEditingController();
    _chatIdController = TextEditingController(
      text: widget.initialTelegramChatId,
    );
    _cfChannelController = TextEditingController(
      text: widget.initialCfChannelId,
    );
  }

  @override
  void dispose() {
    _webhookEndpointController.dispose();
    _cfEndpointController.dispose();
    _tokenController.dispose();
    _chatIdController.dispose();
    _cfChannelController.dispose();
    super.dispose();
  }

  bool get _tokenConfigured => switch (_mode) {
    SmsRelayMode.telegram => widget.telegramTokenConfigured,
    SmsRelayMode.cfWorker => widget.cfTokenConfigured,
    _ => widget.webhookTokenConfigured,
  };

  void _onModeChanged(String mode) {
    if (mode == _mode) return;
    _tokenController.clear();
    setState(() {
      _mode = mode;
      _error = null;
      if (mode == SmsRelayMode.cfWorker) {
        if (_cfEndpointController.text.trim().isEmpty) {
          _cfEndpointController.text = _defaultCfWorkerUrl;
        }
        if (_cfChannelController.text.trim().isEmpty) {
          _cfChannelController.text = _randomChannelId();
        }
      }
    });
  }

  String _randomChannelId() {
    final random = Random.secure();
    final hex = List.generate(
      8,
      (_) => random.nextInt(16).toRadixString(16),
    ).join();
    return 'ch_$hex';
  }

  void _generateRandomChannel() {
    setState(() {
      _cfChannelController.text = _randomChannelId();
    });
  }

  void _generateRandomSecret() {
    final random = Random.secure();
    final hex = List.generate(
      64,
      (_) => random.nextInt(16).toRadixString(16),
    ).join();
    setState(() {
      _tokenController.text = hex;
      _obscureToken = false;
    });
  }

  String _liveWebUrl() {
    final endpoint = _cfEndpointController.text.trim().replaceAll(
      RegExp(r'/+$'),
      '',
    );
    final channel = _cfChannelController.text.trim();
    final key = _tokenController.text.trim();
    final base = endpoint.isNotEmpty ? endpoint : _defaultCfWorkerUrl;
    if (key.isNotEmpty) {
      return '$base/?channel=$channel#key=$key';
    }
    return '$base/?channel=$channel';
  }

  Future<void> _discoverTelegramChat() async {
    final l10n = AppLocalizations.of(context)!;
    if (_tokenController.text.trim().isEmpty &&
        !widget.telegramTokenConfigured) {
      setState(() => _error = 'token_required');
      return;
    }
    setState(() {
      _discoveringChat = true;
      _error = null;
    });
    final res = await widget.onDiscoverTelegramChat(
      _tokenController.text.trim(),
    );
    if (!mounted) return;
    setState(() => _discoveringChat = false);
    if (res.error != null) {
      setState(() => _error = res.error);
      return;
    }
    final chat = res.chat;
    if (chat == null) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(l10n.smsRelayConfirmPrivateChat),
        content: Text(
          l10n.smsRelayDiscoveredPrivateChat(chat.displayName, chat.chatId),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(l10n.smsRelayUsePrivateChat),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted) {
      setState(() {
        _chatIdController.text = chat.chatId;
        _error = null;
      });
    }
  }

  Future<void> _handleSave() async {
    final l10n = AppLocalizations.of(context)!;
    final isTelegram = _mode == SmsRelayMode.telegram;
    final isCf = _mode == SmsRelayMode.cfWorker;
    final endpoint = isCf
        ? _cfEndpointController.text.trim()
        : _webhookEndpointController.text.trim();
    final telegramChatId = _chatIdController.text.trim();
    final cfChannelId = _cfChannelController.text.trim();

    if (!isTelegram && !SmsRelayService.isSecureEndpoint(endpoint)) {
      setState(() => _error = 'invalid_endpoint');
      return;
    }
    if (isTelegram && telegramChatId.isEmpty) {
      setState(() => _error = 'invalid_chat_id');
      return;
    }
    if (isCf && cfChannelId.isEmpty) {
      setState(() => _error = 'invalid_channel_id');
      return;
    }
    if (isTelegram && telegramChatId != widget.initialTelegramChatId) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text(l10n.smsRelayConfirmPrivateChat),
          content: Text('${l10n.smsRelayPrivacy}\n\nChat ID: $telegramChatId'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: Text(l10n.cancel),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: Text(l10n.save),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
    }

    setState(() {
      _saving = true;
      _error = null;
    });
    final errorCode = await widget.onSave(
      mode: _mode,
      enabled: _enabled,
      endpoint: endpoint,
      telegramChatId: telegramChatId,
      cfChannelId: cfChannelId,
      token: _tokenController.text,
    );
    if (!mounted) return;
    if (errorCode == null) {
      Navigator.pop(context, true);
      return;
    }
    setState(() {
      _saving = false;
      _error = errorCode;
    });
  }

  Future<void> _handleClearToken() async {
    final l10n = AppLocalizations.of(context)!;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(l10n.smsRelayClearToken),
        content: Text(l10n.smsRelayClearTokenConfirm),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(l10n.smsRelayForgetToken),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    final errorCode = await widget.onClearToken();
    if (!mounted) return;
    if (errorCode == null) {
      Navigator.pop(context, true);
      return;
    }
    setState(() {
      _saving = false;
      _error = errorCode;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final l10n = AppLocalizations.of(context)!;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 6, 12, 8),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  '配置主转发通道',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              IconButton(
                onPressed: _saving ? null : () => Navigator.pop(context),
                icon: const Icon(Icons.close_rounded, size: 20),
                tooltip: '关闭',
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
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  title: Text(
                    l10n.smsRelayForwardingEnabled,
                    style: theme.textTheme.bodyLarge?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  value: _enabled,
                  onChanged: _saving
                      ? null
                      : (v) => setState(() => _enabled = v),
                ),
                const SizedBox(height: 10),
                SizedBox(
                  width: double.infinity,
                  child: SegmentedButton<String>(
                    key: const Key('primary_mode_selector'),
                    showSelectedIcon: false,
                    segments: const [
                      ButtonSegment<String>(
                        value: SmsRelayMode.webhook,
                        label: Text(
                          'Webhook',
                          maxLines: 1,
                          softWrap: false,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      ButtonSegment<String>(
                        value: SmsRelayMode.telegram,
                        label: Text(
                          'Telegram',
                          maxLines: 1,
                          softWrap: false,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      ButtonSegment<String>(
                        value: SmsRelayMode.cfWorker,
                        label: Text(
                          'CF 隧道',
                          maxLines: 1,
                          softWrap: false,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                    selected: {_mode},
                    onSelectionChanged: _saving
                        ? null
                        : (selection) => _onModeChanged(selection.first),
                  ),
                ),
                const SizedBox(height: 14),
                if (_mode == SmsRelayMode.webhook) ...[
                  TextField(
                    key: const Key('webhook_endpoint_field'),
                    controller: _webhookEndpointController,
                    keyboardType: TextInputType.url,
                    autocorrect: false,
                    textInputAction: TextInputAction.next,
                    decoration: InputDecoration(
                      labelText: l10n.smsRelayEndpoint,
                      hintText: l10n.smsRelayEndpointHint,
                      helperText: '公网需 HTTPS，局域网 / Tailscale 支持 HTTP',
                    ),
                  ),
                  const SizedBox(height: 12),
                ] else if (_mode == SmsRelayMode.cfWorker) ...[
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: scheme.primaryContainer.withValues(alpha: 0.22),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: scheme.primary.withValues(alpha: 0.25),
                      ),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(
                          Icons.shield_outlined,
                          size: 18,
                          color: scheme.primary,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            '端到端 AES-256-GCM 加密，Worker 仅作盲中继，浏览器打开专属看板链接即可解密接码。',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                              height: 1.4,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _cfEndpointController,
                    keyboardType: TextInputType.url,
                    autocorrect: false,
                    decoration: const InputDecoration(
                      labelText: 'Cloudflare Worker 节点地址',
                      hintText: _defaultCfWorkerUrl,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _cfChannelController,
                          autocorrect: false,
                          decoration: const InputDecoration(
                            labelText: '通道 ID (Channel ID)',
                            hintText: 'ch_abc12345',
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: FilledButton.tonal(
                          onPressed: _saving ? null : _generateRandomChannel,
                          child: const Text('随机'),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                ] else ...[
                  InkWell(
                    borderRadius: BorderRadius.circular(10),
                    onTap: () =>
                        setState(() => _showTelegramHelp = !_showTelegramHelp),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 9,
                      ),
                      decoration: BoxDecoration(
                        color: scheme.surfaceContainerHighest.withValues(
                          alpha: 0.4,
                        ),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Icon(
                                Icons.help_outline_rounded,
                                size: 16,
                                color: scheme.primary,
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  'Telegram Bot 创建与私聊/群组说明',
                                  style: theme.textTheme.labelMedium?.copyWith(
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                              Icon(
                                _showTelegramHelp
                                    ? Icons.expand_less
                                    : Icons.expand_more,
                                size: 18,
                                color: scheme.onSurfaceVariant,
                              ),
                            ],
                          ),
                          if (_showTelegramHelp) ...[
                            const SizedBox(height: 8),
                            Text(
                              l10n.smsRelayTelegramSetupHelp,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: scheme.onSurfaceVariant,
                                height: 1.45,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                ],
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: TextField(
                        key: const Key('primary_token_field'),
                        controller: _tokenController,
                        obscureText: _obscureToken,
                        autocorrect: false,
                        enableSuggestions: false,
                        textInputAction: _mode == SmsRelayMode.telegram
                            ? TextInputAction.next
                            : TextInputAction.done,
                        decoration: InputDecoration(
                          labelText: _mode == SmsRelayMode.telegram
                              ? l10n.smsRelayBotToken
                              : _mode == SmsRelayMode.cfWorker
                              ? '隧道加密密钥 (AES-256)'
                              : l10n.smsRelayToken,
                          hintText: _tokenConfigured
                              ? (_mode == SmsRelayMode.cfWorker
                                    ? '已加密保存，留空保持原密钥'
                                    : l10n.smsRelayTokenHint)
                              : null,
                          helperText: _tokenConfigured
                              ? (_mode == SmsRelayMode.telegram
                                    ? l10n.smsRelayTelegramTokenStored
                                    : _mode == SmsRelayMode.cfWorker
                                    ? '密钥已由 Android Keystore 硬件加密保存'
                                    : l10n.smsRelayTokenStored)
                              : null,
                          suffixIcon: IconButton(
                            tooltip: _obscureToken ? '显示' : '隐藏',
                            onPressed: () =>
                                setState(() => _obscureToken = !_obscureToken),
                            icon: Icon(
                              _obscureToken
                                  ? Icons.visibility_outlined
                                  : Icons.visibility_off_outlined,
                              size: 18,
                            ),
                          ),
                        ),
                      ),
                    ),
                    if (_mode == SmsRelayMode.cfWorker) ...[
                      const SizedBox(width: 8),
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: FilledButton.tonal(
                          onPressed: _saving ? null : _generateRandomSecret,
                          child: const Text('生成'),
                        ),
                      ),
                    ],
                  ],
                ),
                if (_mode == SmsRelayMode.telegram) ...[
                  const SizedBox(height: 12),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _chatIdController,
                          readOnly: _saving,
                          keyboardType: const TextInputType.numberWithOptions(
                            signed: true,
                          ),
                          autocorrect: false,
                          decoration: const InputDecoration(
                            labelText: 'Chat ID（群组/频道为负数）',
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: OutlinedButton.icon(
                          onPressed: _saving || _discoveringChat
                              ? null
                              : _discoverTelegramChat,
                          icon: _discoveringChat
                              ? const SizedBox(
                                  width: 14,
                                  height: 14,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : const Icon(
                                  Icons.person_search_outlined,
                                  size: 17,
                                ),
                          label: const Text('查找'),
                        ),
                      ),
                    ],
                  ),
                ],
                if (_mode == SmsRelayMode.cfWorker) ...[
                  const SizedBox(height: 12),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: scheme.surfaceContainerHighest.withValues(
                        alpha: 0.4,
                      ),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '专属接码看板链接',
                          style: theme.textTheme.labelMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          _liveWebUrl(),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            fontFamily: 'monospace',
                            color: scheme.primary,
                          ),
                        ),
                        const SizedBox(height: 10),
                        Row(
                          children: [
                            Expanded(
                              child: OutlinedButton.icon(
                                onPressed: () {
                                  Clipboard.setData(
                                    ClipboardData(text: _liveWebUrl()),
                                  );
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    const SnackBar(
                                      content: Text('已复制接码看板链接'),
                                    ),
                                  );
                                },
                                icon: const Icon(Icons.copy_rounded, size: 15),
                                label: const Text('复制链接'),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: OutlinedButton.icon(
                                onPressed: () async {
                                  final uri = Uri.tryParse(_liveWebUrl());
                                  if (uri != null) {
                                    await launchUrl(
                                      uri,
                                      mode: LaunchMode.externalApplication,
                                    );
                                  }
                                },
                                icon: const Icon(
                                  Icons.open_in_browser_rounded,
                                  size: 15,
                                ),
                                label: const Text('打开看板'),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
                if (_error != null) ...[
                  const SizedBox(height: 12),
                  SmsRelayErrorBanner(
                    message: localizeSmsRelayError(_error!, _mode, l10n),
                  ),
                ],
              ],
            ),
          ),
        ),
        const Divider(height: 1),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
          child: Row(
            children: [
              if (_tokenConfigured) ...[
                TextButton.icon(
                  onPressed: _saving ? null : _handleClearToken,
                  icon: Icon(
                    Icons.delete_outline_rounded,
                    size: 18,
                    color: scheme.error,
                  ),
                  label: Text(
                    '清除凭据',
                    style: TextStyle(color: scheme.error),
                  ),
                ),
                const SizedBox(width: 8),
              ],
              Expanded(
                child: FilledButton.icon(
                  key: const Key('primary_sheet_save_button'),
                  onPressed: _saving ? null : _handleSave,
                  icon: _saving
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.save_outlined, size: 18),
                  label: Text(l10n.smsRelaySave),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
