import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:retroshare/apiUtils/app_update.dart';
import 'package:retroshare/apiUtils/gxs_content.dart';
import 'package:retroshare/apiUtils/gxs_sync.dart';
import 'package:retroshare/provider/auth.dart';

/// The updates of the app, from the channel RhizoLink Updates: the version
/// installed, the newest one posted, and the button that downloads it
/// through RetroShare and hands it to Android's installer.
class AppUpdateScreen extends StatefulWidget {
  const AppUpdateScreen({this.installNow = false, super.key});

  /// Opened from the notification of a downloaded update: the user's tap is
  /// the go, the newest version is installed at once.
  final bool installNow;

  @override
  State<AppUpdateScreen> createState() => _AppUpdateScreenState();
}

class _AppUpdateScreenState extends State<AppUpdateScreen> {
  UpdateCheck? _check;
  bool? _auto;
  bool _checking = false;
  bool _downloading = false;
  double? _progress;
  String? _status;
  bool _installAsked = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _refresh());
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
    setState(() => _checking = true);
    try {
      // The newest posts first: the friends online are asked for them, and
      // they take a few seconds to come.
      await requestGxsSync(token, [GxsContentKind.channels]);
      await Future<void>.delayed(const Duration(seconds: 5));
      final check = await checkForUpdate(token);
      if (mounted) setState(() => _check = check);
      final update = check.update;
      if (widget.installNow &&
          !_installAsked &&
          check.state == UpdateState.available &&
          update != null) {
        _installAsked = true;
        unawaited(_install(update));
      }
    } catch (e) {
      debugPrint('Updates: $e');
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  Future<void> _install(AppUpdate update) async {
    final token =
        Provider.of<AccountCredentials>(context, listen: false).authtoken;
    if (token == null) return;
    if (!await ensureCanInstall()) {
      if (!mounted) return;
      setState(
        () => _status = 'Allow it to install apps, then tap Install again.',
      );
      return;
    }
    setState(() {
      _downloading = true;
      _progress = null;
      _status = null;
    });
    try {
      final path = await downloadUpdate(
        token,
        update,
        onProgress: (fraction) {
          if (mounted) setState(() => _progress = fraction);
        },
      );
      await installUpdate(path);
    } catch (e) {
      debugPrint('Updates: $e');
      if (mounted) setState(() => _status = 'Not installed.');
    } finally {
      if (mounted) setState(() => _downloading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final check = _check;
    final update =
        check?.state == UpdateState.available ? check?.update : null;
    final installed = ownVersion.isEmpty ? 'unknown' : ownVersion;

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
          const Text('Source: channel RhizoLink Updates'),
          const SizedBox(height: 8),
          SelectableText('Installed: $installed'),
          if (update != null) ...[
            const SizedBox(height: 8),
            SelectableText('Available: ${update.version}'),
            const SizedBox(height: 12),
            if (_downloading)
              LinearProgressIndicator(value: _progress)
            else
              FilledButton.icon(
                icon: const Icon(Icons.system_update),
                label: const Text('Install'),
                onPressed: () => _install(update),
              ),
          ],
          if (_status != null) ...[
            const SizedBox(height: 12),
            Text(_status!),
          ],
          const SizedBox(height: 16),
          OutlinedButton.icon(
            icon: const Icon(Icons.refresh),
            label: const Text('Check now'),
            onPressed: _checking || _downloading ? null : _refresh,
          ),
        ],
      ),
    );
  }
}
