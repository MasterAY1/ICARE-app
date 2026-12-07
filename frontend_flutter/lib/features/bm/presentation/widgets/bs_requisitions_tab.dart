import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../../core/errors/app_error_formatter.dart';
import '../../../../core/theme/icare_theme_tokens.dart';
import '../../../../core/widgets/icare_card.dart';
import '../../../../core/widgets/icare_skeleton_loader.dart';
import '../../../../core/widgets/icare_status_badge.dart';
import '../../data/datasources/branch_stock_api_service.dart';
import '../providers/branch_stock_providers.dart';
import 'bs_dialogs.dart';
import 'um_shared_widgets.dart';

class BsRequisitionsTab extends ConsumerWidget {
  final VoidCallback onRefresh;
  final BsFlashCallback onFlash;

  const BsRequisitionsTab({
    super.key,
    required this.onRefresh,
    required this.onFlash,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = IcareSurfaceTokens.of(context);
    final ov = ref.watch(branchStockOverviewProvider).valueOrNull;
    final asyncData = ref.watch(branchStockRequisitionsProvider);
    final stFilter = ref.watch(bsRequisitionStatusFilterProvider);
    final canWrite = ov?.permissions.canBranchWrite ?? false;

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
                width: 210,
                child: DropdownButtonFormField<String>(
                  key: ValueKey('req_st_$stFilter'),
                  initialValue: stFilter,
                  isExpanded: true,
                  dropdownColor: tokens.surfaceElevated,
                  decoration: umInputDecoration(context, label: 'Requisition Status'),
                  items: const [
                    DropdownMenuItem(value: 'ALL', child: Text('All Requisitions')),
                    DropdownMenuItem(value: 'PENDING', child: Text('Pending HO Review')),
                    DropdownMenuItem(value: 'APPROVED', child: Text('Approved')),
                    DropdownMenuItem(value: 'PARTIALLY_DISPATCHED', child: Text('Partially Dispatched')),
                    DropdownMenuItem(value: 'FULFILLED', child: Text('Fulfilled')),
                    DropdownMenuItem(value: 'REJECTED', child: Text('Rejected')),
                  ],
                  onChanged: (v) => ref.read(bsRequisitionStatusFilterProvider.notifier).state = v ?? 'ALL',
                ),
              ),
              if (canWrite && ov != null && ov.branchId != null)
                ElevatedButton.icon(
                  onPressed: () async {
                    final ok = await showCreateRequisitionDialog(
                      context: context,
                      ref: ref,
                      branchId: ov.branchId!,
                      catalogItems: ov.items,
                      onFlash: onFlash,
                    );
                    if (ok == true) onRefresh();
                  },
                  icon: const Icon(Icons.add_shopping_cart_outlined, size: 17),
                  label: const Text('+ New Restock Requisition'),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: tokens.brandPrimary,
                    foregroundColor: Colors.white,
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        asyncData.when(
          loading: () => const IcareTableSkeleton(rowCount: 4, hasFilterBar: false),
          error: (e, _) => buildUmErrorCard(context, e, onRetry: onRefresh),
          data: (reqs) {
            if (reqs.isEmpty) {
              return IcareCard(
                child: Text(
                  'No branch restock requisitions found.',
                  style: TextStyle(color: tokens.textMuted),
                ),
              );
            }
            return Column(
              children: reqs.map((r) {
                final badge = r.status == 'FULFILLED' || r.status == 'APPROVED'
                    ? IcareStatusBadge(label: r.status.replaceAll('_', ' '), variant: IcareBadgeVariant.success)
                    : (r.status == 'REJECTED'
                        ? const IcareStatusBadge(label: 'Rejected', variant: IcareBadgeVariant.danger)
                        : IcareStatusBadge(label: r.status.replaceAll('_', ' '), variant: IcareBadgeVariant.warning));
                return Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: IcareCard(
                    padding: const EdgeInsets.all(14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                '${r.requisitionCode} • ${r.branchName} (${r.priority})',
                                style: TextStyle(fontWeight: FontWeight.w800, color: tokens.textPrimary),
                              ),
                            ),
                            badge,
                          ],
                        ),
                        const SizedBox(height: 4),
                        Text(
                          'Requested by ${r.requestedByName} • Reason: ${r.reason}',
                          style: TextStyle(fontSize: 12, color: tokens.textMuted),
                        ),
                        const SizedBox(height: 8),
                        for (final ln in r.lines)
                          Text(
                            '• ${ln.itemName} (${ln.skuCode}): Req ${ln.quantityRequested} | Approved ${ln.quantityApproved} | Dispatched ${ln.quantityDispatched}',
                            style: TextStyle(fontSize: 12.5, color: tokens.textSecondary),
                          ),
                        if ((r.reviewNotes ?? '').isNotEmpty) ...[
                          const SizedBox(height: 6),
                          Text('HO Review: ${r.reviewNotes}', style: TextStyle(fontSize: 12, color: tokens.textMuted)),
                        ],
                        if (canWrite && r.status == 'PENDING') ...[
                          const SizedBox(height: 8),
                          Align(
                            alignment: Alignment.centerRight,
                            child: OutlinedButton(
                              onPressed: () async {
                                try {
                                  await ref.read(branchStockApiServiceProvider).cancelRequisition(r.requisitionId);
                                  onFlash('Cancelled requisition ${r.requisitionCode}.');
                                  onRefresh();
                                } catch (e) {
                                  onFlash(AppErrorDetails.from(e).message, isError: true);
                                }
                              },
                              child: const Text('Cancel Requisition'),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                );
              }).toList(),
            );
          },
        ),
      ],
    );
  }
}
