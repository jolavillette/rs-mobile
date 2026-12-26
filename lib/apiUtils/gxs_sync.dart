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
