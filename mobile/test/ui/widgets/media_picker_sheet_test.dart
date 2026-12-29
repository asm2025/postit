import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/http/dio_factory.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/media.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/ui/theme/app_theme.dart';
import 'package:postit/ui/widgets/media_picker_sheet.dart';

import '../../helpers/fake_media.dart';
import '../../helpers/scripted_adapter.dart';

class _Opener extends StatefulWidget {
  const _Opener({required this.selected, this.kinds, required this.onResult});
  final List<String> selected;
  final List<MediaKindDto>? kinds;
  final void Function(List<String>?) onResult;

  @override
  State<_Opener> createState() => _OpenerState();
}

class _OpenerState extends State<_Opener> {
  @override
  Widget build(BuildContext context) => Scaffold(
    body: Center(
      child: ElevatedButton(
        key: const ValueKey('open-picker'),
        onPressed: () async {
          final result = await showMediaPickerSheet(context, selected: widget.selected, kinds: widget.kinds);
          widget.onResult(result);
        },
        child: const Text('open'),
      ),
    ),
  );
}

void main() {
  late FakeMediaRepository repo;
  late Dio dio;

  setUp(() {
    repo = FakeMediaRepository(
      items: [
        fakeMedia('m1', filename: 'one.jpg'),
        fakeMedia('m2', status: MediaStatusDto.processing, filename: 'two.jpg'),
        fakeMedia('m3', status: MediaStatusDto.uploading, filename: 'three.jpg'),
        fakeMedia('m4', status: MediaStatusDto.failed, filename: 'four.jpg'),
        fakeMedia('m5', kind: MediaKindDto.video, durationMs: 7000, filename: 'five.mp4'),
      ],
    );
    final adapter = ScriptedAdapter((o) async => ScriptedAdapter.json(404, {'code': 'not_found'}));
    dio = createDio(Uri.parse('https://api.test'))..httpClientAdapter = adapter;
  });

  Widget wrap(_Opener host, {TextDirection direction = TextDirection.ltr}) {
    return ProviderScope(
      overrides: [mediaRepositoryProvider.overrideWithValue(repo), apiDioProvider.overrideWithValue(dio)],
      child: MaterialApp(
        locale: const Locale('en'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        theme: buildTheme(Brightness.light),
        builder: (context, child) => Directionality(textDirection: direction, child: child!),
        home: host,
      ),
    );
  }

  testWidgets('a long camera filename fits the picker before and after selection', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 800);
    addTearDown(tester.view.reset);
    const filename = '1fb3052a-89d7-424c-835f-399ebf1f95ab6196315341289753660.jpg';
    repo = FakeMediaRepository(items: [fakeMedia('photo', filename: filename)]);
    await tester.pumpWidget(wrap(_Opener(selected: const [], onResult: (_) {})));
    await tester.tap(find.byKey(const ValueKey('open-picker')));
    await tester.pumpAndSettle();
    expect(find.text(filename), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('media-pick-photo')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('media-thumb-selected-photo')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('shows ready assets only, filtered by kinds', (tester) async {
    List<String>? result;
    await tester.pumpWidget(wrap(_Opener(selected: const [], onResult: (r) => result = r)));
    await tester.tap(find.byKey(const ValueKey('open-picker')));
    await tester.pumpAndSettle();

    expect(find.text('Choose media'), findsOneWidget);
    expect(find.byKey(const ValueKey('media-pick-m1')), findsOneWidget);
    expect(find.byKey(const ValueKey('media-pick-m5')), findsOneWidget);
    expect(find.byKey(const ValueKey('media-pick-m2')), findsNothing);
    expect(find.byKey(const ValueKey('media-pick-m3')), findsNothing);
    expect(find.byKey(const ValueKey('media-pick-m4')), findsNothing);
    expect(find.byKey(const ValueKey('media-picker-upload')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('media-picker-done')));
    await tester.pumpAndSettle();
    expect(result, isEmpty);

    await tester.pumpWidget(
      wrap(_Opener(selected: const [], kinds: const [MediaKindDto.image], onResult: (r) => result = r)),
    );
    await tester.tap(find.byKey(const ValueKey('open-picker')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('media-pick-m1')), findsOneWidget);
    expect(find.byKey(const ValueKey('media-pick-m5')), findsNothing);
  });

  testWidgets('selection toggles and returns IDs in chosen order', (tester) async {
    List<String>? result;
    await tester.pumpWidget(wrap(_Opener(selected: const [], onResult: (r) => result = r)));
    await tester.tap(find.byKey(const ValueKey('open-picker')));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('media-pick-m1')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('media-pick-m5')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('media-pick-m1')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('media-pick-m1')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('media-picker-done')));
    await tester.pumpAndSettle();

    expect(result, ['m5', 'm1']);
  });

  testWidgets('preselected order is kept and another pick appends', (tester) async {
    List<String>? result;
    await tester.pumpWidget(wrap(_Opener(selected: const ['m1', 'm5'], onResult: (r) => result = r)));
    await tester.tap(find.byKey(const ValueKey('open-picker')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('media-pick-m1')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('media-pick-m1')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('media-picker-done')));
    await tester.pumpAndSettle();
    expect(result, ['m5', 'm1']);
  });

  testWidgets('renders and selects in RTL', (tester) async {
    List<String>? result;
    await tester.pumpWidget(
      wrap(
        _Opener(selected: const [], onResult: (r) => result = r),
        direction: TextDirection.rtl,
      ),
    );
    await tester.tap(find.byKey(const ValueKey('open-picker')));
    await tester.pumpAndSettle();
    expect(find.text('Choose media'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('media-pick-m1')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('media-picker-done')));
    await tester.pumpAndSettle();
    expect(result, ['m1']);
  });
}
