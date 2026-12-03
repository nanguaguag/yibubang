/// Builds the back of a flashcard from a comment and its displayed image.
String buildCommentFlashcardBack({
  required String content,
  required String imageUrl,
}) {
  final uri = Uri.tryParse(imageUrl.trim());
  if (uri == null ||
      (uri.scheme != 'http' && uri.scheme != 'https') ||
      uri.host.isEmpty) {
    return content;
  }

  // Angle-bracket destinations preserve parentheses in URLs.
  final image = '![评论图片](<$uri>)';
  return content.trim().isEmpty ? image : '$content\n\n$image';
}
