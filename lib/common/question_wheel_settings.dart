import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

enum QuestionWheelMode { perQuestion, smooth }

/// Device-local preferences for the Windows question pager.
class QuestionWheelSettings extends ValueNotifier<QuestionWheelMode> {
  QuestionWheelSettings._() : super(QuestionWheelMode.perQuestion);

  static final instance = QuestionWheelSettings._();
  static const key = 'question_wheel_mode';
  static const _window = MethodChannel('yibubang/window');

  static bool get isSupported =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.windows;

  // Flutter Windows delivers wheel units scaled by the system's lines per
  // notch and divides by the view's device pixel ratio.
  double _pixelsPerNotch = 100;
  double logicalPixelsPerNotch(double devicePixelRatio) =>
      _pixelsPerNotch / devicePixelRatio;

  Future<void> load() async {
    if (!isSupported) return;
    final prefs = await SharedPreferences.getInstance();
    value = prefs.getString(key) == QuestionWheelMode.smooth.name
        ? QuestionWheelMode.smooth
        : QuestionWheelMode.perQuestion;
    try {
      final pixels = await _window.invokeMethod<int>('wheelPixelsPerNotch');
      _pixelsPerNotch = pixels != null && pixels > 0 ? pixels.toDouble() : 100;
    } on MissingPluginException {
      // Older runners and widget tests use the Windows default.
      _pixelsPerNotch = 100;
    } on PlatformException {
      _pixelsPerNotch = 100;
    }
  }

  Future<void> setMode(QuestionWheelMode mode) async {
    value = mode;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(key, mode.name);
  }
}
