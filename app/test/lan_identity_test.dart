import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:xuanhui_app/lamp_connection.dart';

const _id = 'ac123456abcd';
const _other = 'ac123457abcd';
const _hostname = 'xuanhui-hub-abcd.local';

class _LampServer {
  _LampServer(this.server) {
    server.listen((request) async {
      final path = request.uri.path;
      final token = request.headers.value('X-XH-Session');
      requests.add((path, token));
      await request.drain<void>();
      request.response
        ..persistentConnection = keepAlive
        ..headers.contentType = ContentType.json
        ..write(
          jsonEncode({
            'project': 'xuanhui-hub',
            'model': 'XH-HUB-01',
            'hostname': _hostname,
            'device_id': ?deviceId,
            'device_name': name,
            'authenticated': token != null,
          }),
        );
      await request.response.close();
    });
  }

  final HttpServer server;
  final requests = <(String, String?)>[];
  String? deviceId = _id;
  String name = '书房灯';
  bool keepAlive = true;

  LanLamp connect({bool local = false}) {
    final host = local ? _hostname : server.address.address;
    final lamp = LanLamp(
      '$host:${server.port}',
      lookup: (_, {type = InternetAddressType.any}) async => [server.address],
    );
    addTearDown(lamp.close);
    return lamp;
  }

  static Future<_LampServer> start() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    return _LampServer(server);
  }
}

void main() {
  test('MAC 使用完整 12 位十六进制，旧记录可不含 ID，同名灯具独立保存', () {
    expect(parseDeviceId('AC123456ABCD'), _id);
    for (final value in [
      null,
      123,
      'abcd',
      'ac:12:34:56:ab:cd',
      'g1234567abcd',
    ]) {
      expect(parseDeviceId(value), isNull);
    }
    const prefs = PanelPreferences(
      devices: [
        SavedLamp('书房灯', '10.0.0.1', deviceId: _id),
        SavedLamp('书房灯', '10.0.0.2', deviceId: _other),
        SavedLamp('书房灯', '10.0.0.3'),
      ],
    );
    final saved = PanelPreferences.decode(prefs.encode());
    expect(saved.devices.map((d) => d.deviceId), [_id, _other, null]);
  });

  test('恢复 IP 记录先匿名校验完整 MAC，同一条连接可复用且允许改名', () async {
    final server = await _LampServer.start();
    final lamp = server.connect()
      ..rememberDeviceId(_id)
      ..restoreSession('token');
    expect((await lamp.status())['authenticated'], isTrue);
    server.name = '卧室灯';
    expect((await lamp.status())['device_name'], '卧室灯');
    expect(lamp.deviceId, _id);
    expect(server.requests, [
      ('/api/status', null),
      ('/api/status', 'token'),
      ('/api/status', 'token'),
    ]);
  });

  test('发现一次即绑定，换网后相同主机名、后四位与名称均不能替代完整 MAC', () async {
    final server = await _LampServer.start();
    final lamp = server.connect(local: true);
    await lamp.status();
    expect(lamp.deviceId, _id);
    lamp
      ..restoreSession('token')
      ..networkChanged();
    server.deviceId = _other;
    await expectLater(lamp.status(), throwsA(isA<LampException>()));
    expect(lamp.authenticated, isFalse);
    await expectLater(lamp.connect('password'), throwsA(isA<LampException>()));
    await expectLater(
      lamp.manage({'device_name': '卧室灯'}),
      throwsA(isA<LampException>()),
    );
    expect(lamp.deviceId, _id);
    expect(server.requests, everyElement(('/api/status', null)));
  });

  test('IP 不变但连接重建时重新核对身份，拒绝向新设备发送会话与写入', () async {
    final server = await _LampServer.start();
    server.keepAlive = false;
    final lamp = server.connect();
    await lamp.status();
    lamp.restoreSession('token');
    server.deviceId = _other;
    await expectLater(
      lamp.manage({'device_name': '卧室灯'}),
      throwsA(isA<LampException>()),
    );
    expect(server.requests, [('/api/status', null), ('/api/status', null)]);
    expect(lamp.authenticated, isFalse);
  });

  test('仅旧固件可省略 ID，首次取得后拒绝缺失或无效的 ID', () async {
    final server = await _LampServer.start();
    final lamp = server.connect();
    server.deviceId = null;
    await lamp.status();
    expect(lamp.deviceId, isNull);
    server.deviceId = 'abcd';
    await expectLater(lamp.status(), throwsA(isA<LampException>()));
    server.deviceId = _id;
    await lamp.status();
    expect(lamp.deviceId, _id);
    server.deviceId = null;
    await expectLater(lamp.status(), throwsA(isA<LampException>()));
    expect(lamp.deviceId, _id);
  });
}
