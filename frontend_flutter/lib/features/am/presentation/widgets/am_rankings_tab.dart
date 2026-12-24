import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../../core/theme/icare_theme_tokens.dart';
import '../../../../core/utils/currency_formatter.dart';
import '../../../../core/utils/par_health_utils.dart';
import '../../../../core/widgets/icare_card.dart';
import '../../../../core/widgets/icare_data_table.dart';
import '../../../../core/widgets/icare_skeleton_loader.dart';
import '../../../../core/widgets/icare_status_badge.dart';
import '../../../bm/presentation/widgets/um_shared_widgets.dart';

/// Tab 3 — Area Rankings (Branches & Credit Officers within the AM's Area).
/// Peer-based 6-pillar scorecard (25 / 25 / 20 / 15 / 10 / 5, Client Compliance lowest).
/// Zero salary bonus target bars, zero redundant charts.
class AmRankingsTab extends ConsumerStatefulWidget {
  final AsyncValue<Map<String, dynamic>> rankingsAsync;
  final VoidCallback onRetry;
  final bool isMobile;

  const AmRankingsTab({
    super.key,
    required this.rankingsAsync,
    required this.onRetry,
    required this.isMobile,
  });

  @override
  ConsumerState<AmRankingsTab> createState() => _AmRankingsTabState();
}

class _AmRankingsTabState extends ConsumerState<AmRankingsTab> {
  int _scope = 0; // 0 = Branches, 1 = Credit Officers

  @override
  Widget build(BuildContext context) {
    final tokens = IcareSurfaceTokens.of(context);
    return widget.rankingsAsync.when(
      loading: () => const IcareTableSkeleton(rowCount: 5, hasFilterBar: false),
      error: (err, _) => buildUmErrorCard(
        context,
        err,
        onRetry: widget.onRetry,
      ),
      data: (data) {
        final periodLabel = data['period_label']?.toString() ?? 'Selected Period';
        final areaName = data['area_name']?.toString() ?? 'Assigned Region';
        final branches = (data['branch_rankings'] as List<dynamic>? ?? const [])
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
        final officers = (data['officer_rankings'] as List<dynamic>? ?? const [])
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList();

        return IcareCard(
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
                        'Area Performance Rankings — $areaName',
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w800,
                          color: tokens.textPrimary,
                        ),
                      ),
                      Text(
                        'Peer scorecard ($periodLabel): Disbursements 25 · Overdue & Recovery 25 · Collections 20 · Growth 15 · Savings & Assets 10 · Compliance 5.',
                        style: TextStyle(fontSize: 11.5, color: tokens.textMuted),
                      ),
                    ],
                  ),
                  Container(
                    padding: const EdgeInsets.all(3),
                    decoration: BoxDecoration(
                      color: tokens.surfaceSubtle,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: tokens.borderSubtle),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _segBtn(tokens, 0, 'Area Branches (${branches.length})'),
                        _segBtn(tokens, 1, 'Area Credit Officers (${officers.length})'),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              if (_scope == 0)
                _buildLeaderboard(tokens, branches, isBranch: true)
              else
                _buildLeaderboard(tokens, officers, isBranch: false),
            ],
          ),
        );
      },
    );
  }

  Widget _segBtn(IcareSurfaceTokens tokens, int idx, String label) {
    final selected = _scope == idx;
    return InkWell(
      onTap: () => setState(() => _scope = idx),
      borderRadius: BorderRadius.circular(6),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        decoration: BoxDecoration(
          color: selected ? tokens.brandPrimaryDark : Colors.transparent,
          borderRadius: BorderRadius.circular(6),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12,
            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
            color: selected ? Colors.white : tokens.textSecondary,
          ),
        ),
      ),
    );
  }

  Widget _buildLeaderboard(
    IcareSurfaceTokens tokens,
    List<Map<String, dynamic>> rows, {
    required bool isBranch,
  }) {
    if (rows.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 20),
        child: Center(
          child: Text(
            isBranch
                ? 'No branches available to rank in this Area.'
                : 'No credit officers available to rank in this Area.',
            style: TextStyle(fontSize: 13, color: tokens.textMuted),
          ),
        ),
      );
    }

    if (widget.isMobile) {
      return Column(
        children: rows.map((r) {
          final rank = (r['rank'] as num?)?.toInt() ?? 0;
          final name = isBranch
              ? (r['branch_name']?.toString() ?? 'Branch')
              : (r['officer_name']?.toString() ?? r['officer_username']?.toString() ?? 'Officer');
          final sub = isBranch
              ? (r['bm_name']?.toString() ?? 'Unassigned')
              : (r['branch_name']?.toString() ?? '');
          final score = (r['composite_score'] as num?)?.toDouble() ?? 0.0;
          final disb = (r['disb_principal'] as num?)?.toDouble() ?? 0.0;
          final col = (r['collected_amount'] as num?)?.toDouble() ?? 0.0;
          final parPct = (r['par_pct'] as num?)?.toDouble() ?? 0.0;
          final growth = (r['net_member_growth'] as num?)?.toInt() ?? 0;
          final comp = (r['compliance_pct'] as num?)?.toDouble() ?? 0.0;
          final champ = r['zero_overdue_champion'] == true;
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
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    IcareStatusBadge(
                      label: '#$rank',
                      variant: rank == 1
                          ? IcareBadgeVariant.success
                          : IcareBadgeVariant.info,
                    ),
                    Text(
                      name,
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w800,
                        color: tokens.textPrimary,
                      ),
                    ),
                    if (champ)
                      const IcareStatusBadge(
                        label: 'Zero Overdue',
                        variant: IcareBadgeVariant.success,
                      ),
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  sub,
                  style: TextStyle(fontSize: 11.5, color: tokens.textMuted),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 12,
                  runSpacing: 4,
                  children: [
                    Text(
                      'Score: ${score.toStringAsFixed(1)} / 100',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w800,
                        color: tokens.brandPrimary,
                      ),
                    ),
                    Text('Disbursed: ${CurrencyFormatter.formatNaira(disb)}', style: TextStyle(fontSize: 12, color: tokens.textSecondary)),
                    Text('Collected: ${CurrencyFormatter.formatNaira(col)}', style: TextStyle(fontSize: 12, color: tokens.textSecondary)),
                    Text('PAR: ${parPct.toStringAsFixed(1)}%', style: TextStyle(fontSize: 12, color: classifyParHealth(parPct).textColor(tokens))),
                    Text('Growth: ${growth >= 0 ? '+' : ''}$growth', style: TextStyle(fontSize: 12, color: tokens.textSecondary)),
                    Text('Compliance: ${comp.toStringAsFixed(1)}%', style: TextStyle(fontSize: 12, color: tokens.textMuted)),
                  ],
                ),
              ],
            ),
          );
        }).toList(),
      );
    }

    return IcareDataTable(
      minWidth: 960,
      columns: [
        const DataColumn(label: Text('Rank')),
        DataColumn(label: Text(isBranch ? 'Branch' : 'Credit Officer')),
        const DataColumn(label: Text('Score (/100)'), numeric: true),
        const DataColumn(label: Text('Disbursed'), numeric: true),
        const DataColumn(label: Text('Collections'), numeric: true),
        const DataColumn(label: Text('PAR %'), numeric: true),
        const DataColumn(label: Text('Growth'), numeric: true),
        const DataColumn(label: Text('Savings & Assets'), numeric: true),
        const DataColumn(label: Text('Compliance'), numeric: true),
      ],
      rows: rows.map((r) {
        final rank = (r['rank'] as num?)?.toInt() ?? 0;
        final name = isBranch
            ? (r['branch_name']?.toString() ?? 'Branch')
            : (r['officer_name']?.toString() ?? r['officer_username']?.toString() ?? 'Officer');
        final sub = isBranch
            ? (r['bm_name']?.toString() ?? 'Unassigned')
            : (r['branch_name']?.toString() ?? '');
        final score = (r['composite_score'] as num?)?.toDouble() ?? 0.0;
        final disb = (r['disb_principal'] as num?)?.toDouble() ?? 0.0;
        final col = (r['collected_amount'] as num?)?.toDouble() ?? 0.0;
        final parPct = (r['par_pct'] as num?)?.toDouble() ?? 0.0;
        final growth = (r['net_member_growth'] as num?)?.toInt() ?? 0;
        final sav = (r['period_net_savings'] as num?)?.toDouble() ?? 0.0;
        final assets = (r['assets_sold_value'] as num?)?.toDouble() ?? 0.0;
        final comp = (r['compliance_pct'] as num?)?.toDouble() ?? 0.0;
        final champ = r['zero_overdue_champion'] == true;

        return DataRow(
          cells: [
            DataCell(
              IcareStatusBadge(
                label: '#$rank',
                variant: rank == 1
                    ? IcareBadgeVariant.success
                    : IcareBadgeVariant.neutral,
              ),
            ),
            DataCell(
              Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Flexible(
                        child: Text(
                          name,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontWeight: FontWeight.w700,
                            color: tokens.textPrimary,
                          ),
                        ),
                      ),
                      if (champ) ...[
                        const SizedBox(width: 6),
                        const IcareStatusBadge(
                          label: 'Zero Overdue',
                          variant: IcareBadgeVariant.success,
                        ),
                      ],
                    ],
                  ),
                  Text(
                    sub,
                    style: TextStyle(fontSize: 11, color: tokens.textMuted),
                  ),
                ],
              ),
            ),
            DataCell(
              Text(
                score.toStringAsFixed(1),
                style: TextStyle(
                  fontWeight: FontWeight.w800,
                  color: tokens.brandPrimary,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
            DataCell(
              Text(
                CurrencyFormatter.formatNaira(disb),
                style: const TextStyle(
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
            ),
            DataCell(
              Text(
                CurrencyFormatter.formatNaira(col),
                style: const TextStyle(
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
            ),
            DataCell(
              Text(
                '${parPct.toStringAsFixed(1)}%',
                style: TextStyle(
                  fontWeight: FontWeight.w600,
                  color: classifyParHealth(parPct).textColor(tokens),
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
            DataCell(
              Text(
                '${growth >= 0 ? '+' : ''}$growth',
                style: TextStyle(
                  fontWeight: FontWeight.w600,
                  color: growth >= 0 ? tokens.successText : tokens.dangerText,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
            DataCell(
              Text(
                '${CurrencyFormatter.formatNaira(sav)} / ${CurrencyFormatter.formatNaira(assets)}',
                style: const TextStyle(
                  fontSize: 11.5,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
            ),
            DataCell(
              Text(
                '${comp.toStringAsFixed(1)}%',
                style: TextStyle(
                  color: tokens.textMuted,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
          ],
        );
      }).toList(),
    );
  }
}
