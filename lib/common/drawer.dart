import 'dart:async' show unawaited;
import 'dart:convert';
import 'dart:io' show Platform;

import 'package:adaptive_theme/adaptive_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show SystemNavigator;
import 'package:font_awesome_flutter/font_awesome_flutter.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:provider/provider.dart';
import 'package:retroshare/apiUtils/retroshare_service.dart' as mobile_service;
import 'package:retroshare/common/identicon.dart';
import 'package:retroshare/common/show_dialog.dart';
import 'package:retroshare/provider/auth.dart';
import 'package:retroshare/provider/identity.dart';
import 'package:retroshare/provider/subscribed.dart';
import 'package:retroshare_api_wrapper/retroshare.dart';

typedef DrawerNavigationCallback = void Function(
  String routeName,
  Object? arguments,
);

/// Android only: the core runs in a foreground service that outlives the
/// activity, so closing the app leaves RetroShare running. This stops the
/// service, then closes the app. Opening the app starts it again.
Future<void> _quitRetroshare(BuildContext context) async {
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

Widget drawerWidget(
  BuildContext ctx, {
  DrawerNavigationCallback? onNavigate,
}) {
  void navigate(String routeName, {Object? arguments}) {
    if (onNavigate != null) {
      onNavigate(routeName, arguments);
    } else {
      Navigator.pushNamed(ctx, routeName, arguments: arguments);
    }
  }

  Widget buildNavList(IconData icon, String title, Function changeState) {
    return Container(
      height: 60,
      margin: const EdgeInsets.symmetric(horizontal: 10),
      child: InkWell(
        onTap: () {
          changeState();
        },
        child: Row(
          children: <Widget>[
            Icon(
              icon,
              size: 30,
              color: Theme.of(ctx).textTheme.bodyLarge?.color,
            ),
            const SizedBox(
              width: 15,
            ),
            Text(
              title,
              style: const TextStyle(
                fontFamily: 'Vollkorn',
                fontSize: 17,
                fontWeight: FontWeight.w500,
              ),
            ),
          ],
        ),
      ),
    );
  }

  return Drawer(
    child: Column(
      children: [
        Container(
          alignment: Alignment.center,
          padding: const EdgeInsets.only(top: 24),
          height: MediaQuery.of(ctx).size.height * .35,
          child: Stack(
            children: [
              Center(
                child: Consumer<Identities>(
                  builder: (context, curr, _) {
                    if (curr.currentIdentity == null) {
                      return const SizedBox.shrink();
                    }
                    return Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        InkWell(
                          onTap: () {
                            navigate(
                              '/profile',
                              arguments: {'id': curr.currentIdentity},
                            );
                          },
                          child: Container(
                            height: 120,
                            width: 120,
                            decoration: (curr.currentIdentity!.avatar == null)
                                ? BoxDecoration(
                                    borderRadius: BorderRadius.circular(18),
                                    border: Border.all(color: Colors.black38),
                                  )
                                : BoxDecoration(
                                    borderRadius: BorderRadius.circular(18),
                                    border: Border.all(color: Colors.black38),
                                    image: DecorationImage(
                                      fit: BoxFit.fill,
                                      image: MemoryImage(
                                        base64.decode(
                                          curr.currentIdentity!.avatar ?? '',
                                        ),
                                      ),
                                    ),
                                  ),
                            child: Visibility(
                              visible: curr.currentIdentity!.avatar == null ||
                                  curr.currentIdentity!.avatar!.isEmpty,
                              child: Center(
                                child: Identicon(
                                  id: curr.currentIdentity!.mId,
                                  borderRadius: 18,
                                ),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(
                          height: 6,
                        ),
                        FittedBox(
                          child: Text(
                            curr.currentIdentity!.name ?? 'Unknown Identity',
                            style: const TextStyle(
                              fontFamily: 'Vollkorn',
                              fontSize: 25,
                              fontWeight: FontWeight.w600,
                            ),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            IconButton(
                              onPressed: () {
                                navigate(
                                  '/updateIdentity',
                                  arguments: {'id': curr.currentIdentity},
                                );
                              },
                              icon: const FaIcon(
                                FontAwesomeIcons.userPen,
                                size: 18,
                                color: Colors.blue,
                              ),
                            ),
                            IconButton(
                              onPressed: () {
                                showdeleteDialog(context);
                              },
                              icon: const FaIcon(
                                FontAwesomeIcons.trash,
                                size: 18,
                                color: Colors.red,
                              ),
                            ),
                          ],
                        ),
                      ],
                    );
                  },
                ),
              ),
            ],
          ),
        ),
        const Divider(),
        Expanded(
          child: SingleChildScrollView(
            physics: const BouncingScrollPhysics(),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              child: Column(
                children: [
                  buildNavList(Icons.person_add_alt, 'Add friend', () {
                    Future.delayed(Duration.zero, () {
                      navigate('/add_friend');
                    });
                  }),
                  buildNavList(Icons.add, 'Create new identity', () {
                    navigate('/create_identity');
                  }),
                  buildNavList(Icons.visibility, 'Change identity', () {
                    navigate('/change_identity');
                  }),
                  buildNavList(Icons.devices, 'Friends location', () {
                    navigate('/friends_locations');
                  }),
                  buildNavList(Icons.language, 'Discover public chats', () {
                    navigate('/discover_chats');
                  }),
                  buildNavList(
                    AdaptiveTheme.of(ctx).mode.isDark
                        ? Icons.light_mode
                        : Icons.dark_mode,
                    AdaptiveTheme.of(ctx).mode.isDark
                        ? 'Switch to Light Mode'
                        : 'Switch to Dark Mode',
                    () {
                      if (AdaptiveTheme.of(ctx).mode.isDark) {
                        AdaptiveTheme.of(ctx).setLight();
                      } else {
                        AdaptiveTheme.of(ctx).setDark();
                      }
                    },
                  ),
                  buildNavList(Icons.settings, 'Settings', () {
                    navigate('/settings');
                  }),
                  buildNavList(Icons.info_rounded, 'About', () {
                    navigate('/about');
                  }),
                  if (Platform.isAndroid)
                    buildNavList(Icons.power_settings_new, 'Quit', () {
                      _quitRetroshare(ctx);
                    }),
                ],
              ),
            ),
          ),
        ),
        const SizedBox(height: 10),
        FutureBuilder<PackageInfo>(
          future: PackageInfo.fromPlatform(),
          builder: (context, snapshot) {
            if (!snapshot.hasData) return const SizedBox.shrink();
            return Text(
              'v${snapshot.data!.version}',
              style: const TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w600,
                color: Colors.blueAccent,
              ),
            );
          },
        ),
        const SizedBox(
          height: 20,
        ),
      ],
    ),
  );
}

AppBar appBar(String title, BuildContext context) {
  return AppBar(
    backgroundColor: Theme.of(context).colorScheme.surface,
    shadowColor: Colors.transparent,
    title: Text(
      title,
      style: TextStyle(
        color: Theme.of(context).colorScheme.onSurface,
        fontSize: 14.5,
      ),
    ),
    leading: BackButton(
      color: Theme.of(context).colorScheme.onSurface,
      onPressed: () {
        Navigator.of(context).pop();
      },
    ),
  );
}

class NotificationIcon extends StatefulWidget {
  const NotificationIcon({super.key});

  @override
  NotificationIconState createState() => NotificationIconState();
}

class NotificationIconState extends State<NotificationIcon> {
  @override
  Widget build(BuildContext context) {
    final inviteCount = context.select<ChatLobby, int>(
      (chatLobby) => chatLobby.pendingInviteCount,
    );
    final isLight = Theme.of(context).brightness == Brightness.light;
    final activeBlue = ColorScheme.fromSeed(
      seedColor: const Color(0xFF29ABE2),
      brightness: Brightness.dark,
    ).primary;
    final appBarIconColor = isLight ? const Color(0xFF29ABE2) : activeBlue;

    return Stack(
      children: [
        Icon(
          Icons.notifications,
          color: appBarIconColor,
          size: 28,
        ),
        if (inviteCount > 0)
          Positioned(
            top: 0,
            right: 0,
            child: CircleAvatar(
              backgroundColor: Colors.red,
              radius: 9,
              child: FittedBox(
                child: Text(
                  inviteCount > 99 ? '99+' : inviteCount.toString(),
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 10,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}
