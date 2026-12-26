import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:xuanhui_app/credential_store.dart';
import 'package:xuanhui_app/lamp_connection.dart';
import 'package:xuanhui_app/lamp_controller.dart';

import 'routing_fixture.dart';

const _key = 'mac:$routeMac';
const _password = 'desk-lamp-test';
const _lanToken = 'lan-session-only';
const _bleToken = 'ble-session-only';
const _saved = DeviceSecret(password: _password, token: _lanToken);

class _Radio extends RoutingRadio {
  bool adminSet = true;
  bool omitMac = false;
  LampException? loginError;
  bool expired = false;
  int pdReads = 0;
  bool expireOnPd = false;
  final settings = <Json?>[];
  final logins = <Object?>[];
  final tokens = <String>[];
  int creations = 0;
  final firstReads = <(String, String?)>[];

  @override
  Future<Json> manage(String endpoint, {Json? body, String? token}) async {
    if (attempts.length > firstReads.length) firstReads.add((endpoint, token));
    if (token != null) tokens.add(token);
    switch (endpoint) {
      case 'status':
        return {
          if (!omitMac) 'device_id': reportedMac,
          'hostname': lanRoute.address,
          'admin_set': adminSet,
          'configured': true,
          'authenticated': token == _bleToken && !expired,
        };
      case 'manage':
        if (token != null) {
          settings.add(body);
          if (expired) throw const LampException('管理会话已过期', status: 401);
          return {...?body};
        }
        creations++;
        adminSet = true;
        return {'admin_set': true};
      case 'login':
        logins.add(body?['password']);
        if (loginError case final error?) throw error;
        expired = false;
        return {'token': _bleToken};
      case 'pd':
        pdReads++;
        if (expireOnPd) {
          expired = true;
          expireOnPd = false;
        }
        if (expired) throw const LampException('管理会话已过期', status: 401);
        return {'selected_mv': 15000};
      case 'light':
        return {'on': true, 'brightness': 33};
      case 'logout':
        return {};
      default:
        throw StateError(endpoint);
    }
  }
}

class _Lan extends LanLamp {
  _Lan() : super(lanRoute.address);
  bool available = true;
  final logins = <String>[];

  @override
  Future<Json> status() async {
    if (!available) throw const SocketException('LAN 不可用');
    return {
      'device_id': routeMac,
      'configured': true,
      'admin_set': true,
      'authenticated': sessionToken == _lanToken,
    };
  }

  @override
  Future<LampState> connect(String password) async {
    logins.add(password);
    restoreSession(_lanToken);
    return read();
  }

  @override
  Future<LampState> read() async {
    if (!available) throw const SocketException('LAN 不可用');
    if (sessionToken != _lanToken) {
      throw const LampException('请登录', status: 401);
    }
    return const LampState(on: true, brightness: 71);
  }

  @override
  Future<void> logout({Duration? timeout}) async => clearSession();
}

class _LockedStore extends MemoryCredentialStore {
  @override
  Future<void> write(String key, DeviceSecret secret) async {}
}

class _Rig {
  _Rig({MemoryCredentialStore? store})
    : store = store ?? MemoryCredentialStore();
  final MemoryCredentialStore store;
  final radio = _Radio();
  final lan = _Lan();

  LampController start({
    List<SavedLamp> devices = const [bleRoute],
    PanelPreferences? restored,
  }) {
    final c = LampController(
      restored ??
          PanelPreferences(
            demo: false,
            address: devices.first.address,
            devices: devices,
          ),
      credentialStore: store,
      bleLink: radio,
      createSession: (_) => lan,
    );
    addTearDown(c.dispose);
    return c;
  }

  void checkIsolation(LampController c) {
    expect(radio.firstReads, everyElement(('status', null)));
    expect(radio.tokens, isNotEmpty);
    expect(radio.tokens, everyElement(_bleToken));
    expect(store.snapshot.values.join(), isNot(contains(_bleToken)));
    for (final secret in [_password, _lanToken, _bleToken]) {
      expect(c.preferences.encode(), isNot(contains(secret)));
    }
  }
}

void main() {
  testWidgets('LAN 登录后自动回退至 BLE 复用密码，回切 LAN 无需重新输入', (tester) async {
    final rig = _Rig();
    final c = rig.start(devices: const [lanRoute, bleRoute]);
    final device = (await c.identify(lanRoute.address))!;
    expect(await c.activate(device, password: _password), isTrue);
    expect(rig.lan.logins, [_password]);
    rig.lan.available = false;
    await c.refresh(details: true);
    await tester.pump();
    expect(c.usingBle, isTrue);
    expect(c.adminAvailable, isTrue);
    expect(c.current!.hasSavedPassword, isTrue);
    expect(rig.radio.logins, [_password]);
    expect(rig.store.snapshot, {_key: _saved.encode()});
    rig.lan.available = true;
    c.onNetworkChanged();
    await tester.pump();
    expect(c.linkLabel, 'LAN 已连接');
    expect(rig.lan.logins, [_password]);
    expect(rig.lan.sessionToken, _lanToken);
    rig.checkIsolation(c);
  });

  test('BLE 首次设密后快速添加同灯 LAN，使用同一条系统凭据', () async {
    final rig = _Rig();
    rig.radio.adminSet = false;
    final c = rig.start();
    await c.refresh(details: true);
    expect(await c.loginBleManager(_password), isTrue);
    expect(rig.radio.creations, 1);
    expect(rig.radio.logins, [_password]);
    expect(rig.store.snapshot, {
      _key: const DeviceSecret(password: _password).encode(),
    });
    final target = (await c.identifyPairedLan(c.current!))!;
    expect(target.hasSavedPassword, isTrue);
    expect(await c.activateWithSavedPassword(target), isTrue);
    expect(c.linkLabel, 'LAN 已连接');
    expect(rig.lan.logins, [_password]);
    expect(rig.store.snapshot, {_key: _saved.encode()});
    rig.checkIsolation(c);
  });

  testWidgets('更改连接偏好时保留正在使用的蓝牙，启用自动后先验证 LAN 再切回', (tester) async {
    final rig = _Rig();
    await rig.store.write(_key, _saved);
    rig.lan.available = false;
    final c = rig.start(devices: const [lanRoute, bleRoute]);
    await c.refresh(details: true);
    await tester.pump();
    expect(c.usingBle, isTrue);
    expect(c.adminAvailable, isTrue);
    await c.updatePreferences(LinkMode.ble, false);
    rig.lan.available = true;
    c.onNetworkChanged();
    await tester.pump(const Duration(seconds: 35));
    expect(c.linkLabel, 'BLE 已连接');
    expect(c.adminAvailable, isTrue);
    await c.updatePreferences(LinkMode.automatic, false);
    await tester.pump();
    expect(c.linkLabel, 'LAN 已连接');
    expect(c.adminAvailable, isTrue);
    expect(rig.radio.attempts, hasLength(1));
    expect(rig.radio.logins, [_password]);
    rig.checkIsolation(c);
  });

  test('系统拒绝保存时仅在内存共用密码，退出后清除', () async {
    final rig = _Rig(store: _LockedStore());
    final c = rig.start(devices: const [lanRoute, bleRoute]);
    final device = (await c.identify(lanRoute.address))!;
    expect(await c.activate(device, password: _password), isTrue);
    expect(c.current!.hasSavedPassword, isFalse);
    expect(c.canReusePassword(c.current!), isTrue);
    rig.lan.available = false;
    await c.refresh(details: true);
    expect(c.usingBle, isTrue);
    expect(c.adminAvailable, isTrue);
    expect(rig.radio.logins, [_password]);
    expect(await c.logout(), isTrue);
    expect(c.canReusePassword(device), isFalse);
    expect(c.canReusePassword(c.current!), isFalse);
    expect(rig.store.snapshot, isEmpty);
    rig.checkIsolation(c);
  });

  test('仅 BLE 重启后可用已有密码，主动退出不自动重登，手动登录无需重新输入', () async {
    final rig = _Rig();
    await rig.store.write(_key, _saved);
    final c = rig.start();
    await c.refresh(details: true);
    expect(c.adminAvailable, isTrue);
    expect(await c.logoutBleManager(), isTrue);
    await c.refresh(details: true);
    expect(c.connected, isTrue);
    expect(c.adminAvailable, isFalse);
    expect(c.current!.hasSavedPassword, isTrue);
    expect(rig.radio.logins, [_password]);
    expect(await c.activateWithSavedPassword(c.current!), isTrue);
    expect(c.adminAvailable, isTrue);
    expect(rig.radio.logins, [_password, _password]);
    expect(rig.store.snapshot, {_key: _saved.withToken(null).encode()});
    rig.checkIsolation(c);
    await c.forgetSavedPassword();
    expect(c.current!.hasSavedPassword, isFalse);
    expect(rig.store.snapshot, isEmpty);
    await c.disconnectBle();
    await c.reconnectBle();
    expect(c.connected, isTrue);
    expect(c.adminAvailable, isFalse);
    expect(rig.radio.logins, hasLength(2));
  });

  test('BLE 主动退出后 LAN 恢复不自动登录，手动登录仍能用同一密码', () async {
    final rig = _Rig();
    await rig.store.write(_key, _saved);
    final c = rig.start(devices: const [lanRoute, bleRoute]);
    await c.refresh(details: true);
    expect(c.linkLabel, 'LAN 已连接');
    rig.lan.available = false;
    await c.refresh(details: true);
    expect(c.usingBle, isTrue);
    expect(c.adminAvailable, isTrue);
    expect(await c.logoutBleManager(), isTrue);
    expect(c.connected, isTrue);
    expect(c.adminAvailable, isFalse);
    expect((await rig.store.read(_key))?.token, isNull);
    rig.lan.available = true;
    await c.updatePreferences(LinkMode.lan, false);
    await c.refresh(details: true);
    expect(c.current!.address, lanRoute.address);
    expect(c.adminAvailable, isFalse);
    expect(rig.lan.logins, isEmpty);
    expect(await c.activateWithSavedPassword(c.current!), isTrue);
    expect(rig.lan.logins, [_password]);
    expect(c.adminAvailable, isTrue);
    expect(rig.store.snapshot, {_key: _saved.encode()});
    rig.checkIsolation(c);
  });

  test('LAN 主动退出后重启 App 并切换 BLE 仍能控灯，仅手动恢复管理登录', () async {
    final original = _Rig();
    await original.store.write(_key, _saved);
    final c = original.start(devices: const [lanRoute, bleRoute]);
    await c.refresh(details: true);
    expect(await c.logout(), isTrue);
    final rig = _Rig(store: original.store);
    final next = rig.start(
      restored: PanelPreferences.decode(c.preferences.encode()),
    );
    await next.updatePreferences(LinkMode.ble, false);
    await next.refresh(details: true);
    expect(next.linkLabel, 'BLE 已连接');
    expect(next.canAdjust, isTrue);
    expect(next.adminAvailable, isFalse);
    expect(rig.radio.logins, isEmpty);
    expect(await next.activateWithSavedPassword(next.current!), isTrue);
    expect(next.adminAvailable, isTrue);
    expect(rig.radio.logins, [_password]);
    rig.checkIsolation(next);
  });

  test('BLE 不记住密码时本次运行可快速登录 LAN，不写入系统凭据或偏好设置', () async {
    final rig = _Rig();
    final c = rig.start();
    await c.refresh(details: true);
    expect(await c.loginBleManager(_password, remember: false), isTrue);
    expect(c.adminAvailable, isTrue);
    expect(rig.store.snapshot, isEmpty);
    final target = (await c.identifyPairedLan(c.current!))!;
    expect(await c.activateWithSavedPassword(target), isTrue);
    expect(rig.lan.logins, [_password]);
    expect(rig.store.snapshot, isEmpty);
    rig.checkIsolation(c);
  });

  test('LAN 不记住密码时本次运行可回退到 BLE，重启后不再自动登录', () async {
    final rig = _Rig();
    final c = rig.start(devices: const [lanRoute, bleRoute]);
    final device = (await c.identify(lanRoute.address))!;
    expect(
      await c.activate(device, password: _password, remember: false),
      isTrue,
    );
    rig.lan.available = false;
    await c.refresh(details: true);
    expect(c.usingBle, isTrue);
    expect(c.adminAvailable, isTrue);
    expect(rig.radio.logins, [_password]);
    expect(rig.store.snapshot, isEmpty);
    rig.checkIsolation(c);
    final fresh = _Rig(store: rig.store);
    final next = fresh.start(
      restored: PanelPreferences.decode(c.preferences.encode()),
    );
    await next.updatePreferences(LinkMode.ble, false);
    await next.refresh(details: true);
    expect(next.connected, isTrue);
    expect(next.adminAvailable, isFalse);
    expect(fresh.radio.logins, isEmpty);
  });

  test('蓝牙断开再连接重新核对完整 MAC 并建立新会话', () async {
    final rig = _Rig();
    await rig.store.write(_key, _saved);
    final c = rig.start();
    await c.refresh(details: true);
    expect(c.adminAvailable, isTrue);
    await c.disconnectBle();
    expect(c.adminAvailable, isFalse);
    await c.reconnectBle();
    expect(c.adminAvailable, isTrue);
    expect(rig.radio.firstReads, hasLength(2));
    expect(rig.radio.logins, [_password, _password]);
    rig.checkIsolation(c);
    await c.disconnectBle();
    rig.radio.reportedMac = otherRouteMac;
    await c.reconnectBle();
    expect(c.connected, isFalse);
    expect(rig.radio.logins, hasLength(2));
    expect(rig.store.snapshot, {_key: _saved.encode()});
  });

  test('蓝牙会话过期时自动重新登录，读取供电信息成功且保留 LAN 令牌', () async {
    final rig = _Rig();
    await rig.store.write(_key, _saved);
    final c = rig.start();
    await c.refresh(details: true);
    rig.radio.expireOnPd = true;
    expect(await c.refreshManagement(), isTrue);
    expect(c.adminAvailable, isTrue);
    expect(c.current!.pd?['selected_mv'], 15000);
    expect(rig.radio.pdReads, 2);
    expect(rig.radio.logins, [_password, _password]);
    expect(rig.store.snapshot, {_key: _saved.encode()});
    rig.checkIsolation(c);
  });

  test('蓝牙配置写入遇到 401 时恢复管理登录，只有重新确认后才能再次写入', () async {
    final rig = _Rig();
    await rig.store.write(_key, _saved);
    final c = rig.start();
    await c.refresh(details: true);
    rig.radio.expired = true;
    expect(await c.changeManagement('lan_enabled', false), isFalse);
    expect(c.adminAvailable, isTrue);
    expect(rig.radio.logins, [_password, _password]);
    expect(rig.radio.settings, [
      {'lan_enabled': false},
    ]);
    expect(await c.changeManagement('lan_enabled', false), isTrue);
    expect(rig.radio.settings, hasLength(2));
    expect(c.current!.status['lan_enabled'], isFalse);
    rig.checkIsolation(c);
  });

  test('完整 MAC 不符时即使另一盏同尾号灯也有密码，仍拒绝自动登录', () async {
    final rig = _Rig();
    await rig.store.write(_key, _saved);
    await rig.store.write(
      'mac:$otherRouteMac',
      const DeviceSecret(password: 'other-lamp'),
    );
    rig.radio.reportedMac = otherRouteMac;
    final c = rig.start();
    await c.refresh(details: true);
    expect(c.connected, isFalse);
    expect(rig.radio.logins, isEmpty);
    expect(rig.store.snapshot, hasLength(2));
  });

  test('没有完整 MAC 的蓝牙记录不能借用旧地址或同名灯具的密码', () async {
    final rig = _Rig();
    for (final key in [
      _key,
      'ble:peripheral',
      'peripheral',
      lanRoute.address,
      bleRoute.name,
    ]) {
      await rig.store.write(key, _saved);
    }
    rig.radio.omitMac = true;
    final c = rig.start(devices: const [SavedLamp('玄晖', 'ble:peripheral')]);
    await c.refresh(details: true);
    expect(c.connected, isTrue);
    expect(c.current!.hasSavedPassword, isFalse);
    expect(c.adminAvailable, isFalse);
    expect(rig.radio.logins, isEmpty);
    expect(rig.radio.tokens, isEmpty);
  });

  test('恢复出厂后禁止用已保存密码自动创建管理员', () async {
    final rig = _Rig();
    await rig.store.write(_key, _saved);
    rig.radio.adminSet = false;
    final c = rig.start();
    await c.refresh(details: true);
    expect(c.connected, isTrue);
    expect(c.adminAvailable, isFalse);
    expect(rig.radio.creations, 0);
    expect(rig.radio.logins, isEmpty);
  });

  for (final invalid in [true, false]) {
    test('BLE 自动登录${invalid ? '密码失效' : '暂时受限'}时保留控灯，不循环重试', () async {
      final rig = _Rig();
      await rig.store.write(_key, _saved);
      rig.radio.loginError = invalid
          ? const LampException('密码错误', status: 401, invalidCredentials: true)
          : const LampException('请稍后重试', status: 429);
      final c = rig.start();
      await c.refresh(details: true);
      await c.refresh(details: true);
      expect(c.connected, isTrue);
      expect(c.canAdjust, isTrue);
      expect(c.adminAvailable, isFalse);
      expect(rig.radio.logins, [_password]);
      expect(c.current!.hasSavedPassword, !invalid);
      if (invalid) {
        expect((await rig.store.read(_key))?.password, isNull);
      } else {
        expect(rig.store.snapshot, {_key: _saved.encode()});
      }
    });
  }

  for (final removeLan in [true, false]) {
    test('移除${removeLan ? 'LAN' : '蓝牙'}保留同灯密码，最后一条连接移除后清除凭据', () async {
      final rig = _Rig();
      await rig.store.write(_key, _saved);
      rig.lan.available = !removeLan;
      final c = rig.start(devices: const [lanRoute, bleRoute]);
      await c.refresh(details: true);
      expect(c.usingBle, removeLan);
      final standby = c.devices.singleWhere((d) => d != c.current);
      expect(await c.remove(standby), isTrue);
      final saved = await rig.store.read(_key);
      expect(saved?.password, _password);
      expect(saved?.token, removeLan ? null : _lanToken);
      expect(c.current!.hasSavedPassword, isTrue);
      expect(await c.remove(c.current!), isTrue);
      expect(rig.store.snapshot, isEmpty);
    });
  }
}
