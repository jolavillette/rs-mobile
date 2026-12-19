import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_html/flutter_html.dart';
import 'package:fluttertoast/fluttertoast.dart';
import 'package:image_gallery_saver_plus/image_gallery_saver_plus.dart';
import 'package:open_filex/open_filex.dart';
import 'package:provider/provider.dart';
import 'package:retroshare/common/chat_receipts.dart';
import 'package:retroshare/common/file_link_menu.dart';
import 'package:retroshare/common/finished_download.dart';
import 'package:retroshare/common/image_actions.dart';
import 'package:retroshare/common/nickname_color.dart';
import 'package:retroshare/common/retroshare_links.dart';
import 'package:retroshare/provider/room.dart';
import 'package:retroshare/ui/room/voice_message_widget.dart';
import 'package:retroshare_api_wrapper/retroshare.dart';
import 'package:video_player/video_player.dart';
import 'package:retroshare/common/rs_tokens.dart';

enum BubbleStyle { bubble, compact }

int emojiOnlyMessageCount(String message) {
  final content = message.trim();
  if (content.isEmpty || content.contains('<') || content.contains('>')) {
    return 0;
  }

  var count = 0;
  for (final character in content.characters) {
    if (character.trim().isEmpty) continue;
    if (!_isEmojiCharacter(character)) return 0;
    count++;
  }
  return count;
}

bool _isEmojiCharacter(String character) {
  var hasEmojiBase = false;
  for (final rune in character.runes) {
    if ((rune >= 0x1F000 && rune <= 0x1FAFF) ||
        (rune >= 0x2600 && rune <= 0x27BF) ||
        (rune >= 0x2300 && rune <= 0x23FF) ||
        rune == 0x00A9 ||
        rune == 0x00AE ||
        rune == 0x2122 ||
        rune == 0x3030 ||
        rune == 0x303D ||
        rune == 0x3297 ||
        rune == 0x3299) {
      hasEmojiBase = true;
      continue;
    }

    final isEmojiComponent = rune == 0x200D ||
        rune == 0x20E3 ||
        (rune >= 0xFE00 && rune <= 0xFE0F) ||
        (rune >= 0xE0020 && rune <= 0xE007F) ||
        (rune >= 0x1F3FB && rune <= 0x1F3FF) ||
        (rune >= 0x30 && rune <= 0x39) ||
        rune == 0x23 ||
        rune == 0x2A;
    if (!isEmojiComponent) return false;
  }
  return hasEmojiBase || character.runes.contains(0x20E3);
}

double? emojiOnlyMessageFontSize(String message) {
  switch (emojiOnlyMessageCount(message)) {
    case 1:
      return 96;
    case 2:
      return 64;
    case 3:
      return 52;
    case 4:
      return 44;
    case 5:
      return 38;
    default:
      return emojiOnlyMessageCount(message) > 5 ? 28 : null;
  }
}

class MessageDelegate extends StatelessWidget {
  const MessageDelegate({
    super.key,
    required this.data,
    required this.bubbleTitle,
    this.style = BubbleStyle.bubble,
    this.colourByAuthor = false,
    this.onQuote,
  });

  final String bubbleTitle;
  final ChatMessage data;
  final BubbleStyle style;

  /// In a chat room: the others' bubbles and names take the colour of their
  /// nickname, as the desktop colours the nicknames, instead of one colour
  /// for all of them.
  final bool colourByAuthor;

  /// Called with the selected text when the user picks Quote in the menu of
  /// a selection; no Quote entry without it.
  final void Function(String text)? onQuote;

  @override
  Widget build(BuildContext context) {
    // The time the author sent it, as on the desktop: a line a friend kept
    // while the phone slept arrives minutes or hours later, and showed the
    // time of its arrival. A send time ahead of the arrival (a wrong clock
    // on the author's side) falls back on the arrival.
    final sent = data.sendTime ?? 0;
    final received = data.recvTime ?? 0;
    final shown = sent > 0 && (received == 0 || sent <= received + 600)
        ? sent
        : received;
    final timeStampMillis = shown * 1000;
    final messageTime = DateTime.fromMillisecondsSinceEpoch(timeStampMillis);
    final formattedTime =
        '${messageTime.hour.toString().padLeft(2, '0')}:${messageTime.minute.toString().padLeft(2, '0')}';

    final messageContent = data.msg ?? '';

    final isIncoming = data.incoming ?? true;

    // RetroShare Chat Flags
    const rsChatFlagsSystem = 0x0008;

    final isSystem = ((data.chatflags ?? 0) & rsChatFlagsSystem) != 0;
    final isOffline = data.online == false;

    // Determine colors based on flags and state. A line reloaded from the
    // history (when the chat opens, or retrieved from friends) keeps the
    // colours of its side: in a room nearly every line comes from there.
    Color bubbleColor;
    Color borderColor;

    if (isSystem) {
      bubbleColor = const Color(0xFFFFD43D);
      borderColor = const Color(0xFFC9A200);
    } else if (isIncoming && colourByAuthor) {
      final colours = nicknameBubbleColors(bubbleTitle);
      bubbleColor = colours.fill;
      borderColor = colours.border;
    } else if (isIncoming) {
      bubbleColor = context.rs.selectSoft;
      borderColor = context.rs.brand;
    } else if (isOffline) {
      bubbleColor = const Color(0xFFFF8E8E);
      borderColor = const Color(0xFFD43D3D);
    } else {
      // Regular outgoing
      bubbleColor = const Color(0xFF8EFF3D);
      borderColor = const Color(0xFF00B000);
    }

    // As in every messenger: my messages on the right, the others' and the
    // system's on the left.
    final mine = !isIncoming && !isSystem;

    // A received distant chat message on screen is read.
    if (isIncoming && !isSystem) ChatReceipts.instance.shown(data);

    // Custom RetroShare Bubble Look
    if (style == BubbleStyle.bubble) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 12),
        child: Row(
          mainAxisAlignment:
              mine ? MainAxisAlignment.end : MainAxisAlignment.start,
          children: [
            if (!mine) ...[
              if (isSystem)
                _buildSystemLabel(context, bubbleTitle, formattedTime)
              else
                _buildLabel(
                  context,
                  bubbleTitle,
                  formattedTime,
                  rightOfBubble: false,
                ),
              const SizedBox(width: 4),
            ],
            Flexible(
              child: CustomPaint(
                painter: BubblePainter(
                  color: bubbleColor,
                  borderColor: borderColor,
                  beakOnRight: mine,
                  isSystem: isSystem,
                ),
                child: Container(
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
                  child: _buildHtmlContent(
                    context,
                    messageContent,
                    true,
                    textColor: Colors.black,
                  ),
                ),
              ),
            ),
            if (mine) ...[
              const SizedBox(width: 4),
              _buildLabel(
                context,
                bubbleTitle,
                formattedTime,
                rightOfBubble: true,
                receipt: ReceiptMark(data),
              ),
            ],
          ],
        ),
      );
    } else {
      // Compact Style (Labels above/below)
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 12),
        child: Column(
          crossAxisAlignment:
              mine ? CrossAxisAlignment.end : CrossAxisAlignment.start,
          children: [
            if (!mine)
              Padding(
                padding: const EdgeInsets.only(bottom: 4, left: 8),
                child: Text(
                  isSystem
                      ? '$bubbleTitle - $formattedTime'
                      : '$formattedTime - $bubbleTitle',
                  style: TextStyle(
                    fontSize: 11,
                    color: Theme.of(context)
                        .colorScheme
                        .onSurface
                        .withOpacity(0.6),
                  ),
                ),
              ),
            Row(
              mainAxisAlignment: isSystem
                  ? MainAxisAlignment.center
                  : (mine ? MainAxisAlignment.end : MainAxisAlignment.start),
              children: [
                Flexible(
                  child: CustomPaint(
                    painter: BubblePainter(
                      color: bubbleColor,
                      borderColor: borderColor,
                      beakOnRight: mine,
                      isSystem: isSystem,
                    ),
                    child: Container(
                      padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
                      child: _buildHtmlContent(
                        context,
                        messageContent,
                        true,
                        textColor: Colors.black,
                      ),
                    ),
                  ),
                ),
              ],
            ),
            if (mine)
              Padding(
                padding: const EdgeInsets.only(top: 4, right: 8),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      '$bubbleTitle - $formattedTime',
                      style: TextStyle(
                        fontSize: 11,
                        color: Theme.of(context)
                            .colorScheme
                            .onSurface
                            .withOpacity(0.6),
                      ),
                    ),
                    ReceiptMark(data),
                  ],
                ),
              ),
          ],
        ),
      );
    }
  }

  Widget _buildSystemLabel(BuildContext context, String title, String time) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          time,
          style: TextStyle(
            fontSize: 10,
            color: Theme.of(context).colorScheme.onSurface.withOpacity(0.5),
          ),
        ),
        Text(
          title,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.bold,
            color: Theme.of(context).colorScheme.onSurface,
          ),
        ),
      ],
    );
  }

  /// The author and time beside a bubble, aligned on the bubble's side. A
  /// long name, frequent in the rooms, wraps instead of narrowing the bubble.
  Widget _buildLabel(
    BuildContext context,
    String title,
    String time, {
    required bool rightOfBubble,
    Widget? receipt,
  }) {
    final timeText = Text(
      time,
      style: TextStyle(
        fontSize: 10,
        color: Theme.of(context).colorScheme.onSurface.withOpacity(0.5),
      ),
    );
    final column = Column(
      crossAxisAlignment:
          rightOfBubble ? CrossAxisAlignment.start : CrossAxisAlignment.end,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (receipt == null)
          timeText
        else
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [timeText, receipt],
          ),
        Text(
          title,
          textAlign: rightOfBubble ? TextAlign.start : TextAlign.end,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.bold,
            color: colourByAuthor && !rightOfBubble
                ? nicknameColor(
                    title, Theme.of(context).scaffoldBackgroundColor)
                : Theme.of(context).colorScheme.onSurface,
          ),
        ),
      ],
    );
    return ConstrainedBox(
      constraints: BoxConstraints(
        maxWidth: MediaQuery.sizeOf(context).width * 0.3,
      ),
      child: column,
    );
  }

  Widget _buildHtmlContent(
      BuildContext context, String content, bool isIncoming,
      {Color? textColor}) {
    var processedContent = content;
    final emojiFontSize = emojiOnlyMessageFontSize(content);
    final fileFontRegex = RegExp(
      r'(<a[^>]*href=[^>]*retroshare://file[^>]*>.*?</a>)[^<]*(<(font|span)[^>]*>)?\(\s*\d+([.,]\d+)?\s*(B|KB|MB|GB|TB)\s*\)(</(font|span)>)?',
      caseSensitive: false,
    );
    processedContent =
        processedContent.replaceAllMapped(fileFontRegex, (match) {
      return match.group(1) ?? '';
    });

    // Ensure all retroshare file links have the class for block layout styling
    final fileLinkRegex = RegExp('<a([^>]*href=[^>]*retroshare://file[^>]*)>',
        caseSensitive: false);
    processedContent =
        processedContent.replaceAllMapped(fileLinkRegex, (match) {
      final attrs = match.group(1) ?? '';
      final isVoice = attrs.contains('voice_msg_') || attrs.contains('.m4a');
      final className = isVoice ? 'rs-voice-link rs-file-link' : 'rs-file-link';
      if (!attrs.contains('class=')) {
        return '<a class="$className"$attrs>';
      }
      return match.group(0) ?? '';
    });

    // A web address written as plain text is a link too, as on the desktop.
    processedContent = linkifyHtml(processedContent);

    // A long press selects text, with Quote first in the menu, then Android's
    // own Copy / Share / Select all, as in any messenger: the toolbar shows
    // its first entries only, the others go behind its three dots.
    var selected = '';
    return SelectionArea(
      onSelectionChanged: (content) => selected = content?.plainText ?? '',
      contextMenuBuilder: (context, selection) {
        final quote = onQuote;
        return AdaptiveTextSelectionToolbar.buttonItems(
          anchors: selection.contextMenuAnchors,
          buttonItems: [
            if (quote != null)
              ContextMenuButtonItem(
                label: 'Quote',
                onPressed: () {
                  final text = selected;
                  selection.clearSelection();
                  quote(text);
                },
              ),
            ...selection.contextMenuButtonItems,
          ],
        );
      },
      child: Html(
        data: processedContent,
        shrinkWrap: true,
        onLinkTap: (url, attributes, element) {
          if (url != null) openMessageLink(context, url);
        },
        extensions: [
        TagExtension(
          tagsToExtend: {'img'},
          builder: (extensionContext) {
            final src = extensionContext.attributes['src'];
            if (src != null && src.contains('base64,')) {
              try {
                final base64Data = src.split('base64,').last;
                final decodedBytes = base64Decode(base64Data.trim());
                final isSticker =
                    extensionContext.attributes['data-rs-sticker'] == '1' ||
                        extensionContext.attributes['alt'] == 'Sticker';
                final image = Image.memory(
                  decodedBytes,
                  width: isSticker ? 180 : null,
                  height: isSticker ? 180 : null,
                  fit: BoxFit.contain,
                  gaplessPlayback: true,
                  errorBuilder: (context, error, stackTrace) {
                    debugPrint('Error building image: $error');
                    return const Icon(Icons.broken_image);
                  },
                );
                return GestureDetector(
                  onTap: () {
                    Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (context) => FullScreenPictureViewer(
                          imageBytes: decodedBytes,
                        ),
                      ),
                    );
                  },
                  onLongPress: () => showImageActions(context, decodedBytes),
                  child: isSticker
                      ? SizedBox(width: 180, height: 180, child: image)
                      : image,
                );
              } catch (e) {
                debugPrint('Error decoding base64 image: $e');
              }
            }
            return const SizedBox.shrink();
          },
        ),
        TagExtension(
          tagsToExtend: {'a'},
          builder: (extensionContext) {
            final href = extensionContext.attributes['href'];
            if (href != null &&
                (href.contains('retroshare://file') ||
                    href.contains('retroshare://extra'))) {
              var name = 'Unknown file';
              var size = 0;
              var hash = '';
              List<int>? waveform;

              if (href.startsWith('retroshare://file?') ||
                  href.startsWith('retroshare://extra?')) {
                try {
                  final uri = Uri.parse(href);
                  name = Uri.decodeComponent(
                      uri.queryParameters['name'] ?? 'Unknown file');
                  size = int.tryParse(uri.queryParameters['size'] ?? '0') ?? 0;
                  hash = uri.queryParameters['hash'] ?? '';
                  final waveformStr = uri.queryParameters['waveform'];
                  if (waveformStr != null && waveformStr.isNotEmpty) {
                    waveform = waveformStr
                        .split(',')
                        .map((s) => int.tryParse(s) ?? 0)
                        .toList();
                  }
                } catch (e) {
                  debugPrint('Error parsing retroshare link Uri: $e');
                }
              } else if (href.contains('|')) {
                final parts = href.split('|');
                if (parts.length >= 4) {
                  name = parts[1];
                  size = int.tryParse(parts[2]) ?? 0;
                  hash = parts[3];
                }
              }

              if (hash.isNotEmpty) {
                final isVoice =
                    name.startsWith('voice_msg_') || name.endsWith('.m4a');
                if (isVoice) {
                  return VoiceMessageWidget(
                    name: name,
                    size: size,
                    hash: hash,
                    isIncoming: isIncoming,
                    waveform: waveform,
                  );
                }
                return FileAttachmentWidget(
                  name: name,
                  size: size,
                  hash: hash,
                  isIncoming: isIncoming,
                );
              }
            }
            final text = extensionContext.element?.text ?? href ?? '';
            final link = Text(
              text,
              style: TextStyle(
                color: textColor ??
                    (!isIncoming
                        ? Theme.of(context).colorScheme.onPrimaryContainer
                        : Theme.of(context).colorScheme.onSecondaryContainer),
                decoration: TextDecoration.underline,
              ),
            );
            // This builder draws every link that is not a file, so the tap
            // is handled here: onLinkTap never sees these links. A
            // RetroShare link (identity, forum, channel, post...) also has a
            // menu on a long press.
            if (href == null) return link;
            return GestureDetector(
              onTap: () => openMessageLink(context, href),
              onLongPress: isPageRetroShareLink(href)
                  ? () => showRetroShareLinkMenu(context, href)
                  : null,
              child: link,
            );
          },
        ),
        ],
      style: {
        'body': Style(
          margin: Margins.zero,
          padding: HtmlPaddings.zero,
          fontSize: FontSize(
            emojiFontSize ??
                Theme.of(context).textTheme.bodyMedium?.fontSize ??
                14,
          ),
          color: textColor ??
              (!isIncoming
                  ? Theme.of(context).colorScheme.onPrimaryContainer
                  : Theme.of(context).colorScheme.onSecondaryContainer),
        ),
        '.rs-file-link': Style(
          margin: Margins.zero,
          padding: HtmlPaddings.zero,
          display: Display.block,
        ),
        '.rs-voice-link': Style(
          margin: Margins.zero,
          padding: HtmlPaddings.zero,
          display: Display.block,
        ),
        'img': Style(
          width: Width(100, Unit.percent),
          height: Height.auto(),
        ),
      },
      ),
    );
  }

}

class BubblePainter extends CustomPainter {
  BubblePainter({
    required this.color,
    required this.borderColor,
    required this.beakOnRight,
    this.isSystem = false,
  });
  final Color color;
  final Color borderColor;

  /// The beak points right, for a bubble on the right (my messages).
  final bool beakOnRight;
  final bool isSystem;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.fill;

    final borderPaint = Paint()
      ..color = borderColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5;

    final path = Path();
    const radius = 12.0;
    const beakWidth = 8.0;

    if (isSystem) {
      // Centered rounded rectangle without beak for system messages
      path.addRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(0, 0, size.width, size.height),
          const Radius.circular(radius),
        ),
      );
    } else if (beakOnRight) {
      // Beak on the right
      path.moveTo(radius, 0);
      path.lineTo(size.width - radius - beakWidth, 0);
      path.quadraticBezierTo(
          size.width - beakWidth, 0, size.width - beakWidth, radius);

      // Right side with beak
      path.lineTo(size.width - beakWidth, 10);
      path.lineTo(size.width, 15);
      path.lineTo(size.width - beakWidth, 20);

      path.lineTo(size.width - beakWidth, size.height - radius);
      path.quadraticBezierTo(size.width - beakWidth, size.height,
          size.width - radius - beakWidth, size.height);
      path.lineTo(radius, size.height);
      path.quadraticBezierTo(0, size.height, 0, size.height - radius);
      path.lineTo(0, radius);
      path.quadraticBezierTo(0, 0, radius, 0);
    } else {
      // Beak on the left
      path.moveTo(radius + beakWidth, 0);
      path.lineTo(size.width - radius, 0);
      path.quadraticBezierTo(size.width, 0, size.width, radius);
      path.lineTo(size.width, size.height - radius);
      path.quadraticBezierTo(
          size.width, size.height, size.width - radius, size.height);
      path.lineTo(radius + beakWidth, size.height);
      path.quadraticBezierTo(
          beakWidth, size.height, beakWidth, size.height - radius);

      // Left side with beak
      path.lineTo(beakWidth, 20);
      path.lineTo(0, 15);
      path.lineTo(beakWidth, 10);

      path.lineTo(beakWidth, radius);
      path.quadraticBezierTo(beakWidth, 0, radius + beakWidth, 0);
    }

    path.close();

    // Draw shadow-like gradient or fill
    canvas.drawPath(path, paint);
    canvas.drawPath(path, borderPaint);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

class FullScreenPictureViewer extends StatelessWidget {
  const FullScreenPictureViewer({super.key, required this.imageBytes});

  final Uint8List imageBytes;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        children: [
          Center(
            child: GestureDetector(
              onLongPress: () => showImageActions(context, imageBytes),
              child: InteractiveViewer(
                minScale: 0.5,
                maxScale: 4,
                child: Image.memory(
                  imageBytes,
                  fit: BoxFit.contain,
                ),
              ),
            ),
          ),
          Positioned(
            top: MediaQuery.of(context).padding.top + 10,
            left: 10,
            child: CircleAvatar(
              backgroundColor: Colors.black54,
              child: IconButton(
                icon: const Icon(Icons.arrow_back, color: Colors.white),
                onPressed: () => Navigator.of(context).pop(),
              ),
            ),
          ),
          Positioned(
            top: MediaQuery.of(context).padding.top + 10,
            right: 10,
            child: CircleAvatar(
              backgroundColor: Colors.black54,
              child: IconButton(
                icon: const Icon(Icons.more_vert, color: Colors.white),
                tooltip: 'Save or copy',
                onPressed: () => showImageActions(context, imageBytes),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class FileAttachmentWidget extends StatefulWidget {
  const FileAttachmentWidget({
    super.key,
    required this.name,
    required this.size,
    required this.hash,
    required this.isIncoming,
  });

  final String name;
  final int size;
  final String hash;
  final bool isIncoming;

  @override
  State<FileAttachmentWidget> createState() => _FileAttachmentWidgetState();
}

class _FileAttachmentWidgetState extends State<FileAttachmentWidget> {
  Timer? _statusTimer;
  bool _isChecking = true;
  bool _isDownloading = false;
  bool _isCompleted = false;
  double _progress = 0;
  String _statusText = '';
  String? _localPath;

  @override
  void initState() {
    super.initState();
    _checkStatus();
  }

  @override
  void dispose() {
    _statusTimer?.cancel();
    super.dispose();
  }

  Future<void> _checkStatus() async {
    if (!mounted) return;
    try {
      final lobbyProvider = Provider.of<RoomChatLobby>(context, listen: false);
      final authToken = lobbyProvider.authToken;

      final detailsResp = await rsApiCall(
        '/rsFiles/FileDetails',
        authToken: authToken,
        params: {
          'hash': widget.hash,
          'hintflags': 62,
        },
      );

      final retval = detailsResp['retval'];
      final hasDetails =
          (retval is bool && retval) || (retval is int && retval == 1);

      if (hasDetails && detailsResp['info'] != null) {
        final info = detailsResp['info'] as Map;
        final downloadStatus = info['downloadStatus'] as int? ?? 0;
        final dirPath = info['path'] as String? ?? '';
        final fname = info['fname'] as String? ?? widget.name;

        // Construct correct full path if it doesn't already end with the filename
        // A complete file: the core gives its full path, whose name may
        // differ from the one asked for ("name (1).ext" when a file of that
        // name was already there). Joined to the name again, it led nowhere.
        var fullPath = dirPath;
        if (dirPath.isNotEmpty &&
            !FileSystemEntity.isFileSync(dirPath) &&
            !dirPath.endsWith(fname) &&
            !dirPath.endsWith(widget.name)) {
          if (dirPath.endsWith('/') || dirPath.endsWith(r'\')) {
            fullPath = '$dirPath$fname';
          } else {
            final separator = dirPath.contains(r'\') ? r'\' : '/';
            fullPath = '$dirPath$separator$fname';
          }
        }

        final fileExists = fullPath.isNotEmpty && File(fullPath).existsSync();

        // Complete only while the file is there: deleted (Preferences >
        // Files), it can be downloaded again.
        if ((downloadStatus == 1 ||
                downloadStatus == 4 ||
                downloadStatus == 0) &&
            fileExists) {
          final wasCompleted = _isCompleted;
          final wasChecking = _isChecking;

          if (mounted) {
            setState(() {
              _isChecking = false;
              _isDownloading = false;
              _isCompleted = true;
              _localPath = fullPath;
              _statusText = _downloadedText;
            });
          }
          _statusTimer?.cancel();
          _statusTimer = null;

          // Auto-save to gallery if this is the first time we detect completion,
          // it's a media file, and we didn't just load it as already completed on start.
          if (!wasCompleted && !wasChecking && _isMediaFile(fname)) {
            unawaited(_saveToGallery());
          }
        } else if (downloadStatus == 3 ||
            downloadStatus == 5 ||
            downloadStatus == 2 ||
            downloadStatus == 7) {
          final transferedVal = info['transfered'];
          var transfered = 0;
          if (transferedVal is int) {
            transfered = transferedVal;
          } else if (transferedVal is Map) {
            final xstr = transferedVal['xstr64'] as String?;
            if (xstr != null) {
              transfered = int.tryParse(xstr) ?? 0;
            }
          }

          final sizeVal = info['size'];
          var totalSize = widget.size;
          if (sizeVal is int) {
            totalSize = sizeVal;
          } else if (sizeVal is Map) {
            final xstr = sizeVal['xstr64'] as String?;
            if (xstr != null) {
              totalSize = int.tryParse(xstr) ?? widget.size;
            }
          }

          var pct = 0.0;
          if (totalSize > 0) {
            pct = transfered / totalSize;
          }

          final speed = info['tfRate'] as double? ?? 0.0;

          if (mounted) {
            setState(() {
              _isChecking = false;
              _isDownloading = true;
              _isCompleted = false;
              _progress = pct;
              _statusText =
                  'Downloading ${(pct * 100).toStringAsFixed(1)}% (${speed.toStringAsFixed(1)} KB/s)';
            });
          }

          _startTimer();
        } else {
          // A failed transfer (FT_STATE_FAILED) may be a finished file the
          // core forgot; a paused one (FT_STATE_PAUSED) stays paused.
          if (downloadStatus != 6 && await _foundFinished()) return;
          final deleted = downloadStatus == 1 || downloadStatus == 4;
          if (mounted) {
            setState(() {
              _isChecking = false;
              _isDownloading = false;
              _isCompleted = false;
              _statusText = deleted ? '' : 'Paused/Failed';
            });
          }
          _statusTimer?.cancel();
          _statusTimer = null;
        }
      } else {
        if (await _foundFinished()) return;
        if (mounted) {
          setState(() {
            _isChecking = false;
            _isDownloading = false;
            _isCompleted = false;
            _statusText = '';
          });
        }
        _statusTimer?.cancel();
        _statusTimer = null;
      }
    } catch (e) {
      debugPrint('Error checking file status: $e');
    }
  }

  static const _downloadedText = 'Downloaded · long press for more';

  /// The core does not know the file, or its transfer failed: the core
  /// forgets a finished transfer when it restarts (each update of the app),
  /// the file is then only in its downloads directory. Found there, the file
  /// opens instead of being offered for download again.
  Future<bool> _foundFinished() async {
    if (!mounted) return false;
    final token = Provider.of<RoomChatLobby>(context, listen: false).authToken;
    final path = await findFinishedDownload(token, widget.name, widget.size);
    if (path == null || !mounted) return false;
    setState(() {
      _isChecking = false;
      _isDownloading = false;
      _isCompleted = true;
      _localPath = path;
      _statusText = _downloadedText;
    });
    _statusTimer?.cancel();
    _statusTimer = null;
    return true;
  }

  void _startTimer() {
    if (_statusTimer != null) return;
    _statusTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      _checkStatus();
    });
  }

  /// Asks before the download starts: a tap on a file link does not fetch
  /// the file by itself.
  Future<void> _confirmDownload() async {
    final download = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Download this file?'),
        content: Text('${widget.name}\n${_friendlyUnit(widget.size)}'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Download'),
          ),
        ],
      ),
    );
    if (download == true && mounted) await _startDownload();
  }

  Future<void> _startDownload() async {
    try {
      final lobbyProvider = Provider.of<RoomChatLobby>(context, listen: false);
      final authToken = lobbyProvider.authToken;

      final response = await rsApiCall(
        '/rsFiles/FileRequest',
        authToken: authToken,
        params: {
          'fileName': widget.name,
          'hash': widget.hash,
          'size': {
            'xstr64': widget.size.toString(),
            'xint64': widget.size,
          },
          'destPath': '',
          'flags': 0x00000040,
          'srcIds': [],
        },
      );

      final retval = response['retval'];
      final success =
          (retval is bool && retval) || (retval is int && retval == 1);

      if (success) {
        setState(() {
          _isDownloading = true;
          _statusText = 'Starting download...';
        });
        unawaited(_checkStatus());
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Failed to request file download.')),
        );
      }
    } catch (e) {
      debugPrint('Error starting download: $e');
    }
  }

  Future<void> _cancelDownload() async {
    try {
      final lobbyProvider = Provider.of<RoomChatLobby>(context, listen: false);
      final authToken = lobbyProvider.authToken;

      final response = await rsApiCall(
        '/rsFiles/FileCancel',
        authToken: authToken,
        params: {'hash': widget.hash},
      );

      final retval = response['retval'];
      final success =
          (retval is bool && retval) || (retval is int && retval == 1);

      if (success) {
        _statusTimer?.cancel();
        _statusTimer = null;
        setState(() {
          _isDownloading = false;
          _statusText = 'Download cancelled';
        });
        unawaited(_checkStatus());
      }
    } catch (e) {
      debugPrint('Error cancelling download: $e');
    }
  }

  Future<void> _openFile() async {
    final path = _localPath;
    if (path == null || path.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Local file path is missing.')),
      );
      return;
    }

    try {
      final file = File(path);
      if (!file.existsSync()) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('File not found on disk at: $path')),
        );
        return;
      }

      final result = await OpenFilex.open(path);
      if (result.type != ResultType.done) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not open file: ${result.message}')),
        );
      }
    } catch (e) {
      debugPrint('Error opening file: $e');
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Error opening file: $e')),
      );
    }
  }

  bool _isMediaFile(String filename) {
    final nameLower = filename.toLowerCase();
    return nameLower.endsWith('.jpg') ||
        nameLower.endsWith('.jpeg') ||
        nameLower.endsWith('.png') ||
        nameLower.endsWith('.gif') ||
        nameLower.endsWith('.webp') ||
        nameLower.endsWith('.bmp') ||
        nameLower.endsWith('.mp4') ||
        nameLower.endsWith('.mov') ||
        nameLower.endsWith('.mkv') ||
        nameLower.endsWith('.avi');
  }

  Future<void> _saveToGallery() async {
    final path = _localPath;
    if (path == null || path.isEmpty) {
      await Fluttertoast.showToast(msg: 'Local file path is missing.');
      return;
    }

    try {
      final file = File(path);
      if (!file.existsSync()) {
        await Fluttertoast.showToast(msg: 'File not found on disk.');
        return;
      }

      final result = await ImageGallerySaverPlus.saveFile(path);
      if (result != null &&
          (result['isSuccess'] == true || result['isSuccess'] == 'true')) {
        await Fluttertoast.showToast(msg: 'Saved to Gallery successfully!');
      } else {
        await Fluttertoast.showToast(msg: 'Failed to save to Gallery.');
      }
    } catch (e) {
      debugPrint('Error saving to gallery: $e');
      await Fluttertoast.showToast(msg: 'Error saving to gallery: $e');
    }
  }

  bool _isVideoFile(String filename) {
    final nameLower = filename.toLowerCase();
    return nameLower.endsWith('.mp4') ||
        nameLower.endsWith('.mov') ||
        nameLower.endsWith('.mkv') ||
        nameLower.endsWith('.avi') ||
        nameLower.endsWith('.webm') ||
        nameLower.endsWith('.3gp') ||
        nameLower.endsWith('.m4v');
  }

  bool _isGifFile(String filename) => filename.toLowerCase().endsWith('.gif');

  Widget _buildInlineGif(BuildContext context) {
    final path = _localPath!;
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final textColor = isDark ? Colors.white : Colors.black87;
    final subTextColor = isDark ? Colors.white70 : Colors.black54;
    final cardBgColor = widget.isIncoming
        ? Colors.black.withValues(alpha: 0.05)
        : Colors.white.withValues(alpha: 0.15);

    return Container(
      margin: const EdgeInsets.symmetric(vertical: 4),
      decoration: BoxDecoration(
        color: cardBgColor,
        borderRadius: BorderRadius.circular(12),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          GestureDetector(
            onTap: _openFile,
            onLongPress: _showMenu,
            child: ConstrainedBox(
              constraints: const BoxConstraints(
                minWidth: 160,
                maxWidth: 360,
                maxHeight: 360,
              ),
              child: Image.file(
                File(path),
                key: ValueKey('${widget.hash}:$path'),
                fit: BoxFit.contain,
                gaplessPlayback: true,
                errorBuilder: (context, error, stackTrace) {
                  debugPrint('Error displaying GIF ${widget.name}: $error');
                  return const SizedBox(
                    width: 160,
                    height: 120,
                    child: Center(child: Icon(Icons.broken_image, size: 36)),
                  );
                },
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        widget.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: textColor,
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      Text(
                        '${_friendlyUnit(widget.size)} • GIF',
                        style: TextStyle(color: subTextColor, fontSize: 11),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.photo_library_outlined, size: 20),
                  color: textColor,
                  tooltip: 'Save to Gallery',
                  onPressed: _saveToGallery,
                  constraints: const BoxConstraints(),
                  padding: const EdgeInsets.all(4),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_isCompleted && _localPath != null && _isGifFile(widget.name)) {
      return _buildInlineGif(context);
    }

    if (_isCompleted && _localPath != null && _isVideoFile(widget.name)) {
      return InChatVideoPlayerWidget(
        videoPath: _localPath!,
        filename: widget.name,
        fileSize: widget.size,
        isIncoming: widget.isIncoming,
        onSaveToGallery: _saveToGallery,
        onOpenFile: _openFile,
      );
    }

    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    final cardBgColor = widget.isIncoming
        ? Colors.black.withValues(alpha: 0.05)
        : Colors.white.withValues(alpha: 0.15);

    final textColor = isDark ? Colors.white : Colors.black87;
    final subTextColor = isDark ? Colors.white70 : Colors.black54;

    // A tap opens a downloaded file and offers to download the others; a
    // long press gives the menu of the link.
    return GestureDetector(
      onTap: _isCompleted
          ? _openFile
          : (_isDownloading || _isChecking)
              ? null
              : _confirmDownload,
      onLongPress: _isChecking ? null : _showMenu,
      behavior: HitTestBehavior.opaque,
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 4),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: cardBgColor,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _buildActionButton(theme),
            const SizedBox(width: 12),
            Flexible(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  // The whole name, on as many lines as it takes.
                  Text(
                    widget.name,
                    style: TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 14,
                      color: textColor,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    _getStatusSubtext(),
                    style: TextStyle(
                      fontSize: 11,
                      color: subTextColor,
                    ),
                  ),
                ],
              ),
            ),
            if (_isCompleted) ...[
              if (_isMediaFile(widget.name)) ...[
                const SizedBox(width: 12),
                IconButton(
                  icon: const Icon(Icons.photo_library_outlined, size: 20),
                  color: textColor,
                  tooltip: 'Save to Gallery',
                  onPressed: _saveToGallery,
                  constraints: const BoxConstraints(),
                  padding: EdgeInsets.zero,
                ),
              ],
            ],
          ],
        ),
      ),
    );
  }

  /// Download, Copy link, Share; once downloaded Open, Copy link, Copy file,
  /// Share.
  Future<void> _showMenu() => showFileLinkMenu(
        context,
        name: widget.name,
        size: widget.size,
        hash: widget.hash,
        path: _isCompleted ? _localPath : null,
        download: _startDownload,
        open: _openFile,
      );

  Widget _buildActionButton(ThemeData theme) {
    if (_isChecking) {
      return const SizedBox(
        width: 36,
        height: 36,
        child: CircularProgressIndicator(strokeWidth: 2),
      );
    }

    if (_isCompleted) {
      return GestureDetector(
        onTap: _openFile,
        child: CircleAvatar(
          radius: 18,
          backgroundColor: Colors.white,
          child: Icon(
            Icons.insert_drive_file_rounded,
            color: theme.colorScheme.primary,
            size: 20,
          ),
        ),
      );
    }

    if (_isDownloading) {
      return GestureDetector(
        onTap: _cancelDownload,
        child: Stack(
          alignment: Alignment.center,
          children: [
            SizedBox(
              width: 36,
              height: 36,
              child: CircularProgressIndicator(
                value: _progress > 0 ? _progress : null,
                strokeWidth: 2.5,
                valueColor:
                    AlwaysStoppedAnimation<Color>(theme.colorScheme.primary),
                backgroundColor:
                    theme.colorScheme.primary.withValues(alpha: 0.2),
              ),
            ),
            const Icon(
              Icons.close_rounded,
              color: Colors.red,
              size: 18,
            ),
          ],
        ),
      );
    }

    return GestureDetector(
      onTap: _confirmDownload,
      child: CircleAvatar(
        radius: 18,
        backgroundColor: Colors.white,
        child: Icon(
          Icons.file_download_rounded,
          color: theme.colorScheme.primary,
          size: 20,
        ),
      ),
    );
  }

  String _getStatusSubtext() {
    final sizeFriendly = _friendlyUnit(widget.size);
    if (_statusText.isNotEmpty) {
      return '$sizeFriendly • $_statusText';
    }
    return sizeFriendly;
  }

  String _friendlyUnit(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    if (bytes < 1024 * 1024 * 1024)
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(1)} GB';
  }
}

class InChatVideoPlayerWidget extends StatefulWidget {
  const InChatVideoPlayerWidget({
    super.key,
    required this.videoPath,
    required this.filename,
    required this.fileSize,
    required this.isIncoming,
    required this.onSaveToGallery,
    required this.onOpenFile,
  });

  final String videoPath;
  final String filename;
  final int fileSize;
  final bool isIncoming;
  final VoidCallback onSaveToGallery;
  final VoidCallback onOpenFile;

  @override
  State<InChatVideoPlayerWidget> createState() =>
      _InChatVideoPlayerWidgetState();
}

class _InChatVideoPlayerWidgetState extends State<InChatVideoPlayerWidget> {
  late VideoPlayerController _controller;
  bool _isInitialized = false;
  bool _hasError = false;
  bool _showControls = true;
  bool _isMuted = false;
  Timer? _hideControlsTimer;

  @override
  void initState() {
    super.initState();
    _initPlayer();
  }

  Future<void> _initPlayer() async {
    try {
      final file = File(widget.videoPath);
      if (!file.existsSync()) {
        if (mounted) setState(() => _hasError = true);
        return;
      }
      _controller = VideoPlayerController.file(file);
      await _controller.initialize();
      _controller.addListener(_videoListener);
      if (mounted) {
        setState(() {
          _isInitialized = true;
        });
      }
    } catch (e) {
      debugPrint('Error initializing video player: $e');
      if (mounted) {
        setState(() => _hasError = true);
      }
    }
  }

  void _videoListener() {
    if (!mounted) return;
    setState(() {});
  }

  @override
  void dispose() {
    _hideControlsTimer?.cancel();
    if (_isInitialized) {
      _controller.removeListener(_videoListener);
      _controller.dispose();
    }
    super.dispose();
  }

  void _togglePlay() {
    if (!_isInitialized) return;
    setState(() {
      if (_controller.value.isPlaying) {
        _controller.pause();
        _showControls = true;
      } else {
        _controller.play();
        _startHideControlsTimer();
      }
    });
  }

  void _toggleMute() {
    if (!_isInitialized) return;
    setState(() {
      _isMuted = !_isMuted;
      _controller.setVolume(_isMuted ? 0.0 : 1.0);
    });
  }

  void _startHideControlsTimer() {
    _hideControlsTimer?.cancel();
    _hideControlsTimer = Timer(const Duration(seconds: 3), () {
      if (mounted && _controller.value.isPlaying) {
        setState(() {
          _showControls = false;
        });
      }
    });
  }

  void _onTapVideo() {
    setState(() {
      _showControls = !_showControls;
    });
    if (_showControls && _controller.value.isPlaying) {
      _startHideControlsTimer();
    }
  }

  void _openFullScreen() {
    _controller.pause();
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => FullScreenVideoViewer(
          videoPath: widget.videoPath,
          filename: widget.filename,
        ),
      ),
    );
  }

  String _formatDuration(Duration duration) {
    final minutes = duration.inMinutes.remainder(60).toString().padLeft(2, '0');
    final seconds = duration.inSeconds.remainder(60).toString().padLeft(2, '0');
    if (duration.inHours > 0) {
      return '${duration.inHours}:$minutes:$seconds';
    }
    return '$minutes:$seconds';
  }

  String _friendlyUnit(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    if (bytes < 1024 * 1024 * 1024)
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(1)} GB';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    final cardBgColor = widget.isIncoming
        ? Colors.black.withValues(alpha: 0.08)
        : Colors.white.withValues(alpha: 0.18);

    final textColor = isDark ? Colors.white : Colors.black87;
    final subTextColor = isDark ? Colors.white70 : Colors.black54;

    if (_hasError) {
      return Container(
        margin: const EdgeInsets.symmetric(vertical: 4),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: cardBgColor,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Row(
          children: [
            const Icon(Icons.movie_creation_outlined,
                color: Colors.red, size: 28),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    widget.filename,
                    style: TextStyle(
                        fontWeight: FontWeight.bold, color: textColor),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  Text('Video downloaded (${_friendlyUnit(widget.fileSize)})',
                      style: TextStyle(fontSize: 11, color: subTextColor)),
                ],
              ),
            ),
            IconButton(
              icon: const Icon(Icons.open_in_new, size: 20),
              color: textColor,
              onPressed: widget.onOpenFile,
              tooltip: 'Open Video Externally',
            ),
            IconButton(
              icon: const Icon(Icons.photo_library_outlined, size: 20),
              color: textColor,
              onPressed: widget.onSaveToGallery,
              tooltip: 'Save to Gallery',
            ),
          ],
        ),
      );
    }

    final rawAspectRatio =
        _isInitialized ? _controller.value.aspectRatio : 16 / 9;
    final clampedAspectRatio = rawAspectRatio.clamp(0.75, 1.78);

    return Container(
      margin: const EdgeInsets.symmetric(vertical: 4),
      decoration: BoxDecoration(
        color: cardBgColor,
        borderRadius: BorderRadius.circular(16),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          // Header info & actions
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 8, 4),
            child: Row(
              children: [
                const Icon(Icons.videocam_rounded, color: Colors.red, size: 20),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    widget.filename,
                    style: TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 13,
                      color: textColor,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.photo_library_outlined, size: 18),
                  color: textColor,
                  tooltip: 'Save to Gallery',
                  onPressed: widget.onSaveToGallery,
                  constraints: const BoxConstraints(),
                  padding: const EdgeInsets.all(4),
                ),
                IconButton(
                  icon: const Icon(Icons.open_in_new_rounded, size: 18),
                  color: textColor,
                  tooltip: 'Open in external app',
                  onPressed: widget.onOpenFile,
                  constraints: const BoxConstraints(),
                  padding: const EdgeInsets.all(4),
                ),
              ],
            ),
          ),
          // Video Player Container
          GestureDetector(
            onTap: _onTapVideo,
            child: Stack(
              alignment: Alignment.center,
              children: [
                AspectRatio(
                  aspectRatio: clampedAspectRatio,
                  child: _isInitialized
                      ? VideoPlayer(_controller)
                      : const ColoredBox(
                          color: Colors.black26,
                          child: Center(
                            child: CircularProgressIndicator(
                                strokeWidth: 2, color: Colors.white),
                          ),
                        ),
                ),
                // Play / Pause Overlay Center Icon
                if (_isInitialized &&
                    (_showControls || !_controller.value.isPlaying))
                  AnimatedOpacity(
                    opacity: _showControls || !_controller.value.isPlaying
                        ? 1.0
                        : 0.0,
                    duration: const Duration(milliseconds: 200),
                    child: CircleAvatar(
                      radius: 28,
                      backgroundColor: Colors.black54,
                      child: IconButton(
                        iconSize: 32,
                        icon: Icon(
                          _controller.value.isPlaying
                              ? Icons.pause_rounded
                              : Icons.play_arrow_rounded,
                          color: Colors.white,
                        ),
                        onPressed: _togglePlay,
                      ),
                    ),
                  ),
                // Bottom control overlay bar (Progress slider, time, mute, fullscreen)
                if (_isInitialized)
                  Positioned(
                    bottom: 0,
                    left: 0,
                    right: 0,
                    child: AnimatedOpacity(
                      opacity: _showControls || !_controller.value.isPlaying
                          ? 1.0
                          : 0.0,
                      duration: const Duration(milliseconds: 200),
                      child: Container(
                        decoration: const BoxDecoration(
                          gradient: LinearGradient(
                            colors: [Colors.transparent, Colors.black87],
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                          ),
                        ),
                        padding: const EdgeInsets.symmetric(
                            horizontal: 8, vertical: 4),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            SliderTheme(
                              data: const SliderThemeData(
                                trackHeight: 3,
                                thumbShape: RoundSliderThumbShape(
                                    enabledThumbRadius: 6),
                                overlayShape:
                                    RoundSliderOverlayShape(overlayRadius: 10),
                                activeTrackColor: Colors.redAccent,
                                inactiveTrackColor: Colors.white30,
                                thumbColor: Colors.redAccent,
                              ),
                              child: Slider(
                                value: _controller.value.position.inMilliseconds
                                    .toDouble()
                                    .clamp(
                                      0.0,
                                      _controller.value.duration.inMilliseconds
                                          .toDouble(),
                                    ),
                                max: _controller.value.duration.inMilliseconds
                                    .toDouble(),
                                onChanged: (value) {
                                  _controller.seekTo(
                                      Duration(milliseconds: value.toInt()));
                                },
                              ),
                            ),
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Text(
                                  '${_formatDuration(_controller.value.position)} / ${_formatDuration(_controller.value.duration)}',
                                  style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 11,
                                      fontWeight: FontWeight.bold),
                                ),
                                Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    IconButton(
                                      icon: Icon(
                                        _isMuted
                                            ? Icons.volume_off_rounded
                                            : Icons.volume_up_rounded,
                                        color: Colors.white,
                                        size: 18,
                                      ),
                                      onPressed: _toggleMute,
                                      constraints: const BoxConstraints(),
                                      padding: const EdgeInsets.all(4),
                                    ),
                                    const SizedBox(width: 8),
                                    IconButton(
                                      icon: const Icon(Icons.fullscreen_rounded,
                                          color: Colors.white, size: 20),
                                      onPressed: _openFullScreen,
                                      constraints: const BoxConstraints(),
                                      padding: const EdgeInsets.all(4),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class FullScreenVideoViewer extends StatefulWidget {
  const FullScreenVideoViewer({
    super.key,
    required this.videoPath,
    required this.filename,
  });

  final String videoPath;
  final String filename;

  @override
  State<FullScreenVideoViewer> createState() => _FullScreenVideoViewerState();
}

class _FullScreenVideoViewerState extends State<FullScreenVideoViewer> {
  late VideoPlayerController _controller;
  bool _isInitialized = false;
  bool _showControls = true;
  Timer? _hideTimer;

  @override
  void initState() {
    super.initState();
    _initController();
  }

  Future<void> _initController() async {
    _controller = VideoPlayerController.file(File(widget.videoPath));
    await _controller.initialize();
    _controller.addListener(() => setState(() {}));
    await _controller.play();
    if (mounted) {
      setState(() => _isInitialized = true);
      _startHideTimer();
    }
  }

  void _startHideTimer() {
    _hideTimer?.cancel();
    _hideTimer = Timer(const Duration(seconds: 3), () {
      if (mounted && _controller.value.isPlaying) {
        setState(() => _showControls = false);
      }
    });
  }

  @override
  void dispose() {
    _hideTimer?.cancel();
    _controller.dispose();
    super.dispose();
  }

  void _togglePlay() {
    if (!_isInitialized) return;
    setState(() {
      if (_controller.value.isPlaying) {
        _controller.pause();
        _showControls = true;
      } else {
        _controller.play();
        _startHideTimer();
      }
    });
  }

  String _formatDuration(Duration duration) {
    final minutes = duration.inMinutes.remainder(60).toString().padLeft(2, '0');
    final seconds = duration.inSeconds.remainder(60).toString().padLeft(2, '0');
    if (duration.inHours > 0) {
      return '${duration.inHours}:$minutes:$seconds';
    }
    return '$minutes:$seconds';
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        child: Stack(
          alignment: Alignment.center,
          children: [
            GestureDetector(
              onTap: () {
                setState(() => _showControls = !_showControls);
                if (_showControls && _controller.value.isPlaying) {
                  _startHideTimer();
                }
              },
              child: Center(
                child: _isInitialized
                    ? AspectRatio(
                        aspectRatio: _controller.value.aspectRatio,
                        child: VideoPlayer(_controller),
                      )
                    : const CircularProgressIndicator(color: Colors.white),
              ),
            ),
            // Header Bar
            if (_showControls)
              Positioned(
                top: 10,
                left: 10,
                right: 10,
                child: Row(
                  children: [
                    CircleAvatar(
                      backgroundColor: Colors.black54,
                      child: IconButton(
                        icon: const Icon(Icons.arrow_back, color: Colors.white),
                        onPressed: () => Navigator.of(context).pop(),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        widget.filename,
                        style: const TextStyle(
                            color: Colors.white,
                            fontSize: 16,
                            fontWeight: FontWeight.bold),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
              ),
            // Center Play/Pause button
            if (_isInitialized && _showControls)
              CircleAvatar(
                radius: 32,
                backgroundColor: Colors.black54,
                child: IconButton(
                  iconSize: 40,
                  icon: Icon(
                    _controller.value.isPlaying
                        ? Icons.pause_rounded
                        : Icons.play_arrow_rounded,
                    color: Colors.white,
                  ),
                  onPressed: _togglePlay,
                ),
              ),
            // Bottom Seek Bar Controls
            if (_isInitialized && _showControls)
              Positioned(
                bottom: 20,
                left: 20,
                right: 20,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Slider(
                      value: _controller.value.position.inMilliseconds
                          .toDouble()
                          .clamp(
                            0.0,
                            _controller.value.duration.inMilliseconds
                                .toDouble(),
                          ),
                      max: _controller.value.duration.inMilliseconds.toDouble(),
                      activeColor: Colors.redAccent,
                      inactiveColor: Colors.white30,
                      onChanged: (val) {
                        _controller.seekTo(Duration(milliseconds: val.toInt()));
                      },
                    ),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          _formatDuration(_controller.value.position),
                          style: const TextStyle(
                              color: Colors.white, fontSize: 12),
                        ),
                        Text(
                          _formatDuration(_controller.value.duration),
                          style: const TextStyle(
                              color: Colors.white, fontSize: 12),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}
