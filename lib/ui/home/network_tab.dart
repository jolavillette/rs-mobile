import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:retroshare/common/avatar_image.dart';
import 'package:retroshare/common/image_picker_dialog.dart';
import 'package:retroshare/common/node_avatar.dart';
import 'package:retroshare/common/rs_tokens.dart';
import 'package:retroshare/provider/auth.dart';
import 'package:retroshare/provider/friend_location.dart';
import 'package:retroshare/provider/node_avatars.dart';
import 'package:retroshare/provider/room.dart';
import 'package:retroshare_api_wrapper/retroshare.dart';

/// The web UI's presence values: 0 offline, 1 away, 2 busy, 3 online,
/// 4 inactive.
String statusLabel(int status, bool isOnline) {
  final value = status == 0 && isOnline ? 3 : status;
  return const ['Offline', 'Away', 'Busy', 'Online', 'Inactive']
          .elementAtOrNull(value) ??
      (isOnline ? 'Online' : 'Offline');
}

Color statusColor(BuildContext context, int status, bool isOnline) {
  final rs = context.rs;
  final value = status == 0 && isOnline ? 3 : status;
  switch (value) {
    case 1:
    case 4:
      return rs.warn;
    case 2:
      return rs.down;
    case 3:
      return rs.up;
    default:
      return rs.inkFaint;
  }
}

/// A friend as the web UI lists it: one person (PGP key) with all their
/// devices (locations).
class _Friend {
  _Friend(this.gpgId, this.locations);

  final String gpgId;
  final List<Location> locations;

  String get name {
    for (final l in locations) {
      if (l.accountName.trim().isNotEmpty) return l.accountName.trim();
    }
    return 'Unknown';
  }

  bool get isOnline => locations.any((l) => l.isOnline);

  bool get pendingValidation =>
      locations.every((l) => l.statusMessage == 'Validation pending');

  /// The device to talk to: an online one first.
  Location get mainLocation =>
      locations.firstWhere((l) => l.isOnline, orElse: () => locations.first);

  int get status => mainLocation.status;

  String get customState => pendingValidation ? '' : mainLocation.statusMessage;
}

/// Network, as in the web UI: my presence, then my friends (online first) or
/// my direct chats with them.
class NetworkTab extends StatefulWidget {
  const NetworkTab({required this.open, this.onOpenPeerChat, super.key});

  final void Function(String route, {Object? arguments}) open;
  final Future<void> Function(Location location)? onOpenPeerChat;

  @override
  State<NetworkTab> createState() => _NetworkTabState();
}

enum _View { network, chats }

class _NetworkTabState extends State<NetworkTab> with WidgetsBindingObserver {
  /// The friend list is read again at this pace while the app is on screen:
  /// connections, disconnections and names that arrive after the first
  /// connection show up without leaving the page.
  static const _refreshPeriod = Duration(seconds: 15);
  Timer? _refreshTimer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _startRefresh();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_refreshHomes());
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _refreshTimer?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _refreshFriends();
      _startRefresh();
    } else {
      _refreshTimer?.cancel();
      _refreshTimer = null;
    }
  }

  void _startRefresh() {
    _refreshTimer?.cancel();
    _refreshTimer = Timer.periodic(_refreshPeriod, (_) => _refreshFriends());
  }

  void _refreshFriends() {
    if (!mounted) return;
    unawaited(
      Provider.of<FriendLocations>(context, listen: false)
          .fetchfriendLocation(),
    );
    unawaited(_refreshHomes());
  }

  /// The connected nodes that serve this phone as its home (MobileLink),
  /// lower case; null until the core answered, or with an older core:
  /// then no node is flagged.
  Set<String>? _homes;

  Future<void> _refreshHomes() async {
    final token =
        Provider.of<AccountCredentials>(context, listen: false).authtoken;
    if (token == null) return;
    try {
      final answer =
          await rsApiCall('/rsMobileLink/getHomes', authToken: token);
      final homes = answer['homes'];
      if (homes is! List) return;
      final serving = <String>{
        for (final home in homes)
          if (home is Map &&
              home['mServing'] == true &&
              home['mPeerId'] is String)
            (home['mPeerId'] as String).toLowerCase(),
      };
      if (mounted) setState(() => _homes = serving);
    } catch (e) {
      debugPrint('Cannot read the homes: $e');
    }
  }

  /// Whether [node] is connected and does not serve this phone as its home.
  /// The core knows it of the connected nodes only.
  bool _notHome(Location node) {
    final homes = _homes;
    return homes != null &&
        node.isOnline &&
        !homes.contains(node.rsPeerId.toLowerCase());
  }

  Widget _notHomeButton(BuildContext context, String name) => IconButton(
        tooltip: 'Not a home: costs battery',
        icon: Icon(Icons.battery_alert, color: context.rs.warn, size: 20),
        onPressed: () => _explainNotHome(context, name),
      );

  void _explainNotHome(BuildContext context, String name) {
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Not a home node'),
        content: SingleChildScrollView(
          child: Text(
            '$name does not spare this phone: it runs a RetroShare without '
            'the phone support (MobileLink), or it does not accept to serve '
            'phones.\n\n'
            'Battery: with a home, the phone sleeps in the background and only '
            'wakes up for a short keep-alive every few minutes; the home keeps '
            'the room traffic for later. A node that is not a home sends '
            'everything at once: searches, tunnel requests, room traffic, '
            'heartbeats. Each packet wakes the phone up, which costs battery '
            'and mobile data as long as this link is up.\n\n'
            'Messages: when the phone sleeps anyway (another friend is its '
            'home), this link drops and the phone does not call this node back '
            'in the background: its messages wait until you open the app.\n\n'
            'If none of your friends is a home, the phone stays awake in the '
            'background and the battery drains much faster.',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('OK'),
          ),
        ],
      ),
    );
  }

  _View _view = _View.network;
  String _search = '';

  /// Friends whose nodes the user unfolded; every friend starts folded, as
  /// the profiles of the desktop's friend list.
  final Set<String> _unfolded = {};

  List<_Friend> _friends(List<Location> locations) {
    final byGpg = <String, List<Location>>{};
    for (final l in locations) {
      final key = l.rsGpgId.isEmpty ? l.rsPeerId : l.rsGpgId;
      byGpg.putIfAbsent(key, () => []).add(l);
    }
    final friends = byGpg.entries.map((e) => _Friend(e.key, e.value)).toList()
      ..sort((a, b) {
        if (a.isOnline != b.isOnline) return a.isOnline ? -1 : 1;
        return a.name.toLowerCase().compareTo(b.name.toLowerCase());
      });
    final search = _search.toLowerCase();
    return friends.where((f) => f.name.toLowerCase().contains(search)).toList();
  }

  Future<void> _openChat(Location location) async {
    if (widget.onOpenPeerChat != null) {
      await widget.onOpenPeerChat!(location);
    } else {
      widget.open('/peer_chat', arguments: {'location': location});
    }
  }

  @override
  Widget build(BuildContext context) {
    final locations = context.watch<FriendLocations>().friendlist;
    final roomChat = context.watch<RoomChatLobby>();
    final friends = _friends(locations);
    final unreadChats = roomChat.peerUnreadCount;

    return Column(
      children: [
        const _OwnProfileCard(),
        Padding(
          padding: const EdgeInsets.fromLTRB(
            RsScale.s4,
            RsScale.s2,
            RsScale.s4,
            RsScale.s2,
          ),
          child: Column(
            children: [
              TextField(
                decoration: InputDecoration(
                  isDense: true,
                  prefixIcon: const Icon(Icons.search),
                  hintText: _view == _View.network
                      ? 'Search friends'
                      : 'Search chats',
                ),
                onChanged: (value) => setState(() => _search = value),
              ),
              const SizedBox(height: RsScale.s2),
              SizedBox(
                width: double.infinity,
                child: SegmentedButton<_View>(
                  segments: [
                    const ButtonSegment(
                      value: _View.network,
                      icon: Icon(Icons.people_outline),
                      label: Text('Network'),
                    ),
                    ButtonSegment(
                      value: _View.chats,
                      icon: unreadChats > 0
                          ? Badge(
                              label: Text('$unreadChats'),
                              child: const Icon(Icons.forum_outlined),
                            )
                          : const Icon(Icons.forum_outlined),
                      label: const Text('Chats'),
                    ),
                  ],
                  selected: {_view},
                  showSelectedIcon: false,
                  onSelectionChanged: (s) => setState(() => _view = s.first),
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: _view == _View.network
              ? _networkList(context, friends)
              : _chatsList(context, friends, roomChat),
        ),
      ],
    );
  }

  Widget _empty(BuildContext context, String text) => Center(
        child: Text(text, style: Theme.of(context).textTheme.bodyMedium),
      );

  /// Friends, each with their nodes (devices) under them, as the desktop's
  /// friend list: folded at first. A tap on a friend opens their profile,
  /// the arrow unfolds their nodes; a tap on a node opens that node.
  Widget _networkList(BuildContext context, List<_Friend> friends) {
    if (friends.isEmpty) return _empty(context, 'No friends found');
    final rs = context.rs;
    final text = Theme.of(context).textTheme;
    final rows = <Widget>[];
    for (final f in friends) {
      final folded = !_unfolded.contains(f.gpgId);
      final online = f.locations.where((l) => l.isOnline).length;
      final count = f.locations.length;
      final summary = f.pendingValidation
          ? 'Pending validation'
          : '$count node${count == 1 ? '' : 's'}'
              '${online > 0 ? ', $online online' : ''}'
              '${f.customState.isNotEmpty ? ' · ${f.customState}' : ''}';
      rows.add(
        ListTile(
          leading: NodeAvatar(
            name: f.name,
            nodeIds: [for (final l in f.locations) l.rsPeerId],
            statusColor: f.pendingValidation
                ? rs.warn
                : statusColor(context, f.status, f.isOnline),
          ),
          title: Text(
            f.name,
            style: TextStyle(
              color: f.isOnline ? rs.ink : rs.inkDim,
              fontWeight: f.isOnline ? FontWeight.w600 : FontWeight.w400,
            ),
          ),
          subtitle: Text(summary, maxLines: 1, overflow: TextOverflow.ellipsis),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (f.locations.any(_notHome))
                _notHomeButton(
                  context,
                  f.locations.length == 1 ? f.name : 'A node of ${f.name}',
                ),
              IconButton(
                tooltip: folded ? 'Show the nodes' : 'Hide the nodes',
                icon: Icon(folded ? Icons.expand_more : Icons.expand_less),
                onPressed: () => setState(() {
                  if (!_unfolded.remove(f.gpgId)) _unfolded.add(f.gpgId);
                }),
              ),
            ],
          ),
          onTap: () =>
              widget.open('/friend_profile', arguments: {'gpgId': f.gpgId}),
        ),
      );
      if (folded) continue;
      final nodes = [...f.locations]..sort((a, b) {
          if (a.isOnline != b.isOnline) return a.isOnline ? -1 : 1;
          return a.locationName
              .toLowerCase()
              .compareTo(b.locationName.toLowerCase());
        });
      for (final node in nodes) {
        rows.add(
          ListTile(
            dense: true,
            contentPadding: const EdgeInsets.only(
              left: RsScale.s6 + RsScale.s5,
              right: RsScale.s4,
            ),
            leading: NodeAvatar(
              name: node.locationName,
              nodeIds: [node.rsPeerId],
              radius: 13,
              statusColor: statusColor(context, node.status, node.isOnline),
            ),
            title: Text(
              node.locationName.isEmpty ? 'Unnamed node' : node.locationName,
              style: text.bodyMedium?.copyWith(
                color: node.isOnline ? rs.ink : rs.inkDim,
              ),
            ),
            subtitle: Text(
              node.statusMessage == 'Validation pending'
                  ? 'Validation pending'
                  : statusLabel(node.status, node.isOnline),
              style: text.bodySmall,
            ),
            trailing: node.isOnline
                ? Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (_notHome(node))
                        _notHomeButton(
                          context,
                          node.locationName.isEmpty
                              ? 'This node'
                              : node.locationName,
                        ),
                      IconButton(
                        tooltip: 'Chat with this node',
                        icon: const Icon(Icons.chat_bubble_outline, size: 20),
                        onPressed: () => _openChat(node),
                      ),
                    ],
                  )
                : null,
            onTap: () => widget.open(
              '/friend_location_detail',
              arguments: {'location': node},
            ),
          ),
        );
      }
    }
    return ListView(children: rows);
  }

  Widget _chatsList(
    BuildContext context,
    List<_Friend> friends,
    RoomChatLobby roomChat,
  ) {
    final chats = roomChat.peerChats;
    final withChat = <(_Friend, Location, Chat)>[];
    for (final f in friends) {
      for (final l in f.locations) {
        final chat = chats[l.rsPeerId] ?? chats[l.rsPeerId.toLowerCase()];
        if (chat != null) withChat.add((f, l, chat));
      }
    }
    if (withChat.isEmpty) return _empty(context, 'No active chats found');
    return ListView.builder(
      itemCount: withChat.length,
      itemBuilder: (context, i) {
        final (f, l, chat) = withChat[i];
        final unread = chat.unreadCount;
        return ListTile(
          leading: NodeAvatar(
            name: f.name,
            nodeIds: [l.rsPeerId],
            statusColor: statusColor(context, l.status, l.isOnline),
          ),
          title: Text(f.name),
          subtitle: Text(
            l.locationName,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          trailing: unread > 0 ? Badge(label: Text('$unread')) : null,
          onTap: () {
            roomChat.resetPeerUnreadCount(chat.chatId!);
            _openChat(l);
          },
        );
      },
    );
  }
}

/// My presence, as on top of the web UI's Network page: the avatar of my
/// node, name (location), a status dot, and my status message. A tap on the
/// avatar changes the status (Online / Away / Busy) or the avatar.
class _OwnProfileCard extends StatefulWidget {
  const _OwnProfileCard();

  @override
  State<_OwnProfileCard> createState() => _OwnProfileCardState();
}

class _OwnProfileCardState extends State<_OwnProfileCard> {
  int _status = 3;
  String _customState = '';

  AuthToken? get _authToken =>
      Provider.of<AccountCredentials>(context, listen: false).authtoken;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final authToken = _authToken;
    if (authToken == null) return;
    try {
      final status = await RsStatus.getOwnStatus(authToken);
      final custom = await RsChats.getOwnCustomStateString(authToken);
      if (!mounted) return;
      setState(() {
        _status = status == 0 ? 3 : status;
        _customState = custom;
      });
    } catch (e) {
      debugPrint('Cannot read my presence: $e');
    }
  }

  Future<void> _setStatus(int status) async {
    final authToken = _authToken;
    if (authToken == null) return;
    try {
      if (await RsStatus.sendStatus(status, authToken) && mounted) {
        setState(() => _status = status);
      }
    } catch (e) {
      debugPrint('Cannot set my presence: $e');
    }
  }

  /// Menu values next to the presence ones.
  static const _changeAvatar = -1;
  static const _removeAvatar = -2;

  /// The picture picked becomes the avatar of this node, at the desktop's
  /// size.
  Future<void> _setAvatar(File? picture) async {
    Navigator.pop(context);
    if (picture == null) return;
    final avatar = await avatarFromFile(picture.path);
    if (avatar == null) {
      _say('This picture could not be read.');
      return;
    }
    await _storeAvatar(avatar);
  }

  Future<void> _storeAvatar(Uint8List avatar) async {
    final authToken = _authToken;
    if (authToken == null) return;
    try {
      if (!await NodeAvatars.instance.setOwn(avatar, authToken)) {
        _say('The avatar was refused.');
      }
    } catch (e) {
      debugPrint('Cannot set the avatar of my node: $e');
      _say('The avatar could not be changed.');
    }
  }

  void _say(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _editCustomState() async {
    final controller = TextEditingController(text: _customState);
    final value = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Status message'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(hintText: 'Set custom status...'),
          onSubmitted: (v) => Navigator.of(dialogContext).pop(v),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.of(dialogContext).pop(controller.text),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    controller.dispose();
    final authToken = _authToken;
    if (value == null || authToken == null) return;
    try {
      await RsChats.setCustomStateString(value.trim(), authToken);
      if (mounted) setState(() => _customState = value.trim());
    } catch (e) {
      debugPrint('Cannot set my status message: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final rs = context.rs;
    final text = Theme.of(context).textTheme;
    final account = context.watch<AccountCredentials>().loggedinAccount;
    final name = account == null
        ? 'Loading...'
        : '${account.pgpName} (${account.locationName})';

    return Container(
      padding: const EdgeInsets.fromLTRB(
        RsScale.s4,
        RsScale.s3,
        RsScale.s4,
        RsScale.s3,
      ),
      decoration: BoxDecoration(
        color: rs.surface,
        border: Border(bottom: BorderSide(color: rs.line)),
      ),
      child: Row(
        children: [
          PopupMenuButton<int>(
            tooltip: 'Status: ${statusLabel(_status, true)}. Tap to change '
                'it or the avatar.',
            onSelected: (value) {
              switch (value) {
                case _changeAvatar:
                  imagePickerDialog(context, _setAvatar, imageQuality: 100);
                case _removeAvatar:
                  _storeAvatar(Uint8List(0));
                default:
                  _setStatus(value);
              }
            },
            itemBuilder: (_) => [
              for (final (value, label) in const [
                (3, 'Online'),
                (1, 'Away'),
                (2, 'Busy'),
              ])
                CheckedPopupMenuItem(
                  value: value,
                  checked: _status == value,
                  child: Row(
                    children: [
                      Icon(
                        Icons.circle,
                        size: 12,
                        color: statusColor(context, value, true),
                      ),
                      const SizedBox(width: RsScale.s2),
                      Text(label),
                    ],
                  ),
                ),
              const PopupMenuDivider(),
              const PopupMenuItem(
                value: _changeAvatar,
                child: Text('Change avatar'),
              ),
              const PopupMenuItem(
                value: _removeAvatar,
                child: Text('Remove avatar'),
              ),
            ],
            child: NodeAvatar(
              name: account?.pgpName ?? '',
              own: true,
              statusColor: statusColor(context, _status, true),
            ),
          ),
          const SizedBox(width: RsScale.s3),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  name,
                  style: text.titleSmall,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                InkWell(
                  onTap: _editCustomState,
                  child: Text(
                    _customState.isEmpty
                        ? 'Set custom status...'
                        : _customState,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: text.bodySmall?.copyWith(
                      color: _customState.isEmpty ? rs.inkFaint : rs.inkDim,
                      fontStyle: _customState.isEmpty
                          ? FontStyle.italic
                          : FontStyle.normal,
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
