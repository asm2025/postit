import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/http/all_pages.dart';
import 'package:postit/data/repositories/campaigns_repository.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/workspace.dart';

final campaignsRepositoryProvider = Provider<CampaignsRepository>((ref) {
  ref.watch(activeWorkspaceOwnerIdProvider);
  return CampaignsRepository(ref.watch(apiDioProvider));
});

class CampaignsState {
  const CampaignsState({required this.items, required this.includeArchived});
  final List<CampaignDto> items;
  final bool includeArchived;
}

class CampaignsNotifier extends AsyncNotifier<CampaignsState> {
  bool _includeArchived = false;

  @override
  Future<CampaignsState> build() async {
    ref.watch(activeWorkspaceOwnerIdProvider);
    final repo = ref.watch(campaignsRepositoryProvider);
    final all = await allPages((page, pageSize) async {
      final next = await repo.list(includeArchived: _includeArchived, page: page, pageSize: pageSize);
      return (data: next.data, total: next.total);
    });
    return CampaignsState(items: all, includeArchived: _includeArchived);
  }

  Future<void> setIncludeArchived(bool value) async {
    _includeArchived = value;
    ref.invalidateSelf();
    await future;
  }

  Future<void> refresh() async {
    ref.invalidateSelf();
    await future;
  }
}

final campaignsProvider = AsyncNotifierProvider.autoDispose<CampaignsNotifier, CampaignsState>(CampaignsNotifier.new);

/// Every active campaign, across all pages, for selectors.
final allActiveCampaignsProvider = FutureProvider.autoDispose<List<CampaignDto>>((ref) async {
  ref.watch(activeWorkspaceOwnerIdProvider);
  final repo = ref.watch(campaignsRepositoryProvider);
  return allPages((page, pageSize) async {
    final next = await repo.list(includeArchived: false, page: page, pageSize: pageSize);
    return (data: next.data, total: next.total);
  });
});

/// One campaign, archived included, for showing an archived selection in a selector.
final campaignByIdProvider = FutureProvider.autoDispose.family<CampaignDto?, String>((ref, id) async {
  ref.watch(activeWorkspaceOwnerIdProvider);
  final repo = ref.watch(campaignsRepositoryProvider);
  final all = await allPages((page, pageSize) async {
    final next = await repo.list(includeArchived: true, page: page, pageSize: pageSize);
    return (data: next.data, total: next.total);
  });
  for (final campaign in all) {
    if (campaign.id == id) return campaign;
  }
  return null;
});
