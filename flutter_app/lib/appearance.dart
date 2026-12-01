import 'package:flutter/material.dart';

import 'theme.dart';

const appearances = ['desktop', 'light', 'dark'];

ThemeData appearanceTheme(
  Brightness platform,
  Map colors,
  double radius,
  String appearance, {
  Map? fonts,
}) {
  final desktop = appTheme(platform, colors, radius, fonts: fonts);
  final want = switch (appearance) {
    'light' => Brightness.light,
    'dark' => Brightness.dark,
    _ => null,
  };
  if (want == null || desktop.brightness == want) return desktop;
  return appTheme(want, derivedPalette(colors, want), radius, fonts: fonts);
}

String _hex(Color c) =>
    '#${(c.toARGB32() & 0xffffff).toRadixString(16).padLeft(6, '0')}';

Map<String, String> derivedPalette(Map colors, Brightness brightness) {
  final accent = hexColor(colors, 'accent') ?? const Color(0xff3584e4);
  final dark = brightness == Brightness.dark;
  final background = Color.lerp(
    dark ? const Color(0xff141414) : const Color(0xfff7f7f7),
    accent,
    dark ? .06 : .04,
  )!;
  final foreground = Color.lerp(
    dark ? const Color(0xffe8e8e8) : const Color(0xff1c1c1c),
    accent,
    .05,
  )!;

  String state(String k) {
    final c = hexColor(colors, k)!;
    final light = c.computeLuminance() > .3;
    if (!dark && light) return _hex(Color.lerp(c, Colors.black, .3)!);
    if (dark && !light) return _hex(Color.lerp(c, Colors.white, .25)!);
    return _hex(c);
  }

  return {
    for (final k in const ['red', 'green', 'yellow', 'orange'])
      if (hexColor(colors, k) != null) k: state(k),
    'accent': _hex(accent),
    'background': _hex(background),
    'foreground': _hex(foreground),
    'muted': _hex(Color.lerp(background, foreground, .5)!),
    'selection': _hex(Color.lerp(background, accent, .22)!),
  };
}
