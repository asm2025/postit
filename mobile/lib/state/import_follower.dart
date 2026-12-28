import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/auth/session_manager.dart';
import 'package:postit/data/http/api_error.dart';
import 'package:postit/state/accounts.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/workspace.dart';

/// How often a running import is asked for.
const importPollInterval = Duration(seconds: 2);

/// Follows a connecting import whose screen was closed: the server goes on connecting accounts, so
/// the accounts list reloads whenever more of them are in.
class ImportFollower {
  ImportFollower(this._ref);
  final Ref _ref;
  final _timers = <String, Timer>{};

  static int _connected(AccountImportDto import) => import.rows.where((r) => r.accountIds.isNotEmpty).length;

  /// Follows [import] until it ends or waits for a decision.
  void follow(AccountImportDto import) {
    if (!import.commit || import.status != ImportStateDto.processing) return;
    var connected = _connected(import);
    var asking = false;
    _timers.remove(import.id)?.cancel();
    _timers[import.id] = Timer.periodic(importPollInterval, (timer) async {
      if (asking) return;
      // Imports belong to the user's own workspace; the accounts reload anyway on coming back.
      if (_ref.read(activeWorkspaceOwnerIdProvider) != null ||
          _ref.read(sessionStateProvider).status != SessionStatus.signedIn) {
        return _stop(import.id, timer);
      }
      asking = true;
      try {
        final next = await _ref.read(accountsRepositoryProvider).getImport(import.id);
        if (!timer.isActive) return;
        if (next.status != ImportStateDto.processing) _stop(import.id, timer);
        if (_connected(next) != connected) {
          connected = _connected(next);
          _ref.invalidate(accountsProvider);
        }
      } on ApiError catch (e) {
        // Gone, or not this user's: asking again changes nothing. Anything else may pass.
        if (e.status >= 400 && e.status < 500 && e.status != 429) _stop(import.id, timer);
      } finally {
        asking = false;
      }
    });
  }

  void _stop(String id, Timer timer) {
    timer.cancel();
    if (identical(_timers[id], timer)) _timers.remove(id);
  }

  void stopAll() {
    for (final timer in _timers.values) {
      timer.cancel();
    }
    _timers.clear();
  }
}

final importFollowerProvider = Provider<ImportFollower>((ref) {
  final follower = ImportFollower(ref);
  ref.onDispose(follower.stopAll);
  return follower;
});
