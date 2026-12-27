part of 'management_sections.dart';

// Management status describes the same lamp on both routes. A bonded lamp
// with just the BLE update service still exposes its running slot and image.
class _FirmwareTarget {
  _FirmwareTarget(LampController c) : device = c.current! {
    final ota = device.isBle ? c.bleStatus : null;
    status = {
      ...device.status,
      if (ota != null) ...{
        'signed_ota': true,
        'dev_board': ota.dev,
        'app_test': ota.appTest,
        'developer': c.allowBleBin,
        'image': ota.image,
        'version': c.bleVersion ?? device.status['version'],
        'slot': 'ota_${ota.slot}',
        'target': device.status['target'] ?? 'ota_${1 - ota.slot}',
        'capacity': device.status['capacity'] ?? BlePackage.slotCapacity,
      },
    };
    unavailable = switch (device) {
      _ when !c.connected => '请先连接灯具。',
      _ when device.isBle && ota == null =>
        '未读取到蓝牙更新服务。请重连，旧版固件可通过局域网或 USB 更新。',
      _ when !device.isBle && !c.adminAvailable => '请先登录设备。',
      _ when status['valid'] == false || ota?.valid == false => '请等待设备完成启动验证。',
      _ when capacity <= 0 => '未读取到目标分区容量，请重新连接灯具。',
      _ => null,
    };
  }

  final DesktopLamp device;
  late final Json status;
  late final String? unavailable;
  int get capacity => status['capacity'] as int? ?? 0;
  String get route => device.isBle ? 'BLE' : 'LAN';
  String get identity =>
      '${device.name} · ${device.macAddress ?? device.address}';
  bool get modern => status['signed_ota'] == true;
  bool get developer => modern && status['developer'] == true;
  bool get pairing => status['pair_mode'] == true || status['pair_ap'] == true;

  String? check(FirmwareImage? file) {
    if (file == null || unavailable != null) return null;
    try {
      file.checkCompatibility(status);
      if (file.size > capacity) return '固件镜像超过目标分区容量';
      if (status['image'] == file.image) return '设备已运行此镜像';
    } on LampException catch (e) {
      return e.message;
    }
    return null;
  }
}

class FirmwarePage extends StatefulWidget {
  const FirmwarePage(this.controller, {super.key, this.connect});
  final LampController controller;
  final VoidCallback? connect;
  @override
  State<FirmwarePage> createState() => _FirmwarePageState();
}

class _FirmwarePageState extends State<FirmwarePage> {
  late DesktopLamp _source;
  FirmwareImage? _file;
  String? _fileError;
  String? _notice;
  bool _confirming = false;
  int _revision = 0;

  @override
  void initState() {
    super.initState();
    _source = widget.controller.current!;
  }

  @override
  void didUpdateWidget(FirmwarePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    final next = widget.controller.current!;
    if (next == _source) return;
    // A signature can be checked again on the other route. A developer
    // image and a previous install confirmation must never follow it.
    if (!_sameLamp(_source, next) || _file?.package?.signed != true) {
      _file = null;
    }
    _fileError = null;
    _notice = null;
    _source = next;
    _revision++;
  }

  void _select(FirmwareImage? file, [String? error]) {
    setState(() {
      _file = file;
      _fileError = error;
      _notice = null;
    });
  }

  Future<void> _install(FirmwareImage file) async {
    final c = widget.controller;
    final initial = c.current;
    if (initial == null || _confirming || c.busy) return;
    setState(() {
      _confirming = true;
      _notice = null;
    });
    var keepAwake = false;
    try {
      // Prefer a verified LAN route before asking for confirmation.
      // Never change routes mid-upload or replay a previous confirmation.
      await c.prepareFirmwareRoute();
      final device = c.current;
      if (!mounted ||
          device == null ||
          !_sameLamp(initial, device) ||
          (initial != device && file.package?.signed != true)) {
        return;
      }
      final target = _FirmwareTarget(c);
      final turnOff = c.lamp?.on != false;
      if (device != _source) await WidgetsBinding.instance.endOfFrame;
      if (!mounted || c.current != device) return;
      final revision = _revision;
      final connection = c.connectionRevision;
      bool ready() {
        if (!mounted ||
            c.busy ||
            c.current != device ||
            connection != c.connectionRevision ||
            revision != _revision ||
            _file != file ||
            (!turnOff && c.lamp?.on != false)) {
          return false;
        }
        final current = _FirmwareTarget(c);
        return current.unavailable == null &&
            !current.pairing &&
            current.check(file) == null &&
            current.status['image'] == target.status['image'] &&
            current.status['slot'] == target.status['slot'];
      }

      if (!ready()) return;
      final confirmed = await confirmDeviceAction(
        context,
        title: '确认安装固件？',
        detail: [
          target.identity,
          '${file.name} · ${file.version} · ${target.route}',
          if (file.version.endsWith('-app-test-r'))
            '这是回滚测试包。写入后会故意触发启动失败，预期自动恢复当前固件。',
          if (file.package?.signed == false) '此 .bin 镜像未经签名，请确认文件来源可信。',
          if (device.isBle)
            '请断开其他蓝牙客户端，并保持应用在前台。'
          else if (isMobileLayout(context))
            '请保持应用在前台，并保持局域网连接。',
          '${turnOff ? "确认后将自动关灯。" : ""}更新期间请保持供电，灯具重启后保持关灯。',
        ].join('\n\n'),
        action: turnOff ? '关灯并安装' : '安装并重启',
      );
      if (!confirmed || !mounted) return;
      // The install button is at the bottom, while transfer progress, BLE
      // cancellation and boot verification are beside the target at the top.
      if (isMobileLayout(context)) {
        unawaited(
          Scrollable.ensureVisible(
            context,
            duration: MediaQuery.disableAnimationsOf(context)
                ? Duration.zero
                : const Duration(milliseconds: 220),
            curve: Curves.easeOut,
          ),
        );
      }
      if ((Platform.isAndroid || Platform.isIOS) && !device.demo) {
        await desktopChannel.invokeMethod<void>('keepScreenOn', true);
        keepAwake = true;
      }
      if (!ready()) {
        if (mounted) {
          setState(() => _notice = '连接或灯具状态已变化，未开始安装。请核对后重新确认。');
        }
        return;
      }
      final ok = device.isBle
          ? await c.installBle(file.package!, turnOff: turnOff)
          : await c.install(file);
      if (mounted && ok && _file == file) _select(null);
    } on PlatformException {
      if (mounted) setState(() => _notice = '无法启用升级期间的屏幕常亮');
    } finally {
      if (mounted) setState(() => _confirming = false);
      if (keepAwake) {
        try {
          await desktopChannel.invokeMethod<void>('keepScreenOn', false);
        } on PlatformException {
          // The activity may already be gone. Keep the installation result.
        }
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    const t = DeskTokens();
    final c = widget.controller;
    final target = _FirmwareTarget(c);
    final device = target.device;
    final status = target.status;
    final file = _file;
    final run = c.firmwareRun;
    final showRun =
        run != null &&
        _sameLamp(run.device, device) &&
        (file == null || file.image == run.firmware.image);
    final updating =
        showRun &&
        (run.stage == UpdateStage.uploading ||
            run.stage == UpdateStage.installing ||
            run.stage == UpdateStage.reconnecting);
    // After reboot the new image is already running while BLE restores the
    // light state. Reapplying the pre-install check here reports a false error.
    final installing =
        updating ||
        (_confirming && showRun && run.stage == UpdateStage.success);
    final error = _fileError ?? (installing ? null : target.check(file));
    final busy =
        updating || c.busy || _confirming || target.unavailable != null;
    final metrics = device.isBle ? c.transferMetrics : null;
    final image = status['image']?.toString();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Notice(
          '当前升级目标 · ${target.identity}',
          '通过 ${target.route} 更新。安装时会自动关灯，重启后保持关灯。',
        ),
        if (showRun) ...[const SizedBox(height: 12), _progress(run)],
        if (_notice != null) ...[
          const SizedBox(height: 12),
          Notice('请重新确认', _notice!, tone: Tone.warning),
        ],
        if (!updating && target.unavailable != null) ...[
          const SizedBox(height: 12),
          if (!device.demo &&
              widget.connect != null &&
              (!c.connected || (!device.isBle && !c.adminAvailable)))
            DeviceLoginCard(c, device, connect: widget.connect!)
          else
            Notice('暂时无法更新', target.unavailable!, tone: Tone.warning),
        ],
        const SizedBox(height: 12),
        SectionPair(
          DeskCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('分区信息与固件选择', style: t.type(15, weight: FontWeight.w500)),
                const SizedBox(height: 8),
                readout([
                  ('当前运行版本', '${status['version'] ?? '—'}'),
                  (
                    '当前分区 / 目标分区',
                    '${status['slot'] ?? '—'} → ${status['target'] ?? '—'}',
                  ),
                  (
                    '单槽分区容量上限',
                    target.capacity > 0
                        ? '${target.capacity ~/ 1024} KiB'
                        : '—',
                  ),
                  if (image != null && image.length >= 10)
                    ('当前镜像标识', image.substring(0, 10)),
                ]),
                const SizedBox(height: 10),
                FirmwareFilePicker(
                  key: ValueKey(device.address),
                  status: status,
                  file: file,
                  enabled: !busy,
                  onSelected: _select,
                  onError: (message) => _select(null, message),
                ),
                if (error != null) ...[
                  const SizedBox(height: 8),
                  Notice('固件校验失败', error, tone: Tone.error),
                ],
              ],
            ),
          ),
          DeskCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('客户端本地镜像校验', style: t.type(15, weight: FontWeight.w500)),
                const SizedBox(height: 8),
                if (file != null &&
                    error == null &&
                    target.unavailable == null) ...[
                  for (final text in [
                    'ESP32-C3 应用镜像头 · 通过',
                    '应用描述符 xuanhui-hub · 通过',
                    '目标版本 ${file.version} · 通过',
                    '写入后分区剩余 ${((target.capacity - file.size) / 1024).toStringAsFixed(1)} KiB',
                    if (file.package?.signed == true)
                      file.package!.verificationLabel,
                  ])
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 3),
                      child: Row(
                        children: [
                          const Glyph('dot_green', themed: true),
                          const SizedBox(width: 8),
                          Expanded(child: Caption(text)),
                        ],
                      ),
                    ),
                  if (file.package?.signed == false)
                    const Notice(
                      '未签名的开发者镜像',
                      '固件来源无法通过签名验证，请确认文件可信。',
                      tone: Tone.warning,
                    ),
                ] else
                  Caption(
                    target.developer
                        ? '开发者模式已开启。请选择 .xhota 签名包或来源可信的未签名 .bin 镜像。'
                        : target.modern
                        ? '选择 .xhota 后校验镜像、板型和容量。设备会验证签名。'
                        : '选择 .bin 后校验芯片、项目、版本和大小。',
                  ),
                const SizedBox(height: 10),
                if (target.pairing)
                  const Notice(
                    '请先退出配对并关闭临时热点',
                    '配对结束后即可安装固件。',
                    tone: Tone.warning,
                  )
                else
                  Notice(
                    '更新期间请保持设备供电',
                    device.isBle
                        ? '仅保留本机的蓝牙连接，并保持应用在前台。重启后会核对运行镜像。'
                        : '写入备用分区并重启后，会核对当前运行镜像。',
                    tone: Tone.warning,
                  ),
                const SizedBox(height: 10),
                DeskButton(
                  '安装并重启',
                  primary: true,
                  onPressed:
                      busy || file == null || error != null || target.pairing
                      ? null
                      : () => _install(file),
                ),
              ],
            ),
          ),
          leftFlex: 6,
          rightFlex: 5,
        ),
        if (metrics != null && metrics.samples > 0) ...[
          const SizedBox(height: 12),
          Caption(
            '升级采样最低值 · ${metrics.samples} 次 · 空闲堆 ${metrics.freeHeap} B · 最大连续块 ${metrics.largest} B'
            '${metrics.stackFree == null ? '' : ' · 升级任务栈余量 ${metrics.stackFree} B'}',
          ),
        ],
      ],
    );
  }

  Widget _progress(FirmwareRun run) {
    final c = widget.controller;
    final stage = run.stage;
    final (label, tone) = switch (stage) {
      UpdateStage.uploading => ('1 / 3 · 正在上传固件', Tone.info),
      UpdateStage.installing => ('2 / 3 · 设备正在校验并写入', Tone.info),
      UpdateStage.reconnecting => ('3 / 3 · 等待重启并核对运行固件', Tone.info),
      UpdateStage.success => ('固件更新成功', Tone.success),
      UpdateStage.rollback => ('设备已回滚', Tone.warning),
      UpdateStage.unconfirmed => ('更新结果待确认', Tone.warning),
      UpdateStage.failed => ('固件更新失败', Tone.error),
    };
    final uploading = stage == UpdateStage.uploading;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Notice(label, run.detail, tone: tone),
        if (uploading ||
            stage == UpdateStage.installing ||
            stage == UpdateStage.reconnecting) ...[
          const SizedBox(height: 8),
          LinearProgressIndicator(value: uploading ? run.progress : null),
          if (uploading)
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 10,
              children: [
                Caption('${(run.progress * 100).toStringAsFixed(1)}%'),
                if (c.updatingBle && (c.updateFraction ?? 1) < 0.96)
                  DeskButton('取消传输', quiet: true, onPressed: c.cancelBleUpdate),
              ],
            ),
        ],
        if (stage == UpdateStage.unconfirmed &&
            (c.connected || (!run.device.isBle && run.device == c.current)))
          Align(
            alignment: Alignment.centerRight,
            child: DeskButton(
              '再次检查更新结果',
              onPressed: c.busy ? null : c.recheckUpdate,
            ),
          ),
      ],
    );
  }
}

// The chooser parses one file for both transports. An asynchronous result
// is discarded when the owning device or transport changes.
class FirmwareFilePicker extends StatefulWidget {
  const FirmwareFilePicker({
    super.key,
    required this.status,
    required this.file,
    required this.enabled,
    required this.onSelected,
    required this.onError,
  });
  final Json status;
  final FirmwareImage? file;
  final bool enabled;
  final ValueChanged<FirmwareImage> onSelected;
  final ValueChanged<String> onError;

  @override
  State<FirmwareFilePicker> createState() => _FirmwareFilePickerState();
}

class _FirmwareFilePickerState extends State<FirmwareFilePicker> {
  bool _selecting = false;

  Future<void> _choose() async {
    if (!widget.enabled || _selecting) return;
    final status = widget.status;
    final modern = status['signed_ota'] == true;
    setState(() => _selecting = true);
    try {
      // Mobile document providers need not register a type for .bin or
      // .xhota. Validate the extension and contents in FirmwareImage.read.
      final filterBin = !modern && !Platform.isIOS && !Platform.isAndroid;
      final item = await FilePicker.pickFile(
        type: filterBin ? FileType.custom : FileType.any,
        allowedExtensions: filterBin ? ['bin'] : null,
        dialogTitle: modern ? '选择玄晖 OTA 固件' : '选择 .bin 固件文件',
      );
      if (!mounted || !widget.enabled || item == null) return;
      final path = item.path;
      if (path == null) throw const LampException('请先将文件保存到本机');
      final file = await FirmwareImage.read(
        File(path),
        status['capacity'] as int,
        status: status,
      );
      if (mounted && widget.enabled) widget.onSelected(file);
    } catch (error) {
      if (mounted) {
        widget.onError(error is LampException ? error.message : '无法打开固件文件');
      }
    } finally {
      if (mounted) setState(() => _selecting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final file = widget.file;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (file != null) ...[
          Text(file.name, overflow: TextOverflow.ellipsis),
          Caption(
            '${(file.size / 1024).toStringAsFixed(1)} KiB · ${file.version}',
          ),
          const SizedBox(height: 8),
        ],
        DeskButton(
          _selecting
              ? '正在校验…'
              : file == null
              ? '选择固件'
              : '更换固件',
          icon: const Glyph('file'),
          onPressed: widget.enabled && !_selecting ? _choose : null,
        ),
      ],
    );
  }
}
