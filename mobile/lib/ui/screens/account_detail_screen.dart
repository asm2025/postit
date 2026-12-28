import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/http/api_error.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/accounts.dart';
import 'package:postit/state/platforms.dart';
import 'package:postit/state/user_preferences.dart';
import 'package:postit/state/workspace.dart';
import 'package:postit/ui/errors/messages.dart';
import 'package:postit/ui/errors/show_error.dart';
import 'package:postit/ui/format.dart';
import 'package:postit/ui/labels.dart';
import 'package:postit/ui/theme/tokens.dart';
import 'package:postit/ui/widgets/auto_text.dart';
import 'package:postit/ui/widgets/confirm_dialog.dart';
import 'package:postit/ui/widgets/dns_check_section.dart';
import 'package:postit/ui/widgets/load_error.dart';
import 'package:postit/ui/widgets/platform_badge.dart';
import 'package:postit/ui/widgets/status_badge.dart';

class AccountDetailScreen extends ConsumerWidget {
  const AccountDetailScreen({super.key, required this.id});
  final String id;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppLocalizations.of(context);
    final account = ref.watch(accountProvider(id));
    return Scaffold(
      appBar: AppBar(title: Text(l.accounts_title)),
      body: switch (account) {
        AsyncError(:final error) when error is ApiError && error.status == 404 => Center(
          child: Padding(padding: const EdgeInsets.all(24), child: Text(l.accounts_not_found)),
        ),
        // A failed reload keeps what is on screen, unsaved edits included.
        AsyncData(:final value) ||
        AsyncError(:final value?) => _AccountDetailBody(key: ValueKey(value.id), account: value),
        AsyncError() => LoadError(state: account, onRetry: () => ref.invalidate(accountProvider(id))),
        _ => const Center(child: CircularProgressIndicator()),
      },
    );
  }
}

class _AccountDetailBody extends ConsumerStatefulWidget {
  const _AccountDetailBody({super.key, required this.account});
  final AccountDto account;

  @override
  ConsumerState<_AccountDetailBody> createState() => _AccountDetailBodyState();
}

class _AccountDetailBodyState extends ConsumerState<_AccountDetailBody> {
  late final TextEditingController _nameController;
  AccountDto? _updated;
  String? _error;
  String? _checkMessage;
  bool _busy = false;

  AccountDto get _account => _updated ?? widget.account;

  @override
  void initState() {
    super.initState();
    _nameController = TextEditingController(text: widget.account.displayName);
  }

  @override
  void didUpdateWidget(_AccountDetailBody old) {
    super.didUpdateWidget(old);
    if (identical(old.account, widget.account)) return;
    // The account was loaded again. A name being edited stays.
    final edited = _nameController.text.trim() != (_updated ?? old.account).displayName.trim();
    _updated = null;
    if (!edited) _nameController.text = widget.account.displayName;
  }

  @override
  void dispose() {
    _nameController.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
    final id = widget.account.id;
    final messenger = ScaffoldMessenger.of(context);
    ref
      ..invalidate(accountProvider(id))
      ..invalidate(writingStyleProvider(id));
    if (ref.read(platformsProvider).hasError) ref.invalidate(platformsProvider);
    try {
      await Future.wait([ref.read(accountProvider(id).future), ref.read(writingStyleProvider(id).future)]);
    } on Object catch (e) {
      showError(messenger, e);
    }
  }

  Future<void> _perform(Future<AccountDto> Function() action) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final result = await action();
      if (!mounted) return;
      setState(() => _updated = result);
      ref.invalidate(accountsProvider);
    } on Object catch (e) {
      if (mounted) setState(() => _error = messageFor(context, e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _rename() async {
    final name = _nameController.text.trim();
    if (name.isEmpty || name == _account.displayName) return;
    await _perform(() => ref.read(accountsRepositoryProvider).update(widget.account.id, displayName: name));
  }

  Future<void> _check() async {
    setState(() {
      _busy = true;
      _error = null;
      _checkMessage = null;
    });
    try {
      final result = await ref.read(accountsRepositoryProvider).check(widget.account.id);
      if (!mounted) return;
      setState(() {
        _updated = result;
        _checkMessage = AppLocalizations.of(context)
            .accounts_manage_check_result(accountStatusLabel(context, result.status));
      });
      ref.invalidate(accountsProvider);
    } on Object catch (e) {
      if (mounted) setState(() => _error = messageFor(context, e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _disconnect() async {
    final l = AppLocalizations.of(context);
    final ok = await confirmAction(
      context,
      title: l.accounts_disconnect_title,
      body: l.accounts_disconnect_confirm(isolate(_account.displayName)),
      confirmText: l.accounts_disconnect_button,
    );
    if (!ok || !mounted) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await ref.read(accountsRepositoryProvider).disconnect(widget.account.id);
      ref.invalidate(accountsProvider);
      if (mounted) context.go('/profile/accounts');
    } on Object catch (e) {
      if (mounted) setState(() => _error = messageFor(context, e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final text = Theme.of(context).textTheme;
    final colors = context.tokens;
    final access = ref.watch(workspaceAccessProvider);
    final zone = ref.watch(zoneProvider);
    final platforms = ref.watch(platformsProvider).value ?? const <AgentDescriptor>[];
    AgentDescriptor? platform;
    for (final p in platforms) {
      if (p.platform.toJson() == _account.platform) platform = p;
    }
    final editableStyle = access.atLeast(DelegatedLevel.edit) && access.inLimit(_account.id);

    return RefreshIndicator(
      onRefresh: _refresh,
      child: SingleChildScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            AutoDirectionText(_account.displayName, style: text.headlineMedium),
            const SizedBox(height: 12),
            _fact(
              context,
              l.accounts_fact_platform,
              platform != null ? PlatformBadge(platform: platform, size: 20) : AutoDirectionText(_account.platform),
            ),
            _fact(context, l.accounts_fact_remote_id, Text(_account.remoteAccountId, textDirection: TextDirection.ltr)),
            _fact(
              context,
              l.accounts_fact_status,
              StatusBadge(
                tone: accountStatusTone(_account.status),
                label: accountStatusLabel(context, _account.status),
              ),
            ),
            _fact(context, l.accounts_fact_connected, Text(formatDate(context, _account.createdAt, zone: zone))),
            _fact(
              context,
              l.accounts_fact_checked,
              Text(_account.lastCheckedAt == null ? '—' : formatDate(context, _account.lastCheckedAt!, zone: zone)),
            ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(_error!, style: TextStyle(color: colors.danger)),
              ),
            if (access.own) ...[
              const SizedBox(height: 24),
              Text(l.accounts_manage_title, style: text.headlineSmall),
              const SizedBox(height: 12),
              Text(l.accounts_manage_name, style: text.labelSmall),
              const SizedBox(height: 4),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      key: const ValueKey('account-name-field'),
                      controller: _nameController,
                      maxLength: 100,
                      onChanged: (_) => setState(() {}),
                      decoration: const InputDecoration(counterText: ''),
                    ),
                  ),
                  const SizedBox(width: 8),
                  OutlinedButton(
                    key: const ValueKey('account-name-save'),
                    onPressed:
                        !_busy &&
                            _nameController.text.trim().isNotEmpty &&
                            _nameController.text.trim() != _account.displayName
                        ? _rename
                        : null,
                    child: Text(l.action_save),
                  ),
                ],
              ),
              SwitchListTile(
                key: const ValueKey('account-test-switch'),
                contentPadding: EdgeInsets.zero,
                title: Text(l.accounts_manage_test),
                subtitle: Text(l.accounts_manage_test_help),
                value: _account.testAccount,
                onChanged: _busy
                    ? null
                    : (on) => _perform(
                        () => ref.read(accountsRepositoryProvider).update(widget.account.id, testAccount: on),
                      ),
              ),
              const SizedBox(height: 8),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: OutlinedButton(
                  key: const ValueKey('account-check-button'),
                  onPressed: _busy || _account.status == AccountStatusDto.disconnected ? null : _check,
                  child: Text(l.accounts_manage_check),
                ),
              ),
              if (_checkMessage != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(_checkMessage!, style: text.bodySmall),
                ),
            ],
            if (access.own && platform != null && platform.capabilities.contains(Capability.senderDomainCheck)) ...[
              const SizedBox(height: 24),
              DnsCheckSection(accountId: widget.account.id),
            ],
            const SizedBox(height: 24),
            _WritingStyleSection(accountId: widget.account.id, editable: editableStyle),
            if (access.own && _account.status != AccountStatusDto.disconnected) ...[
              const SizedBox(height: 24),
              Text(l.accounts_manage_title, style: text.headlineSmall),
              const SizedBox(height: 4),
              Text(l.accounts_disconnect_body, style: text.bodySmall),
              const SizedBox(height: 8),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: OutlinedButton(
                  key: const ValueKey('account-disconnect-button'),
                  style: OutlinedButton.styleFrom(foregroundColor: colors.danger),
                  onPressed: _busy ? null : _disconnect,
                  child: Text(l.accounts_disconnect_button),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _fact(BuildContext context, String label, Widget value) {
    final text = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          SizedBox(width: 120, child: Text(label, style: text.labelSmall)),
          Expanded(
            child: Align(alignment: AlignmentDirectional.centerStart, child: value),
          ),
        ],
      ),
    );
  }
}

class _WritingStyleSection extends ConsumerWidget {
  const _WritingStyleSection({required this.accountId, required this.editable});
  final String accountId;
  final bool editable;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final style = ref.watch(writingStyleProvider(accountId));
    return switch (style) {
      AsyncData(:final value) ||
      AsyncError(:final value?) => _WritingStyleForm(accountId: accountId, style: value, editable: editable),
      AsyncError() => LoadError(state: style, onRetry: () => ref.invalidate(writingStyleProvider(accountId))),
      _ => const Align(
        alignment: AlignmentDirectional.centerStart,
        child: SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2)),
      ),
    };
  }
}

class _WritingStyleForm extends ConsumerStatefulWidget {
  const _WritingStyleForm({required this.accountId, required this.style, required this.editable});
  final String accountId;
  final WritingStyleDto style;
  final bool editable;

  @override
  ConsumerState<_WritingStyleForm> createState() => _WritingStyleFormState();
}

class _WritingStyleFormState extends ConsumerState<_WritingStyleForm> {
  late final TextEditingController _tone;
  late final TextEditingController _language;
  late final TextEditingController _notes;
  late String _emoji;
  late String _hashtags;
  bool _busy = false;
  bool _saved = false;
  String? _error;

  /// The style the server last had; a field that differs from it holds an unsaved edit.
  late WritingStyleDto _server;

  @override
  void initState() {
    super.initState();
    _server = widget.style;
    _tone = TextEditingController(text: widget.style.tone);
    _language = TextEditingController(text: widget.style.language ?? '');
    _notes = TextEditingController(text: widget.style.notes);
    _emoji = widget.style.emoji.toJson();
    _hashtags = widget.style.hashtags.toJson();
  }

  @override
  void didUpdateWidget(_WritingStyleForm old) {
    super.didUpdateWidget(old);
    if (identical(old.style, widget.style)) return;
    final before = _server;
    final now = _server = widget.style;
    void load(TextEditingController field, String was, String next) {
      if (field.text == was) field.text = next;
    }

    load(_tone, before.tone, now.tone);
    load(_language, before.language ?? '', now.language ?? '');
    load(_notes, before.notes, now.notes);
    if (_emoji == before.emoji.toJson()) _emoji = now.emoji.toJson();
    if (_hashtags == before.hashtags.toJson()) _hashtags = now.hashtags.toJson();
  }

  @override
  void dispose() {
    _tone.dispose();
    _language.dispose();
    _notes.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    setState(() {
      _busy = true;
      _error = null;
      _saved = false;
    });
    try {
      final language = _language.text.trim();
      final saved = await ref
          .read(accountsRepositoryProvider)
          .saveWritingStyle(
            widget.accountId,
            PutWritingStyleRequest(
              tone: _tone.text,
              emoji: EmojiUseDto.fromJson(_emoji),
              hashtags: HashtagUseDto.fromJson(_hashtags),
              language: language.isEmpty ? null : language,
              notes: _notes.text,
            ),
          );
      if (!mounted) return;
      setState(() {
        _server = saved;
        _saved = true;
      });
    } on Object catch (e) {
      if (mounted) setState(() => _error = messageFor(context, e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _autoText({
    required Key key,
    required TextEditingController controller,
    required String label,
    required bool editable,
    int maxLines = 1,
    TextInputType? keyboardType,
    TextDirection? forcedDirection,
  }) {
    final screenDirection = Directionality.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(label, style: Theme.of(context).textTheme.labelSmall),
        const SizedBox(height: 4),
        ValueListenableBuilder<TextEditingValue>(
          valueListenable: controller,
          builder: (context, value, _) => Directionality(
            textDirection: forcedDirection ?? contentDirection(value.text) ?? screenDirection,
            child: TextField(
              key: key,
              controller: controller,
              readOnly: !editable,
              maxLines: maxLines,
              keyboardType: keyboardType,
              onChanged: (_) => setState(() => _saved = false),
            ),
          ),
        ),
        const SizedBox(height: 12),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final text = Theme.of(context).textTheme;
    final colors = context.tokens;
    final editable = widget.editable;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(l.accounts_style_title, style: text.headlineSmall),
        const SizedBox(height: 4),
        Text(editable ? l.accounts_style_intro : l.accounts_style_read_only, style: text.bodySmall),
        const SizedBox(height: 12),
        _autoText(
          key: const ValueKey('style-tone'),
          controller: _tone,
          label: l.accounts_style_tone,
          editable: editable,
        ),
        Text(l.accounts_style_emoji, style: text.labelSmall),
        const SizedBox(height: 4),
        DropdownButtonFormField<String>(
          key: const ValueKey('style-emoji'),
          initialValue: _emoji,
          isExpanded: true,
          items: [
            for (final (value, label) in [
              ('none', l.accounts_style_emoji_none),
              ('light', l.accounts_style_emoji_light),
              ('heavy', l.accounts_style_emoji_heavy),
            ])
              DropdownMenuItem(value: value, child: Text(label)),
          ],
          onChanged: editable
              ? (value) {
                  if (value == null) return;
                  setState(() {
                    _emoji = value;
                    _saved = false;
                  });
                }
              : null,
        ),
        const SizedBox(height: 12),
        Text(l.accounts_style_hashtags, style: text.labelSmall),
        const SizedBox(height: 4),
        DropdownButtonFormField<String>(
          key: const ValueKey('style-hashtags'),
          initialValue: _hashtags,
          isExpanded: true,
          items: [
            for (final (value, label) in [
              ('none', l.accounts_style_hashtag_none),
              ('few', l.accounts_style_hashtag_few),
              ('many', l.accounts_style_hashtag_many),
            ])
              DropdownMenuItem(value: value, child: Text(label)),
          ],
          onChanged: editable
              ? (value) {
                  if (value == null) return;
                  setState(() {
                    _hashtags = value;
                    _saved = false;
                  });
                }
              : null,
        ),
        const SizedBox(height: 12),
        _autoText(
          key: const ValueKey('style-language'),
          controller: _language,
          label: l.accounts_style_language,
          editable: editable,
          forcedDirection: TextDirection.ltr,
        ),
        _autoText(
          key: const ValueKey('style-notes'),
          controller: _notes,
          label: l.accounts_style_notes,
          editable: editable,
          maxLines: 4,
        ),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(_error!, style: TextStyle(color: colors.danger)),
          ),
        if (editable)
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: FilledButton(
              key: const ValueKey('style-save'),
              onPressed: _busy ? null : _save,
              child: Text(_saved ? l.accounts_style_saved : l.action_save),
            ),
          ),
      ],
    );
  }
}
