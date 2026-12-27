import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'ble_update.dart' show BlePackage;
import 'lamp_exception.dart';

export 'lamp_exception.dart';

typedef Json = Map<String, dynamic>;

final _deviceIdPattern = RegExp(r'^[0-9a-fA-F]{12}$');

// The full Wi-Fi station MAC, shared by LAN and BLE management.
String? parseDeviceId(Object? value) =>
    value is String && _deviceIdPattern.hasMatch(value)
    ? value.toLowerCase()
    : null;

// The lamp's typed BLE identity address for this client. It is distinct
// from both the Wi-Fi MAC of the lamp and the OS peripheral identifier.
final _blePeerPattern = RegExp(r'^[0-3]-[0-9a-f]{12}$');
String? parseBlePeerId(Object? value) =>
    value is String && _blePeerPattern.hasMatch(value) ? value : null;

enum LinkMode {
  automatic('自动'),
  lan('仅 LAN'),
  ble('仅 BLE');

  const LinkMode(this.label);
  final String label;
}

enum SupplyKind { normal, limited, unset, weak, waiting, fault, unavailable }

class SavedLamp {
  const SavedLamp(
    this.name,
    this.address, {
    this.deviceId,
    this.blePeerId,
    this.bleBondLost = false,
    this.signedOut = false,
    this.hostname,
    this.ip,
    this.paused = false,
  });
  final String name;
  final String address;
  final String? deviceId;
  final String? blePeerId;
  final bool bleBondLost;
  final bool signedOut;
  final String? hostname;
  final String? ip;
  final bool paused;

  Json toJson() => {
    'name': name,
    'address': address,
    'device_id': ?deviceId,
    if (address.startsWith('ble:')) ...{
      'ble_peer_id': ?blePeerId,
      if (bleBondLost) 'ble_bond_lost': true,
    },
    if (signedOut) 'signed_out': true,
    if (hostname != null && hostname!.isNotEmpty) 'hostname': hostname,
    if (ip != null && ip!.isNotEmpty) 'ip': ip,
    if (paused) 'paused': true,
  };
}

class PanelPreferences {
  const PanelPreferences({
    this.mode = LinkMode.automatic,
    this.demo = false,
    this.address = '',
    this.devices = const [],
  });

  factory PanelPreferences.decode(String? value) {
    try {
      final json = value == null ? null : jsonDecode(value);
      if (json is Json) {
        final records = json['devices'];
        return PanelPreferences(
          mode: LinkMode.values.asNameMap()[json['mode']] ?? LinkMode.automatic,
          demo: json['demo'] == true,
          address: json['address'] is String ? json['address'] as String : '',
          devices: [
            if (records is List)
              for (final record in records)
                if (record is Json &&
                    record['name'] is String &&
                    record['address'] is String)
                  SavedLamp(
                    record['name'] as String,
                    record['address'] as String,
                    deviceId: parseDeviceId(record['device_id']),
                    blePeerId: parseBlePeerId(record['ble_peer_id']),
                    bleBondLost: record['ble_bond_lost'] == true,
                    signedOut: record['signed_out'] == true,
                    paused: record['paused'] == true,
                    hostname:
                        record['hostname'] is String &&
                            (record['hostname'] as String).isNotEmpty
                        ? record['hostname'] as String
                        : null,
                    ip:
                        record['ip'] is String &&
                            (record['ip'] as String).isNotEmpty
                        ? record['ip'] as String
                        : null,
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
      outputActive: output?['active'] is bool
          ? output!['active'] as bool
          : null,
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

String lampError(Object error) => switch (error) {
  LampException(:final message) => message,
  TimeoutException() => '灯具响应超时，请检查设备连接',
  FormatException() => '灯具返回了无法识别的数据',
  _ => '无法连接灯具，请检查灯具电源和设备连接',
};

class FirmwareImage {
  const FirmwareImage._(
    this.name,
    this.bytes,
    this.version,
    this.image, [
    this.package,
  ]);

  factory FirmwareImage.fromPackage(BlePackage package) => FirmwareImage._(
    package.name,
    package.uploadBytes,
    package.version,
    package.image,
    package,
  );

  final String name;
  final Uint8List bytes;
  final String version;
  final String image;
  final BlePackage? package;
  int get size => package?.size ?? bytes.length;

  // Repeat at installation time. Developer permission or the selected
  // firmware generation can change while a file picker is open.
  void checkCompatibility(Json status) {
    final selected = package;
    if ((status['signed_ota'] == true) != (selected != null)) {
      throw const LampException('设备固件包格式已变化，请重新选择文件');
    }
    if ((status['app_test'] ?? false) != (selected?.appTest ?? false)) {
      throw const LampException('App 测试固件仅适用于 App 测试板');
    }
    if (selected == null) return;
    if (status['dev_board'] != selected.dev) {
      throw const LampException('开发板和正式版固件不能混用');
    }
    if (!selected.signed && status['developer'] != true) {
      throw const LampException('请先在设备上确认开发者模式，或选择签名的 .xhota 固件包');
    }
  }

  static Future<FirmwareImage> read(
    File file,
    int capacity, {
    Json? status,
  }) async {
    if (status != null && status['signed_ota'] == true) {
      final selected = await BlePackage.read(
        file,
        allowBin: status['developer'] == true,
      );
      if (selected.size > capacity) throw const LampException('固件镜像超过目标分区容量');
      final firmware = FirmwareImage.fromPackage(selected);
      firmware.checkCompatibility(status);
      return firmware;
    }
    // Legacy LAN devices accept application images and test-build labels.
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
    if (version.contains('-app-test-') || status?['app_test'] == true) {
      throw const LampException('App 测试板不支持旧版升级方式');
    }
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

typedef HostLookup = Future<List<InternetAddress>> Function(
  String host, {
  InternetAddressType type,
});

class LanLamp {
  LanLamp(
    String address, {
    Duration timeout = _defaultTimeout,
    String? cachedIp,
    HostLookup? lookup,
  }) : _base = parseAddress(address),
       _timeout = timeout,
       _lookup = lookup ?? InternetAddress.lookup,
       _client = HttpClient() {
    _client.connectionTimeout = timeout;
    _client.idleTimeout = const Duration(seconds: 10);
    _client.maxConnectionsPerHost = 2;
    _client.findProxy = (_) => 'DIRECT';
    rememberIp(cachedIp);
  }

  static const _defaultTimeout = Duration(seconds: 4);
  final Uri _base;
  final Duration _timeout;
  final HostLookup _lookup;
  final HttpClient _client;
  String? _session;
  String? _resolvedIp;
  String? _fallbackIp;
  String? _savedHost;
  String? _deviceId;
  String? _verifiedIp;
  int? _verifiedPort;
  String? get deviceId => _deviceId;
  String? get sessionToken => _session;
  String? get resolvedIp => _resolvedIp ?? _fallbackIp;
  bool get authenticated => _session != null;
  String get address => _base.authority;
  String? get _localHost =>
      _base.host.endsWith('.local') ? _base.host : _savedHost;
  bool get _isLocalHost => _localHost != null;
  void restoreSession(String token) =>
      _session = token.isNotEmpty ? token : null;
  void clearSession() => _session = null;

  void rememberDeviceId(String? deviceId) {
    if (deviceId != null) _bindDeviceId(deviceId);
  }

  void _bindDeviceId(Object? value) {
    final id = parseDeviceId(value);
    if (id == null || (_deviceId != null && _deviceId != id)) {
      _rejectIdentity(_wrongHost);
    }
    if (_deviceId == null) {
      _deviceId = id;
      _verifiedIp = null;
    }
  }

  static bool _isValidIpv4(String value) {
    final parsed = InternetAddress.tryParse(value.trim());
    return parsed != null && parsed.type == InternetAddressType.IPv4;
  }

  // Android NSD returns an IP. Keep the catalogue key stable and use the
  // lamp's own hostname for subsequent IPv4 resolution after a DHCP change.
  void rememberHost(String? hostname) {
    final name = hostname?.trim().toLowerCase();
    if (name == null ||
        _isLocalHost ||
        !_isValidIpv4(_base.host) ||
        InternetAddress(_base.host).isLoopback ||
        !RegExp(r'^xuanhui-hub(?:-[0-9a-f]{4})?\.local$').hasMatch(name)) {
      return;
    }
    _savedHost = name;
    _fallbackIp = _resolvedIp = _base.host;
  }

  void networkChanged() {
    _resolvedIp = null;
    _verifiedIp = null;
    _verifiedPort = null;
  }

  void rememberIp(String? ip) {
    if (ip == null || !_isValidIpv4(ip)) return;
    final clean = ip.trim();
    _fallbackIp = clean;
    if (_isLocalHost && (_resolvedIp == null || _verifiedIp == null)) {
      _resolvedIp = clean;
    }
  }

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

  static const _wrongDevice = LampException('此地址未识别为玄晖灯具');
  static const _wrongHost = LampException('此地址未识别为目标玄晖灯具');

  Never _rejectIdentity(LampException error) {
    if (_deviceId != null) clearSession();
    networkChanged();
    throw error;
  }

  Json _validateIdentity(Object? identity, String ip, int? port) {
    if (identity is! Json ||
        identity['project'] != 'xuanhui-hub' ||
        identity['model'] != 'XH-HUB-01') {
      _rejectIdentity(_wrongDevice);
    }
    if (_isLocalHost) {
      final reported = identity['hostname']?.toString().trim().toLowerCase();
      if (reported != _localHost) _rejectIdentity(_wrongHost);
    }
    // Only legacy firmware may omit the ID, and only until the first
    // successful status carrying one. A display name is never an identifier.
    if (_deviceId != null || identity.containsKey('device_id')) {
      _bindDeviceId(identity['device_id']);
    }
    _verifiedIp = ip;
    _verifiedPort = port;
    return identity;
  }

  Future<Json> status() async {
    final usedCachedIp = _isLocalHost && _resolvedIp != null;
    for (var attempt = 0; ; attempt++) {
      try {
        return await _object('status');
      } catch (error) {
        // A stale route can answer with an HTTP error or a captive portal.
        // Resolve again on the next poll even if the socket itself worked.
        networkChanged();
        if (!_isLocalHost) rethrow;
        if (error != _wrongHost && error != _wrongDevice) rethrow;
        _fallbackIp = null;
        if (!usedCachedIp || attempt != 0) rethrow;
      }
    }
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

  // Flash removal may take two 3 s phases. Wait for a definitive response
  // without ever automatically replaying a destructive request.
  Future<Json> pairing([Json? change]) => _object(
    'ble',
    change,
    change?['confirm'] == true && _timeout == _defaultTimeout
        ? const Duration(seconds: 8)
        : null,
  );
  Future<Json> manage(Json change) => _object('manage', change);
  Future<Json> pd() => _object('pd');
  Future<Json> maintenance() => _object('maintenance');
  Future<Json> homeKit([Json? change]) => _object('homekit', change);
  Future<Json> configurePower(Json config) => _object('lamp-power', config);
  Future<Json> configureWifi(Json config) => _object('setup', config);
  Future<void> logout({Duration? timeout}) async {
    try {
      await _object('logout', const {}, timeout);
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
    request.contentLength = firmware.bytes.length;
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

  Future<Json> _object(String endpoint, [Json? body, Duration? timeout]) async {
    final decoded = await _request(endpoint, body: body, timeout: timeout);
    if (decoded is! Json) throw const FormatException('Expected an object');
    return decoded;
  }

  Future<String?> _lookupIpv4(Duration timeout) async {
    try {
      final addresses = await _lookup(
        _localHost!,
        type: InternetAddressType.IPv4,
      ).timeout(timeout);
      for (final addr in addresses) {
        if (addr.type == InternetAddressType.IPv4) {
          return addr.address;
        }
      }
    } catch (_) {
      // Caller decides whether to fall back or propagate the connect failure.
    }
    return null;
  }

  Future<Uri> _targetUri(String endpoint, Duration timeout) async {
    if (!_isLocalHost) {
      return _base.replace(path: '/api/$endpoint');
    }
    var ip = _resolvedIp;
    if (ip == null) {
      // Avoid dual-stack AF_UNSPEC lookups for .local hosts: macOS waits 5 s
      // for a nonexistent IPv6 AAAA mDNS reply, exceeding our 4 s timeout.
      ip = await _lookupIpv4(timeout);
      if (ip != null) {
        _resolvedIp = ip;
        _fallbackIp = ip;
      } else if (_fallbackIp != null) {
        ip = _fallbackIp;
        _resolvedIp = ip;
      }
    }
    if (ip == null) {
      throw TimeoutException('灯具响应超时');
    }
    return Uri(
      scheme: 'http',
      host: ip,
      port: _base.hasPort ? _base.port : null,
      path: '/api/$endpoint',
    );
  }

  Future<Object?> _request(
    String endpoint, {
    Json? body,
    Duration? timeout,
  }) async {
    final effectiveTimeout = timeout ?? _timeout;
    final usedCachedIp = _isLocalHost && _resolvedIp != null;
    final attemptedIp = _resolvedIp;
    HttpClientRequest request;
    try {
      request = await _open(
        endpoint,
        write: body != null,
        timeout: effectiveTimeout,
      );
    } on Object catch (error) {
      if (usedCachedIp &&
          (error is SocketException || error is TimeoutException)) {
        networkChanged();
        final fresh = await _lookupIpv4(effectiveTimeout);
        if (fresh != null && fresh != attemptedIp) {
          _resolvedIp = fresh;
          _fallbackIp = fresh;
          request = await _open(
            endpoint,
            write: body != null,
            timeout: effectiveTimeout,
          );
        } else {
          rethrow;
        }
      } else {
        rethrow;
      }
    }
    if (body != null) {
      request.headers.contentType = ContentType.json;
      final bytes = utf8.encode(jsonEncode(body));
      request.contentLength = bytes.length;
      request.add(bytes);
    }
    try {
      return await _finish(request, endpoint, effectiveTimeout);
    } on Object catch (error) {
      if (_isLocalHost &&
          (error is SocketException || error is TimeoutException)) {
        networkChanged();
        if (usedCachedIp && body == null) {
          final fresh = await _lookupIpv4(effectiveTimeout);
          if (fresh != null && fresh != attemptedIp) {
            _resolvedIp = fresh;
            _fallbackIp = fresh;
            final retryReq = await _open(
              endpoint,
              write: false,
              timeout: effectiveTimeout,
            );
            return _finish(retryReq, endpoint, effectiveTimeout);
          }
        }
      }
      rethrow;
    }
  }

  Future<HttpClientRequest> _open(
    String endpoint, {
    required bool write,
    Duration? timeout,
  }) async {
    final effectiveTimeout = timeout ?? _timeout;
    final target = await _targetUri(endpoint, effectiveTimeout);
    // Never forward a session token, password or command to an unverified
    // address after roaming or refreshing a cached mDNS route.
    final guarded =
        (_isLocalHost || _deviceId != null || endpoint == 'status') &&
        (_session != null || write);
    HttpClientRequest? request;
    if (!guarded || _verifiedIp == target.host) {
      request = await _openAt(target, write, effectiveTimeout);
      // HttpClient can silently reconnect to the same IP after an idle
      // socket closes. Probe again before trusting that new connection.
      if (guarded &&
          _deviceId != null &&
          (_verifiedPort == null ||
              request.connectionInfo?.localPort != _verifiedPort)) {
        request.abort();
        request = null;
      }
    }
    if (request == null) {
      final probe = await _openAt(
        target.replace(path: '/api/status'),
        false,
        effectiveTimeout,
      );
      await _finish(probe, 'status', effectiveTimeout, probe: true);
      request = await _openAt(target, write, effectiveTimeout);
    }
    if (endpoint != 'login') {
      if (_session case final token?) {
        request.headers.set('X-XH-Session', token);
      }
    }
    return request;
  }

  Future<HttpClientRequest> _openAt(
    Uri target,
    bool write,
    Duration timeout,
  ) async {
    final request = await _client
        .openUrl(write ? 'POST' : 'GET', target)
        .timeout(timeout);
    request.followRedirects = false;
    if (_isLocalHost) {
      request.headers.set(
        HttpHeaders.hostHeader,
        _base.replace(host: _localHost).authority,
      );
    }
    request.headers.set('X-XH-Language', 'zh');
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
    Duration timeout, {
    bool probe = false,
  }) async {
    final port = request.connectionInfo?.localPort;
    final response = await request.close().timeout(
      timeout,
      onTimeout: () {
        request.abort();
        throw TimeoutException('灯具响应超时');
      },
    );
    final content = await utf8.decoder.bind(response).join().timeout(timeout);
    final code = response.statusCode;
    // The anonymous identity check never sent our token. Its response
    // cannot expire the real lamp's login or trigger a password retry.
    if (probe && code == 401) throw _wrongDevice;
    if (code == 401) {
      if (endpoint != 'login') _session = null;
      throw LampException(
        endpoint == 'login'
            ? (_parseErrorBody(content) ?? '管理密码错误')
            : '会话已失效，请重新登录',
        status: code,
        invalidCredentials: endpoint == 'login',
      );
    }
    if (code != 200) {
      throw LampException(
        _parseErrorBody(content) ?? '灯具返回 HTTP $code',
        status: code,
      );
    }
    final data = jsonDecode(content);
    if (endpoint == 'status' || endpoint == 'manage') {
      return _validateIdentity(data, request.uri.host, port);
    }
    return data;
  }

  void close() => _client.close(force: true);
}
