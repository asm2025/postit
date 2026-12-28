import 'dart:convert';
import 'dart:typed_data';

import 'package:file_picker_platform_interface/file_picker_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:postit/data/files/csv_picker.dart';

import '../../helpers/fake_file_picker.dart';

void main() {
  late FakeFilePickerPlatform picker;
  late FilePickerPlatform previous;

  setUp(() {
    previous = FilePickerPlatform.instance;
    picker = FakeFilePickerPlatform();
    FilePickerPlatform.instance = picker;
  });

  tearDown(() {
    FilePickerPlatform.instance = previous;
  });

  test('reads a picked CSV into memory and clears temporary files before and after', () async {
    picker.next = FakePlatformFile(name: 'accounts.csv', bytes: Uint8List.fromList(utf8.encode('token\nabc')));
    final picked = await CsvPicker.pick();
    expect(picked?.name, 'accounts.csv');
    expect(picked?.text, 'token\nabc');
    expect(picker.events, ['clear', 'pick', 'clear']);
  });

  test('clears temporary files when the read fails', () async {
    picker.next = FakePlatformFile(name: 'accounts.csv', bytes: Uint8List(0), readError: StateError('read failed'));
    await expectLater(CsvPicker.pick(), throwsA(isA<StateError>()));
    expect(picker.events, ['clear', 'pick', 'clear']);
  });

  test('non-UTF-8 bytes throw CsvNotUtf8 and still clear temporary files', () async {
    picker.next = FakePlatformFile(name: 'accounts.csv', bytes: Uint8List.fromList([0xff, 0xfe, 0x00]));
    await expectLater(CsvPicker.pick(), throwsA(isA<CsvNotUtf8>()));
    expect(picker.events, ['clear', 'pick', 'clear']);
  });

  test('a canceled pick returns null and clears temporary files', () async {
    picker.next = null;
    final picked = await CsvPicker.pick();
    expect(picked, isNull);
    expect(picker.events, ['clear', 'pick', 'clear']);
  });
}
