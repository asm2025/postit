import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/http/api_error.dart';
import 'package:postit/state/accounts.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/validation.dart';
import 'package:postit/state/workspace.dart';

/// How long after the last edit the email preview is rendered. The composer's check waits 800 ms,
/// so the two never line up.
const emailPreviewDelay = Duration(milliseconds: 600);

/// Schedules the preview's debounce and rate-limit pause. Defaults to the same seam the
/// composer's validation uses; overridden in tests.
final emailPreviewSchedulerProvider = Provider<ValidationScheduler>((ref) => ref.watch(validationSchedulerProvider));

/// What one preview controller stands for: a composer session and one account.
typedef EmailPreviewKey = ({Object token, String accountId});

Object? _canonical(Object? value) {
  if (value is Map) {
    final keys = [for (final key in value.keys) key.toString()]..sort();
    return {for (final key in keys) key: _canonical(value[key])};
  }
  if (value is List) return [for (final item in value) _canonical(item)];
  return value;
}

/// Stable text of a preview request, for telling a changed document or audience from the same
/// one.
String emailPreviewStamp(EmailDocument doc, Map<String, Object?> options) =>
    jsonEncode(_canonical({'email': doc.toJson(), 'options': options}));

class EmailPreviewState {
  const EmailPreviewState({this.preview, this.loading = false, this.error, this.pausedSeconds = 0, this.stale = false});

  /// The last preview that rendered, kept while the next one loads or fails.
  final EmailPreviewDto? preview;

  final bool loading;

  /// The failure of the latest request, or null after a success or a 429.
  final Object? error;

  /// Whole seconds the next automatic request waits for a 429's Retry-After; 0 when not paused.
  final int pausedSeconds;

  /// Whether a 422 with violations refused the latest document while [preview] stays shown
  /// dimmed.
  final bool stale;

  EmailPreviewState copyWith({
    Object? preview = _unset,
    bool? loading,
    Object? error = _unset,
    int? pausedSeconds,
    bool? stale,
  }) => EmailPreviewState(
    preview: identical(preview, _unset) ? this.preview : preview as EmailPreviewDto?,
    loading: loading ?? this.loading,
    error: identical(error, _unset) ? this.error : error,
    pausedSeconds: pausedSeconds ?? this.pausedSeconds,
    stale: stale ?? this.stale,
  );
}

const _unset = Object();

/// The email as one recipient would get it, rendered by the account's own renderer.
///
/// A change is previewed 600 ms after the last one; an answer for an older document is dropped.
/// The last preview stays on screen while the next loads or fails. A 422 with violations keeps it
/// dimmed ([EmailPreviewState.stale]); a 429 keeps it, surfaces the wait, pauses automatic
/// requests until Retry-After passes, and then sends one request for the latest document unless
/// that document is already the one shown. Every other error is stored without clearing the
/// preview.
class EmailPreviewController extends Notifier<EmailPreviewState> {
  EmailPreviewController(this.key);

  final EmailPreviewKey key;

  int _latest = 0;
  int _timerEpoch = 0;
  ScheduleCancel? _cancelDebounce;
  ScheduleCancel? _cancelPause;
  DateTime? _pausedUntil;
  String? _shownStamp;
  String? _inFlightStamp;
  String? _wantedStamp;
  ApiError? _refused;
  EmailDocument? _wantedDoc;
  Map<String, Object?> _wantedOptions = const {};

  @override
  EmailPreviewState build() {
    ref.watch(activeWorkspaceOwnerIdProvider);
    _latest++;
    _timerEpoch++;
    _cancelDebounce?.call();
    _cancelDebounce = null;
    _cancelPause?.call();
    _cancelPause = null;
    _pausedUntil = null;
    _shownStamp = null;
    _inFlightStamp = null;
    _wantedStamp = null;
    _refused = null;
    _wantedDoc = null;
    _wantedOptions = const {};
    ref.onDispose(() {
      _latest++;
      _timerEpoch++;
      _cancelDebounce?.call();
      _cancelDebounce = null;
      _cancelPause?.call();
      _cancelPause = null;
    });
    return const EmailPreviewState();
  }

  bool _isPaused() {
    final until = _pausedUntil;
    return until != null && until.isAfter(ref.read(clockProvider)());
  }

  /// Clears a pause whose Retry-After has passed while its timer is still pending, so the next
  /// request cannot leave the paused line on screen when it fails.
  void _clearExpiredPause() {
    final until = _pausedUntil;
    if (until == null || until.isAfter(ref.read(clockProvider)())) return;
    _cancelPause?.call();
    _cancelPause = null;
    _pausedUntil = null;
    final seconds = state.pausedSeconds;
    if (seconds != 0) {
      scheduleMicrotask(() {
        if (!ref.mounted || _pausedUntil != null) return;
        if (state.pausedSeconds == seconds) state = state.copyWith(pausedSeconds: 0);
      });
    }
  }

  void _remember(EmailDocument doc, Map<String, Object?> options) {
    _wantedDoc = doc;
    _wantedOptions = Map<String, Object?>.from(options);
    _wantedStamp = emailPreviewStamp(doc, options);
  }

  /// Previews [doc] 600 ms after the last call.
  void schedulePreview(EmailDocument doc, Map<String, Object?> options) {
    _remember(doc, options);
    _clearExpiredPause();
    if (_isPaused()) return;
    _timerEpoch++;
    _cancelDebounce?.call();
    _cancelDebounce = null;
    final epoch = _timerEpoch;
    _cancelDebounce = ref.read(emailPreviewSchedulerProvider)(emailPreviewDelay, () {
      if (epoch != _timerEpoch || !ref.mounted) return;
      _cancelDebounce = null;
      unawaited(_send());
    });
  }

  /// Previews [doc] at once, unless it is already what is shown or a request for it is running.
  void refreshNow(EmailDocument doc, Map<String, Object?> options) {
    _remember(doc, options);
    _clearExpiredPause();
    if (_isPaused()) return;
    _timerEpoch++;
    _cancelDebounce?.call();
    _cancelDebounce = null;
    unawaited(_send());
  }

  Future<void> _send() async {
    final doc = _wantedDoc;
    final stamp = _wantedStamp;
    if (doc == null || stamp == null) return;
    _clearExpiredPause();
    if (_isPaused()) return;
    if (stamp == _shownStamp && state.preview != null) {
      // Nothing new to ask for: an in-flight answer for an older document is dropped.
      _latest++;
      _inFlightStamp = null;
      _refused = null;
      state = state.copyWith(loading: false, error: null, stale: false, pausedSeconds: 0);
      return;
    }
    if (stamp == _inFlightStamp) return;
    final options = _wantedOptions;
    final mine = ++_latest;
    _inFlightStamp = stamp;
    state = state.copyWith(loading: true, error: null, stale: false, pausedSeconds: 0);
    try {
      final data = await ref.read(accountsRepositoryProvider).previewEmail(key.accountId, email: doc, options: options);
      if (!ref.mounted || mine != _latest) return;
      _inFlightStamp = null;
      _shownStamp = stamp;
      _refused = null;
      state = state.copyWith(preview: data, loading: false, error: null, pausedSeconds: 0, stale: false);
    } on ApiError catch (e) {
      if (!ref.mounted || mine != _latest) return;
      _inFlightStamp = null;
      if (e.status == 429) {
        _onRateLimited(e);
      } else if (e.status == 422 && e.code == 'validation_failed' && e.violations.isNotEmpty) {
        _refused = e;
        state = state.copyWith(loading: false, error: e, stale: true);
      } else {
        _refused = null;
        state = state.copyWith(loading: false, error: e, stale: false);
      }
    } on Object catch (e) {
      if (!ref.mounted || mine != _latest) return;
      _inFlightStamp = null;
      _refused = null;
      state = state.copyWith(loading: false, error: e, stale: false);
    }
  }

  void _onRateLimited(ApiError e) {
    final retryAfter = e.retryAfter ?? const Duration(seconds: 1);
    final now = ref.read(clockProvider)();
    _pausedUntil = now.add(retryAfter);
    final seconds = (retryAfter.inMilliseconds / 1000).ceil();
    final refused = _refused;
    state = state.copyWith(loading: false, error: refused, pausedSeconds: seconds, stale: refused != null);
    _schedulePauseEnd(retryAfter);
  }

  void _schedulePauseEnd(Duration wait) {
    _cancelPause?.call();
    _cancelPause = null;
    final delay = wait.isNegative ? Duration.zero : wait;
    final epoch = ++_timerEpoch;
    _cancelPause = ref.read(emailPreviewSchedulerProvider)(delay, () {
      if (epoch != _timerEpoch || !ref.mounted) return;
      _cancelPause = null;
      _pausedUntil = null;
      if (state.pausedSeconds != 0) state = state.copyWith(pausedSeconds: 0);
      if (_wantedStamp == null) return;
      if (_wantedStamp == _shownStamp && state.preview != null) return;
      unawaited(_send());
    });
  }
}

final emailPreviewProvider = NotifierProvider.autoDispose
    .family<EmailPreviewController, EmailPreviewState, EmailPreviewKey>(EmailPreviewController.new);
