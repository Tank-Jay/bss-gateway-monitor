// ══════════════════════════════════════════════════════════════
//  testkit.dart - commissioning and verification engine
//
//  The rest of the app is a viewer. It answers "what is this station
//  doing right now". It cannot answer the question an engineer standing
//  in front of a cabinet actually has: "is this station working, yes or
//  no, and can I sign it off".
//
//  That gap is what this file closes. Three jobs, no UI:
//
//    1. LinkMonitor  - measures the link instead of trusting it. A viewer
//                      that holds the last value forever cannot see a
//                      stream stop. We have already been bitten by this:
//                      in a 30 minute CAN capture the BMS transmitted
//                      cleanly for 16.2 s and then went silent for 29.4
//                      minutes, and every single value on screen still
//                      looked perfectly valid.
//
//    2. Integrity    - cross-checks the numbers against each other rather
//                      than printing them. Summing the cells and comparing
//                      against the reported pack voltage is what proved a
//                      reference log was decoding correctly, 163 cycles
//                      out of 163 agreeing to the millivolt.
//
//    3. SelfTestRunner - drives a scripted sequence and produces a verdict
//                      plus an exportable report.
//
//  Deliberately free of Flutter widgets so it can be unit-tested headless.
//  See doc/md/BLE_App_Feature_And_Test_Plan.md for the spec this implements.
// ══════════════════════════════════════════════════════════════

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'health.dart';

// ══════════════════════════════════════════════════════════════
//  Shared result vocabulary
// ══════════════════════════════════════════════════════════════

enum CheckStatus { pass, warn, fail, skip, running }

extension CheckStatusLabel on CheckStatus {
  String get label {
    switch (this) {
      case CheckStatus.pass:    return 'PASS';
      case CheckStatus.warn:    return 'WARN';
      case CheckStatus.fail:    return 'FAIL';
      case CheckStatus.skip:    return 'SKIP';
      case CheckStatus.running: return 'RUN';
    }
  }

  /// SKIP is not a failure: a check that could not run says nothing about
  /// the station. Only FAIL blocks a sign-off.
  bool get blocksSignOff => this == CheckStatus.fail;
}

class CheckResult {
  final String id;
  final String name;
  final CheckStatus status;
  final String detail;

  const CheckResult(this.id, this.name, this.status, this.detail);

  @override
  String toString() => '[$id] ${status.label} $name - $detail';
}

// ══════════════════════════════════════════════════════════════
//  Group B - link quality and dropout detection
// ══════════════════════════════════════════════════════════════

enum LinkChannel { summary, faults, locks, health, response }

extension LinkChannelLabel on LinkChannel {
  String get label {
    switch (this) {
      case LinkChannel.summary:  return 'Pod Summary';
      case LinkChannel.faults:   return 'Faults';
      case LinkChannel.locks:    return 'Pod Locks';
      case LinkChannel.health:   return 'Health';
      case LinkChannel.response: return 'Response';
    }
  }

  /// Only the characteristics the firmware pushes on a fixed cadence can be
  /// rate-checked. Health is edge-driven plus a 10 s tick, and Response only
  /// speaks when spoken to, so neither has a rate to hold them to.
  bool get isOneHertz =>
      this == LinkChannel.summary ||
      this == LinkChannel.faults ||
      this == LinkChannel.locks;
}

/// How fresh a value is. Drives the greying-out in the UI: a number with no
/// age next to it is indistinguishable from a number that stopped updating
/// twenty minutes ago.
enum Freshness { live, stale, dead, none }

class LinkStats {
  int count = 0;
  DateTime? first;
  DateTime? last;
  Duration longestGap = Duration.zero;
  int gapsOverLimit = 0;

  void mark(DateTime now, Duration gapLimit, void Function(Duration) onGap) {
    final prev = last;
    if (prev != null) {
      final g = now.difference(prev);
      if (g > longestGap) longestGap = g;
      if (g > gapLimit) {
        gapsOverLimit++;
        onGap(g);
      }
    }
    first ??= now;
    last = now;
    count++;
  }

  Duration? get age => last == null ? null : DateTime.now().difference(last!);

  /// Measured rate over the whole session. Uses count-1 intervals, so a
  /// single frame reports 0 rather than infinity.
  double get hz {
    final f = first, l = last;
    if (f == null || l == null || count < 2) return 0;
    final secs = l.difference(f).inMilliseconds / 1000.0;
    if (secs <= 0) return 0;
    return (count - 1) / secs;
  }

  void reset() {
    count = 0;
    first = null;
    last = null;
    longestGap = Duration.zero;
    gapsOverLimit = 0;
  }
}

class DropoutEvent {
  final DateTime at;
  final String what;
  final Duration gap;
  final String kind; // gap | disconnect | reconnect

  const DropoutEvent({
    required this.at,
    required this.what,
    required this.gap,
    required this.kind,
  });

  String get line {
    final t = at.toIso8601String().split('T').last.split('.').first;
    switch (kind) {
      case 'disconnect': return '$t  LINK DOWN';
      case 'reconnect':  return '$t  LINK UP';
      default:
        return '$t  $what stalled ${(gap.inMilliseconds / 1000).toStringAsFixed(1)}s';
    }
  }
}

class LinkMonitor extends ChangeNotifier {
  /// A 1 Hz stream that goes quiet for three seconds has missed two frames in
  /// a row. That is past jitter and into something being wrong.
  static const Duration gapLimit  = Duration(seconds: 3);
  static const Duration staleWarn = Duration(seconds: 5);
  static const Duration staleDead = Duration(seconds: 10);
  static const double   minHz     = 0.8;
  static const int      maxEvents = 300;

  final Map<LinkChannel, LinkStats> stats = {
    for (final c in LinkChannel.values) c: LinkStats()
  };

  final List<DropoutEvent> events = [];

  DateTime? sessionStart;
  int disconnects = 0;
  int reconnects = 0;

  // ── B5: RSSI trend ──
  //
  // A single reading is luck. A marginal antenna or a cabinet that shields
  // the radio shows up as a slope or a wide spread, which is why the samples
  // are kept rather than just the latest value.
  static const int rssiMax = 300;
  static const int rssiFloorDbm = -85;
  final List<int> rssiSamples = [];

  void markRssi(int dbm) {
    rssiSamples.add(dbm);
    if (rssiSamples.length > rssiMax) rssiSamples.removeAt(0);
  }

  int? get rssiLast => rssiSamples.isEmpty ? null : rssiSamples.last;
  int? get rssiMin => rssiSamples.isEmpty
      ? null
      : rssiSamples.reduce((a, b) => a < b ? a : b);
  int? get rssiMaxSeen => rssiSamples.isEmpty
      ? null
      : rssiSamples.reduce((a, b) => a > b ? a : b);
  double? get rssiAvg => rssiSamples.isEmpty
      ? null
      : rssiSamples.reduce((a, b) => a + b) / rssiSamples.length;

  CheckResult rssiCheck() {
    final avg = rssiAvg;
    if (avg == null) {
      return const CheckResult(
          'B5', 'Signal strength', CheckStatus.skip, 'no RSSI samples');
    }
    return CheckResult(
      'B5',
      'Signal strength',
      avg >= rssiFloorDbm ? CheckStatus.pass : CheckStatus.warn,
      'avg ${avg.toStringAsFixed(0)} dBm over ${rssiSamples.length} samples '
          '(min $rssiMin, max $rssiMaxSeen), floor $rssiFloorDbm',
    );
  }

  void mark(LinkChannel c) {
    final now = DateTime.now();
    sessionStart ??= now;
    stats[c]!.mark(now, gapLimit, (g) {
      _push(DropoutEvent(at: now, what: c.label, gap: g, kind: 'gap'));
    });
    // No notifyListeners here: this fires at 1 Hz per channel and the panels
    // that read it already rebuild on the BleService notification that
    // follows. Rebuilding twice a frame for the same data is waste.
  }

  void noteDisconnect() {
    disconnects++;
    _push(DropoutEvent(
        at: DateTime.now(), what: 'link', gap: Duration.zero, kind: 'disconnect'));
    notifyListeners();
  }

  void noteReconnect() {
    reconnects++;
    _push(DropoutEvent(
        at: DateTime.now(), what: 'link', gap: Duration.zero, kind: 'reconnect'));
    notifyListeners();
  }

  void _push(DropoutEvent e) {
    events.add(e);
    if (events.length > maxEvents) events.removeAt(0);
  }

  Duration get sessionLength =>
      sessionStart == null ? Duration.zero : DateTime.now().difference(sessionStart!);

  Duration get worstGap {
    var w = Duration.zero;
    for (final s in stats.values) {
      if (s.longestGap > w) w = s.longestGap;
    }
    return w;
  }

  int get totalStalls =>
      stats.values.fold<int>(0, (a, s) => a + s.gapsOverLimit);

  static Freshness freshnessOf(DateTime? last) {
    if (last == null) return Freshness.none;
    final age = DateTime.now().difference(last);
    if (age >= staleDead) return Freshness.dead;
    if (age >= staleWarn) return Freshness.stale;
    return Freshness.live;
  }

  Freshness freshness(LinkChannel c) => freshnessOf(stats[c]!.last);

  /// The B-group checks, as report rows.
  List<CheckResult> asChecks() {
    final out = <CheckResult>[];

    for (final c in LinkChannel.values) {
      if (!c.isOneHertz) continue;
      final s = stats[c]!;
      if (s.count == 0) {
        out.add(CheckResult('B1.${c.name}', '${c.label} notify rate',
            CheckStatus.skip, 'never seen - characteristic not supported?'));
        continue;
      }
      out.add(CheckResult(
        'B1.${c.name}',
        '${c.label} notify rate',
        s.hz >= minHz ? CheckStatus.pass : CheckStatus.fail,
        '${s.hz.toStringAsFixed(2)} Hz over ${s.count} frames, want >= $minHz Hz',
      ));
    }

    final w = worstGap;
    out.add(CheckResult(
      'B3.gap',
      'Longest stream gap',
      w <= gapLimit ? CheckStatus.pass : CheckStatus.fail,
      '${(w.inMilliseconds / 1000).toStringAsFixed(1)}s across $totalStalls stall(s)',
    ));

    out.add(CheckResult(
      'B3.drop',
      'Disconnects this session',
      disconnects == 0 ? CheckStatus.pass : CheckStatus.fail,
      '$disconnects disconnect(s), $reconnects reconnect(s)',
    ));

    out.add(rssiCheck());

    return out;
  }

  void reset() {
    for (final s in stats.values) {
      s.reset();
    }
    events.clear();
    rssiSamples.clear();
    sessionStart = null;
    disconnects = 0;
    reconnects = 0;
    notifyListeners();
  }
}

// ══════════════════════════════════════════════════════════════
//  Group C - data integrity
// ══════════════════════════════════════════════════════════════

class IntegrityLimits {
  /// Cell sum against pack voltage. A volt is generous for a 16S pack and
  /// still tight enough to catch a wrong scale factor or a byte-order slip,
  /// which are the two failures this check exists for.
  static const double packSumToleranceV = 1.0;

  static const int cellDeltaWarnMv = 50;
  static const int cellDeltaFailMv = 200;

  /// Plausibility envelope. Anything outside is a decode bug, not a reading.
  static const int cellMinMv = 2000;
  static const int cellMaxMv = 4500;
  static const double tempMinC = -40;
  static const double tempMaxC = 100;

  static const Duration clockDrift = Duration(seconds: 60);
}

/// Per-pod checks C1 to C4. [expectedCells] comes from the operator's pack
/// configuration; pass null to skip the count check rather than guess.
List<CheckResult> integrityChecksForPod(
  Map<String, dynamic> d,
  int pod, {
  int? expectedCells,
}) {
  final out = <CheckResult>[];
  final tag = 'pod $pod';

  final cells = <int>[];
  final rawCells = d['cells'];
  if (rawCells is List) {
    for (final e in rawCells) {
      if (e is num) cells.add(e.toInt());
    }
  }
  final live = cells.where((mv) => mv > 0).toList();
  final packV = (d['pack_v'] as num?)?.toDouble();

  // ── C1: pack voltage against the sum of the cells ──
  if (live.isEmpty || packV == null) {
    out.add(CheckResult('C1', 'Pack V vs cell sum ($tag)', CheckStatus.skip,
        'no cell array or no pack voltage in this payload'));
  } else {
    final sum = live.fold<int>(0, (a, b) => a + b) / 1000.0;
    final diff = (sum - packV).abs();
    out.add(CheckResult(
      'C1',
      'Pack V vs cell sum ($tag)',
      diff <= IntegrityLimits.packSumToleranceV ? CheckStatus.pass : CheckStatus.fail,
      'cells ${sum.toStringAsFixed(2)} V, pack ${packV.toStringAsFixed(2)} V, '
          'diff ${diff.toStringAsFixed(2)} V',
    ));
  }

  // ── C2: cell spread ──
  int? minMv = (d['min_cv'] as num?)?.toInt();
  int? maxMv = (d['max_cv'] as num?)?.toInt();
  if ((minMv == null || maxMv == null || minMv == 0) && live.isNotEmpty) {
    minMv = live.reduce((a, b) => a < b ? a : b);
    maxMv = live.reduce((a, b) => a > b ? a : b);
  }
  if (minMv == null || maxMv == null || live.isEmpty) {
    out.add(CheckResult('C2', 'Cell delta ($tag)', CheckStatus.skip,
        'no cell data'));
  } else {
    final delta = maxMv - minMv;
    final st = delta >= IntegrityLimits.cellDeltaFailMv
        ? CheckStatus.fail
        : delta >= IntegrityLimits.cellDeltaWarnMv
            ? CheckStatus.warn
            : CheckStatus.pass;
    out.add(CheckResult('C2', 'Cell delta ($tag)', st,
        '$delta mV (min $minMv, max $maxMv)'));
  }

  // ── C3: cell count ──
  if (expectedCells == null) {
    out.add(CheckResult('C3', 'Cell count ($tag)', CheckStatus.skip,
        '${live.length} reported, no expected count configured'));
  } else {
    out.add(CheckResult(
      'C3',
      'Cell count ($tag)',
      live.length == expectedCells ? CheckStatus.pass : CheckStatus.fail,
      '${live.length} live of ${cells.length} reported, expected $expectedCells',
    ));
  }

  // ── C4: range sanity on everything else ──
  final bad = <String>[];
  final soc = (d['soc'] as num?)?.toDouble();
  final soh = (d['soh'] as num?)?.toDouble();
  if (soc != null && (soc < 0 || soc > 100)) bad.add('SOC $soc');
  if (soh != null && (soh < 0 || soh > 100)) bad.add('SOH $soh');
  for (final mv in live) {
    if (mv < IntegrityLimits.cellMinMv || mv > IntegrityLimits.cellMaxMv) {
      bad.add('cell $mv mV');
      break; // one example is enough to fail the check
    }
  }
  for (final key in const ['temps', 'pdu_temps']) {
    final t = d[key];
    if (t is! List) continue;
    for (final e in t) {
      if (e is! num) continue;
      final v = e.toDouble();
      if (v < IntegrityLimits.tempMinC || v > IntegrityLimits.tempMaxC) {
        bad.add('$key $v C');
        break;
      }
    }
  }
  out.add(CheckResult(
    'C4',
    'Range sanity ($tag)',
    bad.isEmpty ? CheckStatus.pass : CheckStatus.fail,
    bad.isEmpty ? 'all fields inside plausible limits' : 'out of range: ${bad.join(', ')}',
  ));

  return out;
}

/// C5. The gateway stamps Health with its own clock; a large offset means
/// every timestamp it has ever logged is wrong.
CheckResult clockDriftCheck(String? gatewayTs) {
  if (gatewayTs == null || gatewayTs.trim().isEmpty) {
    return const CheckResult(
        'C5', 'Clock drift', CheckStatus.skip, 'no timestamp in Health payload');
  }
  final parsed = DateTime.tryParse(gatewayTs.trim());
  if (parsed == null) {
    return CheckResult(
        'C5', 'Clock drift', CheckStatus.skip, 'unparseable timestamp "$gatewayTs"');
  }
  // The firmware stamps UTC with a trailing Z. Compare like with like.
  final drift = DateTime.now().toUtc().difference(parsed.toUtc()).abs();
  return CheckResult(
    'C5',
    'Clock drift',
    drift <= IntegrityLimits.clockDrift ? CheckStatus.pass : CheckStatus.fail,
    '${drift.inSeconds}s against the phone, limit ${IntegrityLimits.clockDrift.inSeconds}s',
  );
}

// ══════════════════════════════════════════════════════════════
//  Group A - the self-test runner
// ══════════════════════════════════════════════════════════════

class TestStep {
  final String id;
  final String name;
  CheckStatus status;
  String detail;
  DateTime? at;

  TestStep(this.id, this.name)
      : status = CheckStatus.skip,
        detail = '';

  CheckResult toResult() => CheckResult(id, name, status, detail);
}

/// Everything the runner needs from the app, passed in as closures so this
/// file never has to import main.dart.
class TestContext {
  final int totalPods;
  final int? expectedCells;

  /// Writes to the Command characteristic and waits for the matching reply
  /// on Response. Returns null on timeout.
  final Future<Map<String, dynamic>?> Function(String payload,
      {Duration timeout}) send;

  final Future<void> Function(int pod) selectPod;
  final Future<void> Function() readPodDetail;
  final Map<String, dynamic>? Function() podDetail;
  final PodLockSet? Function() locks;
  final String? Function() healthTs;
  final Map<String, dynamic>? Function() stationInfo;
  final LinkMonitor link;

  /// Lock tests physically open cabinet doors, so they are opt-in and the UI
  /// confirms before setting this.
  final bool includeLockTests;
  final bool includeRelockTest;

  const TestContext({
    required this.totalPods,
    required this.send,
    required this.selectPod,
    required this.readPodDetail,
    required this.podDetail,
    required this.locks,
    required this.healthTs,
    required this.stationInfo,
    required this.link,
    this.expectedCells,
    this.includeLockTests = false,
    this.includeRelockTest = false,
  });
}

class SelfTestRunner extends ChangeNotifier {
  final List<TestStep> steps = [];

  bool running = false;
  bool _cancel = false;

  DateTime? startedAt;
  DateTime? finishedAt;
  String stationId = '';
  String firmware = '';

  /// Extra per-pod integrity rows, collected during the run.
  final List<CheckResult> integrity = [];

  bool get hasRun => finishedAt != null;

  /// Stopped before the end, so the steps that did run prove nothing overall.
  bool get cancelled => _cancel;

  int get passed => _count(CheckStatus.pass);
  int get failed => _count(CheckStatus.fail);
  int get warned => _count(CheckStatus.warn);
  int get skipped => _count(CheckStatus.skip);

  int _count(CheckStatus s) =>
      allResults.where((r) => r.status == s).length;

  List<CheckResult> get allResults =>
      [...steps.map((s) => s.toResult()), ...integrity];

  /// A station is signed off only when nothing failed. WARN is a judgement
  /// call for the engineer; FAIL is not.
  bool get verdictPass => hasRun && !cancelled && failed == 0;

  void cancel() {
    _cancel = true;
    notifyListeners();
  }

  TestStep _add(String id, String name) {
    final s = TestStep(id, name);
    steps.add(s);
    return s;
  }

  void _set(TestStep s, CheckStatus st, String detail) {
    s.status = st;
    s.detail = detail;
    s.at = DateTime.now();
    notifyListeners();
  }

  Future<void> run(TestContext ctx) async {
    if (running) return;
    running = true;
    _cancel = false;
    steps.clear();
    integrity.clear();
    startedAt = DateTime.now();
    finishedAt = null;

    final info = ctx.stationInfo();
    stationId = (info?['station_id'] ?? '').toString();
    firmware = '${info?['version'] ?? '?'} (${info?['fw_date'] ?? '?'})';
    notifyListeners();

    try {
      await _stepConnectionSanity(ctx);
      if (_cancel) return;
      await _stepPresenceSweep(ctx);
      if (_cancel) return;
      await _stepRejectionPaths(ctx);
      if (_cancel) return;
      if (ctx.includeLockTests) {
        await _stepLockCycles(ctx);
        if (_cancel) return;
      }
      if (ctx.includeRelockTest) {
        await _stepAutoRelock(ctx);
        if (_cancel) return;
      }
      await _stepIntegrity(ctx);
      if (_cancel) return;
      _stepLinkQuality(ctx);
    } catch (e) {
      final s = _add('ERR', 'Self-test aborted');
      _set(s, CheckStatus.fail, '$e');
    } finally {
      finishedAt = DateTime.now();
      running = false;
      notifyListeners();
    }
  }

  // ── Step 1: is there anything to test ──
  Future<void> _stepConnectionSanity(TestContext ctx) async {
    final s = _add('A0', 'Station identified');
    final info = ctx.stationInfo();
    if (info == null) {
      _set(s, CheckStatus.fail, 'no Station Info payload - read it first');
      return;
    }
    final sid = (info['station_id'] ?? '').toString();
    if (sid.isEmpty) {
      _set(s, CheckStatus.fail, 'Station Info has no station_id');
      return;
    }
    _set(s, CheckStatus.pass, '$sid, firmware $firmware');
  }

  // ── A2: which pods are actually there ──
  Future<void> _stepPresenceSweep(TestContext ctx) async {
    final s = _add('A2', 'Pod presence sweep');
    final ls = ctx.locks();
    if (ls == null) {
      _set(s, CheckStatus.skip,
          'Pod Locks not available - gateway firmware predates e1ec0204');
      return;
    }
    final offline = <int>[];
    final online = <int>[];
    for (var p = 1; p <= ctx.totalPods; p++) {
      final l = ls[p];
      if (l == null || !l.online) {
        offline.add(p);
      } else {
        online.add(p);
      }
    }
    _set(
      s,
      offline.isEmpty ? CheckStatus.pass : CheckStatus.fail,
      offline.isEmpty
          ? 'all ${ctx.totalPods} pods answering'
          : 'online $online, NOT answering $offline',
    );
  }

  // ── A5: the gateway must refuse bad input, not accept it ──
  //
  // Run before the lock tests on purpose. A gateway that returns ok to a
  // nonsense slot cannot be trusted to open the right door, and we would
  // rather find that out before telling it to open doors.
  Future<void> _stepRejectionPaths(TestContext ctx) async {
    final bad = _add('A5.1', 'Rejects out-of-range slot');

    // Guard, not politeness. With totalPods unknown (0) the boundary slot
    // would be 1, and this step would send a real unlock to pod 1 on a run
    // where the operator never consented to doors opening.
    if (ctx.totalPods < 1) {
      _set(bad, CheckStatus.skip,
          'pod count unknown - cannot build an out-of-range slot safely');
      return;
    }

    final r1 = await ctx.send(
        jsonEncode({'cmd': 'pod_action', 'slot': ctx.totalPods + 1, 'action': 'unlock'}));
    if (r1 == null) {
      _set(bad, CheckStatus.fail, 'no reply within timeout');
    } else {
      final status = (r1['status'] ?? '').toString();
      final msg = (r1['msg'] ?? '').toString();
      final word = (r1['cmd_word'] as num?)?.toInt() ?? -1;
      final ok = status == 'error' && word == 0;
      _set(bad, ok ? CheckStatus.pass : CheckStatus.fail,
          ok ? 'refused: "$msg"' : 'expected error+cmd_word 0, got status="$status" cmd_word=$word');
    }
    if (_cancel) return;

    final act = _add('A5.2', 'Rejects unknown action');
    final r2 = await ctx
        .send(jsonEncode({'cmd': 'pod_action', 'slot': 1, 'action': 'selfdestruct'}));
    if (r2 == null) {
      _set(act, CheckStatus.fail, 'no reply within timeout');
    } else {
      final status = (r2['status'] ?? '').toString();
      final msg = (r2['msg'] ?? '').toString();
      final ok = status == 'error';
      _set(act, ok ? CheckStatus.pass : CheckStatus.fail,
          ok ? 'refused: "$msg"' : 'expected error, got status="$status"');
    }
  }

  /// A5.3. The gateway holds exactly one pod command at a time, so a second
  /// one fired immediately must be refused with "busy" rather than queued or
  /// silently dropped. Two real unlocks are needed to provoke it, so this
  /// only runs inside the lock-test block where doors are already consented.
  Future<void> _stepBusyPath(TestContext ctx) async {
    final s = _add('A5.3', 'Rejects a second command while one is pending');

    var target = 0;
    for (var p = 1; p <= ctx.totalPods; p++) {
      final l = ctx.locks()?[p];
      if (l != null && l.online) { target = p; break; }
    }
    if (target == 0) {
      _set(s, CheckStatus.skip, 'no online pod');
      return;
    }

    final payload =
        jsonEncode({'cmd': 'pod_action', 'slot': target, 'action': 'unlock'});
    // Deliberately not awaited: the point is to have the second write land
    // while the first is still in flight.
    final first = ctx.send(payload);
    final second = await ctx.send(payload, timeout: const Duration(seconds: 4));
    await first;

    if (second == null) {
      _set(s, CheckStatus.skip, 'no distinguishable second reply');
      return;
    }
    final msg = (second['msg'] ?? '').toString().toLowerCase();
    final status = (second['status'] ?? '').toString();
    if (status == 'error' && msg.contains('busy')) {
      _set(s, CheckStatus.pass, 'refused: "${second['msg']}"');
    } else {
      // Not a hard fail: the two writes may simply have been far enough apart
      // for the gateway to have cleared the first. Saying FAIL here would
      // flag a healthy station on a slow phone.
      _set(s, CheckStatus.warn,
          'expected a busy rejection, got status="$status" msg="$msg"');
    }
  }

  // ── A3: the lock cycle. open, then close, and close is what counts ──
  Future<void> _stepLockCycles(TestContext ctx) async {
    await _stepBusyPath(ctx);
    if (_cancel) return;

    for (var pod = 1; pod <= ctx.totalPods; pod++) {
      if (_cancel) return;
      final s = _add('A3.$pod', 'Lock cycle pod $pod');

      final l = ctx.locks()?[pod];
      if (l != null && !l.online) {
        _set(s, CheckStatus.skip, 'pod offline, not cycled');
        continue;
      }
      // A door that is already open makes the open-transition unobservable:
      // we would see "open" immediately and call it a pass without the
      // gateway having done anything. Say so instead of claiming a result.
      if (l != null && l.isOpen) {
        _set(s, CheckStatus.skip,
            'already open before the test${l.swapping ? ' (swap in progress)' : ''}');
        continue;
      }

      _set(s, CheckStatus.running, 'unlocking...');
      final t0 = DateTime.now();
      final reply = await ctx
          .send(jsonEncode({'cmd': 'pod_action', 'slot': pod, 'action': 'unlock'}));

      if (reply == null) {
        _set(s, CheckStatus.fail, 'no reply to unlock');
        continue;
      }
      final word = (reply['cmd_word'] as num?)?.toInt() ?? 0;
      final expectWord = 0x0100 + pod;
      if ((reply['status'] ?? '') != 'ok') {
        _set(s, CheckStatus.fail,
            'refused: ${reply['msg'] ?? reply['status']}');
        continue;
      }
      if (word != expectWord) {
        _set(s, CheckStatus.fail,
            'cmd_word $word, expected $expectWord (0x0100 + slot)');
        continue;
      }

      final opened = await _waitForLock(ctx, pod, 'open',
          const Duration(seconds: 10), () => _cancel);
      if (opened == null) {
        _set(s, CheckStatus.fail,
            'cmd_word ok but door never reported open within 10s');
        continue;
      }
      final tOpen = opened.difference(t0);
      _set(s, CheckStatus.running,
          'open after ${tOpen.inMilliseconds} ms, waiting for close...');

      final closed = await _waitForLock(ctx, pod, 'close',
          const Duration(seconds: 30), () => _cancel);
      if (closed == null) {
        // This is the failure that leaves a door hanging, so it is called out
        // rather than folded into a generic timeout message.
        _set(s, CheckStatus.fail,
            'opened in ${tOpen.inMilliseconds} ms but NEVER CLOSED - door left open');
        continue;
      }
      _set(
        s,
        CheckStatus.pass,
        'open ${tOpen.inMilliseconds} ms, close ${closed.difference(t0).inMilliseconds} ms, cmd_word $word',
      );
    }
  }

  // ── A4: does the gateway relock on its own ──
  Future<void> _stepAutoRelock(TestContext ctx) async {
    final s = _add('A4', 'Auto-relock (timeout_sec 15)');
    const timeoutSec = 15;

    // Must be online and currently shut, for the same reason the lock cycle
    // skips an open door: an already-open pod cannot show us a transition.
    var target = 0;
    for (var p = 1; p <= ctx.totalPods; p++) {
      final l = ctx.locks()?[p];
      if (l != null && l.online && !l.isOpen) { target = p; break; }
    }
    if (target == 0) {
      _set(s, CheckStatus.skip, 'no online and closed pod to test against');
      return;
    }

    _set(s, CheckStatus.running, 'unlocking pod $target with a $timeoutSec s deadline');
    final reply = await ctx.send(jsonEncode({
      'cmd': 'pod_action',
      'slot': target,
      'action': 'unlock',
      'timeout_sec': timeoutSec,
    }));
    if (reply == null || (reply['status'] ?? '') != 'ok') {
      _set(s, CheckStatus.fail,
          'unlock refused: ${reply?['msg'] ?? 'no reply'}');
      return;
    }

    final opened = await _waitForLock(
        ctx, target, 'open', const Duration(seconds: 10), () => _cancel);
    if (opened == null) {
      _set(s, CheckStatus.fail, 'door never opened, cannot test relock');
      return;
    }

    // Deadline plus 2 s of grace, which is the pass criterion in the plan.
    final closed = await _waitForLock(ctx, target, 'close',
        const Duration(seconds: timeoutSec + 2), () => _cancel);
    if (closed == null) {
      _set(s, CheckStatus.fail,
          'still open ${timeoutSec + 2}s after unlock - auto-relock did not fire');
      return;
    }
    final late = closed.difference(opened).inMilliseconds / 1000.0;
    _set(s, CheckStatus.pass,
        'pod $target relocked ${late.toStringAsFixed(1)}s after opening');
  }

  /// Polls the Pod Locks snapshot until [want] is seen. Polling rather than
  /// stream-listening keeps the runner independent of how the app plumbs its
  /// notifications, and 200 ms is well inside the 1 Hz lock cadence.
  Future<DateTime?> _waitForLock(
    TestContext ctx,
    int pod,
    String want,
    Duration limit,
    bool Function() cancelled,
  ) async {
    final deadline = DateTime.now().add(limit);
    while (DateTime.now().isBefore(deadline)) {
      if (cancelled()) return null;
      final l = ctx.locks()?[pod];
      if (l != null && l.lock == want) return DateTime.now();
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
    return null;
  }

  // ── C group, run per occupied pod ──
  Future<void> _stepIntegrity(TestContext ctx) async {
    final s = _add('C', 'Data integrity sweep');
    _set(s, CheckStatus.running, 'reading each pod...');

    var pods = 0;
    for (var pod = 1; pod <= ctx.totalPods; pod++) {
      if (_cancel) return;
      final l = ctx.locks()?[pod];
      if (l != null && !l.online) continue;

      await ctx.selectPod(pod);
      // The gateway needs a moment between Pod Select and a Pod Detail read
      // that reflects it; reading too eagerly returns the previous pod.
      await Future<void>.delayed(const Duration(milliseconds: 600));
      await ctx.readPodDetail();
      await Future<void>.delayed(const Duration(milliseconds: 300));

      final d = ctx.podDetail();
      if (d == null || d['error'] != null) continue;

      pods++;
      integrity.addAll(
          integrityChecksForPod(d, pod, expectedCells: ctx.expectedCells));
      notifyListeners();
    }

    integrity.add(clockDriftCheck(ctx.healthTs()));

    final fails = integrity.where((r) => r.status == CheckStatus.fail).length;
    _set(
      s,
      pods == 0
          ? CheckStatus.skip
          : fails == 0
              ? CheckStatus.pass
              : CheckStatus.fail,
      pods == 0
          ? 'no readable pods'
          : '$pods pod(s) checked, $fails failure(s)',
    );
  }

  void _stepLinkQuality(TestContext ctx) {
    for (final r in ctx.link.asChecks()) {
      final s = _add(r.id, r.name);
      _set(s, r.status, r.detail);
    }
  }

  void reset() {
    steps.clear();
    integrity.clear();
    startedAt = null;
    finishedAt = null;
    running = false;
    _cancel = false;
    notifyListeners();
  }
}

// ══════════════════════════════════════════════════════════════
//  Group B4 - soak mode
// ══════════════════════════════════════════════════════════════

/// A long unattended watch. Nothing clever: it fixes a window, lets the
/// LinkMonitor do the counting, and reports at the end. The value is in
/// leaving it running, which is exactly the step people skip.
class SoakSession extends ChangeNotifier {
  Duration target = const Duration(minutes: 30);
  DateTime? startedAt;
  DateTime? endedAt;

  int startStalls = 0;
  int startDisconnects = 0;

  bool get running => startedAt != null && endedAt == null;

  Duration get elapsed {
    final s = startedAt;
    if (s == null) return Duration.zero;
    return (endedAt ?? DateTime.now()).difference(s);
  }

  double get progress {
    if (target.inMilliseconds == 0) return 0;
    final p = elapsed.inMilliseconds / target.inMilliseconds;
    return p > 1 ? 1 : p;
  }

  void start(LinkMonitor link, Duration window) {
    target = window;
    startedAt = DateTime.now();
    endedAt = null;
    startStalls = link.totalStalls;
    startDisconnects = link.disconnects;
    notifyListeners();
  }

  void stop() {
    if (startedAt != null && endedAt == null) endedAt = DateTime.now();
    notifyListeners();
  }

  List<CheckResult> results(LinkMonitor link) {
    if (startedAt == null) return const [];
    final stalls = link.totalStalls - startStalls;
    final drops = link.disconnects - startDisconnects;
    final mins = (elapsed.inSeconds / 60).toStringAsFixed(1);
    return [
      CheckResult('B4.1', 'Soak duration',
          elapsed >= target ? CheckStatus.pass : CheckStatus.warn,
          '$mins min of ${(target.inSeconds / 60).toStringAsFixed(0)} min target'),
      CheckResult('B4.2', 'Stream stalls during soak',
          stalls == 0 ? CheckStatus.pass : CheckStatus.fail, '$stalls stall(s)'),
      CheckResult('B4.3', 'Disconnects during soak',
          drops == 0 ? CheckStatus.pass : CheckStatus.fail, '$drops disconnect(s)'),
      CheckResult(
          'B4.4',
          'Longest gap during soak',
          link.worstGap <= LinkMonitor.gapLimit ? CheckStatus.pass : CheckStatus.fail,
          '${(link.worstGap.inMilliseconds / 1000).toStringAsFixed(1)}s'),
    ];
  }

  void reset() {
    startedAt = null;
    endedAt = null;
    notifyListeners();
  }
}

// ══════════════════════════════════════════════════════════════
//  Group D4 - config audit
// ══════════════════════════════════════════════════════════════

/// Compares the parameters read back from the gateway against what this site
/// is supposed to have. Catches the unit that shipped with a test broker
/// still configured, which is invisible on every other screen.
class GoldenConfig {
  final Map<String, String> expected;
  const GoldenConfig(this.expected);

  static const List<String> auditableKeys = [
    'wifi_ssid',
    'mqtt_host',
    'mqtt_port',
    'mqtt_user',
  ];

  List<CheckResult> audit(Map<String, dynamic>? actual) {
    if (actual == null) {
      return const [
        CheckResult('D4', 'Config audit', CheckStatus.skip,
            'parameters not read - run get_params first')
      ];
    }
    if (expected.isEmpty) {
      return const [
        CheckResult('D4', 'Config audit', CheckStatus.skip,
            'no golden profile saved for this site')
      ];
    }
    final out = <CheckResult>[];
    expected.forEach((k, want) {
      final got = (actual[k] ?? '').toString();
      out.add(CheckResult('D4.$k', 'Config $k',
          got == want ? CheckStatus.pass : CheckStatus.fail,
          got == want ? got : 'expected "$want", found "$got"'));
    });
    return out;
  }
}
