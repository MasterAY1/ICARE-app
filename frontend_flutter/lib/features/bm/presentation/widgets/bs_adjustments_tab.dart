import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../../core/errors/app_error_formatter.dart';
import '../../../../core/theme/icare_motion.dart';
import '../../../../core/theme/icare_spacing.dart';
import '../../../../core/theme/icare_theme_tokens.dart';
import '../../../../core/utils/currency_formatter.dart';
import '../../../../core/widgets/icare_card.dart';
import '../../../../core/widgets/icare_skeleton_loader.dart';
import '../../../../core/widgets/icare_status_badge.dart';
import '../../data/datasources/branch_stock_api_service.dart';
import '../providers/branch_stock_providers.dart';
import 'bs_dialogs.dart';
import 'um_shared_widgets.dart';

class BsAdjustmentsTab extends ConsumerWidget {
  final VoidCallback onRefresh;
  final BsFlashCallback onFlash;

  const BsAdjustmentsTab({
    super.key,
    required this.onRefresh,
    required this.onFlash,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = IcareSurfaceTokens.of(context);
    final isMobile = IcareSpacing.isMobile(context);
    final ov = ref.watch(branchStockOverviewProvider).valueOrNull;
    final asyncData = ref.watch(branchStockAdjustmentsProvider);
    final stFilter = ref.watch(bsAdjustmentStatusFilterProvider);
    final canWrite = ov?.permissions.canBranchWrite ?? false;

    final statusField = DropdownButtonFormField<String>(
      key: ValueKey('adj_st_$stFilter'),
      initialValue: stFilter,
      isExpanded: true,
      dropdownColor: tokens.surfaceElevated,
      decoration: umInputDecoration(context, label: 'Request Status'),
      items: const [
        DropdownMenuItem(value: 'ALL', child: Text('All Requests')),
        DropdownMenuItem(value: 'PENDING_APPROVAL', child: Text('Pending HO Approval')),
        DropdownMenuItem(value: 'APPROVED', child: Text('Approved & Posted')),
        DropdownMenuItem(value: 'REJECTED', child: Text('Rejected')),
      ],
      onChanged: (v) => ref.read(bsAdjustmentStatusFilterProvider.notifier).state = v ?? 'ALL',
    );

    final createBtn = (canWrite && ov != null && ov.branchId != null)
        ? ElevatedButton.icon(
            onPressed: () async {
              IcareFluidMotion.lightImpactHaptic(
                !IcareFluidMotion.isReduced(context),
              );
              final ok = await showCreateAdjustmentRequestDialog(
                context: context,
                ref: ref,
                branchId: ov.branchId!,
                branchItems: ov.items,
                onFlash: onFlash,
              );
              if (ok == true) onRefresh();
            },
            icon: const Icon(Icons.report_problem_outlined, size: 17),
            label: Text(
              isMobile ? '+ Count / Write-Off' : '+ Submit Count / Damage Write-Off',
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
                icon: Icons.fact_check_outlined,
                mobileTitle: 'No write-offs found',
                desktopMessage:
                    'No physical count or damage write-off requests found.',
              );
            }
            return Column(
              children: reqs.map((a) {
                final badge = a.status == 'APPROVED'
                    ? const IcareStatusBadge(label: 'Approved', variant: IcareBadgeVariant.success)
                    : (a.status == 'REJECTED'
                        ? const IcareStatusBadge(label: 'Rejected', variant: IcareBadgeVariant.danger)
                        : IcareStatusBadge(label: a.status.replaceAll('_', ' '), variant: IcareBadgeVariant.warning));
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
                                '${a.requestCode} · ${a.itemName} (${a.skuCode})',
                                style: TextStyle(fontWeight: FontWeight.w800, color: tokens.textPrimary),
                              ),
                            ),
                            const SizedBox(width: 8),
                            badge,
                          ],
                        ),
                        const SizedBox(height: 6),
                        if (isMobile)
                          Container(
                            width: double.infinity,
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                            decoration: BoxDecoration(
                              color: tokens.surfaceHover,
                              borderRadius: BorderRadius.circular(IcareSpacing.radiusInputMobile),
                            ),
                            child: Text(
                              '${a.requestType.replaceAll('_', ' ')} · Sys ${a.systemQuantity} -> ${a.countedQuantity} (${a.quantityDelta > 0 ? '+${a.quantityDelta}' : a.quantityDelta}) · ${CurrencyFormatter.formatNaira(a.retailImpactValue)}',
                              style: TextStyle(
                                fontSize: 12,
                                color: tokens.textSecondary,
                                fontFeatures: const [FontFeature.tabularFigures()],
                              ),
                            ),
                          )
                        else
                          Text(
                            '${a.requestType.replaceAll('_', ' ')} • System: ${a.systemQuantity} -> Counted: ${a.countedQuantity} (Delta: ${a.quantityDelta > 0 ? '+${a.quantityDelta}' : a.quantityDelta}) • Retail Impact: ${CurrencyFormatter.formatNaira(a.retailImpactValue)}',
                            style: TextStyle(fontSize: 12.5, color: tokens.textSecondary),
                          ),
                        const SizedBox(height: 6),
                        Text(
                          isMobile
                              ? '${a.reason} · ${a.requestedByName}'
                              : 'Reason: ${a.reason} • Requested by ${a.requestedByName}',
                          style: TextStyle(fontSize: 12, color: tokens.textMuted),
                        ),
                        if ((a.reviewNotes ?? '').isNotEmpty) ...[
                          const SizedBox(height: 4),
                          Text('HO Review: ${a.reviewNotes}', style: TextStyle(fontSize: 12, color: tokens.textMuted)),
                        ],
                        if (canWrite && a.canCancel) ...[
                          const SizedBox(height: 10),
                          isMobile
                              ? SizedBox(
                                  width: double.infinity,
                                  child: OutlinedButton(
                                    onPressed: () async {
                                      try {
                                        await ref.read(branchStockApiServiceProvider).cancelAdjustmentRequest(a.requestId);
                                        onFlash('Cancelled request ${a.requestCode}.');
                                        onRefresh();
                                      } catch (e) {
                                        onFlash(AppErrorDetails.from(e).message, isError: true);
                                      }
                                    },
                                    style: OutlinedButton.styleFrom(
                                      minimumSize: const Size.fromHeight(44),
                                    ),
                                    child: const Text('Cancel Request'),
                                  ),
                                )
                              : Align(
                                  alignment: Alignment.centerRight,
                                  child: OutlinedButton(
                                    onPressed: () async {
                                      try {
                                        await ref.read(branchStockApiServiceProvider).cancelAdjustmentRequest(a.requestId);
                                        onFlash('Cancelled request ${a.requestCode}.');
                                        onRefresh();
                                      } catch (e) {
                                        onFlash(AppErrorDetails.from(e).message, isError: true);
                                      }
                                    },
                                    child: const Text('Cancel Request'),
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
