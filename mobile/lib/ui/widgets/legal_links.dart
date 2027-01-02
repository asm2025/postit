import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/ui/widgets/label_text.dart';

/// The public URL of a legal page on this deployment, preserving any base path.
Uri legalUri(Uri serverUrl, String slug) => Uri(
  scheme: serverUrl.scheme,
  userInfo: serverUrl.userInfo,
  host: serverUrl.host,
  port: serverUrl.hasPort ? serverUrl.port : null,
  pathSegments: [...serverUrl.pathSegments.where((segment) => segment.isNotEmpty), 'legal', slug],
);

typedef _LegalItem = ({String slug, String label});

List<_LegalItem> _enabledPages(LegalPagesDto? legal, AppLocalizations l) {
  if (legal == null) return const [];
  return [
    if (legal.privacy) (slug: 'privacy', label: l.legal_privacy),
    if (legal.terms) (slug: 'terms', label: l.legal_terms),
    if (legal.dataDeletion) (slug: 'data-deletion', label: l.legal_data_deletion),
  ];
}

/// A card of the deployment's configured legal pages, for the Profile settings list.
class LegalSettingsCard extends ConsumerWidget {
  const LegalSettingsCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final auth = ref.watch(authConfigProvider);
    if (auth.isLoading || auth.hasError) return const SizedBox.shrink();
    final l = AppLocalizations.of(context);
    final items = _enabledPages(auth.value?.legal, l);
    if (items.isEmpty) return const SizedBox.shrink();
    final serverUrl = ref.watch(activeServerUrlProvider);
    final launch = ref.watch(launchExternalUrlProvider);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        LabelText(l.legal_section_title),
        const SizedBox(height: 8),
        Card(
          child: Column(
            children: [
              for (var i = 0; i < items.length; i++) ...[
                if (i > 0) const Divider(height: 1),
                ListTile(
                  key: ValueKey('legal-${items[i].slug}'),
                  title: Text(items[i].label),
                  trailing: const Icon(LucideIcons.externalLink, size: 20),
                  onTap: () => launch(legalUri(serverUrl, items[i].slug)),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

/// Quiet legal links under the sign-in actions.
class LegalLinksRow extends ConsumerWidget {
  const LegalLinksRow({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final auth = ref.watch(authConfigProvider);
    if (auth.isLoading || auth.hasError) return const SizedBox.shrink();
    final l = AppLocalizations.of(context);
    final items = _enabledPages(auth.value?.legal, l);
    if (items.isEmpty) return const SizedBox.shrink();
    final serverUrl = ref.watch(activeServerUrlProvider);
    final launch = ref.watch(launchExternalUrlProvider);
    return Wrap(
      alignment: WrapAlignment.center,
      children: [
        for (final item in items)
          TextButton(
            key: ValueKey('sign-in-legal-${item.slug}'),
            style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
            onPressed: () => launch(legalUri(serverUrl, item.slug)),
            child: Text(item.label),
          ),
      ],
    );
  }
}
