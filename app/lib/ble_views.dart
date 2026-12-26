import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
// Keep compatibility with Flutter releases bundling Material.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'ble_link.dart';
import 'ble_update.dart';
import 'design.dart';
import 'lamp_connection.dart';
import 'lamp_controller.dart';
import 'native_panel.dart';

const _t = DeskTokens();

const blePairingWindowHint = '上电后先等 3 秒，再按住 SW1 3–5 秒后松开，开启 3 分钟配对窗口。';
const _decisionHint = '按下 SW2 中键同意，向 Type-C 口方向拨动可拒绝。未操作会自动超时。';

Future<bool> showBlePicker(
  BuildContext context,
  LampController controller,
) async {
  return await showDialog<bool>(
        context: context,
        useRootNavigator: false,
        builder: (_) => _BlePicker(controller),
        barrierDismissible: false,
      ) ??
      false;
}

class _BlePicker extends StatefulWidget {
  const _BlePicker(this.controller);
  final LampController controller;
  @override
  State<_BlePicker> createState() => _BlePickerState();
}

class _BlePickerState extends State<_BlePicker> {
  List<BlePeer> devices = [];
  bool scanning = false;
  String? connecting, error;
  BlePairingStep? step;
  bool cancelling = false;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _scan();
    });
  }

  Future<void> _scan() async {
    if (scanning || connecting != null) return;
    setState(() {
      scanning = true;
      error = null;
      devices = [];
    });
    try {
      devices = await widget.controller.scanBle();
    } catch (e) {
      error = lampError(e);
    }
    if (mounted) setState(() => scanning = false);
  }

  Future<void> _connect(BlePeer peer) async {
    if (connecting != null || scanning) return;
    setState(() {
      connecting = peer.id;
      error = null;
    });
    final ok = await widget.controller.addBle(
      peer,
      onPairing: (next) {
        if (mounted && !cancelling) setState(() => step = next);
      },
    );
    if (!mounted) return;
    if (ok || cancelling) {
      Navigator.pop(context, ok);
      return;
    }
    setState(() {
      connecting = null;
      step = null;
      error = widget.controller.error ?? '蓝牙连接失败';
    });
  }

  void _cancel() {
    if (connecting == null) {
      Navigator.pop(context, false);
    } else if (step == BlePairingStep.waiting && !cancelling) {
      setState(() => cancelling = true);
      widget.controller.cancelBlePairing();
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: connecting == null,
    child: AlertDialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 28),
      title: const Text('附近的蓝牙灯具'),
      content: SizedBox(
        width: 388,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (cancelling)
                const Text('正在取消配对请求…')
              else if (step == BlePairingStep.waiting)
                const Text('配对请求已送达。主灯三闪后，确认请求来自本机再操作。$_decisionHint')
              else if (step == BlePairingStep.approved)
                const Text('灯具已同意，正在建立加密连接。若系统弹窗请及时点「配对」。最多等待 30 秒，原配对窗口不会延长。')
              else if (connecting != null)
                const Text('正在连接并核对灯具身份…')
              else
                const Text(
                  '首次配对无需输入配对码。$blePairingWindowHint\n点选目标灯具发起请求，等待 App 提示后再操作 SW2。',
                ),
              const SizedBox(height: 14),
              if (scanning) ...[
                const LinearProgressIndicator(),
                const SizedBox(height: 10),
                const Text('正在扫描玄晖灯具…'),
              ] else if (devices.isEmpty && error == null)
                const Text('未发现灯具。请检查蓝牙权限、配对窗口和空闲连接数。'),
              for (final d in devices)
                if (connecting == null || connecting == d.id)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    enabled: connecting == null,
                    leading: const Icon(Icons.bluetooth_rounded),
                    title: Text(d.name),
                    subtitle: Text(
                      d.id,
                      style: _t.type(11, mono: true, color: _t.muted),
                    ),
                    trailing: connecting == d.id
                        ? const SizedBox.square(
                            dimension: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.chevron_right),
                    onTap: () => _connect(d),
                  ),
              if (error != null)
                Text(
                  error!,
                  style: _t.type(13, color: _t.tone(Tone.error).foreground),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed:
              connecting == null ||
                  (step == BlePairingStep.waiting && !cancelling)
              ? _cancel
              : null,
          child: const Text('取消'),
        ),
        TextButton(
          onPressed: scanning || connecting != null ? null : _scan,
          child: const Text('重新扫描'),
        ),
      ],
    ),
  );
}

class BleOverview extends StatelessWidget {
  const BleOverview(this.controller, {super.key});
  final LampController controller;
  @override
  Widget build(BuildContext context) {
    final c = controller;
    final s = c.bleStatus;
    return DeskCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Icon(
                Icons.bluetooth_rounded,
                size: 22,
                color: Color(0xff84b7ff),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  c.current?.name ?? '玄晖',
                  style: _t.type(16, weight: FontWeight.w600),
                ),
              ),
              DeskStatus(
                c.linkLabel,
                tone: c.connected ? Tone.success : Tone.warning,
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            c.current?.bleId ?? '',
            style: _t.type(12, color: _t.secondary, mono: true),
          ),
          const Divider(height: 26),
          if (c.connected) ...[
            Text(
              '${c.lamp?.on == true ? '开启' : '关闭'} · ${c.brightness}% · ${c.cct} K',
              style: _t.type(16),
            ),
            const SizedBox(height: 6),
            if (s != null)
              Text(
                '${s.dev ? '空载开发板' : '灯具'} · ota_${s.slot} · ${s.valid ? '已确认' : '未确认'}',
                style: _t.type(13, color: _t.secondary),
              ),
            if (c.bleVersion != null)
              Text(
                '固件 ${c.bleVersion}',
                style: _t.type(13, color: _t.secondary),
              ),
          ],
          const SizedBox(height: 8),
          Text(
            c.lightMessage,
            style: _t.type(
              13,
              color: c.error != null
                  ? _t.tone(Tone.error).foreground
                  : _t.secondary,
            ),
          ),
          const SizedBox(height: 12),
          Wrap(
            alignment: WrapAlignment.end,
            spacing: 8,
            runSpacing: 8,
            children: [
              if (!c.connected && !c.autoReconnectPaused)
                DeskButton(
                  '暂停自动重连',
                  height: 38,
                  onPressed: c.busy ? null : c.disconnectBle,
                ),
              DeskButton(
                c.connected ? '断开蓝牙' : '重新连接',
                primary: !c.connected,
                height: 38,
                onPressed: c.busy || c.reconnecting
                    ? null
                    : c.connected
                    ? c.disconnectBle
                    : c.reconnectBle,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class BleFirmwareCard extends StatefulWidget {
  const BleFirmwareCard(this.controller, {super.key});
  final LampController controller;
  @override
  State<BleFirmwareCard> createState() => _BleFirmwareCardState();
}

class _BleFirmwareCardState extends State<BleFirmwareCard> {
  BlePackage? file;
  bool choosing = false;
  String? error;
  Future<void> _choose() async {
    setState(() {
      choosing = true;
      error = null;
      file = null;
    });
    try {
      final c = widget.controller;
      final target = c.current;
      final item = await FilePicker.pickFile(
        type: FileType.any,
        dialogTitle: c.allowBleBin ? '选择 .xhota 或 .bin 固件' : '选择 .xhota 签名固件包',
      );
      if (!mounted || c.current != target || item == null) return;
      final path = item.path;
      if (path == null) throw const LampException('请先将文件保存到本机');
      final next = await BlePackage.read(File(path), allowBin: c.allowBleBin);
      if (!mounted || c.current != target) return;
      final current = widget.controller.bleStatus;
      if (current != null && next.dev != current.dev) {
        throw const LampException('请勿混用灯具与空载开发板固件');
      }
      if (current?.image == next.image) throw const LampException('设备已运行此镜像');
      file = next;
    } catch (e) {
      error = e is LampException ? e.message : '无法打开固件文件';
    } finally {
      if (mounted) setState(() => choosing = false);
    }
  }

  Future<void> _install() async {
    final c = widget.controller;
    final device = c.current;
    final package = file!;
    final yes = await showDialog<bool>(
      context: context,
      useRootNavigator: false,
      builder: (ctx) => AlertDialog(
        title: const Text('通过蓝牙升级？'),
        content: Text(
          '${device?.name} · ${package.version}\n\n'
          '${package.signed ? '' : '此 .bin 镜像未经签名，请确认来源可信。\n\n'}'
          '请断开其他蓝牙客户端，关闭配对窗口，关灯并保持供电。传输约需 3–5 分钟，请保持应用在前台，设备将自动重启。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('安装并重启'),
          ),
        ],
      ),
    );
    if (!mounted || yes != true || c.current != device || c.busy) return;
    try {
      if (Platform.isAndroid) {
        await desktopChannel.invokeMethod<void>('keepScreenOn', true);
      }
      if (!mounted || c.current != device) return;
      final ok = await c.installBle(package);
      if (ok && mounted) setState(() => file = null);
    } on PlatformException {
      if (mounted) setState(() => error = '无法启用升级期间的屏幕常亮');
    } finally {
      if (Platform.isAndroid) {
        await desktopChannel.invokeMethod<void>('keepScreenOn', false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    final status = c.bleStatus;
    final running = c.updatingBle;
    final fraction = c.updateFraction;
    final metrics = c.transferMetrics;
    return DeskCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('蓝牙固件升级', style: _t.type(16, weight: FontWeight.w600)),
          const SizedBox(height: 8),
          if (status != null)
            Text(
              '${c.bleVersion ?? (status.dev ? '空载开发板' : '玄晖灯具')}\n'
              'ota_${status.slot} · ${status.image.substring(0, 10)}',
              style: _t.type(12, color: _t.secondary, mono: true),
            ),
          const SizedBox(height: 8),
          if (!running) ...[
            Text(
              !c.connected
                  ? '请先连接蓝牙。'
                  : status == null
                  ? '未读取到蓝牙更新服务。请重连，旧版固件可通过局域网或 USB 更新。'
                  : c.lamp?.on == true
                  ? '请先关灯再升级。'
                  : c.allowBleBin
                  ? '开发者模式已开启。可选择 .xhota 签名包或来源可信的未签名 .bin 镜像。'
                  : '选择与板型匹配的 .xhota 签名文件。设备校验完整镜像后才会切换启动槽。',
              style: _t.type(13, color: _t.secondary),
            ),
            const SizedBox(height: 14),
            OutlinedButton.icon(
              icon: const Icon(Icons.file_open_outlined),
              label: Text(
                choosing
                    ? '正在校验…'
                    : c.allowBleBin
                    ? '选择固件文件'
                    : '选择签名固件包',
              ),
              onPressed: c.connected && status != null && !c.busy && !choosing
                  ? _choose
                  : null,
            ),
            if (file case final pkg?) ...[
              const SizedBox(height: 10),
              Text(pkg.name),
              Text(
                '${pkg.version} · ${(pkg.size / 1024).toStringAsFixed(1)} KiB',
              ),
              Text(
                '写入后分区剩余 ${(pkg.slotRemaining / 1024).toStringAsFixed(1)} KiB',
              ),
              Text(
                !pkg.signed && !c.allowBleBin
                    ? '开发者模式未开启，请重新选择签名包。'
                    : pkg.verificationLabel,
                style: _t.type(12, color: _t.secondary),
              ),
              const SizedBox(height: 12),
              FilledButton(
                onPressed:
                    !c.busy &&
                        c.connected &&
                        status != null &&
                        (pkg.signed || c.allowBleBin) &&
                        c.lamp?.on == false
                    ? _install
                    : null,
                child: const Text('开始升级'),
              ),
            ],
          ],
          if (fraction != null && (running || file == null)) ...[
            const SizedBox(height: 16),
            LinearProgressIndicator(value: fraction),
            const SizedBox(height: 8),
            Text(
              '${c.updateMessage ?? ''}  ${(fraction * 100).toStringAsFixed(1)}%',
            ),
            if (running && fraction < 0.96)
              TextButton(
                onPressed: c.cancelBleUpdate,
                child: const Text('取消传输'),
              ),
          ],
          if ((error ?? c.error) case final message?)
            Text(
              message,
              style: _t.type(13, color: _t.tone(Tone.error).foreground),
            ),
          if (metrics != null && metrics.samples > 0) ...[
            const Divider(height: 24),
            Text(
              '升级采样最低值 · ${metrics.samples} 次\n'
              '空闲堆 ${metrics.freeHeap} B\n最大连续块 ${metrics.largest} B'
              '${metrics.stackFree == null ? '' : '\n升级任务栈余量 ${metrics.stackFree} B'}',
              style: _t.type(12, color: _t.secondary),
            ),
          ],
        ],
      ),
    );
  }
}

class PairingCard extends StatefulWidget {
  const PairingCard(this.controller, {super.key});
  final LampController controller;
  @override
  State<PairingCard> createState() => _PairingCardState();
}

class _PairingCardState extends State<PairingCard> {
  Json? status;
  Timer? timer;
  int left = 0;
  bool loading = false;
  DateTime? expires;
  DesktopLamp? device;

  @override
  void initState() {
    super.initState();
    device = widget.controller.current;
  }

  @override
  void didUpdateWidget(PairingCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (device != widget.controller.current ||
        !widget.controller.adminAvailable) {
      device = widget.controller.current;
      status = null;
      left = 0;
      timer?.cancel();
    }
  }

  Future<void> _read([Json? action]) async {
    if (loading || widget.controller.busy) return;
    final target = device;
    setState(() {
      loading = true;
      status = null;
      left = 0;
      timer?.cancel();
    });
    final result = await widget.controller.pairing(action);
    if (!mounted) return;
    setState(() {
      loading = false;
      if (device != target || !widget.controller.adminAvailable) return;
      status = result;
      if (result?['securing'] == true) {
        timer = Timer(const Duration(seconds: 2), () {
          if (mounted && device == target) _read();
        });
        return;
      }
      final remaining = result?['remaining_s'];
      left = remaining is int && result?['pair_mode'] != false
          ? remaining.clamp(0, 180)
          : 0;
      if (left > 0) {
        expires = DateTime.now().add(Duration(seconds: left));
        timer = Timer.periodic(const Duration(seconds: 1), (t) {
          if (!mounted) {
            t.cancel();
            return;
          }
          setState(() {
            left = (expires!.difference(DateTime.now()).inMilliseconds / 1000)
                .ceil()
                .clamp(0, 180);
            if (left == 0) t.cancel();
          });
        });
      }
    });
  }

  Future<void> _clear() async {
    final target = device;
    final yes = await showDialog<bool>(
      context: context,
      useRootNavigator: false,
      builder: (ctx) => AlertDialog(
        title: const Text('解除全部蓝牙配对？'),
        content: const Text('将断开所有蓝牙连接。再次配对前，请在各客户端的系统设置中忽略旧设备。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('解除全部'),
          ),
        ],
      ),
    );
    if (mounted && target == device && yes == true) {
      await _read({'clear': true, 'confirm': true});
    }
  }

  @override
  void dispose() {
    timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    final blocked = loading || c.busy || !c.adminAvailable;
    return DeskCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  '蓝牙配对',
                  style: _t.type(16, weight: FontWeight.w600),
                ),
              ),
              TextButton(
                onPressed: blocked ? null : () => _read(),
                child: Text(status == null ? '查看状态' : '刷新'),
              ),
            ],
          ),
          if (status != null)
            Text(
              '${status!['name']} · ${status!['connections']}/2 已连接 · ${status!['bonds']}/5 已绑定',
            ),
          if (status?['securing'] == true)
            const Caption('已同意，正在完成加密绑定。请在原时限内完成系统配对，最多 30 秒。')
          else if (status?['local_bond_clear'] == true &&
              (status?['bonds'] == 5 || status?['incomplete_bonds'] == true))
            Caption(
              '${status?['incomplete_bonds'] == true ? '蓝牙绑定记录不完整。' : '已绑定 5 台设备。'}'
              '若无法从局域网解除全部配对，可在配对窗口内将 SW2 向远离 Type-C 口的一侧拨住 6 秒，松开半秒，10 秒内再向同侧拨住 2 秒。将清除所有蓝牙绑定，保留其他设置。',
            )
          else if (status?['bonds'] == 5)
            const Caption(
              '已绑定 5 台设备。添加新设备前，请通过局域网登录并选择「解除全部配对」，再到各客户端的系统蓝牙设置中忽略旧设备。',
            )
          else if (status != null && status?['physical_pairing'] != true)
            const Caption('旧版固件请按原设备说明在灯具控制台开启配对。')
          else ...[
            if (status?['pairing_slot'] == true)
              const Caption('配对期间为新设备临时预留一个名额。已有两台连接时，开启窗口会断开较早连接的一台。退出后恢复双连接。')
            else if (status?['connections'] == 2 && status?['pending'] != true)
              const Caption('已有两台设备连接，请先断开其中一台。'),
            const Caption(blePairingWindowHint),
            const Caption('在新客户端点选灯具。主灯三闪后，确认请求来自该设备再操作。$_decisionHint'),
          ],
          if (left > 0)
            Text(
              "${status?['pending'] == true ? '等待灯具确认' : '配对窗口已开启'} · 剩余 $left 秒",
              style: _t.type(14, color: _t.accent),
            )
          else if (status != null && status?['securing'] != true)
            const Caption('配对窗口已关闭'),
          const SizedBox(height: 6),
          Wrap(
            spacing: 10,
            runSpacing: 6,
            children: [
              if (left > 0 || status?['securing'] == true)
                DeskButton(
                  '停止配对',
                  height: 38,
                  onPressed: blocked ? null : () => _read({'pair': false}),
                ),
              if (!c.usingBle &&
                  status?['securing'] != true &&
                  ((status?['bonds'] ?? 0) > 0 ||
                      status?['incomplete_bonds'] == true))
                DeskButton(
                  '解除全部配对',
                  height: 38,
                  danger: true,
                  quiet: true,
                  onPressed: blocked ? null : _clear,
                ),
            ],
          ),
          if (c.error != null)
            Text(
              c.error!,
              style: _t.type(12, color: _t.tone(Tone.error).foreground),
            ),
        ],
      ),
    );
  }
}
