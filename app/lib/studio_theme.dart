import 'package:flutter/material.dart';

class StudioColors {
  StudioColors._();

  static const Color surfaceBgDeep = Color(0xFF0B0E13);
  static const Color surfaceBgBase = Color(0xFF12161F);
  static const Color surfaceBgPanel = Color(0xFF191F2C);
  static const Color surfaceBgInput = Color(0xFF0F131B);
  static const Color surfaceHover = Color(0xFF202838);
  static const Color surfacePressed = Color(0xFF263042);
  static const Color surfaceBorder = Color(0xFF242C3A);
  static const Color surfaceBorderLight = Color(0xFF333E52);

  static const Color accentPrimary = Color(0xFFF59E0B);
  static const Color accentPrimaryHover = Color(0xFFFBBF24);
  static const Color accentPrimarySoft = Color(0xFF2B2110);
  static const Color accentSecondary = Color(0xFF38BDF8);
  static const Color accentSuccess = Color(0xFF10B981);
  static const Color accentWarning = Color(0xFFFB923C);
  static const Color accentDanger = Color(0xFFF43F5E);

  static const Color channelCobalt = Color(0xFF2563EB);
  static const Color channelCyan = Color(0xFF0891B2);
  static const Color channelEmerald = Color(0xFF059669);
  static const Color channelLime = Color(0xFF65A30D);
  static const Color channelViolet = Color(0xFF7C3AED);
  static const Color channelCoral = Color(0xFFE11D48);

  static const Color textPrimary = Color(0xFFF1F5F9);
  static const Color textSecondary = Color(0xFF94A3B8);
  static const Color textMuted = Color(0xFF5A677D);
  static const Color textAccent = Color(0xFFFBBF24);
}

enum StudioBreakpoint {
  mobile,
  tablet,
  desktop,
}

StudioBreakpoint studioBreakpointForWidth(double width) {
  if (width >= 1024) return StudioBreakpoint.desktop;
  if (width >= 768) return StudioBreakpoint.tablet;
  return StudioBreakpoint.mobile;
}

ThemeData buildStudioTheme({required Brightness brightness}) {
  final isDark = brightness == Brightness.dark;
  final borderColor = isDark ? StudioColors.surfaceBorder : const Color(0xFFD0D7E2);
  final focusBorderColor = isDark ? StudioColors.accentPrimary : StudioColors.surfaceBgBase;
  final inputFill = isDark ? StudioColors.surfaceBgInput : const Color(0xFFF8FAFC);

  final colorScheme = isDark
      ? const ColorScheme.dark(
          primary: StudioColors.accentPrimary,
          onPrimary: StudioColors.surfaceBgDeep,
          primaryContainer: StudioColors.accentPrimarySoft,
          onPrimaryContainer: StudioColors.textAccent,
          secondary: StudioColors.accentSecondary,
          onSecondary: StudioColors.surfaceBgDeep,
          secondaryContainer: StudioColors.surfaceBgPanel,
          onSecondaryContainer: StudioColors.textPrimary,
          tertiary: StudioColors.channelCyan,
          onTertiary: StudioColors.surfaceBgDeep,
          error: StudioColors.accentDanger,
          onError: Colors.white,
          surface: StudioColors.surfaceBgPanel,
          onSurface: StudioColors.textPrimary,
          onSurfaceVariant: StudioColors.textSecondary,
          surfaceContainerLowest: StudioColors.surfaceBgDeep,
          surfaceContainerLow: StudioColors.surfaceBgBase,
          surfaceContainer: StudioColors.surfaceBgPanel,
          surfaceContainerHigh: StudioColors.surfaceHover,
          surfaceContainerHighest: StudioColors.surfacePressed,
          outline: StudioColors.surfaceBorder,
          outlineVariant: StudioColors.surfaceBorderLight,
        )
      : ColorScheme.fromSeed(
          seedColor: StudioColors.accentPrimary,
          brightness: Brightness.light,
          primary: StudioColors.surfaceBgBase,
          onPrimary: StudioColors.textPrimary,
          secondary: StudioColors.accentPrimary,
          onSecondary: StudioColors.surfaceBgDeep,
          error: StudioColors.accentDanger,
          surface: Colors.white,
          onSurface: StudioColors.surfaceBgDeep,
        );

  return ThemeData(
    useMaterial3: true,
    visualDensity: const VisualDensity(horizontal: -2, vertical: -1),
    textTheme: const TextTheme(
      headlineLarge: TextStyle(fontSize: 28),
      headlineMedium: TextStyle(fontSize: 24),
      headlineSmall: TextStyle(fontSize: 21),
      titleLarge: TextStyle(fontSize: 18),
      titleMedium: TextStyle(fontSize: 13),
      titleSmall: TextStyle(fontSize: 12),
      bodyLarge: TextStyle(fontSize: 14),
      bodyMedium: TextStyle(fontSize: 12),
      bodySmall: TextStyle(fontSize: 11.5),
      labelLarge: TextStyle(fontSize: 12),
      labelMedium: TextStyle(fontSize: 11.5),
      labelSmall: TextStyle(fontSize: 11),
    ),
    iconTheme: IconThemeData(size: 20, color: colorScheme.onSurface),
    navigationBarTheme: const NavigationBarThemeData(
      height: 60, labelTextStyle: WidgetStatePropertyAll(TextStyle(fontSize: 11)),
      iconTheme: WidgetStatePropertyAll(IconThemeData(size: 20))),
    sliderTheme: const SliderThemeData(trackHeight: 3,
      overlayShape: RoundSliderOverlayShape(overlayRadius: 18)),
    filledButtonTheme: FilledButtonThemeData(style: FilledButton.styleFrom(
      padding: const EdgeInsets.symmetric(horizontal: 14))),
    outlinedButtonTheme: OutlinedButtonThemeData(style: OutlinedButton.styleFrom(
      padding: const EdgeInsets.symmetric(horizontal: 12))),

    brightness: brightness,
    colorScheme: colorScheme,
    scaffoldBackgroundColor: isDark ? StudioColors.surfaceBgDeep : const Color(0xFFF1F5F9),
    appBarTheme: AppBarTheme(
      toolbarHeight: 50, titleSpacing: 12,
      titleTextStyle: TextStyle(fontSize: 16, fontWeight: FontWeight.w500, color: colorScheme.onSurface),
      backgroundColor: isDark ? StudioColors.surfaceBgBase : Colors.white,
      foregroundColor: isDark ? StudioColors.textPrimary : StudioColors.surfaceBgDeep,
      elevation: 0,
      scrolledUnderElevation: 0,
      shape: Border(bottom: BorderSide(color: borderColor)),
    ),
    cardTheme: CardThemeData(
      color: isDark ? StudioColors.surfaceBgPanel : Colors.white,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(4),
        side: BorderSide(color: borderColor),
      ),
    ),
    dividerTheme: DividerThemeData(color: borderColor, thickness: 1, space: 1),
    inputDecorationTheme: InputDecorationTheme(
      isDense: true,
      filled: true,
      fillColor: inputFill,
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(4), borderSide: BorderSide(color: borderColor)),
      enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(4), borderSide: BorderSide(color: borderColor)),
      focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(4), borderSide: BorderSide(color: focusBorderColor, width: 1.5)),
    ),
    textSelectionTheme: TextSelectionThemeData(
      cursorColor: isDark ? StudioColors.accentPrimary : StudioColors.surfaceBgBase,
      selectionColor: (isDark ? StudioColors.accentPrimary : StudioColors.accentSecondary).withValues(alpha: 0.26),
      selectionHandleColor: isDark ? StudioColors.accentPrimary : StudioColors.surfaceBgBase,
    ),
  );
}
