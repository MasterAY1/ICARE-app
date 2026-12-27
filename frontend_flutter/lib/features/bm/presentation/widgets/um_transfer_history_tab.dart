import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../../core/theme/icare_spacing.dart';
import '../../../../core/theme/icare_theme_tokens.dart';
import '../../../../core/widgets/icare_card.dart';
import '../../../../core/widgets/icare_data_table.dart';
import '../../../../core/widgets/icare_section_header.dart';
import '../../../../core/widgets/icare_skeleton_loader.dart';
import '../../../hr/data/hr_api_service.dart';
import 'um_shared_widgets.dart';

final hrTransfersProvider =
    FutureProvider.autoDispose<List<HrTransferRecordModel>>((ref) async {
  return ref.read(hrApiServiceProvider).getTransfers(limit: 150);
});

class UmTransferHistoryTab extends ConsumerStatefulWidget {
  const UmTransferHistoryTab({super.key});

  @override
  ConsumerState<UmTransferHistoryTab> createState() =>
      _UmTransferHistoryTabState();
}

class _UmTransferHistoryTabState extends ConsumerState<UmTransferHistoryTab> {
  String _search = '';

  @override
  Widget build(BuildContext context) {
    final tokens = IcareSurfaceTokens.of(context);
    final asyncTransfers = ref.watch(hrTransfersProvider);

    return asyncTransfers.when(
      loading: () => const IcareFormSkeleton(fieldCount: 5),
      error: (err, _) => buildUmErrorCard(
        context,
        err,
        onRetry: () => ref.invalidate(hrTransfersProvider),
      ),
      data: (items) {
        final q = _search.trim().toLowerCase();
        final filtered = q.isEmpty
            ? items
            : items.where((t) {
                return t.username.toLowerCase().contains(q) ||
                    t.fullName.toLowerCase().contains(q) ||
                    t.fromBranchName.toLowerCase().contains(q) ||
                    t.toBranchName.toLowerCase().contains(q) ||
                    t.reason.toLowerCase().contains(q);
              }).toList();

        return LayoutBuilder(
          builder: (context, constraints) {
            final width = constraints.maxWidth;
            final isMobile = IcareSpacing.isMobile(context);
            final useMobileCards = isMobile || width < 720;

            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                IcareSectionHeader(
                  title: isMobile ? 'Transfer History' : 'Branch & Role Transfer History',
                  subtitle: isMobile
                      ? null
                      : 'Immutable workforce posting and role movement ledger.',
                  action: IconButton(
                    tooltip: 'Refresh transfers',
                    onPressed: () => ref.invalidate(hrTransfersProvider),
                    icon: const Icon(Icons.refresh, size: 18),
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  decoration: umInputDecoration(
                    context,
                    hint: 'Search staff, branch, or posting reason...',
                    prefixIcon: const Icon(Icons.search, size: 18),
                  ),
                  onChanged: (v) => setState(() => _search = v),
                ),
                const SizedBox(height: 14),
                if (filtered.isEmpty)
                  buildUmInfoCard(
                    context,
                    isMobile
                        ? 'No transfer records.'
                        : (items.isEmpty
                            ? 'No branch postings or role transfers have been recorded yet.'
                            : 'No transfer records match your current search.'),
                  )
                else if (useMobileCards)
                  Column(
                    children: filtered.map((t) {
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: IcareCard(
                          padding: const EdgeInsets.all(12),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '${t.fullName} (@${t.username})',
                                style: TextStyle(
                                  fontWeight: FontWeight.w700,
                                  color: tokens.textPrimary,
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                'Branch: ${t.fromBranchName} -> ${t.toBranchName}',
                                style: TextStyle(
                                  fontSize: 12.5,
                                  color: tokens.textSecondary,
                                ),
                              ),
                              if ((t.fromRole ?? '') != (t.toRole ?? '') &&
                                  (t.toRole ?? '').isNotEmpty)
                                Text(
                                  'Role: ${t.fromRole ?? '-'} -> ${t.toRole ?? '-'}',
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: tokens.textSecondary,
                                  ),
                                ),
                              const SizedBox(height: 4),
                              Text(
                                'Effective ${t.effectiveDate} · By ${t.transferredByName}',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  color: tokens.textMuted,
                                ),
                              ),
                              if (t.reason.isNotEmpty) ...[
                                const SizedBox(height: 4),
                                Text(
                                  'Reason: ${t.reason}',
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    color: tokens.textMuted,
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      );
                    }).toList(),
                  )
                else
                  IcareDataTable(
                    minWidth: math.max(width - 4, 780),
                    columns: const [
                      DataColumn(label: Text('Effective Date')),
                      DataColumn(label: Text('Staff Member')),
                      DataColumn(label: Text('From Branch')),
                      DataColumn(label: Text('To Branch')),
                      DataColumn(label: Text('Role Movement')),
                      DataColumn(label: Text('Authorized By')),
                      DataColumn(label: Text('Reason')),
                    ],
                    rows: filtered.map((t) {
                      final roleText = (t.fromRole ?? '') == (t.toRole ?? '')
                          ? (t.toRole ?? '-')
                          : '${t.fromRole ?? '-'} -> ${t.toRole ?? '-'}';
                      return DataRow(
                        cells: [
                          DataCell(Text(t.effectiveDate)),
                          DataCell(
                            Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Text(
                                  t.fullName,
                                  style: const TextStyle(
                                      fontWeight: FontWeight.w600),
                                ),
                                Text(
                                  '@${t.username}',
                                  style: TextStyle(
                                    fontSize: 11,
                                    color: tokens.textMuted,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          DataCell(Text(t.fromBranchName)),
                          DataCell(Text(t.toBranchName)),
                          DataCell(Text(roleText)),
                          DataCell(Text(t.transferredByName)),
                          DataCell(Text(t.reason.isEmpty ? '-' : t.reason)),
                        ],
                      );
                    }).toList(),
                  ),
              ],
            );
          },
        );
      },
    );
  }
}
