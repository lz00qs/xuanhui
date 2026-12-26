import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xuanhui_app/ble_link.dart';
import 'package:xuanhui_app/credential_store.dart';
import 'package:xuanhui_app/lamp_connection.dart';
import 'package:xuanhui_app/lamp_controller.dart';

const _prefs = PanelPreferences(
  demo: false,
  devices: [SavedLamp('甲', 'ble:A'), SavedLamp('乙', 'ble:B')],
);
const _lanPrefs = PanelPreferences(
  demo: false,
  devices: [SavedLamp('局域网', 'lamp.local')],
);
const _light = LampState(on: false, brightness: 37, version: 1);

class _Radio extends Fake implements BleLink, BleReconnectLink {
  _Radio() {
    addTearDown(values.close);
    addTearDown(drops.close);
  }
  final values = StreamController<LampState>.broadcast();
  final drops = StreamController<void>.broadcast();
  final attempts = <String>[], manual = <String>[];
  Completer<void>? gate;
  LampState mirror = _light;
  bool available = true, failRead = false;
  int writes = 0;

  @override
  bool connected = false;
  @override
  Stream<LampState> get states => values.stream;
  @override
  Stream<void> get disconnected => drops.stream;

  Future<LampState> _open(String id) async {
    await gate?.future;
    if (!available) throw const LampException('蓝牙不可用');
    connected = true;
    mirror = id == 'A' ? _light : _light.change(brightness: 78);
    return mirror;
  }

  @override
  Future<LampState> connect(
    String id, {
    void Function(BlePairingStep)? onPairing,
  }) {
    manual.add(id);
    return _open(id);
  }

  @override
  Future<LampState> reconnectKnown(String id) {
    attempts.add(id);
    return _open(id);
  }

  @override
  Future<void> disconnect() async => connected = false;

  void drop() {
    connected = false;
    drops.add(null);
  }

  @override
  Future<LampState> read() async {
    if (failRead) throw const LampException('回读失败');
    return mirror;
  }

  @override
  Future<LampState> write({bool? on, int? brightness, int? cct}) async {
    writes++;
    throw TimeoutException('写入未确认');
  }
}

class _MonitoredRadio extends _Radio implements BleManagementLink {
  final calls = <String>[];
  Completer<void>? readGate, managerGate;
  int reads = 0, scans = 0;

  @override
  Future<List<BlePeer>> scan() async {
    scans++;
    return [];
  }

  @override
  Future<LampState> read() async {
    reads++;
    await readGate?.future;
    return super.read();
  }

  @override
  bool get supportsManagement => true;

  @override
  Future<Json> manage(String endpoint, {Json? body, String? token}) async {
    calls.add(endpoint);
    await managerGate?.future;
    return switch (endpoint) {
      'status' => {'admin_set': true, 'authenticated': token != null},
      'login' => {'token': 'test'},
      'light' => {'on': false, 'brightness': 37, 'version': 1},
      _ => throw StateError(endpoint),
    };
  }
}

class _Lan extends LanLamp {
  _Lan(super.address);
  bool available = true;
  bool closed = false;
  int statuses = 0, logins = 0, changes = 0;
  Completer<void>? gate;

  @override
  void networkChanged() => changes++;

  @override
  void close() {
    closed = true;
    super.close();
  }

  @override
  Future<Json> status() async {
    statuses++;
    await gate?.future;
    if (!available) throw const SocketException('离线');
    return {'configured': true, 'authenticated': authenticated};
  }

  @override
  Future<LampState> connect(String password) async {
    logins++;
    restoreSession('new');
    return _light;
  }

  @override
  Future<LampState> read() async {
    if (!available) throw const SocketException('离线');
    return _light;
  }

  @override
  Future<void> logout({Duration? timeout}) async => clearSession();
}

void main() {
  testWidgets('BLE 漏通知时只回读状态镜像，前后台间隔不同，回到前台立即校准', (tester) async {
    final radio = _MonitoredRadio();
    final c = LampController(_prefs, bleLink: radio)..setVisible(true);
    await tester.pump();
    radio.mirror = const LampState(on: true, brightness: 65, version: 7);
    await tester.pump(const Duration(seconds: 24));
    expect(radio.reads, 0);
    await tester.pump(const Duration(seconds: 1));
    expect(c.lamp?.version, 7);
    expect(c.brightness, 65);
    expect(radio.reads, 1);
    c.setVisible(false);
    await tester.pump(const Duration(seconds: 74));
    expect(radio.reads, 1);
    await tester.pump(const Duration(seconds: 1));
    expect(radio.reads, 2);
    radio.mirror = const LampState(on: false, brightness: 55, version: 8);
    c.setVisible(true);
    await tester.pump();
    expect(radio.reads, 3);
    expect(c.lamp?.version, 8);
    expect(radio.calls, ['status']);
    expect(radio.attempts, ['A']);
    expect(radio.manual, isEmpty);
    expect(radio.writes, 0);
    c.dispose();
  });

  testWidgets('Mac 网络恢复提示立即回读，未收到断开事件时也能自动重连', (tester) async {
    final radio = _MonitoredRadio();
    final c = LampController(_prefs, bleLink: radio)..setVisible(true);
    await tester.pump();
    c.setVisible(false);
    radio.failRead = true;
    c.onNetworkChanged();
    c.onNetworkChanged();
    await tester.pump();
    expect(radio.reads, 1);
    expect(c.connected, isFalse);
    expect(radio.connected, isFalse);
    expect(radio.attempts, ['A']);
    radio.failRead = false;
    await tester.pump(const Duration(seconds: 2));
    expect(c.connected, isTrue);
    expect(radio.attempts, ['A', 'A']);
    expect(radio.manual, isEmpty);
    expect(radio.calls, ['status', 'status']);
    await c.disconnectBle();
    c.onNetworkChanged();
    c.setVisible(true);
    await tester.pump(const Duration(minutes: 3));
    expect(c.autoReconnectPaused, isTrue);
    expect(radio.reads, 1);
    expect(radio.attempts, hasLength(2));
    c.dispose();
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('BLE 定时回读不等待断线回调，失败后退避重连，不重放控灯指令', (tester) async {
    final radio = _MonitoredRadio();
    final c = LampController(_prefs, bleLink: radio)..setVisible(true);
    await tester.pump();
    radio.failRead = true;
    await tester.pump(const Duration(seconds: 25));
    expect(c.connected, isFalse);
    expect(radio.connected, isFalse);
    expect(radio.values.hasListener, isFalse);
    expect(radio.attempts, ['A']);
    radio.failRead = false;
    await tester.pump(const Duration(seconds: 2));
    expect(c.connected, isTrue);
    expect(radio.values.hasListener, isTrue);
    await tester.pump(const Duration(seconds: 25));
    expect(radio.reads, 2);
    expect(radio.writes, 0);
    expect(radio.manual, isEmpty);
    expect(radio.attempts, ['A', 'A']);
    c.dispose();
  });

  testWidgets('校准不覆盖更新的通知，慢读时不并发扫描，暂停后忽略迟到的失败', (tester) async {
    final radio = _MonitoredRadio()..readGate = Completer();
    final c = LampController(_prefs, bleLink: radio)..setVisible(true);
    await tester.pump();
    await tester.pump(const Duration(seconds: 25));
    radio.values.add(const LampState(on: true, brightness: 72, version: 9));
    await tester.pump();
    final scan = c.scanBle();
    await tester.pump(const Duration(seconds: 80));
    expect(radio.scans, 0);
    expect(radio.reads, 1);
    radio.readGate!.complete();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 30));
    await scan;
    expect(radio.scans, 1);
    expect(c.lamp?.version, 9);
    radio.readGate = Completer();
    await tester.pump(const Duration(seconds: 25));
    expect(radio.reads, 2);
    await c.disconnectBle();
    radio.failRead = true;
    radio.readGate!.complete();
    await tester.pump(const Duration(minutes: 2));
    expect(c.autoReconnectPaused, isTrue);
    expect(radio.attempts, ['A']);
    expect(c.error, isNull);
    c.dispose();
  });

  testWidgets('BLE 管理操作期间不校准，结束后恢复只读探测', (tester) async {
    final radio = _MonitoredRadio();
    final c = LampController(_prefs, bleLink: radio)..setVisible(true);
    await tester.pump();
    radio.managerGate = Completer();
    final login = c.loginBleManager('test');
    await tester.pump(const Duration(seconds: 90));
    expect(radio.reads, 0);
    expect(radio.calls, ['status', 'login']);
    radio.managerGate!.complete();
    await tester.pump();
    expect(await login, isTrue);
    await tester.pump(const Duration(seconds: 25));
    expect(radio.reads, 1);
    expect(radio.calls, ['status', 'login', 'status', 'light']);
    expect(c.adminAvailable, isTrue);
    c.dispose();
  });

  testWidgets('Android 后台断线立即尝试一次，失败后退避，手动断开终止重试', (tester) async {
    final radio = _Radio();
    final c = LampController(_prefs, bleLink: radio)..setVisible(true);
    await tester.pump();
    c.setVisible(false);
    expect(c.connected, isTrue);
    radio.available = false;
    radio.drop();
    await tester.pump();
    expect(radio.attempts, ['A', 'A']);
    await tester.pump(const Duration(milliseconds: 1999));
    expect(radio.attempts, hasLength(2));
    radio.available = true;
    await tester.pump(const Duration(milliseconds: 1));
    expect(c.connected, isTrue);
    await c.disconnectBle();
    radio.drop();
    await tester.pump(const Duration(minutes: 2));
    expect(radio.attempts, hasLength(3));
    expect(radio.writes, 0);
    c.dispose();
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('后台仅重连选中的 BLE，退避至 60 秒，前台和网络恢复立即唤醒', (tester) async {
    final radio = _Radio()..available = false;
    final c = LampController(_prefs, bleLink: radio)..setVisible(true);
    await tester.pump();
    c.setVisible(false);
    var attempts = 1;
    for (final delay in [2, 4, 8, 16, 32, 60, 60]) {
      await tester.pump(Duration(seconds: delay - 1));
      expect(radio.attempts, hasLength(attempts));
      await tester.pump(const Duration(seconds: 1));
      expect(radio.attempts, hasLength(++attempts));
    }
    c.setVisible(true);
    await tester.pump();
    expect(radio.attempts, hasLength(++attempts));
    radio.available = true;
    c.onNetworkChanged();
    await tester.pump();
    expect(c.connected, isTrue);
    expect(radio.attempts, hasLength(++attempts));
    expect(radio.attempts.toSet(), {'A'});
    expect(radio.manual, isEmpty);
    radio.values.add(const LampState(on: true, brightness: 37, version: 2));
    await tester.pump();
    c.previewBrightness(72);
    expect(c.brightness, 72);
    radio.drop();
    await tester.pump();
    expect(c.connected, isFalse);
    await tester.pump(const Duration(seconds: 2));
    expect(c.connected, isTrue);
    expect(c.brightness, 37);
    expect(radio.writes, 0);
    expect(radio.attempts, hasLength(++attempts));
    c.dispose();
  });

  testWidgets('BLE 主动断开仅限本设备，切换、改偏好和重启均保留，允许显式恢复', (tester) async {
    final radio = _Radio();
    var prefs = _prefs;
    LampController create() => LampController(
      prefs,
      bleLink: radio,
      savePreferences: (value) async =>
          prefs = PanelPreferences.decode(value.encode()),
    );
    var c = create()..setVisible(true);
    await tester.pump();
    await c.disconnectBle();
    expect(c.autoReconnectPaused, isTrue);
    expect(c.lightMessage, contains('已暂停自动重连'));
    expect(radio.values.hasListener, isFalse);
    c.select(c.devices.last);
    await tester.pump();
    expect(c.connected, isTrue);
    expect(c.autoReconnectPaused, isFalse);
    c.select(c.devices.first);
    await c.updatePreferences(LinkMode.ble, true);
    await c.updatePreferences(LinkMode.ble, false);
    c.onNetworkChanged();
    await c.refresh(details: true);
    await tester.pump(const Duration(minutes: 3));
    expect(radio.attempts, ['A', 'B']);
    c.dispose();
    c = create()..setVisible(true);
    await tester.pump(const Duration(minutes: 3));
    expect(c.connected, isFalse);
    expect(c.autoReconnectPaused, isTrue);
    expect(radio.attempts, ['A', 'B']);
    await c.reconnectBle();
    expect(c.connected, isTrue);
    expect(prefs.devices.first.paused, isFalse);
    expect(radio.attempts, ['A', 'B', 'A']);
    expect(radio.manual, isEmpty);
    c.dispose();
  });

  testWidgets('慢速自动重连不锁 UI，网络提示合并，切换或暂停后释放迟到的连接', (tester) async {
    for (final pause in [false, true]) {
      final radio = _Radio()..gate = Completer();
      final c = LampController(_prefs, bleLink: radio)..setVisible(true);
      await tester.pump();
      c.onNetworkChanged();
      c.onNetworkChanged();
      await tester.pump(const Duration(minutes: 2));
      expect(c.busy, isFalse);
      expect(c.linkLabel, '正在重连');
      expect(c.lightMessage, '正在恢复蓝牙连接，请稍候');
      expect(radio.attempts, ['A']);
      if (pause) {
        unawaited(c.disconnectBle());
      } else {
        c.select(c.devices.last);
      }
      await tester.pump();
      expect(radio.attempts, ['A']);
      radio.gate!.complete();
      await tester.pump();
      await tester.pump(const Duration(minutes: 2));
      expect(c.reconnecting, isFalse);
      expect(c.connected, !pause);
      expect(radio.connected, !pause);
      expect(radio.values.hasListener, !pause);
      expect(radio.attempts, pause ? ['A'] : ['A', 'B']);
      if (!pause) expect(c.brightness, 78);
      c.dispose();
    }
  });

  testWidgets('添加和手动重连中关闭应用，迟到的原生连接不能遗留 GATT 或监听', (tester) async {
    for (final add in [true, false]) {
      final radio = _Radio()..gate = Completer();
      final c = LampController(_prefs, bleLink: radio);
      if (add) {
        unawaited(c.addBle(const BlePeer('C', '丙')));
      } else {
        unawaited(c.reconnectBle());
      }
      await tester.pump();
      expect(radio.manual, add ? ['C'] : isEmpty);
      expect(radio.attempts, add ? isEmpty : ['A']);
      c.dispose();
      await tester.pump();
      radio.gate!.complete();
      await tester.pump();
      expect(radio.connected, isFalse);
      expect(radio.values.hasListener, isFalse);
      expect(radio.drops.hasListener, isFalse);
    }
  });

  testWidgets('BLE 拖动期间收到另一客户端关灯通知，丢弃待发送的亮度和色温', (tester) async {
    final radio = _Radio();
    final c = LampController(_prefs, bleLink: radio)..setVisible(true);
    addTearDown(c.dispose);
    await tester.pump();
    radio.values.add(const LampState(on: true, brightness: 37, version: 2));
    await tester.pump();
    c.previewBrightness(72);
    c.previewCct(4200);
    expect(c.brightness, 72);
    expect(c.cct, 4200);

    radio.values.add(
      const LampState(on: false, brightness: 38, cct: 3600, version: 3),
    );
    await tester.pump();
    expect(c.canAdjust, isFalse);
    expect(c.brightness, 38);
    expect(c.cct, 3600);
    c.commitBrightness(72);
    c.commitCct(4200);
    await tester.pump(const Duration(milliseconds: 500));
    expect(radio.writes, 0);
  });

  testWidgets('BLE 写超时且回读失败会释放 GATT，重连后不重放旧指令', (tester) async {
    final radio = _Radio();
    final c = LampController(_prefs, bleLink: radio)..setVisible(true);
    await tester.pump();
    radio.values.add(const LampState(on: true, brightness: 37, version: 2));
    await tester.pump();
    radio.failRead = true;
    c.commitBrightness(73);
    await tester.pump();
    expect(c.connected, isFalse);
    expect(radio.connected, isFalse);
    expect(radio.values.hasListener, isFalse);
    expect(radio.drops.hasListener, isFalse);
    radio.failRead = false;
    await tester.pump(const Duration(seconds: 2));
    expect(c.connected, isTrue);
    expect(c.brightness, 37);
    expect(radio.writes, 1);
    c.dispose();
  });

  testWidgets('LAN 后台低频探测、离线恢复，网络变化合并并复用原会话', (tester) async {
    final link = _Lan('lamp.local')..restoreSession('token');
    final c = LampController(_lanPrefs, createSession: (_) => link)
      ..setVisible(true);
    await tester.pump();
    expect(c.connected, isTrue);
    c.setVisible(false);
    link.available = false;
    await tester.pump(const Duration(seconds: 59));
    expect(link.statuses, 1);
    await tester.pump(const Duration(seconds: 1));
    expect(c.connected, isFalse);
    link.gate = Completer();
    c.onNetworkChanged();
    await tester.pump();
    c.onNetworkChanged();
    c.onNetworkChanged();
    await tester.pump(const Duration(seconds: 65));
    expect(link.statuses, 3);
    expect(c.busy, isFalse);
    link.available = true;
    link.gate!.complete();
    await tester.pump();
    await tester.pump(Duration.zero);
    expect(c.connected, isTrue);
    expect(link.statuses, 4);
    expect(link.changes, 2);
    expect(link.logins, 0);
    c.dispose();
  });

  testWidgets('切换设备时确认旧 LAN 请求已关闭，迟到会话失效不影响重新选中的灯具', (tester) async {
    final links = <_Lan>[];
    final c = LampController(
      const PanelPreferences(
        demo: false,
        devices: [SavedLamp('甲', 'a.local'), SavedLamp('乙', 'b.local')],
      ),
      createSession: (address) {
        final link = _Lan(address);
        links.add(link);
        return link;
      },
    );
    final old = links.first
      ..restoreSession('token')
      ..gate = Completer();
    c.setVisible(true);
    await tester.pump();
    c.select(c.devices.last);
    await tester.pump();
    expect(old.closed, isTrue);
    c.onNetworkChanged();
    c.select(c.devices.first);
    await tester.pump();
    old.clearSession();
    old.gate!.complete();
    await tester.pump();
    expect(c.current!.session!.sessionToken, 'token');
    expect(c.connected, isTrue);
    expect((c.current!.session! as _Lan).changes, 1);
    c.dispose();
  });

  testWidgets('LAN 主动退出持久化，保留密码且直到显式登录才恢复', (tester) async {
    var prefs = _lanPrefs;
    final store = MemoryCredentialStore();
    await store.write(
      'lamp.local',
      const DeviceSecret(password: 'secret', token: 'token'),
    );
    final links = <_Lan>[];
    LampController create() => LampController(
      prefs,
      credentialStore: store,
      createSession: (address) {
        final link = _Lan(address);
        links.add(link);
        return link;
      },
      savePreferences: (value) async =>
          prefs = PanelPreferences.decode(value.encode()),
    );
    var c = create()..setVisible(true);
    await tester.pump();
    expect(c.connected, isTrue);
    expect(await c.logout(), isTrue);
    expect((await store.read('lamp.local'))!.hasToken, isFalse);
    c.dispose();
    c = create()..setVisible(true);
    await tester.pump();
    c.onNetworkChanged();
    await c.refresh(details: true);
    await tester.pump(const Duration(minutes: 3));
    expect(c.current!.hasSavedPassword, isTrue);
    expect(c.connected, isFalse);
    expect(c.autoReconnectPaused, isTrue);
    expect(links.last.logins, 0);
    expect(await c.activateWithSavedPassword(c.current!), isTrue);
    expect(c.connected, isTrue);
    expect(prefs.devices.single.paused, isFalse);
    expect(links.last.logins, 1);
    c.dispose();
  });

  test('IP 记录用已保存主机名重解析 DHCP 地址，确认身份之前不发会话', () async {
    final previous = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() => HttpOverrides.global = previous);
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final sessions = <String?>[];
    const host = 'xuanhui-hub-12ab.local';
    var reported = 'xuanhui-hub-ffff.local';
    server.listen((request) async {
      sessions.add(request.headers.value('X-XH-Session'));
      request.response.write(
        jsonEncode({
          'project': 'xuanhui-hub',
          'model': 'XH-HUB-01',
          'hostname': reported,
        }),
      );
      await request.response.close();
    });
    final lamp =
        LanLamp(
            '192.0.2.1:${server.port}',
            lookup: (name, {type = InternetAddressType.any}) async {
              expect(name, host);
              expect(type, InternetAddressType.IPv4);
              return [InternetAddress.loopbackIPv4];
            },
          )
          ..rememberHost(host)
          ..restoreSession('token')
          ..networkChanged();
    addTearDown(lamp.close);
    await expectLater(lamp.status(), throwsA(isA<LampException>()));
    expect(sessions, [null]);
    reported = host;
    final identity = await lamp.status();
    expect(identity['hostname'], host);
    expect(sessions, [null, null, 'token']);
  });

  test('缓存 IP 被其他 HTTP 服务占用，下一次 LAN 重试重新解析且不泄露会话', () async {
    final previous = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() => HttpOverrides.global = previous);
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    const host = 'xuanhui-hub-37ab.local';
    final sessions = <String?>[];
    var lookups = 0;
    // Use one loopback listener for both services. Only a fresh lookup
    // routes the next probe to the simulated lamp.
    server.listen((request) async {
      sessions.add(request.headers.value('X-XH-Session'));
      if (lookups == 0) {
        request.response.statusCode = HttpStatus.serviceUnavailable;
      } else {
        request.response.write(
          jsonEncode({
            'project': 'xuanhui-hub',
            'model': 'XH-HUB-01',
            'hostname': host,
            'authenticated': sessions.last == 'token',
          }),
        );
      }
      await request.response.close();
    });
    final lamp = LanLamp(
      '$host:${server.port}',
      cachedIp: InternetAddress.loopbackIPv4.address,
      lookup: (name, {type = InternetAddressType.any}) async {
        expect(name, host);
        expect(type, InternetAddressType.IPv4);
        lookups++;
        return [InternetAddress.loopbackIPv4];
      },
    )..restoreSession('token');
    addTearDown(lamp.close);
    await expectLater(
      lamp.status(),
      throwsA(isA<LampException>().having((e) => e.status, 'HTTP', 503)),
    );
    expect(sessions, [null]);
    expect(lookups, 0);
    // No explicit network-change hint between successive status polls.
    final status = await lamp.status();
    expect(lookups, 1);
    expect(status['authenticated'], isTrue);
    expect(sessions, [null, null, 'token']);
  });
}
