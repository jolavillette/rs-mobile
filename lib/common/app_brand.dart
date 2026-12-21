import 'package:package_info_plus/package_info_plus.dart';

/// The names the app shows: in the launcher, as its title, in its logo and,
/// through its label, in the version friends are told. The brand is chosen
/// when the APK is built (RS_APP_BRAND, android/app/build.gradle):
/// RetroShare by default, RhizoLink for the RhizoLink builds; a debug build
/// adds " Debug". [load] reads the label the build gave, once, at start, so
/// that the app always says what the launcher says.
class AppBrand {
  AppBrand._();

  static const _debugSuffix = ' Debug';

  /// The wordmark of each brand: the first half in blue.
  static const _words = {
    'RetroShare': ('RETRO', 'SHARE'),
    'RhizoLink': ('RHIZO', 'LINK'),
  };

  static String _brand = 'RetroShare';
  static bool _debug = false;

  /// The brand, without " Debug".
  static String get brand => _brand;

  /// The app's name, as the launcher shows it.
  static String get name => _debug ? '$_brand$_debugSuffix' : _brand;

  /// The two halves of the logo's wordmark: the first in blue.
  static String get wordLeft => (_words[_brand] ?? _words['RetroShare']!).$1;
  static String get wordRight => (_words[_brand] ?? _words['RetroShare']!).$2;

  static Future<void> load() async {
    try {
      final info = await PackageInfo.fromPlatform();
      var label = info.appName.trim();
      _debug = info.packageName.endsWith('.debug') || label.endsWith(_debugSuffix);
      if (label.endsWith(_debugSuffix)) {
        label = label.substring(0, label.length - _debugSuffix.length);
      }
      if (label.isNotEmpty) _brand = label;
    } catch (_) {
      // RetroShare stays.
    }
  }
}
