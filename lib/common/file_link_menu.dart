import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:retroshare/common/finished_download.dart';
import 'package:retroshare/common/retroshare_links.dart';
import 'package:share_plus/share_plus.dart';

const _channel = MethodChannel('cc.retroshare.retroshare/image_export');

/// The RetroShare link of a file, as the desktop writes it.
String fileLink(String name, int size, String hash) =>
    'retroshare://file?name=${Uri.encodeComponent(name)}&size=$size&hash=$hash';

enum _FileAction { download, open, copyLink, copyFile, share }

/// The menu of a file link of a chat, a room, a forum or a channel post, on
/// a long press: Download, Copy link, Share (the link) while the file is not
/// on the phone; Open, Copy link, Copy file, Share (the file) once it is.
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
