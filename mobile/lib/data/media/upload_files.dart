import 'dart:io';
import 'dart:math';

import 'package:path_provider/path_provider.dart';
import 'package:postit/data/media/media_picker.dart';

/// A picked file that now lives in the app's own `uploads/` folder.
class OwnedUploadFile {
  const OwnedUploadFile({required this.storedFile, required this.fileName, required this.size});
  final String storedFile;
  final String fileName;
  final int size;
}

/// Owns the copies of picked files waiting to upload. A picker hands out cache copies that
/// the OS may evict and `file_picker` may wipe, so [adopt] moves each one into
/// `<application support>/uploads/<uuid>/<name>` before it is queued.
class UploadFiles {
  UploadFiles({Future<Directory> Function()? root, Future<File> Function(File source, String destination)? renameFile})
    : _root = root ?? getApplicationSupportDirectory,
      _rename = renameFile ?? ((source, destination) => source.rename(destination));

  final Future<Directory> Function() _root;
  final Future<File> Function(File source, String destination) _rename;

  Future<Directory> _uploadsDir() async {
    final dir = Directory('${(await _root()).path}/uploads');
    return dir;
  }

  Future<OwnedUploadFile> adopt(PickedMediaFile file) async {
    final id = _uuidV4();
    final safeName = _safeName(file.name);
    final folder = Directory('${(await _uploadsDir()).path}/$id');
    await folder.create(recursive: true);
    final targetPath = '${folder.path}/$safeName';
    final source = File(file.path);
    var moved = false;
    if (file.ownedTempCopy) {
      try {
        await _rename(source, targetPath);
        moved = true;
      } on Object {
        moved = false;
      }
    }
    if (!moved) {
      final sink = File(targetPath).openWrite();
      try {
        await source.openRead().pipe(sink);
      } catch (_) {
        await sink.close().catchError((_) {});
        rethrow;
      }
      if (file.ownedTempCopy) {
        try {
          await source.delete();
        } on Object {
          // The copy is in place; a missing or locked source does not matter.
        }
      }
    }
    final size = await File(targetPath).length();
    return OwnedUploadFile(storedFile: '$id/$safeName', fileName: safeName, size: size);
  }

  Future<File> resolve(String storedFile) async => File('${(await _uploadsDir()).path}/$storedFile');

  Future<void> delete(String storedFile) async {
    final file = File('${(await _uploadsDir()).path}/$storedFile');
    try {
      if (await file.exists()) await file.delete();
    } on Object {
      // A missing file is already deleted.
    }
    try {
      final folder = file.parent;
      if (await folder.exists() && await folder.list().isEmpty) await folder.delete();
    } on Object {
      // Best effort: an empty folder is harmless.
    }
  }

  /// Removes every upload folder not named in [keep]'s stored file paths.
  Future<void> sweep(Set<String> keep) async {
    final dir = await _uploadsDir();
    if (!await dir.exists()) return;
    final keepFolders = {
      for (final stored in keep)
        if (stored.isNotEmpty) stored.split('/').first,
    };
    await for (final entry in dir.list()) {
      final name = entry.uri.pathSegments.where((s) => s.isNotEmpty).last;
      if (keepFolders.contains(name)) continue;
      try {
        await entry.delete(recursive: true);
      } on Object {
        // Best effort.
      }
    }
  }

  Future<void> clearAll() async {
    final dir = await _uploadsDir();
    try {
      if (await dir.exists()) await dir.delete(recursive: true);
    } on Object {
      // Best effort.
    }
  }
}

String _safeName(String name) {
  final base = name.split(RegExp(r'[/\\]')).last.trim();
  if (base.isEmpty || base == '.' || base == '..') return 'file';
  return base.length > 200 ? base.substring(base.length - 200) : base;
}

String _uuidV4() {
  final random = Random.secure();
  final bytes = List<int>.generate(16, (_) => random.nextInt(256));
  bytes[6] = (bytes[6] & 0x0f) | 0x40;
  bytes[8] = (bytes[8] & 0x3f) | 0x80;
  String hex(int start, int end) => bytes.sublist(start, end).map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  return '${hex(0, 4)}-${hex(4, 6)}-${hex(6, 8)}-${hex(8, 10)}-${hex(10, 16)}';
}
