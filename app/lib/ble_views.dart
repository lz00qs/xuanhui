import 'dart:async';

// Keep compatibility with Flutter releases bundling Material.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import 'ble_link.dart';
import 'design.dart';
import 'lamp_connection.dart';
import 'lamp_controller.dart';
import 'quick_pairing.dart';

const _t = DeskTokens();

const blePairingWindowHint = '上电后先等 3 秒，再按住 SW1 3–5 秒后松开，开启 3 分钟配对窗口。';
const _decisionHint = '按下 SW2 中键同意，向 Type-C 口方向拨动可拒绝。未操作会自动超时。';

Future<bool> showBlePicker(
  BuildContext context,
  LampController controller, {
  DesktopLamp? pairWith,
}) async {
  Future<bool> pick() async =>
      await showDialog<bool>(
        context: context,
        useRootNavigator: false,
        builder: (_) => _BlePicker(controller, pairWith: pairWith),
        barrierDismissible: false,
      ) ??
      false;
  return pairWith != null && pairWith.isBle
      ? controller.withBleRepair(pairWith, pick)
      : pick();
}

class _BlePicker extends StatefulWidget {
  const _BlePicker(this.controller, {this.pairWith});
  final LampController controller;
  final DesktopLamp? pairWith;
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
      final nearby = await widget.controller.scanBle();
      if (!mounted || cancelling || ModalRoute.of(context)?.isCurrent != true) {
        return;
      }
      final target = widget.pairWith;
      if (target == null) {
        devices = nearby;
      } else if (target.isBle) {
        // The OS may assign a different peripheral identifier after Forget.
        // Ask the user to select it, and verify the saved MAC after pairing.
        final known = nearby.where((peer) => peer.id == target.bleId).toList();
        devices = known.isNotEmpty || target.deviceId == null ? known : nearby;
      } else {
        // The lamp reports its current advertised name over LAN. Use this
        // only to narrow the scan, never as proof of device identity.
        final name = target.pairingStatus?['name']
            ?.toString()
            .trim()
            .toLowerCase();
        if (!widget.controller.canPairOtherRoute(target)) {
          error = '当前连接已变化，请返回灯具设置重试。';
        } else if (name == null || name.isEmpty) {
          error = '未能读取蓝牙广播名，请刷新配对状态。';
        } else {
          devices = nearby
              .where((p) => p.name.trim().toLowerCase() == name)
              .toList();
          if (devices.length > 1) {
            devices = [];
            error = '附近有多盏同名蓝牙灯具。请只保留目标灯具广播，再重新扫描。';
          }
        }
      }
    } catch (e) {
      error = lampError(e);
    }
    if (!mounted) return;
    setState(() => scanning = false);
    if (widget.pairWith?.isBle == false && devices.length == 1) {
      await _connect(devices.single);
    }
  }

  Future<void> _connect(BlePeer peer) async {
    if (connecting != null || scanning) return;
    setState(() {
      connecting = peer.id;
      error = null;
    });
    final ok = await widget.controller.addBle(
      peer,
      pairWith: widget.pairWith,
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
      cancelling = true;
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
      title: Text(
        widget.pairWith?.isBle == true
            ? '重新配对蓝牙'
            : widget.pairWith == null
            ? '附近的蓝牙灯具'
            : '本机蓝牙配对',
      ),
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
              else if (widget.pairWith case final target? when target.isBle)
                Text(
                  '请在系统蓝牙设置中忽略「${target.name}」的旧配对。$blePairingWindowHint\n选择这盏灯，主灯三闪后按 SW2 中键确认。'
                  '${target.macAddress == null ? "" : "\n灯具 MAC  ${target.macAddress}"}',
                )
              else if (widget.pairWith case final target?)
                Text('正在查找「${target.name}」· ${target.macAddress}。请只在这盏灯上确认配对。')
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
          BleConnectionActions(c, height: 38),
        ],
      ),
    );
  }
}

class BleConnectionActions extends StatelessWidget {
  const BleConnectionActions(this.controller, {super.key, this.height = 30});
  final LampController controller;
  final double height;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    return Wrap(
      alignment: WrapAlignment.end,
      spacing: 8,
      runSpacing: 8,
      children: [
        if (!c.connected &&
            !c.autoReconnectPaused &&
            c.current?.bleBondLost != true)
          DeskButton(
            '暂停自动重连',
            height: height,
            onPressed: c.busy ? null : c.disconnectBle,
          ),
        DeskButton(
          c.connected
              ? '断开蓝牙'
              : c.current?.bleBondLost == true
              ? '重新验证'
              : '重新连接',
          primary: !c.connected && c.current?.bleBondLost != true,
          height: height,
          onPressed: c.busy || c.reconnecting
              ? null
              : c.connected
              ? c.disconnectBle
              : c.reconnectBle,
        ),
        if (!c.connected)
          DeskButton(
            '重新配对',
            primary: c.current?.bleBondLost == true,
            height: height,
            onPressed: c.busy || c.reconnecting
                ? null
                : () => showBlePicker(context, c, pairWith: c.current!),
          ),
      ],
    );
  }
}

class _ClientNoteDialog extends StatefulWidget {
  const _ClientNoteDialog(this.client, this.save);
  final PairedClient client;
  final Future<String?> Function(String) save;

  @override
  State<_ClientNoteDialog> createState() => _ClientNoteDialogState();
}

class _ClientNoteDialogState extends State<_ClientNoteDialog> {
  late String note = widget.client.note;
  bool saving = false;
  String? error;

  bool get canSave =>
      !saving &&
      note.trim() != widget.client.note &&
      clientNoteError(note) == null;

  Future<void> _save() async {
    if (!canSave) return;
    setState(() => saving = true);
    final message = await widget.save(note.trim());
    if (!mounted) return;
    if (message == null) {
      Navigator.of(context).pop();
    } else {
      setState(() {
        saving = false;
        error = message;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final client = widget.client;
    final message = clientNoteError(note) ?? error;
    return AlertDialog(
      title: const Text('编辑设备备注'),
      scrollable: true,
      content: SizedBox(
        width: 340,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(client.name.isEmpty ? '未知设备' : client.name),
            Caption('${client.address} · ${client.addressType}'),
            const SizedBox(height: 16),
            TextFormField(
              initialValue: widget.client.note,
              autofocus: true,
              enabled: !saving,
              decoration: InputDecoration(
                hintText: '例如，书房电脑',
                errorMaxLines: 3,
                errorText: message,
              ),
              onChanged: (value) => setState(() {
                note = value;
                error = null;
              }),
              onFieldSubmitted: (_) => _save(),
            ),
            if (message == null) ...[
              const SizedBox(height: 6),
              const Caption('备注保存在灯具上。留空保存可恢复显示系统名称。'),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: saving ? null : () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        DeskButton(
          saving ? '保存中…' : '保存备注',
          primary: true,
          onPressed: canSave ? _save : null,
        ),
      ],
    );
  }
}

class PairingCard extends StatefulWidget {
  const PairingCard(this.controller, {super.key, this.connection});
  // Desktop places the connection switch and client list on a dedicated page.
  final Widget? connection;
  final LampController controller;
  @override
  State<PairingCard> createState() => _PairingCardState();
}

class _PairingCardState extends State<PairingCard> {
  // Show only a freshly loaded list. A note dialog can refresh the current
  // lamp after the original connection's PairingCard has been disposed.
  bool _loaded = false;
  Json? get status => _loaded ? device?.pairingStatus : null;
  Timer? timer;
  int left = 0;
  bool loading = false;
  DateTime? expires;
  DesktopLamp? device;
  bool initialRead = true;
  bool get desktop => widget.connection != null;

  @override
  void initState() {
    super.initState();
    device = widget.controller.current;
    _scheduleInitialRead();
  }

  void _scheduleInitialRead() {
    if (!desktop ||
        !initialRead ||
        widget.controller.busy ||
        !widget.controller.adminAvailable) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && initialRead && !widget.controller.busy) _read();
    });
  }

  @override
  void didUpdateWidget(PairingCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (device != widget.controller.current ||
        !widget.controller.adminAvailable) {
      device = widget.controller.current;
      _loaded = false;
      initialRead = true;
      left = 0;
      timer?.cancel();
    }
    _scheduleInitialRead();
  }

  Future<bool> _read([Json? action, bool turnOff = false]) async {
    final c = widget.controller;
    if (loading || c.busy || !c.adminAvailable || device != c.current) {
      return false;
    }
    final target = device;
    setState(() {
      initialRead = false;
      loading = true;
      timer?.cancel();
    });
    final result = await c.pairing(action, turnOff);
    if (!mounted) return false;
    setState(() {
      loading = false;
      if (device != target || !c.adminAvailable) return;
      _loaded = result != null;
      final remaining = result?['remaining_s'];
      left = remaining is int && result?['pair_mode'] != false
          ? remaining.clamp(0, 180)
          : 0;
      final securing = result?['securing'] == true;
      if (!securing &&
          left == 0 &&
          !(desktop && result?['pair_mode'] == true)) {
        return;
      }
      expires = DateTime.now().add(Duration(seconds: left));
      timer = Timer.periodic(const Duration(seconds: 1), (t) {
        if (!mounted || device != target || !c.adminAvailable) {
          t.cancel();
          return;
        }
        if (left > 0) {
          setState(() {
            left = (expires!.difference(DateTime.now()).inMilliseconds / 1000)
                .ceil()
                .clamp(0, 180);
          });
        }
        // The lamp can accept, reject or close the window with its buttons.
        if (securing || desktop) {
          if (t.tick.isEven || (!securing && left == 0)) _read();
        } else if (left == 0) {
          t.cancel();
        }
      });
    });
    return result != null && target == device && c.adminAvailable;
  }

  Future<bool> _start() async {
    final target = device;
    final turnOff = target?.light?.on == true;
    final twoConnections = status?['connections'] == 2;
    if (turnOff || twoConnections) {
      final yes = await showDialog<bool>(
        context: context,
        useRootNavigator: false,
        builder: (ctx) => AlertDialog(
          title: Text(turnOff ? '关灯并启动配对？' : '启动蓝牙配对？'),
          content: Text(
            [
              if (turnOff) '灯具将关闭照明并显示配对提示。配对结束后保持关灯。',
              if (twoConnections) '为给新设备预留连接，较早连接的设备将暂时断开，已有绑定会保留。',
            ].join('\n'),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('取消'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(turnOff ? '关灯并启动配对' : '继续配对'),
            ),
          ],
        ),
      );
      if (!mounted || target != device || yes != true) return false;
    }
    return _read({'pair': true}, turnOff);
  }

  Future<void> _pairThisComputer() async {
    final c = widget.controller;
    final target = device!;
    if (target.isBle || !c.canPairOtherRoute(target)) return;
    final openedHere = status?['pair_mode'] != true;
    if (openedHere && !await _start()) return;
    if (!mounted || target != c.current) return;
    // Avoid competing with the picker for the controller's management lock.
    timer?.cancel();
    try {
      await showBlePicker(context, c, pairWith: target);
    } finally {
      if (c.current == target && c.adminAvailable && !c.busy) {
        // An accepted request normally closes the window on the lamp.
        // On cancellation, only close an idle window started by this action.
        final Json? info;
        if (mounted && device == target) {
          info = await _read() ? status : null;
        } else {
          info = await c.pairing();
        }
        final close =
            openedHere &&
            info?['pair_mode'] == true &&
            info?['pending'] != true &&
            info?['securing'] != true &&
            info?['pair_ap'] != true;
        if (close && c.current == target) {
          if (mounted && target == device) {
            await _read({'pair': false});
          } else {
            await c.pairing({'pair': false});
          }
        }
      }
    }
  }

  Future<void> _editNote(PairedClient client) async {
    final c = widget.controller;
    final original = device!;
    final lampId = original.deviceId;
    await showDialog<void>(
      context: context,
      useRootNavigator: false,
      barrierDismissible: false,
      builder: (dialog) => _ClientNoteDialog(client, (note) async {
        final target = c.current;
        if (target == null ||
            (lampId == null ? target != original : target.deviceId != lampId)) {
          return '已切换灯具，请重新选择设备';
        }
        if (c.busy || !c.adminAvailable) return '请等待设备连接并登录后再次保存。';
        // The dialog outlives the old route's PairingCard. Check the live
        // lamp identity and the client's full typed address before writing.
        if (lampId != null &&
            parseDeviceId(target.status['device_id']) != lampId) {
          return '未能核对灯具身份，请重新连接。';
        }
        final info = await c.pairing();
        if (!dialog.mounted || target != c.current || !c.adminAvailable) {
          return '设备连接已变化，请稍后再次保存。';
        }
        if (info == null) return c.error ?? '无法读取配对列表，请重试。';
        if (!c.hasCompleteBondList(info) || info['pair_mode'] == true) {
          return '配对状态尚未稳定，请稍后再次保存。';
        }
        if (target.pairedClients[client.id] == null) {
          return '这台设备已不在配对列表中。';
        }
        final change = {'id': client.id, 'note': note};
        return await c.pairing(change) != null ? null : c.error ?? '请刷新列表后重试。';
      }),
    );
  }

  Widget _bluetoothPage(bool blocked) {
    final info = status;
    final securing = info?['securing'] == true;
    final active = info?['pair_mode'] == true || securing;
    final remote = info?['remote_pairing'] == true;
    final damaged = info?['incomplete_bonds'] == true;
    final full = info?['bonds'] == 5;
    final ready = info != null && info['available'] != false;
    final canDelete =
        !widget.controller.usingBle && device?.status['lan_enabled'] != false;
    final clients = device!.pairedClients;
    final broadcast = device!.pairingStatus?['name'] ?? info?['name'];
    final c = widget.controller;
    final localSetup = !device!.isBle && c.canPairOtherRoute(device!);
    final saved = c.savedBleFor(device!);
    final lost = saved?.bleBondLost == true;
    final quickReady =
        ready &&
        (remote || active) &&
        !securing &&
        info['pending'] != true &&
        !full &&
        !damaged &&
        broadcast is String &&
        broadcast.trim().isNotEmpty;
    final bonds = info?['bonds'] is int ? info!['bonds'] as int : 0;
    final lockDelete = blocked || !ready || active;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DeskCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              widget.connection!,
              if (device!.status['ble_enabled'] is bool)
                const Divider(height: 24),
              if (device!.isBle && c.connected) ...[
                const DeskStatus('本机已配对', tone: Tone.success),
                const Divider(height: 24),
              ] else if (localSetup) ...[
                QuickPairRow(
                  c,
                  repair: lost,
                  hint: lost
                      ? '请先在系统蓝牙设置中忽略这盏灯的旧配对，再按提示重新配对。'
                      : active
                      ? '在本机连接「${broadcast ?? device!.name}」，请在目标灯具上按 SW2 确认。'
                      : '自动开启配对窗口并查找这盏灯。主灯三闪后，按 SW2 中键确认。',
                  onPair: blocked || !quickReady ? null : _pairThisComputer,
                ),
                const Divider(height: 24),
              ] else if (saved != null && c.connected && !device!.demo) ...[
                if (c.confirmsLocalBond(saved, info)) ...[
                  const DeskStatus('本机已配对', tone: Tone.success),
                  if (saved.paused)
                    Row(
                      children: [
                        const Expanded(child: Caption('本机已暂停这盏灯的蓝牙自动重连。')),
                        const SizedBox(width: 8),
                        DeskButton(
                          '恢复自动重连',
                          onPressed: blocked
                              ? null
                              : () => c.resumeSavedBle(device!),
                        ),
                      ],
                    ),
                ] else
                  Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const DeskStatus('配对状态待确认', tone: Tone.warning),
                            if (c.preferences.mode == LinkMode.lan)
                              const Caption('请在本机设置中切换至自动模式后验证蓝牙。')
                            else if (saved.blePeerId == null)
                              const Caption('通过已有蓝牙连接验证本机身份，无需开启配对窗口。'),
                          ],
                        ),
                      ),
                      DeskButton(
                        '重新验证',
                        onPressed:
                            blocked ||
                                !ready ||
                                active ||
                                damaged ||
                                c.preferences.mode == LinkMode.lan
                            ? null
                            : () async {
                                final target = device!;
                                if (await c.verifySavedBle(target) &&
                                    mounted &&
                                    target == device) {
                                  await _read();
                                }
                              },
                      ),
                    ],
                  ),
                const Divider(height: 24),
              ],
              Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 8,
                runSpacing: 6,
                children: [
                  Text('蓝牙配对', style: _t.type(15, weight: FontWeight.w700)),
                  if (active)
                    DeskButton(
                      '停止配对',
                      onPressed: blocked ? null : () => _read({'pair': false}),
                    )
                  else if (remote)
                    DeskButton(
                      '启动配对',
                      primary: !localSetup,
                      icon: const Icon(
                        Icons.bluetooth_searching_rounded,
                        size: 16,
                      ),
                      onPressed: blocked || !ready || full || damaged
                          ? null
                          : _start,
                    ),
                ],
              ),
              const SizedBox(height: 6),
              if (info == null)
                Caption(
                  loading || initialRead ? '正在读取蓝牙状态…' : '未获取到蓝牙状态，请刷新重试。',
                )
              else if (securing)
                const DeskStatus('已同意，正在完成加密绑定，最多 30 秒', tone: Tone.info)
              else if (active) ...[
                Text(
                  "${info['pending'] == true ? '等待灯具确认' : '配对窗口已开启'} · 剩余 $left 秒",
                  style: _t.type(13, color: _t.accent),
                ),
                Caption(
                  '在新设备上选择「${broadcast ?? device!.name}」。主灯三闪后，请核对请求。$_decisionHint',
                ),
              ] else if (!ready)
                const Caption('灯具蓝牙服务尚未就绪，请稍后刷新。')
              else if (damaged)
                const Caption('蓝牙绑定记录不完整，请检查已配对设备后再启动配对。')
              else if (full)
                Caption(
                  info['devices'] is List
                      ? '已绑定 5 台设备。请先删除一台，再启动配对。'
                      : '已绑定 5 台设备。请先解除配对，再添加新设备。',
                )
              else if (remote) ...[
                Caption(
                  '启动后，请在 3 分钟内用其他手机或电脑连接「${broadcast ?? device!.name}」。主灯三闪后，按 SW2 中键确认。',
                ),
                if (info['connections'] == 2)
                  const Caption('启动时会暂时断开较早连接的一台设备，为新设备预留名额。'),
              ] else ...[
                if (info['physical_pairing'] == true)
                  const Caption(blePairingWindowHint),
                const Caption('更新灯具固件后，可在此启动配对和逐台删除设备。'),
              ],
            ],
          ),
        ),
        const SizedBox(height: 12),
        DeskCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 8,
                runSpacing: 6,
                children: [
                  Wrap(
                    spacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        '已配对设备',
                        style: _t.type(15, weight: FontWeight.w700),
                      ),
                      if (info != null)
                        Text(
                          '$bonds / 5',
                          style: _t.type(12, color: _t.secondary),
                        ),
                    ],
                  ),
                  DeskButton(
                    '刷新',
                    quiet: true,
                    accent: true,
                    icon: const Icon(Icons.refresh_rounded, size: 16),
                    onPressed: blocked ? null : () => _read(),
                  ),
                ],
              ),
              if (info != null) ...[
                if (info['devices'] is! List)
                  Caption("当前固件仅提供设备数量，已连接 ${info['connections'] ?? 0} 台。")
                else if (clients.isEmpty)
                  Caption(
                    !ready || damaged || bonds != 0
                        ? '未能读取设备列表，请稍后刷新。'
                        : '暂无已配对设备。',
                  ),
                if (clients.isNotEmpty && info['peer_labels'] != true)
                  const Caption('更新灯具固件后可显示设备名称和编辑备注。'),
                for (final client in clients.values) ...[
                  const Divider(height: 22),
                  _clientRow(
                    client,
                    canDelete: canDelete,
                    canEdit: info['peer_labels'] == true,
                    locked: lockDelete,
                  ),
                ],
                if (!canDelete && (bonds > 0 || damaged))
                  const Caption('请通过已启用的局域网登录后删除设备。')
                else if (canDelete && (bonds > 0 || damaged)) ...[
                  const Divider(height: 18),
                  Align(
                    alignment: Alignment.centerRight,
                    child: DeskButton(
                      '解除全部配对',
                      danger: true,
                      quiet: true,
                      onPressed: lockDelete ? null : () => _clear(),
                    ),
                  ),
                ],
              ],
            ],
          ),
        ),
      ],
    );
  }

  Widget _clientRow(
    PairedClient client, {
    required bool canDelete,
    required bool canEdit,
    required bool locked,
  }) {
    final name = client.labelsError ? '名称读取失败，请刷新' : client.displayName;
    final online = client.connected;
    final actions = Wrap(
      spacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (canEdit)
          DeskButton(
            '备注',
            quiet: true,
            accent: true,
            onPressed: locked || client.labelsError
                ? null
                : () => _editNote(client),
          ),
        if (canDelete)
          DeskButton(
            '删除设备',
            quiet: true,
            danger: true,
            onPressed: locked ? null : () => _clear(client),
          ),
      ],
    );
    final details = Row(
      children: [
        Icon(
          Icons.bluetooth_rounded,
          size: 19,
          color: online ? _t.accent : _t.muted,
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Flexible(
                    child: Tooltip(
                      message: client.note.isNotEmpty && client.name.isNotEmpty
                          ? '$name\n系统名称  ${client.name}'
                          : name,
                      child: Text(
                        name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: _t.type(13, weight: FontWeight.w600),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  DeskStatus(
                    online ? '已连接' : '未连接',
                    tone: online ? Tone.success : Tone.neutral,
                  ),
                ],
              ),
              const SizedBox(height: 3),
              Wrap(
                spacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    client.address,
                    style: _t.type(11, mono: true, color: _t.muted),
                  ),
                  Caption(client.addressType),
                ],
              ),
            ],
          ),
        ),
      ],
    );
    return LayoutBuilder(
      key: ValueKey(client.id),
      builder: (context, constraints) {
        if (constraints.maxWidth <
            400 * MediaQuery.textScalerOf(context).scale(1)) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [details, actions],
          );
        }
        return Row(
          children: [
            Expanded(child: details),
            const SizedBox(width: 12),
            actions,
          ],
        );
      },
    );
  }

  Future<void> _clear([PairedClient? client]) async {
    final id = client?.id;
    final target = device;
    final yes = await showDialog<bool>(
      context: context,
      useRootNavigator: false,
      builder: (ctx) => AlertDialog(
        title: Text(id == null ? '解除全部蓝牙配对？' : '删除已配对设备？'),
        content: Text(
          id == null
              ? '将断开所有蓝牙连接。再次配对前，请在各客户端的系统设置中忽略旧设备。'
              : '将解除「${client!.displayName}」${client.address}（${client.addressType}）与灯具的配对，删除名称和备注，并断开连接。再次配对前，请在该设备的系统蓝牙设置中忽略这盏灯。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(id == null ? '解除全部' : '确认删除'),
          ),
        ],
      ),
    );
    if (mounted && target == device && yes == true) {
      await _read({
        if (id == null) 'clear': true else 'remove': id,
        'confirm': true,
      });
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
    if (desktop) return _bluetoothPage(blocked);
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
              '${device?.pairingStatus?['name'] ?? status!['name']} · ${status!['connections']}/2 已连接 · ${status!['bonds']}/5 已绑定',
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
