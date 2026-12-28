import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/repositories/platforms_repository.dart';
import 'package:postit/state/providers.dart';

final platformsRepositoryProvider = Provider<PlatformsRepository>(
  (ref) => PlatformsRepository(ref.watch(apiDioProvider)),
);

/// Workspace-independent: the platforms every workspace shares. Kept once loaded; a failed load is
/// dropped with its last listener, so the next screen that needs the list asks again.
final platformsProvider = FutureProvider.autoDispose<List<AgentDescriptor>>((ref) async {
  final platforms = await ref.watch(platformsRepositoryProvider).list();
  ref.keepAlive();
  return platforms;
});

/// The repository caches the icons, so a disposed provider costs no second request.
final platformIconProvider = FutureProvider.autoDispose.family<Uint8List?, String>(
  (ref, id) => ref.watch(platformsRepositoryProvider).icon(id),
);
