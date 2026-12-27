import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/gestures.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xuanhui_app/credential_store.dart';
import 'package:xuanhui_app/design.dart';
import 'package:xuanhui_app/desktop_controls.dart';
import 'package:xuanhui_app/discovery.dart';
import 'package:xuanhui_app/lamp_connection.dart';
import 'package:xuanhui_app/lamp_controller.dart';
import 'package:xuanhui_app/main.dart';
import 'package:xuanhui_app/management.dart';

class _MockLampServer {
  _MockLampServer._(this.server);

  final HttpServer server;
  String project = 'xuanhui-hub';
  String model = 'XH-HUB-01';
  String hostname = 'xuanhui-hub-a1b2.local';
  String? deviceId;
  String name = '玄晖';
  String version = '1.0.0';
  String boot = 'b338463acf03173d';
  String password = 'mock-admin-password';
  String? activeToken;
  int _tokenSeq = 0;

  bool on = false;
  int brightness = 60;
  int cctK = 3500;
  int minPct = 1;
  int maxPct = 100;
  int fullMw = 36000;
  int idleMw = 1000;
  int lightVersion = 10;
  int appliedVersion = 10;
  int sampleMs = 1000;
  bool fading = false;
  String outputState = 'idle';
  bool outputEn = false;
  bool outputActive = false;
  bool webStartReady = true;
  bool sampleSourceReady = true;
  int pwmCapCounts = 8192;
  int inputBudgetMw = 40500;

  // Test instrumentation
  final List<Json> lightPosts = [];
  int lightGets = 0;
  int statusGets = 0;
  int loginPosts = 0;
  int inFlightLightPosts = 0;
  int maxInFlightLightPosts = 0;
  Duration postDelay = Duration.zero;
  bool stallNextLightPost = false;
  void Function()? onStalledPostStarted;
  bool simulatePendingOnPost = false;
  bool failAll = false;
  int? forceLightPostStatus;
  String? forceLightPostError;

  String get address => '127.0.0.1:${server.port}';

  static Future<_MockLampServer> start() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final mock = _MockLampServer._(server);
    unawaited(mock._serve());
    return mock;
  }

  Future<void> _serve() async {
    await for (final req in server) {
      unawaited(_handle(req));
    }
  }

  bool _authorized(HttpRequest req) {
    final token = req.headers.value('X-XH-Session');
    return activeToken != null && token == activeToken;
  }

  Json _statusPayload(bool authed) => {
    'configured': true,
    'authenticated': authed,
    'device_id': ?deviceId,
    if (deviceId != null) 'admin_set': true,
    if (deviceId != null && authed) 'device_name': name,
    if (authed) 'homekit': true,
    if (authed)
      'lamp_power': {
        'full_mw': fullMw,
        'idle_mw': idleMw,
        'min_pct': minPct,
        'max_pct': maxPct,
      },
    'connecting': false,
    'recovery_ap': false,
    'error': '',
    'ip': '127.0.0.1',
    'ssid': 'TestWiFi',
    'hostname': hostname,
    'project': project,
    'model': model,
    'version': version,
    'image': '0' * 64,
    'boot': boot,
    'slot': 'ota_0',
    'valid': true,
    'target': 'ota_1',
    'capacity': 1740800,
  };

  Json _lightPayload() {
    sampleMs += 50;
    final pending = lightVersion != appliedVersion;
    return {
      'boot': boot,
      'version': lightVersion,
      'on': on,
      'brightness': brightness,
      'cct_k': cctK,
      'pending': pending,
      'fading': fading,
      'output': {
        'applied_version': appliedVersion,
        'sample_ms': sampleMs,
        'fixture': false,
        'state': outputState,
        'source': 'gpio_ledc',
        'en': outputEn,
        'active': outputActive,
        'warm_count': outputActive ? 1200 : 0,
        'cool_count': outputActive ? 1000 : 0,
        'period': 8192,
        'measured_brightness': null,
      },
      'power': {
        'protocol': 'pd',
        'pd_state': 'ambiguous',
        'requested_position': 4,
        'requested_mv': 15000,
        'advertised_mw': 45000,
        'available_ma': 3000,
        'inferred_mv': null,
        'nominal_floor_mv': 5000,
        'measured_vbus_mv': null,
        'measured_input_ma': null,
        'measured_input_mw': null,
        'local_start': false,
        'web_start_ready': !on && webStartReady,
        'min_pct': minPct,
        'max_pct': maxPct,
        'sample_offer_mw': 45000,
        'sample_source_ready': sampleSourceReady,
        'pwm_cap_counts': pwmCapCounts,
        'input_budget_mw': inputBudgetMw,
        'led_budget_mw': null,
        'estimated_led_mw': null,
        'scale_ppm': outputActive ? 1000000 : 0,
        'reason': fullMw == 0
            ? 'lamp_input_unset'
            : outputActive
            ? 'sample_active'
            : 'off',
        'confidence': 'none',
      },
    };
  }

  Future<void> _sendText(HttpResponse res, int code, String text) async {
    res.statusCode = code;
    res.headers.contentType = ContentType('text', 'plain', charset: 'utf-8');
    res.write(text);
    await res.close();
  }

  Future<void> _sendJson(HttpResponse res, Object payload) async {
    res.statusCode = HttpStatus.ok;
    res.headers.contentType = ContentType.json;
    res.write(jsonEncode(payload));
    await res.close();
  }

  Future<void> _handle(HttpRequest req) async {
    if (failAll) {
      await req.response.detachSocket().then((s) => s.destroy());
      return;
    }
    final path = req.uri.path;
    final method = req.method;
    if (method == 'POST' && req.headers.value('X-XH-Request') != '1') {
      await _sendText(req.response, HttpStatus.forbidden, '请求来源无效');
      return;
    }
    if (method == 'GET' && path == '/api/status') {
      statusGets++;
      await _sendJson(req.response, _statusPayload(_authorized(req)));
      return;
    }
    if (method == 'POST' && path == '/api/login') {
      loginPosts++;
      final raw = await utf8.decoder.bind(req).join();
      final body = jsonDecode(raw) as Json;
      if (body['password'] != password) {
        await _sendText(req.response, HttpStatus.unauthorized, '管理密码错误，请重新输入');
        return;
      }
      _tokenSeq++;
      activeToken = 'tok-${_tokenSeq.toString().padLeft(4, '0')}';
      await _sendJson(req.response, {'token': activeToken});
      return;
    }
    if (method == 'POST' && path == '/api/manage' && deviceId != null) {
      if (!_authorized(req)) {
        await _sendText(req.response, HttpStatus.unauthorized, '请重新登录');
        return;
      }
      final change = jsonDecode(await utf8.decoder.bind(req).join()) as Json;
      expect(change.keys, ['device_name']);
      name = change['device_name'] as String;
      await _sendJson(req.response, _statusPayload(true));
      return;
    }
    if (method == 'POST' && path == '/api/logout') {
      if (!_authorized(req)) {
        await _sendText(req.response, HttpStatus.unauthorized, '请重新登录');
        return;
      }
      activeToken = null;
      await _sendJson(req.response, {});
      return;
    }
    if (path == '/api/light') {
      if (!_authorized(req)) {
        await _sendText(req.response, HttpStatus.unauthorized, '请登录');
        return;
      }
      if (method == 'GET') {
        lightGets++;
        if (simulatePendingOnPost && appliedVersion < lightVersion) {
          appliedVersion = lightVersion;
          outputState = on ? 'running' : 'idle';
          outputEn = on;
          outputActive = on;
          fading = false;
        }
        await _sendJson(req.response, _lightPayload());
        return;
      }
      if (method == 'POST') {
        final raw = await utf8.decoder.bind(req).join();
        final body = jsonDecode(raw) as Json;
        lightPosts.add(body);
        inFlightLightPosts++;
        if (inFlightLightPosts > maxInFlightLightPosts) {
          maxInFlightLightPosts = inFlightLightPosts;
        }
        try {
          if (stallNextLightPost) {
            stallNextLightPost = false;
            onStalledPostStarted?.call();
            await Future<void>.delayed(const Duration(seconds: 2));
            return;
          }
          if (postDelay > Duration.zero) {
            await Future<void>.delayed(postDelay);
          }
          if (forceLightPostStatus != null) {
            final code = forceLightPostStatus!;
            final msg = forceLightPostError ?? '灯控暂不可用';
            forceLightPostStatus = null;
            forceLightPostError = null;
            await _sendText(req.response, code, msg);
            return;
          }
          if (body.containsKey('on')) {
            final nextOn = body['on'] as bool;
            if (nextOn && !on && !webStartReady) {
              await _sendText(
                req.response,
                HttpStatus.conflict,
                '灯控暂不可用，请检查供电和灯具功率设置，松开按键后重试',
              );
              return;
            }
            on = nextOn;
          }
          if (body.containsKey('brightness')) {
            brightness = (body['brightness'] as int).clamp(minPct, maxPct);
          }
          if (body.containsKey('cct_k')) {
            cctK = body['cct_k'] as int;
          }
          lightVersion++;
          if (!simulatePendingOnPost) {
            appliedVersion = lightVersion;
            outputState = on ? 'running' : 'idle';
            outputEn = on;
            outputActive = on;
          }
          await _sendJson(req.response, _lightPayload());
          return;
        } finally {
          inFlightLightPosts--;
        }
      }
    }
    await _sendText(req.response, HttpStatus.notFound, '未找到接口');
  }

  void applyWheelChange({bool? on, int? brightness, int? cctK}) {
    if (on != null) {
      this.on = on;
      outputEn = on;
      outputActive = on;
      outputState = on ? 'running' : 'idle';
    }
    if (brightness != null) this.brightness = brightness;
    if (cctK != null) this.cctK = cctK;
    lightVersion++;
    appliedVersion = lightVersion;
  }

  Future<void> close() => server.close(force: true);
}

void main() {
  HttpOverrides? savedOverrides;
  setUpAll(() {
    savedOverrides = HttpOverrides.current;
    HttpOverrides.global = null;
  });
  tearDownAll(() {
    HttpOverrides.global = savedOverrides;
  });

  test('灯具关灯时的状态回包 供电正常而非限亮，且解析 mDNS 服务主机名', () {
    final offState = LampState.fromJson({
      'boot': 'b338463acf03173d',
      'version': 52,
      'on': false,
      'brightness': 100,
      'cct_k': 3472,
      'pending': false,
      'fading': false,
      'output': {
        'applied_version': 52,
        'sample_ms': 61754172,
        'fixture': false,
        'state': 'idle',
        'source': 'gpio_ledc',
        'en': false,
        'active': false,
        'warm_count': 0,
        'cool_count': 0,
        'period': 8192,
      },
      'power': {
        'protocol': 'pd',
        'pd_state': 'ambiguous',
        'requested_mv': 15000,
        'available_ma': 3000,
        'local_start': false,
        'web_start_ready': true,
        'min_pct': 1,
        'max_pct': 100,
        'sample_offer_mw': 45000,
        'sample_source_ready': true,
        'pwm_cap_counts': 8192,
        'input_budget_mw': 40500,
        'scale_ppm': 0,
        'reason': 'off',
      },
    });
    expect(offState.supplyKind, SupplyKind.normal);
    expect(offState.isPowerLimited, isFalse);
    expect(offState.canStart, isTrue);
    expect(offState.protocolLabel, 'USB PD');
    expect(supplyLabel(offState), 'PD 15 V 供电正常');

    expect(
      discoveredLampFromService('xuanhui-hub.local.', 80)?.address,
      'xuanhui-hub.local',
    );
    expect(
      discoveredLampFromService('XuanHui-Hub-A1B2.local.', 8080)?.address,
      'xuanhui-hub-a1b2.local:8080',
    );
    expect(discoveredLampFromService('printer.local.', 80), isNull);
  });

  test('LAN 手动添加、身份校验、登录会话、401 清理及不落盘凭证', () async {
    final mock = await _MockLampServer.start();
    addTearDown(mock.close);

    PanelPreferences? persisted;
    final controller = LampController(
      const PanelPreferences(mode: LinkMode.lan, demo: false, devices: []),
      savePreferences: (p) async => persisted = p,
      createSession: (addr) =>
          LanLamp(addr, timeout: const Duration(milliseconds: 500)),
      pollInterval: const Duration(milliseconds: 120),
      fastPollInterval: const Duration(milliseconds: 60),
    );
    addTearDown(controller.dispose);

    // Non-XuanHui identity is rejected by GET /api/status.
    mock.project = 'other-device';
    final rejected = await controller.identify(mock.address);
    expect(rejected, isNull);
    expect(controller.error, '此地址未识别为玄晖灯具');

    // Valid XuanHui identity succeeds.
    mock.project = 'xuanhui-hub';
    final device = await controller.identify(mock.address);
    expect(device, isNotNull);
    expect(device!.status['version'], '1.0.0');
    expect(device.status['hostname'], 'xuanhui-hub-a1b2.local');

    // Wrong password returns firmware plain-text error.
    final badLogin = await controller.activate(device, password: 'wrong');
    expect(badLogin, isFalse);
    expect(controller.error, '管理密码错误，请重新输入');
    expect(device.signedIn, isFalse);

    // Valid login succeeds and persists no credentials.
    final ok = await controller.activate(device, password: mock.password);
    expect(ok, isTrue);
    expect(controller.connected, isTrue);
    expect(controller.linkLabel, 'LAN 已连接');
    final encoded = persisted!.encode();
    expect(encoded, isNot(contains(mock.password)));
    expect(encoded, isNot(contains(mock.activeToken!)));

    // Session invalidated externally -> 401 clears session and shows 待登录.
    mock.activeToken = 'other-client-session';
    await controller.refresh(details: true);
    expect(device.online, isTrue);
    expect(device.signedIn, isFalse);
    expect(controller.linkLabel, '待登录');
    expect(controller.error, '会话已失效，请重新登录');

    // Re-login restores LAN 已连接.
    final relogin = await controller.activate(device, password: mock.password);
    expect(relogin, isTrue);
    expect(controller.connected, isTrue);
    expect(controller.linkLabel, 'LAN 已连接');
  });

  test('旧固件升级后按 MAC 迁移凭据，改名、重启及同名设备互不干扰', () async {
    final mock = await _MockLampServer.start();
    addTearDown(mock.close);
    final store = MemoryCredentialStore();
    final c = LampController(
      const PanelPreferences(demo: false),
      credentialStore: store,
    );
    addTearDown(c.dispose);
    final lamp = (await c.identify(mock.address))!;
    expect(await c.activate(lamp, password: mock.password), isTrue);
    expect(c.canRename, isFalse);
    expect(await c.saveDeviceName('离线别名'), isFalse);
    expect(store.snapshot.keys, [mock.address]);
    mock.deviceId = 'ac123456a1b2';
    await c.refresh(details: true);
    expect(store.snapshot.keys, ['mac:ac123456a1b2']);
    expect(c.canRename, isTrue);
    expect(await c.saveDeviceName('玄关灯 🌙'), isTrue);
    expect(mock.name, '玄关灯 🌙');
    final prefs = PanelPreferences.decode(c.preferences.encode());
    expect(prefs.devices.single.name, mock.name);
    expect(prefs.devices.single.deviceId, mock.deviceId);
    expect(prefs.address, mock.address);
    final next = LampController(prefs, credentialStore: store);
    addTearDown(next.dispose);
    mock.name = '来自另一客户端的改名';
    await next.refresh(details: true);
    expect(next.current!.name, mock.name);
    expect(next.connected, isTrue);
    expect(mock.loginPosts, 1);
    final other = await _MockLampServer.start();
    addTearDown(other.close);
    other.deviceId = 'ac123457a1b2';
    other.name = mock.name;
    expect(
      await next.identify(other.address, expectedDeviceId: mock.deviceId),
      isNull,
    );
    expect(next.current!.deviceId, mock.deviceId);
    final second = (await next.identify(other.address))!;
    expect(second.hasSavedPassword, isFalse);
    expect(await next.activate(second, password: other.password), isTrue);
    expect(next.devices.map((d) => d.name), [mock.name, mock.name]);
    expect(await next.saveDeviceName('餐桌灯'), isTrue);
    expect(next.devices.map((d) => d.name), [mock.name, '餐桌灯']);
    expect(store.snapshot, hasLength(2));
    expect(await next.remove(second), isTrue);
    expect(store.snapshot.keys, ['mac:ac123456a1b2']);
  });

  test('同一盏灯通过另一个局域网地址添加时沿用登录，只更新连接地址', () async {
    final mock = await _MockLampServer.start();
    addTearDown(mock.close);
    mock.deviceId = 'ac123456a1b2';
    final store = MemoryCredentialStore();
    final c = LampController(
      const PanelPreferences(demo: false),
      credentialStore: store,
      createSession: (address) => LanLamp(
        address,
        lookup: (_, {type = InternetAddressType.any}) async => [
          InternetAddress.loopbackIPv4,
        ],
      ),
    );
    addTearDown(c.dispose);
    final lamp = (await c.identify(mock.address))!;
    expect(await c.activate(lamp, password: mock.password), isTrue);
    final route = '${mock.hostname}:${mock.server.port}';
    final again = (await c.identify(route, expectedDeviceId: lamp.deviceId))!;
    expect(await c.activateWithSavedPassword(again), isTrue);
    expect(c.devices.single.address, route);
    expect(c.current!.deviceId, lamp.deviceId);
    expect(mock.loginPosts, 1);
    expect(store.snapshot.keys, ['mac:ac123456a1b2']);
  });

  test('部分字段写入、滑杆 120ms 合并与松手终值、供电许可及 pending/output.active 回读', () async {
    final mock = await _MockLampServer.start();
    addTearDown(mock.close);
    mock
      ..minPct = 10
      ..maxPct = 80
      ..brightness = 50
      ..cctK = 3500
      ..webStartReady = false
      ..simulatePendingOnPost = true;

    final controller = LampController(
      const PanelPreferences(mode: LinkMode.lan, demo: false, devices: []),
      createSession: (addr) =>
          LanLamp(addr, timeout: const Duration(milliseconds: 500)),
      pollInterval: const Duration(milliseconds: 500),
      fastPollInterval: const Duration(milliseconds: 50),
      coalesceInterval: const Duration(milliseconds: 120),
    );
    addTearDown(controller.dispose);

    final device = (await controller.identify(mock.address))!;
    expect(await controller.activate(device, password: mock.password), isTrue);

    // Power admission blocks turning ON when web_start_ready == false.
    expect(controller.canToggle, isFalse);
    controller.togglePower();
    await Future<void>.delayed(const Duration(milliseconds: 40));
    expect(mock.lightPosts, isEmpty);

    // Allow web start and refresh.
    mock.webStartReady = true;
    await controller.refresh(details: true);
    expect(controller.canToggle, isTrue);

    // Toggle ON sends only {"on": true}, then fast-polls to confirm pending=false & output.active=true.
    controller.setVisible(true);
    controller.togglePower();
    await Future<void>.delayed(const Duration(milliseconds: 220));
    expect(mock.lightPosts.length, 1);
    expect(mock.lightPosts.first, {'on': true});
    expect(controller.lamp?.on, isTrue);
    expect(controller.lamp?.pending, isFalse);
    expect(controller.lamp?.outputActive, isTrue);

    // Drag brightness rapidly: max 1 in-flight, coalesced at ~120ms, final value submitted on release, clamped to [10, 80].
    mock.lightPosts.clear();
    mock.simulatePendingOnPost = false;
    mock.postDelay = const Duration(milliseconds: 60);
    controller.previewBrightness(20);
    controller.previewBrightness(35);
    controller.previewBrightness(45);
    await Future<void>.delayed(const Duration(milliseconds: 150));
    // While first POST is in flight or just completed, drag more and release at 95 (clamped to 80).
    controller.previewBrightness(65);
    controller.previewBrightness(95);
    controller.commitBrightness(95);
    await Future<void>.delayed(const Duration(milliseconds: 250));

    expect(mock.maxInFlightLightPosts, 1);
    expect(mock.lightPosts.length, lessThanOrEqualTo(2));
    for (final post in mock.lightPosts) {
      expect(post.keys.toSet(), {'brightness'});
    }
    expect(mock.lightPosts.last, {'brightness': 80});
    expect(controller.lamp?.brightness, 80);

    // Adjust CCT sends only {"cct_k": ...}.
    mock.lightPosts.clear();
    mock.postDelay = Duration.zero;
    controller.commitCct(4200);
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(mock.lightPosts, [
      {'cct_k': 4200},
    ]);
    expect(controller.lamp?.cct, 4200);
  });

  test('轮询同步外部拨轮变化、不可达/重连状态区分、写超时先回读不自动重发覆盖拨轮', () async {
    final mock = await _MockLampServer.start();
    addTearDown(mock.close);
    mock
      ..on = true
      ..outputEn = true
      ..outputActive = true
      ..outputState = 'running'
      ..brightness = 55
      ..cctK = 3600;

    final controller = LampController(
      const PanelPreferences(mode: LinkMode.lan, demo: false, devices: []),
      createSession: (addr) =>
          LanLamp(addr, timeout: const Duration(milliseconds: 200)),
      pollInterval: const Duration(milliseconds: 100),
      fastPollInterval: const Duration(milliseconds: 50),
      coalesceInterval: const Duration(milliseconds: 40),
    );
    addTearDown(controller.dispose);

    final device = (await controller.identify(mock.address))!;
    expect(await controller.activate(device, password: mock.password), isTrue);
    controller.setVisible(true);

    // 1. Physical wheel changes brightness & CCT -> polling picks it up.
    mock.applyWheelChange(brightness: 42, cctK: 2950);
    await Future<void>.delayed(const Duration(milliseconds: 180));
    expect(controller.lamp?.brightness, 42);
    expect(controller.lamp?.cct, 2950);

    // 2. Write timeout: wheel changes lamp while POST stalls -> client must NOT
    // replay POST and must read back the wheel's values.
    mock.lightPosts.clear();
    final getsBeforeTimeout = mock.lightGets;
    mock.stallNextLightPost = true;
    mock.onStalledPostStarted = () {
      mock.applyWheelChange(brightness: 37, cctK: 2800);
    };
    controller.commitBrightness(88);
    await Future<void>.delayed(const Duration(milliseconds: 450));

    expect(mock.lightPosts.length, 1);
    expect(mock.lightGets, greaterThan(getsBeforeTimeout));
    expect(mock.brightness, 37);
    expect(controller.lamp?.brightness, 37);
    expect(controller.lamp?.cct, 2800);
    expect(controller.connected, isTrue);

    // Waiting a fixed multiple of the polling interval can sample the next
    // reconnect while it is in flight. Observe the completed transition.
    Future<void> waitForOnline(bool online) async {
      final result = Completer<void>();
      void listener() {
        if (!result.isCompleted &&
            !controller.reconnecting &&
            controller.current?.online == online) {
          result.complete();
        }
      }

      controller.addListener(listener);
      try {
        listener();
        await result.future.timeout(const Duration(seconds: 2));
      } finally {
        controller.removeListener(listener);
      }
    }

    // 3. Unreachable -> 离线 -> reconnect with same session -> LAN 已连接.
    mock.failAll = true;
    await waitForOnline(false);
    expect(controller.current?.online, isFalse);
    expect(controller.linkLabel, '离线');

    mock.failAll = false;
    await waitForOnline(true);
    expect(controller.current?.online, isTrue);
    expect(controller.linkLabel, 'LAN 已连接');

    // 4. Unreachable + device reboot (invalidated session) -> reconnect -> 待登录.
    mock.failAll = true;
    await waitForOnline(false);
    expect(controller.linkLabel, '离线');

    mock
      ..boot = 'new-boot-after-reboot'
      ..activeToken = null
      ..failAll = false;
    await waitForOnline(true);
    expect(controller.current?.online, isTrue);
    expect(controller.current?.signedIn, isFalse);
    expect(controller.linkLabel, '待登录');
    expect(controller.error, '会话已失效，请重新登录');
  });

  testWidgets('快捷面板与管理窗口一致显示实灯状态且区分离线与待登录', (tester) async {
    final prevOverrides = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() => HttpOverrides.global = prevOverrides);

    final mock = await tester.runAsync(_MockLampServer.start);
    addTearDown(() => mock!.close());
    mock!
      ..on = true
      ..outputEn = true
      ..outputActive = true
      ..outputState = 'running'
      ..brightness = 64
      ..cctK = 3800;

    final controller = LampController(
      const PanelPreferences(mode: LinkMode.lan, demo: false, devices: []),
      createSession: (addr) =>
          LanLamp(addr, timeout: const Duration(milliseconds: 500)),
      pollInterval: const Duration(seconds: 30),
    );
    await tester.runAsync(() async {
      final device = (await controller.identify(mock.address))!;
      expect(
        await controller.activate(device, password: mock.password),
        isTrue,
      );
    });

    await tester.binding.setSurfaceSize(const Size(1080, 720));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      XuanHuiApp(controller: controller, useDesktopHost: false),
    );
    await tester.pump();

    // QuickPanel shows connected real lamp state.
    expect(find.text('LAN 已连接'), findsOneWidget);
    expect(find.text('64%'), findsOneWidget);
    expect(find.text('3800 K'), findsOneWidget);
    expect(find.text('PD 15 V 供电正常'), findsOneWidget);

    // Open ManagementWindow -> Overview shows matching state & supply details.
    await tester.tap(find.byTooltip('设备管理'));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 120)),
    );
    await tester.pump();
    expect(find.text('64%'), findsOneWidget);
    expect(find.text('3800 K'), findsOneWidget);
    expect(find.text('USB PD'), findsOneWidget);
    expect(find.text('供电正常'), findsOneWidget);
    expect(find.text('未限亮'), findsOneWidget);

    // Session invalidated -> ManagementWindow distinguishes 待登录.
    await tester.runAsync(() async {
      mock.activeToken = 'replaced';
      await controller.refresh(details: true);
    });
    await tester.pump();
    expect(find.text('待登录'), findsWidgets);
    expect(find.text('登录设备'), findsOneWidget);

    // Unreachable -> ManagementWindow distinguishes 离线.
    await tester.runAsync(() async {
      mock.failAll = true;
      await controller.refresh(details: true);
    });
    await tester.pump();
    expect(find.text('离线'), findsWidgets);
    expect(find.text('重新连接'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('本机设置切至仅 LAN 并关闭模拟后可从添加弹窗手动输入 IP 登录', (tester) async {
    final prevOverrides = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() => HttpOverrides.global = prevOverrides);

    final mock = await tester.runAsync(_MockLampServer.start);
    addTearDown(() => mock!.close());
    mock!
      ..on = false
      ..brightness = 45
      ..cctK = 3200;

    PanelPreferences? saved;
    final controller = LampController(
      const PanelPreferences(demo: true),
      savePreferences: (p) async => saved = p,
      discoverLan: () async => throw const SocketException('mDNS unavailable'),
      pollInterval: const Duration(seconds: 30),
    );

    await tester.binding.setSurfaceSize(const Size(1080, 720));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      XuanHuiApp(controller: controller, useDesktopHost: false),
    );
    await tester.pump();

    // Switch off demo and choose 仅 LAN.
    await tester.tap(find.byTooltip('设备管理'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey(DevicePage.preferences)));
    await tester.pumpAndSettle();
    await tester.tap(find.text('仅 LAN'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(DeskToggle));
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存设置'));
    await tester.pumpAndSettle();

    expect(saved?.mode, LinkMode.lan);
    expect(saved?.demo, isFalse);
    expect(find.text('我的灯具 (0)'), findsOneWidget);

    // Add Lamp -> mDNS fails -> manual IP still works.
    await tester.tap(find.text('添加灯具').first);
    await tester.pumpAndSettle();

    expect(find.text('局域网自动发现不可用'), findsOneWidget);

    // Manual input remains enabled regardless of mDNS discovery result.
    final addressField = find.byType(TextField).first;
    await tester.enterText(addressField, mock.address);
    await tester.pump();
    await tester.tap(find.text('连接并验证身份 →'));
    for (var i = 0; i < 15 && find.text('设备登录').evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }

    // Login dialog displays verified device identity and accepts password.
    await tester.pumpAndSettle();
    expect(find.text('设备登录'), findsOneWidget);
    expect(find.textContaining('xuanhui-hub-a1b2.local'), findsWidgets);
    await tester.enterText(find.byType(TextField).last, mock.password);
    await tester.pump();
    await tester.tap(find.text('登录并管理 →'));
    for (var i = 0; i < 15 && !controller.connected; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pump(const Duration(milliseconds: 200));

    expect(controller.connected, isTrue);
    expect(find.text('LAN 已连接'), findsWidgets);
    expect(find.text('45%'), findsOneWidget);
    expect(find.text('3200 K'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('真实灯具支持悬浮移除与右键移除，确认后清理会话与持久化且离线可删', (tester) async {
    final prevOverrides = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() => HttpOverrides.global = prevOverrides);

    final onlineMock = await tester.runAsync(_MockLampServer.start);
    final offlineMock = await tester.runAsync(_MockLampServer.start);
    addTearDown(() => onlineMock!.close());
    addTearDown(() => offlineMock!.close());
    offlineMock!.failAll = true;

    PanelPreferences? saved;
    final controller = LampController(
      PanelPreferences(
        mode: LinkMode.lan,
        demo: false,
        address: onlineMock!.address,
        devices: [
          SavedLamp('玄晖 · 在线主灯', onlineMock.address),
          SavedLamp('玄晖 · 离线辅灯', offlineMock.address),
        ],
      ),
      savePreferences: (p) async => saved = p,
      pollInterval: const Duration(seconds: 30),
    );

    final signedIn = await tester.runAsync(
      () => controller.activate(
        controller.current!,
        password: onlineMock.password,
      ),
    );
    expect(signedIn, isTrue);
    expect(onlineMock.activeToken, isNotNull);

    await tester.binding.setSurfaceSize(const Size(1080, 720));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      XuanHuiApp(controller: controller, useDesktopHost: false),
    );
    await tester.pump();

    await tester.tap(find.byTooltip('设备管理'));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await tester.pump();
    expect(find.text('我的灯具 (2)'), findsOneWidget);

    // Hover online lamp card -> remove button appears.
    final onlineCard = find.text('玄晖 · 在线主灯').first;
    final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await gesture.addPointer(location: Offset.zero);
    addTearDown(gesture.removePointer);
    await gesture.moveTo(tester.getCenter(onlineCard));
    await tester.pumpAndSettle();

    expect(find.byTooltip('移除灯具'), findsOneWidget);

    // Click remove -> cancel keeps the lamp and session intact.
    await tester.tap(find.byTooltip('移除灯具'));
    await tester.pumpAndSettle();
    expect(find.text('移除灯具'), findsOneWidget);
    expect(find.text('仅从本机列表移除'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(controller.devices.length, 2);
    expect(onlineMock.activeToken, isNotNull);

    // Hover again and confirm removal -> logs out, removes, selects remaining lamp.
    await gesture.moveTo(Offset.zero);
    await tester.pump();
    await gesture.moveTo(tester.getCenter(onlineCard));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('移除灯具'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认移除'));
    await tester.pump();
    for (
      var i = 0;
      i < 15 && (onlineMock.activeToken != null || controller.busy);
      i++
    ) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pumpAndSettle();

    expect(onlineMock.activeToken, isNull);
    expect(controller.devices.length, 1);
    expect(controller.current?.address, offlineMock.address);
    expect(saved?.devices.map((d) => d.address).toList(), [
      offlineMock.address,
    ]);
    expect(saved?.address, offlineMock.address);
    expect(find.text('我的灯具 (1)'), findsOneWidget);

    // Right-click offline lamp -> remove -> confirm works even when unreachable.
    await tester.tap(find.text('玄晖 · 离线辅灯').first, buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    expect(find.text('从本机移除'), findsOneWidget);
    await tester.tap(find.text('从本机移除'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认移除'));
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pumpAndSettle();

    expect(controller.devices, isEmpty);
    expect(controller.current, isNull);
    expect(find.text('我的灯具 (0)'), findsOneWidget);
    expect(find.byType(TabBar), findsNothing);
    expect(find.text('添加同一局域网中的玄晖，或先连接未配网灯具的热点。'), findsOneWidget);
    expect(saved?.devices, isEmpty);
    expect(saved?.address, isEmpty);

    // Rebuilding controller from persisted preferences does not resurrect removed lamps.
    final reloaded = LampController(PanelPreferences.decode(saved!.encode()));
    addTearDown(reloaded.dispose);
    expect(reloaded.devices, isEmpty);
    expect(reloaded.current, isNull);
    expect(tester.takeException(), isNull);
  });

  test(
    '安全保存凭据：冷启动复用有效令牌、重启/过期静默重登、控灯 401 自动恢复，且 SharedPreferences 不含凭据',
    () async {
      final mock = await _MockLampServer.start();
      addTearDown(mock.close);

      final store = MemoryCredentialStore();
      PanelPreferences? persisted;
      var fakeNow = DateTime(2026, 12, 24, 10, 0, 0);

      final first = LampController(
        const PanelPreferences(mode: LinkMode.lan, demo: false, devices: []),
        savePreferences: (p) async => persisted = p,
        credentialStore: store,
        createSession: (addr) =>
            LanLamp(addr, timeout: const Duration(milliseconds: 500)),
        now: () => fakeNow,
        pollInterval: const Duration(seconds: 30),
      );
      addTearDown(first.dispose);

      final device = (await first.identify(mock.address))!;
      expect(
        await first.activate(device, password: mock.password, remember: true),
        isTrue,
      );
      expect(mock.loginPosts, 1);
      expect(device.hasSavedPassword, isTrue);

      // Preferences JSON must NEVER contain password or session token.
      final encodedPrefs = persisted!.encode();
      expect(encodedPrefs.contains(mock.password), isFalse);
      expect(encodedPrefs.contains(mock.activeToken!), isFalse);
      expect(encodedPrefs.contains(mock.hostname), isTrue);

      // Cold-start a new controller with same preferences & credential store:
      // reuses valid cached token WITHOUT calling POST /api/login.
      final second = LampController(
        PanelPreferences.decode(encodedPrefs),
        savePreferences: (p) async => persisted = p,
        credentialStore: store,
        createSession: (addr) =>
            LanLamp(addr, timeout: const Duration(milliseconds: 500)),
        now: () => fakeNow,
        pollInterval: const Duration(seconds: 30),
      );
      addTearDown(second.dispose);

      await second.refresh(details: true);
      expect(second.connected, isTrue);
      expect(second.linkLabel, 'LAN 已连接');
      expect(mock.loginPosts, 1);
      expect(second.current?.hasSavedPassword, isTrue);

      // Device reboots (boot changes and RAM sessions cleared) -> silent relogin recovers automatically.
      mock
        ..boot = 'rebooted-boot-002'
        ..activeToken = null;
      await second.refresh(details: true);
      expect(second.connected, isTrue);
      expect(second.error, isNull);
      expect(mock.loginPosts, 2);

      // Session expires right before a user power toggle -> silent relogin + write retry succeeds.
      fakeNow = fakeNow.add(const Duration(hours: 2));
      mock.activeToken = null;
      second.togglePower();
      for (var i = 0; i < 20 && mock.on == false; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 25));
      }
      expect(mock.on, isTrue);
      expect(second.connected, isTrue);
      expect(second.error, isNull);
      expect(mock.loginPosts, 3);
    },
  );

  test('单会话互踢防乒乓、密码失效清理防死循环、退出暂停自动登录、移除/忘记密码清理凭据', () async {
    final mock = await _MockLampServer.start();
    addTearDown(mock.close);

    final store = MemoryCredentialStore();
    var fakeNow = DateTime(2026, 12, 24, 12, 0, 0);

    final controller = LampController(
      PanelPreferences(
        mode: LinkMode.lan,
        demo: false,
        address: mock.address,
        devices: [SavedLamp('玄晖', mock.address)],
      ),
      credentialStore: store,
      createSession: (addr) =>
          LanLamp(addr, timeout: const Duration(milliseconds: 500)),
      now: () => fakeNow,
      pollInterval: const Duration(seconds: 30),
      autoReloginCooldown: const Duration(seconds: 15),
    );
    addTearDown(controller.dispose);

    // Save credentials on login.
    await controller.refresh(details: true);
    expect(
      await controller.activate(
        controller.current!,
        password: mock.password,
        remember: true,
      ),
      isTrue,
    );
    expect(mock.loginPosts, 1);

    // First external kick on same boot -> silent relogin succeeds once.
    mock.activeToken = 'other-client-1';
    await controller.refresh(details: true);
    expect(controller.connected, isTrue);
    expect(mock.loginPosts, 2);

    // Immediate second kick within cooldown on same boot -> anti-ping-pong pauses background relogin.
    fakeNow = fakeNow.add(const Duration(seconds: 3));
    mock.activeToken = 'other-client-2';
    await controller.refresh(details: true);
    expect(controller.connected, isFalse);
    expect(controller.current?.autoLoginPaused, isTrue);
    expect(controller.error, '会话已在其他端登录，请点击重新登录接管');
    expect(mock.loginPosts, 2);

    // Subsequent background poll stays paused and does not spam /api/login.
    await controller.refresh(details: true);
    expect(mock.loginPosts, 2);

    // User explicitly clicks reconnect with saved password -> takes over cleanly.
    expect(
      await controller.activateWithSavedPassword(controller.current!),
      isTrue,
    );
    expect(controller.connected, isTrue);
    expect(mock.loginPosts, 3);

    // Explicit logout pauses auto-login and clears stored token while keeping saved password.
    expect(await controller.logout(), isTrue);
    expect(controller.connected, isFalse);
    expect(controller.current?.autoLoginPaused, isTrue);
    expect(controller.current?.hasSavedPassword, isTrue);
    final afterLogout = await store.read(mock.address.toLowerCase());
    expect(afterLogout?.hasPassword, isTrue);
    expect(afterLogout?.hasToken, isFalse);
    await controller.refresh(details: true);
    expect(controller.connected, isFalse);
    expect(mock.loginPosts, 3);

    // If device password changed, explicit reconnect clears stale credential instead of looping.
    mock.password = 'new-admin-password';
    expect(
      await controller.activateWithSavedPassword(controller.current!),
      isFalse,
    );
    expect(controller.current?.hasSavedPassword, isFalse);
    expect(controller.error, '已保存的管理密码已失效，请重新登录');
    expect(store.snapshot, isEmpty);

    // Logging in with remember: false does not write to credential store.
    expect(
      await controller.activate(
        controller.current!,
        password: mock.password,
        remember: false,
      ),
      isTrue,
    );
    expect(controller.current?.hasSavedPassword, isFalse);
    expect(store.snapshot, isEmpty);

    // Save again, then remove lamp -> credential store is wiped.
    expect(await controller.logout(), isTrue);
    expect(
      await controller.activate(
        controller.current!,
        password: mock.password,
        remember: true,
      ),
      isTrue,
    );
    expect(store.snapshot, isNotEmpty);
    expect(await controller.remove(controller.current!), isTrue);
    expect(store.snapshot, isEmpty);
  });

  test('DesktopCredentialStore 通过 MethodChannel 正确读写与删除凭据', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final backed = <String, String>{};
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(credentialsChannel, (call) async {
      final args = Map<String, dynamic>.from(call.arguments as Map);
      final key = args['key'] as String;
      switch (call.method) {
        case 'read':
          return backed[key];
        case 'write':
          backed[key] = args['value'] as String;
          return null;
        case 'delete':
          backed.remove(key);
          return null;
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(credentialsChannel, null),
    );

    const store = DesktopCredentialStore();
    expect(await store.read('xuanhui-hub-b9f8.local'), isNull);

    await store.write(
      'xuanhui-hub-b9f8.local',
      const DeviceSecret(password: 'secret-pw', token: 'tok-1'),
    );
    final loaded = await store.read('xuanhui-hub-b9f8.local');
    expect(loaded?.password, 'secret-pw');
    expect(loaded?.token, 'tok-1');

    await store.delete('xuanhui-hub-b9f8.local');
    expect(await store.read('xuanhui-hub-b9f8.local'), isNull);
  });

  testWidgets('登录弹窗默认记住密码，并可在设备概览中忘记已保存密码', (tester) async {
    final prevOverrides = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() => HttpOverrides.global = prevOverrides);

    final mock = await tester.runAsync(_MockLampServer.start);
    addTearDown(() => mock!.close());

    final store = MemoryCredentialStore();
    final controller = LampController(
      PanelPreferences(
        mode: LinkMode.lan,
        demo: false,
        address: mock!.address,
        devices: [SavedLamp('玄晖', mock.address)],
      ),
      credentialStore: store,
      createSession: (addr) =>
          LanLamp(addr, timeout: const Duration(milliseconds: 500)),
      pollInterval: const Duration(seconds: 30),
    );
    await tester.runAsync(() => controller.refresh(details: true));

    // Test at the minimum macOS management window size to guard against overflow.
    await tester.binding.setSurfaceSize(const Size(680, 440));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      XuanHuiApp(controller: controller, useDesktopHost: false),
    );
    await tester.pump();

    await tester.tap(find.byTooltip('设备管理'));
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 60)),
    );
    await tester.pumpAndSettle();

    // Open login dialog from OverviewPage.
    await tester.ensureVisible(find.text('登录设备'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('登录设备'));
    await tester.pump();
    for (var i = 0; i < 15 && find.text('记住此设备密码').evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.text('记住此设备密码'), findsOneWidget);

    // Wrong password displays error notice without bottom overflow at 760x480.
    await tester.enterText(find.byType(TextField), 'wrong-password');
    await tester.tap(find.text('登录并管理 →'));
    await tester.pump();
    for (var i = 0; i < 15 && find.text('登录失败').evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pumpAndSettle();
    expect(find.text('登录失败'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.enterText(find.byType(TextField), mock.password);
    await tester.tap(find.text('登录并管理 →'));
    await tester.pump();
    for (var i = 0; i < 15 && (!controller.connected || controller.busy); i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pumpAndSettle();

    expect(controller.connected, isTrue);
    expect(controller.current?.hasSavedPassword, isTrue);
    expect(store.snapshot, isNotEmpty);

    // Device credentials belong to Overview, not to local preferences.
    await tester.tap(find.byKey(const ValueKey(DevicePage.preferences)));
    await tester.pumpAndSettle();
    expect(find.text('忘记已保存密码'), findsNothing);
    expect(find.text('退出登录'), findsNothing);
    expect(find.byType(TabBar), findsNothing);
    await tester.tap(find.byKey(ValueKey(controller.current!.address)));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('忘记已保存密码'));
    await tester.pumpAndSettle();
    expect(find.text('忘记已保存密码'), findsOneWidget);

    await tester.tap(find.text('忘记已保存密码'));
    await tester.pump();
    for (var i = 0; i < 10 && store.snapshot.isNotEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 30));
    }
    await tester.pumpAndSettle();

    expect(controller.current?.hasSavedPassword, isFalse);
    expect(store.snapshot, isEmpty);
    expect(tester.takeException(), isNull);
  });

  test('.local 主机强制 IPv4 解析、缓存 IP 兜底、DHCP 换 IP 重解析且防串台', () async {
    final mock = await _MockLampServer.start();
    addTearDown(mock.close);
    mock.hostname = 'xuanhui-hub-b9f8.local';

    final otherMock = await _MockLampServer.start();
    addTearDown(otherMock.close);
    otherMock.hostname = 'xuanhui-hub-9999.local';

    final types = <InternetAddressType>[];
    var lookups = 0;
    final lamp = LanLamp(
      'xuanhui-hub-b9f8.local:${mock.server.port}',
      timeout: const Duration(milliseconds: 500),
      lookup: (host, {type = InternetAddressType.any}) async {
        lookups++;
        types.add(type);
        expect(host, 'xuanhui-hub-b9f8.local');
        return [InternetAddress.loopbackIPv4];
      },
    );
    addTearDown(lamp.close);

    // 1. First request uses IPv4-only lookup (never dual-stack any) and caches IP.
    final status1 = await lamp.status();
    expect(status1['hostname'], 'xuanhui-hub-b9f8.local');
    expect(types, [InternetAddressType.IPv4]);
    expect(lookups, 1);

    // 2. Subsequent requests reuse cached IPv4 without repeating mDNS lookup.
    await lamp.status();
    expect(lookups, 1);

    // 3. Cached IP pointing to a different XuanHui lamp (e.g. DHCP swap) is rejected
    // and triggers fresh IPv4 re-resolution instead of connecting to the wrong device.
    var swappedLookups = 0;
    final swapped = LanLamp(
      'xuanhui-hub-b9f8.local:${otherMock.server.port}',
      cachedIp: '127.0.0.1',
      timeout: const Duration(milliseconds: 500),
      lookup: (host, {type = InternetAddressType.any}) async {
        swappedLookups++;
        return [InternetAddress.loopbackIPv4];
      },
    );
    addTearDown(swapped.close);
    await expectLater(
      swapped.status(),
      throwsA(
        isA<LampException>().having(
          (e) => e.message,
          'message',
          '此地址未识别为目标玄晖灯具',
        ),
      ),
    );
    expect(swappedLookups, 1);
  });
}
