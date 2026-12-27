import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xuanhui_app/discovery.dart';
import 'package:xuanhui_app/native_panel.dart';

void main() {
  testWidgets(
    'iOS 和 macOS 使用 Bonjour，过滤非玄晖主机并合并重复服务',
    (tester) async {
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(desktopChannel, (call) async {
        expect(call.method, 'discoverLan');
        return [
          {'host': 'printer.local.', 'port': 80, 'name': '打印机'},
          {'host': 'XuanHui-Hub-F0A2.local.', 'port': 80},
          {'host': 'xuanhui-hub-f0a2.local', 'port': 80, 'name': '书灯 F0A2'},
          {'host': 'xuanhui-hub.local.', 'port': 8080, 'name': '玄晖'},
        ];
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(desktopChannel, null),
      );
      final result = await discoverLanLamps();
      expect(result.map((item) => item.address), [
        'xuanhui-hub-f0a2.local',
        'xuanhui-hub.local:8080',
      ]);
      expect(result.first.name, '书灯 F0A2');
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.iOS,
      TargetPlatform.macOS,
    }),
  );

  testWidgets('Android 使用 NSD 返回的 IPv4 和端口，重叠请求共用一次发现', (tester) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    final calls = <(String, Object?)>[];
    messenger.setMockMethodCallHandler(desktopChannel, (call) async {
      calls.add((call.method, call.arguments));
      if (call.method == 'setMulticastEnabled') return null;
      return [
        {'host': '192.0.2.7', 'port': 8080, 'name': '玄晖 F0A2'},
        {'host': '192.0.2.9', 'port': 65536, 'name': '无效'},
        {'host': 'printer.local.', 'port': 80, 'name': '无效'},
      ];
    });
    addTearDown(() => messenger.setMockMethodCallHandler(desktopChannel, null));
    final scans = await Future.wait([discoverLanLamps(), discoverLanLamps()]);
    expect(calls, [
      ('setMulticastEnabled', true),
      ('discoverLan', null),
      ('setMulticastEnabled', false),
    ]);
    for (final result in scans) {
      expect(result.single.address, '192.0.2.7:8080');
      expect(result.single.ip, '192.0.2.7');
    }
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('Android 多播锁获取或释放失败时仍保留 NSD 结果', (tester) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    final locks = <bool>[];
    messenger.setMockMethodCallHandler(desktopChannel, (call) async {
      if (call.method == 'setMulticastEnabled') {
        locks.add(call.arguments as bool);
        if (locks.length != 2) throw PlatformException(code: 'multicast');
        return null;
      }
      expect(call.method, 'discoverLan');
      return [
        {'host': '192.0.2.7', 'port': 80, 'name': '玄晖 F0A2'},
      ];
    });
    addTearDown(() => messenger.setMockMethodCallHandler(desktopChannel, null));
    for (var i = 0; i < 2; i++) {
      expect((await discoverLanLamps()).single.address, '192.0.2.7');
    }
    expect(locks, [true, true, false]);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));
}
