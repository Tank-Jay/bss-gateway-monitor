// ══════════════════════════════════════════════════════════════
//  site_test.dart - station health, Master, sensors, checklist, verdict
//
//  The engine behind four Station Test panels and the report. No widgets and
//  no BLE here: BleService feeds it health frames, test_tab.dart draws it.
//
//  Rule for every check: something that could not be tested is SKIP, never
//  PASS, and a report with anything missing is INCOMPLETE, never PASS.
// ══════════════════════════════════════════════════════════════

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'health.dart';
import 'testkit.dart';

/// Weaker than this and the station still works, but drops are likely.
const int kWifiWeakDbm = -70;

// ── 1: station health ────────────────────────────────────────

const Map<String, String> _resetText = {
  'power_on': 'power on',
  'external': 'reset button',
  'sw_reset': 'normal restart',
  'deep_sleep': 'woke from sleep',
  'panic': 'firmware crash',
  'int_wdt': 'firmware hung (watchdog)',
  'task_wdt': 'firmware hung (watchdog)',
  'wdt': 'firmware hung (watchdog)',
  'brownout': 'supply voltage dropped',
};
const _badResets = {'panic', 'int_wdt', 'task_wdt', 'wdt', 'brownout'};

/// [info] is Station Info, [h] the newest health frame.
List<CheckResult> stationHealthChecks(
    Map<String, dynamic>? info, StationHealth? h) {
  final out = <CheckResult>[];
  void add(String id, String name, CheckStatus s, String d) =>
      out.add(CheckResult(id, name, s, d));
  bool? yes(String key) => info?[key] == null ? null : info![key] == 'yes';

  final wifi = yes('wifi');
  if (wifi == null) {
    add('H1', 'WiFi', CheckStatus.skip, 'station info not received');
  } else if (!wifi) {
    add('H1', 'WiFi', CheckStatus.fail, 'not connected');
  } else {
    final dbm = (info!['wifi_rssi'] as num?)?.toInt();
    final weak = dbm != null && dbm < kWifiWeakDbm;
    add('H1', 'WiFi', weak ? CheckStatus.warn : CheckStatus.pass,
        '${info['wifi_ssid'] ?? ''}, signal ${dbm ?? '?'} dBm${weak ? ' - weak, move the router or antenna' : ''}');
  }

  final mqtt = yes('mqtt');
  add(
      'H2',
      'Server (MQTT)',
      mqtt == null
          ? CheckStatus.skip
          : mqtt
              ? CheckStatus.pass
              : CheckStatus.fail,
      mqtt == null
          ? 'station info not received'
          : mqtt
              ? 'connected'
              : 'not connected');

  final sd = yes('sd');
  add(
      'H3',
      'SD card',
      sd == null
          ? CheckStatus.skip
          : sd
              ? CheckStatus.pass
              : CheckStatus.fail,
      sd == null
          ? 'station info not received'
          : sd
              ? 'mounted'
              : 'not mounted - check the card, its format (FAT32) and wiring');

  if (h == null) {
    add('H4', 'Station health data', CheckStatus.fail, 'none received');
    return out;
  }

  // The time is only in a health frame that was read, not in a pushed one.
  if (h.flags['ntp_fault'] == true) {
    add('H4', 'Clock', CheckStatus.fail, 'time not synced');
  } else if (h.ts.isEmpty) {
    add('H4', 'Clock', CheckStatus.pass, 'synced');
  } else {
    final c = clockDriftCheck(h.ts);
    add('H4', 'Clock', c.status, c.detail);
  }

  final low = h.flags['low_heap'] == true;
  add(
      'H5',
      'Free memory',
      low
          ? CheckStatus.fail
          : h.freeHeap == null
              ? CheckStatus.skip
              : CheckStatus.pass,
      h.freeHeap == null
          ? 'not reported'
          : '${(h.freeHeap! / 1024).toStringAsFixed(0)} KB free${low ? ' - too low' : ''}');

  final bad = _badResets.contains(h.resetReason);
  add(
      'H6',
      'Last restart',
      h.resetReason.isEmpty
          ? CheckStatus.skip
          : bad
              ? CheckStatus.warn
              : CheckStatus.pass,
      h.resetReason.isEmpty
          ? 'not reported'
          : _resetText[h.resetReason] ?? h.resetReason);

  final full = h.flags['queue_full'] == true;
  add('H7', 'Offline storage', full ? CheckStatus.fail : CheckStatus.pass,
      full ? 'full - data is being lost' : 'not full');
  return out;
}

// ── 2: Master ────────────────────────────────────────────────

/// The Master values that move on their own. The gateway repeats the last
/// good block when the Master stops answering and sends no age with it, so a
/// change here is the only proof the app can get that the data is live.
String masterFingerprint(StationHealth h) =>
    '${h.cabTempC}|${h.cabHumidity}|${h.waterRaw}|${h.smokeRaw}|'
    '${h.podsOnline}|${h.masterFw}|${h.masterReset}';

List<CheckResult> masterChecks(StationHealth? h,
    {required bool sawChange, required Duration watched, required int fitted}) {
  final out = <CheckResult>[];
  void add(String id, String name, CheckStatus s, String d) =>
      out.add(CheckResult(id, name, s, d));

  if (h == null) {
    add('M1', 'Master data', CheckStatus.fail, 'no health data received');
    return out;
  }
  final rs485 = h.flags['rs485_fault'] == true;
  add('M0', 'RS485 link', rs485 ? CheckStatus.fail : CheckStatus.pass,
      rs485 ? 'link dead - check wiring and Master power' : 'no fault reported');

  if (!h.hasMaster) {
    add('M1', 'Master data', CheckStatus.fail,
        'the station has no valid status from the Master since it started');
    return out;
  }
  add(
      'M1',
      'Master data is live',
      sawChange ? CheckStatus.pass : CheckStatus.warn,
      sawChange
          ? 'values are changing'
          : 'no value changed in ${watched.inSeconds} s - may be old data. '
              'Look for "status reply was unusable" in the station log');
  add('M2', 'Master firmware', CheckStatus.pass, h.masterVersion);
  add(
      'M3',
      'Master restart',
      h.masterCrashed ? CheckStatus.fail : CheckStatus.pass,
      h.masterCrashed
          ? 'the Master hung and its watchdog restarted it'
          // One bit covers both, so a power cut cannot be told from a brownout.
          : h.masterBrownout
              ? 'power on, or a supply drop'
              : 'normal');
  final missing = h.offlinePods.where((p) => p <= fitted).toList();
  add(
      'M4',
      'Pods seen by the Master',
      missing.isEmpty ? CheckStatus.pass : CheckStatus.fail,
      missing.isEmpty
          ? 'all $fitted'
          : 'not answering: ${missing.join(', ')}');
  return out;
}

// ── 3: sensors ───────────────────────────────────────────────

/// Watches the cabinet sensors while the engineer triggers them by hand.
class SensorWatch {
  static const double tempStep = 1.0;
  static const double humidityStep = 3.0;

  StationHealth? latest;
  StationHealth? _base;
  bool active = false;
  bool _climateMoved = false;
  bool _waterOn = false, _waterOff = false;
  bool _smokeOn = false, _smokeOff = false;

  bool get started => _base != null;

  void start(StationHealth? now) {
    latest = now;
    _base = now;
    active = true;
    _climateMoved = _waterOn = _waterOff = _smokeOn = _smokeOff = false;
  }

  void feed(StationHealth h) {
    latest = h;
    if (!active) return;
    final b = _base ??= h;
    bool moved(double? a, double? c, double step) =>
        a != null && c != null && (a - c).abs() >= step;
    _climateMoved |= moved(h.cabTempC, b.cabTempC, tempStep) ||
        moved(h.cabHumidity, b.cabHumidity, humidityStep);
    if (h.waterAlarm) _waterOn = true;
    if (!h.waterAlarm && _waterOn) _waterOff = true;
    if (h.smokeAlarm) _smokeOn = true;
    if (!h.smokeAlarm && _smokeOn) _smokeOff = true;
  }

  List<CheckResult> results() {
    final h = latest;
    if (h == null || !h.sensorBlockPresent) {
      return const [
        CheckResult('S0', 'Cabinet sensors', CheckStatus.skip,
            'no sensor data from the Master')
      ];
    }
    CheckResult probe(String id, String name, bool fitted, int? raw,
        bool alarm, bool on, bool off) {
      if (!fitted) return CheckResult(id, name, CheckStatus.skip, kNotFitted);
      final now = 'reading ${raw ?? '?'}${alarm ? ', ALARM' : ''}';
      if (on && off) {
        return CheckResult(id, name, CheckStatus.pass,
            'alarm came on and cleared, $now');
      }
      return CheckResult(id, name, active ? CheckStatus.running : CheckStatus.skip,
          on ? 'alarm seen, waiting for it to clear, $now' : 'not triggered yet, $now');
    }

    CheckResult climate() {
      const id = 'S1', name = 'Temperature and humidity';
      if (!h.hasClimate) {
        return const CheckResult(id, name, CheckStatus.skip, kNotFitted);
      }
      final t = h.cabTempC, r = h.cabHumidity;
      final now = '${t?.toStringAsFixed(1) ?? '?'} °C, '
          '${r?.toStringAsFixed(0) ?? '?'} %';
      if (t == null || r == null || t < -20 || t > 80 || r <= 0 || r > 100) {
        return CheckResult(id, name, CheckStatus.fail, 'impossible reading: $now');
      }
      if (_climateMoved) {
        return CheckResult(id, name, CheckStatus.pass, 'reacts, $now');
      }
      return CheckResult(id, name, active ? CheckStatus.running : CheckStatus.skip,
          'no reaction yet, $now');
    }

    return [
      climate(),
      probe('S2', 'Water sensor', h.hasWaterProbe, h.waterRaw, h.waterAlarm,
          _waterOn, _waterOff),
      probe('S3', 'Smoke sensor', h.hasSmokeProbe, h.smokeRaw, h.smokeAlarm,
          _smokeOn, _smokeOff),
    ];
  }

  void reset() {
    latest = _base = null;
    active = false;
    _climateMoved = _waterOn = _waterOff = _smokeOn = _smokeOff = false;
  }
}

const String kNotFitted = 'not fitted';

// ── 4: site checklist ────────────────────────────────────────

const Map<String, String> kChecklist = {
  'wiring': 'All wiring tight and tidy',
  'earthing': 'Cabinet earthing connected',
  'leds': 'Status LEDs correct on every pod',
  'doors': 'Doors open, close and line up',
  'labels': 'Pod numbers and safety labels fitted',
  'clean': 'Cabinet clean, no loose parts inside',
  'photos': 'Site photos taken',
};

// ── 5: everything together ───────────────────────────────────

class ReportSection {
  final String title;
  final List<CheckResult> rows;
  const ReportSection(this.title, this.rows);
}

enum Verdict { pass, fail, incomplete }

extension VerdictLabel on Verdict {
  String get label => switch (this) {
        Verdict.pass => 'PASS',
        Verdict.fail => 'FAIL',
        Verdict.incomplete => 'INCOMPLETE',
      };
}

class SiteTest extends ChangeNotifier {
  /// Ticks older than this belong to an earlier visit.
  static const Duration checklistLife = Duration(hours: 24);

  String stationId = '';
  String firmware = '';
  String masterVersion = '';

  List<CheckResult> station = const [];
  List<CheckResult> master = const [];
  DateTime? checkedAt;
  bool running = false;
  int secondsLeft = 0;

  final SensorWatch sensors = SensorWatch();
  Timer? _sensorPoll;

  /// true = OK, false = problem, absent = not checked.
  final Map<String, bool> ticks = {};
  String notes = '';

  String? _print;
  bool _changed = false;

  /// Every health frame, pushed or read.
  void onHealth(StationHealth h) {
    final p = masterFingerprint(h);
    if (_print != null && p != _print) _changed = true;
    _print = p;
    if (h.hasMaster) masterVersion = h.masterVersion;
    sensors.feed(h);
    if (sensors.active) notifyListeners();
  }

  /// Called when Station Info names the station. Returns true if it is not
  /// the one tested so far, so results never mix in one report.
  Future<bool> onStation(String sid, String fw) async {
    firmware = fw;
    if (sid == stationId) return false;
    stationId = sid;
    station = master = const [];
    checkedAt = null;
    masterVersion = '';
    _print = null;
    stopSensors();
    sensors.reset();
    ticks.clear();
    notes = '';
    notifyListeners();
    await _loadChecklist(sid);
    return true;
  }

  /// Runs panels 1 and 2. [refresh] reads Station Info and Health again.
  Future<void> runChecks({
    required Future<void> Function() refresh,
    required Map<String, dynamic>? Function() info,
    required StationHealth? Function() health,
    required int Function() fitted,
    required bool Function() connected,
    Duration window = const Duration(seconds: 45),
    Duration step = const Duration(seconds: 3),
  }) async {
    if (running) return;
    running = true;
    final sid = stationId;
    _changed = false;
    var watched = Duration.zero;
    secondsLeft = window.inSeconds;
    notifyListeners();
    try {
      await refresh();
      // The gateway asks the Master every 10 s, so waiting is needed even
      // when all is well. Stop as soon as a change is seen.
      while (!_changed &&
          watched < window &&
          connected() &&
          (health()?.hasMaster ?? true)) {
        await Future.delayed(step);
        watched += step;
        secondsLeft = (window - watched).inSeconds;
        notifyListeners();
        await refresh();
      }
      if (!connected() || sid != stationId) return; // keep the last results
      station = stationHealthChecks(info(), health());
      master = masterChecks(health(),
          sawChange: _changed, watched: watched, fitted: fitted());
      checkedAt = DateTime.now();
    } finally {
      running = false;
      notifyListeners();
    }
  }

  void startSensors(StationHealth? now, Future<void> Function() refresh,
      {Duration every = const Duration(seconds: 3)}) {
    sensors.start(now);
    _sensorPoll?.cancel();
    _sensorPoll = Timer.periodic(every, (_) => refresh());
    notifyListeners();
  }

  void stopSensors() {
    _sensorPoll?.cancel();
    _sensorPoll = null;
    sensors.active = false;
    notifyListeners();
  }

  // ── checklist ──

  String _key(String sid) => 'site_checklist_$sid';

  Future<void> _loadChecklist(String sid) async {
    final raw = (await SharedPreferences.getInstance()).getString(_key(sid));
    if (raw == null || sid != stationId) return;
    try {
      final j = json.decode(raw) as Map<String, dynamic>;
      final at = DateTime.parse(j['at'] as String);
      if (DateTime.now().difference(at) > checklistLife) return;
      (j['ticks'] as Map).forEach((k, v) {
        if (kChecklist.containsKey(k)) ticks['$k'] = v == true;
      });
      notes = (j['notes'] as String?) ?? '';
      notifyListeners();
    } catch (_) {
      // Unreadable ticks are the same as none: the boxes are simply empty.
    }
  }

  Future<void> _saveChecklist() async {
    if (stationId.isEmpty) return;
    await (await SharedPreferences.getInstance()).setString(
        _key(stationId),
        json.encode({
          'at': DateTime.now().toIso8601String(),
          'ticks': ticks,
          'notes': notes,
        }));
  }

  /// Tapping the same answer again clears it.
  Future<void> tick(String item, bool ok) {
    ticks[item] == ok ? ticks.remove(item) : ticks[item] = ok;
    notifyListeners();
    return _saveChecklist();
  }

  Future<void> setNotes(String v) {
    notes = v;
    return _saveChecklist();
  }

  Future<void> clearChecklist() {
    ticks.clear();
    notes = '';
    notifyListeners();
    return _saveChecklist();
  }

  List<CheckResult> checklistResults() => [
        for (final e in kChecklist.entries)
          CheckResult(
              'L.${e.key}',
              e.value,
              switch (ticks[e.key]) {
                true => CheckStatus.pass,
                false => CheckStatus.fail,
                null => CheckStatus.skip,
              },
              switch (ticks[e.key]) {
                true => 'OK',
                false => 'problem found',
                null => 'not checked',
              }),
      ];

  // ── report ──

  List<ReportSection> sections(SelfTestRunner self, SoakSession soak,
          LinkMonitor link, List<CheckResult> config) =>
      [
        if (station.isNotEmpty) ReportSection('Station health', station),
        if (master.isNotEmpty) ReportSection('Master', master),
        if (sensors.latest != null)
          ReportSection('Sensors', [
            for (final r in sensors.results())
              r.status == CheckStatus.running
                  ? CheckResult(r.id, r.name, CheckStatus.skip, r.detail)
                  : r
          ]),
        if (self.hasRun) ReportSection('Self-test', self.allResults),
        if (soak.startedAt != null && !soak.running)
          ReportSection('Soak test', soak.results(link)),
        if (config.any((r) => r.status != CheckStatus.skip))
          ReportSection('Settings', config),
        ReportSection('Site checklist', checklistResults()),
      ];

  /// What still has to be done before the report can say PASS.
  List<String> missing(SelfTestRunner self) => [
        if (checkedAt == null) 'Run the health and Master check',
        if (sensors.results().any((r) =>
            r.detail != kNotFitted &&
            r.status != CheckStatus.pass &&
            r.status != CheckStatus.fail))
          'Test the cabinet sensors',
        if (!self.hasRun || self.cancelled) 'Run the self-test to the end',
        if (ticks.length < kChecklist.length)
          'Finish the site checklist (${ticks.length} of ${kChecklist.length})',
      ];

  static Verdict verdict(List<ReportSection> sections, List<String> missing) {
    if (sections.any((s) => s.rows.any((r) => r.status == CheckStatus.fail))) {
      return Verdict.fail;
    }
    return missing.isEmpty ? Verdict.pass : Verdict.incomplete;
  }
}
