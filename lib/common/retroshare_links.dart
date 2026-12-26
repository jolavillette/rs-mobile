import 'dart:async';
import 'dart:convert';

import 'package:collection/collection.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:fluttertoast/fluttertoast.dart';
import 'package:provider/provider.dart';
import 'package:retroshare/apiUtils/gxs_content.dart';
import 'package:retroshare/apiUtils/gxs_sync.dart';
import 'package:retroshare/common/collection_link.dart';
import 'package:retroshare/common/rs_link.dart';
import 'package:retroshare/provider/auth.dart';
import 'package:retroshare/provider/friend_location.dart';
import 'package:retroshare/provider/identity.dart';
import 'package:retroshare/provider/room.dart';
import 'package:retroshare/provider/subscribed.dart';
import 'package:retroshare/ui/board_screen.dart';
import 'package:retroshare/ui/circle_link_screen.dart';
import 'package:retroshare/ui/gxs/channel_post_screen.dart';
import 'package:retroshare/ui/gxs/forum_view.dart';
import 'package:retroshare/ui/home/add_friend_dialog.dart';
import 'package:retroshare/ui/room/messages_tab.dart';
import 'package:retroshare_api_wrapper/retroshare.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

// Links in messages: web addresses and RetroShare links, made clickable and
// opened in the browser or in the app; and the RetroShare links the app
// makes of its forums, channels, posts, rooms and identities, in the format
// of the desktop (RetroShareLink.cpp).

/// A web address or a RetroShare link written as plain text in a message:
/// from http://, https://, www. or retroshare:// to the next space or tag.
final _webAddress =
    RegExp(r'(https?://|www\.|retroshare://)[^\s<>"]+', caseSensitive: false);

/// Makes links of the web addresses and RetroShare links written as plain
/// text in the HTML of a message, outside the links it already has.
String linkifyHtml(String html) {
  final out = StringBuffer();
  var inLink = 0;
  for (final part in RegExp('(<[^>]*>)|([^<]+)').allMatches(html)) {
    final tag = part.group(1);
    if (tag != null) {
      final lower = tag.toLowerCase();
      if (RegExp(r'^<a[\s>]').hasMatch(lower)) inLink++;
      if (lower.startsWith('</a') && inLink > 0) inLink--;
      out.write(tag);
      continue;
    }
    final text = part.group(2)!;
    if (inLink > 0) {
      out.write(text);
      continue;
    }
    out.write(text.replaceAllMapped(_webAddress, (match) {
      var address = match.group(0)!;
      var after = '';
      // A space written as an entity, or the punctuation that ends a
      // sentence, is not part of the address.
      final space = address.indexOf('&nbsp;');
      if (space >= 0) {
        after = address.substring(space);
        address = address.substring(0, space);
      }
      while (address.isNotEmpty &&
          '.,;:!?)'.contains(address[address.length - 1])) {
        after = address[address.length - 1] + after;
        address = address.substring(0, address.length - 1);
      }
      if (address.isEmpty) return match.group(0)!;
      final href =
          address.toLowerCase().startsWith('www.') ? 'https://$address' : address;
      return '<a href="$href">$address</a>$after';
    }),);
  }
  return out.toString();
}

/// What a tap on a link of a message does: a RetroShare ID adds a friend, a
/// web address opens in the browser, a RetroShare link opens its page in the
/// app. A kind of RetroShare link the app has no page for says so.
void openMessageLink(BuildContext context, String link) {
  // A link copied from a text that was escaped twice keeps "&amp;" between
  // its parameters, which then go unread.
  final url = link.trim().replaceAll('&amp;', '&');
  final lower = url.toLowerCase();
  if (isFriendLink(url)) {
    unawaited(addFriendFromLink(context, url));
  } else if (lower.startsWith('http://') || lower.startsWith('https://')) {
    unawaited(openWebLink(context, url));
  } else if (lower.startsWith('retroshare://')) {
    unawaited(_openRetroShareLink(context, url));
  } else {
    unawaited(_cannotOpen(context, url, 'The app does not know this link.'));
  }
}

/// Says that [link] does not open, and why. A dialog: a tap on a link is
/// always answered, and a toast is gone before it is read.
Future<void> _cannotOpen(BuildContext context, String link, String why) {
  final name = RsLink.parse(link)?.name ?? '';
  final shown = name.isEmpty ? link : name;
  return showDialog<void>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: const Text('This link cannot be opened'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            shown,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 12),
          Text(why),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialogContext),
          child: const Text('OK'),
        ),
      ],
    ),
  );
}

void _say(String message) => unawaited(Fluttertoast.showToast(msg: message));

/// The kinds of RetroShare links of the desktop (RetroShareLink.cpp) that
/// open here: forum, channel, identity, chat room, person, collection,
/// message, circle and posted (boards); file and extra are drawn as
/// attachments, certificate adds a friend. The other kinds say why they do not open (RsLink.notInApp).
Future<void> _openRetroShareLink(BuildContext context, String url) async {
  final link = RsLink.parse(url);
  final notInApp =
      link == null ? 'The app cannot read this link.' : link.notInApp;
  if (link == null || notInApp != null) {
    return _cannotOpen(context, url, notInApp!);
  }
  if (_token(context) == null) {
    return _cannotOpen(context, url, 'Log in first, then open it again.');
  }
  switch (link.kind) {
    case 'forum':
      return _openGxsGroup(
        context,
        GxsContentKind.forums,
        link['id'],
        link['msgid'],
      );
    case 'channel':
      return _openGxsGroup(
        context,
        GxsContentKind.channels,
        link['id'],
        link['msgid'],
      );
    case 'identity':
      return openIdentityProfile(
        context,
        link['gxsid'],
        groupData: link['groupdata'],
      );
    case 'chat_room':
      return _openRoom(context, url, link['id'], link['name']);
    case 'person':
      return _openPerson(context, link['hash'], link['name']);
    case 'collection':
      final token = _token(context);
      if (token == null) return;
      return openCollectionLink(context, token, link.url, link.name);
    case 'message':
      return _openMessageLink(context, link['id'], link['subject']);
    case 'posted':
      return openBoardLink(context, link['id'], link.name, link['msgid']);
    case 'circle':
      final id = (link['id'] ?? '').trim();
      if (id.isEmpty) {
        _say('This link is incomplete: it names no circle.');
        return;
      }
      unawaited(
        Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => CircleLinkScreen(circleId: id, name: link.name),
          ),
        ),
      );
      return;
  }
  return _cannotOpen(context, url, 'The app cannot open this kind of link.');
}

/// Asks the friends online for news of [kind], then looks again every 2 s,
/// up to 30 s, until [look] finds what a link names.
Future<T?> _askFriendsAndWait<T>(
  AuthToken token,
  GxsContentKind kind,
  Future<T?> Function() look,
) async {
  _say('Asking your friends for it...');
  await requestGxsSync(token, [kind]);
  for (var i = 0; i < 15; i++) {
    await Future<void>.delayed(const Duration(seconds: 2));
    final found = await look();
    if (found != null) return found;
  }
  return null;
}

AuthToken? _token(BuildContext context) =>
    Provider.of<AccountCredentials>(context, listen: false).authtoken;

/// Opens a forum or a channel, or the post [postId] names: a forum post over
/// its forum page, a channel post on its own page.
Future<void> _openGxsGroup(
  BuildContext context,
  GxsContentKind kind,
  String? groupId,
  String? postId,
) async {
  final token = _token(context);
  if (token == null) return;
  if (groupId == null || groupId.isEmpty) {
    _say('This link is incomplete: it names no ${kind.noun}.');
    return;
  }
  final content = GxsContent(kind, token);
  try {
    var info = await content.groupInfo(groupId);
    if (!context.mounted) return;
    if (info == null) {
      if (!await content.serviceOn()) {
        _say(
          '${kind.title} are off on this phone: turn them on in '
          'Permissions to open this link.',
        );
        return;
      }
      // Not on the phone yet: a friend online that has it sends it.
      info = await _askFriendsAndWait(
        token,
        kind,
        () => content.groupInfo(groupId),
      );
      if (!context.mounted) return;
      if (info == null) {
        _say('None of your friends online has this ${kind.noun}.');
        return;
      }
    }
    final group = info.group;
    if (postId != null && postId.isNotEmpty) {
      // The core answers an error for a post it does not have.
      Future<List<GxsPost>> look() async {
        try {
          return await content.posts(groupId, [postId]);
        } catch (_) {
          return const <GxsPost>[];
        }
      }

      var posts = await look();
      if (posts.isEmpty) {
        // A post newer than what the phone has: the friends send it.
        posts = await _askFriendsAndWait(token, kind, () async {
              final found = await look();
              return found.isEmpty ? null : found;
            }) ??
            const <GxsPost>[];
      }
      if (!context.mounted) return;
      if (kind == GxsContentKind.forums) {
        if (posts.isEmpty) {
          _say('This post is not on this phone yet: the forum opens.');
        }
        unawaited(
          Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) =>
                  ForumViewScreen(group: group, openPostId: postId),
            ),
          ),
        );
        return;
      }
      if (posts.isNotEmpty) {
        unawaited(
          Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) =>
                  ChannelPostScreen(groupId: groupId, post: posts.first),
            ),
          ),
        );
        return;
      }
      _say('This post is not on this phone yet: the channel opens.');
    }
    unawaited(
      Navigator.of(context).pushNamed(
        kind == GxsContentKind.forums ? '/forum' : '/channel',
        arguments: group,
      ),
    );
  } catch (e) {
    _say('Cannot open this ${kind.noun}: $e');
  }
}

/// Opens the page of the identity [gxsId], where its link can be copied.
/// Opens the profile of the identity [gxsId]. An identity this phone does
/// not know yet is added from the [groupData] of its link, as the desktop
/// does: the link of an identity carries the identity itself.
Future<void> openIdentityProfile(
  BuildContext context,
  String? gxsId, {
  String? groupData,
}) async {
  final token = _token(context);
  if (token == null) return;
  if (gxsId == null || gxsId.isEmpty) {
    _say('This link is incomplete: it names no identity.');
    return;
  }
  try {
    var details = await getIdDetails(gxsId, token);
    if (!details.item1 && groupData != null && groupData.isNotEmpty) {
      if (!await _importIdentity(token, groupData)) return;
      // The core checks the identity before it lists it: 5 s on the clock,
      // getIdDetails itself waits up to 2 s for it.
      final end = DateTime.now().add(const Duration(seconds: 5));
      while (!details.item1 && DateTime.now().isBefore(end)) {
        await Future<void>.delayed(const Duration(milliseconds: 500));
        details = await getIdDetails(gxsId, token);
      }
      if (!details.item1) {
        _say('Identity added to People: it shows there once checked.');
        return;
      }
      _say('Identity added to People');
    } else if (!details.item1) {
      // A link without the identity: the friends online that have it send
      // it.
      final found = await _askFriendsForIdentity(token, gxsId);
      if (found != null) details = (item1: true, item2: found);
    }
    if (!context.mounted) return;
    if (!details.item1) {
      _say('None of your friends online has this identity.');
      return;
    }
    unawaited(
      Navigator.of(context)
          .pushNamed('/profile', arguments: {'id': details.item2}),
    );
  } catch (e) {
    _say('Cannot open this identity: $e');
  }
}

/// Asks the friends online for the identity [gxsId] this phone does not know
/// (rsIdentity/requestIdentity), then looks for it every 2 s for 30 s. Null
/// when none of them sent it.
Future<Identity?> _askFriendsForIdentity(AuthToken token, String gxsId) async {
  _say('Asking your friends for it...');
  try {
    await rsApiCall(
      '/rsIdentity/requestIdentity',
      authToken: token,
      params: {'id': gxsId},
    );
  } catch (e) {
    debugPrint('requestIdentity $gxsId: $e');
  }
  // getIdDetails itself waits up to 2 s for an identity the core does not
  // know: the 30 s are counted on the clock, not in rounds.
  final end = DateTime.now().add(const Duration(seconds: 30));
  while (DateTime.now().isBefore(end)) {
    await Future<void>.delayed(const Duration(seconds: 2));
    final details = await getIdDetails(gxsId, token);
    if (details.item1) return details.item2;
  }
  return null;
}

/// A message link (retroshare://message?id=&subject=) asks to write a
/// message to a friend's node or to an identity. The app has no mailbox:
/// after a warning, it opens the chat with that node, or a private chat with
/// that identity, the subject already in the message box.
Future<void> _openMessageLink(
  BuildContext context,
  String? id,
  String? subject,
) async {
  final token = _token(context);
  if (token == null) return;
  final to = (id ?? '').trim().toLowerCase();
  if (to.isEmpty) {
    _say('This link is incomplete: it names no one to write to.');
    return;
  }
  final topic = (subject ?? '').trim();
  final identities = Provider.of<Identities>(context, listen: false);
  final roomChat = Provider.of<RoomChatLobby>(context, listen: false);
  final location = Provider.of<FriendLocations>(context, listen: false)
      .friendlist
      .firstWhereOrNull((l) => l.rsPeerId.toLowerCase() == to);

  if (location != null) {
    final name = location.locationName.isEmpty
        ? location.accountName
        : '${location.accountName} (${location.locationName})';
    if (!await _confirmChatForMessage(context, name, topic, node: true)) {
      return;
    }
    if (topic.isNotEmpty) MessagesTabState.offerDraft(location.rsPeerId, topic);
    if (!context.mounted) return;
    unawaited(
      Navigator.of(context)
          .pushNamed('/peer_chat', arguments: {'location': location}),
    );
    return;
  }

  if (identities.ownIdentity.any((i) => i.mId.toLowerCase() == to)) {
    _say('This link is for one of your own identities.');
    return;
  }
  final current = identities.currentIdentity;
  if (current == null) {
    _say('You need an identity to write to someone: create one in People.');
    return;
  }
  try {
    final details = await getIdDetails(to, token);
    final identity = details.item1
        ? details.item2
        : await _askFriendsForIdentity(token, to);
    if (!context.mounted) return;
    if (identity == null) {
      _say('This link names none of your friends, and no identity your '
          'friends online know.');
      return;
    }
    final name = (identity.name ?? '').isEmpty ? to : identity.name!;
    if (!await _confirmChatForMessage(context, name, topic, node: false)) {
      return;
    }
    final chat = await roomChat.getChat(current, identity);
    final chatId = chat?.chatId;
    if (chat == null || chatId == null || !context.mounted) return;
    if (topic.isNotEmpty) MessagesTabState.offerDraft(chatId, topic);
    unawaited(
      Navigator.of(context).pushNamed(
        '/room',
        arguments: {'isRoom': false, 'chatData': chat},
      ),
    );
  } catch (e) {
    _say('Could not start a private chat: $e');
  }
}

/// The warning before a message link opens a chat: the app has no mailbox.
Future<bool> _confirmChatForMessage(
  BuildContext context,
  String name,
  String subject, {
  required bool node,
}) async {
  if (!context.mounted) return false;
  final open = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      icon: const Icon(Icons.warning_amber_rounded),
      title: const Text('Message link'),
      content: Text(
        'This link asks to write a message to $name. The app has no '
        'mailbox: it opens ${node ? 'your chat with this friend' : 'a private chat with this identity'} '
        'instead.${subject.isEmpty ? '' : '\n\nThe subject, "$subject", '
            'is put in the message box.'}',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialogContext, false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(dialogContext, true),
          child: const Text('Open the chat'),
        ),
      ],
    ),
  );
  return open == true;
}

/// Adds the identity whose GXS data an identity link carries.
Future<bool> _importIdentity(AuthToken token, String groupData) async {
  // Radix64 has no space: a "+" read from a link as a space goes back.
  final radix = groupData.trim().replaceAll(' ', '+');
  try {
    final answer = await rsApiCall(
      '/rsIdentity/importIdentityLink',
      authToken: token,
      params: {'link': radix},
    );
    if (answer['retval'] == true) return true;
    final error = '${answer['errMsg'] ?? ''}'.trim();
    _say(
      'The identity was not added: '
      '${error.isEmpty ? 'the link is probably damaged' : error}.',
    );
  } catch (e) {
    _say(
      '$e'.contains('404')
          ? 'This version of the core cannot add an identity from a link.'
          : 'The identity was not added: $e',
    );
  }
  return false;
}

/// The lobby id of a chat room link ("L" and 16 hexadecimal digits, as the
/// core writes a ChatId) as the decimal string the app keys rooms by.
String? _lobbyIdFromLink(String? id) {
  if (id == null) return null;
  var hex = id.trim();
  if (hex.startsWith('L') || hex.startsWith('l')) hex = hex.substring(1);
  return BigInt.tryParse(hex, radix: 16)?.toString();
}

Future<void> _openRoom(
  BuildContext context,
  String url,
  String? id,
  String? name,
) async {
  final lobbyId = _lobbyIdFromLink(id);
  final current =
      Provider.of<Identities>(context, listen: false).currentIdentity;
  final chatLobby = Provider.of<ChatLobby>(context, listen: false);
  final roomChat = Provider.of<RoomChatLobby>(context, listen: false);
  if (current == null) {
    return _cannotOpen(
      context,
      url,
      'You need an identity to enter a chat room: create one in People.',
    );
  }
  if (lobbyId == null) {
    return _cannotOpen(context, url, 'It is incomplete: it names no room.');
  }

  Object? room =
      chatLobby.subscribedlist.firstWhereOrNull((c) => c.chatId == lobbyId);
  // The friends tell which rooms they are in from time to time: a few more
  // looks for a room just made.
  for (var i = 0; room == null && i < 4; i++) {
    if (i == 1) _say('Looking for the room...');
    if (i > 0) await Future<void>.delayed(const Duration(seconds: 3));
    await chatLobby.fetchAndUpdateUnsubscribed(followUp: false);
    room = chatLobby.unSubscribedlist
        .firstWhereOrNull((r) => r.lobbyId?.xstr64 == lobbyId);
  }
  if (!context.mounted) return;
  if (room == null) {
    return _cannotOpen(
      context,
      url,
      'This room is not visible from this phone: a room can be joined only '
      'when one of your friends online is in it.',
    );
  }
  try {
    final chat = await roomChat.getChat(current, room);
    if (!context.mounted) return;
    if (chat == null) {
      return await _cannotOpen(
        context,
        url,
        'The room could not be joined.',
      );
    }
    if (room is! Chat) chatLobby.recordJoinedChat(chat);
    unawaited(
      Navigator.of(context).pushNamed(
        '/room',
        arguments: {'isRoom': true, 'chatData': chat},
      ),
    );
  } catch (e) {
    _say('Cannot join this room: $e');
  }
}

void _openPerson(BuildContext context, String? pgpId, String? name) {
  if (pgpId == null || pgpId.isEmpty) {
    _say('This link is incomplete: it names no person.');
    return;
  }
  final friend = Provider.of<FriendLocations>(context, listen: false)
      .friendlist
      .firstWhereOrNull((l) => l.rsGpgId.toLowerCase() == pgpId.toLowerCase());
  if (friend == null) {
    _say('${name ?? 'This person'} is not your friend: add their RhizoLink '
        'ID to see them.');
    return;
  }
  unawaited(
    Navigator.of(context)
        .pushNamed('/friend_profile', arguments: {'gpgId': friend.rsGpgId}),
  );
}

/// Opens [url] in the phone's browser once the user agreed, as the desktop
/// asks: the text of a link can hide where it leads, and the site sees the
/// phone's address.
Future<void> openWebLink(BuildContext context, String url) async {
  final open = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: const Text('Open this link?'),
      content: Text(url),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(dialogContext).pop(false),
          child: const Text('Cancel'),
        ),
        TextButton(
          onPressed: () => Navigator.of(dialogContext).pop(true),
          child: const Text('Open'),
        ),
      ],
    ),
  );
  if (open != true) return;
  final uri = Uri.tryParse(url);
  var opened = false;
  if (uri != null) {
    try {
      opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (e) {
      debugPrint('Cannot open $url: $e');
    }
  }
  if (!opened) {
    unawaited(Fluttertoast.showToast(msg: 'No app can open this link'));
  }
}

/// [value] percent-encoded as the desktop does (QUrl::toPercentEncoding):
/// every byte of its UTF-8 but letters, digits and -._~
String _encode(String value) {
  final out = StringBuffer();
  for (final byte in utf8.encode(value)) {
    final unreserved = (byte >= 0x30 && byte <= 0x39) ||
        (byte >= 0x41 && byte <= 0x5a) ||
        (byte >= 0x61 && byte <= 0x7a) ||
        byte == 0x2d ||
        byte == 0x2e ||
        byte == 0x5f ||
        byte == 0x7e;
    if (unreserved) {
      out.writeCharCode(byte);
    } else {
      out.write('%${byte.toRadixString(16).toUpperCase().padLeft(2, '0')}');
    }
  }
  return out.toString();
}

/// The link of a forum or a channel, or of one of its posts.
String gxsLink(
  GxsContentKind kind,
  String name,
  String groupId, [
  String? postId,
]) {
  final host = kind == GxsContentKind.forums ? 'forum' : 'channel';
  final post = postId == null || postId.isEmpty ? '' : '&msgid=$postId';
  final fallback = kind == GxsContentKind.forums ? 'Forum' : 'Channel';
  return 'retroshare://$host?name=${_encode(_nameOr(name, fallback))}'
      '&id=$groupId$post';
}

/// The desktop refuses a forum, channel or room link without a name.
String _nameOr(String name, String fallback) =>
    name.trim().isEmpty ? fallback : name;

/// The link of a chat room: its lobby id as the core writes a ChatId, "L"
/// and 16 hexadecimal digits.
String chatRoomLink(String name, String lobbyId) {
  final hex = (BigInt.tryParse(lobbyId) ?? BigInt.zero)
      .toRadixString(16)
      .toUpperCase()
      .padLeft(16, '0');
  return 'retroshare://chat_room?name=${_encode(_nameOr(name, 'Room'))}'
      '&id=L$hex';
}

/// The link of an identity, with its data so that the receiver can use it
/// before it reaches them through their friends. Null when the core cannot
/// export it.
Future<String?> identityLink(
  AuthToken token,
  String gxsId,
  String name,
) async {
  final answer = await rsApiCall(
    '/rsIdentity/exportIdentityLink',
    authToken: token,
    params: {'id': gxsId, 'includeGxsData': true, 'baseUrl': ''},
  );
  final radix = answer['link'];
  if (answer['retval'] != true || radix is! String || radix.isEmpty) {
    return null;
  }
  return 'retroshare://identity?gxsid=$gxsId&name=${_encode(name)}'
      '&groupdata=${_encode(radix)}';
}

/// The titles of the links the app copied with one, by link.
final Map<String, String> _copiedTitles = {};

enum _LinkAction { open, copy, share }

/// The menu of a RetroShare link (identity, forum, channel, post, room...)
/// on a long press: Open, Copy, Share. A tap opens it (openMessageLink).
Future<void> showRetroShareLinkMenu(BuildContext context, String link) async {
  final parsed = RsLink.parse(link);
  final url = parsed?.url ?? link.trim();
  final kind = parsed?.kind ?? '';
  final name = parsed?.name ?? '';
  final notInApp = parsed?.notInApp;
  final action = await showModalBottomSheet<_LinkAction>(
    context: context,
    builder: (sheetContext) {
      Widget item(_LinkAction value, IconData icon, String text) => ListTile(
            leading: Icon(icon),
            title: Text(text),
            onTap: () => Navigator.pop(sheetContext, value),
          );
      return SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              title: Text(
                name.isEmpty ? url : name,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontWeight: FontWeight.bold),
              ),
              subtitle: kind.isEmpty ? null : Text('RetroShare link: $kind'),
            ),
            ListTile(
              leading: const Icon(Icons.open_in_new),
              title: const Text('Open'),
              subtitle: notInApp == null ? null : Text(notInApp),
              enabled: notInApp == null,
              onTap: () => Navigator.pop(sheetContext, _LinkAction.open),
            ),
            item(_LinkAction.copy, Icons.link, 'Copy'),
            item(_LinkAction.share, Icons.share, 'Share'),
          ],
        ),
      );
    },
  );
  if (action == null || !context.mounted) return;
  switch (action) {
    case _LinkAction.open:
      openMessageLink(context, url);
    case _LinkAction.copy:
      await copyRetroShareLink(url, title: name.isEmpty ? null : name);
    case _LinkAction.share:
      await SharePlus.instance.share(ShareParams(text: url));
  }
}

/// Whether [link] is a RetroShare link other than a file (which has its own
/// menu): every such link takes a tap and a long press.
bool isPageRetroShareLink(String? link) {
  final parsed = RsLink.parse(link);
  return parsed != null && !parsed.isFile;
}

/// Puts [link] in the clipboard, to paste it in a chat, a room or a post.
/// With a [title], the link pasted in a message of this app goes as the
/// desktop sends links, its title linked; without, as plain text.
Future<void> copyRetroShareLink(String link, {String? title}) async {
  final name = title?.trim() ?? '';
  if (name.isEmpty) {
    _copiedTitles.remove(link);
  } else {
    _copiedTitles[link] = name;
  }
  await Clipboard.setData(ClipboardData(text: link));
  _say(name.isEmpty ? 'Link copied as text' : 'Link copied');
}

/// [html], the escaped text of a message, with each link the app copied
/// with a title written as the desktop writes links: the title, linked.
String titleCopiedLinks(String html) {
  if (_copiedTitles.isEmpty) return html;
  const element = HtmlEscape(HtmlEscapeMode.element);
  final byEscaped = {
    for (final link in _copiedTitles.keys) element.convert(link): link,
  };
  final keys = byEscaped.keys.toList()
    ..sort((a, b) => b.length.compareTo(a.length));
  // A whole link only: followed by the end, a space, a tag or the
  // punctuation that ends a sentence.
  final pattern = RegExp(
    '(${keys.map(RegExp.escape).join('|')})'
    r'(?=$|[\s<>"]|[.,;:!?)](?:\s|$))',
  );
  return html.replaceAllMapped(pattern, (match) {
    final link = byEscaped[match.group(1)]!;
    final href = const HtmlEscape(HtmlEscapeMode.attribute).convert(link);
    return '<a href="$href">${element.convert(_copiedTitles[link]!)}</a>';
  });
}

/// Copies the link of a forum or a channel, or of one of its posts, with the
/// name of the group or the title of the post, or [asText].
Future<void> copyGxsLink(
  GxsContent content,
  String groupId, {
  String? postId,
  String? postTitle,
  bool asText = false,
}) async {
  try {
    final info = await content.groupInfo(groupId);
    final groupName = info?.group.name ?? '';
    final title = postId == null || postId.isEmpty
        ? groupName
        : (postTitle == null || postTitle.isEmpty ? groupName : postTitle);
    await copyRetroShareLink(
      gxsLink(content.kind, groupName, groupId, postId),
      title: asText ? null : title,
    );
  } catch (e) {
    _say('Cannot make the link: $e');
  }
}

/// Copies the link of an identity, with its name, or [asText].
Future<void> copyIdentityLink(
  BuildContext context,
  String gxsId,
  String name, {
  bool asText = false,
}) async {
  final token = _token(context);
  if (token == null) return;
  try {
    final link = await identityLink(token, gxsId, name);
    if (link == null) {
      _say('This identity cannot be shared yet.');
      return;
    }
    await copyRetroShareLink(link, title: asText ? null : name);
  } catch (e) {
    _say('Cannot make the link: $e');
  }
}
