// ══════════════════════════════════════════════════════════════
//  health.dart — the station's own health record
//
//  Mirrors the Health characteristic (e1ec0004 / e1ec0402), which carries
//  byte-for-byte the same JSON the gateway publishes to the MQTT .../health
//  topic. One builder in the firmware feeds both, so what this screen shows
//  and what the server dashboard shows cannot diverge.
//
//  Spec: doc/md/BLE_App_Integration.md §3.9
// ══════════════════════════════════════════════════════════════

/// Cabinet probe flags, register 32339. The three "fitted" bits are
/// compile-time constants on the STM32 master: they exist so the app can tell
/// "reads 0 because the probe reports 0" from "reads 0 because no probe is
/// installed". Never raise an alarm on a zero whose fitted bit is clear.
class SensorFlags {
  static const int waterHigh     = 0x0001;
  static const int smokeDetected = 0x0002;
  static const int dht11Fitted   = 0x0100;
  static const int waterFitted   = 0x0200;
  static const int smokeFitted   = 0x0400;
}

/// One decoded gateway fault, as a display pair.
class HealthFlag {
  final String key;    // JSON key, e.g. "rs485_fault"
  final String label;  // human text, e.g. "RS485 link"
  final int bit;       // position in `bitmap`, FaultIdTypeDef in Task_handler.h
  const HealthFlag(this.key, this.label, this.bit);
}

/// The gateway's own faults. Current firmware publishes only `bitmap` and
/// leaves the named booleans out, so these are decoded from the word; older
/// firmware sends both and the explicit key wins.
///
/// The bit numbers are NOT the list positions. FaultIdTypeDef reserves bit 7
/// for FAULT_AUDIO, which has never been published under a name of its own,
/// so counting along this list would report `queue_full` and `low_heap` one
/// bit early. Each entry carries its real bit.
const List<HealthFlag> kHealthFlags = [
  HealthFlag('sd_fault',     'SD card',            0),
  HealthFlag('ntp_fault',    'Time sync',          1),
  HealthFlag('mqtt_fault',   'Cloud (MQTT)',       2),
  HealthFlag('wifi_fault',   'WiFi',               3),
  HealthFlag('rs485_fault',  'RS485 link',         4),
  HealthFlag('reboot_fault', 'Abnormal reboot',    5),
  HealthFlag('brownout',     'Brownout',           6),
  // bit 7 = FAULT_AUDIO, never given a JSON key
  HealthFlag('queue_full',   'Offline queue full', 8),
  HealthFlag('low_heap',     'Low memory',         9),
];

/// A parsed health record. Every block below the gateway's own fields is
/// OPTIONAL: the firmware omits the master block until it has actually read
/// the STM32's status registers, and omits each sensor whose probe is not
/// fitted. A missing key therefore means "unknown", never "zero" — which is
/// why every accessor here is nullable rather than defaulting.
class StationHealth {
  final DateTime at;
  final String stationId;
  final String ts;
  final String bitmapHex;
  final Map<String, bool> flags;   // keyed by HealthFlag.key

  final String resetReason;
  final int? totalHeap, freeHeap, rssi;
  final String sdMounted;
  final int? pods;                 // "slaves"
  final String version;

  // ── Master (STM32) block — absent until the status read succeeds ──
  /// POD NUMBERS, not a packed word. The gateway publishes one 0/1 per pod
  /// (index 0 = pod 1) because the packed form shipped as `63` for "pods 1-6
  /// online", which reads as sixty-three pods. A legacy bitmap word is still
  /// accepted. null means the master status block has not been read yet, which
  /// is NOT the same as "no pods online".
  final List<int>? podsOnline, podsOffline;
  final int? masterFw, masterReset;
  final bool masterCrashed, masterBrownout;

  // ── Cabinet sensors — each absent when its probe is not fitted ──
  /// Current firmware does NOT publish the packed sensor_flags word; it sends
  /// three named *_fitted keys instead, because 1792 (0x0700) tells a reader
  /// nothing without the bit table. Kept for older stations, so expect null.
  final int? sensorFlags;

  /// Whether the gateway sent a sensor block at all. Distinct from "no probes
  /// fitted": with this false the cabinet section is hidden entirely, with it
  /// true and all three below false it says "none fitted" in words.
  final bool sensorBlockPresent;
  final bool climateFitted, waterProbeFitted, smokeProbeFitted;
  final double? cabTempC, cabHumidity;
  final int? waterRaw, smokeRaw;
  final bool waterAlarm, smokeAlarm;

  const StationHealth({
    required this.at,
    required this.stationId,
    required this.ts,
    required this.bitmapHex,
    required this.flags,
    required this.resetReason,
    required this.totalHeap,
    required this.freeHeap,
    required this.rssi,
    required this.sdMounted,
    required this.pods,
    required this.version,
    required this.podsOnline,
    required this.podsOffline,
    required this.masterFw,
    required this.masterReset,
    required this.masterCrashed,
    required this.masterBrownout,
    required this.sensorFlags,
    required this.sensorBlockPresent,
    required this.climateFitted,
    required this.waterProbeFitted,
    required this.smokeProbeFitted,
    required this.cabTempC,
    required this.cabHumidity,
    required this.waterRaw,
    required this.smokeRaw,
    required this.waterAlarm,
    required this.smokeAlarm,
  });

  /// Collapses the payload to one flat key/value map, accepting every shape
  /// the gateway has published:
  ///
  ///   nested   {"fault":{"bitmap":"0x0","sd_fault":0}, "system":{...}}
  ///   arrays   {"Fault":[{"bitmap":"0x0"},{"sd_fault":0}], ...}
  ///   flat     {"bitmap":"0x0", "sd_fault":0, ...}
  ///
  /// Nested is what current firmware sends. Flat is what every station still
  /// in the field sends until it is reflashed, and one phone build meets both
  /// on the same day, so reading only the new shape would blank every screen.
  /// The array form was a short-lived middle step; accepting it costs one
  /// branch and saves a support call if any station ever shipped with it.
  ///
  /// Key names are unique across the five groups, so flattening them into one
  /// map cannot collide.
  static Map<String, dynamic> _flatten(Map<String, dynamic> j) {
    final out = <String, dynamic>{};
    j.forEach((k, v) {
      if (v is Map) {
        v.forEach((k2, v2) => out['$k2'] = v2);
      } else if (v is List) {
        for (final e in v) {
          if (e is Map) {
            e.forEach((k2, v2) => out['$k2'] = v2);
          }
        }
      } else {
        out[k] = v;
      }
    });
    return out;
  }

  /// Decodes a per-pod presence field into the pod NUMBERS it names.
  ///
  /// Accepts both shapes the gateway has published:
  ///   [1,1,1,0,1,1]  one 0/1 per pod, index 0 = pod 1   (current)
  ///   63             a packed uint16 bitmap, bit 0 = pod 1  (legacy)
  ///
  /// Returns null only when the field is absent, which means the master status
  /// block has not been read. An empty list means "read, and nothing online" —
  /// a different fact, and the screen says so differently.
  static List<int>? _podNums(dynamic v) {
    if (v == null) return null;
    if (v is List) {
      return [
        for (var i = 0; i < v.length; i++)
          if (((v[i] as num?)?.toInt() ?? 0) != 0) i + 1
      ];
    }
    if (v is num) {
      final m = v.toInt();
      // 16 bits, because the master's bitmap is a uint16. Do NOT bound this by
      // `slaves`: that key is the count of pods ONLINE, not the cabinet size,
      // so using it would hide every pod above the online count.
      return [for (var i = 0; i < 16; i++) if ((m >> i) & 1 == 1) i + 1];
    }
    return null;
  }

  /// A named *_fitted key wins when present; otherwise fall back to the bit in
  /// the legacy packed word. Absent in both shapes means not fitted.
  static bool _fittedFlag(Map<String, dynamic> j, String key, int legacyMask) {
    if (j.containsKey(key)) {
      return ((j[key] as num?)?.toInt() ?? 0) != 0;
    }
    final sf = j['sensor_flags'];
    if (sf is num) return (sf.toInt() & legacyMask) != 0;
    if (sf is String) {
      final t = sf.trim();
      final v = (t.startsWith('0x') || t.startsWith('0X'))
          ? int.tryParse(t.substring(2), radix: 16)
          : int.tryParse(t);
      if (v != null) return (v & legacyMask) != 0;
    }
    return false;
  }

  /// Returns null when the frame carries no station_id — a truncated payload
  /// must never overwrite a good record.
  static StationHealth? fromJson(Map<String, dynamic> raw, DateTime at) {
    final j = _flatten(raw);

    final sid = (j['station_id'] as String?)?.trim();
    if (sid == null || sid.isEmpty) return null;

    int? asInt(String k) => (j[k] as num?)?.toInt();

    /// A field the gateway sends as hex TEXT ("0x0107"), but that older
    /// firmware sent as a plain number (263). Both are accepted: a gateway in
    /// the field is not reflashed the same day the app updates, and reading
    /// one form only turns the whole master block into "not reported".
    int? asHexOrInt(String k) {
      final v = j[k];
      if (v is num) return v.toInt();
      if (v is! String) return null;
      final t = v.trim();
      if (t.isEmpty) return null;
      if (t.startsWith('0x') || t.startsWith('0X')) {
        return int.tryParse(t.substring(2), radix: 16);
      }
      return int.tryParse(t);
    }
    double? asDouble(String k) => (j[k] as num?)?.toDouble();
    bool asBool(String k) => ((j[k] as num?)?.toInt() ?? 0) != 0;

    // Current firmware publishes `bitmap` alone and drops the nine named
    // booleans, so they are decoded from the word. Where a station still
    // sends an explicit key, that key wins: it is what the gateway itself
    // concluded, and a disagreement should show the gateway's answer.
    final bmHex = (j['bitmap'] as String?) ?? '0x00000000';
    final bm = asHexOrInt('bitmap') ?? 0;

    final f = <String, bool>{};
    for (final hf in kHealthFlags) {
      f[hf.key] = j.containsKey(hf.key)
          ? asBool(hf.key)
          : (bm >> hf.bit) & 1 == 1;
    }

    return StationHealth(
      at: at,
      stationId: sid,
      ts: (j['TS'] as String?) ?? '',
      bitmapHex: bmHex,
      flags: f,
      resetReason: (j['reset_reason'] as String?) ?? '',
      totalHeap: asInt('total_heap'),
      freeHeap: asInt('free_heap'),
      rssi: asInt('rssi'),
      sdMounted: (j['sd_mounted'] as String?) ?? '',
      pods: asInt('slaves'),
      version: (j['version'] as String?) ?? '',
      podsOnline: _podNums(j['pods_online']),
      podsOffline: _podNums(j['pods_offline']),
      masterFw: asHexOrInt('master_fw'),
      masterReset: asInt('master_reset'),
      masterCrashed: asBool('master_crashed'),
      masterBrownout: asBool('master_brownout'),
      sensorFlags: asHexOrInt('sensor_flags'),
      sensorBlockPresent: j.containsKey('dht11_fitted') ||
                          j.containsKey('water_fitted') ||
                          j.containsKey('smoke_fitted') ||
                          j.containsKey('sensor_flags'),
      climateFitted:
          _fittedFlag(j, 'dht11_fitted', SensorFlags.dht11Fitted),
      waterProbeFitted:
          _fittedFlag(j, 'water_fitted', SensorFlags.waterFitted),
      smokeProbeFitted:
          _fittedFlag(j, 'smoke_fitted', SensorFlags.smokeFitted),
      cabTempC: asDouble('cab_temp_c'),
      cabHumidity: asDouble('cab_humidity'),
      waterRaw: asInt('water_raw'),
      smokeRaw: asInt('smoke_raw'),
      waterAlarm: asBool('water_alarm'),
      smokeAlarm: asBool('smoke_alarm'),
    );
  }

  /// The master block is present only once the gateway has read the STM32's
  /// status registers and they passed their sanity check.
  bool get hasMaster => podsOnline != null;

  /// True when the gateway reports no faults of its own.
  bool get healthy => !flags.values.any((v) => v);

  /// Names of the active gateway faults, ready to list.
  List<String> get activeFaults =>
      kHealthFlags.where((hf) => flags[hf.key] == true).map((hf) => hf.label).toList();

  /// "v1.7" from the BCD word the master reports (263 == 0x0107).
  String get masterVersion {
    final v = masterFw;
    if (v == null) return '-';
    return 'v${(v >> 8) & 0xFF}.${v & 0xFF}';
  }

  /// Pod numbers the MASTER believes are responding. The STM32's own debounced
  /// view, decoded in the parser - see _podNums for the two accepted shapes.
  List<int> get onlinePods  => podsOnline  ?? const [];
  List<int> get offlinePods => podsOffline ?? const [];

  bool get hasClimate    => climateFitted;
  bool get hasWaterProbe => waterProbeFitted;
  bool get hasSmokeProbe => smokeProbeFitted;
  bool get hasAnySensor  => hasClimate || hasWaterProbe || hasSmokeProbe;

  /// Anything here should interrupt the operator, not sit in a list.
  bool get hasUrgentAlarm => waterAlarm || smokeAlarm || masterCrashed;

  @override
  String toString() =>
      'StationHealth($stationId, $bitmapHex, master=${hasMaster ? masterVersion : "-"})';
}

// ══════════════════════════════════════════════════════════════
//  Pod lock state — Pod Locks characteristic (e1ec0002 / e1ec0204)
//  Spec: doc/md/BLE_App_Integration.md §3.5
// ══════════════════════════════════════════════════════════════

class PodLock {
  final int pod;
  final String lock;    // "open" / "close" — the same word the MQTT ACK uses
  final int raw;        // full pod status word; lock is bit 0
  final int relay;      // relay drive register — NOT the lock
  final bool online;
  final bool swapping;  // a swap is in progress: the door was opened on purpose
  final int swapTimeout;

  const PodLock({
    required this.pod,
    required this.lock,
    required this.raw,
    required this.relay,
    required this.online,
    required this.swapping,
    required this.swapTimeout,
  });

  bool get isOpen => lock == 'open';

  /// An open door with no swap behind it is the case worth flagging: nobody
  /// asked for it to be open. With a swap in progress it is simply normal.
  bool get isUnexplainedOpen => isOpen && !swapping;

  static PodLock? fromJson(Map<String, dynamic> j) {
    final p = (j['pod'] as num?)?.toInt();
    if (p == null) return null;
    return PodLock(
      pod: p,
      lock: (j['lock'] as String?) ?? '',
      raw: (j['raw'] as num?)?.toInt() ?? 0,
      relay: (j['relay'] as num?)?.toInt() ?? 0,
      online: ((j['online'] as num?)?.toInt() ?? 0) != 0,
      swapping: ((j['swap'] as num?)?.toInt() ?? 0) != 0,
      swapTimeout: (j['swap_to'] as num?)?.toInt() ?? 0,
    );
  }

  /// Positional form: one array per pod, decoded against the frame's own `fmt`
  /// column list rather than hard-coded indices, so a field appended to the
  /// firmware's `fmt` cannot silently shift the meaning of the others.
  ///
  /// `lock` is a NUMBER here (1 open, 0 close) where the object form sent the
  /// strings "open"/"close"; it is mapped back so isOpen keeps working.
  /// `raw` and `relay` are not in this form at all - they moved to the POD
  /// DETAIL channel - so they read 0, which no lock screen uses.
  static PodLock? fromArray(List<dynamic> row, Map<String, int> col) {
    int? at(String name) {
      final i = col[name];
      if (i == null || i < 0 || i >= row.length) return null;
      return (row[i] as num?)?.toInt();
    }

    final p = at('pod');
    if (p == null) return null;

    final lk = at('lock') ?? 0;
    return PodLock(
      pod: p,
      lock: lk != 0 ? 'open' : 'close',
      raw: at('raw') ?? 0,
      relay: at('relay') ?? 0,
      online: (at('online') ?? 0) != 0,
      swapping: (at('swap') ?? 0) != 0,
      swapTimeout: at('swap_to') ?? 0,
    );
  }

  @override
  String toString() => 'Pod $pod $lock${swapping ? " (swapping)" : ""}';
}

/// Parsed Pod Locks frame: every pod's door in one payload.
class PodLockSet {
  final DateTime at;
  final String stationId;
  final int totalPods;
  final Map<int, PodLock> byPod;

  const PodLockSet({
    required this.at,
    required this.stationId,
    required this.totalPods,
    required this.byPod,
  });

  static PodLockSet? fromJson(Map<String, dynamic> j, DateTime at) {
    final sid = (j['station_id'] as String?)?.trim();
    if (sid == null || sid.isEmpty) return null;

    final list = j['locks'];
    if (list is! List) return null;

    // Column order for the positional form. Absent `fmt` means the old
    // object-per-pod frame, handled by the `e is Map` branch below.
    final col = <String, int>{};
    final fmt = j['fmt'];
    if (fmt is List) {
      for (var i = 0; i < fmt.length; i++) {
        final name = fmt[i];
        if (name is String) col[name] = i;
      }
    }

    final map = <int, PodLock>{};
    for (final e in list) {
      PodLock? pl;
      if (e is Map) {
        pl = PodLock.fromJson(e.cast<String, dynamic>());
      } else if (e is List && col.isNotEmpty) {
        pl = PodLock.fromArray(e, col);
      }
      if (pl != null) map[pl.pod] = pl;
    }

    return PodLockSet(
      at: at,
      stationId: sid,
      totalPods: (j['total_pods'] as num?)?.toInt() ?? map.length,
      byPod: map,
    );
  }

  PodLock? operator [](int pod) => byPod[pod];

  List<int> get openPods =>
      (byPod.values.where((l) => l.isOpen).map((l) => l.pod).toList()..sort());

  /// Doors that are open with no swap explaining it.
  List<int> get unexplainedOpenPods =>
      (byPod.values.where((l) => l.isUnexplainedOpen).map((l) => l.pod).toList()..sort());

  @override
  String toString() => 'PodLockSet($stationId, ${byPod.length} pods, open=$openPods)';
}
