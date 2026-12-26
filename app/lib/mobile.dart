import 'dart:async';
import 'dart:math' as math;

// Keep compatibility with Flutter releases bundling Material.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import 'ble_views.dart';
import 'design.dart';
import 'lamp_connection.dart';
import 'lamp_controller.dart';
import 'management.dart' show showLampLogin;
import 'management_sections.dart';
import 'native_panel.dart';

const _t = DeskTokens();

class MobileConsole extends StatefulWidget {
  const MobileConsole(this.controller, {super.key});
  final LampController controller;
  @override
  State<MobileConsole> createState() => _MobileConsoleState();
}

class _MobileConsoleState extends State<MobileConsole>
    with WidgetsBindingObserver {
  LampController get c => widget.controller;
  int tab = 0;
  Record? _paintedControls;
  final _formStorage = PageStorageBucket();

  // Slider preview, state notification and ATT readback often report the
  // same visible controls. Keep all versions in the controller but avoid
  // rebuilding the entire mobile page for a redundant acknowledgement.
  Record? get _bleControls => tab == 0 && c.usingBle
      ? (
          c.current,
          c.busy,
          c.connected,
          c.reconnecting,
          c.canToggle,
          c.canAdjust,
          c.lightMessage,
          c.error,
          c.linkLabel,
          c.lamp?.on,
          c.lamp?.min,
          c.lamp?.max,
          c.brightness,
          c.cct,
        )
      : null;

  void _changed() {
    if (_paintedControls != null && _bleControls == _paintedControls) return;
    setState(() {});
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    desktopChannel.setMethodCallHandler((call) async {
      if (mounted && call.method == 'networkChanged') c.onNetworkChanged();
    });
    c.addListener(_changed);
    c.setVisible(true);
  }

  @override
  void didUpdateWidget(MobileConsole oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != c) {
      oldWidget.controller.removeListener(_changed);
      c.addListener(_changed);
      c.setVisible(true);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    c.setVisible(state == AppLifecycleState.resumed);
  }

  @override
  void dispose() {
    desktopChannel.setMethodCallHandler(null);
    WidgetsBinding.instance.removeObserver(this);
    c.removeListener(_changed);
    c.dispose();
    super.dispose();
  }

  void _go(int i) {
    if (c.busy) return;
    setState(() => tab = i);
    if (!c.usingBle || i == 2) unawaited(c.refresh(details: true));
  }

  Future<void> _ble() async {
    if (c.preferences.demo || c.preferences.mode == LinkMode.lan) {
      await c.updatePreferences(LinkMode.automatic, false);
    }
    if (!mounted) return;
    final ok = await showBlePicker(context, c);
    if (mounted && ok) _go(0);
  }

  Future<void> _login(DesktopLamp d) async {
    if (!d.requiresLogin) {
      if (c.current != d) await c.activate(d);
      if (mounted) _go(1);
      return;
    }
    bool success = false;
    if (d.signedIn) {
      success = await c.activate(d);
    } else {
      if (c.canReusePassword(d)) success = await c.activateWithSavedPassword(d);
      if (mounted && !success) success = await showLampLogin(context, c, d);
    }
    if (!mounted) return;
    if (success) {
      _go(0);
    } else if (!c.devices.contains(d)) {
      d.session?.close();
    }
  }

  Future<void> _lan() async {
    if (c.preferences.demo || c.preferences.mode == LinkMode.ble) {
      await c.updatePreferences(LinkMode.automatic, false);
    }
    if (!mounted) return;
    final device = await showDialog<DesktopLamp>(
      context: context,
      builder: (_) => _LanDialog(c),
    );
    if (device != null && mounted) await _login(device);
  }

  Future<void> _remove(DesktopLamp device) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('移除这条连接？'),
        content: Text(
          '${device.name}\n${c.sharesCredential(device) ? '保留这盏灯的其他连接和已保存的管理密码。' : '同时删除本机保存的管理密码。'}${device.isBle ? '系统蓝牙配对将保留。' : ''}',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('移除'),
          ),
        ],
      ),
    );
    if (ok == true && mounted) await c.remove(device);
  }

  @override
  Widget build(BuildContext context) {
    _paintedControls = _bleControls;
    final d = c.current;
    final body = <Widget>[
      if (tab == 0 && d == null) ...[
        const SizedBox(height: 12),
        const _Halo(brightness: 58, cct: 3500, on: true),
        const SizedBox(height: 14),
        Text(
          '连接你的第一盏灯',
          textAlign: TextAlign.center,
          style: _t.type(24, weight: FontWeight.w600),
        ),
        const SizedBox(height: 10),
        Text(
          '$blePairingWindowHint\n选中灯具后按提示操作 SW2，无需输入配对码。',
          textAlign: TextAlign.center,
          style: _t.type(14, color: _t.secondary),
        ),
        const SizedBox(height: 28),
        ..._addActions(),
      ] else if (tab == 0 && d != null) ...[
        _deviceHeader(d),
        const SizedBox(height: 10),
        _Halo(
          brightness: c.brightness,
          cct: c.cct,
          on: c.lamp?.on == true,
          active: c.canToggle,
          onToggle: c.togglePower,
        ),
        const SizedBox(height: 8),
        Text(
          c.lightMessage,
          textAlign: TextAlign.center,
          style: _t.type(
            14,
            color: c.error == null
                ? _t.secondary
                : _t.tone(Tone.error).foreground,
          ),
        ),
        // Keep both sliders at stable ListView indices when a link drops.
        // Moving them recreates their value indicator overlay portals.
        Visibility(
          visible: !c.connected,
          child: Padding(
            padding: const EdgeInsets.only(top: 12),
            child: FilledButton(
              onPressed: c.busy || c.reconnecting
                  ? null
                  : d.bleBondLost
                  ? () => showBlePicker(context, c, pairWith: d)
                  : d.isBle
                  ? c.reconnectBle
                  : () => _login(d),
              child: Text(
                d.bleBondLost
                    ? '重新配对'
                    : d.isBle
                    ? '重新连接'
                    : '连接灯具',
              ),
            ),
          ),
        ),
        const SizedBox(height: 22),
        _adjust(
          '亮度',
          Icons.brightness_6_outlined,
          c.brightness,
          '%',
          c.lamp?.min ?? 1,
          c.lamp?.max ?? 100,
          c.previewBrightness,
          c.commitBrightness,
        ),
        const SizedBox(height: 12),
        _adjust(
          '色温',
          Icons.thermostat_rounded,
          c.cct,
          ' K',
          2700,
          5000,
          c.previewCct,
          c.commitCct,
        ),
      ] else if (tab == 1) ...[
        for (final lamp in c.devices)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Material(
              color: lamp == d ? _t.accentSoft : _t.surface,
              borderRadius: BorderRadius.circular(14),
              child: ListTile(
                enabled: !c.busy,
                onTap: () {
                  if (d != lamp) {
                    c.select(lamp);
                  } else if (!c.connected && lamp.isBle) {
                    unawaited(c.reconnectBle());
                  }
                },
                leading: Icon(
                  lamp.isBle ? Icons.bluetooth : Icons.wifi_rounded,
                  color: lamp == d ? _t.accent : _t.secondary,
                ),
                title: Text(lamp.name, overflow: TextOverflow.ellipsis),
                subtitle: Text(
                  lamp.isBle ? 'BLE · ${lamp.bleId}' : lamp.address,
                  style: _t.type(11, color: _t.secondary),
                  maxLines: 2,
                ),
                trailing: lamp.demo
                    ? null
                    : IconButton(
                        onPressed: c.busy ? null : () => _remove(lamp),
                        icon: const Icon(Icons.remove_circle_outline, size: 20),
                        tooltip: '移除连接',
                      ),
              ),
            ),
          ),
        ..._addActions(),
        const SizedBox(height: 20),
        if (d != null && !d.demo) ...[
          if (d.isBle) BleOverview(c),
          if (c.supportsManagement) ...[
            const SizedBox(height: 12),
            DeviceAccessCard(c, key: ValueKey(d.address)),
            const SizedBox(height: 12),
          ],
          if (c.adminAvailable) ...[
            if (d.status['ble'] == true) ...[
              PairingCard(c, key: ValueKey(d.address)),
              const SizedBox(height: 12),
            ],
            if (d.powerConfig != null)
              _detail('功率与亮度', PowerPage(c, onQuick: () => _go(0))),
            _detail(
              '网络设置',
              NetworkPage(
                c,
                onReconnect: () => d.isBle ? c.refreshManagement() : _login(d),
              ),
            ),
            if (d.status['homekit'] == true) _detail('HomeKit', HomeKitPage(c)),
            TextButton(
              onPressed: c.busy ? null : c.logout,
              child: const Text('退出设备登录'),
            ),
          ] else if (!d.isBle && !d.requiresLogin)
            NetworkPage(c, onReconnect: () => _login(d))
          else if (!d.isBle)
            FilledButton(
              onPressed: c.busy ? null : () => _login(d),
              child: const Text('登录设备'),
            ),
          if (d.hasSavedPassword)
            TextButton(
              onPressed: c.busy ? null : () => c.forgetSavedPassword(d),
              child: const Text('忘记已保存密码'),
            ),
        ],
        const SizedBox(height: 15),
        const Divider(),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          value: c.preferences.demo,
          title: const Text('模拟设备'),
          onChanged: c.busy
              ? null
              : (demo) => c.updatePreferences(c.preferences.mode, demo),
        ),
        SegmentedButton<LinkMode>(
          segments: [
            for (final m in LinkMode.values)
              ButtonSegment(value: m, label: Text(m.label)),
          ],
          selected: {c.preferences.mode},
          showSelectedIcon: false,
          onSelectionChanged: c.busy
              ? null
              : (m) => c.updatePreferences(m.single, c.preferences.demo),
        ),
      ] else ...[
        if (d != null) ...[_deviceHeader(d), const SizedBox(height: 18)],
        if (c.usingBle || (c.adminAvailable && !c.preferences.demo))
          FirmwarePage(c, key: ValueKey(d!.deviceId ?? d.address))
        else ...[
          const Notice('请先连接灯具', '通过蓝牙安装签名固件，或登录局域网设备上传应用镜像。'),
          const SizedBox(height: 16),
          FilledButton(
            onPressed: c.busy ? null : () => _go(1),
            child: const Text('选择设备'),
          ),
        ],
      ],
    ];
    return PopScope(
      canPop: !c.busy && tab == 0,
      onPopInvokedWithResult: (popped, result) {
        if (!popped && !c.busy) _go(0);
      },
      child: Scaffold(
        appBar: AppBar(
          backgroundColor: _t.canvas,
          surfaceTintColor: Colors.transparent,
          title: Text(
            ['玄晖', '我的设备', '固件升级'][tab],
            style: _t.type(22, weight: FontWeight.w700),
          ),
          actions: [
            if (d != null && tab == 0)
              IconButton(
                tooltip: '管理灯具',
                onPressed: c.busy ? null : () => _go(1),
                icon: const Icon(Icons.tune_rounded),
              ),
          ],
        ),
        body: SafeArea(
          top: false,
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 620),
              child: ListView(
                key: ValueKey((tab, d?.address)),
                padding: const EdgeInsets.fromLTRB(20, 10, 20, 28),
                children: body,
              ),
            ),
          ),
        ),
        bottomNavigationBar: NavigationBar(
          height: 68,
          backgroundColor: _t.surface,
          indicatorColor: _t.accentSoft,
          selectedIndex: tab,
          onDestinationSelected: _go,
          destinations: const [
            NavigationDestination(
              icon: Icon(Icons.lightbulb_outline_rounded),
              selectedIcon: Icon(Icons.lightbulb_rounded),
              label: '灯光',
            ),
            NavigationDestination(
              icon: Icon(Icons.devices_rounded),
              label: '设备',
            ),
            NavigationDestination(
              icon: Icon(Icons.system_update_alt_rounded),
              label: '升级',
            ),
          ],
        ),
      ),
    );
  }

  Widget _detail(String title, Widget child) => ExpansionTile(
    key: PageStorageKey((c.current?.address, title)),
    title: Text(title),
    tilePadding: EdgeInsets.zero,
    // Keep TextField scroll offsets separate from the expansion flag.
    children: [PageStorage(bucket: _formStorage, child: child)],
  );
  Widget _deviceHeader(DesktopLamp device) => Row(
    children: [
      Expanded(
        child: Text(
          device.name,
          style: _t.type(18, weight: FontWeight.w600),
          overflow: TextOverflow.ellipsis,
        ),
      ),
      const SizedBox(width: 8),
      DeskStatus(c.linkLabel, tone: c.connected ? Tone.success : Tone.warning),
    ],
  );
  List<Widget> _addActions() => [
    if (c.preferences.mode != LinkMode.lan)
      FilledButton.icon(
        onPressed: c.busy ? null : _ble,
        icon: const Icon(Icons.bluetooth_searching),
        label: const Text('扫描蓝牙灯具'),
        style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(50)),
      ),
    if (c.preferences.mode != LinkMode.ble) ...[
      const SizedBox(height: 10),
      OutlinedButton.icon(
        onPressed: c.busy ? null : _lan,
        icon: const Icon(Icons.wifi_rounded),
        label: const Text('添加局域网灯具'),
        style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(50)),
      ),
    ],
  ];
  Widget _adjust(
    String title,
    IconData icon,
    int value,
    String unit,
    int low,
    int high,
    ValueChanged<int> change,
    ValueChanged<int> commit,
  ) {
    final pct = unit == '%';
    final enabled = c.canAdjust;
    return Container(
      decoration: _t.box(radius: 18),
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(icon, size: 20, color: _t.secondary),
                  const SizedBox(width: 9),
                  Text(title, style: _t.type(15)),
                ],
              ),
              Text(
                '$value$unit',
                style: _t.type(18, mono: true, weight: FontWeight.w600),
              ),
            ],
          ),
          SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 8,
              thumbColor: Colors.white,
              activeTrackColor: pct
                  ? _t.accent
                  : Color.lerp(
                      DeskTokens.spectrum.first,
                      DeskTokens.spectrum.last,
                      (value - 2700) / 2300,
                    ),
              inactiveTrackColor: _t.strong,
            ),
            child: Slider(
              min: low.toDouble(),
              max: high.toDouble(),
              value: value.clamp(low, high).toDouble(),
              semanticFormatterCallback: (v) => '$title ${v.round()}$unit',
              onChanged: enabled ? (v) => change(v.round()) : null,
              onChangeEnd: enabled ? (v) => commit(v.round()) : null,
            ),
          ),
          if (!pct)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Wrap(
                alignment: WrapAlignment.spaceBetween,
                children: [
                  for (final item in const [
                    ('暖光', 2700),
                    ('自然光', 4000),
                    ('冷光', 5000),
                  ])
                    TextButton(
                      onPressed: enabled ? () => commit(item.$2) : null,
                      child: Text(item.$1),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _Halo extends StatelessWidget {
  const _Halo({
    required this.brightness,
    required this.cct,
    required this.on,
    this.onToggle,
    this.active = false,
  });
  final int brightness, cct;
  final bool on, active;
  final VoidCallback? onToggle;
  @override
  Widget build(BuildContext context) {
    final color = Color.lerp(
      DeskTokens.spectrum.first,
      DeskTokens.spectrum.last,
      (cct - 2700) / 2300,
    )!;
    final h = math.min(
      255.0,
      math.max(170.0, MediaQuery.sizeOf(context).height * .29),
    );
    return Center(
      child: SizedBox.square(
        dimension: h,
        child: DecoratedBox(
          decoration: BoxDecoration(
            gradient: RadialGradient(
              colors: [
                color.withValues(alpha: on ? .48 : .14),
                color.withValues(alpha: 0),
              ],
            ),
          ),
          child: Center(
            child: SizedBox.square(
              dimension: h * .69,
              child: Stack(
                alignment: Alignment.center,
                children: [
                  SizedBox.expand(
                    child: CircularProgressIndicator(
                      value: 1,
                      strokeWidth: 6,
                      color: _t.strong,
                    ),
                  ),
                  SizedBox.expand(
                    child: CircularProgressIndicator(
                      value: brightness / 100,
                      strokeWidth: 6,
                      strokeCap: StrokeCap.round,
                      color: color,
                    ),
                  ),
                  if (onToggle == null)
                    Icon(
                      Icons.lightbulb_outline_rounded,
                      size: 62,
                      color: color,
                    )
                  else
                    IconButton.filled(
                      tooltip: on ? '关灯' : '开灯',
                      iconSize: 40,
                      padding: const EdgeInsets.all(22),
                      style: IconButton.styleFrom(
                        backgroundColor: on ? color : _t.control,
                        foregroundColor: on ? _t.canvas : _t.text,
                      ),
                      onPressed: active ? onToggle : null,
                      icon: const Icon(Icons.power_settings_new_rounded),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _LanDialog extends StatefulWidget {
  const _LanDialog(this.controller);
  final LampController controller;
  @override
  State<_LanDialog> createState() => _LanDialogState();
}

class _LanDialogState extends State<_LanDialog> {
  final input = TextEditingController();
  List<SavedLamp> found = [];
  String? error;
  bool scanning = true, busy = false;
  @override
  void initState() {
    super.initState();
    unawaited(_scan());
  }

  Future<void> _scan() async {
    try {
      found = await widget.controller.discoverLan();
    } catch (_) {
      error = '未能自动发现，请输入主机名或 IP 地址';
    }
    if (mounted) setState(() => scanning = false);
  }

  Future<void> _add() async {
    if (input.text.trim().isEmpty || busy) return;
    setState(() {
      busy = true;
      error = null;
    });
    final d = await widget.controller.identify(input.text.trim());
    if (!mounted) {
      if (d != null && !widget.controller.devices.contains(d)) {
        d.session?.close();
      }
      return;
    }
    if (d != null) {
      Navigator.pop(context, d);
      return;
    }
    setState(() {
      busy = false;
      error = widget.controller.error;
    });
  }

  @override
  void dispose() {
    input.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('添加局域网灯具'),
    content: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (scanning) const LinearProgressIndicator(),
          for (final d in found)
            ListTile(
              title: Text(d.name),
              subtitle: Text(d.address),
              onTap: busy
                  ? null
                  : () {
                      input.text = d.address;
                    },
            ),
          const SizedBox(height: 12),
          TextField(
            controller: input,
            enabled: !busy,
            onSubmitted: (_) => _add(),
            autocorrect: false,
            decoration: const InputDecoration(labelText: '主机名或 IP 地址'),
          ),
          if (error != null) Text(error!),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: busy ? null : () => Navigator.pop(context),
        child: const Text('取消'),
      ),
      FilledButton(onPressed: busy ? null : _add, child: const Text('连接')),
    ],
  );
}
