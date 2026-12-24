import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/theme/icare_theme_tokens.dart';
import '../../../core/widgets/icare_card.dart';
import '../../../core/widgets/icare_data_table.dart';
import '../../../core/widgets/icare_metric_card.dart';
import '../../../core/widgets/icare_skeleton_loader.dart';
import '../../../core/widgets/icare_status_badge.dart';
import '../../bm/presentation/providers/user_management_providers.dart';
import '../../bm/presentation/widgets/um_shared_widgets.dart';
import '../../shared/presentation/co_app_scaffold.dart';
import '../data/hr_api_service.dart';
import 'hr_workforce_logs_screen.dart';

class HrDashboardScreen extends ConsumerStatefulWidget {
  const HrDashboardScreen({super.key});

  @override
  ConsumerState<HrDashboardScreen> createState() => _HrDashboardScreenState();
}

class _HrDashboardScreenState extends ConsumerState<HrDashboardScreen> {
  final _branchSearchCtrl = TextEditingController();
  bool _vacantBmOnly = false;

  @override
  void dispose() {
    _branchSearchCtrl.dispose();
    super.dispose();
  }

  void _openDirectory({
    String tab = 'Users Directory',
    String? branchFilter,
    String? statusFilter,
    bool openTransfer = false,
  }) {
    ref.read(umTargetTabProvider.notifier).state = tab;
    if (branchFilter != null) {
      ref.read(umTargetBranchFilterProvider.notifier).state = branchFilter;
    }
    if (statusFilter != null) {
      ref.read(umTargetStatusFilterProvider.notifier).state = statusFilter;
    }
    if (openTransfer) {
      ref.read(umOpenTransferDialogProvider.notifier).state = true;
    }
    ref.read(activeCoPageProvider.notifier).state = 'User Management';
  }

  void _openWorkforceLogs({int tabIndex = 0}) {
    ref.read(hrWorkforceLogsTargetTabProvider.notifier).state = tabIndex;
    ref.read(activeCoPageProvider.notifier).state = 'Workforce Logs';
  }

  @override
  Widget build(BuildContext context) {
    final tokens = IcareSurfaceTokens.of(context);
    final asyncDashboard = ref.watch(hrDashboardProvider);

    ref.listen<int>(globalRefreshSignalProvider, (prev, next) {
      if (next != prev) {
        ref.invalidate(hrDashboardProvider);
      }
    });

    return asyncDashboard.when(
      loading: () => const IcareFormSkeleton(fieldCount: 6),
      error: (err, _) => buildUmErrorCard(
        context,
        err,
        onRetry: () => ref.invalidate(hrDashboardProvider),
      ),
      data: (data) {
        return LayoutBuilder(
          builder: (context, constraints) {
            final width = constraints.maxWidth;
            final isDesktop = width >= 920;
            final isTablet = width >= 580;
            final isMobile = width < 640;
            final cardCols = isDesktop ? 3 : (isTablet ? 2 : 1);
            final cardWidth = (width - (cardCols - 1) * 12) / cardCols;
            final miniCols = isDesktop ? 4 : (isTablet ? 2 : 1);
            final miniWidth = (width - (miniCols - 1) * 12) / miniCols;

            return Column(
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
                          'Human Resources Command Center',
                          style: TextStyle(
                            fontSize: isDesktop ? 24 : 20,
                            fontWeight: FontWeight.w800,
                            color: tokens.textPrimary,
                            letterSpacing: -0.4,
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          'Live workforce headcount, branch staffing coverage, verified email readiness, dossiers, and transfers.',
                          style:
                              TextStyle(fontSize: 13, color: tokens.textMuted),
                        ),
                      ],
                    ),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        OutlinedButton.icon(
                          onPressed: () => _openWorkforceLogs(tabIndex: 0),
                          icon:
                              const Icon(Icons.receipt_long_outlined, size: 16),
                          label: const Text('Workforce Logs'),
                        ),
                        OutlinedButton.icon(
                          onPressed: () => _openDirectory(
                            tab: 'Users Directory',
                            openTransfer: true,
                          ),
                          icon:
                              const Icon(Icons.compare_arrows_rounded, size: 16),
                          label: const Text('Post / Transfer Staff'),
                        ),
                        ElevatedButton.icon(
                          onPressed: () => _openDirectory(
                            tab: 'Users Directory',
                            branchFilter: 'ALL',
                            statusFilter: 'ALL',
                          ),
                          icon: const Icon(Icons.people_alt_outlined, size: 16),
                          label: const Text('Open Staff Directory'),
                        ),
                      ],
                    ),
                  ],
                ),
                if (!data.schemaReady) ...[
                  const SizedBox(height: 14),
                  buildUmInfoCard(
                    context,
                    'Extended HR dossier and branch transfer history tables are not initialized yet. Directory metrics and login telemetry remain active.',
                  ),
                ],
                const SizedBox(height: 16),
                Wrap(
                  spacing: 12,
                  runSpacing: 12,
                  children: [
                    SizedBox(
                      width: cardWidth,
                      child: InkWell(
                        borderRadius: BorderRadius.circular(12),
                        onTap: () => _openDirectory(
                          branchFilter: 'ALL',
                          statusFilter: 'ALL',
                        ),
                        child: IcareMetricCard(
                          label: 'Total Staff Accounts',
                          value: '${data.totalStaff}',
                          delta:
                              '${data.activeStaff} active · ${data.inactiveStaff} inactive · Tap to view',
                          isFullEmerald: true,
                          icon: Icons.groups_outlined,
                        ),
                      ),
                    ),
                    SizedBox(
                      width: cardWidth,
                      child: InkWell(
                        borderRadius: BorderRadius.circular(12),
                        onTap: () => _openDirectory(
                          branchFilter: 'ALL',
                          statusFilter: 'UNVERIFIED_EMAIL',
                        ),
                        child: IcareMetricCard(
                          label: 'Verified Recovery Emails',
                          value: '${data.verifiedEmailCount}',
                          delta:
                              '${data.unverifiedEmailCount} pending · Tap to filter',
                          topBorderColor: tokens.successDot,
                          statusTextColor: tokens.successText,
                          icon: Icons.mark_email_read_outlined,
                        ),
                      ),
                    ),
                    SizedBox(
                      width: cardWidth,
                      child: IcareMetricCard(
                        label: 'Email 2FA Enrolled',
                        value: '${data.email2faEnabledCount}',
                        delta: 'Verified two-factor coverage',
                        topBorderColor: tokens.brandPrimary,
                        icon: Icons.verified_user_outlined,
                      ),
                    ),
                    SizedBox(
                      width: cardWidth,
                      child: InkWell(
                        borderRadius: BorderRadius.circular(12),
                        onTap: () => _openDirectory(
                          branchFilter: 'ALL',
                          statusFilter: 'INCOMPLETE_DOSSIER',
                        ),
                        child: IcareMetricCard(
                          label: 'Incomplete HR Dossiers',
                          value: '${data.incompleteDossierCount}',
                          delta: 'Active staff missing profile · Tap to filter',
                          topBorderColor: data.incompleteDossierCount > 0
                              ? tokens.warningDot
                              : tokens.successDot,
                          icon: Icons.folder_shared_outlined,
                        ),
                      ),
                    ),
                    SizedBox(
                      width: cardWidth,
                      child: InkWell(
                        borderRadius: BorderRadius.circular(12),
                        onTap: () => _openWorkforceLogs(tabIndex: 1),
                        child: IcareMetricCard(
                          label: 'Failed Sign-Ins (24h)',
                          value: '${data.failedLogins24h}',
                          delta: 'Recent rejections · Tap for Login History',
                          topBorderColor: data.failedLogins24h > 0
                              ? tokens.dangerDot
                              : tokens.successDot,
                          statusTextColor: data.failedLogins24h > 0
                              ? tokens.dangerText
                              : tokens.successText,
                          icon: Icons.gpp_maybe_outlined,
                        ),
                      ),
                    ),
                    SizedBox(
                      width: cardWidth,
                      child: IcareMetricCard(
                        label: 'Active Operational Units',
                        value: '${data.byBranch.length}',
                        delta: 'Branches & Head Office with active staff',
                        topBorderColor: tokens.infoDot,
                        icon: Icons.apartment_outlined,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 12,
                  runSpacing: 12,
                  children: [
                    SizedBox(
                      width: miniWidth,
                      child: InkWell(
                        borderRadius: BorderRadius.circular(12),
                        onTap: () => setState(() => _vacantBmOnly = true),
                        child: IcareMetricCard(
                          label: 'Branches Missing BM',
                          value: '${data.branchesMissingBm}',
                          delta: data.branchesMissingBm > 0
                              ? 'Tap to filter table below'
                              : 'Every branch staffed',
                          topBorderColor: data.branchesMissingBm > 0
                              ? tokens.dangerDot
                              : tokens.successDot,
                          statusTextColor: data.branchesMissingBm > 0
                              ? tokens.dangerText
                              : tokens.successText,
                          icon: Icons.person_off_outlined,
                        ),
                      ),
                    ),
                    SizedBox(
                      width: miniWidth,
                      child: IcareMetricCard(
                        label: 'New Hires (30d)',
                        value: '${data.newHires30d}',
                        delta: 'Joined in last 30 days',
                        topBorderColor: tokens.successDot,
                        icon: Icons.person_add_outlined,
                      ),
                    ),
                    SizedBox(
                      width: miniWidth,
                      child: IcareMetricCard(
                        label: 'Exits / Deactivations (30d)',
                        value: '${data.exitsOrDeactivations30d}',
                        delta: 'Offboarded in last 30 days',
                        topBorderColor: tokens.warningDot,
                        icon: Icons.person_remove_outlined,
                      ),
                    ),
                    SizedBox(
                      width: miniWidth,
                      child: InkWell(
                        borderRadius: BorderRadius.circular(12),
                        onTap: () => _openWorkforceLogs(tabIndex: 2),
                        child: IcareMetricCard(
                          label: 'Transfers (30d)',
                          value: '${data.transfers30d}',
                          delta: 'Postings · Tap for Transfer History',
                          topBorderColor: tokens.infoDot,
                          icon: Icons.swap_horiz_rounded,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 18),
                _buildBranchStaffingTable(
                  tokens,
                  data.branchStaffingCoverage,
                  isMobile,
                ),
                const SizedBox(height: 16),
                if (isDesktop)
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: _BreakdownCard(
                          title: 'Active Headcount by Role',
                          items: data.byRole,
                          emptyLabel: 'No active roles found.',
                        ),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: _RecentTransfersCard(
                          transfers: data.recentTransfers,
                        ),
                      ),
                    ],
                  )
                else ...[
                  _BreakdownCard(
                    title: 'Active Headcount by Role',
                    items: data.byRole,
                    emptyLabel: 'No active roles found.',
                  ),
                  const SizedBox(height: 12),
                  _RecentTransfersCard(transfers: data.recentTransfers),
                ],
                const SizedBox(height: 14),
                _RecentLoginsCard(logins: data.recentLogins),
              ],
            );
          },
        );
      },
    );
  }

  Widget _buildBranchStaffingTable(
    IcareSurfaceTokens tokens,
    List<HrBranchStaffingItem> allBranches,
    bool isMobile,
  ) {
    final q = _branchSearchCtrl.text.trim().toLowerCase();
    final filtered = allBranches.where((b) {
      if (_vacantBmOnly && b.hasBranchManager) return false;
      if (q.isNotEmpty) {
        return b.branchName.toLowerCase().contains(q) ||
            b.areaName.toLowerCase().contains(q) ||
            (b.branchManagerName ?? '').toLowerCase().contains(q);
      }
      return true;
    }).toList();

    return IcareCard(
      padding: EdgeInsets.all(isMobile ? 12 : 16),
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
                    'Branch Staffing Health',
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w800,
                      color: tokens.textPrimary,
                    ),
                  ),
                  Text(
                    'All operational branches (${filtered.length} of ${allBranches.length} shown).',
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
                    width: isMobile ? double.infinity : 220,
                    child: TextField(
                      controller: _branchSearchCtrl,
                      onChanged: (_) => setState(() {}),
                      decoration: const InputDecoration(
                        isDense: true,
                        hintText: 'Search branch, area, or BM...',
                        prefixIcon: Icon(Icons.search, size: 17),
                        border: OutlineInputBorder(),
                        contentPadding:
                            EdgeInsets.symmetric(horizontal: 10, vertical: 9),
                      ),
                    ),
                  ),
                  FilterChip(
                    selected: _vacantBmOnly,
                    label: Text(_vacantBmOnly ? 'Vacant BM Only' : 'All'),
                    onSelected: (v) => setState(() => _vacantBmOnly = v),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 12),
          if (filtered.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 16),
              child: Center(
                child: Text(
                  _vacantBmOnly
                      ? 'Every branch currently has an active Branch Manager.'
                      : 'No operational branches match your search.',
                  style: TextStyle(fontSize: 12.5, color: tokens.textMuted),
                ),
              ),
            )
          else if (isMobile)
            Column(
              children: filtered.map((b) {
                return Container(
                  width: double.infinity,
                  margin: const EdgeInsets.only(bottom: 10),
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: tokens.surfaceSubtle,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: b.hasBranchManager
                          ? tokens.borderSubtle
                          : tokens.dangerBorder,
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Wrap(
                        spacing: 8,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text(
                            b.branchName,
                            style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w800,
                              color: tokens.textPrimary,
                            ),
                          ),
                          Text(
                            b.areaName,
                            style: TextStyle(
                              fontSize: 11.5,
                              color: tokens.textMuted,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      if (b.hasBranchManager)
                        IcareStatusBadge(
                          label: b.branchManagerName ?? 'Assigned',
                          variant: IcareBadgeVariant.success,
                        )
                      else
                        const IcareStatusBadge(
                          label: 'Vacant',
                          variant: IcareBadgeVariant.danger,
                        ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 12,
                        runSpacing: 4,
                        children: [
                          Text(
                            'Active COs: ${b.activeCoCount}',
                            style: TextStyle(
                              fontSize: 12,
                              color: tokens.textSecondary,
                            ),
                          ),
                          Text(
                            'Incomplete Dossiers: ${b.incompleteDossiersCount}',
                            style: TextStyle(
                              fontSize: 12,
                              color: tokens.textSecondary,
                            ),
                          ),
                          Text(
                            'Unverified Emails: ${b.unverifiedEmailCount}',
                            style: TextStyle(
                              fontSize: 12,
                              color: tokens.textSecondary,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        runSpacing: 6,
                        children: [
                          OutlinedButton.icon(
                            onPressed: () => _openDirectory(
                              branchFilter: b.branchName,
                              statusFilter: 'ALL',
                            ),
                            icon: const Icon(Icons.people_outline, size: 14),
                            label: const Text('View Staff'),
                          ),
                        ],
                      ),
                    ],
                  ),
                );
              }).toList(),
            )
          else
            IcareDataTable(
              minWidth: 820,
              columns: const [
                DataColumn(label: Text('Branch (Area)')),
                DataColumn(label: Text('Branch Manager')),
                DataColumn(label: Text('Active COs'), numeric: true),
                DataColumn(label: Text('Incomplete Dossiers'), numeric: true),
                DataColumn(label: Text('Unverified Emails'), numeric: true),
                DataColumn(label: Text('Action')),
              ],
              rows: filtered.map((b) {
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
                            b.areaName,
                            style: TextStyle(
                              fontSize: 11,
                              color: tokens.textMuted,
                            ),
                          ),
                        ],
                      ),
                    ),
                    DataCell(
                      b.hasBranchManager
                          ? IcareStatusBadge(
                              label: b.branchManagerName ?? 'Assigned',
                              variant: IcareBadgeVariant.success,
                            )
                          : const IcareStatusBadge(
                              label: 'Vacant',
                              variant: IcareBadgeVariant.danger,
                            ),
                    ),
                    DataCell(
                      Text(
                        '${b.activeCoCount}',
                        style: TextStyle(
                          fontWeight: FontWeight.w700,
                          color: tokens.textPrimary,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
                    DataCell(
                      Text(
                        '${b.incompleteDossiersCount}',
                        style: TextStyle(
                          fontWeight: FontWeight.w600,
                          color: b.incompleteDossiersCount > 0
                              ? tokens.warningText
                              : tokens.textSecondary,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
                    DataCell(
                      Text(
                        '${b.unverifiedEmailCount}',
                        style: TextStyle(
                          fontWeight: FontWeight.w600,
                          color: b.unverifiedEmailCount > 0
                              ? tokens.warningText
                              : tokens.textSecondary,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
                    DataCell(
                      OutlinedButton(
                        onPressed: () => _openDirectory(
                          branchFilter: b.branchName,
                          statusFilter: 'ALL',
                        ),
                        child: const Text('View Staff'),
                      ),
                    ),
                  ],
                );
              }).toList(),
            ),
        ],
      ),
    );
  }
}

class _BreakdownCard extends StatelessWidget {
  final String title;
  final List<HrCountBreakdownItem> items;
  final String emptyLabel;

  const _BreakdownCard({
    required this.title,
    required this.items,
    required this.emptyLabel,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = IcareSurfaceTokens.of(context);
    final maxCount = items.fold<int>(
      0,
      (prev, el) => el.count > prev ? el.count : prev,
    );

    return IcareCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w700,
              color: tokens.textPrimary,
            ),
          ),
          const SizedBox(height: 12),
          if (items.isEmpty)
            Text(
              emptyLabel,
              style: TextStyle(fontSize: 12.5, color: tokens.textMuted),
            )
          else
            Column(
              children: items.take(10).map((item) {
                final factor = maxCount > 0 ? (item.count / maxCount) : 0.0;
                return Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              item.label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                                color: tokens.textPrimary,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            '${item.count}',
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w700,
                              color: tokens.brandPrimary,
                              fontFeatures: const [FontFeature.tabularFigures()],
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(999),
                        child: LinearProgressIndicator(
                          value: factor,
                          minHeight: 6,
                          backgroundColor: tokens.surfaceSubtle,
                          valueColor: AlwaysStoppedAnimation<Color>(
                            tokens.brandPrimary,
                          ),
                        ),
                      ),
                    ],
                  ),
                );
              }).toList(),
            ),
        ],
      ),
    );
  }
}

class _RecentTransfersCard extends StatelessWidget {
  final List<HrTransferRecordModel> transfers;

  const _RecentTransfersCard({required this.transfers});

  @override
  Widget build(BuildContext context) {
    final tokens = IcareSurfaceTokens.of(context);
    return IcareCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Recent Branch & Role Postings',
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w700,
              color: tokens.textPrimary,
            ),
          ),
          const SizedBox(height: 10),
          if (transfers.isEmpty)
            Text(
              'No branch postings or role transfers logged yet.',
              style: TextStyle(fontSize: 12.5, color: tokens.textMuted),
            )
          else
            Column(
              children: transfers.take(6).map((t) {
                return Container(
                  width: double.infinity,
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
                      Text(
                        '${t.fullName} (@${t.username})',
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                          color: tokens.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '${t.fromBranchName} -> ${t.toBranchName}${t.toRole != null ? ' · ${t.toRole}' : ''}',
                        style: TextStyle(
                          fontSize: 12,
                          color: tokens.textSecondary,
                        ),
                      ),
                      Text(
                        'Effective ${t.effectiveDate} · By ${t.transferredByName}',
                        style: TextStyle(fontSize: 11, color: tokens.textMuted),
                      ),
                    ],
                  ),
                );
              }).toList(),
            ),
        ],
      ),
    );
  }
}

class _RecentLoginsCard extends StatelessWidget {
  final List<HrRecentLoginModel> logins;

  const _RecentLoginsCard({required this.logins});

  @override
  Widget build(BuildContext context) {
    final tokens = IcareSurfaceTokens.of(context);
    return IcareCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Recent Sign-In Events',
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w700,
              color: tokens.textPrimary,
            ),
          ),
          const SizedBox(height: 10),
          if (logins.isEmpty)
            Text(
              'No recent login activity recorded.',
              style: TextStyle(fontSize: 12.5, color: tokens.textMuted),
            )
          else
            Column(
              children: logins.take(6).map((l) {
                final deviceParts = [
                  l.deviceName,
                  l.browser,
                  l.operatingSystem,
                ].where((e) => e != null && e.trim().isNotEmpty).join(' · ');
                return Container(
                  width: double.infinity,
                  margin: const EdgeInsets.only(bottom: 8),
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: tokens.surfaceSubtle,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: tokens.borderSubtle),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '@${l.username}',
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w700,
                                color: tokens.textPrimary,
                              ),
                            ),
                            Text(
                              deviceParts.isNotEmpty
                                  ? '${l.loginTime} · $deviceParts'
                                  : l.loginTime,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 11,
                                color: tokens.textMuted,
                              ),
                            ),
                          ],
                        ),
                      ),
                      IcareStatusBadge.fromStatus(l.status),
                    ],
                  ),
                );
              }).toList(),
            ),
        ],
      ),
    );
  }
}
