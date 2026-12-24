import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/errors/app_error_formatter.dart';
import '../../../../core/theme/icare_theme_tokens.dart';
import '../../../../core/utils/currency_formatter.dart';
import '../../../../core/utils/par_health_utils.dart';
import '../../../../core/widgets/icare_card.dart';
import '../../../../core/widgets/icare_data_table.dart';
import '../../../../core/widgets/icare_metric_card.dart';
import '../../../../core/widgets/icare_skeleton_loader.dart';
import '../../../../core/widgets/icare_status_badge.dart';
import '../../data/datasources/admin_api_service.dart';
import '../../data/models/admin_dashboard_models.dart';
import '../admin_branch_detail_sheet.dart';
import 'admin_approval_actions.dart';
import 'admin_responsive.dart';

class AdminOverviewTab extends ConsumerStatefulWidget {
  final AdminOpsQuery query;
  final AdminSize size;
  final Future<void> Function(String requestId, bool approve) onReversalDecision;
  final bool canApproveReversals;
  final bool canManageBf;
  final bool isFinanceManager;

  const AdminOverviewTab({
    super.key,
    required this.query,
    required this.size,
    required this.onReversalDecision,
    this.canApproveReversals = false,
    this.canManageBf = false,
    this.isFinanceManager = false,
  });

  @override
  ConsumerState<AdminOverviewTab> createState() => _AdminOverviewTabState();
}

class _AdminOverviewTabState extends ConsumerState<AdminOverviewTab> {
  final _branchSearchCtrl = TextEditingController();
  String _branchSearch = '';
  String _areaFilter = 'ALL';
  String _sortBy = 'disbursed'; // disbursed | collections | overdue | growth | savings | assets | name
  bool _sortAsc = false;
  bool _reversalsExpanded = false;

  @override
  void dispose() {
    _branchSearchCtrl.dispose();
    super.dispose();
  }

  String _periodWord(String period) {
    if (period == 'today') return "Today's";
    if (period == 'month') return 'Monthly';
    return 'YTD';
  }

  void _toggleSort(String columnKey) {
    setState(() {
      if (_sortBy == columnKey) {
        _sortAsc = !_sortAsc;
      } else {
        _sortBy = columnKey;
        _sortAsc = columnKey == 'name';
      }
    });
  }

  List<BranchPerformanceRowModel> _filterAndSort(List<BranchPerformanceRowModel> items) {
    final list = items.where((b) {
      if (_areaFilter != 'ALL' && b.areaName != _areaFilter) return false;
      if (_branchSearch.isEmpty) return true;
      return b.branchName.toLowerCase().contains(_branchSearch) ||
          b.areaName.toLowerCase().contains(_branchSearch) ||
          b.managerName.toLowerCase().contains(_branchSearch);
    }).toList();

    int cmp(BranchPerformanceRowModel a, BranchPerformanceRowModel b) {
      switch (_sortBy) {
        case 'collections':
          return a.volume.compareTo(b.volume);
        case 'overdue':
          return a.overdueAmount.compareTo(b.overdueAmount);
        case 'growth':
          return a.netMemberGrowth.compareTo(b.netMemberGrowth);
        case 'savings':
          return a.netSavingsBalance.compareTo(b.netSavingsBalance);
        case 'assets':
          return a.assetsSoldValue.compareTo(b.assetsSoldValue);
        case 'name':
          return a.branchName.toLowerCase().compareTo(b.branchName.toLowerCase());
        default:
          return a.disbPrincipal.compareTo(b.disbPrincipal);
      }
    }

    list.sort((a, b) => _sortAsc ? cmp(a, b) : -cmp(a, b));
    return list;
  }

  @override
  Widget build(BuildContext context) {
    final opsAsync = ref.watch(adminOperationsProvider(widget.query));
    final tokens = IcareSurfaceTokens.of(context);
    final size = widget.size;

    return opsAsync.when(
      loading: () => const Column(
        children: [
          IcareSkeletonLoader(height: 110),
          SizedBox(height: 14),
          IcareSkeletonLoader(height: 140),
          SizedBox(height: 14),
          IcareSkeletonLoader(height: 220),
        ],
      ),
      error: (err, _) {
        final errorDetails = AppErrorDetails.from(err);
        return Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: tokens.dangerBg,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: tokens.dangerBorder),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Icon(Icons.error_outline, color: tokens.dangerDot, size: 20),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      errorDetails.title.isNotEmpty
                          ? errorDetails.title
                          : 'Unable to Load Executive Pulse',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: tokens.dangerText,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      errorDetails.message,
                      style: TextStyle(fontSize: 12.5, color: tokens.dangerText),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              TextButton(
                onPressed: () => ref.invalidate(adminOperationsProvider(widget.query)),
                style: TextButton.styleFrom(
                  foregroundColor: tokens.dangerText,
                  backgroundColor: tokens.dangerBg,
                ),
                child: const Text('Retry', style: TextStyle(fontWeight: FontWeight.w700)),
              ),
            ],
          ),
        );
      },
      data: (data) {
        final showFinanceBonus =
            widget.isFinanceManager && data.showBonusTargets && data.bonusTargets != null;
        final effectiveCanApprove = widget.canApproveReversals && data.canApproveReversals;
        final effectiveCanManageBf = widget.canManageBf && data.canManageBf;

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _buildSixKpiStrip(tokens, data, size),
            if (showFinanceBonus) ...[
              const SizedBox(height: 12),
              _buildFinanceBonusTargetCard(tokens, data.bonusTargets!),
            ],
            const SizedBox(height: 16),
            _buildHeadOfficePulseCard(tokens, data, size, effectiveCanApprove),
            const SizedBox(height: 16),
            _buildBranchOperationsCard(context, tokens, data, size, effectiveCanManageBf),
          ],
        );
      },
    );
  }

  Widget _buildSixKpiStrip(
    IcareSurfaceTokens tokens,
    AdminOperationsSnapshotModel data,
    AdminSize size,
  ) {
    final ov = data.overview;
    final pWord = _periodWord(data.period);
    final collRatio = ov.expectedRepayment > 0
        ? (ov.actualCollection / ov.expectedRepayment * 100.0)
        : 0.0;
    final collDiff = ov.actualCollection - ov.expectedRepayment;
    final diffPrefix = collDiff >= 0 ? '+' : '-';
    final parBand = classifyParHealth(ov.parPct);
    final growthSign = ov.netMemberGrowth > 0 ? '+' : '';
    final netSavSign = ov.netSavings < 0 ? '-' : (ov.netSavings > 0 ? '+' : '');
    final netSavMove = '$netSavSign${CurrencyFormatter.formatNaira(ov.netSavings.abs())}';

    return AdminResponsiveGrid(
      columns: size.isCompact ? 1 : (size.isMedium ? 2 : 3),
      crossAxisSpacing: 12,
      mainAxisSpacing: 12,
      children: [
        // 1. Money Disbursed (Period + Today | Month | YTD always visible; ZERO salary bonus text)
        IcareMetricCard(
          icon: Icons.outbound_outlined,
          label: '$pWord Money Disbursed',
          value: CurrencyFormatter.formatNaira(ov.disbursementsAmount),
          delta:
              '${ov.disbursementsCount} loan(s)  |  Today ${CurrencyFormatter.formatNaira(ov.disbursedToday)} • Month ${CurrencyFormatter.formatNaira(ov.disbursedMonth)} • YTD ${CurrencyFormatter.formatNaira(ov.disbursedYtd)}',
          topBorderColor: tokens.infoDot,
          statusTextColor: tokens.infoText,
        ),
        // 2. Collections (Expected vs Actual)
        IcareMetricCard(
          icon: Icons.payments_outlined,
          label: '$pWord Collections vs Expected',
          value: CurrencyFormatter.formatNaira(ov.actualCollection),
          delta: ov.expectedRepayment > 0
              ? 'Expected ${CurrencyFormatter.formatNaira(ov.expectedRepayment)} • ${collRatio.toStringAsFixed(1)}% ($diffPrefix${CurrencyFormatter.formatNaira(collDiff.abs())})'
              : 'Expected ${CurrencyFormatter.formatNaira(0)} • Active book ${CurrencyFormatter.formatNaira(ov.totalPortfolio)}',
          topBorderColor: (ov.expectedRepayment > 0 && collRatio < 95.0)
              ? tokens.warningDot
              : tokens.successDot,
          statusTextColor: (ov.expectedRepayment > 0 && collRatio < 95.0)
              ? tokens.warningText
              : tokens.successText,
        ),
        // 3. Overdues & Recovery
        IcareMetricCard(
          icon: Icons.warning_amber_outlined,
          label: 'Overdues & Recovery',
          value: CurrencyFormatter.formatNaira(ov.overdueExposure),
          delta:
              'PAR ${ov.parPct.toStringAsFixed(1)}% (${parBand.label}) • Recovered ${CurrencyFormatter.formatNaira(ov.overdueRecovered)} (${ov.recoveryRatePct.toStringAsFixed(0)}%)',
          topBorderColor: parBand.dotColor(tokens),
          statusTextColor: parBand.textColor(tokens),
        ),
        // 4. Portfolio Growth (New Registered vs Closed)
        IcareMetricCard(
          icon: Icons.group_add_outlined,
          label: '$pWord Portfolio Growth',
          value: '$growthSign${ov.netMemberGrowth} Net',
          delta:
              '+${ov.newMembersRegistered} New • -${ov.closedMembers} Closed • ${ov.openLoansCount} Open Loans (${ov.defaulterLoansCount} Defaulters)',
          topBorderColor: ov.netMemberGrowth >= 0 ? tokens.brandPrimary : tokens.dangerDot,
          statusTextColor: ov.netMemberGrowth >= 0 ? tokens.successText : tokens.dangerText,
        ),
        // 5. Net Savings (Cumulative Pool + Period Movement)
        IcareMetricCard(
          icon: Icons.savings_outlined,
          label: 'Net Savings Pool',
          value: CurrencyFormatter.formatNaira(ov.totalActiveSavingsBook),
          delta:
              '$pWord Move $netSavMove • Dep ${CurrencyFormatter.formatNaira(data.todaySavingsDeposit)} • Wd ${CurrencyFormatter.formatNaira(data.todaySavingsWithdrawal)}',
          topBorderColor: ov.netSavings >= 0 ? tokens.successDot : tokens.warningDot,
          statusTextColor: ov.netSavings >= 0 ? tokens.successText : tokens.warningText,
        ),
        // 6. Asset Sales (Period-Synced Asset Loans + Cash & Carry)
        IcareMetricCard(
          icon: Icons.inventory_2_outlined,
          label: '$pWord Asset Sales',
          value: CurrencyFormatter.formatNaira(ov.assetSalesValue),
          delta:
              '${ov.assetSalesUnits} unit(s) • Loans ${CurrencyFormatter.formatNaira(ov.assetLoansValue)} (${ov.assetLoansUnits}) • Cash & Carry ${CurrencyFormatter.formatNaira(ov.cashAndCarryValue)} (${ov.cashAndCarryUnits})',
          topBorderColor: tokens.brandPrimaryDark,
          statusTextColor: tokens.textPrimary,
        ),
      ],
    );
  }

  /// Rendered strictly for Finance Manager (Account Manager / HO-FIN) only.
  Widget _buildFinanceBonusTargetCard(
    IcareSurfaceTokens tokens,
    AdminBonusTargetsModel bt,
  ) {
    return IcareCard(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      topAccentColor: tokens.brandPrimary,
      child: Wrap(
        spacing: 16,
        runSpacing: 8,
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.track_changes_outlined, size: 18, color: tokens.brandPrimary),
              const SizedBox(width: 8),
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Finance Payroll Disbursement Bonus Qualification',
                    style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800, color: tokens.textPrimary),
                  ),
                  Text(
                    'Branch Threshold: ${CurrencyFormatter.formatNaira(bt.branchPeriodTarget)} (${CurrencyFormatter.formatNaira(bt.branchMonthlyTarget)}/mo) • Officer Threshold: ${CurrencyFormatter.formatNaira(bt.coPeriodTarget)} (${CurrencyFormatter.formatNaira(bt.coMonthlyTarget)}/mo)',
                    style: TextStyle(fontSize: 11, color: tokens.textMuted),
                  ),
                ],
              ),
            ],
          ),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              IcareStatusBadge(
                label: 'Branches Qualified: ${bt.branchesQualified}/${bt.totalBranches}',
                variant: bt.branchesQualified > 0 ? IcareBadgeVariant.success : IcareBadgeVariant.neutral,
                showDot: false,
              ),
              IcareStatusBadge(
                label: 'Officers Qualified: ${bt.officersQualified}/${bt.totalOfficers}',
                variant: bt.officersQualified > 0 ? IcareBadgeVariant.info : IcareBadgeVariant.neutral,
                showDot: false,
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildHeadOfficePulseCard(
    IcareSurfaceTokens tokens,
    AdminOperationsSnapshotModel data,
    AdminSize size,
    bool effectiveCanApprove,
  ) {
    final ho = data.headOfficePulse;
    final pWord = _periodWord(data.period);
    final eodClosed = ho.branchesEodClosed;
    final eodTotal = ho.totalOperationalBranches;
    final allClosed = eodTotal > 0 && eodClosed >= eodTotal;

    Widget statTile({
      required IconData icon,
      required String label,
      required String value,
      required String sub,
      required Color color,
      VoidCallback? onTap,
    }) {
      final inner = Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: tokens.surfaceSubtle,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: tokens.borderSubtle),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icon, size: 15, color: color),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    label,
                    style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: tokens.textMuted),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              value,
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w800,
                color: color,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
            const SizedBox(height: 2),
            Text(
              sub,
              style: TextStyle(fontSize: 10.5, color: tokens.textLight),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ],
        ),
      );
      if (onTap == null) return inner;
      return InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: inner,
      );
    }

    return IcareCard(
      padding: EdgeInsets.all(size.isCompact ? 14 : 18),
      topAccentColor: tokens.brandPrimaryDark,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 10,
            runSpacing: 8,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Icon(Icons.apartment_outlined, size: 18, color: tokens.brandPrimary),
                  ),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Head Office Activity Pulse',
                          style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w800, color: tokens.textPrimary),
                        ),
                        Text(
                          '$pWord treasury movements, warehouse stock dispatches, EOD completion & pending governance',
                          style: TextStyle(fontSize: 11, color: tokens.textMuted),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  IcareStatusBadge(
                    label: 'Vault ${CurrencyFormatter.formatNaira(data.vaultCashInCustody)}',
                    variant: IcareBadgeVariant.info,
                    showDot: false,
                  ),
                  IcareStatusBadge(
                    label: 'Bank ${CurrencyFormatter.formatNaira(data.bankCashInCustody)}',
                    variant: IcareBadgeVariant.info,
                    showDot: false,
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 12),
          AdminResponsiveGrid(
            columns: size.isCompact ? 1 : (size.isMedium ? 2 : 5),
            crossAxisSpacing: 10,
            mainAxisSpacing: 10,
            children: [
              statTile(
                icon: Icons.call_made_outlined,
                label: 'Funds Sent to Branches',
                value: CurrencyFormatter.formatNaira(ho.fundsSentToBranches),
                sub: 'Head Office outflows',
                color: tokens.infoText,
              ),
              statTile(
                icon: Icons.call_received_outlined,
                label: 'Remittances Received',
                value: CurrencyFormatter.formatNaira(ho.remittancesReceivedFromBranches),
                sub: 'Branch & reserve inflows',
                color: tokens.successText,
              ),
              statTile(
                icon: Icons.local_shipping_outlined,
                label: 'HO Stock Dispatches',
                value: '${ho.stockUnitsDispatched} unit(s)',
                sub: '${ho.stockDispatchesCount} waybill(s) • ${CurrencyFormatter.formatNaira(ho.stockDispatchValue)}',
                color: tokens.brandPrimary,
              ),
              statTile(
                icon: Icons.fact_check_outlined,
                label: 'Branch EOD Status',
                value: '$eodClosed / $eodTotal Closed',
                sub: ho.branchesEodPending > 0 ? '${ho.branchesEodPending} pending sign-off' : (allClosed ? 'All branches closed' : 'In progress'),
                color: allClosed ? tokens.successText : tokens.warningText,
              ),
              statTile(
                icon: Icons.rule_outlined,
                label: 'Pending Reversals',
                value: '${data.pendingReversalsCount} Waiting',
                sub: effectiveCanApprove
                    ? (_reversalsExpanded ? 'Hide queue' : 'Tap to review & decide')
                    : (_reversalsExpanded ? 'Hide queue' : 'Tap to inspect (read-only)'),
                color: data.pendingReversalsCount > 0 ? tokens.dangerText : tokens.successText,
                onTap: () => setState(() => _reversalsExpanded = !_reversalsExpanded),
              ),
            ],
          ),
          if (_reversalsExpanded) ...[
            const SizedBox(height: 12),
            AdminApprovalsActionCenter(
              data: data,
              size: size,
              onReversalDecision: widget.onReversalDecision,
              canAct: effectiveCanApprove,
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildBranchOperationsCard(
    BuildContext context,
    IcareSurfaceTokens tokens,
    AdminOperationsSnapshotModel data,
    AdminSize size,
    bool effectiveCanManageBf,
  ) {
    final allBranches = data.branchPerformanceSummary;
    final areas = allBranches
        .map((b) => b.areaName)
        .where((a) => a.isNotEmpty)
        .toSet()
        .toList()
      ..sort();
    final filtered = _filterAndSort(allBranches);
    final pWord = _periodWord(data.period);

    return IcareCard(
      padding: EdgeInsets.all(size.isCompact ? 14 : 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 10,
            runSpacing: 10,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '$pWord Branch Operations (${filtered.length})',
                    style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w800, color: tokens.textPrimary),
                  ),
                  Text(
                    'Tap any branch row to inspect live vault, bank reserve, multi-horizon disbursements & officers.',
                    style: TextStyle(fontSize: 11, color: tokens.textMuted),
                  ),
                ],
              ),
              SizedBox(
                width: size.isCompact ? double.infinity : 230,
                child: TextField(
                  controller: _branchSearchCtrl,
                  onChanged: (v) => setState(() => _branchSearch = v.trim().toLowerCase()),
                  decoration: InputDecoration(
                    isDense: true,
                    hintText: 'Search branch, area, manager...',
                    prefixIcon: const Icon(Icons.search, size: 16),
                    filled: true,
                    fillColor: tokens.surfaceSubtle,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(8),
                      borderSide: BorderSide(color: tokens.borderSubtle),
                    ),
                    contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                  ),
                ),
              ),
            ],
          ),
          if (areas.length > 1) ...[
            const SizedBox(height: 10),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  for (final a in ['ALL', ...areas])
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: ChoiceChip(
                        label: Text(a == 'ALL' ? 'All Areas' : a, style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600)),
                        selected: _areaFilter == a,
                        onSelected: (_) => setState(() => _areaFilter = a),
                      ),
                    ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 12),
          if (filtered.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 20),
              child: Center(
                child: Text(
                  'No operational branches match the active filters.',
                  style: TextStyle(fontSize: 12.5, color: tokens.textLight),
                ),
              ),
            )
          else if (size.isExpanded)
            _buildDesktopBranchTable(context, tokens, filtered, effectiveCanManageBf)
          else
            Column(
              children: filtered
                  .map((b) => _buildCompactBranchCard(context, tokens, b, effectiveCanManageBf))
                  .toList(),
            ),
        ],
      ),
    );
  }

  IcareBadgeVariant _statusVariant(String status) {
    final up = status.toUpperCase();
    if (up == 'OPEN' || up == 'CLOSED_EOD' || up == 'CONFIRMED' || up == 'AREA_LOCKED') {
      return IcareBadgeVariant.success;
    }
    if (up == 'WEEKEND' || up == 'HOLIDAY' || up == 'CLOSED') {
      return IcareBadgeVariant.neutral;
    }
    return IcareBadgeVariant.warning;
  }

  Widget _buildDesktopBranchTable(
    BuildContext context,
    IcareSurfaceTokens tokens,
    List<BranchPerformanceRowModel> rows,
    bool effectiveCanManageBf,
  ) {
    Widget sortHeader(String label, String key) {
      final isSorted = _sortBy == key;
      return InkWell(
        onTap: () => _toggleSort(key),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(label, style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: tokens.textPrimary)),
            if (isSorted)
              Icon(_sortAsc ? Icons.arrow_drop_up : Icons.arrow_drop_down, size: 16, color: tokens.brandPrimary),
          ],
        ),
      );
    }

    final numStyle = TextStyle(
      fontSize: 11.5,
      fontWeight: FontWeight.w600,
      color: tokens.textPrimary,
      fontFeatures: const [FontFeature.tabularFigures()],
    );

    return IcareDataTable(
      minWidth: 960,
      columns: [
        DataColumn(label: sortHeader('Branch (Area)', 'name')),
        DataColumn(label: Text('Status', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: tokens.textPrimary))),
        DataColumn(label: sortHeader('Disbursed', 'disbursed'), numeric: true),
        DataColumn(label: sortHeader('Collections (Act / Exp)', 'collections'), numeric: true),
        DataColumn(label: sortHeader('Growth', 'growth'), numeric: true),
        DataColumn(label: sortHeader('Overdue & PAR', 'overdue'), numeric: true),
        DataColumn(label: sortHeader('Net Savings', 'savings'), numeric: true),
        DataColumn(label: sortHeader('Asset Sales', 'assets'), numeric: true),
      ],
      rows: rows.map((b) {
        final parBand = classifyParHealth(b.parPct);
        final gSign = b.netMemberGrowth > 0 ? '+' : '';
        return DataRow(
          onSelectChanged: (_) => AdminBranchDetailSheet.show(
            context,
            branchId: b.branchId,
            branchName: b.branchName,
            canManageBf: effectiveCanManageBf,
          ),
          cells: [
            DataCell(
              Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(b.branchName, style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: tokens.textPrimary)),
                  Text('${b.areaName} • ${b.managerName}', style: TextStyle(fontSize: 10.5, color: tokens.textMuted)),
                ],
              ),
            ),
            DataCell(IcareStatusBadge(label: b.status, variant: _statusVariant(b.status), showDot: false)),
            DataCell(Text(CurrencyFormatter.formatNaira(b.disbPrincipal), style: numStyle)),
            DataCell(
              Text(
                '${CurrencyFormatter.formatNaira(b.volume)} / ${CurrencyFormatter.formatNaira(b.expectedRepayment)}',
                style: numStyle,
              ),
            ),
            DataCell(
              Text(
                '$gSign${b.netMemberGrowth} (+${b.newMembersRegistered}/-${b.closedMembers})',
                style: numStyle.copyWith(color: b.netMemberGrowth >= 0 ? tokens.successText : tokens.dangerText),
              ),
            ),
            DataCell(
              Text(
                '${CurrencyFormatter.formatNaira(b.overdueAmount)} (${b.parPct.toStringAsFixed(1)}%)',
                style: numStyle.copyWith(color: b.overdueAmount > 0 ? parBand.textColor(tokens) : tokens.successText),
              ),
            ),
            DataCell(Text(CurrencyFormatter.formatNaira(b.netSavingsBalance), style: numStyle)),
            DataCell(Text('${CurrencyFormatter.formatNaira(b.assetsSoldValue)} (${b.assetsSoldUnits})', style: numStyle)),
          ],
        );
      }).toList(),
    );
  }

  Widget _buildCompactBranchCard(
    BuildContext context,
    IcareSurfaceTokens tokens,
    BranchPerformanceRowModel b,
    bool effectiveCanManageBf,
  ) {
    final parBand = classifyParHealth(b.parPct);
    final gSign = b.netMemberGrowth > 0 ? '+' : '';
    return InkWell(
      onTap: () => AdminBranchDetailSheet.show(
        context,
        branchId: b.branchId,
        branchName: b.branchName,
        canManageBf: effectiveCanManageBf,
      ),
      borderRadius: BorderRadius.circular(8),
      child: Container(
        margin: const EdgeInsets.only(bottom: 8),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: tokens.surfaceSubtle,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: tokens.borderSubtle),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        b.branchName,
                        style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700, color: tokens.textPrimary),
                        overflow: TextOverflow.ellipsis,
                      ),
                      Text(
                        '${b.areaName} • Manager: ${b.managerName}',
                        style: TextStyle(fontSize: 10.5, color: tokens.textMuted),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                IcareStatusBadge(label: b.status, variant: _statusVariant(b.status), showDot: false),
                const SizedBox(width: 4),
                Icon(Icons.chevron_right, size: 16, color: tokens.textLight),
              ],
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 12,
              runSpacing: 4,
              children: [
                _inlineStat(tokens, 'Disbursed', CurrencyFormatter.formatNaira(b.disbPrincipal), tokens.infoText),
                _inlineStat(tokens, 'Collected', '${CurrencyFormatter.formatNaira(b.volume)} / ${CurrencyFormatter.formatNaira(b.expectedRepayment)}', tokens.textPrimary),
                _inlineStat(tokens, 'Growth', '$gSign${b.netMemberGrowth} (+${b.newMembersRegistered}/-${b.closedMembers})', b.netMemberGrowth >= 0 ? tokens.successText : tokens.dangerText),
                _inlineStat(tokens, 'Overdue', '${CurrencyFormatter.formatNaira(b.overdueAmount)} (${b.parPct.toStringAsFixed(1)}%)', b.overdueAmount > 0 ? parBand.textColor(tokens) : tokens.successText),
                _inlineStat(tokens, 'Net Savings', CurrencyFormatter.formatNaira(b.netSavingsBalance), tokens.textSecondary),
                _inlineStat(tokens, 'Asset Sales', '${CurrencyFormatter.formatNaira(b.assetsSoldValue)} (${b.assetsSoldUnits})', tokens.textSecondary),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _inlineStat(IcareSurfaceTokens tokens, String label, String value, Color color) {
    return Text.rich(
      TextSpan(
        text: '$label: ',
        style: TextStyle(fontSize: 10.5, color: tokens.textMuted),
        children: [
          TextSpan(
            text: value,
            style: TextStyle(
              fontSize: 11,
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
