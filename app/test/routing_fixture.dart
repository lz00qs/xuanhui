import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:xuanhui_app/ble_link.dart';
import 'package:xuanhui_app/credential_store.dart';
import 'package:xuanhui_app/lamp_connection.dart';
import 'package:xuanhui_app/lamp_controller.dart';

const routeMac = '00112233b9f8';
const otherRouteMac = '00112244b9f8';
const lanRoute = SavedLamp('玄晖', 'desk.local', deviceId: routeMac);
const bleRoute = SavedLamp('玄晖', 'ble:peripheral', deviceId: routeMac);
const otherRoute = SavedLamp('玄晖', 'other.local', deviceId: otherRouteMac);

class RoutingRadio extends Fake
    implements BleLink, BleReconnectLink, BleManagementLink {
  final attempts = <String>[];
  final manual = <String>[];
  String reportedMac = routeMac;
  Completer<void>? opening;
  bool available = true;
  int writes = 0;

  @override
  bool connected = false;
  @override
  bool get supportsManagement => true;
  @override
  Stream<LampState> get states => const Stream.empty();
  @override
  Stream<void> get disconnected => const Stream.empty();

  @override
  Future<LampState> reconnectKnown(String id) async {
    attempts.add(id);
    await opening?.future;
    if (!available) throw const LampException('蓝牙不可用');
    connected = true;
    return read();
  }

  @override
  Future<LampState> connect(
    String id, {
    void Function(BlePairingStep)? onPairing,
  }) async {
    manual.add(id);
    throw StateError('自动切换不得启动配对');
  }

  @override
  Future<void> disconnect() async => connected = false;

  @override
  Future<Json> manage(String endpoint, {Json? body, String? token}) async {
    switch (endpoint) {
      case 'login':
        if (body?['password'] != 'test') throw StateError('密码不符');
        return {'token': 'radio'};
      case 'light':
        if (token != 'radio') throw StateError('蓝牙令牌不符');
        return {'on': true, 'brightness': 33};
      case 'status':
        return {
          'device_id': reportedMac,
          'admin_set': true,
          'authenticated': token == 'radio',
        };
      case 'logout':
        return {};
      default:
        throw StateError(endpoint);
    }
  }

  @override
  Future<LampState> read() async => const LampState(on: true, brightness: 33);

  @override
  Future<LampState> write({bool? on, int? brightness, int? cct}) async {
    writes++;
    return read();
  }
}

class _Lan extends LanLamp {
  _Lan(this.rig, super.address);
  final RoutingFixture rig;

  @override
  Future<Json> status() async {
    if (address == lanRoute.address) {
      rig.probes++;
      await rig.gate?.future;
      if (!rig.available) throw const SocketException('离线');
    }
    return {
      'device_id': address == lanRoute.address
          ? rig.reportedMac
          : otherRouteMac,
      'configured': true,
      'authenticated': authenticated,
    };
  }

  @override
  Future<void> logout({Duration? timeout}) async => clearSession();

  @override
  Future<Json> configureWifi(Json config) async {
    throw const LampException('测试网络密码不正确', status: 409);
  }

  @override
  Future<LampState> connect(String password) async {
    rig.logins++;
    await rig.loginGate?.future;
    restoreSession('new');
    return read();
  }

  @override
  Future<LampState> read() async {
    if (address == otherRoute.address) {
      return const LampState(on: true, brightness: 88);
    }
    if (!rig.available || !rig.readable) throw const SocketException('读取失败');
    if (!authenticated) throw const LampException('需登录', status: 401);
    return rig.lanState;
  }

  @override
  Future<LampState> write({bool? on, int? brightness, int? cct}) async {
    rig.writes++;
    if (!rig.available) throw TimeoutException('未确认写入');
    return read();
  }
}

class RoutingFixture {
  final radio = RoutingRadio();
  LampState lanState = const LampState(on: true, brightness: 71);
  final store = MemoryCredentialStore();
  bool available = true, readable = true;
  String reportedMac = routeMac;
  int probes = 0, logins = 0, writes = 0;
  Completer<void>? gate, loginGate;

  Future<LampController> start({
    LinkMode mode = LinkMode.automatic,
    List<SavedLamp> devices = const [bleRoute, lanRoute],
    String? token = 'saved',
  }) async {
    for (final id in [routeMac, otherRouteMac]) {
      await store.write(
        'mac:$id',
        DeviceSecret(password: 'test', token: token),
      );
    }
    return LampController(
      PanelPreferences(
        demo: false,
        mode: mode,
        address: bleRoute.address,
        devices: devices,
      ),
      credentialStore: store,
      bleLink: radio,
      createSession: (address) => _Lan(this, address),
    )..setVisible(true);
  }
}
