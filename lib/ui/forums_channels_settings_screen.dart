import 'package:flutter/material.dart';
import 'package:retroshare/apiUtils/post_notifications.dart';

/// Preferences > Forums and channels: whether their new posts give a
/// notification at once, also while the app is in the background.
class ForumsChannelsSettingsScreen extends StatelessWidget {
  const ForumsChannelsSettingsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Forums and channels')),
      body: ListView(
        // Down to above the system navigation bar.
        padding: EdgeInsets.fromLTRB(
          16,
          16,
          16,
          16 + MediaQuery.viewPaddingOf(context).bottom,
        ),
        children: const [PostNotificationsCard()],
      ),
    );
  }
}
