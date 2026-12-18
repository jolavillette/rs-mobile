import 'dart:async';

import 'package:collection/collection.dart';
import 'package:flutter/cupertino.dart';
import 'package:html/parser.dart';
import 'package:provider/provider.dart';
import 'package:retroshare/common/badge_helper.dart';
import 'package:retroshare/common/chat_receipts.dart';
import 'package:retroshare/common/notifications.dart';
import 'package:retroshare/model/app_life_cycle_state.dart';
import 'package:retroshare/provider/friend_location.dart';
import 'package:retroshare/provider/room.dart';
import 'package:retroshare/provider/subscribed.dart';
import 'package:retroshare/ui/room/room_history.dart';
import 'package:retroshare_api_wrapper/retroshare.dart';

/// A friend invited this node to a room (the core's
/// RsChatLobbyEventCode::CHAT_LOBBY_INVITE_RECEIVED). Only the room events
/// carry mTimeShift; the distant chat events have their own codes, which may
/// use the same numbers.
bool _isLobbyInvite(dynamic event) =>
    event is Map &&
    event.containsKey('mTimeShift') &&
    '${event['mEventCode']}' == '4';

// register chat event
Future<void> registerChatEvent(
  BuildContext context,
  AuthToken authToken,
) async {
  await ChatReceipts.instance.registerChatEvents(
    listenCb: (var json, ChatMessage? msg) {
      if (handleRoomHistoryEvent(json)) return;
      if (_isLobbyInvite(json)) {
        unawaited(
          Provider.of<ChatLobby>(context, listen: false).checkForNewInvites(),
        );
        return;
      }
      if (msg == null) return;
      final roomChatLobby = Provider.of<RoomChatLobby>(context, listen: false);
      final chatLobby = Provider.of<ChatLobby>(context, listen: false);
      debugPrint(
        '[ChatUnread] event type=${msg.chatId?.type} '
        'lobby=${msg.chatId?.lobbyId?.xstr64} '
        'distant=${msg.chatId?.distantChatId} '
        'peer=${msg.chatId?.peerId} '
        'broadcastPeer=${msg.chatId?.broadcastStatusPeerId} '
        'incoming=${msg.incoming} current=${roomChatLobby.currentChat?.chatId}',
      );

      // Check if is a lobby chat
      if (msg.isLobbyMessage()) {
        final lobbyId = msg.chatId?.lobbyId?.xstr64 ?? '';
        debugPrint('[ChatUnread] classified=room id=$lobbyId');
        
        roomChatLobby.chatIdentityCheck(msg);
        showChatNotify(msg, context);
        roomChatLobby.addChatMessage(msg, lobbyId);

        // Increment unread count if not current chat
        if (chatOnScreen(roomChatLobby) != lobbyId) {
          chatLobby.incrementUnreadCount(lobbyId);
          debugPrint('[ChatUnread] room incremented id=$lobbyId');
          BadgeHelper.updateAppBadge(context);
        }
      }
      // Direct peer events can also contain zero-filled distant-chat fields,
      // so identify them before checking distantChatId.
      else if ((msg.chatId?.distantChatId == null ||
              msg.chatId!.distantChatId!.isEmpty ||
              RegExp(r'^0+$').hasMatch(msg.chatId!.distantChatId!)) &&
          (msg.chatId?.type == ChatIdType.type1 ||
              (msg.chatId?.type == null &&
                  msg.chatId?.peerId?.isNotEmpty == true &&
                  !RegExp(r'^0+$').hasMatch(msg.chatId!.peerId!)) ||
              (msg.chatId?.type == null &&
                  msg.chatId?.broadcastStatusPeerId?.isNotEmpty == true &&
                  !RegExp(r'^0+$')
                      .hasMatch(msg.chatId!.broadcastStatusPeerId!)))) {
        final rawPeerId = msg.chatId?.peerId;
        final peerId = rawPeerId != null &&
                rawPeerId.isNotEmpty &&
                !RegExp(r'^0+$').hasMatch(rawPeerId)
            ? rawPeerId
            : msg.chatId?.broadcastStatusPeerId;
        if (peerId == null ||
            peerId.isEmpty ||
            RegExp(r'^0+$').hasMatch(peerId)) {
          return;
        }
        debugPrint('[ChatUnread] classified=peer id=$peerId');
        roomChatLobby.discardMisclassifiedDistantChat(
          msg.chatId?.distantChatId,
        );
        final locations =
            Provider.of<FriendLocations>(context, listen: false).friendlist;
        final location = locations.firstWhereOrNull(
          (item) => item.rsPeerId.toLowerCase() == peerId.toLowerCase(),
        );
        roomChatLobby.addPeerChat(
          Chat(
            chatId: peerId,
            chatName: location == null
                ? 'Direct chat'
                : location.accountName.trim().isNotEmpty &&
                        location.locationName.trim().isNotEmpty
                    ? '${location.accountName.trim()} (${location.locationName.trim()})'
                    : location.accountName.trim().isNotEmpty
                        ? location.accountName.trim()
                        : location.locationName.trim(),
            interlocutorId: peerId,
            ownIdToUse: '',
            isPublic: false,
            numberOfParticipants: 1,
          ),
        );
        showChatNotify(msg, context);
        roomChatLobby.addChatMessage(msg, peerId);
        if (chatOnScreen(roomChatLobby) != peerId) {
          roomChatLobby.incrementPeerUnreadCount(peerId);
          debugPrint(
            '[ChatUnread] peer incremented id=$peerId '
            'count=${roomChatLobby.peerChats[peerId]?.unreadCount}',
          );
          BadgeHelper.updateAppBadge(context);
        } else {
          debugPrint('[ChatUnread] peer not incremented: chat is currently open');
        }
      }
      // Check if is distant chat message
      else if (msg.chatId?.distantChatId?.isNotEmpty == true &&
          !RegExp(r'^0+$').hasMatch(msg.chatId!.distantChatId!)) {
        final distantId = msg.chatId!.distantChatId!;
        debugPrint('[ChatUnread] classified=distant id=$distantId');

        // First check if the recieved message
        //is from an already registered chat
        roomChatLobby.chatIdentityCheck(msg);
        showChatNotify(msg, context);
        
        // Handle distant chat metadata and message addition
        roomChatLobby.getDistanceChatStatus(msg).then((_) {
          // Increment unread count if not current chat
          if (chatOnScreen(roomChatLobby) != distantId) {
            roomChatLobby.incrementUnreadCount(distantId);
            debugPrint(
              '[ChatUnread] distant incremented id=$distantId '
              'total=${roomChatLobby.distantUnreadCount}',
            );
            BadgeHelper.updateAppBadge(context);
          } else {
            debugPrint(
              '[ChatUnread] distant not incremented: chat is currently open',
            );
          }
        }).catchError((e) {
          debugPrint('Error processing distant chat message: $e');
        });
      } else {
        debugPrint('[ChatUnread] classified=unknown; event was not counted');
      }
    },
    authToken: authToken,
  );
}

/// The chat the user reads: the one open, while the app is on screen. In
/// the background nothing is read, whatever chat was left open: its
/// messages count as unread and their notifications stay (they were posted
/// then removed at once as read, the room left open got no notification).
String? chatOnScreen(RoomChatLobby roomChatLobby) =>
    actualApplState == AppLifecycleState.resumed
        ? roomChatLobby.currentChat?.chatId
        : null;

/// What a tap on the notification of [message] opens (see
/// openChatOfNotification): its room, its distant chat or its direct chat.
String chatNotificationTarget(ChatMessage message) {
  bool named(String? id) =>
      id != null && id.isNotEmpty && !RegExp(r'^0+$').hasMatch(id);
  if (message.isLobbyMessage()) {
    return 'room:${message.chatId?.lobbyId?.xstr64 ?? ''}';
  }
  final distantId = message.chatId?.distantChatId;
  if (named(distantId)) return 'distant:$distantId';
  final peerId = message.chatId?.peerId;
  return 'peer:${named(peerId) ? peerId : message.chatId?.broadcastStatusPeerId ?? ''}';
}

// Show the incoming chat  message  notification when app is in background/ resume state
Future<void> showChatNotify(ChatMessage message, BuildContext context) async {
  if (message.msg?.isNotEmpty == true && (message.incoming ?? false)) {
    final roomChatLobby = Provider.of<RoomChatLobby>(context, listen: false);
    final subscribedChats =
        Provider.of<ChatLobby>(context, listen: false).subscribedlist;

    final parsedMsg = notificationText(message.msg);

    var isCurrentChat = false;
    final currentChatId = chatOnScreen(roomChatLobby);
    if (currentChatId != null) {
      // Only compare if we have a current chat ID
      if (message.isLobbyMessage()) {
        isCurrentChat = currentChatId == message.chatId?.lobbyId?.xstr64;
      } else if (message.chatId?.distantChatId?.isNotEmpty == true &&
          !RegExp(r'^0+$').hasMatch(message.chatId!.distantChatId!)) {
        isCurrentChat = currentChatId == message.chatId?.distantChatId;
      } else {
        final rawPeerId = message.chatId?.peerId;
        final peerId = rawPeerId != null &&
                rawPeerId.isNotEmpty &&
                !RegExp(r'^0+$').hasMatch(rawPeerId)
            ? rawPeerId
            : message.chatId?.broadcastStatusPeerId;
        isCurrentChat = currentChatId == peerId;
      }
    }

    // Check if current chat is NOT focused, to notify unread count
    if (!isCurrentChat) {
      if (message.isLobbyMessage()) {
        // Find chat in subscribed list safely using firstWhereOrNull
        final lobbyId = message.chatId?.lobbyId?.xstr64;
        if (lobbyId != null) {}
      } else {
        // Find chat in distanceChat map safely
        final distantId = message.chatId?.distantChatId;
        if (distantId != null) {}
      }
      // chat?.unreadCount++; // Commented out due to missing setter error
    }

    // In the background, every message that reaches the phone. With the app
    // on screen, the messages of a chat that is not the one shown.
    final onScreen = actualApplState == AppLifecycleState.resumed;
    if (!onScreen ||
        (!isCurrentChat && _foregroundNotificationDue(message))) {
      await showChatNotification(
        // Id of notification - convert to string
        message.chatId?.peerId?.toString() ?? '0',

        // Title of notification
        message.isLobbyMessage()
            // Use firstWhereOrNull here too
            ? subscribedChats
                    .firstWhereOrNull(
                      (c) => c.chatId == message.chatId?.lobbyId?.xstr64,
                    )
                    ?.chatName ??
                'Unknown Chat' // Null check after firstWhereOrNull
            : roomChatLobby.getChatSenderName(message),
        // Message notification
        message.isLobbyMessage()
            ? '${roomChatLobby.getChatSenderName(message)}: $parsedMsg'
            : parsedMsg,
        target: chatNotificationTarget(message),
      );
    }
  }
}

/// When a notification was last shown for each chat with the app on screen.
final Map<String, DateTime> _lastForegroundNotification = {};

/// With the app on screen, at most one notification per chat every 20 s:
/// the lines a base kept for a room come in a row when the app is opened.
bool _foregroundNotificationDue(ChatMessage message) {
  final chat = message.isLobbyMessage()
      ? 'room:${message.chatId?.lobbyId?.xstr64}'
      : 'chat:${message.chatId?.distantChatId}:${message.chatId?.peerId}';
  final now = DateTime.now();
  final last = _lastForegroundNotification[chat];
  if (last != null && now.difference(last) < const Duration(seconds: 20)) {
    return false;
  }
  _lastForegroundNotification[chat] = now;
  return true;
}

/// The text of a chat message as a notification shows it: the words only.
/// Without the HTML of the message (its tags, and what a style or a script
/// element holds), without control characters and invisible formatting
/// characters (zero width, direction marks), spaces folded.
String notificationText(String? html) {
  final document = parse(html ?? '');
  for (final element in document.querySelectorAll('style, script')) {
    element.remove();
  }
  return (document.body?.text ?? '')
      .replaceAll(_invisible, '')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
}

final _invisible = RegExp(
  '[\u0000-\u0008\u000B\u000C\u000E-\u001F\u007F-\u009F'
  '\u200B-\u200F\u202A-\u202E\u2060-\u2069\uFEFF]',
);
