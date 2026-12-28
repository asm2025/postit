import 'dart:typed_data';

import 'package:cross_file/cross_file.dart';
import 'package:file_picker_platform_interface/file_picker_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

base class FakePlatformFile extends PlatformFile {
  FakePlatformFile({required this.name, required this.bytes, this.readError});

  @override
  final String name;
  final Uint8List bytes;
  final Object? readError;

  @override
  Uri get uri => Uri.file('/cache/$name');

  @override
  XFile get xFile => XFile.fromData(bytes, name: name);

  @override
  int? lengthSync() => bytes.length;

  @override
  Future<int?> length() async => bytes.length;

  @override
  Future<Uint8List> readAsBytes() async {
    if (readError case final error?) throw error;
    return bytes;
  }

  @override
  Stream<Uint8List> readAsByteStream() => Stream.value(bytes);
}

class FakeFilePickerPlatform extends FilePickerPlatform with MockPlatformInterfaceMixin {
  final events = <String>[];
  PlatformFile? next;
  Object? pickError;

  @override
  Future<void> clearTemporaryFiles() async {
    events.add('clear');
  }

  @override
  Future<PlatformFile?> pickFile({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    void Function(FilePickerStatus)? onFileLoading,
    int compressionQuality = 0,
    AndroidOptions androidOptions = const AndroidOptions(),
    DarwinOptions darwinOptions = const DarwinOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async {
    events.add('pick');
    if (pickError case final error?) throw error;
    return next;
  }
}
