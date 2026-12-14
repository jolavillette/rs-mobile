import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:provider/provider.dart';
import 'package:retroshare/apiUtils/gxs_changes.dart';
import 'package:retroshare/apiUtils/gxs_content.dart';
import 'package:retroshare/common/notifications.dart';
import 'package:retroshare/model/app_life_cycle_state.dart';
import 'package:retroshare/provider/auth.dart';
import 'package:retroshare_api_wrapper/retroshare.dart';
import 'package:shared_preferences/shared_preferences.dart';

// A notification for each new post of a forum or a channel the node follows.
//
// Off unless the user turns it on. On, the app asks the friends that serve
// the phone to go on waking it up for new posts while it is in background
// (rsMobileLink/setGxsPushInBackground): each new post then costs one wake-up
// of the phone. Off, a phone in background learns of the new posts when the
// app is opened again.

String _key(String locationId) => 'notify_posts_$locationId';

/// Whether the user wants a notification for the new posts on this node
/// (location).
Future<bool> notifyPostsOn(String locationId) async {
  final prefs = await SharedPreferences.getInstance();
  return prefs.getBool(_key(locationId)) ?? false;
}

Future<void> setNotifyPostsOn(String locationId, bool on) async {
  final prefs = await SharedPreferences.getInstance();
  await prefs.setBool(_key(locationId), on);
}

/// Sets the core as the user chose and follows the new posts. Called at each
/// login and when the setting changes. locationId is the node's own SSL id.
/// Errors are logged, never thrown: a core that has no such call keeps
/// waking the phone up on screen only.
Future<void> applyPostNotifications(AuthToken token, String locationId) async {
  final on = await notifyPostsOn(locationId);
  try {
    await rsApiCall(
      '/rsMobileLink/setGxsPushInBackground',
      authToken: token,
      params: {'on': on},
    );
    debugPrint('Post notifications: ${on ? 'on' : 'off'}');
  } catch (error) {
    debugPrint('Post notifications: cannot tell the core: $error');
  }
  PostNotifier.follow(token, on);
}

/// Shows a notification when a forum or a channel gets a new post.
class PostNotifier {
  PostNotifier._();

  static const _channel = 'retroshare_posts';

  static bool _on = false;
  static String? _login;
  static AuthToken? _token;
  static StreamSubscription<GxsChange>? _news;

  /// When a notification was last shown for each group.
  static final Map<String, DateTime> _last = {};

  /// The names of the groups, by kind then by id.
  static final Map<GxsContentKind, Map<String, String>> _names = {};

  /// Follows the news of the login of [token], once; [on] says whether the
  /// new posts give notifications. The news come from GxsChanges, which the
  /// pages use too: the core's events of a type go to one handler only, a
  /// second one would take them from the first.
  static void follow(AuthToken token, bool on) {
    _on = on;
    _token = token;
    final login = token.toString();
    if (!on || _login == login) return;
    _login = login;
    _names.clear();
    unawaited(_news?.cancel());
    _news = GxsChanges.of(token).listen((change) {
      final postId = change.newPostId;
      if (postId != null && change.groupId.isNotEmpty) {
        unawaited(_newPost(change.kind, change.groupId, postId));
      }
    });
  }

  static Future<void> _newPost(
    GxsContentKind kind,
    String groupId,
    String postId,
  ) async {
    final token = _token;
    if (!_on || token == null || token.toString() != _login) return;

    // On screen, the group whose page is open shows its new posts itself,
    // and a post written here comes back as a new one. In the background
    // that page shows nothing: the post is notified.
    if (actualApplState == AppLifecycleState.resumed &&
        GxsChangeWatch.openGroups.contains(groupId)) {
      return;
    }

    // A group that gets several posts in a row: one notification a minute.
    final now = DateTime.now();
    final last = _last[groupId];
    if (last != null && now.difference(last) < const Duration(minutes: 1)) {
      return;
    }
    _last[groupId] = now;

    final name = await _name(kind, groupId, token);
    final title = await _postTitle(kind, groupId, postId, token);
    debugPrint(
      'Post notifications: ${kind.noun} $groupId "$name", '
      'post $postId "$title"',
    );
    await _show(kind, groupId, postId, name, title);
  }

  /// The name of the group: asked for this group alone, then looked up in
  /// the list of all the groups when the core does not answer that.
  static Future<String> _name(
    GxsContentKind kind,
    String groupId,
    AuthToken token,
  ) async {
    final names = _names.putIfAbsent(kind, () => {});
    final content = GxsContent(kind, token);
    if ((names[groupId] ?? '').isEmpty) {
      try {
        final info = await content.groupInfo(groupId);
        if (info != null) names[groupId] = info.group.name;
      } catch (e) {
        debugPrint('Post notifications: cannot read the ${kind.noun}: $e');
      }
    }
    if ((names[groupId] ?? '').isEmpty) {
      try {
        for (final group in await content.groups()) {
          names[group.id] = group.name;
        }
      } catch (e) {
        debugPrint('Post notifications: cannot read the ${kind.noun}s: $e');
      }
    }
    return names[groupId] ?? '';
  }

  /// The title of the post, empty when the core does not give it.
  static Future<String> _postTitle(
    GxsContentKind kind,
    String groupId,
    String postId,
    AuthToken token,
  ) async {
    if (postId.isEmpty) return '';
    try {
      for (final post in await GxsContent(kind, token).postMetas(groupId)) {
        if (post.id == postId || post.origId == postId) return post.title;
      }
    } catch (e) {
      debugPrint('Post notifications: cannot read the posts: $e');
    }
    return '';
  }

  static Future<void> _show(
    GxsContentKind kind,
    String groupId,
    String postId,
    String name,
    String postTitle,
  ) async {
    if (kIsWeb || (!Platform.isAndroid && !Platform.isIOS)) return;
    try {
      await flutterLocalNotificationsPlugin.show(
        id: groupId.hashCode & 0x7fffffff,
        // "Forum: <name>" or "Channel: <name>", the post's title below.
        title: '${kind.noun[0].toUpperCase()}${kind.noun.substring(1)}: '
            '${name.isEmpty ? 'new post' : name}',
        body: postTitle.isEmpty ? 'New post' : postTitle,
        notificationDetails: const NotificationDetails(
          android: AndroidNotificationDetails(
            _channel,
            'Forum and channel posts',
            channelDescription:
                'New posts in the forums and channels you follow',
            importance: Importance.defaultImportance,
            priority: Priority.defaultPriority,
            color: Color.fromARGB(255, 35, 144, 191),
          ),
        ),
        // A tap opens the post (see openNotificationTarget).
        payload: '${kind.noun}:$groupId:$postId',
      );
    } catch (e) {
      debugPrint('Post notifications: cannot show one: $e');
    }
  }
}

/// The switch of the post notifications, for Preferences, Forums and channels.
class PostNotificationsCard extends StatefulWidget {
  const PostNotificationsCard({super.key});

  @override
  State<PostNotificationsCard> createState() => _PostNotificationsCardState();
}

class _PostNotificationsCardState extends State<PostNotificationsCard> {
  bool? _on;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  String? get _locationId =>
      Provider.of<AccountCredentials>(context, listen: false)
          .loggedinAccount
          ?.locationId;

  Future<void> _load() async {
    final locationId = _locationId;
    if (locationId == null) return;
    final on = await notifyPostsOn(locationId);
    if (mounted) setState(() => _on = on);
  }

  Future<void> _set(bool on) async {
    final token =
        Provider.of<AccountCredentials>(context, listen: false).authtoken;
    final locationId = _locationId;
    if (token == null || locationId == null) return;
    setState(() => _busy = true);
    await setNotifyPostsOn(locationId, on);
    await applyPostNotifications(token, locationId);
    if (!mounted) return;
    setState(() {
      _on = on;
      _busy = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(
          color: theme.colorScheme.outlineVariant.withAlpha(128),
        ),
      ),
      color: theme.colorScheme.surfaceContainerHighest.withAlpha(50),
      child: SwitchListTile(
        title: const Text(
          'Notify new posts',
          style: TextStyle(fontWeight: FontWeight.w600),
        ),
        subtitle: const Text(
          'A notification for each new post of the forums and channels you '
          'follow, also while the app is in the background: the friend that '
          'serves this phone then wakes it up for each of them. Needs Forums '
          'or Channels on, in the services of the node.',
        ),
        value: _on ?? false,
        activeThumbColor: theme.colorScheme.primary,
        onChanged: _busy || _on == null ? null : _set,
        secondary: _busy
            ? const SizedBox(
                width: 24,
                height: 24,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: Colors.teal.withAlpha(30),
                  shape: BoxShape.circle,
                ),
                child: const Icon(
                  Icons.notifications_active_outlined,
                  color: Colors.teal,
                ),
              ),
      ),
    );
  }
}
