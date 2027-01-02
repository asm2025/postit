// Opt-in, not run by CI: the full D6 publishing flow against the dev compose stack on an Android
// emulator.
//
// Prerequisites:
// - The dev stack is up: `./compose.ps1 up` from the repo root and `cargo dev` from `backend/`
//   (the mock-agent build registers the `mock`, `mock_direct`, and `mock_oauth` platforms).
// - Both dev users exist: the owner `admin@postit.com` and `member@postit.com`. `member@postit.com`
//   has signed in once and been approved by an admin (status active). A fresh dev database keeps
//   the account name and the "unless already granted" check predictable.
// - The Android emulator is prepared for development (`mobile/tool/android-dev.ps1 prepare` and
//   `start`), runs a phone-size screen (under 600dp wide, so the bottom navigation bar is used),
//   and the app is freshly installed or its data cleared (`adb shell pm clear io.github.asm2025.postit`)
//   so the first-launch server screen shows.
// - English UI. The test answers the Android notification permission request through a mocked
//   local-notifications channel, so no native permission dialog opens.
// - Two manual sign-ins in the browser/custom tab: first as `admin@postit.com`, then, after sign
//   out, as `member@postit.com`. The test waits up to three minutes for each.
//
// Run from `mobile/` in PowerShell:
//   flutter test integration_test/d6_publishing_test.dart --flavor development --dart-define-from-file=config/development.json

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:postit/main.dart' as app;
import 'package:postit/ui/screens/home_screen.dart';
import 'package:postit/ui/widgets/workspace_switcher.dart';

const _manualSignInTimeout = Duration(minutes: 3);
const _accountName = 'Owner Mock';

/// Answers the local-notifications plugin as if the user allowed notifications, so the one-time
/// Android permission prompt never blocks the test.
void _mockLocalNotifications() {
  const channel = MethodChannel('dexterous.com/flutter/local_notifications');
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
    switch (call.method) {
      case 'initialize':
        return true;
      case 'areNotificationsEnabled':
        return false;
      case 'requestNotificationsPermission':
        return true;
      case 'getNotificationAppLaunchDetails':
        return null;
      default:
        return null;
    }
  });
}

Future<void> _pumpFor(WidgetTester tester, Duration duration) async {
  final end = DateTime.now().add(duration);
  while (DateTime.now().isBefore(end)) {
    await tester.pump(const Duration(milliseconds: 500));
  }
}

Future<void> _pumpFrames(WidgetTester tester, [int count = 6]) async {
  for (var i = 0; i < count; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<bool> _waitFor(
  WidgetTester tester,
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 20),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(deadline)) {
    if (condition()) return true;
    await tester.pump(const Duration(milliseconds: 250));
  }
  return condition();
}

Future<void> _waitForFinder(
  WidgetTester tester,
  Finder finder, {
  Duration timeout = const Duration(seconds: 20),
  String? reason,
}) async {
  final found = await _waitFor(tester, () => finder.evaluate().isNotEmpty, timeout: timeout);
  expect(found, isTrue, reason: reason ?? 'Timed out waiting for $finder');
}

Future<void> _waitForGone(WidgetTester tester, Finder finder, {Duration timeout = const Duration(seconds: 20)}) async {
  final gone = await _waitFor(tester, () => finder.evaluate().isEmpty, timeout: timeout);
  expect(gone, isTrue, reason: 'Timed out waiting for $finder to close');
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pump(const Duration(milliseconds: 150));
  await tester.tap(finder);
  await tester.pump(const Duration(milliseconds: 250));
}

Finder _navDestination(String label) => find.descendant(of: find.byType(NavigationBar), matching: find.text(label));

Future<void> _tab(WidgetTester tester, String label) async {
  final destination = _navDestination(label);
  await _waitForFinder(tester, destination);
  await tester.tap(destination);
  await _pumpFrames(tester, 8);
}

/// The Home branch's root, even when it last held a nested page (job, queue, history).
Future<void> _homeRoot(WidgetTester tester) async {
  await _tab(tester, 'Home');
  if (find.byType(HomeScreen).evaluate().isEmpty) {
    await tester.tap(_navDestination('Home'));
    await _pumpFrames(tester, 10);
  }
  await _waitForFinder(tester, find.byType(HomeScreen));
}

/// Opens one of Home's quick links. They sit below the checklist, Up next, and Needs you, and the
/// list builds only what is near the screen, so scroll until the link exists.
Future<void> _openHomeLink(WidgetTester tester, String name) async {
  await _homeRoot(tester);
  final link = find.byKey(ValueKey('home-link-$name'));
  await tester.scrollUntilVisible(
    link,
    200,
    scrollable: find.descendant(of: find.byType(HomeScreen), matching: find.byType(Scrollable)).first,
  );
  await _tap(tester, link);
}

/// The Profile branch's root, even when it last held Delegations or Accounts.
Future<void> _profileRoot(WidgetTester tester) async {
  await _tab(tester, 'Profile');
  if (find.text('Sign out').evaluate().isEmpty) {
    await tester.tap(_navDestination('Profile'));
    await _pumpFrames(tester, 10);
  }
  await _waitForFinder(tester, find.text('Sign out'));
}

/// The New tab's root (the drafts list), even when the branch kept a composer open. A dirty
/// composer is discarded only if the leave guard asks.
Future<void> _openDrafts(WidgetTester tester) async {
  await _tab(tester, 'New');
  if (find.byKey(const ValueKey('drafts-new-post')).evaluate().isEmpty) {
    await tester.tap(_navDestination('New'));
    await _pumpFrames(tester, 6);
    if (find.text('Discard unsaved changes?').evaluate().isNotEmpty) {
      await _tap(tester, find.byKey(const ValueKey('dialog-confirm')));
    }
    await _pumpFrames(tester, 8);
  }
  await _waitForFinder(tester, find.byKey(const ValueKey('drafts-new-post')));
}

/// Signs in through Zitadel, where a person enters [email]'s credentials in the browser, then
/// finishes or skips first-run setup when it appears.
Future<void> _signIn(WidgetTester tester, {required String email}) async {
  await _waitForFinder(tester, find.text('Sign in'));
  await _tap(tester, find.text('Sign in'));
  final shellOrSetup = await _waitFor(
    tester,
    () =>
        find.text('Profile').evaluate().isNotEmpty ||
        find.byKey(const ValueKey('setup-skip-all')).evaluate().isNotEmpty,
    timeout: _manualSignInTimeout,
  );
  expect(shellOrSetup, isTrue, reason: 'Sign in as $email in the browser within 3 minutes.');
  if (find.byKey(const ValueKey('setup-skip-all')).evaluate().isNotEmpty) {
    await _tap(tester, find.byKey(const ValueKey('setup-skip-all')));
  }
  await _waitForFinder(tester, find.text('Profile'), timeout: const Duration(seconds: 30));
  await _pumpFrames(tester, 10);
}

Future<void> _signOut(WidgetTester tester) async {
  await _profileRoot(tester);
  await _tap(tester, find.text('Sign out'));
  await _waitForFinder(tester, find.text('Sign in'), timeout: const Duration(seconds: 30));
}

/// Grants [email] publish access on all accounts, unless that grant is already listed.
Future<void> _grantPublish(WidgetTester tester, String email) async {
  await _profileRoot(tester);
  await _tap(tester, find.text('Delegations'));
  await _waitForFinder(tester, find.byKey(const ValueKey('give-access')));
  await _pumpFrames(tester, 6);
  if (find.textContaining('Publish · All accounts').evaluate().isNotEmpty) return;
  await _tap(tester, find.byKey(const ValueKey('give-access')));
  await _waitForFinder(tester, find.byKey(const ValueKey('delegation-email')));
  await tester.enterText(find.byKey(const ValueKey('delegation-email')), email);
  await tester.pump(const Duration(milliseconds: 200));
  final found = await _waitFor(
    tester,
    () => find.textContaining('Found:').evaluate().isNotEmpty,
    timeout: const Duration(seconds: 15),
  );
  expect(found, isTrue, reason: 'No postit user was found for $email');
  await _tap(tester, find.byKey(const ValueKey('grant-level')));
  await _tap(tester, find.text('Publish').last);
  await _tap(tester, find.byKey(const ValueKey('delegation-submit')));
  await _waitForGone(tester, find.byKey(const ValueKey('delegation-submit')));
  await _waitForFinder(tester, find.textContaining('Publish · All accounts'));
}

Future<void> _enterSchemaField(WidgetTester tester, String name, String value) async {
  final field = find.descendant(of: find.byKey(ValueKey('schema-input-$name')), matching: find.byType(TextField));
  await tester.ensureVisible(field);
  await tester.pump(const Duration(milliseconds: 150));
  await tester.enterText(field, value);
  await tester.pump(const Duration(milliseconds: 150));
}

/// Connects the credentials-based mock platform and confirms the discovered account.
Future<void> _connectMockAccount(WidgetTester tester, String accountName) async {
  await _profileRoot(tester);
  await _tap(tester, find.text('Accounts'));
  await _waitForFinder(tester, find.byKey(const ValueKey('accounts-connect')));
  await _tap(tester, find.byKey(const ValueKey('accounts-connect')));
  await _waitForFinder(tester, find.text('Mock'));
  final mockCard = find.ancestor(of: find.text('Mock'), matching: find.byType(Card));
  await _tap(tester, find.descendant(of: mockCard, matching: find.byType(FilledButton)));
  await _waitForFinder(tester, find.byKey(const ValueKey('connect-check')));
  await _enterSchemaField(tester, 'account_name', accountName);
  await _enterSchemaField(tester, 'token', 'ok');
  await _tap(tester, find.byKey(const ValueKey('connect-check')));
  await _waitForFinder(tester, find.byKey(const ValueKey('connect-confirm')));
  await _tap(tester, find.byKey(const ValueKey('connect-confirm')));
  await _waitForFinder(tester, find.byKey(const ValueKey('connect-done')));
  await _tap(tester, find.byKey(const ValueKey('connect-done')));
  await _waitForFinder(tester, find.text(accountName));
}

/// Opens the composer from the New tab, writes [text], and picks [accountName].
Future<void> _composeNew(WidgetTester tester, {required String text, required String accountName}) async {
  await _openDrafts(tester);
  await _tap(tester, find.byKey(const ValueKey('drafts-new-post')));
  await _waitForFinder(tester, find.byKey(const ValueKey('composer-text')));
  await _waitForFinder(tester, find.byKey(const ValueKey('composer-choose-targets')));
  await tester.enterText(find.byKey(const ValueKey('composer-text')), text);
  await tester.pump(const Duration(milliseconds: 200));
  await _tap(tester, find.byKey(const ValueKey('composer-choose-targets')));
  await _waitForFinder(tester, find.byKey(const ValueKey('target-picker-done')));
  await _pumpFrames(tester, 8);
  final account = find.ancestor(of: find.text(accountName), matching: find.byType(CheckboxListTile));
  await _waitForFinder(tester, account);
  await _tap(tester, account);
  await _tap(tester, find.byKey(const ValueKey('target-picker-done')));
  await _waitForFinder(tester, find.byKey(const ValueKey('composer-publish')));
}

Future<void> _saveDraft(WidgetTester tester) async {
  await _tap(tester, find.byKey(const ValueKey('composer-save')));
  await _waitForFinder(tester, find.text('Edit post'), timeout: const Duration(seconds: 20));
  final saved = await _waitFor(tester, () {
    final finder = find.byKey(const ValueKey('composer-save'));
    return finder.evaluate().isNotEmpty && tester.widget<FilledButton>(finder).onPressed == null;
  }, timeout: const Duration(seconds: 20));
  expect(saved, isTrue, reason: 'The draft did not finish saving.');
}

Future<void> _openPublishSheet(WidgetTester tester) async {
  await _tap(tester, find.byKey(const ValueKey('composer-publish')));
  await _waitForFinder(tester, find.byKey(const ValueKey('publish-submit')));
}

Future<void> _waitForPublishReady(WidgetTester tester) async {
  final ready = await _waitFor(tester, () {
    final finder = find.byKey(const ValueKey('publish-submit'));
    return finder.evaluate().isNotEmpty && tester.widget<FilledButton>(finder).onPressed != null;
  }, timeout: const Duration(seconds: 20));
  // The sheet's own texts name the picked time and any validation message.
  final shown = [
    for (final text in tester.widgetList<Text>(
      find.descendant(of: find.byType(BottomSheet), matching: find.byType(Text)),
    ))
      text.data ?? text.textSpan?.toPlainText() ?? '',
  ].join(' | ');
  expect(ready, isTrue, reason: 'The publish sheet did not allow publishing. It shows: $shown');
}

Future<void> _dryRun(WidgetTester tester) async {
  await _openPublishSheet(tester);
  // The test-run switch starts off for an owner; turn it on so nothing is posted.
  await _tap(tester, find.byKey(const ValueKey('publish-dry-run')));
  await _waitForPublishReady(tester);
  await _tap(tester, find.byKey(const ValueKey('publish-submit')));
  await _waitForGone(tester, find.byKey(const ValueKey('publish-submit')));
  await _waitForFinder(tester, find.byKey(const ValueKey('composer-status-notice')));
  expect(find.textContaining('Test run'), findsWidgets);
}

/// Opens the job from the composer's status notice, checks that it was a test run, and returns to
/// the saved post through the drafts list.
Future<void> _openStatusJobAndReturn(WidgetTester tester, String text) async {
  await _tap(tester, find.byKey(const ValueKey('composer-status-job-link')));
  await _waitForFinder(tester, find.text('Publish job'));
  await _waitForFinder(tester, find.text('Test run'));
  await _openDrafts(tester);
  // `.first` throws on an empty finder, so wait for the list before narrowing to one card.
  final card = find.textContaining(text);
  await _waitForFinder(tester, card);
  await _tap(tester, card.first);
  await _waitForFinder(tester, find.byKey(const ValueKey('composer-publish')));
}

/// The next whole minute after [lead] from now, in the device's local time.
DateTime _nextSlot(Duration lead) {
  final target = DateTime.now().add(lead);
  return DateTime(target.year, target.month, target.day, target.hour, target.minute);
}

String _ymd(DateTime day) {
  String two(int value) => value.toString().padLeft(2, '0');
  return '${day.year.toString().padLeft(4, '0')}-${two(day.month)}-${two(day.day)}';
}

/// Picks [when] in the date and time pickers of [ScheduleInputWidget].
Future<void> _pickSchedule(WidgetTester tester, DateTime when) async {
  final now = DateTime.now();
  await _tap(tester, find.byKey(const ValueKey('schedule-date')));
  final dialogOk = find.descendant(of: find.byType(Dialog), matching: find.text('OK'));
  await _waitForFinder(tester, dialogOk);
  if (when.year != now.year || when.month != now.month) {
    final nextMonth = find.byTooltip('Next month');
    if (nextMonth.evaluate().isNotEmpty) {
      await tester.tap(nextMonth);
      await _pumpFrames(tester, 4);
    }
  }
  final sameDay = _ymd(when) == _ymd(now);
  if (!sameDay) {
    final dialogContext = tester.element(find.byType(Dialog));
    final fullDate = MaterialLocalizations.of(dialogContext).formatFullDate(when);
    final day = find.descendant(
      of: find.byType(Dialog),
      matching: find.byWidgetPredicate(
        (widget) => widget is Semantics && widget.properties.label == '${when.day}, $fullDate',
      ),
    );
    await _waitForFinder(tester, day, reason: 'Day ${when.day} in the date picker');
    await _tap(tester, day);
  }
  await _tap(tester, dialogOk);
  await _waitForGone(tester, find.byType(Dialog));

  await _tap(tester, find.byKey(const ValueKey('schedule-time')));
  await _waitForFinder(tester, dialogOk);
  // On a 12-hour device the picker shows AM/PM, keeps the period it opened with, and rejects hours
  // above 12. Choose the period first, because the typed hour is read against it.
  final localizations = MaterialLocalizations.of(tester.element(find.byType(Dialog)));
  final period = find.descendant(
    of: find.byType(Dialog),
    matching: find.text(
      when.hour < 12 ? localizations.anteMeridiemAbbreviation : localizations.postMeridiemAbbreviation,
    ),
  );
  var hour = when.hour;
  if (period.evaluate().isNotEmpty) {
    await _tap(tester, period);
    hour = TimeOfDay.fromDateTime(when).hourOfPeriod;
  }
  final fields = find.descendant(of: find.byType(Dialog), matching: find.byType(TextField));
  // The time picker opens in input mode: hour first, then minute.
  await tester.enterText(fields.at(0), hour.toString().padLeft(2, '0'));
  await tester.enterText(fields.at(1), when.minute.toString().padLeft(2, '0'));
  await tester.pump(const Duration(milliseconds: 200));
  await _tap(tester, dialogOk);
  await _waitForGone(tester, find.byType(Dialog));
}

/// Schedules the open post live at [when], ticking the explicit live-publish confirmation.
Future<void> _scheduleLive(WidgetTester tester, DateTime when) async {
  await _openPublishSheet(tester);
  await _tap(tester, find.text('Later'));
  await _waitForFinder(tester, find.byKey(const ValueKey('schedule-date')));
  await _pickSchedule(tester, when);
  // A live publish needs the explicit confirmation tick before the submit button enables.
  await _tap(tester, find.byKey(const ValueKey('publish-confirm')));
  await _waitForPublishReady(tester);
  await _tap(tester, find.byKey(const ValueKey('publish-submit')));
  await _waitForGone(tester, find.byKey(const ValueKey('publish-submit')));
  await _waitForFinder(tester, find.byKey(const ValueKey('composer-status-notice')));
  expect(find.textContaining('Scheduled for'), findsWidgets);
}

Future<void> _verifyOnCalendar(WidgetTester tester, String text, DateTime when) async {
  await _tab(tester, 'Calendar');
  await _waitForFinder(tester, find.byKey(const ValueKey('calendar-list')));
  await _waitForFinder(tester, find.textContaining(text), timeout: const Duration(seconds: 30));

  // Month view: select the scheduled day so the day's list shows the post.
  await _tap(tester, find.byKey(const ValueKey('calendar-view-month')));
  await _waitForFinder(tester, find.byKey(const ValueKey('calendar-month-grid')));
  await _pumpFrames(tester, 8);
  final now = DateTime.now();
  final shiftedMonth = when.year != now.year || when.month != now.month;
  if (shiftedMonth) {
    // A slot just after midnight can fall in next month; step the month grid forward.
    await _tap(tester, find.byKey(const ValueKey('calendar-next')));
    await _pumpFrames(tester, 8);
  }
  final dayCell = find.byKey(ValueKey('calendar-grid-day-${_ymd(when)}'));
  await _waitForFinder(tester, dayCell);
  await _tap(tester, dayCell);
  await _waitForFinder(tester, find.byKey(const ValueKey('calendar-selected-list')));
  await _waitForFinder(
    tester,
    find.descendant(of: find.byKey(const ValueKey('calendar-selected-list')), matching: find.textContaining(text)),
  );

  if (shiftedMonth) {
    await _tap(tester, find.byKey(const ValueKey('calendar-today')));
    await _pumpFrames(tester, 6);
  }
  await _tap(tester, find.byKey(const ValueKey('calendar-view-agenda')));
  await _waitForFinder(tester, find.byKey(const ValueKey('calendar-list')));
}

Future<void> _moveScheduledPost(WidgetTester tester, String text, DateTime when) async {
  await _tab(tester, 'Calendar');
  await _waitForFinder(tester, find.byKey(const ValueKey('calendar-list')));
  final card = find.textContaining(text);
  await _waitForFinder(tester, card, timeout: const Duration(seconds: 30));
  await _tap(tester, card.first);
  await _waitForFinder(tester, find.byKey(const ValueKey('calendar-move-to')));
  await _tap(tester, find.byKey(const ValueKey('calendar-move-to')));
  await _waitForFinder(tester, find.byKey(const ValueKey('reschedule-submit')));
  await _pickSchedule(tester, when);
  final ready = await _waitFor(tester, () {
    final finder = find.byKey(const ValueKey('reschedule-submit'));
    return finder.evaluate().isNotEmpty && tester.widget<FilledButton>(finder).onPressed != null;
  }, timeout: const Duration(seconds: 15));
  expect(ready, isTrue, reason: 'The reschedule sheet did not accept the new time.');
  await _tap(tester, find.byKey(const ValueKey('reschedule-submit')));
  await _waitForGone(tester, find.byKey(const ValueKey('reschedule-submit')));
  await _waitForFinder(tester, find.byKey(const ValueKey('calendar-lines')));
}

Future<void> _waitForPublished(WidgetTester tester, String text, DateTime scheduledAt) async {
  await _pumpFor(tester, const Duration(seconds: 10));
  while (DateTime.now().isBefore(scheduledAt)) {
    await tester.pump(const Duration(seconds: 1));
  }
  final deadline = DateTime.now().add(const Duration(minutes: 5));
  while (DateTime.now().isBefore(deadline)) {
    await _openHomeLink(tester, 'history');
    await _waitForFinder(tester, find.textContaining('Posts that have gone out'));
    await _pumpFrames(tester, 10);
    // The dry run of the same post is also listed as Published, so only a live row counts.
    final rows = find.ancestor(of: find.textContaining(text), matching: find.byType(Card));
    for (var i = 0; i < rows.evaluate().length; i++) {
      bool shows(String label) => find.descendant(of: rows.at(i), matching: find.text(label)).evaluate().isNotEmpty;
      if (shows('Published') && !shows('Test run')) return;
    }
    await _pumpFor(tester, const Duration(seconds: 5));
  }
  fail('The post did not appear as Published in History within 5 minutes.');
}

Future<void> _verifyAlertPosted(WidgetTester tester, String accountName) async {
  await _tab(tester, 'Alerts');
  await _waitForFinder(tester, find.textContaining('Post published'), timeout: const Duration(seconds: 30));
  expect(find.text(accountName), findsWidgets);
}

Future<void> _switchToDelegatedWorkspace(WidgetTester tester) async {
  await _homeRoot(tester);
  // The switcher is an empty box until the workspaces load and there is one to switch to.
  final dropdown = find.descendant(of: find.byType(WorkspaceSwitcher), matching: find.byType(DropdownButton<String>));
  await _waitForFinder(tester, dropdown);
  await _tap(tester, dropdown);
  final option = find.textContaining('Can publish');
  await _waitForFinder(tester, option);
  await _tap(tester, option.last);
  await _waitForFinder(tester, find.textContaining('You are working in'));
  await _pumpFrames(tester, 10);
}

Future<void> _verifyInQueueAndCalendar(WidgetTester tester, String text) async {
  await _openHomeLink(tester, 'queue');
  await _waitForFinder(tester, find.textContaining('Posts that are waiting'));
  await _waitForFinder(tester, find.textContaining(text), timeout: const Duration(seconds: 30));

  await _tab(tester, 'Calendar');
  await _waitForFinder(tester, find.byKey(const ValueKey('calendar-list')));
  await _waitForFinder(tester, find.textContaining(text), timeout: const Duration(seconds: 30));
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('owner and publish delegate publish to the mock platform end to end', (tester) async {
    _mockLocalNotifications();
    final stamp = DateTime.now().millisecondsSinceEpoch % 100000;
    final ownerText = 'Owner flow $stamp';
    final memberText = 'Member flow $stamp';

    unawaited(app.main());
    await _waitForFinder(tester, find.text('Continue'), timeout: const Duration(seconds: 60));
    await _tap(tester, find.text('Continue'));
    await _waitForFinder(tester, find.text('Sign in'), timeout: const Duration(seconds: 60));
    await _signIn(tester, email: 'admin@postit.com');

    // 1. Give the member publish access on every account (unless it is already there).
    await _grantPublish(tester, 'member@postit.com');

    // 2. Connect the mock platform with pasted credentials and confirm the account.
    await _connectMockAccount(tester, _accountName);
    expect(find.text(_accountName), findsWidgets);

    // 3. Compose, dry run, then schedule live and walk the calendar.
    await _composeNew(tester, text: ownerText, accountName: _accountName);
    await _saveDraft(tester);
    await _dryRun(tester);
    await _openStatusJobAndReturn(tester, ownerText);

    // Schedule far enough ahead to walk the calendar, then move the post closer so the run does not
    // wait long for it to go out.
    final firstSlot = _nextSlot(const Duration(minutes: 30));
    await _scheduleLive(tester, firstSlot);
    await _verifyOnCalendar(tester, ownerText, firstSlot);

    final movedSlot = _nextSlot(const Duration(minutes: 4));
    await _moveScheduledPost(tester, ownerText, movedSlot);
    await _waitForPublished(tester, ownerText, movedSlot);
    await _verifyAlertPosted(tester, _accountName);

    // 4. Sign in as the publish delegate, switch to the owner's workspace, and schedule a post.
    await _signOut(tester);
    await _signIn(tester, email: 'member@postit.com');
    await _switchToDelegatedWorkspace(tester);
    await _composeNew(tester, text: memberText, accountName: _accountName);
    await _saveDraft(tester);
    await _scheduleLive(tester, _nextSlot(const Duration(minutes: 30)));
    await _verifyInQueueAndCalendar(tester, memberText);
  });
}
