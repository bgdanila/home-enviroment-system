import 'package:flutter/material.dart';

import '../device_service.dart';
import '../models.dart';
import '../widgets.dart';
import 'sensor_detail_page.dart';

class HistoryPage extends StatefulWidget {
  final DeviceService svc;
  const HistoryPage({super.key, required this.svc});

  @override
  State<HistoryPage> createState() => _HistoryPageState();
}

class _HistoryPageState extends State<HistoryPage> {
  int sensor = 0;
  int range = 2;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.svc,
      builder: (context, _) {
        final d = widget.svc.state.sensors[sensor];
        final pts = pointsIn(widget.svc.history, kRanges[range].$2);
        return ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 24), children: [
          SizedBox(
            height: 40,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: kSensors.length,
              separatorBuilder: (_, _) => const SizedBox(width: 8),
              itemBuilder: (_, i) => ChoiceChip(
                avatar: Icon(kSensors[i].icon, size: 18),
                label: Text(kSensors[i].name),
                selected: sensor == i,
                showCheckmark: false,
                onSelected: (_) => setState(() => sensor = i),
              ),
            ),
          ),
          const SizedBox(height: 12),
          SegmentedButton<int>(
            segments: [for (var i = 0; i < kRanges.length; i++) ButtonSegment(value: i, label: Text(kRanges[i].$1))],
            selected: {range},
            showSelectedIcon: false,
            onSelectionChanged: (s) => setState(() => range = s.first),
          ),
          const SizedBox(height: 12),
          SectionCard(
            padding: const EdgeInsets.fromLTRB(8, 16, 16, 8),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Padding(
                padding: const EdgeInsets.only(left: 12, bottom: 12),
                child: Text('${d.name}${d.unit.isEmpty ? '' : ' (${d.unit})'}',
                    style: const TextStyle(fontWeight: FontWeight.w600)),
              ),
              SizedBox(height: 280, child: HistoryChart(def: d, points: pts)),
            ]),
          ),
          const SizedBox(height: 12),
          StatsRow(def: d, points: pts),
          const SizedBox(height: 12),
          Text(
            '${pts.length} samples · stored on the gateway (1 h, every 10 s) and extended live by the app',
            textAlign: TextAlign.center,
            style: const TextStyle(color: kMuted, fontSize: 12),
          ),
        ]);
      },
    );
  }
}
