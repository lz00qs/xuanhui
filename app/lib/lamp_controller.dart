import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'ble_link.dart';
import 'ble_update.dart';
import 'client_name.dart';
import 'credential_store.dart';
import 'discovery.dart';
import 'lamp_connection.dart';

part 'automatic_routing.dart';
part 'device_management.dart';

class _DeviceMismatch extends LampException {
  const _DeviceMismatch() : super('设备标识不匹配，请核对灯具后重新连接');
}

class DesktopLamp {
  DesktopLamp({
    required this.name,
    required this.address,
    String? deviceId,
    this.blePeerId,
    this.bleBondLost = false,
    this.savedHostname,
    this.savedIp,
    this.paused = false,
    this.demo = false,
    this.online = false,
    this.light,
    this.status = const {},
    LanLamp? session,
  }) : deviceId = parseDeviceId(deviceId),
       session = demo || address.startsWith('ble:')
           ? null
           : (session ?? LanLamp(address)) {
    this.session?.rememberDeviceId(this.deviceId);
    this.session?.rememberHost(savedHostname);
    this.session?.rememberIp(savedIp);
    autoLoginPaused = !isBle && paused;
  }

  String name;
  String? deviceId;
  String? blePeerId;
  bool bleBondLost;
  final String address;
  String? savedHostname;
  String? savedIp;
  final bool demo;
  bool online;
  LampState? light;
  Json status;
  Json? homeKit;
  Json? pairingStatus;
  DateTime? _demoPairUntil;
  bool _demoBleEnabled = true;

  // The address type is part of a BLE identity. Keep the device's exact
  // key for deletion, even when two addresses have the same six bytes.
  Map<String, PairedClient> get pairedClients {
    final rows = pairingStatus?['devices'];
    if (rows is! List) return const {};
    return {
      for (final row in rows)
        if (row case {'id': final String id, 'connected': final bool online})
          if (parseBlePeerId(id) != null)
            id: PairedClient(
              id,
              online && status['ble_enabled'] != false,
              name: PairedClient._label(row['name']),
              note: PairedClient._label(row['note']),
              labelsError: row['labels_error'] == true,
            ),
    };
  }

  Json? maintenance;
  Json? pd;
  LampState? supplySnapshot;
  LanLamp? session;
  bool hasSavedPassword = false;
  // Unlike a temporary authentication failure, an explicit disconnect is
  // remembered until the user asks to reconnect this specific device.
  bool paused;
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
    if (ip is String && ip.isNotEmpty && ip != '0.0.0.0') return ip;
    if (isBle) return '—';
    if (savedIp != null && savedIp!.isNotEmpty) return savedIp!;
    return address;
  }

  // BLE notifications carry light targets only. The supply report comes
  // from a separate authenticated read on that connection.
  LampState? get supply {
    if (!isBle) return light;
    // A newer control notification invalidates the previous power report.
    final report = supplySnapshot;
    return report?.on == light?.on && report?.version == light?.version
        ? report
        : null;
  }

  bool get isBle => address.startsWith('ble:');
  bool get syncsNames => status['name_sync'] == true;

  // Keep cached service details in step with a rename on either route.
  // The firmware supplies the actual names, including the shorter BLE label.
  void _syncServiceNames(Json fresh) {
    if (fresh['name_sync'] != true || fresh['authenticated'] != true) return;
    final instance = fresh['instance_name'];
    final broadcast = fresh['ble_name'];
    final home = homeKit;
    if (home != null &&
        instance is String &&
        (home['name'] != instance || home['instance'] != instance)) {
      homeKit = {...home, 'name': instance, 'instance': instance};
    }
    final pairing = pairingStatus;
    if (pairing != null &&
        broadcast is String &&
        pairing['name'] != broadcast) {
      pairingStatus = {...pairing, 'name': broadcast};
    }
  }

  String? get macAddress {
    final id = parseDeviceId(deviceId)?.toUpperCase();
    if (id == null) return null;
    return [for (var i = 0; i < id.length; i += 2) id.substring(i, i + 2)]
        .join(':');
  }

  String get bleId => isBle ? address.substring(4) : '';
  bool get configured => status['configured'] != false;
  bool get requiresLogin => configured || status['admin_set'] == true;
  bool get wifiAvailable =>
      status['pair_ap'] == true ||
      (isBle ? status['lan_enabled'] == true : status['lan_enabled'] != false);
  bool get setupBlocked => !requiresLogin && status['setup_allowed'] == false;
  bool get signedIn =>
      demo || (isBle ? online : session?.authenticated == true);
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
    BleLink? bleLink,
    Future<String?> Function()? clientName,
    LanLamp Function(String address)? createSession,
    Future<List<SavedLamp>> Function()? discoverLan,
    DateTime Function()? now,
    this.pollInterval = const Duration(seconds: 1),
    this.fastPollInterval = const Duration(milliseconds: 240),
    this.coalesceInterval = const Duration(milliseconds: 120),
    this.autoReloginCooldown = const Duration(seconds: 15),
  }) : _credentialStore = credentialStore ?? const NoopCredentialStore(),
       _clientName = clientName ?? readClientName,
       _createSession = createSession ?? LanLamp.new,
       discoverLan = discoverLan ?? discoverLanLamps,
       _now = now ?? DateTime.now {
    _bleLink = bleLink;
    for (final device in preferences.devices) {
      final id = parseDeviceId(device.deviceId);
      // Older versions recorded a logout on the LAN route only.
      if (id != null &&
          (device.signedOut ||
              (device.paused && !device.address.startsWith('ble:')))) {
        _signedOut.add(id);
      }
      if (device.address.startsWith('ble:') && device.address.length > 4) {
        _saved[device.address] = DesktopLamp(
          name: device.name,
          address: device.address,
          deviceId: device.deviceId,
          blePeerId: parseBlePeerId(device.blePeerId),
          bleBondLost: device.bleBondLost,
          paused: device.paused,
        );
        continue;
      }
      try {
        final address = LanLamp.parseAddress(device.address).authority
            .toLowerCase();
        _saved.putIfAbsent(
          address,
          () => DesktopLamp(
            name: device.name,
            address: address,
            deviceId: device.deviceId,
            savedHostname: device.hostname,
            savedIp: device.ip,
            paused: device.paused,
            session: _createSession(address),
          ),
        );
      } on LampException {
        // Ignore malformed historical addresses.
      }
    }
    if (!preferences.demo && _saved.isEmpty) {
      try {
        final address = LanLamp.parseAddress(preferences.address).authority
            .toLowerCase();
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
        'device_name': name,
        'ble': true,
        'ble_enabled': true,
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
  // Login belongs to the physical lamp. A transport can reconnect without
  // changing this choice, and a session-only password never goes to disk.
  final _signedOut = <String>{};
  final _temporaryPasswords = <String, String>{};
  DesktopLamp? _selected;
  int _demoSelected = 0;
  PanelPreferences preferences;
  final Future<void> Function(PanelPreferences)? savePreferences;
  final CredentialStore _credentialStore;
  final Future<String?> Function() _clientName;
  final LanLamp Function(String address) _createSession;
  final Future<List<SavedLamp>> Function() discoverLan;
  final DateTime Function() _now;
  final Duration pollInterval;
  final Duration fastPollInterval;
  final Duration coalesceInterval;
  final Duration autoReloginCooldown;

  Timer? _sliderTimer;
  Timer? _pollTimer;
  Timer? _lanProbeTimer;
  DesktopLamp? _probingLan;
  Future<void>? _lanProbeTask;
  bool _probeDue = false;
  bool _started = false;
  bool _wakePending = false;
  bool _networkChanged = false;
  int _retryStep = 0;
  Future<void>? _saving;
  bool _visible = false;
  bool _disposed = false;
  bool _requestInFlight = false;
  bool _reconcileNeeded = false;
  bool _preserveErrorOnReconcile = false;
  int _postWriteChecksRemaining = 0;
  int _generation = 0;
  int get connectionRevision => _generation;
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

  bool _allowed(DesktopLamp lamp) => switch (preferences.mode) {
    LinkMode.automatic => true,
    LinkMode.lan => !lamp.isBle,
    LinkMode.ble => lamp.isBle,
  };
  DesktopLamp? _preferredSavedLamp() {
    var match = _saved[preferences.address];
    if (match == null) {
      try {
        final key = LanLamp.parseAddress(preferences.address).authority;
        match = _saved[key.toLowerCase()];
      } on LampException {
        match = _saved[preferences.address.trim().toLowerCase()];
      }
    }
    if (match != null) {
      final preferred = _preferredRoute(match);
      if (preferred != null) return preferred;
    }
    return visibleLamps.firstOrNull;
  }

  // Preferences restrict transport use, never catalogue membership.
  List<DesktopLamp> get devices =>
      preferences.demo ? _demoDevices : _saved.values.toList(growable: false);
  bool routeUnavailable(DesktopLamp d) => !d.demo && !_allowed(d);
  bool get missingRoute => current != null && routeUnavailable(current!);
  String get missingRouteLabel => bleOnly ? '未添加 BLE' : '未添加 LAN';
  DesktopLamp? get current =>
      preferences.demo ? _demoDevices[_demoSelected] : _selected;
  LampState? get lamp => current?.light;
  int get brightness => _sliderValue ?? lamp?.brightness ?? 62;
  int get cct => _cctValue ?? lamp?.cct ?? 3286;
  bool get busy => operation != null;
  bool get autoReconnectPaused => current?.paused == true;
  bool get reconnecting =>
      !busy &&
      !autoReconnectPaused &&
      (_opening != null || (_requestInFlight && current?.online == false));
  bool get connecting => operation == '正在连接' || operation == '正在连接蓝牙';
  bool get bleOnly => !preferences.demo && preferences.mode == LinkMode.ble;
  bool get connected =>
      !missingRoute && current?.online == true && current?.signedIn == true;
  // A bonded control link and an authenticated management session have
  // different lifetimes. Never put this token into LAN preferences or secrets.
  String? _bleAdminToken;
  bool get adminAvailable =>
      connected &&
      (usingBle
          ? _bleAdminToken != null
          : (!preferences.demo || preferences.mode != LinkMode.ble));
  bool get canAdjust =>
      connected &&
      !busy &&
      !_reconcileNeeded &&
      lamp?.on == true &&
      !_powerPending;
  bool get canToggle =>
      connected &&
      (lamp?.on == true ||
          !usingBle ||
          (bleStatus?.dev != true &&
              current?.status['dev_board'] != true &&
              current?.powerUnset != true)) &&
      !busy &&
      !_reconcileNeeded &&
      !_powerPending &&
      (lamp?.on == true || lamp?.canStart == true);
  bool get syncingLight => _powerPending || lamp?.needsFastPoll == true;
  String? get error => _error;
  bool get appTestBoard =>
      current?.status['app_test'] == true ||
      (usingBle && bleStatus?.appTest == true);
  String get linkLabel {
    if (missingRoute) return missingRouteLabel;
    if (connecting) return operation == '正在连接蓝牙' ? '正在连接蓝牙' : '正在连接 LAN';
    if (reconnecting && !connected) return '正在重连';
    if (usingBle && current!.bleBondLost) return '蓝牙配对已失效';
    if (connected && appTestBoard) {
      return usingBle ? '测试板 · BLE 已连接' : '测试板 · LAN 已连接';
    }
    if (usingBle) return connected ? 'BLE 已连接' : '蓝牙未连接';
    if (bleOnly) return '仅 BLE';
    if (current == null) return '未添加设备';
    if (current?.online != true) return '离线';
    if (preferences.demo) {
      return preferences.mode == LinkMode.ble ? '模拟 · BLE' : '模拟 · LAN';
    }
    return current?.signedIn == true ? 'LAN 已连接' : '待登录';
  }

  String get lightMessage {
    if (missingRoute) return '这盏灯$missingRouteLabel 连接，可切换到自动模式。';
    if (usingBle && current!.bleBondLost && !busy && !reconnecting) {
      return '本机蓝牙配对已失效，请在设备概览中重新配对';
    }
    if (usingBle && autoReconnectPaused && !busy) {
      return '已暂停自动重连，可手动连接';
    }
    if (usingBle && reconnecting && !connected) return '正在恢复蓝牙连接，请稍候';
    if (_error case final error?) return error;
    if (operation case final label?) return label;
    // A protection trip also clears the power target. Keep showing its
    // cause when the controls are disabled, until a fresh report clears it.
    final supply = current?.supply;
    if (connected &&
        (!usingBle || supply?.version != null) &&
        supply?.supplyKind == SupplyKind.fault) {
      return '灯光输出保护已触发';
    }
    if (usingBle) {
      if (!connected) return '蓝牙已断开，可重新连接';
      if (bleStatus?.dev == true) return '空载开发板，暂不可开灯';
      if (current?.powerUnset == true) return '未配置灯具功率，暂不可开灯';
      return lamp?.on == true ? '已开启 · 蓝牙同步中' : '灯已关闭，保留亮度与色温';
    }
    if (bleOnly) return '请在设备管理中添加蓝牙灯具';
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
    if (_disposed) return;
    _started = true;
    _visible = visible;
    if (visible) {
      _wake();
      _scheduleLanProbe(immediate: true);
    } else {
      _lanProbeTimer?.cancel();
      _lanProbeTimer = null;
      _flush();
      _schedulePoll();
    }
  }

  void onNetworkChanged() {
    if (_disposed || current == null || preferences.demo || missingRoute) {
      return;
    }
    final standby = usingBle ? _otherRoute(current!) : null;
    // Invalidate dormant routes without connecting to unselected devices.
    // The active session waits until its current request has completed.
    for (final device in _saved.values) {
      if ((device != current || device.paused) && device != standby) {
        device.session?.networkChanged();
      }
    }
    if (autoReconnectPaused) return;
    if (standby != null) {
      _started = true;
      _networkChanged = true;
      _scheduleLanProbe(immediate: true);
      return;
    }
    // On macOS a path update can be the first wake signal while the panel
    // stays hidden. The native BLE handle may still look connected.
    if (usingBle &&
        connected &&
        (defaultTargetPlatform != TargetPlatform.macOS || _requestInFlight)) {
      return;
    }
    _started = true;
    if (!usingBle) _networkChanged = true;
    _wake();
  }

  void _wake() {
    _retryStep = 0;
    _pollTimer?.cancel();
    _pollTimer = null;
    if (current == null || preferences.demo) return;
    if (busy ||
        _requestInFlight ||
        _opening != null ||
        _sliderTimer != null ||
        _scanning) {
      // Many lifecycle / network hints can arrive during a single operation.
      _wakePending = true;
      return;
    }
    _wakePending = false;
    if (usingBle && connected) {
      // Use the light-only readback path. A wake need not open a management
      // transaction or dismiss an earlier error from a user command.
      unawaited(refresh(reconcile: true));
      return;
    }
    unawaited(refresh(details: !_visible || usingBle || _networkChanged));
  }

  void _schedulePoll() {
    _pollTimer?.cancel();
    _pollTimer = null;
    if (missingRoute) return;
    _scheduleLanProbe();
    final device = current;
    if (_disposed ||
        busy ||
        _requestInFlight ||
        _opening != null ||
        _scanning ||
        _repairingBle ||
        device == null ||
        device.demo ||
        device.paused ||
        device.bleBondLost) {
      return;
    }
    final generation = _generation;
    if (_reconcileNeeded || _wakePending) {
      _pollTimer = Timer(Duration.zero, () {
        if (!_disposed && _generation == generation) {
          if (_reconcileNeeded) {
            unawaited(refresh(reconcile: true));
          } else {
            _wake();
          }
        }
      });
      return;
    }
    if (!device.online && _started) {
      // One timer for the selected device. Retry from completion, so a slow
      // native connect or HTTP timeout never overlaps the next attempt.
      const ceiling = Duration(seconds: 60);
      const initial = Duration(seconds: 2);
      final base = !device.isBle && pollInterval < initial
          ? pollInterval
          : initial;
      final delay = base * (1 << _retryStep);
      _pollTimer = Timer(delay > ceiling ? ceiling : delay, () {
        if (_disposed || _generation != generation) return;
        if (delay < ceiling) _retryStep++;
        unawaited(refresh(details: true));
      });
      return;
    }
    _retryStep = 0;
    if (device.isBle) {
      final pending =
          _visible &&
          adminAvailable &&
          device.status['developer_pending'] == true;
      if (!device.online || (!_started && !pending)) return;
      // Notifications normally carry changes. Occasionally read the state
      // mirror in case notifications or the disconnect event went missing.
      // The next timer is armed only after this request has completed.
      final delay = pending
          ? const Duration(seconds: 2)
          : Duration(seconds: _visible ? 25 : 75);
      _pollTimer = Timer(delay, () {
        if (_disposed || _generation != generation || _sliderTimer != null) {
          return;
        }
        unawaited(refresh(details: pending, reconcile: !pending));
      });
      return;
    }
    if (device.session == null) return;
    final fast =
        device.signedIn && (lamp?.needsFastPoll == true || _powerPending);
    if (!_visible && !(fast && _postWriteChecksRemaining > 0)) {
      // While the process is running, detect a lost LAN link without
      // keeping the normal foreground polling rate in the background.
      if (_started && device.signedIn) {
        _pollTimer = Timer(const Duration(seconds: 60), () {
          if (!_disposed && _generation == generation) {
            unawaited(refresh(details: true));
          }
        });
      }
      return;
    }
    final delay = fast ? fastPollInterval : pollInterval;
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
      _selected = _preferredRoute(device);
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
    // Keep a working link while automatic mode checks for a better one.
    final keepCurrent =
        !demo &&
        !preferences.demo &&
        connected &&
        (mode == LinkMode.automatic || usingBle == (mode == LinkMode.ble));
    if (!keepCurrent) {
      _switchTarget();
    } else if (mode != LinkMode.automatic) {
      _cancelLanProbe();
    }
    preferences = PanelPreferences(
      mode: mode,
      demo: demo,
      address: preferences.address,
      devices: preferences.devices,
    );
    if (!demo && !keepCurrent) {
      _selected = _preferredSavedLamp();
    }
    _emit();
    final saved = await _persist(reportError: reportError);
    if (!keepCurrent) {
      unawaited(refresh());
    } else if (mode == LinkMode.automatic && usingBle) {
      _scheduleLanProbe(immediate: true);
    }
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
              deviceId: device.deviceId,
              blePeerId: device.blePeerId,
              bleBondLost: device.bleBondLost,
              signedOut: _signedOut.contains(device.deviceId),
              hostname: device.savedHostname,
              ip: device.savedIp,
              paused: device.paused,
            ),
          )
          .toList(),
    );
    preferences = value;
    try {
      // A slower IP/selection save must never overwrite a later disconnect.
      final save = savePreferences;
      if (save == null) return true;
      final saved = _saving?.then((_) => save(value)) ?? save(value);
      final pending = _saving = saved.catchError((_) {});
      try {
        await saved;
      } finally {
        if (_saving == pending) _saving = null;
      }
      return true;
    } catch (_) {
      if (reportError) {
        _error = '无法保存本机设置';
        _emit();
      }
      return false;
    }
  }

  String _legacyCredentialKey(DesktopLamp device) {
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
    final id = device.deviceId;
    if (id != null) return ['mac:$id'];
    // A peripheral identifier is local to one OS, never a credential key.
    if (device.isBle) return const [];
    return {
      _legacyCredentialKey(device),
      device.address.toLowerCase(),
    }.toList();
  }

  bool sharesCredential(DesktopLamp device) =>
      device.deviceId != null &&
      _saved.values.any(
        (other) => other != device && other.deviceId == device.deviceId,
      );

  bool canReusePassword(DesktopLamp d) =>
      d.hasSavedPassword || _temporaryPasswords.containsKey(d.deviceId);

  Iterable<DesktopLamp> _sameLamp(DesktopLamp device) sync* {
    yield device;
    if (device.deviceId == null) return;
    yield* _saved.values.where(
      (other) => other != device && other.deviceId == device.deviceId,
    );
  }

  void _resumeLogin(DesktopLamp device) {
    _signedOut.remove(device.deviceId);
    for (final route in _sameLamp(device)) {
      route.autoLoginPaused = false;
      if (!route.isBle) route.paused = false;
      if (route != device) route._lastAutoLoginAt = null;
    }
  }

  void _markPassword(DesktopLamp device, bool saved) {
    for (final route in _sameLamp(device)) {
      route.hasSavedPassword = saved;
    }
  }

  Future<void> _recordStatus(DesktopLamp device, Json status) async {
    final id = parseDeviceId(status['device_id']);
    if ((device.deviceId != null && device.deviceId != id) ||
        (status.containsKey('device_id') && id == null)) {
      if (device.isBle && device == current && device.online && !updatingBle) {
        _releaseBle();
      }
      throw const _DeviceMismatch();
    }
    var changed = device.deviceId != id;
    // Only migrate credentials on the first upgrade of an existing record.
    // Never search by hostname or IP once a full MAC has been saved.
    final legacyKeys =
        changed && !device.isBle && _saved[device.address] == device
        ? _credentialKeys(device)
        : null;
    device.session?.rememberDeviceId(id);
    device.deviceId = id;
    if (device.isBle && id != null) {
      final peer = parseBlePeerId(status['ble_peer_id']);
      if (peer != null && peer != device.blePeerId) {
        device.blePeerId = peer;
        changed = true;
      }
    }
    final name = status['device_name'];
    if (id != null && name is String && deviceNameError(name) == null) {
      for (final lamp in _sameLamp(device)) {
        lamp._syncServiceNames(status);
        if (lamp.name != name) {
          lamp.name = name;
          changed = true;
        }
      }
    } else if (id != null && changed) {
      final known = _saved.values.where((d) => d != device && d.deviceId == id);
      if (known.isNotEmpty) device.name = known.first.name;
    }
    device.status = status;
    final boot = status['boot']?.toString();
    if (status['authenticated'] == false ||
        (boot != null && boot != device._lastKnownBoot)) {
      device.pairingStatus = null;
    }
    if (boot != null && boot.isNotEmpty) {
      device._lastKnownBoot = boot;
    }
    final hostname = status['hostname']?.toString().trim();
    if (hostname != null &&
        !device.isBle &&
        hostname.isNotEmpty &&
        hostname != device.savedHostname) {
      device.savedHostname = hostname;
      device.session?.rememberHost(hostname);
      changed = true;
    }
    final ip = status['ip']?.toString().trim();
    if (!device.isBle && ip != null && ip.isNotEmpty && ip != device.savedIp) {
      device.savedIp = ip;
      device.session?.rememberIp(ip);
      changed = true;
    }
    if (legacyKeys != null) {
      if (device.paused && id != null) _signedOut.add(id);
      await _readSecret(device, legacyKeys: legacyKeys);
    }
    if (changed && _saved[device.address] == device) {
      unawaited(_persist());
    }
  }

  Future<DeviceSecret?> _readSecret(
    DesktopLamp device, {
    List<String>? legacyKeys,
  }) async {
    if (device.demo) return null;
    final temporary = _temporaryPasswords[device.deviceId];
    if (temporary != null) return DeviceSecret(password: temporary);
    final keys = [..._credentialKeys(device), ...?legacyKeys];
    for (var i = 0; i < keys.length; i++) {
      final secret = await _credentialStore.read(keys[i]);
      if (secret != null && !secret.isEmpty) {
        if (i > 0) {
          // Migrate an existing record from address to hostname or full MAC.
          await _credentialStore.write(keys.first, secret);
          // The OS store may silently reject writes when it is locked.
          final saved = await _credentialStore.read(keys.first);
          if (saved?.encode() == secret.encode()) {
            await _credentialStore.delete(keys[i]);
          }
        }
        _markPassword(device, secret.hasPassword);
        return secret;
      }
    }
    _markPassword(device, false);
    return null;
  }

  Future<void> _saveSecret(DesktopLamp device, DeviceSecret secret) async {
    if (device.demo || _temporaryPasswords.containsKey(device.deviceId)) return;
    final keys = _credentialKeys(device);
    if (keys.isEmpty) return;
    if (secret.isEmpty) {
      await _deleteSecret(device);
      return;
    }
    await _credentialStore.write(keys.first, secret);
    for (var i = 1; i < keys.length; i++) {
      await _credentialStore.delete(keys[i]);
    }
    _markPassword(device, secret.hasPassword);
  }

  Future<void> _deleteSecret(DesktopLamp device) async {
    if (device.demo) return;
    _temporaryPasswords.remove(device.deviceId);
    for (final key in _credentialKeys(device)) {
      await _credentialStore.delete(key);
    }
    _markPassword(device, false);
  }

  Future<void> _rememberLogin(
    DesktopLamp device,
    String password,
    bool remember,
  ) async {
    final id = device.deviceId;
    _resumeLogin(device);
    if (device.isBle && id == null) return;
    if (!remember) {
      await _deleteSecret(device);
      if (id != null && !_disposed) _temporaryPasswords[id] = password;
      return;
    }
    _temporaryPasswords.remove(id);
    // Only LAN tokens can be restored by another connection. Keep an
    // existing LAN token intact when the user logs in via Bluetooth.
    final token = device.isBle
        ? (await _readSecret(device))?.token
        : device.session?.sessionToken;
    await _saveSecret(device, DeviceSecret(password: password, token: token));
    // The OS can decline a write while its credential store is locked.
    // Keep the same login across routes without claiming it was persisted.
    if (id != null && !_disposed) {
      final saved = await _credentialStore.read(_credentialKeys(device).first);
      if (!_disposed && saved?.password != password) {
        _markPassword(device, false);
        _temporaryPasswords[id] = password;
      }
    }
  }

  Future<void> _clearStoredToken(DesktopLamp device) async {
    if (device.demo || _temporaryPasswords.containsKey(device.deviceId)) return;
    final secret = await _readSecret(device);
    if (secret == null) return;
    if (secret.hasPassword) {
      await _saveSecret(device, secret.withToken(null));
    } else {
      await _deleteSecret(device);
    }
  }

  Future<bool> _restoreToken(DesktopLamp device) async {
    if (device.signedIn ||
        _signedOut.contains(device.deviceId) ||
        device._triedStoredToken ||
        device.autoLoginPaused ||
        device.paused) {
      return false;
    }
    final generation = _generation;
    final session = device.session!;
    final secret = await _readSecret(device);
    if (generation != _generation ||
        session != device.session ||
        device.paused) {
      return false;
    }
    device._triedStoredToken = true;
    if (secret?.hasToken != true) return false;
    session.restoreSession(secret!.token!);
    return true;
  }

  Future<({bool ok, String? authError})> _trySilentRelogin(
    DesktopLamp device, {
    required bool userInitiated,
    String? previousBoot,
    String? currentBoot,
  }) async {
    if (device.demo || !device.requiresLogin || device.session == null) {
      return (ok: false, authError: null);
    }
    if (!userInitiated &&
        (device.autoLoginPaused || _signedOut.contains(device.deviceId))) {
      return (ok: false, authError: null);
    }
    final generation = _generation;
    final session = device.session!;
    bool cancelled() =>
        generation != _generation ||
        _disposed ||
        session != device.session ||
        (!userInitiated && (device.paused || _saved[device.address] != device));
    final secret = await _readSecret(device);
    if (cancelled()) {
      return (ok: false, authError: null);
    }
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

    session.clearSession();
    try {
      final light = await session.connect(secret.password!);
      if (cancelled()) {
        return (ok: false, authError: null);
      }
      final status = await session.status();
      if (cancelled()) {
        return (ok: false, authError: null);
      }
      await _recordStatus(device, status);
      if (cancelled()) {
        return (ok: false, authError: null);
      }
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
      if (cancelled()) {
        return (ok: false, authError: null);
      }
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

  Future<DesktopLamp?> identify(
    String input, {
    String? expectedDeviceId,
  }) async {
    if (busy || bleOnly) return null;
    DesktopLamp? candidate;
    final identified = await _manage('正在连接', () async {
      if (preferences.demo) {
        candidate = _demoDevices.firstWhere(
          (d) => d.address == input.trim(),
          orElse: () => _demoDevices[1],
        );
        return;
      }
      final address = LanLamp.parseAddress(input).authority.toLowerCase();
      final existing = _saved[address];
      if (expectedDeviceId != null &&
          existing?.deviceId != null &&
          existing!.deviceId != expectedDeviceId) {
        throw const _DeviceMismatch();
      }
      final lamp =
          existing ??
          DesktopLamp(
            name: '玄晖',
            address: address,
            session: _createSession(address),
          );
      try {
        final status = await lamp.session!.status();
        if (expectedDeviceId != null &&
            parseDeviceId(status['device_id']) != expectedDeviceId) {
          throw const _DeviceMismatch();
        }
        await _recordStatus(lamp, status);
        lamp.online = true;
        await _readSecret(lamp);
        candidate = lamp;
      } catch (_) {
        if (existing == null) lamp.session?.close();
        rethrow;
      }
    });
    return identified ? candidate : null;
  }

  Future<void> _selectLan(DesktopLamp device) {
    // Re-adding the same hardware by IP and by .local should leave a single
    // LAN entry. Only replace the old route after the new one was accepted.
    _saved.removeWhere((address, other) {
      if (device.deviceId == null ||
          other.isBle ||
          address == device.address ||
          other.deviceId != device.deviceId) {
        return false;
      }
      other.session?.close();
      if (firmwareRun?.device == other) firmwareRun = null;
      return true;
    });
    _saved[device.address] = device;
    device.paused = false;
    _selected = device;
    return _persist();
  }

  Future<bool> activate(
    DesktopLamp device, {
    String password = '',
    bool remember = true,
  }) async {
    if (busy || bleOnly || device.isBle) return false;
    final result = await _manage('正在连接', () async {
      if (!device.demo && device.requiresLogin && !device.signedIn) {
        if (password.isEmpty) throw const LampException('请输入设备管理密码');
        final session = device.session!;
        device.light = await session.connect(password);
        final status = await session.status();
        await _recordStatus(device, status);
        device.online = true;
        device.autoLoginPaused = false;
        device._triedStoredToken = true;
        device._lastAutoLoginAt = null;
        device._lastAutoLoginBoot =
            status['boot']?.toString() ?? device.light?.boot;
        await _rememberLogin(device, password, remember);
      }
      _switchTarget();
      if (device.demo) {
        _demoSelected = _demoDevices.indexOf(device);
      } else {
        await _selectLan(device);
      }
    });
    if (result) _schedulePoll();
    return result;
  }

  Future<bool> activateWithSavedPassword(DesktopLamp device) async {
    if (busy || device.demo) return false;
    if (device.isBle) {
      if (device != current || !supportsManagement) return false;
      if (adminAvailable) return true;
      var restored = false;
      final ok = await _manage('正在登录设备', () async {
        restored = await _restoreBleManager(device, userInitiated: true);
      });
      return ok && restored;
    }
    if (bleOnly) return false;
    var recovered = false;
    final ok = await _manage('正在连接', () async {
      if (!device.requiresLogin) {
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
          await _recordStatus(device, status);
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
      _resumeLogin(device);
      _switchTarget();
      await _selectLan(device);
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
    // Cancel any standby LAN login before deleting the shared record.
    await _manage('正在忘记已保存密码', () => _deleteSecret(device));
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
    // A wheel press or a second controller can turn the lamp off mid-drag.
    if (!next.on && device == current) _discardSliderEdits();
    device.light = device.isBle ? _bleTarget(device, next) : next;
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
    device.pairingStatus = null;
    device.maintenance = null;
    _discardEdits();
    _reconcileNeeded = false;
    _preserveErrorOnReconcile = false;
    _postWriteChecksRemaining = 0;
    _error = overrideMessage ?? lampError(error);
  }

  Future<void> refresh({bool details = false, bool reconcile = false}) async {
    if (_disposed || missingRoute) return;
    final device = current;
    if (device != null && device.isBle) {
      if ((_visible || details || reconcile) &&
          !busy &&
          !_requestInFlight &&
          !_scanning &&
          _opening == null) {
        await _refreshBle(
          device,
          read: details || reconcile,
          reconcile: reconcile,
        );
      }
      return;
    }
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
    var justAutoLoggedIn = false;
    var authErrorSet = false;
    _pollTimer?.cancel();
    _pollTimer = null;
    _requestInFlight = true;
    if (!wasOnline) _emit();
    try {
      if (_networkChanged) {
        _networkChanged = false;
        session.networkChanged();
      }
      if (device.paused && !device._triedStoredToken) {
        // A logged-out lamp may still offer explicit login with the saved
        // password. Never restore its token or log in as part of a refresh.
        await _readSecret(device);
        if (_generation != generation) return;
        device._triedStoredToken = true;
      }
      final restoredFromStore = await _restoreToken(device);
      if (_generation != generation) return;
      if (details ||
          device.status['developer_pending'] == true ||
          !wasOnline ||
          !wasSignedIn ||
          restoredFromStore) {
        final status = await session.status();
        if (_generation != generation) return;
        await _recordStatus(device, status);
        if (_generation != generation) return;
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
            device.requiresLogin &&
            !device.paused &&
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
          await _recordStatus(device, status);
          if (_generation != generation) return;
        }
      }
      _reconcileNeeded = false;
      _preserveErrorOnReconcile = false;
      // A routine LAN light read says nothing about a rejected settings
      // change. Keep the message until a new action or a full refresh.
      if (!preserveError &&
          !authErrorSet &&
          (!wasOnline ||
              reconcile ||
              justAutoLoggedIn ||
              (details && device.signedIn))) {
        _error = null;
      }
    } catch (error) {
      if (_generation != generation) return;
      if (error is LampException && error.sessionExpired) {
        String? currentBoot;
        try {
          final status = await session.status();
          if (_generation != generation) return;
          await _recordStatus(device, status);
          if (_generation != generation) return;
          device.online = true;
          currentBoot = status['boot']?.toString();
        } catch (_) {
          // Proceed with silent relogin check using cached metadata.
        }
        if (_generation != generation) return;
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
          if (reloginError is! LampException || reloginError.status == null) {
            device.online = false;
          }
        }
      } else {
        _discardEdits();
        _reconcileNeeded = false;
        _preserveErrorOnReconcile = false;
        _postWriteChecksRemaining = 0;
        _error = lampError(error);
        if (error is! LampException ||
            error.status == null ||
            error.status! >= 500) {
          device.online = false;
        }
      }
    } finally {
      if (_generation == generation) {
        _requestInFlight = false;
        final fallback = !connected && (!device.online || device.requiresLogin)
            ? _otherRoute(device)
            : null;
        if (fallback != null && !busy && !_scanning) {
          final networkChanged = _networkChanged;
          _switchTarget();
          _selected = fallback;
          _networkChanged = networkChanged;
          _probeDue = networkChanged;
          unawaited(_persist());
          await _refreshBle(fallback, read: true, reconcile: false);
        } else {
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
    _discardSliderEdits();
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
    if (device.light?.on != true) _discardSliderEdits();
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
      } else if (device.isBle) {
        state = await _ble.write(on: power, brightness: brightness, cct: cct);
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
    _cancelLanProbe();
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
            usingBle ||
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
        if (usingBle) {
          _clearBleManager(current!, keepConnectionInfo: connected);
          _error = error.message;
        } else {
          _handleSessionExpired(current!, error, overrideMessage: authError);
        }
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
    if (busy || _disposed || device == null || device.demo || !adminAvailable) {
      return false;
    }
    return _manage('正在退出登录', () async {
      final id = device.deviceId;
      if (id != null) {
        _signedOut.add(id);
        _temporaryPasswords.remove(id);
      }
      // Logging out applies to the whole lamp. The Bluetooth bond can
      // still control light targets, even without administrator access.
      for (final route in _sameLamp(device)) {
        route.autoLoginPaused = true;
        if (!route.isBle) {
          route.paused = true;
          if (route != device) route.session?.clearSession();
          route.light = null;
        }
        route.pd = null;
        route.supplySnapshot = null;
        route.homeKit = route.maintenance = route.pairingStatus = null;
      }
      final saved = _persist();
      try {
        if (device.isBle) {
          await _bleRequest(device, 'logout', body: {});
        } else {
          await device.session!.logout(
            timeout: const Duration(milliseconds: 1500),
          );
        }
      } on LampException catch (error) {
        if (!error.sessionExpired) rethrow;
      } finally {
        if (device.isBle) {
          _clearBleManager(device, keepConnectionInfo: connected);
        }
        device.session?.clearSession();
        await _clearStoredToken(device);
        await saved;
      }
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
      _switchTarget(removing: true);
    } else if (_probingLan == device) {
      _probingLan = null;
    }
    _saved.remove(device.address);
    if (firmwareRun?.device == device) {
      firmwareRun = null;
    }
    if (wasCurrent) {
      final remaining = devices;
      _selected =
          _preferredRoute(device) ??
          (remaining.isEmpty
              ? null
              : _preferredRoute(
                  remaining[index.clamp(0, remaining.length - 1)],
                ));
    }
    if (!sharesCredential(device)) {
      _signedOut.remove(device.deviceId);
      await _deleteSecret(device);
    } else if (!device.isBle &&
        !_saved.values.any(
          (other) => !other.isBle && other.deviceId == device.deviceId,
        )) {
      // The password belongs to the lamp. Only the LAN session goes away.
      await _clearStoredToken(device);
    }
    device
      ..session = null
      ..light = null
      ..homeKit = null
      ..pairingStatus = null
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
      LampState? confirmation;
      if (device.demo) {
        device.status['lamp_power'] = config;
        device.light = device.light?.change(
          on: changed ? false : null,
          min: min,
          max: max,
          canStart: true,
        );
        confirmation = device.light;
      } else if (device.isBle) {
        device.status['lamp_power'] = await _bleRequest(
          device,
          'lamp-power',
          body: config,
        );
        confirmation = await _readBleReport(device);
      } else {
        final session = device.session!;
        device.status['lamp_power'] = await session.configurePower(config);
        for (var attempt = 0; attempt < (changed ? 8 : 1); attempt++) {
          try {
            confirmation = device.light = await session.read();
          } catch (_) {
            break;
          }
          if (device.light?.outputActive == false) break;
          await Future<void>.delayed(const Duration(milliseconds: 260));
        }
      }
      result = !changed
          ? '设置未变更'
          : confirmation?.outputActive == false
          ? '已保存，灯具已确认关闭'
          : '设置已保存，关灯状态未确认';
    }, retryOnSessionExpired: true);
    return saved ? result : null;
  }

  bool get canScanWifi {
    final device = current;
    if (device == null ||
        busy ||
        !device.wifiAvailable ||
        device.setupBlocked) {
      return false;
    }
    if (device.isBle) return adminAvailable;
    return !bleOnly && (!device.requiresLogin || adminAvailable);
  }

  Future<List<Json>?> scanWifi() async {
    final device = current;
    if (device == null || !canScanWifi) return null;
    List<Json>? result;
    await _manage('正在扫描 Wi-Fi', () async {
      if (device.demo) {
        result = [
          {'ssid': 'Studio_2.4G', 'rssi': -38, 'locked': true},
          {'ssid': 'Home_Main_2.4G', 'rssi': -55, 'locked': true},
          {'ssid': 'Lab_Guest_2.4G', 'rssi': -76, 'locked': false},
        ];
      } else if (device.isBle) {
        final reply = await _bleRequest(device, 'scan');
        final networks = reply['networks'];
        if (networks is! List ||
            !networks.every(
              (ap) =>
                  ap is Json &&
                  ap['ssid'] is String &&
                  ap['rssi'] is num &&
                  ap['locked'] is bool,
            )) {
          throw const LampException('灯具返回的 Wi-Fi 扫描结果无效');
        }
        result = networks.cast<Json>();
      } else {
        result = await device.session!.scanWifi();
      }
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
    if (device == null ||
        (bleOnly && !device.isBle) ||
        ((device.isBle || device.requiresLogin) && !adminAvailable)) {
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
      final session = device.session;
      final before = device.isBle
          ? await _readBleStatus(device)
          : await session!.status();
      if (!device.isBle) await _recordStatus(device, before);
      if (!device.wifiAvailable) {
        throw const LampException('请先启用局域网，或用 SW1 开启临时热点');
      }
      if (device.setupBlocked) {
        throw const LampException('当前不允许首次配网，请检查配对窗口和蓝牙绑定');
      }
      if (device.requiresLogin && !adminAvailable) {
        throw const LampException('请先登录设备管理');
      }
      final wasConfigured = before['configured'] == true;
      final createAdmin =
          !wasConfigured && before['admin_set'] != true && !device.isBle;
      final oldBoot = before['boot'];
      var acknowledged = false;
      try {
        final body = {
          'ssid': ssid,
          'wifi': password,
          if (createAdmin) 'admin': admin,
        };
        if (device.isBle) {
          await _bleRequest(device, 'setup', body: body);
        } else {
          await session!.configureWifi(body);
        }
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
      if (createAdmin && admin.isNotEmpty) {
        await _rememberLogin(device, admin, rememberAdmin);
      }
      for (var attempt = 0; attempt < 16; attempt++) {
        await Future<void>.delayed(const Duration(seconds: 1));
        Json status;
        try {
          status = device.isBle
              ? await _readBleStatus(device)
              : await session!.status();
        } on LampException catch (error) {
          if (device.isBle && error.status == 409) continue;
          rethrow;
        } catch (_) {
          continue;
        }
        if (oldBoot != null && status['boot'] != oldBoot) break;
        if (!device.isBle) await _recordStatus(device, status);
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
      result = device.isBle
          ? '尚未确认 Wi-Fi 连接，请刷新管理状态。'
          : '请连接 $ssid，再重新连接 ${device.host} 确认网络状态。';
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
          : device.isBle
          ? await _bleRequest(device, 'maintenance')
          : await device.session!.maintenance();
    }, retryOnSessionExpired: true);
  }

  // Another controller can pair or unpair while the setup code is visible.
  // Serialize reads with the radio and light polls without putting the whole
  // UI into a busy state or discarding an in-progress edit.
  Future<void> pollHomeKit() async {
    final device = current;
    if (_disposed ||
        !_visible ||
        busy ||
        _requestInFlight ||
        _scanning ||
        !adminAvailable ||
        device == null ||
        device.demo ||
        device.status['homekit'] != true) {
      return;
    }
    final generation = _generation;
    final previous = device.homeKit;
    _requestInFlight = true;
    try {
      final result = device.isBle
          ? await _bleRequest(device, 'homekit')
          : await device.session!.homeKit();
      if (!_disposed &&
          generation == _generation &&
          adminAvailable &&
          !mapEquals(previous, result)) {
        device.homeKit = result;
      }
    } catch (_) {
      // Hide stale credentials. A failed foreground read must not stop
      // future polls or erase the error from a failed settings change.
      if (generation == _generation) device.homeKit = null;
    } finally {
      if (!_disposed && generation == _generation) {
        _requestInFlight = false;
        if (!identical(previous, device.homeKit)) _emit();
        if (_pollTimer?.isActive != true ||
            _wakePending ||
            _queuedBrightness != null ||
            _queuedCct != null ||
            _queuedPower != null) {
          unawaited(_drain());
        }
      }
    }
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
        // Never keep an old pairing code if a manual refresh times out.
        if (change == null) device.homeKit = null;
        final result = device.isBle
            ? await _bleRequest(device, 'homekit', body: change)
            : await device.session!.homeKit(change);
        if (result['restarting'] == true) {
          if (device.isBle) _releaseBle(clearDetails: false);
          device.session?.clearSession();
          device.homeKit = null;
          device.online = false;
        } else {
          device.homeKit = result;
        }
      }
    }, retryOnSessionExpired: true);
  }

  // Prefer a verified LAN connection to this lamp before confirmation.
  // A transfer is pinned to the confirmed route for its entire lifetime.
  Future<void> prepareFirmwareRoute() async {
    final d = current;
    if (_disposed || busy || d == null || _otherRoute(d) == null) return;
    if (!d.isBle) {
      await refresh(details: true);
    } else {
      if (_probingLan == null) _scheduleLanProbe(immediate: true);
      await _lanProbeTask;
    }
  }

  void _checkUpdateTarget(Json status, FirmwareImage firmware) {
    if (status['image'] == firmware.image) {
      throw const LampException('设备已运行此镜像');
    }
    if (status['pair_mode'] == true || status['pair_ap'] == true) {
      throw const LampException('请先关闭配对窗口和临时热点');
    }
    if (status['valid'] == false) {
      throw const LampException('请等待设备完成启动验证');
    }
    if (status['capacity'] case final int capacity
        when firmware.size > capacity) {
      throw const LampException('固件文件超过目标分区容量');
    }
  }

  Future<bool> install(FirmwareImage firmware) async {
    final device = current;
    if (device == null || device.isBle || !adminAvailable || busy) return false;
    firmwareRun = null;
    final ok = await _manage('正在更新固件', () async {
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
      if (!device.demo) await _recordStatus(device, before);
      if (_disposed || current != device || !adminAvailable) {
        throw const LampException('请重新连接灯具并确认安装');
      }
      firmware.checkCompatibility(before);
      if (before['capacity'] is! int) {
        throw const LampException('未读取到目标分区容量');
      }
      _checkUpdateTarget(before, firmware);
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
    return ok && firmwareRun?.stage == UpdateStage.success;
  }

  Future<void> recheckUpdate() async {
    final run = firmwareRun;
    final d = current;
    if (run == null ||
        run.stage != UpdateStage.unconfirmed ||
        d == null ||
        missingRoute ||
        (d != run.device &&
            (d.deviceId == null || d.deviceId != run.device.deviceId)) ||
        (!connected && (d.isBle || d != run.device))) {
      return;
    }
    // A confirmed upload never moves to another link. Its result can be
    // checked on any available route to this exact lamp without writing.
    await _manage('正在确认固件', () async {
      Json status;
      if (d.isBle) {
        Json? identity;
        if (d.deviceId != null) {
          identity = await _bleRequest(d, 'status', public: true);
          if (parseDeviceId(identity['device_id']) != d.deviceId) {
            _releaseBle();
            throw const _DeviceMismatch();
          }
        }
        final ota = BleStatus.decode(await _ble.otaStatus());
        await _readBleVersion();
        if (_disposed || d != current || !_ble.connected) return;
        bleStatus = ota;
        status = {
          'boot': ?identity?['boot'],
          'slot': 'ota_${ota.slot}',
          'image': ota.image,
          'valid': ota.valid,
          'version': bleVersion ?? identity?['version'],
        };
      } else {
        status = await d.session!.status();
        await _recordStatus(d, status);
      }
      firmwareRun = _bootResult(run, status, ble: d.isBle) ?? run;
    });
  }

  FirmwareRun? _bootResult(FirmwareRun run, Json status, {bool ble = false}) {
    if (status['valid'] != true) return null;
    final oldBoot = run.before['boot'];
    if ((!ble && status['boot'] == null) ||
        (oldBoot != null && oldBoot == status['boot'])) {
      return null;
    }
    if (((ble && status['version'] == null) ||
            status['version'] == run.firmware.version) &&
        status['image'] == run.firmware.image &&
        status['slot'] == run.before['target']) {
      return run.next(
        UpdateStage.success,
        progress: 1,
        detail: '${run.firmware.version} · ${status['slot']} 已验证',
      );
    }
    if (status['image'] == run.before['image'] &&
        status['slot'] == run.before['slot']) {
      if (oldBoot == null || status['boot'] == null) return null;
      return run.next(UpdateStage.rollback, detail: '设备已回退到更新前的固件');
    }
    return run.next(UpdateStage.failed, detail: '设备已上线，但运行镜像与目标不符');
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
      final result = _bootResult(run, status);
      if (result == null) continue;
      device.session?.clearSession();
      await _recordStatus(device, status);
      device.light = null;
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
      firmwareRun = result;
      return;
    }
    firmwareRun = run.next(
      UpdateStage.unconfirmed,
      detail: '暂未确认目标镜像。请确认灯具已重新连接，再检查更新结果。',
    );
  }

  BleLink? _bleLink;
  BleLink get _ble => _bleLink ??= SystemBleLink();
  StreamSubscription<LampState>? _notifications;
  StreamSubscription<void>? _disconnects;
  Future<void> _closing = Future.value();
  Future<void>? _opening;
  bool _scanning = false;
  bool _repairingBle = false;
  bool get usingBle => current?.isBle == true;
  BleStatus? bleStatus;
  bool get allowBleBin =>
      usingBle &&
      connected &&
      bleStatus?.developer == true &&
      current?.status['developer'] != false;

  Future<void> _syncBlePolicy(DesktopLamp d) async {
    final policy = d.status['developer'];
    if (d != current ||
        !d.online ||
        bleStatus == null ||
        (policy is bool && policy == bleStatus!.developer)) {
      return;
    }
    final generation = _generation;
    try {
      final updated = BleStatus.decode(await _ble.otaStatus());
      if (generation == _generation && d.online) bleStatus = updated;
    } on LampException {
      // Management stays usable if OTA is unavailable. A fresh successful
      // status read is still mandatory just before either START command.
    }
  }

  BleTransferMetrics? transferMetrics;
  String? bleVersion;
  Future<void> _readBleVersion() async {
    final generation = _generation;
    try {
      final version = await _ble.firmwareVersion();
      if (_generation == generation) bleVersion = version;
    } catch (_) {
      if (_generation == generation) bleVersion = null;
    }
  }

  double? updateFraction;
  String? updateMessage;
  bool _cancelUpdate = false;
  bool get updatingBle => operation == '正在蓝牙升级';

  // A scan finishes before the user selects a peripheral. Keep automatic
  // retries and route changes paused for the entire repair dialog.
  Future<bool> withBleRepair(
    DesktopLamp target,
    Future<bool> Function() pick,
  ) async {
    if (_disposed ||
        _repairingBle ||
        busy ||
        reconnecting ||
        !target.isBle ||
        target != current ||
        connected) {
      return false;
    }
    _repairingBle = true;
    _pollTimer?.cancel();
    _cancelLanProbe();
    try {
      return await pick();
    } finally {
      _repairingBle = false;
      if (!_disposed) {
        _scheduleLanProbe(immediate: true);
        _schedulePoll();
      }
    }
  }

  // Preserve the exact platform ID. A broadcast name is not a safe way
  // to join LAN credentials to a Bluetooth peripheral.
  Future<List<BlePeer>> scanBle() async {
    if (_disposed ||
        busy ||
        _scanning ||
        preferences.mode == LinkMode.lan ||
        preferences.demo) {
      return [];
    }
    _scanning = true;
    try {
      if (_opening != null) _switchTarget();
      await _closing;
      // A scan shares the same native link as a state read already in flight.
      while (usingBle && _requestInFlight && !_disposed) {
        await Future<void>.delayed(const Duration(milliseconds: 30));
      }
      if (_disposed || preferences.mode == LinkMode.lan || preferences.demo) {
        return [];
      }
      return await _ble.scan();
    } finally {
      _scanning = false;
      _schedulePoll();
    }
  }

  BlePairingStep? _pairingStep;

  void cancelBlePairing() {
    if (_disposed || _pairingStep != BlePairingStep.waiting) return;
    // Disconnect the applicant. A management cancellation would instead
    // close the lamp's whole pairing window for all other clients.
    _pairingStep = null;
    _switchTarget();
  }

  Future<bool> addBle(
    BlePeer peer, {
    DesktopLamp? pairWith,
    void Function(BlePairingStep)? onPairing,
  }) async {
    if (busy ||
        preferences.demo ||
        preferences.mode == LinkMode.lan ||
        peer.id.isEmpty) {
      return false;
    }
    final address = 'ble:${peer.id}';
    final ok = await _manage('正在连接蓝牙', () async {
      final existing = _saved[address];
      final repair = pairWith?.isBle == true;
      if (pairWith != null) {
        final allowed = repair
            ? current == pairWith &&
                  !connected &&
                  (pairWith.deviceId != null || address == pairWith.address)
            : canPairOtherRoute(pairWith);
        if (!allowed ||
            (existing?.deviceId != null &&
                existing!.deviceId != pairWith.deviceId)) {
          throw const _DeviceMismatch();
        }
      }
      // Advertisements are only scan hints. Pin the expected MAC before
      // reading the encrypted status, reporting a client name or saving.
      final device = pairWith != null
          ? DesktopLamp(
              name: pairWith.name,
              address: address,
              deviceId: pairWith.deviceId,
            )
          : existing ?? DesktopLamp(name: peer.name, address: address);
      _switchTarget();
      final generation = _generation;
      try {
        await _openBle(
          device,
          onPairing: (step) {
            if (_disposed || generation != _generation) return;
            _pairingStep = step;
            onPairing?.call(step);
          },
        );
      } finally {
        _pairingStep = null;
      }
      if (_disposed || generation != _generation) {
        throw const LampException('已取消配对');
      }
      device.paused = false;
      // Forgetting a peripheral in the OS can change its local identifier.
      // Keep the old entry until the encrypted connection and full MAC match.
      if (device.deviceId != null) {
        _saved.removeWhere(
          (key, route) =>
              key != address &&
              route.isBle &&
              route.deviceId == device.deviceId,
        );
      }
      _saved[address] = device;
      if (pairWith == null || repair) {
        _selected = device;
        await _resumeBleAccess(device);
      } else {
        // The LAN connection is still active. Release the temporary GATT
        // connection after verification to free the lamp's client slot.
        _switchTarget();
        device.online = false;
      }
      await _persist();
    });
    if (ok && usingBle) _scheduleLanProbe(immediate: true);
    return ok;
  }

  void _releaseBle({bool clearDetails = true}) {
    _bleAdminToken = null;
    if (usingBle) _clearBleManager(current!);
    if (clearDetails) {
      updateFraction = null;
      updateMessage = null;
      bleStatus = null;
      transferMetrics = null;
      bleVersion = null;
    }
    final opening = _opening;
    _opening = null;
    // A suspended Android app can still own a native autoConnect request
    // after a failed connection. Cancel it on pause, disposal or selection.
    if ((clearDetails && _bleLink != null) ||
        opening != null ||
        _notifications != null ||
        _disconnects != null ||
        _bleLink?.connected == true) {
      if (usingBle) current?.online = false;
      unawaited(_notifications?.cancel());
      unawaited(_disconnects?.cancel());
      _notifications = null;
      _disconnects = null;
      _closing = _closing
          .then((_) async {
            // Cancel a pending native connect immediately, and wait for its
            // callback to settle before opening the next peripheral on this link.
            await _ble.disconnect().catchError((_) {});
            if (opening != null) {
              await opening.catchError((_) {});
              if (_ble.connected) await _ble.disconnect();
            }
          })
          .catchError((_) {});
    }
  }

  Future<void> disconnectBle() async {
    if (_disposed || busy || !usingBle) return;
    final lan = _otherRoute(current!);
    _switchTarget();
    current!.paused = true;
    if (lan != null) {
      // Pause only Bluetooth. Recheck LAN before showing the lamp as online
      // or accepting any commands for it.
      _selected = lan..online = false;
      _started = true;
    }
    final saved = _persist();
    _emit();
    if (lan != null) await refresh(details: true);
    await saved;
    await _closing;
  }

  Future<void> reconnectBle() async {
    if (missingRoute) return;
    if (_disposed || !usingBle || busy || _opening != null || _scanning) return;
    final device = current!;
    if (connected) return refresh(details: true);
    await _manage('正在连接蓝牙', () async {
      _releaseBle(clearDetails: false);
      device.paused = false;
      await _persist();
      if (!_disposed) await _openBle(device);
    });
  }

  Future<void> _openBle(
    DesktopLamp d, {
    void Function(BlePairingStep)? onPairing,
  }) => _opening = _connectBle(d, onPairing);

  Future<void> _checkBleConnection(DesktopLamp d) async {
    // Control-only firmware uses the platform's bonded peripheral ID.
    // Once a MAC is known, verify it on every new link, including after OTA.
    if (_managementLink == null) {
      if (d.deviceId != null) throw const _DeviceMismatch();
      return;
    }
    try {
      await _readBleStatus(d);
    } on _DeviceMismatch {
      rethrow;
    } catch (_) {
      if (d.deviceId != null) rethrow;
      d.status = {};
    }
  }

  Future<void> _connectBle(
    DesktopLamp d,
    void Function(BlePairingStep)? onPairing,
  ) async {
    final generation = _generation;
    await _closing;
    if (_disposed || _generation != generation) return;
    try {
      final link = _ble;
      final baseline = onPairing == null && link is BleReconnectLink
          ? await (link as BleReconnectLink).reconnectKnown(d.bleId)
          : await link.connect(d.bleId, onPairing: onPairing);
      if (_disposed || generation != _generation) return;
      d.light = baseline;
      _notifications = _ble.states.listen((s) {
        if (generation != _generation ||
            _disposed ||
            updatingBle ||
            !_ble.connected) {
          return;
        }
        _applyLightState(d, s, polled: false);
        _emit();
      });
      _disconnects = _ble.disconnected.listen((_) {
        if (generation != _generation || _disposed || updatingBle) return;
        final wasOnline = d.online;
        _clearBleManager(d);
        d.online = false;
        _discardEdits();
        _reconcileNeeded = false;
        _error = '蓝牙连接已断开，正在等待自动重连';
        _emit();
        // Android may suspend timers just after handling a background
        // disconnect. Start one attempt while the callback is still active.
        // The usual backoff applies if opening or restoring the link fails.
        if (wasOnline &&
            !_visible &&
            defaultTargetPlatform == TargetPlatform.android &&
            !d.paused &&
            generation == _generation &&
            !_disposed) {
          _wake();
          return;
        }
        _schedulePoll();
      });
      BleStatus? status;
      try {
        status = BleStatus.decode(await _ble.otaStatus());
      } catch (_) {
        // Original control-only firmware has no update characteristic.
      }
      if (_disposed || generation != _generation) return;
      bleStatus = status;
      await _readBleVersion();
      if (_disposed || generation != _generation) return;
      await _checkBleConnection(d);
      if (_disposed || generation != _generation) return;
      await _reportClientName(d);
      if (_disposed || generation != _generation) return;
      if (!_ble.connected) throw const LampException('蓝牙连接已断开');
      _error = null;
      // Temporary validation and quick pairing from LAN must never open
      // an admin session on the standby handle.
      if (onPairing == null && d == current) await _resumeBleAccess(d);
      if (_disposed || generation != _generation) return;
      if (!_ble.connected) throw const LampException('蓝牙连接已断开');
      d.online = true;
      if (d.bleBondLost) {
        d.bleBondLost = false;
        if (_saved[d.address] == d) await _persist();
      }
    } catch (error) {
      if (_disposed || generation != _generation) return;
      d.online = false;
      _opening = null;
      _releaseBle(clearDetails: false);
      if (error is BleBondLostException &&
          !d.bleBondLost &&
          _saved[d.address] == d) {
        // Retain the offline lamp, its MAC and its pairing shortcut. A
        // timeout, busy controller or disabled adapter is never sufficient.
        d.bleBondLost = true;
        await _persist();
      }
      rethrow;
    } finally {
      if (generation == _generation) _opening = null;
    }
  }

  Future<void> _refreshBle(
    DesktopLamp d, {
    required bool read,
    required bool reconcile,
  }) async {
    if (d.paused || d.bleBondLost || _repairingBle) return;
    if (!d.online || !_ble.connected) {
      _pollTimer?.cancel();
      _reconcileNeeded = false;
      _discardEdits();
      d.online = false;
      _releaseBle(clearDetails: false);
      if (reconcile) {
        _emit();
        _schedulePoll();
        return;
      }
      final generation = _generation;
      final knownMac = d.deviceId;
      final opening = _openBle(d);
      // A slow native reconnect must not block recovery of the LAN route.
      _scheduleLanProbe();
      _emit();
      try {
        await opening;
      } catch (error) {
        if (_generation == generation) {
          _error ??= lampError(error);
        }
      } finally {
        if (_generation == generation) {
          _emit();
          if (knownMac == null && d.online) _scheduleLanProbe(immediate: true);
          _schedulePoll();
        }
      }
    } else if (read) {
      final generation = _generation;
      _requestInFlight = true;
      try {
        final next = await _ble.read();
        if (_generation == generation && d.online) {
          _applyLightState(d, next, polled: true);
          if (!reconcile) _error = null;
          if (!reconcile && _managementLink != null) {
            try {
              await _readBleStatus(d);
            } on _DeviceMismatch {
              rethrow;
            } catch (error) {
              if (_generation == generation) _error = lampError(error);
            }
          }
        }
      } catch (error) {
        if (_generation == generation) {
          _error = lampError(error);
          d.online = false;
          _discardEdits();
          _releaseBle(clearDetails: false);
        }
      } finally {
        if (_generation == generation) {
          _requestInFlight = false;
          _reconcileNeeded = false;
          _emit();
          if (d.online) {
            unawaited(_drain());
          } else {
            _schedulePoll();
          }
        }
      }
    }
  }

  void cancelBleUpdate() {
    if (updatingBle && (updateFraction ?? 1) < 0.96) {
      _cancelUpdate = true;
      _bleUploadMessage('正在取消升级');
    }
  }

  void _bleUploadMessage(String message) {
    updateMessage = message;
    firmwareRun = firmwareRun?.next(
      UpdateStage.uploading,
      progress: updateFraction ?? 0,
      detail: message,
    );
    _emit();
  }

  // Startup confirmation and the first control read are separate operations.
  // A transient read failure must never resend firmware or a light command.
  Future<void> _restoreBleLight(DesktopLamp d, {required bool verified}) async {
    final attempts = verified ? 3 : 1;
    for (var attempt = 0; attempt < attempts; attempt++) {
      if (attempt > 0) {
        await Future<void>.delayed(Duration(milliseconds: 500 * attempt));
      }
      if (_disposed || d != current) return;
      try {
        if (attempt > 0 && (!_ble.connected || attempt == 2)) {
          // Only the already bonded peripheral is eligible. Rebuild the
          // notification subscription if readback on the first link failed.
          await _ble.otaReconnect();
          final status = BleStatus.decode(await _ble.otaStatus());
          if (!status.valid ||
              status.image != bleStatus?.image ||
              status.slot != bleStatus?.slot) {
            break;
          }
        }
        if (!_ble.connected) continue;
        final state = await _ble.read();
        if (!_ble.connected) continue;
        await _checkBleConnection(d);
        if (!_ble.connected) continue;
        d.light = state;
        if (_bleAdminToken == null) await _resumeBleAccess(d);
        if (!_ble.connected) continue;
        d.online = true;
        return;
      } on _DeviceMismatch {
        break;
      } catch (_) {
        // Retry only after a verified boot. Preserve any original OTA error.
      }
    }
    d.online = false;
    _discardEdits();
    if (verified) {
      _error = '新固件已验证，灯光状态未恢复，请重新连接蓝牙';
    }
    _releaseBle(clearDetails: false);
    await _closing;
  }

  Future<void> _prepareBleUpdate(
    DesktopLamp d,
    FirmwareImage firmware,
    BleStatus before, {
    required bool turnOff,
  }) async {
    void checkLink() {
      if (_cancelUpdate || _disposed) throw const LampException('已取消蓝牙更新');
      if (current != d || !connected || !_ble.connected) {
        throw const LampException('请重新连接灯具并确认安装');
      }
    }

    checkLink();
    await _checkBleConnection(d);
    checkLink();
    _checkUpdateTarget(d.status, firmware);
    if (d.status['image'] != null && d.status['image'] != before.image) {
      throw const LampException('设备运行镜像已变化，请重新确认');
    }
    if (!firmware.package!.signed && d.status['developer'] == false) {
      throw const LampException('请先在设备上确认开发者模式');
    }
    // The device enforces exclusive ownership at START even when this
    // trusted client has no administrator access to the pairing list.
    if (adminAvailable && d.status['ble'] == true) {
      final peers = await _bleRequest(d, 'ble');
      d.pairingStatus = peers;
      if (peers['connections'] != 1 ||
          peers['pair_mode'] == true ||
          peers['pair_ap'] == true ||
          peers['securing'] == true ||
          peers['pending'] == true) {
        throw const LampException('请关闭配对窗口并断开其他蓝牙客户端');
      }
    }
    final state = await _ble.read();
    checkLink();
    _applyLightState(d, state, polled: true);
    if (state.on) {
      if (!turnOff) throw const LampException('请先关灯再升级');
      _bleUploadMessage('正在关闭灯光');
      checkLink();
      // BleLink.write returns the actual value read back after the write.
      final off = await _ble.write(on: false);
      checkLink();
      _applyLightState(d, off, polled: false);
      if (off.on || d.light?.on != false) {
        throw const LampException('未确认关灯，已停止升级');
      }
    }
    _clearBleManager(d);
  }

  Future<bool> installBle(BlePackage package, {bool turnOff = false}) async {
    final d = current;
    if (_disposed ||
        d == null ||
        !usingBle ||
        !connected ||
        busy ||
        _scanning) {
      return false;
    }
    final firmware = FirmwareImage.fromPackage(package);
    var run = FirmwareRun(d, firmware, {...d.status}, UpdateStage.uploading);
    firmwareRun = run;
    _cancelUpdate = false;
    transferMetrics = BleTransferMetrics();
    updateFraction = 0;
    updateMessage = '核对蓝牙连接';
    return _manage('正在蓝牙升级', () async {
      try {
        bleStatus = await runBleUpdate(
          _ble,
          package,
          beforeStart: (before) async {
            // Legacy devices may only expose the current slot and image
            // through the OTA service. Snapshot the fresh preflight reading.
            run = FirmwareRun(d, firmware, {
              ...run.before,
              'image': before.image,
              'slot': 'ota_${before.slot}',
              'target': d.status['target'] ?? 'ota_${1 - before.slot}',
            }, UpdateStage.uploading);
            firmwareRun = run;
            await _prepareBleUpdate(d, firmware, before, turnOff: turnOff);
          },
          progress: (fraction, label) {
            if (!_cancelUpdate) {
              updateFraction = fraction == 1 ? 0.99 : fraction;
              updateMessage = fraction == 1 ? '启动验证通过，正在恢复灯光状态' : label;
              firmwareRun = run.next(
                fraction >= 0.98
                    ? UpdateStage.reconnecting
                    : fraction >= 0.96
                    ? UpdateStage.installing
                    : UpdateStage.uploading,
                progress: updateFraction!,
                detail: updateMessage!,
              );
              _emit();
            }
          },
          cancelled: () => _cancelUpdate || _disposed,
          metrics: transferMetrics,
        );
        await _readBleVersion();
        await _restoreBleLight(d, verified: true);
        updateFraction = 1;
        updateMessage = '已更新至 ${package.version}，重启验证通过';
        firmwareRun = run.next(
          UpdateStage.success,
          progress: 1,
          detail: updateMessage!,
        );
      } catch (error) {
        updateFraction = null;
        updateMessage = null;
        firmwareRun = run.next(switch (error) {
          BleBootUnconfirmed() => UpdateStage.unconfirmed,
          BleBootRollback() => UpdateStage.rollback,
          _ => UpdateStage.failed,
        }, detail: lampError(error));
        if (error is _DeviceMismatch) {
          _releaseBle(clearDetails: false);
        } else {
          await _restoreBleLight(d, verified: false);
        }
        rethrow;
      }
    });
  }

  void _discardSliderEdits() {
    _sliderTimer?.cancel();
    _sliderTimer = null;
    _sliderValue = _cctValue = _queuedBrightness = _queuedCct = null;
  }

  void _discardEdits() {
    _discardSliderEdits();
    _queuedPower = null;
    _powerPending = false;
  }

  // A late 401 can clear the token inside LanLamp before the controller's
  // generation check. Retire that in-flight client before reselecting it.
  void _retireLanRequest(DesktopLamp previous) {
    final old = previous.session!;
    final next = _createSession(previous.address);
    if (!identical(next, old)) {
      next.rememberDeviceId(previous.deviceId);
      next.rememberHost(previous.savedHostname);
      next.rememberIp(previous.savedIp);
      if (!previous.paused && old.sessionToken != null) {
        next.restoreSession(old.sessionToken!);
      }
      previous.session = next;
      previous.online = false;
      old.close();
    }
  }

  void _cancelLanProbe() {
    _lanProbeTimer?.cancel();
    _lanProbeTimer = null;
    _probeDue = false;
    _lanProbeTask = null;
    if (_probingLan case final device?) {
      _probingLan = null;
      _retireLanRequest(device);
    }
  }

  void _switchTarget({bool removing = false}) {
    _generation++;
    _cancelLanProbe();
    final previous = current;
    // Refresh configuration snapshots when returning from another route.
    previous?.homeKit = null;
    previous?.maintenance = null;
    if (!removing && _requestInFlight && previous?.session != null) {
      _retireLanRequest(previous!);
    }
    _releaseBle();
    _retryStep = 0;
    _wakePending = false;
    _networkChanged = false;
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
    _temporaryPasswords.clear();
    _generation++;
    _lanProbeTimer?.cancel();
    _probingLan = null;
    _cancelUpdate = true;
    _releaseBle();
    _pollTimer?.cancel();
    _pollTimer = null;
    _discardEdits();
    for (final device in _saved.values) {
      device.session?.close();
    }
    super.dispose();
  }
}
