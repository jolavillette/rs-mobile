import 'package:package_info_plus/package_info_plus.dart';

/// The names the app shows: in the launcher (the manifests), as its title,
/// in its logo and, through its label, in the version friends are told.
/// The release build (org.rhizolink.app) is RhizoLink; the debug build
/// (org.rhizolink.app.debug) is RhizoLink Debug. [load] tells them apart
/// once, at start.
class AppBrand {
  AppBrand._();

  static const _releaseName = 'RhizoLink';
  static const _releaseLeft = 'RHIZO';
  static const _releaseRight = 'LINK';

  static const _debugId = 'org.rhizolink.app.debug';
  static const _debugName = 'RhizoLink Debug';
  static const _debugLeft = 'RHIZO';
  static const _debugRight = 'LINK';

  static bool _debug = false;

  /// The app's name.
  static String get name => _debug ? _debugName : _releaseName;

  /// The two halves of the logo's wordmark: the first in blue.
  static String get wordLeft => _debug ? _debugLeft : _releaseLeft;
  static String get wordRight => _debug ? _debugRight : _releaseRight;

  static Future<void> load() async {
    try {
      _debug = (await PackageInfo.fromPlatform()).packageName == _debugId;
    } catch (_) {
      // The release names stay.
    }
  }
}
