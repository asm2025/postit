import 'dart:convert';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';

class PickedCsv {
  const PickedCsv({required this.name, required this.text});
  final String name;
  final String text;
}

/// The picked file's bytes are not UTF-8.
class CsvNotUtf8 implements Exception {
  const CsvNotUtf8();
}

/// The only code that touches `file_picker`. The file holds credentials, so its text is read into
/// memory and the plugin's temporary copy is wiped before picking and again in `finally`.
class CsvPicker {
  static Future<PickedCsv?> pick() async {
    try {
      await FilePicker.clearTemporaryFiles();
    } on Object {
      // Best effort: a failed cleanup does not block picking.
    }
    try {
      final file = await FilePicker.pickFile(type: FileType.custom, allowedExtensions: const ['csv']);
      if (file == null) return null;
      final Uint8List bytes = await file.readAsBytes();
      var text = utf8.decode(bytes);
      if (text.startsWith('\uFEFF')) text = text.substring(1);
      return PickedCsv(name: file.name, text: text);
    } on FormatException {
      throw const CsvNotUtf8();
    } finally {
      try {
        await FilePicker.clearTemporaryFiles();
      } on Object {
        // Best effort.
      }
    }
  }
}
