import 'package:dio/dio.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:postit/data/auth/not_signed_in.dart';
import 'package:postit/data/http/api_error.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/ui/errors/messages.dart';
import 'package:postit/ui/errors/violations.dart';

Future<BuildContext> _context(WidgetTester tester) async {
  late BuildContext captured;
  await tester.pumpWidget(
    MaterialApp(
      locale: const Locale('en'),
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
  testWidgets('known codes have messages', (tester) async {
    final context = await _context(tester);
    expect(messageFor(context, const ApiError(409, 'last_admin')), 'That would remove the last active admin.');
    expect(messageFor(context, const ApiError(409, 'not_retryable')), "This delivery can't be sent again.");
    expect(
      messageFor(context, const ApiError(409, 'rotation_in_progress')),
      'A vault key rotation is already running.',
    );
    expect(messageFor(context, const ApiError(0, 'network')), contains("Can't reach postit"));
    expect(
      messageFor(context, const ApiError(404, 'push_disabled')),
      "Push notifications aren't available on this server.",
    );
    expect(
      messageFor(context, const ApiError(422, 'push_endpoint_invalid')),
      contains("couldn't be registered for notifications"),
    );
    expect(
      messageFor(context, const ApiError(413, 'csv_too_large')),
      'That file is too large. Split it into smaller files.',
    );
    expect(messageFor(context, const ApiError(409, 'contact_limit_exceeded')), contains('contacts limit'));
    expect(
      messageFor(context, const ApiError(409, 'email_address_missing')),
      'Your profile has no verified email address to send the test to.',
    );
    expect(
      messageFor(context, const ApiError(409, 'live_publish_disabled')),
      'Live publishing is switched off on this server. Ask an admin to turn it on.',
    );
    expect(
      messageFor(context, const ApiError(409, 'test_send_refused', 'smtp_5_1_1')),
      "The mail server didn't take the test email for your address. It refused it or couldn't take it right now.",
    );
    expect(messageFor(context, const ApiError(409, 'capability_unsupported')), "This platform doesn't support that.");
  });

  testWidgets('an unknown code gets the generic message, never the server detail', (tester) async {
    final context = await _context(tester);
    expect(messageFor(context, const ApiError(418, 'teapot', 'Short and stout.')), 'Something went wrong. Try again.');
  });

  testWidgets('an unreachable identity provider reads as a network problem', (tester) async {
    final context = await _context(tester);
    expect(messageFor(context, const AuthUnavailable()), contains("Can't reach postit"));
  });

  testWidgets('anything else gets the generic message', (tester) async {
    final context = await _context(tester);
    expect(messageFor(context, StateError('x')), 'Something went wrong. Try again.');
  });
  testWidgets('fieldErrors maps options violations and credential field errors', (tester) async {
    final context = await _context(tester);
    final validation = ApiError.from(422, {
      'code': 'validation_failed',
      'violations': [
        {
          'code': 'option_required',
          'path': 'options.host',
          'params': {'name': 'Host'},
        },
        {
          'code': 'option_too_long',
          'path': 'options.token',
          'params': {'name': 'Token'},
        },
        {'code': 'option_required', 'path': 'text'},
      ],
    });
    final errors = fieldErrors(context, validation);
    expect(errors.keys.toSet(), {'host', 'token'});
    expect(errors['host'], violationMessage(context, validation.violations[0]));
    expect(errors['token'], violationMessage(context, validation.violations[1]));

    final credentials = ApiError.fromDio(
      DioException(
        requestOptions: RequestOptions(path: '/x'),
        response: Response(
          requestOptions: RequestOptions(path: '/x'),
          statusCode: 422,
          data: {
            'code': 'credentials_invalid',
            'field': 'token',
            'message': {'key': 'p.token_scope', 'en': 'This token lacks a permission.'},
          },
        ),
      ),
    );
    expect(fieldErrors(context, credentials), {'token': 'This token lacks a permission.'});

    final plain = ApiError.from(422, {'code': 'credentials_invalid', 'field': 'token'});
    expect(fieldErrors(context, plain), {'token': 'This value was not accepted'});
    expect(fieldErrors(context, const ApiError(422, 'credentials_invalid')), isEmpty);
    expect(fieldErrors(context, const ApiError(500, 'internal')), isEmpty);
  });
}
