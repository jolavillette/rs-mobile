import 'dart:async';

import 'package:flutter/material.dart';
import 'package:retroshare/apiUtils/channel_auto_download.dart';

/// The limits of the channels' auto download, for Preferences, Forums and
/// channels: the largest file downloaded by itself, and Wi-Fi only. The
/// channels themselves are turned on in their menu.
class ChannelAutoDownloadCard extends StatefulWidget {
  const ChannelAutoDownloadCard({super.key});

  @override
  State<ChannelAutoDownloadCard> createState() =>
      _ChannelAutoDownloadCardState();
}

class _ChannelAutoDownloadCardState extends State<ChannelAutoDownloadCard> {
  int? _maxMb;
  bool? _wifiOnly;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final maxMb = await autoDownloadMaxMb();
    final wifiOnly = await autoDownloadWifiOnly();
    if (mounted) {
      setState(() {
        _maxMb = maxMb;
        _wifiOnly = wifiOnly;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final maxMb = _maxMb;
    return Card(
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(
          color: theme.colorScheme.outlineVariant.withAlpha(128),
        ),
      ),
      color: theme.colorScheme.surfaceContainerHighest.withAlpha(50),
      child: Column(
        children: [
          const ListTile(
            leading: Icon(Icons.download_for_offline_outlined),
            title: Text(
              'Channel auto download',
              style: TextStyle(fontWeight: FontWeight.w600),
            ),
            subtitle: Text(
              'Turned on channel by channel, in the menu of the channel: '
              'the files of its new posts are downloaded by themselves.',
            ),
          ),
          ListTile(
            title: const Text('Largest file'),
            trailing: maxMb == null
                ? null
                : DropdownButton<int>(
                    value: autoDownloadLimitsMb.contains(maxMb)
                        ? maxMb
                        : defaultAutoDownloadMaxMb,
                    items: [
                      for (final mb in autoDownloadLimitsMb)
                        DropdownMenuItem(
                          value: mb,
                          child: Text(mb >= 1000 ? '${mb ~/ 1000} GB' : '$mb MB'),
                        ),
                    ],
                    onChanged: (mb) async {
                      if (mb == null) return;
                      await setAutoDownloadMaxMb(mb);
                      if (mounted) setState(() => _maxMb = mb);
                    },
                  ),
          ),
          SwitchListTile(
            title: const Text('Wi-Fi only'),
            subtitle: const Text(
              'On mobile data, the files wait for Wi-Fi.',
            ),
            value: _wifiOnly ?? true,
            onChanged: _wifiOnly == null
                ? null
                : (on) async {
                    await setAutoDownloadWifiOnly(on);
                    if (mounted) setState(() => _wifiOnly = on);
                  },
          ),
        ],
      ),
    );
  }
}
