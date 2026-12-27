import 'dart:async';
import 'dart:io';

import 'package:flutter/gestures.dart';
// Keep compatibility with Flutter releases bundling Material.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'ble_views.dart';
import 'design.dart';
import 'desktop_controls.dart';
import 'lamp_connection.dart';
import 'lamp_controller.dart';
import 'management_sections.dart';
import 'quick_pairing.dart';

enum DevicePage {
  overview('设备概览'),
  settings('设备设置'),
  preferences('本机设置');

  const DevicePage(this.label);
  final String label;
}

enum DeviceSetting {
  general('通用'),
  network('网络'),
  bluetooth('蓝牙'),
  power('功率与亮度'),
  homeKit('智能家居'),
  firmware('固件更新');

  const DeviceSetting(this.label);
  final String label;
}

class ManagementWindow extends StatefulWidget {
  const ManagementWindow({
    super.key,
    required this.controller,
    this.initialPage = DevicePage.overview,
    required this.onQuick,
    required this.windowAction,
  });
  final LampController controller;
  final DevicePage initialPage;
  final VoidCallback onQuick;
  final ValueChanged<String> windowAction;

  @override
  ManagementWindowState createState() => ManagementWindowState();
}

class ManagementWindowState extends State<ManagementWindow> {
  final _navigatorKey = GlobalKey<NavigatorState>();
  final _viewKey = GlobalKey<_ManagementViewState>();

  void openPreferences() {
    _navigatorKey.currentState?.popUntil((route) => route.isFirst);
    _viewKey.currentState?._go(DevicePage.preferences);
  }

  @override
  Widget build(BuildContext context) => HeroControllerScope.none(
    child: Navigator(
      key: _navigatorKey,
      onGenerateRoute: (_) => PageRouteBuilder<void>(
        transitionDuration: Duration.zero,
        reverseTransitionDuration: Duration.zero,
        pageBuilder: (_, _, _) => CallbackShortcuts(
          bindings: {
            const SingleActivator(LogicalKeyboardKey.escape): () =>
                widget.onQuick(),
          },
          child: Focus(
            autofocus: true,
            child: ListenableBuilder(
              listenable: widget.controller,
              builder: (_, _) => _ManagementView(
                key: _viewKey,
                controller: widget.controller,
                initialPage: widget.initialPage,
                onQuick: widget.onQuick,
                windowAction: widget.windowAction,
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

class _ManagementView extends StatefulWidget {
  const _ManagementView({
    super.key,
    required this.controller,
    required this.initialPage,
    required this.onQuick,
    required this.windowAction,
  });
  final LampController controller;
  final DevicePage initialPage;
  final VoidCallback onQuick;
  final ValueChanged<String> windowAction;

  @override
  State<_ManagementView> createState() => _ManagementViewState();
}

class _ManagementViewState extends State<_ManagementView>
    with SingleTickerProviderStateMixin {
  static const double _headerHeight = 40;
  static const double _sidebarWidth = 192;
  static const _lampPages = [DevicePage.overview, DevicePage.settings];

  late DevicePage _page;
  DeviceSetting _section = DeviceSetting.general;
  late final TabController _tabs;

  @override
  void initState() {
    super.initState();
    _page = widget.initialPage;
    if (_page == DevicePage.settings &&
        widget.controller.current?.powerUnset == true) {
      _section = DeviceSetting.power;
    }
    _tabs = TabController(
      length: _lampPages.length,
      initialIndex: _page == DevicePage.preferences
          ? 0
          : _lampPages.indexOf(_page),
      vsync: this,
    );
  }

  @override
  void dispose() {
    _tabs.dispose();
    super.dispose();
  }

  void _setPage(
    DevicePage page, [
    DeviceSetting section = DeviceSetting.general,
  ]) {
    if (page == _page && section == _section) return;
    setState(() {
      _page = page;
      _section = section;
    });
    if (page != DevicePage.preferences) {
      _tabs.animateTo(_lampPages.indexOf(page));
    }
  }

  void _go(DevicePage page, [DeviceSetting section = DeviceSetting.general]) {
    _setPage(page, section);
    if (page != DevicePage.preferences) {
      unawaited(widget.controller.refresh(details: true));
    }
  }

  Future<void> _addBle() async {
    if (await showBlePicker(context, widget.controller) && mounted) {
      _setPage(DevicePage.overview);
    }
  }

  Future<void> _add() async {
    final controller = widget.controller;
    if (controller.bleOnly) return _addBle();
    final device = await showDialog<Object>(
      context: context,
      useRootNavigator: false,
      builder: (_) => _AddDialog(controller),
    );
    if (mounted && device == LinkMode.ble) return _addBle();
    if (device is! DesktopLamp) return;
    if (!mounted) {
      if (!device.demo && !controller.devices.contains(device)) {
        device.session?.close();
      }
      return;
    }
    if (!device.requiresLogin) {
      if (await widget.controller.activate(device) && mounted) {
        _go(DevicePage.settings, DeviceSetting.network);
      }
    } else if (device.signedIn && !device.demo) {
      if (await widget.controller.activate(device) && mounted) {
        _go(DevicePage.overview);
      }
    } else {
      final connected = await showLampLogin(context, controller, device);
      if (!connected &&
          !device.demo &&
          !widget.controller.devices.contains(device)) {
        device.session?.close();
      }
      if (connected && mounted) {
        _go(
          device.powerUnset ? DevicePage.settings : DevicePage.overview,
          DeviceSetting.power,
        );
      }
    }
  }

  Future<void> _confirmRemove(DesktopLamp lamp) async {
    if (lamp.demo || widget.controller.busy || !mounted) return;
    // Keep the exact route chosen in the dialog even if LAN recovers while
    // it is open and the sidebar starts showing a different connection.
    final routes = widget.controller.routesFor(lamp);
    final merged = routes.length > 1;
    final sharesPassword = widget.controller.sharesCredential(lamp);
    final hostname = lamp.status['hostname']?.toString();
    final identity = [
      lamp.name,
      if (merged)
        lamp.macAddress!
      else ...[
        lamp.address,
        if (hostname != null && hostname.isNotEmpty && hostname != lamp.address)
          hostname,
      ],
    ].join(' · ');
    final device = await showDialog<DesktopLamp>(
      context: context,
      useRootNavigator: false,
      builder: (context) => AlertDialog(
        title: Text(merged ? '移除连接' : '移除灯具'),
        scrollable: true,
        content: SizedBox(
          width: 380,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Caption(identity),
              const SizedBox(height: 8),
              if (merged) ...[
                const Text('选择要从本机移除的连接。其余连接、已保存的管理密码和灯具配置会保留。'),
                for (final route in routes) ...[
                  const Divider(height: 24),
                  Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(route.address),
                            Caption(
                              route.isBle ? '断开蓝牙，保留系统配对记录。' : '移除此局域网地址。',
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 12),
                      DeskButton(
                        route.isBle ? '移除蓝牙连接' : '移除 LAN 连接',
                        danger: true,
                        onPressed: () => Navigator.pop(context, route),
                      ),
                    ],
                  ),
                ],
              ] else
                Notice(
                  '仅从本机列表移除',
                  sharesPassword
                      ? '其他连接和已保存的管理密码将保留。'
                      : '此操作将移除灯具并清除本机保存的管理密码。系统蓝牙配对和灯具配置将保留。',
                  tone: Tone.warning,
                ),
            ],
          ),
        ),
        actions: [
          DeskButton('取消', onPressed: () => Navigator.pop(context)),
          if (!merged)
            DeskButton(
              '确认移除',
              danger: true,
              onPressed: () => Navigator.pop(context, lamp),
            ),
        ],
      ),
    );
    if (device == null || !mounted) return;
    final wasCurrent = widget.controller.current == device;
    final removed = await widget.controller.remove(device);
    if (!mounted ||
        !removed ||
        !wasCurrent ||
        _page == DevicePage.preferences) {
      return;
    }
    final next = widget.controller.current;
    if (next == null || next.isBle || next.requiresLogin) {
      _setPage(DevicePage.overview);
    } else {
      _setPage(DevicePage.settings, DeviceSetting.network);
    }
  }

  @override
  Widget build(BuildContext context) {
    const t = DeskTokens();
    final controller = widget.controller;
    final device = controller.current;
    return Material(
      color: t.canvas,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _sidebar(t, controller),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _header(t, controller),
                if (device != null && _page != DevicePage.preferences)
                  _lampTabs(t),
                if (device != null && _page == DevicePage.settings)
                  _settingsBar(),
                Expanded(
                  child: SingleChildScrollView(
                    // The selected page belongs to the lamp across handoffs.
                    key: _page == DevicePage.settings
                        ? ValueKey((
                            device?.deviceId ?? device?.address,
                            _section,
                          ))
                        : ValueKey((
                            _page == DevicePage.preferences
                                ? null
                                : device?.deviceId ?? device?.address,
                            _page,
                          )),
                    padding: const EdgeInsets.fromLTRB(20, 16, 20, 16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (_page != DevicePage.preferences &&
                            controller.error != null) ...[
                          Notice('操作提示', controller.error!, tone: Tone.error),
                          const SizedBox(height: 8),
                        ],
                        _pageBody(controller, device),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _lampTabs(DeskTokens t) => TabBar(
    controller: _tabs,
    isScrollable: true,
    tabAlignment: TabAlignment.start,
    padding: const EdgeInsets.symmetric(horizontal: 8),
    labelPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
    labelStyle: t.type(12, weight: FontWeight.w600),
    unselectedLabelStyle: t.type(12),
    labelColor: t.accent,
    unselectedLabelColor: t.secondary,
    indicatorColor: t.accent,
    indicatorSize: TabBarIndicatorSize.label,
    indicatorWeight: 2,
    indicatorAnimation: TabIndicatorAnimation.linear,
    dividerColor: t.border,
    onTap: (index) => _go(_lampPages[index]),
    tabs: [
      for (final page in _lampPages)
        Text(page.label, key: ValueKey(page), softWrap: false),
    ],
  );

  Widget _settingsBar() => Padding(
    padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
    child: Wrap(
      spacing: 6,
      runSpacing: 4,
      children: [
        for (final section in DeviceSetting.values)
          Semantics(
            selected: section == _section,
            child: Padding(
              // Match the horizontal insets of the two DeskButton styles.
              padding: EdgeInsets.symmetric(
                horizontal: section == _section ? 0 : 4,
              ),
              child: DeskButton(
                section.label,
                key: ValueKey(section),
                accent: section == _section,
                quiet: section != _section,
                onPressed: () => _go(DevicePage.settings, section),
              ),
            ),
          ),
      ],
    ),
  );

  Widget _sidebar(DeskTokens t, LampController controller) {
    final lamps = controller.visibleLamps;
    final hasDevices = lamps.isNotEmpty;
    final heading = Row(
      children: [
        Expanded(
          child: Text(
            '我的灯具 (${lamps.length})',
            style: t.type(11, color: t.secondary, weight: FontWeight.w600),
          ),
        ),
        DeskButton(
          '添加灯具',
          height: 24,
          icon: const Icon(Icons.add_rounded, size: 14),
          onPressed: controller.busy ? null : _add,
        ),
      ],
    );
    Widget devices({required bool scrollable}) => ListView.separated(
      primary: false,
      shrinkWrap: !scrollable,
      physics: scrollable ? null : const NeverScrollableScrollPhysics(),
      itemCount: lamps.length,
      separatorBuilder: (_, _) => const SizedBox(height: 4),
      itemBuilder: (context, index) {
        final device = lamps[index];
        return _LampListItem(
          key: ValueKey(device.macAddress ?? device.address),
          device: device,
          status: lampListStatus(controller, device),
          selected:
              controller.current == device && _page != DevicePage.preferences,
          busy: controller.busy,
          onSelect: () {
            controller.select(device);
            if (device.isBle || device.requiresLogin) {
              _go(DevicePage.overview);
            } else {
              _go(DevicePage.settings, DeviceSetting.network);
            }
          },
          onRemove: () => unawaited(_confirmRemove(device)),
          onOpenPreferences: () => _go(DevicePage.preferences),
        );
      },
    );
    final preferences = _preferencesButton(t);
    return Container(
      width: _sidebarWidth,
      decoration: BoxDecoration(
        color: t.surface,
        border: Border(right: BorderSide(color: t.border)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _WindowDragArea(
            onDrag: () => widget.windowAction('drag'),
            onDoubleTap: () => widget.windowAction('maximize'),
            child: const SizedBox(height: _headerHeight),
          ),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(11, 10, 11, 12),
              child: LayoutBuilder(
                builder: (context, size) {
                  final scale = MediaQuery.textScalerOf(context).scale(12) / 12;
                  if (size.maxHeight < 150 * scale) {
                    return SingleChildScrollView(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          heading,
                          const SizedBox(height: 6),
                          // On unusually short windows, keep the navigation
                          // reachable without two scrolling regions.
                          if (hasDevices) devices(scrollable: false),
                          const SizedBox(height: 14),
                          preferences,
                        ],
                      ),
                    );
                  }
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      heading,
                      const SizedBox(height: 6),
                      if (hasDevices)
                        Expanded(child: devices(scrollable: true))
                      else
                        const Spacer(),
                      const SizedBox(height: 8),
                      Divider(height: 1, color: t.border),
                      const SizedBox(height: 7),
                      preferences,
                    ],
                  );
                },
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _preferencesButton(DeskTokens t) {
    const page = DevicePage.preferences;
    final selected = _page == page;
    final color = selected ? t.accent : t.secondary;
    final radius = BorderRadius.circular(6);
    return Semantics(
      key: ValueKey(page),
      button: true,
      selected: selected,
      child: Material(
        color: selected ? t.accentSoft : Colors.transparent,
        borderRadius: radius,
        child: InkWell(
          borderRadius: radius,
          onTap: () => _go(page),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 30),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Row(
                children: [
                  Icon(Icons.tune_rounded, size: 14, color: color),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Wrap(
                      alignment: WrapAlignment.spaceBetween,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: 8,
                      children: [
                        Text(
                          page.label,
                          style: t.type(
                            12,
                            color: color,
                            weight: selected
                                ? FontWeight.w600
                                : FontWeight.w400,
                          ),
                        ),
                        if (appBuildName case final version?)
                          Text(
                            'v$version',
                            semanticsLabel: '应用版本 $version',
                            style: t.type(
                              11,
                              color: selected ? t.secondary : t.muted,
                              mono: true,
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _header(DeskTokens t, LampController controller) {
    final title = _page == DevicePage.preferences
        ? DevicePage.preferences.label
        : controller.current?.name ?? '设备管理';
    return Container(
      height: _headerHeight,
      decoration: BoxDecoration(
        color: t.surface,
        border: Border(bottom: BorderSide(color: t.border)),
      ),
      child: Stack(
        children: [
          Positioned.fill(
            child: _WindowDragArea(
              onDrag: () => widget.windowAction('drag'),
              onDoubleTap: () => widget.windowAction('maximize'),
            ),
          ),
          Positioned.fill(
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                20,
                0,
                Platform.isWindows ? 4 : 16,
                0,
              ),
              child: Row(
                children: [
                  Expanded(
                    child: IgnorePointer(
                      child: Semantics(
                        header: true,
                        child: Text(
                          title,
                          key: const ValueKey('management-title'),
                          overflow: TextOverflow.ellipsis,
                          maxLines: 1,
                          style: t.type(13, weight: FontWeight.w600),
                        ),
                      ),
                    ),
                  ),
                  if (_page != DevicePage.preferences &&
                      controller.current != null)
                    Flexible(
                      child: Align(
                        alignment: Alignment.centerRight,
                        child: IgnorePointer(
                          child: DeskStatus(
                            controller.linkLabel,
                            tone: linkTone(controller),
                          ),
                        ),
                      ),
                    ),
                  if (Platform.isWindows) ...[
                    const SizedBox(width: 6),
                    for (final (icon, tip) in const [
                      ('minimize', '最小化'),
                      ('maximize', '最大化／还原'),
                      ('close', '关闭管理窗口'),
                    ])
                      IconButton(
                        tooltip: tip,
                        onPressed: () => widget.windowAction(icon),
                        icon: Glyph(icon, themed: true),
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints.tightFor(
                          width: 28,
                          height: 28,
                        ),
                      ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _pageBody(LampController controller, DesktopLamp? device) {
    if (_page == DevicePage.preferences) {
      return Align(
        alignment: Alignment.topLeft,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: DesktopPreferencesForm.local(controller),
        ),
      );
    }
    if (device == null) {
      return DeskCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('我的灯具'),
            Caption(switch (controller.preferences.mode) {
              LinkMode.ble => '打开本机蓝牙，扫描附近的玄晖灯具。',
              LinkMode.automatic => '在局域网中添加玄晖，或扫描附近的蓝牙灯具。',
              LinkMode.lan => '添加同一局域网中的玄晖，或先连接未配网灯具的热点。',
            }),
            const SizedBox(height: 8),
            DeskButton(
              '添加灯具',
              primary: true,
              onPressed: controller.busy ? null : _add,
            ),
          ],
        ),
      );
    }
    return LampDetails(
      controller,
      section: _page == DevicePage.overview ? null : _section,
      onQuick: widget.onQuick,
      onReconnected: () => _go(DevicePage.overview),
    );
  }
}

/// One set of capability checks and editors for the desktop tabs and
/// mobile detail routes. A null section shows the overview.
class LampDetails extends StatelessWidget {
  const LampDetails(
    this.controller, {
    super.key,
    required this.section,
    required this.onQuick,
    required this.onReconnected,
  });
  final LampController controller;
  final DeviceSetting? section;
  final VoidCallback onQuick;
  final VoidCallback onReconnected;

  Future<void> _pairLan(BuildContext context, DesktopLamp source) async {
    final c = controller;
    final target = await c.identifyPairedLan(source);
    if (target == null) return;
    try {
      if (!context.mounted || c.current != source) return;
      if (target.signedIn) {
        await c.activate(target);
      } else {
        await showLampLogin(context, controller, target);
      }
    } finally {
      if (!c.devices.contains(target)) target.session?.close();
    }
  }

  Widget _withLanShortcut(
    BuildContext context,
    DesktopLamp source,
    Widget child,
  ) {
    final c = controller;
    if (section != DeviceSetting.network ||
        !source.isBle ||
        !c.canPairOtherRoute(source)) {
      return child;
    }
    final disabled = source.status['lan_enabled'] == false;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DeskCard(
          child: QuickPairRow(
            c,
            hint: disabled
                ? '请先在「通用」中启用局域网管理。'
                : !source.configured
                ? '请先将灯具连接到 Wi-Fi，再添加本机的 LAN 连接。'
                : '请将本机和灯具连接到同一局域网。配对后优先使用 LAN。',
            onPair: disabled || !source.configured
                ? null
                : () => _pairLan(context, source),
          ),
        ),
        const SizedBox(height: 12),
        child,
      ],
    );
  }

  Future<void> _connectCurrent(
    BuildContext context, {
    bool afterWifiChange = false,
  }) async {
    if (controller.preferences.demo &&
        controller.preferences.mode == LinkMode.ble) {
      await controller.updatePreferences(
        LinkMode.lan,
        controller.preferences.demo,
      );
    }
    if (!context.mounted) return;
    final device = controller.current;
    if (device == null) return;
    if (device.isBle) {
      if (controller.connected) await controller.refreshManagement();
    } else {
      await controller.refresh(details: true);
      if (!context.mounted || controller.current != device) return;
      if (afterWifiChange &&
          !device.demo &&
          !device.online &&
          device.host.endsWith('.local') &&
          device.host != device.address) {
        final target = await controller.identify(
          device.host,
          expectedDeviceId: device.deviceId,
        );
        if (target == null) return;
        if (!context.mounted ||
            controller.current != device ||
            target.host != device.host) {
          if (!controller.devices.contains(target)) target.session?.close();
          return;
        }
        if (target.requiresLogin && !target.signedIn) {
          final ok = await showLampLogin(context, controller, target);
          if (!ok && !controller.devices.contains(target)) {
            target.session?.close();
          }
          if (ok && context.mounted) onReconnected();
        } else {
          await controller.activate(target);
        }
        return;
      }
      if (device.online && !device.signedIn && device.requiresLogin) {
        await showLampLogin(context, controller, device);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final device = controller.current;
    if (device == null) return const SizedBox.shrink();
    if (controller.missingRoute) {
      return DeskCard(
        child: sectionTitle(
          controller.lightMessage,
          trailing: DeskButton(
            '切换到自动模式',
            primary: true,
            onPressed: controller.busy
                ? null
                : () => controller.updatePreferences(LinkMode.automatic, false),
          ),
        ),
      );
    }
    Future<void> connect() async {
      if (!device.isBle) return _connectCurrent(context);
      if (context.mounted &&
          controller.current == device &&
          controller.supportsManagement) {
        await showLampLogin(context, controller, device);
      }
    }

    if (section == null) {
      return OverviewPage(controller, connect: connect);
    }
    final key = ValueKey(device.deviceId ?? device.address);
    final firstSetup =
        section == DeviceSetting.network &&
        !device.isBle &&
        !device.requiresLogin &&
        !controller.bleOnly;
    final editable =
        !firstSetup &&
        device.deviceId != null &&
        (section == DeviceSetting.general ||
            section == DeviceSetting.network ||
            section == DeviceSetting.power);
    if (!controller.adminAvailable &&
        !firstSetup &&
        section != DeviceSetting.firmware) {
      if (device.demo) {
        return DeskButton('切换至 LAN', onPressed: connect);
      }
      final login = _withLanShortcut(
        context,
        device,
        DeviceLoginCard(controller, device, connect: connect, title: '设备管理'),
      );
      if (editable &&
          device.isBle &&
          !device.bleBondLost &&
          !device.autoLoginPaused &&
          controller.reconnecting &&
          controller.preferences.mode == LinkMode.automatic &&
          controller.hasSavedOtherRoute(device)) {
        return _SettingsEditor(login, connecting: true);
      }
      return login;
    }
    final page = switch (section!) {
      DeviceSetting.general => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          DeviceNameCard(controller, key: ValueKey(('name', key.value))),
          if (controller.supportsManagement) ...[
            const SizedBox(height: 12),
            DeviceAccessCard(controller, key: ValueKey(device.address)),
          ],
        ],
      ),
      DeviceSetting.bluetooth =>
        device.status['ble'] == true
            ? PairingCard(
                controller,
                key: ValueKey(device.address),
                connection: BluetoothConnection(controller),
              )
            : const Notice('蓝牙暂不可用', '当前固件未提供蓝牙管理功能。'),
      DeviceSetting.power =>
        device.powerConfig == null
            ? const Notice('功率与亮度暂不可用', '当前固件未提供这项设备配置。')
            : PowerPage(controller, key: key, onQuick: onQuick),
      DeviceSetting.network => _withLanShortcut(
        context,
        device,
        NetworkPage(
          controller,
          key: key,
          onReconnect: () => _connectCurrent(context, afterWifiChange: true),
        ),
      ),
      DeviceSetting.homeKit =>
        device.status['homekit'] != true
            ? const Notice('智能家居暂不可用', '当前固件未提供 HomeKit 服务。')
            : HomeKitPage(controller, key: key),
      DeviceSetting.firmware => FirmwarePage(
        controller,
        key: key,
        connect: connect,
      ),
    };
    return editable ? _SettingsEditor(page) : page;
  }
}

// The surrounding scroll view is keyed by full MAC and settings section.
// Keep only its last authorized editor while the fallback link opens. A
// failed login, a different lamp or leaving this section disposes the draft.
class _SettingsEditor extends StatefulWidget {
  const _SettingsEditor(this.child, {this.connecting = false});
  final Widget child;
  final bool connecting;

  @override
  State<_SettingsEditor> createState() => _SettingsEditorState();
}

class _SettingsEditorState extends State<_SettingsEditor> {
  Widget? _draft;

  @override
  void didUpdateWidget(_SettingsEditor oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.connecting) {
      _draft = null;
    } else if (!oldWidget.connecting) {
      _draft = oldWidget.child;
    }
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Visibility(
        visible: _draft == null,
        maintainState: true,
        child: _draft ?? widget.child,
      ),
      if (_draft != null) widget.child,
    ],
  );
}

class _WindowDragArea extends StatefulWidget {
  const _WindowDragArea({
    required this.onDrag,
    required this.onDoubleTap,
    this.child,
  });

  final VoidCallback onDrag;
  final VoidCallback onDoubleTap;
  final Widget? child;

  @override
  State<_WindowDragArea> createState() => _WindowDragAreaState();
}

class _WindowDragAreaState extends State<_WindowDragArea> {
  static const double _dragThreshold = 3;

  Offset? _downPosition;
  bool _dragTriggered = false;

  @override
  Widget build(BuildContext context) {
    return Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: (event) {
        if (event.buttons & kPrimaryMouseButton != 0) {
          _downPosition = event.position;
          _dragTriggered = false;
        }
      },
      onPointerMove: (event) {
        final origin = _downPosition;
        if (origin == null ||
            _dragTriggered ||
            event.buttons & kPrimaryMouseButton == 0) {
          return;
        }
        if ((event.position - origin).distance >= _dragThreshold) {
          _dragTriggered = true;
          _downPosition = null;
          widget.onDrag();
        }
      },
      onPointerUp: (_) {
        _downPosition = null;
        _dragTriggered = false;
      },
      onPointerCancel: (_) {
        _downPosition = null;
        _dragTriggered = false;
      },
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onDoubleTap: widget.onDoubleTap,
        child: widget.child ?? const SizedBox.expand(),
      ),
    );
  }
}

class _LampListItem extends StatefulWidget {
  const _LampListItem({
    super.key,
    required this.device,
    required this.status,
    required this.selected,
    required this.busy,
    required this.onSelect,
    required this.onRemove,
    required this.onOpenPreferences,
  });

  final DesktopLamp device;
  final Widget status;
  final bool selected;
  final bool busy;
  final VoidCallback onSelect;
  final VoidCallback onRemove;
  final VoidCallback onOpenPreferences;

  @override
  State<_LampListItem> createState() => _LampListItemState();
}

class _LampListItemState extends State<_LampListItem> {
  bool _hovered = false;
  bool _closeHovered = false;

  @override
  void didUpdateWidget(covariant _LampListItem oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.busy || widget.device.demo) {
      _closeHovered = false;
    }
  }

  Future<void> _showContextMenu(Offset globalPosition) async {
    if (widget.busy || !mounted) return;
    final overlay =
        Overlay.of(context).context.findRenderObject() as RenderBox?;
    if (overlay == null) return;
    const t = DeskTokens();
    final errorTone = t.tone(Tone.error);
    final localPosition = overlay.globalToLocal(globalPosition);
    final position = RelativeRect.fromRect(
      localPosition & Size.zero,
      Offset.zero & overlay.size,
    );
    final action = await showMenu<String>(
      context: context,
      position: position,
      useRootNavigator: false,
      items: widget.device.demo
          ? [
              PopupMenuItem<String>(
                enabled: false,
                height: 28,
                child: Text('模拟灯具不可单独移除', style: t.type(11, color: t.muted)),
              ),
              PopupMenuItem<String>(
                value: 'preferences',
                height: 30,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Glyph('monitor', themed: true),
                    const SizedBox(width: 8),
                    Text('前往本机设置关闭模拟', style: t.type(12)),
                  ],
                ),
              ),
            ]
          : [
              PopupMenuItem<String>(
                value: 'remove',
                height: 30,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Glyph('close', themed: true, tint: errorTone.foreground),
                    const SizedBox(width: 8),
                    Text(
                      '从本机移除',
                      style: t.type(12, color: errorTone.foreground),
                    ),
                  ],
                ),
              ),
            ],
    );
    if (!mounted) return;
    if (action == 'remove') {
      widget.onRemove();
    } else if (action == 'preferences') {
      widget.onOpenPreferences();
    }
  }

  @override
  Widget build(BuildContext context) {
    const t = DeskTokens();
    final device = widget.device;
    final selected = widget.selected;
    final errorTone = t.tone(Tone.error);
    final showRemove = _hovered && !device.demo && !widget.busy;
    final radius = BorderRadius.circular(8);
    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() {
        _hovered = false;
        _closeHovered = false;
      }),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onSecondaryTapUp: widget.busy
            ? null
            : (details) => unawaited(_showContextMenu(details.globalPosition)),
        child: Material(
          color: selected ? t.accentSoft : t.subtle,
          borderRadius: radius,
          child: Semantics(
            selected: selected,
            button: true,
            enabled: !widget.busy,
            child: InkWell(
              onTap: widget.busy ? null : widget.onSelect,
              borderRadius: radius,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 44),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 7,
                    vertical: 4,
                  ),
                  child: Row(
                    children: [
                      Container(
                        width: 26,
                        height: 26,
                        decoration: BoxDecoration(
                          color: t.control,
                          borderRadius: BorderRadius.circular(7),
                        ),
                        alignment: Alignment.center,
                        child: LampIcon(size: 16, color: t.secondary),
                      ),
                      const SizedBox(width: 7),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              device.name,
                              overflow: TextOverflow.ellipsis,
                              maxLines: 1,
                              style: t.type(12, weight: FontWeight.w600),
                            ),
                            widget.status,
                          ],
                        ),
                      ),
                      if (showRemove)
                        MouseRegion(
                          onEnter: (_) => setState(() => _closeHovered = true),
                          onExit: (_) => setState(() => _closeHovered = false),
                          child: Tooltip(
                            message: '移除灯具',
                            child: Semantics(
                              button: true,
                              label: '移除 ${device.name}',
                              child: InkWell(
                                borderRadius: BorderRadius.circular(6),
                                onTap: widget.onRemove,
                                child: Container(
                                  width: 22,
                                  height: 26,
                                  alignment: Alignment.center,
                                  decoration: _closeHovered
                                      ? t.box(
                                          color: errorTone.background,
                                          radius: 6,
                                        )
                                      : null,
                                  child: Icon(
                                    Icons.close_rounded,
                                    size: 14,
                                    color: _closeHovered
                                        ? errorTone.foreground
                                        : t.secondary,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

Future<DesktopLamp?> showLanPicker(
  BuildContext context,
  LampController controller,
) => showDialog<DesktopLamp>(
  context: context,
  builder: (_) => _AddDialog(controller),
);

class _AddDialog extends StatefulWidget {
  const _AddDialog(this.controller);
  final LampController controller;
  @override
  State<_AddDialog> createState() => _AddDialogState();
}

class _AddDialogState extends State<_AddDialog> {
  final _address = TextEditingController();
  List<SavedLamp> _found = [];
  bool _scanning = false;
  bool _connecting = false;
  String? _scanError;
  String? _error;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_scan());
    });
  }

  @override
  void dispose() {
    _address.dispose();
    super.dispose();
  }

  Future<void> _scan() async {
    if (_scanning) return;
    setState(() {
      _scanning = true;
      _scanError = null;
    });
    try {
      final devices = widget.controller.preferences.demo
          ? [
              const SavedLamp(
                '玄晖 · 新发现灯具 (XH-HUB-01)',
                'xuanhui-hub-a1b2.local',
              ),
            ]
          : await widget.controller.discoverLan();
      if (mounted) setState(() => _found = devices);
    } catch (error) {
      if (mounted) {
        setState(
          () => _scanError =
              error is PlatformException && error.code == 'local_network_denied'
              ? '请在系统设置中允许「玄晖控制台」访问本地网络，再重新扫描。'
              : '当前网络环境暂不支持自动发现，请直接手动输入主机名或 IP 地址。',
        );
      }
    } finally {
      if (mounted) setState(() => _scanning = false);
    }
  }

  Future<void> _connect() async {
    if (_address.text.trim().isEmpty) {
      setState(() => _error = '请选择发现的设备或输入地址');
      return;
    }
    setState(() {
      _connecting = true;
      _error = null;
    });
    final result = await widget.controller.identify(_address.text);
    if (!mounted) {
      if (result != null &&
          !result.demo &&
          !widget.controller.devices.contains(result)) {
        result.session?.close();
      }
      return;
    }
    if (result != null) {
      Navigator.pop(context, result);
      return;
    }
    setState(() {
      _connecting = false;
      _error = widget.controller.error ?? '连接失败';
    });
  }

  @override
  Widget build(BuildContext context) {
    const t = DeskTokens();
    final mobile = isMobileLayout(context);
    return AlertDialog(
      scrollable: true,
      shape: mobile
          ? null
          : RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(10),
              side: BorderSide(color: t.accent),
            ),
      title: mobile
          ? const Text('添加局域网灯具')
          : Row(
              children: [
                Expanded(
                  child: Text(
                    '添加玄晖灯具',
                    style: t.type(15, weight: FontWeight.w700),
                  ),
                ),
                DeskButton(
                  _scanning ? '正在扫描…' : '重新扫描局域网',
                  quiet: true,
                  accent: true,
                  icon: const Glyph('refresh'),
                  onPressed: _scanning || _connecting ? null : _scan,
                ),
              ],
            ),
      content: SizedBox(
        width: 440,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (mobile)
              sectionTitle(
                '附近的灯具',
                trailing: DeskButton(
                  _scanning ? '正在扫描…' : '重新扫描',
                  quiet: true,
                  accent: true,
                  onPressed: _scanning || _connecting ? null : _scan,
                ),
              )
            else
              const Caption('局域网发现（mDNS · XH-HUB-01）'),
            const SizedBox(height: 8),
            for (final device in _found) ...[
              InkWell(
                onTap: _connecting
                    ? null
                    : () => setState(() => _address.text = device.address),
                borderRadius: BorderRadius.circular(6),
                child: Container(
                  padding: const EdgeInsets.all(10),
                  decoration: t.box(
                    color: _address.text == device.address
                        ? t.accentSoft
                        : t.subtle,
                    stroke: _address.text == device.address
                        ? t.accent
                        : t.border,
                    radius: 6,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [Text(device.name), Caption(device.address)],
                  ),
                ),
              ),
              const SizedBox(height: 8),
            ],
            if (_scanError case final scanError?) ...[
              Notice('局域网自动发现不可用', scanError, tone: Tone.warning),
              const SizedBox(height: 8),
            ] else if (_found.isEmpty && !_scanning)
              const Caption('暂未发现灯具，可以手动输入地址。'),
            const SizedBox(height: 8),
            if (!mobile) fieldLabel('局域网主机名 / IP 地址'),
            TextField(
              controller: _address,
              enabled: !_connecting,
              autocorrect: false,
              onChanged: (_) => setState(() => _error = null),
              onSubmitted: (_) => _connecting ? null : unawaited(_connect()),
              keyboardType: TextInputType.url,
              textInputAction: TextInputAction.go,
              decoration: InputDecoration(
                labelText: mobile ? '主机名或 IP 地址' : null,
                hintText: 'xuanhui-hub-a1b2.local 或 IP 地址',
              ),
            ),
            const SizedBox(height: 4),
            const Caption('管理接口使用明文 HTTP，请在可信局域网中使用。'),
            if (_error case final error?) ...[
              const SizedBox(height: 8),
              Notice('无法连接灯具', error, tone: Tone.error),
            ],
          ],
        ),
      ),
      actions: [
        if (!mobile &&
            !widget.controller.preferences.demo &&
            widget.controller.preferences.mode == LinkMode.automatic)
          DeskButton(
            '扫描蓝牙',
            accent: true,
            icon: const Icon(Icons.bluetooth_searching_rounded, size: 15),
            onPressed: _connecting
                ? null
                : () => Navigator.pop(context, LinkMode.ble),
          ),
        DeskButton(
          '取消',
          onPressed: _connecting ? null : () => Navigator.pop(context),
        ),
        DeskButton(
          _connecting
              ? '正在连接…'
              : mobile
              ? '连接'
              : '连接并验证身份 →',
          primary: true,
          onPressed: _connecting ? null : _connect,
        ),
      ],
    );
  }
}

class _LoginDialog extends StatefulWidget {
  const _LoginDialog(this.controller, this.device);
  final LampController controller;
  final DesktopLamp device;
  @override
  State<_LoginDialog> createState() => _LoginDialogState();
}

class _LoginDialogState extends State<_LoginDialog> {
  final _password = TextEditingController();
  final _confirmation = TextEditingController();
  late final _adminSet = widget.device.status['admin_set'];
  bool get _create => widget.device.isBle && _adminSet == false;
  bool _remember = true;
  bool _saving = false;
  String? _error;
  @override
  void dispose() {
    _password.clear();
    _password.dispose();
    _confirmation.clear();
    _confirmation.dispose();
    super.dispose();
  }

  Future<void> _login() async {
    final c = widget.controller;
    final device = widget.device;
    // LAN can recover while the user is typing. Never submit a Bluetooth
    // password to another lamp or change a login into a first-time setup.
    if (device.isBle &&
        (c.current != device ||
            !c.supportsManagement ||
            device.status['admin_set'] != _adminSet)) {
      setState(() => _error = '连接或管理员状态已变化，请返回设备概览重试。');
      return;
    }
    if (_create && _password.text != _confirmation.text) {
      setState(() => _error = '两次输入的管理密码不一致');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    final ok = device.isBle
        ? await c.loginBleManager(_password.text, remember: _remember)
        : await c.activate(
            device,
            password: _password.text,
            remember: _remember,
          );
    if (!mounted) return;
    if (ok) {
      _password.clear();
      Navigator.pop(context, true);
      return;
    }
    setState(() {
      _saving = false;
      _error = widget.controller.error ?? '登录未完成';
    });
  }

  @override
  Widget build(BuildContext context) {
    final device = widget.device;
    final version = device.status['version']?.toString();
    final hostname = device.status['hostname']?.toString();
    final identity = [
      device.name,
      device.macAddress ?? device.address,
      if (hostname != null && hostname.isNotEmpty && hostname != device.address)
        hostname,
      if (version != null && version.isNotEmpty) version,
    ].join(' · ');
    return AlertDialog(
      scrollable: true,
      title: Text(_create ? '创建管理员' : '设备登录'),
      content: SizedBox(
        width: 400,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Caption(identity),
            if (_create) ...[
              const SizedBox(height: 8),
              const Caption('设置 8–64 字节的设备管理密码，局域网和蓝牙共用。'),
            ],
            const SizedBox(height: 8),
            SecretField(
              label: _create ? '设置设备管理密码' : '设备管理密码',
              controller: _password,
              enabled: !_saving,
              onSubmitted: _saving || _create ? null : _login,
            ),
            if (_create) ...[
              const SizedBox(height: 8),
              SecretField(
                label: '确认管理密码',
                controller: _confirmation,
                enabled: !_saving,
                onSubmitted: _saving ? null : _login,
              ),
            ],
            if (!device.demo && (!device.isBle || device.deviceId != null)) ...[
              const SizedBox(height: 8),
              RememberPassword(
                value: _remember,
                onChanged: _saving
                    ? null
                    : (value) => setState(() => _remember = value),
              ),
            ] else if (device.demo) ...[
              const SizedBox(height: 8),
              const Notice('模拟设备', '演示灯具可以直接登录。'),
            ],
            if (_error case final error?) ...[
              const SizedBox(height: 8),
              Notice('登录失败', error, tone: Tone.error),
            ],
          ],
        ),
      ),
      actions: [
        DeskButton(
          '取消',
          onPressed: _saving ? null : () => Navigator.pop(context, false),
        ),
        DeskButton(
          _saving
              ? '正在登录…'
              : _create
              ? '创建管理员并登录'
              : isMobileLayout(context)
              ? '登录并管理'
              : '登录并管理 →',
          primary: true,
          onPressed: _saving ? null : _login,
        ),
      ],
    );
  }
}

Future<bool> showLampLogin(
  BuildContext context,
  LampController c,
  DesktopLamp device,
) async {
  if (!context.mounted) return false;
  final source = c.current;
  if (c.canReusePassword(device) &&
      (!device.isBle || device.status['admin_set'] == true)) {
    if (await c.activateWithSavedPassword(device)) return true;
    // A transient connection error or rate limit isn't a password error.
    if (!context.mounted || c.current != source || c.canReusePassword(device)) {
      return false;
    }
  }
  return await showDialog<bool>(
        context: context,
        useRootNavigator: false,
        builder: (_) => _LoginDialog(c, device),
      ) ==
      true;
}
