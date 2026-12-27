part of 'management_sections.dart';

class DeviceNameCard extends StatefulWidget {
  const DeviceNameCard(this.controller, {super.key});
  final LampController controller;

  @override
  State<DeviceNameCard> createState() => _DeviceNameCardState();
}

class _DeviceNameCardState extends State<DeviceNameCard> {
  LampController get c => widget.controller;
  late String _original;
  late final TextEditingController _name;
  bool _saved = false;

  @override
  void initState() {
    super.initState();
    _original = c.current!.name;
    _name = TextEditingController(text: _original);
  }

  @override
  void didUpdateWidget(DeviceNameCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    final latest = c.current!.name;
    if (latest == _original) return;
    // A status refresh should not erase an edit in progress.
    if (_name.text == _original) _name.text = latest;
    _original = latest;
    _saved = false;
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final ok = await c.saveDeviceName(_name.text);
    if (!mounted || !ok) return;
    setState(() {
      _original = c.current!.name;
      _name.text = _original;
      _saved = true;
    });
  }

  @override
  Widget build(BuildContext context) {
    final device = c.current!;
    final mac = device.macAddress;
    final error = deviceNameError(_name.text);
    final canSave =
        !c.busy && error == null && _name.text.trim() != device.name;
    final mobile = isMobileLayout(context);
    final nameField = TextField(
      controller: _name,
      enabled: !c.busy,
      autocorrect: false,
      textInputAction: TextInputAction.done,
      onChanged: (_) => setState(() => _saved = false),
      onSubmitted: canSave ? (_) => _save() : null,
      decoration: InputDecoration(
        hintText: '例如，书房灯',
        errorText: error,
        errorMaxLines: 4,
      ),
    );
    final save = DeskButton(
      _saved ? '已保存' : '保存名称',
      primary: true,
      height: 34,
      onPressed: canSave ? _save : null,
    );
    return DeskCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          sectionTitle(
            '设备名称',
            trailing: mac == null
                ? null
                : SelectableText(
                    'Wi-Fi MAC  $mac',
                    style: const DeskTokens().type(
                      mobile ? 13 : 11,
                      color: const DeskTokens().muted,
                      mono: true,
                    ),
                  ),
          ),
          const SizedBox(height: 8),
          if (c.canRename) ...[
            if (mobile) ...[
              nameField,
              const SizedBox(height: 10),
              save,
            ] else
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(child: nameField),
                  const SizedBox(width: 10),
                  save,
                ],
              ),
            const SizedBox(height: 6),
            if (device.demo)
              const Caption('模拟名称仅在本次运行中生效。')
            else if (device.syncsNames) ...[
              const Caption(
                '名称保存在灯具上，最长 48 字节。以下名称会同步更新并附加 MAC 后四位。蓝牙广播名对附近设备可见，过长时会截短。',
              ),
              const SizedBox(height: 8),
              readout([
                ('蓝牙广播名', device.status['ble_name']?.toString() ?? '—'),
                (
                  'HomeKit 配件名和 Bonjour 实例名',
                  device.status['instance_name']?.toString() ?? '—',
                ),
              ]),
            ] else
              const Caption(
                '名称保存在灯具上，最长 48 字节。当前固件不会同步更改蓝牙广播名、HomeKit 配件名和 Bonjour 实例名。',
              ),
          ] else
            const Caption('当前固件不支持修改设备名称，请先更新固件。'),
        ],
      ),
    );
  }
}

class _AccessToggle extends StatelessWidget {
  const _AccessToggle(
    this.c,
    this.field,
    this.label,
    this.caption, {
    this.locked = false,
  });
  final LampController c;
  final String field;
  final String label;
  final String caption;
  final bool locked;

  Future<void> _change(BuildContext context, bool value) async {
    final device = c.current;
    if (field != 'developer' && !value) {
      final accepted = await confirmDeviceAction(
        context,
        title: '停用$label？',
        detail: field == 'ble_enabled'
            ? '所有蓝牙客户端将断开。可通过局域网重新启用蓝牙，或用 SW1 进入配对模式并完成新绑定。'
            : '将中断局域网管理和 HomeKit 服务。可通过已绑定的蓝牙恢复，或用 SW1 开启临时热点并完成配网。',
        action: '停用',
        destructive: true,
      );
      if (!context.mounted || !accepted || device != c.current) return;
    }
    await c.changeManagement(field, value);
  }

  @override
  Widget build(BuildContext context) {
    final status = c.current!.status;
    final pending = field == 'developer' && status['developer_pending'] == true;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [Text(label), Caption(caption)],
            ),
          ),
          const SizedBox(width: 8),
          DeskToggle(
            label: label,
            value: pending || status[field] == true,
            onChanged: locked || c.busy
                ? null
                : (value) => _change(context, value),
          ),
        ],
      ),
    );
  }
}

class BluetoothConnection extends StatelessWidget {
  const BluetoothConnection(this.controller, {super.key});
  final LampController controller;

  @override
  Widget build(BuildContext context) {
    final d = controller.current!;
    final s = d.status;
    if (s['ble_enabled'] is! bool) return const SizedBox.shrink();
    final pairing =
        s['pair_mode'] == true || d.pairingStatus?['securing'] == true;
    return _AccessToggle(
      controller,
      'ble_enabled',
      '蓝牙连接',
      d.isBle
          ? '请通过已配网的局域网连接停用蓝牙。'
          : pairing
          ? '配对期间蓝牙保持开启。'
          : '启用后，已绑定的客户端可通过蓝牙控灯。',
      locked:
          pairing ||
          d.isBle ||
          ((!d.configured || s['lan_enabled'] == false) &&
              s['ble_enabled'] == true),
    );
  }
}

class DeviceAccessCard extends StatelessWidget {
  const DeviceAccessCard(this.controller, {super.key});
  final LampController controller;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final d = c.current!;
    final s = d.status;
    final pending = s['developer_pending'] == true;
    final pairing = s['pair_mode'] == true;
    return DeskCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          sectionTitle(
            '设备访问与开发',
            trailing: DeskButton(
              '刷新管理状态',
              quiet: true,
              accent: true,
              height: 36,
              onPressed: c.busy ? null : c.refreshManagement,
            ),
          ),
          if (pairing)
            const Notice('正在配对', '请先短按 SW1 退出配对，再刷新管理状态，即可更改连接开关或申请开发者模式。'),
          if (s['lan_enabled'] is bool)
            _AccessToggle(
              c,
              'lan_enabled',
              '局域网管理',
              d.isBle ? '通过蓝牙管理局域网连接与 Wi-Fi 配网。' : '请通过已绑定的蓝牙连接停用局域网。',
              locked: pairing || !d.isBle,
            ),
          if (s['developer'] is bool)
            _AccessToggle(
              c,
              'developer',
              '开发者模式',
              pending
                  ? '请在 60 秒内保持关灯并短按一次 SW1 确认，关闭开关可取消。'
                  : s['developer'] == true
                  ? '设备允许安装未签名的 .bin 固件。设置已保存，关闭时无需按键。'
                  : '开启后可安装未签名的 .bin 固件。请先关灯并退出配对，申请后 60 秒内短按 SW1 确认。',
              locked: pairing && s['developer'] != true,
            ),
          if (pending)
            const Notice(
              '等待设备按键确认',
              '按下 SW1 后在 1 秒内松开。长按进入配对会取消申请，请勿长按。',
              tone: Tone.warning,
            ),
          if (d.pd case final pd?) ...[
            const SizedBox(height: 12),
            sectionTitle('PD 诊断'),
            const SizedBox(height: 8),
            readout(_pdDetails(pd)),
          ],
        ],
      ),
    );
  }

  List<(String, String)> _pdDetails(Json pd) => [
    ('PD 状态', pd['state']?.toString() ?? '—'),
    ('选中档位', unitValue(pd, 'selected_mv', 1000, 'V')),
    if (pd['io_errors'] != null) ('通信错误次数', pd['io_errors'].toString()),
  ];
}
