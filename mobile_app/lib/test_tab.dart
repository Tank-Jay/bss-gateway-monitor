// ══════════════════════════════════════════════════════════════
//  test_tab.dart - the commissioning screen
//
//  TestScreen is the section opened from the front door (sections.dart). It
//  owns its BLE link; TestTab is the content below its header.
//
//  The panels, in the order an engineer works through them:
//
//    HEALTH    the station itself, then the Master behind it
//    SENSORS   live, while each one is triggered by hand
//    SELF-TEST the scripted run and its verdict
//    LINK      live proof the streams are actually streaming
//    SOAK      the long unattended watch
//    CONFIG    settings against the saved profile
//    CHECKLIST the things the app cannot see
//    REPORT    the PDF that leaves site with you
//    RAW       any command, for debugging
//
//  The engines are in testkit.dart and site_test.dart. This file is only presentation plus the
//  confirm dialogs that stand in front of anything that moves a door.
// ══════════════════════════════════════════════════════════════

import 'dart:convert';
import 'dart:io';

// ConnectionState is hidden: Flutter's is the FutureBuilder snapshot enum,
// and the one this screen means is the BLE link state from main.dart.
import 'package:flutter/material.dart' hide ConnectionState;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'main.dart';
import 'site_test.dart';
import 'test_report.dart';
import 'testkit.dart';
import 'theme.dart';

/// Per-station golden profile. Keyed by station id so one phone can carry
/// the expected config for a whole site without them overwriting each other.
class GoldenStore {
  static String _key(String sid) => 'golden_$sid';

  static Future<GoldenConfig> load(String sid) async {
    if (sid.isEmpty) return const GoldenConfig({});
    final p = await SharedPreferences.getInstance();
    final raw = p.getStringList(_key(sid));
    if (raw == null) return const GoldenConfig({});
    final m = <String, String>{};
    for (final line in raw) {
      final i = line.indexOf('=');
      if (i > 0) m[line.substring(0, i)] = line.substring(i + 1);
    }
    return GoldenConfig(m);
  }

  /// Snapshots the gateway's current parameters as the expected ones. Only
  /// the auditable keys: passwords come back masked as "***" and saving that
  /// as golden would make every later audit pass for the wrong reason.
  static Future<void> saveFrom(String sid, Map<String, dynamic> params) async {
    if (sid.isEmpty) return;
    final p = await SharedPreferences.getInstance();
    final lines = <String>[];
    for (final k in GoldenConfig.auditableKeys) {
      final v = params[k];
      if (v != null) lines.add('$k=$v');
    }
    await p.setStringList(_key(sid), lines);
  }

  static Future<void> clear(String sid) async {
    final p = await SharedPreferences.getInstance();
    await p.remove(_key(sid));
  }
}

/// The Station Test section: connects to a station of its own and drops the
/// link when closed.
class TestScreen extends StatefulWidget {
  const TestScreen({super.key});

  @override
  State<TestScreen> createState() => _TestScreenState();
}

class _TestScreenState extends State<TestScreen> {
  final _ble = BleService();

  bool get _testRunning => _ble.selfTest.running || _ble.soak.running;

  @override
  void initState() {
    super.initState();
    _ble.addListener(_refresh);
    _ble.selfTest.addListener(_refresh);
    _ble.soak.addListener(_refresh);
  }

  @override
  void dispose() {
    _ble.removeListener(_refresh);
    _ble.selfTest.removeListener(_refresh);
    _ble.soak.removeListener(_refresh);
    if (_ble.selfTest.running) _ble.selfTest.cancel();
    if (_ble.soak.running) _ble.soak.stop();
    _ble.site.stopSensors();
    _ble.disconnect();
    super.dispose();
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  /// Closing the page drops the link, which would silently throw away an
  /// hours-long soak. Ask first.
  Future<void> _confirmLeave() async {
    final leave = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Stop the test?'),
        content: const Text(
            'A test is still running. Leaving this page stops it and '
            'disconnects from the station.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(c, false),
              child: const Text('KEEP TESTING')),
          TextButton(
              onPressed: () => Navigator.pop(c, true),
              child: const Text('STOP AND LEAVE')),
        ],
      ),
    );
    if (leave == true && mounted) Navigator.of(context).pop();
  }

  void _onConnTap() {
    if (_ble.state == ConnectionState.connected) {
      _ble.disconnect();
    } else if (_ble.state == ConnectionState.disconnected) {
      // Cancel a pending retry first, or it fights the picker's scan.
      if (_ble.autoReconnecting) _ble.disconnect();
      showModalBottomSheet(
        context: context,
        backgroundColor: Palette.card,
        isScrollControlled: true,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
        ),
        builder: (_) => DevicePickerSheet(ble: _ble),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final (label, color) = _ble.autoReconnecting
        ? ('RECONNECTING...', Palette.warn)
        : switch (_ble.state) {
            ConnectionState.connected => ('DISCONNECT', Palette.success),
            ConnectionState.connecting => ('CONNECTING...', Palette.warn),
            ConnectionState.scanning => ('SCANNING...', Palette.warn),
            ConnectionState.disconnected => ('CONNECT', Palette.danger),
          };
    return PopScope(
      canPop: !_testRunning,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _confirmLeave();
      },
      child: Scaffold(
        backgroundColor: Palette.bg,
        appBar: AppBar(
          backgroundColor: Palette.card,
          elevation: 0,
          title: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Station Test',
                  style: TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w900,
                      color: Palette.accent)),
              Text(_ble.deviceName ?? 'Not Connected',
                  style: TextStyle(fontSize: 11, color: Palette.textDim)),
            ],
          ),
          actions: [
            Padding(
              padding: const EdgeInsets.only(right: 12),
              child: TextButton(
                onPressed: _onConnTap,
                style: TextButton.styleFrom(
                  backgroundColor: color,
                  foregroundColor:
                      color == Palette.warn ? Colors.black : Colors.white,
                  shape: const StadiumBorder(),
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                ),
                child: Text(label,
                    style: const TextStyle(
                        fontSize: 11, fontWeight: FontWeight.w700)),
              ),
            ),
          ],
        ),
        body: TestTab(ble: _ble),
      ),
    );
  }
}

class TestTab extends StatefulWidget {
  final BleService ble;
  const TestTab({super.key, required this.ble});

  @override
  State<TestTab> createState() => _TestTabState();
}

class _TestTabState extends State<TestTab> {
  bool _lockTests = false;
  bool _relockTest = false;
  final _rawCtrl = TextEditingController();
  String _rawReply = '';
  GoldenConfig _golden = const GoldenConfig({});
  String _goldenFor = '';

  static const _kEngineer = 'test_engineer';
  final _engineerCtrl = TextEditingController();
  final _notesCtrl = TextEditingController();
  bool _sharing = false;

  BleService get ble => widget.ble;

  @override
  void initState() {
    super.initState();
    ble.addListener(_refresh);
    ble.selfTest.addListener(_refresh);
    ble.soak.addListener(_refresh);
    ble.link.addListener(_refresh);
    ble.site.addListener(_refresh);
    SharedPreferences.getInstance().then((p) {
      if (mounted) _engineerCtrl.text = p.getString(_kEngineer) ?? '';
    });
  }

  @override
  void dispose() {
    ble.removeListener(_refresh);
    ble.selfTest.removeListener(_refresh);
    ble.soak.removeListener(_refresh);
    ble.link.removeListener(_refresh);
    ble.site.removeListener(_refresh);
    _rawCtrl.dispose();
    _engineerCtrl.dispose();
    _notesCtrl.dispose();
    super.dispose();
  }

  void _refresh() {
    if (!mounted) return;
    // Notes come back with the saved checklist, or go with a new station.
    if (_notesCtrl.text != ble.site.notes) _notesCtrl.text = ble.site.notes;
    final sid = (ble.stationInfo?['station_id'] ?? '').toString();
    if (sid.isNotEmpty && sid != _goldenFor) {
      _goldenFor = sid;
      GoldenStore.load(sid).then((g) {
        if (mounted) setState(() => _golden = g);
      });
    }
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final connected = ble.state == ConnectionState.connected;
    return ListView(
      padding: const EdgeInsets.fromLTRB(14, 14, 14, 28),
      children: [
        if (!connected) _notConnectedCard(),
        _healthCard(connected),
        _sensorCard(connected),
        _selfTestCard(connected),
        _linkCard(),
        _soakCard(connected),
        _configAuditCard(connected),
        _checklistCard(),
        _reportCard(),
        _rawCommandCard(connected),
      ],
    );
  }

  // ── shared chrome ──────────────────────────────────────────

  Widget _panel({required String title, Widget? action, required Widget child}) {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Palette.card,
        border: Border.all(color: Palette.border),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(title,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 0.6,
                      color: Palette.textDim,
                    )),
              ),
              if (action != null) action,
            ],
          ),
          const SizedBox(height: 10),
          // Own Material, so taps on the switches show on the card colour.
          Material(type: MaterialType.transparency, child: child),
        ],
      ),
    );
  }

  Color _statusColor(CheckStatus s) {
    switch (s) {
      case CheckStatus.pass:    return Palette.success;
      case CheckStatus.fail:    return Palette.danger;
      case CheckStatus.warn:    return Palette.warn;
      case CheckStatus.running: return Palette.accent;
      case CheckStatus.skip:    return Palette.textDim;
    }
  }

  Widget _badge(CheckStatus s) {
    final c = _statusColor(s);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: c.withValues(alpha: 0.15),
        borderRadius: BorderRadius.circular(5),
        border: Border.all(color: c.withValues(alpha: 0.5)),
      ),
      child: Text(s.label,
          style: TextStyle(
            fontSize: 9,
            fontWeight: FontWeight.w800,
            color: c,
            fontFamily: AppFonts.mono,
          )),
    );
  }

  Widget _resultRow(CheckResult r) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(width: 52, child: _badge(r.status)),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(r.name,
                    style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: Palette.text)),
                if (r.detail.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(r.detail,
                        style: TextStyle(
                            fontSize: 10.5,
                            color: Palette.textDim,
                            fontFamily: AppFonts.mono)),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _notConnectedCard() => _panel(
        title: 'NOT CONNECTED',
        child: Text(
          'Connect to a station before running any test. Everything on this '
          'screen reads the live link.',
          style: TextStyle(fontSize: 12, color: Palette.textDim),
        ),
      );

  Widget _hint(String t) => Text(t,
      style: TextStyle(fontSize: 10.5, height: 1.4, color: Palette.textDim));

  Widget _subhead(String t) => Padding(
        padding: const EdgeInsets.only(top: 10, bottom: 2),
        child: Text(t,
            style: TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.w800,
                color: Palette.textDim)),
      );

  // ── health and Master ──────────────────────────────────────

  Widget _healthCard(bool connected) {
    final s = ble.site;
    return _panel(
      title: 'HEALTH AND MASTER CHECK',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ElevatedButton.icon(
            onPressed: !connected || s.running
                ? null
                : () => s.runChecks(
                      refresh: () async {
                        await ble.readStationInfo();
                        await ble.readHealth();
                      },
                      info: () => ble.stationInfo,
                      health: () => ble.health,
                      fitted: () => ble.fittedPods,
                      connected: () =>
                          ble.state == ConnectionState.connected,
                    ),
            icon: Icon(s.running ? Icons.hourglass_top : Icons.play_arrow,
                size: 18),
            label: Text(
                s.running ? 'CHECKING... ${s.secondsLeft} s' : 'RUN CHECK',
                style:
                    const TextStyle(fontSize: 12, fontWeight: FontWeight.w800)),
          ),
          if (s.station.isNotEmpty) ...[
            _subhead('STATION'),
            for (final r in s.station) _resultRow(r),
          ],
          if (s.master.isNotEmpty) ...[
            _subhead('MASTER'),
            for (final r in s.master) _resultRow(r),
          ],
          const SizedBox(height: 8),
          _hint('Takes up to 45 s, because the Master data has to change once '
              'to prove it is live.'),
        ],
      ),
    );
  }

  // ── cabinet sensors ────────────────────────────────────────

  Widget _sensorCard(bool connected) {
    final s = ble.site;
    final on = s.sensors.active;
    return _panel(
      title: 'SENSOR TEST',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          on
              ? OutlinedButton(
                  onPressed: s.stopSensors,
                  child: const Text('FINISH', style: TextStyle(fontSize: 12)))
              : ElevatedButton.icon(
                  onPressed: connected
                      ? () => s.startSensors(ble.health, ble.readHealth)
                      : null,
                  icon: const Icon(Icons.sensors, size: 18),
                  label: const Text('START SENSOR TEST',
                      style: TextStyle(
                          fontSize: 12, fontWeight: FontWeight.w800)),
                ),
          if (s.sensors.latest != null) ...[
            const SizedBox(height: 8),
            for (final r in s.sensors.results()) _resultRow(r),
          ],
          const SizedBox(height: 8),
          _hint('Press start, then test each sensor:\n'
              '- Temperature: breathe on it\n'
              '- Water: wet the probe, then dry it\n'
              '- Smoke: use test spray, then let it clear\n'
              'A change can take about 15 s to show here. These are real '
              'alarms, so the server will see them too.'),
        ],
      ),
    );
  }

  // ── site checklist ─────────────────────────────────────────

  Widget _checklistCard() {
    final s = ble.site;
    final ready = s.stationId.isNotEmpty;
    Widget choice(String item, bool ok, String label) {
      final sel = s.ticks[item] == ok;
      final c = ok ? Palette.success : Palette.danger;
      return Padding(
        padding: const EdgeInsets.only(left: 6),
        child: OutlinedButton(
          onPressed: ready ? () => s.tick(item, ok) : null,
          style: OutlinedButton.styleFrom(
            minimumSize: const Size(0, 36),
            padding: const EdgeInsets.symmetric(horizontal: 10),
            backgroundColor: sel ? c.withValues(alpha: 0.2) : null,
            foregroundColor: sel ? c : Palette.textDim,
            side: BorderSide(color: sel ? c : Palette.border),
          ),
          child: Text(label,
              style:
                  const TextStyle(fontSize: 10, fontWeight: FontWeight.w800)),
        ),
      );
    }

    return _panel(
      title: 'SITE CHECKLIST  ${s.ticks.length}/${kChecklist.length}',
      action: s.ticks.isEmpty && s.notes.isEmpty
          ? null
          : TextButton(
              onPressed: s.clearChecklist,
              child: const Text('CLEAR', style: TextStyle(fontSize: 10))),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final e in kChecklist.entries)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 3),
              child: Row(children: [
                Expanded(
                    child: Text(e.value,
                        style: TextStyle(fontSize: 12, color: Palette.text))),
                choice(e.key, true, 'OK'),
                choice(e.key, false, 'PROBLEM'),
              ]),
            ),
          const SizedBox(height: 8),
          TextField(
            controller: _notesCtrl,
            enabled: ready,
            minLines: 2,
            maxLines: 5,
            maxLength: 1000,
            onChanged: s.setNotes,
            style: TextStyle(fontSize: 12, color: Palette.text),
            decoration: const InputDecoration(
                labelText: 'Notes for the report',
                isDense: true,
                border: OutlineInputBorder()),
          ),
          _hint(ready
              ? 'Saved on this phone for 24 hours.'
              : 'Connect to a station first.'),
        ],
      ),
    );
  }

  // ── report ─────────────────────────────────────────────────

  Widget _reportCard() {
    final s = ble.site;
    final ready = s.stationId.isNotEmpty;
    final missing = s.missing(ble.selfTest);
    final v = SiteTest.verdict(_sections(), missing);
    final c = switch (v) {
      Verdict.pass => Palette.success,
      Verdict.fail => Palette.danger,
      Verdict.incomplete => Palette.warn,
    };
    return _panel(
      title: 'TEST REPORT',
      action: ready
          ? Text(v.label,
              style: TextStyle(
                  fontSize: 12, fontWeight: FontWeight.w900, color: c))
          : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (ready && missing.isNotEmpty) ...[
            for (final m in missing)
              Padding(
                padding: const EdgeInsets.only(bottom: 3),
                child: Text('- $m',
                    style: TextStyle(fontSize: 11.5, color: Palette.warn)),
              ),
            const SizedBox(height: 8),
          ],
          TextField(
            controller: _engineerCtrl,
            onChanged: (t) => SharedPreferences.getInstance()
                .then((p) => p.setString(_kEngineer, t.trim())),
            style: TextStyle(fontSize: 12, color: Palette.text),
            decoration: const InputDecoration(
                labelText: 'Engineer name',
                isDense: true,
                border: OutlineInputBorder()),
          ),
          const SizedBox(height: 10),
          ElevatedButton.icon(
            onPressed: ready && !_sharing ? _shareReport : null,
            icon: const Icon(Icons.picture_as_pdf_outlined, size: 18),
            label: Text(_sharing ? 'MAKING PDF...' : 'SHARE PDF REPORT',
                style:
                    const TextStyle(fontSize: 12, fontWeight: FontWeight.w800)),
          ),
        ],
      ),
    );
  }

  List<ReportSection> _sections() => ble.site.sections(
      ble.selfTest, ble.soak, ble.link, _golden.audit(ble.params));

  Future<void> _shareReport() async {
    final messenger = ScaffoldMessenger.of(context);
    void say(String m) => messenger.showSnackBar(SnackBar(content: Text(m)));
    if (_engineerCtrl.text.trim().isEmpty) {
      say('Enter the engineer name first.');
      return;
    }
    setState(() => _sharing = true);
    try {
      final s = ble.site;
      final sections = _sections(), missing = s.missing(ble.selfTest);
      final report = TestReport(
        stationId: s.stationId,
        firmware: s.firmware,
        masterVersion: s.masterVersion,
        engineer: _engineerCtrl.text.trim(),
        notes: s.notes,
        appVersion: UpdateChecker.currentVersion,
        at: DateTime.now(),
        verdict: SiteTest.verdict(sections, missing),
        missing: missing,
        sections: sections,
      );
      final dir = await getTemporaryDirectory();
      final f = File('${dir.path}/${report.fileName}');
      await f.writeAsBytes(await report.toPdf());
      await Share.shareXFiles([XFile(f.path, mimeType: 'application/pdf')],
          subject: 'Station test ${report.stationId}: ${report.verdict.label}');
    } catch (e) {
      say('Could not make the report: $e');
    } finally {
      if (mounted) setState(() => _sharing = false);
    }
  }

  // ── B: link quality ────────────────────────────────────────

  Widget _linkCard() {
    final link = ble.link;
    return _panel(
      title: 'LINK QUALITY',
      action: TextButton(
        onPressed: () => link.reset(),
        child: const Text('RESET', style: TextStyle(fontSize: 10)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final c in LinkChannel.values) _channelRow(c),
          const SizedBox(height: 8),
          Divider(color: Palette.border, height: 1),
          const SizedBox(height: 8),
          _kv('Session', _fmtDur(link.sessionLength)),
          _kv('Worst gap', '${(link.worstGap.inMilliseconds / 1000).toStringAsFixed(1)} s'),
          _kv('Stalls over ${LinkMonitor.gapLimit.inSeconds}s', '${link.totalStalls}'),
          _kv('Disconnects', '${link.disconnects}'),
          if (link.rssiLast != null)
            _kv('RSSI',
                '${link.rssiLast} dBm  (avg ${link.rssiAvg!.toStringAsFixed(0)}, '
                'min ${link.rssiMin}, max ${link.rssiMaxSeen})'),
          if (link.events.isNotEmpty) ...[
            const SizedBox(height: 10),
            Text('DROPOUT LOG',
                style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w800,
                    color: Palette.textDim)),
            const SizedBox(height: 6),
            Container(
              constraints: const BoxConstraints(maxHeight: 150),
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: Palette.dataBg,
                borderRadius: BorderRadius.circular(6),
              ),
              child: ListView(
                shrinkWrap: true,
                children: link.events.reversed
                    .map((e) => Text(e.line,
                        style: TextStyle(
                            fontSize: 10,
                            fontFamily: AppFonts.mono,
                            color: e.kind == 'gap'
                                ? Palette.warn
                                : Palette.danger)))
                    .toList(),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _channelRow(LinkChannel c) {
    final s = ble.link.stats[c]!;
    final fresh = ble.link.freshness(c);
    Color col;
    String ageTxt;
    switch (fresh) {
      case Freshness.live:
        col = Palette.success;
        ageTxt = '${s.age!.inMilliseconds} ms ago';
        break;
      case Freshness.stale:
        col = Palette.warn;
        ageTxt = 'STALE ${s.age!.inSeconds}s';
        break;
      case Freshness.dead:
        col = Palette.danger;
        ageTxt = 'NO DATA ${s.age!.inSeconds}s';
        break;
      case Freshness.none:
        col = Palette.textDim;
        ageTxt = 'never seen';
        break;
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          Container(width: 8, height: 8,
              decoration: BoxDecoration(color: col, shape: BoxShape.circle)),
          const SizedBox(width: 8),
          Expanded(
              child: Text(c.label,
                  style: TextStyle(fontSize: 12, color: Palette.text))),
          if (c.isOneHertz)
            Text('${s.hz.toStringAsFixed(2)} Hz  ',
                style: TextStyle(
                    fontSize: 11,
                    fontFamily: AppFonts.mono,
                    color: s.count > 1 && s.hz < LinkMonitor.minHz
                        ? Palette.danger
                        : Palette.text)),
          Text(ageTxt,
              style: TextStyle(
                  fontSize: 10, fontFamily: AppFonts.mono, color: col)),
        ],
      ),
    );
  }

  Widget _kv(String k, String v) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(k, style: TextStyle(fontSize: 11, color: Palette.textDim)),
            Text(v,
                style: TextStyle(
                    fontSize: 11,
                    fontFamily: AppFonts.mono,
                    fontWeight: FontWeight.w700,
                    color: Palette.text)),
          ],
        ),
      );

  static String _fmtDur(Duration d) {
    final h = d.inHours, m = d.inMinutes % 60, s = d.inSeconds % 60;
    if (h > 0) return '${h}h ${m}m';
    if (m > 0) return '${m}m ${s}s';
    return '${s}s';
  }

  // ── A: self-test ───────────────────────────────────────────

  Widget _selfTestCard(bool connected) {
    final t = ble.selfTest;
    return _panel(
      title: 'SELF-TEST',
      action: t.hasRun
          ? _badge(t.verdictPass ? CheckStatus.pass : CheckStatus.fail)
          : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SwitchListTile.adaptive(
            dense: true,
            contentPadding: EdgeInsets.zero,
            value: _lockTests,
            onChanged: t.running ? null : (v) => setState(() => _lockTests = v),
            title: Text('Include lock cycle test',
                style: TextStyle(fontSize: 12, color: Palette.text)),
            subtitle: Text('Physically opens every door, one at a time',
                style: TextStyle(fontSize: 10, color: Palette.warn)),
          ),
          SwitchListTile.adaptive(
            dense: true,
            contentPadding: EdgeInsets.zero,
            value: _relockTest,
            onChanged: t.running ? null : (v) => setState(() => _relockTest = v),
            title: Text('Include auto-relock test',
                style: TextStyle(fontSize: 12, color: Palette.text)),
            subtitle: Text('Opens one door and waits 15 s for it to relock',
                style: TextStyle(fontSize: 10, color: Palette.warn)),
          ),
          const SizedBox(height: 6),
          Row(children: [
            Expanded(
              child: ElevatedButton.icon(
                onPressed: (!connected || t.running) ? null : _startSelfTest,
                icon: Icon(t.running ? Icons.hourglass_top : Icons.play_arrow,
                    size: 18),
                label: Text(t.running ? 'RUNNING...' : 'RUN SELF-TEST',
                    style: const TextStyle(
                        fontSize: 12, fontWeight: FontWeight.w800)),
              ),
            ),
            if (t.running) ...[
              const SizedBox(width: 8),
              OutlinedButton(
                onPressed: t.cancel,
                child: const Text('STOP', style: TextStyle(fontSize: 11)),
              ),
            ],
          ]),
          if (t.steps.isNotEmpty) ...[
            const SizedBox(height: 10),
            Text(
              '${t.passed} pass  ${t.failed} fail  ${t.warned} warn  ${t.skipped} skip',
              style: TextStyle(
                  fontSize: 11,
                  fontFamily: AppFonts.mono,
                  color: Palette.textDim),
            ),
            const SizedBox(height: 4),
            for (final s in t.steps) _resultRow(s.toResult()),
            if (t.integrity.isNotEmpty) ...[
              const SizedBox(height: 6),
              Divider(color: Palette.border, height: 1),
              const SizedBox(height: 6),
              for (final r in t.integrity) _resultRow(r),
            ],
          ],
        ],
      ),
    );
  }

  Future<void> _startSelfTest() async {
    if (_lockTests || _relockTest) {
      final ok = await _confirmDoors();
      if (ok != true) return;
    }
    final ctx = TestContext(
      totalPods: ble.totalPods,
      expectedCells: ble.expectedCells,
      send: ble.sendAndAwait,
      selectPod: ble.selectPod,
      readPodDetail: ble.readPodDetail,
      podDetail: () => ble.podDetail,
      locks: () => ble.locks,
      healthTs: () => ble.health?.ts,
      stationInfo: () => ble.stationInfo,
      link: ble.link,
      includeLockTests: _lockTests,
      includeRelockTest: _relockTest,
    );
    await ble.selfTest.run(ctx);
  }

  Future<bool?> _confirmDoors() {
    return showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        backgroundColor: Palette.card,
        title: Text('OPEN CABINET DOORS?',
            style: TextStyle(
                fontSize: 14, fontWeight: FontWeight.w800, color: Palette.danger)),
        content: Text(
          'This test will physically unlock pods on this station, one after '
          'another.\n\nMake sure nobody is working at the cabinet and that no '
          'battery is mid-swap before continuing.',
          style: TextStyle(fontSize: 12, color: Palette.text),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(c, false),
              child: const Text('CANCEL')),
          ElevatedButton(
            onPressed: () => Navigator.pop(c, true),
            style: ElevatedButton.styleFrom(backgroundColor: Palette.danger),
            child: const Text('OPEN DOORS'),
          ),
        ],
      ),
    );
  }

  // ── B4: soak ───────────────────────────────────────────────

  Widget _soakCard(bool connected) {
    final s = ble.soak;
    return _panel(
      title: 'SOAK TEST',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (s.running) ...[
            LinearProgressIndicator(
              value: s.progress,
              minHeight: 6,
              backgroundColor: Palette.dataBg,
              color: Palette.accent,
            ),
            const SizedBox(height: 8),
            _kv('Elapsed', '${_fmtDur(s.elapsed)} of ${_fmtDur(s.target)}'),
          ],
          if (!s.running && s.startedAt != null)
            _kv('Last run', _fmtDur(s.elapsed)),
          const SizedBox(height: 8),
          if (!s.running)
            Row(children: [
              for (final mins in const [30, 120, 480])
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: OutlinedButton(
                    onPressed: connected
                        ? () => ble.soak.start(ble.link, Duration(minutes: mins))
                        : null,
                    child: Text(mins >= 60 ? '${mins ~/ 60}h' : '${mins}m',
                        style: const TextStyle(fontSize: 11)),
                  ),
                ),
            ])
          else
            OutlinedButton(
              onPressed: ble.soak.stop,
              child: const Text('STOP SOAK', style: TextStyle(fontSize: 11)),
            ),
          if (s.startedAt != null) ...[
            const SizedBox(height: 8),
            for (final r in s.results(ble.link)) _resultRow(r),
          ],
          const SizedBox(height: 6),
          Text(
            'Leave the phone connected and awake. This is the step that finds '
            'the intermittent faults a two minute check always misses.',
            style: TextStyle(fontSize: 10.5, color: Palette.textDim),
          ),
        ],
      ),
    );
  }

  // ── D4: config audit ───────────────────────────────────────

  Widget _configAuditCard(bool connected) {
    final sid = (ble.stationInfo?['station_id'] ?? '').toString();
    final rows = _golden.audit(ble.params);
    return _panel(
      title: 'CONFIG AUDIT',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(children: [
            Expanded(
              child: OutlinedButton(
                onPressed: connected ? ble.requestParams : null,
                child: const Text('READ PARAMS', style: TextStyle(fontSize: 11)),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: OutlinedButton(
                onPressed: (ble.params == null || sid.isEmpty)
                    ? null
                    : () async {
                        await GoldenStore.saveFrom(sid, ble.params!);
                        final g = await GoldenStore.load(sid);
                        if (mounted) setState(() => _golden = g);
                      },
                child: const Text('SAVE AS GOLDEN',
                    style: TextStyle(fontSize: 11)),
              ),
            ),
          ]),
          const SizedBox(height: 8),
          for (final r in rows) _resultRow(r),
          if (_golden.expected.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: TextButton(
                onPressed: () async {
                  await GoldenStore.clear(sid);
                  if (mounted) setState(() => _golden = const GoldenConfig({}));
                },
                child: const Text('FORGET GOLDEN PROFILE',
                    style: TextStyle(fontSize: 10)),
              ),
            ),
          Text(
            'Passwords are masked by the gateway, so only SSID, broker, port '
            'and user are audited.',
            style: TextStyle(fontSize: 10, color: Palette.textDim),
          ),
        ],
      ),
    );
  }

  // ── E1: raw command box ────────────────────────────────────

  Widget _rawCommandCard(bool connected) {
    return _panel(
      title: 'RAW COMMAND',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: _rawCtrl,
            style: TextStyle(
                fontSize: 12, fontFamily: AppFonts.mono, color: Palette.text),
            decoration: InputDecoration(
              isDense: true,
              hintText: '{"cmd":"get_params"}',
              hintStyle: TextStyle(
                  fontSize: 11,
                  fontFamily: AppFonts.mono,
                  color: Palette.textDim),
              border: const OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 8),
          ElevatedButton(
            onPressed: connected
                ? () async {
                    final payload = _rawCtrl.text.trim();
                    if (payload.isEmpty) return;
                    setState(() => _rawReply = 'waiting...');
                    final r = await ble.sendAndAwait(payload);
                    if (!mounted) return;
                    setState(() => _rawReply = r == null
                        ? 'no reply within timeout'
                        : const JsonEncoder.withIndent('  ').convert(r));
                  }
                : null,
            child: const Text('SEND', style: TextStyle(fontSize: 12)),
          ),
          if (_rawReply.isNotEmpty) ...[
            const SizedBox(height: 8),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: Palette.dataBg,
                borderRadius: BorderRadius.circular(6),
              ),
              child: SelectableText(_rawReply,
                  style: TextStyle(
                      fontSize: 10.5,
                      fontFamily: AppFonts.mono,
                      color: Palette.text)),
            ),
          ],
          const SizedBox(height: 6),
          Text(
            'Anything the firmware accepts, without waiting for a new app '
            'build. Writes straight to the Command characteristic.',
            style: TextStyle(fontSize: 10, color: Palette.textDim),
          ),
        ],
      ),
    );
  }
}
