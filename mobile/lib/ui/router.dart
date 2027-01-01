import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/state/gate.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/server.dart';
import 'package:postit/state/setup.dart';
import 'package:postit/state/workspace.dart';
import 'package:postit/ui/screens/account_detail_screen.dart';
import 'package:postit/ui/screens/ai_add_provider_screen.dart';
import 'package:postit/ui/screens/ai_history_screen.dart';
import 'package:postit/ui/screens/ai_provider_detail_screen.dart';
import 'package:postit/ui/screens/ai_providers_screen.dart';
import 'package:postit/ui/screens/account_import_screen.dart';
import 'package:postit/ui/screens/accounts_screen.dart';
import 'package:postit/ui/screens/alerts_screen.dart';
import 'package:postit/ui/screens/brand_profile_screen.dart';
import 'package:postit/ui/screens/calendar_screen.dart';
import 'package:postit/ui/screens/campaigns_screen.dart';
import 'package:postit/ui/screens/connect_confirm_screen.dart';
import 'package:postit/ui/screens/connect_credentials_screen.dart';
import 'package:postit/ui/screens/composer_screen.dart';
import 'package:postit/ui/screens/contact_detail_screen.dart';
import 'package:postit/ui/screens/contact_lists_screen.dart';
import 'package:postit/ui/screens/contacts_screen.dart';
import 'package:postit/ui/screens/connect_platform_screen.dart';
import 'package:postit/ui/screens/delegations_screen.dart';
import 'package:postit/ui/screens/drafts_screen.dart';
import 'package:postit/ui/screens/history_screen.dart';
import 'package:postit/ui/screens/home_screen.dart';
import 'package:postit/ui/screens/media_library_screen.dart';
import 'package:postit/ui/screens/publish_job_screen.dart';
import 'package:postit/ui/screens/queue_screen.dart';
import 'package:postit/ui/screens/preferences_screen.dart';
import 'package:postit/ui/screens/profile_screen.dart';
import 'package:postit/ui/screens/server_screen.dart';
import 'package:postit/ui/screens/setup_wizard_screen.dart';
import 'package:postit/ui/screens/shell_screen.dart';
import 'package:postit/ui/screens/target_groups_screen.dart';
import 'package:postit/ui/screens/sign_in_screen.dart';
import 'package:postit/ui/screens/status_screens.dart';
import 'package:postit/ui/screens/suppressions_screen.dart';
import 'package:postit/ui/screens/user_detail_screen.dart';
import 'package:postit/ui/screens/users_screen.dart';
import 'package:postit/ui/widgets/schedule_input.dart' show parseWallTime;
import 'package:postit/ui/workspace_paths.dart';

final _slotTimePattern = RegExp(r'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}$');

/// The route's `at` slot time, or null unless it is a valid `YYYY-MM-DDTHH:MM`.
String? _slotTime(String? raw) {
  if (raw == null || !_slotTimePattern.hasMatch(raw)) return null;
  return parseWallTime(raw) == null ? null : raw;
}

class _RouterMemory {
  String? location;
}

final _routerMemoryProvider = Provider<_RouterMemory>((ref) => _RouterMemory());

final routerProvider = Provider<GoRouter>((ref) {
  final memory = ref.watch(_routerMemoryProvider);
  ref.watch(activeWorkspaceOwnerIdProvider);
  final switchTarget = ref.read(workspaceSwitchTargetProvider);
  final explicit = switchTarget.location;
  switchTarget.location = null;
  final previous = memory.location;
  final initialLocation = explicit ?? (previous == null ? '/startup' : locationAfterSwitch(Uri.parse(previous)));
  final refresh = ValueNotifier<int>(0);
  void bump(Object? previous, Object? next) => refresh.value++;
  ref
    ..listen(sessionManagerProvider, bump)
    ..listen(sessionStateProvider, bump)
    ..listen(meProvider, bump)
    ..listen(serverChosenProvider, bump)
    ..onDispose(refresh.dispose);

  final router = GoRouter(
    initialLocation: initialLocation,
    refreshListenable: refresh,
    redirect: (context, state) {
      final target = gateTarget(
        startup: ref.read(sessionManagerProvider),
        session: ref.read(sessionStateProvider),
        me: ref.read(meProvider),
        serverChosen: ref.read(serverChosenProvider),
      );
      final isAdmin = ref.read(meProvider).value?.role == RoleDto.admin;
      final ownWorkspace = ref.read(activeWorkspaceOwnerIdProvider) == null;
      return redirectFor(target, state.matchedLocation, isAdmin: isAdmin, ownWorkspace: ownWorkspace);
    },
    routes: [
      GoRoute(path: '/', redirect: (_, _) => '/home'),
      GoRoute(path: '/startup', builder: (_, _) => const StartupScreen()),
      GoRoute(path: '/error', builder: (_, _) => const ErrorScreen()),
      GoRoute(path: '/not-configured', builder: (_, _) => const NotConfiguredScreen()),
      GoRoute(path: '/server', builder: (_, _) => const ServerScreen()),
      GoRoute(path: '/sign-in', builder: (_, _) => const SignInScreen()),
      GoRoute(path: '/pending', builder: (_, _) => const PendingScreen()),
      GoRoute(path: '/unavailable', builder: (_, _) => const UnavailableScreen()),
      GoRoute(
        path: '/setup',
        builder: (_, state) =>
            SetupWizardScreen(added: state.extra is AddedAiProvider ? state.extra as AddedAiProvider : null),
      ),
      StatefulShellRoute.indexedStack(
        builder: (_, _, shell) => ShellScreen(shell: shell),
        branches: [
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: '/home',
                builder: (_, _) => const HomeScreen(),
                routes: [
                  GoRoute(path: 'queue', builder: (_, _) => const QueueScreen()),
                  GoRoute(path: 'history', builder: (_, _) => const HistoryScreen()),
                  GoRoute(
                    path: 'publish-jobs/:id',
                    builder: (_, state) => PublishJobScreen(id: state.pathParameters['id']!),
                  ),
                ],
              ),
            ],
          ),
          StatefulShellBranch(
            routes: [GoRoute(path: '/calendar', builder: (_, _) => const CalendarScreen())],
          ),
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: '/compose',
                builder: (_, _) => const DraftsScreen(),
                routes: [
                  GoRoute(
                    path: ':postId',
                    builder: (_, state) => ComposerScreen(
                      postId: state.pathParameters['postId'] == 'new' ? null : state.pathParameters['postId'],
                      initialMode: state.uri.queryParameters['mode'],
                      initialSchedule: _slotTime(state.uri.queryParameters['at']),
                    ),
                  ),
                ],
              ),
            ],
          ),
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: '/alerts',
                builder: (_, _) => const AlertsScreen(),
                routes: [
                  GoRoute(
                    path: 'publish-jobs/:id',
                    builder: (_, state) => PublishJobScreen(id: state.pathParameters['id']!),
                  ),
                ],
              ),
            ],
          ),
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: '/profile',
                builder: (_, _) => const ProfileScreen(),
                routes: [
                  GoRoute(path: 'preferences', builder: (_, _) => const PreferencesScreen()),
                  GoRoute(
                    path: 'delegations',
                    builder: (_, state) => DelegationsScreen(tabParam: state.uri.queryParameters['tab']),
                  ),
                  GoRoute(
                    path: 'accounts',
                    builder: (_, _) => const AccountsScreen(),
                    routes: [
                      GoRoute(
                        path: 'connect',
                        builder: (_, _) => const ConnectPlatformScreen(),
                        routes: [
                          GoRoute(path: 'confirm', builder: (_, _) => const ConnectConfirmScreen()),
                          GoRoute(
                            path: ':platform/credentials',
                            builder: (_, state) =>
                                ConnectCredentialsScreen(platform: state.pathParameters['platform']!),
                          ),
                        ],
                      ),
                      GoRoute(
                        path: 'import/:platform',
                        builder: (_, state) => AccountImportScreen(platform: state.pathParameters['platform']!),
                      ),
                      GoRoute(
                        path: ':id',
                        builder: (_, state) => AccountDetailScreen(id: state.pathParameters['id']!),
                      ),
                    ],
                  ),
                  GoRoute(
                    path: 'contacts',
                    builder: (_, state) => ContactsScreen(initialListId: state.uri.queryParameters['list']),
                    routes: [
                      GoRoute(path: 'lists', builder: (_, _) => const ContactListsScreen()),
                      GoRoute(path: 'suppressions', builder: (_, _) => const SuppressionsScreen()),
                      GoRoute(
                        path: ':id',
                        builder: (_, state) => ContactDetailScreen(id: state.pathParameters['id']!),
                      ),
                    ],
                  ),
                  GoRoute(path: 'target-groups', builder: (_, _) => const TargetGroupsScreen()),
                  GoRoute(path: 'media', builder: (_, _) => const MediaLibraryScreen()),
                  GoRoute(path: 'brand', builder: (_, _) => const BrandProfileScreen()),
                  GoRoute(path: 'campaigns', builder: (_, _) => const CampaignsScreen()),
                  GoRoute(
                    path: 'ai',
                    builder: (_, _) => const AiProvidersScreen(),
                    routes: [
                      GoRoute(path: 'new', builder: (_, _) => const AiAddProviderScreen()),
                      GoRoute(path: 'history', builder: (_, _) => const AiHistoryScreen()),
                      GoRoute(
                        path: ':id',
                        builder: (_, state) => AiProviderDetailScreen(
                          id: state.pathParameters['id']!,
                          initialTest: state.extra is AiTestResultDto ? state.extra as AiTestResultDto : null,
                        ),
                      ),
                    ],
                  ),
                  GoRoute(
                    path: 'users',
                    builder: (_, _) => const UsersScreen(),
                    routes: [
                      GoRoute(
                        path: ':id',
                        builder: (_, state) => UserDetailScreen(id: state.pathParameters['id']!),
                      ),
                    ],
                  ),
                ],
              ),
            ],
          ),
        ],
      ),
    ],
  );
  void track() {
    final uri = router.routerDelegate.currentConfiguration.uri;
    memory.location = uri.toString();
    // Reading the provider here rather than watching it in routerProvider keeps a navigation from
    // rebuilding the router. Any page outside the setup flows leaves a stale return path behind.
    if (!isSetupFlowPath(uri.path)) ref.read(setupReturnPathProvider).clear();
  }

  router.routerDelegate.addListener(track);
  ref.onDispose(() {
    try {
      if (router.routerDelegate.currentConfiguration.isNotEmpty) {
        memory.location = router.state.uri.toString();
      }
    } on Object {
      // The router never mounted; nothing to remember.
    }
    router.routerDelegate.removeListener(track);
    router.dispose();
  });
  return router;
});
