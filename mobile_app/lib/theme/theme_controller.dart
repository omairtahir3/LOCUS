import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Light, dark, or whatever the device is set to.
///
/// Three values, not two, and the same three the web offers: a care app gets
/// opened at every hour, and at 3am the phone already knows which one is
/// wanted. Light and dark are there for when it is wrong.
///
/// Loaded once before runApp so the first frame is painted in the right
/// theme -- doing it after mount gives one frame of the wrong one, which
/// going dark-to-light is a white flash in a dark room.
///
/// ponytail: a ChangeNotifier and SharedPreferences. No provider package,
/// no context plumbing -- one global instance that MaterialApp listens to,
/// because exactly one thing in the app needs to react to this.
class ThemeController extends ChangeNotifier {
  static const _key = 'locus_theme';
  static final ThemeController instance = ThemeController._();
  ThemeController._();

  ThemeMode _mode = ThemeMode.system;
  ThemeMode get mode => _mode;

  /// What the user picked, as the string the web stores under the same key.
  String get choice => switch (_mode) {
        ThemeMode.light => 'light',
        ThemeMode.dark => 'dark',
        ThemeMode.system => 'system',
      };

  static ThemeMode _parse(String? v) => switch (v) {
        'light' => ThemeMode.light,
        'dark' => ThemeMode.dark,
        _ => ThemeMode.system,
      };

  /// Call before runApp.
  Future<void> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      _mode = _parse(prefs.getString(_key));
    } catch (_) {
      // Storage unavailable is not a reason to fail to start.
      _mode = ThemeMode.system;
    }
  }

  Future<void> set(String value) async {
    final next = _parse(value);
    if (next == _mode) return;
    _mode = next;
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_key, value);
    } catch (_) {
      // The choice still applies for this session.
    }
  }
}
