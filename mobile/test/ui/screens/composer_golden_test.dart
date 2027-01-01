import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:postit/api/exports.dart' show AgentDescriptor, StatusDto;
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/accounts.dart';
import 'package:postit/state/ai.dart';
import 'package:postit/state/campaigns.dart';
import 'package:postit/state/platforms.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/user_preferences.dart' show ensureTimeZonesInitialized;
import 'package:postit/state/validation.dart';
import 'package:postit/state/workspace.dart';
import 'package:postit/ui/screens/composer_screen.dart';
import 'package:postit/ui/theme/app_theme.dart';
import 'package:postit/ui/widgets/campaign_selector.dart';
import 'package:postit/ui/widgets/text_counter.dart';

import '../../helpers/fake_accounts.dart';
import '../../helpers/fake_brand_campaigns.dart';
import '../../helpers/fake_users.dart';
import '../../helpers/fake_workspaces.dart';
import '../../helpers/harness.dart';
import '../../helpers/scripted_adapter.dart';

const _postText = 'Spring launch is here. Save 20% this week only.';
const _goldenSize = Size(400, 800);

/// The share of pixels that may differ before a golden fails: 0.2% of 400 x 800 is 640 pixels,
/// less than one 48px touch target.
const _pixelTolerance = 0.002;

/// Compares against the golden file, ignoring differences of one pixel in position. Windows and
/// Linux round text baselines and antialias glyphs differently, so the same layout can draw its
/// text one pixel higher. A pixel counts as different only when its color is outside the range of
/// the 3 x 3 pixels around it in the other image, checked both ways; at most [_pixelTolerance] of
/// the pixels may be. Moves of two pixels or more, colors, and RTL mirroring still fail.
class _TolerantGoldenComparator extends LocalFileComparator {
  _TolerantGoldenComparator(super.testFile);

  @override
  Future<bool> compare(Uint8List imageBytes, Uri golden) async {
    final goldenBytes = Uint8List.fromList(await getGoldenBytes(golden));
    final result = await GoldenFileComparator.compareLists(imageBytes, goldenBytes);
    if (result.passed || await _differentShare(imageBytes, goldenBytes) <= _pixelTolerance) {
      result.dispose();
      return true;
    }
    final error = await generateFailureOutput(result, golden, basedir);
    result.dispose();
    throw FlutterError(error);
  }
}

/// The share of pixels that differ by more than one pixel of position; 1 when the sizes differ.
Future<double> _differentShare(Uint8List first, Uint8List second) async {
  final a = await _decode(first);
  final b = await _decode(second);
  if (a.width != b.width || a.height != b.height) return 1;
  var different = 0;
  for (var y = 0; y < a.height; y++) {
    for (var x = 0; x < a.width; x++) {
      if (!_fitsAround(a, b, x, y) || !_fitsAround(b, a, x, y)) different++;
    }
  }
  return different / (a.width * a.height);
}

typedef _Pixels = ({int width, int height, Uint8List rgba});

Future<_Pixels> _decode(Uint8List png) async {
  final codec = await ui.instantiateImageCodec(png);
  final image = (await codec.getNextFrame()).image;
  final data = await image.toByteData();
  final pixels = (width: image.width, height: image.height, rgba: data!.buffer.asUint8List());
  image.dispose();
  codec.dispose();
  return pixels;
}

/// Whether every channel of [image] at ([x], [y]) is within the range of the 3 x 3 pixels around
/// that position in [other].
bool _fitsAround(_Pixels image, _Pixels other, int x, int y) {
  for (var channel = 0; channel < 4; channel++) {
    var low = 255;
    var high = 0;
    for (var ny = math.max(0, y - 1); ny <= math.min(other.height - 1, y + 1); ny++) {
      for (var nx = math.max(0, x - 1); nx <= math.min(other.width - 1, x + 1); nx++) {
        final value = other.rgba[(ny * other.width + nx) * 4 + channel];
        low = math.min(low, value);
        high = math.max(high, value);
      }
    }
    final value = image.rgba[(y * image.width + x) * 4 + channel];
    if (value < low || value > high) return false;
  }
  return true;
}

GoldenFileComparator? _previousComparator;

/// Loads every bundled font the framework knows about, including the Lucide icon font: without
/// it the icons would draw as boxes. Body text uses the system font, which tests draw as boxes on
/// every machine.
Future<void> _loadBundledFonts() async {
  final manifest = jsonDecode(await rootBundle.loadString('FontManifest.json')) as List<dynamic>;
  for (final entry in manifest.cast<Map<String, dynamic>>()) {
    final loader = FontLoader(entry['family'] as String);
    for (final font in (entry['fonts'] as List<dynamic>).cast<Map<String, dynamic>>()) {
      loader.addFont(rootBundle.load(font['asset'] as String));
    }
    await loader.load();
  }
}

ScheduleCancel _noScheduler(Duration duration, void Function() callback) => () {};

AgentDescriptor _socialPlatform() => AgentDescriptor.fromJson({
  'platform': 'p1',
  'display_name': 'Social One',
  'brand_color': '#336699',
  'kind': 'broadcast',
  'connect': {'method': 'credentials', 'schema': <String, Object?>{}},
  'formats': [
    {
      'id': 'text',
      'media': {
        'aspect_ratios': <Object?>[],
        'kinds': <Object?>[],
        'max_count': 0,
        'min_count': 0,
        'mime_types': <Object?>[],
        'safe_zones': <Object?>[],
      },
      'text': {'max': 280, 'measure': 'graphemes', 'required': true},
    },
  ],
  'capabilities': <Object?>[],
  'config_schema_version': 1,
  'quota_buckets': <Object?>[],
  'options_schema': {'type': 'object', 'properties': <String, Object?>{}},
  'guide': {'steps': <Object?>[], 'url': null},
});

/// The one saved draft the golden uses: GET returns it and validate always reports the same
/// text-too-long violation.
class _GoldenServer {
  late final ScriptedAdapter adapter = ScriptedAdapter(_handle);

  Future<ResponseBody> _handle(RequestOptions options) async {
    if (options.method == 'GET' && options.uri.path == '/api/v1/posts/p1') {
      return ScriptedAdapter.json(
        200,
        {
          'id': 'p1',
          'kind': 'post',
          'text': _postText,
          'tags': <Object?>[],
          'campaign_id': 'c1',
          'disclose_ai_generated': false,
          'has_live_history': false,
          'status': 'draft',
          'version': 1,
          'created_at': '2026-12-01T10:00:00Z',
          'updated_at': '2026-12-01T11:00:00Z',
          'last_published': <Object?>[],
          'media': <Object?>[],
          'targets': ['a1', 'a2'],
          'overrides': <Object?>[],
        },
        headers: {
          'etag': ['"v1-p1h"'],
        },
      );
    }
    if (options.method == 'POST' && options.uri.path == '/api/v1/posts/p1/validate') {
      return ScriptedAdapter.json(200, {
        'valid': false,
        'violations': <Object?>[],
        'targets': [
          {
            'account_id': 'a1',
            'notices': <Object?>[],
            'violations': [
              {
                'code': 'text_too_long',
                'path': 'text',
                'params': {'actual': 320, 'max': 280},
                'fix': {'type': 'shorten_text', 'max': 280},
              },
            ],
          },
          {'account_id': 'a2', 'notices': <Object?>[], 'violations': <Object?>[]},
        ],
      });
    }
    return ScriptedAdapter.json(404, {'code': 'not_found', 'status': 404});
  }

  Dio dio() => Dio(BaseOptions(baseUrl: 'https://api.test'))..httpClientAdapter = adapter;
}

/// Pumps the composer with one saved draft, checks it once so the validation notice is in the
/// tree, scrolls back to the top, and returns the rendered character counter.
Future<({int count, int max})> _pumpComposer(WidgetTester tester, TextDirection direction) async {
  tester.view.physicalSize = _goldenSize;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);

  final server = _GoldenServer();
  final manager = await signedInManager();
  await tester.pumpWidget(
    ProviderScope(
      retry: (_, _) => null,
      overrides: [
        sessionManagerProvider.overrideWith((ref) async => manager),
        meProvider.overrideWith((ref) async => fakeMe(StatusDto.active)),
        apiDioProvider.overrideWithValue(server.dio()),
        workspacesProvider.overrideWith((ref) async => [ownWorkspace()]),
        accountsRepositoryProvider.overrideWithValue(
          FakeAccountsRepository([
            fakeAccount('a1', name: 'Shop', platform: 'p1'),
            fakeAccount('a2', name: 'Studio', platform: 'p2'),
          ]),
        ),
        platformsRepositoryProvider.overrideWithValue(
          FakePlatformsRepository([_socialPlatform(), fakePlatform(id: 'p2', name: 'Social Two')]),
        ),
        campaignsRepositoryProvider.overrideWithValue(
          FakeCampaignsRepository([fakeCampaign('c1', name: 'Launch', color: '#DF528A')]),
        ),
        aiPresetsProvider.overrideWith((ref) async => null),
        validationSchedulerProvider.overrideWithValue(_noScheduler),
      ],
      child: MaterialApp(
        locale: const Locale('en'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        theme: buildTheme(Brightness.light),
        debugShowCheckedModeBanner: false,
        home: RepaintBoundary(
          key: const ValueKey('composer-golden-root'),
          child: Directionality(
            textDirection: direction,
            child: const ComposerScreen(postId: 'p1'),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();

  final check = find.byKey(const ValueKey('composer-check'));
  await tester.ensureVisible(check);
  await tester.pumpAndSettle();
  await tester.tap(check);
  await tester.pumpAndSettle();

  // The golden shows the top of the composer; the validation notice stays in the tree below it.
  await tester.drag(find.byType(SingleChildScrollView), const Offset(0, 4000));
  await tester.pumpAndSettle();

  final counter = tester.widget<TextCounter>(find.byType(TextCounter));
  return (count: counter.count, max: counter.max);
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    ensureTimeZonesInitialized();
    await _loadBundledFonts();
    final previous = goldenFileComparator;
    _previousComparator = previous;
    final LocalFileComparator base = previous is LocalFileComparator
        ? previous
        : throw StateError('flutter test must install a LocalFileComparator');
    goldenFileComparator = _TolerantGoldenComparator(base.basedir.resolve('composer_golden_test.dart'));
  });

  tearDownAll(() {
    final previous = _previousComparator;
    if (previous != null) goldenFileComparator = previous;
  });

  for (final (name, direction, golden) in [
    ('LTR', TextDirection.ltr, 'goldens/composer_ltr.png'),
    ('RTL', TextDirection.rtl, 'goldens/composer_rtl.png'),
  ]) {
    testWidgets('composer golden renders in $name and mirrors its layout', (tester) async {
      final counter = await _pumpComposer(tester, direction);

      // Deterministic fake data: one saved draft, two targets, one campaign, a violation notice.
      expect(counter.max, 280);
      expect(counter.count, _postText.length);
      expect(find.byKey(const ValueKey('composer-text')), findsOneWidget);
      expect(find.widgetWithText(InputChip, 'Shop'), findsOneWidget);
      expect(find.widgetWithText(InputChip, 'Studio'), findsOneWidget);
      expect(tester.widget<CampaignSelector>(find.byType(CampaignSelector)).value, 'c1');
      expect(find.textContaining('this platform allows 280'), findsOneWidget);
      expect(find.text('Shorten the text to 280'), findsOneWidget);

      // Directional invariants: the screen direction follows the locale override, while user
      // content keeps its own direction.
      expect(Directionality.of(tester.element(find.byType(ComposerScreen))), direction);
      final editable = tester.widget<EditableText>(
        find.descendant(of: find.byKey(const ValueKey('composer-text')), matching: find.byType(EditableText)),
      );
      expect(editable.textDirection, TextDirection.ltr);

      // Start-aligned widgets sit at the start edge and the counter at the end edge.
      const width = 400.0;
      double startGap(Rect rect) => direction == TextDirection.ltr ? rect.left : width - rect.right;
      double endGap(Rect rect) => direction == TextDirection.ltr ? width - rect.right : rect.left;

      for (final finder in [
        find.byKey(const ValueKey('composer-target-a1')),
        find.byKey(const ValueKey('composer-save')),
      ]) {
        final rect = tester.getRect(finder);
        expect(startGap(rect), greaterThanOrEqualTo(15));
        expect(startGap(rect), lessThan(24));
        expect(endGap(rect), greaterThan(200));
      }
      final counterCenter = tester.getCenter(find.byType(TextCounter)).dx;
      expect(direction == TextDirection.ltr ? counterCenter : width - counterCenter, greaterThan(250));

      expect(tester.takeException(), isNull);
      await expectLater(find.byKey(const ValueKey('composer-golden-root')), matchesGoldenFile(golden));

      // At 400x800 the base text at the top and the validation notice at the bottom cannot share
      // one frame: the composer is over 1100px tall. The main golden above shows the draft top
      // (text, counter, targets, campaign); this second, clearly named pair scrolls just past the
      // text fields so the campaign, targets, and the complete validation notice with its fix
      // button are on screen, covering violation-list layout, color, and RTL mirroring too.
      final violation = find.textContaining('this platform allows 280');
      final scrollable = tester.state<ScrollableState>(
        find.descendant(of: find.byType(SingleChildScrollView), matching: find.byType(Scrollable)).first,
      );
      scrollable.position.jumpTo(tester.getRect(find.byType(CampaignSelector)).top - 65);
      await tester.pumpAndSettle();
      final violationRect = tester.getRect(violation);
      final campaignRect = tester.getRect(find.byType(CampaignSelector));
      expect(campaignRect.top, greaterThanOrEqualTo(56));
      expect(campaignRect.bottom, lessThanOrEqualTo(800));
      expect(tester.getRect(find.byKey(const ValueKey('composer-target-a1'))).top, greaterThanOrEqualTo(56));
      expect(violationRect.top, greaterThanOrEqualTo(56));
      expect(violationRect.bottom, lessThanOrEqualTo(800));
      expect(
        tester.getRect(find.widgetWithText(OutlinedButton, 'Shorten the text to 280')).bottom,
        lessThanOrEqualTo(800),
      );
      // The violation's list hangs 12px inside the section's start inset, mirrored with the screen.
      expect(startGap(violationRect), inInclusiveRange(26, 30));
      expect(endGap(violationRect), lessThan(30));
      expect(tester.takeException(), isNull);
      await expectLater(
        find.byKey(const ValueKey('composer-golden-root')),
        matchesGoldenFile(golden.replaceFirst('.png', '_validation.png')),
      );
    });
  }
}
