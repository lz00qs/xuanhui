import 'dart:async';
import 'dart:math' as math;

// ignore: deprecated_member_use
import 'package:flutter/cupertino.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'ble_views.dart';
import 'design.dart';
import 'desktop_controls.dart'
    show lampListStatus, linkTone, supplyLabel, LightTrack;
import 'lamp_connection.dart';
import 'lamp_controller.dart';
import 'management.dart';
import 'native_panel.dart';

part 'mobile_light.dart';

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

  // BLE acknowledgements can advance the version without changing the UI.
  Record? get _bleControls => tab == 0 && c.usingBle
      ? (
          c.current,
          c.current?.name,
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
          c.current?.supply,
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

  void _go(int index) {
    if (c.busy || tab == index) return;
    setState(() => tab = index);
    if (!c.usingBle || index == 2) unawaited(c.refresh(details: true));
  }

  Future<void> _add(LinkMode mode) async {
    if (c.busy) return;
    if (c.preferences.demo &&
        !await c.updatePreferences(c.preferences.mode, false)) {
      return;
    }
    if (!mounted) return;
    if (mode == LinkMode.ble) {
      if (await showBlePicker(context, c) && mounted) _go(0);
      return;
    }
    final device = await showLanPicker(context, c);
    if (device == null) return;
    try {
      if (!mounted) return;
      final ok = device.requiresLogin && !device.signedIn
          ? await showLampLogin(context, c, device)
          : await c.activate(device);
      if (!ok || !mounted) return;
      if (!device.requiresLogin || device.powerUnset) {
        _go(1);
        _details(
          !device.requiresLogin ? DeviceSetting.network : DeviceSetting.power,
        );
      } else {
        _go(0);
      }
    } finally {
      if (!c.devices.contains(device)) device.session?.close();
    }
  }

  Future<void> _chooseLamp() async {
    final selected = await _choose<DesktopLamp>(context, '切换灯具', [
      for (final d in c.visibleLamps) (d, d.name, d.macAddress ?? d.address),
    ], selected: c.current);
    if (selected != null && mounted) c.select(selected);
  }

  Future<void> _remove(DesktopLamp lamp) async {
    final routes = c.routesFor(lamp);
    final target = routes.length == 1
        ? routes.single
        : await _choose<DesktopLamp>(context, '选择要移除的连接', [
            for (final d in routes)
              (d, d.isBle ? '蓝牙连接' : 'LAN 连接', d.isBle ? d.bleId : d.address),
          ]);
    if (!mounted || target == null || !c.devices.contains(target)) return;
    final shared = c.sharesCredential(target);
    final ok = await confirmDeviceAction(
      context,
      title: '移除这条连接？',
      detail:
          '${lamp.name}\n${target.address}\n\n'
          '${shared ? '保留这盏灯的其他连接和已保存的管理密码。' : '同时删除本机保存的管理密码。'}'
          '${target.isBle ? '系统蓝牙配对将保留。' : ''}',
      action: '移除',
      destructive: true,
    );
    if (ok &&
        mounted &&
        c.devices.contains(target) &&
        c.sharesCredential(target) == shared) {
      await c.remove(target);
    }
  }

  void _push(WidgetBuilder builder) {
    if (c.busy) return;
    Navigator.of(context).push<void>(
      isCupertinoLayout(context)
          ? CupertinoPageRoute<void>(builder: builder)
          : MaterialPageRoute<void>(builder: builder),
    );
  }

  void _details([DeviceSetting? section]) {
    if (c.busy || c.current == null) return;
    if (section == DeviceSetting.firmware) {
      _go(2);
      return;
    }
    _push(
      (page) => ListenableBuilder(
        listenable: c,
        builder: (context, _) => PopScope(
          canPop: !c.busy,
          child: Scaffold(
            appBar: _bar(context, section?.label ?? '设备概览'),
            body: _content(section),
          ),
        ),
      ),
    );
    // Viewing the offline actions must not force an early reconnect.
    if (!c.usingBle || c.connected) unawaited(c.refresh(details: true));
  }

  Widget _content(DeviceSetting? section) {
    final d = c.current;
    return _PageBody(
      key: ValueKey((section, d?.deviceId ?? d?.address)),
      children: [
        if (c.error case final message?) ...[
          _OperationError(message, key: ValueKey(message)),
          const SizedBox(height: 12),
        ],
        if (d != null)
          LampDetails(
            c,
            section: section,
            onQuick: () {
              Navigator.popUntil(context, (route) => route.isFirst);
              _go(0);
            },
            onReconnected: () =>
                Navigator.popUntil(context, (route) => route.isFirst),
          ),
      ],
    );
  }

  void _preferences() => _push((_) => _Preferences(c));

  @override
  Widget build(BuildContext context) {
    _paintedControls = _bleControls;
    final d = c.current;
    final ios = isCupertinoLayout(context);
    final title = ['玄晖控制台', '我的设备', '固件升级'][tab];
    final controls = tab == 0 && d != null;
    final actions = [
      if (controls)
        _iconButton(
          context,
          '管理灯具',
          ios ? CupertinoIcons.slider_horizontal_3 : Icons.tune_rounded,
          c.busy ? null : () => _go(1),
        ),
      _iconButton(
        context,
        '本机设置',
        ios ? CupertinoIcons.gear_alt : Icons.settings_outlined,
        c.busy ? null : _preferences,
      ),
    ];
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light.copyWith(
        systemNavigationBarColor: Colors.transparent,
      ),
      child: PopScope(
        canPop: !c.busy && tab == 0,
        onPopInvokedWithResult: (popped, result) {
          if (!popped && !c.busy) _go(0);
        },
        child: Scaffold(
          appBar: _bar(context, title, actions: actions),
          body: switch (tab) {
            0 when d == null => _Welcome(c, onAdd: _add, onDemo: _demo),
            0 => _LightPage(c, switchLamp: _chooseLamp, details: _details),
            1 => _Devices(c, onRemove: _remove, onAdd: _add, details: _details),
            _ when d != null => _content(DeviceSetting.firmware),
            _ => _PageBody(
              children: [
                const Notice('请先连接灯具', '添加灯具后可查看运行版本，选择固件包并检查兼容性。'),
                const SizedBox(height: 16),
                DeskButton('添加灯具', onPressed: () => _go(1), primary: true),
              ],
            ),
          },
          bottomNavigationBar: ios
              ? _iosTabs(context)
              : NavigationBar(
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
      ),
    );
  }

  Widget _iosTabs(BuildContext context) {
    final theme = CupertinoTheme.of(context);
    const fontSize = 11.0;
    const lineHeight = 14 / fontSize;
    final labelHeight =
        MediaQuery.textScalerOf(context).scale(fontSize) * lineHeight;
    final labelStyle = theme.textTheme.tabLabelTextStyle.copyWith(
      fontSize: fontSize,
      height: lineHeight,
    );

    // CupertinoTabBar centers the icon above the label and reserves 4 pt
    // below it. Keep 10 pt above the icon and 4 pt between icon and label.
    const top = 10.0;
    const gap = 4.0;
    const iconSize = 24.0;
    Widget icon(IconData data) => Padding(
      padding: const EdgeInsets.only(top: top - gap),
      child: Icon(data),
    );
    BottomNavigationBarItem item(
      String label,
      IconData normal,
      IconData active,
    ) => BottomNavigationBarItem(
      label: label,
      icon: icon(normal),
      activeIcon: icon(active),
    );
    return ColoredBox(
      color: _t.surface,
      child: SafeArea(
        top: false,
        bottom: false, // CupertinoTabBar already includes the home indicator.
        child: CupertinoTheme(
          data: theme.copyWith(
            textTheme: theme.textTheme.copyWith(tabLabelTextStyle: labelStyle),
          ),
          child: CupertinoTabBar(
            currentIndex: tab,
            onTap: _go,
            height: top + iconSize + gap + labelHeight + 4,
            iconSize: iconSize,
            activeColor: _t.accent,
            inactiveColor: _t.muted,
            backgroundColor: _t.surface,
            items: [
              item(
                '灯光',
                CupertinoIcons.lightbulb,
                CupertinoIcons.lightbulb_fill,
              ),
              item(
                '设备',
                CupertinoIcons.rectangle_stack,
                CupertinoIcons.rectangle_stack_fill,
              ),
              item(
                '升级',
                CupertinoIcons.arrow_down_circle,
                CupertinoIcons.arrow_down_circle_fill,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _demo() => c.updatePreferences(c.preferences.mode, true);
}

PreferredSizeWidget _bar(
  BuildContext context,
  String title, {
  List<Widget> actions = const [],
}) {
  if (isCupertinoLayout(context)) {
    return CupertinoNavigationBar(
      backgroundColor: _t.canvas,
      border: null,
      middle: Text(title),
      trailing: actions.isEmpty
          ? null
          : Row(mainAxisSize: MainAxisSize.min, children: actions),
    );
  }
  return AppBar(title: Text(title), actions: actions);
}

Widget _iconButton(
  BuildContext context,
  String label,
  IconData icon,
  VoidCallback? onTap,
) {
  if (isCupertinoLayout(context)) {
    return Tooltip(
      message: label,
      child: CupertinoButton(
        padding: EdgeInsets.zero,
        onPressed: onTap,
        child: Icon(icon),
      ),
    );
  }
  return IconButton(tooltip: label, onPressed: onTap, icon: Icon(icon));
}

Future<T?> _choose<T>(
  BuildContext context,
  String title,
  List<(T, String, String)> choices, {
  T? selected,
}) {
  if (isCupertinoLayout(context)) {
    return showCupertinoModalPopup<T>(
      context: context,
      builder: (ctx) => CupertinoActionSheet(
        title: Text(title),
        actions: [
          for (final (key, label, detail) in choices)
            CupertinoActionSheetAction(
              isDefaultAction: key == selected,
              onPressed: () => Navigator.pop(ctx, key),
              child: Column(children: [Text(label), Caption(detail)]),
            ),
        ],
        cancelButton: CupertinoActionSheetAction(
          onPressed: () => Navigator.pop(ctx),
          child: const Text('取消'),
        ),
      ),
    );
  }
  return showModalBottomSheet<T>(
    context: context,
    showDragHandle: true,
    useSafeArea: true,
    builder: (ctx) => SafeArea(
      top: false,
      child: ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.fromLTRB(8, 0, 8, 16),
        children: [
          ListTile(
            title: Text(title, style: _t.type(20, weight: FontWeight.w600)),
          ),
          for (final (key, label, detail) in choices)
            ListTile(
              selected: key == selected,
              title: Text(label),
              subtitle: Text(detail),
              trailing: key == selected
                  ? const Icon(Icons.check_rounded)
                  : null,
              onTap: () => Navigator.pop(ctx, key),
            ),
        ],
      ),
    ),
  );
}

class _OperationError extends StatefulWidget {
  const _OperationError(this.message, {required super.key});
  final String message;

  @override
  State<_OperationError> createState() => _OperationErrorState();
}

class _OperationErrorState extends State<_OperationError> {
  @override
  void initState() {
    super.initState();
    // Reveal a new error once. Polls must not interrupt a user's next edit.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || ModalRoute.isCurrentOf(context) != true) return;
      Scrollable.ensureVisible(
        context,
        alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtStart,
        duration: MediaQuery.disableAnimationsOf(context)
            ? Duration.zero
            : const Duration(milliseconds: 220),
        curve: Curves.easeOut,
      );
    });
  }

  @override
  Widget build(BuildContext context) => Semantics(
    liveRegion: true,
    child: Notice('操作提示', widget.message, tone: Tone.error),
  );
}

class _PageBody extends StatelessWidget {
  const _PageBody({super.key, required this.children, this.centered = false});
  final List<Widget> children;
  final bool centered;
  @override
  Widget build(BuildContext context) => SafeArea(
    top: false,
    child: Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 600),
        child: LayoutBuilder(
          builder: (_, size) => SingleChildScrollView(
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
            child: ConstrainedBox(
              constraints: BoxConstraints(
                minWidth: size.maxWidth - 32,
                minHeight: math.max(0, size.maxHeight - 36),
              ),
              child: Column(
                mainAxisAlignment: centered
                    ? MainAxisAlignment.center
                    : MainAxisAlignment.start,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: children,
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

class _AddActions extends StatelessWidget {
  const _AddActions(this.c, this.onAdd);
  final LampController c;
  final ValueChanged<LinkMode> onAdd;
  @override
  Widget build(BuildContext context) {
    final mode = c.preferences.mode;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (mode != LinkMode.lan)
          DeskButton(
            '扫描蓝牙灯具',
            primary: true,
            icon: const Icon(Icons.bluetooth_searching_rounded, size: 21),
            onPressed: c.busy ? null : () => onAdd(LinkMode.ble),
          ),
        if (mode == LinkMode.automatic) const SizedBox(height: 12),
        if (mode != LinkMode.ble)
          DeskButton(
            '添加局域网灯具',
            primary: mode == LinkMode.lan,
            icon: Icon(
              isCupertinoLayout(context)
                  ? CupertinoIcons.wifi
                  : Icons.wifi_rounded,
              size: 21,
            ),
            onPressed: c.busy ? null : () => onAdd(LinkMode.lan),
          ),
      ],
    );
  }
}

typedef _Details = void Function([DeviceSetting? section]);

class _Devices extends StatelessWidget {
  const _Devices(
    this.c, {
    required this.onRemove,
    required this.onAdd,
    required this.details,
  });
  final LampController c;
  final ValueChanged<DesktopLamp> onRemove;
  final ValueChanged<LinkMode> onAdd;
  final _Details details;

  @override
  Widget build(BuildContext context) {
    final d = c.current;
    final ios = isCupertinoLayout(context);
    final lamps = c.visibleLamps;
    Widget row(String label, IconData icon, [DeviceSetting? section]) =>
        ListTile(
          enabled: !c.busy,
          leading: Icon(icon, color: _t.accent),
          title: Text(label),
          trailing: Icon(
            ios ? CupertinoIcons.chevron_right : Icons.chevron_right_rounded,
            size: ios ? 18 : 24,
          ),
          onTap: () => details(section),
        );
    return _PageBody(
      children: [
        if (lamps.isEmpty) ...[
          const Notice('还没有灯具', '通过蓝牙配对，或在同一 Wi-Fi 网络下添加灯具。'),
          const SizedBox(height: 20),
        ],
        for (final lamp in lamps)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Material(
              borderRadius: BorderRadius.circular(16),
              clipBehavior: Clip.antiAlias,
              color: lamp == d ? _t.accentSoft : _t.surface,
              child: ListTile(
                enabled: !c.busy,
                selected: lamp == d,
                leading: lamp == d
                    ? const Icon(Icons.check_circle_rounded)
                    : const LampIcon(size: 24),
                title: Text(lamp.name),
                subtitle: lampListStatus(c, lamp),
                trailing: lamp.demo
                    ? null
                    : _iconButton(
                        context,
                        '移除连接',
                        ios
                            ? CupertinoIcons.minus_circle
                            : Icons.remove_circle_outline,
                        c.busy ? null : () => onRemove(lamp),
                      ),
                onTap: () => c.select(lamp),
              ),
            ),
          ),
        if (d != null) ...[
          if (c.error != null) Notice('操作提示', c.error!, tone: Tone.error),
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 12, 4, 10),
            child: Text(
              '设备设置',
              style: _t.type(15, color: _t.secondary, weight: FontWeight.w500),
            ),
          ),
          Material(
            borderRadius: BorderRadius.circular(18),
            clipBehavior: Clip.antiAlias,
            color: _t.surface,
            child: Column(
              children: [
                row(
                  '设备概览',
                  ios ? CupertinoIcons.info_circle : Icons.info_outline_rounded,
                ),
                const Divider(height: 1, indent: 56),
                for (final section in DeviceSetting.values)
                  row(section.label, switch (section) {
                    DeviceSetting.general =>
                      ios ? CupertinoIcons.gear : Icons.tune_rounded,
                    DeviceSetting.network =>
                      ios ? CupertinoIcons.wifi : Icons.wifi_rounded,
                    DeviceSetting.bluetooth => Icons.bluetooth_rounded,
                    DeviceSetting.power =>
                      ios ? CupertinoIcons.bolt : Icons.bolt_rounded,
                    DeviceSetting.homeKit =>
                      ios ? CupertinoIcons.house : Icons.home_outlined,
                    DeviceSetting.firmware =>
                      ios
                          ? CupertinoIcons.arrow_down_circle
                          : Icons.system_update_alt_rounded,
                  }, section),
              ],
            ),
          ),
          const SizedBox(height: 20),
        ],
        if (!c.preferences.demo)
          _AddActions(c, onAdd)
        else
          DeskButton(
            '退出模拟设备',
            onPressed: c.busy
                ? null
                : () => c.updatePreferences(c.preferences.mode, false),
          ),
      ],
    );
  }
}

class _Preferences extends StatelessWidget {
  const _Preferences(this.c);
  final LampController c;
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: c,
    builder: (context, _) {
      final p = c.preferences;
      final ios = isCupertinoLayout(context);
      return Scaffold(
        appBar: _bar(context, '本机设置'),
        body: _PageBody(
          children: [
            Text('连接方式', style: _t.type(16, weight: FontWeight.w600)),
            const SizedBox(height: 12),
            Material(
              color: _t.surface,
              borderRadius: BorderRadius.circular(16),
              clipBehavior: Clip.antiAlias,
              child: Column(
                children: [
                  for (final mode in LinkMode.values)
                    ListTile(
                      enabled: !c.busy,
                      selected: mode == p.mode,
                      title: Text(mode.label),
                      trailing: mode == p.mode
                          ? Icon(
                              ios
                                  ? CupertinoIcons.check_mark
                                  : Icons.check_rounded,
                            )
                          : null,
                      onTap: () => c.updatePreferences(mode, p.demo),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 10),
            const Caption('自动模式优先使用局域网。局域网不可用时，使用同一盏灯已配对的蓝牙连接，恢复后自动切回。'),
            const SizedBox(height: 24),
            SwitchListTile.adaptive(
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
              ),
              tileColor: _t.surface,
              value: p.demo,
              title: const Text('模拟设备'),
              subtitle: const Caption('体验控灯和设备管理，不连接实灯。'),
              onChanged: c.busy
                  ? null
                  : (value) => c.updatePreferences(p.mode, value),
            ),
            if (c.error case final message?) ...[
              const SizedBox(height: 16),
              Notice('操作提示', message, tone: Tone.error),
            ],
          ],
        ),
      );
    },
  );
}
