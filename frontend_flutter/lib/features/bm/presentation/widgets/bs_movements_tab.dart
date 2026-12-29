import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../../core/theme/icare_motion.dart';
import '../../../../core/theme/icare_spacing.dart';
import '../../../../core/theme/icare_theme_tokens.dart';
import '../../../../core/utils/currency_formatter.dart';
import '../../../../core/widgets/icare_card.dart';
import '../../../../core/widgets/icare_data_table.dart';
import '../../../../core/widgets/icare_fintech_mobile_widgets.dart';
import '../../../../core/widgets/icare_grouped_list_card.dart';
import '../../../../core/widgets/icare_skeleton_loader.dart';
import '../../../../core/widgets/icare_status_badge.dart';
import '../providers/branch_stock_providers.dart';
import 'um_shared_widgets.dart';

class BsMovementsTab extends ConsumerStatefulWidget {
  final VoidCallback onRefresh;

  const BsMovementsTab({super.key, required this.onRefresh});

  @override
  ConsumerState<BsMovementsTab> createState() => _BsMovementsTabState();
}

class _BsMovementsTabState extends ConsumerState<BsMovementsTab> {
  final _searchCtrl = TextEditingController();
  bool _showMobileFilters = false;

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = IcareSurfaceTokens.of(context);
    final isMobile = IcareSpacing.isMobile(context);
    final asyncData = ref.watch(branchStockMovementsProvider);
    final mtFilter = ref.watch(bsMovementTypeFilterProvider);
    final stFilter = ref.watch(bsMovementSaleTypeFilterProvider);
    final activeFilters = (mtFilter != 'ALL' ? 1 : 0) + (stFilter != 'ALL' ? 1 : 0);

    final searchField = TextField(
      controller: _searchCtrl,
      decoration: umInputDecoration(
        context,
        label: isMobile ? 'Search SKU or ref' : 'Search SKU, waybill, actor, serial',
        prefixIcon: const Icon(Icons.search, size: 18),
      ),
      onChanged: (v) => ref.read(bsMovementSearchProvider.notifier).state = v,
    );

    final movementTypeField = DropdownButtonFormField<String>(
      key: ValueKey('mv_type_$mtFilter'),
      initialValue: mtFilter,
      isExpanded: true,
      dropdownColor: tokens.surfaceElevated,
      decoration: umInputDecoration(context, label: 'Movement Type'),
      items: const [
        DropdownMenuItem(value: 'ALL', child: Text('All Movements')),
        DropdownMenuItem(value: 'HO_DISPATCH_IN', child: Text('Received from Head Office')),
        DropdownMenuItem(value: 'TRANSFER_IN_CONFIRMED', child: Text('Inter-Branch Transfer In')),
        DropdownMenuItem(value: 'TRANSFER_DISPATCH_OUT', child: Text('Inter-Branch Transfer Out')),
        DropdownMenuItem(value: 'DEDUCT_ON_DISBURSE', child: Text('Disbursed / Sold')),
        DropdownMenuItem(value: 'RESERVE_ON_APPLY', child: Text('Reserved on Loan Apply')),
        DropdownMenuItem(value: 'RELEASE_ON_REJECT', child: Text('Released on Reject')),
        DropdownMenuItem(value: 'DAMAGE_WRITE_OFF', child: Text('Damage / Loss Write-Off')),
        DropdownMenuItem(value: 'COUNT_SHORTAGE', child: Text('Physical Count Shortage')),
        DropdownMenuItem(value: 'COUNT_SURPLUS', child: Text('Physical Count Surplus')),
        DropdownMenuItem(value: 'DISPATCH_VARIANCE', child: Text('Dispatch Variance')),
      ],
      onChanged: (v) => ref.read(bsMovementTypeFilterProvider.notifier).state = v ?? 'ALL',
    );

    final saleTypeField = DropdownButtonFormField<String>(
      key: ValueKey('mv_sale_$stFilter'),
      initialValue: stFilter,
      isExpanded: true,
      dropdownColor: tokens.surfaceElevated,
      decoration: umInputDecoration(context, label: 'Sale Type'),
      items: const [
        DropdownMenuItem(value: 'ALL', child: Text('All Sale Types')),
        DropdownMenuItem(value: 'ASSET_LOAN', child: Text('Asset Loan')),
        DropdownMenuItem(value: 'CASH_AND_CARRY', child: Text('Cash & Carry')),
      ],
      onChanged: (v) => ref.read(bsMovementSaleTypeFilterProvider.notifier).state = v ?? 'ALL',
    );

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
                        Expanded(child: searchField),
                        const SizedBox(width: 8),
                        FilterChip(
                          avatar: const Icon(Icons.tune_rounded, size: 16),
                          label: Text(
                            activeFilters > 0 ? 'Filters ($activeFilters)' : 'Filters',
                            style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                          ),
                          selected: _showMobileFilters || activeFilters > 0,
                          onSelected: (_) {
                            IcareFluidMotion.lightImpactHaptic(
                              !IcareFluidMotion.isReduced(context),
                            );
                            setState(() => _showMobileFilters = !_showMobileFilters);
                          },
                        ),
                      ],
                    ),
                    if (_showMobileFilters) ...[
                      const SizedBox(height: 10),
                      movementTypeField,
                      const SizedBox(height: 10),
                      saleTypeField,
                    ],
                  ],
                )
              : Wrap(
                  spacing: 12,
                  runSpacing: 10,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    SizedBox(width: 240, child: searchField),
                    SizedBox(width: 220, child: movementTypeField),
                    SizedBox(width: 190, child: saleTypeField),
                  ],
                ),
        ),
        const SizedBox(height: 14),
        asyncData.when(
          loading: () => const IcareTableSkeleton(rowCount: 6, hasFilterBar: false),
          error: (e, _) => buildUmErrorCard(context, e, onRetry: widget.onRefresh),
          data: (movs) {
            if (isMobile) {
              return IcareGroupedListCard(
                emptyState: const IcareCompactEmptyState(
                  icon: Icons.history_edu_outlined,
                  title: 'No stock movements',
                ),
                children: movs.map((m) {
                  final variant = m.quantityDelta > 0
                      ? IcareBadgeVariant.success
                      : (m.quantityDelta < 0 ? IcareBadgeVariant.warning : IcareBadgeVariant.neutral);
                  final ts = m.createdAt.length >= 16
                      ? m.createdAt.substring(0, 16).replaceFirst('T', ' ')
                      : m.createdAt;
                  final isIn = m.quantityDelta > 0;
                  return IcareGroupedListTile(
                    leadingIcon: isIn ? Icons.south_west_rounded : Icons.north_east_rounded,
                    leadingColor: isIn ? tokens.successDot : tokens.warningDot,
                    leadingBg: isIn ? tokens.successBg : tokens.warningBg,
                    title: m.itemName,
                    subtitle: '${m.skuCode} · ${m.movementType.replaceAll('_', ' ')} · Bal ${m.balanceAfter} · $ts',
                    trailingAmount: CurrencyFormatter.formatNaira(m.unitSellingPrice),
                    trailingBadge: IcareStatusBadge(
                      label: isIn ? '+${m.quantityDelta}' : '${m.quantityDelta}',
                      variant: variant,
                      showDot: false,
                    ),
                  );
                }).toList(),
              );
            }

            return IcareDataTable(
              minWidth: 1080,
              emptyMessage: 'No stock movements match the selected filters.',
              columns: const [
                DataColumn(label: Text('Timestamp & Ref')),
                DataColumn(label: Text('Item & SKU')),
                DataColumn(label: Text('Movement')),
                DataColumn(label: Text('Sale Type')),
                DataColumn(label: Text('Qty Delta'), numeric: true),
                DataColumn(label: Text('Balance'), numeric: true),
                DataColumn(label: Text('Retail Price'), numeric: true),
                DataColumn(label: Text('Actor & Notes')),
              ],
              rows: movs.map((m) {
                final variant = m.quantityDelta > 0
                    ? IcareBadgeVariant.success
                    : (m.quantityDelta < 0 ? IcareBadgeVariant.warning : IcareBadgeVariant.neutral);
                return DataRow(
                  cells: [
                    DataCell(
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Text(
                            m.createdAt.length >= 16 ? m.createdAt.substring(0, 16).replaceFirst('T', ' ') : m.createdAt,
                            style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: tokens.textPrimary),
                          ),
                          Text(
                            m.referenceCode ?? 'Internal',
                            style: TextStyle(fontSize: 11, color: tokens.textMuted),
                          ),
                        ],
                      ),
                    ),
                    DataCell(
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Text(m.itemName, style: TextStyle(fontWeight: FontWeight.w700, color: tokens.textPrimary)),
                          Text(m.skuCode, style: TextStyle(fontSize: 11, color: tokens.textMuted)),
                        ],
                      ),
                    ),
                    DataCell(IcareStatusBadge(label: m.movementType.replaceAll('_', ' '), variant: variant)),
                    DataCell(Text(m.saleType != null ? m.saleType!.replaceAll('_', ' ') : '-')),
                    DataCell(
                      Text(
                        '${m.quantityDelta > 0 ? '+${m.quantityDelta}' : m.quantityDelta}',
                        style: TextStyle(
                          fontWeight: FontWeight.w800,
                          color: m.quantityDelta > 0 ? tokens.successText : tokens.textPrimary,
                        ),
                      ),
                    ),
                    DataCell(Text('${m.balanceAfter}', style: const TextStyle(fontWeight: FontWeight.w600))),
                    DataCell(Text(CurrencyFormatter.formatNaira(m.unitSellingPrice))),
                    DataCell(
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 280),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Text(
                              m.performedBy,
                              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: tokens.textPrimary),
                            ),
                            Text(
                              '${m.remarks}${m.serialOrWarrantyNote != null ? ' (${m.serialOrWarrantyNote})' : ''}',
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: 11.5, color: tokens.textMuted),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                );
              }).toList(),
            );
          },
        ),
      ],
    );
  }
}
