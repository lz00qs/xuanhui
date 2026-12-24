import 'dart:async';
import 'dart:io';

import 'package:flutter/gestures.dart';
// Keep compatibility with Flutter releases bundling Material.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'credential_store.dart';
import 'design.dart';
import 'desktop_controls.dart';
import 'lamp_connection.dart';
import 'lamp_controller.dart';
import 'management_sections.dart';

enum DevicePage {
  overview('设备概览'),
  power('功率与亮度'),
  network('网络与维护'),
  homeKit('智能家居'),
  firmware('固件更新'),
  preferences('本机连接偏好');

  const DevicePage(this.label);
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
  State<ManagementWindow> createState() => _ManagementWindowHostState();
}

class _ManagementWindowHostState extends State<ManagementWindow> {
  @override
  Widget build(BuildContext context) => HeroControllerScope.none(
    child: Navigator(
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

class _ManagementViewState extends State<_ManagementView> {
  static const double _headerHeight = 52;
  static const double _sidebarWidth = 248;

  late DevicePage _page = widget.initialPage;

  void _go(DevicePage page) {
    setState(() => _page = page);
    if (page != DevicePage.preferences) {
      unawaited(widget.controller.refresh(details: true));
    }
  }

  Future<void> _add() async {
    if (widget.controller.bleOnly) {
      _go(DevicePage.preferences);
      return;
    }
    final device = await showDialog<DesktopLamp>(
      context: context,
      useRootNavigator: false,
      builder: (_) => _AddDialog(widget.controller),
    );
    if (device == null) return;
    if (!mounted) {
      if (!device.demo && !widget.controller.devices.contains(device)) {
        device.session?.close();
      }
      return;
    }
    if (!device.configured) {
      if (await widget.controller.activate(device) && mounted) {
        _go(DevicePage.network);
      }
    } else if (device.signedIn && !device.demo) {
      if (await widget.controller.activate(device) && mounted) {
        _go(DevicePage.overview);
      }
    } else if (device.hasSavedPassword &&
        await widget.controller.activateWithSavedPassword(device)) {
      if (mounted) {
        _go(device.powerUnset ? DevicePage.power : DevicePage.overview);
      }
    } else {
      final connected = await _login(device);
      if (!connected &&
          !device.demo &&
          !widget.controller.devices.contains(device)) {
        device.session?.close();
      }
      if (connected && mounted) {
        _go(device.powerUnset ? DevicePage.power : DevicePage.overview);
      }
    }
  }

  Future<bool> _login(DesktopLamp device) async {
    if (!mounted) return false;
    return await showDialog<bool>(
          context: context,
          useRootNavigator: false,
          builder: (_) => _LoginDialog(widget.controller, device),
        ) ==
        true;
  }

  Future<void> _confirmRemove(DesktopLamp device) async {
    if (device.demo || widget.controller.busy || !mounted) return;
    final hostname = device.status['hostname']?.toString();
    final identity = [
      device.name,
      device.address,
      if (hostname != null && hostname.isNotEmpty && hostname != device.address)
        hostname,
    ].join(' · ');
    final accepted = await showDialog<bool>(
      context: context,
      useRootNavigator: false,
      builder: (context) => AlertDialog(
        title: const Text('移除灯具'),
        content: SizedBox(
          width: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Caption(identity),
              const SizedBox(height: 12),
              const Notice(
                '仅从本机列表移除',
                '此操作会结束本机对该灯具的登录会话、清除本机保存的密码并将其移出列表，不会重置灯具自身的 Wi-Fi、功率或 HomeKit 配置。',
                tone: Tone.warning,
              ),
            ],
          ),
        ),
        actions: [
          DeskButton('取消', onPressed: () => Navigator.pop(context, false)),
          DeskButton(
            '确认移除',
            danger: true,
            onPressed: () => Navigator.pop(context, true),
          ),
        ],
      ),
    );
    if (accepted != true || !mounted) return;
    final wasCurrent = widget.controller.current == device;
    final removed = await widget.controller.remove(device);
    if (!mounted ||
        !removed ||
        !wasCurrent ||
        _page == DevicePage.preferences) {
      return;
    }
    final next = widget.controller.current;
    setState(() {
      _page = next == null || next.configured
          ? DevicePage.overview
          : DevicePage.network;
    });
  }

  Future<void> _connectCurrent({bool afterWifiChange = false}) async {
    final controller = widget.controller;
    if (controller.bleOnly ||
        controller.preferences.demo &&
            controller.preferences.mode == LinkMode.ble) {
      await controller.updatePreferences(
        LinkMode.lan,
        controller.preferences.demo,
      );
    }
    if (!mounted) return;
    final device = controller.current;
    if (device == null) {
      await _add();
    } else {
      await controller.refresh(details: true);
      if (!mounted) return;
      if (afterWifiChange &&
          !device.demo &&
          !device.online &&
          device.host.endsWith('.local') &&
          device.host != device.address) {
        final target = await controller.identify(device.host);
        if (!mounted) return;
        if (target != null && target.host == device.host) {
          if (target.configured && !target.signedIn) {
            final ok =
                (target.hasSavedPassword &&
                    await controller.activateWithSavedPassword(target)) ||
                await _login(target);
            if (!ok && !controller.devices.contains(target)) {
              target.session?.close();
            }
            if (ok && mounted) _go(DevicePage.overview);
          } else {
            await controller.activate(target);
          }
          return;
        }
      }
      if (device.online && !device.signedIn && device.configured) {
        if (device.hasSavedPassword &&
            await controller.activateWithSavedPassword(device)) {
          return;
        }
        if (mounted) await _login(device);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = DeskTokens.of(context);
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
                Expanded(
                  child: SingleChildScrollView(
                    key: ValueKey((device?.address, _page)),
                    padding: const EdgeInsets.fromLTRB(24, 18, 24, 20),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (controller.error case final error?) ...[
                          Notice('操作提示', error, tone: Tone.error),
                          const SizedBox(height: 12),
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

  Widget _sidebar(DeskTokens t, LampController controller) {
    final mac = Platform.isMacOS;
    final headerRow = Row(
      children: [
        Expanded(
          child: Text(
            '我的灯具 (${controller.devices.length})',
            style: t.type(12, color: t.secondary),
          ),
        ),
        DeskButton(
          '添加灯具',
          height: 28,
          accent: true,
          icon: const Glyph('plus', themed: true),
          onPressed: controller.busy ? null : _add,
        ),
      ],
    );
    return Container(
      width: _sidebarWidth,
      decoration: BoxDecoration(
        color: t.surface,
        border: Border(right: BorderSide(color: t.border)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (mac) ...[
            _WindowDragArea(
              onDrag: () => widget.windowAction('drag'),
              onDoubleTap: () => widget.windowAction('maximize'),
              child: const SizedBox(height: _headerHeight),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
              child: headerRow,
            ),
          ] else
            SizedBox(
              height: _headerHeight,
              child: Stack(
                children: [
                  Positioned.fill(
                    child: _WindowDragArea(
                      onDrag: () => widget.windowAction('drag'),
                      onDoubleTap: () => widget.windowAction('maximize'),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    child: Center(child: headerRow),
                  ),
                ],
              ),
            ),
          Expanded(
            child: ListView.separated(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              itemCount: controller.devices.length,
              separatorBuilder: (_, _) => const SizedBox(height: 8),
              itemBuilder: (context, index) {
                final device = controller.devices[index];
                final selected =
                    controller.current == device &&
                    _page != DevicePage.preferences;
                return _LampListItem(
                  key: ValueKey(device.address),
                  device: device,
                  selected: selected,
                  busy: controller.busy,
                  linkLabel: controller.linkLabel,
                  onSelect: () {
                    controller.select(device);
                    _go(
                      device.configured
                          ? DevicePage.overview
                          : DevicePage.network,
                    );
                  },
                  onRemove: () => unawaited(_confirmRemove(device)),
                  onOpenPreferences: () => _go(DevicePage.preferences),
                );
              },
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(12),
            child: InkWell(
              onTap: () => _go(DevicePage.preferences),
              borderRadius: BorderRadius.circular(12),
              child: Container(
                padding: const EdgeInsets.all(11),
                decoration: t.box(
                  color: _page == DevicePage.preferences
                      ? t.accentSoft
                      : t.subtle,
                  stroke: _page == DevicePage.preferences ? t.accent : t.border,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        const Glyph('monitor', themed: true),
                        const SizedBox(width: 5),
                        const Expanded(child: Text('本机连接偏好')),
                        Text('仅本机', style: t.type(12, color: t.accentText)),
                      ],
                    ),
                    Caption(
                      '偏好：${controller.preferences.mode.label} · 模拟${controller.preferences.demo ? '开' : '关'}',
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _header(DeskTokens t, LampController controller) {
    final showLogout =
        _page != DevicePage.preferences &&
        controller.current?.signedIn == true &&
        !controller.preferences.demo;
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
          Padding(
            padding: EdgeInsets.fromLTRB(16, 0, Platform.isWindows ? 8 : 16, 0),
            child: LayoutBuilder(
              builder: (context, constraints) {
                final compactLogout = constraints.maxWidth < 560;
                return Row(
                  children: [
                    if (_page == DevicePage.preferences)
                      Expanded(
                        child: IgnorePointer(
                          child: Text(
                            '本机连接偏好与配置作用域',
                            overflow: TextOverflow.ellipsis,
                            style: t.type(15, weight: FontWeight.w600),
                          ),
                        ),
                      )
                    else
                      Expanded(
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                for (final page in DevicePage.values.where(
                                  (p) => p != DevicePage.preferences,
                                )) ...[
                                  _HeaderTab(
                                    label: page.label,
                                    selected: page == _page,
                                    onPressed: () => _go(page),
                                  ),
                                  const SizedBox(width: 4),
                                ],
                              ],
                            ),
                          ),
                        ),
                      ),
                    if (showLogout) ...[
                      const SizedBox(width: 8),
                      _LogoutAction(
                        compact: compactLogout,
                        busy: controller.busy,
                        onPressed: () => unawaited(controller.logout()),
                      ),
                    ],
                    if (Platform.isWindows) ...[
                      const SizedBox(width: 4),
                      for (final (icon, tip) in [
                        ('minimize', '最小化'),
                        ('maximize', '最大化／还原'),
                        ('close', '关闭管理窗口'),
                      ])
                        IconButton(
                          tooltip: tip,
                          onPressed: () => widget.windowAction(icon),
                          icon: Glyph(icon, themed: true),
                        ),
                    ],
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _pageBody(LampController controller, DesktopLamp? device) {
    if (_page == DevicePage.preferences) {
      return SectionPair(
        DeskCard(
          child: ConnectionPreferenceControls(
            controller,
            onSave: () => _go(DevicePage.overview),
          ),
        ),
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Notice('设备端共享配置', '功率、Wi-Fi、HomeKit 和固件保存在灯具，并同步影响各控制端。'),
            const SizedBox(height: 12),
            DeskCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Text('当前设备登录会话与本机凭据'),
                  Caption(
                    device == null || controller.preferences.demo
                        ? '退出当前设备的登录只结束本机在该灯具的管理会话。'
                        : device.hasSavedPassword
                        ? '已保存密码到${credentialStorageLabel()}，会话过期或灯具重启后自动重登。'
                        : '未保存本机密码，退出或会话过期后需手动输入管理密码。',
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      DeskButton(
                        '退出当前设备登录',
                        icon: const Glyph('logout', themed: true),
                        onPressed:
                            device?.signedIn == true &&
                                !controller.preferences.demo &&
                                !controller.busy
                            ? () => unawaited(controller.logout())
                            : null,
                      ),
                      DeskButton(
                        '忘记已保存密码',
                        danger: true,
                        onPressed:
                            device?.hasSavedPassword == true &&
                                !controller.preferences.demo &&
                                !controller.busy
                            ? () => unawaited(
                                controller.forgetSavedPassword(device),
                              )
                            : null,
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      );
    }
    if (device == null) {
      return DeskCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('我的灯具'),
            const Caption('添加同一局域网中的玄晖，或先连接未配网灯具的热点。'),
            const SizedBox(height: 10),
            DeskButton('添加灯具', primary: true, onPressed: _add),
          ],
        ),
      );
    }
    if (_page == DevicePage.overview) {
      return OverviewPage(
        controller,
        openPower: () => _go(DevicePage.power),
        connect: _connectCurrent,
      );
    }
    final firstSetup =
        _page == DevicePage.network &&
        !device.configured &&
        !controller.bleOnly;
    if (!controller.adminAvailable && !firstSetup) {
      return DeskCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Notice(
              controller.bleOnly || controller.linkLabel == '模拟 · BLE'
                  ? '设备管理需要 LAN'
                  : '连接并登录设备',
              '连接灯具所在的局域网后可继续当前配置。',
              tone: Tone.warning,
            ),
            const SizedBox(height: 12),
            Align(
              alignment: Alignment.centerRight,
              child: DeskButton(
                '连接 LAN →',
                primary: true,
                onPressed: _connectCurrent,
              ),
            ),
          ],
        ),
      );
    }
    final key = ValueKey(device.address);
    return switch (_page) {
      DevicePage.power =>
        device.powerConfig == null
            ? const Notice('功率与亮度暂不可用', '当前固件未提供这项设备配置。')
            : PowerPage(controller, key: key, onQuick: widget.onQuick),
      DevicePage.network => NetworkPage(
        controller,
        key: key,
        onReconnect: () => _connectCurrent(afterWifiChange: true),
      ),
      DevicePage.homeKit =>
        device.status['homekit'] != true
            ? const Notice('智能家居暂不可用', '当前固件未提供 HomeKit 服务。')
            : HomeKitPage(controller, key: key),
      DevicePage.firmware => FirmwarePage(controller, key: key),
      _ => const SizedBox.shrink(),
    };
  }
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

class _HeaderTab extends StatefulWidget {
  const _HeaderTab({
    required this.label,
    required this.selected,
    required this.onPressed,
  });

  final String label;
  final bool selected;
  final VoidCallback onPressed;

  @override
  State<_HeaderTab> createState() => _HeaderTabState();
}

class _HeaderTabState extends State<_HeaderTab> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final t = DeskTokens.of(context);
    final selected = widget.selected;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: Semantics(
        selected: selected,
        button: true,
        child: InkWell(
          onTap: widget.onPressed,
          borderRadius: BorderRadius.circular(8),
          child: Container(
            height: 32,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            alignment: Alignment.center,
            decoration: selected
                ? t.box(color: t.accentSoft, stroke: t.accent, radius: 8)
                : _hovered
                ? BoxDecoration(
                    color: t.subtle,
                    borderRadius: BorderRadius.circular(8),
                  )
                : null,
            child: Text(
              widget.label,
              style: t.type(
                13,
                color: selected
                    ? t.accentText
                    : _hovered
                    ? t.text
                    : t.secondary,
                weight: selected ? FontWeight.w500 : FontWeight.w400,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _LogoutAction extends StatefulWidget {
  const _LogoutAction({
    required this.compact,
    required this.busy,
    required this.onPressed,
  });

  final bool compact;
  final bool busy;
  final VoidCallback onPressed;

  @override
  State<_LogoutAction> createState() => _LogoutActionState();
}

class _LogoutActionState extends State<_LogoutAction> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final t = DeskTokens.of(context);
    return MouseRegion(
      cursor: widget.busy ? SystemMouseCursors.basic : SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: Tooltip(
        message: '退出当前设备登录',
        child: Semantics(
          button: true,
          enabled: !widget.busy,
          label: '退出当前设备登录',
          child: InkWell(
            onTap: widget.busy ? null : widget.onPressed,
            borderRadius: BorderRadius.circular(8),
            child: Container(
              height: 32,
              width: widget.compact ? 32 : null,
              padding: widget.compact
                  ? null
                  : const EdgeInsets.symmetric(horizontal: 10),
              alignment: Alignment.center,
              decoration: _hovered && !widget.busy
                  ? BoxDecoration(
                      color: t.subtle,
                      borderRadius: BorderRadius.circular(8),
                    )
                  : null,
              child: Opacity(
                opacity: widget.busy ? 0.45 : 1,
                child: widget.compact
                    ? const Glyph('logout', themed: true)
                    : Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Glyph('logout', themed: true),
                          const SizedBox(width: 6),
                          Text(
                            '退出登录',
                            style: t.type(
                              13,
                              color: _hovered ? t.text : t.secondary,
                              weight: FontWeight.w500,
                            ),
                          ),
                        ],
                      ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _LampListItem extends StatefulWidget {
  const _LampListItem({
    super.key,
    required this.device,
    required this.selected,
    required this.busy,
    required this.linkLabel,
    required this.onSelect,
    required this.onRemove,
    required this.onOpenPreferences,
  });

  final DesktopLamp device;
  final bool selected;
  final bool busy;
  final String linkLabel;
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
    final t = DeskTokens.of(context);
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
                height: 32,
                child: Text('模拟灯具不可单独移除', style: t.type(12, color: t.muted)),
              ),
              PopupMenuItem<String>(
                value: 'preferences',
                height: 36,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Glyph('monitor', themed: true),
                    const SizedBox(width: 8),
                    Text('前往本机连接偏好关闭模拟', style: t.type(13)),
                  ],
                ),
              ),
            ]
          : [
              PopupMenuItem<String>(
                value: 'remove',
                height: 36,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Glyph('close', themed: true, tint: errorTone.foreground),
                    const SizedBox(width: 8),
                    Text(
                      '从本机移除',
                      style: t.type(13, color: errorTone.foreground),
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
    final t = DeskTokens.of(context);
    final device = widget.device;
    final selected = widget.selected;
    final offline = !device.online;
    final warning =
        device.powerUnset || !device.signedIn || device.address == '模拟设备';
    final active = device.light?.on == true;
    final state = offline
        ? '离线'
        : device.powerUnset
        ? '待配置'
        : device.address == '模拟设备'
        ? '模拟'
        : device.signedIn
        ? '${active ? '开' : '关'} ${device.light?.brightness ?? 0}%'
        : '待登录';
    final errorTone = t.tone(Tone.error);
    final showRemove = _hovered && !device.demo && !widget.busy;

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
        child: Semantics(
          selected: selected,
          button: true,
          child: InkWell(
            onTap: widget.busy ? null : widget.onSelect,
            borderRadius: BorderRadius.circular(12),
            child: Container(
              height: 66,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: t.box(
                color: selected ? t.accentSoft : t.subtle,
                stroke: selected
                    ? t.accent
                    : _hovered
                    ? t.strong
                    : t.border,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Glyph(
                        offline
                            ? 'device_red'
                            : warning
                            ? 'device_yellow'
                            : 'device_green',
                        themed: true,
                      ),
                      const SizedBox(width: 7),
                      Expanded(
                        child: Text(
                          device.name,
                          overflow: TextOverflow.ellipsis,
                          style: t.type(13, weight: FontWeight.w500),
                        ),
                      ),
                      const SizedBox(width: 4),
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
                                onTap: widget.onRemove,
                                borderRadius: BorderRadius.circular(6),
                                child: Container(
                                  width: 20,
                                  height: 20,
                                  alignment: Alignment.center,
                                  decoration: _closeHovered
                                      ? t.box(
                                          color: errorTone.background,
                                          stroke: errorTone.stroke,
                                          radius: 6,
                                        )
                                      : null,
                                  child: Glyph(
                                    'close',
                                    themed: true,
                                    tint: _closeHovered
                                        ? errorTone.foreground
                                        : t.secondary,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        )
                      else
                        Text(
                          state,
                          style: t.type(
                            12,
                            color: offline
                                ? errorTone.foreground
                                : warning
                                ? t.tone(Tone.warning).foreground
                                : active
                                ? t.accentText
                                : t.secondary,
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    device.address == '模拟设备'
                        ? widget.linkLabel
                        : device.address,
                    overflow: TextOverflow.ellipsis,
                    style: t.type(12, color: t.muted, mono: true),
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
    } catch (_) {
      if (mounted) {
        setState(() => _scanError = '当前网络环境暂不支持自动发现，请直接手动输入主机名或 IP 地址。');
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
    final t = DeskTokens.of(context);
    return AlertDialog(
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: t.accent),
      ),
      title: Row(
        children: [
          Expanded(
            child: Text('添加玄晖灯具', style: t.type(18, weight: FontWeight.w700)),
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
        width: 510,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Caption('局域网发现（mDNS · XH-HUB-01）'),
              const SizedBox(height: 8),
              for (final device in _found) ...[
                InkWell(
                  onTap: _connecting
                      ? null
                      : () => setState(() => _address.text = device.address),
                  borderRadius: BorderRadius.circular(8),
                  child: Container(
                    padding: const EdgeInsets.all(12),
                    decoration: t.box(
                      color: _address.text == device.address
                          ? t.accentSoft
                          : t.subtle,
                      stroke: _address.text == device.address
                          ? t.accent
                          : t.border,
                      radius: 8,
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
              fieldLabel(context, '局域网主机名 / IP 地址'),
              TextField(
                controller: _address,
                enabled: !_connecting,
                autocorrect: false,
                onChanged: (_) => setState(() => _error = null),
                onSubmitted: (_) => _connecting ? null : unawaited(_connect()),
                decoration: const InputDecoration(
                  hintText: 'xuanhui-hub-a1b2.local 或 IP 地址',
                ),
              ),
              const SizedBox(height: 5),
              const Caption('管理接口使用明文 HTTP，请在可信局域网中使用。'),
              if (_error case final error?) ...[
                const SizedBox(height: 8),
                Notice('无法连接灯具', error, tone: Tone.error),
              ],
            ],
          ),
        ),
      ),
      actions: [
        DeskButton(
          '取消',
          onPressed: _connecting ? null : () => Navigator.pop(context),
        ),
        DeskButton(
          _connecting ? '正在连接…' : '连接并验证身份 →',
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
  bool _remember = true;
  bool _saving = false;
  String? _error;
  @override
  void dispose() {
    _password.clear();
    _password.dispose();
    super.dispose();
  }

  Future<void> _login() async {
    setState(() {
      _saving = true;
      _error = null;
    });
    final ok = await widget.controller.activate(
      widget.device,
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
    final t = DeskTokens.of(context);
    final device = widget.device;
    final version = device.status['version']?.toString();
    final hostname = device.status['hostname']?.toString();
    final identity = [
      device.name,
      device.address,
      if (hostname != null && hostname.isNotEmpty && hostname != device.address)
        hostname,
      if (version != null && version.isNotEmpty) version,
    ].join(' · ');
    final storeName = credentialStorageLabel();
    return AlertDialog(
      title: const Text('设备登录'),
      content: SizedBox(
        width: 450,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Caption(identity),
              const SizedBox(height: 12),
              SecretField(
                label: '设备管理密码',
                controller: _password,
                enabled: !_saving,
                onSubmitted: _saving ? null : _login,
              ),
              if (!device.demo) ...[
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                  decoration: t.box(color: t.subtle, radius: 8),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text('记住此设备密码'),
                            Caption(
                              _remember
                                  ? '保存到$storeName，重启或会话过期时自动重登，可随时在「本机连接偏好」中清除'
                                  : '仅保留在当前连接内存中，退出应用后需重新输入',
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      DeskToggle(
                        value: _remember,
                        label: '记住此设备密码',
                        onChanged: _saving
                            ? null
                            : (value) => setState(() => _remember = value),
                      ),
                    ],
                  ),
                ),
              ] else ...[
                const SizedBox(height: 12),
                const Notice('模拟设备', '演示灯具可以直接登录。'),
              ],
              if (_error case final error?) ...[
                const SizedBox(height: 10),
                Notice('登录失败', error, tone: Tone.error),
              ],
            ],
          ),
        ),
      ),
      actions: [
        DeskButton(
          '取消',
          onPressed: _saving ? null : () => Navigator.pop(context, false),
        ),
        DeskButton(
          _saving ? '正在登录…' : '登录并管理 →',
          primary: true,
          onPressed: _saving ? null : _login,
        ),
      ],
    );
  }
}
