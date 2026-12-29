import 'package:file_picker/file_picker.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import 'package:postit/state/providers.dart';

/// A file a picker handed back. [ownedTempCopy] is true when the path is a cache copy the
/// app may delete once it has been adopted.
class PickedMediaFile {
  const PickedMediaFile({required this.path, required this.name, required this.size, required this.ownedTempCopy});
  final String path;
  final String name;
  final int size;
  final bool ownedTempCopy;
}

/// The app's only seam onto camera, gallery, file picking, and Android lost data.
abstract class MediaPicker {
  Future<List<PickedMediaFile>> pickFromCameraPhoto();
  Future<List<PickedMediaFile>> pickFromCameraVideo();
  Future<List<PickedMediaFile>> pickFromGallery({bool allowMultiple = true});
  Future<List<PickedMediaFile>> pickFiles();

  /// Android can destroy the app while the camera or gallery is open; the next start asks
  /// for the lost result. Always empty on iOS.
  Future<List<PickedMediaFile>> retrieveLost();
}

/// The real picker. On iOS photo picks ask for JPEG at quality 95 with no full metadata so a
/// HEIC photo is transcoded instead of refused with 415; Android sends what was picked so an
/// animated GIF is not flattened to one frame.
class DeviceMediaPicker implements MediaPicker {
  DeviceMediaPicker(this.platform, {ImagePicker? imagePicker}) : _picker = imagePicker ?? ImagePicker();

  final MobilePlatform platform;
  final ImagePicker _picker;

  int? get _photoQuality => platform == MobilePlatform.ios ? 95 : null;

  Future<List<PickedMediaFile>> _fromXFiles(List<XFile> files) async {
    final picked = <PickedMediaFile>[];
    for (final file in files) {
      final name = file.path.split(RegExp(r'[/\\]')).where((s) => s.isNotEmpty).lastOrNull ?? 'file';
      picked.add(PickedMediaFile(path: file.path, name: name, size: await file.length(), ownedTempCopy: true));
    }
    return picked;
  }

  @override
  Future<List<PickedMediaFile>> pickFromCameraPhoto() async {
    final file = await _picker.pickImage(
      source: ImageSource.camera,
      imageQuality: _photoQuality,
      requestFullMetadata: false,
    );
    return file == null ? const [] : _fromXFiles([file]);
  }

  @override
  Future<List<PickedMediaFile>> pickFromCameraVideo() async {
    final file = await _picker.pickVideo(source: ImageSource.camera);
    return file == null ? const [] : _fromXFiles([file]);
  }

  @override
  Future<List<PickedMediaFile>> pickFromGallery({bool allowMultiple = true}) async {
    if (!allowMultiple) {
      final file = await _picker.pickImage(
        source: ImageSource.gallery,
        imageQuality: _photoQuality,
        requestFullMetadata: false,
      );
      return file == null ? const [] : _fromXFiles([file]);
    }
    final files = await _picker.pickMultiImage(imageQuality: _photoQuality, requestFullMetadata: false);
    return _fromXFiles(files);
  }

  @override
  Future<List<PickedMediaFile>> pickFiles() async {
    final files = await FilePicker.pickFiles(type: FileType.media);
    final picked = <PickedMediaFile>[];
    for (final file in files) {
      final path = file.path ?? file.xFile.path;
      if (path.isEmpty) continue;
      final size = file.lengthSync() ?? await file.length() ?? await file.xFile.length();
      picked.add(PickedMediaFile(path: path, name: file.name, size: size, ownedTempCopy: true));
    }
    return picked;
  }

  @override
  Future<List<PickedMediaFile>> retrieveLost() async {
    if (platform != MobilePlatform.android) return const [];
    final response = await _picker.retrieveLostData();
    if (response.isEmpty || response.exception != null) return const [];
    final files = response.files ?? (response.file == null ? const <XFile>[] : [response.file!]);
    return _fromXFiles(files);
  }
}

final mediaPickerProvider = Provider<MediaPicker>((ref) => DeviceMediaPicker(ref.watch(platformProvider)));
