import 'dart:async';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xuanhui_app/ble_link.dart';
import 'package:xuanhui_app/ble_views.dart';
import 'package:xuanhui_app/design.dart';
import 'package:xuanhui_app/lamp_connection.dart';
import 'package:xuanhui_app/lamp_controller.dart';
import 'package:xuanhui_app/management_sections.dart';
import 'package:xuanhui_app/mobile.dart';
import 'package:xuanhui_app/native_panel.dart';

const _id = 'Aa:BB:03:04:05:06';
const _peer = BlePeer(_id, '玄晖蓝牙灯');
const _address = 'ble:$_id';
const _saved = PanelPreferences(
  demo: false,
  mode: LinkMode.ble,
  address: _address,
  devices: [SavedLamp('玄晖蓝牙灯', _address)],
);

class _Radio extends Fake implements BleLink {
  _Radio({this.dev = false}) {
    addTearDown(_states.close);
    addTearDown(_disconnected.close);
  }
  final bool dev;
  final _states = StreamController<LampState>.broadcast();
  final _disconnected = StreamController<void>.broadcast();
  final targets = <String>[];
  final writes = <Json>[];
  var state = const LampState(on: false, brightness: 32, cct: 3500, version: 1);
  var reads = 0;
  bool rejectConnect = false;
  bool rejectWrite = false;
  Completer<void>? button;
  Completer<void>? security;

  @override
  bool connected = false;
  @override
  Stream<LampState> get states => _states.stream;
  @override
  Stream<void> get disconnected => _disconnected.stream;
  @override
  Future<List<BlePeer>> scan() async => [_peer];

  @override
  Future<LampState> connect(
    String id, {
    void Function(BlePairingStep)? onPairing,
  }) async {
    targets.add(id);
    if (rejectConnect) throw const LampException('请开启配对窗口');
    if (button != null) {
      onPairing?.call(BlePairingStep.waiting);
      await button!.future;
      onPairing?.call(BlePairingStep.approved);
      await security?.future;
    }
    connected = true;
    return state;
  }

  @override
  Future<void> disconnect() async => connected = false;

  void drop() {
    connected = false;
    _disconnected.add(null);
  }

  @override
  Future<String?> firmwareVersion() async => dev ? '1.2.3-dev-no-pd' : '1.2.3';
  @override
  Future<Uint8List> otaStatus() async => Uint8List(64)
    ..[0] = 1
    ..[3] = 0x10
    ..fillRange(28, 60, 0xa5)
    ..[60] = 1
    ..[61] = dev ? 1 : 0;

  @override
  Future<LampState> read() async {
    reads++;
    return state;
  }

  @override
  Future<LampState> write({bool? on, int? brightness, int? cct}) async {
    writes.add({'on': ?on, 'brightness': ?brightness, 'cct': ?cct});
    if (rejectWrite) throw const LampException('蓝牙写入未确认');
    return state = LampState(
      on: on ?? state.on,
      brightness: brightness ?? state.brightness,
      cct: cct ?? state.cct,
      version: state.version! + 1,
    );
  }
}

class _Lan extends LanLamp {
  _Lan(super.address, this.pairingCalls, {this.delay});
  final List<Json?> pairingCalls;
  final Future<void>? delay;
  Json? pairingStatus;

  @override
  Future<Json> status() async {
    await delay;
    return {
      'configured': true,
      'authenticated': authenticated,
      'ble': true,
      'version': '1.2.3',
      'capacity': 1700 * 1024,
    };
  }

  @override
  Future<LampState> connect(String password) async {
    if (password != 'mock-admin') throw const LampException('密码错误');
    restoreSession('mock-session');
    return read();
  }

  @override
  Future<LampState> read() async => const LampState(on: true, brightness: 72);

  @override
  Future<Json> pairing([Json? change]) async {
    pairingCalls.add(change);
    return pairingStatus ??
        {
          'name': '玄晖',
          'connections': 1,
          'bonds': 1,
          'physical_pairing': true,
          'remaining_s': change == null ? 180 : 0,
          'pending': change == null,
          'pair_mode': change == null,
        };
  }
}

Future<void> _mount(WidgetTester tester, LampController controller) async {
  await tester.binding.setSurfaceSize(const Size(320, 568));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(
    MaterialApp(
      theme: const DeskTokens().mobileTheme(),
      home: MobileConsole(controller),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _tap(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('蓝牙版本变化但显示值未变时不重建控灯页', (tester) async {
    final radio = _Radio();
    final c = LampController(_saved, bleLink: radio);
    await _mount(tester, c);
    final original = tester.widget<Slider>(find.byType(Slider).first);
    radio._states.add(
      const LampState(on: false, brightness: 32, cct: 3500, version: 3),
    );
    await tester.pumpAndSettle();
    expect(c.lamp?.version, 3);
    expect(tester.widget<Slider>(find.byType(Slider).first), same(original));
    radio._states.add(
      const LampState(on: false, brightness: 81, cct: 3600, version: 4),
    );
    await tester.pumpAndSettle();
    expect(find.text('81%'), findsOneWidget);
    expect(find.text('3600 K'), findsOneWidget);
  });

  testWidgets('网络恢复可唤醒重连，用户在离线时可以暂停', (tester) async {
    final radio = _Radio();
    final c = LampController(_saved, bleLink: radio);
    await _mount(tester, c);
    Future<void> notify() async {
      await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        desktopChannel.name,
        const StandardMethodCodec().encodeMethodCall(
          const MethodCall('networkChanged'),
        ),
        (_) {},
      );
      await tester.pumpAndSettle();
    }

    radio.drop();
    await tester.pumpAndSettle();
    await notify();
    expect(c.connected, isTrue);
    expect(radio.targets, hasLength(2));
    await _tap(tester, find.text('设备'));
    await _tap(tester, find.text('设备概览'));
    radio.drop();
    await tester.pumpAndSettle();
    await _tap(tester, find.text('暂停自动重连'));
    await notify();
    await tester.pump(const Duration(minutes: 2));
    expect(c.autoReconnectPaused, isTrue);
    expect(radio.targets, hasLength(2));
    await _tap(tester, find.text('重新连接'));
    expect(c.connected, isTrue);
    expect(radio.targets, hasLength(3));
  });

  testWidgets('小屏蓝牙关灯禁用滑杆和色温按钮，开灯可调并跟随另一客户端关灯', (tester) async {
    final radio = _Radio();
    PanelPreferences? saved;
    final c = LampController(
      const PanelPreferences(demo: false),
      bleLink: radio,
      savePreferences: (p) async => saved = p,
    );
    await _mount(tester, c);
    expect(find.text('添加局域网灯具'), findsOneWidget);
    await _tap(tester, find.text('扫描蓝牙灯具'));
    await _tap(tester, find.text(_peer.name));
    expect(saved?.address, _address);
    expect(saved?.devices.single.address, _address);
    expect(radio.targets, [_peer.id]);
    expect(c.adminAvailable, isFalse);
    expect(find.text('32%'), findsOneWidget);
    void checkDisabled() {
      final controls = tester.widgetList<Slider>(find.byType(Slider));
      expect(controls, hasLength(2));
      for (final control in controls) {
        expect(control.onChanged, isNull);
        expect(control.onChangeEnd, isNull);
      }
      for (final label in ['暖光', '自然光', '冷光']) {
        final button = find.widgetWithText(TextButton, label);
        expect(tester.widget<TextButton>(button).onPressed, isNull);
      }
    }

    checkDisabled();
    expect(radio.writes, isEmpty);
    await _tap(tester, find.byTooltip('开灯'));
    final slider = tester.widget<Slider>(find.byType(Slider).first);
    slider.onChanged!(45);
    slider.onChanged!(63);
    slider.onChangeEnd!(63);
    await tester.pumpAndSettle();
    await _tap(tester, find.text('自然光'));
    expect(radio.writes, [
      {'on': true},
      {'brightness': 63},
      {'cct': 4000},
    ]);
    expect(find.byTooltip('关灯'), findsOneWidget);
    final stale = radio.state;
    radio.state = const LampState(
      on: false,
      brightness: 83,
      cct: 4200,
      version: 5,
    );
    radio._states.add(radio.state);
    radio._states.add(stale);
    await tester.pumpAndSettle();
    expect(find.text('83%'), findsOneWidget);
    expect(find.text('4200 K'), findsOneWidget);
    expect(find.byTooltip('开灯'), findsOneWidget);
    checkDisabled();
    expect(radio.writes, hasLength(3));
  });

  testWidgets('仅 BLE 冷启动、断线重连、签名升级入口及移除', (tester) async {
    final radio = _Radio(dev: true);
    final c = LampController(
      PanelPreferences.decode(_saved.encode()),
      bleLink: radio,
    );
    await _mount(tester, c);
    expect(c.connected, isTrue);
    expect(c.bleStatus?.dev, isTrue);
    expect(c.canToggle, isFalse);
    expect(c.canAdjust, isFalse);
    final sliders = tester.stateList(find.byType(Slider)).toList();
    expect(sliders, hasLength(2));
    radio.drop();
    await tester.pumpAndSettle();
    expect(c.connected, isFalse);
    expect(tester.widget<Slider>(find.byType(Slider).first).onChanged, isNull);
    await _tap(tester, find.text('重新连接'));
    expect(radio.targets, [_peer.id, _peer.id]);
    expect(tester.stateList(find.byType(Slider)), orderedEquals(sliders));
    await _tap(tester, find.text('升级'));
    expect(find.byType(FirmwarePage), findsOneWidget);
    expect(find.textContaining('.xhota'), findsWidgets);
    expect(find.text('分区信息与固件选择'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await _tap(tester, find.byTooltip('管理灯具'));
    await _tap(tester, find.text('设备概览'));
    expect(find.byType(DeviceLoginCard), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('添加局域网灯具'), findsNothing);
    expect(find.byType(PairingCard), findsNothing);
    await _tap(tester, find.byTooltip('移除连接'));
    await _tap(tester, find.text('取消'));
    expect(c.connected, isTrue);
    await _tap(tester, find.byTooltip('移除连接'));
    await _tap(tester, find.text('移除'));
    expect(c.preferences.devices, isEmpty);
    expect(c.current, isNull);
    expect(radio.connected, isFalse);
  });

  testWidgets('蓝牙首次连接失败时不保存，允许在同一弹窗重试', (tester) async {
    final radio = _Radio()..rejectConnect = true;
    final c = LampController(
      const PanelPreferences(demo: false, mode: LinkMode.ble),
      bleLink: radio,
    );
    await _mount(tester, c);
    await _tap(tester, find.text('扫描蓝牙灯具'));
    await _tap(tester, find.text(_peer.name));
    expect(find.text('请开启配对窗口'), findsOneWidget);
    expect(c.preferences.devices, isEmpty);
    expect(c.current, isNull);
    radio.rejectConnect = false;
    await _tap(tester, find.text(_peer.name));
    expect(c.connected, isTrue);
    expect(c.preferences.devices.single.address, _address);
    expect(c.error, isNull);
  });

  testWidgets('蓝牙添加仅在点击灯具后发起，显示 SW2 提示，取消时不保存迟到结果', (tester) async {
    final radio = _Radio()..button = Completer();
    final c = LampController(
      const PanelPreferences(demo: false, mode: LinkMode.ble),
      bleLink: radio,
    );
    await _mount(tester, c);
    await _tap(tester, find.text('扫描蓝牙灯具'));
    expect(radio.targets, isEmpty);
    expect(find.textContaining('3 分钟配对窗口'), findsWidgets);
    expect(find.textContaining('SW2 中键'), findsNothing);
    await tester.tap(find.text(_peer.name));
    await tester.pump();
    expect(find.textContaining('SW2 中键'), findsOneWidget);
    expect(find.textContaining('Type-C'), findsOneWidget);
    expect(c.devices, isEmpty);
    await tester.tap(find.text('取消'));
    await tester.pump();
    radio.button!.complete();
    await tester.pumpAndSettle();
    expect(radio.targets, [_id]);
    expect(radio.connected, isFalse);
    expect(c.preferences.devices, isEmpty);
    expect(c.current, isNull);
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets('按键同意后继续等待系统加密，首次成功后才保存记录', (tester) async {
    final radio = _Radio()
      ..button = Completer()
      ..security = Completer();
    final c = LampController(
      const PanelPreferences(demo: false, mode: LinkMode.ble),
      bleLink: radio,
    );
    await _mount(tester, c);
    await _tap(tester, find.text('扫描蓝牙灯具'));
    await tester.tap(find.text(_peer.name));
    await tester.pump();
    radio.button!.complete();
    await tester.pump();
    expect(find.textContaining('正在建立加密连接'), findsOneWidget);
    expect(find.textContaining('若系统弹窗请及时点「配对」'), findsOneWidget);
    expect(c.preferences.devices, isEmpty);
    radio.security!.complete();
    await tester.pumpAndSettle();
    expect(c.preferences.devices.single.address, _address);
    expect(c.connected, isTrue);
  });

  testWidgets('蓝牙写入未确认时回读且不重发，下一次用户操作可继续', (tester) async {
    final radio = _Radio()
      ..state = const LampState(on: true, brightness: 32, cct: 3500, version: 1)
      ..rejectWrite = true;
    final c = LampController(_saved, bleLink: radio);
    await _mount(tester, c);
    await _tap(tester, find.text('冷光'));
    expect(radio.reads, 1);
    expect(c.cct, 3500);
    expect(find.text('蓝牙写入未确认'), findsOneWidget);
    radio.rejectWrite = false;
    await _tap(tester, find.text('暖光'));
    expect(radio.writes, [
      {'cct': 5000},
      {'cct': 2700},
    ]);
    expect(c.cct, 2700);
    expect(c.error, isNull);
  });

  testWidgets('放大字号下手动断开，应用恢复前台后仍等待用户重连', (tester) async {
    final display = tester.binding.platformDispatcher;
    display.textScaleFactorTestValue = 2;
    addTearDown(display.clearTextScaleFactorTestValue);
    final radio = _Radio();
    final c = LampController(_saved, bleLink: radio);
    await _mount(tester, c);
    await _tap(tester, find.text('设备'));
    await _tap(tester, find.text('设备概览'));
    await _tap(tester, find.text('断开蓝牙'));
    expect(radio.connected, isFalse);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(radio.targets, [_peer.id]);
    expect(c.connected, isFalse);
    await _tap(tester, find.text('重新连接'));
    expect(radio.connected, isTrue);
    expect(radio.targets, [_peer.id, _peer.id]);
  });

  testWidgets('手动输入 LAN 地址后按返回，迟到的身份响应不应再打开登录页', (tester) async {
    final gate = Completer<void>();
    final c = LampController(
      const PanelPreferences(demo: false),
      discoverLan: () async => [],
      createSession: (address) => _Lan(address, [], delay: gate.future),
    );
    await _mount(tester, c);
    await _tap(tester, find.text('添加局域网灯具'));
    await tester.enterText(find.byType(TextField), '192.0.2.7');
    await _tap(tester, find.text('连接'));
    expect(c.busy, isTrue);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    gate.complete();
    await tester.pumpAndSettle();
    expect(c.busy, isFalse);
    expect(c.devices, isEmpty);
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets('小屏配对指引区分满员旧固件、可自动让位和绑定已满', (tester) async {
    final c = LampController(
      const PanelPreferences(demo: false, mode: LinkMode.lan),
      createSession: (address) => _Lan(address, []),
    );
    final device = (await c.identify('192.0.2.1'))!;
    expect(await c.activate(device, password: 'mock-admin'), isTrue);
    final info = <String, dynamic>{
      'name': '玄晖',
      'connections': 2,
      'bonds': 2,
      'physical_pairing': true,
    };
    (device.session! as _Lan).pairingStatus = info;
    await _mount(tester, c);
    await _tap(tester, find.text('设备'));
    await _tap(tester, find.text('蓝牙'));
    expect(find.textContaining('请先断开其中一台'), findsOneWidget);
    expect(find.textContaining('临时预留'), findsNothing);

    final refresh = find.descendant(
      of: find.byType(PairingCard),
      matching: find.text('刷新'),
    );
    info['pairing_slot'] = true;
    await _tap(tester, refresh);
    expect(find.textContaining('请先断开其中一台'), findsNothing);
    expect(find.textContaining('断开较早连接的一台'), findsOneWidget);
    expect(find.textContaining('退出后恢复双连接'), findsOneWidget);

    info['bonds'] = 5;
    await _tap(tester, refresh);
    expect(find.textContaining('已绑定 5 台设备'), findsOneWidget);
    expect(find.textContaining('临时预留'), findsNothing);
    expect(find.text(blePairingWindowHint), findsNothing);
    expect(find.textContaining('远离 Type-C'), findsNothing);
    info['local_bond_clear'] = true;
    await _tap(tester, refresh);
    expect(find.textContaining('远离 Type-C'), findsOneWidget);
    info['bonds'] = 0;
    info['incomplete_bonds'] = true;
    await _tap(tester, refresh);
    expect(find.textContaining('蓝牙绑定记录不完整'), findsOneWidget);
    expect(find.text('解除全部配对'), findsOneWidget);
    info['incomplete_bonds'] = false;
    info['securing'] = true;
    await _tap(tester, refresh);
    expect(find.textContaining('正在完成加密绑定'), findsOneWidget);
    expect(find.text('配对窗口已关闭'), findsNothing);
    info['securing'] = false;
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    expect(find.text('配对窗口已关闭'), findsOneWidget);
  });

  testWidgets('小屏 LAN 发现登录、查看及停止蓝牙配对、确认后才能清除配对', (tester) async {
    final calls = <Json?>[];
    final c = LampController(
      const PanelPreferences(demo: false, mode: LinkMode.lan),
      discoverLan: () async => [const SavedLamp('玄晖局域网灯', '192.0.2.1')],
      createSession: (address) => _Lan(address, calls),
    );
    await _mount(tester, c);
    expect(find.text('扫描蓝牙灯具'), findsNothing);
    await _tap(tester, find.text('添加局域网灯具'));
    await _tap(tester, find.text('玄晖局域网灯'));
    await _tap(tester, find.text('连接'));
    await tester.enterText(find.byType(TextField), 'wrong-admin');
    await _tap(tester, find.text('登录并管理'));
    expect(find.text('登录失败'), findsOneWidget);
    expect(c.devices, isEmpty);
    await tester.enterText(find.byType(TextField), 'mock-admin');
    await _tap(tester, find.text('登录并管理'));
    expect(c.adminAvailable, isTrue);
    expect(find.text('72%'), findsOneWidget);
    await _tap(tester, find.text('设备'));
    expect(find.text('允许配对'), findsNothing);
    expect(await c.pairing({'pair': true}), isNull);
    expect(await c.pairing({'clear': true}), isNull);
    expect(calls, isEmpty);
    await _tap(tester, find.text('蓝牙'));
    expect(find.textContaining('等待灯具确认'), findsOneWidget);
    expect(find.textContaining('180 秒'), findsOneWidget);
    expect(c.preferences.encode(), isNot(contains('mock-admin')));
    await _tap(tester, find.text('停止配对'));
    expect(find.text('配对窗口已关闭'), findsOneWidget);
    await _tap(tester, find.text('解除全部配对'));
    await _tap(tester, find.text('取消'));
    expect(calls, hasLength(2));
    await _tap(tester, find.text('解除全部配对'));
    await _tap(tester, find.text('解除全部'));
    expect(calls, [
      null,
      {'pair': false},
      {'clear': true, 'confirm': true},
    ]);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await _tap(tester, find.text('升级'));
    expect(find.byType(FirmwarePage), findsOneWidget);
    expect(find.text('分区信息与固件选择'), findsOneWidget);
  });
}
