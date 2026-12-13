import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../../core/auth/auth_controller.dart';
import '../../../../core/auth/auth_state.dart';
import '../../../../core/auth/role_utils.dart';
import '../../../../core/theme/icare_theme_tokens.dart';
import '../../../../core/utils/currency_formatter.dart';
import '../../../../core/widgets/icare_card.dart';
import '../../../../core/widgets/icare_data_table.dart';
import '../../../../core/widgets/icare_metric_card.dart';
import '../../../../core/widgets/icare_skeleton_loader.dart';
import '../../../../core/widgets/icare_status_badge.dart';
import '../../data/models/branch_stock_models.dart';
import '../providers/branch_stock_providers.dart';
import 'bs_dialogs.dart';
import 'um_shared_widgets.dart';

class BsStockTab extends ConsumerStatefulWidget {
  final VoidCallback onRefresh;
  final BsFlashCallback onFlash;

  const BsStockTab({
    super.key,
    required this.onRefresh,
    required this.onFlash,
  });

  @override
  ConsumerState<BsStockTab> createState() => _BsStockTabState();
}

class _BsStockTabState extends ConsumerState<BsStockTab> {
  final _searchCtrl = TextEditingController();

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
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
    final isConsolidatedView =
        isHoOrAm && (selectedBranch == null || selectedBranch == 'ALL_HO');

    if (isConsolidatedView) {
      return _buildConsolidatedView(context, tokens);
    }

    final asyncData = ref.watch(branchStockOverviewProvider);
    final catFilter = ref.watch(bsCategoryFilterProvider);
    final stFilter = ref.watch(bsStockStatusFilterProvider);
    final isMobile = MediaQuery.sizeOf(context).width < 760;

    return asyncData.when(
      loading: () => const IcareTableSkeleton(rowCount: 6, hasFilterBar: true),
      error: (e, _) => buildUmErrorCard(context, e, onRetry: widget.onRefresh),
      data: (data) {
        final s = data.summary;
        final canWrite = data.permissions.canBranchWrite;
        final canSeeCost = data.permissions.canSeeCost;

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Wrap(
              spacing: 12,
              runSpacing: 12,
              children: [
                SizedBox(
                  width: isMobile ? double.infinity : 210,
                  child: IcareMetricCard(
                    label: 'Units Available',
                    value: '${s.totalUnitsAvailable}',
                    delta: 'On hand: ${s.totalUnitsOnHand} | Reserved: ${s.totalUnitsReserved}',
                    isFullEmerald: true,
                    icon: Icons.inventory_2_outlined,
                  ),
                ),
                SizedBox(
                  width: isMobile ? double.infinity : 210,
                  child: IcareMetricCard(
                    label: 'Stocked Models',
                    value: '${s.stockedSkus} / ${s.totalCatalogSkus}',
                    delta: 'Low stock alerts: ${s.lowStockSkus}',
                    icon: Icons.category_outlined,
                  ),
                ),
                SizedBox(
                  width: isMobile ? double.infinity : 210,
                  child: IcareMetricCard(
                    label: 'Incoming In Transit',
                    value: '${s.incomingInTransitUnits}',
                    delta: '${data.pendingCounts.incomingDispatches} dispatch(es) awaiting receipt',
                    icon: Icons.local_shipping_outlined,
                  ),
                ),
                SizedBox(
                  width: isMobile ? double.infinity : 230,
                  child: IcareMetricCard(
                    label: 'Branch Retail Value (Cash)',
                    value: CurrencyFormatter.formatNaira(s.totalInventoryCashValue),
                    delta: canSeeCost && s.totalInventoryCostValue != null
                        ? 'Cost basis: ${CurrencyFormatter.formatNaira(s.totalInventoryCostValue!)}'
                        : 'Easy Buy 60D: ${CurrencyFormatter.formatNaira(s.totalInventoryEasyBuy60dValue)}',
                    icon: Icons.payments_outlined,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),

            if (data.hoAvailableItems.isNotEmpty || data.hoAvailableSummary.isNotEmpty) ...[
              _buildHoAvailabilityPanel(tokens, data),
              const SizedBox(height: 14),
            ],

            IcareCard(
              padding: const EdgeInsets.all(14),
              child: Wrap(
                spacing: 12,
                runSpacing: 10,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  SizedBox(
                    width: isMobile ? double.infinity : 240,
                    child: TextField(
                      controller: _searchCtrl,
                      decoration: umInputDecoration(
                        context,
                        label: 'Search SKU, item, or alias',
                        prefixIcon: const Icon(Icons.search, size: 18),
                      ),
                      onChanged: (v) => ref.read(bsSearchProvider.notifier).state = v,
                    ),
                  ),
                  SizedBox(
                    width: isMobile ? double.infinity : 190,
                    child: DropdownButtonFormField<String>(
                      key: ValueKey('bs_cat_$catFilter'),
                      initialValue: data.categories.contains(catFilter) ? catFilter : 'ALL',
                      isExpanded: true,
                      dropdownColor: tokens.surfaceElevated,
                      decoration: umInputDecoration(context, label: 'Category'),
                      items: [
                        const DropdownMenuItem(value: 'ALL', child: Text('All Categories')),
                        ...data.categories.map(
                          (c) => DropdownMenuItem(value: c, child: Text(c, overflow: TextOverflow.ellipsis)),
                        ),
                      ],
                      onChanged: (v) => ref.read(bsCategoryFilterProvider.notifier).state = v ?? 'ALL',
                    ),
                  ),
                  SizedBox(
                    width: isMobile ? double.infinity : 195,
                    child: DropdownButtonFormField<String>(
                      key: ValueKey('bs_st_$stFilter'),
                      initialValue: stFilter,
                      isExpanded: true,
                      dropdownColor: tokens.surfaceElevated,
                      decoration: umInputDecoration(context, label: 'Stock Filter'),
                      items: const [
                        DropdownMenuItem(value: 'ALL', child: Text('All Catalog Items')),
                        DropdownMenuItem(value: 'IN_STOCK', child: Text('In Stock Only')),
                        DropdownMenuItem(value: 'LOW_STOCK', child: Text('Low Stock Alerts')),
                        DropdownMenuItem(value: 'OUT_OF_STOCK', child: Text('Out of Stock')),
                        DropdownMenuItem(value: 'RESERVED', child: Text('Reserved / Pending Transfer')),
                      ],
                      onChanged: (v) => ref.read(bsStockStatusFilterProvider.notifier).state = v ?? 'ALL',
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 14),

            if (data.items.isEmpty)
              IcareCard(
                child: Text(
                  'No stock items match your current branch or filter criteria.',
                  style: TextStyle(color: tokens.textMuted),
                ),
              )
            else if (isMobile)
              Column(
                children: data.items
                    .take(80)
                    .map((it) => _buildMobileCard(context, data, it, canWrite, canSeeCost))
                    .toList(),
              )
            else
              _buildDesktopTable(context, data, canWrite, canSeeCost),
          ],
        );
      },
    );
  }

  Widget _buildHoAvailabilityPanel(
    IcareSurfaceTokens tokens,
    BranchStockOverviewModel data,
  ) {
    final hoSum = data.hoAvailableSummary;
    final hoAvailUnits = (hoSum['units_available'] ?? hoSum['units_on_hand'] as num?)?.toInt() ?? 0;
    final hoSkus = (hoSum['stocked_skus'] as num?)?.toInt() ?? data.hoAvailableItems.length;

    return IcareCard(
      padding: EdgeInsets.zero,
      child: ExpansionTile(
        tilePadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
        childrenPadding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
        leading: Icon(Icons.warehouse_outlined, color: tokens.brandPrimary, size: 20),
        title: Text(
          'Head Office Central Stock Availability (Read-Only)',
          style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800, color: tokens.textPrimary),
        ),
        subtitle: Text(
          '$hoAvailUnits unit(s) available across $hoSkus stocked model(s) at Head Office for branch requisition',
          style: TextStyle(fontSize: 11.5, color: tokens.textMuted),
        ),
        children: [
          if (data.hoAvailableItems.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text(
                'No stocked items currently held at Head Office Central Warehouse.',
                style: TextStyle(fontSize: 12, color: tokens.textMuted),
              ),
            )
          else
            IcareDataTable(
              minWidth: 720,
              columns: const [
                DataColumn(label: Text('SKU')),
                DataColumn(label: Text('Item Name')),
                DataColumn(label: Text('Category')),
                DataColumn(label: Text('Cash & Carry'), numeric: true),
                DataColumn(label: Text('HO Available'), numeric: true),
              ],
              rows: data.hoAvailableItems.take(50).map((it) {
                final avail = (it['quantity_available'] ?? it['quantity_on_hand'] as num?)?.toInt() ?? 0;
                final cashP = (it['cash_and_carry_price'] as num?)?.toDouble() ?? 0.0;
                return DataRow(
                  cells: [
                    DataCell(Text(it['sku_code']?.toString() ?? '', style: TextStyle(fontSize: 11.5, color: tokens.textMuted))),
                    DataCell(Text(it['item_name']?.toString() ?? '', style: TextStyle(fontWeight: FontWeight.w700, color: tokens.textPrimary))),
                    DataCell(Text(it['category']?.toString() ?? '', style: TextStyle(fontSize: 12, color: tokens.textSecondary))),
                    DataCell(Text(CurrencyFormatter.formatNaira(cashP))),
                    DataCell(
                      IcareStatusBadge(
                        label: '$avail units',
                        variant: avail > 0 ? IcareBadgeVariant.success : IcareBadgeVariant.neutral,
                        showDot: false,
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

  Widget _buildConsolidatedView(BuildContext context, IcareSurfaceTokens tokens) {
    final asyncCons = ref.watch(consolidatedStockOverviewProvider);
    final isMobile = MediaQuery.sizeOf(context).width < 760;

    return asyncCons.when(
      loading: () => const IcareTableSkeleton(rowCount: 6, hasFilterBar: true),
      error: (e, _) => buildUmErrorCard(context, e, onRetry: widget.onRefresh),
      data: (cons) {
        final tot = cons.institutionTotals;
        final hoSum = cons.hoSummary;
        final combinedOh = (tot['combined_units_on_hand'] as num?)?.toInt() ?? 0;
        final hoAvail = (hoSum['units_available'] ?? tot['ho_units_on_hand'] as num?)?.toInt() ?? 0;
        final brAvail = (tot['branches_units_available'] as num?)?.toInt() ?? 0;
        final brReserved = (tot['branches_units_reserved'] as num?)?.toInt() ?? 0;
        final combinedCash = (tot['combined_cash_value'] as num?)?.toDouble() ?? 0.0;
        final brCount = (tot['branches_count'] as num?)?.toInt() ?? cons.branches.length;

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Wrap(
              spacing: 12,
              runSpacing: 12,
              children: [
                SizedBox(
                  width: isMobile ? double.infinity : 220,
                  child: IcareMetricCard(
                    label: 'Network Combined Stock',
                    value: '$combinedOh units',
                    delta: 'HO Central + $brCount branches',
                    isFullEmerald: true,
                    icon: Icons.warehouse_outlined,
                  ),
                ),
                SizedBox(
                  width: isMobile ? double.infinity : 220,
                  child: IcareMetricCard(
                    label: 'Head Office Warehouse',
                    value: '$hoAvail avail',
                    delta: '${hoSum['stocked_skus'] ?? 0} stocked models • In transit ${hoSum['units_in_transit_out'] ?? 0}',
                    icon: Icons.account_balance_outlined,
                  ),
                ),
                SizedBox(
                  width: isMobile ? double.infinity : 220,
                  child: IcareMetricCard(
                    label: 'All Branches Stock',
                    value: '$brAvail avail',
                    delta: 'On hand ${tot['branches_units_on_hand'] ?? 0} • Reserved $brReserved',
                    icon: Icons.storefront_outlined,
                  ),
                ),
                SizedBox(
                  width: isMobile ? double.infinity : 240,
                  child: IcareMetricCard(
                    label: 'Combined Retail Value',
                    value: CurrencyFormatter.formatNaira(combinedCash),
                    delta: cons.canSeeCost && tot['combined_cost_value'] != null
                        ? 'Cost Basis ${CurrencyFormatter.formatNaira((tot['combined_cost_value'] as num).toDouble())}'
                        : 'Cash & Carry valuation',
                    icon: Icons.payments_outlined,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            IcareCard(
              padding: const EdgeInsets.all(14),
              child: TextField(
                controller: _searchCtrl,
                decoration: umInputDecoration(
                  context,
                  label: 'Search Head Office & Branch Inventory by SKU or Name',
                  prefixIcon: const Icon(Icons.search, size: 18),
                ),
                onChanged: (v) => ref.read(bsSearchProvider.notifier).state = v,
              ),
            ),
            const SizedBox(height: 14),
            IcareCard(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Branch Stock Positions ($brCount Branches)',
                    style: TextStyle(fontSize: 14, fontWeight: FontWeight.w800, color: tokens.textPrimary),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Select any branch row or switch Operational Scope above to inspect item-by-item inventory.',
                    style: TextStyle(fontSize: 11.5, color: tokens.textMuted),
                  ),
                  const SizedBox(height: 12),
                  IcareDataTable(
                    minWidth: 920,
                    emptyMessage: 'No branch inventory positions found.',
                    columns: [
                      const DataColumn(label: Text('Branch')),
                      const DataColumn(label: Text('Stocked SKUs'), numeric: true),
                      const DataColumn(label: Text('On Hand'), numeric: true),
                      const DataColumn(label: Text('Reserved'), numeric: true),
                      const DataColumn(label: Text('Available'), numeric: true),
                      const DataColumn(label: Text('Incoming Waybills'), numeric: true),
                      const DataColumn(label: Text('Retail Value'), numeric: true),
                      const DataColumn(label: Text('Action')),
                    ],
                    rows: cons.branches.map((b) {
                      return DataRow(
                        cells: [
                          DataCell(Text(b.branchName, style: TextStyle(fontWeight: FontWeight.w700, color: tokens.textPrimary))),
                          DataCell(Text('${b.stockedSkus}')),
                          DataCell(Text('${b.unitsOnHand}')),
                          DataCell(Text('${b.unitsReserved}')),
                          DataCell(Text('${b.unitsAvailable}', style: TextStyle(fontWeight: FontWeight.w800, color: b.unitsAvailable > 0 ? tokens.successText : tokens.textMuted))),
                          DataCell(Text('${b.incomingDispatches}')),
                          DataCell(Text(CurrencyFormatter.formatNaira(b.inventoryCashValue))),
                          DataCell(
                            TextButton(
                              onPressed: () {
                                ref.read(bsSelectedBranchProvider.notifier).state = b.branchId;
                                widget.onRefresh();
                              },
                              child: const Text('Inspect Branch'),
                            ),
                          ),
                        ],
                      );
                    }).toList(),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 14),
            IcareCard(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Head Office Central Warehouse Stock (${cons.hoItems.length} SKUs)',
                    style: TextStyle(fontSize: 14, fontWeight: FontWeight.w800, color: tokens.textPrimary),
                  ),
                  const SizedBox(height: 10),
                  IcareDataTable(
                    minWidth: 780,
                    emptyMessage: 'No items match your search in Head Office Warehouse.',
                    columns: [
                      const DataColumn(label: Text('SKU & Item')),
                      const DataColumn(label: Text('Category')),
                      const DataColumn(label: Text('Cash Price'), numeric: true),
                      if (cons.canSeeCost) const DataColumn(label: Text('Unit Cost'), numeric: true),
                      const DataColumn(label: Text('In Transit Out'), numeric: true),
                      const DataColumn(label: Text('Available'), numeric: true),
                    ],
                    rows: cons.hoItems.take(80).map((it) {
                      final avail = (it['quantity_available'] ?? it['quantity_on_hand'] as num?)?.toInt() ?? 0;
                      final trOut = (it['quantity_in_transit_out'] as num?)?.toInt() ?? 0;
                      final cashP = (it['cash_and_carry_price'] as num?)?.toDouble() ?? 0.0;
                      final costP = (it['unit_cost_price'] as num?)?.toDouble();
                      return DataRow(
                        cells: [
                          DataCell(
                            Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Text(it['item_name']?.toString() ?? '', style: TextStyle(fontWeight: FontWeight.w700, color: tokens.textPrimary)),
                                Text(it['sku_code']?.toString() ?? '', style: TextStyle(fontSize: 11, color: tokens.textMuted)),
                              ],
                            ),
                          ),
                          DataCell(Text(it['category']?.toString() ?? '')),
                          DataCell(Text(CurrencyFormatter.formatNaira(cashP))),
                          if (cons.canSeeCost)
                            DataCell(Text(costP != null && costP > 0 ? CurrencyFormatter.formatNaira(costP) : '—')),
                          DataCell(Text('$trOut')),
                          DataCell(Text('$avail', style: TextStyle(fontWeight: FontWeight.w800, color: avail > 0 ? tokens.successText : tokens.textMuted))),
                        ],
                      );
                    }).toList(),
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildDesktopTable(
    BuildContext context,
    BranchStockOverviewModel data,
    bool canWrite,
    bool canSeeCost,
  ) {
    final tokens = IcareSurfaceTokens.of(context);
    final rows = data.items.take(150).toList();

    return IcareDataTable(
      minWidth: 1020,
      columns: [
        const DataColumn(label: Text('Item & SKU')),
        const DataColumn(label: Text('Cash & Carry'), numeric: true),
        const DataColumn(label: Text('Easy Buy 60D / 120D'), numeric: true),
        if (canSeeCost) const DataColumn(label: Text('Unit Cost'), numeric: true),
        const DataColumn(label: Text('On Hand'), numeric: true),
        const DataColumn(label: Text('Reserved'), numeric: true),
        const DataColumn(label: Text('Available'), numeric: true),
        const DataColumn(label: Text('Reorder Alert'), numeric: true),
        const DataColumn(label: Text('Status')),
        if (canWrite) const DataColumn(label: Text('Action')),
      ],
      rows: rows.map((it) {
        final badge = it.quantityAvailable <= 0
            ? const IcareStatusBadge(label: 'Out of Stock', variant: IcareBadgeVariant.neutral)
            : (it.isLowStock
                ? const IcareStatusBadge(label: 'Low Stock', variant: IcareBadgeVariant.warning)
                : const IcareStatusBadge(label: 'In Stock', variant: IcareBadgeVariant.success));
        return DataRow(
          cells: [
            DataCell(
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(it.itemName, style: TextStyle(fontWeight: FontWeight.w700, color: tokens.textPrimary)),
                  Text(
                    '${it.skuCode} • ${it.category}',
                    style: TextStyle(fontSize: 11.5, color: tokens.textMuted),
                  ),
                ],
              ),
            ),
            DataCell(Text(CurrencyFormatter.formatNaira(it.cashAndCarryPrice))),
            DataCell(
              Text(
                '${CurrencyFormatter.formatNaira(it.easyBuy60dPrice)} / ${CurrencyFormatter.formatNaira(it.easyBuy120dPrice)}',
                style: TextStyle(fontSize: 12, color: tokens.textSecondary),
              ),
            ),
            if (canSeeCost)
              DataCell(
                Text(
                  it.unitCostPrice != null && it.unitCostPrice! > 0
                      ? CurrencyFormatter.formatNaira(it.unitCostPrice!)
                      : 'Not set',
                  style: TextStyle(color: tokens.textMuted),
                ),
              ),
            DataCell(Text('${it.quantityOnHand}', style: const TextStyle(fontWeight: FontWeight.w600))),
            DataCell(
              Text(
                it.quantityPendingTransfer > 0
                    ? '${it.quantityReserved} (+${it.quantityPendingTransfer} trf)'
                    : '${it.quantityReserved}',
                style: TextStyle(color: tokens.textMuted),
              ),
            ),
            DataCell(
              Text(
                '${it.quantityAvailable}',
                style: TextStyle(
                  fontWeight: FontWeight.w800,
                  color: it.quantityAvailable > 0 ? tokens.successText : tokens.textMuted,
                ),
              ),
            ),
            DataCell(Text(it.reorderLevel > 0 ? '${it.reorderLevel}' : 'Off')),
            DataCell(badge),
            if (canWrite)
              DataCell(
                TextButton.icon(
                  onPressed: () async {
                    final ok = await showEditReorderLevelDialog(
                      context: context,
                      ref: ref,
                      branchId: data.branchId,
                      item: it,
                      onFlash: widget.onFlash,
                    );
                    if (ok == true) widget.onRefresh();
                  },
                  icon: const Icon(Icons.tune, size: 15),
                  label: const Text('Reorder'),
                ),
              ),
          ],
        );
      }).toList(),
    );
  }

  Widget _buildMobileCard(
    BuildContext context,
    BranchStockOverviewModel data,
    BranchStockItemModel it,
    bool canWrite,
    bool canSeeCost,
  ) {
    final tokens = IcareSurfaceTokens.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: IcareCard(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    it.itemName,
                    style: TextStyle(fontWeight: FontWeight.w700, color: tokens.textPrimary),
                  ),
                ),
                Text(
                  '${it.quantityAvailable} avail',
                  style: TextStyle(
                    fontWeight: FontWeight.w800,
                    color: it.quantityAvailable > 0 ? tokens.successText : tokens.textMuted,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              '${it.skuCode} • Cash ${CurrencyFormatter.formatNaira(it.cashAndCarryPrice)} • Reorder ${it.reorderLevel > 0 ? it.reorderLevel : 'Off'}',
              style: TextStyle(fontSize: 12, color: tokens.textMuted),
            ),
            if (canSeeCost && it.unitCostPrice != null) ...[
              const SizedBox(height: 2),
              Text(
                'Unit Cost: ${it.unitCostPrice! > 0 ? CurrencyFormatter.formatNaira(it.unitCostPrice!) : 'Not set'}',
                style: TextStyle(fontSize: 12, color: tokens.textMuted),
              ),
            ],
            if (canWrite) ...[
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerRight,
                child: OutlinedButton(
                  onPressed: () async {
                    final ok = await showEditReorderLevelDialog(
                      context: context,
                      ref: ref,
                      branchId: data.branchId,
                      item: it,
                      onFlash: widget.onFlash,
                    );
                    if (ok == true) widget.onRefresh();
                  },
                  child: const Text('Update Reorder Level'),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
