// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xuanhui_app/lamp_connection.dart';
import 'package:xuanhui_app/lamp_controller.dart';
import 'package:xuanhui_app/main.dart';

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
}
