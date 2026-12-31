import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/http/api_error.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/accounts.dart';
import 'package:postit/state/brand_profile.dart';
import 'package:postit/state/composer_state.dart';
import 'package:postit/state/workspace.dart';
import 'package:postit/ui/compose/formats.dart';
import 'package:postit/ui/email/email_document_helpers.dart';
import 'package:postit/ui/errors/messages.dart';
import 'package:postit/ui/theme/tokens.dart';
import 'package:postit/ui/widgets/audience_picker.dart';
import 'package:postit/ui/widgets/auto_text.dart';
import 'package:postit/ui/widgets/email_preview_card.dart';
import 'package:postit/ui/widgets/violation_list.dart';

/// A direct target's controls: the audience picker, the plain-text email editor (or a read-only
/// view of a web-authored document), the server preview, and an owner's test send. A direct agent
/// without an email document editor shows the placeholder under the audience picker.
class EmailTargetSection extends ConsumerStatefulWidget {
  const EmailTargetSection({
    super.key,
    required this.composerToken,
    required this.account,
    required this.platform,
    required this.state,
    this.violations = const [],
    required this.onChanged,
  });

  final Object composerToken;
  final AccountDto account;
  final AgentDescriptor platform;
  final ComposerState state;

  /// This target's violations from the composer's validation, handed on to the audience picker.
  final List<Violation> violations;

  final void Function(TargetOverride?) onChanged;

  @override
  ConsumerState<EmailTargetSection> createState() => _EmailTargetSectionState();
}

class _EmailTargetSectionState extends ConsumerState<EmailTargetSection> {
  late final TextEditingController _subject;
  late final TextEditingController _preheader;
  late final TextEditingController _body;
  EmailLanguage? _languageChoice;
  bool _sending = false;
  bool _sent = false;
  Object? _sendError;

  TargetOverride? _own() => widget.state.overrides[widget.account.id];

  Map<String, Object?> _patch() => _own()?.patch ?? const <String, Object?>{};

  Map<String, Object?> _options() => _own()?.options ?? const <String, Object?>{};

  @override
  void initState() {
    super.initState();
    final doc = parseEmailFromPatch(_patch());
    _subject = TextEditingController(text: doc?.subject ?? '');
    _preheader = TextEditingController(text: doc?.preheader ?? '');
    _body = TextEditingController(text: plainBodyOf(doc));
  }

  @override
  void didUpdateWidget(covariant EmailTargetSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    final doc = parseEmailFromPatch(_patch());
    if (doc == null) {
      if (_subject.text.isNotEmpty) _subject.text = '';
      if (_preheader.text.isNotEmpty) _preheader.text = '';
      if (_body.text.isNotEmpty) _body.text = '';
      return;
    }
    if (doc.subject != _subject.text) _subject.text = doc.subject;
    final preheader = doc.preheader ?? '';
    if (preheader != _preheader.text) _preheader.text = preheader;
    final body = plainBodyOf(doc);
    if (body != _body.text) _body.text = body;
  }

  @override
  void dispose() {
    _subject.dispose();
    _preheader.dispose();
    _body.dispose();
    super.dispose();
  }

  static List<String> _strings(Object? value) => value is List
      ? [
          for (final item in value)
            if (item is String) item,
        ]
      : const [];

  void _emit(Map<String, Object?> patch, Map<String, Object?> options) {
    if (patch.isEmpty && options.isEmpty) {
      widget.onChanged(null);
    } else {
      widget.onChanged(TargetOverride(patch: {...patch}, options: {...options}));
    }
  }

  void _setAudience(List<String> lists, List<String> tags) {
    final current = _options();
    final options = <String, Object?>{
      for (final entry in current.entries)
        if (entry.key != 'lists' && entry.key != 'tags') entry.key: entry.value,
      if (lists.isNotEmpty) 'lists': lists,
      if (tags.isNotEmpty) 'tags': tags,
    };
    _emit(_patch(), options);
  }

  void _setEmail(EmailDocument doc) {
    final patch = {..._patch(), 'email': doc.toJson()};
    _emit(patch, _options());
  }

  void _onEmailEdited(BrandProfileDto? brand) {
    final current = parseEmailFromPatch(_patch());
    final language = _languageChoice ?? current?.language ?? defaultEmailLanguage(brand);
    final doc = buildPlainTextEmail(
      subject: _subject.text,
      preheader: _preheader.text,
      body: _body.text,
      language: language,
    );
    setState(() {
      _sent = false;
      _sendError = null;
    });
    _setEmail(doc);
  }

  Future<void> _sendTest(EmailDocument doc) async {
    if (_sending) return;
    setState(() {
      _sending = true;
      _sent = false;
      _sendError = null;
    });
    try {
      await ref.read(accountsRepositoryProvider).testEmail(widget.account.id, email: doc);
      if (!mounted) return;
      setState(() {
        _sending = false;
        _sent = true;
      });
    } on Object catch (e) {
      if (!mounted) return;
      setState(() {
        _sending = false;
        _sendError = e;
      });
    }
  }

  ({String message, bool account}) _failure(BuildContext context, AppLocalizations l, Object error) {
    if (error is! ApiError) return (message: messageFor(context, error), account: false);
    switch (error.code) {
      case 'email_address_missing':
        return (message: l.email_test_address_missing, account: false);
      case 'live_publish_disabled':
        return (message: l.email_test_live_off, account: false);
      case 'test_send_refused':
        final detail = error.detail;
        if (detail != null && detail.isNotEmpty) {
          return (message: l.email_test_refused_detail(messageFor(context, error), detail), account: false);
        }
        return (message: messageFor(context, error), account: false);
      case 'request_timeout':
        return (message: l.email_test_timeout, account: false);
      case 'credentials_invalid':
        return (message: l.email_test_credentials, account: true);
      case 'rate_limited':
        final seconds = error.retryAfter?.inSeconds ?? 0;
        return (message: seconds > 0 ? l.email_test_wait(seconds) : messageFor(context, error), account: false);
      default:
        return (message: messageFor(context, error), account: false);
    }
  }

  Widget _emailFields(AppLocalizations l, TextTheme text, bool editable, EmailDocument? doc, BrandProfileDto? brand) {
    final tokens = context.tokens;
    final language = _languageChoice ?? doc?.language ?? defaultEmailLanguage(brand);
    final currentTag = language.toJson();
    final tags = <String>[
      for (final value in EmailLanguageValue.values) value.value,
      if (!EmailLanguageValue.values.any((value) => value.value == currentTag)) currentTag,
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          label: '${l.email_subject_label} ${l.audience_required}',
          child: ExcludeSemantics(
            child: Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(l.email_subject_label, style: text.labelMedium),
                Text(' *', style: text.labelMedium?.copyWith(color: tokens.danger)),
              ],
            ),
          ),
        ),
        const SizedBox(height: 4),
        TextField(
          key: const ValueKey('email-subject'),
          controller: _subject,
          enabled: editable,
          textDirection: contentDirection(_subject.text),
          decoration: const InputDecoration(),
          onChanged: editable ? (_) => _onEmailEdited(brand) : null,
        ),
        const SizedBox(height: 8),
        TextField(
          key: const ValueKey('email-preheader'),
          controller: _preheader,
          enabled: editable,
          textDirection: contentDirection(_preheader.text),
          decoration: InputDecoration(labelText: l.email_preheader_label, helperText: l.email_preheader_helper),
          onChanged: editable ? (_) => _onEmailEdited(brand) : null,
        ),
        if (EmailLanguageValue.values.length > 1) ...[
          const SizedBox(height: 8),
          DropdownButtonFormField<String>(
            key: const ValueKey('email-language'),
            initialValue: currentTag,
            isExpanded: true,
            decoration: InputDecoration(labelText: l.email_language_label),
            items: [for (final tag in tags) DropdownMenuItem(value: tag, child: Text(tag))],
            onChanged: editable
                ? (tag) {
                    if (tag == null) return;
                    setState(() => _languageChoice = EmailLanguage.fromJson(tag));
                    if (doc != null) _onEmailEdited(brand);
                  }
                : null,
          ),
        ],
        const SizedBox(height: 8),
        TextField(
          key: const ValueKey('email-body'),
          controller: _body,
          enabled: editable,
          minLines: 4,
          maxLines: 12,
          textDirection: contentDirection(_body.text),
          decoration: InputDecoration(labelText: l.email_body_label),
          onChanged: editable ? (_) => _onEmailEdited(brand) : null,
        ),
      ],
    );
  }

  Widget _testSend(AppLocalizations l, TextTheme text, PostitTokens tokens, EmailDocument? doc) {
    final error = _sendError;
    final apiError = error is ApiError ? error : null;
    final violations = apiError != null && apiError.code == 'validation_failed'
        ? apiError.violations
        : const <Violation>[];
    final failure = error != null && violations.isEmpty ? _failure(context, l, error) : null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: OutlinedButton(
            key: const ValueKey('email-test-send'),
            onPressed: (_sending || doc == null) ? null : () => _sendTest(doc),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (_sending) ...[
                  const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
                  const SizedBox(width: 8),
                ],
                Text(_sending ? l.email_test_sending : l.email_test_send),
              ],
            ),
          ),
        ),
        if (_sent)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(l.email_test_sent, key: const ValueKey('email-test-sent'), style: text.bodySmall),
          ),
        if (failure != null)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              failure.message,
              key: const ValueKey('email-test-error'),
              style: text.bodySmall?.copyWith(color: tokens.danger),
            ),
          ),
        if (failure != null && failure.account)
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton(
              key: const ValueKey('email-test-open-account'),
              onPressed: () => context.go('/profile/accounts/${widget.account.id}'),
              child: Text(l.email_test_open_account),
            ),
          ),
        if (violations.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: ViolationList(violations: violations, accounts: const [], platforms: const []),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final text = Theme.of(context).textTheme;
    final tokens = context.tokens;
    final access = ref.watch(workspaceAccessProvider);
    final editable = access.atLeast(DelegatedLevel.edit);
    final patch = _patch();
    final options = _options();
    final selectedLists = _strings(options['lists']);
    final tags = _strings(options['tags']);
    final isEmailAgent = effectiveFormats(widget.account, widget.platform).any((f) => f.id == FormatId.htmlEmail);
    final brand = isEmailAgent ? ref.watch(brandProfileProvider).value : null;
    final doc = parseEmailFromPatch(patch);
    final unreadable = hasUnreadableEmail(patch);
    final mobileEditable = isMobileEditableEmail(patch);
    final showPreview = isEmailAgent && !unreadable && editable;

    return Column(
      key: ValueKey('email-target-${widget.account.id}'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AudiencePicker(
          composerToken: widget.composerToken,
          selectedListIds: selectedLists,
          tags: tags,
          editable: editable,
          violations: widget.violations,
          onChanged: _setAudience,
        ),
        if (!isEmailAgent) ...[
          const SizedBox(height: 8),
          Text(l.target_direct_placeholder, key: const ValueKey('email-direct-placeholder'), style: text.bodySmall),
        ] else ...[
          const SizedBox(height: 16),
          if (unreadable)
            Text(l.email_unreadable, key: const ValueKey('email-unreadable-notice'), style: text.bodySmall)
          else if (mobileEditable) ...[
            _emailFields(l, text, editable, doc, brand),
            if (showPreview) ...[
              const SizedBox(height: 12),
              EmailPreviewCard(
                composerToken: widget.composerToken,
                accountId: widget.account.id,
                doc: doc,
                options: options,
              ),
            ],
            if (access.own) ...[const SizedBox(height: 8), _testSend(l, text, tokens, doc)],
          ] else ...[
            Text(l.email_rich_read_only, key: const ValueKey('email-rich-banner'), style: text.bodySmall),
            if (showPreview) ...[
              const SizedBox(height: 12),
              EmailPreviewCard(
                composerToken: widget.composerToken,
                accountId: widget.account.id,
                doc: doc,
                options: options,
              ),
            ],
            if (access.own) ...[const SizedBox(height: 8), _testSend(l, text, tokens, doc)],
          ],
        ],
      ],
    );
  }
}
