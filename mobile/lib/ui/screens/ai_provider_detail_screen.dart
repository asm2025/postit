import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/http/api_error.dart';
import 'package:postit/data/http/etag.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/ai.dart';
import 'package:postit/ui/ai/ai_failures.dart';
import 'package:postit/ui/ai/ai_generate_helpers.dart';
import 'package:postit/ui/ai/ai_problems.dart';
import 'package:postit/ui/theme/tokens.dart';
import 'package:postit/ui/until_shown.dart';
import 'package:postit/ui/widgets/ai_gate.dart';
import 'package:postit/ui/widgets/ai_model_list.dart';
import 'package:postit/ui/widgets/auto_text.dart';
import 'package:postit/ui/widgets/confirm_dialog.dart';
import 'package:postit/ui/widgets/label_text.dart';
import 'package:postit/ui/widgets/load_error.dart';
import 'package:postit/ui/widgets/secret_text_field.dart';

/// The picker's value for "type a model ID"; a real model ID never starts with a space.
const _anotherModel = ' another';

String? _dockerAddress(String? baseUrl) {
  if (baseUrl == null || baseUrl.isEmpty) return null;
  final uri = Uri.tryParse(baseUrl);
  if (uri == null || uri.host.isEmpty) return null;
  const loopback = {'localhost', '127.0.0.1', '::1', '[::1]'};
  if (!loopback.contains(uri.host.toLowerCase())) return null;
  return uri.replace(host: 'host.docker.internal').toString();
}

String _cleanKey(String raw) => raw.replaceAll(RegExp(r'\s+'), '');

class AiProviderDetailScreen extends ConsumerWidget {
  const AiProviderDetailScreen({super.key, required this.id, this.initialTest});

  final String id;
  final AiTestResultDto? initialTest;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppLocalizations.of(context);
    return Scaffold(
      appBar: AppBar(title: Text(l.ai_provider_title)),
      body: AiGate(
        child: _DetailLoader(id: id, initialTest: initialTest),
      ),
    );
  }
}

class _DetailLoader extends ConsumerStatefulWidget {
  const _DetailLoader({required this.id, this.initialTest});

  final String id;
  final AiTestResultDto? initialTest;

  @override
  ConsumerState<_DetailLoader> createState() => _DetailLoaderState();
}

class _DetailLoaderState extends ConsumerState<_DetailLoader> {
  bool _closing = false;

  @override
  Widget build(BuildContext context) {
    if (_closing) return const SizedBox.shrink();
    final provider = ref.watch(aiProviderDetailProvider(widget.id));
    final value = provider.value;
    if (value != null) {
      if (value is AiOwnerProviderDto) {
        return _DetailBody(
          key: ValueKey(value.id),
          provider: value,
          initialTest: widget.initialTest,
          onClosing: () => setState(() => _closing = true),
        );
      }
      return const _NotFound();
    }
    if (provider case AsyncError(:final error)) {
      if (error is ApiError && error.status == 404) return const _NotFound();
      return LoadError(state: provider, onRetry: () => ref.invalidate(aiProviderDetailProvider(widget.id)));
    }
    return const Center(child: CircularProgressIndicator());
  }
}

class _NotFound extends StatelessWidget {
  const _NotFound();

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(l.ai_provider_not_found, textAlign: TextAlign.center),
            const SizedBox(height: 12),
            TextButton(
              key: const ValueKey('ai-not-found-back'),
              onPressed: () => context.go('/profile/ai'),
              child: Text(l.ai_back_to_providers),
            ),
          ],
        ),
      ),
    );
  }
}

class _DetailBody extends ConsumerStatefulWidget {
  const _DetailBody({super.key, required this.provider, this.initialTest, required this.onClosing});

  final AiOwnerProviderDto provider;
  final AiTestResultDto? initialTest;
  final VoidCallback onClosing;

  @override
  ConsumerState<_DetailBody> createState() => _DetailBodyState();
}

class _DetailBodyState extends ConsumerState<_DetailBody> {
  late AiOwnerProviderDto _provider;
  late final TextEditingController _nameController;
  late final TextEditingController _addressController;
  final _keyController = TextEditingController();
  final _typedModelController = TextEditingController();

  AiTestResultDto? _result;
  Object? _testRequestError;
  Object? _renameError;
  Object? _addressError;
  Object? _keyError;
  Object? _modelError;
  Object? _makeDefaultError;
  Object? _deleteError;

  bool _testing = false;
  int _testSeq = 0;
  bool _renaming = false;
  bool _savingAddress = false;
  bool _savingKey = false;
  bool _savingModel = false;
  bool _makingDefault = false;
  bool _deleting = false;
  bool _keyReplaced = false;
  bool _typing = false;
  bool _showAll = false;

  @override
  void initState() {
    super.initState();
    _provider = widget.provider;
    _nameController = TextEditingController(text: widget.provider.name);
    _addressController = TextEditingController(text: widget.provider.baseUrl ?? '');
    _result = widget.initialTest;
  }

  @override
  void didUpdateWidget(covariant _DetailBody oldWidget) {
    super.didUpdateWidget(oldWidget);
    // While the provider reloads, the parent keeps handing back the same previous snapshot.
    // Ignore it so optimistic local updates survive until genuinely new data arrives.
    if (identical(oldWidget.provider, widget.provider)) return;
    final previous = oldWidget.provider;
    final next = widget.provider;
    _provider = next;
    if (_nameController.text.trim() == previous.name.trim() && next.name != previous.name) {
      _nameController.text = next.name;
    }
    if (_addressController.text.trim() == (previous.baseUrl ?? '').trim() &&
        (next.baseUrl ?? '') != (previous.baseUrl ?? '')) {
      _addressController.text = next.baseUrl ?? '';
    }
  }

  @override
  void dispose() {
    _nameController.dispose();
    _addressController.dispose();
    _keyController.dispose();
    _typedModelController.dispose();
    super.dispose();
  }

  Future<void> _runTest({bool clearResult = true}) async {
    final seq = ++_testSeq;
    setState(() {
      _testing = true;
      _testRequestError = null;
      if (clearResult) _result = null;
    });
    try {
      final result = await ref.read(aiRepositoryProvider).testProvider(_provider.id);
      if (mounted && seq == _testSeq) setState(() => _result = result);
    } on Object catch (e) {
      if (mounted && seq == _testSeq) setState(() => _testRequestError = e);
    } finally {
      if (mounted && seq == _testSeq) setState(() => _testing = false);
    }
  }

  /// Drops what a change made stale. It takes a container because the page may be closed by then,
  /// while the list under it stays.
  void _refresh(ProviderContainer container, String id, {bool models = false}) {
    container.invalidate(aiProvidersProvider);
    container.invalidate(aiProviderDetailProvider(id));
    if (models) container.invalidate(aiModelsProvider(id));
  }

  Future<void> _makeDefault() async {
    final container = ProviderScope.containerOf(context, listen: false);
    setState(() {
      _makingDefault = true;
      _makeDefaultError = null;
    });
    try {
      final updated =
          (await ref.read(aiRepositoryProvider).updateProvider(_provider.id, makeDefault: true)) as AiOwnerProviderDto;
      if (mounted) setState(() => _provider = updated);
      _refresh(container, updated.id);
    } on Object catch (e) {
      if (mounted) setState(() => _makeDefaultError = e);
    } finally {
      if (mounted) setState(() => _makingDefault = false);
    }
  }

  Future<void> _rename() async {
    final next = _nameController.text.trim();
    if (next.isEmpty || next == _provider.name) return;
    final container = ProviderScope.containerOf(context, listen: false);
    setState(() {
      _renaming = true;
      _renameError = null;
    });
    try {
      final updated =
          (await ref.read(aiRepositoryProvider).updateProvider(_provider.id, name: next)) as AiOwnerProviderDto;
      if (mounted) setState(() => _provider = updated);
      _refresh(container, updated.id);
    } on Object catch (e) {
      if (mounted) setState(() => _renameError = e);
    } finally {
      if (mounted) setState(() => _renaming = false);
    }
  }

  Future<void> _replaceKey() async {
    final key = _cleanKey(_keyController.text);
    if (key.isEmpty) return;
    final id = _provider.id;
    final container = ProviderScope.containerOf(context, listen: false);
    setState(() {
      _savingKey = true;
      _keyError = null;
    });
    final AiOwnerProviderDto updated;
    try {
      updated = (await ref.read(aiRepositoryProvider).updateProvider(id, apiKey: key)) as AiOwnerProviderDto;
    } on Object catch (e) {
      if (mounted) {
        setState(() {
          _savingKey = false;
          _keyError = e;
        });
      }
      return;
    }
    if (!mounted) {
      // The field is gone, and so is the controller that held the key.
      _refresh(container, id, models: true);
      return;
    }
    // The key leaves the field before anything else happens.
    _keyController.clear();
    setState(() {
      _provider = updated;
      _keyReplaced = true;
      _showAll = false;
    });
    ref.invalidate(aiProvidersProvider);
    ref.invalidate(aiProviderDetailProvider(id));
    await WidgetsBinding.instance.endOfFrame;
    container.invalidate(aiModelsProvider(id));
    if (mounted) setState(() => _savingKey = false);
  }

  Future<void> _saveAddress(String raw) async {
    final url = raw.trim();
    if (url.isEmpty) return;
    final id = _provider.id;
    final container = ProviderScope.containerOf(context, listen: false);
    setState(() {
      _savingAddress = true;
      _addressError = null;
    });
    final AiOwnerProviderDto updated;
    try {
      updated = (await ref.read(aiRepositoryProvider).updateProvider(id, baseUrl: url)) as AiOwnerProviderDto;
    } on Object catch (e) {
      if (mounted) {
        setState(() {
          _savingAddress = false;
          _addressError = e;
        });
      }
      return;
    }
    if (!mounted) {
      _refresh(container, id, models: true);
      return;
    }
    final nextAddress = updated.baseUrl ?? url;
    _addressController.text = nextAddress;
    setState(() {
      _provider = updated;
      _testSeq++;
      _testing = true;
      _result = null;
      _testRequestError = null;
      _showAll = false;
      _savingAddress = false;
    });
    ref.invalidate(aiProvidersProvider);
    ref.invalidate(aiProviderDetailProvider(id));
    await WidgetsBinding.instance.endOfFrame;
    container.invalidate(aiModelsProvider(id));
    if (!mounted) return;
    // A test started for the old address no longer applies; test the new one once.
    await _runTest();
  }

  Future<void> _saveDefault(PatchField<String> field, {bool clearTyped = false}) async {
    final container = ProviderScope.containerOf(context, listen: false);
    setState(() {
      _savingModel = true;
      _modelError = null;
    });
    try {
      final updated =
          (await ref.read(aiRepositoryProvider).updateProvider(_provider.id, defaultModel: field))
              as AiOwnerProviderDto;
      if (mounted) {
        if (clearTyped) _typedModelController.clear();
        setState(() {
          if (clearTyped) _typing = false;
          _provider = updated;
        });
      }
      _refresh(container, updated.id);
    } on Object catch (e) {
      if (mounted) setState(() => _modelError = e);
    } finally {
      if (mounted) setState(() => _savingModel = false);
    }
  }

  Future<void> _delete() async {
    final l = AppLocalizations.of(context);
    final ok = await confirmAction(
      context,
      title: l.ai_provider_delete_title,
      body: l.ai_provider_delete_description,
      confirmText: l.ai_provider_delete_confirm(isolate(_provider.name)),
    );
    if (!ok || !mounted) return;
    final id = _provider.id;
    final container = ProviderScope.containerOf(context, listen: false);
    setState(() {
      _deleting = true;
      _deleteError = null;
    });
    try {
      await ref.read(aiRepositoryProvider).deleteProvider(id);
    } on Object catch (e) {
      if (mounted) {
        setState(() {
          _deleting = false;
          _deleteError = e;
        });
      }
      return;
    }
    container.invalidate(aiProvidersProvider);
    // Someone who opened another tab meanwhile stays there.
    if (mounted) await untilShown(context);
    if (mounted) {
      widget.onClosing();
      context.go('/profile/ai');
      await WidgetsBinding.instance.endOfFrame;
    }
    container.invalidate(aiProviderDetailProvider(id));
    container.invalidate(aiModelsProvider(id));
  }

  Widget _fact(BuildContext context, String label, Widget value) {
    final text = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(width: 110, child: Text(label, style: text.labelSmall)),
          Expanded(child: value),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final text = Theme.of(context).textTheme;
    final tokens = context.tokens;
    final presets = ref.watch(aiPresetsProvider).value ?? const <AiPresetDto>[];
    final modelsState = _showAll ? ref.watch(aiModelsProvider(_provider.id)) : null;
    final liveList = modelsState?.value;
    final models = liveList?.models ?? _provider.models;
    final chosen = _provider.defaultModel ?? '';
    final known = models.isNotEmpty;
    final ordered = orderedModels(models);
    final chosenInList = ordered.any((model) => model.id == chosen);
    bool localPreset = false;
    for (final preset in presets) {
      if (preset.key == _provider.preset) {
        localPreset = preset.local;
        break;
      }
    }
    final dockerUrl = localPreset ? _dockerAddress(_provider.baseUrl) : null;
    final modelsLoading = modelsState?.isLoading ?? false;
    final modelsError = modelsState?.hasError == true ? modelsState!.error : null;
    final newAddress = _addressController.text.trim();
    final addressChanged = newAddress.isNotEmpty && newAddress != _provider.baseUrl;
    final canRename =
        !_renaming && _nameController.text.trim().isNotEmpty && _nameController.text.trim() != _provider.name;
    final canSaveKey = !_savingKey && _cleanKey(_keyController.text).isNotEmpty;
    final canSaveModel = !_savingModel && _typedModelController.text.trim().isNotEmpty;

    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AutoDirectionText(_provider.name, style: text.headlineMedium),
          const SizedBox(height: 12),
          Card(
            margin: EdgeInsets.zero,
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                children: [
                  _fact(
                    context,
                    l.ai_provider_fact_preset,
                    AutoDirectionText(presetName(context, _provider.preset, presets)),
                  ),
                  _fact(
                    context,
                    l.ai_provider_fact_protocol,
                    Text(_provider.protocol.toJson(), textDirection: TextDirection.ltr),
                  ),
                  _fact(
                    context,
                    l.ai_provider_fact_base_url,
                    _provider.baseUrl == null || _provider.baseUrl!.isEmpty
                        ? Text(l.ai_provider_none)
                        : Text(_provider.baseUrl!, textDirection: TextDirection.ltr),
                  ),
                  _fact(
                    context,
                    l.ai_provider_fact_key,
                    Text(_provider.hasKey ? l.ai_provider_key_set : l.ai_provider_key_none),
                  ),
                  _fact(
                    context,
                    l.ai_provider_fact_headers,
                    _provider.headerNames.isEmpty
                        ? Text(l.ai_provider_none)
                        : Text(_provider.headerNames.join(', '), textDirection: TextDirection.ltr),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              OutlinedButton(
                key: const ValueKey('ai-test'),
                onPressed: _testing ? null : _runTest,
                child: Text(_testing ? l.ai_provider_testing : l.ai_provider_test),
              ),
              if (_provider.isDefault)
                Text(l.ai_provider_is_default, style: text.labelMedium?.copyWith(color: tokens.accentStrong))
              else
                OutlinedButton(
                  key: const ValueKey('ai-make-default'),
                  onPressed: _makingDefault ? null : _makeDefault,
                  child: Text(l.ai_provider_make_default),
                ),
            ],
          ),
          if (_result case final result?)
            Padding(padding: const EdgeInsets.only(top: 8), child: _testResult(context, l, result)),
          if (_testRequestError case final error?)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: AiErrorBanner(error: error),
            ),
          if (_makeDefaultError case final error?)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: AiProblemList(error: error, title: l.ai_provider_problems),
            ),
          const SizedBox(height: 20),
          Text(l.ai_provider_name, style: text.titleMedium),
          const SizedBox(height: 6),
          TextField(
            key: const ValueKey('ai-name'),
            controller: _nameController,
            enabled: !_renaming,
            textDirection: contentDirection(_nameController.text),
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(hintText: l.ai_provider_name),
          ),
          const SizedBox(height: 8),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: OutlinedButton(
              key: const ValueKey('ai-rename'),
              onPressed: canRename ? _rename : null,
              child: Text(l.ai_provider_rename),
            ),
          ),
          if (_renameError case final error?)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: AiProblemList(error: error, title: l.ai_provider_problems),
            ),
          const SizedBox(height: 20),
          Text(l.ai_provider_address, style: text.titleMedium),
          const SizedBox(height: 6),
          TextField(
            key: const ValueKey('ai-address'),
            controller: _addressController,
            enabled: !_savingAddress,
            textDirection: TextDirection.ltr,
            keyboardType: TextInputType.url,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(hintText: l.ai_provider_address),
          ),
          const SizedBox(height: 8),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: OutlinedButton(
              key: const ValueKey('ai-save-address'),
              onPressed: !_savingAddress && addressChanged ? () => _saveAddress(_addressController.text) : null,
              child: Text(l.ai_provider_save_address),
            ),
          ),
          if (dockerUrl != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(l.ai_provider_docker_hint, style: text.bodySmall),
                  const SizedBox(height: 4),
                  Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        dockerUrl,
                        textDirection: TextDirection.ltr,
                        style: text.bodySmall?.copyWith(fontFamily: 'JetBrainsMono'),
                      ),
                      TextButton(
                        key: const ValueKey('ai-use-address'),
                        onPressed: _savingAddress ? null : () => _saveAddress(dockerUrl),
                        child: Text(l.ai_provider_use_address),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          if (_addressError case final error?)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: AiProblemList(error: error, title: l.ai_provider_problems),
            ),
          const SizedBox(height: 20),
          SecretTextField(
            fieldKey: const ValueKey('ai-replace-key'),
            toggleKey: const ValueKey('ai-replace-key-toggle'),
            controller: _keyController,
            labelText: l.ai_provider_replace_key,
            textDirection: TextDirection.ltr,
            enabled: !_savingKey,
            onChanged: (_) => setState(() => _keyReplaced = false),
          ),
          const SizedBox(height: 8),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: OutlinedButton(
              key: const ValueKey('ai-save-key'),
              onPressed: canSaveKey ? _replaceKey : null,
              child: Text(l.ai_provider_save_key),
            ),
          ),
          if (_keyReplaced)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(l.ai_provider_key_replaced, style: text.bodySmall?.copyWith(color: tokens.inkMuted)),
            ),
          if (_keyError case final error?)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: AiProblemList(error: error, title: l.ai_provider_problems),
            ),
          const SizedBox(height: 20),
          if (known)
            InputDecorator(
              decoration: InputDecoration(labelText: l.ai_default_model_label),
              child: DropdownButtonHideUnderline(
                child: DropdownButton<String>(
                  key: const ValueKey('ai-default-model-dropdown'),
                  value: _typing ? _anotherModel : chosen,
                  isExpanded: true,
                  items: [
                    DropdownMenuItem(value: '', child: Text(l.ai_default_model_none)),
                    for (final model in ordered)
                      DropdownMenuItem(
                        value: model.id,
                        child: Text(
                          model.kind == AiModelKindDto.text ? model.id : '${model.id} (${l.ai_models_other})',
                          textDirection: TextDirection.ltr,
                        ),
                      ),
                    if (chosen.isNotEmpty && !chosenInList)
                      DropdownMenuItem(
                        value: chosen,
                        child: Text(chosen, textDirection: TextDirection.ltr),
                      ),
                    DropdownMenuItem(value: _anotherModel, child: Text(l.ai_default_model_another)),
                  ],
                  onChanged: _savingModel
                      ? null
                      : (value) {
                          if (value == null) return;
                          if (value == _anotherModel) {
                            setState(() => _typing = true);
                            return;
                          }
                          setState(() => _typing = false);
                          if (value == chosen) return;
                          _saveDefault(
                            value.isEmpty ? const PatchField<String>.clear() : PatchField<String>.set(value),
                          );
                        },
                ),
              ),
            )
          else
            Text(l.ai_default_model_label, style: text.titleMedium),
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(l.ai_default_model_help, style: text.bodySmall),
          ),
          if (!known || _typing) ...[
            const SizedBox(height: 8),
            Text(l.ai_default_model_id, style: text.labelSmall),
            const SizedBox(height: 4),
            TextField(
              key: const ValueKey('ai-model-id'),
              controller: _typedModelController,
              enabled: !_savingModel,
              textDirection: TextDirection.ltr,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(helperText: l.ai_default_model_id_help),
            ),
            const SizedBox(height: 8),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: OutlinedButton(
                key: const ValueKey('ai-model-save'),
                onPressed: canSaveModel
                    ? () => _saveDefault(PatchField<String>.set(_typedModelController.text.trim()), clearTyped: true)
                    : null,
                child: Text(l.ai_default_model_save),
              ),
            ),
          ],
          if (_modelError case final error?)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: AiProblemList(error: error, title: l.ai_provider_problems),
            ),
          const SizedBox(height: 24),
          Text(l.ai_provider_models_title, style: text.titleLarge),
          const SizedBox(height: 8),
          if (liveList != null)
            AiModelList(list: liveList, selectedModelId: chosen)
          else ...[
            AiModelList(
              list: AiModelListDto(models: _provider.models),
              selectedModelId: chosen,
            ),
            if (_provider.listsModels) ...[
              const SizedBox(height: 8),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: OutlinedButton(
                  key: const ValueKey('ai-show-models'),
                  onPressed: modelsLoading
                      ? null
                      : () {
                          if (modelsError != null) {
                            ref.invalidate(aiModelsProvider(_provider.id));
                          } else {
                            setState(() => _showAll = true);
                          }
                        },
                  child: Text(modelsLoading ? l.ai_provider_loading_models : l.ai_provider_show_models),
                ),
              ),
            ],
            if (modelsError != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: AiErrorBanner(error: modelsError),
              ),
          ],
          const SizedBox(height: 24),
          LabelText(l.profile_danger_zone, color: tokens.danger),
          const SizedBox(height: 4),
          Text(l.ai_provider_delete_description, style: text.bodySmall),
          const SizedBox(height: 8),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: OutlinedButton(
              key: const ValueKey('ai-delete'),
              style: OutlinedButton.styleFrom(foregroundColor: tokens.danger),
              onPressed: _deleting ? null : _delete,
              child: Text(l.action_delete),
            ),
          ),
          if (_deleteError case final error?)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: AiErrorBanner(error: error),
            ),
        ],
      ),
    );
  }

  Widget _testResult(BuildContext context, AppLocalizations l, AiTestResultDto result) {
    final text = Theme.of(context).textTheme;
    final tokens = context.tokens;
    if (result.ok) {
      final found = result.modelsFound;
      return Text(found != null ? l.ai_provider_test_ok_models(found) : l.ai_provider_test_ok, style: text.bodyMedium);
    }
    final reason = result.reason;
    final message = result.providerMessage;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          reason != null ? failureText(context, reason) : l.ai_provider_test_failed,
          style: text.bodyMedium?.copyWith(color: tokens.danger),
        ),
        if (message != null && message.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Wrap(
              spacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(l.ai_provider_said, style: text.bodySmall?.copyWith(color: tokens.inkMuted)),
                AutoDirectionText('“$message”', style: text.bodySmall?.copyWith(color: tokens.inkMuted)),
              ],
            ),
          ),
      ],
    );
  }
}
