import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:postit/data/repositories/publishing_repository.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/workspace.dart';

final publishingRepositoryProvider = Provider<PublishingRepository>((ref) {
  ref.watch(activeWorkspaceOwnerIdProvider);
  return PublishingRepository(ref.watch(apiDioProvider));
});
