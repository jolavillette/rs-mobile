import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:retroshare/provider/auth.dart';
import 'package:retroshare_api_wrapper/retroshare.dart';
import 'package:shared_preferences/shared_preferences.dart';

// Every line of the rooms, also while the app is in the background.
//
// Off unless the user turns it on. Off, the friends that serve the phone let
// through to it, in the background, the first line of a room after five
// minutes of silence and the lines that mention the user, and keep the others
// until the app is opened again. On, they send every line at once
// (rsMobileLink/setLobbyLinesInBackground): each one wakes the phone up and
// gives a notification.

String _key(String locationId) => 'room_lines_all_$locationId';

/// Whether the user wants every room line in the background on this node
/// (location).
Future<bool> allRoomLinesOn(String locationId) async {
  final prefs = await SharedPreferences.getInstance();
  return prefs.getBool(_key(locationId)) ?? false;
}

Future<void> setAllRoomLinesOn(String locationId, bool on) async {
  final prefs = await SharedPreferences.getInstance();
  await prefs.setBool(_key(locationId), on);
}

/// Tells the core what the user chose. Called at each login and when the
/// setting changes. Errors are logged, never thrown: a core that has no such
/// call keeps the lines as before.
Future<void> applyAllRoomLines(AuthToken token, String locationId) async {
  final on = await allRoomLinesOn(locationId);
  try {
    await rsApiCall(
      '/rsMobileLink/setLobbyLinesInBackground',
      authToken: token,
      params: {'on': on},
    );
    debugPrint('Room lines in background: ${on ? 'all' : 'the first ones'}');
  } catch (error) {
    debugPrint('Room lines in background: cannot tell the core: $error');
  }
}

/// The switch, for the chat settings.
class AllRoomLinesCard extends StatefulWidget {
  const AllRoomLinesCard({super.key});

  @override
  State<AllRoomLinesCard> createState() => _AllRoomLinesCardState();
}

class _AllRoomLinesCardState extends State<AllRoomLinesCard> {
  bool? _on;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  String? get _locationId =>
      Provider.of<AccountCredentials>(context, listen: false)
          .loggedinAccount
          ?.locationId;

  Future<void> _load() async {
    final locationId = _locationId;
    if (locationId == null) return;
    final on = await allRoomLinesOn(locationId);
    if (mounted) setState(() => _on = on);
  }

  Future<void> _set(bool on) async {
    final token =
        Provider.of<AccountCredentials>(context, listen: false).authtoken;
    final locationId = _locationId;
    if (token == null || locationId == null) return;
    setState(() => _busy = true);
    await setAllRoomLinesOn(locationId, on);
    await applyAllRoomLines(token, locationId);
    if (!mounted) return;
    setState(() {
      _on = on;
      _busy = false;
    });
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
      child: SwitchListTile(
        title: const Text(
          'Every room line in the background',
          style: TextStyle(fontWeight: FontWeight.w600),
        ),
        subtitle: const Text(
          'Off: in the background a room notifies its first line after five '
          'minutes of silence and the lines that mention you, the others '
          'wait until you open the app. On: every line of the rooms you '
          'joined reaches the phone at once, with a notification.',
        ),
        value: _on ?? false,
        activeThumbColor: theme.colorScheme.primary,
        onChanged: _busy || _on == null ? null : _set,
        secondary: Container(
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            color: Colors.orange.withAlpha(30),
            shape: BoxShape.circle,
          ),
          child: const Icon(Icons.forum_outlined, color: Colors.orange),
        ),
      ),
    );
  }
}
