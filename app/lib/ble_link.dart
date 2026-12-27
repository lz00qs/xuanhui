import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:universal_ble/universal_ble.dart';

import 'ble_update.dart';
import 'lamp_connection.dart';

class BlePeer {
  const BlePeer(this.id, this.name);
  final String id, name;
}

/// A saved route is no longer recognized as bonded. A failed connection or
/// an interrupted encryption handshake alone cannot establish this.
class BleBondLostException extends LampException {
  const BleBondLostException() : super('本机蓝牙配对已失效，请重新配对');
}

const _offline = LampException('蓝牙连接已断开，请重新连接灯具');
const _pairing = LampException('无法恢复已绑定的连接，请检查系统蓝牙配对记录，必要时重新扫描添加灯具');
const _incomplete = LampException('未收到灯具确认，请求可能已被拒绝、超时或断开。请用 SW1 重新开启配对。');
const _systemPairingIncomplete = LampException(
  '灯具已同意，但系统配对未完成，可能已超时或断开。请用 SW1 重新开启配对，若系统弹窗请及时点「配对」。',
);
const _pairingClosed = LampException('配对窗口未开启或绑定已满，请检查绑定数量并用 SW1 开启配对');
const _permissions = LampException('请在系统设置中允许蓝牙或附近设备权限');
const _unavailable = LampException('蓝牙不可用，请检查蓝牙适配器和系统蓝牙开关');
const _noOta = LampException('当前灯具不支持蓝牙固件更新');

LampException _failure(Object error, String message) {
  if (error is LampException) return error;
  final e = error is UniversalBleException
      ? error
      : UniversalBleException.fromError(error);
  return switch (e.code) {
    UniversalBleErrorCode.bluetoothUnauthorized ||
    UniversalBleErrorCode.bluetoothNotAllowed => _permissions,
    UniversalBleErrorCode.bluetoothNotAvailable ||
    UniversalBleErrorCode.bluetoothNotEnabled => _unavailable,
    UniversalBleErrorCode.deviceDisconnected ||
    UniversalBleErrorCode.connectionTerminated => _offline,
    UniversalBleErrorCode.notPaired ||
    UniversalBleErrorCode.pairingFailed ||
    UniversalBleErrorCode.pairingCancelled ||
    UniversalBleErrorCode.pairingTimeout ||
    UniversalBleErrorCode.authenticationFailure ||
    UniversalBleErrorCode.insufficientAuthentication ||
    UniversalBleErrorCode.insufficientAuthorization ||
    UniversalBleErrorCode.insufficientEncryption => _pairing,
    _ => LampException(message),
  };
}

// Android status numbers overlap ATT application codes. Interpret those codes
// only on writes to a characteristic that actually returns them.
LampException? _writeFailure(String uuid, UniversalBleException e) {
  final att = int.tryParse(e.details.toString());
  if (uuid == BleProtocol.pairing && att == 0x85) {
    return const LampException('配对窗口已结束或被其他设备占用，请重新检查灯具状态');
  }
  if (uuid == BleProtocol.control && att == 0x80) {
    return const LampException('灯具拒绝了控灯操作，请检查供电、功率设置和本地按键状态');
  }
  if (uuid == BleProtocol.management && att == 0x81) {
    return const LampException('灯具仍在处理管理请求，请稍后再试');
  }
  if (uuid != BleProtocol.ota && uuid != BleProtocol.data) return null;
  return switch (att) {
    0x81 => const LampException('灯具忙，请等待启动验证完成，关闭配对窗口并断开其他蓝牙客户端后再更新'),
    0x82 => const LampException('蓝牙固件写入位置不匹配'),
    0x83 => const LampException('灯具拒绝了固件数据，请检查更新包和传输长度'),
    0x84 => const LampException('灯具暂时没有足够资源处理蓝牙更新'),
    _ => null,
  };
}

enum BlePairingStep { waiting, approved }

abstract interface class BleLink implements BleUpdateLink {
  Future<List<BlePeer>> scan();

  /// Explicit add from the scanner. Saved devices use reconnectKnown instead.
  Future<LampState> connect(
    String id, {
    void Function(BlePairingStep)? onPairing,
  });
  Future<void> disconnect();
  Future<LampState> read();
  Future<String?> firmwareVersion();
  Future<LampState> write({bool? on, int? brightness, int? cct});
  Stream<LampState> get states;
  Stream<void> get disconnected;
  bool get connected;
}

/// Reopen a saved link without starting permission requests or pairing.
abstract interface class BleReconnectLink {
  Future<LampState> reconnectKnown(String id);
}

abstract interface class BleManagementLink {
  bool get supportsManagement;
  Future<Map<String, dynamic>> manage(
    String endpoint, {
    Map<String, dynamic>? body,
    String? token,
  });
}

enum _OpenMode { interactive, known, ota }

// Keep the GATT field order and omitted values in sync with ble-protocol.c.
abstract final class BleProtocol {
  static const service = '45e70101-a18b-4c70-b0c3-719a2211550f';
  static const identity = '45e70102-a18b-4c70-b0c3-719a2211550f';
  static const control = '45e70103-a18b-4c70-b0c3-719a2211550f';
  static const state = '45e70104-a18b-4c70-b0c3-719a2211550f';
  static const ota = '45e70105-a18b-4c70-b0c3-719a2211550f';
  static const data = '45e70106-a18b-4c70-b0c3-719a2211550f';
  static const management = '45e70108-a18b-4c70-b0c3-719a2211550f';
  static const version = '45e70107-a18b-4c70-b0c3-719a2211550f';
  static const pairing = '45e70109-a18b-4c70-b0c3-719a2211550f';

  static LampState decode(Uint8List bytes) {
    if (bytes.length != 12 || bytes[0] > 1 || bytes[1] < 1 || bytes[1] > 100) {
      throw const LampException('灯具返回了无效的蓝牙状态');
    }
    final frame = ByteData.sublistView(bytes);
    final cct = frame.getUint16(2, Endian.little);
    if (cct < 2700 || cct > 5000) {
      throw const LampException('灯具返回的蓝牙色温越界');
    }
    // BLE reports only the target. Never synthesize output or supply data.
    return LampState(
      on: bytes[0] == 1,
      brightness: bytes[1],
      cct: cct,
      version: frame.getUint64(4, Endian.little),
    );
  }

  static Uint8List patch({bool? on, int? brightness, int? cct}) {
    if ((on == null && brightness == null && cct == null) ||
        (brightness != null && (brightness < 1 || brightness > 100)) ||
        (cct != null && (cct < 2700 || cct > 5000))) {
      throw const LampException('请检查蓝牙开关、亮度和色温参数');
    }
    final frame = ByteData(4)
      ..setUint8(
        0,
        on == null
            ? 0xff
            : on
            ? 1
            : 0,
      )
      ..setUint8(1, brightness ?? 0)
      ..setUint16(2, cct ?? 0, Endian.little);
    return frame.buffer.asUint8List();
  }
}

// A new object per connection also isolates late events from the previous boot.
class _Session {
  _Session(this.id);
  final String id;
  StreamSubscription<bool>? connection;
  Timer? connectionCheck;
  StreamSubscription<Uint8List>? values;
  Completer<AvailabilityState>? waitingForAdapter;
  LampState? latest;
  bool ready = false;
  bool supportsOta = false;
  bool supportsVersion = false;
  bool controlReadback = false;
  bool supportsManagement = false;
  bool physicalPairing = false;
  int? managementMtu;
  int sequence = 0;
  bool updating = false;

  void inspect(List<BleService> services) {
    final matches = services.where((s) => s.uuid == BleProtocol.service);
    if (matches.length != 1) throw const LampException('未找到唯一的玄晖蓝牙服务');
    final properties = {
      for (final c in matches.single.characteristics) c.uuid: c.properties,
    };
    bool has(String uuid, CharacteristicProperty p) =>
        properties[uuid]?.contains(p) == true;
    const read = CharacteristicProperty.read;
    const write = CharacteristicProperty.write;
    if (!has(BleProtocol.identity, read) ||
        !has(BleProtocol.control, write) ||
        !has(BleProtocol.state, read) ||
        !has(BleProtocol.state, CharacteristicProperty.notify)) {
      throw const LampException('灯具缺少玄晖蓝牙控灯特征');
    }
    supportsOta =
        has(BleProtocol.ota, read) &&
        has(BleProtocol.ota, write) &&
        has(BleProtocol.data, write);
    controlReadback = has(BleProtocol.control, read);
    supportsVersion = has(BleProtocol.version, read);
    supportsManagement =
        has(BleProtocol.management, read) && has(BleProtocol.management, write);
    // Once 09 has been seen, a stale rediscovery must not silently switch
    // this connection back to the old system pairing flow.
    physicalPairing =
        physicalPairing || properties.containsKey(BleProtocol.pairing);
    if (physicalPairing &&
        (!has(BleProtocol.pairing, read) || !has(BleProtocol.pairing, write))) {
      throw const LampException('灯具的蓝牙配对特征不完整，请重新连接');
    }
  }

  // A notification and a read response may cross. Compare versions only
  // within this connection, since a reboot can restart the counter.
  bool accept(Uint8List bytes) {
    final state = BleProtocol.decode(bytes);
    if (latest != null && state.version! - latest!.version! <= 0) return false;
    latest = state;
    return true;
  }
}

class SystemBleLink implements BleLink, BleReconnectLink, BleManagementLink {
  SystemBleLink({
    this.scanDuration = const Duration(seconds: 4),
    this.securityDelay = const Duration(milliseconds: 800),
    this.connectionCheckInterval = const Duration(seconds: 30),
  });

  final Duration scanDuration, securityDelay, connectionCheckInterval;
  static const _pairTimeout = Duration(seconds: 90);
  static const _pairPollInterval = Duration(milliseconds: 500);
  final _states = StreamController<LampState>.broadcast();
  final _disconnected = StreamController<void>.broadcast();
  _Session? _session;
  // A saved Android GATT registration outlives a lost link. Keep its ID
  // until disconnect, even when the stream and Dart session are gone.
  String? _androidRegistration;
  String? _lastId;
  bool _busy = false;

  @override
  Stream<LampState> get states => _states.stream;
  @override
  Stream<void> get disconnected => _disconnected.stream;
  @override
  bool get connected => _session?.ready == true;

  // Guard whole requests, not just individual ATT operations. In particular
  // a write and its readback must not straddle a device switch.
  Future<T> _run<T>(String message, Future<T> Function() action) async {
    if (_busy) throw const LampException('请等待上一次蓝牙操作完成');
    _busy = true;
    final active = _session;
    try {
      return await action();
    } catch (error) {
      // A timed-out native operation may still own the GATT callback.
      // Discard that connection before reconciling. Never resend the write.
      if (active != null &&
          active == _session &&
          active.ready &&
          (error is TimeoutException ||
              error is UniversalBleException &&
                  (error.code == UniversalBleErrorCode.operationTimeout ||
                      error.code == UniversalBleErrorCode.connectionTimeout))) {
        await _close(lost: true).catchError((_) {});
      }
      throw _failure(error, message);
    } finally {
      _busy = false;
    }
  }

  bool get _usesCoreBluetooth =>
      defaultTargetPlatform == TargetPlatform.macOS ||
      defaultTargetPlatform == TargetPlatform.iOS;

  // Initializing CoreBluetooth can itself request permission.
  // Do not touch the plugin on startup, on LAN, or when closing an idle link.
  Future<void> _prepare({_Session? saved}) async {
    if (saved == null) {
      await UniversalBle.requestPermissions();
    } else if ((defaultTargetPlatform == TargetPlatform.android ||
            defaultTargetPlatform == TargetPlatform.iOS) &&
        !await UniversalBle.hasPermissions()) {
      throw _permissions;
    }
    final state = saved != null && _usesCoreBluetooth
        ? await _coreBluetoothAvailability(saved)
        : await UniversalBle.getBluetoothAvailabilityState();
    if (state == AvailabilityState.unauthorized) throw _permissions;
    if (state != AvailabilityState.poweredOn) throw _unavailable;
  }

  // CoreBluetooth's first state can arrive after the plugin's 10 s query
  // timeout on a cold launch. Wait for that event once, without extending
  // ATT timeouts or leaving a listener behind if the user disconnects.
  Future<AvailabilityState> _coreBluetoothAvailability(_Session s) async {
    final ready = s.waitingForAdapter = Completer<AvailabilityState>();
    final subscription = UniversalBle.availabilityStream.listen((state) {
      if (state != AvailabilityState.unknown && !ready.isCompleted) {
        ready.complete(state);
      }
    });
    try {
      final result = await ready.future.timeout(
        const Duration(seconds: 90),
        onTimeout: () => AvailabilityState.unknown,
      );
      _check(s);
      return result;
    } finally {
      s.waitingForAdapter = null;
      await subscription.cancel();
    }
  }

  @override
  Future<List<BlePeer>> scan() => _run('扫描蓝牙灯具失败，请检查系统权限', () async {
    await _prepare();
    final peers = <String, BlePeer>{};
    final subscription = UniversalBle.scanStream.listen((device) {
      if (device.connectable == false ||
          device.deviceId.isEmpty ||
          !device.services.contains(BleProtocol.service)) {
        return;
      }
      final id = device.deviceId;
      final name = device.rawName?.trim() ?? '';
      if (name.isNotEmpty || !peers.containsKey(id)) {
        peers[id] = BlePeer(id, name.isEmpty ? '玄晖' : name);
      }
    });
    try {
      await UniversalBle.startScan(
        scanFilter: ScanFilter(
          withServices: const [BleProtocol.service],
          connectableOnly: true,
        ),
      );
      await Future<void>.delayed(scanDuration);
    } finally {
      await subscription.cancel();
      await UniversalBle.stopScan();
    }
    return peers.values.toList();
  });

  void _check(_Session s) {
    if (s != _session) throw _offline;
  }

  void _detach(_Session s, {required bool lost}) {
    if (s != _session) return;
    _session = null;
    s.connectionCheck?.cancel();
    final pending = s.waitingForAdapter;
    if (pending != null && !pending.isCompleted) {
      pending.complete(AvailabilityState.unknown);
    }
    unawaited(s.connection?.cancel());
    unawaited(s.values?.cancel());
    if (lost && s.ready) _disconnected.add(null);
  }

  // A native GATT client can close without its callback reaching Dart.
  // Query Android's local connection table, without reading the lamp or
  // keeping the phone awake. Ignore late results from a previous session.
  Future<void> _checkAndroidLink(_Session s) async {
    if (s != _session || _busy || s.updating) return;
    try {
      final state = await UniversalBle.getConnectionState(
        s.id,
        timeout: const Duration(seconds: 4),
      );
      if (s == _session &&
          !_busy &&
          !s.updating &&
          state == BleConnectionState.disconnected) {
        _detach(s, lost: true);
      }
    } catch (_) {
      // An unavailable status query is not evidence of a lost connection.
    }
  }

  Future<void> _close({bool lost = false}) async {
    final s = _session;
    final id = _androidRegistration ?? (s?.connection != null ? s?.id : null);
    _androidRegistration = null;
    if (s != null) _detach(s, lost: lost);
    if (id != null) {
      await UniversalBle.disconnect(id, timeout: const Duration(seconds: 4));
    }
  }

  @override
  Future<void> disconnect() {
    _lastId = null;
    return _close();
  }

  @override
  Future<LampState> connect(
    String id, {
    void Function(BlePairingStep)? onPairing,
  }) => _connect(id, _OpenMode.interactive, onPairing: onPairing);

  @override
  Future<LampState> reconnectKnown(String id) => _connect(id, _OpenMode.known);

  Future<LampState> _connect(
    String id,
    _OpenMode mode, {
    void Function(BlePairingStep)? onPairing,
  }) => _run('连接失败，请检查灯具和蓝牙配对状态', () async {
    if (id.trim().isEmpty) throw const LampException('请先选择蓝牙灯具');
    _lastId = null;
    final s = await _open(id, mode, onPairing: onPairing);
    _check(s);
    _lastId = id;
    return s.latest!;
  });

  Future<_Session> _open(
    String id,
    _OpenMode mode, {
    void Function(BlePairingStep)? onPairing,
  }) async {
    final interactive = mode == _OpenMode.interactive;
    final closing = _close();
    final s = _session = _Session(id);
    try {
      await closing;
      _check(s);
      if (mode != _OpenMode.ota) await _prepare(saved: interactive ? null : s);
      _check(s);
      // Never recreate a removed system bond on a saved or OTA connection.
      if (!interactive && BleCapabilities.hasSystemPairingApi) {
        var paired = await UniversalBle.isPaired(id);
        if (mode == _OpenMode.known && paired == false) {
          // The system bond table can still be loading after an adapter wake.
          await Future<void>.delayed(_pairPollInterval);
          _check(s);
          await _prepare(saved: s);
          _check(s);
          paired = await UniversalBle.isPaired(id);
          _check(s);
          if (paired == false) throw const BleBondLostException();
        }
        if (paired != true) throw _pairing;
      }
      _check(s);
      s.connection = UniversalBle.connectionStream(id).listen(
        (up) {
          if (!up) _detach(s, lost: true);
        },
        onDone: () => _detach(s, lost: true),
        onError: (Object _) => _detach(s, lost: true),
      );
      // Let Android wait for this already bonded peripheral even if an
      // OEM suspends the app process. New pairing and OTA remain explicit.
      final nativeRetry =
          mode == _OpenMode.known &&
          defaultTargetPlatform == TargetPlatform.android &&
          BleCapabilities.hasSystemPairingApi;
      if (nativeRetry) _androidRegistration = id;
      await UniversalBle.connect(
        id,
        autoConnect: nativeRetry,
        timeout: const Duration(seconds: 12),
        platformConfig: ConnectionPlatformConfig(
          android: AndroidConnectionOptions(closeGattOnDetach: true),
        ),
      );
      // A cached GATT database can be available before encryption resumes.
      await Future<void>.delayed(securityDelay);
      _check(s);
      // Old firmware may hold discovery during system passkey entry.
      final timeout =
          interactive && defaultTargetPlatform == TargetPlatform.android
          ? _pairTimeout
          : null;
      s.inspect(await UniversalBle.discoverServices(id, timeout: timeout));
      final identity = await _get(s, BleProtocol.identity, timeout: timeout);
      if (ascii.decode(identity, allowInvalid: true) != 'XH-HUB-01/1') {
        throw const LampException('设备身份不匹配，请选择玄晖灯具');
      }
      // Bonded Android hosts may retain the old characteristic list even
      // across a reboot and process restart. Refresh this peripheral once
      // before subscribing when the cached service predates any of the extensions.
      if (defaultTargetPlatform == TargetPlatform.android &&
          (!s.supportsOta ||
              !s.supportsVersion ||
              !s.supportsManagement ||
              (interactive && !s.physicalPairing))) {
        List<BleService>? fresh;
        try {
          fresh = await UniversalBle.discoverServices(
            id,
            timeout: const Duration(seconds: 8),
            platformConfig: DiscoverServicesPlatformConfig(
              android: AndroidDiscoverServicesOptions(clearGattCache: true),
            ),
          );
        } catch (_) {
          // Some Android versions disallow refreshing the system cache.
          // Keep the already validated control service in that case.
        }
        _check(s);
        if (fresh != null) s.inspect(fresh);
      }
      if (s.physicalPairing) {
        await _authorize(s, mode, onPairing);
      } else {
        await _legacyBond(s, reconnect: !interactive);
      }
      _check(s);
      if (mode == _OpenMode.ota && !s.supportsOta) throw _noOta;
      if (interactive) {
        // On old Apple connections this protected read starts system pairing.
        s.accept(
          await _get(
            s,
            s.controlReadback ? BleProtocol.control : BleProtocol.state,
            timeout: _pairTimeout,
          ),
        );
      }
      s.values =
          UniversalBle.characteristicValueStream(
            id,
            BleProtocol.state,
            serviceId: BleProtocol.service,
          ).listen((value) {
            if (s != _session || s.updating) return;
            try {
              if (s.accept(value) && s.ready) _states.add(s.latest!);
            } on LampException {
              // Never overwrite a valid snapshot with a malformed notification.
            }
          });
      await _subscribe(s);
      _check(s);
      // Restored bonds can have notifications enabled before Flutter is
      // listening. Read the baseline after installing the listener. Accept
      // only the newest version if a notification arrives during the read.
      if (mode == _OpenMode.known) {
        s.accept(
          await _get(
            s,
            s.controlReadback ? BleProtocol.control : BleProtocol.state,
          ),
        );
        _check(s);
      }
      s.ready = true;
      if (defaultTargetPlatform == TargetPlatform.android) {
        s.connectionCheck = Timer.periodic(
          connectionCheckInterval,
          (_) => unawaited(_checkAndroidLink(s)),
        );
      }
      return s;
    } catch (_) {
      // A failed disconnect must not replace the reason opening failed.
      if (s == _session) await _close().catchError((_) {});
      rethrow;
    }
  }

  // Public 09 is specific to this connection. A saved connection, an OTA
  // reconnect, or an existing bond restoring encryption must never apply.
  Future<void> _authorize(
    _Session s,
    _OpenMode mode,
    void Function(BlePairingStep)? onPairing,
  ) async {
    final interactive = mode == _OpenMode.interactive;
    final elapsed = Stopwatch()..start();
    var unrecognized = 0;
    var requested = false;
    var submitting = false;
    var restoring = false;
    Duration? approvedAt;
    try {
      while (elapsed.elapsed < const Duration(minutes: 3)) {
        final bytes = await _get(s, BleProtocol.pairing);
        if (bytes.length != 1) throw const LampException('灯具返回了无效的配对状态');
        if (approvedAt != null && bytes.single != 3 && bytes.single != 4) {
          throw _systemPairingIncomplete;
        }
        switch (bytes.single) {
          case 4: // Bond and encryption confirmed by the lamp.
            if (requested && approvedAt == null) {
              onPairing?.call(BlePairingStep.approved);
            }
            return;
          case 0:
          case 1:
            // The lamp may resolve a private address after the first public
            // read. Give it time, and never infer loss after it recognized
            // the bond (6), even if encryption subsequently fails.
            if (mode == _OpenMode.known && !restoring) {
              if (++unrecognized >= 3) throw const BleBondLostException();
              break;
            }
            if (requested) throw _incomplete;
            if (!interactive || restoring) throw _pairing;
            if (bytes.single == 0) throw _pairingClosed;
            submitting = true;
            await _put(s, BleProtocol.pairing, Uint8List.fromList([1]));
            submitting = false;
            requested = true;
            onPairing?.call(BlePairingStep.waiting);
          case 2:
            if (!requested || approvedAt != null) throw _incomplete;
          case 3:
            if (!requested) throw _pairing;
            if (approvedAt == null) {
              approvedAt = elapsed.elapsed;
              onPairing?.call(BlePairingStep.approved);
            }
            if (elapsed.elapsed - approvedAt >= const Duration(seconds: 30)) {
              throw _systemPairingIncomplete;
            }
          case 5:
            throw const LampException('另一台设备正在配对，请稍后再试');
          case 6:
            restoring = true;
            if (elapsed.elapsed > const Duration(seconds: 12)) throw _pairing;
          default:
            throw const LampException('灯具返回了无效的配对状态');
        }
        await Future<void>.delayed(_pairPollInterval);
      }
      throw approvedAt == null
          ? const LampException('配对窗口已超时，请用 SW1 重新开启')
          : _systemPairingIncomplete;
    } catch (error) {
      if (error is LampException && error != _offline) rethrow;
      if (approvedAt != null) throw _systemPairingIncomplete;
      if (requested) throw _incomplete;
      if (submitting) throw const LampException('配对申请未确认，请检查灯具连接和配对窗口后重试');
      if (!interactive || restoring) throw _pairing;
      throw const LampException('未能读取配对状态，请检查灯具连接和配对窗口');
    }
  }

  Future<void> _legacyBond(_Session s, {required bool reconnect}) async {
    if (!BleCapabilities.hasSystemPairingApi ||
        await UniversalBle.isPaired(s.id) == true) {
      return;
    }
    if (reconnect) throw _pairing;
    _check(s);
    if (defaultTargetPlatform == TargetPlatform.android) {
      // The ESP starts security at CONNECT. Android's createBond() returns
      // false while its passkey dialog is already open. Wait for the system
      // bond rather than starting a second attempt with the same passkey.
      final timer = Stopwatch()..start();
      while (timer.elapsed < _pairTimeout) {
        await Future<void>.delayed(const Duration(milliseconds: 300));
        _check(s);
        if (await UniversalBle.isPaired(s.id) == true) return;
      }
      throw _pairing;
    }
    await UniversalBle.pair(s.id, timeout: _pairTimeout);
  }

  Future<void> _subscribe(_Session s) {
    _check(s);
    return UniversalBle.subscribeNotifications(
      s.id,
      BleProtocol.service,
      BleProtocol.state,
    );
  }

  Future<Uint8List> _get(_Session s, String uuid, {Duration? timeout}) async {
    _check(s);
    final result = await UniversalBle.read(
      s.id,
      BleProtocol.service,
      uuid,
      timeout: timeout,
    );
    _check(s);
    return result;
  }

  Future<void> _put(_Session s, String uuid, Uint8List bytes) async {
    _check(s);
    try {
      await UniversalBle.write(
        s.id,
        BleProtocol.service,
        uuid,
        bytes,
        withoutResponse: false,
      );
    } on UniversalBleException catch (e) {
      final reason = _writeFailure(uuid, e);
      if (reason == null) rethrow;
      throw reason;
    }
    _check(s);
  }

  _Session get _light {
    final s = _session;
    if (s == null || !s.ready) throw _offline;
    if (s.updating) throw const LampException('固件更新期间无法控灯');
    return s;
  }

  @override
  bool get supportsManagement => connected && _session!.supportsManagement;

  @override
  Future<Map<String, dynamic>> manage(
    String endpoint, {
    Map<String, dynamic>? body,
    String? token,
  }) => _run('蓝牙管理请求失败', () async {
    final s = _light;
    if (!s.supportsManagement) throw const LampException('当前固件不支持蓝牙管理');
    final request = utf8.encode(
      jsonEncode({'endpoint': endpoint, 'token': ?token, 'body': ?body}),
    );
    if (request.length > 1024) throw const LampException('蓝牙管理请求过长');
    s.managementMtu ??= await UniversalBle.requestMtu(s.id, 247);
    _check(s);
    final fragment = (s.managementMtu! - 9).clamp(14, 238);
    final id = s.sequence = s.sequence % 65535 + 1;
    for (var pos = 0; pos < request.length; pos += fragment) {
      final count = (request.length - pos).clamp(1, fragment);
      final packet = Uint8List(6 + count);
      ByteData.sublistView(packet)
        ..setUint16(0, id, Endian.little)
        ..setUint16(2, pos, Endian.little)
        ..setUint16(4, request.length, Endian.little);
      packet.setRange(6, packet.length, request, pos);
      await _put(s, BleProtocol.management, packet);
    }

    // Each read consumes a fragment on this connection. Never retry a write
    // or splice a partial response into the next transaction.
    const malformed = LampException('蓝牙管理响应无效');
    final elapsed = Stopwatch()..start();
    final reply = BytesBuilder(copy: false);
    int? expectedCode, expectedSize;
    while (elapsed.elapsed < const Duration(seconds: 15)) {
      final bytes = await _get(s, BleProtocol.management);
      if (bytes.length < 8) throw malformed;
      final frame = ByteData.sublistView(bytes);
      final code = frame.getUint16(2, Endian.little);
      final size = frame.getUint16(6, Endian.little);
      if (frame.getUint16(0, Endian.little) != id ||
          frame.getUint16(4, Endian.little) != reply.length ||
          size > 8192 ||
          (expectedSize != null && expectedSize != size) ||
          (expectedCode != null && expectedCode != code)) {
        throw malformed;
      }
      if (code == 0) {
        if (size != 0 || bytes.length != 8) throw malformed;
        await Future<void>.delayed(const Duration(milliseconds: 60));
        continue;
      }
      expectedCode = code;
      expectedSize = size;
      if (code < 100 ||
          code > 599 ||
          (bytes.length == 8 && size > 0) ||
          reply.length + bytes.length - 8 > size) {
        throw malformed;
      }
      reply.add(Uint8List.sublistView(bytes, 8));
      if (reply.length < size) continue;
      final message = utf8.decode(reply.takeBytes());
      if (code < 200 || code >= 300) {
        throw LampException(
          message.isEmpty ? '蓝牙管理请求被拒绝' : message,
          status: code,
          invalidCredentials: endpoint == 'login' && code == 401,
        );
      }
      final result = jsonDecode(message);
      if (result is! Map<String, dynamic>) throw malformed;
      return result;
    }
    throw TimeoutException('蓝牙管理请求超时');
  });

  Future<LampState> _readState(_Session s) async {
    // CoreBluetooth reports reads and notifications via the same callback.
    // Newer firmware exposes a non-notifying mirror on the control
    // characteristic. Keep subscriptions intact throughout the transaction.
    if (s.controlReadback) {
      s.accept(await _get(s, BleProtocol.control));
      return s.latest!;
    }
    final pause = _usesCoreBluetooth;
    if (pause) {
      try {
        await UniversalBle.unsubscribe(
          s.id,
          BleProtocol.service,
          BleProtocol.state,
        );
      } catch (_) {
        // The CCCD may have been written even if the response was lost.
        if (s == _session) await _close(lost: true);
        rethrow;
      }
    }
    try {
      s.accept(await _get(s, BleProtocol.state));
    } finally {
      if (pause && s == _session) {
        try {
          await _subscribe(s);
        } catch (_) {
          // A link without notifications would hide other clients' changes.
          await _close(lost: true);
          rethrow;
        }
      }
    }
    _check(s);
    return s.latest!;
  }

  @override
  Future<LampState> read() => _run('读取蓝牙灯光状态失败', () => _readState(_light));

  @override
  Future<String?> firmwareVersion() => _run('读取蓝牙固件版本失败', () async {
    final s = _light;
    if (!s.supportsVersion) return null;
    final bytes = await _get(s, BleProtocol.version);
    if (bytes.isEmpty ||
        bytes.length > 32 ||
        bytes.any((b) => b < 0x21 || b > 0x7e)) {
      return null;
    }
    return ascii.decode(bytes);
  });

  @override
  Future<LampState> write({bool? on, int? brightness, int? cct}) => _run(
    '蓝牙控灯失败，请重新读取灯光状态',
    () async {
      final s = _light;
      final patch = BleProtocol.patch(on: on, brightness: brightness, cct: cct);
      await _put(s, BleProtocol.control, patch);
      return _readState(s);
    },
  );

  _Session get _ota {
    final s = _session;
    if (s == null || !s.ready) throw _offline;
    if (!s.supportsOta) throw _noOta;
    return s;
  }

  @override
  Future<int> otaMtu() => _run('协商蓝牙更新传输长度失败', () async {
    final s = _ota;
    final mtu = await UniversalBle.requestMtu(s.id, 247);
    _check(s);
    return mtu;
  });

  Future<void> _transfer(_Session s, bool active) async {
    if (s.updating == active) return;
    s.updating = active;
    if (defaultTargetPlatform != TargetPlatform.android) return;
    try {
      await UniversalBle.requestConnectionPriority(
        s.id,
        active
            ? BleConnectionPriority.highPerformance
            : BleConnectionPriority.balanced,
        timeout: const Duration(seconds: 1),
      );
    } catch (_) {
      // The interval is a hint. Never retry an acknowledged OTA command.
    }
    _check(s);
  }

  @override
  Future<Uint8List> otaStatus() => _run('读取蓝牙更新状态失败', () async {
    final s = _ota;
    final status = await _get(s, BleProtocol.ota);
    if (status.length == 64 && status[0] == 1) {
      await _transfer(s, status[1] >= 1 && status[1] <= 4);
    }
    return status;
  });

  @override
  Future<void> otaCommand(Uint8List value) => _run('蓝牙更新命令未确认', () async {
    final s = _ota;
    await _put(s, BleProtocol.ota, value);
    await _transfer(s, value.first != 3);
  });

  @override
  Future<void> otaData(Uint8List packet) =>
      _run('蓝牙固件数据未确认', () => _put(_ota, BleProtocol.data, packet));

  @override
  Future<void> otaReconnect() => _run('重连蓝牙灯具失败', () async {
    final id = _lastId;
    if (id == null) throw _offline;
    await _open(id, _OpenMode.ota);
  });
}
