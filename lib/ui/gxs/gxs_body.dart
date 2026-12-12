import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_html/flutter_html.dart';
import 'package:retroshare/common/image_actions.dart';
import 'package:retroshare/common/retroshare_links.dart';
import 'package:retroshare/ui/room/message_delegate.dart'
    show FullScreenPictureViewer;

/// The rich text of a forum or channel post. Pictures embedded in the text
/// are shown; links, written as links or as plain addresses, open as in a
/// chat: a RetroShare link (forum, post, channel, room, identity) in the app,
/// a web address in the browser. A tap on a picture shows it full screen, a
/// long press saves or copies it.
class GxsBody extends StatelessWidget {
  const GxsBody(this.html, {super.key});

  final String html;

  @override
  Widget build(BuildContext context) {
    return SelectionArea(
      child: Html(
        data: linkifyHtml(html),
        shrinkWrap: true,
        onLinkTap: (url, attributes, element) {
          if (url != null) openMessageLink(context, url);
        },
        extensions: [
          TagExtension(
            tagsToExtend: {'img'},
            builder: (extensionContext) {
              final src = extensionContext.attributes['src'];
              if (src == null || !src.contains('base64,')) {
                return const SizedBox.shrink();
              }
              try {
                return GxsPicture(
                  base64Decode(src.split('base64,').last.trim()),
                );
              } on FormatException {
                return const Icon(Icons.broken_image);
              }
            },
          ),
        ],
      ),
    );
  }
}

/// A picture of a forum or channel post: full screen on a tap, save or copy
/// on a long press.
class GxsPicture extends StatelessWidget {
  const GxsPicture(this.bytes, {super.key, this.hideWhenBroken = false});

  final Uint8List bytes;

  /// Nothing instead of the broken picture icon when the bytes are no picture.
  final bool hideWhenBroken;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: () => Navigator.push(
        context,
        MaterialPageRoute(
          builder: (context) => FullScreenPictureViewer(imageBytes: bytes),
        ),
      ),
      onLongPress: () => showImageActions(context, bytes),
      child: Image.memory(
        bytes,
        fit: BoxFit.contain,
        gaplessPlayback: true,
        errorBuilder: (context, error, stackTrace) => hideWhenBroken
            ? const SizedBox.shrink()
            : const Icon(Icons.broken_image),
      ),
    );
  }
}
