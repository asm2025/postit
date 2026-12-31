import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/contacts.dart';
import 'package:postit/state/workspace.dart';
import 'package:postit/ui/errors/messages.dart';
import 'package:postit/ui/format.dart';
import 'package:postit/ui/screens/contacts_screen.dart';
import 'package:postit/ui/theme/tokens.dart';
import 'package:postit/ui/widgets/auto_text.dart';
import 'package:postit/ui/widgets/code_point_limit_formatter.dart';
import 'package:postit/ui/widgets/confirm_dialog.dart';

class ContactListsScreen extends ConsumerStatefulWidget {
  const ContactListsScreen({super.key});

  @override
  ConsumerState<ContactListsScreen> createState() => _ContactListsScreenState();
}

class _ContactListsScreenState extends ConsumerState<ContactListsScreen> {
  final _scroll = ScrollController();
  String? _error;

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
    if (_scroll.position.extentAfter < 300) {
      ref.read(contactListsProvider.notifier).loadMore();
    }
  }

  Future<void> _openDialog([ContactListDto? list]) async {
    final saved = await showDialog<ContactListDto>(
      context: context,
      builder: (_) => _ListNameDialog(list: list),
    );
    if (saved != null && mounted) setState(() => _error = null);
  }

  Future<void> _delete(ContactListDto list) async {
    final l = AppLocalizations.of(context);
    final ok = await confirmAction(
      context,
      title: l.contacts_lists_delete_title,
      body: '${isolate(list.name)}. ${l.contacts_lists_delete_body}',
      confirmText: l.contacts_lists_delete_button,
    );
    if (!ok || !mounted) return;
    final container = ProviderScope.containerOf(context, listen: false);
    try {
      await ref.read(contactsRepositoryProvider).deleteList(list.id);
      refreshContacts(container);
      if (mounted) setState(() => _error = null);
    } on Object catch (e) {
      if (mounted) setState(() => _error = messageFor(context, e));
    }
  }

  Future<void> _refresh() async {
    ref.invalidate(allContactListsProvider);
    await ref.read(contactListsProvider.notifier).refresh();
  }

  Widget _fillViewport(PagedItems<ContactListDto> value, Widget list) {
    if (value.hasMore) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _scroll.hasClients && _scroll.position.maxScrollExtent <= 0) {
          ref.read(contactListsProvider.notifier).loadMore();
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
    final lists = ref.watch(contactListsProvider);

    final header = <Widget>[
      const ContactsNav(current: 'lists'),
      const SizedBox(height: 8),
      Text(l.contacts_lists_intro, style: text.bodySmall),
      if (canEdit)
        Padding(
          padding: const EdgeInsets.only(top: 12),
          child: Align(
            alignment: AlignmentDirectional.centerStart,
            child: FilledButton(
              key: const ValueKey('contact-lists-create'),
              onPressed: () => _openDialog(),
              child: Text(l.contacts_lists_create),
            ),
          ),
        ),
      if (_error != null)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text(_error!, style: TextStyle(color: tokens.danger)),
        ),
      const SizedBox(height: 12),
    ];

    final content = switch (lists) {
      AsyncData(:final value) => <Widget>[
        if (value.items.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 32),
            child: Center(child: Text(l.contacts_lists_empty, style: text.bodySmall)),
          ),
        for (final list in value.items)
          Card(
            margin: const EdgeInsets.only(bottom: 8),
            child: Column(
              children: [
                ListTile(
                  key: ValueKey('contact-list-row-${list.id}'),
                  title: AutoDirectionText(list.name, style: text.titleMedium),
                  subtitle: Text(l.contacts_members_count(list.members, formatNumber(context, list.members))),
                  trailing: const Icon(LucideIcons.chevronRight, size: 20),
                  onTap: () => context.go('/profile/contacts?list=${list.id}'),
                ),
                if (canEdit)
                  Padding(
                    padding: const EdgeInsetsDirectional.only(start: 8, end: 8, bottom: 4),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        Semantics(
                          label: l.contacts_lists_rename_label(isolate(list.name)),
                          button: true,
                          child: TextButton(
                            key: ValueKey('contact-list-rename-${list.id}'),
                            onPressed: () => _openDialog(list),
                            child: Text(l.contacts_lists_rename),
                          ),
                        ),
                        const SizedBox(width: 4),
                        Semantics(
                          label: l.contacts_lists_delete_label(isolate(list.name)),
                          button: true,
                          child: TextButton(
                            key: ValueKey('contact-list-delete-${list.id}'),
                            style: TextButton.styleFrom(foregroundColor: tokens.danger),
                            onPressed: () => _delete(list),
                            child: Text(l.contacts_lists_delete),
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        if (value.hasMore)
          if (value.moreError != null)
            Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                children: [
                  Text(l.contacts_load_more_failed),
                  TextButton(
                    onPressed: () => ref.read(contactListsProvider.notifier).loadMore(retry: true),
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
                TextButton(onPressed: () => ref.invalidate(contactListsProvider), child: Text(l.action_retry)),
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
      appBar: AppBar(title: Text(l.contacts_lists_title)),
      body: RefreshIndicator(
        onRefresh: _refresh,
        child: lists is AsyncData<PagedItems<ContactListDto>> ? _fillViewport(lists.value, body) : body,
      ),
    );
  }
}

class _ListNameDialog extends ConsumerStatefulWidget {
  const _ListNameDialog({this.list});
  final ContactListDto? list;

  @override
  ConsumerState<_ListNameDialog> createState() => _ListNameDialogState();
}

class _ListNameDialogState extends ConsumerState<_ListNameDialog> {
  late final TextEditingController _name;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _name = TextEditingController(text: widget.list?.name ?? '');
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final name = _name.text.trim();
    if (name.isEmpty || _busy) return;
    final container = ProviderScope.containerOf(context, listen: false);
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final repo = ref.read(contactsRepositoryProvider);
      final saved = widget.list == null ? await repo.createList(name) : await repo.renameList(widget.list!.id, name);
      refreshContacts(container);
      // A dialog the user is already closing must not close the page under it too.
      if (mounted && ModalRoute.of(context)?.isCurrent == true) Navigator.of(context).pop(saved);
    } on Object catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = messageFor(context, e);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final tokens = context.tokens;
    return PopScope(
      // Closed while it saves, the dialog would take a failure and the typed name with it.
      canPop: !_busy,
      child: AlertDialog(
        title: Text(widget.list == null ? l.contacts_lists_dialog_create_title : l.contacts_lists_dialog_rename_title),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              key: const ValueKey('contact-list-name'),
              controller: _name,
              autofocus: true,
              textDirection: contentDirection(_name.text),
              inputFormatters: [CodePointLimitFormatter(contactSearchMaxChars)],
              decoration: InputDecoration(labelText: l.contacts_lists_dialog_name),
              onChanged: (_) => setState(() {}),
              onSubmitted: (_) => _save(),
            ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(_error!, style: TextStyle(color: tokens.danger)),
              ),
          ],
        ),
        actions: [
          TextButton(
            key: const ValueKey('contact-list-cancel'),
            onPressed: _busy ? null : () => Navigator.of(context).pop(),
            child: Text(l.action_cancel),
          ),
          FilledButton(
            key: const ValueKey('contact-list-save'),
            onPressed: _busy || _name.text.trim().isEmpty ? null : _save,
            child: _busy
                ? const SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2))
                : Text(l.contacts_lists_dialog_save),
          ),
        ],
      ),
    );
  }
}
