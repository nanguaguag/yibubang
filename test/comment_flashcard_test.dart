import 'package:flutter_test/flutter_test.dart';
import 'package:markdown/markdown.dart' as md;
import 'package:yibubang/models/comment.dart';

void main() {
  test('keeps a text-only comment unchanged', () {
    const content = '  评论内容\n\n';
    for (final imageUrl in ['', '  ', 'not a URL', 'file:///tmp/image.png']) {
      expect(
        buildCommentFlashcardBack(content: content, imgWatermark: imageUrl),
        content,
      );
    }
  });

  test('appends the image as its own Markdown paragraph', () {
    const imageUrl = 'https://example.test/image(1).png?width=500';
    final back = buildCommentFlashcardBack(
      content: '第一段\n\n第二段',
      imgWatermark: ' $imageUrl ',
    );
    final paragraphs = md.Document(
      extensionSet: md.ExtensionSet.gitHubFlavored,
    ).parseLines(back.split('\n'));
    expect(paragraphs.map((node) => node.textContent), ['第一段', '第二段', '']);
    final image =
        (paragraphs.last as md.Element).children!.single as md.Element;
    expect(image.tag, 'img');
    expect(image.attributes['src'], imageUrl);
  });

  test('works when the image is the entire comment', () {
    final back = buildCommentFlashcardBack(
      content: '   ',
      imgWatermark: 'https://example.test/image.png',
    );
    expect(back, '![评论图片](<https://example.test/image.png>)');
  });
}
