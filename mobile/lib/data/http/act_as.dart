import 'package:dio/dio.dart';

/// First path segments of routes that act for the signed-in user, never for a workspace.
const _selfSegments = {'me', 'notifications', 'push', 'users', 'admin', 'auth', 'platforms'};

/// Whether a request carries `X-Postit-Act-As` while another user's workspace is active.
/// Matches whole path segments, never a prefix: `me` is not `media`. The server may live under a
/// path of its own, so the API root is looked for anywhere in the path.
bool needsActAs(Uri url) {
  const prefix = '/api/v1/';
  final path = url.path;
  final root = path.indexOf(prefix);
  if (root < 0) return false;
  final parts = path.substring(root + prefix.length).split('/');
  final first = parts.isNotEmpty ? parts[0] : '';
  final second = parts.length > 1 ? parts[1] : '';
  if (_selfSegments.contains(first)) return false;
  if (first == 'delegations' && second == 'received') return false;
  if (first == 'ai' && second == 'presets') return false;
  return true;
}

/// Request `extra` that pins a request to [ownerId]'s workspace (`null` = the user's own),
/// whichever workspace is active when the request leaves.
Map<String, Object?> pinnedWorkspace(String? ownerId) => {ActAsInterceptor._extraKey: ownerId};

/// Pins each request to the workspace it started in, so a token refresh or a 401 retry that
/// outlasts a workspace switch still goes to the original workspace.
class ActAsInterceptor extends Interceptor {
  ActAsInterceptor({required this.owner, required this.onDelegationInvalid});

  final String? Function() owner;
  final void Function() onDelegationInvalid;
  static const _extraKey = 'postit.actAs';

  @override
  void onRequest(RequestOptions options, RequestInterceptorHandler handler) {
    if (!options.extra.containsKey(_extraKey)) {
      options.extra[_extraKey] = needsActAs(options.uri) ? owner() : null;
    }
    final pinnedOwner = options.extra[_extraKey];
    if (pinnedOwner is String && pinnedOwner.isNotEmpty) {
      options.headers['X-Postit-Act-As'] = pinnedOwner;
    } else {
      options.headers.remove('X-Postit-Act-As');
    }
    handler.next(options);
  }

  @override
  void onError(DioException err, ErrorInterceptorHandler handler) {
    final data = err.response?.data;
    final pinnedOwner = err.requestOptions.extra[_extraKey];
    if (err.response?.statusCode == 403 &&
        data is Map &&
        data['code'] == 'delegation_invalid' &&
        pinnedOwner is String &&
        pinnedOwner == owner()) {
      onDelegationInvalid();
    }
    handler.next(err);
  }
}
