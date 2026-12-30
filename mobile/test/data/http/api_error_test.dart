import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:postit/data/auth/not_signed_in.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/http/api_error.dart';

void main() {
  final req = RequestOptions(path: '/api/v1/users');

  test('reads code and detail from problem+json', () {
    final e = ApiError.from(409, {'code': 'last_admin', 'detail': 'nope', 'status': 409});
    expect((e.status, e.code, e.detail), (409, 'last_admin', 'nope'));
  });

  test('a body without a code is unknown', () {
    expect(ApiError.from(500, 'oops').code, 'unknown');
  });

  test('a dio response error becomes its problem', () {
    final e = ApiError.fromDio(
      DioException(
        requestOptions: req,
        response: Response(requestOptions: req, statusCode: 403, data: {'code': 'forbidden'}),
      ),
    );
    expect((e.status, e.code), (403, 'forbidden'));
  });

  test('no response means a network error', () {
    final e = ApiError.fromDio(DioException(requestOptions: req, type: DioExceptionType.connectionError));
    expect((e.status, e.code), (0, 'network'));
  });

  test('a signed-out session is unauthenticated', () {
    final e = ApiError.fromDio(DioException(requestOptions: req, error: const NotSignedIn()));
    expect((e.status, e.code), (401, 'unauthenticated'));
  });

  test('an unreachable identity provider is a network error', () {
    final e = ApiError.fromDio(DioException(requestOptions: req, error: const AuthUnavailable()));
    expect((e.status, e.code), (0, 'network'));
  });
  test('reads field, violations, agent message, and Retry-After', () {
    final response = Response(
      requestOptions: req,
      statusCode: 422,
      headers: Headers.fromMap({
        'retry-after': ['60'],
      }),
      data: {
        'code': 'credentials_invalid',
        'status': 422,
        'field': 'token',
        'message': {'key': 'p.token_scope', 'en': 'This token lacks a permission.'},
        'violations': [
          {'code': 'option_required', 'path': 'options.host'},
          {
            'code': 'option_too_long',
            'path': 'options.token',
            'params': {'max': 5, 'actual': 9},
          },
        ],
      },
    );
    final e = ApiError.fromDio(DioException(requestOptions: req, response: response));
    expect(e.field, 'token');
    expect(e.agentMessage?.key, 'p.token_scope');
    expect(e.agentMessage?.en, 'This token lacks a permission.');
    expect(e.violations, hasLength(2));
    expect(e.violations[0].code, ViolationCode.optionRequired);
    expect(e.violations[0].path, 'options.host');
    expect(e.violations[1].params?.additionalProperties['max'], 5);
    expect(e.retryAfter, const Duration(seconds: 60));
  });

  test('the new fields are optional and default to empty', () {
    final e = ApiError.from(404, {'code': 'not_found', 'detail': 'gone'});
    expect(e.field, isNull);
    expect(e.violations, isEmpty);
    expect(e.agentMessage, isNull);
    expect(e.retryAfter, isNull);
    final viaDio = ApiError.fromDio(
      DioException(
        requestOptions: req,
        response: Response(requestOptions: req, statusCode: 404, data: {'code': 'not_found'}),
      ),
    );
    expect(viaDio.field, isNull);
    expect(viaDio.violations, isEmpty);
    expect(viaDio.agentMessage, isNull);
    expect(viaDio.retryAfter, isNull);
  });

  test('wrong-shaped new fields are dropped and never thrown on', () {
    final bad = ApiError.from(422, {
      'code': 'validation_failed',
      'field': 7,
      'message': {'key': 'missing-en'},
      'violations': [
        42,
        {'path': 'options.no_code'},
        {'code': 7},
        {
          'code': 'option_required',
          'path': 'options.ok',
          'params': {'name': 'Host'},
        },
      ],
    });
    expect(bad.field, isNull);
    expect(bad.agentMessage, isNull);
    expect(bad.violations, hasLength(1));
    expect(bad.violations.single.path, 'options.ok');

    for (final violations in [
      null,
      'oops',
      3,
      {'code': 'x'},
      [null],
      [
        {'code': 'x', 'params': 3},
      ],
    ]) {
      final e = ApiError.from(422, {'code': 'validation_failed', 'violations': violations});
      expect(e.violations, isEmpty, reason: '$violations');
    }
    expect(ApiError.from(422, {'code': 'x', 'message': 'oops'}).agentMessage, isNull);
    expect(
      ApiError.from(422, {
        'code': 'x',
        'message': {'key': 1, 'en': 'x'},
      }).agentMessage,
      isNull,
    );
  });

  test('Retry-After is read in seconds, and ignored when missing or not a number', () {
    ApiError withHeader(String? value) => ApiError.fromDio(
      DioException(
        requestOptions: req,
        response: Response(
          requestOptions: req,
          statusCode: 429,
          headers: Headers.fromMap({
            if (value != null) 'retry-after': [value],
          }),
          data: {'code': 'rate_limited'},
        ),
      ),
    );
    expect(withHeader(null).retryAfter, isNull);
    expect(withHeader('120').retryAfter, const Duration(seconds: 120));
    expect(withHeader('soon').retryAfter, isNull);
    expect(withHeader('1.5').retryAfter, isNull);
  });

  test('reads provider message, limit, and reason, dropping malformed values', () {
    final e = ApiError.from(502, {
      'code': 'ai_provider_failed',
      'detail': 'rate_limited',
      'provider_message': 'Slow down',
      'limit': 120,
      'reason': 'too_many',
    });
    expect(e.providerMessage, 'Slow down');
    expect(e.limit, 120);
    expect(e.reason, 'too_many');

    final bad = ApiError.from(422, {'code': 'limit', 'provider_message': 3, 'limit': 1.5, 'reason': false});
    expect(bad.providerMessage, isNull);
    expect(bad.limit, isNull);
    expect(bad.reason, isNull);
    expect(ApiError.from(422, {'code': 'x', 'limit': double.nan}).limit, isNull);
    expect(ApiError.from(422, {'code': 'x', 'limit': double.infinity}).limit, isNull);
  });

  test('provider message, limit, reason, and Retry-After survive fromDio', () {
    final response = Response(
      requestOptions: req,
      statusCode: 429,
      headers: Headers.fromMap({
        'retry-after': ['60'],
      }),
      data: {'code': 'rate_limited', 'provider_message': 'Wait a minute.', 'limit': 30, 'reason': 'per_user'},
    );
    final e = ApiError.fromDio(DioException(requestOptions: req, response: response));
    expect(e.retryAfter, const Duration(seconds: 60));
    expect(e.providerMessage, 'Wait a minute.');
    expect(e.limit, 30);
    expect(e.reason, 'per_user');
  });

  test('reads the check on smaller_copies_not_confirmed', () {
    final e = ApiError.from(409, {
      'code': 'smaller_copies_not_confirmed',
      'status': 409,
      'check': {
        'valid': false,
        'violations': [
          {'code': 'media_too_large', 'path': 'media.0'},
        ],
        'targets': [
          {
            'account_id': 'acc-1',
            'violations': [
              {'code': 'media_too_large', 'path': 'media.0'},
            ],
            'notices': [
              {
                'code': 'image_will_shrink',
                'media': [0],
                'max_bytes': 1000000,
              },
            ],
          },
        ],
      },
    });
    expect(e.code, 'smaller_copies_not_confirmed');
    expect(e.check, isNotNull);
    expect(e.check!.valid, isFalse);
    expect(e.check!.targets.single.accountId, 'acc-1');
    expect(e.check!.targets.single.notices!.single.code, NoticeCode.imageWillShrink);
  });

  test('malformed check is dropped and never thrown on', () {
    for (final check in <Object?>[
      null,
      'oops',
      3,
      <String, Object?>{},
      <String, Object?>{'valid': 'yes', 'violations': <Object?>[], 'targets': <Object?>[]},
      <String, Object?>{'valid': true, 'violations': 'nope', 'targets': <Object?>[]},
      <String, Object?>{
        'valid': true,
        'violations': <Object?>[],
        'targets': <Object?>['bad'],
      },
    ]) {
      final e = ApiError.from(409, {'code': 'smaller_copies_not_confirmed', 'check': check});
      expect(e.check, isNull, reason: '$check');
    }
    expect(ApiError.from(409, {'code': 'x'}).check, isNull);
  });
}
