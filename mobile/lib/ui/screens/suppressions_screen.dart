import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/contacts.dart';
import 'package:postit/state/user_preferences.dart';
import 'package:postit/state/workspace.dart';
import 'package:postit/ui/errors/messages.dart';
import 'package:postit/ui/format.dart';
import 'package:postit/ui/labels.dart';
import 'package:postit/ui/screens/contacts_screen.dart';
import 'package:postit/ui/theme/tokens.dart';
import 'package:postit/ui/widgets/auto_text.dart';
import 'package:postit/ui/widgets/confirm_dialog.dart';

String _why(AppLocalizations l, SuppressionReasonDto reason) => switch (reason) {
  SuppressionReasonDto.unsubscribed => l.contacts_suppressions_why_unsubscribed,
  SuppressionReasonDto.complained => l.contacts_suppressions_why_complained,
  SuppressionReasonDto.manual => l.contacts_suppressions_why_manual,
  _ => l.contacts_suppressions_why_unknown,
};

class SuppressionsScreen extends ConsumerStatefulWidget {
  const SuppressionsScreen({super.key});

  @override
  ConsumerState<SuppressionsScreen> createState() => _SuppressionsScreenState();
}

class _SuppressionsScreenState extends ConsumerState<SuppressionsScreen> {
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
      ref.read(suppressionsProvider.notifier).loadMore();
    }
  }

  Future<void> _remove(SuppressionDto entry) async {
    final l = AppLocalizations.of(context);
    final email = entry.email;
    final ok = await confirmAction(
      context,
      title: l.contacts_suppressions_remove_title,
      body: email == null
          ? l.contacts_suppressions_remove_body
          : '${isolate(email)}. ${l.contacts_suppressions_remove_body}',
      confirmText: l.contacts_suppressions_remove_button,
    );
    if (!ok || !mounted) return;
    final container = ProviderScope.containerOf(context, listen: false);
    setState(() => _error = null);
    try {
      await ref.read(contactsRepositoryProvider).deleteSuppression(entry.id);
      refreshContacts(container);
    } on Object catch (e) {
      if (mounted) setState(() => _error = messageFor(context, e));
    }
  }

  Future<void> _refresh() async {
    await ref.read(suppressionsProvider.notifier).refresh();
  }

  Widget _fillViewport(PagedItems<SuppressionDto> value, Widget list) {
    if (value.hasMore) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _scroll.hasClients && _scroll.position.maxScrollExtent <= 0) {
          ref.read(suppressionsProvider.notifier).loadMore();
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
    final zone = ref.watch(zoneProvider);
    final suppressions = ref.watch(suppressionsProvider);

    final header = <Widget>[
      const ContactsNav(current: 'suppressions'),
      const SizedBox(height: 8),
      Text(l.contacts_suppressions_intro, style: text.bodySmall),
      if (_error != null)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text(
            _error!,
            key: const ValueKey('suppressions-error'),
            style: TextStyle(color: tokens.danger),
          ),
        ),
      const SizedBox(height: 12),
    ];

    final content = switch (suppressions) {
      AsyncData(:final value) => <Widget>[
        if (value.items.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 32),
            child: Center(child: Text(l.contacts_suppressions_empty, style: text.bodySmall)),
          ),
        for (final entry in value.items) _row(context, l, entry, access, zone),
        if (value.hasMore)
          if (value.moreError != null)
            Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                children: [
                  Text(l.contacts_load_more_failed),
                  TextButton(
                    onPressed: () => ref.read(suppressionsProvider.notifier).loadMore(retry: true),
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
                TextButton(onPressed: () => ref.invalidate(suppressionsProvider), child: Text(l.action_retry)),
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
      appBar: AppBar(title: Text(l.contacts_suppressions_title)),
      body: RefreshIndicator(
        onRefresh: _refresh,
        child: suppressions is AsyncData<PagedItems<SuppressionDto>> ? _fillViewport(suppressions.value, body) : body,
      ),
    );
  }

  Widget _row(BuildContext context, AppLocalizations l, SuppressionDto entry, Access access, String zone) {
    final text = Theme.of(context).textTheme;
    final tokens = context.tokens;
    final email = entry.email;
    final bounced = entry.reason == SuppressionReasonDto.bounced;
    return Card(
      key: ValueKey('suppression-row-${entry.id}'),
      margin: const EdgeInsets.only(bottom: 8),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (email != null)
              AutoDirectionText(email, style: text.titleSmall)
            else
              Text(l.contacts_suppressions_not_kept, style: text.bodyMedium?.copyWith(color: tokens.inkMuted)),
            const SizedBox(height: 4),
            Text(suppressionReasonLabel(context, entry.reason)),
            if (!bounced)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(_why(l, entry.reason), style: text.bodySmall?.copyWith(color: tokens.inkMuted)),
              ),
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(formatDateTime(context, entry.at, zone: zone), style: text.bodySmall),
            ),
            if (bounced)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: access.own
                    ? Semantics(
                        label: email == null
                            ? l.contacts_suppressions_remove_label(l.contacts_suppressions_not_kept)
                            : l.contacts_suppressions_remove_label(isolate(email)),
                        button: true,
                        child: OutlinedButton(
                          key: ValueKey('suppression-remove-${entry.id}'),
                          onPressed: () => _remove(entry),
                          child: Text(l.contacts_suppressions_remove),
                        ),
                      )
                    : Text(l.contacts_suppressions_owner_only, style: text.bodySmall?.copyWith(color: tokens.inkMuted)),
              ),
          ],
        ),
      ),
    );
  }
}
