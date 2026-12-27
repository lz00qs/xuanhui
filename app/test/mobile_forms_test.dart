// ignore: deprecated_member_use
import 'package:flutter/cupertino.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xuanhui_app/ble_views.dart';
import 'package:xuanhui_app/design.dart';
import 'package:xuanhui_app/lamp_connection.dart';
import 'package:xuanhui_app/lamp_controller.dart';
import 'package:xuanhui_app/management_sections.dart';

const _phones = TargetPlatformVariant({
  TargetPlatform.android,
  TargetPlatform.iOS,
});

Future<LampController> _show(
  WidgetTester tester,
  Widget Function(LampController) page,
) async {
  await tester.binding.setSurfaceSize(const Size(320, 568));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  final display = tester.binding.platformDispatcher;
  display.textScaleFactorTestValue = 2;
  addTearDown(display.clearTextScaleFactorTestValue);
  final c = LampController(const PanelPreferences(demo: true));
  addTearDown(c.dispose);
  await tester.pumpWidget(
    MaterialApp(
      theme: const DeskTokens().mobileTheme(),
      home: Scaffold(
        body: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 20),
          child: ListenableBuilder(listenable: c, builder: (_, _) => page(c)),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return c;
}

Future<void> _tap(WidgetTester tester, String text) async {
  final target = find.text(text).first;
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('手机读数优先利用整行空间，较长的数值整体换行', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: const DeskTokens().mobileTheme(),
        home: Scaffold(
          body: SizedBox(
            width: 294,
            child: readout([
              ('单槽分区容量上限', '1700 KiB'),
              ('已绑定设备的蓝牙地址', 'AA:BB:CC:DD:EE:FF'),
            ]),
          ),
        ),
      ),
    );
    final capacity = tester.getRect(find.text('单槽分区容量上限'));
    final size = tester.getRect(find.text('1700 KiB'));
    final address = tester.getRect(find.text('已绑定设备的蓝牙地址'));
    final value = tester.getRect(find.text('AA:BB:CC:DD:EE:FF'));
    expect(capacity.height, size.height);
    expect(capacity.center.dy, size.center.dy);
    expect(size.left - capacity.right, greaterThanOrEqualTo(12));
    expect(value.top - address.bottom, greaterThanOrEqualTo(4));
    expect(value.left, address.left);
    expect(value.height, capacity.height);
    expect(tester.takeException(), isNull);
  }, variant: _phones);

  testWidgets('小屏双倍字号下可改名、设置小数功率并回读亮度范围', (tester) async {
    final c = await _show(
      tester,
      (c) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          DeviceNameCard(c),
          PowerPage(c, onQuick: () {}),
        ],
      ),
    );
    await tester.enterText(find.byType(TextField).first, '阅读灯');
    await tester.pumpAndSettle();
    await _tap(tester, '保存名称');
    expect(c.current!.name, '阅读灯');
    final fields = find.descendant(
      of: find.byType(PowerPage),
      matching: find.byType(TextField),
    );
    await tester.enterText(fields.at(0), '25,5');
    await tester.enterText(fields.at(2), '3');
    await tester.pumpAndSettle();
    await _tap(tester, '保存并关灯');
    expect(c.current!.powerConfig?['full_mw'], 25500);
    expect(c.current!.light?.min, 3);
    expect(c.current!.light?.on, false);
    expect(tester.takeException(), isNull);
  }, variant: _phones);

  testWidgets('小屏双倍字号下展示供电、网络、维护热点、HomeKit 与固件', (tester) async {
    await _show(
      tester,
      (c) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          OverviewPage(c, connect: () {}),
          NetworkPage(c, onReconnect: () {}),
          HomeKitPage(c),
          FirmwarePage(c),
        ],
      ),
    );
    expect(find.text('供电详情'), findsOneWidget);
    expect(find.text('466-37-726'), findsOneWidget);
    expect(find.text('选择固件'), findsOneWidget);
    await _tap(tester, '扫描网络');
    await _tap(tester, 'Home_Main_2.4G');
    expect(
      tester.widget<TextField>(find.byType(TextField).first).controller?.text,
      'Home_Main_2.4G',
    );
    await _tap(tester, '离线维护热点');
    expect(find.text('热点密码'), findsOneWidget);
    expect(tester.takeException(), isNull);
  }, variant: _phones);

  testWidgets('重新选择相同 Wi-Fi 保留输入，切换网络后清空旧密码并收起列表', (tester) async {
    await _show(tester, (c) => NetworkPage(c, onReconnect: () {}));
    final password = tester.widget<SecretField>(find.byType(SecretField).first);
    await _tap(tester, '扫描网络');
    await _tap(tester, 'Studio_2.4G');
    password.controller.text = 'test-password';
    await _tap(tester, '扫描网络');
    await _tap(tester, 'Studio_2.4G');
    expect(password.controller.text, 'test-password');
    await _tap(tester, '扫描网络');
    await _tap(tester, 'Home_Main_2.4G');
    expect(password.controller.text, isEmpty);
    expect(find.text('Studio_2.4G'), findsNothing);
    expect(find.text('Home_Main_2.4G'), findsOneWidget);
  }, variant: _phones);

  testWidgets('手机蓝牙页可编辑备注，解除单个绑定须在对应平台弹窗确认', (tester) async {
    final c = await _show(
      tester,
      (c) => PairingCard(c, connection: BluetoothConnection(c)),
    );
    expect(find.text('启动配对'), findsOneWidget);
    expect(c.current!.pairedClients, hasLength(2));
    await _tap(tester, '备注');
    tester.view.viewInsets = FakeViewPadding(
      bottom: 250 * tester.view.devicePixelRatio,
    );
    addTearDown(tester.view.resetViewInsets);
    await tester.enterText(find.byType(TextFormField), '卧室手机');
    await tester.pumpAndSettle();
    await _tap(tester, '保存备注');
    tester.view.resetViewInsets();
    await tester.pumpAndSettle();
    expect(find.text('卧室手机'), findsOneWidget);
    await _tap(tester, '删除设备');
    final ios =
        Theme.of(tester.element(find.byType(PairingCard))).platform ==
        TargetPlatform.iOS;
    expect(
      find.byType(ios ? CupertinoAlertDialog : AlertDialog),
      findsOneWidget,
    );
    await _tap(tester, '取消');
    expect(c.current!.pairedClients, hasLength(2));
    await _tap(tester, '删除设备');
    await _tap(tester, '确认删除');
    expect(c.current!.pairedClients.values.single.name, 'Pixel 9');
    expect(tester.takeException(), isNull);
  }, variant: _phones);
}
