import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/repositories/posts_repository.dart';
import 'package:postit/state/composer_state.dart';
import 'package:postit/state/open_composer.dart';
import 'package:postit/state/workspace.dart';

import '../helpers/fake_workspaces.dart';

LoadedPost _post(String id) => LoadedPost(
  PostDto.fromJson({
    'id': id,
    'kind': 'post',
    'text': 'saved',
    'tags': <String>[],
    'media': <Object?>[],
    'targets': <String>[],
    'overrides': <Object?>[],
    'disclose_ai_generated': false,
    'has_live_history': false,
    'status': 'draft',
    'version': 1,
    'created_at': '2026-12-01T10:00:00Z',
    'updated_at': '2026-12-01T10:00:00Z',
    'last_published': <Object?>[],
  }),
  const {},
);

ComposerState _dirty({String? postId}) => reduceComposer(
  postId == null ? emptyComposerState() : reduceComposer(emptyComposerState(), LoadPost(_post(postId), '"v1-a"')),
  const SetBase({'text': 'unsaved'}),
);

void main() {
  ProviderContainer container(List<WorkspaceDto> workspaces) {
    final c = ProviderContainer(
      retry: (retryCount, error) => null,
      overrides: [workspacesProvider.overrideWith((ref) async => workspaces)],
    );
    addTearDown(c.dispose);
    return c;
  }

  test('a dirty draft is kept on resetToOwn and given back once for the same workspace and post', () async {
    final c = container([ownWorkspace(), delegatedWorkspace('A')]);
    await c.read(workspacesProvider.future);
    c.read(activeWorkspaceOwnerIdProvider.notifier).switchTo('A');
    await c.read(workspacesProvider.future);
    await Future<void>.delayed(Duration.zero);
    expect(c.read(activeWorkspaceOwnerIdProvider), 'A');

    final open = c.read(openComposerProvider);
    open.attach('token', () => _dirty(postId: 'p1'));
    expect(open.isDirty, isTrue);
    expect(open.showsPost('p1'), isTrue);

    c.read(activeWorkspaceOwnerIdProvider.notifier).resetToOwn();
    expect(c.read(activeWorkspaceOwnerIdProvider), isNull);

    // Another workspace or another post neither shows it nor drops it.
    expect(open.take(ownerId: 'B', postId: 'p1'), isNull);
    expect(open.take(ownerId: 'A', postId: 'p2'), isNull);
    final kept = open.take(ownerId: 'A', postId: 'p1');
    expect(kept?.base.text, 'unsaved');
    expect(open.take(ownerId: 'A', postId: 'p1'), isNull);
  });

  test('a dirty draft is kept when its grant leaves the workspace list', () async {
    var workspaces = [ownWorkspace(), delegatedWorkspace('A')];
    final c = ProviderContainer(
      retry: (retryCount, error) => null,
      overrides: [workspacesProvider.overrideWith((ref) async => workspaces)],
    );
    addTearDown(c.dispose);
    await c.read(workspacesProvider.future);
    c.read(activeWorkspaceOwnerIdProvider.notifier).switchTo('A');
    await c.read(workspacesProvider.future);
    await Future<void>.delayed(Duration.zero);
    expect(c.read(activeWorkspaceOwnerIdProvider), 'A');

    final open = c.read(openComposerProvider);
    open.attach('token', () => _dirty());
    workspaces = [ownWorkspace()];
    c.invalidate(workspacesProvider);
    await c.read(workspacesProvider.future);
    await Future<void>.delayed(Duration.zero);

    expect(c.read(activeWorkspaceOwnerIdProvider), isNull);
    expect(c.read(workspaceNoticeProvider), isTrue);
    expect(open.take(ownerId: 'A', postId: null)?.base.text, 'unsaved');
  });

  test('a clean composer is not kept, and forget drops the open composer and kept draft', () {
    final c = container([ownWorkspace()]);
    final open = c.read(openComposerProvider);
    open.attach('token', emptyComposerState);
    open.keepFor(null);
    expect(open.take(ownerId: null, postId: null), isNull);

    open.attach('token2', () => _dirty(postId: 'p1'));
    open.keepFor(null);
    expect(open.isDirty, isTrue);
    open.forget();
    expect(open.isDirty, isFalse);
    expect(open.showsPost('p1'), isFalse);
    expect(open.take(ownerId: null, postId: 'p1'), isNull);
  });

  test('detach from a newer token leaves the newer composer attached', () {
    final open = OpenComposer();
    open.attach('old', () => _dirty());
    open.attach('new', emptyComposerState);
    open.detach('old');
    expect(open.isDirty, isFalse);
    open.attach('old', () => _dirty());
    open.detach('old');
    expect(open.isDirty, isFalse);
  });
}
