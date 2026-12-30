// ignore_for_file: use_build_context_synchronously

import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'dart:io';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:share_plus/share_plus.dart';
import 'package:path_provider/path_provider.dart';
import 'package:fl_chart/fl_chart.dart';
import 'app_profile.dart';
import 'faults.dart';
import 'firmware.dart';
import 'firmware_screen.dart';
import 'fixes.dart';
import 'mesh.dart';
import 'health.dart';
import 'theme.dart';
import 'sections.dart';
import 'testkit.dart';

// ══════════════════════════════════════════════════════════════
//  BLE UUIDs — must match BLE_handler.h
// ══════════════════════════════════════════════════════════════
/// Firmware's pod-array cap (BLE_MAX_PODS in src/BLE_Handler/BLE_handler.h).
/// This is the ceiling Pod Select accepts — NOT the number of pods that exist,
/// which is a runtime value the gateway reports as total_pods.
///
/// Twelve, to match the 12-pod station hardware. The pager falls back to this
/// before the first summary arrives; once the gateway reports total_pods the
/// runtime value takes over.
const int kBleMaxPods = 12;

class BleUuids {
  static final svcInfo     = Guid('e1ec0001-1234-4321-abcd-0123456789ab');
  static final svcPod      = Guid('e1ec0002-1234-4321-abcd-0123456789ab');
  static final svcControl  = Guid('e1ec0003-1234-4321-abcd-0123456789ab');
  static final svcDiag     = Guid('e1ec0004-1234-4321-abcd-0123456789ab');
  static final svcOta      = Guid('e1ec0005-1234-4321-abcd-0123456789ab');
  static final charOtaCtrl = Guid('e1ec0501-1234-4321-abcd-0123456789ab');
  static final charOtaData = Guid('e1ec0502-1234-4321-abcd-0123456789ab');
  static final charStation = Guid('e1ec0101-1234-4321-abcd-0123456789ab');
  static final charSummary = Guid('e1ec0201-1234-4321-abcd-0123456789ab');
  static final charSelect  = Guid('e1ec0202-1234-4321-abcd-0123456789ab');
  static final charDetail  = Guid('e1ec0203-1234-4321-abcd-0123456789ab');
  static final charCommand = Guid('e1ec0301-1234-4321-abcd-0123456789ab');
  static final charResponse= Guid('e1ec0302-1234-4321-abcd-0123456789ab');
  static final charFaults  = Guid('e1ec0401-1234-4321-abcd-0123456789ab');
  // Added with the connect-snapshot firmware. Both are OPTIONAL: an older
  // gateway simply does not expose them and the app must still work.
  static final charLocks   = Guid('e1ec0204-1234-4321-abcd-0123456789ab');
  static final charHealth  = Guid('e1ec0402-1234-4321-abcd-0123456789ab');
}

// ══════════════════════════════════════════════════════════════
//  Theme System — Dark + Light palettes
// ══════════════════════════════════════════════════════════════
class _Colors {
  final Color bg, card, border, accent, text, textDim;
  final Color success, warn, danger;
  final Color volt, curr, soc, soh, temp, cycle, cap;
  final Color dataBg, logBg;
  const _Colors({
    required this.bg, required this.card, required this.border, required this.accent,
    required this.text, required this.textDim,
    required this.success, required this.warn, required this.danger,
    required this.volt, required this.curr, required this.soc, required this.soh,
    required this.temp, required this.cycle, required this.cap,
    required this.dataBg, required this.logBg,
  });
}

final _darkColors = _Colors(
  bg: AppTokens.dark.bg,            // --bg      #0D0D0F
  card: AppTokens.dark.card,        // --card    #17171C
  border: AppTokens.dark.border,    // --border  rgba(255,255,255,.09)
  accent: AppTokens.dark.gold,      // --gold    #C9A96E
  text: AppTokens.dark.text,        // --text
  textDim: AppTokens.dark.textMid,  // --text-mid
  success: AppTokens.dark.green,    // --green   #22D3A4
  warn: AppTokens.dark.amber,       // --amber   #F59E0B
  danger: AppTokens.dark.red,       // --red     #FF6B6B
  // Data series. The first five ride the stylesheet's own ramp; cycle and
  // cap are the two extra hues the web app never needed, tuned to sit in it.
  volt: AppTokens.dark.blue,        // --blue    #818CF8
  curr: AppTokens.dark.amber,
  soc: AppTokens.dark.green,
  soh: AppTokens.dark.goldMid,
  temp: AppTokens.dark.red,
  cycle: const Color(0xFF8B8B9A),
  cap: const Color(0xFF5EC8D8),
  dataBg: AppTokens.dark.card2,     // --card-2  #1E1E25
  logBg: AppTokens.dark.console,    // .console  #08080A
);

final _lightColors = _Colors(
  bg: AppTokens.light.bg,           // --bg      #F7F6F3
  card: AppTokens.light.card,       // --card    #ffffff
  border: AppTokens.light.border,   // --border  #e5e7eb
  accent: AppTokens.light.gold,     // --gold    #D4654A (terracotta, not gold)
  text: AppTokens.light.text,       // --text    #111827
  textDim: AppTokens.light.textMid, // --text-mid #4b5563
  success: AppTokens.light.green,   // --green   #15803d
  warn: AppTokens.light.amber,      // --amber   #b45309
  danger: AppTokens.light.red,      // --red     #dc2626
  volt: AppTokens.light.blue,       // --blue    #4f46e5
  curr: AppTokens.light.amber,
  soc: AppTokens.light.green,
  soh: AppTokens.light.goldDark,
  temp: AppTokens.light.red,
  cycle: const Color(0xFF6B7280),
  cap: const Color(0xFF0E7490),
  dataBg: AppTokens.light.card2,    // --card-2  #F4F3EF
  logBg: AppTokens.light.console,   // .console  #faf9f6
);

/// Theme controller — notifier-driven so toggle rebuilds entire app.
final ValueNotifier<ThemeMode> themeModeNotifier = ValueNotifier(ThemeMode.dark);

/// Legacy Palette class kept as read-only bridge to active theme.
/// Widgets read `Palette.bg` etc., which returns the currently-active theme's color.
class Palette {
  static _Colors get _c => themeModeNotifier.value == ThemeMode.light ? _lightColors : _darkColors;
  static Color get bg      => _c.bg;
  static Color get card    => _c.card;
  static Color get border  => _c.border;
  static Color get accent  => _c.accent;
  static Color get text    => _c.text;
  static Color get textDim => _c.textDim;
  static Color get success => _c.success;
  static Color get warn    => _c.warn;
  static Color get danger  => _c.danger;
  static Color get volt    => _c.volt;
  static Color get curr    => _c.curr;
  static Color get soc     => _c.soc;
  static Color get soh     => _c.soh;
  static Color get temp    => _c.temp;
  static Color get cycle   => _c.cycle;
  static Color get cap     => _c.cap;
  static Color get dataBg  => _c.dataBg;
  static Color get logBg   => _c.logBg;
}

Future<void> loadSavedTheme() async {
  final prefs = await SharedPreferences.getInstance();
  final saved = prefs.getString('bss_theme');
  if (saved == 'light') themeModeNotifier.value = ThemeMode.light;
}

Future<void> toggleTheme(ThemeMode mode) async {
  themeModeNotifier.value = mode;
  final prefs = await SharedPreferences.getInstance();
  await prefs.setString('bss_theme', mode == ThemeMode.light ? 'light' : 'dark');
}

// Developer mode — gates visibility of the Log tab (verbose BLE traffic).
final ValueNotifier<bool> devModeNotifier = ValueNotifier(false);

Future<void> loadDevMode() async {
  final prefs = await SharedPreferences.getInstance();
  devModeNotifier.value = prefs.getBool('bss_dev_mode') ?? false;
}

Future<void> setDevMode(bool v) async {
  devModeNotifier.value = v;
  final prefs = await SharedPreferences.getInstance();
  await prefs.setBool('bss_dev_mode', v);
}

// ══════════════════════════════════════════════════════════════
//  Alarm thresholds — persist via SharedPreferences
// ══════════════════════════════════════════════════════════════
class AlarmThresholds {
  static final ValueNotifier<AlarmThresholds> notifier = ValueNotifier(AlarmThresholds());

  double overTempC = 55.0;
  double underSocPct = 15.0;
  double cellDeltaMv = 200.0;
  bool enabled = true;

  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    overTempC    = prefs.getDouble('alarm_over_temp')  ?? 55.0;
    underSocPct  = prefs.getDouble('alarm_under_soc')  ?? 15.0;
    cellDeltaMv  = prefs.getDouble('alarm_cell_delta') ?? 200.0;
    enabled      = prefs.getBool('alarm_enabled')      ?? true;
    notifier.value = this;
  }

  Future<void> save() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble('alarm_over_temp',  overTempC);
    await prefs.setDouble('alarm_under_soc',  underSocPct);
    await prefs.setDouble('alarm_cell_delta', cellDeltaMv);
    await prefs.setBool('alarm_enabled',       enabled);
    // Force notifier to rebuild listeners with fresh instance
    notifier.value = AlarmThresholds()
      ..overTempC   = overTempC
      ..underSocPct = underSocPct
      ..cellDeltaMv = cellDeltaMv
      ..enabled     = enabled;
  }
}

final AlarmThresholds alarmThresholds = AlarmThresholds();

// ══════════════════════════════════════════════════════════════
//  Station layout - how many bays are actually fitted
// ══════════════════════════════════════════════════════════════
//
// The master reports a fixed pod count regardless of what is installed, so a
// two-bay cabinet publishes four pods that will never answer and the app
// renders four permanent CRITICAL POD_OFFLINE faults. Standing red that can
// never be cleared teaches operators to ignore the fault screen, which is
// worse than showing nothing at all.
//
// Keyed by station id, because one phone serves a site of differently
// populated cabinets.
class StationLayout {
  static final ValueNotifier<int> revision = ValueNotifier(0);
  static final Map<String, int> _fitted = {};
  static final Map<String, int> _cells = {};

  static String _fKey(String sid) => 'fitted_pods_$sid';
  static String _cKey(String sid) => 'pack_cells_$sid';

  /// 0 means "not configured": every pod the station reports is treated as
  /// fitted, which is the old behaviour and the only safe default.
  static int fittedFor(String sid) => _fitted[sid] ?? 0;

  /// Cells per pack, 0 when unknown. Feeds the cell-count integrity check,
  /// which skips rather than guesses when this is unset.
  static int cellsFor(String sid) => _cells[sid] ?? 0;

  static Future<void> loadFor(String sid) async {
    if (sid.isEmpty || _fitted.containsKey(sid)) return;
    final p = await SharedPreferences.getInstance();
    _fitted[sid] = p.getInt(_fKey(sid)) ?? 0;
    _cells[sid] = p.getInt(_cKey(sid)) ?? 0;
    revision.value++;
  }

  static Future<void> setFitted(String sid, int n) async {
    if (sid.isEmpty) return;
    _fitted[sid] = n;
    final p = await SharedPreferences.getInstance();
    await p.setInt(_fKey(sid), n);
    revision.value++;
  }

  static Future<void> setCells(String sid, int n) async {
    if (sid.isEmpty) return;
    _cells[sid] = n;
    final p = await SharedPreferences.getInstance();
    await p.setInt(_cKey(sid), n);
    revision.value++;
  }
}

// ══════════════════════════════════════════════════════════════
//  Known devices — remember BSS gateways by MAC with custom labels
// ══════════════════════════════════════════════════════════════
class KnownDevice {
  final String mac;
  String name;       // last-known advertised name (e.g. BSSX_IDR001)
  String label;      // user-set label ("Warehouse A" etc.); empty = none
  DateTime lastSeen;

  KnownDevice({required this.mac, required this.name, required this.lastSeen, this.label = ''});

  Map<String, dynamic> toJson() => {
    'mac': mac, 'name': name, 'label': label,
    'last_seen': lastSeen.toIso8601String(),
  };

  factory KnownDevice.fromJson(Map<String, dynamic> j) => KnownDevice(
    mac: j['mac'] as String,
    name: (j['name'] ?? '') as String,
    label: (j['label'] ?? '') as String,
    lastSeen: DateTime.tryParse(j['last_seen'] ?? '') ?? DateTime.fromMillisecondsSinceEpoch(0),
  );
}

class KnownDevicesStore {
  static const _key = 'bss_known_devices';
  static const int maxCount = 10;
  static final ValueNotifier<List<KnownDevice>> notifier = ValueNotifier(<KnownDevice>[]);

  static Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_key);
    if (raw == null || raw.isEmpty) {
      notifier.value = [];
      return;
    }
    try {
      final list = (json.decode(raw) as List).cast<Map<String, dynamic>>();
      notifier.value = list.map(KnownDevice.fromJson).toList();
    } catch (_) {
      notifier.value = [];
    }
  }

  static Future<void> _persist() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_key, json.encode(notifier.value.map((d) => d.toJson()).toList()));
  }

  /// Upsert (by MAC). Refreshes last_seen and name; preserves label.
  static Future<void> remember({required String mac, required String name}) async {
    final list = List<KnownDevice>.from(notifier.value);
    final idx = list.indexWhere((d) => d.mac == mac);
    if (idx >= 0) {
      list[idx].name = name.isNotEmpty ? name : list[idx].name;
      list[idx].lastSeen = DateTime.now();
    } else {
      list.insert(0, KnownDevice(mac: mac, name: name, lastSeen: DateTime.now()));
    }
    // Cap size — oldest (by last_seen) dropped first
    if (list.length > maxCount) {
      list.sort((a, b) => b.lastSeen.compareTo(a.lastSeen));
      list.removeRange(maxCount, list.length);
    }
    notifier.value = list;
    await _persist();
  }

  static Future<void> setLabel(String mac, String label) async {
    final list = List<KnownDevice>.from(notifier.value);
    final idx = list.indexWhere((d) => d.mac == mac);
    if (idx < 0) return;
    list[idx].label = label;
    notifier.value = list;
    await _persist();
  }

  static Future<void> forget(String mac) async {
    final list = List<KnownDevice>.from(notifier.value)..removeWhere((d) => d.mac == mac);
    notifier.value = list;
    await _persist();
  }
}

// ══════════════════════════════════════════════════════════════
//  Exporter — save station snapshot as JSON / CSV and share
// ══════════════════════════════════════════════════════════════
class Exporter {
  /// Build a full snapshot (station info + pod summary + pod detail) as JSON string.
  static String buildJson(BleService ble) {
    final snap = {
      'exported_at':  DateTime.now().toIso8601String(),
      'app_version':  UpdateChecker.currentVersion,
      'station_info': ble.stationInfo,
      'pod_summary':  ble.podSummary,
      'selected_pod': ble.selectedPod,
      'pod_detail':   ble.podDetail,
    };
    const enc = JsonEncoder.withIndent('  ');
    return enc.convert(snap);
  }

  /// Pod Summary as CSV (one row per pod).
  static String buildCsv(BleService ble) {
    final pods = (ble.podSummary?['pods'] as List?) ?? const [];
    final sb = StringBuffer();
    sb.writeln('# Exported at ${DateTime.now().toIso8601String()}');
    sb.writeln('# Station: ${ble.stationInfo?['station_id'] ?? '--'}');
    sb.writeln('pod,voltage_V,current_A,soc_pct,soh_pct,temp_C,relay');
    for (final raw in pods) {
      if (raw is! Map) continue;
      final p = raw as Map<String, dynamic>;
      sb.writeln([
        p['pod'] ?? '',
        p['v'] ?? '',
        p['i'] ?? '',
        p['soc'] ?? '',
        p['soh'] ?? '',
        p['temp'] ?? '',
        p['relay'] ?? '',
      ].join(','));
    }
    return sb.toString();
  }

  static String _fileStem(BleService ble) {
    final sid = (ble.stationInfo?['station_id'] ?? 'BSS').toString().replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '');
    final ts = DateTime.now().toIso8601String().replaceAll(':', '-').split('.').first;
    return 'BSS_${sid}_$ts';
  }

  /// Write file and share via Android share sheet.
  static Future<void> share(BleService ble, {required bool asCsv}) async {
    final content = asCsv ? buildCsv(ble) : buildJson(ble);
    final ext = asCsv ? 'csv' : 'json';
    final stem = _fileStem(ble);
    final dir = await getTemporaryDirectory();
    final path = '${dir.path}/$stem.$ext';
    final f = File(path);
    await f.writeAsString(content);
    await Share.shareXFiles(
      [XFile(path, mimeType: asCsv ? 'text/csv' : 'application/json')],
      subject: 'BSS Gateway snapshot $stem',
    );
  }
}

// ══════════════════════════════════════════════════════════════
//  Main
// ══════════════════════════════════════════════════════════════
void main() => runBssApp(AppProfile.administrator);

Future<void> runBssApp(AppProfile profile) async {
  AppProfile.current = profile;
  WidgetsFlutterBinding.ensureInitialized();
  await loadSavedTheme();
  await loadDevMode();
  await alarmThresholds.load();
  await KnownDevicesStore.load();
  await UpdateChecker.init();
  runApp(const BssApp());
}

class BssApp extends StatelessWidget {
  const BssApp({super.key});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<ThemeMode>(
      valueListenable: themeModeNotifier,
      builder: (_, mode, __) {
        final isLight = mode == ThemeMode.light;
        Tone.light = isLight;   // keeps theme.dart's token lookups in step
        SystemChrome.setSystemUIOverlayStyle(SystemUiOverlayStyle(
          statusBarColor: Palette.card,
          statusBarIconBrightness: isLight ? Brightness.dark : Brightness.light,
        ));
        return MaterialApp(
          title: AppProfile.current.name,
          debugShowCheckedModeBanner: false,
          themeMode: mode,
          theme: _buildTheme(false),
          darkTheme: _buildTheme(true),
          home: AppProfile.current.requireLogin
              ? const LoginScreen()
              : const SectionScreen(),
        );
      },
    );
  }

  /// Appearance lives entirely in theme.dart, which is a port of the
  /// Electica Service stylesheet. Nothing about how the monitor behaves
  /// is decided here.
  ThemeData _buildTheme(bool dark) => buildAppTheme(dark);
}

// ══════════════════════════════════════════════════════════════
//  Login Screen
// ══════════════════════════════════════════════════════════════
class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key});
  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final _userCtrl = TextEditingController();
  final _passCtrl = TextEditingController();
  String _err = '';

  // Salted SHA-256 of "user:password", so the APK no longer ships the
  // passwords in readable form.
  //
  // Be clear about what this is and is not. It stops someone reading the
  // credentials straight out of `strings` on the APK. It does NOT make this
  // real authentication: the check still runs entirely on the phone, the
  // gateway verifies nothing, and anyone willing to patch the app walks
  // straight past it. Proper auth needs the station to hold the secret and
  // verify it over BLE - see doc/md/BLE_App_Feature_And_Test_Plan.md.
  //
  // That matters here because this app can open cabinet doors and rewrite
  // WiFi and MQTT settings.
  static const _salt = 'bss-gateway-monitor';
  static const _credHashes = <String>[
    // Jaytank
    '2864e4427e51483c218eec0257a0fe90223cfd18bf7c8745e51ef1a9f318d8d4',
    // admin
    'babdbd15ec17e167a0e3cfe8e4c454cb54cd1856d0ee458fa58ef8496670783b',
  ];

  static String _hash(String user, String pass) =>
      sha256.convert(utf8.encode('$_salt|$user|$pass')).toString();

  @override
  void initState() {
    super.initState();
    _checkSession();
  }

  Future<void> _checkSession() async {
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getBool('bss_auth') == true) {
      _goHome();
    }
  }

  void _doLogin() async {
    final u = _userCtrl.text.trim();
    final p = _passCtrl.text;
    final ok = _credHashes.contains(_hash(u, p));
    if (ok) {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('bss_auth', true);
      _goHome();
    } else {
      setState(() => _err = 'Invalid username or password');
      Future.delayed(const Duration(seconds: 3), () {
        if (mounted) setState(() => _err = '');
      });
    }
  }

  void _goHome() {
    Navigator.of(context).pushReplacement(
      MaterialPageRoute(builder: (_) => const SectionScreen()),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: Container(
            constraints: const BoxConstraints(maxWidth: 340),
            padding: const EdgeInsets.all(28),
            decoration: BoxDecoration(
              color: Palette.card,
              border: Border.all(color: Palette.border),
              borderRadius: BorderRadius.circular(16),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('BSS',
                  style: TextStyle(fontSize: 44, fontWeight: FontWeight.w900, color: Palette.accent, letterSpacing: 4)),
                Text(AppProfile.current.loginTitle,
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w900, color: Palette.text, letterSpacing: 1)),
                const SizedBox(height: 4),
                Text('Sign in to continue',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: Palette.textDim)),
                const SizedBox(height: 24),
                _inputField('Username', _userCtrl, false),
                const SizedBox(height: 10),
                _inputField('Password', _passCtrl, true),
                const SizedBox(height: 14),
                SizedBox(
                  width: double.infinity,
                  height: 48,
                  child: ElevatedButton(
                    onPressed: _doLogin,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Palette.accent,
                      foregroundColor: Colors.black,
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                    ),
                    child: const Text('LOGIN',
                      style: TextStyle(fontWeight: FontWeight.w900, letterSpacing: 2, fontSize: 15)),
                  ),
                ),
                if (_err.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Text(_err, style: TextStyle(color: Palette.danger, fontSize: 13)),
                  ),
                const SizedBox(height: 14),
                Text('v1.0 · BSS IoT Gateway ESP32-S3',
                  style: TextStyle(fontSize: 11, color: Palette.textDim, letterSpacing: 1)),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _inputField(String label, TextEditingController ctrl, bool obscure) {
    return TextField(
      controller: ctrl,
      obscureText: obscure,
      style: TextStyle(color: Palette.text, fontSize: 15),
      decoration: InputDecoration(
        hintText: label,
        hintStyle: TextStyle(color: Palette.textDim),
        filled: true,
        fillColor: Palette.dataBg,
        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(8),
          borderSide: BorderSide(color: Palette.border),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(8),
          borderSide: BorderSide(color: Palette.border),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(8),
          borderSide: BorderSide(color: Palette.accent),
        ),
      ),
      onSubmitted: (_) => _doLogin(),
    );
  }
}

// ══════════════════════════════════════════════════════════════
//  Update Checker — GitHub Releases
// ══════════════════════════════════════════════════════════════
class UpdateInfo {
  final String latestVersion;
  final String apkUrl;
  final String releaseNotes;
  final String releasePageUrl;
  UpdateInfo({required this.latestVersion, required this.apkUrl, required this.releaseNotes, required this.releasePageUrl});
}

/// When this APK was built, injected at build time:
///
///   flutter build apk --release --dart-define=BUILD_STAMP="$(date ...)"
///
/// Two APKs built from the same pubspec version are otherwise identical from
/// inside the app, which makes "did the new build actually install?" an
/// unanswerable question on a phone. The default marks a build that forgot
/// the flag, rather than quietly showing a wrong date.
const String kBuildStamp =
    String.fromEnvironment('BUILD_STAMP', defaultValue: 'local build');

class UpdateChecker {
  static const String repo = 'Tank-Jay/bss-gateway-monitor';
  static String _currentVersion = '1.0.0';
  static String _currentBuild = '0';

  static Future<void> init() async {
    try {
      final info = await PackageInfo.fromPlatform();
      _currentVersion = info.version;
      _currentBuild = info.buildNumber;
    } catch (_) {}
  }

  static String get currentVersion => _currentVersion;

  /// The `+N` half of the pubspec version.
  static String get currentBuild => _currentBuild;

  /// What to show the operator: `v1.8.0+26 · 2026-11-03 18:35`.
  static String get fullVersionLabel =>
      'v$_currentVersion+$_currentBuild · $kBuildStamp';

  static List<int> _parseVersion(String v) {
    // "v1.0.2-build8" -> [1, 0, 2];  "1.0.1" -> [1, 0, 1]
    var s = v.trim();
    if (s.startsWith('v') || s.startsWith('V')) s = s.substring(1);
    final dash = s.indexOf('-');
    if (dash >= 0) s = s.substring(0, dash);
    final plus = s.indexOf('+');
    if (plus >= 0) s = s.substring(0, plus);
    final parts = s.split('.').map((p) => int.tryParse(p.replaceAll(RegExp(r'[^0-9]'), '')) ?? 0).toList();
    while (parts.length < 3) parts.add(0);
    return parts;
  }

  static int _cmpVersion(String a, String b) {
    final pa = _parseVersion(a);
    final pb = _parseVersion(b);
    for (int i = 0; i < 3; i++) {
      if (pa[i] != pb[i]) return pa[i].compareTo(pb[i]);
    }
    return 0;
  }

  static Future<UpdateInfo?> check() async {
    if (!AppProfile.current.checkForUpdates) return null;
    try {
      final resp = await http
          .get(Uri.parse('https://api.github.com/repos/$repo/releases/latest'))
          .timeout(const Duration(seconds: 8));
      if (resp.statusCode != 200) return null;
      final data = json.decode(resp.body) as Map<String, dynamic>;
      final tag = (data['tag_name'] as String?) ?? '';
      final notes = (data['body'] as String?) ?? '';
      final htmlUrl = (data['html_url'] as String?) ?? '';
      final assets = (data['assets'] as List?) ?? [];
      String? apk;
      for (final a in assets) {
        final name = (a['name'] as String?) ?? '';
        if (name.endsWith('.apk')) {
          apk = a['browser_download_url'] as String?;
          break;
        }
      }
      if (apk == null || tag.isEmpty) return null;
      if (_cmpVersion(tag, _currentVersion) <= 0) return null;
      return UpdateInfo(latestVersion: tag, apkUrl: apk, releaseNotes: notes, releasePageUrl: htmlUrl);
    } catch (_) {
      return null;
    }
  }
}

// ══════════════════════════════════════════════════════════════
//  BLE Service (state holder)
// ══════════════════════════════════════════════════════════════
class BleService extends ChangeNotifier {
  BluetoothDevice? device;
  BluetoothCharacteristic? charStation, charSummary, charSelect, charDetail, charCommand, charResponse;
  // Diagnostics is a 4th service added in a later firmware. Kept separate from
  // the six above because it must stay OPTIONAL — see the completeness check
  // in connectToDevice(), which would otherwise refuse older gateways.
  BluetoothCharacteristic? charFaults;
  // Pod Locks (e1ec0204) and Health (e1ec0402) arrived with the connect-snapshot
  // firmware. Optional for the same reason charFaults is: refusing to connect to
  // a gateway that predates them would strand every station in the field that
  // has not been flashed yet.
  BluetoothCharacteristic? charLocks, charHealth;
  // Firmware update (e1ec0005). Optional: older gateways do not have it.
  BluetoothCharacteristic? charOtaCtrl, charOtaData;
  bool get otaSupported => charOtaCtrl != null && charOtaData != null;

  /// True while firmware is being sent. Polling pauses so it does not compete
  /// with the upload for the link.
  bool otaBusy = false;

  Future<StationFirmware?> readFirmwareInfo() async {
    final c = charOtaCtrl;
    if (c == null) return null;
    try {
      final j = json.decode(utf8.decode(await c.read()));
      return StationFirmware.fromJson((j as Map).cast<String, dynamic>());
    } catch (e) {
      log(LogType.err, 'Firmware info: $e');
      return null;
    }
  }

  /// Send [pkg] to the station. See [FirmwareUploader.run] for the result.
  Future<bool> uploadFirmware(
    FirmwarePackage pkg, {
    required void Function(FirmwareUploader) onStart,
    required void Function(UploadPhase, int) onProgress,
  }) async {
    final d = device, ctrl = charOtaCtrl, data = charOtaData;
    if (d == null || ctrl == null || data == null) {
      throw const FirmwareException('Not connected to a station');
    }
    final events = StreamController<Map<String, dynamic>>();
    final notifySub = ctrl.onValueReceived.listen((v) {
      try {
        events.add((json.decode(utf8.decode(v)) as Map).cast<String, dynamic>());
      } catch (e) {
        log(LogType.err, 'Firmware reply: $e');
      }
    });
    final linkSub = d.connectionState.listen((s) {
      if (s == BluetoothConnectionState.disconnected && !events.isClosed) {
        events.close();
      }
    });
    otaBusy = true;
    log(LogType.tx, 'FIRMWARE ${pkg.id} (${pkg.image.length}B)');
    try {
      await ctrl.setNotifyValue(true);
      if (Platform.isAndroid) {
        try {
          await d.requestConnectionPriority(
              connectionPriorityRequest: ConnectionPriority.high);
        } catch (_) {
          // Slower, not broken.
        }
      }
      final up = FirmwareUploader(
        package: pkg,
        // Long write: the header does not fit a small MTU.
        sendControl: (v) => ctrl.write(v, allowLongWrite: true),
        sendData: (v) => data.write(v, withoutResponse: true),
        events: events.stream,
        // 512 is the BLE limit for one attribute value.
        maxWrite: (d.mtuNow - 3).clamp(0, 512).toInt(),
        onProgress: onProgress,
      );
      onStart(up);
      final confirmed = await up.run();
      log(LogType.rx, 'FIRMWARE sent, confirmed=$confirmed');
      return confirmed;
    } on FirmwareException catch (e) {
      log(LogType.err, 'FIRMWARE: $e');
      rethrow;
    } catch (e) {
      log(LogType.err, 'FIRMWARE: $e');
      throw const FirmwareException('Bluetooth connection lost');
    } finally {
      otaBusy = false;
      await notifySub.cancel();
      await linkSub.cancel();
      if (!events.isClosed) unawaited(events.close());
    }
  }

  ConnectionState state = ConnectionState.disconnected;
  String? deviceName;
  int readCount = 0;

  /// When the last Pod Summary frame arrived, notify or read. Drives the
  /// LIVE badge — a blinking LIVE over a frozen card is worse than none.
  DateTime? lastSummaryAt;

  /// When pod telemetry last arrived, from whichever channel carried it:
  /// the retired 1 Hz Pod Summary, a Pod Detail read, or the Detail walk.
  ///
  /// Separate from lastSummaryAt on purpose. lastSummaryAt means "the whole
  /// cabinet was refreshed", which the dashboard needs; this means "the
  /// numbers on screen came from somewhere recently", which is what the
  /// staleness banner is actually claiming. Conflating them made a single-pod
  /// read assert that all twelve bays were live.
  DateTime? lastPodDataAt;
  int selectedPod = 1;

  Map<String, dynamic>? stationInfo;
  Map<String, dynamic>? podSummary;
  Map<String, dynamic>? podDetail;
  String lastCmdResponse = 'Waiting for command...';

  /// Latest Diagnostics payload per station id. Upsert-only — see FaultsStore.
  final FaultsStore faults = FaultsStore();

  /// Latest lock frame, and the station's own health record. Null until the
  /// gateway sends one — which the connect snapshot does within ~360 ms.
  PodLockSet? locks;
  StationHealth? health;

  /// Set once the gateway is seen to expose the newer characteristics, so the
  /// UI can say "needs newer firmware" instead of showing a blank panel.
  bool locksSupported = false;
  bool healthSupported = false;

  /// True once the gateway has been seen to expose the Diagnostics service.
  /// Older firmware has no e1ec0004, and the UI says so rather than showing an
  /// empty "all healthy" Diagnostics screen that would be a lie.
  bool faultsSupported = false;

  // ── Trend history: per-pod rolling buffer of {t, v, i, soc} samples ──
  static const int _historyMax = 180;  // ~3 min at 1 Hz
  final Map<int, List<PodSample>> _history = {};

  List<PodSample> historyFor(int podNum) => _history[podNum] ?? const [];

  void _recordSample(Map<String, dynamic>? summary) {
    if (summary == null) return;
    final pods = summary['pods'];
    if (pods is! List) return;
    final now = DateTime.now();
    for (final raw in pods) {
      if (raw is! Map) continue;
      final p = raw as Map<String, dynamic>;
      final num? podN = p['pod'] as num?;
      if (podN == null) continue;
      final buf = _history.putIfAbsent(podN.toInt(), () => <PodSample>[]);
      buf.add(PodSample(
        t:   now,
        v:   (p['v']   as num?)?.toDouble() ?? 0,
        i:   (p['i']   as num?)?.toDouble() ?? 0,
        soc: (p['soc'] as num?)?.toDouble() ?? 0,
      ));
      if (buf.length > _historyMax) buf.removeAt(0);
    }
  }

  // ── Commissioning / test kit (testkit.dart) ──
  //
  // Held on the service, not on the tab, so a soak run keeps counting while
  // the operator is looking at another screen. A monitor that only runs while
  // you are watching it is no monitor at all.
  final LinkMonitor    link     = LinkMonitor();
  final SelfTestRunner selfTest = SelfTestRunner();
  final SoakSession    soak     = SoakSession();

  String get stationId => (stationInfo?['station_id'] ?? '').toString();

  /// Expected cells per pack. Null means the cell-count check is skipped
  /// rather than guessed at.
  int? get expectedCells {
    final n = StationLayout.cellsFor(stationId);
    return n > 0 ? n : null;
  }

  /// How many bays the operator says are actually installed. Falls back to
  /// whatever the station reports when it has not been configured.
  int get fittedPods {
    final n = StationLayout.fittedFor(stationId);
    return (n > 0 && n <= totalPods) ? n : totalPods;
  }

  /// False for a bay that is not installed, so the UI can show it as absent
  /// instead of as a permanently failing pod.
  bool isFitted(int pod) => pod >= 1 && pod <= fittedPods;

  /// Replies still waiting to be matched to a [sendAndAwait] caller.
  final List<_PendingReply> _pending = [];

  /// Samples the link's signal strength while connected. Two seconds is often
  /// enough to see a slope as the engineer walks around the cabinet, and slow
  /// enough that it costs nothing.
  Timer? _rssiTimer;

  void _startRssiSampling() {
    _rssiTimer?.cancel();
    _rssiTimer = Timer.periodic(const Duration(seconds: 2), (_) async {
      final d = device;
      if (d == null || otaBusy) return;
      try {
        link.markRssi(await d.readRssi());
      } catch (_) {
        // A failed RSSI read is not worth a log line every two seconds.
      }
    });
  }

  /// Write a command and wait for the gateway's answer on Response.
  ///
  /// The Response characteristic is a single shared channel: every reply for
  /// every caller arrives on it, unlabelled. So the match is done on the verb
  /// plus, where the payload carries one, the slot - which is enough because
  /// the gateway holds only one pod command at a time anyway.
  Future<Map<String, dynamic>?> sendAndAwait(
    String payload, {
    Duration timeout = const Duration(seconds: 6),
  }) async {
    if (charCommand == null) return null;

    String? verb;
    int? slot;
    try {
      final m = json.decode(payload);
      if (m is Map<String, dynamic>) {
        verb = commandVerb(m);
        slot = (m['slot'] as num?)?.toInt();
      }
    } catch (_) {
      verb = payload.trim();
    }

    final pending = _PendingReply(verb, slot);
    _pending.add(pending);

    await sendCommand(payload);

    try {
      return await pending.completer.future.timeout(timeout);
    } on TimeoutException {
      log(LogType.err, 'No reply to ${verb ?? payload} within '
          '${timeout.inSeconds}s');
      return null;
    } finally {
      _pending.remove(pending);
    }
  }

  /// Offer a decoded Response payload to whoever is waiting for it.
  void _resolvePending(Map<String, dynamic> decoded) {
    if (_pending.isEmpty) return;
    final verb = commandVerb(decoded);
    final slot = (decoded['slot'] as num?)?.toInt();
    for (final p in List<_PendingReply>.from(_pending)) {
      if (p.matches(verb, slot)) {
        if (!p.completer.isCompleted) p.completer.complete(decoded);
        _pending.remove(p);
        return;
      }
    }
  }

  final List<LogEntry> logs = [];
  StreamSubscription<List<int>>? _summarySub, _responseSub, _faultsSub;
  StreamSubscription<List<int>>? _locksSub, _healthSub;
  StreamSubscription<BluetoothConnectionState>? _connSub;

  // ── Auto-reconnect (BLE_App_Integration.md §1) ──
  //
  // The gateway no longer times the session out and re-advertises the moment a
  // client drops — "10-minute idle timeout REMOVED" in BLE_handler.cpp. So a
  // lost link is almost always transient: the phone went out of range, or the
  // radio glitched. The doc's step 6 is simply "just reconnect", and doing it
  // automatically saves the operator re-picking the station from a scan list
  // every time they walk behind the cabinet.

  /// Set when the *user* asked to disconnect, so the retry below does not
  /// immediately undo it.
  bool _userDisconnect = false;

  /// Non-zero while a retry cycle is in progress. Doubles as the flag that
  /// tells a failed [connectToDevice] whether it was a retry (schedule the
  /// next one) or the user's first manual attempt (report and stop).
  int _reconnectAttempt = 0;
  Timer? _reconnectTimer;

  static const int _reconnectMaxAttempts = 5;

  /// True between a dropped link and the next retry firing.
  bool get autoReconnecting => _reconnectTimer != null;

  void log(LogType t, String msg) {
    logs.add(LogEntry(DateTime.now(), t, msg));
    if (logs.length > 200) logs.removeAt(0);
    notifyListeners();
  }

  void _setState(ConnectionState s) { state = s; notifyListeners(); }

  Future<bool> requestPermissions() async {
    if (await Permission.bluetoothScan.request().isGranted &&
        await Permission.bluetoothConnect.request().isGranted) {
      await Permission.locationWhenInUse.request();
      return true;
    }
    return false;
  }

  /// Check permissions + Bluetooth state. Returns true if ready to scan.
  Future<bool> _preflightCheck() async {
    log(LogType.info, 'Checking permissions...');
    if (!await requestPermissions()) {
      log(LogType.err, 'Bluetooth permissions denied — grant in Settings');
      return false;
    }
    if (await FlutterBluePlus.isSupported == false) {
      log(LogType.err, 'Bluetooth not supported on this device');
      return false;
    }
    final btState = await FlutterBluePlus.adapterState.first;
    if (btState != BluetoothAdapterState.on) {
      log(LogType.err, 'Bluetooth is OFF — turn it on in system settings');
      return false;
    }
    return true;
  }

  /// Start scanning. Exposes results via FlutterBluePlus.scanResults stream.
  /// Caller (UI) listens and shows picker. Call [stopScanning] when done.
  Future<bool> startScanning() async {
    if (!await _preflightCheck()) return false;
    _setState(ConnectionState.scanning);
    log(LogType.info, 'Scan started (20s timeout)');
    try {
      await FlutterBluePlus.startScan(timeout: const Duration(seconds: 20));
      return true;
    } catch (e) {
      log(LogType.err, 'Scan start failed: $e');
      _setState(ConnectionState.disconnected);
      return false;
    }
  }

  Future<void> stopScanning() async {
    try { await FlutterBluePlus.stopScan(); } catch (_) {}
    if (state == ConnectionState.scanning) _setState(ConnectionState.disconnected);
  }

  /// Connect to a user-selected device.
  Future<void> connectToDevice(BluetoothDevice target) async {
    // Any connect attempt — manual or retried — clears the "user wanted out"
    // latch, so a later drop is treated as a fault rather than as intent.
    _userDisconnect = false;
    try {
      await stopScanning();
      device = target;
      deviceName = target.platformName.isNotEmpty ? target.platformName : target.remoteId.str;
      log(LogType.info, 'Selected: $deviceName');

      _setState(ConnectionState.connecting);
      log(LogType.info, 'Connecting to GATT...');
      await target.connect(timeout: const Duration(seconds: 15), autoConnect: false);
      log(LogType.info, 'GATT connected');

      _connSub = device!.connectionState.listen((s) {
        if (s == BluetoothConnectionState.disconnected) {
          log(LogType.info, 'Device disconnected');
          // Recorded before anything else: a drop is the single most important
          // event a soak run can capture, and _cleanup() below wipes the
          // context that explains it.
          if (!_userDisconnect) link.noteDisconnect();
          // Captured before _cleanup(), which nulls `device`.
          final dropped = device;
          _setState(ConnectionState.disconnected);
          _cleanup();
          if (!_userDisconnect && dropped != null) _scheduleReconnect(dropped);
        }
      });

      // Request larger MTU so big JSON payloads (Pod Summary, Pod Detail) aren't truncated
      try {
        final mtu = await device!.requestMtu(517);
        log(LogType.info, 'MTU negotiated: $mtu bytes');
      } catch (e) {
        log(LogType.err, 'MTU request failed: $e');
      }

      // Android caches the GATT table per MAC address. A phone that met a
      // build of this gateway from before the Diagnostics service existed
      // keeps serving the old 3-service table, so e1ec0004 is never
      // discovered and the Faults tab insists the firmware predates it.
      if (Platform.isAndroid) {
        try {
          await device!.clearGattCache();
        } catch (e) {
          log(LogType.info, 'GATT cache flush skipped: $e');
        }
      }

      // Discover services
      log(LogType.info, 'Discovering services...');
      final services = await device!.discoverServices();

      for (final s in services) {
        if (s.uuid == BleUuids.svcInfo) {
          for (final c in s.characteristics) {
            if (c.uuid == BleUuids.charStation) charStation = c;
          }
        } else if (s.uuid == BleUuids.svcPod) {
          for (final c in s.characteristics) {
            if (c.uuid == BleUuids.charSummary) charSummary = c;
            else if (c.uuid == BleUuids.charSelect) charSelect = c;
            else if (c.uuid == BleUuids.charDetail) charDetail = c;
            else if (c.uuid == BleUuids.charLocks) charLocks = c;
          }
        } else if (s.uuid == BleUuids.svcControl) {
          for (final c in s.characteristics) {
            if (c.uuid == BleUuids.charCommand) charCommand = c;
            else if (c.uuid == BleUuids.charResponse) charResponse = c;
          }
        } else if (s.uuid == BleUuids.svcDiag) {
          for (final c in s.characteristics) {
            if (c.uuid == BleUuids.charFaults) charFaults = c;
            else if (c.uuid == BleUuids.charHealth) charHealth = c;
          }
        } else if (s.uuid == BleUuids.svcOta) {
          for (final c in s.characteristics) {
            if (c.uuid == BleUuids.charOtaCtrl) charOtaCtrl = c;
            else if (c.uuid == BleUuids.charOtaData) charOtaData = c;
          }
        }
      }

      // Pod Summary (e1ec0201) is NOT in this list any more. The firmware
      // removed the characteristic - at 12 pods its payload reached 1083 B
      // against a 514 B notify limit, so it could never be delivered - and
      // requiring it here made the app disconnect from every current gateway
      // the moment service discovery finished. That showed up in the station
      // log as `reason=531`, HCI 0x13, "remote user terminated": the station
      // was fine and the phone was hanging up on it.
      if (charStation == null || charSelect == null ||
          charDetail == null || charCommand == null || charResponse == null) {
        log(LogType.err, 'Missing characteristics: ${[
          if (charStation == null) 'station',
          if (charSelect == null) 'select',
          if (charDetail == null) 'detail',
          if (charCommand == null) 'command',
          if (charResponse == null) 'response',
        ].join(', ')}');
        await device!.disconnect();
        return;
      }

      log(LogType.info, 'All 5 required characteristics found'
          '${charSummary == null ? "" : " (+ legacy pod list channel)"}');

      // Only an older gateway still offers it. Keep using it where it exists,
      // because one 1 Hz notify beats a dozen round trips.
      if (charSummary != null) {
        await charSummary!.setNotifyValue(true);
        _summarySub = charSummary!.lastValueStream.listen((val) {
          if (val.isEmpty) return;
          try {
            final txt = utf8.decode(val);
            podSummary = json.decode(txt) as Map<String, dynamic>;
            readCount++;
            _recordSample(podSummary);
            link.mark(LinkChannel.summary);
            lastSummaryAt = DateTime.now();
            lastPodDataAt = lastSummaryAt;
            log(LogType.rx, 'SUMMARY (${txt.length}B)');
            notifyListeners();
          } catch (e) { log(LogType.err, 'Summary parse: $e'); }
        });

        // Prime the card from a READ. e1ec0201 is READ + NOTIFY, and until now
        // the app only ever subscribed: if the CCCD write was rejected, or the
        // MTU stayed at 23 so every notify truncated and json.decode threw, the
        // card sat on "waiting" forever with nothing the operator could tap.
        // The listener above picks this response up via lastValueStream.
        try {
          await charSummary!.read();
        } catch (e) {
          log(LogType.err, 'Summary prime: $e');
        }
      } else {
        log(LogType.info,
            'Pod telemetry via Pod Select + Pod Detail');
      }

      // Subscribe to Response notify
      await charResponse!.setNotifyValue(true);
      _responseSub = charResponse!.lastValueStream.listen((val) {
        if (val.isEmpty) return;
        try {
          final txt = utf8.decode(val);
          log(LogType.rx, 'RESPONSE: $txt');
          lastCmdResponse = txt;
          link.mark(LinkChannel.response);

          // Route the params reply; everything else is just status.
          // Read the verb under either key: the gateway renamed it "op" -> "cmd"
          // and a fleet is rarely reflashed all at once.
          try {
            final decoded = json.decode(txt);
            if (decoded is Map<String, dynamic>) {
              // First, before anything below returns early. The params branch
              // used to bail out here, which left a sendAndAwait("get_params")
              // caller waiting for a reply that had already arrived and been
              // consumed.
              _resolvePending(decoded);
            }
            if (decoded is Map<String, dynamic> &&
                commandVerb(decoded) == 'params') {
              _handleParamsResponse(decoded);
              return;
            }
            if (decoded is Map<String, dynamic>) {
              final fx = FixResult.fromResponse(decoded);
              if (fx != null) _handleFixResult(fx);
            }
          } catch (_) {}

          notifyListeners();
        } catch (e) { log(LogType.err, 'Response parse: $e'); }
      });

      // Subscribe to Diagnostics/Faults notify (1 Hz, one frame per station).
      // Optional on purpose: firmware without the e1ec0004 service still works,
      // it just never populates the Diagnostics tab.
      //
      // onValueReceived, not lastValueStream: lastValueStream also replays
      // read() results, and a READ of this characteristic returns only the
      // local gateway. Combined with upsert semantics that would be harmless,
      // but keeping notifications and reads distinct makes the log honest.
      if (charFaults != null) {
        faultsSupported = true;
        try {
          await charFaults!.setNotifyValue(true);
          _faultsSub = charFaults!.onValueReceived.listen((val) {
            if (val.isEmpty) return;
            try {
              final txt = utf8.decode(val);
              final decoded = json.decode(txt);
              if (decoded is! Map) return;
              final sf = StationFaults.fromJson(
                  decoded.cast<String, dynamic>(), DateTime.now());
              // A frame we cannot key by sid is dropped rather than applied —
              // a truncated payload must never wipe a good entry.
              if (sf == null) {
                log(LogType.err, 'FAULTS frame missing sid (${txt.length}B)');
                return;
              }
              faults.upsert(sf);
              readCount++;
              link.mark(LinkChannel.faults);
              log(LogType.rx, 'FAULTS ${sf.sid} (${txt.length}B)');
              notifyListeners();
            } catch (e) { log(LogType.err, 'Faults parse: $e'); }
          });
          log(LogType.info, 'Diagnostics service found — faults streaming');
        } catch (e) {
          log(LogType.err, 'Faults subscribe: $e');
        }
      } else {
        faultsSupported = false;
        log(LogType.info, 'No Diagnostics service — gateway firmware predates it');
      }

      // ── Pod Locks (e1ec0204) ──
      // Every pod's door in one payload, pushed in the connect snapshot and
      // then at 1 Hz. Subscribed here rather than polled: a door changes state
      // in the middle of a swap, not on our schedule.
      if (charLocks != null) {
        locksSupported = true;
        try {
          await charLocks!.setNotifyValue(true);
          _locksSub = charLocks!.onValueReceived.listen((val) {
            if (val.isEmpty) return;
            try {
              final txt = utf8.decode(val);
              final decoded = json.decode(txt);
              if (decoded is! Map) return;
              final ls = PodLockSet.fromJson(
                  decoded.cast<String, dynamic>(), DateTime.now());
              if (ls == null) {
                log(LogType.err, 'LOCKS frame missing station_id (${txt.length}B)');
                return;
              }
              locks = ls;
              readCount++;
              link.mark(LinkChannel.locks);
              log(LogType.rx, 'LOCKS open=${ls.openPods} (${txt.length}B)');
              notifyListeners();
            } catch (e) { log(LogType.err, 'Locks parse: $e'); }
          });
          log(LogType.info, 'Pod Locks streaming');
        } catch (e) {
          log(LogType.err, 'Locks subscribe: $e');
        }
      } else {
        locksSupported = false;
        log(LogType.info, 'No Pod Locks characteristic — gateway firmware predates it');
      }

      // ── Health (e1ec0402) ──
      // The same JSON the gateway publishes to the MQTT .../health topic, from
      // one builder in the firmware. Pushed on the fault-bitmap EDGE as well as
      // every 10 s, so a fault reaches the phone the moment it is raised rather
      // than at the end of the interval.
      if (charHealth != null) {
        healthSupported = true;
        try {
          await charHealth!.setNotifyValue(true);
          _healthSub = charHealth!.onValueReceived.listen((val) {
            if (val.isEmpty) return;
            try {
              final txt = utf8.decode(val);
              final decoded = json.decode(txt);
              if (decoded is! Map) return;
              final h = StationHealth.fromJson(
                  decoded.cast<String, dynamic>(), DateTime.now());
              if (h == null) {
                log(LogType.err, 'HEALTH frame missing station_id (${txt.length}B)');
                return;
              }
              health = h;
              readCount++;
              link.mark(LinkChannel.health);
              log(LogType.rx,
                  'HEALTH ${h.stationId} ${h.bitmapHex} (${txt.length}B)');
              notifyListeners();
            } catch (e) { log(LogType.err, 'Health parse: $e'); }
          });
          log(LogType.info, 'Health streaming');

          // Prime it, the same way Pod Summary is primed, and for a sharper
          // reason. Health is the only characteristic the gateway does not
          // stream: BLE_handler.cpp pushes it once in the connect snapshot
          // and then only when the fault bitmap CHANGES. Health is also the
          // last thing this method subscribes to, so when the snapshot fires
          // before that subscribe lands, the one and only push is gone and
          // the panel sits on "Waiting for the first health frame..." until
          // a fault happens to come or go.
          //
          // Locks and Faults survive the same race because they repeat at
          // 1 Hz. Health has nothing to repeat, so it gets a read instead.
          // e1ec0402 is READ + NOTIFY and HealthCallback fills the value on
          // read, and onValueReceived above picks the response up.
          try {
            await charHealth!.read();
          } catch (e) {
            log(LogType.err, 'Health prime: $e');
          }
        } catch (e) {
          log(LogType.err, 'Health subscribe: $e');
        }
      } else {
        healthSupported = false;
        log(LogType.info, 'No Health characteristic — gateway firmware predates it');
      }

      _setState(ConnectionState.connected);
      log(LogType.info, 'Connected successfully!');
      // Only a retry counts as a reconnect. A first connect is just a connect,
      // and logging it as a recovery would inflate every soak report.
      if (_reconnectAttempt > 0) link.noteReconnect();
      _startRssiSampling();
      // A good link ends the retry cycle, so the next drop gets a full budget
      // of attempts rather than inheriting a nearly-exhausted counter.
      _reconnectAttempt = 0;

      // Remember this device so it shows up as quick-connect next time
      KnownDevicesStore.remember(
        mac: target.remoteId.str,
        name: deviceName ?? '',
      );

      // Auto-read station info
      Future.delayed(const Duration(milliseconds: 500), () => readStationInfo());

      // With Pod Summary retired nothing fills the pod cards on its own, so
      // do one walk of Pod Detail after the snapshot has landed. Delayed past
      // the station-info read so the two do not contend for the link, and
      // fire-and-forget because an empty pod list must not fail a connection
      // that is otherwise healthy.
      if (charSummary == null) {
        Future.delayed(const Duration(milliseconds: 1200), () {
          if (state == ConnectionState.connected) readPodSummary();
        });
      }

    } catch (e) {
      log(LogType.err, 'Connect failed: $e');
      // Release the link. The gateway only re-advertises after a real
      // disconnect, so an abandoned half-open connection makes it invisible
      // to the next scan and the operator cannot even re-pick it.
      try { await device?.disconnect(); } catch (_) {}
      _cleanup();
      _setState(ConnectionState.disconnected);
      // Only keep retrying if we were already in a retry cycle. A failed
      // *manual* connect stops here — the user is standing there and can see
      // the error, and silently looping would hide a wrong device pick.
      if (_reconnectAttempt > 0 && !_userDisconnect) _scheduleReconnect(target);
    }
  }

  /// Queue the next auto-reconnect attempt, with a widening delay.
  void _scheduleReconnect(BluetoothDevice target) {
    if (_reconnectAttempt >= _reconnectMaxAttempts) {
      log(LogType.err,
          'Auto-reconnect gave up after $_reconnectAttempt attempts — tap CONNECT to retry');
      _reconnectAttempt = 0;
      notifyListeners();
      return;
    }
    _reconnectAttempt++;

    // 2, 4, 6, 8, 10 s. Not instant on purpose: the gateway restarts
    // advertising on a timer of its own after a disconnect (the adv-restart
    // block in BLE_handler.cpp), so an immediate retry can beat it to the air
    // and fail for no reason.
    final delay = Duration(seconds: 2 * _reconnectAttempt);
    log(LogType.info,
        'Auto-reconnect in ${delay.inSeconds}s (attempt $_reconnectAttempt/$_reconnectMaxAttempts)');

    _reconnectTimer?.cancel();
    _reconnectTimer = Timer(delay, () {
      _reconnectTimer = null;
      if (_userDisconnect) return;
      connectToDevice(target);
    });
    notifyListeners();
  }

  /// Stop any retry cycle. Called for every deliberate disconnect.
  void _cancelReconnect() {
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _reconnectAttempt = 0;
  }

  Future<void> disconnect() async {
    _userDisconnect = true;
    _cancelReconnect();
    try { await device?.disconnect(); } catch (_) {}
    _cleanup();
  }

  void _cleanup() {
    _summarySub?.cancel();
    _responseSub?.cancel();
    _faultsSub?.cancel();
    _locksSub?.cancel();
    _healthSub?.cancel();
    _connSub?.cancel();
    device = null;
    charStation = charSummary = charSelect = charDetail = charCommand = charResponse = null;
    charFaults = charLocks = charHealth = null;
    charOtaCtrl = charOtaData = null;
    locks = null;
    health = null;
    deviceName = null;
    // Fault entries are cleared on disconnect rather than left on screen —
    // stale fault data shown as current is worse than showing nothing. (The
    // original reason, a 10-minute forced session timeout, is gone: the
    // firmware now holds the link open indefinitely. Clearing still stands,
    // because a drop now means out-of-range or a fault, and neither is a
    // reason to trust the last frame.)
    faults.clear();
    faultsSupported = false;
    // Cooldowns are per-session: a fix sent to the station we just
    // left says nothing about the next one we connect to.
    fixCooldowns.clear();
    lastFixResult = null;
    _cooldownTick?.cancel();
    _cooldownTick = null;
    _rssiTimer?.cancel();
    _rssiTimer = null;
    // Anyone parked in sendAndAwait() now has nothing to wait for. Dropping
    // the matchers lets their timeout fire and return null, which the callers
    // already handle; completing them here with a fake reply would not.
    _pending.clear();
  }

  Future<void> readStationInfo() async {
    if (charStation == null) return;
    try {
      log(LogType.tx, 'READ Station Info');
      final val = await charStation!.read();
      final txt = utf8.decode(val);
      stationInfo = json.decode(txt) as Map<String, dynamic>;
      readCount++;
      log(LogType.rx, 'STATION (${txt.length}B)');
      // The saved bay count and pack size are keyed by station id, which we
      // only learn here, so this is the first moment they can be loaded.
      await StationLayout.loadFor(stationId);
      notifyListeners();
    } catch (e) { log(LogType.err, 'Station read: $e'); }
  }

  /// Pod count reported by the gateway, or 0 before the first summary.
  ///
  /// Runtime value, not a build constant: firmware sets total_pods from a live
  /// STM32 register clamped by BLE_MAX_PODS, so it can change between packets.
  /// Never hard-code 5 (or 12) against it.
  int get totalPods {
    final t = (podSummary?['total_pods'] as num?)?.toInt();
    if (t != null && t > 0) return t;
    final list = podSummary?['pods'];
    if (list is List && list.isNotEmpty) return list.length;
    // Pod Locks carries the same cabinet size and, with Pod Summary retired,
    // it is the one that arrives FIRST - in the connect snapshot, before
    // anything has walked Pod Detail. Without this the pager would fall back
    // to the firmware array cap on every fresh connection.
    final fromLocks = locks?.totalPods;
    if (fromLocks != null && fromLocks > 0) return fromLocks;
    return 0;
  }

  /// Pods the pod pager should offer.
  ///
  /// Driven by what the gateway reports, per spec §7 ("render whatever
  /// total_pods you receive, don't hard-code 5"). Falls back to the firmware
  /// array cap only before the first summary arrives, so the pager is never
  /// empty on a fresh connection.
  int get podPageCount => totalPods > 0 ? totalPods : kBleMaxPods;

  /// This bay's row from the latest Pod Summary, or null if the station did
  /// not report one.
  ///
  /// Matched on the row's own `pod` field, never on list position: the summary
  /// array is clamped by a different firmware constant than the faults array,
  /// so index N is not reliably pod N+1.
  Map<String, dynamic>? podSummaryFor(int pod) {
    final list = podSummary?['pods'];
    if (list is! List) return null;
    for (final raw in list) {
      if (raw is Map && (raw['pod'] as num?)?.toInt() == pod) {
        return raw.cast<String, dynamic>();
      }
    }
    return null;
  }

  /// Read the local station's fault payload on demand.
  /// A read returns only the local gateway, so this is an upsert of that one
  /// sid — never a replacement of the whole map.
  Future<void> readFaults() async {
    if (charFaults == null) return;
    try {
      log(LogType.tx, 'READ Faults');
      final val = await charFaults!.read();

      // onValueReceived fires for read responses too, so when the notify
      // subscription is live the listener has already upserted this payload —
      // parsing it again here would double-count readCount and double-log the
      // same frame. Only decode inline when nothing else is listening.
      if (_faultsSub != null) return;

      final txt = utf8.decode(val);
      final decoded = json.decode(txt);
      if (decoded is! Map) return;
      final sf = StationFaults.fromJson(
          decoded.cast<String, dynamic>(), DateTime.now());
      if (sf == null) return;
      faults.upsert(sf);
      readCount++;
      log(LogType.rx, 'FAULTS ${sf.sid} (${txt.length}B)');
      notifyListeners();
    } catch (e) { log(LogType.err, 'Faults read: $e'); }
  }

  Future<void> selectPod(int n) async {
    // Match the firmware's own tolerance (1..BLE_MAX_PODS), NOT total_pods.
    //
    // PodSelectCallback accepts any slot up to BLE_MAX_PODS and answers a slot
    // above the polled count with {"error":"pod not connected","total":N},
    // which is exactly what the POD UNAVAILABLE card renders. Clamping to
    // total_pods here instead would refuse the write, leave selectedPod
    // pointing at the previous pod, and strand the page on a placeholder that
    // no amount of tapping READ can resolve. The pager is bounded by
    // podPageCount instead, so out-of-range slots are simply never offered.
    if (n < 1 || n > kBleMaxPods) {
      log(LogType.err, 'Pod $n outside firmware range (1-$kBleMaxPods)');
      return;
    }
    selectedPod = n;
    notifyListeners();
    if (charSelect == null) return;
    try {
      await charSelect!.write(utf8.encode('$n'), withoutResponse: false);
      log(LogType.tx, 'Pod Select: $n');
    } catch (e) { log(LogType.err, 'Pod Select: $e'); }
  }

  /// Read Pod Summary on demand.
  ///
  /// Relying on the notify alone left no way back from a failed
  /// subscription, which is the likeliest cause of a permanently empty
  /// dashboard.
  /// Rebuilds the pod list one pod at a time over Pod Select + Pod Detail.
  ///
  /// Pod Summary used to deliver all of this in a single 1 Hz notify, but the
  /// firmware retired the characteristic: at 12 pods its payload reached
  /// 1083 B against a 514 B notify limit, so it was never actually delivered.
  /// Walking Detail costs one write + one read per pod - roughly a second at
  /// 12 pods - which is why this runs on demand and once after connect,
  /// never on a timer.
  ///
  /// Leaves `selectedPod` and `podDetail` alone. Pod Select is a shared
  /// characteristic, so the walk re-writes the user's own selection at the
  /// end; without that, refreshing the dashboard would silently repoint the
  /// Pod tab at pod 12.
  Future<void> _rebuildSummaryFromDetail() async {
    if (charSelect == null || charDetail == null || otaBusy) return;

    final n = podPageCount;
    final rows = <Map<String, dynamic>>[];
    log(LogType.tx, 'READ Pod Detail x$n');

    for (var pod = 1; pod <= n; pod++) {
      try {
        await charSelect!.write(utf8.encode('$pod'), withoutResponse: false);
        final val = await charDetail!.read();
        final decoded = json.decode(utf8.decode(val));
        if (decoded is! Map) continue;

        // The firmware answers a slot the cabinet does not have with
        // {"error": "pod not connected"}. Skipping it leaves the pod out of
        // the list entirely, which is honest: absent means unknown, and a row
        // of zeros would read as a pod that is present and flat.
        if (decoded['error'] != null) continue;

        num? field(String k) => decoded[k] as num?;
        rows.add(<String, dynamic>{
          'pod':   (field('pod') ?? pod).toInt(),
          // Pod Detail's names differ from the retired summary's; map them
          // here so every widget downstream keeps its existing keys.
          'v':     field('pack_v')   ?? 0,
          'i':     field('pack_i')   ?? 0,
          'soc':   field('soc')      ?? 0,
          'soh':   field('soh')      ?? 0,
          'temp':  field('pod_temp') ?? 0,
          'relay': field('relay')    ?? 0,
        });
      } catch (e) {
        log(LogType.err, 'Detail pod $pod: $e');
      }
    }

    // total_pods is the CABINET size, not how many answered. Taking rows.length
    // would shrink the pager every time a pod went offline.
    podSummary = <String, dynamic>{
      'total_pods': locks?.totalPods ?? n,
      'pods': rows,
    };
    readCount++;
    lastSummaryAt = DateTime.now();
    lastPodDataAt = lastSummaryAt;
    _recordSample(podSummary);
    link.mark(LinkChannel.summary);
    log(LogType.rx, 'SUMMARY built from ${rows.length}/$n pod detail reads');
    notifyListeners();

    // Hand Pod Select back to whatever the user had chosen.
    try {
      await charSelect!.write(utf8.encode('$selectedPod'),
          withoutResponse: false);
    } catch (_) {}
  }

  Future<void> readPodSummary() async {
    if (charSummary == null) {
      await _rebuildSummaryFromDetail();
      return;
    }
    // lastValueStream replays read responses, so when the subscription is
    // live the listener has already decoded this frame; decoding it here too
    // would double-count readCount and log every frame twice.
    if (_summarySub != null) {
      try {
        await charSummary!.read();
      } catch (e) {
        log(LogType.err, 'Summary read: $e');
      }
      return;
    }
    try {
      log(LogType.tx, 'READ pod list (legacy channel)');
      final val = await charSummary!.read();
      final txt = utf8.decode(val);
      podSummary = json.decode(txt) as Map<String, dynamic>;
      readCount++;
      lastSummaryAt = DateTime.now();
      _recordSample(podSummary);
      log(LogType.rx, 'SUMMARY (${txt.length}B)');
      notifyListeners();
    } catch (e) {
      log(LogType.err, 'Summary read: $e');
    }
  }

  /// [preserveWhileLoading] keeps the current numbers on screen instead of
  /// blanking them first. Pass it for a REFRESH of the pod already shown - the
  /// 2 s poll on the pod page does - so the card does not flash empty between
  /// the request and the reply. Leave it false when CHANGING pod, where the
  /// old pod's numbers under a new pod's heading would be a genuine lie.
  Future<void> readPodDetail({bool preserveWhileLoading = false}) async {
    if (otaBusy) return;
    // A failed read must not leave the previous POD's numbers on screen.
    // A failed refresh of the same pod may: the staleness banner is what
    // tells the operator those numbers have stopped moving.
    if (!preserveWhileLoading) {
      podDetail = null;
      notifyListeners();
    }
    if (charSelect != null) {
      try { await charSelect!.write(utf8.encode('$selectedPod'), withoutResponse: false); } catch (_) {}
    }
    if (charDetail == null) return;
    try {
      log(LogType.tx, 'READ Pod $selectedPod Detail');
      final val = await charDetail!.read();
      final txt = utf8.decode(val);
      podDetail = json.decode(txt) as Map<String, dynamic>;
      readCount++;
      // Firmware answers an unusable slot with {"error":...} instead of data.
      // Rendered blindly that becomes a card full of '--', which reads as
      // "connected but empty" rather than "this pod is not there".
      final err = podDetail?['error'];
      if (err != null) {
        log(LogType.err, 'DETAIL pod $selectedPod: $err');
      } else {
        // Only real data counts as freshness. An {"error": "pod not
        // connected"} answer proves the LINK is alive but says nothing about
        // the numbers, and stamping it would turn a permanently empty bay
        // into a permanently "live" one.
        lastPodDataAt = DateTime.now();
        log(LogType.rx, 'DETAIL (${txt.length}B)');
      }
      notifyListeners();
    } catch (e) { log(LogType.err, 'Pod Detail: $e'); }
  }

  Future<void> sendCommand(String cmd) async {
    if (charCommand == null) return;
    try {
      await charCommand!.write(utf8.encode(cmd), withoutResponse: false);
      log(LogType.tx, 'CMD: $cmd');
    } catch (e) { log(LogType.err, 'CMD: $e'); }
  }

  // ── Fault-fix ops (spec §3.5) ──

  /// Which Fix buttons are damped right now.
  final FixCooldowns fixCooldowns = FixCooldowns();

  /// The gateway's answer to the most recent fix, for the snackbar.
  FixResult? lastFixResult;

  /// Drives the countdown on the buttons. Runs only while something is
  /// cooling — a permanent 1 Hz rebuild of the Diagnostics list would be a
  /// silly thing to leave running on a connected phone.
  Timer? _cooldownTick;

  Future<void> sendFix(FixAction a) async {
    if (charCommand == null) return;
    final at = DateTime.now();
    // Second line of defence. The button is already disabled while cooling,
    // but a queued tap or a programmatic caller must not slip past §3.5's
    // "do not re-enable until the fault clears or ~5 s pass".
    if (fixCooldowns.isCooling(a.key, at)) return;

    fixCooldowns.mark(a.key, at);
    _startCooldownTick();
    log(LogType.tx, 'FIX ${a.label}: ${a.payload}');
    notifyListeners();

    await sendCommand(a.payload);
  }

  void _startCooldownTick() {
    _cooldownTick ??= Timer.periodic(const Duration(seconds: 1), (t) {
      notifyListeners();
      if (!_anyCooling) {
        t.cancel();
        _cooldownTick = null;
      }
    });
  }

  /// Note this walks only *active* faults: once a bit clears, its button is
  /// gone from the UI, so the tick stops on its own. That is §3.5's other exit
  /// condition ("until the fault clears") falling out for free.
  bool get _anyCooling {
    final now = DateTime.now();
    for (final c in faults.allActive) {
      // Must match what _fixButtons offers, or a cooling button stops ticking.
      for (final a in fixesFor(c, totalPods: podPageCount)) {
        if (fixCooldowns.isCooling(a.key, now)) return true;
      }
    }
    return false;
  }

  void _handleFixResult(FixResult fx) {
    lastFixResult = fx;
    log(fx.ok ? LogType.rx : LogType.err,
        'FIX ${fx.op}${fx.code.isEmpty ? '' : ' ${fx.code}'}: ${fx.message}');
    // A rejected op changed nothing on the gateway, so holding the button for
    // the full 5 s would only delay the operator seeing the error and trying
    // something else. Accepted ops keep their cooldown.
    if (!fx.ok) fixCooldowns.release(fx.key);
    notifyListeners();
  }

  // ── Parameter editing (get_params, set_param, save_reboot) ──

  /// Currently-loaded params from firmware (null until readParams() runs).
  Map<String, dynamic>? params;

  /// Ask firmware to send current params. Response arrives via onResponseNotify
  /// which calls _handleParamsResponse() if op=="params".
  Future<void> requestParams() async {
    if (charCommand == null) { log(LogType.err, 'Not connected'); return; }
    try {
      await charCommand!.write(utf8.encode(buildCommand('get_params')),
          withoutResponse: false);
      log(LogType.tx, 'get_params');
    } catch (e) { log(LogType.err, 'get_params: $e'); }
  }

  /// Write a single param. App layer should call requestParams() after to refresh.
  Future<void> setParam(String key, String value) async {
    if (charCommand == null) { log(LogType.err, 'Not connected'); return; }
    try {
      final payload = buildCommand('set_param', {'key': key, 'value': value});
      await charCommand!.write(utf8.encode(payload), withoutResponse: false);
      log(LogType.tx, 'set $key');
    } catch (e) { log(LogType.err, 'set_param: $e'); }
  }

  Future<void> saveAndReboot() async {
    if (charCommand == null) return;
    try {
      await charCommand!.write(utf8.encode(buildCommand('save_reboot')),
          withoutResponse: false);
      log(LogType.tx, 'save_reboot');
    } catch (e) { log(LogType.err, 'save_reboot: $e'); }
  }

  /// Called by onResponseNotify if op=="params" — updates params map.
  void _handleParamsResponse(Map<String, dynamic> data) {
    params = data;
    notifyListeners();
  }

  void clearLog() {
    logs.clear();
    readCount = 0;
    notifyListeners();
  }

}

enum ConnectionState { disconnected, scanning, connecting, connected }

enum LogType { info, tx, rx, err }

class LogEntry {
  final DateTime ts;
  final LogType type;
  final String msg;
  LogEntry(this.ts, this.type, this.msg);
}

/// One caller parked inside [BleService.sendAndAwait].
class _PendingReply {
  final String? verb;
  final int? slot;
  final Completer<Map<String, dynamic>> completer = Completer();

  _PendingReply(this.verb, this.slot);

  bool matches(String? replyVerb, int? replySlot) {
    if (!replyMatchesRequest(verb, replyVerb)) return false;
    // Only discriminate on slot when the reply actually echoes one. The
    // rejection replies ("pod out of range") sometimes do not.
    if (slot != null && replySlot != null && slot != replySlot) return false;
    return true;
  }
}

class PodSample {
  final DateTime t;
  final double v;
  final double i;
  final double soc;
  PodSample({required this.t, required this.v, required this.i, required this.soc});
}

// ══════════════════════════════════════════════════════════════
//  Home Screen (Tabs)
// ══════════════════════════════════════════════════════════════
class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});
  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  final _ble = BleService();
  int _tabIdx = 0;
  UpdateInfo? _update;

  @override
  void initState() {
    super.initState();
    _ble.addListener(_refresh);
    WidgetsBinding.instance.addPostFrameCallback((_) => _checkForUpdate());
  }

  Future<void> _checkForUpdate() async {
    final info = await UpdateChecker.check();
    if (info != null && mounted) setState(() => _update = info);
  }

  Future<void> _openUpdate() async {
    if (_update == null) return;
    final uri = Uri.parse(_update!.apkUrl);
    await launchUrl(uri, mode: LaunchMode.externalApplication);
  }

  @override
  void dispose() {
    _ble.removeListener(_refresh);
    _ble.disconnect();
    super.dispose();
  }

  void _refresh() => setState(() {});

  Color _connColor() {
    // A pending auto-reconnect is amber, not red: the link is coming back on
    // its own and a red "CONNECT" chip would invite a tap that cancels it.
    if (_ble.autoReconnecting) return Palette.warn;
    switch (_ble.state) {
      case ConnectionState.connected: return Palette.success;
      case ConnectionState.connecting:
      case ConnectionState.scanning: return Palette.warn;
      case ConnectionState.disconnected: return Palette.danger;
    }
  }

  String _connLabel() {
    if (_ble.autoReconnecting) return 'RECONNECTING...';
    switch (_ble.state) {
      case ConnectionState.connected: return 'DISCONNECT';
      case ConnectionState.connecting: return 'CONNECTING...';
      case ConnectionState.scanning: return 'SCANNING...';
      case ConnectionState.disconnected: return 'CONNECT';
    }
  }

  /// Faults tab icon, badged with the active fault count so a problem is
  /// visible from any tab without opening Diagnostics.
  Widget _diagIcon(bool active) {
    final visible = _ble.faults.allActive
        .where((f) => f.isStation || _ble.isFitted(f.slot))
        .toList();
    final n = visible.length;
    final icon = Icon(
      active ? Icons.health_and_safety : Icons.health_and_safety_outlined,
      size: 20,
    );
    if (n == 0) return icon;
    final c = visible.any((f) => f.sev >= 2) ? Palette.danger : Palette.warn;
    return Stack(clipBehavior: Clip.none, children: [
      icon,
      Positioned(
        right: -6, top: -3,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
          constraints: const BoxConstraints(minWidth: 14),
          decoration: BoxDecoration(color: c, borderRadius: BorderRadius.circular(8)),
          child: Text('$n',
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 9, fontWeight: FontWeight.w900, color: Colors.white)),
        ),
      ),
    ]);
  }

  void _showDevicePicker() {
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

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: devModeNotifier,
      builder: (_, devMode, __) => _buildHome(devMode),
    );
  }

  Widget _buildHome(bool devMode) {
    // Build tabs: Log is inserted only when Developer Mode is on.
    // Diagnostics sits at index 2, immediately after Pods, so the Log tab
    // stays the only conditionally-inserted entry.
    final pages = <Widget>[
      DashboardTab(ble: _ble, onOpenDiagnostics: () => setState(() => _tabIdx = 2)),
      PodDetailTab(ble: _ble),
      DiagnosticsTab(ble: _ble),
      if (devMode) LogTab(ble: _ble),
      SettingsTab(ble: _ble),
    ];

    // Clamp current index if dev mode was just turned off and we were on Log.
    if (_tabIdx >= pages.length) _tabIdx = pages.length - 1;

    return Scaffold(
      backgroundColor: Palette.bg,
      appBar: AppBar(
        backgroundColor: Palette.card,
        elevation: 0,
        titleSpacing: 16,
        title: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(AppProfile.current.shortName,
                    style: TextStyle(fontSize: 17, fontWeight: FontWeight.w900, color: Palette.accent, letterSpacing: 1)),
                  Text(_ble.deviceName ?? 'Not Connected',
                    style: TextStyle(fontSize: 11, color: Palette.textDim)),
                ],
              ),
            ),
            GestureDetector(
              onTap: () {
                if (_ble.state == ConnectionState.connected) { _ble.disconnect(); }
                else if (_ble.state == ConnectionState.disconnected) {
                  // Taking manual control cancels the pending retry first —
                  // otherwise its timer fires part-way through the picker's
                  // scan and the two fight over the radio.
                  if (_ble.autoReconnecting) _ble.disconnect();
                  _showDevicePicker();
                }
              },
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
                decoration: BoxDecoration(
                  color: _connColor(),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Text(_connLabel(),
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    color: _ble.state == ConnectionState.scanning || _ble.state == ConnectionState.connecting ? Colors.black : Colors.white,
                    fontSize: 11,
                    letterSpacing: 0.5,
                  )),
              ),
            ),
          ],
        ),
      ),
      body: Column(children: [
        if (_update != null)
          Material(
            color: Palette.accent,
            child: InkWell(
              onTap: _openUpdate,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                child: Row(children: [
                  Icon(Icons.system_update, color: Palette.bg, size: 18),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Update available: ${_update!.latestVersion} — tap to download',
                      style: TextStyle(color: Palette.bg, fontSize: 12, fontWeight: FontWeight.w700),
                    ),
                  ),
                  GestureDetector(
                    onTap: () => setState(() => _update = null),
                    child: Icon(Icons.close, color: Palette.bg, size: 18),
                  ),
                ]),
              ),
            ),
          ),
        Expanded(child: pages[_tabIdx]),
      ]),
      bottomNavigationBar: BottomNavigationBar(
        type: BottomNavigationBarType.fixed,
        backgroundColor: Palette.card,
        selectedItemColor: Palette.accent,
        unselectedItemColor: Palette.textDim,
        currentIndex: _tabIdx,
        onTap: (i) => setState(() => _tabIdx = i),
        selectedLabelStyle: const TextStyle(fontSize: 10, fontWeight: FontWeight.w700),
        unselectedLabelStyle: const TextStyle(fontSize: 10, fontWeight: FontWeight.w700),
        items: [
          const BottomNavigationBarItem(icon: Icon(Icons.dashboard_outlined, size: 20), activeIcon: Icon(Icons.dashboard, size: 20), label: 'Dashboard'),
          const BottomNavigationBarItem(icon: Icon(Icons.battery_charging_full_outlined, size: 20), activeIcon: Icon(Icons.battery_charging_full, size: 20), label: 'Pods'),
          BottomNavigationBarItem(
            icon: _diagIcon(false), activeIcon: _diagIcon(true), label: 'Faults'),
          if (devMode)
            const BottomNavigationBarItem(icon: Icon(Icons.list_alt_outlined, size: 20), activeIcon: Icon(Icons.list_alt, size: 20), label: 'Log'),
          const BottomNavigationBarItem(icon: Icon(Icons.person_outlined, size: 20), activeIcon: Icon(Icons.person, size: 20), label: 'Profile'),
        ],
      ),
    );
  }
}

// ══════════════════════════════════════════════════════════════
//  Reusable Widgets
// ══════════════════════════════════════════════════════════════
class _Card extends StatelessWidget {
  final Widget? title;
  final Widget child;
  final Widget? action;
  const _Card({this.title, required this.child, this.action});

  @override
  Widget build(BuildContext context) {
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
          if (title != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Row(
                children: [
                  Expanded(child: DefaultTextStyle(
                    style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: Palette.accent, letterSpacing: 1.5),
                    child: title!,
                  )),
                  if (action != null) action!,
                ],
              ),
            ),
          if (title != null) Container(height: 1, color: Palette.border, margin: const EdgeInsets.only(bottom: 10)),
          child,
        ],
      ),
    );
  }
}

class _DataItem extends StatelessWidget {
  final String label, value, unit;
  final Color? color;
  const _DataItem({required this.label, required this.value, this.unit = '', this.color});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(color: Palette.dataBg, borderRadius: BorderRadius.circular(8)),
      child: Column(
        children: [
          Text(label.toUpperCase(),
            style: TextStyle(fontSize: 10, color: Palette.textDim, letterSpacing: 0.5, fontWeight: FontWeight.w600)),
          const SizedBox(height: 4),
          Text(value, style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700, color: color ?? Palette.text, fontFamily: AppFonts.mono)),
          if (unit.isNotEmpty) Text(unit, style: TextStyle(fontSize: 10, color: Palette.textDim)),
        ],
      ),
    );
  }
}

Color _socColor(num s) => s >= 60 ? Palette.soc : s >= 30 ? Palette.warn : Palette.danger;
Color _cellColor(num mv) => (mv >= 3200 && mv <= 3650) ? Palette.soc : (mv >= 3000 && mv <= 3800) ? Palette.warn : Palette.danger;

/// Fault severity → colour. sev is the firmware's 2/1/0 (CRITICAL/WARNING/INFO).
Color _sevColor(int sev) => sev >= 2 ? Palette.danger : sev == 1 ? Palette.warn : Palette.volt;

/// Fault severity → short label, used on chips and the diagnostics rows.
String _sevLabel(int sev) => sev >= 2 ? 'CRITICAL' : sev == 1 ? 'WARNING' : 'INFO';

IconData _sevIcon(int sev) => sev >= 2
    ? Icons.error_outline
    : sev == 1 ? Icons.warning_amber_rounded : Icons.info_outline;

// ══════════════════════════════════════════════════════════════
//  Bay state — drives the station grid on the Pods tab
// ══════════════════════════════════════════════════════════════
//
// The kiosk screen in the cabinet shows three states, because a customer only
// needs to know whether a pack can be taken. This grid keeps offline, faulted
// and unreported apart instead of collapsing them into one "empty", because it
// has to agree with the Diagnostics tab — where those are three different
// problems with three different answers.
enum PodState { ready, charging, fault, offline, notFitted, noData }

PodState podStateFor(BleService ble, int pod) {
  // Before the first summary lands the station has not said how many bays it
  // has, and isFitted() answers false for every one of them. Reporting EMPTY
  // there would describe an empty cabinet, when the truth is only that nothing
  // has been heard from this station yet.
  if (ble.totalPods == 0) return PodState.noData;
  if (!ble.isFitted(pod)) return PodState.notFitted;

  final pf = ble.faults.primary?.podFor(pod);
  if (pf != null && pf.hasFault) return PodState.fault;
  if (pf != null && !pf.online) return PodState.offline;

  final s = ble.podSummaryFor(pod);
  if (s == null) return PodState.noData;

  // The cabinet only ever charges a pack — it has no path to discharge one —
  // so meaningful current in either direction means this bay is charging,
  // whichever sign convention the BMS reports it with.
  final i = (s['i'] as num?)?.toDouble() ?? 0;
  return i.abs() >= 0.5 ? PodState.charging : PodState.ready;
}

/// Grid colour for a bay. [sev] matters only for [PodState.fault], so a
/// WARNING bay reads amber instead of the same red as a CRITICAL one.
Color podStateColor(PodState s, {int? sev}) => switch (s) {
      PodState.ready => Palette.success,
      PodState.charging => Palette.volt,
      PodState.fault => _sevColor(sev ?? 2),
      PodState.offline => Palette.danger,
      PodState.notFitted => Palette.textDim,
      PodState.noData => Palette.textDim,
    };

String podStateLabel(PodState s) => switch (s) {
      PodState.ready => 'READY',
      PodState.charging => 'CHARGING',
      PodState.fault => 'FAULT',
      PodState.offline => 'OFFLINE',
      PodState.notFitted => 'EMPTY',
      PodState.noData => 'NO DATA',
    };

/// One decoded fault rendered as a compact chip.
Widget _faultChip(FaultCode f) {
  final c = _sevColor(f.sev);
  return Container(
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
    decoration: BoxDecoration(
      color: c.withValues(alpha: 0.13),
      border: Border.all(color: c.withValues(alpha: 0.55)),
      borderRadius: BorderRadius.circular(6),
    ),
    child: Row(mainAxisSize: MainAxisSize.min, children: [
      Icon(_sevIcon(f.sev), size: 12, color: c),
      const SizedBox(width: 5),
      Text(f.displayCode,
        style: TextStyle(fontSize: 10, fontWeight: FontWeight.w900, color: c, fontFamily: AppFonts.mono)),
      const SizedBox(width: 5),
      // Flexible so a long label at a large system text scale ellipsises
      // instead of overflowing the chip — Wrap gives the Row unbounded width,
      // so without this it renders a yellow-and-black overflow stripe.
      Flexible(
        child: Text(f.sentence,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(fontSize: 10.5, color: Palette.text, fontWeight: FontWeight.w600)),
      ),
    ]),
  );
}

/// The headline fault banner (Screen A / Screen C).
///
/// Hidden only when code == "OK". Deliberately NOT hidden on sev == 0: STA-10
/// (low memory) is a real INFO fault that also reports sev 0, so gating on
/// severity would silently swallow it.
/// On-demand lock release for one slot.
///
/// Separate from the fault-driven Fix buttons on purpose: the commonest reason
/// to unlock is that a customer cannot get their battery out, which reports no
/// fault at all. Shown on the pod page even when the slot is offline or empty,
/// because a stuck lock on an empty bay is exactly when this is needed.
Widget _unlockCard(BuildContext context, BleService ble, int podNum) {
  // Gated on podPageCount, not totalPods, and that difference is the whole
  // point of this card.
  //
  // totalPods is 0 until the first pod summary lands. Gating on it withheld
  // the unlock at exactly the moment it is needed most: a stuck lock with a
  // customer's battery inside, and a dead summary stream as the reason there
  // is no telemetry to explain it. The pager already falls back to the
  // firmware array cap for the same situation, so the pod page would offer
  // "POD 4 OF 12" while this card said it had never heard of pod 4.
  //
  // A slot the gateway does not have answers "status":"error", which surfaces
  // as a toast. A trapped pack does not surface at all.
  final action = unlockActionFor(podNum, totalPods: ble.podPageCount);
  final countKnown = ble.totalPods > 0;

  if (action == null) {
    return _Card(
      title: const Text('LOCK'),
      child: Text(
        'Pod $podNum is not one of this station\'s ${ble.podPageCount} pods.',
        style: TextStyle(fontSize: 11, color: Palette.textDim, height: 1.5),
      ),
    );
  }

  final left = ble.fixCooldowns.remaining(action.key, DateTime.now());
  final cooling = left > 0;
  final connected = ble.state == ConnectionState.connected;

  return _Card(
    title: const Text('LOCK'),
    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(
        'Pulses the lock GPIO for pod $podNum. Works whether or not the pod '
        'reports a fault.',
        style: TextStyle(fontSize: 11, color: Palette.textDim, height: 1.5),
      ),
      if (!countKnown) ...[
        const SizedBox(height: 6),
        Text(
          'The station has not reported its pod count yet, so this slot is '
          'assumed. If the gateway does not have it you will get an error, '
          'and nothing moves.',
          style: TextStyle(fontSize: 10.5, color: Palette.warn, height: 1.45),
        ),
      ],
      const SizedBox(height: 12),
      SizedBox(
        width: double.infinity,
        height: 46,
        child: OutlinedButton.icon(
          onPressed: (cooling || !connected)
              ? null
              : () => _runFix(context, ble, action, faultDriven: false),
          icon: Icon(Icons.lock_open,
            size: 18, color: cooling || !connected ? Palette.textDim : Palette.warn),
          label: Text(
            !connected
                ? 'NOT CONNECTED'
                : cooling
                    ? 'UNLOCK SLOT $podNum   ${left}s'
                    : 'UNLOCK SLOT $podNum',
            style: TextStyle(
              fontWeight: FontWeight.w900,
              fontSize: 13,
              letterSpacing: 0.8,
              color: cooling || !connected ? Palette.textDim : Palette.warn,
            ),
          ),
          style: OutlinedButton.styleFrom(
            side: BorderSide(
              color: cooling || !connected ? Palette.border : Palette.warn),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
          ),
        ),
      ),
    ]),
  );
}

/// WiFi / MQTT / SD chips plus RSSI, from Station Info (spec §6 Screen A header).
///
/// The firmware sends these as the strings "yes"/"no", not booleans — see
/// BLE_BuildStationJson in BLE_handler.cpp — so anything that is not exactly
/// "yes" reads as down rather than being coerced.
Widget _healthChips(Map<String, dynamic> s) {
  Widget chip(String label, bool up, IconData icon) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: (up ? Palette.success : Palette.danger).withValues(alpha: 0.13),
          border: Border.all(color: up ? Palette.success : Palette.danger),
          borderRadius: BorderRadius.circular(20),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, size: 13, color: up ? Palette.success : Palette.danger),
          const SizedBox(width: 5),
          Text(label,
            style: TextStyle(
              fontSize: 10,
              fontWeight: FontWeight.w800,
              letterSpacing: 0.5,
              color: up ? Palette.success : Palette.danger)),
        ]),
      );

  final rssi = (s['wifi_rssi'] as num?)?.toInt();
  // -67 dBm is the usual floor for reliable streaming; -80 is close to unusable.
  final rssiColor = rssi == null
      ? Palette.textDim
      : rssi >= -67
          ? Palette.success
          : rssi >= -80
              ? Palette.warn
              : Palette.danger;

  return Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: Wrap(spacing: 8, runSpacing: 8, children: [
      chip('WIFI', s['wifi'] == 'yes', Icons.wifi),
      chip('MQTT', s['mqtt'] == 'yes', Icons.cloud_outlined),
      chip('SD', s['sd'] == 'yes', Icons.sd_card_outlined),
      if (rssi != null)
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          decoration: BoxDecoration(
            color: rssiColor.withValues(alpha: 0.13),
            border: Border.all(color: rssiColor),
            borderRadius: BorderRadius.circular(20),
          ),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(Icons.signal_cellular_alt, size: 13, color: rssiColor),
            const SizedBox(width: 5),
            Text('$rssi dBm',
              style: TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.w800,
                color: rssiColor,
                fontFamily: AppFonts.mono)),
          ]),
        ),
    ]),
  );
}

/* The StaleBanner widget was removed. It keyed off the Pod Summary
   timestamp, and Pod Summary is retired, so it sat permanently red over
   numbers that the 2 s Pod Detail poll was in fact keeping current.

   What it protected against is real and is now UNGUARDED: if telemetry
   stops arriving, the last values stay on screen looking live. The poll
   in _PodDetailTabState is what keeps them honest - if that is ever
   removed or throttled, put a staleness indicator back first. */

Widget _mainErrorBanner(MainFault m, {VoidCallback? onTap}) {
  final c = _sevColor(m.sev);
  return Container(
    width: double.infinity,
    margin: const EdgeInsets.only(bottom: 10),
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
    decoration: BoxDecoration(
      color: c.withValues(alpha: 0.15),
      border: Border.all(color: c, width: 1.2),
      borderRadius: BorderRadius.circular(10),
    ),
    child: InkWell(
      onTap: onTap,
      child: Row(children: [
        Icon(_sevIcon(m.sev), color: c, size: 22),
        const SizedBox(width: 10),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Text(m.code,
                style: TextStyle(fontSize: 11, fontWeight: FontWeight.w900, color: c, fontFamily: AppFonts.mono)),
              const SizedBox(width: 6),
              Text(_sevLabel(m.sev),
                style: TextStyle(fontSize: 9, fontWeight: FontWeight.w900, color: c, letterSpacing: 1)),
            ]),
            const SizedBox(height: 2),
            // msg is rendered verbatim — firmware already prefixes pod faults
            // with "Pod N ", so composing our own prefix would double it.
            Text(m.msg.isEmpty ? 'Fault reported' : m.msg,
              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: Palette.text)),
          ]),
        ),
        if (onTap != null) Icon(Icons.chevron_right, color: c, size: 20),
      ]),
    ),
  );
}

// ══════════════════════════════════════════════════════════════
//  Dashboard Tab
// ══════════════════════════════════════════════════════════════
class DashboardTab extends StatelessWidget {
  final BleService ble;

  /// Jumps to the Diagnostics tab when the banner is tapped. Supplied by
  /// HomeScreen, which owns the tab index.
  final VoidCallback? onOpenDiagnostics;

  const DashboardTab({super.key, required this.ble, this.onOpenDiagnostics});

  @override
  Widget build(BuildContext context) {
    final s = ble.stationInfo;
    // Spec §6: with several sids reporting, the top-level banner takes the
    // highest severity across all of them — not whichever station happened to
    // notify first. worstMain already ignores stations reporting OK.
    final worst = ble.faults.worstMain;

    return RefreshIndicator(
      color: Palette.accent,
      backgroundColor: Palette.card,
      onRefresh: () async {
        await ble.readStationInfo();
        await ble.readPodSummary();
        await ble.readFaults();
      },
      child: SingleChildScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(12),
        child: Column(
        children: [
          if (s != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(
                '${s['station_id'] ?? '--'} • ${s['version'] ?? '--'} • ${s['fw_date'] ?? ''}',
                style: TextStyle(fontSize: 11, color: Palette.textDim, letterSpacing: 1),
                textAlign: TextAlign.center,
              ),
            ),
          // Freshness first: a fault banner means nothing if the data behind
          // it stopped arriving ten minutes ago.
          // MAIN ERROR banner — the one fault to act on first.
          if (worst != null) _mainErrorBanner(worst, onTap: onOpenDiagnostics),
          // Link health straight off Station Info. These three drive most
          // "why is it not reporting" calls, and §6 asks for them in the header.
          if (s != null) _healthChips(s),
          _Card(
            title: const Text('STATION INFO'),
            action: _refreshBtn(() => ble.readStationInfo()),
            child: s == null ? _noData() : Column(children: [
              GridView.count(
                crossAxisCount: 2,
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                mainAxisSpacing: 8,
                crossAxisSpacing: 8,
                childAspectRatio: 1.7,
                children: [
                  _DataItem(label: 'Station ID', value: '${s['station_id'] ?? '--'}', color: Palette.accent),
                  _DataItem(label: 'Slaves', value: '${s['slaves'] ?? '--'}', unit: 'pods', color: Palette.cap),
                  _DataItem(label: 'IP', value: '${s['ip'] ?? '--'}', color: Palette.volt),
                  _DataItem(label: 'AP', value: '${s['wifi_ssid'] ?? '--'}', color: Palette.accent),
                  _DataItem(label: 'Free Heap', value: '${s['free_heap'] ?? '--'}', unit: 'B', color: Palette.cap),
                  _DataItem(label: 'Faults', value: '0x${(s['fault'] as num? ?? 0).toInt().toRadixString(16).toUpperCase().padLeft(2,'0')}',
                    color: (s['fault'] as num? ?? 0) == 0 ? Palette.success : Palette.danger),
                ],
              ),
              const SizedBox(height: 8),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(color: Palette.dataBg, borderRadius: BorderRadius.circular(8)),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('MAC', style: TextStyle(fontSize: 10, color: Palette.textDim, fontWeight: FontWeight.w700, letterSpacing: 1)),
                  const SizedBox(height: 4),
                  Text('${s['mac'] ?? '--'}',
                    style: TextStyle(fontSize: 14, color: Palette.volt, fontWeight: FontWeight.w700, fontFamily: AppFonts.mono)),
                ]),
              ),
            ]),
          ),
          // The POD SUMMARY card was removed from the Dashboard. The BLE
          // characteristic it was named after no longer exists, so the
          // heading promised a feed the station does not send.
          //
          // The per-pod DATA behind it is still gathered and still used - by
          // the ALL BAYS grid on the Pods tab, which shows every bay, and by
          // the JSON/CSV exporter. Only this duplicate list on the Dashboard
          // is gone; nothing that read podSummary was touched.
          const SizedBox(height: 8),
          Row(children: [
            Expanded(child: OutlinedButton.icon(
              onPressed: () => Exporter.share(ble, asCsv: false),
              icon: Icon(Icons.code, size: 16, color: Palette.accent),
              label: Text('Export JSON',
                style: TextStyle(fontSize: 12, color: Palette.accent, fontWeight: FontWeight.w700)),
              style: OutlinedButton.styleFrom(
                side: BorderSide(color: Palette.accent),
                padding: const EdgeInsets.symmetric(vertical: 10),
              ),
            )),
            const SizedBox(width: 8),
            Expanded(child: OutlinedButton.icon(
              onPressed: () => Exporter.share(ble, asCsv: true),
              icon: Icon(Icons.table_chart_outlined, size: 16, color: Palette.accent),
              label: Text('Export CSV',
                style: TextStyle(fontSize: 12, color: Palette.accent, fontWeight: FontWeight.w700)),
              style: OutlinedButton.styleFrom(
                side: BorderSide(color: Palette.accent),
                padding: const EdgeInsets.symmetric(vertical: 10),
              ),
            )),
          ]),
        ],
      ),
      ),
    );
  }

  /* _podSummaryCard was removed with the Dashboard's POD SUMMARY card: it
     rendered one row of that list and had no other caller. The per-pod cards
     on the Pods tab are built by _buildGrid and are unaffected. */

  Widget _refreshBtn(VoidCallback onTap, {String label = 'READ'}) => GestureDetector(
    onTap: onTap,
    child: Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
      decoration: BoxDecoration(border: Border.all(color: Palette.accent), borderRadius: BorderRadius.circular(4)),
      child: Text(label, style: TextStyle(fontSize: 10, color: Palette.accent, fontWeight: FontWeight.w700)),
    ),
  );

  Widget _noData({String hint = 'Connect and read'}) => Padding(
    padding: const EdgeInsets.all(20),
    child: Text(hint, style: TextStyle(color: Palette.textDim, fontSize: 11, letterSpacing: 1), textAlign: TextAlign.center),
  );
}

// ══════════════════════════════════════════════════════════════
//  Diagnostics Tab  (Screen C) — full fault list
// ══════════════════════════════════════════════════════════════
class DiagnosticsTab extends StatelessWidget {
  final BleService ble;
  const DiagnosticsTab({super.key, required this.ble});

  @override
  Widget build(BuildContext context) {
    final stations = ble.faults.stations;

    return RefreshIndicator(
      color: Palette.accent,
      backgroundColor: Palette.card,
      onRefresh: () async => ble.readFaults(),
      child: SingleChildScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(12),
        child: Column(children: [
          // Health and Pod Locks come first: they are the whole-station view.
          // The per-station fault cards below drill into one station at a time,
          // which on a single-gateway link is the same station twice.
          if (ble.state == ConnectionState.connected) ...[
            _healthCard(context),
            _locksCard(context),
          ],
          if (ble.state != ConnectionState.connected)
            _Card(
              title: const Text('DIAGNOSTICS'),
              child: _noDataBox('Connect to a gateway to see faults'),
            )
          else if (!ble.faultsSupported)
            _Card(
              title: const Text('DIAGNOSTICS'),
              child: _noDataBox(
                'This gateway has no Diagnostics service.\n'
                'Fault detail needs firmware with e1ec0004.'),
            )
          else if (stations.isEmpty)
            _Card(
              title: const Text('DIAGNOSTICS'),
              child: _noDataBox('Waiting for the first fault report...'),
            )
          else
            ...stations.map((s) => _stationCard(context, s)),
        ]),
      ),
    );
  }

  // ══ Health ═══════════════════════════════════════════════════════════
  // Renders the same JSON the gateway publishes to the MQTT .../health topic,
  // so this screen and the server dashboard cannot disagree about a fault.
  Widget _healthCard(BuildContext context) {
    if (!ble.healthSupported) {
      return _Card(
        title: const Text('STATION HEALTH'),
        child: _noDataBox('This gateway has no Health characteristic.\n'
            'Needs firmware with e1ec0402.'),
      );
    }
    final h = ble.health;
    if (h == null) {
      return _Card(
        title: const Text('STATION HEALTH'),
        child: _noDataBox('Waiting for the first health frame...'),
      );
    }

    final rows = <Widget>[];

    // Gateway faults as chips. "No faults" is stated, not left as blank space.
    rows.add(Wrap(spacing: 6, runSpacing: 6, children: [
      if (h.healthy)
        _chip('no gateway faults', Palette.success)
      else
        ...h.activeFaults.map((f) => _chip(f, Palette.danger)),
    ]));
    rows.add(const SizedBox(height: 12));

    rows.add(_kv('Fault word', h.bitmapHex,
        colour: h.healthy ? Palette.success : Palette.danger));
    rows.add(_kv('Last reset', h.resetReason));
    if (h.freeHeap != null) {
      rows.add(_kv('Free heap', '${h.freeHeap} / ${h.totalHeap}'));
    }
    if (h.rssi != null) rows.add(_kv('WiFi RSSI', '${h.rssi} dBm'));
    // Current firmware dropped sd_mounted from the payload, but bit 0 of the
    // fault word still says the same thing. Without this the row rendered an
    // empty value in red, which reads as "SD card failed" when the truth is
    // only that the station stopped reporting the string.
    if (h.sdMounted.isNotEmpty) {
      rows.add(_kv('SD card', h.sdMounted,
          colour: h.sdMounted == 'yes' ? Palette.success : Palette.danger));
    } else {
      final sdBad = h.flags['sd_fault'] == true;
      rows.add(_kv('SD card', sdBad ? 'fault' : 'mounted',
          colour: sdBad ? Palette.danger : Palette.success));
    }
    rows.add(_kv('Firmware', h.version));

    // ── Master (STM32) ──
    // Absent until the gateway has read the master status registers AND they
    // passed the sanity check. "Not read yet" is the honest label - showing
    // zeros here would look like a master reporting six dead pods.
    rows.add(const SizedBox(height: 14));
    rows.add(_subTitle('MASTER (STM32)'));
    if (!h.hasMaster) {
      rows.add(_kv('Status block', 'not read yet', colour: Palette.textDim));
    } else {
      rows.add(_kv('Master firmware', h.masterVersion));
      rows.add(_kv('Pods online',
          h.onlinePods.isEmpty ? 'none' : h.onlinePods.join(', '),
          colour: h.onlinePods.isEmpty ? Palette.danger : Palette.success));
      if (h.offlinePods.isNotEmpty) {
        rows.add(_kv('Pods offline', h.offlinePods.join(', '),
            colour: Palette.danger));
      }
      if (h.masterCrashed) {
        rows.add(_kv('Watchdog reset', 'YES - the master hung',
            colour: Palette.danger));
      }
      if (h.masterBrownout) {
        rows.add(_kv('Brownout', 'yes', colour: Palette.warn));
      }
    }

    // ── Cabinet sensors ──
    // Each probe appears only when fitted. An absent field means "no sensor",
    // never zero, so an unfitted probe says so in words instead of showing 0.
    if (h.sensorBlockPresent) {
      rows.add(const SizedBox(height: 14));
      rows.add(_subTitle('CABINET'));
      if (!h.hasAnySensor) {
        rows.add(_kv('Probes', 'none fitted', colour: Palette.textDim));
      }
      if (h.hasClimate) {
        rows.add(_kv('Temperature', '${h.cabTempC} C'));
        rows.add(_kv('Humidity', '${h.cabHumidity} %'));
      }
      if (h.hasWaterProbe) {
        rows.add(_kv(
            'Water',
            h.waterAlarm
                ? 'ALARM (${h.waterRaw} raw)'
                : 'ok (${h.waterRaw} raw)',
            colour: h.waterAlarm ? Palette.danger : Palette.success));
      }
      if (h.hasSmokeProbe) {
        rows.add(_kv(
            'Smoke',
            h.smokeAlarm
                ? 'ALARM (${h.smokeRaw} raw)'
                : 'ok (${h.smokeRaw} raw)',
            colour: h.smokeAlarm ? Palette.danger : Palette.success));
      }
    }

    return _Card(
      title: Row(children: [
        const Text('STATION HEALTH'),
        const SizedBox(width: 8),
        if (h.hasUrgentAlarm)
          _chip('ACTION NEEDED', Palette.danger)
        else if (!h.healthy)
          _chip('FAULTS', Palette.warn),
      ]),
      child:
          Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: rows),
    );
  }

  // ══ Pod locks ════════════════════════════════════════════════════════
  Widget _locksCard(BuildContext context) {
    if (!ble.locksSupported) {
      return _Card(
        title: const Text('POD LOCKS'),
        child: _noDataBox('This gateway has no Pod Locks characteristic.\n'
            'Needs firmware with e1ec0204.'),
      );
    }
    final ls = ble.locks;
    if (ls == null) {
      return _Card(
        title: const Text('POD LOCKS'),
        child: _noDataBox('Waiting for the first lock frame...'),
      );
    }

    final unexplained = ls.unexplainedOpenPods;

    return _Card(
      title: Row(children: [
        const Text('POD LOCKS'),
        const SizedBox(width: 8),
        if (unexplained.isNotEmpty)
          _chip('POD ${unexplained.join(", ")} OPEN', Palette.danger),
      ]),
      child: Column(children: [
        for (final pod in (ls.byPod.keys.toList()..sort()))
          _lockRow(ls.byPod[pod]!),
      ]),
    );
  }

  Widget _lockRow(PodLock l) {
    // Open WITH a swap behind it is routine. Open with no swap is the case
    // worth flagging: nobody asked for that door to be open.
    final Color c = !l.isOpen
        ? Palette.success
        : (l.swapping ? Palette.warn : Palette.danger);
    final String label = !l.isOpen
        ? 'CLOSED'
        : (l.swapping ? 'OPEN - swap ${l.swapTimeout}s' : 'OPEN - no swap');

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(children: [
        SizedBox(
            width: 46,
            child: Text('Pod ${l.pod}',
                style: TextStyle(
                    fontWeight: FontWeight.w700, color: Palette.text))),
        _chip(label, c),
        const Spacer(),
        Text(!ble.isFitted(l.pod)
                ? 'not fitted'
                : l.online ? 'online' : 'OFFLINE',
            style: TextStyle(
                fontSize: 11.5,
                color: !ble.isFitted(l.pod)
                    ? Palette.textDim
                    : l.online ? Palette.textDim : Palette.danger)),
      ]),
    );
  }

  Widget _chip(String text, Color c) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          border: Border.all(color: c),
          borderRadius: BorderRadius.circular(5),
        ),
        child: Text(text,
            style:
                TextStyle(fontSize: 11, color: c, fontWeight: FontWeight.w600)),
      );

  Widget _subTitle(String t) => Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Text(t,
            style: TextStyle(
                fontSize: 11,
                letterSpacing: 1.2,
                fontWeight: FontWeight.w700,
                color: Palette.textDim)),
      );

  Widget _kv(String k, String v, {Color? colour}) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          SizedBox(
              width: 130,
              child: Text(k,
                  style: TextStyle(fontSize: 12.5, color: Palette.textDim))),
          Expanded(
              child: Text(v,
                  style: TextStyle(
                      fontSize: 12.5,
                      fontFamily: AppFonts.mono,
                      color: colour ?? Palette.text))),
        ]),
      );

  Widget _stationCard(BuildContext context, StationFaults s) {
    // Faults from bays that are not installed are noise, not news. The
    // master reports a fixed pod count whatever is fitted, so an unpopulated
    // cabinet otherwise shows a permanent row of CRITICAL POD_OFFLINE that
    // can never be cleared - and standing red teaches people to stop reading
    // this screen.
    final active =
        s.allActive.where((f) => f.isStation || ble.isFitted(f.slot)).toList();
    final suppressed = s.allActive.length - active.length;
    final stale = s.isStale(DateTime.now());

    return _Card(
      title: Row(children: [
        Text(s.sid.toUpperCase()),
        if (!stale) ...const [SizedBox(width: 8), _LiveDot()],
      ]),
      action: stale
          ? Text('STALE',
              style: TextStyle(fontSize: 10, color: Palette.warn, fontWeight: FontWeight.w900))
          : null,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        // main is pinned at the top — it is the fault to act on first.
        if (!s.main.isOk && (s.main.slot == 0 || ble.isFitted(s.main.slot)))
          _mainErrorBanner(s.main),

        if (active.isEmpty)
          Container(
            padding: const EdgeInsets.symmetric(vertical: 18),
            alignment: Alignment.center,
            child: Column(children: [
              Icon(Icons.verified_outlined, color: Palette.success, size: 30),
              const SizedBox(height: 8),
              Text('All systems OK',
                style: TextStyle(color: Palette.success, fontWeight: FontWeight.w700, fontSize: 13, letterSpacing: 1)),
            ]),
          )
        else ...[
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Text('${active.length} ACTIVE FAULT${active.length == 1 ? '' : 'S'}',
              style: TextStyle(fontSize: 10, color: Palette.textDim, fontWeight: FontWeight.w700, letterSpacing: 1)),
          ),
          ...active.map((f) => _faultRow(context, f)),
        ],
        if (suppressed > 0)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
                '$suppressed fault${suppressed == 1 ? '' : 's'} hidden from '
                'bays not fitted (${ble.fittedPods} configured)',
                style: TextStyle(fontSize: 10, color: Palette.textDim)),
          ),

        const SizedBox(height: 10),
        _podOnlineStrip(s),

        // The station word is shown raw as well: bits 10..31 have no name in
        // firmware, so a future bit still shows up here even if it decodes to
        // the generic "Fault" label.
        Padding(
          padding: const EdgeInsets.only(top: 10),
          child: Row(children: [
            Text('STA WORD',
              style: TextStyle(fontSize: 9, color: Palette.textDim, fontWeight: FontWeight.w700, letterSpacing: 1)),
            const SizedBox(width: 8),
            Text('0x${s.sta.toRadixString(16).toUpperCase().padLeft(8, '0')}',
              style: TextStyle(fontSize: 11, color: Palette.text, fontFamily: AppFonts.mono, fontWeight: FontWeight.w700)),
          ]),
        ),
      ]),
    );
  }

  Widget _faultRow(BuildContext context, FaultCode f) {
    final c = _sevColor(f.sev);
    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: Palette.dataBg,
        border: Border(left: BorderSide(color: c, width: 3)),
        borderRadius: const BorderRadius.only(
          topRight: Radius.circular(6), bottomRight: Radius.circular(6)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(_sevIcon(f.sev), size: 15, color: c),
          const SizedBox(width: 9),
          Text(f.displayCode,
            style: TextStyle(fontSize: 11, fontWeight: FontWeight.w900, color: c, fontFamily: AppFonts.mono)),
          const SizedBox(width: 9),
          Expanded(
            child: Text(f.isStation ? f.sentence : f.withPod,
              style: TextStyle(fontSize: 12, color: Palette.text, fontWeight: FontWeight.w600)),
          ),
          Text(_sevLabel(f.sev),
            style: TextStyle(fontSize: 8.5, color: c, fontWeight: FontWeight.w900, letterSpacing: 0.5)),
        ]),
        _fixButtons(context, ble, f),
      ]),
    );
  }

  /// Per-pod online strip. Shows every pod the station reported, so a slot with
  /// no fault entry is visibly absent rather than silently assumed healthy.
  Widget _podOnlineStrip(StationFaults s) {
    if (s.pods.isEmpty) {
      return Text('No pod entries reported',
        style: TextStyle(fontSize: 10, color: Palette.textDim));
    }
    return Wrap(spacing: 6, runSpacing: 6, children: s.pods.map((p) {
      if (!ble.isFitted(p.p)) {
        return _podStripChip(p.p, 'NOT FITTED', Palette.textDim);
      }
      final c = !p.online
          ? Palette.danger
          : (p.hasFault ? _sevColor(p.worstSev ?? 1) : Palette.success);
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
        decoration: BoxDecoration(
          color: c.withValues(alpha: 0.12),
          border: Border.all(color: c.withValues(alpha: 0.5)),
          borderRadius: BorderRadius.circular(6),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Text('POD ${p.p}',
            style: TextStyle(fontSize: 10, fontWeight: FontWeight.w900, color: c, fontFamily: AppFonts.mono)),
          const SizedBox(width: 6),
          Text(p.online ? (p.hasFault ? 'FAULT' : 'OK') : 'OFFLINE',
            style: TextStyle(fontSize: 9, fontWeight: FontWeight.w700, color: Palette.textDim)),
        ]),
      );
    }).toList());
  }

  Widget _podStripChip(int pod, String label, Color c) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
        decoration: BoxDecoration(
          color: c.withValues(alpha: 0.12),
          border: Border.all(color: c.withValues(alpha: 0.5)),
          borderRadius: BorderRadius.circular(6),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Text('POD $pod',
              style: TextStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.w900,
                  color: c,
                  fontFamily: AppFonts.mono)),
          const SizedBox(width: 6),
          Text(label,
              style: TextStyle(
                  fontSize: 9,
                  fontWeight: FontWeight.w700,
                  color: Palette.textDim)),
        ]),
      );

  Widget _noDataBox(String hint) => Padding(
    padding: const EdgeInsets.all(20),
    child: Text(hint,
      style: TextStyle(color: Palette.textDim, fontSize: 11, letterSpacing: 1, height: 1.5),
      textAlign: TextAlign.center),
  );
}

class _LiveDot extends StatefulWidget {
  const _LiveDot();
  @override
  State<_LiveDot> createState() => _LiveDotState();
}

class _LiveDotState extends State<_LiveDot> with SingleTickerProviderStateMixin {
  late AnimationController _ctrl;
  @override
  void initState() { super.initState(); _ctrl = AnimationController(vsync: this, duration: const Duration(seconds: 1))..repeat(reverse: true); }
  @override
  void dispose() { _ctrl.dispose(); super.dispose(); }
  @override
  Widget build(BuildContext context) => FadeTransition(
    opacity: _ctrl,
    child: Row(mainAxisSize: MainAxisSize.min, children: [
      Icon(Icons.circle, size: 8, color: Palette.success),
      const SizedBox(width: 4),
      Text('LIVE', style: TextStyle(fontSize: 9, color: Palette.success, fontWeight: FontWeight.w700)),
    ]),
  );
}

// ══════════════════════════════════════════════════════════════
//  Pod Detail Tab
// ══════════════════════════════════════════════════════════════
class PodDetailTab extends StatefulWidget {
  final BleService ble;
  const PodDetailTab({super.key, required this.ble});
  @override
  State<PodDetailTab> createState() => _PodDetailTabState();
}

class _PodDetailTabState extends State<PodDetailTab> {
  /// Null while the station grid is showing, and a live controller once a bay
  /// has been tapped. Which of the two it is *is* the screen's mode, so there
  /// is no second flag that can fall out of step with it.
  PageController? _pageCtrl;
  int _lastSelected = 0;

  /// Re-reads the open pod on a timer.
  ///
  /// Pod Summary used to push all twelve pods once a second and keep the whole
  /// screen live. It is gone, and re-walking twelve pods that often would mean
  /// twelve round trips a second. Re-reading only the pod being LOOKED AT is
  /// one round trip, and the pod being looked at is the only one whose numbers
  /// are on screen.
  ///
  /// 2 s is chosen against LinkMonitor.staleWarn (5 s): slow enough to leave
  /// the link mostly idle, fast enough that two misses in a row still do not
  /// trip the banner.
  Timer? _podPoll;

  @override
  void initState() {
    super.initState();
    _podPoll = Timer.periodic(const Duration(seconds: 2), (_) {
      // Only while a pod page is actually open. On the grid there is no
      // single selected pod worth polling, and off this tab nothing is shown.
      if (!mounted || _pageCtrl == null) return;
      if (widget.ble.state != ConnectionState.connected) return;
      widget.ble.readPodDetail(preserveWhileLoading: true);
    });
  }

  @override
  void dispose() {
    _podPoll?.cancel();
    _pageCtrl?.dispose();
    super.dispose();
  }

  void _openPod(int pod) {
    widget.ble.selectPod(pod);
    widget.ble.readPodDetail();
    setState(() {
      _lastSelected = pod;
      _pageCtrl = PageController(initialPage: pod - 1);
    });
  }

  void _showGrid() {
    setState(() {
      _pageCtrl?.dispose();
      _pageCtrl = null;
    });
  }

  void _onPageChanged(int idx) {
    final pod = idx + 1;
    if (widget.ble.selectedPod != pod) {
      widget.ble.selectPod(pod);
      widget.ble.readPodDetail();
    }
  }

  @override
  Widget build(BuildContext context) {
    final ctrl = _pageCtrl;
    if (ctrl == null) return _buildGrid();

    final ble = widget.ble;
    final d = ble.podDetail;

    // Sync PageController if something else changed the selected pod
    if (_lastSelected != ble.selectedPod) {
      _lastSelected = ble.selectedPod;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (ctrl.hasClients && ctrl.page?.round() != ble.selectedPod - 1) {
          ctrl.animateToPage(
            ble.selectedPod - 1,
            duration: const Duration(milliseconds: 300),
            curve: Curves.easeOut,
          );
        }
      });
    }

    // Back returns to the grid rather than leaving the station screen: from
    // inside a pod, "back" means the cabinet you opened it from.
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _showGrid();
      },
      child: PageView.builder(
        controller: ctrl,
        // Driven by the gateway's reported pod count, so a 2-pod station
        // offers two pages instead of three dead ones.
        itemCount: ble.podPageCount,
        onPageChanged: _onPageChanged,
        itemBuilder: (_, idx) => _buildPodPage(context, idx + 1, d),
      ),
    );
  }

  // ── Station grid ──────────────────────────────────────────────
  //
  // Every bay at once, which is how someone standing at the cabinet thinks
  // about it. The pager underneath still exists and still swipes; this is the
  // way in to it, replacing a blind swipe through up to twelve pages.

  Widget _buildGrid() {
    final ble = widget.ble;
    final n = ble.podPageCount;
    final live = ble.lastSummaryAt != null &&
        DateTime.now().difference(ble.lastSummaryAt!) < kFaultStale;

    return RefreshIndicator(
      color: Palette.accent,
      backgroundColor: Palette.card,
      onRefresh: () async {
        await ble.readPodSummary();
        await ble.readFaults();
      },
      child: SingleChildScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(12),
        child: Column(children: [
          _Card(
            title: Row(children: [
              const Text('THIS STATION'),
              const SizedBox(width: 8),
              if (live) const _LiveDot(),
            ]),
            action: Text('$n BAYS',
                style: TextStyle(
                    fontSize: 10,
                    color: Palette.textDim,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 1)),
            child: Column(children: [
              GridView.count(
                crossAxisCount: 3,
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                mainAxisSpacing: 10,
                crossAxisSpacing: 10,
                childAspectRatio: 1.12,
                children: [
                  for (int pod = 1; pod <= n; pod++) _bayTile(pod),
                ],
              ),
              const SizedBox(height: 14),
              _legend(),
            ]),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
            child: Text('Tap a bay for its cells, temperatures and faults.',
                style: TextStyle(fontSize: 11, color: Palette.textDim)),
          ),
        ]),
      ),
    );
  }

  Widget _bayTile(int pod) {
    final ble = widget.ble;
    final st = podStateFor(ble, pod);
    final c = podStateColor(st,
        sev: ble.faults.primary?.podFor(pod)?.worstSev);
    final flat = st == PodState.notFitted || st == PodState.noData;
    final soc = (ble.podSummaryFor(pod)?['soc'] as num?);

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: () => _openPod(pod),
        borderRadius: BorderRadius.circular(10),
        child: Container(
          decoration: BoxDecoration(
            color: flat ? Palette.dataBg : c.withValues(alpha: 0.13),
            border: Border.all(
                color: flat ? Palette.border : c.withValues(alpha: 0.65),
                width: flat ? 1 : 1.4),
            borderRadius: BorderRadius.circular(10),
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Text(pod.toString().padLeft(2, '0'),
                  style: TextStyle(
                      fontSize: 25,
                      fontWeight: FontWeight.w900,
                      color: flat ? Palette.textDim : Palette.text,
                      fontFamily: AppFonts.mono,
                      letterSpacing: 1)),
              const SizedBox(height: 5),
              Text(podStateLabel(st),
                  style: TextStyle(
                      fontSize: 8.5,
                      fontWeight: FontWeight.w900,
                      color: c,
                      letterSpacing: 0.6)),
              // Only where it means something: a bay with no telemetry must
              // not show "0%", which reads as a flat pack rather than silence.
              if (soc != null && !flat) ...[
                const SizedBox(height: 2),
                Text('${soc.toStringAsFixed(0)}%',
                    style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        color: _socColor(soc),
                        fontFamily: AppFonts.mono)),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _legend() => Wrap(
        spacing: 14,
        runSpacing: 7,
        children: [
          for (final s in PodState.values)
            Row(mainAxisSize: MainAxisSize.min, children: [
              Container(
                width: 9,
                height: 9,
                decoration: BoxDecoration(
                  color: s == PodState.notFitted || s == PodState.noData
                      ? Colors.transparent
                      : podStateColor(s),
                  border: Border.all(color: podStateColor(s)),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              const SizedBox(width: 5),
              Text(podStateLabel(s),
                  style: TextStyle(
                      fontSize: 9.5,
                      color: Palette.textDim,
                      fontWeight: FontWeight.w700)),
            ]),
        ],
      );

  Widget _buildPodPage(BuildContext context, int podNum, Map<String, dynamic>? d) {
    final ble = widget.ble;
    // Only show data if it's for the currently-viewed pod
    // Trust the payload's own `pod` field, not just our local selection:
    // selectPod() updates selectedPod synchronously, before any GATT
    // traffic, while podDetail still holds the PREVIOUS pod's JSON. Without
    // this the header can read POD 3 OF 5 above pod 2's telemetry.
    final int? dPod = (d?['pod'] as num?)?.toInt();
    final bool forThisPod =
        d != null && (dPod == podNum || (d['error'] != null && dPod == null));
    final data = (ble.selectedPod == podNum && forThisPod) ? d : null;
    return RefreshIndicator(
      color: Palette.accent,
      backgroundColor: Palette.card,
      onRefresh: () => ble.readPodDetail(),
      child: SingleChildScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(12),
        child: Column(children: [
        if (ble.totalPods > 0 && !ble.isFitted(podNum))
          _notFittedCard(podNum, ble),
        // The ALL BAYS / POD n OF m / READ card and its twelve bay dots used
        // to sit here. Opening a pod now shows that pod and nothing else.
        //
        // Nothing was stranded by removing it:
        //   ALL BAYS -> the device Back gesture, already wired to _showGrid()
        //               by the PopScope in build(); from inside a pod, "back"
        //               means the cabinet you opened it from.
        //   READ     -> pull down. This page is wrapped in a RefreshIndicator
        //               whose onRefresh is the same ble.readPodDetail().
        //   bay dots -> swipe left/right, which is what the dots described
        //               rather than controlled; they were never tappable.
        if (data != null) ..._buildPodBody(podNum, data)
        else
          Container(
            padding: const EdgeInsets.all(40),
            child: Text('Swipe or tap READ', style: TextStyle(color: Palette.textDim, letterSpacing: 1), textAlign: TextAlign.center),
          ),
      ]),
      ),
    );
  }

  /// Shown for a bay the operator has marked as not installed, so an empty
  /// slot reads as empty rather than as a pod that is failing to answer.
  Widget _notFittedCard(int podNum, BleService ble) => _Card(
        title: const Text('BAY NOT FITTED'),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(children: [
            Icon(Icons.block, color: Palette.textDim, size: 26),
            const SizedBox(height: 8),
            Text(
              'Pod $podNum is outside the ${ble.fittedPods} bays configured for '
              'this station, so no data is expected here.',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 12, color: Palette.textDim),
            ),
            const SizedBox(height: 4),
            Text('Change this in Profile > Station layout.',
                style: TextStyle(fontSize: 10, color: Palette.textDim)),
          ]),
        ),
      );

  /// Cross-checks the pod's own numbers against each other.
  ///
  /// The same checks the Station Test section runs, surfaced where the data actually is:
  /// a pack whose cells do not add up to its reported voltage should be
  /// visible during ordinary use, not only when somebody remembers to run a
  /// self-test. Silent when everything passes - a green tick on every screen
  /// is noise.
  Widget? _integrityCard(int podNum, Map<String, dynamic> d) {
    final results = integrityChecksForPod(d, podNum,
        expectedCells: widget.ble.expectedCells);
    final bad = results
        .where((r) => r.status == CheckStatus.fail || r.status == CheckStatus.warn)
        .toList();
    if (bad.isEmpty) return null;

    final worst = bad.any((r) => r.status == CheckStatus.fail)
        ? Palette.danger
        : Palette.warn;
    return _Card(
      title: Text('DATA INTEGRITY',
          style: TextStyle(color: worst, fontWeight: FontWeight.w800)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final r in bad)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Icon(
                    r.status == CheckStatus.fail
                        ? Icons.error_outline
                        : Icons.warning_amber_outlined,
                    size: 15,
                    color: r.status == CheckStatus.fail
                        ? Palette.danger
                        : Palette.warn),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(r.name,
                          style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w700,
                              color: Palette.text)),
                      Text(r.detail,
                          style: TextStyle(
                              fontSize: 10,
                              color: Palette.textDim,
                              fontFamily: AppFonts.mono)),
                    ],
                  ),
                ),
              ]),
            ),
        ],
      ),
    );
  }

  List<Widget> _buildPodBody(int podNum, Map<String, dynamic> d) {
    final samples = widget.ble.historyFor(podNum);

    // Firmware answers an unusable slot with {"error":...}. Without this the
    // card renders a full body of '--' and reads as "connected but idle".
    final err = d['error'];
    if (err != null) {
      final total = (d['total'] as num?)?.toInt();
      return [
        _Card(
          title: const Text('POD UNAVAILABLE'),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(children: [
              Icon(Icons.report_gmailerrorred_outlined, color: Palette.warn, size: 30),
              const SizedBox(height: 10),
              Text(
                // The firmware's own text embeds a literal "(1-5)" that goes
                // stale the moment BLE_MAX_PODS changes, so phrase it from the
                // numbers the gateway actually reports.
                total != null
                    ? 'Pod $podNum is not connected.\nThis station reports $total pod${total == 1 ? '' : 's'}.'
                    : 'Pod $podNum is not available.',
                textAlign: TextAlign.center,
                style: TextStyle(color: Palette.textDim, fontSize: 12, height: 1.5),
              ),
            ]),
          ),
        ),
        ..._podFaultCards(podNum),
        _unlockCard(context, widget.ble, podNum),
      ];
    }

    final integrity = _integrityCard(podNum, d);

    return [
      _socBar(d),
      // Above the fault cards: a pack whose cells do not add up is a reason
      // to distrust every number below, including the fault flags.
      if (integrity != null) integrity,
      ..._podFaultCards(podNum),
      _unlockCard(context, widget.ble, podNum),
      _Card(
        title: const Text('TELEMETRY'),
        child: GridView.count(
          crossAxisCount: 2, shrinkWrap: true, physics: const NeverScrollableScrollPhysics(),
          mainAxisSpacing: 8, crossAxisSpacing: 8, childAspectRatio: 1.7,
          children: [
            _DataItem(label: 'Pack V', value: (d['pack_v'] as num?)?.toStringAsFixed(3) ?? '--', unit: 'V', color: Palette.volt),
            _DataItem(label: 'Pack I', value: (d['pack_i'] as num?)?.toStringAsFixed(2) ?? '--', unit: 'A', color: Palette.curr),
            _DataItem(label: 'SOH', value: '${d['soh'] ?? '--'}', unit: '%', color: Palette.soh),
            _DataItem(label: 'Cycles', value: '${d['cycles'] ?? '--'}', unit: 'count', color: Palette.cycle),
            _DataItem(label: 'Min Cell', value: (d['min_cv'] is num) ? ((d['min_cv'] as num) / 1000).toStringAsFixed(3) : '--', unit: 'V', color: Palette.volt),
            _DataItem(label: 'Max Cell', value: (d['max_cv'] is num) ? ((d['max_cv'] as num) / 1000).toStringAsFixed(3) : '--', unit: 'V', color: Palette.volt),
            _DataItem(label: 'Avail Cap', value: (d['avail_cap'] is num) ? (d['avail_cap'] as num).toStringAsFixed(1) : '--', unit: 'Ah', color: Palette.cap),
            _DataItem(label: 'Relay', value: '${d['relay'] ?? '--'}', unit: 'state', color: Palette.text),
          ],
        ),
      ),
      if (d['cells'] is List) _cellsCard(d['cells'] as List),
      if (d['temps'] is List) _tempsCard('NTC TEMPERATURES', d['temps'] as List, 'T'),
      if (d['pdu_temps'] is List) _tempsCard('PDU TEMPERATURES', d['pdu_temps'] as List, 'PDU'),
      _Card(child: _DataItem(label: 'Pod NTC Temp', value: (d['pod_temp'] as num?)?.toStringAsFixed(1) ?? '--', unit: 'C', color: Palette.temp)),
      if (samples.length >= 2) _trendsCard(samples),
    ];
  }

  /// Decoded fault chips for this slot (Screen B, §6).
  ///
  /// Three distinct states, deliberately not collapsed into two: this pod has
  /// faults / this pod is clean / this pod was not in the fault report at all.
  /// The last is not the same as healthy — the summary and fault arrays are
  /// clamped by different firmware constants and can disagree in length.
  List<Widget> _podFaultCards(int podNum) {
    final station = widget.ble.faults.primary;
    if (station == null) return const [];
    final pf = station.podFor(podNum);

    if (pf == null) {
      return [
        _Card(
          title: const Text('SLOT FAULTS'),
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Text('No fault data reported for pod $podNum.',
              textAlign: TextAlign.center,
              style: TextStyle(color: Palette.textDim, fontSize: 11, height: 1.5)),
          ),
        ),
      ];
    }

    return [
      _Card(
        title: const Text('SLOT FAULTS'),
        action: Text(pf.online ? 'ONLINE' : 'OFFLINE',
          style: TextStyle(
            fontSize: 10, fontWeight: FontWeight.w900, letterSpacing: 1,
            color: pf.online ? Palette.success : Palette.danger)),
        child: !pf.hasFault
            ? Padding(
                padding: const EdgeInsets.symmetric(vertical: 14),
                child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                  Icon(Icons.check_circle_outline, color: Palette.success, size: 18),
                  const SizedBox(width: 8),
                  Text('No faults reported',
                    style: TextStyle(color: Palette.success, fontSize: 12, fontWeight: FontWeight.w700)),
                ]),
              )
            : Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(spacing: 6, runSpacing: 6,
                    children: pf.decoded.map(_faultChip).toList()),
                  // One button per fixable fault. LOCK_FAIL and LOCK_STUCK
                  // both resolve to the same unlock pulse and share a
                  // cooldown key, so pressing either damps both.
                  for (final f in pf.decoded)
                    _fixButtons(context, widget.ble, f),
                ],
              ),
      ),
    ];
  }

  Widget _trendsCard(List<PodSample> samples) {
    return _Card(
      title: Text('TRENDS (last ${samples.length}s)'),
      child: Column(children: [
        _chart('Voltage', samples.map((s) => s.v).toList(),   'V', Palette.volt),
        const SizedBox(height: 12),
        _chart('Current', samples.map((s) => s.i).toList(),   'A', Palette.curr),
        const SizedBox(height: 12),
        _chart('SOC',     samples.map((s) => s.soc).toList(), '%', Palette.soc, minY: 0, maxY: 100),
      ]),
    );
  }

  Widget _chart(String label, List<double> values, String unit, Color color,
      {double? minY, double? maxY}) {
    if (values.isEmpty) return const SizedBox.shrink();
    final spots = <FlSpot>[
      for (int i = 0; i < values.length; i++) FlSpot(i.toDouble(), values[i]),
    ];
    final vMin = values.reduce((a, b) => a < b ? a : b);
    final vMax = values.reduce((a, b) => a > b ? a : b);
    // Auto-scale y-axis with small padding if caller didn't provide range
    final double padLo = minY ?? (vMin - (vMax - vMin).abs() * 0.1 - 0.01);
    final double padHi = maxY ?? (vMax + (vMax - vMin).abs() * 0.1 + 0.01);
    final last = values.last;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [
        Text(label, style: TextStyle(fontSize: 10, color: Palette.textDim, fontWeight: FontWeight.w700, letterSpacing: 1)),
        const Spacer(),
        Text('${last.toStringAsFixed(2)} $unit',
          style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: color, fontFamily: AppFonts.mono)),
      ]),
      const SizedBox(height: 4),
      SizedBox(
        height: 70,
        child: LineChart(LineChartData(
          minX: 0,
          maxX: (values.length - 1).toDouble(),
          minY: padLo,
          maxY: padHi,
          gridData: const FlGridData(show: false),
          titlesData: const FlTitlesData(show: false),
          borderData: FlBorderData(show: false),
          lineTouchData: const LineTouchData(enabled: false),
          lineBarsData: [
            LineChartBarData(
              spots: spots,
              isCurved: false,
              color: color,
              barWidth: 1.5,
              isStrokeCapRound: true,
              dotData: const FlDotData(show: false),
              belowBarData: BarAreaData(
                show: true,
                color: color.withOpacity(0.15),
              ),
            ),
          ],
        )),
      ),
    ]);
  }

  Widget _socBar(Map<String, dynamic> d) {
    final soc = (d['soc'] as num?) ?? 0;
    return _Card(child: Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(color: Palette.dataBg, borderRadius: BorderRadius.circular(8)),
      child: Column(children: [
        Row(children: [
          Text('POD ${d['pod']} - SOC',
            style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: Palette.textDim, letterSpacing: 0.5)),
          const Spacer(),
          Text('${soc.toStringAsFixed(1)} %',
            style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700, color: _socColor(soc), fontFamily: AppFonts.mono)),
        ]),
        const SizedBox(height: 6),
        Container(
          height: 10,
          decoration: BoxDecoration(color: Palette.card, borderRadius: BorderRadius.circular(5)),
          child: FractionallySizedBox(
            alignment: Alignment.centerLeft,
            widthFactor: (soc.toDouble() / 100).clamp(0.0, 1.0),
            child: Container(decoration: BoxDecoration(color: _socColor(soc), borderRadius: BorderRadius.circular(5))),
          ),
        ),
      ]),
    ));
  }

  Widget _cellsCard(List cells) {
    final vals = cells.map((e) => (e as num).toInt()).toList();
    final vMin = vals.where((v) => v > 0).fold<int>(99999, (a,b) => a < b ? a : b);
    final vMax = vals.fold<int>(0, (a,b) => a > b ? a : b);
    return _Card(
      title: const Text('CELL VOLTAGES (V)'),
      child: GridView.count(
        crossAxisCount: 4, shrinkWrap: true, physics: const NeverScrollableScrollPhysics(),
        mainAxisSpacing: 6, crossAxisSpacing: 6, childAspectRatio: 1.6,
        children: List.generate(vals.length, (i) {
          final mv = vals[i];
          final color = mv == vMin ? Palette.danger : mv == vMax ? Palette.success : _cellColor(mv);
          return Container(
            padding: const EdgeInsets.all(4),
            decoration: BoxDecoration(
              color: Palette.dataBg,
              border: Border(left: BorderSide(color: color, width: 3)),
              borderRadius: BorderRadius.circular(6),
            ),
            child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
              Text('C${i+1}', style: TextStyle(fontSize: 10, color: Palette.textDim, fontWeight: FontWeight.w600)),
              Text((mv / 1000).toStringAsFixed(3), style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: color, fontFamily: AppFonts.mono)),
            ]),
          );
        }),
      ),
    );
  }

  Widget _tempsCard(String title, List temps, String prefix) {
    return _Card(
      title: Text(title),
      child: Wrap(spacing: 6, runSpacing: 6,
        children: List.generate(temps.length, (i) {
          final t = (temps[i] as num).toDouble();
          final color = t > 55 ? Palette.danger : t > 45 ? Palette.warn : Palette.success;
          return Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(color: Palette.dataBg, borderRadius: BorderRadius.circular(6)),
            child: Column(children: [
              Text('$prefix${i+1}', style: TextStyle(fontSize: 10, color: Palette.textDim, fontWeight: FontWeight.w600)),
              Text(t.toStringAsFixed(1), style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: color, fontFamily: AppFonts.mono)),
            ]),
          );
        }),
      ),
    );
  }
}

// ══════════════════════════════════════════════════════════════
//  Log Tab
// ══════════════════════════════════════════════════════════════
class LogTab extends StatelessWidget {
  final BleService ble;
  const LogTab({super.key, required this.ble});

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      padding: const EdgeInsets.all(12),
      child: _Card(
        title: const Text('BLE LOG'),
        child: Column(children: [
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(color: Palette.logBg, borderRadius: BorderRadius.circular(8)),
            constraints: const BoxConstraints(maxHeight: 500),
            child: SingleChildScrollView(
              reverse: true,
              child: Column(children: ble.logs.map((e) => _logEntry(e)).toList()),
            ),
          ),
          const SizedBox(height: 8),
          SizedBox(width: double.infinity, child: ElevatedButton(
            onPressed: () => ble.clearLog(),
            style: ElevatedButton.styleFrom(backgroundColor: Palette.border, foregroundColor: Palette.text),
            child: const Text('Clear Log', style: TextStyle(fontWeight: FontWeight.w700, letterSpacing: 0.5)),
          )),
        ]),
      ),
    );
  }

  Widget _logEntry(LogEntry e) {
    final ts = '${e.ts.hour.toString().padLeft(2,'0')}:${e.ts.minute.toString().padLeft(2,'0')}:${e.ts.second.toString().padLeft(2,'0')}';
    Color color;
    String prefix;
    switch (e.type) {
      case LogType.tx: color = Palette.curr; prefix = 'TX'; break;
      case LogType.rx: color = Palette.soc; prefix = 'RX'; break;
      case LogType.err: color = Palette.danger; prefix = 'ERR'; break;
      case LogType.info: color = Palette.volt; prefix = 'INFO'; break;
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 1),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('[$ts] ', style: TextStyle(fontSize: 10, color: Palette.textDim, fontFamily: AppFonts.mono)),
        Text('[$prefix] ', style: TextStyle(fontSize: 10, color: color, fontFamily: AppFonts.mono, fontWeight: FontWeight.w700)),
        Expanded(child: Text(e.msg, style: TextStyle(fontSize: 10, color: color, fontFamily: AppFonts.mono))),
      ]),
    );
  }
}

// ══════════════════════════════════════════════════════════════
//  Settings / Profile Tab
// ══════════════════════════════════════════════════════════════
class SettingsTab extends StatelessWidget {
  final BleService ble;
  const SettingsTab({super.key, required this.ble});

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      padding: const EdgeInsets.all(12),
      child: Column(children: [
        // Profile Card
        _Card(child: Column(children: [
          Container(
            width: 72, height: 72,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: [Palette.accent, Palette.accent.withOpacity(0.6)]),
            ),
            child: Center(child: Text(AppProfile.current.userInitials, style: const TextStyle(fontSize: 26, fontWeight: FontWeight.w700, color: Colors.white))),
          ),
          const SizedBox(height: 10),
          Text(AppProfile.current.userName, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w900, letterSpacing: 1)),
          Text(AppProfile.current.role, style: TextStyle(fontSize: 13, color: Palette.textDim, fontWeight: FontWeight.w600)),
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
            decoration: BoxDecoration(
              color: Palette.accent.withOpacity(0.2),
              border: Border.all(color: Palette.accent),
              borderRadius: BorderRadius.circular(20),
            ),
            child: Text('● Session Active', style: TextStyle(fontSize: 11, color: Palette.accent, fontWeight: FontWeight.w600)),
          ),
          const SizedBox(height: 14),
          Row(children: [
            Expanded(child: _statBox('${ble.readCount}', 'Reads')),
            const SizedBox(width: 8),
            Expanded(child: _statBox(ble.state == ConnectionState.connected ? 'Online' : 'Offline', 'BLE')),
          ]),
          const SizedBox(height: 8),
          Row(children: [
            Expanded(child: _statBox((ble.deviceName ?? '--').replaceAll(RegExp(r'^BSS[X]?_'), ''), 'Station')),
            const SizedBox(width: 8),
            Expanded(child: _statBox('${ble.stationInfo?['version'] ?? '--'}', 'FW Ver')),
          ]),
        ])),

        // Device Parameters (WiFi + MQTT) — editable via BLE
        _Card(
          title: const Text('DEVICE PARAMETERS'),
          action: GestureDetector(
            onTap: () => ble.requestParams(),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
              decoration: BoxDecoration(border: Border.all(color: Palette.accent), borderRadius: BorderRadius.circular(4)),
              child: Text('READ', style: TextStyle(fontSize: 10, color: Palette.accent, fontWeight: FontWeight.w700)),
            ),
          ),
          child: ble.params == null
            ? Padding(
                padding: const EdgeInsets.symmetric(vertical: 20),
                child: Text('Tap READ to load current parameters',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Palette.textDim, fontSize: 12)),
              )
            : Column(children: [
                _paramRow(context, 'WiFi SSID', 'wifi_ssid', ble.params!['wifi_ssid'], Icons.wifi, false),
                _paramRow(context, 'WiFi Password', 'wifi_pass', ble.params!['wifi_pass'], Icons.lock, true),
                _paramRow(context, 'MQTT Host', 'mqtt_host', ble.params!['mqtt_host'], Icons.cloud, false),
                _paramRow(context, 'MQTT Port', 'mqtt_port', '${ble.params!['mqtt_port'] ?? '--'}', Icons.numbers, false, isNumeric: true),
                // The firmware has always accepted these (BLE_SetParam) and
                // Mqtt_handler passes them to client.connect(), but the app
                // dropped them from the params dump, so a credentialed broker
                // could not be configured from the phone at all.
                _paramRow(context, 'MQTT User', 'mqtt_user', '${ble.params!['mqtt_user'] ?? '--'}', Icons.person, false),
                _paramRow(context, 'MQTT Password', 'mqtt_pass', '${ble.params!['mqtt_pass'] ?? '--'}', Icons.key, true),
                const SizedBox(height: 10),
                SizedBox(
                  width: double.infinity,
                  height: 44,
                  child: OutlinedButton.icon(
                    onPressed: () => _confirmSaveReboot(context),
                    icon: Icon(Icons.save_alt, color: Palette.warn, size: 18),
                    label: Text('SAVE & REBOOT',
                      style: TextStyle(color: Palette.warn, fontWeight: FontWeight.w700, letterSpacing: 1)),
                    style: OutlinedButton.styleFrom(
                      side: BorderSide(color: Palette.warn),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                    ),
                  ),
                ),
              ]),
        ),

        // Appearance — Dark/Light theme toggle
        _Card(
          title: const Text('APPEARANCE'),
          child: ValueListenableBuilder<ThemeMode>(
            valueListenable: themeModeNotifier,
            builder: (_, mode, __) {
              final isLight = mode == ThemeMode.light;
              return Row(children: [
                Container(
                  width: 34, height: 34,
                  decoration: BoxDecoration(color: Palette.volt.withOpacity(0.2), borderRadius: BorderRadius.circular(8)),
                  child: Icon(isLight ? Icons.light_mode : Icons.dark_mode, size: 18, color: Palette.volt),
                ),
                const SizedBox(width: 10),
                Expanded(child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(isLight ? 'Light Mode' : 'Dark Mode',
                      style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
                    Text('Tap to switch theme',
                      style: TextStyle(fontSize: 11, color: Palette.textDim)),
                  ],
                )),
                Switch(
                  value: isLight,
                  activeColor: Palette.accent,
                  onChanged: (v) => toggleTheme(v ? ThemeMode.light : ThemeMode.dark),
                ),
              ]);
            },
          ),
        ),

        // Station layout - how many bays are really there, and how big the
        // packs are. Both are per-station and drive what the rest of the app
        // treats as a fault rather than as an empty slot.
        _Card(
          title: const Text('STATION LAYOUT'),
          child: ValueListenableBuilder<int>(
            valueListenable: StationLayout.revision,
            builder: (_, __, ___) {
              final sid = ble.stationId;
              if (sid.isEmpty) {
                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: 10),
                  child: Text('Connect to a station to configure its layout.',
                      style: TextStyle(fontSize: 11, color: Palette.textDim)),
                );
              }
              final fitted = StationLayout.fittedFor(sid);
              final cells = StationLayout.cellsFor(sid);
              return Column(children: [
                _layoutRow(
                  context,
                  'Bays fitted',
                  fitted == 0 ? 'auto (${ble.totalPods})' : '$fitted',
                  'Pods above this are shown as not fitted, and their faults '
                      'are hidden. 0 means trust the station.',
                  (v) => StationLayout.setFitted(sid, v),
                  fitted,
                ),
                const SizedBox(height: 10),
                _layoutRow(
                  context,
                  'Cells per pack',
                  cells == 0 ? 'unknown' : '$cells',
                  'Used by the cell-count integrity check, which is skipped '
                      'while this is unset rather than guessed.',
                  (v) => StationLayout.setCells(sid, v),
                  cells,
                ),
              ]);
            },
          ),
        ),

        // Alarm thresholds (no dashboard banner — values just persisted here)
        _Card(
          title: const Text('ALARM THRESHOLDS'),
          child: ValueListenableBuilder<AlarmThresholds>(
            valueListenable: AlarmThresholds.notifier,
            builder: (_, a, __) => Column(children: [
              Row(children: [
                Expanded(child: Text('Enable alarms',
                  style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700))),
                Switch(
                  value: a.enabled,
                  activeColor: Palette.accent,
                  onChanged: (v) {
                    alarmThresholds.enabled = v;
                    alarmThresholds.save();
                  },
                ),
              ]),
              const SizedBox(height: 6),
              _thresholdRow(context, 'Over temp', '°C', a.overTempC, 40, 80, (v) {
                alarmThresholds.overTempC = v;
                alarmThresholds.save();
              }),
              _thresholdRow(context, 'Low SOC', '%', a.underSocPct, 5, 50, (v) {
                alarmThresholds.underSocPct = v;
                alarmThresholds.save();
              }),
              _thresholdRow(context, 'Cell delta', 'mV', a.cellDeltaMv, 50, 500, (v) {
                alarmThresholds.cellDeltaMv = v;
                alarmThresholds.save();
              }),
            ]),
          ),
        ),

        // Developer mode (password-gated; gates Log tab visibility)
        _Card(
          title: const Text('DEVELOPER'),
          child: ValueListenableBuilder<bool>(
            valueListenable: devModeNotifier,
            builder: (_, on, __) => Row(children: [
              Container(
                width: 34, height: 34,
                decoration: BoxDecoration(color: Palette.textDim.withOpacity(0.15), borderRadius: BorderRadius.circular(8)),
                child: Icon(on ? Icons.lock_open : Icons.lock_outline, size: 18, color: on ? Palette.accent : Palette.textDim),
              ),
              const SizedBox(width: 10),
              Expanded(child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('Developer Mode',
                    style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
                  Text(on ? 'Unlocked — Log tab visible' : 'Password required to enable',
                    style: TextStyle(fontSize: 11, color: Palette.textDim)),
                ],
              )),
              Switch(
                value: on,
                activeColor: Palette.accent,
                onChanged: (v) {
                  if (!v) {
                    // Disabling doesn't need a password
                    setDevMode(false);
                  } else {
                    _promptDevPassword(context);
                  }
                },
              ),
            ]),
          ),
        ),

        // Firmware update - its own page, on the station already connected
        _Card(
          title: const Text('FIRMWARE'),
          child: _cmdButton(context, 'UPDATE FIRMWARE', Palette.accent,
              () => Navigator.of(context).push(MaterialPageRoute(
                  builder: (_) => FirmwareScreen(ble: ble)))),
        ),

        // Control commands
        _Card(
          title: const Text('REMOTE CONTROL'),
          child: Column(children: [
            _cmdButton(context, 'REBOOT DEVICE', Palette.warn, () => _confirmCmd(context, 'reboot')),
            const SizedBox(height: 10),
            _cmdButton(context, 'FACTORY RESET', Palette.danger, () => _confirmCmd(context, 'factory_reset')),
            const SizedBox(height: 12),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(color: Palette.dataBg, borderRadius: BorderRadius.circular(6)),
              child: Text(ble.lastCmdResponse,
                style: TextStyle(fontSize: 11, color: Palette.accent, fontFamily: AppFonts.mono)),
            ),
          ]),
        ),

        // About
        _Card(
          title: const Text('ABOUT'),
          child: Column(children: [
            _aboutRow(Icons.phone_android, AppProfile.current.name, UpdateChecker.fullVersionLabel, Palette.volt),
            _aboutRow(Icons.person, 'Developed by', 'Jay Tank', Palette.success),
            _aboutRow(Icons.settings, 'Station ID', '${ble.stationInfo?['station_id'] ?? 'Not connected'}', Palette.warn),
            _aboutRow(Icons.memory, 'Firmware', '${ble.stationInfo?['version'] ?? '--'} · ${ble.stationInfo?['fw_date'] ?? ''}', Palette.danger),
          ]),
        ),

        // Logout
        if (AppProfile.current.requireLogin) SizedBox(
          width: double.infinity,
          height: 50,
          child: OutlinedButton(
            onPressed: () => _logout(context),
            style: OutlinedButton.styleFrom(
              side: BorderSide(color: Palette.danger),
              foregroundColor: Palette.danger,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
            ),
            child: const Text('◼  SIGN OUT', style: TextStyle(fontWeight: FontWeight.w900, letterSpacing: 1, fontSize: 14)),
          ),
        ),
        const SizedBox(height: 20),
      ]),
    );
  }

  Widget _statBox(String val, String label) => Container(
    padding: const EdgeInsets.all(10),
    decoration: BoxDecoration(color: Palette.dataBg, borderRadius: BorderRadius.circular(8)),
    child: Column(children: [
      Text(val, style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: Palette.accent, fontFamily: AppFonts.mono)),
      const SizedBox(height: 2),
      Text(label.toUpperCase(), style: TextStyle(fontSize: 10, color: Palette.textDim)),
    ]),
  );

  Widget _thresholdRow(BuildContext context, String label, String unit, double value,
      double min, double max, ValueChanged<double> onChanged) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(children: [
        SizedBox(width: 90, child: Text(label,
          style: TextStyle(fontSize: 12, color: Palette.textDim, fontWeight: FontWeight.w600))),
        Expanded(child: Slider(
          min: min,
          max: max,
          value: value.clamp(min, max),
          activeColor: Palette.accent,
          inactiveColor: Palette.border,
          onChanged: onChanged,
        )),
        SizedBox(width: 70, child: Text('${value.toStringAsFixed(0)} $unit',
          textAlign: TextAlign.right,
          style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, fontFamily: AppFonts.mono))),
      ]),
    );
  }

  /// One editable number with its explanation. Zero always means "not set",
  /// never a literal zero bays or zero cells.
  Widget _layoutRow(BuildContext context, String label, String shown,
      String help, Future<void> Function(int) onSet, int current) {
    return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Expanded(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(label,
              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
          Text(help, style: TextStyle(fontSize: 10, color: Palette.textDim)),
        ]),
      ),
      const SizedBox(width: 10),
      OutlinedButton(
        onPressed: () async {
          final ctrl = TextEditingController(
              text: current == 0 ? '' : current.toString());
          final v = await showDialog<int>(
            context: context,
            builder: (c) => AlertDialog(
              backgroundColor: Palette.card,
              title: Text(label,
                  style: TextStyle(fontSize: 14, color: Palette.text)),
              content: TextField(
                controller: ctrl,
                autofocus: true,
                keyboardType: TextInputType.number,
                style: TextStyle(color: Palette.text),
                decoration: const InputDecoration(
                    hintText: '0 to leave unset',
                    border: OutlineInputBorder()),
              ),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(c),
                    child: const Text('CANCEL')),
                ElevatedButton(
                  onPressed: () =>
                      Navigator.pop(c, int.tryParse(ctrl.text.trim()) ?? 0),
                  child: const Text('SET'),
                ),
              ],
            ),
          );
          if (v != null) await onSet(v < 0 ? 0 : v);
        },
        child: Text(shown, style: const TextStyle(fontSize: 12)),
      ),
    ]);
  }

  Future<void> _promptDevPassword(BuildContext context) async {
    // Same secret as the Jaytank login, stored hashed for the same reason:
    // a literal here would put it straight back into `strings` on the APK.
    const correctHash = '0c12fe5cccf09bad9a3cad2a6a3fc2f33e720a7cd29f1f8ed116ca6719145c47';
    final ctrl = TextEditingController();
    String? err;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          backgroundColor: Palette.card,
          title: Row(children: [
            Icon(Icons.lock_outline, color: Palette.accent, size: 20),
            const SizedBox(width: 8),
            const Text('Developer Access'),
          ]),
          content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Enter password to enable Developer Mode and show the Log tab.',
              style: TextStyle(fontSize: 12, color: Palette.textDim)),
            const SizedBox(height: 12),
            TextField(
              controller: ctrl,
              obscureText: true,
              autofocus: true,
              onSubmitted: (_) {
                if (sha256.convert(utf8.encode('bss-gateway-monitor|dev|${ctrl.text}'))
                        .toString() == correctHash) { Navigator.pop(ctx, true); }
                else { setLocal(() => err = 'Incorrect password'); }
              },
              decoration: InputDecoration(
                hintText: 'Password',
                errorText: err,
                filled: true,
                fillColor: Palette.dataBg,
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
              ),
            ),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            TextButton(
              onPressed: () {
                if (sha256.convert(utf8.encode('bss-gateway-monitor|dev|${ctrl.text}'))
                        .toString() == correctHash) { Navigator.pop(ctx, true); }
                else { setLocal(() => err = 'Incorrect password'); }
              },
              child: const Text('Unlock'),
            ),
          ],
        ),
      ),
    );
    if (ok == true) {
      await setDevMode(true);
    }
  }

  Widget _cmdButton(BuildContext ctx, String label, Color color, VoidCallback onTap) => SizedBox(
    width: double.infinity,
    height: 50,
    child: OutlinedButton(
      onPressed: onTap,
      style: OutlinedButton.styleFrom(
        side: BorderSide(color: color),
        foregroundColor: color,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
      child: Text(label, style: const TextStyle(fontWeight: FontWeight.w700, letterSpacing: 1, fontSize: 14)),
    ),
  );

  Widget _aboutRow(IconData icon, String title, String subtitle, Color iconColor) => Container(
    padding: const EdgeInsets.symmetric(vertical: 10),
    decoration: BoxDecoration(border: Border(bottom: BorderSide(color: Palette.border))),
    child: Row(children: [
      Container(
        width: 34, height: 34,
        decoration: BoxDecoration(color: iconColor.withOpacity(0.15), borderRadius: BorderRadius.circular(8)),
        child: Icon(icon, size: 18, color: iconColor),
      ),
      const SizedBox(width: 10),
      Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(title, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
        Text(subtitle, style: TextStyle(fontSize: 11, color: Palette.textDim, fontFamily: AppFonts.mono)),
      ])),
    ]),
  );

  void _confirmCmd(BuildContext context, String cmd) {
    final isReboot = cmd == 'reboot';
    showDialog(context: context, builder: (_) => AlertDialog(
      backgroundColor: Palette.card,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12), side: BorderSide(color: Palette.border)),
      title: Text(isReboot ? 'REBOOT DEVICE?' : 'FACTORY RESET?',
        style: TextStyle(color: isReboot ? Palette.warn : Palette.danger, fontWeight: FontWeight.w900, letterSpacing: 1)),
      content: Text(
        isReboot ? 'The device will restart. You will need to reconnect after boot.'
                 : 'This ERASES all stored settings (WiFi, MQTT, SD, OTA) and reboots. Cannot be undone.',
        style: TextStyle(color: Palette.textDim, fontSize: 13)),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text('CANCEL', style: TextStyle(color: Palette.textDim))),
        TextButton(
          onPressed: () { Navigator.pop(context); ble.sendCommand(cmd); },
          child: Text(isReboot ? 'REBOOT' : 'RESET',
            style: TextStyle(color: isReboot ? Palette.warn : Palette.danger, fontWeight: FontWeight.w700)),
        ),
      ],
    ));
  }

  void _logout(BuildContext context) async {
    final confirm = await showDialog<bool>(context: context, builder: (_) => AlertDialog(
      backgroundColor: Palette.card,
      title: const Text('Sign Out?'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('CANCEL')),
        TextButton(onPressed: () => Navigator.pop(context, true), child: Text('SIGN OUT', style: TextStyle(color: Palette.danger))),
      ],
    ));
    if (confirm == true) {
      await ble.disconnect();
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove('bss_auth');
      if (context.mounted) {
        Navigator.pushAndRemoveUntil(context,
            MaterialPageRoute(builder: (_) => const LoginScreen()), (r) => false);
      }
    }
  }

  Widget _paramRow(BuildContext context, String label, String key, dynamic value, IconData icon, bool isPassword, {bool isNumeric = false}) {
    final displayValue = (value == null || value.toString().isEmpty)
      ? '(not set)'
      : (isPassword ? '••••••••' : value.toString());

    return Container(
      padding: const EdgeInsets.symmetric(vertical: 10),
      decoration: BoxDecoration(border: Border(bottom: BorderSide(color: Palette.border))),
      child: Row(children: [
        Container(
          width: 34, height: 34,
          decoration: BoxDecoration(color: Palette.accent.withOpacity(0.15), borderRadius: BorderRadius.circular(8)),
          child: Icon(icon, size: 18, color: Palette.accent),
        ),
        const SizedBox(width: 10),
        Expanded(child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
            const SizedBox(height: 2),
            Text(displayValue,
              style: TextStyle(fontSize: 11, color: Palette.textDim, fontFamily: AppFonts.mono),
              overflow: TextOverflow.ellipsis),
          ],
        )),
        IconButton(
          icon: Icon(Icons.edit, size: 18, color: Palette.accent),
          tooltip: 'Edit',
          onPressed: () => _editParam(context, label, key, value, isPassword, isNumeric),
        ),
      ]),
    );
  }

  void _editParam(BuildContext context, String label, String key, dynamic currentValue, bool isPassword, bool isNumeric) {
    final ctrl = TextEditingController(text: isPassword ? '' : (currentValue?.toString() ?? ''));
    showDialog(context: context, builder: (_) => AlertDialog(
      backgroundColor: Palette.card,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12), side: BorderSide(color: Palette.border)),
      title: Text('Edit $label',
        style: TextStyle(color: Palette.accent, fontWeight: FontWeight.w900, fontSize: 14, letterSpacing: 1)),
      content: Column(mainAxisSize: MainAxisSize.min, children: [
        TextField(
          controller: ctrl,
          autofocus: true,
          obscureText: isPassword,
          keyboardType: isNumeric ? TextInputType.number : TextInputType.text,
          style: TextStyle(color: Palette.text),
          decoration: InputDecoration(
            hintText: isPassword ? 'Enter new password' : 'Enter value',
            hintStyle: TextStyle(color: Palette.textDim),
            filled: true,
            fillColor: Palette.dataBg,
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide(color: Palette.border)),
          ),
        ),
        const SizedBox(height: 8),
        Text(
          'After saving, tap "SAVE & REBOOT" to apply changes.',
          style: TextStyle(fontSize: 11, color: Palette.textDim),
          textAlign: TextAlign.center,
        ),
      ]),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text('CANCEL', style: TextStyle(color: Palette.textDim))),
        TextButton(
          onPressed: () async {
            final val = ctrl.text;
            if (val.isEmpty) { Navigator.pop(context); return; }
            Navigator.pop(context);
            await ble.setParam(key, val);
            // Refresh params after short delay
            Future.delayed(const Duration(milliseconds: 500), () => ble.requestParams());
          },
          child: Text('SAVE', style: TextStyle(color: Palette.accent, fontWeight: FontWeight.w700)),
        ),
      ],
    ));
  }

  void _confirmSaveReboot(BuildContext context) {
    showDialog(context: context, builder: (_) => AlertDialog(
      backgroundColor: Palette.card,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12), side: BorderSide(color: Palette.border)),
      title: Text('Apply & Reboot?',
        style: TextStyle(color: Palette.warn, fontWeight: FontWeight.w900, letterSpacing: 1)),
      content: Text(
        'Device will restart to apply parameter changes. You will need to reconnect after boot.',
        style: TextStyle(color: Palette.textDim, fontSize: 13)),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text('CANCEL', style: TextStyle(color: Palette.textDim))),
        TextButton(
          onPressed: () { Navigator.pop(context); ble.saveAndReboot(); },
          child: Text('REBOOT', style: TextStyle(color: Palette.warn, fontWeight: FontWeight.w700)),
        ),
      ],
    ));
  }
}

// ══════════════════════════════════════════════════════════════
//  Device Picker Bottom Sheet
// ══════════════════════════════════════════════════════════════
class DevicePickerSheet extends StatefulWidget {
  final BleService ble;
  const DevicePickerSheet({super.key, required this.ble});

  @override
  State<DevicePickerSheet> createState() => _DevicePickerSheetState();
}

class _DevicePickerSheetState extends State<DevicePickerSheet> {
  final Map<String, ScanResult> _devices = {};  // Keyed by MAC
  StreamSubscription<List<ScanResult>>? _scanSub;
  bool _scanning = false;
  bool _bssOnly = true;  // Filter toggle

  @override
  void initState() {
    super.initState();
    _startScan();
  }

  @override
  void dispose() {
    _scanSub?.cancel();
    widget.ble.stopScanning();
    super.dispose();
  }

  Future<void> _startScan() async {
    setState(() { _devices.clear(); _scanning = true; });

    final ok = await widget.ble.startScanning();
    if (!ok) {
      if (mounted) setState(() => _scanning = false);
      return;
    }

    _scanSub?.cancel();
    _scanSub = FlutterBluePlus.scanResults.listen((results) {
      if (!mounted) return;
      setState(() {
        for (final r in results) {
          _devices[r.device.remoteId.str] = r;
        }
      });
    });

    // Auto-stop after 20s
    Future.delayed(const Duration(seconds: 20), () {
      if (mounted && _scanning) {
        setState(() => _scanning = false);
        widget.ble.stopScanning();
      }
    });
  }

  Future<void> _onDeviceTap(ScanResult r) async {
    _scanSub?.cancel();
    await widget.ble.stopScanning();
    if (!mounted) return;
    Navigator.pop(context);
    await widget.ble.connectToDevice(r.device);
  }

  String _deviceName(ScanResult r) {
    final a = r.device.platformName;
    final b = r.advertisementData.advName;
    if (a.isNotEmpty) return a;
    if (b.isNotEmpty) return b;
    return 'Unknown';
  }

  bool _isBss(String name) => name.startsWith('BSS_') || name.startsWith('BSSX_');

  @override
  Widget build(BuildContext context) {
    final all = _devices.values.toList()
      ..sort((a, b) => b.rssi.compareTo(a.rssi));
    final list = _bssOnly ? all.where((r) => _isBss(_deviceName(r))).toList() : all;

    return DraggableScrollableSheet(
      initialChildSize: 0.7,
      maxChildSize: 0.95,
      minChildSize: 0.4,
      expand: false,
      builder: (context, scrollCtrl) => Column(children: [
        // Drag handle
        Container(
          margin: const EdgeInsets.only(top: 8),
          width: 36, height: 4,
          decoration: BoxDecoration(color: Palette.border, borderRadius: BorderRadius.circular(2)),
        ),
        // Header
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 12, 8),
          child: Row(children: [
            Expanded(child: Text('SELECT DEVICE',
              style: TextStyle(fontSize: 14, fontWeight: FontWeight.w900, letterSpacing: 1.5, color: Palette.accent))),
            IconButton(
              icon: Icon(_scanning ? Icons.stop_circle_outlined : Icons.refresh, color: Palette.accent),
              tooltip: _scanning ? 'Stop scan' : 'Rescan',
              onPressed: () {
                if (_scanning) {
                  widget.ble.stopScanning();
                  setState(() => _scanning = false);
                } else {
                  _startScan();
                }
              },
            ),
          ]),
        ),
        // Filter toggle
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20),
          child: Row(children: [
            Text('Filter:', style: TextStyle(fontSize: 12, color: Palette.textDim)),
            const SizedBox(width: 8),
            ChoiceChip(
              label: Text('BSS only (${all.where((r) => _isBss(_deviceName(r))).length})', style: const TextStyle(fontSize: 11)),
              selected: _bssOnly,
              onSelected: (v) => setState(() => _bssOnly = v),
              selectedColor: Palette.accent,
              backgroundColor: Palette.dataBg,
              labelStyle: TextStyle(color: _bssOnly ? Colors.black : Palette.text),
            ),
            const SizedBox(width: 6),
            ChoiceChip(
              label: Text('All (${all.length})', style: const TextStyle(fontSize: 11)),
              selected: !_bssOnly,
              onSelected: (v) => setState(() => _bssOnly = !v),
              selectedColor: Palette.accent,
              backgroundColor: Palette.dataBg,
              labelStyle: TextStyle(color: !_bssOnly ? Colors.black : Palette.text),
            ),
          ]),
        ),
        // Known devices section — tap to quick-connect, long-press to edit/remove
        ValueListenableBuilder<List<KnownDevice>>(
          valueListenable: KnownDevicesStore.notifier,
          builder: (_, known, __) {
            if (known.isEmpty) return const SizedBox.shrink();
            // Sort by last_seen desc, but ever-seen devices we also have live in scan
            // should appear with a "nearby" indicator.
            final liveMacs = _devices.keys.toSet();
            final sorted = List<KnownDevice>.from(known)
              ..sort((a, b) => b.lastSeen.compareTo(a.lastSeen));
            return Padding(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 4),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('KNOWN DEVICES (${known.length})',
                    style: TextStyle(fontSize: 10, color: Palette.textDim, fontWeight: FontWeight.w700, letterSpacing: 1)),
                  const SizedBox(height: 6),
                  ...sorted.map((d) {
                    final live = liveMacs.contains(d.mac);
                    return _knownDeviceTile(d, live);
                  }),
                ],
              ),
            );
          },
        ),
        // Scan indicator
        if (_scanning)
          Container(
            margin: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
            padding: const EdgeInsets.symmetric(vertical: 8),
            decoration: BoxDecoration(
              color: Palette.warn.withOpacity(0.15),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
              SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2, color: Palette.warn)),
              SizedBox(width: 10),
              Text('Scanning...', style: TextStyle(color: Palette.warn, fontSize: 12, fontWeight: FontWeight.w700)),
            ]),
          ),
        // Device list
        Expanded(
          child: list.isEmpty
            ? Center(child: Padding(
                padding: const EdgeInsets.all(40),
                child: Text(
                  _scanning
                    ? (_bssOnly ? 'Scanning for BSS devices...' : 'Scanning...')
                    : (_bssOnly ? 'No BSS device found. Try "All" filter or rescan.' : 'No devices found'),
                  style: TextStyle(color: Palette.textDim, fontSize: 13),
                  textAlign: TextAlign.center,
                ),
              ))
            : ListView.builder(
                controller: scrollCtrl,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                itemCount: list.length,
                itemBuilder: (_, i) => _deviceTile(list[i]),
              ),
        ),
      ]),
    );
  }

  Widget _knownDeviceTile(KnownDevice d, bool live) {
    final title = d.label.isNotEmpty ? d.label : (d.name.isNotEmpty ? d.name : d.mac);
    final sub = d.label.isNotEmpty ? '${d.name} · ${d.mac}' : d.mac;
    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      decoration: BoxDecoration(
        color: Palette.dataBg,
        border: Border.all(color: live ? Palette.success : Palette.border),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: () => _quickConnect(d),
          onLongPress: () => _showKnownDeviceMenu(d),
          child: Padding(
            padding: const EdgeInsets.all(10),
            child: Row(children: [
              Icon(live ? Icons.bluetooth_connected : Icons.bluetooth,
                size: 20, color: live ? Palette.success : Palette.accent),
              const SizedBox(width: 10),
              Expanded(child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: Palette.text)),
                  Text(sub, style: TextStyle(fontSize: 10, color: Palette.textDim, fontFamily: AppFonts.mono)),
                ],
              )),
              if (live)
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(color: Palette.success, borderRadius: BorderRadius.circular(4)),
                  child: const Text('NEARBY', style: TextStyle(fontSize: 9, fontWeight: FontWeight.w900, color: Colors.black, letterSpacing: 1)),
                )
              else
                Icon(Icons.more_vert, size: 18, color: Palette.textDim),
            ]),
          ),
        ),
      ),
    );
  }

  Future<void> _quickConnect(KnownDevice d) async {
    // If device is currently being advertised, connect directly.
    final hit = _devices[d.mac];
    if (hit != null) {
      await _onDeviceTap(hit);
      return;
    }
    // Otherwise, use flutter_blue_plus's BluetoothDevice from MAC string (fromId).
    _scanSub?.cancel();
    await widget.ble.stopScanning();
    if (!mounted) return;
    Navigator.pop(context);
    final bd = BluetoothDevice.fromId(d.mac);
    await widget.ble.connectToDevice(bd);
  }

  void _showKnownDeviceMenu(KnownDevice d) {
    showModalBottomSheet(
      context: context,
      backgroundColor: Palette.card,
      builder: (_) => SafeArea(child: Column(mainAxisSize: MainAxisSize.min, children: [
        ListTile(
          leading: Icon(Icons.edit, color: Palette.accent),
          title: const Text('Edit label'),
          onTap: () { Navigator.pop(context); _showLabelDialog(d); },
        ),
        ListTile(
          leading: Icon(Icons.delete_outline, color: Palette.danger),
          title: const Text('Forget device'),
          onTap: () async {
            Navigator.pop(context);
            await KnownDevicesStore.forget(d.mac);
          },
        ),
      ])),
    );
  }

  Future<void> _showLabelDialog(KnownDevice d) async {
    final ctrl = TextEditingController(text: d.label);
    final newLabel = await showDialog<String>(
      context: context,
      builder: (_) => AlertDialog(
        backgroundColor: Palette.card,
        title: const Text('Edit label'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(hintText: 'e.g. Warehouse A'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(context, ctrl.text.trim()), child: const Text('Save')),
        ],
      ),
    );
    if (newLabel != null) {
      await KnownDevicesStore.setLabel(d.mac, newLabel);
    }
  }

  Widget _deviceTile(ScanResult r) {
    final name = _deviceName(r);
    final isBss = _isBss(name);
    final rssi = r.rssi;
    final rssiIcon = rssi > -60 ? Icons.signal_cellular_alt
                   : rssi > -80 ? Icons.signal_cellular_alt_2_bar
                   : Icons.signal_cellular_alt_1_bar;
    final rssiColor = rssi > -60 ? Palette.success : rssi > -80 ? Palette.warn : Palette.danger;

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: Palette.dataBg,
        border: Border.all(color: isBss ? Palette.accent : Palette.border, width: isBss ? 2 : 1),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: () => _onDeviceTap(r),
          borderRadius: BorderRadius.circular(10),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Row(children: [
              Container(
                width: 40, height: 40,
                decoration: BoxDecoration(
                  color: isBss ? Palette.accent.withOpacity(0.2) : Palette.card,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Icon(
                  isBss ? Icons.settings_input_antenna : Icons.bluetooth,
                  color: isBss ? Palette.accent : Palette.textDim,
                  size: 20,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(name,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                      color: isBss ? Palette.accent : Palette.text,
                    )),
                  const SizedBox(height: 2),
                  Text(r.device.remoteId.str,
                    style: TextStyle(fontSize: 11, color: Palette.textDim, fontFamily: AppFonts.mono)),
                ],
              )),
              const SizedBox(width: 8),
              Column(children: [
                Icon(rssiIcon, color: rssiColor, size: 16),
                Text('$rssi', style: TextStyle(fontSize: 10, color: rssiColor, fontFamily: AppFonts.mono)),
              ]),
            ]),
          ),
        ),
      ),
    );
  }
}

// ══════════════════════════════════════════════════════════════
//  BLE Mesh — Method 2  (doc/BLE_App_Integration.md §0, §8)
// ══════════════════════════════════════════════════════════════

/// Scans for gateways running as ESP-BLE-MESH nodes and keeps a [MeshStore]
/// of what it hears.
///
/// A separate service from [BleService] rather than a mode inside it, because
/// the two BLE methods share no state at all: Method 2 has no GATT connection,
/// no characteristics, no station id — only advertisements. The one thing they
/// do share is the radio, so [start] stops any scan already running.
class MeshService extends ChangeNotifier {
  final MeshStore store = MeshStore();

  bool scanning = false;
  String? error;

  /// Re-read on a timer so staleness ages on screen without waiting for a new
  /// advertisement to trigger a rebuild.
  DateTime now = DateTime.now();

  StreamSubscription<List<ScanResult>>? _scanSub;
  Timer? _tick;
  bool _disposed = false;

  /// Guards every notify. A scan callback or the 1 Hz tick can land after the
  /// screen is popped, and ChangeNotifier throws when used post-dispose.
  void _notify() {
    if (!_disposed) notifyListeners();
  }

  Future<bool> _permissions() async {
    if (await Permission.bluetoothScan.request().isGranted &&
        await Permission.bluetoothConnect.request().isGranted) {
      await Permission.locationWhenInUse.request();
      return true;
    }
    return false;
  }

  Future<void> start() async {
    error = null;

    if (!await _permissions()) {
      error = 'Bluetooth permission denied — grant Nearby devices in Settings';
      _notify();
      return;
    }
    if (await FlutterBluePlus.isSupported == false) {
      error = 'Bluetooth not supported on this device';
      _notify();
      return;
    }
    if (await FlutterBluePlus.adapterState.first != BluetoothAdapterState.on) {
      error = 'Bluetooth is OFF — turn it on and try again';
      _notify();
      return;
    }

    // The device picker may have left a scan running; one radio, one scan.
    try {
      await FlutterBluePlus.stopScan();
    } catch (_) {}

    await _scanSub?.cancel();
    _scanSub = FlutterBluePlus.scanResults.listen(_onResults);

    try {
      // No service filter. Mesh beacons do carry 0x1827/0x1828, but which AD
      // field holds them varies by stack, and an OS-level filter that misses
      // one reads exactly like an empty deployment. Filtering happens in
      // MeshBeacon.fromServiceData instead, where a miss is debuggable.
      //
      // continuousUpdates keeps rssi and lastSeen flowing; without it Android
      // reports each node once per scan, so every node would age into "stale"
      // while sitting on the bench working perfectly.
      await FlutterBluePlus.startScan(
        continuousUpdates: true,
        continuousDivisor: 2,
        androidScanMode: AndroidScanMode.lowLatency,
      );
      scanning = true;
    } catch (e) {
      error = 'Scan failed: $e';
      scanning = false;
    }

    _tick ??= Timer.periodic(const Duration(seconds: 1), (_) {
      now = DateTime.now();
      _notify();
    });
    _notify();
  }

  Future<void> stop() async {
    try {
      await FlutterBluePlus.stopScan();
    } catch (_) {}
    await _scanSub?.cancel();
    _scanSub = null;
    _tick?.cancel();
    _tick = null;
    scanning = false;
    _notify();
  }

  void _onResults(List<ScanResult> results) {
    final at = DateTime.now();
    var changed = false;

    for (final r in results) {
      final raw = r.advertisementData.serviceData;
      if (raw.isEmpty) continue;

      final data = <String, List<int>>{
        for (final e in raw.entries) e.key.toString(): e.value,
      };
      final beacon = MeshBeacon.fromServiceData(data);
      if (beacon == null) continue;

      store.observe(
        id: r.device.remoteId.str,
        beacon: beacon,
        rssi: r.rssi,
        at: at,
      );
      changed = true;
    }

    if (changed) {
      now = at;
      _notify();
    }
  }

  /// Feed a decrypted vendor-model status in.
  ///
  /// Nothing calls this yet — see [_meshStatusNote] for why. It is the single
  /// seam a transport plugs into, so adding one touches neither the store, the
  /// sorting, nor any widget.
  void ingestStatus(String nodeId, MeshStatus status) {
    store.applyStatus(nodeId, status);
    _notify();
  }

  @override
  void dispose() {
    _disposed = true;
    _tick?.cancel();
    _scanSub?.cancel();
    try {
      FlutterBluePlus.stopScan();
    } catch (_) {}
    super.dispose();
  }
}

/// Method-2 monitor: which stations are on the air as mesh nodes, and which of
/// them have been provisioned.
class MeshScreen extends StatefulWidget {
  const MeshScreen({super.key});

  @override
  State<MeshScreen> createState() => _MeshScreenState();
}

class _MeshScreenState extends State<MeshScreen> {
  final _mesh = MeshService();

  @override
  void initState() {
    super.initState();
    _mesh.addListener(_refresh);
    WidgetsBinding.instance.addPostFrameCallback((_) => _mesh.start());
  }

  @override
  void dispose() {
    _mesh.removeListener(_refresh);
    _mesh.dispose();
    super.dispose();
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final nodes = _mesh.store.sorted();

    return Scaffold(
      backgroundColor: Palette.bg,
      appBar: AppBar(
        backgroundColor: Palette.card,
        elevation: 0,
        iconTheme: IconThemeData(color: Palette.accent),
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('BLE MESH',
                style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w900,
                    color: Palette.accent,
                    letterSpacing: 1)),
            Text(_mesh.scanning ? 'Scanning…' : 'Scan stopped',
                style: TextStyle(fontSize: 11, color: Palette.textDim)),
          ],
        ),
        actions: [
          IconButton(
            tooltip: _mesh.scanning ? 'Stop scan' : 'Start scan',
            icon: Icon(
                _mesh.scanning
                    ? Icons.stop_circle_outlined
                    : Icons.play_circle_outline,
                color: _mesh.scanning ? Palette.danger : Palette.success),
            onPressed: () => _mesh.scanning ? _mesh.stop() : _mesh.start(),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(12),
        children: [
          if (_mesh.error != null) _meshError(_mesh.error!),
          _meshSummary(_mesh.store),
          if (nodes.isEmpty) _meshEmptyHelp(_mesh.scanning),
          for (final n in nodes) _meshNodeCard(n, _mesh.now),
          // Keyed on statusCount, NOT faultedCount: a depot where every node
          // reported in healthy also has zero faults, and telling that
          // operator their reports are unreadable would be a plain lie.
          if (nodes.isNotEmpty && _mesh.store.statusCount == 0)
            _meshStatusNote(),
        ],
      ),
    );
  }
}

Widget _meshError(String msg) => Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Palette.danger.withValues(alpha: 0.12),
        border: Border.all(color: Palette.danger),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(children: [
        Icon(Icons.error_outline, color: Palette.danger, size: 20),
        const SizedBox(width: 10),
        Expanded(
          child: Text(msg,
              style: TextStyle(
                  fontSize: 12,
                  color: Palette.danger,
                  fontWeight: FontWeight.w700)),
        ),
      ]),
    );

Widget _meshSummary(MeshStore store) {
  Widget stat(String label, String value, Color c) => Expanded(
        child: Column(children: [
          Text(value,
              style: TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w900,
                  color: c,
                  fontFamily: AppFonts.mono)),
          const SizedBox(height: 2),
          Text(label,
              textAlign: TextAlign.center,
              style: TextStyle(
                  fontSize: 9,
                  color: Palette.textDim,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 0.5)),
        ]),
      );

  return _Card(
    title: const Text('MESH NETWORK'),
    child: Row(children: [
      stat('NODES', '${store.length}', Palette.accent),
      stat('PROVISIONED', '${store.provisionedCount}',
          store.provisionedCount > 0 ? Palette.success : Palette.textDim),
      stat('UNPROVISIONED', '${store.unprovisionedCount}',
          store.unprovisionedCount > 0 ? Palette.warn : Palette.textDim),
      stat('FAULTS', '${store.faultedCount}',
          store.faultedCount > 0 ? Palette.danger : Palette.success),
    ]),
  );
}

Widget _meshEmptyHelp(bool scanning) => _Card(
      title: const Text('NO MESH NODES IN RANGE'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            scanning
                ? 'Listening for Mesh Provisioning (0x1827) and Mesh Proxy '
                    '(0x1828) advertisements. Nothing yet.'
                : 'Scan is stopped. Tap play in the top bar to listen.',
            style: TextStyle(fontSize: 12, color: Palette.text, height: 1.5),
          ),
          const SizedBox(height: 12),
          Text('A station appears here only when its firmware was built with',
              style:
                  TextStyle(fontSize: 11, color: Palette.textDim, height: 1.5)),
          const SizedBox(height: 6),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: Palette.dataBg,
              borderRadius: BorderRadius.circular(6),
            ),
            child: Text('CURRENT_BLE_METHOD   BLE_METHOD_MESH',
                style: TextStyle(
                    fontSize: 11,
                    color: Palette.accent,
                    fontFamily: AppFonts.mono)),
          ),
          const SizedBox(height: 8),
          Text(
            'in src/Feature_Config.h, and flashed from the PlatformIO / ESP-IDF '
            'build. The default Arduino build is Method 1, which connects from '
            'the Dashboard instead.',
            style: TextStyle(fontSize: 11, color: Palette.textDim, height: 1.5),
          ),
        ],
      ),
    );

/// Shown once nodes are visible but none is reporting.
///
/// Seeing a node and reading its fault report are two different problems: the
/// beacons are public, the reports are encrypted. Without this card an empty
/// fault column looks like a clean bill of health for the whole depot, which
/// is the most expensive way this screen could be misread.
Widget _meshStatusNote() => _Card(
      title: const Text('FAULT REPORTS'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            Icon(Icons.lock_outline, size: 16, color: Palette.warn),
            const SizedBox(width: 8),
            Expanded(
              child: Text('Nodes visible — reports not readable',
                  style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w800,
                      color: Palette.warn)),
            ),
          ]),
          const SizedBox(height: 8),
          Text(
            "Each node publishes a fault report every 2 s, but mesh traffic is "
            "encrypted with the network's NetKey and AppKey. Provision the "
            "stations with nRF Mesh first. Reading the reports in this app also "
            "needs those keys and a mesh crypto client — not built yet.",
            style: TextStyle(fontSize: 11, color: Palette.textDim, height: 1.5),
          ),
        ],
      ),
    );

Widget _meshNodeCard(MeshNode n, DateTime now) {
  final st = n.status;
  final beaconStale = n.beaconStaleAt(now);
  final statusStale = n.statusStaleAt(now);

  // No status is deliberately NOT green. An undecodable node is unknown, and
  // colouring unknown as healthy is the same lie _meshStatusNote() guards.
  final Color accent = st == null
      ? (n.isProvisioned ? Palette.textDim : Palette.warn)
      : _sevColor(st.severity);

  // Parenthesised deliberately: an unbracketed cascade would bind to the whole
  // conditional and try to sort the const [] in the null branch, which throws.
  final List<FaultCode> faults =
      st == null ? const <FaultCode>[] : (st.stationFaults..sort(compareFaults));

  return Opacity(
    opacity: beaconStale ? 0.55 : 1,
    child: _Card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            Container(
              width: 10,
              height: 10,
              decoration: BoxDecoration(color: accent, shape: BoxShape.circle),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(n.label,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w900,
                      letterSpacing: 0.5)),
            ),
            _meshStateChip(n),
          ]),
          const SizedBox(height: 8),
          Row(children: [
            Icon(Icons.wifi_tethering, size: 13, color: Palette.textDim),
            const SizedBox(width: 4),
            Text('${n.rssi} dBm',
                style: TextStyle(
                    fontSize: 11,
                    color: Palette.textDim,
                    fontFamily: AppFonts.mono)),
            const SizedBox(width: 12),
            Icon(Icons.schedule,
                size: 13, color: beaconStale ? Palette.warn : Palette.textDim),
            const SizedBox(width: 4),
            Text('${now.difference(n.seenAt).inSeconds}s ago',
                style: TextStyle(
                    fontSize: 11,
                    color: beaconStale ? Palette.warn : Palette.textDim,
                    fontFamily: AppFonts.mono)),
          ]),
          if (n.deviceUuid != null && n.deviceUuid!.isBssStation) ...[
            const SizedBox(height: 4),
            Text(n.deviceUuid!.mac,
                style: TextStyle(
                    fontSize: 10,
                    color: Palette.textDim,
                    fontFamily: AppFonts.mono)),
          ],
          if (st != null) ...[
            const SizedBox(height: 10),
            if (!st.isOk) _mainErrorBanner(st.main),
            if (st.isOk)
              Row(children: [
                Icon(Icons.check_circle, size: 15, color: Palette.success),
                const SizedBox(width: 6),
                Text('No faults reported',
                    style: TextStyle(
                        fontSize: 12,
                        color: Palette.success,
                        fontWeight: FontWeight.w700)),
              ]),
            if (faults.isNotEmpty) ...[
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [for (final f in faults) _faultChip(f)],
              ),
            ],
            if (statusStale) ...[
              const SizedBox(height: 8),
              Text(
                  'Report is stale — no publish for '
                  '${now.difference(st.at).inSeconds}s',
                  style: TextStyle(
                      fontSize: 10,
                      color: Palette.warn,
                      fontWeight: FontWeight.w700)),
            ],
          ],
        ],
      ),
    ),
  );
}

Widget _meshStateChip(MeshNode n) {
  final (String label, Color c) = switch (n.kind) {
    MeshBeaconKind.unprovisioned => ('UNPROVISIONED', Palette.warn),
    MeshBeaconKind.proxyNetworkId ||
    MeshBeaconKind.proxyNodeIdentity =>
      ('PROVISIONED', Palette.success),
    MeshBeaconKind.unknown => ('MESH NODE', Palette.textDim),
  };

  return Container(
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
    decoration: BoxDecoration(
      color: c.withValues(alpha: 0.15),
      border: Border.all(color: c),
      borderRadius: BorderRadius.circular(20),
    ),
    child: Text(label,
        style: TextStyle(
            fontSize: 9,
            color: c,
            fontWeight: FontWeight.w800,
            letterSpacing: 0.5)),
  );
}

// ══════════════════════════════════════════════════════════════
//  Fault-fix buttons — spec §3.5
// ══════════════════════════════════════════════════════════════

/// Remedy buttons for one fault, or nothing at all when the firmware offers
/// none.
///
/// Deliberately silent in the no-remedy case: RS485_DEAD, POD_OFFLINE and
/// CELL_OV need a person at the cabinet, and a greyed-out "Fix" would imply
/// the app could do something about them from here.
Widget _fixButtons(BuildContext context, BleService ble, FaultCode f) {
  // podPageCount, not totalPods: a LOCK_STUCK can arrive over the Diagnostics
  // stream while the summary stream is dead, and that is precisely when the
  // operator needs the UNLOCK button on the fault row. See _unlockCard.
  final actions = fixesFor(f, totalPods: ble.podPageCount);
  if (actions.isEmpty) return const SizedBox.shrink();

  final now = DateTime.now();
  return Padding(
    padding: const EdgeInsets.only(top: 8),
    child: Wrap(
      spacing: 8,
      runSpacing: 6,
      children: [for (final a in actions) _fixButton(context, ble, a, now)],
    ),
  );
}

Color _fixColor(FixKind k) {
  switch (k) {
    case FixKind.reboot:
      return Palette.danger;
    case FixKind.podUnlock:
      return Palette.warn;
    case FixKind.stationFix:
    case FixKind.ack:
      return Palette.accent;
  }
}

Widget _fixButton(
    BuildContext context, BleService ble, FixAction a, DateTime now) {
  final left = ble.fixCooldowns.remaining(a.key, now);
  final cooling = left > 0;
  final c = _fixColor(a.kind);

  return SizedBox(
    height: 30,
    child: OutlinedButton(
      // Disabled rather than hidden while cooling: a button that vanishes for
      // five seconds moves everything under it and the operator loses their
      // place in the list.
      onPressed: cooling ? null : () => _runFix(context, ble, a),
      style: OutlinedButton.styleFrom(
        side: BorderSide(color: cooling ? Palette.border : c),
        padding: const EdgeInsets.symmetric(horizontal: 12),
        visualDensity: VisualDensity.compact,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
      ),
      child: Text(
        cooling ? '${a.label}  ${left}s' : a.label,
        style: TextStyle(
          fontSize: 10,
          fontWeight: FontWeight.w900,
          letterSpacing: 0.5,
          color: cooling ? Palette.textDim : c,
        ),
      ),
    ),
  );
}

Future<void> _runFix(BuildContext context, BleService ble, FixAction a,
    {bool faultDriven = true}) async {
  if (a.needsConfirm) {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: Palette.card,
        title: Text(a.label,
            style: TextStyle(
                color: _fixColor(a.kind),
                fontWeight: FontWeight.w900,
                fontSize: 16,
                letterSpacing: 1)),
        content: Text(a.description,
            style: TextStyle(color: Palette.text, fontSize: 13, height: 1.5)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text('CANCEL', style: TextStyle(color: Palette.textDim)),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(a.label,
                style: TextStyle(
                    color: _fixColor(a.kind), fontWeight: FontWeight.w900)),
          ),
        ],
      ),
    );
    if (ok != true) return;
  }

  await ble.sendFix(a);
  if (!context.mounted) return;

  ScaffoldMessenger.of(context).showSnackBar(SnackBar(
    backgroundColor: Palette.card,
    duration: const Duration(seconds: 4),
    content: Text(
      // No success claim either way: the write only reaches the gateway's
      // command handler. What to watch differs, though. The LOCK card on the
      // pod page is offered precisely WHEN THERE IS NO FAULT - the commonest
      // reason to unlock is a customer who cannot get their battery out - so
      // naming a fault there sends the operator hunting for one that was
      // never raised.
      faultDriven
          ? '${a.label} sent — watch the fault clear'
          : '${a.label} sent — watch the bay',
      style: TextStyle(color: Palette.text, fontSize: 12),
    ),
  ));
}
