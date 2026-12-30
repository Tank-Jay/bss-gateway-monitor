// ══════════════════════════════════════════════════════════════
//  firmware_screen.dart - Update Firmware page
//
//  Connect, pick a signed .bssfw file, send it, then reconnect and confirm
//  that the station is really running it. "Sent" is never reported as
//  "updated": the station can still roll back during its trial period.
// ══════════════════════════════════════════════════════════════

import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart' hide ConnectionState;
import 'package:wakelock_plus/wakelock_plus.dart';

import 'firmware.dart';
import 'main.dart';
import 'theme.dart';

enum _Stage { idle, uploading, restarting, success, failed }

class FirmwareScreen extends StatefulWidget {
  /// Pass the live service when a station is already connected. Without it the
  /// page makes its own and disconnects when closed.
  final BleService? ble;
  const FirmwareScreen({super.key, this.ble});

  @override
  State<FirmwareScreen> createState() => _FirmwareScreenState();
}

class _FirmwareScreenState extends State<FirmwareScreen> {
  late final BleService _ble = widget.ble ?? BleService();

  StationFirmware? _info;
  bool _readingInfo = false;
  FirmwarePackage? _pkg;
  String? _fileName, _fileError;

  _Stage _stage = _Stage.idle;
  UploadPhase _phase = UploadPhase.checking;
  int _bytes = 0;
  DateTime? _sendStarted;
  String _message = '';
  FirmwareUploader? _uploader;

  bool get _busy => _stage == _Stage.uploading || _stage == _Stage.restarting;
  bool get _connected => _ble.state == ConnectionState.connected;

  @override
  void initState() {
    super.initState();
    _ble.addListener(_onBle);
    _onBle();
  }

  @override
  void dispose() {
    _ble.removeListener(_onBle);
    _uploader?.cancel();
    if (widget.ble == null) _ble.disconnect();
    super.dispose();
  }

  void _onBle() {
    if (!mounted) return;
    if (!_busy) {
      if (!_connected) {
        _info = null;
      } else if (_info == null && _ble.otaSupported && !_readingInfo) {
        _loadInfo();
      }
    }
    setState(() {});
  }

  Future<void> _loadInfo() async {
    _readingInfo = true;
    final info = await _ble.readFirmwareInfo();
    _readingInfo = false;
    if (mounted) setState(() => _info = info);
  }

  Future<void> _pickFile() async {
    try {
      final picked = await FilePicker.pickFiles(type: FileType.any);
      final path = picked?.files.single.path;
      if (path == null) return;
      final pkg = FirmwarePackage.parse(await File(path).readAsBytes());
      if (!mounted) return;
      setState(() {
        _pkg = pkg;
        _fileName = picked!.files.single.name;
        _fileError = null;
        _stage = _Stage.idle;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _pkg = null;
        _fileName = null;
        _fileError =
            e is FirmwareException ? e.message : 'Could not read the file: $e';
      });
    }
  }

  void _pickStation() {
    showModalBottomSheet(
      context: context,
      backgroundColor: Tone.of(context).card,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (_) => DevicePickerSheet(ble: _ble),
    );
  }

  Future<void> _confirmAndStart() async {
    final info = _info!, pkg = _pkg!;
    final bmsChanged = pkg.bms != info.bms;
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('Update ${info.station}?'),
        content: Text(
          'The station restarts at the end and is offline for a short time. '
          'Make sure no battery swap is in progress.\n\n'
          'Keep the phone near the station with this page open.'
          '${bmsChanged ? '\n\nWARNING: this file is for ${pkg.bms} batteries, '
              'the station now runs ${info.bms}.' : ''}',
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(c, false),
              child: const Text('CANCEL')),
          TextButton(
              onPressed: () => Navigator.pop(c, true),
              child: const Text('UPDATE')),
        ],
      ),
    );
    if (ok == true && mounted && _connected) await _start(pkg);
  }

  Future<void> _start(FirmwarePackage pkg) async {
    setState(() {
      _stage = _Stage.uploading;
      _phase = UploadPhase.checking;
      _bytes = 0;
      _sendStarted = null;
      _message = '';
    });
    try {
      await WakelockPlus.enable();
    } catch (_) {
      // Only a convenience; the page also asks the user to keep it open.
    }
    try {
      await _ble.uploadFirmware(
        pkg,
        onStart: (u) => _uploader = u,
        onProgress: (phase, bytes) {
          if (!mounted) return;
          setState(() {
            _phase = phase;
            _bytes = bytes;
            if (phase == UploadPhase.sending) _sendStarted ??= DateTime.now();
          });
        },
      );
      _uploader = null;
      if (!mounted) return;
      setState(() => _stage = _Stage.restarting);
      await _confirmRunning(pkg);
    } on FirmwareException catch (e) {
      _finish(_Stage.failed,
          '${e.message}. The station is still running its old firmware.');
    } finally {
      _uploader = null;
      try {
        await WakelockPlus.disable();
      } catch (_) {}
    }
  }

  /// Wait for the station to come back and finish its trial period.
  /// BleService reconnects by itself after the drop.
  Future<void> _confirmRunning(FirmwarePackage pkg) async {
    // The station holds the old link for up to 2 s before it restarts.
    await Future.delayed(const Duration(seconds: 5));
    final deadline = DateTime.now().add(const Duration(minutes: 2));
    while (mounted && DateTime.now().isBefore(deadline)) {
      if (_connected && _ble.otaSupported) {
        final info = await _ble.readFirmwareInfo();
        if (info != null) {
          _info = info;
          if (info.id != pkg.id) {
            _finish(
                _Stage.failed,
                info.rolledBack
                    ? 'The new firmware did not start correctly, so the '
                        'station went back to its old firmware.'
                    : 'The station is still running its old firmware.');
            return;
          }
          if (!info.pending) {
            _finish(_Stage.success,
                '${info.station} is running firmware ${info.version}.');
            return;
          }
        }
      }
      await Future.delayed(const Duration(seconds: 2));
    }
    _finish(
        _Stage.failed,
        'The firmware was sent, but the result could not be confirmed. '
        'Connect to the station again to see which version it is running.');
  }

  void _finish(_Stage stage, String message) {
    if (!mounted) return;
    setState(() {
      _stage = stage;
      _message = message;
    });
    _onBle();
  }

  // ── UI ──

  @override
  Widget build(BuildContext context) {
    final t = Tone.of(context);
    return PopScope(
      canPop: !_busy,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('Update in progress. Please wait.')));
      },
      child: Scaffold(
        backgroundColor: t.bg,
        appBar: AppBar(title: const Text('Update Firmware')),
        body: ListView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
          children: [
            _card(t, '1. STATION', _stationBody(t)),
            _card(t, '2. FIRMWARE FILE', _fileBody(t)),
            _card(t, '3. UPDATE', _updateBody(t)),
          ],
        ),
      ),
    );
  }

  Widget _card(AppTokens t, String title, List<Widget> children) => Container(
        margin: const EdgeInsets.only(bottom: 14),
        padding: const EdgeInsets.all(17),
        decoration: appCard(t),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(title, style: AppText.sectionLabel(t)),
            const SizedBox(height: 12),
            ...children,
          ],
        ),
      );

  Widget _row(AppTokens t, String label, String value) => Padding(
        padding: const EdgeInsets.only(bottom: 7),
        child: Row(children: [
          Text(label,
              style: TextStyle(fontSize: AppSize.fsm, color: t.textSoft)),
          const SizedBox(width: 12),
          Expanded(
            child: Text(value,
                textAlign: TextAlign.right,
                overflow: TextOverflow.ellipsis,
                style: AppText.mono(weight: FontWeight.w600, color: t.text)),
          ),
        ]),
      );

  Widget _note(AppTokens t, Color c, IconData icon, String text) => Container(
        margin: const EdgeInsets.only(bottom: 10),
        padding: const EdgeInsets.all(12),
        decoration: appTint(c, radius: AppRadius.rSm),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(icon, size: 18, color: c),
          const SizedBox(width: 10),
          Expanded(
            child: Text(text,
                style: TextStyle(
                    fontSize: AppSize.fsm, height: 1.4, color: t.textMid)),
          ),
        ]),
      );

  List<Widget> _stationBody(AppTokens t) {
    final info = _info;
    if (_connected && !_ble.otaSupported && !_busy) {
      return [
        _note(t, t.amber, Icons.info_outline,
            '${_ble.deviceName ?? 'This station'} does not support updates '
            'over Bluetooth yet. Install the new firmware once by USB or WiFi.'),
      ];
    }
    if (info != null) {
      return [
        _row(t, 'Station', info.station),
        _row(t, 'Firmware', info.version),
        _row(t, 'Build', info.id),
        _row(t, 'BMS', info.bms),
        if (info.rolledBack && _stage == _Stage.idle)
          _note(t, t.amber, Icons.history,
              'The last update did not start, so the station went back to '
              'this firmware.'),
      ];
    }
    final waiting = _busy ||
        _connected ||
        _ble.autoReconnecting ||
        _ble.state == ConnectionState.connecting;
    return [
      ElevatedButton.icon(
        onPressed: waiting ? null : _pickStation,
        icon: const Icon(Icons.bluetooth_searching, size: 18),
        label: Text(waiting ? 'CONNECTING...' : 'CONNECT TO STATION'),
      ),
    ];
  }

  List<Widget> _fileBody(AppTokens t) {
    final p = _pkg;
    return [
      if (p != null) ...[
        _row(t, 'File', _fileName ?? ''),
        _row(t, 'For station', p.station),
        _row(t, 'Version', p.version),
        _row(t, 'Build', p.id),
        _row(t, 'Compiled', p.built),
        _row(t, 'Size', '${(p.image.length / 1024).round()} KB'),
        const SizedBox(height: 5),
      ],
      if (_fileError != null)
        _note(t, t.red, Icons.error_outline, _fileError!),
      OutlinedButton.icon(
        onPressed: _busy ? null : _pickFile,
        icon: const Icon(Icons.folder_open, size: 18),
        label: Text(p == null ? 'CHOOSE .BSSFW FILE' : 'CHOOSE ANOTHER FILE'),
      ),
    ];
  }

  List<Widget> _updateBody(AppTokens t) {
    if (_stage == _Stage.uploading) return _progressBody(t);
    if (_stage == _Stage.restarting) {
      return [
        const LinearProgressIndicator(),
        const SizedBox(height: 12),
        Text(
            'The station is restarting. Checking that the new firmware runs '
            'correctly, this takes about a minute.',
            style: TextStyle(
                fontSize: AppSize.fsm, height: 1.4, color: t.textMid)),
      ];
    }

    final info = _info, pkg = _pkg;
    final refusal = info != null && pkg != null ? info.refusal(pkg) : null;
    final ready = info != null && pkg != null && refusal == null;
    return [
      if (_stage == _Stage.success)
        _note(t, t.green, Icons.check_circle_outline, _message),
      if (_stage == _Stage.failed)
        _note(t, t.red, Icons.error_outline, _message),
      if (refusal != null && _stage != _Stage.success)
        _note(t, t.amber, Icons.info_outline, refusal),
      ElevatedButton.icon(
        onPressed: ready ? _confirmAndStart : null,
        icon: const Icon(Icons.system_update_alt, size: 18),
        label: Text(_stage == _Stage.failed ? 'TRY AGAIN' : 'UPDATE FIRMWARE'),
      ),
    ];
  }

  List<Widget> _progressBody(AppTokens t) {
    final total = _pkg!.image.length;
    final f = _bytes / total;
    final label = switch (_phase) {
      UploadPhase.checking => 'Checking the file with the station...',
      UploadPhase.sending => 'Sending ${_bytes ~/ 1024} of ${total ~/ 1024} KB',
      UploadPhase.verifying => 'Verifying...',
    };
    var left = '';
    final started = _sendStarted;
    if (_phase == UploadPhase.sending && started != null && _bytes > 50000) {
      final ms = DateTime.now().difference(started).inMilliseconds;
      final s = (ms / _bytes * (total - _bytes) / 1000).round();
      left = '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')} left';
    }
    return [
      Row(children: [
        Text('${(f * 100).floor()}%', style: AppText.metric(t.gold)),
        const Spacer(),
        Text(left, style: AppText.mono(color: t.textSoft)),
      ]),
      const SizedBox(height: 10),
      LinearProgressIndicator(
          value: _phase == UploadPhase.sending ? f : null, minHeight: 7),
      const SizedBox(height: 10),
      Text(label,
          style: TextStyle(fontSize: AppSize.fsm, color: t.textMid)),
      const SizedBox(height: 14),
      OutlinedButton(
        onPressed: _phase == UploadPhase.verifying
            ? null
            : () => _uploader?.cancel(),
        child: const Text('CANCEL'),
      ),
    ];
  }
}
