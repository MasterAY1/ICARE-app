import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/errors/app_error_formatter.dart';
import '../../../../core/theme/icare_theme_tokens.dart';
import '../../../../core/utils/currency_formatter.dart';
import '../../../../core/utils/par_health_utils.dart';
import '../../../../core/widgets/icare_card.dart';
import '../../../../core/widgets/icare_skeleton_loader.dart';
import '../../../../core/widgets/icare_status_badge.dart';
import '../../../shared/presentation/widgets/overdue_monitor_view.dart';
import '../../data/datasources/admin_api_service.dart';
import '../../data/models/admin_dashboard_models.dart';
import 'admin_responsive.dart';

/// Consolidated Executive Tab 3: Loan Health, Overdues & Recoveries.
/// Combines Hero PAR & Settlements Summary, one compact horizontal stacked
/// Aging Breakdown bar (1-7d / 8-30d / 30+d), and the interactive
/// Area -> Branch -> Carrying Officer drilldown (zero duplicate KPIs, zero
/// filler charts, zero technical telemetry).
class AdminRiskTab extends ConsumerWidget {
  final AdminSize size;
  final AdminRiskQuery riskQuery;
  final String externalPeriod;
  final int externalYear;
  final int externalMonth;
  final String externalBusinessDate;

  const AdminRiskTab({
    super.key,
    required this.size,
    required this.riskQuery,
    required this.externalPeriod,
    required this.externalYear,
    required this.externalMonth,
    required this.externalBusinessDate,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final riskAsync = ref.watch(adminRiskHealthProvider(riskQuery));
    final tokens = IcareSurfaceTokens.of(context);

    return riskAsync.when(
      loading: () => const Column(
        children: [
          IcareSkeletonLoader(height: 150),
          SizedBox(height: 14),
          IcareSkeletonLoader(height: 90),
          SizedBox(height: 14),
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
      data: (risk) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildHeroSummaryStrip(tokens, risk, size),
          const SizedBox(height: 14),
          _buildCompactAgingBarCard(tokens, risk, size),
          const SizedBox(height: 14),
          OverdueMonitorView(
            embedded: true,
            hideSummaryStrip: true,
            externalPeriod: externalPeriod,
            externalYear: externalYear,
            externalMonth: externalMonth,
            externalBusinessDate: externalBusinessDate,
          ),
        ],
      ),
    );
  }

  Widget _buildHeroSummaryStrip(
    IcareSurfaceTokens tokens,
    AdminRiskHealthModel risk,
    AdminSize size,
  ) {
    final parBand = classifyParHealth(risk.parPct);
    final accentColor = parBand.dotColor(tokens);

    return IcareCard(
      padding: EdgeInsets.all(size.isCompact ? 14 : 18),
      topAccentColor: accentColor,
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
                    'Loan Health & Credit Quality Summary',
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w800,
                      color: tokens.textPrimary,
                    ),
                  ),
                  Text(
                    risk.periodMeta.label.isNotEmpty
                        ? 'Live institutional arrears, recoveries, completions & excess cash (${risk.periodMeta.label})'
                        : 'Live institutional arrears, recoveries, completions & excess cash',
                    style: TextStyle(fontSize: 11.5, color: tokens.textMuted),
                  ),
                ],
              ),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  IcareStatusBadge(
                    label: '${risk.zeroOverdueBranchesCount} Clean Branch(es)',
                    variant: IcareBadgeVariant.success,
                    showDot: false,
                  ),
                  IcareStatusBadge(
                    label: '${risk.atRiskBranchesCount} At-Risk Branch(es)',
                    variant: risk.atRiskBranchesCount > 0 ? IcareBadgeVariant.warning : IcareBadgeVariant.success,
                    showDot: false,
                  ),
                  IcareStatusBadge(
                    label: '${parBand.label} (${parBand.rangeHint})',
                    variant: parBand.isHealthy
                        ? IcareBadgeVariant.success
                        : (parBand.isWatch ? IcareBadgeVariant.warning : IcareBadgeVariant.danger),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 14),
          AdminResponsiveGrid(
            columns: size.isCompact ? 1 : (size.isMedium ? 2 : 5),
            crossAxisSpacing: 10,
            mainAxisSpacing: 10,
            children: [
              _summaryTile(
                tokens,
                'Active Credit Book',
                CurrencyFormatter.format(risk.totalActiveCredit),
                '${risk.activeLoansCount} open • ${risk.defaultersCount} defaulters',
                tokens.textPrimary,
              ),
              _summaryTile(
                tokens,
                'Portfolio at Risk',
                '${risk.parPct.toStringAsFixed(1)}%',
                '${parBand.label} band',
                parBand.textColor(tokens),
              ),
              _summaryTile(
                tokens,
                'Total Overdue Pool',
                CurrencyFormatter.format(risk.totalOverdueAmount),
                '${risk.overdueLoansCount} overdue loan(s)',
                risk.totalOverdueAmount > 0 ? tokens.dangerText : tokens.successText,
              ),
              _summaryTile(
                tokens,
                'Overdue Recovered',
                CurrencyFormatter.format(risk.totalOverdueRecovered),
                '${risk.recoveryRatePct.toStringAsFixed(1)}% rate • ${risk.fullClientRestorations} restored',
                tokens.infoText,
              ),
              _summaryTile(
                tokens,
                'Completions & Excess',
                CurrencyFormatter.format(risk.fullCompletionsAmount),
                '${risk.fullCompletionsCount} settled • Excess ${CurrencyFormatter.format(risk.excessCashCollected)}',
                tokens.successText,
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _summaryTile(
    IcareSurfaceTokens tokens,
    String label,
    String value,
    String sub,
    Color valueColor,
  ) {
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
            label,
            style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: tokens.textMuted),
            overflow: TextOverflow.ellipsis,
          ),
          const SizedBox(height: 5),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              value,
              style: TextStyle(
                fontSize: 16.5,
                fontWeight: FontWeight.w800,
                color: valueColor,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
          const SizedBox(height: 3),
          Text(
            sub,
            style: TextStyle(fontSize: 10.5, color: tokens.textLight),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ),
    );
  }

  Widget _buildCompactAgingBarCard(
    IcareSurfaceTokens tokens,
    AdminRiskHealthModel risk,
    AdminSize size,
  ) {
    final ab = risk.agingBuckets;
    final total = ab.days1To7 + ab.days8To30 + ab.over30Days;

    int flexFor(double amt) {
      if (total <= 0 || amt <= 0) return 0;
      final pct = (amt / total * 1000).round();
      return pct < 25 ? 25 : pct;
    }

    final f1 = flexFor(ab.days1To7);
    final f2 = flexFor(ab.days8To30);
    final f3 = flexFor(ab.over30Days);

    return IcareCard(
      padding: EdgeInsets.all(size.isCompact ? 14 : 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.hourglass_bottom_outlined, size: 17, color: tokens.warningDot),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Overdue Aging Distribution',
                  style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800, color: tokens.textPrimary),
                ),
              ),
              Text(
                CurrencyFormatter.format(total),
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w800,
                  color: total > 0 ? tokens.dangerText : tokens.successText,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: SizedBox(
              height: 14,
              child: total <= 0
                  ? Container(
                      color: tokens.surfaceSubtle,
                      alignment: Alignment.center,
                    )
                  : Row(
                      children: [
                        if (f1 > 0) Expanded(flex: f1, child: Container(color: tokens.infoDot)),
                        if (f2 > 0) Expanded(flex: f2, child: Container(color: tokens.warningDot)),
                        if (f3 > 0) Expanded(flex: f3, child: Container(color: tokens.dangerDot)),
                      ],
                    ),
            ),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 12,
            runSpacing: 8,
            children: [
              _agingChip(tokens, '1-7 Days', ab.days1To7, ab.days1To7Count, total, tokens.infoDot, tokens.infoText),
              _agingChip(tokens, '8-30 Days', ab.days8To30, ab.days8To30Count, total, tokens.warningDot, tokens.warningText),
              _agingChip(tokens, '30+ Days (Default Risk)', ab.over30Days, ab.over30DaysCount, total, tokens.dangerDot, tokens.dangerText),
            ],
          ),
        ],
      ),
    );
  }

  Widget _agingChip(
    IcareSurfaceTokens tokens,
    String label,
    double amount,
    int loanCount,
    double total,
    Color dotColor,
    Color textColor,
  ) {
    final pct = total > 0 ? (amount / total * 100.0) : 0.0;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: tokens.surfaceSubtle,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: tokens.borderSubtle),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(width: 8, height: 8, decoration: BoxDecoration(color: dotColor, shape: BoxShape.circle)),
          const SizedBox(width: 6),
          Flexible(
            child: Text.rich(
              TextSpan(
                children: [
                  TextSpan(
                    text: '$label: ',
                    style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: tokens.textSecondary),
                  ),
                  TextSpan(
                    text: '${CurrencyFormatter.format(amount)} ($loanCount loan${loanCount == 1 ? '' : 's'} • ${pct.toStringAsFixed(0)}%)',
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w800,
                      color: amount > 0 ? textColor : tokens.textMuted,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
