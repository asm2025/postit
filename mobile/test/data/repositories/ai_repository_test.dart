import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/http/api_error.dart';
import 'package:postit/data/http/etag.dart';
import 'package:postit/data/repositories/ai_repository.dart';

import '../../helpers/scripted_adapter.dart';

Map<String, Object?> _modelJson({
  String id = 'm1',
  String kind = 'text',
  String source = 'config',
  bool images = true,
}) => {'id': id, 'images': images, 'kind': kind, 'source': source};

Map<String, Object?> _ownerProviderJson({
  String id = 'p1',
  String name = 'My AI',
  String preset = 'acme',
  bool isDefault = true,
  String? defaultModel = 'm1',
  bool listsModels = true,
  List<Map<String, Object?>>? models,
  bool hasKey = true,
  List<String> headerNames = const [],
  String protocol = 'openai-compatible',
  String? baseUrl = 'https://ai.test/v1',
}) => {
  'view': 'owner',
  'id': id,
  'name': name,
  'preset': preset,
  'is_default': isDefault,
  'lists_models': listsModels,
  'models': models ?? [_modelJson()],
  'has_key': hasKey,
  'header_names': headerNames,
  'protocol': protocol,
  'base_url': baseUrl,
  'default_model': defaultModel,
};

Map<String, Object?> _delegateProviderJson({
  String id = 'p1',
  String name = 'My AI',
  String preset = 'acme',
  bool isDefault = false,
  String? defaultModel = 'm2',
  bool listsModels = true,
  List<Map<String, Object?>>? models,
}) => {
  'view': 'delegate',
  'id': id,
  'name': name,
  'preset': preset,
  'is_default': isDefault,
  'lists_models': listsModels,
  'models': models ?? [_modelJson(id: 'm2')],
  'default_model': defaultModel,
};

Map<String, Object?> _presetJson({String key = 'acme', String name = 'Acme AI'}) => {
  'available': true,
  'base_url': 'https://ai.test/v1',
  'guide_url': 'https://ai.test/keys',
  'key': key,
  'local': false,
  'name': name,
  'protocol': 'openai-compatible',
  'subscription_note': false,
};

Map<String, Object?> _generationJson() => {
  'draft': {
    'post': {'kind': 'post', 'text': 'Hello', 'disclose_ai_generated': true},
    'overrides': <String, Object?>{},
  },
  'generation_id': 'g1',
  'model': 'm1',
  'notes': <Object?>[],
  'provider_id': 'p1',
  'violations': <String, Object?>{},
};

Object? _decode(Object? data) => data is String ? jsonDecode(data) : data;

void main() {
  late ScriptedAdapter adapter;
  late AiRepository repo;

  void setUpWith(Future<ResponseBody> Function(RequestOptions) respond) {
    adapter = ScriptedAdapter(respond);
    final dio = Dio(BaseOptions(baseUrl: 'https://api.test'))..httpClientAdapter = adapter;
    repo = AiRepository(dio);
  }

  setUp(() => setUpWith((_) async => ScriptedAdapter.json(200, _ownerProviderJson())));

  test('listPresets returns null on 404 and the catalog on 200', () async {
    setUpWith((_) async => ScriptedAdapter.json(404, {'code': 'not_found'}));
    expect(await repo.listPresets(), isNull);

    setUpWith((_) async => ScriptedAdapter.json(200, [_presetJson()]));
    final presets = await repo.listPresets();
    expect(presets, isNotNull);
    expect(presets!.single.key, 'acme');
    expect(presets.single.name, 'Acme AI');
    expect(adapter.requests.single.method, 'GET');
    expect(adapter.requests.single.uri.path, '/api/v1/ai/presets');
  });

  test('listPresets rethrows errors other than 404', () async {
    setUpWith((_) async => ScriptedAdapter.json(500, {'code': 'internal'}));
    await expectLater(repo.listPresets(), throwsA(isA<ApiError>()));
  });

  test('createFromPreset omits a blank key and model, and sends real ones', () async {
    setUpWith((_) async => ScriptedAdapter.json(201, _ownerProviderJson()));
    await repo.createFromPreset(preset: 'acme', apiKey: '', defaultModel: '');
    var req = adapter.requests.last;
    expect(req.method, 'POST');
    expect(req.uri.path, '/api/v1/ai/providers');
    expect(_decode(req.data), {'preset': 'acme'});

    await repo.createFromPreset(preset: 'acme', apiKey: 'secret', defaultModel: 'm9');
    req = adapter.requests.last;
    expect(_decode(req.data), {'preset': 'acme', 'api_key': 'secret', 'default_model': 'm9'});
  });

  test('createFromOpencode wraps the entry in opencode', () async {
    setUpWith((_) async => ScriptedAdapter.json(201, _ownerProviderJson()));
    await repo.createFromOpencode({
      'npm': 'x',
      'models': {'m1': <String, Object?>{}},
    });
    final req = adapter.requests.single;
    expect(req.method, 'POST');
    expect(req.uri.path, '/api/v1/ai/providers');
    expect(_decode(req.data), {
      'opencode': {
        'npm': 'x',
        'models': {'m1': <String, Object?>{}},
      },
    });
  });

  test('updateProvider sends explicit null for clear, omits keep, and sends only base_url', () async {
    setUpWith((_) async => ScriptedAdapter.json(200, _ownerProviderJson()));

    await repo.updateProvider('p1', defaultModel: const PatchField<String>.clear());
    expect(_decode(adapter.requests.last.data), {'default_model': null});

    await repo.updateProvider('p1');
    expect(_decode(adapter.requests.last.data), <String, Object?>{});

    await repo.updateProvider('p1', baseUrl: 'https://new.test/v1');
    final req = adapter.requests.last;
    expect(req.method, 'PATCH');
    expect(req.uri.path, '/api/v1/ai/providers/p1');
    expect(_decode(req.data), {'base_url': 'https://new.test/v1'});

    await repo.updateProvider('p1', defaultModel: const PatchField<String>.set('m7'));
    expect(_decode(adapter.requests.last.data), {'default_model': 'm7'});
  });

  test('generate, testProvider, and listModels use the 130 second timeout', () async {
    setUpWith((_) async => ScriptedAdapter.json(200, _generationJson()));
    final generated = await repo.generate(
      const GenerateRequestDto(mode: AiModeDto.post, prompt: 'Hello', providerId: 'p1', model: 'm1', targets: ['a1']),
    );
    var req = adapter.requests.last;
    expect(req.method, 'POST');
    expect(req.uri.path, '/api/v1/ai/generate');
    expect(req.receiveTimeout, const Duration(seconds: 130));
    expect(generated.generationId, 'g1');
    final body = _decode(req.data) as Map<String, Object?>;
    expect(body['mode'], 'post');
    expect(body['provider_id'], 'p1');
    expect(body['targets'], ['a1']);

    setUpWith((_) async => ScriptedAdapter.json(200, {'ok': true, 'models_found': 2}));
    final tested = await repo.testProvider('p1');
    req = adapter.requests.last;
    expect(req.method, 'POST');
    expect(req.uri.path, '/api/v1/ai/providers/p1/test');
    expect(req.receiveTimeout, const Duration(seconds: 130));
    expect(tested.ok, isTrue);
    expect(tested.modelsFound, 2);

    setUpWith(
      (_) async => ScriptedAdapter.json(200, {
        'models': [_modelJson()],
      }),
    );
    final listed = await repo.listModels('p1');
    req = adapter.requests.last;
    expect(req.method, 'GET');
    expect(req.uri.path, '/api/v1/ai/providers/p1/models');
    expect(req.receiveTimeout, const Duration(seconds: 130));
    expect(listed.models.single.id, 'm1');
  });

  test('AiProviderView reads both owner and delegate providers', () {
    final owner = AiProviderDto.fromJson(_ownerProviderJson());
    expect(owner.id, 'p1');
    expect(owner.name, 'My AI');
    expect(owner.preset, 'acme');
    expect(owner.isDefault, isTrue);
    expect(owner.listsModels, isTrue);
    expect(owner.defaultModel, 'm1');
    expect(owner.models.single.id, 'm1');

    final delegate = AiProviderDto.fromJson(_delegateProviderJson());
    expect(delegate.id, 'p1');
    expect(delegate.name, 'My AI');
    expect(delegate.preset, 'acme');
    expect(delegate.isDefault, isFalse);
    expect(delegate.listsModels, isTrue);
    expect(delegate.defaultModel, 'm2');
    expect(delegate.models.single.id, 'm2');
  });
}
