import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../../core/errors/app_error_formatter.dart';
import '../../../../core/theme/icare_motion.dart';
import '../../../../core/theme/icare_spacing.dart';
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
    final isMobile = IcareSpacing.isMobile(context);
    final ov = ref.watch(branchStockOverviewProvider).valueOrNull;
    final asyncData = ref.watch(branchStockRequisitionsProvider);
    final stFilter = ref.watch(bsRequisitionStatusFilterProvider);
    final canWrite = ov?.permissions.canBranchWrite ?? false;

    final statusField = DropdownButtonFormField<String>(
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
    );

    final createBtn = (canWrite && ov != null && ov.branchId != null)
        ? ElevatedButton.icon(
            onPressed: () async {
              IcareFluidMotion.lightImpactHaptic(
                !IcareFluidMotion.isReduced(context),
              );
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
            label: Text(
              isMobile ? '+ New Requisition' : '+ New Restock Requisition',
            ),
            style: ElevatedButton.styleFrom(
              backgroundColor: tokens.brandPrimary,
              foregroundColor: Colors.white,
              minimumSize: isMobile ? const Size.fromHeight(46) : null,
            ),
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
                    statusField,
                    if (createBtn != null) ...[
                      const SizedBox(height: 10),
                      createBtn,
                    ],
                  ],
                )
              : Wrap(
                  spacing: 12,
                  runSpacing: 10,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    SizedBox(width: 210, child: statusField),
                    if (createBtn != null) createBtn,
                  ],
                ),
        ),
        const SizedBox(height: 14),
        asyncData.when(
          loading: () => const IcareTableSkeleton(rowCount: 4, hasFilterBar: false),
          error: (e, _) => buildUmErrorCard(context, e, onRetry: onRefresh),
          data: (reqs) {
            if (reqs.isEmpty) {
              return buildUmEmptyState(
                context,
                icon: Icons.add_shopping_cart_outlined,
                mobileTitle: 'No requisitions found',
                desktopMessage: 'No branch restock requisitions found.',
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
                  padding: EdgeInsets.only(bottom: isMobile ? 10 : 12),
                  child: IcareCard(
                    padding: EdgeInsets.all(isMobile ? 13 : 14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(
                              child: Text(
                                '${r.requisitionCode} · ${r.branchName} (${r.priority})',
                                style: TextStyle(fontWeight: FontWeight.w800, color: tokens.textPrimary),
                              ),
                            ),
                            const SizedBox(width: 8),
                            badge,
                          ],
                        ),
                        const SizedBox(height: 4),
                        Text(
                          isMobile
                              ? '${r.requestedByName} · ${r.reason}'
                              : 'Requested by ${r.requestedByName} • Reason: ${r.reason}',
                          style: TextStyle(fontSize: 12, color: tokens.textMuted),
                        ),
                        const SizedBox(height: 8),
                        Container(
                          width: double.infinity,
                          padding: isMobile
                              ? const EdgeInsets.symmetric(horizontal: 10, vertical: 8)
                              : EdgeInsets.zero,
                          decoration: isMobile
                              ? BoxDecoration(
                                  color: tokens.surfaceHover,
                                  borderRadius: BorderRadius.circular(IcareSpacing.radiusInputMobile),
                                )
                              : null,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              for (final ln in r.lines)
                                Padding(
                                  padding: const EdgeInsets.only(bottom: 3),
                                  child: Text(
                                    '• ${ln.itemName} (${ln.skuCode}): Req ${ln.quantityRequested} | Appr ${ln.quantityApproved} | Disp ${ln.quantityDispatched}',
                                    style: TextStyle(fontSize: 12.2, color: tokens.textSecondary),
                                  ),
                                ),
                            ],
                          ),
                        ),
                        if ((r.reviewNotes ?? '').isNotEmpty) ...[
                          const SizedBox(height: 6),
                          Text('HO Review: ${r.reviewNotes}', style: TextStyle(fontSize: 12, color: tokens.textMuted)),
                        ],
                        if (canWrite && r.status == 'PENDING') ...[
                          const SizedBox(height: 10),
                          isMobile
                              ? SizedBox(
                                  width: double.infinity,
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
                                    style: OutlinedButton.styleFrom(
                                      minimumSize: const Size.fromHeight(44),
                                    ),
                                    child: const Text('Cancel Requisition'),
                                  ),
                                )
                              : Align(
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
