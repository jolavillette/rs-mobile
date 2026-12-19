import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:retroshare_api_wrapper/retroshare.dart' as rs;

const rsPlatform = MethodChannel(rs.RETROSHARE_CHANNEL_NAME);

void setControlCallbacks() {
  rs.setStartCallback(RsServiceControl.startRetroshare);
}

bool _coreAddressApplied = false;

/// Points the interface at this application's own core. On a phone the
/// platform side knows the port ("jsonApiPort"); a platform that does not
/// answer keeps the wrapper's default. Done once, before the first call to
/// the core: two applications built from this code would otherwise reach
/// whichever core holds the default port.
Future<void> applyCoreAddress() async {
  if (_coreAddressApplied) return;
  _coreAddressApplied = true;
  if (!Platform.isAndroid && !Platform.isIOS) return;
  try {
    final port = await rsPlatform.invokeMethod<int>('jsonApiPort');
    if (port != null && port > 0) {
      rs.setRetroshareServicePrefix('http://${rs.RETROSHARE_HOST}:$port');
    }
  } catch (_) {
    // No such call on this platform side: the default port stands.
  }
}

// The wrapper's isRetroshareRunning() only accepts 2xx responses, but the RS
// JSON API root returns a non-2xx status. Accept any HTTP response as proof
// the service is up.
Future<bool> _isRsApiReachable() async {
  try {
    await http
        .get(Uri.parse(rs.getRetroshareServicePrefix()))
        .timeout(const Duration(seconds: 3));
    return true;
  } catch (_) {
    return false;
  }
}

class RsServiceControl {
  static Future<bool>? _startFuture;
  static Process? _process;

  static Future<bool> startRetroshare() {
    _startFuture ??= _doStartRetroshare().then((started) async {
      if (started) await _announceAppVersion();
      return started;
    }).whenComplete(() {
      _startFuture = null;
    });
    return _startFuture!;
  }

  static Future<bool> _doStartRetroshare() async {
    await applyCoreAddress();

    try {
      if (await _isRsApiReachable()) return true;
    } catch (_) {}

    try {
      if (Platform.isWindows) {
        // Clean up any zombie daemon processes from previous runs
        try {
          await Process.run(
              'taskkill', ['/f', '/im', 'retroshare-service.exe']);
        } catch (_) {}

        final exePath = Platform.resolvedExecutable;
        final exeDir = File(exePath).parent.path;
        final servicePath = '$exeDir/retroshare-service.exe';
        if (await File(servicePath).exists()) {
          print('Starting Retroshare Service at $servicePath');
          final dataDir = '$exeDir/data';
          final dir = Directory(dataDir);
          if (!await dir.exists()) {
            await dir.create(recursive: true);
          }
          _process = await Process.start(servicePath, ['--base-dir', dataDir]);

          // Drain stdout and stderr to prevent the process from hanging due to full buffer
          _process!.stdout.listen((data) {
            final output = String.fromCharCodes(data);
            print('RS-Service stdout: $output');
          });
          _process!.stderr.listen((data) {
            final output = String.fromCharCodes(data);
            print('RS-Service stderr: $output');
          });

          unawaited(
            _process!.exitCode.then((code) {
              print('retroshare-service.exe exited with code $code');
              _process = null;
            }),
          );
        } else {
          print(
              'retroshare-service.exe not found in app directory: $servicePath');
        }
      } else {
        await rsPlatform.invokeMethod('start');
      }
    } catch (err) {
      print('Failed to invoke RS start: $err');
    }

    for (var attempts = 20; attempts > 0; attempts--) {
      print('Starting Retroshare Service. Attempts countdown $attempts');
      await Future.delayed(const Duration(seconds: 2));
      try {
        if (await _isRsApiReachable()) return true;
      } catch (_) {}
    }
    return false;
  }

  static Future<void> stopRetroshare({
    bool wait = true,
  }) async {
    try {
      if (Platform.isWindows) {
        if (_process != null) {
          _process!.kill();
          _process = null;
        }
      } else {
        await rsPlatform.invokeMethod('stop');
      }

      if (wait) {
        // Native libretroshare shutdown can take several seconds while it
        // saves account configuration. Do not start another location until
        // both the JSON API and Android service process are actually gone.
        for (var attempt = 0; attempt < 60; attempt++) {
          final apiReachable = await _isRsApiReachable();
          var serviceRunning = apiReachable;
          if (!Platform.isWindows) {
            serviceRunning =
                await rsPlatform.invokeMethod<bool>('isRunning') ?? false;
          }
          if (!apiReachable && !serviceRunning) return;
          await Future.delayed(const Duration(milliseconds: 500));
        }
        throw Exception('The service did not stop after 30 seconds');
      }
    } catch (err) {
      throw Exception('The service could not be stopped');
    }
  }

  static Future<void> restartRetroshare() async {
    try {
      if (Platform.isWindows) {
        if (_process != null) {
          _process!.kill();
          _process = null;
        }
        await _doStartRetroshare();
      } else {
        await rsPlatform.invokeMethod('restart');
      }

      await Future.delayed(const Duration(milliseconds: 300));
      final isUp = await rs.isRetroshareRunning();
      if (!isUp) throw Exception('The service did not restart after a while');
    } catch (err) {
      throw Exception('The service could not be restarted');
    }
  }
}

/// Tells the core which app runs it, for example "RetroShare 350-g03a0acbcb":
/// the app's name and what the build script says was built, or the app's
/// version for a build made elsewhere. The core gives it to the friend nodes
/// together with its own version, so they see which build this phone runs.
/// Done each time the core is found running, before the login. A core that
/// has no such call answers with an error, which is ignored.
Future<void> _announceAppVersion() async {
  const git = String.fromEnvironment('RS_MOBILE_GIT');
  try {
    final package = await PackageInfo.fromPlatform();
    final version = git.isNotEmpty ? git : package.version;
    await http
        .post(
          Uri.parse(
            '${rs.getRetroshareServicePrefix()}/rsJsonApi/setAppVersion',
          ),
          headers: {HttpHeaders.contentTypeHeader: 'application/json'},
          body: jsonEncode({'appVersion': '${package.appName} $version'}),
        )
        .timeout(const Duration(seconds: 5));
  } catch (e) {
    print('Cannot tell the core the version of the app: $e');
  }
}
