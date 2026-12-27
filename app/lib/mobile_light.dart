part of 'mobile.dart';

class _Welcome extends StatelessWidget {
  const _Welcome(this.c, {required this.onAdd, required this.onDemo});
  final LampController c;
  final ValueChanged<LinkMode> onAdd;
  final VoidCallback onDemo;
  @override
  Widget build(BuildContext context) => _PageBody(
    centered: true,
    children: [
      const _LampPreview(),
      const SizedBox(height: 16),
      Text(
        '连接你的第一盏灯',
        textAlign: TextAlign.center,
        style: _t.type(26, weight: FontWeight.w600),
      ),
      const SizedBox(height: 12),
      Text(
        switch (c.preferences.mode) {
          LinkMode.lan => '将手机和灯具接入同一局域网，\n或先连接灯具的临时热点。',
          LinkMode.ble => blePairingWindowHint,
          LinkMode.automatic => '用蓝牙近距离配对，或通过局域网\n添加已连接 Wi-Fi 的灯具。',
        },
        textAlign: TextAlign.center,
        style: _t.type(15, color: _t.secondary),
      ),
      const SizedBox(height: 32),
      _AddActions(c, onAdd),
      const SizedBox(height: 8),
      DeskButton(
        '体验模拟设备',
        quiet: true,
        accent: true,
        onPressed: c.busy ? null : onDemo,
      ),
    ],
  );
}

class _LightPage extends StatelessWidget {
  const _LightPage(this.c, {required this.switchLamp, required this.details});
  final LampController c;
  final VoidCallback switchLamp;
  final _Details details;

  String get _feedback {
    final device = c.current;
    if (device == null || !c.connected || c.error != null || c.busy) {
      return c.lightMessage;
    }
    // BLE targets arrive independently of the authenticated power report.
    // DesktopLamp.supply invalidates the report on a new target version.
    final supply = device.supply;
    if (device.isBle) {
      if (c.bleStatus?.dev == true || device.powerUnset) return c.lightMessage;
      final target = c.lamp;
      if (c.syncingLight ||
          (target != null &&
              (target.brightness != c.brightness || target.cct != c.cct))) {
        return '正在同步灯具状态';
      }
      if (!c.canAdjust) return c.lightMessage;
      if (supply == null ||
          supply.version == null ||
          supply.supplyKind == SupplyKind.unavailable) {
        return '灯已开启';
      }
      return supplyLabel(supply);
    }
    return c.canAdjust && !c.syncingLight && supply?.power.isNotEmpty == true
        ? supplyLabel(supply)
        : c.lightMessage;
  }

  @override
  Widget build(BuildContext context) {
    final d = c.current!;
    final on = c.connected && c.lamp?.on == true;
    final ios = isCupertinoLayout(context);
    final color = _temperature(c.cct);
    final action = switch (d) {
      _ when c.missingRoute => '切换到自动模式',
      _ when !c.connected && !d.isBle && !d.requiresLogin => '设置网络',
      _ when d.bleBondLost => '重新配对',
      _ when c.canResumeOfflineBle(d) => '恢复蓝牙重连',
      _ when !c.connected && d.isBle => '重新连接',
      _ when !c.connected => '连接灯具',
      _ when d.powerUnset => '设置功率与亮度',
      _ => null,
    };
    return _PageBody(
      key: ValueKey(d.address),
      centered: true,
      children: [
        Center(
          child: TextButton(
            onPressed: c.busy ? null : switchLamp,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(
                  child: Text(
                    d.name,
                    textAlign: TextAlign.center,
                    style: _t.type(21, weight: FontWeight.w600),
                  ),
                ),
                const SizedBox(width: 6),
                Icon(
                  ios
                      ? CupertinoIcons.chevron_down
                      : Icons.keyboard_arrow_down_rounded,
                  size: 20,
                  color: _t.secondary,
                ),
              ],
            ),
          ),
        ),
        Center(child: DeskStatus(c.linkLabel, tone: linkTone(c))),
        const SizedBox(height: 8),
        _LampPreview(
          cct: c.cct,
          brightness: on ? c.brightness : 0,
          child: Semantics(
            toggled: c.connected ? on : null,
            child: IconButton.filled(
              tooltip: on ? '关灯' : '开灯',
              iconSize: 32,
              style: IconButton.styleFrom(
                minimumSize: const Size.square(72),
                backgroundColor: on ? color : _t.control,
                foregroundColor: on ? _t.canvas : _t.text,
              ),
              onPressed: c.canToggle ? c.togglePower : null,
              icon: Icon(
                ios ? CupertinoIcons.power : Icons.power_settings_new_rounded,
              ),
            ),
          ),
        ),
        // A slider acknowledgement can finish a pending edit without
        // changing the displayed slider value or rebuilding the controls.
        ListenableBuilder(
          listenable: c,
          builder: (_, _) => Text(
            _feedback,
            textAlign: TextAlign.center,
            style: _t.type(
              14,
              color: c.error == null
                  ? _t.secondary
                  : _t.tone(Tone.error).foreground,
            ),
          ),
        ),
        Visibility(
          visible: action != null,
          child: DeskButton(
            action ?? '',
            quiet: true,
            accent: true,
            onPressed: c.busy || c.reconnecting
                ? null
                : () {
                    if (c.missingRoute) {
                      c.updatePreferences(LinkMode.automatic, false);
                    } else if (!d.isBle && !d.requiresLogin) {
                      details(DeviceSetting.network);
                    } else if (d.bleBondLost) {
                      showBlePicker(context, c, pairWith: d);
                    } else if (c.canResumeOfflineBle(d)) {
                      c.resumeSavedBle(d);
                    } else if (c.connected) {
                      details(DeviceSetting.power);
                    } else if (d.isBle) {
                      c.reconnectBle();
                    } else {
                      details();
                    }
                  },
          ),
        ),
        const SizedBox(height: 20),
        _adjust(context, false),
        const SizedBox(height: 12),
        _adjust(context, true),
      ],
    );
  }

  Widget _adjust(BuildContext context, bool spectrum) {
    final ios = isCupertinoLayout(context);
    final title = spectrum ? '色温' : '亮度';
    final unit = spectrum ? ' K' : '%';
    final enabled = c.canAdjust;
    final low = spectrum ? 2700 : c.lamp?.min ?? 1;
    final high = spectrum ? 5000 : c.lamp?.max ?? 100;
    final value = (spectrum ? c.cct : c.brightness).clamp(low, high).toDouble();
    void change(double v) =>
        (spectrum ? c.previewCct : c.previewBrightness)(v.round());
    void commit(double v) =>
        (spectrum ? c.commitCct : c.commitBrightness)(v.round());
    final step = spectrum ? 50.0 : 1.0;
    final next = math.min(high.toDouble(), value + step);
    final previous = math.max(low.toDouble(), value - step);
    final color = spectrum ? _temperature(c.cct) : DeskTokens.warm.last;
    final label = c.lamp == null ? '—' : '${value.round()}$unit';
    const inset = 16.0;
    const overlayRadius = 14.0;
    // Material already insets the track by the overlay radius. Give that
    // space to the slider so the outside halves of both thumbs accept taps.
    final sliderInset = ios ? inset : inset - overlayRadius;
    return Container(
      decoration: _t.box(radius: 20),
      padding: const EdgeInsets.only(top: 14, bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: inset),
            child: Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 12,
              runSpacing: 4,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      spectrum
                          ? ios
                                ? CupertinoIcons.thermometer
                                : Icons.thermostat_rounded
                          : ios
                          ? CupertinoIcons.sun_max
                          : Icons.wb_sunny_outlined,
                      size: 21,
                      color: enabled ? color : _t.muted,
                    ),
                    const SizedBox(width: 8),
                    Text(title, style: _t.type(16)),
                  ],
                ),
                Text(
                  label,
                  style: _t.type(
                    20,
                    mono: true,
                    weight: FontWeight.w600,
                    color: enabled ? _t.text : _t.secondary,
                  ),
                ),
              ],
            ),
          ),
          Padding(
            padding: EdgeInsets.symmetric(horizontal: sliderInset),
            child: SizedBox(
              height: 48,
              child: ios
                  ? Semantics(
                      label: title,
                      value: label,
                      enabled: enabled,
                      slider: true,
                      excludeSemantics: true,
                      increasedValue: !enabled || value == high
                          ? null
                          : '${next.round()}$unit',
                      decreasedValue: !enabled || value == low
                          ? null
                          : '${previous.round()}$unit',
                      onIncrease: !enabled || value == high
                          ? null
                          : () => commit(next),
                      onDecrease: !enabled || value == low
                          ? null
                          : () => commit(previous),
                      child: CupertinoSlider(
                        min: low.toDouble(),
                        max: high.toDouble(),
                        value: value,
                        activeColor: color,
                        onChanged: enabled ? change : null,
                        onChangeEnd: enabled ? commit : null,
                      ),
                    )
                  : SliderTheme(
                      data: SliderTheme.of(context).copyWith(
                        trackHeight: 8,
                        trackShape: LightTrack(spectrum: spectrum),
                        thumbColor: _t.text,
                        thumbShape: const RoundSliderThumbShape(
                          enabledThumbRadius: 10,
                        ),
                        overlayShape: const RoundSliderOverlayShape(
                          overlayRadius: overlayRadius,
                        ),
                      ),
                      child: Slider(
                        min: low.toDouble(),
                        max: high.toDouble(),
                        value: value,
                        semanticFormatterCallback: (v) =>
                            '$title ${v.round()}$unit',
                        onChanged: enabled ? change : null,
                        onChangeEnd: enabled ? commit : null,
                      ),
                    ),
            ),
          ),
          if (spectrum)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: inset),
              child: Wrap(
                alignment: WrapAlignment.spaceBetween,
                runSpacing: 6,
                children: [
                  for (final (name, kelvin) in const [
                    ('暖光', 2700),
                    ('自然光', 4000),
                    ('冷光', 5000),
                  ])
                    Semantics(
                      selected: value == kelvin,
                      child: TextButton(
                        onPressed: enabled ? () => c.commitCct(kelvin) : null,
                        style: TextButton.styleFrom(
                          minimumSize: const Size(64, 48),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 8,
                          ),
                          foregroundColor: _temperature(kelvin),
                          backgroundColor: enabled && value == kelvin
                              ? _t.control
                              : null,
                        ),
                        child: Text(name),
                      ),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

Color _temperature(int cct) => cct <= 4000
    ? Color.lerp(
        DeskTokens.spectrum[0],
        DeskTokens.spectrum[1],
        (cct - 2700) / 1300,
      )!
    : Color.lerp(
        DeskTokens.spectrum[1],
        DeskTokens.spectrum[2],
        (cct - 4000) / 1000,
      )!;

/// The welcome illustration shows both channels. A connected lamp uses its
/// actual target temperature and brightness for both bars.
class _LampPreview extends StatelessWidget {
  const _LampPreview({this.cct, this.brightness = 90, this.child});
  final int? cct;
  final int brightness;
  final Widget? child;
  @override
  Widget build(BuildContext context) {
    final height = MediaQuery.sizeOf(context).height;
    return Center(
      child: SizedBox(
        width: 380,
        height: child == null
            ? (height * .27).clamp(148, 230)
            : (height * .23).clamp(156, 194),
        child: CustomPaint(
          painter: _LampPainter(cct, brightness),
          child: Align(alignment: const Alignment(0, .72), child: child),
        ),
      ),
    );
  }
}

class _LampPainter extends CustomPainter {
  const _LampPainter(this.cct, this.brightness);
  final int? cct;
  final int brightness;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.translate(size.width / 2, 0);
    canvas.scale(size.width / 340, size.height / 200);
    final paint = Paint();
    final level = brightness > 0 ? .22 + .78 * brightness / 100 : 0.0;
    void glow(Rect area, Color color, double alpha) {
      canvas.save();
      canvas.translate(area.center.dx, area.center.dy);
      canvas.scale(area.width / 2, area.height / 2);
      paint.shader = RadialGradient(
        colors: [
          color.withValues(alpha: alpha * level),
          color.withValues(alpha: 0),
        ],
      ).createShader(const Rect.fromLTRB(-1, -1, 1, 1));
      canvas.drawCircle(Offset.zero, 1, paint);
      canvas.restore();
    }

    void bar(Rect rect, double radius, List<Color> colors) {
      paint.shader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: colors,
      ).createShader(rect);
      canvas.drawRRect(
        RRect.fromRectAndRadius(rect, Radius.circular(radius)),
        paint,
      );
    }

    for (final side in [-1.0, 1.0]) {
      canvas.save();
      canvas.scale(side, 1);
      final tint = cct == null
          ? side < 0
                ? const Color(0xffffa638)
                : const Color(0xff5db7ff)
          : _temperature(cct!);
      glow(const Rect.fromLTRB(-45, -8, 170, 188), tint, .27);
      if (cct == null) {
        glow(const Rect.fromLTRB(-50, 135, 149, 195), tint, .32);
        glow(const Rect.fromLTRB(-46, 162, 131, 169), tint, .78);
      }
      canvas.translate(10, 44);
      canvas.rotate(-.11);
      glow(const Rect.fromLTRB(-20, 4, 137, 92), tint, .40);
      glow(const Rect.fromLTRB(-7, 13, 126, 44), tint, .60);
      canvas.restore();
    }
    bar(const Rect.fromLTRB(-25, 38, 25, 62), 6, const [
      Color(0xffdbe1eb),
      Color(0xff657287),
      Color(0xff242b39),
      Color(0xff111622),
    ]);
    bar(const Rect.fromLTRB(-20, 56, 20, 62), 3, const [
      Color(0xfffdaf65),
      Color(0xffde591f),
    ]);
    for (final side in [-1.0, 1.0]) {
      canvas.save();
      canvas.scale(side, 1);
      canvas.translate(10, 44);
      canvas.rotate(-.11);
      bar(const Rect.fromLTRB(0, 0, 120, 24), 5, const [
        Color(0xffe0e5f0),
        Color(0xff8795aa),
        Color(0xff515d72),
        Color(0xff30394a),
        Color(0xff171c26),
        Color(0xff333e52),
      ]);
      bar(const Rect.fromLTRB(2, 13, 118, 16), 1, const [
        Color(0xff121824),
        Color(0xff555f70),
      ]);
      final tint = _temperature(cct ?? (side < 0 ? 2700 : 5000));
      final edge = Color.lerp(_t.strong, tint, level)!;
      final core = Color.lerp(_t.muted, Colors.white, math.sqrt(level))!;
      bar(const Rect.fromLTRB(2, 16, 118, 26), 4, [edge, core, core, edge]);
      canvas.restore();
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_LampPainter oldDelegate) =>
      cct != oldDelegate.cct || brightness != oldDelegate.brightness;
}
