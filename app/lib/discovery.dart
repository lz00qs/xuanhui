import 'package:multicast_dns/multicast_dns.dart';

import 'lamp_connection.dart';

Future<List<SavedLamp>> discoverLanLamps() async {
  final mdns = MDnsClient();
  await mdns.start();
  try {
    final pointers = await mdns
        .lookup<PtrResourceRecord>(
          ResourceRecordQuery.serverPointer('_http._tcp.local'),
          timeout: const Duration(milliseconds: 1200),
        )
        .toList();
    final names = pointers.map((p) => p.domainName).toSet();
    final services = await Future.wait(
      names.map((name) {
        return mdns
            .lookup<SrvResourceRecord>(
              ResourceRecordQuery.service(name),
              timeout: const Duration(milliseconds: 900),
            )
            .toList();
      }),
    );
    final found = <String, SavedLamp>{};
    for (final srv in services.expand((group) => group)) {
      final host = srv.target.replaceFirst(RegExp(r'\.$'), '').toLowerCase();
      if (!RegExp(r'^xuanhui-hub(?:-[0-9a-f]{4})?\.local$').hasMatch(host)) {
        continue;
      }
      final address = srv.port == 80 ? host : '$host:${srv.port}';
      found[address] = SavedLamp('玄晖 · 新发现灯具', address);
    }
    return found.values.toList();
  } finally {
    mdns.stop();
  }
}
