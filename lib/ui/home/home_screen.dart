import 'dart:async';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:retroshare/apiUtils/eventsource.dart';
import 'package:retroshare/common/badge_helper.dart';
import 'package:retroshare/common/drawer.dart';
import 'package:retroshare/common/styles.dart';
import 'package:retroshare/provider/auth.dart';
import 'package:retroshare/provider/friend_location.dart';
import 'package:retroshare/provider/room.dart';
import 'package:retroshare/common/login_timing.dart';
import 'package:retroshare/provider/subscribed.dart';
import 'package:retroshare/routes.dart';
import 'package:retroshare/ui/home/chats_tab.dart';
import 'package:retroshare/ui/home/friends_tab.dart';
import 'package:retroshare_api_wrapper/retroshare.dart' show Chat, Location;

const double _desktopBreakpoint = 840;
const double _desktopSidebarWidth = 380;

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  HomeScreenState createState() => HomeScreenState();
}

class HomeScreenState extends State<HomeScreen> with TickerProviderStateMixin {
  late final TabController _tabController;
  bool _isInit = true;
  bool _isLoading = false;
  bool _isEventRegistered = false;
  Timer? _inviteCheckTimer;
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();
  final GlobalKey<NavigatorState> _desktopNavigatorKey =
      GlobalKey<NavigatorState>();

  Future<void> _openRoom(Chat chat, bool isRoom) async {
    _showDesktopRoute(
      '/room',
      arguments: {'isRoom': isRoom, 'chatData': chat},
    );
  }

  Future<void> _openPeerChat(Location location) async {
    _showDesktopRoute(
      '/peer_chat',
      arguments: {'location': location},
    );
  }

  void _showDesktopRoute(String routeName, {Object? arguments}) {
    _scaffoldKey.currentState?.closeDrawer();
    final navigator = _desktopNavigatorKey.currentState;
    if (navigator == null) return;
    navigator.popUntil((route) => route.isFirst);
    navigator.pushNamed(routeName, arguments: arguments);
  }

  @override
  void initState() {
    super.initState();
    _isInit = true;
    _tabController = TabController(vsync: this, length: 2);
    _tabController.addListener(() {
      if (mounted) {
        setState(() {});
      }
    });

    // Start periodic invite check
    _inviteCheckTimer = Timer.periodic(const Duration(seconds: 15), (timer) {
      if (mounted) {
        Provider.of<ChatLobby>(context, listen: false).checkForNewInvites();
      }
    });
  }

  @override
  void didChangeDependencies() {
    if (_isInit) {
      _fetchInitialData();

      // Listen to both providers for unread changes to update the app icon badge
      Provider.of<ChatLobby>(context).addListener(_updateAppBadge);
      Provider.of<RoomChatLobby>(context).addListener(_updateAppBadge);
    }
    _isInit = false;
    super.didChangeDependencies();
  }

  void _updateAppBadge() {
    if (mounted) {
      BadgeHelper.updateAppBadge(context);
    }
  }

  /// Runs one step of the data loading. A failing step is logged and does
  /// not stop the others: an identity whose details the core has not loaded
  /// yet must not leave the friends, the invitations or the live chat events
  /// unloaded. Returns whether the step succeeded.
  static Future<bool> _loadStep(
    String name,
    Future<void> Function() step,
  ) async {
    try {
      await step();
      LoginTiming.step(name);
      return true;
    } catch (e) {
      debugPrint('Data loading: $name failed: $e');
      return false;
    }
  }

  /// Loads rooms (unless [withRooms] is false), identities, friends and
  /// invitations, each on its own and all at once, the core serving several
  /// requests at a time. The providers are looked up before the first await:
  /// the screen may be gone by the time a step ends. Returns the names of the
  /// steps that failed.
  Future<List<String>> _loadData(
    BuildContext context, {
    bool withRooms = true,
  }) async {
    final chatLobby = Provider.of<ChatLobby>(context, listen: false);
    final roomChat = Provider.of<RoomChatLobby>(context, listen: false);
    final friends = Provider.of<FriendLocations>(context, listen: false);
    final steps = <(String, Future<void> Function())>[
      if (withRooms) ('chat rooms', chatLobby.fetchAndUpdate),
      ('identities', roomChat.fetchAndUpdate),
      ('friends', friends.fetchfriendLocation),
      ('invitations', chatLobby.checkForNewInvites),
    ];
    final succeeded = await Future.wait(
      [for (final (name, step) in steps) _loadStep(name, step)],
    );
    return [
      for (var i = 0; i < steps.length; i++)
        if (!succeeded[i]) steps[i].$1,
    ];
  }

  Future<void> _fetchInitialData() async {
    if (!mounted) return;
    setState(() {
      _isLoading = true;
    });

    LoginTiming.step('home screen');
    final authToken =
        Provider.of<AccountCredentials>(context, listen: false).authtoken;
    final chatLobby = Provider.of<ChatLobby>(context, listen: false);
    final failed = <String>[];

    // The home waits only for the chat rooms, what it shows first. The live
    // chat events come next, so that no message is missed, and the rest
    // loads behind the home at the same time: identities, friends,
    // invitations. The badge comes last.
    if (!await _loadStep('chat rooms', chatLobby.fetchAndUpdate)) {
      failed.add('chat rooms');
    }
    if (!mounted) return;
    setState(() {
      _isLoading = false;
    });

    // The live chat events are registered whatever failed above.
    final rest = _loadData(context, withRooms: false);
    if (authToken != null && !_isEventRegistered) {
      final registered = await _loadStep(
        'chat events',
        () => registerChatEvent(context, authToken),
      );
      if (registered) {
        _isEventRegistered = true;
      } else {
        failed.add('chat events');
      }
    }
    failed.addAll(await rest);
    if (!mounted) return;
    await _loadStep('badge', () => BadgeHelper.updateAppBadge(context));

    LoginTiming.end('home loaded');
    if (!mounted || failed.isEmpty) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('Could not load: ${failed.join(', ')}')),
    );
  }

  Future<void> fetchdata(BuildContext context) async {
    final failed = await _loadData(context);
    if (!mounted || failed.isEmpty) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('Could not refresh: ${failed.join(', ')}')),
    );
  }

  @override
  void dispose() {
    _inviteCheckTimer?.cancel();
    // Remove listeners to avoid memory leaks
    try {
      Provider.of<ChatLobby>(context, listen: false)
          .removeListener(_updateAppBadge);
      Provider.of<RoomChatLobby>(context, listen: false)
          .removeListener(_updateAppBadge);
    } catch (_) {
      // Providers might be already disposed during logout/shutdown
    }
    _tabController.dispose();
    super.dispose();
  }

  PreferredSizeWidget _appBar({required bool desktop}) {
    final statusBarHeight = MediaQuery.of(context).padding.top;
    const appBarHeight = 56;
    const verticalPadding = 8;
    final totalHeight = statusBarHeight + appBarHeight + verticalPadding * 2;
    final activeBlue = ColorScheme.fromSeed(
      seedColor: const Color(0xFF29ABE2),
      brightness: Brightness.dark,
    ).primary;
    final isLight = Theme.of(context).brightness == Brightness.light;
    final appBarIconColor = isLight ? const Color(0xFF29ABE2) : activeBlue;
    final appBarTextColor = isLight
        ? const Color(0xFF29ABE2)
        : Theme.of(context).colorScheme.onSurface;

    return PreferredSize(
      preferredSize: Size.fromHeight(totalHeight),
      child: Stack(
        children: <Widget>[
          Container(
            height: totalHeight,
            width: MediaQuery.of(context).size.width,
            decoration: const BoxDecoration(
              gradient: LinearGradient(
                colors: <Color>[
                  Color(0xFF00FFFF),
                  Color(0xFF29ABE2),
                ],
                begin: Alignment(-1, -4),
                end: Alignment(1, 4),
              ),
            ),
          ),
          Positioned(
            top: statusBarHeight + verticalPadding,
            left: 12,
            right: 12,
            height: appBarHeight.toDouble(),
            child: AppBar(
              backgroundColor: Theme.of(context).colorScheme.surface,
              elevation: 2,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(15),
              ),
              titleSpacing: 0,
              leading: IconButton(
                icon: Icon(
                  Icons.menu,
                  color: appBarIconColor,
                ),
                onPressed: () {
                  _scaffoldKey.currentState?.openDrawer();
                },
              ),
              primary: false,
              title: Text(
                'RetroShare',
                style: TextStyle(
                  color: appBarTextColor,
                  fontSize: 19,
                  fontWeight: FontWeight.bold,
                ),
                textAlign: TextAlign.start,
              ),
              actions: <Widget>[
                IconButton(
                  icon: Icon(
                    Icons.search,
                    color: appBarIconColor,
                  ),
                  onPressed: () {
                    if (desktop) {
                      _showDesktopRoute(
                        '/search',
                        arguments: _tabController.index,
                      );
                      return;
                    }
                    Navigator.pushNamed(
                      context,
                      '/search',
                      arguments: _tabController.index,
                    ).then((value) async {
                      await fetchdata(context);
                    });
                  },
                ),
                IconButton(
                  icon: const NotificationIcon(),
                  onPressed: () {
                    if (desktop) {
                      _showDesktopRoute('/notification');
                      return;
                    }
                    Navigator.of(context)
                        .pushNamed('/notification')
                        .then((value) {
                      fetchdata(context);
                    });
                  },
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildHomeScaffold({required bool desktop}) {
    final activeBlue = ColorScheme.fromSeed(
      seedColor: const Color(0xFF29ABE2),
      brightness: Brightness.dark,
    ).primary;

    return Scaffold(
      onDrawerChanged: (val) async {
        if (!val) {
          await fetchdata(context);
        }
      },
      key: _scaffoldKey,
      resizeToAvoidBottomInset: false,
      drawer: drawerWidget(
        context,
        onNavigate: desktop
            ? (routeName, arguments) => _showDesktopRoute(
                  routeName,
                  arguments: arguments,
                )
            : null,
      ),
      appBar: _appBar(desktop: desktop),
      body: Stack(
        children: [
          TabBarView(
            controller: _tabController,
            children: [
              ChatsTab(
                onOpenRoom: desktop ? _openRoom : null,
                onOpenPeerChat: desktop ? _openPeerChat : null,
              ),
              FriendsTab(onOpenRoom: desktop ? _openRoom : null),
            ],
          ),
          if (_isLoading)
            const Center(
              child: Card(
                child: Padding(
                  padding: EdgeInsets.all(20),
                  child: CircularProgressIndicator(),
                ),
              ),
            ),
        ],
      ),
      bottomNavigationBar: BottomAppBar(
        height: appBarHeight,
        padding: EdgeInsets.zero,
        shape: const CircularNotchedRectangle(),
        notchMargin: 7,
        child: SizedBox(
          height: appBarHeight,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceAround,
            children: <Widget>[
              Expanded(
                child: InkWell(
                  onTap: () => _tabController.animateTo(0),
                  child: Consumer2<ChatLobby, RoomChatLobby>(
                    builder: (context, chatLobby, roomChatLobby, _) {
                      // Aggregate room unreads
                      final roomUnread = chatLobby.subscribedlist
                          .fold(0, (sum, chat) => sum + chat.unreadCount);

                      final totalUnread = roomUnread +
                          roomChatLobby.distantUnreadCount +
                          roomChatLobby.peerUnreadCount;

                      return Column(
                        mainAxisSize: MainAxisSize.min,
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Stack(
                            clipBehavior: Clip.none,
                            children: [
                              Icon(
                                Icons.chat_bubble_outline,
                                size: 26,
                                color: _tabController.index == 0
                                    ? activeBlue
                                    : Theme.of(context)
                                        .colorScheme
                                        .onSurface
                                        .withAlpha(128),
                              ),
                              if (totalUnread > 0)
                                Positioned(
                                  right: -8,
                                  top: -8,
                                  child: Container(
                                    padding: const EdgeInsets.all(4),
                                    decoration: const BoxDecoration(
                                      color: Colors.red,
                                      shape: BoxShape.circle,
                                    ),
                                    constraints: const BoxConstraints(
                                      minWidth: 16,
                                      minHeight: 16,
                                    ),
                                    child: Center(
                                      child: Text(
                                        totalUnread > 99
                                            ? '99+'
                                            : totalUnread.toString(),
                                        style: const TextStyle(
                                          color: Colors.white,
                                          fontSize: 8,
                                          fontWeight: FontWeight.bold,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                          const SizedBox(height: 2),
                          Text(
                            'Chats',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: _tabController.index == 0
                                  ? activeBlue
                                  : Theme.of(context)
                                      .colorScheme
                                      .onSurface
                                      .withAlpha(128),
                            ),
                          ),
                        ],
                      );
                    },
                  ),
                ),
              ),
              const SizedBox(width: 74),
              Expanded(
                child: InkWell(
                  onTap: () => _tabController.animateTo(1),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(
                        Icons.people_outline,
                        size: 26,
                        color: _tabController.index == 1
                            ? activeBlue
                            : Theme.of(context)
                                .colorScheme
                                .onSurface
                                .withAlpha(128),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        'Contacts',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: _tabController.index == 1
                              ? activeBlue
                              : Theme.of(context)
                                  .colorScheme
                                  .onSurface
                                  .withAlpha(128),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
      floatingActionButton: SizedBox(
        height: 54,
        width: 54,
        child: FittedBox(
          child: FloatingActionButton(
              backgroundColor: Colors.lightBlueAccent,
              onPressed: () async {
                if (desktop) {
                  _showDesktopRoute('/create_room');
                  return;
                }
                await Navigator.pushNamed(context, '/create_room');
            },
            child: const Icon(
              Icons.add,
              size: 35,
              color: Colors.white,
            ),
          ),
        ),
      ),
      floatingActionButtonLocation: FloatingActionButtonLocation.centerDocked,
    );
  }

  Widget _emptyDesktopDetail() {
    final colors = Theme.of(context).colorScheme;
    return ColoredBox(
      color: colors.surface,
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 320),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.forum_outlined,
                size: 72,
                color: const Color(0xFF29ABE2),
              ),
              const SizedBox(height: 20),
              Text(
                'Select a conversation',
                style: Theme.of(context).textTheme.headlineSmall,
              ),
              const SizedBox(height: 8),
              Text(
                'Choose a chat or contact from the list to start messaging.',
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodyMedium,
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final desktop = constraints.maxWidth >= _desktopBreakpoint;
          if (!desktop) return _buildHomeScaffold(desktop: false);

          final sidebarWidth =
              constraints.maxWidth < 1050 ? 340.0 : _desktopSidebarWidth;
          return Row(
            children: [
              SizedBox(
                width: sidebarWidth,
                child: _buildHomeScaffold(desktop: true),
              ),
              VerticalDivider(
                width: 1,
                thickness: 1,
                color: Theme.of(context).dividerColor,
              ),
              Expanded(
                child: Navigator(
                  key: _desktopNavigatorKey,
                  initialRoute: '/',
                  onGenerateInitialRoutes: (_, initialRoute) => [
                    MaterialPageRoute<void>(
                      settings: const RouteSettings(name: '/'),
                      builder: (_) => _emptyDesktopDetail(),
                    ),
                  ],
                  onGenerateRoute: RouteGenerator.generateRoute,
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}
