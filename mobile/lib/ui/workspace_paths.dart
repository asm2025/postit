/// Pages that stay open when the workspace switches. A detail page or form goes home, so an item
/// of workspace A never loads as "not found" in B.
const _keepOnSwitch = {
  '/home',
  '/calendar',
  '/compose',
  '/alerts',
  '/profile',
  '/profile/accounts',
  '/profile/media',
  '/profile/brand',
  '/profile/campaigns',
  '/profile/target-groups',
  '/profile/delegations',
  '/profile/preferences',
  '/profile/users',
};

bool keepsOnSwitch(String path) => _keepOnSwitch.contains(path);
