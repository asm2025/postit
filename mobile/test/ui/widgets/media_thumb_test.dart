import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/http/dio_factory.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/ui/theme/app_theme.dart';
import 'package:postit/ui/widgets/auto_text.dart';
import 'package:postit/ui/widgets/media_thumb.dart';
import 'package:postit/ui/widgets/status_badge.dart';

import '../../helpers/fake_media.dart';
import '../../helpers/scripted_adapter.dart';

void main() {
  Widget wrap(Widget child, {TextDirection direction = TextDirection.ltr, List<Override> overrides = const []}) {
    return ProviderScope(
      overrides: overrides,
      child: MaterialApp(
        locale: const Locale('en'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        theme: buildTheme(Brightness.light),
        home: Directionality(
          textDirection: direction,
          child: Scaffold(body: Center(child: child)),
        ),
      ),
    );
  }

  testWidgets('renders thumbnail bytes through the authenticated media route', (tester) async {
    final adapter = ScriptedAdapter((o) async {
      if (o.uri.path == '/api/v1/media/m1/thumbnail') {
        return ResponseBody.fromBytes(
          [0xFF, 0xD8, 0xFF, 0xE0],
          200,
          headers: {
            Headers.contentTypeHeader: ['image/jpeg'],
          },
        );
      }
      return ScriptedAdapter.json(404, {'code': 'not_found'});
    });
    final dio = createDio(Uri.parse('https://api.test'))..httpClientAdapter = adapter;
    final media = fakeMedia('m1', hasThumbnail: true, filename: 'photo.jpg');

    await tester.pumpWidget(
      wrap(MediaThumb(media: media, size: 120), overrides: [apiDioProvider.overrideWithValue(dio)]),
    );
    await tester.pumpAndSettle();

    expect(adapter.requests.single.method, 'GET');
    expect(adapter.requests.single.uri.path, '/api/v1/media/m1/thumbnail');
    final image = tester.widget<Image>(find.byType(Image));
    expect((image.image as MemoryImage).bytes, Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0]));
    expect(find.text('photo.jpg'), findsOneWidget);
    expect(find.byType(AutoDirectionText), findsOneWidget);
  });

  testWidgets('a video without a thumbnail shows the film icon and duration chip', (tester) async {
    final media = fakeMedia('v1', kind: MediaKindDto.video, durationMs: 90000, filename: 'clip.mp4');
    await tester.pumpWidget(wrap(MediaThumb(media: media, size: 120)));

    expect(find.byIcon(LucideIcons.film), findsOneWidget);
    expect(find.text('01:30'), findsOneWidget);
    expect(find.text('clip.mp4'), findsOneWidget);
  });

  testWidgets('status badges cover uploading, processing, and failed', (tester) async {
    for (final (status, tone, label, id) in [
      (MediaStatusDto.uploading, PostitStatusTone.draft, 'Uploading', 'u1'),
      (MediaStatusDto.processing, PostitStatusTone.publishing, 'Processing', 'p1'),
      (MediaStatusDto.failed, PostitStatusTone.danger, 'Failed', 'f1'),
    ]) {
      await tester.pumpWidget(wrap(MediaThumb(media: fakeMedia(id, status: status, hasThumbnail: false), size: 120)));
      final badge = tester.widget<StatusBadge>(find.byType(StatusBadge));
      expect(badge.tone, tone, reason: '$status');
      expect(find.text(label), findsOneWidget, reason: '$status');
    }
  });

  testWidgets('badges and the duration chip mirror in RTL', (tester) async {
    final media = fakeMedia(
      'v2',
      kind: MediaKindDto.video,
      status: MediaStatusDto.processing,
      durationMs: 65000,
      filename: 'clip.mp4',
    );
    for (final direction in [TextDirection.ltr, TextDirection.rtl]) {
      await tester.pumpWidget(wrap(MediaThumb(media: media, size: 140), direction: direction));
      await tester.pump();
      final center = tester.getCenter(find.byKey(const ValueKey('media-thumb-box-v2'))).dx;
      final badge = tester.getCenter(find.byType(StatusBadge)).dx;
      final duration = tester.getCenter(find.text('01:05')).dx;
      if (direction == TextDirection.ltr) {
        expect(badge, lessThan(center), reason: 'LTR badge at start');
        expect(duration, greaterThan(center), reason: 'LTR duration at end');
      } else {
        expect(badge, greaterThan(center), reason: 'RTL badge at start');
        expect(duration, lessThan(center), reason: 'RTL duration at end');
      }
    }
  });

  testWidgets('tapping calls onTap and selected adds a highlight', (tester) async {
    var taps = 0;
    final media = fakeMedia('m2', hasThumbnail: false, filename: 'a.jpg');
    await tester.pumpWidget(wrap(MediaThumb(media: media, size: 100, selected: true, onTap: () => taps++)));
    await tester.tap(find.byType(MediaThumb));
    expect(taps, 1);
    expect(find.byKey(const ValueKey('media-thumb-selected-m2')), findsOneWidget);
  });
}
