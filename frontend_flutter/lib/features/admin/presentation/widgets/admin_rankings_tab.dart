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
import 'admin_responsive.dart';

class AdminRankingsTab extends ConsumerStatefulWidget {
  final AdminSize size;
  final AdminPerfQuery query;
  final bool isFinanceManager;
  final bool canManageBf;

  const AdminRankingsTab({
    super.key,
    required this.size,
    required this.query,
    this.isFinanceManager = false,
    this.canManageBf = false,
  });

  @override
  ConsumerState<AdminRankingsTab> createState() => _AdminRankingsTabState();
}

class _AdminRankingsTabState extends ConsumerState<AdminRankingsTab> {
  // 0 = Areas, 1 = Branches, 2 = Credit Officers
  int _scopeIndex = 0;
  bool _showAllBranches = true;
  bool _showAllOfficers = false;
  String _search = '';
  String _areaFilter = 'ALL';
  String _sortBy = 'score'; // score | disbursed | collections | overdue | growth | assets
  final _searchCtrl = TextEditingController();

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  List<AreaPerformanceItemModel> _filterAndSortAreas(
    List<AreaPerformanceItemModel> items,
  ) {
    final list = items.where((a) {
      if (_search.isEmpty) return true;
      return a.areaName.toLowerCase().contains(_search) ||
          a.areaManagerName.toLowerCase().contains(_search);
    }).toList();

    list.sort((a, b) {
      switch (_sortBy) {
        case 'disbursed':
          return b.disbPrincipal.compareTo(a.disbPrincipal);
        case 'collections':
          return b.collectedAmount.compareTo(a.collectedAmount);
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

  List<BranchPerformanceItemModel> _filterAndSortBranches(
    List<BranchPerformanceItemModel> items,
  ) {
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
        case 'collections':
          return b.collectedAmount.compareTo(a.collectedAmount);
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
    List<OfficerPerformanceItemModel> items,
  ) {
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
        case 'collections':
          return b.collectedAmount.compareTo(a.collectedAmount);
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
          IcareSkeletonLoader(height: 150),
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
        final showBonus =
            widget.isFinanceManager && data.showBonusTargets && data.targets != null;
        final areas = _filterAndSortAreas(data.areaRankings);
        final branches = _filterAndSortBranches(data.branchRankings);
        final officers = _filterAndSortOfficers(data.officerRankings);

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _buildToolbar(tokens, data, showBonus),
            const SizedBox(height: 12),
            _buildScopeSwitcher(
              tokens,
              areas.length,
              branches.length,
              officers.length,
            ),
            const SizedBox(height: 14),
            if (_scopeIndex == 0)
              _buildAreasSection(tokens, areas, widget.size)
            else if (_scopeIndex == 1)
              _buildBranchesSection(context, tokens, branches, widget.size, showBonus)
            else
              _buildOfficersSection(tokens, officers, widget.size, showBonus),
          ],
        );
      },
    );
  }

  Widget _buildToolbar(
    IcareSurfaceTokens tokens,
    InstitutionPerformanceModel data,
    bool showBonus,
  ) {
    final areaNames = data.branchRankings
        .map((b) => b.areaName)
        .where((a) => a.isNotEmpty)
        .toSet()
        .toList()
      ..sort();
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
                    'Executive League Rankings - $pLabel',
                    style: TextStyle(
                      fontSize: 14.5,
                      fontWeight: FontWeight.w800,
                      color: tokens.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    'Peer Scorecard (100 pts): Disbursements 25 • Overdue & Recovery 25 • Collections 20 • Portfolio Growth 15 • Savings & Assets 10 • Client Compliance 5',
                    style: TextStyle(fontSize: 11, color: tokens.textMuted),
                  ),
                ],
              ),
              if (showBonus && data.targets != null)
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    IcareStatusBadge(
                      label:
                          'Branch Bonus Target: ${CurrencyFormatter.formatNaira(data.targets!.branchPeriodTarget)} (${data.targets!.branchesQualified}/${data.branchRankings.length} met)',
                      variant: IcareBadgeVariant.success,
                      showDot: false,
                    ),
                    IcareStatusBadge(
                      label:
                          'Officer Bonus Target: ${CurrencyFormatter.formatNaira(data.targets!.coPeriodTarget)} (${data.targets!.officersQualified}/${data.officerRankings.length} met)',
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
                    hintText: 'Search area, branch, manager, or officer...',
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
              if (_scopeIndex == 1 && areaNames.length > 1)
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
                      value: areaNames.contains(_areaFilter) ? _areaFilter : 'ALL',
                      dropdownColor: tokens.surfaceElevated,
                      items: [
                        const DropdownMenuItem(
                          value: 'ALL',
                          child: Text('All Areas', overflow: TextOverflow.ellipsis),
                        ),
                        ...areaNames.map(
                          (a) => DropdownMenuItem(
                            value: a,
                            child: Text(a, overflow: TextOverflow.ellipsis),
                          ),
                        ),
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
                        child: Text('Sort: Composite Score', overflow: TextOverflow.ellipsis),
                      ),
                      DropdownMenuItem(
                        value: 'disbursed',
                        child: Text('Sort: Disbursements', overflow: TextOverflow.ellipsis),
                      ),
                      DropdownMenuItem(
                        value: 'collections',
                        child: Text('Sort: Collections', overflow: TextOverflow.ellipsis),
                      ),
                      DropdownMenuItem(
                        value: 'overdue',
                        child: Text('Sort: Overdue Exposure', overflow: TextOverflow.ellipsis),
                      ),
                      DropdownMenuItem(
                        value: 'growth',
                        child: Text('Sort: Net Growth', overflow: TextOverflow.ellipsis),
                      ),
                      DropdownMenuItem(
                        value: 'assets',
                        child: Text('Sort: Asset Sales', overflow: TextOverflow.ellipsis),
                      ),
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

  Widget _buildScopeSwitcher(
    IcareSurfaceTokens tokens,
    int areaCount,
    int branchCount,
    int officerCount,
  ) {
    final opts = [
      (0, 'Areas ($areaCount)', Icons.hub_outlined),
      (1, 'Branches ($branchCount)', Icons.domain_outlined),
      (2, 'Credit Officers ($officerCount)', Icons.badge_outlined),
    ];

    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: tokens.surfaceSubtle,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: tokens.borderSubtle),
      ),
      child: Row(
        children: opts.map((opt) {
          final selected = _scopeIndex == opt.$1;
          return Expanded(
            child: InkWell(
              key: ValueKey('ranking_scope_${opt.$1}'),
              onTap: () => setState(() => _scopeIndex = opt.$1),
              borderRadius: BorderRadius.circular(6),
              child: Container(
                padding: const EdgeInsets.symmetric(vertical: 9, horizontal: 6),
                decoration: BoxDecoration(
                  color: selected ? tokens.surface : Colors.transparent,
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(
                      opt.$3,
                      size: 14,
                      color: selected ? tokens.brandPrimary : tokens.textMuted,
                    ),
                    const SizedBox(width: 5),
                    Flexible(
                      child: Text(
                        opt.$2,
                        style: TextStyle(
                          fontSize: widget.size.isCompact ? 11 : 12.5,
                          fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                          color: selected ? tokens.textPrimary : tokens.textMuted,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        }).toList(),
      ),
    );
  }

  Widget _buildAreasSection(
    IcareSurfaceTokens tokens,
    List<AreaPerformanceItemModel> areas,
    AdminSize size,
  ) {
    final columns = size.isCompact ? 1 : (size.isMedium ? 1 : 2);
    return IcareCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Area Performance Rankings (${areas.length})',
            style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: tokens.textPrimary),
          ),
          const SizedBox(height: 12),
          if (areas.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 16),
              child: Center(
                child: Text(
                  'No area rankings available for the selected filters.',
                  style: TextStyle(fontSize: 12, color: tokens.textLight),
                ),
              ),
            )
          else
            AdminResponsiveGrid(
              columns: columns,
              crossAxisSpacing: 12,
              mainAxisSpacing: 10,
              children: areas.map((a) => _buildAreaRankCard(tokens, a)).toList(),
            ),
        ],
      ),
    );
  }

  Widget _buildAreaRankCard(IcareSurfaceTokens tokens, AreaPerformanceItemModel a) {
    final score = a.compositeScore.clamp(0.0, 100.0);
    final parBand = classifyParHealth(a.parPct);
    final s = a.scorecard;
    final growthSign = a.netMemberGrowth > 0 ? '+' : '';
    final isClean = a.zeroOverdueChampion || a.preventionTier.toUpperCase() == 'FULLY_RECOVERED';

    return Container(
      padding: const EdgeInsets.all(13),
      decoration: BoxDecoration(
        color: tokens.surfaceSubtle,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: isClean ? tokens.successBorder : tokens.borderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              _rankBadge(tokens, a.rank),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      a.areaName,
                      style: TextStyle(fontSize: 14, fontWeight: FontWeight.w800, color: tokens.textPrimary),
                      overflow: TextOverflow.ellipsis,
                    ),
                    Text(
                      'Area Manager: ${a.areaManagerName} • ${a.branchCount} branch(es) • ${a.activeLoansCount} active loans',
                      style: TextStyle(fontSize: 11, color: tokens.textMuted),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              _scorePill(tokens, score),
            ],
          ),
          const SizedBox(height: 8),
          _scoreBar(tokens, score),
          const SizedBox(height: 8),
          Wrap(
            spacing: 10,
            runSpacing: 4,
            children: [
              _buildMetricInline(tokens, 'Disbursed', CurrencyFormatter.formatNaira(a.disbPrincipal), tokens.infoText),
              _buildMetricInline(tokens, 'Collections', '${CurrencyFormatter.formatNaira(a.collectedAmount)} / ${CurrencyFormatter.formatNaira(a.expectedRepayment)}', tokens.textPrimary),
              _buildMetricInline(tokens, 'Net Growth', '$growthSign${a.netMemberGrowth} (+${a.newMembersRegistered}/-${a.closedMembers})', a.netMemberGrowth >= 0 ? tokens.successText : tokens.dangerText),
              _buildMetricInline(tokens, 'PAR', '${a.parPct.toStringAsFixed(1)}%', parBand.textColor(tokens)),
              _buildMetricInline(tokens, 'Overdue', CurrencyFormatter.formatNaira(a.overdueAmount), a.overdueAmount > 0 ? tokens.dangerText : tokens.successText),
              _buildMetricInline(tokens, 'Recovered', '${CurrencyFormatter.formatNaira(a.overdueRecovered)} (${a.recoveryRatePct.toStringAsFixed(0)}%)', tokens.infoText),
              _buildMetricInline(tokens, 'Net Savings', CurrencyFormatter.formatNaira(a.netSavingsBalance), tokens.textSecondary),
              _buildMetricInline(tokens, 'Asset Sales', '${a.assetsSoldUnits} (${CurrencyFormatter.formatNaira(a.assetsSoldValue)})', tokens.textSecondary),
            ],
          ),
          const SizedBox(height: 7),
          Text(
            _pillarLine(s),
            style: TextStyle(fontSize: 10.5, color: tokens.textMuted),
          ),
          if (a.preventionTier.isNotEmpty && a.preventionTier != 'INACTIVE') ...[
            const SizedBox(height: 6),
            _buildPreventionTierBadge(a.preventionTier, a.recoveryRatePct, zeroChamp: a.zeroOverdueChampion),
          ],
        ],
      ),
    );
  }

  Widget _buildBranchesSection(
    BuildContext context,
    IcareSurfaceTokens tokens,
    List<BranchPerformanceItemModel> branches,
    AdminSize size,
    bool showBonus,
  ) {
    final columns = size.isCompact ? 1 : (size.isMedium ? 2 : 2);
    final initialLimit = 16;
    final hasMore = branches.length > initialLimit;
    final displayed = _showAllBranches ? branches : branches.take(initialLimit).toList();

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
                  style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: tokens.textPrimary),
                ),
              ),
              Text('Tap branch for detail', style: TextStyle(fontSize: 11, color: tokens.textMuted)),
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
                  .map((b) => _buildBranchRankCard(context, tokens, b, showBonus))
                  .toList(),
            ),
            if (hasMore) ...[
              const SizedBox(height: 10),
              Center(
                child: TextButton.icon(
                  onPressed: () => setState(() => _showAllBranches = !_showAllBranches),
                  icon: Icon(_showAllBranches ? Icons.expand_less : Icons.expand_more, size: 16),
                  label: Text(
                    _showAllBranches ? 'Show Top $initialLimit' : 'Show All (${branches.length})',
                    style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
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
    bool showBonus,
  ) {
    final score = b.compositeScore.clamp(0.0, 100.0);
    final parBand = classifyParHealth(b.parPct);
    final s = b.scorecard;
    final growthSign = b.netMemberGrowth > 0 ? '+' : '';
    final isClean = b.zeroOverdueChampion || b.preventionTier.toUpperCase() == 'FULLY_RECOVERED';

    return IcareTactileScale(
      child: InkWell(
        onTap: () => AdminBranchDetailSheet.show(
          context,
          branchId: b.branchId,
          branchName: b.branchName,
          canManageBf: widget.canManageBf,
        ),
        borderRadius: BorderRadius.circular(8),
        child: Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: tokens.surfaceSubtle,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: isClean ? tokens.successBorder : tokens.borderSubtle),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  _rankBadge(tokens, b.rank),
                  const SizedBox(width: 10),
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
                          '${b.areaName} • Manager: ${b.bmName} • ${b.activeLoansCount} active loans',
                          style: TextStyle(fontSize: 11, color: tokens.textMuted),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  _scorePill(tokens, score),
                  const SizedBox(width: 4),
                  Icon(Icons.chevron_right, size: 16, color: tokens.textLight),
                ],
              ),
              const SizedBox(height: 8),
              _scoreBar(tokens, score),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 4,
                children: [
                  _buildMetricInline(
                    tokens,
                    'Disbursed',
                    showBonus
                        ? '${CurrencyFormatter.formatNaira(b.disbPrincipal)} / ${CurrencyFormatter.formatNaira(b.disbursementTarget)} (${b.targetAchievementPct.toStringAsFixed(0)}%)'
                        : CurrencyFormatter.formatNaira(b.disbPrincipal),
                    tokens.infoText,
                  ),
                  _buildMetricInline(
                    tokens,
                    'Collections',
                    '${CurrencyFormatter.formatNaira(b.collectedAmount)} / ${CurrencyFormatter.formatNaira(b.expectedRepayment)}',
                    tokens.textPrimary,
                  ),
                  _buildMetricInline(
                    tokens,
                    'Net Growth',
                    '$growthSign${b.netMemberGrowth} (+${b.newMembersRegistered}/-${b.closedMembers})',
                    b.netMemberGrowth >= 0 ? tokens.successText : tokens.dangerText,
                  ),
                  _buildMetricInline(tokens, 'PAR', '${b.parPct.toStringAsFixed(1)}%', parBand.textColor(tokens)),
                  _buildMetricInline(tokens, 'Net Savings', CurrencyFormatter.formatNaira(b.netSavingsBalance), tokens.textSecondary),
                  _buildMetricInline(tokens, 'Asset Sales', '${b.assetsSoldUnits} (${CurrencyFormatter.formatNaira(b.assetsSoldValue)})', tokens.textSecondary),
                  _buildMetricInline(tokens, 'Compliance', '${b.compliancePct.toStringAsFixed(0)}%', tokens.textMuted),
                  if (b.overdueAmount > 0)
                    _buildMetricInline(tokens, 'Overdue', CurrencyFormatter.formatNaira(b.overdueAmount), tokens.dangerText),
                  if (b.overdueRecovered > 0)
                    _buildMetricInline(tokens, 'Recovered', '${CurrencyFormatter.formatNaira(b.overdueRecovered)} (${b.recoveryRatePct.toStringAsFixed(0)}%)', tokens.infoText),
                ],
              ),
              const SizedBox(height: 6),
              Text(_pillarLine(s), style: TextStyle(fontSize: 10.5, color: tokens.textMuted)),
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                runSpacing: 4,
                children: [
                  if (showBonus && b.bonusQualified)
                    const IcareStatusBadge(label: 'Bonus Target Met', variant: IcareBadgeVariant.success, showDot: false),
                  if (b.preventionTier.isNotEmpty && b.preventionTier != 'INACTIVE')
                    _buildPreventionTierBadge(b.preventionTier, b.recoveryRatePct, zeroChamp: b.zeroOverdueChampion),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildOfficersSection(
    IcareSurfaceTokens tokens,
    List<OfficerPerformanceItemModel> officers,
    AdminSize size,
    bool showBonus,
  ) {
    final columns = size.isCompact ? 1 : 2;
    final initialLimit = 15;
    final hasMore = officers.length > initialLimit;
    final displayed = _showAllOfficers ? officers : officers.take(initialLimit).toList();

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
                  'Credit Officer Rankings (${officers.length})',
                  style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: tokens.textPrimary),
                ),
              ),
              Text('${officers.length} Officers', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: tokens.textMuted)),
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
              children: displayed.map((o) => _buildOfficerRankCard(tokens, o, showBonus)).toList(),
            ),
            if (hasMore) ...[
              const SizedBox(height: 10),
              Center(
                child: TextButton.icon(
                  onPressed: () => setState(() => _showAllOfficers = !_showAllOfficers),
                  icon: Icon(_showAllOfficers ? Icons.expand_less : Icons.expand_more, size: 16),
                  label: Text(
                    _showAllOfficers ? 'Show Top $initialLimit' : 'Show All (${officers.length})',
                    style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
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
    IcareSurfaceTokens tokens,
    OfficerPerformanceItemModel o,
    bool showBonus,
  ) {
    final score = o.compositeScore.clamp(0.0, 100.0);
    final parBand = classifyParHealth(o.parPct);
    final s = o.scorecard;
    final growthSign = o.netMemberGrowth > 0 ? '+' : '';
    final isClean = o.zeroOverdueChampion || o.preventionTier.toUpperCase() == 'FULLY_RECOVERED';

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: tokens.surfaceSubtle,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: isClean ? tokens.successBorder : tokens.borderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              _rankBadge(tokens, o.rank),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      o.officerName,
                      style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: tokens.textPrimary),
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
              _scorePill(tokens, score),
            ],
          ),
          const SizedBox(height: 8),
          _scoreBar(tokens, score),
          const SizedBox(height: 8),
          Wrap(
            spacing: 10,
            runSpacing: 4,
            children: [
              _buildMetricInline(
                tokens,
                'Disbursed',
                showBonus
                    ? '${CurrencyFormatter.formatNaira(o.disbPrincipal)} / ${CurrencyFormatter.formatNaira(o.disbursementTarget)} (${o.targetAchievementPct.toStringAsFixed(0)}%)'
                    : CurrencyFormatter.formatNaira(o.disbPrincipal),
                tokens.infoText,
              ),
              _buildMetricInline(tokens, 'Collected', '${CurrencyFormatter.formatNaira(o.collectedAmount)} / ${CurrencyFormatter.formatNaira(o.expectedRepayment)}', tokens.textPrimary),
              _buildMetricInline(tokens, 'Net Growth', '$growthSign${o.netMemberGrowth} (+${o.newMembersRegistered}/-${o.closedMembers})', o.netMemberGrowth >= 0 ? tokens.successText : tokens.dangerText),
              _buildMetricInline(tokens, 'PAR', '${o.parPct.toStringAsFixed(1)}%', parBand.textColor(tokens)),
              _buildMetricInline(tokens, 'Assets Sold', '${o.assetsSoldUnits} (${CurrencyFormatter.formatNaira(o.assetsSoldValue)})', tokens.textSecondary),
              _buildMetricInline(tokens, 'Compliance', '${o.compliancePct.toStringAsFixed(0)}%', tokens.textMuted),
              if (o.overdueAmount > 0)
                _buildMetricInline(tokens, 'Overdue', CurrencyFormatter.formatNaira(o.overdueAmount), tokens.dangerText),
              if (o.overdueRecovered > 0)
                _buildMetricInline(tokens, 'Recovered', '${CurrencyFormatter.formatNaira(o.overdueRecovered)} (${o.recoveryRatePct.toStringAsFixed(0)}%)', tokens.infoText),
            ],
          ),
          const SizedBox(height: 6),
          Text(_pillarLine(s), style: TextStyle(fontSize: 10.5, color: tokens.textMuted)),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 4,
            children: [
              if (showBonus && o.bonusQualified)
                const IcareStatusBadge(label: 'Bonus Target Met', variant: IcareBadgeVariant.success, showDot: false),
              if (o.preventionTier.isNotEmpty && o.preventionTier != 'INACTIVE')
                _buildPreventionTierBadge(o.preventionTier, o.recoveryRatePct, zeroChamp: o.zeroOverdueChampion),
            ],
          ),
        ],
      ),
    );
  }

  String _pillarLine(ScorecardBreakdownModel s) {
    return 'Disb ${s.disbursementScore.toStringAsFixed(1)}/25 • Overdue/Rec ${s.overdueRecoveryScore.toStringAsFixed(1)}/25 • Collect ${s.collectionsScore.toStringAsFixed(1)}/20 • Growth ${s.portfolioGrowthScore.toStringAsFixed(1)}/15 • Sav/Assets ${s.savingsAssetsScore.toStringAsFixed(1)}/10 • Comply ${s.clientComplianceScore.toStringAsFixed(1)}/5';
  }

  Widget _rankBadge(IcareSurfaceTokens tokens, int rank) {
    return Container(
      width: 26,
      height: 26,
      decoration: BoxDecoration(
        color: rank <= 3 ? tokens.brandPrimaryDark : tokens.borderSubtle,
        shape: BoxShape.circle,
      ),
      alignment: Alignment.center,
      child: Text(
        '#$rank',
        style: TextStyle(
          fontSize: 10.5,
          fontWeight: FontWeight.w800,
          color: rank <= 3 ? Colors.white : tokens.textSecondary,
        ),
      ),
    );
  }

  Widget _scorePill(IcareSurfaceTokens tokens, double score) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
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
    );
  }

  Widget _scoreBar(IcareSurfaceTokens tokens, double score) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(4),
      child: LinearProgressIndicator(
        value: (score / 100.0).clamp(0.03, 1.0),
        minHeight: 4.5,
        backgroundColor: tokens.borderSubtle,
        valueColor: AlwaysStoppedAnimation<Color>(tokens.successDot),
      ),
    );
  }

  Widget _buildPreventionTierBadge(
    String tier,
    double recoveryRatePct, {
    bool zeroChamp = false,
  }) {
    final upper = tier.toUpperCase();
    if (zeroChamp || upper == 'ZERO_OVERDUE_CHAMPION' || upper == 'ZERO_OVERDUE_EXCELLENCE') {
      return const IcareStatusBadge(
        label: 'Zero Overdue',
        variant: IcareBadgeVariant.success,
        showDot: false,
      );
    }
    if (upper == 'FULLY_RECOVERED') {
      return const IcareStatusBadge(
        label: '100% Recovered',
        variant: IcareBadgeVariant.info,
        showDot: false,
      );
    }
    if (upper == 'RECOVERING') {
      return IcareStatusBadge(
        label: 'Recovering (${recoveryRatePct.toStringAsFixed(0)}%)',
        variant: IcareBadgeVariant.warning,
        showDot: false,
      );
    }
    return const IcareStatusBadge(
      label: 'Overdue Exposure',
      variant: IcareBadgeVariant.danger,
      showDot: false,
    );
  }

  Widget _buildMetricInline(
    IcareSurfaceTokens tokens,
    String label,
    String value,
    Color valueColor,
  ) {
    return Text.rich(
      TextSpan(
        text: '$label: ',
        style: TextStyle(fontSize: 11, color: tokens.textMuted),
        children: [
          TextSpan(
            text: value,
            style: TextStyle(
              fontSize: 11.2,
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
