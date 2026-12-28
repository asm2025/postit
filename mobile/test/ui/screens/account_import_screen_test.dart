import 'dart:convert';
import 'dart:typed_data';

import 'package:file_picker_platform_interface/file_picker_platform_interface.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/http/api_error.dart';
import 'package:postit/state/accounts.dart';
import 'package:postit/state/platforms.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/workspace.dart';

import '../../helpers/fake_accounts.dart';
import '../../helpers/fake_file_picker.dart';
import '../../helpers/fake_users.dart';
import '../../helpers/fake_workspaces.dart';
import '../../helpers/harness.dart';

AgentDescriptor _platform() => AgentDescriptor.fromJson({
  'platform': 'p1',
  'display_name': 'Social One',
  'brand_color': '#336699',
  'kind': 'broadcast',
  'connect': {
    'method': 'credentials',
    'schema': {
      'type': 'object',
      'required': ['token'],
      'properties': {
        'token': {
          'type': 'string',
          'x-postit-label': {'key': 'p.token', 'en': 'Bot token'},
        },
      },
    },
  },
  'formats': <Object?>[],
  'capabilities': <Object?>[],
  'config_schema_version': 1,
  'quota_buckets': <Object?>[],
  'options_schema': <String, Object?>{},
  'guide': {'steps': <Object?>[], 'url': null},
});

Map<String, Object?> _row({
  int row = 1,
  int line = 2,
  String status = 'ok',
  List<String> accountIds = const [],
  List<String> violations = const [],
  String? field,
}) => {
  'row': row,
  'line': line,
  'status': status,
  'account_ids': accountIds,
  'violations': violations,
  'field': ?field,
  'display_name_ignored': false,
};

AccountImportDto _import({
  String id = 'imp1',
  bool commit = false,
  String status = 'completed',
  int rowsDone = 1,
  int rowsTotal = 1,
  int lastLine = 2,
  List<Map<String, Object?>> rows = const [],
  Map<String, int> counts = const {},
  String? stopped,
}) => AccountImportDto.fromJson({
  'id': id,
  'platform': 'p1',
  'commit': commit,
  'status': status,
  'rows_done': rowsDone,
  'rows_total': rowsTotal,
  'last_row': rowsDone,
  'last_line': lastLine,
  'counts': counts,
  'rows': rows,
  'stopped': ?stopped,
});

void main() {
  late FakeFilePickerPlatform picker;
  late FilePickerPlatform previousPicker;

  setUp(() {
    previousPicker = FilePickerPlatform.instance;
    picker = FakeFilePickerPlatform();
    FilePickerPlatform.instance = picker;
    picker.next = FakePlatformFile(name: 'accounts.csv', bytes: Uint8List.fromList(utf8.encode('token\nabc')));
  });

  tearDown(() {
    FilePickerPlatform.instance = previousPicker;
  });

  Future<ProviderContainer> pumpImport(WidgetTester tester, FakeAccountsRepository repo) async {
    final manager = await signedInManager();
    await pumpApp(
      tester,
      size: const Size(400, 1400),
      workspaces: [ownWorkspace(), delegatedWorkspace('ownerA')],
      overrides: [
        sessionManagerProvider.overrideWith((ref) async => manager),
        meProvider.overrideWith((ref) async => fakeMe(StatusDto.active)),
        accountsRepositoryProvider.overrideWithValue(repo),
        platformsRepositoryProvider.overrideWithValue(FakePlatformsRepository([_platform()])),
      ],
    );
    final container = ProviderScope.containerOf(tester.element(find.byType(NavigationBar)));
    GoRouter.of(tester.element(find.byType(NavigationBar))).go('/profile/accounts/import/p1');
    await tester.pumpAndSettle();
    return container;
  }

  Future<void> pickFile(WidgetTester tester) async {
    await tester.ensureVisible(find.byKey(const ValueKey('import-pick')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('import-pick')));
    await tester.pumpAndSettle();
  }

  Future<void> tapButton(WidgetTester tester, String key) async {
    await tester.ensureVisible(find.byKey(ValueKey(key)));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(ValueKey(key)));
    await tester.pumpAndSettle();
  }

  testWidgets('dry run shows the report without cell values, then connects the valid rows', (tester) async {
    final repo = FakeAccountsRepository([])
      ..startImportResults.addAll([
        _import(
          id: 'dry1',
          rows: [
            _row(row: 1, line: 2, status: 'invalid_fields', violations: ['option_required'], field: 'token'),
          ],
          counts: {'ok': 1, 'invalid_fields': 1},
        ),
        _import(
          id: 'commit1',
          commit: true,
          rows: [
            _row(row: 1, line: 2, accountIds: ['a1']),
          ],
          counts: {'ok': 1},
        ),
      ]);
    await pumpImport(tester, repo);

    await pickFile(tester);
    expect(find.text('accounts.csv'), findsOneWidget);
    await tapButton(tester, 'import-check');

    expect(repo.importCalls.first, {'platform': 'p1', 'csv': 'token\nabc', 'commit': false});
    final row = find.byKey(const ValueKey('import-row-1'));
    expect(row, findsOneWidget);
    expect(find.descendant(of: row, matching: find.text('2')), findsOneWidget);
    expect(find.descendant(of: row, matching: find.text('Fields to fix')), findsOneWidget);
    expect(find.descendant(of: row, matching: find.text('Bot token is required.')), findsOneWidget);
    expect(find.textContaining('option_required'), findsNothing);
    expect(find.text('abc'), findsNothing);

    await tapButton(tester, 'import-connect');
    expect(repo.importCalls.last, {'platform': 'p1', 'csv': 'token\nabc', 'commit': true});
    expect(find.byKey(const ValueKey('import-connect')), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('polls an import every 2 seconds while it is processing', (tester) async {
    final repo = FakeAccountsRepository([])
      ..startImportResult = _import(id: 'imp1', status: 'processing', rowsDone: 0, rowsTotal: 2)
      ..importGetQueue.addAll([
        _import(id: 'imp1', status: 'processing', rowsDone: 1, rowsTotal: 2),
        _import(id: 'imp1', status: 'completed', rowsDone: 2, rowsTotal: 2, rows: [_row()]),
      ]);
    await pumpImport(tester, repo);
    await pickFile(tester);
    await tapButton(tester, 'import-check');

    expect(find.text('0 of 2 rows done'), findsOneWidget);
    expect(repo.importGetCalls, isEmpty);

    await tester.pump(const Duration(seconds: 2));
    await tester.pump();
    expect(repo.importGetCalls, ['imp1']);
    expect(find.text('1 of 2 rows done'), findsOneWidget);

    await tester.pump(const Duration(seconds: 2));
    await tester.pump();
    expect(repo.importGetCalls, ['imp1', 'imp1']);
    expect(find.text('1 of 2 rows done'), findsNothing);

    await tester.pump(const Duration(seconds: 2));
    await tester.pump();
    expect(repo.importGetCalls, ['imp1', 'imp1']);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('awaiting_decision offers Continue and Cancel', (tester) async {
    final repo = FakeAccountsRepository([])
      ..startImportResults.addAll([
        _import(id: 'dry1', rows: [_row()], counts: {'ok': 1}),
        _import(
          id: 'imp2',
          commit: true,
          status: 'awaiting_decision',
          rowsDone: 1,
          rowsTotal: 1,
          lastLine: 2,
          stopped: 'max_rows',
          rows: [_row()],
        ),
      ])
      ..continueResult = _import(
        id: 'imp2',
        commit: true,
        rowsDone: 1,
        rowsTotal: 1,
        rows: [
          _row(accountIds: ['a1']),
        ],
      );
    await pumpImport(tester, repo);
    await pickFile(tester);
    await tapButton(tester, 'import-check');
    await tapButton(tester, 'import-connect');

    expect(find.textContaining('The file stopped after line 2'), findsOneWidget);
    expect(find.byKey(const ValueKey('import-continue')), findsOneWidget);
    expect(find.byKey(const ValueKey('import-cancel')), findsOneWidget);

    await tapButton(tester, 'import-continue');
    expect(repo.continueCalls, ['imp2']);
    expect(find.byKey(const ValueKey('import-continue')), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('canceling an awaiting import asks first, then cancels it', (tester) async {
    final repo = FakeAccountsRepository([])
      ..startImportResults.addAll([
        _import(id: 'dry1', rows: [_row()], counts: {'ok': 1}),
        _import(
          id: 'imp2',
          commit: true,
          status: 'awaiting_decision',
          rowsDone: 1,
          rowsTotal: 1,
          lastLine: 2,
          stopped: 'max_rows',
          rows: [_row()],
        ),
      ])
      ..cancelResult = _import(id: 'imp2', commit: true, status: 'canceled');
    await pumpImport(tester, repo);
    await pickFile(tester);
    await tapButton(tester, 'import-check');
    await tapButton(tester, 'import-connect');
    await tapButton(tester, 'import-cancel');

    expect(find.text('Cancel this import?'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('dialog-confirm')));
    await tester.pumpAndSettle();
    expect(repo.cancelImportCalls, ['imp2']);
    expect(find.text('Import canceled. Nothing was connected.'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('csv_invalid and payload_too_large refusals show their messages', (tester) async {
    final repo = FakeAccountsRepository([])..startImportError = const ApiError(422, 'csv_invalid');
    await pumpImport(tester, repo);
    await pickFile(tester);
    await tapButton(tester, 'import-check');
    expect(
      find.text("That file couldn't be read. Save it as a UTF-8 CSV that has the columns you mapped."),
      findsOneWidget,
    );

    repo.startImportError = const ApiError(413, 'payload_too_large');
    await tapButton(tester, 'import-check');
    expect(find.text('That is too large to send.'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });
  testWidgets('picking another file after a dry run drops the old report and Connect button', (tester) async {
    final repo = FakeAccountsRepository([])
      ..startImportResults.addAll([
        _import(id: 'dry1', rows: [_row()], counts: {'ok': 1}),
        _import(id: 'dry2', rows: [_row(line: 2)], counts: {'ok': 1}),
      ]);
    await pumpImport(tester, repo);
    await pickFile(tester);
    await tapButton(tester, 'import-check');
    expect(find.byKey(const ValueKey('import-row-1')), findsOneWidget);
    expect(find.byKey(const ValueKey('import-connect')), findsOneWidget);

    picker.next = FakePlatformFile(name: 'second.csv', bytes: Uint8List.fromList(utf8.encode('token\nsecond')));
    await pickFile(tester);

    expect(find.text('second.csv'), findsOneWidget);
    expect(find.byKey(const ValueKey('import-row-1')), findsNothing);
    expect(find.byKey(const ValueKey('import-connect')), findsNothing);

    await tapButton(tester, 'import-check');
    expect(repo.importCalls.last, {'platform': 'p1', 'csv': 'token\nsecond', 'commit': false});
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a transient poll error keeps polling and recovers', (tester) async {
    final repo = FakeAccountsRepository([])
      ..startImportResult = _import(id: 'imp1', status: 'processing', rowsDone: 0, rowsTotal: 2)
      ..importGetErrors.add(const ApiError(503, 'unavailable'))
      ..importGetQueue.add(_import(id: 'imp1', status: 'completed', rowsDone: 2, rowsTotal: 2, rows: [_row()]));
    await pumpImport(tester, repo);
    await pickFile(tester);
    await tapButton(tester, 'import-check');

    await tester.pump(const Duration(seconds: 2));
    await tester.pump();
    expect(repo.importGetCalls, ['imp1']);
    expect(find.text('0 of 2 rows done'), findsOneWidget);

    await tester.pump(const Duration(seconds: 2));
    await tester.pump();
    expect(repo.importGetCalls, ['imp1', 'imp1']);
    expect(find.byKey(const ValueKey('import-row-1')), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('accounts connected by an import show when going back to Accounts', (tester) async {
    final repo = FakeAccountsRepository([fakeAccount('a1', name: 'Shop')])
      ..startImportResults.addAll([
        _import(id: 'dry1', rows: [_row()], counts: {'ok': 1}),
        _import(id: 'imp2', commit: true, status: 'processing', rowsDone: 0),
      ])
      ..importGetQueue.add(
        _import(
          id: 'imp2',
          commit: true,
          rows: [
            _row(accountIds: ['a9']),
          ],
        ),
      );
    await pumpImport(tester, repo);
    await pickFile(tester);
    await tapButton(tester, 'import-check');
    await tester.tap(find.byKey(const ValueKey('import-connect')));
    await tester.pump();
    repo.accounts.add(fakeAccount('a9', name: 'Imported'));
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();

    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('Shop'), findsOneWidget);
    expect(find.text('Imported'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('an unfinished import cannot be replaced by another file', (tester) async {
    final repo = FakeAccountsRepository([])
      ..startImportResults.addAll([
        _import(id: 'dry1', rows: [_row()], counts: {'ok': 1}),
        _import(id: 'imp2', commit: true, status: 'awaiting_decision', stopped: 'max_rows', rows: [_row()]),
      ])
      ..cancelResult = _import(id: 'imp2', commit: true, status: 'canceled');
    await pumpImport(tester, repo);
    await pickFile(tester);
    await tapButton(tester, 'import-check');
    await tapButton(tester, 'import-connect');
    bool canPick() => tester.widget<OutlinedButton>(find.byKey(const ValueKey('import-pick'))).onPressed != null;
    expect(canPick(), isFalse);
    expect(find.byKey(const ValueKey('import-continue')), findsOneWidget);

    await tapButton(tester, 'import-cancel');
    await tester.tap(find.byKey(const ValueKey('dialog-confirm')));
    await tester.pumpAndSettle();
    expect(canPick(), isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('row problems read as sentences, with the limits the schema states', (tester) async {
    final repo = FakeAccountsRepository([])
      ..startImportResult = _import(
        rowsTotal: 4,
        rows: [
          _row(row: 1, line: 2, status: 'invalid_fields', violations: ['malformed_row']),
          _row(row: 2, line: 3, status: 'invalid_fields', violations: ['option_too_long'], field: 'display_name'),
          _row(row: 3, line: 4, status: 'invalid_fields', violations: ['option_too_long'], field: 'token'),
          _row(row: 4, line: 5, status: 'invalid_fields', violations: ['rule_from_the_future'], field: 'token'),
        ],
      );
    await pumpImport(tester, repo);
    await pickFile(tester);
    await tapButton(tester, 'import-check');
    expect(find.text('This row does not have the same number of columns as the header.'), findsOneWidget);
    expect(find.text('Display name can be at most 100 characters.'), findsOneWidget);
    expect(find.text('Bot token is too long.'), findsOneWidget);
    expect(find.text('Bot token is not valid.'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('accounts still being connected after the screen closes show without a refresh', (tester) async {
    final repo = FakeAccountsRepository([fakeAccount('a1', name: 'Shop')])
      ..startImportResults.addAll([
        _import(id: 'dry1', rows: [_row()], counts: {'ok': 1}),
        _import(id: 'imp2', commit: true, status: 'processing', rowsDone: 0),
      ])
      ..importGetErrors.add(const ApiError(503, 'unavailable'))
      ..importGetQueue.addAll([
        _import(id: 'imp2', commit: true, status: 'processing', rowsDone: 0),
        _import(
          id: 'imp2',
          commit: true,
          rows: [
            _row(accountIds: ['a9']),
          ],
        ),
      ]);
    await pumpImport(tester, repo);
    await pickFile(tester);
    await tapButton(tester, 'import-check');
    await tester.tap(find.byKey(const ValueKey('import-connect')));
    await tester.pump();
    await tester.pageBack();
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('Shop'), findsOneWidget);
    expect(repo.importGetCalls, isEmpty);

    repo.accounts.add(fakeAccount('a9', name: 'Imported'));
    await tester.pump(const Duration(seconds: 2));
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    expect(find.text('Imported'), findsNothing, reason: 'nothing connected yet, so nothing reloads');
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    expect(find.text('Imported'), findsOneWidget);

    final calls = repo.importGetCalls.length;
    await tester.pump(const Duration(seconds: 10));
    expect(repo.importGetCalls, hasLength(calls), reason: 'a finished import is not asked for again');
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a closed import is not followed into another workspace', (tester) async {
    final repo = FakeAccountsRepository([])
      ..startImportResults.addAll([
        _import(id: 'dry1', rows: [_row()], counts: {'ok': 1}),
        _import(id: 'imp2', commit: true, status: 'processing', rowsDone: 0),
      ]);
    final container = await pumpImport(tester, repo);
    await pickFile(tester);
    await tapButton(tester, 'import-check');
    await tester.tap(find.byKey(const ValueKey('import-connect')));
    await tester.pump();
    container.read(activeWorkspaceOwnerIdProvider.notifier).switchTo('ownerA');
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.byKey(const ValueKey('import-pick')), findsNothing);
    await tester.pump(const Duration(seconds: 10));
    expect(repo.importGetCalls, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
