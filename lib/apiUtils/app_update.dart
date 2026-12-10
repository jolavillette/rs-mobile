import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:retroshare/apiUtils/gxs_changes.dart';
import 'package:retroshare/apiUtils/gxs_content.dart';
import 'package:retroshare/apiUtils/gxs_sync.dart';
import 'package:retroshare/common/notifications.dart';
import 'package:retroshare_api_wrapper/retroshare.dart';
import 'package:shared_preferences/shared_preferences.dart';

// The app updates itself from a RetroShare channel.
//
// Each new APK of the app is posted in the channel "RhizoLink Updates"
// (local/tools/mobile/publish-apk-to-channel.sh on the node that builds it).
// A post starts with "key: value" lines that the apps read:
//   platform: android
//   package: <application id>
//   abi: <arm64-v8a, ...>
//   version: <app commits>-g<commit> lib <lib commits>-g<commit>
// and carries the APK. Posts of other platforms or packages are ignored.
//
// The app follows the channel. With "Automatic updates" on, it looks at its
// newest posts after login, at each new post and every hour, and installs a
// newer APK; otherwise Preferences > About > Updates does it. The download goes
// through RetroShare like any file of a channel post, then Android's
// installer takes the APK: Android refuses an APK that is not signed with
// the key of the installed app, whatever the channel holds.

/// The channel of each application id that updates itself. An app whose id
/// is not here (CLWS, a build made elsewhere) has no updates.
const Map<String, String> _updateChannels = {
  'org.rhizolink.app.debug': 'fe9afd853638806329e7615c975f7095',
};

/// The version of this build, as the posts write it; empty for a build made
/// without the build script.
const String _appGit = String.fromEnvironment('RS_MOBILE_GIT');
const String _libGit = String.fromEnvironment('RS_LIB_GIT');
String get ownVersion =>
    _appGit.isEmpty || _libGit.isEmpty ? '' : '$_appGit lib $_libGit';

const _platform = MethodChannel('cc.retroshare.retroshare/update');

// RS_FILE_HINTS_EXTRA | LOCAL | REMOTE | DOWNLOAD | UPLOAD.
const int _everywhere = 62;
// RS_FILE_REQ_ANONYMOUS_ROUTING: the sources are found through tunnels.
const int _anonymousRouting = 0x40;
// FT_STATE_* of the core.
const Set<int> _complete = {1, 4};
const Set<int> _failed = {0};
// GXS_SERV::GROUP_SUBSCRIBE_SUBSCRIBED.
const int _subscribed = 0x04;

const _attemptedKey = 'app_update_attempted_post';
const _askedKey = 'app_update_asked_permission_post';

/// The Android notification channel of the updates; AppUpdate.kt uses it too
/// for the notification that follows an update.
const updateNotificationChannel = 'app_updates';
const _notificationId = 0x5550;

/// What the platform says of the installed app.
class InstalledApp {
  InstalledApp({
    required this.packageName,
    required this.lastUpdateTime,
    required this.abis,
    required this.canInstall,
  });

  final String packageName;

  /// When the installed APK was installed, in seconds since the epoch.
  final int lastUpdateTime;
  final List<String> abis;

  /// Whether the user allowed this app to install apps.
  final bool canInstall;

  static Future<InstalledApp?> read() async {
    if (kIsWeb || !Platform.isAndroid) return null;
    try {
      final info = await _platform.invokeMapMethod<String, Object?>(
        'packageInfo',
      );
      if (info == null) return null;
      return InstalledApp(
        packageName: '${info['packageName'] ?? ''}',
        lastUpdateTime: (_int(info['lastUpdateTime']) ?? 0) ~/ 1000,
        abis: [
          for (final a in (info['abis'] as List?) ?? const []) '$a',
        ],
        canInstall: info['canInstall'] == true,
      );
    } catch (e) {
      debugPrint('App update: cannot read the installed app: $e');
      return null;
    }
  }
}

/// A newer APK posted in the channel.
class AppUpdate {
  AppUpdate({
    required this.postId,
    required this.title,
    required this.version,
    required this.fileName,
    required this.hash,
    required this.size,
    required this.publishTs,
  });

  final String postId;
  final String title;
  final String version;
  final String fileName;
  final String hash;
  final int size;
  final int publishTs;

  String get sizeText => '${(size / (1024 * 1024)).toStringAsFixed(0)} MB';
}

/// Where a check left things, for the update screen.
enum UpdateState {
  /// This app has no update channel, or the platform cannot install.
  unsupported,

  /// The channel has not reached this node yet (Channels off, or no friend
  /// that has it connected yet).
  channelMissing,
  upToDate,
  available,
}

class UpdateCheck {
  UpdateCheck(this.state, [this.update]);
  final UpdateState state;
  final AppUpdate? update;
}

int? _int(Object? value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value);
  if (value is Map) return _int(value['xint64'] ?? value['xstr64']);
  return null;
}

bool _ok(Object? retval) => retval == true || retval == 1;

/// The "key: value" lines at the head of a post. The desktop may have
/// wrapped the text in HTML: tags are dropped first.
Map<String, String> _header(String body) {
  final text = body
      .replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), '\n')
      .replaceAll(RegExp('</p>', caseSensitive: false), '\n')
      .replaceAll(RegExp('<[^>]*>'), '');
  final header = <String, String>{};
  for (final line in text.split('\n')) {
    final match = RegExp(r'^\s*([a-z]+):\s*(.*?)\s*$').firstMatch(line);
    if (match != null) header[match.group(1)!] = match.group(2)!;
  }
  return header;
}

const _lastStateKey = 'app_update_last_state';
const _lastTitleKey = 'app_update_last_title';

/// Looks at the channel for an APK newer than the installed app, and
/// remembers what it found for [lastCheckSummary]. Follows the channel first
/// if needed.
Future<UpdateCheck> checkForUpdate(AuthToken token) async {
  final prefs = await SharedPreferences.getInstance();
  Future<void> remember(String state, String title) async {
    await prefs.setString(_lastStateKey, state);
    await prefs.setString(_lastTitleKey, title);
  }

  try {
    final result = await _checkForUpdate(token);
    await remember(result.state.name, result.update?.version ?? '');
    return result;
  } catch (e) {
    await remember('error', '');
    rethrow;
  }
}

/// The installed version and, when the last look at the channel found a
/// newer one, that one: the lines of the About page.
Future<String> lastCheckSummary() async {
  final prefs = await SharedPreferences.getInstance();
  final installed = 'Installed: ${ownVersion.isEmpty ? 'unknown' : ownVersion}';
  final available = prefs.getString(_lastStateKey) == 'available'
      ? prefs.getString(_lastTitleKey) ?? ''
      : '';
  final lines = [
    'Source: channel RhizoLink Updates',
    installed,
    if (available.isNotEmpty) 'Available: $available',
  ];
  return lines.join('\n');
}

Future<UpdateCheck> _checkForUpdate(AuthToken token) async {
  final app = await InstalledApp.read();
  final channelId = _updateChannels[app?.packageName];
  if (app == null || channelId == null) {
    return UpdateCheck(UpdateState.unsupported);
  }

  final info = await rsApiCall(
    '/rsGxsChannels/getChannelsInfo',
    authToken: token,
    params: {
      'chanIds': [channelId],
    },
  );
  final channels = info['channelsInfo'];
  if (!_ok(info['retval']) || channels is! List || channels.isEmpty) {
    return UpdateCheck(UpdateState.channelMissing);
  }
  final meta = (channels.first as Map)['mMeta'] as Map? ?? const {};
  if ((_int(meta['mSubscribeFlags']) ?? 0) & _subscribed == 0) {
    await rsApiCall(
      '/rsGxsChannels/subscribeToChannel',
      authToken: token,
      params: {'channelId': channelId, 'subscribe': true},
    );
  }

  final summaries = await rsApiCall(
    '/rsGxsChannels/getContentSummaries',
    authToken: token,
    params: {'channelId': channelId},
  );
  final metas = [
    for (final m in (summaries['summaries'] as List?) ?? const [])
      if (m is Map) m,
  ]..sort(
      (a, b) => (_int(b['mPublishTs']) ?? 0).compareTo(_int(a['mPublishTs']) ?? 0),
    );
  // The newest posts only: the channel also holds other platforms.
  final ids = [for (final m in metas.take(20)) '${m['mMsgId']}'];
  if (ids.isEmpty) return UpdateCheck(UpdateState.upToDate);

  final content = await rsApiCall(
    '/rsGxsChannels/getChannelContent',
    authToken: token,
    params: {'channelId': channelId, 'contentsIds': ids},
  );
  final posts = [
    for (final p in (content['posts'] as List?) ?? const [])
      if (p is Map) p,
  ]..sort(
      (a, b) => (_int((b['mMeta'] as Map?)?['mPublishTs']) ?? 0)
          .compareTo(_int((a['mMeta'] as Map?)?['mPublishTs']) ?? 0),
    );

  for (final post in posts) {
    final header = _header('${post['mMsg'] ?? ''}');
    if (header['platform'] != 'android' ||
        header['package'] != app.packageName ||
        !app.abis.contains(header['abi'])) {
      continue;
    }
    final file = [
      for (final f in (post['mFiles'] as List?) ?? const [])
        if (f is Map && '${f['mName']}'.endsWith('.apk')) f,
    ].firstOrNull;
    if (file == null) continue;

    // The newest APK of this app decides: the same version as installed,
    // or one older than the installed APK, means no update.
    final postMeta = post['mMeta'] as Map? ?? const {};
    final publishTs = _int(postMeta['mPublishTs']) ?? 0;
    final version = header['version'] ?? '';
    if (version.isEmpty ||
        version == ownVersion ||
        publishTs <= app.lastUpdateTime) {
      return UpdateCheck(UpdateState.upToDate);
    }
    return UpdateCheck(
      UpdateState.available,
      AppUpdate(
        postId: '${postMeta['mMsgId']}',
        title: '${postMeta['mMsgName'] ?? version}',
        version: version,
        fileName: '${file['mName']}',
        hash: '${file['mHash']}',
        size: _int(file['mSize']) ?? 0,
        publishTs: publishTs,
      ),
    );
  }
  return UpdateCheck(UpdateState.upToDate);
}

/// Download progress: null until the core knows the file, then 0 to 1.
typedef DownloadProgress = void Function(double? fraction);

/// Downloads the APK of an update through RetroShare and returns its path
/// once complete. Asking again for a file the core has continues it.
Future<String> downloadUpdate(
  AuthToken token,
  AppUpdate update, {
  DownloadProgress? onProgress,
  Duration timeout = const Duration(hours: 2),
}) async {
  final known = await _fileDetails(token, update.hash);
  if (known == null || _failed.contains(_int(known['downloadStatus']))) {
    final response = await rsApiCall(
      '/rsFiles/FileRequest',
      authToken: token,
      params: {
        'fileName': update.fileName,
        'hash': update.hash,
        'size': {'xstr64': '${update.size}', 'xint64': update.size},
        'destPath': '',
        'flags': _anonymousRouting,
        'srcIds': <String>[],
      },
    );
    if (!_ok(response['retval'])) {
      // The core also says no for a file it already has.
      final again = await _fileDetails(token, update.hash);
      if (again == null) throw Exception('the core refused the download');
    }
  }

  final end = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(end)) {
    final info = await _fileDetails(token, update.hash);
    if (info != null) {
      final status = _int(info['downloadStatus']) ?? 0;
      final path = _fullPath(info, update.fileName);
      if (_complete.contains(status) ||
          (status == 0 && path.isNotEmpty && File(path).existsSync())) {
        onProgress?.call(1);
        return path;
      }
      final size = _int(info['size']) ?? update.size;
      onProgress?.call(size > 0 ? (_int(info['transfered']) ?? 0) / size : 0);
    } else {
      onProgress?.call(null);
    }
    await Future<void>.delayed(const Duration(seconds: 2));
  }
  throw TimeoutException('the download did not end');
}

Future<Map?> _fileDetails(AuthToken token, String hash) async {
  try {
    final response = await rsApiCall(
      '/rsFiles/FileDetails',
      authToken: token,
      params: {'hash': hash, 'hintflags': _everywhere},
    );
    final info = response['info'];
    return _ok(response['retval']) && info is Map ? info : null;
  } catch (e) {
    debugPrint('App update: file details: $e');
    return null;
  }
}

/// The core gives the directory of a file being downloaded and the full
/// path of a complete one.
String _fullPath(Map info, String name) {
  final path = info['path'] is String ? info['path'] as String : '';
  // A complete file has its full path, whose name may differ from the one
  // asked for ("name (1).ext" when a file of that name was there).
  if (path.isEmpty || path.endsWith(name) || FileSystemEntity.isFileSync(path)) {
    return path;
  }
  return path.endsWith('/') ? '$path$name' : '$path/$name';
}

/// Whether Android lets this app install apps; if not, opens the page where
/// the user allows it.
Future<bool> ensureCanInstall() async {
  final app = await InstalledApp.read();
  if (app == null) return false;
  if (app.canInstall) return true;
  await _platform.invokeMethod<void>('openInstallSettings');
  return false;
}

/// Hands the APK to Android's installer. Android asks the user to confirm,
/// unless it lets this app update itself silently (Android 12 and later,
/// once this app installed itself). The app stops when the new version
/// replaces it.
Future<void> installUpdate(String path) =>
    _platform.invokeMethod<void>('install', {'path': path});

const _autoKey = 'app_update_auto';

/// Whether the user turned the automatic updates on (off by default).
Future<bool> autoUpdatesOn() async =>
    (await SharedPreferences.getInstance()).getBool(_autoKey) ?? false;

Future<void> setAutoUpdates(bool on) async {
  await (await SharedPreferences.getInstance()).setBool(_autoKey, on);
  if (on) unawaited(AppUpdateWatch.checkNow());
}

/// With the automatic updates on: looks at the channel a minute after login,
/// at each new post of the channel and every hour while the app runs,
/// downloads a newer APK and, once the user taps the notification that
/// says so, hands it to
/// Android's installer, once per APK. Android installs it without a word
/// when it lets the app update itself; otherwise AppUpdate.kt shows a
/// notification that opens its confirmation.
class AppUpdateWatch {
  AppUpdateWatch._();

  static Timer? _timer;
  static AuthToken? _token;
  static bool _running = false;
  static StreamSubscription<GxsChange>? _posts;
  static Timer? _soon;

  static void start(AuthToken token) {
    _token = token;
    // A new post in the channel of the updates is looked at at once (a few
    // seconds later, when the whole post is stored); the timer only catches
    // what the events missed.
    final channelId = _updateChannels[_packageName];
    unawaited(_posts?.cancel());
    _posts = GxsChanges.of(token).listen((change) {
      if (change.kind == GxsContentKind.channels &&
          change.newPostId != null &&
          (channelId == null || change.groupId == channelId)) {
        _soon?.cancel();
        _soon = Timer(const Duration(seconds: 10), checkNow);
      }
    });
    if (_timer != null) return;
    _timer = Timer.periodic(const Duration(hours: 1), (_) => checkNow());
    // Once the login has settled.
    Timer(const Duration(minutes: 1), checkNow);
  }

  /// This app's id, read once the platform answered; null before.
  static String? _packageName;

  static Future<void> checkNow() async {
    _packageName ??= (await InstalledApp.read())?.packageName;
    final token = _token;
    if (token == null || _running || !await autoUpdatesOn()) return;
    _running = true;
    try {
      await requestGxsSync(token, [GxsContentKind.channels]);
      await Future<void>.delayed(const Duration(seconds: 30));
      final result = await checkForUpdate(token);
      final update = result.update;
      if (result.state != UpdateState.available || update == null) return;
      final prefs = await SharedPreferences.getInstance();
      if (prefs.getString(_attemptedKey) == update.postId) return;
      final app = await InstalledApp.read();
      if (app == null || !app.canInstall) {
        // Not marked as tried: once the user allows it, the next look
        // installs it. Said once per APK.
        if (prefs.getString(_askedKey) != update.postId) {
          await prefs.setString(_askedKey, update.postId);
          await _notify(
            '${update.version} available',
            'Android must allow this app to install apps: tap, then Install.',
          );
        }
        return;
      }
      await prefs.setString(_attemptedKey, update.postId);
      await downloadUpdate(token, update);
      // Installing closes the app: the user says when.
      await _notify(
        '${update.version} ready',
        'Downloaded. Tap to install it now: the app closes for the update.',
        payload: '/app_update_install',
      );
    } catch (e) {
      debugPrint('App update: automatic update failed: $e');
    } finally {
      _running = false;
    }
  }

  static Future<void> _notify(
    String title,
    String body, {
    String payload = '/app_update',
  }) =>
      flutterLocalNotificationsPlugin.show(
        id: _notificationId,
        title: title,
        body: body,
        notificationDetails: const NotificationDetails(
          android: AndroidNotificationDetails(
            updateNotificationChannel,
            'App updates',
            channelDescription: 'New versions of the app',
          ),
        ),
        payload: payload,
      );
}
