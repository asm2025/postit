import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:postit/state/media.dart';
import 'package:postit/state/media_uploads.dart';
import 'package:postit/state/workspace.dart';

import '../helpers/fake_media.dart';
import '../helpers/fake_workspaces.dart';

class _EmitQueue extends UploadQueueNotifier {
  @override
  List<UploadItem> build() => const [];
  void emit(List<UploadItem> items) => state = items;
}

UploadItem _item(UploadItemState state) => UploadItem(
  id: 'i1',
  storedFile: 'f1',
  fileName: 'a.jpg',
  ownerId: null,
  serverUrl: 'https://api.test',
  userId: 'u1',
  sessionId: 'm1',
  state: state,
  sentBytes: state == UploadItemState.done ? 4 : 0,
  totalBytes: 4,
  error: null,
  media: null,
  idempotencyKey: 'k1',
);

void main() {
  test('finishedUpload fires only on the transition to done for an existing item', () {
    final uploading = [_item(UploadItemState.uploading)];
    final done = [_item(UploadItemState.done)];
    expect(finishedUpload(const [], done), isTrue);
    expect(finishedUpload(uploading, done), isTrue);
    expect(finishedUpload(done, done), isFalse);
    expect(finishedUpload(uploading, uploading), isFalse);
  });

  test('a finished upload refreshes the media list and storage usage', () async {
    final repo = FakeMediaRepository();
    final container = ProviderContainer(
      overrides: [
        mediaRepositoryProvider.overrideWithValue(repo),
        uploadQueueProvider.overrideWith(_EmitQueue.new),
        workspacesProvider.overrideWith((ref) async => [ownWorkspace()]),
      ],
    );
    addTearDown(container.dispose);
    final listSub = container.listen(mediaListProvider, (_, _) {});
    final usageSub = container.listen(mediaUsageProvider, (_, _) {});
    addTearDown(listSub.close);
    addTearDown(usageSub.close);
    await container.read(mediaListProvider.future);
    await container.read(mediaUsageProvider.future);
    expect(repo.calls.where((c) => c.startsWith('list')).length, 1);
    expect(repo.calls.where((c) => c == 'usage').length, 1);

    final queue = container.read(uploadQueueProvider.notifier) as _EmitQueue;
    queue.emit([_item(UploadItemState.uploading)]);
    await Future<void>.delayed(Duration.zero);
    queue.emit([_item(UploadItemState.done)]);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    await container.read(mediaListProvider.future);
    await container.read(mediaUsageProvider.future);
    expect(repo.calls.where((c) => c.startsWith('list')).length, 2);
    expect(repo.calls.where((c) => c == 'usage').length, 2);
  });
}
