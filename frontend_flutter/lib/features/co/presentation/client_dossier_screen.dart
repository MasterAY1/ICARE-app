import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/auth_controller.dart';
import '../../../core/auth/auth_state.dart';
import '../../../core/errors/app_error_formatter.dart';
import '../../../core/theme/icare_motion.dart';
import '../../../core/theme/icare_spacing.dart';
import '../../../core/theme/icare_theme_tokens.dart';
import '../../../core/theme/icare_typography.dart';
import '../../../core/utils/currency_formatter.dart';
import '../../../core/widgets/icare_card.dart';
import '../../../core/widgets/icare_fintech_mobile_widgets.dart';
import '../../../core/widgets/icare_grouped_list_card.dart';
import '../../../core/widgets/icare_section_header.dart';
import '../../../core/widgets/icare_sheet_container.dart';
import '../../../core/widgets/icare_skeleton_loader.dart';
import '../../../core/widgets/icare_status_badge.dart';
import '../data/datasources/co_api_service.dart';
import 'portfolio_overview_screen.dart';
import 'widgets/co_shared_widgets.dart';

/// Shared modern mobile-first 360-degree Client Dossier screen.
///
/// Dedicated side-menu module for Credit Officers (CO) and Branch Managers (BM).
/// Reuses existing portfolio & dossier providers with zero backend contract drift.
class ClientDossierScreen extends ConsumerStatefulWidget {
  const ClientDossierScreen({super.key});

  @override
  ConsumerState<ClientDossierScreen> createState() => _ClientDossierScreenState();
}

class _ClientDossierScreenState extends ConsumerState<ClientDossierScreen> {
  bool _hideBalances = false;
  bool _hideCancelledTransactions = true;

  // Desktop inline form states
  String _targetStatus = 'Inactive (Savings Only)';
  final TextEditingController _statusReasonCtrl = TextEditingController();
  bool _isSubmittingStatus = false;

  String? _selectedRepaymentForReversal;
  final TextEditingController _reversalReasonCtrl = TextEditingController();
  bool _isSubmittingReversal = false;

  static const _subtabs = <({String key, String mobileLabel, IconData icon})>[
    (key: 'Customer Profile', mobileLabel: 'Profile', icon: Icons.badge_outlined),
    (key: 'Loan History', mobileLabel: 'Loans', icon: Icons.history_edu_outlined),
    (key: 'Loan Schedule', mobileLabel: 'Schedule', icon: Icons.calendar_month_outlined),
    (key: 'Repayment Ledger', mobileLabel: 'Repayments', icon: Icons.receipt_long_outlined),
    (key: 'Savings Ledger', mobileLabel: 'Savings', icon: Icons.account_balance_wallet_outlined),
    (key: 'Collection History', mobileLabel: 'Compliance', icon: Icons.event_available_outlined),
    (key: 'Risk Rating', mobileLabel: 'Risk', icon: Icons.verified_outlined),
    (key: 'Lifecycle Status', mobileLabel: 'Status', icon: Icons.sync_alt_outlined),
    (key: 'Audit Trail', mobileLabel: 'Audit', icon: Icons.security_outlined),
  ];

  @override
  void dispose() {
    _statusReasonCtrl.dispose();
    _reversalReasonCtrl.dispose();
    super.dispose();
  }

  String _monogram(String name) {
    final parts = name.trim().split(RegExp(r'\s+')).where((e) => e.isNotEmpty).toList();
    if (parts.isEmpty) return 'CL';
    if (parts.length == 1) {
      return parts.first.substring(0, parts.first.length >= 2 ? 2 : 1).toUpperCase();
    }
    return '${parts.first[0]}${parts[1][0]}'.toUpperCase();
  }

  String _cleanLifecycleLabel(String rawStatus) {
    const uuidToStatus = {
      '11111111-1111-1111-1111-111111110001': 'Registered',
      '11111111-1111-1111-1111-111111110002': 'Pending Loan',
      '11111111-1111-1111-1111-111111110003': 'On Loan',
      '11111111-1111-1111-1111-111111110004': 'Completed',
      '11111111-1111-1111-1111-111111110005': 'Dormant',
      '11111111-1111-1111-1111-111111110006': 'Inactive (Savings Only)',
      '11111111-1111-1111-1111-111111110007': 'Closed',
      '11111111-1111-1111-1111-111111110008': 'Suspended',
      '11111111-1111-1111-1111-111111110009': 'Defaulter',
    };
    final mapped = uuidToStatus[rawStatus] ?? rawStatus;
    return mapped.length > 26 ? 'On Loan' : mapped;
  }

  IcareBadgeVariant _lifecycleVariant(String rawStatus) {
    final s = _cleanLifecycleLabel(rawStatus).toUpperCase();
    if (s.contains('ON LOAN') || s.contains('COMPLETED')) return IcareBadgeVariant.success;
    if (s.contains('REGISTERED') || s.contains('PENDING')) return IcareBadgeVariant.info;
    if (s.contains('SAVINGS ONLY') || s.contains('INACTIVE')) return IcareBadgeVariant.warning;
    if (s.contains('DORMANT') || s.contains('SUSPENDED') || s.contains('DEFAULTER')) {
      return IcareBadgeVariant.danger;
    }
    return IcareBadgeVariant.neutral;
  }

  IcareBadgeVariant _statusVariant(String status) {
    final s = status.toUpperCase();
    if (s.contains('ACTIVE') || s.contains('PAID') || s.contains('FULL') || s.contains('POSTED')) {
      return IcareBadgeVariant.success;
    }
    if (s.contains('COMPLETED') || s.contains('SETTLED')) return IcareBadgeVariant.info;
    if (s.contains('OVERDUE') || s.contains('DEFAULT') || s.contains('MISSED')) {
      return IcareBadgeVariant.danger;
    }
    if (s.contains('REVERSED') || s.contains('CANCELLED') || s.contains('PARTIAL')) {
      return IcareBadgeVariant.warning;
    }
    return IcareBadgeVariant.neutral;
  }

  @override
  Widget build(BuildContext context) {
    final isMobile = IcareSpacing.isMobile(context);
    final tokens = IcareSurfaceTokens.of(context);
    final filterKey = defaultCurrentMonthPortfolioFilterKey();
    final portfolioAsync = ref.watch(portfolioDataProvider(filterKey));
    final selectedCode = ref.watch(selectedClientCodeProvider);

    final clientCodes = (portfolioAsync.valueOrNull?['client_codes'] as List<dynamic>?)
            ?.map((e) => e.toString())
            .toList() ??
        const <String>[];
    final clientLookup = portfolioAsync.valueOrNull?['client_lookup'] as Map<String, dynamic>? ??
        const <String, dynamic>{};

    final activeCode = (selectedCode != null && selectedCode.isNotEmpty)
        ? selectedCode
        : (clientCodes.isNotEmpty ? clientCodes.first : null);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (!isMobile) ...[
          const IcareSectionHeader(title: 'Client Dossier & 360° Inquiry'),
          const SizedBox(height: 12),
        ],
        _buildClientSelectorBar(
          tokens: tokens,
          isMobile: isMobile,
          activeCode: activeCode,
          clientCodes: clientCodes,
          clientLookup: clientLookup,
          isLoadingList: portfolioAsync.isLoading && clientCodes.isEmpty,
        ),
        SizedBox(height: isMobile ? 12 : 16),
        if (portfolioAsync.isLoading && activeCode == null)
          const IcareDashboardSkeleton()
        else if (portfolioAsync.hasError && activeCode == null)
          CoInlineErrorCard(
            error: portfolioAsync.error!,
            onRetry: () => ref.invalidate(portfolioDataProvider(filterKey)),
          )
        else if (activeCode == null)
          IcareCard(
            padding: const EdgeInsets.symmetric(vertical: 32, horizontal: 16),
            child: const IcareCompactEmptyState(
              icon: Icons.person_search_outlined,
              title: 'No client accounts available',
            ),
          )
        else
          _buildDossierDrilldown(activeCode, isMobile: isMobile),
      ],
    );
  }

  Widget _buildClientSelectorBar({
    required IcareSurfaceTokens tokens,
    required bool isMobile,
    required String? activeCode,
    required List<String> clientCodes,
    required Map<String, dynamic> clientLookup,
    required bool isLoadingList,
  }) {
    final activeLabel = activeCode != null
        ? (clientLookup[activeCode]?.toString() ?? activeCode)
        : (isLoadingList ? 'Loading accounts...' : 'Select client');
    final displayName = activeLabel.contains('(')
        ? activeLabel.split('(').first.trim()
        : activeLabel;

    return IcareCard(
      padding: EdgeInsets.symmetric(
        horizontal: isMobile ? 12 : 16,
        vertical: isMobile ? 10 : 12,
      ),
      child: Row(
        children: [
          Container(
            width: 38,
            height: 38,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: tokens.brandSoftBg,
              shape: BoxShape.circle,
            ),
            child: Text(
              activeCode == null ? 'CD' : _monogram(displayName),
              style: TextStyle(
                fontSize: 12,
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
                Text(
                  activeCode == null ? 'Client Directory' : displayName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w800,
                    color: tokens.textPrimary,
                  ),
                ),
                const SizedBox(height: 1.5),
                Text(
                  activeCode ?? '${clientCodes.length} accounts in scope',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    color: tokens.textMuted,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          FilledButton.tonalIcon(
            key: const Key('dossier_switch_client_btn'),
            onPressed: clientCodes.isEmpty
                ? null
                : () => _showClientPickerSheet(
                      activeCode: activeCode,
                      clientCodes: clientCodes,
                      clientLookup: clientLookup,
                    ),
            icon: Icon(Icons.search_rounded, size: 16, color: tokens.brandPrimary),
            label: Text(
              isMobile ? 'Switch' : 'Switch Client',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: tokens.brandPrimary,
              ),
            ),
            style: FilledButton.styleFrom(
              backgroundColor: tokens.brandSoftBg,
              elevation: 0,
              minimumSize: const Size(0, 38),
              padding: EdgeInsets.symmetric(horizontal: isMobile ? 12 : 14),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _showClientPickerSheet({
    required String? activeCode,
    required List<String> clientCodes,
    required Map<String, dynamic> clientLookup,
  }) {
    final searchCtrl = TextEditingController();
    return showIcareAdaptiveSheet<void>(
      context: context,
      enablePeekSnap: false,
      mobileHeightFactor: 0.85,
      desktopConstraints: const BoxConstraints(maxWidth: 520, maxHeight: 620),
      builder: (ctx, isDialog) {
        return StatefulBuilder(
          builder: (ctx, setSheetState) {
            final tokens = IcareSurfaceTokens.of(ctx);
            final query = searchCtrl.text.trim().toLowerCase();
            final filtered = clientCodes.where((code) {
              if (query.isEmpty) return true;
              final label = (clientLookup[code]?.toString() ?? code).toLowerCase();
              return label.contains(query) || code.toLowerCase().contains(query);
            }).toList();

            return IcareSheetContainer(
              isDialog: isDialog,
              title: 'Select Client',
              metaLabel: '${filtered.length} accounts',
              icon: Icons.person_search_outlined,
              scrollableBody: false,
              onClose: () => Navigator.of(ctx).pop(),
              body: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextField(
                    key: const Key('dossier_client_picker_search'),
                    controller: searchCtrl,
                    decoration: InputDecoration(
                      hintText: 'Search name or code',
                      prefixIcon: Icon(Icons.search_rounded, size: 18, color: tokens.textMuted),
                      suffixIcon: searchCtrl.text.isNotEmpty
                          ? IconButton(
                              icon: Icon(Icons.close_rounded, size: 16, color: tokens.textMuted),
                              onPressed: () {
                                searchCtrl.clear();
                                setSheetState(() {});
                              },
                            )
                          : null,
                    ),
                    onChanged: (_) => setSheetState(() {}),
                  ),
                  const SizedBox(height: 12),
                  Flexible(
                    child: filtered.isEmpty
                        ? const IcareCompactEmptyState(
                            icon: Icons.search_off_rounded,
                            title: 'No matching clients',
                          )
                        : SingleChildScrollView(
                            physics: const BouncingScrollPhysics(),
                            child: IcareGroupedListCard(
                              children: filtered.map((code) {
                                final rawLabel = clientLookup[code]?.toString() ?? code;
                                final isSel = code == activeCode;
                                return IcareGroupedListTile(
                                  leading: Container(
                                    width: 36,
                                    height: 36,
                                    alignment: Alignment.center,
                                    decoration: BoxDecoration(
                                      color: isSel ? tokens.brandPrimary : tokens.brandSoftBg,
                                      shape: BoxShape.circle,
                                    ),
                                    child: Text(
                                      _monogram(rawLabel),
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        fontWeight: FontWeight.w800,
                                        color: isSel ? Colors.white : tokens.brandPrimary,
                                      ),
                                    ),
                                  ),
                                  title: rawLabel,
                                  subtitle: code,
                                  trailing: isSel
                                      ? Icon(Icons.check_circle_rounded,
                                          size: 18, color: tokens.brandPrimary)
                                      : Icon(Icons.chevron_right_rounded,
                                          size: 18, color: tokens.textMuted),
                                  onTap: () {
                                    IcareFluidMotion.lightImpactHaptic(
                                      !IcareFluidMotion.isReduced(ctx),
                                    );
                                    ref.read(selectedClientCodeProvider.notifier).state = code;
                                    Navigator.of(ctx).pop();
                                  },
                                );
                              }).toList(),
                            ),
                          ),
                  ),
                ],
              ),
              primaryAction: SizedBox(
                width: double.infinity,
                child: OutlinedButton(
                  style: IcareSheetContainer.secondaryButtonStyle(tokens, isDialog: isDialog),
                  onPressed: () => Navigator.of(ctx).pop(),
                  child: const Text('Close'),
                ),
              ),
            );
          },
        );
      },
    ).whenComplete(searchCtrl.dispose);
  }

  Widget _buildDossierDrilldown(String clientCode, {required bool isMobile}) {
    final tokens = IcareSurfaceTokens.of(context);
    final dossierAsync = ref.watch(clientDossierDataProvider(clientCode));
    return dossierAsync.when(
      loading: () => const IcareListSkeleton(itemCount: 6),
      error: (err, _) => CoInlineErrorCard(
        error: err,
        onRetry: () => ref.invalidate(clientDossierDataProvider(clientCode)),
      ),
      data: (dossier) {
        final cInfo = dossier['customer_info'] as Map<String, dynamic>? ?? {};
        final gInfo = dossier['guarantor_info'] as Map<String, dynamic>? ?? {};
        final banner = dossier['executive_banner'] as Map<String, dynamic>? ?? {};
        final loans = dossier['loan_history'] as List<dynamic>? ?? [];
        final repayments = dossier['repayment_ledger'] as List<dynamic>? ?? [];
        final savings = dossier['savings_ledger'] as List<dynamic>? ?? [];
        final comp = dossier['collection_compliance'] as Map<String, dynamic>? ?? {};
        final compTable = (comp['compliance_table'] ?? comp['rows']) as List<dynamic>? ?? [];
        final loanSchedule = dossier['loan_schedule'] as List<dynamic>? ?? [];
        final riskRating = dossier['risk_rating'] as Map<String, dynamic>? ?? {};
        final creditHistory = dossier['credit_history'] as Map<String, dynamic>? ?? {};
        final overdueRecoveryHistory = dossier['overdue_recovery_history'] as List<dynamic>? ?? [];
        final lifecycle = dossier['lifecycle_status'] as Map<String, dynamic>? ?? {};
        final statusHistory = (dossier['status_history'] ?? lifecycle['history']) as List<dynamic>? ?? [];
        final auditTrail = (dossier['audit_trail'] ?? dossier['audit_history']) as List<dynamic>? ?? [];
        final name = cInfo['name']?.toString() ?? 'Client Profile';
        final subTab = ref.watch(clientDossierSubTabProvider);

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (isMobile)
              _buildMobileClientHero(tokens, name, clientCode, banner, lifecycle)
            else
              _buildDesktopClientHero(tokens, name, clientCode, banner),
            SizedBox(height: isMobile ? 14 : 18),
            _buildDossierSubTabBar(subTab, isMobile: isMobile),
            SizedBox(height: isMobile ? 14 : 16),
            if (subTab == 'Customer Profile')
              _buildCustomerProfileSubtab(cInfo, gInfo, isMobile: isMobile)
            else if (subTab == 'Loan History')
              _buildLoanHistorySubtab(loans, isMobile: isMobile)
            else if (subTab == 'Loan Schedule')
              _buildLoanScheduleSubtab(loanSchedule, isMobile: isMobile)
            else if (subTab == 'Repayment Ledger')
              _buildRepaymentLedgerSubtab(repayments, isMobile: isMobile)
            else if (subTab == 'Savings Ledger')
              _buildSavingsLedgerSubtab(savings, isMobile: isMobile)
            else if (subTab == 'Collection History')
              _buildCollectionHistorySubtab(comp, compTable, isMobile: isMobile)
            else if (subTab == 'Risk Rating')
              _buildRiskRatingSubtab(
                riskRating,
                creditHistory: creditHistory,
                recoveryHistory: overdueRecoveryHistory,
                isMobile: isMobile,
              )
            else if (subTab == 'Lifecycle Status')
              _buildLifecycleStatusSubtab(
                lifecycle,
                statusHistory,
                cInfo['client_id']?.toString() ?? cInfo['id']?.toString() ?? '',
                isMobile: isMobile,
              )
            else if (subTab == 'Audit Trail')
              _buildAuditTrailSubtab(auditTrail, isMobile: isMobile),
          ],
        );
      },
    );
  }

  Widget _buildMobileClientHero(
    IcareSurfaceTokens tokens,
    String name,
    String clientCode,
    Map<String, dynamic> banner,
    Map<String, dynamic> lifecycle,
  ) {
    final activeCred = (banner['total_active_credit'] as num?)?.toDouble() ?? 0.0;
    final outBal = (banner['outstanding_balance'] as num?)?.toDouble() ?? 0.0;
    final savingsBal = (banner['savings_balance'] as num?)?.toDouble() ?? 0.0;
    final statusRaw = (banner['account_status'] ?? lifecycle['current_status'] ?? 'Registered').toString();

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
            blurRadius: 14,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: Stack(
        children: [
          Positioned.fill(
            child: ClipRRect(
              borderRadius: IcareSpacing.roundedHeroMobile,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: RadialGradient(
                    center: const Alignment(0.9, -0.85),
                    radius: 1.15,
                    colors: [
                      Colors.white.withValues(alpha: tokens.isDark ? 0.08 : 0.14),
                      Colors.transparent,
                    ],
                  ),
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      width: 34,
                      height: 34,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.16),
                        shape: BoxShape.circle,
                      ),
                      child: Text(
                        _monogram(name),
                        style: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w800,
                          color: Colors.white,
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 14.5,
                              fontWeight: FontWeight.w800,
                              color: Colors.white,
                            ),
                          ),
                          Text(
                            '$clientCode · ${_cleanLifecycleLabel(statusRaw)}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 10.5,
                              fontWeight: FontWeight.w600,
                              color: tokens.heroLabelMuted,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 6),
                    Tooltip(
                      message: _hideBalances ? 'Show balances' : 'Hide balances',
                      child: Material(
                        color: Colors.white.withValues(alpha: 0.14),
                        shape: const CircleBorder(),
                        child: InkWell(
                          key: const Key('dossier_hero_privacy_toggle'),
                          customBorder: const CircleBorder(),
                          onTap: () {
                            IcareFluidMotion.lightImpactHaptic(
                              !IcareFluidMotion.isReduced(context),
                            );
                            setState(() => _hideBalances = !_hideBalances);
                          },
                          child: SizedBox(
                            width: 30,
                            height: 30,
                            child: Icon(
                              _hideBalances
                                  ? Icons.visibility_off_outlined
                                  : Icons.visibility_outlined,
                              size: 16,
                              color: Colors.white.withValues(alpha: 0.94),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Text(
                  'OUTSTANDING BALANCE',
                  style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w700,
                    color: tokens.heroLabelMuted,
                    letterSpacing: 0.6,
                  ),
                ),
                const SizedBox(height: 2),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text(
                    _hideBalances
                        ? '₦ ••••••'
                        : CurrencyFormatter.formatNaira(outBal, showDecimals: true),
                    style: IcareTypography.heroBalanceMobile.copyWith(
                      fontSize: 27,
                      color: outBal > 0 ? const Color(0xFFFEF08A) : Colors.white,
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: tokens.isDark ? 0.28 : 0.18),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: Colors.white.withValues(alpha: 0.10)),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Active Credit',
                              style: TextStyle(fontSize: 10, color: tokens.heroLabelMuted),
                            ),
                            FittedBox(
                              fit: BoxFit.scaleDown,
                              alignment: Alignment.centerLeft,
                              child: Text(
                                _hideBalances ? '••••' : CurrencyFormatter.formatNaira(activeCred),
                                style: const TextStyle(
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w800,
                                  color: Colors.white,
                                  fontFeatures: [FontFeature.tabularFigures()],
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      Container(
                        width: 1,
                        height: 26,
                        color: Colors.white.withValues(alpha: 0.16),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Savings Balance',
                              style: TextStyle(fontSize: 10, color: tokens.heroLabelMuted),
                            ),
                            FittedBox(
                              fit: BoxFit.scaleDown,
                              alignment: Alignment.centerLeft,
                              child: Text(
                                _hideBalances ? '••••' : CurrencyFormatter.formatNaira(savingsBal),
                                style: TextStyle(
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w800,
                                  color: tokens.heroAccent,
                                  fontFeatures: const [FontFeature.tabularFigures()],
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
          ),
        ],
      ),
    );
  }

  Widget _buildDesktopClientHero(
    IcareSurfaceTokens tokens,
    String name,
    String clientCode,
    Map<String, dynamic> banner,
  ) {
    final activeCred = (banner['total_active_credit'] as num?)?.toDouble() ?? 0.0;
    final outBal = (banner['outstanding_balance'] as num?)?.toDouble() ?? 0.0;
    final savingsBal = (banner['savings_balance'] as num?)?.toDouble() ?? 0.0;
    final statusRaw = banner['account_status']?.toString() ?? 'Unknown';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Container(
              width: 42,
              height: 42,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: tokens.brandSoftBg,
                shape: BoxShape.circle,
              ),
              child: Text(
                _monogram(name),
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w800,
                  color: tokens.brandPrimary,
                ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    name,
                    style: TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.w800,
                      color: tokens.textPrimary,
                      letterSpacing: -0.3,
                    ),
                  ),
                  Text(
                    clientCode,
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: tokens.textMuted,
                    ),
                  ),
                ],
              ),
            ),
            IcareStatusBadge(
              label: _cleanLifecycleLabel(statusRaw),
              variant: _lifecycleVariant(statusRaw),
            ),
          ],
        ),
        const SizedBox(height: 14),
        LayoutBuilder(
          builder: (context, constraints) {
            final c1 = _buildKpiCard(
              'Total Active Credit',
              CurrencyFormatter.formatNaira(activeCred),
              'Principal Net of Gap Fee',
              tokens.textPrimary,
              icon: Icons.credit_card_outlined,
            );
            final c2 = _buildKpiCard(
              'Outstanding Balance',
              CurrencyFormatter.formatNaira(outBal),
              'Unpaid Balance',
              tokens.dangerDot,
              isAlert: outBal > 0,
              icon: Icons.hourglass_bottom_outlined,
            );
            final c3 = _buildKpiCard(
              'Savings Balance',
              CurrencyFormatter.formatNaira(savingsBal),
              'Available Balance',
              tokens.brandPrimary,
              icon: Icons.savings_outlined,
            );
            final c4 = _buildKpiCard(
              'Account Status',
              _cleanLifecycleLabel(statusRaw),
              'Authoritative Standing',
              tokens.brandPrimaryDark,
              icon: Icons.verified_user_outlined,
            );
            if (constraints.maxWidth >= 900) {
              return IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(child: c1),
                    const SizedBox(width: 12),
                    Expanded(child: c2),
                    const SizedBox(width: 12),
                    Expanded(child: c3),
                    const SizedBox(width: 12),
                    Expanded(child: c4),
                  ],
                ),
              );
            }
            return Column(
              children: [
                Row(children: [Expanded(child: c1), const SizedBox(width: 12), Expanded(child: c2)]),
                const SizedBox(height: 12),
                Row(children: [Expanded(child: c3), const SizedBox(width: 12), Expanded(child: c4)]),
              ],
            );
          },
        ),
      ],
    );
  }

  Widget _buildDossierSubTabBar(String activeTab, {required bool isMobile}) {
    final tokens = IcareSurfaceTokens.of(context);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: tokens.surfaceSubtle,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: tokens.borderSubtle),
      ),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        physics: const BouncingScrollPhysics(),
        child: Row(
          children: _subtabs.map((tab) {
            final isSel = activeTab == tab.key;
            return Padding(
              padding: const EdgeInsets.only(right: 4),
              child: InkWell(
                key: Key('dossier_subtab_${tab.mobileLabel.toLowerCase()}'),
                onTap: () {
                  IcareFluidMotion.selectionHaptic(!IcareFluidMotion.isReduced(context));
                  ref.read(clientDossierSubTabProvider.notifier).state = tab.key;
                },
                borderRadius: BorderRadius.circular(10),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 160),
                  padding: EdgeInsets.symmetric(
                    horizontal: isMobile ? 12 : 14,
                    vertical: isMobile ? 8 : 9,
                  ),
                  decoration: BoxDecoration(
                    color: isSel ? tokens.surfaceElevated : Colors.transparent,
                    borderRadius: BorderRadius.circular(10),
                    boxShadow: isSel && !tokens.isDark
                        ? const [
                            BoxShadow(
                              color: Color(0x140F172A),
                              blurRadius: 6,
                              offset: Offset(0, 2),
                            ),
                          ]
                        : null,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        tab.icon,
                        size: 14,
                        color: isSel ? tokens.brandPrimary : tokens.textMuted,
                      ),
                      const SizedBox(width: 6),
                      Text(
                        isMobile ? tab.mobileLabel : tab.key,
                        maxLines: 1,
                        softWrap: false,
                        style: TextStyle(
                          fontSize: isMobile ? 11.5 : 12.5,
                          fontWeight: isSel ? FontWeight.w800 : FontWeight.w600,
                          color: isSel ? tokens.textPrimary : tokens.textMuted,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          }).toList(),
        ),
      ),
    );
  }

  // 1. Customer Profile Subtab
  Widget _buildCustomerProfileSubtab(
    Map<String, dynamic> c,
    Map<String, dynamic> g, {
    required bool isMobile,
  }) {
    final tokens = IcareSurfaceTokens.of(context);
    final authState = ref.watch(authControllerProvider);
    final role = authState is AuthStateAuthenticated ? authState.user.role : 'CO';
    final isOfficer =
        role == 'CO' || role == 'Credit Officer' || role == 'Officer' || role == 'CREDIT_OFFICER';
    final name = c['name']?.toString() ?? 'N/A';
    final statusRaw = c['status']?.toString() ?? 'Registered';

    final profileRows = <(String, String)>[
      ('Phone', (c['phone_number'] ?? c['phone'])?.toString() ?? 'Not on file'),
      ('Address', (c['residential_address'] ?? c['address'])?.toString() ?? 'Not on file'),
      ('Registered', (c['registration_date'] ?? c['created_at'])?.toString() ?? 'N/A'),
      ('Group', (c['solidarity_group'] ?? c['group_name'])?.toString() ?? 'Ungrouped'),
      ('Credit Officer', c['officer_name']?.toString() ?? 'Unassigned'),
      ('Branch', c['branch_name']?.toString() ?? 'Unassigned'),
    ];

    final clientCard = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        IcareCard(
          padding: EdgeInsets.all(isMobile ? 14 : 20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: isMobile ? 48 : 56,
                    height: isMobile ? 48 : 56,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: tokens.brandSoftBg,
                      shape: BoxShape.circle,
                    ),
                    child: Text(
                      _monogram(name),
                      style: TextStyle(
                        fontSize: isMobile ? 17 : 20,
                        fontWeight: FontWeight.w800,
                        color: tokens.brandPrimary,
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 15.5,
                            fontWeight: FontWeight.w800,
                            color: tokens.textPrimary,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '${c['client_code'] ?? 'N/A'} · ${(c['nickname']?.toString().trim().isNotEmpty == true) ? c['nickname'] : 'No alias'}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 12, color: tokens.textMuted),
                        ),
                        const SizedBox(height: 6),
                        IcareStatusBadge(
                          label: _cleanLifecycleLabel(statusRaw),
                          variant: _lifecycleVariant(statusRaw),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              if (!isOfficer) ...[
                const SizedBox(height: 12),
                SizedBox(
                  width: isMobile ? double.infinity : null,
                  child: OutlinedButton.icon(
                    onPressed: () {
                      final cid = c['id']?.toString() ?? c['client_id']?.toString() ?? '';
                      _showTransferClientDialog(
                        context,
                        cid,
                        name,
                        currentBranchId: c['branch_id']?.toString(),
                        currentOfficerId: c['officer_id']?.toString(),
                      );
                    },
                    icon: Icon(Icons.swap_horiz_rounded, size: 16, color: tokens.brandPrimary),
                    label: Text(
                      'Transfer Portfolio',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                        color: tokens.brandPrimary,
                      ),
                    ),
                    style: OutlinedButton.styleFrom(
                      side: BorderSide(color: tokens.brandPrimary.withValues(alpha: 0.45)),
                      minimumSize: const Size(0, 42),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 12),
        Padding(
          padding: const EdgeInsets.only(left: 4, bottom: 6),
          child: Text(
            'CONTACT & ASSIGNMENT',
            style: TextStyle(
              fontSize: 10.5,
              fontWeight: FontWeight.w800,
              letterSpacing: 0.6,
              color: tokens.textMuted,
            ),
          ),
        ),
        IcareGroupedListCard(
          dividerIndent: 14,
          dividerEndIndent: 14,
          children: profileRows
              .map(
                (r) => Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SizedBox(
                        width: 112,
                        child: Text(
                          r.$1,
                          style: TextStyle(
                            fontSize: 12,
                            color: tokens.textMuted,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                      Expanded(
                        child: Text(
                          r.$2,
                          textAlign: TextAlign.right,
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w700,
                            color: tokens.textPrimary,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              )
              .toList(),
        ),
      ],
    );

    final gName = g['name']?.toString().trim() ?? '';
    final isVerified = g['is_verified'] == true || (gName.isNotEmpty && gName != 'N/A');
    final guarantorCard = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(left: 4, bottom: 6),
          child: Text(
            'GUARANTOR & KYC',
            style: TextStyle(
              fontSize: 10.5,
              fontWeight: FontWeight.w800,
              letterSpacing: 0.6,
              color: tokens.textMuted,
            ),
          ),
        ),
        IcareGroupedListCard(
          dividerIndent: 14,
          dividerEndIndent: 14,
          children: [
            _buildKvRow(tokens, 'Guarantor', gName.isNotEmpty ? gName : 'Not on file'),
            _buildKvRow(tokens, 'Relationship', g['relationship']?.toString() ?? 'Not specified'),
            _buildKvRow(tokens, 'Phone', g['phone']?.toString() ?? 'Not on file'),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
              child: Row(
                children: [
                  Icon(
                    isVerified ? Icons.verified_rounded : Icons.info_outline_rounded,
                    size: 17,
                    color: isVerified ? tokens.successText : tokens.warningText,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      isVerified ? 'Guarantor verified' : 'No guarantor on file',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                        color: isVerified ? tokens.successText : tokens.warningText,
                      ),
                    ),
                  ),
                  IcareStatusBadge(
                    label: isVerified ? 'Verified' : 'Pending',
                    variant: isVerified ? IcareBadgeVariant.success : IcareBadgeVariant.warning,
                    showDot: false,
                  ),
                ],
              ),
            ),
          ],
        ),
      ],
    );

    if (isMobile) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          clientCard,
          const SizedBox(height: 16),
          guarantorCard,
        ],
      );
    }

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(child: clientCard),
        const SizedBox(width: 16),
        Expanded(child: guarantorCard),
      ],
    );
  }

  Widget _buildKvRow(IcareSurfaceTokens tokens, String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 112,
            child: Text(
              label,
              style: TextStyle(
                fontSize: 12,
                color: tokens.textMuted,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
          Expanded(
            child: Text(
              value,
              textAlign: TextAlign.right,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
                color: tokens.textPrimary,
              ),
            ),
          ),
        ],
      ),
    );
  }

  // 2. Loan History Subtab
  Widget _buildLoanHistorySubtab(List<dynamic> loans, {required bool isMobile}) {
    final tokens = IcareSurfaceTokens.of(context);
    if (loans.isEmpty) {
      return IcareCard(
        padding: const EdgeInsets.symmetric(vertical: 28, horizontal: 16),
        child: const IcareCompactEmptyState(
          icon: Icons.history_edu_outlined,
          title: 'No loan records yet',
        ),
      );
    }

    if (isMobile) {
      return IcareGroupedListCard(
        dividerIndent: 62,
        dividerEndIndent: 14,
        children: loans.map((l) {
          final princ = (l['principal'] as num?)?.toDouble() ?? 0.0;
          final cred = (l['active_credit'] as num?)?.toDouble() ?? 0.0;
          final inst = (l['expected_installment'] as num?)?.toDouble() ?? 0.0;
          final rem = (l['remaining_balance'] as num?)?.toDouble() ?? 0.0;
          final status = l['status']?.toString() ?? 'Unknown';
          return Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      width: 38,
                      height: 38,
                      decoration: BoxDecoration(
                        color: rem > 0 ? tokens.infoBg : tokens.successBg,
                        shape: BoxShape.circle,
                      ),
                      child: Icon(
                        Icons.request_quote_outlined,
                        size: 18,
                        color: rem > 0 ? tokens.infoText : tokens.successText,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            l['product_name']?.toString() ?? 'Loan Facility',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w700,
                              color: tokens.textPrimary,
                            ),
                          ),
                          const SizedBox(height: 1.5),
                          Text(
                            '${l['category'] ?? 'General'} · ${l['disbursement_date'] ?? 'N/A'}',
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
                          CurrencyFormatter.formatNaira(rem),
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w800,
                            color: rem > 0 ? tokens.dangerText : tokens.brandPrimary,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                        const SizedBox(height: 3),
                        IcareStatusBadge(
                          label: status,
                          variant: _statusVariant(status),
                          showDot: false,
                        ),
                      ],
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                  decoration: BoxDecoration(
                    color: tokens.surfaceHover,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: _buildTinyMetric(
                          tokens,
                          'Principal',
                          CurrencyFormatter.formatNaira(princ),
                        ),
                      ),
                      Expanded(
                        child: _buildTinyMetric(
                          tokens,
                          'Credit',
                          CurrencyFormatter.formatNaira(cred),
                        ),
                      ),
                      Expanded(
                        child: _buildTinyMetric(
                          tokens,
                          'Installment',
                          CurrencyFormatter.formatNaira(inst),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          );
        }).toList(),
      );
    }

    return IcareCard(
      padding: const EdgeInsets.all(20),
      child: CoControlledHorizontalScroll(
        child: DataTable(
          headingRowColor: WidgetStateProperty.all(tokens.surfaceSubtle),
          headingTextStyle: TextStyle(
            fontWeight: FontWeight.w700,
            fontSize: 12,
            color: tokens.textSecondary,
          ),
          dataTextStyle: TextStyle(fontSize: 12, color: tokens.textPrimary),
          columns: const [
            DataColumn(label: Text('Disbursement Date')),
            DataColumn(label: Text('Product')),
            DataColumn(label: Text('Category')),
            DataColumn(label: Text('Loan Principal'), numeric: true),
            DataColumn(label: Text('Active Credit'), numeric: true),
            DataColumn(label: Text('Expected Installment'), numeric: true),
            DataColumn(label: Text('Remaining Balance'), numeric: true),
            DataColumn(label: Text('Status')),
          ],
          rows: loans.map((l) {
            final rem = (l['remaining_balance'] as num?)?.toDouble() ?? 0.0;
            final st = l['status']?.toString() ?? 'Unknown';
            return DataRow(cells: [
              DataCell(Text(l['disbursement_date']?.toString() ?? '')),
              DataCell(Text(
                l['product_name']?.toString() ?? '',
                style: const TextStyle(fontWeight: FontWeight.w600),
              )),
              DataCell(Text(
                l['category']?.toString() ?? '',
                style: TextStyle(color: tokens.textSecondary),
              )),
              DataCell(Text(
                CurrencyFormatter.formatNaira((l['principal'] as num?)?.toDouble() ?? 0.0),
                style: const TextStyle(fontFeatures: [FontFeature.tabularFigures()]),
              )),
              DataCell(Text(
                CurrencyFormatter.formatNaira((l['active_credit'] as num?)?.toDouble() ?? 0.0),
                style: const TextStyle(
                  fontWeight: FontWeight.w600,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              )),
              DataCell(Text(
                CurrencyFormatter.formatNaira((l['expected_installment'] as num?)?.toDouble() ?? 0.0),
                style: const TextStyle(fontFeatures: [FontFeature.tabularFigures()]),
              )),
              DataCell(Text(
                CurrencyFormatter.formatNaira(rem),
                style: TextStyle(
                  color: rem > 0 ? tokens.dangerText : tokens.brandPrimary,
                  fontWeight: FontWeight.w700,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              )),
              DataCell(IcareStatusBadge(label: st, variant: _statusVariant(st))),
            ]);
          }).toList(),
        ),
      ),
    );
  }

  // 3. Loan Schedule Subtab
  Widget _buildLoanScheduleSubtab(List<dynamic> loanSchedule, {required bool isMobile}) {
    final tokens = IcareSurfaceTokens.of(context);
    final totalInstallments = loanSchedule.length;
    final paidCount =
        loanSchedule.where((s) => (s['status']?.toString() ?? '').toLowerCase() == 'paid').length;
    final overdueCount = loanSchedule
        .where((s) => (s['status']?.toString() ?? '').toLowerCase() == 'overdue')
        .length;
    final totDue =
        loanSchedule.fold<double>(0.0, (sum, s) => sum + ((s['total_due'] as num?)?.toDouble() ?? 0.0));
    final totPaid =
        loanSchedule.fold<double>(0.0, (sum, s) => sum + ((s['paid_amount'] as num?)?.toDouble() ?? 0.0));
    final totRem = loanSchedule.fold<double>(
        0.0, (sum, s) => sum + ((s['remaining_due'] as num?)?.toDouble() ?? 0.0));

    final summaryGrid = isMobile
        ? Column(
            children: [
              Row(
                children: [
                  Expanded(
                    child: _buildSmallMetricCard(
                      'Installments',
                      '$paidCount / $totalInstallments Paid',
                      tokens.infoDot,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: _buildSmallMetricCard(
                      'Overdue',
                      '$overdueCount Items',
                      overdueCount > 0 ? tokens.dangerDot : tokens.brandPrimary,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: _buildSmallMetricCard(
                      'Paid to Date',
                      CurrencyFormatter.formatNaira(totPaid),
                      tokens.brandPrimary,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: _buildSmallMetricCard(
                      'Remaining Due',
                      CurrencyFormatter.formatNaira(totRem),
                      totRem > 0 ? tokens.dangerDot : tokens.brandPrimary,
                    ),
                  ),
                ],
              ),
            ],
          )
        : Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              SizedBox(
                width: 160,
                child: _buildSmallMetricCard(
                  'Installments',
                  '$totalInstallments Total ($paidCount Paid)',
                  tokens.infoDot,
                ),
              ),
              SizedBox(
                width: 155,
                child: _buildSmallMetricCard(
                  'Overdue Items',
                  '$overdueCount Overdue',
                  overdueCount > 0 ? tokens.dangerDot : tokens.brandPrimary,
                ),
              ),
              SizedBox(
                width: 175,
                child: _buildSmallMetricCard(
                  'Scheduled Total',
                  CurrencyFormatter.formatNaira(totDue),
                  tokens.textPrimary,
                ),
              ),
              SizedBox(
                width: 175,
                child: _buildSmallMetricCard(
                  'Paid to Date',
                  CurrencyFormatter.formatNaira(totPaid),
                  tokens.brandPrimary,
                ),
              ),
              SizedBox(
                width: 175,
                child: _buildSmallMetricCard(
                  'Remaining Due',
                  CurrencyFormatter.formatNaira(totRem),
                  totRem > 0 ? tokens.dangerDot : tokens.brandPrimary,
                ),
              ),
            ],
          );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        summaryGrid,
        const SizedBox(height: 12),
        if (loanSchedule.isEmpty)
          IcareCard(
            padding: const EdgeInsets.symmetric(vertical: 28, horizontal: 16),
            child: const IcareCompactEmptyState(
              icon: Icons.calendar_month_outlined,
              title: 'No schedule records',
            ),
          )
        else if (isMobile)
          IcareGroupedListCard(
            dividerIndent: 14,
            dividerEndIndent: 14,
            children: loanSchedule.map((row) {
              final st = row['status']?.toString() ?? 'Pending';
              final totalDue = (row['total_due'] as num?)?.toDouble() ?? 0.0;
              final paid = (row['paid_amount'] as num?)?.toDouble() ?? 0.0;
              final rem = (row['remaining_due'] as num?)?.toDouble() ?? 0.0;
              return Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '#${row['installment_number'] ?? ''} · ${row['product_name']?.toString() ?? 'Loan'}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w700,
                                  color: tokens.textPrimary,
                                ),
                              ),
                              const SizedBox(height: 1.5),
                              Text(
                                'Due ${row['due_date']?.toString() ?? ''}',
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
                              CurrencyFormatter.formatNaira(totalDue),
                              style: TextStyle(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w800,
                                color: tokens.textPrimary,
                                fontFeatures: const [FontFeature.tabularFigures()],
                              ),
                            ),
                            const SizedBox(height: 3),
                            IcareStatusBadge(
                              label: st,
                              variant: _statusVariant(st),
                              showDot: false,
                            ),
                          ],
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            'Paid: ${CurrencyFormatter.formatNaira(paid)}',
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                              color: tokens.brandPrimary,
                              fontFeatures: const [FontFeature.tabularFigures()],
                            ),
                          ),
                        ),
                        Text(
                          'Rem: ${CurrencyFormatter.formatNaira(rem)}',
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700,
                            color: rem > 0 ? tokens.dangerText : tokens.brandPrimary,
                            fontFeatures: const [FontFeature.tabularFigures()],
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
          IcareCard(
            padding: const EdgeInsets.all(20),
            child: CoControlledHorizontalScroll(
              child: DataTable(
                headingRowColor: WidgetStateProperty.all(tokens.surfaceSubtle),
                headingTextStyle: TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 12,
                  color: tokens.textSecondary,
                ),
                dataTextStyle: TextStyle(fontSize: 12, color: tokens.textPrimary),
                columns: const [
                  DataColumn(numeric: true, label: Text('#')),
                  DataColumn(label: Text('Product')),
                  DataColumn(label: Text('Due Date')),
                  DataColumn(numeric: true, label: Text('Principal (₦)')),
                  DataColumn(numeric: true, label: Text('Interest (₦)')),
                  DataColumn(numeric: true, label: Text('Total Due (₦)')),
                  DataColumn(numeric: true, label: Text('Paid (₦)')),
                  DataColumn(numeric: true, label: Text('Remaining (₦)')),
                  DataColumn(label: Text('Status')),
                ],
                rows: loanSchedule.map((row) {
                  final st = row['status']?.toString() ?? 'Pending';
                  final rem = (row['remaining_due'] as num?)?.toDouble() ?? 0.0;
                  return DataRow(cells: [
                    DataCell(Text('${row['installment_number'] ?? ''}',
                        style: const TextStyle(fontWeight: FontWeight.w600))),
                    DataCell(Text(row['product_name']?.toString() ?? 'Loan')),
                    DataCell(Text(row['due_date']?.toString() ?? '',
                        style: TextStyle(color: tokens.textSecondary))),
                    DataCell(Text(CurrencyFormatter.formatNaira(
                        (row['principal_due'] as num?)?.toDouble() ?? 0.0))),
                    DataCell(Text(CurrencyFormatter.formatNaira(
                        (row['interest_due'] as num?)?.toDouble() ?? 0.0))),
                    DataCell(Text(
                      CurrencyFormatter.formatNaira(
                          (row['total_due'] as num?)?.toDouble() ?? 0.0),
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    )),
                    DataCell(Text(
                      CurrencyFormatter.formatNaira(
                          (row['paid_amount'] as num?)?.toDouble() ?? 0.0),
                      style: TextStyle(color: tokens.brandPrimary, fontWeight: FontWeight.w600),
                    )),
                    DataCell(Text(
                      CurrencyFormatter.formatNaira(rem),
                      style: TextStyle(
                        fontWeight: FontWeight.w700,
                        color: rem > 0 ? tokens.dangerText : tokens.brandPrimary,
                      ),
                    )),
                    DataCell(IcareStatusBadge(label: st, variant: _statusVariant(st))),
                  ]);
                }).toList(),
              ),
            ),
          ),
      ],
    );
  }

  // 4. Repayment Ledger Subtab
  Widget _buildRepaymentLedgerSubtab(List<dynamic> repayments, {required bool isMobile}) {
    final tokens = IcareSurfaceTokens.of(context);
    final visibleReps = _hideCancelledTransactions
        ? repayments
            .where((r) => r['is_reversed'] != true && (r['amount_collected'] as num? ?? 0) > 0)
            .toList()
        : repayments;

    final headerBar = Row(
      children: [
        Expanded(
          child: Text(
            '${visibleReps.length} Payments',
            style: TextStyle(
              fontSize: 13.5,
              fontWeight: FontWeight.w800,
              color: tokens.textPrimary,
            ),
          ),
        ),
        _buildCancelledTogglePill(tokens),
      ],
    );

    final Widget body = visibleReps.isEmpty
        ? IcareCard(
            padding: const EdgeInsets.symmetric(vertical: 28, horizontal: 16),
            child: IcareCompactEmptyState(
              icon: Icons.receipt_long_outlined,
              title: _hideCancelledTransactions && repayments.isNotEmpty
                  ? 'All repayments cancelled'
                  : 'No repayments recorded',
            ),
          )
        : isMobile
            ? IcareGroupedListCard(
                dividerIndent: 60,
                dividerEndIndent: 14,
                children: visibleReps.map((r) {
                  final isRev = r['is_reversed'] == true;
                  final amt = (r['amount_collected'] as num?)?.toDouble() ?? 0.0;
                  final st = isRev ? 'REVERSED' : (r['status']?.toString() ?? 'Posted');
                  final notes = r['notes']?.toString() ?? '';
                  return IcareGroupedListTile(
                    leading: Container(
                      width: 36,
                      height: 36,
                      decoration: BoxDecoration(
                        color: isRev ? tokens.warningBg : tokens.successBg,
                        shape: BoxShape.circle,
                      ),
                      child: Icon(
                        isRev ? Icons.undo_rounded : Icons.south_west_rounded,
                        size: 16,
                        color: isRev ? tokens.warningText : tokens.successText,
                      ),
                    ),
                    title: r['transaction_type']?.toString() ?? 'Repayment',
                    subtitle: notes.isNotEmpty
                        ? '${r['date'] ?? ''} · $notes'
                        : (r['date']?.toString() ?? ''),
                    trailing: Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          CurrencyFormatter.formatNaira(amt),
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w800,
                            color: isRev ? tokens.textMuted : tokens.brandPrimary,
                            decoration: isRev ? TextDecoration.lineThrough : null,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                        const SizedBox(height: 3),
                        IcareStatusBadge(
                          label: st,
                          variant: _statusVariant(st),
                          showDot: false,
                        ),
                      ],
                    ),
                  );
                }).toList(),
              )
            : IcareCard(
                padding: const EdgeInsets.all(20),
                child: CoControlledHorizontalScroll(
                  child: DataTable(
                    headingRowColor: WidgetStateProperty.all(tokens.surfaceSubtle),
                    headingTextStyle: TextStyle(
                      fontWeight: FontWeight.w700,
                      fontSize: 12,
                      color: tokens.textSecondary,
                    ),
                    dataTextStyle: TextStyle(fontSize: 12, color: tokens.textPrimary),
                    columns: const [
                      DataColumn(label: Text('Date')),
                      DataColumn(label: Text('Amount Collected'), numeric: true),
                      DataColumn(label: Text('Status')),
                      DataColumn(label: Text('Transaction Type')),
                      DataColumn(label: Text('Notes')),
                    ],
                    rows: visibleReps.map((r) {
                      final isRev = r['is_reversed'] == true;
                      final amt = (r['amount_collected'] as num?)?.toDouble() ?? 0.0;
                      final st = isRev ? 'REVERSED' : (r['status']?.toString() ?? 'Posted');
                      return DataRow(cells: [
                        DataCell(Text(r['date']?.toString() ?? '')),
                        DataCell(Text(
                          CurrencyFormatter.formatNaira(amt),
                          style: TextStyle(
                            fontWeight: FontWeight.w700,
                            color: isRev ? tokens.textMuted : tokens.brandPrimary,
                            decoration: isRev ? TextDecoration.lineThrough : null,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        )),
                        DataCell(IcareStatusBadge(label: st, variant: _statusVariant(st))),
                        DataCell(Text(r['transaction_type']?.toString() ?? 'Repayment',
                            style: TextStyle(color: tokens.textSecondary))),
                        DataCell(Text(r['notes']?.toString() ?? '',
                            style: TextStyle(color: tokens.textSecondary))),
                      ]);
                    }).toList(),
                  ),
                ),
              );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        headerBar,
        const SizedBox(height: 10),
        body,
        const SizedBox(height: 12),
        if (isMobile)
          OutlinedButton.icon(
            key: const Key('dossier_flag_reversal_btn'),
            onPressed: () => _showReversalRequestSheet(repayments),
            icon: Icon(Icons.flag_outlined, size: 16, color: tokens.dangerText),
            label: Text(
              'Flag Repayment for Reversal',
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
                color: tokens.dangerText,
              ),
            ),
            style: OutlinedButton.styleFrom(
              minimumSize: const Size(0, 44),
              side: BorderSide(color: tokens.dangerBorder),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            ),
          )
        else
          IcareCard(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Flag a Repayment for Reversal',
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 13.5,
                    color: tokens.dangerText,
                  ),
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  value: _selectedRepaymentForReversal,
                  isExpanded: true,
                  dropdownColor: tokens.surfaceElevated,
                  decoration: const InputDecoration(labelText: 'Select Repayment Transaction'),
                  items: _eligibleReversalItems(repayments, tokens),
                  onChanged: (val) => setState(() => _selectedRepaymentForReversal = val),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _reversalReasonCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Audit Justification & Reason',
                  ),
                  maxLines: 2,
                ),
                const SizedBox(height: 12),
                ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: tokens.dangerDot,
                    foregroundColor: Colors.white,
                    minimumSize: const Size(0, 44),
                  ),
                  onPressed: _isSubmittingReversal ? null : _submitReversalRequest,
                  child: _isSubmittingReversal
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                        )
                      : const Text('Submit Reversal Request'),
                ),
              ],
            ),
          ),
      ],
    );
  }

  List<DropdownMenuItem<String>> _eligibleReversalItems(
    List<dynamic> repayments,
    IcareSurfaceTokens tokens,
  ) {
    return repayments.where((r) {
      final id = r['repayment_id']?.toString() ?? r['id']?.toString() ?? '';
      final isRev = r['is_reversed'] == true;
      final amt = (r['amount_collected'] as num?)?.toDouble() ?? 0.0;
      return id.isNotEmpty && !isRev && amt > 0;
    }).map((r) {
      final id = r['repayment_id']?.toString() ?? r['id']?.toString() ?? '';
      final amt = CurrencyFormatter.formatNaira((r['amount_collected'] as num?)?.toDouble() ?? 0.0);
      final dt = r['date']?.toString() ?? '';
      final shortId = id.length >= 8 ? id.substring(0, 8) : id;
      return DropdownMenuItem(
        value: id,
        child: Text(
          '$dt — $amt ($shortId)',
          style: TextStyle(color: tokens.textPrimary),
          overflow: TextOverflow.ellipsis,
        ),
      );
    }).toList();
  }

  Future<void> _showReversalRequestSheet(List<dynamic> repayments) {
    final reasonCtrl = TextEditingController();
    String? selectedId;
    bool submitting = false;

    return showIcareAdaptiveSheet<void>(
      context: context,
      enablePeekSnap: false,
      mobileHeightFactor: 0.72,
      desktopConstraints: const BoxConstraints(maxWidth: 480, maxHeight: 460),
      builder: (ctx, isDialog) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          final tokens = IcareSurfaceTokens.of(ctx);
          final items = _eligibleReversalItems(repayments, tokens);
          return IcareSheetContainer(
            isDialog: isDialog,
            title: 'Request Reversal',
            icon: Icons.flag_outlined,
            iconColor: tokens.dangerText,
            iconBg: tokens.dangerBg,
            onClose: submitting ? () {} : () => Navigator.of(ctx).pop(),
            body: items.isEmpty
                ? const IcareCompactEmptyState(
                    icon: Icons.check_circle_outline,
                    title: 'No eligible repayments',
                  )
                : Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      DropdownButtonFormField<String>(
                        value: selectedId,
                        isExpanded: true,
                        dropdownColor: tokens.surfaceElevated,
                        decoration: const InputDecoration(labelText: 'Repayment'),
                        items: items,
                        onChanged: (v) => setSheetState(() => selectedId = v),
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        controller: reasonCtrl,
                        maxLines: 3,
                        decoration: const InputDecoration(
                          labelText: 'Reason',
                          hintText: 'Brief justification',
                        ),
                      ),
                    ],
                  ),
            secondaryAction: OutlinedButton(
              onPressed: submitting ? null : () => Navigator.of(ctx).pop(),
              style: IcareSheetContainer.secondaryButtonStyle(tokens, isDialog: isDialog),
              child: const Text('Cancel'),
            ),
            primaryAction: ElevatedButton(
              style: IcareSheetContainer.primaryButtonStyle(
                tokens,
                backgroundColor: tokens.dangerDot,
                isDialog: isDialog,
              ),
              onPressed: (submitting || items.isEmpty)
                  ? null
                  : () async {
                      if (selectedId == null || reasonCtrl.text.trim().isEmpty) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(content: Text('Select repayment and enter reason.')),
                        );
                        return;
                      }
                      setSheetState(() => submitting = true);
                      try {
                        await ref.read(coApiServiceProvider).submitDossierReversal(
                              recordId: selectedId!,
                              reason: reasonCtrl.text.trim(),
                            );
                        if (!ctx.mounted) return;
                        Navigator.of(ctx).pop();
                        if (!mounted) return;
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(content: Text('Reversal request submitted.')),
                        );
                      } catch (e) {
                        if (ctx.mounted) {
                          setSheetState(() => submitting = false);
                          final err = AppErrorDetails.from(e);
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text('${err.title}: ${err.message}'),
                              backgroundColor: tokens.dangerDot,
                            ),
                          );
                        }
                      }
                    },
              child: submitting
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                    )
                  : const Text('Submit Request'),
            ),
          );
        },
      ),
    ).whenComplete(reasonCtrl.dispose);
  }

  Future<void> _submitReversalRequest() async {
    if (_selectedRepaymentForReversal == null || _reversalReasonCtrl.text.trim().isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Select a repayment and provide a reason.')),
      );
      return;
    }

    setState(() => _isSubmittingReversal = true);
    try {
      await ref.read(coApiServiceProvider).submitDossierReversal(
            recordId: _selectedRepaymentForReversal!,
            reason: _reversalReasonCtrl.text.trim(),
          );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Reversal request submitted successfully.')),
        );
        _reversalReasonCtrl.clear();
      }
    } catch (e) {
      if (mounted) {
        final err = AppErrorDetails.from(e);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('${err.title}: ${err.message}', style: const TextStyle(color: Colors.white)),
            backgroundColor: const Color(0xFFDC2626),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isSubmittingReversal = false);
    }
  }

  // 5. Savings Ledger Subtab
  Widget _buildSavingsLedgerSubtab(List<dynamic> savings, {required bool isMobile}) {
    final tokens = IcareSurfaceTokens.of(context);
    final visibleSavings = _hideCancelledTransactions
        ? savings.where((s) => s['is_reversed'] != true).toList()
        : savings;

    final headerBar = Row(
      children: [
        Expanded(
          child: Text(
            '${visibleSavings.length} Entries',
            style: TextStyle(
              fontSize: 13.5,
              fontWeight: FontWeight.w800,
              color: tokens.textPrimary,
            ),
          ),
        ),
        _buildCancelledTogglePill(tokens),
      ],
    );

    if (visibleSavings.isEmpty) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          headerBar,
          const SizedBox(height: 10),
          IcareCard(
            padding: const EdgeInsets.symmetric(vertical: 28, horizontal: 16),
            child: IcareCompactEmptyState(
              icon: Icons.account_balance_wallet_outlined,
              title: 'No active savings entries',
              action: savings.isNotEmpty && _hideCancelledTransactions
                  ? TextButton(
                      onPressed: () => setState(() => _hideCancelledTransactions = false),
                      child: const Text('Show cancelled'),
                    )
                  : null,
            ),
          ),
        ],
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        headerBar,
        const SizedBox(height: 10),
        if (isMobile)
          IcareGroupedListCard(
            dividerIndent: 60,
            dividerEndIndent: 14,
            children: visibleSavings.map((s) {
              final dep = (s['deposit'] as num?)?.toDouble() ?? 0.0;
              final wd = (s['withdrawal'] as num?)?.toDouble() ?? 0.0;
              final bal = (s['net_balance'] as num?)?.toDouble() ??
                  (s['running_balance'] as num?)?.toDouble() ??
                  0.0;
              final isRev = s['is_reversed'] == true;
              final isDep = dep > 0;
              final remarks = s['remarks']?.toString() ?? '';
              return IcareGroupedListTile(
                leading: Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    color: isRev
                        ? tokens.warningBg
                        : (isDep ? tokens.successBg : tokens.dangerBg),
                    shape: BoxShape.circle,
                  ),
                  child: Icon(
                    isDep ? Icons.arrow_downward_rounded : Icons.arrow_upward_rounded,
                    size: 16,
                    color: isRev
                        ? tokens.warningText
                        : (isDep ? tokens.successText : tokens.dangerText),
                  ),
                ),
                title: isDep ? 'Deposit' : (wd > 0 ? 'Withdrawal' : 'Savings Entry'),
                subtitle: remarks.isNotEmpty
                    ? '${s['date'] ?? ''} · $remarks'
                    : (s['date']?.toString() ?? ''),
                trailing: Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      isDep
                          ? '+${CurrencyFormatter.formatNaira(dep)}'
                          : (wd > 0 ? '-${CurrencyFormatter.formatNaira(wd)}' : '₦0'),
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w800,
                        color: isRev
                            ? tokens.textMuted
                            : (isDep ? tokens.brandPrimary : tokens.dangerText),
                        decoration: isRev ? TextDecoration.lineThrough : null,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'Bal ${CurrencyFormatter.formatNaira(bal)}',
                      style: TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w600,
                        color: tokens.textMuted,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ),
              );
            }).toList(),
          )
        else
          IcareCard(
            padding: const EdgeInsets.all(20),
            child: CoControlledHorizontalScroll(
              child: DataTable(
                headingRowColor: WidgetStateProperty.all(tokens.surfaceSubtle),
                headingTextStyle: TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 12,
                  color: tokens.textSecondary,
                ),
                dataTextStyle: TextStyle(fontSize: 12, color: tokens.textPrimary),
                columns: const [
                  DataColumn(label: Text('Date')),
                  DataColumn(label: Text('Deposit (₦)'), numeric: true),
                  DataColumn(label: Text('Withdrawal (₦)'), numeric: true),
                  DataColumn(label: Text('Net Balance (₦)'), numeric: true),
                  DataColumn(label: Text('Status')),
                  DataColumn(label: Text('Remarks')),
                ],
                rows: visibleSavings.map((s) {
                  final dep = (s['deposit'] as num?)?.toDouble() ?? 0.0;
                  final wd = (s['withdrawal'] as num?)?.toDouble() ?? 0.0;
                  final bal = (s['net_balance'] as num?)?.toDouble() ??
                      (s['running_balance'] as num?)?.toDouble() ??
                      0.0;
                  final isRev = s['is_reversed'] == true;
                  final st = isRev ? 'REVERSED' : 'Posted';
                  return DataRow(cells: [
                    DataCell(Text(s['date']?.toString() ?? '')),
                    DataCell(Text(
                      dep != 0 ? CurrencyFormatter.formatNaira(dep) : '—',
                      style: TextStyle(
                        color: isRev ? tokens.textMuted : tokens.brandPrimary,
                        fontWeight: FontWeight.w600,
                        decoration: isRev ? TextDecoration.lineThrough : null,
                      ),
                    )),
                    DataCell(Text(
                      wd != 0 ? CurrencyFormatter.formatNaira(wd) : '—',
                      style: TextStyle(
                        color: isRev ? tokens.textMuted : tokens.dangerText,
                        fontWeight: FontWeight.w600,
                        decoration: isRev ? TextDecoration.lineThrough : null,
                      ),
                    )),
                    DataCell(Text(
                      CurrencyFormatter.formatNaira(bal),
                      style: TextStyle(fontWeight: FontWeight.w700, color: tokens.infoText),
                    )),
                    DataCell(IcareStatusBadge(label: st, variant: _statusVariant(st))),
                    DataCell(Text(s['remarks']?.toString() ?? '',
                        style: TextStyle(color: tokens.textSecondary))),
                  ]);
                }).toList(),
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildCancelledTogglePill(IcareSurfaceTokens tokens) {
    return InkWell(
      onTap: () {
        IcareFluidMotion.selectionHaptic(!IcareFluidMotion.isReduced(context));
        setState(() => _hideCancelledTransactions = !_hideCancelledTransactions);
      },
      borderRadius: BorderRadius.circular(999),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: _hideCancelledTransactions ? tokens.brandSoftBg : tokens.surfaceHover,
          borderRadius: BorderRadius.circular(999),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              _hideCancelledTransactions
                  ? Icons.visibility_off_outlined
                  : Icons.visibility_outlined,
              size: 13,
              color: _hideCancelledTransactions ? tokens.brandPrimary : tokens.textSecondary,
            ),
            const SizedBox(width: 5),
            Text(
              _hideCancelledTransactions ? 'Hide Cancelled' : 'Show All',
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w700,
                color: _hideCancelledTransactions ? tokens.brandPrimary : tokens.textSecondary,
              ),
            ),
          ],
        ),
      ),
    );
  }

  // 6. Collection History Subtab
  Widget _buildCollectionHistorySubtab(
    Map<String, dynamic> comp,
    List<dynamic> compTable, {
    required bool isMobile,
  }) {
    final tokens = IcareSurfaceTokens.of(context);
    final compMetrics = comp['metrics'] as Map<String, dynamic>? ?? {};
    final exp = ((comp['total_expected'] ?? compMetrics['total_expected']) as num?)?.toDouble() ?? 0.0;
    final act = ((comp['total_collected'] ?? compMetrics['total_collected']) as num?)?.toDouble() ?? 0.0;
    final variance = ((comp['collection_variance'] ??
                compMetrics['variance'] ??
                compMetrics['collection_variance']) as num?)
            ?.toDouble() ??
        0.0;
    final rate = ((comp['compliance_rate'] ?? compMetrics['compliance_rate']) as num?)?.toDouble() ?? 0.0;

    final kpiGrid = LayoutBuilder(
      builder: (context, constraints) {
        final c1 = _buildKpiCard(
          'Expected',
          CurrencyFormatter.formatNaira(exp),
          'Scheduled Repayments',
          tokens.textSecondary,
          icon: Icons.event_note_outlined,
        );
        final c2 = _buildKpiCard(
          'Collected',
          CurrencyFormatter.formatNaira(act),
          'Paid to Date',
          tokens.brandPrimary,
          icon: Icons.check_circle_outline,
        );
        final c3 = _buildKpiCard(
          'Variance',
          CurrencyFormatter.formatNaira(variance),
          variance <= 0 ? 'On Target' : 'Shortfall',
          variance <= 0 ? tokens.brandPrimary : tokens.dangerDot,
          isAlert: variance > 0,
          icon: Icons.compare_arrows_rounded,
        );
        final c4 = _buildKpiCard(
          'Compliance',
          '${rate.toStringAsFixed(1)}%',
          'Efficiency',
          rate >= 90 ? tokens.brandPrimary : tokens.dangerDot,
          isAlert: rate < 90 && exp > 0,
          icon: Icons.speed_outlined,
        );
        if (constraints.maxWidth >= 900) {
          return IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(child: c1),
                const SizedBox(width: 12),
                Expanded(child: c2),
                const SizedBox(width: 12),
                Expanded(child: c3),
                const SizedBox(width: 12),
                Expanded(child: c4),
              ],
            ),
          );
        }
        return Column(
          children: [
            IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [Expanded(child: c1), const SizedBox(width: 8), Expanded(child: c2)],
              ),
            ),
            const SizedBox(height: 8),
            IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [Expanded(child: c3), const SizedBox(width: 8), Expanded(child: c4)],
              ),
            ),
          ],
        );
      },
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        kpiGrid,
        const SizedBox(height: 14),
        if (compTable.isEmpty)
          IcareCard(
            padding: const EdgeInsets.symmetric(vertical: 28, horizontal: 16),
            child: const IcareCompactEmptyState(
              icon: Icons.event_available_outlined,
              title: 'No meeting records found',
            ),
          )
        else if (isMobile)
          IcareGroupedListCard(
            dividerIndent: 14,
            dividerEndIndent: 14,
            children: compTable.map((m) {
              final expM = ((m['expected'] ?? m['expected_amount']) as num?)?.toDouble() ?? 0.0;
              final colM = ((m['collected'] ?? m['amount_paid'] ?? m['collected_amount']) as num?)
                      ?.toDouble() ??
                  0.0;
              final varM = (m['variance'] as num?)?.toDouble() ?? (expM - colM);
              final st = m['compliance_status']?.toString() ?? m['status']?.toString() ?? 'Recorded';
              final officer = m['officer_name']?.toString() ?? '';
              final remarks = m['remarks']?.toString() ?? '';
              final metaParts = [
                if (officer.isNotEmpty) officer,
                if (remarks.isNotEmpty) remarks,
              ];
              return Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            m['meeting_date']?.toString() ?? '',
                            style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w700,
                              color: tokens.textPrimary,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            metaParts.isNotEmpty
                                ? metaParts.join(' · ')
                                : 'Expected ${CurrencyFormatter.formatNaira(expM)}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 11.5, color: tokens.textMuted),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            'Exp ${CurrencyFormatter.formatNaira(expM)} · Var ${CurrencyFormatter.formatNaira(varM)}',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: varM <= 0 ? tokens.successText : tokens.dangerText,
                              fontFeatures: const [FontFeature.tabularFigures()],
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Text(
                          CurrencyFormatter.formatNaira(colM),
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w800,
                            color: tokens.brandPrimary,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                        const SizedBox(height: 3),
                        IcareStatusBadge(
                          label: st,
                          variant: _statusVariant(st),
                          showDot: false,
                        ),
                      ],
                    ),
                  ],
                ),
              );
            }).toList(),
          )
        else
          IcareCard(
            padding: const EdgeInsets.all(20),
            child: CoControlledHorizontalScroll(
              child: DataTable(
                headingRowColor: WidgetStateProperty.all(tokens.surfaceSubtle),
                headingTextStyle: TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 12,
                  color: tokens.textSecondary,
                ),
                dataTextStyle: TextStyle(fontSize: 12, color: tokens.textPrimary),
                columns: const [
                  DataColumn(label: Text('Meeting Date')),
                  DataColumn(label: Text('Expected (₦)'), numeric: true),
                  DataColumn(label: Text('Collected (₦)'), numeric: true),
                  DataColumn(label: Text('Variance (₦)'), numeric: true),
                  DataColumn(label: Text('Officer')),
                  DataColumn(label: Text('Compliance Status')),
                  DataColumn(label: Text('Remarks')),
                ],
                rows: compTable.map((m) {
                  final expM = ((m['expected'] ?? m['expected_amount']) as num?)?.toDouble() ?? 0.0;
                  final colM = ((m['collected'] ?? m['amount_paid'] ?? m['collected_amount']) as num?)
                          ?.toDouble() ??
                      0.0;
                  final varM = (m['variance'] as num?)?.toDouble() ?? (expM - colM);
                  final st = m['compliance_status']?.toString() ?? m['status']?.toString() ?? 'Recorded';
                  return DataRow(cells: [
                    DataCell(Text(m['meeting_date']?.toString() ?? '')),
                    DataCell(Text(CurrencyFormatter.formatNaira(expM))),
                    DataCell(Text(
                      CurrencyFormatter.formatNaira(colM),
                      style: TextStyle(fontWeight: FontWeight.w600, color: tokens.brandPrimary),
                    )),
                    DataCell(Text(
                      CurrencyFormatter.formatNaira(varM),
                      style: TextStyle(
                        fontWeight: FontWeight.w600,
                        color: varM <= 0 ? tokens.brandPrimary : tokens.dangerText,
                      ),
                    )),
                    DataCell(Text(m['officer_name']?.toString() ?? '',
                        style: TextStyle(color: tokens.textSecondary))),
                    DataCell(IcareStatusBadge(label: st, variant: _statusVariant(st))),
                    DataCell(Text(m['remarks']?.toString() ?? '',
                        style: TextStyle(color: tokens.textSecondary))),
                  ]);
                }).toList(),
              ),
            ),
          ),
      ],
    );
  }

  // 7. Risk Rating Subtab (Modern responsive 2-col grids — zero fixed-width wrap overflow!)
  Widget _buildRiskRatingSubtab(
    Map<String, dynamic> riskRating, {
    Map<String, dynamic> creditHistory = const {},
    List<dynamic> recoveryHistory = const [],
    required bool isMobile,
  }) {
    final tokens = IcareSurfaceTokens.of(context);
    if (riskRating.isEmpty && creditHistory.isEmpty && recoveryHistory.isEmpty) {
      return IcareCard(
        padding: const EdgeInsets.symmetric(vertical: 28, horizontal: 16),
        child: const IcareCompactEmptyState(
          icon: Icons.verified_outlined,
          title: 'No risk rating data',
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (riskRating.isNotEmpty) ...[
          _buildPrimaryRiskRatingCard(tokens, riskRating, isMobile: isMobile),
          const SizedBox(height: 14),
        ],
        if (creditHistory.isNotEmpty) ...[
          _buildCreditHistoryCard(tokens, creditHistory, isMobile: isMobile),
          const SizedBox(height: 14),
        ],
        _buildDossierOverdueRecoveryCard(tokens, recoveryHistory),
      ],
    );
  }

  Widget _buildPrimaryRiskRatingCard(
    IcareSurfaceTokens tokens,
    Map<String, dynamic> riskRating, {
    required bool isMobile,
  }) {
    final tier = riskRating['rating_tier']?.toString() ?? 'D';
    final label = riskRating['rating_label']?.toString() ?? 'Unrated';
    final scoreBand = riskRating['rating_score']?.toString() ?? 'NEW';
    final compPct = (riskRating['compliance_pct'] as num?)?.toDouble() ?? 0.0;
    final adjScore = (riskRating['adjusted_score'] as num?)?.toDouble() ?? 0.0;
    final paidM = (riskRating['paid_meetings'] as num?)?.toInt() ?? 0;
    final partM = (riskRating['part_payment_meetings'] as num?)?.toInt() ?? 0;
    final missedM = (riskRating['missed_meetings'] as num?)?.toInt() ?? 0;
    final consecMissed = (riskRating['consecutive_missed'] as num?)?.toInt() ?? 0;
    final totExp = (riskRating['total_expected'] as num?)?.toDouble() ?? 0.0;
    final totPaid = (riskRating['total_paid'] as num?)?.toDouble() ?? 0.0;
    final completed = (riskRating['loans_completed'] as num?)?.toInt() ?? 0;
    final overdueBal = (riskRating['overdue_balance'] as num?)?.toDouble() ?? 0.0;
    final recMax = (riskRating['recommended_max_loan'] as num?)?.toDouble() ?? 0.0;
    final upgradeOk = riskRating['eligible_for_upgrade'] == true;

    Color tierColor = tokens.brandPrimary;
    Color tierBg = tokens.brandSoftBg;
    if (tier == 'B') {
      tierColor = tokens.warningText;
      tierBg = tokens.warningBg;
    } else if (tier == 'C' || tier == 'D') {
      tierColor = tokens.dangerText;
      tierBg = tokens.dangerBg;
    }
    final payRatio = totExp > 0 ? (totPaid / totExp).clamp(0.0, 1.0) : 0.0;

    final metrics = [
      ('Paid Meetings', '$paidM Full', tokens.brandPrimary),
      ('Part Payments', '$partM Partial', tokens.warningDot),
      ('Missed', '$missedM Meetings', missedM > 0 ? tokens.dangerDot : tokens.brandPrimary),
      ('Missed Streak', '$consecMissed', consecMissed > 0 ? tokens.dangerDot : tokens.textMuted),
      ('Completed', '$completed Loans', tokens.infoDot),
      ('Overdue Bal', CurrencyFormatter.formatNaira(overdueBal), overdueBal > 0 ? tokens.dangerDot : tokens.brandPrimary),
    ];

    return IcareCard(
      padding: EdgeInsets.all(isMobile ? 14 : 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 52,
                height: 52,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: tierBg,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Text(
                  tier,
                  style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800, color: tierColor),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '$label ($scoreBand)',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 15.5,
                        fontWeight: FontWeight.w800,
                        color: tokens.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'Score ${adjScore.toStringAsFixed(1)} · Compliance ${compPct.toStringAsFixed(1)}%',
                      style: TextStyle(fontSize: 12, color: tokens.textMuted),
                    ),
                    const SizedBox(height: 5),
                    IcareStatusBadge(
                      label: upgradeOk ? 'Eligible for Upgrade' : 'Upgrade Hold',
                      variant: upgradeOk ? IcareBadgeVariant.success : IcareBadgeVariant.warning,
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          _buildKpiCard(
            'Recommended Cap',
            CurrencyFormatter.formatNaira(recMax),
            'Based on credit behavior',
            tokens.brandPrimary,
            icon: Icons.workspace_premium_outlined,
          ),
          const SizedBox(height: 10),
          if (isMobile)
            Column(
              children: [
                for (int i = 0; i < metrics.length; i += 2) ...[
                  Row(
                    children: [
                      Expanded(
                        child: _buildSmallMetricCard(metrics[i].$1, metrics[i].$2, metrics[i].$3),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: _buildSmallMetricCard(
                          metrics[i + 1].$1,
                          metrics[i + 1].$2,
                          metrics[i + 1].$3,
                        ),
                      ),
                    ],
                  ),
                  if (i + 2 < metrics.length) const SizedBox(height: 8),
                ],
              ],
            )
          else
            Wrap(
              spacing: 10,
              runSpacing: 10,
              children: metrics
                  .map((m) => SizedBox(width: 165, child: _buildSmallMetricCard(m.$1, m.$2, m.$3)))
                  .toList(),
            ),
          const SizedBox(height: 14),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(
                child: Text(
                  'Collection Progress',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: tokens.textSecondary,
                  ),
                ),
              ),
              Text(
                '${CurrencyFormatter.formatNaira(totPaid)} / ${CurrencyFormatter.formatNaira(totExp)}',
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  color: tokens.textPrimary,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          ClipRRect(
            borderRadius: BorderRadius.circular(999),
            child: LinearProgressIndicator(
              value: payRatio,
              minHeight: 8,
              backgroundColor: tokens.surfaceHover,
              color: tierColor,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCreditHistoryCard(
    IcareSurfaceTokens tokens,
    Map<String, dynamic> ch, {
    required bool isMobile,
  }) {
    final qAction = (ch['qualification_action'] ?? 'REPEAT').toString().toUpperCase();
    final grade = (ch['risk_grade'] ?? 'A').toString();
    final mult = (ch['eligibility_multiplier'] as num?)?.toDouble() ?? 1.0;
    final missedCnt = (ch['historical_missed_count'] as num?)?.toInt() ?? 0;
    final defFlags = (ch['past_defaulter_flags'] as num?)?.toInt() ?? 0;
    final recCnt = (ch['historical_recovered_count'] as num?)?.toInt() ?? 0;
    final recAmt = (ch['historical_recovered_amount'] as num?)?.toDouble() ?? 0.0;
    final completed = (ch['loans_completed'] as num?)?.toInt() ?? 0;
    final onTimePct = (ch['on_time_pct'] as num?)?.toDouble() ?? 100.0;
    final recommendation = ch['recommendation']?.toString() ?? '';

    final variant = qAction == 'UPGRADE'
        ? IcareBadgeVariant.success
        : (qAction == 'DOWNGRADE'
            ? IcareBadgeVariant.warning
            : (qAction == 'NOT_QUALIFIED' ? IcareBadgeVariant.danger : IcareBadgeVariant.info));
    final actionLabel = qAction == 'NOT_QUALIFIED'
        ? 'Not Qualified'
        : '${qAction[0]}${qAction.substring(1).toLowerCase()} (${mult.toStringAsFixed(2).replaceFirst(RegExp(r'\.?0+$'), '')}x)';

    final items = [
      ('On-Time Rate', '${onTimePct.toStringAsFixed(1)}%', tokens.brandPrimary),
      ('Completed', '$completed Loans', tokens.infoDot),
      ('Past Missed', '$missedCnt Meetings', missedCnt > 0 ? tokens.warningDot : tokens.successDot),
      ('Default Flags', '$defFlags Flags', defFlags > 0 ? tokens.dangerDot : tokens.successDot),
      ('Recovered', '$recCnt (${CurrencyFormatter.formatNaira(recAmt)})', tokens.infoText),
    ];

    return IcareCard(
      padding: EdgeInsets.all(isMobile ? 14 : 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            runSpacing: 6,
            children: [
              Text(
                'Credit History',
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w800,
                  color: tokens.textPrimary,
                ),
              ),
              IcareStatusBadge(
                label: '$actionLabel · Grade $grade',
                variant: variant,
                showDot: false,
              ),
            ],
          ),
          const SizedBox(height: 12),
          if (isMobile)
            Column(
              children: [
                Row(
                  children: [
                    Expanded(child: _buildSmallMetricCard(items[0].$1, items[0].$2, items[0].$3)),
                    const SizedBox(width: 8),
                    Expanded(child: _buildSmallMetricCard(items[1].$1, items[1].$2, items[1].$3)),
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(child: _buildSmallMetricCard(items[2].$1, items[2].$2, items[2].$3)),
                    const SizedBox(width: 8),
                    Expanded(child: _buildSmallMetricCard(items[3].$1, items[3].$2, items[3].$3)),
                  ],
                ),
                const SizedBox(height: 8),
                SizedBox(
                  width: double.infinity,
                  child: _buildSmallMetricCard(items[4].$1, items[4].$2, items[4].$3),
                ),
              ],
            )
          else
            Wrap(
              spacing: 10,
              runSpacing: 10,
              children: items
                  .map((m) => SizedBox(width: 165, child: _buildSmallMetricCard(m.$1, m.$2, m.$3)))
                  .toList(),
            ),
          if (recommendation.isNotEmpty) ...[
            const SizedBox(height: 12),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: tokens.surfaceHover,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Text(
                recommendation,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: tokens.textSecondary,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildDossierOverdueRecoveryCard(
    IcareSurfaceTokens tokens,
    List<dynamic> recoveryHistory,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(left: 4, bottom: 6),
          child: Text(
            'OVERDUE RECOVERY HISTORY (${recoveryHistory.length})',
            style: TextStyle(
              fontSize: 10.5,
              fontWeight: FontWeight.w800,
              letterSpacing: 0.6,
              color: tokens.textMuted,
            ),
          ),
        ),
        if (recoveryHistory.isEmpty)
          IcareCard(
            padding: const EdgeInsets.symmetric(vertical: 22, horizontal: 16),
            child: const IcareCompactEmptyState(
              icon: Icons.restore_outlined,
              title: 'No recovery events yet',
            ),
          )
        else
          IcareGroupedListCard(
            dividerIndent: 14,
            dividerEndIndent: 14,
            children: recoveryHistory.map((raw) {
              final rec = raw is Map ? Map<String, dynamic>.from(raw) : <String, dynamic>{};
              final dt = rec['recovery_date']?.toString() ?? '';
              final isFull =
                  (rec['recovery_type']?.toString().toUpperCase() ?? '') == 'FULL_RECOVERY';
              final recAmt = (rec['recovered_amount'] as num?)?.toDouble() ?? 0.0;
              final ovBefore = (rec['overdue_before'] as num?)?.toDouble() ?? 0.0;
              final ovAfter = (rec['overdue_after'] as num?)?.toDouble() ?? 0.0;
              final notes = rec['notes']?.toString() ?? '';
              final shortDate = dt.length > 10 ? dt.substring(0, 10) : (dt.isNotEmpty ? dt : '-');
              return IcareGroupedListTile(
                title: shortDate,
                subtitle:
                    '${CurrencyFormatter.formatNaira(ovBefore)} → ${CurrencyFormatter.formatNaira(ovAfter)}${notes.isNotEmpty ? ' · $notes' : ''}',
                trailing: Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      CurrencyFormatter.formatNaira(recAmt),
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w800,
                        color: tokens.brandPrimary,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                    const SizedBox(height: 3),
                    IcareStatusBadge(
                      label: isFull ? 'Full' : 'Partial',
                      variant: isFull ? IcareBadgeVariant.success : IcareBadgeVariant.warning,
                      showDot: false,
                    ),
                  ],
                ),
              );
            }).toList(),
          ),
      ],
    );
  }

  // 8. Lifecycle Status Subtab (Mobile grouped card history — ZERO DataTable on mobile!)
  Widget _buildLifecycleStatusSubtab(
    Map<String, dynamic> lifecycle,
    List<dynamic> history,
    String clientId, {
    required bool isMobile,
  }) {
    final tokens = IcareSurfaceTokens.of(context);
    final curStatus = lifecycle['current_status']?.toString() ?? 'Registered';
    final lastChanged = lifecycle['last_changed']?.toString() ?? 'N/A';
    final note = lifecycle['note']?.toString() ?? '';

    final allowedTargets = <String>[
      'Inactive (Savings Only)',
      'Closed',
      'Suspended',
      if (curStatus.trim() == 'Dormant') 'Registered',
    ];
    final validTargetStatus =
        allowedTargets.contains(_targetStatus) ? _targetStatus : allowedTargets.first;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        IcareCard(
          padding: EdgeInsets.all(isMobile ? 14 : 18),
          child: Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: tokens.infoBg,
                  shape: BoxShape.circle,
                ),
                child: Icon(Icons.verified_user_outlined, size: 20, color: tokens.infoText),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          'Current Status',
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w800,
                            color: tokens.textPrimary,
                          ),
                        ),
                        IcareStatusBadge(
                          label: _cleanLifecycleLabel(curStatus),
                          variant: _lifecycleVariant(curStatus),
                        ),
                      ],
                    ),
                    const SizedBox(height: 3),
                    Text(
                      note.isNotEmpty ? 'Updated $lastChanged · $note' : 'Updated $lastChanged',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 11.5, color: tokens.textMuted),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        IcareCard(
          padding: EdgeInsets.all(isMobile ? 14 : 20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Update Status',
                style: TextStyle(
                  fontWeight: FontWeight.w800,
                  fontSize: 14.5,
                  color: tokens.textPrimary,
                ),
              ),
              const SizedBox(height: 12),
              LayoutBuilder(
                builder: (context, constraints) {
                  final statusDropdown = DropdownButtonFormField<String>(
                    value: validTargetStatus,
                    isExpanded: true,
                    dropdownColor: tokens.surfaceElevated,
                    decoration: const InputDecoration(labelText: 'Target Status'),
                    items: allowedTargets
                        .map((s) => DropdownMenuItem(value: s, child: Text(s)))
                        .toList(),
                    onChanged: (val) {
                      if (val != null) setState(() => _targetStatus = val);
                    },
                  );
                  final reasonField = TextField(
                    controller: _statusReasonCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Reason',
                      hintText: 'Operational justification',
                    ),
                  );
                  final submitBtn = ElevatedButton(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: tokens.brandPrimary,
                      foregroundColor: Colors.white,
                      minimumSize: const Size(0, 48),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                    ),
                    onPressed: _isSubmittingStatus
                        ? null
                        : () => _submitStatusChange(clientId, targetStatus: validTargetStatus),
                    child: _isSubmittingStatus
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2),
                          )
                        : const Text(
                            'Transition Status',
                            style: TextStyle(fontWeight: FontWeight.w700),
                          ),
                  );

                  if (isMobile || constraints.maxWidth < 750) {
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        statusDropdown,
                        const SizedBox(height: 10),
                        reasonField,
                        const SizedBox(height: 12),
                        submitBtn,
                      ],
                    );
                  }
                  return Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(child: statusDropdown),
                      const SizedBox(width: 12),
                      Expanded(flex: 2, child: reasonField),
                      const SizedBox(width: 12),
                      submitBtn,
                    ],
                  );
                },
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        Padding(
          padding: const EdgeInsets.only(left: 4, bottom: 6),
          child: Text(
            'STATUS CHANGE HISTORY (${history.length})',
            style: TextStyle(
              fontSize: 10.5,
              fontWeight: FontWeight.w800,
              letterSpacing: 0.6,
              color: tokens.textMuted,
            ),
          ),
        ),
        if (history.isEmpty)
          IcareCard(
            padding: const EdgeInsets.symmetric(vertical: 22, horizontal: 16),
            child: const IcareCompactEmptyState(
              icon: Icons.sync_alt_outlined,
              title: 'No status changes yet',
            ),
          )
        else if (isMobile)
          IcareGroupedListCard(
            dividerIndent: 14,
            dividerEndIndent: 14,
            children: history.map((h) {
              final fromSt =
                  h['from_status']?.toString() ?? h['previous_status']?.toString() ?? 'Unknown';
              final toSt = h['to_status']?.toString() ?? h['new_status']?.toString() ?? 'Unknown';
              final changedAt = h['changed_at']?.toString() ?? h['date_time']?.toString() ?? '';
              final reason = h['reason']?.toString() ?? '';
              final by = h['changed_by']?.toString() ?? '';
              return Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        IcareStatusBadge(
                          label: _cleanLifecycleLabel(fromSt),
                          variant: _lifecycleVariant(fromSt),
                          showDot: false,
                        ),
                        Icon(Icons.arrow_forward_rounded, size: 13, color: tokens.textMuted),
                        IcareStatusBadge(
                          label: _cleanLifecycleLabel(toSt),
                          variant: _lifecycleVariant(toSt),
                          showDot: false,
                        ),
                      ],
                    ),
                    if (reason.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Text(
                        reason,
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: tokens.textPrimary,
                        ),
                      ),
                    ],
                    const SizedBox(height: 3),
                    Text(
                      by.isNotEmpty ? '$changedAt · $by' : changedAt,
                      style: TextStyle(fontSize: 11, color: tokens.textMuted),
                    ),
                  ],
                ),
              );
            }).toList(),
          )
        else
          IcareCard(
            padding: const EdgeInsets.all(20),
            child: CoControlledHorizontalScroll(
              child: DataTable(
                headingRowColor: WidgetStateProperty.all(tokens.surfaceSubtle),
                headingTextStyle: TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 12,
                  color: tokens.textSecondary,
                ),
                dataTextStyle: TextStyle(fontSize: 12, color: tokens.textPrimary),
                columns: const [
                  DataColumn(label: Text('From Status')),
                  DataColumn(label: Text('To Status')),
                  DataColumn(label: Text('Changed At')),
                  DataColumn(label: Text('Reason')),
                  DataColumn(label: Text('Changed By')),
                ],
                rows: history.map((h) {
                  final fromSt =
                      h['from_status']?.toString() ?? h['previous_status']?.toString() ?? 'Unknown';
                  final toSt = h['to_status']?.toString() ?? h['new_status']?.toString() ?? 'Unknown';
                  return DataRow(cells: [
                    DataCell(IcareStatusBadge(
                      label: _cleanLifecycleLabel(fromSt),
                      variant: _lifecycleVariant(fromSt),
                    )),
                    DataCell(IcareStatusBadge(
                      label: _cleanLifecycleLabel(toSt),
                      variant: _lifecycleVariant(toSt),
                    )),
                    DataCell(Text(h['changed_at']?.toString() ?? h['date_time']?.toString() ?? '')),
                    DataCell(Text(h['reason']?.toString() ?? '',
                        style: TextStyle(color: tokens.textSecondary))),
                    DataCell(Text(h['changed_by']?.toString() ?? '',
                        style: TextStyle(color: tokens.textSecondary))),
                  ]);
                }).toList(),
              ),
            ),
          ),
      ],
    );
  }

  Future<void> _submitStatusChange(String clientId, {required String targetStatus}) async {
    if (_statusReasonCtrl.text.trim().isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Provide an operational reason first.')),
      );
      return;
    }

    setState(() => _isSubmittingStatus = true);
    try {
      await ref.read(coApiServiceProvider).changeClientStatus(
            clientId: clientId,
            targetStatus: targetStatus,
            reason: _statusReasonCtrl.text.trim(),
          );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Status updated to $targetStatus.')),
        );
        _statusReasonCtrl.clear();
        ref.invalidate(portfolioDataProvider);
        final code = ref.read(selectedClientCodeProvider);
        if (code != null) ref.invalidate(clientDossierDataProvider(code));
      }
    } catch (e) {
      if (mounted) {
        AppErrorFormatter.showErrorDialog(context, e);
      }
    } finally {
      if (mounted) setState(() => _isSubmittingStatus = false);
    }
  }

  // 9. Audit Trail Subtab
  Widget _buildAuditTrailSubtab(List<dynamic> auditTrail, {required bool isMobile}) {
    final tokens = IcareSurfaceTokens.of(context);
    if (auditTrail.isEmpty) {
      return IcareCard(
        padding: const EdgeInsets.symmetric(vertical: 28, horizontal: 16),
        child: const IcareCompactEmptyState(
          icon: Icons.security_outlined,
          title: 'No audit entries yet',
        ),
      );
    }

    if (isMobile) {
      return IcareGroupedListCard(
        dividerIndent: 14,
        dividerEndIndent: 14,
        children: auditTrail.map((a) {
          return Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Flexible(
                      child: IcareStatusBadge(
                        label: a['action']?.toString() ?? 'Action',
                        variant: IcareBadgeVariant.info,
                        showDot: false,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text(
                        (a['timestamp'] ?? a['created_at'])?.toString() ?? '',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.end,
                        style: TextStyle(fontSize: 10.5, color: tokens.textMuted),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  (a['details'] ?? a['description'])?.toString() ?? 'No details logged',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: tokens.textPrimary,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  '${a['performed_by'] ?? a['user_id'] ?? 'System'} · ${a['entity'] ?? a['table_name'] ?? 'Client'}',
                  style: TextStyle(fontSize: 11, color: tokens.textMuted),
                ),
              ],
            ),
          );
        }).toList(),
      );
    }

    return IcareCard(
      padding: const EdgeInsets.all(20),
      child: CoControlledHorizontalScroll(
        child: DataTable(
          headingRowColor: WidgetStateProperty.all(tokens.surfaceSubtle),
          headingTextStyle: TextStyle(
            fontWeight: FontWeight.w700,
            fontSize: 12,
            color: tokens.textSecondary,
          ),
          dataTextStyle: TextStyle(fontSize: 12, color: tokens.textPrimary),
          columns: const [
            DataColumn(label: Text('Timestamp')),
            DataColumn(label: Text('Action')),
            DataColumn(label: Text('Entity')),
            DataColumn(label: Text('Performed By')),
            DataColumn(label: Text('Details')),
          ],
          rows: auditTrail.map((a) {
            return DataRow(cells: [
              DataCell(Text((a['timestamp'] ?? a['created_at'])?.toString() ?? '',
                  style: TextStyle(color: tokens.textSecondary))),
              DataCell(Text(a['action']?.toString() ?? '',
                  style: const TextStyle(fontWeight: FontWeight.w600))),
              DataCell(Text((a['entity'] ?? a['table_name'])?.toString() ?? '',
                  style: TextStyle(color: tokens.textSecondary))),
              DataCell(Text((a['performed_by'] ?? a['user_id'])?.toString() ?? '',
                  style: TextStyle(color: tokens.textSecondary))),
              DataCell(Text((a['details'] ?? a['description'])?.toString() ?? '')),
            ]);
          }).toList(),
        ),
      ),
    );
  }

  Future<void> _showTransferClientDialog(
    BuildContext context,
    String clientId,
    String clientName, {
    String? currentBranchId,
    String? currentOfficerId,
  }) async {
    final reasonCtrl = TextEditingController();
    bool isSubmitting = false;
    List<Map<String, dynamic>> branches = [];
    List<Map<String, dynamic>> allOfficers = [];
    List<Map<String, dynamic>> allGroups = [];
    bool isLoadingOptions = true;
    String? optionsError;
    String? selectedBranchId = currentBranchId;
    String? selectedOfficerId;
    String? selectedGroupId;

    await showIcareAdaptiveSheet<void>(
      context: context,
      barrierDismissible: false,
      enablePeekSnap: false,
      mobileHeightFactor: 0.88,
      desktopConstraints: const BoxConstraints(maxWidth: 540, maxHeight: 680),
      builder: (ctx, isDialog) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          final tokens = IcareSurfaceTokens.of(ctx);
          if (isLoadingOptions) {
            WidgetsBinding.instance.addPostFrameCallback((_) async {
              try {
                final opts = await ref
                    .read(coApiServiceProvider)
                    .getTransferOptions(branchId: currentBranchId);
                if (ctx.mounted) {
                  setDialogState(() {
                    branches = List<Map<String, dynamic>>.from(opts['branches'] ?? []);
                    allOfficers = List<Map<String, dynamic>>.from(opts['officers'] ?? []);
                    allGroups = List<Map<String, dynamic>>.from(opts['groups'] ?? []);
                    isLoadingOptions = false;
                    if (selectedBranchId == null && branches.isNotEmpty) {
                      selectedBranchId = branches.first['branch_id']?.toString();
                    }
                  });
                }
              } catch (e) {
                if (ctx.mounted) {
                  setDialogState(() {
                    isLoadingOptions = false;
                    optionsError = AppErrorDetails.from(e).message;
                  });
                }
              }
            });
          }

          final isInterBranch = selectedBranchId != null &&
              currentBranchId != null &&
              selectedBranchId!.toLowerCase() != currentBranchId.toLowerCase();

          final branchOfficers = allOfficers
              .where((o) =>
                  o['officer_id'] != null &&
                  o['officer_id'].toString().toLowerCase() !=
                      (currentOfficerId ?? '').toLowerCase() &&
                  (selectedBranchId == null ||
                      o['branch_id'] == null ||
                      o['branch_id'] == '' ||
                      o['branch_id'].toString().toLowerCase() == selectedBranchId!.toLowerCase()))
              .toList();

          final branchGroups = allGroups
              .where((g) =>
                  selectedBranchId == null ||
                  g['branch_id'] == null ||
                  g['branch_id'] == '' ||
                  g['branch_id'].toString().toLowerCase() == selectedBranchId!.toLowerCase())
              .toList();

          return IcareSheetContainer(
            isDialog: isDialog,
            title: isDialog
                ? (isInterBranch ? 'Inter-Branch Transfer' : 'Reassign Client Portfolio')
                : (isInterBranch ? 'Branch Transfer' : 'Reassign Client'),
            metaLabel: clientName,
            icon: Icons.swap_horiz_rounded,
            iconColor: tokens.infoDot,
            iconBg: tokens.infoBg,
            onClose: isSubmitting ? () {} : () => Navigator.of(ctx).pop(),
            showCloseButton: !isSubmitting,
            body: isLoadingOptions
                ? const Padding(
                    padding: EdgeInsets.symmetric(vertical: 40),
                    child: Center(child: CircularProgressIndicator()),
                  )
                : optionsError != null
                    ? Padding(
                        padding: const EdgeInsets.symmetric(vertical: 20),
                        child: Text(
                          'Failed to load options: $optionsError',
                          style: TextStyle(color: tokens.dangerText, fontSize: 13),
                        ),
                      )
                    : Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          DropdownButtonFormField<String>(
                            isExpanded: true,
                            value: branches.any((b) => b['branch_id'] == selectedBranchId)
                                ? selectedBranchId
                                : null,
                            dropdownColor: tokens.surfaceElevated,
                            decoration: const InputDecoration(labelText: 'Destination Branch'),
                            items: branches
                                .map((b) => DropdownMenuItem<String>(
                                      value: b['branch_id']?.toString(),
                                      child: Text(
                                        b['branch_id']?.toString().toLowerCase() ==
                                                (currentBranchId ?? '').toLowerCase()
                                            ? '${b['name']} (Current)'
                                            : (b['name']?.toString() ?? 'Branch'),
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ))
                                .toList(),
                            onChanged: (val) {
                              setDialogState(() {
                                selectedBranchId = val;
                                selectedOfficerId = null;
                                selectedGroupId = null;
                              });
                            },
                          ),
                          const SizedBox(height: 12),
                          if (isInterBranch)
                            Container(
                              padding: const EdgeInsets.all(12),
                              decoration: BoxDecoration(
                                color: tokens.infoBg,
                                borderRadius: BorderRadius.circular(12),
                              ),
                              child: Row(
                                children: [
                                  Icon(Icons.info_outline_rounded,
                                      color: tokens.infoText, size: 18),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      'Requires Area Manager approval.',
                                      style: TextStyle(fontSize: 12, color: tokens.infoText),
                                    ),
                                  ),
                                ],
                              ),
                            )
                          else ...[
                            DropdownButtonFormField<String>(
                              isExpanded: true,
                              value: branchOfficers.any((o) => o['officer_id'] == selectedOfficerId)
                                  ? selectedOfficerId
                                  : null,
                              dropdownColor: tokens.surfaceElevated,
                              decoration: const InputDecoration(labelText: 'Credit Officer'),
                              items: branchOfficers
                                  .map((o) => DropdownMenuItem<String>(
                                        value: o['officer_id']?.toString(),
                                        child: Text(
                                          o['name']?.toString() ?? 'Credit Officer',
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                      ))
                                  .toList(),
                              onChanged: (val) => setDialogState(() => selectedOfficerId = val),
                            ),
                            const SizedBox(height: 12),
                            DropdownButtonFormField<String>(
                              isExpanded: true,
                              value: selectedGroupId,
                              dropdownColor: tokens.surfaceElevated,
                              decoration:
                                  const InputDecoration(labelText: 'Solidarity Group (Optional)'),
                              items: [
                                DropdownMenuItem<String>(
                                  value: null,
                                  child: Text('Direct / Ungrouped',
                                      style: TextStyle(color: tokens.textMuted)),
                                ),
                                ...branchGroups.map((g) => DropdownMenuItem<String>(
                                      value: g['group_id']?.toString(),
                                      child: Text(
                                        g['name']?.toString() ?? 'Group',
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    )),
                              ],
                              onChanged: (val) => setDialogState(() => selectedGroupId = val),
                            ),
                          ],
                          const SizedBox(height: 12),
                          TextField(
                            controller: reasonCtrl,
                            maxLines: 2,
                            decoration: const InputDecoration(
                              labelText: 'Transfer Reason',
                              hintText: 'Brief justification',
                            ),
                          ),
                        ],
                      ),
            secondaryAction: OutlinedButton(
              onPressed: isSubmitting ? null : () => Navigator.of(ctx).pop(),
              style: IcareSheetContainer.secondaryButtonStyle(tokens, isDialog: isDialog),
              child: const Text('Cancel'),
            ),
            primaryAction: ElevatedButton(
              style: IcareSheetContainer.primaryButtonStyle(
                tokens,
                backgroundColor: tokens.brandPrimary,
                isDialog: isDialog,
              ),
              onPressed: (isSubmitting ||
                      isLoadingOptions ||
                      selectedBranchId == null ||
                      (!isInterBranch && selectedOfficerId == null))
                  ? null
                  : () async {
                      final rText = reasonCtrl.text.trim();
                      if (rText.isEmpty) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(content: Text('Provide a reason for transfer.')),
                        );
                        return;
                      }
                      setDialogState(() => isSubmitting = true);
                      try {
                        final res = await ref.read(coApiServiceProvider).transferClient(
                              clientId: clientId,
                              toBranchId: selectedBranchId!,
                              toOfficerId: isInterBranch ? null : selectedOfficerId,
                              toGroupId: isInterBranch ? null : selectedGroupId,
                              reason: rText,
                            );
                        if (!ctx.mounted) return;
                        Navigator.of(ctx).pop();
                        if (!mounted) return;
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text(res['message'] ?? 'Transfer processed.'),
                            backgroundColor: tokens.successDot,
                          ),
                        );
                        ref.invalidate(portfolioDataProvider);
                        final code = ref.read(selectedClientCodeProvider);
                        if (code != null) ref.invalidate(clientDossierDataProvider(code));
                      } catch (err) {
                        if (ctx.mounted) {
                          setDialogState(() => isSubmitting = false);
                          AppErrorFormatter.showErrorDialog(ctx, err);
                        }
                      }
                    },
              child: isSubmitting
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                    )
                  : Text(isInterBranch ? 'Submit Request' : 'Reassign'),
            ),
          );
        },
      ),
    ).whenComplete(reasonCtrl.dispose);
  }

  Widget _buildKpiCard(
    String title,
    String value,
    String subtitle,
    Color color, {
    bool isAlert = false,
    IconData? icon,
  }) {
    final tokens = IcareSurfaceTokens.of(context);
    final effectiveColor = isAlert ? tokens.dangerText : color;
    return IcareCard(
      backgroundColor: isAlert ? tokens.dangerBg : tokens.surface,
      border: isAlert ? Border.all(color: tokens.dangerBorder) : null,
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  title.toUpperCase(),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.45,
                    color: isAlert ? tokens.dangerText : tokens.textMuted,
                  ),
                ),
              ),
              if (icon != null) ...[
                const SizedBox(width: 6),
                Container(
                  padding: const EdgeInsets.all(4),
                  decoration: BoxDecoration(
                    color: effectiveColor.withValues(alpha: tokens.isDark ? 0.18 : 0.10),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Icon(icon, size: 13, color: effectiveColor),
                ),
              ],
            ],
          ),
          const SizedBox(height: 6),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              value,
              maxLines: 1,
              softWrap: false,
              style: TextStyle(
                fontSize: 16.5,
                fontWeight: FontWeight.w800,
                color: isAlert ? tokens.dangerText : tokens.textPrimary,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
          const SizedBox(height: 2),
          Text(
            subtitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 11,
              color: isAlert ? tokens.dangerText : tokens.textMuted,
              fontWeight: FontWeight.w500,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSmallMetricCard(String title, String value, Color color) {
    final tokens = IcareSurfaceTokens.of(context);
    return IcareCard(
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Row(
            children: [
              Container(
                width: 6.5,
                height: 6.5,
                decoration: BoxDecoration(color: color, shape: BoxShape.circle),
              ),
              const SizedBox(width: 5),
              Expanded(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w600,
                    color: tokens.textMuted,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 5),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              value,
              maxLines: 1,
              softWrap: false,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w800,
                color: tokens.textPrimary,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTinyMetric(IcareSurfaceTokens tokens, String label, String val) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: TextStyle(fontSize: 9.5, color: tokens.textMuted)),
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Text(
            val,
            maxLines: 1,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w700,
              color: tokens.textPrimary,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ),
      ],
    );
  }
}
