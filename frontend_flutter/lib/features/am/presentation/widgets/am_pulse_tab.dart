import 'package:flutter/material.dart';
import '../../../../core/theme/icare_theme_tokens.dart';
import '../../../../core/utils/currency_formatter.dart';
import '../../../../core/utils/par_health_utils.dart';
import '../../../../core/widgets/icare_card.dart';
import '../../../../core/widgets/icare_data_table.dart';
import '../../../../core/widgets/icare_metric_card.dart';
import '../../../../core/widgets/icare_status_badge.dart';
import '../../data/models/am_dashboard_models.dart';

/// Tab 1 — Area Pulse & Supervised Branches.
/// Clean, chart-free executive view scoped strictly to the AM's assigned Area.
/// Zero salary-linked disbursement bonus targets.
class AmPulseTab extends StatefulWidget {
  final RegionalSummaryModel regionalSummary;
  final List<BranchPerformanceItemModel> branches;
  final String selectedPeriod;
  final ValueChanged<String> onPeriodChanged;
  final Widget onboardingCard;
  final void Function(BranchPerformanceItemModel branch) onInspectBranch;
  final void Function(BranchPerformanceItemModel branch) onOpenHandover;
  final void Function(BranchPerformanceItemModel branch) onOpenMasterCashbook;
  final bool isMobile;

  const AmPulseTab({
    super.key,
    required this.regionalSummary,
    required this.branches,
    required this.selectedPeriod,
    required this.onPeriodChanged,
    required this.onboardingCard,
    required this.onInspectBranch,
    required this.onOpenHandover,
    required this.onOpenMasterCashbook,
    required this.isMobile,
  });

  @override
  State<AmPulseTab> createState() => _AmPulseTabState();
}

class _AmPulseTabState extends State<AmPulseTab> {
  final _searchCtrl = TextEditingController();
  String _sortBy = 'disbursed';

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = IcareSurfaceTokens.of(context);
    final reg = widget.regionalSummary;

    final q = _searchCtrl.text.trim().toLowerCase();
    final rows = widget.branches.where((b) {
      if (q.isEmpty) return true;
      return b.branchName.toLowerCase().contains(q) ||
          b.bmName.toLowerCase().contains(q);
    }).toList()
      ..sort((a, b) {
        switch (_sortBy) {
          case 'collections':
            return b.collected.compareTo(a.collected);
          case 'overdue':
            return b.overdueAmount.compareTo(a.overdueAmount);
          case 'growth':
            return b.netClientGrowthPeriod.compareTo(a.netClientGrowthPeriod);
          case 'savings':
            return b.netSavingsBalance.compareTo(a.netSavingsBalance);
          case 'assets':
            return b.assetSalesValuePeriod.compareTo(a.assetSalesValuePeriod);
          case 'cash':
            return b.totalLiquidCash.compareTo(a.totalLiquidCash);
          case 'name':
            return a.branchName.toLowerCase().compareTo(b.branchName.toLowerCase());
          default:
            return b.disbursedPeriod.compareTo(a.disbursedPeriod);
        }
      });

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // 6-Card Area KPI Strip (no salary bonus targets)
        _buildKpiStrip(tokens, reg),
        const SizedBox(height: 18),

        // Compact Onboarding Quick Action Card (preserved)
        widget.onboardingCard,
        const SizedBox(height: 18),

        // Supervised Branches Live Table
        IcareCard(
          padding: EdgeInsets.all(widget.isMobile ? 12 : 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 12,
                runSpacing: 10,
                children: [
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Supervised Branches Live Performance',
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w800,
                          color: tokens.textPrimary,
                        ),
                      ),
                      Text(
                        '${rows.length} branch(es) in ${reg.areaName} · ${reg.periodLabel}',
                        style: TextStyle(fontSize: 12, color: tokens.textMuted),
                      ),
                    ],
                  ),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      SizedBox(
                        width: widget.isMobile ? double.infinity : 200,
                        child: TextField(
                          controller: _searchCtrl,
                          onChanged: (_) => setState(() {}),
                          decoration: const InputDecoration(
                            isDense: true,
                            hintText: 'Search branch or BM...',
                            prefixIcon: Icon(Icons.search, size: 17),
                            border: OutlineInputBorder(),
                            contentPadding: EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 9,
                            ),
                          ),
                        ),
                      ),
                      SizedBox(
                        width: widget.isMobile ? double.infinity : 175,
                        child: DropdownButtonFormField<String>(
                          value: _sortBy,
                          isExpanded: true,
                          dropdownColor: tokens.surfaceElevated,
                          decoration: const InputDecoration(
                            isDense: true,
                            labelText: 'Sort By',
                            border: OutlineInputBorder(),
                            contentPadding: EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 9,
                            ),
                          ),
                          items: const [
                            DropdownMenuItem(value: 'disbursed', child: Text('Disbursed', overflow: TextOverflow.ellipsis)),
                            DropdownMenuItem(value: 'collections', child: Text('Collections', overflow: TextOverflow.ellipsis)),
                            DropdownMenuItem(value: 'overdue', child: Text('Overdue Exposure', overflow: TextOverflow.ellipsis)),
                            DropdownMenuItem(value: 'growth', child: Text('Portfolio Growth', overflow: TextOverflow.ellipsis)),
                            DropdownMenuItem(value: 'savings', child: Text('Net Savings', overflow: TextOverflow.ellipsis)),
                            DropdownMenuItem(value: 'assets', child: Text('Asset Sales', overflow: TextOverflow.ellipsis)),
                            DropdownMenuItem(value: 'cash', child: Text('Liquid Cash', overflow: TextOverflow.ellipsis)),
                            DropdownMenuItem(value: 'name', child: Text('Branch Name', overflow: TextOverflow.ellipsis)),
                          ],
                          onChanged: (v) {
                            if (v != null) setState(() => _sortBy = v);
                          },
                        ),
                      ),
                    ],
                  ),
                ],
              ),
              const SizedBox(height: 14),
              if (rows.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 20),
                  child: Center(
                    child: Text(
                      'No supervised branches match the active search.',
                      style: TextStyle(fontSize: 13, color: tokens.textMuted),
                    ),
                  ),
                )
              else if (widget.isMobile)
                Column(
                  children: rows
                      .map((b) => _buildMobileBranchCard(tokens, b))
                      .toList(),
                )
              else
                _buildDesktopTable(tokens, rows),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildKpiStrip(IcareSurfaceTokens tokens, RegionalSummaryModel reg) {
    final parColor = classifyParHealth(reg.parPct).textColor(tokens);
    final expPeriod =
        reg.expectedPeriod > 0 ? reg.expectedPeriod : reg.todayExpected;
    final colPeriod =
        reg.expectedPeriod > 0 || reg.collectedPeriod > 0
            ? reg.collectedPeriod
            : reg.todayCollected;
    final colPct =
        expPeriod > 0 ? (colPeriod / expPeriod * 100.0).clamp(0.0, 999.0) : reg.compliancePct;

    return LayoutBuilder(
      builder: (context, constraints) {
        final cols = constraints.maxWidth >= 1040
            ? 3
            : (constraints.maxWidth >= 600 ? 2 : 1);
        final cardW = (constraints.maxWidth - (cols - 1) * 12) / cols;
        return Wrap(
          spacing: 12,
          runSpacing: 12,
          children: [
            SizedBox(
              width: cardW,
              child: IcareMetricCard(
                label: 'Area Disbursed (${reg.periodLabel})',
                value: CurrencyFormatter.formatNaira(reg.disbursedPeriod),
                delta:
                    '${reg.disbursedCountPeriod} loan(s) · T: ${CurrencyFormatter.formatNaira(reg.disbursedToday)} · M: ${CurrencyFormatter.formatNaira(reg.disbursedMonth)} · YTD: ${CurrencyFormatter.formatNaira(reg.disbursedYtd)}',
                isFullEmerald: true,
                icon: Icons.payments_outlined,
              ),
            ),
            SizedBox(
              width: cardW,
              child: IcareMetricCard(
                label: 'Collections (Actual vs Expected)',
                value: CurrencyFormatter.formatNaira(colPeriod),
                delta:
                    'Expected ${CurrencyFormatter.formatNaira(expPeriod)} · ${colPct.toStringAsFixed(1)}% achieved',
                topBorderColor: tokens.brandPrimary,
                icon: Icons.account_balance_wallet_outlined,
              ),
            ),
            SizedBox(
              width: cardW,
              child: IcareMetricCard(
                label: 'Overdues & Recovery',
                value: CurrencyFormatter.formatNaira(reg.overdueAmount),
                delta:
                    'PAR ${reg.par} · Recovered ${CurrencyFormatter.formatNaira(reg.overdueRecovered)} (${reg.recoveryRatePct.toStringAsFixed(1)}%)',
                topBorderColor: parColor,
                statusTextColor: parColor,
                icon: Icons.warning_amber_rounded,
              ),
            ),
            SizedBox(
              width: cardW,
              child: IcareMetricCard(
                label: 'Portfolio Growth',
                value:
                    '${reg.netClientGrowthPeriod >= 0 ? '+' : ''}${reg.netClientGrowthPeriod}',
                delta:
                    '+${reg.newClientsPeriod} New Registered · -${reg.closedClientsPeriod} Closed Clients',
                topBorderColor: reg.netClientGrowthPeriod >= 0
                    ? tokens.successDot
                    : tokens.dangerDot,
                icon: Icons.group_add_outlined,
              ),
            ),
            SizedBox(
              width: cardW,
              child: IcareMetricCard(
                label: 'Net Savings',
                value: CurrencyFormatter.formatNaira(reg.totalSavings),
                delta:
                    'Period movement: ${reg.netSavingsMovementPeriod >= 0 ? '+' : ''}${CurrencyFormatter.formatNaira(reg.netSavingsMovementPeriod)}',
                topBorderColor: tokens.infoDot,
                icon: Icons.savings_outlined,
              ),
            ),
            SizedBox(
              width: cardW,
              child: IcareMetricCard(
                label: 'Asset Sales',
                value: CurrencyFormatter.formatNaira(reg.assetSalesValuePeriod),
                delta:
                    '${reg.assetSalesUnitsPeriod} unit(s) sold · Vault + Bank: ${CurrencyFormatter.formatNaira(reg.vaultCashAcct1000 + reg.bankBalanceTotal)}',
                topBorderColor: tokens.brandPrimaryDark,
                icon: Icons.inventory_2_outlined,
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildDesktopTable(
    IcareSurfaceTokens tokens,
    List<BranchPerformanceItemModel> rows,
  ) {
    return IcareDataTable(
      minWidth: 1080,
      columns: const [
        DataColumn(label: Text('Branch')),
        DataColumn(label: Text('EOD')),
        DataColumn(label: Text('Vault + Bank'), numeric: true),
        DataColumn(label: Text('Disbursed'), numeric: true),
        DataColumn(label: Text('Collections (Act / Exp)'), numeric: true),
        DataColumn(label: Text('Growth'), numeric: true),
        DataColumn(label: Text('Overdue & PAR'), numeric: true),
        DataColumn(label: Text('Net Savings'), numeric: true),
        DataColumn(label: Text('Asset Sales'), numeric: true),
        DataColumn(label: Text('Actions')),
      ],
      rows: rows.map((b) {
        final eodUp = b.eodStatus.toUpperCase();
        final eodVariant = (eodUp.contains('LOCK') || eodUp.contains('CONFIRM') || eodUp == 'CLOSED')
            ? IcareBadgeVariant.success
            : IcareBadgeVariant.warning;
        return DataRow(
          cells: [
            DataCell(
              Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    b.branchName,
                    style: TextStyle(
                      fontWeight: FontWeight.w700,
                      color: tokens.textPrimary,
                    ),
                  ),
                  Text(
                    b.bmName,
                    style: TextStyle(fontSize: 11, color: tokens.textMuted),
                  ),
                ],
              ),
            ),
            DataCell(
              IcareStatusBadge(label: b.eodStatus, variant: eodVariant),
            ),
            DataCell(
              Text(
                CurrencyFormatter.formatNaira(b.totalLiquidCash),
                style: const TextStyle(
                  fontWeight: FontWeight.w700,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
            ),
            DataCell(
              Text(
                CurrencyFormatter.formatNaira(b.disbursedPeriod),
                style: const TextStyle(
                  fontWeight: FontWeight.w600,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
            ),
            DataCell(
              Text(
                '${CurrencyFormatter.formatNaira(b.collected)} / ${CurrencyFormatter.formatNaira(b.expectedCollection)}',
                style: const TextStyle(
                  fontSize: 12,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
            ),
            DataCell(
              Text(
                '+${b.newClientsPeriod} / -${b.closedClientsPeriod}',
                style: TextStyle(
                  fontWeight: FontWeight.w600,
                  color: b.netClientGrowthPeriod >= 0
                      ? tokens.successText
                      : tokens.dangerText,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
            DataCell(
              Text(
                '${CurrencyFormatter.formatNaira(b.overdueAmount)} (${b.par})',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: classifyParHealth(b.parPct).textColor(tokens),
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
            DataCell(
              Text(
                CurrencyFormatter.formatNaira(b.netSavingsBalance),
                style: const TextStyle(
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
            ),
            DataCell(
              Text(
                '${CurrencyFormatter.formatNaira(b.assetSalesValuePeriod)} (${b.assetSalesUnitsPeriod})',
                style: const TextStyle(
                  fontSize: 12,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
            ),
            DataCell(
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextButton(
                    onPressed: () => widget.onInspectBranch(b),
                    child: const Text('Inspect'),
                  ),
                  TextButton(
                    onPressed: () => widget.onOpenHandover(b),
                    child: const Text('Handover'),
                  ),
                  TextButton(
                    onPressed: () => widget.onOpenMasterCashbook(b),
                    child: const Text('Cashbook'),
                  ),
                ],
              ),
            ),
          ],
        );
      }).toList(),
    );
  }

  Widget _buildMobileBranchCard(
    IcareSurfaceTokens tokens,
    BranchPerformanceItemModel b,
  ) {
    final eodUp = b.eodStatus.toUpperCase();
    final eodVariant = (eodUp.contains('LOCK') || eodUp.contains('CONFIRM') || eodUp == 'CLOSED')
        ? IcareBadgeVariant.success
        : IcareBadgeVariant.warning;

    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: tokens.surfaceSubtle,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: tokens.borderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 6,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    b.branchName,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w800,
                      color: tokens.textPrimary,
                    ),
                  ),
                  Text(
                    'BM: ${b.bmName}',
                    style: TextStyle(fontSize: 11.5, color: tokens.textMuted),
                  ),
                ],
              ),
              IcareStatusBadge(label: b.eodStatus, variant: eodVariant),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 12,
            runSpacing: 4,
            children: [
              Text('Cash & Bank: ${CurrencyFormatter.formatNaira(b.totalLiquidCash)}', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: tokens.textPrimary)),
              Text('Disbursed: ${CurrencyFormatter.formatNaira(b.disbursedPeriod)}', style: TextStyle(fontSize: 12, color: tokens.textSecondary)),
              Text('Collected: ${CurrencyFormatter.formatNaira(b.collected)} / ${CurrencyFormatter.formatNaira(b.expectedCollection)}', style: TextStyle(fontSize: 12, color: tokens.textSecondary)),
              Text('Growth: +${b.newClientsPeriod} / -${b.closedClientsPeriod}', style: TextStyle(fontSize: 12, color: tokens.textSecondary)),
              Text('Overdue: ${CurrencyFormatter.formatNaira(b.overdueAmount)} (${b.par})', style: TextStyle(fontSize: 12, color: classifyParHealth(b.parPct).textColor(tokens))),
              Text('Savings: ${CurrencyFormatter.formatNaira(b.netSavingsBalance)}', style: TextStyle(fontSize: 12, color: tokens.textSecondary)),
              Text('Assets: ${CurrencyFormatter.formatNaira(b.assetSalesValuePeriod)} (${b.assetSalesUnitsPeriod})', style: TextStyle(fontSize: 12, color: tokens.textSecondary)),
            ],
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              OutlinedButton(
                onPressed: () => widget.onInspectBranch(b),
                child: const Text('Inspect'),
              ),
              OutlinedButton(
                onPressed: () => widget.onOpenHandover(b),
                child: const Text('Handover Reports'),
              ),
              OutlinedButton(
                onPressed: () => widget.onOpenMasterCashbook(b),
                child: const Text('Master Cashbook'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
