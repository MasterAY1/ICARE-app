import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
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
