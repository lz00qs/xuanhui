import 'dart:async';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xuanhui_app/ble_link.dart';
import 'package:xuanhui_app/credential_store.dart';
import 'package:xuanhui_app/design.dart';
import 'package:xuanhui_app/lamp_connection.dart';
import 'package:xuanhui_app/lamp_controller.dart';
import 'package:xuanhui_app/management.dart';

const _mac = '00112233abcd';
const _local = '0-112233445566';
const _other = '1-112233445566';
const _sameSuffix = '00112244abcd';
const _host = 'xuanhui-hub-abcd.local';
const _ip = '192.0.2.83';
const _light = LampState(on: false, brightness: 41);
const _peer = BlePeer('peripheral', '玄晖 abcd');
final _macOS = TargetPlatformVariant.only(TargetPlatform.macOS);

class _Lan extends LanLamp {
  _Lan(this.rig, super.address);
  final _Rig rig;

  @override
  Future<Json> status() async => {
    'device_id': address == _ip ? rig.ipMac : rig.hostMac,
    'hostname': _host,
    'ip': _ip,
    'admin_set': true,
    'configured': true,
    'authenticated': authenticated,
    if (authenticated) ...{
      'device_name': '书桌灯',
      'lan_enabled': true,
      'ble': true,
      'ble_enabled': true,
      'pair_mode': rig.open,
    },
  };

  @override
  Future<LampState> read() async => _light.change(on: rig.on);

  @override
  Future<LampState> write({bool? on, int? brightness, int? cct}) async {
    if (on != null) rig.on = on;
    return read();
  }

  @override
  Future<LampState> connect(String password) async {
    rig.logins.add(password);
    restoreSession('verified');
    return read();
  }

  @override
  Future<Json> pairing([Json? change]) async {
    if (change?['pair'] case final bool start) {
      rig.windows.add(start);
      rig.open = start;
    }
    if (change?['remove'] == '0-112233445566' || change?['clear'] == true) {
      rig.bonded = false;
    }
    return {
      'name': _peer.name,
      'remote_pairing': true,
      'physical_pairing': true,
      'available': rig.available,
      'incomplete_bonds': rig.incomplete,
      'securing': rig.securing,
      'ble_enabled': true,
      'bonds': (rig.bonded ? 1 : 0) + (rig.other ? 1 : 0),
      'connections': 0,
      'devices': [
        if (rig.bonded) {'id': _local, 'connected': false},
        if (rig.other) {'id': _other, 'connected': false},
      ],
      'pair_mode': rig.open,
      'remaining_s': rig.open ? 180 : 0,
    };
  }
}

class _Rig extends Fake
    implements BleLink, BleManagementLink, BleReconnectLink {
  final store = MemoryCredentialStore();
  String bleMac = _mac, ipMac = _mac, hostMac = _mac;
  bool open = false, on = false, bonded = false;
  bool available = true, incomplete = false, securing = false;
  bool other = false;
  bool reportsPeerId = true;
  LampException? reconnectError;
  int reconnects = 0;
  final saves = <PanelPreferences>[];
  final windows = <bool>[];
  final addresses = <String>[], logins = <String>[], requests = <String>[];
  final reports = <Json?>[];
  Completer<void>? approval, scanGate;
  List<BlePeer> nearby = const [BlePeer('other', '玄晖 9988'), _peer];

  @override
  bool connected = false;
  @override
  bool get supportsManagement => true;
  @override
  Stream<LampState> get states => const Stream.empty();
  @override
  Stream<void> get disconnected => const Stream.empty();

  @override
  Future<List<BlePeer>> scan() async {
    await scanGate?.future;
    return nearby;
  }

  @override
  Future<LampState> connect(
    String id, {
    void Function(BlePairingStep)? onPairing,
  }) async {
    requests.add(id);
    if (!open) throw const LampException('配对窗口未开启');
    onPairing?.call(BlePairingStep.waiting);
    await approval?.future;
    onPairing?.call(BlePairingStep.approved);
    open = false;
    bonded = true;
    connected = true;
    return _light;
  }

  @override
  Future<LampState> reconnectKnown(String id) async {
    reconnects++;
    if (reconnectError case final error?) throw error;
    connected = true;
    return _light;
  }

  @override
  Future<Json> manage(String endpoint, {Json? body, String? token}) async {
    if (endpoint == 'client-name') {
      reports.add(body);
      return {'saved': true};
    }
    if (endpoint == 'login') return {'token': 'radio'};
    if (endpoint == 'light') return {'on': false, 'brightness': 33};
    if (endpoint != 'status') throw StateError(endpoint);
    return {
      'device_id': bleMac,
      if (reportsPeerId) 'ble_peer_id': _local,
      'hostname': _host,
      'ip': _ip,
      'configured': true,
      'admin_set': true,
      'authenticated': token == 'radio',
      'ble_client_name': true,
    };
  }

  @override
  Future<LampState> read() async => _light;
  @override
  Future<void> disconnect() async => connected = false;

  Future<LampController> show(
    WidgetTester tester, {
    required bool ble,
    LinkMode mode = LinkMode.automatic,
    List<SavedLamp> extra = const [],
    bool overview = false,
  }) async {
    await tester.binding.setSurfaceSize(const Size(960, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final route = SavedLamp(
      '书桌灯',
      ble ? 'ble:peripheral' : _host,
      deviceId: _mac,
    );
    if (!ble) {
      await store.write('mac:$_mac', const DeviceSecret(token: 'current'));
    }
    final c = LampController(
      PanelPreferences(
        demo: false,
        mode: mode,
        devices: [route, ...extra],
        address: route.address,
      ),
      savePreferences: (prefs) async => saves.add(prefs),
      bleLink: this,
      clientName: () async => '办公电脑',
      credentialStore: store,
      createSession: (address) {
        addresses.add(address);
        return _Lan(this, address);
      },
      discoverLan: () async => [],
    )..setVisible(true);
    addTearDown(c.dispose);
    await tester.pump();
    await tester.pumpWidget(
      MaterialApp(
        theme: const DeskTokens().theme(),
        home: ManagementWindow(
          controller: c,
          initialPage: overview ? DevicePage.overview : DevicePage.settings,
          onQuick: () {},
          windowAction: (_) {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    if (!overview) await _tap(tester, ble ? '网络' : '蓝牙');
    return c;
  }
}

Future<void> _tap(WidgetTester tester, String label) async {
  final button = find.text(label);
  await tester.ensureVisible(button);
  await tester.tap(button);
  await tester.pumpAndSettle();
}

void _expectBoth(LampController c) {
  expect(c.preferences.devices.map((d) => d.deviceId), [_mac, _mac]);
  expect(
    c.routesFor(c.current!).map((d) => d.isBle),
    unorderedEquals([true, false]),
  );
  expect(c.visibleLamps.single, c.current);
  expect(c.linkLabel, 'LAN 已连接');
  expect(find.text('我的灯具 (1)'), findsOneWidget);
  expect(find.text('快速配对蓝牙'), findsNothing);
  expect(find.text('快速配对 LAN'), findsNothing);
}

void main() {
  const old = SavedLamp('书桌灯', 'ble:old', deviceId: _mac, blePeerId: _local);

  testWidgets('LAN 下恢复同灯的蓝牙自动重连，不开启配对或切换当前连接', (tester) async {
    const paused = SavedLamp(
      '书桌灯',
      'ble:old',
      deviceId: _mac,
      blePeerId: _local,
      paused: true,
    );
    const other = SavedLamp(
      '书桌灯',
      'ble:other',
      deviceId: _sameSuffix,
      paused: true,
    );
    final rig = _Rig()..bonded = true;
    final c = await rig.show(tester, ble: false, extra: [paused, other]);
    expect(find.text('本机已配对'), findsOneWidget);
    expect(find.text('快速配对蓝牙'), findsNothing);
    await _tap(tester, '恢复自动重连');
    expect(find.text('恢复自动重连'), findsNothing);
    expect(c.linkLabel, 'LAN 已连接');
    expect(
      rig.saves.last.devices
          .singleWhere((r) => r.address == paused.address)
          .paused,
      isFalse,
    );
    expect(
      rig.saves.last.devices
          .singleWhere((r) => r.address == other.address)
          .paused,
      isTrue,
    );
    expect(rig.requests, isEmpty);
    expect(rig.windows, isEmpty);
    expect(rig.reconnects, 0);
  }, variant: _macOS);

  testWidgets('本机被移除而另一地址类型仍绑定，保留 LAN 并可直接重新配对', (tester) async {
    final rig = _Rig()
      ..bonded = true
      ..other = true;
    final c = await rig.show(tester, ble: false, extra: [old]);
    expect(find.text('本机已配对'), findsOneWidget);
    final remove = find.descendant(
      of: find.byKey(const ValueKey(_local)),
      matching: find.text('删除设备'),
    );
    await tester.ensureVisible(remove);
    await tester.tap(remove);
    await tester.pumpAndSettle();
    await _tap(tester, '确认删除');
    expect(find.text('1 / 5'), findsOneWidget);
    expect(find.text('本机已配对'), findsNothing);
    expect(find.text('本机蓝牙配对已失效'), findsOneWidget);
    expect(find.text('重新配对'), findsOneWidget);
    expect(c.preferences.devices.last.bleBondLost, isTrue);
    expect(c.linkLabel, 'LAN 已连接');
    await _tap(tester, '重新配对');
    expect(rig.requests, [_peer.id]);
    expect(find.text('本机已配对'), findsOneWidget);
    expect(rig.other, isTrue);
    final restored = PanelPreferences.decode(c.preferences.encode());
    expect(restored.devices.last.blePeerId, _local);
    expect(restored.devices.last.bleBondLost, isFalse);
    _expectBoth(c);
  }, variant: _macOS);

  testWidgets('旧记录无本机地址时不猜测，重新验证只使用已绑定连接并保存本机身份', (tester) async {
    final rig = _Rig()..bonded = true;
    final c = await rig.show(
      tester,
      ble: false,
      extra: const [SavedLamp('书桌灯', 'ble:old', deviceId: _mac)],
    );
    expect(find.text('配对状态待确认'), findsOneWidget);
    expect(find.text('本机已配对'), findsNothing);
    await _tap(tester, '重新验证');
    expect(rig.reconnects, 1);
    expect(rig.requests, isEmpty);
    expect(rig.windows, isEmpty);
    expect(rig.connected, isFalse);
    expect(c.linkLabel, 'LAN 已连接');
    expect(c.preferences.devices.last.blePeerId, _local);
    expect(find.text('本机已配对'), findsOneWidget);
  }, variant: _macOS);

  testWidgets('旧固件无法验证本机身份时保留记录并提示更新', (tester) async {
    final rig = _Rig()
      ..reportsPeerId = false
      ..other = true;
    final c = await rig.show(
      tester,
      ble: false,
      extra: const [SavedLamp('书桌灯', 'ble:old', deviceId: _mac)],
    );
    await _tap(tester, '重新验证');
    expect(c.error, contains('请更新固件'));
    expect(find.text('配对状态待确认'), findsOneWidget);
    expect(c.linkLabel, 'LAN 已连接');
    expect(c.preferences.devices.last.bleBondLost, isFalse);
    expect(rig.requests, isEmpty);
  }, variant: _macOS);

  testWidgets('只有 BLE 时失效仍留在侧栏，取消和 MAC 不匹配不会覆盖记录，成功后替换系统 ID', (tester) async {
    final rig = _Rig()..reconnectError = const BleBondLostException();
    final c = await rig.show(tester, ble: true, overview: true);
    expect(find.text('我的灯具 (1)'), findsOneWidget);
    expect(find.text('重新配对'), findsOneWidget);
    expect(c.current!.bleBondLost, isTrue);
    expect(
      PanelPreferences.decode(c.preferences.encode())
          .devices
          .single
          .bleBondLost,
      isTrue,
    );
    await tester.pump(const Duration(seconds: 70));
    expect(rig.reconnects, 1);
    expect(rig.addresses, isEmpty);
    await _tap(tester, '重新配对');
    expect(find.textContaining('SW1'), findsOneWidget);
    expect(find.text('玄晖 9988'), findsNothing);
    await _tap(tester, '取消');
    expect(c.current!.bleBondLost, isTrue);
    rig
      ..nearby = const [BlePeer('new', '新名称 ABCD')]
      ..bleMac = _sameSuffix
      ..open = true;
    await _tap(tester, '重新配对');
    expect(rig.requests, isEmpty);
    await _tap(tester, '新名称 ABCD');
    expect(find.textContaining('设备标识不匹配'), findsWidgets);
    expect(c.preferences.devices.single.address, 'ble:peripheral');
    expect(rig.reports, isEmpty);
    await _tap(tester, '取消');
    rig
      ..bleMac = _mac
      ..open = true;
    await _tap(tester, '重新配对');
    await _tap(tester, '新名称 ABCD');
    expect(c.linkLabel, 'BLE 已连接');
    expect(c.visibleLamps.single.address, 'ble:new');
    expect(c.preferences.devices.single.blePeerId, _local);
    expect(c.preferences.devices.single.bleBondLost, isFalse);
    expect(rig.addresses, isEmpty);
    expect(rig.reports, hasLength(1));
  }, variant: _macOS);

  testWidgets('选择重配设备时自动重连暂停，取消后继续重试', (tester) async {
    final rig = _Rig()..reconnectError = const LampException('超时');
    final c = await rig.show(tester, ble: true, overview: true);
    await _tap(tester, '重新配对');
    rig.reconnectError = null;
    c.onNetworkChanged();
    await tester.pump(const Duration(seconds: 10));
    expect(rig.reconnects, 1);
    expect(c.connected, isFalse);
    await _tap(tester, '取消');
    await tester.pump(const Duration(seconds: 3));
    expect(c.linkLabel, 'BLE 已连接');
    expect(rig.requests, isEmpty);
  }, variant: _macOS);

  testWidgets('蓝牙暂时离线保留记录，自动恢复已有配对', (tester) async {
    final rig = _Rig()..reconnectError = const LampException('超时');
    final c = await rig.show(tester, ble: true, overview: true);
    expect(c.current!.bleBondLost, isFalse);
    expect(c.visibleLamps.single.address, 'ble:peripheral');
    rig.reconnectError = null;
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    expect(c.linkLabel, 'BLE 已连接');
    expect(rig.requests, isEmpty);
  }, variant: _macOS);

  testWidgets('灯具零绑定但本机有旧记录，复用已开启的配对窗口并重新保存蓝牙', (tester) async {
    final rig = _Rig()..open = true;
    final c = await rig.show(tester, ble: false, extra: [old]);
    expect(find.text('0 / 5'), findsOneWidget);
    expect(find.text('暂无已配对设备。'), findsOneWidget);
    expect(find.text('本机已配对'), findsNothing);
    expect(find.text('快速配对蓝牙'), findsOneWidget);
    expect(rig.saves.last.devices.single.address, _host);
    expect((await rig.store.read('mac:$_mac'))?.token, 'current');
    await _tap(tester, '快速配对蓝牙');
    expect(rig.windows, isEmpty);
    expect(rig.requests, [_peer.id]);
    expect(c.preferences.devices.map((d) => d.address), [
      _host,
      'ble:peripheral',
    ]);
    expect(find.text('本机已配对'), findsOneWidget);
    _expectBoth(c);
  }, variant: _macOS);

  for (final clear in [false, true]) {
    testWidgets('${clear ? '解除全部' : '删除最后一台设备'}后恢复快速配对，保留同尾号其他灯的连接', (
      tester,
    ) async {
      const other = SavedLamp('书桌灯', 'ble:other', deviceId: _sameSuffix);
      final rig = _Rig()..bonded = true;
      final c = await rig.show(tester, ble: false, extra: [old, other]);
      expect(find.text('本机已配对'), findsOneWidget);
      expect(find.text('快速配对蓝牙'), findsNothing);
      await _tap(tester, clear ? '解除全部配对' : '删除设备');
      await _tap(tester, clear ? '解除全部' : '确认删除');
      expect(find.text('本机已配对'), findsNothing);
      expect(find.text('快速配对蓝牙'), findsOneWidget);
      expect(c.linkLabel, 'LAN 已连接');
      expect(c.routesFor(c.current!).single.address, _host);
      expect(rig.saves.last.devices.map((d) => d.address), [
        _host,
        other.address,
      ]);
      expect(rig.requests, isEmpty);
    }, variant: _macOS);
  }

  testWidgets('蓝牙未就绪、绑定记录不完整或正在加密时保留记录，确认空列表后才清理', (tester) async {
    final rig = _Rig()..available = false;
    final c = await rig.show(
      tester,
      ble: false,
      extra: [old],
      mode: LinkMode.lan,
    );
    expect(c.preferences.devices, hasLength(2));
    expect(find.text('本机已配对'), findsNothing);
    rig
      ..available = true
      ..incomplete = true;
    await _tap(tester, '刷新');
    expect(c.preferences.devices, hasLength(2));
    expect(find.text('本机已配对'), findsNothing);
    rig
      ..incomplete = false
      ..securing = true;
    await _tap(tester, '刷新');
    expect(c.preferences.devices, hasLength(2));
    rig.securing = false;
    await _tap(tester, '刷新');
    expect(c.preferences.devices.single.address, _host);
    expect(find.text('快速配对蓝牙'), findsOneWidget);
  }, variant: _macOS);

  testWidgets('仅 LAN 模式先征求切换许可，灯亮时需确认关灯后才启动本机配对', (tester) async {
    final rig = _Rig()..on = true;
    final c = await rig.show(tester, ble: false, mode: LinkMode.lan);
    await _tap(tester, '快速配对蓝牙');
    await _tap(tester, '取消');
    expect(c.preferences.mode, LinkMode.lan);
    await _tap(tester, '快速配对蓝牙');
    await _tap(tester, '切换并继续');
    expect(c.preferences.mode, LinkMode.automatic);
    expect(rig.on, isTrue);
    expect(rig.windows, isEmpty);
    await _tap(tester, '关灯并启动配对');
    expect(rig.on, isFalse);
    _expectBoth(c);
  }, variant: _macOS);

  testWidgets('仅 BLE 切换到自动再取消 LAN 登录，原蓝牙连接始终可用', (tester) async {
    final rig = _Rig();
    final c = await rig.show(tester, ble: true, mode: LinkMode.ble);
    await _tap(tester, '快速配对 LAN');
    expect(rig.addresses, isEmpty);
    await _tap(tester, '切换并继续');
    expect(c.preferences.mode, LinkMode.automatic);
    expect(find.text('设备登录'), findsOneWidget);
    await _tap(tester, '取消');
    expect(c.linkLabel, 'BLE 已连接');
    expect(rig.connected, isTrue);
    expect(c.preferences.devices, hasLength(1));
  }, variant: _macOS);

  testWidgets('扫描中取消配对，迟到的扫描结果不能发起连接', (tester) async {
    final rig = _Rig()..scanGate = Completer();
    final c = await rig.show(tester, ble: false);
    await tester.tap(find.text('快速配对蓝牙'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(rig.windows, [true]);
    await tester.tap(find.text('取消'));
    rig.scanGate!.complete();
    await tester.pumpAndSettle();
    expect(rig.requests, isEmpty);
    expect(rig.windows, [true, false]);
    expect(c.linkLabel, 'LAN 已连接');
  }, variant: _macOS);

  testWidgets('蓝牙页从 LAN 开窗并仅请求目标灯，SW2 确认后保留两种连接', (tester) async {
    final rig = _Rig()..approval = Completer<void>();
    final c = await rig.show(tester, ble: false);
    expect(rig.windows, isEmpty);
    await tester.tap(find.text('快速配对蓝牙'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();
    expect(rig.windows, [true]);
    expect(rig.requests, [_peer.id]);
    expect(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.textContaining('SW2'),
      ),
      findsOneWidget,
    );
    expect(c.preferences.devices.single.address, _host);
    expect(rig.reports, isEmpty);
    rig.approval!.complete();
    await tester.pumpAndSettle();
    expect(rig.reports.single?['name'], '办公电脑');
    _expectBoth(c);
  }, variant: _macOS);

  testWidgets('两个相同广播名时不发起蓝牙请求，取消后关闭本次开启的窗口', (tester) async {
    final rig = _Rig()..nearby = const [_peer, BlePeer('other', '玄晖 ABCD')];
    final c = await rig.show(tester, ble: false);
    await _tap(tester, '快速配对蓝牙');
    expect(rig.requests, isEmpty);
    expect(find.textContaining('同名蓝牙灯具'), findsOneWidget);
    await _tap(tester, '取消');
    expect(rig.windows, [true, false]);
    expect(rig.open, isFalse);
    expect(c.preferences.devices.single.address, _host);
    expect(c.linkLabel, 'LAN 已连接');
  }, variant: _macOS);

  testWidgets('使用已开启的配对窗口时，取消快捷配对不会关闭原窗口', (tester) async {
    final rig = _Rig()
      ..open = true
      ..nearby = const [];
    final c = await rig.show(tester, ble: false);
    await _tap(tester, '快速配对蓝牙');
    await _tap(tester, '取消');
    expect(rig.windows, isEmpty);
    expect(rig.open, isTrue);
    expect(rig.requests, isEmpty);
    expect(find.text('停止配对'), findsOneWidget);
    expect(c.preferences.devices.single.address, _host);
    expect(c.linkLabel, 'LAN 已连接');
  }, variant: _macOS);

  testWidgets('广播名和尾号相同但完整 MAC 不同，拒绝保存蓝牙和上报本机名称', (tester) async {
    final rig = _Rig()..bleMac = _sameSuffix;
    final c = await rig.show(tester, ble: false);
    await _tap(tester, '快速配对蓝牙');
    expect(rig.requests, [_peer.id]);
    expect(rig.reports, isEmpty);
    expect(rig.connected, isFalse);
    expect(c.preferences.devices.single.address, _host);
    expect(c.linkLabel, 'LAN 已连接');
  }, variant: _macOS);

  testWidgets('仅有蓝牙时从网络页登录 LAN，无需先登录蓝牙管理', (tester) async {
    final rig = _Rig();
    final c = await rig.show(tester, ble: true);
    expect(c.adminAvailable, isFalse);
    await _tap(tester, '快速配对 LAN');
    expect(rig.addresses.single, anyOf(_host, _ip));
    expect(find.text('设备登录'), findsOneWidget);
    expect(rig.logins, isEmpty);
    final password = find.descendant(
      of: find.byType(AlertDialog),
      matching: find.byType(TextField),
    );
    await tester.enterText(password, 'test-password');
    await _tap(tester, '登录并管理 →');
    expect(rig.logins, ['test-password']);
    expect(rig.connected, isFalse);
    _expectBoth(c);
  }, variant: _macOS);

  testWidgets('取消 LAN 登录后仅保留蓝牙连接', (tester) async {
    final rig = _Rig();
    final c = await rig.show(tester, ble: true);
    await _tap(tester, '快速配对 LAN');
    await _tap(tester, '取消');
    expect(rig.logins, isEmpty);
    expect(c.preferences.devices.single.address, 'ble:peripheral');
    expect(c.linkLabel, 'BLE 已连接');
    expect(find.text('快速配对 LAN'), findsOneWidget);
  }, variant: _macOS);

  testWidgets('快捷配对 LAN 核验完整 MAC 后才允许使用已保存的密码', (tester) async {
    final rig = _Rig()
      ..ipMac = _sameSuffix
      ..hostMac = _sameSuffix;
    await rig.store.write('mac:$_mac', const DeviceSecret(password: 'saved'));
    final c = await rig.show(tester, ble: true);
    expect(c.adminAvailable, isTrue);
    await _tap(tester, '快速配对 LAN');
    expect(rig.addresses, [_ip, _host]);
    expect(rig.logins, isEmpty);
    expect(find.text('设备登录'), findsNothing);
    expect(c.preferences.devices.single.address, 'ble:peripheral');
    expect(c.linkLabel, 'BLE 已连接');
    // The old IP is now occupied by another lamp. Only the matching
    // hostname resolution may receive the saved password.
    rig.hostMac = _mac;
    await _tap(tester, '快速配对 LAN');
    expect(rig.logins, ['saved']);
    expect(c.current!.address, _host);
    expect(find.text('设备登录'), findsNothing);
    _expectBoth(c);
  }, variant: _macOS);
}
