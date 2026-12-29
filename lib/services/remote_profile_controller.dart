import 'dart:async';

import '../adapter/composite_adapter.dart';
import '../adapter/euicc_adapter.dart';
import '../adapter/omapi/omapi_safety.dart';
import '../adapter/se_hal_adapter.dart';
import '../logic/profile_manager.dart';
import '../models/euicc_profile.dart';
import '../plugins/build_plugin_registry.dart';
import '../services/network_status_service.dart';
import '../services/notification_service.dart';
import '../services/profile_metadata_service.dart';
import '../services/vowifi_platform_service.dart';
import '../settings/app_settings.dart';
import '../utils/error_codes.dart';
import '../utils/foreground_card_session.dart';
import '../utils/profile_tag_utils.dart';
import 'transfer_downloader.dart';
class RemoteProfileEntry {
  const RemoteProfileEntry({
    required this.iccid,
    required this.rawIccid,
    required this.alias,
    required this.enabled,
  });

  final String iccid;
  final String rawIccid;
  final String alias;
  final bool enabled;
}

class RemoteCardResourceInfo {
  const RemoteCardResourceInfo({
    this.eid,
    this.freeNonVolatileMemoryBytes,
    this.freeVolatileMemoryBytes,
  });

  final String? eid;
  final int? freeNonVolatileMemoryBytes;
  final int? freeVolatileMemoryBytes;

  Map<String, Object?> toJson() => {
    'eid': eid,
    'freeNonVolatileMemoryBytes': freeNonVolatileMemoryBytes,
    'freeVolatileMemoryBytes': freeVolatileMemoryBytes,
  };
}

class RemoteReaderEntry {
  const RemoteReaderEntry({
    required this.id,
    required this.name,
    required this.selected,
  });

  final String id;
  final String name;
  final bool selected;

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'selected': selected,
  };
}

abstract interface class RemoteProfileControl {
  String? get selectedReaderId;
  int? get networkSlotIndex;
  Stream<NetworkStatusUpdate> get networkUpdates;
  Future<void> refreshNetworkStatus();
  Future<List<RemoteProfileEntry>> listProfiles();
  Future<void> enableProfile(String iccid);
  Future<String> downloadProfile(
    String activationCode, {
    String? confirmationCode,
    void Function(String message)? onStatus,
  });
  Future<void> deleteProfile(String iccid);
  Future<void> purgeSwitchNotifications();
  Future<RemoteCardResourceInfo> getCardResourceInfo() async =>
      const RemoteCardResourceInfo();
  Future<void> renameProfile(String iccid, String nickname) async =>
      throw UnsupportedError('renameProfile');
  Future<List<RemoteReaderEntry>> listReaders() async =>
      const <RemoteReaderEntry>[];
  Future<RemoteReaderEntry> selectReader(String selector) async =>
      throw UnsupportedError('selectReader');
  Future<bool> accelerateNetworkSearch() async => false;
  Future<VowifiStatus?> vowifiStatus() async => null;
  Future<VowifiStatus?> setVowifiEnabled(bool enabled) async => null;
  Future<VowifiStatus?> setVowifiMode(VowifiCallingMode mode) async => null;
  Future<VowifiStatus?> setVowifiRoamingEnabled(bool enabled) async => null;
  Future<bool> reloadVowifi() async => false;
}
class LpaRemoteProfileControl implements RemoteProfileControl {
  LpaRemoteProfileControl({CompositeAdapter? adapter})
    : _adapter = adapter ?? CompositeAdapter() {
    _manager = ProfileManager(_adapter);
    for (final plugin in BuildPluginRegistry.createSessionPlugins()) {
      _manager.addSessionPlugin(plugin);
    }
  }

  static const Duration _readerListTimeout = Duration(seconds: 7);
  static const Duration _readerCacheTtl = Duration(seconds: 30);
  static const Duration _cardResourceTimeout = Duration(seconds: 5);
  static const Duration _networkRefreshTimeout = Duration(seconds: 4);
  static const Duration _profileReadTimeout = Duration(seconds: 10);

  final CompositeAdapter _adapter;
  late final ProfileManager _manager;
  final NetworkStatusService _networkStatus = const NetworkStatusService();
  final VowifiService _vowifi = const VowifiService();
  List<RemoteProfileEntry>? _cachedProfiles;
  RemoteCardResourceInfo? _cachedResourceInfo;
  List<Reader>? _cachedReaders;
  String? _cachedReaderId;
  DateTime? _profilesCachedAt;
  DateTime? _resourceCachedAt;
  DateTime? _readersCachedAt;
  @override
  String? get selectedReaderId => AppSettings().lastSelectedReader;

  @override
  int? get networkSlotIndex => _slotIndex(selectedReaderId);

  @override
  Stream<NetworkStatusUpdate> get networkUpdates => _networkStatus.updates;

  @override
  Future<void> refreshNetworkStatus() async {
    final update = await _networkStatus.refresh().timeout(
      _networkRefreshTimeout,
    );
    if (update != null) _lastSubscriptions = update.subscriptions;
  }

  @override
  Future<bool> accelerateNetworkSearch() =>
      _networkStatus.accelerateNetworkSearch();

  @override
  Future<VowifiStatus?> vowifiStatus() =>
      _vowifi.status(subscriptionId: _vowifiSubscriptionId());

  @override
  Future<VowifiStatus?> setVowifiEnabled(bool enabled) {
    final subId = _vowifiSubscriptionId();
    if (subId == null) return Future<VowifiStatus?>.value(null);
    return _vowifi.setEnabled(subscriptionId: subId, enabled: enabled);
  }

  @override
  Future<VowifiStatus?> setVowifiMode(VowifiCallingMode mode) {
    final subId = _vowifiSubscriptionId();
    if (subId == null) return Future<VowifiStatus?>.value(null);
    return _vowifi.setMode(subscriptionId: subId, mode: mode);
  }

  @override
  Future<VowifiStatus?> setVowifiRoamingEnabled(bool enabled) {
    final subId = _vowifiSubscriptionId();
    if (subId == null) return Future<VowifiStatus?>.value(null);
    return _vowifi.setRoamingEnabled(subscriptionId: subId, enabled: enabled);
  }

  @override
  Future<bool> reloadVowifi() => _vowifi.reloadIms();

  /// The subscription the selected reader is serving.
  ///
  /// VoWiFi is a per-subscription setting, so writing it against the wrong
  /// subscription would silently configure the other SIM. The reader name
  /// carries the slot (`omapi:SIM2`), and the slot maps to the active
  /// subscription; when neither resolves there is no safe default, so the
  /// caller gets null rather than a guess.
  int? _vowifiSubscriptionId() {
    final slot = networkSlotIndex;
    if (slot != null) {
      for (final subscription in _lastSubscriptions) {
        if (subscription.slotIndex == slot) return subscription.subscriptionId;
      }
    }
    return _lastSubscriptions.length == 1
        ? _lastSubscriptions.single.subscriptionId
        : null;
  }

  List<NetworkStatusSubscription> _lastSubscriptions =
      const <NetworkStatusSubscription>[];

  @override
  Future<List<RemoteProfileEntry>> listProfiles() async {
    final reader = await _selectedReader();
    final profiles = await _readProfiles(reader);
    _cachedProfiles = profiles;
    _cachedReaderId = reader.id;
    _profilesCachedAt = DateTime.now();
    return profiles;
  }
  @override
  Future<void> enableProfile(String iccid) async {
    ForegroundCardSession.begin();
    try {
      final reader = await _selectedReader();
      final now = DateTime.now();
      final profiles = (_cachedProfiles != null &&
              _cachedReaderId == reader.id &&
              _profilesCachedAt != null &&
              now.difference(_profilesCachedAt!) < const Duration(seconds: 10))
          ? _cachedProfiles!
          : await _readProfiles(reader);
      final candidates = profiles.where((profile) => profile.iccid == iccid).toList();
      final target = candidates.isEmpty ? null : candidates.first;
      if (target == null) throw StateError('profile_not_found');
      if (target.enabled) return;

      if (reader.source is SeHalAdapter) {
        await _adapter.runExclusive(() async {
          await _adapter.connect(reader);
          final updated = await _manager.switchHalProfileAndVerify(target.iccid, true);
          if (!updated.any((profile) => profile.iccid == target.iccid && profile.enabled)) {
            throw StateError('profile_enable_not_verified');
          }
        });
        _cachedProfiles = null;
        return;
      }

      Future<void> submitEnable() async {
        var refreshRequested = false;
        await _adapter.runExclusive(() async {
          await _adapter.connect(reader);
          var switchMarkerSet = false;
          try {
            await _adapter.setProfileSwitchInProgress(true);
            switchMarkerSet = true;
            final channel = await _manager.openSession();
            try {
              final isRefresh = await _manager.enableProfile(
                target.rawIccid,
                useChannel: channel,
              );
              if (isRefresh) {
                refreshRequested = true;
              }
            } finally {
              try {
                await channel.close();
              } catch (closeError) {
                if (isOmapiSessionCorruptedError(closeError)) rethrow;
              }
            }
          } finally {
            if (switchMarkerSet) {
              await _adapter.setProfileSwitchInProgress(false);
            }
          }
        });
        if (refreshRequested) {
          await _adapter.proactiveRefresh();
        }
      }

      try {
        await submitEnable();
        _cachedProfiles = null;
        return;
      } catch (error) {
        if (!_isTransientSwitchError(error)) rethrow;
        // A profile switch power-cycles the SIM, so the SE service answers
        // "Secure Element is not present" for a while afterwards. A fixed 1.5s
        // pause is shorter than that window, so wait for the card itself.
        final recovered = await _waitForSecureElement(reader);
        if (!recovered) {
          throw AppException(
            AppErrorCode.ERROR_OMAPI_READER_NOT_AVAILABLE,
            message: 'The eUICC did not come back after the reset',
            originalError: error,
          );
        }
        try {
          await _adapter.reconnect();
        } catch (reconnectError) {
          if (!_isTransientSwitchError(reconnectError)) rethrow;
        }
        try {
          final current = await _readProfiles(reader);
          if (current.where((p) => p.iccid == target.iccid).firstOrNull?.enabled == true) {
            _cachedProfiles = null;
            return;
          }
        } catch (readError) {
          if (!_isTransientSwitchError(readError)) rethrow;
        }
        await submitEnable();
        _cachedProfiles = null;
      }
    } finally {
      ForegroundCardSession.end();
    }
  }

  @override
  Future<String> downloadProfile(
    String activationCode, {
    String? confirmationCode,
    void Function(String message)? onStatus,
  }) async {
    ForegroundCardSession.begin();
    try {
      final reader = await _selectedReader();
      final downloader = TransferDownloader(
        manager: _manager,
        adapter: _adapter,
        reader: reader,
      );
      final result = await downloader.downloadInstallEnable(
        activationCode: activationCode,
        confirmationCode: confirmationCode,
        enableAfterInstall: false,
        onStatus: onStatus,
      );
      _cachedProfiles = null;
      return result.iccid ?? '';
    } finally {
      ForegroundCardSession.end();
    }
  }

  @override
  Future<void> deleteProfile(String iccid) async {
    ForegroundCardSession.begin();
    try {
      final reader = await _selectedReader();
      final profiles = await _readProfiles(reader);
      final target = profiles.where((p) => p.iccid == iccid).firstOrNull;
      if (target == null) throw StateError('profile_not_found');
      if (target.enabled) {
        throw StateError('cannot_delete_active_profile');
      }

      await _adapter.runExclusive(() async {
        await _adapter.connect(reader);
        final channel = await _manager.openSession();
        try {
          await _manager.deleteProfile(target.rawIccid, useChannel: channel);
          final settings = AppSettings();
          if (settings.notifProcessAfterDeletion &&
              settings.isAnyNotificationProcessingEnabled) {
            try {
              await NotificationService().processPendingNotifications(
                _manager,
                channel,
                readerName: reader.id,
                autoSendInstall: settings.notifAutoSendInstall,
                autoRemoveInstall: settings.notifAutoRemoveInstall,
                autoSendEnable: settings.notifAutoSendEnable,
                autoRemoveEnable: settings.notifAutoRemoveEnable,
                deleteWithoutSendingEnable: settings.notifDeleteWithoutSendingEnable,
                autoSendDisable: settings.notifAutoSendDisable,
                autoRemoveDisable: settings.notifAutoRemoveDisable,
                deleteWithoutSendingDisable: settings.notifDeleteWithoutSendingDisable,
                autoSendDelete: settings.notifAutoSendDelete,
                autoRemoveDelete: settings.notifAutoRemoveDelete,
              );
            } catch (_) {}
          }
        } finally {
          try {
            await channel.close();
          } catch (_) {}
        }
      });
      _cachedProfiles = null;
    } finally {
      ForegroundCardSession.end();
    }
  }

  @override
  Future<void> purgeSwitchNotifications() async {
    final settings = AppSettings();
    if (!settings.notifProcessAfterSwitch ||
        !settings.isAnyNotificationProcessingEnabled ||
        ForegroundCardSession.isOpen) {
      return;
    }
    try {
      final reader = await _selectedReader();
      await _adapter.runExclusive(() async {
        if (ForegroundCardSession.isOpen) return;
        await _adapter.connect(reader);
        final channel = await _manager.openSession();
        try {
          await NotificationService().processPendingNotifications(
            _manager,
            channel,
            readerName: reader.id,
            autoSendInstall: settings.notifAutoSendInstall,
            autoRemoveInstall: settings.notifAutoRemoveInstall,
            autoSendEnable: settings.notifAutoSendEnable,
            autoRemoveEnable: settings.notifAutoRemoveEnable,
            deleteWithoutSendingEnable: settings.notifDeleteWithoutSendingEnable,
            autoSendDisable: settings.notifAutoSendDisable,
            autoRemoveDisable: settings.notifAutoRemoveDisable,
            deleteWithoutSendingDisable: settings.notifDeleteWithoutSendingDisable,
            autoSendDelete: settings.notifAutoSendDelete,
            autoRemoveDelete: settings.notifAutoRemoveDelete,
          );
        } finally {
          try {
            await channel.close();
          } catch (_) {}
        }
      });
    } catch (_) {}
  }

  @override
  Future<RemoteCardResourceInfo> getCardResourceInfo() async {
    final now = DateTime.now();
    final currentId = selectedReaderId;
    if (_cachedResourceInfo != null &&
        _resourceCachedAt != null &&
        now.difference(_resourceCachedAt!) < const Duration(seconds: 30) &&
        (currentId == null || _cachedReaderId == currentId)) {
      return _cachedResourceInfo!;
    }
    try {
      return await _loadCardResourceInfo().timeout(_cardResourceTimeout);
    } on TimeoutException {
      rethrow;
    } catch (_) {
      return _cachedResourceInfo ?? const RemoteCardResourceInfo();
    }
  }

  Future<RemoteCardResourceInfo> _loadCardResourceInfo() async {
    final reader = await _selectedReader();
    final freshNow = DateTime.now();
    if (_cachedResourceInfo != null &&
        _cachedReaderId == reader.id &&
        _resourceCachedAt != null &&
        freshNow.difference(_resourceCachedAt!) < const Duration(seconds: 30)) {
      return _cachedResourceInfo!;
    }
    return _adapter.runExclusive(() async {
      await _adapter.connect(reader);
      final channel = await _manager.openSession();
      try {
        final info = await _readResourceInfoOnChannel(channel);
        _cachedResourceInfo = info;
        _cachedReaderId = reader.id;
        _resourceCachedAt = DateTime.now();
        return info;
      } finally {
        try {
          await channel.close();
        } catch (_) {}
      }
    });
  }

  @override
  Future<void> renameProfile(String iccid, String nickname) async {
    final trimmed = nickname.trim();
    if (trimmed.isEmpty) throw StateError('invalid_nickname');
    ForegroundCardSession.begin();
    try {
      final reader = await _selectedReader();
      await _adapter.runExclusive(() async {
        await _adapter.connect(reader);
        final channel = await _manager.openSession();
        try {
          final rawProfiles = await _manager.listProfiles(
            useChannel: channel,
            requireKnownState: true,
          );
          final target = rawProfiles.where((p) => p.iccid == iccid).firstOrNull;
          if (target == null) throw StateError('profile_not_found');
          final parsed = ProfileTagUtils.parse(target.nickname);
          final fullNickname = ProfileTagUtils.format(trimmed, parsed.tags);
          await _manager.renameProfile(
            target.iccid,
            fullNickname,
            useChannel: channel,
          );
          try {
            final metaService = await ProfileMetadataService.getInstance();
            final existing = await metaService.getProfile(target.iccid);
            if (existing != null) {
              await metaService.saveProfile(
                iccid: target.iccid,
                nickname: fullNickname,
                name: existing.name,
                providerName: existing.providerName,
                mcc: existing.mcc,
                mnc: existing.mnc,
                enabled: existing.enabled,
                profileClass: existing.profileClass,
                profileSize: existing.profileSize,
                gid1: existing.gid1,
                gid2: existing.gid2,
                tags: parsed.tags.map((t) => t.raw).toList(),
                eid: existing.eid,
              );
            }
          } catch (_) {}
        } finally {
          try {
            await channel.close();
          } catch (_) {}
        }
      });
      _cachedProfiles = null;
    } finally {
      ForegroundCardSession.end();
    }
  }

  static const String _estkAidSe0 = 'A06573746B6D65FFFF4953442D522030';
  static const String _estkAidSe1 = 'A06573746B6D65FFFF4953442D522031';

  Future<List<Reader>> _discoverReaders({bool force = false}) async {
    final cached = _cachedReaders;
    final cachedAt = _readersCachedAt;
    if (!force &&
        cached != null &&
        cached.isNotEmpty &&
        cachedAt != null &&
        DateTime.now().difference(cachedAt) < _readerCacheTtl) {
      return cached;
    }
    try {
      final readers = await _adapter
          .listReaders(force: force)
          .timeout(_readerListTimeout);
      if (readers.isNotEmpty || force) {
        _cachedReaders = readers;
        _readersCachedAt = DateTime.now();
      }
      return readers;
    } on TimeoutException {
      if (cached != null && cached.isNotEmpty) {
        return cached;
      }
      rethrow;
    }
  }

  @override
  Future<List<RemoteReaderEntry>> listReaders() async {
    final readers = await _discoverReaders(force: true);
    String? selectedId = AppSettings().lastSelectedReader;
    if ((selectedId == null || !readers.any((r) => r.id == selectedId)) &&
        readers.isNotEmpty) {
      try {
        final current = await _selectedReader();
        selectedId = current.id;
      } catch (_) {}
    }
    final entries = readers
        .map(
          (r) => RemoteReaderEntry(
            id: r.id,
            name: r.name,
            selected: r.id == selectedId,
          ),
        )
        .toList();
    final atr = (_adapter.lastAtr ?? '').toUpperCase();
    if (atr.contains('6573746B6D65') && selectedId != null) {
      final workingAid =
          (_manager.getWorkingAid(selectedId) ??
                  AppSettings().getPreferredEstkAid(selectedId, atr) ??
                  _estkAidSe0)
              .toUpperCase();
      entries.add(
        RemoteReaderEntry(
          id: 'estk:SE0',
          name: 'ESTK Max SE0 (主芯片)',
          selected: workingAid == _estkAidSe0,
        ),
      );
      entries.add(
        RemoteReaderEntry(
          id: 'estk:SE1',
          name: 'ESTK Max SE1 (副芯片)',
          selected: workingAid == _estkAidSe1,
        ),
      );
    }
    return entries;
  }

  @override
  Future<RemoteReaderEntry> selectReader(String selector) async {
    final normalized = selector.trim();
    if (normalized.isEmpty) throw StateError('reader_not_found');
    final lower = normalized.toLowerCase();
    if (lower == 'estk:se0' ||
        lower == 'se0' ||
        lower == 'estk:se1' ||
        lower == 'se1') {
      final isSe1 = lower.endsWith('se1');
      final targetAid = isSe1 ? _estkAidSe1 : _estkAidSe0;
      final current = await _selectedReader();
      _manager.setWorkingAid(current.id, targetAid);
      final atr = _adapter.lastAtr;
      if (atr != null && atr.isNotEmpty) {
        await AppSettings().setPreferredEstkAid(current.id, atr, targetAid);
      }
      _cachedProfiles = null;
      _cachedResourceInfo = null;
      return RemoteReaderEntry(
        id: isSe1 ? 'estk:SE1' : 'estk:SE0',
        name: isSe1 ? 'ESTK Max SE1 (副芯片)' : 'ESTK Max SE0 (主芯片)',
        selected: true,
      );
    }
    final readers = await _discoverReaders(force: true);
    if (readers.isEmpty) throw StateError('selected_reader_unavailable');
    Reader? matched;
    final index = int.tryParse(normalized);
    if (index != null) {
      final listed = await listReaders();
      if (index >= 1 && index <= listed.length) {
        final chosen = listed[index - 1];
        if (chosen.id.toLowerCase().startsWith('estk:')) {
          return selectReader(chosen.id);
        }
        matched = readers
            .where((r) => r.id.toLowerCase() == chosen.id.toLowerCase())
            .firstOrNull;
      }
      if (matched == null && index >= 1 && index <= readers.length) {
        matched = readers[index - 1];
      }
    }
    matched ??= readers
        .where((r) => r.id.toLowerCase() == normalized.toLowerCase())
        .firstOrNull;
    matched ??= readers
        .where(
          (r) =>
              r.id.toLowerCase().contains(normalized.toLowerCase()) ||
              r.name.toLowerCase().contains(normalized.toLowerCase()),
        )
        .firstOrNull;
    if (matched == null) throw StateError('reader_not_found');
    await AppSettings().setLastSelectedReader(matched.id);
    _cachedProfiles = null;
    _cachedResourceInfo = null;
    _cachedReaders = null;
    _cachedReaderId = null;
    try {
      await _networkStatus.refresh().timeout(_networkRefreshTimeout);
    } catch (_) {}
    return RemoteReaderEntry(
      id: matched.id,
      name: matched.name,
      selected: true,
    );
  }

  Future<Reader> _selectedReader() async {
    final readerId = AppSettings().lastSelectedReader;
    final readers = await _discoverReaders(force: false);
    if (readerId != null && readerId.isNotEmpty) {
      final matches = readers.where((reader) => reader.id == readerId).toList();
      if (matches.length == 1) return matches.single;
    }
    final sim2 = readers.where((r) => r.id.toLowerCase().contains('sim2') || r.name.toLowerCase().contains('sim 2')).toList();
    if (sim2.isNotEmpty) {
      final r = sim2.first;
      await AppSettings().setLastSelectedReader(r.id);
      return r;
    }
    if (readers.isNotEmpty) {
      final r = readers.first;
      await AppSettings().setLastSelectedReader(r.id);
      return r;
    }
    // The eUICC is briefly absent while the SIM resets after a profile switch.
    // A StateError here is not retryable, so the revert path would give up
    // immediately; a reader-unavailable AppException is classified transient.
    throw AppException(
      AppErrorCode.ERROR_OMAPI_READER_NOT_AVAILABLE,
      message: 'No reader answered; the SIM may still be resetting',
    );
  }

  Future<RemoteCardResourceInfo> _readResourceInfoOnChannel(Channel channel) async {
    String? eid;
    int? freeNvm;
    int? freeRam;
    try {
      eid = await _manager.getEid(useChannel: channel);
    } catch (_) {}
    try {
      final info2 = await _manager.getEuiccInfo2(useChannel: channel);
      freeNvm = info2.extCardResource?.freeNonVolatileMemory;
      freeRam = info2.extCardResource?.freeVolatileMemory;
    } catch (_) {}
    return RemoteCardResourceInfo(
      eid: eid,
      freeNonVolatileMemoryBytes: freeNvm,
      freeVolatileMemoryBytes: freeRam,
    );
  }

  Future<List<RemoteProfileEntry>> _readProfiles(Reader reader) async {
    return _adapter
        .runExclusive(() async {
          await _adapter.connect(reader);
          final channel = await _manager.openSession();
          try {
            final profiles = await _manager.listProfiles(
              useChannel: channel,
              requireKnownState: true,
            );
            _cachedResourceInfo = await _readResourceInfoOnChannel(channel);
            _resourceCachedAt = DateTime.now();
            return profiles.map(_toRemoteProfile).toList(growable: false);
          } finally {
            await channel.close();
          }
        })
        .timeout(_profileReadTimeout);
  }

  RemoteProfileEntry _toRemoteProfile(EuiccProfile profile) => RemoteProfileEntry(
    iccid: profile.iccid,
    rawIccid: profile.rawIccid,
    alias: profile.displayName,
    enabled: profile.enabled,
  );

  bool _isTransientSwitchError(Object error) =>
      isTransientProfileSwitchError(error);

  /// Blocks until the eUICC answers again, or [timeout] elapses.
  ///
  /// Switching a profile resets the SIM, and the platform reports
  /// `CONNECTION_FAILED: Secure Element is not present` until the card is
  /// re-enumerated. Retrying before that only burns attempts, so this waits for
  /// the card instead of guessing a fixed delay.
  Future<bool> _waitForSecureElement(
    Reader reader, {
    Duration timeout = const Duration(seconds: 20),
  }) async {
    final deadline = DateTime.now().add(timeout);
    var first = true;
    while (DateTime.now().isBefore(deadline)) {
      try {
        await _adapter.runExclusive(() async {
          // connect() short-circuits while the adapter still believes it is
          // attached, which is exactly the state a mid-transaction failure
          // leaves behind, so drop the cached session before probing.
          if (first) {
            try {
              await _adapter.disconnect();
            } catch (_) {}
          }
          await _adapter.connect(reader);
        });
        return true;
      } catch (error) {
        first = false;
        if (!_isTransientSwitchError(error)) return false;
        await Future<void>.delayed(const Duration(milliseconds: 900));
      }
    }
    return false;
  }
  static int? _slotIndex(String? readerId) {
    if (readerId == null) return null;
    final match = RegExp(r'(?:SIM|slot)[^0-9]*([1-9][0-9]*)', caseSensitive: false)
        .firstMatch(readerId);
    final slot = int.tryParse(match?.group(1) ?? '');
    return slot == null ? null : slot - 1;
  }
}
