import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../../core/theme/icare_theme_tokens.dart';
import '../../../core/widgets/icare_card.dart';
import '../../../core/widgets/icare_status_badge.dart';
import '../../shared/data/overdue_monitor_api_service.dart';
import '../../shared/presentation/widgets/overdue_monitor_view.dart';
import '../data/datasources/admin_api_service.dart';
import '../data/models/admin_dashboard_models.dart';
import 'widgets/admin_overview_tab.dart';
import 'widgets/admin_rankings_tab.dart';
import 'widgets/admin_responsive.dart';
import 'widgets/admin_risk_tab.dart';

// State Providers for Admin Dashboard
final adminActiveTabProvider = StateProvider.autoDispose<int>(
  (ref) => 0,
); // 0=Overview, 1=Rankings, 2=Overdues & Recoveries, 3=Loan Health & Risk
final adminDashboardPeriodProvider = StateProvider.autoDispose<AdminPeriod>(
  (ref) => AdminPeriod.today,
);
final adminPerformanceYearProvider = StateProvider.autoDispose<int>(
  (ref) => DateTime.now().year,
);
final adminDashboardMonthProvider = StateProvider.autoDispose<int>(
  (ref) => DateTime.now().month,
);
final adminSelectedBranchFilterProvider = StateProvider.autoDispose<String?>(
  (ref) => null,
);
final adminDateProvider = StateProvider.autoDispose<DateTime>(
  (ref) => DateTime.now(),
);
final adminCalendarMode7dProvider = StateProvider.autoDispose<bool>(
  (ref) => false,
); // false = 5-day Mon-Fri, true = 7-day

const List<String> _monthLabels = [
  'January',
  'February',
  'March',
  'April',
  'May',
  'June',
  'July',
  'August',
  'September',
  'October',
  'November',
  'December',
];

class AdminDashboardScreen extends ConsumerStatefulWidget {
  const AdminDashboardScreen({super.key});

  @override
  ConsumerState<AdminDashboardScreen> createState() =>
      _AdminDashboardScreenState();
}

class _AdminDashboardScreenState extends ConsumerState<AdminDashboardScreen>
    with SingleTickerProviderStateMixin {
  String? _statusBannerText;
  bool _isSuccessBanner = true;

  final Map<int, double> _tabScrollOffsets = {0: 0.0, 1: 0.0, 2: 0.0, 3: 0.0};
  final List<ScrollController> _tabScrollControllers = [
    ScrollController(),
    ScrollController(),
    ScrollController(),
    ScrollController(),
  ];

  late final AnimationController _tabAnimController;
  late final Animation<double> _tabFadeAnim;
  late final Animation<Offset> _tabSlideAnim;

  @override
  void initState() {
    super.initState();
    _tabAnimController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 200),
      value: 1.0,
    );
    _tabFadeAnim = CurvedAnimation(
      parent: _tabAnimController,
      curve: Curves.easeOutCubic,
    );
    _tabSlideAnim = Tween<Offset>(
      begin: const Offset(0.0, 0.015),
      end: Offset.zero,
    ).animate(
      CurvedAnimation(
        parent: _tabAnimController,
        curve: Curves.easeOutCubic,
      ),
    );
  }

  @override
  void dispose() {
    _tabAnimController.dispose();
    for (final c in _tabScrollControllers) {
      c.dispose();
    }
    super.dispose();
  }

  void _showFeedback(String message, {bool isSuccess = true}) {
    setState(() {
      _statusBannerText = message;
      _isSuccessBanner = isSuccess;
    });
    Future.delayed(const Duration(seconds: 4), () {
      if (mounted) setState(() => _statusBannerText = null);
    });
  }

  void _selectTab(BuildContext context, int newTab, int currentTab) {
    if (newTab == currentTab) return;

    final ancestorScrollable = Scrollable.maybeOf(context);
    if (ancestorScrollable != null && ancestorScrollable.position.hasPixels) {
      _tabScrollOffsets[currentTab] = ancestorScrollable.position.pixels;
    }

    ref.read(adminActiveTabProvider.notifier).state = newTab;

    final disableAnimations =
        MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    if (!disableAnimations) {
      _tabAnimController.forward(from: 0.0);
    } else {
      _tabAnimController.value = 1.0;
    }

    if (ancestorScrollable != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final pos = ancestorScrollable.position;
        if (pos.hasPixels && pos.hasContentDimensions) {
          final target = (_tabScrollOffsets[newTab] ?? 0.0)
              .clamp(pos.minScrollExtent, pos.maxScrollExtent);
          pos.jumpTo(target);
        }
      });
    }
  }

  Future<void> _refreshActiveTab(
    int activeTab,
    AdminOpsQuery opsQuery,
    AdminPerfQuery perfQuery,
    AdminRiskQuery riskQuery,
    OverdueMonitorQuery overdueQuery,
  ) async {
    if (activeTab == 0) {
      ref.invalidate(adminOperationsProvider(opsQuery));
      await ref.read(adminOperationsProvider(opsQuery).future);
    } else if (activeTab == 1) {
      ref.invalidate(institutionPerformanceProvider(perfQuery));
      await ref.read(institutionPerformanceProvider(perfQuery).future);
    } else if (activeTab == 2) {
      ref.invalidate(overdueMonitorProvider(overdueQuery));
      await ref.read(overdueMonitorProvider(overdueQuery).future);
    } else {
      ref.invalidate(adminRiskHealthProvider(riskQuery));
      ref.invalidate(institutionPerformanceProvider(perfQuery));
      await ref.read(adminRiskHealthProvider(riskQuery).future);
    }
  }

  @override
  Widget build(BuildContext context) {
    final activeTab = ref.watch(adminActiveTabProvider);
    final selectedPeriod = ref.watch(adminDashboardPeriodProvider);
    final selectedDate = ref.watch(adminDateProvider);
    final dateStr = DateFormat('yyyy-MM-dd').format(selectedDate);
    final year = ref.watch(adminPerformanceYearProvider);
    final month = ref.watch(adminDashboardMonthProvider);

    final opsQuery = AdminOpsQuery(
      period: selectedPeriod.apiValue,
      businessDate: dateStr,
      year: year,
      month: month,
    );
    final perfQuery = AdminPerfQuery(
      period: selectedPeriod.apiValue,
      year: year,
      month: month,
      businessDate: dateStr,
    );
    final riskQuery = AdminRiskQuery(
      period: selectedPeriod.apiValue,
      year: year,
      month: month,
      businessDate: dateStr,
    );
    final overdueQuery = OverdueMonitorQuery(
      period: selectedPeriod.apiValue,
      year: year,
      month: month,
      businessDate: dateStr,
    );

    final opsAsync = ref.watch(adminOperationsProvider(opsQuery));
    ref.watch(institutionPerformanceProvider(perfQuery));
    ref.watch(adminRiskHealthProvider(riskQuery));

    final pendingApprovalsCount = opsAsync.maybeWhen(
      data: (d) => d.pendingReversalsCount + d.pendingHighLoansCount,
      orElse: () => 0,
    );
    final bds = opsAsync.valueOrNull?.businessDateStatus;

    return LayoutBuilder(
      builder: (context, outerConstraints) {
        final hasBoundedHeight = outerConstraints.hasBoundedHeight;

        if (hasBoundedHeight) {
          return AdminResponsiveContainer(
            builder: (context, size, _) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _buildInstitutionalHeader(
                    context,
                    selectedDate,
                    selectedPeriod,
                    size,
                    activeTab: activeTab,
                    year: year,
                    month: month,
                    businessDateStatus: bds,
                    opsQuery: opsQuery,
                    perfQuery: perfQuery,
                    riskQuery: riskQuery,
                    overdueQuery: overdueQuery,
                  ),
                  const SizedBox(height: 12),
                  if (_statusBannerText != null) _buildStatusBanner(),
                  _buildWorkspaceSegmentedTabs(
                    context,
                    activeTab,
                    size,
                    pendingApprovalsCount: pendingApprovalsCount,
                  ),
                  const SizedBox(height: 14),
                  Expanded(
                    child: FadeTransition(
                      opacity: _tabFadeAnim,
                      child: SlideTransition(
                        position: _tabSlideAnim,
                        child: IndexedStack(
                          index: activeTab,
                          children: [
                            RefreshIndicator(
                              color: IcareSurfaceTokens.of(context).brandPrimary,
                              onRefresh: () => _refreshActiveTab(
                                0,
                                opsQuery,
                                perfQuery,
                                riskQuery,
                                overdueQuery,
                              ),
                              child: SingleChildScrollView(
                                controller: _tabScrollControllers[0],
                                physics: const AlwaysScrollableScrollPhysics(),
                                child: AdminOverviewTab(
                                  query: opsQuery,
                                  size: size,
                                  onReversalDecision: _handleReversalApproval,
                                  onLoanDecision: _handleLoanApproval,
                                ),
                              ),
                            ),
                            RefreshIndicator(
                              color: IcareSurfaceTokens.of(context).brandPrimary,
                              onRefresh: () => _refreshActiveTab(
                                1,
                                opsQuery,
                                perfQuery,
                                riskQuery,
                                overdueQuery,
                              ),
                              child: SingleChildScrollView(
                                controller: _tabScrollControllers[1],
                                physics: const AlwaysScrollableScrollPhysics(),
                                child: AdminRankingsTab(
                                  size: size,
                                  query: perfQuery,
                                ),
                              ),
                            ),
                            RefreshIndicator(
                              color: IcareSurfaceTokens.of(context).brandPrimary,
                              onRefresh: () => _refreshActiveTab(
                                2,
                                opsQuery,
                                perfQuery,
                                riskQuery,
                                overdueQuery,
                              ),
                              child: SingleChildScrollView(
                                controller: _tabScrollControllers[2],
                                physics: const AlwaysScrollableScrollPhysics(),
                                child: OverdueMonitorView(
                                  embedded: true,
                                  externalPeriod: selectedPeriod.apiValue,
                                  externalYear: year,
                                  externalMonth: month,
                                  externalBusinessDate: dateStr,
                                ),
                              ),
                            ),
                            RefreshIndicator(
                              color: IcareSurfaceTokens.of(context).brandPrimary,
                              onRefresh: () => _refreshActiveTab(
                                3,
                                opsQuery,
                                perfQuery,
                                riskQuery,
                                overdueQuery,
                              ),
                              child: SingleChildScrollView(
                                controller: _tabScrollControllers[3],
                                physics: const AlwaysScrollableScrollPhysics(),
                                child: AdminRiskTab(
                                  size: size,
                                  riskQuery: riskQuery,
                                  perfQuery: perfQuery,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              );
            },
          );
        }

        return AdminResponsiveContainer(
          padding: EdgeInsets.zero,
          builder: (context, size, _) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _buildInstitutionalHeader(
                  context,
                  selectedDate,
                  selectedPeriod,
                  size,
                  activeTab: activeTab,
                  year: year,
                  month: month,
                  businessDateStatus: bds,
                  opsQuery: opsQuery,
                  perfQuery: perfQuery,
                  riskQuery: riskQuery,
                  overdueQuery: overdueQuery,
                ),
                const SizedBox(height: 14),
                if (_statusBannerText != null) _buildStatusBanner(),
                _buildWorkspaceSegmentedTabs(
                  context,
                  activeTab,
                  size,
                  pendingApprovalsCount: pendingApprovalsCount,
                ),
                const SizedBox(height: 18),
                FadeTransition(
                  opacity: _tabFadeAnim,
                  child: SlideTransition(
                    position: _tabSlideAnim,
                    child: IndexedStack(
                      index: activeTab,
                      children: [
                        Visibility(
                          visible: activeTab == 0,
                          maintainState: true,
                          child: AdminOverviewTab(
                            query: opsQuery,
                            size: size,
                            onReversalDecision: _handleReversalApproval,
                            onLoanDecision: _handleLoanApproval,
                          ),
                        ),
                        Visibility(
                          visible: activeTab == 1,
                          maintainState: true,
                          child: AdminRankingsTab(
                            size: size,
                            query: perfQuery,
                          ),
                        ),
                        Visibility(
                          visible: activeTab == 2,
                          maintainState: true,
                          child: OverdueMonitorView(
                            embedded: true,
                            externalPeriod: selectedPeriod.apiValue,
                            externalYear: year,
                            externalMonth: month,
                            externalBusinessDate: dateStr,
                          ),
                        ),
                        Visibility(
                          visible: activeTab == 3,
                          maintainState: true,
                          child: AdminRiskTab(
                            size: size,
                            riskQuery: riskQuery,
                            perfQuery: perfQuery,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            );
          },
        );
      },
    );
  }

  Widget _buildStatusBanner() {
    final tokens = IcareSurfaceTokens.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      margin: const EdgeInsets.only(bottom: 14),
      decoration: BoxDecoration(
        color: _isSuccessBanner ? tokens.successBg : tokens.dangerBg,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: _isSuccessBanner ? tokens.successBorder : tokens.dangerBorder,
        ),
      ),
      child: Row(
        children: [
          Icon(
            _isSuccessBanner ? Icons.check_circle_outline : Icons.error_outline,
            color: _isSuccessBanner ? tokens.successDot : tokens.dangerDot,
            size: 18,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              _statusBannerText!,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: _isSuccessBanner ? tokens.successText : tokens.dangerText,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildInstitutionalHeader(
    BuildContext context,
    DateTime selectedDate,
    AdminPeriod selectedPeriod,
    AdminSize size, {
    required int activeTab,
    required int year,
    required int month,
    BusinessDateStatusModel? businessDateStatus,
    required AdminOpsQuery opsQuery,
    required AdminPerfQuery perfQuery,
    required AdminRiskQuery riskQuery,
    required OverdueMonitorQuery overdueQuery,
  }) {
    final isCompact = size.isCompact;
    final tokens = IcareSurfaceTokens.of(context);
    final currentYear = DateTime.now().year;
    final availableYears = [currentYear, currentYear - 1, currentYear - 2];

    final formattedWindow = selectedPeriod == AdminPeriod.today
        ? DateFormat('EEEE, MMMM d, yyyy').format(selectedDate).toUpperCase()
        : selectedPeriod == AdminPeriod.month
            ? '${_monthLabels[month - 1]} $year'.toUpperCase()
            : 'YTD $year (JAN 1 – DEC 31)';

    final bool showClosedBadge = businessDateStatus != null
        ? !businessDateStatus.isWorkingDay
        : selectedDate.weekday >= 6;
    final String closedReason = businessDateStatus != null &&
            businessDateStatus.statusReason.isNotEmpty
        ? businessDateStatus.statusReason
        : 'Weekend (Closed)';

    final tabTitle = activeTab == 0
        ? 'Institutional Overview'
        : activeTab == 1
            ? 'Branch & Officer Rankings'
            : activeTab == 2
                ? 'Overdues & Recoveries'
                : 'Loan Health & Risk';
    final tabSubtitle = activeTab == 0
        ? 'Live institution-wide expected vs collections, savings, disbursements, targets, member growth, and active loans.'
        : activeTab == 1
            ? 'Rankings by zero-overdue priority, bonus targets, schedule compliance, net member growth, and assets sold.'
            : activeTab == 2
                ? 'Branch and officer overdue exposure and recoveries across all operational branches.'
                : 'Monitor overdue exposure, recoveries, full loan completions, and excess collections.';

    return IcareCard(
      padding: EdgeInsets.all(isCompact ? 14 : 18),
      topAccentColor: tokens.brandPrimary,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 10,
            runSpacing: 10,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: tokens.brandSoftBg,
                      borderRadius: BorderRadius.circular(9),
                      border: Border.all(color: tokens.brandSoftBorder),
                    ),
                    child: Icon(
                      Icons.account_balance,
                      size: 18,
                      color: tokens.brandPrimary,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'ICARE',
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w900,
                          letterSpacing: 1.1,
                          color: tokens.textPrimary,
                        ),
                      ),
                      Text(
                        'HEAD OFFICE EXECUTIVE',
                        style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 0.8,
                          color: tokens.textMuted,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Container(
                    padding: const EdgeInsets.all(3),
                    decoration: BoxDecoration(
                      color: tokens.surfaceSubtle,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: tokens.borderSubtle),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: AdminPeriod.values.map((p) {
                        final isSel = selectedPeriod == p;
                        return InkWell(
                          onTap: () => ref
                              .read(adminDashboardPeriodProvider.notifier)
                              .state = p,
                          borderRadius: BorderRadius.circular(6),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 11,
                              vertical: 6,
                            ),
                            decoration: BoxDecoration(
                              color: isSel
                                  ? tokens.brandPrimaryDark
                                  : Colors.transparent,
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              p.label,
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w700,
                                color: isSel
                                    ? Colors.white
                                    : tokens.textSecondary,
                              ),
                            ),
                          ),
                        );
                      }).toList(),
                    ),
                  ),
                  if (selectedPeriod == AdminPeriod.today)
                    OutlinedButton.icon(
                      onPressed: () => _pickDate(context),
                      icon: Icon(
                        Icons.calendar_today_outlined,
                        size: 14,
                        color: tokens.textSecondary,
                      ),
                      label: Text(
                        DateFormat('dd MMM yyyy').format(selectedDate),
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w700,
                          color: tokens.textPrimary,
                        ),
                      ),
                      style: OutlinedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 8,
                        ),
                        side: BorderSide(color: tokens.borderSubtle),
                        minimumSize: const Size(0, 32),
                      ),
                    ),
                  if (selectedPeriod == AdminPeriod.month)
                    Container(
                      height: 32,
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      decoration: BoxDecoration(
                        color: tokens.surfaceSubtle,
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(color: tokens.borderSubtle),
                      ),
                      child: DropdownButtonHideUnderline(
                        child: DropdownButton<int>(
                          value: month,
                          dropdownColor: tokens.surfaceElevated,
                          isDense: true,
                          items: List.generate(
                            12,
                            (idx) => DropdownMenuItem(
                              value: idx + 1,
                              child: Text(
                                _monthLabels[idx].substring(0, 3),
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w700,
                                  color: tokens.textPrimary,
                                ),
                              ),
                            ),
                          ),
                          onChanged: (v) {
                            if (v != null) {
                              ref
                                  .read(adminDashboardMonthProvider.notifier)
                                  .state = v;
                            }
                          },
                        ),
                      ),
                    ),
                  if (selectedPeriod != AdminPeriod.today)
                    Container(
                      height: 32,
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      decoration: BoxDecoration(
                        color: tokens.surfaceSubtle,
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(color: tokens.borderSubtle),
                      ),
                      child: DropdownButtonHideUnderline(
                        child: DropdownButton<int>(
                          value: availableYears.contains(year)
                              ? year
                              : currentYear,
                          dropdownColor: tokens.surfaceElevated,
                          isDense: true,
                          items: availableYears
                              .map(
                                (y) => DropdownMenuItem(
                                  value: y,
                                  child: Text(
                                    '$y',
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w700,
                                      color: tokens.textPrimary,
                                    ),
                                  ),
                                ),
                              )
                              .toList(),
                          onChanged: (v) {
                            if (v != null) {
                              ref
                                  .read(adminPerformanceYearProvider.notifier)
                                  .state = v;
                            }
                          },
                        ),
                      ),
                    ),
                  if (showClosedBadge)
                    IcareStatusBadge(
                      label: closedReason,
                      variant: IcareBadgeVariant.warning,
                    ),
                  IconButton(
                    onPressed: () => _refreshActiveTab(
                      activeTab,
                      opsQuery,
                      perfQuery,
                      riskQuery,
                      overdueQuery,
                    ),
                    icon: Icon(
                      Icons.refresh_rounded,
                      size: 18,
                      color: tokens.textSecondary,
                    ),
                    tooltip: 'Refresh current tab',
                    visualDensity: VisualDensity.compact,
                    constraints: const BoxConstraints(
                      minWidth: 34,
                      minHeight: 34,
                    ),
                    padding: const EdgeInsets.all(6),
                    splashRadius: 18,
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 12),
          Text(
            formattedWindow,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.8,
              color: tokens.textMuted,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            tabTitle,
            style: TextStyle(
              fontSize: 22,
              fontWeight: FontWeight.w800,
              color: tokens.textPrimary,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            tabSubtitle,
            style: TextStyle(
              fontSize: 13,
              color: tokens.textMuted,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildWorkspaceSegmentedTabs(
    BuildContext context,
    int activeTab,
    AdminSize size, {
    required int pendingApprovalsCount,
  }) {
    final isCompact = size.isCompact;
    final tokens = IcareSurfaceTokens.of(context);
    final tabs = [
      (
        label: 'Overview',
        shortLabel: 'Overview',
        icon: Icons.dashboard_outlined,
        badgeCount: pendingApprovalsCount,
      ),
      (
        label: 'Rankings',
        shortLabel: 'Rankings',
        icon: Icons.leaderboard_outlined,
        badgeCount: 0,
      ),
      (
        label: 'Overdues & Recoveries',
        shortLabel: 'Overdues',
        icon: Icons.assignment_late_outlined,
        badgeCount: 0,
      ),
      (
        label: 'Loan Health & Risk',
        shortLabel: 'Risk',
        icon: Icons.shield_outlined,
        badgeCount: 0,
      ),
    ];

    return Container(
      decoration: BoxDecoration(
        color: tokens.surfaceSubtle,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: tokens.borderSubtle),
      ),
      padding: const EdgeInsets.all(4),
      child: Row(
        children: List.generate(tabs.length, (idx) {
          final isSelected = activeTab == idx;
          final tab = tabs[idx];
          final displayLabel = isCompact ? tab.shortLabel : tab.label;

          return Expanded(
            child: InkWell(
              key: ValueKey('admin_tab_$idx'),
              onTap: () => _selectTab(context, idx, activeTab),
              borderRadius: BorderRadius.circular(6),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 180),
                curve: Curves.easeOutCubic,
                padding: EdgeInsets.symmetric(
                  vertical: 9,
                  horizontal: isCompact ? 4 : 8,
                ),
                decoration: BoxDecoration(
                  color: isSelected ? tokens.surface : Colors.transparent,
                  borderRadius: BorderRadius.circular(6),
                  boxShadow: isSelected
                      ? [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: tokens.isDark ? 0.24 : 0.05),
                            blurRadius: 4,
                            offset: const Offset(0, 1),
                          ),
                        ]
                      : null,
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(
                      tab.icon,
                      size: isCompact ? 14 : 15,
                      color: isSelected ? tokens.brandPrimary : tokens.textMuted,
                    ),
                    SizedBox(width: isCompact ? 3 : 6),
                    Flexible(
                      child: Text(
                        displayLabel,
                        style: TextStyle(
                          fontSize: isCompact ? 11 : 12.5,
                          fontWeight: isSelected ? FontWeight.w700 : FontWeight.w600,
                          color: isSelected ? tokens.brandPrimary : tokens.textMuted,
                        ),
                        overflow: TextOverflow.ellipsis,
                        maxLines: 1,
                      ),
                    ),
                    if (tab.badgeCount > 0) ...[
                      const SizedBox(width: 4),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 5,
                          vertical: 1.5,
                        ),
                        decoration: BoxDecoration(
                          color: tokens.dangerDot,
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          '${tab.badgeCount}',
                          style: const TextStyle(
                            fontSize: 9.5,
                            fontWeight: FontWeight.w800,
                            color: Colors.white,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          );
        }),
      ),
    );
  }

  Future<void> _pickDate(BuildContext context) async {
    final current = ref.read(adminDateProvider);
    final picked = await showDatePicker(
      context: context,
      initialDate: current,
      firstDate: DateTime(2024),
      lastDate: DateTime.now().add(const Duration(days: 30)),
    );
    if (picked != null) {
      ref.read(adminDateProvider.notifier).state = picked;
    }
  }

  Future<void> _handleReversalApproval(String requestId, bool approve) async {
    final api = ref.read(adminApiServiceProvider);
    final success = approve
        ? await api.approveReversal(requestId)
        : await api.rejectReversal(requestId);
    if (success) {
      _showFeedback(
        approve
            ? 'Correction approved and ledger reversed.'
            : 'Correction request rejected.',
      );
      ref.invalidate(adminOperationsProvider);
    } else {
      _showFeedback('Action failed. Please retry.', isSuccess: false);
    }
  }

  Future<void> _handleLoanApproval(String loanId, bool approve) async {
    final api = ref.read(adminApiServiceProvider);
    final success = approve
        ? await api.approveLoan(loanId)
        : await api.rejectLoan(loanId);
    if (success) {
      _showFeedback(
        approve
            ? 'Loan application approved and disbursed.'
            : 'Loan application rejected.',
      );
      ref.invalidate(adminOperationsProvider);
    } else {
      _showFeedback('Action failed. Please retry.', isSuccess: false);
    }
  }
}
