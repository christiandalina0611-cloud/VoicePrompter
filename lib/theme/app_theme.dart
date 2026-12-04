import 'package:material_ui/material_ui.dart';

class AppTheme {
  const AppTheme._();

  // Warm Indie Studio Palette
  static const Color canvas = Color(0xFF141214);
  static const Color surface = Color(0xFF1E1B1E);
  static const Color surfaceElevated = Color(0xFF282328);
  static const Color hairline = Color(0x14FFFFFF);

  static const Color inkPrimary = Color(0xFFF7F3EE);
  static const Color inkMuted = Color(0xFFA99FA6);

  static const Color accentPeach = Color(0xFFF7B28B);
  static const Color accentOnPeach = Color(0xFF1A1412);
  static const Color accentMint = Color(0xFFA7D7C5);
  static const Color accentLavender = Color(0xFFC8B6FF);
  static const Color accentBlush = Color(0xFFF4A5AE);
  static const Color recordCoral = Color(0xFFF26B6B);

  static const List<Color> cardAccentDots = <Color>[
    accentPeach,
    accentMint,
    accentLavender,
    accentBlush,
  ];

  static ThemeData get darkTheme {
    final baseScheme = ColorScheme.fromSeed(
      seedColor: accentPeach,
      brightness: Brightness.dark,
      surface: surface,
    );

    final colorScheme = baseScheme.copyWith(
      primary: accentPeach,
      onPrimary: accentOnPeach,
      secondary: accentMint,
      onSecondary: accentOnPeach,
      surface: surface,
      onSurface: inkPrimary,
      surfaceContainerHighest: surfaceElevated,
    );

    return ThemeData(
      useMaterial3: true,
      brightness: Brightness.dark,
      colorScheme: colorScheme,
      scaffoldBackgroundColor: canvas,
      appBarTheme: const AppBarTheme(
        backgroundColor: canvas,
        foregroundColor: inkPrimary,
        elevation: 0,
        scrolledUnderElevation: 0,
      ),
      cardTheme: CardThemeData(
        color: surface,
        elevation: 0,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(24),
          side: const BorderSide(color: hairline, width: 1),
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(24),
          side: const BorderSide(color: hairline, width: 1),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: accentPeach,
          foregroundColor: accentOnPeach,
          elevation: 0,
          shape: const StadiumBorder(),
          textStyle: const TextStyle(
            fontWeight: FontWeight.w700,
            letterSpacing: -0.1,
          ),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: inkPrimary,
          side: const BorderSide(color: hairline),
          shape: const StadiumBorder(),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: accentPeach,
          shape: const StadiumBorder(),
        ),
      ),
      sliderTheme: SliderThemeData(
        trackHeight: 3.0,
        activeTrackColor: accentPeach,
        inactiveTrackColor: Colors.white.withValues(alpha: 0.14),
        thumbColor: accentPeach,
        overlayColor: accentPeach.withValues(alpha: 0.16),
        thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
      ),
      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) {
            return accentOnPeach;
          }
          return inkMuted;
        }),
        trackColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) {
            return accentPeach;
          }
          return surfaceElevated;
        }),
        trackOutlineColor: WidgetStateProperty.all(hairline),
      ),
      floatingActionButtonTheme: const FloatingActionButtonThemeData(
        backgroundColor: accentPeach,
        foregroundColor: accentOnPeach,
        elevation: 0,
        focusElevation: 0,
        hoverElevation: 0,
        highlightElevation: 0,
        shape: StadiumBorder(),
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        backgroundColor: const Color(0xFF241F24),
        contentTextStyle: const TextStyle(
          color: inkPrimary,
          fontWeight: FontWeight.w500,
        ),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: const BorderSide(color: hairline),
        ),
      ),
    );
  }
}
