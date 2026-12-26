import 'package:flutter/gestures.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xuanhui_app/lamp_connection.dart';
import 'package:xuanhui_app/lamp_controller.dart';
import 'package:xuanhui_app/main.dart';
import 'package:xuanhui_app/management_sections.dart';

import 'routing_fixture.dart';

void main() {
  testWidgets('断开蓝牙后 LAN 仍离线，可从同灯概览恢复蓝牙重连并在 LAN 恢复后切回', (tester) async {
    await tester.binding.setSurfaceSize(const Size(960, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final fixture = RoutingFixture()..available = false;
    final c = await fixture.start(
      devices: const [otherRoute, bleRoute, lanRoute],
    );
    await tester.pump();
    expect(c.linkLabel, 'BLE 已连接');
    await c.disconnectBle();
    await tester.pump();
    expect(c.current!.address, lanRoute.address);
    expect(c.connected, isFalse);
    await tester.pumpWidget(XuanHuiApp(controller: c, useDesktopHost: false));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('设备管理'));
    await tester.pumpAndSettle();
    final resume = find.text('恢复蓝牙重连');
    await tester.ensureVisible(resume);
    await tester.pumpAndSettle();
    await tester.tap(resume);
    await tester.pumpAndSettle();
    expect(c.linkLabel, 'BLE 已连接');
    expect(c.current!.deviceId, routeMac);
    expect(resume, findsNothing);
    fixture.available = true;
    c.onNetworkChanged();
    await tester.pumpAndSettle();
    expect(c.linkLabel, 'LAN 已连接');
    expect(c.current!.deviceId, routeMac);
    expect(fixture.radio.manual, isEmpty);
    expect(fixture.radio.writes, 0);
    expect(fixture.writes, 0);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('缺少指定连接时保持选中灯具，不误控其他灯，切回自动后恢复', (tester) async {
    await tester.binding.setSurfaceSize(const Size(960, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final fixture = RoutingFixture();
    final c = await fixture.start(devices: const [otherRoute, bleRoute]);
    await tester.pump();
    c.select(c.visibleLamps.singleWhere((d) => d.deviceId == otherRouteMac));
    await tester.pump();
    final attempts = fixture.radio.attempts.length;
    await c.updatePreferences(LinkMode.ble, false);
    c.onNetworkChanged();
    await tester.pump(const Duration(seconds: 5));
    expect(c.current!.deviceId, otherRouteMac);
    expect(c.visibleLamps, hasLength(2));
    expect(c.connected, isFalse);
    expect(c.canToggle, isFalse);
    expect(c.canAdjust, isFalse);
    expect(fixture.radio.attempts, hasLength(attempts));
    await tester.pumpWidget(XuanHuiApp(controller: c, useDesktopHost: false));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('设备管理'));
    await tester.pumpAndSettle();
    expect(find.text('我的灯具 (2)'), findsOneWidget);
    await tester.tap(find.text('切换到自动模式'));
    await tester.pumpAndSettle();
    expect(c.current!.deviceId, otherRouteMac);
    expect(c.linkLabel, 'LAN 已连接');
    expect(fixture.radio.writes, 0);
    expect(fixture.writes, 0);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('同一盏灯自动切换 LAN 和蓝牙时保留概览和滚动位置，控灯指令跟随连接', (tester) async {
    await tester.binding.setSurfaceSize(const Size(680, 440));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final fixture = RoutingFixture();
    final controller = await fixture.start();
    await tester.pumpWidget(
      XuanHuiApp(controller: controller, useDesktopHost: false),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('设备管理'));
    await tester.pumpAndSettle();

    final overview = find.byType(OverviewPage);
    ScrollPosition scroll() => Scrollable.of(tester.element(overview)).position;
    void expectOverview(String brightness) {
      expect(overview, findsOneWidget);
      expect(controller.adminAvailable, isTrue, reason: controller.linkLabel);
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text('退出登录'), findsOneWidget);
      expect(find.text('登录设备'), findsNothing);
      expect(find.text('忘记已保存密码'), findsOneWidget);
      for (final label in ['灯光控制', '连接与供电', '供电详情', brightness]) {
        expect(
          find.descendant(of: overview, matching: find.text(label)),
          findsOneWidget,
        );
      }
      expect(scroll().pixels, 48);
    }

    scroll().jumpTo(48);
    await tester.pumpAndSettle();
    expectOverview('71%');

    fixture.available = false;
    controller.onNetworkChanged();
    await tester.pumpAndSettle();
    expectOverview('33%');
    expect(find.textContaining('peripheral'), findsNothing);
    expect(find.byType(TextField), findsNothing);
    expect(find.text('断开蓝牙'), findsOneWidget);
    await tester.tap(find.text('暖光'));
    await tester.pumpAndSettle();
    expect(fixture.radio.writes, 1);
    expect(fixture.writes, 0);

    fixture.available = true;
    controller.onNetworkChanged();
    await tester.pumpAndSettle();
    expectOverview('71%');
    expect(find.text('断开蓝牙'), findsNothing);
    await tester.tap(find.text('冷光'));
    await tester.pumpAndSettle();
    expect(fixture.writes, 1);
    expect(fixture.radio.writes, 1);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('双连接只显示一盏灯，侧栏跟随 LAN、蓝牙和 LAN 恢复，移除只影响指定连接', (tester) async {
    await tester.binding.setSurfaceSize(const Size(960, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final fixture = RoutingFixture();
    final controller = await fixture.start();
    await tester.pumpWidget(
      XuanHuiApp(controller: controller, useDesktopHost: false),
    );
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.expand_more), findsNothing);
    await tester.tap(find.byTooltip('设备管理'));
    await tester.pumpAndSettle();

    final lan = find.text('LAN 已连接 · B9F8');
    final ble = find.text('BLE 已连接 · B9F8');
    expect(find.text('我的灯具 (1)'), findsOneWidget);
    expect(lan, findsOneWidget);
    expect(ble, findsNothing);
    fixture.available = false;
    controller.onNetworkChanged();
    await tester.pumpAndSettle();
    expect(find.text('我的灯具 (1)'), findsOneWidget);
    expect(ble, findsOneWidget);
    expect(lan, findsNothing);

    await tester.tap(ble, buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    await tester.tap(find.text('从本机移除'));
    await tester.pumpAndSettle();
    expect(find.text('移除 LAN 连接'), findsOneWidget);
    expect(find.text('移除蓝牙连接'), findsOneWidget);
    expect(find.text('确认移除'), findsNothing);

    // A handoff inside the dialog must not change what its buttons remove.
    fixture.available = true;
    controller.onNetworkChanged();
    await tester.pumpAndSettle();
    expect(lan, findsOneWidget);
    expect(ble, findsNothing);
    await tester.tap(find.text('移除蓝牙连接'));
    await tester.pumpAndSettle();
    expect(controller.preferences.devices.single.address, lanRoute.address);
    expect(controller.connected, isTrue);
    expect(lan, findsOneWidget);
    expect(find.text('我的灯具 (1)'), findsOneWidget);
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('悬浮移除当前 LAN 后，仍使用这盏灯的蓝牙连接', (tester) async {
    await tester.binding.setSurfaceSize(const Size(680, 440));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final fixture = RoutingFixture();
    final controller = await fixture.start(
      devices: const [lanRoute, otherRoute, bleRoute],
    );
    await tester.pumpWidget(
      XuanHuiApp(controller: controller, useDesktopHost: false),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('设备管理'));
    await tester.pumpAndSettle();
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    await mouse.moveTo(tester.getCenter(find.text('LAN 已连接 · B9F8')));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('移除灯具'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('移除 LAN 连接'));
    await tester.pumpAndSettle();
    expect(controller.current?.address, bleRoute.address);
    expect(controller.connected, isTrue);
    expect(find.text('我的灯具 (2)'), findsOneWidget);
    expect(find.text('BLE 已连接 · B9F8'), findsOneWidget);
    await tester.ensureVisible(find.text('断开蓝牙'));
    await tester.tap(find.text('断开蓝牙'));
    await tester.pumpAndSettle();
    expect(controller.autoReconnectPaused, isTrue);
    expect(find.byType(OverviewPage), findsOneWidget);
    expect(find.text('重新配对'), findsOneWidget);
    expect(find.text('重新连接'), findsOneWidget);
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('快捷面板保留同名同尾号的另一盏灯，侧栏切灯后不沿用上次的连接状态', (tester) async {
    await tester.binding.setSurfaceSize(const Size(960, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final controller = await RoutingFixture().start(
      devices: const [bleRoute, otherRoute, lanRoute],
    );
    await tester.pumpWidget(
      XuanHuiApp(controller: controller, useDesktopHost: false),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.expand_more));
    await tester.pumpAndSettle();
    expect(find.text('LAN · B9F8'), findsOneWidget);
    expect(find.text('BLE 已断开 · B9F8'), findsNothing);
    await tester.tap(find.text('离线 · B9F8'));
    await tester.pumpAndSettle();
    expect(controller.current?.address, otherRoute.address);
    await tester.tap(find.byTooltip('设备管理'));
    await tester.pumpAndSettle();
    expect(find.text('我的灯具 (2)'), findsOneWidget);
    expect(find.text('LAN / BLE · B9F8'), findsOneWidget);
    expect(find.text('LAN 已连接 · B9F8'), findsOneWidget);
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant.desktop());
}
