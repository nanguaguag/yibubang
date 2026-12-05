import 'package:flutter/material.dart';

import 'reading_layout.dart';

/// Aligns the question type against the reading column, independently of
/// the progress counter beside it.
class QuestionHeaderMetadata extends StatelessWidget {
  const QuestionHeaderMetadata({
    super.key,
    required this.label,
    required this.progress,
  });

  final String label;
  final String progress;

  @override
  Widget build(BuildContext context) {
    final layout = ReadingLayoutController.instance;
    return ListenableBuilder(
      listenable: layout,
      builder: (context, _) => _buildAligned(context, layout.questionTypeAlign),
    );
  }

  Widget _buildAligned(BuildContext context, TextAlign align) {
    final theme = Theme.of(context);
    final style = theme.textTheme.labelMedium?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    final effectiveStyle = DefaultTextStyle.of(context).style.merge(style);
    const gap = 12.0;

    double widthOf(String value) {
      final painter = TextPainter(
        text: TextSpan(text: value, style: effectiveStyle),
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
        maxLines: 1,
      )..layout();
      final width = painter.width;
      painter.dispose();
      return width;
    }

    final labelWidget = Text(label, textAlign: align, style: style);
    final progressWidget = Text(
      progress,
      textAlign: TextAlign.right,
      style: style,
    );

    return LayoutBuilder(
      builder: (context, constraints) {
        final reserved = widthOf(progress) + gap;
        final required =
            widthOf(label) + reserved * (align == TextAlign.center ? 2 : 1);
        if (align == TextAlign.right || required > constraints.maxWidth) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [labelWidget, progressWidget],
          );
        }
        if (align == TextAlign.center) {
          return Stack(
            alignment: Alignment.center,
            children: [
              Padding(
                padding: EdgeInsets.symmetric(horizontal: reserved),
                child: SizedBox(width: double.infinity, child: labelWidget),
              ),
              Align(alignment: Alignment.centerRight, child: progressWidget),
            ],
          );
        }
        return Row(
          children: [
            Expanded(child: labelWidget),
            const SizedBox(width: gap),
            progressWidget,
          ],
        );
      },
    );
  }
}
