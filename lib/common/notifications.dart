import 'dart:async';
import 'dart:io';
import 'package:collection/collection.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:provider/provider.dart';
import 'package:retroshare/main.dart';
import 'package:retroshare/provider/friend_location.dart';
import 'package:retroshare/provider/identity.dart';
import 'package:retroshare/provider/room.dart';
import 'package:retroshare/provider/subscribed.dart';
import 'package:retroshare/ui/home/home_screen.dart';
import 'package:rxdart/rxdart.dart';

NotificationAppLaunchDetails? notificationAppLaunchDetails;
final FlutterLocalNotificationsPlugin flutterLocalNotificationsPlugin =
    FlutterLocalNotificationsPlugin();
final BehaviorSubject<String?> selectNotificationSubject =
    BehaviorSubject<String?>();

/// Android notification channels: chat messages alert the user, plain
/// information does not.
const chatNotificationChannel = 'retroshare_chat';
const infoNotificationChannel = 'retroshare_info';
const lobbyInviteNotificationChannel = 'RetroshareInvites';

Future<void> initializeNotifications() async {
  if (kIsWeb || (!Platform.isAndroid && !Platform.isIOS)) return;

  // Chat messages and plain information shared one channel, and Android
  // keeps a channel as its first notification made it: where "Invite
  // copied!" came first, chat messages stayed silent for good. Each has its
  // own channel now, and the shared one goes.
  if (!kIsWeb && Platform.isAndroid) {
    await flutterLocalNotificationsPlugin
        .resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin
        >()
        ?.deleteNotificationChannel(channelId: 'RetroshareFlutter');
  }

  notificationAppLaunchDetails =
      await flutterLocalNotificationsPlugin.getNotificationAppLaunchDetails();

  const initializationSettingsAndroid =
      AndroidInitializationSettings('@drawable/ic_stat_retroshare');
  const initializationSettings =
      InitializationSettings(
    android: initializationSettingsAndroid,
    iOS: DarwinInitializationSettings(),
  );
  await flutterLocalNotificationsPlugin.initialize(
    settings: initializationSettings,
    onDidReceiveNotificationResponse:
        (NotificationResponse notificationResponse) async {
      final payload = notificationResponse.payload;
      selectNotificationSubject.add(payload);
    },
  );

  // Android 13 and later drop the notifications of an app that does not hold
  // POST_NOTIFICATIONS, silently: chat messages and lobby invitations never
  // showed. The app has to ask for it; Android asks the user only once.
  if (Platform.isAndroid) {
    await flutterLocalNotificationsPlugin
        .resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin
        >()
        ?.requestNotificationsPermission();
  }
}

void configureSelectNotificationSubject(BuildContext context) {
  selectNotificationSubject.stream.listen((String? payload) async {
    if (payload == null) return;
    if (payload == '/notification') {
      navigatorKey.currentState?.pushNamed('/notification');
    } else if (payload == '/app_update' || payload == '/app_update_install') {
      // A newer version of the app was posted in its channel, or was
      // downloaded and waits for the user's go to be installed.
      unawaited(
        navigatorKey.currentState?.pushNamed(
          '/app_update',
          arguments: payload == '/app_update_install',
        ),
      );
    } else {
      await openChatOfNotification(payload);
    }
  });
}

/// Opens what a tapped chat notification names: "room:" and a lobby id,
/// "distant:" and a distant chat id, or "peer:" and a node id. The pages
/// above the home screen close and its Chat tab shows, under the chat: Back
/// leads to the other chats, and the tab is what shows when the chat itself
/// cannot be opened.
Future<void> openChatOfNotification(String target) async {
  final separator = target.indexOf(':');
  final navigator = navigatorKey.currentState;
  final context = navigatorKey.currentContext;
  if (separator < 0 || navigator == null || context == null) return;
  if (!HomeScreen.isShown) return; // not logged in
  final kind = target.substring(0, separator);
  final id = target.substring(separator + 1);

  final roomChat = Provider.of<RoomChatLobby>(context, listen: false);
  final current =
      Provider.of<Identities>(context, listen: false).currentIdentity;
  final rooms = Provider.of<ChatLobby>(context, listen: false).subscribedlist;
  final friends =
      Provider.of<FriendLocations>(context, listen: false).friendlist;

  navigator.popUntil(
    (route) => HomeScreen.isHomeRoute(route) || route.isFirst,
  );
  HomeScreen.showChatTab();
  if (id.isEmpty) return;

  try {
    switch (kind) {
      case 'peer':
        final peer = friends.firstWhereOrNull(
          (l) => l.rsPeerId.toLowerCase() == id.toLowerCase(),
        );
        if (peer == null) return;
        roomChat.resetPeerUnreadCount(peer.rsPeerId);
        unawaited(
          navigator.pushNamed('/peer_chat', arguments: {'location': peer}),
        );
      case 'room':
      case 'distant':
        if (current == null) return;
        final known = kind == 'room'
            ? rooms.firstWhereOrNull((c) => c.chatId == id)
            : roomChat.distanceChat[id] ??
                roomChat.distanceChat.values
                    .firstWhereOrNull((c) => c.chatId == id);
        if (known == null) return;
        final chat = await roomChat.getChat(current, known);
        if (chat == null) return;
        unawaited(
          navigator.pushNamed(
            '/room',
            arguments: {'isRoom': kind == 'room', 'chatData': chat},
          ),
        );
    }
  } catch (e) {
    debugPrint('Cannot open the chat of a notification: $e');
  }
}

/// [target] says what a tap opens (see openChatOfNotification).
Future<void> showChatNotification(
  String chatId,
  String title,
  String body, {
  String? target,
}) async {
  if (kIsWeb || (!Platform.isAndroid && !Platform.isIOS)) return;

  // For multiple messages check: inbox notification
  //  var largeIconPath = await _downloadAndSaveFile(
  //      'http://via.placeholder.com/128x128/00FF00/000000', 'largeIcon');

  const androidPlatformChannelSpecifics = AndroidNotificationDetails(
    chatNotificationChannel,
    'Chat messages',
    channelDescription: 'Messages of chats and chat rooms',
    importance: Importance.max,
    priority: Priority.high,
    ticker: 'ticker',
    color: Color.fromARGB(255, 35, 144, 191),
    ledColor: Color.fromARGB(255, 35, 144, 191),
    ledOnMs: 1000,
    ledOffMs: 500,
    // largeIcon: FilePathAndroidBitmap(largeIconPath),
  );
  const platformChannelSpecifics =
      NotificationDetails(android: androidPlatformChannelSpecifics);
  await flutterLocalNotificationsPlugin.show(
    id: int.tryParse(chatId) ?? 0,
    title: title,
    body: body,
    notificationDetails: platformChannelSpecifics,
    payload: target ?? chatId,
  );
}

Future<void> showLobbyInviteNotification(
  String lobbyId,
  String lobbyName,
  String senderName,
) async {
  if (kIsWeb || (!Platform.isAndroid && !Platform.isIOS)) return;

  const androidPlatformChannelSpecifics = AndroidNotificationDetails(
    lobbyInviteNotificationChannel,
    'RhizoLink Invites',
    channelDescription: 'RhizoLink chat lobby invitations',
    importance: Importance.max,
    priority: Priority.high,
    color: Colors.purple,
  );
  const platformChannelSpecifics =
      NotificationDetails(android: androidPlatformChannelSpecifics);
  
  await flutterLocalNotificationsPlugin.show(
    id: lobbyId.hashCode,
    title: 'New Chat Room Invite',
    body: '$senderName invited you to join "$lobbyName"',
    notificationDetails: platformChannelSpecifics,
    payload: '/notification', // Navigate to notifications screen on tap
  );
}

Future<void> showInviteCopyNotification() async {
  if (kIsWeb || (!Platform.isAndroid && !Platform.isIOS)) return;

  const androidPlatformChannelSpecifics = AndroidNotificationDetails(
    infoNotificationChannel,
    'Information',
    channelDescription: 'What the application just did',
    ticker: 'ticker',
  );
  const platformChannelSpecifics =
      NotificationDetails(android: androidPlatformChannelSpecifics);
  await flutterLocalNotificationsPlugin.show(
    id: 1111,
    title: 'Invite copied!',
    body: 'Your RhizoLink invite was copied to your clipboard',
    notificationDetails: platformChannelSpecifics,
  );
}
