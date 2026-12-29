import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/media_uploads.dart';
import 'package:postit/state/workspace.dart';
import 'package:postit/ui/theme/app_theme.dart';
import 'package:postit/ui/widgets/upload_progress_list.dart';

import '../../helpers/fake_workspaces.dart';

class _RecordingQueue extends UploadQueueNotifier {
  final dismissed = <String>[];
  @override
  List<UploadItem> build() => const [];
  @override
  Future<void> dismissDone(String itemId) async => dismissed.add(itemId);
}

UploadItem _doneItem() => UploadItem(
  id: 'i1',
  storedFile: 'f1',
  fileName: 'a.jpg',
  ownerId: null,
  serverUrl: 'https://api.test',
  userId: 'u1',
  sessionId: 'm1',
  state: UploadItemState.done,
  sentBytes: 4,
  totalBytes: 4,
  error: null,
  media: null,
  idempotencyKey: 'k1',
);

void main() {
  testWidgets('a finished upload can be dismissed', (tester) async {
    final queue = _RecordingQueue();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          uploadQueueProvider.overrideWith(() => queue),
          workspacesProvider.overrideWith((ref) async => [ownWorkspace()]),
        ],
        child: MaterialApp(
          locale: const Locale('en'),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          theme: buildTheme(Brightness.light),
          home: Scaffold(body: UploadProgressList(items: [_doneItem()])),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('upload-dismiss-i1')), findsOneWidget);
    expect(find.byKey(const ValueKey('upload-cancel-i1')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('upload-dismiss-i1')));
    await tester.pump();
    expect(queue.dismissed, ['i1']);
  });
}
