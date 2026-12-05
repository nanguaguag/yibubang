import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:photo_view/photo_view.dart';
import 'package:yibubang/widgets/image_view.dart';

void main() {
  testWidgets('mouse and keyboard zoom, trackpad pinch and context menus', (
    tester,
  ) async {
    final file = File('assets/icon/icon.png');
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    await tester.runAsync(() {
      return precacheImage(
        FileImage(file),
        tester.element(find.byType(SizedBox).first),
      );
    });
    await tester.pumpWidget(
      MaterialApp(
        home: FullScreenImageView(imageUrls: [file.path], initialIndex: 0),
      ),
    );
    await tester.pumpAndSettle();

    final position = tester.getCenter(find.byType(PhotoView));
    final mouseHold = await tester.startGesture(
      position,
      kind: PointerDeviceKind.mouse,
      buttons: kPrimaryMouseButton,
    );
    await tester.pump(const Duration(milliseconds: 600));
    await mouseHold.up();
    await tester.pumpAndSettle();
    expect(find.text('保存图像'), findsNothing);
    expect(find.byType(FullScreenImageView), findsOneWidget);

    final rightClick = await tester.startGesture(
      position,
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await rightClick.up();
    await tester.pumpAndSettle();
    expect(find.text('保存图像'), findsOneWidget);
    expect(find.byType(BottomSheet), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('保存图像'), findsNothing);

    await tester.longPressAt(position);
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();

    final controller = tester
        .widget<PhotoView>(find.byType(PhotoView))
        .controller!;
    final fitScale = controller.scale!;
    await tester.sendKeyEvent(LogicalKeyboardKey.equal);
    await tester.pump();
    final enlarged = controller.scale!;
    expect(enlarged, greaterThan(fitScale));
    await tester.sendKeyEvent(LogicalKeyboardKey.numpadAdd);
    await tester.pump();
    final furtherEnlarged = controller.scale!;
    expect(furtherEnlarged, greaterThan(enlarged));
    await tester.sendKeyEvent(LogicalKeyboardKey.minus);
    await tester.pump();
    expect(controller.scale!, closeTo(enlarged, 0.00001));
    await tester.sendKeyEvent(LogicalKeyboardKey.digit0);
    await tester.pump();
    expect(controller.scale!, closeTo(fitScale, 0.00001));

    Future<void> wheel(Offset delta) async {
      await tester.sendEventToBinding(
        PointerScrollEvent(
          kind: PointerDeviceKind.mouse,
          position: position,
          scrollDelta: delta,
        ),
      );
      await tester.pump();
    }

    await wheel(const Offset(0, 100));
    expect(controller.scale!, closeTo(fitScale, 0.00001));
    await wheel(const Offset(0, -100));
    expect(controller.scale!, closeTo(enlarged, 0.00001));
    await wheel(const Offset(100, -20));
    expect(controller.scale!, closeTo(enlarged, 0.00001));
    await wheel(const Offset(0, 100));
    expect(controller.scale!, closeTo(fitScale, 0.00001));

    final trackpad = await tester.createGesture(
      kind: PointerDeviceKind.trackpad,
    );
    await trackpad.panZoomStart(position);
    await trackpad.panZoomUpdate(position, scale: 1.25);
    await trackpad.panZoomUpdate(position, scale: 1.5);
    await trackpad.panZoomEnd();
    await tester.pumpAndSettle();
    expect(controller.scale!, greaterThan(fitScale));
  });
}
