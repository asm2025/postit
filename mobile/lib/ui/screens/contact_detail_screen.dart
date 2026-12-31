import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/http/api_error.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/contacts.dart';
import 'package:postit/state/user_preferences.dart';
import 'package:postit/state/workspace.dart';
import 'package:postit/ui/errors/messages.dart';
import 'package:postit/ui/format.dart';
import 'package:postit/ui/labels.dart';
import 'package:postit/ui/theme/tokens.dart';
import 'package:postit/ui/until_shown.dart';
import 'package:postit/ui/widgets/auto_text.dart';
import 'package:postit/ui/widgets/confirm_dialog.dart';
import 'package:postit/ui/widgets/contact_form_sheet.dart';
import 'package:postit/ui/widgets/load_error.dart';
import 'package:postit/ui/widgets/status_badge.dart';

class ContactDetailScreen extends ConsumerStatefulWidget {
  const ContactDetailScreen({super.key, required this.id});
  final String id;

  @override
  ConsumerState<ContactDetailScreen> createState() => _ContactDetailScreenState();
}

class _ContactDetailScreenState extends ConsumerState<ContactDetailScreen> {
  String _pickedListId = '';
  bool _busy = false;
  String? _error;

  Future<void> _refresh() async {
    ref
      ..invalidate(contactDetailProvider(widget.id))
      ..invalidate(contactListsOfProvider(widget.id))
      ..invalidate(allContactListsProvider);
    try {
      await Future.wait([
        ref.read(contactDetailProvider(widget.id).future),
        ref.read(contactListsOfProvider(widget.id).future),
      ]);
    } on Object {
      // The error state on the page says what went wrong.
    }
  }

  Future<void> _edit(ContactDto contact) async {
    final saved = await showContactFormSheet(context, existing: contact);
    if (saved != null && mounted) setState(() => _error = null);
  }

  Future<void> _membership(String listId, ContactDto contact, {required bool add}) async {
    final container = ProviderScope.containerOf(context, listen: false);
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final repo = ref.read(contactsRepositoryProvider);
      if (add) {
        await repo.addMember(listId, contact.id);
      } else {
        await repo.removeMember(listId, contact.id);
      }
      refreshContacts(container);
      if (mounted) {
        setState(() {
          _busy = false;
          if (add) _pickedListId = '';
        });
      }
    } on Object catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = messageFor(context, e);
        });
      }
    }
  }

  Future<void> _delete(ContactDto contact) async {
    final l = AppLocalizations.of(context);
    final ok = await confirmAction(
      context,
      title: l.contacts_detail_delete_title,
      body: l.contacts_detail_delete_body,
      confirmText: l.contacts_detail_delete_button,
    );
    if (!ok || !mounted) return;
    final container = ProviderScope.containerOf(context, listen: false);
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await ref.read(contactsRepositoryProvider).delete(contact.id);
      refreshContacts(container, contactDeleted: true);
      if (!mounted) return;
      // Leaving the deleted contact's page must not pull the user back from another tab.
      await untilShown(context);
      if (mounted) context.go('/profile/contacts');
    } on Object catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = messageFor(context, e);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final access = ref.watch(workspaceAccessProvider);
    final canEdit = access.atLeast(DelegatedLevel.edit);
    final contact = ref.watch(contactDetailProvider(widget.id));
    final value = contact.value;
    return Scaffold(
      appBar: AppBar(
        title: Text(l.contacts_detail_title),
        actions: [
          if (canEdit && value != null)
            TextButton(
              key: const ValueKey('contact-edit'),
              onPressed: _busy ? null : () => _edit(value),
              child: Text(l.action_edit),
            ),
        ],
      ),
      body: switch (contact) {
        AsyncError(:final error) when error is ApiError && error.status == 404 => Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(l.contacts_detail_not_found, textAlign: TextAlign.center),
                const SizedBox(height: 12),
                OutlinedButton(
                  key: const ValueKey('contact-back-to-list'),
                  onPressed: () => context.go('/profile/contacts'),
                  child: Text(l.contacts_detail_back),
                ),
              ],
            ),
          ),
        ),
        AsyncData(:final value) || AsyncError(:final value?) => _details(context, value, canEdit),
        AsyncError() => LoadError(state: contact, onRetry: () => ref.invalidate(contactDetailProvider(widget.id))),
        _ => const Center(child: CircularProgressIndicator()),
      },
    );
  }

  Widget _none(BuildContext context, AppLocalizations l) => Text(
    l.contacts_detail_none,
    style: Theme.of(context).textTheme.bodySmall?.copyWith(color: context.tokens.inkMuted),
  );

  Widget _fact(BuildContext context, AppLocalizations l, String label, Widget value) {
    final text = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: text.labelSmall),
          const SizedBox(height: 2),
          value,
        ],
      ),
    );
  }

  Widget _details(BuildContext context, ContactDto c, bool canEdit) {
    final l = AppLocalizations.of(context);
    final text = Theme.of(context).textTheme;
    final tokens = context.tokens;
    final zone = ref.watch(zoneProvider);
    final inListsAsync = ref.watch(contactListsOfProvider(c.id));
    final allListsAsync = ref.watch(allContactListsProvider);
    final inLists = inListsAsync.value ?? const <ContactListDto>[];
    final allLists = allListsAsync.value ?? const <ContactListDto>[];
    final available = [
      for (final list in allLists)
        if (!inLists.any((member) => member.id == list.id)) list,
    ];
    final picked = available.any((item) => item.id == _pickedListId) ? _pickedListId : '';
    final name = [c.firstName, c.lastName].where((part) => part != null && part.isNotEmpty).join(' ');
    final fields = c.fields.additionalProperties.entries.toList();
    final none = _none(context, l);

    return RefreshIndicator(
      onRefresh: _refresh,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(16),
        children: [
          _fact(context, l, l.contacts_detail_facts_email, AutoDirectionText(c.email, style: text.titleMedium)),
          _fact(context, l, l.contacts_detail_facts_name, name.isNotEmpty ? AutoDirectionText(name) : none),
          _fact(
            context,
            l,
            l.contacts_detail_facts_locale,
            c.locale == null || c.locale!.isEmpty ? none : Text(c.locale!, textDirection: TextDirection.ltr),
          ),
          _fact(
            context,
            l,
            l.contacts_detail_facts_status,
            StatusBadge(tone: contactStatusTone(c.status), label: contactStatusLabel(context, c.status)),
          ),
          _fact(
            context,
            l,
            l.contacts_detail_facts_status_changed,
            Text(formatDateTime(context, c.statusChangedAt, zone: zone)),
          ),
          _fact(
            context,
            l,
            l.contacts_detail_facts_consent_source,
            c.consentSource == null || c.consentSource!.isEmpty ? none : AutoDirectionText(c.consentSource!),
          ),
          _fact(
            context,
            l,
            l.contacts_detail_facts_consent_at,
            c.consentAt == null ? none : Text(formatDateTime(context, c.consentAt!, zone: zone)),
          ),
          _fact(
            context,
            l,
            l.contacts_detail_facts_tags,
            c.tags.isEmpty
                ? none
                : Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    children: [for (final tag in c.tags) Chip(label: AutoDirectionText(tag))],
                  ),
          ),
          _fact(
            context,
            l,
            l.contacts_detail_facts_fields,
            fields.isEmpty
                ? none
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      for (final entry in fields)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 4),
                          child: Wrap(
                            spacing: 4,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              AutoDirectionText(entry.key),
                              const Text(':'),
                              AutoDirectionText(fieldValueText(entry.value)),
                            ],
                          ),
                        ),
                    ],
                  ),
          ),
          _fact(context, l, l.contacts_detail_facts_created, Text(formatDateTime(context, c.createdAt, zone: zone))),
          _fact(context, l, l.contacts_detail_facts_updated, Text(formatDateTime(context, c.updatedAt, zone: zone))),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                _error!,
                key: const ValueKey('contact-error'),
                style: TextStyle(color: tokens.danger),
              ),
            ),
          const SizedBox(height: 12),
          Text(l.contacts_detail_lists, style: text.titleMedium),
          const SizedBox(height: 8),
          if (inListsAsync.isLoading && !inListsAsync.hasValue)
            const Padding(padding: EdgeInsets.all(8), child: CircularProgressIndicator())
          else if (inListsAsync.hasError && !inListsAsync.hasValue)
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  messageFor(context, inListsAsync.error!),
                  key: const ValueKey('contact-lists-error'),
                  style: text.bodySmall?.copyWith(color: tokens.danger),
                ),
                TextButton(
                  key: const ValueKey('contact-lists-retry'),
                  onPressed: () => ref.invalidate(contactListsOfProvider(c.id)),
                  child: Text(l.action_retry),
                ),
              ],
            )
          else if (inLists.isEmpty)
            Text(l.contacts_detail_not_in_any_list, style: text.bodySmall?.copyWith(color: tokens.inkMuted))
          else
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                for (final list in inLists)
                  Container(
                    key: ValueKey('contact-list-chip-${list.id}'),
                    padding: EdgeInsetsDirectional.fromSTEB(12, canEdit ? 0 : 8, canEdit ? 0 : 12, canEdit ? 0 : 8),
                    decoration: BoxDecoration(
                      border: Border.all(color: tokens.line),
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Flexible(child: AutoDirectionText(list.name)),
                        if (canEdit)
                          IconButton(
                            key: ValueKey('contact-remove-list-${list.id}'),
                            tooltip: l.contacts_detail_remove_from_list(isolate(list.name)),
                            constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                            icon: const Icon(LucideIcons.x, size: 18),
                            onPressed: _busy ? null : () => _membership(list.id, c, add: false),
                          ),
                      ],
                    ),
                  ),
              ],
            ),
          if (canEdit) ...[
            const SizedBox(height: 8),
            if (allListsAsync.hasError && !allListsAsync.hasValue)
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    messageFor(context, allListsAsync.error!),
                    key: const ValueKey('contact-all-lists-error'),
                    style: text.bodySmall?.copyWith(color: tokens.danger),
                  ),
                  TextButton(
                    key: const ValueKey('contact-all-lists-retry'),
                    onPressed: () => ref.invalidate(allContactListsProvider),
                    child: Text(l.action_retry),
                  ),
                ],
              )
            else if (allListsAsync.isLoading && !allListsAsync.hasValue)
              const Padding(
                padding: EdgeInsets.all(8),
                child: Align(alignment: AlignmentDirectional.centerStart, child: CircularProgressIndicator()),
              )
            else if (available.isNotEmpty)
              Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(l.contacts_detail_add_to_list, style: text.labelSmall),
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      Expanded(
                        child: DropdownButton<String>(
                          key: const ValueKey('contact-add-list-picker'),
                          value: picked.isEmpty ? null : picked,
                          isExpanded: true,
                          hint: Text(l.contacts_detail_choose_list),
                          items: [
                            for (final list in available)
                              DropdownMenuItem(value: list.id, child: AutoDirectionText(list.name)),
                          ],
                          onChanged: _busy
                              ? null
                              : (value) {
                                  if (value != null) setState(() => _pickedListId = value);
                                },
                        ),
                      ),
                      const SizedBox(width: 8),
                      OutlinedButton(
                        key: const ValueKey('contact-add-list'),
                        onPressed: _busy || picked.isEmpty ? null : () => _membership(picked, c, add: true),
                        child: Text(l.contacts_detail_add),
                      ),
                    ],
                  ),
                ],
              )
            else if (allListsAsync.hasValue && inLists.isNotEmpty)
              Text(l.contacts_detail_no_more_lists, style: text.bodySmall?.copyWith(color: tokens.inkMuted)),
          ],
          if (canEdit) ...[
            const SizedBox(height: 24),
            OutlinedButton(
              key: const ValueKey('contact-delete'),
              style: OutlinedButton.styleFrom(foregroundColor: tokens.danger, minimumSize: const Size(0, 48)),
              onPressed: _busy ? null : () => _delete(c),
              child: Text(l.contacts_detail_delete_button),
            ),
          ],
        ],
      ),
    );
  }
}
