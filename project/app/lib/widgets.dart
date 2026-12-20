import 'dart:math';

import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';

import 'models.dart';

const Color kBg = Color(0xFF0B0F14);
const Color kCard = Color(0xFF121821);
const Color kBorder = Color(0xFF223040);
const Color kMuted = Color(0xFF8B98A7);
const Color kAccent = Color(0xFF2DD4BF);

/// Rounded dark card used everywhere in the app.
class SectionCard extends StatelessWidget {
  final Widget child;
  final EdgeInsetsGeometry padding;
  final VoidCallback? onTap;
  final Color? borderColor;
  const SectionCard({super.key, required this.child, this.padding = const EdgeInsets.all(16), this.onTap, this.borderColor});

  @override
  Widget build(BuildContext context) {
    return Material(
      color: kCard,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(color: borderColor ?? kBorder),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(onTap: onTap, child: Padding(padding: padding, child: child)),
    );
  }
}

class StatusChip extends StatelessWidget {
  final String label;
  final Color color;
  const StatusChip(this.label, this.color, {super.key});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(99),
        border: Border.all(color: color.withValues(alpha: 0.55)),
      ),
      child: Text(label, style: TextStyle(color: color, fontSize: 11, fontWeight: FontWeight.w700, letterSpacing: .3)),
    );
  }
}

/// Glowing circle that shows the RGB status LED colour.
class LedOrb extends StatelessWidget {
  final Color color;
  final bool on;
  final double size;
  const LedOrb(this.color, {super.key, this.on = true, this.size = 56});

  @override
  Widget build(BuildContext context) {
    final c = on ? color : const Color(0xFF2A3340);
    return AnimatedContainer(
      duration: const Duration(milliseconds: 300),
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: RadialGradient(colors: [Color.lerp(c, Colors.white, on ? .45 : .05)!, c]),
        boxShadow: on ? [BoxShadow(color: c.withValues(alpha: .6), blurRadius: size * .45, spreadRadius: size * .04)] : null,
        border: Border.all(color: Colors.white.withValues(alpha: .12)),
      ),
    );
  }
}

/// Small line chart without axes for the dashboard cards.
class Sparkline extends StatelessWidget {
  final List<double> values;
  final Color color;
  const Sparkline(this.values, this.color, {super.key});

  @override
  Widget build(BuildContext context) {
    if (values.length < 2) return const SizedBox.shrink();
    final lo = values.reduce(min), hi = values.reduce(max);
    final pad = (hi - lo) == 0 ? 1.0 : (hi - lo) * .15;
    return LineChart(
      LineChartData(
        minY: lo - pad,
        maxY: hi + pad,
        gridData: const FlGridData(show: false),
        titlesData: const FlTitlesData(show: false),
        borderData: FlBorderData(show: false),
        lineTouchData: const LineTouchData(enabled: false),
        lineBarsData: [
          LineChartBarData(
            spots: [for (var i = 0; i < values.length; i++) FlSpot(i.toDouble(), values[i])],
            isCurved: true,
            curveSmoothness: .25,
            color: color,
            barWidth: 2,
            dotData: const FlDotData(show: false),
            belowBarData: BarAreaData(
              show: true,
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [color.withValues(alpha: .28), color.withValues(alpha: 0)],
              ),
            ),
          ),
        ],
      ),
      duration: Duration.zero,
    );
  }
}

/// Horizontal bar showing the critical / caution / optimal zones and the
/// current value as a marker.
class RangeBar extends StatelessWidget {
  final SensorDef def;
  final int raw;
  const RangeBar(this.def, this.raw, {super.key});

  @override
  Widget build(BuildContext context) {
    final span = (def.max - def.min).toDouble();
    double f(int v) => ((v - def.min) / span).clamp(0.0, 1.0);
    final stops = <(double, double, Color)>[
      (0, f(def.warnLo), kBad),
      (f(def.warnLo), f(def.goodLo), kWarn),
      (f(def.goodLo), f(def.goodHi), kGood),
      (f(def.goodHi), f(def.warnHi), kWarn),
      (f(def.warnHi), 1, kBad),
    ];
    return LayoutBuilder(builder: (context, c) {
      final w = c.maxWidth;
      return SizedBox(
        height: 26,
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            Positioned(
              top: 9,
              left: 0,
              right: 0,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(99),
                child: Row(children: [
                  for (final (a, b, col) in stops)
                    if (b > a) Container(width: (b - a) * w, height: 8, color: col.withValues(alpha: .75)),
                ]),
              ),
            ),
            AnimatedPositioned(
              duration: const Duration(milliseconds: 400),
              curve: Curves.easeOut,
              left: (f(raw) * w - 7).clamp(0.0, w - 14),
              top: 3,
              child: Container(
                width: 14,
                height: 20,
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(5),
                  boxShadow: const [BoxShadow(color: Colors.black54, blurRadius: 6)],
                ),
              ),
            ),
          ],
        ),
      );
    });
  }
}

/// Time-series chart for one sensor with the optimal zone shaded.
class HistoryChart extends StatelessWidget {
  final SensorDef def;
  final List<HistoryPoint> points;
  const HistoryChart({super.key, required this.def, required this.points});

  @override
  Widget build(BuildContext context) {
    if (points.length < 2) {
      return const Center(child: Text('Collecting data…', style: TextStyle(color: kMuted)));
    }
    final t0 = points.first.time.millisecondsSinceEpoch.toDouble();
    final spots = [
      for (final p in points)
        FlSpot((p.time.millisecondsSinceEpoch - t0) / 60000.0, def.value(p.raw[def.key] ?? 0)),
    ];
    final ys = spots.map((s) => s.y);
    double lo = ys.reduce(min), hi = ys.reduce(max);
    if (!def.isMotion) {
      // keep the optimal band in view
      lo = min(lo, def.value(def.goodLo));
      hi = max(hi, def.value(def.goodHi));
    } else {
      lo = 0;
      hi = 1;
    }
    final pad = (hi - lo) == 0 ? 1.0 : (hi - lo) * .1;
    final color = def.isMotion ? kAccent : levelColor(def.classify(points.last.raw[def.key] ?? 0));
    final spanMin = spots.last.x;

    return LineChart(
      LineChartData(
        minY: lo - pad,
        maxY: hi + pad,
        minX: 0,
        maxX: spanMin,
        rangeAnnotations: def.isMotion
            ? const RangeAnnotations()
            : RangeAnnotations(horizontalRangeAnnotations: [
                HorizontalRangeAnnotation(
                  y1: def.value(def.goodLo),
                  y2: def.value(def.goodHi),
                  color: kGood.withValues(alpha: .07),
                ),
              ]),
        gridData: FlGridData(
          drawVerticalLine: false,
          getDrawingHorizontalLine: (_) => const FlLine(color: kBorder, strokeWidth: .6),
        ),
        borderData: FlBorderData(show: false),
        titlesData: FlTitlesData(
          topTitles: const AxisTitles(),
          rightTitles: const AxisTitles(),
          leftTitles: AxisTitles(
            sideTitles: SideTitles(
              showTitles: true,
              reservedSize: 44,
              getTitlesWidget: (v, meta) => v == meta.max || v == meta.min
                  ? const SizedBox.shrink()
                  : Text(def.isMotion ? (v >= .5 ? 'yes' : 'no') : v.toStringAsFixed(def.decimals ? 1 : 0),
                      style: const TextStyle(color: kMuted, fontSize: 10)),
            ),
          ),
          bottomTitles: AxisTitles(
            sideTitles: SideTitles(
              showTitles: true,
              reservedSize: 24,
              interval: max(1, (spanMin / 4).ceilToDouble()),
              getTitlesWidget: (v, meta) {
                final ago = (spanMin - v).round();
                return Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(ago == 0 ? 'now' : '-${ago}m', style: const TextStyle(color: kMuted, fontSize: 10)),
                );
              },
            ),
          ),
        ),
        lineTouchData: LineTouchData(
          touchTooltipData: LineTouchTooltipData(
            getTooltipColor: (_) => const Color(0xFF1C2532),
            getTooltipItems: (spots) => [
              for (final s in spots)
                LineTooltipItem(
                  '${def.isMotion ? (s.y >= .5 ? 'Motion' : 'Clear') : s.y.toStringAsFixed(def.decimals ? 1 : 0)} ${def.unit}',
                  const TextStyle(color: Colors.white, fontWeight: FontWeight.w600),
                ),
            ],
          ),
        ),
        lineBarsData: [
          LineChartBarData(
            spots: spots,
            isCurved: !def.isMotion,
            isStepLineChart: def.isMotion,
            curveSmoothness: .2,
            color: color,
            barWidth: 2.2,
            dotData: const FlDotData(show: false),
            belowBarData: BarAreaData(
              show: true,
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [color.withValues(alpha: .25), color.withValues(alpha: 0)],
              ),
            ),
          ),
        ],
      ),
      duration: Duration.zero,
    );
  }
}

/// Connection pill shown in the app bar.
class ConnectionPill extends StatelessWidget {
  final String label;
  final Color color;
  final bool pulsing;
  const ConnectionPill({super.key, required this.label, required this.color, this.pulsing = false});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: .12),
        borderRadius: BorderRadius.circular(99),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Container(
          width: 8,
          height: 8,
          decoration: BoxDecoration(
            color: color,
            shape: BoxShape.circle,
            boxShadow: pulsing ? [BoxShadow(color: color, blurRadius: 6)] : null,
          ),
        ),
        const SizedBox(width: 6),
        Text(label, style: TextStyle(color: color, fontSize: 12, fontWeight: FontWeight.w600)),
      ]),
    );
  }
}
