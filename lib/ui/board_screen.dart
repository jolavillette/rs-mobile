import 'dart:async';

import 'package:flutter/material.dart';
import 'package:fluttertoast/fluttertoast.dart';
import 'package:provider/provider.dart';
import 'package:retroshare/apiUtils/boards.dart';
import 'package:retroshare/apiUtils/gxs_content.dart';
import 'package:retroshare/common/retroshare_links.dart';
import 'package:retroshare/common/rs_tokens.dart';
import 'package:retroshare/provider/auth.dart';
import 'package:retroshare/provider/identity.dart';
import 'package:retroshare/ui/gxs/gxs_body.dart';

// The page a board link (retroshare://posted?name=&id=&msgid=) opens: the
// board's posts, sorted as on the desktop (hot, new, top), and the page of a
// post with its link, image, notes, votes and comments. Boards come from the
// friends while the Boards service is on; it is off on a phone unless the
// user turns it on.

void _say(String message) => unawaited(Fluttertoast.showToast(msg: message));

enum _State { loading, serviceOff, waiting, notFound, found, error }

enum _Sort { hot, newest, top }

class BoardScreen extends StatefulWidget {
  const BoardScreen({
    required this.boardId,
    this.name = '',
    this.openPostId,
    super.key,
  });

  final String boardId;

  /// The name the link gives, shown until the board is found.
  final String name;

  /// The post the link names, opened once the board is read.
  final String? openPostId;

  @override
  State<BoardScreen> createState() => _BoardScreenState();
}

class _BoardScreenState extends State<BoardScreen> {
  _State _state = _State.loading;
  String _error = '';
  Board? _board;
  BoardContent _content = BoardContent(const [], const []);
  _Sort _sort = _Sort.hot;
  bool _postOpened = false;
  late final Boards _boards;
  late final GxsAuthorNames _names;

  @override
  void initState() {
    super.initState();
    final token =
        Provider.of<AccountCredentials>(context, listen: false).authtoken!;
    _boards = Boards(token);
    _names = GxsAuthorNames(token);
    unawaited(_load());
  }

  Future<void> _load({bool wait = true}) async {
    setState(() => _state = _State.loading);
    try {
      if (!await _boards.serviceOn()) {
        if (mounted) setState(() => _state = _State.serviceOff);
        return;
      }
      var board = await _boards.board(widget.boardId);
      // Not on the phone yet: the friends send their boards a little later.
      for (var i = 0; wait && board == null && i < 6; i++) {
        if (!mounted) return;
        if (i == 0) setState(() => _state = _State.waiting);
        await Future<void>.delayed(const Duration(seconds: 5));
        board = await _boards.board(widget.boardId);
      }
      if (!mounted) return;
      if (board == null) {
        setState(() => _state = _State.notFound);
        return;
      }
      final content = await _boards.content(widget.boardId);
      if (!mounted) return;
      setState(() {
        _board = board;
        _content = content;
        _state = _State.found;
      });
      final learnt = await _names.load([
        for (final p in content.posts) p.meta.authorId,
        for (final c in content.comments) c.meta.authorId,
      ]);
      if (learnt && mounted) setState(() {});
      _openLinkedPost();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = '$e';
        _state = _State.error;
      });
    }
  }

  void _openLinkedPost() {
    final postId = widget.openPostId;
    if (_postOpened || postId == null || postId.isEmpty) return;
    _postOpened = true;
    final post = _content.posts.where(
      (p) => p.meta.id == postId || p.meta.versionOf == postId,
    );
    if (post.isEmpty) {
      _say('This post is not on this phone yet: the board opens.');
      return;
    }
    unawaited(_openPost(post.first));
  }

  Future<void> _openPost(BoardPost post) async {
    final board = _board;
    if (board == null) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => BoardPostScreen(
          board: board,
          post: post,
          boards: _boards,
          names: _names,
          comments: _content.commentsOf(post.meta.id),
        ),
      ),
    );
    if (mounted) await _load(wait: false);
  }

  Future<void> _turnOn() async {
    final locationId = Provider.of<AccountCredentials>(context, listen: false)
        .loggedinAccount
        ?.locationId;
    if (locationId == null) return;
    setState(() => _state = _State.loading);
    try {
      if (!await _boards.turnOn(locationId)) throw Exception('the core refused');
    } catch (e) {
      _say('Could not turn Boards on: $e');
    }
    await _load();
  }

  Future<void> _askAgain() async {
    _say(
      await _boards.askFriendsAgain()
          ? 'Your friends online send their boards again.'
          : 'The request failed.',
    );
    await _load();
  }

  Future<void> _follow(bool follow) async {
    final done = await _boards.subscribe(widget.boardId, follow);
    _say(
      done
          ? (follow ? 'You follow this board.' : 'You no longer follow it.')
          : 'The core refused.',
    );
    await _load(wait: false);
  }

  List<BoardPost> get _sorted {
    final posts = [..._content.posts];
    double key(BoardPost p) => switch (_sort) {
          _Sort.hot => p.hotScore,
          _Sort.newest => p.meta.published.toDouble(),
          _Sort.top => p.topScore,
        };
    posts.sort((a, b) => key(b).compareTo(key(a)));
    return posts;
  }

  @override
  Widget build(BuildContext context) {
    final board = _board;
    final title = board != null && board.name.isNotEmpty
        ? board.name
        : widget.name.isNotEmpty
            ? widget.name
            : 'Board';
    return Scaffold(
      appBar: AppBar(
        title: Text(title),
        actions: [
          if (_state == _State.found && board != null) ...[
            PopupMenuButton<_Sort>(
              icon: const Icon(Icons.sort),
              tooltip: 'Sort',
              initialValue: _sort,
              onSelected: (sort) => setState(() => _sort = sort),
              itemBuilder: (_) => const [
                PopupMenuItem(value: _Sort.hot, child: Text('Hot')),
                PopupMenuItem(value: _Sort.newest, child: Text('New')),
                PopupMenuItem(value: _Sort.top, child: Text('Top')),
              ],
            ),
            PopupMenuButton<bool>(
              onSelected: _follow,
              itemBuilder: (_) => [
                PopupMenuItem(
                  value: !board.subscribed,
                  child: Text(board.subscribed ? 'Unfollow' : 'Follow'),
                ),
              ],
            ),
          ],
        ],
      ),
      body: _body(context),
    );
  }

  Widget _text(String text, {bool title = false}) {
    final rs = context.rs;
    return Padding(
      padding: const EdgeInsets.only(bottom: RsScale.s3),
      child: Text(
        text,
        style: TextStyle(
          fontSize: title ? RsScale.tH3 : RsScale.tBody,
          color: title ? rs.ink : rs.inkBody,
        ),
      ),
    );
  }

  Widget _page(List<Widget> children) => ListView(
        padding: const EdgeInsets.all(RsScale.s5),
        children: children,
      );

  Widget _body(BuildContext context) {
    switch (_state) {
      case _State.loading:
        return const Center(child: CircularProgressIndicator());
      case _State.waiting:
        return _page([
          const Center(child: CircularProgressIndicator()),
          const SizedBox(height: RsScale.s4),
          _text('This board is not on this phone yet: waiting for your '
              'friends to send it...'),
        ]);
      case _State.error:
        return _page([_text('Cannot open this board: $_error')]);
      case _State.serviceOff:
        return _page([
          _text('Boards are off on this phone.', title: true),
          _text('Turned on, this phone gets the boards of its friends. It '
              'uses some mobile data and storage. You can turn it off again '
              'in Preferences, Permissions.'),
          Align(
            alignment: Alignment.centerLeft,
            child: FilledButton(
              onPressed: _turnOn,
              child: const Text('Turn on Boards'),
            ),
          ),
        ]);
      case _State.notFound:
        return _page([
          _text('This board is not on this phone yet.', title: true),
          _text('Boards come from your friends: none of those online has '
              'sent it so far. Asking them again makes them send all their '
              'boards, which uses some data.'),
          Wrap(
            spacing: RsScale.s3,
            children: [
              FilledButton(
                onPressed: _askAgain,
                child: const Text('Ask your friends again'),
              ),
              OutlinedButton(
                onPressed: _load,
                child: const Text('Look again'),
              ),
            ],
          ),
        ]);
      case _State.found:
        return RefreshIndicator(
          onRefresh: () => _load(wait: false),
          child: _posts(context),
        );
    }
  }

  Widget _posts(BuildContext context) {
    final rs = context.rs;
    final board = _board!;
    final posts = _sorted;
    return ListView(
      children: [
        if (board.description.trim().isNotEmpty || board.image != null)
          Padding(
            padding: const EdgeInsets.all(RsScale.s4),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (board.image != null)
                  Padding(
                    padding: const EdgeInsets.only(right: RsScale.s3),
                    child: Image.memory(board.image!, width: 56, height: 56),
                  ),
                Expanded(
                  child: Text(
                    board.description.trim(),
                    style: TextStyle(color: rs.inkBody),
                  ),
                ),
              ],
            ),
          ),
        if (posts.isEmpty)
          Padding(
            padding: const EdgeInsets.all(RsScale.s5),
            child: Text(
              'No post on this phone yet. Pull down to look again.',
              style: TextStyle(color: rs.inkBody),
            ),
          ),
        for (final post in posts)
          ListTile(
            leading: post.image == null
                ? const Icon(Icons.article_outlined)
                : ClipRRect(
                    borderRadius: BorderRadius.circular(4),
                    child: Image.memory(
                      post.image!,
                      width: 56,
                      height: 56,
                      fit: BoxFit.cover,
                    ),
                  ),
            title: Text(
              post.meta.title,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontWeight:
                    post.meta.unread ? FontWeight.bold : FontWeight.normal,
              ),
            ),
            subtitle: Text(
              [
                if (post.link.isNotEmpty) _host(post.link),
                '${post.score} point${post.score.abs() == 1 ? '' : 's'}',
                '${post.comments} comment${post.comments == 1 ? '' : 's'}',
                gxsDate(post.meta.published),
                _names.nameOf(post.meta.authorId),
              ].join(' · '),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            onTap: () => _openPost(post),
          ),
      ],
    );
  }
}

String _host(String link) {
  final uri = Uri.tryParse(link);
  return uri != null && uri.host.isNotEmpty ? uri.host : link;
}

class BoardPostScreen extends StatefulWidget {
  const BoardPostScreen({
    required this.board,
    required this.post,
    required this.boards,
    required this.names,
    required this.comments,
    super.key,
  });

  final Board board;
  final BoardPost post;
  final Boards boards;
  final GxsAuthorNames names;
  final List<BoardComment> comments;

  @override
  State<BoardPostScreen> createState() => _BoardPostScreenState();
}

class _BoardPostScreenState extends State<BoardPostScreen> {
  late List<BoardComment> _comments = widget.comments;
  late bool _voted = widget.post.haveVoted;
  late int _score = widget.post.score;
  final _input = TextEditingController();
  bool _sending = false;

  @override
  void initState() {
    super.initState();
    if (widget.post.meta.unread) {
      unawaited(
        widget.boards
            .setRead(widget.board.id, widget.post.meta.id)
            .catchError((Object _) {}),
      );
    }
  }

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  String? get _me =>
      Provider.of<Identities>(context, listen: false).currentIdentity?.mId;

  Future<void> _vote(BoardVote vote) async {
    final me = _me;
    if (me == null) return;
    final error =
        await widget.boards.vote(widget.board.id, widget.post.meta.id, me, vote);
    if (!mounted) return;
    if (error != null) {
      _say('The vote failed: $error');
      return;
    }
    setState(() {
      _voted = true;
      _score += vote == BoardVote.up ? 1 : -1;
    });
  }

  Future<void> _send() async {
    final me = _me;
    final text = _input.text.trim();
    if (me == null || text.isEmpty) return;
    setState(() => _sending = true);
    final error = await widget.boards
        .comment(widget.board.id, widget.post.meta.id, text, me);
    if (!mounted) return;
    if (error != null) {
      setState(() => _sending = false);
      _say('The comment was not sent: $error');
      return;
    }
    _input.clear();
    // The core stores it a moment later.
    await Future<void>.delayed(const Duration(seconds: 2));
    final content = await widget.boards.content(widget.board.id);
    await widget.names.load(content.comments.map((c) => c.meta.authorId));
    if (!mounted) return;
    setState(() {
      _comments = content.commentsOf(widget.post.meta.id);
      _sending = false;
    });
  }

  /// The comments in threads: each answer under the one it answers.
  List<(BoardComment, int)> _threads() {
    final children = <String, List<BoardComment>>{};
    final ids = _comments.map((c) => c.meta.id).toSet();
    final roots = <BoardComment>[];
    for (final c in _comments) {
      final parent = c.meta.parentId;
      if (parent == widget.post.meta.id || !ids.contains(parent)) {
        roots.add(c);
      } else {
        (children[parent] ??= []).add(c);
      }
    }
    final out = <(BoardComment, int)>[];
    void walk(BoardComment c, int depth) {
      out.add((c, depth));
      for (final child in children[c.meta.id] ?? const <BoardComment>[]) {
        walk(child, depth + 1);
      }
    }

    for (final root in roots) {
      walk(root, 0);
    }
    return out;
  }

  @override
  Widget build(BuildContext context) {
    final rs = context.rs;
    final post = widget.post;
    return Scaffold(
      appBar: AppBar(title: Text(widget.board.name)),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: ListView(
                padding: const EdgeInsets.all(RsScale.s4),
                children: [
                  Text(
                    post.meta.title,
                    style: TextStyle(fontSize: RsScale.tH3, color: rs.ink),
                  ),
                  const SizedBox(height: RsScale.s2),
                  Text(
                    '${widget.names.nameOf(post.meta.authorId)} · '
                    '${gxsDateTime(post.meta.published)}',
                    style: TextStyle(color: rs.inkBody),
                  ),
                  if (post.link.isNotEmpty) ...[
                    const SizedBox(height: RsScale.s3),
                    InkWell(
                      onTap: () => openMessageLink(context, post.link),
                      child: Text(
                        post.link,
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.primary,
                          decoration: TextDecoration.underline,
                        ),
                      ),
                    ),
                  ],
                  if (post.image != null) ...[
                    const SizedBox(height: RsScale.s3),
                    Image.memory(post.image!),
                  ],
                  if (post.notes.trim().isNotEmpty) ...[
                    const SizedBox(height: RsScale.s3),
                    GxsBody(post.notes),
                  ],
                  const SizedBox(height: RsScale.s3),
                  Row(
                    children: [
                      IconButton(
                        tooltip: 'Vote up',
                        icon: const Icon(Icons.thumb_up_alt_outlined),
                        onPressed:
                            _voted ? null : () => _vote(BoardVote.up),
                      ),
                      Text('$_score'),
                      IconButton(
                        tooltip: 'Vote down',
                        icon: const Icon(Icons.thumb_down_alt_outlined),
                        onPressed:
                            _voted ? null : () => _vote(BoardVote.down),
                      ),
                      if (_voted)
                        Text(
                          'You voted',
                          style: TextStyle(color: rs.inkBody),
                        ),
                    ],
                  ),
                  const Divider(),
                  Text(
                    '${_comments.length} '
                    'comment${_comments.length == 1 ? '' : 's'}',
                    style: TextStyle(fontSize: RsScale.tBody, color: rs.ink),
                  ),
                  for (final (comment, depth) in _threads())
                    Padding(
                      padding: EdgeInsets.only(
                        left: RsScale.s4 * (depth > 4 ? 4 : depth),
                        top: RsScale.s3,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '${widget.names.nameOf(comment.meta.authorId)} · '
                            '${gxsDate(comment.meta.published)}',
                            style: TextStyle(
                              color: rs.inkBody,
                              fontSize: RsScale.tMeta,
                            ),
                          ),
                          SelectableText(comment.text),
                        ],
                      ),
                    ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(RsScale.s2),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _input,
                      minLines: 1,
                      maxLines: 4,
                      decoration:
                          const InputDecoration(hintText: 'Add a comment'),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Send',
                    icon: _sending
                        ? const SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.send),
                    onPressed: _sending ? null : _send,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Opens the board a link names, and the post [postId] in it when given.
Future<void> openBoardLink(
  BuildContext context,
  String? boardId,
  String name,
  String? postId,
) async {
  if (boardId == null || boardId.trim().isEmpty) {
    _say('This link is incomplete: it names no board.');
    return;
  }
  await Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => BoardScreen(
        boardId: boardId.trim(),
        name: name,
        openPostId: postId,
      ),
    ),
  );
}
