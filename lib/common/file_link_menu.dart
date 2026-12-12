import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:retroshare/apiUtils/download_folder.dart';
import 'package:retroshare/common/finished_download.dart';
import 'package:retroshare/common/retroshare_links.dart';
import 'package:retroshare/provider/auth.dart';
import 'package:share_plus/share_plus.dart';

const _channel = MethodChannel('cc.retroshare.retroshare/image_export');

/// The RetroShare link of a file, as the desktop writes it.
String fileLink(String name, int size, String hash) =>
    'retroshare://file?name=${Uri.encodeComponent(name)}&size=$size&hash=$hash';

enum _FileAction { download, open, showFolder, copyLink, copyFile, share }

/// The menu of a file link of a chat, a room, a forum or a channel post, on
/// a long press: Download, Copy link, Share (the link) while the file is not
/// on the phone; Open, Show in file manager (Android), Copy link, Copy file,
/// Share (the file) once it is.
Future<void> showFileLinkMenu(
  BuildContext context, {
  required String name,
  required int size,
  required String hash,
  required String? path,
  required Future<void> Function() download,
  required Future<void> Function() open,
}) async {
  final file = path;
  final downloaded = file != null && File(file).existsSync();
  final action = await showModalBottomSheet<_FileAction>(
    context: context,
    builder: (sheetContext) {
      Widget item(_FileAction value, IconData icon, String text) => ListTile(
            leading: Icon(icon),
            title: Text(text),
            onTap: () => Navigator.pop(sheetContext, value),
          );
      return SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              title: Text(
                name,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontWeight: FontWeight.bold),
              ),
            ),
            if (downloaded)
              item(_FileAction.open, Icons.open_in_new, 'Open')
            else
              item(_FileAction.download, Icons.download, 'Download'),
            if (downloaded && Platform.isAndroid)
              item(
                _FileAction.showFolder,
                Icons.folder_open,
                'Show in file manager',
              ),
            item(_FileAction.copyLink, Icons.link, 'Copy link'),
            if (downloaded)
              item(_FileAction.copyFile, Icons.copy, 'Copy file'),
            item(_FileAction.share, Icons.share, 'Share'),
          ],
        ),
      );
    },
  );
  if (action == null || !context.mounted) return;
  final link = fileLink(name, size, hash);
  switch (action) {
    case _FileAction.download:
      await download();
    case _FileAction.open:
      await open();
    case _FileAction.showFolder:
      final messenger = ScaffoldMessenger.of(context);
      try {
        await _showInFileManager(context, file!);
      } catch (error) {
        debugPrint('Show in file manager: $error');
        messenger.showSnackBar(SnackBar(content: Text('Failed: $error')));
      }
    case _FileAction.copyLink:
      await copyRetroShareLink(link, title: name);
    case _FileAction.copyFile:
      await _copyFile(context, file!);
    case _FileAction.share:
      if (downloaded) {
        await shareDownloadedFile(file);
      } else {
        await SharePlus.instance.share(ShareParams(text: link));
      }
  }
}

/// Puts the file itself on the clipboard, to paste it in another app.
Future<void> _copyFile(BuildContext context, String path) async {
  final messenger = ScaffoldMessenger.of(context);
  String text;
  try {
    if (!Platform.isAndroid) throw MissingPluginException();
    await _channel.invokeMethod<void>('copyFile', {'path': path});
    text = 'File copied';
  } on MissingPluginException {
    text = 'Not available on this system yet';
  } on PlatformException catch (e) {
    text = 'Failed: ${e.message ?? e.code}';
  }
  messenger.showSnackBar(SnackBar(content: Text(text)));
}

/// Opens the phone's Files app on the folder of the downloaded file [path].
/// File managers do not see the app's own folder: a file there is first
/// moved, with the other downloads, to Download/<app name>, which also
/// becomes the download folder (as Preferences > Files does).
Future<void> _showInFileManager(BuildContext context, String path) async {
  final messenger = ScaffoldMessenger.of(context);
  void say(String text) =>
      messenger.showSnackBar(SnackBar(content: Text(text)));
  final token =
      Provider.of<AccountCredentials>(context, listen: false).authtoken;
  final folders = await readDownloadFolders(token);
  final phone = folders?.phone;
  if (folders == null || phone == null || token == null) {
    say('On this version of Android the downloads stay in the app: use '
        'Share or Copy file.');
    return;
  }

  var folder = File(path).parent.path;
  if (!sameFolder(folder, phone) && !folder.startsWith('$phone/')) {
    if (!context.mounted) return;
    final move = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Move the downloads?'),
        content: Text(
          "This file is in the app's own folder, which file managers cannot "
          'see. Move the downloads to ${folders.label(phone)}? New downloads '
          'will go there too (Preferences > Files).',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Move'),
          ),
        ],
      ),
    );
    if (move != true) return;
    // The folder of the downloads the file is in, its own or a parent one
    // (a downloaded folder).
    final source = folders.all.firstWhere(
      (f) => sameFolder(folder, f) || folder.startsWith('$f/'),
      orElse: () => folders.current,
    );
    if (!await setDownloadFolder(token, phone)) {
      say('The core refused ${folders.label(phone)}');
      return;
    }
    final entries = await downloadedEntries(source);
    final moved = await moveEntries(entries, phone);
    await downloadsChanged(token);
    say('$moved of ${entries.length} moved to ${folders.label(phone)}');
    final inside = folder.substring(source.length);
    folder = Directory('$phone$inside').existsSync() ? '$phone$inside' : phone;
  }

  final opened = await openInFilesApp(folder);
  debugPrint('Show in file manager: $folder -> $opened');
  if (opened == 'downloads') {
    say('Your file manager opened on Download: the file is in '
        '${folders.label(phone)}.');
  } else if (opened == null) {
    say('No file manager found on this phone.');
  }
}
