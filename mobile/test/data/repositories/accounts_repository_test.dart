import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/http/api_error.dart';
import 'package:postit/data/repositories/accounts_repository.dart';

import '../../helpers/scripted_adapter.dart';

Map<String, Object?> _docJson() => {
  'subject': 'Spring sale',
  'preheader': 'Only today',
  'language': 'en-US',
  'blocks': [
    {'type': 'text', 'text': 'Our sale starts today.'},
  ],
};

EmailDocument _doc() => EmailDocument.fromJson(_docJson());

Object? _decode(Object? data) => data is String ? jsonDecode(data) : data;

void main() {
  test('previewEmail posts the document and options to the account preview route', () async {
    final adapter = ScriptedAdapter(
      (o) async => ScriptedAdapter.json(200, {
        'subject': 'Spring sale',
        'preheader': 'Only today',
        'html': '<p>Spring sale</p>',
        'text': 'Text of Spring sale',
        'violations': <Object?>[],
      }),
    );
    final dio = Dio(BaseOptions(baseUrl: 'https://api.test'))..httpClientAdapter = adapter;
    final repo = AccountsRepository(dio);
    final doc = _doc();

    final preview = await repo.previewEmail(
      'a3',
      email: doc,
      options: {
        'lists': ['l1'],
        'open_tracking': false,
      },
    );

    final req = adapter.requests.single;
    expect(req.method, 'POST');
    expect(req.uri.path, '/api/v1/accounts/a3/email-preview');
    expect(_decode(req.data), {
      'email': doc.toJson(),
      'options': {
        'lists': ['l1'],
        'open_tracking': false,
      },
    });
    expect(preview.subject, 'Spring sale');
    expect(preview.preheader, 'Only today');
    expect(preview.text, 'Text of Spring sale');
    expect(preview.violations, isEmpty);
  });

  test('previewEmail sends empty options when none are given', () async {
    final adapter = ScriptedAdapter(
      (o) async => ScriptedAdapter.json(200, {
        'subject': 'Spring sale',
        'html': '<p>Spring sale</p>',
        'text': 'Spring sale',
        'violations': <Object?>[],
      }),
    );
    final dio = Dio(BaseOptions(baseUrl: 'https://api.test'))..httpClientAdapter = adapter;
    final repo = AccountsRepository(dio);
    final doc = _doc();

    await repo.previewEmail('a3', email: doc);

    expect(_decode(adapter.requests.single.data), {'email': doc.toJson(), 'options': <String, Object?>{}});
  });

  test('testEmail posts the document with a 130 s receive timeout', () async {
    final adapter = ScriptedAdapter((o) async => ResponseBody.fromString('', 204));
    final dio = Dio(BaseOptions(baseUrl: 'https://api.test'))..httpClientAdapter = adapter;
    final repo = AccountsRepository(dio);
    final doc = _doc();

    await repo.testEmail('a3', email: doc);

    final req = adapter.requests.single;
    expect(req.method, 'POST');
    expect(req.uri.path, '/api/v1/accounts/a3/test-email');
    expect(_decode(req.data), {'email': doc.toJson()});
    expect(req.receiveTimeout, const Duration(seconds: 130));
    expect(testEmailTimeout, const Duration(seconds: 130));
  });

  test('testEmail surfaces the API error code', () async {
    final adapter = ScriptedAdapter(
      (o) async => ScriptedAdapter.json(409, {'code': 'email_address_missing', 'status': 409}),
    );
    final dio = Dio(BaseOptions(baseUrl: 'https://api.test'))..httpClientAdapter = adapter;
    final repo = AccountsRepository(dio);

    await expectLater(
      repo.testEmail('a3', email: _doc()),
      throwsA(isA<ApiError>().having((e) => e.code, 'code', 'email_address_missing')),
    );
  });
}
