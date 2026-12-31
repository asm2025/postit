import 'package:dio/dio.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/http/all_pages.dart';
import 'package:postit/data/http/api_call.dart';
import 'package:postit/data/http/etag.dart';

String? _blank(String? value) => value == null || value.isEmpty ? null : value;

/// The active workspace's contacts, contact lists, and suppressions.
class ContactsRepository {
  ContactsRepository(Dio dio) : _dio = dio, _api = ContactsClient(dio);
  final Dio _dio;
  final ContactsClient _api;

  Future<PageContactDto> list({
    String? listId,
    String? tag,
    ContactStatusDto? status,
    String? q,
    int page = 1,
    int pageSize = 20,
  }) => apiCall(
    () => _api.listContacts(
      listId: _blank(listId),
      tag: _blank(tag),
      status: status,
      q: _blank(q),
      page: page,
      pageSize: pageSize,
    ),
  );

  Future<ContactDto> get(String id) => apiCall(() => _api.getContact(id: id));

  Future<List<ContactListDto>> listsOf(String id) => apiCall(() => _api.listListsOfContact(id: id));

  Future<ContactDto> create(CreateContactRequest body) => apiCall(() => _api.createContact(body: body));

  /// Sends only the fields that are set or cleared; `clear` sends an explicit JSON `null` so the
  /// server removes a name or language.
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
  }) => apiCall(() async {
    final body = <String, Object?>{};
    writePatchField(body, 'first_name', firstName);
    writePatchField(body, 'last_name', lastName);
    writePatchField(body, 'locale', locale);
    if (consentSource != null) body['consent_source'] = consentSource;
    if (consentAt != null) body['consent_at'] = consentAt.toUtc().toIso8601String();
    if (status != null) body['status'] = status.toJson();
    if (tags != null) body['tags'] = tags;
    if (fields != null) body['fields'] = fields;
    final response = await _dio.patch<Map<String, dynamic>>(
      '/api/v1/contacts/${Uri.encodeComponent(id)}',
      data: body,
      options: Options(contentType: Headers.jsonContentType),
    );
    return ContactDto.fromJson(response.data!);
  });

  Future<void> delete(String id) => apiCall(() => _api.deleteContact(id: id));

  Future<PageContactListDto> listContactLists({int page = 1, int pageSize = 20}) =>
      apiCall(() => _api.listContactLists(page: page, pageSize: pageSize));

  /// Every contact list, across all pages, for selectors.
  Future<List<ContactListDto>> allContactLists() => apiCall(
    () => allPages((page, pageSize) async {
      final next = await _api.listContactLists(page: page, pageSize: pageSize);
      return (data: next.data, total: next.total);
    }),
  );

  Future<ContactListDto> createList(String name) =>
      apiCall(() => _api.createContactList(body: ContactListRequest(name: name)));

  Future<ContactListDto> renameList(String id, String name) => apiCall(
    () => _api.renameContactList(
      id: id,
      body: ContactListRequest(name: name),
    ),
  );

  Future<void> deleteList(String id) => apiCall(() => _api.deleteContactList(id: id));

  Future<void> addMember(String listId, String contactId) =>
      apiCall(() => _api.addContactListMember(id: listId, contactId: contactId));

  Future<void> removeMember(String listId, String contactId) =>
      apiCall(() => _api.removeContactListMember(id: listId, contactId: contactId));

  Future<PageSuppressionDto> listSuppressions({int page = 1, int pageSize = 20}) =>
      apiCall(() => _api.listSuppressions(page: page, pageSize: pageSize));

  Future<void> deleteSuppression(String id) => apiCall(() => _api.deleteSuppression(id: id));
}
