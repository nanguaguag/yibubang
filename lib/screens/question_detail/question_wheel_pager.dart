import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

/// Keeps Windows horizontal mouse-wheel ticks in one frame-paced drag so
/// PageView snaps once, after the wheel stops. Trackpad and touch keep their
/// original Flutter gesture path.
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

  late final AnimationController _blend = AnimationController(
    vsync: this,
    duration: _blendDuration,
  )..addListener(_onFrame);
  Drag? _drag;
  ScrollPosition? _position;
  Timer? _idle;
  double _distance = 0;
  double _delivered = 0;

  void _onSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent ||
        event.kind != PointerDeviceKind.mouse ||
        event.scrollDelta.dy != 0 ||
        event.scrollDelta.dx == 0 ||
        !event.scrollDelta.dx.isFinite ||
        widget.controller.positions.length != 1 ||
        MediaQuery.disableAnimationsOf(context)) {
      return;
    }

    final position = widget.controller.position;
    if (!position.hasContentDimensions ||
        !position.physics.shouldAcceptUserOffset(position)) {
      return;
    }
    final dx = event.scrollDelta.dx;
    final offset = axisDirectionIsReversed(position.axisDirection) ? -dx : dx;
    if (_drag == null &&
        ((offset < 0 && position.pixels <= position.minScrollExtent) ||
            (offset > 0 && position.pixels >= position.maxScrollExtent))) {
      return;
    }

    // This listener lives inside the PageView, so it can win before the pager's
    // stock wheel resolver. Any deeper scrollable still gets first refusal.
    GestureBinding.instance.pointerSignalResolver.register(event, (_) {
      if (!mounted) return;
      _drag ??= position.drag(
        DragStartDetails(
          globalPosition: event.position,
          // The synthetic drag must keep hit-testing its child for the next
          // wheel tick. Flutter does that for its trackpad-style drag activity.
          kind: PointerDeviceKind.trackpad,
        ),
        _clear,
      );
      _position = position;
      _distance = _distance - _delivered + dx;
      _delivered = 0;
      _blend.forward(from: 0);
      _idle?.cancel();
      _idle = Timer(_wheelIdle, _finish);
      event.respond(allowPlatformDefault: false);
    });
  }

  void _onFrame() {
    _deliver(_distance * Curves.easeOut.transform(_blend.value));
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
    _deliver(_distance);
    _drag?.end(DragEndDetails(primaryVelocity: 0));
  }

  void _interrupt(PointerEvent _) => _drag?.cancel();

  void _clear() {
    _drag = null;
    _position = null;
    _idle?.cancel();
    _idle = null;
    _distance = 0;
    _delivered = 0;
    _blend.stop();
  }

  @override
  void dispose() {
    _clear();
    _blend.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final smoothWheel =
        !kIsWeb && defaultTargetPlatform == TargetPlatform.windows;
    return PageView.builder(
      controller: widget.controller,
      onPageChanged: widget.onPageChanged,
      itemCount: widget.itemCount,
      itemBuilder: (context, index) {
        final child = widget.itemBuilder(context, index);
        if (!smoothWheel) return child;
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
