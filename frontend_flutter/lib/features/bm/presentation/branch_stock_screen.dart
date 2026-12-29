import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/auth/auth_controller.dart';
import '../../../core/auth/auth_state.dart';
import '../../../core/auth/role_utils.dart';
import '../../../core/errors/app_error_formatter.dart';
import '../../../core/theme/icare_motion.dart';
import '../../../core/theme/icare_spacing.dart';
import '../../../core/theme/icare_theme_tokens.dart';
import '../../../core/widgets/icare_card.dart';
import '../../../core/widgets/icare_status_badge.dart';
import '../../shared/utils/file_download_helper.dart';
import '../data/datasources/branch_stock_api_service.dart';
import '../data/models/branch_stock_models.dart';
import 'providers/branch_stock_providers.dart';
import 'widgets/bs_adjustments_tab.dart';
import 'widgets/bs_dispatches_tab.dart';
import 'widgets/bs_monthly_report_tab.dart';
import 'widgets/bs_movements_tab.dart';
import 'widgets/bs_requisitions_tab.dart';
import 'widgets/bs_stock_tab.dart';
import 'widgets/um_shared_widgets.dart';

class BranchStockScreen extends ConsumerStatefulWidget {
  const BranchStockScreen({super.key});

  @override
  ConsumerState<BranchStockScreen> createState() => _BranchStockScreenState();
}

class _BranchStockScreenState extends ConsumerState<BranchStockScreen> {
  int _activeTab = 0;
  String? _bannerMsg;
  bool _bannerErr = false;
  bool _isExporting = false;

  void _flash(String message, {bool isError = false}) {
    if (!mounted) return;
    setState(() {
      _bannerMsg = message;
      _bannerErr = isError;
    });
  }

  void _refreshAll() {
    invalidateBranchStockProviders(ref);
  }

  Future<void> _exportDataset(String dataset, String format) async {
    setState(() => _isExporting = true);
    try {
      final api = ref.read(branchStockApiServiceProvider);
      final bytes = await api.exportFile(
        dataset: dataset,
        format: format,
        branchId: ref.read(bsSelectedBranchProvider),
        year: dataset.contains('monthly') ? ref.read(bsReportYearProvider) : null,
        month: dataset.contains('monthly') ? ref.read(bsReportMonthProvider) : null,
        category: dataset == 'stock' ? ref.read(bsCategoryFilterProvider) : null,
        search: dataset == 'stock' ? ref.read(bsSearchProvider) : null,
      );
      final ext = format == 'pdf' ? 'pdf' : 'csv';
      final mime = format == 'pdf' ? 'application/pdf' : 'text/csv';
      final stamp = DateTime.now().toIso8601String().substring(0, 10);
      final saved = await downloadBlobFile(bytes, 'ICARE_${dataset}_$stamp.$ext', mime);
      _flash(saved != null ? 'Exported file to $saved' : 'Prepared ${ext.toUpperCase()} download.');
    } catch (e) {
      _flash(AppErrorDetails.from(e).message, isError: true);
    } finally {
      if (mounted) setState(() => _isExporting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = IcareSurfaceTokens.of(context);
    final auth = ref.watch(authControllerProvider);
    final user = auth is AuthStateAuthenticated ? auth.user : null;
    final role = user?.role ?? '';
    final blocked = IcareRoleUtils.isCo(role) || IcareRoleUtils.isHr(role) || IcareRoleUtils.normalizeKey(role) == 'unknown';

    if (blocked) {
      return IcareCard(
        topAccentColor: tokens.dangerDot,
        child: Row(
          children: [
            Icon(Icons.gpp_bad_outlined, color: tokens.dangerDot, size: 22),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                'You do not have permission to access Branch Stock Inventory.',
                style: TextStyle(fontWeight: FontWeight.w600, color: tokens.dangerText),
              ),
            ),
          ],
        ),
      );
    }

    final overview = ref.watch(branchStockOverviewProvider).valueOrNull;
    final selectedBranch = ref.watch(bsSelectedBranchProvider);
    final branches = overview?.branches ?? const <StockBranchOptionModel>[];
    final isHoOrAm = IcareRoleUtils.isAdmin(role) ||
        IcareRoleUtils.isDirector(role) ||
        IcareRoleUtils.isAuditor(role) ||
        IcareRoleUtils.isAccountManager(role) ||
        IcareRoleUtils.isProcurement(role) ||
        IcareRoleUtils.isAm(role);
    final isReadOnly = overview != null
        ? !overview.permissions.canBranchWrite
        : (IcareRoleUtils.isAuditor(role) ||
            IcareRoleUtils.isAm(role) ||
            IcareRoleUtils.isDirector(role) ||
            IcareRoleUtils.isAccountManager(role) ||
            IcareRoleUtils.isProcurement(role));
    final pending = overview?.pendingCounts ?? const BranchStockPendingCountsModel();
    final showBranchSelector = isHoOrAm ||
        branches.length > 1 ||
        (!IcareRoleUtils.isBm(role) && branches.isNotEmpty);
    final effectiveDropdownValue = isHoOrAm && (selectedBranch == null || selectedBranch == 'ALL_HO')
        ? 'ALL_HO'
        : (branches.any((b) => b.branchId == (selectedBranch ?? overview?.branchId))
            ? (selectedBranch ?? overview?.branchId)
            : (branches.isNotEmpty ? branches.first.branchId : (isHoOrAm ? 'ALL_HO' : null)));

    final isMobile = IcareSpacing.isMobile(context);

    final tabStripChildren = [
      _subTab(0, 'Branch Stock', Icons.inventory_2_outlined, tokens),
      _subTab(
        1,
        'Dispatches & Transfers',
        Icons.local_shipping_outlined,
        tokens,
        badgeCount: pending.incomingDispatches + pending.pendingTransfersOut,
      ),
      _subTab(2, 'Requisitions', Icons.add_shopping_cart_outlined, tokens, badgeCount: pending.openRequisitions),
      _subTab(3, 'Count & Write-Offs', Icons.fact_check_outlined, tokens, badgeCount: pending.pendingAdjustments),
      _subTab(4, 'Monthly Report', Icons.assessment_outlined, tokens),
      _subTab(5, 'Movement Audit Log', Icons.history_edu_outlined, tokens),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        IcareCard(
          padding: EdgeInsets.all(isMobile ? 12 : 16),
          child: isMobile
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Wrap(
                            spacing: 8,
                            runSpacing: 4,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              Text(
                                'Branch Stock',
                                style: TextStyle(
                                  fontSize: 18,
                                  fontWeight: FontWeight.w800,
                                  color: tokens.textPrimary,
                                ),
                              ),
                              if (isReadOnly)
                                const IcareStatusBadge(
                                  label: 'Read-Only Oversight',
                                  variant: IcareBadgeVariant.info,
                                ),
                            ],
                          ),
                        ),
                        IconButton(
                          tooltip: 'Export CSV',
                          onPressed: _isExporting
                              ? null
                              : () => _exportDataset(
                                    _activeTab == 1
                                        ? 'dispatches'
                                        : (_activeTab == 4
                                            ? 'monthly_report'
                                            : (_activeTab == 5
                                                ? 'movements'
                                                : 'stock')),
                                    'csv',
                                  ),
                          icon: _isExporting
                              ? const SizedBox(
                                  width: 18,
                                  height: 18,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : const Icon(Icons.download_outlined, size: 20),
                        ),
                        IconButton(
                          tooltip: 'Refresh Branch Stock',
                          onPressed: _refreshAll,
                          icon: const Icon(Icons.refresh, size: 20),
                        ),
                      ],
                    ),
                    if (showBranchSelector && effectiveDropdownValue != null) ...[
                      const SizedBox(height: 10),
                      DropdownButtonFormField<String>(
                        key: ValueKey('bs_br_$effectiveDropdownValue'),
                        initialValue: effectiveDropdownValue,
                        isExpanded: true,
                        dropdownColor: tokens.surfaceElevated,
                        decoration: umInputDecoration(
                          context,
                          label: 'Operational Scope',
                        ),
                        items: [
                          if (isHoOrAm)
                            const DropdownMenuItem(
                              value: 'ALL_HO',
                              child: Text('All Branches + Head Office'),
                            ),
                          ...branches.map(
                            (b) => DropdownMenuItem(
                              value: b.branchId,
                              child: Text(b.name),
                            ),
                          ),
                        ],
                        onChanged: (v) {
                          ref.read(bsSelectedBranchProvider.notifier).state = v;
                          _refreshAll();
                        },
                      ),
                    ],
                  ],
                )
              : Wrap(
                  spacing: 12,
                  runSpacing: 12,
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Wrap(
                          spacing: 8,
                          runSpacing: 4,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Text(
                              'Branch Stock Inventory Control',
                              style: TextStyle(
                                fontSize: 19,
                                fontWeight: FontWeight.w800,
                                color: tokens.textPrimary,
                              ),
                            ),
                            if (isReadOnly)
                              const IcareStatusBadge(
                                label: 'Read-Only Oversight',
                                variant: IcareBadgeVariant.info,
                              ),
                          ],
                        ),
                        const SizedBox(height: 4),
                        Text(
                          isReadOnly
                              ? 'Inspect branch physical inventory, incoming waybills, transfer approvals, write-offs, and monthly stock reports.'
                              : 'Confirm incoming dispatches, track reorder alerts, request restocks and transfers, submit write-offs, and certify monthly stock reports.',
                          style: TextStyle(fontSize: 12.5, color: tokens.textMuted),
                        ),
                      ],
                    ),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        if (showBranchSelector && effectiveDropdownValue != null)
                          SizedBox(
                            width: 230,
                            child: DropdownButtonFormField<String>(
                              key: ValueKey('bs_br_$effectiveDropdownValue'),
                              initialValue: effectiveDropdownValue,
                              isExpanded: true,
                              dropdownColor: tokens.surfaceElevated,
                              decoration: umInputDecoration(
                                context,
                                label: 'Operational Scope',
                              ),
                              items: [
                                if (isHoOrAm)
                                  const DropdownMenuItem(
                                    value: 'ALL_HO',
                                    child: Text('All Branches + Head Office'),
                                  ),
                                ...branches.map(
                                  (b) => DropdownMenuItem(
                                    value: b.branchId,
                                    child: Text(b.name),
                                  ),
                                ),
                              ],
                              onChanged: (v) {
                                ref.read(bsSelectedBranchProvider.notifier).state =
                                    v;
                                _refreshAll();
                              },
                            ),
                          ),
                        OutlinedButton.icon(
                          onPressed: _isExporting
                              ? null
                              : () => _exportDataset(
                                    _activeTab == 1
                                        ? 'dispatches'
                                        : (_activeTab == 4
                                            ? 'monthly_report'
                                            : (_activeTab == 5
                                                ? 'movements'
                                                : 'stock')),
                                    'csv',
                                  ),
                          icon: const Icon(Icons.download_outlined, size: 16),
                          label: Text(_isExporting ? 'Exporting...' : 'Export CSV'),
                        ),
                        IconButton(
                          tooltip: 'Refresh Branch Stock',
                          onPressed: _refreshAll,
                          icon: const Icon(Icons.refresh),
                        ),
                      ],
                    ),
                  ],
                ),
        ),
        const SizedBox(height: 12),

        if (_bannerMsg != null) ...[
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: _bannerErr ? tokens.dangerBg : tokens.successBg,
              borderRadius: BorderRadius.circular(
                isMobile ? IcareSpacing.radiusInputMobile : 8,
              ),
              border: Border.all(
                color: _bannerErr ? tokens.dangerBorder : tokens.successBorder,
              ),
            ),
            child: Row(
              children: [
                Icon(
                  _bannerErr ? Icons.error_outline : Icons.check_circle_outline,
                  size: 18,
                  color: _bannerErr ? tokens.dangerDot : tokens.successDot,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    _bannerMsg!,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: _bannerErr ? tokens.dangerText : tokens.successText,
                    ),
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.close, size: 16),
                  onPressed: () => setState(() => _bannerMsg = null),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
        ],

        if (isMobile)
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: tabStripChildren
                  .map((w) => Padding(padding: const EdgeInsets.only(right: 8), child: w))
                  .toList(),
            ),
          )
        else
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: tabStripChildren,
          ),
        const SizedBox(height: 14),

        if (_activeTab == 0)
          BsStockTab(onRefresh: _refreshAll, onFlash: _flash)
        else if (_activeTab == 1)
          BsDispatchesTab(onRefresh: _refreshAll, onFlash: _flash)
        else if (_activeTab == 2)
          BsRequisitionsTab(onRefresh: _refreshAll, onFlash: _flash)
        else if (_activeTab == 3)
          BsAdjustmentsTab(onRefresh: _refreshAll, onFlash: _flash)
        else if (_activeTab == 4)
          BsMonthlyReportTab(onRefresh: _refreshAll, onFlash: _flash, onExport: _exportDataset)
        else
          BsMovementsTab(onRefresh: _refreshAll),
      ],
    );
  }

  Widget _subTab(
    int idx,
    String label,
    IconData icon,
    IcareSurfaceTokens tokens, {
    int badgeCount = 0,
  }) {
    final active = _activeTab == idx;
    final isMobile = IcareSpacing.isMobile(context);
    final radius = BorderRadius.circular(isMobile ? 999 : 8);
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: radius,
        onTap: () {
          if (isMobile) {
            IcareFluidMotion.lightImpactHaptic(
              !IcareFluidMotion.isReduced(context),
            );
          }
          setState(() => _activeTab = idx);
        },
        child: Container(
          padding: EdgeInsets.symmetric(
            horizontal: isMobile ? 12 : 14,
            vertical: isMobile ? 8.5 : 10,
          ),
          decoration: BoxDecoration(
            color: active ? tokens.brandPrimary : tokens.surface,
            borderRadius: radius,
            border: Border.all(
              color: active
                  ? tokens.brandPrimary
                  : tokens.borderSubtle.withValues(alpha: isMobile ? 0.7 : 1),
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 15, color: active ? Colors.white : tokens.textSecondary),
              const SizedBox(width: 6),
              Text(
                label,
                style: TextStyle(
                  fontSize: isMobile ? 12.5 : 13,
                  fontWeight: FontWeight.w700,
                  color: active ? Colors.white : tokens.textPrimary,
                ),
              ),
              if (badgeCount > 0) ...[
                const SizedBox(width: 7),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                  decoration: BoxDecoration(
                    color: active ? Colors.white.withValues(alpha: 0.22) : tokens.warningBg,
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    '$badgeCount',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w800,
                      color: active ? Colors.white : tokens.warningText,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
