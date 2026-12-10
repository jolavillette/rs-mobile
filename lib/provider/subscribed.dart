import 'dart:async';
import 'package:flutter/cupertino.dart';
import 'package:retroshare/common/notifications.dart';
import 'package:retroshare_api_wrapper/retroshare.dart';

class ChatLobby with ChangeNotifier {
  List<Chat> _chatlist = [];
  List<VisibleChatLobbyRecord> _unsubscribedlist = [];
  final Set<String> _notifiedInvites = {};
  int _pendingInviteCount = 0;
  List<Chat> get subscribedlist => _chatlist;
  int get pendingInviteCount => _pendingInviteCount;
  AuthToken authToken = const AuthToken('', '');

  List<VisibleChatLobbyRecord> get unSubscribedlist => _unsubscribedlist;

  Future<void> _invitesChecks = Future.value();

  /// Reads the pending room invitations and notifies the new ones. The checks
  /// run one after the other: the home, the room list and the live events ask
  /// for them at the same time, and two checks at once could both notify the
  /// same invitation.
  Future<void> checkForNewInvites() =>
      _invitesChecks = _invitesChecks.then((_) => _checkForNewInvites());

  Future<void> _checkForNewInvites() async {
    if (authToken.username.isEmpty) return;
    try {
      final invites = await RsMsgs.getPendingChatLobbyInvites(authToken);
      final inviteCount = invites?.length ?? 0;
      var stateChanged = inviteCount != _pendingInviteCount;
      _pendingInviteCount = inviteCount;

      if (invites == null || invites.isEmpty) {
        _notifiedInvites.clear();
        if (stateChanged) notifyListeners();
        return;
      }

      for (final invite in invites) {
        final lobbyId = invite['lobby_id']?['xstr64'] ?? '';
        if (lobbyId.isNotEmpty && !_notifiedInvites.contains(lobbyId)) {
          final lobbyName = invite['lobby_name'] ?? 'Unknown Room';
          final peerId = invite['peer_id']?.toString() ?? '0';
          
          var senderName = 'A friend';
          try {
            final peerDetails = await RsPeers.getPeerDetails(peerId, authToken);
            senderName = peerDetails.accountName;
          } catch (_) {}

          await showLobbyInviteNotification(lobbyId, lobbyName, senderName);
          _notifiedInvites.add(lobbyId);
          stateChanged = true;
        }
      }
      if (stateChanged) notifyListeners();
    } catch (e) {
      debugPrint('Error checking for invites: $e');
    }
  }

  /// Reads one subscribed room: its details and its auto-subscribe flag, both
  /// requests at once. The unread count of the room already listed is kept.
  Future<Chat> _fetchChat(String chatId) async {
    final results = await Future.wait(<Future<dynamic>>[
      RsMsgs.getChatLobbyInfo(chatId, authToken),
      RsMsgs.getLobbyAutoSubscribe(chatId, authToken),
    ]);
    final chatItem = results[0];
    final existingChat = _chatlist.firstWhere(
      (c) => c.chatId == chatId,
      orElse: () => Chat(ownIdToUse: '', interlocutorId: '', isPublic: true),
    );
    final existingUnread =
        existingChat.chatId != null ? existingChat.unreadCount : 0;

    return Chat(
      chatId: chatItem['lobby_id']['xstr64'],
      chatName: chatItem['lobby_name'],
      lobbyTopic: chatItem['lobby_topic'],
      ownIdToUse: chatItem['gxs_id'],
      autoSubscribe: results[1] as bool,
      lobbyFlags: chatItem['lobby_flags'],
      isPublic: chatItem['lobby_flags'] == 4 || chatItem['lobby_flags'] == 20,
      interlocutorId: chatItem['gxs_id'],
      unreadCount: existingUnread,
    );
  }

  Future<void> fetchAndUpdate() async {
    final list = await RsMsgs.getSubscribedChatLobbies(authToken);
    // Each room takes two requests to the core. They all run at once, the
    // core serving several requests at a time, instead of one after the
    // other: the home waits for this list before it shows.
    final chatsList = await Future.wait(
      <Future<Chat>>[for (final item in list) _fetchChat(item['xstr64'])],
    );
    _chatlist = chatsList;
    notifyListeners();
    unawaited(checkForNewInvites());
  }

  Timer? _unsubscribedFollowUp;

  /// The core forgets the rooms it is not in after a minute and asks its
  /// friends for them again when read: a first read can come back empty and
  /// the answers arrive a moment later, so the list is read again shortly.
  Future<void> fetchAndUpdateUnsubscribed({bool followUp = true}) async {
    _unsubscribedlist = await RsMsgs.getUnsubscribedChatLobbies(authToken);
    notifyListeners();
    if (!followUp) return;
    _unsubscribedFollowUp?.cancel();
    var reads = 0;
    _unsubscribedFollowUp = Timer.periodic(const Duration(seconds: 3), (timer) {
      if (++reads >= 3) timer.cancel();
      unawaited(fetchAndUpdateUnsubscribed(followUp: false));
    });
  }

  /// Makes a newly joined room visible immediately, then reconciles with the
  /// backend once RetroShare has moved it into the subscribed lobby list.
  void recordJoinedChat(Chat chat) {
    final lobbyId = chat.chatId;
    if (lobbyId == null || lobbyId.isEmpty) return;

    if (!_chatlist.any((item) => item.chatId == lobbyId)) {
      _chatlist = [..._chatlist, chat];
    }
    _unsubscribedlist = _unsubscribedlist
        .where((item) => item.lobbyId?.xstr64 != lobbyId)
        .toList();
    notifyListeners();
    unawaited(_reconcileJoinedLobby(lobbyId));
  }

  Future<void> _reconcileJoinedLobby(String lobbyId) async {
    for (var attempt = 0; attempt < 6; attempt++) {
      try {
        final subscribed = await RsMsgs.getSubscribedChatLobbies(authToken);
        final isAvailable = subscribed.any(
          (item) => item is Map && item['xstr64']?.toString() == lobbyId,
        );
        if (isAvailable) {
          await fetchAndUpdate();
          await fetchAndUpdateUnsubscribed();
          return;
        }
      } catch (e) {
        debugPrint('Error reconciling joined lobby $lobbyId: $e');
      }
      await Future.delayed(const Duration(milliseconds: 300));
    }
  }

  Future<void> unsubscribed(String lobbyId) async {
    await RsMsgs.unsubscribeChatLobby(lobbyId, authToken);
    final list = await RsMsgs.getSubscribedChatLobbies(authToken);
    final chatsList = <Chat>[];
    for (var i = 0; i < list.length; i++) {
      final chatId = list[i]['xstr64'];
      final chatItem = await RsMsgs.getChatLobbyInfo(chatId, authToken);
      
      final existingChat = _chatlist.firstWhere(
        (c) => c.chatId == chatId,
        orElse: () => Chat(ownIdToUse: '', interlocutorId: '', isPublic: true),
      );
      final existingUnread = existingChat.chatId != null ? existingChat.unreadCount : 0;

      chatsList.add(
        Chat(
          chatId: chatItem['lobby_id']['xstr64'],
          chatName: chatItem['lobby_name'],
          lobbyTopic: chatItem['lobby_topic'],
          ownIdToUse: chatItem['gxs_id'],
          autoSubscribe: await RsMsgs.getLobbyAutoSubscribe(
            chatItem['lobby_id']['xstr64'],
            authToken,
          ),
          lobbyFlags: chatItem['lobby_flags'],
          isPublic:
              chatItem['lobby_flags'] == 4 || chatItem['lobby_flags'] == 20,
          interlocutorId: chatItem['gxs_id'],
          unreadCount: existingUnread,
        ),
      );
    }
    _chatlist = chatsList;
    await fetchAndUpdateUnsubscribed();
  }

  void incrementUnreadCount(String lobbyId) {
    final index = _chatlist.indexWhere((c) => c.chatId == lobbyId);
    if (index != -1) {
      _chatlist[index].unreadCount++;
      notifyListeners();
    }
  }

  void resetUnreadCount(String lobbyId) {
    final index = _chatlist.indexWhere((c) => c.chatId == lobbyId);
    if (index != -1) {
      _chatlist[index].unreadCount = 0;
      notifyListeners();
    }
  }

  Future<void> createChatlobby(
    String lobbyName,
    String idToUse,
    String lobbyTopic, {
    List<Location> inviteList = const <Location>[],
    bool public = true,
    bool anonymous = true,
  }) async {
    try {
      final success = await RsMsgs.createChatLobby(
        authToken,
        lobbyName,
        idToUse,
        lobbyTopic,
        inviteList: inviteList,
        anonymous: anonymous,
        public: public,
      );
      if (success) await fetchAndUpdate();
    } catch (e) {
      throw Exception(e.toString());
    }
  }
}
