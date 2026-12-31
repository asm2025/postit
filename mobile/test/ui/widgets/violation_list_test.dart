import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:postit/api/exports.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/platforms.dart';
import 'package:postit/ui/theme/app_theme.dart';
import 'package:postit/ui/widgets/platform_badge.dart';
import 'package:postit/ui/widgets/violation_list.dart';

import '../../helpers/fake_accounts.dart';

Violation _violation(Map<String, Object?> json) => Violation.fromJson(json);

void main() {
  final accounts = [fakeAccount('a1', name: 'Shop'), fakeAccount('a2', name: 'Blog')];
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

  testWidgets('lists schedule violations first, then per-target groups with fixes and hints', (tester) async {
    final shorten = _violation({
      'code': 'text_too_long',
      'path': 'text',
      'params': {'max': 100, 'actual': 140, 'measure': 'graphemes'},
      'fix': {'type': 'shorten_text', 'max': 100},
    });
    final keepFirst = _violation({
      'code': 'media_count',
      'params': {'min': 1, 'max': 4, 'actual': 5},
      'fix': {'type': 'remove_media'},
    });
    final removeOne = _violation({
      'code': 'media_count',
      'path': 'media[0]',
      'params': {'min': 1, 'max': 4, 'actual': 5},
      'fix': {'type': 'remove_media', 'index': 0},
    });
    final fit = _violation({
      'code': 'media_aspect_ratio',
      'params': {'min': '1:1', 'max': '1:1', 'actual': '4:3'},
      'fix': {'type': 'fit', 'aspect': '1:1'},
    });
    final trim = _violation({
      'code': 'media_duration',
      'params': {'min_ms': 0, 'max_ms': 60000, 'actual_ms': 90000},
      'fix': {'type': 'trim', 'max_ms': 60000},
    });
    final removeAll = _violation({
      'code': 'media_required',
      'fix': {'type': 'remove_media'},
    });
    final targets = [
      TargetReportDto.fromJson({
        'account_id': 'a1',
        'violations': [removeOne.toJson()],
      }),
      TargetReportDto.fromJson({
        'account_id': 'a2',
        'violations': [fit.toJson(), trim.toJson(), removeAll.toJson()],
      }),
    ];
    final fixes = <(String?, ViolationCode)>[];

    await tester.pumpWidget(
      wrap(
        ViolationList(
          violations: [shorten, keepFirst],
          targets: targets,
          accounts: accounts,
          platforms: platforms,
          onFix: (account, violation) => fixes.add((account, violation.code)),
        ),
      ),
    );

    expect(find.textContaining('The text is 140 characters'), findsOneWidget);
    expect(find.textContaining('Text: '), findsOneWidget);
    expect(find.textContaining('This platform takes 1 to 4 files; the post has 5.'), findsNWidgets(2));
    expect(find.byType(PlatformBadge), findsNWidgets(2));
    expect(find.text('Shop'), findsOneWidget);
    expect(find.text('Blog'), findsOneWidget);

    expect(find.text('Shorten the text to 100'), findsOneWidget);
    expect(find.text('Keep only the first 4 files'), findsOneWidget);
    expect(find.text('Remove this file'), findsOneWidget);
    expect(find.text('Remove all files'), findsOneWidget);
    expect(find.text('Needs a 1:1 crop'), findsOneWidget);
    expect(find.text('Needs a video of 60 seconds or less'), findsOneWidget);

    await tester.tap(find.text('Shorten the text to 100'));
    await tester.pump();
    expect(fixes.last.$1, isNull);
    expect(fixes.last.$2, ViolationCode.textTooLong);

    await tester.tap(find.text('Keep only the first 4 files'));
    await tester.pump();
    expect(fixes.last.$1, isNull);
    expect(fixes.last.$2, ViolationCode.mediaCount);

    await tester.tap(find.text('Remove this file'));
    await tester.pump();
    expect(fixes.last.$1, 'a1');
    expect(fixes.last.$2, ViolationCode.mediaCount);
  });

  testWidgets('fix hints stay plain text with no fix callback', (tester) async {
    final fit = _violation({
      'code': 'media_aspect_ratio',
      'params': {'min': '1:1', 'max': '1:1', 'actual': '4:3'},
      'fix': {'type': 'fit', 'aspect': '1:1'},
    });
    final targets = [
      TargetReportDto.fromJson({
        'account_id': 'a1',
        'violations': [fit.toJson()],
      }),
    ];
    await tester.pumpWidget(
      wrap(ViolationList(violations: const [], targets: targets, accounts: accounts, platforms: platforms)),
    );
    expect(find.text('Needs a 1:1 crop'), findsOneWidget);
    expect(find.byType(TextButton), findsNothing);
    expect(find.byType(OutlinedButton), findsNothing);
  });

  testWidgets('renders schedule and target groups in RTL', (tester) async {
    final v = _violation({
      'code': 'text_too_long',
      'params': {'max': 10, 'actual': 12, 'measure': 'graphemes'},
      'fix': {'type': 'shorten_text', 'max': 10},
    });
    var tapped = 0;
    await tester.pumpWidget(
      wrap(
        ViolationList(
          violations: [v],
          targets: [
            TargetReportDto.fromJson({
              'account_id': 'a1',
              'violations': [v.toJson()],
            }),
          ],
          accounts: accounts,
          platforms: platforms,
          onFix: (_, _) => tapped++,
        ),
        direction: TextDirection.rtl,
      ),
    );
    expect(find.text('Shop'), findsOneWidget);
    expect(find.text('Shorten the text to 10'), findsNWidgets(2));
    await tester.tap(find.text('Shorten the text to 10').first);
    expect(tapped, 1);
  });

  testWidgets('email paths get readable labels, whole document and one block with a part', (tester) async {
    final violations = [
      _violation({'code': 'email_document_required', 'path': 'email.blocks'}),
      _violation({'code': 'email_merge_tag_invalid', 'path': 'email.blocks[1]'}),
      _violation({'code': 'email_merge_tag_invalid', 'path': 'email.blocks[1].text'}),
      _violation({'code': 'email_subject_required', 'path': 'email.subject'}),
      _violation({'code': 'email_merge_tag_invalid', 'path': 'email.preheader'}),
    ];
    await tester.pumpWidget(wrap(ViolationList(violations: violations, accounts: accounts, platforms: platforms)));

    expect(find.textContaining('Email body: '), findsOneWidget);
    expect(find.textContaining('Email block 2: '), findsNWidgets(2));
    expect(find.textContaining('Email subject: '), findsOneWidget);
    expect(find.textContaining('Email preview text: '), findsOneWidget);
  });
}
