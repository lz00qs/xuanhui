import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xuanhui_app/lamp_connection.dart';
import 'package:xuanhui_app/lamp_controller.dart';

import 'routing_fixture.dart';

const _platforms = TargetPlatformVariant({
  TargetPlatform.android,
  TargetPlatform.iOS,
  TargetPlatform.macOS,
  TargetPlatform.windows,
});

void main() {
  testWidgets('单一连接模式保留缺少该连接的当前灯具，切回自动后恢复连接', (tester) async {
    final rig = RoutingFixture();
    final c = await rig.start(
      mode: LinkMode.lan,
      devices: const [otherRoute, bleRoute],
    );
    addTearDown(c.dispose);
    await tester.pump();
    expect(c.visibleLamps, hasLength(2));
    expect(c.current!.address, bleRoute.address);
    expect(c.missingRoute, isTrue);
    expect(c.linkLabel, '未添加 LAN');
    expect(rig.radio.attempts, isEmpty);
    await c.updatePreferences(LinkMode.automatic, false);
    await tester.pump();
    expect(c.linkLabel, 'BLE 已连接');
    expect(rig.radio.attempts, ['peripheral']);
    expect(rig.radio.manual, isEmpty);
  }, variant: _platforms);

  testWidgets('快捷配对切换至自动后保留当前连接，添加备用连接前先核对完整 MAC', (tester) async {
    final rig = RoutingFixture();
    final c = await rig.start(mode: LinkMode.ble, devices: const [bleRoute]);
    addTearDown(c.dispose);
    await tester.pump();
    final ble = c.current!;
    expect(c.canPairOtherRoute(ble), isTrue);
    ble.status['hostname'] = lanRoute.address;
    await c.updatePreferences(LinkMode.automatic, false);
    expect(c.current, same(ble));
    expect(rig.radio.connected, isTrue);
    rig.reportedMac = otherRouteMac;
    expect(await c.identifyPairedLan(ble), isNull);
    expect(rig.logins, 0);
    expect(c.devices, [ble]);
    rig.reportedMac = routeMac;
    final lan = (await c.identifyPairedLan(ble))!;
    expect(await c.activateWithSavedPassword(lan), isTrue);
    await tester.pump();
    expect(c.visibleLamps.single, lan);
    expect(c.routesFor(lan), unorderedEquals([lan, ble]));
    expect(c.canPairOtherRoute(lan), isFalse);
    expect(rig.radio.connected, isFalse);
    expect(rig.radio.attempts, ['peripheral']);
  }, variant: _platforms);

  testWidgets('自动模式按完整 MAC 合并，重启优先 LAN，同名、同尾号或未知 MAC 保持独立', (tester) async {
    final rig = RoutingFixture();
    final c = await rig.start(
      devices: const [
        otherRoute,
        bleRoute,
        lanRoute,
        SavedLamp('玄晖', 'unknown.local'),
        SavedLamp('玄晖', 'ble:unknown'),
      ],
    );
    await tester.pump();
    expect(c.current!.address, lanRoute.address);
    expect(c.linkLabel, 'LAN 已连接');
    expect(c.visibleLamps, hasLength(4));
    expect(c.visibleLamps, contains(c.current));
    expect(
      c.routesFor(c.current!).map((d) => d.address),
      unorderedEquals([lanRoute.address, bleRoute.address]),
    );
    expect(c.preferences.devices, hasLength(5));
    expect(rig.radio.attempts, isEmpty);
    c.dispose();
  }, variant: _platforms);

  testWidgets('LAN 写超时且回读失败时自动切已绑定蓝牙，网络恢复后切回，不跨连接重放', (tester) async {
    final rig = RoutingFixture();
    final c = await rig.start();
    await tester.pump();
    expect(c.brightness, 71);
    rig.available = false;
    c.commitBrightness(55);
    await tester.pump();
    expect(c.linkLabel, 'BLE 已连接');
    expect(c.visibleLamps.single, c.current);
    expect(c.brightness, 33);
    expect(rig.radio.attempts, ['peripheral']);
    expect(rig.radio.manual, isEmpty);

    rig.available = true;
    c.onNetworkChanged();
    await tester.pump();
    expect(c.linkLabel, 'LAN 已连接');
    expect(c.visibleLamps.single, c.current);
    expect(c.preferences.devices, hasLength(2));
    expect(c.brightness, 71);
    expect(rig.radio.connected, isFalse);
    expect(rig.radio.writes, 0);
    expect(rig.writes, 1);
    c.dispose();
  }, variant: _platforms);

  testWidgets('无需手动操作，LAN 轮询离线后切蓝牙，另一盏灯保持原位', (tester) async {
    final rig = RoutingFixture();
    final c = await rig.start(devices: const [lanRoute, otherRoute, bleRoute]);
    await tester.pump();
    expect(c.linkLabel, 'LAN 已连接');
    expect(c.visibleLamps.first, c.current);
    rig.available = false;
    await tester.pump(const Duration(seconds: 1));
    expect(c.linkLabel, 'BLE 已连接');
    expect(c.visibleLamps.first, c.current);
    expect(c.visibleLamps.map((d) => d.deviceId), [routeMac, otherRouteMac]);
    expect(rig.radio.attempts, ['peripheral']);
    expect(c.canAdjust, isTrue);
    c.dispose();
  }, variant: _platforms);

  testWidgets('蓝牙控灯时前后台均自动探测 LAN，只在身份、会话和灯态均可用时回切', (tester) async {
    final rig = RoutingFixture()..available = false;
    final c = await rig.start(token: null);
    await tester.pump();
    expect(c.linkLabel, 'BLE 已连接');
    final initial = rig.probes;
    rig.available = true;
    rig.reportedMac = otherRouteMac;
    await tester.pump(const Duration(seconds: 12));
    expect(rig.probes, greaterThan(initial));
    expect(rig.logins, 0);
    expect(c.linkLabel, 'BLE 已连接');
    rig.reportedMac = routeMac;
    rig.readable = false;
    await tester.pump(const Duration(seconds: 12));
    expect(rig.logins, 1);
    expect(c.linkLabel, 'BLE 已连接');
    expect(rig.radio.connected, isTrue);
    c.setVisible(false);
    rig.readable = true;
    await tester.pump(const Duration(seconds: 35));
    expect(c.linkLabel, 'LAN 已连接');
    expect(c.brightness, 71);
    expect(rig.radio.connected, isFalse);
    c.dispose();
  }, variant: _platforms);

  testWidgets('仅 LAN 和仅 BLE 遵从手动选择，切换模式保持同一盏灯', (tester) async {
    final rig = RoutingFixture()..available = false;
    final c = await rig.start(
      mode: LinkMode.ble,
      devices: const [otherRoute, bleRoute, lanRoute],
    );
    await tester.pump();
    c.onNetworkChanged();
    await tester.pump(const Duration(minutes: 1));
    expect(c.linkLabel, 'BLE 已连接');
    expect(rig.probes, 0);
    await c.updatePreferences(LinkMode.lan, false);
    await tester.pump();
    await tester.pump(const Duration(seconds: 5));
    expect(c.current!.address, lanRoute.address);
    expect(c.connected, isFalse);
    expect(rig.radio.attempts, ['peripheral']);
    expect(rig.radio.connected, isFalse);
    c.dispose();
  }, variant: _platforms);

  testWidgets('LAN 离线时跳过已失效的蓝牙记录，保留原灯具', (tester) async {
    final rig = RoutingFixture();
    final c = await rig.start(
      devices: const [
        lanRoute,
        SavedLamp(
          '玄晖',
          'ble:peripheral',
          deviceId: routeMac,
          bleBondLost: true,
        ),
      ],
    );
    await tester.pump();
    rig.available = false;
    await c.refresh(details: true);
    await tester.pump(const Duration(seconds: 5));
    expect(c.visibleLamps.single.address, lanRoute.address);
    expect(c.preferences.devices.last.bleBondLost, isTrue);
    expect(rig.radio.attempts, isEmpty);
    expect(rig.radio.manual, isEmpty);
    c.dispose();
  }, variant: _platforms);

  testWidgets('已暂停的蓝牙和同尾号异机均不能作为自动回退目标', (tester) async {
    final rig = RoutingFixture()..available = false;
    final c = await rig.start(
      devices: const [
        lanRoute,
        SavedLamp('玄晖', 'ble:peripheral', deviceId: routeMac, paused: true),
        SavedLamp('玄晖', 'ble:other', deviceId: otherRouteMac),
        SavedLamp('玄晖', 'ble:unknown'),
      ],
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 5));
    expect(c.connected, isFalse);
    expect(rig.radio.attempts, isEmpty);
    expect(rig.radio.manual, isEmpty);
    c.dispose();
  }, variant: _platforms);

  testWidgets('蓝牙重连后若实际 MAC 不符，拒绝控灯并继续等待原灯 LAN 恢复', (tester) async {
    final rig = RoutingFixture()..available = false;
    rig.radio.reportedMac = otherRouteMac;
    final c = await rig.start();
    await tester.pump();
    expect(rig.radio.attempts, ['peripheral']);
    expect(rig.radio.connected, isFalse);
    expect(c.canAdjust, isFalse);
    expect(c.visibleLamps.single.deviceId, routeMac);
    rig.available = true;
    c.onNetworkChanged();
    await tester.pump();
    expect(c.linkLabel, 'LAN 已连接');
    expect(c.current!.deviceId, routeMac);
    c.dispose();
  }, variant: _platforms);

  testWidgets('蓝牙重连迟迟未完成时 LAN 也能恢复，迟到的蓝牙连接会释放', (tester) async {
    final rig = RoutingFixture()..available = false;
    rig.radio.opening = Completer();
    final c = await rig.start();
    await tester.pump();
    expect(rig.radio.attempts, ['peripheral']);
    expect(c.reconnecting, isTrue);
    rig.available = true;
    await tester.pump(const Duration(seconds: 10));
    expect(c.linkLabel, 'LAN 已连接');
    rig.radio.opening!.complete();
    await tester.pump();
    expect(rig.radio.connected, isFalse);
    expect(c.current!.address, lanRoute.address);
    expect(c.brightness, 71);
    c.dispose();
  }, variant: _platforms);

  testWidgets('两种连接都离线时可单独恢复蓝牙，手动暂停蓝牙后只重试同灯 LAN', (tester) async {
    final rig = RoutingFixture()..available = false;
    rig.radio.available = false;
    final c = await rig.start();
    await tester.pump();
    expect(c.connected, isFalse);
    expect(c.visibleLamps.single, c.current);
    rig.radio.available = true;
    await tester.pump(const Duration(seconds: 2));
    expect(c.linkLabel, 'BLE 已连接');
    await c.disconnectBle();
    expect(c.current!.address, lanRoute.address);
    expect(c.connected, isFalse);
    expect(rig.probes, 2);
    rig.available = true;
    c.onNetworkChanged();
    await tester.pump(const Duration(minutes: 1));
    expect(c.linkLabel, 'LAN 已连接');
    expect(c.savedBleFor(c.current!)!.paused, isTrue);
    expect(
      c.preferences.devices
          .singleWhere((d) => d.address == bleRoute.address)
          .paused,
      isTrue,
    );
    rig.available = false;
    await c.refresh(details: true);
    expect(c.current!.address, lanRoute.address);
    expect(c.connected, isFalse);
    expect(rig.radio.attempts, hasLength(2));
    c.dispose();
  }, variant: _platforms);

  testWidgets('暂停蓝牙后切回同灯 LAN，恢复待命不打断 LAN 或发起配对', (tester) async {
    final rig = RoutingFixture()..available = false;
    final c = await rig.start(devices: const [otherRoute, bleRoute, lanRoute]);
    addTearDown(c.dispose);
    await tester.pump();
    expect(c.linkLabel, 'BLE 已连接');
    rig.available = true;
    await c.disconnectBle();
    expect(c.current!.address, lanRoute.address);
    expect(c.linkLabel, 'LAN 已连接');
    expect(c.savedBleFor(c.current!)!.paused, isTrue);
    expect(await c.resumeSavedBle(c.current!), isTrue);
    expect(c.savedBleFor(c.current!)!.paused, isFalse);
    expect(c.linkLabel, 'LAN 已连接');
    expect(rig.radio.attempts, hasLength(1));
    expect(rig.radio.manual, isEmpty);
    rig.available = false;
    await c.refresh(details: true);
    expect(c.linkLabel, 'BLE 已连接');
    expect(rig.radio.attempts, hasLength(2));
  }, variant: _platforms);

  testWidgets('固件安装确认前复用进行中的探测，自动优先 LAN，失联时回退同灯 BLE', (tester) async {
    final rig = RoutingFixture()..available = false;
    final c = await rig.start();
    addTearDown(c.dispose);
    await tester.pump();
    expect(c.linkLabel, 'BLE 已连接');
    rig.available = true;
    rig.gate = Completer();
    c.onNetworkChanged();
    await tester.pump();
    final count = rig.probes;
    var ready = false;
    final preparation = c.prepareFirmwareRoute().then((_) => ready = true);
    await tester.pump();
    expect(ready, isFalse);
    expect(rig.probes, count);
    rig.gate!.complete();
    await preparation;
    expect(c.linkLabel, 'LAN 已连接');
    rig.available = false;
    await c.prepareFirmwareRoute();
    expect(c.linkLabel, 'BLE 已连接');
    rig.available = true;
    rig.reportedMac = otherRouteMac;
    await c.prepareFirmwareRoute();
    expect(c.linkLabel, 'BLE 已连接');
    expect(rig.writes, 0);
    expect(rig.radio.writes, 0);
  }, variant: _platforms);

  testWidgets('蓝牙记录首次读到完整 MAC 后立即合并并优先连接已保存的 LAN', (tester) async {
    final rig = RoutingFixture();
    final c = await rig.start(
      devices: const [
        SavedLamp('桌灯', 'ble:peripheral'),
        SavedLamp('书房', 'desk.local', deviceId: '00112233B9F8'),
      ],
    );
    await tester.pump();
    expect(c.visibleLamps.single.address, lanRoute.address);
    expect(c.linkLabel, 'LAN 已连接');
    expect(rig.radio.connected, isFalse);
    expect(c.preferences.devices.map((d) => d.deviceId), [routeMac, routeMac]);
    c.dispose();
  }, variant: _platforms);

  testWidgets('探测登录期间移除 LAN，保留共用密码且迟到的登录不会恢复令牌或中断蓝牙', (tester) async {
    final rig = RoutingFixture()..available = false;
    final c = await rig.start(token: null);
    await tester.pump();
    rig.available = true;
    rig.loginGate = Completer();
    c.onNetworkChanged();
    await tester.pump();
    expect(rig.logins, 1);
    expect(await c.remove(c.devices.singleWhere((d) => !d.isBle)), isTrue);
    rig.loginGate!.complete();
    await tester.pump();
    expect(c.linkLabel, 'BLE 已连接');
    expect(c.preferences.devices.single.address, bleRoute.address);
    final secret = await rig.store.read('mac:$routeMac');
    expect(secret?.password, 'test');
    expect(secret?.token, isNull);
    c.dispose();
  }, variant: _platforms);

  testWidgets('LAN 探测期间可继续使用蓝牙，切灯后迟到的探测结果不抢回选择', (tester) async {
    final rig = RoutingFixture()..available = false;
    final c = await rig.start(devices: const [bleRoute, lanRoute, otherRoute]);
    await tester.pump();
    expect(c.linkLabel, 'BLE 已连接');
    final initial = rig.probes;
    rig.available = true;
    rig.gate = Completer();
    c.onNetworkChanged();
    await tester.pump();
    expect(rig.probes, greaterThan(initial));
    expect(c.canAdjust, isTrue);
    c.select(c.visibleLamps.singleWhere((d) => d.deviceId == otherRouteMac));
    await tester.pump();
    expect(c.brightness, 88);
    rig.gate!.complete();
    await tester.pump();
    expect(c.current!.deviceId, otherRouteMac);
    expect(c.brightness, 88);
    expect(c.error, isNull);
    c.dispose();
  }, variant: _platforms);
}
