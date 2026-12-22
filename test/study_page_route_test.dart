import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yibubang/common/adaptive_route.dart';
import 'package:yibubang/widgets/theme_controller.dart';

void main() {
  for (final platform in [TargetPlatform.windows, TargetPlatform.android]) {
    for (final (ms, reduced) in [(0, false), (50, false), (50, true)]) {
      testWidgets('$platform: ${ms}ms, reduced motion=$reduced', (
        tester,
      ) async {
        SharedPreferences.setMockInitialValues({});
        final theme = ThemeController.instance;
        final original = theme.animationDuration;
        addTearDown(() => theme.setAnimationDuration(original));
        await theme.setAnimationDuration(Duration(milliseconds: ms));

        late PageRoute<void> route;
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(platform: platform),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(disableAnimations: reduced),
              child: child!,
            ),
            home: Builder(
              builder: (context) => TextButton(
                onPressed: () {
                  route = studyPageRoute<void>(
                    context,
                    builder: (context) => const Scaffold(body: Text('Chapter')),
                  );
                  Navigator.of(context).push(route);
                },
                child: const Text('Open chapter'),
              ),
            ),
          ),
        );
        await tester.tap(find.text('Open chapter'));
        await tester.pump();
        expect(
          route,
          platform == TargetPlatform.android
              ? isA<MaterialPageRoute<void>>()
              : isA<CupertinoPageRoute<void>>(),
        );
        final animation = route.animation!;
        final duration = Duration(milliseconds: reduced ? 0 : ms);
        expect(route.transitionDuration, duration);
        expect(route.reverseTransitionDuration, duration);
        if (duration > Duration.zero) {
          await tester.pump(const Duration(milliseconds: 25));
          expect(animation.value, closeTo(0.5, 0.001));
          await tester.pump(const Duration(milliseconds: 25));
          expect(animation.value, closeTo(1, 0.001));
          // The controller changes status on the first frame past its endpoint.
          await tester.pump(const Duration(microseconds: 1));
        }
        expect(animation.status, AnimationStatus.completed);
        Navigator.of(tester.element(find.text('Chapter'))).pop();
        await tester.pump();
        if (duration > Duration.zero) {
          await tester.pump(duration + const Duration(microseconds: 1));
          await tester.pump();
        }
        expect(find.text('Chapter'), findsNothing);
      });
    }
  }
}
