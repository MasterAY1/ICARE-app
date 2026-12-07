import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../../core/errors/app_error_formatter.dart';
import '../../../../core/theme/icare_motion.dart';
import '../../../../core/theme/icare_theme_tokens.dart';
import '../../../../core/utils/currency_formatter.dart';
import '../../../../core/widgets/icare_card.dart';
import '../../../../core/widgets/icare_data_table.dart';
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
    final year = ref.watch(bsReportYearProvider);
    final month = ref.watch(bsReportMonthProvider);
    final asyncRep = ref.watch(branchMonthlyStockReportProvider);
    final isMobile = MediaQuery.sizeOf(context).width < 760;

    final now = DateTime.now();
    final years = List<int>.generate(5, (i) => now.year - 2 + i);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        IcareCard(
          padding: const EdgeInsets.all(14),
          child: Wrap(
            spacing: 12,
            runSpacing: 10,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              SizedBox(
                width: 170,
                child: DropdownButtonFormField<int>(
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
                ),
              ),
              SizedBox(
                width: 130,
                child: DropdownButtonFormField<int>(
                  key: ValueKey('mr_y_$year'),
                  initialValue: years.contains(year) ? year : now.year,
                  isExpanded: true,
                  dropdownColor: tokens.surfaceElevated,
                  decoration: umInputDecoration(context, label: 'Year'),
                  items: years.map((y) => DropdownMenuItem(value: y, child: Text('$y'))).toList(),
                  onChanged: (v) => ref.read(bsReportYearProvider.notifier).state = v ?? now.year,
                ),
              ),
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
        asyncRep.when(
          loading: () => const IcareTableSkeleton(rowCount: 6, hasFilterBar: false),
          error: (e, _) => buildUmErrorCard(context, e, onRetry: onRefresh),
          data: (rep) {
            final statusBadge = IcareStatusBadge.fromStatus(rep.status.replaceAll('_', ' '));
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                IcareCard(
                  padding: const EdgeInsets.all(14),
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
                            style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800, color: tokens.textPrimary),
                          ),
                          Text(
                            'Opening + Received + Surplus - Transferred Out - Asset Loan Sales - Cash & Carry Sales - Losses = Closing Stock',
                            style: TextStyle(fontSize: 12, color: tokens.textMuted),
                          ),
                        ],
                      ),
                      Wrap(
                        spacing: 10,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          statusBadge,
                          if (rep.canSubmit)
                            ElevatedButton.icon(
                              onPressed: () => _openSubmitDialog(context, ref, rep.branchId, rep.year, rep.month),
                              icon: const Icon(Icons.send_outlined, size: 16),
                              label: const Text('Submit Monthly Stock Report'),
                              style: ElevatedButton.styleFrom(
                                backgroundColor: tokens.brandPrimary,
                                foregroundColor: Colors.white,
                              ),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),

                Wrap(
                  spacing: 12,
                  runSpacing: 12,
                  children: [
                    SizedBox(
                      width: isMobile ? double.infinity : 195,
                      child: IcareMetricCard(
                        label: 'Opening Stock',
                        value: '${rep.openingUnits}',
                        delta: 'Start of month units',
                      ),
                    ),
                    SizedBox(
                      width: isMobile ? double.infinity : 195,
                      child: IcareMetricCard(
                        label: 'Stock Received',
                        value: '+${rep.receivedHoUnits + rep.receivedBranchUnits}',
                        delta: 'HO: ${rep.receivedHoUnits} | Branch: ${rep.receivedBranchUnits}',
                      ),
                    ),
                    SizedBox(
                      width: isMobile ? double.infinity : 220,
                      child: IcareMetricCard(
                        label: 'Sold (Asset Loan)',
                        value: '${rep.soldAssetLoanUnits} unit(s)',
                        delta: CurrencyFormatter.formatNaira(rep.soldAssetLoanRetailValue),
                      ),
                    ),
                    SizedBox(
                      width: isMobile ? double.infinity : 220,
                      child: IcareMetricCard(
                        label: 'Sold (Cash & Carry)',
                        value: '${rep.soldCashAndCarryUnits} unit(s)',
                        delta: CurrencyFormatter.formatNaira(rep.soldCashAndCarryRetailValue),
                      ),
                    ),
                    SizedBox(
                      width: isMobile ? double.infinity : 210,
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
        ),
      ],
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
    await showIcareDialog<void>(
      context: context,
      builder: (dialogCtx) => StatefulBuilder(
        builder: (ctx, setDlg) {
          final tokens = IcareSurfaceTokens.of(ctx);
          return AlertDialog(
            backgroundColor: tokens.surfaceElevated,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            title: const Text('Submit Monthly Stock Report'),
            content: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 440),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'This certifies your branch stock movement and sale-type report for ${_monthNames[month - 1]} $year and sends it to Head Office Procurement for verification.',
                    style: TextStyle(fontSize: 12.5, color: tokens.textMuted),
                  ),
                  const SizedBox(height: 12),
                  if (err != null) ...[
                    Text(err!, style: TextStyle(color: tokens.dangerText, fontSize: 12)),
                    const SizedBox(height: 8),
                  ],
                  TextField(
                    controller: notesCtrl,
                    maxLines: 3,
                    decoration: umInputDecoration(context, label: 'Branch Manager Notes (optional)'),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: saving ? null : () => Navigator.of(ctx).pop(),
                child: const Text('Cancel'),
              ),
              ElevatedButton(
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
                ),
                child: Text(saving ? 'Submitting...' : 'Submit Report'),
              ),
            ],
          );
        },
      ),
    );
  }
}
