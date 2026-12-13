import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/errors/app_error_formatter.dart';
import '../../../../core/theme/icare_theme_tokens.dart';
import '../../../../core/utils/currency_formatter.dart';
import '../../../../core/utils/par_health_utils.dart';
import '../../../../core/widgets/icare_card.dart';
import '../../../../core/widgets/icare_skeleton_loader.dart';
import '../../../../core/widgets/icare_status_badge.dart';
import '../../data/datasources/admin_api_service.dart';
import '../../data/models/admin_dashboard_models.dart';
import '../admin_branch_detail_sheet.dart';
import 'admin_responsive.dart';
import 'admin_risk_charts.dart';

class AdminRiskTab extends ConsumerWidget {
  final AdminSize size;
  final AdminRiskQuery riskQuery;
  final AdminPerfQuery perfQuery;

  const AdminRiskTab({
    super.key,
    required this.size,
    required this.riskQuery,
    required this.perfQuery,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final riskAsync = ref.watch(adminRiskHealthProvider(riskQuery));
    final perfAsync = ref.watch(institutionPerformanceProvider(perfQuery));
    final tokens = IcareSurfaceTokens.of(context);

    return riskAsync.when(
      loading: () => const Column(
        children: [
          IcareSkeletonLoader(height: 150),
          SizedBox(height: 16),
          IcareSkeletonLoader(height: 220),
        ],
      ),
      error: (err, _) {
        final errorDetails = AppErrorDetails.from(err);
        return Container(
          padding: const EdgeInsets.all(16),
          margin: const EdgeInsets.symmetric(vertical: 8),
          decoration: BoxDecoration(
            color: tokens.dangerBg,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: tokens.dangerBorder),
          ),
          child: Row(
            children: [
              Icon(Icons.error_outline, color: tokens.dangerDot, size: 20),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  '${errorDetails.title}: ${errorDetails.message}',
                  style: TextStyle(fontSize: 12.5, color: tokens.dangerText),
                ),
              ),
              TextButton(
                onPressed: () => ref.invalidate(adminRiskHealthProvider(riskQuery)),
                child: const Text('Retry', style: TextStyle(fontWeight: FontWeight.w700)),
              ),
            ],
          ),
        );
      },
      data: (risk) {
        final branches = perfAsync.maybeWhen(
          data: (perf) => perf.branchRankings,
          orElse: () => const <BranchPerformanceItemModel>[],
        );
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _buildHeroRiskCard(tokens, risk, size),
            const SizedBox(height: 16),
            _buildRiskMetricsGrid(tokens, risk, size),
            const SizedBox(height: 16),
            _buildAgingBucketsCard(tokens, risk, size),
            const SizedBox(height: 16),
            AdminRiskAnalyticsCharts(
              risk: risk,
              branches: branches,
              size: size,
            ),
            const SizedBox(height: 16),
            AdminLiveTelemetryCard(
              risk: risk,
              size: size,
            ),
            if (branches.isNotEmpty) ...[
              const SizedBox(height: 16),
              _buildBranchRiskBreakdown(context, tokens, branches, size),
            ],
          ],
        );
      },
    );
  }

  Widget _buildHeroRiskCard(
      IcareSurfaceTokens tokens, AdminRiskHealthModel risk, AdminSize size) {
    final parBand = classifyParHealth(risk.parPct);
    final accentColor = parBand.dotColor(tokens);
    final statusLabel = '${parBand.label} • ${parBand.rangeHint}';

    return IcareCard(
      padding: EdgeInsets.all(size.isCompact ? 14 : 18),
      topAccentColor: accentColor,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 12,
            runSpacing: 8,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Loan Health & Overdue Risk Indicators',
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w800,
                      color: tokens.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    'Live arrears exposure, recovery rate, and branch standing ${risk.periodMeta.label.isNotEmpty ? '(${risk.periodMeta.label})' : ''}',
                    style: TextStyle(fontSize: 11.5, color: tokens.textMuted),
                  ),
                ],
              ),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  IcareStatusBadge(
                    label: '${risk.zeroOverdueBranchesCount} Zero-Overdue Branch(es)',
                    variant: IcareBadgeVariant.success,
                    showDot: false,
                  ),
                  IcareStatusBadge(
                    label: '${risk.atRiskBranchesCount} At-Risk Branch(es)',
                    variant: risk.atRiskBranchesCount > 0
                        ? IcareBadgeVariant.warning
                        : IcareBadgeVariant.success,
                    showDot: false,
                  ),
                  IcareStatusBadge(
                    label: statusLabel,
                    variant: parBand.isHealthy
                        ? IcareBadgeVariant.success
                        : (parBand.isWatch
                            ? IcareBadgeVariant.warning
                            : IcareBadgeVariant.danger),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 16),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                '${risk.parPct.toStringAsFixed(1)}%',
                style: TextStyle(
                  fontSize: 28,
                  fontWeight: FontWeight.w900,
                  color: parBand.textColor(tokens),
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Text(
                    'Book: ${CurrencyFormatter.format(risk.totalActiveCredit)} • Overdue Exposure: ${CurrencyFormatter.format(risk.totalOverdueAmount)} (${risk.overdueLoansCount} loans, ${risk.defaultersCount} defaulters) • Recovery Rate: ${risk.recoveryRatePct.toStringAsFixed(1)}%',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: tokens.textSecondary,
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: LinearProgressIndicator(
              value: (risk.parPct / 30.0).clamp(0.03, 1.0),
              minHeight: 7,
              backgroundColor: tokens.surfaceSubtle,
              valueColor: AlwaysStoppedAnimation<Color>(accentColor),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildRiskMetricsGrid(
      IcareSurfaceTokens tokens, AdminRiskHealthModel risk, AdminSize size) {
    final columns = size.isCompact ? 1 : (size.isMedium ? 2 : 4);

    final items = [
      _RiskMetricCardData(
        icon: Icons.restore_outlined,
        label: 'Overdue Repayments Recovered',
        value: CurrencyFormatter.format(risk.totalOverdueRecovered),
        subtitle: '${risk.recoveryEventsCount} recovery payments recorded',
        color: tokens.infoText,
      ),
      _RiskMetricCardData(
        icon: Icons.task_alt_outlined,
        label: 'Full Loan Completions',
        value: CurrencyFormatter.format(risk.fullCompletionsAmount),
        subtitle: '${risk.fullCompletionsCount} loans settled in full',
        color: tokens.successText,
      ),
      _RiskMetricCardData(
        icon: Icons.add_chart_outlined,
        label: 'Excess Cash Collected',
        value: CurrencyFormatter.format(risk.excessCashCollected),
        subtitle: '${risk.excessEventsCount} surplus payments above installment',
        color: tokens.brandPrimary,
      ),
      _RiskMetricCardData(
        icon: Icons.verified_user_outlined,
        label: 'Clients Restored',
        value: '${risk.fullClientRestorations} Borrowers',
        subtitle: 'Cleared from overdue back to good standing',
        color: tokens.textPrimary,
      ),
    ];

    return AdminResponsiveGrid(
      columns: columns,
      crossAxisSpacing: 12,
      mainAxisSpacing: 12,
      children: items.map((item) => _buildRiskMetricTile(tokens, item)).toList(),
    );
  }

  Widget _buildAgingBucketsCard(
      IcareSurfaceTokens tokens, AdminRiskHealthModel risk, AdminSize size) {
    final ab = risk.agingBuckets;
    final total = ab.days1To7 + ab.days8To30 + ab.over30Days;

    return IcareCard(
      padding: EdgeInsets.all(size.isCompact ? 14 : 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.hourglass_bottom_outlined, size: 18, color: tokens.warningDot),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Overdue Exposure Aging Profile',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w800,
                        color: tokens.textPrimary,
                      ),
                    ),
                    Text(
                      'Unpaid overdue installments grouped by days past scheduled due date',
                      style: TextStyle(fontSize: 11.5, color: tokens.textMuted),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          AdminResponsiveGrid(
            columns: size.isCompact ? 1 : 3,
            crossAxisSpacing: 12,
            mainAxisSpacing: 10,
            children: [
              _agingTile(tokens, '1–7 Days Past Due', ab.days1To7, total, tokens.infoDot, tokens.infoText),
              _agingTile(tokens, '8–30 Days Past Due', ab.days8To30, total, tokens.warningDot, tokens.warningText),
              _agingTile(tokens, '30+ Days Critical', ab.over30Days, total, tokens.dangerDot, tokens.dangerText),
            ],
          ),
        ],
      ),
    );
  }

  Widget _agingTile(
    IcareSurfaceTokens tokens,
    String title,
    double amount,
    double total,
    Color dotColor,
    Color textColor,
  ) {
    final share = total > 0 ? (amount / total).clamp(0.0, 1.0) : 0.0;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: tokens.surfaceSubtle,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: tokens.borderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: tokens.textSecondary),
          ),
          const SizedBox(height: 6),
          Text(
            CurrencyFormatter.format(amount),
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w800,
              color: amount > 0 ? textColor : tokens.textMuted,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
          const SizedBox(height: 6),
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              value: share,
              minHeight: 5,
              backgroundColor: tokens.borderSubtle,
              valueColor: AlwaysStoppedAnimation<Color>(dotColor),
            ),
          ),
          const SizedBox(height: 4),
          Text(
            '${(share * 100).toStringAsFixed(0)}% of overdue pool',
            style: TextStyle(fontSize: 10.5, color: tokens.textMuted),
          ),
        ],
      ),
    );
  }

  Widget _buildRiskMetricTile(
      IcareSurfaceTokens tokens, _RiskMetricCardData item) {
    return IcareCard(
      padding: const EdgeInsets.all(14),
      topAccentColor: item.color,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Row(
            children: [
              Icon(item.icon, size: 16, color: item.color),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  item.label,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: tokens.textSecondary,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              item.value,
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w800,
                color: item.color,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
          const SizedBox(height: 4),
          Text(
            item.subtitle,
            style: TextStyle(
              fontSize: 11,
              color: tokens.textLight,
              height: 1.25,
            ),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ),
    );
  }

  Widget _buildBranchRiskBreakdown(
    BuildContext context,
    IcareSurfaceTokens tokens,
    List<BranchPerformanceItemModel> branches,
    AdminSize size,
  ) {
    if (branches.isEmpty) return const SizedBox.shrink();

    final sorted = List<BranchPerformanceItemModel>.from(branches)
      ..sort((a, b) {
        final cmp = b.parPct.compareTo(a.parPct);
        if (cmp != 0) return cmp;
        return b.overdueAmount.compareTo(a.overdueAmount);
      });

    final columns = size.isExpanded ? 2 : 1;

    return IcareCard(
      padding: EdgeInsets.all(size.isCompact ? 14 : 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Branch Overdue & Recovery Risk Breakdown',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        color: tokens.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'Branches ordered by PAR exposure (highest first)',
                      style: TextStyle(fontSize: 11, color: tokens.textMuted),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Text(
                'Tap branch for detail',
                style: TextStyle(fontSize: 11, color: tokens.textMuted),
              ),
            ],
          ),
          const SizedBox(height: 14),
          AdminResponsiveGrid(
            columns: columns,
            crossAxisSpacing: 12,
            mainAxisSpacing: 10,
            children:
                sorted.map((b) => _buildBranchRiskRow(context, tokens, b)).toList(),
          ),
        ],
      ),
    );
  }

  Widget _buildBranchRiskRow(
    BuildContext context,
    IcareSurfaceTokens tokens,
    BranchPerformanceItemModel b,
  ) {
    final parBand = classifyParHealth(b.parPct);
    final statusColor = parBand.textColor(tokens);
    final statusDot = parBand.dotColor(tokens);

    return InkWell(
      onTap: () => AdminBranchDetailSheet.show(
        context,
        branchId: b.branchId,
        branchName: b.branchName,
      ),
      borderRadius: BorderRadius.circular(8),
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: tokens.surfaceSubtle,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: parBand.isHealthy ? tokens.borderSubtle : parBand.borderColor(tokens),
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        b.branchName,
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w700,
                          color: tokens.textPrimary,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                      Text(
                        '${b.areaName} • Manager: ${b.bmName} • ${b.defaultersCount} defaulters',
                        style: TextStyle(fontSize: 11, color: tokens.textMuted),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  decoration: BoxDecoration(
                    color: parBand.backgroundColor(tokens),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    'PAR ${b.parPct.toStringAsFixed(1)}%',
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w800,
                      color: statusColor,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
                const SizedBox(width: 4),
                Icon(Icons.chevron_right, size: 16, color: tokens.textLight),
              ],
            ),
            const SizedBox(height: 8),
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                value: (b.parPct / 25.0).clamp(0.03, 1.0),
                minHeight: 4,
                backgroundColor: tokens.borderSubtle,
                valueColor: AlwaysStoppedAnimation<Color>(statusDot),
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 12,
              runSpacing: 4,
              children: [
                Text(
                  'Overdue: ${CurrencyFormatter.format(b.overdueAmount)}',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: statusColor,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
                Text(
                  'Active Book: ${CurrencyFormatter.format(b.activeCreditBook)}',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: tokens.textSecondary,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
                if (b.overdueRecovered > 0)
                  Text(
                    'Recovered: ${CurrencyFormatter.format(b.overdueRecovered)}',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: tokens.infoText,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _RiskMetricCardData {
  final IconData icon;
  final String label;
  final String value;
  final String subtitle;
  final Color color;

  const _RiskMetricCardData({
    required this.icon,
    required this.label,
    required this.value,
    required this.subtitle,
    required this.color,
  });
}
