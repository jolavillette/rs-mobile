import 'package:flutter/material.dart';
import 'package:retroshare/apiUtils/gxs_content.dart';
import 'package:retroshare/ui/about_retroshare_screen.dart';
import 'package:retroshare/ui/about_screen.dart';
import 'package:retroshare/ui/app_update_screen.dart';
import 'package:retroshare/ui/appearance_screen.dart';
import 'package:retroshare/ui/add_friend/add_friend_screen.dart';
import 'package:retroshare/ui/change_identity_screen.dart';
import 'package:retroshare/ui/chat_settings_screen.dart';
import 'package:retroshare/ui/create_identity/create_identity_screen.dart';
import 'package:retroshare/ui/create_room_screen.dart';
import 'package:retroshare/ui/direct_peer_chat_screen.dart';
import 'package:retroshare/ui/discover_chats_screen.dart';
import 'package:retroshare/ui/files_settings_screen.dart';
import 'package:retroshare/ui/forums_channels_settings_screen.dart';
import 'package:retroshare/ui/manual/manual_screen.dart';
import 'package:retroshare/ui/friend_location_detail_screen.dart';
import 'package:retroshare/ui/friend_profile_screen.dart';
import 'package:retroshare/ui/friends_locations_screen.dart';
import 'package:retroshare/ui/gxs/channel_screen.dart';
import 'package:retroshare/ui/gxs/forum_screen.dart';
import 'package:retroshare/ui/gxs/forum_view.dart';
import 'package:retroshare/ui/gxs/gxs_groups_screen.dart';
import 'package:retroshare/ui/home/home_screen.dart';
import 'package:retroshare/ui/launch_transition_screen.dart';
import 'package:retroshare/ui/mobile_services_settings_screen.dart';
import 'package:retroshare/ui/network_settings_screen.dart';
import 'package:retroshare/ui/node_screen.dart';
import 'package:retroshare/ui/notification_screen.dart';
import 'package:retroshare/ui/profile_screen.dart';
import 'package:retroshare/ui/room/room_screen.dart';
import 'package:retroshare/ui/search_screen.dart';
import 'package:retroshare/ui/settings_screen.dart';
import 'package:retroshare/ui/signin_screen.dart';
import 'package:retroshare/ui/signup_screen.dart';
import 'package:retroshare/ui/splash_screen.dart';
import 'package:retroshare/ui/statistics_screen.dart';
import 'package:retroshare/ui/update_identity_screen.dart';
import 'package:retroshare_api_wrapper/retroshare.dart'
    show Chat, Identity, Location;

class RouteGenerator {
  static Route<dynamic> generateRoute(RouteSettings settings) {
    final args = settings.arguments;

    switch (settings.name) {
      case '/':
        if (args is Map<String, dynamic>) {
          return MaterialPageRoute(
            builder: (_) => SplashScreen(
              isLoading: args['isLoading'] as bool? ?? false,
              spinner: args['spinner'] as bool? ?? false,
              statusText: args['statusText'] as String? ?? '',
            ),
          );
        }
        return MaterialPageRoute(builder: (_) => const SplashScreen());
      case '/home':
        return MaterialPageRoute(builder: (_) => const HomeScreen());
      case '/signin':
        return MaterialPageRoute(builder: (_) => const SignInScreen());
      case '/signup':
        return MaterialPageRoute(builder: (_) => const SignUpScreen());
      case '/launch_transition':
        return MaterialPageRoute(
          builder: (_) => const LaunchTransitionScreen(),
        );
      case '/updateIdentity':
        if (args is Map<String, dynamic> && args['id'] is Identity) {
          return MaterialPageRoute(
            builder: (_) => UpdateIdentityScreen(
              curr: args['id'] as Identity,
            ),
          );
        }
        return MaterialPageRoute(builder: (_) => const UpdateIdentityScreen());
      case '/room':
        if (args is Map<String, dynamic> &&
            args['isRoom'] is bool &&
            args['chatData'] is Chat) {
          return MaterialPageRoute(
            builder: (_) => RoomScreen(
              isRoom: args['isRoom'] as bool,
              chat: args['chatData'] as Chat,
            ),
          );
        }
        debugPrint('Error: Invalid arguments for /room route: $args');
        return _errorRoute();
      case '/create_room':
        return MaterialPageRoute(builder: (_) => const CreateRoomScreen());
      case '/create_identity':
        if (args is bool) {
          return MaterialPageRoute(
            builder: (_) => CreateIdentityScreen(isFirstId: args),
          );
        }
        return MaterialPageRoute(
          builder: (_) => const CreateIdentityScreen(),
        );
      case '/profile':
        if (args is Map<String, dynamic> && args['id'] is Identity) {
          return MaterialPageRoute(
            builder: (_) => ProfileScreen(
              curr: args['id'] as Identity,
            ),
          );
        }
        return MaterialPageRoute(builder: (_) => const SplashScreen());
      case '/change_identity':
        return MaterialPageRoute(builder: (_) => const ChangeIdentityScreen());
      case '/add_friend':
        return MaterialPageRoute(builder: (_) => const AddFriendScreen());
      case '/discover_chats':
        return MaterialPageRoute(builder: (_) => const DiscoverChatsScreen());
      case '/search':
        if (args is int) {
          return MaterialPageRoute(
            builder: (_) => SearchScreen(initialTab: args),
          );
        }
        return MaterialPageRoute(
          builder: (_) => const SearchScreen(initialTab: 0),
        );
      case '/friends_locations':
        return MaterialPageRoute(
          builder: (_) => const FriendsLocationsScreen(),
        );
      case '/friend_profile':
        if (args is Map<String, dynamic> && args['gpgId'] is String) {
          return MaterialPageRoute(
            builder: (_) =>
                FriendProfileScreen(gpgId: args['gpgId'] as String),
          );
        }
        return _errorRoute();
      case '/friend_location_detail':
        if (args is Map<String, dynamic> && args['location'] is Location) {
          return MaterialPageRoute(
            builder: (_) => FriendLocationDetailScreen(
              location: args['location'] as Location,
            ),
          );
        }
        return _errorRoute();
      case '/peer_chat':
        if (args is Map<String, dynamic> && args['location'] is Location) {
          return MaterialPageRoute(
            builder: (_) => DirectPeerChatScreen(
              location: args['location'] as Location,
            ),
          );
        }
        return _errorRoute();
      case '/network_settings':
        return MaterialPageRoute(builder: (_) => const NetworkSettingsScreen());
      case '/mobile_services_settings':
        return MaterialPageRoute(
          builder: (_) => const MobileServicesSettingsScreen(),
        );
      case '/node':
        return MaterialPageRoute(builder: (_) => const NodeScreen());
      case '/settings':
        return MaterialPageRoute(builder: (_) => const SettingsScreen());
      case '/statistics':
        return MaterialPageRoute(builder: (_) => const StatisticsScreen());
      case '/manual':
        return MaterialPageRoute(
          builder: (_) => ManualScreen(
            page: settings.arguments is String
                ? settings.arguments! as String
                : 'index',
          ),
        );
      case '/chat_settings':
        return MaterialPageRoute(builder: (_) => const ChatSettingsScreen());
      case '/about':
        return MaterialPageRoute(builder: (_) => const AboutRetroShareScreen());
      case '/app_update':
        return MaterialPageRoute(builder: (_) => const AppUpdateScreen());
      case '/appearance':
        return MaterialPageRoute(builder: (_) => const AppearanceScreen());
      case '/web_help':
        return MaterialPageRoute(builder: (_) => const AboutScreen());
      case '/forums':
        return MaterialPageRoute(
          builder: (_) => const GxsGroupsScreen(kind: GxsContentKind.forums),
        );
      case '/channels':
        return MaterialPageRoute(
          builder: (_) => const GxsGroupsScreen(kind: GxsContentKind.channels),
        );
      case '/forum':
        if (args is GxsGroup) {
          return MaterialPageRoute(
            builder: (_) => ForumViewScreen(group: args),
          );
        }
        return _errorRoute();
      case '/channel':
        if (args is GxsGroup) {
          return MaterialPageRoute(builder: (_) => ChannelScreen(group: args));
        }
        return _errorRoute();
      case '/forum_thread':
        if (args is Map<String, dynamic>) {
          final group = args['group'];
          final thread = args['thread'];
          if (group is GxsGroup && thread is ForumThread) {
            return MaterialPageRoute(
              builder: (_) => ForumThreadScreen(group: group, thread: thread),
            );
          }
        }
        return _errorRoute();
      case '/notification':
        return MaterialPageRoute(builder: (_) => const NotificationScreen());
      case '/forums_channels_settings':
        return MaterialPageRoute(
          builder: (_) => const ForumsChannelsSettingsScreen(),
        );
      case '/files_settings':
        return MaterialPageRoute(builder: (_) => const FilesSettingsScreen());
      default:
        debugPrint('Error: Route not found: ${settings.name}');
        return _errorRoute();
    }
  }

  static Route<dynamic> _errorRoute() {
    return MaterialPageRoute(
      builder: (_) {
        return Scaffold(
          appBar: AppBar(
            title: const Text('Error'),
          ),
          body: const Center(
            child: Text('Page not found or invalid arguments.'),
          ),
        );
      },
    );
  }
}
