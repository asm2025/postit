import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/repositories/brand_profile_repository.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/workspace.dart';

final brandProfileRepositoryProvider = Provider<BrandProfileRepository>((ref) {
  ref.watch(activeWorkspaceOwnerIdProvider);
  return BrandProfileRepository(ref.watch(apiDioProvider));
});

final brandProfileProvider = FutureProvider.autoDispose<BrandProfileDto>((ref) {
  ref.watch(activeWorkspaceOwnerIdProvider);
  return ref.watch(brandProfileRepositoryProvider).get();
});
