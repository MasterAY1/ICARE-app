import 'dart:convert';
import 'package:flutter/material.dart';

import '../../../../core/theme/icare_theme_tokens.dart';
import '../../../../core/utils/currency_formatter.dart';
import '../../../../core/widgets/icare_card.dart';
import '../../../../core/widgets/icare_data_table.dart';
import '../../../../core/widgets/icare_metric_card.dart';
import '../../../../core/widgets/icare_status_badge.dart';
import '../../../admin/presentation/widgets/admin_responsive.dart';
import '../../../shared/utils/file_download_helper.dart';
import '../../data/models/finance_dashboard_models.dart';

class FinanceBonusTab extends StatefulWidget {
  final FinanceDashboardModel data;
  final AdminSize size;

  const FinanceBonusTab({
    super.key,
    required this.data,
    required this.size,
  });

  @override
  State<FinanceBonusTab> createState() => _FinanceBonusTabState();
}

class _FinanceBonusTabState extends State<FinanceBonusTab> {
  int _mode = 0; // 0 = Branch Bonus Targets, 1 = Credit Officer Bonus Targets
  String _scopeFilter = 'ALL'; // Area for branches, Branch for officers
  bool _qualifiedOnly = false;
  String _search = '';
  bool _exporting = false;
  final TextEditingController _searchCtrl = TextEditingController();

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  String _csvCell(Object? raw) {
    final s = (raw ?? '').toString();
    if (s.contains(',') || s.contains('"') || s.contains('\n')) {
      return '"${s.replaceAll('"', '""')}"';
    }
    return s;
  }

  Future<void> _exportCsv(List<FinanceBonusItemModel> rows) async {
    if (_exporting) return;
    setState(() => _exporting = true);
    try {
      final isBranch = _mode == 0;
      final periodTag = widget.data.periodMeta.period;
      final dateTag = widget.data.periodMeta.businessDate.isNotEmpty
          ? widget.data.periodMeta.businessDate
          : '${widget.data.periodMeta.year}-${widget.data.periodMeta.month.toString().padLeft(2, '0')}';
      final fileName =
          'icare_bonus_qualification_${isBranch ? 'branches' : 'officers'}_${periodTag}_$dateTag.csv';

      final buf = StringBuffer();
      buf.writeln(
        'Name,Branch/Area,Disbursed (NGN),Monthly Target (NGN),Period Target (NGN),Attainment %,Months Qualified YTD,PAR %,Overdue (NGN),Qualification Status',
      );
      for (final r in rows) {
        final loc = isBranch ? r.areaName : '${r.branchName} / ${r.areaName}';
        buf.writeln(
          [
            _csvCell(r.name),
            _csvCell(loc),
            r.disbursedAmount.toStringAsFixed(2),
            r.monthlyTarget.toStringAsFixed(2),
            r.targetAmount.toStringAsFixed(2),
            r.attainmentPct.toStringAsFixed(1),
            r.monthsQualifiedYtd,
            r.parPct.toStringAsFixed(2),
            r.overdueAmount.toStringAsFixed(2),
            _csvCell(r.qualificationStatus),
          ].join(','),
        );
      }

      final saved = await downloadBlobFile(
        utf8.encode(buf.toString()),
        fileName,
        'text/csv;charset=utf-8',
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            saved != null
                ? 'Payroll bonus CSV exported: $fileName'
                : 'Export prepared (${rows.length} row(s)), but file save was unavailable on this device.',
          ),
          behavior: SnackBarBehavior.floating,
        ),
      );
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = IcareSurfaceTokens.of(context);
    final bonus = widget.data.bonusQualification;
    final targets = bonus.targets;
    final isBranch = _mode == 0;
    final size = widget.size;

    final source = isBranch ? bonus.branches : bonus.officers;
    final filterChoices = source
        .map((r) => isBranch ? r.areaName : r.branchName)
        .where((s) => s.trim().isNotEmpty)
        .toSet()
        .toList()
      ..sort();

    final effectiveFilter =
        filterChoices.contains(_scopeFilter) ? _scopeFilter : 'ALL';

    final filtered = source.where((r) {
      if (effectiveFilter != 'ALL') {
        final key = isBranch ? r.areaName : r.branchName;
        if (key != effectiveFilter) return false;
      }
      if (_qualifiedOnly && !r.bonusQualified) return false;
      if (_search.isNotEmpty) {
        final q = _search.toLowerCase();
        return r.name.toLowerCase().contains(q) ||
            r.branchName.toLowerCase().contains(q) ||
            r.areaName.toLowerCase().contains(q);
      }
      return true;
    }).toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Exclusive Payroll Target Summary Strip
        AdminResponsiveGrid(
          columns: size.isCompact ? 1 : (size.isMedium ? 2 : 4),
          crossAxisSpacing: 10,
          mainAxisSpacing: 10,
          children: [
            IcareMetricCard(
              label: 'Branch Monthly Target',
              value: CurrencyFormatter.formatNaira(targets.branchMonthlyTarget),
              delta:
                  'Period target: ${CurrencyFormatter.formatNaira(targets.branchPeriodTarget)}',
              icon: Icons.storefront_outlined,
              isFullEmerald: true,
            ),
            IcareMetricCard(
              label: 'Officer Monthly Target',
              value: CurrencyFormatter.formatNaira(targets.coMonthlyTarget),
              delta:
                  'Period target: ${CurrencyFormatter.formatNaira(targets.coPeriodTarget)}',
              icon: Icons.badge_outlined,
              topBorderColor: tokens.brandPrimary,
            ),
            IcareMetricCard(
              label: 'Branches Qualified',
              value:
                  '${bonus.branchesQualifiedCount} / ${bonus.branchesTotalCount}',
              delta: '${widget.data.periodMeta.label} window',
              icon: Icons.verified_outlined,
              statusTextColor: bonus.branchesQualifiedCount > 0
                  ? tokens.successText
                  : tokens.textPrimary,
              topBorderColor: tokens.successDot,
            ),
            IcareMetricCard(
              label: 'Credit Officers Qualified',
              value:
                  '${bonus.officersQualifiedCount} / ${bonus.officersTotalCount}',
              delta: 'Verify PAR before payroll release',
              icon: Icons.groups_outlined,
              statusTextColor: bonus.officersQualifiedCount > 0
                  ? tokens.successText
                  : tokens.textPrimary,
              topBorderColor: tokens.infoDot,
            ),
          ],
        ),
        const SizedBox(height: 16),

        IcareCard(
          padding: EdgeInsets.all(size.isCompact ? 14 : 18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Sub-toggle + Export CSV
              Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 10,
                runSpacing: 10,
                children: [
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      ChoiceChip(
                        label: const Text(
                          'Branch Bonus Targets',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        selected: isBranch,
                        onSelected: (_) => setState(() {
                          _mode = 0;
                          _scopeFilter = 'ALL';
                        }),
                      ),
                      ChoiceChip(
                        label: const Text(
                          'Credit Officer Bonus Targets',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        selected: !isBranch,
                        onSelected: (_) => setState(() {
                          _mode = 1;
                          _scopeFilter = 'ALL';
                        }),
                      ),
                    ],
                  ),
                  FilledButton.icon(
                    onPressed:
                        filtered.isEmpty || _exporting ? null : () => _exportCsv(filtered),
                    icon: const Icon(Icons.download_outlined, size: 17),
                    label: Text(_exporting ? 'Exporting...' : 'Export CSV'),
                    style: FilledButton.styleFrom(
                      backgroundColor: tokens.brandPrimary,
                      foregroundColor: Colors.white,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),

              // Filters Row
              Wrap(
                spacing: 10,
                runSpacing: 10,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  SizedBox(
                    width: size.isCompact ? double.infinity : 250,
                    child: TextField(
                      controller: _searchCtrl,
                      onChanged: (v) => setState(() => _search = v.trim()),
                      decoration: InputDecoration(
                        hintText: isBranch
                            ? 'Search branch or area...'
                            : 'Search officer or branch...',
                        prefixIcon: const Icon(Icons.search, size: 18),
                        isDense: true,
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 10,
                        ),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(8),
                        ),
                      ),
                    ),
                  ),
                  if (filterChoices.isNotEmpty)
                    SizedBox(
                      width: size.isCompact ? double.infinity : 210,
                      child: DropdownButtonFormField<String>(
                        key: ValueKey<String>('bonus_filter_${_mode}_$effectiveFilter'),
                        initialValue: effectiveFilter,
                        isExpanded: true,
                        isDense: true,
                        decoration: InputDecoration(
                          labelText: isBranch ? 'Area' : 'Branch',
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 10,
                          ),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(8),
                          ),
                        ),
                        items: [
                          DropdownMenuItem(
                            value: 'ALL',
                            child: Text(
                              isBranch ? 'All Areas' : 'All Branches',
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          ...filterChoices.map(
                            (f) => DropdownMenuItem(
                              value: f,
                              child: Text(
                                f,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ),
                        ],
                        onChanged: (v) =>
                            setState(() => _scopeFilter = v ?? 'ALL'),
                      ),
                    ),
                  ChoiceChip(
                    label: const Text('All', style: TextStyle(fontSize: 11.5)),
                    selected: !_qualifiedOnly,
                    onSelected: (_) => setState(() => _qualifiedOnly = false),
                  ),
                  ChoiceChip(
                    label: const Text(
                      'Qualified Only',
                      style: TextStyle(fontSize: 11.5),
                    ),
                    selected: _qualifiedOnly,
                    onSelected: (_) => setState(() => _qualifiedOnly = true),
                  ),
                ],
              ),
              const SizedBox(height: 12),

              if (filtered.isEmpty)
                Container(
                  padding: const EdgeInsets.all(20),
                  decoration: BoxDecoration(
                    color: tokens.surfaceSubtle,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: tokens.borderSubtle),
                  ),
                  child: Text(
                    'No bonus qualification records match the current filter.',
                    style: TextStyle(fontSize: 13, color: tokens.textMuted),
                  ),
                )
              else if (size.isCompact)
                Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: filtered.map((r) {
                    final loc = isBranch
                        ? r.areaName
                        : '${r.branchName} • ${r.areaName}';
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: IcareCard(
                        padding: const EdgeInsets.all(12),
                        topAccentColor: r.bonusQualified
                            ? tokens.successDot
                            : tokens.warningDot,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        r.name,
                                        style: TextStyle(
                                          fontSize: 13.5,
                                          fontWeight: FontWeight.w800,
                                          color: tokens.textPrimary,
                                        ),
                                      ),
                                      Text(
                                        loc,
                                        style: TextStyle(
                                          fontSize: 11,
                                          color: tokens.textMuted,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                IcareStatusBadge(
                                  label: r.qualificationStatus,
                                  variant: r.bonusQualified
                                      ? IcareBadgeVariant.success
                                      : IcareBadgeVariant.warning,
                                ),
                              ],
                            ),
                            const SizedBox(height: 8),
                            Wrap(
                              spacing: 12,
                              runSpacing: 4,
                              children: [
                                _kvInline(
                                  tokens,
                                  'Disbursed',
                                  CurrencyFormatter.formatNaira(
                                    r.disbursedAmount,
                                  ),
                                  tokens.textPrimary,
                                ),
                                _kvInline(
                                  tokens,
                                  'Target',
                                  CurrencyFormatter.formatNaira(r.monthlyTarget),
                                  tokens.textSecondary,
                                ),
                                _kvInline(
                                  tokens,
                                  'Attainment',
                                  '${r.attainmentPct.toStringAsFixed(1)}%',
                                  r.bonusQualified
                                      ? tokens.successText
                                      : tokens.warningText,
                                ),
                                _kvInline(
                                  tokens,
                                  'PAR',
                                  '${r.parPct.toStringAsFixed(2)}%',
                                  r.parPct > 10
                                      ? tokens.dangerText
                                      : (r.parPct > 5
                                          ? tokens.warningText
                                          : tokens.successText),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    );
                  }).toList(),
                )
              else
                IcareDataTable(
                  minWidth: 840,
                  columns: const [
                    DataColumn(label: Text('Name')),
                    DataColumn(label: Text('Branch / Area')),
                    DataColumn(label: Text('Disbursed (Period)'), numeric: true),
                    DataColumn(label: Text('Monthly Target'), numeric: true),
                    DataColumn(label: Text('% Attainment'), numeric: true),
                    DataColumn(label: Text('PAR %'), numeric: true),
                    DataColumn(label: Text('Qualification Status')),
                  ],
                  rows: filtered.map((r) {
                    final loc = isBranch
                        ? r.areaName
                        : '${r.branchName} • ${r.areaName}';
                    final parColor = r.parPct > 10
                        ? tokens.dangerText
                        : (r.parPct > 5
                            ? tokens.warningText
                            : tokens.successText);
                    return DataRow(
                      cells: [
                        DataCell(
                          Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                r.name,
                                style: TextStyle(
                                  fontWeight: FontWeight.w700,
                                  color: tokens.textPrimary,
                                ),
                              ),
                              Text(
                                '${r.monthsQualifiedYtd} mo(s) qualified YTD',
                                style: TextStyle(
                                  fontSize: 10.5,
                                  color: tokens.textMuted,
                                ),
                              ),
                            ],
                          ),
                        ),
                        DataCell(
                          Text(
                            loc,
                            style: TextStyle(color: tokens.textSecondary),
                          ),
                        ),
                        DataCell(
                          _money(r.disbursedAmount, tokens.textPrimary),
                        ),
                        DataCell(
                          _money(r.monthlyTarget, tokens.textSecondary),
                        ),
                        DataCell(
                          Text(
                            '${r.attainmentPct.toStringAsFixed(1)}%',
                            maxLines: 1,
                            softWrap: false,
                            style: TextStyle(
                              fontWeight: FontWeight.w800,
                              color: r.bonusQualified
                                  ? tokens.successText
                                  : tokens.textPrimary,
                              fontFeatures: const [FontFeature.tabularFigures()],
                            ),
                          ),
                        ),
                        DataCell(
                          Tooltip(
                            message:
                                'Overdue: ${CurrencyFormatter.formatNaira(r.overdueAmount)} (${r.defaultersCount} defaulter(s))',
                            child: Text(
                              '${r.parPct.toStringAsFixed(2)}%',
                              maxLines: 1,
                              softWrap: false,
                              style: TextStyle(
                                fontWeight: FontWeight.w700,
                                color: parColor,
                                fontFeatures: const [
                                  FontFeature.tabularFigures(),
                                ],
                              ),
                            ),
                          ),
                        ),
                        DataCell(
                          IcareStatusBadge(
                            label: r.qualificationStatus,
                            variant: r.bonusQualified
                                ? IcareBadgeVariant.success
                                : IcareBadgeVariant.warning,
                          ),
                        ),
                      ],
                    );
                  }).toList(),
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _money(double v, Color color) => Text(
        CurrencyFormatter.formatNaira(v),
        maxLines: 1,
        softWrap: false,
        style: TextStyle(
          fontSize: 12.5,
          fontWeight: FontWeight.w600,
          color: color,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      );

  Widget _kvInline(
    IcareSurfaceTokens tokens,
    String label,
    String val,
    Color color,
  ) {
    return Text.rich(
      TextSpan(
        text: '$label: ',
        style: TextStyle(fontSize: 11.5, color: tokens.textMuted),
        children: [
          TextSpan(
            text: val,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w700,
              color: color,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }
}
