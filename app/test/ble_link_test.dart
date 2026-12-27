import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart'
    show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter_test/flutter_test.dart';
import 'package:universal_ble/universal_ble.dart';
import 'package:xuanhui_app/ble_link.dart';
import 'package:xuanhui_app/lamp_connection.dart';

const _id = 'aa:bb:cc:dd:ee:ff';
const _read = CharacteristicProperty.read;
const _write = CharacteristicProperty.write;

Uint8List _state(int version, {int brightness = 60}) {
  final bytes = Uint8List.fromList([
    1,
    brightness,
    0xa0,
    0x0f,
    ...List.filled(8, 0),
  ]);
  ByteData.sublistView(bytes).setUint64(4, version, Endian.little);
  return bytes;
}

class _Radio extends UniversalBlePlatform {
  final calls = <String>[];
  final responses = <Uint8List>[];
  final pairing = <Uint8List>[];
  final requested = Completer<void>();
  bool deny = false;
  Object? pairingReadError, disconnectError;
  final packets = <Uint8List>[];
  final targets = <String>[];
  var available = AvailabilityState.poweredOn;
  final adapterQueried = Completer<void>();
  var bonded = true, legacy = false, online = false;
  var identity = 'XH-HUB-01/1';
  var frame = _state(1);
  int bondChecks = 0;
  final checkedBond = Completer<void>();
  bool rejectNotify = false;
  bool controlReadback = false;
  bool permitted = true, rejectUnsubscribe = false;
  bool? closeOnDetach;
  bool? nativeRetry;
  bool stale = false, rejectRefresh = false;
  int? reject;
  Object? writeError;
  Completer<void>? writeGate;

  @override
  Future<bool> hasPermissions({bool withAndroidFineLocation = false}) async =>
      permitted;

  @override
  Future<void> requestPermissions({
    bool withAndroidFineLocation = false,
  }) async {
    calls.add('permissions');
  }

  @override
  Future<AvailabilityState> getBluetoothAvailabilityState() async {
    if (!adapterQueried.isCompleted) adapterQueried.complete();
    return available;
  }

  @override
  Future<void> startScan({
    ScanFilter? scanFilter,
    PlatformConfig? platformConfig,
  }) async {
    expect(scanFilter?.withServices, [BleProtocol.service]);
    expect(scanFilter?.connectableOnly, isTrue);
    calls.add('scan');
    for (final name in [null, '玄晖', '']) {
      updateScanResult(
        BleDevice(deviceId: _id, name: name, services: [BleProtocol.service]),
      );
    }
    updateScanResult(BleDevice(deviceId: 'filtered', name: '玄晖'));
  }

  @override
  Future<void> stopScan() async => calls.add('stop');

  @override
  Future<void> connect(
    String deviceId, {
    Duration? connectionTimeout,
    bool autoConnect = false,
    ConnectionPlatformConfig? platformConfig,
  }) async {
    targets.add(deviceId);
    nativeRetry = autoConnect;
    closeOnDetach = platformConfig?.android?.closeGattOnDetach;
    calls.add('connect');
    online = true;
    updateConnection(deviceId, true);
  }

  @override
  Future<BleConnectionState> getConnectionState(String deviceId) async =>
      online ? BleConnectionState.connected : BleConnectionState.disconnected;

  @override
  Future<void> disconnect(String deviceId) async {
    calls.add('disconnect');
    online = false;
    updateConnection(deviceId, false);
    if (disconnectError case final error?) throw error;
  }

  @override
  Future<bool> isPaired(String deviceId) async {
    bondChecks++;
    if (!checkedBond.isCompleted) checkedBond.complete();
    return bonded;
  }

  @override
  Future<bool> pair(String deviceId) async {
    calls.add('pair');
    return bonded = true;
  }

  @override
  Future<List<BleService>> discoverServices(
    String deviceId,
    bool withDescriptors, {
    DiscoverServicesPlatformConfig? platformConfig,
  }) async {
    calls.add('discover');
    if (platformConfig?.android?.clearGattCache == true) {
      calls.add('refresh');
      if (rejectRefresh) throw StateError('unavailable');
      stale = false;
    }
    return [
      BleService(BleProtocol.service, [
        BleCharacteristic(BleProtocol.identity, [_read], []),
        BleCharacteristic(BleProtocol.state, [
          _read,
          CharacteristicProperty.notify,
        ], []),
        BleCharacteristic(BleProtocol.control, [
          _write,
          if (controlReadback) _read,
        ], []),
        if (!legacy) ...[
          BleCharacteristic(BleProtocol.ota, [_read, _write], []),
          BleCharacteristic(BleProtocol.data, [_write], []),
          if (!stale) BleCharacteristic(BleProtocol.version, [_read], []),
          if (!stale)
            BleCharacteristic(BleProtocol.management, [_read, _write], []),
          if (!stale && pairing.isNotEmpty)
            BleCharacteristic(BleProtocol.pairing, [_read, _write], []),
        ],
      ]),
    ];
  }

  @override
  Future<void> setNotifiable(
    String deviceId,
    String service,
    String characteristic,
    BleInputProperty bleInputProperty,
  ) async {
    expect(service, BleProtocol.service);
    expect(characteristic, BleProtocol.state);
    calls.add(bleInputProperty.name);
    if (rejectUnsubscribe && bleInputProperty == BleInputProperty.disabled) {
      throw StateError('CCCD response lost');
    }
    if (rejectNotify && bleInputProperty == BleInputProperty.notification) {
      throw StateError('subscription unavailable');
    }
  }

  @override
  Future<Uint8List> readValue(
    String deviceId,
    String service,
    String characteristic, {
    Duration? timeout,
  }) async {
    expect(service, BleProtocol.service);
    calls.add('read ${characteristic[7]}');
    if (characteristic == BleProtocol.pairing && pairing.isEmpty) {
      if (pairingReadError case final error?) throw error;
    }
    if (characteristic == BleProtocol.pairing &&
        deny &&
        requested.isCompleted) {
      online = false;
      updateConnection(deviceId, false);
      throw UniversalBleException(
        code: UniversalBleErrorCode.deviceDisconnected,
        message: 'Disconnected',
      );
    }
    return switch (characteristic) {
      BleProtocol.identity => ascii.encode(identity),
      BleProtocol.pairing => pairing.removeAt(0),
      BleProtocol.state || BleProtocol.control => frame,
      BleProtocol.management => responses.removeAt(0),
      BleProtocol.ota => Uint8List(64)..[0] = 1,
      BleProtocol.version => ascii.encode('1.0.0-dev-no-pd'),
      _ => throw StateError('Unexpected read'),
    };
  }

  @override
  Future<void> writeValue(
    String deviceId,
    String service,
    String characteristic,
    Uint8List value,
    BleOutputProperty bleOutputProperty,
  ) async {
    expect(service, BleProtocol.service);
    expect(bleOutputProperty, BleOutputProperty.withResponse);
    calls.add('write ${characteristic[7]}');
    packets.add(Uint8List.fromList(value));
    if (characteristic == BleProtocol.pairing && !requested.isCompleted) {
      requested.complete();
    }
    if (writeError case final error?) throw error;
    if (reject != null) {
      throw UniversalBleException(
        code: UniversalBleErrorCode.writeFailed,
        message: 'failed',
        details: reject.toString(),
      );
    }
    await writeGate?.future;
  }

  @override
  Future<int> requestMtu(String deviceId, int expectedMtu) async {
    calls.add('mtu');
    return 185;
  }

  @override
  Future<void> requestConnectionPriority(
    String deviceId,
    BleConnectionPriority priority,
  ) async {
    calls.add(priority.name);
  }

  void notify(Uint8List bytes) => updateCharacteristicValue(
    _id,
    BleProtocol.state,
    bytes,
    null,
    serviceId: BleProtocol.service,
  );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  final failure = throwsA(isA<LampException>());
  final bondLost = throwsA(isA<BleBondLostException>());
  final unconfirmed = throwsA(
    allOf(isA<LampException>(), isNot(isA<BleBondLostException>())),
  );
  test(
    'BLE controls encode omissions and reject empty or out-of-range patches',
    () {
      expect(BleProtocol.patch(on: false), [0, 0, 0, 0]);
      expect(BleProtocol.patch(brightness: 100), [255, 100, 0, 0]);
      expect(BleProtocol.patch(on: true, brightness: 1, cct: 5000), [
        1,
        1,
        0x88,
        0x13,
      ]);
      expect(BleProtocol.patch(cct: 2700), [255, 0, 0x8c, 0x0a]);
      expect(() => BleProtocol.patch(), failure);
      for (final value in [-1, 0, 101]) {
        expect(() => BleProtocol.patch(brightness: value), failure);
      }
      for (final value in [0, 2699, 5001]) {
        expect(() => BleProtocol.patch(cct: value), failure);
      }
    },
  );

  test('decode 12-byte LE target, retain high version bits without inventing telemetry', () {
    const version = 0x0123456789abcdef;
    final envelope = Uint8List.fromList([0, ..._state(version), 0]);
    final state = BleProtocol.decode(Uint8List.sublistView(envelope, 1, 13));
    expect(state.version, version);
    expect(state.on, isTrue);
    expect(state.cct, 4000);
    expect(state.power, isEmpty);
    expect(state.outputActive, isNull);
    for (final bad in [
      Uint8List(11),
      Uint8List(13),
      _state(1)..[0] = 2,
      _state(1, brightness: 0),
      _state(1, brightness: 101),
      _state(1)..[3] = 0,
    ]) {
      expect(() => BleProtocol.decode(bad), failure);
    }
  });

  late _Radio radio;
  late SystemBleLink link;
  setUp(() {
    UniversalBle.setInstance(radio = _Radio());
    link = SystemBleLink(
      scanDuration: Duration.zero,
      securityDelay: Duration.zero,
    );
    final pairing = BleCapabilities.hasSystemPairingApi;
    addTearDown(() async {
      await link.disconnect();
      debugDefaultTargetPlatformOverride = null;
      BleCapabilities.hasSystemPairingApi = pairing;
    });
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    BleCapabilities.hasSystemPairingApi = false;
  });

  test('Android 漏收断线回调时查询系统状态，不读取灯具或重复报告', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    link = SystemBleLink(
      securityDelay: Duration.zero,
      connectionCheckInterval: const Duration(milliseconds: 20),
    );
    await link.reconnectKnown(_id);
    var losses = 0;
    final sub = link.disconnected.listen((_) => losses++);
    addTearDown(sub.cancel);
    final before = radio.calls.toList();
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(link.connected, isTrue);
    final lost = link.disconnected.first;
    radio.online = false;
    await lost.timeout(const Duration(seconds: 2));
    expect(link.connected, isFalse);
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(losses, 1);
    expect(radio.calls, before);
  });

  test('Android 仅为已绑定的自动重连保留系统请求，掉线后手动断开仍取消请求', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    BleCapabilities.hasSystemPairingApi = true;
    await link.connect(_id);
    expect(radio.nativeRetry, isFalse);
    await link.disconnect();
    await link.reconnectKnown(_id);
    expect(radio.nativeRetry, isTrue);
    final lost = link.disconnected.first;
    radio.online = false;
    radio.updateConnection(_id, false);
    await lost;
    radio.calls.clear();
    await link.disconnect();
    await link.disconnect();
    expect(radio.calls, ['disconnect']);
    expect(link.connected, isFalse);
  });

  Uint8List response(
    int id,
    int status,
    List<int> data, {
    int offset = 0,
    int? total,
  }) {
    final packet = Uint8List.fromList([...List.filled(8, 0), ...data]);
    ByteData.sublistView(packet)
      ..setUint16(0, id, Endian.little)
      ..setUint16(2, status, Endian.little)
      ..setUint16(4, offset, Endian.little)
      ..setUint16(6, total ?? data.length, Endian.little);
    return packet;
  }

  test('management fragments UTF8, waits for completion and keeps the session scoped', () async {
    expect(link.supportsManagement, isFalse);
    await link.connect(_id);
    expect(link.supportsManagement, isTrue);
    final data = utf8.encode('{"name":"玄晖"}');
    radio.responses.addAll([
      response(1, 0, []),
      response(1, 200, data.sublist(0, 10), total: data.length),
      response(1, 200, data.sublist(10), offset: 10, total: data.length),
    ]);
    final body = {'ssid': '测试' * 50};
    expect(await link.manage('setup', body: body, token: 'test'), {
      'name': '玄晖',
    });
    expect(radio.packets.length, greaterThan(1));
    final bytes = <int>[];
    for (final p in radio.packets) {
      final h = ByteData.sublistView(p);
      expect(h.getUint16(0, Endian.little), 1);
      expect(h.getUint16(2, Endian.little), bytes.length);
      expect(p.length, lessThanOrEqualTo(182));
      bytes.addAll(p.skip(6));
    }
    expect(
      ByteData.sublistView(radio.packets.first).getUint16(4, Endian.little),
      bytes.length,
    );
    expect(jsonDecode(utf8.decode(bytes)), {
      'endpoint': 'setup',
      'body': body,
      'token': 'test',
    });
    radio.responses.add(response(2, 401, utf8.encode('请登录')));
    await expectLater(
      link.manage('login', body: {}),
      throwsA(
        isA<LampException>().having((e) => e.invalidCredentials, 'login', true),
      ),
    );
    radio.responses.add(response(3, 401, utf8.encode('请登录')));
    await expectLater(
      link.manage('pd'),
      throwsA(
        isA<LampException>().having((e) => e.sessionExpired, 'expired', true),
      ),
    );
    await link.disconnect();
    expect(link.supportsManagement, isFalse);
  });
  test(
    'rejects stale, skipped, oversized or stalled management fragments',
    () async {
      await link.connect(_id);
      for (final bad in [
        response(2, 200, [1]),
        response(2, 200, [1], offset: 1),
        response(3, 200, [], total: 8193),
        response(4, 200, [], total: 4),
      ]) {
        radio.responses.add(bad);
        await expectLater(link.manage('status'), failure);
      }
      expect(radio.packets.length, 4);
      await expectLater(
        link.manage('setup', body: {'ssid': '测试' * 200}),
        failure,
      );
      expect(radio.packets.length, 4);
    },
  );

  test(
    'idle link does not initialize Bluetooth or request permission',
    () async {
      expect(link.connected, isFalse);
      await link.disconnect();
      await expectLater(link.read(), failure);
      await expectLater(link.connect(''), failure);
      await expectLater(link.otaReconnect(), failure);
      expect(radio.calls, isEmpty);
    },
  );

  test('scan filters advertised services, merges names and stops', () async {
    final peers = await link.scan();
    expect(peers.single.id, _id);
    expect(peers.single.name, '玄晖');
    expect(radio.calls, ['permissions', 'scan', 'stop']);
    radio.available = AvailabilityState.unauthorized;
    await expectLater(link.scan(), failure);
    expect(radio.calls.last, 'permissions');
  });

  test('an immediately cancelled connection cannot reopen Bluetooth', () async {
    final pending = expectLater(link.connect(_id), failure);
    await link.disconnect();
    await pending;
    expect(radio.calls, isEmpty);
    expect(link.connected, isFalse);
  });

  test(
    'losing the subscription during readback reports the link offline',
    () async {
      await link.connect(_id);
      final lost = link.disconnected.first;
      radio.rejectNotify = true;
      await expectLater(link.read(), failure);
      await lost;
      expect(link.connected, isFalse);
      expect(radio.calls.last, 'disconnect');
    },
  );

  test(
    'Mac can reopen a saved lamp before the first manager callback',
    () async {
      radio.permitted = false;
      expect((await link.reconnectKnown(_id)).brightness, 60);
      expect(radio.calls, isNot(contains('permissions')));
      await link.disconnect();
      radio.available = AvailabilityState.unauthorized;
      await expectLater(link.reconnectKnown(_id), failure);
      expect(radio.online, isFalse);
    },
  );

  test(
    'Android closes a timed-out GATT request without replaying it',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      for (final error in [
        TimeoutException('missing callback'),
        UniversalBleException(
          code: UniversalBleErrorCode.operationTimeout,
          message: 'timeout',
        ),
      ]) {
        await link.reconnectKnown(_id);
        final lost = link.disconnected.first;
        radio.calls.clear();
        radio.writeError = error;
        await expectLater(link.write(brightness: 42), failure);
        expect(link.connected, isFalse);
        expect(radio.online, isFalse);
        await lost;
        expect(radio.calls, ['write 3', 'disconnect']);
        radio.writeError = null;
        radio.frame = _state(15, brightness: 53);
        expect((await link.reconnectKnown(_id)).brightness, 53);
        expect(radio.calls.where((call) => call == 'write 3'), hasLength(1));
        await link.disconnect();
      }
    },
  );

  test('Mac waits for a usable adapter state and cancels on pause', () async {
    radio.available = AvailabilityState.unknown;
    final opening = expectLater(link.reconnectKnown(_id), failure);
    await radio.adapterQueried.future;
    await Future<void>.delayed(Duration.zero);
    expect(radio.calls, isEmpty);
    await link.disconnect();
    await opening;
    radio.updateAvailability(AvailabilityState.poweredOn);
    await Future<void>.delayed(Duration.zero);
    expect(radio.calls, isEmpty);
    final retry = link.reconnectKnown(_id);
    await Future<void>.delayed(Duration.zero);
    radio.updateAvailability(AvailabilityState.poweredOn);
    await retry;
    expect(radio.targets, [_id]);
    expect(radio.calls, isNot(contains('permissions')));
  });

  test('iOS 重连先查权限，授权后等待 CoreBluetooth 就绪，旧固件暂停通知后回读', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    const uuid = '00000000-1111-2222-3333-444444444444';
    radio.permitted = false;
    await expectLater(link.reconnectKnown(uuid), failure);
    expect(radio.adapterQueried.isCompleted, isFalse);
    expect(radio.calls, isEmpty);

    radio.permitted = true;
    radio.available = AvailabilityState.unknown;
    radio.legacy = true;
    final opening = link.reconnectKnown(uuid);
    await radio.adapterQueried.future;
    await Future<void>.delayed(Duration.zero);
    expect(radio.targets, isEmpty);
    radio.updateAvailability(AvailabilityState.poweredOn);
    await opening;
    expect(radio.targets, [uuid]);
    expect(radio.calls, isNot(contains('permissions')));
    expect(radio.bondChecks, 0);
    expect(radio.nativeRetry, isFalse);
    radio.calls.clear();
    await link.read();
    expect(radio.calls, ['disabled', 'read 4', 'notification']);
  });

  test('wrong identity never reaches pairing, control or OTA', () async {
    radio.pairing.add(Uint8List.fromList([1]));
    radio.identity = 'XH-HUB-01/2';
    await expectLater(link.connect(_id), failure);
    expect(link.connected, isFalse);
    expect(radio.calls, [
      'permissions',
      'connect',
      'discover',
      'read 2',
      'disconnect',
    ]);
    await expectLater(link.otaReconnect(), failure);
  });

  void states(List<int> codes) {
    radio.pairing.addAll(codes.map((code) => Uint8List.fromList([code])));
  }

  test('新灯明确添加时仅在可申请状态写一次 01，收到信任确认前不访问任何受保护特征', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    BleCapabilities.hasSystemPairingApi = true;
    radio.bonded = false;
    radio.stale = true;
    states([1, 2, 3, 4]);
    final steps = <BlePairingStep>[];
    final result = await link.connect(_id, onPairing: steps.add);
    expect(result.brightness, 60);
    expect(steps, [BlePairingStep.waiting, BlePairingStep.approved]);
    expect(radio.calls, [
      'permissions',
      'connect',
      'discover',
      'read 2',
      'discover',
      'refresh',
      'read 9',
      'write 9',
      'read 9',
      'read 9',
      'read 9',
      'read 4',
      'notification',
    ]);
    expect(radio.packets, [
      [1],
    ]);
    expect(radio.bondChecks, 0);
  });

  test('新灯恢复已有绑定或升级后重连只等加密恢复，不重复申请', () async {
    states([6, 4, 4, 6, 4]);
    final steps = <BlePairingStep>[];
    await link.connect(_id, onPairing: steps.add);
    await link.disconnect();
    await link.reconnectKnown(_id);
    await link.otaReconnect();
    expect(link.connected, isTrue);
    expect(steps, isEmpty);
    expect(radio.calls.where((s) => s == 'read 9'), hasLength(5));
    expect(radio.packets, isEmpty);
    expect(radio.calls, isNot(contains('pair')));
  });

  test('已保存的连接连续三次未被灯具识别才提示配对失效', () async {
    states([0, 0, 0]);
    await expectLater(link.reconnectKnown(_id), bondLost);
    expect(radio.calls, [
      'connect',
      'discover',
      'read 2',
      'read 9',
      'read 9',
      'read 9',
      'disconnect',
    ]);
    expect(link.connected, isFalse);
  });

  test('已保存的连接等待隐私地址解析和恢复加密，全程不申请配对', () async {
    states([0, 1, 6, 4]);
    await link.reconnectKnown(_id);
    expect(link.connected, isTrue);
    expect(radio.packets, isEmpty);
    expect(radio.calls.where((s) => s == 'read 9'), hasLength(4));
    expect(radio.calls, isNot(contains('pair')));
  });

  test('断链、超时、忙、非法状态与恢复加密失败均不能证明已解除配对', () async {
    for (final sequence in [
      [5],
      [7],
      [6, 0],
    ]) {
      states(sequence);
      await expectLater(link.reconnectKnown(_id), unconfirmed);
    }
    for (final error in [
      TimeoutException('read'),
      UniversalBleException(
        code: UniversalBleErrorCode.deviceDisconnected,
        message: 'Disconnected',
      ),
    ]) {
      states([1]);
      radio.pairingReadError = error;
      await expectLater(link.reconnectKnown(_id), unconfirmed);
    }
    expect(radio.packets, isEmpty);
    expect(radio.calls, isNot(contains('notification')));
  });

  test('配对窗口已打开也不允许自动重连和 OTA 重连发起新申请', () async {
    states([1, 1, 1, 4, 1]);
    await expectLater(link.reconnectKnown(_id), bondLost);
    expect(radio.calls, isNot(contains('notification')));
    await link.connect(_id);
    await expectLater(link.otaReconnect(), unconfirmed);
    expect(radio.packets, isEmpty);
    expect(link.connected, isFalse);
    expect(radio.online, isFalse);
  });

  test('关闭、占用、非法或不属于本次请求的状态均不触发申请和控灯', () async {
    for (final reply in [
      <int>[],
      [0],
      [2],
      [3],
      [5],
      [7],
      [1, 2],
    ]) {
      radio.pairing.add(Uint8List.fromList(reply));
      await expectLater(link.connect(_id), failure);
      expect(radio.online, isFalse);
    }
    states([6, 1]);
    await expectLater(link.connect(_id), failure);
    expect(radio.packets, isEmpty);
    expect(radio.calls, isNot(contains('read 4')));
    expect(radio.calls, isNot(contains('notification')));
  });

  test('配对被拒或超时断开后停止轮询，释放申请，不重发', () async {
    states([1, 2]);
    radio.deny = true;
    await expectLater(
      link.connect(_id),
      throwsA(
        isA<LampException>().having((e) => e.message, 'reason', contains('拒绝')),
      ),
    );
    expect(radio.online, isFalse);
    expect(link.connected, isFalse);
    expect(radio.packets, [
      [1],
    ]);
    expect(radio.calls, isNot(contains('notification')));
  });

  test('申请被同时抢占或窗口关闭时不重发，也不调用系统配对', () async {
    states([1]);
    radio.reject = 0x85;
    await expectLater(
      link.connect(_id),
      throwsA(
        isA<LampException>().having((e) => e.message, 'reason', contains('占用')),
      ),
    );
    expect(radio.packets, [
      [1],
    ]);
    expect(radio.online, isFalse);
    expect(radio.calls, isNot(contains('pair')));
  });

  Matcher pairingFailure(String reason) => throwsA(
    isA<LampException>().having(
      (e) => e.message,
      'reason',
      allOf(contains(reason), isNot(contains('更新')), isNot(contains('固件'))),
    ),
  );

  UniversalBleException androidFailure(int status) => UniversalBleException(
    code: UniversalBleErrorCode.deviceDisconnected,
    message: 'GATT disconnected',
    details: status.toString(),
  );

  test('申请写入未确认与等待 SW2 时丢失连接不显示 OTA 错误', () async {
    states([1]);
    radio.reject = 0x81;
    await expectLater(link.connect(_id), pairingFailure('申请未确认'));
    radio.reject = null;
    states([1, 2]);
    radio.pairingReadError = androidFailure(0x81);
    await expectLater(link.connect(_id), pairingFailure('未收到灯具确认'));
    expect(radio.packets, hasLength(2));
    expect(radio.calls, isNot(contains('notification')));
  });

  for (final status in [0x81, 0x85, null]) {
    test('Android 灯具同意后系统配对中断或超时（$status）按配对阶段提示', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      states([1, 3]);
      radio.pairingReadError = status == null
          ? TimeoutException('system pairing')
          : androidFailure(status);
      radio.disconnectError = androidFailure(0x81);
      final steps = <BlePairingStep>[];
      await expectLater(
        link.connect(_id, onPairing: steps.add),
        pairingFailure('系统配对未完成'),
      );
      expect(steps, [BlePairingStep.waiting, BlePairingStep.approved]);
      expect(radio.packets, hasLength(1));
      expect(radio.calls.last, 'disconnect');
      expect(radio.calls, isNot(contains('notification')));
      expect(link.connected, isFalse);
    });
  }

  test('已批准后窗口先关闭，不再归为等待灯具确认或重新申请', () async {
    states([1, 3, 0]);
    await expectLater(link.connect(_id), pairingFailure('系统配对未完成'));
    expect(radio.packets, hasLength(1));
    expect(radio.online, isFalse);
  });

  test('等待 SW2 时取消会断开本链，晚到的授权不会触发读取或订阅', () async {
    states([1, 4]);
    final pending = expectLater(link.connect(_id), failure);
    await radio.requested.future;
    await Future<void>.delayed(Duration.zero);
    await link.disconnect();
    await pending;
    expect(radio.calls.last, 'disconnect');
    expect(radio.pairing, hasLength(1));
    expect(radio.packets, [
      [1],
    ]);
    expect(link.connected, isFalse);
  });

  test(
    'automatic recovery does not request permission or recreate a lost bond',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      BleCapabilities.hasSystemPairingApi = true;
      radio.permitted = false;
      await expectLater(link.reconnectKnown(_id), unconfirmed);
      expect(radio.bondChecks, 0);
      radio.permitted = true;
      radio.bonded = false;
      await expectLater(link.reconnectKnown(_id), bondLost);
      expect(radio.bondChecks, 2);
      expect(radio.calls, isEmpty);
      expect(radio.online, isFalse);
    },
  );

  test('系统暂未加载绑定时复核一次，已恢复的绑定继续连接', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    BleCapabilities.hasSystemPairingApi = true;
    radio.bonded = false;
    states([4]);
    final opening = link.reconnectKnown(_id);
    await radio.checkedBond.future;
    radio.bonded = true;
    await opening;
    expect(radio.bondChecks, 2);
    expect(link.connected, isTrue);
    expect(radio.calls, isNot(contains('pair')));
  });

  test('系统复核前蓝牙已关闭时保留未知状态', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    BleCapabilities.hasSystemPairingApi = true;
    radio.bonded = false;
    final opening = expectLater(link.reconnectKnown(_id), unconfirmed);
    await radio.checkedBond.future;
    radio.available = AvailabilityState.poweredOff;
    await opening;
    expect(radio.bondChecks, 1);
    expect(radio.calls, isEmpty);
  });

  test(
    'readback on the control characteristic leaves Apple notifications enabled',
    () async {
      radio.controlReadback = true;
      await link.connect(_id);
      radio.calls.clear();
      radio.frame = _state(2, brightness: 52);
      expect((await link.write(brightness: 52)).brightness, 52);
      expect((await link.read()).brightness, 52);
      expect(radio.calls, ['write 3', 'read 3', 'read 3']);
    },
  );

  test('automatic connection subscribes before accepting a fresh control-only baseline', () async {
    radio.legacy = true;
    await link.connect(_id);
    await link.disconnect();
    radio.calls.clear();
    radio.frame = _state(0, brightness: 52);
    final state = await link.reconnectKnown(_id);
    expect(state.brightness, 52);
    expect(state.version, 0);
    expect(radio.calls, [
      'connect',
      'discover',
      'read 2',
      'notification',
      'read 4',
    ]);
    expect(radio.closeOnDetach, isTrue);
    expect(radio.packets, isEmpty);
  });

  test(
    'a lost unsubscribe response releases the link for a clean retry',
    () async {
      await link.connect(_id);
      final lost = link.disconnected.first;
      radio.rejectUnsubscribe = true;
      await expectLater(link.read(), failure);
      await lost;
      expect(radio.online, isFalse);
      expect(link.connected, isFalse);
      radio.rejectUnsubscribe = false;
      await link.reconnectKnown(_id);
      expect(link.connected, isTrue);
    },
  );

  test('legacy GATT works without version or OTA characteristics', () async {
    radio.legacy = true;
    final state = await link.connect(_id);
    expect(state.brightness, 60);
    expect(await link.firmwareVersion(), isNull);
    await expectLater(link.otaStatus(), failure);
    expect(radio.calls, [
      'permissions',
      'connect',
      'discover',
      'read 2',
      'read 4',
      'notification',
    ]);
  });

  test('Windows pairs once after identity and keeps state notifications enabled on read', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    BleCapabilities.hasSystemPairingApi = true;
    radio.bonded = false;
    await link.connect(_id);
    expect(await link.firmwareVersion(), '1.0.0-dev-no-pd');
    await link.read();
    expect(radio.calls, [
      'permissions',
      'connect',
      'discover',
      'read 2',
      'pair',
      'read 4',
      'notification',
      'read 7',
      'read 4',
    ]);
    radio.bonded = false;
    await expectLater(link.otaReconnect(), failure);
    expect(radio.calls.where((e) => e == 'pair'), hasLength(1));
  });

  test('macOS acknowledges writes then pauses notifications to read clamped target', () async {
    await link.connect(_id);
    radio.calls.clear();
    radio.frame = _state(2, brightness: 70);
    final state = await link.write(brightness: 95);
    expect(state.brightness, 70);
    expect(radio.calls, ['write 3', 'disabled', 'read 4', 'notification']);
    expect(radio.packets.single, [255, 95, 0, 0]);
    radio.calls.clear();
    radio.frame = Uint8List(1);
    await expectLater(link.read(), failure);
    expect(radio.calls, ['disabled', 'read 4', 'notification']);
  });

  test(
    'Android refreshes a pre-upgrade service cache before subscribing',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      radio.stale = true;
      await link.connect(_id);
      expect(await link.firmwareVersion(), '1.0.0-dev-no-pd');
      expect(
        radio.calls,
        containsAllInOrder(['read 2', 'refresh', 'notification']),
      );
      expect(radio.calls.where((c) => c == 'refresh'), hasLength(1));
    },
  );

  test(
    'Android can control older lights when cache refresh is unavailable',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      radio.legacy = radio.rejectRefresh = true;
      expect((await link.connect(_id)).brightness, 60);
      expect(await link.firmwareVersion(), isNull);
      expect(radio.calls, contains('refresh'));
      expect(link.connected, isTrue);
    },
  );

  test(
    'Android waits for OS bonding and boosts priority only for transfer',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      BleCapabilities.hasSystemPairingApi = true;
      radio.bonded = false;
      final connected = link.connect(_id);
      await radio.checkedBond.future;
      expect(radio.bondChecks, 1);
      expect(radio.calls, contains('read 2'));
      radio.bonded = true;
      await connected;
      expect(radio.bondChecks, 2);
      expect(radio.calls, isNot(contains('pair')));
      radio.calls.clear();
      await link.otaMtu();
      await link.otaCommand(Uint8List(101)..[0] = 1);
      await link.otaCommand(Uint8List.fromList([3]));
      await link.read();
      expect(radio.calls, [
        'mtu',
        'write 5',
        'highPerformance',
        'write 5',
        'balanced',
        'read 4',
      ]);
    },
  );

  test(
    'only increasing, valid notifications are forwarded until link loss',
    () async {
      await link.connect(_id);
      final received = <int?>[];
      final sub = link.states.listen((state) => received.add(state.version));
      addTearDown(sub.cancel);
      radio.notify(_state(2));
      radio.notify(_state(1));
      radio.notify(_state(2));
      radio.notify(Uint8List(5));
      await Future<void>.delayed(Duration.zero);
      expect((await link.read()).version, 2);
      final disconnected = link.disconnected.first;
      radio.updateConnection(_id, false);
      await disconnected;
      radio.notify(_state(3));
      await Future<void>.delayed(Duration.zero);
      expect(link.connected, isFalse);
      expect(received, [2]);
      await expectLater(link.write(on: true), failure);
    },
  );

  test('an overlapping request and stale completion cannot write to another session', () async {
    await link.connect(_id);
    radio.writeGate = Completer<void>();
    final inFlight = link.write(on: false);
    await expectLater(link.write(on: true), failure);
    await link.disconnect();
    radio.writeGate!.complete();
    await expectLater(inFlight, failure);
    expect(radio.packets, hasLength(1));
    expect(radio.calls.last, 'disconnect');
  });

  test(
    'OTA keeps the offset, never reads light, reconnects only to original ID',
    () async {
      await link.connect(_id);
      radio.calls.clear();
      expect(await link.otaMtu(), 185);
      await link.otaStatus();
      final start = Uint8List(101)..[0] = 1;
      final data = Uint8List.fromList([17, 4, 0, 0, 0xff]);
      await link.otaCommand(start);
      await expectLater(link.read(), failure);
      await expectLater(link.write(on: true), failure);
      await link.otaData(data);
      await link.otaCommand(Uint8List.fromList([2]));
      final disconnected = link.disconnected.first;
      radio.updateConnection(_id, false);
      await disconnected;
      await link.otaReconnect();
      await link.otaMtu();
      await link.otaStatus();
      expect(radio.calls, [
        'mtu',
        'read 5',
        'write 5',
        'write 6',
        'write 5',
        'connect',
        'discover',
        'read 2',
        'notification',
        'mtu',
        'read 5',
      ]);
      expect(radio.packets, [
        start,
        data,
        [2],
      ]);
      expect(radio.targets, [_id, _id]);
      await link.disconnect();
      await expectLater(link.otaReconnect(), failure);
    },
  );

  test('ATT errors explain blocked power and nonexclusive OTA without retrying writes', () async {
    await link.connect(_id);
    radio.reject = 0x80;
    await expectLater(
      link.write(on: true),
      throwsA(
        isA<LampException>().having(
          (e) => e.message,
          'message',
          contains('供电'),
        ),
      ),
    );
    radio.reject = 0x81;
    await expectLater(
      link.otaCommand(Uint8List(101)..[0] = 1),
      throwsA(
        isA<LampException>().having(
          (e) => e.message,
          'message',
          allOf(contains('配对窗口'), contains('其他蓝牙客户端')),
        ),
      ),
    );
    expect(radio.packets, hasLength(2));
  });
}
