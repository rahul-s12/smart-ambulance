import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

ThemeData ambulanceTheme(Brightness brightness) {
  final dark = brightness == Brightness.dark;
  final colors =
      ColorScheme.fromSeed(
        seedColor: const Color(0xff244c78),
        brightness: brightness,
      ).copyWith(
        primary: dark ? const Color(0xffa7c9f5) : const Color(0xff244c78),
        onPrimary: dark ? const Color(0xff112c48) : Colors.white,
        primaryContainer: dark
            ? const Color(0xff203954)
            : const Color(0xffe5eef9),
        onPrimaryContainer: dark
            ? const Color(0xffd6e7ff)
            : const Color(0xff193e68),
        secondary: dark ? const Color(0xff79d5c3) : const Color(0xff087866),
        secondaryContainer: dark
            ? const Color(0xff163d37)
            : const Color(0xffe0f3ed),
        onSecondaryContainer: dark
            ? const Color(0xffadebdc)
            : const Color(0xff14594c),
        tertiaryContainer: dark
            ? const Color(0xff44351c)
            : const Color(0xfffff1d7),
        onTertiaryContainer: dark
            ? const Color(0xffffd990)
            : const Color(0xff76500d),
        surface: dark ? const Color(0xff111b29) : const Color(0xfff5f7fb),
        surfaceContainerLow: dark ? const Color(0xff192637) : Colors.white,
        onSurface: dark ? const Color(0xffe5edf7) : const Color(0xff1c3049),
        onSurfaceVariant: dark
            ? const Color(0xffaabbd0)
            : const Color(0xff53667e),
        outlineVariant: dark
            ? const Color(0xff34465c)
            : const Color(0xffd6e0ec),
      );
  return ThemeData(
    useMaterial3: true,
    fontFamily: 'Roboto',
    colorScheme: colors,
    scaffoldBackgroundColor: colors.surface,
    appBarTheme: AppBarTheme(
      backgroundColor: colors.surface,
      foregroundColor: colors.primary,
      surfaceTintColor: Colors.transparent,
    ),
    dividerTheme: DividerThemeData(color: colors.outlineVariant),
    cardTheme: CardThemeData(
      color: colors.surfaceContainerLow,
      elevation: 0,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: colors.surfaceContainerLow,
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(14)),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: BorderSide(color: colors.outlineVariant),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(minimumSize: const Size(48, 52)),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(minimumSize: const Size(48, 52)),
    ),
  );
}

class ThemePreference extends ChangeNotifier {
  ThemeMode mode = ThemeMode.system;
  bool _chosen = false;
  bool _disposed = false;
  Future<void> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (_chosen || _disposed) return;
      final value = prefs.getString('appearance');
      mode = ThemeMode.values.firstWhere(
        (m) => m.name == value,
        orElse: () => ThemeMode.system,
      );
      notifyListeners();
    } catch (_) {
      /* Default to system when preferences are unavailable. */
    }
  }

  Future<void> select(ThemeMode value) async {
    _chosen = true;
    mode = value;
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('appearance', value.name);
    } catch (_) {
      /* The selection still applies for this session. */
    }
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
