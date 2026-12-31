import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/http/api_error.dart';
import 'package:postit/state/email_preview.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/validation.dart';
import 'package:postit/state/workspace.dart';

import '../helpers/scripted_adapter.dart';

class _Job {
  _Job(this.wait, this.callback);
  final Duration wait;
  final void Function() callback;
  bool canceled = false;
}

class _Scheduler {
  final jobs = <_Job>[];

  ScheduleCancel schedule(Duration wait, void Function() callback) {
    final job = _Job(wait, callback);
    jobs.add(job);
    return () {
      job.canceled = true;
      jobs.remove(job);
    };
  }

  void runLast() {
    final job = jobs.removeLast();
    expect(job.canceled, isFalse);
    job.callback();
  }
}

EmailDocument _doc(String subject) => EmailDocument.fromJson({
  'subject': subject,
  'language': 'en-US',
  'blocks': [
    {'type': 'text', 'text': subject},
  ],
});

ResponseBody _preview(String subject, {List<Object?> violations = const []}) => ScriptedAdapter.json(200, {
  'subject': subject,
  'html': '<p>$subject</p>',
  'text': 'Text of $subject',
  'violations': violations,
});

ResponseBody _failure(int status, Map<String, Object?> body) => ScriptedAdapter.json(status, body);

Future<void> _settle() async {
  for (var i = 0; i < 16; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

String? _subjectOf(RequestOptions o) {
  final data = o.data is String ? jsonDecode(o.data as String) : o.data;
  return ((data as Map)['email'] as Map)['subject'] as String?;
}

({
  ProviderContainer container,
  EmailPreviewController controller,
  ({Object token, String accountId}) key,
  _Scheduler scheduler,
  ScriptedAdapter adapter,
})
_setup(Future<ResponseBody> Function(RequestOptions options) respond, {DateTime Function()? clock}) {
  final adapter = ScriptedAdapter(respond);
  final dio = Dio(BaseOptions(baseUrl: 'https://api.test'))..httpClientAdapter = adapter;
  final scheduler = _Scheduler();
  final container = ProviderContainer(
    retry: (retryCount, error) => null,
    overrides: [
      apiDioProvider.overrideWithValue(dio),
      emailPreviewSchedulerProvider.overrideWithValue(scheduler.schedule),
      workspacesProvider.overrideWith((ref) async => <WorkspaceDto>[]),
      if (clock != null) clockProvider.overrideWithValue(clock),
    ],
  );
  addTearDown(container.dispose);
  final key = (token: Object(), accountId: 'a3');
  final sub = container.listen(emailPreviewProvider(key), (_, _) {});
  addTearDown(sub.close);
  final controller = container.read(emailPreviewProvider(key).notifier);
  return (container: container, controller: controller, key: key, scheduler: scheduler, adapter: adapter);
}

void main() {
  test('previews 600 ms after the last change and debounces edits', () async {
    final (:container, :controller, :key, :scheduler, :adapter) = _setup((o) async => _preview(_subjectOf(o)!));

    controller.schedulePreview(_doc('A'), const {});
    expect(scheduler.jobs, hasLength(1));
    expect(scheduler.jobs.single.wait, const Duration(milliseconds: 600));

    controller.schedulePreview(_doc('AB'), const {});
    controller.schedulePreview(_doc('ABC'), const {});
    expect(scheduler.jobs, hasLength(1));
    expect(scheduler.jobs.single.wait, const Duration(milliseconds: 600));
    expect(adapter.requests, isEmpty);

    scheduler.runLast();
    await _settle();
    expect(adapter.requests, hasLength(1));
    expect(_subjectOf(adapter.requests.single), 'ABC');
    expect(container.read(emailPreviewProvider(key)).preview!.subject, 'ABC');
  });

  test('refreshNow sends at once', () async {
    final (:container, :controller, :key, :scheduler, :adapter) = _setup((o) async => _preview(_subjectOf(o)!));
    controller.refreshNow(_doc('Now'), const {});
    await _settle();
    expect(scheduler.jobs, isEmpty);
    expect(adapter.requests, hasLength(1));
    expect(container.read(emailPreviewProvider(key)).preview!.subject, 'Now');
  });

  test('drops an out-of-order answer for an older document', () async {
    final pending = <Completer<ResponseBody>>[];
    final (:container, :controller, :key, :scheduler, :adapter) = _setup((o) {
      final completer = Completer<ResponseBody>();
      pending.add(completer);
      return completer.future;
    });

    controller.refreshNow(_doc('First'), const {});
    await _settle();
    expect(pending, hasLength(1));

    controller.schedulePreview(_doc('Second'), const {});
    scheduler.runLast();
    await _settle();
    expect(pending, hasLength(2));

    pending[1].complete(_preview('Second'));
    await _settle();
    expect(container.read(emailPreviewProvider(key)).preview!.subject, 'Second');

    pending[0].complete(_preview('First'));
    await _settle();
    expect(container.read(emailPreviewProvider(key)).preview!.subject, 'Second');
    expect(adapter.requests, hasLength(2));
  });

  test('429 rate_limited keeps the previous preview and pauses for Retry-After', () async {
    var now = DateTime.utc(2026, 12, 31, 12);
    var calls = 0;
    final (:container, :controller, :key, :scheduler, :adapter) = _setup((o) async {
      calls++;
      if (calls == 2) {
        return ResponseBody.fromString(
          jsonEncode({'code': 'rate_limited', 'status': 429}),
          429,
          headers: {
            Headers.contentTypeHeader: ['application/json'],
            'retry-after': ['30'],
          },
        );
      }
      return _preview(_subjectOf(o)!);
    }, clock: () => now);

    controller.refreshNow(_doc('A'), const {});
    await _settle();
    var state = container.read(emailPreviewProvider(key));
    expect(state.preview!.subject, 'A');
    expect(state.pausedSeconds, 0);

    controller.schedulePreview(_doc('B'), const {});
    scheduler.runLast();
    await _settle();
    state = container.read(emailPreviewProvider(key));
    expect(state.preview!.subject, 'A', reason: 'the last preview stays');
    expect(state.pausedSeconds, 30);
    expect(state.error, isNull);
    expect(state.loading, isFalse);
    expect(adapter.requests, hasLength(2));

    // The pause timer is the only scheduled job, for the remaining Retry-After.
    expect(scheduler.jobs, hasLength(1));
    expect(scheduler.jobs.single.wait, const Duration(seconds: 30));

    // Edits during the pause send nothing.
    controller.schedulePreview(_doc('C'), const {});
    expect(scheduler.jobs, hasLength(1));
    expect(adapter.requests, hasLength(2));

    now = now.add(const Duration(seconds: 30));
    scheduler.runLast();
    await _settle();
    state = container.read(emailPreviewProvider(key));
    expect(state.preview!.subject, 'C');
    expect(state.pausedSeconds, 0);
    expect(adapter.requests, hasLength(3));
    expect(_subjectOf(adapter.requests.last), 'C');
  });

  test('the pause ends with one request for the latest document', () async {
    var now = DateTime.utc(2026, 12, 31, 12);
    var calls = 0;
    final (:container, :controller, :key, :scheduler, :adapter) = _setup((o) async {
      calls++;
      if (calls == 2) {
        return ResponseBody.fromString(
          jsonEncode({'code': 'rate_limited', 'status': 429}),
          429,
          headers: {
            Headers.contentTypeHeader: ['application/json'],
            'retry-after': ['10'],
          },
        );
      }
      return _preview(_subjectOf(o)!);
    }, clock: () => now);

    controller.refreshNow(_doc('A'), const {});
    await _settle();
    controller.schedulePreview(_doc('B'), const {});
    scheduler.runLast();
    await _settle();
    expect(adapter.requests, hasLength(2));
    expect(container.read(emailPreviewProvider(key)).pausedSeconds, 10);

    controller.schedulePreview(_doc('C'), const {});
    controller.schedulePreview(_doc('D'), const {});
    controller.schedulePreview(_doc('E'), const {});
    expect(adapter.requests, hasLength(2));

    now = now.add(const Duration(seconds: 10));
    scheduler.runLast();
    await _settle();
    expect(adapter.requests, hasLength(3));
    expect(_subjectOf(adapter.requests.last), 'E');
    expect(container.read(emailPreviewProvider(key)).preview!.subject, 'E');
  });

  test('the pause sends no request when the document is back to the one already shown', () async {
    var now = DateTime.utc(2026, 12, 31, 12);
    var calls = 0;
    final (:container, :controller, :key, :scheduler, :adapter) = _setup((o) async {
      calls++;
      if (calls == 2) {
        return ResponseBody.fromString(
          jsonEncode({'code': 'rate_limited', 'status': 429}),
          429,
          headers: {
            Headers.contentTypeHeader: ['application/json'],
            'retry-after': ['10'],
          },
        );
      }
      return _preview(_subjectOf(o)!);
    }, clock: () => now);

    controller.refreshNow(_doc('A'), const {});
    await _settle();
    controller.schedulePreview(_doc('B'), const {});
    scheduler.runLast();
    await _settle();
    expect(adapter.requests, hasLength(2));

    controller.schedulePreview(_doc('A'), const {});
    now = now.add(const Duration(seconds: 10));
    scheduler.runLast();
    await _settle();
    expect(adapter.requests, hasLength(2), reason: 'A is already shown');
    final state = container.read(emailPreviewProvider(key));
    expect(state.preview!.subject, 'A');
    expect(state.pausedSeconds, 0);
  });

  test('a call after the pause elapsed clears the pause before a failed request', () async {
    var now = DateTime.utc(2026, 12, 31, 12);
    var calls = 0;
    final (:container, :controller, :key, :scheduler, :adapter) = _setup((o) async {
      calls++;
      if (calls == 2) {
        return ResponseBody.fromString(
          jsonEncode({'code': 'rate_limited', 'status': 429}),
          429,
          headers: {
            Headers.contentTypeHeader: ['application/json'],
            'retry-after': ['10'],
          },
        );
      }
      if (calls == 3) {
        return _failure(503, {'code': 'platform_unavailable', 'status': 503});
      }
      return _preview(_subjectOf(o)!);
    }, clock: () => now);

    controller.refreshNow(_doc('A'), const {});
    await _settle();
    controller.schedulePreview(_doc('B'), const {});
    scheduler.runLast();
    await _settle();
    expect(container.read(emailPreviewProvider(key)).pausedSeconds, 10);
    expect(scheduler.jobs, hasLength(1));

    // The clock passes Retry-After before the pause timer fires.
    now = now.add(const Duration(seconds: 10));
    controller.schedulePreview(_doc('C'), const {});
    await _settle();
    expect(scheduler.jobs, hasLength(1), reason: 'the pause timer is replaced by the debounce');
    expect(scheduler.jobs.single.wait, const Duration(milliseconds: 600));
    expect(container.read(emailPreviewProvider(key)).pausedSeconds, 0);

    scheduler.runLast();
    await _settle();
    final state = container.read(emailPreviewProvider(key));
    expect(adapter.requests, hasLength(3));
    expect(state.preview!.subject, 'A');
    expect(state.error, isA<ApiError>());
    expect((state.error! as ApiError).status, 503);
    expect(state.pausedSeconds, 0, reason: 'a failed request must not leave the paused line');
  });

  test('a 422 validation_failed with violations keeps the previous preview, stale', () async {
    var calls = 0;
    final (:container, :controller, :key, :scheduler, :adapter) = _setup((o) async {
      calls++;
      if (calls == 2) {
        return _failure(422, {
          'code': 'validation_failed',
          'status': 422,
          'violations': [
            {'code': 'email_merge_tag_invalid', 'path': 'email.blocks[1].text'},
          ],
        });
      }
      return _preview(_subjectOf(o)!);
    });

    controller.refreshNow(_doc('A'), const {});
    await _settle();
    controller.schedulePreview(_doc('B'), const {});
    scheduler.runLast();
    await _settle();

    final state = container.read(emailPreviewProvider(key));
    expect(state.preview!.subject, 'A');
    expect(state.stale, isTrue);
    expect(state.loading, isFalse);
    expect(state.error, isA<ApiError>());
    final error = state.error! as ApiError;
    expect(error.status, 422);
    expect(error.code, 'validation_failed');
    expect(error.violations.single.path, 'email.blocks[1].text');
  });

  test('a 429 after a 422 keeps the previous preview stale with its violations', () async {
    var now = DateTime.utc(2026, 12, 31, 12);
    var calls = 0;
    final (:container, :controller, :key, :scheduler, :adapter) = _setup((o) async {
      calls++;
      if (calls == 2) {
        return _failure(422, {
          'code': 'validation_failed',
          'status': 422,
          'violations': [
            {'code': 'email_merge_tag_invalid', 'path': 'email.blocks[1].text'},
          ],
        });
      }
      if (calls == 3) {
        return ResponseBody.fromString(
          jsonEncode({'code': 'rate_limited', 'status': 429}),
          429,
          headers: {
            Headers.contentTypeHeader: ['application/json'],
            'retry-after': ['10'],
          },
        );
      }
      return _preview(_subjectOf(o)!);
    }, clock: () => now);

    controller.refreshNow(_doc('A'), const {});
    await _settle();
    controller.schedulePreview(_doc('B'), const {});
    scheduler.runLast();
    await _settle();
    var state = container.read(emailPreviewProvider(key));
    expect(state.preview!.subject, 'A');
    expect(state.stale, isTrue);
    expect((state.error! as ApiError).status, 422);

    // The next document is rate-limited: the older preview stays dimmed with the 422 violations.
    controller.schedulePreview(_doc('C'), const {});
    scheduler.runLast();
    await _settle();
    state = container.read(emailPreviewProvider(key));
    expect(state.preview!.subject, 'A');
    expect(state.stale, isTrue);
    expect(state.loading, isFalse);
    expect(state.pausedSeconds, 10);
    expect(state.error, isA<ApiError>());
    final error = state.error! as ApiError;
    expect(error.status, 422);
    expect(error.violations.single.path, 'email.blocks[1].text');

    // After the pause, the latest document previews and clears the refusal.
    now = now.add(const Duration(seconds: 10));
    scheduler.runLast();
    await _settle();
    state = container.read(emailPreviewProvider(key));
    expect(state.preview!.subject, 'C');
    expect(state.stale, isFalse);
    expect(state.error, isNull);
    expect(state.pausedSeconds, 0);
  });

  test('other errors keep the previous preview undimmed: 422 disconnected, 422 bare, 503', () async {
    final bodies = <Map<String, Object?>>[
      {'code': 'validation_failed', 'status': 422, 'reason': 'account_disconnected'},
      {'code': 'validation_failed', 'status': 422},
      {'code': 'platform_unavailable', 'status': 503},
    ];
    for (final body in bodies) {
      var calls = 0;
      final (:container, :controller, :key, :scheduler, :adapter) = _setup((o) async {
        calls++;
        if (calls == 2) return _failure(body['status'] as int, body);
        return _preview(_subjectOf(o)!);
      });

      controller.refreshNow(_doc('A'), const {});
      await _settle();
      controller.schedulePreview(_doc('B'), const {});
      scheduler.runLast();
      await _settle();

      final state = container.read(emailPreviewProvider(key));
      expect(state.preview!.subject, 'A', reason: '$body keeps the preview');
      expect(state.stale, isFalse, reason: '$body is not stale');
      expect(state.loading, isFalse);
      expect(state.error, isA<ApiError>(), reason: '$body stores the error');
      expect((state.error! as ApiError).status, body['status']);
    }
  });

  test('a successful preview replaces the error and stale flag', () async {
    var calls = 0;
    final (:container, :controller, :key, :scheduler, :adapter) = _setup((o) async {
      calls++;
      if (calls == 2) {
        return _failure(422, {
          'code': 'validation_failed',
          'status': 422,
          'violations': [
            {'code': 'email_merge_tag_invalid', 'path': 'email.blocks[1].text'},
          ],
        });
      }
      return _preview(_subjectOf(o)!);
    });

    controller.refreshNow(_doc('A'), const {});
    await _settle();
    controller.schedulePreview(_doc('B'), const {});
    scheduler.runLast();
    await _settle();
    expect(container.read(emailPreviewProvider(key)).stale, isTrue);

    controller.schedulePreview(_doc('C'), const {});
    scheduler.runLast();
    await _settle();
    final state = container.read(emailPreviewProvider(key));
    expect(state.preview!.subject, 'C');
    expect(state.stale, isFalse);
    expect(state.error, isNull);
  });

  test('going back to the shown document during a pause clears the refusal without a new request', () async {
    var now = DateTime.utc(2030);
    var calls = 0;
    final (:container, :controller, :key, :scheduler, :adapter) = _setup((o) async {
      calls++;
      if (calls == 1) return _preview('A');
      if (calls == 2) {
        return _failure(422, {
          'code': 'validation_failed',
          'status': 422,
          'violations': [
            {'code': 'email_merge_tag_invalid', 'path': 'email.blocks[1].text'},
          ],
        });
      }
      return ResponseBody.fromString(
        '{"code":"rate_limited"}',
        429,
        headers: {
          Headers.contentTypeHeader: ['application/json'],
          'retry-after': ['5'],
        },
      );
    }, clock: () => now);

    controller.refreshNow(_doc('A'), const {});
    await _settle();
    controller.refreshNow(_doc('B'), const {});
    await _settle();
    controller.refreshNow(_doc('C'), const {});
    await _settle();
    expect(container.read(emailPreviewProvider(key)).stale, isTrue);
    expect(container.read(emailPreviewProvider(key)).pausedSeconds, 5);

    controller.schedulePreview(_doc('A'), const {});
    now = now.add(const Duration(seconds: 5));
    scheduler.runLast();
    await _settle();
    final state = container.read(emailPreviewProvider(key));
    expect(adapter.requests, hasLength(3));
    expect(state.preview!.subject, 'A');
    expect(state.stale, isFalse);
    expect(state.error, isNull);
    expect(state.pausedSeconds, 0);
  });
}
