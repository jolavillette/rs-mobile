import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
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
  // "RhizoLink Updates", administered by morkitu.
  'org.rhizolink.app.debug': 'ab824ec58dde0e96fc0359bb39459ca8',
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
// The post of the last APK announced while the automatic updates are off.
const _announcedKey = 'app_update_announced_post';
// The APKs the updates asked the core for, one JSON object each: hash, name,
// version, and path once complete. Only these files are ever removed.
const _downloadedKey = 'app_update_downloaded_apks';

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
        abis: [for (final a in (info['abis'] as List?) ?? const []) '$a'],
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
  UpdateCheck(this.state, [this.update, this.latest = '']);
  final UpdateState state;

  /// The newer APK, when [state] is available.
  final AppUpdate? update;

  /// The version of the newest APK of this app in the channel; empty when
  /// there is none or the channel could not be read.
  final String latest;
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

/// Looks at the channel for an APK newer than the installed app. Follows
/// the channel first if needed.
Future<UpdateCheck> checkForUpdate(AuthToken token) async {
  final app = await InstalledApp.read();
  final channelId = _updateChannels[app?.packageName];
  if (app == null || channelId == null) {
    return UpdateCheck(UpdateState.unsupported);
  }
  await _removeInstalledUpdateApks(token, channelId, app.packageName);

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
  final metas =
      [
        for (final m in (summaries['summaries'] as List?) ?? const [])
          if (m is Map) m,
      ]..sort(
        (a, b) =>
            (_int(b['mPublishTs']) ?? 0).compareTo(_int(a['mPublishTs']) ?? 0),
      );
  if (metas.isEmpty) return UpdateCheck(UpdateState.upToDate);

  // The APKs of this app, newest post first. The channel also holds the
  // desktop packages (several posts per build), so the newest APK can be far
  // down: read the posts 20 at a time, newest first, until this app's APKs
  // show up (at most the 400 newest posts).
  final mine = <(Map, Map, String)>[];
  for (
    var start = 0;
    start < metas.length && start < 400 && mine.isEmpty;
    start += 20
  ) {
    final ids = [for (final m in metas.skip(start).take(20)) '${m['mMsgId']}'];
    final content = await rsApiCall(
      '/rsGxsChannels/getChannelContent',
      authToken: token,
      params: {'channelId': channelId, 'contentsIds': ids},
    );
    final posts =
        [
          for (final p in (content['posts'] as List?) ?? const [])
            if (p is Map) p,
        ]..sort(
          (a, b) => (_int((b['mMeta'] as Map?)?['mPublishTs']) ?? 0).compareTo(
            _int((a['mMeta'] as Map?)?['mPublishTs']) ?? 0,
          ),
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
      final version = header['version'] ?? '';
      if (file == null || version.isEmpty) continue;
      mine.add((post, file, version));
    }
  }
  if (mine.isEmpty) return UpdateCheck(UpdateState.upToDate);

  // The newest one is an update unless it is this very version. When this
  // version is in the channel, what was posted after it is newer, whenever
  // this phone installed it; when it is not (an APK from elsewhere), the
  // app's commit count, then the library's, decide.
  final (post, file, version) = mine.first;
  final bool newer;
  if (version == ownVersion) {
    newer = false;
  } else if (mine.any((m) => m.$3 == ownVersion)) {
    newer = true;
  } else {
    newer = _countsAbove(version, ownVersion);
  }
  if (!newer) return UpdateCheck(UpdateState.upToDate, null, version);

  final postMeta = post['mMeta'] as Map? ?? const {};
  return UpdateCheck(
    UpdateState.available,
    AppUpdate(
      postId: '${postMeta['mMsgId']}',
      title: '${postMeta['mMsgName'] ?? version}',
      version: version,
      fileName: '${file['mName']}',
      hash: '${file['mHash']}',
      size: _int(file['mSize']) ?? 0,
      publishTs: _int(postMeta['mPublishTs']) ?? 0,
    ),
    version,
  );
}

/// Removes the update APKs of this version and older once it is installed
/// (150 MB each, several builds a day); newer ones wait for the user's tap
/// and stay. Two kinds, never a file told by its name: the files
/// [downloadUpdate] asked the core for, and the files of the core's download
/// folder whose hash is an APK of this app posted in the updates channel
/// [channelId] (its auto download, a tap on the post). An APK of a chat, a
/// forum or another channel stays.
Future<void> _removeInstalledUpdateApks(
  AuthToken token,
  String channelId,
  String packageName,
) async {
  if (ownVersion.isEmpty) return;
  try {
    final prefs = await SharedPreferences.getInstance();
    final done = <String>{};
    for (final entry in _downloadedApks(prefs)) {
      final hash = '${entry['hash'] ?? ''}';
      if (_countsAbove('${entry['version'] ?? ''}', ownVersion)) continue;
      var path = '${entry['path'] ?? ''}';
      if (path.isEmpty) {
        // Not seen complete: the core says where it is, once complete.
        final info = await _fileDetails(token, hash);
        if (info == null) {
          done.add(hash);
          continue;
        }
        if (!_complete.contains(_int(info['downloadStatus']))) continue;
        path = _fullPath(info, '${entry['name'] ?? ''}');
      }
      final file = File(path);
      if (path.isEmpty || !file.existsSync()) {
        // Deleted or moved by the user since.
        done.add(hash);
        continue;
      }
      try {
        file.deleteSync();
        done.add(hash);
        debugPrint('App update: removed $path');
      } catch (e) {
        debugPrint('App update: cannot remove $path: $e');
      }
    }
    if (done.isNotEmpty) {
      await _setDownloadedApks(prefs, [
        for (final entry in _downloadedApks(prefs))
          if (!done.contains('${entry['hash'] ?? ''}')) entry,
      ]);
    }
  } catch (e) {
    debugPrint('App update: cleaning the downloaded APKs: $e');
  }

  try {
    final apks = await _channelApks(token, channelId, packageName);
    if (apks.isEmpty) return;
    final sizes = {for (final apk in apks.values) apk.size};
    final dir = (await rsApiCall(
      '/rsFiles/getDownloadDirectory',
      authToken: token,
    ))['retval'];
    if (dir is! String || dir.isEmpty || !Directory(dir).existsSync()) return;
    for (final entity in Directory(dir).listSync()) {
      // A file of the size of one of the channel's APKs is hashed (SHA-1,
      // the RetroShare file hash) and compared with the posts' hashes.
      if (entity is! File || !sizes.contains(entity.lengthSync())) continue;
      final apk = apks[await _hashOf(entity)];
      if (apk == null || _countsAbove(apk.version, ownVersion)) continue;
      try {
        entity.deleteSync();
        _hashes.remove(entity.path);
        debugPrint('App update: removed ${entity.path} (updates channel)');
      } catch (e) {
        debugPrint('App update: cannot remove ${entity.path}: $e');
      }
    }
  } catch (e) {
    debugPrint("App update: cleaning the channel's APKs: $e");
  }
}

/// The APKs of the posts of the updates channel, by post id. A post does
/// not change: each one is read once per run.
final Map<String, List<({String hash, String version, int size})>>
    _postApks = {};

/// The APKs of [packageName] posted in the channel [channelId] (its 400
/// newest posts), by hash, as the core gives the posts.
Future<Map<String, ({String version, int size})>> _channelApks(
  AuthToken token,
  String channelId,
  String packageName,
) async {
  final summaries = await rsApiCall(
    '/rsGxsChannels/getContentSummaries',
    authToken: token,
    params: {'channelId': channelId},
  );
  final metas =
      [
        for (final m in (summaries['summaries'] as List?) ?? const [])
          if (m is Map) m,
      ]..sort(
        (a, b) =>
            (_int(b['mPublishTs']) ?? 0).compareTo(_int(a['mPublishTs']) ?? 0),
      );
  final ids = [for (final m in metas.take(400)) '${m['mMsgId']}'];
  final unread = [
    for (final id in ids)
      if (!_postApks.containsKey(id)) id,
  ];
  for (var start = 0; start < unread.length; start += 20) {
    final content = await rsApiCall(
      '/rsGxsChannels/getChannelContent',
      authToken: token,
      params: {
        'channelId': channelId,
        'contentsIds': unread.skip(start).take(20).toList(),
      },
    );
    for (final post in (content['posts'] as List?) ?? const []) {
      if (post is! Map) continue;
      final id = '${(post['mMeta'] as Map?)?['mMsgId']}';
      final header = _header('${post['mMsg'] ?? ''}');
      final version = header['version'] ?? '';
      _postApks[id] = header['platform'] != 'android' ||
              header['package'] != packageName ||
              version.isEmpty
          ? const []
          : [
              for (final f in (post['mFiles'] as List?) ?? const [])
                if (f is Map && '${f['mName']}'.endsWith('.apk'))
                  (
                    hash: '${f['mHash']}'.toLowerCase(),
                    version: version,
                    size: _int(f['mSize']) ?? -1,
                  ),
            ];
    }
  }
  return {
    for (final id in ids)
      for (final apk in _postApks[id] ?? const [])
        apk.hash: (version: apk.version, size: apk.size),
  };
}

/// The SHA-1 of the files already hashed, by path, with the size and time
/// they had then.
final Map<String, ({int size, DateTime modified, String hash})> _hashes = {};

/// The SHA-1 of [file], in hexadecimal, computed out of the interface's
/// thread (150 MB take seconds), once per version of the file.
Future<String> _hashOf(File file) async {
  final stat = file.statSync();
  final known = _hashes[file.path];
  if (known != null &&
      known.size == stat.size &&
      known.modified == stat.modified) {
    return known.hash;
  }
  final path = file.path;
  final hash = await Isolate.run(
    () async => (await sha1.bind(File(path).openRead()).first).toString(),
  );
  _hashes[path] = (size: stat.size, modified: stat.modified, hash: hash);
  return hash;
}

List<Map<String, Object?>> _downloadedApks(SharedPreferences prefs) {
  final entries = <Map<String, Object?>>[];
  for (final text in prefs.getStringList(_downloadedKey) ?? const <String>[]) {
    try {
      final entry = jsonDecode(text);
      if (entry is Map<String, Object?>) entries.add(entry);
    } catch (e) {
      debugPrint('App update: unreadable downloaded APK entry: $e');
    }
  }
  return entries;
}

Future<void> _setDownloadedApks(
  SharedPreferences prefs,
  List<Map<String, Object?>> entries,
) =>
    prefs.setStringList(_downloadedKey, [
      for (final entry in entries) jsonEncode(entry),
    ]);

/// Notes that the updates asked the core for the APK of [update]; with
/// [path], where the complete file is.
Future<void> _noteDownloadedApk(AppUpdate update, {String? path}) async {
  final prefs = await SharedPreferences.getInstance();
  final entries = _downloadedApks(prefs);
  final entry = entries.where((e) => e['hash'] == update.hash).firstOrNull;
  if (entry == null) {
    // Only a file the updates asked for: the path alone is not enough.
    if (path != null) return;
    entries.add({
      'hash': update.hash,
      'name': update.fileName,
      'version': update.version,
    });
  } else if (path != null) {
    entry['path'] = path;
  } else {
    return;
  }
  await _setDownloadedApks(prefs, entries);
}

/// Whether version [a] ("<app commits>-g<commit> lib <lib commits>-g<commit>")
/// counts more commits than [b]: the app's first, then the library's. An
/// unreadable version is not newer.
bool _countsAbove(String a, String b) {
  final pattern = RegExp(r'^(\d+)-g\w+ lib (\d+)-g\w+$');
  final ma = pattern.firstMatch(a);
  final mb = pattern.firstMatch(b);
  if (ma == null) return false;
  if (mb == null) return true;
  final appA = int.parse(ma.group(1)!), appB = int.parse(mb.group(1)!);
  if (appA != appB) return appA > appB;
  return int.parse(ma.group(2)!) > int.parse(mb.group(2)!);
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
    } else {
      // This download is the updates' own: removed once installed.
      await _noteDownloadedApk(update);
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
        if (_complete.contains(status)) {
          await _noteDownloadedApk(update, path: path);
        }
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
  if (path.isEmpty ||
      path.endsWith(name) ||
      FileSystemEntity.isFileSync(path)) {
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
/// Hands the APK to Android's installer: done once the installer has it, not
/// once it is installed (the app is then replaced, or [installFailures] says
/// why not).
Future<void> installUpdate(String path) =>
    _platform.invokeMethod<void>('install', {'path': path});

final _installFailures = StreamController<String>.broadcast();
bool _installFailuresWired = false;

/// The installer's refusals and cancellations, with Android's message.
Stream<String> get installFailures {
  if (!_installFailuresWired) {
    _installFailuresWired = true;
    _platform.setMethodCallHandler((call) async {
      if (call.method == 'installFailed') {
        _installFailures.add(call.arguments as String? ?? '');
      }
    });
  }
  return _installFailures.stream;
}

const _autoKey = 'app_update_auto';

/// Whether the user turned the automatic updates on (off by default).
Future<bool> autoUpdatesOn() async =>
    (await SharedPreferences.getInstance()).getBool(_autoKey) ?? false;

Future<void> setAutoUpdates(bool on) async {
  await (await SharedPreferences.getInstance()).setBool(_autoKey, on);
  if (on) unawaited(AppUpdateWatch.checkNow());
}

/// Looks at the channel a minute after login and at each new post of the
/// channel, whether the automatic updates are on or not (a look costs
/// nothing, and the channel is followed from the first one on). With them
/// off, a newer APK is only announced, once per APK, by a notification that
/// opens Updates. With them on, the app also looks every hour, downloads a
/// newer APK, once per APK, and says so in a notification that opens
/// Updates. The user installs it there (Update, then a confirmation); the app
/// never installs by itself.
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
    unawaited(_posts?.cancel());
    _posts = GxsChanges.of(token).listen((change) {
      final channelId = _updateChannels[_packageName];
      if (change.kind == GxsContentKind.channels &&
          change.newPostId != null &&
          (channelId == null || change.groupId == channelId)) {
        _soon?.cancel();
        _soon = Timer(const Duration(seconds: 10), () => checkNow(always: true));
      }
    });
    if (_timer != null) return;
    _timer = Timer.periodic(const Duration(hours: 1), (_) => checkNow());
    // Once the login has settled.
    Timer(const Duration(minutes: 1), () => checkNow(always: true));
  }

  /// This app's id, read once the platform answered; null before.
  static String? _packageName;

  /// [always]: look even with the automatic updates off (after login and at
  /// a new post of the channel); then a newer APK is only announced.
  static Future<void> checkNow({bool always = false}) async {
    _packageName ??= (await InstalledApp.read())?.packageName;
    final token = _token;
    if (token == null || _running) return;
    final auto = await autoUpdatesOn();
    if (!auto && !always) return;
    _running = true;
    try {
      await requestGxsSync(token, [GxsContentKind.channels]);
      await Future<void>.delayed(const Duration(seconds: 30));
      final result = await checkForUpdate(token);
      final update = result.update;
      if (result.state != UpdateState.available || update == null) return;
      final prefs = await SharedPreferences.getInstance();
      if (!auto) {
        // Only said, once per APK: the user takes it from Updates.
        if (prefs.getString(_announcedKey) != update.postId) {
          await prefs.setString(_announcedKey, update.postId);
          await _notify(
            'Update: ${update.version} available',
            'A new version is in the channel of the updates: open Updates.',
          );
        }
        return;
      }
      if (prefs.getString(_attemptedKey) == update.postId) return;
      final app = await InstalledApp.read();
      if (app == null || !app.canInstall) {
        // Not marked as tried: once the user allows it, the next look
        // installs it. Said once per APK.
        if (prefs.getString(_askedKey) != update.postId) {
          await prefs.setString(_askedKey, update.postId);
          await _notify(
            'Update: ${update.version} available',
            'Android must allow this app to install apps: open Updates.',
          );
        }
        return;
      }
      await prefs.setString(_attemptedKey, update.postId);
      await downloadUpdate(token, update);
      // Installing closes the app: the user does it from Updates when he
      // wants. The notification only opens that page.
      await _notify(
        'Update: ${update.version} available',
        'Downloaded. Install it from Updates when you want.',
      );
    } catch (e) {
      debugPrint('App update: the look at the channel failed: $e');
    } finally {
      _running = false;
    }
  }

  static Future<void> _notify(String title, String body) =>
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
        payload: '/app_update',
      );
}
