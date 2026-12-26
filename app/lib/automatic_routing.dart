part of 'lamp_controller.dart';

extension AutomaticRouting on LampController {
  bool _canManageOtherRoute(DesktopLamp source) =>
      !_disposed &&
      !Platform.isAndroid &&
      current == source &&
      connected &&
      !source.demo &&
      source.deviceId != null;

  // Consult both kinds of saved records even in a single-transport mode.
  // A paused connection still belongs to this lamp.
  bool hasSavedOtherRoute(DesktopLamp source) =>
      source.deviceId != null &&
      _saved.values.any(
        (d) =>
            d.deviceId == source.deviceId &&
            d.isBle != source.isBle &&
            !d.bleBondLost,
      );

  bool canPairOtherRoute(DesktopLamp source) =>
      _canManageOtherRoute(source) && !hasSavedOtherRoute(source);

  // Only the lamp can map this computer's typed identity to a bond.
  // CoreBluetooth's peripheral UUID refers to the lamp, not the computer.
  DesktopLamp? savedBleFor(DesktopLamp source) {
    if (source.deviceId == null || source.isBle) return null;
    final matches = _saved.values.where(
      (d) => d.isBle && d.deviceId == source.deviceId,
    );
    return matches.where((d) => !d.bleBondLost).firstOrNull ??
        matches.firstOrNull;
  }

  // Reject incomplete snapshots, including duplicate or malformed rows.
  Set<String>? _bondIds(Json? info) {
    if (info == null ||
        info['available'] != true ||
        info['incomplete_bonds'] == true ||
        info['securing'] == true ||
        info['pending'] == true) {
      return null;
    }
    final peers = info['devices'];
    if (peers is! List || peers.length != info['bonds']) return null;
    final ids = <String>{};
    for (final row in peers) {
      if (row is! Map || row['connected'] is! bool) return null;
      final id = parseBlePeerId(row['id']);
      if (id == null || !ids.add(id)) return null;
    }
    return ids;
  }

  bool hasCompleteBondList(Json? info) => _bondIds(info) != null;

  bool confirmsLocalBond(DesktopLamp route, Json? info) =>
      !route.bleBondLost &&
      route.blePeerId != null &&
      _bondIds(info)?.contains(route.blePeerId) == true;

  Future<void> _reconcileBleRoutes(DesktopLamp source, Json info) async {
    if (!_canManageOtherRoute(source) || source.isBle) return;
    final ids = _bondIds(info);
    if (ids == null) return;
    var changed = false;
    _saved.removeWhere((_, route) {
      if (!route.isBle || route.deviceId != source.deviceId) return false;
      if (ids.isEmpty) {
        // The active, authenticated LAN entry keeps this lamp in the sidebar.
        changed = true;
        return true;
      }
      if (!route.bleBondLost &&
          route.blePeerId != null &&
          !ids.contains(route.blePeerId)) {
        route.bleBondLost = true;
        changed = true;
      }
      return false;
    });
    if (changed) await _persist();
  }

  // Upgrade old saved records over an encrypted link without requesting
  // a new pairing or switching the selected transport away from LAN.
  Future<bool> verifySavedBle(DesktopLamp source) async {
    final route = savedBleFor(source);
    if (!_canManageOtherRoute(source) ||
        route == null ||
        busy ||
        _scanning ||
        _ble is! BleReconnectLink ||
        preferences.mode == LinkMode.lan) {
      return false;
    }
    return _manage('正在验证本机蓝牙配对', () async {
      if (current != source || !connected) throw const LampException('请重新连接灯具');
      _switchTarget();
      try {
        await _openBle(route);
        if (parseBlePeerId(route.status['ble_peer_id']) == null) {
          throw const LampException('灯具未返回本机蓝牙身份，请更新固件后重新验证。');
        }
      } finally {
        route.online = false;
        if (!_disposed && current == source) _switchTarget();
      }
    });
  }

  // Public BLE status exposes the lamp's own LAN endpoints even before the
  // optional BLE administrator login. Only LAN status can verify the route.
  Future<DesktopLamp?> identifyPairedLan(DesktopLamp source) async {
    if (!source.isBle || !canPairOtherRoute(source) || bleOnly) return null;
    final id = source.deviceId!;
    final ip = InternetAddress.tryParse(source.status['ip']?.toString() ?? '');
    final host = source.status['hostname']?.toString().trim().toLowerCase();
    final addresses = [
      if (ip != null &&
          ip.type == InternetAddressType.IPv4 &&
          ip.address != '0.0.0.0')
        ip.address,
      if (host != null && RegExp(r'^[a-z0-9-]+\.local$').hasMatch(host)) host,
    ];
    for (final address in addresses) {
      if (busy || !canPairOtherRoute(source)) return null;
      final lamp = await identify(address, expectedDeviceId: id);
      if (lamp != null && !lamp.requiresLogin) {
        if (!_saved.containsValue(lamp)) lamp.session?.close();
        _error = '请先通过蓝牙完成管理员设置和 Wi-Fi 配网。';
        _emit();
        return null;
      }
      if (lamp != null) return lamp;
    }
    if (addresses.isEmpty) {
      _error = '灯具尚未取得局域网地址，请检查 Wi-Fi 和局域网管理开关。';
      _emit();
    }
    return null;
  }

  // The Android device page still selects individual connections. Desktop
  // groups only verified station MACs, never names, suffixes or BLE handles.
  List<DesktopLamp> get visibleLamps {
    if (Platform.isAndroid || preferences.demo) return devices;
    final rows = <Object, DesktopLamp>{};
    for (final route in devices) {
      final key = route.deviceId ?? route;
      final previous = rows[key];
      if (previous == null ||
          route == current ||
          (previous != current && _prefer(route, previous))) {
        rows[key] = route;
      }
    }
    return rows.values.toList(growable: false);
  }

  List<DesktopLamp> routesFor(DesktopLamp lamp) => devices
      .where(
        (d) =>
            d == lamp ||
            (!Platform.isAndroid &&
                lamp.deviceId != null &&
                d.deviceId == lamp.deviceId),
      )
      .toList(growable: false);

  bool _prefer(DesktopLamp a, DesktopLamp b) {
    if (_allowed(a) != _allowed(b)) return _allowed(a);
    return a.paused != b.paused ? !a.paused : !a.isBle && b.isBle;
  }

  DesktopLamp? _preferredRoute(DesktopLamp lamp) {
    DesktopLamp? best;
    for (final route in routesFor(lamp)) {
      if (best == null || _prefer(route, best)) best = route;
    }
    return best;
  }

  DesktopLamp? _otherRoute(DesktopLamp lamp) {
    if (Platform.isAndroid ||
        preferences.mode != LinkMode.automatic ||
        lamp.demo ||
        lamp.deviceId == null ||
        lamp.paused) {
      return null;
    }
    return _saved.values
        .where(
          (d) =>
              d.isBle != lamp.isBle &&
              !d.paused &&
              !d.bleBondLost &&
              d.deviceId == lamp.deviceId,
        )
        .firstOrNull;
  }

  bool canResumeOfflineBle(DesktopLamp source) {
    if (_disposed ||
        Platform.isAndroid ||
        current != source ||
        source.demo ||
        source.paused ||
        source.online ||
        preferences.mode != LinkMode.automatic) {
      return false;
    }
    final ble = savedBleFor(source);
    return ble != null && ble.paused && !ble.bleBondLost;
  }

  Future<bool> resumeSavedBle(DesktopLamp source) async {
    final offline = canResumeOfflineBle(source);
    if (busy || (!offline && !_canManageOtherRoute(source))) return false;
    final ble = savedBleFor(source);
    if (ble == null || !ble.paused || ble.bleBondLost) return false;
    ble.paused = false;
    final saved = _persist();
    _emit();
    // Reuse automatic routing so LAN still wins if it just came back.
    if (offline) await refresh(details: true);
    return saved;
  }

  // Keep LAN checks independent of BLE notifications, reads and reconnect
  // backoff. The user can keep controlling the lamp throughout a LAN timeout.
  void _scheduleLanProbe({bool immediate = false}) {
    if (_disposed || !usingBle || _repairingBle) return;
    final lan = _otherRoute(current!);
    if (lan == null) return;
    if (immediate) {
      _probeDue = true;
      _lanProbeTimer?.cancel();
      _lanProbeTimer = null;
    }
    if (_probingLan != null ||
        busy ||
        _scanning ||
        _requestInFlight ||
        _sliderTimer != null ||
        _reconcileNeeded) {
      return;
    }
    if (_probeDue) {
      _probeDue = false;
      _lanProbeTask = _probeLan(lan);
    } else if (_started) {
      _lanProbeTimer ??= Timer(Duration(seconds: _visible ? 10 : 30), () {
        _lanProbeTimer = null;
        _scheduleLanProbe(immediate: true);
      });
    }
  }

  Future<void> _probeLan(DesktopLamp lan) async {
    final generation = _generation;
    final session = lan.session!;
    final ble = current!;
    final before = ble.light;
    final previousBoot = lan._lastKnownBoot;
    final networkWake = _networkChanged;
    _probingLan = lan;
    bool active() =>
        !_disposed &&
        _generation == generation &&
        _probingLan == lan &&
        session == lan.session &&
        _saved[lan.address] == lan;
    try {
      if (networkWake) {
        _networkChanged = false;
        session.networkChanged();
      }
      await _restoreToken(lan);
      if (!active() || _networkChanged) return;
      final status = await session.status();
      if (!active() || _networkChanged) return;
      await _recordStatus(lan, status);
      if (!active()) return;
      if (status['authenticated'] == false) session.clearSession();
      if (session.authenticated) {
        final state = await session.read();
        if (!active()) return;
        lan.light = state;
      } else {
        final attempt = await _trySilentRelogin(
          lan,
          userInitiated: false,
          previousBoot: previousBoot,
          currentBoot: status['boot']?.toString(),
        );
        if (!active() || !attempt.ok) return;
      }
      // A newer notification or control operation may have overtaken the
      // readback. Never discard a queued edit in order to change transports.
      if (!lan.signedIn ||
          lan.status['authenticated'] == false ||
          _networkChanged ||
          busy ||
          _scanning ||
          _requestInFlight ||
          _sliderTimer != null ||
          _reconcileNeeded ||
          _powerPending ||
          (ble.online && !identical(before, ble.light)) ||
          _otherRoute(ble) != lan) {
        return;
      }
      lan.online = true;
      _probingLan = null;
      _switchTarget();
      _selected = lan;
      unawaited(_persist());
      _emit();
      _schedulePoll();
    } catch (_) {
      // Failure on the standby transport must not replace the active BLE
      // status or its last command error.
      if (active()) lan.online = false;
    } finally {
      if (active()) {
        _probingLan = null;
        _lanProbeTask = null;
        // A network event can be the first wake notification after sleep.
        // If LAN is still unavailable, also check the native BLE handle.
        if (networkWake &&
            !_networkChanged &&
            !_requestInFlight &&
            _opening == null &&
            defaultTargetPlatform == TargetPlatform.macOS) {
          _wake();
        }
        _scheduleLanProbe();
      }
    }
  }
}
