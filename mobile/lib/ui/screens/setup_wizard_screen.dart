import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/brand_profile.dart';
import 'package:postit/state/locale.dart';
import 'package:postit/state/setup.dart';
import 'package:postit/state/user_preferences.dart';
import 'package:postit/ui/ai/ai_failures.dart';
import 'package:postit/ui/errors/messages.dart';
import 'package:postit/ui/theme/tokens.dart';
import 'package:postit/ui/widgets/auto_text.dart';
import 'package:postit/ui/widgets/language_switch.dart';
import 'package:postit/ui/widgets/load_error.dart';
import 'package:postit/ui/widgets/zone_picker_sheet.dart';

String _stepTitle(AppLocalizations l, SetupStepId id) => switch (id) {
  SetupStepId.language => l.setup_language_title,
  SetupStepId.brand => l.setup_brand_title,
  SetupStepId.account => l.setup_account_title,
  SetupStepId.ai => l.setup_ai_title,
};

String _stepBody(AppLocalizations l, SetupStepId id) => switch (id) {
  SetupStepId.language => l.setup_language_body,
  SetupStepId.brand => l.setup_brand_body,
  SetupStepId.account => l.setup_account_body,
  SetupStepId.ai => l.setup_ai_body,
};

/// First-run setup: time zone, brand, first account, and AI provider. Opens on the first step
/// not done, or on the AI step when the provider just added there does not work. Leaving by any
/// path marks this run handled so the redirect does not come back.
class SetupWizardScreen extends ConsumerStatefulWidget {
  const SetupWizardScreen({super.key, this.added});

  /// The provider just added from the AI step, when that is what the user came back from.
  final AddedAiProvider? added;

  @override
  ConsumerState<SetupWizardScreen> createState() => _SetupWizardScreenState();
}

class _SetupWizardScreenState extends ConsumerState<SetupWizardScreen> {
  final _description = TextEditingController();
  final _audience = TextEditingController();
  final _offerings = TextEditingController();

  bool _seeded = false;
  int? _index;
  bool _busy = false;
  String? _error;
  String? _pickedZone;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      // A stale return path must not send a later connection back here, and having seen the
      // wizard counts as being sent: leaving it by a link must not pull the user back.
      ref.read(setupReturnPathProvider).clear();
      ref.read(setupSessionHandledProvider.notifier).markHandled();
    });
  }

  @override
  void dispose() {
    _description.dispose();
    _audience.dispose();
    _offerings.dispose();
    super.dispose();
  }

  /// Captures the step to resume at and the prefilled brand texts once, when the data is in, so
  /// saving a step never moves the wizard.
  void _seed(SetupData data) {
    if (_seeded) return;
    _seeded = true;
    final broken = widget.added?.works == false;
    final ai = broken ? data.items.indexWhere((item) => item.id == SetupStepId.ai) : -1;
    final first = ai != -1 ? ai : data.items.indexWhere((item) => !item.done);
    _index = first == -1 ? data.items.length - 1 : first;
    _description.text = data.brand.description;
    _audience.text = data.brand.audience;
    _offerings.text = data.brand.offerings;
  }

  Future<void> _pickZone() async {
    final shown = _pickedZone ?? ref.read<String>(zoneProvider);
    final selected = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => ZonePickerSheet(selected: shown),
    );
    if (selected != null && mounted) setState(() => _pickedZone = selected);
  }

  void _goTo(String path) {
    ref.read(setupReturnPathProvider).setForSetup();
    context.go(path);
  }

  Future<void> _save(Future<void> Function() action, {required bool last}) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
      if (!mounted) return;
      setState(() => _busy = false);
      await _advance(last: last);
    } on Object catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = messageFor(context, e);
      });
    }
  }

  Future<void> _advance({required bool last}) async {
    if (last) {
      await _finish();
      return;
    }
    setState(() {
      _error = null;
      _index = (_index ?? 0) + 1;
    });
  }

  Future<void> _finish() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await ref.read(userPreferencesProvider.notifier).completeSetup();
      if (!mounted) return;
      context.go('/home');
    } on Object catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = messageFor(context, e);
      });
    }
  }

  Future<void> _next(SetupData data, int index, {required bool last}) async {
    if (_busy) return;
    final step = data.items[index];
    switch (step.id) {
      case SetupStepId.language:
        final zone = _pickedZone ?? ref.read<String>(zoneProvider);
        await _save(() => ref.read(userPreferencesProvider.notifier).updateTimezone(zone), last: last);
      case SetupStepId.brand:
        final description = _description.text.trim();
        final audience = _audience.text.trim();
        final offerings = _offerings.text.trim();
        if (description.isEmpty && audience.isEmpty && offerings.isEmpty) {
          await _advance(last: last);
          return;
        }
        final brand = data.brand;
        final repo = ref.read(brandProfileRepositoryProvider);
        final container = ProviderScope.containerOf(context, listen: false);
        await _save(() async {
          await repo.put(
            description: description,
            audience: audience,
            offerings: offerings,
            avoidWords: brand.avoidWords,
            examples: brand.examples,
            defaultLanguage: brand.defaultLanguage,
          );
          container.invalidate(brandProfileProvider);
        }, last: last);
      case SetupStepId.account:
      case SetupStepId.ai:
        await _advance(last: last);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final data = ref.watch(setupDataProvider);
    final Widget body;
    if (data is AsyncData<SetupData>) {
      _seed(data.value);
      body = _steps(context, l, data.value);
    } else if (data is AsyncError<SetupData>) {
      body = LoadError(state: data, onRetry: () => retrySetupData(ref));
    } else {
      body = Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [const CircularProgressIndicator(), const SizedBox(height: 16), Text(l.setup_loading)],
        ),
      );
    }
    return PopScope(
      // Opened with go('/setup'), there is nothing beneath it: Back leaves setup like "Do this
      // later" instead of closing the app.
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop || !mounted) return;
        context.go('/home');
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(l.setup_title),
          actions: [
            TextButton(
              key: const ValueKey('setup-later'),
              onPressed: () => context.go('/home'),
              child: Text(l.setup_later),
            ),
          ],
        ),
        body: body,
      ),
    );
  }

  Widget _steps(BuildContext context, AppLocalizations l, SetupData data) {
    final text = Theme.of(context).textTheme;
    final tokens = context.tokens;
    final items = data.items;
    final count = items.length;
    final index = (_index ?? 0).clamp(0, count - 1);
    final step = items[index];
    final last = index == count - 1;
    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(l.setup_intro, style: text.bodySmall),
          const SizedBox(height: 16),
          Card(
            margin: EdgeInsets.zero,
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(l.setup_progress(index + 1, count), style: text.labelSmall),
                  const SizedBox(height: 4),
                  Text(_stepTitle(l, step.id), key: const ValueKey('setup-step-title'), style: text.headlineSmall),
                  const SizedBox(height: 4),
                  Text(_stepBody(l, step.id), style: text.bodySmall),
                  const SizedBox(height: 16),
                  ..._stepContent(context, l, step, last),
                  if (_error != null) ...[
                    const SizedBox(height: 12),
                    Text(
                      _error!,
                      key: const ValueKey('setup-error'),
                      style: TextStyle(color: tokens.danger),
                    ),
                  ],
                  const SizedBox(height: 16),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      FilledButton(
                        key: const ValueKey('setup-next'),
                        onPressed: _busy ? null : () => _next(data, index, last: last),
                        child: Text(last ? l.setup_finish : l.setup_next),
                      ),
                      if (!last)
                        OutlinedButton(
                          key: const ValueKey('setup-skip'),
                          onPressed: _busy ? null : () => _advance(last: last),
                          child: Text(l.setup_skip),
                        ),
                      TextButton(
                        key: const ValueKey('setup-skip-all'),
                        onPressed: _busy ? null : _finish,
                        child: Text(l.setup_skip_setup),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  List<Widget> _stepContent(BuildContext context, AppLocalizations l, SetupChecklistItem step, bool last) {
    final text = Theme.of(context).textTheme;
    final hint = l.setup_continue(last ? l.setup_finish : l.setup_next);
    switch (step.id) {
      case SetupStepId.language:
        final shown = _pickedZone ?? ref.watch<String>(zoneProvider);
        return [
          if (AppLocale.multilingual) ...[
            Text(l.language_label, style: text.labelSmall),
            const SizedBox(height: 8),
            const LanguageSwitch(persist: true),
            const SizedBox(height: 16),
          ],
          Card(
            margin: EdgeInsets.zero,
            child: ListTile(
              key: const ValueKey('setup-zone-picker'),
              title: Text(l.setup_language_label),
              trailing: Text(shown, textDirection: TextDirection.ltr, style: text.labelMedium),
              onTap: _busy ? null : _pickZone,
            ),
          ),
        ];
      case SetupStepId.brand:
        return [
          TextField(
            key: const ValueKey('setup-brand-description'),
            controller: _description,
            textDirection: contentDirection(_description.text),
            onChanged: (_) => setState(() {}),
            minLines: 2,
            maxLines: 4,
            decoration: InputDecoration(labelText: l.brand_description),
          ),
          const SizedBox(height: 12),
          TextField(
            key: const ValueKey('setup-brand-audience'),
            controller: _audience,
            textDirection: contentDirection(_audience.text),
            onChanged: (_) => setState(() {}),
            minLines: 2,
            maxLines: 4,
            decoration: InputDecoration(labelText: l.brand_audience),
          ),
          const SizedBox(height: 12),
          TextField(
            key: const ValueKey('setup-brand-offerings'),
            controller: _offerings,
            textDirection: contentDirection(_offerings.text),
            onChanged: (_) => setState(() {}),
            minLines: 2,
            maxLines: 4,
            decoration: InputDecoration(labelText: l.brand_offerings),
          ),
          const SizedBox(height: 8),
          Text(l.setup_brand_more, style: text.bodySmall),
        ];
      case SetupStepId.account:
        return [
          if (step.done) ...[
            Text(l.setup_account_done, key: const ValueKey('setup-step-done'), style: text.titleSmall),
            const SizedBox(height: 4),
            Text(hint, style: text.bodySmall),
            const SizedBox(height: 8),
          ],
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: OutlinedButton(
              key: const ValueKey('setup-connect-account'),
              onPressed: _busy ? null : () => _goTo('/profile/accounts/connect'),
              child: Text(l.setup_account_action),
            ),
          ),
        ];
      case SetupStepId.ai:
        final added = widget.added;
        final test = added?.test;
        return [
          if (added != null && !added.works) ...[
            if (test != null) ...[AiTestResultText(result: test), const SizedBox(height: 4)],
            Text(
              test != null ? l.setup_ai_failed : l.setup_ai_untested,
              key: const ValueKey('setup-ai-problem'),
              style: text.bodyMedium,
            ),
            const SizedBox(height: 4),
            Text(hint, style: text.bodySmall),
            const SizedBox(height: 8),
          ] else if (step.done) ...[
            Text(l.setup_ai_done, key: const ValueKey('setup-step-done'), style: text.titleSmall),
            const SizedBox(height: 4),
            Text(hint, style: text.bodySmall),
            const SizedBox(height: 8),
          ],
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: OutlinedButton(
              key: const ValueKey('setup-add-ai'),
              onPressed: _busy ? null : () => _goTo('/profile/ai/new'),
              child: Text(l.setup_ai_action),
            ),
          ),
        ];
    }
  }
}
