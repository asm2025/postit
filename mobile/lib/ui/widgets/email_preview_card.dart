import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/http/api_error.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/email_preview.dart';
import 'package:postit/ui/email/email_document_helpers.dart';
import 'package:postit/ui/errors/messages.dart';
import 'package:postit/ui/theme/tokens.dart';
import 'package:postit/ui/widgets/violation_list.dart';

/// The email as one recipient would get it, rendered by the server through the account's own
/// renderer. A document already on the post is previewed at once; a change waits 600 ms after the
/// last one. The card stays mounted while the document is absent so the first typed character is
/// previewed as a change, not as an opening document.
class EmailPreviewCard extends ConsumerStatefulWidget {
  const EmailPreviewCard({
    super.key,
    required this.composerToken,
    required this.accountId,
    required this.doc,
    required this.options,
  });

  final Object composerToken;
  final String accountId;
  final EmailDocument? doc;
  final Map<String, Object?> options;

  @override
  ConsumerState<EmailPreviewCard> createState() => _EmailPreviewCardState();
}

class _EmailPreviewCardState extends ConsumerState<EmailPreviewCard> {
  EmailPreviewKey get _key => (token: widget.composerToken, accountId: widget.accountId);

  @override
  void initState() {
    super.initState();
    final doc = widget.doc;
    if (doc != null) {
      final options = widget.options;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        ref.read(emailPreviewProvider(_key).notifier).refreshNow(doc, options);
      });
    }
  }

  @override
  void didUpdateWidget(covariant EmailPreviewCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    final doc = widget.doc;
    if (doc == null) return;
    final changed =
        oldWidget.doc == null ||
        emailPreviewStamp(doc, widget.options) != emailPreviewStamp(oldWidget.doc!, oldWidget.options);
    if (changed) {
      ref.read(emailPreviewProvider(_key).notifier).schedulePreview(doc, widget.options);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final text = Theme.of(context).textTheme;
    final tokens = context.tokens;
    final state = ref.watch(emailPreviewProvider(_key));
    final doc = widget.doc;

    if (doc == null) {
      return Card(
        key: const ValueKey('email-preview-card'),
        margin: EdgeInsets.zero,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(l.email_preview_title, style: text.titleSmall),
              const SizedBox(height: 6),
              Text(l.email_preview_empty, key: const ValueKey('email-preview-empty'), style: text.bodySmall),
            ],
          ),
        ),
      );
    }

    final preview = state.preview;
    final stale = state.stale;
    final error = state.error;
    final apiError = error is ApiError ? error : null;
    final refused = stale;
    final otherError = error != null && !refused ? error : null;
    final violations = refused
        ? (apiError?.violations ?? const <Violation>[])
        : (preview?.violations ?? const <Violation>[]);
    final subject = preview?.subject ?? doc.subject;
    final preheader = preview != null ? preview.preheader : doc.preheader;

    return Card(
      key: const ValueKey('email-preview-card'),
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(l.email_preview_title, style: text.titleSmall),
            if (hasRichBlocks(doc)) ...[
              const SizedBox(height: 4),
              Text(l.email_preview_rich_layout, key: const ValueKey('email-preview-rich-note'), style: text.bodySmall),
            ],
            const SizedBox(height: 8),
            Opacity(
              key: const ValueKey('email-preview-content'),
              opacity: stale ? 0.5 : 1.0,
              child: Directionality(
                textDirection: emailDirection(doc.language),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(subject, key: const ValueKey('email-preview-subject'), style: text.titleMedium),
                    if (preheader != null && preheader.isNotEmpty)
                      Text(preheader, key: const ValueKey('email-preview-preheader'), style: text.bodySmall),
                    const SizedBox(height: 8),
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: tokens.raised,
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(color: tokens.line),
                      ),
                      child: preview == null
                          ? const SizedBox.shrink()
                          : Text(preview.text, key: const ValueKey('email-preview-text'), style: text.bodyMedium),
                    ),
                  ],
                ),
              ),
            ),
            if (state.pausedSeconds > 0) ...[
              const SizedBox(height: 6),
              Text(
                l.email_preview_paused(state.pausedSeconds),
                key: const ValueKey('email-preview-paused'),
                style: text.bodySmall?.copyWith(color: tokens.warning),
              ),
            ],
            if (preview == null && state.loading) ...[
              const SizedBox(height: 6),
              Row(
                children: [
                  const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      l.email_preview_loading,
                      key: const ValueKey('email-preview-loading'),
                      style: text.bodySmall,
                    ),
                  ),
                ],
              ),
            ],
            if (violations.isNotEmpty) ...[
              const SizedBox(height: 8),
              ViolationList(violations: violations, accounts: const [], platforms: const []),
            ],
            if (stale) ...[
              const SizedBox(height: 6),
              Text(l.email_preview_stale, key: const ValueKey('email-preview-stale'), style: text.bodySmall),
            ],
            if (otherError != null) ...[
              const SizedBox(height: 6),
              Text(
                messageFor(context, otherError),
                key: const ValueKey('email-preview-error'),
                style: text.bodySmall?.copyWith(color: tokens.danger),
              ),
              if (apiError != null && apiError.status == 422) ...[
                const SizedBox(height: 2),
                Text(
                  apiError.reason == 'account_disconnected'
                      ? l.email_preview_disconnected
                      : l.email_preview_unavailable,
                  key: const ValueKey('email-preview-hint'),
                  style: text.bodySmall,
                ),
              ],
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton(
                  key: const ValueKey('email-preview-retry'),
                  onPressed: () => ref.read(emailPreviewProvider(_key).notifier).refreshNow(doc, widget.options),
                  child: Text(l.action_retry),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
