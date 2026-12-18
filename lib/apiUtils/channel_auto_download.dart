import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:retroshare/apiUtils/gxs_changes.dart';
import 'package:retroshare/apiUtils/gxs_content.dart';
import 'package:retroshare_api_wrapper/retroshare.dart';
import 'package:shared_preferences/shared_preferences.dart';

// The files of the new posts of a channel, downloaded by themselves.
//
// The user turns it on channel by channel (the menu of the channel). The
// app does it itself: the core's own auto download is marked by its authors
// as relying on buggy code. When a new post arrives in such a channel, each
// of its files under the size limit is asked for; with "Wi-Fi only" on, the
// posts wait for Wi-Fi (or Ethernet). The limit and the Wi-Fi choice are set
// in Preferences, Forums and channels.

String _channelsKey(String locationId) => 'channel_auto_download_$locationId';
String _pendingKey(String locationId) =>
    'channel_auto_download_pending_$locationId';
const _maxMbKey = 'channel_auto_download_max_mb';
const _wifiOnlyKey = 'channel_auto_download_wifi_only';

/// The size limit of a file downloaded by itself, in MB, by default.
const int defaultAutoDownloadMaxMb = 200;

/// The limits offered, in MB.
const List<int> autoDownloadLimitsMb = [50, 100, 200, 500, 1000];

const _network = MethodChannel('cc.retroshare.retroshare/network');

// RS_FILE_REQ_ANONYMOUS_ROUTING: the sources are found through tunnels.
const int _anonymousRouting = 0x40;

Future<SharedPreferences> get _prefs => SharedPreferences.getInstance();

/// The channels of this node (location) whose new files come by themselves.
Future<Set<String>> autoDownloadChannels(String locationId) async =>
    ((await _prefs).getStringList(_channelsKey(locationId)) ?? const [])
        .toSet();

Future<void> setChannelAutoDownload(
  String locationId,
  String channelId,
  bool on,
) async {
  final channels = await autoDownloadChannels(locationId);
  on ? channels.add(channelId) : channels.remove(channelId);
  await (await _prefs).setStringList(
    _channelsKey(locationId),
    channels.toList(),
  );
}

Future<int> autoDownloadMaxMb() async =>
    (await _prefs).getInt(_maxMbKey) ?? defaultAutoDownloadMaxMb;

Future<void> setAutoDownloadMaxMb(int mb) async =>
    (await _prefs).setInt(_maxMbKey, mb);

/// On by default: a phone on mobile data does not download by itself.
Future<bool> autoDownloadWifiOnly() async =>
    (await _prefs).getBool(_wifiOnlyKey) ?? true;

Future<void> setAutoDownloadWifiOnly(bool on) async {
  await (await _prefs).setBool(_wifiOnlyKey, on);
  if (!on) unawaited(ChannelAutoDownload.drain());
}

/// Whether the phone is on Wi-Fi or Ethernet now.
Future<bool> _unmetered() async {
  if (kIsWeb || !Platform.isAndroid) return true;
  try {
    return await _network.invokeMethod<bool>('isWifi') ?? false;
  } catch (e) {
    debugPrint('Channel auto download: network unknown: $e');
    return false;
  }
}

int? _int(Object? value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value);
  if (value is Map) return _int(value['xint64'] ?? value['xstr64']);
  return null;
}

/// Follows the new posts of the login, and asks for the files of those of
/// the channels turned on. The posts not handled yet (no Wi-Fi) are kept,
/// and tried again every 15 minutes and at each new post.
class ChannelAutoDownload {
  ChannelAutoDownload._();

  static StreamSubscription<GxsChange>? _subscription;
  static Timer? _timer;
  static AuthToken? _token;
  static String? _locationId;
  static bool _draining = false;

  static void start(AuthToken token, String locationId) {
    if (_token == token && _locationId == locationId) return;
    _token = token;
    _locationId = locationId;
    unawaited(_subscription?.cancel());
    _subscription = GxsChanges.of(token).listen((change) {
      final postId = change.newPostId;
      if (change.kind == GxsContentKind.channels &&
          postId != null &&
          postId.isNotEmpty &&
          change.groupId.isNotEmpty) {
        unawaited(_newPost(change.groupId, postId));
      }
    });
    _timer ??= Timer.periodic(const Duration(minutes: 15), (_) => drain());
  }

  static Future<void> _newPost(String channelId, String postId) async {
    final locationId = _locationId;
    if (locationId == null) return;
    if (!(await autoDownloadChannels(locationId)).contains(channelId)) return;
    final prefs = await _prefs;
    final pending = prefs.getStringList(_pendingKey(locationId)) ?? [];
    final entry = '$channelId:$postId';
    if (!pending.contains(entry)) {
      pending.add(entry);
      await prefs.setStringList(_pendingKey(locationId), pending);
    }
    await drain();
  }

  /// Asks for the files of the posts waiting, when the network allows it.
  static Future<void> drain() async {
    final token = _token;
    final locationId = _locationId;
    if (token == null || locationId == null || _draining) return;
    _draining = true;
    try {
      final prefs = await _prefs;
      final pending = prefs.getStringList(_pendingKey(locationId)) ?? [];
      if (pending.isEmpty) return;
      if (await autoDownloadWifiOnly() && !await _unmetered()) return;
      final maxBytes = (await autoDownloadMaxMb()) * 1024 * 1024;
      final channels = await autoDownloadChannels(locationId);
      final left = <String>[];
      for (final entry in pending) {
        final separator = entry.indexOf(':');
        if (separator < 0) continue;
        final channelId = entry.substring(0, separator);
        final postId = entry.substring(separator + 1);
        // Turned off meanwhile: the post is dropped.
        if (!channels.contains(channelId)) continue;
        if (!await _download(token, channelId, postId, maxBytes)) {
          left.add(entry);
        }
      }
      await prefs.setStringList(_pendingKey(locationId), left);
    } catch (e) {
      debugPrint('Channel auto download: $e');
    } finally {
      _draining = false;
    }
  }

  /// Asks for the files of a post under the limit; false when the post could
  /// not be read (it is tried again later).
  static Future<bool> _download(
    AuthToken token,
    String channelId,
    String postId,
    int maxBytes,
  ) async {
    final content = await rsApiCall(
      '/rsGxsChannels/getChannelContent',
      authToken: token,
      params: {
        'channelId': channelId,
        'contentsIds': [postId],
      },
    );
    final posts = (content['posts'] as List?) ?? const [];
    if (posts.isEmpty) return false;
    final post = posts.first as Map;
    for (final file in (post['mFiles'] as List?) ?? const []) {
      if (file is! Map) continue;
      final size = _int(file['mSize']) ?? 0;
      if (size <= 0 || size > maxBytes) continue;
      try {
        await rsApiCall(
          '/rsFiles/FileRequest',
          authToken: token,
          params: {
            'fileName': '${file['mName']}',
            'hash': '${file['mHash']}',
            'size': {'xstr64': '$size', 'xint64': size},
            'destPath': '',
            'flags': _anonymousRouting,
            'srcIds': <String>[],
          },
        );
      } catch (e) {
        debugPrint('Channel auto download: ${file['mName']}: $e');
      }
    }
    return true;
  }
}
