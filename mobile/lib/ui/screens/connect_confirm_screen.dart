import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/http/api_error.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/accounts.dart';
import 'package:postit/state/pending_connection.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/setup.dart';
import 'package:postit/ui/errors/messages.dart';
import 'package:postit/ui/theme/tokens.dart';
import 'package:postit/ui/widgets/auto_text.dart';

/// The accounts a started connection reached, each with a box, all ticked.
class ConnectConfirmScreen extends ConsumerStatefulWidget {
  const ConnectConfirmScreen({super.key});

  @override
  ConsumerState<ConnectConfirmScreen> createState() => _ConnectConfirmScreenState();
}

class _ConnectConfirmScreenState extends ConsumerState<ConnectConfirmScreen> {
  String? _connectId;
  Set<String> _chosen = const {};
  ConfirmResponse? _result;
  String? _error;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _show(ref.read(pendingConnectionProvider));
  }

  void _show(PendingConnectionHolder? holder) {
    _connectId = holder?.connectId;
    _chosen = {...?holder?.discovered.map((a) => a.remoteId)};
    _result = null;
    _error = null;
    _busy = false;
  }

  /// Drops [holder] unless another connection has taken its place meanwhile.
  void _drop(PendingConnectionHolder holder) {
    if (ref.read(pendingConnectionProvider)?.connectId == holder.connectId) {
      ref.read(pendingConnectionProvider.notifier).clear();
    }
  }

  /// Whether the screen still shows [holder], after a wait.
  bool _shows(PendingConnectionHolder holder) => mounted && _connectId == holder.connectId;

  List<String> _orderedChosen(PendingConnectionHolder holder) => [
    for (final account in holder.discovered)
      if (_chosen.contains(account.remoteId)) account.remoteId,
  ];

  Future<void> _confirm(PendingConnectionHolder holder) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final result = await ref
          .read(accountsRepositoryProvider)
          .confirmConnection(holder.connectId, _orderedChosen(holder));
      if (!mounted) return;
      _drop(holder);
      ref
        ..invalidate(accountsProvider)
        ..invalidate(pendingConnectionsProvider);
      if (_shows(holder)) setState(() => _result = result);
    } on Object catch (e) {
      if (!_shows(holder)) return;
      if (_isGone(e)) {
        _drop(holder);
        ref.invalidate(pendingConnectionsProvider);
        setState(() => _error = null);
      } else {
        setState(() => _error = messageFor(context, e));
      }
    } finally {
      if (_shows(holder)) setState(() => _busy = false);
    }
  }

  static bool _isGone(Object error) => error is ApiError && (error.status == 404 || error.code == 'not_found');

  Future<void> _cancel(PendingConnectionHolder holder) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final pendingId = holder.pendingId;
      if (pendingId != null) {
        await ref.read(accountsRepositoryProvider).cancelPending(pendingId);
        ref.invalidate(pendingConnectionsProvider);
      }
      if (!mounted || !_shows(holder)) return;
      _drop(holder);
      context.go(ref.read(setupReturnPathProvider).take() ?? '/profile/accounts');
    } on Object catch (e) {
      if (!_shows(holder)) return;
      if (_isGone(e)) {
        _drop(holder);
        ref.invalidate(pendingConnectionsProvider);
        setState(() => _error = null);
      } else {
        setState(() => _error = messageFor(context, e));
      }
    } finally {
      if (_shows(holder)) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final text = Theme.of(context).textTheme;
    final colors = context.tokens;
    // Another connection can come back while this screen is open; it starts over with that one.
    ref.listen(pendingConnectionProvider, (previous, next) {
      if (next != null && next.connectId != _connectId) setState(() => _show(next));
    });
    final holder = ref.watch(pendingConnectionProvider);
    final now = ref.watch(clockProvider)();
    final myId = ref.watch(meProvider).value?.id;
    final expired = holder == null || !now.isBefore(holder.expiresAt) || (myId != null && holder.userId != myId);
    if (holder != null && expired) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) ref.read(pendingConnectionProvider.notifier).current();
      });
    }

    return Scaffold(
      appBar: AppBar(title: Text(l.connect_check)),
      body: _result != null
          ? SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(l.checklist_connected(_result!.connected.length), style: text.titleMedium),
                  if (_result!.skippedElsewhere > 0) ...[
                    const SizedBox(height: 8),
                    Text(l.checklist_skipped_elsewhere(_result!.skippedElsewhere)),
                  ],
                  const SizedBox(height: 16),
                  Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: FilledButton(
                      key: const ValueKey('connect-done'),
                      onPressed: () => context.go(ref.read(setupReturnPathProvider).take() ?? '/profile/accounts'),
                      child: Text(l.checklist_done),
                    ),
                  ),
                ],
              ),
            )
          : expired
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(l.checklist_expired, textAlign: TextAlign.center),
                    const SizedBox(height: 12),
                    OutlinedButton(
                      key: const ValueKey('checklist-start-again'),
                      onPressed: () {
                        final platform = holder?.platform;
                        ref.read(pendingConnectionProvider.notifier).clear();
                        context.go(
                          platform == null
                              ? '/profile/accounts/connect'
                              : '/profile/accounts/connect/$platform/credentials',
                        );
                      },
                      child: Text(l.checklist_start_again),
                    ),
                  ],
                ),
              ),
            )
          : SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(l.checklist_title, style: text.headlineSmall),
                  const SizedBox(height: 4),
                  Text(
                    '${l.checklist_intro} ${l.checklist_minutes_left(math.max(0, (holder.expiresAt.difference(now).inSeconds / 60).ceil()))}',
                    style: text.bodySmall,
                  ),
                  const SizedBox(height: 12),
                  for (final account in holder.discovered)
                    CheckboxListTile(
                      key: ValueKey('discovered-${account.remoteId}'),
                      contentPadding: EdgeInsets.zero,
                      title: AutoDirectionText(account.displayName),
                      subtitle: account.handle == null
                          ? null
                          : Text(account.handle!, textDirection: TextDirection.ltr, style: text.bodySmall),
                      value: _chosen.contains(account.remoteId),
                      onChanged: (on) => setState(() {
                        if (on == true) {
                          _chosen.add(account.remoteId);
                        } else {
                          _chosen.remove(account.remoteId);
                        }
                      }),
                    ),
                  if (_error != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text(_error!, style: TextStyle(color: colors.danger)),
                    ),
                  const SizedBox(height: 16),
                  Row(
                    children: [
                      Expanded(
                        child: FilledButton(
                          key: const ValueKey('connect-confirm'),
                          onPressed: _busy || _chosen.isEmpty ? null : () => _confirm(holder),
                          child: Text(l.action_confirm),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: OutlinedButton(
                          key: const ValueKey('connect-cancel'),
                          onPressed: _busy ? null : () => _cancel(holder),
                          child: Text(l.action_cancel),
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
