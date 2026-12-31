import 'dart:async';

import 'package:dio/dio.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/auth/session_manager.dart';
import 'package:postit/data/http/api_error.dart';
import 'package:postit/data/repositories/me_repository.dart';
import 'package:postit/state/accounts.dart';
import 'package:postit/state/ai.dart';
import 'package:postit/state/brand_profile.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/setup.dart';
import 'package:postit/state/user_preferences.dart';
import 'package:postit/state/workspace.dart';

import '../helpers/ai_harness.dart';
import '../helpers/fake_accounts.dart';
import '../helpers/fake_brand_campaigns.dart';
import '../helpers/fake_users.dart';
import '../helpers/fake_workspaces.dart';
import '../helpers/scripted_adapter.dart';

class _PrefsRepo implements MeRepository {
  _PrefsRepo(this.prefs);

  PreferencesDto prefs;

  @override
  Future<PreferencesDto> getPreferences() async => prefs;

  @override
  Future<PreferencesDto> updatePreferences(UpdatePreferences body) async {
    prefs = PreferencesDto.fromJson({
      ...prefs.toJson(),
      if (body.timezone != null) 'timezone': body.timezone,
      if (body.deviceTimezone != null && prefs.timezone == null) 'timezone': body.deviceTimezone,
      if (body.setupCompleted == true) 'setup_completed_at': '2026-12-31T10:00:00Z',
      if (body.checklistDismissed != null) 'checklist_dismissed': body.checklistDismissed,
    });
    return prefs;
  }

  @override
  Future<PreferencesDto> updateCalendarWeek(Map<String, Object?> body) => throw UnimplementedError();

  @override
  Future<MeDto> get() => throw UnimplementedError();

  @override
  Future<void> delete(String displayName) => throw UnimplementedError();

  @override
  Future<PreferencesDto> putPreferences(String locale) => throw UnimplementedError();
}

class _Session extends Notifier<SessionState> {
  @override
  SessionState build() => const SessionState.signedIn();

  void set(SessionState next) => state = next;
}

final _sessionProvider = NotifierProvider<_Session, SessionState>(_Session.new);

class _Server extends Notifier<Uri> {
  @override
  Uri build() => Uri.parse('https://api.test');

  void set(Uri next) => state = next;
}

final _serverProvider = NotifierProvider<_Server, Uri>(_Server.new);

Map<String, Object?> _presetJson() => {
  'available': true,
  'base_url': 'https://ai.test/v1',
  'guide_url': 'https://ai.test/keys',
  'key': 'acme',
  'local': false,
  'name': 'Acme AI',
  'protocol': 'openai-compatible',
  'subscription_note': false,
};

ProviderContainer _flowContainer() {
  final c = ProviderContainer(
    retry: (retryCount, error) => null,
    overrides: [
      sessionStateProvider.overrideWith((ref) => ref.watch(_sessionProvider)),
      activeServerUrlProvider.overrideWith((ref) => ref.watch(_serverProvider)),
      workspacesProvider.overrideWith((ref) async => [ownWorkspace(), delegatedWorkspace('other')]),
    ],
  );
  addTearDown(c.dispose);
  return c;
}

Dio _dio(ScriptedAdapter adapter) => Dio(BaseOptions(baseUrl: 'https://api.test'))..httpClientAdapter = adapter;

ProviderContainer _dataContainer({
  required _PrefsRepo me,
  required CountedBrandProfileRepository brand,
  required FakeAccountsRepository accounts,
  required ScriptedAdapter presets,
  FakeAiRepository? ai,
}) {
  final c = ProviderContainer(
    retry: (retryCount, error) => null,
    overrides: [
      sessionStateProvider.overrideWithValue(const SessionState.signedIn()),
      activeServerUrlProvider.overrideWith((ref) => Uri.parse('https://api.test')),
      apiDioProvider.overrideWithValue(_dio(presets)),
      meRepositoryProvider.overrideWithValue(me),
      brandProfileRepositoryProvider.overrideWithValue(brand),
      accountsRepositoryProvider.overrideWithValue(accounts),
      aiRepositoryProvider.overrideWithValue(ai ?? FakeAiRepository()),
      workspacesProvider.overrideWith((ref) async => [ownWorkspace()]),
      deviceZoneProvider.overrideWith((ref) async => 'America/Chicago'),
    ],
  );
  addTearDown(c.dispose);
  final sub = c.listen(setupDataProvider, (_, _) {});
  addTearDown(sub.close);
  return c;
}

Future<void> _settle() => pumpEventQueue();

Map<SetupStepId, bool> _byId(List<SetupChecklistItem> items) => {for (final item in items) item.id: item.done};

void main() {
  test('deriveChecklistItems derives each item from data', () {
    final prefs = fakePreferences('en-US', timezone: null, setupPending: true, checklistDismissed: false);
    final emptyBrand = fakeBrandProfile();
    final brand = fakeBrandProfile(id: 'b1');
    final none = deriveChecklistItems(prefs: prefs, brand: emptyBrand, accountsCount: 0, providersCount: 0);
    expect(none.map((i) => i.id), [SetupStepId.language, SetupStepId.brand, SetupStepId.account, SetupStepId.ai]);
    expect(_byId(none), {
      SetupStepId.language: false,
      SetupStepId.brand: false,
      SetupStepId.account: false,
      SetupStepId.ai: false,
    });
    expect(
      {for (final item in none) item.id: item.route},
      {
        SetupStepId.language: '/profile/preferences',
        SetupStepId.brand: '/profile/brand',
        SetupStepId.account: '/profile/accounts/connect',
        SetupStepId.ai: '/profile/ai/new',
      },
    );

    final withBrand = deriveChecklistItems(prefs: prefs, brand: brand, accountsCount: 0, providersCount: 0);
    expect(_byId(withBrand)[SetupStepId.brand], isTrue);
    expect(_byId(withBrand)[SetupStepId.account], isFalse);

    final withAccounts = deriveChecklistItems(prefs: prefs, brand: emptyBrand, accountsCount: 2, providersCount: 0);
    expect(_byId(withAccounts)[SetupStepId.brand], isFalse);
    expect(_byId(withAccounts)[SetupStepId.account], isTrue);

    final withProvider = deriveChecklistItems(prefs: prefs, brand: emptyBrand, accountsCount: 0, providersCount: 1);
    expect(_byId(withProvider)[SetupStepId.ai], isTrue);
  });

  test('the language item ticks once a zone is saved or setup is finished', () {
    bool language(PreferencesDto prefs) => _byId(
      deriveChecklistItems(prefs: prefs, brand: fakeBrandProfile(), accountsCount: 0, providersCount: 0),
    )[SetupStepId.language]!;

    expect(language(fakePreferences('en-US', timezone: null, setupPending: true)), isFalse);
    expect(language(fakePreferences('en-US', timezone: 'UTC', setupPending: true)), isTrue);
    expect(language(fakePreferences('en-US', timezone: 'Europe/Paris', setupPending: true)), isTrue);
    expect(language(fakePreferences('en-US', timezone: null, setupCompletedAt: DateTime.utc(2026, 12, 1, 10))), isTrue);
  });

  test('no AI on the server drops the AI item', () {
    final items = deriveChecklistItems(
      prefs: fakePreferences('en-US', timezone: null, setupPending: true),
      brand: fakeBrandProfile(id: 'b1'),
      accountsCount: 1,
      providersCount: null,
    );
    expect(items.map((i) => i.id), [SetupStepId.language, SetupStepId.brand, SetupStepId.account]);
  });

  test('isSetupFlowPath accepts the setup and return flows and refuses other paths', () {
    for (final path in [
      '/setup',
      '/profile/ai/new',
      '/profile/accounts/connect',
      '/profile/accounts/connect/confirm',
      '/profile/accounts/connect/p1/credentials',
    ]) {
      expect(isSetupFlowPath(path), isTrue, reason: path);
    }
    for (final path in [
      '/home',
      '/profile/accounts',
      '/profile/accounts/a1',
      '/profile/accounts/connected',
      '/profile/ai',
    ]) {
      expect(isSetupFlowPath(path), isFalse, reason: path);
    }
  });

  test('SetupReturnPath.take answers once and clears', () {
    final c = _flowContainer();
    final path = c.read(setupReturnPathProvider);
    path.setForSetup();
    expect(path.take(), '/setup');
    expect(path.take(), isNull);
    path.setForSetup();
    path.clear();
    expect(path.take(), isNull);
  });

  test('the return path is empty after a sign-out, a server switch, and a workspace switch', () async {
    final c = _flowContainer();
    final sub = c.listen(setupReturnPathProvider, (_, _) {});
    addTearDown(sub.close);
    await c.read(workspacesProvider.future);

    c.read(setupReturnPathProvider).setForSetup();
    expect(c.read(setupReturnPathProvider).take(), '/setup');

    c.read(setupReturnPathProvider).setForSetup();
    c.read(_sessionProvider.notifier).set(const SessionState.signedOut());
    await _settle();
    expect(c.read(setupReturnPathProvider).take(), isNull);

    c.read(setupReturnPathProvider).setForSetup();
    c.read(_serverProvider.notifier).set(Uri.parse('https://other.test'));
    await _settle();
    expect(c.read(setupReturnPathProvider).take(), isNull);

    c.read(setupReturnPathProvider).setForSetup();
    c.read(activeWorkspaceOwnerIdProvider.notifier).switchTo('other');
    await _settle();
    expect(c.read(setupReturnPathProvider).take(), isNull);
  });

  test('setupSessionHandledProvider marks handled and resets on sign-out and server switch', () async {
    final c = _flowContainer();
    expect(c.read(setupSessionHandledProvider), isFalse);
    c.read(setupSessionHandledProvider.notifier).markHandled();
    expect(c.read(setupSessionHandledProvider), isTrue);

    c.read(_sessionProvider.notifier).set(const SessionState.signedOut());
    await _settle();
    expect(c.read(setupSessionHandledProvider), isFalse);

    c.read(setupSessionHandledProvider.notifier).markHandled();
    expect(c.read(setupSessionHandledProvider), isTrue);
    c.read(_serverProvider.notifier).set(Uri.parse('https://other.test'));
    await _settle();
    expect(c.read(setupSessionHandledProvider), isFalse);
  });

  test('setupDataProvider is loading while presets load', () async {
    final presets = Completer<ResponseBody>();
    final adapter = ScriptedAdapter((_) => presets.future);
    final c = _dataContainer(
      me: _PrefsRepo(fakePreferences('en-US', timezone: null, setupPending: true)),
      brand: CountedBrandProfileRepository(fakeBrandProfile()),
      accounts: FakeAccountsRepository([fakeAccount('a1')]),
      presets: adapter,
    );
    await _settle();
    expect(c.read(setupDataProvider), isA<AsyncLoading<SetupData>>());

    presets.complete(ScriptedAdapter.json(200, [_presetJson()]));
    await c.read(aiPresetsProvider.future);
    await _settle();
    final data = c.read(setupDataProvider).value;
    expect(data, isNotNull);
    expect(data!.items.map((i) => i.id), [
      SetupStepId.language,
      SetupStepId.brand,
      SetupStepId.account,
      SetupStepId.ai,
    ]);
  });

  test('setupDataProvider has three items on a presets 404 and on a presets 500', () async {
    for (final status in [404, 500]) {
      final adapter = ScriptedAdapter((_) async => ScriptedAdapter.json(status, <String, Object?>{}));
      final ai = FakeAiRepository();
      final c = _dataContainer(
        me: _PrefsRepo(fakePreferences('en-US', timezone: 'UTC')),
        brand: CountedBrandProfileRepository(fakeBrandProfile(id: 'b1')),
        accounts: FakeAccountsRepository([fakeAccount('a1')]),
        presets: adapter,
        ai: ai,
      );
      await c.read(aiPresetsProvider.future).then((_) {}, onError: (_) {});
      await _settle();
      final state = c.read(setupDataProvider);
      expect(state, isA<AsyncData<SetupData>>(), reason: '$status');
      expect(state.value!.items.map((i) => i.id), [
        SetupStepId.language,
        SetupStepId.brand,
        SetupStepId.account,
      ], reason: '$status');
      expect(ai.listProvidersCalls, isEmpty, reason: '$status');
    }
  });

  test('setupDataProvider has four items with a presets catalog', () async {
    final ai = FakeAiRepository(providers: [aiOwnerProvider()]);
    final c = _dataContainer(
      me: _PrefsRepo(fakePreferences('en-US', timezone: 'UTC')),
      brand: CountedBrandProfileRepository(fakeBrandProfile(id: 'b1')),
      accounts: FakeAccountsRepository([fakeAccount('a1')]),
      presets: ScriptedAdapter((_) async => ScriptedAdapter.json(200, [_presetJson()])),
      ai: ai,
    );
    await c.read(aiPresetsProvider.future);
    await _settle();
    final data = c.read(setupDataProvider).value;
    expect(data, isNotNull);
    expect(data!.items.map((i) => i.id), [
      SetupStepId.language,
      SetupStepId.brand,
      SetupStepId.account,
      SetupStepId.ai,
    ]);
    expect(_byId(data.items)[SetupStepId.ai], isTrue);
    expect(ai.listProvidersCalls, hasLength(1));
  });

  test('setupDataProvider leaves the account item undone when every account is disconnected', () async {
    for (final (accounts, expected) in [
      ([fakeAccount('a1', status: AccountStatusDto.disconnected)], false),
      ([fakeAccount('a1', status: AccountStatusDto.disconnected), fakeAccount('a2')], true),
    ]) {
      final c = _dataContainer(
        me: _PrefsRepo(fakePreferences('en-US', timezone: 'UTC')),
        brand: CountedBrandProfileRepository(fakeBrandProfile(id: 'b1')),
        accounts: FakeAccountsRepository(accounts),
        presets: ScriptedAdapter((_) async => ScriptedAdapter.json(404, <String, Object?>{})),
      );
      await c.read(aiPresetsProvider.future);
      await _settle();
      final data = c.read(setupDataProvider).value!;
      expect(_byId(data.items)[SetupStepId.account], expected);
    }
  });

  test('setupDataProvider is an error when the brand profile fails, also while presets load', () async {
    final presets = Completer<ResponseBody>();
    final c = _dataContainer(
      me: _PrefsRepo(fakePreferences('en-US', timezone: 'UTC')),
      brand: CountedBrandProfileRepository(fakeBrandProfile())..getError = const ApiError(500, 'internal'),
      accounts: FakeAccountsRepository([fakeAccount('a1')]),
      presets: ScriptedAdapter((_) => presets.future),
    );
    await c.read(brandProfileProvider.future).then((_) {}, onError: (_) {});
    await _settle();
    final state = c.read(setupDataProvider);
    expect(state, isA<AsyncError<SetupData>>());
    expect((state as AsyncError<SetupData>).error, isA<ApiError>().having((e) => e.code, 'code', 'internal'));
  });

  test('setupDataProvider waits on and reports an aiProviders error', () async {
    final ai = FakeAiRepository()..providersGate = Completer<void>();
    final c = _dataContainer(
      me: _PrefsRepo(fakePreferences('en-US', timezone: 'UTC')),
      brand: CountedBrandProfileRepository(fakeBrandProfile(id: 'b1')),
      accounts: FakeAccountsRepository([fakeAccount('a1')]),
      presets: ScriptedAdapter((_) async => ScriptedAdapter.json(200, [_presetJson()])),
      ai: ai,
    );
    await c.read(aiPresetsProvider.future);
    await _settle();
    expect(c.read(setupDataProvider), isA<AsyncLoading<SetupData>>());

    ai.listProvidersError = const ApiError(500, 'internal');
    ai.providersGate!.complete();
    await c.read(aiProvidersProvider.future).then((_) {}, onError: (_) {});
    await _settle();
    expect(c.read(setupDataProvider), isA<AsyncError<SetupData>>());
  });

  testWidgets('retrySetupData sends a new request for the failed source only', (tester) async {
    final brand = CountedBrandProfileRepository(fakeBrandProfile(id: 'b1'))..getError = const ApiError(500, 'internal');
    final accounts = FakeAccountsRepository([fakeAccount('a1')]);
    final adapter = ScriptedAdapter((_) async => ScriptedAdapter.json(404, <String, Object?>{}));
    final ai = FakeAiRepository();
    final c = ProviderContainer(
      retry: (retryCount, error) => null,
      overrides: [
        sessionStateProvider.overrideWithValue(const SessionState.signedIn()),
        activeServerUrlProvider.overrideWith((ref) => Uri.parse('https://api.test')),
        apiDioProvider.overrideWithValue(_dio(adapter)),
        meRepositoryProvider.overrideWithValue(_PrefsRepo(fakePreferences('en-US', timezone: 'UTC'))),
        brandProfileRepositoryProvider.overrideWithValue(brand),
        accountsRepositoryProvider.overrideWithValue(accounts),
        aiRepositoryProvider.overrideWithValue(ai),
        workspacesProvider.overrideWith((ref) async => [ownWorkspace()]),
        deviceZoneProvider.overrideWith((ref) async => 'America/Chicago'),
      ],
    );
    addTearDown(c.dispose);
    late WidgetRef captured;
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: MaterialApp(
          home: Consumer(
            builder: (context, ref, _) {
              captured = ref;
              ref.watch(setupDataProvider);
              return const SizedBox();
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(c.read(setupDataProvider), isA<AsyncError<SetupData>>());
    expect(brand.gets, 1);
    final accountLists = accounts.calls.where((c) => c == 'list').length;
    final presetRequests = adapter.requests.length;

    brand.getError = null;
    retrySetupData(captured);
    await tester.pumpAndSettle();

    expect(c.read(setupDataProvider), isA<AsyncData<SetupData>>());
    expect(brand.gets, 2);
    expect(accounts.calls.where((c) => c == 'list').length, accountLists);
    expect(adapter.requests.length, presetRequests);
    expect(ai.listProvidersCalls, isEmpty);
  });

  testWidgets('retrySetupData reloads brand and AI providers in one tap when both failed', (tester) async {
    final brand = CountedBrandProfileRepository(fakeBrandProfile(id: 'b1'))..getError = const ApiError(500, 'internal');
    final accounts = FakeAccountsRepository([fakeAccount('a1')]);
    final adapter = ScriptedAdapter((_) async => ScriptedAdapter.json(200, [_presetJson()]));
    final ai = FakeAiRepository()..listProvidersError = const ApiError(500, 'internal');
    final c = ProviderContainer(
      retry: (retryCount, error) => null,
      overrides: [
        sessionStateProvider.overrideWithValue(const SessionState.signedIn()),
        activeServerUrlProvider.overrideWith((ref) => Uri.parse('https://api.test')),
        apiDioProvider.overrideWithValue(_dio(adapter)),
        meRepositoryProvider.overrideWithValue(_PrefsRepo(fakePreferences('en-US', timezone: 'UTC'))),
        brandProfileRepositoryProvider.overrideWithValue(brand),
        accountsRepositoryProvider.overrideWithValue(accounts),
        aiRepositoryProvider.overrideWithValue(ai),
        workspacesProvider.overrideWith((ref) async => [ownWorkspace()]),
        deviceZoneProvider.overrideWith((ref) async => 'America/Chicago'),
      ],
    );
    addTearDown(c.dispose);
    late WidgetRef captured;
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: MaterialApp(
          home: Consumer(
            builder: (context, ref, _) {
              captured = ref;
              ref.watch(setupDataProvider);
              ref.watch(aiProvidersProvider);
              return const SizedBox();
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(c.read(setupDataProvider), isA<AsyncError<SetupData>>());
    expect(c.read(aiProvidersProvider), isA<AsyncError<List<AiProviderDto>>>());
    expect(brand.gets, 1);
    expect(ai.listProvidersCalls, hasLength(1));

    brand.getError = null;
    ai.listProvidersError = null;
    retrySetupData(captured);
    await tester.pumpAndSettle();

    expect(c.read(setupDataProvider), isA<AsyncData<SetupData>>());
    expect(c.read(aiProvidersProvider), isA<AsyncData<List<AiProviderDto>>>());
    expect(brand.gets, 2);
    expect(ai.listProvidersCalls, hasLength(2));
  });
}
