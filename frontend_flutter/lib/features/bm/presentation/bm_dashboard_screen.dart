import 'dart:async';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import '../../../../core/errors/app_error_formatter.dart';
import '../../../../core/utils/currency_formatter.dart';
import '../../../core/utils/par_health_utils.dart';
import '../../../core/theme/icare_spacing.dart';
import '../../../core/theme/icare_theme_tokens.dart';
import '../../../core/theme/icare_typography.dart';
import '../../../core/widgets/icare_skeleton_loader.dart';
import '../../../core/offline/connectivity_service.dart';
import '../../../core/offline/offline_database_service.dart';
import '../../../core/auth/auth_controller.dart';
import '../data/datasources/bm_api_service.dart';
import '../data/models/bm_dashboard_models.dart';
import '../../shared/presentation/co_app_scaffold.dart';
import 'master_cashbook_screen.dart';
import '../../co/presentation/withdrawal_operations_screen.dart';
import 'package:frontend_flutter/core/theme/icare_motion.dart';
import '../../../core/widgets/icare_card.dart';
import '../../../core/widgets/icare_data_table.dart';
import '../../../core/widgets/icare_fintech_mobile_widgets.dart';
import '../../../core/widgets/icare_grouped_list_card.dart';
import '../../../core/widgets/icare_metric_card.dart';
import '../../../core/widgets/icare_sheet_container.dart';
import '../../../core/widgets/icare_status_badge.dart';
import '../../shared/presentation/widgets/client_dossier_eligibility_sheet.dart';

TextStyle bmTabularStyle({
  double fontSize = 13,
  FontWeight fontWeight = FontWeight.w600,
  Color? color,
  double? letterSpacing,
}) {
  return TextStyle(
    fontSize: fontSize,
    fontWeight: fontWeight,
    color: color,
    letterSpacing: letterSpacing,
    fontFeatures: const [FontFeature.tabularFigures()],
  );
}

String _formatShortBmDate(String rawDate) {
  final parsed = DateTime.tryParse(rawDate.trim());
  if (parsed != null) {
    return DateFormat('EEE, d MMM').format(parsed);
  }
  return rawDate;
}

final bmDashboardDataProvider = FutureProvider.autoDispose<BmDashboardDataModel>((ref) async {
  ref.watch(authSessionScopeProvider);
  // Retain data in memory for 60 seconds after unmount to prevent tab-switching refetches
  final link = ref.keepAlive();
  final timer = Timer(const Duration(seconds: 60), () {
    link.close();
  });
  ref.onDispose(() => timer.cancel());

  final api = ref.watch(bmApiServiceProvider);
  final isOnline = ref.watch(isOnlineProvider);
  final dbService = ref.watch(offlineDatabaseServiceProvider);
  final todayIso = DateFormat('yyyy-MM-dd').format(DateTime.now());

  if (!isOnline) {
    final cached = await dbService.getCachedDashboardData(role: 'bm');
    if (cached != null) {
      final cachedDate = (cached['business_date'] ?? '').toString().trim();
      if (cachedDate == todayIso) {
        return BmDashboardDataModel.fromJson(cached);
      }
    }
  }

  try {
    final raw = await api.getBmDashboardDataRaw();
    dbService.cacheDashboardData(raw, role: 'bm').ignore();
    return BmDashboardDataModel.fromJson(raw);
  } catch (err) {
    final cached = await dbService.getCachedDashboardData(role: 'bm');
    if (cached != null) {
      return BmDashboardDataModel.fromJson(cached);
    }
    rethrow;
  }
});

class BmDashboardScreen extends ConsumerStatefulWidget {
  const BmDashboardScreen({super.key});

  @override
  ConsumerState<BmDashboardScreen> createState() => _BmDashboardScreenState();
}

class _BmDashboardScreenState extends ConsumerState<BmDashboardScreen> {
  String? _flashMessage;
  bool _isProcessing = false;
  bool _unclosedBannerExpanded = false;
  bool _hideBalances = false;

  String _bmMonogram(String raw) {
    final parts = raw.trim().split(RegExp(r'\s+')).where((p) => p.isNotEmpty).toList();
    if (parts.isEmpty) return 'B';
    if (parts.length == 1) {
      return parts[0].length >= 2
          ? parts[0].substring(0, 2).toUpperCase()
          : parts[0][0].toUpperCase();
    }
    return '${parts[0][0]}${parts[1][0]}'.toUpperCase();
  }

  // Approvals Hub Tab State
  String _activeApprovalTab = 'Withdrawals';

  // Mobile Dashboard Navigation ('Approvals', 'Overview', 'Officers', 'All')
  String _mobileSectionTab = 'Approvals';
  String? _expandedOfficer;

  // Approvals Pagination
  int _loanPage = 1;
  int _wrPage = 1;
  int _corrPage = 1;
  static const int _approvalPageSize = 5;
  int _getPageSize(bool isMobile) => isMobile ? 3 : _approvalPageSize;

  // Filters for Loan Disbursements
  String _loanOfficerFilter = 'All Officers';
  String _loanProductFilter = 'All Products';
  final _loanSearchCtrl = TextEditingController();
  DateTime _batchLoanDate = DateTime.now();
  final Set<String> _selectedLoanIds = {};
  final Map<String, DateTime> _loanDatesMap = {};

  // Filters for Withdrawals
  String _wrOfficerFilter = 'All Officers';
  String _wrTypeFilter = 'All Types';
  final _wrSearchCtrl = TextEditingController();
  DateTime _batchWrDate = DateTime.now();
  final Set<String> _selectedWrIds = {};
  final Map<String, DateTime> _wrDatesMap = {};

  // Filters for Error Corrections
  String _corrOfficerFilter = 'All Officers';
  String _corrTypeFilter = 'All Types';
  final _corrSearchCtrl = TextEditingController();
  final Set<String> _selectedCorrIds = {};

  @override
  void dispose() {
    _loanSearchCtrl.dispose();
    _wrSearchCtrl.dispose();
    _corrSearchCtrl.dispose();
    super.dispose();
  }

  void _showFlash(String msg) {
    setState(() {
      _flashMessage = msg;
    });
  }

  void _clearFlash() {
    setState(() {
      _flashMessage = null;
    });
  }

  void _invalidateAllCashbookAndDashboardProviders() {
    ref.invalidate(bmDashboardDataProvider);
    ref.invalidate(masterDailyCashbookProvider);
    ref.invalidate(coAggregationProvider);
    ref.invalidate(monthlyLedgerProvider);
    ref.invalidate(dailyWithdrawalsProvider);
    ref.invalidate(pendingApprovalsProvider);
  }

  @override
  Widget build(BuildContext context) {
    final dashboardAsync = ref.watch(bmDashboardDataProvider);
    final isOnline = ref.watch(isOnlineProvider);
    final tokens = IcareSurfaceTokens.of(context);

    return dashboardAsync.when(
      loading: () => const IcareDashboardSkeleton(),
      error: (err, stack) {
        final isConnectionError = !isOnline ||
            (err is DioException &&
                (err.type == DioExceptionType.connectionError ||
                    err.type == DioExceptionType.connectionTimeout ||
                    err.type == DioExceptionType.sendTimeout ||
                    err.type == DioExceptionType.receiveTimeout ||
                    err.type == DioExceptionType.unknown));
        final errDetails = AppErrorDetails.from(err);

        return Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 480),
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: IcareCard(
                padding: const EdgeInsets.all(24),
                topAccentColor: isConnectionError ? tokens.warningDot : tokens.dangerDot,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      isConnectionError ? Icons.cloud_off : Icons.error_outline,
                      color: isConnectionError ? tokens.warningDot : tokens.dangerDot,
                      size: 44,
                    ),
                    const SizedBox(height: 14),
                    Text(
                      isConnectionError
                          ? 'Offline Mode — No Local Cache Available'
                          : errDetails.title,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w800,
                        color: isConnectionError ? tokens.warningText : tokens.dangerText,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      isConnectionError
                          ? 'You are currently working offline, but no cached BM dashboard was found on this device. Please connect to the internet once to load current branch operations.'
                          : errDetails.message,
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 13, color: tokens.textSecondary),
                    ),
                    if (!isConnectionError && errDetails.action.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Text(
                        errDetails.action,
                        textAlign: TextAlign.center,
                        style: TextStyle(fontSize: 12, color: tokens.textMuted),
                      ),
                    ],
                    const SizedBox(height: 16),
                    ElevatedButton.icon(
                      onPressed: _invalidateAllCashbookAndDashboardProviders,
                      icon: const Icon(Icons.refresh, size: 16),
                      label: const Text('Retry', style: TextStyle(fontWeight: FontWeight.w700)),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: isConnectionError ? tokens.warningText : tokens.brandPrimaryDark,
                        foregroundColor: Colors.white,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
      data: (data) {
        return LayoutBuilder(
          builder: (context, constraints) {
            final isMobile = IcareSpacing.isMobile(context);
            return Column(
              children: [
                if (!isOnline)
                  Container(
                    width: double.infinity,
                    margin: const EdgeInsets.only(bottom: 12),
                    padding: EdgeInsets.symmetric(horizontal: 12, vertical: isMobile ? 8 : 8),
                    decoration: BoxDecoration(
                      color: tokens.warningBg,
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(color: tokens.warningBorder),
                    ),
                    child: Row(
                      children: [
                        Icon(Icons.cloud_off, size: 16, color: tokens.warningDot),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            isMobile
                                ? 'Offline mode · Cached overview only'
                                : 'Offline Mode Active — Displaying locally cached branch overview and approvals queue. New financial authorizations require an active server connection.',
                            style: TextStyle(color: tokens.warningText, fontSize: 11.5, fontWeight: FontWeight.w600),
                          ),
                        ),
                      ],
                    ),
                  ),
                _buildDashboardContent(data, isMobile),
              ],
            );
          },
        );
      },
    );
  }

  Widget _buildDashboardContent(BmDashboardDataModel data, bool isMobile) {
    final tokens = IcareSurfaceTokens.of(context);
    final hasLoans = data.pendingLoans.isNotEmpty;
    final hasWrs = data.pendingWithdrawals.isNotEmpty;
    final hasCorrs = data.pendingCorrections.isNotEmpty;
    final hasApprovals = hasLoans || hasWrs || hasCorrs;

    // Auto-select valid tab if current active tab has 0 items
    if (hasApprovals) {
      if (_activeApprovalTab == 'Loan Disbursements' && !hasLoans) {
        if (hasWrs) {
          _activeApprovalTab = 'Withdrawals';
        } else if (hasCorrs) {
          _activeApprovalTab = 'Error Corrections';
        }
      } else if (_activeApprovalTab == 'Withdrawals' && !hasWrs) {
        if (hasLoans) {
          _activeApprovalTab = 'Loan Disbursements';
        } else if (hasCorrs) {
          _activeApprovalTab = 'Error Corrections';
        }
      } else if (_activeApprovalTab == 'Error Corrections' && !hasCorrs) {
        if (hasLoans) {
          _activeApprovalTab = 'Loan Disbursements';
        } else if (hasWrs) {
          _activeApprovalTab = 'Withdrawals';
        }
      }
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
          // 1. Header: Title, Subtitle & Audit Center (desktop/tablet only; mobile leads with Hero Card)
          if (!isMobile) ...[
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                  child: Text(
                    'Performance & Risk Dashboard',
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 24, fontWeight: FontWeight.w800, color: tokens.textPrimary),
                  ),
                ),
                const SizedBox(width: 12),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      icon: Icon(Icons.refresh, size: 20, color: tokens.textSecondary),
                      tooltip: 'Refresh Dashboard',
                      onPressed: _invalidateAllCashbookAndDashboardProviders,
                    ),
                    const SizedBox(width: 8),
                    OutlinedButton.icon(
                      onPressed: () {
                        ref.read(activeCoPageProvider.notifier).state = 'Audit Ledger';
                      },
                      icon: Icon(Icons.shield_outlined, size: 16, color: tokens.textSecondary),
                      label: Text('Audit Center', style: TextStyle(color: tokens.textSecondary, fontWeight: FontWeight.w600)),
                      style: OutlinedButton.styleFrom(
                        side: BorderSide(color: tokens.borderStrong),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                      ),
                    ),
                  ],
                ),
              ],
            ),
            const SizedBox(height: 8),

            // Subtitle & Caption (app.py L2561-2562)
            Text(
              'Branch Manager Dashboard — ${data.branchName} Branch',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700, color: tokens.textPrimary),
            ),
            const SizedBox(height: 4),
            Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 10,
              runSpacing: 4,
              children: [
                Text(
                  'Branch Daily Operations, Officer Status, & Approvals',
                  style: TextStyle(fontSize: 13, color: tokens.textMuted),
                ),
                if (data.businessDate.isNotEmpty)
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                    decoration: BoxDecoration(
                      color: tokens.surfaceHover,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: tokens.borderStrong),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.event_outlined, size: 12, color: tokens.textSecondary),
                        const SizedBox(width: 4),
                        Flexible(
                          child: Text(
                            'Operations Date: ${data.meetingDay}, ${data.businessDate}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: tokens.textPrimary),
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 16),
          ],

          // Flash Message Banner
          if (_flashMessage != null) ...[
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              decoration: BoxDecoration(
                color: tokens.successBg,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: tokens.successBorder),
              ),
              child: Row(
                children: [
                  Icon(Icons.check_circle_outline, color: tokens.successDot, size: 20),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      _flashMessage!,
                      style: TextStyle(color: tokens.successText, fontWeight: FontWeight.w600, fontSize: 13.5),
                    ),
                  ),
                  IconButton(
                    icon: Icon(Icons.close, size: 16, color: tokens.successDot),
                    onPressed: _clearFlash,
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),
          ],

          // Branch Closure Banner
          if (data.isClosed) ...[
            Container(
              width: double.infinity,
              padding: isMobile
                  ? const EdgeInsets.symmetric(horizontal: 12, vertical: 8)
                  : const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              decoration: BoxDecoration(
                color: tokens.warningBg,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: tokens.warningBorder),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Icon(Icons.warning_amber_rounded, color: tokens.warningDot, size: isMobile ? 16 : 20),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      isMobile
                          ? 'Branch closed · ${data.closureReason}'
                          : 'Branch Closed / Holiday (${data.closureReason}): All field collections and group meetings are suspended for ${data.branchName} Branch today.',
                      maxLines: isMobile ? 1 : null,
                      overflow: isMobile ? TextOverflow.ellipsis : null,
                      style: TextStyle(color: tokens.warningText, fontSize: isMobile ? 12 : 13, fontWeight: FontWeight.w600),
                    ),
                  ),
                ],
              ),
            ),
            SizedBox(height: isMobile ? 10 : 16),
          ],

          // Pending Prior-Day EOD Close Alert Banner
          if (data.unclosedPreviousDates.isNotEmpty) ...[
            _buildUnclosedPriorDaysBanner(data, isMobile),
            const SizedBox(height: 16),
          ],

          // 1.5 Hero Vault & Operations Command Card
          _buildHeroCard(data, isMobile),
          SizedBox(height: isMobile ? 14 : 18),

          // Section Rendering: Mobile Tabs vs Desktop Full View
          if (isMobile) ...[
            IcareQuickActionDock(
              items: [
                IcareQuickActionItem(
                  key: const Key('bm_dock_approvals'),
                  icon: Icons.fact_check_outlined,
                  label: 'Approvals',
                  iconBg: tokens.brandSoftBg,
                  iconColor: tokens.brandPrimary,
                  badgeCount: data.pendingLoans.length +
                      data.pendingWithdrawals.length +
                      data.pendingCorrections.length,
                  onTap: () => setState(() => _mobileSectionTab = 'Approvals'),
                ),
                IcareQuickActionItem(
                  key: const Key('bm_dock_cashbook'),
                  icon: Icons.menu_book_outlined,
                  label: 'Cashbook',
                  iconBg: tokens.warningBg,
                  iconColor: tokens.warningText,
                  onTap: () =>
                      ref.read(activeCoPageProvider.notifier).state = 'Master Cashbook',
                ),
                IcareQuickActionItem(
                  key: const Key('bm_dock_stock'),
                  icon: Icons.inventory_2_outlined,
                  label: 'Stock',
                  iconBg: tokens.infoBg,
                  iconColor: tokens.infoText,
                  onTap: () =>
                      ref.read(activeCoPageProvider.notifier).state = 'Stock Inventory',
                ),
                IcareQuickActionItem(
                  key: const Key('bm_dock_reports'),
                  icon: Icons.bar_chart_rounded,
                  label: 'Reports',
                  iconBg: tokens.successBg,
                  iconColor: tokens.successText,
                  onTap: () =>
                      ref.read(activeCoPageProvider.notifier).state = 'Reports & Export',
                ),
              ],
            ),
            const SizedBox(height: 14),
            _buildMobileSectionSwitcher(
              totalApprovals: (data.pendingLoans.length + data.pendingWithdrawals.length + data.pendingCorrections.length),
              totalOfficers: data.officerCollectionStatus.length,
              hasApprovals: hasApprovals,
            ),
            if (_mobileSectionTab == 'Approvals' || _mobileSectionTab == 'All') ...[
              _buildApprovalsHub(data, hasLoans, hasWrs, hasCorrs, isMobile),
              const SizedBox(height: 16),
            ],
            if (_mobileSectionTab == 'Overview' || _mobileSectionTab == 'All') ...[
              _buildBranchSummary(data.branchSummary),
              const SizedBox(height: 14),
              _buildBranchCashPosition(data.branchCashPosition),
              const SizedBox(height: 16),
            ],
            if (_mobileSectionTab == 'Officers' || _mobileSectionTab == 'All') ...[
              _buildOfficerCollectionStatus(data.officerCollectionStatus, isMobile),
              const SizedBox(height: 16),
            ],
          ] else ...[
            // 2. Branch Approvals Hub (Always visible with live tabs)
            _buildApprovalsHub(data, hasLoans, hasWrs, hasCorrs, isMobile),
            const SizedBox(height: 24),

            // 3. Section A: Branch Summary
            _buildBranchSummary(data.branchSummary),
            const SizedBox(height: 20),

            // 4. Section B: Officer Collection Status Grid
            _buildOfficerCollectionStatus(data.officerCollectionStatus, isMobile),
            const SizedBox(height: 24),

            // 5. Section C: Branch Cash Position (Master Cashbook)
            _buildBranchCashPosition(data.branchCashPosition),
            const SizedBox(height: 32),
          ],
        ],
      );
  }

  Widget _buildUnclosedPriorDaysBanner(BmDashboardDataModel data, bool isMobile) {
    final tokens = IcareSurfaceTokens.of(context);
    final count = data.unclosedPreviousDates.length;
    if (isMobile) {
      return Container(
        width: double.infinity,
        decoration: BoxDecoration(
          color: tokens.warningBg,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: tokens.warningBorder),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            InkWell(
              onTap: () => setState(() => _unclosedBannerExpanded = !_unclosedBannerExpanded),
              borderRadius: BorderRadius.circular(10),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                child: Row(
                  children: [
                    Icon(Icons.history_toggle_off_rounded, color: tokens.warningDot, size: 18),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        '$count unclosed ${count == 1 ? 'day' : 'days'} · Tap to close',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: tokens.warningText,
                          fontSize: 12.5,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                    Icon(
                      _unclosedBannerExpanded ? Icons.expand_less_rounded : Icons.expand_more_rounded,
                      size: 20,
                      color: tokens.warningText,
                    ),
                  ],
                ),
              ),
            ),
            if (_unclosedBannerExpanded) ...[
              Divider(height: 1, color: tokens.warningBorder),
              Padding(
                padding: const EdgeInsets.all(10),
                child: Column(
                  children: data.unclosedPreviousDates.map((item) {
                    final parsed = DateTime.tryParse(item.date);
                    final dateLabel = parsed != null ? DateFormat('EEE, d MMM').format(parsed) : item.date;
                    return Container(
                      margin: const EdgeInsets.only(bottom: 6),
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                      decoration: BoxDecoration(
                        color: tokens.surface,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: tokens.warningBorder),
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  dateLabel,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: tokens.textPrimary),
                                ),
                                Text(
                                  CurrencyFormatter.format(item.closingBalance),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: bmTabularStyle(fontSize: 11.5, color: tokens.textSecondary),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 8),
                          OutlinedButton(
                            onPressed: () {
                              if (parsed != null) {
                                ref.read(masterCashbookTargetDateProvider.notifier).state = parsed;
                              }
                              ref.read(activeCoPageProvider.notifier).state = 'Master Cashbook';
                            },
                            style: OutlinedButton.styleFrom(
                              side: BorderSide(color: tokens.isDark ? tokens.brandPrimary : tokens.brandPrimaryDark),
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                              minimumSize: const Size(0, 36),
                            ),
                            child: Text(
                              'Review & Close',
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w700,
                                color: tokens.isDark ? tokens.brandPrimary : tokens.brandPrimaryDark,
                              ),
                            ),
                          ),
                        ],
                      ),
                    );
                  }).toList(),
                ),
              ),
            ],
          ],
        ),
      );
    }

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: tokens.warningBg,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: tokens.warningBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.history_toggle_off_rounded, color: tokens.warningDot, size: 20),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Pending Prior-Day Close ($count ${count == 1 ? 'Day' : 'Days'})',
                      style: TextStyle(
                        color: tokens.warningText,
                        fontSize: 13.5,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      'Today\'s branch operations are active on ${data.businessDate}, while prior working ${count == 1 ? 'day still requires' : 'days still require'} End-of-Day close.',
                      style: TextStyle(
                        color: tokens.warningText,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: data.unclosedPreviousDates.map((item) {
              final parsed = DateTime.tryParse(item.date);
              final dateLabel = parsed != null ? DateFormat('EEE, dd MMM yyyy').format(parsed) : item.date;
              return Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                decoration: BoxDecoration(
                  color: tokens.surface,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: tokens.warningBorder),
                ),
                child: Wrap(
                  spacing: 10,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          dateLabel,
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w700,
                            color: tokens.textPrimary,
                          ),
                        ),
                        Text(
                          'Closing Cash: ${CurrencyFormatter.format(item.closingBalance)}',
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                            color: tokens.textSecondary,
                          ),
                        ),
                      ],
                    ),
                    OutlinedButton.icon(
                      onPressed: () {
                        if (parsed != null) {
                          ref.read(masterCashbookTargetDateProvider.notifier).state = parsed;
                        }
                        ref.read(activeCoPageProvider.notifier).state = 'Master Cashbook';
                      },
                      icon: Icon(Icons.arrow_forward_rounded, size: 14, color: tokens.isDark ? tokens.brandPrimary : tokens.brandPrimaryDark),
                      label: Text(
                        'Review & Close',
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w700,
                          color: tokens.isDark ? tokens.brandPrimary : tokens.brandPrimaryDark,
                        ),
                      ),
                      style: OutlinedButton.styleFrom(
                        side: BorderSide(color: tokens.isDark ? tokens.brandPrimary : tokens.brandPrimaryDark),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                        minimumSize: const Size(0, 32),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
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

  // ==========================================
  // MOBILE SECTION SWITCHER
  // ==========================================
  Widget _buildMobileSectionSwitcher({
    required int totalApprovals,
    required int totalOfficers,
    required bool hasApprovals,
  }) {
    final tokens = IcareSurfaceTokens.of(context);
    final sections = [
      {'key': 'Approvals', 'label': 'Approvals', 'count': totalApprovals, 'icon': Icons.approval_outlined},
      {'key': 'Overview', 'label': 'KPI', 'count': null, 'icon': Icons.account_balance_wallet_outlined},
      {'key': 'Officers', 'label': 'Officers', 'count': totalOfficers, 'icon': Icons.badge_outlined},
      {'key': 'All', 'label': 'All', 'count': null, 'icon': Icons.view_agenda_outlined},
    ];

    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: tokens.surfaceHover,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: tokens.borderSubtle),
      ),
      child: Row(
        children: sections.map((s) {
          final isSel = _mobileSectionTab == s['key'];
          final count = s['count'] as int?;
          final icon = s['icon'] as IconData;

          return Expanded(
            child: InkWell(
              onTap: () => setState(() => _mobileSectionTab = s['key'] as String),
              borderRadius: BorderRadius.circular(8),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 150),
                padding: const EdgeInsets.symmetric(vertical: 8),
                decoration: BoxDecoration(
                  color: isSel ? tokens.surface : Colors.transparent,
                  borderRadius: BorderRadius.circular(8),
                  boxShadow: (isSel && !tokens.isDark)
                      ? const [BoxShadow(color: Color(0x0C000000), blurRadius: 4, offset: Offset(0, 1))]
                      : null,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          icon,
                          size: 14,
                          color: isSel ? tokens.brandPrimary : tokens.textMuted,
                        ),
                        if (count != null && count > 0) ...[
                          const SizedBox(width: 4),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                            decoration: BoxDecoration(
                              color: isSel ? tokens.brandPrimaryDark : tokens.surfaceElevated,
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Text(
                              '$count',
                              style: TextStyle(
                                fontSize: 9.5,
                                fontWeight: FontWeight.w700,
                                color: isSel ? Colors.white : tokens.textSecondary,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 3),
                    Text(
                      s['label'] as String,
                      style: TextStyle(
                        fontSize: 10.5,
                        fontWeight: isSel ? FontWeight.w700 : FontWeight.w500,
                        color: isSel ? tokens.textPrimary : tokens.textMuted,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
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

  // ==========================================
  // HERO VAULT & OPERATIONS COMMAND CARD
  // ==========================================
  Widget _buildHeroCard(BmDashboardDataModel data, bool isMobile) {
    final tokens = IcareSurfaceTokens.of(context);
    final closingCash = data.branchCashPosition.closingBalance;
    final bankBalance = data.branchCashPosition.bankBalance;
    final isBalanced = data.branchCashPosition.status == 'Balanced';
    final collectionToday = data.branchSummary.collectionToday;
    final activeSavings = data.branchSummary.activeSavings;
    final shortDate = _formatShortBmDate(data.businessDate);

    if (isMobile) {
      return Container(
        width: double.infinity,
        decoration: BoxDecoration(
          gradient: LinearGradient(
            colors: tokens.heroGradientColors,
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ),
          borderRadius: IcareSpacing.roundedHeroMobile,
          border: Border.all(color: tokens.heroBorderColor),
          boxShadow: [
            BoxShadow(
              color: tokens.heroShadowColor,
              blurRadius: 16,
              offset: const Offset(0, 6),
            ),
          ],
        ),
        child: ClipRRect(
          borderRadius: IcareSpacing.roundedHeroMobile,
          child: Stack(
            children: [
              Positioned.fill(
                child: IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: RadialGradient(
                        center: const Alignment(0.84, -0.78),
                        radius: 1.05,
                        colors: [
                          tokens.heroAccent.withValues(alpha: 0.16),
                          Colors.transparent,
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              Positioned(
                right: -22,
                bottom: -22,
                child: Container(
                  width: 96,
                  height: 96,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: Colors.white.withValues(alpha: 0.045),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 13, 16, 13),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // Header row: Branch · Vault + Date + Status + Privacy Toggle
                    Row(
                      children: [
                        Expanded(
                          child: Row(
                            children: [
                              Container(
                                width: 7,
                                height: 7,
                                decoration: BoxDecoration(
                                  color: isBalanced
                                      ? const Color(0xFF34D399)
                                      : const Color(0xFFFBBF24),
                                  shape: BoxShape.circle,
                                  boxShadow: [
                                    BoxShadow(
                                      color: (isBalanced
                                              ? const Color(0xFF34D399)
                                              : const Color(0xFFFBBF24))
                                          .withValues(alpha: 0.6),
                                      blurRadius: 6,
                                      spreadRadius: 1,
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 6),
                              Expanded(
                                child: Text(
                                  '${data.branchName.toUpperCase()} · VAULT',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: Colors.white.withValues(alpha: 0.85),
                                    fontSize: 10,
                                    fontWeight: FontWeight.w800,
                                    letterSpacing: 0.5,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                        if (shortDate.isNotEmpty) ...[
                          const SizedBox(width: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                            decoration: BoxDecoration(
                              color: Colors.white.withValues(alpha: 0.14),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Text(
                              shortDate,
                              maxLines: 1,
                              style: const TextStyle(
                                fontSize: 9.5,
                                fontWeight: FontWeight.w600,
                                color: Colors.white,
                              ),
                            ),
                          ),
                        ],
                        const SizedBox(width: 5),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 6.5, vertical: 2.5),
                          decoration: BoxDecoration(
                            color: isBalanced
                                ? const Color(0x2E10B981)
                                : const Color(0x2EEF4444),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: isBalanced
                                  ? const Color(0xFF34D399)
                                  : const Color(0xFFF87171),
                              width: 0.8,
                            ),
                          ),
                          child: Text(
                            isBalanced ? 'Balanced' : 'Variance',
                            style: TextStyle(
                              fontSize: 9.5,
                              fontWeight: FontWeight.w700,
                              color: isBalanced
                                  ? const Color(0xFFA7F3D0)
                                  : const Color(0xFFFECACA),
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Tooltip(
                          message: _hideBalances ? 'Show balances' : 'Hide balances',
                          child: Material(
                            color: Colors.white.withValues(alpha: 0.14),
                            shape: const CircleBorder(),
                            child: InkWell(
                              key: const Key('bm_hero_privacy_toggle'),
                              customBorder: const CircleBorder(),
                              onTap: () {
                                IcareFluidMotion.lightImpactHaptic(
                                  !IcareFluidMotion.isReduced(context),
                                );
                                setState(() => _hideBalances = !_hideBalances);
                              },
                              child: SizedBox(
                                width: 28,
                                height: 28,
                                child: Icon(
                                  _hideBalances
                                      ? Icons.visibility_off_outlined
                                      : Icons.visibility_outlined,
                                  size: 15,
                                  color: Colors.white.withValues(alpha: 0.94),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),

                    // Primary Vault Cash Hero Figure (30px ExtraBold tabular)
                    Text(
                      'VAULT CASH (PHYSICAL)',
                      style: TextStyle(
                        color: Colors.white.withValues(alpha: 0.72),
                        fontSize: 10,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 0.55,
                      ),
                    ),
                    const SizedBox(height: 2),
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerLeft,
                      child: AnimatedSwitcher(
                        duration: IcareFluidMotion.resolveDuration(
                          context,
                          const Duration(milliseconds: 160),
                        ),
                        child: Text(
                          _hideBalances
                              ? '₦ ••••••'
                              : CurrencyFormatter.format(closingCash),
                          key: ValueKey<bool>(_hideBalances),
                          style: IcareTypography.heroBalanceMobile.copyWith(
                            color: Colors.white,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 10),

                    // Inline Live Balance Strip: Branch Bank + Today Collected
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: tokens.isDark ? 0.28 : 0.20),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: Colors.white.withValues(alpha: 0.14)),
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'BRANCH BANK BALANCE',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: Colors.white.withValues(alpha: 0.70),
                                    fontSize: 9.5,
                                    fontWeight: FontWeight.w700,
                                    letterSpacing: 0.4,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                FittedBox(
                                  fit: BoxFit.scaleDown,
                                  alignment: Alignment.centerLeft,
                                  child: Text(
                                    _hideBalances
                                        ? '₦ ••••••'
                                        : CurrencyFormatter.format(bankBalance),
                                    style: bmTabularStyle(
                                      color: const Color(0xFFD1FAE5),
                                      fontSize: 14.5,
                                      fontWeight: FontWeight.w800,
                                      letterSpacing: -0.2,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          Container(
                            width: 1,
                            height: 28,
                            margin: const EdgeInsets.symmetric(horizontal: 10),
                            color: Colors.white.withValues(alpha: 0.20),
                          ),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'TODAY COLLECTED',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: Colors.white.withValues(alpha: 0.70),
                                    fontSize: 9.5,
                                    fontWeight: FontWeight.w700,
                                    letterSpacing: 0.4,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                FittedBox(
                                  fit: BoxFit.scaleDown,
                                  alignment: Alignment.centerLeft,
                                  child: Text(
                                    _hideBalances
                                        ? '₦ ••••••'
                                        : CurrencyFormatter.format(collectionToday),
                                    style: bmTabularStyle(
                                      color: Colors.white,
                                      fontSize: 14.5,
                                      fontWeight: FontWeight.w800,
                                      letterSpacing: -0.2,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 10),

                    // Utility navigation row (Master Cashbook, Audit, Refresh)
                    Row(
                      children: [
                        Expanded(
                          child: SizedBox(
                            height: 34,
                            child: OutlinedButton.icon(
                              onPressed: () {
                                ref.read(activeCoPageProvider.notifier).state = 'Master Cashbook';
                              },
                              icon: const Icon(Icons.menu_book_outlined, size: 14, color: Colors.white),
                              label: const Text(
                                'Master Cashbook',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(color: Colors.white, fontSize: 11.5, fontWeight: FontWeight.w700),
                              ),
                              style: OutlinedButton.styleFrom(
                                side: BorderSide(color: Colors.white.withValues(alpha: 0.34)),
                                backgroundColor: Colors.white.withValues(alpha: 0.14),
                                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                                padding: const EdgeInsets.symmetric(horizontal: 8),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        SizedBox(
                          height: 34,
                          child: OutlinedButton.icon(
                            onPressed: () {
                              ref.read(activeCoPageProvider.notifier).state = 'Audit Ledger';
                            },
                            icon: const Icon(Icons.shield_outlined, size: 14, color: Colors.white),
                            label: const Text(
                              'Audit',
                              maxLines: 1,
                              style: TextStyle(color: Colors.white, fontSize: 11.5, fontWeight: FontWeight.w700),
                            ),
                            style: OutlinedButton.styleFrom(
                              side: BorderSide(color: Colors.white.withValues(alpha: 0.34)),
                              backgroundColor: Colors.white.withValues(alpha: 0.10),
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                              padding: const EdgeInsets.symmetric(horizontal: 10),
                            ),
                          ),
                        ),
                        const SizedBox(width: 4),
                        SizedBox(
                          height: 34,
                          width: 34,
                          child: IconButton(
                            padding: EdgeInsets.zero,
                            tooltip: 'Refresh Dashboard',
                            onPressed: _invalidateAllCashbookAndDashboardProviders,
                            icon: Icon(Icons.refresh, size: 18, color: Colors.white.withValues(alpha: 0.9)),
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
      );
    }

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: tokens.heroGradientColors,
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: tokens.heroBorderColor),
        boxShadow: [
          BoxShadow(
            color: tokens.heroShadowColor,
            blurRadius: 12,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(
                child: Row(
                  children: [
                    Container(
                      width: 8,
                      height: 8,
                      decoration: BoxDecoration(
                        color: isBalanced ? const Color(0xFF34D399) : const Color(0xFFFBBF24),
                        shape: BoxShape.circle,
                        boxShadow: [
                          BoxShadow(
                            color: (isBalanced ? const Color(0xFF34D399) : const Color(0xFFFBBF24)).withValues(alpha: 0.6),
                            blurRadius: 6,
                            spreadRadius: 1,
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        '${data.branchName.toUpperCase()} BRANCH · VAULT POSITION',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: Colors.white.withValues(alpha: 0.85),
                          fontSize: 11,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 0.5,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 6),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                decoration: BoxDecoration(
                  color: isBalanced ? const Color(0x2E10B981) : const Color(0x2EEF4444),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: isBalanced ? const Color(0xFF34D399) : const Color(0xFFF87171),
                    width: 0.8,
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      isBalanced ? Icons.verified_user : Icons.warning_amber_rounded,
                      size: 11,
                      color: isBalanced ? const Color(0xFFA7F3D0) : const Color(0xFFFECACA),
                    ),
                    const SizedBox(width: 3),
                    Text(
                      isBalanced ? 'Vault Balanced' : 'Variance Detected',
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w700,
                        color: isBalanced ? const Color(0xFFA7F3D0) : const Color(0xFFFECACA),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 28,
            runSpacing: 10,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.end,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'VAULT CASH (PHYSICAL)',
                    style: TextStyle(
                      color: Colors.white.withValues(alpha: 0.72),
                      fontSize: 10,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.5,
                    ),
                  ),
                  const SizedBox(height: 2),
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: Text(
                      CurrencyFormatter.format(closingCash),
                      style: bmTabularStyle(
                        color: Colors.white,
                        fontSize: 27,
                        fontWeight: FontWeight.w900,
                        letterSpacing: -0.5,
                      ),
                    ),
                  ),
                ],
              ),
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'BRANCH BANK BALANCE',
                    style: TextStyle(
                      color: Colors.white.withValues(alpha: 0.72),
                      fontSize: 10,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.5,
                    ),
                  ),
                  const SizedBox(height: 2),
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: Text(
                      CurrencyFormatter.format(bankBalance),
                      style: bmTabularStyle(
                        color: const Color(0xFFD1FAE5),
                        fontSize: 23,
                        fontWeight: FontWeight.w800,
                        letterSpacing: -0.3,
                      ),
                    ),
                  ),
                ],
              ),
              OutlinedButton.icon(
                onPressed: () {
                  ref.read(activeCoPageProvider.notifier).state = 'Master Cashbook';
                },
                icon: const Icon(Icons.menu_book_outlined, size: 15, color: Colors.white),
                label: const Text(
                  'Master Cashbook',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                style: OutlinedButton.styleFrom(
                  side: BorderSide(color: Colors.white.withValues(alpha: 0.4)),
                  backgroundColor: Colors.white.withValues(alpha: 0.12),
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: Colors.white.withValues(alpha: 0.18)),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Row(
                    children: [
                      Icon(Icons.payments_outlined, size: 14, color: Colors.white.withValues(alpha: 0.82)),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          'Today: ${CurrencyFormatter.format(collectionToday)}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: bmTabularStyle(
                            color: Colors.white,
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                Container(width: 1, height: 14, color: Colors.white.withValues(alpha: 0.22)),
                const SizedBox(width: 12),
                Expanded(
                  child: Row(
                    children: [
                      Icon(Icons.savings_outlined, size: 14, color: Colors.white.withValues(alpha: 0.82)),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          'Savings: ${CurrencyFormatter.format(activeSavings)}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: bmTabularStyle(
                            color: Colors.white,
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ==========================================
  // BRANCH APPROVALS HUB
  // ==========================================
  Widget _buildApprovalsHub(BmDashboardDataModel data, bool hasLoans, bool hasWrs, bool hasCorrs, bool isMobile) {
    final tokens = IcareSurfaceTokens.of(context);
    final tabs = ['Loan Disbursements', 'Withdrawals', 'Error Corrections'];

    final tabWidgets = tabs.map((t) {
      final count = t == 'Loan Disbursements'
          ? data.pendingLoans.length
          : (t == 'Withdrawals' ? data.pendingWithdrawals.length : data.pendingCorrections.length);
      final isSel = _activeApprovalTab == t;

      if (isMobile) {
        final shortLabel = t == 'Loan Disbursements'
            ? 'Loans'
            : (t == 'Withdrawals' ? 'Withdrawals' : 'Corrections');
        return InkWell(
          onTap: () {
            IcareFluidMotion.selectionHaptic(!IcareFluidMotion.isReduced(context));
            setState(() => _activeApprovalTab = t);
          },
          borderRadius: BorderRadius.circular(20),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 8),
            decoration: BoxDecoration(
              color: isSel ? tokens.brandPrimaryDark : tokens.surfaceHover,
              borderRadius: BorderRadius.circular(20),
              border: Border.all(
                color: isSel ? tokens.brandPrimaryDark : tokens.borderSubtle,
              ),
            ),
            child: Text(
              '$shortLabel ($count)',
              style: TextStyle(
                fontSize: 12,
                fontWeight: isSel ? FontWeight.w700 : FontWeight.w600,
                color: isSel ? Colors.white : tokens.textSecondary,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
        );
      }

      return InkWell(
        onTap: () => setState(() => _activeApprovalTab = t),
        borderRadius: BorderRadius.circular(20),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          decoration: BoxDecoration(
            color: isSel ? tokens.brandPrimaryDark : tokens.surfaceHover,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: isSel ? tokens.brandPrimaryDark : tokens.borderSubtle),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                t,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: isSel ? FontWeight.w700 : FontWeight.w600,
                  color: isSel ? Colors.white : tokens.textSecondary,
                ),
              ),
              const SizedBox(width: 6),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                decoration: BoxDecoration(
                  color: isSel ? Colors.black.withValues(alpha: 0.25) : (count > 0 ? tokens.infoBg : tokens.borderSubtle),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  '$count',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w800,
                    color: isSel ? Colors.white : (count > 0 ? tokens.infoText : tokens.textMuted),
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }).toList();

    return IcareCard(
      padding: EdgeInsets.all(isMobile ? 12 : 20),
      topAccentColor: tokens.brandPrimary,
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
                      isMobile ? 'Approvals' : 'Branch Approvals Hub',
                      style: TextStyle(fontSize: isMobile ? 16 : 18, fontWeight: FontWeight.w800, color: tokens.textPrimary),
                    ),
                    if (!isMobile) ...[
                      const SizedBox(height: 2),
                      Text(
                        'Disbursement authorization, withdrawals, and error corrections.',
                        style: TextStyle(fontSize: 12.5, color: tokens.textMuted),
                      ),
                    ],
                  ],
                ),
              ),
              IconButton(
                icon: Icon(Icons.refresh, size: 18, color: tokens.textMuted),
                tooltip: 'Refresh Approvals',
                onPressed: _invalidateAllCashbookAndDashboardProviders,
              ),
            ],
          ),
          SizedBox(height: isMobile ? 10 : 16),

          // Modern Pill Tabs
          if (isMobile)
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: tabWidgets
                    .map((w) => Padding(padding: const EdgeInsets.only(right: 8), child: w))
                    .toList(),
              ),
            )
          else
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: tabWidgets,
            ),
          SizedBox(height: isMobile ? 12 : 20),
          Divider(color: tokens.borderSubtle, height: 1),
          SizedBox(height: isMobile ? 12 : 16),

          if (_activeApprovalTab == 'Loan Disbursements')
            hasLoans
                ? _buildLoanApprovalsTab(data.pendingLoans, isMobile)
                : _buildEmptyQueueCard('Loan Disbursements', Icons.payments_outlined)
          else if (_activeApprovalTab == 'Withdrawals')
            hasWrs
                ? _buildWithdrawalApprovalsTab(data.pendingWithdrawals, isMobile)
                : _buildEmptyQueueCard('Withdrawals', Icons.savings_outlined)
          else if (_activeApprovalTab == 'Error Corrections')
            hasCorrs
                ? _buildCorrectionApprovalsTab(data.pendingCorrections, isMobile)
                : _buildEmptyQueueCard('Error Corrections', Icons.build_circle_outlined),
        ],
      ),
    );
  }

  Widget _buildEmptyQueueCard(String queueName, IconData icon) {
    final tokens = IcareSurfaceTokens.of(context);
    final isMobile = IcareSpacing.isMobile(context);
    if (isMobile) {
      final shortQueue = queueName == 'Loan Disbursements'
          ? 'loans'
          : (queueName == 'Error Corrections' ? 'corrections' : 'withdrawals');
      return IcareCompactEmptyState(
        icon: icon,
        iconColor: tokens.infoText,
        iconBg: tokens.infoBg,
        title: 'No pending $shortQueue',
        action: TextButton.icon(
          onPressed: _invalidateAllCashbookAndDashboardProviders,
          icon: const Icon(Icons.refresh, size: 14),
          label: const Text('Refresh', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
        ),
      );
    }

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 32),
      decoration: BoxDecoration(
        color: tokens.surfaceSubtle,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: tokens.borderSubtle),
      ),
      child: Column(
        children: [
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: tokens.infoBg,
              shape: BoxShape.circle,
            ),
            child: Icon(icon, size: 28, color: tokens.infoText),
          ),
          const SizedBox(height: 12),
          Text(
            'No Pending $queueName',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700, color: tokens.textPrimary),
          ),
          const SizedBox(height: 4),
          Text(
            'All operational requests for $queueName in this branch have been reviewed and processed.',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 12, color: tokens.textMuted),
          ),
          const SizedBox(height: 16),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            alignment: WrapAlignment.center,
            children: [
              OutlinedButton.icon(
                onPressed: _invalidateAllCashbookAndDashboardProviders,
                icon: Icon(Icons.refresh, size: 14, color: tokens.infoText),
                label: Text('Refresh Queue', style: TextStyle(color: tokens.infoText, fontSize: 12, fontWeight: FontWeight.w600)),
                style: OutlinedButton.styleFrom(
                  side: BorderSide(color: tokens.infoBorder),
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                ),
              ),
              OutlinedButton.icon(
                onPressed: () {
                  ref.read(activeCoPageProvider.notifier).state = 'Audit Ledger';
                },
                icon: Icon(Icons.shield_outlined, size: 14, color: tokens.textSecondary),
                label: Text('Inspect Audit Ledger', style: TextStyle(color: tokens.textSecondary, fontSize: 12, fontWeight: FontWeight.w600)),
                style: OutlinedButton.styleFrom(
                  side: BorderSide(color: tokens.borderStrong),
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  // ==========================================
  // APPROVALS PAGINATION BAR
  // ==========================================
  Widget _buildApprovalPaginationBar({
    required int currentPage,
    required int totalCount,
    required int pageSize,
    required ValueChanged<int> onPageChanged,
  }) {
    if (totalCount <= pageSize) return const SizedBox.shrink();
    final tokens = IcareSurfaceTokens.of(context);
    final totalPages = (totalCount / pageSize).ceil();
    final startItem = (currentPage - 1) * pageSize + 1;
    final endItem = (currentPage * pageSize).clamp(1, totalCount);

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      margin: const EdgeInsets.only(top: 14),
      decoration: BoxDecoration(
        color: tokens.surfaceSubtle,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: tokens.borderSubtle),
      ),
      child: Wrap(
        spacing: 10,
        runSpacing: 8,
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text(
            'Showing $startItem-$endItem of $totalCount items',
            style: bmTabularStyle(fontSize: 12, fontWeight: FontWeight.w500, color: tokens.textMuted),
          ),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              OutlinedButton(
                onPressed: currentPage > 1 ? () => onPageChanged(currentPage - 1) : null,
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  minimumSize: const Size(32, 32),
                  side: BorderSide(color: tokens.borderStrong),
                ),
                child: const Icon(Icons.chevron_left, size: 18),
              ),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: BoxDecoration(
                  color: tokens.surface,
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: tokens.borderSubtle),
                ),
                child: Text(
                  'Page $currentPage of $totalPages',
                  style: bmTabularStyle(fontSize: 12, fontWeight: FontWeight.w600, color: tokens.textPrimary),
                ),
              ),
              const SizedBox(width: 8),
              OutlinedButton(
                onPressed: currentPage < totalPages ? () => onPageChanged(currentPage + 1) : null,
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  minimumSize: const Size(32, 32),
                  side: BorderSide(color: tokens.borderStrong),
                ),
                child: const Icon(Icons.chevron_right, size: 18),
              ),
            ],
          ),
        ],
      ),
    );
  }

  // ==========================================
  // TAB 1: LOAN DISBURSEMENTS
  // ==========================================
  Widget _buildLoanApprovalsTab(List<PendingLoanApprovalModel> loans, bool isMobile) {
    final tokens = IcareSurfaceTokens.of(context);
    final officers = ['All Officers', ...loans.map((l) => l.officer).toSet().toList()..sort()];
    final products = ['All Products', ...loans.map((l) => l.loanProduct).toSet().toList()..sort()];

    final search = _loanSearchCtrl.text.trim().toLowerCase();
    final filtered = loans.where((l) {
      if (_loanOfficerFilter != 'All Officers' && l.officer != _loanOfficerFilter) return false;
      if (_loanProductFilter != 'All Products' && l.loanProduct != _loanProductFilter) return false;
      if (search.isNotEmpty) {
        final match = l.clientName.toLowerCase().contains(search) || l.clientCode.toLowerCase().contains(search);
        if (!match) return false;
      }
      return true;
    }).toList();

    final pSize = _getPageSize(isMobile);
    final totalPages = (filtered.length / pSize).ceil();
    if (_loanPage > totalPages && totalPages > 0) {
      _loanPage = totalPages;
    }
    final startIndex = (_loanPage - 1) * pSize;
    final pagedLoans = filtered.skip(startIndex).take(pSize).toList();
    final loanBatchDisabled = _selectedLoanIds.isEmpty || _isProcessing;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Filter row
        if (isMobile)
          Column(
            children: [
              Row(
                children: [
                  Expanded(
                    child: DropdownButtonFormField<String>(
                      isExpanded: true,
                      value: officers.contains(_loanOfficerFilter) ? _loanOfficerFilter : 'All Officers',
                      decoration: const InputDecoration(labelText: 'Filter Officer', contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 8)),
                      items: officers.map((o) => DropdownMenuItem(value: o, child: Text(o, style: const TextStyle(fontSize: 12), overflow: TextOverflow.ellipsis))).toList(),
                      onChanged: (v) => setState(() {
                        _loanOfficerFilter = v ?? 'All Officers';
                        _loanPage = 1;
                      }),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: DropdownButtonFormField<String>(
                      isExpanded: true,
                      value: products.contains(_loanProductFilter) ? _loanProductFilter : 'All Products',
                      decoration: const InputDecoration(labelText: 'Filter Product', contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 8)),
                      items: products.map((p) => DropdownMenuItem(value: p, child: Text(p, style: const TextStyle(fontSize: 12), overflow: TextOverflow.ellipsis))).toList(),
                      onChanged: (v) => setState(() {
                        _loanProductFilter = v ?? 'All Products';
                        _loanPage = 1;
                      }),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _loanSearchCtrl,
                decoration: InputDecoration(
                  labelText: 'Search Client Name / Code',
                  hintText: 'Type name or code...',
                  contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                  suffixIcon: _loanSearchCtrl.text.isNotEmpty
                      ? IconButton(icon: const Icon(Icons.clear, size: 16), onPressed: () => setState(() {
                          _loanSearchCtrl.clear();
                          _loanPage = 1;
                        }))
                      : null,
                ),
                onChanged: (_) => setState(() => _loanPage = 1),
              ),
            ],
          )
        else
          Row(
            children: [
              Expanded(
                flex: 3,
                child: DropdownButtonFormField<String>(
                  isExpanded: true,
                  value: officers.contains(_loanOfficerFilter) ? _loanOfficerFilter : 'All Officers',
                  decoration: const InputDecoration(labelText: 'Filter Officer', contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 10)),
                  items: officers.map((o) => DropdownMenuItem(value: o, child: Text(o, style: const TextStyle(fontSize: 13)))).toList(),
                  onChanged: (v) => setState(() {
                    _loanOfficerFilter = v ?? 'All Officers';
                    _loanPage = 1;
                  }),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                flex: 3,
                child: DropdownButtonFormField<String>(
                  isExpanded: true,
                  value: products.contains(_loanProductFilter) ? _loanProductFilter : 'All Products',
                  decoration: const InputDecoration(labelText: 'Filter Product', contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 10)),
                  items: products.map((p) => DropdownMenuItem(value: p, child: Text(p, style: const TextStyle(fontSize: 13)))).toList(),
                  onChanged: (v) => setState(() {
                    _loanProductFilter = v ?? 'All Products';
                    _loanPage = 1;
                  }),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                flex: 4,
                child: TextField(
                  controller: _loanSearchCtrl,
                  decoration: InputDecoration(
                    labelText: 'Search Client Name / Code',
                    hintText: 'Type name or code...',
                    contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                    suffixIcon: _loanSearchCtrl.text.isNotEmpty
                        ? IconButton(icon: const Icon(Icons.clear, size: 16), onPressed: () => setState(() {
                            _loanSearchCtrl.clear();
                            _loanPage = 1;
                          }))
                        : null,
                  ),
                  onChanged: (_) => setState(() => _loanPage = 1),
                ),
              ),
            ],
          ),
        const SizedBox(height: 12),
        Divider(color: tokens.borderSubtle, height: 1),
        const SizedBox(height: 10),

        // Batch controls
        if (isMobile)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
              color: tokens.surfaceSubtle,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: tokens.borderSubtle),
            ),
            child: Row(
              children: [
                Checkbox(
                  value: filtered.isNotEmpty && _selectedLoanIds.containsAll(filtered.map((l) => l.loanId)),
                  visualDensity: VisualDensity.compact,
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  onChanged: (v) {
                    setState(() {
                      if (v == true) {
                        _selectedLoanIds.addAll(filtered.map((l) => l.loanId));
                      } else {
                        _selectedLoanIds.removeAll(filtered.map((l) => l.loanId));
                      }
                    });
                  },
                ),
                const SizedBox(width: 4),
                Flexible(
                  child: Text(
                    'All (${filtered.length})',
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: tokens.textPrimary),
                  ),
                ),
                const SizedBox(width: 8),
                InkWell(
                  onTap: () async {
                    final picked = await showDatePicker(
                      context: context,
                      initialDate: _batchLoanDate,
                      firstDate: DateTime(2025),
                      lastDate: DateTime(2030),
                    );
                    if (picked != null) setState(() => _batchLoanDate = picked);
                  },
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                    decoration: BoxDecoration(color: tokens.surface, borderRadius: BorderRadius.circular(6), border: Border.all(color: tokens.borderStrong)),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.calendar_today_outlined, size: 11, color: tokens.infoText),
                        const SizedBox(width: 4),
                        Text(DateFormat('MM/dd').format(_batchLoanDate), style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: tokens.textPrimary)),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                ElevatedButton(
                  onPressed: loanBatchDisabled ? null : () => _executeBatchApproveLoans(filtered),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: tokens.brandPrimary,
                    foregroundColor: Colors.white,
                    disabledBackgroundColor: tokens.surfaceHover,
                    disabledForegroundColor: tokens.textMuted,
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    minimumSize: const Size(0, 30),
                  ),
                  child: Text(
                    _isProcessing ? '...' : 'Approve (${_selectedLoanIds.length})',
                    style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 11.5),
                  ),
                ),
              ],
            ),
          )
        else
          Row(
            children: [
              Expanded(
                flex: 3,
                child: InkWell(
                  onTap: () async {
                    final picked = await showDatePicker(
                      context: context,
                      initialDate: _batchLoanDate,
                      firstDate: DateTime(2025),
                      lastDate: DateTime(2030),
                    );
                    if (picked != null) setState(() => _batchLoanDate = picked);
                  },
                  child: InputDecorator(
                    decoration: const InputDecoration(labelText: 'Batch Operational Disbursement Date', contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 10)),
                    child: Text(DateFormat('yyyy-MM-dd').format(_batchLoanDate), style: TextStyle(fontSize: 13, color: tokens.textPrimary)),
                  ),
                ),
              ),
              const SizedBox(width: 16),
              Checkbox(
                value: filtered.isNotEmpty && _selectedLoanIds.containsAll(filtered.map((l) => l.loanId)),
                onChanged: (v) {
                  setState(() {
                    if (v == true) {
                      _selectedLoanIds.addAll(filtered.map((l) => l.loanId));
                    } else {
                      _selectedLoanIds.removeAll(filtered.map((l) => l.loanId));
                    }
                  });
                },
              ),
              Text('Select All (${filtered.length})', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w500, color: tokens.textPrimary)),
              const Spacer(),
              ElevatedButton(
                onPressed: loanBatchDisabled ? null : () => _executeBatchApproveLoans(filtered),
                style: ElevatedButton.styleFrom(
                  backgroundColor: tokens.brandPrimary,
                  foregroundColor: Colors.white,
                  disabledBackgroundColor: tokens.surfaceHover,
                  disabledForegroundColor: tokens.textMuted,
                  padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                ),
                child: Text(
                  _isProcessing ? 'Processing...' : 'Approve Selected Loans',
                  style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
                ),
              ),
            ],
          ),
        const SizedBox(height: 12),

        // Cards list
        if (filtered.isEmpty)
          isMobile
              ? const IcareCompactEmptyState(
                  icon: Icons.filter_list_off,
                  title: 'No matching requests',
                )
              : Container(
                  padding: const EdgeInsets.all(24),
                  decoration: BoxDecoration(color: tokens.surfaceSubtle, borderRadius: BorderRadius.circular(8)),
                  child: Center(
                    child: Text('No pending loan applications matching the selected filters.', style: TextStyle(color: tokens.textMuted, fontSize: 13)),
                  ),
                )
        else if (isMobile)
          IcareGroupedListCard(
            dividerIndent: 14,
            dividerEndIndent: 14,
            children: pagedLoans.map((pl) {
              final isChecked = _selectedLoanIds.contains(pl.loanId);
              final cardDate = _loanDatesMap[pl.loanId] ?? _batchLoanDate;

              return Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        Checkbox(
                          value: isChecked,
                          visualDensity: VisualDensity.compact,
                          materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          onChanged: (v) {
                            setState(() {
                              if (v == true) {
                                _selectedLoanIds.add(pl.loanId);
                              } else {
                                _selectedLoanIds.remove(pl.loanId);
                              }
                            });
                          },
                        ),
                        const SizedBox(width: 4),
                        Container(
                          width: 34,
                          height: 34,
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: tokens.brandSoftBg,
                            shape: BoxShape.circle,
                          ),
                          child: Text(
                            _bmMonogram(pl.clientName),
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w800,
                              color: tokens.brandPrimary,
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              InkWell(
                                key: Key('bm_loan_client_btn_${pl.loanId}'),
                                onTap: pl.clientCode.isEmpty
                                    ? null
                                    : () {
                                        IcareFluidMotion.selectionHaptic(!IcareFluidMotion.isReduced(context));
                                        showClientDossierEligibilitySheet(
                                          context: context,
                                          ref: ref,
                                          clientCode: pl.clientCode,
                                          clientName: pl.clientName,
                                          requestedAmount: pl.loanAmount,
                                          requestedProduct: pl.loanProduct,
                                          showFullDossierButton: true,
                                        );
                                      },
                                borderRadius: BorderRadius.circular(6),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(vertical: 1),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Flexible(
                                        child: Text(
                                          pl.clientName,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontWeight: FontWeight.w700,
                                            fontSize: 13.5,
                                            color: pl.clientCode.isNotEmpty
                                                ? tokens.brandPrimary
                                                : tokens.textPrimary,
                                          ),
                                        ),
                                      ),
                                      if (pl.clientCode.isNotEmpty) ...[
                                        const SizedBox(width: 4),
                                        Icon(
                                          Icons.arrow_outward_rounded,
                                          size: 13,
                                          color: tokens.brandPrimary,
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                              ),
                              const SizedBox(height: 1.5),
                              Text(
                                '${pl.loanProduct} · ${pl.officer}',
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
                              CurrencyFormatter.format(pl.loanAmount),
                              style: bmTabularStyle(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w800,
                                color: tokens.textPrimary,
                              ),
                            ),
                            const SizedBox(height: 3),
                            InkWell(
                              onTap: () async {
                                final picked = await showDatePicker(
                                  context: context,
                                  initialDate: cardDate,
                                  firstDate: DateTime(2025),
                                  lastDate: DateTime(2030),
                                );
                                if (picked != null) {
                                  setState(() => _loanDatesMap[pl.loanId] = picked);
                                }
                              },
                              borderRadius: BorderRadius.circular(6),
                              child: Container(
                                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                decoration: BoxDecoration(
                                  color: tokens.infoBg,
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(Icons.calendar_today_outlined, size: 10, color: tokens.infoText),
                                    const SizedBox(width: 3),
                                    Text(
                                      DateFormat('MM/dd').format(cardDate),
                                      style: bmTabularStyle(
                                        fontSize: 10,
                                        fontWeight: FontWeight.w700,
                                        color: tokens.infoText,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                    if (pl.qualificationAction != null || pl.historicalMissedCount > 0 || pl.pastDefaulterFlags > 0) ...[
                      const SizedBox(height: 6),
                      _buildBmCreditHistoryWrap(tokens, pl),
                    ],
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton(
                            onPressed: _isProcessing ? null : () => _rejectSingleLoan(pl.loanId, pl.clientName),
                            style: OutlinedButton.styleFrom(
                              side: BorderSide(color: tokens.borderStrong),
                              minimumSize: const Size(0, 44),
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                            ),
                            child: Text('Reject', style: TextStyle(color: tokens.textSecondary, fontSize: 12.5, fontWeight: FontWeight.w700)),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: ElevatedButton(
                            onPressed: _isProcessing ? null : () => _approveSingleLoan(pl.loanId, pl.clientName, cardDate),
                            style: ElevatedButton.styleFrom(
                              backgroundColor: tokens.brandPrimary,
                              foregroundColor: Colors.white,
                              disabledBackgroundColor: tokens.surfaceHover,
                              disabledForegroundColor: tokens.textMuted,
                              minimumSize: const Size(0, 44),
                              elevation: 0,
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                            ),
                            child: const Text('Approve', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700)),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              );
            }).toList(),
          )
        else
          ListView.separated(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            itemCount: pagedLoans.length,
            separatorBuilder: (_, __) => const SizedBox(height: 8),
            itemBuilder: (context, idx) {
              final pl = pagedLoans[idx];
              final isChecked = _selectedLoanIds.contains(pl.loanId);
              final cardDate = _loanDatesMap[pl.loanId] ?? _batchLoanDate;

              return Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: tokens.surface,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: tokens.borderSubtle),
                ),
                child: Row(
                  children: [
                    Checkbox(
                      value: isChecked,
                      onChanged: (v) {
                        setState(() {
                          if (v == true) {
                            _selectedLoanIds.add(pl.loanId);
                          } else {
                            _selectedLoanIds.remove(pl.loanId);
                          }
                        });
                      },
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      flex: 4,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Flexible(
                                child: Tooltip(
                                  message: pl.clientCode.isNotEmpty ? 'View eligibility dossier' : '',
                                  child: InkWell(
                                    key: Key('bm_loan_client_btn_${pl.loanId}'),
                                    onTap: pl.clientCode.isEmpty
                                        ? null
                                        : () {
                                            IcareFluidMotion.selectionHaptic(!IcareFluidMotion.isReduced(context));
                                            showClientDossierEligibilitySheet(
                                              context: context,
                                              ref: ref,
                                              clientCode: pl.clientCode,
                                              clientName: pl.clientName,
                                              requestedAmount: pl.loanAmount,
                                              requestedProduct: pl.loanProduct,
                                              showFullDossierButton: true,
                                            );
                                          },
                                    borderRadius: BorderRadius.circular(6),
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 1),
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Flexible(
                                            child: Text(
                                              pl.clientName,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                fontWeight: FontWeight.w700,
                                                fontSize: 14,
                                                color: pl.clientCode.isNotEmpty
                                                    ? tokens.brandPrimary
                                                    : tokens.textPrimary,
                                                decoration: pl.clientCode.isNotEmpty
                                                    ? TextDecoration.underline
                                                    : TextDecoration.none,
                                                decorationColor: tokens.brandPrimary.withValues(alpha: 0.4),
                                              ),
                                            ),
                                          ),
                                          if (pl.clientCode.isNotEmpty) ...[
                                            const SizedBox(width: 4),
                                            Icon(
                                              Icons.arrow_outward_rounded,
                                              size: 13,
                                              color: tokens.brandPrimary,
                                            ),
                                          ],
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                decoration: BoxDecoration(color: tokens.surfaceHover, borderRadius: BorderRadius.circular(4)),
                                child: Text(pl.clientCode, style: bmTabularStyle(fontSize: 11, fontWeight: FontWeight.w600, color: tokens.textSecondary)),
                              ),
                            ],
                          ),
                          const SizedBox(height: 4),
                          Text('Product: ${pl.loanProduct} | Officer: ${pl.officer}', style: TextStyle(fontSize: 12, color: tokens.textMuted)),
                          if (pl.qualificationAction != null || pl.historicalMissedCount > 0 || pl.pastDefaulterFlags > 0) ...[
                            const SizedBox(height: 6),
                            _buildBmCreditHistoryWrap(tokens, pl),
                          ],
                        ],
                      ),
                    ),
                    Expanded(
                      flex: 2,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(CurrencyFormatter.format(pl.loanAmount), style: bmTabularStyle(fontSize: 14, fontWeight: FontWeight.w800, color: tokens.textPrimary)),
                          Text('Requested Principal', style: TextStyle(fontSize: 11, color: tokens.textMuted)),
                        ],
                      ),
                    ),
                    Expanded(
                      flex: 3,
                      child: InkWell(
                        onTap: () async {
                          final picked = await showDatePicker(
                            context: context,
                            initialDate: cardDate,
                            firstDate: DateTime(2025),
                            lastDate: DateTime(2030),
                          );
                          if (picked != null) {
                            setState(() => _loanDatesMap[pl.loanId] = picked);
                          }
                        },
                        child: InputDecorator(
                          decoration: const InputDecoration(labelText: 'Disbursement Date', contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 8)),
                          child: Text(DateFormat('yyyy-MM-dd').format(cardDate), style: TextStyle(fontSize: 12, color: tokens.textPrimary)),
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    ElevatedButton(
                      onPressed: _isProcessing ? null : () => _approveSingleLoan(pl.loanId, pl.clientName, cardDate),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: tokens.brandPrimary,
                        foregroundColor: Colors.white,
                        disabledBackgroundColor: tokens.surfaceHover,
                        disabledForegroundColor: tokens.textMuted,
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                      ),
                      child: const Text('Approve', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                    ),
                    const SizedBox(width: 8),
                    OutlinedButton(
                      onPressed: _isProcessing ? null : () => _rejectSingleLoan(pl.loanId, pl.clientName),
                      style: OutlinedButton.styleFrom(
                        side: BorderSide(color: tokens.borderStrong),
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                      ),
                      child: Text('Reject', style: TextStyle(color: tokens.textSecondary, fontSize: 12)),
                    ),
                  ],
                ),
              );
            },
          ),
        _buildApprovalPaginationBar(
          currentPage: _loanPage,
          totalCount: filtered.length,
          pageSize: pSize,
          onPageChanged: (newPage) => setState(() => _loanPage = newPage),
        ),
      ],
    );
  }

  Widget _buildBmCreditHistoryWrap(IcareSurfaceTokens tokens, PendingLoanApprovalModel pl) {
    final action = (pl.qualificationAction ?? 'REPEAT').toUpperCase();
    final variant = action == 'UPGRADE'
        ? IcareBadgeVariant.success
        : (action == 'DOWNGRADE'
            ? IcareBadgeVariant.warning
            : (action == 'NOT_QUALIFIED' ? IcareBadgeVariant.danger : IcareBadgeVariant.info));
    final actionLabel = action == 'NOT_QUALIFIED' ? 'Not Qualified' : '${action[0]}${action.substring(1).toLowerCase()}';
    final grade = (pl.riskGrade ?? 'A').isEmpty ? 'A' : (pl.riskGrade ?? 'A');
    return Wrap(
      spacing: 6,
      runSpacing: 4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        IcareStatusBadge(label: '$actionLabel • Grade $grade', variant: variant, showDot: false),
        if (pl.historicalMissedCount > 0 || pl.pastDefaulterFlags > 0)
          Text(
            '${pl.historicalMissedCount} past missed${pl.pastDefaulterFlags > 0 ? ' • Past Default Flag' : ''}',
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color: pl.pastDefaulterFlags > 0 ? tokens.dangerText : tokens.warningText,
            ),
          ),
      ],
    );
  }

  // ==========================================
  // TAB 2: WITHDRAWALS
  // ==========================================
  Widget _buildWithdrawalApprovalsTab(List<PendingWithdrawalApprovalModel> wrs, bool isMobile) {
    final tokens = IcareSurfaceTokens.of(context);
    final officers = ['All Officers', ...wrs.map((w) => w.requestedBy).toSet().toList()..sort()];
    final types = ['All Types', ...wrs.map((w) => w.savingsType).toSet().toList()..sort()];

    final search = _wrSearchCtrl.text.trim().toLowerCase();
    final filtered = wrs.where((w) {
      if (_wrOfficerFilter != 'All Officers' && w.requestedBy != _wrOfficerFilter) return false;
      if (_wrTypeFilter != 'All Types' && w.savingsType != _wrTypeFilter) return false;
      if (search.isNotEmpty) {
        final match = w.clientName.toLowerCase().contains(search) || (w.reference != null && w.reference!.toLowerCase().contains(search));
        if (!match) return false;
      }
      return true;
    }).toList();

    final pSize = _getPageSize(isMobile);
    final totalPages = (filtered.length / pSize).ceil();
    if (_wrPage > totalPages && totalPages > 0) {
      _wrPage = totalPages;
    }
    final startIndex = (_wrPage - 1) * pSize;
    final pagedWrs = filtered.skip(startIndex).take(pSize).toList();
    final wrBatchDisabled = _selectedWrIds.isEmpty || _isProcessing;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Filter row
        if (isMobile)
          Column(
            children: [
              Row(
                children: [
                  Expanded(
                    child: DropdownButtonFormField<String>(
                      isExpanded: true,
                      value: officers.contains(_wrOfficerFilter) ? _wrOfficerFilter : 'All Officers',
                      decoration: const InputDecoration(labelText: 'Officer', contentPadding: EdgeInsets.symmetric(horizontal: 8, vertical: 8)),
                      items: officers.map((o) => DropdownMenuItem(value: o, child: Text(o, style: const TextStyle(fontSize: 12), overflow: TextOverflow.ellipsis))).toList(),
                      onChanged: (v) => setState(() {
                        _wrOfficerFilter = v ?? 'All Officers';
                        _wrPage = 1;
                      }),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: DropdownButtonFormField<String>(
                      isExpanded: true,
                      value: types.contains(_wrTypeFilter) ? _wrTypeFilter : 'All Types',
                      decoration: const InputDecoration(labelText: 'Type', contentPadding: EdgeInsets.symmetric(horizontal: 8, vertical: 8)),
                      items: types.map((t) => DropdownMenuItem(value: t, child: Text(t, style: const TextStyle(fontSize: 12), overflow: TextOverflow.ellipsis))).toList(),
                      onChanged: (v) => setState(() {
                        _wrTypeFilter = v ?? 'All Types';
                        _wrPage = 1;
                      }),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _wrSearchCtrl,
                style: const TextStyle(fontSize: 12),
                decoration: InputDecoration(
                  hintText: 'Search client or reference...',
                  contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                  prefixIcon: const Icon(Icons.search, size: 16),
                  suffixIcon: _wrSearchCtrl.text.isNotEmpty
                      ? IconButton(icon: const Icon(Icons.clear, size: 14), onPressed: () => setState(() {
                          _wrSearchCtrl.clear();
                          _wrPage = 1;
                        }))
                      : null,
                ),
                onChanged: (_) => setState(() => _wrPage = 1),
              ),
            ],
          )
        else
          Row(
            children: [
              Expanded(
                flex: 3,
                child: DropdownButtonFormField<String>(
                  isExpanded: true,
                  value: officers.contains(_wrOfficerFilter) ? _wrOfficerFilter : 'All Officers',
                  decoration: const InputDecoration(labelText: 'Filter Officer', contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 10)),
                  items: officers.map((o) => DropdownMenuItem(value: o, child: Text(o, style: const TextStyle(fontSize: 13)))).toList(),
                  onChanged: (v) => setState(() {
                    _wrOfficerFilter = v ?? 'All Officers';
                    _wrPage = 1;
                  }),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                flex: 3,
                child: DropdownButtonFormField<String>(
                  isExpanded: true,
                  value: types.contains(_wrTypeFilter) ? _wrTypeFilter : 'All Types',
                  decoration: const InputDecoration(labelText: 'Filter Savings Type', contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 10)),
                  items: types.map((t) => DropdownMenuItem(value: t, child: Text(t, style: const TextStyle(fontSize: 13)))).toList(),
                  onChanged: (v) => setState(() {
                    _wrTypeFilter = v ?? 'All Types';
                    _wrPage = 1;
                  }),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                flex: 4,
                child: TextField(
                  controller: _wrSearchCtrl,
                  decoration: InputDecoration(
                    labelText: 'Search Client / Reference',
                    hintText: 'Type name or ref...',
                    contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                    suffixIcon: _wrSearchCtrl.text.isNotEmpty
                        ? IconButton(icon: const Icon(Icons.clear, size: 16), onPressed: () => setState(() {
                            _wrSearchCtrl.clear();
                            _wrPage = 1;
                          }))
                        : null,
                  ),
                  onChanged: (_) => setState(() => _wrPage = 1),
                ),
              ),
            ],
          ),
        const SizedBox(height: 12),
        Divider(color: tokens.borderSubtle, height: 1),
        const SizedBox(height: 12),

        // Batch controls
        if (isMobile)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
              color: tokens.surfaceSubtle,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: tokens.borderSubtle),
            ),
            child: Row(
              children: [
                Checkbox(
                  value: filtered.isNotEmpty && _selectedWrIds.containsAll(filtered.map((w) => w.id)),
                  visualDensity: VisualDensity.compact,
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  onChanged: (v) {
                    setState(() {
                      if (v == true) {
                        _selectedWrIds.addAll(filtered.map((w) => w.id));
                      } else {
                        _selectedWrIds.removeAll(filtered.map((w) => w.id));
                      }
                    });
                  },
                ),
                const SizedBox(width: 4),
                Flexible(
                  child: Text(
                    'All (${filtered.length})',
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: tokens.textPrimary),
                  ),
                ),
                const SizedBox(width: 8),
                InkWell(
                  onTap: () async {
                    final picked = await showDatePicker(
                      context: context,
                      initialDate: _batchWrDate,
                      firstDate: DateTime(2025),
                      lastDate: DateTime(2030),
                    );
                    if (picked != null) setState(() => _batchWrDate = picked);
                  },
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                    decoration: BoxDecoration(color: tokens.surface, borderRadius: BorderRadius.circular(6), border: Border.all(color: tokens.borderStrong)),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.calendar_today_outlined, size: 11, color: tokens.infoText),
                        const SizedBox(width: 4),
                        Text(DateFormat('MM/dd').format(_batchWrDate), style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: tokens.textPrimary)),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                ElevatedButton(
                  onPressed: wrBatchDisabled ? null : () => _executeBatchApproveWithdrawals(filtered),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: tokens.brandPrimary,
                    foregroundColor: Colors.white,
                    disabledBackgroundColor: tokens.surfaceHover,
                    disabledForegroundColor: tokens.textMuted,
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    minimumSize: const Size(0, 30),
                  ),
                  child: Text(
                    _isProcessing ? '...' : 'Approve (${_selectedWrIds.length})',
                    style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 11.5),
                  ),
                ),
              ],
            ),
          )
        else
          Row(
            children: [
              Expanded(
                flex: 3,
                child: InkWell(
                  onTap: () async {
                    final picked = await showDatePicker(
                      context: context,
                      initialDate: _batchWrDate,
                      firstDate: DateTime(2025),
                      lastDate: DateTime(2030),
                    );
                    if (picked != null) setState(() => _batchWrDate = picked);
                  },
                  child: InputDecorator(
                    decoration: const InputDecoration(labelText: 'Batch Operational Withdrawal Date', contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 10)),
                    child: Text(DateFormat('yyyy-MM-dd').format(_batchWrDate), style: TextStyle(fontSize: 13, color: tokens.textPrimary)),
                  ),
                ),
              ),
              const SizedBox(width: 16),
              Checkbox(
                value: filtered.isNotEmpty && _selectedWrIds.containsAll(filtered.map((w) => w.id)),
                onChanged: (v) {
                  setState(() {
                    if (v == true) {
                      _selectedWrIds.addAll(filtered.map((w) => w.id));
                    } else {
                      _selectedWrIds.removeAll(filtered.map((w) => w.id));
                    }
                  });
                },
              ),
              Text('Select All (${filtered.length})', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w500, color: tokens.textPrimary)),
              const Spacer(),
              ElevatedButton(
                onPressed: wrBatchDisabled ? null : () => _executeBatchApproveWithdrawals(filtered),
                style: ElevatedButton.styleFrom(
                  backgroundColor: tokens.brandPrimary,
                  foregroundColor: Colors.white,
                  disabledBackgroundColor: tokens.surfaceHover,
                  disabledForegroundColor: tokens.textMuted,
                  padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                ),
                child: Text(
                  _isProcessing ? 'Processing...' : 'Approve Selected Withdrawals',
                  style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
                ),
              ),
            ],
          ),
        const SizedBox(height: 14),

        // Cards list
        if (filtered.isEmpty)
          isMobile
              ? const IcareCompactEmptyState(
                  icon: Icons.filter_list_off,
                  title: 'No matching requests',
                )
              : Container(
                  padding: const EdgeInsets.all(24),
                  decoration: BoxDecoration(color: tokens.surfaceSubtle, borderRadius: BorderRadius.circular(8)),
                  child: Center(
                    child: Text('No pending withdrawal requests matching the selected filters.', style: TextStyle(color: tokens.textMuted, fontSize: 13)),
                  ),
                )
        else if (isMobile)
          IcareGroupedListCard(
            dividerIndent: 14,
            dividerEndIndent: 14,
            children: pagedWrs.map((wr) {
              final isChecked = _selectedWrIds.contains(wr.id);
              DateTime cardDate = _batchWrDate;
              if (wr.operationalDate != null && wr.operationalDate!.isNotEmpty) {
                try {
                  cardDate = DateTime.parse(wr.operationalDate!);
                } catch (_) {}
              }
              if (_wrDatesMap.containsKey(wr.id)) {
                cardDate = _wrDatesMap[wr.id]!;
              }

              return Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        Checkbox(
                          value: isChecked,
                          visualDensity: VisualDensity.compact,
                          materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          onChanged: (v) {
                            setState(() {
                              if (v == true) {
                                _selectedWrIds.add(wr.id);
                              } else {
                                _selectedWrIds.remove(wr.id);
                              }
                            });
                          },
                        ),
                        const SizedBox(width: 4),
                        Container(
                          width: 34,
                          height: 34,
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: tokens.dangerBg,
                            shape: BoxShape.circle,
                          ),
                          child: Text(
                            _bmMonogram(wr.clientName),
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w800,
                              color: tokens.dangerText,
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                wr.clientName,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontWeight: FontWeight.w700,
                                  fontSize: 13.5,
                                  color: tokens.textPrimary,
                                ),
                              ),
                              const SizedBox(height: 1.5),
                              Text(
                                '${wr.savingsType} · ${wr.operationType} · ${wr.requestedBy}',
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
                              CurrencyFormatter.format(wr.amount),
                              style: bmTabularStyle(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w800,
                                color: tokens.dangerText,
                              ),
                            ),
                            const SizedBox(height: 3),
                            InkWell(
                              onTap: () async {
                                final picked = await showDatePicker(
                                  context: context,
                                  initialDate: cardDate,
                                  firstDate: DateTime(2025),
                                  lastDate: DateTime(2030),
                                );
                                if (picked != null) {
                                  setState(() => _wrDatesMap[wr.id] = picked);
                                }
                              },
                              borderRadius: BorderRadius.circular(6),
                              child: Container(
                                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                decoration: BoxDecoration(
                                  color: tokens.surfaceHover,
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(Icons.calendar_today_outlined, size: 10, color: tokens.textSecondary),
                                    const SizedBox(width: 3),
                                    Text(
                                      DateFormat('MM/dd').format(cardDate),
                                      style: bmTabularStyle(
                                        fontSize: 10,
                                        fontWeight: FontWeight.w700,
                                        color: tokens.textPrimary,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton(
                            onPressed: _isProcessing ? null : () => _promptRejectWithdrawal(wr.id, wr.clientName),
                            style: OutlinedButton.styleFrom(
                              side: BorderSide(color: tokens.borderStrong),
                              minimumSize: const Size(0, 44),
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                            ),
                            child: Text('Reject', style: TextStyle(color: tokens.textSecondary, fontSize: 12.5, fontWeight: FontWeight.w700)),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: ElevatedButton(
                            onPressed: _isProcessing ? null : () => _approveSingleWithdrawal(wr.id, wr.clientName, wr.amount, cardDate),
                            style: ElevatedButton.styleFrom(
                              backgroundColor: tokens.brandPrimary,
                              foregroundColor: Colors.white,
                              disabledBackgroundColor: tokens.surfaceHover,
                              disabledForegroundColor: tokens.textMuted,
                              minimumSize: const Size(0, 44),
                              elevation: 0,
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                            ),
                            child: const Text('Approve', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700)),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              );
            }).toList(),
          )
        else
          ListView.separated(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            itemCount: pagedWrs.length,
            separatorBuilder: (_, __) => const SizedBox(height: 8),
            itemBuilder: (context, idx) {
              final wr = pagedWrs[idx];
              final isChecked = _selectedWrIds.contains(wr.id);
              DateTime cardDate = _batchWrDate;
              if (wr.operationalDate != null && wr.operationalDate!.isNotEmpty) {
                try {
                  cardDate = DateTime.parse(wr.operationalDate!);
                } catch (_) {}
              }
              if (_wrDatesMap.containsKey(wr.id)) {
                cardDate = _wrDatesMap[wr.id]!;
              }

              return Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: tokens.surface,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: tokens.borderSubtle),
                ),
                child: Row(
                  children: [
                    Checkbox(
                      value: isChecked,
                      onChanged: (v) {
                        setState(() {
                          if (v == true) {
                            _selectedWrIds.add(wr.id);
                          } else {
                            _selectedWrIds.remove(wr.id);
                          }
                        });
                      },
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      flex: 4,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Flexible(
                                child: Text(
                                  wr.clientName,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14, color: tokens.textPrimary),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                decoration: BoxDecoration(color: tokens.surfaceHover, borderRadius: BorderRadius.circular(4)),
                                child: Text(wr.savingsType, style: TextStyle(fontSize: 11, color: tokens.textSecondary)),
                              ),
                            ],
                          ),
                          const SizedBox(height: 4),
                          Text('Op: ${wr.operationType} | Requested by: ${wr.requestedBy}', style: TextStyle(fontSize: 12, color: tokens.textMuted)),
                          if (wr.remarks != null && wr.remarks!.isNotEmpty)
                            Text(
                              wr.remarks!.replaceAll(RegExp(r'\[(?:DEST_ID|DEST_NAME|DEST_TYPE|FEE|LOAN_OFFSET|IDEMPOTENCY):[^\]]*\]\s*', caseSensitive: false), '').trim(),
                              style: TextStyle(fontSize: 11, fontStyle: FontStyle.italic, color: tokens.textLight),
                            ),
                        ],
                      ),
                    ),
                    Expanded(
                      flex: 2,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(CurrencyFormatter.format(wr.amount), style: TextStyle(fontSize: 14, fontWeight: FontWeight.w800, color: tokens.dangerText)),
                          Text('Withdrawal Amount', style: TextStyle(fontSize: 11, color: tokens.textMuted)),
                        ],
                      ),
                    ),
                    Expanded(
                      flex: 3,
                      child: InkWell(
                        onTap: () async {
                          final picked = await showDatePicker(
                            context: context,
                            initialDate: cardDate,
                            firstDate: DateTime(2025),
                            lastDate: DateTime(2030),
                          );
                          if (picked != null) {
                            setState(() => _wrDatesMap[wr.id] = picked);
                          }
                        },
                        child: InputDecorator(
                          decoration: const InputDecoration(labelText: 'Operational Date', contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 8)),
                          child: Text(DateFormat('yyyy-MM-dd').format(cardDate), style: TextStyle(fontSize: 12, color: tokens.textPrimary)),
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    ElevatedButton(
                      onPressed: _isProcessing ? null : () => _approveSingleWithdrawal(wr.id, wr.clientName, wr.amount, cardDate),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: tokens.brandPrimary,
                        foregroundColor: Colors.white,
                        disabledBackgroundColor: tokens.surfaceHover,
                        disabledForegroundColor: tokens.textMuted,
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                      ),
                      child: const Text('Approve', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                    ),
                    const SizedBox(width: 8),
                    OutlinedButton(
                      onPressed: _isProcessing ? null : () => _promptRejectWithdrawal(wr.id, wr.clientName),
                      style: OutlinedButton.styleFrom(
                        side: BorderSide(color: tokens.borderStrong),
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                      ),
                      child: Text('Reject', style: TextStyle(color: tokens.textSecondary, fontSize: 12)),
                    ),
                  ],
                ),
              );
            },
          ),
        _buildApprovalPaginationBar(
          currentPage: _wrPage,
          totalCount: filtered.length,
          pageSize: pSize,
          onPageChanged: (newPage) => setState(() => _wrPage = newPage),
        ),
      ],
    );
  }

  // ==========================================
  // TAB 3: ERROR CORRECTIONS
  // ==========================================
  Widget _buildCorrectionApprovalsTab(List<PendingCorrectionApprovalModel> corrs, bool isMobile) {
    final tokens = IcareSurfaceTokens.of(context);
    final officers = ['All Officers', ...corrs.map((c) => c.requestedBy).toSet().toList()..sort()];
    final types = ['All Types', ...corrs.map((c) => c.recordType).toSet().toList()..sort()];

    final search = _corrSearchCtrl.text.trim().toLowerCase();
    final filtered = corrs.where((c) {
      if (_corrOfficerFilter != 'All Officers' && c.requestedBy != _corrOfficerFilter) return false;
      if (_corrTypeFilter != 'All Types' && c.recordType != _corrTypeFilter) return false;
      if (search.isNotEmpty) {
        final match = c.reason.toLowerCase().contains(search) || c.recordId.toLowerCase().contains(search);
        if (!match) return false;
      }
      return true;
    }).toList();

    final pSize = _getPageSize(isMobile);
    final totalPages = (filtered.length / pSize).ceil();
    if (_corrPage > totalPages && totalPages > 0) {
      _corrPage = totalPages;
    }
    final startIndex = (_corrPage - 1) * pSize;
    final pagedCorrs = filtered.skip(startIndex).take(pSize).toList();
    final corrBatchDisabled = _selectedCorrIds.isEmpty || _isProcessing;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Filter row
        if (isMobile)
          Column(
            children: [
              Row(
                children: [
                  Expanded(
                    child: DropdownButtonFormField<String>(
                      isExpanded: true,
                      value: officers.contains(_corrOfficerFilter) ? _corrOfficerFilter : 'All Officers',
                      decoration: const InputDecoration(labelText: 'Requester', contentPadding: EdgeInsets.symmetric(horizontal: 8, vertical: 8)),
                      items: officers.map((o) => DropdownMenuItem(value: o, child: Text(o, style: const TextStyle(fontSize: 12), overflow: TextOverflow.ellipsis))).toList(),
                      onChanged: (v) => setState(() {
                        _corrOfficerFilter = v ?? 'All Officers';
                        _corrPage = 1;
                      }),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: DropdownButtonFormField<String>(
                      isExpanded: true,
                      value: types.contains(_corrTypeFilter) ? _corrTypeFilter : 'All Types',
                      decoration: const InputDecoration(labelText: 'Type', contentPadding: EdgeInsets.symmetric(horizontal: 8, vertical: 8)),
                      items: types.map((t) => DropdownMenuItem(value: t, child: Text(t, style: const TextStyle(fontSize: 12), overflow: TextOverflow.ellipsis))).toList(),
                      onChanged: (v) => setState(() {
                        _corrTypeFilter = v ?? 'All Types';
                        _corrPage = 1;
                      }),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _corrSearchCtrl,
                style: const TextStyle(fontSize: 12),
                decoration: InputDecoration(
                  hintText: 'Search ref or note...',
                  contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                  prefixIcon: const Icon(Icons.search, size: 16),
                  suffixIcon: _corrSearchCtrl.text.isNotEmpty
                      ? IconButton(icon: const Icon(Icons.clear, size: 14), onPressed: () => setState(() {
                          _corrSearchCtrl.clear();
                          _corrPage = 1;
                        }))
                      : null,
                ),
                onChanged: (_) => setState(() => _corrPage = 1),
              ),
            ],
          )
        else
          Row(
            children: [
              Expanded(
                flex: 3,
                child: DropdownButtonFormField<String>(
                  isExpanded: true,
                  value: officers.contains(_corrOfficerFilter) ? _corrOfficerFilter : 'All Officers',
                  decoration: const InputDecoration(labelText: 'Filter Requester', contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 10)),
                  items: officers.map((o) => DropdownMenuItem(value: o, child: Text(o, style: const TextStyle(fontSize: 13)))).toList(),
                  onChanged: (v) => setState(() {
                    _corrOfficerFilter = v ?? 'All Officers';
                    _corrPage = 1;
                  }),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                flex: 3,
                child: DropdownButtonFormField<String>(
                  isExpanded: true,
                  value: types.contains(_corrTypeFilter) ? _corrTypeFilter : 'All Types',
                  decoration: const InputDecoration(labelText: 'Filter Transaction Type', contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 10)),
                  items: types.map((t) => DropdownMenuItem(value: t, child: Text(t, style: const TextStyle(fontSize: 13)))).toList(),
                  onChanged: (v) => setState(() {
                    _corrTypeFilter = v ?? 'All Types';
                    _corrPage = 1;
                  }),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                flex: 4,
                child: TextField(
                  controller: _corrSearchCtrl,
                  decoration: InputDecoration(
                    labelText: 'Search Ref / Reason',
                    hintText: 'Type reference or note...',
                    contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                    suffixIcon: _corrSearchCtrl.text.isNotEmpty
                        ? IconButton(icon: const Icon(Icons.clear, size: 16), onPressed: () => setState(() {
                            _corrSearchCtrl.clear();
                            _corrPage = 1;
                          }))
                        : null,
                  ),
                  onChanged: (_) => setState(() => _corrPage = 1),
                ),
              ),
            ],
          ),
        const SizedBox(height: 12),
        Divider(color: tokens.borderSubtle, height: 1),
        const SizedBox(height: 12),

        // Batch controls
        if (isMobile)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
              color: tokens.surfaceSubtle,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: tokens.borderSubtle),
            ),
            child: Row(
              children: [
                Checkbox(
                  value: filtered.isNotEmpty && _selectedCorrIds.containsAll(filtered.map((c) => c.id)),
                  visualDensity: VisualDensity.compact,
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  onChanged: (v) {
                    setState(() {
                      if (v == true) {
                        _selectedCorrIds.addAll(filtered.map((c) => c.id));
                      } else {
                        _selectedCorrIds.removeAll(filtered.map((c) => c.id));
                      }
                    });
                  },
                ),
                const SizedBox(width: 4),
                Expanded(
                  child: Text(
                    'All (${filtered.length})',
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: tokens.textPrimary),
                  ),
                ),
                const SizedBox(width: 8),
                ElevatedButton(
                  onPressed: corrBatchDisabled ? null : () => _executeBatchApproveCorrections(filtered),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: tokens.brandPrimary,
                    foregroundColor: Colors.white,
                    disabledBackgroundColor: tokens.surfaceHover,
                    disabledForegroundColor: tokens.textMuted,
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    minimumSize: const Size(0, 30),
                  ),
                  child: Text(
                    _isProcessing ? '...' : 'Approve (${_selectedCorrIds.length})',
                    style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 11.5),
                  ),
                ),
              ],
            ),
          )
        else
          Row(
            children: [
              Checkbox(
                value: filtered.isNotEmpty && _selectedCorrIds.containsAll(filtered.map((c) => c.id)),
                onChanged: (v) {
                  setState(() {
                    if (v == true) {
                      _selectedCorrIds.addAll(filtered.map((c) => c.id));
                    } else {
                      _selectedCorrIds.removeAll(filtered.map((c) => c.id));
                    }
                  });
                },
              ),
              Text('Select All (${filtered.length})', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w500, color: tokens.textPrimary)),
              const Spacer(),
              ElevatedButton(
                onPressed: corrBatchDisabled ? null : () => _executeBatchApproveCorrections(filtered),
                style: ElevatedButton.styleFrom(
                  backgroundColor: tokens.brandPrimary,
                  foregroundColor: Colors.white,
                  disabledBackgroundColor: tokens.surfaceHover,
                  disabledForegroundColor: tokens.textMuted,
                  padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                ),
                child: Text(
                  _isProcessing ? 'Processing...' : 'Approve Selected Reversals',
                  style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
                ),
              ),
            ],
          ),
        const SizedBox(height: 14),

        // Cards list
        if (filtered.isEmpty)
          isMobile
              ? const IcareCompactEmptyState(
                  icon: Icons.filter_list_off,
                  title: 'No matching corrections',
                )
              : Container(
                  padding: const EdgeInsets.all(24),
                  decoration: BoxDecoration(color: tokens.surfaceSubtle, borderRadius: BorderRadius.circular(8)),
                  child: Center(
                    child: Text(
                      'No pending error correction requests matching the selected filters.',
                      style: TextStyle(color: tokens.textMuted, fontSize: 13),
                    ),
                  ),
                )
        else if (isMobile)
          IcareGroupedListCard(
            dividerIndent: 14,
            dividerEndIndent: 14,
            children: pagedCorrs.map((corr) {
              final isChecked = _selectedCorrIds.contains(corr.id);
              final rRef = corr.recordId.length >= 8 ? corr.recordId.substring(0, 8) : corr.recordId;

              return Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        Checkbox(
                          value: isChecked,
                          visualDensity: VisualDensity.compact,
                          materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          onChanged: (v) {
                            setState(() {
                              if (v == true) {
                                _selectedCorrIds.add(corr.id);
                              } else {
                                _selectedCorrIds.remove(corr.id);
                              }
                            });
                          },
                        ),
                        const SizedBox(width: 4),
                        Container(
                          width: 34,
                          height: 34,
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: tokens.warningBg,
                            shape: BoxShape.circle,
                          ),
                          child: Icon(
                            Icons.build_circle_outlined,
                            size: 18,
                            color: tokens.warningText,
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '${corr.recordType} #$rRef',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontWeight: FontWeight.w700,
                                  fontSize: 13.5,
                                  color: tokens.textPrimary,
                                ),
                              ),
                              const SizedBox(height: 1.5),
                              Text(
                                [
                                  if (corr.clientName != null && corr.clientName!.isNotEmpty) corr.clientName!,
                                  corr.requestedBy,
                                  if (corr.reason.trim().isNotEmpty) corr.reason.trim(),
                                ].join(' · '),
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
                              CurrencyFormatter.format(corr.amount),
                              style: bmTabularStyle(
                                fontWeight: FontWeight.w800,
                                fontSize: 13.5,
                                color: tokens.dangerText,
                              ),
                            ),
                            const SizedBox(height: 3),
                            const IcareStatusBadge(
                              label: 'Pending',
                              variant: IcareBadgeVariant.warning,
                              showDot: false,
                            ),
                          ],
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton(
                            onPressed: _isProcessing ? null : () => _rejectSingleCorrection(corr),
                            style: OutlinedButton.styleFrom(
                              side: BorderSide(color: tokens.borderStrong),
                              minimumSize: const Size(0, 44),
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                            ),
                            child: Text('Reject', style: TextStyle(color: tokens.textSecondary, fontSize: 12.5, fontWeight: FontWeight.w700)),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: ElevatedButton(
                            onPressed: _isProcessing ? null : () => _approveSingleCorrection(corr),
                            style: ElevatedButton.styleFrom(
                              backgroundColor: tokens.brandPrimary,
                              foregroundColor: Colors.white,
                              disabledBackgroundColor: tokens.surfaceHover,
                              disabledForegroundColor: tokens.textMuted,
                              minimumSize: const Size(0, 44),
                              elevation: 0,
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                            ),
                            child: const Text('Approve', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700)),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              );
            }).toList(),
          )
        else
          ListView.separated(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            itemCount: pagedCorrs.length,
            separatorBuilder: (_, __) => const SizedBox(height: 8),
            itemBuilder: (context, idx) {
              final corr = pagedCorrs[idx];
              final isChecked = _selectedCorrIds.contains(corr.id);
              final rRef = corr.recordId.length >= 8 ? corr.recordId.substring(0, 8) : corr.recordId;

              return Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: tokens.surface,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: tokens.borderSubtle),
                ),
                child: Row(
                  children: [
                    Checkbox(
                      value: isChecked,
                      onChanged: (v) {
                        setState(() {
                          if (v == true) {
                            _selectedCorrIds.add(corr.id);
                          } else {
                            _selectedCorrIds.remove(corr.id);
                          }
                        });
                      },
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      flex: 5,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Wrap(
                            spacing: 8,
                            runSpacing: 4,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              Text('[${corr.recordType}]', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14, color: tokens.textPrimary)),
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                decoration: BoxDecoration(color: tokens.surfaceHover, borderRadius: BorderRadius.circular(4)),
                                child: Text('Ref: #$rRef', style: bmTabularStyle(fontSize: 11, fontWeight: FontWeight.w600, color: tokens.textSecondary)),
                              ),
                              Text(
                                CurrencyFormatter.format(corr.amount),
                                style: bmTabularStyle(fontWeight: FontWeight.w800, fontSize: 13.5, color: tokens.dangerText),
                              ),
                              if (corr.clientName != null && corr.clientName!.isNotEmpty)
                                Text(
                                  '• ${corr.clientName!} ${corr.clientCode != null && corr.clientCode!.isNotEmpty ? "(${corr.clientCode})" : ""}',
                                  style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: tokens.textPrimary),
                                ),
                            ],
                          ),
                          const SizedBox(height: 4),
                          Text('Requested by: ${corr.requestedBy} • Submitted: ${corr.createdAt ?? ""}', style: TextStyle(fontSize: 12, color: tokens.textMuted)),
                          const SizedBox(height: 2),
                          Text('Reason: ${corr.reason}', style: TextStyle(fontSize: 12, fontStyle: FontStyle.italic, color: tokens.textSecondary)),
                        ],
                      ),
                    ),
                    const Expanded(
                      flex: 2,
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: IcareStatusBadge(
                          label: 'Pending Approval',
                          variant: IcareBadgeVariant.warning,
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    ElevatedButton(
                      onPressed: _isProcessing ? null : () => _approveSingleCorrection(corr),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: tokens.brandPrimary,
                        foregroundColor: Colors.white,
                        disabledBackgroundColor: tokens.surfaceHover,
                        disabledForegroundColor: tokens.textMuted,
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                      ),
                      child: const Text('Approve', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                    ),
                    const SizedBox(width: 8),
                    OutlinedButton(
                      onPressed: _isProcessing ? null : () => _rejectSingleCorrection(corr),
                      style: OutlinedButton.styleFrom(
                        side: BorderSide(color: tokens.borderStrong),
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                      ),
                      child: Text('Reject', style: TextStyle(color: tokens.textSecondary, fontSize: 12)),
                    ),
                  ],
                ),
              );
            },
          ),
        _buildApprovalPaginationBar(
          currentPage: _corrPage,
          totalCount: filtered.length,
          pageSize: pSize,
          onPageChanged: (newPage) => setState(() => _corrPage = newPage),
        ),
      ],
    );
  }

  // ==========================================
  // SECTION A: BRANCH SUMMARY (4 KPI CARDS)
  // ==========================================
  Widget _buildBranchSummary(BranchSummaryModel bs) {
    final tokens = IcareSurfaceTokens.of(context);
    final c1 = _buildMetricCard(
      'Active Clients',
      '${bs.activeClients}',
      icon: Icons.people_alt_outlined,
      accentColor: tokens.infoDot,
      subtitle: 'Registered Borrowers',
    );
    final c2 = _buildMetricCard(
      'Active Savings',
      CurrencyFormatter.format(bs.activeSavings),
      icon: Icons.savings_outlined,
      accentColor: tokens.brandPrimary,
      subtitle: 'Client Vault Savings',
    );
    final c3 = _buildMetricCard(
      'Collection Today',
      CurrencyFormatter.format(bs.collectionToday),
      icon: Icons.payments_outlined,
      accentColor: tokens.successDot,
      isGrand: true,
      subtitle: 'Daily Cash Inflow',
    );
    final parVal = bs.parPct > 0 ? bs.parPct : parseParPct(bs.par);
    final parBand = classifyParHealth(parVal);
    final c4 = _buildMetricCard(
      'Portfolio at Risk (PAR)',
      bs.par,
      icon: parBand.isHealthy ? Icons.verified_user_outlined : Icons.warning_amber_rounded,
      accentColor: parBand.dotColor(tokens),
      deltaColor: parBand.textColor(tokens),
      subtitle: bs.overdueRecovered > 0
          ? '${parBand.label} • Rec ${CurrencyFormatter.format(bs.overdueRecovered)}'
          : '${parBand.label} • ${parBand.rangeHint}',
    );

    return LayoutBuilder(
      builder: (context, constraints) {
        final w = constraints.maxWidth;
        if (w < 600) {
          return Column(
            children: [
              IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [Expanded(child: c1), const SizedBox(width: 10), Expanded(child: c2)],
                ),
              ),
              const SizedBox(height: 10),
              IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [Expanded(child: c3), const SizedBox(width: 10), Expanded(child: c4)],
                ),
              ),
            ],
          );
        } else if (w < 900) {
          return Column(
            children: [
              IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [Expanded(child: c1), const SizedBox(width: 12), Expanded(child: c2)],
                ),
              ),
              const SizedBox(height: 12),
              IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [Expanded(child: c3), const SizedBox(width: 12), Expanded(child: c4)],
                ),
              ),
            ],
          );
        }
        return IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(child: c1),
              const SizedBox(width: 14),
              Expanded(child: c2),
              const SizedBox(width: 14),
              Expanded(child: c3),
              const SizedBox(width: 14),
              Expanded(child: c4),
            ],
          ),
        );
      },
    );
  }

  Widget _buildMetricCard(
    String label,
    String value, {
    Color? deltaColor,
    Color? accentColor,
    IconData? icon,
    String? subtitle,
    bool isGrand = false,
  }) {
    final tokens = IcareSurfaceTokens.of(context);
    final cardAccent = accentColor ?? (isGrand ? tokens.successDot : tokens.infoDot);
    return IcareMetricCard(
      label: label,
      value: value,
      delta: subtitle,
      icon: icon,
      topBorderColor: cardAccent,
      isFullEmerald: isGrand,
      statusTextColor: isGrand ? null : deltaColor,
    );
  }

  // ==========================================
  // SECTION B: OFFICER COLLECTION STATUS
  // ==========================================
  Widget _buildOfficerCollectionStatus(List<OfficerCollectionStatusModel> officers, bool isMobile) {
    final tokens = IcareSurfaceTokens.of(context);
    if (isMobile) {
      return IcareGroupedListCard(
        dividerIndent: 64,
        dividerEndIndent: 14,
        header: Padding(
          padding: const EdgeInsets.fromLTRB(14, 13, 14, 11),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(
                child: Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(6),
                      decoration: BoxDecoration(
                        color: tokens.infoBg,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Icon(Icons.badge_outlined, size: 16, color: tokens.infoDot),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Officer Collection Status',
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w800, color: tokens.textPrimary),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              IcareStatusBadge(
                label: '${officers.length} Officers',
                variant: IcareBadgeVariant.neutral,
                showDot: false,
              ),
            ],
          ),
        ),
        emptyState: const IcareCompactEmptyState(
          icon: Icons.badge_outlined,
          title: 'No officer activity today',
        ),
        children: officers.map((o) => _buildMobileOfficerStatusCard(o)).toList(),
      );
    }

    return IcareCard(
      padding: EdgeInsets.zero,
      topAccentColor: tokens.infoDot,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                  child: Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(6),
                        decoration: BoxDecoration(
                          color: tokens.infoBg,
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Icon(Icons.badge_outlined, size: 16, color: tokens.infoDot),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'Officer Collection Status',
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800, color: tokens.textPrimary),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                IcareStatusBadge(
                  label: '${officers.length} Officers',
                  variant: IcareBadgeVariant.neutral,
                  showDot: false,
                ),
              ],
            ),
          ),
          Divider(color: tokens.borderSubtle, height: 1),
          if (officers.isEmpty)
            Padding(
              padding: const EdgeInsets.all(28),
              child: Center(child: Text('No officer collection activity recorded for today.', style: TextStyle(color: tokens.textMuted, fontSize: 13))),
            )
          else
            Padding(
              padding: const EdgeInsets.all(12),
              child: IcareDataTable(
                minWidth: 780,
                columns: [
                  DataColumn(label: Text('Officer', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 12, color: tokens.textPrimary))),
                  DataColumn(label: Text('Scheduled Groups', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 12, color: tokens.textPrimary))),
                  DataColumn(label: Text('Expected', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 12, color: tokens.textPrimary))),
                  DataColumn(label: Text('Collected', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 12, color: tokens.textPrimary))),
                  DataColumn(label: Text('Outstanding', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 12, color: tokens.textPrimary))),
                  DataColumn(label: Text('Compliance %', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 12, color: tokens.textPrimary))),
                  DataColumn(label: Text('Closing Balance', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 12, color: tokens.textPrimary))),
                  DataColumn(label: Text('Status', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 12, color: tokens.textPrimary))),
                ],
                rows: officers.map((o) {
                  return DataRow(
                    cells: [
                      DataCell(
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Text(o.officer, style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13, color: tokens.textPrimary)),
                            Text(o.officerName, style: TextStyle(fontSize: 11, color: tokens.textMuted)),
                          ],
                        ),
                      ),
                      DataCell(
                        SizedBox(
                          width: 220,
                          child: Text(
                            o.scheduledGroups,
                            style: TextStyle(fontSize: 11.5, color: tokens.textSecondary),
                            overflow: TextOverflow.ellipsis,
                            maxLines: 2,
                          ),
                        ),
                      ),
                      DataCell(Text(CurrencyFormatter.format(o.expected), style: bmTabularStyle(fontSize: 12.5, fontWeight: FontWeight.w500, color: tokens.textPrimary))),
                      DataCell(Text(CurrencyFormatter.format(o.collected), style: bmTabularStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: tokens.successText))),
                      DataCell(Text(CurrencyFormatter.format(o.outstanding), style: bmTabularStyle(fontSize: 12.5, fontWeight: FontWeight.w500, color: tokens.dangerText))),
                      DataCell(
                        Text(
                          '${o.compliancePct.toStringAsFixed(1)}%',
                          style: bmTabularStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w700,
                            color: o.compliancePct >= 80 ? tokens.successText : tokens.dangerText,
                          ),
                        ),
                      ),
                      DataCell(Text(CurrencyFormatter.format(o.closingBalance), style: bmTabularStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: tokens.textPrimary))),
                      DataCell(IcareStatusBadge.fromStatus(o.status)),
                    ],
                  );
                }).toList(),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildMobileOfficerStatusCard(OfficerCollectionStatusModel o) {
    final tokens = IcareSurfaceTokens.of(context);
    final isHighCompliance = o.compliancePct >= 80.0;
    final isExpanded = _expandedOfficer == o.officer;
    final displayName = o.officerName.isNotEmpty ? o.officerName : o.officer;

    return Material(
      color: isExpanded
          ? tokens.surfaceHover.withValues(alpha: tokens.isDark ? 0.45 : 0.65)
          : Colors.transparent,
      child: InkWell(
        onTap: () {
          IcareFluidMotion.selectionHaptic(!IcareFluidMotion.isReduced(context));
          setState(() => _expandedOfficer = isExpanded ? null : o.officer);
        },
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Strict 2-line fintech anatomy
              Row(
                children: [
                  Container(
                    width: 38,
                    height: 38,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: isHighCompliance ? tokens.successBg : tokens.warningBg,
                      shape: BoxShape.circle,
                    ),
                    child: Text(
                      _bmMonogram(displayName),
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w800,
                        color: isHighCompliance ? tokens.successText : tokens.warningText,
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          displayName,
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w700,
                            color: tokens.textPrimary,
                            letterSpacing: -0.15,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '${o.officer} · Exp ${CurrencyFormatter.format(o.expected)}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: bmTabularStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w400,
                            color: tokens.textMuted,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 10),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        CurrencyFormatter.format(o.collected),
                        style: bmTabularStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w700,
                          color: tokens.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 3),
                      IcareStatusBadge(
                        label: '${o.compliancePct.toStringAsFixed(0)}%',
                        variant: isHighCompliance
                            ? IcareBadgeVariant.success
                            : IcareBadgeVariant.danger,
                        showDot: false,
                      ),
                    ],
                  ),
                  const SizedBox(width: 4),
                  Icon(
                    isExpanded ? Icons.keyboard_arrow_up : Icons.keyboard_arrow_down,
                    size: 18,
                    color: tokens.textMuted,
                  ),
                ],
              ),

              // Expandable Detail Body
              if (isExpanded) ...[
                const SizedBox(height: 10),
                Divider(color: tokens.borderSubtle, height: 0.8),
                const SizedBox(height: 10),

                // Scheduled Groups
                if (o.scheduledGroups.isNotEmpty && o.scheduledGroups != '—') ...[
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(Icons.groups_outlined, size: 13, color: tokens.textMuted),
                      const SizedBox(width: 4),
                      Expanded(
                        child: Text(
                          'Groups: ${o.scheduledGroups}',
                          style: TextStyle(fontSize: 11, color: tokens.textSecondary),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                ],

                // 3-Metric Summary
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: tokens.surface,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: tokens.borderSubtle, width: 0.75),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('Expected', style: TextStyle(fontSize: 10, color: tokens.textMuted)),
                            const SizedBox(height: 2),
                            Text(
                              CurrencyFormatter.format(o.expected),
                              style: bmTabularStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: tokens.textPrimary),
                            ),
                          ],
                        ),
                      ),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('Collected', style: TextStyle(fontSize: 10, color: tokens.textMuted)),
                            const SizedBox(height: 2),
                            Text(
                              CurrencyFormatter.format(o.collected),
                              style: bmTabularStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: tokens.successText),
                            ),
                          ],
                        ),
                      ),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('Outstanding', style: TextStyle(fontSize: 10, color: tokens.textMuted)),
                            const SizedBox(height: 2),
                            Text(
                              CurrencyFormatter.format(o.outstanding),
                              style: bmTabularStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: tokens.dangerText),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 8),

                // Footer Row: Status & Closing Balance
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Flexible(child: IcareStatusBadge.fromStatus(o.status)),
                    const SizedBox(width: 8),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text('Closing: ', style: TextStyle(fontSize: 10.5, color: tokens.textMuted)),
                        Text(
                          CurrencyFormatter.format(o.closingBalance),
                          style: bmTabularStyle(fontSize: 11.5, fontWeight: FontWeight.w800, color: tokens.textPrimary),
                        ),
                      ],
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  // ==========================================
  // SECTION C: BRANCH CASH POSITION (MASTER CASHBOOK)
  // ==========================================
  Widget _buildBranchCashPosition(BranchCashPositionModel cp) {
    final tokens = IcareSurfaceTokens.of(context);
    final isBalanced = cp.status == 'Balanced';

    final c1 = _buildMetricCard(
      'Opening Balance (B/F)',
      CurrencyFormatter.format(cp.openingBalance),
      icon: Icons.history_toggle_off_outlined,
      accentColor: tokens.textMuted,
      subtitle: 'Vault B/F Balance',
    );
    final c2 = _buildMetricCard(
      'Total Inflows',
      CurrencyFormatter.format(cp.cashIn),
      icon: Icons.south_west_outlined,
      accentColor: tokens.successDot,
      subtitle: 'Collections & Deposits',
    );
    final c3 = _buildMetricCard(
      'Total Outflows',
      CurrencyFormatter.format(cp.cashOut),
      icon: Icons.north_east_outlined,
      accentColor: tokens.dangerDot,
      subtitle: 'Disbursements & Costs',
    );
    final c4 = _buildMetricCard(
      'Closing Cash Balance',
      CurrencyFormatter.format(cp.closingBalance),
      icon: Icons.account_balance_wallet_outlined,
      accentColor: tokens.infoDot,
      isGrand: true,
      subtitle: 'Physical Vault Position',
    );

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: tokens.surface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: tokens.borderSubtle),
        boxShadow: tokens.isDark
            ? null
            : const [
                BoxShadow(color: Color(0x040F172A), blurRadius: 4, offset: Offset(0, 1)),
              ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(
                child: Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(6),
                      decoration: BoxDecoration(
                        color: tokens.brandSoftBg,
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Icon(Icons.account_balance_outlined, size: 16, color: tokens.brandPrimary),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Branch Cash Position (Master Cashbook)',
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800, color: tokens.textPrimary),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              IcareStatusBadge(
                label: cp.status,
                variant: isBalanced ? IcareBadgeVariant.success : IcareBadgeVariant.danger,
              ),
            ],
          ),
          const SizedBox(height: 14),

          // 4 Core Financial Cards
          LayoutBuilder(
            builder: (context, constraints) {
              final w = constraints.maxWidth;
              if (w < 600) {
                return Column(
                  children: [
                    IntrinsicHeight(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [Expanded(child: c1), const SizedBox(width: 10), Expanded(child: c2)],
                      ),
                    ),
                    const SizedBox(height: 10),
                    IntrinsicHeight(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [Expanded(child: c3), const SizedBox(width: 10), Expanded(child: c4)],
                      ),
                    ),
                  ],
                );
              } else if (w < 900) {
                return Column(
                  children: [
                    IntrinsicHeight(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [Expanded(child: c1), const SizedBox(width: 12), Expanded(child: c2)],
                      ),
                    ),
                    const SizedBox(height: 12),
                    IntrinsicHeight(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [Expanded(child: c3), const SizedBox(width: 12), Expanded(child: c4)],
                      ),
                    ),
                  ],
                );
              }
              return IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(child: c1),
                    const SizedBox(width: 14),
                    Expanded(child: c2),
                    const SizedBox(width: 14),
                    Expanded(child: c3),
                    const SizedBox(width: 14),
                    Expanded(child: c4),
                  ],
                ),
              );
            },
          ),
          const SizedBox(height: 12),

          // Live Branch Bank Reserve Summary Strip
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: tokens.surfaceSubtle,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: tokens.borderSubtle),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                  child: Row(
                    children: [
                      Icon(Icons.account_balance_rounded, size: 17, color: tokens.brandPrimary),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Branch Bank Position',
                              style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: tokens.textPrimary),
                            ),
                            Text(
                              'Net corporate transfers, bank disbursements & vault sweeps',
                              style: TextStyle(fontSize: 11, color: tokens.textMuted),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                Text(
                  CurrencyFormatter.format(cp.bankBalance),
                  style: bmTabularStyle(
                    fontSize: 14.5,
                    fontWeight: FontWeight.w800,
                    color: cp.bankBalance >= 0 ? tokens.textPrimary : tokens.dangerText,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),

          // Reconciliation Verification Banner
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: isBalanced ? tokens.successBg : tokens.dangerBg,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                color: isBalanced ? tokens.successBorder : tokens.dangerBorder,
              ),
            ),
            child: Row(
              children: [
                Icon(
                  isBalanced ? Icons.verified_outlined : Icons.warning_amber_rounded,
                  size: 18,
                  color: isBalanced ? tokens.successDot : tokens.dangerDot,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    isBalanced
                        ? 'Vault Cash is fully reconciled and balanced with the primary vault ledger. Variance: ${CurrencyFormatter.format(cp.difference)}'
                        : 'Reconciliation Variance Detected: Difference of ${CurrencyFormatter.format(cp.difference)}. Requires physical vault audit.',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: isBalanced ? tokens.successText : tokens.dangerText,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ==========================================
  // ACTION HANDLERS
  // ==========================================

  void _showErrorSnackBar(dynamic error, {String prefix = ''}) {
    if (!mounted) return;
    final tokens = IcareSurfaceTokens.of(context);
    final msg = AppErrorDetails.from(error).message;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          '$prefix$msg',
          style: TextStyle(color: tokens.dangerText, fontWeight: FontWeight.w600),
        ),
        backgroundColor: tokens.dangerBg,
      ),
    );
  }

  Future<void> _approveSingleLoan(String loanId, String clientName, DateTime date) async {
    IcareFluidMotion.lightImpactHaptic(!IcareFluidMotion.isReduced(context));
    if (IcareSpacing.isMobile(context)) {
      final dateLabel = DateFormat('d MMM yyyy').format(date);
      final confirm = await showIcareAdaptiveSheet<bool>(
        context: context,
        fitContent: true,
        desktopConstraints: const BoxConstraints(maxWidth: 440, maxHeight: 360),
        builder: (ctx, isDialog) {
          final tokens = IcareSurfaceTokens.of(ctx);
          return IcareSheetContainer(
            isDialog: isDialog,
            title: 'Approve Loan',
            metaLabel: '$clientName · $dateLabel',
            icon: Icons.verified_outlined,
            iconColor: tokens.successText,
            iconBg: tokens.successBg,
            body: Text(
              'Disburse this loan on $dateLabel?',
              style: TextStyle(fontSize: 13.5, color: tokens.textSecondary),
            ),
            secondaryAction: OutlinedButton(
              onPressed: () => Navigator.pop(ctx, false),
              style: IcareSheetContainer.secondaryButtonStyle(tokens, isDialog: isDialog),
              child: const Text('Cancel'),
            ),
            primaryAction: ElevatedButton(
              onPressed: () => Navigator.pop(ctx, true),
              style: IcareSheetContainer.primaryButtonStyle(
                tokens,
                backgroundColor: tokens.brandPrimary,
                isDialog: isDialog,
              ),
              child: const Text('Confirm Approval'),
            ),
          );
        },
      );
      if (confirm != true || !mounted) return;
    }

    setState(() => _isProcessing = true);
    try {
      final api = ref.read(bmApiServiceProvider);
      final res = await api.approveLoan(loanId: loanId, disbursementDate: DateFormat('yyyy-MM-dd').format(date));
      _showFlash(res['message']?.toString() ?? 'Loan approved & disbursed for $clientName!');
      _invalidateAllCashbookAndDashboardProviders();
    } catch (e) {
      _showErrorSnackBar(e, prefix: 'Approval failed: ');
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  Future<void> _rejectSingleLoan(String loanId, String clientName) async {
    IcareFluidMotion.lightImpactHaptic(!IcareFluidMotion.isReduced(context));
    String reason = 'Rejected by BM';
    if (IcareSpacing.isMobile(context)) {
      final reasonCtrl = TextEditingController();
      final confirm = await showIcareAdaptiveSheet<bool>(
        context: context,
        fitContent: true,
        desktopConstraints: const BoxConstraints(maxWidth: 440, maxHeight: 400),
        builder: (ctx, isDialog) {
          final tokens = IcareSurfaceTokens.of(ctx);
          final dangerFill = tokens.isDark ? tokens.dangerBorder : tokens.dangerText;
          return IcareSheetContainer(
            isDialog: isDialog,
            title: 'Reject Loan',
            metaLabel: clientName,
            icon: Icons.cancel_outlined,
            iconColor: tokens.dangerText,
            iconBg: tokens.dangerBg,
            body: TextField(
              controller: reasonCtrl,
              decoration: const InputDecoration(
                labelText: 'Rejection Reason',
                hintText: 'Optional note',
              ),
            ),
            secondaryAction: OutlinedButton(
              onPressed: () => Navigator.pop(ctx, false),
              style: IcareSheetContainer.secondaryButtonStyle(tokens, isDialog: isDialog),
              child: const Text('Cancel'),
            ),
            primaryAction: ElevatedButton(
              onPressed: () => Navigator.pop(ctx, true),
              style: IcareSheetContainer.primaryButtonStyle(
                tokens,
                backgroundColor: dangerFill,
                isDialog: isDialog,
              ),
              child: const Text('Confirm Rejection'),
            ),
          );
        },
      );
      final trimmed = reasonCtrl.text.trim();
      reasonCtrl.dispose();
      if (confirm != true || !mounted) return;
      if (trimmed.isNotEmpty) reason = trimmed;
    }

    setState(() => _isProcessing = true);
    try {
      final api = ref.read(bmApiServiceProvider);
      final res = await api.rejectLoan(loanId: loanId, reason: reason);
      _showFlash(res['message']?.toString() ?? 'Loan rejected for $clientName.');
      _invalidateAllCashbookAndDashboardProviders();
    } catch (e) {
      _showErrorSnackBar(e, prefix: 'Rejection failed: ');
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  Future<void> _executeBatchApproveLoans(List<PendingLoanApprovalModel> loans) async {
    setState(() => _isProcessing = true);
    try {
      final api = ref.read(bmApiServiceProvider);
      final dateMap = <String, String>{};
      for (final id in _selectedLoanIds) {
        final d = _loanDatesMap[id] ?? _batchLoanDate;
        dateMap[id] = DateFormat('yyyy-MM-dd').format(d);
      }
      final res = await api.batchApproveLoans(
        loanIds: _selectedLoanIds.toList(),
        defaultDisbursementDate: DateFormat('yyyy-MM-dd').format(_batchLoanDate),
        loanDatesMap: dateMap,
      );
      _showFlash(res['message']?.toString() ?? 'Batch approved loans successfully.');
      _selectedLoanIds.clear();
      _invalidateAllCashbookAndDashboardProviders();
    } catch (e) {
      _showErrorSnackBar(e, prefix: 'Batch approval failed: ');
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  Future<void> _approveSingleWithdrawal(String id, String clientName, double amount, DateTime date) async {
    IcareFluidMotion.lightImpactHaptic(!IcareFluidMotion.isReduced(context));
    if (IcareSpacing.isMobile(context)) {
      final amtStr = CurrencyFormatter.format(amount);
      final dateLabel = DateFormat('d MMM yyyy').format(date);
      final confirm = await showIcareAdaptiveSheet<bool>(
        context: context,
        fitContent: true,
        desktopConstraints: const BoxConstraints(maxWidth: 440, maxHeight: 360),
        builder: (ctx, isDialog) {
          final tokens = IcareSurfaceTokens.of(ctx);
          return IcareSheetContainer(
            isDialog: isDialog,
            title: 'Approve Withdrawal',
            metaLabel: clientName,
            icon: Icons.savings_outlined,
            iconColor: tokens.successText,
            iconBg: tokens.successBg,
            body: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  amtStr,
                  style: bmTabularStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.w800,
                    color: tokens.textPrimary,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  'Operational date: $dateLabel',
                  style: TextStyle(fontSize: 12.5, color: tokens.textMuted),
                ),
              ],
            ),
            secondaryAction: OutlinedButton(
              onPressed: () => Navigator.pop(ctx, false),
              style: IcareSheetContainer.secondaryButtonStyle(tokens, isDialog: isDialog),
              child: const Text('Cancel'),
            ),
            primaryAction: ElevatedButton(
              onPressed: () => Navigator.pop(ctx, true),
              style: IcareSheetContainer.primaryButtonStyle(
                tokens,
                backgroundColor: tokens.brandPrimary,
                isDialog: isDialog,
              ),
              child: const Text('Confirm Approval'),
            ),
          );
        },
      );
      if (confirm != true || !mounted) return;
    }

    setState(() => _isProcessing = true);
    try {
      final api = ref.read(bmApiServiceProvider);
      final res = await api.approveWithdrawal(withdrawalId: id, operationalDate: DateFormat('yyyy-MM-dd').format(date));
      _showFlash(res['message']?.toString() ?? 'Withdrawal of ${CurrencyFormatter.format(amount)} for $clientName approved!');
      _invalidateAllCashbookAndDashboardProviders();
    } catch (e) {
      _showErrorSnackBar(e, prefix: 'Approval failed: ');
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  Future<void> _promptRejectWithdrawal(String id, String clientName) async {
    IcareFluidMotion.lightImpactHaptic(!IcareFluidMotion.isReduced(context));
    final reasonCtrl = TextEditingController();
    final shouldReject = await showIcareAdaptiveSheet<bool>(
      context: context,
      fitContent: true,
      desktopConstraints: const BoxConstraints(maxWidth: 440, maxHeight: 420),
      builder: (ctx, isDialog) {
        final tokens = IcareSurfaceTokens.of(ctx);
        final dangerFill = tokens.isDark ? tokens.dangerBorder : tokens.dangerText;
        return IcareSheetContainer(
          isDialog: isDialog,
          title: 'Reject Withdrawal',
          metaLabel: clientName,
          icon: Icons.cancel_outlined,
          iconColor: tokens.dangerText,
          iconBg: tokens.dangerBg,
          body: TextField(
            controller: reasonCtrl,
            decoration: const InputDecoration(
              labelText: 'Rejection Reason',
              hintText: 'Why is this rejected?',
            ),
          ),
          secondaryAction: OutlinedButton(
            onPressed: () => Navigator.pop(ctx, false),
            style: IcareSheetContainer.secondaryButtonStyle(tokens, isDialog: isDialog),
            child: const Text('Cancel'),
          ),
          primaryAction: ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: IcareSheetContainer.primaryButtonStyle(
              tokens,
              backgroundColor: dangerFill,
              isDialog: isDialog,
            ),
            child: const Text('Confirm Rejection'),
          ),
        );
      },
    );

    final rejectionText = reasonCtrl.text.trim();
    reasonCtrl.dispose();

    if (shouldReject == true) {
      setState(() => _isProcessing = true);
      try {
        final api = ref.read(bmApiServiceProvider);
        final res = await api.rejectWithdrawal(withdrawalId: id, reason: rejectionText.isEmpty ? 'Rejected by BM' : rejectionText);
        _showFlash(res['message']?.toString() ?? 'Withdrawal request rejected.');
        _invalidateAllCashbookAndDashboardProviders();
      } catch (e) {
        _showErrorSnackBar(e, prefix: 'Rejection failed: ');
      } finally {
        if (mounted) setState(() => _isProcessing = false);
      }
    }
  }

  Future<void> _executeBatchApproveWithdrawals(List<PendingWithdrawalApprovalModel> wrs) async {
    setState(() => _isProcessing = true);
    try {
      final api = ref.read(bmApiServiceProvider);
      final dateMap = <String, String>{};
      for (final id in _selectedWrIds) {
        final d = _wrDatesMap[id] ?? _batchWrDate;
        dateMap[id] = DateFormat('yyyy-MM-dd').format(d);
      }
      final res = await api.batchApproveWithdrawals(
        withdrawalIds: _selectedWrIds.toList(),
        defaultOperationalDate: DateFormat('yyyy-MM-dd').format(_batchWrDate),
        withdrawalDatesMap: dateMap,
      );
      _showFlash(res['message']?.toString() ?? 'Batch approved withdrawals successfully.');
      _selectedWrIds.clear();
      _invalidateAllCashbookAndDashboardProviders();
    } catch (e) {
      _showErrorSnackBar(e, prefix: 'Batch approval failed: ');
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  Future<void> _approveSingleCorrection(PendingCorrectionApprovalModel corr) async {
    IcareFluidMotion.lightImpactHaptic(!IcareFluidMotion.isReduced(context));
    final amtStr = CurrencyFormatter.format(corr.amount);
    final confirm = await showIcareAdaptiveSheet<bool>(
      context: context,
      fitContent: true,
      desktopConstraints: const BoxConstraints(maxWidth: 460, maxHeight: 540),
      builder: (ctx, isDialog) {
        final tokens = IcareSurfaceTokens.of(ctx);
        return IcareSheetContainer(
          isDialog: isDialog,
          title: 'Confirm Reversal',
          metaLabel: corr.recordType,
          icon: Icons.build_circle_outlined,
          iconColor: tokens.warningText,
          iconBg: tokens.warningBg,
          body: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (corr.clientName != null && corr.clientName!.isNotEmpty) ...[
                Text(
                  '${corr.clientName!}${corr.clientCode != null && corr.clientCode!.isNotEmpty ? " (${corr.clientCode})" : ""}',
                  style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700, color: tokens.textPrimary),
                ),
                const SizedBox(height: 4),
              ],
              Text(
                amtStr,
                style: bmTabularStyle(fontSize: 22, fontWeight: FontWeight.w800, color: tokens.dangerText),
              ),
              if (corr.reason.trim().isNotEmpty) ...[
                const SizedBox(height: 6),
                Text(
                  'Reason: ${corr.reason}',
                  style: TextStyle(fontSize: 12.5, color: tokens.textSecondary),
                ),
              ],
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: tokens.warningBg,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Icons.info_outline, size: 16, color: tokens.warningText),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        isDialog
                            ? 'Approving this reversal will adjust $amtStr from Vault Cash. Ensure physical cash has been counted and aligned.'
                            : 'Adjusts Vault Cash by $amtStr',
                        style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: tokens.warningText),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          secondaryAction: OutlinedButton(
            onPressed: () => Navigator.pop(ctx, false),
            style: IcareSheetContainer.secondaryButtonStyle(tokens, isDialog: isDialog),
            child: const Text('Cancel'),
          ),
          primaryAction: ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: IcareSheetContainer.primaryButtonStyle(tokens, isDialog: isDialog),
            child: const Text('Approve Reversal'),
          ),
        );
      },
    );

    if (confirm != true) return;

    setState(() => _isProcessing = true);
    try {
      final api = ref.read(bmApiServiceProvider);
      final res = await api.approveCorrection(correctionId: corr.id);
      _showFlash(res['message']?.toString() ?? 'Reversal approved and posted cleanly!');
      _invalidateAllCashbookAndDashboardProviders();
    } catch (e) {
      _showErrorSnackBar(e, prefix: 'Approval failed: ');
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  Future<void> _rejectSingleCorrection(PendingCorrectionApprovalModel corr) async {
    IcareFluidMotion.lightImpactHaptic(!IcareFluidMotion.isReduced(context));
    final reasonCtrl = TextEditingController();
    final shortRef = corr.recordId.length >= 8 ? corr.recordId.substring(0, 8) : corr.recordId;
    final confirm = await showIcareAdaptiveSheet<bool>(
      context: context,
      fitContent: true,
      desktopConstraints: const BoxConstraints(maxWidth: 460, maxHeight: 460),
      builder: (ctx, isDialog) {
        final tokens = IcareSurfaceTokens.of(ctx);
        final dangerFill = tokens.isDark ? tokens.dangerBorder : tokens.dangerText;
        return IcareSheetContainer(
          isDialog: isDialog,
          title: 'Reject Reversal',
          metaLabel: '${corr.recordType} · #$shortRef',
          icon: Icons.cancel_outlined,
          iconColor: tokens.dangerText,
          iconBg: tokens.dangerBg,
          body: TextField(
            controller: reasonCtrl,
            decoration: const InputDecoration(
              labelText: 'Rejection Reason',
              hintText: 'Optional note',
            ),
          ),
          secondaryAction: OutlinedButton(
            onPressed: () => Navigator.pop(ctx, false),
            style: IcareSheetContainer.secondaryButtonStyle(tokens, isDialog: isDialog),
            child: const Text('Cancel'),
          ),
          primaryAction: ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: IcareSheetContainer.primaryButtonStyle(
              tokens,
              backgroundColor: dangerFill,
              isDialog: isDialog,
            ),
            child: const Text('Reject Request'),
          ),
        );
      },
    );

    final rejectionText = reasonCtrl.text.trim();
    reasonCtrl.dispose();

    if (confirm != true) return;

    setState(() => _isProcessing = true);
    try {
      final api = ref.read(bmApiServiceProvider);
      final res = await api.rejectCorrection(
        correctionId: corr.id,
        reason: rejectionText.isNotEmpty ? rejectionText : 'Rejected by BM',
      );
      _showFlash(res['message']?.toString() ?? 'Reversal rejected.');
      _invalidateAllCashbookAndDashboardProviders();
    } catch (e) {
      _showErrorSnackBar(e, prefix: 'Rejection failed: ');
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  Future<void> _executeBatchApproveCorrections(List<PendingCorrectionApprovalModel> corrs) async {
    IcareFluidMotion.lightImpactHaptic(!IcareFluidMotion.isReduced(context));
    final selectedCorrs = corrs.where((c) => _selectedCorrIds.contains(c.id)).toList();
    final totalAmount = selectedCorrs.fold<double>(0.0, (sum, c) => sum + c.amount);
    final amtStr = CurrencyFormatter.format(totalAmount);

    final confirm = await showIcareAdaptiveSheet<bool>(
      context: context,
      fitContent: true,
      desktopConstraints: const BoxConstraints(maxWidth: 460, maxHeight: 460),
      builder: (ctx, isDialog) {
        final tokens = IcareSurfaceTokens.of(ctx);
        return IcareSheetContainer(
          isDialog: isDialog,
          title: 'Approve Reversals',
          metaLabel: '${selectedCorrs.length} selected · $amtStr',
          icon: Icons.done_all_rounded,
          iconColor: tokens.warningText,
          iconBg: tokens.warningBg,
          body: Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: tokens.warningBg,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.info_outline, size: 16, color: tokens.warningText),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    isDialog
                        ? 'Batch approval will adjust $amtStr from Vault Cash. Please verify all physical cash receipts before proceeding.'
                        : 'Adjusts Vault Cash by $amtStr',
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: tokens.warningText),
                  ),
                ),
              ],
            ),
          ),
          secondaryAction: OutlinedButton(
            onPressed: () => Navigator.pop(ctx, false),
            style: IcareSheetContainer.secondaryButtonStyle(tokens, isDialog: isDialog),
            child: const Text('Cancel'),
          ),
          primaryAction: ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: IcareSheetContainer.primaryButtonStyle(tokens, isDialog: isDialog),
            child: const Text('Confirm Batch'),
          ),
        );
      },
    );

    if (confirm != true) return;

    setState(() => _isProcessing = true);
    try {
      final api = ref.read(bmApiServiceProvider);
      final res = await api.batchApproveCorrections(correctionIds: _selectedCorrIds.toList());
      _showFlash(res['message']?.toString() ?? 'Batch approved reversals successfully.');
      _selectedCorrIds.clear();
      _invalidateAllCashbookAndDashboardProviders();
    } catch (e) {
      _showErrorSnackBar(e, prefix: 'Batch approval failed: ');
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }
}
