import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/theme/icare_theme_tokens.dart';
import '../../../core/widgets/icare_card.dart';
import '../../../core/widgets/icare_metric_card.dart';
import '../../../core/widgets/icare_skeleton_loader.dart';
import '../../../core/widgets/icare_status_badge.dart';
import '../../bm/presentation/widgets/um_shared_widgets.dart';
import '../../shared/presentation/co_app_scaffold.dart';
import '../data/hr_api_service.dart';

class HrDashboardScreen extends ConsumerWidget {
  const HrDashboardScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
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
            final cardCols = isDesktop ? 3 : (isTablet ? 2 : 1);
            final cardWidth = (width - (cardCols - 1) * 12) / cardCols;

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
                          'Live workforce headcount, verified email readiness, dossiers, and transfer activity.',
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
                          onPressed: () => ref
                              .read(activeCoPageProvider.notifier)
                              .state = 'Workforce Logs',
                          icon: const Icon(Icons.receipt_long_outlined, size: 16),
                          label: const Text('Workforce Logs'),
                        ),
                        ElevatedButton.icon(
                          onPressed: () => ref
                              .read(activeCoPageProvider.notifier)
                              .state = 'User Management',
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
                      child: IcareMetricCard(
                        label: 'Total Staff Accounts',
                        value: '${data.totalStaff}',
                        delta:
                            '${data.activeStaff} active · ${data.inactiveStaff} inactive',
                        isFullEmerald: true,
                        icon: Icons.groups_outlined,
                      ),
                    ),
                    SizedBox(
                      width: cardWidth,
                      child: IcareMetricCard(
                        label: 'Verified Recovery Emails',
                        value: '${data.verifiedEmailCount}',
                        delta: '${data.unverifiedEmailCount} pending confirmation',
                        topBorderColor: tokens.successDot,
                        statusTextColor: tokens.successText,
                        icon: Icons.mark_email_read_outlined,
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
                      child: IcareMetricCard(
                        label: 'Incomplete HR Dossiers',
                        value: '${data.incompleteDossierCount}',
                        delta: 'Active staff missing employment profile',
                        topBorderColor: data.incompleteDossierCount > 0
                            ? tokens.warningDot
                            : tokens.successDot,
                        icon: Icons.folder_shared_outlined,
                      ),
                    ),
                    SizedBox(
                      width: cardWidth,
                      child: IcareMetricCard(
                        label: 'Failed Sign-Ins (24h)',
                        value: '${data.failedLogins24h}',
                        delta: 'Recent authentication rejections',
                        topBorderColor: data.failedLogins24h > 0
                            ? tokens.dangerDot
                            : tokens.successDot,
                        statusTextColor: data.failedLogins24h > 0
                            ? tokens.dangerText
                            : tokens.successText,
                        icon: Icons.gpp_maybe_outlined,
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
                const SizedBox(height: 18),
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
                        child: _BreakdownCard(
                          title: 'Active Headcount by Branch',
                          items: data.byBranch,
                          emptyLabel: 'No branch postings found.',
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
                  _BreakdownCard(
                    title: 'Active Headcount by Branch',
                    items: data.byBranch,
                    emptyLabel: 'No branch postings found.',
                  ),
                ],
                const SizedBox(height: 16),
                if (isDesktop)
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: _RecentTransfersCard(transfers: data.recentTransfers),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: _RecentLoginsCard(logins: data.recentLogins),
                      ),
                    ],
                  )
                else ...[
                  _RecentTransfersCard(transfers: data.recentTransfers),
                  const SizedBox(height: 12),
                  _RecentLoginsCard(logins: data.recentLogins),
                ],
              ],
            );
          },
        );
      },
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
                          valueColor:
                              AlwaysStoppedAnimation<Color>(tokens.brandPrimary),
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
