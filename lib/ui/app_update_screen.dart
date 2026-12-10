import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:retroshare/apiUtils/app_update.dart';
import 'package:retroshare/provider/auth.dart';

/// The updates of the app, from the channel RhizoLink Updates: the version
/// installed, the newest one posted, and the button that downloads it
/// through RetroShare and hands it to Android's installer.
class AppUpdateScreen extends StatefulWidget {
  const AppUpdateScreen({super.key});

  @override
  State<AppUpdateScreen> createState() => _AppUpdateScreenState();
}

class _AppUpdateScreenState extends State<AppUpdateScreen> {
  UpdateCheck? _check;
  bool? _auto;
  String? _error;
  bool _checking = false;
  bool _downloading = false;
  double? _progress;
  String? _status;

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
    setState(() {
      _checking = true;
      _error = null;
    });
    try {
      final check = await checkForUpdate(token);
      if (mounted) setState(() => _check = check);
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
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
        () => _status = 'Allow this app to install apps in the page Android '
            'opened, then come back and tap Install again.',
      );
      return;
    }
    setState(() {
      _downloading = true;
      _progress = null;
      _status = 'Downloading ${update.sizeText} through RetroShare…';
    });
    try {
      final path = await downloadUpdate(
        token,
        update,
        onProgress: (fraction) {
          if (mounted) setState(() => _progress = fraction);
        },
      );
      if (!mounted) return;
      setState(
        () => _status = 'Downloaded. Android installs it now: the app closes '
            'when the new version replaces it.',
      );
      await installUpdate(path);
    } catch (e) {
      if (mounted) setState(() => _status = 'Not installed: $e');
    } finally {
      if (mounted) setState(() => _downloading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final check = _check;
    final update = check?.update;
    final installed = ownVersion.isEmpty ? 'a build made elsewhere' : ownVersion;

    final String state;
    final error = _error;
    if (error != null) {
      // The technical text stays behind Details.
      state = error.contains('404')
          ? 'This version cannot read channels.'
          : 'Could not read the channel.';
    } else if (check == null) {
      state = 'Looking at the channel…';
    } else {
      switch (check.state) {
        case UpdateState.unsupported:
          state = 'This app does not update itself.';
        case UpdateState.channelMissing:
          state = 'The channel has not reached this phone yet: Channels '
              'must be on, in Permissions.';
        case UpdateState.upToDate:
          state = 'Up to date.';
        case UpdateState.available:
          state = '${update!.title} is available (${update.sizeText}).';
      }
    }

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
            subtitle: const Text('New versions come and install by themselves.'),
            value: _auto ?? false,
            onChanged: _auto == null ? null : _setAuto,
          ),
          const SizedBox(height: 16),
          Text('Installed', style: text.titleSmall),
          const SizedBox(height: 4),
          SelectableText(installed),
          const SizedBox(height: 16),
          Text('Channel RhizoLink Updates', style: text.titleSmall),
          const SizedBox(height: 4),
          Text(state),
          if (error != null)
            Theme(
              data: Theme.of(context)
                  .copyWith(dividerColor: Colors.transparent),
              child: ExpansionTile(
                tilePadding: EdgeInsets.zero,
                title: Text('Details', style: text.bodySmall),
                children: [SelectableText(error, style: text.bodySmall)],
              ),
            ),
          const SizedBox(height: 16),
          if (_downloading)
            LinearProgressIndicator(value: _progress)
          else if (update != null && check?.state == UpdateState.available)
            FilledButton.icon(
              icon: const Icon(Icons.system_update),
              label: const Text('Install'),
              onPressed: () => _install(update),
            ),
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
          const SizedBox(height: 24),
          Text(
            'Android installs only an APK signed like this app.',
            style: text.bodySmall,
          ),
        ],
      ),
    );
  }
}
