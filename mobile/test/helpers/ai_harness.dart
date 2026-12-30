import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/http/api_error.dart';
import 'package:postit/data/http/etag.dart';
import 'package:postit/data/repositories/ai_repository.dart';
import 'package:postit/data/repositories/delegations_repository.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/ui/screens/ai_add_provider_screen.dart';
import 'package:postit/ui/screens/ai_history_screen.dart';
import 'package:postit/ui/screens/ai_provider_detail_screen.dart';
import 'package:postit/ui/screens/ai_providers_screen.dart';
import 'package:postit/ui/theme/app_theme.dart';

AiPresetDto aiPreset({
  String key = 'host-a',
  String name = 'Alpha AI',
  bool local = false,
  bool available = true,
  bool subscriptionNote = false,
  String baseUrl = 'https://ai.test/v1',
  String guideUrl = 'https://example.test/keys',
  String protocol = 'openai-compatible',
}) => AiPresetDto.fromJson({
  'available': available,
  'base_url': baseUrl,
  'guide_url': guideUrl,
  'key': key,
  'local': local,
  'name': name,
  'protocol': protocol,
  'subscription_note': subscriptionNote,
});

AiModelDto aiModel({
  String id = 'writer-1',
  bool images = true,
  String kind = 'text',
  String source = 'config',
  String? name,
}) => AiModelDto.fromJson({'id': id, 'images': images, 'kind': kind, 'source': source, 'name': ?name});

AiOwnerProviderDto aiOwnerProvider({
  String id = 'p1',
  String name = 'My AI',
  String preset = 'host-a',
  bool isDefault = true,
  String? defaultModel = 'writer-1',
  bool listsModels = true,
  List<AiModelDto>? models,
  bool hasKey = true,
  List<String> headerNames = const ['X-Org'],
  String protocol = 'openai-compatible',
  String? baseUrl = 'https://ai.test/v1',
}) => AiOwnerProviderDto.fromJson({
  'view': 'owner',
  'id': id,
  'name': name,
  'preset': preset,
  'is_default': isDefault,
  'lists_models': listsModels,
  'models': [
    for (final m in models ?? [aiModel()]) m.toJson(),
  ],
  'has_key': hasKey,
  'header_names': headerNames,
  'protocol': protocol,
  'base_url': ?baseUrl,
  'default_model': ?defaultModel,
});

AiDelegateProviderDto aiDelegateProvider({
  String id = 'p1',
  String name = 'Owner AI',
  String preset = 'host-a',
  bool isDefault = true,
  String? defaultModel = 'writer-1',
  bool listsModels = true,
  List<AiModelDto>? models,
}) => AiDelegateProviderDto.fromJson({
  'view': 'delegate',
  'id': id,
  'name': name,
  'preset': preset,
  'is_default': isDefault,
  'lists_models': listsModels,
  'models': [
    for (final m in models ?? [aiModel(), aiModel(id: 'writer-2')]) m.toJson(),
  ],
  'default_model': defaultModel,
});

AiTestResultDto aiTestResult({bool ok = true, int? modelsFound, String? reason, String? providerMessage}) =>
    AiTestResultDto.fromJson({
      'ok': ok,
      'models_found': ?modelsFound,
      'reason': ?reason,
      'provider_message': ?providerMessage,
    });

AiModelListDto aiModelList({List<AiModelDto> models = const [], String? remoteError, String? remoteMessage}) =>
    AiModelListDto.fromJson({
      'models': [for (final m in models) m.toJson()],
      'remote_error': ?remoteError,
      'remote_message': ?remoteMessage,
    });

AiGenerationDto aiGeneration({
  String id = 'g1',
  DateTime? createdAt,
  String? actor = 'u1',
  String mode = 'post',
  String outcome = 'ok',
  String model = 'writer-1',
  String? providerId = 'p1',
  String? providerName = 'My AI',
  String? prompt,
  String? postId,
  int? inputTokens,
  int? outputTokens,
}) => AiGenerationDto.fromJson({
  'id': id,
  'created_at': (createdAt ?? DateTime.utc(2026, 12, 30, 10)).toIso8601String(),
  'actor': actor,
  'mode': mode,
  'outcome': outcome,
  'model': model,
  'provider_id': providerId,
  'provider_name': providerName,
  'prompt': ?prompt,
  'post_id': ?postId,
  'input_tokens': ?inputTokens,
  'output_tokens': ?outputTokens,
});

GenerationDto aiGenerationResult({
  String generationId = 'g1',
  String text = 'Hello from AI',
  String model = 'writer-1',
  String providerId = 'p1',
  String? link,
  List<String> tags = const [],
  Map<String, Map<String, Object?>> overrides = const {},
  Map<String, List<Map<String, Object?>>> violations = const {},
  List<Map<String, String>> notes = const [],
  int? inputTokens,
  int? outputTokens,
}) => GenerationDto.fromJson({
  'generation_id': generationId,
  'model': model,
  'provider_id': providerId,
  'notes': notes,
  'violations': violations,
  if (inputTokens != null && outputTokens != null)
    'usage': {'input_tokens': inputTokens, 'output_tokens': outputTokens},
  'draft': {
    'post': {'kind': 'post', 'text': text, 'tags': tags, 'link': ?link, 'disclose_ai_generated': true},
    'overrides': overrides,
  },
});

ApiError validationError({String? field, List<Map<String, Object?>> violations = const []}) =>
    ApiError.from(422, {'code': 'validation_failed', 'status': 422, 'field': ?field, 'violations': violations});

Map<String, Object?> agentRule(String path, String en) => {
  'code': 'agent_rule',
  'path': path,
  'params': {
    'message': {'key': 'ai.test_rule', 'en': en},
  },
};

class UpdateCall {
  const UpdateCall(
    this.id, {
    this.name,
    this.apiKey,
    this.baseUrl,
    this.makeDefault,
    this.defaultModel = const PatchField<String>.keep(),
  });

  final String id;
  final String? name;
  final String? apiKey;
  final String? baseUrl;
  final bool? makeDefault;
  final PatchField<String> defaultModel;

  Map<String, Object?> body() {
    final body = <String, Object?>{
      'name': ?name,
      'api_key': ?apiKey,
      'base_url': ?baseUrl,
      'make_default': ?makeDefault,
    };
    writePatchField(body, 'default_model', defaultModel);
    return body;
  }
}

class FakeAiRepository implements AiRepository {
  FakeAiRepository({
    List<AiProviderDto>? providers,
    this.presets,
    List<AiGenerationDto>? generations,
    AiTestResultDto? testResult,
    AiModelListDto? modelsResult,
    this.generationResult,
  }) : providers = providers ?? <AiProviderDto>[],
       generations = generations ?? <AiGenerationDto>[],
       testResult = testResult ?? aiTestResult(ok: true, modelsFound: 3),
       modelsResult = modelsResult ?? aiModelList(models: [aiModel()]) {
    for (final provider in this.providers) {
      providerById[provider.id] = provider;
    }
  }

  List<AiProviderDto> providers;
  final Map<String, AiProviderDto> providerById = {};
  final List<AiPresetDto>? presets;
  List<AiGenerationDto> generations;
  AiTestResultDto testResult;
  AiModelListDto modelsResult;
  GenerationDto? generationResult;

  Object? listPresetsError;
  Object? listProvidersError;
  Object? getError;
  Object? createError;
  Object? updateError;
  Object? deleteError;
  Object? testError;
  Object? modelsError;
  Object? generationsError;
  Object? generateError;

  Completer<void>? createGate;
  Completer<void>? providersGate;
  Completer<void>? updateGate;
  Completer<void>? testGate;
  Completer<void>? modelsGate;
  Completer<void>? generateGate;
  Completer<void>? generationsPage2Gate;
  AiProviderDto? getProviderOverride;

  final List<String> listProvidersCalls = [];
  final List<String> getCalls = [];
  final List<({String preset, String? apiKey, String? defaultModel})> createPresetCalls = [];
  final List<Map<String, Object?>> createOpencodeCalls = [];
  final List<UpdateCall> updateCalls = [];
  final List<String> deleteCalls = [];
  final List<String> testCalls = [];
  final List<String> modelsCalls = [];
  final List<({int page, int pageSize})> generationCalls = [];
  final List<GenerateRequestDto> generateCalls = [];

  int _nextId = 1;

  @override
  Future<List<AiPresetDto>?> listPresets() async {
    final error = listPresetsError;
    if (error != null) throw error;
    return presets;
  }

  @override
  Future<List<AiProviderDto>> listProviders() async {
    listProvidersCalls.add('list');
    await providersGate?.future;
    final error = listProvidersError;
    if (error != null) throw error;
    return providers;
  }

  @override
  Future<AiProviderDto> getProvider(String id) async {
    getCalls.add(id);
    final error = getError;
    if (error != null) throw error;
    final provider = getProviderOverride ?? providerById[id];
    if (provider == null) throw const ApiError(404, 'not_found');
    return provider;
  }

  @override
  Future<AiProviderDto> createFromPreset({required String preset, String? apiKey, String? defaultModel}) async {
    createPresetCalls.add((preset: preset, apiKey: apiKey, defaultModel: defaultModel));
    await createGate?.future;
    final error = createError;
    if (error != null) throw error;
    final id = 'new-${_nextId++}';
    final created = aiOwnerProvider(
      id: id,
      name: 'New provider',
      preset: preset,
      isDefault: providers.isEmpty,
      defaultModel: defaultModel,
      listsModels: false,
      models: const [],
      hasKey: apiKey != null,
      headerNames: const [],
      baseUrl: 'https://ai.test/v1',
    );
    providers = [...providers, created];
    providerById[id] = created;
    return created;
  }

  @override
  Future<AiProviderDto> createFromOpencode(Map<String, Object?> opencode) async {
    createOpencodeCalls.add(opencode);
    await createGate?.future;
    final error = createError;
    if (error != null) throw error;
    final id = 'new-${_nextId++}';
    final created = aiOwnerProvider(
      id: id,
      name: 'Custom provider',
      preset: 'custom',
      isDefault: providers.isEmpty,
      defaultModel: null,
      listsModels: false,
      models: const [],
      hasKey: true,
      headerNames: const [],
      baseUrl: null,
    );
    providers = [...providers, created];
    providerById[id] = created;
    return created;
  }

  @override
  Future<AiProviderDto> updateProvider(
    String id, {
    String? name,
    String? apiKey,
    String? baseUrl,
    bool? makeDefault,
    PatchField<String> defaultModel = const PatchField<String>.keep(),
  }) async {
    final call = UpdateCall(
      id,
      name: name,
      apiKey: apiKey,
      baseUrl: baseUrl,
      makeDefault: makeDefault,
      defaultModel: defaultModel,
    );
    updateCalls.add(call);
    await updateGate?.future;
    final error = updateError;
    if (error != null) throw error;
    final current = providerById[id];
    if (current is! AiOwnerProviderDto) throw const ApiError(404, 'not_found');
    final updated = AiOwnerProviderDto(
      id: current.id,
      name: name ?? current.name,
      preset: current.preset,
      isDefault: makeDefault == true ? true : current.isDefault,
      defaultModel: switch (defaultModel) {
        PatchFieldKeep() => current.defaultModel,
        PatchFieldClear() => null,
        PatchFieldSet(:final value) => value,
      },
      listsModels: current.listsModels,
      models: current.models,
      hasKey: apiKey != null ? true : current.hasKey,
      headerNames: current.headerNames,
      protocol: current.protocol,
      baseUrl: baseUrl ?? current.baseUrl,
    );
    providerById[id] = updated;
    providers = [
      for (final p in providers)
        if (p.id == id) updated else p,
    ];
    return updated;
  }

  @override
  Future<void> deleteProvider(String id) async {
    deleteCalls.add(id);
    final error = deleteError;
    if (error != null) throw error;
    providerById.remove(id);
    providers = [
      for (final p in providers)
        if (p.id != id) p,
    ];
  }

  @override
  Future<AiTestResultDto> testProvider(String id) async {
    testCalls.add(id);
    final result = testResult;
    await testGate?.future;
    final error = testError;
    if (error != null) throw error;
    return result;
  }

  @override
  Future<AiModelListDto> listModels(String id) async {
    modelsCalls.add(id);
    await modelsGate?.future;
    final error = modelsError;
    if (error != null) throw error;
    return modelsResult;
  }

  @override
  Future<PageAiGenerationDto> listGenerations({int page = 1, int pageSize = 20}) async {
    generationCalls.add((page: page, pageSize: pageSize));
    final start = (page - 1) * pageSize;
    final slice = generations.skip(start).take(pageSize).toList();
    if (page == 2) await generationsPage2Gate?.future;
    final error = generationsError;
    if (error != null) throw error;
    return PageAiGenerationDto.fromJson({
      'data': [for (final g in slice) g.toJson()],
      'page': page,
      'page_size': pageSize,
      'total': generations.length,
    });
  }

  @override
  Future<GenerationDto> generate(GenerateRequestDto request) async {
    generateCalls.add(request);
    await generateGate?.future;
    final error = generateError;
    if (error != null) throw error;
    return generationResult ?? aiGenerationResult();
  }
}

class FakeDelegationsRepository implements DelegationsRepository {
  FakeDelegationsRepository({this.grantedList = const []});

  final List<DelegationDto> grantedList;

  PageDelegationDto _page(List<DelegationDto> items, int page, int pageSize) {
    final start = (page - 1) * pageSize;
    return PageDelegationDto.fromJson({
      'data': [for (final d in items.skip(start).take(pageSize)) d.toJson()],
      'page': page,
      'page_size': pageSize,
      'total': items.length,
    });
  }

  @override
  Future<PageDelegationDto> granted({int page = 1, int pageSize = 20}) async => _page(grantedList, page, pageSize);

  @override
  Future<PageDelegationDto> received({int page = 1, int pageSize = 20}) async => _page(const [], page, pageSize);

  @override
  Future<LookupUserDto?> lookup(String email) => throw UnimplementedError();

  @override
  Future<DelegationDto> grant({
    required String delegateId,
    required LevelDto level,
    List<String>? accountIds,
    DateTime? expiresAt,
  }) => throw UnimplementedError();

  @override
  Future<DelegationDto> change(
    String id, {
    LevelDto? level,
    AccountLimitPatch accounts = const AccountLimitPatch.keep(),
    ExpiryPatch expiresAt = const ExpiryPatch.keep(),
  }) => throw UnimplementedError();

  @override
  Future<void> revoke(String id) => throw UnimplementedError();

  @override
  Future<void> leave(String id) => throw UnimplementedError();
}

DelegationDto aiDelegation({String id = 'd1', String delegateId = 'd1', String delegateName = 'Dee Delegate'}) =>
    DelegationDto.fromJson({
      'id': id,
      'owner': {'id': 'u1', 'display_name': 'Ada', 'status': 'active'},
      'delegate': {'id': delegateId, 'display_name': delegateName, 'status': 'active'},
      'level': 'edit',
      'all_accounts': true,
      'account_ids': <String>[],
      'created_at': '2026-12-01T10:00:00Z',
      'updated_at': '2026-12-01T10:00:00Z',
    });

List<RouteBase> aiRoutes({AiTestResultDto? initialTest}) => [
  GoRoute(
    path: '/profile/ai',
    builder: (_, _) => const AiProvidersScreen(),
    routes: [
      GoRoute(path: 'new', builder: (_, _) => const AiAddProviderScreen()),
      GoRoute(path: 'history', builder: (_, _) => const AiHistoryScreen()),
      GoRoute(
        path: ':id',
        builder: (_, state) => AiProviderDetailScreen(
          id: state.pathParameters['id']!,
          initialTest: state.extra is AiTestResultDto ? state.extra as AiTestResultDto : initialTest,
        ),
      ),
    ],
  ),
  GoRoute(
    path: '/compose/:postId',
    builder: (_, state) => Scaffold(body: Text('composer ${state.pathParameters['postId']}')),
  ),
];

Future<ProviderContainer> pumpRouted(
  WidgetTester tester, {
  required String initialLocation,
  required List<Override> overrides,
  List<RouteBase>? routes,
  TextDirection direction = TextDirection.ltr,
  Size size = const Size(400, 2000),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final container = ProviderContainer(retry: (retryCount, error) => null, overrides: overrides);
  addTearDown(container.dispose);
  final router = GoRouter(initialLocation: initialLocation, routes: routes ?? aiRoutes());
  addTearDown(router.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp.router(
        locale: const Locale('en'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        theme: buildTheme(Brightness.light),
        routerConfig: router,
        builder: (context, child) => Directionality(textDirection: direction, child: child ?? const SizedBox()),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return container;
}

String currentPath(WidgetTester tester) => GoRouter.of(tester.element(find.byType(Scaffold).first)).state.uri.path;
