import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xuanhui_app/client_name.dart';
import 'package:xuanhui_app/native_panel.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  tearDown(() => messenger.setMockMethodCallHandler(desktopChannel, null));

  test('只读取当前系统设备名，重连时可读到改名结果', () async {
    var name = '  客厅的 MacBook Pro  ';
    messenger.setMockMethodCallHandler(desktopChannel, (call) async {
      expect(call.method, 'clientName');
      expect(call.arguments, isNull);
      return name;
    });
    expect(await readClientName(), '客厅的 MacBook Pro');
    name = '书房\r\n电脑\u0000A\u2028Plus\u202e';
    expect(await readClientName(), '书房 电脑 A Plus');
  });

  test('按 48 字节截取，不拆分多字节汉字、组合字符和表情', () async {
    var name = '灯' * 17;
    messenger.setMockMethodCallHandler(desktopChannel, (_) async => name);
    expect(await readClientName(), '灯' * 16);
    name = '${'a' * 44}💡Z';
    expect(await readClientName(), '${'a' * 44}💡');
    name = '${'a' * 46}e\u0301';
    expect(await readClientName(), 'a' * 46);
    name = '${'a' * 40} 👩‍💻';
    expect(await readClientName(), 'a' * 40);
  });

  test('平台缺失、获取失败、空白或无效值均跳过上报', () async {
    expect(await readClientName(), isNull);
    messenger.setMockMethodCallHandler(
      desktopChannel,
      (_) async => throw PlatformException(code: 'unavailable'),
    );
    expect(await readClientName(), isNull);
    for (final value in [null, 12, '', '　\u200b\n\u0000\u009f\u2029']) {
      messenger.setMockMethodCallHandler(desktopChannel, (_) async => value);
      expect(await readClientName(), isNull);
    }
  });
}
