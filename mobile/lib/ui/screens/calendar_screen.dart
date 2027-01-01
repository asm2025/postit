import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart' show DateFormat;
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/calendar.dart';
import 'package:postit/state/calendar_week.dart';
import 'package:postit/state/platforms.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/publishing.dart';
import 'package:postit/state/user_preferences.dart';
import 'package:postit/state/workspace.dart';
import 'package:postit/ui/calendar/calendar_math.dart';
import 'package:postit/ui/compose/leave_guard.dart';
import 'package:postit/ui/errors/messages.dart';
import 'package:postit/ui/theme/tokens.dart';
import 'package:postit/ui/widgets/auto_text.dart';
import 'package:postit/ui/widgets/calendar_post_card.dart';
import 'package:postit/ui/widgets/calendar_post_details_sheet.dart';
import 'package:postit/ui/widgets/load_error.dart';
import 'package:postit/ui/widgets/reschedule_sheet.dart';
import 'package:postit/ui/widgets/schedule_input.dart';
import 'package:postit/ui/widgets/violation_list.dart';
import 'package:table_calendar/table_calendar.dart';

/// The least height the day strip and the posts below it keep on a short screen.
const _minBodyHeight = 160.0;

bool _sameDay(DateTime a, DateTime b) => a.year == b.year && a.month == b.month && a.day == b.day;

StartingDayOfWeek _startingDay(WeekdayDto day) => switch (day.toJson()) {
  'monday' => StartingDayOfWeek.monday,
  'tuesday' => StartingDayOfWeek.tuesday,
  'wednesday' => StartingDayOfWeek.wednesday,
  'thursday' => StartingDayOfWeek.thursday,
  'friday' => StartingDayOfWeek.friday,
  'saturday' => StartingDayOfWeek.saturday,
  _ => StartingDayOfWeek.sunday,
};

WeekdayDto _weekdayOf(DateTime day) => weekdaysMondayFirst[day.weekday - 1];

class _FeedbackLine {
  const _FeedbackLine({required this.post, this.message, this.violations});
  final String post;
  final String? message;
  final List<Violation>? violations;
}

/// The publishing calendar: Agenda, Month, Week, and Work week over the calendar range, in the
/// user's saved time zone, with long-press drag-reschedule and Move to….
class CalendarScreen extends ConsumerStatefulWidget {
  const CalendarScreen({super.key});

  @override
  ConsumerState<CalendarScreen> createState() => _CalendarScreenState();
}

class _CalendarScreenState extends ConsumerState<CalendarScreen> {
  CalendarView _view = CalendarView.agenda;
  DateTime? _anchor;
  DateTime? _selectedDay;
  int _chunks = 1;
  String _campaign = '';
  final _lines = <_FeedbackLine>[];
  List<CalendarRangeKey> _activeRanges = const [];
  PublishCancel? _refreshCancel;

  @override
  void initState() {
    super.initState();
    _scheduleRefresh();
  }

  @override
  void dispose() {
    _cancelRefresh();
    super.dispose();
  }

  void _cancelRefresh() {
    _refreshCancel?.call();
    _refreshCancel = null;
  }

  void _scheduleRefresh() {
    _cancelRefresh();
    if (!mounted) return;
    if (!ref.read(appForegroundProvider)) return;
    _refreshCancel = ref.read(publishSchedulerProvider)(const Duration(seconds: 60), () {
      _refreshCancel = null;
      if (!mounted) return;
      setState(() {});
      _invalidateRanges(_activeRanges);
      _scheduleRefresh();
    });
  }

  void _invalidateRanges(List<CalendarRangeKey> ranges) {
    for (final range in ranges) {
      ref.invalidate(calendarRangeProvider(range));
    }
  }

  Future<void> _safely(Future<Object?> future) async {
    try {
      await future;
    } on Object {
      // A failed reload keeps what is on screen; the status region reports the error.
    }
  }

  Future<void> _refresh(List<CalendarRangeKey> ranges) async {
    if (mounted) setState(() {});
    _invalidateRanges(ranges);
    await Future.wait([for (final range in ranges) _safely(ref.read(calendarRangeProvider(range).future))]);
  }

  void _step(int direction) {
    final zone = ref.read(zoneProvider);
    final today = dayInZone(ref.read(clockProvider)(), zone);
    setState(() {
      _anchor = direction == 0 ? today : shiftAnchor(_view, _anchor ?? today, direction);
      _selectedDay = null;
      _chunks = 1;
      _lines.clear();
    });
  }

  void _setView(CalendarView view) {
    setState(() {
      _view = view;
      _selectedDay = null;
      _lines.clear();
    });
  }

  void _openSlot(String local) {
    unawaited(openComposerAt(context, ref, '/compose/new?at=$local'));
  }

  String _postName(AppLocalizations l, CalendarItemDto item) => item.textHead.isEmpty ? l.queue_no_text : item.textHead;

  String _wallTimeLabel(BuildContext context, ScheduleLocal at) {
    final parsed = DateTime.tryParse(at.local);
    if (parsed == null) return at.local;
    return DateFormat('MMM d, y HH:mm', Localizations.localeOf(context).toLanguageTag()).format(parsed);
  }

  void _addLine(_FeedbackLine line) {
    setState(() => _lines.add(line));
  }

  Future<void> _onDrop(CalendarItemDto item, DateTime targetDay) async {
    if (!mounted) return;
    final l = AppLocalizations.of(context);
    final zone = ref.read(zoneProvider);
    // Dropped back on its own day: nothing to move.
    if (_sameDay(dayInZone(item.scheduledAt, zone), targetDay)) return;
    final at = dragTargetDay(item.scheduledAt, targetDay, zone);
    if (ref.read(calendarPendingMovesProvider).isEmpty && _lines.isNotEmpty) {
      setState(_lines.clear);
    }
    if (isPastWallTime(at, ref.read(clockProvider)())) {
      _addLine(_FeedbackLine(post: _postName(l, item), message: l.calendar_passed));
      return;
    }
    final ranges = List<CalendarRangeKey>.of(_activeRanges);
    final result = await ref.read(calendarMoveControllerProvider).move(item, at, ranges);
    if (!mounted) return;
    final post = _postName(l, item);
    switch (result) {
      case PickTime(:final violations):
        await showRescheduleSheet(
          context,
          jobId: item.jobId,
          initialEtag: item.etag,
          initialScheduledAt: item.scheduledAt,
          initialAt: at,
          initialViolations: violations,
          onMoved: (outcome) => _onSheetMoved(item, ranges, outcome),
        );
        break;
      case Moved(:final held):
        setState(() {
          _lines.add(_FeedbackLine(post: post, message: l.calendar_moved(_wallTimeLabel(context, at))));
          if (held > 0) _lines.add(_FeedbackLine(post: post, message: l.reschedule_held(held)));
        });
        break;
      case Held(:final held):
        _addLine(_FeedbackLine(post: post, message: l.reschedule_held(held)));
        break;
      case Started():
        _addLine(_FeedbackLine(post: post, message: l.calendar_started));
        break;
      case Changed():
        _addLine(_FeedbackLine(post: post, message: l.calendar_changed));
        break;
      case Invalid():
        _addLine(_FeedbackLine(post: post, message: l.calendar_invalid));
        break;
      case Offline(:final error):
        _addLine(_FeedbackLine(post: post, message: messageFor(context, error)));
        break;
      case Refused(:final error, :final violations):
        _addLine(
          _FeedbackLine(
            post: post,
            violations: violations.isEmpty ? null : violations,
            message: violations.isEmpty ? messageFor(context, error) : null,
          ),
        );
        break;
    }
  }

  void _onSheetMoved(CalendarItemDto item, List<CalendarRangeKey> ranges, RescheduleOutcomeDto outcome) {
    if (!mounted) return;
    final l = AppLocalizations.of(context);
    final post = _postName(l, item);
    setState(() {
      if (outcome.moved.isNotEmpty || outcome.failed.isEmpty) {
        _lines.add(_FeedbackLine(post: post, message: l.calendar_moved_generic));
      }
      if (outcome.failed.isNotEmpty) {
        _lines.add(_FeedbackLine(post: post, message: l.reschedule_held(outcome.failed.length)));
      }
    });
    ref.invalidate(publishJobsProvider);
    _invalidateRanges(ranges);
  }

  Future<void> _openMoveSheet(CalendarItemDto item) async {
    final ranges = List<CalendarRangeKey>.of(_activeRanges);
    await showRescheduleSheet(
      context,
      jobId: item.jobId,
      initialEtag: item.etag,
      initialScheduledAt: item.scheduledAt,
      onMoved: (outcome) => _onSheetMoved(item, ranges, outcome),
    );
  }

  Future<void> _openDetails(CalendarDayItem entry) async {
    final item = entry.item;
    final canMove = ref.read(canActOnJobProvider);
    final zone = ref.read(zoneProvider);
    final action = await showModalBottomSheet<CalendarDetailsAction>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => CalendarPostDetailsSheet(item: item, zone: zone, canMove: canMove),
    );
    if (!mounted || action == null) return;
    switch (action) {
      case CalendarDetailsAction.openJob:
        GoRouter.of(context).go('/home/publish-jobs/${item.jobId}');
        break;
      case CalendarDetailsAction.move:
        await _openMoveSheet(item);
        break;
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<bool>(appForegroundProvider, (previous, foreground) {
      if (foreground) {
        _scheduleRefresh();
      } else {
        _cancelRefresh();
      }
    });
    final l = AppLocalizations.of(context);
    final prefs = ref.watch(userPreferencesProvider);
    return switch (prefs) {
      AsyncData(:final value) => _content(context, l, value),
      AsyncError() => Scaffold(
        key: const ValueKey('calendar-screen'),
        body: SafeArea(
          child: LoadError(state: prefs, onRetry: () => ref.invalidate(userPreferencesProvider)),
        ),
      ),
      _ => const Scaffold(
        key: ValueKey('calendar-screen'),
        body: SafeArea(child: Center(child: CircularProgressIndicator())),
      ),
    };
  }

  List<CalendarRangeKey> _rangeKeys(DateTime anchor, String zone, WeekdayDto firstDay) {
    if (_view == CalendarView.agenda) {
      return [
        for (final range in agendaChunkRanges(anchor, _chunks, zone)) CalendarRangeKey(from: range.from, to: range.to),
      ];
    }
    final range = rangeOfDays(viewDays(_view, anchor, firstDay), zone);
    return [CalendarRangeKey(from: range.from, to: range.to)];
  }

  List<CalendarDayItem> _filterCampaign(List<CalendarDayItem> items, String campaign) {
    if (campaign.isEmpty) return items;
    if (campaign == 'none') {
      return [
        for (final entry in items)
          if (entry.item.campaignId == null) entry,
      ];
    }
    return [
      for (final entry in items)
        if (entry.item.campaignId == campaign) entry,
    ];
  }

  Widget _content(BuildContext context, AppLocalizations l, PreferencesDto prefs) {
    final tokens = context.tokens;
    final text = Theme.of(context).textTheme;
    final now = ref.watch(clockProvider)();
    final zone = ref.watch(zoneProvider);
    final today = dayInZone(now, zone);
    _anchor ??= today;
    final anchor = _anchor!;
    final autoWeek = automaticWeek(ref.watch(deviceWeekLocaleProvider));
    final firstDay = prefs.weekStartsOn ?? autoWeek.firstDay;
    final workDays = prefs.workDays ?? autoWeek.workDays;
    final canMove = ref.watch(canActOnJobProvider);
    final access = ref.watch(workspaceAccessProvider);
    final canEdit = access.atLeast(DelegatedLevel.edit);
    final campaigns = ref.watch(jobCampaignsProvider).value ?? const <CampaignDto>[];
    final accounts = ref.watch(jobAccountsProvider).value ?? const <AccountDto>[];
    final platforms = ref.watch(platformsProvider).value ?? const <AgentDescriptor>[];
    final pending = ref.watch(calendarPendingMovesProvider);

    final rangeKeys = _rangeKeys(anchor, zone, firstDay);
    _activeRanges = rangeKeys;
    final rangeValues = [for (final key in rangeKeys) ref.watch(calendarRangeProvider(key))];
    final items = <CalendarDayItem>[];
    for (var i = 0; i < rangeKeys.length; i++) {
      final value = rangeValues[i];
      if (!value.hasValue) continue;
      items.addAll(
        applyPendingMoves(
          value.value ?? const [],
          pending,
          rangeKeys[i].from,
          rangeKeys[i].to,
        ).where((entry) => entry.item.kind == CalendarKindDto.job),
      );
    }
    final campaign = _campaign.isEmpty || _campaign == 'none' || campaigns.any((item) => item.id == _campaign)
        ? _campaign
        : '';
    final visible = _filterCampaign(items, campaign);
    // A refresh keeps its last answer (`AsyncData`), so an empty calendar stays on screen during it;
    // only a first load or another workspace's load shows the spinner.
    final loading =
        items.isEmpty &&
        rangeValues.any((value) => value is AsyncLoading) &&
        !rangeValues.any((value) => value.hasError);
    final error = rangeValues.where((value) => value.hasError && !value.isLoading).firstOrNull;
    final replaceOnError = error != null && items.isEmpty;
    final hiddenCount = _view == CalendarView.workweek
        ? hiddenWorkWeekPosts(visible, viewDays(CalendarView.workweek, anchor, firstDay), workDays, zone)
        : 0;

    final toolbar = _toolbar(
      context,
      l,
      tokens,
      text,
      anchor: anchor,
      today: today,
      firstDay: firstDay,
      workDays: workDays,
      campaigns: campaigns,
      campaign: campaign,
    );

    final body = switch ((loading, replaceOnError)) {
      (true, _) => const Center(child: CircularProgressIndicator()),
      (_, true) => LoadError(
        state: AsyncError<Object?>(error!.error!, error.stackTrace ?? StackTrace.empty),
        onRetry: () => _invalidateRanges(rangeKeys),
      ),
      _ => _viewBody(
        context,
        l,
        tokens,
        text,
        anchor: anchor,
        today: today,
        now: now,
        zone: zone,
        firstDay: firstDay,
        workDays: workDays,
        visible: visible,
        canMove: canMove,
        canEdit: canEdit,
        rangeKeys: rangeKeys,
      ),
    };

    return Scaffold(
      key: const ValueKey('calendar-screen'),
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) => Column(
            children: [
              // On a short screen the header scrolls, so the day strip and the posts keep their room.
              ConstrainedBox(
                constraints: BoxConstraints(maxHeight: math.max(0, constraints.maxHeight - _minBodyHeight)),
                child: SingleChildScrollView(
                  primary: false,
                  child: Column(
                    children: [
                      toolbar,
                      _statusRegion(
                        context,
                        l,
                        tokens,
                        text,
                        hiddenCount: hiddenCount,
                        error: replaceOnError ? null : error,
                        visibleEmpty: visible.isEmpty && !replaceOnError,
                        loading: loading,
                        accounts: accounts,
                        platforms: platforms,
                        rangeKeys: rangeKeys,
                      ),
                    ],
                  ),
                ),
              ),
              Expanded(child: body),
            ],
          ),
        ),
      ),
    );
  }

  Widget _toolbar(
    BuildContext context,
    AppLocalizations l,
    PostitTokens tokens,
    TextTheme text, {
    required DateTime anchor,
    required DateTime today,
    required WeekdayDto firstDay,
    required List<WeekdayDto> workDays,
    required List<CampaignDto> campaigns,
    required String campaign,
  }) {
    final rtl = Directionality.of(context) == TextDirection.rtl;
    final prevIcon = rtl ? LucideIcons.chevronRight : LucideIcons.chevronLeft;
    final nextIcon = rtl ? LucideIcons.chevronLeft : LucideIcons.chevronRight;
    final prevLabel = switch (_view) {
      CalendarView.agenda => l.calendar_prev_agenda,
      CalendarView.month => l.calendar_prev_month,
      CalendarView.week => l.calendar_prev_week,
      CalendarView.workweek => l.calendar_prev_workweek,
    };
    final nextLabel = switch (_view) {
      CalendarView.agenda => l.calendar_next_agenda,
      CalendarView.month => l.calendar_next_month,
      CalendarView.week => l.calendar_next_week,
      CalendarView.workweek => l.calendar_next_workweek,
    };
    final todayInPeriod = _view == CalendarView.workweek
        ? viewDays(CalendarView.workweek, anchor, firstDay).any((day) => _sameDay(day, today))
        : () {
            final bounds = periodBounds(_view, anchor, firstDay, workDays);
            return !today.isBefore(bounds.first) && !today.isAfter(bounds.last);
          }();
    final title = _periodTitle(context, _view, anchor, firstDay, workDays);
    final viewLabel = {
      CalendarView.agenda: l.calendar_view_agenda,
      CalendarView.month: l.calendar_view_month,
      CalendarView.week: l.calendar_view_week,
      CalendarView.workweek: l.calendar_view_workweek,
    };

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Semantics(
                button: true,
                enabled: !todayInPeriod,
                child: Material(
                  color: todayInPeriod ? tokens.raised : tokens.accentSoft,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(24),
                    side: BorderSide(color: todayInPeriod ? tokens.line : tokens.accentLine),
                  ),
                  child: InkWell(
                    key: const ValueKey('calendar-today'),
                    customBorder: const StadiumBorder(),
                    onTap: todayInPeriod ? null : () => _step(0),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: 48, minWidth: 72),
                      child: Center(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 14),
                          child: Text(
                            l.calendar_today,
                            style: text.labelLarge?.copyWith(
                              color: todayInPeriod ? tokens.inkMuted : tokens.accentStrong,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: InputDecorator(
                  decoration: InputDecoration(
                    labelText: l.campaigns_select_label,
                    isDense: true,
                    contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                    border: const OutlineInputBorder(),
                  ),
                  child: DropdownButtonHideUnderline(
                    child: DropdownButton<String>(
                      key: const ValueKey('calendar-campaign'),
                      value: campaign,
                      isExpanded: true,
                      items: [
                        DropdownMenuItem(value: '', child: Text(l.calendar_campaign_all)),
                        DropdownMenuItem(value: 'none', child: Text(l.calendar_campaign_none)),
                        for (final campaign in campaigns)
                          DropdownMenuItem(value: campaign.id, child: AutoDirectionText(campaign.name)),
                      ],
                      onChanged: (value) => setState(() {
                        _campaign = value ?? '';
                        _lines.clear();
                      }),
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              IconButton(
                key: const ValueKey('calendar-prev'),
                tooltip: prevLabel,
                onPressed: () => _step(-1),
                icon: Icon(prevIcon, size: 20),
              ),
              Expanded(
                child: Text(
                  title,
                  key: const ValueKey('calendar-title'),
                  textAlign: TextAlign.center,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: text.titleMedium,
                ),
              ),
              IconButton(
                key: const ValueKey('calendar-next'),
                tooltip: nextLabel,
                onPressed: () => _step(1),
                icon: Icon(nextIcon, size: 20),
              ),
            ],
          ),
          const SizedBox(height: 2),
          Row(
            children: [
              for (final view in CalendarView.values)
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 2),
                    child: _ViewButton(
                      view: view,
                      label: viewLabel[view]!,
                      selected: _view == view,
                      onTap: () => _setView(view),
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  String _periodTitle(
    BuildContext context,
    CalendarView view,
    DateTime anchor,
    WeekdayDto firstDay,
    List<WeekdayDto> workDays,
  ) {
    final locale = Localizations.localeOf(context).toLanguageTag();
    final bounds = periodBounds(view, anchor, firstDay, workDays);
    if (view == CalendarView.month) {
      return DateFormat.yMMMM(locale).format(DateTime.utc(bounds.first.year, bounds.first.month, 1));
    }
    if (_sameDay(bounds.first, bounds.last)) return DateFormat.yMMMd(locale).format(bounds.first);
    if (bounds.first.year == bounds.last.year) {
      return '${DateFormat('MMM d', locale).format(bounds.first)} – ${DateFormat('MMM d, y', locale).format(bounds.last)}';
    }
    return '${DateFormat('MMM d, y', locale).format(bounds.first)} – ${DateFormat('MMM d, y', locale).format(bounds.last)}';
  }

  Widget _statusRegion(
    BuildContext context,
    AppLocalizations l,
    PostitTokens tokens,
    TextTheme text, {
    required int hiddenCount,
    required AsyncValue<List<CalendarItemDto>>? error,
    required bool visibleEmpty,
    required bool loading,
    required List<AccountDto> accounts,
    required List<AgentDescriptor> platforms,
    required List<CalendarRangeKey> rangeKeys,
  }) {
    final showEmpty =
        visibleEmpty && !loading && error == null && _view != CalendarView.agenda && _view != CalendarView.month;
    return Semantics(
      liveRegion: true,
      container: true,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (hiddenCount > 0)
              Container(
                key: const ValueKey('calendar-hidden-banner'),
                margin: const EdgeInsets.only(bottom: 8),
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: tokens.raised,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: tokens.line),
                ),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(l.calendar_hidden_posts(hiddenCount)),
                    OutlinedButton(
                      key: const ValueKey('calendar-show-week'),
                      onPressed: () => _setView(CalendarView.week),
                      child: Text(l.calendar_show_full_week),
                    ),
                  ],
                ),
              ),
            if (error != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        messageFor(context, error.error!),
                        style: text.bodySmall?.copyWith(color: tokens.danger),
                      ),
                    ),
                    TextButton(onPressed: () => _invalidateRanges(rangeKeys), child: Text(l.action_retry)),
                  ],
                ),
              ),
            if (showEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(l.calendar_empty, style: text.bodySmall?.copyWith(color: tokens.inkMuted)),
              ),
            if (_lines.isNotEmpty)
              Container(
                key: const ValueKey('calendar-lines'),
                margin: const EdgeInsets.only(bottom: 8),
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: tokens.raised,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: tokens.line),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final line in _lines)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 2),
                        child: Wrap(
                          spacing: 4,
                          runSpacing: 4,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            AutoDirectionText(
                              '${line.post}:',
                              style: text.bodySmall?.copyWith(fontWeight: FontWeight.w600),
                            ),
                            if (line.violations case final violations?)
                              ViolationList(violations: violations, accounts: accounts, platforms: platforms)
                            else if (line.message case final message?)
                              Text(message, style: text.bodySmall),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _viewBody(
    BuildContext context,
    AppLocalizations l,
    PostitTokens tokens,
    TextTheme text, {
    required DateTime anchor,
    required DateTime today,
    required DateTime now,
    required String zone,
    required WeekdayDto firstDay,
    required List<WeekdayDto> workDays,
    required List<CalendarDayItem> visible,
    required bool canMove,
    required bool canEdit,
    required List<CalendarRangeKey> rangeKeys,
  }) {
    final eventsByDay = <DateTime, List<CalendarDayItem>>{};
    for (final entry in visible) {
      final day = dayInZone(entry.item.scheduledAt, zone);
      eventsByDay.putIfAbsent(day, () => []).add(entry);
    }
    switch (_view) {
      case CalendarView.agenda:
        return _agendaView(context, l, text, visible, eventsByDay, zone, rangeKeys);
      case CalendarView.month:
        return _monthView(
          context,
          l,
          text,
          anchor: anchor,
          today: today,
          now: now,
          zone: zone,
          firstDay: firstDay,
          eventsByDay: eventsByDay,
          canMove: canMove,
          canEdit: canEdit,
          rangeKeys: rangeKeys,
        );
      case CalendarView.week:
        return _weekView(
          context,
          l,
          text,
          anchor: anchor,
          today: today,
          now: now,
          zone: zone,
          firstDay: firstDay,
          eventsByDay: eventsByDay,
          canMove: canMove,
          canEdit: canEdit,
          rangeKeys: rangeKeys,
        );
      case CalendarView.workweek:
        final weekDates = viewDays(CalendarView.workweek, anchor, firstDay);
        final byWeekday = <String, DateTime>{for (final day in weekDates) _weekdayOf(day).toJson(): day};
        final workDates = <DateTime>[];
        for (final weekday in orderedWorkDays(firstDay, workDays)) {
          final day = byWeekday[weekday.toJson()];
          if (day != null) workDates.add(day);
        }
        return _workWeekView(
          context,
          l,
          tokens,
          text,
          today: today,
          now: now,
          zone: zone,
          workDates: workDates,
          eventsByDay: eventsByDay,
          canMove: canMove,
          canEdit: canEdit,
          rangeKeys: rangeKeys,
        );
    }
  }

  Widget _agendaView(
    BuildContext context,
    AppLocalizations l,
    TextTheme text,
    List<CalendarDayItem> visible,
    Map<DateTime, List<CalendarDayItem>> eventsByDay,
    String zone,
    List<CalendarRangeKey> rangeKeys,
  ) {
    final days = eventsByDay.keys.toList()..sort();
    return RefreshIndicator(
      onRefresh: () => _refresh(rangeKeys),
      child: ListView(
        key: const ValueKey('calendar-list'),
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 24),
        children: [
          if (visible.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 24),
              child: Center(child: Text(l.calendar_empty, style: text.bodySmall)),
            ),
          for (final day in days)
            Container(
              key: ValueKey('calendar-section-${ymd(day)}'),
              padding: const EdgeInsets.only(bottom: 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    child: Text(
                      _dayLabel(context, day),
                      key: ValueKey('calendar-header-${ymd(day)}'),
                      style: text.titleSmall,
                    ),
                  ),
                  for (final entry in eventsByDay[day]!)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 6),
                      child: CalendarPostCard(
                        key: ValueKey('calendar-post-${entry.item.jobId}'),
                        entry: entry,
                        zone: zone,
                        canMove: false,
                        onTap: () => _openDetails(entry),
                      ),
                    ),
                ],
              ),
            ),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: OutlinedButton(
              key: const ValueKey('calendar-show-more'),
              onPressed: () => setState(() => _chunks++),
              child: Text(l.calendar_show_more),
            ),
          ),
        ],
      ),
    );
  }

  String _dayLabel(BuildContext context, DateTime day) =>
      DateFormat('EEE, MMM d', Localizations.localeOf(context).toLanguageTag()).format(day);

  Widget _monthView(
    BuildContext context,
    AppLocalizations l,
    TextTheme text, {
    required DateTime anchor,
    required DateTime today,
    required DateTime now,
    required String zone,
    required WeekdayDto firstDay,
    required Map<DateTime, List<CalendarDayItem>> eventsByDay,
    required bool canMove,
    required bool canEdit,
    required List<CalendarRangeKey> rangeKeys,
  }) {
    final selected = plainDay(_selectedDay ?? anchor);
    final selectedItems = eventsByDay[selected] ?? const <CalendarDayItem>[];
    final slot = slotTimeForDay(selected, zone, now);
    final grid = _calendar(
      context,
      key: const ValueKey('calendar-month-grid'),
      format: CalendarFormat.month,
      anchor: anchor,
      today: today,
      selected: selected,
      firstDay: firstDay,
      eventsByDay: eventsByDay,
      canMove: canMove,
      monthView: true,
    );
    final list = RefreshIndicator(
      onRefresh: () => _refresh(rangeKeys),
      child: ListView(
        key: const ValueKey('calendar-selected-list'),
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 24),
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Text(_dayLabel(context, selected), style: text.titleSmall),
          ),
          if (selectedItems.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Text(l.calendar_empty, style: text.bodySmall),
            ),
          for (final entry in selectedItems)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: CalendarPostCard(
                key: ValueKey('calendar-post-${entry.item.jobId}'),
                entry: entry,
                zone: zone,
                canMove: canMove,
                onTap: () => _openDetails(entry),
              ),
            ),
          if (canEdit && slot != null)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: OutlinedButton(
                  key: ValueKey('calendar-slot-${ymd(selected)}'),
                  onPressed: () => _openSlot(slot),
                  child: Text(l.calendar_new_post),
                ),
              ),
            ),
        ],
      ),
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxHeight < 6 * 48 + 160) {
          return Row(
            children: [
              Expanded(child: SingleChildScrollView(child: grid)),
              const VerticalDivider(width: 1),
              Expanded(child: list),
            ],
          );
        }
        return Column(
          children: [
            grid,
            Expanded(child: list),
          ],
        );
      },
    );
  }

  Widget _weekView(
    BuildContext context,
    AppLocalizations l,
    TextTheme text, {
    required DateTime anchor,
    required DateTime today,
    required DateTime now,
    required String zone,
    required WeekdayDto firstDay,
    required Map<DateTime, List<CalendarDayItem>> eventsByDay,
    required bool canMove,
    required bool canEdit,
    required List<CalendarRangeKey> rangeKeys,
  }) {
    final selected = plainDay(_selectedDay ?? anchor);
    final tokens = context.tokens;
    final weekDays = viewDays(CalendarView.week, anchor, firstDay);
    final grid = _calendar(
      context,
      key: const ValueKey('calendar-week-grid'),
      format: CalendarFormat.week,
      anchor: anchor,
      today: today,
      selected: selected,
      firstDay: firstDay,
      eventsByDay: eventsByDay,
      canMove: canMove,
      monthView: false,
    );
    return Column(
      children: [
        grid,
        Expanded(
          child: RefreshIndicator(
            onRefresh: () => _refresh(rangeKeys),
            child: ListView(
              key: const ValueKey('calendar-list'),
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 24),
              children: [
                for (final day in weekDays)
                  _daySection(
                    context,
                    l,
                    tokens,
                    text,
                    day: day,
                    items: eventsByDay[plainDay(day)] ?? const [],
                    zone: zone,
                    now: now,
                    canMove: canMove,
                    canEdit: canEdit,
                    dropOnHeader: true,
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _workWeekView(
    BuildContext context,
    AppLocalizations l,
    PostitTokens tokens,
    TextTheme text, {
    required DateTime today,
    required DateTime now,
    required String zone,
    required List<DateTime> workDates,
    required Map<DateTime, List<CalendarDayItem>> eventsByDay,
    required bool canMove,
    required bool canEdit,
    required List<CalendarRangeKey> rangeKeys,
  }) {
    final lang = Localizations.localeOf(context).toLanguageTag();
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 4, 8, 4),
          child: Row(
            children: [
              for (final day in workDates)
                Expanded(
                  child: _dropZone(
                    context,
                    key: ValueKey('calendar-day-${ymd(day)}'),
                    canMove: canMove,
                    onAccept: (item) => _onDrop(item, plainDay(day)),
                    child: Container(
                      height: 48,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: tokens.surface,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: _sameDay(day, today) ? tokens.accentStrong : tokens.line),
                      ),
                      child: Text(
                        '${DateFormat.E(lang).format(day)} ${day.day}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: text.labelSmall,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
        Expanded(
          child: RefreshIndicator(
            onRefresh: () => _refresh(rangeKeys),
            child: ListView(
              key: const ValueKey('calendar-list'),
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 24),
              children: [
                for (final day in workDates)
                  _daySection(
                    context,
                    l,
                    tokens,
                    text,
                    day: day,
                    items: eventsByDay[plainDay(day)] ?? const [],
                    zone: zone,
                    now: now,
                    canMove: canMove,
                    canEdit: canEdit,
                    dropOnHeader: false,
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _daySection(
    BuildContext context,
    AppLocalizations l,
    PostitTokens tokens,
    TextTheme text, {
    required DateTime day,
    required List<CalendarDayItem> items,
    required String zone,
    required DateTime now,
    required bool canMove,
    required bool canEdit,
    required bool dropOnHeader,
  }) {
    final slot = slotTimeForDay(day, zone, now);
    final date = ymd(day);
    Widget header = Row(
      children: [
        Expanded(child: Text(_dayLabel(context, day), style: text.titleSmall)),
        if (canEdit && slot != null)
          OutlinedButton(
            key: ValueKey('calendar-slot-$date'),
            onPressed: () => _openSlot(slot),
            child: Text(l.calendar_new_post),
          ),
      ],
    );
    if (dropOnHeader) {
      header = _dropZone(
        context,
        key: ValueKey('calendar-day-$date'),
        canMove: canMove,
        onAccept: (item) => _onDrop(item, plainDay(day)),
        child: Padding(padding: const EdgeInsets.symmetric(vertical: 4), child: header),
      );
    } else {
      header = Padding(padding: const EdgeInsets.symmetric(vertical: 4), child: header);
    }
    return Container(
      key: ValueKey('calendar-section-$date'),
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
      decoration: BoxDecoration(
        color: tokens.surface,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: tokens.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          header,
          for (final entry in items)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: CalendarPostCard(
                key: ValueKey('calendar-post-${entry.item.jobId}'),
                entry: entry,
                zone: zone,
                canMove: canMove,
                onTap: () => _openDetails(entry),
              ),
            ),
        ],
      ),
    );
  }

  Widget _dropZone(
    BuildContext context, {
    required Key key,
    required bool canMove,
    required void Function(CalendarItemDto item) onAccept,
    required Widget child,
  }) {
    if (!canMove) return KeyedSubtree(key: key, child: child);
    return DragTarget<CalendarItemDto>(
      key: key,
      onWillAcceptWithDetails: (_) => true,
      onAcceptWithDetails: (details) => onAccept(details.data),
      builder: (context, candidate, rejected) => _dropHighlight(context, candidate.isNotEmpty, child),
    );
  }

  Widget _dropHighlight(BuildContext context, bool active, Widget child) {
    if (!active) return child;
    final tokens = context.tokens;
    return Stack(
      fit: StackFit.passthrough,
      children: [
        child,
        Positioned.fill(
          child: IgnorePointer(
            child: DecoratedBox(
              key: const ValueKey('calendar-drop-highlight'),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(8),
                color: tokens.accent.withValues(alpha: 0.16),
                border: Border.all(color: tokens.accent, width: 2),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _calendar(
    BuildContext context, {
    required Key key,
    required CalendarFormat format,
    required DateTime anchor,
    required DateTime today,
    required DateTime selected,
    required WeekdayDto firstDay,
    required Map<DateTime, List<CalendarDayItem>> eventsByDay,
    required bool canMove,
    required bool monthView,
  }) {
    final lang = Localizations.localeOf(context).toLanguageTag();
    final text = Theme.of(context).textTheme;
    final tokens = context.tokens;
    final calendar = TableCalendar<CalendarDayItem>(
      key: key,
      locale: lang,
      firstDay: DateTime.utc(2020),
      lastDay: DateTime.utc(2100, 12, 31),
      currentDay: today,
      focusedDay: anchor,
      availableGestures: AvailableGestures.none,
      pageAnimationEnabled: !MediaQuery.disableAnimationsOf(context),
      headerVisible: false,
      calendarFormat: format,
      sixWeekMonthsEnforced: format == CalendarFormat.month,
      startingDayOfWeek: _startingDay(firstDay),
      rowHeight: 48,
      daysOfWeekHeight: 24,
      selectedDayPredicate: (day) => _sameDay(day, selected),
      onDaySelected: (day, focused) => setState(() => _selectedDay = plainDay(day)),
      calendarBuilders: CalendarBuilders<CalendarDayItem>(
        prioritizedBuilder: (context, day, focused) =>
            _dayCell(context, day, anchor, eventsByDay, selected, today, canMove, monthView),
        dowBuilder: (context, day) => Center(
          child: ExcludeSemantics(
            child: Text(DateFormat.E(lang).format(day), style: text.labelSmall?.copyWith(color: tokens.inkMuted)),
          ),
        ),
      ),
    );
    // The rows are 48px high so that six weeks stay on screen; larger text would not fit in them.
    return MediaQuery.withClampedTextScaling(maxScaleFactor: 1.5, child: calendar);
  }

  Widget _dayCell(
    BuildContext context,
    DateTime day,
    DateTime anchor,
    Map<DateTime, List<CalendarDayItem>> eventsByDay,
    DateTime selected,
    DateTime today,
    bool canMove,
    bool monthView,
  ) {
    final tokens = context.tokens;
    final text = Theme.of(context).textTheme;
    final plain = plainDay(day);
    final events = eventsByDay[plain] ?? const <CalendarDayItem>[];
    final isSelected = _sameDay(day, selected);
    final isToday = _sameDay(day, today);
    final isOutside = monthView && day.month != anchor.month;
    final content = Container(
      // The grid lays cells out loosely, so without a width the background shrinks to the number.
      width: double.infinity,
      margin: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        color: isSelected ? tokens.accent : tokens.surface,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: isSelected
              ? tokens.accent
              : isToday
              ? tokens.accentStrong
              : tokens.line,
        ),
      ),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Text(
            '${day.day}',
            style: text.labelMedium?.copyWith(
              color: isSelected
                  ? tokens.onAccent
                  : isOutside
                  ? tokens.inkFaint
                  : tokens.ink,
            ),
          ),
          const SizedBox(height: 2),
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final entry in events.take(3))
                  Container(
                    width: 5,
                    height: 5,
                    margin: const EdgeInsets.symmetric(horizontal: 1),
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: isSelected
                          ? tokens.onAccent
                          : parseCampaignColor(entry.item.campaignColor) ?? tokens.accentStrong,
                    ),
                  ),
                if (events.length > 3)
                  Text(
                    AppLocalizations.of(context).calendar_more_posts(events.length - 3),
                    style: text.labelSmall?.copyWith(
                      fontSize: 8,
                      color: isSelected ? tokens.onAccent : tokens.inkMuted,
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
    final cellKey = ValueKey('calendar-grid-day-${ymd(day)}');
    if (!canMove) return KeyedSubtree(key: cellKey, child: content);
    return DragTarget<CalendarItemDto>(
      key: cellKey,
      onWillAcceptWithDetails: (_) => true,
      onAcceptWithDetails: (details) => _onDrop(details.data, plain),
      builder: (context, candidate, rejected) => _dropHighlight(context, candidate.isNotEmpty, content),
    );
  }
}

class _ViewButton extends StatelessWidget {
  const _ViewButton({required this.view, required this.label, required this.selected, required this.onTap});
  final CalendarView view;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final text = Theme.of(context).textTheme;
    return Semantics(
      button: true,
      selected: selected,
      child: InkWell(
        key: ValueKey('calendar-view-${view.name}'),
        borderRadius: BorderRadius.circular(8),
        onTap: onTap,
        child: Container(
          height: 48,
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: 4),
          decoration: BoxDecoration(
            color: selected ? tokens.accent : tokens.surface,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: selected ? tokens.accent : tokens.line),
          ),
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: text.labelMedium?.copyWith(
              color: selected ? tokens.onAccent : tokens.ink,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ),
    );
  }
}
