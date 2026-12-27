import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:multicast_dns/multicast_dns.dart';

import 'lamp_connection.dart';
import 'native_panel.dart';

Future<List<SavedLamp>>? _androidScan;
final _xuanHuiHostPattern = RegExp(r'^xuanhui-hub(?:-[0-9a-f]{4})?\.local$');

SavedLamp? discoveredLampFromService(String target, int port, {String? name}) {
  final host = target.trim().replaceFirst(RegExp(r'\.$'), '').toLowerCase();
  if (!_xuanHuiHostPattern.hasMatch(host)) return null;
  final address = port <= 0 || port == 80 ? host : '$host:$port';
  final label = name?.trim();
  return SavedLamp(
    label != null && label.isNotEmpty ? label : '玄晖 · 新发现灯具',
    address,
  );
}

Future<List<SavedLamp>> discoverLanLamps() async {
  final ios = defaultTargetPlatform == TargetPlatform.iOS;
  if (defaultTargetPlatform == TargetPlatform.macOS || ios) {
    try {
      final raw = await desktopChannel.invokeMethod<List<Object?>>(
        'discoverLan',
      );
      if (raw != null) {
        final found = <String, SavedLamp>{};
        for (final item in raw) {
          if (item is Map) {
            final host = item['host']?.toString() ?? '';
            final port = item['port'] is int ? item['port'] as int : 80;
            final name = item['name']?.toString();
            final lamp = discoveredLampFromService(host, port, name: name);
            if (lamp != null) found[lamp.address] = lamp;
          }
        }
        return found.values.toList();
      }
    } on MissingPluginException {
      // macOS can use direct mDNS lookup without the host channel.
    } on FlutterError {
      // Fall back when called outside an initialized Flutter binding.
    }
    // iOS uses the declared Bonjour service, without raw multicast sockets.
    if (ios) return [];
  }
  if (defaultTargetPlatform != TargetPlatform.android) {
    return _discoverWithMdnsClient();
  }
  // Reopening the dialog while scanning must not release another scan's Wi-Fi lock.
  return _androidScan ??= _discoverAndroid().whenComplete(
    () => _androidScan = null,
  );
}

Future<List<SavedLamp>> _discoverAndroid() async {
  // Some Wi-Fi chipsets filter replies to the first NSD query. Hold one lock
  // for both native discovery and its direct mDNS fallback.
  final locked = await _androidMulticast(true);
  try {
    final lamps = await _discoverNsd();
    if (lamps.isNotEmpty) return lamps;
    return await _discoverWithMdnsClient();
  } finally {
    if (locked) await _androidMulticast(false);
  }
}

Future<bool> _androidMulticast(bool enabled) async {
  try {
    await desktopChannel.invokeMethod<void>('setMulticastEnabled', enabled);
    return true;
  } on MissingPluginException {
    return false;
  } on PlatformException {
    // NSD may still work, and a release failure must not discard its results.
    return false;
  }
}

Future<List<SavedLamp>> _discoverNsd() async {
  try {
    // NSD checks the model TXT record. LanLamp.status still verifies the HTTP
    // identity before accepting a device or requesting its password.
    final items = await desktopChannel
        .invokeListMethod<Object?>('discoverLan')
        .timeout(const Duration(seconds: 4), onTimeout: () => null);
    final found = <String, SavedLamp>{};
    for (final item in items ?? const []) {
      if (item case {
        'host': String host,
        'port': int port,
        'name': String name,
      }) {
        if (InternetAddress.tryParse(host)?.type != InternetAddressType.IPv4 ||
            port < 1 ||
            port > 65535) {
          continue;
        }
        final address = port == 80 ? host : '$host:$port';
        found[address] = SavedLamp(name, address, ip: host);
      }
    }
    return found.values.toList();
  } on MissingPluginException {
    // Older hosts only provide the multicast lock.
    return [];
  } on PlatformException {
    // An unavailable NSD service can still permit direct multicast.
    return [];
  }
}

Future<List<SavedLamp>> _discoverWithMdnsClient() async {
  final mdns = MDnsClient(
    rawDatagramSocketFactory:
        (
          dynamic host,
          int port, {
          bool reuseAddress = true,
          bool reusePort = true,
          int ttl = 255,
        }) {
          return RawDatagramSocket.bind(
            host,
            port,
            reuseAddress: reuseAddress,
            reusePort: !Platform.isWindows && reusePort,
            ttl: ttl,
          );
        },
  );
  await mdns.start(
    onError: (_, _) {},
    interfacesFactory: (type) async {
      final all = await NetworkInterface.list(
        includeLinkLocal: true,
        type: type,
        includeLoopback: false,
      );
      final preferred = all.where((iface) {
        final name = iface.name.toLowerCase();
        return !name.startsWith('utun') &&
            !name.startsWith('llw') &&
            !name.startsWith('awdl') &&
            !name.startsWith('bridge');
      }).toList();
      return preferred.isNotEmpty ? preferred : all;
    },
  );
  try {
    final pointers = await mdns
        .lookup<PtrResourceRecord>(
          ResourceRecordQuery.serverPointer('_http._tcp.local'),
          timeout: const Duration(milliseconds: 1800),
        )
        .toList();
    final names = pointers.map((p) => p.domainName).toSet();
    final services = await Future.wait(
      names.map((name) {
        return mdns
            .lookup<SrvResourceRecord>(
              ResourceRecordQuery.service(name),
              timeout: const Duration(milliseconds: 1000),
            )
            .toList();
      }),
    );
    final found = <String, SavedLamp>{};
    for (final srv in services.expand((group) => group)) {
      final lamp = discoveredLampFromService(srv.target, srv.port);
      if (lamp != null) found[lamp.address] = lamp;
    }
    return found.values.toList();
  } finally {
    mdns.stop();
  }
}
