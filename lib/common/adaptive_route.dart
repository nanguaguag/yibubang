import 'dart:io';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import 'animation.dart';

/// 平台自适应路由切入：
/// - 安卓：MaterialPageRoute（走 pageTransitionsTheme 的 Material 3 转场）
/// - 其他平台（iOS/macOS 等）：CupertinoPageRoute（保留原生 iOS 风格转场）
Route<T> adaptivePageRoute<T>({required WidgetBuilder builder}) {
  if (Platform.isAndroid) {
    return MaterialPageRoute<T>(builder: builder);
  }
  return CupertinoPageRoute<T>(builder: builder);
}

/// Study entry and exit use the configured duration without changing the platform style.
PageRoute<T> studyPageRoute<T>(
  BuildContext context, {
  required WidgetBuilder builder,
}) {
  final duration = MediaQuery.disableAnimationsOf(context)
      ? Duration.zero
      : AppAnimation.duration;
  if (Theme.of(context).platform == TargetPlatform.android) {
    return _StudyMaterialRoute<T>(builder: builder, duration: duration);
  }
  return _StudyCupertinoRoute<T>(builder: builder, duration: duration);
}

class _StudyMaterialRoute<T> extends MaterialPageRoute<T> {
  _StudyMaterialRoute({required super.builder, required this.duration});

  final Duration duration;

  @override
  Duration get transitionDuration => duration;

  @override
  Duration get reverseTransitionDuration => duration;
}

class _StudyCupertinoRoute<T> extends CupertinoPageRoute<T> {
  _StudyCupertinoRoute({required super.builder, required this.duration});

  final Duration duration;

  @override
  Duration get transitionDuration => duration;

  @override
  Duration get reverseTransitionDuration => duration;
}
