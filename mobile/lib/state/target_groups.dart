import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/repositories/target_groups_repository.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/workspace.dart';

final targetGroupsRepositoryProvider = Provider<TargetGroupsRepository>(
  (ref) => TargetGroupsRepository(WorkspaceClient(ref.watch(apiDioProvider))),
);

/// Workspace-scoped: the active workspace's target groups, as far as the caller reaches them.
final targetGroupsProvider = FutureProvider.autoDispose<List<TargetGroupDto>>((ref) async {
  ref.watch(activeWorkspaceOwnerIdProvider);
  final page = await ref.watch(targetGroupsRepositoryProvider).list(page: 1, pageSize: 100);
  return page.data;
});
