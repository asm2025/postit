import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/http/api_error.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/ui/ai/ai_failures.dart';
import 'package:postit/ui/ai/ai_languages.dart';
import 'package:postit/ui/widgets/auto_text.dart';
import 'package:postit/ui/widgets/status_badge.dart';

Future<BuildContext> _pumpContext(WidgetTester tester) async {
  late BuildContext captured;
  await tester.pumpWidget(
    MaterialApp(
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

Widget _app(Widget child, {TextDirection direction = TextDirection.ltr}) => MaterialApp(
  supportedLocales: AppLocalizations.supportedLocales,
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  home: Directionality(
    textDirection: direction,
    child: Scaffold(body: Center(child: child)),
  ),
);

ApiError _providerFailed(String reason, {String? providerMessage}) =>
    ApiError.from(502, {'code': 'ai_provider_failed', 'detail': reason, 'provider_message': ?providerMessage});

void main() {
  testWidgets('every failure reason has its own sentence', (tester) async {
    final context = await _pumpContext(tester);
    final expected = {
      AiFailureReasonDtoValue.keyRejected:
          'The provider refused the key. Check that it is copied whole and still active.',
      AiFailureReasonDtoValue.modelNotFound:
          'The provider does not know this model. Pick another model, or check its name.',
      AiFailureReasonDtoValue.rateLimited: 'The provider is limiting requests. Wait a little and try again.',
      AiFailureReasonDtoValue.noCredit:
          "The provider's account has no credit left. Add credit with the provider, or choose another provider.",
      AiFailureReasonDtoValue.badRequest:
          'The provider could not accept this request. Try another model, or shorten the prompt.',
      AiFailureReasonDtoValue.unavailable: 'The provider is not available right now. Try again in a few minutes.',
      AiFailureReasonDtoValue.timeout: 'The provider took too long to answer. Try again, or choose a faster model.',
      AiFailureReasonDtoValue.addressRefused:
          'postit may not reach this address. Local servers need the deployment to allow private addresses.',
      AiFailureReasonDtoValue.invalidResponse:
          'The provider sent an answer postit could not read. Check the address and the protocol.',
      AiFailureReasonDtoValue.invalidOutput:
          "The model's answer could not be turned into a post. Try again, or choose another model.",
    };
    expect(expected.keys.toSet(), AiFailureReasonDtoValue.values.toSet());
    for (final entry in expected.entries) {
      final text = failureText(context, AiFailureReasonDtoKnown(entry.key));
      expect(text, entry.value, reason: entry.key.value);
      expect(text, isNot(contains('ai_failure_')));
    }
    expect(failureText(context, const AiFailureReasonDtoUnknown('future')), isNotEmpty);
  });

  testWidgets('rate_limited names the wait when given, and not otherwise', (tester) async {
    final context = await _pumpContext(tester);
    expect(failureText(context, AiFailureReasonDto.rateLimited, retryAfterSeconds: 30), contains('30 seconds'));
    expect(failureText(context, AiFailureReasonDto.rateLimited, retryAfterSeconds: 1), contains('1 second.'));
    expect(failureText(context, AiFailureReasonDto.rateLimited), isNot(matches(RegExp(r'\d'))));
  });

  test('problemReason reads the detail and ignores anything else', () {
    expect(problemReason(_providerFailed('key_rejected')), AiFailureReasonDto.keyRejected);
    expect(problemReason(_providerFailed('rate_limited')), AiFailureReasonDto.rateLimited);
    expect(problemReason(_providerFailed('something_new')), isNull);
    expect(problemReason(const ApiError(502, 'ai_provider_failed')), isNull);
    expect(problemReason(const ApiError(409, 'ai_provider_required', 'key_rejected')), isNull);
    expect(problemReason(Exception('x')), isNull);
  });

  test('providerMessageOf keeps the message only on ai_provider_failed', () {
    expect(providerMessageOf(_providerFailed('bad_request', providerMessage: 'Credit is low.')), 'Credit is low.');
    expect(providerMessageOf(_providerFailed('unavailable')), isNull);
    final other = ApiError.from(429, {'code': 'rate_limited', 'provider_message': 'not ours'});
    expect(providerMessageOf(other), isNull);
    expect(providerMessageOf(Exception('x')), isNull);
  });

  test('waitSecondsOf reads our or the provider rate limit wait', () {
    expect(waitSecondsOf(const ApiError(429, 'rate_limited', null, null, [], null, Duration(seconds: 9))), 9);
    expect(
      waitSecondsOf(const ApiError(502, 'ai_provider_failed', 'rate_limited', null, [], null, Duration(seconds: 7))),
      7,
    );
    expect(waitSecondsOf(const ApiError(429, 'rate_limited')), isNull);
    expect(
      waitSecondsOf(const ApiError(502, 'ai_provider_failed', 'timeout', null, [], null, Duration(seconds: 3))),
      isNull,
    );
  });

  testWidgets('aiErrorText uses the reason, wait, timeout, and generic fallbacks', (tester) async {
    final context = await _pumpContext(tester);
    expect(aiErrorText(context, _providerFailed('timeout')), contains('took too long'));
    expect(
      aiErrorText(
        context,
        const ApiError(502, 'ai_provider_failed', 'rate_limited', null, [], null, Duration(seconds: 9)),
      ),
      contains('9 seconds'),
    );
    expect(
      aiErrorText(context, const ApiError(429, 'rate_limited', null, null, [], null, Duration(seconds: 45))),
      contains('45 seconds'),
    );
    expect(
      aiErrorText(context, const ApiError(429, 'rate_limited')),
      'Too many requests. Wait a moment and try again.',
    );
    expect(
      aiErrorText(context, const ApiError(408, 'request_timeout')),
      'The provider took too long. Try again, or choose a faster model.',
    );
    expect(aiErrorText(context, const ApiError(500, 'internal')), isNotEmpty);
    expect(aiErrorText(context, Exception('x')), isNotEmpty);
  });

  testWidgets('presetName reads the catalog and falls back to Custom provider', (tester) async {
    final context = await _pumpContext(tester);
    final preset = AiPresetDto.fromJson({
      'available': true,
      'base_url': 'https://ai.test',
      'guide_url': 'https://ai.test/keys',
      'key': 'acme',
      'local': false,
      'name': 'Acme AI',
      'protocol': 'openai-compatible',
      'subscription_note': false,
    });
    expect(presetName(context, 'acme', [preset]), 'Acme AI');
    expect(presetName(context, 'custom', [preset]), 'Custom provider');
    expect(presetName(context, 'acme', null), 'Custom provider');
  });

  testWidgets('mode and outcome labels handle known and unknown values', (tester) async {
    final context = await _pumpContext(tester);
    expect(aiModeLabel(context, AiModeDto.post), 'Post');
    expect(aiModeLabel(context, AiModeDto.reply), 'Reply');
    expect(aiModeLabel(context, AiModeDto.rewrite), 'Rewrite');
    expect(aiModeLabel(context, const AiModeDtoUnknown('future')), isNotEmpty);

    expect(aiOutcomeLabel(context, AiGenerationOutcomeDto.ok), 'Written');
    expect(aiOutcomeLabel(context, AiGenerationOutcomeDto.invalidOutput), 'Unusable output');
    expect(aiOutcomeLabel(context, AiGenerationOutcomeDto.failed), 'Failed');
    expect(aiOutcomeLabel(context, const AiGenerationOutcomeDtoUnknown('future')), isNotEmpty);
    expect(aiOutcomeTone(AiGenerationOutcomeDto.ok), PostitStatusTone.success);
    expect(aiOutcomeTone(AiGenerationOutcomeDto.invalidOutput), PostitStatusTone.warning);
    expect(aiOutcomeTone(AiGenerationOutcomeDto.failed), PostitStatusTone.danger);
    expect(aiOutcomeTone(const AiGenerationOutcomeDtoUnknown('future')), PostitStatusTone.muted);
  });

  test('generation languages carry their own names and fall back to the tag', () {
    expect(generationLanguages, contains('en'));
    expect(generationLanguages, contains('ar'));
    expect(generationLanguageLabel('fr'), 'Français');
    expect(generationLanguageLabel('ar'), 'العربية');
    expect(generationLanguageLabel('xx'), 'xx');
  });

  testWidgets('AiErrorBanner shows the reason and quoted provider message in LTR and RTL', (tester) async {
    final error = _providerFailed('bad_request', providerMessage: 'Your credit balance is too low.');
    for (final direction in [TextDirection.ltr, TextDirection.rtl]) {
      await tester.pumpWidget(_app(AiErrorBanner(error: error), direction: direction));
      expect(find.textContaining('The provider could not accept this request.'), findsOneWidget);
      expect(find.textContaining('The provider said:'), findsOneWidget);
      final quoted = find.byType(AutoDirectionText);
      expect(quoted, findsOneWidget);
      expect(tester.widget<AutoDirectionText>(quoted).text, contains('Your credit balance is too low.'));
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('AiErrorBanner ignores a provider message on other errors', (tester) async {
    final error = ApiError.from(429, {'code': 'rate_limited', 'provider_message': 'not ours'});
    await tester.pumpWidget(_app(AiErrorBanner(error: error)));
    expect(find.textContaining('not ours'), findsNothing);
  });

  testWidgets('AiErrorBanner counts a wait down, announces once, and disappears at zero', (tester) async {
    final handle = tester.ensureSemantics();
    const error = ApiError(429, 'rate_limited', null, null, [], null, Duration(seconds: 30));
    await tester.pumpWidget(_app(AiErrorBanner(error: error)));
    expect(find.textContaining('30 seconds'), findsOneWidget);
    final spoken = find.bySemanticsLabel('You are using AI faster than allowed. Try again in 30 seconds.');
    expect(spoken, findsOneWidget);
    expect(tester.getSemantics(spoken).flagsCollection.isLiveRegion, isTrue);

    await tester.pump(const Duration(seconds: 12));
    expect(find.textContaining('18 seconds'), findsOneWidget);
    expect(find.bySemanticsLabel('You are using AI faster than allowed. Try again in 30 seconds.'), findsOneWidget);

    await tester.pump(const Duration(seconds: 18));
    expect(find.textContaining('Try again in'), findsNothing);

    // A second refusal starts its own wait.
    await tester.pumpWidget(
      _app(AiErrorBanner(error: const ApiError(429, 'rate_limited', null, null, [], null, Duration(seconds: 10)))),
    );
    expect(find.textContaining('10 seconds'), findsOneWidget);
    await tester.pump(const Duration(seconds: 10));
    expect(find.textContaining('Try again in'), findsNothing);
    handle.dispose();
  });

  testWidgets('AiErrorBanner renders nothing when the wait is zero', (tester) async {
    const error = ApiError(429, 'rate_limited', null, null, [], null, Duration.zero);
    await tester.pumpWidget(_app(AiErrorBanner(error: error)));
    expect(find.textContaining('Try again'), findsNothing);
    expect(find.textContaining('faster than allowed'), findsNothing);
  });

  testWidgets('AiErrorBanner cancels its timer when disposed', (tester) async {
    const error = ApiError(429, 'rate_limited', null, null, [], null, Duration(seconds: 30));
    await tester.pumpWidget(_app(AiErrorBanner(error: error)));
    expect(find.textContaining('30 seconds'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 60));
    expect(tester.takeException(), isNull);
  });
}
