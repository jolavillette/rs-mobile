import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

const _channel = MethodChannel('cc.retroshare.retroshare/image_export');

/// The menu of a picture shown in a chat, a room, a forum post or a channel
/// post: save it in the phone's pictures, or copy it to paste it elsewhere.
Future<void> showImageActions(BuildContext context, Uint8List bytes) async {
  final action = await showModalBottomSheet<String>(
    context: context,
    builder: (sheetContext) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ListTile(
            leading: const Icon(Icons.save_alt),
            title: const Text('Save to Pictures'),
            onTap: () => Navigator.pop(sheetContext, 'save'),
          ),
          ListTile(
            leading: const Icon(Icons.copy),
            title: const Text('Copy'),
            onTap: () => Navigator.pop(sheetContext, 'copy'),
          ),
        ],
      ),
    ),
  );
  if (action == null || !context.mounted) return;
  final messenger = ScaffoldMessenger.of(context);
  String text;
  try {
    if (!Platform.isAndroid) throw MissingPluginException();
    if (action == 'save') {
      final folder =
          await _channel.invokeMethod<String>('save', {'bytes': bytes});
      text = 'Picture saved in $folder';
    } else {
      await _channel.invokeMethod<void>('copy', {'bytes': bytes});
      text = 'Picture copied';
    }
  } on MissingPluginException {
    text = 'Not available on this system yet';
  } on PlatformException catch (e) {
    text = e.code == 'OLD_ANDROID'
        ? 'Saving pictures needs Android 10 or later'
        : 'Failed: ${e.message ?? e.code}';
  }
  messenger.showSnackBar(SnackBar(content: Text(text)));
}
