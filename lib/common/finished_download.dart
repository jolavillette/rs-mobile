import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:retroshare_api_wrapper/retroshare.dart';
import 'package:share_plus/share_plus.dart';

/// The core's downloads directory, asked once.
String? _downloadDirectory;

/// The path of a finished download of [name] and [size] bytes, or null.
///
/// The core forgets a finished transfer after a while, and when it restarts
/// (each update of the app restarts it): the file then is only in its
/// downloads directory, under its name or "name (n).ext" when that name was
/// taken. Found there with the right size, it is complete; without this, a
/// chat or a channel offered to download it again and could not open it.
Future<String?> findFinishedDownload(
  AuthToken? token,
  String name,
  int size,
) async {
  if (token != null && _downloadDirectory == null) {
    try {
      final response = await rsApiCall(
        '/rsFiles/getDownloadDirectory',
        authToken: token,
      );
      final dir = response['retval'];
      if (dir is String && dir.isNotEmpty) _downloadDirectory = dir;
    } catch (error) {
      debugPrint('Downloads directory: $error');
    }
  }
  final dir = _downloadDirectory;
  if (dir == null || name.isEmpty) return null;
  final dot = name.lastIndexOf('.');
  final base = dot > 0 ? name.substring(0, dot) : name;
  final ext = dot > 0 ? name.substring(dot) : '';
  for (final candidate in [
    name,
    for (var n = 1; n <= 5; n++) '$base ($n)$ext',
  ]) {
    final file = File(dir.endsWith('/') ? '$dir$candidate' : '$dir/$candidate');
    if (file.existsSync() && file.lengthSync() == size) return file.path;
  }
  return null;
}

/// A finished file can be shared or saved elsewhere (Files, Drive...): it
/// sits in the app's own storage, which nothing else can see.
Future<void> shareDownloadedFile(String? path) async {
  if (path == null || !File(path).existsSync()) return;
  await SharePlus.instance.share(ShareParams(files: [XFile(path)]));
}
