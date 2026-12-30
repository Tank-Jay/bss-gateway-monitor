// ══════════════════════════════════════════════════════════════
//  server.dart - One Station Server: open pods over MQTT
//
//  The third section. Instead of a BLE link to a station in range, the
//  phone connects to the MQTT broker the stations already talk to and
//  publishes the same unlock_pod command the backend sends:
//
//    topic   electica/station/<stationId>/command
//    payload {"cmd":"unlock_pod","cmd_id":"app-...","step":"insert",
//             "pod":N,"station_id":"<stationId>","timeout_sec":120}
//
//  Send only. Nothing is subscribed, so the screen reports "sent to the
//  broker", never "door opened" - the station's ACK goes to .../status,
//  which this section does not read.
//
//  Firmware rules this file follows (src/Mqtt_Handler/Mqtt_handler.cpp,
//  parseCommandJSON):
//   - cmd_id must differ on every send. The station drops a cmd_id equal to
//     the last one it accepted, and remembers that across reboots.
//   - step "insert" is the same command word the BLE unlock builds
//     (CMD_INSERT + pod), so the master sees one protocol either way.
//   - The MQTT path does not refuse a second unlock while the first is still
//     pending - it overwrites it and the first pod never opens. Hence the
//     cooldown between sends here.
//   - The client id must NOT be ESP32_<stationId>. The broker would treat
//     the phone as the station and kick the real one off.
// ══════════════════════════════════════════════════════════════

import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:mqtt_client/mqtt_client.dart';
import 'package:mqtt_client/mqtt_server_client.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'theme.dart';

/// Pods offered on this screen. Matches the firmware's 12-pod ceiling
/// (kBleMaxPods in main.dart, BLE_MAX_PODS in BLE_handler.h).
const int kServerPods = 12;

/// Swap window sent with every unlock, in seconds. Same value the server
/// reference uses; the station relocks the pod when it runs out.
const int kServerUnlockTimeoutSec = 120;

/// Minimum gap between two unlocks. See the header: a second unlock that
/// lands before the first reaches the master replaces it.
const Duration kServerSendCooldown = Duration(seconds: 3);

enum ServerLinkState { disconnected, connecting, connected }

class ServerSentCommand {
  final DateTime at;
  final int pod;
  final String cmdId;
  final bool ok;
  final String note;
  ServerSentCommand(this.at, this.pod, this.cmdId, this.ok, this.note);
}

class ServerService extends ChangeNotifier {
  // Defaults are the broker address the firmware ships with
  // (Mqtt_handler.h). Credentials are NOT baked in: they are typed on the
  // phone and kept in its preferences.
  String host = 'bss.electica.in';
  int port = 1883;
  String user = '';
  String pass = '';
  String stationId = '';

  ServerLinkState state = ServerLinkState.disconnected;
  String? error;
  final List<ServerSentCommand> sent = [];
  DateTime? _lastSend;

  MqttServerClient? _client;
  bool _closing = false;

  static const _kHost = 'srv_host';
  static const _kPort = 'srv_port';
  static const _kUser = 'srv_user';
  static const _kPass = 'srv_pass';
  static const _kStation = 'srv_station';

  bool get connected => state == ServerLinkState.connected;
  String get commandTopic => 'electica/station/$stationId/command';

  /// Seconds left before the next unlock is allowed, 0 when ready.
  int get cooldownLeft {
    if (_lastSend == null) return 0;
    final left = kServerSendCooldown - DateTime.now().difference(_lastSend!);
    return left.isNegative ? 0 : (left.inMilliseconds / 1000).ceil();
  }

  Future<void> load() async {
    final p = await SharedPreferences.getInstance();
    host = p.getString(_kHost) ?? host;
    port = p.getInt(_kPort) ?? port;
    user = p.getString(_kUser) ?? '';
    pass = p.getString(_kPass) ?? '';
    stationId = p.getString(_kStation) ?? '';
    notifyListeners();
  }

  Future<void> save({
    required String host,
    required int port,
    required String user,
    required String pass,
    required String stationId,
  }) async {
    this.host = host;
    this.port = port;
    this.user = user;
    this.pass = pass;
    this.stationId = stationId;
    final p = await SharedPreferences.getInstance();
    await p.setString(_kHost, host);
    await p.setInt(_kPort, port);
    await p.setString(_kUser, user);
    await p.setString(_kPass, pass);
    await p.setString(_kStation, stationId);
  }

  Future<void> connect() async {
    if (state != ServerLinkState.disconnected) return;
    error = null;
    if (host.isEmpty) {
      error = 'Enter the broker address.';
      notifyListeners();
      return;
    }
    if (stationId.isEmpty) {
      error = 'Enter the station ID - it is part of the command topic.';
      notifyListeners();
      return;
    }

    state = ServerLinkState.connecting;
    notifyListeners();

    final rnd = Random().nextInt(0xFFFFFF).toRadixString(16).padLeft(6, '0');
    final c = MqttServerClient.withPort(host, 'APP_${stationId}_$rnd', port)
      ..logging(on: false)
      ..keepAlivePeriod = 20
      ..connectTimeoutPeriod = 8000
      ..autoReconnect = true
      ..onDisconnected = _onDisconnected
      ..onConnected = _onConnected
      ..onAutoReconnect = _onAutoReconnect
      ..onAutoReconnected = _onConnected;
    c.connectionMessage = MqttConnectMessage()
        .withClientIdentifier(c.clientIdentifier)
        .startClean();
    _client = c;
    _closing = false;

    try {
      await c.connect(user.isEmpty ? null : user, pass.isEmpty ? null : pass);
    } catch (e) {
      _fail('Could not connect: ${_short(e)}');
      return;
    }
    final st = c.connectionStatus;
    if (st?.state != MqttConnectionState.connected) {
      _fail('Broker refused the connection (${st?.returnCode?.name ?? 'no reply'}).'
          ' Check user name and password.');
      return;
    }
    state = ServerLinkState.connected;
    notifyListeners();
  }

  void disconnect() {
    _closing = true;
    _client?.autoReconnect = false;
    _client?.disconnect();
    _client = null;
    state = ServerLinkState.disconnected;
    notifyListeners();
  }

  /// Publishes unlock_pod for [pod]. Returns null on success, or the reason
  /// it was not sent.
  String? unlockPod(int pod) {
    final c = _client;
    if (c == null || !connected) return 'Not connected to the broker.';
    if (pod < 1 || pod > kServerPods) return 'Pod $pod is out of range.';
    if (cooldownLeft > 0) return 'Wait ${cooldownLeft}s before the next pod.';

    final now = DateTime.now();
    final cmdId = 'app-${now.millisecondsSinceEpoch}-$pod';
    final payload = jsonEncode({
      'cmd': 'unlock_pod',
      'cmd_id': cmdId,
      'step': 'insert',
      'pod': pod,
      'station_id': stationId,
      'timeout_sec': kServerUnlockTimeoutSec,
    });

    try {
      final b = MqttClientPayloadBuilder()..addUTF8String(payload);
      c.publishMessage(commandTopic, MqttQos.atLeastOnce, b.payload!);
    } catch (e) {
      final why = 'Send failed: ${_short(e)}';
      _log(now, pod, cmdId, false, why);
      return why;
    }
    _lastSend = now;
    _log(now, pod, cmdId, true, 'Sent to $commandTopic');
    return null;
  }

  void _log(DateTime at, int pod, String id, bool ok, String note) {
    sent.insert(0, ServerSentCommand(at, pod, id, ok, note));
    if (sent.length > 30) sent.removeLast();
    notifyListeners();
  }

  void _onConnected() {
    if (_closing) return;
    state = ServerLinkState.connected;
    error = null;
    notifyListeners();
  }

  void _onAutoReconnect() {
    if (_closing) return;
    state = ServerLinkState.connecting;
    error = 'Link dropped - reconnecting...';
    notifyListeners();
  }

  void _onDisconnected() {
    if (_closing) return;
    // With autoReconnect on, a drop is followed by _onAutoReconnect. Only a
    // client that gave up lands here for good.
    if (_client?.autoReconnect == true &&
        state == ServerLinkState.connected) {
      return;
    }
    state = ServerLinkState.disconnected;
    notifyListeners();
  }

  void _fail(String msg) {
    _closing = true;
    _client?.autoReconnect = false;
    try {
      _client?.disconnect();
    } catch (_) {}
    _client = null;
    state = ServerLinkState.disconnected;
    error = msg;
    notifyListeners();
  }

  static String _short(Object e) {
    final s = e.toString();
    return s.length > 140 ? '${s.substring(0, 140)}...' : s;
  }

  @override
  void dispose() {
    _closing = true;
    _client?.autoReconnect = false;
    _client?.disconnect();
    super.dispose();
  }
}

// ══════════════════════════════════════════════════════════════
//  Screen
// ══════════════════════════════════════════════════════════════

class ServerScreen extends StatefulWidget {
  const ServerScreen({super.key});

  @override
  State<ServerScreen> createState() => _ServerScreenState();
}

class _ServerScreenState extends State<ServerScreen> {
  final _srv = ServerService();
  final _host = TextEditingController();
  final _port = TextEditingController();
  final _user = TextEditingController();
  final _pass = TextEditingController();
  final _station = TextEditingController();
  bool _showPass = false;
  Timer? _tick;
  int _shownWait = 0;

  @override
  void initState() {
    super.initState();
    _srv.addListener(_refresh);
    _srv.load().then((_) {
      _host.text = _srv.host;
      _port.text = '${_srv.port}';
      _user.text = _srv.user;
      _pass.text = _srv.pass;
      _station.text = _srv.stationId;
    });
    // Redraws the cooldown countdown on the pod buttons. Redraw on every
    // CHANGE, including the last step to 0 - redrawing only while time was
    // left skipped the frame that re-enables the buttons, so they stayed
    // grey on "1s" after the cooldown had already ended.
    _tick = Timer.periodic(const Duration(milliseconds: 250), (_) {
      final w = _srv.cooldownLeft;
      if (mounted && w != _shownWait) setState(() => _shownWait = w);
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    _srv.removeListener(_refresh);
    _srv.dispose();
    for (final c in [_host, _port, _user, _pass, _station]) {
      c.dispose();
    }
    super.dispose();
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  Future<void> _connect() async {
    final port = int.tryParse(_port.text.trim());
    if (port == null || port < 1 || port > 65535) {
      _snack('Port must be a number from 1 to 65535.');
      return;
    }
    FocusScope.of(context).unfocus();
    await _srv.save(
      host: _host.text.trim(),
      port: port,
      user: _user.text.trim(),
      pass: _pass.text,
      stationId: _station.text.trim(),
    );
    await _srv.connect();
  }

  Future<void> _openPod(int pod) async {
    final t = Tone.of(context);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Open pod $pod?'),
        content: Text(
          'This sends unlock_pod to station ${_srv.stationId} through the '
          'server. The door releases at the station, wherever you are.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('CANCEL'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text('OPEN POD $pod', style: TextStyle(color: t.red)),
          ),
        ],
      ),
    );
    if (ok != true) return;
    final why = _srv.unlockPod(pod);
    _snack(why ?? 'Pod $pod open command sent.');
  }

  void _snack(String msg) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(msg)));
  }

  @override
  Widget build(BuildContext context) {
    final t = Tone.of(context);
    return Scaffold(
      backgroundColor: t.bg,
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('One Station Server',
                style: TextStyle(
                  fontFamily: AppFonts.ui,
                  fontSize: AppSize.flg,
                  fontWeight: FontWeight.w800,
                  color: t.gold,
                )),
            Text(_stateLabel(), style: AppText.caps(t)),
          ],
        ),
      ),
      body: Container(
        decoration: BoxDecoration(gradient: t.backdrop),
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
          children: [
            _brokerCard(t),
            const SizedBox(height: 14),
            _podsCard(t),
            if (_srv.sent.isNotEmpty) ...[
              const SizedBox(height: 14),
              _sentCard(t),
            ],
          ],
        ),
      ),
    );
  }

  String _stateLabel() {
    switch (_srv.state) {
      case ServerLinkState.connected:
        return 'CONNECTED - ${_srv.host}:${_srv.port}';
      case ServerLinkState.connecting:
        return 'CONNECTING...';
      case ServerLinkState.disconnected:
        return 'NOT CONNECTED';
    }
  }

  Widget _brokerCard(AppTokens t) {
    final editable = _srv.state == ServerLinkState.disconnected;
    final Color dot = switch (_srv.state) {
      ServerLinkState.connected => t.green,
      ServerLinkState.connecting => t.amber,
      ServerLinkState.disconnected => t.textSoft,
    };

    return Container(
      padding: const EdgeInsets.all(17),
      decoration: appCard(t),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            Text('MQTT BROKER', style: AppText.sectionLabel(t)),
            const Spacer(),
            Container(
              width: 9,
              height: 9,
              decoration: BoxDecoration(color: dot, shape: BoxShape.circle),
            ),
          ]),
          const SizedBox(height: 12),
          Row(children: [
            Expanded(
              flex: 3,
              child: _field(t, 'Broker', _host, editable,
                  keyboard: TextInputType.url),
            ),
            const SizedBox(width: 10),
            Expanded(
              flex: 1,
              child: _field(t, 'Port', _port, editable,
                  keyboard: TextInputType.number),
            ),
          ]),
          const SizedBox(height: 10),
          _field(t, 'Station ID', _station, editable,
              hint: 'e.g. IDR001'),
          const SizedBox(height: 10),
          Row(children: [
            Expanded(child: _field(t, 'User', _user, editable)),
            const SizedBox(width: 10),
            Expanded(
              child: _field(t, 'Password', _pass, editable,
                  obscure: !_showPass,
                  suffix: IconButton(
                    icon: Icon(
                        _showPass ? Icons.visibility_off : Icons.visibility,
                        size: 18,
                        color: t.textSoft),
                    onPressed: () => setState(() => _showPass = !_showPass),
                  )),
            ),
          ]),
          if (_srv.error != null) ...[
            const SizedBox(height: 12),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(11),
              decoration: appTint(t.red, radius: AppRadius.rSm),
              child: Text(_srv.error!,
                  style: TextStyle(
                      fontFamily: AppFonts.ui,
                      fontSize: AppSize.fxs,
                      color: t.red)),
            ),
          ],
          const SizedBox(height: 14),
          SizedBox(
            width: double.infinity,
            height: 46,
            child: switch (_srv.state) {
              ServerLinkState.disconnected => ElevatedButton.icon(
                  onPressed: _connect,
                  icon: const Icon(Icons.cloud_outlined, size: 18),
                  label: const Text('CONNECT'),
                ),
              ServerLinkState.connecting => OutlinedButton.icon(
                  onPressed: _srv.disconnect,
                  icon: const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2)),
                  label: const Text('CANCEL'),
                ),
              ServerLinkState.connected => OutlinedButton.icon(
                  onPressed: _srv.disconnect,
                  icon: const Icon(Icons.cloud_off_outlined, size: 18),
                  label: const Text('DISCONNECT'),
                ),
            },
          ),
        ],
      ),
    );
  }

  Widget _podsCard(AppTokens t) {
    final live = _srv.connected;
    final wait = _srv.cooldownLeft;
    _shownWait = wait;

    return Container(
      padding: const EdgeInsets.all(17),
      decoration: appCard(t, borderColor: live ? t.goldBorder : null),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('OPEN POD', style: AppText.sectionLabel(t)),
          const SizedBox(height: 4),
          Text(
            live
                ? 'Sends unlock_pod to ${_srv.commandTopic}'
                : 'Connect to the broker to enable the pods.',
            style: TextStyle(
                fontFamily: AppFonts.ui,
                fontSize: AppSize.fxs,
                color: t.textMid),
          ),
          const SizedBox(height: 14),
          GridView.count(
            crossAxisCount: 4,
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            mainAxisSpacing: 10,
            crossAxisSpacing: 10,
            childAspectRatio: 1.1,
            children: [
              for (var pod = 1; pod <= kServerPods; pod++)
                _podButton(t, pod, enabled: live && wait == 0, wait: wait),
            ],
          ),
        ],
      ),
    );
  }

  Widget _podButton(AppTokens t, int pod,
      {required bool enabled, required int wait}) {
    final fg = enabled ? t.gold : t.textFaint;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: enabled ? () => _openPod(pod) : null,
        borderRadius: AppRadius.rSm,
        child: Container(
          decoration: BoxDecoration(
            color: enabled ? t.goldLight : t.card2,
            borderRadius: AppRadius.rSm,
            border: Border.all(color: enabled ? t.goldBorder : t.border),
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(Icons.lock_open_outlined, size: 22, color: fg),
              const SizedBox(height: 6),
              Text('POD $pod',
                  style: TextStyle(
                      fontFamily: AppFonts.ui,
                      fontSize: AppSize.fsm,
                      fontWeight: FontWeight.w800,
                      color: fg)),
              if (_srv.connected && wait > 0)
                Text('${wait}s',
                    style: AppText.mono(size: AppSize.f2xs, color: t.textSoft)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _sentCard(AppTokens t) {
    String two(int n) => n.toString().padLeft(2, '0');
    return Container(
      padding: const EdgeInsets.all(17),
      decoration: appCard(t),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('SENT COMMANDS', style: AppText.sectionLabel(t)),
          const SizedBox(height: 4),
          Text(
            'Sent means the broker took it. This section does not read the '
            "station's reply, so it cannot confirm the door moved.",
            style: TextStyle(
                fontFamily: AppFonts.ui,
                fontSize: AppSize.f2xs,
                height: 1.4,
                color: t.textSoft),
          ),
          const SizedBox(height: 10),
          for (final s in _srv.sent)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 5),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(s.ok ? Icons.check_circle_outline : Icons.error_outline,
                      size: 16, color: s.ok ? t.green : t.red),
                  const SizedBox(width: 8),
                  Text(
                      '${two(s.at.hour)}:${two(s.at.minute)}:${two(s.at.second)}',
                      style: AppText.mono(size: AppSize.fxs, color: t.textSoft)),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('Pod ${s.pod}  ${s.ok ? 'sent' : 'failed'}',
                            style: TextStyle(
                                fontFamily: AppFonts.ui,
                                fontSize: AppSize.fxs,
                                fontWeight: FontWeight.w700,
                                color: t.text)),
                        Text(s.ok ? s.cmdId : s.note,
                            style: AppText.mono(
                                size: AppSize.f2xs, color: t.textSoft)),
                      ],
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _field(
    AppTokens t,
    String label,
    TextEditingController ctrl,
    bool enabled, {
    bool obscure = false,
    String? hint,
    TextInputType? keyboard,
    Widget? suffix,
  }) {
    return TextField(
      controller: ctrl,
      enabled: enabled,
      obscureText: obscure,
      keyboardType: keyboard,
      autocorrect: false,
      enableSuggestions: false,
      style: AppText.mono(size: AppSize.fsm, color: t.text),
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        isDense: true,
        suffixIcon: suffix,
      ),
    );
  }
}
