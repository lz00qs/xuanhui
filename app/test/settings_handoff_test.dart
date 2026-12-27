import 'dart:async';
import 'dart:io';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xuanhui_app/credential_store.dart';
import 'package:xuanhui_app/design.dart';
import 'package:xuanhui_app/lamp_connection.dart';
import 'package:xuanhui_app/lamp_controller.dart';
import 'package:xuanhui_app/management.dart';

import 'routing_fixture.dart';

final _macOS = TargetPlatformVariant.only(TargetPlatform.macOS);

Json _status(String id, bool authenticated, int watts) => {
  'device_id': id,
  'authenticated': authenticated,
  'configured': true,
  'admin_set': true,
  if (authenticated) ...{
    'ble': true,
    'lan_enabled': true,
    'device_name': '玄晖',
    'homekit': true,
    'name_sync': true,
    'lamp_power': {
      'full_mw': 1000 * watts,
      'idle_mw': 800,
      'min_pct': 10,
      'max_pct': 90,
    },
  },
};

const _peer = '0-112233445566';

class _Peers {
  String? id = _peer;
  int? reportedCount;
  bool reject = false;
  final writes = <Json>[];

  Json pairing(Json? change) {
    if (change != null) {
      writes.add(change);
      if (reject) throw const LampException('写入失败');
    }
    return {
      'available': true,
      'peer_labels': true,
      'bonds': reportedCount ?? (id == null ? 0 : 1),
      'devices': [
        if (id != null)
          {'id': id, 'connected': true, 'name': '电脑', 'note': change?['note']},
      ],
    };
  }
}

class _Lan extends LanLamp {
  _Lan(super.address);
  bool available = true;
  int watts = 24;
  int reads = 0;
  final changes = <Json>[];
  bool paired = false;
  bool homeKitUnavailable = false;
  final peers = _Peers();

  @override
  Future<Json> pairing([Json? change]) async => peers.pairing(change);

  @override
  Future<Json> status() async {
    if (!available) throw const SocketException('离线');
    return _status(
      address == lanRoute.address ? routeMac : otherRouteMac,
      authenticated,
      watts,
    );
  }

  @override
  Future<LampState> read() async => const LampState(on: false, brightness: 60);
  @override
  Future<LampState> connect(String password) async {
    restoreSession('test-lan');
    return read();
  }

  @override
  Future<Json> maintenance() async => {'password': 'test-lan-recovery'};

  @override
  Future<Json> homeKit([Json? change]) async {
    reads++;
    if (homeKitUnavailable) throw const SocketException('HomeKit 读取超时');
    if (change != null) changes.add(change);
    return {
      'enabled': true,
      'online': true,
      'paired': paired,
      if (!paired) 'code': '123-45-678',
    };
  }
}

class _Radio extends RoutingRadio {
  final peers = _Peers();

  @override
  Future<Json> manage(String endpoint, {Json? body, String? token}) async =>
      switch (endpoint) {
        'status' => _status(routeMac, token == 'test-ble', 24),
        'login' => {'token': 'test-ble'},
        'light' => {'on': false, 'brightness': 60},
        'ble' => peers.pairing(body),
        'maintenance' => {'password': 'test-ble-recovery'},
        'homekit' => {'enabled': true, 'online': true, 'paired': true},
        _ => throw StateError(endpoint),
      };
}

class _Desk {
  final lan = _Lan(lanRoute.address);
  final other = _Lan(otherRoute.address);
  final radio = _Radio();
  late final LampController controller;
  Future<void> open(WidgetTester tester, String page) async {
    await tester.binding.setSurfaceSize(const Size(1080, 780));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final store = MemoryCredentialStore();
    for (final id in [routeMac, otherRouteMac]) {
      await store.write(
        'mac:$id',
        const DeviceSecret(password: 'test', token: 'test-lan'),
      );
    }
    controller = LampController(
      const PanelPreferences(
        demo: false,
        devices: [lanRoute, bleRoute, otherRoute],
      ),
      bleLink: radio,
      credentialStore: store,
      createSession: (address) => address == lan.address ? lan : other,
    )..setVisible(true);
    addTearDown(controller.dispose);
    await tester.pump();
    await tester.pumpWidget(
      MaterialApp(
        theme: const DeskTokens().theme(),
        home: ManagementWindow(
          controller: controller,
          initialPage: DevicePage.settings,
          onQuick: () {},
          windowAction: (_) {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text(page));
    await tester.pumpAndSettle();
    expect(controller.adminAvailable, isTrue);
  }

  Future<void> fallback(WidgetTester tester) async {
    lan.available = false;
    await controller.refresh(details: true);
    await tester.pumpAndSettle();
    expect(controller.usingBle, isTrue);
    expect(controller.adminAvailable, isTrue);
  }

  Future<void> slowFallback(
    WidgetTester tester, {
    bool changeLamp = false,
  }) async {
    radio.opening = Completer<void>();
    lan.available = false;
    final opening = controller.refresh(details: true);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(controller.reconnecting, isTrue);
    expect(controller.usingBle, isTrue);
    expect(controller.adminAvailable, isFalse);
    expect(find.byType(TextField), findsNothing);
    if (changeLamp) {
      controller.select(
        controller.devices.singleWhere((d) => d.deviceId == otherRouteMac),
      );
      await tester.pumpAndSettle();
    }
    radio.opening!.complete();
    await opening;
    await tester.pumpAndSettle();
  }

  Future<void> restore(WidgetTester tester) async {
    lan.available = true;
    controller.onNetworkChanged();
    await tester.pumpAndSettle();
    expect(controller.linkLabel, 'LAN 已连接');
  }
}

List<String> _values(WidgetTester tester) => tester
    .widgetList<TextField>(find.byType(TextField))
    .map((field) => field.controller!.text)
    .toList();

void main() {
  Future<void> edit(WidgetTester tester) async {
    await tester.tap(find.text('备注'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '办公电脑');
    await tester.pump();
  }

  Future<void> save(WidgetTester tester) async {
    await tester.tap(find.text('保存备注'));
    await tester.pumpAndSettle();
  }

  for (final restoreLan in [true, false]) {
    testWidgets('编辑蓝牙备注时切换到${restoreLan ? 'LAN' : 'BLE'}，重新核对同灯同客户端后保存', (
      tester,
    ) async {
      final desk = _Desk();
      await desk.open(tester, '蓝牙');
      if (restoreLan) await desk.fallback(tester);
      await edit(tester);
      if (restoreLan) {
        await desk.restore(tester);
      } else {
        await desk.fallback(tester);
      }
      final current = restoreLan ? desk.lan.peers : desk.radio.peers;
      current.reject = true;
      await save(tester);
      expect(_values(tester), ['办公电脑']);
      expect(find.text('写入失败'), findsWidgets);
      current.reject = false;
      await save(tester);
      expect(find.text('编辑设备备注'), findsNothing);
      expect(find.text('办公电脑'), findsOneWidget);
      expect(current.writes, [
        for (var i = 0; i < 2; i++) {'id': _peer, 'note': '办公电脑'},
      ]);
      expect((restoreLan ? desk.radio.peers : desk.lan.peers).writes, isEmpty);
    }, variant: _macOS);
  }

  testWidgets('保存蓝牙备注时拒绝已删除客户端、地址类型不符和同尾号异机，保留输入', (tester) async {
    final desk = _Desk();
    await desk.open(tester, '蓝牙');
    await desk.fallback(tester);
    await edit(tester);
    await desk.restore(tester);
    for (final id in ['1-112233445566', null]) {
      desk.lan.peers.id = id;
      await save(tester);
      expect(find.text('这台设备已不在配对列表中。'), findsOneWidget);
      expect(_values(tester), ['办公电脑']);
    }
    desk.controller.select(
      desk.controller.devices.singleWhere((d) => d.deviceId == otherRouteMac),
    );
    await tester.pumpAndSettle();
    await save(tester);
    expect(find.text('已切换灯具，请重新选择设备'), findsOneWidget);
    expect(_values(tester), ['办公电脑']);
    expect(desk.lan.peers.writes, isEmpty);
    expect(desk.radio.peers.writes, isEmpty);
    expect(desk.other.peers.writes, isEmpty);
  }, variant: _macOS);

  testWidgets('保持原连接时也重新读取配对列表，列表不完整或已删除时拒绝写备注', (tester) async {
    final desk = _Desk();
    await desk.open(tester, '蓝牙');
    await edit(tester);
    desk.lan.peers.reportedCount = 2;
    await save(tester);
    expect(find.text('配对状态尚未稳定，请稍后再次保存。'), findsOneWidget);
    desk.lan.peers
      ..reportedCount = null
      ..id = null;
    await save(tester);
    expect(find.text('这台设备已不在配对列表中。'), findsOneWidget);
    expect(_values(tester), ['办公电脑']);
    expect(desk.lan.peers.writes, isEmpty);
  }, variant: _macOS);

  for (final (section, values) in [
    ('通用', ['书房灯']),
    ('网络', ['studio', 'test-network']),
    ('功率与亮度', ['27.0', '0.5', '20', '80']),
  ]) {
    testWidgets('LAN 切换至蓝牙等待多个帧后，恢复同灯的 $section 草稿', (tester) async {
      final desk = _Desk();
      await desk.open(tester, section);
      for (final (index, value) in values.indexed) {
        await tester.enterText(find.byType(TextField).at(index), value);
      }
      await desk.slowFallback(tester);
      expect(desk.controller.adminAvailable, isTrue);
      expect(_values(tester), values);
    }, variant: _macOS);
  }

  testWidgets('等待蓝牙期间换灯，丢弃隐藏草稿且迟到结果不能恢复密码', (tester) async {
    final desk = _Desk();
    await desk.open(tester, '网络');
    await tester.enterText(find.byType(TextField).last, 'test-network');
    await desk.slowFallback(tester, changeLamp: true);
    expect(desk.controller.current!.deviceId, otherRouteMac);
    expect(_values(tester), ['', '']);
    expect(find.text('test-network', skipOffstage: false), findsNothing);
  }, variant: _macOS);

  testWidgets('蓝牙连接失败后清除同灯的 Wi-Fi 密码草稿', (tester) async {
    final desk = _Desk();
    await desk.open(tester, '网络');
    await tester.enterText(find.byType(TextField).last, 'test-network');
    desk.radio.available = false;
    await desk.slowFallback(tester);
    expect(desk.controller.adminAvailable, isFalse);
    expect(find.byType(TextField, skipOffstage: false), findsNothing);
    await desk.restore(tester);
    expect(_values(tester), ['', '']);
  }, variant: _macOS);

  testWidgets('LAN 外部配对后自动隐藏设置码，用户可刷新解除配对后的状态', (tester) async {
    final desk = _Desk();
    await desk.open(tester, '智能家居');
    expect(find.text('123-45-678'), findsOneWidget);
    desk.lan.paired = true;
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    expect(find.text('123-45-678'), findsNothing);
    expect(find.text('灯具已配对。'), findsOneWidget);
    desk.lan.paired = false;
    await tester.tap(find.text('刷新状态'));
    await tester.pumpAndSettle();
    expect(find.text('123-45-678'), findsOneWidget);
    expect(desk.lan.changes, isEmpty);
  }, variant: _macOS);

  testWidgets('刷新 HomeKit 超时后隐藏旧码，网络恢复后自动读回配对状态', (tester) async {
    final desk = _Desk();
    await desk.open(tester, '智能家居');
    expect(find.text('123-45-678'), findsOneWidget);
    desk.lan.homeKitUnavailable = true;
    await tester.tap(find.text('刷新状态'));
    await tester.pumpAndSettle();
    expect(find.text('123-45-678'), findsNothing);
    expect(desk.controller.error, isNotNull);
    final reads = desk.lan.reads;
    await tester.pump(const Duration(seconds: 1));
    expect(desk.lan.reads, reads);
    desk.lan.homeKitUnavailable = false;
    desk.lan.paired = true;
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    expect(find.text('灯具已配对。'), findsOneWidget);
    expect(desk.lan.changes, isEmpty);
  }, variant: _macOS);

  testWidgets('切回 LAN 后读回当前 HomeKit 状态，旧配对码和旧连接的操作确认均失效', (tester) async {
    final desk = _Desk();
    await desk.open(tester, '智能家居');
    expect(find.text('123-45-678'), findsOneWidget);
    await desk.fallback(tester);
    expect(find.text('灯具已配对。'), findsOneWidget);
    await tester.tap(find.text('解除全部 HomeKit 配对'));
    await tester.pumpAndSettle();
    desk.lan.paired = true;
    await desk.restore(tester);
    await tester.tap(find.text('确认并重启'));
    await tester.pumpAndSettle();
    expect(desk.lan.changes, isEmpty);
    expect(desk.lan.reads, 2);
    expect(find.text('123-45-678'), findsNothing);
    expect(find.text('灯具已配对。'), findsOneWidget);
  }, variant: _macOS);

  testWidgets('蓝牙切回 LAN 时保留 Wi-Fi 草稿，选择其他同名同尾号灯具后清空', (tester) async {
    final desk = _Desk();
    await desk.open(tester, '网络');
    await desk.fallback(tester);
    final fields = find.byType(TextField);
    await tester.enterText(fields.first, 'studio');
    await tester.enterText(fields.last, 'test-network');
    await desk.restore(tester);
    expect(_values(tester), ['studio', 'test-network']);
    desk.controller.select(
      desk.controller.devices.singleWhere((d) => d.deviceId == otherRouteMac),
    );
    await tester.pumpAndSettle();
    expect(_values(tester), ['', '']);
  }, variant: _macOS);

  testWidgets('维护热点在切换连接后重新读取密码并恢复隐藏', (tester) async {
    final desk = _Desk();
    await desk.open(tester, '网络');
    await tester.tap(find.text('离线维护热点'));
    await tester.pumpAndSettle();
    expect(_values(tester), ['test-lan-recovery']);
    await tester.tap(find.byTooltip('显示密码'));
    await tester.pumpAndSettle();
    await desk.slowFallback(tester);
    expect(_values(tester), ['test-ble-recovery']);
    expect(
      tester.widget<TextField>(find.byType(TextField)).obscureText,
      isTrue,
    );
    await desk.restore(tester);
    expect(_values(tester), ['test-lan-recovery']);
  }, variant: _macOS);

  testWidgets('功率页切回 LAN 时刷新未改动的数值，不覆盖手动修改和恢复范围', (tester) async {
    final desk = _Desk();
    await desk.open(tester, '功率与亮度');
    await desk.fallback(tester);
    desk.lan.watts = 28;
    await desk.restore(tester);
    expect(_values(tester), ['28.0', '0.8', '10', '90']);
    await desk.fallback(tester);
    await tester.tap(find.text('恢复 1%–100%'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, '26.5');
    await desk.restore(tester);
    expect(_values(tester), ['26.5', '0.8', '1', '100']);
  }, variant: _macOS);
}
