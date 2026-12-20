import 'dart:math';

import 'package:flutter/material.dart';

import '../device_service.dart';
import '../models.dart';
import '../widgets.dart';

/// Shared by the detail page and the History tab.
const kRanges = <(String, Duration)>[
  ('5 min', Duration(minutes: 5)),
  ('15 min', Duration(minutes: 15)),
  ('1 hour', Duration(hours: 1)),
];

List<HistoryPoint> pointsIn(List<HistoryPoint> all, Duration range) {
  final from = DateTime.now().subtract(range);
  return all.where((p) => p.time.isAfter(from)).toList();
}

class SensorDetailPage extends StatefulWidget {
  final DeviceService svc;
  final SensorDef def;
  const SensorDetailPage({super.key, required this.svc, required this.def});

  @override
  State<SensorDetailPage> createState() => _SensorDetailPageState();
}

class _SensorDetailPageState extends State<SensorDetailPage> {
  int range = 1;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(widget.def.name)),
      body: ListenableBuilder(
        listenable: widget.svc,
        builder: (context, _) {
          // live thresholds from the device
          final d = widget.svc.state.sensor(widget.def.key);
          final raw = widget.svc.state.get(d.key);
          final level = d.classify(raw);
          final c = d.isMotion ? kAccent : levelColor(level);
          final pts = pointsIn(widget.svc.history, kRanges[range].$2);
          return ListView(padding: const EdgeInsets.all(16), children: [
            SectionCard(
              padding: const EdgeInsets.all(20),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  Icon(d.icon, color: c, size: 28),
                  const Spacer(),
                  StatusChip(d.statusLabel(raw).toUpperCase(), c),
                ]),
                const SizedBox(height: 12),
                Text.rich(TextSpan(children: [
                  TextSpan(text: d.format(raw), style: const TextStyle(fontSize: 52, fontWeight: FontWeight.w800, height: 1)),
                  if (d.unit.isNotEmpty) TextSpan(text: ' ${d.unit}', style: const TextStyle(fontSize: 20, color: kMuted)),
                ])),
                if (!d.isMotion) ...[
                  const SizedBox(height: 20),
                  RangeBar(d, raw),
                  const SizedBox(height: 6),
                  Text(
                    'Optimal ${d.format(d.goodLo)}–${d.format(d.goodHi)} ${d.unit}  ·  '
                    'Caution up to ${d.format(d.warnHi)} ${d.unit}',
                    style: const TextStyle(color: kMuted, fontSize: 12),
                  ),
                ],
              ]),
            ),
            const SizedBox(height: 16),
            SegmentedButton<int>(
              segments: [for (var i = 0; i < kRanges.length; i++) ButtonSegment(value: i, label: Text(kRanges[i].$1))],
              selected: {range},
              showSelectedIcon: false,
              onSelectionChanged: (s) => setState(() => range = s.first),
            ),
            const SizedBox(height: 12),
            SectionCard(
              padding: const EdgeInsets.fromLTRB(8, 20, 16, 8),
              child: SizedBox(height: 240, child: HistoryChart(def: d, points: pts)),
            ),
            const SizedBox(height: 12),
            StatsRow(def: d, points: pts),
          ]);
        },
      ),
    );
  }
}

class StatsRow extends StatelessWidget {
  final SensorDef def;
  final List<HistoryPoint> points;
  const StatsRow({super.key, required this.def, required this.points});

  @override
  Widget build(BuildContext context) {
    final vals = [for (final p in points) p.raw[def.key] ?? 0];
    Widget tile(String label, String value) => Expanded(
          child: SectionCard(
            padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 12),
            child: Column(children: [
              Text(label, style: const TextStyle(color: kMuted, fontSize: 12)),
              const SizedBox(height: 4),
              Text(value, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
            ]),
          ),
        );
    if (vals.isEmpty) return const SizedBox.shrink();
    if (def.isMotion) {
      final count = vals.where((v) => v != 0).length;
      final pct = (count * 100 / vals.length).round();
      return Row(children: [
        tile('Samples with motion', '$count'),
        const SizedBox(width: 10),
        tile('Activity', '$pct %'),
      ]);
    }
    final avg = vals.reduce((a, b) => a + b) ~/ vals.length;
    return Row(children: [
      tile('Min', def.format(vals.reduce(min))),
      const SizedBox(width: 10),
      tile('Average', def.format(avg)),
      const SizedBox(width: 10),
      tile('Max', def.format(vals.reduce(max))),
    ]);
  }
}
