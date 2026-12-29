import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../../core/auth/auth_controller.dart';
import '../../../../core/auth/auth_state.dart';
import '../../../../core/auth/role_utils.dart';
import '../../../../core/errors/app_error_formatter.dart';
import '../../../../core/theme/icare_motion.dart';
import '../../../../core/theme/icare_spacing.dart';
import '../../../../core/theme/icare_theme_tokens.dart';
import '../../../../core/theme/icare_typography.dart';
import '../../../../core/utils/currency_formatter.dart';
import '../../../../core/widgets/icare_card.dart';
import '../../../../core/widgets/icare_data_table.dart';
import '../../../../core/widgets/icare_fintech_mobile_widgets.dart';
import '../../../../core/widgets/icare_grouped_list_card.dart';
import '../../../../core/widgets/icare_metric_card.dart';
import '../../../../core/widgets/icare_skeleton_loader.dart';
import '../../../../core/widgets/icare_status_badge.dart';
import '../../data/datasources/branch_stock_api_service.dart';
import '../providers/branch_stock_providers.dart';
import 'bs_dialogs.dart';
import 'um_shared_widgets.dart';

const List<String> _monthNames = [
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

class BsMonthlyReportTab extends ConsumerWidget {
  final VoidCallback onRefresh;
  final BsFlashCallback onFlash;
  final Future<void> Function(String dataset, String format) onExport;

  const BsMonthlyReportTab({
    super.key,
    required this.onRefresh,
    required this.onFlash,
    required this.onExport,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = IcareSurfaceTokens.of(context);
    final auth = ref.watch(authControllerProvider);
    final role = auth is AuthStateAuthenticated ? auth.user.role : '';
    final isHoOrAm = IcareRoleUtils.isAdmin(role) ||
        IcareRoleUtils.isDirector(role) ||
        IcareRoleUtils.isAuditor(role) ||
        IcareRoleUtils.isAccountManager(role) ||
        IcareRoleUtils.isProcurement(role) ||
        IcareRoleUtils.isAm(role);
    final selectedBranch = ref.watch(bsSelectedBranchProvider);
    final showConsolidated = isHoOrAm &&
        (selectedBranch == 'ALL_HO' ||
            (selectedBranch == null && ref.watch(bsShowConsolidatedReportProvider)));

    final year = ref.watch(bsReportYearProvider);
    final month = ref.watch(bsReportMonthProvider);
    final isMobile = IcareSpacing.isMobile(context);

    final now = DateTime.now();
    final years = List<int>.generate(5, (i) => now.year - 2 + i);

    final monthField = DropdownButtonFormField<int>(
      key: ValueKey('mr_m_$month'),
      initialValue: month,
      isExpanded: true,
      dropdownColor: tokens.surfaceElevated,
      decoration: umInputDecoration(context, label: 'Month'),
      items: List.generate(
        12,
        (i) => DropdownMenuItem(value: i + 1, child: Text(_monthNames[i])),
      ),
      onChanged: (v) => ref.read(bsReportMonthProvider.notifier).state = v ?? now.month,
    );

    final yearField = DropdownButtonFormField<int>(
      key: ValueKey('mr_y_$year'),
      initialValue: years.contains(year) ? year : now.year,
      isExpanded: true,
      dropdownColor: tokens.surfaceElevated,
      decoration: umInputDecoration(context, label: 'Year'),
      items: years.map((y) => DropdownMenuItem(value: y, child: Text('$y'))).toList(),
      onChanged: (v) => ref.read(bsReportYearProvider.notifier).state = v ?? now.year,
    );

    final consolidatedChip = isHoOrAm
        ? FilterChip(
            label: Text(
              isMobile ? 'All Branches Consolidated' : 'All-Branches Consolidated View',
              style: const TextStyle(fontSize: 12),
            ),
            selected: showConsolidated,
            onSelected: (sel) {
              IcareFluidMotion.lightImpactHaptic(
                !IcareFluidMotion.isReduced(context),
              );
              ref.read(bsShowConsolidatedReportProvider.notifier).state = sel;
              if (sel) {
                ref.read(bsSelectedBranchProvider.notifier).state = 'ALL_HO';
              } else if (ref.read(bsSelectedBranchProvider) == 'ALL_HO') {
                ref.read(bsSelectedBranchProvider.notifier).state = null;
              }
            },
          )
        : null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        IcareCard(
          padding: EdgeInsets.all(isMobile ? 12 : 14),
          child: isMobile
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Expanded(flex: 3, child: monthField),
                        const SizedBox(width: 8),
                        Expanded(flex: 2, child: yearField),
                      ],
                    ),
                    if (consolidatedChip != null) ...[
                      const SizedBox(height: 8),
                      Align(
                        alignment: Alignment.centerLeft,
                        child: consolidatedChip,
                      ),
                    ],
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: () => onExport('monthly_report', 'csv'),
                            style: OutlinedButton.styleFrom(
                              minimumSize: const Size.fromHeight(44),
                            ),
                            icon: const Icon(Icons.table_view_outlined, size: 16),
                            label: const Text('Export CSV'),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: () => onExport('monthly_report_pdf', 'pdf'),
                            style: OutlinedButton.styleFrom(
                              minimumSize: const Size.fromHeight(44),
                            ),
                            icon: const Icon(Icons.picture_as_pdf_outlined, size: 16),
                            label: const Text('Export PDF'),
                          ),
                        ),
                      ],
                    ),
                  ],
                )
              : Wrap(
                  spacing: 12,
                  runSpacing: 10,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    SizedBox(width: 170, child: monthField),
                    SizedBox(width: 130, child: yearField),
                    if (consolidatedChip != null) consolidatedChip,
                    OutlinedButton.icon(
                      onPressed: () => onExport('monthly_report', 'csv'),
                      icon: const Icon(Icons.table_view_outlined, size: 16),
                      label: const Text('Export CSV'),
                    ),
                    OutlinedButton.icon(
                      onPressed: () => onExport('monthly_report_pdf', 'pdf'),
                      icon: const Icon(Icons.picture_as_pdf_outlined, size: 16),
                      label: const Text('Export PDF'),
                    ),
                  ],
                ),
        ),
        const SizedBox(height: 14),
        if (showConsolidated)
          _buildConsolidatedSummary(context, ref, tokens, isMobile)
        else
          _buildSingleBranchReport(context, ref, tokens, isMobile),
      ],
    );
  }

  Widget _buildConsolidatedSummary(
    BuildContext context,
    WidgetRef ref,
    IcareSurfaceTokens tokens,
    bool isMobile,
  ) {
    final asyncSummary = ref.watch(institutionMonthlyStockSummaryProvider);
    return asyncSummary.when(
      loading: () => const IcareTableSkeleton(rowCount: 6, hasFilterBar: false),
      error: (e, _) => buildUmErrorCard(context, e, onRetry: onRefresh),
      data: (sum) {
        final t = sum.totals;
        final ho = sum.hoWarehouse;
        final openUnits = (t['opening_units'] as num?)?.toInt() ?? 0;
        final recUnits = ((t['received_ho_units'] as num?)?.toInt() ?? 0) +
            ((t['received_branch_units'] as num?)?.toInt() ?? 0);
        final assetUnits = (t['sold_asset_loan_units'] as num?)?.toInt() ?? 0;
        final assetVal = (t['sold_asset_loan_retail_value'] as num?)?.toDouble() ?? 0.0;
        final cashUnits = (t['sold_cash_and_carry_units'] as num?)?.toInt() ?? 0;
        final cashVal = (t['sold_cash_and_carry_retail_value'] as num?)?.toDouble() ?? 0.0;
        final closeOh = (t['closing_units_on_hand'] as num?)?.toInt() ?? 0;
        final closeVal = (t['closing_retail_value'] as num?)?.toDouble() ?? 0.0;
        final hoUnits = (ho['units_on_hand'] as num?)?.toInt() ?? 0;
        final hoVal = (ho['closing_retail_value'] as num?)?.toDouble() ?? 0.0;

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            IcareCard(
              padding: const EdgeInsets.all(14),
              child: Wrap(
                spacing: 12,
                runSpacing: 8,
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Head Office Consolidated Monthly Stock Report — ${sum.periodLabel}',
                        style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w800, color: tokens.textPrimary),
                      ),
                      Text(
                        'Live institutional stock report across ${sum.branches.length} branches + HO Central Warehouse (unsubmitted branches shown live).',
                        style: TextStyle(fontSize: 12, color: tokens.textMuted),
                      ),
                    ],
                  ),
                  IcareStatusBadge(
                    label: 'HO Warehouse: $hoUnits units (${CurrencyFormatter.formatNaira(hoVal)})',
                    variant: IcareBadgeVariant.info,
                    showDot: false,
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            if (isMobile)
              LayoutBuilder(
                builder: (context, constraints) {
                  final halfW = (constraints.maxWidth - 8) / 2;
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          SizedBox(
                            width: halfW,
                            child: IcareMetricCard(
                              label: 'Branches Opening',
                              value: '$openUnits',
                              delta: 'Start of month units',
                            ),
                          ),
                          SizedBox(
                            width: halfW,
                            child: IcareMetricCard(
                              label: 'Stock Received',
                              value: '+$recUnits',
                              delta: 'HO + inter-branch',
                            ),
                          ),
                          SizedBox(
                            width: halfW,
                            child: IcareMetricCard(
                              label: 'Sold (Asset Loan)',
                              value: '$assetUnits unit(s)',
                              delta: CurrencyFormatter.formatNaira(assetVal),
                            ),
                          ),
                          SizedBox(
                            width: halfW,
                            child: IcareMetricCard(
                              label: 'Sold (Cash & Carry)',
                              value: '$cashUnits unit(s)',
                              delta: CurrencyFormatter.formatNaira(cashVal),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      IcareMetricCard(
                        label: 'Closing Branches Stock',
                        value: '$closeOh unit(s)',
                        delta: 'Avail ${t['closing_units_available'] ?? 0} · ${CurrencyFormatter.formatNaira(closeVal)}',
                        isFullEmerald: true,
                      ),
                    ],
                  );
                },
              )
            else
              Wrap(
                spacing: 12,
                runSpacing: 12,
                children: [
                  SizedBox(
                    width: 195,
                    child: IcareMetricCard(
                      label: 'Branches Opening',
                      value: '$openUnits',
                      delta: 'Start of month units',
                    ),
                  ),
                  SizedBox(
                    width: 195,
                    child: IcareMetricCard(
                      label: 'Stock Received',
                      value: '+$recUnits',
                      delta: 'HO + inter-branch',
                    ),
                  ),
                  SizedBox(
                    width: 220,
                    child: IcareMetricCard(
                      label: 'Sold (Asset Loan)',
                      value: '$assetUnits unit(s)',
                      delta: CurrencyFormatter.formatNaira(assetVal),
                    ),
                  ),
                  SizedBox(
                    width: 220,
                    child: IcareMetricCard(
                      label: 'Sold (Cash & Carry)',
                      value: '$cashUnits unit(s)',
                      delta: CurrencyFormatter.formatNaira(cashVal),
                    ),
                  ),
                  SizedBox(
                    width: 220,
                    child: IcareMetricCard(
                      label: 'Closing Branches Stock',
                      value: '$closeOh unit(s)',
                      delta: 'Avail ${t['closing_units_available'] ?? 0} • ${CurrencyFormatter.formatNaira(closeVal)}',
                      isFullEmerald: true,
                    ),
                  ),
                ],
              ),
            const SizedBox(height: 14),
            if (isMobile)
              IcareGroupedListCard(
                emptyState: const IcareCompactEmptyState(
                  icon: Icons.assessment_outlined,
                  title: 'No branch reports',
                ),
                children: sum.branches.map((b) {
                  return IcareGroupedListTile(
                    leadingIcon: Icons.storefront_outlined,
                    leadingColor: tokens.brandPrimary,
                    leadingBg: tokens.brandSoftBg,
                    title: b.branchName,
                    subtitle: 'Open ${b.openingUnits} · In ${b.receivedHoUnits + b.receivedBranchUnits} · Out ${b.transferredOutUnits} · Close ${b.closingUnitsOnHand}',
                    trailingAmount: CurrencyFormatter.formatNaira(b.closingRetailValue),
                    trailingBadge: IcareStatusBadge.fromStatus(b.status.replaceAll('_', ' ')),
                    onTap: () {
                      IcareFluidMotion.lightImpactHaptic(
                        !IcareFluidMotion.isReduced(context),
                      );
                      ref.read(bsShowConsolidatedReportProvider.notifier).state = false;
                      ref.read(bsSelectedBranchProvider.notifier).state = b.branchId;
                    },
                  );
                }).toList(),
              )
            else
              IcareDataTable(
                minWidth: 1080,
                emptyMessage: 'No operational branches found for ${sum.periodLabel}.',
                columns: const [
                  DataColumn(label: Text('Branch')),
                  DataColumn(label: Text('Status')),
                  DataColumn(label: Text('Opening'), numeric: true),
                  DataColumn(label: Text('Received'), numeric: true),
                  DataColumn(label: Text('Trf Out'), numeric: true),
                  DataColumn(label: Text('Asset Loan Sales'), numeric: true),
                  DataColumn(label: Text('Cash & Carry'), numeric: true),
                  DataColumn(label: Text('Losses / Surplus'), numeric: true),
                  DataColumn(label: Text('Closing Units'), numeric: true),
                  DataColumn(label: Text('Closing Retail'), numeric: true),
                  DataColumn(label: Text('Action')),
                ],
                rows: sum.branches.map((b) {
                  return DataRow(
                    cells: [
                      DataCell(Text(b.branchName, style: TextStyle(fontWeight: FontWeight.w700, color: tokens.textPrimary))),
                      DataCell(IcareStatusBadge.fromStatus(b.status.replaceAll('_', ' '))),
                      DataCell(Text('${b.openingUnits}')),
                      DataCell(Text('${b.receivedHoUnits + b.receivedBranchUnits}')),
                      DataCell(Text('${b.transferredOutUnits}')),
                      DataCell(Text('${b.soldAssetLoanUnits} (${CurrencyFormatter.formatNaira(b.soldAssetLoanRetailValue)})')),
                      DataCell(Text('${b.soldCashAndCarryUnits} (${CurrencyFormatter.formatNaira(b.soldCashAndCarryRetailValue)})')),
                      DataCell(Text('-${b.writeOffAndLossUnits} / +${b.countSurplusUnits}')),
                      DataCell(Text('${b.closingUnitsOnHand}', style: const TextStyle(fontWeight: FontWeight.w800))),
                      DataCell(Text(CurrencyFormatter.formatNaira(b.closingRetailValue))),
                      DataCell(
                        TextButton(
                          onPressed: () {
                            ref.read(bsShowConsolidatedReportProvider.notifier).state = false;
                            ref.read(bsSelectedBranchProvider.notifier).state = b.branchId;
                          },
                          child: const Text('Inspect SKU Lines'),
                        ),
                      ),
                    ],
                  );
                }).toList(),
              ),
          ],
        );
      },
    );
  }

  Widget _buildSingleBranchReport(
    BuildContext context,
    WidgetRef ref,
    IcareSurfaceTokens tokens,
    bool isMobile,
  ) {
    final asyncRep = ref.watch(branchMonthlyStockReportProvider);
    return asyncRep.when(
      loading: () => const IcareTableSkeleton(rowCount: 6, hasFilterBar: false),
      error: (e, _) => buildUmErrorCard(context, e, onRetry: onRefresh),
      data: (rep) {
        final statusBadge = IcareStatusBadge.fromStatus(rep.status.replaceAll('_', ' '));
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            IcareCard(
              padding: EdgeInsets.all(isMobile ? 12 : 14),
              child: Wrap(
                spacing: 12,
                runSpacing: 10,
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '${rep.branchName} — ${rep.periodLabel}',
                        style: TextStyle(fontSize: isMobile ? 15 : 16, fontWeight: FontWeight.w800, color: tokens.textPrimary),
                      ),
                      if (!isMobile)
                        Text(
                          'Opening + Received + Surplus - Transferred Out - Asset Loan Sales - Cash & Carry Sales - Losses = Closing Stock',
                          style: TextStyle(fontSize: 12, color: tokens.textMuted),
                        ),
                    ],
                  ),
                  Wrap(
                    spacing: 10,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      statusBadge,
                      if (rep.canSubmit)
                        ElevatedButton.icon(
                          onPressed: () => _openSubmitDialog(context, ref, rep.branchId, rep.year, rep.month),
                          icon: const Icon(Icons.send_outlined, size: 16),
                          label: Text(isMobile ? 'Submit Report' : 'Submit Monthly Stock Report'),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: tokens.brandPrimary,
                            foregroundColor: Colors.white,
                            minimumSize: isMobile ? const Size.fromHeight(46) : null,
                          ),
                        ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),

            if (isMobile)
              LayoutBuilder(
                builder: (context, constraints) {
                  final halfW = (constraints.maxWidth - 8) / 2;
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          SizedBox(
                            width: halfW,
                            child: IcareMetricCard(
                              label: 'Opening Stock',
                              value: '${rep.openingUnits}',
                              delta: 'Start of month units',
                            ),
                          ),
                          SizedBox(
                            width: halfW,
                            child: IcareMetricCard(
                              label: 'Stock Received',
                              value: '+${rep.receivedHoUnits + rep.receivedBranchUnits}',
                              delta: 'HO ${rep.receivedHoUnits} · Branch ${rep.receivedBranchUnits}',
                            ),
                          ),
                          SizedBox(
                            width: halfW,
                            child: IcareMetricCard(
                              label: 'Sold (Asset Loan)',
                              value: '${rep.soldAssetLoanUnits} unit(s)',
                              delta: CurrencyFormatter.formatNaira(rep.soldAssetLoanRetailValue),
                            ),
                          ),
                          SizedBox(
                            width: halfW,
                            child: IcareMetricCard(
                              label: 'Sold (Cash & Carry)',
                              value: '${rep.soldCashAndCarryUnits} unit(s)',
                              delta: CurrencyFormatter.formatNaira(rep.soldCashAndCarryRetailValue),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      IcareMetricCard(
                        label: 'Closing On Hand',
                        value: '${rep.closingUnitsOnHand}',
                        delta: 'Avail ${rep.closingUnitsAvailable} · ${CurrencyFormatter.formatNaira(rep.closingRetailValue)}',
                        isFullEmerald: true,
                      ),
                    ],
                  );
                },
              )
            else
              Wrap(
                spacing: 12,
                runSpacing: 12,
                children: [
                  SizedBox(
                    width: 195,
                    child: IcareMetricCard(
                      label: 'Opening Stock',
                      value: '${rep.openingUnits}',
                      delta: 'Start of month units',
                    ),
                  ),
                  SizedBox(
                    width: 195,
                    child: IcareMetricCard(
                      label: 'Stock Received',
                      value: '+${rep.receivedHoUnits + rep.receivedBranchUnits}',
                      delta: 'HO: ${rep.receivedHoUnits} | Branch: ${rep.receivedBranchUnits}',
                    ),
                  ),
                  SizedBox(
                    width: 220,
                    child: IcareMetricCard(
                      label: 'Sold (Asset Loan)',
                      value: '${rep.soldAssetLoanUnits} unit(s)',
                      delta: CurrencyFormatter.formatNaira(rep.soldAssetLoanRetailValue),
                    ),
                  ),
                  SizedBox(
                    width: 220,
                    child: IcareMetricCard(
                      label: 'Sold (Cash & Carry)',
                      value: '${rep.soldCashAndCarryUnits} unit(s)',
                      delta: CurrencyFormatter.formatNaira(rep.soldCashAndCarryRetailValue),
                    ),
                  ),
                  SizedBox(
                    width: 210,
                    child: IcareMetricCard(
                      label: 'Closing On Hand',
                      value: '${rep.closingUnitsOnHand}',
                      delta: 'Avail: ${rep.closingUnitsAvailable} • ${CurrencyFormatter.formatNaira(rep.closingRetailValue)}',
                      isFullEmerald: true,
                    ),
                  ),
                ],
              ),
            const SizedBox(height: 14),

            if (isMobile)
              IcareGroupedListCard(
                emptyState: const IcareCompactEmptyState(
                  icon: Icons.inventory_2_outlined,
                  title: 'No stock report lines',
                ),
                children: rep.lines.map((ln) {
                  return IcareGroupedListTile(
                    leadingIcon: Icons.inventory_2_outlined,
                    leadingColor: tokens.brandPrimary,
                    leadingBg: tokens.brandSoftBg,
                    title: ln.itemName,
                    subtitle: '${ln.skuCode} · Open ${ln.openingUnits} · In ${ln.receivedHoUnits + ln.receivedBranchUnits} · Asset ${ln.soldAssetLoanUnits} · Cash ${ln.soldCashAndCarryUnits}',
                    trailingAmount: CurrencyFormatter.formatNaira(ln.closingRetailValue),
                    trailingBadge: IcareStatusBadge(
                      label: '${ln.closingUnits} units',
                      variant: ln.closingUnits > 0 ? IcareBadgeVariant.success : IcareBadgeVariant.neutral,
                      showDot: false,
                    ),
                  );
                }).toList(),
              )
            else
              IcareDataTable(
                minWidth: 1080,
                emptyMessage: 'No stock balances or movements recorded for ${rep.periodLabel}.',
                columns: const [
                  DataColumn(label: Text('SKU & Item')),
                  DataColumn(label: Text('Opening'), numeric: true),
                  DataColumn(label: Text('HO In'), numeric: true),
                  DataColumn(label: Text('Branch In'), numeric: true),
                  DataColumn(label: Text('Trf Out'), numeric: true),
                  DataColumn(label: Text('Asset Loan Sales'), numeric: true),
                  DataColumn(label: Text('Cash & Carry Sales'), numeric: true),
                  DataColumn(label: Text('Losses / Surplus'), numeric: true),
                  DataColumn(label: Text('Closing Units'), numeric: true),
                  DataColumn(label: Text('Closing Retail'), numeric: true),
                ],
                rows: rep.lines.map((ln) {
                  return DataRow(
                    cells: [
                      DataCell(
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Text(ln.itemName, style: TextStyle(fontWeight: FontWeight.w700, color: tokens.textPrimary)),
                            Text('${ln.skuCode} • ${ln.category}', style: TextStyle(fontSize: 11, color: tokens.textMuted)),
                          ],
                        ),
                      ),
                      DataCell(Text('${ln.openingUnits}')),
                      DataCell(Text('${ln.receivedHoUnits}')),
                      DataCell(Text('${ln.receivedBranchUnits}')),
                      DataCell(Text('${ln.transferredOutUnits}')),
                      DataCell(
                        Text(
                          '${ln.soldAssetLoanUnits} (${CurrencyFormatter.formatNaira(ln.soldAssetLoanRetailValue)})',
                        ),
                      ),
                      DataCell(
                        Text(
                          '${ln.soldCashAndCarryUnits} (${CurrencyFormatter.formatNaira(ln.soldCashAndCarryRetailValue)})',
                        ),
                      ),
                      DataCell(Text('-${ln.writeOffAndLossUnits} / +${ln.countSurplusUnits}')),
                      DataCell(Text('${ln.closingUnits}', style: const TextStyle(fontWeight: FontWeight.w800))),
                      DataCell(Text(CurrencyFormatter.formatNaira(ln.closingRetailValue))),
                    ],
                  );
                }).toList(),
              ),
          ],
        );
      },
    );
  }

  Future<void> _openSubmitDialog(
    BuildContext context,
    WidgetRef ref,
    String branchId,
    int year,
    int month,
  ) async {
    final notesCtrl = TextEditingController();
    bool saving = false;
    String? err;
    await showIcareAdaptiveSheet<void>(
      context: context,
      mobileHeightFactor: 0.62,
      peekHeightFactor: 0.52,
      fitContent: true,
      builder: (dialogCtx, isDialog) => StatefulBuilder(
        builder: (ctx, setDlg) {
          final tokens = IcareSurfaceTokens.of(ctx);
          return SafeArea(
            top: false,
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                isDialog ? 24 : 16,
                isDialog ? 20 : 10,
                isDialog ? 24 : 16,
                MediaQuery.of(ctx).viewInsets.bottom + (isDialog ? 20 : 16),
              ),
              child: ConstrainedBox(
                constraints: BoxConstraints(maxWidth: isDialog ? 440 : double.infinity),
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (!isDialog)
                        Center(
                          child: Container(
                            width: 36,
                            height: 4,
                            margin: const EdgeInsets.only(bottom: 14),
                            decoration: BoxDecoration(
                              color: tokens.borderSubtle,
                              borderRadius: BorderRadius.circular(999),
                            ),
                          ),
                        ),
                      Text(
                        isDialog ? 'Submit Monthly Stock Report' : 'Submit Stock Report',
                        style: isDialog
                            ? TextStyle(
                                fontSize: 18,
                                fontWeight: FontWeight.w800,
                                color: tokens.textPrimary,
                              )
                            : IcareTypography.sheetTitleMobile
                                .copyWith(color: tokens.textPrimary),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        isDialog
                            ? 'This certifies your branch stock movement and sale-type report for ${_monthNames[month - 1]} $year and sends it to Head Office Procurement for verification.'
                            : '${_monthNames[month - 1]} $year · Certify & send to Head Office.',
                        style: TextStyle(fontSize: 12.5, color: tokens.textMuted),
                      ),
                      const SizedBox(height: 12),
                      if (err != null) ...[
                        Container(
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: tokens.dangerBg,
                            borderRadius: BorderRadius.circular(
                              IcareSpacing.radiusInputMobile,
                            ),
                          ),
                          child: Text(
                            err!,
                            style: TextStyle(color: tokens.dangerText, fontSize: 12),
                          ),
                        ),
                        const SizedBox(height: 10),
                      ],
                      TextField(
                        controller: notesCtrl,
                        maxLines: 3,
                        decoration: umInputDecoration(context, label: 'Notes (optional)'),
                      ),
                      const SizedBox(height: 16),
                      Row(
                        children: [
                          Expanded(
                            child: OutlinedButton(
                              onPressed: saving ? null : () => Navigator.of(ctx).pop(),
                              style: OutlinedButton.styleFrom(
                                minimumSize: const Size.fromHeight(46),
                              ),
                              child: const Text('Cancel'),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: ElevatedButton(
                              onPressed: saving
                                  ? null
                                  : () async {
                                      setDlg(() {
                                        saving = true;
                                        err = null;
                                      });
                                      try {
                                        await ref.read(branchStockApiServiceProvider).submitMonthlyReport(
                                              branchId: branchId,
                                              year: year,
                                              month: month,
                                              bmNotes: notesCtrl.text.trim(),
                                            );
                                        onFlash('Monthly Stock Report submitted to Head Office.');
                                        onRefresh();
                                        if (ctx.mounted) Navigator.of(ctx).pop();
                                      } catch (e) {
                                        setDlg(() {
                                          saving = false;
                                          err = AppErrorDetails.from(e).message;
                                        });
                                      }
                                    },
                              style: ElevatedButton.styleFrom(
                                backgroundColor: tokens.brandPrimary,
                                foregroundColor: Colors.white,
                                minimumSize: const Size.fromHeight(46),
                              ),
                              child: Text(saving ? 'Submitting...' : 'Submit Report'),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
    notesCtrl.dispose();
  }
}
