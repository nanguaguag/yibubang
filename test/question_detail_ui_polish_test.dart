import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yibubang/models/chapter.dart';
import 'package:yibubang/models/question.dart';
import 'package:yibubang/models/question_section_config.dart';
import 'package:yibubang/screens/question_detail/question_detail_controller.dart';
import 'package:yibubang/screens/question_detail/question_page_item.dart';
import 'package:yibubang/screens/question_detail_page.dart';
import 'package:yibubang/widgets/reading_layout.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await ReadingLayoutController.instance.load();
    await ReadingLayoutController.instance.reset();
    final sections = QuestionSectionConfig.getDefaultSections();
    for (final section in sections) {
      section.enabled = section.id == 'answer_stat';
    }
    await QuestionSectionConfig.saveConfig(sections);
  });

  tearDown(() async {
    await QuestionSectionConfig.resetToDefault();
  });

  Chapter buildChapter([String name = '呼吸系统疾病总论']) => Chapter(
    id: 'c1',
    name: name,
    subjectId: 's1',
    correct: 0,
    incorrect: 0,
    total: 1,
  );

  Question buildQuestion({required String type, required String answer}) {
    final options = [
      {'key': 'A', 'title': '短选项甲'},
      {
        'key': 'B',
        'title': '这是一条比较长的选项文本，用来验证在窄屏和宽屏下自动换行时，提交前后每一行文字和外框位置都能做到像素级完全不变。',
      },
      {'key': 'C', 'title': 'Option C with mixed 中文内容'},
      {'key': 'D', 'title': '选项丁'},
    ];
    return Question(
      id: 'q-$type',
      title: '测试题干内容',
      type: type,
      typeStr: type == '1' ? '单选题' : '多选题',
      answer: answer,
      userAnswer: '',
      option: jsonEncode(options),
    );
  }

  testWidgets('多选题提交按钮放大并紧贴选项下方居中显示', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final question = buildQuestion(type: '2', answer: 'AB');
    final uq = UserQuestion(
      id: question.id,
      chapterId: 'c1',
      chapterParentId: 's1',
      cutQuestion: '0',
      userAnswer: '',
      status: 0,
      collection: 0,
    );
    final controller = QuestionDetailController(
      chapter: buildChapter(),
      questions: [question],
      userQuestions: [uq],
      initialIndex: 0,
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(
          useMaterial3: true,
          visualDensity: VisualDensity.standard,
        ),
        home: Scaffold(
          body: QuestionPageItem(
            question: question,
            userQuestion: uq,
            index: 0,
            controller: controller,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final submitBtn = find.widgetWithText(FilledButton, '提交');
    expect(submitBtn, findsOneWidget);

    final btnRect = tester.getRect(submitBtn);
    final readingRect = tester.getRect(find.byType(ReadingContent));
    final lastOptionTile = find.byType(CheckboxListTile).last;
    final lastOptionRect = tester.getRect(lastOptionTile);

    expect(btnRect.width, greaterThanOrEqualTo(180));
    expect(btnRect.height, greaterThanOrEqualTo(48));
    expect(btnRect.center.dx, closeTo(readingRect.center.dx, 0.5));
    expect(btnRect.top - lastOptionRect.bottom, 8.0);
  });

  for (final caseData in [
    (
      name: '单选题-移动端密度',
      type: '1',
      answer: 'A',
      userAnswer: 'B',
      density: VisualDensity.standard,
      size: const Size(390, 844),
    ),
    (
      name: '多选题-移动端密度',
      type: '2',
      answer: 'AB',
      userAnswer: 'AC',
      density: VisualDensity.standard,
      size: const Size(390, 844),
    ),
    (
      name: '单选题-桌面端紧凑密度',
      type: '1',
      answer: 'A',
      userAnswer: 'A',
      density: VisualDensity.compact,
      size: const Size(1280, 800),
    ),
    (
      name: '多选题-桌面端紧凑密度',
      type: '2',
      answer: 'AB',
      userAnswer: 'AB',
      density: VisualDensity.compact,
      size: const Size(1280, 800),
    ),
  ]) {
    testWidgets('${caseData.name}提交前后选项文本位置像素级不变', (tester) async {
      await tester.binding.setSurfaceSize(caseData.size);
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final question = buildQuestion(
        type: caseData.type,
        answer: caseData.answer,
      );
      final uq = UserQuestion(
        id: question.id,
        chapterId: 'c1',
        chapterParentId: 's1',
        cutQuestion: '0',
        userAnswer: '',
        status: 0,
        collection: 0,
      );
      final controller = QuestionDetailController(
        chapter: buildChapter(),
        questions: [question],
        userQuestions: [uq],
        initialIndex: 0,
      );
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(
            useMaterial3: true,
            visualDensity: caseData.density,
          ),
          home: Scaffold(
            body: QuestionPageItem(
              question: question,
              userQuestion: uq,
              index: 0,
              controller: controller,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final optionTexts = (jsonDecode(question.option!) as List)
          .cast<Map<String, dynamic>>()
          .map((e) => '${e['key']}. ${e['title']}')
          .toList();

      final beforeRects = {
        for (final text in optionTexts) text: tester.getRect(find.text(text)),
      };
      final stemBefore = tester.getRect(find.text('测试题干内容'));

      // 模拟提交后切换为已作答态
      uq.userAnswer = caseData.userAnswer;
      uq.status = caseData.userAnswer == caseData.answer ? 1 : 2;
      controller.notifyListeners();
      await tester.pumpAndSettle();

      expect(tester.getRect(find.text('测试题干内容')), stemBefore);
      for (final text in optionTexts) {
        final afterRect = tester.getRect(find.text(text));
        final beforeRect = beforeRects[text]!;
        expect(afterRect, beforeRect, reason: '选项 "$text" 提交后位置发生偏移');
      }
      expect(find.byKey(const ValueKey('section_answer_stat')), findsOneWidget);
    });
  }

  for (final caseData in [
    (
      name: 'Android 竖屏章节标题靠左',
      platform: TargetPlatform.android,
      size: const Size(390, 844),
      expectedCenterTitle: false,
    ),
    (
      name: 'Android 横屏章节标题居中',
      platform: TargetPlatform.android,
      size: const Size(844, 390),
      expectedCenterTitle: true,
    ),
    (
      name: 'iOS 竖屏章节标题靠左',
      platform: TargetPlatform.iOS,
      size: const Size(390, 844),
      expectedCenterTitle: false,
    ),
    (
      name: 'iOS 横屏章节标题居中',
      platform: TargetPlatform.iOS,
      size: const Size(844, 390),
      expectedCenterTitle: true,
    ),
    (
      name: 'macOS 宽屏章节标题居中',
      platform: TargetPlatform.macOS,
      size: const Size(1280, 800),
      expectedCenterTitle: true,
    ),
    (
      name: 'Windows 窄竖窗章节标题保持居中',
      platform: TargetPlatform.windows,
      size: const Size(560, 800),
      expectedCenterTitle: true,
    ),
  ]) {
    testWidgets(
      caseData.name,
      (tester) async {
        tester.view.physicalSize = caseData.size;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final question = buildQuestion(type: '1', answer: 'A');
        final uq = UserQuestion(
          id: question.id,
          chapterId: 'c1',
          chapterParentId: 's1',
          cutQuestion: '0',
          userAnswer: '',
          status: 0,
          collection: 0,
        );

        await tester.pumpWidget(
          MaterialApp(
            home: QuestionDetailPage(
              chapter: buildChapter('呼吸系统疾病总论'),
              questions: [question],
              userQuestions: [uq],
              questionIndex: 0,
            ),
          ),
        );
        await tester.pumpAndSettle();

        final appBar = tester.widget<AppBar>(find.byType(AppBar));
        expect(appBar.centerTitle, caseData.expectedCenterTitle);

        final titleRect = tester.getRect(find.text('呼吸系统疾病总论'));
        final appBarRect = tester.getRect(find.byType(AppBar));
        if (caseData.expectedCenterTitle) {
          expect(titleRect.center.dx, closeTo(appBarRect.center.dx, 2.0));
        } else {
          expect(titleRect.left, lessThan(appBarRect.center.dx - 40));
        }
      },
      variant: TargetPlatformVariant({caseData.platform}),
    );
  }
}
