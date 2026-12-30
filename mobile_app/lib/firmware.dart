// ══════════════════════════════════════════════════════════════
//  firmware.dart - firmware package format and BLE upload protocol
//
//  No BLE plugin and no widgets here, so the whole transfer can be tested
//  against a simulated station. The other end is
//  src/BLE_OTA_Handler/BLE_ota_handler.h in the gateway firmware, and the
//  package is made by tools/sign_firmware.py in the same project.
// ══════════════════════════════════════════════════════════════

import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

class FirmwareException implements Exception {
  final String message;
  const FirmwareException(this.message);
  @override
  String toString() => message;
}

/// A signed .bssfw file: 202-byte header, then the raw ESP32 image.
class FirmwarePackage {
  static const int headerSize = 202;

  final Uint8List header;
  final Uint8List image;
  final String version, station, bms, id, built;

  const FirmwarePackage._(this.header, this.image, this.version, this.station,
      this.bms, this.id, this.built);

  /// Catches a wrong or damaged file before anything is sent. It does NOT
  /// check the signature: the station does that itself, and it must not have
  /// to trust the phone.
  factory FirmwarePackage.parse(Uint8List file) {
    String text(int at, int len) {
      final raw = file.sublist(at, at + len);
      final end = raw.indexOf(0);
      return String.fromCharCodes(end < 0 ? raw : raw.sublist(0, end));
    }

    if (file.length <= headerSize || text(0, 4) != 'BSFW' || file[4] != 1) {
      if (file.isNotEmpty && file[0] == 0xE9) {
        throw const FirmwareException(
            'This is a raw .bin file. Run tools/sign_firmware.bat on the PC '
            'and pick the .bssfw file it makes.');
      }
      throw const FirmwareException('Not a BSS firmware package (.bssfw).');
    }
    final size = ByteData.sublistView(file).getUint32(8, Endian.little);
    if (file.length != headerSize + size) {
      throw const FirmwareException(
          'The file is incomplete. Copy it to the phone again.');
    }
    final image = Uint8List.sublistView(file, headerSize);
    final hash = sha256.convert(image).bytes;
    for (var i = 0; i < 32; i++) {
      if (hash[i] != file[96 + i]) {
        throw const FirmwareException(
            'The file is damaged. Copy it to the phone again.');
      }
    }
    return FirmwarePackage._(Uint8List.sublistView(file, 0, headerSize), image,
        text(12, 16), text(28, 16), text(44, 12), text(56, 20), text(76, 20));
  }
}

/// What the station reports when the control characteristic is read.
class StationFirmware {
  final String version, id, station, bms;
  final int slotSize;

  /// New firmware still in its trial period.
  final bool pending;

  /// The last update failed to start and the station went back.
  final bool rolledBack;

  StationFirmware.fromJson(Map<String, dynamic> j)
      : version = '${j['fw'] ?? '--'}',
        id = '${j['id'] ?? ''}',
        station = '${j['station'] ?? ''}',
        bms = '${j['bms'] ?? ''}',
        slotSize = (j['max'] as num?)?.toInt() ?? 0,
        pending = j['pend'] == 1,
        rolledBack = j['rb'] == 1;

  /// Why [p] cannot go on this station, or null if it can. The station makes
  /// the same checks; asking here saves the user a failed attempt.
  String? refusal(FirmwarePackage p) {
    if (p.station != station) {
      return 'This file is for station ${p.station}, but you are connected to '
          '$station.';
    }
    if (p.id == id) return 'This firmware is already installed.';
    if (slotSize > 0 && p.image.length > slotSize) {
      return 'This firmware is too big for the station.';
    }
    return null;
  }
}

enum UploadPhase { checking, sending, verifying }

/// Sends one package and returns when the station says it will reboot into it.
///
/// Returns false when every byte was delivered but the link dropped before the
/// final answer: the station may well have accepted it, so the caller has to
/// reconnect and look rather than report a failure.
class FirmwareUploader {
  final FirmwarePackage package;
  final Future<void> Function(Uint8List) sendControl;
  final Future<void> Function(Uint8List) sendData;
  final Stream<Map<String, dynamic>> events;

  /// Largest value one write-without-response can carry.
  final int maxWrite;
  final Duration ackTimeout;
  final void Function(UploadPhase phase, int bytes)? onProgress;

  FirmwareUploader({
    required this.package,
    required this.sendControl,
    required this.sendData,
    required this.events,
    required this.maxWrite,
    this.ackTimeout = const Duration(seconds: 3),
    this.onProgress,
  });

  static const int _maxStalls = 5;

  int _window = 0, _sent = 0, _acked = 0;
  bool _done = false, _cancelled = false, _closed = false;
  String? _error;
  Completer<void>? _wake;

  void cancel() {
    _cancelled = true;
    _poke();
  }

  void _poke() {
    final w = _wake;
    if (w != null && !w.isCompleted) w.complete();
  }

  void _onEvent(Map<String, dynamic> e) {
    final off = (e['off'] as num?)?.toInt() ?? 0;
    switch (e['st']) {
      case 'ready':
        _window = (e['win'] as num?)?.toInt() ?? 0;
        break;
      case 'ack':
        _acked = max(_acked, off);
        _sent = max(_sent, _acked);
        break;
      case 'nak':
        // Everything before `off` arrived even if it is not acked yet.
        _sent = max(off, _acked);
        break;
      case 'done':
        _done = true;
        break;
      case 'error':
        _error = '${e['msg'] ?? 'Station refused the update'}';
        break;
    }
    _poke();
  }

  /// Wait for the next event. False on timeout.
  Future<bool> _wait(Duration limit) async {
    final w = _wake = Completer<void>();
    if (_cancelled || _closed || _error != null || _done) return true;
    try {
      await w.future.timeout(limit);
      return true;
    } on TimeoutException {
      return false;
    }
  }

  void _check() {
    if (_error != null) throw FirmwareException(_error!);
    if (_cancelled) throw const FirmwareException('Update cancelled');
    if (_closed) throw const FirmwareException('Bluetooth connection lost');
  }

  Future<bool> run() async {
    final size = package.image.length;
    final chunk = maxWrite - 4;
    if (chunk < 16) {
      throw const FirmwareException(
          'Bluetooth packet size is too small. Reconnect and try again.');
    }

    final sub = events.listen(_onEvent, onDone: () {
      _closed = true;
      _poke();
    });
    try {
      onProgress?.call(UploadPhase.checking, 0);
      await sendControl(Uint8List.fromList([0x01, ...package.header]));
      final readyBy = DateTime.now().add(const Duration(seconds: 15));
      while (_window == 0) {
        _check();
        if (!await _wait(const Duration(seconds: 1)) &&
            DateTime.now().isAfter(readyBy)) {
          throw const FirmwareException('The station did not answer');
        }
      }
      if (_window < chunk) {
        throw const FirmwareException('The station is short of memory');
      }

      var stalls = 0, lastAcked = 0;
      while (_acked < size) {
        _check();
        final at = _sent;
        final n = min(chunk, size - at);
        if (n > 0 && at + n - _acked <= _window) {
          final packet = Uint8List(4 + n);
          ByteData.sublistView(packet).setUint32(0, at, Endian.little);
          packet.setRange(4, 4 + n, package.image, at);
          // Before the await: a nak that lands during it must win.
          _sent = at + n;
          await sendData(packet);
        } else if (!await _wait(ackTimeout)) {
          if (++stalls > _maxStalls) {
            throw const FirmwareException('The station stopped responding');
          }
          _sent = _acked;
        }
        if (_acked > lastAcked) {
          lastAcked = _acked;
          stalls = 0;
          onProgress?.call(UploadPhase.sending, _acked);
        }
      }

      onProgress?.call(UploadPhase.verifying, size);
      final doneBy = DateTime.now().add(const Duration(seconds: 30));
      while (!_done) {
        if (_error != null) throw FirmwareException(_error!);
        if (_closed || DateTime.now().isAfter(doneBy)) return false;
        await _wait(const Duration(seconds: 1));
      }
      return true;
    } on FirmwareException {
      if (!_closed) await _abort();
      rethrow;
    } catch (e) {
      // A plugin write error. Report the station's own reason if it gave one.
      if (!_closed) await _abort();
      throw FirmwareException(_error ?? 'Bluetooth connection lost');
    } finally {
      await sub.cancel();
    }
  }

  Future<void> _abort() async {
    try {
      await sendControl(Uint8List.fromList([0x02]));
    } catch (_) {
      // Link already gone; the station aborts by itself on disconnect.
    }
  }
}
