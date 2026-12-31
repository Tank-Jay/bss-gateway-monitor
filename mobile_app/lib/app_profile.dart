// ══════════════════════════════════════════════════════════════
//  app_profile.dart - which app this build is
//
//  Two apps ship from this code:
//    Administrator    mobile_app/        all sections in use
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

  /// Mesh Station Data is off in every app for now. The page is kept in
  /// main.dart and mesh.dart: set showMesh to true to bring it back. Git tag
  /// backup-mesh-station-data is the last version that showed it.
  final bool showMesh, showTest;

  /// False opens the app straight on the sections, with no sign out.
  final bool requireLogin;

  /// Start of this app's APK file name on GitHub. All apps are released from
  /// one repo, so this is what stops one app offering another app's APK. Must
  /// match the "Rename APK" step of the app's workflow.
  final String apkPrefix;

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
    required this.apkPrefix,
  });

  static const administrator = AppProfile._(
    name: 'BSS Gateway Monitor',
    shortName: 'BSS Gateway',
    loginTitle: 'GATEWAY MONITOR',
    userName: 'Jaytank',
    userInitials: 'JT',
    role: 'Administrator',
    showMesh: false,
    showTest: true,
    requireLogin: true,
    apkPrefix: 'bss-gateway-monitor-',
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
    apkPrefix: 'user-service-',
  );

  /// Set once, before runApp.
  static AppProfile current = administrator;
}
