import 'package:flutter/material.dart';

import '../device_service.dart';
import '../models.dart';
import '../widgets.dart';
import 'sensor_detail_page.dart';

class DashboardPage extends StatelessWidget {
  final DeviceService svc;
  const DashboardPage({super.key, required this.svc});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: svc,
      builder: (context, _) {
        final s = svc.state;
        if (!s.valid) return _Waiting(svc: svc);
        return RefreshIndicator(
          onRefresh: svc.fetchHistory,
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
            children: [
              _SummaryCard(state: s),
              const SizedBox(height: 16),
              const Padding(
                padding: EdgeInsets.only(left: 4, bottom: 10),
                child: Text('SENSORS', style: TextStyle(color: kMuted, fontSize: 12, letterSpacing: 1.2, fontWeight: FontWeight.w600)),
              ),
              GridView.count(
                crossAxisCount: MediaQuery.of(context).size.width > 700 ? 3 : 2,
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                mainAxisSpacing: 12,
                crossAxisSpacing: 12,
                childAspectRatio: .95,
                children: [
                  for (final d in s.sensors)
                    _SensorCard(
                      def: d,
                      raw: s.get(d.key),
                      spark: [
                        for (final p in svc.history.length > 40 ? svc.history.sublist(svc.history.length - 40) : svc.history)
                          d.value(p.raw[d.key] ?? 0)
                      ],
                      onTap: () => Navigator.push(
                        context,
                        MaterialPageRoute(builder: (_) => SensorDetailPage(svc: svc, def: d)),
                      ),
                    ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }
}

class _Waiting extends StatelessWidget {
  final DeviceService svc;
  const _Waiting({required this.svc});

  @override
  Widget build(BuildContext context) {
    final connecting = svc.status == ConnStatus.connecting;
    final connected = svc.status == ConnStatus.connected;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Icon(connected ? Icons.hourglass_top_rounded : Icons.wifi_find_rounded, size: 64, color: kAccent),
          const SizedBox(height: 16),
          Text(
            connected ? 'Waiting for the STM32…' : connecting ? 'Connecting to ${svc.host}…' : 'Not connected',
            style: Theme.of(context).textTheme.titleLarge,
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 8),
          Text(
            svc.lastError ??
                (connected
                    ? 'The gateway is online but no sensor data has arrived yet. Check the UART wires.'
                    : 'Join the "HomeEnv" Wi-Fi network, or turn on demo mode in Settings.'),
            textAlign: TextAlign.center,
            style: const TextStyle(color: kMuted),
          ),
          const SizedBox(height: 20),
          if (!connecting) FilledButton.icon(onPressed: svc.connect, icon: const Icon(Icons.refresh_rounded), label: const Text('Retry')),
          if (connecting) const CircularProgressIndicator(),
        ]),
      ),
    );
  }
}

class _SummaryCard extends StatelessWidget {
  final DeviceState state;
  const _SummaryCard({required this.state});

  @override
  Widget build(BuildContext context) {
    final level = state.overall;
    final bad = state.sensors.where((d) => d.classify(state.get(d.key)) == Level.bad).map((d) => d.name).toList();
    final warn = state.sensors.where((d) => d.classify(state.get(d.key)) == Level.warn).map((d) => d.name).toList();
    final (title, subtitle, icon) = switch (level) {
      Level.good => ('All good', 'Every reading is in its optimal range', Icons.verified_rounded),
      Level.warn => ('Needs attention', '${warn.join(', ')} outside optimal range', Icons.error_outline_rounded),
      Level.bad => ('Critical', '${bad.join(', ')} at a critical level', Icons.report_rounded),
    };
    final c = levelColor(level);
    final ledLabel = switch (level) {
      Level.good => 'Green',
      Level.warn => 'Orange',
      Level.bad => 'Red',
    };

    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(22),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [c.withValues(alpha: .22), kCard],
        ),
        border: Border.all(color: c.withValues(alpha: .35)),
      ),
      padding: const EdgeInsets.all(18),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(icon, color: c, size: 34),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w700)),
              const SizedBox(height: 2),
              Text(subtitle, style: const TextStyle(color: kMuted, fontSize: 13)),
            ]),
          ),
        ]),
        const SizedBox(height: 16),
        Row(children: [
          LedOrb(c, size: 30),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('Status LED on the device', style: TextStyle(color: kMuted, fontSize: 12)),
              Text(ledLabel, style: const TextStyle(fontWeight: FontWeight.w600)),
            ]),
          ),
          StatusChip(state.thresholds == null ? 'DEFAULT LIMITS' : 'LIVE LIMITS', kMuted),
        ]),
        if (state.stale) ...[
          const SizedBox(height: 12),
          const Row(children: [
            Icon(Icons.warning_amber_rounded, color: kWarn, size: 18),
            SizedBox(width: 6),
            Text('No fresh data from the STM32', style: TextStyle(color: kWarn)),
          ]),
        ],
      ]),
    );
  }
}

class _SensorCard extends StatelessWidget {
  final SensorDef def;
  final int raw;
  final List<double> spark;
  final VoidCallback onTap;
  const _SensorCard({required this.def, required this.raw, required this.spark, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final level = def.classify(raw);
    final c = def.isMotion ? (raw != 0 ? kAccent : kMuted) : levelColor(level);
    return SectionCard(
      onTap: onTap,
      padding: const EdgeInsets.fromLTRB(14, 14, 14, 0),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Container(
            padding: const EdgeInsets.all(7),
            decoration: BoxDecoration(color: c.withValues(alpha: .14), borderRadius: BorderRadius.circular(10)),
            child: Icon(def.icon, color: c, size: 18),
          ),
          const Spacer(),
          StatusChip(def.statusLabel(raw).toUpperCase(), c),
        ]),
        const SizedBox(height: 12),
        Text(def.name, style: const TextStyle(color: kMuted, fontSize: 13)),
        const SizedBox(height: 2),
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Text.rich(TextSpan(children: [
            TextSpan(text: def.format(raw), style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w700)),
            if (def.unit.isNotEmpty)
              TextSpan(text: ' ${def.unit}', style: const TextStyle(fontSize: 14, color: kMuted, fontWeight: FontWeight.w500)),
          ])),
        ),
        Expanded(child: Padding(padding: const EdgeInsets.only(top: 6), child: Sparkline(spark, c))),
      ]),
    );
  }
}
