import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/repositories/ai_repository.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/ai.dart';
import 'package:postit/state/workspace.dart';
import 'package:postit/ui/ai/ai_failures.dart';
import 'package:postit/ui/theme/tokens.dart';
import 'package:postit/ui/widgets/ai_gate.dart';
import 'package:postit/ui/widgets/auto_text.dart';
import 'package:postit/ui/widgets/load_error.dart';

class AiProvidersScreen extends ConsumerWidget {
  const AiProvidersScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppLocalizations.of(context);
    return Scaffold(
      appBar: AppBar(title: Text(l.ai_providers_title)),
      body: const AiGate(child: _ProvidersBody()),
    );
  }
}

class _ProvidersBody extends ConsumerStatefulWidget {
  const _ProvidersBody();

  @override
  ConsumerState<_ProvidersBody> createState() => _ProvidersBodyState();
}

class _ProvidersBodyState extends ConsumerState<_ProvidersBody> {
  @override
  void initState() {
    super.initState();
    refreshAiProvidersOnOpen(ref);
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final access = ref.watch(workspaceAccessProvider);
    if (!access.atLeast(DelegatedLevel.edit)) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(l.ai_providers_needs_edit, textAlign: TextAlign.center),
        ),
      );
    }
    final providers = ref.watch(aiProvidersProvider);
    final presets = ref.watch(aiPresetsProvider).value;
    return switch (providers) {
      AsyncData(:final value) => RefreshIndicator(
        onRefresh: () async {
          ref.invalidate(aiProvidersProvider);
          await ref.read(aiProvidersProvider.future);
        },
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.all(16),
          children: [
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: access.own
                  ? [
                      FilledButton(
                        key: const ValueKey('ai-add-provider'),
                        onPressed: () => context.go('/profile/ai/new'),
                        child: Text(l.ai_add_provider),
                      ),
                      OutlinedButton(
                        key: const ValueKey('ai-history'),
                        onPressed: () => context.go('/profile/ai/history'),
                        child: Text(l.ai_history_title),
                      ),
                    ]
                  : [Text(l.ai_providers_owner_manages, style: Theme.of(context).textTheme.bodySmall)],
            ),
            const SizedBox(height: 12),
            if (value.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 32),
                child: Center(
                  child: Text(
                    access.own ? l.ai_providers_empty_owner : l.ai_providers_empty_delegate,
                    textAlign: TextAlign.center,
                  ),
                ),
              )
            else
              for (final provider in value) ...[
                if (provider is AiOwnerProviderDto && access.own)
                  _OwnerProviderCard(provider: provider, presets: presets)
                else
                  _DelegateProviderCard(provider: provider, presets: presets),
                const SizedBox(height: 8),
              ],
          ],
        ),
      ),
      AsyncError() => LoadError(state: providers, onRetry: () => ref.invalidate(aiProvidersProvider)),
      _ => const Center(child: CircularProgressIndicator()),
    };
  }
}

class _OwnerProviderCard extends StatelessWidget {
  const _OwnerProviderCard({required this.provider, required this.presets});

  final AiOwnerProviderDto provider;
  final List<AiPresetDto>? presets;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final text = Theme.of(context).textTheme;
    final tokens = context.tokens;
    return Card(
      margin: EdgeInsets.zero,
      child: InkWell(
        key: ValueKey('ai-provider-${provider.id}'),
        borderRadius: BorderRadius.circular(12),
        onTap: () => context.go('/profile/ai/${provider.id}'),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(child: AutoDirectionText(provider.name, style: text.titleMedium)),
                  if (provider.isDefault)
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                      decoration: BoxDecoration(
                        color: tokens.accentSoft,
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(color: tokens.accentLine),
                      ),
                      child: Text(l.ai_providers_default, style: text.labelSmall?.copyWith(color: tokens.accentStrong)),
                    ),
                ],
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 12,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  AutoDirectionText(presetName(context, provider.preset, presets), style: text.bodySmall),
                  Text(
                    provider.hasKey ? l.ai_providers_key_set : l.ai_providers_key_missing,
                    style: text.bodySmall?.copyWith(color: tokens.inkMuted),
                  ),
                  Text(
                    l.ai_providers_models(provider.models.length),
                    style: text.bodySmall?.copyWith(color: tokens.inkMuted),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _DelegateProviderCard extends StatelessWidget {
  const _DelegateProviderCard({required this.provider, required this.presets});

  final AiProviderDto provider;
  final List<AiPresetDto>? presets;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final text = Theme.of(context).textTheme;
    final tokens = context.tokens;
    return Card(
      key: ValueKey('ai-provider-${provider.id}'),
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(child: AutoDirectionText(provider.name, style: text.titleMedium)),
                if (provider.isDefault)
                  Text(l.ai_providers_default, style: text.labelSmall?.copyWith(color: tokens.accentStrong)),
              ],
            ),
            const SizedBox(height: 6),
            AutoDirectionText(presetName(context, provider.preset, presets), style: text.bodySmall),
            const SizedBox(height: 4),
            Text(
              provider.models.map((model) => model.id).join(', '),
              textDirection: TextDirection.ltr,
              style: text.bodySmall?.copyWith(fontFamily: 'JetBrainsMono', color: tokens.inkMuted),
            ),
          ],
        ),
      ),
    );
  }
}
