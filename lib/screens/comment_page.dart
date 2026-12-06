import 'dart:async';
import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yibubang/common/ykb_encrypt.dart';

import '../common/adaptive_route.dart';
import '../common/request.dart';
import '../db/database_helper.dart';
import '../models/comment.dart';
import '../models/note.dart';
import '../models/question.dart';
import '../services/comment_service.dart';
import '../services/note_service.dart';
import '../services/ykb_sync_service.dart';
import '../widgets/common/app_network_image.dart';
import '../widgets/flashcard_edit_dialog.dart';
import '../widgets/image_view.dart';
import 'comment_reply_page.dart';
import 'my_page.dart';
import 'question_comments_page.dart';

Future<bool> checkLoginStatus() async {
  SharedPreferences prefs = await SharedPreferences.getInstance();
  return prefs.getBool('loggedin') ?? false;
}

/// 唤起发表评论底部弹窗（提交到医考帮并自动归纳保存到本地「我的评论」）
Future<bool> showPublishCommentSheet(
  BuildContext context, {
  required Question question,
}) async {
  final loggedIn = await checkLoginStatus();
  if (!context.mounted) return false;
  if (!loggedIn) {
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('请先登录医考帮账号后再发表评论')));
    return false;
  }

  final controller = TextEditingController();
  bool submitting = false;

  final result = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (sheetCtx) {
      return StatefulBuilder(
        builder: (ctx, setSheetState) {
          final bottomInset = MediaQuery.of(ctx).viewInsets.bottom;
          return Padding(
            padding: EdgeInsets.fromLTRB(16, 16, 16, bottomInset + 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Icon(
                      Icons.rate_review_outlined,
                      color: Theme.of(ctx).colorScheme.primary,
                    ),
                    const SizedBox(width: 8),
                    const Text(
                      '发表题目评论',
                      style: TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const Spacer(),
                    IconButton(
                      icon: const Icon(Icons.close),
                      onPressed: () => Navigator.of(ctx).pop(false),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: controller,
                  maxLines: 5,
                  minLines: 3,
                  autofocus: true,
                  decoration: InputDecoration(
                    hintText: '分享你的解题技巧、记忆口诀或疑问...',
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                    filled: true,
                    fillColor: Theme.of(ctx).colorScheme.surfaceContainerHighest
                        .withValues(alpha: 0.3),
                  ),
                ),
                const SizedBox(height: 12),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    FilledButton.icon(
                      icon: submitting
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          : const Icon(Icons.send_rounded, size: 16),
                      label: Text(submitting ? '发送中...' : '发布评论'),
                      onPressed: submitting
                          ? null
                          : () async {
                              final text = controller.text.trim();
                              if (text.isEmpty) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  const SnackBar(content: Text('请输入评论内容')),
                                );
                                return;
                              }
                              setSheetState(() => submitting = true);
                              try {
                                final resp = await CommentService.instance
                                    .publishComment(
                                      content: text,
                                      question: question,
                                    );
                                if (!ctx.mounted) return;
                                if (resp['code']?.toString() == '200') {
                                  Navigator.of(ctx).pop(true);
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    const SnackBar(
                                      content: Text('评论发布成功，已归纳至「我的评论」'),
                                    ),
                                  );
                                } else {
                                  setSheetState(() => submitting = false);
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(
                                      content: Text(
                                        resp['message']?.toString() ?? '评论发布失败',
                                      ),
                                    ),
                                  );
                                }
                              } catch (e) {
                                if (ctx.mounted) {
                                  setSheetState(() => submitting = false);
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(content: Text('发布异常: $e')),
                                  );
                                }
                              }
                            },
                    ),
                  ],
                ),
              ],
            ),
          );
        },
      );
    },
  );
  return result == true;
}

class CommentPage extends StatefulWidget {
  final Question question;
  // 外层滚动的控制器，用于实现「滚动到底自动加载下一页」
  final ScrollController? scrollController;

  const CommentPage({super.key, required this.question, this.scrollController});

  @override
  State<CommentPage> createState() => _CommentPageState();
}

class _CommentPageState extends State<CommentPage>
    with AutomaticKeepAliveClientMixin {
  int _tab = 1; // 1=最热, 0=最新, 2=我的点赞, 3=我的评论
  bool? _loggedIn; // null=检查登录状态中
  final List<Comment> _latest = [];
  final List<Comment> _hot = [];
  List<SavedComment> _myPraised = [];
  List<SavedComment> _myComments = [];
  Set<String> _praisedIds = {};
  Set<String> _opposedIds = {};
  int _page = 0; // 已加载页数
  bool _latestHasMore = true;
  bool _hotHasMore = true;
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    widget.scrollController?.addListener(_onScroll);
    CommentService.instance.commentSyncEventNotifier.addListener(
      _refreshLocalSaved,
    );
    _initData();
  }

  @override
  void didUpdateWidget(covariant CommentPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.scrollController != widget.scrollController) {
      oldWidget.scrollController?.removeListener(_onScroll);
      widget.scrollController?.addListener(_onScroll);
    }
    if (oldWidget.question.id != widget.question.id) {
      _latest.clear();
      _hot.clear();
      _myPraised = [];
      _myComments = [];
      _praisedIds = {};
      _opposedIds = {};
      _page = 0;
      _latestHasMore = true;
      _hotHasMore = true;
      _loading = false;
      _initData();
    }
  }

  @override
  void dispose() {
    widget.scrollController?.removeListener(_onScroll);
    CommentService.instance.commentSyncEventNotifier.removeListener(
      _refreshLocalSaved,
    );
    super.dispose();
  }

  // 保持评论区状态，避免滚出屏幕被 ListView 回收后评论重新加载
  @override
  bool get wantKeepAlive => true;

  Future<void> _refreshLocalSaved() async {
    try {
      final praised = await CommentService.instance.getLocalComments(
        widget.question.id,
        category: SavedCommentCategory.praise,
      );
      final mine = await CommentService.instance.getLocalComments(
        widget.question.id,
        category: SavedCommentCategory.myComment,
      );
      final opposedIds = await CommentService.instance
          .getLocalOpposedCommentIds(widget.question.id);
      if (mounted) {
        setState(() {
          _myPraised = praised;
          _myComments = mine;
          _praisedIds = praised.map((e) => e.commentId).toSet();
          _opposedIds = opposedIds;
        });
      }
    } catch (_) {}
  }

  Future<void> _initData() async {
    await _refreshLocalSaved();
    final loggedIn = await checkLoginStatus();
    if (!mounted) return;
    setState(() => _loggedIn = loggedIn);
    if (loggedIn) {
      // 与笔记相同：打开题目时后台自动从医考帮拉取本题「我的点赞」与「我的评论」并落库
      unawaited(
        CommentService.instance.syncCommentsForQuestion(widget.question),
      );
      await _loadMore();
    }
  }

  // 请求接口数据，page 为分页页码
  Future<CommentData> _fetchComments({required int page}) async {
    final prefs = await SharedPreferences.getInstance();
    final currentUserId = prefs.getString('user_id') ?? '';
    final meta = await YkbSyncService.instance.resolveQuestionMeta(
      widget.question.id,
      question: widget.question,
    );
    final outerIdentityId = meta.subjectId.isNotEmpty
        ? meta.subjectId
        : (prefs.getString('identityId') ?? meta.identityId);
    final response = await basicReq('/Comment/Main/list', {
      'subject_id': meta.subjectId,
      'identity_id': outerIdentityId,
      'obj_id': widget.question.id,
      'module_type': '1',
      'comment_type': '2',
      'break_point': getTimestamp(),
      'page': page.toString(),
      'app_id': meta.appId,
      'is_vip': '0',
      'is_svip': '0',
    });
    final dynamic code = response['code'];
    final bool isTokenExpired = code == 309 || code == '309';
    if (isTokenExpired) {
      return CommentData.fromJson({'hot': [], 'time_line': []});
    }
    final dynamic rawData = response['data'];
    CommentData data;
    if (rawData is Map<String, dynamic>) {
      data = CommentData.fromJson(rawData);
    } else if (rawData is Map) {
      data = CommentData.fromJson(Map<String, dynamic>.from(rawData));
    } else {
      data = CommentData.fromJson({'hot': [], 'time_line': []});
    }
    unawaited(
      CommentService.instance.harvestFromCommentList(
        [...data.hot, ...data.timeLine],
        questionId: widget.question.id,
        question: widget.question,
        currentUserId: currentUserId,
      ),
    );
    return data;
  }

  List<Comment> _currentList() {
    switch (_tab) {
      case 0:
        return _latest;
      case 2:
        return _myPraised.map((e) => e.toComment()).toList();
      case 3:
        return _myComments.map((e) => e.toComment()).toList();
      case 1:
      default:
        return _hot;
    }
  }

  bool _currentHasMore() {
    if (_tab == 2 || _tab == 3) return false;
    return _tab == 0 ? _latestHasMore : _hotHasMore;
  }

  void _onScroll() {
    if (_tab == 2 || _tab == 3) return;
    final controller = widget.scrollController;
    if (controller == null || !controller.hasClients) return;
    if (controller.position.pixels >=
        controller.position.maxScrollExtent - 200) {
      _loadMore();
    }
  }

  Future<void> _loadMore() async {
    if (_loading || !_currentHasMore()) return;
    setState(() => _loading = true);
    try {
      final int nextPage = _page + 1;
      final CommentData data = await _fetchComments(page: nextPage);
      if (!mounted) return;
      setState(() {
        _latest.addAll(data.timeLine);
        _hot.addAll(data.hot);
        _page = nextPage;
        if (data.timeLine.isEmpty) _latestHasMore = false;
        if (data.hot.isEmpty) _hotHasMore = false;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _loading = false);
    }
  }

  void _switchTab(int tab) {
    if (_tab == tab) return;
    setState(() => _tab = tab);
    if ((tab == 0 || tab == 1) && _currentList().isEmpty && _currentHasMore()) {
      _loadMore();
    }
  }

  Widget _buildHeader(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 10),
        Row(
          children: [
            Text('讨论评论', style: theme.textTheme.titleMedium),
            const SizedBox(width: 12),
            Expanded(
              child: Wrap(
                alignment: WrapAlignment.end,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 10,
                runSpacing: 4,
                children: [
                  TextButton.icon(
                    icon: const Icon(Icons.rate_review_outlined, size: 16),
                    label: const Text('写评论'),
                    style: TextButton.styleFrom(
                      foregroundColor: theme.colorScheme.secondary,
                      visualDensity: VisualDensity.compact,
                    ),
                    onPressed: () async {
                      final ok = await showPublishCommentSheet(
                        context,
                        question: widget.question,
                      );
                      if (ok && mounted) {
                        await _refreshLocalSaved();
                      }
                    },
                  ),
                  TextButton.icon(
                    icon: const Icon(Icons.sort_rounded, size: 17),
                    label: const Text('四维排序'),
                    style: TextButton.styleFrom(
                      foregroundColor: theme.colorScheme.primary,
                      visualDensity: VisualDensity.compact,
                    ),
                    onPressed: () => QuestionCommentsPage.open(
                      context,
                      question: widget.question,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        if (_loggedIn == true) ...[
          const SizedBox(height: 6),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                _buildTabBtn('最热', 1),
                const SizedBox(width: 8),
                _buildTabBtn('最新', 0),
                const SizedBox(width: 8),
                _buildTabBtn(
                  _myPraised.isEmpty ? '我的点赞' : '我的点赞 (${_myPraised.length})',
                  2,
                ),
                const SizedBox(width: 8),
                _buildTabBtn(
                  _myComments.isEmpty ? '我的评论' : '我的评论 (${_myComments.length})',
                  3,
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildTabBtn(String label, int tab) {
    return ChoiceChip(
      label: Text(label),
      selected: _tab == tab,
      onSelected: (_) => _switchTab(tab),
    );
  }

  Widget _buildGuest() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        const SizedBox(height: 5),
        const Text("您还没登录，无法在线加载医考帮评论哦～"),
        const SizedBox(height: 5),
        TextButton(
          child: const Text("点击登录"),
          onPressed: () {
            Navigator.push(
              context,
              adaptivePageRoute(builder: (context) => const AuthCheckPage()),
            );
          },
        ),
        const SizedBox(height: 5),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context); // AutomaticKeepAliveClientMixin 要求调用
    if (_loggedIn == null) {
      return const Center(child: CircularProgressIndicator());
    }
    final List<Comment> comments = _currentList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildHeader(context),
        if (_loggedIn == false)
          _buildGuest()
        else ...[
          if (comments.isEmpty && !_loading)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 24),
              child: Center(
                child: Text(
                  _tab == 2
                      ? '本题暂无您点赞的评论'
                      : (_tab == 3 ? '本题暂无您发表的评论' : '暂无评论'),
                ),
              ),
            ),
          ...comments.map(
            (c) => CommentItem(
              comment: c,
              question: widget.question,
              initiallyPraised: c.isPraise == '1' || _praisedIds.contains(c.id),
              initiallyOpposed: c.isOppose == '1' || _opposedIds.contains(c.id),
              praisedIds: _praisedIds,
              opposedIds: _opposedIds,
            ),
          ),
          if (_loading)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 16),
              child: Center(child: CircularProgressIndicator()),
            ),
          if (!_currentHasMore() && comments.isNotEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Center(
                child: TextButton.icon(
                  icon: const Icon(Icons.open_in_new_rounded, size: 15),
                  label: const Text('进入评论区看板'),
                  onPressed: () => QuestionCommentsPage.open(
                    context,
                    question: widget.question,
                  ),
                ),
              ),
            ),
        ],
      ],
    );
  }
}

// 单个评论项
class CommentItem extends StatelessWidget {
  final Comment comment;
  final Question question;
  final bool initiallyPraised;
  final bool initiallyOpposed;
  final Set<String> praisedIds;
  final Set<String> opposedIds;

  const CommentItem({
    super.key,
    required this.comment,
    required this.question,
    this.initiallyPraised = false,
    this.initiallyOpposed = false,
    this.praisedIds = const {},
    this.opposedIds = const {},
  });

  Widget _commentPraise(
    Comment targetComment,
    Question question,
    BuildContext context,
  ) {
    final bool isOuter = targetComment.id == comment.id;
    final bool initPraised = isOuter
        ? (initiallyPraised || targetComment.isPraise == '1')
        : (targetComment.isPraise == '1' ||
              praisedIds.contains(targetComment.id));
    final bool initOpposed = isOuter
        ? (initiallyOpposed || targetComment.isOppose == '1')
        : (targetComment.isOppose == '1' ||
              opposedIds.contains(targetComment.id));

    return _CommentActionBar(
      key: ValueKey('comment_action_${targetComment.id}'),
      comment: targetComment,
      question: question,
      initiallyPraised: initPraised,
      initiallyOpposed: initOpposed,
    );
  }

  void _showFullScreenImage(
    BuildContext context,
    List<String> imageUrls,
    int initialIndex,
  ) {
    Navigator.push(
      context,
      adaptivePageRoute(
        builder: (context) => FullScreenImageView(
          imageUrls: imageUrls,
          initialIndex: initialIndex,
        ),
      ),
    );
  }

  Widget _getReplyComment(
    Comment comment,
    BuildContext context, {
    int depth = 0,
  }) {
    int replyLength = comment.reply.length;
    if (replyLength == 0 || comment.parentId == '0') {
      return Container();
    } else if (depth == replyLength - 1) {
      return Container(
        width: double.infinity,
        padding: const EdgeInsets.all(8.0),
        margin: const EdgeInsets.only(bottom: 8.0),
        decoration: BoxDecoration(
          border: const Border(
            left: BorderSide(color: Colors.grey, width: 4.0),
          ),
          color: Colors.grey.withValues(alpha: 0.2),
        ),
        child: _commentContent(comment.reply[0], context),
      );
    } else if (depth < replyLength - 1) {
      return Container(
        width: double.infinity,
        padding: const EdgeInsets.all(8.0),
        margin: const EdgeInsets.only(bottom: 8.0),
        decoration: BoxDecoration(
          border: const Border(
            left: BorderSide(color: Colors.grey, width: 4.0),
          ),
          color: Colors.grey.withValues(alpha: 0.2),
        ),
        child: Column(
          children: [
            _getReplyComment(comment, context, depth: depth + 1),
            _commentContent(comment.reply[replyLength - 1 - depth], context),
          ],
        ),
      );
    } else {
      return Container();
    }
  }

  Widget _commentContent(Comment comment, BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // 用户头像和用户名
        Row(
          children: [
            CircleAvatar(
              maxRadius: 10,
              backgroundImage: comment.avatar.trim().isNotEmpty
                  ? AppNetworkImage.provider(comment.avatar)
                  : null,
              child: comment.avatar.trim().isEmpty
                  ? const Icon(Icons.person, size: 12)
                  : null,
            ),
            const SizedBox(width: 8.0),
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  comment.nickname,
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
                Text(
                  "${comment.school} ${comment.ctime}",
                  style: const TextStyle(
                    fontWeight: FontWeight.w300,
                    fontSize: 12,
                    color: Colors.grey,
                  ),
                ),
              ],
            ),
          ],
        ),
        const SizedBox(height: 8.0),
        // 如果是回复，则先显示引用的原评论内容
        _getReplyComment(comment, context),
        // 评论内容
        Text(comment.content, style: const TextStyle(fontSize: 16)),
        // 如果有图像，则显示图像
        if (comment.imgWatermark.isNotEmpty)
          InkWell(
            onTap: () {
              _showFullScreenImage(context, [comment.imgWatermark], 0);
            },
            child: Padding(
              padding: const EdgeInsets.all(4),
              child: AppNetworkImage(
                imageUrl: comment.imgWatermark,
                height: 200,
              ),
            ),
          ),
        // 点赞数显示
        _commentPraise(comment, question, context),
      ],
    );
  }

  void _showOptions(BuildContext context, Comment comment) {
    showModalBottomSheet(
      context: context,
      builder: (BuildContext ctx) {
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            const SizedBox(height: 16),
            ListTile(
              leading: const Icon(Icons.copy),
              title: const Text('复制评论'),
              onTap: () {
                Clipboard.setData(ClipboardData(text: comment.content));
                ScaffoldMessenger.of(context)
                    .showSnackBar(const SnackBar(content: Text('复制成功！')));
                Navigator.pop(ctx);
              },
            ),
            ListTile(
              leading: const Icon(Icons.thumb_up_alt_outlined),
              title: const Text('归纳保存到「我的点赞」'),
              onTap: () async {
                Navigator.pop(ctx);
                final saved = SavedComment.fromApiComment(
                  comment,
                  questionId: question.id,
                  category: SavedCommentCategory.praise.value,
                );
                await CommentService.instance.saveComment(
                  saved,
                  question: question,
                );
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('已归纳保存到「我的点赞」！')),
                  );
                }
              },
            ),
            ListTile(
              leading: const Icon(Icons.bookmark_add_outlined),
              title: const Text('保存为笔记'),
              onTap: () async {
                Navigator.pop(ctx);
                final now = DateTime.now().millisecondsSinceEpoch;
                final List<NoteImage> images = [];
                if (comment.imgWatermark.isNotEmpty) {
                  images.add(
                    NoteImage(
                      bImg: comment.imgWatermark,
                      sImg: comment.imgWatermark,
                    ),
                  );
                }
                final newNote = QuestionNote(
                  id: 'local_${now}_${question.id}',
                  questionId: question.id,
                  content: comment.content,
                  images: images,
                  timestamp: now,
                  updatedAt: now,
                );
                await NoteService.instance.saveNote(
                  newNote,
                  question: question,
                );
                if (context.mounted) {
                  ScaffoldMessenger.of(
                    context,
                  ).showSnackBar(const SnackBar(content: Text('已成功将评论保存为笔记！')));
                }
              },
            ),
            ListTile(
              leading: const Icon(Icons.style_outlined),
              title: const Text('制作成闪卡'),
              onTap: () async {
                Navigator.pop(ctx);
                Map<String, String> resolved = const {};
                try {
                  resolved = await DatabaseHelper.resolveSubjectAndChapter(
                    subjectId: question.chapterParentId,
                    chapterId: question.chapterId,
                  );
                } catch (_) {}
                final subject = resolved['subject'] ?? '';
                final chapter = resolved['chapter'] ?? '';
                final defaultTags = [
                  if (subject.isNotEmpty) subject,
                  if (chapter.isNotEmpty) chapter,
                  '评论精选',
                ];

                if (!context.mounted) return;

                FlashcardEditDialog.showAsBottomSheet(
                  context,
                  initialFront: question.title ?? '',
                  initialBack: comment.flashcardBackContent,
                  questionId: question.id,
                  initialTags: defaultTags,
                  restoreText: question.restore,
                  explainText: question.explain,
                  dialogTitle: '💬 评论制作闪卡',
                );
              },
            ),
            const SizedBox(height: 16),
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    void showOptions() => _showOptions(context, comment);

    return FocusableActionDetector(
      actions: {
        ActivateIntent: CallbackAction<ActivateIntent>(
          onInvoke: (_) {
            showOptions();
            return null;
          },
        ),
      },
      child: Builder(
        builder: (context) => Card(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: Focus.of(context).hasPrimaryFocus
                ? BorderSide(color: Theme.of(context).colorScheme.primary)
                : BorderSide.none,
          ),
          margin: const EdgeInsets.all(8.0),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onSecondaryTap: showOptions,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              supportedDevices: const {
                PointerDeviceKind.touch,
                PointerDeviceKind.stylus,
                PointerDeviceKind.invertedStylus,
              },
              onTap: showOptions,
              child: Padding(
                padding: const EdgeInsets.all(8.0),
                child: _commentContent(comment, context),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 单条评论（含主评论与递归引用评论）各自独立的赞/踩/回复操作栏
class _CommentActionBar extends StatefulWidget {
  final Comment comment;
  final Question question;
  final bool initiallyPraised;
  final bool initiallyOpposed;

  const _CommentActionBar({
    super.key,
    required this.comment,
    required this.question,
    this.initiallyPraised = false,
    this.initiallyOpposed = false,
  });

  @override
  State<_CommentActionBar> createState() => _CommentActionBarState();
}

class _CommentActionBarState extends State<_CommentActionBar> {
  late int _praiseCount;
  late int _opposeCount;
  bool _isPraised = false;
  bool _isOpposed = false;
  bool _isPraising = false;
  bool _isOpposing = false;

  @override
  void initState() {
    super.initState();
    _initStateFromProps();
    CommentService.instance.commentSyncEventNotifier.addListener(
      _syncFromOverride,
    );
  }

  @override
  void dispose() {
    CommentService.instance.commentSyncEventNotifier.removeListener(
      _syncFromOverride,
    );
    super.dispose();
  }

  void _initStateFromProps() {
    final override = CommentService.instance.getReactionOverride(
      widget.comment.id,
    );
    _praiseCount =
        override?.praiseCount ?? (int.tryParse(widget.comment.praiseNum) ?? 0);
    _opposeCount =
        override?.opposeCount ?? (int.tryParse(widget.comment.opposeNum) ?? 0);
    _isPraised =
        override?.isPraised ??
        (widget.initiallyPraised || widget.comment.isPraise == '1');
    _isOpposed =
        override?.isOpposed ??
        (widget.initiallyOpposed || widget.comment.isOppose == '1');
  }

  void _syncFromOverride() {
    if (!mounted) return;
    final override = CommentService.instance.getReactionOverride(
      widget.comment.id,
    );
    if (override == null) return;
    setState(() {
      if (override.praiseCount != null) _praiseCount = override.praiseCount!;
      if (override.opposeCount != null) _opposeCount = override.opposeCount!;
      if (override.isPraised != null) _isPraised = override.isPraised!;
      if (override.isOpposed != null) _isOpposed = override.isOpposed!;
    });
  }

  @override
  void didUpdateWidget(covariant _CommentActionBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    final override = CommentService.instance.getReactionOverride(
      widget.comment.id,
    );
    if (oldWidget.comment.id != widget.comment.id ||
        oldWidget.comment.praiseNum != widget.comment.praiseNum ||
        oldWidget.comment.opposeNum != widget.comment.opposeNum) {
      _initStateFromProps();
    } else if (override != null) {
      _syncFromOverride();
    } else {
      if (oldWidget.initiallyPraised != widget.initiallyPraised) {
        _isPraised = widget.initiallyPraised || widget.comment.isPraise == '1';
      }
      if (oldWidget.initiallyOpposed != widget.initiallyOpposed) {
        _isOpposed = widget.initiallyOpposed || widget.comment.isOppose == '1';
      }
    }
  }

  Future<void> _toggleReaction({required bool isPraise}) async {
    if (isPraise ? _isPraising : _isOpposing) return;

    final prefs = await SharedPreferences.getInstance();
    final loggedIn = prefs.getBool('loggedin') ?? false;
    if (!loggedIn) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('请先登录后再操作')));
      return;
    }

    final bool cancel = isPraise ? _isPraised : _isOpposed;
    final String actionLabel = isPraise
        ? (cancel ? '取消点赞' : '点赞')
        : (cancel ? '取消反对' : '反对');

    setState(() {
      if (isPraise) {
        _isPraising = true;
      } else {
        _isOpposing = true;
      }
    });

    try {
      final resp = isPraise
          ? await CommentService.instance.praiseComment(
              comment: widget.comment,
              question: widget.question,
              cancel: cancel,
            )
          : await CommentService.instance.opposeComment(
              comment: widget.comment,
              question: widget.question,
              cancel: cancel,
            );

      if (!mounted) return;
      if (resp['code'] == '200' || resp['code'] == 200) {
        final override = CommentService.instance.getReactionOverride(
          widget.comment.id,
        );
        setState(() {
          if (isPraise) {
            _isPraised = override?.isPraised ?? !cancel;
            _praiseCount =
                override?.praiseCount ??
                (cancel
                    ? (_praiseCount - 1).clamp(0, 1 << 30)
                    : _praiseCount + 1);
          } else {
            _isOpposed = override?.isOpposed ?? !cancel;
            _opposeCount =
                override?.opposeCount ??
                (cancel
                    ? (_opposeCount - 1).clamp(0, 1 << 30)
                    : _opposeCount + 1);
          }
        });
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(resp['message']?.toString() ?? '$actionLabel失败'),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('$actionLabel出错: $e')));
      }
    } finally {
      if (mounted) {
        setState(() {
          if (isPraise) {
            _isPraising = false;
          } else {
            _isOpposing = false;
          }
        });
      }
    }
  }

  Widget _gotoReplyBtn(BuildContext context) {
    if (widget.comment.replies != '0' && widget.comment.replies.isNotEmpty) {
      return TextButton(
        child: Text('${widget.comment.replies}条回复'),
        onPressed: () {
          Navigator.push(
            context,
            adaptivePageRoute(
              builder: (context) => CommentReplyPage(
                comment: widget.comment,
                question: widget.question,
              ),
            ),
          );
        },
      );
    }
    return const SizedBox.shrink();
  }

  @override
  Widget build(BuildContext context) {
    final Color praiseColor = _isPraised ? Colors.green : Colors.grey;
    final Color opposeColor = _isOpposed ? Colors.red : Colors.grey;

    return Row(
      mainAxisAlignment: MainAxisAlignment.end,
      children: [
        _gotoReplyBtn(context),
        InkWell(
          onTap: _isPraising ? null : () => _toggleReaction(isPraise: true),
          borderRadius: BorderRadius.circular(12),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6.0, vertical: 4.0),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  _isPraised ? Icons.thumb_up : Icons.thumb_up_outlined,
                  size: 16,
                  color: praiseColor,
                ),
                const SizedBox(width: 4.0),
                Text(
                  '$_praiseCount',
                  style: TextStyle(
                    color: praiseColor,
                    fontWeight: _isPraised
                        ? FontWeight.bold
                        : FontWeight.normal,
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(width: 8.0),
        InkWell(
          onTap: _isOpposing ? null : () => _toggleReaction(isPraise: false),
          borderRadius: BorderRadius.circular(12),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6.0, vertical: 4.0),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  _isOpposed ? Icons.thumb_down : Icons.thumb_down_outlined,
                  size: 16,
                  color: opposeColor,
                ),
                const SizedBox(width: 4.0),
                Text(
                  '$_opposeCount',
                  style: TextStyle(
                    color: _isOpposed ? Colors.redAccent : Colors.grey,
                    fontWeight: _isOpposed
                        ? FontWeight.bold
                        : FontWeight.normal,
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
