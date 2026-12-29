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
import '../../data/models/branch_stock_models.dart';
import '../providers/branch_stock_providers.dart';
import 'bs_dialogs.dart';
import 'um_shared_widgets.dart';

class BsDispatchesTab extends ConsumerWidget {
  final VoidCallback onRefresh;
  final BsFlashCallback onFlash;

  const BsDispatchesTab({
    super.key,
    required this.onRefresh,
    required this.onFlash,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = IcareSurfaceTokens.of(context);
    final isMobile = IcareSpacing.isMobile(context);
    final ov = ref.watch(branchStockOverviewProvider).valueOrNull;
    final asyncData = ref.watch(branchStockDispatchesProvider);
    final dirFilter = ref.watch(bsDispatchDirectionFilterProvider);
    final stFilter = ref.watch(bsDispatchStatusFilterProvider);
    final canWrite = ov?.permissions.canBranchWrite ?? false;

    final directionField = DropdownButtonFormField<String>(
      key: ValueKey('disp_dir_$dirFilter'),
      initialValue: dirFilter,
      isExpanded: true,
      dropdownColor: tokens.surfaceElevated,
      decoration: umInputDecoration(context, label: 'Direction'),
      items: const [
        DropdownMenuItem(value: 'ALL', child: Text('All Dispatches')),
        DropdownMenuItem(value: 'INCOMING', child: Text('Incoming to Branch')),
        DropdownMenuItem(value: 'OUTGOING', child: Text('Outgoing Inter-Branch')),
      ],
      onChanged: (v) =>
          ref.read(bsDispatchDirectionFilterProvider.notifier).state = v ?? 'ALL',
    );

    final statusField = DropdownButtonFormField<String>(
      key: ValueKey('disp_st_$stFilter'),
      initialValue: stFilter,
      isExpanded: true,
      dropdownColor: tokens.surfaceElevated,
      decoration: umInputDecoration(context, label: 'Status'),
      items: const [
        DropdownMenuItem(value: 'ALL', child: Text('All Statuses')),
        DropdownMenuItem(
          value: 'IN_TRANSIT',
          child: Text('In Transit (Awaiting Receipt)'),
        ),
        DropdownMenuItem(
          value: 'PENDING_HO_APPROVAL',
          child: Text('Pending HO Approval'),
        ),
        DropdownMenuItem(value: 'RECEIVED', child: Text('Received')),
        DropdownMenuItem(
          value: 'RECEIVED_WITH_VARIANCE',
          child: Text('Received with Variance'),
        ),
        DropdownMenuItem(value: 'RETURNED', child: Text('Returned')),
        DropdownMenuItem(
          value: 'REJECTED_BY_HO',
          child: Text('Rejected by HO'),
        ),
      ],
      onChanged: (v) =>
          ref.read(bsDispatchStatusFilterProvider.notifier).state = v ?? 'ALL',
    );

    final transferBtn = (canWrite && ov != null && ov.branchId != null)
        ? ElevatedButton.icon(
            onPressed: () async {
              IcareFluidMotion.lightImpactHaptic(
                !IcareFluidMotion.isReduced(context),
              );
              final ok = await showRequestInterBranchTransferDialog(
                context: context,
                ref: ref,
                sourceBranchId: ov.branchId!,
                destinationBranches: ov.allDestinationBranches,
                branchItems: ov.items,
                onFlash: onFlash,
              );
              if (ok == true) onRefresh();
            },
            icon: const Icon(Icons.swap_horiz, size: 17),
            label: Text(
              isMobile ? 'Request Transfer' : 'Request Inter-Branch Transfer',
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
                    Row(
                      children: [
                        Expanded(child: directionField),
                        const SizedBox(width: 8),
                        Expanded(child: statusField),
                      ],
                    ),
                    if (transferBtn != null) ...[
                      const SizedBox(height: 10),
                      transferBtn,
                    ],
                  ],
                )
              : Wrap(
                  spacing: 12,
                  runSpacing: 10,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    SizedBox(width: 190, child: directionField),
                    SizedBox(width: 210, child: statusField),
                    if (transferBtn != null) transferBtn,
                  ],
                ),
        ),
        const SizedBox(height: 14),
        asyncData.when(
          loading: () => const IcareTableSkeleton(rowCount: 4, hasFilterBar: false),
          error: (e, _) => buildUmErrorCard(context, e, onRetry: onRefresh),
          data: (dispatches) {
            if (dispatches.isEmpty) {
              return buildUmEmptyState(
                context,
                icon: Icons.local_shipping_outlined,
                mobileTitle: 'No dispatches found',
                desktopMessage:
                    'No incoming dispatches or inter-branch transfers match your selected filter.',
              );
            }
            return Column(
              children: dispatches
                  .map((d) => _DispatchCard(dispatch: d, onRefresh: onRefresh, onFlash: onFlash))
                  .toList(),
            );
          },
        ),
      ],
    );
  }
}

class _DispatchCard extends ConsumerWidget {
  final StockDispatchModel dispatch;
  final VoidCallback onRefresh;
  final BsFlashCallback onFlash;

  const _DispatchCard({
    required this.dispatch,
    required this.onRefresh,
    required this.onFlash,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = IcareSurfaceTokens.of(context);
    final isMobile = IcareSpacing.isMobile(context);
    final st = dispatch.status;
    final badge = st == 'RECEIVED'
        ? const IcareStatusBadge(label: 'Received', variant: IcareBadgeVariant.success)
        : (st == 'IN_TRANSIT'
            ? const IcareStatusBadge(label: 'In Transit', variant: IcareBadgeVariant.info)
            : (st == 'PENDING_HO_APPROVAL'
                ? const IcareStatusBadge(label: 'Pending HO Approval', variant: IcareBadgeVariant.warning)
                : (st == 'RECEIVED_WITH_VARIANCE' || st == 'REJECTED_BY_HO' || st == 'RETURNED'
                    ? IcareStatusBadge(label: st.replaceAll('_', ' '), variant: IcareBadgeVariant.danger)
                    : IcareStatusBadge(label: st.replaceAll('_', ' '), variant: IcareBadgeVariant.neutral))));

    return Padding(
      padding: EdgeInsets.only(bottom: isMobile ? 10 : 12),
      child: IcareCard(
        padding: EdgeInsets.all(isMobile ? 13 : 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (isMobile) ...[
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          dispatch.waybillCode,
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w800,
                            color: tokens.textPrimary,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '${dispatch.sourceName} -> ${dispatch.destinationName}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            color: tokens.textSecondary,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  badge,
                ],
              ),
              const SizedBox(height: 4),
              Text(
                '${dispatch.totalUnits} unit(s) · ${dispatch.requestedByName ?? 'Head Office'}${dispatch.courierInfo != null ? ' · ${dispatch.courierInfo}' : ''}',
                style: TextStyle(fontSize: 11.5, color: tokens.textMuted),
              ),
            ] else
              Wrap(
                spacing: 10,
                runSpacing: 8,
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '${dispatch.waybillCode}  •  ${dispatch.sourceName} -> ${dispatch.destinationName}',
                        style: TextStyle(fontWeight: FontWeight.w800, color: tokens.textPrimary),
                      ),
                      Text(
                        'Total Dispatched: ${dispatch.totalUnits} unit(s) • Requested by: ${dispatch.requestedByName ?? 'Head Office'}${dispatch.courierInfo != null ? ' • Courier: ${dispatch.courierInfo}' : ''}',
                        style: TextStyle(fontSize: 12, color: tokens.textMuted),
                      ),
                    ],
                  ),
                  badge,
                ],
              ),
            const SizedBox(height: 10),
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
                  for (final ln in dispatch.lines)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Text(
                        '• ${ln.itemName} (${ln.skuCode}): ${isMobile ? 'Qty' : 'Dispatched'} ${ln.quantityDispatched}'
                        '${dispatch.status == 'RECEIVED' || dispatch.status == 'RECEIVED_WITH_VARIANCE' ? ' | Rec ${ln.quantityReceived}${ln.quantityShortage > 0 ? ' | Short ${ln.quantityShortage}' : ''}${ln.quantityDamaged > 0 ? ' | Dmg ${ln.quantityDamaged}' : ''}' : ''}'
                        '${(ln.serialOrWarrantyNote ?? '').isNotEmpty ? ' | ${ln.serialOrWarrantyNote}' : ''}',
                        style: TextStyle(fontSize: 12.2, color: tokens.textSecondary),
                      ),
                    ),
                ],
              ),
            ),
            if ((dispatch.notes ?? '').isNotEmpty || (dispatch.receiptNotes ?? '').isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(
                dispatch.receiptNotes ?? dispatch.notes ?? '',
                style: TextStyle(fontSize: 12, color: tokens.textMuted),
              ),
            ],
            if (dispatch.canConfirm || dispatch.canCancel) ...[
              const SizedBox(height: 10),
              if (isMobile)
                Row(
                  children: [
                    if (dispatch.canCancel)
                      Expanded(
                        child: OutlinedButton(
                          onPressed: () async {
                            try {
                              await ref.read(branchStockApiServiceProvider).cancelDispatch(dispatch.dispatchId);
                              onFlash('Cancelled transfer request ${dispatch.waybillCode}.');
                              onRefresh();
                            } catch (e) {
                              onFlash(AppErrorDetails.from(e).message, isError: true);
                            }
                          },
                          style: OutlinedButton.styleFrom(
                            minimumSize: const Size.fromHeight(44),
                          ),
                          child: const Text('Cancel'),
                        ),
                      ),
                    if (dispatch.canCancel && dispatch.canConfirm)
                      const SizedBox(width: 8),
                    if (dispatch.canConfirm)
                      Expanded(
                        flex: 2,
                        child: ElevatedButton.icon(
                          onPressed: () async {
                            IcareFluidMotion.lightImpactHaptic(
                              !IcareFluidMotion.isReduced(context),
                            );
                            final ok = await showConfirmDispatchDialog(
                              context: context,
                              ref: ref,
                              dispatch: dispatch,
                              onFlash: onFlash,
                            );
                            if (ok == true) onRefresh();
                          },
                          icon: const Icon(Icons.fact_check_outlined, size: 16),
                          label: const Text('Confirm Receipt'),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: tokens.brandPrimary,
                            foregroundColor: Colors.white,
                            minimumSize: const Size.fromHeight(44),
                          ),
                        ),
                      ),
                  ],
                )
              else
                Wrap(
                  spacing: 8,
                  children: [
                    if (dispatch.canConfirm)
                      ElevatedButton.icon(
                        onPressed: () async {
                          final ok = await showConfirmDispatchDialog(
                            context: context,
                            ref: ref,
                            dispatch: dispatch,
                            onFlash: onFlash,
                          );
                          if (ok == true) onRefresh();
                        },
                        icon: const Icon(Icons.fact_check_outlined, size: 16),
                        label: const Text('Inspect & Confirm Receipt'),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: tokens.brandPrimary,
                          foregroundColor: Colors.white,
                        ),
                      ),
                    if (dispatch.canCancel)
                      OutlinedButton(
                        onPressed: () async {
                          try {
                            await ref.read(branchStockApiServiceProvider).cancelDispatch(dispatch.dispatchId);
                            onFlash('Cancelled transfer request ${dispatch.waybillCode}.');
                            onRefresh();
                          } catch (e) {
                            onFlash(AppErrorDetails.from(e).message, isError: true);
                          }
                        },
                        child: const Text('Cancel Request'),
                      ),
                  ],
                ),
            ],
          ],
        ),
      ),
    );
  }
}
