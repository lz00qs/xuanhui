import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter_test/flutter_test.dart';
import 'package:xuanhui_app/ble_link.dart';
import 'package:xuanhui_app/ble_update.dart';
import 'package:xuanhui_app/lamp_connection.dart';
import 'package:xuanhui_app/lamp_controller.dart';

// Cross-language fixture generated with firmware/ble_ota_sign.py. To exercise
// pinned verification also run with --dart-define=XH_BLE_OTA_PUBLIC_KEY=<key>.
const _key = 'A6EHv/POEL4dcN0Y50vAmWfk1jCbpQ1fHdyGZBJVMbg=';
const _pin = String.fromEnvironment('XH_BLE_OTA_PUBLIC_KEY');
const _size = 16 * 1024 + 137;
final _manifest = base64.decode(
  'AYlAAAA/2uNrXOCwpOt1SCFTCxZZWtUeVUqMTn/fveBumFFrc6TF+1yNo0oqx0Rw'
  'PqDdwaCly+9omGOTduab10UUzrcjd69lGPoLrtQAbaW/F1RFUUxug7emiIHQhFbfOnLhmA0=',
);

Uint8List _package({void Function(Uint8List)? edit}) {
  final app = Uint8List(_size);
  app[0] = 0xe9;
  app[12] = 5;
  app.setAll(32, [0x32, 0x54, 0xcd, 0xab]);
  app.setAll(48, ascii.encode('1.6.0'));
  app.setAll(80, ascii.encode('xuanhui-hub'));
  app.fillRange(176, 208, 0x42);
  edit?.call(app);
  app.setAll(_size - 32, sha256.convert(app.sublist(0, _size - 32)).bytes);
  final bytes = Uint8List.fromList([..._manifest, ...app]);
  if (edit != null) bytes.setAll(5, sha256.convert(app).bytes);
  return bytes;
}

Uint8List _status({
  int slot = 0,
  int state = 0,
  int error = 0,
  int done = 0,
  int total = 0,
  int elf = 0x21,
  bool valid = false,
  bool dev = false,
  int policy = 0,
}) {
  final raw = Uint8List(64);
  raw.setAll(0, [1, state, error, 0x10 + slot]);
  final data = ByteData.sublistView(raw);
  data.setUint32(4, done, Endian.little);
  data.setUint32(8, total, Endian.little);
  data.setUint32(12, 100000, Endian.little);
  raw.fillRange(28, 60, elf);
  raw[60] = valid ? 1 : 0;
  raw[61] = dev ? 1 : 0;
  raw[62] = policy;
  return raw;
}

class _Link implements BleUpdateLink {
  final commands = <int>[], frames = <Uint8List>[], reads = <int>[];
  Uint8List before = _status();
  Uint8List after = _status(slot: 1, elf: 0x42, valid: true);
  Uint8List? start, failure, firstBoot;
  final pending = <Uint8List>[];
  int mtu = 247, done = 0, reconnects = 0, unavailable = 0;
  bool committed = false,
      loseCommit = false,
      loseStart = false,
      lostData = false,
      refuseStart = false;
  final progress = <double>[];

  @override
  Future<int> otaMtu() async => mtu;

  @override
  Future<void> otaCommand(Uint8List value) async {
    commands.add(value.first);
    if (value.first == 1 || (value.first == 2 && value.length == 37)) {
      if (refuseStart) throw const LampException('请断开其他客户端');
      if (loseStart) throw const SocketException('START');
      start = value;
    }
    if (value.first == 2 && value.length == 1) {
      committed = true;
      if (loseCommit) throw const SocketException('COMMIT');
    }
  }

  @override
  Future<void> otaData(Uint8List packet) async {
    frames.add(packet);
    if (lostData) throw const SocketException('DATA');
    done += packet.length - 4;
  }

  @override
  Future<Uint8List> otaStatus() async {
    if (reconnects > 0) {
      final status = firstBoot ?? after;
      firstBoot = null;
      return status;
    }
    if (start == null) return before;
    reads.add(done);
    if (pending.isNotEmpty) return pending.removeAt(0);
    return failure ??
        (_status(
          state: committed ? 4 : 2,
          done: done,
          total: _size,
          policy: before[62],
        )..[61] = before[61]);
  }

  @override
  Future<void> otaReconnect() async {
    if (++reconnects <= unavailable) throw const SocketException('reboot');
  }

  Future<BleStatus> run(BlePackage package, {bool Function()? cancel}) =>
      runBleUpdate(
        this,
        package,
        progress: (fraction, _) => progress.add(fraction),
        cancelled: cancel ?? () => false,
      );
}

class _ControllerLink extends _Link implements BleLink {
  _ControllerLink({required this.recover});

  static const peer = BlePeer('test-lamp', '玄晖');
  final bool recover;
  int initialReads = 0, restoreReads = 0;

  @override
  bool connected = false;
  @override
  Stream<LampState> get states => const Stream.empty();
  @override
  Stream<void> get disconnected => const Stream.empty();
  @override
  Future<List<BlePeer>> scan() async => [peer];

  @override
  Future<LampState> connect(
    String id, {
    void Function(BlePairingStep)? onPairing,
  }) async {
    connected = true;
    return read();
  }

  @override
  Future<void> disconnect() async => connected = false;

  @override
  Future<String?> firmwareVersion() async =>
      reconnects == 0 ? '1.5.0' : '1.6.0';

  @override
  Future<LampState> read() async {
    if (reconnects == 0) {
      initialReads++;
      return const LampState(on: false, brightness: 23, cct: 3300, version: 15);
    }
    // Boot and OTA status are already confirmed. Only the light read fails.
    if (++restoreReads == 1 || !recover) throw const LampException('读取失败');
    return const LampState(on: false, brightness: 71, cct: 4100, version: 1);
  }

  @override
  Future<LampState> write({bool? on, int? brightness, int? cct}) =>
      throw StateError('恢复灯光状态时不应写入目标');
}

class _ManagedLink extends _ControllerLink implements BleManagementLink {
  _ManagedLink() : super(recover: true);
  String afterId = 'ac123456abcd';
  int logins = 0;

  @override
  bool get supportsManagement => true;

  @override
  Future<Json> manage(String endpoint, {Json? body, String? token}) async =>
      switch (endpoint) {
        'status' => {
          'device_id': reconnects == 0 ? 'ac123456abcd' : afterId,
          'admin_set': true,
          'authenticated': token == 'session-$logins',
          'developer': false,
        },
        'login' => {'token': 'session-${++logins}'},
        'light' => {'on': false, 'brightness': 23, 'version': 15},
        _ => throw StateError(endpoint),
      };
}

class _OnLink extends _ManagedLink {
  final writes = <bool?>[];
  bool on = true, refuseOff = false;
  int connections = 1;
  final Json overrides = {};

  @override
  Future<Json> manage(String endpoint, {Json? body, String? token}) async {
    if (endpoint == 'ble') return {'connections': connections};
    if (endpoint == 'light') return {'on': on, 'brightness': 23};
    final result = await super.manage(endpoint, body: body, token: token);
    if (endpoint != 'status') return result;
    return {...result, 'ble': true, 'capacity': _size, ...overrides};
  }

  @override
  Future<LampState> read() async => LampState(on: on, brightness: 23);

  @override
  Future<LampState> write({bool? on, int? brightness, int? cct}) async {
    writes.add(on);
    if (!refuseOff) this.on = on!;
    return read();
  }
}

class _PolicyLan extends LanLamp {
  _PolicyLan() : super('lamp.local');
  int uploads = 0;
  @override
  Future<Json> status() async => {
    'authenticated': true,
    'capacity': _size,
    'signed_ota': true,
    'dev_board': false,
    'developer': false,
  };
  @override
  Future<void> upload(
    FirmwareImage firmware,
    void Function(double) progress,
  ) async {
    uploads++;
    throw const LampException('不应上传');
  }
}

class _RouteLan extends _PolicyLan {
  bool available = false;
  int probes = 0;
  final Json overrides = {};
  @override
  Future<Json> status() async {
    probes++;
    if (!available) throw const SocketException('模拟断线');
    return {...await super.status(), 'device_id': 'ac123456abcd', ...overrides};
  }

  @override
  Future<LampState> read() async => const LampState(on: false, brightness: 23);
}

Matcher _error(String text) => throwsA(
  isA<LampException>().having((e) => e.message, '提示', contains(text)),
);

void main() {
  late Directory tmp;
  late BlePackage package;
  late BlePackage unsigned;
  late File signedFile, binFile;
  const normal = {'signed_ota': true, 'dev_board': false, 'developer': false};
  final developer = {...normal, 'developer': true};

  Future<BlePackage> read(Uint8List bytes, {String name = 'app.xhota'}) async {
    final file = File('${tmp.path}/$name');
    await file.writeAsBytes(bytes);
    return BlePackage.read(file);
  }

  setUpAll(() async {
    tmp = await Directory.systemTemp.createTemp('xh-ble-update-');
    signedFile = await File('${tmp.path}/release.xhota')
        .writeAsBytes(_package());
    binFile = await File('${tmp.path}/developer.bin')
        .writeAsBytes(_package().sublist(101));
    unsigned = await BlePackage.read(binFile, allowBin: true);
    if (_pin.isEmpty || _pin == _key) package = await read(_package());
  });
  tearDownAll(() => tmp.delete(recursive: true));

  if (_pin.isNotEmpty && _pin != _key) {
    test('其他公钥不能验证测试包', () async {
      await expectLater(read(_package()), throwsA(isA<LampException>()));
    });
    return;
  }

  test('读取 Python 签名测试包并报告本地验签状态', () async {
    expect(package.name, 'app.xhota');
    expect(package.version, '1.6.0');
    expect(package.image, '42' * 32);
    expect(package.size, _size);
    expect(package.signatureVerified, _pin.isNotEmpty);
    final tampered = _package()..[37] ^= 1;
    if (_pin.isNotEmpty) {
      await expectLater(read(tampered), _error('签名'));
    } else {
      expect((await read(tampered)).signatureVerified, isFalse);
    }
  });

  test('拒绝错误长度、包头、摘要及重新计算包摘要后仍无效的应用镜像', () async {
    await expectLater(read(_package(), name: 'app.bin'), _error('.xhota'));
    await expectLater(read(Uint8List(421 - 1)), _error('不完整'));
    await expectLater(read(Uint8List(0x1a9000 + 102)), _error('分区'));
    for (final i in [0, 1, 5, 101, _size + 100]) {
      await expectLater(
        read(_package()..[i] ^= 1),
        throwsA(isA<LampException>()),
      );
    }
    final invalid = _package()..[200] ^= 1;
    invalid.setAll(5, sha256.convert(invalid.sublist(101)).bytes);
    await expectLater(read(invalid), _error('校验'));
    for (final i in [0, 12, 32, 80]) {
      await expectLater(
        read(_package(edit: (app) => app[i] ^= 1)),
        _error('ESP32-C3'),
      );
    }
    for (final version in ['01.0.0', '1.2.3-rc1', '1.2.3-dev', '1' * 32]) {
      final bytes = _package(
        edit: (app) => app.setAll(48, ascii.encode(version)),
      );
      await expectLater(read(bytes), _error('ESP32-C3'));
    }
    await expectLater(
      read(_package(edit: (app) => app.fillRange(176, 208, 0))),
      _error('标识'),
    );
  });

  test('解析 64 字节状态并拒绝错误分区、越界进度和保留字段', () {
    for (final policy in [0, 2, 3]) {
      expect(BleStatus.decode(_status(policy: policy)).developer, policy == 3);
    }
    final s = BleStatus.decode(
      _status(slot: 1, state: 2, done: 100, total: _size, dev: true),
    );
    expect(
      [s.slot, s.processed, s.total, s.freeHeap, s.dev],
      [1, 100, _size, 100000, true],
    );
    for (final raw in [
      Uint8List(63),
      _status(slot: 2),
      _status(error: 1),
      _status(state: 5),
      _status(state: 6),
      _status(state: 5, error: 10),
      _status(done: 1),
      _status(total: 0x1a9001),
      _status()..[0] = 2,
      _status()..[60] = 2,
      _status()..[61] = 3,
      _status(policy: 1),
      _status(policy: 4),
      _status()..[63] = 1,
    ]) {
      expect(() => BleStatus.decode(raw), throwsA(isA<LampException>()));
    }
  });

  test('测试固件只允许发送到 App 测试板，旧版 LAN 和其他板型均拒绝', () async {
    final board = {...developer, 'app_test': true};
    for (final suffix in ['a', 'b', 'r', 'x', 'aa']) {
      final bytes = _package(
        edit: (app) => app.setAll(48, ascii.encode('1.6.0-app-test-$suffix')),
      );
      final file = await File('${tmp.path}/test.bin')
          .writeAsBytes(bytes.sublist(101));
      if (suffix == 'x' || suffix == 'aa') {
        await expectLater(
          FirmwareImage.read(file, _size, status: board),
          _error('ESP32-C3'),
        );
        continue;
      }
      final selected = await FirmwareImage.read(file, _size, status: board);
      expect(selected.package!.appTest, isTrue);
      expect(selected.package!.dev, isFalse);
      await expectLater(FirmwareImage.read(file, _size), _error('测试板'));
      for (final dev in [true, false]) {
        final other = {...developer, 'dev_board': dev};
        expect(() => selected.checkCompatibility(other), _error('测试板'));
        final link = _Link()..before = _status(dev: dev, policy: 3);
        await expectLater(link.run(selected.package!), _error('测试板'));
        expect(link.commands, isEmpty);
      }
    }
    final testStatus = _status(policy: 3)..[61] = 2;
    expect(BleStatus.decode(testStatus).appTest, isTrue);
    final link = _Link()..before = testStatus;
    await expectLater(link.run(package), _error('测试板'));
    expect(link.commands, isEmpty);
    expect(
      () => FirmwareImage.fromPackage(package).checkCompatibility(board),
      _error('测试板'),
    );
  });

  test('开发者 BIN 仍需完整应用摘要，旧板或未按键确认时禁止发送 START', () async {
    expect(unsigned.signed, isFalse);
    expect(unsigned.signatureVerified, isFalse);
    expect(unsigned.size, _size);
    expect(unsigned.image, package.image);
    await expectLater(BlePackage.read(binFile), _error('.xhota'));
    final invalid = await File('${tmp.path}/broken.bin')
        .writeAsBytes(unsigned.uploadBytes.sublist(0)..[400] ^= 1);
    await expectLater(BlePackage.read(invalid, allowBin: true), _error('校验'));
    for (final policy in [0, 2]) {
      final link = _Link()..before = _status(policy: policy);
      await expectLater(link.run(unsigned), _error('开发者'));
      expect(link.commands, isEmpty);
    }
    final signedOnDeveloper = _Link()
      ..before = _status(policy: 3)
      ..lostData = true;
    await expectLater(signedOnDeveloper.run(package), _error('中断'));
    expect(signedOnDeveloper.start, _manifest);
  });

  testWidgets('BIN 使用 37 字节 START，单字节提交丢应答后仅重连确认', (tester) async {
    final link = _Link()
      ..before = _status(policy: 3)
      ..loseCommit = true;
    final job = link.run(unsigned);
    await tester.pump();
    expect(link.commands, [2, 2]);
    expect(link.start, hasLength(37));
    expect(
      ByteData.sublistView(link.start!).getUint32(1, Endian.little),
      _size,
    );
    expect(link.start!.sublist(5), sha256.convert(unsigned.uploadBytes).bytes);
    expect(link.frames.expand((p) => p.skip(4)), unsigned.uploadBytes);
    await tester.pump(const Duration(seconds: 3));
    expect((await job).valid, isTrue);
    expect(link.commands, [2, 2]);
    expect(link.reconnects, 1);
  });

  test('新 LAN 共用签名和板型校验，容量只计算 BIN，安装时再次检查开发者授权', () async {
    final signed = await FirmwareImage.read(signedFile, _size, status: normal);
    expect(signed.package!.signed, isTrue);
    expect(signed.package!.signatureVerified, _pin.isNotEmpty);
    expect(signed.size, _size);
    expect(signed.bytes.length, _size + 101);
    await expectLater(
      FirmwareImage.read(signedFile, _size - 1, status: normal),
      _error('容量'),
    );
    await expectLater(
      FirmwareImage.read(
        signedFile,
        _size,
        status: {...normal, 'dev_board': true},
      ),
      _error('不能混用'),
    );
    await expectLater(
      FirmwareImage.read(
        binFile,
        _size,
        status: {...normal, 'developer_pending': true},
      ),
      _error('.xhota'),
    );
    final raw = await FirmwareImage.read(binFile, _size, status: developer);
    expect(raw.bytes, unsigned.uploadBytes);
    expect(() => raw.checkCompatibility(normal), _error('开发者'));
    final legacy = await FirmwareImage.read(binFile, _size);
    expect(legacy.package, isNull);
    expect(() => legacy.checkCompatibility(developer), _error('重新选择'));
    await expectLater(
      FirmwareImage.read(signedFile, _size + 101),
      _error('.bin'),
    );
  });

  test('LAN 按原文件长度提交整包或开发者 BIN，均不拼接 BLE 帧', () async {
    final previous = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() => HttpOverrides.global = previous);
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final requests = <List<int>>[];
    server.listen((request) async {
      expect(request.uri.path, '/api/ota');
      expect(request.method, 'POST');
      expect(request.headers.value('X-XH-Session'), 'session');
      final received = await request.fold<List<int>>(
        [],
        (bytes, chunk) => bytes..addAll(chunk),
      );
      expect(request.contentLength, received.length);
      requests.add(received);
      request.response.write('{"accepted":true}');
      await request.response.close();
    });
    final session = LanLamp('127.0.0.1:${server.port}')
      ..restoreSession('session');
    addTearDown(session.close);
    for (final file in [signedFile, binFile]) {
      final firmware = await FirmwareImage.read(file, _size, status: developer);
      final progress = <double>[];
      await session.upload(firmware, progress.add);
      expect(progress.last, 1);
      expect(requests.last, await file.readAsBytes());
    }
    expect(requests, hasLength(2));
  });

  test('选包后关闭开发者模式，LAN 安装重新读取设备授权并拒绝上传', () async {
    final raw = await FirmwareImage.read(binFile, _size, status: developer);
    final lan = _PolicyLan()..restoreSession('session');
    final c = LampController(
      const PanelPreferences(demo: false, address: 'lamp.local'),
      createSession: (_) => lan,
    );
    addTearDown(c.dispose);
    c.current!
      ..online = true
      ..status = Json.of(developer);
    expect(await c.install(raw), isFalse);
    expect(c.error, contains('开发者'));
    expect(lan.uploads, 0);
    expect(c.current?.status['developer'], isFalse);
  });

  test('蓝牙连接拒绝 LAN 安装，蓝牙升级失败后重新验证并恢复设备登录', () async {
    final link = _ManagedLink()..refuseStart = true;
    final c = LampController(
      const PanelPreferences(demo: false, mode: LinkMode.ble),
      bleLink: link,
    );
    addTearDown(c.dispose);
    expect(await c.addBle(_ControllerLink.peer), isTrue);
    expect(await c.loginBleManager('password'), isTrue);
    expect(c.adminAvailable, isTrue);
    final lanImage = await FirmwareImage.read(
      signedFile,
      _size,
      status: normal,
    );
    expect(await c.install(lanImage), isFalse);
    expect(c.adminAvailable, isTrue);
    expect(link.logins, 1);
    expect(await c.installBle(package), isFalse);
    expect(link.logins, 2);
    expect(c.adminAvailable, isTrue);
    expect(c.connected, isTrue);
    expect(link.commands, [1]);
  });

  test('安装前重新核对 MAC、镜像、分区、配对、连接数和 MTU，失败时不关灯也不上传', () async {
    for (final setup in <void Function(_OnLink)>[
      (link) => link.overrides['device_id'] = 'ac123457abcd',
      (link) => link.overrides['capacity'] = _size - 1,
      (link) => link.overrides['pair_mode'] = true,
      (link) => link.overrides['pair_ap'] = true,
      (link) => link.connections = 2,
      (link) => link.before = _status(elf: 0x42),
      (link) => link.before = _status(dev: true),
      (link) => link.mtu = 80,
    ]) {
      final link = _OnLink();
      final c = LampController(
        const PanelPreferences(demo: false),
        bleLink: link,
      );
      addTearDown(c.dispose);
      expect(await c.addBle(_ControllerLink.peer), isTrue);
      expect(await c.loginBleManager('password'), isTrue);
      setup(link);
      expect(await c.installBle(package, turnOff: true), isFalse);
      expect(link.writes, isEmpty);
      expect(link.commands, isEmpty);
      expect(c.firmwareRun!.stage, UpdateStage.failed);
      expect(c.firmwareRun!.detail, isNotEmpty);
    }
  });

  test('自动关灯须显式同意，关灯未确认时不启动蓝牙升级', () async {
    final link = _OnLink()..refuseOff = true;
    final c = LampController(
      const PanelPreferences(demo: false),
      bleLink: link,
    );
    addTearDown(c.dispose);
    expect(await c.addBle(_ControllerLink.peer), isTrue);
    expect(await c.installBle(package), isFalse);
    expect(link.writes, isEmpty);
    expect(await c.installBle(package, turnOff: true), isFalse);
    expect(c.firmwareRun!.detail, contains('未确认关灯'));
    expect(link.writes, [false]);
    expect(link.commands, isEmpty);
    expect(c.lamp!.on, isTrue);
  });

  testWidgets('自动关灯后只按确认的 BLE 升级，LAN 恢复须等待启动验证并保留结果', (tester) async {
    const mac = 'ac123456abcd';
    final lan = _RouteLan()..restoreSession('active');
    final link = _OnLink();
    final c = LampController(
      const PanelPreferences(
        demo: false,
        devices: [
          SavedLamp('书桌灯', 'lamp.local', deviceId: mac),
          SavedLamp('书桌灯', 'ble:test-lamp', deviceId: mac),
        ],
      ),
      bleLink: link,
      createSession: (_) => lan,
    );
    addTearDown(c.dispose);
    await c.refresh(details: true);
    expect(c.usingBle, isTrue);
    await c.prepareFirmwareRoute();
    expect(c.linkLabel, 'BLE 已连接');
    final count = lan.probes;
    final stages = <UpdateStage>{};
    c.addListener(() {
      if (c.firmwareRun case final run?) stages.add(run.stage);
    });
    final update = c.installBle(package, turnOff: true);
    lan.available = true;
    c.onNetworkChanged();
    c.select(c.devices.first);
    expect(await c.updatePreferences(LinkMode.lan, false), isFalse);
    await tester.pump();
    expect(c.linkLabel, 'BLE 已连接');
    expect(c.lamp!.on, isFalse);
    expect(link.writes, [false]);
    expect(link.commands, [1, 2]);
    expect(lan.probes, count);
    await tester.pump(const Duration(seconds: 3));
    expect(await update, isTrue);
    await tester.pump();
    expect(c.linkLabel, 'LAN 已连接');
    expect(c.firmwareRun!.stage, UpdateStage.success);
    expect(c.firmwareRun!.device.deviceId, c.current!.deviceId);
    expect(stages, {
      UpdateStage.uploading,
      UpdateStage.installing,
      UpdateStage.reconnecting,
      UpdateStage.success,
    });
    // If the original receipt had been lost, the same LAN link may
    // independently verify this boot, but it must not upload again.
    c.firmwareRun = c.firmwareRun!.next(UpdateStage.unconfirmed);
    lan.overrides.addAll({
      'valid': true,
      'slot': 'ota_1',
      'version': package.version,
      'image': package.image,
      'boot': 'new',
    });
    await c.recheckUpdate();
    expect(c.firmwareRun!.stage, UpdateStage.success);
    expect(lan.uploads, 0);
    expect(link.commands, [1, 2]);
  });

  test('LAN 升级丢失应答后可用同灯蓝牙复核，不写入或重发升级命令', () async {
    const mac = 'ac123456abcd';
    final link = _OnLink()..reconnects = 1;
    final c = LampController(
      const PanelPreferences(
        demo: false,
        mode: LinkMode.ble,
        devices: [
          SavedLamp('书桌灯', 'lamp.local', deviceId: mac),
          SavedLamp('书桌灯', 'ble:test-lamp', deviceId: mac),
        ],
      ),
      bleLink: link,
    );
    addTearDown(c.dispose);
    await c.refresh(details: true);
    final run = FirmwareRun(
      c.devices.first,
      FirmwareImage.fromPackage(package),
      {'target': 'ota_1', 'slot': 'ota_0', 'boot': 'old'},
      UpdateStage.unconfirmed,
    );
    c.firmwareRun = run;
    await c.recheckUpdate();
    expect(c.firmwareRun!.stage, UpdateStage.success);
    c.firmwareRun = run;
    link.overrides['device_id'] = 'ac123457abcd';
    await c.recheckUpdate();
    expect(c.firmwareRun!.stage, UpdateStage.unconfirmed);
    expect(c.connected, isFalse);
    expect(link.writes, isEmpty);
    expect(link.commands, isEmpty);
  });

  test('蓝牙升级在关灯前取消，不发送写入或提交', () async {
    final link = _OnLink();
    final c = LampController(
      const PanelPreferences(demo: false),
      bleLink: link,
    );
    addTearDown(c.dispose);
    expect(await c.addBle(_ControllerLink.peer), isTrue);
    final job = c.installBle(package, turnOff: true);
    c.cancelBleUpdate();
    expect(await job, isFalse);
    expect(link.commands, isEmpty);
    expect(link.writes, isEmpty);
    expect(c.firmwareRun!.detail, contains('取消'));
  });

  test('采样只统计传输、校验和提交阶段，忽略任务未启动时的空栈记录', () {
    final metrics = BleTransferMetrics();
    void sample(int state, int heap, int largest, int stack) {
      final raw = _status(state: state);
      ByteData.sublistView(raw)
        ..setUint32(12, heap, Endian.little)
        ..setUint32(20, largest, Endian.little)
        ..setUint32(24, stack, Endian.little);
      metrics.record(BleStatus.decode(raw));
    }

    sample(1, 0, 0, 0);
    sample(2, 43000, 20000, 0);
    sample(3, 40000, 22000, 1024);
    sample(4, 44000, 21000, 960);
    sample(0, 0, 0, 0);
    expect(metrics.samples, 3);
    expect(metrics.freeHeap, 40000);
    expect(metrics.largest, 20000);
    expect(metrics.stackFree, 960);
    expect(package.slotRemaining, 0x1a9000 - _size);
  });

  test('连接和兼容性检查发生在 START 之前', () async {
    for (final link in [
      _Link()..mtu = 103,
      _Link()..mtu = 518,
      _Link()..before = _status(dev: true),
      _Link()..before = _status(elf: 0x42),
      _Link()..before = _status(state: 2),
    ]) {
      await expectLater(link.run(package), throwsA(isA<LampException>()));
      expect(link.commands, isEmpty);
    }
  });

  test('单连接和板端签名检查失败或 START 丢失均不写入和取消', () async {
    for (final link in [
      _Link()..refuseStart = true,
      _Link()..loseStart = true,
      _Link()..failure = _status(state: 5, error: 3),
    ]) {
      await expectLater(link.run(package), throwsA(isA<LampException>()));
      expect(link.commands, [1]);
      expect(link.frames, isEmpty);
    }
  });

  test('取消及数据写入失败只对当前传输发送一次 CANCEL', () async {
    for (final lost in [true, false]) {
      final link = _Link()..lostData = lost;
      await expectLater(
        link.run(package, cancel: () => link.frames.isNotEmpty),
        _error(lost ? '中断' : '取消'),
      );
      expect(link.commands, [1, 3]);
      expect(link.frames, hasLength(1));
      expect(link.reconnects, 0);
    }
    final wrong = _Link()..failure = _status(state: 2, total: _size, slot: 1);
    await expectLater(wrong.run(package), _error('进度异常'));
    expect(wrong.commands, [1]);
  });

  testWidgets('等待设备验签和实际写入，提交遭拒后不再写入或重连', (tester) async {
    final link = _Link();
    link.pending.addAll([
      _status(state: 1),
      _status(state: 2, total: _size),
      _status(state: 2, total: _size, done: 128),
      _status(state: 2, total: _size, done: 16384),
      _status(state: 2, total: _size, done: _size),
      _status(state: 3, total: _size, done: _size),
      _status(state: 5, error: 8, total: _size, done: _size),
    ]);
    final job = expectLater(link.run(package), _error('启动分区'));
    await tester.pump();
    expect(link.frames, isEmpty);
    await tester.pump(const Duration(milliseconds: 100));
    expect(link.done, 16384);
    await tester.pump(const Duration(milliseconds: 100));
    expect(link.done, _size);
    await tester.pump(const Duration(milliseconds: 100));
    await job;
    expect(link.commands, [1, 2]);
    expect(link.reconnects, 0);
  });

  testWidgets('提交应答丢失且首次重连失败时只重试连接', (tester) async {
    final link = _Link()
      ..loseCommit = true
      ..unavailable = 1;
    final job = link.run(package);
    await tester.pump();
    await tester.pump(const Duration(seconds: 3));
    await tester.pump(const Duration(seconds: 2));
    expect((await job).valid, isTrue);
    expect(link.reconnects, 2);
    expect(link.commands, [1, 2]);
  });

  for (final mtu in [104, 517]) {
    testWidgets('MTU $mtu 逐片确认、提交后重连并验证换槽和启动', (tester) async {
      final link = _Link()
        ..mtu = mtu
        ..loseCommit = mtu == 104;
      link.firstBoot = _status(slot: 1, elf: 0x42);
      final job = link.run(package, cancel: () => link.commands.contains(2));
      await tester.pump();
      expect(link.start, _manifest);
      expect(link.commands, [1, 2]);
      expect(link.reads, [0, 16384, _size, if (!link.loseCommit) _size]);
      final image = <int>[];
      for (final packet in link.frames) {
        expect(
          ByteData.sublistView(packet).getUint32(0, Endian.little),
          image.length,
        );
        expect(packet.length, lessThanOrEqualTo(mtu == 104 ? 101 : 244));
        image.addAll(packet.skip(4));
      }
      expect(image, _package().sublist(101));
      await tester.pump(const Duration(seconds: 3));
      expect(link.progress.last, lessThan(1));
      await tester.pump(const Duration(seconds: 2));
      final after = await job;
      expect(after.valid, isTrue);
      expect(after.slot, 1);
      expect(link.progress.last, 1);
      expect(link.reconnects, 1);
      expect(link.commands, [1, 2]);
    });
  }

  testWidgets('蓝牙 OTA 后镜像已确认但 MAC 不一致，保留验证结果并停止控灯', (tester) async {
    final link = _ManagedLink()..afterId = 'ac123457abcd';
    final controller = LampController(
      const PanelPreferences(demo: false, mode: LinkMode.ble),
      bleLink: link,
    );
    addTearDown(controller.dispose);
    expect(await controller.addBle(_ControllerLink.peer), isTrue);
    final job = controller.installBle(package);
    for (var i = 0; controller.busy && i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 250));
    }
    expect(await job, isTrue);
    expect(controller.updateFraction, 1);
    expect(controller.connected, isFalse);
    expect(link.connected, isFalse);
    expect(controller.current!.deviceId, 'ac123456abcd');
    expect(controller.error, contains('灯光状态未恢复'));
    expect(link.commands, [1, 2]);
  });

  for (final recover in [true, false]) {
    final description = recover
        ? '升级验证后首次灯光读取失败，第二次恢复新启动的状态'
        : '升级验证后持续无法读取灯光，保留成功结果并提示重新连接';
    testWidgets(description, (tester) async {
      final link = _ControllerLink(recover: recover);
      final controller = LampController(
        const PanelPreferences(demo: false, mode: LinkMode.ble),
        bleLink: link,
      )..setVisible(true);
      expect(await controller.addBle(_ControllerLink.peer), isTrue);
      expect(controller.lamp?.version, 15);
      // The state-mirror timer would fall due while OTA owns this connection.
      await tester.pump(const Duration(seconds: 24));
      controller.bleStatus = null; // Legacy BLE with no cached OTA details.
      final job = controller.installBle(package);
      await tester.pump();
      final before = controller.firmwareRun!.before;
      expect(before['slot'], 'ota_0');
      expect(before['target'], 'ota_1');
      expect(before['image'], BleStatus.decode(link.before).image);
      await tester.pump(const Duration(seconds: 3));
      expect(link.initialReads, 2); // Connection and OTA admission only.
      expect(link.restoreReads, 1);
      expect(controller.updateFraction, lessThan(1));
      for (var i = 0; controller.busy && i < 28; i++) {
        await tester.pump(const Duration(milliseconds: 250));
      }
      expect(controller.busy, isFalse);
      expect(await job, isTrue);
      expect(controller.updateFraction, 1);
      expect(controller.updateMessage, contains(package.version));
      expect(controller.updateMessage, contains('验证通过'));
      expect(controller.bleVersion, package.version);
      expect(controller.bleStatus?.image, package.image);
      expect(controller.bleStatus?.valid, isTrue);
      expect(controller.connected, recover);
      expect(controller.canAdjust, isFalse);
      if (recover) {
        expect(controller.lamp?.on, isFalse);
        expect(link.restoreReads, 2);
        expect(controller.lamp?.version, 1);
        expect(controller.brightness, 71);
        expect(controller.cct, 4100);
        expect(controller.error, isNull);
      } else {
        expect(link.restoreReads, greaterThan(1));
        expect(link.connected, isFalse);
        expect(controller.lightMessage, contains('灯光状态未恢复'));
        expect(controller.lightMessage, contains('重新连接'));
        expect(await controller.installBle(package), isFalse);
      }
      expect(link.commands, [1, 2]);
      expect(link.done, _size);
      controller.dispose();
    });
  }

  testWidgets('旧分区回滚或启动错误镜像均不报告成功', (tester) async {
    for (final after in [
      _status(valid: true),
      _status(slot: 1, elf: 0x63, valid: true),
      _status(elf: 0x42, valid: true),
      _status(slot: 1, elf: 0x42, valid: true, dev: true),
    ]) {
      final link = _Link()..after = after;
      final job = expectLater(link.run(package), throwsA(isA<LampException>()));
      await tester.pump();
      await tester.pump(const Duration(seconds: 3));
      await job;
      expect(link.commands, [1, 2]);
      expect(link.progress.last, lessThan(1));
    }
  });
}
