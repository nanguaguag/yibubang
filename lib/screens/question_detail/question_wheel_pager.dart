import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../common/animation.dart';
import '../../common/question_wheel_settings.dart';

/// Windows mouse-wheel paging is separate from direct touch/trackpad gestures.
class QuestionWheelPager extends StatefulWidget {
  const QuestionWheelPager({
    super.key,
    required this.controller,
    required this.onPageChanged,
    required this.itemCount,
    required this.itemBuilder,
  });

  final PageController controller;
  final ValueChanged<int> onPageChanged;
  final int itemCount;
  final IndexedWidgetBuilder itemBuilder;

  @override
  State<QuestionWheelPager> createState() => _QuestionWheelPagerState();
}

class _QuestionWheelPagerState extends State<QuestionWheelPager>
    with SingleTickerProviderStateMixin {
  static const _blendDuration = Duration(milliseconds: 80);
  static const _wheelIdle = Duration(milliseconds: 140);

  AnimationController? _blend;

  AnimationController _ensureBlend() {
    return _blend ??= AnimationController(
      vsync: this,
      duration: _blendDuration,
    )..addListener(_onFrame);
  }
  Drag? _drag;
  ScrollPosition? _position;
  Timer? _idle;
  double _distance = 0;
  double _delivered = 0;
  double _notches = 0;
  int? _pendingPage;
  Curve _blendCurve = Curves.easeOut;

  Duration get _motionDuration => MediaQuery.disableAnimationsOf(context)
      ? Duration.zero
      : AppAnimation.duration;

  void _onSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent ||
        event.kind != PointerDeviceKind.mouse ||
        widget.controller.positions.length != 1 ||
        widget.itemCount < 2) {
      return;
    }

    final position = widget.controller.position;
    if (position is! ScrollPositionWithSingleContext ||
        !position.hasContentDimensions ||
        widget.controller.page == null ||
        !position.physics.shouldAcceptUserOffset(position)) {
      return;
    }
    final dx = _horizontalDelta(event);
    if (dx == 0 || !dx.isFinite) return;

    // Inside PageView so this listener wins before stock pixel scrolling.
    // A genuinely nested scrollable still gets first refusal.
    GestureBinding.instance.pointerSignalResolver.register(event, (_) {
      if (!mounted) return;
      final duration = _motionDuration;
      if (QuestionWheelSettings.instance.value == QuestionWheelMode.smooth &&
          duration > Duration.zero) {
        _notches = 0;
        if (_pendingPage != null) position.goIdle();
        _scrollSmoothly(event, position, dx, duration);
      } else {
        if (_pendingPage == null && _drag != null) position.goIdle();
        final sign = axisDirectionIsReversed(position.axisDirection) ? -1 : 1;
        _step(event, position, dx * sign, duration);
      }
      event.respond(allowPlatformDefault: false);
    });
  }

  double _horizontalDelta(PointerScrollEvent event) {
    final delta = event.scrollDelta;
    if (delta.dy == 0) return delta.dx;
    if (delta.dx != 0) return 0;
    final modifiers = ScrollConfiguration.of(context).pointerAxisModifiers;
    return HardwareKeyboard.instance.logicalKeysPressed.any(modifiers.contains)
        ? delta.dy
        : 0;
  }

  void _step(
    PointerScrollEvent event,
    ScrollPositionWithSingleContext position,
    double offset,
    Duration duration,
  ) {
    final pixelsPerNotch = QuestionWheelSettings.instance.logicalPixelsPerNotch(
      View.of(context).devicePixelRatio,
    );
    final current = _pendingPage ?? widget.controller.page!.round();
    if ((offset < 0 && current == 0) ||
        (offset > 0 && current == widget.itemCount - 1)) {
      _notches = 0;
      return;
    }
    if (_notches.sign != offset.sign) _notches = 0;
    _notches += offset / pixelsPerNotch;
    // Small high-resolution events add up to a notch; a driver can also
    // deliver multiple notches in one event. Tolerate pixel rounding on DPI scaling.
    final steps = (_notches.abs() + 0.000001).floor() * _notches.sign.toInt();
    if (steps == 0) return;
    _notches -= steps;
    final target = (current + steps).clamp(0, widget.itemCount - 1);
    if (target != current) {
      _goTo(position, target, duration, origin: event.position);
    }
  }

  void _scrollSmoothly(
    PointerScrollEvent event,
    ScrollPositionWithSingleContext position,
    double dx,
    Duration duration,
  ) {
    final offset = axisDirectionIsReversed(position.axisDirection) ? -dx : dx;
    if (_drag == null &&
        ((offset < 0 && position.pixels <= position.minScrollExtent) ||
            (offset > 0 && position.pixels >= position.maxScrollExtent))) {
      return;
    }
    _beginDrag(position, event.position);
    _animateDistance(
      _distance - _delivered + dx,
      duration < _blendDuration ? duration : _blendDuration,
      Curves.easeOut,
    );
    _idle?.cancel();
    _idle = Timer(_wheelIdle, _finish);
  }

  void _beginDrag(ScrollPositionWithSingleContext position, Offset origin) {
    _drag ??= position.drag(
      DragStartDetails(
        globalPosition: origin,
        // Flutter animateTo suppresses hit testing while moving. A
        // trackpad-style activity keeps receiving fast consecutive ticks.
        kind: PointerDeviceKind.trackpad,
      ),
      _clear,
    );
    _position = position;
  }

  void _goTo(
    ScrollPositionWithSingleContext position,
    int target,
    Duration duration, {
    Offset origin = Offset.zero,
  }) {
    if (duration <= Duration.zero) {
      widget.controller.jumpToPage(target);
      return;
    }
    final remainingPages = target - widget.controller.page!;
    if (remainingPages.abs() < 0.000001) {
      widget.controller.jumpToPage(target);
      return;
    }
    _beginDrag(position, origin);
    _pendingPage = target;
    final sign = axisDirectionIsReversed(position.axisDirection) ? -1 : 1;
    _animateDistance(
      remainingPages *
          position.viewportDimension *
          widget.controller.viewportFraction *
          sign,
      duration,
      AppAnimation.curve,
    );
  }

  void _animateDistance(double distance, Duration duration, Curve curve) {
    _distance = distance;
    _delivered = 0;
    _blendCurve = curve;
    final blend = _ensureBlend();
    blend.duration = duration;
    blend.forward(from: 0);
  }

  void _onFrame() {
    final blend = _blend;
    if (blend == null) return;
    _deliver(_distance * _blendCurve.transform(blend.value));
    final target = _pendingPage;
    if (target != null && blend.value == 1) {
      // End at the exact page without initiating a second ballistic animation.
      widget.controller.jumpToPage(target);
    }
  }

  void _deliver(double total) {
    final position = _position;
    final drag = _drag;
    if (position == null || drag == null) return;
    final dx = total - _delivered;
    _delivered = total;

    // Wheel events used to clamp at the ends; don't turn them into edge drags
    // that arm a chapter switch.
    final sign = axisDirectionIsReversed(position.axisDirection) ? -1.0 : 1.0;
    final target = (position.pixels + dx * sign).clamp(
      position.minScrollExtent,
      position.maxScrollExtent,
    );
    final dragDelta = (position.pixels - target) * sign;
    if (dragDelta == 0) return;
    drag.update(
      DragUpdateDetails(
        delta: Offset(dragDelta, 0),
        primaryDelta: dragDelta,
        globalPosition: Offset.zero,
      ),
    );
  }

  void _finish() {
    final position = _position;
    if (position is! ScrollPositionWithSingleContext ||
        !widget.controller.hasClients) {
      _drag?.cancel();
      return;
    }
    _deliver(_distance);
    final target = widget.controller.page!.round().clamp(
      0,
      widget.itemCount - 1,
    );
    _goTo(position, target, _motionDuration);
  }

  void _interrupt(PointerEvent _) {
    _notches = 0;
    _drag?.cancel();
  }

  void _clear() {
    _drag = null;
    _position = null;
    _pendingPage = null;
    _idle?.cancel();
    _idle = null;
    _distance = 0;
    _delivered = 0;
    _blend?.stop();
  }

  @override
  void dispose() {
    _clear();
    _blend?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final handleMouseWheel = QuestionWheelSettings.isSupported;
    return PageView.builder(
      controller: widget.controller,
      onPageChanged: widget.onPageChanged,
      itemCount: widget.itemCount,
      itemBuilder: (context, index) {
        final child = widget.itemBuilder(context, index);
        if (!handleMouseWheel) return child;
        return Listener(
          behavior: HitTestBehavior.translucent,
          onPointerSignal: _onSignal,
          onPointerDown: _interrupt,
          onPointerPanZoomStart: _interrupt,
          child: child,
        );
      },
    );
  }
}
