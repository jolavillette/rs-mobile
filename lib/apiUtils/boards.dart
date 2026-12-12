import 'dart:convert';
import 'dart:typed_data';

import 'package:retroshare/apiUtils/gxs_content.dart';
import 'package:retroshare/apiUtils/mobile_services.dart';
import 'package:retroshare/apiUtils/service_ids.dart';
import 'package:retroshare_api_wrapper/retroshare.dart';

// Boards as the app reads them (rsPosted in libretroshare): a board, its
// posts (a title, a link, an image, notes, votes) and their comments.

int _int(Object? value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value) ?? 0;
  if (value is Map) {
    final text = value['xstr64'];
    if (text is String) return int.tryParse(text) ?? 0;
    return _int(value['xint64']);
  }
  return 0;
}

double _double(Object? value) =>
    value is num ? value.toDouble() : double.tryParse('$value') ?? 0;

String _str(Object? value) => value is String ? value : '';

Uint8List? _image(Object? image) {
  if (image is! Map) return null;
  final data = image['mData'];
  final text = data is Map ? data['base64'] : null;
  if (text is! String || text.isEmpty) return null;
  try {
    return base64.decode(text);
  } on FormatException {
    return null;
  }
}

List<Map<String, dynamic>> _maps(Object? value) => value is List
    ? value.whereType<Map<String, dynamic>>().toList()
    : const <Map<String, dynamic>>[];

class Board {
  Board.fromJson(Map<String, dynamic> json)
      : id = _str((json['mMeta'] as Map?)?['mGroupId']),
        name = _str((json['mMeta'] as Map?)?['mGroupName']),
        description = _str(json['mDescription']),
        image = _image(json['mGroupImage']),
        subscribeFlags = _int((json['mMeta'] as Map?)?['mSubscribeFlags']);

  final String id;
  final String name;
  final String description;
  final Uint8List? image;
  final int subscribeFlags;

  // GXS_SERV_GROUP_SUBSCRIBE_ADMIN | _PUBLISH | _SUBSCRIBED
  bool get subscribed => subscribeFlags & 0x07 != 0;
}

class BoardPost {
  BoardPost.fromJson(Map<String, dynamic> json)
      : meta = GxsPostMeta.fromJson(
          Map<String, dynamic>.from(json['mMeta'] as Map? ?? const {}),
        ),
        link = _str(json['mLink']).trim(),
        notes = _str(json['mNotes']),
        haveVoted = json['mHaveVoted'] == true,
        upVotes = _int(json['mUpVotes']),
        downVotes = _int(json['mDownVotes']),
        comments = _int(json['mComments']),
        hotScore = _double(json['mHotScore']),
        topScore = _double(json['mTopScore']),
        newScore = _double(json['mNewScore']),
        image = _image(json['mImage']);

  final GxsPostMeta meta;
  final String link;
  final String notes;
  final bool haveVoted;
  final int upVotes;
  final int downVotes;
  final int comments;
  final double hotScore;
  final double topScore;
  final double newScore;
  final Uint8List? image;

  int get score => upVotes - downVotes;
}

class BoardComment {
  BoardComment.fromJson(Map<String, dynamic> json)
      : meta = GxsPostMeta.fromJson(
          Map<String, dynamic>.from(json['mMeta'] as Map? ?? const {}),
        ),
        text = _str(json['mComment']),
        upVotes = _int(json['mUpVotes']),
        downVotes = _int(json['mDownVotes']);

  final GxsPostMeta meta;
  final String text;
  final int upVotes;
  final int downVotes;
}

/// A board's posts and all their comments.
class BoardContent {
  BoardContent(this.posts, this.comments);

  final List<BoardPost> posts;
  final List<BoardComment> comments;

  /// The comments of [postId], oldest first.
  List<BoardComment> commentsOf(String postId) => comments
      .where((c) => c.meta.threadId == postId)
      .toList()
    ..sort((a, b) => a.meta.published.compareTo(b.meta.published));
}

enum BoardVote { down, up }

class Boards {
  Boards(this.token);

  final AuthToken token;

  static final _service = rsFullServiceId(RsServiceTypes.boards);

  Future<Map<String, dynamic>> _call(
    String method, [
    Map<String, dynamic>? params,
  ]) async =>
      Map<String, dynamic>.from(
        await rsApiCall('/rsPosted/$method', authToken: token, params: params)
            as Map,
      );

  Future<bool> serviceOn() async => isServiceOn(
        await RsServiceControl.getServicePermissions(_service, token),
      );

  /// Turns the service on, and remembers it for the node [locationId], or
  /// the next login turns it off again.
  Future<bool> turnOn(String locationId) async {
    if (!await RsServiceControl.setServiceEnabled(_service, true, token)) {
      return false;
    }
    await setOptedIn(locationId, RsServiceTypes.boards, true);
    return true;
  }

  /// The board [boardId], or null when this phone does not have it.
  Future<Board?> board(String boardId) async {
    final response = await _call('getBoardsInfo', {
      'boardsIds': [boardId],
    });
    final boards = _maps(response['boardsInfo']);
    return boards.isEmpty ? null : Board.fromJson(boards.first);
  }

  Future<BoardContent> content(String boardId) async {
    final response = await _call('getBoardAllContent', {'boardId': boardId});
    final posts = _maps(response['posts']).map(BoardPost.fromJson).toList();
    // Of the versions of an edited post, the latest only.
    final latest = <String, BoardPost>{};
    for (final post in posts) {
      final key = post.meta.versionOf;
      final seen = latest[key];
      if (seen == null || post.meta.published > seen.meta.published) {
        latest[key] = post;
      }
    }
    return BoardContent(
      latest.values.toList(),
      _maps(response['comments']).map(BoardComment.fromJson).toList(),
    );
  }

  Future<bool> subscribe(String boardId, bool subscribe) async =>
      (await _call('subscribeToBoard', {
        'boardId': boardId,
        'subscribe': subscribe,
      }))['retval'] ==
      true;

  /// Votes for a post as [authorId]. The error message of the core, or null.
  Future<String?> vote(
    String boardId,
    String postId,
    String authorId,
    BoardVote vote,
  ) async {
    final response = await _call('voteForPost', {
      'postGrpId': boardId,
      'postMsgId': postId,
      'authorId': authorId,
      'vote': vote == BoardVote.up ? 2 : 1,
    });
    if (response['retval'] == true) return null;
    final error = _str(response['errorMessage']).trim();
    return error.isEmpty ? 'the core refused' : error;
  }

  /// Comments a post as [authorId]. The error message of the core, or null.
  Future<String?> comment(
    String boardId,
    String postId,
    String text,
    String authorId,
  ) async {
    final response = await _call('createCommentV2', {
      'boardId': boardId,
      'postId': postId,
      'comment': text,
      'authorId': authorId,
    });
    if (response['retval'] == true) return null;
    final error = _str(response['errorMessage']).trim();
    return error.isEmpty ? 'the core refused' : error;
  }

  Future<void> setRead(String boardId, String postId) => _call(
        'setPostReadStatus',
        {
          'msgId': {'first': boardId, 'second': postId},
          'read': true,
        },
      );

  /// Asks the friends online to send all their boards again
  /// (resetSynchronization): it costs data, on a request of the user only.
  Future<bool> askFriendsAgain() async {
    try {
      final retval = (await _call('resetSynchronization'))['retval'];
      return retval is! Map || (retval['errorNumber'] ?? 0) == 0;
    } catch (_) {
      return false;
    }
  }
}
