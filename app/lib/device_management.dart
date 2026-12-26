part of 'lamp_controller.dart';

extension DeviceManagement on LampController {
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

  void _clearBleManager(DesktopLamp d) {
    _bleAdminToken = null;
    d.maintenance = null;
    d.homeKit = null;
    d.supplySnapshot = null;
    d.pd = null;
    d.status = {
      for (final key in ['admin_set', 'configured', 'signed_ota', 'dev_board'])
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
  }) async {
    final generation = _generation;
    final manager = _managementLink;
    if (manager == null || !_ble.connected || _scanning) {
      throw const LampException('当前蓝牙连接不支持设备管理');
    }
    final token = public ? null : _bleAdminToken;
    if (!public && token == null) {
      throw const LampException('请先登录蓝牙管理', status: 401);
    }
    try {
      final result = await manager.manage(endpoint, body: body, token: token);
      if (_disposed || generation != _generation || !_ble.connected) {
        throw const LampException('蓝牙连接已断开');
      }
      return result;
    } on LampException catch (error) {
      if (generation == _generation && !public && error.status == 401) {
        _clearBleManager(d);
      }
      rethrow;
    }
  }

  Future<Json> _readBleStatus(DesktopLamp d) async {
    final status = await _bleRequest(
      d,
      'status',
      public: _bleAdminToken == null,
    );
    if (_bleAdminToken != null && status['authenticated'] == false) {
      _clearBleManager(d);
      throw const LampException('蓝牙管理会话已过期，请重新登录', status: 401);
    }
    d.status = Json.of(status);
    if (d.light != null) d.light = _bleTarget(d, d.light!);
    await _syncBlePolicy(d);
    return status;
  }

  Future<LampState> _readBleReport(DesktopLamp d) async {
    final snapshot = LampState.fromJson(await _bleRequest(d, 'light'));
    d.supplySnapshot = snapshot;
    _applyLightState(d, snapshot, polled: true);
    return snapshot;
  }

  Future<bool> loginBleManager(String password) async {
    final d = current;
    if (d == null || !d.isBle || !supportsManagement || adminAvailable) {
      return false;
    }
    return _manage('正在登录蓝牙管理', () async {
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
        await _readBleStatus(d);
      } catch (_) {
        _clearBleManager(d);
        rethrow;
      }
      try {
        await _readBleReport(d);
      } on LampException catch (error) {
        if (!adminAvailable) rethrow;
        _error = error.message;
      }
    });
  }

  Future<bool> logoutBleManager() async {
    final d = current;
    if (d == null || !d.isBle || !adminAvailable) return false;
    return _manage('正在退出蓝牙管理', () async {
      try {
        await _bleRequest(d, 'logout', body: {});
      } finally {
        _clearBleManager(d);
      }
    });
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
        _recordStatus(d, status);
        _applyLightState(d, await session.read(), polled: true);
        d.pd = await session.pd();
      }
    }, retryOnSessionExpired: true);
  }

  Future<bool> changeManagement(String field, bool enabled) async {
    final d = current;
    if (d == null ||
        !adminAvailable ||
        !supportsManagement ||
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
      d.status = {...d.status, ...result};
      if (d.isBle && field == 'developer') await _syncBlePolicy(d);
    });
  }
}
