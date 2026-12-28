import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/http/api_error.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/accounts.dart';
import 'package:postit/ui/errors/dns_findings.dart';
import 'package:postit/ui/errors/messages.dart';
import 'package:postit/ui/theme/tokens.dart';
import 'package:postit/ui/widgets/status_badge.dart';

/// The sending domain's SPF, DKIM, and DMARC records as the server finds them, with what to add for
/// each.
class DnsCheckSection extends ConsumerStatefulWidget {
  const DnsCheckSection({super.key, required this.accountId});
  final String accountId;

  @override
  ConsumerState<DnsCheckSection> createState() => _DnsCheckSectionState();
}

class _DnsCheckSectionState extends ConsumerState<DnsCheckSection> {
  final _controller = TextEditingController();
  DnsCheckResponse? _response;
  bool _sentSelector = false;
  Object? _error;
  bool _busy = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  ApiError? get _apiError => _error is ApiError ? _error! as ApiError : null;

  Future<void> _check() async {
    final trimmed = _controller.text.trim();
    final sent = trimmed.isNotEmpty;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final response = await ref
          .read(accountsRepositoryProvider)
          .dnsCheck(widget.accountId, dkimSelector: sent ? trimmed : null);
      if (!mounted) return;
      setState(() {
        _response = response;
        _sentSelector = sent;
      });
    } on Object catch (e) {
      if (mounted) setState(() => _error = e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _recordLabel(AppLocalizations l, DomainRecord record) => switch (record) {
    DomainRecord.spf => l.dns_record_spf,
    DomainRecord.dkim => l.dns_record_dkim,
    DomainRecord.dmarc => l.dns_record_dmarc,
    _ => record.toJson(),
  };

  String _statusLabel(AppLocalizations l, DomainStatus status) => switch (status) {
    DomainStatus.ok => l.dns_status_ok,
    DomainStatus.weak => l.dns_status_weak,
    DomainStatus.missing => l.dns_status_missing,
    _ => l.dns_status_unknown,
  };

  PostitStatusTone _statusTone(DomainStatus status) => switch (status) {
    DomainStatus.ok => PostitStatusTone.success,
    DomainStatus.weak => PostitStatusTone.warning,
    DomainStatus.missing => PostitStatusTone.danger,
    _ => PostitStatusTone.muted,
  };

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final text = Theme.of(context).textTheme;
    final colors = context.tokens;
    final error = _apiError;
    final badSelector = error != null && error.status == 422 && error.field == 'dkim_selector';
    final waiting = error != null && error.code == 'rate_limited' ? error : null;
    final general = _error != null && !badSelector && waiting == null ? _error : null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(l.dns_title, style: text.headlineSmall),
        const SizedBox(height: 4),
        Text(l.dns_intro, style: text.bodySmall),
        const SizedBox(height: 12),
        Text(l.dns_selector_label, style: text.labelSmall),
        const SizedBox(height: 4),
        TextField(
          key: const ValueKey('dns-selector'),
          controller: _controller,
          maxLength: 63,
          textDirection: TextDirection.ltr,
          decoration: InputDecoration(counterText: '', errorText: badSelector ? l.dns_selector_invalid : null),
          onChanged: (_) {
            if (badSelector) setState(() => _error = null);
          },
        ),
        if (!badSelector) Text(l.dns_selector_help, style: text.bodySmall),
        const SizedBox(height: 12),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: OutlinedButton(
            key: const ValueKey('dns-check-button'),
            onPressed: _busy ? null : _check,
            child: Text(_busy ? l.dns_checking : l.dns_check),
          ),
        ),
        if (waiting != null)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Text(l.dns_wait(waiting.retryAfter?.inSeconds ?? 60), style: TextStyle(color: colors.danger)),
          ),
        if (general != null)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Text(messageFor(context, general), style: TextStyle(color: colors.danger)),
          ),
        if (_response case final response?) ...[
          const SizedBox(height: 16),
          for (final finding in response.findings)
            Container(
              key: ValueKey('dns-finding-${finding.record.toJson()}'),
              margin: const EdgeInsets.only(bottom: 12),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: colors.surface,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: colors.line),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(_recordLabel(l, finding.record), style: text.titleMedium),
                      StatusBadge(tone: _statusTone(finding.status), label: _statusLabel(l, finding.status)),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(dnsFindingCopy(context, finding, sentSelector: _sentSelector).title, style: text.titleSmall),
                  const SizedBox(height: 2),
                  Text(dnsFindingCopy(context, finding, sentSelector: _sentSelector).guidance, style: text.bodySmall),
                ],
              ),
            ),
        ],
      ],
    );
  }
}
