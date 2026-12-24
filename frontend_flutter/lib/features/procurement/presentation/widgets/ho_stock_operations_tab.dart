import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../../core/errors/app_error_formatter.dart';
import '../../../../core/theme/icare_motion.dart';
import '../../../../core/theme/icare_theme_tokens.dart';
import '../../../../core/utils/currency_formatter.dart';
import '../../../../core/widgets/icare_card.dart';
import '../../../../core/widgets/icare_data_table.dart';
import '../../../../core/widgets/icare_metric_card.dart';
import '../../../../core/widgets/icare_skeleton_loader.dart';
import '../../../../core/widgets/icare_status_badge.dart';
import '../../data/datasources/procurement_api_service.dart';
import '../asset_procurement_screen.dart';

class HoStockOperationsTab extends ConsumerStatefulWidget {
  final bool canEdit;
  final List<Map<String, dynamic>> branches;
  final List<Map<String, dynamic>> matrixItems;
  final VoidCallback onParentReload;
  final void Function({String? success, String? error}) onFlash;

  const HoStockOperationsTab({
    super.key,
    required this.canEdit,
    required this.branches,
    required this.matrixItems,
    required this.onParentReload,
    required this.onFlash,
  });

  @override
  ConsumerState<HoStockOperationsTab> createState() => _HoStockOperationsTabState();
}

class _HoStockOperationsTabState extends ConsumerState<HoStockOperationsTab> {
  bool _loading = true;
  String? _error;
  int _section = 0; // 0: HO Warehouse, 1: Transfers & Dispatches, 2: Requisitions, 3: Count & Write-Offs, 4: Monthly Reports
  final _searchCtrl = TextEditingController();
  bool _onlyInStock = true;

  Map<String, dynamic> _hoData = const {};
  List<Map<String, dynamic>> _dispatches = const [];
  List<Map<String, dynamic>> _requisitions = const [];
  List<Map<String, dynamic>> _adjustments = const [];
  List<Map<String, dynamic>> _monthlyReports = const [];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _loadQueues());
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadQueues() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final api = ref.read(procurementApiServiceProvider);
      final results = await Future.wait([
        api.getHoWarehouseStock(),
        api.listDispatches(),
        api.listRequisitions(),
        api.listAdjustments(),
        api.listMonthlyReports(),
      ]);
      if (!mounted) return;
      List<Map<String, dynamic>> extract(Map<String, dynamic> m) =>
          (m['items'] as List<dynamic>? ?? const [])
              .whereType<Map>()
              .map((e) => Map<String, dynamic>.from(e))
              .toList();
      setState(() {
        _hoData = results[0];
        _dispatches = extract(results[1]);
        _requisitions = extract(results[2]);
        _adjustments = extract(results[3]);
        _monthlyReports = extract(results[4]);
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = AppErrorDetails.from(e).message;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = IcareSurfaceTokens.of(context);
    final targetSection = ref.watch(activeHoStockSectionProvider);
    if (targetSection >= 0 && targetSection <= 4 && targetSection != _section) {
      _section = targetSection;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && ref.read(activeHoStockSectionProvider) == targetSection) {
          ref.read(activeHoStockSectionProvider.notifier).state = -1;
        }
      });
    }
    if (_loading) {
      return const IcareTableSkeleton(rowCount: 6, hasFilterBar: true);
    }
    if (_error != null) {
      return IcareCard(
        topAccentColor: tokens.dangerDot,
        child: Row(
          children: [
            Icon(Icons.error_outline, color: tokens.dangerDot),
            const SizedBox(width: 10),
            Expanded(child: Text(_error!, style: TextStyle(color: tokens.dangerText))),
            TextButton(onPressed: _loadQueues, child: const Text('Retry')),
          ],
        ),
      );
    }

    final hoSum = Map<String, dynamic>.from((_hoData['summary'] as Map?) ?? const {});
    final pendTrf = _dispatches
        .where((d) => d['dispatch_type'] == 'INTER_BRANCH' && d['status'] == 'PENDING_HO_APPROVAL')
        .length;
    final pendReq = _requisitions
        .where((r) => r['status'] == 'PENDING' || r['status'] == 'APPROVED' || r['status'] == 'PARTIALLY_DISPATCHED')
        .length;
    final pendAdj = _adjustments.where((a) => a['status'] == 'PENDING_APPROVAL').length;
    final pendRep = _monthlyReports.where((m) => m['status'] == 'BM_SUBMITTED').length;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: 12,
          runSpacing: 12,
          children: [
            SizedBox(
              width: 220,
              child: IcareMetricCard(
                label: 'HO Warehouse Units',
                value: '${(hoSum['units_available'] as num?)?.toInt() ?? 0}',
                delta: 'In Transit Out: ${(hoSum['units_in_transit_out'] as num?)?.toInt() ?? 0}',
                isFullEmerald: true,
              ),
            ),
            SizedBox(
              width: 210,
              child: IcareMetricCard(
                label: 'Transfer Approvals',
                value: '$pendTrf',
                delta: 'Inter-branch requests pending',
              ),
            ),
            SizedBox(
              width: 210,
              child: IcareMetricCard(
                label: 'Open Requisitions',
                value: '$pendReq',
                delta: 'Branch restock requests',
              ),
            ),
            SizedBox(
              width: 210,
              child: IcareMetricCard(
                label: 'Write-Offs & Reports',
                value: '${pendAdj + pendRep}',
                delta: 'Write-offs: $pendAdj | Reports: $pendRep',
              ),
            ),
          ],
        ),
        const SizedBox(height: 14),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              _pillTab(0, 'HO Central Warehouse', tokens),
              _pillTab(1, 'Transfers & Waybills', tokens, count: pendTrf),
              _pillTab(2, 'Requisitions', tokens, count: pendReq),
              _pillTab(3, 'Count & Write-Offs', tokens, count: pendAdj),
              _pillTab(4, 'Monthly Stock Reports', tokens, count: pendRep),
            ],
          ),
        ),
        const SizedBox(height: 14),
        if (_section == 0)
          _buildHoWarehouseSection(tokens)
        else if (_section == 1)
          _buildTransfersAndDispatchesSection(tokens)
        else if (_section == 2)
          _buildRequisitionsSection(tokens)
        else if (_section == 3)
          _buildAdjustmentsSection(tokens)
        else
          _buildMonthlyReportsSection(tokens),
      ],
    );
  }

  Widget _pillTab(int idx, String label, IcareSurfaceTokens tokens, {int count = 0}) {
    final active = _section == idx;
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: ChoiceChip(
        selected: active,
        label: Text(count > 0 ? '$label ($count)' : label),
        onSelected: (_) => setState(() => _section = idx),
      ),
    );
  }

  Widget _buildHoWarehouseSection(IcareSurfaceTokens tokens) {
    final rawItems = (_hoData['items'] as List<dynamic>? ?? const [])
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
    final q = _searchCtrl.text.trim().toLowerCase();
    final filtered = rawItems.where((it) {
      final avail = (it['quantity_available'] as num?)?.toInt() ?? 0;
      if (_onlyInStock && avail <= 0) return false;
      if (q.isNotEmpty) {
        final hay = '${it['item_name']} ${it['sku_code']} ${it['category']}'.toLowerCase();
        if (!hay.contains(q)) return false;
      }
      return true;
    }).toList();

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
                width: 240,
                child: TextField(
                  controller: _searchCtrl,
                  onChanged: (_) => setState(() {}),
                  decoration: const InputDecoration(
                    isDense: true,
                    prefixIcon: Icon(Icons.search, size: 18),
                    hintText: 'Search HO Warehouse SKU...',
                    border: OutlineInputBorder(),
                  ),
                ),
              ),
              FilterChip(
                selected: _onlyInStock,
                label: const Text('In HO Stock Only'),
                onSelected: (v) => setState(() => _onlyInStock = v),
              ),
              if (widget.canEdit)
                ElevatedButton.icon(
                  onPressed: widget.branches.isEmpty ? null : () => _openHoDispatchDialog(),
                  icon: const Icon(Icons.local_shipping_outlined, size: 17),
                  label: const Text('Dispatch Stock to Branch'),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: tokens.brandPrimary,
                    foregroundColor: Colors.white,
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        IcareDataTable(
          minWidth: 920,
          emptyMessage: 'No unallocated stock currently stored at Head Office Central Warehouse.',
          columns: [
            const DataColumn(label: Text('SKU & Item')),
            const DataColumn(label: Text('HO On Hand'), numeric: true),
            const DataColumn(label: Text('In Transit Out'), numeric: true),
            const DataColumn(label: Text('Cash Price'), numeric: true),
            const DataColumn(label: Text('Unit Cost'), numeric: true),
            const DataColumn(label: Text('Reorder'), numeric: true),
            if (widget.canEdit) const DataColumn(label: Text('Action')),
          ],
          rows: filtered.take(120).map((it) {
            final oh = (it['quantity_on_hand'] as num?)?.toInt() ?? 0;
            final tr = (it['quantity_in_transit_out'] as num?)?.toInt() ?? 0;
            final rl = (it['reorder_level'] as num?)?.toInt() ?? 0;
            final cost = (it['unit_cost_price'] as num?)?.toDouble() ?? 0.0;
            return DataRow(
              cells: [
                DataCell(
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Text(it['item_name']?.toString() ?? '', style: TextStyle(fontWeight: FontWeight.w700, color: tokens.textPrimary)),
                      Text('${it['sku_code']} • ${it['category']}', style: TextStyle(fontSize: 11, color: tokens.textMuted)),
                    ],
                  ),
                ),
                DataCell(Text('$oh', style: TextStyle(fontWeight: FontWeight.w800, color: oh > 0 ? tokens.successText : tokens.textMuted))),
                DataCell(Text('$tr')),
                DataCell(Text(CurrencyFormatter.formatNaira((it['cash_and_carry_price'] as num?)?.toDouble() ?? 0.0))),
                DataCell(Text(cost > 0 ? CurrencyFormatter.formatNaira(cost) : 'Not set')),
                DataCell(Text(rl > 0 ? '$rl' : 'Off')),
                if (widget.canEdit)
                  DataCell(
                    OutlinedButton(
                      onPressed: oh <= 0 || widget.branches.isEmpty
                          ? null
                          : () => _openHoDispatchDialog(preselectedItemId: it['item_id']?.toString()),
                      child: const Text('Dispatch'),
                    ),
                  ),
              ],
            );
          }).toList(),
        ),
      ],
    );
  }

  Widget _buildTransfersAndDispatchesSection(IcareSurfaceTokens tokens) {
    if (_dispatches.isEmpty) {
      return IcareCard(
        child: Text('No dispatches or inter-branch transfer requests recorded yet.', style: TextStyle(color: tokens.textMuted)),
      );
    }
    return Column(
      children: _dispatches.map((d) {
        final lines = (d['lines'] as List<dynamic>? ?? const []).whereType<Map>().toList();
        final st = d['status']?.toString() ?? '';
        final canReview = widget.canEdit && d['can_ho_review'] == true;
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
                        '${d['waybill_code']}  •  ${d['source_name']} -> ${d['destination_name']}',
                        style: TextStyle(fontWeight: FontWeight.w800, color: tokens.textPrimary),
                      ),
                    ),
                    IcareStatusBadge.fromStatus(st.replaceAll('_', ' ')),
                  ],
                ),
                const SizedBox(height: 6),
                for (final ln in lines)
                  Text(
                    '• ${ln['item_name']} (${ln['sku_code']}): Qty ${ln['quantity_dispatched']} | Source Avail: ${ln['source_available'] ?? 0} | Dest Avail: ${ln['destination_available'] ?? 0}',
                    style: TextStyle(fontSize: 12.5, color: tokens.textSecondary),
                  ),
                if (canReview) ...[
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    children: [
                      ElevatedButton(
                        onPressed: () async {
                          try {
                            await ref.read(procurementApiServiceProvider).reviewTransferRequest(
                                  d['dispatch_id'].toString(),
                                  {'decision': 'APPROVE_AND_DISPATCH'},
                                );
                            widget.onFlash(success: 'Approved & dispatched transfer ${d['waybill_code']}.');
                            widget.onParentReload();
                            _loadQueues();
                          } catch (e) {
                            widget.onFlash(error: AppErrorDetails.from(e).message);
                          }
                        },
                        style: ElevatedButton.styleFrom(backgroundColor: tokens.brandPrimary, foregroundColor: Colors.white),
                        child: const Text('Approve & Dispatch'),
                      ),
                      OutlinedButton(
                        onPressed: () => _openDecisionNoteDialog(
                          title: 'Reject Transfer ${d['waybill_code']}',
                          label: 'Rejection Reason',
                          onConfirm: (note) async {
                            await ref.read(procurementApiServiceProvider).reviewTransferRequest(
                                  d['dispatch_id'].toString(),
                                  {'decision': 'REJECT', 'approval_notes': note},
                                );
                            widget.onFlash(success: 'Rejected transfer ${d['waybill_code']}.');
                          },
                        ),
                        child: const Text('Reject'),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        );
      }).toList(),
    );
  }

  Widget _buildRequisitionsSection(IcareSurfaceTokens tokens) {
    if (_requisitions.isEmpty) {
      return IcareCard(child: Text('No branch restock requisitions found.', style: TextStyle(color: tokens.textMuted)));
    }
    return Column(
      children: _requisitions.map((r) {
        final st = r['status']?.toString() ?? '';
        final lines = (r['lines'] as List<dynamic>? ?? const []).whereType<Map>().toList();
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
                        '${r['requisition_code']} • ${r['branch_name']} (${r['priority']})',
                        style: TextStyle(fontWeight: FontWeight.w800, color: tokens.textPrimary),
                      ),
                    ),
                    IcareStatusBadge.fromStatus(st.replaceAll('_', ' ')),
                  ],
                ),
                const SizedBox(height: 4),
                Text('Reason: ${r['reason'] ?? ''}', style: TextStyle(fontSize: 12, color: tokens.textMuted)),
                const SizedBox(height: 8),
                for (final ln in lines)
                  Text(
                    '• ${ln['item_name']} (${ln['sku_code']}): Req ${ln['quantity_requested']} | Branch Avail: ${ln['branch_available'] ?? 0} | HO Avail: ${ln['ho_available'] ?? 0} | Dispatched: ${ln['quantity_dispatched'] ?? 0}',
                    style: TextStyle(fontSize: 12.5, color: tokens.textSecondary),
                  ),
                if (widget.canEdit && (st == 'PENDING' || st == 'APPROVED' || st == 'PARTIALLY_DISPATCHED')) ...[
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    children: [
                      if (st == 'PENDING')
                        ElevatedButton(
                          onPressed: () async {
                            try {
                              await ref.read(procurementApiServiceProvider).reviewRequisition(
                                    r['requisition_id'].toString(),
                                    {'decision': 'APPROVE'},
                                  );
                              widget.onFlash(success: 'Approved requisition ${r['requisition_code']}.');
                              _loadQueues();
                            } catch (e) {
                              widget.onFlash(error: AppErrorDetails.from(e).message);
                            }
                          },
                          style: ElevatedButton.styleFrom(backgroundColor: tokens.brandPrimary, foregroundColor: Colors.white),
                          child: const Text('Approve'),
                        ),
                      ElevatedButton.icon(
                        onPressed: () => _openHoDispatchDialog(
                          preselectedBranchId: r['branch_id']?.toString(),
                          originRequisitionId: r['requisition_id']?.toString(),
                          preselectedItemId: lines.isNotEmpty ? lines.first['item_id']?.toString() : null,
                        ),
                        icon: const Icon(Icons.local_shipping_outlined, size: 15),
                        label: const Text('Dispatch From HO'),
                      ),
                      if (st == 'PENDING')
                        OutlinedButton(
                          onPressed: () => _openDecisionNoteDialog(
                            title: 'Reject Requisition ${r['requisition_code']}',
                            label: 'Rejection Reason',
                            onConfirm: (note) async {
                              await ref.read(procurementApiServiceProvider).reviewRequisition(
                                    r['requisition_id'].toString(),
                                    {'decision': 'REJECT', 'review_notes': note},
                                  );
                              widget.onFlash(success: 'Rejected requisition ${r['requisition_code']}.');
                            },
                          ),
                          child: const Text('Reject'),
                        ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        );
      }).toList(),
    );
  }

  Widget _buildAdjustmentsSection(IcareSurfaceTokens tokens) {
    if (_adjustments.isEmpty) {
      return IcareCard(child: Text('No count or write-off requests found.', style: TextStyle(color: tokens.textMuted)));
    }
    return Column(
      children: _adjustments.map((a) {
        final st = a['status']?.toString() ?? '';
        final delta = (a['quantity_delta'] as num?)?.toInt() ?? 0;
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
                        '${a['request_code']} • ${a['branch_name']} • ${a['item_name']} (${a['sku_code']})',
                        style: TextStyle(fontWeight: FontWeight.w800, color: tokens.textPrimary),
                      ),
                    ),
                    IcareStatusBadge.fromStatus(st.replaceAll('_', ' ')),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  '${a['request_type']} • System ${a['system_quantity']} -> Counted ${a['counted_quantity']} (${delta > 0 ? '+$delta' : delta}) • Reason: ${a['reason']}',
                  style: TextStyle(fontSize: 12.5, color: tokens.textSecondary),
                ),
                if (widget.canEdit && st == 'PENDING_APPROVAL') ...[
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    children: [
                      ElevatedButton(
                        onPressed: () async {
                          try {
                            await ref.read(procurementApiServiceProvider).reviewAdjustment(
                                  a['request_id'].toString(),
                                  {'decision': 'APPROVE'},
                                );
                            widget.onFlash(success: 'Approved adjustment ${a['request_code']}.');
                            widget.onParentReload();
                            _loadQueues();
                          } catch (e) {
                            widget.onFlash(error: AppErrorDetails.from(e).message);
                          }
                        },
                        style: ElevatedButton.styleFrom(backgroundColor: tokens.brandPrimary, foregroundColor: Colors.white),
                        child: const Text('Approve Adjustment'),
                      ),
                      OutlinedButton(
                        onPressed: () => _openDecisionNoteDialog(
                          title: 'Reject Adjustment ${a['request_code']}',
                          label: 'Rejection Reason',
                          onConfirm: (note) async {
                            await ref.read(procurementApiServiceProvider).reviewAdjustment(
                                  a['request_id'].toString(),
                                  {'decision': 'REJECT', 'review_notes': note},
                                );
                            widget.onFlash(success: 'Rejected adjustment ${a['request_code']}.');
                          },
                        ),
                        child: const Text('Reject'),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        );
      }).toList(),
    );
  }

  Widget _buildMonthlyReportsSection(IcareSurfaceTokens tokens) {
    if (_monthlyReports.isEmpty) {
      return IcareCard(child: Text('No monthly branch stock reports submitted yet.', style: TextStyle(color: tokens.textMuted)));
    }
    return Column(
      children: _monthlyReports.map((m) {
        final st = m['status']?.toString() ?? '';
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
                        '${m['branch_name']} — ${m['period_label']}',
                        style: TextStyle(fontWeight: FontWeight.w800, color: tokens.textPrimary),
                      ),
                    ),
                    IcareStatusBadge.fromStatus(st.replaceAll('_', ' ')),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  'Opening: ${m['opening_units']} | Received (HO/Br): ${m['received_ho_units']}/${m['received_branch_units']} | Sold Asset Loan: ${m['sold_asset_loan_units']} | Sold Cash & Carry: ${m['sold_cash_and_carry_units']} | Closing: ${m['closing_units_on_hand']}',
                  style: TextStyle(fontSize: 12.5, color: tokens.textSecondary),
                ),
                if (widget.canEdit && (st == 'BM_SUBMITTED' || st == 'PROCUREMENT_VERIFIED')) ...[
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    children: [
                      if (st == 'BM_SUBMITTED')
                        ElevatedButton(
                          onPressed: () async {
                            try {
                              await ref.read(procurementApiServiceProvider).reviewMonthlyReport(
                                    m['report_id'].toString(),
                                    {'decision': 'VERIFY'},
                                  );
                              widget.onFlash(success: 'Verified report for ${m['branch_name']}.');
                              _loadQueues();
                            } catch (e) {
                              widget.onFlash(error: AppErrorDetails.from(e).message);
                            }
                          },
                          style: ElevatedButton.styleFrom(backgroundColor: tokens.brandPrimary, foregroundColor: Colors.white),
                          child: const Text('Verify Report'),
                        ),
                      ElevatedButton(
                        onPressed: () async {
                          try {
                            await ref.read(procurementApiServiceProvider).reviewMonthlyReport(
                                  m['report_id'].toString(),
                                  {'decision': 'LOCK'},
                                );
                            widget.onFlash(success: 'Locked report for ${m['branch_name']}.');
                            _loadQueues();
                          } catch (e) {
                            widget.onFlash(error: AppErrorDetails.from(e).message);
                          }
                        },
                        child: const Text('Lock Period'),
                      ),
                      if (st == 'BM_SUBMITTED')
                        OutlinedButton(
                          onPressed: () => _openDecisionNoteDialog(
                            title: 'Return Monthly Report (${m['branch_name']})',
                            label: 'Return Reason',
                            onConfirm: (note) async {
                              await ref.read(procurementApiServiceProvider).reviewMonthlyReport(
                                    m['report_id'].toString(),
                                    {'decision': 'RETURN', 'review_notes': note},
                                  );
                              widget.onFlash(success: 'Returned report to ${m['branch_name']}.');
                            },
                          ),
                          child: const Text('Return to BM'),
                        ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        );
      }).toList(),
    );
  }

  Future<void> _openHoDispatchDialog({
    String? preselectedBranchId,
    String? preselectedItemId,
    String? originRequisitionId,
  }) async {
    final hoItems = (_hoData['items'] as List<dynamic>? ?? const [])
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .where((it) => ((it['quantity_on_hand'] as num?)?.toInt() ?? 0) > 0)
        .toList();
    if (hoItems.isEmpty || widget.branches.isEmpty) {
      widget.onFlash(error: 'No available stock in HO Central Warehouse to dispatch.');
      return;
    }

    String destBranchId = preselectedBranchId ?? widget.branches.first['branch_id'].toString();
    String itemId = preselectedItemId != null && hoItems.any((e) => e['item_id'].toString() == preselectedItemId)
        ? preselectedItemId
        : hoItems.first['item_id'].toString();
    final qtyCtrl = TextEditingController(text: '1');
    final courierCtrl = TextEditingController();
    final noteCtrl = TextEditingController();
    final remCtrl = TextEditingController();
    bool saving = false;
    String? err;

    await showIcareDialog<void>(
      context: context,
      builder: (dialogCtx) => StatefulBuilder(
        builder: (ctx, setDlg) {
          final tokens = IcareSurfaceTokens.of(ctx);
          final hoItem = hoItems.firstWhere((e) => e['item_id'].toString() == itemId, orElse: () => hoItems.first);
          final hoAvail = (hoItem['quantity_on_hand'] as num?)?.toInt() ?? 0;
          final matrixRow = widget.matrixItems.cast<Map<String, dynamic>?>().firstWhere(
                (m) => m?['item_id']?.toString() == itemId,
                orElse: () => null,
              );
          final bStocks = (matrixRow?['branch_stocks'] as Map?) ?? const {};
          final destBranchAvail = ((bStocks[destBranchId] as Map?)?['quantity_available'] as num?)?.toInt() ?? 0;

          return AlertDialog(
            backgroundColor: tokens.surfaceElevated,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            title: const Text('Dispatch Stock from HO Warehouse'),
            content: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 500),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (err != null) ...[
                      Text(err!, style: TextStyle(color: tokens.dangerText, fontSize: 12)),
                      const SizedBox(height: 8),
                    ],
                    DropdownButtonFormField<String>(
                      key: ValueKey('ho_dsp_br_$destBranchId'),
                      initialValue: destBranchId,
                      isExpanded: true,
                      dropdownColor: tokens.surfaceElevated,
                      decoration: const InputDecoration(labelText: 'Destination Branch', border: OutlineInputBorder()),
                      items: widget.branches.map((b) {
                        final bid = b['branch_id'].toString();
                        final av = ((bStocks[bid] as Map?)?['quantity_available'] as num?)?.toInt() ?? 0;
                        return DropdownMenuItem(value: bid, child: Text('${b['name']} ($av avail in branch)'));
                      }).toList(),
                      onChanged: (v) {
                        if (v != null) setDlg(() => destBranchId = v);
                      },
                    ),
                    const SizedBox(height: 10),
                    DropdownButtonFormField<String>(
                      key: ValueKey('ho_dsp_it_$itemId'),
                      initialValue: itemId,
                      isExpanded: true,
                      dropdownColor: tokens.surfaceElevated,
                      decoration: const InputDecoration(labelText: 'HO Warehouse SKU', border: OutlineInputBorder()),
                      items: hoItems
                          .map((it) => DropdownMenuItem(
                                value: it['item_id'].toString(),
                                child: Text('${it['item_name']} (${it['sku_code']}) — ${it['quantity_on_hand']} in HO'),
                              ))
                          .toList(),
                      onChanged: (v) {
                        if (v != null) setDlg(() => itemId = v);
                      },
                    ),
                    const SizedBox(height: 6),
                    Text(
                      'HO Available: $hoAvail unit(s)  |  Destination Branch Available: $destBranchAvail unit(s)',
                      style: TextStyle(fontSize: 12, color: tokens.textMuted),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: qtyCtrl,
                      keyboardType: TextInputType.number,
                      decoration: InputDecoration(labelText: 'Dispatch Quantity (Max: $hoAvail)', border: const OutlineInputBorder()),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: courierCtrl,
                      decoration: const InputDecoration(labelText: 'Driver / Courier Info (optional)', border: OutlineInputBorder()),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: noteCtrl,
                      decoration: const InputDecoration(labelText: 'Serial / Warranty Note (optional)', border: OutlineInputBorder()),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: remCtrl,
                      decoration: const InputDecoration(labelText: 'Dispatch Remarks (optional)', border: OutlineInputBorder()),
                    ),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(onPressed: saving ? null : () => Navigator.of(ctx).pop(), child: const Text('Cancel')),
              ElevatedButton(
                onPressed: saving
                    ? null
                    : () async {
                        final qty = int.tryParse(qtyCtrl.text.trim()) ?? 0;
                        if (qty <= 0 || qty > hoAvail) {
                          setDlg(() => err = 'Enter quantity between 1 and $hoAvail.');
                          return;
                        }
                        setDlg(() {
                          saving = true;
                          err = null;
                        });
                        try {
                          final res = await ref.read(procurementApiServiceProvider).dispatchFromHo({
                            'destination_branch_id': destBranchId,
                            if (originRequisitionId != null) 'origin_requisition_id': originRequisitionId,
                            if (courierCtrl.text.trim().isNotEmpty) 'courier_info': courierCtrl.text.trim(),
                            if (remCtrl.text.trim().isNotEmpty) 'notes': remCtrl.text.trim(),
                            'items': [
                              {
                                'item_id': itemId,
                                'quantity': qty,
                                if (noteCtrl.text.trim().isNotEmpty) 'serial_or_warranty_note': noteCtrl.text.trim(),
                              },
                            ],
                          });
                          widget.onFlash(success: 'Dispatched waybill ${res['waybill_code']} (In Transit for BM confirmation).');
                          widget.onParentReload();
                          _loadQueues();
                          if (ctx.mounted) Navigator.of(ctx).pop();
                        } catch (e) {
                          setDlg(() {
                            saving = false;
                            err = AppErrorDetails.from(e).message;
                          });
                        }
                      },
                style: ElevatedButton.styleFrom(backgroundColor: tokens.brandPrimary, foregroundColor: Colors.white),
                child: Text(saving ? 'Dispatching...' : 'Send Dispatch'),
              ),
            ],
          );
        },
      ),
    );
  }

  Future<void> _openDecisionNoteDialog({
    required String title,
    required String label,
    required Future<void> Function(String note) onConfirm,
  }) async {
    final ctrl = TextEditingController();
    bool saving = false;
    String? err;
    await showIcareDialog<void>(
      context: context,
      builder: (dialogCtx) => StatefulBuilder(
        builder: (ctx, setDlg) {
          final tokens = IcareSurfaceTokens.of(ctx);
          return AlertDialog(
            backgroundColor: tokens.surfaceElevated,
            title: Text(title),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (err != null) Text(err!, style: TextStyle(color: tokens.dangerText, fontSize: 12)),
                TextField(
                  controller: ctrl,
                  maxLines: 2,
                  decoration: InputDecoration(labelText: label, border: const OutlineInputBorder()),
                ),
              ],
            ),
            actions: [
              TextButton(onPressed: saving ? null : () => Navigator.of(ctx).pop(), child: const Text('Cancel')),
              ElevatedButton(
                onPressed: saving
                    ? null
                    : () async {
                        final note = ctrl.text.trim();
                        if (note.isEmpty) {
                          setDlg(() => err = 'A reason note is required.');
                          return;
                        }
                        setDlg(() => saving = true);
                        try {
                          await onConfirm(note);
                          widget.onParentReload();
                          _loadQueues();
                          if (ctx.mounted) Navigator.of(ctx).pop();
                        } catch (e) {
                          setDlg(() {
                            saving = false;
                            err = AppErrorDetails.from(e).message;
                          });
                        }
                      },
                child: Text(saving ? 'Saving...' : 'Submit'),
              ),
            ],
          );
        },
      ),
    );
  }
}
