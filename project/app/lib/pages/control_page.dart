import 'package:flutter/material.dart';

import '../device_service.dart';
import '../models.dart';
import '../widgets.dart';

/// App -> device control: the limits that decide green / orange / red.
/// The STM32 applies them to the RGB LED and the touchscreen, and every
/// connected client sees the change.
class ControlPage extends StatefulWidget {
  final DeviceService svc;
  const ControlPage({super.key, required this.svc});

  @override
  State<ControlPage> createState() => _ControlPageState();
}

class _ControlPageState extends State<ControlPage> {
  /// Local edits per sensor key, until applied and confirmed by the device.
  final Map<String, Thresholds> drafts = {};

  DeviceService get svc => widget.svc;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: svc,
      builder: (context, _) {
        final s = svc.state;
        final enabled = svc.canControl && s.thresholds != null;
        final level = s.overall;
        return ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 24), children: [
          SectionCard(
            padding: const EdgeInsets.all(18),
            child: Row(children: [
              LedOrb(levelColor(level), on: s.valid, size: 52),
              const SizedBox(width: 16),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  const Text('RGB status LED', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
                  const SizedBox(height: 4),
                  Text(
                    'Shows the worst reading: green optimal, orange caution, red critical. '
                    'Change the limits below to decide when it switches.',
                    style: const TextStyle(color: kMuted, fontSize: 13),
                  ),
                ]),
              ),
            ]),
          ),
          if (!enabled)
            const Padding(
              padding: EdgeInsets.only(top: 12),
              child: Text('Connect to the device to change the limits.', style: TextStyle(color: kWarn)),
            ),
          const SizedBox(height: 16),
          const Padding(
            padding: EdgeInsets.only(left: 4, bottom: 10),
            child: Text('LIMITS', style: TextStyle(color: kMuted, fontSize: 12, letterSpacing: 1.2, fontWeight: FontWeight.w600)),
          ),
          for (final d in s.sensors.where((d) => !d.isMotion)) ...[
            _ThresholdCard(
              def: d,
              raw: s.get(d.key),
              live: d.thresholds,
              draft: drafts[d.key],
              enabled: enabled,
              onChanged: (t) => setState(() => drafts[d.key] = t),
              onApply: (t) {
                svc.setThresholds(d, t);
                _clearWhenConfirmed(d.key, t);
              },
              onReset: () => setState(() => drafts[d.key] = kSensors[d.index].thresholds),
            ),
            const SizedBox(height: 12),
          ],
        ]);
      },
    );
  }

  /// Drop the draft once the device reports the same limits (or after 4 s).
  void _clearWhenConfirmed(String key, Thresholds t) {
    Future.delayed(const Duration(seconds: 4), () {
      if (mounted) setState(() => drafts.remove(key));
    });
    void check() {
      final s = svc.state;
      if (s.thresholds != null && s.sensor(key).thresholds == t) {
        svc.removeListener(check);
        if (mounted) setState(() => drafts.remove(key));
      }
    }

    svc.addListener(check);
    Future.delayed(const Duration(seconds: 5), () => svc.removeListener(check));
  }
}

class _ThresholdCard extends StatelessWidget {
  final SensorDef def;
  final int raw;
  final Thresholds live;
  final Thresholds? draft;
  final bool enabled;
  final ValueChanged<Thresholds> onChanged;
  final ValueChanged<Thresholds> onApply;
  final VoidCallback onReset;

  const _ThresholdCard({
    required this.def,
    required this.raw,
    required this.live,
    required this.draft,
    required this.enabled,
    required this.onChanged,
    required this.onApply,
    required this.onReset,
  });

  int _snap(double v) => ((v / def.step).round() * def.step).clamp(def.min, def.max);

  @override
  Widget build(BuildContext context) {
    final t = draft ?? live;
    final preview = def.withThresholds(t);
    final level = preview.classify(raw);
    final c = levelColor(level);
    final dirty = draft != null && draft != live;
    final divisions = ((def.max - def.min) / def.step).round();
    String f(int v) => '${def.format(v)} ${def.unit}';

    return SectionCard(
      borderColor: dirty ? kAccent.withValues(alpha: .6) : null,
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(color: c.withValues(alpha: .14), borderRadius: BorderRadius.circular(10)),
            child: Icon(def.icon, color: c, size: 20),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(def.name, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
              Text('Now ${f(raw)}', style: const TextStyle(color: kMuted, fontSize: 12)),
            ]),
          ),
          StatusChip(preview.statusLabel(raw).toUpperCase(), c),
        ]),
        const SizedBox(height: 14),
        RangeBar(preview, raw),
        const SizedBox(height: 8),
        _label('Optimal', '${f(t.goodLo)} – ${f(t.goodHi)}', kGood),
        SliderTheme(
          data: SliderTheme.of(context).copyWith(activeTrackColor: kGood, thumbColor: kGood),
          child: RangeSlider(
            min: def.min.toDouble(),
            max: def.max.toDouble(),
            divisions: divisions,
            values: RangeValues(t.goodLo.toDouble(), t.goodHi.toDouble()),
            onChanged: !enabled
                ? null
                : (r) {
                    final gl = _snap(r.start), gh = _snap(r.end);
                    // caution range must contain the optimal range
                    onChanged(Thresholds(t.warnLo < gl ? t.warnLo : gl, gl, gh, t.warnHi > gh ? t.warnHi : gh));
                  },
          ),
        ),
        _label('Caution', '${f(t.warnLo)} – ${f(t.warnHi)}', kWarn),
        SliderTheme(
          data: SliderTheme.of(context).copyWith(activeTrackColor: kWarn, thumbColor: kWarn),
          child: RangeSlider(
            min: def.min.toDouble(),
            max: def.max.toDouble(),
            divisions: divisions,
            values: RangeValues(t.warnLo.toDouble(), t.warnHi.toDouble()),
            onChanged: !enabled
                ? null
                : (r) {
                    final wl = _snap(r.start), wh = _snap(r.end);
                    onChanged(Thresholds(wl > t.goodLo ? t.goodLo : wl, t.goodLo, t.goodHi, wh < t.goodHi ? t.goodHi : wh));
                  },
          ),
        ),
        const Text('Outside the caution range the reading is critical (red).',
            style: TextStyle(color: kMuted, fontSize: 12)),
        const SizedBox(height: 10),
        Row(children: [
          TextButton.icon(
            onPressed: enabled ? onReset : null,
            icon: const Icon(Icons.restart_alt_rounded, size: 18),
            label: const Text('Defaults'),
          ),
          const Spacer(),
          FilledButton.icon(
            onPressed: enabled && dirty ? () => onApply(t) : null,
            icon: const Icon(Icons.send_rounded, size: 18),
            label: const Text('Apply'),
          ),
        ]),
      ]),
    );
  }

  Widget _label(String name, String value, Color c) => Padding(
        padding: const EdgeInsets.only(top: 6, left: 4, right: 4),
        child: Row(children: [
          Container(width: 8, height: 8, decoration: BoxDecoration(color: c, shape: BoxShape.circle)),
          const SizedBox(width: 6),
          Text(name, style: const TextStyle(color: kMuted, fontSize: 13)),
          const Spacer(),
          Text(value, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
        ]),
      );
}
