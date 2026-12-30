import 'dart:async';
import 'dart:typed_data';

import 'package:bss_gateway_monitor/firmware.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

/// Builds the same byte layout as tools/sign_firmware.py (dummy signature).
Uint8List _file(int size, {String station = 'TK001'}) {
  final image = Uint8List.fromList(List.generate(size, (i) => (i * 31) & 0xff));
  final h = Uint8List(202);
  void text(int at, String s) => h.setAll(at, s.codeUnits);
  text(0, 'BSFW');
  h[4] = 1;
  h[5] = 9;
  ByteData.sublistView(h).setUint32(8, size, Endian.little);
  text(12, '1.0');
  text(28, station);
  text(44, 'JBD');
  text(56, '0011223344556677');
  text(76, '2026-12-30 10:00');
  h.setAll(96, sha256.convert(image).bytes);
  return Uint8List.fromList([...h, ...image]);
}

/// Follows BLE_ota_handler.cpp: in-order bytes only, ack on progress, nak on a
/// gap, and a fixed receive buffer that must never be overrun.
class _Station {
  final events = StreamController<Map<String, dynamic>>();
  static const int window = 4096;
  final int size;
  final Set<int> dropPackets;
  final int? dieAt;
  final String? refuse;
  final bool answerDone;
  final got = BytesBuilder();
  int packets = 0, written = 0;
  bool aborted = false, overrun = false, gapOpen = false;

  _Station(this.size,
      {this.dropPackets = const {},
      this.dieAt,
      this.refuse,
      this.answerDone = true});

  void _emit(Map<String, dynamic> e) {
    if (!events.isClosed) events.add(e);
  }

  Future<void> control(Uint8List v) async {
    if (v[0] == 2) {
      aborted = true;
      return;
    }
    expect(v.length, 203);
    _emit(refuse != null
        ? {'st': 'error', 'msg': refuse}
        : {'st': 'ready', 'win': window});
  }

  Future<void> data(Uint8List v) async {
    if (events.isClosed) throw Exception('link gone');
    packets++;
    if (dropPackets.contains(packets)) return;
    final off = ByteData.sublistView(v).getUint32(0, Endian.little);
    if (off > got.length) {
      if (!gapOpen) _emit({'st': 'nak', 'off': got.length});
      gapOpen = true;
      return;
    }
    if (off < got.length) return _emit({'st': 'ack', 'off': written});
    gapOpen = false;
    got.add(v.sublist(4));
    if (got.length - written > window) overrun = true;
    if (dieAt != null && got.length >= dieAt!) {
      unawaited(events.close());
      return;
    }
    // Flash is slower than the radio: write a moment later.
    Timer(const Duration(milliseconds: 1), () {
      if (events.isClosed) return;
      written = got.length;
      _emit({'st': 'ack', 'off': written});
      if (written == size) {
        if (answerDone) {
          _emit({'st': 'done'});
        } else {
          events.close();
        }
      }
    });
  }
}

FirmwareUploader _uploader(FirmwarePackage p, _Station s,
        {void Function(UploadPhase, int)? onProgress}) =>
    FirmwareUploader(
      package: p,
      sendControl: s.control,
      sendData: s.data,
      events: s.events.stream,
      maxWrite: 512,
      ackTimeout: const Duration(milliseconds: 50),
      onProgress: onProgress,
    );

void main() {
  final pkg = FirmwarePackage.parse(_file(60000));

  group('package', () {
    test('reads the fields', () {
      expect(pkg.station, 'TK001');
      expect(pkg.version, '1.0');
      expect(pkg.bms, 'JBD');
      expect(pkg.id, '0011223344556677');
      expect(pkg.built, '2026-12-30 10:00');
      expect(pkg.image.length, 60000);
    });
    test('rejects damaged, short, raw and foreign files', () {
      final bad = _file(5000)..[1000] ^= 1;
      expect(() => FirmwarePackage.parse(bad), throwsA(isA<FirmwareException>()));
      final short = _file(5000).sublist(0, 4000);
      expect(() => FirmwarePackage.parse(short), throwsA(isA<FirmwareException>()));
      final raw = Uint8List(1000)..[0] = 0xE9;
      expect(
          () => FirmwarePackage.parse(raw),
          throwsA(predicate((e) => '$e'.contains('sign_firmware'))));
      expect(() => FirmwarePackage.parse(Uint8List(0)),
          throwsA(isA<FirmwareException>()));
    });
    test('refuses the wrong station and the same build', () {
      StationFirmware st(String station, String id) => StationFirmware.fromJson(
          {'station': station, 'id': id, 'max': 1966080});
      expect(st('TK001', 'x').refusal(pkg), isNull);
      expect(st('TK002', 'x').refusal(pkg), contains('TK001'));
      expect(st('TK001', pkg.id).refusal(pkg), contains('already'));
    });
  });

  group('upload', () {
    test('delivers every byte and never overruns the window', () async {
      final s = _Station(60000);
      var last = 0;
      expect(await _uploader(pkg, s, onProgress: (_, b) => last = b).run(), isTrue);
      expect(s.got.toBytes(), pkg.image);
      expect(s.overrun, isFalse);
      expect(last, 60000);
    });
    test('recovers from lost packets, including the last one', () async {
      // 60000 / 508 = 119 packets.
      final s = _Station(60000, dropPackets: {1, 7, 8, 40, 125});
      expect(await _uploader(pkg, s).run(), isTrue);
      expect(s.got.toBytes(), pkg.image);
      expect(s.overrun, isFalse);
    });
    test('recovers when only the final packet is lost', () async {
      final s = _Station(60000, dropPackets: {119});
      expect(await _uploader(pkg, s).run(), isTrue);
      expect(s.got.toBytes(), pkg.image);
    });
    test('reports the station refusal text', () async {
      final s = _Station(60000, refuse: 'Signature check failed');
      await expectLater(_uploader(pkg, s).run(),
          throwsA(predicate((e) => '$e' == 'Signature check failed')));
      expect(s.packets, 0);
    });
    test('fails when the link drops mid-way', () async {
      final s = _Station(60000, dieAt: 20000);
      await expectLater(_uploader(pkg, s).run(),
          throwsA(predicate((e) => '$e'.contains('connection lost'))));
    });
    test('cancel stops and tells the station', () async {
      final s = _Station(60000);
      late FirmwareUploader u;
      u = _uploader(pkg, s, onProgress: (_, b) {
        if (b > 10000) u.cancel();
      });
      await expectLater(u.run(),
          throwsA(predicate((e) => '$e'.contains('cancelled'))));
      expect(s.aborted, isTrue);
    });
    test('link lost after the last byte is unconfirmed, not failed', () async {
      final s = _Station(60000, answerDone: false);
      expect(await _uploader(pkg, s).run(), isFalse);
    });
  });
}
