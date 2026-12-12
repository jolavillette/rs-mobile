import 'package:flutter/material.dart';
import 'package:retroshare/common/rs_tokens.dart';
import 'package:retroshare/provider/friend_requests.dart';

/// The friend requests on Home: the nodes that tried to connect without being
/// friends, each with Accept and Refuse. Nothing shows when there is none.
class FriendRequestsCard extends StatelessWidget {
  const FriendRequestsCard({super.key});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: FriendRequests.instance,
      builder: (context, _) {
        final requests = FriendRequests.instance.requests;
        if (requests.isEmpty) return const SizedBox.shrink();
        final rs = context.rs;
        final text = Theme.of(context).textTheme;
        return Container(
          margin: const EdgeInsets.only(bottom: RsScale.s4),
          padding: const EdgeInsets.all(RsScale.s3),
          decoration: BoxDecoration(
            color: rs.selectSoft,
            border: Border.all(color: rs.brand),
            borderRadius: BorderRadius.circular(RsScale.rMd),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('Friend requests', style: text.titleSmall),
              const SizedBox(height: RsScale.s1),
              Text(
                'These nodes tried to connect to you without being your '
                'friends. Accept only the ones you know. Refuse hides a '
                'request until the node tries again; Block hides the node '
                'for good.',
                style: text.bodySmall,
              ),
              for (final request in requests) ...[
                const Divider(),
                _RequestRow(request: request),
              ],
            ],
          ),
        );
      },
    );
  }
}

class _RequestRow extends StatefulWidget {
  const _RequestRow({required this.request});

  final FriendRequest request;

  @override
  State<_RequestRow> createState() => _RequestRowState();
}

class _RequestRowState extends State<_RequestRow> {
  bool _busy = false;

  Future<void> _accept() async {
    setState(() => _busy = true);
    final messenger = ScaffoldMessenger.of(context);
    final ok = await FriendRequests.instance.accept(widget.request);
    if (!mounted) return;
    setState(() => _busy = false);
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          ok
              ? '${FriendRequests.describe(widget.request)} is now your '
                  'friend. It shows in Network once connected.'
              : 'Could not add ${FriendRequests.describe(widget.request)}.',
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final request = widget.request;
    final time = request.time;
    final when = '${time.day.toString().padLeft(2, '0')}/'
        '${time.month.toString().padLeft(2, '0')} '
        '${time.hour.toString().padLeft(2, '0')}:'
        '${time.minute.toString().padLeft(2, '0')}';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(FriendRequests.describe(request), style: text.titleSmall),
        Text(
          'PGP id ${request.pgpId}'
          '${request.address.isNotEmpty ? ', from ${request.address}' : ''}'
          ', $when',
          style: text.bodySmall,
        ),
        const SizedBox(height: RsScale.s1),
        Wrap(
          alignment: WrapAlignment.end,
          spacing: RsScale.s2,
          children: [
            TextButton(
              onPressed: _busy
                  ? null
                  : () => FriendRequests.instance.block(request),
              child: const Text('Block'),
            ),
            OutlinedButton(
              onPressed: _busy
                  ? null
                  : () => FriendRequests.instance.refuse(request),
              child: const Text('Refuse'),
            ),
            FilledButton(
              onPressed: _busy ? null : _accept,
              child: const Text('Accept'),
            ),
          ],
        ),
      ],
    );
  }
}
