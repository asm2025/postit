import 'package:postit/api/exports.dart';
import 'package:postit/data/http/api_call.dart';

/// Named sets of accounts a post can be sent to in one pick.
class TargetGroupsRepository {
  TargetGroupsRepository(this._api);
  final WorkspaceClient _api;

  Future<PageTargetGroupDto> list({int page = 1, int pageSize = 20}) =>
      apiCall(() => _api.listTargetGroups(page: page, pageSize: pageSize));

  Future<TargetGroupDto> create({required String name, List<String>? accountIds}) => apiCall(
    () => _api.createTargetGroup(
      body: TargetGroupRequest(name: name, accountIds: accountIds),
    ),
  );

  Future<TargetGroupDto> replace(String id, {required String name, required List<String> accountIds}) => apiCall(
    () => _api.replaceTargetGroup(
      id: id,
      body: TargetGroupRequest(name: name, accountIds: accountIds),
    ),
  );

  Future<void> delete(String id) => apiCall(() => _api.deleteTargetGroup(id: id));
}
