part of 'lamp_controller.dart';

String? deviceNameError(String input) {
  final name = input.trim();
  if (name.replaceAll('\u200b', '').trim().isEmpty) return '请输入设备名称';
  if (RegExp(
    r'[\x00-\x1f\x7f-\x9f\u2028\u2029\ud800-\udfff]',
    unicode: true,
  ).hasMatch(input)) {
    return '名称不能包含换行或控制字符';
  }
  if (utf8.encode(name).length > 48) return '名称不能超过 48 字节（约 16 个汉字）';
  return null;
}

String? clientNoteError(String input) {
  if (input.trim().isEmpty) return null;
  return deviceNameError(input)
      ?.replaceAll('设备名称', '备注')
      .replaceAll('名称', '备注');
}

class PairedClient {
  const PairedClient(
    this.id,
    this.connected, {
    this.name = '',
    this.note = '',
    this.labelsError = false,
  });

  final String id;
  final bool connected;
  final String name;
  final String note;
  final bool labelsError;

  String get displayName => note.isNotEmpty
      ? note
      : name.isNotEmpty
      ? name
      : '未知设备';
  String get address => [
    for (var i = 2; i < id.length; i += 2) id.substring(i, i + 2).toUpperCase(),
  ].join(':');
  String get addressType =>
      const ['公共地址', '随机地址', '公共身份地址', '随机身份地址'][int.parse(id[0])];

  static String _label(Object? value) =>
      value is String && deviceNameError(value) == null ? value.trim() : '';
}

extension DeviceManagement on LampController {
  // Report once on a new verified, bonded link. A failed optional label
  // update must never invalidate a successful control connection.
  Future<void> _reportClientName(DesktopLamp d) async {
    if (d.deviceId == null ||
        d.status['ble_client_name'] != true ||
        !_ble.connected) {
      return;
    }
    final generation = _generation;
    try {
      final name = await _clientName();
      if (name == null ||
          deviceNameError(name) != null ||
          _disposed ||
          generation != _generation ||
          !_ble.connected) {
        return;
      }
      await _bleRequest(
        d,
        'client-name',
        body: {'name': name.trim()},
        public: true,
      );
    } catch (_) {
      // The next successful connection will send the latest system name.
    }
  }

  BleManagementLink? get _managementLink {
    final link = _bleLink;
    if (link is! BleManagementLink) return null;
    final manager = link as BleManagementLink;
    return manager.supportsManagement ? manager : null;
  }

  bool get supportsManagement =>
      connected &&
      !preferences.demo &&
      (usingBle
          ? _managementLink != null
          : current?.status['admin_set'] is bool);

  bool get canRename =>
      adminAvailable &&
      (current!.demo ||
          (current!.deviceId != null &&
              current!.status['device_name'] is String));

  Future<bool> saveDeviceName(String input) async {
    final d = current;
    if (d == null || !canRename) return false;
    return _manage('正在保存设备名称', () async {
      final error = deviceNameError(input);
      if (error != null) throw LampException(error);
      final name = input.trim();
      if (d.demo) {
        d.name = name;
        d.status['device_name'] = name;
        return;
      }
      final body = {'device_name': name};
      final status = d.isBle
          ? await _bleRequest(d, 'manage', body: body)
          : await d.session!.manage(body);
      if (status['device_name'] != name || status['authenticated'] != true) {
        throw const LampException('未能确认设备名称，请刷新管理状态');
      }
      await _recordStatus(d, status);
    }, retryOnSessionExpired: true);
  }

  void _clearBleManager(DesktopLamp d, {bool keepConnectionInfo = false}) {
    _bleAdminToken = null;
    d.maintenance = null;
    d.homeKit = null;
    d.pairingStatus = null;
    d.supplySnapshot = null;
    d.pd = null;
    d.status = {
      for (final key in [
        'admin_set', 'configured', 'signed_ota', 'dev_board', 'app_test',
        // Public status is still available after a management logout.
        if (keepConnectionInfo) ...[
          'device_id',
          'ssid',
          'ip',
          'hostname',
          'version',
          'slot',
        ],
      ])
        if (d.status.containsKey(key)) key: d.status[key],
    };
  }

  // A notification contains targets only. Apply the authenticated range
  // without inventing hardware readings or overwriting a newer notification.
  LampState _bleTarget(DesktopLamp d, LampState next) {
    final config = d.powerConfig;
    if (config == null) return next;
    final min = config['min_pct'], max = config['max_pct'];
    if (min is! int || max is! int || min < 1 || min >= max || max > 100) {
      return next;
    }
    return LampState(
      on: next.on,
      brightness: next.brightness,
      cct: next.cct,
      min: min,
      max: max,
      version: next.version,
    );
  }

  Future<Json> _bleRequest(
    DesktopLamp d,
    String endpoint, {
    Json? body,
    bool public = false,
    bool recover = true,
  }) async {
    final generation = _generation;
    final manager = _managementLink;
    if (manager == null || !_ble.connected || _scanning) {
      throw const LampException('当前蓝牙连接不支持设备管理');
    }
    final token = public ? null : _bleAdminToken;
    if (!public && token == null) {
      throw const LampException('请先登录设备', status: 401);
    }
    try {
      final result = await manager.manage(endpoint, body: body, token: token);
      if (_disposed || generation != _generation || !_ble.connected) {
        throw const LampException('蓝牙连接已断开');
      }
      if (!public && endpoint == 'status' && result['authenticated'] == false) {
        throw const LampException('管理登录已过期，请重新登录', status: 401);
      }
      return result;
    } on LampException catch (error) {
      if (generation != _generation || public || !error.sessionExpired) rethrow;
      _clearBleManager(d, keepConnectionInfo: connected);
      if (!recover ||
          !canReusePassword(d) ||
          endpoint == 'logout' ||
          d != current ||
          !_ble.connected) {
        rethrow;
      }
      // Confirm the MAC again before renewing access. Only a read can
      // be replayed here, never a configuration or pairing command.
      await _readBleStatus(d);
      if (!await _restoreBleManager(d)) rethrow;
      if (body != null) throw const LampException('登录已恢复，请再次确认操作。');
      if (endpoint == 'status') return d.status;
      return _bleRequest(d, endpoint, recover: false);
    }
  }

  Future<Json> _readBleStatus(DesktopLamp d, {bool recover = true}) async {
    final status = await _bleRequest(
      d,
      'status',
      public: _bleAdminToken == null,
      recover: recover,
    );
    await _recordStatus(d, Json.of(status));
    if (d.light != null) d.light = _bleTarget(d, d.light!);
    await _syncBlePolicy(d);
    return status;
  }

  Future<LampState> _readBleReport(DesktopLamp d, {bool recover = true}) async {
    final snapshot = LampState.fromJson(
      await _bleRequest(d, 'light', recover: recover),
    );
    d.supplySnapshot = snapshot;
    _applyLightState(d, snapshot, polled: true);
    return snapshot;
  }

  // Called within an existing opening/management transaction. Never acquire
  // the controller's operation lock recursively or create an admin silently.
  Future<void> _authenticateBle(DesktopLamp d, String password) async {
    final generation = _generation;
    final response = await _bleRequest(
      d,
      'login',
      body: {'password': password},
      public: true,
    );
    final token = response['token'];
    if (token is! String || token.isEmpty) {
      throw const LampException('灯具未返回有效管理会话');
    }
    _bleAdminToken = token;
    try {
      await _readBleStatus(d, recover: false);
      if (generation != _generation || d != current || !_ble.connected) {
        throw const LampException('蓝牙连接已断开');
      }
      try {
        await _readBleReport(d, recover: false);
      } on LampException catch (error) {
        if (generation != _generation ||
            _bleAdminToken == null ||
            !_ble.connected) {
          rethrow;
        }
        _error = error.message;
      }
    } catch (_) {
      if (generation == _generation) {
        _clearBleManager(d, keepConnectionInfo: _ble.connected);
      }
      rethrow;
    }
  }

  Future<bool> _restoreBleManager(
    DesktopLamp d, {
    bool userInitiated = false,
  }) async {
    final generation = _generation;
    final id = d.deviceId;
    bool active() =>
        !_disposed &&
        _generation == generation &&
        d == current &&
        _managementLink != null &&
        _ble.connected &&
        id != null &&
        parseDeviceId(d.status['device_id']) == id &&
        d.status['admin_set'] == true;
    if (!active()) return false;
    final secret = await _readSecret(d);
    if (!active() ||
        secret == null ||
        !secret.hasPassword ||
        (!userInitiated && _signedOut.contains(id))) {
      return false;
    }
    try {
      await _authenticateBle(d, secret.password!);
    } on LampException catch (error) {
      if (error.invalidCredentials && active()) {
        await _deleteSecret(d);
        throw const LampException('已保存的管理密码已失效，请重新登录');
      }
      rethrow;
    }
    if (generation != _generation ||
        _disposed ||
        current != d ||
        !_ble.connected) {
      return false;
    }
    if (userInitiated) {
      _resumeLogin(d);
      await _persist();
    }
    return true;
  }

  Future<void> _resumeBleAccess(DesktopLamp d) async {
    final generation = _generation;
    try {
      await _restoreBleManager(d);
    } on _DeviceMismatch {
      rethrow;
    } catch (error) {
      // A management failure must not take down the bonded control link.
      if (generation == _generation && !_disposed && d == current) {
        _error = lampError(error);
      }
    }
  }

  Future<bool> loginBleManager(String password, {bool remember = true}) async {
    final d = current;
    if (d == null || !d.isBle || !supportsManagement || adminAvailable) {
      return false;
    }
    return _manage('正在登录设备', () async {
      final create = d.status['admin_set'] == false;
      if (d.status['admin_set'] is! bool) {
        throw const LampException('请刷新管理员状态再继续');
      }
      final size = utf8.encode(password).length;
      if (size == 0 || size > 64 || (create && size < 8)) {
        throw const LampException('请检查设备管理密码，首次设置须为 8–64 字节');
      }
      if (create) {
        await _bleRequest(d, 'manage', body: {'admin': password}, public: true);
        d.status = {...d.status, 'admin_set': true};
      }
      await _authenticateBle(d, password);
      await _rememberLogin(d, password, remember);
      await _persist();
    });
  }

  Future<bool> logoutBleManager() async => usingBle && await logout();

  Future<void> _preparePairing(
    DesktopLamp d,
    Json change, {
    required bool turnOff,
  }) async {
    final previous = d.pairingStatus;
    if (change.length == 1 && change['pair'] is bool) {
      if (change['pair'] == false) return;
      if (previous?['remote_pairing'] != true) {
        throw const LampException('请在灯具上使用 SW1 开启配对');
      }
      if (previous?['available'] == false ||
          previous?['pair_mode'] == true ||
          previous?['securing'] == true ||
          previous?['incomplete_bonds'] == true ||
          previous?['bonds'] == 5) {
        throw const LampException('请检查配对状态和剩余绑定名额');
      }
      if (d.light?.on != true) return;
      if (!turnOff) throw const LampException('请先关灯再启动配对');
      final off = d.demo
          ? d.light!.change(on: false)
          : d.isBle
          ? await _ble.write(on: false)
          : await d.session!.write(on: false);
      if (_disposed || d != current || off.on) {
        throw const LampException('未确认关灯，请刷新重试');
      }
      _applyLightState(d, off, polled: false);
      return;
    }
    if (change.length == 2 &&
        change['id'] is String &&
        change['note'] is String) {
      if (previous?['peer_labels'] != true ||
          d.pairedClients[change['id']]?.labelsError != false) {
        throw const LampException('未找到可编辑的蓝牙设备，请刷新列表');
      }
      final error = clientNoteError(change['note'] as String);
      if (error != null) throw LampException(error);
      return;
    }
    if (change.length != 2 ||
        change['confirm'] != true ||
        (change['clear'] != true && change['remove'] is! String)) {
      throw const LampException('请确认蓝牙配对操作');
    }
    if (d.isBle || d.status['lan_enabled'] == false) {
      throw const LampException('请通过局域网登录后解除蓝牙配对');
    }
    if (change.containsKey('remove') &&
        (!d.pairedClients.containsKey(change['remove']) ||
            previous?['pair_mode'] == true ||
            previous?['securing'] == true)) {
      throw const LampException('请先退出配对并刷新设备列表');
    }
  }

  Future<Json?> pairing([Json? change, bool turnOff = false]) async {
    final d = current;
    if (d == null || !adminAvailable || d.status['ble'] != true) return null;
    Json? response;
    final ok = await _manage(
      change == null ? '正在读取蓝牙配对' : '正在更新蓝牙配对',
      () async {
        if (current != d || !adminAvailable) {
          throw const LampException('请重新连接灯具');
        }
        if (change != null) {
          await _preparePairing(d, change, turnOff: turnOff);
        }
        final result = d.demo
            ? _demoPairing(d, change)
            : d.isBle
            ? await _bleRequest(d, 'ble', body: change)
            : await d.session!.pairing(change);
        if (change?['remove'] case final String id) {
          final rows = result['devices'];
          if (rows is! List ||
              rows.any((row) => row is! Map || row['id'] == id)) {
            throw const LampException('未确认删除结果，请刷新设备列表');
          }
        }
        if (change?['note'] case final String note) {
          final rows = result['devices'];
          if (rows is! List ||
              !rows.any(
                (row) =>
                    row is Map &&
                    row['id'] == change!['id'] &&
                    row['labels_error'] != true &&
                    row['note'] == note,
              )) {
            throw const LampException('未确认备注已保存，请刷新列表');
          }
        }
        response = d.pairingStatus = result;
        if (result['pair_mode'] case final bool active) {
          d.status = {
            ...d.status,
            'pair_mode': active,
            if (!active)
              'pair_ap': false
            else if (result['pair_ap'] is bool)
              'pair_ap': result['pair_ap'],
            if (active) 'developer_pending': false,
            if (result['ble_enabled'] is bool)
              'ble_enabled': result['ble_enabled'],
            if (result['bonds'] is int) 'ble_bonds': result['bonds'],
          };
        }
        await _reconcileBleRoutes(d, result);
      },
      retryOnSessionExpired: change == null,
    );
    return ok ? response : null;
  }

  Json _demoPairing(DesktopLamp d, Json? change) {
    final peers = d.pairingStatus == null
        ? {
            '0-02123456abcd': const PairedClient(
              '0-02123456abcd',
              true,
              name: 'MacBook Pro',
              note: '书房电脑',
            ),
            '1-c0ffee012345': const PairedClient(
              '1-c0ffee012345',
              false,
              name: 'Pixel 9',
            ),
          }
        : d.pairedClients;
    if (change?['clear'] == true) peers.clear();
    peers.remove(change?['remove']);
    final now = _now();
    if (change?['pair'] case final bool start) {
      d._demoPairUntil = start ? now.add(const Duration(minutes: 3)) : null;
    }
    final seconds = d._demoPairUntil?.difference(now).inSeconds ?? 0;
    return {
      'name': d.name,
      'ble_enabled': seconds > 0 || d._demoBleEnabled,
      'available': true,
      'remote_pairing': true,
      'pair_mode': seconds > 0,
      'remaining_s': seconds.clamp(0, 180),
      'bonds': peers.length,
      'connections': peers.values.where((p) => p.connected).length,
      'peer_labels': true,
      'devices': [
        for (final p in peers.values)
          {
            'id': p.id,
            'connected': p.connected,
            'name': p.name,
            'note': p.id == change?['id'] ? change!['note'] : p.note,
          },
      ],
    };
  }

  Future<bool> refreshManagement() async {
    final d = current;
    if (d == null || !supportsManagement) return false;
    return _manage('正在刷新设备管理', () async {
      if (d.isBle) {
        await _readBleStatus(d);
        if (!adminAvailable) return;
        await _readBleReport(d);
        d.pd = await _bleRequest(d, 'pd');
      } else {
        final session = d.session!;
        final status = await session.status();
        if (status['authenticated'] == false) {
          throw const LampException('会话已过期，请重新登录', status: 401);
        }
        await _recordStatus(d, status);
        _applyLightState(d, await session.read(), polled: true);
        d.pd = await session.pd();
      }
    }, retryOnSessionExpired: true);
  }

  Future<bool> changeManagement(String field, bool enabled) async {
    final d = current;
    if (d == null ||
        !adminAvailable ||
        (!supportsManagement && !(d.demo && field == 'ble_enabled')) ||
        !const {'developer', 'ble_enabled', 'lan_enabled'}.contains(field)) {
      return false;
    }
    return _manage('正在更新设备管理', () async {
      if (d.status['pair_mode'] == true && (field != 'developer' || enabled)) {
        throw const LampException('请先退出配对，再刷新管理状态');
      }
      if (field == 'developer' && enabled && d.light?.on != false) {
        throw const LampException('请先关灯再开启开发者模式');
      }
      if (field == 'lan_enabled' && !enabled && !d.isBle) {
        throw const LampException('请先通过已绑定的蓝牙连接登录管理，再停用局域网');
      }
      if (field == 'ble_enabled' &&
          (d.isBle ||
              (!enabled &&
                  (!d.configured || d.status['lan_enabled'] == false)))) {
        throw const LampException('请先在已配网的局域网连接下登录，再切换蓝牙开关');
      }
      if (d.demo) {
        d._demoBleEnabled = enabled;
        d.status[field] = enabled;
        return;
      }
      final body = {field: enabled};
      final Json result;
      try {
        result = d.isBle
            ? await _bleRequest(d, 'manage', body: body)
            : await d.session!.manage(body);
      } on LampException catch (error) {
        if (error.status == 409 && field == 'lan_enabled' && !enabled) {
          throw const LampException('请确认蓝牙已绑定并保持连接，待设备空闲后再次尝试。');
        }
        rethrow;
      }
      await _recordStatus(d, {...d.status, ...result});
      if (d.isBle && field == 'developer') await _syncBlePolicy(d);
    });
  }
}
