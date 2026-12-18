import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:retroshare/apiUtils/gxs_content.dart';
import 'package:retroshare/common/rs_tokens.dart';
import 'package:retroshare/provider/auth.dart';
import 'package:retroshare/ui/circle_link_screen.dart';
import 'package:retroshare/ui/gxs/gxs_body.dart';
import 'package:retroshare_api_wrapper/retroshare.dart';

/// What a forum or channel page shows above its posts: the description, the
/// circle it is restricted to if any, and the button to subscribe to it or
/// unsubscribe from it.
class GxsGroupBar extends StatelessWidget {
  const GxsGroupBar({
    required this.kind,
    required this.subscribed,
    required this.description,
    required this.busy,
    required this.onSubscribe,
    this.group,
    super.key,
  });

  /// The group, for its restriction to a circle.
  final GxsGroup? group;

  final GxsContentKind kind;
  final bool subscribed;
  final String description;
  final bool busy;
  final void Function(bool subscribe) onSubscribe;

  static final _withLink =
      RegExp(r'(https?://|www\.|retroshare://)', caseSensitive: false);

  @override
  Widget build(BuildContext context) {
    final rs = context.rs;
    return Padding(
      padding: const EdgeInsets.all(RsScale.s4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (description.trim().isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: RsScale.s3),
              // With a link, drawn as a post so that the link opens and has
              // its menu; else six lines at most.
              child: _withLink.hasMatch(description)
                  ? GxsBody(
                      const HtmlEscape(HtmlEscapeMode.element)
                          .convert(description.trim())
                          .replaceAll('\n', '<br/>'),
                    )
                  : Text(
                      description.trim(),
                      maxLines: 6,
                      overflow: TextOverflow.ellipsis,
                      style:
                          TextStyle(fontSize: RsScale.tRow, color: rs.inkBody),
                    ),
            ),
          if (group?.restrictedToCircle ?? false)
            _CircleLine(kind: kind, circleId: group!.circleId)
          else if (group?.circleType == 3)
            Padding(
              padding: const EdgeInsets.only(bottom: RsScale.s3),
              child: Text(
                'Restricted to the friend nodes of its author: only they get '
                'its posts.',
                style: TextStyle(fontSize: RsScale.tMeta, color: rs.inkDim),
              ),
            ),
          if (!subscribed)
            Padding(
              padding: const EdgeInsets.only(bottom: RsScale.s3),
              child: Text(
                'This phone is not subscribed to this ${kind.noun}: it has '
                'none of its posts. Subscribed, it gets those of the last 15 '
                'days from the friends that serve it.',
                style: TextStyle(fontSize: RsScale.tMeta, color: rs.inkDim),
              ),
            ),
          if (subscribed)
            OutlinedButton(
              onPressed: busy ? null : () => onSubscribe(false),
              child: const Text('Unsubscribe'),
            )
          else
            FilledButton(
              onPressed: busy ? null : () => onSubscribe(true),
              child: const Text('Subscribe'),
            ),
        ],
      ),
    );
  }
}

/// "Restricted to the circle <name>": its name asked to the core; a tap
/// opens the circle's page.
class _CircleLine extends StatefulWidget {
  const _CircleLine({required this.kind, required this.circleId});

  final GxsContentKind kind;
  final String circleId;

  @override
  State<_CircleLine> createState() => _CircleLineState();
}

class _CircleLineState extends State<_CircleLine> {
  String? _name;

  @override
  void initState() {
    super.initState();
    final token =
        Provider.of<AccountCredentials>(context, listen: false).authtoken;
    if (token != null) unawaited(_loadName(token));
  }

  Future<void> _loadName(AuthToken token) async {
    try {
      final answer = await rsApiCall(
        '/rsGxsCircles/getCircleDetails',
        authToken: token,
        params: {'id': widget.circleId},
      );
      final details = answer['details'];
      final name = details is Map ? '${details['mCircleName'] ?? ''}'.trim() : '';
      if (mounted && answer['retval'] == true && name.isNotEmpty) {
        setState(() => _name = name);
      }
    } catch (_) {
      // The circle is not on this phone: the line says so.
    }
  }

  @override
  Widget build(BuildContext context) {
    final rs = context.rs;
    final name = _name;
    return Padding(
      padding: const EdgeInsets.only(bottom: RsScale.s3),
      child: InkWell(
        onTap: () => Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) =>
                CircleLinkScreen(circleId: widget.circleId, name: name ?? ''),
          ),
        ),
        child: Row(
          children: [
            Icon(Icons.group_work_outlined, size: 18, color: rs.inkDim),
            const SizedBox(width: RsScale.s2),
            Expanded(
              child: Text(
                name == null
                    ? 'Restricted to a circle this phone does not know yet: '
                        'only its members get the posts of this '
                        '${widget.kind.noun}.'
                    : 'Restricted to the circle $name: only its members get the '
                        'posts of this ${widget.kind.noun}.',
                style: TextStyle(fontSize: RsScale.tMeta, color: rs.inkDim),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
