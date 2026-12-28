import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:postit/api/exports.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/platforms.dart';
import 'package:postit/ui/theme/app_theme.dart';
import 'package:postit/ui/widgets/notice_list.dart';

import '../../helpers/fake_accounts.dart';

void main() {
  final accounts = [fakeAccount('a1', name: 'Shop')];
  final platforms = [fakePlatform(name: 'Social One')];

  Widget wrap(Widget child, {TextDirection direction = TextDirection.ltr}) => ProviderScope(
    overrides: [platformsRepositoryProvider.overrideWithValue(FakePlatformsRepository(platforms))],
    child: MaterialApp(
      locale: const Locale('en'),
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      theme: buildTheme(Brightness.light),
      home: Directionality(
        textDirection: direction,
        child: Scaffold(body: SingleChildScrollView(child: child)),
      ),
    ),
  );

  TargetReportDto report(List<Map<String, Object?>> notices) =>
      TargetReportDto.fromJson({'account_id': 'a1', 'violations': <Object?>[], 'notices': notices});

  testWidgets('words a byte limit in decimal megabytes', (tester) async {
    await tester.pumpWidget(
      wrap(
        NoticeList(
          targets: [
            report([
              {
                'code': 'image_will_shrink',
                'path': 'media[1]',
                'params': {'media_id': 'm2', 'bytes': 5100000, 'pixels': 25000000, 'max_bytes': 2000000},
              },
            ]),
          ],
          accounts: accounts,
          platforms: platforms,
        ),
      ),
    );
    expect(
      find.text(
        'Photo 2 is 5.1 MB. Social One accepts up to 2 MB, so a smaller copy will be sent. '
        'The photo in your library is not changed.',
      ),
      findsOneWidget,
    );
    expect(find.text('Shop'), findsOneWidget);
  });

  testWidgets('words a pixel limit in megapixels, singular when rounded to one', (tester) async {
    await tester.pumpWidget(
      wrap(
        NoticeList(
          targets: [
            report([
              {
                'code': 'image_will_shrink',
                'path': 'media[0]',
                'params': {'media_id': 'm1', 'bytes': 1500000, 'pixels': 50100000, 'max_pixels': 8300000},
              },
              {
                'code': 'image_will_shrink',
                'path': 'media[0]',
                'params': {'media_id': 'm1', 'bytes': 1500000, 'pixels': 1040000, 'max_pixels': 1000000},
              },
            ]),
          ],
          accounts: accounts,
          platforms: platforms,
        ),
      ),
    );
    expect(
      find.text(
        'Photo 1 is 50.1 megapixels. Social One accepts up to 8.3 megapixels, so a smaller copy will be sent. '
        'The photo in your library is not changed.',
      ),
      findsOneWidget,
    );
    expect(
      find.text(
        'Photo 1 is 1 megapixel. Social One accepts up to 1 megapixel, so a smaller copy will be sent. '
        'The photo in your library is not changed.',
      ),
      findsOneWidget,
    );
  });

  testWidgets('ignores unknown notices and anonymous platforms', (tester) async {
    await tester.pumpWidget(
      wrap(
        NoticeLines(
          notices: [
            PostNotice.fromJson({'code': 'future_notice'}),
            PostNotice.fromJson({
              'code': 'image_will_shrink',
              'params': {'bytes': 500, 'max_bytes': 100},
            }),
          ],
          platformName: null,
        ),
      ),
    );
    expect(find.byType(Text), findsNothing);

    await tester.pumpWidget(
      wrap(
        NoticeLines(
          notices: [
            PostNotice.fromJson({
              'code': 'image_will_shrink',
              'path': 'media[0]',
              'params': {'bytes': 500, 'max_bytes': 100},
            }),
          ],
          platformName: 'Social One',
        ),
      ),
    );
    expect(
      find.text(
        'Photo 1 is 500 bytes. Social One accepts up to 100 bytes, so a smaller copy will be sent. '
        'The photo in your library is not changed.',
      ),
      findsOneWidget,
    );
  });

  testWidgets('renders notices in RTL', (tester) async {
    await tester.pumpWidget(
      wrap(
        NoticeList(
          targets: [
            report([
              {
                'code': 'image_will_shrink',
                'path': 'media[0]',
                'params': {'bytes': 2000000, 'max_bytes': 1000000},
              },
            ]),
          ],
          accounts: accounts,
          platforms: platforms,
        ),
        direction: TextDirection.rtl,
      ),
    );
    expect(find.textContaining('Photo 1 is 2 MB.'), findsOneWidget);
    expect(find.text('Shop'), findsOneWidget);
  });
}
