import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/http/api_error.dart';
import 'package:postit/data/http/etag.dart';
import 'package:postit/data/repositories/contacts_repository.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/contacts.dart';
import 'package:postit/ui/errors/messages.dart';
import 'package:postit/ui/errors/show_error.dart';
import 'package:postit/ui/format.dart';
import 'package:postit/ui/labels.dart';
import 'package:postit/ui/theme/tokens.dart';
import 'package:postit/ui/widgets/auto_text.dart';
import 'package:postit/ui/widgets/code_point_limit_formatter.dart';
import 'package:postit/ui/widgets/status_badge.dart';

/// A value of a custom field as text: strings as they are, anything else as JSON.
String fieldValueText(Object? value) => value is String ? value : jsonEncode(value);

/// The inputs a validation `field` can mark, looked up by the API field name in [_apiFields].
enum _Input { email, firstName, lastName, name, locale, consentSource, tags, fields }

const _apiFields = <String, _Input>{
  'email': _Input.email,
  'first_name': _Input.firstName,
  'last_name': _Input.lastName,
  'name': _Input.name,
  'locale': _Input.locale,
  'consent_source': _Input.consentSource,
  'tags': _Input.tags,
  'fields': _Input.fields,
};

class _FieldRow {
  _FieldRow({required String key, required String value, this.originalKey, this.originalValue})
    : keyController = TextEditingController(text: key),
      valueController = TextEditingController(text: value),
      initialDisplay = value;

  final TextEditingController keyController;
  final TextEditingController valueController;
  final String? originalKey;
  final Object? originalValue;
  final String initialDisplay;

  void dispose() {
    keyController.dispose();
    valueController.dispose();
  }
}

bool _sameList(List<String> a, List<String> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

bool _deepEquals(Object? a, Object? b) {
  if (identical(a, b)) return true;
  if (a is Map && b is Map) {
    if (a.length != b.length) return false;
    for (final entry in a.entries) {
      if (!b.containsKey(entry.key)) return false;
      if (!_deepEquals(entry.value, b[entry.key])) return false;
    }
    return true;
  }
  if (a is List && b is List) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!_deepEquals(a[i], b[i])) return false;
    }
    return true;
  }
  return a == b;
}

Future<ContactDto?> showContactFormSheet(BuildContext context, {ContactDto? existing}) =>
    showModalBottomSheet<ContactDto>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      // A swipe closes a sheet without asking its PopScope, even while it saves.
      enableDrag: false,
      builder: (sheetContext) => Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(sheetContext).bottom),
        child: SafeArea(
          top: false,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(sheetContext).height * 0.9),
            child: _ContactFormSheet(existing: existing),
          ),
        ),
      ),
    );

class _ContactFormSheet extends ConsumerStatefulWidget {
  const _ContactFormSheet({this.existing});
  final ContactDto? existing;

  @override
  ConsumerState<_ContactFormSheet> createState() => _ContactFormSheetState();
}

class _ContactFormSheetState extends ConsumerState<_ContactFormSheet> {
  late final TextEditingController _email;
  late final TextEditingController _firstName;
  late final TextEditingController _lastName;
  late final TextEditingController _locale;
  late final TextEditingController _source;
  final _tagInput = TextEditingController();
  final _tagFocus = FocusNode();
  late final List<String> _tags;
  late final List<_FieldRow> _rows;
  DateTime? _consentDay;
  late ContactStatusDto _status;
  bool _busy = false;
  String? _error;
  ApiError? _failure;

  ContactDto? get _existing => widget.existing;

  bool get _settable =>
      _existing == null ||
      _existing!.status == ContactStatusDto.subscribed ||
      _existing!.status == ContactStatusDto.unsubscribed;

  bool get _unsubscribing =>
      _existing != null && _settable && _status == ContactStatusDto.unsubscribed && _existing!.status != _status;

  @override
  void initState() {
    super.initState();
    final existing = widget.existing;
    _email = TextEditingController(text: existing?.email ?? '');
    _firstName = TextEditingController(text: existing?.firstName ?? '');
    _lastName = TextEditingController(text: existing?.lastName ?? '');
    _locale = TextEditingController(text: existing?.locale ?? '');
    _source = TextEditingController(text: existing?.consentSource ?? '');
    _tags = [...?existing?.tags];
    _tagFocus.addListener(_onTagFocusChanged);
    _rows = [
      if (existing != null)
        for (final entry in existing.fields.additionalProperties.entries)
          _FieldRow(
            key: entry.key,
            value: fieldValueText(entry.value),
            originalKey: entry.key,
            originalValue: entry.value,
          ),
    ];
    final consentAt = existing?.consentAt?.toUtc();
    _consentDay = consentAt == null ? null : DateTime.utc(consentAt.year, consentAt.month, consentAt.day);
    _status = existing?.status ?? ContactStatusDto.subscribed;
  }

  @override
  void dispose() {
    _email.dispose();
    _firstName.dispose();
    _lastName.dispose();
    _locale.dispose();
    _source.dispose();
    _tagFocus.removeListener(_onTagFocusChanged);
    _tagFocus.dispose();
    _tagInput.dispose();
    for (final row in _rows) {
      row.dispose();
    }
    super.dispose();
  }

  void _commitTags(Iterable<String> rawTags) {
    final lowered = _tags.map((tag) => tag.toLowerCase()).toSet();
    var added = false;
    for (final raw in rawTags) {
      final tag = raw.trim();
      if (tag.isEmpty) continue;
      if (lowered.add(tag.toLowerCase())) {
        _tags.add(tag);
        added = true;
      }
    }
    if (added && mounted) setState(() {});
  }

  void _commitDraft() {
    final text = _tagInput.text;
    if (text.trim().isNotEmpty) _commitTags([text]);
    if (text.isNotEmpty) _tagInput.clear();
    if (text.isNotEmpty && mounted) setState(() {});
  }

  void _onTagChanged(String value) {
    final parts = value.split(',');
    if (parts.length > 1) {
      final rest = parts.removeLast();
      _commitTags(parts);
      _tagInput.value = TextEditingValue(
        text: rest,
        selection: TextSelection.collapsed(offset: rest.length),
      );
    }
    setState(() {});
  }

  void _onTagFocusChanged() {
    if (!_tagFocus.hasFocus) _commitDraft();
  }

  void _removeTag(int index) => setState(() => _tags.removeAt(index));

  void _addRow() => setState(() => _rows.add(_FieldRow(key: '', value: '')));

  void _removeRow(int index) {
    final row = _rows.removeAt(index);
    setState(() {});
    WidgetsBinding.instance.addPostFrameCallback((_) => row.dispose());
  }

  Future<void> _pickConsentDay() async {
    final initial = _consentDay;
    final now = DateTime.now();
    final local = initial == null
        ? DateTime(now.year, now.month, now.day)
        : DateTime(initial.year, initial.month, initial.day);
    final picked = await showDatePicker(
      context: context,
      initialDate: local,
      firstDate: DateTime(1900),
      lastDate: DateTime(2100),
    );
    if (picked != null && mounted) {
      setState(() => _consentDay = DateTime.utc(picked.year, picked.month, picked.day));
    }
  }

  Map<String, Object?> _buildFields({required bool preserveOriginal}) {
    final out = <String, Object?>{};
    for (final row in _rows) {
      final key = row.keyController.text.trim();
      if (key.isEmpty) continue;
      final valueText = row.valueController.text;
      if (preserveOriginal && row.originalKey == key && row.initialDisplay == valueText) {
        out[key] = row.originalValue;
      } else {
        out[key] = valueText;
      }
    }
    return out;
  }

  Future<ContactDto> _create(ContactsRepository repo) {
    final first = _firstName.text.trim();
    final last = _lastName.text.trim();
    final locale = _locale.text.trim();
    final fields = _buildFields(preserveOriginal: false);
    return repo.create(
      CreateContactRequest(
        email: _email.text.trim(),
        consentSource: _source.text.trim(),
        firstName: first.isEmpty ? null : first,
        lastName: last.isEmpty ? null : last,
        locale: locale.isEmpty ? null : locale,
        tags: _tags.isEmpty ? null : List.of(_tags),
        fields: fields.isEmpty ? null : CreateContactRequestFields(additionalProperties: fields),
        consentAt: _consentDay,
      ),
    );
  }

  Future<ContactDto?> _update(ContactsRepository repo) async {
    final existing = _existing!;
    final first = _firstName.text.trim();
    final last = _lastName.text.trim();
    final locale = _locale.text.trim();
    final firstName = first == (existing.firstName ?? '')
        ? const PatchField<String>.keep()
        : first.isEmpty
        ? const PatchField<String>.clear()
        : PatchField<String>.set(first);
    final lastName = last == (existing.lastName ?? '')
        ? const PatchField<String>.keep()
        : last.isEmpty
        ? const PatchField<String>.clear()
        : PatchField<String>.set(last);
    final localeField = locale == (existing.locale ?? '')
        ? const PatchField<String>.keep()
        : locale.isEmpty
        ? const PatchField<String>.clear()
        : PatchField<String>.set(locale);
    final tagsChanged = !_sameList(_tags, existing.tags);
    final builtFields = _buildFields(preserveOriginal: true);
    final fieldsChanged = !_deepEquals(builtFields, existing.fields.additionalProperties);
    final source = _source.text.trim();
    final consentSource = source.isNotEmpty && source != (existing.consentSource ?? '') ? source : null;
    final existingDay = existing.consentAt?.toUtc();
    final existingDayNorm = existingDay == null
        ? null
        : DateTime.utc(existingDay.year, existingDay.month, existingDay.day);
    final consentAt = _consentDay != null && _consentDay != existingDayNorm ? _consentDay : null;
    final status = _settable && _status != existing.status ? _status : null;

    final unchanged =
        firstName is PatchFieldKeep<String> &&
        lastName is PatchFieldKeep<String> &&
        localeField is PatchFieldKeep<String> &&
        !tagsChanged &&
        !fieldsChanged &&
        consentSource == null &&
        consentAt == null &&
        status == null;
    if (unchanged) {
      if (mounted) Navigator.of(context).pop();
      return null;
    }
    return repo.update(
      existing.id,
      firstName: firstName,
      lastName: lastName,
      locale: localeField,
      consentSource: consentSource,
      consentAt: consentAt,
      status: status,
      tags: tagsChanged ? List.of(_tags) : null,
      fields: fieldsChanged ? builtFields : null,
    );
  }

  String _messageForError(BuildContext context, ApiError error) {
    final l = AppLocalizations.of(context);
    if (error.code == 'owner_only' && _status == ContactStatusDto.subscribed) {
      return l.contacts_dialog_owner_only_subscribe;
    }
    if (error.code == 'contact_limit_exceeded' && error.limit != null) {
      return l.contacts_dialog_limit_reached(formatNumber(context, error.limit!));
    }
    return messageFor(context, error);
  }

  Future<void> _submit() async {
    if (_busy) return;
    final container = ProviderScope.containerOf(context, listen: false);
    final messenger = ScaffoldMessenger.of(context);
    _commitDraft();
    setState(() {
      _busy = true;
      _error = null;
      _failure = null;
    });
    try {
      final repo = ref.read(contactsRepositoryProvider);
      final saved = _existing == null ? await _create(repo) : await _update(repo);
      if (saved == null) return;
      refreshContacts(container);
      // A form the user is already closing must not close the page under it too.
      if (mounted && ModalRoute.of(context)?.isCurrent == true) Navigator.of(context).pop(saved);
    } on ApiError catch (e) {
      if (!mounted) return showError(messenger, e);
      setState(() {
        _busy = false;
        _failure = e;
        if (e.code == 'validation_failed') {
          if (!_apiFields.containsKey(e.field)) _error = messageFor(context, e);
        } else {
          _error = _messageForError(context, e);
        }
      });
    } on Object catch (e) {
      if (!mounted) return showError(messenger, e);
      setState(() {
        _busy = false;
        _failure = null;
        _error = messageFor(context, e);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final text = Theme.of(context).textTheme;
    final tokens = context.tokens;
    final existing = _existing;
    final failure = _failure;
    final marked = failure != null && failure.code == 'validation_failed' ? _apiFields[failure.field] : null;
    final validationText = marked == null ? null : messageFor(context, failure!);
    String? errorFor(_Input input) => marked == input ? validationText : null;
    String? sectionError(_Input input) => marked == input ? validationText : null;
    final canSave = existing != null || (_email.text.trim().isNotEmpty && _source.text.trim().isNotEmpty);

    return PopScope(
      // Closed while it saves, the form would take a failure and everything typed with it.
      canPop: !_busy,
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              existing == null ? l.contacts_dialog_create_title : l.contacts_dialog_edit_title,
              style: text.headlineSmall,
            ),
            const SizedBox(height: 12),
            TextField(
              key: const ValueKey('contact-email'),
              controller: _email,
              readOnly: existing != null,
              textDirection: TextDirection.ltr,
              keyboardType: TextInputType.emailAddress,
              decoration: InputDecoration(labelText: l.contacts_dialog_email, errorText: errorFor(_Input.email)),
              onChanged: (_) => setState(() {}),
            ),
            if (existing == null)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(l.contacts_dialog_email_exists, style: text.bodySmall?.copyWith(color: tokens.inkMuted)),
              ),
            const SizedBox(height: 12),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: TextField(
                    key: const ValueKey('contact-first-name'),
                    controller: _firstName,
                    textDirection: contentDirection(_firstName.text),
                    inputFormatters: [CodePointLimitFormatter(mergeValueMaxChars)],
                    decoration: InputDecoration(
                      labelText: l.contacts_dialog_first_name,
                      errorText: marked == _Input.name ? validationText : errorFor(_Input.firstName),
                    ),
                    onChanged: (_) => setState(() {}),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: TextField(
                    key: const ValueKey('contact-last-name'),
                    controller: _lastName,
                    textDirection: contentDirection(_lastName.text),
                    inputFormatters: [CodePointLimitFormatter(mergeValueMaxChars)],
                    decoration: InputDecoration(
                      labelText: l.contacts_dialog_last_name,
                      errorText: marked == _Input.name ? validationText : errorFor(_Input.lastName),
                    ),
                    onChanged: (_) => setState(() {}),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            TextField(
              key: const ValueKey('contact-locale'),
              controller: _locale,
              textDirection: TextDirection.ltr,
              decoration: InputDecoration(
                labelText: l.contacts_dialog_locale,
                hintText: l.contacts_dialog_locale_hint,
                errorText: errorFor(_Input.locale),
              ),
              onChanged: (_) => setState(() {}),
            ),
            const SizedBox(height: 12),
            Text(l.contacts_dialog_tags, style: text.labelSmall),
            if (_tags.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: [
                    for (var i = 0; i < _tags.length; i++)
                      InputChip(
                        key: ValueKey('contact-tag-${_tags[i]}'),
                        label: AutoDirectionText(_tags[i]),
                        deleteIcon: const Icon(LucideIcons.x, size: 16),
                        onDeleted: _busy ? null : () => _removeTag(i),
                      ),
                  ],
                ),
              ),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    key: const ValueKey('contact-tag-input'),
                    controller: _tagInput,
                    focusNode: _tagFocus,
                    textDirection: contentDirection(_tagInput.text),
                    inputFormatters: [CodePointLimitFormatter(contactSearchMaxChars, perTag: true)],
                    decoration: InputDecoration(
                      labelText: l.contacts_dialog_tags,
                      errorText: sectionError(_Input.tags),
                    ),
                    onChanged: _busy ? null : _onTagChanged,
                    onSubmitted: _busy ? null : (_) => _commitDraft(),
                  ),
                ),
                IconButton(
                  key: const ValueKey('contact-add-tag'),
                  tooltip: l.contacts_dialog_tags,
                  icon: const Icon(LucideIcons.plus, size: 20),
                  onPressed: _busy ? null : _commitDraft,
                ),
              ],
            ),
            const SizedBox(height: 12),
            Text(l.contacts_dialog_fields, style: text.labelSmall),
            for (var i = 0; i < _rows.length; i++)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: TextField(
                        key: ValueKey('contact-field-key-$i'),
                        controller: _rows[i].keyController,
                        textDirection: contentDirection(_rows[i].keyController.text),
                        decoration: InputDecoration(labelText: l.contacts_dialog_field_key),
                        onChanged: (_) => setState(() {}),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: TextField(
                        key: ValueKey('contact-field-value-$i'),
                        controller: _rows[i].valueController,
                        textDirection: contentDirection(_rows[i].valueController.text),
                        inputFormatters: [CodePointLimitFormatter(mergeValueMaxChars)],
                        decoration: InputDecoration(labelText: l.contacts_dialog_field_value),
                        onChanged: (_) => setState(() {}),
                      ),
                    ),
                    IconButton(
                      key: ValueKey('contact-remove-field-$i'),
                      tooltip: l.contacts_dialog_remove_field(isolate(_rows[i].keyController.text)),
                      icon: const Icon(LucideIcons.x, size: 20),
                      onPressed: _busy ? null : () => _removeRow(i),
                    ),
                  ],
                ),
              ),
            if (sectionError(_Input.fields) case final message?)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(message, style: text.bodySmall?.copyWith(color: tokens.danger)),
              ),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: OutlinedButton(
                key: const ValueKey('contact-add-field'),
                onPressed: _busy ? null : _addRow,
                child: Text(l.contacts_dialog_add_field),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              key: const ValueKey('contact-consent-source'),
              controller: _source,
              textDirection: contentDirection(_source.text),
              decoration: InputDecoration(
                labelText: l.contacts_dialog_consent_source,
                hintText: l.contacts_dialog_consent_source_hint,
                errorText: errorFor(_Input.consentSource),
              ),
              onChanged: (_) => setState(() {}),
            ),
            const SizedBox(height: 12),
            Text(l.contacts_dialog_consent_at, style: text.labelSmall),
            const SizedBox(height: 4),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: OutlinedButton(
                key: const ValueKey('contact-consent-date'),
                style: OutlinedButton.styleFrom(minimumSize: const Size(140, 48)),
                onPressed: _busy ? null : _pickConsentDay,
                child: Text(
                  _consentDay == null
                      ? l.contacts_dialog_choose_date
                      : formatDate(context, _consentDay!, pattern: 'yyyy-MM-dd', zone: 'UTC'),
                  textDirection: TextDirection.ltr,
                ),
              ),
            ),
            if (existing != null) ...[
              const SizedBox(height: 12),
              Text(l.contacts_dialog_status, style: text.labelSmall),
              if (_settable)
                DropdownButton<ContactStatusDto>(
                  key: const ValueKey('contact-status-picker'),
                  value: _status,
                  isExpanded: true,
                  items: [
                    for (final status in [ContactStatusDto.subscribed, ContactStatusDto.unsubscribed])
                      DropdownMenuItem(value: status, child: Text(contactStatusLabel(context, status))),
                  ],
                  onChanged: _busy
                      ? null
                      : (value) {
                          if (value != null) setState(() => _status = value);
                        },
                )
              else
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      StatusBadge(
                        tone: contactStatusTone(existing.status),
                        label: contactStatusLabel(context, existing.status),
                      ),
                      const SizedBox(height: 4),
                      Text(l.contacts_dialog_status_locked, key: const ValueKey('contact-status-locked')),
                    ],
                  ),
                ),
              if (_unsubscribing)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    l.contacts_dialog_unsubscribed_note,
                    key: const ValueKey('contact-unsubscribed-note'),
                    style: text.bodySmall?.copyWith(color: tokens.inkMuted),
                  ),
                ),
            ],
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  _error!,
                  key: const ValueKey('contact-form-error'),
                  style: TextStyle(color: tokens.danger),
                ),
              ),
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    key: const ValueKey('contact-cancel'),
                    onPressed: _busy ? null : () => Navigator.of(context).pop(),
                    child: Text(l.action_cancel),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: FilledButton(
                    key: const ValueKey('contact-save'),
                    onPressed: _busy || !canSave ? null : _submit,
                    child: _busy
                        ? const SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2))
                        : Text(l.contacts_dialog_save),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
