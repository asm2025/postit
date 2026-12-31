import 'dart:async';

import 'package:app_links_platform_interface/app_links_platform_interface.dart';
import 'package:material_ui/material_ui.dart' show CheckboxListTile, MaterialApp, Scaffold, SizedBox, ValueKey;
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/auth/session_manager.dart';
import 'package:postit/data/http/api_error.dart';
import 'package:postit/data/repositories/preferences_repository.dart';
import 'package:postit/data/deep_links/oauth_return_listener.dart';
import 'package:postit/state/accounts.dart';
import 'package:postit/state/brand_profile.dart';
import 'package:postit/state/pending_connection.dart';
import 'package:postit/state/platforms.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/setup.dart';
import 'package:postit/state/workspace.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/fake_accounts.dart';
import '../../helpers/fake_brand_campaigns.dart';
import '../../helpers/fake_users.dart';
import '../../helpers/fake_workspaces.dart';
import '../../helpers/fakes.dart';
import '../../helpers/harness.dart';

PendingConnectionDto _connectInfo() => PendingConnectionDto.fromJson({
  'platform': 'p1',
  'connect': ConnectKindDto.oauth.toJson(),
  'pending_id': 'pid1',
  'expires_at': '2026-12-01T10:00:00Z',
  'discovered': [
    {'remote_id': 'r1', 'display_name': 'One'},
  ],
});

void main() {
  late StreamController<Uri> links;

  setUp(() {
    links = StreamController<Uri>.broadcast();
  });

  tearDown(() async {
    await links.close();
  });

  Future<ProviderContainer> pumpReady(
    WidgetTester tester,
    FakeAccountsRepository repo, {
    List<WorkspaceDto>? workspaces,
    String? activeOwner,
  }) async {
    final manager = await signedInManager();
    await pumpApp(
      tester,
      workspaces: workspaces ?? [ownWorkspace()],
      overrides: [
        oauthLinksProvider.overrideWithValue(links.stream),
        sessionManagerProvider.overrideWith((ref) async => manager),
        meProvider.overrideWith((ref) async => fakeMe(StatusDto.active)),
        meRepositoryProvider.overrideWithValue(
          FakeMeRepository(fakePreferences('en-US', timezone: 'UTC', setupPending: true)),
        ),
        brandProfileRepositoryProvider.overrideWithValue(FakeBrandProfileRepository()),
        accountsRepositoryProvider.overrideWithValue(repo),
        platformsRepositoryProvider.overrideWithValue(FakePlatformsRepository([fakePlatform()])),
      ],
    );
    final container = ProviderScope.containerOf(tester.element(find.byType(Scaffold).last));
    if (activeOwner != null) {
      container.read(activeWorkspaceOwnerIdProvider.notifier).switchTo(activeOwner);
      await tester.pumpAndSettle();
    }
    return container;
  }

  String path(WidgetTester tester) {
    final element = tester.element(find.byType(Scaffold).last);
    return GoRouter.of(element).state.uri.path;
  }

  testWidgets('a valid ok link fetches the pending connection and opens the checklist', (tester) async {
    final repo = FakeAccountsRepository([])..connectInfoResult = _connectInfo();
    final container = await pumpReady(tester, repo);

    links.add(Uri.parse('postit-dev://oauth-done?result=ok&connect_id=abc'));
    await tester.pumpAndSettle();

    expect(repo.connectInfoCalls, ['abc']);
    expect(path(tester), '/profile/accounts/connect/confirm');
    expect(find.text('Choose the accounts to connect'), findsOneWidget);
    final held = container.read(pendingConnectionProvider);
    expect(held?.connectId, 'abc');
    expect(held?.pendingId, 'pid1');
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('an error link reports the translated OAuth result message', (tester) async {
    final repo = FakeAccountsRepository([]);
    await pumpReady(tester, repo);

    links.add(Uri.parse('postit-dev://oauth-done?result=error&code=account_connected_elsewhere'));
    await tester.pumpAndSettle();

    expect(path(tester), '/profile/accounts/connect');
    expect(find.text('Someone else already has that account connected.'), findsOneWidget);
    expect(repo.connectInfoCalls, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('wrong scheme, wrong host, and missing params are ignored', (tester) async {
    final repo = FakeAccountsRepository([]);
    final container = await pumpReady(tester, repo);

    for (final raw in [
      'other://oauth-done?result=ok&connect_id=abc',
      'postit-dev://auth/callback?result=ok&connect_id=abc',
      'postit-dev://oauth-done',
      'postit-dev://oauth-done?result=ok',
      'postit-dev://oauth-done?result=error',
    ]) {
      links.add(Uri.parse(raw));
      await tester.pumpAndSettle();
    }

    expect(repo.connectInfoCalls, isEmpty);
    expect(path(tester), '/home');
    expect(container.read(oauthResultCodeProvider), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a link that arrives before the session is restored is handled once the shell is ready', (tester) async {
    final repo = FakeAccountsRepository([])..connectInfoResult = _connectInfo();
    final manager = await signedInManager();
    final session = Completer<SessionManager?>();
    await pumpApp(
      tester,
      settle: false,
      overrides: [
        oauthLinksProvider.overrideWithValue(links.stream),
        sessionManagerProvider.overrideWith((ref) => session.future),
        meProvider.overrideWith((ref) async => fakeMe(StatusDto.active)),
        accountsRepositoryProvider.overrideWithValue(repo),
        platformsRepositoryProvider.overrideWithValue(FakePlatformsRepository([fakePlatform()])),
      ],
    );

    links.add(Uri.parse('postit-dev://oauth-done?result=ok&connect_id=abc'));
    await tester.pump();
    expect(repo.connectInfoCalls, isEmpty);

    session.complete(manager);
    await tester.pumpAndSettle();
    expect(repo.connectInfoCalls, ['abc']);
    expect(path(tester), '/profile/accounts/connect/confirm');
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a link while acting for an owner returns to the own workspace before fetching', (tester) async {
    final repo = FakeAccountsRepository([])..connectInfoResult = _connectInfo();
    final container = await pumpReady(
      tester,
      repo,
      workspaces: [
        ownWorkspace(),
        delegatedWorkspace('ownerA', name: 'Ada'),
      ],
      activeOwner: 'ownerA',
    );
    var ownerWasActiveAtFetch = true;
    repo.onConnectInfo = () {
      ownerWasActiveAtFetch = container.read(activeWorkspaceOwnerIdProvider) != null;
    };

    links.add(Uri.parse('postit-dev://oauth-done?result=ok&connect_id=abc'));
    await tester.pumpAndSettle();

    expect(container.read(activeWorkspaceOwnerIdProvider), isNull);
    expect(ownerWasActiveAtFetch, isFalse);
    expect(repo.connectInfoCalls, ['abc']);
    expect(path(tester), '/profile/accounts/connect/confirm');
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('the same connect_id delivered twice is handled once', (tester) async {
    final repo = FakeAccountsRepository([])..connectInfoResult = _connectInfo();
    await pumpReady(tester, repo);

    final link = Uri.parse('postit-dev://oauth-done?result=ok&connect_id=abc');
    links.add(link);
    await tester.pumpAndSettle();
    links.add(link);
    await tester.pumpAndSettle();

    expect(repo.connectInfoCalls, ['abc']);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a held link is dropped on sign-out', (tester) async {
    final repo = FakeAccountsRepository([])..connectInfoResult = _connectInfo();
    final manager = SessionManager(client: FakeAuthClient(), store: MemoryStore(), revoke: (_) async {});
    await manager.signIn();
    final me = Completer<MeDto>();
    await pumpApp(
      tester,
      settle: false,
      overrides: [
        oauthLinksProvider.overrideWithValue(links.stream),
        sessionManagerProvider.overrideWith((ref) async => manager),
        meProvider.overrideWith((ref) => me.future),
        accountsRepositoryProvider.overrideWithValue(repo),
        platformsRepositoryProvider.overrideWithValue(FakePlatformsRepository([fakePlatform()])),
      ],
    );

    links.add(Uri.parse('postit-dev://oauth-done?result=ok&connect_id=abc'));
    await tester.pump();
    await manager.signOut();
    me.complete(fakeMe(StatusDto.active));
    await tester.pump();
    await manager.signIn();
    await tester.pumpAndSettle();

    expect(repo.connectInfoCalls, isEmpty);
    expect(path(tester), '/home');
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a 404 from the fetch shows the expired message with Start again', (tester) async {
    final repo = FakeAccountsRepository([])..connectInfoResult = null;
    await pumpReady(tester, repo);

    links.add(Uri.parse('postit-dev://oauth-done?result=ok&connect_id=gone'));
    await tester.pumpAndSettle();

    expect(repo.connectInfoCalls, ['gone']);
    expect(path(tester), '/profile/accounts/connect/confirm');
    expect(find.text('This connection expired. Start again.'), findsOneWidget);
    expect(find.byKey(const ValueKey('checklist-start-again')), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });
  testWidgets('a failed fetch shows an error and lets a redelivered link retry', (tester) async {
    final repo = FakeAccountsRepository([])..connectInfoError = const ApiError(500, 'internal');
    final container = await pumpReady(tester, repo);

    final link = Uri.parse('postit-dev://oauth-done?result=ok&connect_id=abc');
    links.add(link);
    await tester.pumpAndSettle();

    expect(repo.connectInfoCalls, ['abc']);
    expect(path(tester), '/profile/accounts/connect');
    expect(find.text('Could not finish connecting. Try again.'), findsOneWidget);
    expect(container.read(oauthResultCodeProvider), 'fetch_failed');

    repo.connectInfoError = null;
    repo.connectInfoResult = _connectInfo();
    links.add(link);
    await tester.pumpAndSettle();
    expect(repo.connectInfoCalls, ['abc', 'abc']);
    expect(path(tester), '/profile/accounts/connect/confirm');
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('opening the picker from Accounts clears the previous OAuth error', (tester) async {
    final repo = FakeAccountsRepository([]);
    await pumpReady(tester, repo);
    links.add(Uri.parse('postit-dev://oauth-done?result=error&code=access_denied'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('oauth-result-error')), findsOneWidget);

    final element = tester.element(find.byType(Scaffold).last);
    GoRouter.of(element).go('/profile/accounts');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('accounts-connect')));
    await tester.pumpAndSettle();
    expect(path(tester), '/profile/accounts/connect');
    expect(find.byKey(const ValueKey('oauth-result-error')), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a held link is dropped on a server switch', (tester) async {
    SharedPreferences.setMockInitialValues({'postit.serverUrl': 'https://old.test'});
    final prefs = await PreferencesRepository.open();
    final repo = FakeAccountsRepository([])..connectInfoResult = _connectInfo();
    final manager = await signedInManager();
    final session = Completer<SessionManager?>();
    await pumpApp(
      tester,
      settle: false,
      preferences: prefs,
      overrides: [
        oauthLinksProvider.overrideWithValue(links.stream),
        sessionManagerProvider.overrideWith((ref) => session.future),
        meProvider.overrideWith((ref) async => fakeMe(StatusDto.active)),
        accountsRepositoryProvider.overrideWithValue(repo),
        platformsRepositoryProvider.overrideWithValue(FakePlatformsRepository([fakePlatform()])),
      ],
    );
    final container = ProviderScope.containerOf(tester.element(find.byType(MaterialApp)));

    links.add(Uri.parse('postit-dev://oauth-done?result=ok&connect_id=abc'));
    await tester.pump();
    await prefs.setServerUrl('https://new.test');
    container.invalidate(activeServerUrlProvider);
    await tester.pump();
    session.complete(manager);
    await tester.pumpAndSettle();

    expect(repo.connectInfoCalls, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });
  test('oauthLinksProvider emits the cold-start initial link before stream links', () async {
    final previous = AppLinksPlatform.instance;
    final source = StreamController<Uri>.broadcast();
    final initial = Uri.parse('postit-dev://oauth-done?result=ok&connect_id=cold');
    final late = Uri.parse('postit-dev://oauth-done?result=ok&connect_id=warm');
    AppLinksPlatform.instance = _FakeAppLinks(initial: initial, stream: source.stream);
    final c = ProviderContainer();
    addTearDown(() async {
      await source.close();
      AppLinksPlatform.instance = previous;
      c.dispose();
    });
    final received = <Uri>[];
    final sub = c.read(oauthLinksProvider).listen(received.add);
    addTearDown(sub.cancel);
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);
    source.add(late);
    await Future<void>.delayed(Duration.zero);
    expect(received, [initial, late]);
  });

  testWidgets('a second return replaces the finished checklist of the first', (tester) async {
    PendingConnectionDto info(String id) => PendingConnectionDto.fromJson({
      'platform': 'p1',
      'connect': ConnectKindDto.oauth.toJson(),
      'pending_id': 'p-$id',
      'expires_at': '2026-12-01T10:00:00Z',
      'discovered': [
        {'remote_id': id, 'display_name': 'Account $id'},
      ],
    });
    final repo = FakeAccountsRepository([])
      ..connectInfoResult = info('r1')
      ..confirmResponse = ConfirmResponse(connected: const [], skippedElsewhere: 0, unknown: const []);
    await pumpReady(tester, repo);
    links.add(Uri.parse('postit-dev://oauth-done?result=ok&connect_id=one'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('connect-confirm')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('connect-done')), findsOneWidget);

    repo.connectInfoResult = info('r2');
    links.add(Uri.parse('postit-dev://oauth-done?result=ok&connect_id=two'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('connect-done')), findsNothing);
    expect(tester.widget<CheckboxListTile>(find.byKey(const ValueKey('discovered-r2'))).value, isTrue);

    repo.connectInfoResult = info('r3');
    links.add(Uri.parse('postit-dev://oauth-done?result=ok&connect_id=three'));
    await tester.pumpAndSettle();
    expect(tester.widget<CheckboxListTile>(find.byKey(const ValueKey('discovered-r3'))).value, isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('an OAuth return started from setup ends on setup after Done', (tester) async {
    final repo = FakeAccountsRepository([])..connectInfoResult = _connectInfo();
    final container = await pumpReady(tester, repo);
    container.read(setupReturnPathProvider).setForSetup();

    links.add(Uri.parse('postit-dev://oauth-done?result=ok&connect_id=abc'));
    await tester.pumpAndSettle();
    expect(path(tester), '/profile/accounts/connect/confirm');

    await tester.tap(find.byKey(const ValueKey('connect-confirm')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('connect-done')));
    await tester.pumpAndSettle();

    expect(path(tester), '/setup');
    await tester.pumpWidget(const SizedBox.shrink());
  });
}

class _FakeAppLinks extends AppLinksPlatform with MockPlatformInterfaceMixin {
  _FakeAppLinks({required this.initial, required this.stream});
  final Uri? initial;
  final Stream<Uri> stream;

  @override
  Future<Uri?> getInitialLink() async => initial;

  @override
  Stream<Uri> get uriLinkStream => stream;
}
