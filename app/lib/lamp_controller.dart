import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'discovery.dart';
import 'lamp_connection.dart';

class DesktopLamp {
  DesktopLamp({
    required this.name,
    required this.address,
    this.demo = false,
    this.online = false,
    this.light,
    this.status = const {},
    LanLamp? session,
  }) : session = demo ? null : (session ?? LanLamp(address));

  final String name;
  final String address;
  final bool demo;
  bool online;
  LampState? light;
  Json status;
  Json? homeKit;
  Json? maintenance;
  LanLamp? session;

  String get host => status['hostname']?.toString() ?? address;
  String get ip {
    final ip = status['ip'];
    return ip is String && ip.isNotEmpty ? ip : address;
  }

  bool get configured => status['configured'] != false;
  bool get signedIn => demo || session?.authenticated == true;
  Json? get powerConfig => status['lamp_power'] as Json?;
  bool get powerUnset =>
      powerConfig?['full_mw'] == 0 || light?.supplyKind == SupplyKind.unset;
}

enum UpdateStage {
  uploading,
  installing,
  reconnecting,
  success,
  rollback,
  unconfirmed,
  failed,
}

class FirmwareRun {
  const FirmwareRun(
    this.device,
    this.firmware,
    this.before,
    this.stage, {
    this.progress = 0,
    this.detail = '',
  });

  final DesktopLamp device;
  final FirmwareImage firmware;
  final Json before;
  final UpdateStage stage;
  final double progress;
  final String detail;

  FirmwareRun next(
    UpdateStage stage, {
    double progress = 0,
    String detail = '',
  }) => FirmwareRun(
    device,
    firmware,
    before,
    stage,
    progress: progress,
    detail: detail,
  );
}

class LampController extends ChangeNotifier {
  LampController(
    this.preferences, {
    this.savePreferences,
    LanLamp Function(String address)? createSession,
    Future<List<SavedLamp>> Function()? discoverLan,
    this.pollInterval = const Duration(seconds: 1),
    this.fastPollInterval = const Duration(milliseconds: 240),
    this.coalesceInterval = const Duration(milliseconds: 120),
  }) : _createSession = createSession ?? LanLamp.new,
       discoverLan = discoverLan ?? discoverLanLamps {
    for (final device in preferences.devices) {
      try {
        final address = LanLamp.parseAddress(
          device.address,
        ).authority.toLowerCase();
        _saved.putIfAbsent(
          address,
          () => DesktopLamp(
            name: device.name,
            address: address,
            session: _createSession(address),
          ),
        );
      } on LampException {
        // Ignore malformed historical addresses.
      }
    }
    if (!preferences.demo && _saved.isEmpty) {
      try {
        final address = LanLamp.parseAddress(
          preferences.address,
        ).authority.toLowerCase();
        _saved[address] = DesktopLamp(
          name: '玄晖',
          address: address,
          session: _createSession(address),
        );
      } on LampException {
        // An empty catalogue can be repaired by adding a lamp.
      }
    }
    if (!preferences.demo) {
      _selected = _preferredSavedLamp();
    }
  }

  static const _demoPower = <String, dynamic>{
    'protocol': 'USB PD',
    'requested_mv': 20000,
    'available_ma': 3000,
    'input_budget_mw': 54000,
    'scale_ppm': 1000000,
  };

  static DesktopLamp _demoLamp(
    String name,
    String address, {
    String? hostname,
    bool online = true,
    bool configured = true,
    bool on = false,
    int brightness = 62,
  }) {
    return DesktopLamp(
      name: name,
      address: address,
      demo: true,
      online: online,
      light: LampState(
        on: on,
        brightness: brightness,
        canStart: configured,
        outputState: on ? 'running' : 'idle',
        outputEn: on,
        outputActive: on,
        power: _demoPower,
      ),
      status: {
        'configured': true,
        'project': 'xuanhui-hub',
        'model': 'XH-HUB-01',
        'version': '1.0.0',
        'slot': 'ota_0',
        'target': 'ota_1',
        'capacity': 1700 * 1024,
        'ssid': 'Studio_2.4G',
        if (hostname != null || address.endsWith('.local'))
          'hostname': hostname ?? address,
        'ip': address,
        'homekit': true,
        'lamp_power': {
          'full_mw': configured ? 24000 : 0,
          'idle_mw': configured ? 800 : 0,
          'min_pct': 1,
          'max_pct': 100,
        },
      },
    );
  }

  final _demoDevices = [
    _demoLamp(
      '玄晖 · 书桌主灯',
      '192.168.1.108',
      hostname: 'xuanhui-hub-a1b1.local',
      on: true,
    ),
    _demoLamp(
      '玄晖 · 卧室台灯',
      'xuanhui-hub-a1b2.local',
      configured: false,
      brightness: 50,
    ),
    _demoLamp('玄晖 · 客厅阅读灯', 'xuanhui-hub-9f02.local', online: false),
    _demoLamp('玄晖 · 模拟灯具', '模拟设备', brightness: 50),
  ];
  final _saved = <String, DesktopLamp>{};
  DesktopLamp? _selected;
  int _demoSelected = 0;
  PanelPreferences preferences;
  final Future<void> Function(PanelPreferences)? savePreferences;
  final LanLamp Function(String address) _createSession;
  final Future<List<SavedLamp>> Function() discoverLan;
  final Duration pollInterval;
  final Duration fastPollInterval;
  final Duration coalesceInterval;

  Timer? _sliderTimer;
  Timer? _pollTimer;
  bool _visible = false;
  bool _disposed = false;
  bool _requestInFlight = false;
  bool _reconcileNeeded = false;
  bool _preserveErrorOnReconcile = false;
  int _postWriteChecksRemaining = 0;
  int _generation = 0;
  int _brightnessEdit = 0;
  int _cctEdit = 0;
  int? _sliderValue;
  int? _cctValue;
  int? _queuedBrightness;
  int? _queuedCct;
  bool? _queuedPower;
  bool _powerPending = false;
  String? _error;
  String? operation;
  FirmwareRun? firmwareRun;

  DesktopLamp? _preferredSavedLamp() {
    String? key;
    try {
      key = LanLamp.parseAddress(preferences.address).authority.toLowerCase();
    } on LampException {
      key = preferences.address.trim().toLowerCase();
    }
    return _saved[key] ?? _saved.values.firstOrNull;
  }

  List<DesktopLamp> get devices =>
      preferences.demo ? _demoDevices : _saved.values.toList(growable: false);
  DesktopLamp? get current =>
      preferences.demo ? _demoDevices[_demoSelected] : _selected;
  LampState? get lamp => current?.light;
  int get brightness => _sliderValue ?? lamp?.brightness ?? 62;
  int get cct => _cctValue ?? lamp?.cct ?? 3286;
  bool get busy => operation != null;
  bool get connecting => operation == '正在连接';
  bool get bleOnly => !preferences.demo && preferences.mode == LinkMode.ble;
  bool get connected =>
      !bleOnly && current?.online == true && current?.signedIn == true;
  bool get adminAvailable =>
      connected && (!preferences.demo || preferences.mode != LinkMode.ble);
  bool get canAdjust =>
      connected &&
      !busy &&
      !_reconcileNeeded &&
      lamp?.on == true &&
      !_powerPending;
  bool get canToggle =>
      connected &&
      !busy &&
      !_reconcileNeeded &&
      !_powerPending &&
      (lamp?.on == true || lamp?.canStart == true);
  String? get error => _error;
  String get linkLabel {
    if (connecting) return '正在连接 LAN';
    if (bleOnly) return '仅 BLE（待固件支持）';
    if (current == null) return '未添加设备';
    if (current?.online != true) return '离线';
    if (preferences.demo) {
      return preferences.mode == LinkMode.ble ? '模拟 · BLE' : '模拟 · LAN';
    }
    return current?.signedIn == true ? 'LAN 已连接' : '待登录';
  }

  String get lightMessage {
    if (_error case final error?) return error;
    if (operation case final label?) return label;
    if (bleOnly) return '实机 BLE 需要灯端 GATT 支持';
    if (current == null) return '请先在设备管理中添加灯具';
    if (current?.online != true) return '设备离线，请检查局域网和电源';
    if (current?.signedIn != true) return '设备在线，请登录后控灯';
    if (current?.powerUnset == true) return '未配置灯具功率，暂不可开灯';
    if (_powerPending || lamp?.pending == true) return '正在同步灯具状态';
    if (lamp?.on == true && lamp?.outputActive == false) {
      return '正在开启灯光，等待输出确认';
    }
    if (lamp?.on == false &&
        (lamp?.outputActive == true || lamp?.outputEn == true)) {
      return '正在关闭灯光，等待输出确认';
    }
    if (lamp?.on == false && lamp?.canStart == false) {
      final kind = lamp?.supplyKind;
      return kind == SupplyKind.normal || kind == SupplyKind.limited
          ? '正在等待灯具就绪'
          : '当前供电条件暂不可开灯';
    }
    return lamp?.on == true ? '灯已开启' : '灯已关闭，保留亮度与色温';
  }

  void _emit() {
    if (!_disposed) notifyListeners();
  }

  void setVisible(bool visible) {
    _visible = visible;
    _pollTimer?.cancel();
    _pollTimer = null;
    if (visible) {
      unawaited(refresh());
      _schedulePoll();
    } else {
      _flush();
    }
  }

  void _schedulePoll() {
    _pollTimer?.cancel();
    _pollTimer = null;
    final device = current;
    if (_disposed ||
        bleOnly ||
        busy ||
        _requestInFlight ||
        device == null ||
        device.session == null) {
      return;
    }
    if (_reconcileNeeded) {
      final generation = _generation;
      _pollTimer = Timer(Duration.zero, () {
        if (!_disposed && _generation == generation) {
          unawaited(refresh(reconcile: true));
        }
      });
      return;
    }
    final fast =
        device.signedIn && (lamp?.needsFastPoll == true || _powerPending);
    if (!_visible && !(fast && _postWriteChecksRemaining > 0)) return;
    final delay = fast ? fastPollInterval : pollInterval;
    final generation = _generation;
    _pollTimer = Timer(delay, () {
      if (_disposed || _generation != generation) return;
      final followUp = !_visible && _postWriteChecksRemaining > 0;
      if (followUp) _postWriteChecksRemaining--;
      unawaited(refresh(reconcile: followUp));
    });
  }

  void select(DesktopLamp device) {
    if (busy || !devices.contains(device) || current == device) return;
    _switchTarget();
    if (device.demo) {
      _demoSelected = _demoDevices.indexOf(device);
    } else {
      _selected = device;
      unawaited(_persist());
    }
    _emit();
    unawaited(refresh());
    _schedulePoll();
  }

  Future<void> updatePreferences(LinkMode mode, bool demo) async {
    if (busy) return;
    _switchTarget();
    preferences = PanelPreferences(
      mode: mode,
      demo: demo,
      address: preferences.address,
      devices: preferences.devices,
    );
    if (!demo && _selected == null && _saved.isNotEmpty) {
      _selected = _preferredSavedLamp();
    }
    _emit();
    await _persist();
    unawaited(refresh());
    _schedulePoll();
  }

  Future<void> _persist() async {
    final value = PanelPreferences(
      demo: preferences.demo,
      mode: preferences.mode,
      address: _selected?.address ?? preferences.address,
      devices: _saved.values
          .map((device) => SavedLamp(device.name, device.address))
          .toList(),
    );
    preferences = value;
    try {
      await savePreferences?.call(value);
    } catch (_) {
      _error = '无法保存本机设置';
      _emit();
    }
  }

  Future<DesktopLamp?> identify(String input) async {
    if (busy || bleOnly) return null;
    DesktopLamp? candidate;
    await _manage('正在连接', () async {
      if (preferences.demo) {
        candidate = _demoDevices.firstWhere(
          (d) => d.address == input.trim(),
          orElse: () => _demoDevices[1],
        );
        return;
      }
      final address = LanLamp.parseAddress(input).authority.toLowerCase();
      final existing = _saved[address];
      final session = existing?.session ?? _createSession(address);
      try {
        final status = await session.status();
        candidate =
            existing ??
            DesktopLamp(
              name: '玄晖',
              address: address,
              session: _createSession(address),
            );
        candidate!
          ..status = status
          ..online = true;
      } finally {
        if (existing == null) session.close();
      }
    });
    return candidate;
  }

  Future<bool> activate(DesktopLamp device, {String password = ''}) async {
    if (busy || bleOnly) return false;
    final result = await _manage('正在连接', () async {
      if (!device.demo && device.configured && !device.signedIn) {
        if (password.isEmpty) throw const LampException('请输入设备管理密码');
        final session = device.session!;
        device.light = await session.connect(password);
        device.status = await session.status();
        device.online = true;
      }
      _switchTarget();
      if (device.demo) {
        _demoSelected = _demoDevices.indexOf(device);
      } else {
        _saved[device.address] = device;
        _selected = device;
        await _persist();
      }
    });
    if (result) _schedulePoll();
    return result;
  }

  bool _applyLightState(
    DesktopLamp device,
    LampState next, {
    required bool polled,
  }) {
    final prev = device.light;
    final restarted =
        prev != null &&
        prev.boot != null &&
        next.boot != null &&
        prev.boot != next.boot;
    if (restarted) {
      _discardEdits();
    }
    final stale =
        prev != null &&
        !restarted &&
        prev.version != null &&
        next.version != null &&
        (next.version! < prev.version! ||
            (next.version == prev.version &&
                prev.sampleMs != null &&
                next.sampleMs != null &&
                next.sampleMs! < prev.sampleMs!));
    if (_queuedPower == true &&
        (stale ||
            next.on ||
            !next.canStart ||
            (polled && prev?.version != next.version))) {
      _queuedPower = null;
      _powerPending = false;
    }
    if (stale) return restarted;
    device.light = next;
    final powerConfig = device.status['lamp_power'];
    if (powerConfig is Json &&
        next.power['min_pct'] is int &&
        next.power['max_pct'] is int) {
      powerConfig['min_pct'] = next.min;
      powerConfig['max_pct'] = next.max;
    }
    if (!next.needsFastPoll) _postWriteChecksRemaining = 0;
    return restarted;
  }

  void _handleSessionExpired(DesktopLamp device, Object error) {
    device.session?.clearSession();
    device.online = true;
    device.homeKit = null;
    device.maintenance = null;
    _discardEdits();
    _reconcileNeeded = false;
    _preserveErrorOnReconcile = false;
    _postWriteChecksRemaining = 0;
    _error = lampError(error);
  }

  Future<void> refresh({bool details = false, bool reconcile = false}) async {
    final device = current;
    final session = device?.session;
    if (!(_visible || details || reconcile) ||
        device == null ||
        session == null ||
        bleOnly ||
        busy ||
        _requestInFlight ||
        (!reconcile && _sliderTimer != null)) {
      return;
    }
    final generation = _generation;
    final wasOnline = device.online;
    final preserveError = _preserveErrorOnReconcile;
    _pollTimer?.cancel();
    _pollTimer = null;
    _requestInFlight = true;
    try {
      if (details || !wasOnline || !device.signedIn) {
        final status = await session.status();
        if (_generation != generation) return;
        device.status = status;
        device.online = true;
        if (device.signedIn && status['authenticated'] == false) {
          _handleSessionExpired(
            device,
            const LampException('会话已失效，请重新登录', status: 401),
          );
          return;
        }
      }
      if (device.signedIn) {
        final state = await session.read();
        if (_generation != generation) return;
        device.online = true;
        final restarted = _applyLightState(device, state, polled: true);
        if (restarted) {
          final status = await session.status();
          if (_generation != generation) return;
          device.status = status;
        }
      }
      _reconcileNeeded = false;
      _preserveErrorOnReconcile = false;
      if (!preserveError && (!wasOnline || reconcile || device.signedIn)) {
        _error = null;
      }
    } catch (error) {
      if (_generation != generation) return;
      if (error is LampException && error.sessionExpired) {
        _handleSessionExpired(device, error);
      } else {
        _discardEdits();
        _reconcileNeeded = false;
        _preserveErrorOnReconcile = false;
        _postWriteChecksRemaining = 0;
        _error = lampError(error);
        if (error is! LampException) device.online = false;
      }
    } finally {
      if (_generation == generation) {
        _requestInFlight = false;
        _emit();
        if (_queuedBrightness != null ||
            _queuedCct != null ||
            _queuedPower != null) {
          unawaited(_drain());
        } else {
          _schedulePoll();
        }
      }
    }
  }

  void previewBrightness(int value) {
    if (!canAdjust) return;
    final min = lamp?.min ?? 1;
    final max = lamp?.max ?? 100;
    final clamped = value.clamp(min, max);
    _brightnessEdit++;
    _sliderValue = _queuedBrightness = clamped;
    _schedule();
  }

  void previewCct(int value) {
    if (!canAdjust) return;
    final clamped = value.clamp(2700, 5000);
    _cctEdit++;
    _cctValue = _queuedCct = clamped;
    _schedule();
  }

  void _schedule() {
    _sliderTimer ??= Timer(coalesceInterval, _flush);
    _emit();
  }

  void commitBrightness(int value) {
    if (!canAdjust) return;
    final min = lamp?.min ?? 1;
    final max = lamp?.max ?? 100;
    final clamped = value.clamp(min, max);
    if (clamped != brightness) previewBrightness(clamped);
    _flush();
  }

  void commitCct(int value) {
    if (!canAdjust) return;
    final clamped = value.clamp(2700, 5000);
    if (clamped != cct) previewCct(clamped);
    _flush();
  }

  void togglePower() {
    if (!canToggle) return;
    _sliderTimer?.cancel();
    _sliderTimer = null;
    _queuedBrightness = _queuedCct = null;
    _sliderValue = _cctValue = null;
    _queuedPower = !(lamp?.on ?? false);
    _powerPending = true;
    _flush();
    _emit();
  }

  void _flush() {
    _sliderTimer?.cancel();
    _sliderTimer = null;
    unawaited(_drain());
  }

  Future<void> _drain() async {
    final device = current;
    if (busy ||
        _requestInFlight ||
        _reconcileNeeded ||
        _sliderTimer != null ||
        !connected ||
        device == null) {
      return;
    }
    final brightness = _queuedBrightness;
    final cct = _queuedCct;
    final power = _queuedPower;
    if (brightness == null && cct == null && power == null) {
      _schedulePoll();
      return;
    }
    final generation = _generation;
    final brightnessEdit = _brightnessEdit;
    final cctEdit = _cctEdit;
    _queuedBrightness = _queuedCct = null;
    _queuedPower = null;
    _pollTimer?.cancel();
    _pollTimer = null;
    _requestInFlight = true;
    try {
      final state = device.demo
          ? await Future<LampState?>.delayed(
              const Duration(milliseconds: 45),
              () => device.light?.change(
                on: power,
                brightness: brightness,
                cct: cct,
              ),
            )
          : await device.session!.write(
              on: power,
              brightness: brightness,
              cct: cct,
            );
      if (generation != _generation) return;
      if (state != null) {
        _applyLightState(device, state, polled: false);
        if (!device.demo && state.needsFastPoll) {
          _postWriteChecksRemaining = 12;
        }
      }
      if (brightnessEdit == _brightnessEdit) _sliderValue = null;
      if (cctEdit == _cctEdit) _cctValue = null;
      if (power != null) _powerPending = false;
      _error = null;
    } catch (error) {
      if (generation != _generation) return;
      if (error is LampException && error.sessionExpired) {
        _handleSessionExpired(device, error);
      } else {
        // Never auto-replay a failed or timed-out write; read back the lamp's
        // current state first so local wheel / HomeKit changes are preserved.
        _discardEdits();
        _error = lampError(error);
        if (!device.demo) {
          _reconcileNeeded = true;
          _preserveErrorOnReconcile = error is LampException;
        }
      }
    } finally {
      if (generation == _generation) {
        _requestInFlight = false;
        _emit();
        if (_reconcileNeeded) {
          unawaited(refresh(reconcile: true));
        } else if (_queuedBrightness != null ||
            _queuedCct != null ||
            _queuedPower != null) {
          unawaited(_drain());
        } else {
          _schedulePoll();
        }
      }
    }
  }

  Future<bool> _manage(String label, Future<void> Function() action) async {
    if (busy || _disposed) return false;
    operation = label;
    _error = null;
    _discardEdits();
    _pollTimer?.cancel();
    _pollTimer = null;
    _emit();
    try {
      // Let the current refresh or light write finish before issuing a config write.
      while (_requestInFlight && !_disposed) {
        await Future<void>.delayed(const Duration(milliseconds: 30));
      }
      if (_disposed) return false;
      await action();
      return true;
    } catch (error) {
      if (error is LampException &&
          error.sessionExpired &&
          current != null &&
          !current!.demo) {
        _handleSessionExpired(current!, error);
      } else {
        _error = lampError(error);
      }
      return false;
    } finally {
      operation = null;
      _emit();
      _schedulePoll();
    }
  }

  Future<bool> logout() async {
    final device = current;
    if (device == null || device.demo || !device.signedIn) return false;
    return _manage('正在退出登录', () async {
      try {
        await device.session!.logout();
      } on LampException catch (error) {
        if (!error.sessionExpired) rethrow;
      }
      device.light = null;
      device.homeKit = device.maintenance = null;
    });
  }

  Future<String?> savePower(int full, int idle, int min, int max) async {
    final device = current;
    if (device == null || !adminAvailable || device.powerConfig == null) {
      return null;
    }
    String result = '';
    final saved = await _manage('正在保存功率与亮度', () async {
      final config = {
        'full_mw': full,
        'idle_mw': idle,
        'min_pct': min,
        'max_pct': max,
      };
      final previous = device.powerConfig!;
      final changed = config.entries.any(
        (entry) => previous[entry.key] != entry.value,
      );
      if (device.demo) {
        device.status['lamp_power'] = config;
        device.light = device.light?.change(
          on: changed ? false : null,
          min: min,
          max: max,
          canStart: true,
        );
      } else {
        final session = device.session!;
        device.status['lamp_power'] = await session.configurePower(config);
        for (var attempt = 0; attempt < (changed ? 8 : 1); attempt++) {
          try {
            device.light = await session.read();
          } catch (_) {
            break;
          }
          if (device.light?.outputActive == false) break;
          await Future<void>.delayed(const Duration(milliseconds: 260));
        }
      }
      result = !changed
          ? '设置未变更'
          : device.light?.outputActive == false
          ? '已保存，灯具已确认关闭'
          : '设置已保存，关灯状态未确认';
    });
    return saved ? result : null;
  }

  Future<List<Json>?> scanWifi() async {
    final device = current;
    if (device == null || bleOnly) return null;
    List<Json>? result;
    await _manage('正在扫描 Wi-Fi', () async {
      result = device.demo
          ? [
              {'ssid': 'Studio_2.4G', 'rssi': -38, 'locked': true},
              {'ssid': 'Home_Main_2.4G', 'rssi': -55, 'locked': true},
              {'ssid': 'Lab_Guest_2.4G', 'rssi': -76, 'locked': false},
            ]
          : await device.session!.scanWifi();
    });
    return result;
  }

  Future<String?> changeWifi(String ssid, String password, String admin) async {
    final device = current;
    if (device == null || bleOnly || (device.configured && !adminAvailable)) {
      return null;
    }
    String? result;
    final accepted = await _manage('正在连接 Wi-Fi', () async {
      if (device.demo) {
        await Future<void>.delayed(const Duration(milliseconds: 600));
        device.status['ssid'] = ssid;
        result = '已连接到 $ssid';
        return;
      }
      final session = device.session!;
      final before = await session.status();
      final oldBoot = before['boot'];
      var acknowledged = false;
      try {
        await session.configureWifi({
          'ssid': ssid,
          'wifi': password,
          'admin': admin,
        });
        acknowledged = true;
      } on LampException {
        rethrow;
      } on SocketException {
        // Switching SSID can close the socket before an acknowledgement.
      } on HttpException {
        // Continue with status readback.
      } on TimeoutException {
        // Continue with status readback.
      }
      for (var attempt = 0; attempt < 16; attempt++) {
        await Future<void>.delayed(const Duration(seconds: 1));
        Json status;
        try {
          status = await session.status();
        } on LampException {
          rethrow;
        } catch (_) {
          continue;
        }
        if (oldBoot != null && status['boot'] != oldBoot) break;
        device.status = status;
        if (status['connecting'] == true) {
          acknowledged = true;
          continue;
        }
        final error = status['error']?.toString() ?? '';
        if (error.isNotEmpty) throw LampException(error);
        if (status['configured'] == true &&
            status['ssid'] == ssid &&
            (acknowledged || before['ssid'] != ssid) &&
            (attempt > 1 || before['ssid'] != ssid)) {
          result = '设备已连接到 $ssid';
          return;
        }
      }
      result = '请让电脑连接 $ssid，再重新连接 ${device.host} 确认网络状态。';
    });
    return accepted ? result : null;
  }

  Future<void> loadMaintenance() async {
    final device = current;
    if (device == null || !adminAvailable) return;
    await _manage('正在读取维护热点', () async {
      device.maintenance = device.demo
          ? {
              'ssid': 'XuanHui-Recovery-DEMO',
              'password': 'demo-recovery',
              'ip': '192.168.4.1',
            }
          : await device.session!.maintenance();
    });
  }

  Future<bool> loadHomeKit([Json? change]) async {
    final device = current;
    if (device == null || !adminAvailable || device.status['homekit'] != true) {
      return false;
    }
    return _manage(change == null ? '正在读取 HomeKit' : '正在更新 HomeKit', () async {
      if (device.demo) {
        final homeKit = device.homeKit ??= {
          'enabled': true,
          'online': true,
          'paired': false,
          'name': '玄晖',
          'code': '466-37-726',
          'payload': 'X-HM://0023ISYWYDEMO',
        };
        if (change?['enabled'] case final bool enabled) {
          homeKit['enabled'] = homeKit['online'] = enabled;
        }
        if (change?['language'] case final String language) {
          homeKit['name'] = language == 'en' ? 'XuanHui' : '玄晖';
          device.light = device.light?.change(on: false);
        }
        if (change?['unpair'] == true) {
          homeKit['paired'] = false;
          device.light = device.light?.change(on: false);
        }
      } else {
        final result = await device.session!.homeKit(change);
        if (result['restarting'] == true) {
          device.homeKit = null;
          device.online = false;
        } else {
          device.homeKit = result;
        }
      }
    });
  }

  Future<bool> install(FirmwareImage firmware) async {
    final device = current;
    if (device == null || !adminAvailable || busy) return false;
    return _manage('正在更新固件', () async {
      final before = device.demo
          ? Json.of(device.status)
          : await device.session!.status();
      if (firmware.size > (before['capacity'] as int? ?? 0)) {
        throw const LampException('固件文件超过目标分区容量');
      }
      final run = FirmwareRun(device, firmware, before, UpdateStage.uploading);
      firmwareRun = run;
      _emit();
      if (device.demo) {
        for (final progress in [0.24, 0.68, 1.0]) {
          await Future<void>.delayed(const Duration(milliseconds: 430));
          firmwareRun = run.next(UpdateStage.uploading, progress: progress);
          _emit();
        }
        firmwareRun = run.next(UpdateStage.installing);
        _emit();
        await Future<void>.delayed(const Duration(milliseconds: 850));
        firmwareRun = run.next(UpdateStage.reconnecting);
        _emit();
        await Future<void>.delayed(const Duration(milliseconds: 750));
        device.status['version'] = firmware.version;
        device.status['slot'] = before['target'];
        device.status['target'] = before['slot'];
        device.light = device.light?.change(on: false);
        firmwareRun = run.next(
          UpdateStage.success,
          detail: '${firmware.version} · ${before['target']} 已激活',
        );
        return;
      }
      try {
        await device.session!.upload(firmware, (progress) {
          firmwareRun = run.next(
            progress >= 1 ? UpdateStage.installing : UpdateStage.uploading,
            progress: progress,
          );
          _emit();
        });
      } on LampException catch (error) {
        firmwareRun = run.next(UpdateStage.failed, detail: error.message);
        return;
      } on SocketException {
        // A successful write can reboot the device before the reply arrives.
      } on HttpException {
        // Verify the running image rather than resending a write.
      } on TimeoutException {
        // Verify the running image rather than resending a write.
      } on FormatException {
        // Verify an ambiguous response against the device's boot state.
      }
      await _verifyUpdate(run);
    });
  }

  Future<void> recheckUpdate() async {
    final run = firmwareRun;
    if (run == null || current != run.device) return;
    await _manage('正在确认固件', () => _verifyUpdate(run));
  }

  Future<void> _verifyUpdate(FirmwareRun run) async {
    firmwareRun = run.next(UpdateStage.reconnecting);
    _emit();
    final until = DateTime.now().add(const Duration(seconds: 90));
    final device = run.device;
    while (!_disposed && DateTime.now().isBefore(until)) {
      await Future<void>.delayed(const Duration(milliseconds: 1200));
      Json status;
      try {
        status = await device.session!.status();
      } on LampException catch (error) {
        firmwareRun = run.next(UpdateStage.failed, detail: error.message);
        return;
      } catch (_) {
        continue;
      }
      if (status['boot'] == run.before['boot'] || status['valid'] != true) {
        continue;
      }
      device.status = status;
      device.light = null;
      final success =
          status['version'] == run.firmware.version &&
          status['image'] == run.firmware.image &&
          status['slot'] == run.before['target'];
      final rollback =
          status['image'] == run.before['image'] &&
          status['slot'] == run.before['slot'];
      firmwareRun = success
          ? run.next(
              UpdateStage.success,
              detail: '${status['version']} · ${status['slot']} 已验证',
            )
          : rollback
          ? run.next(UpdateStage.rollback, detail: '设备已回退到更新前的固件')
          : run.next(UpdateStage.failed, detail: '设备已上线，但运行镜像与目标不符');
      return;
    }
    firmwareRun = run.next(
      UpdateStage.unconfirmed,
      detail: '暂未确认目标镜像。请检查设备电源和局域网，再重新检查。',
    );
  }

  void _discardEdits() {
    _sliderTimer?.cancel();
    _sliderTimer = null;
    _sliderValue = _cctValue = _queuedBrightness = _queuedCct = null;
    _queuedPower = null;
    _powerPending = false;
  }

  void _switchTarget() {
    _generation++;
    _error = null;
    _requestInFlight = false;
    _reconcileNeeded = false;
    _preserveErrorOnReconcile = false;
    _postWriteChecksRemaining = 0;
    _pollTimer?.cancel();
    _pollTimer = null;
    _discardEdits();
  }

  @override
  void dispose() {
    _disposed = true;
    _generation++;
    _pollTimer?.cancel();
    _pollTimer = null;
    _discardEdits();
    for (final device in _saved.values) {
      device.session?.close();
    }
    super.dispose();
  }
}
