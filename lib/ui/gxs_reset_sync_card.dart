import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:retroshare/apiUtils/gxs_sync.dart';
import 'package:retroshare/provider/auth.dart';

/// Reset sync, for Preferences, Forums and channels: the friends send their
/// whole lists of forums, channels, posts, circles and identities again, and
/// the phone asks for what it lacks. For a post or a circle that does not
/// come.
class GxsResetSyncCard extends StatelessWidget {
  const GxsResetSyncCard({super.key});

  Future<void> _reset(BuildContext context) async {
    final token =
        Provider.of<AccountCredentials>(context, listen: false).authtoken;
    if (token == null) return;
    final messenger = ScaffoldMessenger.of(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Reset sync?'),
        content: const Text(
          'The friends online send their whole lists of forums, channels, '
          'posts, circles and identities again, and the phone asks for what '
          'it lacks. It uses more data than a usual sync, on mobile data too.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Reset'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    final done = await resetAllSync(token);
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          done
              ? 'Sync reset: the friends online were asked for everything.'
              : 'This version of the core cannot reset the sync.',
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(
          color: theme.colorScheme.outlineVariant.withAlpha(128),
        ),
      ),
      color: theme.colorScheme.surfaceContainerHighest.withAlpha(50),
      child: ListTile(
        leading: const Icon(Icons.restart_alt),
        title: const Text(
          'Reset sync',
          style: TextStyle(fontWeight: FontWeight.w600),
        ),
        subtitle: const Text(
          'The friends send their whole lists of forums, channels, circles '
          'and identities again: for a post or a circle that does not come.',
        ),
        onTap: () => _reset(context),
      ),
    );
  }
}
