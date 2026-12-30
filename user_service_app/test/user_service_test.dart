import 'package:bss_gateway_monitor/app_profile.dart';
import 'package:bss_gateway_monitor/main.dart';
import 'package:bss_gateway_monitor/sections.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    AppProfile.current = AppProfile.userService;
  });

  testWidgets('opens on the sections with no login', (tester) async {
    await tester.pumpWidget(const BssApp());
    await tester.pump();
    expect(find.byType(LoginScreen), findsNothing);
    expect(find.byType(SectionScreen), findsOneWidget);
    expect(find.byTooltip('Sign out'), findsNothing);
  });

  testWidgets('only the three station manager sections', (tester) async {
    // Tall enough that the list builds every card.
    tester.view.physicalSize = const Size(1200, 6000);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const MaterialApp(home: SectionScreen()));
    expect(find.text('User Service'), findsOneWidget);
    expect(find.text('One Station Data'), findsOneWidget);
    expect(find.text('One Station Server'), findsOneWidget);
    expect(find.text('Update Firmware'), findsOneWidget);
    expect(find.text('Mesh Station Data'), findsNothing);
    expect(find.text('Station Test'), findsNothing);
    expect(find.byIcon(Icons.chevron_right), findsNWidgets(3));
  });

  testWidgets('station screen does not show the administrator name',
      (tester) async {
    await tester.pumpWidget(const MaterialApp(home: HomeScreen()));
    await tester.pump();
    await tester.tap(find.text('Profile'));
    await tester.pump();
    expect(find.text('Station Manager'), findsOneWidget);
    expect(find.text('Administrator'), findsNothing);
    expect(find.text('Jaytank'), findsNothing);
    expect(find.textContaining('SIGN OUT'), findsNothing);
  });

  test('never offers the Administrator APK as an update', () async {
    expect(await UpdateChecker.check(), isNull);
    expect(AppProfile.userService.checkForUpdates, isFalse);
  });
}
