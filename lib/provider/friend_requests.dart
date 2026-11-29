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
/// minutes; it is listed and notified once, and a refused node is not shown
/// again.
class FriendRequests extends ChangeNotifier {
  FriendRequests._();

  static final FriendRequests instance = FriendRequests._();

  static const _requestsKey = 'friend_requests';
  static const _refusedKey = 'friend_requests_refused';
  static const _notificationChannel = 'retroshare_friend_requests';
  // RsAuthSslError::NOT_A_FRIEND
  static const _notAFriend = 5;

  final List<FriendRequest> _requests = [];
  final Set<String> _refused = {};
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
      _refused.addAll(prefs.getStringList(_refusedKey) ?? const []);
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
      await prefs.setStringList(_refusedKey, _refused.toList());
    } catch (e) {
      debugPrint('Cannot keep the friend requests: $e');
    }
  }

  Future<void> _onEvent(Map<dynamic, dynamic> event) async {
    if ('${event['mErrorCode']}' != '$_notAFriend') return;
    final sslId = '${event['mSslId'] ?? ''}'.toLowerCase();
    final pgpId = '${event['mPgpId'] ?? ''}'.toUpperCase();
    if (sslId.isEmpty || RegExp(r'^0+$').hasMatch(sslId)) return;
    if (_refused.contains(sslId)) return;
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
    await _notify(request);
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
      );
    } catch (e) {
      debugPrint('Cannot show the friend request: $e');
    }
  }

  /// The node's name, or its PGP id when it gave none.
  static String describe(FriendRequest request) => request.nodeName.isNotEmpty
      ? request.nodeName
      : 'Node ${request.pgpId.isNotEmpty ? request.pgpId : request.sslId}';

  /// Adds the node as a friend. With the profile's key already known, as a
  /// full friend; otherwise as from a short ID: the key comes with the first
  /// connection and is checked against the PGP id. Then dials it.
  Future<bool> accept(FriendRequest request) async {
    final authToken = _authToken;
    if (authToken == null) return false;
    try {
      var keyKnown = false;
      if (request.pgpId.isNotEmpty) {
        final details = await rsApiCall(
          '/rsPeers/getGPGDetails',
          authToken: authToken,
          params: {'gpg_id': request.pgpId},
        );
        keyKnown = details['retval'] == true;
      }
      final added = keyKnown
          ? await rsApiCall(
              '/rsPeers/addFriend',
              authToken: authToken,
              params: {'sslId': request.sslId, 'gpgId': request.pgpId},
            )
          : await rsApiCall(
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

  /// Drops the request; later attempts of that node are not shown again.
  Future<void> refuse(FriendRequest request) async {
    _refused.add(request.sslId);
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
