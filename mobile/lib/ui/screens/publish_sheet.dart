import 'dart:async';
import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/http/api_error.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/accounts.dart';
import 'package:postit/state/composer.dart';
import 'package:postit/state/platforms.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/publish_options.dart';
import 'package:postit/state/publishing.dart';
import 'package:postit/state/user_preferences.dart';
import 'package:postit/state/validation.dart';
import 'package:postit/state/workspace.dart';
import 'package:postit/ui/calendar/calendar_math.dart';
import 'package:postit/ui/errors/messages.dart';
import 'package:postit/ui/format.dart';
import 'package:postit/ui/i18n/agent_text.dart';
import 'package:postit/ui/theme/tokens.dart';
import 'package:postit/ui/widgets/auto_text.dart';
import 'package:postit/ui/widgets/notice_list.dart';
import 'package:postit/ui/widgets/platform_badge.dart';
import 'package:postit/ui/widgets/schedule_input.dart';
import 'package:postit/ui/widgets/schema_parser.dart';
import 'package:postit/ui/widgets/violation_list.dart';

String publishFormatLabel(AppLocalizations l, FormatId? format) {
  if (format == null) return '';
  return switch (format) {
    FormatId.text => l.publish_format_text,
    FormatId.link => l.publish_format_link,
    FormatId.image => l.publish_format_image,
    FormatId.carousel => l.publish_format_carousel,
    FormatId.video => l.publish_format_video,
    FormatId.shortVideo => l.publish_format_short_video,
    FormatId.story => l.publish_format_story,
    FormatId.reel => l.publish_format_reel,
    FormatId.htmlEmail => l.publish_format_html_email,
    _ => format.toJson(),
  };
}

List<SmallerCopyDto> smallerCopiesShown(List<AccountDto> chosen, ValidationDto? result) {
  final photos = <SmallerCopyDto>[];
  if (result == null) return photos;
  for (final account in chosen) {
    TargetReportDto? report;
    for (final target in result.targets) {
      if (target.accountId == account.id) {
        report = target;
        break;
      }
    }
    final seen = <String>{};
    for (final notice in report?.notices ?? const <PostNotice>[]) {
      if (notice.code != NoticeCode.imageWillShrink) continue;
      final media = notice.params?.additionalProperties['media_id'];
      if (media is String && seen.add(media)) {
        photos.add(SmallerCopyDto(accountId: account.id, mediaId: media));
      }
    }
  }
  return photos;
}

bool _nativeCapable(AgentDescriptor? platform) =>
    platform != null &&
    platform.nativeSchedule != null &&
    platform.capabilities.any((capability) => capability.toJson() == 'native_scheduler');

Future<PublishJobDto?> showPublishSheet(
  BuildContext context, {
  required ComposerSessionController controller,
  required void Function(PublishJobDto) onPublished,
  ScheduleLocal? initialAt,
}) => showModalBottomSheet<PublishJobDto>(
  context: context,
  isScrollControlled: true,
  useSafeArea: true,
  builder: (_) => _PublishSheet(controller: controller, onPublished: onPublished, initialAt: initialAt),
);

class _PublishSheet extends ConsumerStatefulWidget {
  const _PublishSheet({required this.controller, required this.onPublished, this.initialAt});
  final ComposerSessionController controller;
  final void Function(PublishJobDto) onPublished;
  final ScheduleLocal? initialAt;

  @override
  ConsumerState<_PublishSheet> createState() => _PublishSheetState();
}

class _PublishSheetState extends ConsumerState<_PublishSheet> {
  final _unticked = <String>[];
  bool _later = false;
  ScheduleValue? _at;

  @override
  void initState() {
    super.initState();
    final initial = widget.initialAt;
    if (initial != null && !isPastWallTime(initial, ref.read(clockProvider)())) {
      _later = true;
      _at = initial;
    }
  }

  bool _native = false;
  bool? _dryRun;
  bool _confirmed = false;
  String? _confirmKey;
  bool _submitting = false;
  String? _problemMessage;
  List<Violation>? _problemViolations;
  bool _problemLocked = false;

  ValidationDto? _result;
  String? _resultCheckKey;
  String? _resultEtag;
  bool _checking = false;
  Object? _checkError;
  String? _scheduledCheckKey;
  bool _didInitialCheck = false;
  int _timerEpoch = 0;
  int _latestCheck = 0;
  ScheduleCancel? _cancelTimer;
  DateTime? _pausedUntil;
  int _pausedSeconds = 0;

  String? _currentCheckKey;

  @override
  void dispose() {
    _timerEpoch++;
    _latestCheck++;
    _cancelTimer?.call();
    super.dispose();
  }

  void _clearCheck() {
    _scheduledCheckKey = null;
    _currentCheckKey = null;
    _timerEpoch++;
    _cancelTimer?.call();
    _cancelTimer = null;
  }

  void _scheduleCheck({required String checkKey, required Map<String, Object?> body, required String etag}) {
    _currentCheckKey = checkKey;
    if (_scheduledCheckKey == checkKey) return;
    _scheduledCheckKey = checkKey;
    _timerEpoch++;
    _cancelTimer?.call();
    _cancelTimer = null;
    final immediate = !_didInitialCheck;
    if (immediate) _didInitialCheck = true;
    final now = ref.read(clockProvider)();
    var wait = immediate ? Duration.zero : validationRecheckDelay;
    final paused = _pausedUntil;
    if (!immediate && paused != null && paused.isAfter(now)) {
      final remaining = paused.difference(now);
      if (remaining > wait) wait = remaining;
    }
    final epoch = _timerEpoch;
    if (wait == Duration.zero) {
      Future.microtask(() {
        if (!mounted || epoch != _timerEpoch) return;
        _runCheck(checkKey, body, etag);
      });
      return;
    }
    _cancelTimer = ref.read(validationSchedulerProvider)(wait, () {
      if (!mounted || epoch != _timerEpoch) return;
      _cancelTimer = null;
      final current = ref.read(clockProvider)();
      if (_pausedUntil != null && !_pausedUntil!.isAfter(current)) {
        _pausedUntil = null;
        setState(() => _pausedSeconds = 0);
      }
      _runCheck(checkKey, body, etag);
    });
  }

  void _scheduleAfterPause(String checkKey, Map<String, Object?> body, String etag, Duration pause) {
    _timerEpoch++;
    _cancelTimer?.call();
    _cancelTimer = null;
    final epoch = _timerEpoch;
    _cancelTimer = ref.read(validationSchedulerProvider)(pause, () {
      if (!mounted || epoch != _timerEpoch) return;
      _cancelTimer = null;
      _pausedUntil = null;
      if (mounted) setState(() => _pausedSeconds = 0);
      _runCheck(checkKey, body, etag);
    });
  }

  Future<void> _runCheck(String checkKey, Map<String, Object?> body, String etag) async {
    if (!mounted) return;
    final postId = ref.read(composerSessionProvider(widget.controller.token)).state.postId;
    if (postId == null) return;
    setState(() {
      _checking = true;
      _checkError = null;
    });
    final mine = ++_latestCheck;
    try {
      final result = await ref.read(postsRepositoryProvider).validatePost(postId, body);
      if (!mounted || mine != _latestCheck) return;
      setState(() {
        _checking = false;
        _result = result;
        _resultCheckKey = checkKey;
        _resultEtag = etag;
      });
    } on ApiError catch (e) {
      if (!mounted || mine != _latestCheck) return;
      if (e.status == 429) {
        final retryAfter = e.retryAfter ?? const Duration(seconds: 1);
        final seconds = (retryAfter.inMilliseconds / 1000).ceil();
        _pausedUntil = ref.read(clockProvider)().add(retryAfter);
        setState(() {
          _checking = false;
          _checkError = null;
          _pausedSeconds = seconds;
        });
        _scheduleAfterPause(checkKey, body, etag, retryAfter);
      } else {
        setState(() {
          _checking = false;
          _checkError = e;
          _resultCheckKey = null;
        });
      }
    } on Object catch (e) {
      if (!mounted || mine != _latestCheck) return;
      setState(() {
        _checking = false;
        _checkError = e;
        _resultCheckKey = null;
      });
    }
  }

  AgentDescriptor? _platformFor(List<AgentDescriptor> platforms, AccountDto account) {
    for (final platform in platforms) {
      if (platform.platform.toJson() == account.platform) return platform;
    }
    return null;
  }

  Future<void> _submit() async {
    final l = AppLocalizations.of(context);
    final state = ref.read(composerSessionProvider(widget.controller.token)).state;
    final access = ref.read(workspaceAccessProvider);
    final canLive = access.atLeast(DelegatedLevel.publish);
    final accounts = ref.read(accountsProvider).value?.items ?? const <AccountDto>[];
    final platforms = ref.read(platformsProvider).value ?? const <AgentDescriptor>[];
    final chosen = [
      for (final id in state.targets)
        if (!_unticked.contains(id))
          for (final account in accounts)
            if (account.id == id && access.inLimit(id)) account,
    ];
    final dry = _dryRun ?? !canLive;
    final at = _later ? _at : null;
    if (state.postId == null || state.etag == null || chosen.isEmpty || (_later && at == null)) return;
    final useNative = _later && _native && chosen.any((account) => _nativeCapable(_platformFor(platforms, account)));
    final sentKey = _currentCheckKey;
    final sentEtag = state.etag!;
    final photos = smallerCopiesShown(chosen, _result);
    setState(() {
      _submitting = true;
      _problemMessage = null;
      _problemViolations = null;
      _problemLocked = false;
    });
    try {
      final job = await ref
          .read(publishingRepositoryProvider)
          .publish(
            state.postId!,
            targets: [for (final account in chosen) account.id],
            at: at == null ? null : toScheduleInput(at),
            nativeSchedule: useNative,
            dryRun: dry,
            confirm: !dry,
            smallerCopies: photos,
            etag: sentEtag,
          );
      if (!mounted) return;
      setState(() => _submitting = false);
      widget.onPublished(job);
      if (mounted) Navigator.of(context).pop(job);
    } on ApiError catch (e) {
      if (!mounted) return;
      if (e.code == 'version_conflict') {
        setState(() {
          _submitting = false;
          _confirmed = false;
          _problemMessage = l.publish_conflict;
        });
        await widget.controller.reload();
        if (mounted) setState(() {});
      } else if (e.code == 'smaller_copies_not_confirmed') {
        final currentKey = _currentCheckKey;
        final currentEtag = ref.read(composerSessionProvider(widget.controller.token)).state.etag;
        final check = e.check;
        setState(() {
          _submitting = false;
          _confirmed = false;
          if (check != null && currentKey == sentKey && currentEtag == sentEtag) {
            _result = check;
            _resultCheckKey = sentKey;
            _resultEtag = sentEtag;
          }
        });
      } else if (e.code == 'post_locked') {
        setState(() {
          _submitting = false;
          _problemMessage = l.publish_locked;
          _problemLocked = true;
        });
      } else if (e.code == 'validation_failed' && e.violations.isNotEmpty) {
        setState(() {
          _submitting = false;
          _problemViolations = e.violations;
        });
      } else {
        setState(() {
          _submitting = false;
          _problemMessage = messageFor(context, e);
        });
      }
    } on Object catch (e) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _problemMessage = messageFor(context, e);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final text = Theme.of(context).textTheme;
    final tokens = context.tokens;
    final session = ref.watch(composerSessionProvider(widget.controller.token));
    final state = session.state;
    final postId = state.postId;
    final etag = state.etag;
    final access = ref.watch(workspaceAccessProvider);
    final canLive = access.atLeast(DelegatedLevel.publish);
    final accountsAsync = ref.watch(accountsProvider);
    final accounts = accountsAsync.value?.items ?? const <AccountDto>[];
    final platforms = ref.watch(platformsProvider).value ?? const <AgentDescriptor>[];
    final zone = ref.watch(zoneProvider);
    final now = ref.watch(clockProvider)();
    final dry = _dryRun ?? !canLive;

    final targetable = [
      for (final id in state.targets)
        for (final account in accounts)
          if (account.id == id && access.inLimit(id)) account,
    ];
    final chosen = [
      for (final account in targetable)
        if (!_unticked.contains(account.id)) account,
    ];
    final at = _later ? _at : null;
    final nativeOffered = _later && chosen.any((account) => _nativeCapable(_platformFor(platforms, account)));
    final useNative = nativeOffered && _native;
    final ready = postId != null && etag != null && chosen.isNotEmpty && (!_later || at != null);

    Map<String, Object?>? body;
    String? checkKey;
    if (ready) {
      body = {
        'targets': [for (final account in chosen) account.id],
        'native_schedule': useNative,
        if (at != null) 'at': toScheduleInput(at).toJson(),
      };
      checkKey = '$etag|${jsonEncode(body)}';
      _scheduleCheck(checkKey: checkKey, body: body, etag: etag);
    } else {
      _clearCheck();
    }

    final result = _result != null && checkKey != null && _resultCheckKey == checkKey && _resultEtag == etag
        ? _result
        : null;
    final shownCopies = smallerCopiesShown(chosen, result);
    final pausedActive = _pausedSeconds > 0 && _pausedUntil != null && _pausedUntil!.isAfter(now);
    final confirmKey = jsonEncode([
      dry,
      useNative,
      _later,
      at == null ? null : toScheduleInput(at).toJson(),
      etag,
      [for (final account in chosen) account.id],
      [
        for (final copy in shownCopies) {'account_id': copy.accountId, 'media_id': copy.mediaId},
      ],
    ]);
    if (_confirmKey != confirmKey) {
      _confirmKey = confirmKey;
      _confirmed = false;
    }
    final readyToSubmit =
        ready &&
        result?.valid == true &&
        result != null &&
        !_checking &&
        _checkError == null &&
        !pausedActive &&
        (dry || _confirmed) &&
        !_submitting;

    final ambiguous = [
      for (final violation in result?.violations ?? const <Violation>[])
        if (violation.code == ViolationCode.scheduleTimeAmbiguous) violation,
    ];
    final submitLabel = _submitting
        ? l.publish_submit_busy
        : dry
        ? l.publish_submit_dry
        : _later
        ? l.publish_submit_later
        : l.publish_submit_now;

    return SafeArea(
      top: false,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.92),
        child: Padding(
          padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(l.publish_title, style: text.headlineSmall),
                const SizedBox(height: 4),
                Text(l.publish_description, style: text.bodySmall),
                const SizedBox(height: 16),
                SegmentedButton<bool>(
                  key: const ValueKey('publish-when'),
                  segments: [
                    ButtonSegment(value: false, label: Text(l.publish_when_now)),
                    ButtonSegment(value: true, label: Text(l.publish_when_later)),
                  ],
                  selected: {_later},
                  onSelectionChanged: (selection) => setState(() {
                    _later = selection.first;
                    if (!_later) {
                      _native = false;
                    }
                  }),
                ),
                if (_later) ...[
                  const SizedBox(height: 12),
                  ScheduleInputWidget(
                    value: _at,
                    onChange: (value) => setState(() => _at = value),
                    zone: zone,
                    min: now,
                  ),
                  if (nativeOffered) ...[
                    const SizedBox(height: 8),
                    SwitchListTile(
                      key: const ValueKey('publish-native'),
                      contentPadding: EdgeInsets.zero,
                      title: Text(l.publish_native_switch),
                      value: _native,
                      onChanged: (on) => setState(() => _native = on),
                    ),
                    if (_native)
                      for (final account in chosen)
                        Builder(
                          builder: (context) {
                            final platform = _platformFor(platforms, account);
                            final instant = scheduleInstant(at);
                            final window = platform?.nativeSchedule;
                            final fits =
                                instant != null &&
                                window != null &&
                                instant.difference(now).inSeconds >= window.minLeadSecs &&
                                instant.difference(now).inSeconds <= window.maxLeadSecs;
                            final status = fits ? l.publish_native_held(platform!.displayName) : l.publish_native_sent;
                            return Padding(
                              padding: const EdgeInsets.only(bottom: 2),
                              child: Row(
                                children: [
                                  Flexible(child: AutoDirectionText(account.displayName, style: text.bodySmall)),
                                  const SizedBox(width: 6),
                                  Text(
                                    status,
                                    key: ValueKey('publish-native-status-${account.id}'),
                                    style: text.bodySmall,
                                  ),
                                ],
                              ),
                            );
                          },
                        ),
                  ],
                ],
                const SizedBox(height: 8),
                SwitchListTile(
                  key: const ValueKey('publish-dry-run'),
                  contentPadding: EdgeInsets.zero,
                  title: Text(l.publish_dry_run_switch),
                  value: dry,
                  onChanged: canLive ? (on) => setState(() => _dryRun = on) : null,
                ),
                if (!canLive)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Text(l.publish_dry_run_locked, style: text.bodySmall),
                  ),
                const SizedBox(height: 8),
                Text(l.publish_targets_label, style: text.titleSmall),
                for (final account in targetable)
                  CheckboxListTile(
                    key: ValueKey('publish-target-${account.id}'),
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                    title: AutoDirectionText(account.displayName),
                    value: chosen.any((c) => c.id == account.id),
                    onChanged: (on) => setState(() {
                      _unticked.remove(account.id);
                      if (!(on ?? false)) _unticked.add(account.id);
                    }),
                  ),
                if (chosen.isEmpty)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Text(l.publish_targets_pick_one, style: text.bodySmall?.copyWith(color: tokens.danger)),
                  ),
                if (pausedActive)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Text(
                      l.publish_paused(_pausedSeconds),
                      key: const ValueKey('publish-paused'),
                      style: text.bodySmall,
                    ),
                  ),
                if (ready && _checking)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Text(l.publish_checking, key: const ValueKey('publish-checking'), style: text.bodySmall),
                  ),
                if (_checkError case final error?)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Text(
                      messageFor(context, error),
                      key: const ValueKey('publish-check-error'),
                      style: text.bodySmall?.copyWith(color: tokens.danger),
                    ),
                  ),
                for (var i = 0; i < ambiguous.length; i++)
                  Builder(
                    builder: (context) {
                      final params = ambiguous[i].params?.additionalProperties ?? const <String, Object?>{};
                      final local = '${params['local'] ?? ''}';
                      final offsets = [
                        for (final key in ['earliest_offset', 'latest_offset'])
                          if (params[key] is String) params[key]! as String,
                      ];
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: Wrap(
                          spacing: 8,
                          runSpacing: 4,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Text(l.publish_ambiguous, style: text.bodySmall),
                            for (final offset in offsets)
                              OutlinedButton(
                                key: ValueKey('publish-ambiguous-$i-$offset'),
                                onPressed: () => setState(() => _at = resolveAmbiguous(local, offset)),
                                child: Text(offset),
                              ),
                          ],
                        ),
                      );
                    },
                  ),
                if (result != null)
                  ViolationList(
                    violations: result.violations,
                    targets: result.targets,
                    accounts: accounts,
                    platforms: platforms,
                  ),
                if (chosen.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  Text(l.publish_summary_title, style: text.titleSmall),
                  const SizedBox(height: 6),
                  for (final account in chosen)
                    _SummaryRow(
                      account: account,
                      platform: _platformFor(platforms, account),
                      format: result?.targets.where((target) => target.accountId == account.id).firstOrNull?.format,
                      alreadyAt: [
                        for (final last in state.lastPublished)
                          if (last.accountId == account.id && last.postVersion == state.version) last.publishedAt,
                      ].firstOrNull,
                      options: state.overrides[account.id]?.options ?? const {},
                      notices:
                          result?.targets.where((target) => target.accountId == account.id).firstOrNull?.notices ??
                          const [],
                      zone: zone,
                    ),
                ],
                if (!dry) ...[
                  const SizedBox(height: 8),
                  CheckboxListTile(
                    key: const ValueKey('publish-confirm'),
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                    title: Text(l.publish_confirm(chosen.length)),
                    value: _confirmed,
                    onChanged: (on) => setState(() => _confirmed = on ?? false),
                  ),
                ],
                if (_problemViolations case final violations?) ...[
                  const SizedBox(height: 8),
                  ViolationList(violations: violations, accounts: accounts, platforms: platforms),
                ],
                if (_problemMessage case final message?)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(
                      message,
                      key: const ValueKey('publish-problem-message'),
                      style: text.bodySmall?.copyWith(color: tokens.danger),
                    ),
                  ),
                if (_problemLocked && postId != null)
                  Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: TextButton(
                      key: const ValueKey('publish-locked-link'),
                      onPressed: () {
                        final router = GoRouter.of(context);
                        Navigator.of(context).pop();
                        router.go('/home/queue?post=$postId');
                      },
                      child: Text(l.publish_queue),
                    ),
                  ),
                const SizedBox(height: 12),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    TextButton(
                      key: const ValueKey('publish-cancel'),
                      onPressed: _submitting ? null : () => Navigator.of(context).pop(),
                      child: Text(l.action_cancel),
                    ),
                    const SizedBox(width: 8),
                    FilledButton(
                      key: const ValueKey('publish-submit'),
                      onPressed: readyToSubmit ? _submit : null,
                      child: Text(submitLabel),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _SummaryRow extends ConsumerWidget {
  const _SummaryRow({
    required this.account,
    required this.platform,
    required this.format,
    required this.alreadyAt,
    required this.options,
    required this.notices,
    required this.zone,
  });

  final AccountDto account;
  final AgentDescriptor? platform;
  final FormatId? format;
  final DateTime? alreadyAt;
  final Map<String, Object?> options;
  final List<PostNotice> notices;
  final String zone;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppLocalizations.of(context);
    final text = Theme.of(context).textTheme;
    final tokens = context.tokens;
    final schema = ref.watch(publishOptionsProvider(account.id)).value;
    final fields = schema == null ? const <SchemaFieldSpec>[] : parseSchema(schema.additionalProperties);
    final consents = [
      for (final field in fields)
        if (field.consentText != null && options[field.name] == true) field,
    ];
    final label = publishFormatLabel(l, format);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              if (platform != null) ...[
                PlatformBadge(platform: platform!, size: 20, showName: false),
                const SizedBox(width: 6),
              ],
              Flexible(child: AutoDirectionText(account.displayName, style: text.titleSmall)),
              if (label.isNotEmpty) ...[const SizedBox(width: 8), Text(label, style: text.bodySmall)],
            ],
          ),
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: NoticeLines(notices: notices, platformName: platform?.displayName),
          ),
          for (final field in consents)
            Text(l.publish_summary_consent(account.displayName, agentText(field.consentText!)), style: text.bodySmall),
          if (alreadyAt != null)
            Text(
              l.publish_summary_already(account.displayName, formatDate(context, alreadyAt!, zone: zone)),
              style: text.bodySmall?.copyWith(color: tokens.danger),
            ),
        ],
      ),
    );
  }
}
