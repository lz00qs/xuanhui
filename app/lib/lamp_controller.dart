import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'credential_store.dart';
import 'discovery.dart';
import 'lamp_connection.dart';

class DesktopLamp {
  DesktopLamp({
    required this.name,
    required this.address,
    this.savedHostname,
    this.savedIp,
    this.demo = false,
    this.online = false,
    this.light,
    this.status = const {},
    LanLamp? session,
  }) : session = demo ? null : (session ?? LanLamp(address)) {
    this.session?.rememberIp(savedIp);
  }

  final String name;
  final String address;
  String? savedHostname;
  String? savedIp;
  final bool demo;
  bool online;
  LampState? light;
  Json status;
  Json? homeKit;
  Json? maintenance;
  LanLamp? session;
  bool hasSavedPassword = false;
  bool autoLoginPaused = false;
  bool _triedStoredToken = false;
  DateTime? _lastAutoLoginAt;
  String? _lastAutoLoginBoot;
  String? _lastKnownBoot;

  String get host {
    final live = status['hostname']?.toString();
    if (live != null && live.isNotEmpty) return live;
    if (savedHostname != null && savedHostname!.isNotEmpty) {
      return savedHostname!;
    }
    return address;
  }

  String get ip {
    final ip = status['ip'];
    if (ip is String && ip.isNotEmpty) return ip;
    if (savedIp != null && savedIp!.isNotEmpty) return savedIp!;
    return address;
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
    CredentialStore? credentialStore,
    LanLamp Function(String address)? createSession,
    Future<List<SavedLamp>> Function()? discoverLan,
    DateTime Function()? now,
    this.pollInterval = const Duration(seconds: 1),
    this.fastPollInterval = const Duration(milliseconds: 240),
    this.coalesceInterval = const Duration(milliseconds: 120),
    this.autoReloginCooldown = const Duration(seconds: 15),
  }) : _credentialStore = credentialStore ?? const NoopCredentialStore(),
       _createSession = createSession ?? LanLamp.new,
       discoverLan = discoverLan ?? discoverLanLamps,
       _now = now ?? DateTime.now {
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
            savedHostname: device.hostname,
            savedIp: device.ip,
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
  final CredentialStore _credentialStore;
  final LanLamp Function(String address) _createSession;
  final Future<List<SavedLamp>> Function() discoverLan;
  final DateTime Function() _now;
  final Duration pollInterval;
  final Duration fastPollInterval;
  final Duration coalesceInterval;
  final Duration autoReloginCooldown;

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
  bool get syncingLight => _powerPending || lamp?.needsFastPoll == true;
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

  Future<bool> updatePreferences(
    LinkMode mode,
    bool demo, {
    bool reportError = true,
  }) async {
    if (busy) return false;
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
    final saved = await _persist(reportError: reportError);
    unawaited(refresh());
    _schedulePoll();
    return saved;
  }

  Future<bool> _persist({bool reportError = true}) async {
    final address = _saved.isEmpty && !preferences.demo
        ? ''
        : (_selected?.address ?? preferences.address);
    final value = PanelPreferences(
      demo: preferences.demo,
      mode: preferences.mode,
      address: address,
      devices: _saved.values
          .map(
            (device) => SavedLamp(
              device.name,
              device.address,
              hostname: device.savedHostname,
              ip: device.savedIp,
            ),
          )
          .toList(),
    );
    preferences = value;
    try {
      await savePreferences?.call(value);
      return true;
    } catch (_) {
      if (reportError) {
        _error = '无法保存本机设置';
        _emit();
      }
      return false;
    }
  }

  String _primaryCredentialKey(DesktopLamp device) {
    try {
      final uri = LanLamp.parseAddress(device.address);
      final host = uri.host.toLowerCase();
      if (host == '127.0.0.1' || host == 'localhost' || host == '::1') {
        return device.address.toLowerCase();
      }
    } on LampException {
      return device.address.toLowerCase();
    }
    final live = device.status['hostname']?.toString().trim().toLowerCase();
    if (live != null && live.isNotEmpty) return live;
    final saved = device.savedHostname?.trim().toLowerCase();
    if (saved != null && saved.isNotEmpty) return saved;
    return device.address.toLowerCase();
  }

  List<String> _credentialKeys(DesktopLamp device) {
    final primary = _primaryCredentialKey(device);
    final addr = device.address.toLowerCase();
    return primary == addr ? [primary] : [primary, addr];
  }

  void _recordStatus(DesktopLamp device, Json status) {
    device.status = status;
    final boot = status['boot']?.toString();
    if (boot != null && boot.isNotEmpty) {
      device._lastKnownBoot = boot;
    }
    var changed = false;
    final hostname = status['hostname']?.toString().trim();
    if (hostname != null &&
        hostname.isNotEmpty &&
        hostname != device.savedHostname) {
      device.savedHostname = hostname;
      changed = true;
    }
    final ip = status['ip']?.toString().trim();
    if (ip != null && ip.isNotEmpty && ip != device.savedIp) {
      device.savedIp = ip;
      device.session?.rememberIp(ip);
      changed = true;
    }
    if (changed && _saved[device.address] == device) {
      unawaited(_persist());
    }
  }

  Future<DeviceSecret?> _readSecret(DesktopLamp device) async {
    if (device.demo) return null;
    final keys = _credentialKeys(device);
    for (var i = 0; i < keys.length; i++) {
      final secret = await _credentialStore.read(keys[i]);
      if (secret != null && !secret.isEmpty) {
        if (i > 0) {
          // Migrate legacy address-keyed entry to stable hostname key.
          await _credentialStore.write(keys.first, secret);
          await _credentialStore.delete(keys[i]);
        }
        device.hasSavedPassword = secret.hasPassword;
        return secret;
      }
    }
    device.hasSavedPassword = false;
    return null;
  }

  Future<void> _saveSecret(DesktopLamp device, DeviceSecret secret) async {
    if (device.demo) return;
    if (secret.isEmpty) {
      await _deleteSecret(device);
      return;
    }
    final keys = _credentialKeys(device);
    await _credentialStore.write(keys.first, secret);
    for (var i = 1; i < keys.length; i++) {
      await _credentialStore.delete(keys[i]);
    }
    device.hasSavedPassword = secret.hasPassword;
  }

  Future<void> _deleteSecret(DesktopLamp device) async {
    if (device.demo) return;
    for (final key in _credentialKeys(device)) {
      await _credentialStore.delete(key);
    }
    device.hasSavedPassword = false;
  }

  Future<void> _clearStoredToken(DesktopLamp device) async {
    if (device.demo) return;
    final secret = await _readSecret(device);
    if (secret == null) return;
    if (secret.hasPassword) {
      await _saveSecret(device, secret.withToken(null));
    } else {
      await _deleteSecret(device);
    }
  }

  Future<({bool ok, String? authError})> _trySilentRelogin(
    DesktopLamp device, {
    required bool userInitiated,
    String? previousBoot,
    String? currentBoot,
  }) async {
    if (device.demo || !device.configured || device.session == null) {
      return (ok: false, authError: null);
    }
    if (!userInitiated && device.autoLoginPaused) {
      return (ok: false, authError: null);
    }
    final secret = await _readSecret(device);
    if (secret == null || !secret.hasPassword) {
      return (ok: false, authError: null);
    }

    final bootChanged =
        previousBoot != null &&
        currentBoot != null &&
        previousBoot != currentBoot;
    if (!userInitiated && !bootChanged && device._lastAutoLoginAt != null) {
      final elapsed = _now().difference(device._lastAutoLoginAt!);
      final sameBoot =
          currentBoot == null || currentBoot == device._lastAutoLoginBoot;
      if (elapsed < autoReloginCooldown && sameBoot) {
        device.autoLoginPaused = true;
        return (ok: false, authError: '会话已在其他端登录，请点击重新登录接管');
      }
    }

    final session = device.session!;
    session.clearSession();
    try {
      final light = await session.connect(secret.password!);
      final status = await session.status();
      _recordStatus(device, status);
      device.light = light;
      device.online = true;
      device.autoLoginPaused = false;
      device._triedStoredToken = true;
      device._lastAutoLoginAt = _now();
      device._lastAutoLoginBoot = status['boot']?.toString() ?? light.boot;
      final token = session.sessionToken;
      if (token != null) {
        await _saveSecret(device, secret.withToken(token));
      }
      return (ok: true, authError: null);
    } on LampException catch (error) {
      if (error.invalidCredentials) {
        await _deleteSecret(device);
        device.autoLoginPaused = true;
        return (ok: false, authError: '已保存的管理密码已失效，请重新登录');
      }
      if (error.status == 429) {
        device.autoLoginPaused = true;
        return (ok: false, authError: error.message);
      }
      rethrow;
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
        _recordStatus(candidate!, status);
        candidate!.online = true;
        await _readSecret(candidate!);
      } finally {
        if (existing == null) session.close();
      }
    });
    return candidate;
  }

  Future<bool> activate(
    DesktopLamp device, {
    String password = '',
    bool remember = true,
  }) async {
    if (busy || bleOnly) return false;
    final result = await _manage('正在连接', () async {
      if (!device.demo && device.configured && !device.signedIn) {
        if (password.isEmpty) throw const LampException('请输入设备管理密码');
        final session = device.session!;
        device.light = await session.connect(password);
        final status = await session.status();
        _recordStatus(device, status);
        device.online = true;
        device.autoLoginPaused = false;
        device._triedStoredToken = true;
        device._lastAutoLoginAt = null;
        device._lastAutoLoginBoot =
            status['boot']?.toString() ?? device.light?.boot;
        if (remember) {
          await _saveSecret(
            device,
            DeviceSecret(password: password, token: session.sessionToken),
          );
        } else {
          await _deleteSecret(device);
        }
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

  Future<bool> activateWithSavedPassword(DesktopLamp device) async {
    if (busy || bleOnly || device.demo) return false;
    var recovered = false;
    final ok = await _manage('正在连接', () async {
      if (!device.configured) {
        recovered = true;
      } else if (device.signedIn) {
        recovered = true;
      } else {
        final secret = await _readSecret(device);
        if (secret == null || !secret.hasPassword) {
          recovered = false;
          return;
        }
        if (secret.hasToken && device.session != null) {
          device.session!.restoreSession(secret.token!);
          final status = await device.session!.status();
          _recordStatus(device, status);
          device.online = true;
          if (status['authenticated'] == true) {
            device.light = await device.session!.read();
            device.autoLoginPaused = false;
            device._triedStoredToken = true;
            recovered = true;
          } else {
            device.session!.clearSession();
          }
        }
        if (!recovered) {
          final attempt = await _trySilentRelogin(device, userInitiated: true);
          recovered = attempt.ok;
          if (!recovered && attempt.authError != null) {
            _error = attempt.authError;
          }
        }
      }
      if (!recovered) return;
      _switchTarget();
      _saved[device.address] = device;
      _selected = device;
      await _persist();
    });
    if (ok && recovered) {
      _schedulePoll();
      return true;
    }
    return false;
  }

  Future<void> forgetSavedPassword([DesktopLamp? target]) async {
    final device = target ?? current;
    if (device == null || device.demo || busy) return;
    await _deleteSecret(device);
    _emit();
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

  void _handleSessionExpired(
    DesktopLamp device,
    Object error, {
    String? overrideMessage,
  }) {
    device.session?.clearSession();
    device.online = true;
    device.homeKit = null;
    device.maintenance = null;
    _discardEdits();
    _reconcileNeeded = false;
    _preserveErrorOnReconcile = false;
    _postWriteChecksRemaining = 0;
    _error = overrideMessage ?? lampError(error);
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
    final wasSignedIn = device.signedIn;
    final previousBoot = device._lastKnownBoot;
    final preserveError = _preserveErrorOnReconcile;
    var restoredFromStore = false;
    var justAutoLoggedIn = false;
    var authErrorSet = false;
    _pollTimer?.cancel();
    _pollTimer = null;
    _requestInFlight = true;
    try {
      if (!device.signedIn &&
          !device._triedStoredToken &&
          !device.autoLoginPaused) {
        device._triedStoredToken = true;
        final secret = await _readSecret(device);
        if (_generation != generation) return;
        if (secret?.hasToken == true) {
          session.restoreSession(secret!.token!);
          restoredFromStore = true;
        }
      }
      if (details || !wasOnline || !wasSignedIn || restoredFromStore) {
        final status = await session.status();
        if (_generation != generation) return;
        _recordStatus(device, status);
        device.online = true;
        final currentBoot = status['boot']?.toString();
        if (device.signedIn && status['authenticated'] == false) {
          session.clearSession();
          final attempt = await _trySilentRelogin(
            device,
            userInitiated: false,
            previousBoot: previousBoot,
            currentBoot: currentBoot,
          );
          if (_generation != generation) return;
          if (attempt.ok) {
            justAutoLoggedIn = true;
          } else if (wasSignedIn) {
            _handleSessionExpired(
              device,
              const LampException('会话已失效，请重新登录', status: 401),
              overrideMessage: attempt.authError,
            );
            return;
          } else if (attempt.authError != null) {
            _error = attempt.authError;
            authErrorSet = true;
          }
        } else if (!device.signedIn &&
            device.configured &&
            !device.autoLoginPaused) {
          final attempt = await _trySilentRelogin(
            device,
            userInitiated: false,
            previousBoot: previousBoot,
            currentBoot: currentBoot,
          );
          if (_generation != generation) return;
          if (attempt.ok) {
            justAutoLoggedIn = true;
          } else if (attempt.authError != null) {
            _error = attempt.authError;
            authErrorSet = true;
          }
        }
      }
      if (device.signedIn && !justAutoLoggedIn) {
        final state = await session.read();
        if (_generation != generation) return;
        device.online = true;
        final restarted = _applyLightState(device, state, polled: true);
        if (restarted) {
          final status = await session.status();
          if (_generation != generation) return;
          _recordStatus(device, status);
        }
      }
      _reconcileNeeded = false;
      _preserveErrorOnReconcile = false;
      if (!preserveError &&
          !authErrorSet &&
          (!wasOnline || reconcile || device.signedIn)) {
        _error = null;
      }
    } catch (error) {
      if (_generation != generation) return;
      if (error is LampException && error.sessionExpired) {
        String? currentBoot;
        try {
          final status = await session.status();
          if (_generation != generation) return;
          _recordStatus(device, status);
          device.online = true;
          currentBoot = status['boot']?.toString();
        } catch (_) {
          // Proceed with silent relogin check using cached metadata.
        }
        try {
          final attempt = await _trySilentRelogin(
            device,
            userInitiated: false,
            previousBoot: previousBoot,
            currentBoot: currentBoot,
          );
          if (_generation != generation) return;
          if (attempt.ok) {
            _reconcileNeeded = false;
            _preserveErrorOnReconcile = false;
            _error = null;
          } else {
            _handleSessionExpired(
              device,
              error,
              overrideMessage: attempt.authError,
            );
          }
        } catch (reloginError) {
          if (_generation != generation) return;
          _discardEdits();
          _reconcileNeeded = false;
          _preserveErrorOnReconcile = false;
          _postWriteChecksRemaining = 0;
          _error = lampError(reloginError);
          if (reloginError is! LampException) device.online = false;
        }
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
      LampState? state;
      if (device.demo) {
        state = await Future<LampState?>.delayed(
          const Duration(milliseconds: 45),
          () =>
              device.light?.change(on: power, brightness: brightness, cct: cct),
        );
      } else {
        String? authError;
        try {
          state = await device.session!.write(
            on: power,
            brightness: brightness,
            cct: cct,
          );
        } on LampException catch (error) {
          if (!error.sessionExpired) rethrow;
          final attempt = await _trySilentRelogin(device, userInitiated: true);
          if (generation != _generation) return;
          if (!attempt.ok) {
            authError = attempt.authError;
            _handleSessionExpired(device, error, overrideMessage: authError);
            return;
          }
          state = await device.session!.write(
            on: power,
            brightness: brightness,
            cct: cct,
          );
        }
      }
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

  Future<bool> _manage(
    String label,
    Future<void> Function() action, {
    bool retryOnSessionExpired = false,
  }) async {
    if (busy || _disposed) return false;
    operation = label;
    _error = null;
    _discardEdits();
    _pollTimer?.cancel();
    _pollTimer = null;
    _emit();
    String? authError;
    try {
      // Let the current refresh or light write finish before issuing a config write.
      while (_requestInFlight && !_disposed) {
        await Future<void>.delayed(const Duration(milliseconds: 30));
      }
      if (_disposed) return false;
      try {
        await action();
      } on LampException catch (error) {
        if (!retryOnSessionExpired ||
            !error.sessionExpired ||
            current == null ||
            current!.demo) {
          rethrow;
        }
        final attempt = await _trySilentRelogin(current!, userInitiated: true);
        if (_disposed) return false;
        if (!attempt.ok) {
          authError = attempt.authError;
          rethrow;
        }
        await action();
      }
      return true;
    } catch (error) {
      if (error is LampException &&
          error.sessionExpired &&
          current != null &&
          !current!.demo) {
        _handleSessionExpired(current!, error, overrideMessage: authError);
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
      device.autoLoginPaused = true;
      device.light = null;
      device.homeKit = device.maintenance = null;
      await _clearStoredToken(device);
    });
  }

  Future<bool> remove(DesktopLamp device) async {
    if (busy || _disposed || device.demo) return false;
    final ordered = _saved.values.toList(growable: false);
    final index = ordered.indexOf(device);
    if (index == -1) return false;

    final wasCurrent = current == device;
    final session = device.session;
    final shouldLogout =
        session != null && session.authenticated && device.online && !bleOnly;

    if (wasCurrent) {
      _switchTarget();
    }
    _saved.remove(device.address);
    if (firmwareRun?.device == device) {
      firmwareRun = null;
    }
    if (wasCurrent) {
      final remaining = _saved.values.toList(growable: false);
      _selected = remaining.isEmpty
          ? null
          : remaining[index.clamp(0, remaining.length - 1)];
    }
    await _deleteSecret(device);
    device
      ..session = null
      ..light = null
      ..homeKit = null
      ..maintenance = null
      ..online = false;

    if (shouldLogout) {
      operation = '正在移除灯具';
    }
    _emit();
    await _persist();

    if (session != null) {
      if (shouldLogout && !_disposed) {
        try {
          await session.logout(timeout: const Duration(milliseconds: 1500));
        } catch (_) {
          // Best-effort server logout; always remove locally even if unreachable.
        } finally {
          session.close();
          operation = null;
        }
      } else {
        session.clearSession();
        session.close();
        if (shouldLogout) operation = null;
      }
    }

    if (_disposed) return true;
    if (shouldLogout) {
      _emit();
    }
    if (wasCurrent && _selected != null) {
      unawaited(refresh(details: true));
      _schedulePoll();
    } else if (shouldLogout && _selected != null) {
      _schedulePoll();
    }
    return true;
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
    }, retryOnSessionExpired: true);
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
    }, retryOnSessionExpired: true);
    return result;
  }

  Future<String?> changeWifi(
    String ssid,
    String password,
    String admin, {
    bool rememberAdmin = true,
  }) async {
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
      final wasConfigured = before['configured'] == true;
      _recordStatus(device, before);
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
      if (!wasConfigured && rememberAdmin && admin.isNotEmpty) {
        await _saveSecret(device, DeviceSecret(password: admin));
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
        _recordStatus(device, status);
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
    }, retryOnSessionExpired: true);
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
          device.session?.clearSession();
          device.homeKit = null;
          device.online = false;
        } else {
          device.homeKit = result;
        }
      }
    }, retryOnSessionExpired: true);
  }

  Future<bool> install(FirmwareImage firmware) async {
    final device = current;
    if (device == null || !adminAvailable || busy) return false;
    return _manage('正在更新固件', () async {
      var before = device.demo
          ? Json.of(device.status)
          : await device.session!.status();
      if (!device.demo && before['authenticated'] == false) {
        final attempt = await _trySilentRelogin(device, userInitiated: true);
        if (!attempt.ok) {
          throw LampException(attempt.authError ?? '会话已失效，请重新登录', status: 401);
        }
        before = await device.session!.status();
      }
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
      device.session?.clearSession();
      _recordStatus(device, status);
      device.light = null;
      final success =
          status['version'] == run.firmware.version &&
          status['image'] == run.firmware.image &&
          status['slot'] == run.before['target'];
      final rollback =
          status['image'] == run.before['image'] &&
          status['slot'] == run.before['slot'];
      try {
        await _trySilentRelogin(
          device,
          userInitiated: false,
          previousBoot: run.before['boot']?.toString(),
          currentBoot: status['boot']?.toString(),
        );
      } catch (_) {
        // Keep OTA verification result even if silent relogin cannot complete yet.
      }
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
