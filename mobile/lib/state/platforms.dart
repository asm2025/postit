import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/repositories/platforms_repository.dart';
import 'package:postit/state/providers.dart';

final platformsRepositoryProvider = Provider<PlatformsRepository>(
  (ref) => PlatformsRepository(ref.watch(apiDioProvider)),
);

/// Workspace-independent: the platforms every workspace shares.
final platformsProvider = FutureProvider<List<AgentDescriptor>>((ref) => ref.watch(platformsRepositoryProvider).list());

final platformIconProvider = FutureProvider.family<Uint8List?, String>(
  (ref, id) => ref.watch(platformsRepositoryProvider).icon(id),
);
