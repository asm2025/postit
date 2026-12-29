import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/http/dio_factory.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/media.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/workspace.dart';

import 'package:postit/ui/screens/media_library_screen.dart';
import 'package:postit/ui/screens/shell_screen.dart';
import 'package:postit/ui/theme/app_theme.dart';

import '../../helpers/fake_media.dart';
import '../../helpers/fake_users.dart';
import '../../helpers/fake_workspaces.dart';
import '../../helpers/harness.dart';
import '../../helpers/scripted_adapter.dart';

class _ThumbServer {
  _ThumbServer({this.bytes});

  final List<int>? Function(String id, String? owner)? bytes;
  final requests = <RequestOptions>[];

  late final ScriptedAdapter adapter = ScriptedAdapter((o) async {
    requests.add(o);
    if (o.method == 'GET' && o.uri.path.endsWith('/thumbnail')) {
      final id = o.uri.path.split('/')[4];
      final owner = o.extra['postit.actAs'] as String?;
      final data = bytes?.call(id, owner);
      if (data != null) {
        return ResponseBody.fromBytes(
          data,
          200,
          headers: {
            Headers.contentTypeHeader: ['image/jpeg'],
          },
        );
      }
    }
    return ScriptedAdapter.json(404, {'code': 'not_found', 'status': 404});
  });

  late final Dio dio = createDio(Uri.parse('https://api.test'))..httpClientAdapter = adapter;
}

void main() {
  Future<({ProviderContainer container, _ThumbServer thumbs})> pumpMedia(
    WidgetTester tester, {
    FakeMediaRepository? repo,
    Map<String?, FakeMediaRepository>? byOwner,
    List<WorkspaceDto> workspaces = const [],
    String? activeOwner,
    Size size = const Size(400, 1600),
    _ThumbServer? thumbs,
  }) async {
    final manager = await signedInManager();
    final server = thumbs ?? _ThumbServer();
    await pumpApp(
      tester,
      size: size,
      workspaces: [ownWorkspace(), ...workspaces],
      overrides: [
        sessionManagerProvider.overrideWith((ref) async => manager),
        meProvider.overrideWith((ref) async => fakeMe(StatusDto.active)),
        apiDioProvider.overrideWithValue(server.dio),
        if (byOwner != null)
          mediaRepositoryProvider.overrideWith((ref) {
            final owner = ref.watch(activeWorkspaceOwnerIdProvider);
            return byOwner[owner] ?? byOwner[null]!;
          })
        else
          mediaRepositoryProvider.overrideWithValue(repo!),
      ],
    );
    final container = ProviderScope.containerOf(tester.element(find.byType(ShellScreen)));
    if (activeOwner != null) {
      container.read(activeWorkspaceOwnerIdProvider.notifier).switchTo(activeOwner);
      await tester.pumpAndSettle();
    }
    GoRouter.of(tester.element(find.byType(ShellScreen))).go('/profile/media');
    await tester.pumpAndSettle();
    return (container: container, thumbs: server);
  }

  testWidgets('shows the cleaning notice and formatted storage usage', (tester) async {
    final repo = FakeMediaRepository(usage: const MediaUsageDto(quotaBytes: 10000000, usedBytes: 1500000));
    await pumpMedia(tester, repo: repo);

    expect(find.text('postit removes location, camera, and other hidden data from files you upload.'), findsOneWidget);
    expect(find.text('1.5 MB of 10 MB'), findsOneWidget);
    expect(find.text('No media yet.'), findsOneWidget);
  });

  testWidgets('storage usage says Unlimited when quota is zero', (tester) async {
    final repo = FakeMediaRepository(usage: const MediaUsageDto(quotaBytes: 0, usedBytes: 1500));
    await pumpMedia(tester, repo: repo);

    expect(find.textContaining('1.5 KB'), findsOneWidget);
    expect(find.textContaining('Unlimited'), findsOneWidget);
  });

  testWidgets('owner sees Upload and Delete, and the detail sheet lists facts', (tester) async {
    final media = fakeMedia(
      'm1',
      kind: MediaKindDto.video,
      bytes: 2500000,
      width: 800,
      height: 600,
      durationMs: 90000,
      filename: 'clip.mp4',
      createdAt: DateTime.utc(2026, 12, 20),
    );
    final repo = FakeMediaRepository(items: [media]);
    await pumpMedia(tester, repo: repo);

    expect(find.byKey(const ValueKey('media-upload')), findsOneWidget);
    expect(find.text('clip.mp4'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('media-tile-m1')));
    await tester.pumpAndSettle();

    expect(find.text('File details'), findsOneWidget);
    expect(find.text('Video'), findsOneWidget);
    expect(find.text('2.5 MB'), findsOneWidget);
    expect(find.text('800 × 600'), findsOneWidget);
    expect(find.text('01:30'), findsNWidgets(2));
    expect(find.text('clip.mp4'), findsNWidgets(2));
    expect(find.text('Dec 20, 2026'), findsOneWidget);
    expect(find.text('Delete'), findsOneWidget);
  });

  testWidgets('edit and publish delegates see Upload and Delete, view sees neither', (tester) async {
    for (final (level, canEdit) in [('edit', true), ('publish', true), ('view', false)]) {
      final media = fakeMedia('m1', filename: 'a.jpg');
      final repo = FakeMediaRepository(items: [media]);
      await pumpMedia(
        tester,
        repo: repo,
        workspaces: [delegatedWorkspace('ownerX', name: 'Owner', level: level)],
        activeOwner: 'ownerX',
      );

      expect(find.byKey(const ValueKey('media-upload')), canEdit ? findsOneWidget : findsNothing, reason: level);
      await tester.tap(find.byKey(const ValueKey('media-tile-m1')));
      await tester.pumpAndSettle();
      expect(find.text('File details'), findsOneWidget);
      expect(find.text('Delete'), canEdit ? findsOneWidget : findsNothing, reason: level);
      Navigator.of(tester.element(find.text('File details'))).pop();
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });

  testWidgets('Delete confirms and a 409 media_in_use shows the message and keeps the item', (tester) async {
    final repo = FakeMediaRepository(items: [fakeMedia('m1', filename: 'a.jpg')]);
    repo.inUse.add('m1');
    await pumpMedia(tester, repo: repo);

    await tester.tap(find.byKey(const ValueKey('media-tile-m1')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(find.text('Delete this file?'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('dialog-confirm')));
    await tester.pumpAndSettle();

    expect(repo.calls, contains('delete m1'));
    expect(find.text('This file is used by a post. Remove it from the post first.'), findsOneWidget);
    expect(repo.items.map((m) => m.id), ['m1']);
  });

  testWidgets('an uploading asset with no queue item can be deleted for edit', (tester) async {
    final repo = FakeMediaRepository(
      items: [fakeMedia('u1', status: MediaStatusDto.uploading, filename: 'up.jpg')],
    );
    await pumpMedia(tester, repo: repo);

    expect(find.text('Uploading'), findsOneWidget);
    expect(find.byKey(const ValueKey('media-delete-orphan-u1')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('media-delete-orphan-u1')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('dialog-confirm')));
    await tester.pumpAndSettle();

    expect(repo.calls, contains('delete u1'));
    expect(repo.items, isEmpty);
    expect(find.byKey(const ValueKey('media-tile-u1')), findsNothing);
  });

  testWidgets('view delegates do not get the orphan Delete action', (tester) async {
    final repo = FakeMediaRepository(
      items: [fakeMedia('u1', status: MediaStatusDto.uploading, filename: 'up.jpg')],
    );
    await pumpMedia(
      tester,
      repo: repo,
      workspaces: [delegatedWorkspace('ownerX', name: 'Owner', level: 'view')],
      activeOwner: 'ownerX',
    );

    expect(find.byKey(const ValueKey('media-delete-orphan-u1')), findsNothing);
  });

  testWidgets('workspace switch reloads media and thumbnails for the new owner', (tester) async {
    final repoA = FakeMediaRepository(items: [fakeMedia('m1', hasThumbnail: true, filename: 'a.jpg')]);
    final repoB = FakeMediaRepository(items: [fakeMedia('m1', hasThumbnail: true, filename: 'b.jpg')]);
    final thumbs = _ThumbServer(bytes: (id, owner) => owner == null ? [1, 2, 3] : [4, 5, 6]);
    final (:container, thumbs: server) = await pumpMedia(
      tester,
      byOwner: {null: repoA, 'ownerA': repoB},
      workspaces: [delegatedWorkspace('ownerA', name: 'Owner', level: 'edit')],
      thumbs: thumbs,
    );

    expect(find.text('a.jpg'), findsOneWidget);
    expect((tester.widget<Image>(find.byType(Image)).image as MemoryImage).bytes, Uint8List.fromList([1, 2, 3]));
    final firstOwner = server.requests.last.extra['postit.actAs'];
    expect(firstOwner, isNull);

    container.read(activeWorkspaceOwnerIdProvider.notifier).switchTo('ownerA');
    await tester.pumpAndSettle();

    expect(find.text('b.jpg'), findsOneWidget);
    expect(find.text('a.jpg'), findsNothing);
    final image = tester.widget<Image>(find.byType(Image));
    expect((image.image as MemoryImage).bytes, Uint8List.fromList([4, 5, 6]));
    expect(server.requests.last.uri.path, '/api/v1/media/m1/thumbnail');
    expect(server.requests.last.extra['postit.actAs'], 'ownerA');
  });

  testWidgets('the grid uses two columns on phones and four on wide screens', (tester) async {
    for (final (size, columns) in [(const Size(400, 900), 2), (const Size(900, 900), 4)]) {
      await pumpMedia(
        tester,
        repo: FakeMediaRepository(items: [fakeMedia('m1', filename: 'a.jpg')]),
        size: size,
      );
      final grid = tester.widget<SliverGrid>(find.byType(SliverGrid));
      final delegate = grid.gridDelegate as SliverGridDelegateWithFixedCrossAxisCount;
      expect(delegate.crossAxisCount, columns, reason: '$size');
    }
  });

  testWidgets('the media library renders in RTL', (tester) async {
    tester.view.physicalSize = const Size(400, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          mediaRepositoryProvider.overrideWithValue(FakeMediaRepository()),
          workspacesProvider.overrideWith((ref) async => [ownWorkspace()]),
        ],
        child: MaterialApp(
          locale: const Locale('en'),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          theme: buildTheme(Brightness.light),
          home: const Directionality(textDirection: TextDirection.rtl, child: MediaLibraryScreen()),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Media library'), findsOneWidget);
    expect(find.byKey(const ValueKey('media-upload')), findsOneWidget);
    expect(find.text('postit removes location, camera, and other hidden data from files you upload.'), findsOneWidget);
  });
}
