import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/errors/app_error_formatter.dart';
import '../../../../core/theme/icare_motion.dart';
import '../../../../core/theme/icare_theme_tokens.dart';
import '../../../../core/utils/currency_formatter.dart';
import '../../../../core/utils/par_health_utils.dart';
import '../../../../core/widgets/icare_card.dart';
import '../../../../core/widgets/icare_skeleton_loader.dart';
import '../../../../core/widgets/icare_status_badge.dart';
import '../../data/datasources/admin_api_service.dart';
import '../../data/models/admin_dashboard_models.dart';
import '../admin_branch_detail_sheet.dart';
import 'admin_rankings_charts.dart';
import 'admin_responsive.dart';

class AdminRankingsTab extends ConsumerStatefulWidget {
  final AdminSize size;
  final AdminPerfQuery query;

  const AdminRankingsTab({
    super.key,
    required this.size,
    required this.query,
  });

  @override
  ConsumerState<AdminRankingsTab> createState() => _AdminRankingsTabState();
}

class _AdminRankingsTabState extends ConsumerState<AdminRankingsTab> {
  int _compactSectionIndex = 0;
  bool _showAllBranches = true;
  bool _showAllOfficers = false;
  String _search = '';
  String _areaFilter = 'ALL';
  String _sortBy = 'score'; // score | disbursed | overdue | growth | assets
  final _searchCtrl = TextEditingController();

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  List<BranchPerformanceItemModel> _filterAndSortBranches(
      List<BranchPerformanceItemModel> items) {
    final list = items.where((b) {
      if (_areaFilter != 'ALL' && b.areaName != _areaFilter) return false;
      if (_search.isEmpty) return true;
      return b.branchName.toLowerCase().contains(_search) ||
          b.branchCode.toLowerCase().contains(_search) ||
          b.areaName.toLowerCase().contains(_search) ||
          b.bmName.toLowerCase().contains(_search);
    }).toList();

    list.sort((a, b) {
      switch (_sortBy) {
        case 'disbursed':
          return b.disbPrincipal.compareTo(a.disbPrincipal);
        case 'overdue':
          return b.overdueAmount.compareTo(a.overdueAmount);
        case 'growth':
          return b.netMemberGrowth.compareTo(a.netMemberGrowth);
        case 'assets':
          return b.assetsSoldValue.compareTo(a.assetsSoldValue);
        default:
          return b.compositeScore.compareTo(a.compositeScore);
      }
    });
    return list;
  }

  List<OfficerPerformanceItemModel> _filterAndSortOfficers(
      List<OfficerPerformanceItemModel> items) {
    final list = items.where((o) {
      if (_search.isEmpty) return true;
      return o.officerName.toLowerCase().contains(_search) ||
          o.branchName.toLowerCase().contains(_search) ||
          o.officerUsername.toLowerCase().contains(_search);
    }).toList();

    list.sort((a, b) {
      switch (_sortBy) {
        case 'disbursed':
          return b.disbPrincipal.compareTo(a.disbPrincipal);
        case 'overdue':
          return b.overdueAmount.compareTo(a.overdueAmount);
        case 'growth':
          return b.netMemberGrowth.compareTo(a.netMemberGrowth);
        case 'assets':
          return b.assetsSoldValue.compareTo(a.assetsSoldValue);
        default:
          return b.compositeScore.compareTo(a.compositeScore);
      }
    });
    return list;
  }

  @override
  Widget build(BuildContext context) {
    final perfAsync = ref.watch(institutionPerformanceProvider(widget.query));
    final tokens = IcareSurfaceTokens.of(context);

    return perfAsync.when(
      loading: () => const Column(
        children: [
          IcareSkeletonLoader(height: 200),
          SizedBox(height: 14),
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
                onPressed: () =>
                    ref.invalidate(institutionPerformanceProvider(widget.query)),
                child: const Text('Retry',
                    style: TextStyle(fontWeight: FontWeight.w700)),
              ),
            ],
          ),
        );
      },
      data: (data) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildToolbar(tokens, data),
          const SizedBox(height: 14),
          _buildRankingsContent(context, tokens, data, widget.size),
        ],
      ),
    );
  }

  Widget _buildToolbar(
      IcareSurfaceTokens tokens, InstitutionPerformanceModel data) {
    final areas = data.branchRankings
        .map((b) => b.areaName)
        .where((a) => a.isNotEmpty)
        .toSet()
        .toList()
      ..sort();
    final bt = data.targets;
    final pLabel = data.periodMeta.label.isNotEmpty
        ? data.periodMeta.label
        : (data.period == 'today'
            ? 'Today'
            : (data.period == 'month' ? 'Monthly' : 'YTD'));

    return IcareCard(
      padding: const EdgeInsets.all(14),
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
                    'Branch & Officer League Rankings — $pLabel',
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w800,
                      color: tokens.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    'Zero-Overdue Champion priority (35 pts) • Disbursement Bonus Target (20 pts) • Schedule Compliance (20 pts) • Net Member Growth (15 pts) • Assets Sold (10 pts)',
                    style: TextStyle(fontSize: 11, color: tokens.textMuted),
                  ),
                ],
              ),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  IcareStatusBadge(
                    label:
                        'Branch Target: ${CurrencyFormatter.formatNaira(bt.branchPeriodTarget)} (${bt.branchesQualified}/${data.branchRankings.length} met)',
                    variant: IcareBadgeVariant.success,
                    showDot: false,
                  ),
                  IcareStatusBadge(
                    label:
                        'Officer Target: ${CurrencyFormatter.formatNaira(bt.coPeriodTarget)} (${bt.officersQualified}/${data.officerRankings.length} met)',
                    variant: IcareBadgeVariant.info,
                    showDot: false,
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              SizedBox(
                width: widget.size.isCompact ? double.infinity : 250,
                child: TextField(
                  controller: _searchCtrl,
                  onChanged: (v) =>
                      setState(() => _search = v.trim().toLowerCase()),
                  decoration: InputDecoration(
                    isDense: true,
                    hintText: 'Search branch, area, manager, or officer...',
                    prefixIcon: const Icon(Icons.search, size: 16),
                    filled: true,
                    fillColor: tokens.surfaceSubtle,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(8),
                      borderSide: BorderSide(color: tokens.borderSubtle),
                    ),
                    contentPadding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                  ),
                ),
              ),
              if (areas.length > 1)
                Container(
                  width: widget.size.isCompact ? double.infinity : null,
                  height: 36,
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  decoration: BoxDecoration(
                    color: tokens.surfaceSubtle,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: tokens.borderSubtle),
                  ),
                  child: DropdownButtonHideUnderline(
                    child: DropdownButton<String>(
                      isExpanded: widget.size.isCompact,
                      value: areas.contains(_areaFilter) ? _areaFilter : 'ALL',
                      dropdownColor: tokens.surfaceElevated,
                      items: [
                        const DropdownMenuItem(
                            value: 'ALL',
                            child: Text('All Areas',
                                overflow: TextOverflow.ellipsis)),
                        ...areas.map((a) => DropdownMenuItem(
                            value: a,
                            child: Text(a, overflow: TextOverflow.ellipsis))),
                      ],
                      onChanged: (v) =>
                          setState(() => _areaFilter = v ?? 'ALL'),
                    ),
                  ),
                ),
              Container(
                width: widget.size.isCompact ? double.infinity : null,
                height: 36,
                padding: const EdgeInsets.symmetric(horizontal: 10),
                decoration: BoxDecoration(
                  color: tokens.surfaceSubtle,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: tokens.borderSubtle),
                ),
                child: DropdownButtonHideUnderline(
                  child: DropdownButton<String>(
                    isExpanded: widget.size.isCompact,
                    value: _sortBy,
                    dropdownColor: tokens.surfaceElevated,
                    items: const [
                      DropdownMenuItem(
                          value: 'score',
                          child: Text('Sort: Composite Score',
                              overflow: TextOverflow.ellipsis)),
                      DropdownMenuItem(
                          value: 'disbursed',
                          child: Text('Sort: Disbursements',
                              overflow: TextOverflow.ellipsis)),
                      DropdownMenuItem(
                          value: 'overdue',
                          child: Text('Sort: Overdue Exposure',
                              overflow: TextOverflow.ellipsis)),
                      DropdownMenuItem(
                          value: 'growth',
                          child: Text('Sort: Net Member Growth',
                              overflow: TextOverflow.ellipsis)),
                      DropdownMenuItem(
                          value: 'assets',
                          child: Text('Sort: Assets Sold',
                              overflow: TextOverflow.ellipsis)),
                    ],
                    onChanged: (v) => setState(() => _sortBy = v ?? 'score'),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildRankingsContent(
    BuildContext context,
    IcareSurfaceTokens tokens,
    InstitutionPerformanceModel data,
    AdminSize size,
  ) {
    final branches = _filterAndSortBranches(data.branchRankings);
    final officers = _filterAndSortOfficers(data.officerRankings);
    final chartsSection = AdminRankingsAnalyticsSection(
      performance: data,
      size: size,
    );

    if (size.isCompact) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          chartsSection,
          const SizedBox(height: 14),
          _buildCompactSubToggle(tokens, branches.length, officers.length),
          const SizedBox(height: 12),
          if (_compactSectionIndex == 0)
            _buildBranchesCardSection(context, tokens, branches,
                columns: 1, initialLimit: 12)
          else
            _buildOfficersCardSection(tokens, officers,
                columns: 1, initialLimit: 10),
        ],
      );
    }

    if (size.isMedium) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          chartsSection,
          const SizedBox(height: 18),
          _buildBranchesCardSection(context, tokens, branches,
              columns: 2, initialLimit: 16),
          const SizedBox(height: 18),
          _buildOfficersCardSection(tokens, officers,
              columns: 2, initialLimit: 12),
        ],
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        chartsSection,
        const SizedBox(height: 18),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: _buildBranchesCardSection(context, tokens, branches,
                  columns: 1, initialLimit: 25),
            ),
            const SizedBox(width: 18),
            Expanded(
              child: _buildOfficersCardSection(tokens, officers,
                  columns: 1, initialLimit: 15),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildCompactSubToggle(
      IcareSurfaceTokens tokens, int branchCount, int officerCount) {
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: tokens.surfaceSubtle,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: tokens.borderSubtle),
      ),
      child: Row(
        children: [
          Expanded(
            child: InkWell(
              onTap: () => setState(() => _compactSectionIndex = 0),
              borderRadius: BorderRadius.circular(6),
              child: Container(
                padding: const EdgeInsets.symmetric(vertical: 8),
                decoration: BoxDecoration(
                  color: _compactSectionIndex == 0
                      ? tokens.surface
                      : Colors.transparent,
                  borderRadius: BorderRadius.circular(6),
                ),
                alignment: Alignment.center,
                child: Text(
                  'Branches ($branchCount)',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: _compactSectionIndex == 0
                        ? FontWeight.w700
                        : FontWeight.w500,
                    color: _compactSectionIndex == 0
                        ? tokens.textPrimary
                        : tokens.textMuted,
                  ),
                ),
              ),
            ),
          ),
          Expanded(
            child: InkWell(
              onTap: () => setState(() => _compactSectionIndex = 1),
              borderRadius: BorderRadius.circular(6),
              child: Container(
                padding: const EdgeInsets.symmetric(vertical: 8),
                decoration: BoxDecoration(
                  color: _compactSectionIndex == 1
                      ? tokens.surface
                      : Colors.transparent,
                  borderRadius: BorderRadius.circular(6),
                ),
                alignment: Alignment.center,
                child: Text(
                  'Credit Officers ($officerCount)',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: _compactSectionIndex == 1
                        ? FontWeight.w700
                        : FontWeight.w500,
                    color: _compactSectionIndex == 1
                        ? tokens.textPrimary
                        : tokens.textMuted,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBranchesCardSection(
    BuildContext context,
    IcareSurfaceTokens tokens,
    List<BranchPerformanceItemModel> branches, {
    required int columns,
    required int initialLimit,
  }) {
    final hasMore = branches.length > initialLimit;
    final displayed =
        _showAllBranches ? branches : branches.take(initialLimit).toList();

    return IcareCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(
                child: Text(
                  'Branch Performance Rankings (${branches.length})',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    color: tokens.textPrimary,
                  ),
                ),
              ),
              Text(
                'Tap branch for detail',
                style: TextStyle(fontSize: 11, color: tokens.textMuted),
              ),
            ],
          ),
          const SizedBox(height: 12),
          if (branches.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 16),
              child: Center(
                child: Text(
                  'No branch rankings match the selected filters.',
                  style: TextStyle(fontSize: 12, color: tokens.textLight),
                ),
              ),
            )
          else ...[
            AdminResponsiveGrid(
              columns: columns,
              crossAxisSpacing: 12,
              mainAxisSpacing: 10,
              children: displayed
                  .map((b) => _buildBranchRankCard(context, tokens, b))
                  .toList(),
            ),
            if (hasMore) ...[
              const SizedBox(height: 12),
              Center(
                child: TextButton.icon(
                  onPressed: () =>
                      setState(() => _showAllBranches = !_showAllBranches),
                  icon: Icon(
                    _showAllBranches ? Icons.expand_less : Icons.expand_more,
                    size: 16,
                  ),
                  label: Text(
                    _showAllBranches
                        ? 'Show Top $initialLimit'
                        : 'Show All (${branches.length})',
                    style: const TextStyle(
                        fontSize: 12, fontWeight: FontWeight.w700),
                  ),
                ),
              ),
            ],
          ],
        ],
      ),
    );
  }

  Widget _buildBranchRankCard(
    BuildContext context,
    IcareSurfaceTokens tokens,
    BranchPerformanceItemModel b,
  ) {
    final score = b.compositeScore.clamp(0.0, 100.0);
    final parBand = classifyParHealth(b.parPct);
    final s = b.scorecard;
    final growthSign = b.netMemberGrowth > 0 ? '+' : '';
    final targetRatio = b.disbursementTarget > 0
        ? (b.disbPrincipal / b.disbursementTarget).clamp(0.0, 1.0)
        : 0.0;

    return IcareTactileScale(
      child: InkWell(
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
              color: b.zeroOverdueChampion
                  ? tokens.successBorder
                  : tokens.borderSubtle,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 26,
                    height: 26,
                    decoration: BoxDecoration(
                      color: b.rank <= 3
                          ? tokens.brandPrimaryDark
                          : tokens.borderSubtle,
                      shape: BoxShape.circle,
                    ),
                    child: Center(
                      child: Text(
                        '${b.rank}',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w800,
                          color: b.rank <= 3
                              ? Colors.white
                              : tokens.textSecondary,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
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
                          '${b.areaName} • Manager: ${b.bmName} • ${b.activeLoansCount} active loans',
                          style:
                              TextStyle(fontSize: 11, color: tokens.textMuted),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    decoration: BoxDecoration(
                      color: tokens.successBg,
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(color: tokens.successBorder),
                    ),
                    child: Text(
                      '${score.toStringAsFixed(1)}/100',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w800,
                        color: tokens.successText,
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
                  value: (score / 100.0).clamp(0.03, 1.0),
                  minHeight: 5,
                  backgroundColor: tokens.borderSubtle,
                  valueColor: AlwaysStoppedAnimation<Color>(tokens.successDot),
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 4,
                children: [
                  _buildMetricInline(
                    tokens,
                    'Disbursed',
                    '${CurrencyFormatter.formatNaira(b.disbPrincipal)} / ${CurrencyFormatter.formatNaira(b.disbursementTarget)} (${b.targetAchievementPct.toStringAsFixed(0)}%)',
                    b.bonusQualified ? tokens.successText : tokens.textPrimary,
                  ),
                  _buildMetricInline(
                    tokens,
                    'Compliance',
                    '${b.compliancePct.toStringAsFixed(0)}%',
                    tokens.brandPrimary,
                  ),
                  _buildMetricInline(
                    tokens,
                    'PAR',
                    '${b.parPct.toStringAsFixed(1)}%',
                    parBand.textColor(tokens),
                  ),
                  _buildMetricInline(
                    tokens,
                    'Net Growth',
                    '$growthSign${b.netMemberGrowth} (+${b.newMembersRegistered}/-${b.closedMembers})',
                    b.netMemberGrowth >= 0
                        ? tokens.infoText
                        : tokens.dangerText,
                  ),
                  _buildMetricInline(
                    tokens,
                    'Assets Sold',
                    '${b.assetsSoldUnits} (${CurrencyFormatter.formatNaira(b.assetsSoldValue)})',
                    tokens.textSecondary,
                  ),
                  if (b.overdueAmount > 0)
                    _buildMetricInline(
                      tokens,
                      'Overdue',
                      CurrencyFormatter.formatNaira(b.overdueAmount),
                      tokens.dangerText,
                    ),
                  if (b.overdueRecovered > 0)
                    _buildMetricInline(
                      tokens,
                      'Recovered',
                      '${CurrencyFormatter.formatNaira(b.overdueRecovered)} (${b.recoveryRatePct.toStringAsFixed(0)}%)',
                      tokens.infoText,
                    ),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(4),
                      child: LinearProgressIndicator(
                        value: targetRatio,
                        minHeight: 4,
                        backgroundColor: tokens.borderSubtle,
                        valueColor: AlwaysStoppedAnimation<Color>(
                          b.bonusQualified ? tokens.successDot : tokens.infoDot,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  if (b.bonusQualified)
                    const IcareStatusBadge(
                      label: 'Bonus Target Met',
                      variant: IcareBadgeVariant.success,
                      showDot: false,
                    ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                '5-Pillar Scores: Overdue/Rec ${s.overdueRecoveryScore.toStringAsFixed(1)}/35 • Disb ${s.capitalDeploymentScore.toStringAsFixed(1)}/20 • Comply ${s.repaymentComplianceScore.toStringAsFixed(1)}/20 • Growth ${s.borrowerOutreachScore.toStringAsFixed(1)}/15 • Assets ${s.assetSalesScore.toStringAsFixed(1)}/10',
                style: TextStyle(fontSize: 10.5, color: tokens.textMuted),
              ),
              if (b.preventionTier.isNotEmpty &&
                  b.preventionTier != 'INACTIVE') ...[
                const SizedBox(height: 6),
                _buildPreventionTierBadge(
                  b.preventionTier,
                  b.recoveryRatePct,
                  zeroChamp: b.zeroOverdueChampion,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildOfficersCardSection(
    IcareSurfaceTokens tokens,
    List<OfficerPerformanceItemModel> officers, {
    required int columns,
    required int initialLimit,
  }) {
    final hasMore = officers.length > initialLimit;
    final displayed =
        _showAllOfficers ? officers : officers.take(initialLimit).toList();

    return IcareCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(
                child: Text(
                  'Credit Officer Rankings',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    color: tokens.textPrimary,
                  ),
                ),
              ),
              Text(
                '${officers.length} Officers',
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: tokens.textMuted,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          if (officers.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 16),
              child: Center(
                child: Text(
                  'No officer rankings match the selected filters.',
                  style: TextStyle(fontSize: 12, color: tokens.textLight),
                ),
              ),
            )
          else ...[
            AdminResponsiveGrid(
              columns: columns,
              crossAxisSpacing: 12,
              mainAxisSpacing: 10,
              children:
                  displayed.map((o) => _buildOfficerRankCard(tokens, o)).toList(),
            ),
            if (hasMore) ...[
              const SizedBox(height: 12),
              Center(
                child: TextButton.icon(
                  onPressed: () =>
                      setState(() => _showAllOfficers = !_showAllOfficers),
                  icon: Icon(
                    _showAllOfficers ? Icons.expand_less : Icons.expand_more,
                    size: 16,
                  ),
                  label: Text(
                    _showAllOfficers
                        ? 'Show Top $initialLimit'
                        : 'Show All (${officers.length})',
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  style: TextButton.styleFrom(
                    foregroundColor: tokens.brandPrimary,
                  ),
                ),
              ),
            ],
          ],
        ],
      ),
    );
  }

  Widget _buildOfficerRankCard(
      IcareSurfaceTokens tokens, OfficerPerformanceItemModel o) {
    final score = o.compositeScore.clamp(0.0, 100.0);
    final parBand = classifyParHealth(o.parPct);
    final s = o.scorecard;
    final growthSign = o.netMemberGrowth > 0 ? '+' : '';

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: tokens.surfaceSubtle,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: o.zeroOverdueChampion
              ? tokens.successBorder
              : tokens.borderSubtle,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                decoration: BoxDecoration(
                  color: o.rank <= 3
                      ? tokens.brandPrimaryDark
                      : tokens.borderSubtle,
                  borderRadius: BorderRadius.circular(5),
                ),
                child: Text(
                  '#${o.rank}',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w800,
                    color: o.rank <= 3 ? Colors.white : tokens.textSecondary,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      o.officerName,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: tokens.textPrimary,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                    Text(
                      '${o.branchName} • ${o.activeLoansCount} loans • ${o.totalClients} clients',
                      style: TextStyle(fontSize: 11, color: tokens.textMuted),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Text(
                '${score.toStringAsFixed(1)}/100',
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w800,
                  color: tokens.successText,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              value: (score / 100.0).clamp(0.03, 1.0),
              minHeight: 4,
              backgroundColor: tokens.borderSubtle,
              valueColor: AlwaysStoppedAnimation<Color>(tokens.successDot),
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 10,
            runSpacing: 4,
            children: [
              _buildMetricInline(
                tokens,
                'Disbursed',
                '${CurrencyFormatter.formatNaira(o.disbPrincipal)} / ${CurrencyFormatter.formatNaira(o.disbursementTarget)} (${o.targetAchievementPct.toStringAsFixed(0)}%)',
                o.bonusQualified ? tokens.successText : tokens.textPrimary,
              ),
              _buildMetricInline(
                tokens,
                'Compliance',
                '${o.compliancePct.toStringAsFixed(0)}%',
                tokens.brandPrimary,
              ),
              _buildMetricInline(
                tokens,
                'PAR',
                '${o.parPct.toStringAsFixed(1)}%',
                parBand.textColor(tokens),
              ),
              _buildMetricInline(
                tokens,
                'Net Growth',
                '$growthSign${o.netMemberGrowth} (+${o.newMembersRegistered}/-${o.closedMembers})',
                o.netMemberGrowth >= 0 ? tokens.infoText : tokens.dangerText,
              ),
              _buildMetricInline(
                tokens,
                'Assets Sold',
                '${o.assetsSoldUnits} (${CurrencyFormatter.formatNaira(o.assetsSoldValue)})',
                tokens.textSecondary,
              ),
              if (o.overdueAmount > 0)
                _buildMetricInline(
                  tokens,
                  'Overdue',
                  CurrencyFormatter.formatNaira(o.overdueAmount),
                  tokens.dangerText,
                ),
              if (o.overdueRecovered > 0)
                _buildMetricInline(
                  tokens,
                  'Recovered',
                  '${CurrencyFormatter.formatNaira(o.overdueRecovered)} (${o.recoveryRatePct.toStringAsFixed(0)}%)',
                  tokens.infoText,
                ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            'Pillars: Overdue/Rec ${s.overdueRecoveryScore.toStringAsFixed(1)}/35 • Disb ${s.capitalDeploymentScore.toStringAsFixed(1)}/20 • Comply ${s.repaymentComplianceScore.toStringAsFixed(1)}/20 • Growth ${s.borrowerOutreachScore.toStringAsFixed(1)}/15 • Assets ${s.assetSalesScore.toStringAsFixed(1)}/10',
            style: TextStyle(fontSize: 10.5, color: tokens.textMuted),
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 4,
            children: [
              if (o.bonusQualified)
                const IcareStatusBadge(
                  label: 'Bonus Target Met',
                  variant: IcareBadgeVariant.success,
                  showDot: false,
                ),
              if (o.preventionTier.isNotEmpty && o.preventionTier != 'INACTIVE')
                _buildPreventionTierBadge(
                  o.preventionTier,
                  o.recoveryRatePct,
                  zeroChamp: o.zeroOverdueChampion,
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildPreventionTierBadge(
    String tier,
    double recoveryRatePct, {
    bool zeroChamp = false,
  }) {
    final upper = tier.toUpperCase();
    if (zeroChamp ||
        upper == 'ZERO_OVERDUE_CHAMPION' ||
        upper == 'ZERO_OVERDUE_EXCELLENCE') {
      return const IcareStatusBadge(
        label: 'Zero-Overdue Champion (35/35)',
        variant: IcareBadgeVariant.success,
        showDot: false,
      );
    }
    if (upper == 'RECOVERING') {
      return IcareStatusBadge(
        label: 'Recovering (${recoveryRatePct.toStringAsFixed(0)}% Rate)',
        variant: IcareBadgeVariant.warning,
        showDot: false,
      );
    }
    return const IcareStatusBadge(
      label: 'Unrecovered Overdue',
      variant: IcareBadgeVariant.danger,
      showDot: false,
    );
  }

  Widget _buildMetricInline(
      IcareSurfaceTokens tokens, String label, String value, Color valueColor) {
    return Text.rich(
      TextSpan(
        text: '$label: ',
        style: TextStyle(fontSize: 11, color: tokens.textMuted),
        children: [
          TextSpan(
            text: value,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w700,
              color: valueColor,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
      softWrap: true,
    );
  }
}
