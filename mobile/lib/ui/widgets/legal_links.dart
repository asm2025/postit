import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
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

typedef _LegalItem = ({String slug, String label, VoidCallback open});

/// The deployment's configured legal pages; empty while its config is loading or failed to load.
List<_LegalItem> _watchPages(BuildContext context, WidgetRef ref) {
  final auth = ref.watch(authConfigProvider);
  if (auth.isLoading || auth.hasError) return const [];
  final legal = auth.value?.legal;
  if (legal == null) return const [];
  final l = AppLocalizations.of(context);
  final serverUrl = ref.watch(activeServerUrlProvider);
  final launch = ref.watch(launchExternalUrlProvider);
  _LegalItem item(String slug, String label) =>
      (slug: slug, label: label, open: () => launch(legalUri(serverUrl, slug)));
  return [
    if (legal.privacy) item('privacy', l.legal_privacy),
    if (legal.terms) item('terms', l.legal_terms),
    if (legal.dataDeletion) item('data-deletion', l.legal_data_deletion),
  ];
}

/// A card of the deployment's configured legal pages, for the Profile settings list.
class LegalSettingsCard extends ConsumerWidget {
  const LegalSettingsCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final items = _watchPages(context, ref);
    if (items.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        LabelText(AppLocalizations.of(context).legal_section_title),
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
                  onTap: items[i].open,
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
    final items = _watchPages(context, ref);
    if (items.isEmpty) return const SizedBox.shrink();
    return Wrap(
      alignment: WrapAlignment.center,
      children: [
        for (final item in items)
          TextButton(
            key: ValueKey('sign-in-legal-${item.slug}'),
            style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
            onPressed: item.open,
            child: Text(item.label),
          ),
      ],
    );
  }
}
