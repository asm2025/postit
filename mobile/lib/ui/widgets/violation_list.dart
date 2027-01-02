import 'package:material_ui/material_ui.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/ui/errors/violations.dart';
import 'package:postit/ui/format.dart';
import 'package:postit/ui/theme/tokens.dart';
import 'package:postit/ui/widgets/auto_text.dart';
import 'package:postit/ui/widgets/platform_badge.dart';

/// How many files a `remove_media` fix with no index keeps: too many files for the format keep
/// its first `max`; anything else keeps none.
int? keptCount(Violation violation) {
  final max = violation.params?.additionalProperties['max'];
  if (violation.code == ViolationCode.mediaCount && max is num && max > 0) return max.toInt();
  return null;
}

String? _fieldLabel(BuildContext context, String? path) {
  if (path == null) return null;
  final l = AppLocalizations.of(context);
  if (path == 'text') return l.field_text;
  if (path == 'link') return l.field_link;
  if (path == 'tags') return l.field_tags;
  final media = RegExp(r'^media\[(\d+)\]$').firstMatch(path);
  if (media != null) return l.field_media(int.parse(media.group(1)!) + 1);
  if (path == 'email.subject') return l.field_email_subject;
  if (path == 'email.preheader') return l.field_email_preheader;
  if (path == 'email.blocks') return l.field_email_blocks;
  final block = RegExp(r'^email\.blocks\[(\d+)\](?:\..+)?$').firstMatch(path);
  if (block != null) return l.field_email_block(int.parse(block.group(1)!) + 1);
  final option = RegExp(r'^options\.(.+)$').firstMatch(path);
  if (option != null) return l.field_option(option.group(1)!);
  return null;
}

/// What is wrong with a post: schedule problems first, then one group per target under its
/// platform and account, with a button for each fix the user can apply here.
class ViolationList extends StatelessWidget {
  const ViolationList({
    super.key,
    required this.violations,
    this.targets = const [],
    required this.accounts,
    required this.platforms,
    this.onFix,
  });

  final List<Violation> violations;
  final List<TargetReportDto> targets;
  final List<AccountDto> accounts;
  final List<AgentDescriptor> platforms;
  final void Function(String? accountId, Violation violation)? onFix;

  @override
  Widget build(BuildContext context) {
    final groups = [
      for (final report in targets)
        if (report.violations.isNotEmpty) report,
    ];
    if (violations.isEmpty && groups.isEmpty) return const SizedBox.shrink();
    final text = Theme.of(context).textTheme;
    final l = AppLocalizations.of(context);
    Widget line(Violation violation, String? accountId) =>
        _ViolationLine(violation: violation, accountId: accountId, onFix: onFix);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (violations.isNotEmpty)
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [for (final violation in violations) line(violation, null)],
          ),
        for (final report in groups) ...[
          const SizedBox(height: 12),
          Row(
            children: [
              if (_platformFor(report.accountId) case final platform?) ...[
                PlatformBadge(platform: platform, size: 20, showName: false),
                const SizedBox(width: 8),
              ],
              Flexible(
                child: AutoDirectionText(
                  _accountFor(report.accountId)?.displayName ?? l.compose_unknown_account,
                  style: text.titleSmall,
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Padding(
            padding: const EdgeInsetsDirectional.only(start: 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [for (final violation in report.violations) line(violation, report.accountId)],
            ),
          ),
        ],
      ],
    );
  }

  AccountDto? _accountFor(String id) {
    for (final account in accounts) {
      if (account.id == id) return account;
    }
    return null;
  }

  AgentDescriptor? _platformFor(String accountId) {
    final account = _accountFor(accountId);
    if (account == null) return null;
    for (final platform in platforms) {
      if (platform.platform.toJson() == account.platform) return platform;
    }
    return null;
  }
}

class _ViolationLine extends StatelessWidget {
  const _ViolationLine({required this.violation, required this.accountId, this.onFix});

  final Violation violation;
  final String? accountId;
  final void Function(String? accountId, Violation violation)? onFix;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final text = Theme.of(context).textTheme;
    final tokens = context.tokens;
    // `lists` is the option's wire name; the audience picker calls it a contact list.
    final noList = violation.code == ViolationCode.optionRequired && violation.path == 'options.lists';
    final label = noList ? null : _fieldLabel(context, violation.path);
    final message = noList ? l.violation_audience_lists_required : violationMessage(context, violation);
    final fix = violation.fix;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Wrap(
        spacing: 8,
        runSpacing: 4,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          AutoDirectionText(label == null ? message : '$label: $message', style: text.bodyMedium),
          if (fix is ShortenTextFix && onFix != null)
            OutlinedButton(onPressed: () => onFix!(accountId, violation), child: Text(l.fix_shorten(fix.max))),
          if (fix is RemoveMediaFix && onFix != null)
            OutlinedButton(
              onPressed: () => onFix!(accountId, violation),
              child: Text(_removeMediaLabel(l, violation, fix)),
            ),
          if (fix is FitFix) Text(l.fix_fit(fix.aspect.value), style: text.bodySmall?.copyWith(color: tokens.inkMuted)),
          if (fix is TrimFix)
            Text(
              l.fix_trim(formatNumber(context, fix.maxMs / 1000)),
              style: text.bodySmall?.copyWith(color: tokens.inkMuted),
            ),
        ],
      ),
    );
  }

  String _removeMediaLabel(AppLocalizations l, Violation violation, RemoveMediaFix fix) {
    if (fix.index != null) return l.fix_remove_media;
    final keep = keptCount(violation);
    return keep != null ? l.fix_keep_first_media(keep) : l.fix_remove_all_media;
  }
}
