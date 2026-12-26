part of 'management_sections.dart';

class DeviceAccessCard extends StatefulWidget {
  const DeviceAccessCard(this.controller, {super.key});
  final LampController controller;

  @override
  State<DeviceAccessCard> createState() => _DeviceAccessCardState();
}

class _DeviceAccessCardState extends State<DeviceAccessCard> {
  final _password = TextEditingController();
  final _confirmation = TextEditingController();
  String? _validation;

  LampController get c => widget.controller;

  @override
  void dispose() {
    _password.dispose();
    _confirmation.dispose();
    super.dispose();
  }

  Future<void> _login() async {
    final create = c.current?.status['admin_set'] == false;
    if (create && _confirmation.text != _password.text) {
      setState(() => _validation = '两次输入的管理密码不一致');
      return;
    }
    setState(() => _validation = null);
    await c.loginBleManager(_password.text);
    if (!mounted) return;
    _password.clear();
    _confirmation.clear();
  }

  Future<void> _change(String field, String label, bool value) async {
    final device = c.current;
    if (field != 'developer' && !value) {
      final accepted = await showDialog<bool>(
        context: context,
        useRootNavigator: false,
        builder: (ctx) => AlertDialog(
          title: Text('停用$label？'),
          content: Text(
            field == 'ble_enabled'
                ? '所有蓝牙客户端将断开。可通过局域网重新启用蓝牙，或用 SW1 进入配对模式并完成新绑定。'
                : '将中断局域网管理和 HomeKit 服务。可通过已绑定的蓝牙恢复，或用 SW1 开启临时热点并完成配网。',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('取消'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('停用'),
            ),
          ],
        ),
      );
      if (!mounted || accepted != true || device != c.current) return;
    }
    await c.changeManagement(field, value);
  }

  Widget _toggle(
    String key,
    String label,
    String caption, {
    bool locked = false,
  }) {
    final status = c.current!.status;
    final pending = key == 'developer' && status['developer_pending'] == true;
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
            value: pending || status[key] == true,
            onChanged: locked || c.busy
                ? null
                : (value) => _change(key, label, value),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final d = c.current!;
    final s = d.status;
    final create = s['admin_set'] == false;
    final pending = s['developer_pending'] == true;
    final pairing = s['pair_mode'] == true;
    final error = _validation ?? c.error;
    return DeskCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          sectionTitle(
            d.isBle ? '蓝牙设备管理' : '设备访问与开发',
            trailing: DeskButton(
              '刷新管理状态',
              quiet: true,
              accent: true,
              height: 36,
              onPressed: c.busy ? null : c.refreshManagement,
            ),
          ),
          if (!c.adminAvailable) ...[
            if (s['admin_set'] is! bool)
              const Caption('未能读取管理员状态，请刷新重试。')
            else ...[
              Caption(
                create
                    ? '设置 8–64 字节的设备管理密码。之后可用同一密码从局域网登录。'
                    : '请输入设备管理密码。蓝牙管理会话仅在本次连接中有效。',
              ),
              const SizedBox(height: 8),
              SecretField(
                label: create ? '设置设备管理密码' : '设备管理密码',
                controller: _password,
                enabled: !c.busy,
                onSubmitted: create || c.busy ? null : _login,
              ),
              if (create) ...[
                const SizedBox(height: 8),
                SecretField(
                  label: '确认管理密码',
                  controller: _confirmation,
                  enabled: !c.busy,
                  onSubmitted: c.busy ? null : _login,
                ),
              ],
              const SizedBox(height: 12),
              DeskButton(
                create ? '创建管理员并登录' : '登录蓝牙管理',
                primary: true,
                height: 40,
                onPressed: c.busy ? null : _login,
              ),
            ],
          ] else ...[
            if (pairing)
              const Notice('正在配对', '请先短按 SW1 退出配对，再刷新管理状态，即可更改连接开关或申请开发者模式。'),
            if (s['lan_enabled'] is bool)
              _toggle(
                'lan_enabled',
                '局域网管理',
                d.isBle ? '通过蓝牙管理局域网连接与 Wi-Fi 配网。' : '请通过已绑定的蓝牙连接停用局域网。',
                locked: pairing || !d.isBle,
              ),
            if (s['ble_enabled'] is bool)
              _toggle(
                'ble_enabled',
                '蓝牙连接',
                d.isBle ? '请通过已配网的局域网连接停用蓝牙。' : '启用后，已绑定的客户端可通过蓝牙控灯。',
                locked:
                    pairing ||
                    d.isBle ||
                    (!d.configured && s['ble_enabled'] == true),
              ),
            if (s['developer'] is bool)
              _toggle(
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
            if (d.isBle) ...[
              const Divider(),
              readout([
                (
                  'Wi-Fi 网络',
                  d.configured ? s['ssid']?.toString() ?? '已配网' : '未配网',
                ),
                (
                  '局域网地址',
                  (s['ip']?.toString() ?? '').isEmpty
                      ? '—'
                      : s['ip'].toString(),
                ),
                if (s['ble_bonds'] != null) ('蓝牙绑定', "${s['ble_bonds']}/5"),
              ]),
            ],
            if (d.isBle || Platform.isAndroid || d.pd != null) _supply(d),
            if (d.isBle)
              Align(
                alignment: Alignment.centerRight,
                child: DeskButton(
                  '退出蓝牙管理',
                  height: 38,
                  onPressed: c.busy ? null : c.logoutBleManager,
                ),
              ),
          ],
          if (error != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                error,
                style: const DeskTokens().type(
                  12,
                  color: const DeskTokens().tone(Tone.error).foreground,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _supply(DesktopLamp d) {
    final snapshot = d.isBle ? d.supplySnapshot : d.light;
    final power = snapshot?.power ?? <String, dynamic>{};
    final pd = d.pd;
    final supply = switch (snapshot?.supplyKind) {
      SupplyKind.normal => '供电正常',
      SupplyKind.limited => '供电限亮',
      SupplyKind.unset => '未配置灯具功率',
      SupplyKind.weak => '供电不足',
      SupplyKind.waiting => '等待供电稳定',
      SupplyKind.fault => '输出异常',
      _ => '待回读',
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 12),
        sectionTitle('供电与限亮', trailing: DeskBadge(supply)),
        const SizedBox(height: 8),
        readout([
          ('供电协议', snapshot?.protocolLabel ?? '—'),
          ('请求电压', unitValue(power, 'requested_mv', 1000, 'V')),
          ('可用电流', unitValue(power, 'available_ma', 1000, 'A')),
          ('估算功率预算', unitValue(power, 'input_budget_mw', 1000, 'W')),
          if (pd != null) ...[
            ('PD 状态', pd['state']?.toString() ?? '—'),
            ('选中档位', unitValue(pd, 'selected_mv', 1000, 'V')),
            if (pd['io_errors'] != null) ('通信错误次数', pd['io_errors'].toString()),
          ],
        ]),
        const Caption('刷新管理状态可读取最新供电信息。功率预算为估算值。'),
      ],
    );
  }
}
