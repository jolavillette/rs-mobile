import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:retroshare/apiUtils/channel_auto_download.dart';
import 'package:retroshare/apiUtils/gxs_content.dart';
import 'package:retroshare/common/retroshare_links.dart';
import 'package:retroshare/common/rs_tokens.dart';
import 'package:retroshare/provider/auth.dart';

enum _GroupAction {
  copyLink,
  copyLinkAsText,
  allRead,
  allUnread,
  syncPeriod,
  storagePeriod,
  autoDownload,
  unsubscribe,
}

/// The menu of an open forum or channel: mark every post read or unread,
/// and, for a subscribed group, how far back posts are asked for and how
/// long they are kept. The periods are those the desktop offers.
class GxsGroupMenu extends StatelessWidget {
  const GxsGroupMenu({
    required this.content,
    required this.groupId,
    required this.subscribed,
    required this.posts,
    required this.onChanged,
    this.onUnsubscribe,
    super.key,
  });

  /// Null until the page has read the group.
  final GxsContent? content;
  final String groupId;
  final bool subscribed;

  /// Every post of the group the page knows.
  final List<GxsPostMeta> Function() posts;

  /// Called once the read marks have changed.
  final VoidCallback onChanged;

  /// Unsubscribes the page from the group, once the user confirmed it; no
  /// Unsubscribe entry without it.
  final VoidCallback? onUnsubscribe;

  /// Days, as the desktop's menus; 0 is no limit.
  static const Map<int, String> _periods = {
    5: '5 days',
    15: '2 weeks',
    30: '1 month',
    90: '3 months',
    180: '6 months',
    365: '1 year',
    1095: '3 years',
    1825: '5 years',
    0: 'Indefinitely',
  };

  Future<void> _run(BuildContext context, _GroupAction action) async {
    final content = this.content;
    if (content == null) return;
    final messenger = ScaffoldMessenger.of(context);
    try {
      switch (action) {
        case _GroupAction.copyLink:
        case _GroupAction.copyLinkAsText:
          await copyGxsLink(
            content,
            groupId,
            asText: action == _GroupAction.copyLinkAsText,
          );
        case _GroupAction.allRead:
        case _GroupAction.allUnread:
          await content.setAllRead(
            groupId,
            posts(),
            read: action == _GroupAction.allRead,
          );
          onChanged();
        case _GroupAction.syncPeriod:
          final current = await content.syncDays(groupId);
          if (!context.mounted) return;
          final days = await _choose(
            context,
            'Synchronise posts of last...',
            current,
          );
          if (days != null) await content.setSyncDays(groupId, days);
        case _GroupAction.storagePeriod:
          final current = await content.storageDays(groupId);
          if (!context.mounted) return;
          final days = await _choose(
            context,
            'Store posts for at most...',
            current,
          );
          if (days != null) await content.setStorageDays(groupId, days);
        case _GroupAction.autoDownload:
          await _autoDownload(context);
        case _GroupAction.unsubscribe:
          if (await confirmUnsubscribe(context, content.kind)) {
            onUnsubscribe?.call();
          }
      }
    } catch (error) {
      debugPrint('Group $groupId: $error');
      messenger.showSnackBar(
        const SnackBar(content: Text('The core did not take the change.')),
      );
    }
  }

  /// The switch of the channel's auto download, in a dialog that says the
  /// limits set in Preferences.
  Future<void> _autoDownload(BuildContext context) async {
    final locationId = Provider.of<AccountCredentials>(context, listen: false)
        .loggedinAccount
        ?.locationId;
    if (locationId == null) return;
    var on = (await autoDownloadChannels(locationId)).contains(groupId);
    final maxMb = await autoDownloadMaxMb();
    final wifiOnly = await autoDownloadWifiOnly();
    if (!context.mounted) return;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setState) => AlertDialog(
          title: const Text('Auto download'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Download the files of new posts'),
                value: on,
                onChanged: (value) async {
                  await setChannelAutoDownload(locationId, groupId, value);
                  setState(() => on = value);
                },
              ),
              Text(
                'Files up to $maxMb MB, '
                '${wifiOnly ? 'on Wi-Fi only' : 'on Wi-Fi or mobile data'}. '
                'Both are set in Preferences, Forums and channels.',
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Close'),
            ),
          ],
        ),
      ),
    );
  }

  /// The period picked among the desktop's, or null when the dialog is
  /// dismissed or the current one is picked again.
  Future<int?> _choose(BuildContext context, String title, int current) {
    return showDialog<int>(
      context: context,
      builder: (dialogContext) => SimpleDialog(
        title: Text(title, style: const TextStyle(fontSize: RsScale.tH3)),
        children: [
          for (final period in _periods.entries)
            ListTile(
              dense: true,
              leading: Icon(
                period.key == current
                    ? Icons.radio_button_checked
                    : Icons.radio_button_unchecked,
              ),
              title: Text(period.value),
              onTap: () => Navigator.pop(
                dialogContext,
                period.key == current ? null : period.key,
              ),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return PopupMenuButton<_GroupAction>(
      onSelected: (action) => _run(context, action),
      itemBuilder: (context) => [
        const PopupMenuItem(
          value: _GroupAction.copyLink,
          child: Text('Copy link'),
        ),
        const PopupMenuItem(
          value: _GroupAction.copyLinkAsText,
          child: Text('Copy link as text'),
        ),
        const PopupMenuDivider(),
        const PopupMenuItem(
          value: _GroupAction.allRead,
          child: Text('Mark all as read'),
        ),
        const PopupMenuItem(
          value: _GroupAction.allUnread,
          child: Text('Mark all as unread'),
        ),
        if (subscribed) ...[
          const PopupMenuDivider(),
          const PopupMenuItem(
            value: _GroupAction.syncPeriod,
            child: Text('Synchronise posts of last...'),
          ),
          const PopupMenuItem(
            value: _GroupAction.storagePeriod,
            child: Text('Store posts for at most...'),
          ),
          if (content?.kind == GxsContentKind.channels)
            const PopupMenuItem(
              value: _GroupAction.autoDownload,
              child: Text('Auto download...'),
            ),
          if (onUnsubscribe != null) ...[
            const PopupMenuDivider(),
            const PopupMenuItem(
              value: _GroupAction.unsubscribe,
              child: Text('Unsubscribe'),
            ),
          ],
        ],
      ],
    );
  }
}

/// Asks the user to confirm leaving a forum or a channel.
Future<bool> confirmUnsubscribe(
  BuildContext context,
  GxsContentKind kind, {
  String name = '',
}) async {
  final what = name.isEmpty ? 'this ${kind.noun}' : '"$name"';
  final go = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: Text('Unsubscribe from $what?'),
      content: Text(
        'This phone stops getting its posts. You can subscribe again from '
        'the list of ${kind.noun}s.',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialogContext, false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(dialogContext, true),
          child: const Text('Unsubscribe'),
        ),
      ],
    ),
  );
  return go == true;
}
