import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:retroshare/common/node_avatar.dart';
import 'package:retroshare/common/rs_tokens.dart';
import 'package:retroshare/provider/auth.dart';
import 'package:retroshare/provider/friend_location.dart';
import 'package:retroshare/ui/home/network_tab.dart'
    show statusColor, statusLabel;
import 'package:retroshare_api_wrapper/retroshare.dart';

/// A friend as a person, the desktop's profile details: their profile key,
/// their nodes, and what acts on the friend as a whole (send a message,
/// remove the friend with all their nodes). What acts on one node only is on
/// that node's page.
class FriendProfileScreen extends StatefulWidget {
  const FriendProfileScreen({required this.gpgId, super.key});

  /// The friend's PGP id; for a friend added with a short ID whose key has
  /// not come yet, the SSL id of their only node.
  final String gpgId;

  @override
  State<FriendProfileScreen> createState() => _FriendProfileScreenState();
}

class _FriendProfileScreenState extends State<FriendProfileScreen> {
  String _fingerprint = '';
  bool _removing = false;

  List<Location> _nodes(BuildContext context, {bool listen = true}) {
    final all = listen
        ? context.watch<FriendLocations>().friendlist
        : Provider.of<FriendLocations>(context, listen: false).friendlist;
    return [
      for (final l in all)
        if ((l.rsGpgId.isEmpty ? l.rsPeerId : l.rsGpgId) == widget.gpgId) l,
    ];
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _readFingerprint());
  }

  /// The profile key's fingerprint, read from one of the friend's nodes.
  Future<void> _readFingerprint() async {
    final authToken = Provider.of<AccountCredentials>(
      context,
      listen: false,
    ).authtoken;
    final nodes = _nodes(context, listen: false);
    if (authToken == null || nodes.isEmpty) return;
    try {
      final res = await rsApiCall(
        '/rsPeers/getPeerDetails',
        authToken: authToken,
        params: {'sslId': nodes.first.rsPeerId},
      );
      final det = res['det'];
      final fpr = det is Map ? '${det['fpr'] ?? ''}' : '';
      if (!mounted || RegExp(r'^0*$').hasMatch(fpr)) return;
      final upper = fpr.toUpperCase();
      setState(() {
        _fingerprint = [
          for (var i = 0; i < upper.length; i += 4)
            upper.substring(i, i + 4 > upper.length ? upper.length : i + 4),
        ].join(' ');
      });
    } catch (e) {
      debugPrint('Cannot read the profile of ${widget.gpgId}: $e');
    }
  }

  void _openNode(Location node) {
    Navigator.of(context)
        .pushNamed('/friend_location_detail', arguments: {'location': node});
  }

  void _sendMessage(List<Location> nodes) {
    final node = nodes.firstWhere((l) => l.isOnline, orElse: () => nodes.first);
    Navigator.of(context)
        .pushNamed('/peer_chat', arguments: {'location': node});
  }

  /// Removes the friend with all their nodes, as the desktop's "Remove
  /// Friend". A friend still waiting for validation may be known by node
  /// only: their nodes are then removed one by one.
  Future<void> _removeFriend(String name, List<Location> nodes) async {
    final authToken = Provider.of<AccountCredentials>(
      context,
      listen: false,
    ).authtoken;
    final friends = Provider.of<FriendLocations>(context, listen: false);
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);
    final count = nodes.length;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Remove friend'),
        content: Text(
          'Remove $name and ${count == 1 ? 'their node' : 'their $count nodes'}'
          ' from your friends? You will need their RetroShare ID to add them '
          'again.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (confirmed != true || authToken == null) return;
    setState(() => _removing = true);
    var removed = false;
    try {
      final pgpId = nodes.first.rsGpgId;
      if (pgpId.isNotEmpty) {
        final res = await rsApiCall(
          '/rsPeers/removeFriend',
          authToken: authToken,
          params: {'pgpId': pgpId},
        );
        removed = res['retval'] == true;
      }
      if (!removed) {
        for (final node in nodes) {
          final res = await rsApiCall(
            '/rsPeers/removeFriendLocation',
            authToken: authToken,
            params: {'sslId': node.rsPeerId},
          );
          removed = removed || res['retval'] == true;
        }
      }
    } catch (e) {
      debugPrint('Error removing a friend: $e');
    }
    if (!mounted) return;
    setState(() => _removing = false);
    if (!removed) {
      messenger.showSnackBar(
        const SnackBar(content: Text('Could not remove this friend.')),
      );
      return;
    }
    await friends.fetchfriendLocation();
    navigator.pop();
  }

  @override
  Widget build(BuildContext context) {
    final rs = context.rs;
    final text = Theme.of(context).textTheme;
    final nodes = _nodes(context)
      ..sort((a, b) {
        if (a.isOnline != b.isOnline) return a.isOnline ? -1 : 1;
        return a.locationName.toLowerCase().compareTo(
          b.locationName.toLowerCase(),
        );
      });
    if (nodes.isEmpty) {
      return Scaffold(
        appBar: AppBar(title: const Text('Friend')),
        body: const Center(child: Text('This friend is no longer listed.')),
      );
    }
    final name = nodes
        .map((l) => l.accountName.trim())
        .firstWhere((n) => n.isNotEmpty, orElse: () => 'Unknown');
    final pending = nodes.every((l) => l.statusMessage == 'Validation pending');
    final online = nodes.where((l) => l.isOnline).length;
    final pgpId = nodes.first.rsGpgId;

    Widget info(String label, String value) => Padding(
      padding: const EdgeInsets.only(bottom: RsScale.s2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: text.labelMedium),
          SelectableText(
            value,
            style: TextStyle(
              fontFamily: RsScale.fontMono,
              fontSize: RsScale.tMeta,
              color: rs.inkBody,
            ),
          ),
        ],
      ),
    );

    return Scaffold(
      appBar: AppBar(title: Text(name)),
      // SafeArea: the last nodes and Remove friend stay above Android's
      // navigation bar.
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(RsScale.s4),
          children: [
            Center(
              child: NodeAvatar(
                name: name,
                nodeIds: [for (final l in nodes) l.rsPeerId],
                radius: 40,
                statusColor: pending
                    ? rs.warn
                    : statusColor(context, nodes.first.status, online > 0),
              ),
            ),
            const SizedBox(height: RsScale.s2),
            Center(child: Text(name, style: text.titleLarge)),
            Center(
              child: Text(
                pending
                    ? 'Validation pending: their profile key comes with the '
                          'first connection'
                    : '${nodes.length} node${nodes.length == 1 ? '' : 's'}'
                          '${online > 0 ? ', $online online' : ', offline'}',
                textAlign: TextAlign.center,
                style: text.bodySmall,
              ),
            ),
            const SizedBox(height: RsScale.s4),
            FilledButton.icon(
              onPressed: _removing ? null : () => _sendMessage(nodes),
              icon: const Icon(Icons.message_outlined),
              label: const Text('Send message'),
            ),
            const SizedBox(height: RsScale.s4),
            Text('Profile', style: text.titleSmall),
            const SizedBox(height: RsScale.s2),
            if (pgpId.isNotEmpty) info('PGP id', pgpId),
            if (_fingerprint.isNotEmpty) info('Fingerprint', _fingerprint),
            const SizedBox(height: RsScale.s2),
            Text('Nodes', style: text.titleSmall),
            for (final node in nodes)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: NodeAvatar(
                  name: node.locationName,
                  nodeIds: [node.rsPeerId],
                  radius: 16,
                  statusColor: statusColor(context, node.status, node.isOnline),
                ),
                title: Text(
                  node.locationName.isEmpty
                      ? 'Unnamed node'
                      : node.locationName,
                ),
                subtitle: Text(
                  node.statusMessage == 'Validation pending'
                      ? 'Validation pending'
                      : statusLabel(node.status, node.isOnline),
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => _openNode(node),
              ),
            const SizedBox(height: RsScale.s4),
            OutlinedButton.icon(
              onPressed: _removing ? null : () => _removeFriend(name, nodes),
              icon: const Icon(Icons.person_remove_outlined),
              label: const Text('Remove friend'),
              style: OutlinedButton.styleFrom(
                foregroundColor: Theme.of(context).colorScheme.error,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
