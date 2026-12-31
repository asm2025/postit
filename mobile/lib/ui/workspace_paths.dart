/// Pages that stay open when the workspace switches. A detail page or form goes home, so an item
/// of workspace A never loads as "not found" in B.
const _keepOnSwitch = {
  '/home',
  '/home/queue',
  '/home/history',
  '/calendar',
  '/compose',
  '/alerts',
  '/profile',
  '/profile/accounts',
  '/profile/contacts',
  '/profile/contacts/lists',
  '/profile/contacts/suppressions',
  '/profile/media',
  '/profile/brand',
  '/profile/campaigns',
  '/profile/target-groups',
  '/profile/delegations',
  '/profile/preferences',
  '/profile/users',
  '/profile/ai',
};

bool keepsOnSwitch(String path) => _keepOnSwitch.contains(path);

/// Where a workspace switch lands: the same kept page without its `post` or `list` filter, or
/// `/home` for a detail page or form.
String locationAfterSwitch(Uri previous) {
  if (!keepsOnSwitch(previous.path)) return '/home';
  final params = Map<String, String>.from(previous.queryParameters)
    ..remove('post')
    ..remove('list');
  return Uri(path: previous.path, queryParameters: params.isEmpty ? null : params).toString();
}
