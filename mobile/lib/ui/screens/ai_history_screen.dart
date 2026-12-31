import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/ai.dart';
import 'package:postit/state/delegations.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/user_preferences.dart';
import 'package:postit/ui/ai/ai_failures.dart';
import 'package:postit/ui/compose/leave_guard.dart';
import 'package:postit/ui/format.dart';
import 'package:postit/ui/publishing/created_by.dart';
import 'package:postit/ui/theme/tokens.dart';
import 'package:postit/ui/widgets/ai_gate.dart';
import 'package:postit/ui/widgets/auto_text.dart';
import 'package:postit/ui/widgets/load_error.dart';
import 'package:postit/ui/widgets/status_badge.dart';

class AiHistoryScreen extends ConsumerStatefulWidget {
  const AiHistoryScreen({super.key});

  @override
  ConsumerState<AiHistoryScreen> createState() => _AiHistoryScreenState();
}

class _AiHistoryScreenState extends ConsumerState<AiHistoryScreen> {
  final _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_scroll.hasClients) return;
    if (_scroll.position.pixels >= _scroll.position.maxScrollExtent - 200) {
      ref.read(aiGenerationsProvider.notifier).loadMore();
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return Scaffold(
      appBar: AppBar(title: Text(l.ai_history_title)),
      body: AiGate(child: _body(context, l)),
    );
  }

  Widget _body(BuildContext context, AppLocalizations l) {
    final generations = ref.watch(aiGenerationsProvider);
    return switch (generations) {
      AsyncError() => LoadError(state: generations, onRetry: () => ref.invalidate(aiGenerationsProvider)),
      AsyncData(:final value) => _list(context, l, value),
      _ => const Center(child: CircularProgressIndicator()),
    };
  }

  Widget _list(BuildContext context, AppLocalizations l, AiGenerations value) {
    final me = ref.watch(meProvider).value;
    final granted = ref.watch(delegationsProvider(false)).value?.items ?? const <DelegationDto>[];
    final zone = ref.watch(zoneProvider);
    return RefreshIndicator(
      onRefresh: () => ref.read(aiGenerationsProvider.notifier).refresh(),
      child: value.items.isEmpty
          ? ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 32),
                  child: Center(child: Text(l.ai_history_empty, style: Theme.of(context).textTheme.bodySmall)),
                ),
              ],
            )
          : ListView.builder(
              controller: _scroll,
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.all(16),
              itemCount: value.items.length + (value.items.length < value.total ? 1 : 0),
              itemBuilder: (context, index) {
                if (index >= value.items.length) return const SizedBox(height: 24);
                return Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: _card(context, l, value.items[index], me, granted, zone),
                );
              },
            ),
    );
  }

  Widget _card(
    BuildContext context,
    AppLocalizations l,
    AiGenerationDto item,
    MeDto? me,
    List<DelegationDto> granted,
    String zone,
  ) {
    final text = Theme.of(context).textTheme;
    final tokens = context.tokens;
    final who = item.actor == null
        ? l.ai_history_actor_gone
        : createdByLabel(
            context,
            item.actor,
            meId: me?.id,
            ownerId: me?.id,
            ownerName: me?.displayName,
            granted: granted,
          );
    final provider = item.providerName ?? l.ai_history_deleted_provider;
    final input = item.inputTokens == null ? '—' : formatNumber(context, item.inputTokens!);
    final output = item.outputTokens == null ? '—' : formatNumber(context, item.outputTokens!);
    final postId = item.postId;
    return Card(
      key: ValueKey('ai-history-${item.id}'),
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(child: AutoDirectionText(who, style: text.titleSmall)),
                StatusBadge(tone: aiOutcomeTone(item.outcome), label: aiOutcomeLabel(context, item.outcome)),
              ],
            ),
            const SizedBox(height: 4),
            Wrap(
              spacing: 8,
              runSpacing: 2,
              children: [
                Text(formatDateTime(context, item.createdAt, zone: zone), style: text.bodySmall),
                Text(aiModeLabel(context, item.mode), style: text.bodySmall),
              ],
            ),
            const SizedBox(height: 4),
            Wrap(
              spacing: 8,
              runSpacing: 2,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                AutoDirectionText(provider, style: text.bodySmall),
                Text(
                  item.model,
                  textDirection: TextDirection.ltr,
                  style: text.bodySmall?.copyWith(fontFamily: 'JetBrainsMono', color: tokens.inkMuted),
                ),
              ],
            ),
            if (item.inputTokens != null || item.outputTokens != null)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(l.ai_history_tokens(input, output), style: text.bodySmall),
              ),
            const SizedBox(height: 4),
            if (item.prompt case final prompt?)
              ExpansionTile(
                tilePadding: EdgeInsets.zero,
                childrenPadding: const EdgeInsets.only(top: 4),
                title: Text(l.ai_history_show_prompt, style: text.bodySmall),
                children: [
                  Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: AutoDirectionText(prompt, style: text.bodyMedium),
                  ),
                ],
              )
            else
              Text(l.ai_history_not_kept, style: text.bodySmall?.copyWith(color: tokens.inkMuted)),
            if (postId != null)
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton(
                  key: ValueKey('ai-history-open-${item.id}'),
                  style: TextButton.styleFrom(padding: EdgeInsets.zero),
                  onPressed: () => openComposerAt(context, ref, '/compose/$postId'),
                  child: Text(l.ai_history_open_post),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
