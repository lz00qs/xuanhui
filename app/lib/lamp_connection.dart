import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

typedef Json = Map<String, dynamic>;

enum LinkMode {
  automatic('自动'),
  lan('仅 LAN'),
  ble('仅 BLE');

  const LinkMode(this.label);
  final String label;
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
    this.outputActive,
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
    final output = data['output'];
    final min = power['min_pct'];
    final max = power['max_pct'];
    final validRange =
        min is int && max is int && min >= 1 && max <= 100 && min < max;
    return LampState(
      on: on,
      brightness: validRange ? brightness.clamp(min, max) : brightness,
      cct: (data['cct_k'] is int ? data['cct_k'] as int : 4000).clamp(
        2700,
        5000,
      ),
      min: validRange ? min : 1,
      max: validRange ? max : 100,
      canStart: power['web_start_ready'] != false,
      pending: data['pending'] == true,
      outputActive: output is Json && output['active'] is bool
          ? output['active'] as bool
          : null,
      power: power,
    );
  }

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
      outputActive: on ?? outputActive,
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
  final bool? outputActive;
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
  LanLamp(String address)
    : _base = parseAddress(address),
      _client = HttpClient()..connectionTimeout = _timeout;

  static const _timeout = Duration(seconds: 4);
  final Uri _base;
  final HttpClient _client;
  String? _session;
  bool get authenticated => _session != null;
  String get address => _base.authority;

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
    return uri;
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
    Duration timeout = _timeout,
  }) async {
    final request = await _open(endpoint, write: body != null);
    if (body != null) {
      request.headers.contentType = ContentType.json;
      final bytes = utf8.encode(jsonEncode(body));
      request.contentLength = bytes.length;
      request.add(bytes);
    }
    return _finish(request, endpoint, timeout);
  }

  Future<HttpClientRequest> _open(
    String endpoint, {
    required bool write,
  }) async {
    final request = await _client
        .openUrl(write ? 'POST' : 'GET', _base.replace(path: '/api/$endpoint'))
        .timeout(_timeout);
    request.followRedirects = false;
    request.headers.set('X-XH-Language', 'zh');
    if (_session case final token?) request.headers.set('X-XH-Session', token);
    if (write) request.headers.set('X-XH-Request', '1');
    return request;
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
        endpoint == 'login' ? '管理密码错误' : '会话已失效，请重新连接',
        status: code,
      );
    }
    if (code != 200) {
      String? error;
      try {
        final json = jsonDecode(content);
        if (json is Json) {
          error = (json['error'] ?? json['message'])?.toString();
        }
      } on FormatException {
        // Fall back to the HTTP status.
      }
      throw LampException(error ?? '灯具返回 HTTP $code', status: code);
    }
    return jsonDecode(content);
  }

  void close() => _client.close(force: true);
}
