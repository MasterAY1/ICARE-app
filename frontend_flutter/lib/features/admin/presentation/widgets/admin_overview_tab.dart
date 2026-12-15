import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/errors/app_error_formatter.dart';
import '../../../../core/theme/icare_theme_tokens.dart';
import '../../../../core/utils/currency_formatter.dart';
import '../../../../core/widgets/icare_card.dart';
import '../../../../core/widgets/icare_metric_card.dart';
import '../../../../core/widgets/icare_skeleton_loader.dart';
import '../../../../core/widgets/icare_status_badge.dart';
import '../../../shared/presentation/co_app_scaffold.dart';
import '../../data/datasources/admin_api_service.dart';
import '../../data/models/admin_dashboard_models.dart';
import '../admin_branch_detail_sheet.dart';
import '../admin_branch_reconciliation_sheet.dart';
import 'admin_approval_actions.dart';
import 'admin_asset_portfolio_pulse_card.dart';
import 'admin_overview_charts.dart';
import 'admin_responsive.dart';

class AdminOverviewTab extends ConsumerStatefulWidget {
  final AdminOpsQuery query;
  final AdminSize size;
  final Future<void> Function(String requestId, bool approve) onReversalDecision;

  const AdminOverviewTab({
    super.key,
    required this.query,
    required this.size,
    required this.onReversalDecision,
  });

  @override
  ConsumerState<AdminOverviewTab> createState() => _AdminOverviewTabState();
}

class _AdminOverviewTabState extends ConsumerState<AdminOverviewTab> {
  final _branchSearchCtrl = TextEditingController();
  String _branchSearch = '';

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

  @override
  Widget build(BuildContext context) {
    final opsAsync = ref.watch(adminOperationsProvider(widget.query));
    final tokens = IcareSurfaceTokens.of(context);
    final size = widget.size;

    return opsAsync.when(
      loading: () => const Column(
        children: [
          IcareSkeletonLoader(height: 110),
          SizedBox(height: 16),
          IcareSkeletonLoader(height: 180),
          SizedBox(height: 16),
          IcareSkeletonLoader(height: 200),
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
                child: Icon(
                  Icons.error_outline,
                  color: tokens.dangerDot,
                  size: 20,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      errorDetails.title.isNotEmpty
                          ? errorDetails.title
                          : 'Unable to Load Institutional Operations',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: tokens.dangerText,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      errorDetails.message,
                      style: TextStyle(
                        fontSize: 12.5,
                        color: tokens.dangerText,
                      ),
                    ),
                    if (errorDetails.action.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(
                        errorDetails.action,
                        style: TextStyle(
                          fontSize: 11,
                          fontStyle: FontStyle.italic,
                          color: tokens.dangerText,
                        ),
                      ),
                    ],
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
                child: const Text(
                  'Retry',
                  style: TextStyle(fontWeight: FontWeight.w700),
                ),
              ),
            ],
          ),
        );
      },
      data: (data) {
        final hasPendingApprovals = data.pendingReversals.isNotEmpty;

        final chartCard = AdminWeeklyCashFlowChart(
          weekData: data.financialActivityWeek,
          size: size,
        );
        final branchLiquidityChart = AdminBranchLiquidityChart(
          branches: data.branchPerformanceSummary,
          size: size,
          periodLabel: _periodWord(data.period),
        );
        final assetPulseCard = AdminAssetPortfolioPulseCard(size: size);
        final approvalsCard = AdminApprovalsActionCenter(
          data: data,
          size: size,
          onReversalDecision: widget.onReversalDecision,
        );
        final branchCollectionsCard = _buildBranchPerformanceCard(
          context,
          tokens,
          data,
          size,
        );
        final reconciliationCard = _buildStatutoryReconciliationPortalCard(
          context,
          tokens,
          data.branchPerformanceSummary,
          size,
        );

        if (size.isExpanded) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _buildSixPillarGrid(tokens, data, size),
              const SizedBox(height: 12),
              _buildBonusTargetPulseCard(tokens, data),
              const SizedBox(height: 18),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(flex: 7, child: chartCard),
                  const SizedBox(width: 18),
                  Expanded(flex: 5, child: approvalsCard),
                ],
              ),
              const SizedBox(height: 18),
              branchLiquidityChart,
              const SizedBox(height: 18),
              assetPulseCard,
              const SizedBox(height: 18),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(child: branchCollectionsCard),
                  const SizedBox(width: 18),
                  Expanded(child: reconciliationCard),
                ],
              ),
            ],
          );
        }

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (hasPendingApprovals) ...[
              approvalsCard,
              const SizedBox(height: 16),
            ],
            _buildSixPillarGrid(tokens, data, size),
            const SizedBox(height: 12),
            _buildBonusTargetPulseCard(tokens, data),
            const SizedBox(height: 16),
            chartCard,
            const SizedBox(height: 16),
            branchLiquidityChart,
            const SizedBox(height: 16),
            assetPulseCard,
            const SizedBox(height: 16),
            branchCollectionsCard,
            const SizedBox(height: 16),
            reconciliationCard,
            if (!hasPendingApprovals) ...[
              const SizedBox(height: 16),
              approvalsCard,
            ],
          ],
        );
      },
    );
  }

  Widget _buildSixPillarGrid(
    IcareSurfaceTokens tokens,
    AdminOperationsSnapshotModel data,
    AdminSize size,
  ) {
    final ov = data.overview;
    final bt = data.bonusTargets;
    final pWord = _periodWord(data.period);
    final pScope = data.periodMeta.label.isNotEmpty ? data.periodMeta.label : pWord;
    final netSign = ov.netSavings < 0 ? '-' : '';
    final netSavingsFmt = '$netSign${CurrencyFormatter.formatNaira(ov.netSavings.abs())}';
    final growthSign = ov.netMemberGrowth > 0 ? '+' : '';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AdminResponsiveGrid(
          columns: size.isCompact ? 1 : (size.isMedium ? 2 : 3),
          crossAxisSpacing: 12,
          mainAxisSpacing: 12,
          children: [
            // 1. Expected Repayment vs Collections & Overdues
            IcareMetricCard(
              icon: Icons.payments_outlined,
              label: '$pWord Collections vs Expected',
              value: CurrencyFormatter.formatNaira(ov.actualCollection),
              delta: data.period.toLowerCase() == 'today'
                  ? 'Expected ${CurrencyFormatter.formatNaira(ov.expectedRepayment)} • Total Overdue ${CurrencyFormatter.formatNaira(ov.overdueExposure)} • Compliance ${data.collectionCompliancePct.toStringAsFixed(1)}%'
                  : 'Expected ${CurrencyFormatter.formatNaira(ov.expectedRepayment)} • Period Overdue ${CurrencyFormatter.formatNaira(ov.periodOverdue)} • Total Overdue ${CurrencyFormatter.formatNaira(ov.overdueExposure)} • Compliance ${data.collectionCompliancePct.toStringAsFixed(1)}%',
              topBorderColor: (ov.periodOverdue > 0 || ov.overdueExposure > 0)
                  ? tokens.warningDot
                  : tokens.successDot,
              statusTextColor: (ov.periodOverdue > 0 || ov.overdueExposure > 0)
                  ? tokens.warningText
                  : tokens.successText,
            ),
            // 2. Net Savings (Period + Total Book)
            IcareMetricCard(
              icon: Icons.savings_outlined,
              label: '$pWord Net Savings',
              value: netSavingsFmt,
              delta:
                  'Deposits ${CurrencyFormatter.formatNaira(data.todaySavingsDeposit)} • Withdrawals ${CurrencyFormatter.formatNaira(data.todaySavingsWithdrawal)} • Total Book ${CurrencyFormatter.formatNaira(ov.totalActiveSavingsBook)}',
              topBorderColor: ov.netSavings >= 0 ? tokens.successDot : tokens.warningDot,
              statusTextColor: ov.netSavings >= 0 ? tokens.successText : tokens.warningText,
            ),
            // 3. Disbursements & Bonus Target Attainment
            IcareMetricCard(
              icon: Icons.outbound_outlined,
              label: '$pWord Disbursements',
              value: CurrencyFormatter.formatNaira(ov.disbursementsAmount),
              delta:
                  '${ov.disbursementsCount} loans released • ${bt.branchesQualified}/${bt.totalBranches} branches & ${bt.officersQualified}/${bt.totalOfficers} COs hit target',
              topBorderColor: tokens.infoDot,
              statusTextColor: tokens.infoText,
            ),
            // 4. New Member Registration vs Closed Members
            IcareMetricCard(
              icon: Icons.group_add_outlined,
              label: 'New vs Closed Members ($pScope)',
              value: '$growthSign${ov.netMemberGrowth} Net',
              delta:
                  '+${ov.newMembersRegistered} registered vs ${ov.closedMembers} closed • ${ov.totalClientsDisplay} total registered',
              topBorderColor: ov.netMemberGrowth >= 0 ? tokens.brandPrimary : tokens.dangerDot,
              statusTextColor: ov.netMemberGrowth >= 0 ? tokens.successText : tokens.dangerText,
            ),
            // 5. Total Active Loans & Open Loan Book
            IcareMetricCard(
              icon: Icons.account_balance_wallet_outlined,
              label: 'Active Loans & Exposure',
              value: '${ov.openLoansCount} Open (${ov.activeLoansCount} Active)',
              delta:
                  'Book ${CurrencyFormatter.formatNaira(ov.totalPortfolio)} • Remaining ${CurrencyFormatter.formatNaira(ov.openRemainingBalance)} • ${ov.defaulterLoansCount} Defaulters',
              topBorderColor: tokens.brandPrimaryDark,
            ),
            // 6. Vault Cash Custody & Bank Reserve
            IcareMetricCard(
              icon: Icons.account_balance_outlined,
              label: 'Vault Cash & Bank Reserve',
              value: CurrencyFormatter.formatNaira(data.vaultCashInCustody),
              delta:
                  'Bank Reserve ${CurrencyFormatter.formatNaira(data.bankCashInCustody)} • ${ov.activeBranchesCount} operating branches',
              isFullEmerald: true,
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildBonusTargetPulseCard(
    IcareSurfaceTokens tokens,
    AdminOperationsSnapshotModel data,
  ) {
    final bt = data.bonusTargets;
    final branchRatio = bt.totalBranches > 0
        ? (bt.branchesQualified / bt.totalBranches).clamp(0.0, 1.0)
        : 0.0;
    final coRatio = bt.totalOfficers > 0
        ? (bt.officersQualified / bt.totalOfficers).clamp(0.0, 1.0)
        : 0.0;

    return IcareCard(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Wrap(
        spacing: 20,
        runSpacing: 10,
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Icon(Icons.track_changes_outlined, size: 18, color: tokens.brandPrimary),
              ),
              const SizedBox(width: 8),
              Flexible(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Disbursement Bonus Target Pulse',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w800,
                        color: tokens.textPrimary,
                      ),
                    ),
                    Text(
                      'Branch Target: ${CurrencyFormatter.formatNaira(bt.branchPeriodTarget)} (${CurrencyFormatter.formatNaira(bt.branchMonthlyTarget)}/mo) • Officer Target: ${CurrencyFormatter.formatNaira(bt.coPeriodTarget)} (${CurrencyFormatter.formatNaira(bt.coMonthlyTarget)}/mo)',
                      style: TextStyle(fontSize: 11, color: tokens.textMuted),
                    ),
                  ],
                ),
              ),
            ],
          ),
          Wrap(
            spacing: 12,
            runSpacing: 6,
            children: [
              IcareStatusBadge(
                label: 'Branches Qualified: ${bt.branchesQualified}/${bt.totalBranches} (${(branchRatio * 100).toStringAsFixed(0)}%)',
                variant: bt.branchesQualified > 0 ? IcareBadgeVariant.success : IcareBadgeVariant.neutral,
                showDot: false,
              ),
              IcareStatusBadge(
                label: 'Officers Qualified: ${bt.officersQualified}/${bt.totalOfficers} (${(coRatio * 100).toStringAsFixed(0)}%)',
                variant: bt.officersQualified > 0 ? IcareBadgeVariant.info : IcareBadgeVariant.neutral,
                showDot: false,
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildBranchPerformanceCard(
    BuildContext context,
    IcareSurfaceTokens tokens,
    AdminOperationsSnapshotModel data,
    AdminSize size,
  ) {
    final isCompact = size.isCompact;
    final pWord = _periodWord(data.period);
    final allBranches = data.branchPerformanceSummary;
    final filtered = allBranches.where((b) {
      if (_branchSearch.isEmpty) return true;
      return b.branchName.toLowerCase().contains(_branchSearch) ||
          b.areaName.toLowerCase().contains(_branchSearch) ||
          b.managerName.toLowerCase().contains(_branchSearch);
    }).toList();

    return IcareCard(
      padding: EdgeInsets.all(isCompact ? 14 : 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 10,
            runSpacing: 8,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '$pWord Branch Performance Matrix (${allBranches.length})',
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                      color: tokens.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    'Collections vs expected, overdues, disbursements, targets, net growth & vault cash',
                    style: TextStyle(fontSize: 11, color: tokens.textMuted),
                  ),
                ],
              ),
              SizedBox(
                width: isCompact ? double.infinity : 210,
                child: TextField(
                  controller: _branchSearchCtrl,
                  onChanged: (v) => setState(() => _branchSearch = v.trim().toLowerCase()),
                  decoration: InputDecoration(
                    isDense: true,
                    hintText: 'Filter ${allBranches.length} branches...',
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
          const SizedBox(height: 14),
          if (filtered.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 16),
              child: Center(
                child: Text(
                  'No branches match "$_branchSearch".',
                  style: TextStyle(fontSize: 12, color: tokens.textLight),
                ),
              ),
            )
          else
            ...filtered.asMap().entries.map((entry) {
              return _buildBranchPerformanceRow(
                context,
                tokens,
                entry.value,
                entry.key + 1,
              );
            }),
          const SizedBox(height: 14),
          Divider(height: 1, color: tokens.borderSubtle),
          const SizedBox(height: 10),
          Text(
            'Tap any branch to inspect live vault, loan book, and officer roster details.',
            style: TextStyle(
              fontSize: 11,
              fontStyle: FontStyle.italic,
              color: tokens.textLight,
            ),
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

  Widget _buildBranchPerformanceRow(
    BuildContext context,
    IcareSurfaceTokens tokens,
    BranchPerformanceRowModel b,
    int rank,
  ) {
    final growthSign = b.netMemberGrowth > 0 ? '+' : '';
    return InkWell(
      onTap: () => AdminBranchDetailSheet.show(
        context,
        branchId: b.branchId,
        branchName: b.branchName,
      ),
      borderRadius: BorderRadius.circular(8),
      child: Container(
        margin: const EdgeInsets.only(bottom: 8),
        padding: const EdgeInsets.all(10),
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
                Container(
                  width: 22,
                  height: 22,
                  decoration: BoxDecoration(
                    color: rank <= 3 ? tokens.brandPrimaryDark : tokens.surfaceHover,
                    borderRadius: BorderRadius.circular(5),
                  ),
                  child: Center(
                    child: Text(
                      '#$rank',
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w700,
                        color: rank <= 3 ? Colors.white : tokens.textSecondary,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        b.branchName,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          color: tokens.textPrimary,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                      Text(
                        '${b.areaName} • Manager: ${b.managerName} • ${b.activeLoansCount} active loans',
                        style: TextStyle(fontSize: 10.5, color: tokens.textMuted),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                IcareStatusBadge(
                  label: b.status,
                  variant: _statusVariant(b.status),
                  showDot: false,
                ),
                const SizedBox(width: 4),
                Icon(Icons.chevron_right, size: 16, color: tokens.textLight),
              ],
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 12,
              runSpacing: 4,
              children: [
                _inlineStat(tokens, 'Collected', CurrencyFormatter.formatNaira(b.volume), tokens.textPrimary),
                _inlineStat(tokens, 'Expected', CurrencyFormatter.formatNaira(b.expectedRepayment), tokens.textSecondary),
                _inlineStat(
                  tokens,
                  'Overdue',
                  CurrencyFormatter.formatNaira(b.overdueAmount),
                  b.overdueAmount > 0 ? tokens.dangerText : tokens.successText,
                ),
                _inlineStat(
                  tokens,
                  'Disbursed',
                  '${CurrencyFormatter.formatNaira(b.disbPrincipal)} (${b.targetAchievementPct.toStringAsFixed(0)}% target)',
                  b.bonusQualified ? tokens.successText : tokens.brandPrimary,
                ),
                _inlineStat(
                  tokens,
                  'Net Growth',
                  '$growthSign${b.netMemberGrowth} (+${b.newMembersRegistered}/-${b.closedMembers})',
                  b.netMemberGrowth >= 0 ? tokens.infoText : tokens.warningText,
                ),
                _inlineStat(tokens, 'Vault', CurrencyFormatter.formatNaira(b.vaultCash), tokens.successText),
              ],
            ),
            const SizedBox(height: 6),
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                value: b.relativePct.clamp(0.03, 1.0),
                minHeight: 4,
                backgroundColor: tokens.surfaceHover,
                valueColor: AlwaysStoppedAnimation<Color>(tokens.successDot),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _inlineStat(
    IcareSurfaceTokens tokens,
    String label,
    String value,
    Color color,
  ) {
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

  Widget _buildStatutoryReconciliationPortalCard(
    BuildContext context,
    IcareSurfaceTokens tokens,
    List<BranchPerformanceRowModel> branches,
    AdminSize size,
  ) {
    final isCompact = size.isCompact;

    return IcareCard(
      padding: EdgeInsets.all(isCompact ? 14 : 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      padding: const EdgeInsets.all(7),
                      decoration: BoxDecoration(
                        color: tokens.brandSoftBg,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: tokens.brandSoftBorder),
                      ),
                      child: Icon(
                        Icons.account_balance_outlined,
                        size: 18,
                        color: tokens.brandPrimary,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'B/F Cutover & Statutory Reconciliations',
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w700,
                              color: tokens.textPrimary,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            'Controlled exclusively by Area Management and Head Office to prevent CO/BM balance tampering',
                            style: TextStyle(fontSize: 11, color: tokens.textMuted),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              if (!isCompact) ...[
                const SizedBox(width: 10),
                Wrap(
                  spacing: 8,
                  children: [
                    OutlinedButton.icon(
                      onPressed: () {
                        ref.read(activeCoPageProvider.notifier).state = 'B/F Cutover Workbench';
                      },
                      icon: const Icon(Icons.verified_user_outlined, size: 15),
                      label: const Text('B/F Workbench', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
                    ),
                    ElevatedButton.icon(
                      onPressed: () => AdminBranchReconciliationSheet.show(context),
                      icon: const Icon(Icons.tune_outlined, size: 15, color: Colors.white),
                      label: const Text(
                        'Statements',
                        style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: Colors.white),
                      ),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: tokens.brandPrimaryDark,
                        elevation: 0,
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                      ),
                    ),
                  ],
                ),
              ],
            ],
          ),
          if (isCompact) ...[
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              child: ElevatedButton.icon(
                onPressed: () {
                  ref.read(activeCoPageProvider.notifier).state = 'B/F Cutover Workbench';
                },
                icon: const Icon(Icons.verified_user_outlined, size: 15, color: Colors.white),
                label: const Text(
                  'Open B/F Cutover Workbench',
                  style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: Colors.white),
                ),
                style: ElevatedButton.styleFrom(
                  backgroundColor: tokens.brandPrimaryDark,
                  elevation: 0,
                  padding: const EdgeInsets.symmetric(vertical: 10),
                ),
              ),
            ),
          ],
          const SizedBox(height: 14),
          if (branches.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Center(
                child: Text(
                  'No active branches found.',
                  style: TextStyle(fontSize: 12, color: tokens.textLight),
                ),
              ),
            )
          else
            ...branches.where((b) => !b.isHeadOffice).take(10).map((b) {
              return Container(
                margin: const EdgeInsets.only(bottom: 8),
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                decoration: BoxDecoration(
                  color: tokens.surfaceSubtle,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: tokens.borderSubtle),
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Expanded(
                      child: Row(
                        children: [
                          Container(
                            padding: const EdgeInsets.all(5),
                            decoration: BoxDecoration(
                              color: tokens.surfaceHover,
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Icon(Icons.domain_outlined, size: 14, color: tokens.textSecondary),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  b.branchName,
                                  style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: tokens.textPrimary),
                                  overflow: TextOverflow.ellipsis,
                                ),
                                Text(
                                  'Manager: ${b.managerName}',
                                  style: TextStyle(fontSize: 11, color: tokens.textMuted),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    OutlinedButton.icon(
                      onPressed: () {
                        AdminBranchReconciliationSheet.show(
                          context,
                          branchId: b.branchId,
                          branchName: b.branchName,
                        );
                      },
                      icon: Icon(Icons.edit_note_outlined, size: 15, color: tokens.brandPrimary),
                      label: Text(
                        isCompact ? 'B/F' : 'Manage B/F',
                        style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: tokens.brandPrimary),
                      ),
                      style: OutlinedButton.styleFrom(
                        backgroundColor: tokens.surface,
                        side: BorderSide(color: tokens.brandSoftBorder),
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                        minimumSize: const Size(0, 30),
                      ),
                    ),
                  ],
                ),
              );
            }),
        ],
      ),
    );
  }
}
