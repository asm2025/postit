import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:postit/ui/widgets/logo.dart';

void main() {
  test('wordmark ink matches the color baked into postit-f.svg', () {
    final svg = File('assets/logo/postit-f.svg').readAsStringSync().toLowerCase();
    final hex = '#${(wordmarkInk.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}';
    expect(svg, contains(hex));
  });
}
