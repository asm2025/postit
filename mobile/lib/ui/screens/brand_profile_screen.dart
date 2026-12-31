import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/brand_profile.dart';
import 'package:postit/state/locale.dart';
import 'package:postit/state/workspace.dart';
import 'package:postit/ui/errors/messages.dart';
import 'package:postit/ui/theme/tokens.dart';
import 'package:postit/ui/widgets/auto_text.dart';
import 'package:postit/ui/widgets/load_error.dart';

/// The brand profile the owner writes for the drafter; read-only below `edit`.
class BrandProfileScreen extends ConsumerStatefulWidget {
  const BrandProfileScreen({super.key});

  @override
  ConsumerState<BrandProfileScreen> createState() => _BrandProfileScreenState();
}

class _BrandProfileScreenState extends ConsumerState<BrandProfileScreen> {
  /// The workspace and profile of the last finished load: a failed reload keeps the form while a
  /// switch to another workspace never shows the workspace before it.
  String? _lastOwner;
  BrandProfileDto? _lastProfile;

  /// Home's checklist keeps a loaded profile for the whole session, and it may have changed
  /// elsewhere since. The form fills once and a save replaces the whole profile, so the kept one
  /// must never fill it: it is loaded again first.
  late bool _kept = ref.read(brandProfileProvider.exists) && !ref.read(brandProfileProvider).isLoading;

  @override
  void initState() {
    super.initState();
    if (_kept) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _kept = false;
        ref.invalidate(brandProfileProvider);
      });
    }
    ref.listenManual<AsyncValue<BrandProfileDto>>(brandProfileProvider, (_, next) {
      if (!_kept && next is AsyncData<BrandProfileDto> && !next.isLoading) {
        _lastOwner = ref.read(activeWorkspaceOwnerIdProvider);
        _lastProfile = next.value;
      }
    }, fireImmediately: true);
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final access = ref.watch(workspaceAccessProvider);
    final canEdit = access.atLeast(DelegatedLevel.edit);
    final profile = ref.watch(brandProfileProvider);
    final owner = ref.watch(activeWorkspaceOwnerIdProvider);
    final shown = profile is! AsyncLoading && _lastOwner == owner ? _lastProfile : null;
    return Scaffold(
      appBar: AppBar(title: Text(l.brand_title)),
      body: shown != null
          ? _BrandForm(key: ValueKey('brand-form-${owner ?? 'own'}'), profile: shown, canEdit: canEdit)
          : profile is AsyncError<BrandProfileDto>
          ? LoadError(state: profile, onRetry: () => ref.invalidate(brandProfileProvider))
          : const Center(child: CircularProgressIndicator()),
    );
  }
}

class _BrandForm extends ConsumerStatefulWidget {
  const _BrandForm({super.key, required this.profile, required this.canEdit});

  final BrandProfileDto profile;
  final bool canEdit;

  @override
  ConsumerState<_BrandForm> createState() => _BrandFormState();
}

class _BrandFormState extends ConsumerState<_BrandForm> {
  late final TextEditingController _description;
  late final TextEditingController _audience;
  late final TextEditingController _offerings;
  final _avoidInput = TextEditingController();
  late final List<String> _avoidWords;
  String? _language;
  late final List<TextEditingController> _examples;
  bool _saving = false;
  bool _saved = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final profile = widget.profile;
    _description = TextEditingController(text: profile.description);
    _audience = TextEditingController(text: profile.audience);
    _offerings = TextEditingController(text: profile.offerings);
    _avoidWords = [...profile.avoidWords];
    _language = profile.defaultLanguage;
    _examples = [for (final example in profile.examples) TextEditingController(text: example)];
  }

  @override
  void dispose() {
    _description.dispose();
    _audience.dispose();
    _offerings.dispose();
    _avoidInput.dispose();
    for (final controller in _examples) {
      controller.dispose();
    }
    super.dispose();
  }

  void _changed() => setState(() => _saved = false);

  void _addWords() {
    final entries = _avoidInput.text.split(RegExp(r'[,\n]'));
    final lowered = _avoidWords.map((w) => w.toLowerCase()).toSet();
    for (final entry in entries) {
      final word = entry.trim();
      if (word.isEmpty) continue;
      if (lowered.add(word.toLowerCase())) _avoidWords.add(word);
    }
    _avoidInput.clear();
    _changed();
  }

  void _removeWord(String word) {
    setState(() {
      _avoidWords.remove(word);
      _saved = false;
    });
  }

  void _addExample() {
    setState(() {
      _examples.add(TextEditingController());
      _saved = false;
    });
  }

  void _removeExample(int index) {
    setState(() {
      _examples.removeAt(index).dispose();
      _saved = false;
    });
  }

  Future<void> _save() async {
    setState(() {
      _saving = true;
      _error = null;
      _saved = false;
    });
    final container = ProviderScope.containerOf(context, listen: false);
    try {
      await ref
          .read(brandProfileRepositoryProvider)
          .put(
            description: _description.text,
            audience: _audience.text,
            offerings: _offerings.text,
            avoidWords: List.unmodifiable(_avoidWords),
            defaultLanguage: _language,
            examples: [for (final example in _examples) example.text],
          );
      // Also when the user left the screen while the save ran: the checklist and other readers
      // must see the saved profile. The form keeps its state through the reload because its key
      // holds only the workspace.
      container.invalidate(brandProfileProvider);
      if (mounted) {
        setState(() {
          _saving = false;
          _saved = true;
        });
      }
    } on Object catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = messageFor(context, e);
        });
      }
    }
  }

  Widget _contentField({
    required Key key,
    required TextEditingController controller,
    required String label,
    required bool multiline,
  }) => Padding(
    padding: const EdgeInsets.only(bottom: 16),
    child: TextField(
      key: key,
      controller: controller,
      enabled: widget.canEdit,
      maxLines: multiline ? 4 : 1,
      minLines: multiline ? 2 : 1,
      textDirection: contentDirection(controller.text),
      decoration: InputDecoration(labelText: label),
      onChanged: (_) => _changed(),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final text = Theme.of(context).textTheme;
    final tokens = context.tokens;
    final languages = [for (final locale in AppLocale.values) (value: locale.apiTag, label: locale.nativeName)];
    final knownLanguage = _language == null || languages.any((entry) => entry.value == _language);
    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(l.brand_intro, style: text.bodySmall),
          const SizedBox(height: 16),
          _contentField(
            key: const ValueKey('brand-description'),
            controller: _description,
            label: l.brand_description,
            multiline: true,
          ),
          _contentField(
            key: const ValueKey('brand-audience'),
            controller: _audience,
            label: l.brand_audience,
            multiline: true,
          ),
          _contentField(
            key: const ValueKey('brand-offerings'),
            controller: _offerings,
            label: l.brand_offerings,
            multiline: true,
          ),
          Text(l.brand_avoid, style: text.labelMedium),
          const SizedBox(height: 4),
          if (_avoidWords.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final word in _avoidWords)
                    InputChip(
                      key: ValueKey('brand-word-$word'),
                      label: AutoDirectionText(word),
                      deleteIcon: widget.canEdit ? const Icon(LucideIcons.x, size: 16) : null,
                      onDeleted: widget.canEdit ? () => _removeWord(word) : null,
                    ),
                ],
              ),
            ),
          Row(
            children: [
              Expanded(
                child: TextField(
                  key: const ValueKey('brand-avoid-input'),
                  controller: _avoidInput,
                  enabled: widget.canEdit,
                  textDirection: contentDirection(_avoidInput.text),
                  decoration: InputDecoration(hintText: l.brand_avoid),
                  onChanged: (_) => _changed(),
                  onSubmitted: widget.canEdit ? (_) => _addWords() : null,
                ),
              ),
              if (widget.canEdit)
                IconButton(
                  key: const ValueKey('brand-add-word'),
                  tooltip: l.brand_add_word,
                  icon: const Icon(LucideIcons.plus, size: 20),
                  onPressed: _addWords,
                ),
            ],
          ),
          const SizedBox(height: 16),
          DropdownButtonFormField<String>(
            key: const ValueKey('brand-language'),
            initialValue: _language ?? '',
            isExpanded: true,
            decoration: InputDecoration(labelText: l.brand_default_language),
            items: [
              DropdownMenuItem(value: '', child: Text(l.brand_no_language)),
              for (final language in languages) DropdownMenuItem(value: language.value, child: Text(language.label)),
              if (!knownLanguage) DropdownMenuItem(value: _language, child: Text(_language!)),
            ],
            onChanged: widget.canEdit
                ? (value) {
                    setState(() {
                      _language = value == null || value.isEmpty ? null : value;
                      _saved = false;
                    });
                  }
                : null,
          ),
          const SizedBox(height: 16),
          Text(l.brand_examples, style: text.labelMedium),
          const SizedBox(height: 4),
          Text(l.brand_examples_hint, style: text.bodySmall),
          const SizedBox(height: 8),
          for (var i = 0; i < _examples.length; i++)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: TextField(
                      key: ValueKey('brand-example-$i'),
                      controller: _examples[i],
                      enabled: widget.canEdit,
                      maxLines: 3,
                      minLines: 2,
                      textDirection: contentDirection(_examples[i].text),
                      decoration: InputDecoration(labelText: l.brand_example(i + 1)),
                      onChanged: (_) => _changed(),
                    ),
                  ),
                  if (widget.canEdit)
                    IconButton(
                      key: ValueKey('brand-remove-example-$i'),
                      tooltip: l.brand_remove_example(i + 1),
                      icon: const Icon(LucideIcons.x, size: 20),
                      onPressed: () => _removeExample(i),
                    ),
                ],
              ),
            ),
          if (widget.canEdit) ...[
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: OutlinedButton(
                key: const ValueKey('brand-add-example'),
                onPressed: _examples.length < 5 ? _addExample : null,
                child: Text(l.brand_add_example),
              ),
            ),
            const SizedBox(height: 16),
            if (_error case final error?)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(error, style: text.bodySmall?.copyWith(color: tokens.danger)),
              ),
            if (_saved)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(l.brand_saved, style: text.bodySmall?.copyWith(color: tokens.success)),
              ),
            FilledButton(
              key: const ValueKey('brand-save'),
              onPressed: _saving ? null : _save,
              child: Text(l.action_save),
            ),
          ],
        ],
      ),
    );
  }
}
