import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

/// Validated categorical palette (8 slots, fixed order, light + dark steps).
/// Slots are assigned in order and never cycled: anything past slot 8 falls
/// back to a neutral grey. Light-mode slots 2–4 sit below 3:1 on white, so
/// every coloured mark here also carries a visible text label.
class VizPalette {
  static const _light = [
    0xFF257DE0, // blue
    0xFFF47230, // orange
    0xFF00B894, // aqua
    0xFFF2A600, // yellow
    0xFFEE7FAC, // magenta
    0xFF008A17, // green
    0xFF6A4CE2, // violet
    0xFFEC4647, // red
  ];
  static const _dark = [
    0xFF338CED,
    0xFFE76624,
    0xFF00A888,
    0xFFD28E05,
    0xFFE24D8B,
    0xFF0AAC23,
    0xFF9887EF,
    0xFFEB6263,
  ];

  static Color slot(BuildContext context, int index) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    if (index < 0 || index >= _light.length) {
      return dark ? const Color(0xFF9C9C9C) : const Color(0xFF666666);
    }
    return Color((dark ? _dark : _light)[index]);
  }
}

final _intFmt = NumberFormat('#,##0');
final _decFmt = NumberFormat('#,##0.00');

/// 1234 → "1,234"; 12.5 → "12.50".
String formatNumber(num value) =>
    value == value.roundToDouble() ? _intFmt.format(value) : _decFmt.format(value);

/// A headline number on a tinted card with a coloured edge. The value and
/// label use text colours; the colour itself only marks identity.
class KpiTile extends StatelessWidget {
  const KpiTile({
    super.key,
    required this.label,
    required this.value,
    required this.color,
    required this.icon,
    this.caption,
  });

  final String label;
  final String value;
  final Color color;
  final IconData icon;
  final String? caption;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    return Container(
      constraints: const BoxConstraints(minWidth: 190, maxWidth: 260),
      decoration: BoxDecoration(
        color: Color.alphaBlend(color.withValues(alpha: 0.10), scheme.surface),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      clipBehavior: Clip.antiAlias,
      child: IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(width: 5, color: color),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 12, 14, 12),
                child: Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: color.withValues(alpha: 0.18),
                        shape: BoxShape.circle,
                      ),
                      child: Icon(icon, size: 20, color: color),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(value,
                              style: text.headlineSmall?.copyWith(
                                  fontWeight: FontWeight.w700, color: scheme.onSurface)),
                          Text(label,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
                          if (caption != null)
                            Text(caption!,
                                style: text.labelSmall?.copyWith(color: scheme.onSurfaceVariant)),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class BarDatum {
  const BarDatum(this.label, this.value);
  final String label;
  final double value;
}

/// Single-series bar chart: one colour for every bar (it is one measure), a
/// value label on each bar, and a tooltip on hover. Horizontal for categories,
/// vertical (in data order) for time series.
class ReportBarChart extends StatelessWidget {
  const ReportBarChart({
    super.key,
    required this.data,
    required this.color,
    this.vertical = false,
    this.valueSuffix = '',
  });

  final List<BarDatum> data;
  final Color color;
  final bool vertical;
  final String valueSuffix;

  @override
  Widget build(BuildContext context) {
    if (data.isEmpty) return const SizedBox.shrink();
    final maxV = data.map((d) => d.value).fold<double>(0, (a, b) => b > a ? b : a);
    return vertical ? _vertical(context, maxV) : _horizontal(context, maxV);
  }

  Widget _horizontal(BuildContext context, double maxV) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    return Column(
      children: [
        for (final d in data)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 3),
            child: Tooltip(
              message: '${d.label}: ${formatNumber(d.value)}$valueSuffix',
              waitDuration: const Duration(milliseconds: 150),
              child: Row(
                children: [
                  SizedBox(
                    width: 170,
                    child: Text(d.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: text.bodySmall?.copyWith(color: scheme.onSurface)),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: LayoutBuilder(
                      builder: (context, c) {
                        final w = maxV <= 0 ? 0.0 : c.maxWidth * (d.value / maxV);
                        return Stack(
                          children: [
                            Container(
                              height: 20,
                              decoration: BoxDecoration(
                                color: scheme.surfaceContainerHighest.withValues(alpha: 0.6),
                                borderRadius: BorderRadius.circular(4),
                              ),
                            ),
                            Container(
                              height: 20,
                              width: w.clamp(d.value > 0 ? 3.0 : 0.0, c.maxWidth),
                              decoration: BoxDecoration(
                                color: color,
                                // Rounded only at the data end; square at the baseline.
                                borderRadius: const BorderRadius.horizontal(right: Radius.circular(4)),
                              ),
                            ),
                          ],
                        );
                      },
                    ),
                  ),
                  SizedBox(
                    width: 84,
                    child: Text('${formatNumber(d.value)}$valueSuffix',
                        textAlign: TextAlign.right,
                        style: text.labelMedium?.copyWith(
                            fontWeight: FontWeight.w600, color: scheme.onSurface)),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }

  Widget _vertical(BuildContext context, double maxV) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    const plotH = 180.0;
    return SizedBox(
      height: plotH + 44,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          for (final d in data)
            Expanded(
              child: Tooltip(
                message: '${d.label}: ${formatNumber(d.value)}$valueSuffix',
                waitDuration: const Duration(milliseconds: 150),
                child: Padding(
                  // 2px surface gap between neighbouring bars.
                  padding: const EdgeInsets.symmetric(horizontal: 1),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      Text(formatNumber(d.value),
                          style: text.labelSmall?.copyWith(color: scheme.onSurface)),
                      const SizedBox(height: 2),
                      Container(
                        height: maxV <= 0 ? 2 : (plotH * (d.value / maxV)).clamp(2.0, plotH),
                        margin: const EdgeInsets.symmetric(horizontal: 4),
                        decoration: BoxDecoration(
                          color: color,
                          borderRadius: const BorderRadius.vertical(top: Radius.circular(4)),
                        ),
                      ),
                      Container(height: 1, color: scheme.outlineVariant),
                      const SizedBox(height: 4),
                      Text(d.label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: text.labelSmall?.copyWith(color: scheme.onSurfaceVariant)),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
