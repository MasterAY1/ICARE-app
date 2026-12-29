import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/errors/app_error_formatter.dart';
import '../../../../core/theme/icare_motion.dart';
import '../../../../core/theme/icare_spacing.dart';
import '../../../../core/theme/icare_theme_tokens.dart';
import '../../../../core/utils/currency_formatter.dart';
import '../../../../core/utils/par_health_utils.dart';
import '../../../../core/widgets/icare_card.dart';
import '../../../../core/widgets/icare_fintech_mobile_widgets.dart';
import '../../../../core/widgets/icare_grouped_list_card.dart';
import '../../../../core/widgets/icare_metric_card.dart';
import '../../../../core/widgets/icare_skeleton_loader.dart';
import '../../../../core/widgets/icare_status_badge.dart';
import '../../data/overdue_monitor_api_service.dart';
import '../co_app_scaffold.dart';

/// Unified 4-Tier Hierarchical Overdue & Recovery Monitor.
/// Strictly reflects role granularity returned by the backend:
/// - CO (`CLIENT`): Own assigned clients & loans + one-tap Recovery launch.
/// - Branch Manager (`BRANCH_OFFICER_CLIENT`): Branch totals -> Officers -> Clients.
/// - Area Manager (`BRANCH_OFFICER`): Assigned Branches -> Officers ONLY (no client PII).
/// - Admin / Director / Auditor / Account Manager (`INSTITUTION_BRANCH_OFFICER`):
///   All 25+ Branches -> Officers carrying overdues/recoveries ONLY (no client PII).
class OverdueMonitorView extends ConsumerStatefulWidget {
  final bool embedded;
  final bool hideSummaryStrip;
  final String? externalPeriod;
  final int? externalYear;
  final int? externalMonth;
  final String? externalBusinessDate;

  const OverdueMonitorView({
    super.key,
    this.embedded = false,
    this.hideSummaryStrip = false,
    this.externalPeriod,
    this.externalYear,
    this.externalMonth,
    this.externalBusinessDate,
  });

  @override
  ConsumerState<OverdueMonitorView> createState() => _OverdueMonitorViewState();
}

class _OverdueMonitorViewState extends ConsumerState<OverdueMonitorView> {
  String _period = 'month';
  int _year = DateTime.now().year;
  int _month = DateTime.now().month;
  String _filterStatus = 'all';
  String _areaFilter = 'ALL';
  String _search = '';
  final _searchCtrl = TextEditingController();

  bool get _hasExternalPeriod => widget.externalPeriod != null;

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  OverdueMonitorQuery _currentQuery() {
    return OverdueMonitorQuery(
      period: widget.externalPeriod ?? _period,
      year: widget.externalYear ?? _year,
      month: widget.externalMonth ?? _month,
      businessDate: widget.externalBusinessDate,
      filterStatus: _filterStatus,
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = IcareSurfaceTokens.of(context);
    final query = _currentQuery();
    final asyncData = ref.watch(overdueMonitorProvider(query));
    final width = MediaQuery.sizeOf(context).width;
    final isMobile = IcareSpacing.isMobile(context);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildFilterToolbar(tokens, query, isMobile),
        const SizedBox(height: 14),
        asyncData.when(
          loading: () => const Column(
            children: [
              IcareSkeletonLoader(height: 110),
              SizedBox(height: 14),
              IcareSkeletonLoader(height: 220),
            ],
          ),
          error: (e, _) {
            final details = AppErrorDetails.from(e);
            return IcareCard(
              topAccentColor: isMobile ? null : tokens.dangerDot,
              child: Row(
                children: [
                  Icon(Icons.error_outline, color: tokens.dangerDot),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      '${details.title}: ${details.message}',
                      style: TextStyle(color: tokens.dangerText, fontSize: 13),
                    ),
                  ),
                  TextButton(
                    onPressed: () => ref.invalidate(overdueMonitorProvider(query)),
                    child: const Text('Retry'),
                  ),
                ],
              ),
            );
          },
          data: (data) => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (!widget.hideSummaryStrip) ...[
                _buildSummaryStrip(tokens, data, width, isMobile),
                const SizedBox(height: 14),
              ],
              if (data.granularity == 'CLIENT')
                _buildClientListSection(context, tokens, data.clients, isCoRole: true, isMobile: isMobile)
              else if (data.granularity == 'BRANCH_OFFICER_CLIENT')
                _buildBmSection(context, tokens, data, isMobile)
              else
                _buildExecutiveBranchOfficerSection(context, tokens, data, isMobile),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildFilterToolbar(
    IcareSurfaceTokens tokens,
    OverdueMonitorQuery query,
    bool isMobile,
  ) {
    final currentYr = DateTime.now().year;
    final years = [currentYr, currentYr - 1, currentYr - 2];

    final periodSwitcher = !_hasExternalPeriod
        ? Container(
            padding: const EdgeInsets.all(3),
            decoration: BoxDecoration(
              color: isMobile ? tokens.surfaceHover : tokens.surfaceSubtle,
              borderRadius: BorderRadius.circular(isMobile ? 999 : 8),
              border: isMobile ? null : Border.all(color: tokens.borderSubtle),
            ),
            child: Row(
              mainAxisSize: isMobile ? MainAxisSize.max : MainAxisSize.min,
              children: [
                for (final opt in const [
                  ('today', 'Today'),
                  ('month', 'Monthly'),
                  ('ytd', 'YTD'),
                ])
                  isMobile
                      ? Expanded(
                          child: InkWell(
                            onTap: () {
                              IcareFluidMotion.lightImpactHaptic(
                                !IcareFluidMotion.isReduced(context),
                              );
                              setState(() => _period = opt.$1);
                            },
                            borderRadius: BorderRadius.circular(999),
                            child: Container(
                              padding: const EdgeInsets.symmetric(vertical: 8),
                              alignment: Alignment.center,
                              decoration: BoxDecoration(
                                color: _period == opt.$1 ? tokens.brandPrimaryDark : Colors.transparent,
                                borderRadius: BorderRadius.circular(999),
                              ),
                              child: Text(
                                opt.$2,
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w700,
                                  color: _period == opt.$1 ? Colors.white : tokens.textSecondary,
                                ),
                              ),
                            ),
                          ),
                        )
                      : InkWell(
                          onTap: () => setState(() => _period = opt.$1),
                          borderRadius: BorderRadius.circular(6),
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                            decoration: BoxDecoration(
                              color: _period == opt.$1 ? tokens.brandPrimaryDark : Colors.transparent,
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              opt.$2,
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w700,
                                color: _period == opt.$1 ? Colors.white : tokens.textSecondary,
                              ),
                            ),
                          ),
                        ),
              ],
            ),
          )
        : null;

    final searchField = TextField(
      controller: _searchCtrl,
      onChanged: (v) => setState(() => _search = v.trim().toLowerCase()),
      decoration: InputDecoration(
        isDense: true,
        hintText: isMobile ? 'Search branch, officer, client' : 'Search branch, officer, or account...',
        prefixIcon: const Icon(Icons.search, size: 17),
        filled: true,
        fillColor: isMobile ? tokens.surfaceHover : tokens.surfaceSubtle,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(isMobile ? IcareSpacing.radiusInputMobile : 8),
          borderSide: isMobile ? BorderSide.none : BorderSide(color: tokens.borderSubtle),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(isMobile ? IcareSpacing.radiusInputMobile : 8),
          borderSide: isMobile ? BorderSide.none : BorderSide(color: tokens.borderSubtle),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(isMobile ? IcareSpacing.radiusInputMobile : 8),
          borderSide: BorderSide(color: tokens.brandPrimary, width: 1.4),
        ),
        contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: isMobile ? 12 : 9),
      ),
    );

    final monthDropdown = (!_hasExternalPeriod && _period == 'month')
        ? DropdownButtonFormField<int>(
            key: ValueKey('ov_m_$_month'),
            initialValue: _month,
            isExpanded: isMobile,
            dropdownColor: tokens.surfaceElevated,
            decoration: isMobile
                ? InputDecoration(
                    labelText: 'Month',
                    isDense: true,
                    filled: true,
                    fillColor: tokens.surfaceHover,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(IcareSpacing.radiusInputMobile),
                      borderSide: BorderSide.none,
                    ),
                    contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  )
                : const InputDecoration(isDense: true, border: InputBorder.none),
            items: List.generate(
              12,
              (idx) => DropdownMenuItem(
                value: idx + 1,
                child: Text(
                  const [
                    'Jan',
                    'Feb',
                    'Mar',
                    'Apr',
                    'May',
                    'Jun',
                    'Jul',
                    'Aug',
                    'Sep',
                    'Oct',
                    'Nov',
                    'Dec',
                  ][idx],
                  style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                ),
              ),
            ),
            onChanged: (v) {
              if (v != null) setState(() => _month = v);
            },
          )
        : null;

    final yearDropdown = (!_hasExternalPeriod && _period != 'today')
        ? DropdownButtonFormField<int>(
            key: ValueKey('ov_y_$_year'),
            initialValue: years.contains(_year) ? _year : currentYr,
            isExpanded: isMobile,
            dropdownColor: tokens.surfaceElevated,
            decoration: isMobile
                ? InputDecoration(
                    labelText: 'Year',
                    isDense: true,
                    filled: true,
                    fillColor: tokens.surfaceHover,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(IcareSpacing.radiusInputMobile),
                      borderSide: BorderSide.none,
                    ),
                    contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  )
                : const InputDecoration(isDense: true, border: InputBorder.none),
            items: years
                .map((y) => DropdownMenuItem(
                      value: y,
                      child: Text('$y', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
                    ))
                .toList(),
            onChanged: (v) {
              if (v != null) setState(() => _year = v);
            },
          )
        : null;

    final statusChips = [
      for (final chip in const [
        ('all', 'All Activity'),
        ('overdue_only', 'Overdue Only'),
        ('recovered', 'Recovered'),
        ('defaulters', 'Defaulters'),
      ])
        FilterChip(
          label: Text(
            chip.$2,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w700,
              color: _filterStatus == chip.$1 ? Colors.white : tokens.textSecondary,
            ),
          ),
          selected: _filterStatus == chip.$1,
          selectedColor: tokens.brandPrimaryDark,
          backgroundColor: isMobile ? tokens.surfaceHover : tokens.surfaceSubtle,
          checkmarkColor: Colors.white,
          side: isMobile ? BorderSide.none : null,
          onSelected: (_) {
            if (isMobile) {
              IcareFluidMotion.lightImpactHaptic(
                !IcareFluidMotion.isReduced(context),
              );
            }
            setState(() => _filterStatus = chip.$1);
          },
        ),
    ];

    return IcareCard(
      padding: EdgeInsets.all(isMobile ? 12 : 16),
      topAccentColor: isMobile ? null : tokens.brandPrimary,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (isMobile) ...[
            Row(
              children: [
                Expanded(
                  child: Text(
                    'Overdues & Recoveries',
                    style: TextStyle(
                      fontSize: widget.embedded ? 15 : 17,
                      fontWeight: FontWeight.w800,
                      color: tokens.textPrimary,
                    ),
                  ),
                ),
                IconButton(
                  tooltip: 'Refresh Overdue Monitor',
                  onPressed: () => ref.invalidate(overdueMonitorProvider(query)),
                  icon: const Icon(Icons.refresh_rounded, size: 20),
                ),
              ],
            ),
            if (periodSwitcher != null) ...[
              const SizedBox(height: 8),
              periodSwitcher,
            ],
            const SizedBox(height: 10),
            searchField,
            if (monthDropdown != null || yearDropdown != null) ...[
              const SizedBox(height: 8),
              Row(
                children: [
                  if (monthDropdown != null) Expanded(child: monthDropdown),
                  if (monthDropdown != null && yearDropdown != null)
                    const SizedBox(width: 8),
                  if (yearDropdown != null) Expanded(child: yearDropdown),
                ],
              ),
            ],
            const SizedBox(height: 8),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: statusChips
                    .map((c) => Padding(padding: const EdgeInsets.only(right: 6), child: c))
                    .toList(),
              ),
            ),
          ] else ...[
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
                      'Overdues & Recoveries Monitor',
                      style: TextStyle(
                        fontSize: widget.embedded ? 15 : 17,
                        fontWeight: FontWeight.w800,
                        color: tokens.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'Track arrears exposure, overdue recoveries, and clean zero-overdue standing across your authorized scope.',
                      style: TextStyle(fontSize: 11.5, color: tokens.textMuted),
                    ),
                  ],
                ),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (periodSwitcher != null) ...[
                      periodSwitcher,
                      const SizedBox(width: 8),
                    ],
                    IconButton(
                      tooltip: 'Refresh Overdue Monitor',
                      onPressed: () => ref.invalidate(overdueMonitorProvider(query)),
                      icon: const Icon(Icons.refresh_rounded, size: 18),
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
                SizedBox(width: 260, child: searchField),
                if (monthDropdown != null) SizedBox(width: 116, child: monthDropdown),
                if (yearDropdown != null) SizedBox(width: 116, child: yearDropdown),
                ...statusChips,
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildSummaryStrip(
    IcareSurfaceTokens tokens,
    OverdueMonitorResponseModel data,
    double width,
    bool isMobile,
  ) {
    final s = data.summary;
    final parBand = classifyParHealth(s.parPct);
    final cols = width < 1024 ? 2 : 4;

    final cards = [
      IcareMetricCard(
        icon: Icons.warning_amber_rounded,
        label: 'Overdue Exposure',
        value: CurrencyFormatter.formatNaira(s.totalOverdueAmount),
        delta: isMobile
            ? '${s.overdueLoansCount} loans · ${s.overdueClientsCount} clients'
            : '${s.overdueLoansCount} overdue loans • ${s.overdueClientsCount} borrowers',
        topBorderColor: s.totalOverdueAmount > 0 ? tokens.dangerDot : tokens.successDot,
        statusTextColor: s.totalOverdueAmount > 0 ? tokens.dangerText : tokens.successText,
      ),
      IcareMetricCard(
        icon: Icons.shield_outlined,
        label: isMobile ? 'PAR' : 'Portfolio at Risk (PAR)',
        value: '${s.parPct.toStringAsFixed(1)}%',
        delta: 'Active ${CurrencyFormatter.formatNaira(s.totalActiveCredit)}',
        topBorderColor: parBand.dotColor(tokens),
        statusTextColor: parBand.textColor(tokens),
      ),
      IcareMetricCard(
        icon: Icons.restore_outlined,
        label: 'Period Recoveries',
        value: CurrencyFormatter.formatNaira(s.totalOverdueRecovered),
        delta: isMobile
            ? '${s.recoveryEventsCount} rec · ${s.recoveryRatePct.toStringAsFixed(1)}%'
            : '${s.recoveryEventsCount} recoveries • ${s.recoveryRatePct.toStringAsFixed(1)}% rate (${data.periodLabel})',
        topBorderColor: tokens.infoDot,
        statusTextColor: tokens.infoText,
      ),
      IcareMetricCard(
        icon: data.granularity == 'CLIENT' ? Icons.gpp_maybe_outlined : Icons.verified_outlined,
        label: data.granularity == 'CLIENT' ? 'Defaulter Loans' : (isMobile ? 'Zero-Overdue' : 'Zero-Overdue Branches'),
        value: data.granularity == 'CLIENT'
            ? '${s.defaultersCount}'
            : '${s.zeroOverdueBranchesCount} / ${s.branchesCount}',
        delta: data.granularity == 'CLIENT'
            ? 'Of ${s.openLoansCount} open loans'
            : (isMobile
                ? '${s.officersCarryingOverdueCount} carrying overdue'
                : '${s.officersCarryingOverdueCount} officers carrying overdue exposure'),
        topBorderColor: tokens.brandPrimary,
        isFullEmerald: data.granularity != 'CLIENT' && s.totalOverdueAmount <= 0,
      ),
    ];

    return LayoutBuilder(
      builder: (context, constraints) {
        final gap = isMobile ? 8.0 : 12.0;
        final w = (constraints.maxWidth - (gap * (cols - 1))) / cols;
        return Wrap(
          spacing: gap,
          runSpacing: gap,
          children: cards.map((c) => SizedBox(width: w > 0 ? w : 160.0, child: c)).toList(),
        );
      },
    );
  }

  Widget _buildClientListSection(
    BuildContext context,
    IcareSurfaceTokens tokens,
    List<OverdueClientLoanItemModel> clients, {
    required bool isCoRole,
    required bool isMobile,
    bool embedInGroup = false,
  }) {
    final filtered = clients.where((c) {
      if (_search.isEmpty) return true;
      return c.clientName.toLowerCase().contains(_search) ||
          c.clientCode.toLowerCase().contains(_search) ||
          c.groupName.toLowerCase().contains(_search) ||
          c.officerName.toLowerCase().contains(_search);
    }).toList();

    if (isMobile) {
      if (filtered.isEmpty) {
        return const IcareGroupedListCard(
          emptyState: IcareCompactEmptyState(
            icon: Icons.verified_outlined,
            title: 'No overdue records',
          ),
          children: [],
        );
      }

      final rows = filtered.map((c) {
        final isDef = c.isDefaulter || c.statusBadge == 'DEFAULTER';
        final badgeVar = isDef
            ? IcareBadgeVariant.danger
            : (c.overdueAmount > 0 ? IcareBadgeVariant.warning : IcareBadgeVariant.success);
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          c.clientName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w700,
                            color: tokens.textPrimary,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '${c.clientCode} · ${c.groupName} · ${c.productName}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 11.5, color: tokens.textMuted),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text(
                        CurrencyFormatter.formatNaira(c.overdueAmount),
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w800,
                          color: c.overdueAmount > 0 ? tokens.dangerText : tokens.successText,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                      const SizedBox(height: 3),
                      IcareStatusBadge(label: c.statusBadge, variant: badgeVar, showDot: false),
                    ],
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 12,
                runSpacing: 4,
                children: [
                  _kv(tokens, 'Missed', '${c.missedInstallments}', tokens.textPrimary),
                  _kv(tokens, 'Days', '${c.daysOverdue}d', c.daysOverdue > 30 ? tokens.dangerText : tokens.textSecondary),
                  _kv(tokens, 'Bal', CurrencyFormatter.formatNaira(c.remainingBalance), tokens.textSecondary),
                  if (c.periodRecoveredAmount > 0)
                    _kv(tokens, 'Rec', CurrencyFormatter.formatNaira(c.periodRecoveredAmount), tokens.infoText),
                  if (c.historicalDefaultCount > 0)
                    IcareStatusBadge(
                      label: '${c.historicalDefaultCount}x Past Default${c.historicalDefaultCount == 1 ? '' : 's'}',
                      variant: c.historicalDefaultCount >= 3 ? IcareBadgeVariant.danger : IcareBadgeVariant.warning,
                      showDot: false,
                    ),
                ],
              ),
              if (isCoRole && c.canRecordRecovery) ...[
                const SizedBox(height: 10),
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton.icon(
                    onPressed: () {
                      IcareFluidMotion.lightImpactHaptic(
                        !IcareFluidMotion.isReduced(context),
                      );
                      if (c.groupName.isNotEmpty && c.groupName != 'Individual / Unassigned') {
                        ref.read(selectedCollectionGroupProvider.notifier).state = c.groupName;
                      }
                      ref.read(activeCoPageProvider.notifier).state = 'Collections';
                    },
                    icon: const Icon(Icons.payments_outlined, size: 16, color: Colors.white),
                    label: const Text(
                      'Record Recovery',
                      style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: Colors.white),
                    ),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: tokens.brandPrimaryDark,
                      minimumSize: const Size.fromHeight(44),
                    ),
                  ),
                ),
              ],
            ],
          ),
        );
      }).toList();

      if (embedInGroup) {
        return Column(
          children: [
            for (int i = 0; i < rows.length; i++) ...[
              if (i > 0) Divider(height: 1, thickness: 0.5, color: tokens.borderSubtle),
              rows[i],
            ],
          ],
        );
      }

      return IcareGroupedListCard(children: rows);
    }

    if (filtered.isEmpty) {
      return IcareCard(
        padding: const EdgeInsets.all(20),
        child: Row(
          children: [
            Icon(Icons.check_circle_outline, color: tokens.successDot),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                'No overdue or recovery records match this filter. Keep up the clean collection record.',
                style: TextStyle(color: tokens.textSecondary, fontWeight: FontWeight.w600),
              ),
            ),
          ],
        ),
      );
    }

    return Column(
      children: filtered.map((c) {
        final isDef = c.isDefaulter || c.statusBadge == 'DEFAULTER';
        final badgeVar = isDef
            ? IcareBadgeVariant.danger
            : (c.overdueAmount > 0 ? IcareBadgeVariant.warning : IcareBadgeVariant.success);

        return Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: IcareCard(
            padding: const EdgeInsets.all(14),
            topAccentColor: isDef
                ? tokens.dangerDot
                : (c.overdueAmount > 0 ? tokens.warningDot : tokens.successDot),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '${c.clientName} (${c.clientCode})',
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w800,
                            color: tokens.textPrimary,
                          ),
                        ),
                        Text(
                          '${c.groupName} • ${c.productName} (${c.repaymentCycle})',
                          style: TextStyle(fontSize: 11.5, color: tokens.textMuted),
                        ),
                      ],
                    ),
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      children: [
                        IcareStatusBadge(label: c.statusBadge, variant: badgeVar),
                        if (c.historicalDefaultCount > 0)
                          IcareStatusBadge(
                            label: '${c.historicalDefaultCount}x Past Default${c.historicalDefaultCount == 1 ? '' : 's'}',
                            variant: c.historicalDefaultCount >= 3
                                ? IcareBadgeVariant.danger
                                : IcareBadgeVariant.warning,
                            showDot: false,
                          ),
                      ],
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 16,
                  runSpacing: 6,
                  children: [
                    _kv(tokens, 'Overdue Arrears', CurrencyFormatter.formatNaira(c.overdueAmount),
                        c.overdueAmount > 0 ? tokens.dangerText : tokens.successText),
                    _kv(tokens, 'Missed Installments', '${c.missedInstallments}', tokens.textPrimary),
                    _kv(tokens, 'Days Overdue', '${c.daysOverdue}d',
                        c.daysOverdue > 30 ? tokens.dangerText : tokens.textSecondary),
                    _kv(tokens, 'Remaining Balance', CurrencyFormatter.formatNaira(c.remainingBalance),
                        tokens.textSecondary),
                    if (c.periodRecoveredAmount > 0)
                      _kv(
                        tokens,
                        'Recovered',
                        '${CurrencyFormatter.formatNaira(c.periodRecoveredAmount)} (${c.lastRecoveryDate ?? ''})',
                        tokens.infoText,
                      ),
                    if (c.nextDueDate != null && c.nextDueDate!.isNotEmpty)
                      _kv(tokens, 'Next Due', c.nextDueDate!, tokens.textMuted),
                  ],
                ),
                if (isCoRole && c.canRecordRecovery) ...[
                  const SizedBox(height: 10),
                  Align(
                    alignment: Alignment.centerRight,
                    child: ElevatedButton.icon(
                      onPressed: () {
                        if (c.groupName.isNotEmpty && c.groupName != 'Individual / Unassigned') {
                          ref.read(selectedCollectionGroupProvider.notifier).state = c.groupName;
                        }
                        ref.read(activeCoPageProvider.notifier).state = 'Collections';
                      },
                      icon: const Icon(Icons.payments_outlined, size: 15, color: Colors.white),
                      label: const Text(
                        'Record Recovery',
                        style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: Colors.white),
                      ),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: tokens.brandPrimaryDark,
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        );
      }).toList(),
    );
  }

  Widget _buildBmSection(
    BuildContext context,
    IcareSurfaceTokens tokens,
    OverdueMonitorResponseModel data,
    bool isMobile,
  ) {
    final officers = data.officers.where((o) {
      if (_search.isEmpty) return true;
      final officerMatch = o.officerName.toLowerCase().contains(_search);
      final clientMatch = o.clients.any(
        (c) =>
            c.clientName.toLowerCase().contains(_search) ||
            c.clientCode.toLowerCase().contains(_search) ||
            c.groupName.toLowerCase().contains(_search),
      );
      return officerMatch || clientMatch;
    }).toList();

    if (officers.isEmpty) {
      return isMobile
          ? const IcareGroupedListCard(
              emptyState: IcareCompactEmptyState(
                icon: Icons.verified_outlined,
                title: 'No officer overdues',
              ),
              children: [],
            )
          : IcareCard(
              padding: const EdgeInsets.all(20),
              child: Text(
                'No officer overdue or recovery records match this filter in your branch.',
                style: TextStyle(color: tokens.textMuted),
              ),
            );
    }

    return Column(
      children: officers.map((o) {
        final parBand = classifyParHealth(o.parPct);
        return Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: IcareCard(
            padding: EdgeInsets.zero,
            child: Theme(
              data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
              child: Material(
                type: MaterialType.transparency,
                child: ExpansionTile(
                  initiallyExpanded: o.overdueAmount > 0 || officers.length == 1,
                  tilePadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                  childrenPadding: isMobile
                      ? const EdgeInsets.fromLTRB(0, 0, 0, 8)
                      : const EdgeInsets.fromLTRB(14, 0, 14, 14),
                  title: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              o.officerName,
                              style: TextStyle(fontWeight: FontWeight.w800, fontSize: 13.5, color: tokens.textPrimary),
                            ),
                            Text(
                              '${o.clients.length} client(s) · ${o.openLoansCount} open loans',
                              style: TextStyle(fontSize: 11.5, color: tokens.textMuted),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      IcareStatusBadge(
                        label: o.zeroOverdue
                            ? 'Zero Overdue'
                            : (isMobile ? CurrencyFormatter.formatNaira(o.overdueAmount) : 'Overdue ${CurrencyFormatter.formatNaira(o.overdueAmount)}'),
                        variant: o.zeroOverdue
                            ? IcareBadgeVariant.success
                            : (parBand.isCritical ? IcareBadgeVariant.danger : IcareBadgeVariant.warning),
                      ),
                    ],
                  ),
                  subtitle: Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Wrap(
                      spacing: 12,
                      runSpacing: 4,
                      children: [
                        _kv(tokens, 'PAR', '${o.parPct.toStringAsFixed(1)}%', parBand.textColor(tokens)),
                        _kv(tokens, 'Defaulters', '${o.defaultersCount}', tokens.textPrimary),
                        _kv(tokens, 'Recovered', '${CurrencyFormatter.formatNaira(o.overdueRecovered)} (${o.recoveryRatePct.toStringAsFixed(0)}%)', tokens.infoText),
                      ],
                    ),
                  ),
                  children: [
                    if (o.clients.isEmpty)
                      isMobile
                          ? const IcareCompactEmptyState(
                              icon: Icons.check_circle_outline,
                              title: 'No matching clients',
                              padding: EdgeInsets.symmetric(vertical: 12),
                            )
                          : Padding(
                              padding: const EdgeInsets.symmetric(vertical: 8),
                              child: Text(
                                'No overdue or recovery clients under this officer for the selected filter.',
                                style: TextStyle(fontSize: 12, color: tokens.textMuted),
                              ),
                            )
                    else
                      _buildClientListSection(
                        context,
                        tokens,
                        o.clients,
                        isCoRole: false,
                        isMobile: isMobile,
                        embedInGroup: isMobile,
                      ),
                  ],
                ),
              ),
            ),
          ),
        );
      }).toList(),
    );
  }

  Widget _buildExecutiveBranchOfficerSection(
    BuildContext context,
    IcareSurfaceTokens tokens,
    OverdueMonitorResponseModel data,
    bool isMobile,
  ) {
    final areas = data.branches.map((b) => b.areaName).where((a) => a.isNotEmpty).toSet().toList()..sort();
    final filteredBranches = data.branches.where((b) {
      if (_areaFilter != 'ALL' && b.areaName != _areaFilter) return false;
      if (_search.isEmpty) return true;
      final branchHit = b.branchName.toLowerCase().contains(_search) ||
          b.branchCode.toLowerCase().contains(_search) ||
          b.areaName.toLowerCase().contains(_search);
      final offHit = b.officers.any((o) => o.officerName.toLowerCase().contains(_search));
      return branchHit || offHit;
    }).toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (areas.length > 1)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  ChoiceChip(
                    label: const Text('All Areas', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600)),
                    selected: _areaFilter == 'ALL',
                    side: isMobile ? BorderSide.none : null,
                    onSelected: (_) {
                      if (isMobile) {
                        IcareFluidMotion.lightImpactHaptic(
                          !IcareFluidMotion.isReduced(context),
                        );
                      }
                      setState(() => _areaFilter = 'ALL');
                    },
                  ),
                  const SizedBox(width: 6),
                  for (final area in areas)
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: ChoiceChip(
                        label: Text(area, style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600)),
                        selected: _areaFilter == area,
                        side: isMobile ? BorderSide.none : null,
                        onSelected: (_) {
                          if (isMobile) {
                            IcareFluidMotion.lightImpactHaptic(
                              !IcareFluidMotion.isReduced(context),
                            );
                          }
                          setState(() => _areaFilter = area);
                        },
                      ),
                    ),
                ],
              ),
            ),
          ),
        Container(
          padding: EdgeInsets.symmetric(horizontal: isMobile ? 12 : 14, vertical: isMobile ? 8 : 10),
          decoration: BoxDecoration(
            color: tokens.infoBg,
            borderRadius: BorderRadius.circular(isMobile ? IcareSpacing.radiusInputMobile : 8),
            border: isMobile ? null : Border.all(color: tokens.borderSubtle),
          ),
          child: Row(
            children: [
              Icon(Icons.privacy_tip_outlined, size: 16, color: tokens.infoDot),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  isMobile
                      ? 'Branch & officer totals only'
                      : 'Executive Oversight View: Displays branch and carrying credit officer totals only. Client-level identities stay scoped to Branch Managers and Credit Officers.',
                  style: TextStyle(fontSize: 11.5, color: isMobile ? tokens.infoText : tokens.textMuted, fontWeight: isMobile ? FontWeight.w600 : FontWeight.w400),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        if (filteredBranches.isEmpty)
          isMobile
              ? const IcareGroupedListCard(
                  emptyState: IcareCompactEmptyState(
                    icon: Icons.storefront_outlined,
                    title: 'No matching branches',
                  ),
                  children: [],
                )
              : IcareCard(
                  padding: const EdgeInsets.all(20),
                  child: Text(
                    'No branches match the selected filter.',
                    style: TextStyle(color: tokens.textMuted),
                  ),
                )
        else
          ...filteredBranches.map((b) {
            final parBand = classifyParHealth(b.parPct);
            return Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: IcareCard(
                padding: EdgeInsets.zero,
                topAccentColor: isMobile
                    ? null
                    : (b.zeroOverdue
                        ? tokens.successDot
                        : (parBand.isCritical ? tokens.dangerDot : tokens.warningDot)),
                child: Theme(
                  data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
                  child: Material(
                    type: MaterialType.transparency,
                    child: ExpansionTile(
                      initiallyExpanded: b.overdueAmount > 0 && filteredBranches.length <= 4,
                      tilePadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                      childrenPadding: isMobile
                          ? const EdgeInsets.fromLTRB(10, 0, 10, 10)
                          : const EdgeInsets.fromLTRB(14, 0, 14, 14),
                      title: Wrap(
                        alignment: WrapAlignment.spaceBetween,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        spacing: 8,
                        runSpacing: 6,
                        children: [
                          Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '${b.branchName}${b.branchCode.isNotEmpty ? ' (${b.branchCode})' : ''}',
                                style: TextStyle(fontWeight: FontWeight.w800, fontSize: 14, color: tokens.textPrimary),
                              ),
                              Text(
                                isMobile
                                    ? '${b.areaName} · ${b.officersWithOverdueCount} CO · ${b.openLoansCount} loans'
                                    : '${b.areaName} • ${b.officersWithOverdueCount} officer(s) carrying overdue • ${b.openLoansCount} open loans',
                                style: TextStyle(fontSize: 11.5, color: tokens.textMuted),
                              ),
                            ],
                          ),
                          IcareStatusBadge(
                            label: b.zeroOverdue
                                ? (isMobile ? 'Zero Overdue' : 'Zero Overdue Branch')
                                : (isMobile
                                    ? 'PAR ${b.parPct.toStringAsFixed(1)}%'
                                    : 'Overdue ${CurrencyFormatter.formatNaira(b.overdueAmount)} • PAR ${b.parPct.toStringAsFixed(1)}%'),
                            variant: b.zeroOverdue
                                ? IcareBadgeVariant.success
                                : (parBand.isCritical ? IcareBadgeVariant.danger : IcareBadgeVariant.warning),
                          ),
                        ],
                      ),
                      subtitle: Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Wrap(
                          spacing: 12,
                          runSpacing: 4,
                          children: [
                            if (isMobile && !b.zeroOverdue)
                              _kv(tokens, 'Overdue', CurrencyFormatter.formatNaira(b.overdueAmount), tokens.dangerText),
                            _kv(tokens, 'Active', CurrencyFormatter.formatNaira(b.activeCredit), tokens.textSecondary),
                            _kv(tokens, 'Defaulters', '${b.defaultersCount}', b.defaultersCount > 0 ? tokens.dangerText : tokens.textMuted),
                            _kv(
                              tokens,
                              'Recovered',
                              '${CurrencyFormatter.formatNaira(b.overdueRecovered)} (${b.recoveryRatePct.toStringAsFixed(0)}%)',
                              tokens.infoText,
                            ),
                          ],
                        ),
                      ),
                      children: [
                        if (b.officers.isEmpty)
                          isMobile
                              ? IcareCompactEmptyState(
                                  icon: Icons.verified_outlined,
                                  title: b.zeroOverdue ? 'Clean branch book' : 'No matching officers',
                                  padding: const EdgeInsets.symmetric(vertical: 10),
                                )
                              : Padding(
                                  padding: const EdgeInsets.symmetric(vertical: 8),
                                  child: Text(
                                    b.zeroOverdue
                                        ? 'Clean branch book — no officers carrying overdue exposure.'
                                        : 'No officer activity matches the current filter.',
                                    style: TextStyle(fontSize: 12, color: tokens.textMuted),
                                  ),
                                )
                        else if (isMobile)
                          IcareGroupedListCard(
                            children: b.officers.map((o) {
                              final oBand = classifyParHealth(o.parPct);
                              return IcareGroupedListTile(
                                leadingIcon: Icons.person_outline,
                                leadingColor: o.zeroOverdue ? tokens.successDot : (oBand.isCritical ? tokens.dangerDot : tokens.warningDot),
                                leadingBg: o.zeroOverdue ? tokens.successBg : (oBand.isCritical ? tokens.dangerBg : tokens.warningBg),
                                title: o.officerName,
                                subtitle: 'Loans ${o.overdueLoansCount} · Def ${o.defaultersCount} · Rec ${CurrencyFormatter.formatNaira(o.overdueRecovered)}',
                                trailingAmount: CurrencyFormatter.formatNaira(o.overdueAmount),
                                trailingAmountColor: o.overdueAmount > 0 ? tokens.dangerText : tokens.successText,
                                trailingBadge: IcareStatusBadge(
                                  label: o.zeroOverdue ? 'Clean' : 'PAR ${o.parPct.toStringAsFixed(1)}%',
                                  variant: o.zeroOverdue
                                      ? IcareBadgeVariant.success
                                      : (oBand.isCritical ? IcareBadgeVariant.danger : IcareBadgeVariant.warning),
                                  showDot: false,
                                ),
                              );
                            }).toList(),
                          )
                        else
                          ...b.officers.map((o) {
                            final oBand = classifyParHealth(o.parPct);
                            return Container(
                              margin: const EdgeInsets.only(top: 8),
                              padding: const EdgeInsets.all(11),
                              decoration: BoxDecoration(
                                color: tokens.surfaceSubtle,
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(color: tokens.borderSubtle),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                    children: [
                                      Expanded(
                                        child: Text(
                                          o.officerName,
                                          style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13, color: tokens.textPrimary),
                                        ),
                                      ),
                                      IcareStatusBadge(
                                        label: o.zeroOverdue ? 'Clean' : 'PAR ${o.parPct.toStringAsFixed(1)}%',
                                        variant: o.zeroOverdue
                                            ? IcareBadgeVariant.success
                                            : (oBand.isCritical ? IcareBadgeVariant.danger : IcareBadgeVariant.warning),
                                        showDot: false,
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 6),
                                  Wrap(
                                    spacing: 14,
                                    runSpacing: 4,
                                    children: [
                                      _kv(tokens, 'Overdue', CurrencyFormatter.formatNaira(o.overdueAmount),
                                          o.overdueAmount > 0 ? tokens.dangerText : tokens.successText),
                                      _kv(tokens, 'Overdue Loans', '${o.overdueLoansCount}', tokens.textSecondary),
                                      _kv(tokens, 'Defaulters', '${o.defaultersCount}', tokens.textSecondary),
                                      _kv(
                                        tokens,
                                        'Recovered',
                                        '${CurrencyFormatter.formatNaira(o.overdueRecovered)} (${o.recoveryRatePct.toStringAsFixed(0)}%)',
                                        tokens.infoText,
                                      ),
                                      if (o.lastRecoveryDate != null && o.lastRecoveryDate!.isNotEmpty)
                                        _kv(tokens, 'Last Recovery', o.lastRecoveryDate!, tokens.textMuted),
                                    ],
                                  ),
                                ],
                              ),
                            );
                          }),
                      ],
                    ),
                  ),
                ),
              ),
            );
          }),
      ],
    );
  }

  Widget _kv(IcareSurfaceTokens tokens, String label, String val, Color color) {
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
