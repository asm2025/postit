import 'package:postit/api/exports.dart';
import 'package:postit/data/http/api_call.dart';

/// The workspaces the signed-in user can act in (`GET /me/workspaces`).
class WorkspacesRepository {
  WorkspacesRepository(this._api);
  final MeClient _api;

  Future<List<WorkspaceDto>> list() => apiCall(_api.workspaces);
}
