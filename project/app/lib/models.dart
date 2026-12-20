import 'package:flutter/material.dart';

/// Status level of a sensor, same rules as the STM32 firmware.
enum Level { good, warn, bad }

const Color kGood = Color(0xFF22C55E);
const Color kWarn = Color(0xFFF59E0B);
const Color kBad = Color(0xFFEF4444);

Color levelColor(Level l) => switch (l) {
      Level.good => kGood,
      Level.warn => kWarn,
      Level.bad => kBad,
    };

/// Classification limits (value * 10): optimal between goodLo..goodHi,
/// caution between warnLo..warnHi, critical outside.
class Thresholds {
  final int warnLo, goodLo, goodHi, warnHi;
  const Thresholds(this.warnLo, this.goodLo, this.goodHi, this.warnHi);

  bool get valid => warnLo <= goodLo && goodLo <= goodHi && goodHi <= warnHi;

  @override
  bool operator ==(Object other) =>
      other is Thresholds && other.warnLo == warnLo && other.goodLo == goodLo && other.goodHi == goodHi && other.warnHi == warnHi;

  @override
  int get hashCode => Object.hash(warnLo, goodLo, goodHi, warnHi);
}

/// One sensor shown in the app. Values arrive as integers * 10
/// (the STM32's `value_tenths`), thresholds use the same unit.
class SensorDef {
  final String key;
  final String name;
  final String unit;
  final IconData icon;
  final bool decimals;
  final bool isMotion;
  final int warnLo, goodLo, goodHi, warnHi;

  /// Range used for the gauge bar, chart axis and threshold sliders (value * 10).
  final int min, max;

  /// Slider step for threshold editing (value * 10).
  final int step;

  /// Position in the STM32 `TH <index> ...` command (motion has none).
  int get index => kSensors.indexWhere((s) => s.key == key);

  const SensorDef({
    required this.key,
    required this.name,
    required this.unit,
    required this.icon,
    this.decimals = false,
    this.isMotion = false,
    this.warnLo = 0,
    this.goodLo = 0,
    this.goodHi = 0,
    this.warnHi = 0,
    this.min = 0,
    this.max = 1,
    this.step = 1,
  });

  Thresholds get thresholds => Thresholds(warnLo, goodLo, goodHi, warnHi);

  SensorDef withThresholds(Thresholds t) => SensorDef(
        key: key, name: name, unit: unit, icon: icon, decimals: decimals, isMotion: isMotion,
        warnLo: t.warnLo, goodLo: t.goodLo, goodHi: t.goodHi, warnHi: t.warnHi,
        min: min, max: max, step: step,
      );

  Level classify(int raw) {
    if (isMotion) return Level.good;
    if (raw >= goodLo && raw <= goodHi) return Level.good;
    if (raw >= warnLo && raw <= warnHi) return Level.warn;
    return Level.bad;
  }

  String statusLabel(int raw) {
    if (isMotion) return raw != 0 ? 'Detected' : 'Clear';
    return switch (classify(raw)) {
      Level.good => 'Optimal',
      Level.warn => 'Caution',
      Level.bad => 'Critical',
    };
  }

  double value(int raw) => raw / 10.0;

  String format(int raw) {
    if (isMotion) return raw != 0 ? 'Motion' : 'None';
    return decimals ? value(raw).toStringAsFixed(1) : value(raw).toStringAsFixed(0);
  }
}

/// Same order and default thresholds as `sensor_pages()` in the STM32 firmware.
/// The live thresholds come from the device (see [DeviceState.sensors]).
const List<SensorDef> kSensors = [
  SensorDef(
      key: 't', name: 'Temperature', unit: '°C', icon: Icons.thermostat_rounded,
      decimals: true, warnLo: 120, goodLo: 180, goodHi: 260, warnHi: 320, min: 0, max: 450, step: 5),
  SensorDef(
      key: 'h', name: 'Humidity', unit: '%', icon: Icons.water_drop_rounded,
      decimals: true, warnLo: 200, goodLo: 300, goodHi: 600, warnHi: 700, min: 0, max: 1000, step: 10),
  SensorDef(
      key: 'l', name: 'Light', unit: 'lux', icon: Icons.light_mode_rounded,
      warnLo: 0, goodLo: 0, goodHi: 5000, warnHi: 10000, min: 0, max: 12000, step: 100),
  SensorDef(
      key: 'a', name: 'Air quality', unit: 'ppm', icon: Icons.air_rounded,
      warnLo: 0, goodLo: 0, goodHi: 4000, warnHi: 6000, min: 0, max: 10000, step: 100),
  SensorDef(
      key: 'p', name: 'Pressure', unit: 'hPa', icon: Icons.speed_rounded,
      warnLo: 9500, goodLo: 9800, goodHi: 10400, warnHi: 10700, min: 9400, max: 10800, step: 10),
  SensorDef(
      key: 'm', name: 'Motion', unit: '', icon: Icons.directions_walk_rounded,
      isMotion: true, min: 0, max: 1),
];

/// Everything the device reports in one `state` message.
class DeviceState {
  final Map<String, int> raw;
  final bool valid;
  final bool stale;
  final int clients;
  final List<String> users;

  /// Live thresholds per sensor (index 0..4), null until the device sent them.
  final List<Thresholds>? thresholds;

  const DeviceState({
    required this.raw,
    required this.valid,
    required this.stale,
    required this.clients,
    required this.users,
    this.thresholds,
  });

  static const empty =
      DeviceState(raw: {}, valid: false, stale: true, clients: 0, users: []);

  factory DeviceState.fromJson(Map<String, dynamic> j) {
    final raw = <String, int>{};
    j.forEach((k, v) {
      if (v is num) raw[k] = v.toInt();
    });
    List<Thresholds>? th;
    final list = j['th'];
    if (j['th_ok'] == true && list is List && list.length == 5) {
      th = [
        for (final e in list)
          Thresholds((e[0] as num).toInt(), (e[1] as num).toInt(), (e[2] as num).toInt(), (e[3] as num).toInt()),
      ];
    }
    return DeviceState(
      raw: raw,
      valid: j['valid'] == true,
      stale: j['stale'] == true,
      clients: (j['clients'] as num?)?.toInt() ?? 0,
      users: ((j['users'] as List?) ?? []).map((e) => '$e').toList(),
      thresholds: th,
    );
  }

  int get(String k) => raw[k] ?? 0;

  /// Sensor definitions with the device's live thresholds applied.
  List<SensorDef> get sensors => [
        for (var i = 0; i < kSensors.length; i++)
          thresholds != null && i < thresholds!.length ? kSensors[i].withThresholds(thresholds![i]) : kSensors[i],
      ];

  SensorDef sensor(String key) => sensors.firstWhere((s) => s.key == key);

  /// Overall status = colour of the RGB LED (worst reading).
  Level get overall {
    var worst = Level.good;
    for (final s in sensors) {
      final l = s.classify(get(s.key));
      if (l.index > worst.index) worst = l;
    }
    return worst;
  }
}

class HistoryPoint {
  final DateTime time;
  final Map<String, int> raw;
  const HistoryPoint(this.time, this.raw);
}

class ActivityEvent {
  final String kind; // join, leave, cmd, link, alert
  final String user;
  final String text;
  final DateTime time;
  const ActivityEvent(this.kind, this.user, this.text, this.time);

  IconData get icon => switch (kind) {
        'join' => Icons.login_rounded,
        'leave' => Icons.logout_rounded,
        'cmd' => Icons.tune_rounded,
        'link' => Icons.cable_rounded,
        'alert' => Icons.warning_amber_rounded,
        _ => Icons.info_outline_rounded,
      };

  /// Human readable description of a raw command / event.
  String get description {
    if (kind == 'join') return '$user joined';
    if (kind == 'leave') return '$user left';
    if (kind == 'link') return 'STM32 · $text';
    if (kind != 'cmd') return text;
    final p = text.split(' ');
    String what = text;
    if (p.length == 6 && p[0] == 'TH') {
      final i = int.tryParse(p[1]) ?? -1;
      final v = p.skip(2).map(int.tryParse).toList();
      if (i >= 0 && i < kSensors.length - 1 && !v.contains(null)) {
        final d = kSensors[i];
        what = 'set ${d.name} optimal ${d.format(v[1]!)}–${d.format(v[2]!)} ${d.unit}, '
            'caution ${d.format(v[0]!)}–${d.format(v[3]!)} ${d.unit}';
      }
    }
    return '$user $what';
  }
}

String timeAgo(DateTime t) {
  final d = DateTime.now().difference(t);
  if (d.inSeconds < 10) return 'just now';
  if (d.inMinutes < 1) return '${d.inSeconds}s ago';
  if (d.inHours < 1) return '${d.inMinutes} min ago';
  return '${d.inHours} h ago';
}
