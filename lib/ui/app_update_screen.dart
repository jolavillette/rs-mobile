import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:retroshare/apiUtils/app_update.dart';
import 'package:retroshare/apiUtils/gxs_content.dart';
import 'package:retroshare/apiUtils/gxs_sync.dart';
import 'package:retroshare/provider/auth.dart';

/// Preferences > Updates: the switch of the automatic updates, the
/// installed version and the newest one of the channel of the updates,
/// Update (after a confirmation: the app closes for it) and Refresh.
class AppUpdateScreen extends StatefulWidget {
  const AppUpdateScreen({super.key});

  @override
  State<AppUpdateScreen> createState() => _AppUpdateScreenState();
}

class _AppUpdateScreenState extends State<AppUpdateScreen> {
  UpdateCheck? _check;
  bool? _auto;
  bool _checking = false;
  bool _installing = false;
  double? _progress;
  String? _status;
  StreamSubscription<String>? _failures;

  @override
  void initState() {
    super.initState();
    // Update comes back only when the installer refused the APK or the user
    // cancelled it; once it has the APK, the app is about to be replaced.
    _failures = installFailures.listen((message) {
      if (mounted) {
        setState(() {
          _installing = false;
          _status = message.isEmpty ? 'Not installed.' : 'Not installed: $message';
        });
      }
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => _refresh());
  }

  @override
  void dispose() {
    _failures?.cancel();
    super.dispose();
  }

  Future<void> _setAuto(bool on) async {
    await setAutoUpdates(on);
    if (mounted) setState(() => _auto = on);
  }

  Future<void> _refresh() async {
    final auto = await autoUpdatesOn();
    if (!mounted) return;
    setState(() => _auto = auto);
    final token =
        Provider.of<AccountCredentials>(context, listen: false).authtoken;
    if (token == null) return;
    setState(() {
      _checking = true;
      _status = null;
    });
    try {
      // The newest posts first: the friends online are asked for them, and
      // they take a few seconds to come.
      await requestGxsSync(token, [GxsContentKind.channels]);
      await Future<void>.delayed(const Duration(seconds: 5));
      final check = await checkForUpdate(token);
      if (mounted) setState(() => _check = check);
    } catch (e) {
      debugPrint('Updates: $e');
      if (mounted) setState(() => _check = null);
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  Future<void> _update(AppUpdate update) async {
    final go = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('Install ${update.version}?'),
        content: const Text('RetroShare closes for the update.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Install'),
          ),
        ],
      ),
    );
    if (go != true || !mounted) return;

    final token =
        Provider.of<AccountCredentials>(context, listen: false).authtoken;
    if (token == null) return;
    if (!await ensureCanInstall()) {
      if (!mounted) return;
      setState(
        () => _status = 'Allow it to install apps, then tap Update again.',
      );
      return;
    }
    // The user sees at once that Update was taken: handing the APK to
    // Android's installer alone takes some 30 seconds.
    setState(() {
      _installing = true;
      _progress = null;
      _status = 'Downloading…';
    });
    try {
      // Already there when the automatic updates downloaded it.
      final path = await downloadUpdate(
        token,
        update,
        onProgress: (fraction) {
          if (mounted) setState(() => _progress = fraction);
        },
      );
      if (mounted) {
        setState(() {
          _progress = null;
          _status = 'Installing… RetroShare closes in a moment.';
        });
      }
      await installUpdate(path);
    } catch (e) {
      debugPrint('Updates: $e');
      if (mounted) {
        setState(() {
          _installing = false;
          _status = 'Not installed.';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final check = _check;
    final update =
        check?.state == UpdateState.available ? check?.update : null;
    final installed = ownVersion.isEmpty ? 'unknown' : ownVersion;
    final latest = check == null || check.latest.isEmpty
        ? (_checking ? '…' : 'unknown')
        : check.latest == ownVersion
            ? 'same as installed'
            : check.latest;

    return Scaffold(
      appBar: AppBar(title: const Text('Updates')),
      body: ListView(
        // Down to above the system navigation bar.
        padding: EdgeInsets.fromLTRB(
          16,
          16,
          16,
          16 + MediaQuery.viewPaddingOf(context).bottom,
        ),
        children: [
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Automatic updates'),
            value: _auto ?? false,
            onChanged: _auto == null ? null : _setAuto,
          ),
          const SizedBox(height: 8),
          const Text('Source: channel RetroShare Bleeding Edge Updates'),
          const SizedBox(height: 8),
          SelectableText('Installed: $installed'),
          const SizedBox(height: 8),
          SelectableText('Latest: $latest'),
          const SizedBox(height: 16),
          if (_installing) ...[
            LinearProgressIndicator(value: _progress),
            const SizedBox(height: 16),
          ],
          Row(
            children: [
              FilledButton(
                onPressed: update == null || _installing || _checking
                    ? null
                    : () => _update(update),
                child: const Text('Update'),
              ),
              const SizedBox(width: 12),
              OutlinedButton(
                onPressed: _checking || _installing ? null : _refresh,
                child: const Text('Refresh'),
              ),
            ],
          ),
          if (_status != null) ...[
            const SizedBox(height: 12),
            Text(_status!),
          ],
        ],
      ),
    );
  }
}
