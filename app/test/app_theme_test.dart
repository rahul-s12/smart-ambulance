import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smart_ambulance_app/app_theme.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('defaults to system and restores an explicit choice', () async {
    SharedPreferences.setMockInitialValues({});
    final first = ThemePreference();
    await first.load();
    expect(first.mode, ThemeMode.system);
    await first.select(ThemeMode.dark);
    first.dispose();
    final restored = ThemePreference();
    await restored.load();
    expect(restored.mode, ThemeMode.dark);
    await restored.select(ThemeMode.system);
    final system = ThemePreference();
    await system.load();
    expect(system.mode, ThemeMode.system);
    restored.dispose();
    system.dispose();
  });
}
