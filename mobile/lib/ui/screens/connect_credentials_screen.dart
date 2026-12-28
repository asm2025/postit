import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/http/api_error.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/accounts.dart';
import 'package:postit/state/pending_connection.dart';
import 'package:postit/state/platforms.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/ui/errors/messages.dart';
import 'package:postit/ui/errors/violations.dart';
import 'package:postit/ui/i18n/agent_text.dart';
import 'package:postit/ui/theme/tokens.dart';
import 'package:postit/ui/widgets/load_error.dart';
import 'package:postit/ui/widgets/platform_badge.dart';
import 'package:postit/ui/widgets/schema_form.dart';
import 'package:postit/ui/widgets/schema_parser.dart';
import 'package:url_launcher/url_launcher.dart';

class ConnectCredentialsScreen extends ConsumerWidget {
  const ConnectCredentialsScreen({super.key, required this.platform});
  final String platform;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppLocalizations.of(context);
    final platforms = ref.watch(platformsProvider);
    AgentDescriptor? descriptor;
    for (final p in platforms.value ?? const <AgentDescriptor>[]) {
      if (p.platform.toJson() == platform) descriptor = p;
    }
    return Scaffold(
      appBar: AppBar(title: Text(l.accounts_connect)),
      body: switch (platforms) {
        AsyncData() when descriptor != null => _CredentialsForm(
          key: ValueKey(descriptor.platform.toJson()),
          platform: descriptor,
        ),
        AsyncData() => Center(
          child: Padding(padding: const EdgeInsets.all(24), child: Text(l.connect_unknown_platform)),
        ),
        AsyncError() => LoadError(state: platforms, onRetry: () => ref.invalidate(platformsProvider)),
        _ => const Center(child: CircularProgressIndicator()),
      },
    );
  }
}

class _CredentialsForm extends ConsumerStatefulWidget {
  const _CredentialsForm({super.key, required this.platform});
  final AgentDescriptor platform;

  @override
  ConsumerState<_CredentialsForm> createState() => _CredentialsFormState();
}

class _CredentialsFormState extends ConsumerState<_CredentialsForm> {
  late final List<SchemaFieldSpec> _fields;
  late Map<String, Object?> _values;
  Map<String, String> _errors = const {};
  String? _general;
  bool _empty = false;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    final schema = widget.platform.connect.schema?.additionalProperties ?? const <String, Object?>{};
    _fields = parseSchema(schema);
    _values = initialValues(_fields);
  }

  Future<void> _submit() async {
    setState(() {
      _busy = true;
      _errors = const {};
      _general = null;
      _empty = false;
    });
    try {
      final check = await ref
          .read(accountsRepositoryProvider)
          .checkCredentials(widget.platform.platform.toJson() as String, submittedValues(_fields, _values));
      if (!mounted) return;
      if (check.connectId == null || check.expiresAt == null || check.discovered.isEmpty) {
        setState(() => _empty = true);
        return;
      }
      final myId = ref.read(meProvider).value?.id;
      if (myId == null) {
        setState(() => _general = AppLocalizations.of(context).error_unauthenticated);
        return;
      }
      ref
          .read(pendingConnectionProvider.notifier)
          .save(
            PendingConnectionHolder(
              connectId: check.connectId!,
              pendingId: check.pendingId,
              platform: widget.platform.platform.toJson() as String,
              discovered: check.discovered,
              expiresAt: check.expiresAt!,
              userId: myId,
            ),
          );
      if (mounted) context.go('/profile/accounts/connect/confirm');
    } on ApiError catch (e) {
      if (!mounted) return;
      final fields = fieldErrors(context, e);
      String? general;
      if (e.code == 'validation_failed') {
        if (e.violations.isEmpty) {
          general = messageFor(context, e);
        } else if (fields.isEmpty) {
          general = violationMessage(context, e.violations.first);
        }
      } else if (e.code == 'credentials_invalid' && e.field != null) {
        // The field error carries the refusal.
      } else if (e.agentMessage != null) {
        general = agentText(e.agentMessage!);
      } else {
        general = messageFor(context, e);
      }
      setState(() {
        _errors = fields;
        _general = general;
      });
    } on Object catch (e) {
      if (mounted) setState(() => _general = messageFor(context, e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final text = Theme.of(context).textTheme;
    final colors = context.tokens;
    final guide = widget.platform.guide;
    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: PlatformBadge(platform: widget.platform, size: 36),
          ),
          const SizedBox(height: 16),
          if (guide.steps.isNotEmpty || guide.url != null) ...[
            Text(l.connect_guide, style: text.titleMedium),
            const SizedBox(height: 8),
            for (final step in guide.steps)
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('• '),
                    Expanded(child: Text(agentText(step), style: text.bodyMedium)),
                  ],
                ),
              ),
            if (guide.url != null)
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: Tooltip(
                  message: guide.url!,
                  child: TextButton(
                    key: const ValueKey('guide-link'),
                    onPressed: () => launchUrl(Uri.parse(guide.url!), mode: LaunchMode.externalApplication),
                    child: Text(l.connect_more_help),
                  ),
                ),
              ),
            const SizedBox(height: 16),
          ],
          SchemaForm(
            fields: _fields,
            values: _values,
            errors: _errors,
            onChanged: (next) => setState(() {
              _values = next;
              _empty = false;
            }),
          ),
          if (_general != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Text(_general!, style: TextStyle(color: colors.danger)),
            ),
          if (_empty)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Text(l.connect_no_accounts, style: TextStyle(color: colors.danger)),
            ),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: FilledButton(
              key: const ValueKey('connect-check'),
              onPressed: _busy ? null : _submit,
              child: _busy
                  ? const SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2))
                  : Text(l.connect_check),
            ),
          ),
        ],
      ),
    );
  }
}
