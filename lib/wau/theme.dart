/// theme.dart —— 房间页专用主题(官方 agent-starter-flutter 的那套)。
///
/// ⭐ **移植自官方**:`agent-starter-flutter/lib/app.dart` 的 `buildTheme()`。
///
/// ⚠️ **只套在房间页上**(`room_screen` 里 `Theme(data: ...)`)
///    ⇒ 前置页(扫码配对)保持原来的 Material 3 蓝色主题,不动。
library;

import 'package:flutter/material.dart';

import 'color_palette.dart';

/// 官方的房间页主题。
///
/// 官方是**黑白高对比**:`primary` = 白/黑,`surface` = 白/黑,
/// 背景用自己那套 `bg1/bg2/bg3`。
ThemeData buildLiveKitTheme({required bool isLight}) {
  final palette = isLight ? LKColorPaletteLight() : LKColorPaletteDark();

  return ThemeData(
    useMaterial3: true,
    cardColor: palette.bg2,
    scaffoldBackgroundColor: palette.bg1,
    canvasColor: palette.bg1,
    inputDecorationTheme: InputDecorationTheme(
      fillColor: palette.bg2,
      hintStyle: TextStyle(color: palette.fg4, fontSize: 14),
    ),
    buttonTheme: ButtonThemeData(
      disabledColor: Colors.red,
      colorScheme: ColorScheme.dark(
        primary: Colors.white,
        secondary: Colors.white,
        surface: palette.fgAccent,
      ),
    ),
    colorScheme: isLight
        ? const ColorScheme.light(primary: Colors.black, secondary: Colors.black, surface: Colors.white)
        : const ColorScheme.dark(primary: Colors.white, secondary: Colors.white, surface: Colors.black),
    textTheme: const TextTheme(bodyMedium: TextStyle(fontSize: 17, fontWeight: FontWeight.w400)),
  );
}
