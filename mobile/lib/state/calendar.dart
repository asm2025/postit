import 'dart:async';

import 'package:flutter/foundation.dart' show immutable;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/http/api_error.dart';
import 'package:postit/state/composer.dart' show postsRepositoryProvider;
import 'package:postit/state/publishing.dart';
import 'package:postit/state/workspace.dart';
import 'package:postit/ui/calendar/calendar_math.dart';
import 'package:postit/ui/widgets/schedule_input.dart';

/// One calendar range's key: its `[from, to)` UTC instants.
@immutable
class CalendarRangeKey {
  const CalendarRangeKey({required this.from, required this.to});
  final DateTime from;
  final DateTime to;

  @override
  bool operator ==(Object other) => other is CalendarRangeKey && other.from == from && other.to == to;

  @override
  int get hashCode => Object.hash(from, to);
}

/// One calendar entry, with whether an in-flight move drew it.
class CalendarDayItem {
  const CalendarDayItem({required this.item, required this.pending});
  final CalendarItemDto item;
  final bool pending;
}

/// What a move did, as the calendar shows it: it never throws to the caller.
sealed class CalendarMoveResult {
  const CalendarMoveResult();
}

/// The move landed; [held] deliveries were kept at their old time by the platform.
final class Moved extends CalendarMoveResult {
  const Moved(this.held);
  final int held;
}

/// Nothing moved: every platform holding the post refused, and the server kept the old time.
final class Held extends CalendarMoveResult {
  const Held(this.held);
  final int held;
}

/// The job already started, so it can no longer be rescheduled.
final class Started extends CalendarMoveResult {
  const Started();
}

/// Someone else changed the job first.
final class Changed extends CalendarMoveResult {
  const Changed();
}

/// The time is ambiguous or skipped: pick a time, with the server's violations.
final class PickTime extends CalendarMoveResult {
  const PickTime(this.violations);
  final List<Violation> violations;
}

/// Any other refusal, with the error and its violations.
final class Refused extends CalendarMoveResult {
  const Refused(this.error, this.violations);
  final Object error;
  final List<Violation> violations;
}

/// The wall time was malformed or its zone unknown, so nothing was sent.
final class Invalid extends CalendarMoveResult {
  const Invalid();
}

/// The server was not reached.
final class Offline extends CalendarMoveResult {
  const Offline(this.error);
  final Object error;
}

/// One calendar range's jobs. Watches the active workspace so a switch reloads it.
final calendarRangeProvider = FutureProvider.autoDispose.family<List<CalendarItemDto>, CalendarRangeKey>((
  ref,
  range,
) async {
  ref.watch(activeWorkspaceOwnerIdProvider);
  return ref.watch(publishingRepositoryProvider).getCalendar(from: range.from, to: range.to);
});

/// The moves in flight, keyed by job: the optimistic positions drawn over every
/// range. Watches the workspace so a switch drops them.
class CalendarPendingMovesNotifier extends Notifier<Map<String, ({CalendarItemDto item, DateTime scheduledAt})>> {
  @override
  Map<String, ({CalendarItemDto item, DateTime scheduledAt})> build() {
    ref.watch(activeWorkspaceOwnerIdProvider);
    return const <String, ({CalendarItemDto item, DateTime scheduledAt})>{};
  }

  void set(String jobId, CalendarItemDto item, DateTime scheduledAt) {
    state = {...state, jobId: (item: item, scheduledAt: scheduledAt)};
  }

  void clear(String jobId) {
    if (!state.containsKey(jobId)) return;
    state = Map<String, ({CalendarItemDto item, DateTime scheduledAt})>.of(state)..remove(jobId);
  }
}

final calendarPendingMovesProvider =
    NotifierProvider<CalendarPendingMovesNotifier, Map<String, ({CalendarItemDto item, DateTime scheduledAt})>>(
      CalendarPendingMovesNotifier.new,
    );

CalendarItemDto _withScheduledAt(CalendarItemDto item, DateTime scheduledAt) => CalendarItemDto(
  accountIds: item.accountIds,
  campaignColor: item.campaignColor,
  campaignId: item.campaignId,
  etag: item.etag,
  jobId: item.jobId,
  kind: item.kind,
  postId: item.postId,
  scheduledAt: scheduledAt,
  status: item.status,
  textHead: item.textHead,
  additionalProperties: item.additionalProperties,
);

/// One range's items with the pending moves drawn over them: a moving item is
/// dropped from where it was and shown on its new day when that day falls in
/// `[from, to)`. Every range draws the same overlay, so they agree.
List<CalendarDayItem> applyPendingMoves(
  List<CalendarItemDto> items,
  Map<String, ({CalendarItemDto item, DateTime scheduledAt})> pending,
  DateTime from,
  DateTime to,
) {
  final fromUtc = from.toUtc();
  final toUtc = to.toUtc();
  final byJob = <String, CalendarDayItem>{};
  for (final item in items) {
    if (pending.containsKey(item.jobId)) continue;
    byJob[item.jobId] = CalendarDayItem(item: item, pending: false);
  }
  for (final move in pending.values) {
    final at = move.scheduledAt.toUtc();
    if (!at.isBefore(fromUtc) && at.isBefore(toUtc)) {
      final item = _withScheduledAt(move.item, at);
      byJob[item.jobId] = CalendarDayItem(item: item, pending: true);
    }
  }
  final list = byJob.values.toList()
    ..sort((a, b) {
      final byTime = a.item.scheduledAt.compareTo(b.item.scheduledAt);
      return byTime != 0 ? byTime : a.item.jobId.compareTo(b.item.jobId);
    });
  return list;
}

class CalendarMoveController {
  CalendarMoveController(this._ref);
  final Ref _ref;

  Future<CalendarMoveResult> move(CalendarItemDto item, ScheduleLocal at, List<CalendarRangeKey> activeRanges) async {
    final instant = dropInstant(at);
    if (instant == null) return const Invalid();
    final pending = _ref.read(calendarPendingMovesProvider.notifier);
    pending.set(item.jobId, item, instant);
    CalendarMoveResult result;
    try {
      final outcome = await _ref
          .read(publishingRepositoryProvider)
          .reschedule(item.jobId, at: toScheduleInput(at), etag: item.etag);
      final held = outcome.failed.length;
      result = outcome.moved.isEmpty && held > 0 ? Held(held) : Moved(held);
    } on ApiError catch (e) {
      final violations = e.violations;
      if (e.status == 0 || e.code == 'network') {
        result = Offline(e);
      } else if (e.status == 409 && e.code == 'not_reschedulable') {
        result = const Started();
      } else if (e.status == 412) {
        result = const Changed();
      } else if (e.status == 422 &&
          violations.any(
            (v) => v.code == ViolationCode.scheduleTimeAmbiguous || v.code == ViolationCode.scheduleTimeNonexistent,
          )) {
        result = PickTime(violations);
      } else {
        result = Refused(e, violations);
      }
    } on Object catch (e) {
      result = Refused(e, const []);
    }
    if (!_ref.mounted) {
      pending.clear(item.jobId);
      return result;
    }
    if (result is Moved) {
      _ref.invalidate(publishJobsProvider);
      for (final range in activeRanges) {
        _ref.invalidate(calendarRangeProvider(range));
      }
      try {
        await Future.wait([for (final range in activeRanges) _ref.read(calendarRangeProvider(range).future)]);
      } on Object {
        // The move landed; a failed reload is left to the calendar screen to retry.
      }
      pending.clear(item.jobId);
      return result;
    }
    pending.clear(item.jobId);
    _ref.invalidate(publishJobsProvider);
    for (final range in activeRanges) {
      _ref.invalidate(calendarRangeProvider(range));
    }
    return result;
  }
}

final calendarMoveControllerProvider = Provider<CalendarMoveController>((ref) {
  ref.watch(activeWorkspaceOwnerIdProvider);
  return CalendarMoveController(ref);
});

/// One post's content for the calendar's enlarged entry.
final calendarPostProvider = FutureProvider.autoDispose.family<PostDto, String>((ref, postId) async {
  ref.watch(activeWorkspaceOwnerIdProvider);
  final loaded = await ref.watch(postsRepositoryProvider).get(postId);
  return loaded.data.post;
});
