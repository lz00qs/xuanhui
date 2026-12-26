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
const _mac = 'ac123456abcd';
const _otherMac = 'ac123457abcd';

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
    'device_id': _mac,
    'device_name': '书桌灯',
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
  bool remotePairing = false;
  final reports = <Json?>[];
  bool failReport = false;
  String note = '';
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
          'device_id': flags['device_id'],
          'admin_set': flags['admin_set'],
          'configured': flags['configured'],
          for (final key in ['version', 'slot', 'ssid', 'ip'])
            if (flags.containsKey(key)) key: flags[key],
          'signed_ota': true,
          'dev_board': false,
          if (flags['ble_client_name'] == true) 'ble_client_name': true,
          if (loggedIn) ...{
            ...flags,
            'lamp_power': Json.of(power),
            'homekit': true,
            'ble': true,
            'ble_bonds': 1,
          },
        };
      }
      if (endpoint == 'client-name') {
        reports.add(body);
        expect(token, isNull);
        if (failReport) throw const LampException('无法写入客户端名称');
        return {'saved': true};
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
          if (body?['device_name'] case final String name) {
            expect(body!.keys, ['device_name']);
            flags['device_name'] = name;
            if (flags['name_sync'] == true) {
              flags['instance_name'] = flags['ble_name'] = '$name ABCD';
            }
            return {...flags, 'authenticated': true, 'ble': true};
          }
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
          if (remotePairing) {
            if (body?['note'] case final String value) note = value;
            return {
              'remote_pairing': true,
              'peer_labels': true,
              'available': true,
              'pair_mode': body?['pair'] == true,
              'pair_ap': false,
              'bonds': 1,
              'devices': [
                {
                  'id': '1-112233445566',
                  'connected': true,
                  'name': '手提电脑',
                  'note': note,
                },
              ],
            };
          }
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
  String? name;
  bool rejectName = false;
  @override
  Future<Json> status() async => {
    'admin_set': true,
    'configured': true,
    'authenticated': authenticated,
    if (name != null) 'device_id': _mac,
    if (name != null && authenticated) 'device_name': name,
    'ble': true,
    'developer': false,
    'ble_enabled': true,
    'lan_enabled': true,
  };
  @override
  Future<LampState> read() async => _state;
  @override
  Future<Json> manage(Json change) async {
    changes.add(change);
    if (change['device_name'] case final String next) {
      if (!rejectName) name = next;
      return status();
    }
    return change;
  }
}

class _BluetoothLamp extends _Lan {
  _BluetoothLamp() : super('lamp.local') {
    name = '玄晖';
    restoreSession('session');
  }

  final requests = <Json?>[];
  final clients = {'0-112233445566': true, '1-112233445566': false};
  final notes = <String, String>{};
  final names = <String, String>{};
  bool labels = true;
  bool ignoreNote = false;
  bool modern = true;
  bool active = false;
  bool pending = false;
  bool on = false;
  bool fail = false;
  bool lanEnabled = true;
  int powerWrites = 0;
  @override
  Future<Json> status() async => {
    ...await super.status(),
    'lan_enabled': lanEnabled,
    'pair_mode': active,
  };
  @override
  Future<LampState> read() async => _state.change(on: on);
  @override
  Future<LampState> write({bool? on, int? brightness, int? cct}) async {
    powerWrites++;
    this.on = on!;
    return read();
  }

  @override
  Future<Json> pairing([Json? change]) async {
    requests.add(change);
    if (fail) throw const LampException('未确认配对操作结果');
    if (change?['pair'] case final bool start) active = start;
    if (change?['remove'] case final String id) clients.remove(id);
    if (change?['clear'] == true) clients.clear();
    if (!ignoreNote && change?['note'] is String) {
      notes[change!['id']] = change['note'];
    }
    return {
      'name': 'XuanHui-445566',
      'physical_pairing': true,
      'ble_enabled': true,
      'available': true,
      'pair_mode': active,
      'pair_ap': false,
      'pending': active && pending,
      'remaining_s': active ? 180 : 0,
      'connections': clients.values.where((online) => online).length,
      'bonds': clients.length,
      if (modern) ...{
        'remote_pairing': true,
        if (labels) 'peer_labels': true,
        'devices': [
          for (final entry in clients.entries)
            {
              'id': entry.key,
              'connected': entry.value,
              if (labels) 'name': names[entry.key] ?? '',
              if (labels) 'note': notes[entry.key] ?? '',
            },
        ],
      },
    };
  }
}

class _NamedLamp extends _BluetoothLamp {
  _NamedLamp({this.syncsNames = true});
  final bool syncsNames;
  final homeKitRequests = <Json?>[];
  static const longName = '书房靠窗的阅读台灯';
  String get broadcast => '${name == longName ? '书房靠窗的阅读台' : name} ABCD';

  @override
  Future<Json> status() async => {
    ...await super.status(),
    'homekit': true,
    if (syncsNames) ...{
      'name_sync': true,
      'instance_name': '$name ABCD',
      'ble_name': broadcast,
    },
  };

  @override
  Future<Json> homeKit([Json? change]) async {
    homeKitRequests.add(change);
    return {
      'name': syncsNames ? '$name ABCD' : '玄晖',
      'instance': syncsNames ? '$name ABCD' : '玄晖 abcd',
      'language': 'zh',
      'enabled': true,
      'online': true,
      'paired': true,
    };
  }

  @override
  Future<Json> pairing([Json? change]) async => {
    ...await super.pairing(change),
    if (syncsNames) 'name': broadcast,
  };
}

Future<LampController> _openBluetooth(
  WidgetTester tester,
  _BluetoothLamp lamp,
) async {
  await tester.binding.setSurfaceSize(const Size(960, 640));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  final c = LampController(
    const PanelPreferences(demo: false, address: 'lamp.local'),
    createSession: (_) => lamp,
  );
  addTearDown(c.dispose);
  await c.refresh(details: true);
  await tester.pumpWidget(
    MaterialApp(
      theme: const DeskTokens().theme(),
      home: ManagementWindow(
        controller: c,
        initialPage: DevicePage.settings,
        onQuick: () {},
        windowAction: (_) {},
      ),
    ),
  );
  await tester.pumpAndSettle();
  await _tap(tester, '蓝牙');
  return c;
}

Future<void> _tap(WidgetTester tester, String label) async {
  final button = find.text(label);
  await tester.ensureVisible(button);
  await tester.pumpAndSettle();
  await tester.tap(button);
  await tester.pumpAndSettle();
}

Rect _inputBounds(WidgetTester tester, Finder editor) {
  final box = InputDecorator.containerOf(tester.element(editor))!;
  return box.localToGlobal(Offset.zero) & box.size;
}

void _expectCaretInsets(WidgetTester tester, Finder editor) {
  final bounds = _inputBounds(tester, editor);
  final state = tester.state<EditableTextState>(editor);
  final editable = state.renderEditable;
  final caret = editable.getLocalRectForCaret(
    state.widget.controller.selection.extent,
  );
  final top = editable.localToGlobal(caret.topLeft).dy;
  expect(bounds.height, greaterThanOrEqualTo(34));
  expect(top, greaterThanOrEqualTo(bounds.top + 4));
  expect(top + caret.height, lessThanOrEqualTo(bounds.bottom - 4));
}

void main() {
  testWidgets('每次已核验的蓝牙连接自动上报一次系统名称，普通刷新不写入，失败不影响控灯', (tester) async {
    final radio = _Radio();
    radio.flags['ble_client_name'] = true;
    String? name = '书桌的 MacBook';
    final c = LampController(
      _prefs,
      bleLink: radio,
      clientName: () async => name,
    )..setVisible(true);
    addTearDown(c.dispose);
    await tester.pump();
    expect(c.connected, isTrue);
    expect(c.adminAvailable, isFalse);
    expect(radio.calls, ['status', 'client-name']);
    expect(radio.reports, [
      {'name': name},
    ]);
    expect(c.preferences.encode(), isNot(contains(name)));
    await c.refresh(details: true);
    expect(radio.reports, hasLength(1));
    await c.disconnectBle();
    name = '新名称';
    await c.reconnectBle();
    expect(radio.reports.last, {'name': name});
    expect(radio.reports, hasLength(2));
    await c.disconnectBle();
    name = null;
    await c.reconnectBle();
    expect(radio.reports, hasLength(2));
    await c.disconnectBle();
    name = '平板';
    radio.failReport = true;
    await c.reconnectBle();
    expect(radio.reports, hasLength(3));
    expect(c.connected, isTrue);
    expect(c.error, isNull);
    await c.disconnectBle();
    radio.flags['device_id'] = _otherMac;
    await c.reconnectBle();
    expect(c.connected, isFalse);
    expect(radio.reports, hasLength(3));
  });

  testWidgets('网络名称输入框聚焦和编辑时高度稳定，光标与边框保持间距', (tester) async {
    final c = LampController(const PanelPreferences());
    addTearDown(c.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: const DeskTokens().theme(),
        home: Scaffold(
          body: SingleChildScrollView(
            child: NetworkPage(c, onReconnect: () {}),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final ssid = find.byWidgetPredicate(
      (w) => w is TextField && w.decoration?.hintText == '输入或选择 2.4 GHz 网络',
    );
    final editor = find.descendant(
      of: ssid,
      matching: find.byType(EditableText),
    );
    final height = _inputBounds(tester, editor).height;
    await tester.tap(ssid);
    for (final value in ['', 'G', '书房_2.4G']) {
      await tester.enterText(ssid, value);
      await tester.pumpAndSettle();
      _expectCaretInsets(tester, editor);
      final bounds = _inputBounds(tester, editor);
      expect(bounds.height, closeTo(height, 1));
      expect(
        tester.getRect(find.text('SSID 区分大小写。')).top,
        greaterThan(bounds.bottom),
      );
    }
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('通过蓝牙也能查看当前网络，换网后可直接刷新连接状态', (tester) async {
    final radio = _Radio();
    radio.flags.addAll({'configured': true, 'admin_set': true, 'ssid': '原网络'});
    final c = LampController(_prefs, bleLink: radio)..setVisible(true);
    addTearDown(c.dispose);
    await tester.pump();
    expect(await c.loginBleManager(_password), isTrue);
    await tester.pumpWidget(
      MaterialApp(
        theme: const DeskTokens().theme(),
        home: ManagementWindow(
          controller: c,
          initialPage: DevicePage.settings,
          onQuick: () {},
          windowAction: (_) {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    await _tap(tester, '网络');
    expect(find.text('当前网络  原网络'), findsOneWidget);
    await tester.enterText(find.byType(TextField).first, '书房网络');
    await _tap(tester, '保存并连接 →');
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    expect(find.text('当前网络  书房网络'), findsOneWidget);
    final reads = radio.calls.where((e) => e == 'status').length;
    await _tap(tester, '刷新连接状态');
    expect(radio.calls.where((e) => e == 'status').length, greaterThan(reads));
    expect(radio.calls.where((e) => e == 'login'), hasLength(1));
    expect(radio.calls.where((e) => e == 'setup'), hasLength(1));
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('编辑设备备注时光标留在框内，说明和校验提示排在框下方', (tester) async {
    await _openBluetooth(tester, _BluetoothLamp());
    await tester.tap(find.text('备注').first);
    await tester.pumpAndSettle();
    final editor = find.byType(EditableText);
    final bounds = _inputBounds(tester, editor);
    _expectCaretInsets(tester, editor);
    final help = tester.getRect(find.textContaining('备注保存在灯具上'));
    expect(help.top, greaterThan(bounds.bottom));
    expect(help.left, closeTo(bounds.left, 1));
    await tester.enterText(find.byType(TextField), '灯' * 17);
    await tester.pumpAndSettle();
    final error = tester.getRect(find.textContaining('备注不能超过 48 字节'));
    final updated = _inputBounds(tester, editor);
    expect(updated.height, closeTo(bounds.height, 1));
    expect(error.top, greaterThanOrEqualTo(updated.bottom));
    expect(tester.takeException(), isNull);
    await _tap(tester, '取消');
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('备注独立于系统名称，MAC 位于下方，地址字节相同也按类型分别编辑', (tester) async {
    const first = '0-112233445566', second = '1-112233445566';
    final lamp = _BluetoothLamp()
      ..names.addAll({first: '同名手机', second: '同名手机'});
    final c = await _openBluetooth(tester, lamp);
    expect(find.text('同名手机'), findsNWidgets(2));
    Finder inRow(String id, String label) => find.descendant(
      of: find.byKey(ValueKey(id)),
      matching: find.text(label),
    );
    final title = tester.getRect(inRow(second, '同名手机'));
    final address = tester.getRect(inRow(second, '11:22:33:44:55:66'));
    expect(address.top, greaterThanOrEqualTo(title.bottom));
    expect(address.left, closeTo(title.left, 1));
    Future<void> edit(String value) async {
      await tester.tap(inRow(second, '备注'));
      await tester.pumpAndSettle();
      expect(find.text('编辑设备备注'), findsOneWidget);
      await tester.enterText(find.byType(TextField), value);
      await tester.pump();
    }

    await edit('灯' * 17);
    expect(find.textContaining('备注不能超过 48 字节'), findsOneWidget);
    await _tap(tester, '取消');
    expect(lamp.requests, [null]);
    await edit('  备用机 [2]  ');
    await _tap(tester, '保存备注');
    expect(lamp.requests.last, {'id': second, 'note': '备用机 [2]'});
    expect(inRow(first, '同名手机'), findsOneWidget);
    expect(inRow(second, '备用机 [2]'), findsOneWidget);
    expect(c.preferences.encode(), isNot(contains('备用机')));
    lamp.names[second] = '新手机名称';
    await _tap(tester, '刷新');
    expect(inRow(second, '备用机 [2]'), findsOneWidget);
    expect(c.current!.pairedClients[second]!.name, '新手机名称');
    await edit('');
    await _tap(tester, '保存备注');
    expect(lamp.requests.last, {'id': second, 'note': ''});
    expect(inRow(second, '新手机名称'), findsOneWidget);
    expect(inRow(first, '同名手机'), findsOneWidget);
    expect(
      lamp.requests.whereType<Json>().any(
        (v) => v.containsKey('clear') || v.containsKey('remove'),
      ),
      isFalse,
    );
  });

  testWidgets('读取不到系统名称可手动备注，保存失败保留草稿，未确认写入不覆盖旧值', (tester) async {
    final lamp = _BluetoothLamp()..ignoreNote = true;
    final c = await _openBluetooth(tester, lamp);
    expect(find.text('未知设备'), findsNWidgets(2));
    await tester.tap(find.text('备注').first);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '备用平板');
    await _tap(tester, '保存备注');
    expect(find.text('编辑设备备注'), findsOneWidget);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      '备用平板',
    );
    expect(c.current!.pairedClients.values.first.displayName, '未知设备');
    expect(c.error, contains('未确认备注'));
    lamp.ignoreNote = false;
    await _tap(tester, '保存备注');
    expect(find.text('编辑设备备注'), findsNothing);
    expect(find.text('备用平板'), findsOneWidget);
    expect(find.text('未知设备'), findsOneWidget);
  });

  testWidgets('仅有地址的旧固件可逐台删除，不提供备注写入', (tester) async {
    final lamp = _BluetoothLamp()..labels = false;
    final c = await _openBluetooth(tester, lamp);
    expect(find.text('未知设备'), findsNWidgets(2));
    expect(find.text('备注'), findsNothing);
    expect(find.text('删除设备'), findsNWidgets(2));
    expect(await c.pairing({'id': '0-112233445566', 'note': '电脑'}), isNull);
    expect(lamp.requests, [null]);
  });

  testWidgets('蓝牙管理员能启动和停止配对，不能通过蓝牙删除客户端', (tester) async {
    final radio = _Radio()..remotePairing = true;
    final c = LampController(
      _prefs,
      bleLink: radio,
      credentialStore: MemoryCredentialStore(),
    )..setVisible(true);
    addTearDown(c.dispose);
    await tester.pump();
    expect(await c.pairing(), isNull);
    expect(await c.loginBleManager(_password), isTrue);
    expect((await c.pairing())?['remote_pairing'], isTrue);
    expect((await c.pairing({'pair': true}))?['pair_mode'], isTrue);
    expect((await c.pairing({'pair': false}))?['pair_mode'], isFalse);
    expect(c.current!.pairedClients['1-112233445566']?.connected, isTrue);
    expect(
      await c.pairing({'id': '1-112233445566', 'note': '办公电脑'}),
      isNotNull,
    );
    expect(c.current!.pairedClients['1-112233445566']?.displayName, '办公电脑');
    expect(
      await c.pairing({'remove': '1-112233445566', 'confirm': true}),
      isNull,
    );
    expect(await c.pairing({'clear': true, 'confirm': true}), isNull);
    expect(radio.calls.where((e) => e == 'ble'), hasLength(4));
    expect(c.preferences.encode(), isNot(contains('112233445566')));
    expect(await c.logoutBleManager(), isTrue);
    expect(c.current!.pairedClients, isEmpty);
  });

  testWidgets('蓝牙页自动读取，亮灯时需确认关灯，启动后同步 SW2 状态并可停止', (tester) async {
    final lamp = _BluetoothLamp()..on = true;
    final c = await _openBluetooth(tester, lamp);
    expect(lamp.requests, [null]);
    expect(find.text('蓝牙连接'), findsOneWidget);
    expect(find.text('蓝牙配对'), findsOneWidget);
    expect(find.text('已配对设备'), findsOneWidget);
    expect(find.text('11:22:33:44:55:66'), findsNWidgets(2));
    expect(find.text('删除设备'), findsNWidgets(2));
    await _tap(tester, '启动配对');
    await _tap(tester, '取消');
    expect(lamp.powerWrites, 0);
    expect(lamp.requests, [null]);
    await _tap(tester, '启动配对');
    await _tap(tester, '关灯并启动配对');
    expect(lamp.powerWrites, 1);
    expect(c.lamp!.on, isFalse);
    expect(lamp.requests.last, {'pair': true});
    expect(c.current!.status['pair_ap'], isFalse);
    expect(find.textContaining('配对窗口已开启'), findsOneWidget);
    expect(find.text('停止配对'), findsOneWidget);
    expect(
      await c.pairing({'remove': '0-112233445566', 'confirm': true}),
      isNull,
    );
    lamp.pending = true;
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    expect(lamp.requests.last, isNull);
    expect(find.textContaining('等待灯具确认'), findsOneWidget);
    await _tap(tester, '停止配对');
    expect(lamp.requests.last, {'pair': false});
    expect(c.current!.status['pair_mode'], isFalse);
    expect(find.text('启动配对'), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
    expect(lamp.requests.whereType<Json>(), [
      {'pair': true},
      {'pair': false},
    ]);
  });

  testWidgets('单删须确认完整身份，只删除指定地址类型，异常时不重发且可手动刷新', (tester) async {
    final lamp = _BluetoothLamp();
    final c = await _openBluetooth(tester, lamp);
    final second = find.descendant(
      of: find.byKey(const ValueKey('1-112233445566')),
      matching: find.text('删除设备'),
    );
    await tester.tap(second);
    await tester.pumpAndSettle();
    expect(find.textContaining('11:22:33:44:55:66（随机地址）'), findsOneWidget);
    await _tap(tester, '取消');
    expect(lamp.requests, [null]);
    for (final invalid in [
      {'remove': '0-112233445566'},
      {'remove': '2-112233445566', 'confirm': true},
      {'remove': '1-112233445566', 'confirm': true, 'clear': true},
      {'clear': true, 'confirm': false},
    ]) {
      expect(await c.pairing(invalid), isNull);
    }
    expect(lamp.requests, [null]);
    await tester.pumpAndSettle();
    await tester.ensureVisible(second);
    await tester.tap(second);
    await tester.pumpAndSettle();
    await _tap(tester, '确认删除');
    expect(lamp.requests.last, {'remove': '1-112233445566', 'confirm': true});
    expect(c.current!.pairedClients.keys, ['0-112233445566']);
    expect(c.current!.pairedClients.values.single.connected, isTrue);
    expect(find.text('删除设备'), findsOneWidget);
    lamp.fail = true;
    await _tap(tester, '删除设备');
    await _tap(tester, '确认删除');
    expect(find.textContaining('未确认配对操作结果'), findsOneWidget);
    expect(lamp.requests.whereType<Json>(), hasLength(2));
    lamp.fail = false;
    await _tap(tester, '刷新');
    expect(find.text('删除设备'), findsOneWidget);
    await _tap(tester, '删除设备');
    await _tap(tester, '确认删除');
    expect(find.text('暂无已配对设备。'), findsOneWidget);
    expect(
      lamp.requests.whereType<Json>().any((v) => v.containsKey('clear')),
      isFalse,
    );
  });

  testWidgets('旧固件使用 SW1，无远程启动或按地址删除入口', (tester) async {
    final lamp = _BluetoothLamp()..modern = false;
    final c = await _openBluetooth(tester, lamp);
    expect(find.text('启动配对'), findsNothing);
    expect(find.text('删除设备'), findsNothing);
    expect(find.text('解除全部配对'), findsOneWidget);
    expect(find.textContaining('SW1'), findsOneWidget);
    expect(await c.pairing({'pair': true}), isNull);
    expect(lamp.requests, [null]);
  });

  testWidgets('LAN 停用时禁止单删和全部解除，离开页面停止轮询', (tester) async {
    final lamp = _BluetoothLamp()..lanEnabled = false;
    final c = await _openBluetooth(tester, lamp);
    expect(find.text('删除设备'), findsNothing);
    expect(find.text('解除全部配对'), findsNothing);
    expect(
      await c.pairing({'remove': '0-112233445566', 'confirm': true}),
      isNull,
    );
    expect(await c.pairing({'clear': true, 'confirm': true}), isNull);
    expect(lamp.requests, [null]);
    await _tap(tester, '启动配对');
    await _tap(tester, '通用');
    final count = lamp.requests.length;
    await tester.pump(const Duration(seconds: 5));
    expect(lamp.requests, hasLength(count));
  });

  test('设备名称限制按 UTF-8 字节计算，拒绝空白、控制字符和无效代理项', () {
    for (final invalid in [
      '',
      '　 ',
      '\u200b',
      '灯\u0000',
      'A\x7f',
      '\ud800',
      '灯\n名',
      '灯' * 17,
      '🌙' * 13,
    ]) {
      expect(deviceNameError(invalid), isNotNull);
    }
    for (final valid in ['灯' * 16, '🌙' * 12, 'A' * 48, '  玄晖  ']) {
      expect(deviceNameError(valid), isNull);
    }
  });

  testWidgets('蓝牙改名只同步完整 MAC 相同的记录，重新连接时拒绝同名异机', (tester) async {
    final radio = _Radio();
    radio.flags['name_sync'] = true;
    final c = LampController(
      const PanelPreferences(
        demo: false,
        mode: LinkMode.ble,
        address: 'ble:A',
        devices: [
          SavedLamp('书桌灯', 'ble:A'),
          SavedLamp('书桌灯', '10.0.0.1', deviceId: _mac),
          SavedLamp('书桌灯', '10.0.0.2', deviceId: _otherMac),
        ],
      ),
      bleLink: radio,
    )..setVisible(true);
    addTearDown(c.dispose);
    await tester.pump();
    expect(c.current!.deviceId, _mac);
    expect(await c.saveDeviceName('阅读灯'), isFalse);
    expect(await c.loginBleManager(_password), isTrue);
    for (final d in c.devices) {
      d.homeKit = const {'name': '书桌灯 ABCD', 'paired': true};
      d.pairingStatus = const {'name': '书桌灯 ABCD', 'bonds': 1};
    }
    expect(await c.saveDeviceName('  阅读灯  '), isTrue);
    expect(radio.flags['device_name'], '阅读灯');
    expect(c.devices.map((d) => d.name), ['阅读灯', '阅读灯', '书桌灯']);
    for (final d in c.devices) {
      final label = d.deviceId == _mac ? '阅读灯 ABCD' : '书桌灯 ABCD';
      expect(d.homeKit?['name'], label);
      expect(d.pairingStatus?['name'], label);
      expect(d.homeKit?['paired'], isTrue);
      expect(d.pairingStatus?['bonds'], 1);
    }
    final saved = PanelPreferences.decode(c.preferences.encode());
    expect(saved.devices.map((d) => d.name), ['阅读灯', '阅读灯', '书桌灯']);
    expect(saved.devices.map((d) => d.deviceId), [_mac, _mac, _otherMac]);
    expect(c.current!.address, 'ble:A');
    await c.disconnectBle();
    radio.flags['device_id'] = _otherMac;
    await c.reconnectBle();
    expect(c.error, contains('标识不匹配'));
    expect(c.connected, isFalse);
    expect(c.current!.deviceId, _mac);
    expect(c.current!.name, '阅读灯');
  });

  testWidgets('改名显示固件回读的广播名和完整实例名，保留蓝牙和 HomeKit 配对', (tester) async {
    final lamp = _NamedLamp()..on = true;
    final c = await _openBluetooth(tester, lamp);
    final device = c.current!;
    final peers = device.pairedClients.keys.toList();
    expect(peers, hasLength(2));
    await _tap(tester, '智能家居');
    expect(find.text('玄晖 ABCD'), findsOneWidget);
    expect(find.textContaining('切换为'), findsNothing);
    expect(find.textContaining('Apple「家庭」'), findsOneWidget);
    await _tap(tester, '通用');
    expect(find.text('玄晖 ABCD'), findsNWidgets(2));
    await tester.enterText(find.byType(TextField), _NamedLamp.longName);
    await tester.pump();
    await _tap(tester, '保存名称');
    expect(lamp.changes, [
      {'device_name': _NamedLamp.longName},
    ]);
    expect(find.text('书房靠窗的阅读台 ABCD'), findsOneWidget);
    expect(find.text('书房靠窗的阅读台灯 ABCD'), findsOneWidget);
    expect(device.pairingStatus?['name'], '书房靠窗的阅读台 ABCD');
    expect(device.pairedClients.keys, peers);
    expect(device.homeKit?['instance'], '书房靠窗的阅读台灯 ABCD');
    expect(device.homeKit?['paired'], isTrue);
    expect(device.deviceId, _mac);
    await _tap(tester, '智能家居');
    expect(find.text('书房靠窗的阅读台灯 ABCD'), findsOneWidget);
    expect(find.text('解除全部 HomeKit 配对'), findsOneWidget);
    await _tap(tester, '蓝牙');
    expect(find.textContaining('连接「书房靠窗的阅读台 ABCD」'), findsOneWidget);
    expect(lamp.homeKitRequests, [null]);
    expect(lamp.requests.whereType<Json>(), isEmpty);
    expect(lamp.powerWrites, 0);
    expect(lamp.on, isTrue);
    expect(c.connected, isTrue);
  });

  testWidgets('旧固件说明各名称独立并保留配件语言切换', (tester) async {
    final lamp = _NamedLamp(syncsNames: false);
    await _openBluetooth(tester, lamp);
    await _tap(tester, '通用');
    expect(find.textContaining('当前固件不会同步'), findsOneWidget);
    await _tap(tester, '智能家居');
    expect(find.text('切换为 XuanHui'), findsOneWidget);
    expect(find.textContaining('Apple「家庭」'), findsNothing);
  });

  testWidgets('桌面通用设置保留改名和访问，保存成功才更新标题和列表', (tester) async {
    await tester.binding.setSurfaceSize(const Size(960, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final lan = _Lan('lamp.local')
      ..name = '书桌灯'
      ..restoreSession('session');
    final c = LampController(
      const PanelPreferences(demo: false, address: 'lamp.local'),
      createSession: (_) => lan,
    );
    addTearDown(c.dispose);
    await c.refresh(details: true);
    await tester.pumpWidget(
      MaterialApp(
        theme: const DeskTokens().theme(),
        home: ManagementWindow(
          controller: c,
          onQuick: () {},
          windowAction: (_) {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('设备登录'), findsOneWidget);
    for (final title in ['通用', '功率与亮度', '智能家居', '固件更新', '设备访问与开发', '蓝牙配对']) {
      expect(find.text(title), findsNothing);
    }
    await tester.tap(find.text('设备设置'));
    await tester.pumpAndSettle();
    for (final title in [
      '通用',
      '网络',
      '功率与亮度',
      '智能家居',
      '固件更新',
      '设备名称',
      '设备访问与开发',
      '蓝牙',
    ]) {
      expect(find.text(title), findsOneWidget);
    }
    expect(find.text('蓝牙配对'), findsNothing);
    expect(find.text('蓝牙连接'), findsNothing);
    expect(find.textContaining('AC:12:34:56:AB:CD'), findsOneWidget);
    final input = find.byType(TextField);
    expect(tester.widget<TextField>(input).controller!.text, '书桌灯');
    final editor = find.descendant(
      of: input,
      matching: find.byType(EditableText),
    );
    double fieldHeight() =>
        InputDecorator.containerOf(tester.element(editor))!.size.height;
    final height = fieldHeight();
    expect(height, greaterThanOrEqualTo(34));
    await tester.enterText(input, '灯' * 17);
    await tester.pump();
    expect(find.textContaining('不能超过 48 字节'), findsOneWidget);
    expect(fieldHeight(), closeTo(height, 1));
    await tester.tap(find.text('保存名称'));
    expect(lan.changes, isEmpty);
    await tester.enterText(input, '  书房吊灯  ');
    await tester.pump();
    lan.rejectName = true;
    await tester.tap(find.text('保存名称'));
    await tester.pumpAndSettle();
    expect(c.current!.name, '书桌灯');
    expect(c.error, contains('未能确认'));
    lan.rejectName = false;
    await tester.tap(find.text('保存名称'));
    await tester.pumpAndSettle();
    expect(lan.changes.last, {'device_name': '书房吊灯'});
    expect(c.current!.name, '书房吊灯');
    expect(find.text('已保存'), findsOneWidget);
    expect(
      tester.widget<Text>(find.byKey(const ValueKey('management-title'))).data,
      '书房吊灯',
    );
    expect(c.preferences.devices.single.name, '书房吊灯');
    await tester.tap(find.text('设备概览'));
    await tester.pumpAndSettle();
    expect(find.text('书房吊灯'), findsNWidgets(3));
    expect(find.text('设备访问与开发'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('蓝牙创建管理员、登录及退出仅保存设备密码，蓝牙令牌不落盘', (tester) async {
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
    expect(store.snapshot, {
      'mac:$_mac': const DeviceSecret(password: _password).encode(),
    });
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
    expect(await c.loginBleManager(_password, remember: false), isTrue);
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

  testWidgets('开发者模式等待设备确认，管理请求串行，重连后自动恢复登录', (tester) async {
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
    expect(c.adminAvailable, isTrue);
    expect(radio.peak, 1);
    expect(radio.calls.where((e) => e == 'login'), hasLength(2));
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

  testWidgets('蓝牙使用统一概览和登录弹窗，登录后读取供电，退出仍可控灯', (tester) async {
    await tester.binding.setSurfaceSize(const Size(960, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final radio = _Radio();
    radio.flags.addAll({
      'admin_set': true,
      'configured': true,
      'ssid': 'Desk Wi-Fi',
      'ip': '192.0.2.17',
      'slot': 'ota_0',
      'version': '1.0.0',
    });
    radio.power.addAll({
      'full_mw': 24000,
      'requested_mv': 20000,
      'available_ma': 3000,
      'input_budget_mw': 54000,
    });
    final store = MemoryCredentialStore();
    final c = LampController(_prefs, bleLink: radio, credentialStore: store)
      ..setVisible(true);
    addTearDown(c.dispose);
    await tester.pump();
    await tester.pumpWidget(
      MaterialApp(
        theme: const DeskTokens().theme(),
        home: ManagementWindow(
          controller: c,
          onQuick: () {},
          windowAction: (_) {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(OverviewPage), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
    expect(find.text('蓝牙设备管理'), findsNothing);
    for (final label in [
      '灯光控制',
      '设备登录',
      '连接与供电',
      'Desk Wi-Fi',
      '192.0.2.17',
      '1.0.0 (ota_0)',
      '登录后查看',
    ]) {
      expect(find.text(label), findsOneWidget);
    }
    expect(find.textContaining('亮度范围'), findsNothing);
    expect(find.byType(Slider), findsNWidgets(2));
    for (final slider in tester.widgetList<Slider>(find.byType(Slider))) {
      expect(slider.onChanged, isNull);
    }
    for (final label in ['暖光', '自然光', '冷光']) {
      final button = find.ancestor(
        of: find.text(label),
        matching: find.byType(DeskButton),
      );
      expect(tester.widget<DeskButton>(button).onPressed, isNull);
    }
    await _tap(tester, '登录设备');
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(find.text('记住此设备密码'), findsOneWidget);
    await tester.enterText(find.byType(TextField), _password);
    await _tap(tester, '登录并管理 →');
    expect(c.adminAvailable, isTrue);
    final secret = await store.read('mac:$_mac');
    expect(secret?.password, _password);
    expect(secret?.token, isNull);
    expect(find.text('忘记已保存密码'), findsOneWidget);
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text('登录后查看'), findsNothing);
    for (final label in ['USB PD', '20 V', '3 A', '54 W', '输入功率预算']) {
      expect(find.text(label), findsOneWidget);
    }
    radio.power['input_budget_mw'] = 45000;
    await _tap(tester, '刷新供电信息');
    expect(find.text('45 W'), findsOneWidget);
    await _tap(tester, '退出登录');
    expect(c.adminAvailable, isFalse);
    expect(c.connected, isTrue);
    expect(c.canToggle, isTrue);
    expect(find.text('45 W'), findsNothing);
    expect(find.text('192.0.2.17'), findsOneWidget);
    expect(find.text('1.0.0 (ota_0)'), findsOneWidget);
    expect(find.text('登录后查看'), findsOneWidget);
    expect(find.text('登录设备'), findsOneWidget);
    expect(find.text('断开蓝牙'), findsOneWidget);
    await _tap(tester, '登录设备');
    expect(c.adminAvailable, isTrue);
    expect(find.byType(AlertDialog), findsNothing);
    await _tap(tester, '忘记已保存密码');
    expect(store.snapshot, isEmpty);
    expect(c.adminAvailable, isTrue);
    expect(find.text('忘记已保存密码'), findsNothing);
    expect(tester.takeException(), isNull);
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
        expect(find.byType(DeviceAccessCard), findsOneWidget);
      } else {
        expect(find.byType(OverviewPage), findsOneWidget);
        expect(find.byType(DeviceAccessCard), findsNothing);
        expect(find.byType(TextField), findsNothing);
        await _tap(tester, '创建管理员');
        expect(find.byType(AlertDialog), findsOneWidget);
        expect(find.text('记住此设备密码'), findsOneWidget);
        await tester.enterText(find.byType(TextField).first, _password);
        await _tap(tester, '创建管理员并登录');
        expect(find.text('两次输入的管理密码不一致'), findsOneWidget);
        expect(radio.calls, isNot(contains('manage')));
      }
      expect(find.text('设置设备管理密码'), findsOneWidget);
      await tester.enterText(find.byType(TextField).first, _password);
      await tester.enterText(find.byType(TextField).last, _password);
      await tester.ensureVisible(find.text('创建管理员并登录'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('创建管理员并登录'));
      await tester.pumpAndSettle();
      expect(c.adminAvailable, isTrue);
      if (!mobile) {
        expect(find.text('开发者模式'), findsNothing);
        expect(find.text('蓝牙配对'), findsNothing);
        await tester.tap(find.text('设备设置'));
        await tester.pumpAndSettle();
        expect(find.text('蓝牙配对'), findsNothing);
        expect(find.text('蓝牙'), findsOneWidget);
      }
      expect(find.text('开发者模式'), findsOneWidget);
      expect(find.text('局域网管理'), findsOneWidget);
      expect(find.text('退出蓝牙管理'), findsNothing);
      if (mobile) expect(find.text('退出设备登录'), findsOneWidget);
      final networkPage = find.text(mobile ? '网络设置' : '网络');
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
