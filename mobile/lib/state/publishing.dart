import 'dart:async';

import 'package:flutter/widgets.dart' show AppLifecycleListener, AppLifecycleState, WidgetsBinding;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/http/all_pages.dart';
import 'package:postit/data/repositories/publishing_repository.dart';
import 'package:postit/state/accounts.dart';
import 'package:postit/state/campaigns.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/workspace.dart';
import 'package:postit/ui/publishing/delivery_states.dart';

final publishingRepositoryProvider = Provider<PublishingRepository>((ref) {
  ref.watch(activeWorkspaceOwnerIdProvider);
  return PublishingRepository(ref.watch(apiDioProvider));
});

/// The active workspace's accounts, disconnected ones included, for showing jobs.
final jobAccountsProvider = FutureProvider.autoDispose<List<AccountDto>>((ref) async {
  ref.watch(activeWorkspaceOwnerIdProvider);
  final repo = ref.watch(accountsRepositoryProvider);
  return allPages((page, pageSize) async {
    final next = await repo.list(includeDisconnected: true, page: page, pageSize: pageSize);
    return (data: next.data, total: next.total);
  });
});

/// Every campaign, archived ones included, for the swatch on a job.
final jobCampaignsProvider = FutureProvider.autoDispose<List<CampaignDto>>((ref) async {
  ref.watch(activeWorkspaceOwnerIdProvider);
  final repo = ref.watch(campaignsRepositoryProvider);
  return allPages((page, pageSize) async {
    final next = await repo.list(includeArchived: true, page: page, pageSize: pageSize);
    return (data: next.data, total: next.total);
  });
});

/// Whether the caller may cancel, reschedule, or resolve this job: `publish`, and either the
/// owner's own workspace or a grant over all accounts.
final canActOnJobProvider = Provider<bool>((ref) {
  final access = ref.watch(workspaceAccessProvider);
  return access.atLeast(DelegatedLevel.publish) && (access.own || access.allAccounts);
});

/// How long to wait before the next read of a job, given how long the page has been polling:
/// 5 s, then 10, 20, and 30 at most. A job scheduled for later is left alone until two minutes
/// before its time.
Duration? nextJobPollDelay(PublishJobDto job, {required DateTime now, required DateTime pollingStartedAt}) {
  if (!job.deliveries.any((delivery) => !isTerminalDelivery(delivery.state))) return null;
  final wakeBefore = const Duration(minutes: 2);
  final wakeAt = job.status == JobStatus.scheduled ? job.scheduledAt.subtract(wakeBefore) : null;
  if (wakeAt != null && wakeAt.isAfter(now)) return wakeAt.difference(now);
  final countedFrom = wakeAt != null && wakeAt.isAfter(pollingStartedAt) ? wakeAt : pollingStartedAt;
  final elapsed = now.difference(countedFrom);
  if (elapsed < const Duration(minutes: 1)) return const Duration(seconds: 5);
  if (elapsed < const Duration(minutes: 2)) return const Duration(seconds: 10);
  if (elapsed < const Duration(minutes: 3)) return const Duration(seconds: 20);
  return const Duration(seconds: 30);
}

typedef PublishCancel = void Function();
typedef PublishScheduler = PublishCancel Function(Duration duration, void Function() callback);

PublishCancel _publishTimer(Duration duration, void Function() callback) {
  final timer = Timer(duration, callback);
  return timer.cancel;
}

/// Schedules the polling timers. Overridden in tests so no real timers are needed.
final publishSchedulerProvider = Provider<PublishScheduler>((ref) => _publishTimer);

/// Whether the app is in the foreground; polling pauses while it is not.
class AppForegroundController extends Notifier<bool> {
  AppLifecycleListener? _listener;

  @override
  bool build() {
    try {
      final lifecycle = WidgetsBinding.instance.lifecycleState;
      _listener = AppLifecycleListener(onStateChange: (value) => state = value == AppLifecycleState.resumed);
      ref.onDispose(() => _listener?.dispose());
      return lifecycle == null || lifecycle == AppLifecycleState.resumed;
    } on Object {
      return true;
    }
  }
}

final appForegroundProvider = NotifierProvider<AppForegroundController, bool>(AppForegroundController.new);

class TaggedJob {
  const TaggedJob(this.job, this.etag);
  final PublishJobDto job;
  final String? etag;
}

class PublishJobsQuery {
  const PublishJobsQuery({
    required this.phase,
    this.status,
    this.campaignId,
    this.dryRun,
    this.from,
    this.to,
    this.postId,
    this.page = 1,
    this.pageSize = 20,
  });

  final JobPhaseDto phase;
  final JobStatus? status;
  final String? campaignId;
  final bool? dryRun;
  final DateTime? from;
  final DateTime? to;
  final String? postId;
  final int page;
  final int pageSize;

  PublishJobsQuery copyWith({
    JobStatus? status,
    bool clearStatus = false,
    String? campaignId,
    bool clearCampaign = false,
    bool? dryRun,
    bool clearDryRun = false,
    DateTime? from,
    bool clearFrom = false,
    DateTime? to,
    bool clearTo = false,
    String? postId,
    bool clearPost = false,
    int? page,
  }) => PublishJobsQuery(
    phase: phase,
    status: clearStatus ? null : (status ?? this.status),
    campaignId: clearCampaign ? null : (campaignId ?? this.campaignId),
    dryRun: clearDryRun ? null : (dryRun ?? this.dryRun),
    from: clearFrom ? null : (from ?? this.from),
    to: clearTo ? null : (to ?? this.to),
    postId: clearPost ? null : (postId ?? this.postId),
    page: page ?? this.page,
    pageSize: pageSize,
  );

  @override
  bool operator ==(Object other) =>
      other is PublishJobsQuery &&
      other.phase == phase &&
      other.status == status &&
      other.campaignId == campaignId &&
      other.dryRun == dryRun &&
      other.from == from &&
      other.to == to &&
      other.postId == postId &&
      other.page == page &&
      other.pageSize == pageSize;

  @override
  int get hashCode => Object.hash(phase, status, campaignId, dryRun, from, to, postId, page, pageSize);
}

class PublishJobsPage {
  const PublishJobsPage({required this.items, required this.total, required this.page});
  final List<PublishJobSummaryDto> items;
  final int total;
  final int page;
}

class PublishJobsNotifier extends AsyncNotifier<PublishJobsPage> {
  PublishJobsNotifier(this.query);
  final PublishJobsQuery query;

  PublishCancel? _cancelTimer;
  int _epoch = 0;
  int _page = 1;

  @override
  Future<PublishJobsPage> build() async {
    ref.watch(activeWorkspaceOwnerIdProvider);
    ref.listen<bool>(appForegroundProvider, (previous, foreground) {
      if (foreground) {
        _schedule();
      } else {
        _cancelPoll();
      }
    });
    ref.onDispose(_cancelPoll);
    final page = await _fetch(1);
    _page = 1;
    _schedule();
    return page;
  }

  Future<PublishJobsPage> _fetch(int page) async {
    final result = await ref
        .read(publishingRepositoryProvider)
        .listJobs(
          phase: query.phase,
          status: query.status,
          campaignId: query.campaignId,
          dryRun: query.dryRun,
          from: query.from,
          to: query.to,
          postId: query.postId,
          page: page,
          pageSize: query.pageSize,
        );
    return PublishJobsPage(items: result.data, total: result.total, page: result.page);
  }

  void _cancelPoll() {
    _epoch++;
    _cancelTimer?.call();
    _cancelTimer = null;
  }

  void _schedule() {
    _cancelPoll();
    if (query.phase != JobPhaseDto.open || !ref.read(appForegroundProvider)) return;
    if (state.value == null) return;
    final epoch = _epoch;
    _cancelTimer = ref.read(publishSchedulerProvider)(const Duration(seconds: 30), () {
      if (!ref.mounted || epoch != _epoch) return;
      _cancelTimer = null;
      unawaited(_poll());
    });
  }

  Future<void> _poll() async {
    try {
      final page = await _fetch(1);
      if (!ref.mounted) return;
      _page = 1;
      state = AsyncData(page);
      _schedule();
    } on Object {
      if (!ref.mounted) return;
      _schedule();
    }
  }

  Future<void> refresh() async {
    _cancelPoll();
    try {
      final page = await _fetch(1);
      if (!ref.mounted) return;
      _page = 1;
      state = AsyncData(page);
      _schedule();
    } on Object catch (e, stack) {
      if (!ref.mounted) return;
      if (state.value == null) state = AsyncError(e, stack);
    }
  }

  Future<void> loadMore() async {
    final current = state.value;
    if (current == null || current.items.length >= current.total) return;
    try {
      final next = await _fetch(_page + 1);
      if (!ref.mounted) return;
      _page++;
      state = AsyncData(PublishJobsPage(items: [...current.items, ...next.items], total: next.total, page: _page));
    } on Object {
      // Keep the current page; the next scroll tries again.
    }
  }
}

final publishJobsProvider = AsyncNotifierProvider.autoDispose
    .family<PublishJobsNotifier, PublishJobsPage, PublishJobsQuery>(PublishJobsNotifier.new);

class PublishJobNotifier extends AsyncNotifier<TaggedJob> {
  PublishJobNotifier(this.id);
  final String id;

  PublishCancel? _cancelTimer;
  int _epoch = 0;
  late DateTime _pollingStartedAt;

  @override
  Future<TaggedJob> build() async {
    ref.watch(activeWorkspaceOwnerIdProvider);
    ref.listen<bool>(appForegroundProvider, (previous, foreground) {
      if (foreground) {
        _schedule();
      } else {
        _cancelPoll();
      }
    });
    ref.onDispose(_cancelPoll);
    _pollingStartedAt = ref.read(clockProvider)();
    final fetched = await ref.read(publishingRepositoryProvider).getJob(id);
    final tagged = TaggedJob(fetched.data, fetched.etag);
    _scheduleFor(fetched.data);
    return tagged;
  }

  void _cancelPoll() {
    _epoch++;
    _cancelTimer?.call();
    _cancelTimer = null;
  }

  void _schedule() => _scheduleFor(state.value?.job);

  void _scheduleFor(PublishJobDto? job) {
    _cancelPoll();
    if (job == null || !ref.read(appForegroundProvider)) return;
    final delay = nextJobPollDelay(job, now: ref.read(clockProvider)(), pollingStartedAt: _pollingStartedAt);
    if (delay == null) return;
    final epoch = _epoch;
    _cancelTimer = ref.read(publishSchedulerProvider)(delay, () {
      if (!ref.mounted || epoch != _epoch) return;
      _cancelTimer = null;
      unawaited(_poll());
    });
  }

  Future<void> _poll() async {
    try {
      final fetched = await ref.read(publishingRepositoryProvider).getJob(id);
      if (!ref.mounted) return;
      state = AsyncData(TaggedJob(fetched.data, fetched.etag));
      _scheduleFor(fetched.data);
    } on Object catch (e, stack) {
      if (!ref.mounted) return;
      if (state.value != null) {
        _schedule();
      } else {
        state = AsyncError(e, stack);
      }
    }
  }

  Future<void> refresh() async {
    _cancelPoll();
    try {
      final fetched = await ref.read(publishingRepositoryProvider).getJob(id);
      if (!ref.mounted) return;
      state = AsyncData(TaggedJob(fetched.data, fetched.etag));
      _scheduleFor(fetched.data);
    } on Object catch (e, stack) {
      if (!ref.mounted) return;
      if (state.value == null) state = AsyncError(e, stack);
    }
  }
}

final publishJobProvider = AsyncNotifierProvider.autoDispose.family<PublishJobNotifier, TaggedJob, String>(
  PublishJobNotifier.new,
);
