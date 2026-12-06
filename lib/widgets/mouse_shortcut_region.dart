import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';

import '../common/shortcut_config.dart';

/// Routes an extra mouse button from the hit widget to its nearest applicable
/// shortcut scope. Flutter still delivers the pointer to its normal targets;
/// the marker avoids a second shortcut when that event bubbles to another scope.
class MouseShortcutRegion extends StatelessWidget {
  const MouseShortcutRegion({
    super.key,
    required this.onShortcut,
    required this.child,
  });

  final bool Function(KeyBinding) onShortcut;
  final Widget child;

  static final _handled = Expando<bool>('mouse shortcut handled');

  void _handle(PointerDownEvent event) {
    final original = event.original ?? event;
    if (_handled[original] == true) return;
    final button = ShortcutMouseButton.fromPointer(event);
    if (button != null && onShortcut(KeyBinding.fromMouse(button))) {
      _handled[original] = true;
    }
  }

  @override
  Widget build(BuildContext context) => Listener(
    behavior: HitTestBehavior.translucent,
    onPointerDown: _handle,
    child: child,
  );
}
