import 'dart:async';
import 'dart:io' show Platform;
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:retroshare/apiUtils/eventsource.dart';
import 'package:retroshare/apiUtils/external_links.dart';
import 'package:retroshare/apiUtils/gxs_content.dart';
import 'package:retroshare/common/badge_helper.dart';
import 'package:retroshare/common/logout.dart';
import 'package:retroshare/common/notifications.dart';
import 'package:retroshare/common/quit.dart';
import 'package:retroshare/provider/auth.dart';
import 'package:retroshare/provider/friend_location.dart';
import 'package:retroshare/provider/room.dart';
import 'package:retroshare/common/login_timing.dart';
import 'package:retroshare/provider/subscribed.dart';
import 'package:retroshare/routes.dart';
import 'package:retroshare/ui/gxs/gxs_groups_screen.dart';
import 'package:retroshare/ui/home/chats_tab.dart';
import 'package:retroshare/ui/home/home_tab.dart';
import 'package:retroshare/ui/home/network_tab.dart';
import 'package:retroshare/ui/home/people_tab.dart';
import 'package:retroshare/ui/home/scroll_nav_bar.dart';
import 'package:retroshare/ui/manual/manual_screen.dart';
import 'package:retroshare_api_wrapper/retroshare.dart' show Chat, Location;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:retroshare/common/rs_tokens.dart';

const double _desktopBreakpoint = 840;
const double _desktopSidebarWidth = 380;

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  HomeScreenState createState() => HomeScreenState();

  // The home screens alive, the route of the last one, and the tab asked
  // from outside them.
  static int _shown = 0;
  static Route<dynamic>? _route;
  static final ValueNotifier<int?> _tabRequest = ValueNotifier<int?>(null);

  /// Whether the user is logged in: a home screen is in the navigation.
  static bool get isShown => _shown > 0;

  /// Whether [route] holds the home screen. The sign-in page can stay under
  /// it: going back to the first route would leave the home screen.
  static bool isHomeRoute(Route<dynamic> route) => route == _route;

  /// Shows the Chat tab from outside the home screen: a tapped chat
  /// notification, which then opens the chat itself above it.
  static void showChatTab() => _tabRequest.value = HomeScreenState._chatTab;

  /// Shows the Home tab (friend requests are there).
  static void showHomeTab() => _tabRequest.value = HomeScreenState._homeTab;
}

class HomeScreenState extends State<HomeScreen> {
  // The bottom navigation: the tabs Home, Network, People, Chat, Forums and
  // Channels, then the pages Preferences and Statistics, then Quit or Log out.
  static const _homeTab = 0;
  static const _chatTab = 3;
  static const _forumsTab = 4;
  static const _channelsTab = 5;
  static const _tabCount = 6;
  // The tab the app was on when it was left, opened again at start.
  static const _tabKey = 'home_tab';
  int _tab = _homeTab;
  // Forums and Channels are built, and read from the core, once opened.
  final Set<int> _opened = {};
  bool _desktop = false;
  bool _isInit = true;
  bool _isLoading = false;
  bool _isEventRegistered = false;
  late final _onResume = _OnResume(_checkInvites);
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
    final navigator = _desktopNavigatorKey.currentState;
    if (navigator == null) return;
    navigator.popUntil((route) => route.isFirst);
    navigator.pushNamed(routeName, arguments: arguments);
  }

  @override
  void initState() {
    super.initState();
    HomeScreen._shown++;
    HomeScreen._tabRequest.addListener(_onTabRequest);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _ownRoute = ModalRoute.of(context);
      HomeScreen._route = _ownRoute;
      // A retroshare:// link touched in another app opens now, and what a
      // notification tapped before the login named.
      ExternalLinks.listen();
      openPendingNotificationTarget();
    });
    _isInit = true;
    _restoreTab();

    // The core announces each invitation to a room as an event (see
    // registerChatEvent); the list is read again when the app comes back to
    // the foreground, in case one came while the events were not followed.
    WidgetsBinding.instance.addObserver(_onResume);
  }

  void _checkInvites() {
    if (mounted) {
      Provider.of<ChatLobby>(context, listen: false).checkForNewInvites();
    }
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

  /// Opens the tab the app was on when it was left; Home the first time,
  /// where a new user finds the RetroShare ID and Add Friend.
  Future<void> _restoreTab() async {
    try {
      final saved = (await SharedPreferences.getInstance()).getInt(_tabKey);
      if (saved != null && saved >= 0 && saved < _tabCount && mounted) {
        setState(() {
          _tab = saved;
          _opened.add(saved);
        });
      }
    } catch (e) {
      debugPrint('Cannot read the last tab: $e');
    }
  }

  Route<dynamic>? _ownRoute;

  void _onTabRequest() {
    final tab = HomeScreen._tabRequest.value;
    if (tab == null || !mounted) return;
    HomeScreen._tabRequest.value = null;
    _selectTab(tab);
  }

  void _selectTab(int tab) {
    setState(() {
      _tab = tab;
      _opened.add(tab);
    });
    SharedPreferences.getInstance()
        .then((prefs) => prefs.setInt(_tabKey, tab))
        .catchError((Object e) {
      debugPrint('Cannot keep the tab: $e');
      return false;
    });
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
    WidgetsBinding.instance.removeObserver(_onResume);
    // Remove listeners to avoid memory leaks
    try {
      Provider.of<ChatLobby>(context, listen: false)
          .removeListener(_updateAppBadge);
      Provider.of<RoomChatLobby>(context, listen: false)
          .removeListener(_updateAppBadge);
    } catch (_) {
      // Providers might be already disposed during logout/shutdown
    }
    HomeScreen._tabRequest.removeListener(_onTabRequest);
    HomeScreen._shown--;
    if (HomeScreen._route == _ownRoute) HomeScreen._route = null;
    super.dispose();
  }

  /// Opens [route] in the detail pane on a desktop layout, as a page on a
  /// phone, and refreshes the lists when the page is closed.
  /// The returned future ends when the page is closed (at once on a desktop
  /// layout).
  Future<void> _open(String route, {Object? arguments}) async {
    if (_desktop) {
      _showDesktopRoute(route, arguments: arguments);
      return;
    }
    await Navigator.pushNamed(context, route, arguments: arguments);
    if (mounted) unawaited(fetchdata(context));
  }

  /// The page of the manual that explains each tab, in the order of
  /// [_titles].
  static const _manualPages = [
    'home',
    'network',
    'people',
    'chats',
    'forums',
    'forums',
  ];

  static const _titles = [
    'Home',
    'Network',
    'People',
    'Chat',
    'Forums',
    'Channels',
  ];

  /// The entries of the bottom navigation, in the order of [_titles] for the
  /// tabs.
  List<ScrollNavItem> _navItems(BuildContext context) {
    ScrollNavItem tab(int index, Widget icon, Widget selectedIcon) =>
        ScrollNavItem(
          label: _titles[index],
          icon: icon,
          selectedIcon: selectedIcon,
          onTap: () => _selectTab(index),
        );
    return [
      tab(0, const Icon(Icons.home_outlined), const Icon(Icons.home)),
      tab(
        1,
        _badged(Icons.share_outlined, _peerUnread),
        _badged(Icons.share, _peerUnread),
      ),
      tab(2, const Icon(Icons.people_outline), const Icon(Icons.people)),
      tab(
        _chatTab,
        _badged(Icons.chat_bubble_outline, _chatUnread),
        _badged(Icons.chat_bubble, _chatUnread),
      ),
      tab(
        _forumsTab,
        const Icon(Icons.forum_outlined),
        const Icon(Icons.forum),
      ),
      tab(
        _channelsTab,
        const Icon(Icons.campaign_outlined),
        const Icon(Icons.campaign),
      ),
      ScrollNavItem(
        label: 'Preferences',
        icon: const Icon(Icons.settings_outlined),
        onTap: () => _open('/settings'),
      ),
      ScrollNavItem(
        label: 'Statistics',
        icon: const Icon(Icons.query_stats_outlined),
        onTap: () => _open('/statistics'),
      ),
      ScrollNavItem(
        label: 'Manual',
        icon: const Icon(Icons.menu_book_outlined),
        onTap: () => openManual(context),
      ),
      if (Platform.isAndroid)
        ScrollNavItem(
          label: 'Quit',
          icon: const Icon(Icons.power_settings_new),
          color: context.rs.downInk,
          onTap: () => confirmAndQuit(context),
        ),
      if (Platform.isIOS)
        ScrollNavItem(
          label: 'Log out',
          icon: const Icon(Icons.logout),
          color: context.rs.downInk,
          onTap: () => confirmAndLogOut(context),
        ),
    ];
  }

  /// A navigation icon with the count of what is unread behind it, as the
  /// web UI badges its menu: open chats, rooms and invitations on Chat,
  /// direct chats on Network too.
  Widget _badged(IconData icon, int Function(ChatLobby, RoomChatLobby) count) {
    return Consumer2<ChatLobby, RoomChatLobby>(
      builder: (context, chatLobby, roomChatLobby, _) {
        final unread = count(chatLobby, roomChatLobby);
        if (unread == 0) return Icon(icon);
        return Badge(
          label: Text(unread > 99 ? '99+' : '$unread'),
          child: Icon(icon),
        );
      },
    );
  }

  static int _chatUnread(ChatLobby chatLobby, RoomChatLobby roomChatLobby) =>
      chatLobby.subscribedlist.fold(0, (sum, chat) => sum + chat.unreadCount) +
      chatLobby.pendingInviteCount +
      roomChatLobby.distantUnreadCount +
      roomChatLobby.peerUnreadCount;

  static int _peerUnread(ChatLobby _, RoomChatLobby roomChatLobby) =>
      roomChatLobby.peerUnreadCount;

  Widget _buildHomeScaffold({required bool desktop}) {
    _desktop = desktop;
    return Scaffold(
      resizeToAvoidBottomInset: false,
      appBar: AppBar(
        // The root of the app: nothing to go back to.
        automaticallyImplyLeading: false,
        title: Text(_titles[_tab]),
        actions: [ManualButton(_manualPages[_tab])],
      ),
      body: Stack(
        children: [
          IndexedStack(
            index: _tab,
            children: [
              HomeTab(open: _open),
              NetworkTab(
                open: _open,
                onOpenPeerChat: desktop ? _openPeerChat : null,
              ),
              PeopleTab(
                open: _open,
                onOpenRoom: desktop ? _openRoom : null,
              ),
              ChatsTab(
                open: _open,
                onOpenRoom: desktop ? _openRoom : null,
                onOpenPeerChat: desktop ? _openPeerChat : null,
              ),
              for (final (tab, kind) in const [
                (_forumsTab, GxsContentKind.forums),
                (_channelsTab, GxsContentKind.channels),
              ])
                if (_opened.contains(tab))
                  GxsGroupsScreen(kind: kind, open: _open)
                else
                  const SizedBox.shrink(),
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
      bottomNavigationBar: ScrollNavBar(
        selectedIndex: _tab,
        items: _navItems(context),
      ),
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
                color: context.rs.brand,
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

/// Calls back each time the application comes back to the foreground.
class _OnResume with WidgetsBindingObserver {
  _OnResume(this.callback);

  final VoidCallback callback;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) callback();
  }
}
