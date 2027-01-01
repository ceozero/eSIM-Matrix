import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../services/sms_relay_service.dart';
import '../../theme/app_theme.dart';
import 'sms_relay_shared.dart';

class SmsRelayHistoryTab extends StatefulWidget {
  const SmsRelayHistoryTab({
    super.key,
    required this.history,
    required this.onRefresh,
    required this.onClearAll,
    required this.onDeleteItem,
    required this.onRetryFailed,
  });

  final List<SmsHistoryEntry> history;
  final Future<void> Function() onRefresh;
  final Future<void> Function() onClearAll;
  final Future<void> Function(String id) onDeleteItem;
  final Future<void> Function({String? id}) onRetryFailed;

  @override
  State<SmsRelayHistoryTab> createState() => _SmsRelayHistoryTabState();
}

class _SmsRelayHistoryTabState extends State<SmsRelayHistoryTab> {
  bool _onlyFailed = false;
  bool _retryingAll = false;
  String? _retryingId;

  Future<void> _handleRetry({String? id}) async {
    setState(() {
      if (id == null) {
        _retryingAll = true;
      } else {
        _retryingId = id;
      }
    });
    try {
      await widget.onRetryFailed(id: id);
    } finally {
      if (mounted) {
        setState(() {
          if (id == null) {
            _retryingAll = false;
          } else if (_retryingId == id) {
            _retryingId = null;
          }
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final failedCount = widget.history.where((e) => !e.delivered).length;
    final visible = _onlyFailed
        ? widget.history.where((e) => !e.delivered).toList(growable: false)
        : widget.history;

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 2, 12, 8),
          child: Row(
            children: [
              Expanded(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      _FilterPill(
                        label: '全部 (${widget.history.length})',
                        selected: !_onlyFailed,
                        onTap: () => setState(() => _onlyFailed = false),
                      ),
                      const SizedBox(width: 8),
                      _FilterPill(
                        label: '失败 ($failedCount)',
                        selected: _onlyFailed,
                        accentColor: failedCount > 0 ? kErrorColor : null,
                        onTap: () => setState(() => _onlyFailed = true),
                      ),
                    ],
                  ),
                ),
              ),
              if (failedCount > 0)
                TextButton.icon(
                  onPressed: _retryingAll ? null : () => _handleRetry(),
                  icon: _retryingAll
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.replay_rounded, size: 16),
                  label: const Text('补发失败'),
                ),
              if (widget.history.isNotEmpty)
                IconButton(
                  tooltip: '清空记录',
                  onPressed: widget.onClearAll,
                  icon: Icon(
                    Icons.delete_sweep_outlined,
                    size: 20,
                    color: scheme.error,
                  ),
                ),
            ],
          ),
        ),
        Expanded(
          child: RefreshIndicator(
            onRefresh: widget.onRefresh,
            child: visible.isEmpty
                ? ListView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                    children: [
                      SmsRelayCard(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 20,
                          vertical: 28,
                        ),
                        child: Column(
                          children: [
                            Icon(
                              _onlyFailed
                                  ? Icons.check_circle_outline_rounded
                                  : Icons.inbox_outlined,
                              size: 36,
                              color: _onlyFailed
                                  ? kSuccessColor
                                  : scheme.onSurfaceVariant,
                            ),
                            const SizedBox(height: 10),
                            Text(
                              _onlyFailed ? '没有投递失败的记录' : '暂无短信转发记录',
                              style: theme.textTheme.titleSmall?.copyWith(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              _onlyFailed
                                  ? '所有近期短信均已成功投递。'
                                  : '收到新短信或发送测试消息后，这里会展示发件人、接收卡槽与验证码快捷复制。',
                              textAlign: TextAlign.center,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: scheme.onSurfaceVariant,
                                height: 1.45,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  )
                : ListView.separated(
                    physics: const AlwaysScrollableScrollPhysics(),
                    padding: const EdgeInsets.fromLTRB(16, 2, 16, 24),
                    itemCount: visible.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 10),
                    itemBuilder: (context, index) =>
                        _buildHistoryItemCard(context, visible[index]),
                  ),
          ),
        ),
      ],
    );
  }

  Widget _buildHistoryItemCard(BuildContext context, SmsHistoryEntry item) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final subtle = scheme.onSurfaceVariant;
    final slotLabel = item.slotIndex != null
        ? 'SIM ${item.slotIndex! + 1}'
        : null;
    final originParts = <String>[?slotLabel, ?item.carrierName];
    final originText = originParts.isEmpty ? '本机接收' : originParts.join(' · ');
    final timeText = formatRelayCompactTime(item.receivedAtMillis);
    final isRetrying = _retryingId == item.id;

    return SmsRelayCard(
      padding: const EdgeInsets.all(14),
      accentColor: item.delivered ? null : kErrorColor,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  item.sender,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              SmsRelayStatusBadge(
                label: item.delivered
                    ? historyModeBadgeLabel(item.mode)
                    : '投递失败',
                color: item.delivered ? kSuccessColor : kErrorColor,
              ),
            ],
          ),
          const SizedBox(height: 3),
          Text(
            timeText.isEmpty ? originText : '$originText · $timeText',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodySmall?.copyWith(color: subtle),
          ),
          if (item.otp != null && item.otp!.isNotEmpty) ...[
            const SizedBox(height: 10),
            Material(
              color: scheme.primary.withValues(alpha: 0.13),
              borderRadius: BorderRadius.circular(12),
              child: InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: () {
                  Clipboard.setData(ClipboardData(text: item.otp!));
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(content: Text('已复制验证码：${item.otp}')),
                  );
                },
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 9,
                  ),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: scheme.primary.withValues(alpha: 0.35),
                    ),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.key_rounded, size: 17, color: scheme.primary),
                      const SizedBox(width: 8),
                      Text(
                        '验证码',
                        style: theme.textTheme.labelMedium?.copyWith(
                          color: subtle,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          item.otp!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontFamily: 'monospace',
                            fontWeight: FontWeight.w700,
                            letterSpacing: 1.4,
                            color: scheme.primary,
                          ),
                        ),
                      ),
                      Icon(
                        Icons.copy_rounded,
                        size: 16,
                        color: scheme.primary,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
          const SizedBox(height: 10),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: scheme.surfaceContainerHighest.withValues(alpha: 0.38),
              borderRadius: BorderRadius.circular(10),
            ),
            child: SelectableText(
              item.body,
              style: theme.textTheme.bodyMedium?.copyWith(height: 1.45),
            ),
          ),
          if (!item.delivered && item.errorCode != null) ...[
            const SizedBox(height: 6),
            Text(
              '失败原因：${item.errorCode}',
              style: theme.textTheme.bodySmall?.copyWith(color: scheme.error),
            ),
          ],
          const SizedBox(height: 6),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              if (!item.delivered)
                TextButton.icon(
                  onPressed: isRetrying
                      ? null
                      : () => _handleRetry(id: item.id),
                  icon: isRetrying
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.replay_rounded, size: 16),
                  label: const Text('重发'),
                ),
              TextButton.icon(
                onPressed: () {
                  Clipboard.setData(ClipboardData(text: item.body));
                  ScaffoldMessenger.of(
                    context,
                  ).showSnackBar(const SnackBar(content: Text('已复制短信全文')));
                },
                icon: const Icon(Icons.copy_outlined, size: 16),
                label: const Text('复制全文'),
              ),
              IconButton(
                tooltip: '删除记录',
                visualDensity: VisualDensity.compact,
                onPressed: () => widget.onDeleteItem(item.id),
                icon: Icon(
                  Icons.delete_outline_rounded,
                  size: 18,
                  color: scheme.error,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _FilterPill extends StatelessWidget {
  const _FilterPill({
    required this.label,
    required this.selected,
    required this.onTap,
    this.accentColor,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;
  final Color? accentColor;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final activeColor = accentColor ?? scheme.primary;
    return Material(
      color: selected
          ? activeColor.withValues(alpha: 0.16)
          : scheme.surfaceContainerHighest.withValues(alpha: 0.4),
      borderRadius: BorderRadius.circular(999),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(999),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
              color: selected
                  ? activeColor.withValues(alpha: 0.5)
                  : Colors.transparent,
            ),
          ),
          child: Text(
            label,
            style: Theme.of(context).textTheme.labelMedium?.copyWith(
              fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
              color: selected ? activeColor : scheme.onSurfaceVariant,
            ),
          ),
        ),
      ),
    );
  }
}
