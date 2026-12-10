import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher_string.dart';
import '../core/theme.dart';
import '../providers/providers.dart';
import '../widgets/report_visuals.dart';

final _reportsListProvider = FutureProvider<List<Map<String, dynamic>>>((ref) async {
  ref.watch(authProvider);
  final data = await ref.read(apiProvider).get('/api/reports');
  return (data as List).cast<Map<String, dynamic>>();
});

final _reportDataProvider =
    FutureProvider.family<Map<String, dynamic>, String>((ref, key) async {
  final data = await ref.read(apiProvider).get('/api/reports/$key', query: {'format': 'json'});
  return data as Map<String, dynamic>;
});

/// An icon per report key so the selector reads at a glance.
IconData _reportIcon(String key) => switch (key) {
      'monthly-repairs' => Icons.calendar_month,
      'vendor-performance' => Icons.storefront_outlined,
      'department-usage' => Icons.apartment_outlined,
      'average-repair-time' => Icons.timer_outlined,
      'consumables-cost' => Icons.water_drop_outlined,
      'common-issues' => Icons.report_problem_outlined,
      'most-repaired-printers' => Icons.build_outlined,
      'printer-activity' => Icons.print_outlined,
      'tickets-by-officer' => Icons.badge_outlined,
      'user-completion' => Icons.task_alt,
      'approvals-by-department' => Icons.approval_outlined,
      'owned-vs-leased' => Icons.compare_arrows,
      _ => Icons.bar_chart,
    };

/// Accent per report family (decoration for the selector and header only;
/// chart marks take their colour from the measure they plot).
int _reportSlot(String key) => switch (key) {
      'monthly-repairs' || 'owned-vs-leased' => 0, // blue · volume
      'average-repair-time' => 1, // orange · time
      'department-usage' || 'approvals-by-department' => 2, // aqua · departments
      'consumables-cost' => 3, // yellow · money
      'tickets-by-officer' || 'user-completion' => 4, // magenta · people
      'most-repaired-printers' || 'printer-activity' => 5, // green · printers
      'vendor-performance' => 6, // violet · vendors
      'common-issues' => 7, // red · problems
      _ => 0,
    };

class ReportsScreen extends ConsumerStatefulWidget {
  const ReportsScreen({super.key});

  @override
  ConsumerState<ReportsScreen> createState() => _ReportsScreenState();
}

class _ReportsScreenState extends ConsumerState<ReportsScreen> {
  String? _selected;

  @override
  Widget build(BuildContext context) {
    final reports = ref.watch(_reportsListProvider);

    return Padding(
      padding: const EdgeInsets.all(16),
      child: reports.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => Center(child: Text('$e')),
        data: (items) {
          _selected ??= items.isEmpty ? null : items.first['key'] as String;
          final selectedTitle = items.firstWhere((r) => r['key'] == _selected,
              orElse: () => <String, dynamic>{})['title'];
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _ReportsBanner(
                title: '${selectedTitle ?? 'Reports'}',
                icon: _selected == null ? Icons.bar_chart : _reportIcon(_selected!),
                count: items.length,
                actions: [
                  // One-click pack of every report (a styled workbook or charted
                  // PDF assembled server-side).
                  MenuAnchor(
                    builder: (context, controller, _) => OutlinedButton.icon(
                      style: _bannerButtonStyle(context, outlined: true),
                      icon: const Icon(Icons.library_books_outlined),
                      label: const Text('Export all'),
                      onPressed: () =>
                          controller.isOpen ? controller.close() : controller.open(),
                    ),
                    menuChildren: [
                      for (final f in ['xlsx', 'pdf'])
                        MenuItemButton(
                          leadingIcon: Icon(
                              f == 'xlsx' ? Icons.table_chart_outlined : Icons.picture_as_pdf_outlined,
                              size: 18),
                          child: Text('All reports · ${f.toUpperCase()}'),
                          onPressed: () => launchUrlString(ref
                              .read(apiProvider)
                              .downloadUrl('/api/reports/all?format=$f')),
                        ),
                    ],
                  ),
                  if (_selected != null)
                    MenuAnchor(
                      builder: (context, controller, _) => FilledButton.icon(
                        style: _bannerButtonStyle(context, outlined: false),
                        icon: const Icon(Icons.download),
                        label: const Text('Export report'),
                        onPressed: () =>
                            controller.isOpen ? controller.close() : controller.open(),
                      ),
                      menuChildren: [
                        for (final f in ['csv', 'xlsx', 'pdf', 'json'])
                          MenuItemButton(
                            child: Text(f.toUpperCase()),
                            onPressed: () => launchUrlString(ref
                                .read(apiProvider)
                                .downloadUrl('/api/reports/$_selected?format=$f')),
                          ),
                      ],
                    ),
                ],
              ),
              const SizedBox(height: 12),
              // Report selector.
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    for (final r in items)
                      Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: Builder(builder: (context) {
                          final key = r['key'] as String;
                          final accent = VizPalette.slot(context, _reportSlot(key));
                          final selected = _selected == key;
                          final scheme = Theme.of(context).colorScheme;
                          return ChoiceChip(
                            showCheckmark: false,
                            avatar: Icon(_reportIcon(key), size: 18, color: accent),
                            label: Text(r['title'] as String,
                                style: TextStyle(
                                    color: scheme.onSurface,
                                    fontWeight: selected ? FontWeight.w700 : FontWeight.w500)),
                            selected: selected,
                            selectedColor: Color.alphaBlend(accent.withValues(alpha: 0.20), scheme.surface),
                            backgroundColor: Color.alphaBlend(accent.withValues(alpha: 0.06), scheme.surface),
                            side: BorderSide(
                                color: accent.withValues(alpha: selected ? 0.9 : 0.3),
                                width: selected ? 1.6 : 1),
                            onSelected: (_) => setState(() => _selected = key),
                          );
                        }),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              Expanded(
                child: _selected == null
                    ? const Center(child: Text('Select a report'))
                    : _ReportView(reportKey: _selected!, title: '${selectedTitle ?? ''}'),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _ReportView extends ConsumerWidget {
  const _ReportView({required this.reportKey, required this.title});

  final String reportKey;
  final String title;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final report = ref.watch(_reportDataProvider(reportKey));
    return report.when(
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (e, _) => Center(child: Text('$e')),
      data: (data) {
        final rows = (data['rows'] as List).cast<Map<String, dynamic>>();
        if (rows.isEmpty) {
          return const Center(child: Text('No data for this report yet'));
        }
        final columns = rows.first.keys.toList();

        // Which columns are numeric (for right-alignment + heat bars), scaled to
        // the column's own max. Skip identifier/date/text columns.
        final numericMax = <String, double>{};
        for (final c in columns) {
          if (_isTextColumn(c)) continue;
          double? maxv;
          var allNum = true;
          var any = false;
          for (final r in rows) {
            final s = r[c]?.toString() ?? '';
            if (s.isEmpty) continue;
            final n = double.tryParse(s);
            if (n == null) {
              allNum = false;
              break;
            }
            any = true;
            maxv = (maxv == null || n > maxv) ? n : maxv;
          }
          if (allNum && any && maxv != null && maxv > 0) numericMax[c] = maxv;
        }

        final scheme = Theme.of(context).colorScheme;
        final accent = VizPalette.slot(context, _reportSlot(reportKey));
        // Each numeric column keeps one colour everywhere it appears (KPI tile,
        // chart, table heat bar): slot = its position among numeric columns.
        final numericCols = columns.where(numericMax.containsKey).toList();
        Color colColor(String c) => VizPalette.slot(context, numericCols.indexOf(c));

        // Chart: first numeric measure against the first text (label) column.
        final labelCol = columns.firstWhere((c) => !numericMax.containsKey(c), orElse: () => '');
        final measure = numericCols.isEmpty ? null : numericCols.first;
        final isTimeSeries = labelCol.contains('month') || labelCol.contains('date');
        List<BarDatum> bars = [];
        if (measure != null && labelCol.isNotEmpty && rows.length >= 2) {
          bars = [
            for (final r in rows)
              BarDatum('${r[labelCol] ?? '—'}', double.tryParse('${r[measure] ?? ''}') ?? 0),
          ];
          if (!isTimeSeries) bars.sort((a, b) => b.value.compareTo(a.value));
        }
        const maxBars = 15;
        final shownBars = isTimeSeries ? bars.reversed.take(24).toList().reversed.toList() : bars.take(maxBars).toList();

        return ListView(
          padding: const EdgeInsets.only(bottom: 24),
          children: [
            // --- KPI tiles ----------------------------------------------------
            Wrap(
              spacing: 12,
              runSpacing: 12,
              children: [
                KpiTile(
                  label: 'Rows',
                  caption: 'in this report',
                  value: formatNumber(rows.length),
                  color: accent,
                  icon: _reportIcon(reportKey),
                ),
                for (final c in numericCols.take(3))
                  Builder(builder: (context) {
                    final values = rows
                        .map((r) => double.tryParse('${r[c] ?? ''}'))
                        .whereType<double>()
                        .toList();
                    final averaged = _isRateColumn(c);
                    final total = values.fold<double>(0, (a, b) => a + b);
                    final v = averaged && values.isNotEmpty ? total / values.length : total;
                    final isPct = c.contains('pct') || c.contains('percent');
                    return KpiTile(
                      label: _prettyHeader(c),
                      value: '${formatNumber(double.parse(v.toStringAsFixed(2)))}${isPct ? '%' : ''}',
                      caption: averaged ? 'average across rows' : 'total across rows',
                      color: colColor(c),
                      icon: averaged ? Icons.speed : Icons.functions,
                    );
                  }),
              ],
            ),
            const SizedBox(height: 14),

            // --- Chart --------------------------------------------------------
            if (shownBars.isNotEmpty && measure != null)
              Card(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Container(
                            width: 12,
                            height: 12,
                            decoration: BoxDecoration(
                                color: colColor(measure), borderRadius: BorderRadius.circular(3)),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text('${_prettyHeader(measure)} by ${_prettyHeader(labelCol)}',
                                style: Theme.of(context).textTheme.titleMedium),
                          ),
                          if (!isTimeSeries && bars.length > maxBars)
                            Text('Top $maxBars of ${bars.length}',
                                style: Theme.of(context)
                                    .textTheme
                                    .labelMedium
                                    ?.copyWith(color: scheme.onSurfaceVariant)),
                        ],
                      ),
                      const SizedBox(height: 14),
                      ReportBarChart(
                        data: shownBars,
                        color: colColor(measure),
                        vertical: isTimeSeries,
                        valueSuffix: (measure.contains('pct') || measure.contains('percent')) ? '%' : '',
                      ),
                    ],
                  ),
                ),
              ),
            if (shownBars.isNotEmpty) const SizedBox(height: 14),

            // --- Table --------------------------------------------------------
            Card(
              clipBehavior: Clip.antiAlias,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                    decoration: BoxDecoration(
                      border: Border(top: BorderSide(color: accent, width: 4)),
                      color: Color.alphaBlend(accent.withValues(alpha: 0.08), scheme.surface),
                    ),
                    child: Row(
                      children: [
                        Icon(Icons.table_rows_outlined, color: accent),
                        const SizedBox(width: 8),
                        Text('$title · detail', style: Theme.of(context).textTheme.titleMedium),
                        const Spacer(),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                          decoration: BoxDecoration(
                            color: accent.withValues(alpha: 0.16),
                            borderRadius: BorderRadius.circular(20),
                          ),
                          child: Text('${rows.length} rows',
                              style: TextStyle(
                                  color: scheme.onSurface, fontWeight: FontWeight.w600, fontSize: 12)),
                        ),
                      ],
                    ),
                  ),
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: DataTable(
                      headingRowColor: WidgetStatePropertyAll(
                          Color.alphaBlend(accent.withValues(alpha: 0.14), scheme.surface)),
                      columns: [
                        for (final c in columns)
                          DataColumn(
                            numeric: numericMax.containsKey(c),
                            label: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (numericMax.containsKey(c)) ...[
                                  Container(
                                    width: 8,
                                    height: 8,
                                    decoration: BoxDecoration(
                                        color: colColor(c), borderRadius: BorderRadius.circular(2)),
                                  ),
                                  const SizedBox(width: 6),
                                ],
                                Text(_prettyHeader(c), style: const TextStyle(fontWeight: FontWeight.w700)),
                              ],
                            ),
                          ),
                      ],
                      rows: [
                        for (var i = 0; i < rows.length; i++)
                          DataRow(
                            color: WidgetStatePropertyAll(
                              i.isEven ? null : scheme.surfaceContainerHighest.withValues(alpha: 0.35),
                            ),
                            cells: [
                              for (var j = 0; j < columns.length; j++)
                                DataCell(_buildCell(context, columns[j], rows[i][columns[j]],
                                    isFirst: j == 0,
                                    numericMax: numericMax,
                                    barColor: numericMax.containsKey(columns[j]) ? colColor(columns[j]) : null)),
                            ],
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildCell(BuildContext context, String col, dynamic value,
      {required bool isFirst, required Map<String, double> numericMax, Color? barColor}) {
    final scheme = Theme.of(context).colorScheme;
    final text = value?.toString() ?? '—';

    // Numeric → right-aligned value over a proportional heat bar.
    if (numericMax.containsKey(col) && text.isNotEmpty && text != '—') {
      final n = double.tryParse(text) ?? 0;
      final frac = (n / numericMax[col]!).clamp(0.0, 1.0);
      final isPct = col.contains('pct') || col.contains('percent');
      final fill = isPct ? _pctColor(n) : (barColor ?? scheme.primary);
      const barW = 110.0;
      return SizedBox(
        width: barW,
        child: Stack(
          alignment: Alignment.centerRight,
          children: [
            Align(
              alignment: Alignment.centerLeft,
              child: Container(
                width: (barW * frac).clamp(3.0, barW),
                height: 22,
                decoration: BoxDecoration(
                  color: fill.withValues(alpha: 0.30),
                  border: Border(left: BorderSide(color: fill, width: 3)),
                  borderRadius: const BorderRadius.horizontal(right: Radius.circular(4)),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6),
              child: Text(isPct ? '$text%' : text,
                  style: const TextStyle(fontWeight: FontWeight.w600)),
            ),
          ],
        ),
      );
    }

    // Status / priority / decision-like columns → coloured pill.
    final pill = _pillColor(col, text.toLowerCase());
    if (pill != null && text != '—') {
      return _pill(text, pill);
    }

    return Text(text,
        style: isFirst ? const TextStyle(fontWeight: FontWeight.w600) : null);
  }

  Widget _pill(String text, Color color) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.15),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: color.withValues(alpha: 0.45)),
        ),
        child: Text(text,
            style: TextStyle(color: color, fontWeight: FontWeight.w600, fontSize: 12)),
      );

  /// Columns that are rates/averages are averaged in KPI tiles, not summed.
  static bool _isRateColumn(String c) =>
      ['avg', 'average', 'pct', 'percent', 'rate', 'days', 'mean'].any(c.contains);

  static bool _isTextColumn(String c) {
    const textish = [
      'number', 'date', 'month', 'name', 'model', 'asset', 'serial', 'ip',
      'username', 'officer', 'vendor', 'department', 'issue', 'user', 'type',
      'status', 'decision', 'approval', 'priority',
    ];
    return textish.any((t) => c.contains(t));
  }

  static String _prettyHeader(String c) =>
      c.replaceAll('_', ' ').split(' ').map((w) => w.isEmpty ? w : '${w[0].toUpperCase()}${w.substring(1)}').join(' ');

  static Color _pctColor(double v) {
    if (v >= 75) return const Color(0xFF2E7D32);
    if (v >= 40) return const Color(0xFFF9A825);
    return const Color(0xFFC62828);
  }

  /// Colour for status/priority/decision-style columns, by column name + value.
  static Color? _pillColor(String col, String v) {
    if (col.contains('priority')) return PriorityColors.forPriority(v);
    final isStatusish = col.contains('status') ||
        col.contains('decision') ||
        col.contains('approval') ||
        col == 'type' ||
        col.contains('printer_type');
    if (!isStatusish) return null;
    const green = Color(0xFF2E7D32);
    const red = Color(0xFFC62828);
    const amber = Color(0xFFF9A825);
    const blue = Color(0xFF1565C0);
    const slate = Color(0xFF546E7A);
    for (final kw in ['active', 'completed', 'approved', 'funds_available', 'done', 'closed', 'owned']) {
      if (v.contains(kw)) return green;
    }
    for (final kw in ['disposed', 'rejected', 'cancelled', 'blocked', 'overdue', 'not available']) {
      if (v.contains(kw)) return red;
    }
    for (final kw in ['repair', 'inactive', 'pending', 'awaiting', 'progress', 'wip', 'leased']) {
      if (v.contains(kw)) return amber;
    }
    if (v.contains('owned')) return blue;
    return slate;
  }
}

/// Buttons on the gradient banner: fixed white-on-navy in both themes (the
/// theme's own primary/onPrimary flip in dark mode and would lose contrast).
ButtonStyle _bannerButtonStyle(BuildContext context, {required bool outlined}) {
  return outlined
      ? OutlinedButton.styleFrom(
          foregroundColor: Colors.white,
          side: BorderSide(color: Colors.white.withValues(alpha: 0.7)),
        )
      : FilledButton.styleFrom(
          backgroundColor: Colors.white,
          foregroundColor: const Color(0xFF1A4480),
        );
}

/// Gradient page header in the app's own colours (white text on navy →
/// teal keeps contrast in both light and dark mode).
class _ReportsBanner extends StatelessWidget {
  const _ReportsBanner({
    required this.title,
    required this.icon,
    required this.count,
    required this.actions,
  });

  final String title;
  final IconData icon;
  final int count;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(20, 18, 20, 18),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(18),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: dark
              ? const [Color(0xFF0E2A55), Color(0xFF0B4F5C)]
              : const [Color(0xFF1A4480), Color(0xFF0F6E7A)],
        ),
      ),
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 16,
        runSpacing: 12,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(icon, color: Colors.white, size: 26),
              ),
              const SizedBox(width: 14),
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('Reports',
                      style: text.labelLarge?.copyWith(color: Colors.white.withValues(alpha: 0.85))),
                  Text(title,
                      style: text.headlineSmall?.copyWith(color: Colors.white, fontWeight: FontWeight.w700)),
                  Text('$count reports available',
                      style: text.bodySmall?.copyWith(color: Colors.white.withValues(alpha: 0.8))),
                ],
              ),
            ],
          ),
          Wrap(spacing: 8, runSpacing: 8, children: actions),
        ],
      ),
    );
  }
}
