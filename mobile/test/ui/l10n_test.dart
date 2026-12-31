import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:postit/data/http/api_error.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/locale.dart';
import 'package:postit/ui/errors/messages.dart';
import 'package:postit/ui/format.dart';

Map<String, Object?> _arb(String name) => jsonDecode(File('lib/l10n/$name').readAsStringSync()) as Map<String, Object?>;

Set<String> _keys(Map<String, Object?> arb) => arb.keys.where((k) => !k.startsWith('@')).toSet();

/// Every catalog shipped, `app_<language>.arb`, by language.
Map<String, Map<String, Object?>> _catalogs() => {
  for (final f in Directory('lib/l10n').listSync().whereType<File>())
    if (RegExp(r'app_(\w+)\.arb$').firstMatch(f.path) case final m?) m.group(1)!: _arb('app_${m.group(1)}.arb'),
};

Future<BuildContext> _pump(WidgetTester tester, String language) async {
  late BuildContext captured;
  await tester.pumpWidget(
    MaterialApp(
      locale: Locale(language),
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      home: Builder(
        builder: (context) {
          captured = context;
          return const SizedBox();
        },
      ),
    ),
  );
  return captured;
}

void main() {
  test('a catalog for each supported language, with identical keys', () {
    final catalogs = _catalogs();
    expect(catalogs.keys.toSet(), {for (final l in AppLocale.values) l.name});
    final en = _arb('app_en.arb');
    for (final arb in catalogs.values) {
      expect(_keys(arb), _keys(en));
      for (final key in _keys(arb)) {
        expect(arb[key], isA<String>().having((s) => s.trim(), 'trimmed', isNotEmpty), reason: key);
      }
    }
  });

  test('every ErrorCode has a translation', () {
    final spec = jsonDecode(File('../backend/openapi.json').readAsStringSync()) as Map<String, Object?>;
    final schemas = (spec['components'] as Map<String, Object?>)['schemas'] as Map<String, Object?>;
    final codes = ((schemas['ErrorCode'] as Map<String, Object?>)['enum'] as List<Object?>).cast<String>();
    expect(codes, isNotEmpty);
    for (final arb in _catalogs().values) {
      for (final code in codes) {
        expect(arb, contains('error_$code'));
      }
      expect(arb, contains('error_generic'));
    }
  });

  test('every ViolationCode has a translation', () {
    final spec = jsonDecode(File('../backend/openapi.json').readAsStringSync()) as Map<String, Object?>;
    final schemas = (spec['components'] as Map<String, Object?>)['schemas'] as Map<String, Object?>;
    final codes = ((schemas['ViolationCode'] as Map<String, Object?>)['enum'] as List<Object?>).cast<String>();
    expect(codes, isNotEmpty);
    for (final arb in _catalogs().values) {
      for (final code in codes) {
        expect(arb, contains('violation_$code'));
      }
    }
  });

  test('every JobStatus, DeliveryStateDto, and ParkReason has a translation', () {
    final spec = jsonDecode(File('../backend/openapi.json').readAsStringSync()) as Map<String, Object?>;
    final schemas = (spec['components'] as Map<String, Object?>)['schemas'] as Map<String, Object?>;
    for (final (schemaName, keyPrefix) in [
      ('JobStatus', 'job_status_'),
      ('DeliveryStateDto', 'delivery_state_'),
      ('ParkReason', 'park_reason_'),
    ]) {
      final values = ((schemas[schemaName] as Map<String, Object?>)['enum'] as List<Object?>).cast<String>();
      expect(values, isNotEmpty, reason: schemaName);
      for (final arb in _catalogs().values) {
        for (final value in values) {
          expect(
            arb['$keyPrefix$value'],
            isA<String>().having((s) => s.trim(), 'trimmed', isNotEmpty),
            reason: '$schemaName $value',
          );
        }
      }
    }
  });

  test('every AI failure reason, mode, and outcome has a translation', () {
    final spec = jsonDecode(File('../backend/openapi.json').readAsStringSync()) as Map<String, Object?>;
    final schemas = (spec['components'] as Map<String, Object?>)['schemas'] as Map<String, Object?>;
    for (final (schemaName, keyPrefix) in [
      ('AiFailureReasonDto', 'ai_failure_'),
      ('AiModeDto', 'ai_mode_'),
      ('AiGenerationOutcomeDto', 'ai_outcome_'),
    ]) {
      final values = ((schemas[schemaName] as Map<String, Object?>)['enum'] as List<Object?>).cast<String>();
      expect(values, isNotEmpty, reason: schemaName);
      for (final arb in _catalogs().values) {
        for (final value in values) {
          expect(
            arb['$keyPrefix$value'],
            isA<String>().having((s) => s.trim(), 'trimmed', isNotEmpty),
            reason: '$schemaName $value',
          );
        }
      }
    }
  });

  test('every ContactStatusDto and SuppressionReasonDto has a translation', () {
    final spec = jsonDecode(File('../backend/openapi.json').readAsStringSync()) as Map<String, Object?>;
    final schemas = (spec['components'] as Map<String, Object?>)['schemas'] as Map<String, Object?>;
    for (final (schemaName, keyPrefix) in [
      ('ContactStatusDto', 'contact_status_'),
      ('SuppressionReasonDto', 'suppression_reason_'),
    ]) {
      final values = ((schemas[schemaName] as Map<String, Object?>)['enum'] as List<Object?>).cast<String>();
      expect(values, isNotEmpty, reason: schemaName);
      for (final arb in _catalogs().values) {
        for (final value in values) {
          expect(
            arb['$keyPrefix$value'],
            isA<String>().having((s) => s.trim(), 'trimmed', isNotEmpty),
            reason: '$schemaName $value',
          );
        }
        expect(
          arb['${keyPrefix}unknown'],
          isA<String>().having((s) => s.trim(), 'trimmed', isNotEmpty),
          reason: '$schemaName unknown',
        );
      }
    }
  });

  test('every NoticeCode has a translation', () {
    final spec = jsonDecode(File('../backend/openapi.json').readAsStringSync()) as Map<String, Object?>;
    final schemas = (spec['components'] as Map<String, Object?>)['schemas'] as Map<String, Object?>;
    final codes = ((schemas['NoticeCode'] as Map<String, Object?>)['enum'] as List<Object?>).cast<String>();
    expect(codes, isNotEmpty);
    for (final arb in _catalogs().values) {
      for (final code in codes) {
        expect(arb['notice_$code'], isA<String>().having((s) => s.trim(), 'trimmed', isNotEmpty), reason: code);
      }
    }
  });

  testWidgets('English digits stay Western', (tester) async {
    final context = await _pump(tester, 'en');
    expect(formatNumber(context, 1234), '1,234');
  });

  testWidgets('dates use the pattern given', (tester) async {
    final context = await _pump(tester, 'en');
    final now = DateTime(2026, 10, 18, 12);
    expect(formatDate(context, DateTime(2026, 10, 18), pattern: 'yyyy-MM-dd'), '2026-10-18');
    expect(formatRelative(context, now, now: now), AppLocalizations.of(context).relative_just_now);
  });

  testWidgets('relative times in English', (tester) async {
    final context = await _pump(tester, 'en');
    final now = DateTime(2026, 10, 18, 12);
    expect(formatRelative(context, now.subtract(const Duration(minutes: 5)), now: now), '5 minutes ago');
    expect(formatRelative(context, now.subtract(const Duration(hours: 1)), now: now), '1 hour ago');
    expect(formatRelative(context, now.subtract(const Duration(days: 3)), now: now), '3 days ago');
    expect(formatRelative(context, now.add(const Duration(minutes: 10)), now: now), 'in 10 min');
  });

  testWidgets('formatDate shows wall time in the given zone', (tester) async {
    final context = await _pump(tester, 'en');
    final instant = DateTime.utc(2026, 12, 31, 16, 30);
    expect(formatDate(context, instant, pattern: 'yyyy-MM-dd', zone: 'Asia/Tokyo'), '2027-01-01');
    expect(formatDate(context, instant, pattern: 'yyyy-MM-dd', zone: 'UTC'), '2026-12-31');
  });

  testWidgets('known error code is translated', (tester) async {
    final context = await _pump(tester, 'en');
    expect(messageFor(context, const ApiError(409, 'last_admin')), AppLocalizations.of(context).error_last_admin);
  });

  testWidgets('unknown error code falls back', (tester) async {
    final context = await _pump(tester, 'en');
    final l = AppLocalizations.of(context);
    final message = messageFor(context, const ApiError(418, 'teapot', 'Short and stout.'));
    expect(message, l.error_generic);
    expect(message, isNot(contains('Short')));
  });

  testWidgets('every known error code maps to its own message, not the generic one', (tester) async {
    final spec = jsonDecode(File('../backend/openapi.json').readAsStringSync()) as Map<String, Object?>;
    final schemas = (spec['components'] as Map<String, Object?>)['schemas'] as Map<String, Object?>;
    final codes = ((schemas['ErrorCode'] as Map<String, Object?>)['enum'] as List<Object?>).cast<String>();
    for (final language in [for (final l in AppLocale.values) l.name]) {
      final context = await _pump(tester, language);
      final generic = AppLocalizations.of(context).error_generic;
      for (final code in codes) {
        expect(messageFor(context, ApiError(400, code, 'English detail')), isNot(generic), reason: '$language $code');
      }
      expect(messageFor(context, const ApiError(400, 'teapot', 'English detail')), generic);
    }
  });
  test('every DomainFindingCode has DNS title and guidance entries', () {
    final spec = jsonDecode(File('../backend/openapi.json').readAsStringSync()) as Map<String, Object?>;
    final schemas = (spec['components'] as Map<String, Object?>)['schemas'] as Map<String, Object?>;
    final codes = ((schemas['DomainFindingCode'] as Map<String, Object?>)['enum'] as List<Object?>).cast<String>();
    expect(codes, isNotEmpty);
    final keys = [...codes, 'dkim_unknown_no_selector', 'dkim_unknown_failed'];
    final rendered = [...codes.where((c) => c != 'dkim_unknown'), 'dkim_unknown_no_selector', 'dkim_unknown_failed'];
    for (final arb in _catalogs().values) {
      final generic = arb['error_generic'];
      final unknown = arb['dns_status_unknown'];
      final titles = <String>{};
      final guidances = <String>{};
      for (final key in keys) {
        final title = arb['dns_finding_${key}_title'];
        final guidance = arb['dns_finding_${key}_guidance'];
        for (final (suffix, entry) in [('title', title), ('guidance', guidance)]) {
          expect(entry, isA<String>(), reason: 'dns_finding_${key}_$suffix');
          expect((entry as String).trim(), isNotEmpty, reason: 'dns_finding_${key}_$suffix');
          expect(entry, isNot(generic), reason: 'dns_finding_${key}_$suffix');
          expect(entry, isNot(unknown), reason: 'dns_finding_${key}_$suffix');
        }
        if (rendered.contains(key)) {
          expect(titles.add(title as String), isTrue, reason: '$key title must be distinct');
          expect(guidances.add(guidance as String), isTrue, reason: '$key guidance must be distinct');
        }
      }
    }
  });
}
