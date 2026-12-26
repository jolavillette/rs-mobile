import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:retroshare/common/notifications.dart';
import 'package:retroshare_api_wrapper/retroshare.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// A node that is not a friend tried to connect: the core refused it and
/// announced it (RsAuthSslConnectionAutenticationEvent, NOT_A_FRIEND), as the
/// desktop's "wants to be your friend" item.
class FriendRequest {
  const FriendRequest({
    required this.sslId,
    required this.pgpId,
    required this.nodeName,
    required this.address,
    required this.time,
  });

  factory FriendRequest.fromJson(Map<String, dynamic> json) => FriendRequest(
        sslId: '${json['sslId'] ?? ''}',
        pgpId: '${json['pgpId'] ?? ''}',
        nodeName: '${json['nodeName'] ?? ''}',
        address: '${json['address'] ?? ''}',
        time: DateTime.fromMillisecondsSinceEpoch(
          (json['time'] as num?)?.toInt() ?? 0,
        ),
      );

  final String sslId;
  final String pgpId;
  final String nodeName;
  final String address;
  final DateTime time;

  Map<String, dynamic> toJson() => {
        'sslId': sslId,
        'pgpId': pgpId,
        'nodeName': nodeName,
        'address': address,
        'time': time.millisecondsSinceEpoch,
      };
}

/// The friend requests waiting for an answer, kept on the phone: the core
/// announces each attempt once and forgets it. A node tries again every few
/// minutes: it is listed once, notified at most once an hour. A refused
/// request comes back when the node tries again; a blocked node never does.
class FriendRequests extends ChangeNotifier {
  FriendRequests._();

  static final FriendRequests instance = FriendRequests._();

  static const _requestsKey = 'friend_requests';
  static const _blockedKey = 'friend_requests_blocked';
  // Refused nodes were kept out for good by an earlier version: dropped.
  static const _oldRefusedKey = 'friend_requests_refused';
  static const _notifyEvery = Duration(hours: 1);
  static const _notificationChannel = 'retroshare_friend_requests';
  // RsAuthSslError::NOT_A_FRIEND
  static const _notAFriend = 5;

  final List<FriendRequest> _requests = [];
  final Set<String> _blocked = {};
  final Map<String, DateTime> _notified = {};
  bool _listening = false;
  bool _loaded = false;
  AuthToken? _authToken;

  List<FriendRequest> get requests => List.unmodifiable(_requests);

  /// Reads the kept requests and follows the core's connection events, once.
  Future<void> listen(AuthToken authToken) async {
    _authToken = authToken;
    await _load();
    if (_listening) return;
    _listening = true;
    unawaited(
      RsEvents.registerEventsHandler(
        RsEventType.AUTHSSL_CONNECTION_AUTENTICATION,
        (_, dynamic event) {
          if (event is Map) unawaited(_onEvent(event));
        },
        authToken,
        onError: (Object e, [StackTrace? _]) {
          debugPrint('Friend request events lost: $e');
        },
      ).catchError((Object e) {
        _listening = false;
        debugPrint('Cannot follow the friend requests: $e');
        return null;
      }),
    );
  }

  Future<void> _load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      final kept = prefs.getString(_requestsKey);
      if (kept != null) {
        for (final item in jsonDecode(kept) as List<dynamic>) {
          _requests.add(
            FriendRequest.fromJson(Map<String, dynamic>.from(item as Map)),
          );
        }
      }
      _blocked.addAll(prefs.getStringList(_blockedKey) ?? const []);
      await prefs.remove(_oldRefusedKey);
      notifyListeners();
    } catch (e) {
      debugPrint('Cannot read the friend requests: $e');
    }
  }

  Future<void> _save() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _requestsKey,
        jsonEncode(_requests.map((r) => r.toJson()).toList()),
      );
      await prefs.setStringList(_blockedKey, _blocked.toList());
    } catch (e) {
      debugPrint('Cannot keep the friend requests: $e');
    }
  }

  Future<void> _onEvent(Map<dynamic, dynamic> event) async {
    if ('${event['mErrorCode']}' != '$_notAFriend') return;
    final sslId = '${event['mSslId'] ?? ''}'.toLowerCase();
    final pgpId = '${event['mPgpId'] ?? ''}'.toUpperCase();
    if (sslId.isEmpty || RegExp(r'^0+$').hasMatch(sslId)) return;
    if (_blocked.contains(sslId)) return;
    if (_requests.any((r) => r.sslId == sslId)) return;

    final locator = event['mLocator'];
    final request = FriendRequest(
      sslId: sslId,
      pgpId: pgpId,
      nodeName: '${event['mSslCn'] ?? ''}'.trim(),
      address: locator is String ? locator : '',
      time: DateTime.now(),
    );
    _requests.add(request);
    notifyListeners();
    await _save();
    final last = _notified[sslId];
    if (last == null || request.time.difference(last) >= _notifyEvery) {
      _notified[sslId] = request.time;
      await _notify(request);
    }
  }

  Future<void> _notify(FriendRequest request) async {
    if (kIsWeb || (!Platform.isAndroid && !Platform.isIOS)) return;
    const android = AndroidNotificationDetails(
      _notificationChannel,
      'Friend requests',
      channelDescription: 'Nodes that want to be your friend',
      importance: Importance.high,
      priority: Priority.high,
    );
    try {
      await flutterLocalNotificationsPlugin.show(
        id: request.sslId.hashCode,
        title: 'Friend request',
        body: '${describe(request)} wants to be your friend. '
            'Open Home to accept or refuse.',
        notificationDetails: const NotificationDetails(android: android),
        // A tap opens Home, where the request is.
        payload: 'home',
      );
    } catch (e) {
      debugPrint('Cannot show the friend request: $e');
    }
  }

  /// The node's name, or its PGP id when its certificate names none ("-").
  static String describe(FriendRequest request) =>
      request.nodeName.isNotEmpty && request.nodeName != '-'
          ? request.nodeName
          : 'Node ${request.pgpId.isNotEmpty ? request.pgpId : request.sslId}';

  /// Adds the node as a friend, then dials it. addSslOnlyFriend is the path
  /// of a short ID: when the profile's key is already known, the core makes
  /// the node a full friend; otherwise the key comes with the first
  /// connection and is checked against the PGP id.
  Future<bool> accept(FriendRequest request) async {
    final authToken = _authToken;
    if (authToken == null) return false;
    try {
      final added = await rsApiCall(
        '/rsPeers/addSslOnlyFriend',
        authToken: authToken,
        params: {'sslId': request.sslId, 'pgpId': request.pgpId},
      );
      if (added['retval'] != true) return false;
      unawaited(
        rsApiCall(
          '/rsPeers/connectAttempt',
          authToken: authToken,
          params: {'sslId': request.sslId},
        ).catchError((Object e) {
          debugPrint('Cannot dial the new friend: $e');
          return <String, dynamic>{};
        }),
      );
    } catch (e) {
      debugPrint('Cannot accept the friend request: $e');
      return false;
    }
    await _remove(request);
    return true;
  }

  /// Drops the request; it comes back if the node tries again, as when its
  /// owner adds us once more.
  Future<void> refuse(FriendRequest request) => _remove(request);

  /// Drops the request and every later attempt of that node.
  Future<void> block(FriendRequest request) async {
    _blocked.add(request.sslId);
    await _remove(request);
  }

  Future<void> _remove(FriendRequest request) async {
    _requests.removeWhere((r) => r.sslId == request.sslId);
    notifyListeners();
    await _save();
    try {
      await flutterLocalNotificationsPlugin.cancel(
        id: request.sslId.hashCode,
      );
    } catch (_) {}
  }
}
