import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yibubang/common/shortcut_config.dart';
import 'package:yibubang/models/chapter.dart';
import 'package:yibubang/models/question.dart';
import 'package:yibubang/screens/question_detail_page.dart';

void main() {
  testWidgets('side buttons reuse question navigation and honor modifiers', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    await ShortcutConfig.load();
    await ShortcutConfig.resetAll();
    addTearDown(ShortcutConfig.resetAll);
    await ShortcutConfig.assignBinding(
      ShortcutAction.nextQuestion,
      const KeyBinding.mouse(ShortcutMouseButton.forward, ctrl: true),
    );
    await ShortcutConfig.assignBinding(
      ShortcutAction.previousQuestion,
      const KeyBinding.mouse(ShortcutMouseButton.back),
    );

    final questions = [
      for (final id in ['1', '2']) Question(id: id, title: 'Question $id', userAnswer: ''),
    ];
    await tester.pumpWidget(
      MaterialApp(
        home: QuestionDetailPage(
          chapter: Chapter(
            id: 'chapter',
            name: 'Chapter',
            subjectId: 'subject',
            correct: 0,
            incorrect: 0,
            total: 2,
          ),
          questions: questions,
          userQuestions: [
            for (final q in questions)
              UserQuestion(
                id: q.id,
                chapterId: 'chapter',
                chapterParentId: 'subject',
                cutQuestion: '0',
                userAnswer: '',
                status: 0,
                collection: 0,
              ),
          ],
          questionIndex: 0,
          enableChapterSwitch: false,
        ),
      ),
    );
    await tester.pumpAndSettle();

    Future<void> press(int button) async {
      final click = await tester.startGesture(
        tester.getCenter(find.byType(Scaffold)),
        kind: PointerDeviceKind.mouse,
        buttons: button,
      );
      await click.up();
      await tester.pumpAndSettle();
    }

    await press(kForwardMouseButton);
    expect(find.text('Question 1'), findsOneWidget);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await press(kForwardMouseButton);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    expect(find.text('Question 2'), findsOneWidget);
    await press(kBackMouseButton);
    expect(find.text('Question 1'), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    expect(find.text('Question 2'), findsOneWidget);
  });
}
