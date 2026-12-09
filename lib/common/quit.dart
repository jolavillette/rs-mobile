import 'dart:async' show unawaited;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show SystemNavigator;
import 'package:retroshare/apiUtils/retroshare_service.dart' as mobile_service;

/// Android only: the core runs in a foreground service that outlives the
/// activity, so closing the app leaves RetroShare running. This stops the
/// service, then closes the app. Opening the app starts it again.
Future<void> confirmAndQuit(BuildContext context) async {
  final quit = await showDialog<bool>(
    context: context,
    builder: (BuildContext dialogContext) {
      return AlertDialog(
        title: const Text('Quit RetroShare?'),
        content: const Text(
          'RetroShare stops running in the background: your friends cannot '
          'reach you and nothing is transferred until you open it again.',
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Quit'),
          ),
        ],
      );
    },
  );
  if (quit != true) return;

  if (!context.mounted) return;

  // The service shuts the core down in its own process, which stops being
  // protected as soon as the service is stopped: leaving the recent apps list
  // during the shutdown gets that process killed half way. The app stays on
  // screen until the service is gone, then leaves the list.
  unawaited(
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => const PopScope(
        canPop: false,
        child: AlertDialog(
          content: Row(
            children: <Widget>[
              CircularProgressIndicator(),
              SizedBox(width: 20),
              Expanded(child: Text('Quitting RetroShare...')),
            ],
          ),
        ),
      ),
    ),
  );
  try {
    await mobile_service.RsServiceControl.stopRetroshare();
  } catch (e) {
    debugPrint('Quit: could not stop the service: $e');
  }
  try {
    await mobile_service.rsPlatform.invokeMethod<bool>('removeTask');
  } catch (e) {
    debugPrint('Quit: could not leave the recent apps list: $e');
    await SystemNavigator.pop();
  }
}
