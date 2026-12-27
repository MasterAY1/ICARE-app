import 'dart:convert';
import 'package:animations/animations.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:motor/motor.dart';
import '../../../core/auth/auth_controller.dart';
import '../../../core/auth/auth_state.dart';
import '../../../core/auth/role_utils.dart';
import '../../../core/offline/connectivity_service.dart';
import '../../../core/offline/offline_sync_manager.dart';
import '../../../core/offline/offline_database_service.dart';
import '../../../core/theme/icare_motion.dart';
import '../../../core/theme/icare_spacing.dart';
import '../../../core/theme/icare_theme_tokens.dart';
import '../../../core/theme/theme_controller.dart';
import '../../../core/utils/currency_formatter.dart';
import '../../profile/presentation/settings_profile_screen.dart';
import 'widgets/user_avatar_circle.dart';
import '../../co/presentation/co_dashboard_screen.dart';
import '../../co/presentation/loan_origination_screen.dart';
import '../../co/presentation/daily_collections_screen.dart';
import '../../co/presentation/withdrawal_operations_screen.dart';
import '../../co/presentation/portfolio_overview_screen.dart';
import '../../co/presentation/client_dossier_screen.dart';
import '../../co/presentation/daily_cashbook_screen.dart';
import '../../bm/presentation/bm_dashboard_screen.dart';
import '../../bm/presentation/branch_stock_screen.dart';
import '../../bm/presentation/groups_members_screen.dart';
import '../../bm/presentation/master_cashbook_screen.dart';
import '../../bm/presentation/providers/branch_stock_providers.dart';
import '../../bm/presentation/providers/groups_directory_providers.dart';
import '../../bm/presentation/providers/user_management_providers.dart';
import '../../bm/presentation/user_management_screen.dart';
import '../../am/presentation/am_dashboard_screen.dart';
import '../../am/presentation/am_portfolio_screen.dart';
import '../../audit/presentation/audit_ledger_screen.dart';
import '../../audit/presentation/auditor_dashboard_screen.dart';
import '../../audit/presentation/providers/audit_providers.dart';
import '../../reports/data/bf_governance_api_service.dart';
import '../../reports/presentation/bf_cutover_workbench_screen.dart';
import '../../reports/presentation/reports_export_screen.dart';
import '../../onboarding/presentation/branch_onboarding_admin_screen.dart';
import '../../admin/data/datasources/admin_api_service.dart';
import '../../admin/data/datasources/system_admin_api_service.dart';
import '../../admin/presentation/admin_dashboard_screen.dart';
import '../../admin/presentation/admin_portfolio_screen.dart';
import '../../admin/presentation/system_control_screen.dart';
import '../../procurement/data/datasources/procurement_api_service.dart';
import '../../procurement/presentation/asset_procurement_screen.dart';
import '../../procurement/presentation/procurement_dashboard_screen.dart';
import '../../hr/data/hr_api_service.dart';
import '../../hr/presentation/hr_dashboard_screen.dart';
import '../../hr/presentation/hr_workforce_logs_screen.dart';
import '../../finance/data/datasources/finance_api_service.dart';
import '../../finance/presentation/finance_dashboard_screen.dart';
import '../../auth/presentation/login_screen.dart';
import '../data/overdue_monitor_api_service.dart';
import 'widgets/overdue_monitor_view.dart';

/// Active page state provider for Streamlit-style radio navigation
/// Global signal provider to trigger refresh across all sub-views and future builders
final globalRefreshSignalProvider = StateProvider<int>((ref) => 0);

final activeCoPageProvider = StateProvider<String>((ref) => 'Dashboard');

/// Selected group provider when navigating from Dashboard quick action into Collections
final selectedCollectionGroupProvider = StateProvider<String?>((ref) => null);

/// Main Application Shell for Credit Officer (1:1 replica of app.py L1925-2000 & media_1788063430479.png)
class CoAppScaffold extends ConsumerWidget {
  const CoAppScaffold({super.key});

  void _selectPage(WidgetRef ref, String nextPage) {
    final current = ref.read(activeCoPageProvider);
    if (nextPage == 'Reports & Export') {
      ref.read(reportsSidebarExpandedProvider.notifier).state = true;
    }
    if (current == nextPage) return;
    final haptics = ref.read(themeControllerProvider).hapticsEnabled;
    IcareFluidMotion.selectionHaptic(haptics);
    ref.read(activeCoPageProvider.notifier).state = nextPage;
    if (nextPage == 'Dashboard') {
      ref.invalidate(coDashboardProvider);
      ref.invalidate(bmDashboardDataProvider);
      ref.invalidate(amDashboardDataProvider);
      ref.read(globalRefreshSignalProvider.notifier).state++;
    }
  }

  Widget _buildTransitionedActiveView(
    BuildContext context,
    WidgetRef ref,
    String activePage,
    bool isBm,
    bool isAm,
    bool isAdmin, {
    bool isDirector = false,
    bool isAuditor = false,
    bool isHr = false,
    bool isAccountManager = false,
    bool isProcurement = false,
  }) {
    return PageTransitionSwitcher(
      duration: IcareFluidMotion.resolveDuration(context, IcareFluidMotion.tabDuration),
      transitionBuilder: (child, primaryAnimation, secondaryAnimation) {
        return FadeThroughTransition(
          animation: primaryAnimation,
          secondaryAnimation: secondaryAnimation,
          fillColor: Colors.transparent,
          child: child,
        );
      },
      child: KeyedSubtree(
        key: ValueKey<String>(activePage),
        child: _buildActiveView(
          context,
          ref,
          activePage,
          isBm,
          isAm,
          isAdmin,
          isDirector: isDirector,
          isAuditor: isAuditor,
          isHr: isHr,
          isAccountManager: isAccountManager,
          isProcurement: isProcurement,
        ),
      ),
    );
  }

  Future<void> _triggerPageRefresh(
    WidgetRef ref,
    String activePage,
    bool isBm,
    bool isAm, {
    bool isAdmin = false,
    bool isDirector = false,
    bool isAuditor = false,
    bool isHr = false,
    bool isAccountManager = false,
    bool isProcurement = false,
  }) async {
    try {
      await ref.read(isOnlineProvider.notifier).refresh();
    } catch (_) {}

    switch (activePage) {
      case 'Dashboard':
        if (isProcurement) {
          ref.read(procurementRefreshSignalProvider.notifier).state++;
        } else if (isHr) {
          ref.invalidate(hrDashboardProvider);
          invalidateAllUserManagementProviders(ref);
          ref.read(globalRefreshSignalProvider.notifier).state++;
        } else if (isAccountManager) {
          ref.invalidate(financeDashboardProvider);
          ref.read(globalRefreshSignalProvider.notifier).state++;
        } else if (isAuditor) {
          ref.invalidate(auditCommandSummaryProvider);
          ref.read(globalRefreshSignalProvider.notifier).state++;
        } else if (isAdmin || isDirector) {
          ref.invalidate(adminOperationsProvider);
          ref.invalidate(institutionPerformanceProvider);
          ref.invalidate(adminRiskHealthProvider);
          ref.invalidate(overdueMonitorProvider);
          ref.read(globalRefreshSignalProvider.notifier).state++;
        } else if (isAm) {
          ref.invalidate(amMonthlyWorkflowSubmissionsProvider);
          ref.invalidate(amDashboardDataProvider);
          try {
            await ref.read(amDashboardDataProvider.future);
          } catch (_) {}
        } else if (isBm) {
          ref.invalidate(masterDailyCashbookProvider);
          ref.invalidate(coAggregationProvider);
          ref.invalidate(monthlyLedgerProvider);
          ref.invalidate(bmDashboardDataProvider);
          try {
            await ref.read(bmDashboardDataProvider.future);
          } catch (_) {}
        } else {
          ref.invalidate(coDashboardProvider);
          try {
            await ref.read(coDashboardProvider.future);
          } catch (_) {}
        }
        break;
      case 'Asset & Procurement':
        ref.read(procurementRefreshSignalProvider.notifier).state++;
        break;
      case 'System Control':
        ref.read(systemControlRefreshSignalProvider.notifier).state++;
        ref.read(globalRefreshSignalProvider.notifier).state++;
        break;
      default:
        ref.read(globalRefreshSignalProvider.notifier).state++;
    }

    switch (activePage) {
      case 'Dashboard':
      case 'Asset & Procurement':
        break;
      case 'Loan Origination':
        ref.invalidate(originationGroupsProvider);
        ref.invalidate(pendingDisbursementsProvider);
        break;
      case 'Collections':
        ref.invalidate(collectionSheetFutureProvider);
        ref.invalidate(collectionsHistoryProvider);
        ref.invalidate(reversalOptionsProvider);
        ref.invalidate(reversalRequestsProvider);
        break;
      case 'Withdrawal Operations':
        ref.invalidate(dailyWithdrawalsProvider);
        ref.invalidate(pendingApprovalsProvider);
        ref.invalidate(miscBalanceProvider);
        ref.invalidate(individualOptionsProvider);
        ref.invalidate(groupOptionsProvider);
        ref.invalidate(lapsOptionsProvider);
        break;
      case 'Portfolio':
        ref.invalidate(portfolioDataProvider);
        break;
      case 'Client Dossier':
        final selectedCode = ref.read(selectedClientCodeProvider);
        if (selectedCode != null && selectedCode.isNotEmpty) {
          ref.invalidate(clientDossierDataProvider(selectedCode));
        }
        ref.invalidate(portfolioDataProvider);
        break;
      case 'Overdues & Recoveries':
        ref.invalidate(overdueMonitorProvider);
        break;
      case 'B/F Cutover Workbench':
        ref.invalidate(bfGovernanceOverviewProvider);
        ref.invalidate(bfBranchWorkspaceProvider);
        break;
      case 'Groups & Members':
        invalidateGroupsDirectoryProviders(ref);
        break;
      case 'Stock Inventory':
        invalidateBranchStockProviders(ref);
        break;
      case 'CO Cashbook':
        ref.invalidate(coCashbookDataProvider);
        ref.invalidate(clientFeesProvider);
        break;
      case 'Master Cashbook':
        ref.invalidate(masterDailyCashbookProvider);
        ref.invalidate(coAggregationProvider);
        ref.invalidate(monthlyLedgerProvider);
        break;
      case 'User Management':
        invalidateAllUserManagementProviders(ref);
        break;
      case 'Workforce Logs':
        invalidateAllUserManagementProviders(ref);
        break;
      case 'Audit Ledger':
      case 'Audit Center':
        invalidateAllAuditProviders(ref);
        break;
      default:
        break;
    }
  }

  Future<void> _handleSignOut(BuildContext context, WidgetRef ref) async {
    final offlineDb = ref.read(offlineDatabaseServiceProvider);
    final pendingCount = await offlineDb.getPendingOutboxCount();
    final quarantinedCount = await offlineDb.getQuarantinedOutboxCount();
    await ref.read(pendingOutboxCountProvider.notifier).refresh();
    await ref.read(quarantinedOutboxCountProvider.notifier).refresh();
    final totalUnsynced = pendingCount + quarantinedCount;

    if (totalUnsynced > 0 && context.mounted) {
      final isOnline = ref.read(isOnlineProvider);
      final choice = await showIcareDialog<String>(
        context: context,
        barrierDismissible: true,
        builder: (dialogCtx) => AlertDialog(
          title: const Text(
            'Unsynchronized Offline Records',
            style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: Color(0xFF0F172A)),
          ),
          content: Text(
            quarantinedCount > 0
                ? 'You have $pendingCount pending and $quarantinedCount attention-needed offline transaction(s) stored on this device. Signing out will preserve them safely for your account until resolved.'
                : 'You have $pendingCount unsynchronized offline transaction(s) queued on this device. Signing out will keep them safely saved for your account, and they will not be posted to the central ledger until you sign back in and sync.',
            style: const TextStyle(fontSize: 13, color: Color(0xFF334155), height: 1.4),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogCtx).pop('cancel'),
              child: const Text('Cancel', style: TextStyle(color: Color(0xFF64748B), fontWeight: FontWeight.w600)),
            ),
            if (isOnline)
              OutlinedButton(
                onPressed: () => Navigator.of(dialogCtx).pop('sync'),
                child: const Text('Sync Now', style: TextStyle(color: Color(0xFF064E3B), fontWeight: FontWeight.w700)),
              ),
            ElevatedButton(
              onPressed: () => Navigator.of(dialogCtx).pop('sign_out'),
              style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFFDC2626), foregroundColor: Colors.white),
              child: const Text('Sign Out Anyway', style: TextStyle(fontWeight: FontWeight.w700)),
            ),
          ],
        ),
      );

      if (choice == 'sync') {
        final res = await ref.read(offlineSyncManagerProvider).syncOutbox();
        if (res.syncedCount > 0 || res.failedCount > 0) {
          ref.invalidate(collectionSheetFutureProvider);
          ref.invalidate(singleClientOptionsProvider);
          ref.invalidate(collectionsHistoryProvider);
          ref.invalidate(coDashboardProvider);
        }
        if (context.mounted) {
          ScaffoldMessenger.of(context).hideCurrentSnackBar();
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(res.message, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
              backgroundColor: res.success ? const Color(0xFF065F46) : const Color(0xFFD97706),
              behavior: SnackBarBehavior.floating,
            ),
          );
        }
        return;
      }

      if (choice != 'sign_out') {
        return;
      }
    }

    ref.read(activeCoPageProvider.notifier).state = 'Dashboard';
    ref.read(activeReportSectionProvider.notifier).state = ReportSection.overview;
    ref.read(reportsSidebarExpandedProvider.notifier).state = false;
    ref.read(activeProcurementTabProvider.notifier).state = 0;
    ref.read(activeProcurementStockOpModeProvider.notifier).state = 0;
    ref.read(activeProcurementCostFilterProvider.notifier).state = 'ALL';
    await ref.read(authControllerProvider.notifier).logout();
    if (!context.mounted) return;
    Navigator.of(context).pushAndRemoveUntil(
      MaterialPageRoute(builder: (_) => const LoginScreen()),
      (route) => false,
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.listen<AuthState>(authControllerProvider, (previous, next) {
      if (next is! AuthStateAuthenticated) {
        Navigator.of(context).pushAndRemoveUntil(
          MaterialPageRoute(builder: (_) => const LoginScreen()),
          (route) => false,
        );
      }
    });

    final authState = ref.watch(authControllerProvider);
    final tokens = IcareSurfaceTokens.of(context);

    // If user is simply logged out or session initial, immediately forward to login
    if (authState is! AuthStateAuthenticated) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (context.mounted) {
          Navigator.of(context).pushAndRemoveUntil(
            MaterialPageRoute(builder: (_) => const LoginScreen()),
            (route) => false,
          );
        }
      });
      return Scaffold(
        backgroundColor: tokens.canvas,
        body: const Center(
          child: CircularProgressIndicator(),
        ),
      );
    }

    final user = authState.user;
    final activePage = ref.watch(activeCoPageProvider);

    // Fail closed: No silent fallbacks to 'Ikeja' or fake user identity
    // If the authenticated user has no branch scope assigned
    if (user.branch.trim().isEmpty) {
      return Scaffold(
        backgroundColor: tokens.canvas,
        body: Center(
          child: Container(
            constraints: const BoxConstraints(maxWidth: 500),
            padding: const EdgeInsets.all(24),
            decoration: BoxDecoration(
              color: tokens.surface,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: tokens.dangerBorder),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.lock_outline, color: tokens.dangerDot, size: 48),
                const SizedBox(height: 16),
                Text(
                  'ACCESS RESTRICTED: MISSING AUTHENTICATED SCOPE',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: tokens.dangerText),
                ),
                const SizedBox(height: 8),
                Text(
                  'No valid branch scope was detected for ${user.username}. Access is restricted per system security protocols.',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 13, color: tokens.textMuted),
                ),
                const SizedBox(height: 20),
                ElevatedButton(
                  onPressed: () => _handleSignOut(context, ref),
                  style: ElevatedButton.styleFrom(backgroundColor: tokens.dangerDot),
                  child: const Text('Return to Login', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
                ),
              ],
            ),
          ),
        ),
      );
    }

    final displayName = user.fullName.isNotEmpty ? user.fullName : user.username;
    final branchName = user.branch;
    final role = user.role.trim();
    final isBm = IcareRoleUtils.isBm(role);
    final isDirector = IcareRoleUtils.isDirector(role);
    final isAuditor = IcareRoleUtils.isAuditor(role);
    final isHr = IcareRoleUtils.isHr(role);
    final isAccountManager = IcareRoleUtils.isAccountManager(role);
    final isProcurement = IcareRoleUtils.isProcurement(role);
    final isAdmin = IcareRoleUtils.isAdmin(role);
    final isAm = IcareRoleUtils.isAm(role);
    final isHeadOfficeOrArea = IcareRoleUtils.isHeadOfficeRole(role) || IcareRoleUtils.isAreaRole(role);
    final hoUnitName = user.headOfficeUnitName;

    ref.listen<AsyncValue<SyncResult>>(offlineSyncEventsProvider, (_, next) {
      final res = next.valueOrNull;
      if (res != null && res.syncedCount > 0) {
        ref.invalidate(collectionSheetFutureProvider);
        ref.invalidate(singleClientOptionsProvider);
        ref.invalidate(collectionsHistoryProvider);
        ref.invalidate(coDashboardProvider);
        ref.invalidate(coCashbookDataProvider);
        ref.invalidate(portfolioDataProvider);
        ref.read(globalRefreshSignalProvider.notifier).state++;
      }
    });

    ref.listen<bool>(isOnlineProvider, (previous, next) async {
      if (previous == false && next == true) {
        _triggerPageRefresh(
          ref,
          activePage,
          isBm,
          isAm,
          isAdmin: isAdmin,
          isDirector: isDirector,
          isAuditor: isAuditor,
          isHr: isHr,
          isAccountManager: isAccountManager,
          isProcurement: isProcurement,
        );
        final pendingCount = ref.read(pendingOutboxCountProvider);
        if (pendingCount > 0) {
          final syncMgr = ref.read(offlineSyncManagerProvider);
          final res = await syncMgr.syncOutbox();
          if (res.syncedCount > 0 || res.failedCount > 0) {
            ref.invalidate(collectionSheetFutureProvider);
            ref.invalidate(singleClientOptionsProvider);
            ref.invalidate(collectionsHistoryProvider);
            ref.invalidate(coDashboardProvider);
            ref.invalidate(individualOptionsProvider);
            ref.invalidate(groupOptionsProvider);
            ref.invalidate(lapsOptionsProvider);
            ref.invalidate(miscBalanceProvider);
            ref.invalidate(dailyWithdrawalsProvider);
            ref.invalidate(pendingApprovalsProvider);
            _triggerPageRefresh(
              ref,
              activePage,
              isBm,
              isAm,
              isAdmin: isAdmin,
              isDirector: isDirector,
              isAuditor: isAuditor,
              isHr: isHr,
              isAccountManager: isAccountManager,
              isProcurement: isProcurement,
            );
          }
          if (context.mounted) {
            ScaffoldMessenger.of(context).hideCurrentSnackBar();
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Row(
                  children: [
                    Icon(res.success ? Icons.cloud_done : Icons.warning_amber_rounded, color: Colors.white, size: 16),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        res.success
                            ? 'Connection restored: Automatically synchronized ${res.syncedCount} queued transaction(s) to ledger.'
                            : 'Connection restored: ${res.message}',
                        style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                      ),
                    ),
                  ],
                ),
                backgroundColor: res.success ? const Color(0xFF065F46) : const Color(0xFFB45309),
                behavior: SnackBarBehavior.floating,
                duration: Duration(seconds: res.success ? 4 : 8),
                action: res.success
                    ? null
                    : SnackBarAction(
                        label: 'Review',
                        textColor: Colors.white,
                        onPressed: () => _showSyncDialog(context, ref),
                      ),
              ),
            );
          }
        } else if (context.mounted) {
          ScaffoldMessenger.of(context).hideCurrentSnackBar();
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Row(
                children: [
                  Icon(Icons.wifi, color: Colors.white, size: 16),
                  SizedBox(width: 8),
                  Text('Connection restored. Live sync active.', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
                ],
              ),
              backgroundColor: Color(0xFF065F46),
              duration: Duration(seconds: 3),
              behavior: SnackBarBehavior.floating,
            ),
          );
        }
      }
    });

    final roleBadge = IcareRoleUtils.displayLabel(role);

    final badgeColor = isBm
        ? const Color(0xFF2563EB)
        : (isAccountManager
            ? const Color(0xFF0284C7)
            : (isDirector
                ? const Color(0xFF6D28D9)
                : (isAuditor
                    ? const Color(0xFF334155)
                    : (isHr
                        ? const Color(0xFFBE123C)
                        : (isProcurement
                            ? const Color(0xFF0D9488)
                            : (isAdmin
                                ? const Color(0xFF7C3AED)
                                : (isAm
                                    ? const Color(0xFF0F766E)
                                    : const Color(0xFF8CC63F))))))));

    List<String> navItems;
    if (isBm) {
      navItems = ['Dashboard', 'Withdrawal Operations', 'Portfolio', 'Client Dossier', 'Overdues & Recoveries', 'Groups & Members', 'Stock Inventory', 'Master Cashbook', 'User Management', 'Audit Ledger', 'Reports & Export'];
    } else if (isDirector) {
      navItems = [
        'Dashboard',
        'Asset & Procurement',
        'Stock Inventory',
        'Overdues & Recoveries',
        'Audit Ledger',
        'Reports & Export',
      ];
    } else if (isAuditor) {
      navItems = [
        'Dashboard',
        'Asset & Procurement',
        'Stock Inventory',
        'Overdues & Recoveries',
        'Groups & Members',
        'Master Cashbook',
        'Audit Ledger',
        'Reports & Export',
      ];
    } else if (isHr) {
      navItems = [
        'Dashboard',
        'User Management',
        'Workforce Logs',
      ];
    } else if (isAccountManager) {
      navItems = [
        'Dashboard',
        'Master Cashbook',
        'Audit Ledger',
        'Stock Inventory',
        'Overdues & Recoveries',
        'Reports & Export',
      ];
    } else if (isProcurement) {
      navItems = [
        'Dashboard',
        'Asset & Procurement',
        'Stock Inventory',
      ];
    } else if (isAdmin) {
      navItems = [
        'Dashboard',
        'System Control',
        'Asset & Procurement',
        'Stock Inventory',
        'Overdues & Recoveries',
        'Groups & Members',
        'Master Cashbook',
        'Branch Onboarding',
        'B/F Cutover Workbench',
        'User Management',
        'Audit Ledger',
        'Reports & Export',
      ];
    } else if (isAm) {
      navItems = [
        'Dashboard',
        'Stock Inventory',
        'Portfolio',
        'Overdues & Recoveries',
        'Groups & Members',
        'Master Cashbook',
        'Branch Onboarding',
        'B/F Cutover Workbench',
        'User Management',
        'Audit Ledger',
        'Reports & Export',
      ];
    } else {
      navItems = ['Dashboard', 'Loan Origination', 'Collections', 'Withdrawal Operations', 'Portfolio', 'Client Dossier', 'Overdues & Recoveries', 'CO Cashbook'];
    }

    const knownModulePages = <String>{
      'Dashboard',
      'System Control',
      'Asset & Procurement',
      'Stock Inventory',
      'Loan Origination',
      'Collections',
      'Withdrawal Operations',
      'Portfolio',
      'Client Dossier',
      'Overdues & Recoveries',
      'Groups & Members',
      'CO Cashbook',
      'Master Cashbook',
      'Branch Onboarding',
      'B/F Cutover Workbench',
      'User Management',
      'Workforce Logs',
      'Audit Ledger',
      'Audit Center',
      'Reports & Export',
      'Reports',
    };
    final resolvedPage = (activePage == 'Settings & Profile' ||
            navItems.contains(activePage) ||
            !knownModulePages.contains(activePage))
        ? activePage
        : navItems.first;


    final screenWidth = MediaQuery.of(context).size.width;
    final isDesktop = screenWidth >= IcareSpacing.breakpointTablet;
    final isMobile = screenWidth < IcareSpacing.breakpointMobile;
    final compact = ref.watch(themeControllerProvider).compactDensity;
    final contentPadding = isMobile
        ? EdgeInsets.symmetric(horizontal: compact ? 10 : 12, vertical: compact ? 8 : 10)
        : (screenWidth < IcareSpacing.breakpointTablet
            ? EdgeInsets.all(compact ? 14 : 20)
            : EdgeInsets.all(compact ? 20 : 28));
    final mobileBranchSubLabel = _formatBranchLocation(
      branchName,
      isAdmin: isAdmin || isDirector,
      isHeadOfficeOrArea: isHeadOfficeOrArea,
      headOfficeUnitName: hoUnitName,
    );

    Future<void> runManualRefresh() async {
      IcareFluidMotion.lightImpactHaptic(
        ref.read(themeControllerProvider).hapticsEnabled,
      );
      await _triggerPageRefresh(
        ref,
        resolvedPage,
        isBm,
        isAm,
        isAdmin: isAdmin,
        isDirector: isDirector,
        isAuditor: isAuditor,
        isHr: isHr,
        isAccountManager: isAccountManager,
        isProcurement: isProcurement,
      );
      if (context.mounted) {
        ScaffoldMessenger.of(context).hideCurrentSnackBar();
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Row(
              children: [
                Icon(Icons.check_circle_outline, color: Colors.white, size: 16),
                SizedBox(width: 8),
                Text('Page data refreshed.', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
              ],
            ),
            backgroundColor: Color(0xFF065F46),
            duration: Duration(seconds: 2),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    }

    return _ScrollAwareMobileShell(
      enabled: isMobile,
      builder: (shellCtx, isMobileScrolled) => Scaffold(
      backgroundColor: tokens.canvas,
      appBar: isDesktop
          ? null
          : AppBar(
              backgroundColor: isMobile
                  ? tokens.canvas
                  : (tokens.isDark ? tokens.brandPrimaryDark : tokens.brandPrimary),
              surfaceTintColor: Colors.transparent,
              elevation: 0,
              scrolledUnderElevation: 0,
              systemOverlayStyle: isMobile
                  ? (tokens.isDark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark)
                  : SystemUiOverlayStyle.light,
              bottom: isMobile
                  ? PreferredSize(
                      preferredSize: const Size.fromHeight(1),
                      child: AnimatedContainer(
                        duration: IcareMotion.resolve(context, IcareMotion.fast),
                        height: 0.8,
                        color: isMobileScrolled
                            ? tokens.borderSubtle.withValues(alpha: tokens.isDark ? 0.85 : 0.9)
                            : Colors.transparent,
                      ),
                    )
                  : null,
              leadingWidth: 44,
              leading: Builder(
                builder: (ctx) => IconButton(
                  icon: Icon(
                    isMobile ? Icons.menu_rounded : Icons.menu,
                    color: isMobile ? tokens.textPrimary : Colors.white,
                  ),
                  onPressed: () => Scaffold.of(ctx).openDrawer(),
                  tooltip: 'Open Menu',
                ),
              ),
              titleSpacing: 0,
              title: isMobile
                  ? Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          _mobilePageTitle(resolvedPage),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: tokens.textPrimary,
                            fontSize: 17,
                            fontWeight: FontWeight.w800,
                            letterSpacing: -0.3,
                            height: 1.15,
                          ),
                        ),
                        Text(
                          mobileBranchSubLabel,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: tokens.textMuted,
                            fontSize: 11,
                            fontWeight: FontWeight.w500,
                            height: 1.15,
                          ),
                        ),
                      ],
                    )
                  : Row(
                      children: [
                        ClipOval(
                          child: Image.asset(
                            'assets/icare_logo.png',
                            width: 24,
                            height: 24,
                            fit: BoxFit.contain,
                            errorBuilder: (context, error, stackTrace) => const SizedBox.shrink(),
                          ),
                        ),
                        const SizedBox(width: 6),
                        const Text(
                          'ICARE',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 15.5,
                            fontWeight: FontWeight.w800,
                            letterSpacing: 0.4,
                          ),
                        ),
                        const SizedBox(width: 6),
                        Flexible(
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                            decoration: BoxDecoration(
                              color: badgeColor,
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(
                              roleBadge,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 9.5,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
              actions: [
                // 1. Online / Offline Indicator (Compact Dot on Mobile, Pill on Tablet)
                Padding(
                  padding: EdgeInsets.symmetric(
                    vertical: isMobile ? 0 : 13,
                    horizontal: isMobile ? 4 : 2,
                  ),
                  child: Center(
                    child: _buildOnlineStatusPill(
                      context: context,
                      ref: ref,
                      activePage: resolvedPage,
                      isBm: isBm,
                      isAm: isAm,
                      isAdmin: isAdmin,
                      isDirector: isDirector,
                      isAuditor: isAuditor,
                      isHr: isHr,
                      isAccountManager: isAccountManager,
                      isProcurement: isProcurement,
                      compactMobile: isMobile,
                    ),
                  ),
                ),

                // 2. Explicit Refresh Action Button (Tablet; mobile uses pull-to-refresh + Drawer)
                if (!isMobile)
                  IconButton(
                    icon: const Icon(Icons.refresh, size: 19, color: Colors.white),
                    tooltip: 'Refresh Page',
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                    style: IconButton.styleFrom(
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      minimumSize: const Size(32, 32),
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                    ),
                    onPressed: runManualRefresh,
                  ),

                // 3. Outbox Pending Badge & Sync Action (hidden when 0)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 11, horizontal: 2),
                  child: _buildOutboxSyncBadge(context, ref),
                ),

                // 4. User Avatar Pill / Direct Profile & Settings Trigger
                Padding(
                  padding: const EdgeInsets.only(left: 4, right: 10),
                  child: Tooltip(
                    message: 'Profile & Settings',
                    child: UserAvatarCircle(
                      fullName: displayName,
                      avatarUrl: user.avatarUrl,
                      size: 32,
                      backgroundColor: isMobile ? tokens.brandPrimary : tokens.brandPrimaryLight,
                      borderColor: isMobile ? tokens.borderSubtle : tokens.brandAccent.withValues(alpha: 0.75),
                      borderWidth: isMobile ? 1.2 : 1.4,
                      onTap: () {
                        ref.read(activeCoPageProvider.notifier).state = 'Settings & Profile';
                      },
                    ),
                  ),
                ),
              ],
            ),
      drawer: isDesktop
          ? null
          : Drawer(
              backgroundColor: tokens.surface,
              child: _buildDrawerContent(
                context,
                ref,
                displayName,
                user.avatarUrl,
                roleBadge,
                branchName,
                badgeColor,
                navItems,
                resolvedPage,
                isBm: isBm,
                isAm: isAm,
                isHoOversight: isAdmin || isDirector || isAuditor || isAccountManager,
                isHeadOfficeOrArea: isHeadOfficeOrArea,
                headOfficeUnitName: hoUnitName,
                onRefresh: runManualRefresh,
              ),
            ),
      bottomNavigationBar: isDesktop
          ? null
          : _buildBottomNavBar(
              context,
              ref,
              navItems,
              resolvedPage,
              isBm,
              isAm,
              isAdmin,
              isDirector: isDirector,
              isAuditor: isAuditor,
              isHr: isHr,
              isAccountManager: isAccountManager,
              isProcurement: isProcurement,
            ),
      body: Column(
        children: [
          // 1. Top Accent Running Bar (Desktop & Tablet only; hidden on mobile)
          if (!isMobile)
            Container(
              height: 3.0,
              width: double.infinity,
              color: tokens.brandPrimary,
            ),

          // 2. Main Body (Sidebar + Content Area)
          Expanded(
            child: isDesktop
                ? Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // ================= SIDEBAR =================
                      Container(
                        width: 270,
                        height: double.infinity,
                        decoration: BoxDecoration(
                          color: tokens.surface,
                          border: Border(right: BorderSide(color: tokens.borderSubtle)),
                        ),
                        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 22),
                        child: _buildSidebarContent(
                          context,
                          ref,
                          displayName,
                          user.avatarUrl,
                          roleBadge,
                          branchName,
                          badgeColor,
                          navItems,
                          resolvedPage,
                          isBm: isBm,
                          isAm: isAm,
                          isAdmin: isAdmin,
                          isDirector: isDirector,
                          isAuditor: isAuditor,
                          isHr: isHr,
                          isAccountManager: isAccountManager,
                          isProcurement: isProcurement,
                          isHeadOfficeOrArea: isHeadOfficeOrArea,
                          headOfficeUnitName: hoUnitName,
                        ),
                      ),

                      // ================= CONTENT AREA =================
                      Expanded(
                        child: RefreshIndicator(
                          color: tokens.brandPrimary,
                          backgroundColor: tokens.surfaceElevated,
                          displacement: 30,
                          onRefresh: () async {
                            IcareFluidMotion.lightImpactHaptic(
                              ref.read(themeControllerProvider).hapticsEnabled,
                            );
                            await _triggerPageRefresh(
                              ref,
                              resolvedPage,
                              isBm,
                              isAm,
                              isAdmin: isAdmin,
                              isDirector: isDirector,
                              isAuditor: isAuditor,
                              isHr: isHr,
                              isAccountManager: isAccountManager,
                              isProcurement: isProcurement,
                            );
                          },
                          child: SingleChildScrollView(
                            physics: const AlwaysScrollableScrollPhysics(),
                            padding: contentPadding,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                if (resolvedPage != 'Settings & Profile') ...[
                                  _buildWelcomeBanner(
                                    context,
                                    displayName,
                                    branchName,
                                    roleBadge,
                                    isHeadOfficeOrArea: isHeadOfficeOrArea,
                                    headOfficeUnitName: hoUnitName,
                                  ),
                                  const SizedBox(height: 24),
                                ],

                                // Active View Dispatcher
                                ReportsShellScope(
                                  hasSidebarNavigation: true,
                                  child: _buildTransitionedActiveView(
                                    context,
                                    ref,
                                    resolvedPage,
                                    isBm,
                                    isAm,
                                    isAdmin,
                                    isDirector: isDirector,
                                    isAuditor: isAuditor,
                                    isHr: isHr,
                                    isAccountManager: isAccountManager,
                                    isProcurement: isProcurement,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ],
                  )
                : RefreshIndicator(
                    color: tokens.brandPrimary,
                    backgroundColor: tokens.surfaceElevated,
                    displacement: 30,
                    onRefresh: () async {
                      IcareFluidMotion.lightImpactHaptic(
                        ref.read(themeControllerProvider).hapticsEnabled,
                      );
                      await _triggerPageRefresh(
                        ref,
                        resolvedPage,
                        isBm,
                        isAm,
                        isAdmin: isAdmin,
                        isDirector: isDirector,
                        isAuditor: isAuditor,
                        isHr: isHr,
                        isAccountManager: isAccountManager,
                        isProcurement: isProcurement,
                      );
                    },
                    child: SingleChildScrollView(
                      physics: const AlwaysScrollableScrollPhysics(),
                      padding: contentPadding,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          // Welcome Banner (Desktop & Tablet only; hidden on mobile so content starts immediately)
                          if (resolvedPage != 'Settings & Profile' && !isMobile) ...[
                            _buildWelcomeBanner(
                              context,
                              displayName,
                              branchName,
                              roleBadge,
                              isMobile: isMobile,
                              isHeadOfficeOrArea: isHeadOfficeOrArea,
                              headOfficeUnitName: hoUnitName,
                            ),
                            SizedBox(height: isMobile ? 12 : 20),
                          ],

                          // Active View Dispatcher
                          ReportsShellScope(
                            hasSidebarNavigation: false,
                            child: _buildTransitionedActiveView(
                              context,
                              ref,
                              resolvedPage,
                              isBm,
                              isAm,
                              isAdmin,
                              isDirector: isDirector,
                              isAuditor: isAuditor,
                              isHr: isHr,
                              isAccountManager: isAccountManager,
                              isProcurement: isProcurement,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
          ),
        ],
      ),
    ),
    );
  }

  /// Modern Mobile Bottom Navigation Bar
  Widget _buildBottomNavBar(
    BuildContext context,
    WidgetRef ref,
    List<String> navItems,
    String activePage,
    bool isBm,
    bool isAm,
    bool isAdmin, {
    bool isDirector = false,
    bool isAuditor = false,
    bool isHr = false,
    bool isAccountManager = false,
    bool isProcurement = false,
  }) {
    final List<({String key, String shortLabel, IconData icon, IconData activeIcon})> destinations;
    if (isProcurement) {
      destinations = [
        (key: 'Dashboard', shortLabel: 'Overview', icon: Icons.analytics_outlined, activeIcon: Icons.analytics),
        (key: 'Asset & Procurement', shortLabel: 'Asset Hub', icon: Icons.inventory_2_outlined, activeIcon: Icons.inventory_2),
      ];
    } else if (isHr) {
      destinations = [
        (key: 'Dashboard', shortLabel: 'Dashboard', icon: Icons.dashboard_outlined, activeIcon: Icons.dashboard),
        (key: 'User Management', shortLabel: 'Staff', icon: Icons.people_alt_outlined, activeIcon: Icons.people_alt),
        (key: 'Workforce Logs', shortLabel: 'Logs', icon: Icons.receipt_long_outlined, activeIcon: Icons.receipt_long),
      ];
    } else if (isAdmin || isDirector || isAuditor) {
      destinations = [
        (key: 'Dashboard', shortLabel: 'Dashboard', icon: Icons.dashboard_outlined, activeIcon: Icons.dashboard),
        (key: 'System Control', shortLabel: 'System', icon: Icons.admin_panel_settings_outlined, activeIcon: Icons.admin_panel_settings),
        (key: 'Portfolio', shortLabel: 'Branches', icon: Icons.domain_outlined, activeIcon: Icons.domain),
        (key: 'Audit Ledger', shortLabel: 'Audit', icon: Icons.security_outlined, activeIcon: Icons.security),
        (key: 'Reports & Export', shortLabel: 'Reports', icon: Icons.analytics_outlined, activeIcon: Icons.analytics),
      ];
    } else if (isAccountManager) {
      destinations = [
        (key: 'Dashboard', shortLabel: 'Dashboard', icon: Icons.dashboard_outlined, activeIcon: Icons.dashboard),
        (key: 'Master Cashbook', shortLabel: 'Cashbook', icon: Icons.account_balance_outlined, activeIcon: Icons.account_balance),
        (key: 'Audit Ledger', shortLabel: 'Audit', icon: Icons.security_outlined, activeIcon: Icons.security),
        (key: 'Reports & Export', shortLabel: 'Reports', icon: Icons.analytics_outlined, activeIcon: Icons.analytics),
      ];
    } else if (isBm) {
      destinations = [
        (key: 'Dashboard', shortLabel: 'Dashboard', icon: Icons.dashboard_outlined, activeIcon: Icons.dashboard),
        (key: 'Master Cashbook', shortLabel: 'Cashbook', icon: Icons.account_balance_outlined, activeIcon: Icons.account_balance),
        (key: 'Stock Inventory', shortLabel: 'Stock', icon: Icons.inventory_2_outlined, activeIcon: Icons.inventory_2),
        (key: 'Portfolio', shortLabel: 'Portfolio', icon: Icons.folder_shared_outlined, activeIcon: Icons.folder_shared),
        (key: 'Reports & Export', shortLabel: 'Reports', icon: Icons.analytics_outlined, activeIcon: Icons.analytics),
      ];
    } else if (isAm) {
      destinations = [
        (key: 'Dashboard', shortLabel: 'Dashboard', icon: Icons.dashboard_outlined, activeIcon: Icons.dashboard),
        (key: 'Portfolio', shortLabel: 'Portfolio', icon: Icons.pie_chart_outline, activeIcon: Icons.pie_chart),
        (key: 'Master Cashbook', shortLabel: 'Cashbook', icon: Icons.account_balance_outlined, activeIcon: Icons.account_balance),
        (key: 'User Management', shortLabel: 'Staff', icon: Icons.people_alt_outlined, activeIcon: Icons.people_alt),
        (key: 'Reports & Export', shortLabel: 'Reports', icon: Icons.bar_chart_outlined, activeIcon: Icons.bar_chart),
      ];
    } else {
      destinations = [
        (key: 'Dashboard', shortLabel: 'Dashboard', icon: Icons.dashboard_outlined, activeIcon: Icons.dashboard),
        (key: 'Collections', shortLabel: 'Collections', icon: Icons.payments_outlined, activeIcon: Icons.payments),
        (key: 'CO Cashbook', shortLabel: 'Cashbook', icon: Icons.account_balance_wallet_outlined, activeIcon: Icons.account_balance_wallet),
        (key: 'Loan Origination', shortLabel: 'Origination', icon: Icons.person_add_alt_1_outlined, activeIcon: Icons.person_add_alt_1),
        (key: 'Portfolio', shortLabel: 'Portfolio', icon: Icons.folder_shared_outlined, activeIcon: Icons.folder_shared),
      ];
    }

    final tokens = IcareSurfaceTokens.of(context);
    final availableDests = destinations.where((d) => navItems.contains(d.key)).toList();
    if (availableDests.isEmpty) return const SizedBox.shrink();

    final activeThemeColor = tokens.brandPrimary;
    final screenWidth = MediaQuery.sizeOf(context).width;
    final hMargin = screenWidth < 380 ? 8.0 : 12.0;

    return SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.fromLTRB(hMargin, 4, hMargin, 8),
        child: Container(
          decoration: BoxDecoration(
            color: tokens.isDark ? tokens.surfaceElevated : tokens.surface,
            borderRadius: BorderRadius.circular(24),
            border: Border.all(
              color: tokens.borderSubtle.withValues(alpha: 0.75),
              width: 0.8,
            ),
            boxShadow: [
              BoxShadow(
                color: tokens.isDark ? const Color(0x4D000000) : const Color(0x140F172A),
                blurRadius: 20,
                offset: const Offset(0, 6),
              ),
              BoxShadow(
                color: tokens.isDark ? const Color(0x26000000) : const Color(0x0A0F172A),
                blurRadius: 4,
                offset: const Offset(0, 1),
              ),
            ],
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceAround,
              children: availableDests.map((dest) {
                final isSelected = activePage == dest.key;
                return Expanded(
                  child: Material(
                    color: Colors.transparent,
                    child: InkWell(
                      onTap: () {
                        IcareFluidMotion.lightImpactHaptic(
                          ref.read(themeControllerProvider).hapticsEnabled,
                        );
                        _selectPage(ref, dest.key);
                      },
                      borderRadius: BorderRadius.circular(18),
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(minHeight: 48),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            AnimatedContainer(
                              duration: IcareFluidMotion.resolveDuration(
                                context,
                                IcareFluidMotion.tabDuration,
                              ),
                              curve: IcareFluidMotion.standardCurve,
                              width: isSelected ? 52 : 32,
                              height: 32,
                              alignment: Alignment.center,
                              decoration: BoxDecoration(
                                color: isSelected
                                    ? activeThemeColor.withValues(alpha: tokens.isDark ? 0.24 : 0.13)
                                    : Colors.transparent,
                                borderRadius: BorderRadius.circular(16),
                              ),
                              child: SingleMotionBuilder(
                                value: isSelected ? 1.0 : 0.94,
                                motion: IcareFluidMotion.resolve(
                                  context,
                                  IcareFluidMotion.snappySpring,
                                ),
                                builder: (_, scale, iconChild) => Transform.scale(
                                  scale: scale,
                                  child: iconChild,
                                ),
                                child: Icon(
                                  isSelected ? dest.activeIcon : dest.icon,
                                  size: 21,
                                  color: isSelected ? activeThemeColor : tokens.textMuted,
                                ),
                              ),
                            ),
                            const SizedBox(height: 3),
                            Text(
                              dest.shortLabel,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 10.5,
                                letterSpacing: -0.1,
                                fontWeight: isSelected ? FontWeight.w700 : FontWeight.w500,
                                color: isSelected ? activeThemeColor : tokens.textMuted,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                );
              }).toList(),
            ),
          ),
        ),
      ),
    );
  }

  static String _formatBranchLocation(
    String branchName, {
    bool isAdmin = false,
    bool isHeadOfficeOrArea = false,
    String headOfficeUnitName = '',
  }) {
    final clean = branchName.trim();
    if (isAdmin ||
        isHeadOfficeOrArea ||
        clean.toLowerCase() == 'head office' ||
        clean.toLowerCase() == 'headquarters' ||
        clean.isEmpty) {
      final unit = headOfficeUnitName.trim();
      return unit.isNotEmpty ? 'Head Office • $unit' : 'Head Office';
    }
    return '$clean Branch';
  }

  static String _mobilePageTitle(String activePage) {
    switch (activePage) {
      case 'Dashboard':
        return 'Dashboard';
      case 'Collections':
        return 'Collections';
      case 'CO Cashbook':
      case 'Master Cashbook':
        return 'Cashbook';
      case 'Loan Origination':
        return 'Origination';
      case 'Withdrawal Operations':
        return 'Withdrawals';
      case 'Portfolio':
        return 'Portfolio';
      case 'Client Dossier':
        return 'Client Dossier';
      case 'Overdues & Recoveries':
        return 'Overdues';
      case 'Stock Inventory':
        return 'Stock';
      case 'Groups & Members':
        return 'Groups';
      case 'User Management':
        return 'Staff';
      case 'Audit Ledger':
      case 'Audit Center':
        return 'Audit';
      case 'Reports & Export':
      case 'Reports':
        return 'Reports';
      case 'System Control':
        return 'System';
      case 'Asset & Procurement':
        return 'Assets';
      case 'Branch Onboarding':
        return 'Onboarding';
      case 'B/F Cutover Workbench':
        return 'Cutover';
      case 'Workforce Logs':
        return 'Logs';
      case 'Settings & Profile':
        return 'Settings';
      default:
        return activePage;
    }
  }

  /// Modern Drawer Navigation
  Widget _buildDrawerContent(
    BuildContext context,
    WidgetRef ref,
    String displayName,
    String? avatarUrl,
    String roleBadge,
    String branchName,
    Color badgeColor,
    List<String> navItems,
    String activePage, {
    required bool isBm,
    required bool isAm,
    required bool isHoOversight,
    bool isHeadOfficeOrArea = false,
    String headOfficeUnitName = '',
    VoidCallback? onRefresh,
  }) {
    final tokens = IcareSurfaceTokens.of(context);
    return Column(
      children: [
        // Drawer Header with Brand Gradient & User Avatar (Tappable to open Settings)
        InkWell(
          onTap: () {
            ref.read(activeCoPageProvider.notifier).state = 'Settings & Profile';
            Navigator.of(context).pop();
          },
          child: Container(
            width: double.infinity,
            padding: EdgeInsets.fromLTRB(20, MediaQuery.of(context).padding.top + 16, 20, 20),
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  tokens.brandPrimaryDark,
                  tokens.brandPrimary,
                  tokens.brandPrimaryLight,
                ],
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    UserAvatarCircle(
                      fullName: displayName,
                      avatarUrl: avatarUrl,
                      size: 48,
                      backgroundColor: Colors.white.withValues(alpha: 0.16),
                      borderColor: tokens.brandAccent,
                      borderWidth: 2,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            displayName,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 15,
                              fontWeight: FontWeight.w700,
                            ),
                            overflow: TextOverflow.ellipsis,
                          ),
                          const SizedBox(height: 4),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                            decoration: BoxDecoration(
                              color: badgeColor,
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              roleBadge,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 9.5,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    Icon(Icons.chevron_right, size: 18, color: Colors.white.withValues(alpha: 0.7)),
                  ],
                ),
                const SizedBox(height: 14),
                Row(
                  children: [
                    Icon(Icons.location_on_outlined, size: 14, color: tokens.brandAccent),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        _formatBranchLocation(
                          branchName,
                          isAdmin: roleBadge == 'Admin' || roleBadge == 'Super Admin' || roleBadge == 'Director',
                          isHeadOfficeOrArea: isHeadOfficeOrArea,
                          headOfficeUnitName: headOfficeUnitName,
                        ),
                        style: const TextStyle(
                          color: Color(0xE2FFFFFF),
                          fontSize: 12,
                          fontWeight: FontWeight.w500,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),

        // Navigation Items List
        Expanded(
          child: ListView(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                child: Text(
                  'OPERATIONS & MODULES',
                  style: TextStyle(
                    color: tokens.textMuted,
                    fontSize: 10,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 1.2,
                  ),
                ),
              ),
              const SizedBox(height: 4),
              ...navItems.map((item) {
                if (item == 'Reports & Export') {
                  return _buildReportsExpandableNavGroup(
                    context: context,
                    ref: ref,
                    activePage: activePage,
                    isBm: isBm,
                    isAm: isAm,
                    isHoOversight: isHoOversight,
                    closeDrawerOnSelect: true,
                  );
                }
                final isSelected = activePage == item;
                return _buildModernNavItem(
                  context: context,
                  label: item,
                  isSelected: isSelected,
                  onTap: () {
                    _selectPage(ref, item);
                    Navigator.of(context).pop();
                  },
                );
              }),
              const SizedBox(height: 12),
              Divider(color: tokens.borderSubtle, height: 1),
              const SizedBox(height: 10),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                child: Text(
                  'PERSONAL ACCOUNT',
                  style: TextStyle(
                    color: tokens.textMuted,
                    fontSize: 10,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 1.2,
                  ),
                ),
              ),
              _buildModernNavItem(
                context: context,
                label: 'Settings & Profile',
                isSelected: activePage == 'Settings & Profile',
                onTap: () {
                  _selectPage(ref, 'Settings & Profile');
                  Navigator.of(context).pop();
                },
              ),
            ],
          ),
        ),

        // Drawer Footer
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
          decoration: BoxDecoration(
            color: tokens.surfaceSubtle,
            border: Border(top: BorderSide(color: tokens.borderSubtle)),
          ),
          child: Column(
            children: [
              if (onRefresh != null) ...[
                SizedBox(
                  width: double.infinity,
                  child: OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      backgroundColor: tokens.surface,
                      foregroundColor: tokens.textPrimary,
                      side: BorderSide(color: tokens.borderStrong),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                      padding: const EdgeInsets.symmetric(vertical: 11),
                    ),
                    icon: Icon(Icons.refresh, size: 16, color: tokens.brandPrimary),
                    label: const Text(
                      'Refresh Data',
                      style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
                    ),
                    onPressed: () {
                      Navigator.of(context).pop();
                      onRefresh();
                    },
                  ),
                ),
                const SizedBox(height: 8),
              ],
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    backgroundColor: tokens.surface,
                    foregroundColor: tokens.dangerText,
                    side: BorderSide(color: tokens.dangerBorder),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                    padding: const EdgeInsets.symmetric(vertical: 11),
                  ),
                  icon: Icon(Icons.logout, size: 16, color: tokens.dangerText),
                  label: const Text(
                    'Sign Out',
                    style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
                  ),
                  onPressed: () {
                    Navigator.of(context).pop();
                    _handleSignOut(context, ref);
                  },
                ),
              ),
              const SizedBox(height: 10),
              Text(
                'CORE BANKING v3.0.0',
                style: TextStyle(
                  color: tokens.textMuted,
                  fontSize: 9.5,
                  fontWeight: FontWeight.w600,
                  letterSpacing: 0.6,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildOnlineStatusPill({
    required BuildContext context,
    required WidgetRef ref,
    required String activePage,
    required bool isBm,
    required bool isAm,
    required bool isAdmin,
    bool isDirector = false,
    bool isAuditor = false,
    bool isHr = false,
    bool isAccountManager = false,
    bool isProcurement = false,
    bool compactMobile = false,
  }) {
    return Consumer(
      builder: (context, ref, child) {
        final isOnline = ref.watch(isOnlineProvider);
        final tokens = IcareSurfaceTokens.of(context);
        final Widget pillChild = (compactMobile && isOnline)
            ? Tooltip(
                message: 'Online · Tap to verify',
                child: Container(
                  width: 32,
                  height: 32,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: tokens.successBg,
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: tokens.successBorder.withValues(alpha: 0.55),
                      width: 0.75,
                    ),
                  ),
                  child: Container(
                    width: 8,
                    height: 8,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: tokens.successDot,
                    ),
                  ),
                ),
              )
            : Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: isOnline ? const Color(0xFF065F46) : const Color(0xFF92400E),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: isOnline ? const Color(0xFFA7F3D0) : const Color(0xFFFDE68A),
                    width: 0.8,
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 6,
                      height: 6,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: isOnline ? const Color(0xFF34D399) : const Color(0xFFFBBF24),
                      ),
                    ),
                    const SizedBox(width: 5),
                    Text(
                      isOnline ? 'Online' : 'Offline',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 10.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
              );
        return InkWell(
          borderRadius: BorderRadius.circular(compactMobile && isOnline ? 16 : 12),
          onTap: () async {
            IcareFluidMotion.lightImpactHaptic(
              ref.read(themeControllerProvider).hapticsEnabled,
            );
            final connected = await ref.read(isOnlineProvider.notifier).refresh();
            if (context.mounted) {
              ScaffoldMessenger.of(context).hideCurrentSnackBar();
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: Row(
                    children: [
                      Icon(
                        connected ? Icons.wifi : Icons.wifi_off,
                        color: Colors.white,
                        size: 16,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          connected ? 'Online · Syncing data' : 'Offline mode · Working locally',
                          softWrap: true,
                          style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                        ),
                      ),
                    ],
                  ),
                  backgroundColor: connected ? const Color(0xFF065F46) : const Color(0xFF92400E),
                  duration: const Duration(seconds: 2),
                  behavior: SnackBarBehavior.floating,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                ),
              );
            }
            if (connected) {
              _triggerPageRefresh(
                ref,
                activePage,
                isBm,
                isAm,
                isAdmin: isAdmin,
                isDirector: isDirector,
                isAuditor: isAuditor,
                isHr: isHr,
                isAccountManager: isAccountManager,
                isProcurement: isProcurement,
              );
            }
          },
          child: pillChild,
        );
      },
    );
  }

  Widget _buildOutboxSyncBadge(BuildContext context, WidgetRef ref, {bool expandedLabel = false}) {
    return Consumer(
      builder: (context, ref, child) {
        final pendingCount = ref.watch(pendingOutboxCountProvider);
        final quarantinedCount = ref.watch(quarantinedOutboxCountProvider);
        final totalCount = pendingCount + quarantinedCount;
        if (totalCount == 0) return const SizedBox.shrink();
        final hasAttention = quarantinedCount > 0;
        final badgeBg = hasAttention ? const Color(0xFFDC2626) : const Color(0xFFD97706);
        final badgeText = expandedLabel
            ? (pendingCount > 0 ? 'Sync ($totalCount)' : 'Review ($quarantinedCount)')
            : '$totalCount';
        return ElevatedButton.icon(
          style: ElevatedButton.styleFrom(
            backgroundColor: badgeBg,
            foregroundColor: Colors.white,
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 0),
            minimumSize: const Size(0, 28),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            elevation: 0,
          ),
          icon: Icon(hasAttention ? Icons.warning_amber_rounded : Icons.sync, size: 13, color: Colors.white),
          label: Text(
            badgeText,
            style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold),
          ),
          onPressed: () => _showSyncDialog(context, ref),
        );
      },
    );
  }

  /// Modern Desktop Sidebar Content
  Widget _buildSidebarContent(
    BuildContext context,
    WidgetRef ref,
    String displayName,
    String? avatarUrl,
    String roleBadge,
    String branchName,
    Color badgeColor,
    List<String> navItems,
    String activePage, {
    required bool isBm,
    required bool isAm,
    required bool isAdmin,
    bool isDirector = false,
    bool isAuditor = false,
    bool isHr = false,
    bool isAccountManager = false,
    bool isProcurement = false,
    bool isHeadOfficeOrArea = false,
    String headOfficeUnitName = '',
  }) {
    final tokens = IcareSurfaceTokens.of(context);
    return Column(
      children: [
        // Top Sidebar Content
        Expanded(
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
            // Circular Logo
            Center(
              child: Container(
                width: 60,
                height: 60,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: const Color(0xFF0F2744),
                  border: Border.all(color: tokens.brandAccent, width: 2),
                  boxShadow: const [
                    BoxShadow(
                      color: Colors.black12,
                      blurRadius: 8,
                      offset: Offset(0, 2),
                    ),
                  ],
                ),
                child: ClipOval(
                  child: Image.asset(
                    'assets/icare_logo.png',
                    width: 60,
                    height: 60,
                    fit: BoxFit.contain,
                    errorBuilder: (context, error, stackTrace) => Center(
                      child: Text(
                        'IC',
                        style: TextStyle(
                          color: tokens.brandAccent,
                          fontSize: 22,
                          fontWeight: FontWeight.w900,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),

            // App Version Label
            const SizedBox(height: 6),
            Center(
              child: Text(
                'CORE BANKING v3.0.0',
                style: TextStyle(
                  color: tokens.textMuted,
                  fontSize: 9.5,
                  fontWeight: FontWeight.w600,
                  letterSpacing: 0.8,
                ),
              ),
            ),
            const SizedBox(height: 12),
            Divider(color: tokens.borderSubtle, height: 1),
            const SizedBox(height: 14),

            // Officer Profile Card (Tappable to open Settings & Profile)
            Material(
              color: Colors.transparent,
              child: InkWell(
                borderRadius: BorderRadius.circular(10),
                onTap: () {
                  ref.read(activeCoPageProvider.notifier).state = 'Settings & Profile';
                },
                child: Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
                  decoration: BoxDecoration(
                    color: activePage == 'Settings & Profile' ? tokens.brandSoftBg : tokens.surfaceSubtle,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: activePage == 'Settings & Profile' ? tokens.brandSoftBorder : tokens.borderSubtle,
                    ),
                  ),
                  child: Row(
                    children: [
                      UserAvatarCircle(
                        fullName: displayName,
                        avatarUrl: avatarUrl,
                        size: 38,
                        backgroundColor: tokens.brandPrimary,
                        borderColor: tokens.brandAccent.withValues(alpha: 0.7),
                        borderWidth: 1.5,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              displayName,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: tokens.textPrimary,
                                fontSize: 13,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Row(
                              children: [
                                Flexible(
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
                                    decoration: BoxDecoration(
                                      color: badgeColor,
                                      borderRadius: BorderRadius.circular(6),
                                    ),
                                    child: Text(
                                      roleBadge,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontSize: 9,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 6),
                                Expanded(
                                  child: Text(
                                    _formatBranchLocation(
                                      branchName,
                                      isAdmin: roleBadge == 'Admin' || roleBadge == 'Super Admin' || roleBadge == 'Director',
                                      isHeadOfficeOrArea: isHeadOfficeOrArea,
                                      headOfficeUnitName: headOfficeUnitName,
                                    ),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: tokens.textMuted,
                                      fontSize: 11,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(height: 10),

            // Network Connectivity & Outbox Sync Bar (Desktop Visibility)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: tokens.surfaceSubtle,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: tokens.borderSubtle),
              ),
              child: Row(
                children: [
                  _buildOnlineStatusPill(
                    context: context,
                    ref: ref,
                    activePage: activePage,
                    isBm: isBm,
                    isAm: isAm,
                    isAdmin: isAdmin,
                    isDirector: isDirector,
                    isAuditor: isAuditor,
                    isHr: isHr,
                    isAccountManager: isAccountManager,
                    isProcurement: isProcurement,
                  ),
                  const Spacer(),
                  _buildOutboxSyncBadge(context, ref, expandedLabel: true),
                  const SizedBox(width: 4),
                  InkWell(
                    onTap: () => _triggerPageRefresh(
                      ref,
                      activePage,
                      isBm,
                      isAm,
                      isAdmin: isAdmin,
                      isDirector: isDirector,
                      isAuditor: isAuditor,
                      isHr: isHr,
                      isAccountManager: isAccountManager,
                      isProcurement: isProcurement,
                    ),
                    borderRadius: BorderRadius.circular(6),
                    child: Padding(
                      padding: const EdgeInsets.all(4),
                      child: Icon(Icons.refresh, size: 16, color: tokens.textSecondary),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 14),

            // OPERATIONS Label
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: Text(
                'OPERATIONS',
                style: TextStyle(
                  color: tokens.textMuted,
                  fontSize: 10,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 1.2,
                ),
              ),
            ),
            const SizedBox(height: 8),

            // Modern Navigation Items
            Column(
              children: navItems.map((item) {
                if (item == 'Reports & Export') {
                  return _buildReportsExpandableNavGroup(
                    context: context,
                    ref: ref,
                    activePage: activePage,
                    isBm: isBm,
                    isAm: isAm,
                    isHoOversight: isAdmin || isDirector || isAuditor || isAccountManager,
                    closeDrawerOnSelect: false,
                  );
                }
                final isSelected = activePage == item;
                return _buildModernNavItem(
                  context: context,
                  label: item,
                  isSelected: isSelected,
                  onTap: () => _selectPage(ref, item),
                );
              }).toList(),
            ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 8),

        // Bottom Account Settings & Sign Out Actions
        Column(
          children: [
            Divider(color: tokens.borderSubtle, height: 1),
            const SizedBox(height: 10),
            _buildModernNavItem(
              context: context,
              label: 'Settings & Profile',
              isSelected: activePage == 'Settings & Profile',
              onTap: () => _selectPage(ref, 'Settings & Profile'),
            ),
            const SizedBox(height: 8),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  backgroundColor: tokens.surface,
                  foregroundColor: tokens.textSecondary,
                  side: BorderSide(color: tokens.borderStrong),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                  padding: const EdgeInsets.symmetric(vertical: 11),
                ),
                icon: Icon(Icons.logout, size: 15, color: tokens.textMuted),
                label: const Text(
                  'Sign Out',
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                ),
                onPressed: () {
                  _handleSignOut(context, ref);
                },
              ),
            ),
          ],
        ),
      ],
    );
  }

  /// Expandable `Reports & Export` side-menu group exposing role-scoped sub-tabs.
  Widget _buildReportsExpandableNavGroup({
    required BuildContext context,
    required WidgetRef ref,
    required String activePage,
    required bool isBm,
    required bool isAm,
    required bool isHoOversight,
    required bool closeDrawerOnSelect,
  }) {
    final tokens = IcareSurfaceTokens.of(context);
    final bool isParentActive = activePage == 'Reports & Export';
    final bool isExpanded = ref.watch(reportsSidebarExpandedProvider);
    final ReportSection activeSection = ref.watch(activeReportSectionProvider);
    final List<ReportNavItem> subItems = reportNavItemsForRole(
      isBm: isBm,
      isAm: isAm,
      isHoOversight: isHoOversight,
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: 3),
          child: Material(
            color: Colors.transparent,
            child: InkWell(
              key: const ValueKey<String>('reports_nav_parent'),
              onTap: () {
                final haptics = ref.read(themeControllerProvider).hapticsEnabled;
                IcareFluidMotion.selectionHaptic(haptics);
                if (!isParentActive) {
                  ref.read(reportsSidebarExpandedProvider.notifier).state = true;
                  ref.read(activeCoPageProvider.notifier).state = 'Reports & Export';
                } else {
                  ref.read(reportsSidebarExpandedProvider.notifier).state = !isExpanded;
                }
              },
              borderRadius: BorderRadius.circular(8),
              child: AnimatedContainer(
                duration: IcareFluidMotion.resolveDuration(context, IcareFluidMotion.microDuration),
                curve: IcareFluidMotion.standardCurve,
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
                decoration: BoxDecoration(
                  color: isParentActive ? tokens.brandSoftBg : Colors.transparent,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: isParentActive ? tokens.brandSoftBorder : Colors.transparent,
                    width: 0.9,
                  ),
                ),
                child: Row(
                  children: [
                    AnimatedContainer(
                      duration: IcareFluidMotion.resolveDuration(context, IcareFluidMotion.microDuration),
                      curve: IcareFluidMotion.standardCurve,
                      width: 3.5,
                      height: isParentActive ? 16 : 0,
                      decoration: BoxDecoration(
                        color: isParentActive ? tokens.brandPrimary : Colors.transparent,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Icon(
                      _getNavIcon('Reports & Export', active: isParentActive),
                      size: 18,
                      color: isParentActive ? tokens.brandSoftText : tokens.textMuted,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        'Reports & Export',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: isParentActive ? FontWeight.w700 : FontWeight.w500,
                          color: isParentActive ? tokens.brandSoftText : tokens.textPrimary,
                        ),
                      ),
                    ),
                    Icon(
                      isExpanded ? Icons.keyboard_arrow_up_rounded : Icons.keyboard_arrow_down_rounded,
                      size: 18,
                      color: isParentActive ? tokens.brandSoftText : tokens.textMuted,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        AnimatedSize(
          duration: IcareFluidMotion.resolveDuration(context, IcareFluidMotion.microDuration),
          curve: IcareFluidMotion.standardCurve,
          alignment: Alignment.topCenter,
          child: isExpanded
              ? Container(
                  margin: const EdgeInsets.only(left: 20, bottom: 6),
                  padding: const EdgeInsets.only(left: 10, top: 2, bottom: 2),
                  decoration: BoxDecoration(
                    border: Border(
                      left: BorderSide(color: tokens.borderSubtle, width: 1.5),
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: subItems.map((sub) {
                      final bool isSubSelected = isParentActive && activeSection == sub.section;
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 2),
                        child: Material(
                          color: Colors.transparent,
                          child: InkWell(
                            key: ValueKey<String>('reports_subnav_${sub.section.name}'),
                            onTap: () {
                              final haptics = ref.read(themeControllerProvider).hapticsEnabled;
                              IcareFluidMotion.selectionHaptic(haptics);
                              ref.read(activeReportSectionProvider.notifier).state = sub.section;
                              ref.read(reportsSidebarExpandedProvider.notifier).state = true;
                              ref.read(activeCoPageProvider.notifier).state = 'Reports & Export';
                              if (closeDrawerOnSelect) {
                                Navigator.of(context).pop();
                              }
                            },
                            borderRadius: BorderRadius.circular(7),
                            child: AnimatedContainer(
                              duration: IcareFluidMotion.resolveDuration(context, IcareFluidMotion.microDuration),
                              curve: IcareFluidMotion.standardCurve,
                              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 7),
                              decoration: BoxDecoration(
                                color: isSubSelected ? tokens.brandSoftBg : Colors.transparent,
                                borderRadius: BorderRadius.circular(7),
                                border: Border.all(
                                  color: isSubSelected ? tokens.brandSoftBorder : Colors.transparent,
                                  width: 0.8,
                                ),
                              ),
                              child: Row(
                                children: [
                                  Icon(
                                    isSubSelected ? sub.activeIcon : sub.icon,
                                    size: 15,
                                    color: isSubSelected ? tokens.brandPrimary : tokens.textMuted,
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      sub.label,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 12,
                                        fontWeight: isSubSelected ? FontWeight.w700 : FontWeight.w500,
                                        color: isSubSelected ? tokens.brandSoftText : tokens.textSecondary,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      );
                    }).toList(),
                  ),
                )
              : const SizedBox.shrink(),
        ),
      ],
    );
  }

  /// Modern Navigation Item Tile with Left Active Bar & Icon
  Widget _buildModernNavItem({
    required BuildContext context,
    required String label,
    required bool isSelected,
    required VoidCallback onTap,
  }) {
    final tokens = IcareSurfaceTokens.of(context);
    final icon = _getNavIcon(label, active: isSelected);
    return Padding(
      padding: const EdgeInsets.only(bottom: 3),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(8),
          child: AnimatedContainer(
            duration: IcareFluidMotion.resolveDuration(context, IcareFluidMotion.microDuration),
            curve: IcareFluidMotion.standardCurve,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
            decoration: BoxDecoration(
              color: isSelected ? tokens.brandSoftBg : Colors.transparent,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                color: isSelected ? tokens.brandSoftBorder : Colors.transparent,
                width: 0.9,
              ),
            ),
            child: Row(
              children: [
                AnimatedContainer(
                  duration: IcareFluidMotion.resolveDuration(context, IcareFluidMotion.microDuration),
                  curve: IcareFluidMotion.standardCurve,
                  width: 3.5,
                  height: isSelected ? 16 : 0,
                  decoration: BoxDecoration(
                    color: isSelected ? tokens.brandPrimary : Colors.transparent,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                const SizedBox(width: 8),
                Icon(
                  icon,
                  size: 18,
                  color: isSelected ? tokens.brandSoftText : tokens.textMuted,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    label,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: isSelected ? FontWeight.w700 : FontWeight.w500,
                      color: isSelected ? tokens.brandSoftText : tokens.textPrimary,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  IconData _getNavIcon(String item, {bool active = false}) {
    switch (item) {
      case 'Dashboard':
        return active ? Icons.dashboard : Icons.dashboard_outlined;
      case 'System Control':
        return active ? Icons.admin_panel_settings : Icons.admin_panel_settings_outlined;
      case 'Asset & Procurement':
        return active ? Icons.inventory_2 : Icons.inventory_2_outlined;
      case 'Collections':
        return active ? Icons.payments : Icons.payments_outlined;
      case 'Loan Origination':
        return active ? Icons.person_add_alt_1 : Icons.person_add_alt_1_outlined;
      case 'Portfolio':
        return active ? Icons.folder_shared : Icons.folder_shared_outlined;
      case 'Client Dossier':
        return active ? Icons.badge : Icons.badge_outlined;
      case 'Overdues & Recoveries':
        return active ? Icons.assignment_late : Icons.assignment_late_outlined;
      case 'Groups & Members':
        return active ? Icons.groups : Icons.groups_outlined;
      case 'Stock Inventory':
        return active ? Icons.warehouse : Icons.warehouse_outlined;
      case 'Branch Onboarding':
        return active ? Icons.domain_add : Icons.domain_add_outlined;
      case 'B/F Cutover Workbench':
        return active ? Icons.rule_folder : Icons.rule_folder_outlined;
      case 'CO Cashbook':
        return active ? Icons.account_balance_wallet : Icons.account_balance_wallet_outlined;
      case 'Master Cashbook':
        return active ? Icons.account_balance : Icons.account_balance_outlined;
      case 'Withdrawal Operations':
        return active ? Icons.currency_exchange : Icons.currency_exchange_outlined;
      case 'User Management':
        return active ? Icons.people_alt : Icons.people_alt_outlined;
      case 'Workforce Logs':
        return active ? Icons.receipt_long : Icons.receipt_long_outlined;
      case 'Audit Ledger':
      case 'Audit Center':
        return active ? Icons.security : Icons.security_outlined;
      case 'Reports & Export':
      case 'Reports':
        return active ? Icons.analytics : Icons.analytics_outlined;
      case 'Settings & Profile':
        return active ? Icons.manage_accounts : Icons.manage_accounts_outlined;
      default:
        return active ? Icons.circle : Icons.circle_outlined;
    }
  }

  /// Welcome Banner (app.py L1991-2000)
  Widget _buildWelcomeBanner(
    BuildContext context,
    String displayName,
    String branchName,
    String roleBadge, {
    bool isMobile = false,
    bool isHeadOfficeOrArea = false,
    String headOfficeUnitName = '',
  }) {
    final tokens = IcareSurfaceTokens.of(context);
    final hour = DateTime.now().hour;
    final greeting = hour < 12 ? 'Good morning' : (hour < 17 ? 'Good afternoon' : 'Good evening');
    final formattedDate = DateFormat('EEEE, MMMM d, yyyy').format(DateTime.now());
    final isAm = roleBadge == 'Area Manager' || roleBadge == 'AM';
    final isBm = roleBadge == 'Branch Manager' || roleBadge == 'BM';
    final hoDisplay = headOfficeUnitName.trim().isNotEmpty ? 'Head Office • ${headOfficeUnitName.trim()}' : 'Head Office';

    if (isMobile) {
      return Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: tokens.surface,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: tokens.borderSubtle,
          ),
        ),
        child: Row(
          children: [
            Icon(
              isAm ? Icons.hub_outlined : (isBm ? Icons.shield_outlined : Icons.location_on_outlined),
              size: 14,
              color: tokens.brandPrimary,
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                isAm
                    ? 'Regional Supervisory Command · $formattedDate'
                    : (isHeadOfficeOrArea || roleBadge == 'Admin' || roleBadge == 'Super Admin'
                        ? '$hoDisplay · $formattedDate'
                        : (isBm
                            ? '$branchName Branch Command · $formattedDate'
                            : '${_formatBranchLocation(branchName)} · $formattedDate')),
                style: TextStyle(
                  color: tokens.textSecondary,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
          ],
        ),
      );
    }

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: tokens.heroGradientColors,
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: tokens.heroBorderColor),
        boxShadow: [
          BoxShadow(
            color: tokens.heroShadowColor,
            blurRadius: 6,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '$greeting, $displayName',
            style: const TextStyle(
              color: Colors.white,
              fontSize: 22,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 4),
          RichText(
            text: TextSpan(
              style: const TextStyle(color: Color(0xCCFFFFFF), fontSize: 13),
              children: [
                TextSpan(text: '$roleBadge — '),
                TextSpan(
                  text: isAm
                      ? 'Regional Command Center'
                      : (isHeadOfficeOrArea || roleBadge == 'Admin' || roleBadge == 'Super Admin'
                          ? hoDisplay
                          : (isBm
                              ? '$branchName Branch Command'
                              : _formatBranchLocation(branchName))),
                  style: TextStyle(
                    color: tokens.heroAccent,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                TextSpan(text: ' · $formattedDate'),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildActiveView(
    BuildContext context,
    WidgetRef ref,
    String page,
    bool isBm,
    bool isAm,
    bool isAdmin, {
    bool isDirector = false,
    bool isAuditor = false,
    bool isHr = false,
    bool isAccountManager = false,
    bool isProcurement = false,
  }) {
    final tokens = IcareSurfaceTokens.of(context);
    switch (page) {
      case 'Dashboard':
        if (isProcurement) return const ProcurementDashboardScreen();
        if (isHr) return const HrDashboardScreen();
        if (isAccountManager) return const FinanceDashboardScreen();
        if (isAuditor) return const AuditorDashboardScreen();
        if (isAdmin || isDirector) return const AdminDashboardScreen();
        if (isAm) return const AmDashboardScreen();
        return isBm ? const BmDashboardScreen() : const CoDashboardScreen();
      case 'Asset & Procurement':
        return const AssetProcurementScreen();
      case 'System Control':
        if (!isAdmin || isDirector || isAuditor || isHr) {
          return Container(
            padding: const EdgeInsets.all(24),
            decoration: BoxDecoration(
              color: tokens.dangerBg,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: tokens.dangerBorder),
            ),
            child: Row(
              children: [
                Icon(Icons.gpp_bad_outlined, color: tokens.dangerDot, size: 22),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    'You do not have permission to access System Control.',
                    style: TextStyle(color: tokens.dangerText, fontSize: 14, fontWeight: FontWeight.w600),
                  ),
                ),
              ],
            ),
          );
        }
        return const SystemControlScreen();
      case 'Loan Origination':
        return const LoanOriginationScreen();
      case 'Collections':
        return const DailyCollectionsScreen();
      case 'Withdrawal Operations':
        return const WithdrawalOperationsScreen();
      case 'Portfolio':
        if (isAdmin || isDirector || isAuditor) return const AdminPortfolioScreen();
        if (isAm) return const AmPortfolioScreen();
        return const PortfolioOverviewScreen();
      case 'Client Dossier':
        if (!isBm && (isAm || isAdmin || isDirector || isAuditor || isHr || isAccountManager || isProcurement)) {
          return Container(
            padding: const EdgeInsets.all(24),
            decoration: BoxDecoration(
              color: tokens.dangerBg,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: tokens.dangerBorder),
            ),
            child: Row(
              children: [
                Icon(Icons.gpp_bad_outlined, color: tokens.dangerDot, size: 22),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    'Client Dossier is restricted to Credit Officers and Branch Managers. Use the approval queue popup for borrower review.',
                    style: TextStyle(color: tokens.dangerText, fontSize: 14, fontWeight: FontWeight.w600),
                  ),
                ),
              ],
            ),
          );
        }
        return const ClientDossierScreen();
      case 'Overdues & Recoveries':
        return const OverdueMonitorView();
      case 'Groups & Members':
        if (!isBm && !isAm && !isAdmin && !isAuditor) {
          return Container(
            padding: const EdgeInsets.all(24),
            decoration: BoxDecoration(
              color: tokens.dangerBg,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: tokens.dangerBorder),
            ),
            child: Row(
              children: [
                Icon(Icons.gpp_bad_outlined, color: tokens.dangerDot, size: 22),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    'You do not have permission to access the Groups & Members Directory.',
                    style: TextStyle(color: tokens.dangerText, fontSize: 14, fontWeight: FontWeight.w600),
                  ),
                ),
              ],
            ),
          );
        }
        return const GroupsMembersScreen();
      case 'Stock Inventory':
        if (!(isBm || isDirector || isAuditor || isAccountManager || isProcurement || isAdmin || isAm)) {
          return Container(
            padding: const EdgeInsets.all(24),
            decoration: BoxDecoration(
              color: tokens.dangerBg,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: tokens.dangerBorder),
            ),
            child: Row(
              children: [
                Icon(Icons.gpp_bad_outlined, color: tokens.dangerDot, size: 22),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    'You do not have permission to access Stock Inventory.',
                    style: TextStyle(color: tokens.dangerText, fontSize: 14, fontWeight: FontWeight.w600),
                  ),
                ),
              ],
            ),
          );
        }
        return const BranchStockScreen();
      case 'CO Cashbook':
        return const DailyCashbookScreen();
      case 'Master Cashbook':
        return const MasterCashbookScreen();
      case 'Workforce Logs':
        if (!isHr && !isAdmin) {
          return Container(
            padding: const EdgeInsets.all(24),
            decoration: BoxDecoration(
              color: tokens.dangerBg,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: tokens.dangerBorder),
            ),
            child: Row(
              children: [
                Icon(Icons.gpp_bad_outlined, color: tokens.dangerDot, size: 22),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    'You do not have permission to access Workforce Logs.',
                    style: TextStyle(color: tokens.dangerText, fontSize: 14, fontWeight: FontWeight.w600),
                  ),
                ),
              ],
            ),
          );
        }
        return const HrWorkforceLogsScreen();
      case 'Audit Ledger':
      case 'Audit Center':
        if (isHr) {
          return Container(
            padding: const EdgeInsets.all(24),
            decoration: BoxDecoration(
              color: tokens.dangerBg,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: tokens.dangerBorder),
            ),
            child: Row(
              children: [
                Icon(Icons.gpp_bad_outlined, color: tokens.dangerDot, size: 22),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    'Financial Audit Ledgers are restricted. Use Workforce Logs for HR activity and login records.',
                    style: TextStyle(color: tokens.dangerText, fontSize: 14, fontWeight: FontWeight.w600),
                  ),
                ),
              ],
            ),
          );
        }
        return const AuditLedgerScreen();
      case 'User Management':
        if (isDirector || isAuditor || isAccountManager || isProcurement || (!isAdmin && !isHr && !isBm && !isAm)) {
          return Container(
            padding: const EdgeInsets.all(24),
            decoration: BoxDecoration(
              color: tokens.dangerBg,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: tokens.dangerBorder),
            ),
            child: Row(
              children: [
                Icon(Icons.gpp_bad_outlined, color: tokens.dangerDot, size: 22),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    'You do not have permission to access User Management.',
                    style: TextStyle(color: tokens.dangerText, fontSize: 14, fontWeight: FontWeight.w600),
                  ),
                ),
              ],
            ),
          );
        }
        return const UserManagementScreen();
      case 'Reports & Export':
      case 'Reports':
        return const ReportsExportScreen();
      case 'Branch Onboarding':
        return const BranchOnboardingAdminScreen();
      case 'B/F Cutover Workbench':
        if (!isAdmin && !isAm) {
          return Container(
            padding: const EdgeInsets.all(24),
            decoration: BoxDecoration(
              color: tokens.dangerBg,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: tokens.dangerBorder),
            ),
            child: Row(
              children: [
                Icon(Icons.gpp_bad_outlined, color: tokens.dangerDot, size: 22),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    'You do not have permission to access the B/F Cutover Workbench.',
                    style: TextStyle(color: tokens.dangerText, fontSize: 14, fontWeight: FontWeight.w600),
                  ),
                ),
              ],
            ),
          );
        }
        return const BfCutoverWorkbenchScreen();
      case 'Settings & Profile':
        return SettingsProfileScreen(
          onRequestSignOut: () => _handleSignOut(context, ref),
          onOpenOutboxSync: () => _showSyncDialog(context, ref),
        );
      default:
        return Container(
          padding: const EdgeInsets.all(24),
          decoration: BoxDecoration(
            color: tokens.surface,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: tokens.borderSubtle),
          ),
          child: Text(
            'Page: $page (Awaiting Page Parity Specification & Implementation)',
            style: TextStyle(fontSize: 14, color: tokens.textMuted),
          ),
        );
    }
  }

  void _showSyncDialog(BuildContext context, WidgetRef ref) {
    showIcareDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => const _SyncDialog(),
    );
  }
}

class _SyncDialog extends ConsumerStatefulWidget {
  const _SyncDialog();

  @override
  ConsumerState<_SyncDialog> createState() => _SyncDialogState();
}

class _SyncDialogState extends ConsumerState<_SyncDialog> {
  bool _isSyncing = false;
  String? _statusMsg;
  bool _isSuccess = false;

  void _invalidateAfterOutboxChange() {
    ref.invalidate(collectionSheetFutureProvider);
    ref.invalidate(singleClientOptionsProvider);
    ref.invalidate(collectionsHistoryProvider);
    ref.invalidate(coDashboardProvider);
    ref.invalidate(coCashbookDataProvider);
    ref.invalidate(portfolioDataProvider);
    ref.invalidate(individualOptionsProvider);
    ref.invalidate(groupOptionsProvider);
    ref.invalidate(lapsOptionsProvider);
    ref.invalidate(miscBalanceProvider);
    ref.invalidate(dailyWithdrawalsProvider);
    ref.invalidate(pendingApprovalsProvider);
    ref.read(globalRefreshSignalProvider.notifier).state++;
  }

  ({String typeLabel, double totalAmount, String amountDetail}) _summarizePayload(Map<String, dynamic> item) {
    final opType = item['operation_type']?.toString() ?? 'BATCH_COLLECTION';
    try {
      final payload = jsonDecode(item['payload_json']?.toString() ?? '{}') as Map<String, dynamic>;
      if (opType == 'WITHDRAWAL_REQUEST') {
        final amt = (payload['amount'] as num?)?.toDouble() ?? 0.0;
        final sType = payload['savings_type']?.toString() ?? 'Savings';
        final opName = payload['operation_type']?.toString() ?? 'Request';
        return (
          typeLabel: '$sType Withdrawal Request ($opName)',
          totalAmount: amt,
          amountDetail: CurrencyFormatter.formatNaira(amt),
        );
      }
      if (opType == 'SINGLE_COLLECTION') {
        final rep = (payload['loan_repayment'] as num?)?.toDouble() ?? 0.0;
        final sav = (payload['savings_deposit'] as num?)?.toDouble() ?? 0.0;
        final grp = (payload['group_savings_deposit'] as num?)?.toDouble() ?? 0.0;
        final fees = ((payload['app_fee'] as num?)?.toDouble() ?? 0.0) +
            ((payload['passbook_fee'] as num?)?.toDouble() ?? 0.0) +
            ((payload['misc_fee'] as num?)?.toDouble() ?? 0.0);
        final tot = rep + sav + grp + fees;
        return (
          typeLabel: 'Single Client Collection',
          totalAmount: tot,
          amountDetail: CurrencyFormatter.formatNaira(tot),
        );
      }
      final cols = (payload['collections'] as List?)?.whereType<Map>() ?? const Iterable.empty();
      double tot = (payload['group_savings_deposit'] as num?)?.toDouble() ?? 0.0;
      for (final c in cols) {
        tot += ((c['loan_repayment_amount'] as num?)?.toDouble() ?? 0.0) +
            ((c['savings_deposit_amount'] as num?)?.toDouble() ?? 0.0) +
            ((c['app_fee'] as num?)?.toDouble() ?? 0.0) +
            ((c['passbook_bonus'] as num?)?.toDouble() ?? 0.0) +
            ((c['misc_fees'] as num?)?.toDouble() ?? 0.0);
      }
      return (
        typeLabel: 'Group Collection (${cols.length} member${cols.length == 1 ? '' : 's'})',
        totalAmount: tot,
        amountDetail: CurrencyFormatter.formatNaira(tot),
      );
    } catch (_) {
      return (
        typeLabel: opType == 'WITHDRAWAL_REQUEST'
            ? 'Withdrawal Request'
            : (opType == 'SINGLE_COLLECTION' ? 'Single Client' : 'Group Batch'),
        totalAmount: 0.0,
        amountDetail: '',
      );
    }
  }

  Future<bool> _confirmDiscard(BuildContext context, String label, bool isQuarantined) async {
    final res = await showIcareDialog<bool>(
      context: context,
      barrierDismissible: true,
      builder: (ctx) => AlertDialog(
        title: const Text('Confirm Remove Offline Record', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
        content: Text(
          isQuarantined
              ? 'Removing "$label" deletes its local unposted offline copy from this device permanently. Confirm only if these figures have already been recorded separately.'
              : 'Remove queued batch "$label" from this device?',
          style: const TextStyle(fontSize: 13, height: 1.4),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Cancel')),
          ElevatedButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFFDC2626), foregroundColor: Colors.white),
            child: const Text('Discard'),
          ),
        ],
      ),
    );
    return res == true;
  }

  Widget _buildOutboxListSection({
    required Future<List<Map<String, dynamic>>> future,
    required bool isQuarantinedSection,
    required bool isOnline,
    required OfflineSyncManager syncMgr,
    required IcareSurfaceTokens tokens,
  }) {
    return FutureBuilder<List<Map<String, dynamic>>>(
      future: future,
      builder: (context, snapshot) {
        final items = snapshot.data ?? [];
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const Padding(
            padding: EdgeInsets.symmetric(vertical: 8),
            child: Center(child: SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))),
          );
        }
        if (items.isEmpty) return const SizedBox.shrink();

        return Container(
          constraints: const BoxConstraints(maxHeight: 200),
          decoration: BoxDecoration(
            color: isQuarantinedSection ? tokens.dangerBg.withValues(alpha: 0.35) : tokens.surfaceSubtle,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: isQuarantinedSection ? tokens.dangerBorder : tokens.borderSubtle),
          ),
          child: ListView.separated(
            shrinkWrap: true,
            itemCount: items.length,
            separatorBuilder: (_, __) => Divider(height: 1, color: tokens.borderSubtle),
            itemBuilder: (context, idx) {
              final item = items[idx];
              final opType = item['operation_type']?.toString() ?? 'BATCH_COLLECTION';
              final groupOrClient = item['group_name']?.toString() ?? 'Transaction';
              final colDate = item['collection_date']?.toString() ?? '';
              final statusStr = item['status']?.toString() ?? 'pending';
              final isFailed = statusStr == 'failed' || statusStr == 'quarantined';
              final isQuarantined = statusStr == 'quarantined';
              final errMsg = item['error_message']?.toString();
              final summary = _summarizePayload(item);
              final badgeColor = isQuarantined
                  ? tokens.dangerBg
                  : (isFailed ? tokens.warningBg : tokens.warningBg);
              final badgeTextColor = isQuarantined
                  ? tokens.dangerText
                  : (isFailed ? tokens.dangerText : tokens.warningText);
              final badgeLabel = isQuarantined ? 'Needs Review' : (isFailed ? 'Retrying' : 'Pending');

              return Padding(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.all(5),
                          decoration: BoxDecoration(
                            color: opType == 'WITHDRAWAL_REQUEST'
                                ? tokens.warningBg
                                : (opType == 'SINGLE_COLLECTION' ? tokens.infoBg : tokens.successBg),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Icon(
                            opType == 'WITHDRAWAL_REQUEST'
                                ? Icons.account_balance_wallet_outlined
                                : (opType == 'SINGLE_COLLECTION' ? Icons.person_outline : Icons.groups_outlined),
                            size: 16,
                            color: opType == 'WITHDRAWAL_REQUEST'
                                ? tokens.warningDot
                                : (opType == 'SINGLE_COLLECTION' ? tokens.infoDot : tokens.successDot),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                groupOrClient,
                                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: tokens.textPrimary),
                                overflow: TextOverflow.ellipsis,
                              ),
                              Text(
                                '$colDate · ${summary.typeLabel}${summary.amountDetail.isNotEmpty ? ' · ${summary.amountDetail}' : ''}',
                                style: TextStyle(fontSize: 10.5, color: tokens.textMuted),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                          decoration: BoxDecoration(color: badgeColor, borderRadius: BorderRadius.circular(4)),
                          child: Text(
                            badgeLabel,
                            style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700, color: badgeTextColor),
                          ),
                        ),
                      ],
                    ),
                    if (isFailed && errMsg != null && errMsg.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(7),
                        decoration: BoxDecoration(
                          color: tokens.dangerBg,
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(color: tokens.dangerBorder),
                        ),
                        child: Text(
                          errMsg,
                          style: TextStyle(fontSize: 10.5, color: tokens.dangerText, height: 1.3),
                        ),
                      ),
                    ],
                    if (isFailed) ...[
                      const SizedBox(height: 6),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.end,
                        children: [
                          if (isQuarantined)
                            TextButton.icon(
                              onPressed: _isSyncing
                                  ? null
                                  : () async {
                                      final bId = item['id'] as int?;
                                      if (bId == null) return;
                                      setState(() {
                                        _isSyncing = true;
                                        _statusMsg = 'Retrying batch #$bId...';
                                      });
                                      final res = await syncMgr.retryQuarantinedBatch(bId, syncNow: isOnline);
                                      _invalidateAfterOutboxChange();
                                      if (mounted) {
                                        setState(() {
                                          _isSyncing = false;
                                          if (res != null) {
                                            _isSuccess = res.success;
                                            _statusMsg = res.message;
                                          } else {
                                            _isSuccess = true;
                                            _statusMsg = 'Batch #$bId returned to pending sync queue.';
                                          }
                                        });
                                      }
                                    },
                              style: TextButton.styleFrom(
                                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                                minimumSize: const Size(0, 26),
                              ),
                              icon: Icon(Icons.refresh, size: 14, color: tokens.brandPrimary),
                              label: Text(
                                isOnline ? 'Retry Now' : 'Queue Retry',
                                style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: tokens.brandPrimary),
                              ),
                            ),
                          const SizedBox(width: 6),
                          TextButton.icon(
                            onPressed: _isSyncing
                                ? null
                                : () async {
                                    final bId = item['id'] as int?;
                                    if (bId == null) return;
                                    final confirmed = await _confirmDiscard(context, groupOrClient, isQuarantined);
                                    if (!confirmed) return;
                                    await syncMgr.discardOutboxBatch(bId);
                                    _invalidateAfterOutboxChange();
                                    if (mounted) {
                                      setState(() {
                                        _statusMsg = 'Batch #$bId discarded from outbox.';
                                        _isSuccess = true;
                                      });
                                    }
                                  },
                            style: TextButton.styleFrom(
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                              minimumSize: const Size(0, 26),
                            ),
                            icon: Icon(Icons.delete_outline, size: 14, color: tokens.dangerText),
                            label: Text(
                              'Discard',
                              style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: tokens.dangerText),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              );
            },
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final pendingCount = ref.watch(pendingOutboxCountProvider);
    final quarantinedCount = ref.watch(quarantinedOutboxCountProvider);
    final isOnline = ref.watch(isOnlineProvider);
    final syncMgr = ref.read(offlineSyncManagerProvider);
    final tokens = IcareSurfaceTokens.of(context);

    return AlertDialog(
      backgroundColor: tokens.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: tokens.borderSubtle),
      ),
      titlePadding: const EdgeInsets.fromLTRB(20, 20, 20, 10),
      contentPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
      actionsPadding: const EdgeInsets.fromLTRB(20, 10, 20, 16),
      title: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: tokens.warningBg,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: tokens.warningBorder),
            ),
            child: Icon(Icons.cloud_sync, color: tokens.warningDot, size: 22),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'OFFLINE OUTBOX SYNC',
                  style: TextStyle(fontSize: 14, fontWeight: FontWeight.w800, color: tokens.textPrimary),
                ),
                Text(
                  'Post queued collections to the central ledger',
                  style: TextStyle(fontSize: 11, color: tokens.textMuted),
                ),
              ],
            ),
          ),
        ],
      ),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
            InkWell(
              onTap: () {
                ref.read(isOnlineProvider.notifier).refresh();
              },
              borderRadius: BorderRadius.circular(8),
              child: Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: tokens.surfaceSubtle,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: tokens.borderSubtle),
                ),
                child: Row(
                  children: [
                    Icon(
                      isOnline ? Icons.wifi : Icons.wifi_off,
                      size: 18,
                      color: isOnline ? tokens.successDot : tokens.dangerDot,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        isOnline ? 'Network Connection: Verified Online' : 'Network Connection: Offline (Tap to Check)',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: isOnline ? tokens.successText : tokens.dangerText,
                        ),
                      ),
                    ),
                    Icon(
                      Icons.refresh,
                      size: 16,
                      color: isOnline ? tokens.successText : tokens.dangerText,
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),
            Text(
              'Pending transactions on device: $pendingCount',
              style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold, color: tokens.textPrimary),
            ),
            const SizedBox(height: 4),
            Text(
              'Queued transactions will post securely to primary vault cash and the central financial ledger.',
              style: TextStyle(fontSize: 11.5, color: tokens.textMuted),
            ),
            if (pendingCount > 0) ...[
              const SizedBox(height: 10),
              _buildOutboxListSection(
                future: ref.read(offlineDatabaseServiceProvider).getPendingOutboxBatches(),
                isQuarantinedSection: false,
                isOnline: isOnline,
                syncMgr: syncMgr,
                tokens: tokens,
              ),
            ],
            if (quarantinedCount > 0) ...[
              const SizedBox(height: 14),
              Row(
                children: [
                  Icon(Icons.warning_amber_rounded, size: 16, color: tokens.dangerText),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      'Rejected / Needs Review: $quarantinedCount item(s)',
                      style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: tokens.dangerText),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                'These records were rejected by the server and were preserved on this device so no field entry is lost. Review the rejection reason before retrying or discarding.',
                style: TextStyle(fontSize: 11.5, color: tokens.textMuted),
              ),
              const SizedBox(height: 8),
              _buildOutboxListSection(
                future: ref.read(offlineDatabaseServiceProvider).getQuarantinedOutboxBatches(),
                isQuarantinedSection: true,
                isOnline: isOnline,
                syncMgr: syncMgr,
                tokens: tokens,
              ),
            ],
            if (_statusMsg != null &&
                !(pendingCount == 0 &&
                    !_isSyncing &&
                    !syncMgr.isSyncing &&
                    _statusMsg!.toLowerCase().contains('already in progress'))) ...[
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: _isSuccess ? tokens.successBg : tokens.dangerBg,
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(
                    color: _isSuccess ? tokens.successBorder : tokens.dangerBorder,
                  ),
                ),
                child: Text(
                  _statusMsg!,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: _isSuccess ? tokens.successText : tokens.dangerText,
                  ),
                ),
              ),
            ],
            if (_isSyncing) ...[
              const SizedBox(height: 16),
              Center(
                child: SizedBox(
                  width: 24,
                  height: 24,
                  child: CircularProgressIndicator(strokeWidth: 2, color: tokens.brandPrimary),
                ),
              ),
            ],
          ],
          ),
        ),
      ),
      actions: [
        if (pendingCount > 0)
          TextButton.icon(
            onPressed: _isSyncing
                ? null
                : () async {
                    final cleared = await syncMgr.clearAllFailedBatches();
                    if (cleared > 0) _invalidateAfterOutboxChange();
                    if (mounted) {
                      setState(() {
                        _statusMsg = cleared > 0 ? 'Cleared $cleared failed transaction(s).' : 'No failed transactions to clear.';
                        _isSuccess = true;
                      });
                    }
                  },
            icon: Icon(Icons.delete_sweep_outlined, size: 16, color: tokens.dangerText),
            label: Text('Clear Failed', style: TextStyle(color: tokens.dangerText, fontWeight: FontWeight.w700, fontSize: 12)),
          ),
        if (quarantinedCount > 0)
          TextButton.icon(
            onPressed: _isSyncing
                ? null
                : () async {
                    final confirmed = await _confirmDiscard(context, '$quarantinedCount rejected item(s)', true);
                    if (!confirmed) return;
                    final cleared = await syncMgr.clearAllQuarantinedBatches();
                    if (cleared > 0) _invalidateAfterOutboxChange();
                    if (mounted) {
                      setState(() {
                        _statusMsg = cleared > 0 ? 'Cleared $cleared rejected transaction(s).' : 'No rejected items to clear.';
                        _isSuccess = true;
                      });
                    }
                  },
            icon: Icon(Icons.delete_forever_outlined, size: 16, color: tokens.dangerText),
            label: Text('Clear Review', style: TextStyle(color: tokens.dangerText, fontWeight: FontWeight.w700, fontSize: 12)),
          ),
        TextButton(
          onPressed: _isSyncing ? null : () => Navigator.of(context).pop(),
          child: Text('Close', style: TextStyle(color: tokens.textMuted, fontWeight: FontWeight.w600)),
        ),
        ElevatedButton.icon(
          onPressed: (!isOnline || _isSyncing || pendingCount == 0)
              ? null
              : () async {
                  setState(() {
                    _isSyncing = true;
                    _statusMsg = 'Syncing batches to central ledger...';
                  });
                  final res = await syncMgr.syncOutbox();
                  if (res.syncedCount > 0 || res.failedCount > 0) {
                    _invalidateAfterOutboxChange();
                  }
                  if (mounted) {
                    setState(() {
                      _isSyncing = false;
                      _isSuccess = res.success;
                      _statusMsg = res.message;
                    });
                  }
                },
          style: ElevatedButton.styleFrom(
            backgroundColor: tokens.brandPrimary,
            foregroundColor: Colors.white,
            disabledBackgroundColor: tokens.borderStrong,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          ),
          icon: const Icon(Icons.cloud_upload_outlined, size: 16),
          label: const Text('Sync Now', style: TextStyle(fontWeight: FontWeight.bold)),
        ),
      ],
    );
  }
}

class _ScrollAwareMobileShell extends StatefulWidget {
  final bool enabled;
  final Widget Function(BuildContext context, bool isScrolled) builder;

  const _ScrollAwareMobileShell({
    required this.enabled,
    required this.builder,
  });

  @override
  State<_ScrollAwareMobileShell> createState() => _ScrollAwareMobileShellState();
}

class _ScrollAwareMobileShellState extends State<_ScrollAwareMobileShell> {
  bool _isScrolled = false;

  @override
  void didUpdateWidget(covariant _ScrollAwareMobileShell oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.enabled && _isScrolled) {
      _isScrolled = false;
    }
  }

  bool _handleScroll(ScrollNotification notification) {
    if (!widget.enabled) return false;
    if (notification.depth != 0 || notification.metrics.axis != Axis.vertical) {
      return false;
    }
    if (notification is! ScrollUpdateNotification &&
        notification is! ScrollEndNotification &&
        notification is! OverscrollNotification) {
      return false;
    }
    final scrolled = notification.metrics.pixels > 2.0;
    if (scrolled != _isScrolled) {
      setState(() => _isScrolled = scrolled);
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.enabled) {
      return widget.builder(context, false);
    }
    return NotificationListener<ScrollNotification>(
      onNotification: _handleScroll,
      child: widget.builder(context, _isScrolled),
    );
  }
}

