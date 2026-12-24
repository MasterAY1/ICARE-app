import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/theme/icare_theme_tokens.dart';
import '../../../core/utils/currency_formatter.dart';
import '../../../core/widgets/icare_card.dart';
import '../../../core/widgets/icare_data_table.dart';
import '../../../core/widgets/icare_metric_card.dart';
import '../../../core/widgets/icare_skeleton_loader.dart';
import '../../../core/widgets/icare_status_badge.dart';
import '../../shared/presentation/co_app_scaffold.dart';
import '../../shared/utils/file_download_helper.dart';
import '../data/models/audit_models.dart';
import 'providers/audit_providers.dart';
import 'widgets/audit_shared_widgets.dart';

class AuditorDashboardScreen extends ConsumerStatefulWidget {
  const AuditorDashboardScreen({super.key});

  @override
  ConsumerState<AuditorDashboardScreen> createState() =>
      _AuditorDashboardScreenState();
}

class _AuditorDashboardScreenState
    extends ConsumerState<AuditorDashboardScreen> {
  String _period = 'today';
  String _selectedArea = 'ALL';
  String _selectedBranchId = 'ALL';
  bool _anomaliesOnly = false;
  final _searchCtrl = TextEditingController();

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  void _openAuditTab(String tab, {String? branchName}) {
    ref.read(auditTargetTabProvider.notifier).state = tab;
    if (branchName != null && branchName.isNotEmpty) {
      ref.read(auditTargetBranchNameProvider.notifier).state = branchName;
    }
    ref.read(activeCoPageProvider.notifier).state = 'Audit Ledger';
  }

  Future<void> _exportAuditPack(AuditCommandSummaryModel data) async {
    String esc(String s) {
      final clean = s.replaceAll('"', '""');
      return '"$clean"';
    }

    final buf = StringBuffer();
    buf.writeln(
      'Branch,Area,Integrity Status,Checks Passed,Cash & Bank Variance,Open Exceptions,Critical Exceptions,Pending Reversals,EOD Status,Unclosed Prior Days,Monthly Close',
    );
    for (final row in data.branchMatrix) {
      buf.writeln([
        esc(row.branchName),
        esc(row.areaName),
        esc(row.isBalanced ? 'Balanced' : 'Variance Detected'),
        '${row.checksPassed}/${row.checksTotal}',
        row.cashBankVariance.toStringAsFixed(2),
        '${row.openExceptions}',
        '${row.criticalExceptions}',
        '${row.pendingReversals}',
        esc(row.eodLabel),
        '${row.unclosedPriorDays}',
        esc(row.monthlyCloseLabel),
      ].join(','));
    }
    final bytes = utf8.encode(buf.toString());
    await downloadBlobFile(
      bytes,
      'icare_audit_control_pack_${data.period}.csv',
      'text/csv',
    );
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Audit control pack exported as CSV.'),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = IcareSurfaceTokens.of(context);
    final query = AuditCommandQuery(
      period: _period,
      branchId: _selectedBranchId == 'ALL' ? null : _selectedBranchId,
      areaName: _selectedArea == 'ALL' ? null : _selectedArea,
    );
    final asyncSummary = ref.watch(auditCommandSummaryProvider(query));

    ref.listen<int>(globalRefreshSignalProvider, (prev, next) {
      if (next != prev) {
        ref.invalidate(auditCommandSummaryProvider);
      }
    });

    return asyncSummary.when(
      loading: () => const IcareTableSkeleton(rowCount: 6, hasFilterBar: true),
      error: (err, _) => buildAuditErrorCard(
        context,
        err,
        onRetry: () => ref.invalidate(auditCommandSummaryProvider(query)),
      ),
      data: (data) => LayoutBuilder(
        builder: (context, constraints) {
          final width = constraints.maxWidth;
          final isDesktop = width >= 960;
          final isMobile = width < 640;

          final search = _searchCtrl.text.trim().toLowerCase();
          final filteredRows = data.branchMatrix.where((r) {
            if (_anomaliesOnly &&
                r.isBalanced &&
                r.criticalExceptions == 0 &&
                r.warningExceptions == 0 &&
                r.unclosedPriorDays == 0 &&
                r.pendingReversals == 0) {
              return false;
            }
            if (search.isNotEmpty) {
              return r.branchName.toLowerCase().contains(search) ||
                  r.areaName.toLowerCase().contains(search);
            }
            return true;
          }).toList();

          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _buildHeader(tokens, data, isMobile),
              const SizedBox(height: 16),
              _buildKpiStrip(tokens, data, width),
              const SizedBox(height: 18),
              _buildBranchMatrixSection(
                tokens,
                filteredRows,
                data.branchMatrix.length,
                isMobile,
              ),
              const SizedBox(height: 18),
              if (isDesktop)
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: _buildExceptionAlertsCard(
                        tokens,
                        data.exceptionAlerts,
                      ),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: _buildReversalsCard(
                        tokens,
                        data.recentReversals,
                      ),
                    ),
                  ],
                )
              else ...[
                _buildExceptionAlertsCard(tokens, data.exceptionAlerts),
                const SizedBox(height: 14),
                _buildReversalsCard(tokens, data.recentReversals),
              ],
            ],
          );
        },
      ),
    );
  }

  Widget _buildHeader(
    IcareSurfaceTokens tokens,
    AuditCommandSummaryModel data,
    bool isMobile,
  ) {
    final branchItems = data.branchOptions;
    final hasSelectedBranch = _selectedBranchId == 'ALL' ||
        branchItems.any((b) => b.branchId == _selectedBranchId);
    final safeBranchVal = hasSelectedBranch ? _selectedBranchId : 'ALL';

    final hasSelectedArea = _selectedArea == 'ALL' ||
        data.areaOptions.contains(_selectedArea);
    final safeAreaVal = hasSelectedArea ? _selectedArea : 'ALL';

    return IcareCard(
      padding: EdgeInsets.all(isMobile ? 14 : 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 12,
            runSpacing: 10,
            children: [
              ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: isMobile ? double.infinity : 580,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          'Internal Audit & Controls Command Center',
                          style: TextStyle(
                            fontSize: isMobile ? 19 : 23,
                            fontWeight: FontWeight.w800,
                            color: tokens.textPrimary,
                            letterSpacing: -0.3,
                          ),
                        ),
                        IcareStatusBadge(
                          label: 'Read-Only Audit Scope',
                          variant: IcareBadgeVariant.info,
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Live institutional integrity monitoring, control exceptions, reversal register, and close compliance (${data.periodLabel}).',
                      style: TextStyle(fontSize: 12.5, color: tokens.textMuted),
                    ),
                  ],
                ),
              ),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  OutlinedButton.icon(
                    onPressed: () => _openAuditTab('360° Explorer & Timeline'),
                    icon: const Icon(Icons.travel_explore, size: 16),
                    label: const Text('Open 360° Explorer'),
                  ),
                  ElevatedButton.icon(
                    onPressed: () => _exportAuditPack(data),
                    icon: const Icon(Icons.download_outlined, size: 16),
                    label: const Text('Export Audit Pack'),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: tokens.brandPrimaryDark,
                      foregroundColor: Colors.white,
                    ),
                  ),
                  IconButton(
                    tooltip: 'Refresh Audit Summary',
                    onPressed: () => ref.invalidate(auditCommandSummaryProvider),
                    icon: Icon(Icons.refresh, color: tokens.textSecondary),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 14),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              _buildPeriodSwitcher(tokens),
              SizedBox(
                width: isMobile ? double.infinity : 190,
                child: DropdownButtonFormField<String>(
                  value: safeAreaVal,
                  isExpanded: true,
                  dropdownColor: tokens.surfaceElevated,
                  decoration: const InputDecoration(
                    isDense: true,
                    labelText: 'Area',
                    border: OutlineInputBorder(),
                    contentPadding:
                        EdgeInsets.symmetric(horizontal: 10, vertical: 10),
                  ),
                  items: [
                    const DropdownMenuItem(
                      value: 'ALL',
                      child: Text(
                        'All Areas',
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    ...data.areaOptions.map(
                      (a) => DropdownMenuItem(
                        value: a,
                        child: Text(a, overflow: TextOverflow.ellipsis),
                      ),
                    ),
                  ],
                  onChanged: (val) {
                    if (val != null) {
                      setState(() {
                        _selectedArea = val;
                        _selectedBranchId = 'ALL';
                      });
                    }
                  },
                ),
              ),
              SizedBox(
                width: isMobile ? double.infinity : 210,
                child: DropdownButtonFormField<String>(
                  value: safeBranchVal,
                  isExpanded: true,
                  dropdownColor: tokens.surfaceElevated,
                  decoration: const InputDecoration(
                    isDense: true,
                    labelText: 'Branch',
                    border: OutlineInputBorder(),
                    contentPadding:
                        EdgeInsets.symmetric(horizontal: 10, vertical: 10),
                  ),
                  items: [
                    const DropdownMenuItem(
                      value: 'ALL',
                      child: Text(
                        'All Branches',
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    ...branchItems.map(
                      (b) => DropdownMenuItem(
                        value: b.branchId,
                        child: Text(
                          b.name,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ),
                  ],
                  onChanged: (val) {
                    if (val != null) {
                      setState(() => _selectedBranchId = val);
                    }
                  },
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildPeriodSwitcher(IcareSurfaceTokens tokens) {
    const items = [
      ('today', 'Today'),
      ('month', 'This Month'),
      ('ytd', 'YTD'),
    ];
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: tokens.surfaceSubtle,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: tokens.borderSubtle),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: items.map((item) {
          final selected = _period == item.$1;
          return InkWell(
            onTap: () => setState(() => _period = item.$1),
            borderRadius: BorderRadius.circular(6),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
              decoration: BoxDecoration(
                color: selected ? tokens.brandPrimaryDark : Colors.transparent,
                borderRadius: BorderRadius.circular(6),
              ),
              child: Text(
                item.$2,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  color: selected ? Colors.white : tokens.textSecondary,
                ),
              ),
            ),
          );
        }).toList(),
      ),
    );
  }

  Widget _buildKpiStrip(
    IcareSurfaceTokens tokens,
    AuditCommandSummaryModel data,
    double width,
  ) {
    final cols = width >= 1120 ? 5 : (width >= 720 ? 3 : (width >= 480 ? 2 : 1));
    final cardWidth = (width - (cols - 1) * 12) / cols;
    final sw = data.sixWayWatch;
    final ex = data.exceptionsSummary;
    final rv = data.reversalsSummary;
    final eod = data.eodCompliance;
    final cleanVar = sw.ledgerVarianceExposure < 0.01;

    return Wrap(
      spacing: 12,
      runSpacing: 12,
      children: [
        SizedBox(
          width: cardWidth,
          child: IcareMetricCard(
            label: 'Branches Balanced (6-Way)',
            value: '${sw.balancedBranches} / ${sw.totalBranches}',
            delta: sw.unbalancedBranches == 0
                ? 'All control checks reconciled'
                : '${sw.unbalancedBranches} branch(es) flagged',
            topBorderColor: sw.unbalancedBranches == 0
                ? tokens.successDot
                : tokens.dangerDot,
            statusTextColor: sw.unbalancedBranches == 0
                ? tokens.successText
                : tokens.dangerText,
            icon: Icons.verified_outlined,
          ),
        ),
        SizedBox(
          width: cardWidth,
          child: IcareMetricCard(
            label: 'Open Control Exceptions',
            value: '${ex.totalOpen}',
            delta:
                '${ex.criticalCount} critical · ${ex.warningCount} warning',
            topBorderColor: ex.criticalCount > 0
                ? tokens.dangerDot
                : (ex.warningCount > 0 ? tokens.warningDot : tokens.successDot),
            statusTextColor: ex.criticalCount > 0
                ? tokens.dangerText
                : (ex.warningCount > 0
                    ? tokens.warningText
                    : tokens.successText),
            icon: Icons.warning_amber_rounded,
          ),
        ),
        SizedBox(
          width: cardWidth,
          child: IcareMetricCard(
            label: 'Reversal Requests (Period)',
            value: '${rv.total}',
            delta:
                '${rv.pending} pending · ${rv.approved} approved · ${rv.rejected} rejected',
            topBorderColor:
                rv.pending > 0 ? tokens.warningDot : tokens.infoDot,
            icon: Icons.history_edu_outlined,
          ),
        ),
        SizedBox(
          width: cardWidth,
          child: IcareMetricCard(
            label: 'Unclosed Prior EOD Days',
            value: '${eod.totalUnclosedPriorEodDays}',
            delta: eod.branchesWithUnclosedEod == 0
                ? 'All branches up to date'
                : '${eod.branchesWithUnclosedEod} branch(es) lagging',
            topBorderColor: eod.totalUnclosedPriorEodDays > 0
                ? tokens.warningDot
                : tokens.successDot,
            statusTextColor: eod.totalUnclosedPriorEodDays > 0
                ? tokens.warningText
                : tokens.successText,
            icon: Icons.event_busy_outlined,
          ),
        ),
        SizedBox(
          width: cardWidth,
          child: IcareMetricCard(
            label: 'Ledger Variance Exposure',
            value: CurrencyFormatter.formatNaira(sw.ledgerVarianceExposure),
            delta: cleanVar
                ? 'Trial balance clean'
                : 'Requires branch drilldown',
            topBorderColor: cleanVar ? tokens.successDot : tokens.dangerDot,
            statusTextColor: cleanVar ? tokens.successText : tokens.dangerText,
            icon: Icons.account_balance_outlined,
          ),
        ),
      ],
    );
  }

  Widget _buildBranchMatrixSection(
    IcareSurfaceTokens tokens,
    List<AuditCommandBranchMatrixRow> rows,
    int totalCount,
    bool isMobile,
  ) {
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
                    'Branch Control & Integrity Matrix',
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w800,
                      color: tokens.textPrimary,
                    ),
                  ),
                  Text(
                    'Anomalies sorted to the top (${rows.length} of $totalCount branches shown).',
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
                    width: isMobile ? double.infinity : 210,
                    child: TextField(
                      controller: _searchCtrl,
                      onChanged: (_) => setState(() {}),
                      decoration: const InputDecoration(
                        isDense: true,
                        hintText: 'Search branch or area...',
                        prefixIcon: Icon(Icons.search, size: 17),
                        border: OutlineInputBorder(),
                        contentPadding:
                            EdgeInsets.symmetric(horizontal: 10, vertical: 9),
                      ),
                    ),
                  ),
                  FilterChip(
                    selected: _anomaliesOnly,
                    label: Text(_anomaliesOnly ? 'Anomalies Only' : 'All'),
                    onSelected: (v) => setState(() => _anomaliesOnly = v),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 14),
          if (rows.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 20),
              child: Center(
                child: Text(
                  _anomaliesOnly
                      ? 'No branches currently flagged with control anomalies.'
                      : 'No operational branches match this filter.',
                  style: TextStyle(fontSize: 13, color: tokens.textMuted),
                ),
              ),
            )
          else if (isMobile)
            Column(
              children: rows.map((r) => _buildMobileBranchCard(tokens, r)).toList(),
            )
          else
            IcareDataTable(
              minWidth: 920,
              columns: const [
                DataColumn(label: Text('Branch (Area)')),
                DataColumn(label: Text('6-Way Status')),
                DataColumn(label: Text('Cash & Bank Variance'), numeric: true),
                DataColumn(label: Text('Open Exceptions'), numeric: true),
                DataColumn(label: Text('Pending Reversals'), numeric: true),
                DataColumn(label: Text('EOD Status')),
                DataColumn(label: Text('Action')),
              ],
              rows: rows.map((r) {
                return DataRow(
                  cells: [
                    DataCell(
                      Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            r.branchName,
                            style: TextStyle(
                              fontWeight: FontWeight.w700,
                              color: tokens.textPrimary,
                            ),
                          ),
                          Text(
                            r.areaName,
                            style: TextStyle(
                              fontSize: 11,
                              color: tokens.textMuted,
                            ),
                          ),
                        ],
                      ),
                    ),
                    DataCell(
                      IcareStatusBadge(
                        label: r.isBalanced
                            ? 'Balanced (${r.checksPassed}/${r.checksTotal})'
                            : 'Variance (${r.checksPassed}/${r.checksTotal})',
                        variant: r.isBalanced
                            ? IcareBadgeVariant.success
                            : IcareBadgeVariant.danger,
                      ),
                    ),
                    DataCell(
                      Text(
                        CurrencyFormatter.formatNaira(r.cashBankVariance),
                        style: TextStyle(
                          fontWeight: FontWeight.w700,
                          color: r.cashBankVariance > 0.01
                              ? tokens.dangerText
                              : tokens.textPrimary,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
                    DataCell(
                      Text(
                        '${r.openExceptions}',
                        style: TextStyle(
                          fontWeight: FontWeight.w700,
                          color: r.criticalExceptions > 0
                              ? tokens.dangerText
                              : tokens.textPrimary,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
                    DataCell(
                      Text(
                        '${r.pendingReversals}',
                        style: TextStyle(
                          fontWeight: FontWeight.w600,
                          color: r.pendingReversals > 0
                              ? tokens.warningText
                              : tokens.textSecondary,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
                    DataCell(
                      Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            r.eodLabel,
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              color: r.eodStatus == 'CLOSED'
                                  ? tokens.successText
                                  : tokens.textSecondary,
                            ),
                          ),
                          if (r.unclosedPriorDays > 0)
                            Text(
                              '${r.unclosedPriorDays} prior day(s) open',
                              style: TextStyle(
                                fontSize: 10.5,
                                color: tokens.warningText,
                              ),
                            ),
                        ],
                      ),
                    ),
                    DataCell(
                      OutlinedButton(
                        onPressed: () => _openAuditTab(
                          '6-Way Integrity Match',
                          branchName: r.branchName,
                        ),
                        child: const Text('Drill Into Audit Ledger'),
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

  Widget _buildMobileBranchCard(
    IcareSurfaceTokens tokens,
    AuditCommandBranchMatrixRow r,
  ) {
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: tokens.surfaceSubtle,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: r.isBalanced ? tokens.borderSubtle : tokens.dangerBorder,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 6,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    r.branchName,
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w800,
                      color: tokens.textPrimary,
                    ),
                  ),
                  Text(
                    r.areaName,
                    style: TextStyle(fontSize: 11.5, color: tokens.textMuted),
                  ),
                ],
              ),
              IcareStatusBadge(
                label: r.isBalanced
                    ? 'Balanced ${r.checksPassed}/${r.checksTotal}'
                    : 'Variance ${r.checksPassed}/${r.checksTotal}',
                variant: r.isBalanced
                    ? IcareBadgeVariant.success
                    : IcareBadgeVariant.danger,
              ),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 12,
            runSpacing: 4,
            children: [
              Text(
                'Variance: ${CurrencyFormatter.formatNaira(r.cashBankVariance)}',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: r.cashBankVariance > 0.01
                      ? tokens.dangerText
                      : tokens.textSecondary,
                ),
              ),
              Text(
                'Exceptions: ${r.openExceptions}',
                style: TextStyle(fontSize: 12, color: tokens.textSecondary),
              ),
              Text(
                'Pending Reversals: ${r.pendingReversals}',
                style: TextStyle(fontSize: 12, color: tokens.textSecondary),
              ),
              Text(
                'EOD: ${r.eodLabel}${r.unclosedPriorDays > 0 ? ' (${r.unclosedPriorDays} lagging)' : ''}',
                style: TextStyle(fontSize: 12, color: tokens.textSecondary),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              OutlinedButton.icon(
                onPressed: () => _openAuditTab(
                  '6-Way Integrity Match',
                  branchName: r.branchName,
                ),
                icon: const Icon(Icons.arrow_forward, size: 14),
                label: const Text('Drill Into Audit Ledger'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildExceptionAlertsCard(
    IcareSurfaceTokens tokens,
    List<AuditCommandAlertItem> alerts,
  ) {
    return IcareCard(
      padding: const EdgeInsets.all(16),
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
                'Live Exception Alerts',
                style: TextStyle(
                  fontSize: 14.5,
                  fontWeight: FontWeight.w800,
                  color: tokens.textPrimary,
                ),
              ),
              TextButton(
                onPressed: () => _openAuditTab('Exception Reports'),
                child: const Text('View All Controls'),
              ),
            ],
          ),
          const SizedBox(height: 8),
          if (alerts.isEmpty)
            Text(
              'No unresolved control exceptions across the selected scope.',
              style: TextStyle(fontSize: 12.5, color: tokens.textMuted),
            )
          else
            Column(
              children: alerts.take(10).map((a) {
                final variant = a.severity == 'Critical'
                    ? IcareBadgeVariant.danger
                    : (a.severity == 'Warning'
                        ? IcareBadgeVariant.warning
                        : IcareBadgeVariant.info);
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
                      Wrap(
                        spacing: 8,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          IcareStatusBadge(label: a.severity, variant: variant),
                          Text(
                            a.branchName,
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              color: tokens.textPrimary,
                            ),
                          ),
                          if (a.amount > 0.01)
                            Text(
                              CurrencyFormatter.formatNaira(a.amount),
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w700,
                                color: tokens.dangerText,
                                fontFeatures: const [
                                  FontFeature.tabularFigures()
                                ],
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(
                        a.title,
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                          color: tokens.textPrimary,
                        ),
                      ),
                      Text(
                        a.detail,
                        style: TextStyle(fontSize: 11.5, color: tokens.textMuted),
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

  Widget _buildReversalsCard(
    IcareSurfaceTokens tokens,
    List<AuditCommandReversalItem> reversals,
  ) {
    return IcareCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Recent Reversals & Correction Trail',
            style: TextStyle(
              fontSize: 14.5,
              fontWeight: FontWeight.w800,
              color: tokens.textPrimary,
            ),
          ),
          const SizedBox(height: 10),
          if (reversals.isEmpty)
            Text(
              'No reversal or correction requests recorded for this period.',
              style: TextStyle(fontSize: 12.5, color: tokens.textMuted),
            )
          else
            Column(
              children: reversals.take(10).map((rv) {
                final st = rv.status.toUpperCase();
                final variant = st == 'PENDING'
                    ? IcareBadgeVariant.warning
                    : (st == 'APPROVED' || st == 'EXECUTED' || st == 'COMPLETED'
                        ? IcareBadgeVariant.success
                        : IcareBadgeVariant.neutral);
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
                      Wrap(
                        spacing: 8,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          IcareStatusBadge(label: st, variant: variant),
                          Text(
                            '${rv.branchName} · ${rv.recordType}',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              color: tokens.textPrimary,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 3),
                      if (rv.reason.isNotEmpty)
                        Text(
                          rv.reason,
                          style: TextStyle(
                            fontSize: 12,
                            color: tokens.textSecondary,
                          ),
                        ),
                      Text(
                        'Requested by ${rv.requestedBy}${rv.reviewedBy != null ? ' · Reviewed by ${rv.reviewedBy}' : ''} · ${rv.createdAt}',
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
