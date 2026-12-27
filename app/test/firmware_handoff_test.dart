import 'dart:typed_data';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xuanhui_app/ble_update.dart';
import 'package:xuanhui_app/design.dart';
import 'package:xuanhui_app/lamp_connection.dart';
import 'package:xuanhui_app/lamp_controller.dart';
import 'package:xuanhui_app/management.dart';
import 'package:xuanhui_app/management_sections.dart';

import 'routing_fixture.dart';

// File parsing is exercised by ble_update_test.dart. Supply its result directly
// here so the route switch never opens a native picker or contacts a lamp.
class _Package extends Fake implements BlePackage {
  _Package({this.signed = true});

  @override
  String get name => signed ? 'release.xhota' : 'developer.bin';
  @override
  final String version = '1.2.3', image = '42' * 32;
  @override
  final bool signed;
  @override
  final bool dev = false;
  @override
  final bool appTest = false;
  @override
  final Uint8List uploadBytes = Uint8List(1125);
  @override
  final int size = 1024, slotRemaining = 1699 * 1024;
  @override
  final String verificationLabel = '已校验';
}

class _Controller extends LampController {
  _Controller()
    : super(
        const PanelPreferences(
          demo: false,
          devices: [lanRoute, bleRoute, otherRoute],
        ),
      );

  DesktopLamp? _active;
  @override
  DesktopLamp? get current => _active;

  final installs = <(String, String, bool)>[];
  bool lanRecovered = false;
  bool rollback = false;

  void show(
    SavedLamp route, {
    int capacity = 1700 * 1024,
    int image = 0x21,
    bool on = false,
    bool developer = false,
    bool hasOta = true,
  }) {
    _active = devices.singleWhere((lamp) => lamp.address == route.address)
      ..online = true
      ..light = LampState(on: on, brightness: 50)
      ..status = {
        'device_id': route.deviceId,
        'version': '1.0.0',
        'image': image.toRadixString(16) * 32,
        'slot': 'ota_0',
        'target': 'ota_1',
        'capacity': capacity,
        'signed_ota': true,
        'developer': developer,
        'dev_board': false,
        'valid': true,
      };
    _active!.session?.restoreSession('test');
    bleVersion = usingBle ? '1.0.0' : null;
    bleStatus = usingBle && hasOta
        ? BleStatus.decode(
            Uint8List(64)
              ..[0] = 1
              ..[3] = 0x10
              ..fillRange(28, 60, image)
              ..[60] = 1
              ..[62] = developer ? 3 : 0,
          )
        : null;
    notifyListeners();
  }

  @override
  Future<void> refresh({bool details = false, bool reconcile = false}) async {}

  @override
  Future<void> prepareFirmwareRoute() async {
    if (lanRecovered && usingBle) show(lanRoute, on: lamp!.on);
  }

  @override
  void togglePower() => fail('选包、弹出确认或取消时不应单独发送开关灯指令');

  @override
  Future<bool> installBle(BlePackage package, {bool turnOff = false}) async {
    installs.add(('BLE', package.name, turnOff));
    return true;
  }

  @override
  Future<bool> install(FirmwareImage firmware) async {
    installs.add(('LAN', firmware.name, false));
    if (rollback) {
      firmwareRun = FirmwareRun(
        current!,
        firmware,
        current!.status,
        UpdateStage.rollback,
        detail: '设备已回退到更新前的固件',
      );
      notifyListeners();
      return false;
    }
    return true;
  }
}

Future<_Controller> _open(
  WidgetTester tester,
  SavedLamp route, {
  bool on = false,
}) async {
  await tester.binding.setSurfaceSize(const Size(960, 640));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  final controller = _Controller()..show(route, on: on);
  addTearDown(controller.dispose);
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
  await tester.tap(find.text('固件更新'));
  await tester.pumpAndSettle();
  return controller;
}

Future<void> _selectPackage(WidgetTester tester) async {
  final picker = tester.widget<FirmwareFilePicker>(
    find.byType(FirmwareFilePicker),
  );
  picker.onSelected(FirmwareImage.fromPackage(_Package()));
  await tester.pumpAndSettle();
  expect(find.text('release.xhota'), findsOneWidget);
  expect(find.text('已校验'), findsOneWidget);
}

Finder get _install => find.widgetWithText(DeskButton, '安装并重启');

Future<void> _confirmDialog(WidgetTester tester) async {
  await tester.ensureVisible(_install);
  await tester.pumpAndSettle();
  await tester.tap(_install);
  await tester.pumpAndSettle();
  expect(find.text('确认安装固件？'), findsOneWidget);
}

Future<void> _answer(WidgetTester tester, String action) async {
  final button = find.descendant(
    of: find.byType(AlertDialog),
    matching: find.text(action),
  );
  await tester.tap(button);
  await tester.pumpAndSettle();
  expect(find.byType(AlertDialog), findsNothing);
}

Future<void> _checkStaleConfirmation(
  WidgetTester tester,
  _Controller c,
  String action,
) async {
  // A stale confirmation can be dismissed immediately or rejected on submit.
  if (find.byType(AlertDialog).evaluate().isNotEmpty) {
    await _answer(tester, action);
  }
  expect(c.installs, isEmpty);
  expect(c.lamp!.on, isTrue);
  expect(find.text('release.xhota'), findsOneWidget);
}

void main() {
  testWidgets(
    '手机从页底确认安装后能直接看到升级结果',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(360, 540));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final c = _Controller()
        ..show(lanRoute)
        ..rollback = true;
      addTearDown(c.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: const DeskTokens().mobileTheme(),
          home: Scaffold(
            body: SingleChildScrollView(
              child: ListenableBuilder(
                listenable: c,
                builder: (_, _) => FirmwarePage(c),
              ),
            ),
          ),
        ),
      );
      await _selectPackage(tester);
      await _confirmDialog(tester);
      await tester.tap(find.text('安装并重启').last);
      await tester.pumpAndSettle();
      expect(c.installs, hasLength(1));
      expect(find.text('设备已回滚').hitTestable(), findsOneWidget);
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.iOS,
    }),
  );

  testWidgets('LAN 与已绑定蓝牙共用设备固件页，显示相同的身份、版本、分区与校验信息', (tester) async {
    final c = await _open(tester, lanRoute);
    final page = tester.state(find.byType(FirmwarePage));
    for (final route in [lanRoute, bleRoute]) {
      c.show(route);
      await tester.pumpAndSettle();
      expect(tester.state(find.byType(FirmwarePage)), same(page));
      expect(find.text('蓝牙固件升级'), findsNothing);
      for (final label in [
        '分区信息与固件选择',
        '当前运行版本',
        '1.0.0',
        'ota_0 → ota_1',
        '1700 KiB',
        '客户端本地镜像校验',
        '选择固件',
      ]) {
        expect(find.text(label), findsOneWidget);
      }
      expect(find.textContaining('00:11:22:33:B9:F8'), findsOneWidget);
      expect(tester.widget<DeskButton>(_install).onPressed, isNull);
    }
  });

  testWidgets('同灯切换连接保留签名包并重新校验，换到同名同尾号另一盏灯清空选包', (tester) async {
    final controller = await _open(tester, bleRoute);
    await _selectPackage(tester);

    controller.show(lanRoute, capacity: 512);
    await tester.pumpAndSettle();
    expect(find.text('release.xhota'), findsOneWidget);
    expect(find.text('固件镜像超过目标分区容量'), findsOneWidget);
    expect(tester.widget<DeskButton>(_install).onPressed, isNull);
    controller.show(lanRoute);
    await tester.pumpAndSettle();
    expect(tester.widget<DeskButton>(_install).onPressed, isNotNull);

    controller.show(bleRoute, image: 0x42);
    await tester.pumpAndSettle();
    expect(find.text('release.xhota'), findsOneWidget);
    expect(find.text('设备已运行此镜像'), findsOneWidget);
    expect(tester.widget<DeskButton>(_install).onPressed, isNull);

    controller.show(otherRoute);
    await tester.pumpAndSettle();
    expect(find.text('release.xhota'), findsNothing);
    expect(tester.widget<DeskButton>(_install).onPressed, isNull);
    expect(controller.installs, isEmpty);
  });

  testWidgets('蓝牙更新服务不可用时禁止上传，连接恢复后可沿用同一份签名包', (tester) async {
    final c = await _open(tester, lanRoute);
    await _selectPackage(tester);
    c.show(bleRoute, hasOta: false);
    await tester.pumpAndSettle();
    expect(find.textContaining('未读取到蓝牙更新服务'), findsOneWidget);
    expect(tester.widget<DeskButton>(_install).onPressed, isNull);
    c.show(bleRoute);
    await tester.pumpAndSettle();
    expect(find.text('release.xhota'), findsOneWidget);
    expect(tester.widget<DeskButton>(_install).onPressed, isNotNull);
    expect(c.installs, isEmpty);
  });

  testWidgets('即使两种连接均报告开发者模式，未签名镜像也不随连接切换', (tester) async {
    final c = await _open(tester, lanRoute);
    c.show(lanRoute, developer: true);
    await tester.pumpAndSettle();
    final picker = tester.widget<FirmwareFilePicker>(
      find.byType(FirmwareFilePicker),
    );
    picker.onSelected(FirmwareImage.fromPackage(_Package(signed: false)));
    await tester.pumpAndSettle();
    expect(find.text('developer.bin'), findsOneWidget);
    expect(tester.widget<DeskButton>(_install).onPressed, isNotNull);
    c.show(bleRoute, developer: true);
    await tester.pumpAndSettle();
    expect(find.text('developer.bin'), findsNothing);
    expect(tester.widget<DeskButton>(_install).onPressed, isNull);
  });

  testWidgets('重启后已读到目标镜像，恢复蓝牙状态时不误报校验失败', (tester) async {
    final c = await _open(tester, bleRoute);
    await _selectPackage(tester);
    c.firmwareRun = FirmwareRun(
      c.current!,
      FirmwareImage.fromPackage(_Package()),
      c.current!.status,
      UpdateStage.reconnecting,
      progress: 0.99,
    );
    c.show(bleRoute, image: 0x42);
    await tester.pump(); // The reconnection spinner runs until the next status.
    expect(find.text('固件校验失败'), findsNothing);
    expect(find.text('设备已运行此镜像'), findsNothing);
    expect(tester.widget<DeskButton>(_install).onPressed, isNull);
    c.firmwareRun = null;
    c.show(bleRoute, image: 0x42);
    await tester.pumpAndSettle();
    expect(find.text('设备已运行此镜像'), findsOneWidget);
  });

  testWidgets('蓝牙升级使用统一进度，恢复 LAN 后保留结果，其他灯具不显示', (tester) async {
    final c = await _open(tester, bleRoute);
    final run = FirmwareRun(
      c.current!,
      FirmwareImage.fromPackage(_Package()),
      c.current!.status,
      UpdateStage.uploading,
      progress: 0.25,
    );
    c.operation = '正在蓝牙升级';
    c.updateFraction = run.progress;
    c.firmwareRun = run;
    c.show(bleRoute);
    await tester.pumpAndSettle();
    final progress = tester.widget<LinearProgressIndicator>(
      find.byType(LinearProgressIndicator),
    );
    expect(progress.value, 0.25);
    expect(find.text('取消传输'), findsOneWidget);
    expect(tester.widget<DeskButton>(_install).onPressed, isNull);
    c.operation = null;
    c.updateFraction = null;
    c.firmwareRun = run.next(UpdateStage.success, detail: '1.2.3 · ota_1 已验证');
    c.show(lanRoute);
    await tester.pumpAndSettle();
    expect(find.text('固件更新成功'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsNothing);
    c.show(otherRoute);
    await tester.pumpAndSettle();
    expect(find.text('固件更新成功'), findsNothing);
  });

  for (final ble in [true, false]) {
    final route = ble ? bleRoute : lanRoute;
    final mode = ble ? 'BLE' : 'LAN';
    testWidgets('$mode 开灯时也能选包，取消不关灯，明确确认后只在选定连接上安装一次', (tester) async {
      final c = await _open(tester, route, on: true);
      await _selectPackage(tester);
      await _confirmDialog(tester);
      expect(find.text('关灯并安装'), findsOneWidget);
      await _answer(tester, '取消');
      expect(c.installs, isEmpty);
      expect(c.lamp!.on, isTrue);
      expect(find.text('release.xhota'), findsOneWidget);
      await _confirmDialog(tester);
      await _answer(tester, '关灯并安装');
      expect(c.installs, [(mode, 'release.xhota', ble)]);
    });

    testWidgets('$mode 等待安装确认时切换连接，旧确认不会关灯或上传', (tester) async {
      final c = await _open(tester, route, on: true);
      await _selectPackage(tester);
      await _confirmDialog(tester);
      c.show(ble ? lanRoute : bleRoute, on: true);
      await tester.pumpAndSettle();
      await _checkStaleConfirmation(tester, c, '关灯并安装');
    });

    testWidgets('$mode 等待安装确认时被其他客户端开灯，旧确认不再授权关灯', (tester) async {
      final c = await _open(tester, route);
      await _selectPackage(tester);
      await _confirmDialog(tester);
      c.show(route, on: true);
      await tester.pumpAndSettle();
      await _checkStaleConfirmation(tester, c, '安装并重启');
    });
  }

  testWidgets('等待确认时从 BLE 切到 LAN 再回到原 BLE，旧确认仍然失效', (tester) async {
    final c = await _open(tester, bleRoute, on: true);
    final original = c.current;
    await _selectPackage(tester);
    await _confirmDialog(tester);
    c.show(lanRoute, on: true);
    await tester.pumpAndSettle();
    c.show(bleRoute, on: true);
    await tester.pumpAndSettle();
    expect(c.current, same(original));
    await _checkStaleConfirmation(tester, c, '关灯并安装');
  });

  testWidgets('安装前恢复 LAN 时按新连接确认，保留同一盏灯的签名包', (tester) async {
    final c = await _open(tester, bleRoute);
    await _selectPackage(tester);
    c.lanRecovered = true;
    await _confirmDialog(tester);
    expect(c.usingBle, isFalse);
    expect(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.textContaining('LAN'),
      ),
      findsOneWidget,
    );
    expect(c.installs, isEmpty);
    await _answer(tester, '安装并重启');
    expect(c.installs, [('LAN', 'release.xhota', false)]);
  });
}
