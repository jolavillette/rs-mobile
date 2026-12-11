import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_html/flutter_html.dart';
import 'package:retroshare/common/image_actions.dart';
import 'package:retroshare/common/retroshare_links.dart';
import 'package:retroshare/ui/room/message_delegate.dart'
    show FileAttachmentWidget, FullScreenPictureViewer;

/// The rich text of a forum or channel post. Pictures embedded in the text
/// are shown; links, written as links or as plain addresses, open as in a
/// chat: a RetroShare link (forum, post, channel, room, identity) in the app,
/// a web address in the browser. A tap on a picture shows it full screen, a
/// long press saves or copies it. A file link is drawn as in a chat: a tap
/// downloads or opens the file, a long press gives its menu; another
/// RetroShare link opens on a tap and gives Open, Copy, Share on a long
/// press.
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
          MatcherExtension(
            matcher: (context) =>
                context.elementName == 'a' &&
                _fileLink(context.attributes['href']) != null,
            builder: (context) {
              final (name, size, hash) =
                  _fileLink(context.attributes['href'])!;
              return FileAttachmentWidget(
                name: name,
                size: size,
                hash: hash,
                isIncoming: true,
              );
            },
          ),
          MatcherExtension(
            matcher: (context) =>
                context.elementName == 'a' &&
                isPageRetroShareLink(context.attributes['href']),
            builder: (extension) {
              final href = extension.attributes['href']!;
              final text = extension.element?.text.trim() ?? '';
              return GestureDetector(
                onTap: () => openMessageLink(context, href),
                onLongPress: () => showRetroShareLinkMenu(context, href),
                child: Text(
                  text.isEmpty ? href : text,
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.primary,
                    decoration: TextDecoration.underline,
                  ),
                ),
              );
            },
          ),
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

/// The name, size and hash of a RetroShare file link, or null.
(String, int, String)? _fileLink(String? href) {
  if (href == null) return null;
  final uri = Uri.tryParse(href.trim().replaceAll('&amp;', '&'));
  if (uri == null ||
      uri.scheme.toLowerCase() != 'retroshare' ||
      !{'file', 'extra'}.contains(uri.host.toLowerCase())) {
    return null;
  }
  final hash = uri.queryParameters['hash'] ?? '';
  if (hash.isEmpty) return null;
  return (
    uri.queryParameters['name'] ?? 'Unknown file',
    int.tryParse(uri.queryParameters['size'] ?? '') ?? 0,
    hash,
  );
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
