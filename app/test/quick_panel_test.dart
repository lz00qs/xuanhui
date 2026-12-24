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

void main() {
  testWidgets('保持上次亮度，关灯时禁用滑杆', (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 246));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final controller = LampController(const PanelPreferences());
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

  testWidgets('保存 BLE 模式及模拟偏好', (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 420));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    PanelPreferences? saved;
    final controller = LampController(
      const PanelPreferences(),
      savePreferences: (preferences) async => saved = preferences,
    );
    await tester.pumpWidget(
      XuanHuiApp(controller: controller, useDesktopHost: false),
    );

    await tester.tap(find.text('连接偏好'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('仅 BLE'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存并返回控灯'));
    await tester.pumpAndSettle();

    expect(saved?.mode, LinkMode.ble);
    expect(saved?.demo, isTrue);
    expect(find.text('模拟 · BLE'), findsOneWidget);
    expect(find.text('62%'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('按选中设备保存功率与亮度', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1080, 720));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final controller = LampController(const PanelPreferences());
    await tester.pumpWidget(
      XuanHuiApp(controller: controller, useDesktopHost: false),
    );

    await tester.tap(find.byTooltip('设备管理'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('玄晖 · 卧室台灯'));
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
    await tester.binding.setSurfaceSize(const Size(360, 480));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final controller = LampController(const PanelPreferences());
    addTearDown(controller.dispose);
    final heights = <int>[];
    var showPreferences = false;
    late StateSetter update;

    await tester.pumpWidget(
      MaterialApp(
        theme: const DeskTokens(true).theme(),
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
    expect(collapsedHeight, 238);

    // Expand device dropdown
    await tester.tap(find.text('玄晖 · 书桌主灯'));
    await tester.pump();
    expect(heights.last, (contentHeight() - 0.01).ceil());
    expect(heights.last, greaterThan(collapsedHeight));

    // Switch to power-unset device
    await tester.tap(find.text('玄晖 · 卧室台灯'));
    await tester.pump();
    expect(heights.last, (contentHeight() - 0.01).ceil());
    final noticeHeight = heights.last;
    expect(noticeHeight, greaterThan(collapsedHeight));

    // Open connection preferences
    await tester.tap(find.text('连接偏好'));
    await tester.pump();
    expect(heights.last, (contentHeight() - 0.01).ceil());
    final prefsHeight = heights.last;

    // Toggle BLE + disable demo inside ConnectionPreferenceControls -> BLE notice appears
    await tester.tap(find.text('仅 BLE'));
    await tester.pump();
    await tester.tap(find.byType(DeskToggle));
    await tester.pump();
    expect(heights.last, (contentHeight() - 0.01).ceil());
    expect(heights.last, greaterThan(prefsHeight));
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant.desktop());

  testWidgets('模拟模式下不显示单条移除按钮，右键可跳转至本机连接偏好', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1080, 720));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final controller = LampController(const PanelPreferences());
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
    await tester.tap(find.text('前往本机连接偏好关闭模拟'));
    await tester.pumpAndSettle();

    expect(find.text('本机连接偏好与配置作用域'), findsOneWidget);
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
    await tester.tap(find.text('添加灯具 →'));
    await tester.pumpAndSettle();
    expect(find.byType(ManagementWindow), findsOneWidget);
    expect(find.text('添加玄晖灯具'), findsNothing);
    expect(hostCalls, contains('showManagement'));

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
    expect(find.text('本机连接偏好'), findsOneWidget);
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
    expect(tester.takeException(), isNull);
  });

  testWidgets('管理窗口移除冗余顶栏信息与快捷控灯入口，窄窗完整显示全部标签且支持顶栏拖动缩放', (tester) async {
    await tester.binding.setSurfaceSize(const Size(760, 480));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final actions = <String>[];
    final controller = LampController(const PanelPreferences());
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        theme: const DeskTokens(true).theme(),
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

    // All 5 device tabs stay fully visible inside the 760px minimum window width.
    for (final label in ['设备概览', '功率与亮度', '网络与维护', '智能家居', '固件更新']) {
      final tab = find.text(label);
      expect(tab, findsOneWidget);
      final rect = tester.getRect(tab);
      expect(rect.left, greaterThanOrEqualTo(248));
      expect(rect.right, lessThanOrEqualTo(760));
      expect(rect.top, greaterThanOrEqualTo(0));
      expect(rect.bottom, lessThanOrEqualTo(52));
    }

    // Dragging empty header space triggers window drag.
    final dragStart = const Offset(730, 26);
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

    // Switching to preferences keeps the unified 52px header without duplicating the title.
    await tester.tap(find.text('本机连接偏好'));
    await tester.pumpAndSettle();
    expect(find.text('本机连接偏好与配置作用域'), findsOneWidget);
    expect(
      tester.getRect(find.text('本机连接偏好与配置作用域')).bottom,
      lessThanOrEqualTo(52),
    );
    expect(tester.takeException(), isNull);
  });
}
