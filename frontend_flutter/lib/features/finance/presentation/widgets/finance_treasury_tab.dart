import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/theme/icare_theme_tokens.dart';
import '../../../../core/utils/currency_formatter.dart';
import '../../../../core/widgets/icare_card.dart';
import '../../../../core/widgets/icare_data_table.dart';
import '../../../../core/widgets/icare_metric_card.dart';
import '../../../../core/widgets/icare_status_badge.dart';
import '../../../admin/presentation/widgets/admin_responsive.dart';
import '../../../bm/presentation/master_cashbook_screen.dart';
import '../../../shared/presentation/co_app_scaffold.dart';
import '../../data/models/finance_dashboard_models.dart';

class FinanceTreasuryTab extends StatefulWidget {
  final FinanceDashboardModel data;
  final AdminSize size;
  final DateTime selectedDate;
  final WidgetRef ref;

  const FinanceTreasuryTab({
    super.key,
    required this.data,
    required this.size,
    required this.selectedDate,
    required this.ref,
  });

  @override
  State<FinanceTreasuryTab> createState() => _FinanceTreasuryTabState();
}

class _FinanceTreasuryTabState extends State<FinanceTreasuryTab> {
  String _areaFilter = 'ALL';
  bool _varianceOnly = false;
  String _search = '';
  final TextEditingController _searchCtrl = TextEditingController();

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  void _openBranchCashbook(String branchName) {
    widget.ref.read(masterCashbookTargetBranchProvider.notifier).state =
        branchName;
    widget.ref.read(masterCashbookTargetDateProvider.notifier).state =
        widget.selectedDate;
    widget.ref.read(activeCoPageProvider.notifier).state = 'Master Cashbook';
  }

  IcareBadgeVariant _varianceVariant(String status) {
    switch (status.toUpperCase()) {
      case 'VARIANCE':
        return IcareBadgeVariant.danger;
      case 'RECONCILED':
        return IcareBadgeVariant.success;
      default:
        return IcareBadgeVariant.info;
    }
  }

  IcareBadgeVariant _eodVariant(String status) {
    switch (status.toUpperCase()) {
      case 'AREA_LOCKED':
      case 'CLOSED':
        return IcareBadgeVariant.success;
      case 'EOD_PENDING':
        return IcareBadgeVariant.warning;
      default:
        return IcareBadgeVariant.neutral;
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = IcareSurfaceTokens.of(context);
    final liq = widget.data.liquiditySummary;
    final flows = widget.data.treasuryFlows;
    final size = widget.size;

    final areas = widget.data.branchLiquidity
        .map((b) => b.areaName)
        .where((a) => a.trim().isNotEmpty)
        .toSet()
        .toList()
      ..sort();

    final filteredBranches = widget.data.branchLiquidity.where((b) {
      if (_areaFilter != 'ALL' && b.areaName != _areaFilter) return false;
      if (_varianceOnly && !b.hasVariance) return false;
      if (_search.isNotEmpty) {
        final q = _search.toLowerCase();
        return b.branchName.toLowerCase().contains(q) ||
            b.areaName.toLowerCase().contains(q);
      }
      return true;
    }).toList();

    final kpiCols = size.isCompact ? 1 : (size.isMedium ? 2 : 5);
    final costCols = size.isCompact ? 1 : (size.isMedium ? 2 : 4);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // 1. Top 5-Card KPI Strip
        AdminResponsiveGrid(
          columns: kpiCols,
          crossAxisSpacing: 10,
          mainAxisSpacing: 10,
          children: [
            IcareMetricCard(
              label: 'Total Vault Cash',
              value: CurrencyFormatter.formatNaira(liq.totalVaultCash),
              delta: '${liq.branchesCount} active branch(es)',
              icon: Icons.account_balance_wallet_outlined,
              isFullEmerald: true,
            ),
            IcareMetricCard(
              label: 'Total Bank Balances',
              value: CurrencyFormatter.formatNaira(liq.totalBankBalances),
              delta:
                  'Bank 1 ${CurrencyFormatter.formatNaira(liq.totalBank1)} • Bank 2 ${CurrencyFormatter.formatNaira(liq.totalBank2)}',
              icon: Icons.account_balance_outlined,
              topBorderColor: tokens.brandPrimary,
            ),
            IcareMetricCard(
              label: 'HO Net Fund Flow',
              value: CurrencyFormatter.formatNaira(flows.netHoFundFlow),
              delta:
                  'In ${CurrencyFormatter.formatNaira(flows.totalRemittancesReceived)} • Out ${CurrencyFormatter.formatNaira(flows.totalFundsSentToBranches)}',
              icon: Icons.swap_horiz_outlined,
              statusTextColor: flows.netHoFundFlow >= 0
                  ? tokens.successText
                  : tokens.infoText,
              topBorderColor: tokens.infoDot,
            ),
            IcareMetricCard(
              label: 'Period Salaries & Expenses',
              value: CurrencyFormatter.formatNaira(
                flows.totalSalariesAndExpenses,
              ),
              delta:
                  'Salaries ${CurrencyFormatter.formatNaira(flows.salariesPaid)} • OpEx ${CurrencyFormatter.formatNaira(flows.totalOperatingExpenses)}',
              icon: Icons.payments_outlined,
              topBorderColor: tokens.warningDot,
            ),
            IcareMetricCard(
              label: 'Branches with Variance',
              value: '${liq.branchesWithVariance} / ${liq.branchesCount}',
              delta: liq.branchesWithVariance == 0
                  ? '${liq.branchesStatementReconciled} statement matched'
                  : 'Review cashbook or bank rec',
              icon: Icons.fact_check_outlined,
              statusTextColor: liq.branchesWithVariance > 0
                  ? tokens.dangerText
                  : tokens.successText,
              topBorderColor: liq.branchesWithVariance > 0
                  ? tokens.dangerDot
                  : tokens.successDot,
            ),
          ],
        ),
        const SizedBox(height: 16),

        // 2. Head Office & Inter-Entity Treasury Flows
        IcareCard(
          padding: EdgeInsets.all(size.isCompact ? 14 : 18),
          topAccentColor: tokens.brandPrimaryDark,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    Icons.account_tree_outlined,
                    size: 18,
                    color: tokens.brandPrimary,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Head Office & Inter-Entity Treasury Flows',
                          style: TextStyle(
                            fontSize: 14.5,
                            fontWeight: FontWeight.w800,
                            color: tokens.textPrimary,
                          ),
                        ),
                        Text(
                          '${widget.data.periodMeta.label} net fund transfers, remittances, payroll & operating costs',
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
              if (size.isCompact)
                Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: flows.channels.map((c) {
                    return Container(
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
                            c.label,
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w700,
                              color: tokens.textPrimary,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Wrap(
                            spacing: 12,
                            runSpacing: 4,
                            children: [
                              _kvInline(
                                tokens,
                                'Received In',
                                CurrencyFormatter.formatNaira(c.receivedIn),
                                tokens.infoText,
                              ),
                              _kvInline(
                                tokens,
                                'Transferred Out',
                                CurrencyFormatter.formatNaira(c.transferredOut),
                                tokens.textSecondary,
                              ),
                              _kvInline(
                                tokens,
                                'Net',
                                CurrencyFormatter.formatNaira(c.netFlow),
                                c.netFlow >= 0
                                    ? tokens.successText
                                    : tokens.warningText,
                              ),
                            ],
                          ),
                        ],
                      ),
                    );
                  }).toList(),
                )
              else
                IcareDataTable(
                  minWidth: 560,
                  columns: const [
                    DataColumn(label: Text('Channel')),
                    DataColumn(label: Text('Received In'), numeric: true),
                    DataColumn(label: Text('Transferred Out'), numeric: true),
                    DataColumn(label: Text('Net Flow'), numeric: true),
                  ],
                  rows: flows.channels.map((c) {
                    return DataRow(
                      cells: [
                        DataCell(
                          Text(
                            c.label,
                            style: TextStyle(
                              fontWeight: FontWeight.w700,
                              color: tokens.textPrimary,
                            ),
                          ),
                        ),
                        DataCell(_moneyText(c.receivedIn, tokens.infoText)),
                        DataCell(
                          _moneyText(c.transferredOut, tokens.textSecondary),
                        ),
                        DataCell(
                          _moneyText(
                            c.netFlow,
                            c.netFlow >= 0
                                ? tokens.successText
                                : tokens.warningText,
                            bold: true,
                          ),
                        ),
                      ],
                    );
                  }).toList(),
                ),
              const SizedBox(height: 12),
              AdminResponsiveGrid(
                columns: costCols,
                crossAxisSpacing: 10,
                mainAxisSpacing: 10,
                children: [
                  _costTile(
                    tokens,
                    'Contingency Remittances',
                    flows.contingencyRemittances,
                    'Collected ${CurrencyFormatter.formatNaira(flows.contingencyCollected)}',
                    tokens.infoText,
                    Icons.shield_outlined,
                  ),
                  _costTile(
                    tokens,
                    'Salaries Paid',
                    flows.salariesPaid,
                    'Gross payroll & training',
                    tokens.brandPrimary,
                    Icons.groups_outlined,
                  ),
                  _costTile(
                    tokens,
                    'Cash Operating Expenses',
                    flows.cashOperatingExpenses,
                    'Vault petty & field expenses',
                    tokens.warningText,
                    Icons.payments_outlined,
                  ),
                  _costTile(
                    tokens,
                    'Bank Operating Expenses',
                    flows.bankOperatingExpenses,
                    'Includes ${CurrencyFormatter.formatNaira(flows.bankCharges)} bank charges',
                    tokens.dangerText,
                    Icons.credit_card_outlined,
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),

        // 3. Branch Liquidity & Reconciliation Table
        IcareCard(
          padding: EdgeInsets.all(size.isCompact ? 14 : 18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 10,
                runSpacing: 10,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.store_outlined,
                        size: 18,
                        color: tokens.brandPrimary,
                      ),
                      const SizedBox(width: 8),
                      Flexible(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Branch Liquidity & Reconciliation',
                              style: TextStyle(
                                fontSize: 14.5,
                                fontWeight: FontWeight.w800,
                                color: tokens.textPrimary,
                              ),
                            ),
                            Text(
                              'Select any branch to inspect its Master Cashbook',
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
                  FilterChip(
                    label: Text(
                      'Variance Only (${liq.branchesWithVariance})',
                      style: const TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    selected: _varianceOnly,
                    onSelected: (v) => setState(() => _varianceOnly = v),
                  ),
                ],
              ),
              const SizedBox(height: 12),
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
                        hintText: 'Search branch or area...',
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
              if (filteredBranches.isEmpty)
                Container(
                  padding: const EdgeInsets.all(20),
                  decoration: BoxDecoration(
                    color: tokens.surfaceSubtle,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: tokens.borderSubtle),
                  ),
                  child: Text(
                    'No branches match the current filter.',
                    style: TextStyle(fontSize: 13, color: tokens.textMuted),
                  ),
                )
              else if (size.isCompact)
                Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: filteredBranches.map((b) {
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: IcareCard(
                        padding: const EdgeInsets.all(12),
                        topAccentColor: b.hasVariance
                            ? tokens.dangerDot
                            : tokens.successDot,
                        onTap: () => _openBranchCashbook(b.branchName),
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
                                  label: b.varianceLabel,
                                  variant: _varianceVariant(b.varianceStatus),
                                ),
                              ],
                            ),
                            const SizedBox(height: 8),
                            Wrap(
                              spacing: 12,
                              runSpacing: 4,
                              children: [
                                _kvInline(
                                  tokens,
                                  'Vault',
                                  CurrencyFormatter.formatNaira(b.vaultCash),
                                  tokens.textPrimary,
                                ),
                                _kvInline(
                                  tokens,
                                  'Bank 1',
                                  CurrencyFormatter.formatNaira(b.bank1Balance),
                                  tokens.textSecondary,
                                ),
                                _kvInline(
                                  tokens,
                                  'Bank 2',
                                  CurrencyFormatter.formatNaira(b.bank2Balance),
                                  tokens.textSecondary,
                                ),
                                _kvInline(
                                  tokens,
                                  'Total',
                                  CurrencyFormatter.formatNaira(
                                    b.totalCashAndBank,
                                  ),
                                  tokens.brandPrimary,
                                ),
                              ],
                            ),
                            const SizedBox(height: 8),
                            Wrap(
                              alignment: WrapAlignment.spaceBetween,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              spacing: 8,
                              runSpacing: 6,
                              children: [
                                IcareStatusBadge(
                                  label: b.eodLabel,
                                  variant: _eodVariant(b.eodStatus),
                                  showDot: false,
                                ),
                                Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Text(
                                      'Open Cashbook',
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        fontWeight: FontWeight.w700,
                                        color: tokens.brandPrimary,
                                      ),
                                    ),
                                    const SizedBox(width: 2),
                                    Icon(
                                      Icons.chevron_right,
                                      size: 16,
                                      color: tokens.brandPrimary,
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    );
                  }).toList(),
                )
              else
                IcareDataTable(
                  minWidth: 820,
                  columns: const [
                    DataColumn(label: Text('Branch')),
                    DataColumn(label: Text('Vault Cash'), numeric: true),
                    DataColumn(label: Text('Bank 1'), numeric: true),
                    DataColumn(label: Text('Bank 2'), numeric: true),
                    DataColumn(label: Text('Total Cash & Bank'), numeric: true),
                    DataColumn(label: Text('Variance Status')),
                    DataColumn(label: Text('EOD Status')),
                  ],
                  rows: filteredBranches.map((b) {
                    void open() => _openBranchCashbook(b.branchName);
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
                          onTap: open,
                        ),
                        DataCell(
                          _moneyText(b.vaultCash, tokens.textPrimary),
                          onTap: open,
                        ),
                        DataCell(
                          _moneyText(b.bank1Balance, tokens.textSecondary),
                          onTap: open,
                        ),
                        DataCell(
                          _moneyText(b.bank2Balance, tokens.textSecondary),
                          onTap: open,
                        ),
                        DataCell(
                          _moneyText(
                            b.totalCashAndBank,
                            tokens.brandPrimary,
                            bold: true,
                          ),
                          onTap: open,
                        ),
                        DataCell(
                          Tooltip(
                            message:
                                'Cashbook diff: ${CurrencyFormatter.formatNaira(b.cashbookVariance)}'
                                '${b.bankStatementEntered && b.bankStatementVariance != null ? ' • Statement diff: ${CurrencyFormatter.formatNaira(b.bankStatementVariance!)}' : ' • No bank statement saved'}',
                            child: IcareStatusBadge(
                              label: b.varianceLabel,
                              variant: _varianceVariant(b.varianceStatus),
                            ),
                          ),
                          onTap: open,
                        ),
                        DataCell(
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              IcareStatusBadge(
                                label: b.eodLabel,
                                variant: _eodVariant(b.eodStatus),
                                showDot: false,
                              ),
                              const SizedBox(width: 4),
                              Icon(
                                Icons.chevron_right,
                                size: 16,
                                color: tokens.textMuted,
                              ),
                            ],
                          ),
                          onTap: open,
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

  Widget _costTile(
    IcareSurfaceTokens tokens,
    String label,
    double amount,
    String sub,
    Color color,
    IconData icon,
  ) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: tokens.surfaceSubtle,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: tokens.borderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 15, color: color),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  label,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: tokens.textMuted,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              CurrencyFormatter.formatNaira(amount),
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w800,
                color: color,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
              maxLines: 1,
              softWrap: false,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            sub,
            style: TextStyle(fontSize: 10.5, color: tokens.textLight),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ),
    );
  }

  Widget _moneyText(double value, Color color, {bool bold = false}) {
    return Text(
      CurrencyFormatter.formatNaira(value),
      maxLines: 1,
      softWrap: false,
      style: TextStyle(
        fontSize: 12.5,
        fontWeight: bold ? FontWeight.w800 : FontWeight.w600,
        color: color,
        fontFeatures: const [FontFeature.tabularFigures()],
      ),
    );
  }

  Widget _kvInline(
    IcareSurfaceTokens tokens,
    String label,
    String val,
    Color color,
  ) {
    return Text.rich(
      TextSpan(
        text: '$label: ',
        style: TextStyle(fontSize: 11.5, color: tokens.textMuted),
        children: [
          TextSpan(
            text: val,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w700,
              color: color,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }
}
