import 'package:flutter/foundation.dart';
import 'package:retroshare/apiUtils/gxs_content.dart';
import 'package:retroshare_api_wrapper/retroshare.dart';

/// Asks the friends online for their new groups and posts of these kinds
/// now (requestSynchronization of the forums and of the channels in
/// libretroshare). RetroShare synchronizes a whole service at once: one
/// forum refreshed asks about every forum followed. The posts come a moment
/// later, with the events the pages already follow. A library without the
/// call for the channels answers an error, which is only logged.
Future<void> requestGxsSync(
  AuthToken token,
  Iterable<GxsContentKind> kinds,
) async {
  for (final kind in kinds) {
    try {
      await rsApiCall('${kind.api}/requestSynchronization', authToken: token);
    } catch (e) {
      debugPrint('${kind.title}: the sync request failed: $e');
    }
  }
}

/// Asks the friends online for their new circles and membership requests
/// now (rsGxsCircles/requestSynchronization, lib feature/gxs-sync-on-refresh).
/// A circle comes a moment later. False when the library has no such call.
Future<bool> requestCirclesSync(AuthToken token) =>
    _syncCall(token, 'Circles', '$_circlesApi/requestSynchronization');

/// Forgets when each friend last sent news for these kinds and asks the
/// friends online again at once (resetSynchronization in libretroshare):
/// they send their whole lists, and what the phone lacks comes. It costs
/// data. False when the library has no such call.
Future<bool> resetGxsSync(
  AuthToken token,
  Iterable<GxsContentKind> kinds,
) async {
  var done = true;
  for (final kind in kinds) {
    if (!await _syncCall(token, kind.title, '${kind.api}/resetSynchronization')) {
      done = false;
    }
  }
  return done;
}

/// Reset sync of Preferences: the forums and the channels, then the
/// circles (a circle the phone could not read before comes again) and the
/// identities (the known ones get their new names and avatars). A service
/// that is off has no friend online for it: its times are reset all the
/// same. False when one of them failed or the library has no such call.
Future<bool> resetAllSync(AuthToken token) async {
  var done = await resetGxsSync(token, GxsContentKind.values);
  for (final other in const [
    ('Circles', _circlesApi),
    ('Identities', '/rsIdentity'),
  ]) {
    if (!await _syncCall(token, other.$1, '${other.$2}/resetSynchronization')) {
      done = false;
    }
  }
  return done;
}

const _circlesApi = '/rsGxsCircles';

/// ENETDOWN, the error_condition of the core when no friend is online for
/// the service: the sync times are reset all the same, and the friends are
/// asked when they come.
const _noFriendOnline = 100;

Future<bool> _syncCall(AuthToken token, String title, String path) async {
  try {
    final response = await rsApiCall(path, authToken: token);
    if (response['retval'] is Map && (response['retval'] as Map).isNotEmpty) {
      // An error_condition: {errorNumber, errorCategory, errorMessage}.
      final error = response['retval'] as Map;
      final number = error['errorNumber'] ?? 0;
      if (number != 0 && number != _noFriendOnline) {
        debugPrint('$title: $path: ${error['errorMessage']}');
        return false;
      }
    }
    return true;
  } catch (e) {
    debugPrint('$title: $path failed: $e');
    return false;
  }
}
