import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/contacts.dart';
import 'package:postit/state/validation.dart';
import 'package:postit/state/workspace.dart';
import 'package:postit/ui/errors/messages.dart';
import 'package:postit/ui/format.dart';
import 'package:postit/ui/labels.dart';
import 'package:postit/ui/theme/tokens.dart';
import 'package:postit/ui/until_shown.dart';
import 'package:postit/ui/widgets/auto_text.dart';
import 'package:postit/ui/widgets/code_point_limit_formatter.dart';
import 'package:postit/ui/widgets/contact_form_sheet.dart';
import 'package:postit/ui/widgets/status_badge.dart';

const _pendingListValue = '\u0000pending-list';

/// Sub-navigation shared by the contacts, lists, and suppressions screens.
class ContactsNav extends StatelessWidget {
  const ContactsNav({super.key, required this.current});

  final String current;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final items = <(String, Key, String, String)>[
      ('contacts', const ValueKey('contacts-nav-contacts'), l.contacts_nav_contacts, '/profile/contacts'),
      ('lists', const ValueKey('contacts-nav-lists'), l.contacts_nav_lists, '/profile/contacts/lists'),
      (
        'suppressions',
        const ValueKey('contacts-nav-suppressions'),
        l.contacts_nav_suppressions,
        '/profile/contacts/suppressions',
      ),
    ];
    return Semantics(
      label: l.contacts_nav_label,
      container: true,
      child: Wrap(
        spacing: 8,
        runSpacing: 4,
        children: [
          for (final (id, key, label, path) in items)
            ChoiceChip(
              key: key,
              label: Text(label),
              selected: current == id,
              onSelected: (_) {
                if (current != id) context.go(path);
              },
            ),
        ],
      ),
    );
  }
}

class ContactsScreen extends ConsumerStatefulWidget {
  const ContactsScreen({super.key, this.initialListId});

  final String? initialListId;

  @override
  ConsumerState<ContactsScreen> createState() => _ContactsScreenState();
}

class _ContactsScreenState extends ConsumerState<ContactsScreen> {
  final _scroll = ScrollController();
  final _searchController = TextEditingController();
  final _tagController = TextEditingController();
  String? _listId;

  /// The unknown list the server was asked about again. Only this one can be called missing.
  String? _checkedListId;
  String? _q;
  String? _tag;
  ContactStatusDto? _status;
  ScheduleCancel? _cancelSearch;
  ScheduleCancel? _cancelTag;
  ContactsQuery _activeQuery = const ContactsQuery();

  @override
  void initState() {
    super.initState();
    _listId = widget.initialListId;
    _scroll.addListener(_onScroll);
  }

  @override
  void didUpdateWidget(ContactsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initialListId != oldWidget.initialListId && widget.initialListId != null) {
      _listId = widget.initialListId;
    }
  }

  @override
  void dispose() {
    _cancelSearch?.call();
    _cancelTag?.call();
    _scroll.dispose();
    _searchController.dispose();
    _tagController.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_scroll.hasClients) return;
    if (_scroll.position.extentAfter < 300) {
      ref.read(contactsListProvider(_activeQuery).notifier).loadMore();
    }
  }

  void _onSearchChanged(String value) {
    setState(() {});
    _cancelSearch?.call();
    final next = value.trim();
    _cancelSearch = ref.read(validationSchedulerProvider)(const Duration(milliseconds: 300), () {
      if (!mounted) return;
      final normalized = next.isEmpty ? null : next;
      if (normalized == _q) return;
      setState(() => _q = normalized);
    });
  }

  void _onTagChanged(String value) {
    setState(() {});
    _cancelTag?.call();
    final next = value.trim();
    _cancelTag = ref.read(validationSchedulerProvider)(const Duration(milliseconds: 300), () {
      if (!mounted) return;
      final normalized = next.isEmpty ? null : next;
      if (normalized == _tag) return;
      setState(() => _tag = normalized);
    });
  }

  Future<void> _addContact() async {
    final created = await showContactFormSheet(context);
    if (created == null || !mounted) return;
    // The save may end after the user moved to another tab; opening the contact must not pull them back.
    await untilShown(context);
    if (mounted) context.go('/profile/contacts/${created.id}');
  }

  void _clearListFilter() {
    setState(() => _listId = null);
    if (GoRouter.of(context).state.uri.queryParameters.containsKey('list')) {
      context.go('/profile/contacts');
    }
  }

  Future<void> _refresh(ContactsQuery query) async {
    ref.invalidate(allContactListsProvider);
    await ref.read(contactsListProvider(query).notifier).refresh();
  }

  Widget _fillViewport(PagedItems<ContactDto> value, ContactsQuery query, Widget list) {
    if (value.hasMore) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _scroll.hasClients && _scroll.position.maxScrollExtent <= 0) {
          ref.read(contactsListProvider(query).notifier).loadMore();
        }
      });
    }
    return list;
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final text = Theme.of(context).textTheme;
    final tokens = context.tokens;
    final access = ref.watch(workspaceAccessProvider);
    final canEdit = access.atLeast(DelegatedLevel.edit);

    final listsState = ref.watch(allContactListsProvider);
    final allLists = listsState.value ?? const <ContactListDto>[];
    final listsLoaded = listsState is AsyncData<List<ContactListDto>>;
    final listsError = listsState is AsyncError<List<ContactListDto>>;
    // While the lists reload, the old ones cannot say a list is gone: it may have just been created.
    final unknownList =
        _listId != null && listsLoaded && !listsState.isLoading && !allLists.any((item) => item.id == _listId);
    // Nor can lists loaded before it was made elsewhere, such as on the web: load them once more.
    final missingList = unknownList && _checkedListId == _listId;
    if (unknownList && !missingList) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _listId == null || _checkedListId == _listId) return;
        _checkedListId = _listId;
        ref.invalidate(allContactListsProvider);
      });
    }
    if (missingList) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _listId != null) setState(() => _listId = null);
      });
    }
    final listId = missingList ? null : _listId;
    final query = ContactsQuery(q: _q, listId: listId, tag: _tag, status: _status);
    _activeQuery = query;
    final contacts = ref.watch(contactsListProvider(query));
    final activeList = listId == null ? null : allLists.where((item) => item.id == listId).firstOrNull;
    final filtered = _q != null || listId != null || _tag != null || _status != null;
    final pendingList = listId != null && activeList == null;
    final dropdownValue = pendingList ? _pendingListValue : activeList?.id ?? '';

    final header = <Widget>[
      const ContactsNav(current: 'contacts'),
      const SizedBox(height: 8),
      Text(l.contacts_intro, style: text.bodySmall),
      const SizedBox(height: 12),
      TextField(
        key: const ValueKey('contacts-search'),
        controller: _searchController,
        textDirection: contentDirection(_searchController.text),
        inputFormatters: [CodePointLimitFormatter(contactSearchMaxChars)],
        decoration: InputDecoration(
          prefixIcon: const Icon(LucideIcons.search, size: 20),
          hintText: l.contacts_search_label,
        ),
        onChanged: _onSearchChanged,
      ),
      const SizedBox(height: 8),
      Text(l.contacts_filter_list, style: text.labelSmall),
      DropdownButton<String>(
        key: const ValueKey('contacts-list-filter'),
        value: dropdownValue,
        isExpanded: true,
        items: [
          if (pendingList)
            DropdownMenuItem(
              value: _pendingListValue,
              child: Text(listsError ? l.contacts_list_unavailable : l.contacts_list_loading),
            )
          else ...[
            DropdownMenuItem(value: '', child: Text(l.contacts_filter_list_any)),
            for (final item in allLists) DropdownMenuItem(value: item.id, child: AutoDirectionText(item.name)),
          ],
        ],
        onChanged: listsLoaded
            ? (value) {
                if (value == null || value.isEmpty) {
                  _clearListFilter();
                } else {
                  setState(() => _listId = value);
                }
              }
            : null,
      ),
      if (listsError) ...[
        const SizedBox(height: 4),
        Text(
          messageFor(context, listsState.error),
          key: const ValueKey('contacts-lists-error'),
          style: text.bodySmall?.copyWith(color: tokens.danger),
        ),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: TextButton(
            key: const ValueKey('contacts-lists-retry'),
            onPressed: () => ref.invalidate(allContactListsProvider),
            child: Text(l.action_retry),
          ),
        ),
      ],
      const SizedBox(height: 8),
      Text(l.contacts_filter_status, style: text.labelSmall),
      const SizedBox(height: 4),
      Wrap(
        spacing: 8,
        runSpacing: 4,
        children: [
          ChoiceChip(
            key: const ValueKey('contacts-status-all'),
            label: Text(l.contacts_filter_status_any),
            selected: _status == null,
            onSelected: (_) => setState(() => _status = null),
          ),
          for (final value in ContactStatusDtoValue.values)
            Builder(
              builder: (context) {
                final status = ContactStatusDto.fromJson(value.value);
                return ChoiceChip(
                  key: ValueKey('contacts-status-${value.value}'),
                  label: Text(contactStatusLabel(context, status)),
                  selected: _status == status,
                  onSelected: (_) => setState(() => _status = status),
                );
              },
            ),
        ],
      ),
      const SizedBox(height: 8),
      TextField(
        key: const ValueKey('contacts-tag-filter'),
        controller: _tagController,
        textDirection: contentDirection(_tagController.text),
        inputFormatters: [CodePointLimitFormatter(contactSearchMaxChars)],
        decoration: InputDecoration(
          prefixIcon: const Icon(LucideIcons.tags, size: 20),
          labelText: l.contacts_filter_tag,
          hintText: l.contacts_filter_tag,
        ),
        onChanged: _onTagChanged,
      ),
      if (listId != null)
        Padding(
          padding: const EdgeInsets.only(top: 12),
          child: Column(
            key: const ValueKey('contacts-list-header'),
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (activeList != null) ...[
                Text(l.contacts_members_of(isolate(activeList.name)), style: text.titleMedium),
                const SizedBox(height: 4),
              ] else if (listsError) ...[
                Text(l.contacts_list_unavailable, style: text.titleMedium),
                const SizedBox(height: 4),
              ],
              Wrap(
                spacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (activeList != null)
                    Text(
                      l.contacts_members_count(activeList.members, formatNumber(context, activeList.members)),
                      style: text.bodySmall,
                    ),
                  OutlinedButton(
                    key: const ValueKey('contacts-clear-list'),
                    onPressed: _clearListFilter,
                    child: Text(l.contacts_show_all),
                  ),
                ],
              ),
            ],
          ),
        ),
      if (canEdit)
        Padding(
          padding: const EdgeInsets.only(top: 12),
          child: Align(
            alignment: AlignmentDirectional.centerStart,
            child: FilledButton(
              key: const ValueKey('contacts-add'),
              onPressed: _addContact,
              child: Text(l.contacts_add),
            ),
          ),
        ),
      const SizedBox(height: 12),
    ];

    final content = switch (contacts) {
      AsyncData(:final value) => <Widget>[
        if (value.items.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 32),
            child: Center(child: Text(filtered ? l.contacts_empty_filtered : l.contacts_empty, style: text.bodySmall)),
          ),
        for (final contact in value.items) _ContactRow(contact: contact),
        if (value.hasMore)
          if (value.moreError != null)
            Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                children: [
                  Text(l.contacts_load_more_failed),
                  TextButton(
                    onPressed: () => ref.read(contactsListProvider(query).notifier).loadMore(retry: true),
                    child: Text(l.action_retry),
                  ),
                ],
              ),
            )
          else
            const Padding(
              padding: EdgeInsets.all(16),
              child: Center(child: CircularProgressIndicator()),
            ),
      ],
      AsyncError(:final error) => <Widget>[
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 32),
          child: Center(
            child: Column(
              children: [
                Text(messageFor(context, error)),
                TextButton(onPressed: () => ref.invalidate(contactsListProvider(query)), child: Text(l.action_retry)),
              ],
            ),
          ),
        ),
      ],
      _ => <Widget>[
        const Padding(
          padding: EdgeInsets.all(32),
          child: Center(child: CircularProgressIndicator()),
        ),
      ],
    };

    final body = ListView.builder(
      controller: _scroll,
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.all(16),
      itemCount: header.length + content.length,
      itemBuilder: (context, index) => index < header.length ? header[index] : content[index - header.length],
    );

    return Scaffold(
      appBar: AppBar(title: Text(l.contacts_title)),
      body: RefreshIndicator(
        onRefresh: () => _refresh(query),
        child: contacts is AsyncData<PagedItems<ContactDto>> ? _fillViewport(contacts.value, query, body) : body,
      ),
    );
  }
}

class _ContactRow extends StatelessWidget {
  const _ContactRow({required this.contact});
  final ContactDto contact;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final text = Theme.of(context).textTheme;
    final tokens = context.tokens;
    final name = [contact.firstName, contact.lastName].where((part) => part != null && part.isNotEmpty).join(' ');
    return Card(
      key: ValueKey('contact-row-${contact.id}'),
      margin: const EdgeInsets.only(bottom: 8),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => context.go('/profile/contacts/${contact.id}'),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(child: AutoDirectionText(contact.email, style: text.titleSmall)),
                  const SizedBox(width: 8),
                  StatusBadge(
                    tone: contactStatusTone(contact.status),
                    label: contactStatusLabel(context, contact.status),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              if (name.isNotEmpty)
                AutoDirectionText(name, style: text.bodyMedium)
              else
                Text(l.contacts_no_name, style: text.bodySmall?.copyWith(color: tokens.inkMuted)),
              if (contact.tags.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    children: [for (final tag in contact.tags) Chip(label: AutoDirectionText(tag))],
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
