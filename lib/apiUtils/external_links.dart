import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/services.dart';
import 'package:retroshare/common/retroshare_links.dart';
import 'package:retroshare/main.dart' show navigatorKey;

const _channel = MethodChannel('cc.retroshare.retroshare/links');

/// retroshare:// links touched in another app (browser, mail, messages, QR
/// code reader): Android starts the app with the link (ExternalLinks.kt),
/// which opens as in a chat once the home screen shows, after the login.
class ExternalLinks {
  ExternalLinks._();

  static bool _listening = false;

  /// From the home screen on, a link waiting and the next ones open.
  static void listen() {
    if (!Platform.isAndroid) return;
    if (!_listening) {
      _listening = true;
      _channel.setMethodCallHandler((call) async {
        if (call.method == 'linkWaiting') await _openWaiting();
      });
    }
    unawaited(_openWaiting());
  }

  static Future<void> _openWaiting() async {
    final link = await _channel.invokeMethod<String>('takePending');
    final context = navigatorKey.currentContext;
    if (link == null || context == null || !context.mounted) return;
    openMessageLink(context, link);
  }
}
