import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/theme/icare_theme_tokens.dart';
import '../../../../core/widgets/icare_card.dart';
import '../../../../core/widgets/icare_data_table.dart';
import '../../../../core/widgets/icare_status_badge.dart';
import '../../../admin/presentation/widgets/admin_responsive.dart';
import '../../../reports/presentation/reports_export_screen.dart';
import '../../../shared/presentation/co_app_scaffold.dart';
import '../../data/models/finance_dashboard_models.dart';

class FinanceMonthlyCloseTab extends StatefulWidget {
  final FinanceDashboardModel data;
  final AdminSize size;
  final WidgetRef ref;

  const FinanceMonthlyCloseTab({
    super.key,
    required this.data,
    required this.size,
    required this.ref,
  });

  @override
  State<FinanceMonthlyCloseTab> createState() => _FinanceMonthlyCloseTabState();
}

class _FinanceMonthlyCloseTabState extends State<FinanceMonthlyCloseTab> {
  String _areaFilter = 'ALL';
  String _statusFilter = 'ALL';
  String _search = '';
  final TextEditingController _searchCtrl = TextEditingController();

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  void _openBranchReport(
    FinanceMonthlyCloseItemModel row,
    ReportSection section,
  ) {
    final close = widget.data.monthlyClose;
    widget.ref.read(reportsTargetBranchProvider.notifier).state = row.branchName;
    widget.ref.read(reportsTargetYearProvider.notifier).state = close.year;
    widget.ref.read(reportsTargetMonthProvider.notifier).state = close.month;
    widget.ref.read(activeReportSectionProvider.notifier).state = section;
    widget.ref.read(reportsSidebarExpandedProvider.notifier).state = true;
    widget.ref.read(activeCoPageProvider.notifier).state = 'Reports & Export';
  }

  IcareBadgeVariant _statusVariant(String status) {
    switch (status.toUpperCase()) {
      case 'ADMIN_LOCKED':
      case 'AREA_SEALED':
      case 'AM_VERIFIED':
        return IcareBadgeVariant.success;
      case 'BM_SUBMITTED':
        return IcareBadgeVariant.info;
      case 'RETURNED_FOR_CORRECTION':
        return IcareBadgeVariant.danger;
      default:
        return IcareBadgeVariant.warning;
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = IcareSurfaceTokens.of(context);
    final close = widget.data.monthlyClose;
    final c = close.counts;
    final size = widget.size;

    final areas = close.branches
        .map((b) => b.areaName)
        .where((a) => a.trim().isNotEmpty)
        .toSet()
        .toList()
      ..sort();

    final filtered = close.branches.where((b) {
      if (_areaFilter != 'ALL' && b.areaName != _areaFilter) return false;
      if (_statusFilter != 'ALL' && b.status != _statusFilter) return false;
      if (_search.isNotEmpty) {
        final q = _search.toLowerCase();
        return b.branchName.toLowerCase().contains(q) ||
            b.areaName.toLowerCase().contains(q) ||
            b.statusLabel.toLowerCase().contains(q);
      }
      return true;
    }).toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Status Summary Strip
        IcareCard(
          padding: EdgeInsets.all(size.isCompact ? 14 : 18),
          topAccentColor: tokens.brandPrimary,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    Icons.event_note_outlined,
                    size: 18,
                    color: tokens.brandPrimary,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Monthly Close Tracker — ${close.periodLabel}',
                          style: TextStyle(
                            fontSize: 14.5,
                            fontWeight: FontWeight.w800,
                            color: tokens.textPrimary,
                          ),
                        ),
                        Text(
                          '${c.totalBranches} branch(es) tracked • ${c.totalUnclosedEodDates} unclosed prior working day(s)',
                          style: TextStyle(
                            fontSize: 11.5,
                            color: tokens.textMuted,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  _countChip('All (${c.totalBranches})', 'ALL', IcareBadgeVariant.neutral),
                  _countChip('Draft (${c.draft})', 'DRAFT', IcareBadgeVariant.warning),
                  _countChip('Submitted by BM (${c.submittedByBm})', 'BM_SUBMITTED', IcareBadgeVariant.info),
                  _countChip('Endorsed by AM (${c.endorsedByAm})', 'AM_VERIFIED', IcareBadgeVariant.success),
                  _countChip('Area Sealed (${c.areaSealed})', 'AREA_SEALED', IcareBadgeVariant.success),
                  _countChip('Locked (${c.locked})', 'ADMIN_LOCKED', IcareBadgeVariant.success),
                  if (c.returned > 0)
                    _countChip('Returned (${c.returned})', 'RETURNED_FOR_CORRECTION', IcareBadgeVariant.danger),
                  IcareStatusBadge(
                    label: '${c.branchesWithUnclosedEod} Branch(es) with Unclosed EODs',
                    variant: c.branchesWithUnclosedEod > 0
                        ? IcareBadgeVariant.danger
                        : IcareBadgeVariant.success,
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),

        // Matrix Card
        IcareCard(
          padding: EdgeInsets.all(size.isCompact ? 14 : 18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Wrap(
                spacing: 10,
                runSpacing: 10,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  SizedBox(
                    width: size.isCompact ? double.infinity : 260,
                    child: TextField(
                      controller: _searchCtrl,
                      onChanged: (v) => setState(() => _search = v.trim()),
                      decoration: InputDecoration(
                        hintText: 'Search branch, area, or status...',
                        prefixIcon: const Icon(Icons.search, size: 18),
                        isDense: true,
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 10,
                        ),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(8),
                        ),
                      ),
                    ),
                  ),
                  if (areas.length > 1)
                    SizedBox(
                      width: size.isCompact ? double.infinity : 210,
                      child: DropdownButtonFormField<String>(
                        initialValue: _areaFilter,
                        isExpanded: true,
                        isDense: true,
                        decoration: InputDecoration(
                          labelText: 'Area',
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 10,
                          ),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(8),
                          ),
                        ),
                        items: [
                          const DropdownMenuItem(
                            value: 'ALL',
                            child: Text(
                              'All Areas',
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          ...areas.map(
                            (a) => DropdownMenuItem(
                              value: a,
                              child: Text(
                                a,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ),
                        ],
                        onChanged: (v) =>
                            setState(() => _areaFilter = v ?? 'ALL'),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 12),

              if (filtered.isEmpty)
                Container(
                  padding: const EdgeInsets.all(20),
                  decoration: BoxDecoration(
                    color: tokens.surfaceSubtle,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: tokens.borderSubtle),
                  ),
                  child: Text(
                    'No branch month-end records match the current filter.',
                    style: TextStyle(fontSize: 13, color: tokens.textMuted),
                  ),
                )
              else if (size.isCompact)
                Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: filtered.map((b) {
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: IcareCard(
                        padding: const EdgeInsets.all(12),
                        topAccentColor: b.unclosedEodCount > 0
                            ? tokens.dangerDot
                            : tokens.brandPrimary,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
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
                                          fontSize: 11,
                                          color: tokens.textMuted,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                IcareStatusBadge(
                                  label: b.statusLabel,
                                  variant: _statusVariant(b.status),
                                ),
                              ],
                            ),
                            const SizedBox(height: 8),
                            Wrap(
                              spacing: 8,
                              runSpacing: 6,
                              children: [
                                _stepBadge(tokens, 'BM', b.bmSubmitted),
                                _stepBadge(tokens, 'AM', b.amEndorsed),
                                _stepBadge(
                                  tokens,
                                  b.adminLocked ? 'Locked' : 'Sealed',
                                  b.areaSealed || b.adminLocked,
                                ),
                                if (b.unclosedEodCount > 0)
                                  IcareStatusBadge(
                                    label: '${b.unclosedEodCount} Unclosed EOD',
                                    variant: IcareBadgeVariant.danger,
                                    showDot: false,
                                  ),
                              ],
                            ),
                            const SizedBox(height: 8),
                            Align(
                              alignment: Alignment.centerRight,
                              child: OutlinedButton.icon(
                                onPressed: () => _openBranchReport(
                                  b,
                                  ReportSection.receiptsAndPayments,
                                ),
                                icon: const Icon(
                                  Icons.open_in_new,
                                  size: 15,
                                ),
                                label: const Text('Open Reports'),
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  }).toList(),
                )
              else
                IcareDataTable(
                  minWidth: 880,
                  columns: const [
                    DataColumn(label: Text('Branch & Area')),
                    DataColumn(label: Text('Status')),
                    DataColumn(label: Text('BM Submission')),
                    DataColumn(label: Text('AM Endorsement')),
                    DataColumn(label: Text('Area Seal / Lock')),
                    DataColumn(label: Text('Unclosed EODs'), numeric: true),
                    DataColumn(label: Text('Open Reports')),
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
                                  fontSize: 10.5,
                                  color: tokens.textMuted,
                                ),
                              ),
                            ],
                          ),
                        ),
                        DataCell(
                          IcareStatusBadge(
                            label: b.statusLabel,
                            variant: _statusVariant(b.status),
                          ),
                        ),
                        DataCell(
                          _stageText(
                            tokens,
                            done: b.bmSubmitted,
                            doneText: b.bmName ?? 'Submitted',
                            pendingText: 'Pending',
                          ),
                        ),
                        DataCell(
                          _stageText(
                            tokens,
                            done: b.amEndorsed,
                            doneText: b.amName ?? 'Endorsed',
                            pendingText: 'Pending',
                          ),
                        ),
                        DataCell(
                          _stageText(
                            tokens,
                            done: b.areaSealed || b.adminLocked,
                            doneText: b.adminLocked ? 'Locked' : 'Sealed',
                            pendingText: 'Open',
                          ),
                        ),
                        DataCell(
                          Tooltip(
                            message: b.unclosedEodDates.isEmpty
                                ? 'No unclosed prior working days'
                                : b.unclosedEodDates.join(', '),
                            child: IcareStatusBadge(
                              label: b.unclosedEodCount == 0
                                  ? 'Clear'
                                  : '${b.unclosedEodCount} Day(s)',
                              variant: b.unclosedEodCount == 0
                                  ? IcareBadgeVariant.success
                                  : IcareBadgeVariant.danger,
                              showDot: false,
                            ),
                          ),
                        ),
                        DataCell(
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              TextButton.icon(
                                onPressed: () => _openBranchReport(
                                  b,
                                  ReportSection.overview,
                                ),
                                icon: const Icon(Icons.open_in_new, size: 15),
                                label: const Text('Statements'),
                              ),
                              PopupMenuButton<ReportSection>(
                                tooltip: 'Jump to report section',
                                icon: Icon(
                                  Icons.more_vert,
                                  size: 18,
                                  color: tokens.textSecondary,
                                ),
                                onSelected: (sec) => _openBranchReport(b, sec),
                                itemBuilder: (_) => const [
                                  PopupMenuItem(
                                    value: ReportSection.receiptsAndPayments,
                                    child: Text('Receipts & Payments'),
                                  ),
                                  PopupMenuItem(
                                    value: ReportSection.trialBalance,
                                    child: Text('Trial Balance'),
                                  ),
                                  PopupMenuItem(
                                    value: ReportSection.annex1Sundry,
                                    child: Text('Annex-1 Details'),
                                  ),
                                  PopupMenuItem(
                                    value: ReportSection.bankReconciliation,
                                    child: Text('Bank Reconciliation'),
                                  ),
                                  PopupMenuItem(
                                    value: ReportSection.exports,
                                    child: Text('Export Vault'),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ],
                    );
                  }).toList(),
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _countChip(String label, String statusValue, IcareBadgeVariant v) {
    final selected = _statusFilter == statusValue;
    return ChoiceChip(
      label: Text(
        label,
        style: TextStyle(
          fontSize: 11.5,
          fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
        ),
      ),
      selected: selected,
      onSelected: (_) => setState(() => _statusFilter = statusValue),
    );
  }

  Widget _stepBadge(IcareSurfaceTokens tokens, String label, bool done) {
    return IcareStatusBadge(
      label: '$label: ${done ? 'Done' : 'Pending'}',
      variant: done ? IcareBadgeVariant.success : IcareBadgeVariant.neutral,
      showDot: false,
    );
  }

  Widget _stageText(
    IcareSurfaceTokens tokens, {
    required bool done,
    required String doneText,
    required String pendingText,
  }) {
    return Text(
      done ? doneText : pendingText,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        fontSize: 12,
        fontWeight: done ? FontWeight.w600 : FontWeight.w400,
        color: done ? tokens.successText : tokens.textMuted,
      ),
    );
  }
}
