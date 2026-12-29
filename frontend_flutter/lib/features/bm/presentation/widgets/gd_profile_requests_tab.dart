import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../../core/errors/app_error_formatter.dart';
import '../../../../core/theme/icare_motion.dart';
import '../../../../core/theme/icare_spacing.dart';
import '../../../../core/theme/icare_theme_tokens.dart';
import '../../../../core/widgets/icare_card.dart';
import '../../../../core/widgets/icare_skeleton_loader.dart';
import '../../../../core/widgets/icare_status_badge.dart';
import '../../data/datasources/groups_directory_api_service.dart';
import '../../data/models/groups_directory_models.dart';
import '../providers/groups_directory_providers.dart';
import 'gd_dialogs.dart';
import 'um_shared_widgets.dart';

const Map<String, String> _profileFieldLabels = {
  'name': 'Full Name',
  'nickname': 'Alias / Nickname',
  'phone': 'Phone Number',
  'address': 'Residential Address',
  'business_address': 'Business Address',
  'business_type': 'Business Type',
  'occupation': 'Occupation',
  'marital_status': 'Marital Status',
  'other_obligations': 'Other Financial Obligations',
  'average_monthly_income': 'Estimated Monthly Income',
  'id_means': 'Identification Type',
  'id_number': 'Identification Number',
  'next_of_kin': 'Guarantor / Next of Kin',
};

String _humanizeProfileField(String rawKey) {
  final k = rawKey.trim().toLowerCase();
  if (_profileFieldLabels.containsKey(k)) return _profileFieldLabels[k]!;
  return k
      .split('_')
      .where((p) => p.isNotEmpty)
      .map((p) => p[0].toUpperCase() + p.substring(1))
      .join(' ');
}

class GdProfileRequestsTab extends ConsumerStatefulWidget {
  final bool isReadOnly;
  final VoidCallback onRefreshAll;
  final GdFlashCallback onFlash;

  const GdProfileRequestsTab({
    super.key,
    required this.isReadOnly,
    required this.onRefreshAll,
    required this.onFlash,
  });

  @override
  ConsumerState<GdProfileRequestsTab> createState() => _GdProfileRequestsTabState();
}

class _GdProfileRequestsTabState extends ConsumerState<GdProfileRequestsTab> {
  String? _busyRequestId;

  @override
  Widget build(BuildContext context) {
    final tokens = IcareSurfaceTokens.of(context);
    final asyncReqs = ref.watch(pendingProfileRequestsProvider);

    return asyncReqs.when(
      loading: () => const IcareSkeletonLoader(height: 180),
      error: (err, _) => buildUmErrorCard(
        context,
        err,
        onRetry: () => ref.invalidate(pendingProfileRequestsProvider),
      ),
      data: (items) {
        if (items.isEmpty) {
          return buildUmEmptyState(
            context,
            icon: Icons.verified_user_outlined,
            mobileTitle: 'No pending profile updates',
            desktopMessage:
                'All client profile modification requests have been reviewed. No pending approvals.',
          );
        }

        return Column(
          children: items
              .map((req) => _buildRequestCard(context, req, tokens))
              .toList(),
        );
      },
    );
  }

  Widget _buildRequestCard(
    BuildContext context,
    PendingClientProfileRequestModel req,
    IcareSurfaceTokens tokens,
  ) {
    final isBusy = _busyRequestId == req.requestId;
    final api = ref.read(groupsDirectoryApiServiceProvider);
    final isMobile = IcareSpacing.isMobile(context);

    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: IcareCard(
        padding: EdgeInsets.all(isMobile ? 14 : 16),
        topAccentColor: isMobile ? null : tokens.warningDot,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '${req.clientName}${req.clientCode.isNotEmpty ? ' (${req.clientCode})' : ''}',
                        style: TextStyle(
                          fontSize: isMobile ? 14.5 : 15,
                          fontWeight: FontWeight.w700,
                          color: tokens.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '${req.branchName} · By ${req.requestedByName.isNotEmpty ? req.requestedByName : 'Credit Officer'}',
                        style: TextStyle(fontSize: 12, color: tokens.textSecondary),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                const IcareStatusBadge(
                  label: 'Pending Review',
                  variant: IcareBadgeVariant.warning,
                ),
              ],
            ),
            const SizedBox(height: 12),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: isMobile ? tokens.surfaceHover : tokens.surfaceSubtle,
                borderRadius: isMobile
                    ? IcareSpacing.roundedInputMobile
                    : BorderRadius.circular(8),
                border: isMobile
                    ? null
                    : Border.all(color: tokens.borderSubtle),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: req.proposedChanges.entries.map((entry) {
                  final prev = req.previousValues[entry.key]?.toString().trim();
                  final next = entry.value?.toString().trim();
                  final diffText =
                      '${(prev == null || prev.isEmpty) ? 'Empty' : prev} -> ${(next == null || next.isEmpty) ? 'Empty' : next}';
                  if (isMobile) {
                    return Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            _humanizeProfileField(entry.key),
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                              color: tokens.textMuted,
                            ),
                          ),
                          const SizedBox(height: 1),
                          Text(
                            diffText,
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                              color: tokens.textPrimary,
                            ),
                          ),
                        ],
                      ),
                    );
                  }
                  return Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SizedBox(
                          width: 150,
                          child: Text(
                            _humanizeProfileField(entry.key),
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: tokens.textSecondary,
                            ),
                          ),
                        ),
                        Expanded(
                          child: Text(
                            diffText,
                            style: TextStyle(fontSize: 12.5, color: tokens.textPrimary),
                          ),
                        ),
                      ],
                    ),
                  );
                }).toList(),
              ),
            ),
            if (!widget.isReadOnly) ...[
              const SizedBox(height: 12),
              Row(
                mainAxisAlignment:
                    isMobile ? MainAxisAlignment.start : MainAxisAlignment.end,
                children: [
                  if (isMobile)
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: isBusy
                            ? null
                            : () async {
                                IcareFluidMotion.lightImpactHaptic(
                                  !IcareFluidMotion.isReduced(context),
                                );
                                final reason =
                                    await showRejectProfileRequestDialog(
                                  context,
                                  req.clientName,
                                );
                                if (reason == null || !mounted) return;
                                setState(() => _busyRequestId = req.requestId);
                                try {
                                  await api.rejectProfileRequest(
                                    req.requestId,
                                    reason,
                                  );
                                  widget.onRefreshAll();
                                  widget.onFlash(
                                    'Rejected profile update for ${req.clientName}.',
                                  );
                                } catch (e) {
                                  widget.onFlash(
                                    AppErrorDetails.from(e).message,
                                    isError: true,
                                  );
                                } finally {
                                  if (mounted) {
                                    setState(() => _busyRequestId = null);
                                  }
                                }
                              },
                        style: OutlinedButton.styleFrom(
                          minimumSize: const Size.fromHeight(46),
                        ),
                        icon: Icon(
                          Icons.close,
                          size: 16,
                          color: tokens.dangerDot,
                        ),
                        label: Text(
                          'Reject',
                          style: TextStyle(color: tokens.dangerText),
                        ),
                      ),
                    )
                  else
                    OutlinedButton.icon(
                      onPressed: isBusy
                          ? null
                          : () async {
                              final reason =
                                  await showRejectProfileRequestDialog(
                                context,
                                req.clientName,
                              );
                              if (reason == null || !mounted) return;
                              setState(() => _busyRequestId = req.requestId);
                              try {
                                await api.rejectProfileRequest(
                                  req.requestId,
                                  reason,
                                );
                                widget.onRefreshAll();
                                widget.onFlash(
                                  'Rejected profile update for ${req.clientName}.',
                                );
                              } catch (e) {
                                widget.onFlash(
                                  AppErrorDetails.from(e).message,
                                  isError: true,
                                );
                              } finally {
                                if (mounted) {
                                  setState(() => _busyRequestId = null);
                                }
                              }
                            },
                      icon: Icon(
                        Icons.close,
                        size: 16,
                        color: tokens.dangerDot,
                      ),
                      label: Text(
                        'Reject',
                        style: TextStyle(color: tokens.dangerText),
                      ),
                    ),
                  const SizedBox(width: 10),
                  if (isMobile)
                    Expanded(
                      child: FilledButton.icon(
                        onPressed: isBusy
                            ? null
                            : () async {
                                IcareFluidMotion.lightImpactHaptic(
                                  !IcareFluidMotion.isReduced(context),
                                );
                                setState(() => _busyRequestId = req.requestId);
                                try {
                                  await api.approveProfileRequest(
                                    req.requestId,
                                  );
                                  widget.onRefreshAll();
                                  widget.onFlash(
                                    'Approved profile update for ${req.clientName}.',
                                  );
                                } catch (e) {
                                  widget.onFlash(
                                    AppErrorDetails.from(e).message,
                                    isError: true,
                                  );
                                } finally {
                                  if (mounted) {
                                    setState(() => _busyRequestId = null);
                                  }
                                }
                              },
                        style: FilledButton.styleFrom(
                          minimumSize: const Size.fromHeight(46),
                        ),
                        icon: isBusy
                            ? const SizedBox(
                                width: 14,
                                height: 14,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: Colors.white,
                                ),
                              )
                            : const Icon(Icons.check_circle_outline, size: 16),
                        label: const Text('Approve & Apply'),
                      ),
                    )
                  else
                    FilledButton.icon(
                      onPressed: isBusy
                          ? null
                          : () async {
                              setState(() => _busyRequestId = req.requestId);
                              try {
                                await api.approveProfileRequest(req.requestId);
                                widget.onRefreshAll();
                                widget.onFlash(
                                  'Approved profile update for ${req.clientName}.',
                                );
                              } catch (e) {
                                widget.onFlash(
                                  AppErrorDetails.from(e).message,
                                  isError: true,
                                );
                              } finally {
                                if (mounted) {
                                  setState(() => _busyRequestId = null);
                                }
                              }
                            },
                      icon: isBusy
                          ? const SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          : const Icon(Icons.check_circle_outline, size: 16),
                      label: const Text('Approve & Apply'),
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
