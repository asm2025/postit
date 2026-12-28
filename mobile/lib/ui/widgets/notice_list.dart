import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/ui/format.dart';
import 'package:postit/ui/widgets/auto_text.dart';
import 'package:postit/ui/widgets/platform_badge.dart';

num? _numOf(Object? value) => value is num ? value : null;

int _photoNumber(String? path) {
  final media = RegExp(r'^media\[(\d+)\]$').firstMatch(path ?? '');
  if (media != null) return int.parse(media.group(1)!) + 1;
  final block = RegExp(r'^email\.blocks\[(\d+)\]$').firstMatch(path ?? '');
  if (block != null) return int.parse(block.group(1)!) + 1;
  return 1;
}

String _formatMegapixels(BuildContext context, AppLocalizations l, num pixels) {
  final value = math.max(0, pixels) / 1000000;
  final rounded = (value * 10).round() / 10;
  final shown = formatNumber(context, rounded == rounded.roundToDouble() ? rounded.round() : rounded);
  return '$shown ${rounded == 1 ? l.notice_megapixel : l.notice_megapixels}';
}

String _formatNoticeBytes(BuildContext context, AppLocalizations l, num bytes) {
  final value = math.max(0, bytes.round());
  if (value < 1000) return l.notice_bytes(value);
  const units = ['byte', 'KB', 'MB', 'GB', 'TB'];
  var size = value.toDouble();
  var unit = 0;
  while ((size * 10).round() / 10 >= 1000 && unit < units.length - 1) {
    size /= 1000;
    unit++;
  }
  final rounded = double.parse(size.toStringAsFixed(1));
  final shown = formatNumber(context, rounded == rounded.roundToDouble() ? rounded.round() : rounded);
  return '$shown ${units[unit]}';
}

/// The user-facing sentence for a notice, or null for a code this app does not know.
String? noticeMessage(BuildContext context, PostNotice notice, {required String platformName}) {
  final l = AppLocalizations.of(context);
  final kind = switch (notice.code) {
    NoticeCodeKnown(:final value) => value,
    NoticeCodeUnknown() => null,
  };
  if (kind != NoticeCodeValue.imageWillShrink || platformName.isEmpty) return null;
  final params = notice.params?.additionalProperties ?? const <String, Object?>{};
  final maxBytes = _numOf(params['max_bytes']);
  final maxPixels = _numOf(params['max_pixels']);
  final pixelLimit = maxBytes == null && maxPixels != null ? maxPixels : null;
  final size = pixelLimit != null
      ? _formatMegapixels(context, l, _numOf(params['pixels']) ?? 0)
      : _formatNoticeBytes(context, l, _numOf(params['bytes']) ?? 0);
  final limit = pixelLimit != null
      ? _formatMegapixels(context, l, pixelLimit)
      : _formatNoticeBytes(context, l, maxBytes ?? 0);
  return l.notice_image_will_shrink(_photoNumber(notice.path), platformName, size, limit);
}

/// The notices for one account's target, without a heading.
class NoticeLines extends StatelessWidget {
  const NoticeLines({super.key, required this.notices, required this.platformName});

  final List<PostNotice> notices;
  final String? platformName;

  @override
  Widget build(BuildContext context) {
    final platform = platformName;
    if (platform == null || platform.isEmpty || notices.isEmpty) return const SizedBox.shrink();
    final lines = <String>[];
    for (final notice in notices) {
      final message = noticeMessage(context, notice, platformName: platform);
      if (message != null) lines.add(message);
    }
    if (lines.isEmpty) return const SizedBox.shrink();
    final style = Theme.of(context).textTheme.bodySmall;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final line in lines)
          Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: Text(line, style: style),
          ),
      ],
    );
  }
}

/// Facts the user should know about a post's targets: one group per account that has one.
class NoticeList extends StatelessWidget {
  const NoticeList({super.key, required this.targets, required this.accounts, required this.platforms});

  final List<TargetReportDto> targets;
  final List<AccountDto> accounts;
  final List<AgentDescriptor> platforms;

  AgentDescriptor? _platformFor(AccountDto? account) {
    if (account == null) return null;
    for (final platform in platforms) {
      if (platform.platform.toJson() == account.platform) return platform;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final text = Theme.of(context).textTheme;
    final groups = [
      for (final report in targets)
        if ((report.notices ?? const []).isNotEmpty) report,
    ];
    if (groups.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final report in groups) ...[
          const SizedBox(height: 8),
          Row(
            children: [
              if (_platformFor(_accountFor(report.accountId)) case final platform?) ...[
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
            child: NoticeLines(
              notices: report.notices ?? const [],
              platformName: _platformFor(_accountFor(report.accountId))?.displayName,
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
}
