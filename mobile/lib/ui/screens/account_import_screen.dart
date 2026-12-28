import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/files/csv_picker.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/accounts.dart';
import 'package:postit/state/import_follower.dart';
import 'package:postit/state/platforms.dart';
import 'package:postit/ui/errors/messages.dart';
import 'package:postit/ui/errors/violations.dart';
import 'package:postit/ui/format.dart';
import 'package:postit/ui/theme/tokens.dart';
import 'package:postit/ui/widgets/confirm_dialog.dart';
import 'package:postit/ui/widgets/load_error.dart';
import 'package:postit/ui/widgets/platform_badge.dart';
import 'package:postit/ui/widgets/schema_parser.dart';

/// Checks a CSV of credentials with the platform, then connects the valid rows.
class AccountImportScreen extends ConsumerStatefulWidget {
  const AccountImportScreen({super.key, required this.platform});
  final String platform;

  @override
  ConsumerState<AccountImportScreen> createState() => _AccountImportScreenState();
}

class _AccountImportScreenState extends ConsumerState<AccountImportScreen> {
  String? _fileName;
  String? _csvText;
  AccountImportDto? _import;
  Object? _error;
  String? _pickError;
  bool _busy = false;
  bool _polling = false;
  Timer? _timer;
  late final ImportFollower _follower;

  @override
  void initState() {
    super.initState();
    _follower = ref.read(importFollowerProvider);
  }

  @override
  void dispose() {
    _timer?.cancel();
    if (_import case final open?) _follower.follow(open);
    _csvText = null;
    super.dispose();
  }

  void _stopPolling() {
    _timer?.cancel();
    _timer = null;
  }

  void _schedulePoll() {
    _stopPolling();
    if (_import?.status == ImportStateDto.processing) {
      _timer = Timer.periodic(importPollInterval, (_) => _poll());
    }
  }

  /// Shows what the server last said of the import. A connecting one adds accounts as it goes, so
  /// the accounts list reloads the next time it is on screen.
  void _show(AccountImportDto next) {
    if (next.commit) ref.invalidate(accountsProvider);
    setState(() => _import = next);
  }

  /// Whether the import on screen still runs or waits for a decision. Another file would take its
  /// place and leave no way back to it.
  bool get _unfinished =>
      _import?.status == ImportStateDto.processing || _import?.status == ImportStateDto.awaitingDecision;

  Future<void> _poll() async {
    final id = _import?.id;
    if (id == null || _polling) return;
    _polling = true;
    try {
      final next = await ref.read(accountsRepositoryProvider).getImport(id);
      if (!mounted || _import?.id != id) return;
      _error = null;
      _show(next);
      if (next.status != ImportStateDto.processing) _stopPolling();
    } on Object catch (e) {
      // Keep the timer running: the next tick retries until a terminal status.
      if (mounted) setState(() => _error = e);
    } finally {
      _polling = false;
    }
  }

  Future<void> _pick() async {
    final l = AppLocalizations.of(context);
    setState(() {
      _pickError = null;
      _error = null;
    });
    try {
      final picked = await CsvPicker.pick();
      if (!mounted || picked == null) return;
      _stopPolling();
      setState(() {
        _fileName = picked.name;
        _csvText = picked.text;
        _import = null;
      });
    } on CsvNotUtf8 {
      if (mounted) setState(() => _pickError = l.import_not_utf8);
    } on Object catch (e) {
      if (mounted) setState(() => _pickError = messageFor(context, e));
    }
  }

  Future<void> _start({required bool commit}) async {
    final csv = _csvText;
    if (csv == null) return;
    setState(() {
      _busy = true;
      _error = null;
      _pickError = null;
    });
    try {
      final started = await ref.read(accountsRepositoryProvider).importCsv(widget.platform, csv, commit: commit);
      if (!mounted) return _follower.follow(started);
      if (commit) {
        _csvText = null;
        _fileName = null;
      }
      _show(started);
      _schedulePoll();
    } on Object catch (e) {
      if (mounted) setState(() => _error = e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _continue() async {
    final current = _import;
    if (current == null) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final next = await ref.read(accountsRepositoryProvider).continueImport(current.id);
      if (!mounted) return _follower.follow(next);
      _show(next);
      _schedulePoll();
    } on Object catch (e) {
      if (mounted) setState(() => _error = e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _cancel() async {
    final current = _import;
    if (current == null) return;
    final l = AppLocalizations.of(context);
    final ok = await confirmAction(
      context,
      title: l.import_cancel_title,
      body: l.import_cancel_body,
      confirmText: l.import_cancel_button,
    );
    if (!ok || !mounted) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final next = await ref.read(accountsRepositoryProvider).cancelImport(current.id);
      if (!mounted) return;
      _show(next);
    } on Object catch (e) {
      if (mounted) setState(() => _error = e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _rowStatusLabel(AppLocalizations l, AccountImportDto importDto, ImportRowDto row) {
    if (importDto.commit && row.status == ImportStatusDto.ok && row.accountIds.isNotEmpty) {
      return l.import_status_connected;
    }
    return switch (row.status) {
      ImportStatusDto.ok => l.import_status_ok,
      ImportStatusDto.invalidFields => l.import_status_invalid_fields,
      ImportStatusDto.invalidCredentials => l.import_status_invalid_credentials,
      ImportStatusDto.alreadyConnected => l.import_status_already_connected,
      ImportStatusDto.connectedElsewhere => l.import_status_connected_elsewhere,
      ImportStatusDto.nothingFound => l.import_status_nothing_found,
      ImportStatusDto.platformError => l.import_status_platform_error,
      _ => row.status.toJson(),
    };
  }

  String? _stopReason(AppLocalizations l, ImportStopDto? stop) => switch (stop) {
    ImportStopDto.maxRows => l.import_stopped_max_rows,
    ImportStopDto.maxBytes => l.import_stopped_max_bytes,
    ImportStopDto.unreadable => l.import_stopped_unreadable,
    _ => stop?.toJson(),
  };

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final text = Theme.of(context).textTheme;
    final colors = context.tokens;
    final platformsState = ref.watch(platformsProvider);
    if (platformsState is! AsyncData<List<AgentDescriptor>>) {
      return Scaffold(
        appBar: AppBar(title: Text(l.import_title)),
        body: platformsState.hasError
            ? LoadError(state: platformsState, onRetry: () => ref.invalidate(platformsProvider))
            : const Center(child: CircularProgressIndicator()),
      );
    }
    final platforms = platformsState.value;
    AgentDescriptor? descriptor;
    for (final p in platforms) {
      if (p.platform.toJson() == widget.platform) descriptor = p;
    }
    final credential = descriptor != null && descriptor.connect.method == ConnectMethodMethod.credentials;
    if (!credential) {
      return Scaffold(
        appBar: AppBar(title: Text(l.import_title)),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Text(platforms.isEmpty && descriptor == null ? l.connect_none : l.connect_unknown_platform),
          ),
        ),
      );
    }
    final fields = parseSchema(descriptor.connect.schema?.additionalProperties ?? const <String, Object?>{});
    final columns = [for (final f in fields) f.name];
    final importDto = _import;
    final dryRunCompleted = importDto != null && !importDto.commit && importDto.status == ImportStateDto.completed;
    final okCount = importDto?.counts['ok'] ?? 0;

    return Scaffold(
      appBar: AppBar(title: Text(l.import_title)),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(l.import_intro, style: text.bodySmall),
            const SizedBox(height: 12),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: PlatformBadge(platform: descriptor),
            ),
            const SizedBox(height: 12),
            Text(
              '${l.import_columns} ${columns.join(', ')}${l.import_columns_optional(l.import_display_name)}',
              style: text.bodySmall,
            ),
            const SizedBox(height: 12),
            Text(l.import_file, style: text.labelSmall),
            const SizedBox(height: 4),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                OutlinedButton(
                  key: const ValueKey('import-pick'),
                  onPressed: _busy || _unfinished ? null : _pick,
                  child: Text(l.import_pick_file),
                ),
                if (_fileName != null) Text(_fileName!, key: const ValueKey('import-file-name'), style: text.bodySmall),
              ],
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton(
                  key: const ValueKey('import-check'),
                  onPressed: _busy || _unfinished || _csvText == null ? null : () => _start(commit: false),
                  child: Text(l.import_check),
                ),
                if (dryRunCompleted && okCount > 0 && _csvText != null)
                  OutlinedButton(
                    key: const ValueKey('import-connect'),
                    onPressed: _busy ? null : () => _start(commit: true),
                    child: Text(l.import_connect_valid),
                  )
                else if (dryRunCompleted && _csvText == null)
                  OutlinedButton(
                    key: const ValueKey('import-pick-again'),
                    onPressed: _busy ? null : _pick,
                    child: Text(l.import_pick_again),
                  ),
              ],
            ),
            if (_pickError != null)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(_pickError!, style: TextStyle(color: colors.danger)),
              ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(messageFor(context, _error!), style: TextStyle(color: colors.danger)),
              ),
            if (importDto != null) ..._importState(context, l, importDto, fields),
          ],
        ),
      ),
    );
  }

  List<Widget> _importState(
    BuildContext context,
    AppLocalizations l,
    AccountImportDto importDto,
    List<SchemaFieldSpec> fields,
  ) {
    final text = Theme.of(context).textTheme;
    final colors = context.tokens;
    final reason = _stopReason(l, importDto.stopped);
    final children = <Widget>[];

    if (importDto.status == ImportStateDto.processing) {
      children.addAll([
        const SizedBox(height: 16),
        LinearProgressIndicator(value: importDto.rowsTotal > 0 ? importDto.rowsDone / importDto.rowsTotal : 0),
        const SizedBox(height: 8),
        Text(l.import_progress, style: text.labelSmall),
        Text(
          l.import_progress_text(formatNumber(context, importDto.rowsDone), formatNumber(context, importDto.rowsTotal)),
          style: text.bodySmall,
        ),
      ]);
    }

    if (importDto.status == ImportStateDto.awaitingDecision) {
      children.addAll([
        const SizedBox(height: 16),
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: colors.raised,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: colors.line),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(l.import_waiting('${importDto.lastLine}', reason ?? '')),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 4,
                children: [
                  FilledButton(
                    key: const ValueKey('import-continue'),
                    onPressed: _busy ? null : _continue,
                    child: Text(l.import_connect_read(importDto.rowsTotal)),
                  ),
                  OutlinedButton(
                    key: const ValueKey('import-cancel'),
                    onPressed: _busy ? null : _cancel,
                    child: Text(l.import_cancel_button),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Text(l.import_waiting_expiry, style: text.bodySmall),
            ],
          ),
        ),
      ]);
    } else if (importDto.stopped != null && importDto.status != ImportStateDto.canceled) {
      if (importDto.status == ImportStateDto.completed && importDto.commit) {
        children.add(
          Padding(padding: const EdgeInsets.only(top: 12), child: Text(l.import_remove_lines('${importDto.lastLine}'))),
        );
      } else if (importDto.status != ImportStateDto.failed) {
        children.add(
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Text(
              importDto.commit
                  ? l.import_stopped_commit('${importDto.lastLine}', reason ?? '')
                  : l.import_stopped_check('${importDto.lastLine}', reason ?? ''),
              style: text.bodySmall,
            ),
          ),
        );
      }
    }

    if (importDto.status == ImportStateDto.canceled) {
      children.add(Padding(padding: const EdgeInsets.only(top: 12), child: Text(l.import_canceled)));
    }
    if (importDto.status == ImportStateDto.failed) {
      children.add(
        Padding(
          padding: const EdgeInsets.only(top: 12),
          child: Text(l.import_failed, style: TextStyle(color: colors.danger)),
        ),
      );
    }

    if (importDto.rows.isNotEmpty) {
      children.addAll([
        const SizedBox(height: 16),
        Text(l.import_report, style: text.headlineSmall),
        const SizedBox(height: 8),
        for (final row in importDto.rows)
          Container(
            key: ValueKey('import-row-${row.row}'),
            margin: const EdgeInsets.only(bottom: 8),
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: colors.surface,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: colors.line),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text('${row.line}', style: text.labelSmall),
                    Text(_rowStatusLabel(l, importDto, row), style: text.titleSmall),
                    if (row.field != null) Text(row.field!, style: text.labelSmall),
                  ],
                ),
                for (final code in row.violations)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      importViolationMessage(
                        context,
                        code,
                        column: row.field,
                        spec: fields.where((f) => f.name == row.field).firstOrNull,
                      ),
                      style: text.bodySmall,
                    ),
                  ),
              ],
            ),
          ),
      ]);
    }
    return children;
  }
}
