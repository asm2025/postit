import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/auth/session_manager.dart';
import 'package:postit/data/repositories/preferences_repository.dart';
import 'package:postit/state/pending_connection.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/workspace.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/fake_users.dart';
import '../helpers/fakes.dart';

PendingConnectionHolder _entry({
  String connectId = 'cid',
  String? pendingId = 'pid',
  String platform = 'p1',
  DateTime? expiresAt,
  String userId = 'u1',
}) => PendingConnectionHolder(
  connectId: connectId,
  pendingId: pendingId,
  platform: platform,
  discovered: [
    DiscoveredAccountDto.fromJson({'remote_id': 'r1', 'display_name': 'One'}),
  ],
  expiresAt: expiresAt ?? DateTime.utc(2026, 12, 1, 12, 10),
  userId: userId,
);

void main() {
  late SessionManager manager;
  late DateTime now;
  late MeDto me;
  late PreferencesRepository prefs;

  Future<ProviderContainer> container() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await PreferencesRepository.open();
    final c = ProviderContainer(
      retry: (retryCount, error) => null,
      overrides: [
        workspacesProvider.overrideWith((ref) async => const []),
        meProvider.overrideWith((ref) async => me),
        sessionManagerProvider.overrideWith((ref) async => manager),
        clockProvider.overrideWithValue(() => now),
        preferencesProvider.overrideWithValue(prefs),
      ],
    );
    addTearDown(c.dispose);
    await c.read(meProvider.future);
    await c.read(workspacesProvider.future);
    return c;
  }

  setUp(() async {
    now = DateTime.utc(2026, 12, 1, 12);
    me = fakeMe(StatusDto.active);
    manager = SessionManager(client: FakeAuthClient(), store: MemoryStore(), revoke: (_) async {});
    await manager.signIn();
  });

  test('saves an entry, and clears it when it expires', () async {
    final c = await container();
    final notifier = c.read(pendingConnectionProvider.notifier);
    notifier.save(_entry());
    expect(notifier.current()?.connectId, 'cid');
    expect(c.read(pendingConnectionProvider)?.connectId, 'cid');

    now = DateTime.utc(2026, 12, 1, 12, 11);
    expect(notifier.current(), isNull);
    expect(c.read(pendingConnectionProvider), isNull);
  });

  test('an already expired entry is not saved', () async {
    final c = await container();
    final notifier = c.read(pendingConnectionProvider.notifier);
    notifier.save(_entry(expiresAt: DateTime.utc(2026, 11, 30)));
    expect(c.read(pendingConnectionProvider), isNull);
  });

  test('a mismatched user cannot be saved, and a user change clears the entry', () async {
    final c = await container();
    final notifier = c.read(pendingConnectionProvider.notifier);
    notifier.save(_entry(userId: 'u2'));
    expect(c.read(pendingConnectionProvider), isNull);

    notifier.save(_entry());
    expect(c.read(pendingConnectionProvider), isNotNull);
    me = MeDto.fromJson({...fakeMe(StatusDto.active).toJson(), 'id': 'u2'});
    c.invalidate(meProvider);
    await c.read(meProvider.future);
    await Future<void>.delayed(Duration.zero);
    expect(c.read(pendingConnectionProvider), isNull);
  });

  test('a workspace switch clears the entry', () async {
    final c = await container();
    c.read(pendingConnectionProvider.notifier).save(_entry());
    expect(c.read(pendingConnectionProvider), isNotNull);
    c.read(activeWorkspaceOwnerIdProvider.notifier).switchTo('ownerA');
    await Future<void>.delayed(Duration.zero);
    expect(c.read(pendingConnectionProvider), isNull);
  });

  test('signing out clears the entry', () async {
    final c = await container();
    c.read(pendingConnectionProvider.notifier).save(_entry());
    expect(c.read(pendingConnectionProvider), isNotNull);
    await manager.signOut();
    await Future<void>.delayed(Duration.zero);
    expect(c.read(pendingConnectionProvider), isNull);
  });

  test('nothing is written to device preferences', () async {
    final c = await container();
    final notifier = c.read(pendingConnectionProvider.notifier);
    notifier.save(_entry());
    notifier.clear();
    expect((await SharedPreferences.getInstance()).getKeys(), isEmpty);
  });
}
