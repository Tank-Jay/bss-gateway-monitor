import 'package:flutter_test/flutter_test.dart';

import 'package:bss_gateway_monitor/testkit.dart';

/// These pin the commissioning checks to the limits in
/// doc/md/BLE_App_Feature_And_Test_Plan.md section 4.
///
/// The ones that matter most are C1 and the gap detector. C1 is the check
/// that proved a reference BMS log was decoding correctly, 163 cycles out of
/// 163 agreeing to the millivolt, and it is the only thing that catches a
/// wrong scale factor or a byte-order slip. The gap detector is the only
/// thing that catches a stream stopping, which a viewer cannot see at all.

CheckResult _byId(List<CheckResult> rs, String id) =>
    rs.firstWhere((r) => r.id == id);

void main() {
  group('LinkStats', () {
    test('rate is measured over intervals, so one frame is not infinite Hz', () {
      final s = LinkStats();
      s.mark(DateTime(2026), const Duration(seconds: 3), (_) {});
      expect(s.count, 1);
      expect(s.hz, 0);
    });

    test('ten frames one second apart read as 1 Hz', () {
      final s = LinkStats();
      final t0 = DateTime(2026);
      for (var i = 0; i < 10; i++) {
        s.mark(t0.add(Duration(seconds: i)), const Duration(seconds: 3), (_) {});
      }
      expect(s.count, 10);
      expect(s.hz, closeTo(1.0, 0.001));
    });

    test('a gap past the limit is counted and reported once', () {
      final s = LinkStats();
      final gaps = <Duration>[];
      final t0 = DateTime(2026);
      s.mark(t0, const Duration(seconds: 3), gaps.add);
      s.mark(t0.add(const Duration(seconds: 1)), const Duration(seconds: 3), gaps.add);
      s.mark(t0.add(const Duration(seconds: 12)), const Duration(seconds: 3), gaps.add);

      expect(s.gapsOverLimit, 1);
      expect(gaps.single.inSeconds, 11);
      expect(s.longestGap.inSeconds, 11);
    });

    test('jitter inside the limit is not a stall', () {
      final s = LinkStats();
      final t0 = DateTime(2026);
      s.mark(t0, const Duration(seconds: 3), (_) {});
      s.mark(t0.add(const Duration(milliseconds: 2500)), const Duration(seconds: 3), (_) {});
      expect(s.gapsOverLimit, 0);
    });
  });

  group('freshness', () {
    test('never seen is none, not dead', () {
      // The difference matters: "never seen" means the characteristic is not
      // supported, "dead" means it was working and stopped.
      expect(LinkMonitor.freshnessOf(null), Freshness.none);
    });

    test('ages through live, stale and dead', () {
      final now = DateTime.now();
      expect(LinkMonitor.freshnessOf(now), Freshness.live);
      expect(LinkMonitor.freshnessOf(now.subtract(const Duration(seconds: 6))),
          Freshness.stale);
      expect(LinkMonitor.freshnessOf(now.subtract(const Duration(seconds: 30))),
          Freshness.dead);
    });
  });

  group('LinkMonitor checks', () {
    test('a stream that stopped fails the rate check', () {
      final m = LinkMonitor();
      // Two frames 100 s apart is 0.01 Hz: the shape of the real failure we
      // hit, where a stream ran briefly and then went quiet.
      m.stats[LinkChannel.summary]!
        ..count = 2
        ..first = DateTime(2026)
        ..last = DateTime(2026).add(const Duration(seconds: 100));

      final r = _byId(m.asChecks(), 'B1.summary');
      expect(r.status, CheckStatus.fail);
    });

    test('a channel never seen is skipped, not failed', () {
      final m = LinkMonitor();
      expect(_byId(m.asChecks(), 'B1.faults').status, CheckStatus.skip);
    });

    test('a clean session passes the gap and disconnect checks', () {
      final m = LinkMonitor();
      expect(_byId(m.asChecks(), 'B3.gap').status, CheckStatus.pass);
      expect(_byId(m.asChecks(), 'B3.drop').status, CheckStatus.pass);
    });

    test('one disconnect fails the drop check', () {
      final m = LinkMonitor()..noteDisconnect();
      expect(_byId(m.asChecks(), 'B3.drop').status, CheckStatus.fail);
      expect(m.events.single.kind, 'disconnect');
    });
  });

  group('C1 pack voltage against cell sum', () {
    test('a consistent 16S pack passes', () {
      // 16 cells at 3190 mV = 51.04 V.
      final d = {
        'cells': List<int>.filled(16, 3190),
        'pack_v': 51.04,
      };
      expect(_byId(integrityChecksForPod(d, 1), 'C1').status, CheckStatus.pass);
    });

    test('a factor-of-ten scale error fails', () {
      final d = {
        'cells': List<int>.filled(16, 3190),
        'pack_v': 5.104,
      };
      final r = _byId(integrityChecksForPod(d, 1), 'C1');
      expect(r.status, CheckStatus.fail);
      expect(r.detail, contains('diff'));
    });

    test('zero-filled cells are ignored rather than dragging the sum down', () {
      // The firmware sends 0 for an unfitted or unread cell, and counting
      // those as real would fail every pack with spare slots.
      final d = {
        'cells': [...List<int>.filled(16, 3190), 0, 0, 0, 0],
        'pack_v': 51.04,
      };
      expect(_byId(integrityChecksForPod(d, 1), 'C1').status, CheckStatus.pass);
    });

    test('a missing cell array skips rather than fails', () {
      final r = _byId(integrityChecksForPod({'pack_v': 51.0}, 1), 'C1');
      expect(r.status, CheckStatus.skip);
    });
  });

  group('C2 cell delta', () {
    test('4 mV spread is healthy', () {
      // The real figure measured on a reference pack.
      final d = {
        'cells': [3189, 3190, 3191, 3193],
        'pack_v': 12.763,
      };
      final r = _byId(integrityChecksForPod(d, 1), 'C2');
      expect(r.status, CheckStatus.pass);
      expect(r.detail, contains('4 mV'));
    });

    test('60 mV warns but does not fail', () {
      final d = {'cells': [3150, 3210], 'pack_v': 6.36};
      expect(_byId(integrityChecksForPod(d, 1), 'C2').status, CheckStatus.warn);
    });

    test('250 mV fails', () {
      final d = {'cells': [3000, 3250], 'pack_v': 6.25};
      expect(_byId(integrityChecksForPod(d, 1), 'C2').status, CheckStatus.fail);
    });

    test('min_cv and max_cv are preferred when the BMS reports them', () {
      final d = {
        'cells': [3190, 3190],
        'min_cv': 3100,
        'max_cv': 3400,
        'pack_v': 6.38,
      };
      expect(_byId(integrityChecksForPod(d, 1), 'C2').detail, contains('300 mV'));
    });
  });

  group('C3 cell count', () {
    test('matching the configured count passes', () {
      final d = {'cells': List<int>.filled(16, 3190), 'pack_v': 51.04};
      expect(
        _byId(integrityChecksForPod(d, 1, expectedCells: 16), 'C3').status,
        CheckStatus.pass,
      );
    });

    test('a dropped sense wire fails', () {
      final d = {'cells': [...List<int>.filled(15, 3190), 0], 'pack_v': 47.85};
      expect(
        _byId(integrityChecksForPod(d, 1, expectedCells: 16), 'C3').status,
        CheckStatus.fail,
      );
    });

    test('no configured count means skip, never a guess', () {
      final d = {'cells': List<int>.filled(16, 3190), 'pack_v': 51.04};
      expect(_byId(integrityChecksForPod(d, 1), 'C3').status, CheckStatus.skip);
    });
  });

  group('C4 range sanity', () {
    test('a plausible pod passes', () {
      final d = {
        'cells': List<int>.filled(16, 3190),
        'pack_v': 51.04,
        'soc': 72,
        'soh': 98,
        'temps': [25.0, 26.0],
      };
      expect(_byId(integrityChecksForPod(d, 1), 'C4').status, CheckStatus.pass);
    });

    test('an impossible SOC is caught', () {
      final d = {'soc': 1270, 'cells': <int>[], 'pack_v': 0.0};
      expect(_byId(integrityChecksForPod(d, 1), 'C4').status, CheckStatus.fail);
    });

    test('a Kelvin temperature that was never converted is caught', () {
      // 298 C is what you get printing Kelvin as Celsius, and it reads as a
      // real number on a screen.
      final d = {'cells': <int>[], 'pack_v': 0.0, 'temps': [298.0]};
      expect(_byId(integrityChecksForPod(d, 1), 'C4').status, CheckStatus.fail);
    });
  });

  group('C5 clock drift', () {
    test('a fresh UTC stamp passes', () {
      final ts = DateTime.now().toUtc().toIso8601String();
      expect(clockDriftCheck(ts).status, CheckStatus.pass);
    });

    test('two minutes behind fails', () {
      // The drift actually observed on a reference BMS.
      final ts = DateTime.now()
          .toUtc()
          .subtract(const Duration(minutes: 2))
          .toIso8601String();
      expect(clockDriftCheck(ts).status, CheckStatus.fail);
    });

    test('a missing or unparseable stamp skips', () {
      expect(clockDriftCheck(null).status, CheckStatus.skip);
      expect(clockDriftCheck('not a date').status, CheckStatus.skip);
    });
  });

  group('verdict', () {
    test('SKIP does not block a sign-off but FAIL does', () {
      expect(CheckStatus.skip.blocksSignOff, isFalse);
      expect(CheckStatus.warn.blocksSignOff, isFalse);
      expect(CheckStatus.fail.blocksSignOff, isTrue);
    });

    test('a runner that has not run yet is not a pass', () {
      expect(SelfTestRunner().verdictPass, isFalse);
    });
  });

  group('SoakSession', () {
    test('counts only the stalls that happened inside the window', () {
      final link = LinkMonitor();
      link.stats[LinkChannel.summary]!.gapsOverLimit = 7; // before the soak
      final soak = SoakSession()..start(link, const Duration(minutes: 30));

      expect(_byId(soak.results(link), 'B4.2').status, CheckStatus.pass);

      link.stats[LinkChannel.summary]!.gapsOverLimit = 9; // two during
      final r = _byId(soak.results(link), 'B4.2');
      expect(r.status, CheckStatus.fail);
      expect(r.detail, contains('2 stall'));
    });

    test('stopping early warns on duration rather than failing', () {
      final link = LinkMonitor();
      final soak = SoakSession()..start(link, const Duration(minutes: 30));
      soak.stop();
      expect(_byId(soak.results(link), 'B4.1').status, CheckStatus.warn);
    });

    test('no results before a run', () {
      expect(SoakSession().results(LinkMonitor()), isEmpty);
    });
  });

  group('GoldenConfig audit', () {
    test('a mismatched broker is caught', () {
      const g = GoldenConfig({'mqtt_host': 'broker.live.example'});
      final r = _byId(g.audit({'mqtt_host': 'test.broker.local'}), 'D4.mqtt_host');
      expect(r.status, CheckStatus.fail);
      expect(r.detail, contains('expected'));
    });

    test('matching config passes', () {
      const g = GoldenConfig({'mqtt_host': 'broker.live.example'});
      expect(
        _byId(g.audit({'mqtt_host': 'broker.live.example'}), 'D4.mqtt_host').status,
        CheckStatus.pass,
      );
    });

    test('no profile and no params both skip', () {
      expect(const GoldenConfig({}).audit({}).single.status, CheckStatus.skip);
      expect(const GoldenConfig({'a': 'b'}).audit(null).single.status,
          CheckStatus.skip);
    });
  });

}
