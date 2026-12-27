import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/theme/icare_motion.dart';
import '../../../../core/theme/icare_theme_tokens.dart';
import '../../../../core/utils/currency_formatter.dart';
import '../../../../core/widgets/icare_card.dart';
import '../../../../core/widgets/icare_fintech_mobile_widgets.dart';
import '../../../../core/widgets/icare_grouped_list_card.dart';
import '../../../../core/widgets/icare_sheet_container.dart';
import '../../../../core/widgets/icare_skeleton_loader.dart';
import '../../../../core/widgets/icare_status_badge.dart';
import '../../../co/presentation/portfolio_overview_screen.dart';
import '../../../co/presentation/widgets/co_shared_widgets.dart';
import '../co_app_scaffold.dart';

/// Adaptive popup (draggable bottom sheet on mobile, centered modal on desktop)
/// allowing Branch Managers (all pending loans) and Area Managers (loans > ₦300k)
/// to inspect a borrower's Risk Rating, Permanent Credit History, Collection
/// Compliance, Loans, and Savings WITHOUT leaving the Approval Queue.
Future<void> showClientDossierEligibilitySheet({
  required BuildContext context,
  required WidgetRef ref,
  required String clientCode,
  required String clientName,
  double? requestedAmount,
  String? requestedProduct,
  String? branchName,
  bool showFullDossierButton = false,
  int initialTabIndex = 0,
}) {
  return showIcareAdaptiveSheet<void>(
    context: context,
    enablePeekSnap: false,
    mobileHeightFactor: 0.90,
    desktopConstraints: const BoxConstraints(maxWidth: 760, maxHeight: 680),
    builder: (dialogCtx, isDialog) => _ClientEligibilitySheetContent(
      clientCode: clientCode,
      clientName: clientName,
      requestedAmount: requestedAmount,
      requestedProduct: requestedProduct,
      branchName: branchName,
      showFullDossierButton: showFullDossierButton,
      initialTabIndex: initialTabIndex,
      isDialog: isDialog,
    ),
  );
}

class _ClientEligibilitySheetContent extends ConsumerStatefulWidget {
  final String clientCode;
  final String clientName;
  final double? requestedAmount;
  final String? requestedProduct;
  final String? branchName;
  final bool showFullDossierButton;
  final int initialTabIndex;
  final bool isDialog;

  const _ClientEligibilitySheetContent({
    required this.clientCode,
    required this.clientName,
    this.requestedAmount,
    this.requestedProduct,
    this.branchName,
    required this.showFullDossierButton,
    required this.initialTabIndex,
    required this.isDialog,
  });

  @override
  ConsumerState<_ClientEligibilitySheetContent> createState() =>
      _ClientEligibilitySheetContentState();
}

class _ClientEligibilitySheetContentState
    extends ConsumerState<_ClientEligibilitySheetContent> {
  late int _tabIndex;

  static const _tabs = <({String label, IconData icon})>[
    (label: 'Risk & Eligibility', icon: Icons.verified_user_outlined),
    (label: 'Collections', icon: Icons.event_available_outlined),
    (label: 'Loans', icon: Icons.history_edu_outlined),
    (label: 'Savings', icon: Icons.account_balance_wallet_outlined),
  ];

  @override
  void initState() {
    super.initState();
    _tabIndex = widget.initialTabIndex.clamp(0, _tabs.length - 1);
  }

  IcareBadgeVariant _statusVariant(String status) {
    final s = status.toUpperCase();
    if (s.contains('ACTIVE') ||
        s.contains('PAID') ||
        s.contains('ON LOAN') ||
        s.contains('COMPLETED') ||
        s.contains('FULL') ||
        s.contains('POSTED')) {
      return IcareBadgeVariant.success;
    }
    if (s.contains('OVERDUE') ||
        s.contains('DEFAULT') ||
        s.contains('MISSED') ||
        s.contains('SUSPENDED')) {
      return IcareBadgeVariant.danger;
    }
    if (s.contains('PARTIAL') || s.contains('REVERSED') || s.contains('INACTIVE')) {
      return IcareBadgeVariant.warning;
    }
    return IcareBadgeVariant.info;
  }

  @override
  Widget build(BuildContext context) {
    final tokens = IcareSurfaceTokens.of(context);
    final dossierAsync = ref.watch(clientDossierDataProvider(widget.clientCode));

    return IcareSheetContainer(
      isDialog: widget.isDialog,
      title: widget.clientName,
      metaLabel: widget.branchName != null && widget.branchName!.isNotEmpty
          ? '${widget.clientCode} · ${widget.branchName}'
          : widget.clientCode,
      icon: Icons.verified_user_outlined,
      iconColor: tokens.brandPrimary,
      iconBg: tokens.brandSoftBg,
      scrollableBody: true,
      onClose: () => Navigator.of(context).pop(),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (widget.requestedAmount != null) ...[
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
              decoration: BoxDecoration(
                color: tokens.infoBg,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Row(
                children: [
                  Icon(Icons.request_quote_outlined, size: 16, color: tokens.infoText),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      widget.requestedProduct != null && widget.requestedProduct!.isNotEmpty
                          ? 'Requested: ${CurrencyFormatter.formatNaira(widget.requestedAmount!)} · ${widget.requestedProduct}'
                          : 'Requested: ${CurrencyFormatter.formatNaira(widget.requestedAmount!)}',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w800,
                        color: tokens.infoText,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
          ],
          dossierAsync.when(
            loading: () => const IcareListSkeleton(itemCount: 4),
            error: (err, _) => CoInlineErrorCard(
              error: err,
              onRetry: () => ref.invalidate(clientDossierDataProvider(widget.clientCode)),
            ),
            data: (dossier) => _buildLoadedBody(tokens, dossier),
          ),
        ],
      ),
      secondaryAction: widget.showFullDossierButton
          ? OutlinedButton.icon(
              key: const Key('eligibility_sheet_full_dossier_btn'),
              onPressed: () {
                IcareFluidMotion.lightImpactHaptic(
                  !IcareFluidMotion.isReduced(context),
                );
                ref.read(selectedClientCodeProvider.notifier).state = widget.clientCode;
                Navigator.of(context).pop();
                ref.read(activeCoPageProvider.notifier).state = 'Client Dossier';
              },
              style: IcareSheetContainer.secondaryButtonStyle(
                tokens,
                isDialog: widget.isDialog,
              ),
              icon: const Icon(Icons.badge_outlined, size: 15),
              label: const Text('Full Dossier'),
            )
          : null,
      primaryAction: ElevatedButton(
        key: const Key('eligibility_sheet_done_btn'),
        onPressed: () => Navigator.of(context).pop(),
        style: IcareSheetContainer.primaryButtonStyle(
          tokens,
          backgroundColor: tokens.brandPrimary,
          isDialog: widget.isDialog,
        ),
        child: const Text('Done'),
      ),
    );
  }

  Widget _buildLoadedBody(IcareSurfaceTokens tokens, Map<String, dynamic> dossier) {
    final banner = dossier['executive_banner'] as Map<String, dynamic>? ?? {};
    final lifecycle = dossier['lifecycle_status'] as Map<String, dynamic>? ?? {};
    final riskRating = dossier['risk_rating'] as Map<String, dynamic>? ?? {};
    final creditHistory = dossier['credit_history'] as Map<String, dynamic>? ?? {};
    final recoveryHistory = dossier['overdue_recovery_history'] as List<dynamic>? ?? [];
    final comp = dossier['collection_compliance'] as Map<String, dynamic>? ?? {};
    final compTable = (comp['compliance_table'] ?? comp['rows']) as List<dynamic>? ?? [];
    final loans = dossier['loan_history'] as List<dynamic>? ?? [];
    final savings = dossier['savings_ledger'] as List<dynamic>? ?? [];

    final outBal = (banner['outstanding_balance'] as num?)?.toDouble() ?? 0.0;
    final savBal = (banner['savings_balance'] as num?)?.toDouble() ?? 0.0;
    final activeCred = (banner['total_active_credit'] as num?)?.toDouble() ?? 0.0;
    final statusRaw =
        (banner['account_status'] ?? lifecycle['current_status'] ?? 'Registered').toString();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        // Compact 3-column live balance strip
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            color: tokens.surfaceHover,
            borderRadius: BorderRadius.circular(14),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: _balanceCol(
                      tokens,
                      'Outstanding',
                      CurrencyFormatter.formatNaira(outBal),
                      outBal > 0 ? tokens.dangerText : tokens.textPrimary,
                    ),
                  ),
                  Expanded(
                    child: _balanceCol(
                      tokens,
                      'Savings',
                      CurrencyFormatter.formatNaira(savBal),
                      tokens.brandPrimary,
                    ),
                  ),
                  Expanded(
                    child: _balanceCol(
                      tokens,
                      'Active Credit',
                      CurrencyFormatter.formatNaira(activeCred),
                      tokens.textPrimary,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              IcareStatusBadge(
                label: statusRaw,
                variant: _statusVariant(statusRaw),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),

        // Segmented Pill Switcher
        Container(
          padding: const EdgeInsets.all(4),
          decoration: BoxDecoration(
            color: tokens.surfaceSubtle,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: tokens.borderSubtle),
          ),
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            physics: const BouncingScrollPhysics(),
            child: Row(
              children: List.generate(_tabs.length, (i) {
                final t = _tabs[i];
                final isSel = _tabIndex == i;
                return Padding(
                  padding: EdgeInsets.only(right: i == _tabs.length - 1 ? 0 : 4),
                  child: InkWell(
                    key: Key('eligibility_tab_$i'),
                    onTap: () {
                      IcareFluidMotion.selectionHaptic(
                        !IcareFluidMotion.isReduced(context),
                      );
                      setState(() => _tabIndex = i);
                    },
                    borderRadius: BorderRadius.circular(9),
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 140),
                      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
                      decoration: BoxDecoration(
                        color: isSel ? tokens.surfaceElevated : Colors.transparent,
                        borderRadius: BorderRadius.circular(9),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            t.icon,
                            size: 13.5,
                            color: isSel ? tokens.brandPrimary : tokens.textMuted,
                          ),
                          const SizedBox(width: 5),
                          Text(
                            t.label,
                            maxLines: 1,
                            softWrap: false,
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: isSel ? FontWeight.w800 : FontWeight.w600,
                              color: isSel ? tokens.textPrimary : tokens.textMuted,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              }),
            ),
          ),
        ),
        const SizedBox(height: 12),

        if (_tabIndex == 0)
          _buildRiskTab(tokens, riskRating, creditHistory, recoveryHistory)
        else if (_tabIndex == 1)
          _buildCollectionsTab(tokens, comp, compTable)
        else if (_tabIndex == 2)
          _buildLoansTab(tokens, loans)
        else
          _buildSavingsTab(tokens, savings),
      ],
    );
  }

  Widget _buildRiskTab(
    IcareSurfaceTokens tokens,
    Map<String, dynamic> riskRating,
    Map<String, dynamic> ch,
    List<dynamic> recoveryHistory,
  ) {
    if (riskRating.isEmpty && ch.isEmpty && recoveryHistory.isEmpty) {
      return const IcareCompactEmptyState(
        icon: Icons.verified_outlined,
        title: 'No risk rating data',
      );
    }

    final tier = riskRating['rating_tier']?.toString() ?? ch['risk_grade']?.toString() ?? 'D';
    final label = riskRating['rating_label']?.toString() ?? 'Unrated';
    final adjScore = (riskRating['adjusted_score'] as num?)?.toDouble() ?? 0.0;
    final compPct = (riskRating['compliance_pct'] as num?)?.toDouble() ?? 0.0;
    final recMax = (riskRating['recommended_max_loan'] as num?)?.toDouble() ?? 0.0;
    final upgradeOk = riskRating['eligible_for_upgrade'] == true;
    final paidM = (riskRating['paid_meetings'] as num?)?.toInt() ?? 0;
    final partM = (riskRating['part_payment_meetings'] as num?)?.toInt() ?? 0;
    final missedM = (riskRating['missed_meetings'] as num?)?.toInt() ?? 0;
    final consecMissed = (riskRating['consecutive_missed'] as num?)?.toInt() ?? 0;
    final completed = (riskRating['loans_completed'] as num?)?.toInt() ??
        (ch['loans_completed'] as num?)?.toInt() ??
        0;
    final overdueBal = (riskRating['overdue_balance'] as num?)?.toDouble() ?? 0.0;

    final qAction = (ch['qualification_action'] ?? '').toString().toUpperCase();
    final histMissed = (ch['historical_missed_count'] as num?)?.toInt() ?? 0;
    final defFlags = (ch['past_defaulter_flags'] as num?)?.toInt() ?? 0;
    final onTimePct = (ch['on_time_pct'] as num?)?.toDouble() ?? 0.0;
    final recommendation = ch['recommendation']?.toString() ?? '';

    Color tierColor = tokens.brandPrimary;
    Color tierBg = tokens.brandSoftBg;
    if (tier == 'B') {
      tierColor = tokens.warningText;
      tierBg = tokens.warningBg;
    } else if (tier == 'C' || tier == 'D') {
      tierColor = tokens.dangerText;
      tierBg = tokens.dangerBg;
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (riskRating.isNotEmpty)
          IcareCard(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      width: 48,
                      height: 48,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: tierBg,
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: Text(
                        tier,
                        style: TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.w800,
                          color: tierColor,
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            label,
                            style: TextStyle(
                              fontSize: 14.5,
                              fontWeight: FontWeight.w800,
                              color: tokens.textPrimary,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            'Score ${adjScore.toStringAsFixed(1)} · Compliance ${compPct.toStringAsFixed(1)}%',
                            style: TextStyle(fontSize: 11.5, color: tokens.textMuted),
                          ),
                          const SizedBox(height: 4),
                          IcareStatusBadge(
                            label: upgradeOk ? 'Eligible for Upgrade' : 'Upgrade Hold',
                            variant: upgradeOk
                                ? IcareBadgeVariant.success
                                : IcareBadgeVariant.warning,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: _metricTile(
                        tokens,
                        'Recommended Cap',
                        CurrencyFormatter.formatNaira(recMax),
                        tokens.brandPrimary,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: _metricTile(
                        tokens,
                        'Overdue Balance',
                        CurrencyFormatter.formatNaira(overdueBal),
                        overdueBal > 0 ? tokens.dangerText : tokens.brandPrimary,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(child: _metricTile(tokens, 'Paid', '$paidM', tokens.brandPrimary)),
                    const SizedBox(width: 8),
                    Expanded(child: _metricTile(tokens, 'Partial', '$partM', tokens.warningText)),
                    const SizedBox(width: 8),
                    Expanded(
                      child: _metricTile(
                        tokens,
                        'Missed',
                        '$missedM',
                        missedM > 0 ? tokens.dangerText : tokens.textPrimary,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: _metricTile(
                        tokens,
                        'Missed Streak',
                        '$consecMissed',
                        consecMissed > 0 ? tokens.dangerText : tokens.textPrimary,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: _metricTile(
                        tokens,
                        'Loans Completed',
                        '$completed',
                        tokens.infoText,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        if (ch.isNotEmpty) ...[
          const SizedBox(height: 10),
          IcareCard(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      'Permanent Credit History',
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w800,
                        color: tokens.textPrimary,
                      ),
                    ),
                    if (qAction.isNotEmpty)
                      IcareStatusBadge(
                        label: qAction.replaceAll('_', ' '),
                        variant: qAction == 'UPGRADE'
                            ? IcareBadgeVariant.success
                            : (qAction == 'NOT_QUALIFIED'
                                ? IcareBadgeVariant.danger
                                : (qAction == 'DOWNGRADE'
                                    ? IcareBadgeVariant.warning
                                    : IcareBadgeVariant.info)),
                        showDot: false,
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: _metricTile(
                        tokens,
                        'On-Time',
                        '${onTimePct.toStringAsFixed(1)}%',
                        tokens.brandPrimary,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: _metricTile(
                        tokens,
                        'Past Missed',
                        '$histMissed',
                        histMissed > 0 ? tokens.warningText : tokens.successText,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: _metricTile(
                        tokens,
                        'Default Flags',
                        '$defFlags',
                        defFlags > 0 ? tokens.dangerText : tokens.successText,
                      ),
                    ),
                  ],
                ),
                if (recommendation.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Text(
                    recommendation,
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: tokens.textSecondary,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
        if (recoveryHistory.isNotEmpty) ...[
          const SizedBox(height: 10),
          IcareGroupedListCard(
            dividerIndent: 14,
            dividerEndIndent: 14,
            children: recoveryHistory.take(5).map((raw) {
              final rec = raw is Map ? Map<String, dynamic>.from(raw) : <String, dynamic>{};
              final dt = rec['recovery_date']?.toString() ?? '';
              final amt = (rec['recovered_amount'] as num?)?.toDouble() ?? 0.0;
              final isFull =
                  (rec['recovery_type']?.toString().toUpperCase() ?? '') == 'FULL_RECOVERY';
              return IcareGroupedListTile(
                title: dt.length > 10 ? dt.substring(0, 10) : dt,
                subtitle: isFull ? 'Full overdue recovery' : 'Partial overdue recovery',
                trailing: Text(
                  CurrencyFormatter.formatNaira(amt),
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w800,
                    color: tokens.brandPrimary,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              );
            }).toList(),
          ),
        ],
      ],
    );
  }

  Widget _buildCollectionsTab(
    IcareSurfaceTokens tokens,
    Map<String, dynamic> comp,
    List<dynamic> compTable,
  ) {
    final m = comp['metrics'] as Map<String, dynamic>? ?? {};
    final exp = ((comp['total_expected'] ?? m['total_expected']) as num?)?.toDouble() ?? 0.0;
    final col = ((comp['total_collected'] ?? m['total_collected']) as num?)?.toDouble() ?? 0.0;
    final variance = ((comp['collection_variance'] ??
                m['variance'] ??
                m['collection_variance']) as num?)
            ?.toDouble() ??
        0.0;
    final rate = ((comp['compliance_rate'] ?? m['compliance_rate']) as num?)?.toDouble() ?? 0.0;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: _metricTile(
                tokens,
                'Expected',
                CurrencyFormatter.formatNaira(exp),
                tokens.textPrimary,
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: _metricTile(
                tokens,
                'Collected',
                CurrencyFormatter.formatNaira(col),
                tokens.brandPrimary,
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: _metricTile(
                tokens,
                'Variance',
                CurrencyFormatter.formatNaira(variance),
                variance <= 0 ? tokens.brandPrimary : tokens.dangerText,
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: _metricTile(
                tokens,
                'Compliance',
                '${rate.toStringAsFixed(1)}%',
                rate >= 90 ? tokens.brandPrimary : tokens.dangerText,
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        if (compTable.isEmpty)
          const IcareCompactEmptyState(
            icon: Icons.event_available_outlined,
            title: 'No meeting records yet',
          )
        else
          IcareGroupedListCard(
            dividerIndent: 14,
            dividerEndIndent: 14,
            children: compTable.take(12).map((row) {
              final expM = ((row['expected'] ?? row['expected_amount']) as num?)?.toDouble() ?? 0.0;
              final colM =
                  ((row['collected'] ?? row['amount_paid'] ?? row['collected_amount']) as num?)
                          ?.toDouble() ??
                      0.0;
              final st = row['compliance_status']?.toString() ??
                  row['status']?.toString() ??
                  'Recorded';
              return IcareGroupedListTile(
                title: row['meeting_date']?.toString() ?? '',
                subtitle: 'Expected ${CurrencyFormatter.formatNaira(expM)}',
                trailing: Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      CurrencyFormatter.formatNaira(colM),
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w800,
                        color: tokens.brandPrimary,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                    const SizedBox(height: 2),
                    IcareStatusBadge(
                      label: st,
                      variant: _statusVariant(st),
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

  Widget _buildLoansTab(IcareSurfaceTokens tokens, List<dynamic> loans) {
    if (loans.isEmpty) {
      return const IcareCompactEmptyState(
        icon: Icons.history_edu_outlined,
        title: 'No loan records yet',
      );
    }
    return IcareGroupedListCard(
      dividerIndent: 14,
      dividerEndIndent: 14,
      children: loans.map((l) {
        final rem = (l['remaining_balance'] as num?)?.toDouble() ?? 0.0;
        final princ = (l['principal'] as num?)?.toDouble() ?? 0.0;
        final st = l['status']?.toString() ?? 'Unknown';
        return IcareGroupedListTile(
          title: l['product_name']?.toString() ?? 'Loan Facility',
          subtitle:
              '${l['disbursement_date'] ?? ''} · Principal ${CurrencyFormatter.formatNaira(princ)}',
          trailing: Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                CurrencyFormatter.formatNaira(rem),
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w800,
                  color: rem > 0 ? tokens.dangerText : tokens.brandPrimary,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
              const SizedBox(height: 2),
              IcareStatusBadge(
                label: st,
                variant: _statusVariant(st),
                showDot: false,
              ),
            ],
          ),
        );
      }).toList(),
    );
  }

  Widget _buildSavingsTab(IcareSurfaceTokens tokens, List<dynamic> savings) {
    final visible = savings.where((s) => s['is_reversed'] != true).toList();
    if (visible.isEmpty) {
      return const IcareCompactEmptyState(
        icon: Icons.account_balance_wallet_outlined,
        title: 'No savings entries yet',
      );
    }
    return IcareGroupedListCard(
      dividerIndent: 14,
      dividerEndIndent: 14,
      children: visible.take(15).map((s) {
        final dep = (s['deposit'] as num?)?.toDouble() ?? 0.0;
        final wd = (s['withdrawal'] as num?)?.toDouble() ?? 0.0;
        final bal = (s['net_balance'] as num?)?.toDouble() ??
            (s['running_balance'] as num?)?.toDouble() ??
            0.0;
        final isDep = dep > 0;
        return IcareGroupedListTile(
          title: isDep ? 'Deposit' : (wd > 0 ? 'Withdrawal' : 'Entry'),
          subtitle: s['date']?.toString() ?? '',
          trailing: Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                isDep
                    ? '+${CurrencyFormatter.formatNaira(dep)}'
                    : '-${CurrencyFormatter.formatNaira(wd)}',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w800,
                  color: isDep ? tokens.brandPrimary : tokens.dangerText,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
              const SizedBox(height: 2),
              Text(
                'Bal ${CurrencyFormatter.formatNaira(bal)}',
                style: TextStyle(
                  fontSize: 10.5,
                  color: tokens.textMuted,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
        );
      }).toList(),
    );
  }

  Widget _balanceCol(IcareSurfaceTokens tokens, String label, String value, Color color) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: TextStyle(fontSize: 10.5, color: tokens.textMuted)),
        const SizedBox(height: 2),
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Text(
            value,
            maxLines: 1,
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w800,
              color: color,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ),
      ],
    );
  }

  Widget _metricTile(IcareSurfaceTokens tokens, String label, String value, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: tokens.surfaceHover,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 10, fontWeight: FontWeight.w600, color: tokens.textMuted),
          ),
          const SizedBox(height: 2),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              value,
              maxLines: 1,
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w800,
                color: color,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
