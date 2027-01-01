import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';

import '../l10n/app_localizations.dart';
import '../services/remote_gateway_service.dart';
import '../services/sms_relay_service.dart';
import '../settings/app_settings.dart';
import '../widgets/sms_relay/bark_config_sheet.dart';
import '../widgets/sms_relay/channels_tab.dart';
import '../widgets/sms_relay/gateway_automation_tab.dart';
import '../widgets/sms_relay/primary_channel_sheet.dart';
import '../widgets/sms_relay/sms_history_tab.dart';
import '../widgets/sms_relay/sms_relay_shared.dart';
import '../widgets/styled_header_scaffold.dart';
import 'location_console_page.dart';
import 'proxy_console_page.dart';

class SmsRelayPage extends StatefulWidget {
  const SmsRelayPage({
    super.key,
    this.service = const SmsRelayService(),
    this.gatewayService,
  });

  final SmsRelayService service;
  final RemoteGatewayService? gatewayService;

  @override
  State<SmsRelayPage> createState() => _SmsRelayPageState();
}

class _SmsRelayPageState extends State<SmsRelayPage>
    with WidgetsBindingObserver {
  RemoteGatewayService get _gateway =>
      widget.gatewayService ?? RemoteGatewayService.instance;

  SmsRelaySection _section = SmsRelaySection.channels;

  bool _loading = true;
  bool _savingPrimary = false;
  bool _testingPrimary = false;
  bool _savingBark = false;
  bool _testingBark = false;
  bool _requestingPermission = false;
  bool _available = false;
  bool _gatewayAvailable = true;
  bool _permissionGranted = false;
  bool _callPermissionGranted = false;

  // Primary channel state
  bool _enabled = false;
  String _mode = SmsRelayMode.telegram;
  String _endpoint = '';
  String _webhookEndpoint = '';
  String _telegramChatId = '';
  String _cfChannelId = '';
  bool _tokenConfigured = false;
  bool _webhookTokenConfigured = false;
  bool _telegramTokenConfigured = false;
  bool _cfTokenConfigured = false;
  int? _lastDeliveryAtMillis;
  String? _lastDeliveryError;
  String? _primaryError;

  // Bark parallel channel state
  bool _barkEnabled = false;
  String _barkServerUrl = 'https://api.day.app';
  String _barkGroup = 'eSIM-Matrix';
  bool _barkKeyConfigured = false;
  bool _barkPushSms = true;
  bool _barkPushCalls = true;
  bool _barkPushSwitch = true;
  bool _barkPushBattery = true;
  int? _barkLastDeliveryAtMillis;
  String? _barkLastDeliveryError;
  String? _barkError;

  // History & gateway state
  List<SmsHistoryEntry> _history = const <SmsHistoryEntry>[];
  List<Map<String, Object?>> _gatewayProfiles = const <Map<String, Object?>>[];
  String? _gatewayDefaultProfile;
  String? _gatewayApiToken;
  bool _loadingGatewayProfiles = false;

  // Switch automation state
  bool _guardEnabled = true;
  bool _guardRestoreOnRevert = true;
  bool _linkageBusy = false;
  String? _linkageStatus;
  bool _linkageStatusIsError = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _hydrateLinkage();
    unawaited(_load());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed &&
        _available &&
        !_requestingPermission &&
        !_savingPrimary &&
        !_savingBark) {
      unawaited(_refreshStatusOnly());
    }
  }

  void _hydrateLinkage() {
    final settings = AppSettings();
    _guardEnabled = settings.dataGuardEnabled;
    _guardRestoreOnRevert = settings.dataGuardRestoreOnRevert;
  }

  String get _activeEndpoint =>
      _mode == SmsRelayMode.webhook && _webhookEndpoint.isNotEmpty
      ? _webhookEndpoint
      : _endpoint;

  bool get _primaryConfigured {
    if (!_tokenConfigured) return false;
    return switch (_mode) {
      SmsRelayMode.telegram => _telegramChatId.trim().isNotEmpty,
      SmsRelayMode.cfWorker =>
        _cfChannelId.trim().isNotEmpty && _activeEndpoint.trim().isNotEmpty,
      _ => _activeEndpoint.trim().isNotEmpty,
    };
  }

  String _headerSubtitle() {
    if (_loading) return '正在读取通道状态...';
    if (!_available) return '当前构建不支持短信转发';
    final activeChannels = <String>[];
    if (_enabled && _primaryConfigured) {
      activeChannels.add(primaryModeShortLabel(_mode));
    }
    if (_barkEnabled && _barkKeyConfigured) {
      activeChannels.add('Bark');
    }
    final channelPart = activeChannels.isEmpty
        ? '转发未开启'
        : '${activeChannels.join(' + ')} 运行中';
    if (_gateway.isRunning) {
      return '$channelPart · 网关在线';
    }
    return channelPart;
  }

  Future<void> _refreshStatusOnly() async {
    try {
      final permissionGranted = await widget.service.hasPermission();
      final configuration = await widget.service.loadConfiguration();
      final history = await widget.service.loadHistory();
      if (!mounted) return;
      setState(() {
        _permissionGranted = permissionGranted;
        _callPermissionGranted = configuration.hasCallPermission;
        _gatewayAvailable = configuration.gatewayAvailable;
        _lastDeliveryAtMillis = configuration.lastDeliveryAtMillis;
        _lastDeliveryError = configuration.lastDeliveryError;
        _barkLastDeliveryAtMillis = configuration.barkLastDeliveryAtMillis;
        _barkLastDeliveryError = configuration.barkLastDeliveryError;
        _history = history;
        if (permissionGranted && _primaryError == 'permission_denied') {
          _primaryError = null;
        }
      });
    } catch (_) {}
  }

  Future<void> _load() async {
    if (mounted) setState(() => _loading = true);
    try {
      final available = await widget.service.isAvailable();
      if (!mounted) return;
      if (!available) {
        setState(() {
          _available = false;
          _loading = false;
        });
        return;
      }
      final permissionGranted = await widget.service.hasPermission();
      final configuration = await widget.service.loadConfiguration();
      final history = await widget.service.loadHistory();
      RemoteGatewayConfiguration? gwConfig;
      try {
        gwConfig = await widget.service.loadGatewayConfiguration();
      } catch (_) {}
      if (!mounted) return;
      setState(() {
        _available = true;
        _gatewayAvailable = configuration.gatewayAvailable;
        _permissionGranted = permissionGranted;
        _callPermissionGranted = configuration.hasCallPermission;
        _enabled = configuration.enabled;
        _mode = configuration.mode;
        _endpoint = configuration.endpoint ?? '';
        _webhookEndpoint = configuration.webhookEndpoint ?? '';
        _telegramChatId = configuration.telegramChatId ?? '';
        _cfChannelId = configuration.cfChannelId ?? '';
        _webhookTokenConfigured = configuration.webhookTokenConfigured;
        _telegramTokenConfigured = configuration.telegramTokenConfigured;
        _cfTokenConfigured = configuration.cfTokenConfigured;
        _tokenConfigured = switch (configuration.mode) {
          SmsRelayMode.telegram => configuration.telegramTokenConfigured,
          SmsRelayMode.cfWorker => configuration.cfTokenConfigured,
          _ => configuration.webhookTokenConfigured,
        };
        _lastDeliveryAtMillis = configuration.lastDeliveryAtMillis;
        _lastDeliveryError = configuration.lastDeliveryError;
        _barkEnabled = configuration.barkEnabled;
        _barkServerUrl = configuration.barkServerUrl;
        _barkGroup = configuration.barkGroup;
        _barkKeyConfigured = configuration.barkKeyConfigured;
        _barkPushSms = configuration.barkPushSms;
        _barkPushCalls = configuration.barkPushCalls;
        _barkPushSwitch = configuration.barkPushSwitch;
        _barkPushBattery = configuration.barkPushBattery;
        _barkLastDeliveryAtMillis = configuration.barkLastDeliveryAtMillis;
        _barkLastDeliveryError = configuration.barkLastDeliveryError;
        _history = history;
        _gatewayApiToken = gwConfig?.apiToken;
        _primaryError = null;
        _barkError = null;
        _loading = false;
      });
      _syncGatewayLifecycle();
      unawaited(_loadGatewayProfiles());
    } on PlatformException {
      if (!mounted) return;
      setState(() {
        _available = true;
        _primaryError = 'settings_unavailable';
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _available = true;
        _primaryError = 'settings_unavailable';
        _loading = false;
      });
    }
  }

  void _syncGatewayLifecycle() {
    if (_enabled ||
        _barkEnabled ||
        (_telegramTokenConfigured && _telegramChatId.isNotEmpty)) {
      unawaited(_gateway.resumeIfEnabled().catchError((Object _) {}));
    } else {
      unawaited(_gateway.stop().catchError((Object _) {}));
    }
  }

  Future<bool> _requestPermission({
    bool requireSms = true,
    bool requireCall = false,
  }) async {
    setState(() => _requestingPermission = true);
    try {
      final granted = await widget.service.requestPermission(
        requireSms: requireSms,
        requireCall: requireCall,
      );
      final hasSms = await widget.service.hasPermission();
      final hasCall = await widget.service.hasCallPermission();
      if (!mounted) return granted;
      setState(() {
        _permissionGranted = hasSms;
        _callPermissionGranted = hasCall;
        _requestingPermission = false;
      });
      return granted;
    } on PlatformException {
      if (!mounted) return false;
      setState(() {
        _primaryError = 'settings_unavailable';
        _requestingPermission = false;
      });
      return false;
    }
  }

  Future<void> _onPrimaryToggle(bool enabled) async {
    if (enabled && !_primaryConfigured) {
      await _openPrimaryEditSheet(overrideEnabled: true);
      return;
    }
    if (enabled && !_permissionGranted && !_requestingPermission) {
      final granted = await _requestPermission();
      if (!granted || !mounted) {
        setState(() => _primaryError = 'permission_denied');
        return;
      }
    }
    final previous = _enabled;
    setState(() {
      _enabled = enabled;
      _savingPrimary = true;
      _primaryError = null;
    });
    try {
      final isTelegram = _mode == SmsRelayMode.telegram;
      final isCf = _mode == SmsRelayMode.cfWorker;
      await widget.service.saveConfiguration(
        mode: _mode,
        endpoint: isTelegram ? null : _activeEndpoint.trim(),
        telegramChatId: isTelegram ? _telegramChatId.trim() : null,
        cfChannelId: isCf ? _cfChannelId.trim() : null,
        token: '',
        enabled: enabled,
      );
      _syncGatewayLifecycle();
    } on PlatformException catch (error) {
      if (!mounted) return;
      setState(() {
        _enabled = previous;
        _primaryError = mapSmsRelayPlatformError(error.code);
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _enabled = previous;
        _primaryError = 'settings_unavailable';
      });
    } finally {
      if (mounted) setState(() => _savingPrimary = false);
    }
  }

  Future<void> _openPrimaryEditSheet({bool? overrideEnabled}) async {
    final l10n = AppLocalizations.of(context)!;
    final saved = await showSmsRelaySheet<bool>(
      context: context,
      builder: (_) => PrimaryChannelEditSheet(
        initialMode: _mode,
        initialEnabled: overrideEnabled ?? _enabled,
        initialEndpoint: _endpoint,
        initialWebhookEndpoint: _webhookEndpoint,
        initialTelegramChatId: _telegramChatId,
        initialCfChannelId: _cfChannelId,
        webhookTokenConfigured: _webhookTokenConfigured,
        telegramTokenConfigured: _telegramTokenConfigured,
        cfTokenConfigured: _cfTokenConfigured,
        onDiscoverTelegramChat: (token) async {
          try {
            final chat = await widget.service.discoverTelegramChat(
              token: token,
            );
            return (chat: chat, error: null);
          } on PlatformException catch (error) {
            return (chat: null, error: mapSmsRelayPlatformError(error.code));
          } catch (_) {
            return (chat: null, error: 'telegram_request_failed');
          }
        },
        onSave: ({
          required String mode,
          required bool enabled,
          required String endpoint,
          required String telegramChatId,
          required String cfChannelId,
          required String token,
        }) async {
          if (enabled && !_permissionGranted) {
            final ok = await _requestPermission();
            if (!ok) return 'permission_denied';
          }
          try {
            final isTelegram = mode == SmsRelayMode.telegram;
            final isCf = mode == SmsRelayMode.cfWorker;
            await widget.service.saveConfiguration(
              mode: mode,
              endpoint: isTelegram ? null : endpoint,
              telegramChatId: isTelegram ? telegramChatId : null,
              cfChannelId: isCf ? cfChannelId : null,
              token: token,
              enabled: enabled,
            );
            return null;
          } on PlatformException catch (error) {
            return mapSmsRelayPlatformError(error.code);
          } catch (_) {
            return 'settings_unavailable';
          }
        },
        onClearToken: () async {
          try {
            await widget.service.clearToken();
            return null;
          } on PlatformException {
            return 'settings_unavailable';
          }
        },
      ),
    );
    if (saved == true && mounted) {
      await _load();
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(l10n.smsRelaySaved)));
      }
    }
  }

  Future<void> _testPrimaryChannel() async {
    final l10n = AppLocalizations.of(context)!;
    setState(() {
      _testingPrimary = true;
      _primaryError = null;
    });
    try {
      switch (_mode) {
        case SmsRelayMode.telegram:
          await widget.service.testTelegram();
          break;
        case SmsRelayMode.cfWorker:
          await widget.service.testCfWorker();
          break;
        default:
          await widget.service.testWebhook();
          break;
      }
      await _refreshHistory();
      if (!mounted) return;
      final successText = switch (_mode) {
        SmsRelayMode.telegram => l10n.smsRelayTelegramTestSent,
        SmsRelayMode.cfWorker => 'CF Worker 加密隧道测试消息已送达',
        _ => 'Webhook 测试消息已送达',
      };
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(successText)));
    } on PlatformException catch (error) {
      if (mounted) {
        setState(() => _primaryError = mapSmsRelayPlatformError(error.code));
      }
    } catch (_) {
      if (mounted) {
        setState(
          () => _primaryError = _mode == SmsRelayMode.telegram
              ? 'telegram_request_failed'
              : 'network_error',
        );
      }
    } finally {
      if (mounted) setState(() => _testingPrimary = false);
    }
  }

  void _copyCfWebUrl() {
    final base = _activeEndpoint.trim().replaceAll(RegExp(r'/+$'), '');
    final effectiveBase = base.isNotEmpty
        ? base
        : 'https://nexus-relay.nexus-relay.workers.dev';
    final url = '$effectiveBase/?channel=${_cfChannelId.trim()}';
    Clipboard.setData(ClipboardData(text: url));
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('已复制接码看板地址（含密钥的完整链接可在编辑中查看）')),
    );
  }

  Future<void> _onBarkToggle(bool enabled) async {
    if (enabled && !_barkKeyConfigured) {
      await _openBarkEditSheet(overrideEnabled: true);
      return;
    }
    if (enabled) {
      final needSms = _barkPushSms && !_permissionGranted;
      final needCall =
          _gatewayAvailable && _barkPushCalls && !_callPermissionGranted;
      if (needSms || needCall) {
        final ok = await _requestPermission(
          requireSms: needSms,
          requireCall: needCall,
        );
        if (!ok) {
          if (mounted) {
            setState(
              () => _barkError = needCall && !needSms
                  ? 'call_permission_denied'
                  : 'permission_denied',
            );
          }
          return;
        }
      }
    }
    final previous = _barkEnabled;
    setState(() {
      _barkEnabled = enabled;
      _savingBark = true;
      _barkError = null;
    });
    try {
      await widget.service.saveBarkConfiguration(
        enabled: enabled,
        serverUrl: _barkServerUrl,
        deviceKey: null,
        fullUrl: null,
        group: _barkGroup,
        pushSms: _barkPushSms,
        pushCalls: _gatewayAvailable ? _barkPushCalls : false,
        pushSwitch: _gatewayAvailable ? _barkPushSwitch : false,
        pushBattery: _gatewayAvailable ? _barkPushBattery : false,
      );
      _syncGatewayLifecycle();
    } on PlatformException catch (error) {
      if (!mounted) return;
      setState(() {
        _barkEnabled = previous;
        _barkError = error.code;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _barkEnabled = previous;
        _barkError = 'storage_error';
      });
    } finally {
      if (mounted) setState(() => _savingBark = false);
    }
  }

  Future<void> _openBarkEditSheet({bool? overrideEnabled}) async {
    final saved = await showSmsRelaySheet<bool>(
      context: context,
      builder: (_) => BarkConfigEditSheet(
        initialEnabled: overrideEnabled ?? _barkEnabled,
        initialServerUrl: _barkServerUrl,
        initialGroup: _barkGroup,
        keyConfigured: _barkKeyConfigured,
        initialPushSms: _barkPushSms,
        initialPushCalls: _barkPushCalls,
        initialPushSwitch: _barkPushSwitch,
        initialPushBattery: _barkPushBattery,
        gatewayAvailable: _gatewayAvailable,
        onSave: ({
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
        }) async {
          if (enabled) {
            final needSms = pushSms && !_permissionGranted;
            final needCall =
                _gatewayAvailable && pushCalls && !_callPermissionGranted;
            if (needSms || needCall) {
              final ok = await _requestPermission(
                requireSms: needSms,
                requireCall: needCall,
              );
              if (!ok) {
                return needCall && !needSms
                    ? 'call_permission_denied'
                    : 'permission_denied';
              }
            }
          }
          try {
            await widget.service.saveBarkConfiguration(
              enabled: enabled,
              serverUrl: importByFullUrl ? null : serverUrl,
              deviceKey: importByFullUrl || deviceKey.isEmpty
                  ? null
                  : deviceKey,
              fullUrl: importByFullUrl ? fullUrl : null,
              group: group.isEmpty ? 'eSIM-Matrix' : group,
              pushSms: pushSms,
              pushCalls: _gatewayAvailable ? pushCalls : false,
              pushSwitch: _gatewayAvailable ? pushSwitch : false,
              pushBattery: _gatewayAvailable ? pushBattery : false,
            );
            return null;
          } on PlatformException catch (error) {
            return error.code;
          } catch (_) {
            return 'storage_error';
          }
        },
        onClear: () async {
          try {
            await widget.service.clearBarkConfiguration();
            return null;
          } on PlatformException catch (error) {
            return error.code;
          } catch (_) {
            return 'storage_error';
          }
        },
      ),
    );
    if (saved == true && mounted) {
      await _load();
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('Bark 推送配置已更新')));
      }
    }
  }

  Future<void> _testBark() async {
    setState(() {
      _testingBark = true;
      _barkError = null;
    });
    try {
      await widget.service.testBark();
      await _refreshHistory();
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('Bark 测试推送已发出，请查看 iPhone 通知')));
      }
    } on PlatformException catch (error) {
      if (mounted) setState(() => _barkError = error.code);
    } catch (_) {
      if (mounted) setState(() => _barkError = 'network_error');
    } finally {
      if (mounted) setState(() => _testingBark = false);
    }
  }

  Future<void> _refreshHistory() async {
    try {
      final history = await widget.service.loadHistory();
      final configuration = await widget.service.loadConfiguration();
      if (!mounted) return;
      setState(() {
        _history = history;
        _lastDeliveryAtMillis = configuration.lastDeliveryAtMillis;
        _lastDeliveryError = configuration.lastDeliveryError;
        _barkLastDeliveryAtMillis = configuration.barkLastDeliveryAtMillis;
        _barkLastDeliveryError = configuration.barkLastDeliveryError;
      });
    } catch (_) {}
  }

  Future<void> _deleteHistoryItem(String id) async {
    try {
      await widget.service.deleteHistoryItem(id);
      await _refreshHistory();
    } catch (_) {}
  }

  Future<void> _retryFailedHistory({String? id}) async {
    try {
      final count = await widget.service.retryFailedHistory(id: id);
      await _refreshHistory();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              count > 0 ? '已成功补发 $count 条短信' : '补发未成功，请检查网络或通道配置',
            ),
          ),
        );
      }
    } catch (_) {}
  }

  Future<void> _clearAllHistory() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('清空短信转发记录'),
        content: const Text('确定要删除所有本地保存的历史短信转发记录吗？此操作不可恢复。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('确认清空'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await widget.service.clearHistory();
      await _refreshHistory();
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('已清空所有历史短信记录')));
      }
    } catch (_) {}
  }

  Future<({List<Map<String, Object?>> profiles, String? defaultProfile})>
  _loadGatewayProfiles() async {
    if (_loadingGatewayProfiles) {
      return (
        profiles: _gatewayProfiles,
        defaultProfile: _gatewayDefaultProfile,
      );
    }
    if (mounted) setState(() => _loadingGatewayProfiles = true);
    try {
      final st = await _gateway.status();
      final list = await _gateway.listProfiles();
      final gwConfig = await widget.service.loadGatewayConfiguration();
      final defaultProfile = st['defaultProfile'] as String?;
      if (mounted) {
        setState(() {
          _gatewayProfiles = list;
          _gatewayDefaultProfile = defaultProfile;
          _gatewayApiToken = gwConfig.apiToken;
        });
      }
      return (profiles: list, defaultProfile: defaultProfile);
    } catch (_) {
      return (
        profiles: _gatewayProfiles,
        defaultProfile: _gatewayDefaultProfile,
      );
    } finally {
      if (mounted) setState(() => _loadingGatewayProfiles = false);
    }
  }

  Future<String> _downloadProfileFromSheet({
    required String activationCode,
    String? confirmationCode,
    void Function(String msg)? onStatus,
  }) async {
    try {
      final res = await _gateway.downloadProfile(
        activationCode,
        confirmationCode: confirmationCode,
        onStatus: onStatus,
      );
      await _loadGatewayProfiles();
      return '下卡成功！ICCID: ${res['iccid'] ?? ''}';
    } catch (e) {
      return '下卡失败：$e';
    }
  }

  Future<String> _switchProfileFromSheet(String iccid, String alias) async {
    try {
      await _gateway.switchProfile(iccid);
      await _loadGatewayProfiles();
      return '已切换至「$alias」，正在等待基带搜网驻留。';
    } catch (e) {
      return '切卡失败：$e';
    }
  }

  Future<String> _setDefaultFromSheet() async {
    try {
      final res = await _gateway.setDefaultProfile();
      if (mounted) {
        setState(() {
          _gatewayDefaultProfile = res['defaultProfile'] as String?;
        });
      }
      return '已将「${res['defaultProfile']}」设为默认回滚主卡。';
    } catch (e) {
      return '设定默认主卡失败：$e';
    }
  }

  Future<void> _persistLinkage() async {
    final settings = AppSettings();
    setState(() {
      _linkageBusy = true;
      _linkageStatus = null;
    });
    try {
      await settings.setDataGuardEnabled(_guardEnabled);
      await settings.setDataGuardRestoreOnRevert(_guardRestoreOnRevert);
      if (!mounted) return;
      setState(() {
        _linkageStatus = '已保存';
        _linkageStatusIsError = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _linkageStatus = '保存失败';
        _linkageStatusIsError = true;
      });
    } finally {
      if (mounted) setState(() => _linkageBusy = false);
    }
  }

  void _toggleLinkage(VoidCallback change) {
    setState(change);
    unawaited(_persistLinkage());
  }

  Future<void> _openProxyConsole() async {
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => const ProxyConsolePage()),
    );
    if (!mounted) return;
    _hydrateLinkage();
    setState(() {});
  }

  Future<void> _openLocationConsole() async {
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => const LocationConsolePage()),
    );
    if (!mounted) return;
    _hydrateLinkage();
    setState(() {});
  }

  void _showPrivacyDialog() {
    showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('隐私与数据说明'),
        content: const Text(
          '启用转发后，发件人、短信正文（可能含验证码）以及可用的卡槽、订阅与运营商信息将发送到你配置的 Webhook、Telegram、Cloudflare 隧道或 Bark 目的地。\n\n'
          '• 凭据密钥使用 Android Keystore 硬件加密保存；\n'
          '• 应用会在本地缓存近期转发记录以便查看与补发，你可随时在「收件记录」中单条删除或一键清空；\n'
          '• 请仅配置由你本人控制的接收目的地，注意群组或频道成员可见范围。',
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('我知道了'),
          ),
        ],
      ),
    );
  }

  Widget _buildPermissionBanner(AppLocalizations l10n) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: scheme.errorContainer.withValues(alpha: 0.45),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: scheme.error.withValues(alpha: 0.35)),
        ),
        child: Row(
          children: [
            Icon(Icons.sms_failed_outlined, size: 20, color: scheme.error),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                l10n.smsRelayPermissionRequired,
                style: theme.textTheme.bodyMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            TextButton(
              onPressed: () => unawaited(openAppSettings()),
              child: Text(l10n.openSettings),
            ),
            const SizedBox(width: 4),
            FilledButton(
              onPressed: _requestingPermission ? null : _requestPermission,
              child: const Text('授权'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSectionSwitcher() {
    final historyLabel = _history.isEmpty
        ? '收件记录'
        : '记录 (${_history.length})';
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
      child: SizedBox(
        width: double.infinity,
        child: SegmentedButton<SmsRelaySection>(
          key: const Key('sms_relay_section_switcher'),
          showSelectedIcon: false,
          segments: [
            const ButtonSegment<SmsRelaySection>(
              value: SmsRelaySection.channels,
              label: Text('转发通道', maxLines: 1, overflow: TextOverflow.ellipsis),
            ),
            ButtonSegment<SmsRelaySection>(
              value: SmsRelaySection.history,
              label: Text(
                historyLabel,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            const ButtonSegment<SmsRelaySection>(
              value: SmsRelaySection.gateway,
              label: Text('网关设置', maxLines: 1, overflow: TextOverflow.ellipsis),
            ),
          ],
          selected: {_section},
          onSelectionChanged: (selection) {
            final next = selection.first;
            setState(() => _section = next);
            if (next == SmsRelaySection.history) {
              unawaited(_refreshHistory());
            } else if (next == SmsRelaySection.gateway) {
              unawaited(_loadGatewayProfiles());
            }
          },
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final compactTheme = smsRelayCompactTheme(Theme.of(context));
    final settings = AppSettings();

    return Theme(
      data: compactTheme,
      child: StyledHeaderScaffold(
        title: l10n.smsRelayTitle,
        subtitle: _headerSubtitle(),
        showBackButton: false,
        actions: [
          IconButton(
            key: const Key('sms_relay_privacy_button'),
            onPressed: _showPrivacyDialog,
            tooltip: '隐私与数据说明',
            icon: const Icon(Icons.info_outline_rounded),
          ),
          IconButton(
            onPressed: _loading ? null : _load,
            tooltip: l10n.refresh,
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
        body: _loading
            ? const Center(child: CircularProgressIndicator())
            : !_available
            ? Padding(
                padding: const EdgeInsets.all(16),
                child: SmsRelayCard(child: Text(l10n.smsRelayUnavailable)),
              )
            : Column(
                children: [
                  _buildSectionSwitcher(),
                  if (!_permissionGranted) _buildPermissionBanner(l10n),
                  Expanded(
                    child: switch (_section) {
                      SmsRelaySection.channels => RefreshIndicator(
                        onRefresh: _load,
                        child: SmsRelayChannelsTab(
                          mode: _mode,
                          enabled: _enabled,
                          endpoint: _activeEndpoint,
                          telegramChatId: _telegramChatId,
                          cfChannelId: _cfChannelId,
                          tokenConfigured: _tokenConfigured,
                          lastDeliveryAtMillis: _lastDeliveryAtMillis,
                          lastDeliveryError: _lastDeliveryError,
                          primaryError: _primaryError,
                          primaryBusy: _savingPrimary,
                          primaryTesting: _testingPrimary,
                          onPrimaryToggle: _onPrimaryToggle,
                          onEditPrimary: _openPrimaryEditSheet,
                          onTestPrimary: _testPrimaryChannel,
                          onCopyCfWebUrl: _copyCfWebUrl,
                          barkEnabled: _barkEnabled,
                          barkServerUrl: _barkServerUrl,
                          barkGroup: _barkGroup,
                          barkKeyConfigured: _barkKeyConfigured,
                          barkPushSms: _barkPushSms,
                          barkPushCalls: _barkPushCalls,
                          barkPushSwitch: _barkPushSwitch,
                          barkPushBattery: _barkPushBattery,
                          gatewayAvailable: _gatewayAvailable,
                          barkLastDeliveryAtMillis: _barkLastDeliveryAtMillis,
                          barkLastDeliveryError: _barkLastDeliveryError,
                          barkError: _barkError,
                          barkBusy: _savingBark,
                          barkTesting: _testingBark,
                          onBarkToggle: _onBarkToggle,
                          onEditBark: _openBarkEditSheet,
                          onTestBark: _testBark,
                        ),
                      ),
                      SmsRelaySection.history => SmsRelayHistoryTab(
                        history: _history,
                        onRefresh: _refreshHistory,
                        onClearAll: _clearAllHistory,
                        onDeleteItem: _deleteHistoryItem,
                        onRetryFailed: _retryFailedHistory,
                      ),
                      SmsRelaySection.gateway => SmsRelayGatewayTab(
                        gatewayRunning: _gateway.isRunning,
                        apiUrl: _gateway.apiUrl,
                        gatewayApiToken: _gatewayApiToken,
                        gatewayDefaultProfile: _gatewayDefaultProfile,
                        gatewayProfiles: _gatewayProfiles,
                        loadingGatewayProfiles: _loadingGatewayProfiles,
                        telegramConfigured: _telegramTokenConfigured,
                        guardEnabled: _guardEnabled,
                        guardRestoreOnRevert: _guardRestoreOnRevert,
                        linkageBusy: _linkageBusy,
                        linkageStatus: _linkageStatus,
                        linkageStatusIsError: _linkageStatusIsError,
                        proxyLinkageEnabled: settings.proxyLinkageEnabled,
                        locationLinkageEnabled:
                            settings.mockLocationLinkageEnabled,
                        onRefreshGateway: _loadGatewayProfiles,
                        onGuardEnabledChanged: (v) =>
                            _toggleLinkage(() => _guardEnabled = v),
                        onGuardRestoreChanged: (v) =>
                            _toggleLinkage(() => _guardRestoreOnRevert = v),
                        onOpenProxyConsole: _openProxyConsole,
                        onOpenLocationConsole: _openLocationConsole,
                        onDownloadProfile: _downloadProfileFromSheet,
                        onSwitchProfile: _switchProfileFromSheet,
                        onSetDefaultProfile: _setDefaultFromSheet,
                      ),
                    },
                  ),
                ],
              ),
      ),
    );
  }
}
