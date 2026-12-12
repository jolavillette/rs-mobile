import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:retroshare_api_wrapper/retroshare.dart';

const _channel = MethodChannel('cc.retroshare.retroshare/download_folder');

/// Where finished downloads go: the core's downloads directory, which
/// Preferences > Files sets to the app's own storage or to the phone's
/// Download/<app name> folder.
class DownloadFolders {
  const DownloadFolders({
    required this.current,
    required this.app,
    this.phone,
  });

  /// The core's downloads directory now.
  final String current;

  /// The core's default one, in the app's own storage: nothing else sees it.
  final String app;

  /// Download/<app name>, seen by the phone's Files app (Android 11 or
  /// later), else null.
  final String? phone;

  bool get inPhoneFolder => phone != null && sameFolder(current, phone!);

  /// Every folder where finished downloads may be, the current one first.
  List<String> get all => [
        current,
        if (!sameFolder(app, current)) app,
        if (phone != null && !sameFolder(phone!, current)) phone!,
      ];

  /// A short name of [folder] for the user.
  String label(String folder) => phone != null && sameFolder(folder, phone!)
      ? 'Download/${phone!.split('/').last}'
      : sameFolder(folder, app)
          ? 'In the app'
          : folder;
}

String _trim(String path) =>
    path.length > 1 && path.endsWith('/') ? path.substring(0, path.length - 1) : path;

bool sameFolder(String a, String b) => _trim(a) == _trim(b);

DownloadFolders? _cached;

/// The download folders, asked to the core once, again after a change.
Future<DownloadFolders?> readDownloadFolders(AuthToken? token) async {
  final cached = _cached;
  if (cached != null) return cached;
  if (token == null) return null;
  try {
    final current = (await rsApiCall(
      '/rsFiles/getDownloadDirectory',
      authToken: token,
    ))['retval'];
    if (current is! String || current.isEmpty) return null;
    final partials = (await rsApiCall(
      '/rsFiles/getPartialsDirectory',
      authToken: token,
    ))['retval'];
    // The core's default: Downloads beside Partials in the node's directory.
    var app = current;
    if (partials is String && partials.isNotEmpty) {
      app = '${File(_trim(partials)).parent.path}/Downloads';
    }
    String? phone;
    if (Platform.isAndroid) {
      try {
        phone = await _channel.invokeMethod<String>('publicFolder');
      } on MissingPluginException {
        phone = null;
      }
    }
    return _cached = DownloadFolders(
      current: _trim(current),
      app: _trim(app),
      phone: phone == null ? null : _trim(phone),
    );
  } catch (error) {
    debugPrint('Download folders: $error');
    return null;
  }
}

/// Opens the phone's Files app on [folder], a folder of the shared storage:
/// 'folder' when it opened there, 'downloads' when only the Downloads view
/// did, null when nothing did.
Future<String?> openInFilesApp(String folder) async {
  if (!Platform.isAndroid) return null;
  try {
    return await _channel.invokeMethod<String>('openFolder', {'path': folder});
  } on MissingPluginException {
    return null;
  } on PlatformException catch (error) {
    debugPrint('Open $folder: ${error.message}');
    return null;
  }
}

/// The core puts the next finished downloads in [folder].
Future<bool> setDownloadFolder(AuthToken token, String folder) async {
  try {
    await Directory(folder).create(recursive: true);
  } catch (error) {
    debugPrint('Download folder $folder: $error');
  }
  final response = await rsApiCall(
    '/rsFiles/setDownloadDirectory',
    authToken: token,
    params: {'path': folder},
  );
  _cached = null;
  return response['retval'] == true;
}

/// A finished download: a file, or a folder of files.
class DownloadedEntry {
  const DownloadedEntry(this.entity, this.size, this.modified);

  final FileSystemEntity entity;
  final int size;
  final DateTime modified;

  String get name => entity.path.split('/').last;
  bool get isFolder => entity is Directory;
}

/// What [folder] holds, the newest first.
Future<List<DownloadedEntry>> downloadedEntries(String folder) async {
  final dir = Directory(folder);
  final entries = <DownloadedEntry>[];
  try {
    if (!dir.existsSync()) return entries;
    await for (final entity in dir.list(followLinks: false)) {
      if (entity.path.split('/').last.startsWith('.')) continue;
      final stat = entity.statSync();
      var size = stat.size;
      if (entity is Directory) {
        size = 0;
        await for (final inner
            in entity.list(recursive: true, followLinks: false)) {
          if (inner is File) size += await inner.length();
        }
      }
      entries.add(DownloadedEntry(entity, size, stat.modified));
    }
  } catch (error) {
    debugPrint('Downloads in $folder: $error');
  }
  entries.sort((a, b) => b.modified.compareTo(a.modified));
  return entries;
}

/// The place for [entry] in [folder]: its name, or "name (n).ext" when that
/// name is taken; null when the same file is already there.
Future<String?> _placeIn(String folder, DownloadedEntry entry) async {
  final name = entry.name;
  final dot = entry.isFolder ? -1 : name.lastIndexOf('.');
  final base = dot > 0 ? name.substring(0, dot) : name;
  final ext = dot > 0 ? name.substring(dot) : '';
  for (var n = 0; n < 100; n++) {
    final path = '$folder/${n == 0 ? name : '$base ($n)$ext'}';
    final type = FileSystemEntity.typeSync(path, followLinks: false);
    if (type == FileSystemEntityType.notFound) return path;
    if (n == 0 && !entry.isFolder && type == FileSystemEntityType.file) {
      if (File(path).lengthSync() == entry.size) return null;
    }
  }
  throw FileSystemException('No free name', '$folder/$name');
}

Future<void> _copy(FileSystemEntity from, String to) async {
  if (from is File) {
    await from.copy(to);
    return;
  }
  await Directory(to).create(recursive: true);
  await for (final inner in (from as Directory).list(followLinks: false)) {
    await _copy(inner, '$to/${inner.path.split('/').last}');
  }
}

/// Moves [entries] into [folder]; returns how many were moved. The app's
/// storage and the phone's folder are two file systems: a rename fails
/// between them, the entry is then copied and deleted.
Future<int> moveEntries(List<DownloadedEntry> entries, String folder) async {
  await Directory(folder).create(recursive: true);
  var moved = 0;
  for (final entry in entries) {
    try {
      final target = await _placeIn(folder, entry);
      if (target != null) {
        try {
          await entry.entity.rename(target);
          moved++;
          continue;
        } on FileSystemException {
          await _copy(entry.entity, target);
        }
      }
      await entry.entity.delete(recursive: true);
      moved++;
    } catch (error) {
      debugPrint('Move ${entry.entity.path}: $error');
    }
  }
  return moved;
}

/// After files were deleted or moved: the core forgets its finished
/// transfers (it refuses to download again a file it still lists as
/// complete) and reads its shared folders again.
Future<void> downloadsChanged(AuthToken token) async {
  for (final call in [
    () => rsApiCall('/rsFiles/FileClearCompleted', authToken: token),
    () => rsApiCall(
          '/rsFiles/ForceDirectoryCheck',
          authToken: token,
          params: {'add_safe_delay': false},
        ),
  ]) {
    try {
      await call();
    } catch (error) {
      debugPrint('Downloads changed: $error');
    }
  }
}
