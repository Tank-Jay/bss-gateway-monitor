// ══════════════════════════════════════════════════════════════
//  app_profile.dart - which app this build is
//
//  Two apps ship from this code:
//    Administrator    mobile_app/        every section
//    User Service     user_service_app/  for station managers, three sections
//
//  user_service_app is only a name, an Android id and a main() that picks
//  AppProfile.userService. Everything else is shared, so a fix here reaches
//  both apps.
// ══════════════════════════════════════════════════════════════

class AppProfile {
  /// Full name: phone task list, About.
  final String name;

  /// Header on the section and station screens.
  final String shortName;

  /// Line under "BSS" on the login screen, when there is one.
  final String loginTitle;

  /// Name, initials and role on the Profile card.
  final String userName, userInitials, role;

  final bool showMesh, showTest;

  /// False opens the app straight on the sections, with no sign out.
  final bool requireLogin;

  /// The updater reads the newest GitHub release, which is always the
  /// Administrator APK. Any other app must keep this off, or it would offer
  /// its users the Administrator app.
  final bool checkForUpdates;

  const AppProfile._({
    required this.name,
    required this.shortName,
    required this.loginTitle,
    required this.userName,
    required this.userInitials,
    required this.role,
    required this.showMesh,
    required this.showTest,
    required this.requireLogin,
    required this.checkForUpdates,
  });

  static const administrator = AppProfile._(
    name: 'BSS Gateway Monitor',
    shortName: 'BSS Gateway',
    loginTitle: 'GATEWAY MONITOR',
    userName: 'Jaytank',
    userInitials: 'JT',
    role: 'Administrator',
    showMesh: true,
    showTest: true,
    requireLogin: true,
    checkForUpdates: true,
  );

  static const userService = AppProfile._(
    name: 'User Service',
    shortName: 'User Service',
    loginTitle: 'USER SERVICE',
    userName: 'Station Manager',
    userInitials: 'SM',
    role: 'User Service',
    showMesh: false,
    showTest: false,
    requireLogin: false,
    checkForUpdates: false,
  );

  /// Set once, before runApp.
  static AppProfile current = administrator;
}
