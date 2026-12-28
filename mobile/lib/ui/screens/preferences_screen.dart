import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/calendar_week.dart';
import 'package:postit/state/locale.dart';
import 'package:postit/state/user_preferences.dart';
import 'package:postit/ui/errors/messages.dart';
import 'package:postit/ui/theme/tokens.dart';
import 'package:postit/ui/widgets/language_switch.dart';
import 'package:postit/ui/widgets/theme_control.dart';
import 'package:timezone/timezone.dart' as tz;

String _weekdayLabel(AppLocalizations l, WeekdayDto day) => switch (day) {
  WeekdayDto.monday => l.weekday_monday,
  WeekdayDto.tuesday => l.weekday_tuesday,
  WeekdayDto.wednesday => l.weekday_wednesday,
  WeekdayDto.thursday => l.weekday_thursday,
  WeekdayDto.friday => l.weekday_friday,
  WeekdayDto.saturday => l.weekday_saturday,
  WeekdayDto.sunday => l.weekday_sunday,
  _ => day.toJson(),
};

String _kindLabel(AppLocalizations l, NotificationKind kind) => switch (kind) {
  NotificationKind.deliveryDeadLettered => l.notification_kind_delivery_dead_lettered,
  NotificationKind.deliveryFailed => l.notification_kind_delivery_failed,
  NotificationKind.deliveryOutcomeUnknown => l.notification_kind_delivery_outcome_unknown,
  NotificationKind.deliveryParked => l.notification_kind_delivery_parked,
  NotificationKind.smallerCopyQuestion => l.notification_kind_smaller_copy_question,
  NotificationKind.deliveryStale => l.notification_kind_delivery_stale,
  NotificationKind.jobPartial => l.notification_kind_job_partial,
  NotificationKind.accountNeedsReconnect => l.notification_kind_account_needs_reconnect,
  NotificationKind.accountRevokedByPlatform => l.notification_kind_account_revoked_by_platform,
  NotificationKind.reconnectByPassed => l.notification_kind_reconnect_by_passed,
  NotificationKind.recurrenceSkipped => l.notification_kind_recurrence_skipped,
  NotificationKind.deliveryPublished => l.notification_kind_delivery_published,
  NotificationKind.reconnectReminder => l.notification_kind_reconnect_reminder,
  NotificationKind.delegationChanged => l.notification_kind_delegation_changed,
  NotificationKind.newComments => l.notification_kind_new_comments,
  NotificationKind.userPending => l.notification_kind_user_pending,
  _ => kind.toJson(),
};

List<WeekdayDto> _orderedDays(Iterable<WeekdayDto> days) {
  final wanted = {for (final day in days) day.toJson()};
  return [
    for (final day in weekdaysMondayFirst)
      if (wanted.contains(day.toJson())) day,
  ];
}

String _describeDays(AppLocalizations l, List<WeekdayDto> days) {
  final ordered = _orderedDays(days);
  if (ordered.length == 5 &&
      ordered[0] == WeekdayDto.monday &&
      ordered[1] == WeekdayDto.tuesday &&
      ordered[2] == WeekdayDto.wednesday &&
      ordered[3] == WeekdayDto.thursday &&
      ordered[4] == WeekdayDto.friday) {
    return l.preferences_work_days_range(l.weekday_monday, l.weekday_friday);
  }
  return ordered.map((day) => _weekdayLabel(l, day)).join(', ');
}

class PreferencesScreen extends ConsumerStatefulWidget {
  const PreferencesScreen({super.key});

  @override
  ConsumerState<PreferencesScreen> createState() => _PreferencesScreenState();
}

class _PreferencesScreenState extends ConsumerState<PreferencesScreen> {
  String? _error;
  bool _choosingWorkDays = false;

  Future<void> _run(Future<void> Function() action) async {
    setState(() => _error = null);
    try {
      await action();
    } on Object catch (e) {
      if (mounted) setState(() => _error = messageFor(context, e));
    }
  }

  Future<void> _pickZone(String current) async {
    final selected = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      builder: (_) => _ZonePickerSheet(selected: current),
    );
    if (selected == null || !mounted || selected == current) return;
    await _run(() => ref.read(userPreferencesProvider.notifier).updateTimezone(selected));
  }

  Future<void> _toggleWorkDay(WeekdayDto day, List<WeekdayDto> effective, bool on) async {
    final wanted = {for (final d in effective) d.toJson()};
    if (on) {
      wanted.add(day.toJson());
    } else {
      if (wanted.length <= 1) return;
      wanted.remove(day.toJson());
    }
    final next = _orderedDays([
      for (final d in weekdaysMondayFirst)
        if (wanted.contains(d.toJson())) d,
    ]);
    await _run(() => ref.read(userPreferencesProvider.notifier).updateWorkDays(next));
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final prefs = ref.watch(userPreferencesProvider);
    return Scaffold(
      appBar: AppBar(title: Text(l.preferences_title)),
      body: switch (prefs) {
        AsyncData(:final value) => _content(context, l, value),
        AsyncError(:final error) => Center(
          child: Padding(padding: const EdgeInsets.all(24), child: Text(messageFor(context, error))),
        ),
        _ => const Center(child: CircularProgressIndicator()),
      },
    );
  }

  Widget _content(BuildContext context, AppLocalizations l, PreferencesDto prefs) {
    final text = Theme.of(context).textTheme;
    final colors = context.tokens;
    final autoWeek = automaticWeek(ref.watch(deviceWeekLocaleProvider));
    final savedWorkDays = prefs.workDays == null ? null : _orderedDays(prefs.workDays!);
    final showWorkDays = savedWorkDays != null || _choosingWorkDays;
    final effectiveWorkDays = savedWorkDays ?? _orderedDays(autoWeek.workDays);
    final firstDayValue = prefs.weekStartsOn?.toJson() ?? 'auto';

    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Text(_error!, style: TextStyle(color: colors.danger)),
            ),
          Text(l.preferences_appearance_title, style: text.headlineSmall),
          const SizedBox(height: 8),
          Text(l.profile_theme, style: text.labelSmall),
          const SizedBox(height: 8),
          const ThemeControl(),
          if (AppLocale.multilingual) ...[
            const SizedBox(height: 16),
            Text(l.language_label, style: text.labelSmall),
            const SizedBox(height: 8),
            const LanguageSwitch(persist: true),
          ],
          const SizedBox(height: 24),
          Card(
            child: ListTile(
              key: const ValueKey('zone-picker'),
              title: Text(l.preferences_timezone_title),
              subtitle: Text(l.preferences_timezone_hint),
              trailing: Text(ref.watch(zoneProvider), style: text.labelSmall, textDirection: TextDirection.ltr),
              onTap: () => _pickZone(ref.read(zoneProvider)),
            ),
          ),
          const SizedBox(height: 24),
          Text(l.preferences_calendar_title, style: text.headlineSmall),
          const SizedBox(height: 4),
          Text(l.preferences_calendar_hint, style: text.bodySmall),
          const SizedBox(height: 16),
          Text(l.preferences_first_day_label, style: text.labelSmall),
          const SizedBox(height: 6),
          DropdownButton<String>(
            key: const ValueKey('first-day-dropdown'),
            value: firstDayValue,
            isExpanded: true,
            items: [
              DropdownMenuItem(
                value: 'auto',
                child: Text(l.preferences_first_day_auto(_weekdayLabel(l, autoWeek.firstDay))),
              ),
              for (final day in weekdaysMondayFirst)
                DropdownMenuItem(value: day.toJson(), child: Text(_weekdayLabel(l, day))),
            ],
            onChanged: (value) => _run(
              () => ref
                  .read(userPreferencesProvider.notifier)
                  .updateWeekStartsOn(value == null || value == 'auto' ? null : WeekdayDto.fromJson(value)),
            ),
          ),
          const SizedBox(height: 16),
          Text(l.preferences_work_days_label, style: text.labelSmall),
          const SizedBox(height: 6),
          DropdownButton<String>(
            key: const ValueKey('work-days-mode'),
            value: showWorkDays ? 'choose' : 'auto',
            isExpanded: true,
            items: [
              DropdownMenuItem(
                value: 'auto',
                child: Text(l.preferences_work_days_auto(_describeDays(l, autoWeek.workDays))),
              ),
              DropdownMenuItem(value: 'choose', child: Text(l.preferences_work_days_choose)),
            ],
            onChanged: (value) {
              if (value == 'choose') {
                if (!showWorkDays) setState(() => _choosingWorkDays = true);
                return;
              }
              if (value == 'auto') {
                setState(() => _choosingWorkDays = false);
                if (savedWorkDays != null) {
                  _run(() => ref.read(userPreferencesProvider.notifier).updateWorkDays(null));
                }
              }
            },
          ),
          if (showWorkDays)
            for (final day in weekdaysMondayFirst)
              Builder(
                builder: (context) {
                  final checked = effectiveWorkDays.contains(day);
                  final last = checked && effectiveWorkDays.length == 1;
                  return CheckboxListTile(
                    key: ValueKey('work-day-${day.toJson()}'),
                    value: checked,
                    onChanged: last ? null : (on) => _toggleWorkDay(day, effectiveWorkDays, on ?? false),
                    title: Text(_weekdayLabel(l, day)),
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                    dense: true,
                  );
                },
              ),
          const SizedBox(height: 24),
          Text(l.preferences_notifications_title, style: text.headlineSmall),
          const SizedBox(height: 4),
          Text(l.preferences_notifications_intro, style: text.bodySmall),
          const SizedBox(height: 8),
          SwitchListTile(
            key: const ValueKey('email-notifications'),
            contentPadding: EdgeInsets.zero,
            title: Text(l.preferences_email_label),
            subtitle: Text(l.preferences_email_hint),
            value: prefs.emailNotifications,
            onChanged: (on) => _run(() => ref.read(userPreferencesProvider.notifier).updateEmailNotifications(on)),
          ),
          SwitchListTile(
            key: const ValueKey('comment-digest'),
            contentPadding: EdgeInsets.zero,
            title: Text(l.preferences_digest_label),
            subtitle: Text(l.preferences_digest_hint),
            value: prefs.commentDigest,
            onChanged: (on) => _run(() => ref.read(userPreferencesProvider.notifier).updateCommentDigest(on)),
          ),
          const SizedBox(height: 16),
          Text(l.preferences_kinds_heading, style: text.labelSmall),
          const SizedBox(height: 8),
          for (final item in prefs.switches) _kindCard(context, l, item),
        ],
      ),
    );
  }

  Widget _kindCard(BuildContext context, AppLocalizations l, KindSwitchDto item) {
    final key = item.kind.toJson();
    final text = Theme.of(context).textTheme;
    return Card(
      key: ValueKey('kind-$key'),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(_kindLabel(l, item.kind), style: text.titleMedium),
            Row(
              children: [
                Expanded(
                  child: SwitchListTile(
                    key: ValueKey('switch-push-$key'),
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    title: Text(l.preferences_push),
                    value: item.push,
                    onChanged: (on) =>
                        _run(() => ref.read(userPreferencesProvider.notifier).updateSwitch(item.kind, push: on)),
                  ),
                ),
                if (item.email != null)
                  Expanded(
                    child: SwitchListTile(
                      key: ValueKey('switch-email-$key'),
                      contentPadding: EdgeInsets.zero,
                      dense: true,
                      title: Text(l.preferences_email),
                      value: item.email!,
                      onChanged: (on) =>
                          _run(() => ref.read(userPreferencesProvider.notifier).updateSwitch(item.kind, email: on)),
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _ZonePickerSheet extends StatefulWidget {
  const _ZonePickerSheet({required this.selected});
  final String selected;

  @override
  State<_ZonePickerSheet> createState() => _ZonePickerSheetState();
}

class _ZonePickerSheetState extends State<_ZonePickerSheet> {
  final _controller = TextEditingController();
  late final List<String> _zones;
  String _query = '';

  @override
  void initState() {
    super.initState();
    ensureTimeZonesInitialized();
    final names = tz.timeZoneDatabase.locations.keys.toSet()..add(defaultZone);
    _zones = names.toList()..sort();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final q = _query.trim().toLowerCase();
    final filtered = q.isEmpty
        ? _zones
        : [
            for (final z in _zones)
              if (z.toLowerCase().contains(q)) z,
          ];
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SafeArea(
        top: false,
        child: SizedBox(
          height: MediaQuery.sizeOf(context).height * 0.75,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
                child: TextField(
                  key: const ValueKey('zone-search'),
                  controller: _controller,
                  decoration: InputDecoration(labelText: l.preferences_timezone_search),
                  onChanged: (value) => setState(() => _query = value),
                ),
              ),
              Expanded(
                child: filtered.isEmpty
                    ? Center(child: Text(l.preferences_timezone_none))
                    : ListView.builder(
                        itemCount: filtered.length,
                        itemBuilder: (context, i) {
                          final zone = filtered[i];
                          return ListTile(
                            title: Text(zone, textDirection: TextDirection.ltr),
                            trailing: zone == widget.selected ? const Icon(Icons.check) : null,
                            onTap: () => Navigator.of(context).pop(zone),
                          );
                        },
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
