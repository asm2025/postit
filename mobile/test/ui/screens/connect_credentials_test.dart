import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/http/api_error.dart';
import 'package:postit/state/accounts.dart';
import 'package:postit/state/brand_profile.dart';
import 'package:postit/state/pending_connection.dart';
import 'package:postit/state/platforms.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/setup.dart';
import 'package:postit/ui/widgets/platform_badge.dart';

import '../../helpers/fake_accounts.dart';
import '../../helpers/fake_brand_campaigns.dart';
import '../../helpers/fake_users.dart';
import '../../helpers/harness.dart';

Map<String, Object?> _msg(String key, String en) => {'key': key, 'en': en};

AgentDescriptor _platform({
  String id = 'p1',
  String name = 'Social One',
  List<Map<String, String>> steps = const [],
  String? url,
  Map<String, Object?>? schema,
}) => AgentDescriptor.fromJson({
  'platform': id,
  'display_name': name,
  'brand_color': '#336699',
  'kind': 'broadcast',
  'connect': {
    'method': 'credentials',
    'schema':
        schema ??
        {
          'type': 'object',
          'required': ['token'],
          'properties': {
            'token': {'type': 'string', 'x-postit-label': _msg('p.token', 'Bot token'), 'x-postit-secret': true},
            'chat': {'type': 'string', 'x-postit-label': _msg('p.chat', 'Chat ID')},
          },
        },
  },
  'formats': <Object?>[],
  'capabilities': <Object?>[],
  'config_schema_version': 1,
  'quota_buckets': <Object?>[],
  'options_schema': <String, Object?>{},
  'guide': {'steps': steps, 'url': url},
});

Future<ProviderContainer> _pumpApp(
  WidgetTester tester, {
  required FakeAccountsRepository accounts,
  required List<AgentDescriptor> platforms,
  String path = '/profile/accounts/connect/p1/credentials',
  DateTime Function()? clock,
}) async {
  final manager = await signedInManager();
  await pumpApp(
    tester,
    clock: clock,
    overrides: [
      sessionManagerProvider.overrideWith((ref) async => manager),
      meProvider.overrideWith((ref) async => fakeMe(StatusDto.active)),
      meRepositoryProvider.overrideWithValue(
        FakeMeRepository(fakePreferences('en-US', timezone: 'UTC', setupPending: true)),
      ),
      brandProfileRepositoryProvider.overrideWithValue(FakeBrandProfileRepository()),
      accountsRepositoryProvider.overrideWithValue(accounts),
      platformsRepositoryProvider.overrideWithValue(FakePlatformsRepository(platforms)),
    ],
  );
  GoRouter.of(tester.element(find.byType(NavigationBar))).go(path);
  await tester.pumpAndSettle();
  return ProviderScope.containerOf(tester.element(find.byType(NavigationBar)));
}

String _path(WidgetTester tester) {
  final element = tester.element(find.byType(Scaffold).last);
  return GoRouter.of(element).state.uri.path;
}

class _FlakyPlatforms extends FakePlatformsRepository {
  _FlakyPlatforms() : super([fakePlatform()]);
  bool fail = false;

  @override
  Future<List<AgentDescriptor>> list() async => fail ? throw const ApiError(0, 'network') : super.list();
}

void main() {
  testWidgets('each platform shows its icon and its name once', (tester) async {
    final semantics = tester.ensureSemantics();
    await _pumpApp(
      tester,
      accounts: FakeAccountsRepository([]),
      platforms: [_platform()],
      path: '/profile/accounts/connect',
    );

    final card = find.byKey(const ValueKey('platform-p1'));
    expect(find.descendant(of: card, matching: find.byType(PlatformBadge)), findsOneWidget);
    expect(find.descendant(of: card, matching: find.text('Social One')), findsOneWidget);
    expect('Social One'.allMatches(tester.getSemantics(find.text('Social One')).label), hasLength(1));
    semantics.dispose();
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('shows the guide steps and external link from the platform descriptor', (tester) async {
    final platform = _platform(
      steps: [
        {'key': 'p.s1', 'en': 'Open BotFather'},
        {'key': 'p.s2', 'en': 'Create a bot'},
      ],
      url: 'https://help.example.test/bots',
    );
    await _pumpApp(tester, accounts: FakeAccountsRepository([]), platforms: [platform]);

    expect(find.text('Before you start'), findsOneWidget);
    expect(find.text('Open BotFather'), findsOneWidget);
    expect(find.text('Create a bot'), findsOneWidget);
    expect(find.text('More help'), findsOneWidget);
    expect(find.byTooltip('https://help.example.test/bots'), findsOneWidget);
    expect(find.text('Bot token *'), findsOneWidget);
    expect(find.text('Chat ID'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('empty discovery shows the message and creates no pending connection', (tester) async {
    final repo = FakeAccountsRepository([])..credentialResponse = CredentialCheckResponse(discovered: const []);
    await _pumpApp(tester, accounts: repo, platforms: [_platform()]);

    await tester.ensureVisible(find.byKey(const ValueKey('connect-check')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('connect-check')));
    await tester.pumpAndSettle();

    expect(find.text('These credentials work, but they reach no account.'), findsOneWidget);
    expect(_path(tester), '/profile/accounts/connect/p1/credentials');
    expect(repo.cancelPendingCalls, isEmpty);
    final container = ProviderScope.containerOf(tester.element(find.byType(Scaffold).last));
    expect(container.read(pendingConnectionProvider), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets("credentials_invalid shows the agent's message under the named field", (tester) async {
    final repo = FakeAccountsRepository([])
      ..credentialError = ApiError.from(422, {
        'code': 'credentials_invalid',
        'field': 'token',
        'message': {'key': 'p.bad_token', 'en': 'That token is expired.'},
      });
    await _pumpApp(tester, accounts: repo, platforms: [_platform()]);

    await tester.ensureVisible(find.byKey(const ValueKey('connect-check')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('connect-check')));
    await tester.pumpAndSettle();

    expect(
      find.descendant(
        of: find.byKey(const ValueKey('schema-field-token')),
        matching: find.text('That token is expired.'),
      ),
      findsOneWidget,
    );
    expect(repo.credentialCalls, hasLength(1));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a validation_failed violation renders under its field', (tester) async {
    final repo = FakeAccountsRepository([])
      ..credentialError = ApiError.from(422, {
        'code': 'validation_failed',
        'violations': [
          {
            'code': 'option_too_long',
            'path': 'options.token',
            'params': {'name': 'Token', 'max': 5, 'actual': 9},
          },
        ],
      });
    await _pumpApp(tester, accounts: repo, platforms: [_platform()]);

    await tester.ensureVisible(find.byKey(const ValueKey('connect-check')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('connect-check')));
    await tester.pumpAndSettle();

    expect(
      find.descendant(
        of: find.byKey(const ValueKey('schema-field-token')),
        matching: find.text('Token can be at most 5 characters.'),
      ),
      findsOneWidget,
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('the checklist confirms chosen accounts and shows skipped-elsewhere count', (tester) async {
    final repo = FakeAccountsRepository([])
      ..credentialResponse = CredentialCheckResponse(
        connectId: 'cid1',
        pendingId: 'pid1',
        expiresAt: DateTime.utc(2026, 12, 1),
        discovered: [
          DiscoveredAccountDto.fromJson({'remote_id': 'r1', 'display_name': 'One'}),
          DiscoveredAccountDto.fromJson({'remote_id': 'r2', 'display_name': 'Two'}),
        ],
      )
      ..confirmResponse = ConfirmResponse.fromJson({
        'connected': [
          {'account': fakeAccount('a1').toJson(), 'change': 'created'},
        ],
        'skipped_elsewhere': 1,
        'unknown': <String>[],
      });
    final container = await _pumpApp(tester, accounts: repo, platforms: [_platform()]);

    await tester.ensureVisible(find.byKey(const ValueKey('connect-check')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('connect-check')));
    await tester.pumpAndSettle();
    expect(_path(tester), '/profile/accounts/connect/confirm');
    expect(find.text('Choose the accounts to connect'), findsOneWidget);
    expect(container.read(pendingConnectionProvider)?.connectId, 'cid1');

    await tester.tap(find.byKey(const ValueKey('discovered-r2')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('connect-confirm')));
    await tester.pumpAndSettle();

    expect(repo.confirmCalls, [
      {
        'connect_id': 'cid1',
        'account_ids': ['r1'],
      },
    ]);
    expect(find.text('1 account connected.'), findsOneWidget);
    expect(find.text('1 account was skipped because someone else already has it connected.'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('pending connections on Accounts show Cancel and Start again, never Confirm', (tester) async {
    final expiry = DateTime(2026, 10, 16, 9, 10).toUtc().toIso8601String();
    final repo = FakeAccountsRepository([])
      ..pending.add(
        PendingSummaryDto.fromJson({
          'pending_id': 'pend1',
          'platform': 'p1',
          'created_at': '2026-10-16T09:00:00Z',
          'expires_at': expiry,
        }),
      );
    await _pumpApp(tester, accounts: repo, platforms: [_platform()], path: '/profile/accounts');

    expect(find.textContaining('Unfinished connection to Social One, expires in 10 min'), findsOneWidget);
    expect(find.byKey(const ValueKey('pending-cancel-pend1')), findsOneWidget);
    expect(find.byKey(const ValueKey('pending-start-pend1')), findsOneWidget);
    expect(find.text('Confirm'), findsNothing);

    await tester.tap(find.byKey(const ValueKey('pending-cancel-pend1')));
    await tester.pumpAndSettle();
    expect(repo.cancelPendingCalls, ['pend1']);
    expect(find.textContaining('Unfinished connection to Social One'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });
  testWidgets('an open checklist drops an expired connect_id and shows Start again', (tester) async {
    var now = DateTime(2026, 10, 16, 9);
    final repo = FakeAccountsRepository([])
      ..credentialResponse = CredentialCheckResponse(
        connectId: 'cid1',
        pendingId: 'pid1',
        expiresAt: now.add(const Duration(minutes: 10)),
        discovered: [
          DiscoveredAccountDto.fromJson({'remote_id': 'r1', 'display_name': 'One'}),
        ],
      );
    final container = await _pumpApp(tester, accounts: repo, platforms: [_platform()], clock: () => now);

    await tester.ensureVisible(find.byKey(const ValueKey('connect-check')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('connect-check')));
    await tester.pumpAndSettle();
    expect(_path(tester), '/profile/accounts/connect/confirm');
    expect(find.byKey(const ValueKey('connect-confirm')), findsOneWidget);

    now = now.add(const Duration(minutes: 11));
    await tester.pump(const Duration(minutes: 10));
    await tester.pumpAndSettle();

    expect(container.read(pendingConnectionProvider), isNull);
    expect(find.text('This connection expired. Start again.'), findsOneWidget);
    expect(find.byKey(const ValueKey('connect-confirm')), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a 404 on Confirm clears the connect_id and shows Start again', (tester) async {
    final repo = FakeAccountsRepository([])
      ..credentialResponse = CredentialCheckResponse(
        connectId: 'cid1',
        pendingId: 'pid1',
        expiresAt: DateTime(2026, 10, 16, 9, 10),
        discovered: [
          DiscoveredAccountDto.fromJson({'remote_id': 'r1', 'display_name': 'One'}),
        ],
      )
      ..confirmError = const ApiError(404, 'not_found');
    final container = await _pumpApp(tester, accounts: repo, platforms: [_platform()]);

    await tester.ensureVisible(find.byKey(const ValueKey('connect-check')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('connect-check')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('connect-confirm')));
    await tester.pumpAndSettle();

    expect(container.read(pendingConnectionProvider), isNull);
    expect(find.text('This connection expired. Start again.'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a 404 on Cancel clears the connect_id and shows Start again', (tester) async {
    final repo = FakeAccountsRepository([])
      ..credentialResponse = CredentialCheckResponse(
        connectId: 'cid1',
        pendingId: 'pid1',
        expiresAt: DateTime(2026, 10, 16, 9, 10),
        discovered: [
          DiscoveredAccountDto.fromJson({'remote_id': 'r1', 'display_name': 'One'}),
        ],
      )
      ..cancelPendingError = const ApiError(404, 'not_found');
    final container = await _pumpApp(tester, accounts: repo, platforms: [_platform()]);

    await tester.ensureVisible(find.byKey(const ValueKey('connect-check')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('connect-check')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('connect-cancel')));
    await tester.pumpAndSettle();

    expect(container.read(pendingConnectionProvider), isNull);
    expect(find.text('This connection expired. Start again.'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a confirm started from setup returns to setup after Done', (tester) async {
    final repo = FakeAccountsRepository([])
      ..credentialResponse = CredentialCheckResponse(
        connectId: 'cid1',
        pendingId: 'pid1',
        expiresAt: DateTime.utc(2026, 12, 1),
        discovered: [
          DiscoveredAccountDto.fromJson({'remote_id': 'r1', 'display_name': 'One'}),
        ],
      )
      ..confirmResponse = ConfirmResponse(connected: const [], skippedElsewhere: 0, unknown: const []);
    final container = await _pumpApp(tester, accounts: repo, platforms: [_platform()]);
    container.read(setupReturnPathProvider).setForSetup();

    await tester.ensureVisible(find.byKey(const ValueKey('connect-check')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('connect-check')));
    await tester.pumpAndSettle();
    expect(_path(tester), '/profile/accounts/connect/confirm');
    await tester.tap(find.byKey(const ValueKey('connect-confirm')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('connect-done')));
    await tester.pumpAndSettle();

    expect(_path(tester), '/setup');
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a cancel started from setup returns to setup', (tester) async {
    final repo = FakeAccountsRepository([])
      ..credentialResponse = CredentialCheckResponse(
        connectId: 'cid1',
        pendingId: 'pid1',
        expiresAt: DateTime.utc(2026, 12, 1),
        discovered: [
          DiscoveredAccountDto.fromJson({'remote_id': 'r1', 'display_name': 'One'}),
        ],
      );
    final container = await _pumpApp(tester, accounts: repo, platforms: [_platform()]);
    container.read(setupReturnPathProvider).setForSetup();

    await tester.ensureVisible(find.byKey(const ValueKey('connect-check')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('connect-check')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('connect-cancel')));
    await tester.pumpAndSettle();

    expect(repo.cancelPendingCalls, ['pid1']);
    expect(_path(tester), '/setup');
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a confirm outside setup ends on accounts after Done', (tester) async {
    final repo = FakeAccountsRepository([])
      ..credentialResponse = CredentialCheckResponse(
        connectId: 'cid1',
        pendingId: 'pid1',
        expiresAt: DateTime.utc(2026, 12, 1),
        discovered: [
          DiscoveredAccountDto.fromJson({'remote_id': 'r1', 'display_name': 'One'}),
        ],
      )
      ..confirmResponse = ConfirmResponse(connected: const [], skippedElsewhere: 0, unknown: const []);
    await _pumpApp(tester, accounts: repo, platforms: [_platform()]);

    await tester.ensureVisible(find.byKey(const ValueKey('connect-check')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('connect-check')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('connect-confirm')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('connect-done')));
    await tester.pumpAndSettle();

    expect(_path(tester), '/profile/accounts');
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('the platform list can be retried after a failed load', (tester) async {
    final platforms = _FlakyPlatforms();
    final manager = await signedInManager();
    await pumpApp(
      tester,
      overrides: [
        sessionManagerProvider.overrideWith((ref) async => manager),
        meProvider.overrideWith((ref) async => fakeMe(StatusDto.active)),
        accountsRepositoryProvider.overrideWithValue(FakeAccountsRepository([])),
        platformsRepositoryProvider.overrideWithValue(platforms),
      ],
    );
    for (final path in [
      '/profile/accounts/connect',
      '/profile/accounts/connect/p1/credentials',
      '/profile/accounts/import/p1',
    ]) {
      platforms.fail = true;
      final container = ProviderScope.containerOf(tester.element(find.byType(NavigationBar)));
      container.invalidate(platformsProvider);
      GoRouter.of(tester.element(find.byType(NavigationBar))).go(path);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('load-error-retry')), findsOneWidget, reason: path);
      platforms.fail = false;
      await tester.tap(find.byKey(const ValueKey('load-error-retry')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('load-error-retry')), findsNothing, reason: path);
      expect(find.text('Social One'), findsWidgets, reason: path);
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
