// Keep compatibility with Flutter releases bundling Material.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

enum Tone { info, success, warning, error, neutral }

/// Semantic modes from the Desktop App token reference (Figma 83:3).
class DeskTokens {
  const DeskTokens(this.dark);
  final bool dark;

  static DeskTokens of(BuildContext context) =>
      DeskTokens(Theme.of(context).brightness == Brightness.dark);

  static const warm = [Color(0xffffaa58), Color(0xffffce91), Color(0xfffff1d8)];
  static const spectrum = [
    Color(0xffffaa58),
    Color(0xffffd59e),
    Color(0xfffff1d9),
    Color(0xffebf5ff),
    Color(0xff94c9ff),
  ];

  Color get canvas => choice(0xff0a0d14, 0xfff7f6f2);
  Color get surface => choice(0xff121620, 0xffffffff);
  Color get subtle => choice(0xff0d1119, 0xfff0efe9);
  Color get border => choice(0xff242c3d, 0xffdfddd5);
  Color get line => choice(0xff161b26, 0xffeae8e1);
  Color get strong => choice(0xff333e54, 0xffc5c2b8);
  Color get text => choice(0xfff4f6fa, 0xff18181b);
  Color get secondary => choice(0xff94a3b8, 0xff4d4b45);
  Color get muted => choice(0xff64748b, 0xff6e6c64);
  Color get accent => choice(0xff38bdf8, 0xffb45309);
  Color get accentText => choice(0xff38bdf8, 0xff9a4408);
  Color get accentSoft => choice(0xff0f2334, 0xfffffbeb);
  Color get onAccent => choice(0xff080c14, 0xffffffff);
  Color get slider => choice(0xff1d2331, 0xffeae8e1);
  Color get sliderFill => choice(0xfffcd34d, 0xffd97706);
  Color get sliderMuted => choice(0xff475569, 0xffc5c2b8);

  Color choice(int dark, int light) => Color(this.dark ? dark : light);
  ({Color background, Color stroke, Color foreground}) tone(Tone tone) =>
      switch (tone) {
        Tone.info => (
          background: choice(0xff0f2133, 0xffeff6ff),
          stroke: choice(0xff1e496e, 0xffbfdbfe),
          foreground: choice(0xff7dd3fc, 0xff1d4ed8),
        ),
        Tone.success => (
          background: choice(0xff0b261e, 0xffecfdf5),
          stroke: choice(0xff14533c, 0xffa7f3d0),
          foreground: choice(0xff4ade80, 0xff047857),
        ),
        Tone.warning => (
          background: choice(0xff281d0b, 0xfffffbeb),
          stroke: choice(0xff784a12, 0xfffde68a),
          foreground: choice(0xfffcd34d, 0xff9a4408),
        ),
        Tone.error => (
          background: choice(0xff2a1216, 0xfffef2f2),
          stroke: choice(0xff7f1d2b, 0xfffecaca),
          foreground: choice(0xfffca5a5, 0xffb91c1c),
        ),
        Tone.neutral => (
          background: subtle,
          stroke: border,
          foreground: secondary,
        ),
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
      height:
          (size == 24
              ? 34
              : size >= 16
              ? size + 8
              : size + 6) /
          size,
      color: color ?? text,
      fontWeight: weight,
    );
  }

  BoxDecoration box({Color? color, Color? stroke, double radius = 12}) =>
      BoxDecoration(
        color: color ?? surface,
        border: Border.all(color: stroke ?? border),
        borderRadius: BorderRadius.circular(radius),
      );

  ThemeData theme() {
    final brightness = dark ? Brightness.dark : Brightness.light;
    final scheme =
        ColorScheme.fromSeed(
          seedColor: accent,
          brightness: brightness,
        ).copyWith(
          primary: accent,
          onPrimary: onAccent,
          surface: surface,
          onSurface: text,
          error: tone(Tone.error).foreground,
          outline: strong,
        );
    OutlineInputBorder input(Color color, [double width = 1]) =>
        OutlineInputBorder(
          borderRadius: BorderRadius.circular(8),
          borderSide: BorderSide(color: color, width: width),
        );
    return ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      fontFamily: 'Noto Sans SC',
      scaffoldBackgroundColor: canvas,
      textTheme: TextTheme(
        bodyMedium: type(14),
        bodySmall: type(13, color: secondary),
        labelLarge: type(14, weight: FontWeight.w500),
      ),
      dialogTheme: DialogThemeData(backgroundColor: surface),
      popupMenuTheme: PopupMenuThemeData(
        color: surface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
          side: BorderSide(color: border),
        ),
        textStyle: type(13),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: subtle,
        isDense: true,
        hintStyle: type(13, color: muted),
        labelStyle: type(13, color: secondary),
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 12,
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
  const Glyph(this.name, {super.key, this.themed = false, this.tint});
  final String name;
  final bool themed;
  final Color? tint;
  @override
  Widget build(BuildContext context) {
    final variant = themed
        ? (DeskTokens.of(context).dark ? '_dark' : '_light')
        : '';
    return SvgPicture.asset(
      'assets/figma/$name$variant.svg',
      colorFilter: tint == null
          ? null
          : ColorFilter.mode(tint!, BlendMode.srcIn),
      excludeFromSemantics: true,
    );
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
    this.height = 38,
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
    final t = DeskTokens.of(context);
    final error = t.tone(Tone.error);
    final color = danger
        ? error.foreground
        : accent
        ? t.accentText
        : t.text;
    final content = Wrap(
      alignment: WrapAlignment.center,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 6,
      children: [?icon, Text(label)],
    );
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(8),
    );
    if (primary) {
      return FilledButton(
        onPressed: onPressed,
        style: FilledButton.styleFrom(
          minimumSize: Size(0, height),
          shape: shape,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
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
          minimumSize: Size(0, height),
          shape: shape,
          foregroundColor: color,
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        ),
        child: content,
      );
    }
    return OutlinedButton(
      onPressed: onPressed,
      style: OutlinedButton.styleFrom(
        minimumSize: Size(0, height),
        shape: shape,
        foregroundColor: color,
        side: BorderSide(
          color: danger
              ? error.stroke
              : accent
              ? t.accent
              : t.strong,
        ),
        backgroundColor: danger
            ? error.background
            : accent
            ? t.accentSoft
            : t.slider,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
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
    final t = DeskTokens.of(context);
    final palette = t.tone(tone);
    final glyph = switch (tone) {
      Tone.success => Glyph('dot_green', themed: true),
      Tone.info => const Glyph('dot_blue'),
      _ => Glyph('dot_blue', tint: palette.foreground),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: t.box(
        color: palette.background,
        stroke: palette.stroke,
        radius: 999,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (dot) ...[glyph, const SizedBox(width: 4)],
          Text(
            text,
            style: t
                .type(12, color: palette.foreground, weight: FontWeight.w500)
                .copyWith(height: 16 / 12),
          ),
        ],
      ),
    );
  }
}

class DeskCard extends StatelessWidget {
  const DeskCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(20),
    this.color,
  });
  final Widget child;
  final EdgeInsets padding;
  final Color? color;
  @override
  Widget build(BuildContext context) => Container(
    decoration: DeskTokens.of(context).box(color: color),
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
    final t = DeskTokens.of(context);
    final palette = t.tone(tone);
    final icon = switch (tone) {
      Tone.warning => 'warning',
      Tone.error => 'error',
      Tone.success => 'check',
      _ => 'info',
    };
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: t.box(
        color: palette.background,
        stroke: palette.stroke,
        radius: 8,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Glyph(icon),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: t.type(
                    14,
                    color: palette.foreground,
                    weight: FontWeight.w500,
                  ),
                ),
                if (detail.isNotEmpty)
                  Text(detail, style: t.type(13, color: palette.foreground)),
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
    final t = DeskTokens.of(context);
    return Text(text, style: t.type(12, color: t.muted));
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
  Widget build(BuildContext context) => Semantics(
    label: label,
    toggled: value,
    enabled: onChanged != null,
    child: InkWell(
      borderRadius: BorderRadius.circular(999),
      onTap: onChanged == null ? null : () => onChanged!(!value),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Opacity(
          opacity: onChanged == null ? .48 : 1,
          child: Glyph(value ? 'toggle_on' : 'toggle_off'),
        ),
      ),
    ),
  );
}
