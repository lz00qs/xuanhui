import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show Digest, sha256;
import 'package:cryptography/cryptography.dart'
    show Ed25519, KeyPairType, Signature, SimplePublicKey;

import 'lamp_exception.dart';

const _slotBytes = 0x1a9000;
const _manifest = 101;
const _publicKey = String.fromEnvironment('XH_BLE_OTA_PUBLIC_KEY');

String _elf(Uint8List bytes, int offset) {
  final hash = Uint8List.sublistView(bytes, offset, offset + 32);
  if (hash.every((b) => b == 0) || hash.every((b) => b == 255)) {
    throw const LampException('缺少有效的固件镜像标识');
  }
  return Digest(hash).toString();
}

class BlePackage {
  // Legacy BLE update services expose the active slot but no capacity.
  static const int slotCapacity = _slotBytes;

  BlePackage._(
    this.name,
    this.version,
    this.image,
    this.uploadBytes,
    this._start,
  );

  final String name, version, image;
  // LAN sends the entire selected file. BLE sends a separate START command
  // and streams only the application, with offsets relative to the BIN.
  final Uint8List uploadBytes;
  final Uint8List _start;
  bool get signed => _start.length == _manifest;
  int get _offset => signed ? _manifest : 0;
  int get size => uploadBytes.length - _offset;
  int get slotRemaining => _slotBytes - size;
  bool get dev => version.endsWith('-dev-no-pd');
  bool get appTest => version.contains('-app-test-');
  bool get signatureVerified => signed && _publicKey.isNotEmpty;
  String get verificationLabel => !signed
      ? '未签名的开发者镜像，已核对完整性'
      : signatureVerified
      ? '本地签名校验通过，设备将再次验签'
      : '完整性校验通过，签名由设备验证';

  static Future<BlePackage> read(File file, {bool allowBin = false}) async {
    final name = file.uri.pathSegments.last;
    final signed = name.toLowerCase().endsWith('.xhota');
    if (!signed && !(allowBin && name.toLowerCase().endsWith('.bin'))) {
      throw LampException(
        allowBin ? '请选择 .xhota 签名包或开发者 .bin 镜像' : '请选择签名的 .xhota 固件包',
      );
    }
    final offset = signed ? _manifest : 0;
    late final Uint8List bytes;
    try {
      final handle = await file.open();
      try {
        final size = await handle.length();
        if (size < offset + 320 || size > offset + _slotBytes) {
          throw const LampException('固件包不完整或超过目标分区容量');
        }
        bytes = await handle.read(size + 1);
        if (size != bytes.length) throw const LampException('固件文件已变化，请重新选择');
      } finally {
        await handle.close();
      }
    } on FileSystemException {
      throw const LampException('无法读取固件包，请重新选择');
    }

    final app = Uint8List.sublistView(bytes, offset);
    if (signed &&
        (bytes[0] != 1 ||
            ByteData.sublistView(bytes).getUint32(1, Endian.little) !=
                app.length)) {
      throw const LampException('固件包格式或长度错误');
    }
    final digest = sha256.convert(app);
    if ((signed && digest != Digest(bytes.sublist(5, 37))) ||
        sha256.convert(Uint8List.sublistView(app, 0, app.length - 32)) !=
            Digest(app.sublist(app.length - 32))) {
      throw const LampException('固件包或应用镜像校验失败，请重新获取');
    }
    final data = ByteData.sublistView(app);
    String field(int offset) {
      final text = Uint8List.sublistView(app, offset, offset + 32);
      final end = text.indexOf(0);
      return end < 0 ? '' : String.fromCharCodes(text, 0, end);
    }

    final version = field(48);
    final pattern = RegExp(
      r'^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(-dev-no-pd|-app-test-[abr])?$',
    );
    if (app[0] != 0xe9 ||
        data.getUint16(12, Endian.little) != 5 ||
        data.getUint32(32, Endian.little) != 0xabcd5432 ||
        field(80) != 'xuanhui-hub' ||
        !pattern.hasMatch(version)) {
      throw const LampException('请选择适用于玄晖 ESP32-C3 的正式版或开发板固件');
    }
    final image = _elf(app, 176);
    if (signed && _publicKey.isNotEmpty) {
      try {
        final raw = base64.decode(_publicKey);
        if (raw.length != 32) throw const FormatException();
        final key = SimplePublicKey(raw, type: KeyPairType.ed25519);
        final verified = await Ed25519().verify(
          bytes.sublist(0, 37),
          signature: Signature(bytes.sublist(37, _manifest), publicKey: key),
        );
        if (!verified) throw const LampException('固件包签名验证失败');
      } on FormatException {
        throw const LampException('应用内的固件公钥配置无效');
      } on LampException {
        rethrow;
      } catch (_) {
        throw const LampException('固件包签名验证失败');
      }
    }
    final start = signed ? bytes.sublist(0, _manifest) : Uint8List(37);
    if (!signed) {
      start[0] = 2;
      ByteData.sublistView(start).setUint32(1, app.length, Endian.little);
      start.setAll(5, digest.bytes);
    }
    return BlePackage._(
      name,
      version,
      image,
      bytes.asUnmodifiableView(),
      start,
    );
  }
}

const _idle = 0,
    _starting = 1,
    _receiving = 2,
    _verifying = 3,
    _accepted = 4,
    _failed = 5;
const _errors = [
  '',
  '设备已取消更新',
  '设备接收固件超时',
  '设备拒绝了固件签名，请核对签名公钥',
  '灯具正忙，请关闭配对窗口、断开其他客户端并确认灯已关闭',
  '固件与设备型号或版本不匹配',
  '设备写入固件失败',
  '设备校验固件镜像失败',
  '设备无法设置启动分区',
  '设备可用内存不足',
];

class BleStatus {
  BleStatus._(
    this.state,
    this.error,
    this.slot,
    this.processed,
    this.total,
    this.freeHeap,
    this.minHeap,
    this.largest,
    this.stackFree,
    this.image,
    this.valid,
    this.dev,
    this.appTest,
    this.developer,
  );

  final int state, error, slot, processed, total;
  final int freeHeap, minHeap, largest, stackFree;
  final String image;
  final bool valid, dev, appTest, developer;

  static BleStatus decode(Uint8List raw) {
    if (raw.length != 64) throw const LampException('蓝牙更新状态长度错误');
    final data = ByteData.sublistView(raw);
    int word(int offset) => data.getUint32(offset, Endian.little);
    if (raw[0] != 1 ||
        raw[1] > _failed ||
        raw[2] >= _errors.length ||
        (raw[1] == _failed) != (raw[2] != 0) ||
        (raw[3] != 0x10 && raw[3] != 0x11) ||
        word(4) > word(8) ||
        word(8) > _slotBytes ||
        raw[60] > 1 ||
        raw[61] > 2 ||
        !const {0, 2, 3}.contains(raw[62]) ||
        raw[63] != 0) {
      throw const LampException('设备返回了无效的蓝牙更新状态');
    }
    return BleStatus._(
      raw[1],
      raw[2],
      raw[3] - 0x10,
      word(4),
      word(8),
      word(12),
      word(16),
      word(20),
      word(24),
      _elf(raw, 28),
      raw[60] == 1,
      raw[61] == 1,
      raw[61] == 2,
      raw[62] == 3,
    );
  }

  void _checkError() {
    if (state == _failed) throw _BoardRejected(_errors[error]);
  }
}

class _BoardRejected extends LampException {
  const _BoardRejected(super.message);
}

class BleBootUnconfirmed extends LampException {
  const BleBootUnconfirmed() : super('暂未确认新固件启动，请先核对设备运行镜像，勿重复上传');
}

class BleBootRollback extends LampException {
  const BleBootRollback() : super('设备仍在运行更新前的固件，可能已回滚');
}

abstract interface class BleUpdateLink {
  Future<Uint8List> otaStatus();
  Future<void> otaCommand(Uint8List value);
  Future<void> otaData(Uint8List packet);
  Future<int> otaMtu();

  /// Connect only to the same bonded peripheral.
  Future<void> otaReconnect();
}

/// Only the pre-reboot worker's measurements belong to this transfer.
/// A stack value of zero before task startup means no sample yet.
class BleTransferMetrics {
  int? freeHeap, largest, stackFree;
  int samples = 0;

  void record(BleStatus status) {
    if (status.state != _receiving &&
        status.state != _verifying &&
        status.state != _accepted) {
      return;
    }
    samples++;
    freeHeap = min(freeHeap ?? status.freeHeap, status.freeHeap);
    largest = min(largest ?? status.largest, status.largest);
    if (status.stackFree != 0) {
      stackFree = min(stackFree ?? status.stackFree, status.stackFree);
    }
  }
}

Future<BleStatus> runBleUpdate(
  BleUpdateLink link,
  BlePackage package, {
  required void Function(double fraction, String stage) progress,
  required bool Function() cancelled,
  Future<void> Function(BleStatus status)? beforeStart,
  BleTransferMetrics? metrics,
}) async {
  try {
    return await _Update(
      link,
      package,
      progress,
      cancelled,
      metrics,
    ).run(beforeStart);
  } on LampException {
    rethrow;
  } on TimeoutException {
    throw const LampException('蓝牙固件传输超时，请检查设备连接');
  } catch (_) {
    throw const LampException('蓝牙固件传输中断，请检查设备连接');
  }
}

class _Update {
  _Update(this.link, this.package, this.progress, this.cancelled, this.metrics);

  final BleTransferMetrics? metrics;
  final BleUpdateLink link;
  final BlePackage package;
  final void Function(double, String) progress;
  final bool Function() cancelled;
  final clock = Stopwatch()..start();
  late final BleStatus before;
  int confirmed = 0;

  void _checkTransfer() {
    if (cancelled()) throw const LampException('已取消蓝牙更新');
    if (clock.elapsed >= const Duration(minutes: 7)) {
      throw const LampException('蓝牙固件传输超时，请靠近设备后重试');
    }
  }

  static const _timeout = Duration(seconds: 12);

  Future<BleStatus> _status() async =>
      BleStatus.decode(await link.otaStatus().timeout(_timeout));

  bool _sameDevice(BleStatus s) =>
      s.slot == before.slot &&
      s.image == before.image &&
      s.dev == before.dev &&
      s.appTest == before.appTest;

  Future<void> _wait(int expected, {bool committing = false}) async {
    final deadline = clock.elapsed + const Duration(seconds: 30);
    while (clock.elapsed < deadline) {
      if (!committing) _checkTransfer();
      final s = await _status();
      s._checkError();
      if (!_sameDevice(s) ||
          (s.total != package.size &&
              !(s.state == _starting && s.total == 0)) ||
          s.processed < confirmed ||
          s.processed > expected) {
        throw const LampException('设备运行镜像或固件写入进度异常');
      }
      confirmed = s.processed;
      metrics?.record(s);
      if (committing) {
        if (s.state == _accepted && confirmed == expected) return;
        if (s.state != _receiving && s.state != _verifying) {
          throw const LampException('设备提交状态异常');
        }
      } else {
        if (s.state == _receiving && confirmed == expected) return;
        if (s.state != _receiving && !(s.state == _starting && expected == 0)) {
          throw const LampException('设备接收状态异常');
        }
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    throw const LampException('等待设备写入固件超时');
  }

  Future<void> _cancel() async {
    try {
      final s = await _status();
      if (_sameDevice(s) &&
          s.total == package.size &&
          (s.state == _starting || s.state == _receiving)) {
        await link.otaCommand(Uint8List.fromList([3])).timeout(_timeout);
      }
    } catch (_) {
      // Disconnect also cancels an uncommitted transfer on the board.
    }
  }

  Future<BleStatus> run(
    Future<void> Function(BleStatus status)? beforeStart,
  ) async {
    _checkTransfer();
    progress(0, '正在检查连接与固件');
    final mtu = await link.otaMtu().timeout(_timeout);
    if (mtu < 104 || mtu > 517) throw const LampException('蓝牙连接的 MTU 不支持固件更新');
    before = await _status();
    if (!package.signed && !before.developer) {
      throw const LampException('设备尚未开启开发者模式，请选择签名的 .xhota 固件包');
    }
    if (before.appTest != package.appTest) {
      throw const LampException('App 测试固件仅适用于 App 测试板');
    }
    if (before.dev != package.dev) throw const LampException('开发板和正式版固件不能混用');
    if (before.image == package.image) {
      throw const LampException('设备正在运行相同的固件镜像');
    }
    if (before.state != _idle && before.state != _failed) {
      throw const LampException('设备已在更新固件');
    }

    // Complete read-only admission checks before asking the controller to
    // switch off the lamp. Cancellation is still possible before START.
    _checkTransfer();
    await beforeStart?.call(before);
    // The board enforces exclusive ownership at START, including for clients
    // with no local verification key. Only RECEIVING permits image bytes.
    progress(0.01, package.signed ? '正在由设备验证固件签名' : '正在检查开发者模式');
    _checkTransfer();
    await link.otaCommand(Uint8List.fromList(package._start)).timeout(_timeout);
    try {
      await _wait(0);
      final limit = min(240, mtu - 7);
      int offset = 0;
      while (offset < package.size) {
        final end = min(offset + 16 * 1024, package.size);
        while (offset < end) {
          _checkTransfer();
          final n = min(limit, end - offset);
          final packet = Uint8List(n + 4);
          ByteData.sublistView(packet).setUint32(0, offset, Endian.little);
          packet.setRange(
            4,
            packet.length,
            package.uploadBytes,
            package._offset + offset,
          );
          await link.otaData(packet).timeout(_timeout);
          offset += n;
        }
        // ATT only acknowledged queueing. Confirm the flash worker caught up.
        await _wait(end);
        progress(0.02 + 0.93 * confirmed / package.size, '正在传输固件');
      }
      _checkTransfer();
    } on _BoardRejected {
      rethrow;
    } catch (_) {
      await _cancel();
      rethrow;
    }

    progress(0.96, '正在提交固件');
    try {
      await link.otaCommand(Uint8List.fromList([2])).timeout(_timeout);
      await _wait(package.size, committing: true);
    } on _BoardRejected {
      rethrow;
    } catch (_) {
      // COMMIT may already have selected the new boot slot. Never send it
      // again or issue CANCEL after an ambiguous acknowledgement.
    }
    progress(0.98, '正在重连并确认启动');
    final after = await _verifyBoot();
    progress(1, '新固件已启动并验证');
    return after;
  }

  Future<BleStatus> _verifyBoot() async {
    const unconfirmed = BleBootUnconfirmed();
    final deadline = clock.elapsed + const Duration(seconds: 90);
    Future<T> request<T>(
      Future<T> Function() call, [
      Duration limit = _timeout,
    ]) {
      final left = deadline - clock.elapsed;
      if (left <= Duration.zero) throw unconfirmed;
      return call().timeout(left < limit ? left : limit);
    }

    await Future<void>.delayed(const Duration(seconds: 3));
    bool reconnect = true;
    while (clock.elapsed < deadline) {
      late final Uint8List raw;
      try {
        if (reconnect) {
          await request(link.otaReconnect, const Duration(seconds: 30));
          await request(link.otaMtu);
          reconnect = false;
        }
        raw = await request(link.otaStatus);
      } catch (_) {
        reconnect = true;
        await Future<void>.delayed(const Duration(milliseconds: 1200));
        continue;
      }
      final s = BleStatus.decode(raw);
      s._checkError();
      if (_sameDevice(s)) {
        if (s.state == _idle) throw const BleBootRollback();
      } else {
        if (s.dev != package.dev ||
            s.appTest != package.appTest ||
            s.image != package.image ||
            s.slot == before.slot ||
            s.state != _idle) {
          throw const LampException('重启后的设备、固件镜像或分区与目标不符');
        }
        if (s.valid) return s;
      }
      await Future<void>.delayed(const Duration(milliseconds: 1200));
    }
    throw unconfirmed;
  }
}
