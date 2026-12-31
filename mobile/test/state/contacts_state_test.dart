import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/state/contacts.dart';
import 'package:postit/state/workspace.dart';

import '../helpers/fake_contacts.dart';
import '../helpers/fake_workspaces.dart';

FakeContactsRepository _repo({int contacts = 1}) => FakeContactsRepository(
  contacts: [for (var i = 0; i < contacts; i++) fakeContact('c${i + 1}')],
  lists: [fakeContactList('l1')],
  suppressions: [fakeSuppression('s1')],
);

void main() {
  test('ContactsQuery compares by value', () {
    const a = ContactsQuery(q: 'ada', listId: 'l1', tag: 'vip', status: ContactStatusDto.subscribed);
    const b = ContactsQuery(q: 'ada', listId: 'l1', tag: 'vip', status: ContactStatusDto.subscribed);
    const c = ContactsQuery(q: 'ada', listId: 'l1', tag: 'vip', status: ContactStatusDto.bounced);
    expect(a, b);
    expect(a.hashCode, b.hashCode);
    expect(a, isNot(c));
  });

  test('contactsListProvider appends pages and refreshes', () async {
    final repo = _repo(contacts: 25);
    final c = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        contactsRepositoryProvider.overrideWithValue(repo),
        workspacesProvider.overrideWith((ref) async => [ownWorkspace()]),
      ],
    );
    addTearDown(c.dispose);
    final sub = c.listen(contactsListProvider(const ContactsQuery()), (_, _) {});
    addTearDown(sub.close);

    final first = await c.read(contactsListProvider(const ContactsQuery()).future);
    expect(first.items, hasLength(20));
    expect(first.hasMore, isTrue);

    await c.read(contactsListProvider(const ContactsQuery()).notifier).loadMore();
    final all = c.read(contactsListProvider(const ContactsQuery())).value!;
    expect(all.items, hasLength(25));
    expect(all.hasMore, isFalse);
    expect(repo.listCalls.map((call) => call.page), [1, 2]);

    await c.read(contactsListProvider(const ContactsQuery()).notifier).refresh();
    expect(repo.listCalls.map((call) => call.page), [1, 2, 1]);
  });

  test('a workspace switch reloads contacts, lists, and suppressions', () async {
    final repo = _repo();
    final c = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        contactsRepositoryProvider.overrideWithValue(repo),
        workspacesProvider.overrideWith((ref) async => [ownWorkspace(), delegatedWorkspace('A', level: 'edit')]),
      ],
    );
    addTearDown(c.dispose);
    await c.read(workspacesProvider.future);

    final subs = [
      c.listen(contactsListProvider(const ContactsQuery()), (_, _) {}),
      c.listen(contactDetailProvider('c1'), (_, _) {}),
      c.listen(contactListsOfProvider('c1'), (_, _) {}),
      c.listen(contactListsProvider, (_, _) {}),
      c.listen(allContactListsProvider, (_, _) {}),
      c.listen(suppressionsProvider, (_, _) {}),
    ];
    addTearDown(() {
      for (final sub in subs) {
        sub.close();
      }
    });

    await c.read(contactsListProvider(const ContactsQuery()).future);
    await c.read(contactDetailProvider('c1').future);
    await c.read(contactListsOfProvider('c1').future);
    await c.read(contactListsProvider.future);
    await c.read(allContactListsProvider.future);
    await c.read(suppressionsProvider.future);

    expect(repo.listCalls, hasLength(1));
    expect(repo.getCalls, hasLength(1));
    expect(repo.listsOfCalls, hasLength(1));
    expect(repo.listContactListsCalls, hasLength(2));
    expect(repo.listSuppressionsCalls, hasLength(1));

    c.read(activeWorkspaceOwnerIdProvider.notifier).switchTo('A');
    await Future<void>.delayed(Duration.zero);
    await c.read(contactsListProvider(const ContactsQuery()).future);
    await c.read(contactDetailProvider('c1').future);
    await c.read(contactListsOfProvider('c1').future);
    await c.read(contactListsProvider.future);
    await c.read(allContactListsProvider.future);
    await c.read(suppressionsProvider.future);

    expect(repo.listCalls, hasLength(2));
    expect(repo.getCalls, hasLength(2));
    expect(repo.listsOfCalls, hasLength(2));
    expect(repo.listContactListsCalls, hasLength(4));
    expect(repo.listSuppressionsCalls, hasLength(2));
  });

  testWidgets('refreshContacts reloads every watched provider; a deleted contact leaves its own alone', (tester) async {
    final repo = _repo();
    late ProviderContainer container;
    await tester.pumpWidget(
      ProviderScope(
        retry: (_, _) => null,
        overrides: [
          contactsRepositoryProvider.overrideWithValue(repo),
          workspacesProvider.overrideWith((ref) async => [ownWorkspace()]),
        ],
        child: Consumer(
          builder: (context, r, _) {
            container = ProviderScope.containerOf(context, listen: false);
            r.watch(contactsListProvider(const ContactsQuery()));
            r.watch(contactDetailProvider('c1'));
            r.watch(contactListsOfProvider('c1'));
            r.watch(contactListsProvider);
            r.watch(allContactListsProvider);
            r.watch(suppressionsProvider);
            return const SizedBox();
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(repo.listCalls, hasLength(1));
    expect(repo.getCalls, hasLength(1));
    expect(repo.listsOfCalls, hasLength(1));
    expect(repo.listContactListsCalls, hasLength(2));
    expect(repo.listSuppressionsCalls, hasLength(1));

    refreshContacts(container);
    await tester.pumpAndSettle();

    expect(repo.listCalls, hasLength(2));
    expect(repo.getCalls, hasLength(2));
    expect(repo.listsOfCalls, hasLength(2));
    expect(repo.listContactListsCalls, hasLength(4));
    expect(repo.listSuppressionsCalls, hasLength(2));

    refreshContacts(container, contactDeleted: true);
    await tester.pumpAndSettle();

    expect(repo.listCalls, hasLength(3));
    expect(repo.listContactListsCalls, hasLength(6));
    expect(repo.listSuppressionsCalls, hasLength(3));
    expect(repo.getCalls, hasLength(2));
    expect(repo.listsOfCalls, hasLength(2));
  });
}
