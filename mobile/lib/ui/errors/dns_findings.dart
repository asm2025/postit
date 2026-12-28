import 'package:flutter/widgets.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/l10n/gen/app_localizations.dart';

/// The title and plain-language guidance for a DNS finding. `dkim_unknown` reads one way when the
/// client sent no selector and another when the lookup failed.
({String title, String guidance}) dnsFindingCopy(
  BuildContext context,
  DomainFinding finding, {
  required bool sentSelector,
}) {
  final l = AppLocalizations.of(context);
  if (finding.code == DomainFindingCode.dkimUnknown) {
    return sentSelector
        ? (title: l.dns_finding_dkim_unknown_failed_title, guidance: l.dns_finding_dkim_unknown_failed_guidance)
        : (
            title: l.dns_finding_dkim_unknown_no_selector_title,
            guidance: l.dns_finding_dkim_unknown_no_selector_guidance,
          );
  }
  return switch (finding.code) {
    DomainFindingCode.spfOk => (title: l.dns_finding_spf_ok_title, guidance: l.dns_finding_spf_ok_guidance),
    DomainFindingCode.spfMissing => (
      title: l.dns_finding_spf_missing_title,
      guidance: l.dns_finding_spf_missing_guidance,
    ),
    DomainFindingCode.spfWeak => (title: l.dns_finding_spf_weak_title, guidance: l.dns_finding_spf_weak_guidance),
    DomainFindingCode.spfUnknown => (
      title: l.dns_finding_spf_unknown_title,
      guidance: l.dns_finding_spf_unknown_guidance,
    ),
    DomainFindingCode.dkimOk => (title: l.dns_finding_dkim_ok_title, guidance: l.dns_finding_dkim_ok_guidance),
    DomainFindingCode.dkimMissing => (
      title: l.dns_finding_dkim_missing_title,
      guidance: l.dns_finding_dkim_missing_guidance,
    ),
    DomainFindingCode.dkimUnknown => (
      title: l.dns_finding_dkim_unknown_title,
      guidance: l.dns_finding_dkim_unknown_guidance,
    ),
    DomainFindingCode.dmarcOk => (title: l.dns_finding_dmarc_ok_title, guidance: l.dns_finding_dmarc_ok_guidance),
    DomainFindingCode.dmarcMissing => (
      title: l.dns_finding_dmarc_missing_title,
      guidance: l.dns_finding_dmarc_missing_guidance,
    ),
    DomainFindingCode.dmarcWeak => (title: l.dns_finding_dmarc_weak_title, guidance: l.dns_finding_dmarc_weak_guidance),
    DomainFindingCode.dmarcUnknown => (
      title: l.dns_finding_dmarc_unknown_title,
      guidance: l.dns_finding_dmarc_unknown_guidance,
    ),
    _ => (title: l.dns_status_unknown, guidance: l.error_generic),
  };
}
