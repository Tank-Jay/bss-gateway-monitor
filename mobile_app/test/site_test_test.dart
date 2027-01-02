import 'dart:io';

import 'package:bss_gateway_monitor/health.dart';
import 'package:bss_gateway_monitor/main.dart';
import 'package:bss_gateway_monitor/site_test.dart';
import 'package:bss_gateway_monitor/test_report.dart';
import 'package:bss_gateway_monitor/test_tab.dart';
import 'package:bss_gateway_monitor/testkit.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Same shape as Mqtt_BuildHealthJson() sends today.
StationHealth _h({
  String bitmap = '0x00000000',
  String reset = 'power_on',
  bool master = true,
  int crashed = 0,
  List<int> online = const [1, 1, 1, 1, 1, 1],
  double temp = 30.0,
  double hum = 50,
  int water = 10,
  int waterAlarm = 0,
  int smoke = 300,
  int smokeAlarm = 0,
  int waterFitted = 1,
}) =>
    StationHealth.fromJson(<String, dynamic>{
      'TS': DateTime.now().toUtc().toIso8601String(),
      'station_id': 'TK001',
      'bitmap': bitmap,
      'master': {
        'reset_reason': reset,
        if (master) ...{
          'master_fw': 263,
          'master_reset': 8,
          'master_crashed': crashed,
          'master_brownout': 1,
        },
      },
      'system': {'free_heap': 61880},
      'pod_status': {
        'slaves': 6,
        if (master) 'pods_online': online,
        if (master) 'pods_offline': [for (final o in online) 1 - o],
      },
      if (master)
        'sensor': {
          'dht11_fitted': 1,
          'water_fitted': waterFitted,
          'smoke_fitted': 1,
          'cab_temp_c': temp,
          'cab_humidity': hum,
          if (waterFitted == 1) 'water_raw': water,
          if (waterFitted == 1) 'water_alarm': waterAlarm,
          'smoke_raw': smoke,
          'smoke_alarm': smokeAlarm,
        },
    }, DateTime.now())!;

Map<String, dynamic> _info({String sd = 'yes', String wifi = 'yes', int rssi = -44}) => {
      'station_id': 'TK001',
      'wifi': wifi,
      'wifi_ssid': 'Site',
      'wifi_rssi': rssi,
      'mqtt': 'yes',
      'sd': sd,
    };

CheckStatus _st(List<CheckResult> r, String id) =>
    r.firstWhere((e) => e.id == id).status;

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('station health', () {
    test('a good station passes every check', () {
      final r = stationHealthChecks(_info(), _h());
      expect(r.map((e) => e.status).toSet(), {CheckStatus.pass});
      expect(r, hasLength(7));
    });

    test('each problem is caught by its own check', () {
      expect(_st(stationHealthChecks(_info(sd: 'no'), _h()), 'H3'), CheckStatus.fail);
      expect(_st(stationHealthChecks(_info(wifi: 'no'), _h()), 'H1'), CheckStatus.fail);
      expect(_st(stationHealthChecks(_info(rssi: -82), _h()), 'H1'), CheckStatus.warn);
      expect(_st(stationHealthChecks(_info(), _h(bitmap: '0x00000002')), 'H4'), CheckStatus.fail);
      expect(_st(stationHealthChecks(_info(), _h(bitmap: '0x00000200')), 'H5'), CheckStatus.fail);
      expect(_st(stationHealthChecks(_info(), _h(reset: 'panic')), 'H6'), CheckStatus.warn);
      expect(_st(stationHealthChecks(_info(), _h(bitmap: '0x00000100')), 'H7'), CheckStatus.fail);
    });

    test('nothing received is never a pass', () {
      final r = stationHealthChecks(null, null);
      expect(r.any((e) => e.status == CheckStatus.pass), isFalse);
    });
  });

  group('Master', () {
    List<CheckResult> run(StationHealth h, {bool change = true}) => masterChecks(h,
        sawChange: change, watched: const Duration(seconds: 45), fitted: 6);

    test('live data passes, repeated data only warns', () {
      expect(run(_h()).map((e) => e.status).toSet(), {CheckStatus.pass});
      expect(_st(run(_h(), change: false), 'M1'), CheckStatus.warn);
    });

    test('no valid status, a crash and a missing pod fail', () {
      expect(_st(run(_h(master: false)), 'M1'), CheckStatus.fail);
      expect(_st(run(_h(crashed: 1)), 'M3'), CheckStatus.fail);
      final r = run(_h(online: [1, 1, 0, 1, 1, 1]));
      expect(_st(r, 'M4'), CheckStatus.fail);
      expect(r.last.detail, contains('3'));
    });

    test('a pod above the fitted count is not a fault', () {
      final r = masterChecks(_h(online: [1, 1, 1, 1, 0, 0]),
          sawChange: true, watched: Duration.zero, fitted: 4);
      expect(_st(r, 'M4'), CheckStatus.pass);
    });

    Future<SiteTest> check(List<StationHealth> frames) async {
      final s = SiteTest();
      await s.onStation('TK001', '1.0');
      var i = 0;
      late StationHealth now;
      await s.runChecks(
        refresh: () async {
          now = frames[i < frames.length ? i++ : frames.length - 1];
          s.onHealth(now);
        },
        info: _info,
        health: () => now,
        fitted: () => 6,
        connected: () => true,
        window: const Duration(milliseconds: 20),
        step: const Duration(milliseconds: 2),
      );
      return s;
    }

    test('the run finds out by itself whether the data is live', () async {
      expect(_st((await check([_h(), _h(), _h(smoke: 301)])).master, 'M1'),
          CheckStatus.pass);
      expect(_st((await check([_h()])).master, 'M1'), CheckStatus.warn);
    });
  });

  group('sensors', () {
    test('pass only after the alarm came on and cleared', () {
      final w = SensorWatch()..start(_h());
      expect(_st(w.results(), 'S2'), CheckStatus.running);
      w.feed(_h(waterAlarm: 1, water: 900));
      expect(_st(w.results(), 'S2'), CheckStatus.running);
      w.feed(_h());
      expect(_st(w.results(), 'S2'), CheckStatus.pass);
      expect(_st(w.results(), 'S3'), CheckStatus.running);
      w.feed(_h(hum: 56));
      expect(_st(w.results(), 'S1'), CheckStatus.pass);
    });

    test('an unfitted sensor is skipped and a dead DHT fails', () {
      final w = SensorWatch()..start(_h(waterFitted: 0, temp: 0, hum: 0));
      expect(w.results()[1].detail, kNotFitted);
      expect(_st(w.results(), 'S1'), CheckStatus.fail);
    });
  });

  group('verdict', () {
    test('a stopped self-test can not sign a station off', () {
      final t = SelfTestRunner()
        ..finishedAt = DateTime.now()
        ..cancel();
      expect(t.verdictPass, isFalse);
      expect(SiteTest().missing(t).join(), contains('self-test'));
    });

    test('incomplete until all is done, then pass, and fail on any problem',
        () async {
      final s = SiteTest();
      await s.onStation('TK001', '1.0');
      final self = SelfTestRunner()..finishedAt = DateTime.now();
      List<ReportSection> sec() =>
          s.sections(self, SoakSession(), LinkMonitor(), const []);
      expect(SiteTest.verdict(sec(), s.missing(self)), Verdict.incomplete);

      s.checkedAt = DateTime.now();
      s.sensors.start(_h());
      for (final h in [_h(waterAlarm: 1, smokeAlarm: 1, hum: 60), _h()]) {
        s.onHealth(h);
      }
      s.stopSensors();
      for (final k in kChecklist.keys) {
        await s.tick(k, true);
      }
      expect(s.missing(self), isEmpty);
      expect(SiteTest.verdict(sec(), s.missing(self)), Verdict.pass);

      await s.tick('doors', false);
      expect(SiteTest.verdict(sec(), s.missing(self)), Verdict.fail);
    });

    test('another station starts clean, and ticks come back for the first',
        () async {
      final s = SiteTest();
      await s.onStation('TK001', '1.0');
      await s.tick('leds', true);
      await s.setNotes('loose cable');
      expect(await s.onStation('TK002', '1.0'), isTrue);
      expect(s.ticks, isEmpty);
      expect(s.notes, '');
      await s.onStation('TK001', '1.0');
      expect(s.ticks, {'leds': true});
      expect(s.notes, 'loose cable');
    });
  });

  testWidgets('every panel draws with a full set of results', (tester) async {
    tester.view.physicalSize = const Size(1080, 18000);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final ble = BleService();
    await ble.site.onStation('TK001', '1.0');
    ble.site
      ..station = stationHealthChecks(_info(sd: 'no'), _h())
      ..master = masterChecks(_h(),
          sawChange: false, watched: const Duration(seconds: 45), fitted: 6)
      ..sensors.start(_h());
    await tester.pumpWidget(
        MaterialApp(home: Scaffold(body: TestTab(ble: ble))));
    await tester.pump();
    for (final t in [
      'HEALTH AND MASTER CHECK',
      'SENSOR TEST',
      'SELF-TEST',
      'TEST REPORT',
      'not mounted - check the card, its format (FAT32) and wiring',
    ]) {
      expect(find.text(t), findsOneWidget, reason: t);
    }
    expect(find.text('FAIL'), findsWidgets);
    await tester.tap(find.text('OK').first);
    await tester.pump();
    expect(ble.site.ticks, {'wiring': true});
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the PDF report is made', (tester) async {
    await tester.runAsync(() async {
      final rows = [
        ...stationHealthChecks(_info(sd: 'no'), _h()),
        for (var i = 0; i < 45; i++)
          CheckResult('C$i', 'Pod ${i + 1} cell sum', CheckStatus.pass,
              'within 12 mV of the pack voltage'),
      ];
      final s = SiteTest();
      await s.onStation('TK001', '1.0');
      s.sensors.start(_h());
      final r = TestReport(
        stationId: 'TK/001',
        firmware: '1.0.1 (31.12.2026)',
        masterVersion: 'v1.7',
        engineer: 'Test Engineer',
        notes: 'SD card slot is loose.\nOrder a new one.',
        appVersion: '1.10.0',
        at: DateTime(2027, 1, 2, 9, 5),
        verdict: Verdict.fail,
        missing: const ['Finish the site checklist (6 of 7)'],
        sections: [
          ReportSection('Station health', rows),
          ReportSection('Sensors', s.sensors.results()),
          ReportSection('Site checklist', s.checklistResults()),
        ],
      );
      expect(r.fileName, 'TK_001_Test_Report_20270102_0905.pdf');
      final bytes = await r.toPdf();
      expect(String.fromCharCodes(bytes.take(5)), '%PDF-');
      final out = Platform.environment['REPORT_OUT'];
      if (out != null) File(out).writeAsBytesSync(bytes);
    });
  });
}
