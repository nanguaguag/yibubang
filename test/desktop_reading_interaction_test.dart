import 'dart:convert';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yibubang/models/chapter.dart';
import 'package:yibubang/models/comment.dart';
import 'package:yibubang/models/question.dart';
import 'package:yibubang/models/question_section_config.dart';
import 'package:yibubang/screens/comment_page.dart';
import 'package:yibubang/screens/question_detail_page.dart';

void main() {
  const stem = 'Alpha beta gamma delta epsilon zeta eta theta';
  final question = Question(
    id: 'q1',
    title: stem,
    type: '2',
    answer: 'AB',
    userAnswer: '',
    option: jsonEncode([
      {'key': 'A', 'title': 'first'},
      {'key': 'B', 'title': 'second'},
      for (final key in 'CDEFGHIJKLMNOP'.split(''))
        {'key': key, 'title': 'option $key'},
    ]),
  );

  for (final judged in [false, true]) {
    testWidgets(
      'primary drag selects the ${judged ? 'judged' : 'unanswered'} stem without paging or scrolling',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final sections = QuestionSectionConfig.getDefaultSections();
        for (final section in sections) {
          section.enabled = false;
        }
        await QuestionSectionConfig.saveConfig(sections);
        addTearDown(QuestionSectionConfig.resetToDefault);

        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        String? copied;
        messenger.setMockMethodCallHandler(SystemChannels.platform, (
          call,
        ) async {
          if (call.method == 'Clipboard.setData') {
            copied = (call.arguments as Map)['text'] as String;
          }
          return null;
        });
        addTearDown(
          () =>
              messenger.setMockMethodCallHandler(SystemChannels.platform, null),
        );

        await tester.pumpWidget(
          MaterialApp(
            home: QuestionDetailPage(
              chapter: Chapter(
                id: 'c1',
                name: 'Selection',
                subjectId: 's1',
                correct: 0,
                incorrect: 0,
                total: 2,
              ),
              questions: [
                question,
                Question(id: 'q2', title: 'Next question', userAnswer: ''),
              ],
              userQuestions: [
                UserQuestion(
                  id: 'q1',
                  chapterId: 'c1',
                  chapterParentId: 's1',
                  cutQuestion: '0',
                  userAnswer: judged ? 'AB' : '',
                  status: judged ? 1 : 0,
                  collection: 0,
                ),
                UserQuestion(
                  id: 'q2',
                  chapterId: 'c1',
                  chapterParentId: 's1',
                  cutQuestion: '0',
                  userAnswer: '',
                  status: 0,
                  collection: 0,
                ),
              ],
              questionIndex: 0,
            ),
          ),
        );
        await tester.pumpAndSettle();

        final stemText = find.text(stem);
        final bounds = tester.getRect(stemText);
        final paragraph = tester.renderObject<RenderParagraph>(
          find.descendant(of: stemText, matching: find.byType(RichText)),
        );
        Offset characterEdge(int offset, {required bool trailing}) {
          final glyph = paragraph
              .getBoxesForSelection(
                TextSelection(baseOffset: offset, extentOffset: offset + 1),
              )
              .single
              .toRect();
          return paragraph.localToGlobal(
            Offset(
              trailing ? glyph.right - 1 : glyph.left + 1,
              glyph.center.dy,
            ),
          );
        }

        final start = characterEdge(0, trailing: false);
        final drag = await tester.startGesture(
          start,
          kind: PointerDeviceKind.mouse,
        );
        await drag.moveTo(start + const Offset(35, 0));
        await tester.pump();
        await drag.moveTo(characterEdge(12, trailing: true));
        await tester.pump();
        await drag.up();
        await tester.pumpAndSettle();

        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pump();
        expect(copied, startsWith('Alpha beta'));
        expect(copied, isNot(stem));
        expect(tester.getRect(stemText), bounds);
        expect(
          tester.widget<PageView>(find.byType(PageView)).controller!.page,
          0,
        );
        if (!judged) {
          await tester.tap(
            find.text('A. first'),
            kind: PointerDeviceKind.mouse,
          );
          await tester.pumpAndSettle();
          final option = find.widgetWithText(CheckboxListTile, 'A. first');
          expect(tester.widget<CheckboxListTile>(option).value, isTrue);
        }
        final list = tester.state<ScrollableState>(
          find.descendant(
            of: find.byType(ListView),
            matching: find.byType(Scrollable),
          ),
        );
        expect(list.position.maxScrollExtent, greaterThan(0));
        await tester.dragFrom(
          bounds.center,
          const Offset(0, -80),
          kind: PointerDeviceKind.mouse,
        );
        await tester.pumpAndSettle();
        expect(list.position.pixels, 0);

        await tester.sendEventToBinding(
          PointerScrollEvent(
            kind: PointerDeviceKind.mouse,
            position: bounds.center,
            scrollDelta: const Offset(0, 120),
          ),
        );
        await tester.pumpAndSettle();
        expect(list.position.pixels, greaterThan(0));
      },
      variant: TargetPlatformVariant({TargetPlatform.windows}),
    );
  }

  testWidgets('comment options use right click, retaining touch tap', (
    tester,
  ) async {
    const content = 'A comment';
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CommentItem(
            comment: Comment.fromJson({'id': 'c', 'content': content}),
            question: question,
          ),
        ),
      ),
    );
    final text = find.text(content);
    final menu = find.byType(BottomSheet);
    await tester.tap(text, kind: PointerDeviceKind.mouse);
    await tester.pumpAndSettle();
    expect(menu, findsNothing);

    final rightClick = await tester.startGesture(
      tester.getCenter(text),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await rightClick.up();
    await tester.pumpAndSettle();
    expect(menu, findsOneWidget);
    Navigator.of(tester.element(menu)).pop();
    await tester.pumpAndSettle();

    await tester.tap(text);
    await tester.pumpAndSettle();
    expect(menu, findsOneWidget);
    Navigator.of(tester.element(menu)).pop();
    await tester.pumpAndSettle();

    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(menu, findsOneWidget);
  });
}
