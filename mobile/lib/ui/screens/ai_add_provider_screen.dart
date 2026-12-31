import 'dart:convert';

import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/repositories/ai_repository.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/ai.dart';
import 'package:postit/state/setup.dart';
import 'package:postit/ui/ai/ai_problems.dart';
import 'package:postit/ui/theme/tokens.dart';
import 'package:postit/ui/until_shown.dart';
import 'package:postit/ui/widgets/ai_gate.dart';
import 'package:postit/ui/widgets/auto_text.dart';
import 'package:postit/ui/widgets/secret_text_field.dart';
import 'package:url_launcher/url_launcher.dart';

class AiAddProviderScreen extends ConsumerStatefulWidget {
  const AiAddProviderScreen({super.key});

  @override
  ConsumerState<AiAddProviderScreen> createState() => _AiAddProviderScreenState();
}

class _AiAddProviderScreenState extends ConsumerState<AiAddProviderScreen> {
  final _keyController = TextEditingController();
  final _modelController = TextEditingController();
  final _opencodeController = TextEditingController();

  AiPresetDto? _preset;
  bool _custom = false;
  bool _notJson = false;
  bool _busy = false;
  Object? _error;

  bool get _choosing => _preset != null || _custom;

  @override
  void dispose() {
    _keyController.dispose();
    _modelController.dispose();
    _opencodeController.dispose();
    super.dispose();
  }

  String _cleanKey(String raw) => raw.replaceAll(RegExp(r'\s+'), '');

  void _choosePreset(AiPresetDto preset) {
    setState(() {
      _preset = preset;
      _custom = false;
      _error = null;
      _notJson = false;
      _keyController.clear();
      _modelController.clear();
      _opencodeController.clear();
    });
  }

  void _chooseCustom() {
    setState(() {
      _preset = null;
      _custom = true;
      _error = null;
      _notJson = false;
      _keyController.clear();
      _modelController.clear();
      _opencodeController.clear();
    });
  }

  void _chooseAnother() {
    setState(() {
      _preset = null;
      _custom = false;
      _error = null;
      _notJson = false;
      _keyController.clear();
      _modelController.clear();
      _opencodeController.clear();
    });
  }

  Future<void> _submit(Future<AiProviderDto> Function(AiRepository repo) create) async {
    final repo = ref.read(aiRepositoryProvider);
    final container = ProviderScope.containerOf(context, listen: false);
    setState(() {
      _busy = true;
      _error = null;
    });
    final AiProviderDto created;
    try {
      created = await create(repo);
    } on Object catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = e;
        });
      }
      return;
    }
    if (!mounted) {
      // The form is gone, and with it the controller that held the key. Do not charge the AI
      // bucket with a connection test nobody asked for anymore.
      container.invalidate(aiProvidersProvider);
      return;
    }
    // The key leaves the form before anything else happens.
    _keyController.clear();
    _opencodeController.clear();
    container.invalidate(aiProvidersProvider);
    AiTestResultDto? result;
    try {
      result = await repo.testProvider(created.id);
    } on Object {
      result = null;
    }
    if (!mounted) return;
    // Someone who opened another tab while the test ran stays there, and finds the provider on
    // coming back.
    await untilShown(context);
    if (!mounted) return;
    final back = ref.read(setupReturnPathProvider).take();
    if (back != null) {
      context.go(back, extra: AddedAiProvider(result));
    } else {
      context.go('/profile/ai/${created.id}', extra: result);
    }
  }

  void _submitPreset() {
    final preset = _preset;
    if (preset == null || _busy) return;
    final key = _cleanKey(_keyController.text);
    final model = _modelController.text.trim();
    _submit(
      (repo) => repo.createFromPreset(
        preset: preset.key,
        apiKey: key.isEmpty ? null : key,
        defaultModel: model.isEmpty ? null : model,
      ),
    );
  }

  void _submitCustom() {
    if (_busy) return;
    final Object? parsed;
    try {
      parsed = jsonDecode(_opencodeController.text);
    } on Object {
      setState(() => _notJson = true);
      return;
    }
    if (parsed is! Map<String, Object?>) {
      setState(() => _notJson = true);
      return;
    }
    setState(() => _notJson = false);
    final entry = Map<String, Object?>.from(parsed);
    _submit((repo) => repo.createFromOpencode(entry));
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return Scaffold(
      appBar: AppBar(title: Text(l.ai_add_title)),
      body: AiGate(child: _content(context, l)),
    );
  }

  Widget _content(BuildContext context, AppLocalizations l) {
    final presets = ref.watch(aiPresetsProvider).value ?? const <AiPresetDto>[];
    final hosted = [
      for (final preset in presets)
        if (!preset.local) preset,
    ];
    final local = [
      for (final preset in presets)
        if (preset.local && preset.available) preset,
    ];
    if (!_choosing) {
      return ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text(l.ai_add_intro, style: Theme.of(context).textTheme.bodySmall),
          const SizedBox(height: 16),
          if (hosted.isNotEmpty) ...[
            Text(l.ai_add_hosted, style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 8),
            for (final preset in hosted) ...[_presetCard(context, l, preset), const SizedBox(height: 8)],
          ],
          if (local.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(l.ai_add_local, style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 8),
            for (final preset in local) ...[_presetCard(context, l, preset), const SizedBox(height: 8)],
          ],
          const SizedBox(height: 8),
          Card(
            margin: EdgeInsets.zero,
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(l.ai_add_custom_card, style: Theme.of(context).textTheme.titleMedium),
                  const SizedBox(height: 4),
                  Text(l.ai_add_custom_hint, style: Theme.of(context).textTheme.bodySmall),
                  const SizedBox(height: 8),
                  FilledButton(
                    key: const ValueKey('ai-choose-custom'),
                    onPressed: _chooseCustom,
                    child: Text(l.ai_add_choose(l.ai_add_custom_card)),
                  ),
                ],
              ),
            ),
          ),
        ],
      );
    }
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        if (_preset case final preset?) _presetForm(context, l, preset) else _customForm(context, l),
        const SizedBox(height: 12),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: TextButton(
            key: const ValueKey('ai-choose-another'),
            onPressed: _busy ? null : _chooseAnother,
            child: Text(l.ai_add_another),
          ),
        ),
      ],
    );
  }

  Widget _presetCard(BuildContext context, AppLocalizations l, AiPresetDto preset) {
    final text = Theme.of(context).textTheme;
    final tokens = context.tokens;
    Future<void> openGuide() async {
      final uri = Uri.tryParse(preset.guideUrl);
      if (uri != null) await launchUrl(uri, mode: LaunchMode.externalApplication);
    }

    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            AutoDirectionText(preset.name, style: text.titleMedium),
            const SizedBox(height: 2),
            Wrap(
              spacing: 8,
              children: [
                Text(preset.protocol.toJson(), textDirection: TextDirection.ltr, style: text.bodySmall),
                if (preset.local) Text(l.ai_add_local_note, style: text.bodySmall),
              ],
            ),
            if (preset.subscriptionNote)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(l.ai_add_subscription, style: text.bodySmall?.copyWith(color: tokens.warning)),
              ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                TextButton.icon(
                  key: ValueKey('ai-guide-${preset.key}'),
                  onPressed: openGuide,
                  icon: const Icon(LucideIcons.externalLink, size: 16),
                  label: Text(l.ai_add_get_key),
                ),
                FilledButton(
                  key: ValueKey('ai-choose-${preset.key}'),
                  onPressed: () => _choosePreset(preset),
                  child: Text(l.ai_add_choose(isolate(preset.name))),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _presetForm(BuildContext context, AppLocalizations l, AiPresetDto preset) {
    final text = Theme.of(context).textTheme;
    final keyReady = preset.local || _cleanKey(_keyController.text).isNotEmpty;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AutoDirectionText(preset.name, style: text.headlineSmall),
        const SizedBox(height: 12),
        AiProblemList(error: _error, title: l.ai_add_problems),
        SecretTextField(
          fieldKey: const ValueKey('ai-key'),
          toggleKey: const ValueKey('ai-key-toggle'),
          controller: _keyController,
          labelText: preset.local ? l.ai_key_optional : l.ai_key_label,
          helperText: l.ai_key_help,
          textDirection: TextDirection.ltr,
          enabled: !_busy,
          onChanged: (_) => setState(() {}),
        ),
        const SizedBox(height: 12),
        TextField(
          key: const ValueKey('ai-default-model'),
          controller: _modelController,
          enabled: !_busy,
          textDirection: TextDirection.ltr,
          decoration: InputDecoration(labelText: l.ai_default_model_optional, helperText: l.ai_default_model_help),
        ),
        const SizedBox(height: 16),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: FilledButton(
            key: const ValueKey('ai-add-submit'),
            onPressed: !_busy && keyReady ? _submitPreset : null,
            child: Text(_busy ? l.ai_add_adding : l.ai_add_submit),
          ),
        ),
      ],
    );
  }

  Widget _customForm(BuildContext context, AppLocalizations l) {
    final tokens = context.tokens;
    final text = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AiProblemList(error: _error, title: l.ai_add_problems),
        TextField(
          key: const ValueKey('ai-opencode'),
          controller: _opencodeController,
          enabled: !_busy,
          minLines: 6,
          maxLines: 8,
          keyboardType: TextInputType.multiline,
          textDirection: TextDirection.ltr,
          autocorrect: false,
          enableSuggestions: false,
          style: const TextStyle(fontFamily: 'JetBrainsMono'),
          onChanged: (_) {
            if (_notJson) {
              setState(() => _notJson = false);
            } else {
              setState(() {});
            }
          },
          decoration: InputDecoration(
            labelText: l.ai_custom_label,
            helperText: l.ai_custom_help,
            alignLabelWithHint: true,
          ),
        ),
        if (_notJson)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(l.ai_custom_not_json, style: text.bodyMedium?.copyWith(color: tokens.danger)),
          ),
        const SizedBox(height: 16),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: FilledButton(
            key: const ValueKey('ai-custom-submit'),
            onPressed: !_busy && _opencodeController.text.trim().isNotEmpty ? _submitCustom : null,
            child: Text(l.ai_add_custom_submit),
          ),
        ),
      ],
    );
  }
}
