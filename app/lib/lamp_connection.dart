import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

typedef Json = Map<String, dynamic>;

enum LinkMode {
  automatic('自动'),
  lan('仅 LAN'),
  ble('仅 BLE');

  const LinkMode(this.label);
  final String label;
}

enum SupplyKind {
  normal,
  limited,
  unset,
  weak,
  waiting,
  fault,
  unavailable,
}

class SavedLamp {
  const SavedLamp(this.name, this.address);
  final String name;
  final String address;

  Json toJson() => {'name': name, 'address': address};
}

class PanelPreferences {
  const PanelPreferences({
    this.mode = LinkMode.automatic,
    this.demo = true,
    this.address = 'xuanhui-hub.local',
    this.devices = const [],
  });

  factory PanelPreferences.decode(String? value) {
    try {
      final json = value == null ? null : jsonDecode(value);
      if (json is Json) {
        final records = json['devices'];
        return PanelPreferences(
          mode: LinkMode.values.asNameMap()[json['mode']] ?? LinkMode.automatic,
          demo: json['demo'] != false,
          address: json['address'] is String
              ? json['address'] as String
              : 'xuanhui-hub.local',
          devices: [
            if (records is List)
              for (final record in records)
                if (record is Json &&
                    record['name'] is String &&
                    record['address'] is String)
                  SavedLamp(
                    record['name'] as String,
                    record['address'] as String,
                  ),
          ],
        );
      }
    } on FormatException {
      // Use defaults when the saved settings cannot be read.
    }
    return const PanelPreferences();
  }

  final LinkMode mode;
  final bool demo;
  final String address;
  final List<SavedLamp> devices;

  String encode() => jsonEncode({
    'mode': mode.name,
    'demo': demo,
    'address': address,
    'devices': devices.map((device) => device.toJson()).toList(),
  });
}

class LampState {
  const LampState({
    required this.on,
    required this.brightness,
    this.cct = 3286,
    this.min = 1,
    this.max = 100,
    this.canStart = true,
    this.pending = false,
    this.fading,
    this.boot,
    this.version,
    this.appliedVersion,
    this.sampleMs,
    this.outputState,
    this.outputEn,
    this.outputActive,
    this.fixture = false,
    this.warmCount,
    this.coolCount,
    this.period,
    this.power = const {},
  });

  factory LampState.fromJson(Json data) {
    final on = data['on'];
    final brightness = data['brightness'];
    if (on is! bool ||
        brightness is! int ||
        brightness < 1 ||
        brightness > 100) {
      throw const LampException('灯具返回了无效状态');
    }
    final power = data['power'] is Json
        ? data['power'] as Json
        : <String, dynamic>{};
    final output = data['output'] is Json ? data['output'] as Json : null;
    final min = power['min_pct'];
    final max = power['max_pct'];
    final validRange =
        min is int && max is int && min >= 1 && max <= 100 && min < max;
    final minPct = validRange ? min : 1;
    final maxPct = validRange ? max : 100;
    final outputState = output?['state']?.toString();
    final fixture = output?['fixture'] == true;
    final period = output?['period'] is int ? output!['period'] as int : null;
    final kind = _classifySupply(
      power,
      outputState: outputState,
      period: period,
      maxPct: maxPct,
    );
    final sample = power['pwm_cap_counts'] is int;
    final localStart = power['local_start'] == true;
    final canStart =
        !fixture &&
        !localStart &&
        (!sample || power['web_start_ready'] == true) &&
        (kind == SupplyKind.normal || kind == SupplyKind.limited);
    return LampState(
      on: on,
      brightness: brightness.clamp(minPct, maxPct),
      cct: (data['cct_k'] is int ? data['cct_k'] as int : 4000).clamp(
        2700,
        5000,
      ),
      min: minPct,
      max: maxPct,
      canStart: canStart,
      pending: data['pending'] == true,
      fading: data['fading'] is bool ? data['fading'] as bool : null,
      boot: data['boot']?.toString(),
      version: data['version'] is int ? data['version'] as int : null,
      appliedVersion: output?['applied_version'] is int
          ? output!['applied_version'] as int
          : null,
      sampleMs: output?['sample_ms'] is int
          ? output!['sample_ms'] as int
          : null,
      outputState: outputState,
      outputEn: output?['en'] is bool ? output!['en'] as bool : null,
      outputActive: output?['active'] is bool ? output!['active'] as bool : null,
      fixture: fixture,
      warmCount: output?['warm_count'] is int
          ? output!['warm_count'] as int
          : null,
      coolCount: output?['cool_count'] is int
          ? output!['cool_count'] as int
          : null,
      period: period,
      power: power,
    );
  }

  static SupplyKind _classifySupply(
    Json power, {
    String? outputState,
    int? period,
    int maxPct = 100,
  }) {
    if (power.isEmpty) return SupplyKind.unavailable;
    final reason = power['reason']?.toString();
    final pd = power['pd_state']?.toString();
    final sample = power['pwm_cap_counts'] is int;
    final starting =
        outputState == 'boost_start' && power['sample_source_ready'] == true;
    if (outputState == 'board_fault' ||
        outputState == 'en_lost' ||
        outputState == 'backoff' ||
        reason == 'board_fault' ||
        reason == 'invalid' ||
        pd == 'board_error') {
      return SupplyKind.fault;
    }
    if (outputState == 'unavailable' ||
        reason == 'stale' ||
        reason == 'unavailable' ||
        pd == 'stale' ||
        pd == 'i2c_error' ||
        pd == 'write_error') {
      return SupplyKind.unavailable;
    }
    if (reason == 'lamp_input_unset') return SupplyKind.unset;
    if (pd == 'starting' ||
        pd == 'settling' ||
        pd == 'requesting' ||
        pd == 'verifying' ||
        outputState == 'stabilizing' ||
        (!starting &&
            (outputState == 'boost_start' || reason == 'sample_stabilizing'))) {
      return SupplyKind.waiting;
    }
    if (reason == 'sample_source_required' ||
        reason == 'no_pd' ||
        reason == 'no_budget' ||
        reason == 'over_3a' ||
        (sample &&
            ((power['pwm_cap_counts'] as int) <= 0 ||
                (power['input_budget_mw'] as num? ?? 0) <= 0))) {
      return SupplyKind.weak;
    }
    if (sample && power['sample_source_ready'] != true) {
      return SupplyKind.waiting;
    }
    if (reason == 'uncalibrated' || reason == 'no_voltage_floor') {
      return SupplyKind.unavailable;
    }
    final limitedByReason =
        reason == 'lamp_input_limit' ||
        reason == 'power_limit' ||
        reason == 'phase_limit' ||
        reason == 'min_pulse';
    if (limitedByReason) return SupplyKind.limited;
    if (sample && period != null && period > 318) {
      final cap = power['pwm_cap_counts'] as int;
      if (cap > 0 && cap < period) {
        final low = math.pow(318 / period, 1 / 2.2);
        final level = (math.pow(cap / period, 1 / 2.2) - low) / (1 - low);
        final capPct = (100 * level).round().clamp(0, 100);
        if (capPct < maxPct) return SupplyKind.limited;
      }
      return SupplyKind.normal;
    }
    if (reason == null && (power['scale_ppm'] as num? ?? 1000000) < 1000000) {
      return SupplyKind.limited;
    }
    return SupplyKind.normal;
  }

  SupplyKind get supplyKind => _classifySupply(
    power,
    outputState: outputState,
    period: period,
    maxPct: max,
  );

  bool get isPowerLimited => supplyKind == SupplyKind.limited;

  bool get needsFastPoll {
    final kind = supplyKind;
    return pending ||
        fading == true ||
        outputState == 'boost_start' ||
        (on && outputActive == false) ||
        (!on && (outputActive == true || outputEn == true)) ||
        (!on &&
            !canStart &&
            (kind == SupplyKind.normal || kind == SupplyKind.limited));
  }

  bool get outputConfirmed =>
      !pending && outputActive == on && (on || outputEn != true);

  String get protocolLabel => switch (power['protocol']?.toString()) {
    'pd' => 'USB PD',
    'epr' => 'USB PD EPR',
    'qc2' => 'QC 2.0',
    'qc3' => 'QC 3.0',
    'bc' => 'USB BC',
    'unknown' => '未知',
    final value? when value.isNotEmpty => value,
    _ => '—',
  };

  LampState change({
    bool? on,
    int? brightness,
    int? cct,
    int? min,
    int? max,
    bool? canStart,
  }) {
    return LampState(
      on: on ?? this.on,
      brightness: (brightness ?? this.brightness).clamp(
        min ?? this.min,
        max ?? this.max,
      ),
      cct: cct ?? this.cct,
      min: min ?? this.min,
      max: max ?? this.max,
      canStart: canStart ?? this.canStart,
      pending: false,
      fading: false,
      boot: boot,
      version: version,
      appliedVersion: appliedVersion,
      sampleMs: sampleMs,
      outputState: (on ?? this.on) ? 'running' : 'idle',
      outputEn: on ?? outputEn ?? this.on,
      outputActive: on ?? outputActive,
      fixture: fixture,
      warmCount: warmCount,
      coolCount: coolCount,
      period: period,
      power: power,
    );
  }

  final bool on;
  final int brightness;
  final int cct;
  final int min;
  final int max;
  final bool canStart;
  final bool pending;
  final bool? fading;
  final String? boot;
  final int? version;
  final int? appliedVersion;
  final int? sampleMs;
  final String? outputState;
  final bool? outputEn;
  final bool? outputActive;
  final bool fixture;
  final int? warmCount;
  final int? coolCount;
  final int? period;
  final Json power;
}

class LampException implements Exception {
  const LampException(this.message, {this.status});
  final String message;
  final int? status;
  bool get sessionExpired => status == 401;
}

String lampError(Object error) => switch (error) {
  LampException(:final message) => message,
  TimeoutException() => '灯具响应超时，请检查局域网连接',
  FormatException() => '灯具返回了无法识别的数据',
  _ => '无法连接灯具，请检查局域网和设备地址',
};

class FirmwareImage {
  const FirmwareImage._(this.name, this.bytes, this.version, this.image);
  final String name;
  final Uint8List bytes;
  final String version;
  final String image;
  int get size => bytes.length;

  static Future<FirmwareImage> read(File file, int capacity) async {
    final name = file.uri.pathSegments.last;
    final size = await file.length();
    if (!name.toLowerCase().endsWith('.bin') || size < 320 || size > capacity) {
      throw const LampException('请选择不超过目标分区容量的 OTA 应用 .bin 文件');
    }
    final fileHandle = await file.open();
    late final Uint8List bytes;
    try {
      bytes = await fileHandle.read(capacity + 1);
    } finally {
      await fileHandle.close();
    }
    if (size != bytes.length) throw const LampException('固件文件已变化，请重新选择');
    final data = ByteData.sublistView(bytes);
    String readText(int offset) {
      final end = bytes.indexOf(0, offset);
      return end < offset || end >= offset + 32
          ? ''
          : ascii.decode(bytes.sublist(offset, end), allowInvalid: true);
    }

    final version = readText(48);
    if (bytes[0] != 0xe9 ||
        data.getUint16(12, Endian.little) != 5 ||
        data.getUint32(32, Endian.little) != 0xabcd5432 ||
        readText(80) != 'xuanhui-hub' ||
        !RegExp(r'^[a-zA-Z0-9][a-zA-Z0-9.+-]{0,30}$').hasMatch(version)) {
      throw const LampException('镜像格式不符，请选择玄晖 ESP32-C3 OTA 应用镜像');
    }
    final hash = bytes
        .sublist(176, 208)
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join();
    return FirmwareImage._(name, bytes, version, hash);
  }
}

class LanLamp {
  LanLamp(String address, {Duration timeout = _defaultTimeout})
    : _base = parseAddress(address),
      _timeout = timeout,
      _client = HttpClient() {
    _client.connectionTimeout = timeout;
    _client.idleTimeout = const Duration(seconds: 10);
    _client.maxConnectionsPerHost = 2;
    _client.findProxy = (_) => 'DIRECT';
  }

  static const _defaultTimeout = Duration(seconds: 4);
  final Uri _base;
  final Duration _timeout;
  final HttpClient _client;
  String? _session;
  bool get authenticated => _session != null;
  String get address => _base.authority;
  void clearSession() => _session = null;

  static Uri parseAddress(String address) {
    final input = address.trim();
    final uri = Uri.tryParse(input.contains('://') ? input : 'http://$input');
    if (uri == null ||
        uri.scheme != 'http' ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        (uri.path.isNotEmpty && uri.path != '/') ||
        uri.hasQuery ||
        uri.hasFragment) {
      throw const LampException('请输入灯具的局域网主机名或 IP 地址');
    }
    return Uri(
      scheme: 'http',
      host: uri.host,
      port: uri.hasPort && uri.port != 80 ? uri.port : null,
    );
  }

  Future<Json> status() async {
    final identity = await _object('status');
    if (identity['project'] != 'xuanhui-hub' ||
        identity['model'] != 'XH-HUB-01') {
      throw const LampException('此地址未识别为玄晖灯具');
    }
    return identity;
  }

  Future<LampState> connect(String password) async {
    await status();
    final login = await _object('login', {'password': password});
    final token = login['token'];
    if (token is! String || token.isEmpty) {
      throw const LampException('灯具未返回有效会话');
    }
    _session = token;
    return read();
  }

  Future<LampState> read() async => LampState.fromJson(await _object('light'));
  Future<LampState> write({bool? on, int? brightness, int? cct}) async {
    return LampState.fromJson(
      await _object('light', {
        'on': ?on,
        'brightness': ?brightness,
        'cct_k': ?cct,
      }),
    );
  }

  Future<List<Json>> scanWifi() async {
    final networks = await _request(
      'scan',
      timeout: const Duration(seconds: 12),
    );
    if (networks is! List) throw const FormatException('Wi-Fi list');
    return networks.whereType<Json>().toList();
  }

  Future<Json> maintenance() => _object('maintenance');
  Future<Json> homeKit([Json? change]) => _object('homekit', change);
  Future<Json> configurePower(Json config) => _object('lamp-power', config);
  Future<Json> configureWifi(Json config) => _object('setup', config);
  Future<void> logout() async {
    try {
      await _object('logout', {});
    } finally {
      _session = null;
    }
  }

  Future<void> upload(
    FirmwareImage firmware,
    void Function(double fraction) progress,
  ) async {
    final request = await _open('ota', write: true);
    request.headers.contentType = ContentType.binary;
    request.contentLength = firmware.size;
    await request
        .addStream(_chunks(firmware.bytes, progress))
        .timeout(const Duration(minutes: 3));
    final result = await _finish(request, 'ota', const Duration(minutes: 3));
    if (result is! Json || result['accepted'] != true) {
      throw const FormatException('OTA response');
    }
  }

  Stream<List<int>> _chunks(
    Uint8List bytes,
    void Function(double) progress,
  ) async* {
    for (var start = 0; start < bytes.length; start += 16384) {
      final end = (start + 16384).clamp(start, bytes.length);
      yield Uint8List.sublistView(bytes, start, end);
      progress(end / bytes.length);
    }
  }

  Future<Json> _object(String endpoint, [Json? body]) async {
    final decoded = await _request(endpoint, body: body);
    if (decoded is! Json) throw const FormatException('Expected an object');
    return decoded;
  }

  Future<Object?> _request(
    String endpoint, {
    Json? body,
    Duration? timeout,
  }) async {
    final effectiveTimeout = timeout ?? _timeout;
    final request = await _open(
      endpoint,
      write: body != null,
      timeout: effectiveTimeout,
    );
    if (body != null) {
      request.headers.contentType = ContentType.json;
      final bytes = utf8.encode(jsonEncode(body));
      request.contentLength = bytes.length;
      request.add(bytes);
    }
    return _finish(request, endpoint, effectiveTimeout);
  }

  Future<HttpClientRequest> _open(
    String endpoint, {
    required bool write,
    Duration? timeout,
  }) async {
    final request = await _client
        .openUrl(write ? 'POST' : 'GET', _base.replace(path: '/api/$endpoint'))
        .timeout(timeout ?? _timeout);
    request.followRedirects = false;
    request.headers.set('X-XH-Language', 'zh');
    if (endpoint != 'login') {
      if (_session case final token?) {
        request.headers.set('X-XH-Session', token);
      }
    }
    if (write) request.headers.set('X-XH-Request', '1');
    return request;
  }

  static String? _parseErrorBody(String content) {
    final trimmed = content.trim();
    if (trimmed.isEmpty) return null;
    try {
      final json = jsonDecode(trimmed);
      if (json is Json) {
        final msg = (json['error'] ?? json['message'])?.toString().trim();
        if (msg != null && msg.isNotEmpty) return msg;
      }
    } on FormatException {
      // Firmware errors use text/plain; avoid surfacing raw HTML responses.
      if (!trimmed.startsWith('<') && trimmed.length <= 240) {
        return trimmed;
      }
    }
    return null;
  }

  Future<Object?> _finish(
    HttpClientRequest request,
    String endpoint,
    Duration timeout,
  ) async {
    final response = await request.close().timeout(
      timeout,
      onTimeout: () {
        request.abort();
        throw TimeoutException('灯具响应超时');
      },
    );
    final content = await utf8.decoder.bind(response).join().timeout(timeout);
    final code = response.statusCode;
    if (code == 401) {
      if (endpoint != 'login') _session = null;
      throw LampException(
        endpoint == 'login'
            ? (_parseErrorBody(content) ?? '管理密码错误')
            : '会话已失效，请重新登录',
        status: code,
      );
    }
    if (code != 200) {
      throw LampException(
        _parseErrorBody(content) ?? '灯具返回 HTTP $code',
        status: code,
      );
    }
    return jsonDecode(content);
  }

  void close() => _client.close(force: true);
}
