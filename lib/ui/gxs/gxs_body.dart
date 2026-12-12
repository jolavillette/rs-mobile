import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_html/flutter_html.dart';
import 'package:retroshare/common/retroshare_links.dart';

/// The rich text of a forum or channel post. Pictures embedded in the text
/// are shown; links, written as links or as plain addresses, open as in a
/// chat: a RetroShare link (forum, post, channel, room, identity) in the app,
/// a web address in the browser.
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
                return Image.memory(
                  base64Decode(src.split('base64,').last.trim()),
                  fit: BoxFit.contain,
                  gaplessPlayback: true,
                  errorBuilder: (context, error, stackTrace) =>
                      const Icon(Icons.broken_image),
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
