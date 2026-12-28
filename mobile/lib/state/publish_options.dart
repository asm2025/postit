import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/state/accounts.dart';
import 'package:postit/state/workspace.dart';

/// The publish options an account's platform accepts, with any consent text.
final publishOptionsProvider = FutureProvider.autoDispose.family<OptionsSchema, String>((ref, accountId) {
  ref.watch(activeWorkspaceOwnerIdProvider);
  return ref.watch(accountsRepositoryProvider).publishOptions(accountId);
});
