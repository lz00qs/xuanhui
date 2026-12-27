// ignore: deprecated_member_use
import 'package:flutter/cupertino.dart';
// Keep compatibility with Flutter releases bundling Material.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

enum Tone { info, success, warning, error, neutral }

// The same pages also appear in compact desktop windows, so screen width
// alone cannot determine whether to use touch controls.
class _MobileLayout extends ThemeExtension<_MobileLayout> {
  const _MobileLayout();
  @override
  _MobileLayout copyWith() => this;
  @override
  _MobileLayout lerp(_MobileLayout? other, double t) => this;
}

bool isMobileLayout(BuildContext context) =>
    Theme.of(context).extension<_MobileLayout>() != null;

bool isCupertinoLayout(BuildContext context) =>
    isMobileLayout(context) && Theme.of(context).platform == TargetPlatform.iOS;

/// Shared dark palette for the desktop windows, dialogs and controls.
class DeskTokens {
  const DeskTokens();

  static const warm = [Color(0xfff0ab67), Color(0xfff9d5a2)];
  static const spectrum = [
    Color(0xfff0ab67),
    Color(0xfffaebd5),
    Color(0xff9acbff),
  ];

  Color get canvas => const Color(0xff16181d);
  Color get surface => const Color(0xff1d2026);
  Color get subtle => const Color(0xff171a20);
  Color get border => const Color(0xff2c323c);
  Color get line => const Color(0xff262b33);
  Color get strong => const Color(0xff3b4350);
  Color get text => const Color(0xfff1f3f7);
  Color get secondary => const Color(0xffb9c1cf);
  Color get muted => const Color(0xff989fae);
  Color get accent => const Color(0xff84b7ff);
  Color get accentSoft => const Color(0xff273b55);
  Color get onAccent => const Color(0xff101b2b);
  Color get control => const Color(0xff282d36);
  Color get sliderMuted => const Color(0xff5e687a);

  ({Color background, Color stroke, Color foreground}) tone(Tone tone) =>
      switch (tone) {
        Tone.info => (background: control, stroke: border, foreground: accent),
        Tone.success => const (
          background: Color(0xff202e29),
          stroke: Color(0xff314339),
          foreground: Color(0xff88d7b2),
        ),
        Tone.warning => const (
          background: Color(0xff322b23),
          stroke: Color(0xff4a3f30),
          foreground: Color(0xfff3c47b),
        ),
        Tone.error => const (
          background: Color(0xff352729),
          stroke: Color(0xff59383d),
          foreground: Color(0xfff3a5a8),
        ),
        Tone.neutral => (
          background: subtle,
          stroke: border,
          foreground: secondary,
        ),
      };

  /// Compact desktop type scale: 20 / 15 / 13 / 12 / 11.
  static double lineHeight(double size) => switch (size) {
    <= 11 => 15,
    <= 12 => 16,
    <= 13 => 18,
    <= 14 => 20,
    <= 15 => 20,
    <= 20 => 26,
    _ => size * 1.4,
  };

  TextStyle type(
    double size, {
    Color? color,
    FontWeight weight = FontWeight.w400,
    bool mono = false,
  }) {
    return TextStyle(
      fontFamily: mono ? 'JetBrains Mono' : 'Noto Sans SC',
      fontFamilyFallback: mono ? const ['Noto Sans SC'] : null,
      fontSize: size,
      height: lineHeight(size) / size,
      color: color ?? text,
      fontWeight: weight,
    );
  }

  BoxDecoration box({Color? color, Color? stroke, double radius = 10}) =>
      BoxDecoration(
        color: color ?? surface,
        border: Border.all(color: stroke ?? border),
        borderRadius: BorderRadius.circular(radius),
      );

  ThemeData mobileTheme() {
    final base = theme();
    final colors = base.colorScheme.copyWith(
      secondaryContainer: accentSoft,
      onSecondaryContainer: accent,
      surfaceContainerLow: surface,
    );
    final input = OutlineInputBorder(
      borderRadius: BorderRadius.circular(12),
      borderSide: BorderSide(color: strong),
    );
    return ThemeData(
      useMaterial3: true,
      extensions: const [_MobileLayout()],
      colorScheme: colors,
      scaffoldBackgroundColor: canvas,
      dividerColor: border,
      visualDensity: VisualDensity.standard,
      materialTapTargetSize: MaterialTapTargetSize.padded,
      cupertinoOverrideTheme: CupertinoThemeData(
        brightness: Brightness.dark,
        primaryColor: accent,
        barBackgroundColor: surface,
        scaffoldBackgroundColor: canvas,
      ),
      appBarTheme: AppBarThemeData(
        backgroundColor: canvas,
        surfaceTintColor: Colors.transparent,
        titleTextStyle: type(22, weight: FontWeight.w600),
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: surface,
        indicatorColor: accentSoft,
        elevation: 0,
        labelTextStyle: WidgetStateProperty.resolveWith(
          (states) => type(
            12,
            color: states.contains(WidgetState.selected) ? accent : secondary,
          ),
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: surface,
        insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
        titleTextStyle: type(20, weight: FontWeight.w600),
        contentTextStyle: type(15, color: secondary),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: subtle,
        labelStyle: type(15, color: secondary),
        hintStyle: type(15, color: muted),
        border: input,
        enabledBorder: input,
        focusedBorder: input.copyWith(
          borderSide: BorderSide(color: accent, width: 2),
        ),
      ),
    );
  }

  ThemeData theme() {
    final scheme =
        ColorScheme.fromSeed(
          seedColor: accent,
          brightness: Brightness.dark,
        ).copyWith(
          primary: accent,
          onPrimary: onAccent,
          surface: surface,
          onSurface: text,
          onSurfaceVariant: secondary,
          surfaceContainer: control,
          error: tone(Tone.error).foreground,
          outline: strong,
        );
    OutlineInputBorder input(Color color, [double width = 1]) =>
        OutlineInputBorder(
          borderRadius: BorderRadius.circular(6),
          borderSide: BorderSide(color: color, width: width),
        );
    return ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      fontFamily: 'Noto Sans SC',
      scaffoldBackgroundColor: canvas,
      dividerColor: border,
      focusColor: accent.withValues(alpha: .24),
      visualDensity: VisualDensity.compact,
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
      textTheme: TextTheme(
        bodyLarge: type(13),
        bodyMedium: type(13),
        bodySmall: type(12, color: secondary),
        labelLarge: type(12, weight: FontWeight.w500),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: surface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(color: border),
        ),
        titleTextStyle: type(17, weight: FontWeight.w600),
        contentTextStyle: type(13, color: secondary),
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: surface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(8),
          side: BorderSide(color: border),
        ),
        textStyle: type(12),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: subtle,
        isDense: true,
        hintStyle: type(12, color: muted),
        labelStyle: type(12, color: secondary),
        // Compact density subtracts 4 px per side from the vertical padding.
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 10,
          vertical: 12,
        ),
        enabledBorder: input(border),
        focusedBorder: input(accent, 2),
        disabledBorder: input(line),
        errorBorder: input(tone(Tone.error).stroke),
        focusedErrorBorder: input(tone(Tone.error).foreground, 2),
      ),
    );
  }
}

class Glyph extends StatelessWidget {
  const Glyph(
    this.name, {
    super.key,
    this.themed = false,
    this.tint,
    this.size,
  });
  final String name;
  final double? size;

  /// Compact target sizes; the exported SVGs keep their original viewBox.
  static const _compact = <String, Size>{
    'toggle_on': Size(36, 20),
    'toggle_off': Size(36, 20),
    'thumb': Size(28, 28),
    'check': Size(16, 16),
    'error': Size(16, 16),
    'info': Size(16, 16),
    'warning': Size(16, 16),
    'eye': Size(16, 16),
    'eye_off': Size(16, 16),
    'file': Size(16, 16),
    'wifi': Size(16, 16),
    'wifi_strong': Size(16, 16),
    'settings': Size(16, 16),
    'chevron': Size(14, 14),
    'copy': Size(14, 14),
    'lock': Size(14, 14),
    'unlock': Size(14, 14),
    'refresh': Size(14, 14),
    'next': Size(14, 14),
    'plus': Size(14, 14),
    'monitor': Size(14, 14),
    'logout': Size(14, 14),
  };
  final bool themed;
  final Color? tint;
  @override
  Widget build(BuildContext context) {
    final variant = themed ? '_dark' : '';
    final target = _compact[name];
    return SvgPicture.asset(
      'assets/figma/$name$variant.svg',
      width: size ?? target?.width,
      height: size ?? target?.height,
      colorFilter: tint == null
          ? null
          : ColorFilter.mode(tint!, BlendMode.srcIn),
      excludeFromSemantics: true,
    );
  }
}

class LampIcon extends StatelessWidget {
  const LampIcon({super.key, this.size, this.color});

  final double? size;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final theme = IconTheme.of(context);
    return Glyph('lamp', size: size ?? theme.size, tint: color ?? theme.color);
  }
}

class DeskButton extends StatelessWidget {
  const DeskButton(
    this.label, {
    super.key,
    this.onPressed,
    this.primary = false,
    this.quiet = false,
    this.icon,
    this.accent = false,
    this.danger = false,
    this.height = 30,
  });
  final String label;
  final VoidCallback? onPressed;
  final bool primary;
  final bool quiet;
  final bool accent;
  final bool danger;
  final Widget? icon;
  final double height;

  @override
  Widget build(BuildContext context) {
    const t = DeskTokens();
    final error = t.tone(Tone.error);
    final color = danger
        ? error.foreground
        : accent
        ? t.accent
        : t.text;
    final mobile = isMobileLayout(context);
    final vertical = mobile ? 8.0 : 2.0;
    final content = Wrap(
      alignment: WrapAlignment.center,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: mobile ? 8 : 5,
      runSpacing: mobile ? 6 : 0,
      children: [
        ?icon,
        Text(label, textAlign: mobile ? TextAlign.center : null),
      ],
    );
    final labelStyle = t.type(mobile ? 15 : 12, weight: FontWeight.w500);
    if (isCupertinoLayout(context)) {
      return CupertinoButton(
        color: primary
            ? t.accent
            : quiet
            ? null
            : t.control,
        foregroundColor: primary ? t.onAccent : color,
        onPressed: onPressed,
        padding: EdgeInsets.symmetric(horizontal: quiet ? 6 : 12, vertical: 8),
        child: DefaultTextStyle.merge(
          style: labelStyle.copyWith(
            color: onPressed == null
                ? t.muted
                : primary
                ? t.onAccent
                : color,
          ),
          child: content,
        ),
      );
    }
    final minimum = mobile ? const Size(48, 48) : Size(0, height);
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(mobile ? 24 : 6),
    );
    if (primary) {
      return FilledButton(
        onPressed: onPressed,
        style: FilledButton.styleFrom(
          minimumSize: minimum,
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          visualDensity: VisualDensity.standard,
          shape: shape,
          textStyle: labelStyle,
          padding: EdgeInsets.symmetric(horizontal: 12, vertical: vertical),
          foregroundColor: t.onAccent,
          backgroundColor: t.accent,
        ),
        child: content,
      );
    }
    if (quiet) {
      return TextButton(
        onPressed: onPressed,
        style: TextButton.styleFrom(
          minimumSize: minimum,
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          visualDensity: VisualDensity.standard,
          shape: shape,
          textStyle: labelStyle,
          foregroundColor: color,
          padding: EdgeInsets.symmetric(horizontal: 6, vertical: vertical),
        ),
        child: content,
      );
    }
    return OutlinedButton(
      onPressed: onPressed,
      style: OutlinedButton.styleFrom(
        minimumSize: minimum,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        visualDensity: VisualDensity.standard,
        shape: shape,
        textStyle: labelStyle,
        foregroundColor: color,
        side: BorderSide(color: danger ? error.stroke : t.strong),
        backgroundColor: danger
            ? error.background
            : accent
            ? t.accentSoft
            : t.control,
        padding: EdgeInsets.symmetric(horizontal: 10, vertical: vertical),
      ),
      child: content,
    );
  }
}

class DeskBadge extends StatelessWidget {
  const DeskBadge(
    this.text, {
    super.key,
    this.tone = Tone.info,
    this.dot = false,
  });
  final String text;
  final Tone tone;
  final bool dot;
  @override
  Widget build(BuildContext context) {
    const t = DeskTokens();
    final palette = t.tone(tone);
    if (dot) return DeskStatus(text, tone: tone);
    final mobile = isMobileLayout(context);
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: mobile ? 8 : 7,
        vertical: mobile ? 4 : 2,
      ),
      decoration: t.box(color: t.control, radius: 6),
      child: Text(
        text,
        style: t.type(
          mobile ? 13 : 11,
          color: palette.foreground,
          weight: FontWeight.w500,
        ),
      ),
    );
  }
}

class DeskStatus extends StatelessWidget {
  const DeskStatus(this.label, {super.key, required this.tone});
  final String label;
  final Tone tone;

  @override
  Widget build(BuildContext context) {
    const t = DeskTokens();
    final foreground = t.tone(tone).foreground;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox.square(
          dimension: 5,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: foreground,
              shape: BoxShape.circle,
            ),
          ),
        ),
        const SizedBox(width: 5),
        Flexible(
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: t.type(
              isMobileLayout(context) ? 14 : 11,
              color: t.secondary,
            ),
          ),
        ),
      ],
    );
  }
}

class DeskCard extends StatelessWidget {
  const DeskCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(16),
    this.color,
  });
  final Widget child;
  final EdgeInsets padding;
  final Color? color;
  @override
  Widget build(BuildContext context) => Container(
    decoration: const DeskTokens().box(
      color: color,
      radius: isMobileLayout(context) ? 18 : 10,
    ),
    padding: padding,
    child: child,
  );
}

class Notice extends StatelessWidget {
  const Notice(this.title, this.detail, {super.key, this.tone = Tone.info});
  final String title;
  final String detail;
  final Tone tone;

  @override
  Widget build(BuildContext context) {
    const t = DeskTokens();
    final palette = t.tone(tone);
    final icon = switch (tone) {
      Tone.warning => Icons.warning_amber_rounded,
      Tone.error => Icons.error_outline_rounded,
      Tone.success => Icons.check_circle_outline_rounded,
      _ => Icons.info_outline_rounded,
    };
    final mobile = isMobileLayout(context);
    final titleStyle = t.type(
      mobile ? 15 : 13,
      color: palette.foreground,
      weight: FontWeight.w500,
    );
    final titleLine =
        MediaQuery.textScalerOf(context).scale(titleStyle.fontSize!) *
        titleStyle.height!;
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: t.box(radius: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: EdgeInsets.only(
              top: mobile && titleLine > 16 ? (titleLine - 16) / 2 : 0,
            ),
            child: Icon(icon, size: 16, color: palette.foreground),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: titleStyle),
                if (mobile && detail.isNotEmpty) const SizedBox(height: 4),
                if (detail.isNotEmpty)
                  Text(
                    detail,
                    style: t.type(mobile ? 14 : 12, color: t.secondary),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class Caption extends StatelessWidget {
  const Caption(this.text, {super.key});
  final String text;
  @override
  Widget build(BuildContext context) {
    const t = DeskTokens();
    return Text(
      text,
      style: t.type(isMobileLayout(context) ? 14 : 11, color: t.muted),
    );
  }
}

class DeskToggle extends StatelessWidget {
  const DeskToggle({
    super.key,
    required this.value,
    required this.onChanged,
    required this.label,
  });
  final bool value;
  final ValueChanged<bool>? onChanged;
  final String label;
  @override
  Widget build(BuildContext context) {
    const t = DeskTokens();
    final enabled = onChanged != null;
    if (isMobileLayout(context)) {
      return Semantics(
        label: label,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48, minWidth: 48),
          child: Switch.adaptive(value: value, onChanged: onChanged),
        ),
      );
    }
    return Semantics(
      label: label,
      toggled: value,
      enabled: enabled,
      child: InkWell(
        borderRadius: BorderRadius.circular(6),
        onTap: enabled ? () => onChanged!(!value) : null,
        child: SizedBox(
          width: 44,
          height: 32,
          child: Center(
            child: Container(
              width: 36,
              height: 20,
              padding: const EdgeInsets.symmetric(horizontal: 2),
              alignment: value ? Alignment.centerRight : Alignment.centerLeft,
              decoration: t.box(
                color: value && enabled ? t.accent : t.control,
                stroke: value && enabled ? t.accent : t.strong,
                radius: 999,
              ),
              child: SizedBox.square(
                dimension: 14,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: value && enabled ? t.onAccent : t.muted,
                    shape: BoxShape.circle,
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

Future<bool> confirmDeviceAction(
  BuildContext context, {
  required String title,
  required String detail,
  required String action,
  bool destructive = false,
}) async {
  if (isCupertinoLayout(context)) {
    return await showCupertinoDialog<bool>(
          context: context,
          useRootNavigator: false,
          builder: (ctx) => CupertinoAlertDialog(
            title: Text(title),
            content: Text(detail),
            actions: [
              CupertinoDialogAction(
                isDefaultAction: destructive,
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('取消'),
              ),
              CupertinoDialogAction(
                isDestructiveAction: destructive,
                isDefaultAction: !destructive,
                onPressed: () => Navigator.pop(ctx, true),
                child: Text(action),
              ),
            ],
          ),
        ) ??
        false;
  }
  return await showDialog<bool>(
        context: context,
        useRootNavigator: false,
        builder: (ctx) => AlertDialog(
          title: Text(title),
          scrollable: true,
          content: Text(detail),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('取消'),
            ),
            DeskButton(
              action,
              danger: destructive,
              primary: !destructive,
              onPressed: () => Navigator.pop(ctx, true),
            ),
          ],
        ),
      ) ??
      false;
}
