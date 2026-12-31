import 'package:postit/api/exports.dart';
import 'package:postit/data/http/etag.dart';
import 'package:postit/data/repositories/contacts_repository.dart';

ContactDto fakeContact(
  String id, {
  String email = 'ada@example.com',
  String status = 'subscribed',
  String? firstName = 'Ada',
  String? lastName = 'Lovelace',
  String? locale = 'en-US',
  List<String> tags = const ['vip'],
  Map<String, Object?> fields = const {},
}) => ContactDto.fromJson({
  'id': id,
  'email': email,
  'first_name': firstName,
  'last_name': lastName,
  'locale': locale,
  'status': status,
  'status_changed_at': '2030-01-01T00:00:00Z',
  'tags': tags,
  'fields': fields,
  'consent_source': 'signup form',
  'consent_at': '2030-01-01T00:00:00Z',
  'created_at': '2030-01-01T00:00:00Z',
  'updated_at': '2030-01-02T00:00:00Z',
});

ContactListDto fakeContactList(String id, {String name = 'Newsletter', int members = 0}) => ContactListDto.fromJson({
  'id': id,
  'name': name,
  'members': members,
  'created_at': '2030-01-01T00:00:00Z',
  'updated_at': '2030-01-02T00:00:00Z',
});

SuppressionDto fakeSuppression(String id, {String reason = 'bounced'}) => SuppressionDto.fromJson({
  'id': id,
  'reason': reason,
  'email': 'bounce@example.com',
  'contact_id': 'c2',
  'at': '2030-02-01T00:00:00Z',
});

class FakeContactsRepository implements ContactsRepository {
  FakeContactsRepository({
    List<ContactDto>? contacts,
    List<ContactListDto>? lists,
    List<SuppressionDto>? suppressions,
    Map<String, List<String>>? members,
  }) : contacts = [...?contacts],
       lists = [...?lists],
       suppressions = [...?suppressions],
       members = {
         for (final entry in (members ?? const <String, List<String>>{}).entries) entry.key: [...entry.value],
       };

  final List<ContactDto> contacts;
  final List<ContactListDto> lists;
  final List<SuppressionDto> suppressions;
  final Map<String, List<String>> members;

  final listCalls = <({String? q, String? listId, String? tag, ContactStatusDto? status, int page, int pageSize})>[];
  final getCalls = <String>[];
  final listsOfCalls = <String>[];
  final listContactListsCalls = <({int page, int pageSize})>[];
  final listSuppressionsCalls = <({int page, int pageSize})>[];
  final addedMembers = <String>[];
  final removedMembers = <String>[];

  @override
  Future<PageContactDto> list({
    String? listId,
    String? tag,
    ContactStatusDto? status,
    String? q,
    int page = 1,
    int pageSize = 20,
  }) async {
    listCalls.add((q: q, listId: listId, tag: tag, status: status, page: page, pageSize: pageSize));
    final start = (page - 1) * pageSize;
    return PageContactDto(
      data: contacts.skip(start).take(pageSize).toList(),
      page: page,
      pageSize: pageSize,
      total: contacts.length,
    );
  }

  @override
  Future<ContactDto> get(String id) async {
    getCalls.add(id);
    return contacts.firstWhere((c) => c.id == id);
  }

  @override
  Future<List<ContactListDto>> listsOf(String id) async {
    listsOfCalls.add(id);
    return [
      for (final list in lists)
        if ((members[list.id] ?? const []).contains(id)) list,
    ];
  }

  @override
  Future<ContactDto> create(CreateContactRequest body) async {
    final contact = fakeContact('c${contacts.length + 1}', email: body.email);
    contacts.add(contact);
    return contact;
  }

  @override
  Future<ContactDto> update(
    String id, {
    PatchField<String> firstName = const PatchField<String>.keep(),
    PatchField<String> lastName = const PatchField<String>.keep(),
    PatchField<String> locale = const PatchField<String>.keep(),
    String? consentSource,
    DateTime? consentAt,
    ContactStatusDto? status,
    List<String>? tags,
    Map<String, Object?>? fields,
  }) async {
    return contacts.firstWhere((c) => c.id == id);
  }

  @override
  Future<void> delete(String id) async {
    contacts.removeWhere((c) => c.id == id);
  }

  @override
  Future<PageContactListDto> listContactLists({int page = 1, int pageSize = 20}) async {
    listContactListsCalls.add((page: page, pageSize: pageSize));
    final start = (page - 1) * pageSize;
    return PageContactListDto(
      data: lists.skip(start).take(pageSize).toList(),
      page: page,
      pageSize: pageSize,
      total: lists.length,
    );
  }

  @override
  Future<List<ContactListDto>> allContactLists() async {
    final all = await listContactLists(page: 1, pageSize: 100);
    return all.data;
  }

  @override
  Future<ContactListDto> createList(String name) async {
    final list = fakeContactList('l${lists.length + 1}', name: name);
    lists.add(list);
    return list;
  }

  @override
  Future<ContactListDto> renameList(String id, String name) async {
    return lists.firstWhere((l) => l.id == id);
  }

  @override
  Future<void> deleteList(String id) async {
    lists.removeWhere((l) => l.id == id);
  }

  @override
  Future<void> addMember(String listId, String contactId) async {
    addedMembers.add('$listId:$contactId');
    (members[listId] ??= []).add(contactId);
  }

  @override
  Future<void> removeMember(String listId, String contactId) async {
    removedMembers.add('$listId:$contactId');
    members[listId]?.remove(contactId);
  }

  @override
  Future<PageSuppressionDto> listSuppressions({int page = 1, int pageSize = 20}) async {
    listSuppressionsCalls.add((page: page, pageSize: pageSize));
    final start = (page - 1) * pageSize;
    return PageSuppressionDto(
      data: suppressions.skip(start).take(pageSize).toList(),
      page: page,
      pageSize: pageSize,
      total: suppressions.length,
    );
  }

  @override
  Future<void> deleteSuppression(String id) async {
    suppressions.removeWhere((s) => s.id == id);
  }
}
