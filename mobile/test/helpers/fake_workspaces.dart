import 'package:postit/api/exports.dart';

Map<String, Object?> _ownerJson(String id, {String name = 'Ada', String? email, String status = 'active'}) => {
  'id': id,
  'display_name': name,
  'email': ?email,
  'status': status,
};

WorkspaceDto ownWorkspace({String ownerId = 'u1', String name = 'Ada'}) =>
    WorkspaceDto.fromJson({'own': true, 'owner': _ownerJson(ownerId, name: name)});

WorkspaceDto delegatedWorkspace(
  String ownerId, {
  String name = 'Ada',
  String? email,
  String level = 'view',
  bool allAccounts = true,
  List<String>? accountIds,
  String? delegationId = 'd1',
}) => WorkspaceDto.fromJson({
  'own': false,
  'owner': _ownerJson(ownerId, name: name, email: email),
  'level': level,
  'delegation_id': ?delegationId,
  'all_accounts': allAccounts,
  'account_ids': ?accountIds,
});
