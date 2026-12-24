import 'dart:async';
import 'dart:convert';
import 'dart:io';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xuanhui_app/design.dart';
import 'package:xuanhui_app/desktop_controls.dart';
import 'package:xuanhui_app/discovery.dart';
import 'package:xuanhui_app/lamp_connection.dart';
import 'package:xuanhui_app/lamp_controller.dart';
import 'package:xuanhui_app/main.dart';

class _MockLampServer {
  _MockLampServer._(this.server);

  final HttpServer server;
  String project = 'xuanhui-hub';
  String model = 'XH-HUB-01';
  String hostname = 'xuanhui-hub-a1b2.local';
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
      final raw = await utf8.decoder.bind(req).join();
      final body = jsonDecode(raw) as Json;
      if (body['password'] != password) {
        await _sendText(
          req.response,
          HttpStatus.unauthorized,
          '管理密码错误，请重新输入',
        );
        return;
      }
      _tokenSeq++;
      activeToken = 'tok-${_tokenSeq.toString().padLeft(4, '0')}';
      await _sendJson(req.response, {'token': activeToken});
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

    // 3. Unreachable -> 离线 -> reconnect with same session -> LAN 已连接.
    mock.failAll = true;
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(controller.current?.online, isFalse);
    expect(controller.linkLabel, '离线');

    mock.failAll = false;
    await Future<void>.delayed(const Duration(milliseconds: 250));
    expect(controller.current?.online, isTrue);
    expect(controller.linkLabel, 'LAN 已连接');

    // 4. Unreachable + device reboot (invalidated session) -> reconnect -> 待登录.
    mock.failAll = true;
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(controller.linkLabel, '离线');

    mock
      ..boot = 'new-boot-after-reboot'
      ..activeToken = null
      ..failAll = false;
    await Future<void>.delayed(const Duration(milliseconds: 250));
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

  testWidgets('本机连接偏好切至仅 LAN 并关闭模拟后可从添加弹窗手动输入 IP 登录', (tester) async {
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
      const PanelPreferences(),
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
    await tester.tap(find.text('连接偏好'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('仅 LAN'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(DeskToggle));
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存并返回控灯'));
    await tester.pumpAndSettle();

    expect(saved?.mode, LinkMode.lan);
    expect(saved?.demo, isFalse);
    expect(find.text('未添加设备'), findsOneWidget);

    // Open management window -> Add Lamp -> mDNS fails -> manual IP still works.
    await tester.tap(find.byTooltip('设备管理'));
    await tester.pumpAndSettle();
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
}
