import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/errors/app_error_formatter.dart';
import '../../../../core/theme/icare_theme_tokens.dart';
import '../../../../core/widgets/icare_card.dart';
import '../../../../core/widgets/icare_skeleton_loader.dart';
import '../../../../core/widgets/icare_status_badge.dart';
import '../../data/datasources/system_admin_api_service.dart';
import '../../data/models/admin_dashboard_models.dart';

/// Live infrastructure, database latency, EOD coverage, governance queue,
/// and ledger balance verification panel. Strictly inside System Control
/// (Admin & Super Admin only).
class ScLiveTelemetryCard extends ConsumerWidget {
  const ScLiveTelemetryCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final telemetryAsync = ref.watch(systemTelemetryProvider);
    final tokens = IcareSurfaceTokens.of(context);

    return IcareCard(
      padding: const EdgeInsets.all(16),
      topAccentColor: tokens.infoDot,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.monitor_heart_outlined, size: 18, color: tokens.infoDot),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Platform Engine & Ledger Telemetry',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w800,
                        color: tokens.textPrimary,
                      ),
                    ),
                    Text(
                      'Real-time database connectivity, double-entry ledger balance check, queues, and branch EOD status',
                      style: TextStyle(fontSize: 11, color: tokens.textMuted),
                    ),
                  ],
                ),
              ),
              IconButton(
                tooltip: 'Refresh Telemetry',
                onPressed: () => ref.invalidate(systemTelemetryProvider),
                icon: Icon(Icons.refresh_rounded, size: 18, color: tokens.textSecondary),
              ),
            ],
          ),
          const SizedBox(height: 12),
          telemetryAsync.when(
            loading: () => const IcareSkeletonLoader(height: 68),
            error: (err, _) {
              final details = AppErrorDetails.from(err);
              return Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: tokens.dangerBg,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: tokens.dangerBorder),
                ),
                child: Text(
                  'Telemetry unavailable: ${details.message}',
                  style: TextStyle(fontSize: 12, color: tokens.dangerText),
                ),
              );
            },
            data: (t) => _buildTiles(tokens, t),
          ),
        ],
      ),
    );
  }

  Widget _buildTiles(IcareSurfaceTokens tokens, SystemTelemetryModel t) {
    final isHealthy = t.ledgerBalanced && t.projectionEngineStatus.toLowerCase().startsWith('live');
    final isDbOk = t.databaseCluster.toLowerCase().startsWith('connected');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [
            IcareStatusBadge(
              label: isHealthy ? 'Engine Healthy' : 'Check Status',
              variant: isHealthy ? IcareBadgeVariant.success : IcareBadgeVariant.warning,
            ),
            IcareStatusBadge(
              label: t.ledgerBalanced ? 'Ledger Balanced' : 'Ledger Check',
              variant: t.ledgerBalanced ? IcareBadgeVariant.success : IcareBadgeVariant.danger,
              showDot: false,
            ),
          ],
        ),
        const SizedBox(height: 10),
        LayoutBuilder(
          builder: (context, constraints) {
            final cols = constraints.maxWidth >= 900 ? 5 : (constraints.maxWidth >= 560 ? 2 : 1);
            final spacing = 10.0;
            final w = (constraints.maxWidth - spacing * (cols - 1)) / cols;
            final tiles = [
              ('Engine Status', t.projectionEngineStatus, isHealthy ? tokens.successText : tokens.warningText),
              ('Database Connection', t.databaseCluster, isDbOk ? tokens.successText : tokens.dangerText),
              ('Pending Queue', '${t.pendingEventBacklog} item(s)', t.pendingEventBacklog > 0 ? tokens.warningText : tokens.textPrimary),
              ('Branch EOD Coverage', t.offlineDeviceSyncStatus, tokens.infoText),
              ('Ledger Verification', t.immutableAuditState, t.ledgerBalanced ? tokens.successText : tokens.dangerText),
            ];
            return Wrap(
              spacing: spacing,
              runSpacing: spacing,
              children: tiles
                  .map(
                    (item) => SizedBox(
                      width: w,
                      child: Container(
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
                              item.$1,
                              style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w600, color: tokens.textMuted),
                              overflow: TextOverflow.ellipsis,
                            ),
                            const SizedBox(height: 4),
                            Text(
                              item.$2,
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                                color: item.$3,
                                fontFeatures: const [FontFeature.tabularFigures()],
                              ),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ],
                        ),
                      ),
                    ),
                  )
                  .toList(),
            );
          },
        ),
      ],
    );
  }
}
