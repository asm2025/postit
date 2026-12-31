import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/state/accounts.dart';
import 'package:postit/state/ai.dart';
import 'package:postit/state/brand_profile.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/user_preferences.dart';
import 'package:postit/state/workspace.dart';

/// One step of first-run setup, in order.
enum SetupStepId { language, brand, account, ai }

class SetupChecklistItem {
  const SetupChecklistItem({required this.id, required this.done, required this.route});

  final SetupStepId id;
  final bool done;
  final String route;
}

/// The first-run items, in order. The zone is null until one is chosen, so the language item is
/// done once setup is finished or a zone is saved (UTC included). The AI item exists only when
/// the server has AI ([providersCount] is null otherwise).
List<SetupChecklistItem> deriveChecklistItems({
  required PreferencesDto prefs,
  required BrandProfileDto brand,
  required int accountsCount,
  required int? providersCount,
}) => [
  SetupChecklistItem(
    id: SetupStepId.language,
    done: prefs.setupCompletedAt != null || prefs.timezone != null,
    route: '/profile/preferences',
  ),
  SetupChecklistItem(id: SetupStepId.brand, done: brand.id != null, route: '/profile/brand'),
  SetupChecklistItem(id: SetupStepId.account, done: accountsCount > 0, route: '/profile/accounts/connect'),
  if (providersCount != null)
    SetupChecklistItem(id: SetupStepId.ai, done: providersCount > 0, route: '/profile/ai/new'),
];

/// The pages a first-run user is in the middle of something on, or that are the setup itself:
/// the wizard and the connect and add-provider flows. A return path never outlives them.
bool isSetupFlowPath(String path) =>
    path == '/setup' ||
    path == '/profile/ai/new' ||
    path == '/profile/accounts/connect' ||
    path.startsWith('/profile/accounts/connect/');

/// Remembers that the connect and add-provider flows go back to `/setup`. It holds no other
/// path, so nothing a stored value says can send the user anywhere else. A plain mutable
/// object, not a notifier, so the router's listener may clear it at any time.
class SetupReturnPath {
  String? _path;

  void setForSetup() => _path = '/setup';

  /// Reads and clears the stored path.
  String? take() {
    final path = _path;
    _path = null;
    return path;
  }

  void clear() => _path = null;
}

/// What `/setup` receives when an AI provider was just added from it: its one connection test, or
/// null when the test itself could not run.
class AddedAiProvider {
  const AddedAiProvider(this.test);

  final AiTestResultDto? test;

  bool get works => test?.ok ?? false;
}

/// Rebuilt when the session, server, or workspace changes, so an old return path never carries
/// over to another one.
final setupReturnPathProvider = Provider<SetupReturnPath>((ref) {
  ref.watch(activeServerUrlProvider);
  ref.watch(sessionStateProvider.select((s) => s.status));
  ref.watch(activeWorkspaceOwnerIdProvider);
  return SetupReturnPath();
});

/// Whether the first-run redirect already fired in this app run.
class SetupSessionHandled extends Notifier<bool> {
  @override
  bool build() {
    ref.watch(activeServerUrlProvider);
    ref.watch(sessionStateProvider.select((s) => s.status));
    return false;
  }

  void markHandled() => state = true;
}

final setupSessionHandledProvider = NotifierProvider<SetupSessionHandled, bool>(SetupSessionHandled.new);

class SetupData {
  const SetupData({required this.prefs, required this.brand, required this.items});

  final PreferencesDto prefs;
  final BrandProfileDto brand;
  final List<SetupChecklistItem> items;
}

/// What the wizard and the checklist show. An error of preferences, the brand profile, or the
/// accounts is the error even while presets still load, so a slow presets request cannot hide
/// it behind a spinner. Loading is decided by the value's type, not `hasValue`: a refresh after
/// `invalidate` stays an `AsyncData`, while an `AsyncLoading` can still hold the value of the
/// workspace before this one. No AI on the server (or a failed presets request) leaves out the
/// AI item; a catalog also waits on the AI providers.
final setupDataProvider = Provider.autoDispose<AsyncValue<SetupData>>((ref) {
  final prefs = ref.watch(userPreferencesProvider);
  final brand = ref.watch(brandProfileProvider);
  final accounts = ref.watch(accountsProvider);
  final presets = ref.watch(aiPresetsProvider);

  if (prefs is AsyncError<PreferencesDto>) return AsyncError<SetupData>(prefs.error, prefs.stackTrace);
  if (brand is AsyncError<BrandProfileDto>) return AsyncError<SetupData>(brand.error, brand.stackTrace);
  if (accounts is AsyncError<AccountsState>) return AsyncError<SetupData>(accounts.error, accounts.stackTrace);

  if (prefs is AsyncLoading || brand is AsyncLoading || accounts is AsyncLoading || presets is AsyncLoading) {
    return const AsyncLoading<SetupData>();
  }
  if (prefs is! AsyncData<PreferencesDto> ||
      brand is! AsyncData<BrandProfileDto> ||
      accounts is! AsyncData<AccountsState>) {
    return const AsyncLoading<SetupData>();
  }

  int? providersCount;
  if (presets case AsyncData(:final value) when value != null) {
    final providers = ref.watch(aiProvidersProvider);
    if (providers is AsyncError<List<AiProviderDto>>) {
      return AsyncError<SetupData>(providers.error, providers.stackTrace);
    }
    if (providers is! AsyncData<List<AiProviderDto>>) return const AsyncLoading<SetupData>();
    providersCount = providers.value.length;
  }

  final accountsCount = accounts.value.items.where((account) => account.status != AccountStatusDto.disconnected).length;
  return AsyncData(
    SetupData(
      prefs: prefs.value,
      brand: brand.value,
      items: deriveChecklistItems(
        prefs: prefs.value,
        brand: brand.value,
        accountsCount: accountsCount,
        providersCount: providersCount,
      ),
    ),
  );
});

/// Loads again the setup sources that failed. [setupDataProvider] only derives from them, so
/// invalidating it would send nothing.
void retrySetupData(WidgetRef ref) {
  final prefs = ref.read(userPreferencesProvider);
  final brand = ref.read(brandProfileProvider);
  final accounts = ref.read(accountsProvider);
  final presets = ref.read(aiPresetsProvider);
  final prefsFailed = prefs.hasError;
  final brandFailed = brand.hasError;
  final accountsFailed = accounts.hasError;
  final presetsFailed = presets.hasError;
  final providersFailed = ref.read(aiProvidersProvider.exists) && ref.read(aiProvidersProvider).hasError;
  if (prefsFailed) ref.invalidate(userPreferencesProvider);
  if (brandFailed) ref.invalidate(brandProfileProvider);
  if (accountsFailed) ref.invalidate(accountsProvider);
  if (presetsFailed) ref.invalidate(aiPresetsProvider);
  if (providersFailed) ref.invalidate(aiProvidersProvider);
}
