import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:postit/data/media/media_picker.dart';
import 'package:postit/data/media/upload_files.dart';

void main() {
  late Directory temp;
  late Directory cache;
  late UploadFiles files;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('postit-upload-files-');
    cache = Directory('${temp.path}/cache')..createSync(recursive: true);
    files = UploadFiles(root: () async => Directory('${temp.path}/support'));
  });

  tearDown(() async {
    if (await temp.exists()) await temp.delete(recursive: true);
  });

  PickedMediaFile source(String name, List<int> bytes, {bool ownedTempCopy = true}) {
    final file = File('${cache.path}/$name')..writeAsBytesSync(bytes);
    return PickedMediaFile(path: file.path, name: name, size: bytes.length, ownedTempCopy: ownedTempCopy);
  }

  test('adopt moves the picker copy into uploads/<uuid>/<name>', () async {
    final picked = source('photo.jpg', [1, 2, 3]);

    final owned = await files.adopt(picked);

    expect(owned.fileName, 'photo.jpg');
    expect(owned.size, 3);
    expect(owned.storedFile, endsWith('/photo.jpg'));
    expect(owned.storedFile, isNot(contains('..')));
    expect(await File(picked.path).exists(), isFalse);
    expect(await (await files.resolve(owned.storedFile)).readAsBytes(), [1, 2, 3]);
  });

  test('adopt falls back to a streamed copy when rename fails', () async {
    final copied = UploadFiles(
      root: () async => Directory('${temp.path}/support'),
      renameFile: (source, destination) async => throw FileSystemException('cross-device', source.path),
    );
    final picked = source('clip.mp4', List<int>.generate(20000, (i) => i % 251));

    final owned = await copied.adopt(picked);

    expect(await File(picked.path).exists(), isFalse);
    expect(await (await copied.resolve(owned.storedFile)).length(), 20000);
  });

  test('adopt deletes the source only when it is an owned temp copy', () async {
    final copied = UploadFiles(
      root: () async => Directory('${temp.path}/support'),
      renameFile: (source, destination) async => throw const FileSystemException('cross-device'),
    );
    final keep = source('original.jpg', [9, 8, 7], ownedTempCopy: false);
    await copied.adopt(keep);
    expect(await File(keep.path).exists(), isTrue);

    final drop = source('cache.jpg', [6, 5], ownedTempCopy: true);
    await copied.adopt(drop);
    expect(await File(drop.path).exists(), isFalse);
  });

  test('a file survives its source folder being wiped', () async {
    final owned = await files.adopt(source('photo.jpg', [1, 2, 3]));
    cache.deleteSync(recursive: true);

    expect(await (await files.resolve(owned.storedFile)).readAsBytes(), [1, 2, 3]);
  });

  test('sweep keeps referenced files and removes unreferenced folders', () async {
    final kept = await files.adopt(source('keep.jpg', [1]));
    final dropped = await files.adopt(source('drop.jpg', [2]));

    await files.sweep({kept.storedFile});

    expect(await (await files.resolve(kept.storedFile)).exists(), isTrue);
    expect(await (await files.resolve(dropped.storedFile)).exists(), isFalse);
    expect(Directory('${temp.path}/support/uploads/${dropped.storedFile.split('/').first}').existsSync(), isFalse);
  });

  test('delete ignores a missing file, and clearAll removes everything', () async {
    final one = await files.adopt(source('one.jpg', [1]));
    final two = await files.adopt(source('two.jpg', [2]));

    await files.delete(one.storedFile);
    await files.delete(one.storedFile);
    expect(await (await files.resolve(one.storedFile)).exists(), isFalse);
    expect(await (await files.resolve(two.storedFile)).exists(), isTrue);

    await files.clearAll();
    expect(await (await files.resolve(two.storedFile)).exists(), isFalse);
  });
}
