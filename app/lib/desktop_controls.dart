// Keep compatibility with Flutter releases bundling Material.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import 'ble_views.dart' show blePairingWindowHint;
import 'design.dart';
import 'lamp_connection.dart';
import 'lamp_controller.dart';

Tone linkTone(LampController controller) {
  if (controller.appTestBoard || controller.linkLabel.startsWith('模拟')) {
    return Tone.warning;
  }
  if (controller.connected) return Tone.success;
  if (controller.connecting) return Tone.info;
  if (controller.current == null) return Tone.neutral;
  return controller.current?.online == true ? Tone.warning : Tone.error;
}

Widget lampListStatus(
  LampController controller,
  DesktopLamp device, {
  bool compact = false,
}) {
  final active = controller.current == device;
  final transport = device.isBle ? 'BLE' : 'LAN';
  final dual =
      !active &&
      device.deviceId != null &&
      controller
          .routesFor(device)
          .any((d) => d.isBle != device.isBle && !d.bleBondLost);
  final (label, tone) = switch (device) {
    _ when controller.routeUnavailable(device) => (
      controller.missingRouteLabel,
      Tone.warning,
    ),
    _ when dual => ('LAN / BLE', Tone.neutral),
    _ when active && !controller.connected && controller.reconnecting => (
      '$transport 重连中',
      Tone.info,
    ),
    _ when device.bleBondLost => ('BLE 配对失效', Tone.warning),
    _ when device.isBle && !device.online => ('BLE 已断开', Tone.neutral),
    _ when device.isBle => (compact ? 'BLE' : 'BLE 已连接', Tone.success),
    _ when !device.online => ('离线', Tone.error),
    _ when !device.demo && device.signedIn => (
      compact ? 'LAN' : 'LAN 已连接',
      device.powerUnset ? Tone.warning : Tone.success,
    ),
    _ when !device.configured && !compact => ('LAN 待配网', Tone.info),
    _ when device.powerUnset => ('待配置功率', Tone.warning),
    _ when device.demo => ('模拟', Tone.warning),
    _ => ('待登录', Tone.warning),
  };
  final mac = device.macAddress;
  if (mac == null) return DeskStatus(label, tone: tone);
  final suffix = device.deviceId!.substring(8).toUpperCase();
  return Tooltip(
    message: '${device.name} · $mac\n${device.address}',
    child: DeskStatus('$label · $suffix', tone: tone),
  );
}

String supplyLabel(LampState? lamp) {
  final power = lamp?.power;
  if (lamp == null || power == null || power.isEmpty) return '等待灯具状态';
  switch (lamp.supplyKind) {
    case SupplyKind.limited:
      return '供电限亮';
    case SupplyKind.unset:
      return '待设置灯具功率';
    case SupplyKind.weak:
      return '当前供电仅支持维护';
    case SupplyKind.waiting:
      return '正在等待供电稳定';
    case SupplyKind.fault:
      return '灯光输出保护已触发';
    case SupplyKind.unavailable:
      return '供电状态以设备回读为准';
    case SupplyKind.normal:
      final voltage = power['requested_mv'];
      if (voltage is num && voltage > 0) {
        final volts = voltage / 1000;
        final text = volts == volts.truncate()
            ? '${volts.truncate()}'
            : volts.toStringAsFixed(1);
        return 'PD $text V 供电正常';
      }
      return '供电正常';
  }
}

class LightTrack extends SliderTrackShape with BaseSliderTrackShape {
  const LightTrack({required this.spectrum});
  final bool spectrum;

  @override
  void paint(
    PaintingContext context,
    Offset offset, {
    required RenderBox parentBox,
    required SliderThemeData sliderTheme,
    required Animation<double> enableAnimation,
    required Offset thumbCenter,
    Offset? secondaryOffset,
    bool isEnabled = false,
    bool isDiscrete = false,
    required TextDirection textDirection,
  }) {
    const t = DeskTokens();
    final rect = getPreferredRect(
      parentBox: parentBox,
      offset: offset,
      sliderTheme: sliderTheme,
      isEnabled: isEnabled,
      isDiscrete: isDiscrete,
    );
    final rail = RRect.fromRectAndRadius(rect, const Radius.circular(3));
    final canvas = context.canvas;
    canvas.drawRRect(
      rail,
      Paint()..color = isEnabled ? t.sliderMuted : t.control,
    );
    if (!isEnabled || rect.isEmpty) return;

    final rtl = textDirection == TextDirection.rtl;
    final paint = Paint()
      ..shader = LinearGradient(
        begin: rtl ? Alignment.centerRight : Alignment.centerLeft,
        end: rtl ? Alignment.centerLeft : Alignment.centerRight,
        colors: spectrum ? DeskTokens.spectrum : DeskTokens.warm,
      ).createShader(rect);
    if (spectrum) {
      canvas.drawRRect(rail, paint);
    } else {
      final middle = thumbCenter.dx.clamp(rect.left, rect.right);
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTRB(
            rtl ? middle : rect.left,
            rect.top,
            rtl ? rect.right : middle,
            rect.bottom,
          ),
          const Radius.circular(3),
        ),
        paint,
      );
    }
  }
}

class _LightSlider extends StatelessWidget {
  const _LightSlider({
    required this.label,
    required this.value,
    required this.min,
    required this.max,
    required this.enabled,
    required this.remembered,
    required this.onChanged,
    required this.onEnd,
    this.spectrum = false,
  });
  final String label;
  final int value;
  final int min;
  final int max;
  final bool enabled;
  final bool remembered;
  final bool spectrum;
  final ValueChanged<int> onChanged;
  final ValueChanged<int> onEnd;

  @override
  Widget build(BuildContext context) {
    const t = DeskTokens();
    final unit = spectrum ? ' K' : '%';
    final formatted = remembered ? '$value$unit' : '—';
    return Row(
      children: [
        ExcludeSemantics(
          child: Text(label, style: t.type(12, color: t.secondary)),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: SizedBox(
            height: 32,
            // The native Flutter Slider remains the only input surface and
            // semantics node; the track paints at its actual thumb position.
            child: Semantics(
              label: label,
              child: SliderTheme(
                data: SliderTheme.of(context).copyWith(
                  trackHeight: 6,
                  trackShape: LightTrack(spectrum: spectrum),
                  thumbShape: const RoundSliderThumbShape(
                    enabledThumbRadius: 6,
                    disabledThumbRadius: 6,
                    elevation: 0,
                    pressedElevation: 0,
                  ),
                  thumbColor: t.text,
                  disabledThumbColor: remembered ? t.muted : Colors.transparent,
                  overlayShape: const RoundSliderOverlayShape(
                    overlayRadius: 10,
                  ),
                  overlayColor: t.accent.withValues(alpha: .30),
                  mouseCursor: WidgetStateProperty.resolveWith(
                    (states) => states.contains(WidgetState.disabled)
                        ? SystemMouseCursors.basic
                        : SystemMouseCursors.click,
                  ),
                  tickMarkShape: SliderTickMarkShape.noTickMark,
                  showValueIndicator: ShowValueIndicator.never,
                ),
                child: Slider(
                  value: value.clamp(min, max).toDouble(),
                  min: min.toDouble(),
                  max: max.toDouble(),
                  divisions: max - min,
                  semanticFormatterCallback: (v) =>
                      remembered ? '${v.round()}$unit' : '不可用',
                  onChanged: enabled ? (v) => onChanged(v.round()) : null,
                  onChangeEnd: enabled ? (v) => onEnd(v.round()) : null,
                ),
              ),
            ),
          ),
        ),
        ExcludeSemantics(
          child: SizedBox(
            width: 4.3 * MediaQuery.textScalerOf(context).scale(12),
            child: Text(
              formatted,
              textAlign: TextAlign.end,
              maxLines: 1,
              style: t.type(12, mono: true, color: enabled ? t.text : t.muted),
            ),
          ),
        ),
      ],
    );
  }
}

class LightControlGroup extends StatelessWidget {
  const LightControlGroup(this.controller, {super.key, this.compact = false});
  final LampController controller;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    const t = DeskTokens();
    final lamp = controller.lamp;
    final remembered = controller.connected && lamp != null;
    final height = compact ? 36.0 : 40.0;
    return Container(
      decoration: t.box(color: t.subtle),
      child: Column(
        children: [
          SizedBox(
            height: height,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              child: _LightSlider(
                label: '亮度',
                value: controller.brightness,
                min: lamp?.min ?? 1,
                max: lamp?.max ?? 100,
                enabled: controller.canAdjust,
                remembered: remembered,
                onChanged: controller.previewBrightness,
                onEnd: controller.commitBrightness,
              ),
            ),
          ),
          Divider(height: 1, color: t.line, indent: 10, endIndent: 10),
          SizedBox(
            height: height,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              child: _LightSlider(
                label: '色温',
                value: controller.cct,
                min: 2700,
                max: 5000,
                enabled: controller.canAdjust,
                remembered: remembered,
                spectrum: true,
                onChanged: controller.previewCct,
                onEnd: controller.commitCct,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class LampPowerButton extends StatelessWidget {
  const LampPowerButton(this.controller, {super.key});
  final LampController controller;

  @override
  Widget build(BuildContext context) {
    const t = DeskTokens();
    final isOn = controller.connected ? controller.lamp?.on : null;
    final enabled = controller.canToggle;
    final label = switch (isOn) {
      true => '关闭灯光',
      false => '开启灯光',
      null => '灯光开关不可用',
    };
    return Tooltip(
      message: label,
      excludeFromSemantics: true,
      child: Semantics(
        label: label,
        button: true,
        toggled: isOn,
        enabled: enabled,
        child: Material(
          color: isOn == true ? t.tone(Tone.warning).background : t.control,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(8),
            side: BorderSide(color: t.strong),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: enabled ? controller.togglePower : null,
            child: SizedBox.square(
              dimension: 32,
              child: Icon(
                Icons.power_settings_new_rounded,
                size: 16,
                color: isOn == true ? t.tone(Tone.warning).foreground : t.muted,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class ModeSegments extends StatelessWidget {
  const ModeSegments(this.mode, {super.key, required this.onChanged});
  final LinkMode mode;
  final ValueChanged<LinkMode>? onChanged;

  @override
  Widget build(BuildContext context) {
    const t = DeskTokens();
    return Material(
      color: t.subtle,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8),
        side: BorderSide(color: t.border),
      ),
      child: Padding(
        padding: const EdgeInsets.all(3),
        child: Row(
          children: [
            for (final value in LinkMode.values)
              Expanded(
                child: Semantics(
                  selected: value == mode,
                  button: true,
                  enabled: onChanged != null,
                  child: Material(
                    color: value == mode ? t.accentSoft : Colors.transparent,
                    borderRadius: BorderRadius.circular(5),
                    child: InkWell(
                      onTap: onChanged == null ? null : () => onChanged!(value),
                      borderRadius: BorderRadius.circular(5),
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(minHeight: 26),
                        child: Center(
                          child: Text(
                            value.label,
                            textAlign: TextAlign.center,
                            style: t.type(
                              12,
                              color: value == mode ? t.accent : t.secondary,
                              weight: value == mode
                                  ? FontWeight.w500
                                  : FontWeight.w400,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class DesktopPreferencesForm extends StatefulWidget {
  const DesktopPreferencesForm.local(this.controller, {super.key})
    : onReturn = null;

  const DesktopPreferencesForm.quick(
    this.controller, {
    super.key,
    required VoidCallback this.onReturn,
  });

  final LampController controller;
  final VoidCallback? onReturn;

  @override
  State<DesktopPreferencesForm> createState() => _DesktopPreferencesFormState();
}

class _DesktopPreferencesFormState extends State<DesktopPreferencesForm> {
  late LinkMode _mode = widget.controller.preferences.mode;
  bool? _demoOverride;
  bool get _demo => _demoOverride ?? widget.controller.preferences.demo;
  bool _saving = false;
  bool? _saved;

  Future<void> _save() async {
    if (_saving || widget.controller.busy) return;
    setState(() => _saving = true);
    final saved = await widget.controller.updatePreferences(
      _mode,
      _demo,
      reportError: false,
    );
    if (!mounted) return;
    setState(() {
      _saving = false;
      _saved = saved;
    });
    if (saved) widget.onReturn?.call();
  }

  @override
  Widget build(BuildContext context) {
    const t = DeskTokens();
    final current = widget.controller.preferences;
    final dirty =
        _saved == false || _mode != current.mode || _demo != current.demo;
    final editable = !_saving && !widget.controller.busy;
    final quick = widget.onReturn != null;
    final connection = ConnectionPreferenceControls(
      mode: _mode,
      showPairingHint: _mode == LinkMode.ble && !_demo,
      onChanged: editable ? (value) => setState(() => _mode = value) : null,
    );
    final actions = Row(
      children: [
        Expanded(
          child: Semantics(
            liveRegion: true,
            child: Text(
              _saved == false
                  ? '已应用，但未能保存。请重试。'
                  : _saved == true && !dirty && !_saving
                  ? '已保存'
                  : '',
              style: t.type(
                11,
                color: t
                    .tone(_saved == false ? Tone.error : Tone.success)
                    .foreground,
              ),
            ),
          ),
        ),
        const SizedBox(width: 8),
        DeskButton(
          _saving
              ? '正在保存…'
              : quick
              ? '保存并返回控灯'
              : '保存设置',
          primary: true,
          onPressed: editable && dirty ? _save : null,
        ),
      ],
    );
    if (quick) {
      return DeskCard(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [connection, const SizedBox(height: 16), actions],
        ),
      );
    }

    Widget heading(String title) => Semantics(
      header: true,
      child: Text(title, style: t.type(20, weight: FontWeight.w600)),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        heading('连接偏好'),
        const SizedBox(height: 5),
        Text('仅影响这台电脑，不会修改灯具配置。', style: t.type(12, color: t.secondary)),
        const SizedBox(height: 14),
        DeskCard(child: connection),
        const SizedBox(height: 20),
        heading('调试'),
        const SizedBox(height: 10),
        DeskCard(
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('模拟设备', style: t.type(13, weight: FontWeight.w600)),
                    const SizedBox(height: 2),
                    const Caption('使用模拟灯具，不连接实机。'),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              DeskToggle(
                value: _demo,
                label: '模拟设备',
                onChanged: editable
                    ? (value) => setState(() => _demoOverride = value)
                    : null,
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        actions,
      ],
    );
  }
}

class ConnectionPreferenceControls extends StatelessWidget {
  const ConnectionPreferenceControls({
    super.key,
    required this.mode,
    required this.showPairingHint,
    required this.onChanged,
  });

  final LinkMode mode;
  final bool showPairingHint;
  final ValueChanged<LinkMode>? onChanged;

  @override
  Widget build(BuildContext context) {
    const t = DeskTokens();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('连接方式', style: t.type(13, weight: FontWeight.w600)),
        const SizedBox(height: 8),
        ModeSegments(mode, onChanged: onChanged),
        const SizedBox(height: 8),
        Text(
          '为同一盏灯添加 LAN 和蓝牙后，自动模式优先使用 LAN。LAN 不可用时切换到蓝牙，恢复后自动切回。可选择「仅 LAN」手动登录。',
          style: t.type(12, color: t.secondary),
        ),
        if (showPairingHint) ...[
          const SizedBox(height: 8),
          const Notice(
            '首次蓝牙配对',
            '$blePairingWindowHint 选择「添加灯具」，点选目标灯具后按提示操作 SW2。',
          ),
        ],
      ],
    );
  }
}

class QuickPanel extends StatefulWidget {
  const QuickPanel({
    super.key,
    required this.controller,
    required this.onManage,
    required this.onResize,
    required this.showPreferences,
    required this.onPreferences,
  });
  final LampController controller;
  final VoidCallback onManage;
  final ValueChanged<int> onResize;
  final bool showPreferences;
  final ValueChanged<bool> onPreferences;

  @override
  State<QuickPanel> createState() => _QuickPanelState();
}

class _QuickPanelState extends State<QuickPanel> {
  bool _expanded = false;
  bool _retrying = false;
  int? _height;
  LampController get controller => widget.controller;

  void _size(double rawHeight) {
    if (!rawHeight.isFinite || rawHeight <= 0) return;
    final height = (rawHeight - 0.01).ceil();
    if (_height == height) return;
    _height = height;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _height == height) widget.onResize(height);
    });
  }

  void _preferences(bool show) {
    if (show && _expanded) setState(() => _expanded = false);
    widget.onPreferences(show);
  }

  Future<void> _retry() async {
    setState(() => _retrying = true);
    try {
      if (controller.usingBle) {
        await controller.reconnectBle();
      } else {
        await controller.refresh(details: true);
      }
    } finally {
      if (mounted) setState(() => _retrying = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    const t = DeskTokens();
    final current = controller.current;
    final devices = controller.visibleLamps;
    final hasPicker = devices.length > 1;
    final showPicker = hasPicker && _expanded;
    return Material(
      color: t.canvas,
      child: SizedBox.expand(
        child: SingleChildScrollView(
          key: ValueKey(widget.showPreferences),
          child: _MeasureHeight(
            onChange: _size,
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: widget.showPreferences
                  ? Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          children: [
                            IconButton(
                              tooltip: '返回控灯',
                              onPressed: () => _preferences(false),
                              constraints: const BoxConstraints.tightFor(
                                width: 32,
                                height: 32,
                              ),
                              padding: EdgeInsets.zero,
                              icon: const Icon(
                                Icons.arrow_back_rounded,
                                size: 16,
                              ),
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                '连接偏好',
                                style: t.type(15, weight: FontWeight.w600),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 4),
                        Text(
                          '仅影响这台电脑，不会修改灯具配置。',
                          style: t.type(12, color: t.secondary),
                        ),
                        const SizedBox(height: 12),
                        DesktopPreferencesForm.quick(
                          controller,
                          onReturn: () => _preferences(false),
                        ),
                      ],
                    )
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        ConstrainedBox(
                          constraints: const BoxConstraints(minHeight: 36),
                          child: Row(
                            children: [
                              Container(
                                width: 32,
                                height: 32,
                                decoration: t.box(color: t.control, radius: 8),
                                alignment: Alignment.center,
                                child: LampIcon(size: 18, color: t.secondary),
                              ),
                              const SizedBox(width: 4),
                              Expanded(
                                child: Semantics(
                                  button: hasPicker,
                                  expanded: hasPicker ? showPicker : null,
                                  child: Material(
                                    color: showPicker
                                        ? t.accentSoft
                                        : Colors.transparent,
                                    borderRadius: BorderRadius.circular(6),
                                    child: InkWell(
                                      onTap: hasPicker && !controller.busy
                                          ? () => setState(
                                              () => _expanded = !_expanded,
                                            )
                                          : null,
                                      borderRadius: BorderRadius.circular(6),
                                      child: Padding(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 6,
                                        ),
                                        child: Row(
                                          children: [
                                            Flexible(
                                              child: Column(
                                                crossAxisAlignment:
                                                    CrossAxisAlignment.start,
                                                children: [
                                                  Text(
                                                    current?.name ?? '玄晖',
                                                    maxLines: 1,
                                                    overflow:
                                                        TextOverflow.ellipsis,
                                                    style: t.type(
                                                      13,
                                                      weight: FontWeight.w600,
                                                    ),
                                                  ),
                                                  DeskStatus(
                                                    controller.linkLabel,
                                                    tone: linkTone(controller),
                                                  ),
                                                ],
                                              ),
                                            ),
                                            if (hasPicker) ...[
                                              const SizedBox(width: 4),
                                              Icon(
                                                showPicker
                                                    ? Icons.expand_less
                                                    : Icons.expand_more,
                                                size: 14,
                                                color: t.muted,
                                              ),
                                            ],
                                          ],
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              LampPowerButton(controller),
                            ],
                          ),
                        ),
                        if (showPicker) ...[
                          const SizedBox(height: 8),
                          _devicePicker(t, devices, current),
                        ],
                        const SizedBox(height: 10),
                        LightControlGroup(controller, compact: true),
                        const SizedBox(height: 8),
                        _feedback(t, current),
                        const SizedBox(height: 8),
                        Divider(height: 1, color: t.border),
                        const SizedBox(height: 6),
                        Row(
                          children: [
                            Tooltip(
                              message: '设备管理',
                              excludeFromSemantics: true,
                              child: DeskButton(
                                '设备管理',
                                icon: const Icon(
                                  Icons.dashboard_outlined,
                                  size: 15,
                                ),
                                quiet: true,
                                onPressed: widget.onManage,
                              ),
                            ),
                            const Spacer(),
                            DeskButton(
                              '连接偏好',
                              icon: const Icon(Icons.tune_rounded, size: 15),
                              quiet: true,
                              onPressed: () => _preferences(true),
                            ),
                          ],
                        ),
                      ],
                    ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _devicePicker(
    DeskTokens t,
    List<DesktopLamp> devices,
    DesktopLamp? current,
  ) {
    return Material(
      color: t.subtle,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8),
        side: BorderSide(color: t.border),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 156),
        child: SingleChildScrollView(
          primary: false,
          padding: const EdgeInsets.all(4),
          child: Column(
            children: [
              for (final device in devices)
                Semantics(
                  selected: device == current,
                  button: true,
                  child: Material(
                    color: device == current
                        ? t.accentSoft
                        : Colors.transparent,
                    borderRadius: BorderRadius.circular(6),
                    child: InkWell(
                      onTap: controller.busy
                          ? null
                          : () {
                              controller.select(device);
                              setState(() => _expanded = false);
                            },
                      borderRadius: BorderRadius.circular(6),
                      child: Container(
                        constraints: const BoxConstraints(minHeight: 32),
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(
                                device.name,
                                overflow: TextOverflow.ellipsis,
                                style: t.type(12),
                              ),
                            ),
                            const SizedBox(width: 6),
                            lampListStatus(controller, device, compact: true),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _feedback(DeskTokens t, DesktopLamp? current) {
    final lamp = current?.supply;
    final showBleSupply =
        controller.connected &&
        lamp?.on == true &&
        lamp?.supplyKind != SupplyKind.unavailable;
    final offline = current?.online == false && !controller.missingRoute;
    final canUseSavedPassword =
        current != null &&
        !controller.missingRoute &&
        current.online &&
        (current.isBle
            ? controller.supportsManagement &&
                  current.status['admin_set'] == true
            : current.requiresLogin) &&
        !controller.adminAvailable &&
        current.hasSavedPassword;
    final error = controller.error;
    final (message, tone, icon) = switch ((error, controller.operation)) {
      _ when controller.missingRoute => (
        controller.lightMessage,
        Tone.warning,
        Icons.info_outline_rounded,
      ),
      _ when _retrying => ('正在重试连接…', Tone.info, Icons.sync_rounded),
      _ when offline && controller.usingBle && controller.reconnecting => (
        controller.lightMessage,
        Tone.info,
        Icons.bluetooth_searching_rounded,
      ),
      _ when offline && !controller.busy && !controller.usingBle => (
        '检查灯具电源和局域网。',
        Tone.warning,
        Icons.info_outline_rounded,
      ),
      (final error?, _) => (error, Tone.error, Icons.error_outline_rounded),
      (null, final operation?) => (operation, Tone.info, Icons.sync_rounded),
      _ when current == null => (
        '在设备管理中添加灯具。',
        Tone.neutral,
        Icons.info_outline_rounded,
      ),
      _ when current.isBle && !showBleSupply => (
        controller.lightMessage,
        controller.connected ? Tone.success : Tone.info,
        Icons.bluetooth_rounded,
      ),
      _ when !current.signedIn => (
        '请在设备管理中登录灯具。',
        Tone.warning,
        Icons.info_outline_rounded,
      ),
      _ when current.powerUnset => (
        '请在设备管理中设置功率。',
        Tone.warning,
        Icons.info_outline_rounded,
      ),
      _ when controller.syncingLight => (
        controller.lightMessage,
        Tone.info,
        Icons.sync_rounded,
      ),
      _ when lamp?.supplyKind == SupplyKind.normal => (
        supplyLabel(lamp),
        Tone.success,
        Icons.check_circle_outline_rounded,
      ),
      _ when lamp?.supplyKind == SupplyKind.fault => (
        supplyLabel(lamp),
        Tone.error,
        Icons.error_outline_rounded,
      ),
      _
          when lamp?.supplyKind == SupplyKind.weak ||
              lamp?.supplyKind == SupplyKind.limited =>
        (supplyLabel(lamp), Tone.warning, Icons.info_outline_rounded),
      _ => (supplyLabel(lamp), Tone.neutral, Icons.info_outline_rounded),
    };
    return Container(
      constraints: const BoxConstraints(minHeight: 34),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: t.box(color: t.subtle, radius: 8),
      child: Row(
        children: [
          Icon(icon, color: t.tone(tone).foreground, size: 14),
          const SizedBox(width: 6),
          Expanded(
            child: Semantics(
              liveRegion: true,
              child: Text(message, style: t.type(11, color: t.secondary)),
            ),
          ),
          if (offline)
            DeskButton(
              '重试',
              accent: true,
              height: 24,
              onPressed: _retrying || controller.busy || controller.reconnecting
                  ? null
                  : _retry,
            )
          else if (canUseSavedPassword)
            DeskButton(
              '用已保存密码登录',
              quiet: true,
              accent: true,
              height: 28,
              onPressed: controller.busy
                  ? null
                  : () async {
                      final ok = await controller.activateWithSavedPassword(
                        current,
                      );
                      if (!ok &&
                          mounted &&
                          identical(controller.current, current)) {
                        widget.onManage();
                      }
                    },
            ),
        ],
      ),
    );
  }
}

class _MeasureHeight extends SingleChildRenderObjectWidget {
  const _MeasureHeight({required this.onChange, required super.child});
  final ValueChanged<double> onChange;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderMeasureHeight(onChange);

  @override
  void updateRenderObject(
    BuildContext context,
    covariant _RenderMeasureHeight renderObject,
  ) {
    renderObject.onChange = onChange;
  }
}

class _RenderMeasureHeight extends RenderProxyBox {
  _RenderMeasureHeight(this.onChange);
  ValueChanged<double> onChange;
  double? _lastHeight;

  @override
  void performLayout() {
    super.performLayout();
    final height = size.height;
    if (_lastHeight == height) return;
    _lastHeight = height;
    onChange(height);
  }
}
