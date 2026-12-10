import 'package:flutter/foundation.dart';

/// The hands-free "I'm lost" listener, as seen from outside HomeScreen.
///
/// The listener itself stays where it is. It owns a speech recogniser, a
/// microphone permission, an app-lifecycle hook, a five-second countdown and
/// three rules about when the microphone may be opened at all -- not while a
/// call has audio focus, not while an alarm is already running, not while the
/// screen is in the background. That machinery works, and lifting it out
/// wholesale to put a switch on a second screen would risk the one feature
/// this app cannot afford to break.
///
/// So this carries the two facts a second screen needs -- is it armed, is the
/// microphone open right now -- and a way to ask for it to be turned on or
/// off. HomeScreen publishes both and provides the setter; the Emergency
/// screen reads them and renders its own row. One listener, two places to see
/// and change it.
///
/// ponytail: a ChangeNotifier and a function pointer. No provider, no event
/// bus -- exactly one thing publishes and exactly one other thing listens.
class SosVoice extends ChangeNotifier {
  static final SosVoice instance = SosVoice._();
  SosVoice._();

  bool _armed = false;
  bool _hearing = false;

  /// The person has asked to be listened to.
  bool get armed => _armed;

  /// The microphone is open at this moment. False while armed means the
  /// recogniser is between listens, or something else holds the audio.
  bool get hearing => _hearing;

  Future<void> Function(bool on)? _setter;

  /// HomeScreen hands over its own setter, which keeps the permission
  /// prompt, the persistence and the restart rules in one place.
  void bind(Future<void> Function(bool on) setter) => _setter = setter;

  void unbind() => _setter = null;

  /// Whether a control bound to this can do anything yet. False before
  /// HomeScreen has mounted, which on this app's bottom bar cannot happen
  /// while another tab is on screen -- every tab stays mounted.
  bool get ready => _setter != null;

  /// Called by HomeScreen whenever either fact changes.
  void publish({bool? armed, bool? hearing}) {
    final a = armed ?? _armed;
    final h = hearing ?? _hearing;
    if (a == _armed && h == _hearing) return;
    _armed = a;
    _hearing = h;
    notifyListeners();
  }

  Future<void> set(bool on) async => _setter?.call(on);
}
