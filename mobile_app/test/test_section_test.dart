import 'package:bss_gateway_monitor/main.dart';
import 'package:bss_gateway_monitor/sections.dart';
import 'package:bss_gateway_monitor/test_tab.dart';
import 'package:bss_gateway_monitor/testkit.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  Future<void> openTest(WidgetTester tester) async {
    await tester.pumpWidget(const MaterialApp(home: SectionScreen()));
    await tester.scrollUntilVisible(find.text('Station Test'), 200);
    await tester.ensureVisible(find.text('Station Test'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Station Test'));
    await tester.pumpAndSettle();
  }

  testWidgets('the section card opens the test page with its own CONNECT',
      (tester) async {
    await openTest(tester);
    expect(find.byType(TestScreen), findsOneWidget);
    expect(find.text('CONNECT'), findsOneWidget);
    expect(find.text('HEALTH AND MASTER CHECK'), findsOneWidget);

    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.byType(TestScreen), findsNothing);
  });

  testWidgets('leaving during a soak asks first', (tester) async {
    await openTest(tester);
    final BleService ble = tester.widget<TestTab>(find.byType(TestTab)).ble;
    ble.soak.start(LinkMonitor(), const Duration(minutes: 30));
    await tester.pump();

    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.text('KEEP TESTING'));
    await tester.pumpAndSettle();
    expect(find.byType(TestScreen), findsOneWidget);
    expect(ble.soak.running, isTrue);

    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.text('STOP AND LEAVE'));
    await tester.pumpAndSettle();
    expect(find.byType(TestScreen), findsNothing);
    expect(ble.soak.running, isFalse);
  });

  testWidgets('the Administrator sections, without Mesh Station Data',
      (tester) async {
    // Tall enough that the list builds every card.
    tester.view.physicalSize = const Size(1200, 6000);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const MaterialApp(home: SectionScreen()));
    for (final s in [
      'One Station Data',
      'One Station Server',
      'Station Test',
      'Update Firmware',
    ]) {
      expect(find.text(s), findsOneWidget);
    }
    expect(find.textContaining(RegExp('mesh', caseSensitive: false)),
        findsNothing);
  });

  testWidgets('the Administrator app still opens on the login',
      (tester) async {
    await tester.pumpWidget(const BssApp());
    await tester.pump();
    expect(find.byType(LoginScreen), findsOneWidget);
  });

  testWidgets('One Station Data no longer has a Test tab', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: HomeScreen()));
    await tester.pump();
    final bar = tester
        .widget<BottomNavigationBar>(find.byType(BottomNavigationBar));
    expect(bar.items.map((i) => i.label),
        ['Dashboard', 'Pods', 'Faults', 'Profile']);
  });
}
