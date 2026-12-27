import 'package:flutter/gestures.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xuanhui_app/design.dart';
import 'package:xuanhui_app/desktop_controls.dart';
import 'package:xuanhui_app/lamp_connection.dart';
import 'package:xuanhui_app/lamp_controller.dart';
import 'package:xuanhui_app/main.dart';
import 'package:xuanhui_app/management.dart';

import 'routing_fixture.dart';

class _PanelRadio extends RoutingRadio {
  var state = const LampState(on: false, brightness: 54, cct: 4000);

  @override
  Future<LampState> read() async => state;

  @override
  Future<LampState> write({bool? on, int? brightness, int? cct}) async {
    writes++;
    return state = state.change(on: on, brightness: brightness, cct: cct);
  }
}

class _PowerRadio extends _PanelRadio {
  String reason = 'power_limit';

  @override
  Future<Json> manage(String endpoint, {Json? body, String? token}) async =>
      switch (endpoint) {
        'status' => {
          'device_id': routeMac,
          'admin_set': true,
          'authenticated': token == 'session',
          if (token == 'session') ...{
            'ble_bonds': 1,
            'lan_enabled': true,
            'developer': false,
          },
        },
        'login' => {'token': 'session'},
        'light' => {
          'on': state.on,
          'brightness': state.brightness,
          'version': state.version,
          'power': {'protocol': 'pd', 'reason': reason},
        },
        'pd' => {'state': 'inferred', 'selected_mv': 15000},
        _ => throw StateError(endpoint),
      };
}

void main() {
  test('本机偏好缺失、损坏或未明确开启模拟时，默认使用实机', () {
    expect(const PanelPreferences().demo, isFalse);
    for (final value in [
      null,
      '{',
      '{}',
      '{"demo":false}',
      '{"demo":"true"}',
    ]) {
      expect(PanelPreferences.decode(value).demo, isFalse, reason: value);
    }
    final legacy = PanelPreferences.decode('{"mode":"lan"}');
    expect(legacy.mode, LinkMode.lan);
    expect(legacy.demo, isFalse);
  });

  testWidgets('首次启动显示添加灯具引导，手动开启并保存后才使用模拟设备', (tester) async {
    String? saved;
    final controller = LampController(
      PanelPreferences.decode(null),
      savePreferences: (preferences) async => saved = preferences.encode(),
    );
    await tester.pumpWidget(
      XuanHuiApp(controller: controller, useDesktopHost: false),
    );
    await tester.pumpAndSettle();
    expect(find.text('未添加设备'), findsOneWidget);
    expect(find.text('在设备管理中添加灯具。'), findsOneWidget);
    await tester.tap(find.byTooltip('设备管理'));
    await tester.pumpAndSettle();
    expect(find.text('添加灯具').hitTestable(), findsWidgets);
    await tester.tap(find.byKey(const ValueKey(DevicePage.preferences)));
    await tester.pumpAndSettle();
    final toggle = find.byType(DeskToggle);
    expect(tester.widget<DeskToggle>(toggle).value, isFalse);
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(controller.devices, isEmpty);
    await tester.tap(find.text('保存设置'));
    await tester.pumpAndSettle();
    expect(controller.current?.demo, isTrue);
    expect(PanelPreferences.decode(saved).demo, isTrue);
  });

  testWidgets('系统使用浅色外观时，玄晖仍使用深色主题', (tester) async {
    tester.binding.platformDispatcher.platformBrightnessTestValue =
        Brightness.light;
    addTearDown(
      tester.binding.platformDispatcher.clearPlatformBrightnessTestValue,
    );
    await tester.pumpWidget(
      XuanHuiApp(
        controller: LampController(const PanelPreferences()),
        useDesktopHost: false,
      ),
    );
    final context = tester.element(find.byType(QuickPanel));
    expect(Theme.of(context).brightness, Brightness.dark);
    expect(
      Theme.of(context).scaffoldBackgroundColor,
      const DeskTokens().canvas,
    );
  });

  testWidgets('保持上次亮度，关灯时禁用滑杆', (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 246));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final controller = LampController(const PanelPreferences(demo: true));
    await tester.pumpWidget(
      XuanHuiApp(controller: controller, useDesktopHost: false),
    );

    final slider = find.byType(Slider).first;
    tester.widget<Slider>(slider).onChanged!(76);
    tester.widget<Slider>(slider).onChanged!(78);
    tester.widget<Slider>(slider).onChangeEnd!(78);
    await tester.pump(const Duration(milliseconds: 60));
    expect(find.text('78%'), findsOneWidget);

    await tester.tap(find.byTooltip('关闭灯光'));
    await tester.pump(const Duration(milliseconds: 60));
    expect(tester.widget<Slider>(slider).onChanged, isNull);
    expect(find.text('78%'), findsOneWidget);

    await tester.tap(find.byTooltip('开启灯光'));
    await tester.pump(const Duration(milliseconds: 60));
    expect(tester.widget<Slider>(slider).onChanged, isNotNull);
    expect(find.text('78%'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('蓝牙快捷面板关灯时只展示数值，开灯后才能调整亮度和色温', (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 246));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final radio = _PanelRadio();
    final controller = LampController(
      const PanelPreferences(demo: false, devices: [bleRoute]),
      bleLink: radio,
    );
    await tester.pumpWidget(
      XuanHuiApp(controller: controller, useDesktopHost: false),
    );
    await tester.pumpAndSettle();

    List<Slider> controls() =>
        tester.widgetList<Slider>(find.byType(Slider)).toList();
    expect(controller.linkLabel, 'BLE 已连接');
    expect(find.text('54%'), findsOneWidget);
    expect(find.text('4000 K'), findsOneWidget);
    expect(find.textContaining('预设'), findsNothing);
    expect(controls(), hasLength(2));
    for (final slider in controls()) {
      expect(slider.onChanged, isNull);
      expect(slider.onChangeEnd, isNull);
    }
    for (final slider in [
      find.byType(Slider).first,
      find.byType(Slider).last,
    ]) {
      await tester.drag(slider, const Offset(28, 0));
    }
    await tester.pumpAndSettle();
    expect(radio.writes, 0);
    await tester.tap(find.byTooltip('开启灯光'));
    await tester.pumpAndSettle();
    final enabled = controls();
    enabled.first.onChanged!(64);
    enabled.first.onChangeEnd!(64);
    await tester.pumpAndSettle();
    enabled.last.onChanged!(4700);
    enabled.last.onChangeEnd!(4700);
    await tester.pumpAndSettle();
    expect(radio.state.brightness, 64);
    expect(radio.state.cct, 4700);

    await tester.tap(find.byTooltip('关闭灯光'));
    await tester.pumpAndSettle();
    expect(find.text('64%'), findsOneWidget);
    expect(find.text('4700 K'), findsOneWidget);
    for (final slider in controls()) {
      expect(slider.onChanged, isNull);
      expect(slider.onChangeEnd, isNull);
    }
    // A late drag event from the previous frame must not edit an off lamp.
    enabled.first.onChangeEnd!(70);
    enabled.last.onChangeEnd!(3000);
    await tester.pumpAndSettle();
    expect(radio.writes, 4);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('蓝牙快捷面板使用匹配的供电报告，通用设置仅补充 PD 诊断', (tester) async {
    await tester.binding.setSurfaceSize(const Size(960, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final radio = _PowerRadio()
      ..state = const LampState(on: true, brightness: 54, version: 1);
    final c = LampController(
      const PanelPreferences(demo: false, devices: [bleRoute]),
      bleLink: radio,
    );
    await tester.pumpWidget(XuanHuiApp(controller: c, useDesktopHost: false));
    await tester.pumpAndSettle();
    expect(find.textContaining('蓝牙同步中'), findsOneWidget);
    expect(await c.loginBleManager('panel-test'), isTrue);
    await tester.pumpAndSettle();
    expect(find.text('供电限亮'), findsOneWidget);

    radio.state = const LampState(on: true, brightness: 44, version: 2);
    await c.refresh(details: true);
    await tester.pumpAndSettle();
    expect(find.text('供电限亮'), findsNothing);
    expect(c.current!.supply, isNull);
    expect(c.current!.supplySnapshot!.version, 1);
    radio.reason = 'board_fault';
    expect(await c.refreshManagement(), isTrue);
    await tester.pumpAndSettle();
    expect(find.text('灯光输出保护已触发'), findsOneWidget);
    await tester.tap(find.byTooltip('关闭灯光'));
    await tester.pumpAndSettle();
    expect(find.text('灯已关闭，保留亮度与色温'), findsOneWidget);
    expect(find.text('灯光输出保护已触发'), findsNothing);

    await tester.tap(find.byTooltip('设备管理'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('设备设置'));
    await tester.pumpAndSettle();
    for (final label in ['设备访问与开发', '局域网管理', '开发者模式', 'PD 状态', '15 V']) {
      expect(find.text(label), findsOneWidget);
    }
    for (final label in ['蓝牙设备管理', 'Wi-Fi 网络', '蓝牙绑定', '供电与限亮', '供电协议']) {
      expect(find.text(label), findsNothing);
    }
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('快捷连接偏好只修改连接方式，保留已开启的模拟模式', (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 420));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    PanelPreferences? saved;
    final controller = LampController(
      const PanelPreferences(demo: true),
      savePreferences: (preferences) async => saved = preferences,
    );
    await tester.pumpWidget(
      XuanHuiApp(controller: controller, useDesktopHost: false),
    );

    await tester.tap(find.text('连接偏好'));
    await tester.pumpAndSettle();
    expect(find.text('调试'), findsNothing);
    expect(find.text('模拟设备'), findsNothing);
    expect(find.byType(DeskToggle), findsNothing);
    await tester.tap(find.text('仅 BLE'));
    await tester.pumpAndSettle();
    expect(find.text('首次蓝牙配对'), findsNothing);
    await tester.tap(find.text('保存并返回控灯'));
    await tester.pumpAndSettle();

    expect(saved?.mode, LinkMode.ble);
    expect(saved?.demo, isTrue);
    expect(find.text('模拟 · BLE'), findsOneWidget);
    expect(find.text('62%'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('无法持久保存时保留连接偏好表单，并允许重试', (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 420));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    var attempts = 0;
    final controller = LampController(
      const PanelPreferences(),
      savePreferences: (_) async {
        if (++attempts == 1) throw StateError('test storage failure');
      },
    );
    await tester.pumpWidget(
      XuanHuiApp(controller: controller, useDesktopHost: false),
    );
    await tester.tap(find.text('连接偏好'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('仅 LAN'));
    await tester.pumpAndSettle();

    final save = find.text('保存并返回控灯').hitTestable();
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(find.text('已应用，但未能保存。请重试。'), findsOneWidget);
    expect(save, findsOneWidget);

    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(attempts, 2);
    expect(controller.preferences.mode, LinkMode.lan);
    expect(find.byType(QuickPanel), findsOneWidget);
    expect(find.byType(ConnectionPreferenceControls), findsNothing);
  });

  testWidgets('按选中设备保存功率与亮度', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1080, 720));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final controller = LampController(const PanelPreferences(demo: true));
    await tester.pumpWidget(
      XuanHuiApp(controller: controller, useDesktopHost: false),
    );

    await tester.tap(find.byTooltip('设备管理'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('玄晖 · 卧室台灯'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('设备设置'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('功率与亮度'));
    await tester.pumpAndSettle();
    final fields = find.byType(TextField);
    await tester.enterText(fields.at(0), '24.0');
    await tester.enterText(fields.at(1), '0.8');
    await tester.pump();
    await tester.tap(find.text('保存并关灯'));
    await tester.pumpAndSettle();

    expect(find.text('已保存，灯具已确认关闭'), findsOneWidget);
    expect(controller.current?.powerConfig?['full_mw'], 24000);
    expect(controller.current?.name, '玄晖 · 卧室台灯');
    expect(tester.takeException(), isNull);
  });

  testWidgets('快捷面板按实际内容上报高度且铺满底色', (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 480));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final controller = LampController(const PanelPreferences(demo: true));
    addTearDown(controller.dispose);
    final heights = <int>[];
    var showPreferences = false;
    late StateSetter update;

    await tester.pumpWidget(
      MaterialApp(
        theme: const DeskTokens().theme(),
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) {
              update = setState;
              return ListenableBuilder(
                listenable: controller,
                builder: (context, _) => QuickPanel(
                  controller: controller,
                  onManage: () {},
                  showPreferences: showPreferences,
                  onPreferences: (value) =>
                      update(() => showPreferences = value),
                  onResize: heights.add,
                ),
              );
            },
          ),
        ),
      ),
    );
    await tester.pump();

    double contentHeight() => tester
        .getSize(
          find.descendant(
            of: find.byType(SingleChildScrollView).first,
            matching: find.byType(Padding).first,
          ),
        )
        .height;

    expect(tester.getSize(find.byType(QuickPanel)).height, 480);
    expect(heights.last, (contentHeight() - 0.01).ceil());
    final collapsedHeight = heights.last;
    expect(collapsedHeight, inInclusiveRange(200, 248));
    expect(find.byTooltip('设备管理').hitTestable(), findsOneWidget);
    expect(find.text('连接偏好').hitTestable(), findsOneWidget);

    // Expand device dropdown
    await tester.tap(find.text('玄晖 · 书桌主灯'));
    await tester.pump();
    expect(heights.last, (contentHeight() - 0.01).ceil());
    expect(heights.last, greaterThan(collapsedHeight));

    // Switch to power-unset device
    await tester.tap(find.text('玄晖 · 卧室台灯'));
    await tester.pump();
    expect(heights.last, (contentHeight() - 0.01).ceil());
    expect(heights.last, lessThanOrEqualTo(248));
    expect(find.text('请在设备管理中设置功率。'), findsOneWidget);
    expect(find.byTooltip('设备管理').hitTestable(), findsOneWidget);

    // Offline lamp: keep both controls aligned without showing stale values.
    await tester.tap(find.text('玄晖 · 卧室台灯'));
    await tester.pump();
    await tester.tap(find.text('玄晖 · 客厅阅读灯'));
    await tester.pump();
    expect(find.text('离线'), findsOneWidget);
    expect(find.text('检查灯具电源和局域网。'), findsOneWidget);
    expect(find.text('—'), findsNWidgets(2));
    expect(tester.widgetList<Slider>(find.byType(Slider)), hasLength(2));
    expect(
      tester
          .widgetList<Slider>(find.byType(Slider))
          .every((slider) => slider.onChanged == null),
      isTrue,
    );
    expect(find.text('重试').hitTestable(), findsOneWidget);
    expect(find.byTooltip('设备管理').hitTestable(), findsOneWidget);
    expect(heights.last, collapsedHeight);

    // Real lamps need pairing instructions when switching to BLE.
    await controller.updatePreferences(LinkMode.automatic, false);
    await tester.pump();
    await tester.tap(find.text('连接偏好'));
    await tester.pump();
    expect(heights.last, (contentHeight() - 0.01).ceil());
    final prefsHeight = heights.last;

    await tester.tap(find.text('仅 BLE'));
    await tester.pump();
    expect(find.byType(DeskToggle), findsNothing);
    expect(find.text('首次蓝牙配对'), findsOneWidget);
    expect(heights.last, (contentHeight() - 0.01).ceil());
    expect(heights.last, greaterThan(prefsHeight));
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant.desktop());

  testWidgets('模拟灯具不可单独移除，右键可跳转至本机设置的独立调试区', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1080, 720));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final controller = LampController(const PanelPreferences(demo: true));
    await tester.pumpWidget(
      XuanHuiApp(controller: controller, useDesktopHost: false),
    );

    await tester.tap(find.byTooltip('设备管理'));
    await tester.pumpAndSettle();

    final demoCard = find.text('玄晖 · 书桌主灯').first;
    final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await gesture.addPointer(location: Offset.zero);
    addTearDown(gesture.removePointer);
    await gesture.moveTo(tester.getCenter(demoCard));
    await tester.pumpAndSettle();

    expect(find.byTooltip('移除灯具'), findsNothing);
    expect(await controller.remove(controller.current!), isFalse);
    expect(controller.devices.length, 4);

    await tester.tap(demoCard, buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    expect(find.text('模拟灯具不可单独移除'), findsOneWidget);
    await tester.tap(find.text('前往本机设置关闭模拟'));
    await tester.pumpAndSettle();

    expect(find.text('仅影响这台电脑，不会修改灯具配置。'), findsOneWidget);
    final connection = find.ancestor(
      of: find.text('连接方式'),
      matching: find.byType(DeskCard),
    );
    final debug = find.ancestor(
      of: find.text('模拟设备'),
      matching: find.byType(DeskCard),
    );
    expect(
      tester.getBottomLeft(connection).dy,
      lessThan(tester.getTopLeft(find.text('调试')).dy),
    );
    expect(
      tester.getBottomLeft(find.text('调试')).dy,
      lessThan(tester.getTopLeft(debug).dy),
    );
    expect(
      find.descendant(of: debug, matching: find.byType(DeskToggle)),
      findsOneWidget,
    );
    await tester.tap(find.byType(DeskToggle));
    await tester.pumpAndSettle();
    expect(controller.preferences.demo, isTrue);
    await tester.tap(find.text('保存设置'));
    await tester.pumpAndSettle();
    expect(controller.preferences.demo, isFalse);
    expect(controller.preferences.mode, LinkMode.automatic);
    expect(find.text('已保存'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('添加设备弹窗仅限管理窗口，切回顶栏快捷面板时立即销毁不残留', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1080, 720));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final hostCalls = <String>[];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(desktopChannel, (call) async {
      hostCalls.add(call.method);
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(desktopChannel, null));

    Future<void> sendFromHost(String method) async {
      final bytes = const StandardMethodCodec().encodeMethodCall(
        MethodCall(method),
      );
      await messenger.handlePlatformMessage(desktopChannel.name, bytes, (_) {});
    }

    final controller = LampController(const PanelPreferences(demo: false));
    await tester.pumpWidget(XuanHuiApp(controller: controller));
    await tester.pump();

    // QuickPanel with no devices never pops AddDialog directly; clicking CTA opens ManagementWindow.
    expect(find.byType(QuickPanel), findsOneWidget);
    expect(find.text('添加玄晖灯具'), findsNothing);
    await tester.tap(find.byTooltip('设备管理'));
    await tester.pumpAndSettle();
    expect(find.byType(ManagementWindow), findsOneWidget);
    expect(find.text('添加玄晖灯具'), findsNothing);
    expect(find.byType(TabBar), findsNothing);
    expect(
      hostCalls.where((method) => method == 'showManagement'),
      hasLength(1),
    );

    // Open AddDialog inside ManagementWindow.
    await tester.tap(find.text('添加灯具').first);
    await tester.pumpAndSettle();
    expect(find.text('添加玄晖灯具'), findsOneWidget);

    // Host switches back to QuickPanel (e.g. menu bar click or closing management window).
    await sendFromHost('openQuick');
    await tester.pump();
    expect(find.byType(QuickPanel), findsOneWidget);
    expect(find.byType(ManagementWindow), findsNothing);
    expect(find.text('添加玄晖灯具'), findsNothing);

    // Reopen ManagementWindow -> open AddDialog -> host switches to QuickPanel preferences.
    await tester.tap(find.byTooltip('设备管理'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('添加灯具').first);
    await tester.pumpAndSettle();
    expect(find.text('添加玄晖灯具'), findsOneWidget);

    await sendFromHost('openSettings');
    await tester.pump();
    expect(find.byType(QuickPanel), findsOneWidget);
    expect(find.text('连接偏好'), findsOneWidget);
    expect(find.text('模拟设备'), findsNothing);
    expect(find.text('添加玄晖灯具'), findsNothing);

    // Reopen ManagementWindow -> open AddDialog -> Escape closes dialog first, then ManagementWindow.
    await sendFromHost('openManagement');
    await tester.pumpAndSettle();
    await tester.tap(find.text('添加灯具').first);
    await tester.pumpAndSettle();
    expect(find.text('添加玄晖灯具'), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('添加玄晖灯具'), findsNothing);
    expect(find.byType(ManagementWindow), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byType(ManagementWindow), findsNothing);
    expect(find.byType(QuickPanel), findsOneWidget);
    expect(
      hostCalls.where(
        (method) => method == 'showManagement' || method == 'showQuick',
      ),
      [
        'showManagement',
        'showManagement',
        'showQuick',
        'showManagement',
        'showQuick',
      ],
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('macOS 的设置菜单在管理窗口内打开本机设置', (tester) async {
    await tester.binding.setSurfaceSize(const Size(960, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final hostCalls = <String>[];
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(desktopChannel, (call) async {
      hostCalls.add(call.method);
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(desktopChannel, null));

    Future<void> openFromMenu() async {
      final bytes = const StandardMethodCodec().encodeMethodCall(
        const MethodCall('openManagementSettings'),
      );
      await messenger.handlePlatformMessage(desktopChannel.name, bytes, (_) {});
      await tester.pumpAndSettle();
    }

    final controller = LampController(const PanelPreferences(demo: true));
    final address = controller.current!.address;
    await tester.pumpWidget(XuanHuiApp(controller: controller));
    await tester.pumpAndSettle();

    await openFromMenu();
    expect(find.byType(ManagementWindow), findsOneWidget);
    expect(find.byType(ConnectionPreferenceControls), findsOneWidget);
    expect(find.byType(TabBar), findsNothing);

    await tester.tap(find.byKey(ValueKey(address)));
    await tester.pumpAndSettle();
    expect(find.byType(TabBar), findsOneWidget);
    await tester.tap(find.text('添加灯具'));
    await tester.pumpAndSettle();
    expect(find.text('添加玄晖灯具'), findsOneWidget);

    await openFromMenu();
    expect(find.text('添加玄晖灯具'), findsNothing);
    expect(find.byType(ConnectionPreferenceControls), findsOneWidget);
    expect(find.byType(TabBar), findsNothing);
    expect(controller.current?.address, address);
    expect(hostCalls, isNot(contains('showQuick')));
    expect(
      hostCalls.where((method) => method == 'showManagement'),
      hasLength(2),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('最小管理窗口的灯具标签固定在右上方，标题栏可拖动和缩放', (tester) async {
    await tester.binding.setSurfaceSize(const Size(680, 440));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final actions = <String>[];
    final controller = LampController(const PanelPreferences(demo: true));
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        theme: const DeskTokens().theme(),
        home: Scaffold(
          body: ManagementWindow(
            controller: controller,
            onQuick: () {},
            windowAction: actions.add,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('玄晖控制台'), findsNothing);
    expect(find.textContaining('当前操作'), findsNothing);
    expect(find.textContaining('快捷控灯'), findsNothing);

    final preferences = find.byKey(const ValueKey(DevicePage.preferences));
    expect(tester.getRect(preferences).bottom, closeTo(440 - 12, 1));
    expect(tester.getRect(preferences).right, lessThanOrEqualTo(192));
    expect(appBuildName, isNotEmpty);
    final version = find.descendant(
      of: preferences,
      matching: find.text('v$appBuildName'),
    );
    final label = find.text(DevicePage.preferences.label);
    expect(
      tester.getCenter(version).dy,
      closeTo(tester.getCenter(label).dy, 1),
    );
    expect(
      tester.getTopLeft(version).dx,
      greaterThan(tester.getTopRight(label).dx),
    );

    final headerStatus = find.text(controller.linkLabel).first;
    expect(tester.getRect(headerStatus).right, closeTo(680 - 16, 1));

    final title = find.byKey(const ValueKey('management-title'));
    expect(tester.widget<Text>(title).data, controller.current!.name);
    final tabs = find.byType(TabBar);
    final tabRect = tester.getRect(tabs);
    expect(tabRect.left, closeTo(192, 1));
    expect(tabRect.top, closeTo(40, 1));

    final address = controller.current!.address;
    Finder content(DevicePage page) =>
        find.byKey(ValueKey<(String?, DevicePage)>((address, page)));
    final scrollable = find
        .descendant(
          of: content(DevicePage.overview),
          matching: find.byType(Scrollable),
        )
        .first;
    final position = tester.state<ScrollableState>(scrollable).position;
    expect(position.maxScrollExtent, greaterThan(0));
    position.jumpTo(position.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(tester.getRect(tabs), tabRect);

    for (final page in DevicePage.values.where(
      (p) => p != DevicePage.preferences,
    )) {
      final destination = find.byKey(ValueKey(page)).hitTestable();
      expect(destination, findsOneWidget);
      final rect = tester.getRect(destination);
      expect(rect.left, greaterThanOrEqualTo(192 + 20));
      expect(rect.right, lessThanOrEqualTo(680));
      expect(rect.top, greaterThan(40));
      expect(rect.bottom, lessThanOrEqualTo(tabRect.bottom));
      await tester.tap(destination);
      await tester.pumpAndSettle();
      expect(tester.widget<TabBar>(tabs).controller!.index, page.index);
    }
    expect(tester.widget<TabBar>(tabs).tabs, hasLength(2));
    expect(find.text('网络与维护'), findsNothing);
    for (final section in DeviceSetting.values) {
      final item = find.byKey(ValueKey(section));
      expect(tester.getRect(item).top, greaterThan(tabRect.bottom));
      await tester.tap(item);
      await tester.pumpAndSettle();
      expect(
        find.byKey(ValueKey<(String?, DeviceSetting)>((address, section))),
        findsOneWidget,
      );
      expect(
        tester.widget<TabBar>(tabs).controller!.index,
        DevicePage.settings.index,
      );
    }

    await tester.tap(preferences);
    await tester.pumpAndSettle();
    expect(tabs, findsNothing);
    expect(version.hitTestable(), findsOneWidget);
    expect(tester.widget<Text>(title).data, DevicePage.preferences.label);

    // Dragging empty header space triggers window drag.
    final dragStart = const Offset(400, 3);
    final gesture = await tester.startGesture(
      dragStart,
      kind: PointerDeviceKind.mouse,
      buttons: kPrimaryMouseButton,
    );
    await gesture.moveBy(const Offset(10, 0));
    await gesture.up();
    await tester.pump();
    expect(actions, contains('drag'));

    // Double-clicking empty header space triggers window maximize/zoom.
    await tester.tapAt(dragStart);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tapAt(dragStart);
    await tester.pump(const Duration(milliseconds: 250));
    expect(actions, contains('maximize'));

    expect(find.text('连接偏好'), findsOneWidget);
    expect(find.text('设备登录'), findsNothing);
    expect(tester.getRect(title).bottom, lessThanOrEqualTo(40));
    expect(tester.takeException(), isNull);

    final other = controller.devices[1];
    await tester.tap(find.byKey(ValueKey(other.address)));
    await tester.pumpAndSettle();
    expect(tester.widget<Text>(title).data, other.name);
    expect(
      tester.widget<TabBar>(tabs).controller!.index,
      DevicePage.overview.index,
    );
  });

  testWidgets('字号放大后设备设置分组自动换行且可用键盘选择', (tester) async {
    await tester.binding.setSurfaceSize(const Size(680, 440));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

    final controller = LampController(const PanelPreferences(demo: true));
    await tester.pumpWidget(
      XuanHuiApp(controller: controller, useDesktopHost: false),
    );
    await tester.tap(find.byTooltip('设备管理'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('设备设置'));
    await tester.pumpAndSettle();
    final homeKit = find.text('智能家居');
    final firmware = find.text('固件更新');
    expect(firmware.hitTestable(), findsOneWidget);
    Focus.of(tester.element(homeKit)).requestFocus();
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    expect(Focus.of(tester.element(firmware)).hasPrimaryFocus, isTrue);
    expect(firmware.hitTestable(), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(
      tester.widget<TabBar>(find.byType(TabBar)).controller!.index,
      DevicePage.settings.index,
    );
    expect(
      tester
          .widget<DeskButton>(
            find.byKey(const ValueKey(DeviceSetting.firmware)),
          )
          .accent,
      isTrue,
    );
    expect(tester.takeException(), isNull);
  });
}
