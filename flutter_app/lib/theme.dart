import 'dart:math';

import 'package:flutter/material.dart';
import 'package:maprisma_ui/settings.dart' show MaprismaStyleExtension;

Color? hexColor(Map colors, String key) {
  final value = colors[key];
  if (value is! String || !RegExp(r'^#[0-9a-fA-F]{6}$').hasMatch(value)) {
    return null;
  }
  return Color(0xff000000 | int.parse(value.substring(1), radix: 16));
}

class Corners extends ThemeExtension<Corners> {
  const Corners(this.radius);
  final double radius;
  double get control => min(radius, 8);
  double get small => min(radius, 4);
  double get board => min(radius, 12);

  @override
  Corners copyWith({double? radius}) => Corners(radius ?? this.radius);

  @override
  Corners lerp(Corners? other, double t) => other ?? this;
}

class MarkColors extends ThemeExtension<MarkColors> {
  const MarkColors({
    required this.running,
    required this.update,
    required this.fresh,
  });

  final Color running, update, fresh;

  @override
  MarkColors copyWith({Color? running, Color? update, Color? fresh}) =>
      MarkColors(
        running: running ?? this.running,
        update: update ?? this.update,
        fresh: fresh ?? this.fresh,
      );

  @override
  MarkColors lerp(MarkColors? other, double t) => other ?? this;
}

class AppFonts extends ThemeExtension<AppFonts> {
  const AppFonts({this.mono});
  final String? mono;

  @override
  AppFonts copyWith({String? mono}) => AppFonts(mono: mono ?? this.mono);

  @override
  AppFonts lerp(AppFonts? other, double t) => other ?? this;
}

String monoFont(BuildContext context) =>
    Theme.of(context).extension<AppFonts>()?.mono ?? 'monospace';

String? fontFamily(Map? fonts, String key) {
  final v = fonts?[key];
  return v is String && v.trim().isNotEmpty ? v.trim() : null;
}

double contrastRatio(Color a, Color b) {
  final la = a.computeLuminance(), lb = b.computeLuminance();
  return (max(la, lb) + .05) / (min(la, lb) + .05);
}

Color readableAccent(
  Color accent,
  List<Color> backgrounds,
  Color foreground, {
  double minimum = 4.5,
}) {
  bool ok(Color c) => backgrounds.every((b) => contrastRatio(c, b) >= minimum);
  if (ok(accent)) return accent;
  for (var t = .05; t < 1; t += .05) {
    final c = Color.lerp(accent, foreground, t)!;
    if (ok(c)) return c;
  }
  return foreground;
}

class AccentText extends ThemeExtension<AccentText> {
  const AccentText(this.color);
  final Color color;

  @override
  AccentText copyWith({Color? color}) => AccentText(color ?? this.color);

  @override
  AccentText lerp(AccentText? other, double t) => other ?? this;
}

Color accentText(BuildContext context) =>
    Theme.of(context).extension<AccentText>()?.color ??
    Theme.of(context).colorScheme.primary;

MarkColors markColors(BuildContext context) =>
    Theme.of(context).extension<MarkColors>() ??
    const MarkColors(
      running: Color(0xff34d399),
      update: Color(0xffed5b00),
      fresh: Color(0xffc88800),
    );

Corners cornerSizes(BuildContext context) =>
    Theme.of(context).extension<Corners>() ?? const Corners(12);

double cornerRadius(String setting, int? windowRounding) => switch (setting) {
      'slight' => 6,
      'rounded' => 12,
      'square' => 0,
      _ => (windowRounding ?? 12).toDouble(),
    };

ThemeData appTheme(
  Brightness platform,
  Map colors,
  double radius, {
  Map? fonts,
}) {
  final background = hexColor(colors, 'background');
  final brightness = background == null
      ? platform
      : (background.computeLuminance() < .5
          ? Brightness.dark
          : Brightness.light);

  var scheme = ColorScheme.fromSeed(
    seedColor: hexColor(colors, 'accent') ?? const Color(0xff3584e4),
    brightness: brightness,
  );

  if (background != null) {
    final foreground = hexColor(colors, 'foreground') ?? scheme.onSurface;
    Color step(double amount) => Color.lerp(background, foreground, amount)!;
    scheme = scheme.copyWith(
      primary: hexColor(colors, 'accent') ?? scheme.primary,
      onPrimary: switch (hexColor(colors, 'accent')) {
        final accent? => contrastRatio(Colors.black, accent) >=
                contrastRatio(Colors.white, accent)
            ? Colors.black
            : Colors.white,
        null => scheme.onPrimary,
      },
      surface: background,
      onSurface: foreground,
      // Secondary text: many themes ship a very dark `muted` (e.g. #54546D)
      // that is hard to read on dark surfaces, so it is lifted toward the
      // foreground until it reaches 7:1 (WCAG AAA) on every panel surface.
      onSurfaceVariant: readableAccent(
        hexColor(colors, 'muted') == null
            ? step(.6)
            : Color.lerp(hexColor(colors, 'muted'), foreground, .45)!,
        [background, step(.05), step(.11), step(.14)],
        foreground,
        minimum: 7.0,
      ),
      surfaceContainerLowest: step(.02),
      surfaceContainerLow: step(.05),
      surfaceContainer: step(.08),
      surfaceContainerHigh: step(.11),
      surfaceContainerHighest: step(.14),
      outlineVariant: step(.18),
      secondaryContainer: hexColor(colors, 'selection') ?? step(.2),
      error: hexColor(colors, 'red') ?? scheme.error,
    );
  }

  final sizes = Corners(radius);
  final control = sizes.control, small = sizes.small;
  final primaryText = readableAccent(
    scheme.primary,
    [scheme.surface, scheme.surfaceContainerLow, scheme.surfaceContainerHigh],
    scheme.onSurface,
  );
  final shape =
      RoundedRectangleBorder(borderRadius: BorderRadius.circular(radius));
  final controlShape =
      RoundedRectangleBorder(borderRadius: BorderRadius.circular(control));
  OutlineInputBorder field([BorderSide side = BorderSide.none]) =>
      OutlineInputBorder(
        borderRadius: BorderRadius.circular(control),
        borderSide: side,
      );
  final menu = MenuStyle(
    backgroundColor: WidgetStatePropertyAll(scheme.surfaceContainerHigh),
    shape: WidgetStatePropertyAll(shape),
  );

  return ThemeData(
    colorScheme: scheme,
    useMaterial3: true,
    fontFamily: fontFamily(fonts, 'ui'),
    scaffoldBackgroundColor: scheme.surface,
    extensions: [
      sizes,
      MaprismaStyleExtension(
        radius: radius,
        monoFontFamily: fontFamily(fonts, 'mono'),
      ),
      AppFonts(mono: fontFamily(fonts, 'mono')),
      AccentText(primaryText),
      MarkColors(
        running: hexColor(colors, 'green') ?? const Color(0xff34d399),
        update: hexColor(colors, 'orange') ?? const Color(0xffed5b00),
        fresh: hexColor(colors, 'yellow') ?? const Color(0xffc88800),
      ),
    ],
    cardTheme: CardThemeData(
      color: scheme.surfaceContainerLow,
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(radius),
        side: BorderSide(color: scheme.outlineVariant),
      ),
    ),
    dialogTheme: DialogThemeData(shape: shape),
    popupMenuTheme: PopupMenuThemeData(
      color: scheme.surfaceContainerHigh,
      shape: shape,
    ),
    menuTheme: MenuThemeData(style: menu),
    dropdownMenuTheme: DropdownMenuThemeData(
      menuStyle: menu,
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: scheme.surfaceContainerLowest,
        isDense: true,
        border: field(
          BorderSide(color: scheme.outline.withValues(alpha: 0.45)),
        ),
        enabledBorder: field(
          BorderSide(color: scheme.outline.withValues(alpha: 0.45)),
        ),
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: scheme.surfaceContainerLowest,
      isDense: true,
      border: field(BorderSide(color: scheme.outline.withValues(alpha: 0.45))),
      enabledBorder: field(
        BorderSide(color: scheme.outline.withValues(alpha: 0.45)),
      ),
      focusedBorder: field(BorderSide(color: scheme.primary, width: 1.5)),
    ),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: scheme.surfaceContainerHigh,
      contentTextStyle: TextStyle(
        color: scheme.onSurface,
        fontFamily: fontFamily(fonts, 'ui'),
      ),
      actionTextColor: primaryText,
      closeIconColor: scheme.onSurfaceVariant,
      insetPadding: const EdgeInsets.fromLTRB(16, 0, 16, 86),
      behavior: SnackBarBehavior.floating,
      shape: shape,
    ),
    tooltipTheme: TooltipThemeData(
      decoration: BoxDecoration(
        color: brightness == Brightness.dark
            ? scheme.surfaceContainerHighest
            : scheme.inverseSurface.withValues(alpha: .92),
        borderRadius: BorderRadius.circular(control),
        border: Border.all(color: scheme.outlineVariant),
      ),
      textStyle: TextStyle(
        color: brightness == Brightness.dark
            ? scheme.onSurface
            : scheme.onInverseSurface,
        fontSize: 13,
        fontFamily: fontFamily(fonts, 'ui'),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(shape: controlShape),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        shape: controlShape,
        foregroundColor: primaryText,
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        shape: controlShape,
        foregroundColor: primaryText,
      ),
    ),
    iconButtonTheme: IconButtonThemeData(
      style: IconButton.styleFrom(shape: controlShape),
    ),
    chipTheme: ChipThemeData(
      shape: controlShape,
      showCheckmark: false,
      side: WidgetStateBorderSide.resolveWith(
        (states) => states.contains(WidgetState.selected)
            ? BorderSide(color: scheme.primary)
            : BorderSide(color: scheme.outlineVariant),
      ),
    ),
    checkboxTheme: CheckboxThemeData(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(small)),
    ),
    sliderTheme: SliderThemeData(
      trackShape: radius <= 0
          ? const RectangularSliderTrackShape()
          : const RoundedRectSliderTrackShape(),
      thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6.5),
      overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
    ),
  );
}
