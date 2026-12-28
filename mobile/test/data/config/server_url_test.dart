import 'package:flutter_test/flutter_test.dart';
import 'package:postit/data/config/server_url.dart';

void main() {
  test('accepts an https URL and trims a trailing slash', () {
    expect(validateServerUrl('https://postit.example.com/').toString(), 'https://postit.example.com');
    expect(
      validateServerUrl('https://postit.example.com:8443/base/').toString(),
      'https://postit.example.com:8443/base',
    );
    expect(validateServerUrl('  https://postit.example.com  ').toString(), 'https://postit.example.com');
  });

  test('rejects anything that is not a plain https address', () {
    for (final raw in [
      'http://postit.example.com',
      'https://user:pass@postit.example.com',
      'https://user@postit.example.com',
      'https://postit.example.com?x=1',
      'https://postit.example.com/#frag',
      'https://',
      'https:///path',
      '',
      'not a url',
    ]) {
      expect(() => validateServerUrl(raw), throwsA(isA<FormatException>()), reason: raw);
    }
  });
}
