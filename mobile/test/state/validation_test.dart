import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/repositories/posts_repository.dart';
import 'package:postit/state/composer.dart';
import 'package:postit/state/composer_state.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/validation.dart';

import '../helpers/scripted_adapter.dart';

class _Scheduled {
  _Scheduled(this.wait, this.callback);
  final Duration wait;
  final void Function() callback;
  bool cancelled = false;
}

class _ManualScheduler {
  final scheduled = <_Scheduled>[];
  ScheduleCancel schedule(Duration wait, void Function() callback) {
    final entry = _Scheduled(wait, callback);
    scheduled.add(entry);
    return () => entry.cancelled = true;
  }

  void runLast() => scheduled.last.callback();
}

LoadedPost _loadedPost({String id = 'p1'}) => LoadedPost(
  PostDto.fromJson({
    'id': id,
    'kind': 'post',
    'text': 'Saved',
    'tags': <String>[],
    'media': <Object?>[],
    'targets': <String>[],
    'overrides': <Object?>[],
    'disclose_ai_generated': false,
    'has_live_history': false,
    'status': 'draft',
    'version': 1,
    'created_at': '2026-12-01T10:00:00Z',
    'updated_at': '2026-12-01T10:00:00Z',
    'last_published': <Object?>[],
  }),
  const {},
);

ResponseBody _validation({bool valid = true, List<Object?> violations = const [], List<Object?> targets = const []}) =>
    ScriptedAdapter.json(200, {'valid': valid, 'violations': violations, 'targets': targets});

Future<void> _settle() async {
  for (var i = 0; i < 12; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

({
  ProviderContainer container,
  ComposerSessionController composer,
  ValidationController validation,
  _ManualScheduler scheduler,
})
_setup(Future<ResponseBody> Function(RequestOptions options) respond, {DateTime Function()? clock}) {
  final adapter = ScriptedAdapter(respond);
  final dio = Dio(BaseOptions(baseUrl: 'https://api.test'))..httpClientAdapter = adapter;
  final scheduler = _ManualScheduler();
  final container = ProviderContainer(
    retry: (retryCount, error) => null,
    overrides: [
      apiDioProvider.overrideWithValue(dio),
      validationSchedulerProvider.overrideWithValue(scheduler.schedule),
      if (clock != null) clockProvider.overrideWithValue(clock),
    ],
  );
  addTearDown(container.dispose);
  final token = Object();
  final composerSub = container.listen(composerSessionProvider(token), (_, _) {});
  addTearDown(composerSub.close);
  final composer = container.read(composerSessionProvider(token).notifier);
  final validationSub = container.listen(validationProvider(token), (_, _) {});
  addTearDown(validationSub.close);
  final validation = container.read(validationProvider(token).notifier);
  return (container: container, composer: composer, validation: validation, scheduler: scheduler);
}

void main() {
  test('sends the draft body to /posts/validate and an empty body to a saved clean post', () async {
    final requests = <RequestOptions>[];
    final (container: _, :composer, :validation, scheduler: _) = _setup((o) async {
      requests.add(o);
      return _validation();
    });
    composer.dispatch(const SetBase({'text': 'hi'}));
    composer.dispatch(const SetTargets(['a1']));
    composer.dispatch(const SetOverride('a1', TargetOverride(patch: {'text': 'own'}, options: {'board': 'b'})));

    final draft = await validation.check();
    expect(draft?.valid, isTrue);
    final draftRequest = requests.single;
    expect(draftRequest.method, 'POST');
    expect(draftRequest.uri.path, '/api/v1/posts/validate');
    final draftBody = draftRequest.data is String ? jsonDecode(draftRequest.data as String) : draftRequest.data;
    expect(draftBody, {
      'kind': 'post',
      'text': 'hi',
      'link': null,
      'tags': <Object?>[],
      'media': <Object?>[],
      'disclose_ai_generated': false,
      'campaign_id': null,
      'targets': ['a1'],
      'overrides': {
        'a1': {
          'patch': {'text': 'own'},
          'options': {'board': 'b'},
        },
      },
    });

    // A saved, clean post validates itself by its id.
    composer.dispatch(LoadPost(_loadedPost(), '"v1-x"'));
    await validation.check();
    final savedRequest = requests.last;
    expect(savedRequest.uri.path, '/api/v1/posts/p1/validate');
    final savedBody = savedRequest.data is String ? jsonDecode(savedRequest.data as String) : savedRequest.data;
    expect(savedBody, <String, Object?>{});
  });

  test('rechecks changes 800 ms after the last edit, only after the first manual check', () async {
    var calls = 0;
    final (container: _, :composer, :validation, :scheduler) = _setup((o) async {
      calls++;
      return _validation(valid: calls == 1);
    });
    composer.dispatch(const SetBase({'text': 'a'}));
    composer.dispatch(const SetBase({'text': 'ab'}));
    expect(scheduler.scheduled, isEmpty);

    await validation.check();
    expect(scheduler.scheduled, isEmpty);
    expect(validation.state.result!.valid, isTrue);

    composer.dispatch(const SetBase({'text': 'abc'}));
    expect(scheduler.scheduled, hasLength(1));
    expect(scheduler.scheduled.single.wait, const Duration(milliseconds: 800));

    composer.dispatch(const SetBase({'text': 'abcd'}));
    expect(scheduler.scheduled.first.cancelled, isTrue);
    expect(scheduler.scheduled, hasLength(2));
    expect(scheduler.scheduled.last.wait, const Duration(milliseconds: 800));

    scheduler.runLast();
    await _settle();
    expect(calls, 2);
    expect(validation.state.result!.valid, isFalse);
  });

  test('drops an answer for an older state when a newer check already answered', () async {
    final pending = <Completer<ResponseBody>>[];
    final (container: _, :composer, :validation, :scheduler) = _setup((o) {
      final completer = Completer<ResponseBody>();
      pending.add(completer);
      return completer.future;
    });
    composer.dispatch(const SetBase({'text': 'a'}));
    final first = validation.check();
    await _settle();
    expect(pending, hasLength(1));

    composer.dispatch(const SetBase({'text': 'ab'}));
    scheduler.runLast();
    await _settle();
    expect(pending, hasLength(2));

    pending[1].complete(_validation(valid: true));
    await _settle();
    expect(validation.state.result?.valid, isTrue);

    pending[0].complete(_validation(valid: false));
    await first;
    await _settle();
    expect(validation.state.result?.valid, isTrue);
  });

  test('429 keeps the last result, counts down, and suppresses auto-checks until Retry-After', () async {
    var now = DateTime.utc(2026, 12, 29, 12);
    var calls = 0;
    final (container: _, :composer, :validation, :scheduler) = _setup((o) async {
      calls++;
      if (calls == 1) return _validation(valid: true);
      if (calls == 2) {
        return ResponseBody.fromString(
          jsonEncode({'code': 'rate_limited', 'status': 429}),
          429,
          headers: {
            Headers.contentTypeHeader: ['application/json'],
            'retry-after': ['7'],
          },
        );
      }
      return _validation(valid: false);
    }, clock: () => now);

    composer.dispatch(const SetBase({'text': 'a'}));
    await validation.check();
    expect(validation.state.result!.valid, isTrue);

    composer.dispatch(const SetBase({'text': 'ab'}));
    scheduler.runLast();
    await _settle();
    expect(calls, 2);
    expect(validation.state.result!.valid, isTrue, reason: 'the last result stays');
    expect(validation.state.pausedSeconds, 7);
    expect(validation.state.error, isNull);

    // Any edit during the pause waits out the pause instead of checking.
    expect(scheduler.scheduled.last.wait, const Duration(seconds: 7));
    composer.dispatch(const SetBase({'text': 'abc'}));
    expect(scheduler.scheduled.last.wait, const Duration(seconds: 7));
    expect(calls, 2);
    await _settle();
    expect(calls, 2, reason: 'no automatic check while paused');

    now = now.add(const Duration(seconds: 7));
    scheduler.runLast();
    await _settle();
    expect(calls, 3);
    expect(validation.state.pausedSeconds, 0);
    expect(validation.state.result!.valid, isFalse);
  });
}
