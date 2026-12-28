import 'package:dio/dio.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/http/api_error.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/accounts.dart';
import 'package:postit/state/platforms.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/workspace.dart';
import 'package:postit/ui/screens/account_detail_screen.dart';
import 'package:postit/ui/theme/app_theme.dart';
import 'package:postit/ui/widgets/dns_check_section.dart';

import '../../helpers/fake_accounts.dart';
import '../../helpers/fake_users.dart';
import '../../helpers/fake_workspaces.dart';
import '../../helpers/harness.dart';

DomainFinding _finding(String code, String record, String status) =>
    DomainFinding.fromJson({'code': code, 'record': record, 'status': status});

DnsCheckResponse _response(List<DomainFinding> findings) => DnsCheckResponse(findings: findings);

ApiError _rateLimited(int? seconds) => ApiError.fromDio(
  DioException(
    requestOptions: RequestOptions(path: '/x'),
    response: Response(
      requestOptions: RequestOptions(path: '/x'),
      statusCode: 429,
      headers: Headers.fromMap({
        if (seconds != null) 'retry-after': ['$seconds'],
      }),
      data: {'code': 'rate_limited'},
    ),
  ),
);

Future<void> _pumpSection(WidgetTester tester, FakeAccountsRepository repo) async {
  final container = ProviderContainer(overrides: [accountsRepositoryProvider.overrideWithValue(repo)]);
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        locale: const Locale('en'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        theme: buildTheme(Brightness.light),
        home: const Scaffold(
          body: SingleChildScrollView(child: DnsCheckSection(accountId: 'a1')),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _tapCheck(WidgetTester tester) async {
  await tester.ensureVisible(find.byKey(const ValueKey('dns-check-button')));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(const ValueKey('dns-check-button')));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('submits the selector and shows each finding with its guidance', (tester) async {
    final repo = FakeAccountsRepository([])
      ..dnsResponse = _response([
        _finding('spf_weak', 'spf', 'weak'),
        _finding('dkim_ok', 'dkim', 'ok'),
        _finding('dmarc_missing', 'dmarc', 'missing'),
      ]);
    await _pumpSection(tester, repo);

    await tester.enterText(find.byKey(const ValueKey('dns-selector')), 's1');
    await _tapCheck(tester);

    expect(repo.dnsCalls, [
      {'id': 'a1', 'selector': 's1'},
    ]);
    expect(find.text('SPF'), findsOneWidget);
    expect(find.text('DKIM'), findsOneWidget);
    expect(find.text('DMARC'), findsOneWidget);
    expect(find.text('Needs attention'), findsOneWidget);
    expect(find.text('Looks good'), findsOneWidget);
    expect(find.text('Missing'), findsOneWidget);
    expect(find.text('The list of who may send is too loose'), findsOneWidget);
    expect(find.textContaining('receiving mail servers'), findsWidgets);
    expect(find.text('Your domain gives no instructions for forged mail'), findsOneWidget);
  });

  testWidgets('dkim_unknown wording depends on whether a selector was sent', (tester) async {
    final repo = FakeAccountsRepository([])..dnsResponse = _response([_finding('dkim_unknown', 'dkim', 'unknown')]);
    await _pumpSection(tester, repo);

    await _tapCheck(tester);
    expect(repo.dnsCalls.last['selector'], isNull);
    expect(find.textContaining('Enter the selector'), findsOneWidget);
    expect(find.textContaining("couldn't be looked up"), findsNothing);

    await tester.enterText(find.byKey(const ValueKey('dns-selector')), 's1');
    await _tapCheck(tester);
    expect(repo.dnsCalls.last['selector'], 's1');
    expect(find.textContaining("couldn't be looked up"), findsOneWidget);
    expect(find.textContaining('Enter the selector'), findsNothing);
  });

  testWidgets('a rejected selector is marked invalid', (tester) async {
    final repo = FakeAccountsRepository([])
      ..dnsError = ApiError.from(422, {'code': 'validation_failed', 'field': 'dkim_selector'});
    await _pumpSection(tester, repo);

    await tester.enterText(find.byKey(const ValueKey('dns-selector')), 'bad selector');
    await _tapCheck(tester);

    expect(
      find.text('A selector is one word made of letters, numbers, and hyphens, at most 63 characters.'),
      findsOneWidget,
    );
  });

  testWidgets('a rate limit shows the Retry-After seconds, or 60 when absent', (tester) async {
    final repo = FakeAccountsRepository([])..dnsError = _rateLimited(30);
    await _pumpSection(tester, repo);

    await _tapCheck(tester);
    expect(find.text('You have checked a lot in a short time. Try again in 30 seconds.'), findsOneWidget);

    repo.dnsError = _rateLimited(null);
    await _tapCheck(tester);
    expect(find.text('You have checked a lot in a short time. Try again in 60 seconds.'), findsOneWidget);
  });

  Future<void> pumpDetail(WidgetTester tester, {required List<String> capabilities, String? activeOwner}) async {
    final manager = await signedInManager();
    final accounts = FakeAccountsRepository([fakeAccount('a1', name: 'Newsletter')]);
    await pumpApp(
      tester,
      size: const Size(400, 1600),
      workspaces: activeOwner == null
          ? [ownWorkspace()]
          : [ownWorkspace(), delegatedWorkspace('ownerA', level: 'edit')],
      overrides: [
        sessionManagerProvider.overrideWith((ref) async => manager),
        meProvider.overrideWith((ref) async => fakeMe(StatusDto.active)),
        accountsRepositoryProvider.overrideWithValue(accounts),
        platformsRepositoryProvider.overrideWithValue(
          FakePlatformsRepository([fakePlatform(capabilities: capabilities)]),
        ),
      ],
    );
    final container = ProviderScope.containerOf(tester.element(find.byType(NavigationBar)));
    if (activeOwner != null) {
      container.read(activeWorkspaceOwnerIdProvider.notifier).switchTo(activeOwner);
      await tester.pumpAndSettle();
    }
    GoRouter.of(tester.element(find.byType(NavigationBar))).go('/profile/accounts/a1');
    await tester.pumpAndSettle();
  }

  testWidgets('only the owner of an account whose platform has the capability sees the check', (tester) async {
    await pumpDetail(tester, capabilities: ['sender_domain_check']);
    expect(find.byType(AccountDetailScreen), findsOneWidget);
    expect(find.text('Check my domain'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());

    await pumpDetail(tester, capabilities: ['sender_domain_check'], activeOwner: 'ownerA');
    expect(find.text('Check my domain'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());

    await pumpDetail(tester, capabilities: const []);
    expect(find.text('Check my domain'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
