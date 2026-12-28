import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

const _platformIds = [
  'email',
  'telegram',
  'slack',
  'discord',
  'bluesky',
  'mastodon',
  'x',
  'youtube',
  'linkedin',
  'facebook',
  'instagram',
  'threads',
  'tiktok',
];
const _ambiguous = ['email', 'x'];
final _distinctive = [
  for (final id in _platformIds)
    if (!_ambiguous.contains(id)) id,
];
const _aiPresetKeys = [
  'gemini',
  'openai',
  'anthropic',
  'openrouter',
  'routellm',
  'minimax',
  'moonshot',
  'nvidia',
  'deepseek',
  'zai',
  'ollama',
  'llamacpp',
  'vllm',
  'lmstudio',
];

String _quoted(List<String> ids) => "['\"`](?:${ids.join('|')})['\"`]";

final _rules = <(RegExp, String)>[
  (RegExp(_quoted(_distinctive)), 'a platform ID as a string literal'),
  (RegExp(_quoted(_aiPresetKeys)), 'an AI preset key as a string literal'),
  (RegExp('[!=]==?\\s*${_quoted(_ambiguous)}|${_quoted(_ambiguous)}\\s*[!=]==?'), 'a comparison with a platform ID'),
  (RegExp('\\bcase\\s+${_quoted(_ambiguous)}\\s*:'), 'a case label naming a platform'),
  (RegExp('\\bplatform(?:_id)?\\s*:\\s*${_quoted(_ambiguous)}'), 'a platform key holding a platform ID'),
];

List<String> _offenses(String text) => [
  for (final (re, why) in _rules)
    if (re.hasMatch(text)) why,
];

List<File> _sourceFiles(Directory dir) => [
  for (final entity in dir.listSync(recursive: true))
    if (entity is File && entity.path.endsWith('.dart') && !_excluded(entity.path)) entity,
];

bool _excluded(String path) {
  final p = path.replaceAll('\\', '/');
  return p.startsWith('lib/api/') || p.startsWith('lib/l10n/gen/');
}

void main() {
  test('no file under lib names a platform or AI preset', () {
    final found = [
      for (final file in _sourceFiles(Directory('lib')))
        for (final why in _offenses(file.readAsStringSync())) '${file.path}: $why',
    ];
    expect(found, isEmpty);
  });

  group('the rules', () {
    test('catch an AI preset key in any quotes', () {
      expect(_offenses("const key = 'openai'"), isNotEmpty);
      expect(_offenses('if (p.preset == "anthropic") {}'), isNotEmpty);
      expect(_offenses('final key = `gemini`;'), isNotEmpty);
    });

    test('let protocol names and prose through', () {
      expect(_offenses("const protocol = 'openai-compatible'"), isEmpty);
      expect(_offenses("const text = 'Needs an openai account'"), isEmpty);
    });

    test('catch a distinctive ID in any quotes', () {
      expect(_offenses("const id = 'telegram'"), isNotEmpty);
      expect(_offenses('const id = "mastodon"'), isNotEmpty);
      expect(_offenses('final id = `tiktok`;'), isNotEmpty);
      expect(_offenses("if (p.platform == 'slack') {}"), isNotEmpty);
    });

    test('catch email and x only where they name a platform', () {
      expect(_offenses("if (a.platform == 'x') {}"), isNotEmpty);
      expect(_offenses('if ("email" != id) {}'), isNotEmpty);
      expect(_offenses("switch (id) { case 'email': break; }"), isNotEmpty);
      expect(_offenses("const a = {platform: 'x'};"), isNotEmpty);
      expect(_offenses('const a = {platform_id: "email"};'), isNotEmpty);
    });

    test('let ordinary uses of email and x through', () {
      expect(_offenses("TextField(keyboardType: TextInputType.emailAddress, autofillHints: ['email'])"), isEmpty);
      expect(_offenses("const axis = {dataKey: 'x'};"), isEmpty);
      expect(_offenses("t('delegations:grant.email')"), isEmpty);
      expect(_offenses("const label = 'Their email';"), isEmpty);
    });

    test('do not match inside a longer word', () {
      expect(_offenses("const a = 'telegrams';"), isEmpty);
      expect(_offenses("const a = 'xylophone';"), isEmpty);
    });
  });
}
