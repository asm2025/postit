import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/http/api_error.dart';
import 'package:postit/state/composer.dart';
import 'package:postit/state/composer_state.dart';
import 'package:postit/state/providers.dart';

/// After the first check, changes are checked again this long after the last one.
const validationRecheckDelay = Duration(milliseconds: 800);

typedef ScheduleCancel = void Function();
typedef ValidationScheduler = ScheduleCancel Function(Duration duration, void Function() callback);

ScheduleCancel _timerScheduler(Duration duration, void Function() callback) {
  final timer = Timer(duration, callback);
  return timer.cancel;
}

/// Schedules the debounced re-check. Overridden in tests so no real timers are needed.
final validationSchedulerProvider = Provider<ValidationScheduler>((ref) => _timerScheduler);

class ValidationState {
  const ValidationState({this.result, this.checking = false, this.error, this.pausedSeconds = 0});

  final ValidationDto? result;
  final bool checking;
  final Object? error;
  final int pausedSeconds;

  ValidationState copyWith({Object? result = _unset, bool? checking, Object? error = _unset, int? pausedSeconds}) =>
      ValidationState(
        result: identical(result, _unset) ? this.result : result as ValidationDto?,
        checking: checking ?? this.checking,
        error: identical(error, _unset) ? this.error : error,
        pausedSeconds: pausedSeconds ?? this.pausedSeconds,
      );
}

const _unset = Object();
const _heldBack = 'held-back';

String _stampOf(ComposerState state) => jsonEncode({
  'text': state.base.text,
  'link': state.base.link,
  'tags': state.base.tags,
  'media': [
    for (final media in state.base.media) {'media_id': media.mediaId, 'alt_text': media.altText},
  ],
  'disclose_ai_generated': state.base.discloseAiGenerated,
  'campaign_id': state.base.campaignId,
  'targets': state.targets,
  'overrides': {
    for (final entry in state.overrides.entries)
      entry.key: {'patch': entry.value.patch, 'options': entry.value.options},
  },
});

Map<String, Object?> _draftBody(ComposerState state) {
  final base = state.base;
  return {
    'kind': 'post',
    'text': base.text,
    'link': base.link,
    'tags': base.tags,
    'media': [
      for (var position = 0; position < base.media.length; position++)
        {'media_id': base.media[position].mediaId, 'position': position, 'alt_text': base.media[position].altText},
    ],
    'disclose_ai_generated': base.discloseAiGenerated,
    'campaign_id': base.campaignId,
    'targets': state.targets,
    'overrides': {
      for (final entry in state.overrides.entries)
        if (state.targets.contains(entry.key)) entry.key: {'patch': entry.value.patch, 'options': entry.value.options},
    },
  };
}

/// The composer's check: the server's own validation of the draft, run on demand and, once the
/// user has checked once, again 800 ms after the last change. A late answer for an older state
/// is dropped. A `429` keeps the last result and pauses automatic checks until `Retry-After`.
class ValidationController extends Notifier<ValidationState> {
  ValidationController(this.token);
  final Object token;

  int _latest = 0;
  int _timerEpoch = 0;
  String? _checkedStamp;
  DateTime? _pausedUntil;
  ScheduleCancel? _cancelRecheck;

  @override
  ValidationState build() {
    ref.listen<ComposerSession>(composerSessionProvider(token), (previous, next) {
      _onComposerChanged(next.state);
    });
    ref.onDispose(() {
      _latest++;
      _timerEpoch++;
      _cancelRecheck?.call();
      _cancelRecheck = null;
    });
    return const ValidationState();
  }

  void _onComposerChanged(ComposerState composer) {
    final stamp = _stampOf(composer);
    if (_checkedStamp == null || _checkedStamp == stamp) return;
    _scheduleRecheck();
  }

  void _scheduleRecheck() {
    _timerEpoch++;
    _cancelRecheck?.call();
    _cancelRecheck = null;
    final now = ref.read(clockProvider)();
    var wait = validationRecheckDelay;
    final paused = _pausedUntil;
    if (paused != null && paused.isAfter(now)) {
      final remaining = paused.difference(now);
      if (remaining > wait) wait = remaining;
    }
    final epoch = _timerEpoch;
    final schedule = ref.read(validationSchedulerProvider);
    _cancelRecheck = schedule(wait, () {
      if (epoch != _timerEpoch || !ref.mounted) return;
      _cancelRecheck = null;
      final current = ref.read(clockProvider)();
      if (_pausedUntil != null && !_pausedUntil!.isAfter(current)) {
        _pausedUntil = null;
        state = state.copyWith(pausedSeconds: 0);
      }
      unawaited(check());
    });
  }

  Future<ValidationDto?> check() async {
    final composer = ref.read(composerSessionProvider(token)).state;
    final stamp = _stampOf(composer);
    final mine = ++_latest;
    _checkedStamp = stamp;
    _timerEpoch++;
    _cancelRecheck?.call();
    _cancelRecheck = null;
    state = state.copyWith(checking: true, error: null);
    try {
      final repo = ref.read(postsRepositoryProvider);
      final saved = composer.postId != null && !isComposerDirty(composer);
      final data = saved
          ? await repo.validatePost(composer.postId!, const {})
          : await repo.validateDraft(_draftBody(composer));
      if (!ref.mounted || mine != _latest) return null;
      state = state.copyWith(result: data, checking: false, error: null);
      return data;
    } on ApiError catch (e) {
      if (!ref.mounted || mine != _latest) return null;
      if (e.status == 429) {
        final retryAfter = e.retryAfter ?? const Duration(seconds: 1);
        final until = ref.read(clockProvider)().add(retryAfter);
        _pausedUntil = until;
        _checkedStamp = _heldBack;
        final seconds = (retryAfter.inMilliseconds / 1000).ceil();
        state = state.copyWith(checking: false, pausedSeconds: seconds, error: null);
        _scheduleRecheck();
      } else {
        state = state.copyWith(checking: false, error: e);
      }
      return null;
    } on Object catch (e) {
      if (!ref.mounted || mine != _latest) return null;
      state = state.copyWith(checking: false, error: e);
      return null;
    }
  }
}

final validationProvider = NotifierProvider.autoDispose.family<ValidationController, ValidationState, Object>(
  ValidationController.new,
);
