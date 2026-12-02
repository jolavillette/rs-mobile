import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:flutter_app_badger/flutter_app_badger.dart';
import 'package:provider/provider.dart';
import 'package:retroshare/common/notifications.dart';
import 'package:retroshare/provider/room.dart';
import 'package:retroshare/provider/subscribed.dart';

class BadgeHelper {
  static Future<void> updateAppBadge(BuildContext context) async {
    try {
      final chatLobby = Provider.of<ChatLobby>(context, listen: false);
      final roomChatLobby = Provider.of<RoomChatLobby>(context, listen: false);

      final roomUnread = _roomUnread(chatLobby);
      final totalUnread = _chatUnread(chatLobby, roomChatLobby) +
          chatLobby.pendingInviteCount;
      debugPrint(
        '[ChatUnread] badge rooms=$roomUnread '
        'distant=${roomChatLobby.distantUnreadCount} '
        'peer=${roomChatLobby.peerUnreadCount} '
        'invites=${chatLobby.pendingInviteCount} total=$totalUnread',
      );

      await _clearReadNotifications(chatLobby, roomChatLobby);

      if (await FlutterAppBadger.isAppBadgeSupported()) {
        if (totalUnread > 0) {
          FlutterAppBadger.updateBadgeCount(totalUnread);
        } else {
          FlutterAppBadger.removeBadge();
        }
      }
    } catch (e) {
      debugPrint('Error updating app badge: $e');
    }
  }

  static int _roomUnread(ChatLobby chatLobby) =>
      chatLobby.subscribedlist.fold(0, (sum, chat) => sum + chat.unreadCount);

  static int _chatUnread(ChatLobby chatLobby, RoomChatLobby roomChatLobby) =>
      _roomUnread(chatLobby) +
      roomChatLobby.distantUnreadCount +
      roomChatLobby.peerUnreadCount;

  /// A chat notification stays in the shade once its message was read, and
  /// Samsung's launcher counts the notifications on the app's icon: the icon
  /// showed 1 with nothing new in the app. Those of chats go once no chat
  /// message is unread, those of invitations once none is pending.
  static Future<void> _clearReadNotifications(
    ChatLobby chatLobby,
    RoomChatLobby roomChatLobby,
  ) async {
    if (!Platform.isAndroid) return;
    try {
      final active =
          await flutterLocalNotificationsPlugin.getActiveNotifications();
      // The counts are read once the list is there: a message that arrived
      // meanwhile has its notification in the list, and it must stay.
      final chats = _chatUnread(chatLobby, roomChatLobby) == 0;
      final invites = chatLobby.pendingInviteCount == 0;
      if (!chats && !invites) return;
      for (final notification in active) {
        final channel = notification.channelId;
        final read = (chats && channel == chatNotificationChannel) ||
            (invites && channel == lobbyInviteNotificationChannel);
        final id = notification.id;
        if (read && id != null) {
          await flutterLocalNotificationsPlugin.cancel(
            id: id,
            tag: notification.tag,
          );
        }
      }
    } catch (e) {
      debugPrint('Cannot clear the read notifications: $e');
    }
  }
}
