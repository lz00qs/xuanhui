// ignore: deprecated_member_use
import 'package:flutter/cupertino.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xuanhui_app/design.dart';
import 'package:xuanhui_app/lamp_connection.dart';
import 'package:xuanhui_app/lamp_controller.dart';
import 'package:xuanhui_app/management_sections.dart';
import 'package:xuanhui_app/mobile.dart';

import 'routing_fixture.dart';

const _phones = TargetPlatformVariant({
  TargetPlatform.android,
  TargetPlatform.iOS,
});

class _PowerRadio extends RoutingRadio {
  var state = const LampState(on: true, brightness: 54, version: 1);
  var reason = 'none';
  var failDetails = false;
  var paired = false;
  int homeReads = 0;

  @override
  Future<LampState> read() async => state;

  @override
  Future<LampState> write({bool? on, int? brightness, int? cct}) async {
    return state = LampState(
      on: on ?? state.on,
      brightness: brightness ?? state.brightness,
      cct: cct ?? state.cct,
      version: state.version! + 1,
    );
  }

  @override
  Future<Json> manage(String endpoint, {Json? body, String? token}) async {
    if (endpoint == 'status') {
      return {
        ...await super.manage(endpoint, body: body, token: token),
        'lan_enabled': true,
        'homekit': true,
      };
    }
    if (endpoint == 'homekit' && body == null && token == 'radio') {
      homeReads++;
      return {
        'enabled': true,
        'online': true,
        'paired': paired,
        if (!paired) 'code': '123-45-678',
      };
    }
    if (endpoint == 'setup') {
      await Future<void>.delayed(const Duration(milliseconds: 100));
      throw const LampException('测试网络密码不正确', status: 409);
    }
    if (endpoint == 'light') {
      return {
        'on': state.on,
        'brightness': state.brightness,
        'cct_k': state.cct,
        'version': state.version,
        'power': {'protocol': 'pd', 'requested_mv': 15000, 'reason': reason},
      };
    }
    if (endpoint == 'pd') {
      if (failDetails) throw const LampException('供电详情读取失败');
      return {'selected_mv': 15000};
    }
    return super.manage(endpoint, body: body, token: token);
  }
}

Future<void> _mount(WidgetTester tester, LampController c) async {
  await tester.binding.setSurfaceSize(const Size(360, 800));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(
    MaterialApp(
      // ignore: deprecated_member_use
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      supportedLocales: const [Locale('zh', 'CN')],
      theme: const DeskTokens().mobileTheme(),
      home: MobileConsole(c),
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

Future<void> _back(WidgetTester tester) async {
  await tester.binding.handlePopRoute();
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('Android 两个滑杆在端点圆心外侧均可点按和起拖', (tester) async {
    final radio = _PowerRadio();
    final c = LampController(
      const PanelPreferences(
        demo: false,
        mode: LinkMode.ble,
        devices: [bleRoute],
      ),
      bleLink: radio,
    );
    await _mount(tester, c);
    // The RMX5060 renders the track from x=115.5 to x=1148.5 physical px.
    const ratio = 3.5;
    await tester.binding.setSurfaceSize(const Size(1264 / ratio, 2780 / ratio));
    await tester.pumpAndSettle();
    final sliders = find.byType(Slider);
    for (final (index, low, high) in [(0, 1, 100), (1, 2700, 5000)]) {
      int readback() => index == 0 ? radio.state.brightness : radio.state.cct;
      final slider = sliders.at(index);
      final y = tester.getCenter(slider).dy;
      final left = Offset(115 / ratio, y);
      final right = Offset(1149 / ratio, y);
      await tester.tapAt(left);
      await tester.pumpAndSettle();
      expect(readback(), low);
      await tester.tapAt(right);
      await tester.pumpAndSettle();
      expect(readback(), high);

      // Start both drags in the outer half of the visible thumb.
      final start = left - const Offset(8, 0);
      final end = right + const Offset(8, 0);
      await tester.dragFrom(end, start - end);
      await tester.pumpAndSettle();
      expect(readback(), low);
      await tester.dragFrom(start, end - start);
      await tester.pumpAndSettle();
      expect(readback(), high);
      final bounds = tester.getRect(slider);
      expect(bounds.left + 14, closeTo(115.5 / ratio, 0.01));
      expect(bounds.right - 14, closeTo(1148.5 / ratio, 0.01));
    }
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('蓝牙控灯只显示当前版本的供电报告，稳定后不再提示同步中', (tester) async {
    final radio = _PowerRadio();
    final c = LampController(
      const PanelPreferences(
        demo: false,
        mode: LinkMode.ble,
        devices: [bleRoute],
      ),
      bleLink: radio,
    );
    await _mount(tester, c);
    expect(find.text('BLE 已连接'), findsOneWidget);
    expect(find.text('灯已开启'), findsOneWidget);
    expect(await c.loginBleManager('test'), isTrue);
    await tester.pumpAndSettle();
    expect(find.text('PD 15 V 供电正常'), findsOneWidget);

    // An acknowledgement can change just the version, not the slider value.
    radio.state = const LampState(on: true, brightness: 54, version: 2);
    await c.refresh(details: true);
    await tester.pumpAndSettle();
    expect(c.current!.supplySnapshot!.version, 1);
    expect(find.text('PD 15 V 供电正常'), findsNothing);
    expect(find.text('灯已开启'), findsOneWidget);
    c.previewBrightness(40);
    await tester.pump();
    expect(find.text('正在同步灯具状态'), findsOneWidget);
    c.commitBrightness(40);
    await tester.pumpAndSettle();
    expect(find.text('灯已开启'), findsOneWidget);
    expect(find.textContaining('同步中'), findsNothing);

    for (final (reason, label) in [
      ('power_limit', '供电限亮'),
      ('board_fault', '灯光输出保护已触发'),
      ('stale', '灯已开启'),
    ]) {
      radio.reason = reason;
      expect(await c.refreshManagement(), isTrue);
      await tester.pumpAndSettle();
      expect(find.text(label), findsOneWidget);
    }
    radio.reason = 'none';
    radio.failDetails = true;
    expect(await c.refreshManagement(), isFalse);
    await tester.pumpAndSettle();
    expect(find.text('供电详情读取失败'), findsOneWidget);
    expect(find.text('PD 15 V 供电正常'), findsNothing);
    await _tap(tester, find.byTooltip('关灯'));
    expect(find.text('灯已关闭，保留亮度与色温'), findsOneWidget);
    await c.disconnectBle();
    await tester.pumpAndSettle();
    expect(find.text('已暂停自动重连，可手动连接'), findsOneWidget);
  }, variant: _phones);

  testWidgets('三页切换时顶栏与底栏图标避开安全区，放大标签不挤压图标', (tester) async {
    final c = LampController(const PanelPreferences(demo: false));
    await _mount(tester, c);
    final ios = isCupertinoLayout(tester.element(find.byType(MobileConsole)));
    final nav = find.byType(ios ? CupertinoTabBar : NavigationBar);
    final toolbar = find.byType(ios ? CupertinoNavigationBar : AppBar);
    final display = tester.binding.platformDispatcher;
    addTearDown(display.clearTextScaleFactorTestValue);
    addTearDown(tester.view.resetPadding);
    addTearDown(tester.view.resetViewPadding);
    for (final (size, top, bottom, side, scale) in [
      (const Size(390, 844), 47.0, ios ? 34.0 : 16.0, 0.0, 1.0),
      (const Size(320, 568), 20.0, ios ? 0.0 : 48.0, 0.0, 2.0),
      (const Size(844, 390), 0.0, 21.0, 47.0, 1.3),
      (const Size(320, 568), 20.0, 0.0, 0.0, 3.0),
    ]) {
      await tester.binding.setSurfaceSize(size);
      final ratio = tester.view.devicePixelRatio;
      tester.view.padding = tester.view.viewPadding = FakeViewPadding(
        top: top * ratio,
        bottom: bottom * ratio,
        left: side * ratio,
        right: side * ratio,
      );
      display.textScaleFactorTestValue = scale;
      await tester.pumpAndSettle();
      final icons = find.descendant(of: nav, matching: find.byType(Icon));
      final labels = find.descendant(of: nav, matching: find.byType(Text));
      for (final index in [1, 2, 0]) {
        await tester.tap(labels.at(index));
        await tester.pumpAndSettle();
        expect(find.text(['玄晖控制台', '我的设备', '固件升级'][index]), findsOneWidget);
        final bar = tester.getRect(nav);
        for (var i = 0; i < 3; i++) {
          final icon = tester.getRect(icons.at(i));
          final label = tester.getRect(labels.at(i));
          expect(icon.height, greaterThanOrEqualTo(24));
          expect(icon.top - bar.top, greaterThanOrEqualTo(8));
          expect(label.top - icon.bottom, greaterThanOrEqualTo(3.5));
          expect(bar.bottom - bottom - label.bottom, inInclusiveRange(4, 16));
          expect(icon.center.dx, closeTo(label.center.dx, 0.5));
          expect(
            icon.center.dx,
            closeTo(side + (size.width - 2 * side) * (i + .5) / 3, 0.5),
          );
        }
        final action = tester.getRect(
          find.descendant(of: toolbar, matching: find.byType(Icon)),
        );
        expect(action.top - top, greaterThanOrEqualTo(8));
        expect(
          tester.getRect(toolbar).bottom - action.bottom,
          greaterThanOrEqualTo(8),
        );
        expect(size.width - side - action.right, greaterThanOrEqualTo(8));
        expect(tester.takeException(), isNull);
      }
    }
  }, variant: _phones);

  testWidgets('小屏大字号下换行的图文按钮与提示图标仍留出间距', (tester) async {
    final c = LampController(const PanelPreferences(demo: false));
    await _mount(tester, c);
    await tester.binding.setSurfaceSize(const Size(320, 568));
    final display = tester.binding.platformDispatcher;
    addTearDown(display.clearTextScaleFactorTestValue);
    display.textScaleFactorTestValue = 3;
    await tester.pumpAndSettle();
    for (final title in ['扫描蓝牙灯具', '添加局域网灯具']) {
      final button = find.widgetWithText(DeskButton, title);
      final bounds = tester.getRect(button);
      final icon = tester.getRect(
        find.descendant(of: button, matching: find.byType(Icon)),
      );
      final label = tester.getRect(find.text(title));
      expect(icon.top - bounds.top, greaterThanOrEqualTo(8));
      expect(label.top - icon.bottom, greaterThanOrEqualTo(6));
      expect(bounds.bottom - label.bottom, greaterThanOrEqualTo(8));
    }
    display.textScaleFactorTestValue = 2;
    await _tap(tester, find.text('设备'));
    final noticeIcon = find.descendant(
      of: find.byType(Notice),
      matching: find.byType(Icon),
    );
    expect(
      tester.getCenter(noticeIcon).dy,
      closeTo(tester.getCenter(find.text('还没有灯具')).dy, 0.5),
    );
    expect(tester.takeException(), isNull);
  }, variant: _phones);

  testWidgets('大字号可完整显示灯具名称，切换箭头和色温按钮留在点击区域内', (tester) async {
    final c = LampController(const PanelPreferences(demo: true));
    await _mount(tester, c);
    await tester.binding.setSurfaceSize(const Size(320, 568));
    final display = tester.binding.platformDispatcher;
    display.textScaleFactorTestValue = 3;
    addTearDown(display.clearTextScaleFactorTestValue);
    await tester.pumpAndSettle();
    final title = find.text(c.current!.name);
    final picker = find.widgetWithText(TextButton, c.current!.name);
    final arrow = tester.getRect(
      find.descendant(of: picker, matching: find.byType(Icon)),
    );
    expect(tester.getSize(title).height, greaterThan(21 * 1.4 * 3));
    expect(arrow.left - tester.getRect(title).right, greaterThanOrEqualTo(6));
    expect(arrow.center.dy, closeTo(tester.getCenter(title).dy, 0.5));
    for (final name in ['暖光', '自然光', '冷光']) {
      final button = tester.getRect(find.widgetWithText(TextButton, name));
      final label = tester.getRect(find.text(name));
      expect(label.top - button.top, greaterThanOrEqualTo(8));
      expect(button.bottom - label.bottom, greaterThanOrEqualTo(8));
    }
    await _tap(tester, title);
    expect(find.text('切换灯具'), findsOneWidget);
    await _back(tester);
    expect(tester.takeException(), isNull);
  }, variant: _phones);

  testWidgets('手机首屏与控灯页的触控范围和无障碍标签', (tester) async {
    final c = LampController(const PanelPreferences(demo: false));
    await _mount(tester, c);
    final ios =
        Theme.of(tester.element(find.byType(MobileConsole))).platform ==
        TargetPlatform.iOS;
    Future<void> check() async {
      await expectLater(
        tester,
        meetsGuideline(ios ? iOSTapTargetGuideline : androidTapTargetGuideline),
      );
      await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
    }

    await check();
    await _tap(tester, find.text('体验模拟设备'));
    await check();
  }, variant: _phones);

  testWidgets('LAN 触发输出保护并关灯后仍显示故障，恢复后清除', (tester) async {
    final rig = RoutingFixture();
    final c = await rig.start(devices: const [lanRoute]);
    await _mount(tester, c);
    rig.lanState = LampState.fromJson({
      'on': false,
      'brightness': 100,
      'output': {'state': 'board_fault', 'en': false, 'active': false},
      'power': {
        'pd_state': 'inferred',
        'web_start_ready': false,
        'pwm_cap_counts': 8192,
      },
    });
    await c.refresh();
    await tester.pumpAndSettle();
    expect(c.canToggle, isFalse);
    expect(find.text('灯光输出保护已触发'), findsOneWidget);
    expect(find.text('当前供电条件暂不可开灯'), findsNothing);
    rig.lanState = const LampState(on: false, brightness: 100);
    await c.refresh();
    await tester.pumpAndSettle();
    expect(c.canToggle, isTrue);
    expect(find.text('灯光输出保护已触发'), findsNothing);
    expect(find.text('灯已关闭，保留亮度与色温'), findsOneWidget);
  }, variant: _phones);

  testWidgets('蓝牙保护关灯时只采信匹配当前版本的故障回读', (tester) async {
    final radio = _PowerRadio()
      ..state = const LampState(on: false, brightness: 90, version: 1)
      ..reason = 'board_fault';
    final c = LampController(
      const PanelPreferences(
        demo: false,
        mode: LinkMode.ble,
        devices: [bleRoute],
      ),
      bleLink: radio,
    );
    await _mount(tester, c);
    expect(await c.loginBleManager('test'), isTrue);
    await tester.pumpAndSettle();
    expect(find.text('灯光输出保护已触发'), findsOneWidget);
    radio.state = const LampState(on: false, brightness: 90, version: 2);
    await c.refresh(details: true);
    await tester.pumpAndSettle();
    expect(find.text('灯光输出保护已触发'), findsNothing);
  }, variant: _phones);

  testWidgets('蓝牙智能家居页跟踪外部配对，退入后台和离开页面后停止读取', (tester) async {
    final radio = _PowerRadio();
    final c = LampController(
      const PanelPreferences(
        demo: false,
        mode: LinkMode.ble,
        devices: [bleRoute],
      ),
      bleLink: radio,
    );
    await _mount(tester, c);
    expect(await c.loginBleManager('test'), isTrue);
    await tester.pumpAndSettle();
    await _tap(tester, find.text('设备'));
    await _tap(tester, find.text('智能家居'));
    expect(find.text('123-45-678'), findsOneWidget);
    radio.paired = true;
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    expect(find.text('123-45-678'), findsNothing);
    expect(find.text('已配对'), findsOneWidget);
    final reads = radio.homeReads;
    c.setVisible(false);
    radio.paired = false;
    await tester.pump(const Duration(seconds: 6));
    expect(radio.homeReads, reads);
    c.setVisible(true);
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    expect(find.text('123-45-678'), findsOneWidget);
    await _back(tester);
    final before = radio.homeReads;
    await tester.pump(const Duration(seconds: 6));
    expect(radio.homeReads, before);
  }, variant: _phones);

  testWidgets('LAN 灯态轮询后仍能看到网络保存错误，主动刷新详情清除提示', (tester) async {
    final c = await RoutingFixture().start(devices: const [lanRoute]);
    await _mount(tester, c);
    await _tap(tester, find.text('设备'));
    await _tap(tester, find.text('网络'));
    await tester.enterText(find.byType(TextField).first, 'QA_Lab');
    await _tap(tester, find.text('保存并连接 →'));
    final error = find.text('测试网络密码不正确');
    expect(error.hitTestable(), findsOneWidget);
    for (var i = 0; i < 3; i++) {
      await tester.pump(c.pollInterval);
      await tester.pumpAndSettle();
      expect(error.hitTestable(), findsOneWidget);
    }
    await c.refresh(details: true);
    await tester.pumpAndSettle();
    expect(error, findsNothing);
  }, variant: _phones);

  testWidgets('网络表单底部提交失败时显示操作提示，返回编辑时不反复跳转', (tester) async {
    final c = LampController(
      const PanelPreferences(
        demo: false,
        mode: LinkMode.ble,
        devices: [bleRoute],
      ),
      bleLink: _PowerRadio(),
    );
    await _mount(tester, c);
    await tester.binding.setSurfaceSize(const Size(320, 568));
    expect(await c.loginBleManager('test'), isTrue);
    await tester.pumpAndSettle();
    await _tap(tester, find.text('设备'));
    await _tap(tester, find.text('网络'));
    await tester.enterText(find.byType(TextField).first, 'QA_Lab');
    final submit = find.text('保存并连接 →');
    final error = find.text('测试网络密码不正确');
    await _tap(tester, submit);
    await tester.pump(const Duration(milliseconds: 150));
    await tester.pumpAndSettle();
    expect(error.hitTestable(), findsOneWidget);
    expect(find.text('QA_Lab'), findsOneWidget);
    await tester.ensureVisible(submit);
    await tester.binding.setSurfaceSize(const Size(320, 570));
    await tester.pumpAndSettle();
    expect(error.hitTestable(), findsNothing);
    expect(submit.hitTestable(), findsOneWidget);
  }, variant: _phones);

  testWidgets('小屏放大字号且键盘打开时可重新登录局域网灯具', (tester) async {
    final rig = RoutingFixture();
    final c = await rig.start(devices: const [lanRoute]);
    await _mount(tester, c);
    await tester.binding.setSurfaceSize(const Size(320, 568));
    final display = tester.binding.platformDispatcher;
    display.textScaleFactorTestValue = 2;
    addTearDown(display.clearTextScaleFactorTestValue);
    await tester.pumpAndSettle();
    await _tap(tester, find.text('设备'));
    await _tap(tester, find.text('设备概览'));
    await _tap(tester, find.text('退出登录'));
    await _tap(tester, find.text('忘记已保存密码'));
    await _tap(tester, find.text('登录设备'));
    tester.view.viewInsets = FakeViewPadding(
      bottom: 246 * tester.view.devicePixelRatio,
    );
    addTearDown(tester.view.resetViewInsets);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, 'test');
    await _tap(tester, find.text('登录并管理'));
    expect(c.adminAvailable, isTrue);
    expect(tester.takeException(), isNull);
  }, variant: _phones);

  testWidgets('手机可从首屏体验控灯，切换灯具并访问全部管理页', (tester) async {
    final c = LampController(const PanelPreferences(demo: false));
    await _mount(tester, c);
    final ios =
        Theme.of(tester.element(find.byType(MobileConsole))).platform ==
        TargetPlatform.iOS;
    expect(find.byType(ios ? CupertinoTabBar : NavigationBar), findsOneWidget);
    await _tap(tester, find.text('体验模拟设备'));
    expect(find.byType(ios ? CupertinoSlider : Slider), findsNWidgets(2));
    await _tap(tester, find.text('冷光'));
    expect(c.cct, 5000);
    await _tap(tester, find.text(c.current!.name));
    await _tap(tester, find.text('玄晖 · 卧室台灯'));
    expect(c.current!.powerUnset, isTrue);
    await _tap(tester, find.text('设置功率与亮度'));
    expect(find.byType(PowerPage), findsOneWidget);
    await _back(tester);
    await _tap(tester, find.text(c.current!.name));
    await _tap(tester, find.text('玄晖 · 书桌主灯'));
    await _tap(tester, find.text('设备'));
    for (final (label, type) in const [
      ('设备概览', OverviewPage),
      ('通用', DeviceNameCard),
      ('蓝牙', BluetoothConnection),
      ('网络', NetworkPage),
      ('功率与亮度', PowerPage),
      ('智能家居', HomeKitPage),
    ]) {
      await _tap(tester, find.text(label));
      expect(find.byType(type), findsOneWidget);
      await _back(tester);
    }
    await _tap(tester, find.text('固件更新'));
    expect(find.byType(FirmwarePage), findsOneWidget);
    await _tap(tester, find.byTooltip('本机设置'));
    await _tap(tester, find.text('模拟设备'));
    expect(c.preferences.demo, isFalse);
    await _back(tester);
    expect(find.text('添加灯具'), findsOneWidget);
    expect(tester.takeException(), isNull);
  }, variant: _phones);

  testWidgets('手机按灯具合并连接，可单独移除并恢复自动模式', (tester) async {
    final c = await RoutingFixture().start();
    await _mount(tester, c);
    await _tap(tester, find.text('设备'));
    expect(find.byTooltip('移除连接'), findsOneWidget);
    await _tap(tester, find.byTooltip('移除连接'));
    await _tap(tester, find.text('蓝牙连接'));
    await _tap(tester, find.text('移除'));
    expect(c.devices.single.address, lanRoute.address);
    expect(c.canReusePassword(c.current!), isTrue);
    await _tap(tester, find.byTooltip('本机设置'));
    await _tap(tester, find.text('仅 BLE'));
    await _back(tester);
    expect(find.byTooltip('移除连接'), findsOneWidget);
    await _tap(tester, find.text('设备概览'));
    await _tap(tester, find.text('切换到自动模式'));
    expect(c.missingRoute, isFalse);
    expect(c.connected, isTrue);
    expect(tester.takeException(), isNull);
  }, variant: _phones);
}
