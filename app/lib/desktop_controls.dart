// Keep compatibility with Flutter releases bundling Material.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import 'design.dart';
import 'lamp_connection.dart';
import 'lamp_controller.dart';

Tone linkTone(LampController controller) {
  if (controller.linkLabel.startsWith('模拟')) return Tone.warning;
  if (controller.connected) return Tone.success;
  if (controller.bleOnly || controller.connecting) return Tone.info;
  if (controller.current == null) return Tone.neutral;
  return controller.current?.online == true ? Tone.warning : Tone.error;
}

class LinkBadge extends StatelessWidget {
  const LinkBadge(this.controller, {super.key});
  final LampController controller;
  @override
  Widget build(BuildContext context) =>
      DeskBadge(controller.linkLabel, tone: linkTone(controller), dot: true);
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

/// The visible rail comes from the design tokens; Slider supplies input,
/// focus and accessible range actions for mouse and keyboard.
class DeskSlider extends StatefulWidget {
  const DeskSlider({
    super.key,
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
  State<DeskSlider> createState() => _DeskSliderState();
}

class _DeskSliderState extends State<DeskSlider> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final t = DeskTokens.of(context);
    final ratio =
        (widget.value.clamp(widget.min, widget.max) - widget.min) /
        (widget.max - widget.min);
    final enabled = widget.enabled;
    final info = widget.spectrum ? ' K' : '%';
    return SizedBox(
      height: 32,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final width = constraints.maxWidth;
          final trackWidth = (width - 24).clamp(0.0, width);
          final fill = trackWidth * ratio;
          final gradient = widget.spectrum
              ? const LinearGradient(
                  colors: DeskTokens.spectrum,
                  stops: [0, .27, .5, .7, 1],
                )
              : const LinearGradient(
                  colors: DeskTokens.warm,
                  stops: [0, .45, 1],
                );
          return Stack(
            clipBehavior: Clip.none,
            children: [
              Positioned(
                left: 12,
                right: 12,
                top: 9,
                height: 14,
                child: Container(
                  decoration: t.box(
                    color: t.subtle,
                    stroke: _focused ? t.accent : t.strong,
                    radius: 7,
                  ),
                ),
              ),
              if (enabled || widget.remembered)
                Positioned(
                  left: 12,
                  top: 9,
                  height: 14,
                  width: widget.spectrum ? trackWidth : fill,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(7),
                      color: !widget.spectrum && !enabled
                          ? t.sliderMuted
                          : null,
                      gradient: enabled || widget.spectrum
                          ? LinearGradient(
                              colors: [
                                for (final color in gradient.colors)
                                  enabled
                                      ? color
                                      : Color.lerp(t.sliderMuted, color, .30)!,
                              ],
                              stops: gradient.stops,
                            )
                          : null,
                      boxShadow: enabled && !widget.spectrum && fill > 3
                          ? const [
                              BoxShadow(
                                color: Color(0x26ffaa58),
                                blurRadius: 10,
                              ),
                            ]
                          : null,
                    ),
                  ),
                ),
              if (enabled || widget.remembered)
                Positioned(
                  left: 12 + fill - 18,
                  top: 0,
                  child: IgnorePointer(
                    child: Opacity(
                      opacity: enabled ? 1 : .55,
                      child: const SizedBox.square(
                        dimension: 36,
                        child: Stack(
                          children: [
                            Positioned(
                              left: 6,
                              top: 4,
                              width: 24,
                              height: 24,
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  boxShadow: [
                                    BoxShadow(
                                      color: Color(0x73000000),
                                      offset: Offset(0, 2),
                                      blurRadius: 6,
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            Positioned.fill(
                              child: Glyph('thumb', themed: true),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              Positioned.fill(
                child: Focus(
                  onFocusChange: (value) => setState(() => _focused = value),
                  child: Semantics(
                    label: widget.label,
                    child: SliderTheme(
                      data: SliderThemeData(
                        trackHeight: 0,
                        thumbShape: SliderComponentShape.noThumb,
                        overlayShape: SliderComponentShape.noOverlay,
                        tickMarkShape: SliderTickMarkShape.noTickMark,
                        activeTrackColor: Colors.transparent,
                        inactiveTrackColor: Colors.transparent,
                        disabledActiveTrackColor: Colors.transparent,
                        disabledInactiveTrackColor: Colors.transparent,
                        showValueIndicator: ShowValueIndicator.never,
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                      ),
                      child: Slider(
                        value: widget.value
                            .clamp(widget.min, widget.max)
                            .toDouble(),
                        min: widget.min.toDouble(),
                        max: widget.max.toDouble(),
                        divisions: widget.max - widget.min,
                        semanticFormatterCallback: (value) =>
                            '${value.round()}$info',
                        onChanged: enabled
                            ? (value) => widget.onChanged(value.round())
                            : null,
                        onChangeEnd: enabled
                            ? (value) => widget.onEnd(value.round())
                            : null,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class BrightnessCapsule extends StatelessWidget {
  const BrightnessCapsule(this.controller, {super.key});
  final LampController controller;
  @override
  Widget build(BuildContext context) {
    final t = DeskTokens.of(context);
    final state = controller.lamp;
    final on = state?.on == true;
    final connected = controller.connected;
    final tooltip = on ? '关闭灯光' : '开启灯光';
    return Container(
      height: 52,
      padding: const EdgeInsets.only(left: 4, right: 14),
      decoration: t.box(color: t.slider, radius: 999),
      child: Row(
        children: [
          Tooltip(
            message: tooltip,
            child: Semantics(
              label: tooltip,
              toggled: on,
              enabled: controller.canToggle,
              child: InkWell(
                onTap: controller.canToggle ? controller.togglePower : null,
                borderRadius: BorderRadius.circular(999),
                child: Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: t.subtle,
                    gradient: on && connected
                        ? const LinearGradient(
                            colors: [Color(0xffffaa58), Color(0xffffe1af)],
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                          )
                        : null,
                    boxShadow: on && connected
                        ? const [
                            BoxShadow(color: Color(0x47ffaa58), blurRadius: 14),
                          ]
                        : null,
                  ),
                  child: Center(
                    child: Glyph(on && connected ? 'bulb_on' : 'bulb_off'),
                  ),
                ),
              ),
            ),
          ),
          if (connected && controller.current?.powerUnset == true) ...[
            const SizedBox(width: 10),
            Expanded(
              child: Text('未配置灯具功率 · 暂不可开灯', style: t.type(12, color: t.muted)),
            ),
          ] else ...[
            Expanded(
              child: DeskSlider(
                label: '亮度',
                value: controller.brightness,
                min: state?.min ?? 1,
                max: state?.max ?? 100,
                enabled: controller.canAdjust,
                remembered: connected,
                onChanged: controller.previewBrightness,
                onEnd: controller.commitBrightness,
              ),
            ),
            SizedBox(
              width: 40,
              child: Text(
                connected ? '${controller.brightness}%' : '—',
                textAlign: TextAlign.end,
                style: t.type(13, mono: true, color: on ? t.text : t.muted),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class TemperatureControl extends StatelessWidget {
  const TemperatureControl(this.controller, {super.key, this.quick = false});
  final LampController controller;
  final bool quick;
  @override
  Widget build(BuildContext context) {
    final t = DeskTokens.of(context);
    final body = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: EdgeInsets.symmetric(horizontal: quick ? 0 : 4),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                '色温',
                style: t.type(
                  quick ? 13 : 16,
                  color: quick ? t.secondary : t.text,
                ),
              ),
              Text(
                controller.connected ? '${controller.cct} K' : '— K',
                style: t.type(
                  quick ? 13 : 18,
                  mono: true,
                  weight: FontWeight.w500,
                  color: controller.connected ? t.text : t.muted,
                ),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.only(top: 2),
          child: DeskSlider(
            label: '色温',
            value: controller.cct,
            min: 2700,
            max: 5000,
            enabled: controller.canAdjust,
            remembered: controller.connected,
            spectrum: true,
            onChanged: controller.previewCct,
            onEnd: controller.commitCct,
          ),
        ),
      ],
    );
    return quick
        ? Container(
            height: 76,
            padding: const EdgeInsets.fromLTRB(14, 8, 14, 8),
            decoration: t.box(color: t.slider, radius: 16),
            child: body,
          )
        : body;
  }
}

class ModeSegments extends StatelessWidget {
  const ModeSegments(this.mode, {super.key, required this.onChanged});
  final LinkMode mode;
  final ValueChanged<LinkMode> onChanged;
  @override
  Widget build(BuildContext context) {
    final t = DeskTokens.of(context);
    return Container(
      height: 38,
      padding: const EdgeInsets.all(3),
      decoration: t.box(color: t.slider, radius: 8),
      child: Row(
        children: [
          for (final value in LinkMode.values)
            Expanded(
              child: Semantics(
                selected: value == mode,
                button: true,
                child: InkWell(
                  onTap: () => onChanged(value),
                  borderRadius: BorderRadius.circular(6),
                  child: Container(
                    alignment: Alignment.center,
                    decoration: value == mode
                        ? t.box(color: t.surface, stroke: t.strong, radius: 6)
                        : null,
                    child: Text(
                      value.label,
                      style: t.type(
                        13,
                        color: value == mode ? t.text : t.secondary,
                        weight: value == mode
                            ? FontWeight.w500
                            : FontWeight.w400,
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class ConnectionPreferenceControls extends StatefulWidget {
  const ConnectionPreferenceControls(
    this.controller, {
    super.key,
    required this.onSave,
  });
  final LampController controller;
  final VoidCallback onSave;
  @override
  State<ConnectionPreferenceControls> createState() =>
      _ConnectionPreferenceControlsState();
}

class _ConnectionPreferenceControlsState
    extends State<ConnectionPreferenceControls> {
  late LinkMode _mode = widget.controller.preferences.mode;
  late bool _demo = widget.controller.preferences.demo;
  bool _saving = false;
  @override
  Widget build(BuildContext context) {
    final t = DeskTokens.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: t.box(color: t.subtle, radius: 8),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text('当前实际链路', style: t.type(13, color: t.secondary)),
              LinkBadge(widget.controller),
            ],
          ),
        ),
        const SizedBox(height: 10),
        Text('连接偏好', style: t.type(13, color: t.secondary)),
        const SizedBox(height: 6),
        ModeSegments(
          _mode,
          onChanged: (value) => setState(() => _mode = value),
        ),
        const SizedBox(height: 6),
        const Caption('自动模式优先使用局域网，实机管理与 OTA 走 LAN。'),
        const SizedBox(height: 9),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          decoration: t.box(color: t.subtle, radius: 8),
          child: Row(
            children: [
              const Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [Text('模拟设备'), Caption('离线体验，状态在模拟链路间延续')],
                ),
              ),
              DeskToggle(
                value: _demo,
                label: '模拟设备',
                onChanged: _saving
                    ? null
                    : (value) => setState(() => _demo = value),
              ),
            ],
          ),
        ),
        if (_mode == LinkMode.ble && !_demo) ...[
          const SizedBox(height: 8),
          const Notice(
            'BLE 固件能力',
            '实机 BLE 控灯需要灯端 GATT 服务。',
            tone: Tone.warning,
          ),
        ],
        const SizedBox(height: 10),
        DeskButton(
          '保存并返回控灯',
          primary: true,
          onPressed: _saving || widget.controller.busy
              ? null
              : () async {
                  setState(() => _saving = true);
                  await widget.controller.updatePreferences(_mode, _demo);
                  if (mounted) {
                    setState(() => _saving = false);
                    widget.onSave();
                  }
                },
        ),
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
  int? _height;

  void _size(double rawHeight) {
    if (!rawHeight.isFinite || rawHeight <= 0) return;
    final height = (rawHeight - 0.01).ceil();
    if (_height == height) return;
    _height = height;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _height == height) widget.onResize(height);
    });
  }

  @override
  Widget build(BuildContext context) {
    final t = DeskTokens.of(context);
    final current = widget.controller.current;
    final devices = widget.controller.devices;
    final preferences = widget.showPreferences;
    final lamp = widget.controller.lamp;
    final supplyBlocked =
        lamp != null &&
        !lamp.on &&
        !lamp.canStart &&
        lamp.supplyKind != SupplyKind.normal &&
        lamp.supplyKind != SupplyKind.limited;
    final showNotice =
        current?.powerUnset == true ||
        !widget.controller.connected ||
        supplyBlocked;
    return Material(
      color: t.surface,
      child: SizedBox.expand(
        child: SingleChildScrollView(
          child: _MeasureHeight(
            onChange: _size,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
              child: preferences
                  ? Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          children: [
                            DeskButton(
                              '←',
                              quiet: true,
                              accent: true,
                              onPressed: () => widget.onPreferences(false),
                            ),
                            Text(
                              '本机连接偏好',
                              style: t.type(16, weight: FontWeight.w500),
                            ),
                            const Spacer(),
                            const DeskBadge('仅影响本机', tone: Tone.neutral),
                          ],
                        ),
                        const SizedBox(height: 7),
                        ConnectionPreferenceControls(
                          widget.controller,
                          onSave: () => widget.onPreferences(false),
                        ),
                      ],
                    )
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          children: [
                            Flexible(
                              child: Semantics(
                                button: devices.length > 1,
                                expanded: devices.length > 1 ? _expanded : null,
                                child: InkWell(
                                  onTap: devices.length > 1
                                      ? () => setState(
                                          () => _expanded = !_expanded,
                                        )
                                      : null,
                                  borderRadius: BorderRadius.circular(8),
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                      vertical: 6,
                                    ),
                                    decoration: devices.length > 1
                                        ? t.box(
                                            color: _expanded
                                                ? t.accentSoft
                                                : t.subtle,
                                            stroke: _expanded
                                                ? t.accent
                                                : t.border,
                                            radius: 8,
                                          )
                                        : null,
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Flexible(
                                          child: Text(
                                            current?.name ?? '玄晖',
                                            overflow: TextOverflow.ellipsis,
                                            style: t.type(
                                              14,
                                              weight: FontWeight.w500,
                                            ),
                                          ),
                                        ),
                                        if (devices.length > 1) ...[
                                          const SizedBox(width: 5),
                                          const Glyph('chevron', themed: true),
                                        ],
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            LinkBadge(widget.controller),
                            const SizedBox(width: 6),
                            Semantics(
                              button: true,
                              label: '设备管理',
                              child: Tooltip(
                                message: '设备管理',
                                excludeFromSemantics: true,
                                child: InkWell(
                                  onTap: widget.onManage,
                                  borderRadius: BorderRadius.circular(8),
                                  child: Container(
                                    width: 32,
                                    height: 32,
                                    alignment: Alignment.center,
                                    decoration: t.box(
                                      color: t.subtle,
                                      radius: 8,
                                    ),
                                    child: const Glyph(
                                      'settings',
                                      themed: true,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                        if (_expanded) ...[
                          const SizedBox(height: 9),
                          Container(
                            constraints: const BoxConstraints(maxHeight: 182),
                            padding: const EdgeInsets.all(7),
                            decoration: t.box(
                              color: t.subtle,
                              stroke: t.strong,
                            ),
                            child: SingleChildScrollView(
                              child: Column(
                                children: [
                                  for (final device in devices)
                                    InkWell(
                                      onTap: () {
                                        widget.controller.select(device);
                                        setState(() => _expanded = false);
                                      },
                                      borderRadius: BorderRadius.circular(8),
                                      child: Container(
                                        height: 36,
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 9,
                                        ),
                                        decoration: device == current
                                            ? t.box(
                                                color: t.accentSoft,
                                                stroke: t.accent,
                                                radius: 8,
                                              )
                                            : null,
                                        child: Row(
                                          children: [
                                            Glyph(
                                              !device.online
                                                  ? 'device_red'
                                                  : device.powerUnset ||
                                                        !device.signedIn
                                                  ? 'device_yellow'
                                                  : 'device_green',
                                              themed: true,
                                            ),
                                            const SizedBox(width: 8),
                                            Expanded(
                                              child: Text(
                                                device.name,
                                                overflow: TextOverflow.ellipsis,
                                              ),
                                            ),
                                            Text(
                                              device.powerUnset
                                                  ? '待配置功率'
                                                  : !device.online
                                                  ? '离线'
                                                  : device.demo
                                                  ? '模拟'
                                                  : device.signedIn
                                                  ? 'LAN'
                                                  : '待登录',
                                              style: t.type(12, color: t.muted),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          ),
                        ],
                        const SizedBox(height: 10),
                        BrightnessCapsule(widget.controller),
                        const SizedBox(height: 10),
                        TemperatureControl(widget.controller, quick: true),
                        if (showNotice) ...[
                          const SizedBox(height: 9),
                          Notice(
                            widget.controller.lightMessage,
                            current?.powerUnset == true
                                ? '在设备管理中设置功率与亮度。'
                                : '',
                            tone:
                                current != null &&
                                    !current.online &&
                                    !widget.controller.bleOnly
                                ? Tone.error
                                : Tone.warning,
                          ),
                          if (current?.powerUnset == true)
                            Align(
                              alignment: Alignment.centerRight,
                              child: DeskButton(
                                '前往功率与亮度 →',
                                quiet: true,
                                accent: true,
                                height: 30,
                                onPressed: widget.onManage,
                              ),
                            )
                          else if (!widget.controller.connected &&
                              !widget.controller.bleOnly)
                            Align(
                              alignment: Alignment.centerRight,
                              child: DeskButton(
                                current == null
                                    ? '添加灯具 →'
                                    : current.online &&
                                          !current.signedIn &&
                                          current.hasSavedPassword
                                    ? '使用已保存凭据登录 →'
                                    : current.online && !current.signedIn
                                    ? '前往登录 →'
                                    : '打开设备管理 →',
                                quiet: true,
                                accent: true,
                                height: 30,
                                onPressed: widget.controller.busy
                                    ? null
                                    : () async {
                                        if (current != null &&
                                            current.online &&
                                            !current.signedIn &&
                                            current.hasSavedPassword) {
                                          final ok = await widget.controller
                                              .activateWithSavedPassword(
                                                current,
                                              );
                                          if (!ok && mounted) {
                                            widget.onManage();
                                          }
                                          return;
                                        }
                                        widget.onManage();
                                      },
                              ),
                            ),
                        ],
                        const SizedBox(height: 6),
                        Row(
                          children: [
                            Expanded(
                              child: Caption(
                                widget.controller.connected
                                    ? (current?.light?.needsFastPoll == true
                                          ? widget.controller.lightMessage
                                          : supplyLabel(current?.light))
                                    : (current?.address ??
                                          widget
                                              .controller
                                              .preferences
                                              .mode
                                              .label),
                              ),
                            ),
                            DeskButton(
                              '连接偏好',
                              quiet: true,
                              accent: true,
                              height: 30,
                              onPressed: () => widget.onPreferences(true),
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
