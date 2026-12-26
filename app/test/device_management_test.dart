import 'dart:async';
import 'dart:typed_data';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xuanhui_app/ble_link.dart';
import 'package:xuanhui_app/credential_store.dart';
import 'package:xuanhui_app/design.dart';
import 'package:xuanhui_app/lamp_connection.dart';
import 'package:xuanhui_app/lamp_controller.dart';
import 'package:xuanhui_app/management.dart';
import 'package:xuanhui_app/management_sections.dart';
import 'package:xuanhui_app/mobile.dart';

const _prefs = PanelPreferences(
  demo: false,
  mode: LinkMode.ble,
  devices: [SavedLamp('测试', 'ble:A')],
);
const _state = LampState(on: false, brightness: 45, version: 1);
const _password = 'test-only';
const _token = 'private-session';

class _Radio extends Fake implements BleLink, BleManagementLink {
  _Radio() {
    addTearDown(drops.close);
    addTearDown(values.close);
  }
  final drops = StreamController<void>.broadcast();
  final values = StreamController<LampState>.broadcast();
  final calls = <String>[];
  final flags = <String, dynamic>{
    'admin_set': false,
    'configured': false,
    'pair_mode': false,
    'pair_ap': false,
    'setup_allowed': false,
    'lan_enabled': true,
    'ble_enabled': true,
    'developer': false,
    'developer_pending': false,
  };
  Json power = {'full_mw': 0, 'idle_mw': 0, 'min_pct': 1, 'max_pct': 100};
  Json scanResult = {
    'networks': [
      {'ssid': 'Test_2.4G', 'rssi': -48, 'locked': true},
      {'ssid': 'Guest', 'rssi': -65, 'locked': false},
    ],
  };
  Json? setup;
  int inFlight = 0, peak = 0;
  bool expire = false;
  Completer<void>? gate;

  @override
  bool connected = false;
  @override
  bool get supportsManagement => true;
  @override
  Stream<LampState> get states => values.stream;
  @override
  Stream<void> get disconnected => drops.stream;
  @override
  Future<LampState> connect(
    String id, {
    void Function(BlePairingStep)? onPairing,
  }) async {
    connected = true;
    return _state;
  }

  @override
  Future<LampState> read() async => _state;
  @override
  Future<Uint8List> otaStatus() async => Uint8List(64)
    ..[0] = 1
    ..[3] = 0x10
    ..fillRange(28, 60, 0x21)
    ..[60] = 1
    ..[62] = flags['developer'] == true ? 3 : 2;
  @override
  Future<void> disconnect() async => connected = false;

  @override
  Future<Json> manage(String endpoint, {Json? body, String? token}) async {
    calls.add(endpoint);
    if (++inFlight > peak) peak = inFlight;
    try {
      await gate?.future;
      if (endpoint == 'status') {
        final loggedIn = token == _token && !expire;
        return {
          'authenticated': loggedIn,
          'admin_set': flags['admin_set'],
          'configured': flags['configured'],
          'signed_ota': true,
          'dev_board': false,
          if (loggedIn) ...{
            ...flags,
            'lamp_power': Json.of(power),
            'homekit': true,
            'ble': true,
            'ble_bonds': 1,
          },
        };
      }
      if (endpoint == 'manage' &&
          body?['admin'] == _password &&
          token == null) {
        flags['admin_set'] = true;
        return const {'admin_set': true};
      }
      if (endpoint == 'login' &&
          body?['password'] == _password &&
          token == null &&
          flags['admin_set'] == true) {
        return const {'token': _token};
      }
      if (expire || token != _token) {
        throw const LampException('管理会话已过期', status: 401);
      }
      switch (endpoint) {
        case 'scan':
          expect(body, isNull);
          return scanResult;
        case 'manage':
          if (body!.containsKey('developer')) {
            flags['developer_pending'] = body['developer'];
            if (body['developer'] == false) flags['developer'] = false;
          } else {
            flags.addAll(body);
          }
          return Json.of(flags);
        case 'setup':
          setup = body!;
          flags['configured'] = true;
          flags['lan_enabled'] = true;
          flags['pair_mode'] = false;
          flags['pair_ap'] = false;
          flags['ssid'] = body['ssid'];
          return {};
        case 'logout':
          return {};
        case 'lamp-power':
          return power = Json.of(body!);
        case 'light':
          return {
            'on': false,
            'brightness': 45,
            'cct_k': 3600,
            'version': 1,
            'output': {'active': false, 'en': false},
            'power': {...power, 'protocol': 'pd', 'reason': 'lamp_input_limit'},
          };
        case 'pd':
          return {'state': 'inferred', 'selected_mv': 15000};
        case 'homekit':
          return {'enabled': body?['enabled'] ?? true, 'paired': false};
        case 'maintenance':
          return {'password': 'recovery-only'};
        case 'ble':
          return {
            'name': '测试',
            'physical_pairing': true,
            'pair_mode': body == null,
            'pending': body == null,
            'remaining_s': body == null ? 180 : 0,
            'connections': 1,
            'bonds': 1,
          };
        default:
          throw StateError(endpoint);
      }
    } finally {
      inFlight--;
    }
  }
}

class _Lan extends LanLamp {
  _Lan(super.address);
  final changes = <Json>[];
  @override
  Future<Json> status() async => {
    'admin_set': true,
    'configured': true,
    'authenticated': authenticated,
    'developer': false,
    'ble_enabled': true,
    'lan_enabled': true,
  };
  @override
  Future<LampState> read() async => _state;
  @override
  Future<Json> manage(Json change) async {
    changes.add(change);
    return change;
  }
}

void main() {
  testWidgets('蓝牙管理员独立创建、登录及退出，只清管理信息，不持久化口令或令牌', (tester) async {
    final radio = _Radio();
    final store = MemoryCredentialStore();
    final c = LampController(_prefs, bleLink: radio, credentialStore: store)
      ..setVisible(true);
    await tester.pump();
    expect(c.connected, isTrue);
    expect(c.supportsManagement, isTrue);
    expect(c.adminAvailable, isFalse);
    expect(await c.loginBleManager('short'), isFalse);
    expect(radio.calls, ['status']);
    expect(await c.loginBleManager(_password), isTrue);
    expect(radio.calls, ['status', 'manage', 'login', 'status', 'light']);
    expect(c.adminAvailable, isTrue);
    expect(c.canToggle, isFalse);
    expect(await c.savePower(24000, 600, 5, 85), contains('已确认关闭'));
    expect(c.canToggle, isTrue);
    radio.values.add(const LampState(on: false, brightness: 51, version: 2));
    await tester.pump();
    expect(c.lamp?.min, 5);
    expect(c.lamp?.max, 85);
    expect(await c.refreshManagement(), isTrue);
    expect(c.brightness, 51);
    expect(c.current?.pd?['selected_mv'], 15000);
    expect(c.current?.supplySnapshot?.isPowerLimited, isTrue);
    expect(await c.loadHomeKit({'enabled': true}), isTrue);
    expect(c.current?.homeKit?['enabled'], isTrue);
    expect(await c.pairing({'pair': true}), isNull);
    expect(radio.calls, isNot(contains('ble')));
    expect((await c.pairing())?['pending'], isTrue);
    expect((await c.pairing({'pair': false}))?['pair_mode'], isFalse);
    expect(await c.pairing({'clear': true, 'confirm': true}), isNull);
    expect(radio.calls.where((e) => e == 'ble'), hasLength(2));
    expect(await c.changeManagement('ble_enabled', false), isFalse);
    expect(await c.logoutBleManager(), isTrue);
    expect(c.connected, isTrue);
    expect(c.adminAvailable, isFalse);
    expect(c.current?.pd, isNull);
    expect(c.current?.homeKit, isNull);
    expect(c.current?.powerConfig, isNull);
    expect(store.snapshot, isEmpty);
    expect(c.preferences.encode(), isNot(contains(_token)));
    expect(c.preferences.encode(), isNot(contains(_password)));
    c.dispose();
  });

  testWidgets('局域网开关、首次配网和换网沿用蓝牙已创建的管理员', (tester) async {
    final radio = _Radio();
    final store = MemoryCredentialStore();
    final c = LampController(_prefs, bleLink: radio, credentialStore: store)
      ..setVisible(true);
    await tester.pump();
    expect(await c.scanWifi(), isNull);
    expect(await c.loginBleManager(_password), isTrue);
    expect(await c.changeManagement('lan_enabled', false), isTrue);
    expect(c.canScanWifi, isFalse);
    expect(await c.scanWifi(), isNull);
    expect(radio.calls, isNot(contains('scan')));
    expect(await c.changeWifi('network', 'password', 'unused'), isNull);
    expect(radio.setup, isNull);
    expect(await c.changeManagement('lan_enabled', true), isTrue);
    expect(await c.scanWifi(), radio.scanResult['networks']);
    for (final name in ['first', 'second']) {
      final setup = c.changeWifi(name, 'password', 'unused');
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(await setup, contains(name));
      expect(radio.setup, {'ssid': name, 'wifi': 'password'});
      expect(c.current?.configured, isTrue);
    }
    await c.loadMaintenance();
    expect(c.current?.maintenance?['password'], 'recovery-only');
    radio.expire = true;
    expect(await c.loadHomeKit(), isFalse);
    expect(c.adminAvailable, isFalse);
    expect(c.connected, isTrue);
    expect(c.current?.maintenance, isNull);
    expect(store.snapshot, isEmpty);
    c.dispose();
  });

  testWidgets('蓝牙扫描仅按需执行，拒绝并发请求，结果异常或会话过期不自动重试', (tester) async {
    final radio = _Radio();
    final c = LampController(_prefs, bleLink: radio)..setVisible(true);
    await tester.pump();
    expect(await c.loginBleManager(_password), isTrue);
    radio.gate = Completer();
    final scan = c.scanWifi();
    await tester.pump();
    expect(c.canScanWifi, isFalse);
    expect(await c.scanWifi(), isNull);
    expect(await c.changeManagement('lan_enabled', false), isFalse);
    radio.gate!.complete();
    expect(await scan, radio.scanResult['networks']);
    expect(radio.peak, 1);
    radio.scanResult = {'networks': []};
    expect(await c.scanWifi(), isEmpty);
    radio.scanResult = {
      'networks': [
        {'ssid': 'broken', 'rssi': 'bad'},
      ],
    };
    expect(await c.scanWifi(), isNull);
    expect(c.error, contains('扫描结果无效'));
    radio.expire = true;
    expect(await c.scanWifi(), isNull);
    expect(c.adminAvailable, isFalse);
    expect(c.connected, isTrue);
    expect(radio.calls.where((e) => e == 'scan'), hasLength(4));
    c.dispose();
  });

  testWidgets('配对临时热点允许 LAN 停用时配网，窗口结束后阻止提交，成功后恢复局域网', (tester) async {
    final radio = _Radio();
    final c = LampController(_prefs, bleLink: radio)..setVisible(true);
    await tester.pump();
    expect(await c.loginBleManager(_password), isTrue);
    expect(await c.changeManagement('lan_enabled', false), isTrue);
    expect(c.canScanWifi, isFalse);
    radio.flags.addAll({'pair_mode': true, 'pair_ap': true});
    expect(await c.refreshManagement(), isTrue);
    expect(await c.scanWifi(), radio.scanResult['networks']);
    expect(await c.changeManagement('developer', true), isFalse);
    expect(c.error, contains('退出配对'));
    expect(await c.changeManagement('lan_enabled', true), isFalse);
    radio.flags.addAll({'pair_mode': false, 'pair_ap': false});
    expect(await c.changeWifi('network', 'password', ''), isNull);
    expect(radio.setup, isNull);
    expect(c.canScanWifi, isFalse);
    radio.flags.addAll({'pair_mode': true, 'pair_ap': true});
    expect(await c.refreshManagement(), isTrue);
    final setup = c.changeWifi('network', 'password', '');
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(await setup, contains('network'));
    expect(c.current!.status['lan_enabled'], isTrue);
    expect(c.current!.status['pair_mode'], isFalse);
    expect(radio.calls.where((e) => e == 'setup'), hasLength(1));
    c.dispose();
  });

  testWidgets('开发者模式等待设备确认，管理请求串行，重连后需重新登录', (tester) async {
    final radio = _Radio();
    final c = LampController(_prefs, bleLink: radio)..setVisible(true);
    await tester.pump();
    expect(await c.loginBleManager(_password), isTrue);
    radio.gate = Completer();
    final change = c.changeManagement('developer', true);
    await tester.pump();
    expect(c.busy, isTrue);
    expect(await c.refreshManagement(), isFalse);
    await c.refresh(details: true);
    radio.gate!.complete();
    await tester.pump();
    expect(await change, isTrue);
    expect(c.current?.status['developer_pending'], isTrue);
    expect(c.current?.status['developer'], isFalse);
    expect(c.allowBleBin, isFalse);
    radio.flags.addAll({'developer_pending': false, 'developer': true});
    await tester.pump(const Duration(seconds: 2));
    expect(c.current?.status['developer'], isTrue);
    expect(c.allowBleBin, isTrue);
    expect(await c.changeManagement('developer', false), isTrue);
    expect(c.current?.status['developer'], isFalse);
    expect(c.allowBleBin, isFalse);
    radio.connected = false;
    radio.drops.add(null);
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    expect(c.connected, isTrue);
    expect(c.adminAvailable, isFalse);
    expect(radio.peak, 1);
    expect(radio.calls.where((e) => e == 'login'), hasLength(1));
    c.dispose();
  });

  testWidgets('LAN 管理可以开关蓝牙，不能关掉当前 LAN 通道', (tester) async {
    final lan = _Lan('lamp.local')..restoreSession('session');
    final c = LampController(
      const PanelPreferences(demo: false, address: 'lamp.local'),
      createSession: (_) => lan,
    )..setVisible(true);
    await tester.pump();
    expect(c.supportsManagement, isTrue);
    expect(await c.changeManagement('lan_enabled', false), isFalse);
    expect(await c.changeManagement('ble_enabled', false), isTrue);
    expect(await c.changeManagement('ble_enabled', true), isTrue);
    expect(lan.changes, [
      {'ble_enabled': false},
      {'ble_enabled': true},
    ]);
    c.dispose();
  });

  for (final mobile in [true, false]) {
    testWidgets('蓝牙首次设密和按需扫描 Wi-Fi 可在${mobile ? '手机' : '桌面'}使用', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(
        mobile ? const Size(380, 1200) : const Size(1060, 870),
      );
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final radio = _Radio();
      final c = LampController(_prefs, bleLink: radio)..setVisible(true);
      await tester.pump();
      await tester.pumpWidget(
        MaterialApp(
          theme: const DeskTokens().theme(),
          home: mobile
              ? MobileConsole(c)
              : ManagementWindow(
                  controller: c,
                  onQuick: () {},
                  windowAction: (_) {},
                ),
        ),
      );
      await tester.pumpAndSettle();
      if (mobile) {
        await tester.tap(find.text('设备'));
        await tester.pumpAndSettle();
      }
      expect(find.byType(DeviceAccessCard), findsOneWidget);
      expect(find.text('设置设备管理密码'), findsOneWidget);
      await tester.enterText(find.byType(TextField).first, _password);
      await tester.enterText(find.byType(TextField).last, _password);
      await tester.ensureVisible(find.text('创建管理员并登录'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('创建管理员并登录'));
      await tester.pumpAndSettle();
      expect(c.adminAvailable, isTrue);
      expect(find.text('开发者模式'), findsOneWidget);
      expect(find.text('局域网管理'), findsOneWidget);
      expect(find.text('退出蓝牙管理'), findsOneWidget);
      final networkPage = find.text(mobile ? '网络设置' : '网络与维护');
      if (mobile) {
        await tester.dragUntilVisible(
          networkPage,
          find.byType(ListView),
          const Offset(0, -250),
        );
      } else {
        await tester.ensureVisible(networkPage);
      }
      await tester.pumpAndSettle();
      await tester.tap(networkPage);
      await tester.pumpAndSettle();
      final scan = find.text('扫描网络');
      await tester.ensureVisible(scan);
      await tester.pumpAndSettle();
      expect(radio.calls, isNot(contains('scan')));
      await tester.tap(scan);
      await tester.pumpAndSettle();
      expect(radio.calls.where((e) => e == 'scan'), hasLength(1));
      final ap = find.text('Test_2.4G');
      await tester.ensureVisible(ap);
      await tester.pumpAndSettle();
      await tester.tap(ap);
      await tester.pumpAndSettle();
      final ssid = find
          .descendant(
            of: find.byType(NetworkPage),
            matching: find.byType(TextField),
          )
          .first;
      expect(tester.widget<TextField>(ssid).controller!.text, 'Test_2.4G');
      await tester.enterText(ssid, 'hidden');
      expect(tester.widget<TextField>(ssid).controller!.text, 'hidden');
      expect(await c.changeManagement('lan_enabled', false), isTrue);
      await tester.pumpAndSettle();
      expect(scan, findsNothing);
      expect(find.text('局域网已停用'), findsOneWidget);
      expect(c.current!.configured, isFalse);
      expect(radio.calls, isNot(contains('maintenance')));
      final recovery = find.text('离线维护热点');
      await tester.ensureVisible(recovery);
      await tester.pumpAndSettle();
      await tester.tap(recovery);
      await tester.pumpAndSettle();
      expect(c.current!.maintenance?['password'], 'recovery-only');
      expect(find.text('离线维护热点（WPA2）'), findsOneWidget);
      expect(find.textContaining('仅在窗口内开放热点'), findsOneWidget);
      expect(find.textContaining('至少 10 秒'), findsOneWidget);
      expect(find.textContaining('主灯连续闪五次'), findsOneWidget);
      expect(find.textContaining('自动开启维护热点'), findsNothing);
      expect(find.textContaining('13 秒'), findsNothing);
      expect(tester.takeException(), isNull);
      if (!mobile) c.dispose();
    });
  }
}
