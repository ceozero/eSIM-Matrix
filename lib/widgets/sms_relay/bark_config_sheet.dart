import 'package:flutter/material.dart';

import '../../services/sms_relay_service.dart';
import 'sms_relay_shared.dart';

typedef SaveBarkConfigCallback = Future<String?> Function({
  required bool enabled,
  required bool importByFullUrl,
  required String fullUrl,
  required String serverUrl,
  required String deviceKey,
  required String group,
  required bool pushSms,
  required bool pushCalls,
  required bool pushSwitch,
  required bool pushBattery,
});

class BarkConfigEditSheet extends StatefulWidget {
  const BarkConfigEditSheet({
    super.key,
    required this.initialEnabled,
    required this.initialServerUrl,
    required this.initialGroup,
    required this.keyConfigured,
    required this.initialPushSms,
    required this.initialPushCalls,
    required this.initialPushSwitch,
    required this.initialPushBattery,
    required this.gatewayAvailable,
    required this.onSave,
    required this.onClear,
  });

  final bool initialEnabled;
  final String initialServerUrl;
  final String initialGroup;
  final bool keyConfigured;
  final bool initialPushSms;
  final bool initialPushCalls;
  final bool initialPushSwitch;
  final bool initialPushBattery;
  final bool gatewayAvailable;
  final SaveBarkConfigCallback onSave;
  final Future<String?> Function() onClear;

  @override
  State<BarkConfigEditSheet> createState() => _BarkConfigEditSheetState();
}

class _BarkConfigEditSheetState extends State<BarkConfigEditSheet> {
  late bool _enabled;
  late bool _importByFullUrl;
  late bool _pushSms;
  late bool _pushCalls;
  late bool _pushSwitch;
  late bool _pushBattery;

  late final TextEditingController _fullUrlController;
  late final TextEditingController _serverUrlController;
  late final TextEditingController _deviceKeyController;
  late final TextEditingController _groupController;

  bool _obscureSecret = true;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _enabled = widget.initialEnabled;
    // Configured users usually review/adjust server or scopes -> default manual.
    // Unconfigured users benefit most from 1-paste full-link import.
    _importByFullUrl = !widget.keyConfigured;
    _pushSms = widget.initialPushSms;
    _pushCalls = widget.initialPushCalls;
    _pushSwitch = widget.initialPushSwitch;
    _pushBattery = widget.initialPushBattery;

    _fullUrlController = TextEditingController();
    _serverUrlController = TextEditingController(text: widget.initialServerUrl);
    _deviceKeyController = TextEditingController();
    _groupController = TextEditingController(text: widget.initialGroup);
  }

  @override
  void dispose() {
    _fullUrlController.dispose();
    _serverUrlController.dispose();
    _deviceKeyController.dispose();
    _groupController.dispose();
    super.dispose();
  }

  Future<void> _handleSave() async {
    final fullUrl = _fullUrlController.text.trim();
    final serverUrl = _serverUrlController.text.trim();
    final deviceKey = _deviceKeyController.text.trim();
    final group = _groupController.text.trim();

    if (_importByFullUrl) {
      if (fullUrl.isEmpty) {
        if (!widget.keyConfigured) {
          setState(() => _error = 'bark_key_required');
          return;
        }
      } else if (!SmsRelayService.isValidBarkFullUrl(fullUrl)) {
        setState(() => _error = 'invalid_endpoint');
        return;
      }
    } else {
      if (serverUrl.isNotEmpty &&
          !SmsRelayService.isValidBarkServerUrl(serverUrl)) {
        setState(() => _error = 'invalid_endpoint');
        return;
      }
      if (!widget.keyConfigured && deviceKey.isEmpty) {
        setState(() => _error = 'bark_key_required');
        return;
      }
    }

    setState(() {
      _saving = true;
      _error = null;
    });
    final errorCode = await widget.onSave(
      enabled: _enabled,
      importByFullUrl: _importByFullUrl && fullUrl.isNotEmpty,
      fullUrl: fullUrl,
      serverUrl: serverUrl,
      deviceKey: deviceKey,
      group: group,
      pushSms: _pushSms,
      pushCalls: _pushCalls,
      pushSwitch: _pushSwitch,
      pushBattery: _pushBattery,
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

  Future<void> _handleClear() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('清除 Bark 配置'),
        content: const Text('确定要移除已加密保存的 Bark Device Key 并关闭 Bark 推送吗？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('确认清除'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() {
      _saving = true;
      _error = null;
    });
    final errorCode = await widget.onClear();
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

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 6, 12, 8),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  '配置 Bark 推送',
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
                    '启用 Bark 并行推送',
                    style: theme.textTheme.bodyLarge?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  subtitle: Text(
                    '可独立运行，也可与主通道同时推送至 iPhone',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  value: _enabled,
                  onChanged: _saving
                      ? null
                      : (v) => setState(() => _enabled = v),
                ),
                const SizedBox(height: 12),
                SizedBox(
                  width: double.infinity,
                  child: SegmentedButton<bool>(
                    key: const Key('bark_input_mode_selector'),
                    showSelectedIcon: false,
                    segments: const [
                      ButtonSegment<bool>(
                        value: true,
                        label: Text('完整链接导入', maxLines: 1),
                      ),
                      ButtonSegment<bool>(
                        value: false,
                        label: Text('手动填写', maxLines: 1),
                      ),
                    ],
                    selected: {_importByFullUrl},
                    onSelectionChanged: _saving
                        ? null
                        : (selection) => setState(() {
                            _importByFullUrl = selection.first;
                            _error = null;
                          }),
                  ),
                ),
                const SizedBox(height: 14),
                if (_importByFullUrl)
                  TextField(
                    key: const Key('bark_full_url_field'),
                    controller: _fullUrlController,
                    obscureText: _obscureSecret,
                    autocorrect: false,
                    enableSuggestions: false,
                    textInputAction: TextInputAction.next,
                    decoration: InputDecoration(
                      labelText: '完整 Bark 链接',
                      hintText: 'https://bark.example.com/subpath/MyKey',
                      helperText: '自动拆分末段为加密 Key 并保留自建前缀。',
                      suffixIcon: IconButton(
                        tooltip: _obscureSecret ? '显示' : '隐藏',
                        onPressed: () =>
                            setState(() => _obscureSecret = !_obscureSecret),
                        icon: Icon(
                          _obscureSecret
                              ? Icons.visibility_outlined
                              : Icons.visibility_off_outlined,
                          size: 18,
                        ),
                      ),
                    ),
                  )
                else ...[
                  TextField(
                    key: const Key('bark_server_url_field'),
                    controller: _serverUrlController,
                    keyboardType: TextInputType.url,
                    autocorrect: false,
                    textInputAction: TextInputAction.next,
                    decoration: const InputDecoration(
                      labelText: 'Bark 服务器基础地址',
                      hintText: 'https://api.day.app',
                      helperText: '公网需 HTTPS，局域网 / Tailscale 支持 HTTP；不含 Key。',
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    key: const Key('bark_device_key_field'),
                    controller: _deviceKeyController,
                    obscureText: _obscureSecret,
                    autocorrect: false,
                    enableSuggestions: false,
                    textInputAction: TextInputAction.next,
                    decoration: InputDecoration(
                      labelText: 'Bark Device Key',
                      hintText: widget.keyConfigured
                          ? '已加密保存，留空保留原 Key'
                          : '从 iOS Bark App 复制的 Device Key',
                      helperText: widget.keyConfigured
                          ? '更换服务器地址时需重新提供新 Key。'
                          : null,
                      suffixIcon: IconButton(
                        tooltip: _obscureSecret ? '显示' : '隐藏',
                        onPressed: () =>
                            setState(() => _obscureSecret = !_obscureSecret),
                        icon: Icon(
                          _obscureSecret
                              ? Icons.visibility_outlined
                              : Icons.visibility_off_outlined,
                          size: 18,
                        ),
                      ),
                    ),
                  ),
                ],
                const SizedBox(height: 12),
                TextField(
                  controller: _groupController,
                  autocorrect: false,
                  textInputAction: TextInputAction.done,
                  decoration: const InputDecoration(
                    labelText: '通知分组前缀（选填）',
                    hintText: 'eSIM-Matrix',
                  ),
                ),
                const SizedBox(height: 16),
                Text(
                  '推送事件范围',
                  style: theme.textTheme.labelLarge?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 8),
                _buildScopeGrid(context),
                if (_error != null) ...[
                  const SizedBox(height: 12),
                  SmsRelayErrorBanner(message: localizeBarkError(_error!)),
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
              if (widget.keyConfigured) ...[
                TextButton.icon(
                  onPressed: _saving ? null : _handleClear,
                  icon: Icon(
                    Icons.delete_outline_rounded,
                    size: 18,
                    color: scheme.error,
                  ),
                  label: Text('清除', style: TextStyle(color: scheme.error)),
                ),
                const SizedBox(width: 8),
              ],
              Expanded(
                child: FilledButton.icon(
                  key: const Key('bark_sheet_save_button'),
                  onPressed: _saving ? null : _handleSave,
                  icon: _saving
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.save_outlined, size: 18),
                  label: const Text('保存配置'),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildScopeGrid(BuildContext context) {
    final tiles = <Widget>[
      _ScopeToggleTile(
        icon: Icons.sms_outlined,
        label: '短信 · OTP 复制',
        selected: _pushSms,
        enabled: !_saving,
        onTap: () => setState(() => _pushSms = !_pushSms),
      ),
      if (widget.gatewayAvailable) ...[
        _ScopeToggleTile(
          icon: Icons.phone_in_talk_outlined,
          label: '来电振铃',
          selected: _pushCalls,
          enabled: !_saving,
          onTap: () => setState(() => _pushCalls = !_pushCalls),
        ),
        _ScopeToggleTile(
          icon: Icons.sim_card_outlined,
          label: '切卡 / 回滚',
          selected: _pushSwitch,
          enabled: !_saving,
          onTap: () => setState(() => _pushSwitch = !_pushSwitch),
        ),
        _ScopeToggleTile(
          icon: Icons.battery_alert_outlined,
          label: '电量 / 高温',
          selected: _pushBattery,
          enabled: !_saving,
          onTap: () => setState(() => _pushBattery = !_pushBattery),
        ),
      ],
    ];

    return LayoutBuilder(
      builder: (context, constraints) {
        final itemWidth = (constraints.maxWidth - 8) / 2;
        return Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final tile in tiles)
              SizedBox(width: itemWidth, child: tile),
          ],
        );
      },
    );
  }
}

class _ScopeToggleTile extends StatelessWidget {
  const _ScopeToggleTile({
    required this.icon,
    required this.label,
    required this.selected,
    required this.enabled,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final bool selected;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Material(
      color: selected
          ? scheme.primary.withValues(alpha: 0.14)
          : scheme.surfaceContainerHighest.withValues(alpha: 0.35),
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        onTap: enabled ? onTap : null,
        borderRadius: BorderRadius.circular(12),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: selected
                  ? scheme.primary.withValues(alpha: 0.55)
                  : scheme.outlineVariant.withValues(alpha: 0.35),
            ),
          ),
          child: Row(
            children: [
              Icon(
                icon,
                size: 16,
                color: selected ? scheme.primary : scheme.onSurfaceVariant,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelMedium?.copyWith(
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                    color: selected ? scheme.onSurface : scheme.onSurfaceVariant,
                  ),
                ),
              ),
              Icon(
                selected
                    ? Icons.check_circle_rounded
                    : Icons.radio_button_unchecked_rounded,
                size: 16,
                color: selected
                    ? scheme.primary
                    : scheme.onSurfaceVariant.withValues(alpha: 0.5),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
