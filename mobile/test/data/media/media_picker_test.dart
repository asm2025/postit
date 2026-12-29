import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:postit/data/media/media_picker.dart';
import 'package:postit/state/providers.dart';

class _FakeImagePickerPlatform extends ImagePickerPlatform with MockPlatformInterfaceMixin {
  ImagePickerOptions? imageOptions;
  ImageSource? imageSource;
  MultiImagePickerOptions? multiOptions;
  ImageSource? videoSource;
  LostDataResponse lost = LostDataResponse.empty();
  XFile? nextImage;
  List<XFile> nextMulti = const [];
  XFile? nextVideo;

  @override
  Future<XFile?> getImageFromSource({
    required ImageSource source,
    ImagePickerOptions options = const ImagePickerOptions(),
  }) async {
    imageSource = source;
    imageOptions = options;
    return nextImage;
  }

  @override
  Future<List<XFile>> getMultiImageWithOptions({
    MultiImagePickerOptions options = const MultiImagePickerOptions(),
  }) async {
    multiOptions = options;
    return nextMulti;
  }

  @override
  Future<XFile?> getVideo({
    required ImageSource source,
    CameraDevice preferredCameraDevice = CameraDevice.rear,
    Duration? maxDuration,
  }) async {
    videoSource = source;
    return nextVideo;
  }

  @override
  Future<LostDataResponse> getLostData() async => lost;
}

void main() {
  late _FakeImagePickerPlatform platform;
  late Directory temp;

  setUp(() async {
    platform = _FakeImagePickerPlatform();
    ImagePickerPlatform.instance = platform;
    temp = await Directory.systemTemp.createTemp('postit-picker-');
  });

  tearDown(() async {
    if (await temp.exists()) await temp.delete(recursive: true);
  });

  XFile photo(String name, [List<int> bytes = const [1, 2, 3]]) {
    final file = File('${temp.path}/$name')..writeAsBytesSync(bytes);
    return XFile(file.path);
  }

  test('iOS photo picks request JPEG at quality 95 with no full metadata', () async {
    final x = photo('photo.heic');
    platform.nextImage = x;
    final picker = DeviceMediaPicker(MobilePlatform.ios);

    final picked = await picker.pickFromCameraPhoto();

    expect(platform.imageSource, ImageSource.camera);
    expect(platform.imageOptions!.imageQuality, 95);
    expect(platform.imageOptions!.requestFullMetadata, isFalse);
    expect(picked.single.name, 'photo.heic');
    expect(picked.single.size, 3);
    expect(picked.single.ownedTempCopy, isTrue);
  });

  test('iOS gallery picks also request JPEG at quality 95', () async {
    platform.nextMulti = [photo('a.jpg'), photo('b.jpg')];
    final picker = DeviceMediaPicker(MobilePlatform.ios);

    final picked = await picker.pickFromGallery();

    expect(platform.multiOptions!.imageOptions.imageQuality, 95);
    expect(platform.multiOptions!.imageOptions.requestFullMetadata, isFalse);
    expect(picked.map((p) => p.name), ['a.jpg', 'b.jpg']);
  });

  test('iOS single gallery pick requests one image at quality 95', () async {
    platform.nextImage = photo('a.heic');
    final picker = DeviceMediaPicker(MobilePlatform.ios);

    final picked = await picker.pickFromGallery(allowMultiple: false);

    expect(platform.imageSource, ImageSource.gallery);
    expect(platform.imageOptions!.imageQuality, 95);
    expect(picked.map((p) => p.name), ['a.heic']);
  });

  test('Android photo picks send no imageQuality so GIFs stay animated', () async {
    platform.nextImage = photo('anim.gif');
    final picker = DeviceMediaPicker(MobilePlatform.android);

    await picker.pickFromCameraPhoto();

    expect(platform.imageOptions!.imageQuality, isNull);
    expect(platform.imageOptions!.requestFullMetadata, isFalse);

    platform.nextMulti = [photo('anim.gif')];
    await picker.pickFromGallery();
    expect(platform.multiOptions!.imageOptions.imageQuality, isNull);
  });

  test('a canceled pick returns an empty list', () async {
    final picker = DeviceMediaPicker(MobilePlatform.ios);
    expect(await picker.pickFromCameraPhoto(), isEmpty);
    expect(await picker.pickFromGallery(), isEmpty);
    expect(await picker.pickFromCameraVideo(), isEmpty);
  });

  test('camera video uses the camera source', () async {
    platform.nextVideo = photo('clip.mp4');
    final picker = DeviceMediaPicker(MobilePlatform.android);

    final picked = await picker.pickFromCameraVideo();

    expect(platform.videoSource, ImageSource.camera);
    expect(picked.single.name, 'clip.mp4');
  });

  test('retrieveLost returns the lost files on Android', () async {
    final a = photo('lost-a.jpg', [1, 2]);
    final b = photo('lost-b.jpg', [3, 4, 5]);
    platform.lost = LostDataResponse(files: [a, b]);
    final picker = DeviceMediaPicker(MobilePlatform.android);

    final picked = await picker.retrieveLost();

    expect(picked.map((p) => p.name), ['lost-a.jpg', 'lost-b.jpg']);
    expect(picked.map((p) => p.size), [2, 3]);
  });

  test('retrieveLost is empty on iOS', () async {
    platform.lost = LostDataResponse(files: [photo('lost.jpg')]);
    final picker = DeviceMediaPicker(MobilePlatform.ios);

    expect(await picker.retrieveLost(), isEmpty);
  });
}
