import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../../core/errors/app_error_formatter.dart';
import '../../../../core/theme/icare_motion.dart';
import '../../../../core/theme/icare_theme_tokens.dart';
import '../../data/datasources/branch_stock_api_service.dart';
import '../../data/models/branch_stock_models.dart';
import 'um_shared_widgets.dart';

typedef BsFlashCallback = void Function(String message, {bool isError});

Future<bool?> showEditReorderLevelDialog({
  required BuildContext context,
  required WidgetRef ref,
  required String? branchId,
  required BranchStockItemModel item,
  required BsFlashCallback onFlash,
}) {
  final ctrl = TextEditingController(text: '${item.reorderLevel}');
  bool saving = false;
  String? err;

  return showIcareDialog<bool>(
    context: context,
    builder: (dialogCtx) => StatefulBuilder(
      builder: (ctx, setDlg) {
        final tokens = IcareSurfaceTokens.of(ctx);
        return AlertDialog(
          backgroundColor: tokens.surfaceElevated,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          title: Text(
            'Update Low-Stock Alert Level',
            style: TextStyle(fontWeight: FontWeight.w800, color: tokens.textPrimary),
          ),
          content: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${item.itemName} (${item.skuCode})',
                  style: TextStyle(fontWeight: FontWeight.w700, color: tokens.textPrimary),
                ),
                const SizedBox(height: 4),
                Text(
                  'Current available: ${item.quantityAvailable} unit(s). Set to 0 to disable low-stock warnings for this item.',
                  style: TextStyle(fontSize: 12.5, color: tokens.textMuted),
                ),
                const SizedBox(height: 12),
                if (err != null) ...[
                  Text(err!, style: TextStyle(fontSize: 12, color: tokens.dangerText)),
                  const SizedBox(height: 8),
                ],
                TextField(
                  controller: ctrl,
                  keyboardType: TextInputType.number,
                  decoration: umInputDecoration(context, label: 'Reorder Level (Minimum Units)'),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: saving ? null : () => Navigator.of(ctx).pop(false),
              child: const Text('Cancel'),
            ),
            ElevatedButton(
              onPressed: saving
                  ? null
                  : () async {
                      final lvl = int.tryParse(ctrl.text.trim());
                      if (lvl == null || lvl < 0) {
                        setDlg(() => err = 'Enter a whole number 0 or greater.');
                        return;
                      }
                      setDlg(() {
                        saving = true;
                        err = null;
                      });
                      try {
                        await ref.read(branchStockApiServiceProvider).updateReorderLevel(
                              branchId: branchId,
                              itemId: item.itemId,
                              reorderLevel: lvl,
                            );
                        onFlash('Updated reorder alert for ${item.itemName} to $lvl unit(s).');
                        if (ctx.mounted) Navigator.of(ctx).pop(true);
                      } catch (e) {
                        setDlg(() {
                          saving = false;
                          err = AppErrorDetails.from(e).message;
                        });
                      }
                    },
              style: ElevatedButton.styleFrom(
                backgroundColor: tokens.brandPrimary,
                foregroundColor: Colors.white,
              ),
              child: Text(saving ? 'Saving...' : 'Save Level'),
            ),
          ],
        );
      },
    ),
  );
}

Future<bool?> showConfirmDispatchDialog({
  required BuildContext context,
  required WidgetRef ref,
  required StockDispatchModel dispatch,
  required BsFlashCallback onFlash,
}) {
  String mode = 'CONFIRM'; // CONFIRM or RETURN
  final notesCtrl = TextEditingController();
  final recCtrls = {
    for (final ln in dispatch.lines) ln.itemId: TextEditingController(text: '${ln.quantityDispatched}')
  };
  final shCtrls = {for (final ln in dispatch.lines) ln.itemId: TextEditingController(text: '0')};
  final dmgCtrls = {for (final ln in dispatch.lines) ln.itemId: TextEditingController(text: '0')};
  final reasonCtrls = {for (final ln in dispatch.lines) ln.itemId: TextEditingController()};
  bool saving = false;
  String? err;

  return showIcareDialog<bool>(
    context: context,
    builder: (dialogCtx) => StatefulBuilder(
      builder: (ctx, setDlg) {
        final tokens = IcareSurfaceTokens.of(ctx);
        return AlertDialog(
          backgroundColor: tokens.surfaceElevated,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          title: Text(
            'Inspect & Confirm Dispatch (${dispatch.waybillCode})',
            style: TextStyle(fontWeight: FontWeight.w800, color: tokens.textPrimary),
          ),
          content: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640, maxHeight: 540),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'From ${dispatch.sourceName} to ${dispatch.destinationName}',
                    style: TextStyle(fontWeight: FontWeight.w600, color: tokens.textSecondary),
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    children: [
                      ChoiceChip(
                        selected: mode == 'CONFIRM',
                        label: const Text('Confirm Receipt / Record Variance'),
                        onSelected: (_) => setDlg(() => mode = 'CONFIRM'),
                      ),
                      ChoiceChip(
                        selected: mode == 'RETURN',
                        label: const Text('Reject & Return Full Dispatch'),
                        onSelected: (_) => setDlg(() => mode = 'RETURN'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  if (err != null) ...[
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(10),
                      margin: const EdgeInsets.only(bottom: 10),
                      decoration: BoxDecoration(
                        color: tokens.dangerBg,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: tokens.dangerBorder),
                      ),
                      child: Text(err!, style: TextStyle(color: tokens.dangerText, fontSize: 12.5)),
                    ),
                  ],
                  if (mode == 'CONFIRM') ...[
                    for (final ln in dispatch.lines)
                      Container(
                        margin: const EdgeInsets.only(bottom: 10),
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: tokens.surfaceSubtle,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: tokens.borderSubtle),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '${ln.itemName} (${ln.skuCode}) — Dispatched: ${ln.quantityDispatched}',
                              style: TextStyle(fontWeight: FontWeight.w700, color: tokens.textPrimary),
                            ),
                            if ((ln.serialOrWarrantyNote ?? '').isNotEmpty)
                              Padding(
                                padding: const EdgeInsets.only(top: 2),
                                child: Text(
                                  'Note: ${ln.serialOrWarrantyNote}',
                                  style: TextStyle(fontSize: 11.5, color: tokens.textMuted),
                                ),
                              ),
                            const SizedBox(height: 8),
                            Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              children: [
                                SizedBox(
                                  width: 115,
                                  child: TextField(
                                    controller: recCtrls[ln.itemId],
                                    keyboardType: TextInputType.number,
                                    decoration: umInputDecoration(context, label: 'Good Rcvd'),
                                  ),
                                ),
                                SizedBox(
                                  width: 105,
                                  child: TextField(
                                    controller: shCtrls[ln.itemId],
                                    keyboardType: TextInputType.number,
                                    decoration: umInputDecoration(context, label: 'Shortage'),
                                  ),
                                ),
                                SizedBox(
                                  width: 105,
                                  child: TextField(
                                    controller: dmgCtrls[ln.itemId],
                                    keyboardType: TextInputType.number,
                                    decoration: umInputDecoration(context, label: 'Damaged'),
                                  ),
                                ),
                                SizedBox(
                                  width: 240,
                                  child: TextField(
                                    controller: reasonCtrls[ln.itemId],
                                    decoration: umInputDecoration(
                                      context,
                                      label: 'Variance Reason (if short/dmg)',
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                  ],
                  const SizedBox(height: 8),
                  TextField(
                    controller: notesCtrl,
                    maxLines: 2,
                    decoration: umInputDecoration(
                      context,
                      label: mode == 'RETURN'
                          ? 'Mandatory Return Reason'
                          : 'Receiving Remarks (optional)',
                    ),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: saving ? null : () => Navigator.of(ctx).pop(false),
              child: const Text('Cancel'),
            ),
            ElevatedButton(
              onPressed: saving
                  ? null
                  : () async {
                      if (mode == 'RETURN' && notesCtrl.text.trim().isEmpty) {
                        setDlg(() => err = 'Please provide a reason for returning this dispatch.');
                        return;
                      }
                      final linePayloads = <Map<String, dynamic>>[];
                      if (mode == 'CONFIRM') {
                        for (final ln in dispatch.lines) {
                          final rq = int.tryParse(recCtrls[ln.itemId]!.text.trim()) ?? -1;
                          final sq = int.tryParse(shCtrls[ln.itemId]!.text.trim()) ?? -1;
                          final dq = int.tryParse(dmgCtrls[ln.itemId]!.text.trim()) ?? -1;
                          if (rq < 0 || sq < 0 || dq < 0 || (rq + sq + dq) != ln.quantityDispatched) {
                            setDlg(() => err =
                                'Counts for ${ln.itemName} must add up to ${ln.quantityDispatched}.');
                            return;
                          }
                          final vr = reasonCtrls[ln.itemId]!.text.trim();
                          if ((sq + dq) > 0 && vr.isEmpty && notesCtrl.text.trim().isEmpty) {
                            setDlg(() => err =
                                'Provide a variance reason for shortage/damaged units on ${ln.itemName}.');
                            return;
                          }
                          linePayloads.add({
                            'item_id': ln.itemId,
                            'quantity_received': rq,
                            'quantity_shortage': sq,
                            'quantity_damaged': dq,
                            if (vr.isNotEmpty) 'variance_reason': vr,
                          });
                        }
                      }
                      setDlg(() {
                        saving = true;
                        err = null;
                      });
                      try {
                        final res = await ref.read(branchStockApiServiceProvider).confirmDispatchReceipt(
                          dispatch.dispatchId,
                          {
                            'action': mode,
                            if (notesCtrl.text.trim().isNotEmpty) 'receipt_notes': notesCtrl.text.trim(),
                            if (mode == 'CONFIRM') 'lines': linePayloads,
                          },
                        );
                        onFlash('Dispatch ${dispatch.waybillCode} updated: ${res['status']}.');
                        if (ctx.mounted) Navigator.of(ctx).pop(true);
                      } catch (e) {
                        setDlg(() {
                          saving = false;
                          err = AppErrorDetails.from(e).message;
                        });
                      }
                    },
              style: ElevatedButton.styleFrom(
                backgroundColor: mode == 'RETURN' ? tokens.dangerDot : tokens.brandPrimary,
                foregroundColor: Colors.white,
              ),
              child: Text(saving ? 'Submitting...' : (mode == 'RETURN' ? 'Return Dispatch' : 'Confirm Receipt')),
            ),
          ],
        );
      },
    ),
  );
}

Future<bool?> showCreateRequisitionDialog({
  required BuildContext context,
  required WidgetRef ref,
  required String branchId,
  required List<BranchStockItemModel> catalogItems,
  required BsFlashCallback onFlash,
}) {
  String priority = 'NORMAL';
  final reasonCtrl = TextEditingController();
  String? pickedItemId = catalogItems.isNotEmpty ? catalogItems.first.itemId : null;
  final qtyCtrl = TextEditingController(text: '2');
  final lines = <Map<String, dynamic>>[];
  bool saving = false;
  String? err;

  return showIcareDialog<bool>(
    context: context,
    builder: (dialogCtx) => StatefulBuilder(
      builder: (ctx, setDlg) {
        final tokens = IcareSurfaceTokens.of(ctx);
        return AlertDialog(
          backgroundColor: tokens.surfaceElevated,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          title: Text(
            'Submit Restock Requisition to Head Office',
            style: TextStyle(fontWeight: FontWeight.w800, color: tokens.textPrimary),
          ),
          content: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560, maxHeight: 540),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (err != null) ...[
                    Text(err!, style: TextStyle(fontSize: 12.5, color: tokens.dangerText)),
                    const SizedBox(height: 8),
                  ],
                  DropdownButtonFormField<String>(
                    key: ValueKey('req_prio_$priority'),
                    initialValue: priority,
                    isExpanded: true,
                    dropdownColor: tokens.surfaceElevated,
                    decoration: umInputDecoration(context, label: 'Priority'),
                    items: const [
                      DropdownMenuItem(value: 'LOW', child: Text('Low Priority')),
                      DropdownMenuItem(value: 'NORMAL', child: Text('Normal')),
                      DropdownMenuItem(value: 'URGENT', child: Text('Urgent Restock')),
                    ],
                    onChanged: (v) => setDlg(() => priority = v ?? 'NORMAL'),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: reasonCtrl,
                    decoration: umInputDecoration(context, label: 'Reason / Demand Notes'),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: DropdownButtonFormField<String>(
                          key: ValueKey('req_sku_$pickedItemId'),
                          initialValue: pickedItemId,
                          isExpanded: true,
                          dropdownColor: tokens.surfaceElevated,
                          decoration: umInputDecoration(context, label: 'Catalog SKU'),
                          items: catalogItems
                              .map(
                                (it) => DropdownMenuItem(
                                  value: it.itemId,
                                  child: Text(
                                    '${it.itemName} (${it.skuCode}) — ${it.quantityAvailable} avail',
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              )
                              .toList(),
                          onChanged: (v) => setDlg(() => pickedItemId = v),
                        ),
                      ),
                      const SizedBox(width: 8),
                      SizedBox(
                        width: 82,
                        child: TextField(
                          controller: qtyCtrl,
                          keyboardType: TextInputType.number,
                          decoration: umInputDecoration(context, label: 'Qty'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      ElevatedButton(
                        onPressed: () {
                          if (pickedItemId == null) return;
                          final q = int.tryParse(qtyCtrl.text.trim()) ?? 0;
                          if (q <= 0) {
                            setDlg(() => err = 'Enter quantity greater than 0.');
                            return;
                          }
                          if (lines.any((l) => l['item_id'] == pickedItemId)) {
                            setDlg(() => err = 'That SKU is already added to this requisition.');
                            return;
                          }
                          final match = catalogItems.firstWhere((e) => e.itemId == pickedItemId);
                          setDlg(() {
                            err = null;
                            lines.add({
                              'item_id': match.itemId,
                              'item_name': match.itemName,
                              'sku_code': match.skuCode,
                              'quantity_requested': q,
                            });
                          });
                        },
                        child: const Text('Add'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  if (lines.isEmpty)
                    Text('Add one or more SKUs above.', style: TextStyle(color: tokens.textMuted))
                  else
                    for (int i = 0; i < lines.length; i++)
                      ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: Text('${lines[i]['item_name']} (${lines[i]['sku_code']})'),
                        subtitle: Text('Requested: ${lines[i]['quantity_requested']} unit(s)'),
                        trailing: IconButton(
                          icon: Icon(Icons.delete_outline, color: tokens.dangerDot, size: 18),
                          onPressed: () => setDlg(() => lines.removeAt(i)),
                        ),
                      ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: saving ? null : () => Navigator.of(ctx).pop(false),
              child: const Text('Cancel'),
            ),
            ElevatedButton(
              onPressed: saving || lines.isEmpty
                  ? null
                  : () async {
                      if (reasonCtrl.text.trim().length < 3) {
                        setDlg(() => err = 'Please enter a short reason for this restock request.');
                        return;
                      }
                      setDlg(() {
                        saving = true;
                        err = null;
                      });
                      try {
                        await ref.read(branchStockApiServiceProvider).createRequisition({
                          'branch_id': branchId,
                          'priority': priority,
                          'reason': reasonCtrl.text.trim(),
                          'items': lines
                              .map((l) => {
                                    'item_id': l['item_id'],
                                    'quantity_requested': l['quantity_requested'],
                                  })
                              .toList(),
                        });
                        onFlash('Restock requisition submitted to Head Office.');
                        if (ctx.mounted) Navigator.of(ctx).pop(true);
                      } catch (e) {
                        setDlg(() {
                          saving = false;
                          err = AppErrorDetails.from(e).message;
                        });
                      }
                    },
              style: ElevatedButton.styleFrom(
                backgroundColor: tokens.brandPrimary,
                foregroundColor: Colors.white,
              ),
              child: Text(saving ? 'Submitting...' : 'Submit Requisition'),
            ),
          ],
        );
      },
    ),
  );
}

Future<bool?> showRequestInterBranchTransferDialog({
  required BuildContext context,
  required WidgetRef ref,
  required String sourceBranchId,
  required List<StockBranchOptionModel> destinationBranches,
  required List<BranchStockItemModel> branchItems,
  required BsFlashCallback onFlash,
}) {
  final availItems = branchItems.where((x) => x.quantityAvailable > 0).toList();
  final destChoices = destinationBranches.where((b) => b.branchId != sourceBranchId).toList();
  String? destBranchId = destChoices.isNotEmpty ? destChoices.first.branchId : null;
  String? pickedItemId = availItems.isNotEmpty ? availItems.first.itemId : null;
  final qtyCtrl = TextEditingController(text: '1');
  final noteCtrl = TextEditingController();
  final courierCtrl = TextEditingController();
  final reasonCtrl = TextEditingController();
  bool saving = false;
  String? err;

  return showIcareDialog<bool>(
    context: context,
    builder: (dialogCtx) => StatefulBuilder(
      builder: (ctx, setDlg) {
        final tokens = IcareSurfaceTokens.of(ctx);
        final pickedItem = pickedItemId != null
            ? availItems.cast<BranchStockItemModel?>().firstWhere(
                  (e) => e?.itemId == pickedItemId,
                  orElse: () => null,
                )
            : null;
        return AlertDialog(
          backgroundColor: tokens.surfaceElevated,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          title: Text(
            'Request Inter-Branch Stock Transfer',
            style: TextStyle(fontWeight: FontWeight.w800, color: tokens.textPrimary),
          ),
          content: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  buildUmInfoCard(
                    context,
                    'Transfer requests are held until Head Office Procurement approves dispatch, then the receiving branch confirms delivery.',
                  ),
                  const SizedBox(height: 10),
                  if (availItems.isEmpty || destChoices.isEmpty)
                    Text(
                      availItems.isEmpty
                          ? 'No available non-reserved stock items in this branch to transfer.'
                          : 'No other active branches available as transfer destination.',
                      style: TextStyle(color: tokens.dangerText),
                    )
                  else ...[
                    if (err != null) ...[
                      Text(err!, style: TextStyle(fontSize: 12.5, color: tokens.dangerText)),
                      const SizedBox(height: 8),
                    ],
                    DropdownButtonFormField<String>(
                      key: ValueKey('trf_dst_$destBranchId'),
                      initialValue: destBranchId,
                      isExpanded: true,
                      dropdownColor: tokens.surfaceElevated,
                      decoration: umInputDecoration(context, label: 'Destination Branch'),
                      items: destChoices
                          .map((b) => DropdownMenuItem(value: b.branchId, child: Text(b.name)))
                          .toList(),
                      onChanged: (v) => setDlg(() => destBranchId = v),
                    ),
                    const SizedBox(height: 10),
                    DropdownButtonFormField<String>(
                      key: ValueKey('trf_sku_$pickedItemId'),
                      initialValue: pickedItemId,
                      isExpanded: true,
                      dropdownColor: tokens.surfaceElevated,
                      decoration: umInputDecoration(context, label: 'Available Item'),
                      items: availItems
                          .map(
                            (it) => DropdownMenuItem(
                              value: it.itemId,
                              child: Text(
                                '${it.itemName} (${it.skuCode}) — ${it.quantityAvailable} avail',
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          )
                          .toList(),
                      onChanged: (v) => setDlg(() => pickedItemId = v),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: qtyCtrl,
                      keyboardType: TextInputType.number,
                      decoration: umInputDecoration(
                        context,
                        label: 'Quantity to Transfer (Max: ${pickedItem?.quantityAvailable ?? 0})',
                      ),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: courierCtrl,
                      decoration: umInputDecoration(context, label: 'Courier / Driver Info (optional)'),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: noteCtrl,
                      decoration: umInputDecoration(context, label: 'Serial / Warranty Note (optional)'),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: reasonCtrl,
                      maxLines: 2,
                      decoration: umInputDecoration(context, label: 'Transfer Reason'),
                    ),
                  ],
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: saving ? null : () => Navigator.of(ctx).pop(false),
              child: const Text('Cancel'),
            ),
            if (availItems.isNotEmpty && destChoices.isNotEmpty)
              ElevatedButton(
                onPressed: saving
                    ? null
                    : () async {
                        final q = int.tryParse(qtyCtrl.text.trim()) ?? 0;
                        final maxQ = pickedItem?.quantityAvailable ?? 0;
                        if (q <= 0 || q > maxQ) {
                          setDlg(() => err = 'Enter quantity between 1 and $maxQ.');
                          return;
                        }
                        if (reasonCtrl.text.trim().length < 3) {
                          setDlg(() => err = 'Please provide a clear transfer reason.');
                          return;
                        }
                        setDlg(() {
                          saving = true;
                          err = null;
                        });
                        try {
                          final res = await ref.read(branchStockApiServiceProvider).requestInterBranchTransfer({
                            'source_branch_id': sourceBranchId,
                            'destination_branch_id': destBranchId,
                            if (courierCtrl.text.trim().isNotEmpty) 'courier_info': courierCtrl.text.trim(),
                            'notes': reasonCtrl.text.trim(),
                            'items': [
                              {
                                'item_id': pickedItemId,
                                'quantity': q,
                                if (noteCtrl.text.trim().isNotEmpty) 'serial_or_warranty_note': noteCtrl.text.trim(),
                              },
                            ],
                          });
                          onFlash('Transfer request ${res['waybill_code']} submitted for Head Office approval.');
                          if (ctx.mounted) Navigator.of(ctx).pop(true);
                        } catch (e) {
                          setDlg(() {
                            saving = false;
                            err = AppErrorDetails.from(e).message;
                          });
                        }
                      },
                style: ElevatedButton.styleFrom(
                  backgroundColor: tokens.brandPrimary,
                  foregroundColor: Colors.white,
                ),
                child: Text(saving ? 'Submitting...' : 'Submit for HO Approval'),
              ),
          ],
        );
      },
    ),
  );
}

Future<bool?> showCreateAdjustmentRequestDialog({
  required BuildContext context,
  required WidgetRef ref,
  required String branchId,
  required List<BranchStockItemModel> branchItems,
  required BsFlashCallback onFlash,
}) {
  String reqType = 'DAMAGE_WRITE_OFF';
  String? pickedItemId = branchItems.isNotEmpty ? branchItems.first.itemId : null;
  final countedCtrl = TextEditingController(text: '0');
  final reasonCtrl = TextEditingController();
  final evCtrl = TextEditingController();
  bool saving = false;
  String? err;

  return showIcareDialog<bool>(
    context: context,
    builder: (dialogCtx) => StatefulBuilder(
      builder: (ctx, setDlg) {
        final tokens = IcareSurfaceTokens.of(ctx);
        final item = pickedItemId != null
            ? branchItems.cast<BranchStockItemModel?>().firstWhere(
                  (e) => e?.itemId == pickedItemId,
                  orElse: () => null,
                )
            : null;
        return AlertDialog(
          backgroundColor: tokens.surfaceElevated,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          title: Text(
            'Submit Physical Count / Damage Write-Off Request',
            style: TextStyle(fontWeight: FontWeight.w800, color: tokens.textPrimary),
          ),
          content: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 500),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  buildUmInfoCard(
                    context,
                    'All count adjustments and write-offs require Head Office Procurement verification before stock changes.',
                  ),
                  const SizedBox(height: 10),
                  if (err != null) ...[
                    Text(err!, style: TextStyle(fontSize: 12.5, color: tokens.dangerText)),
                    const SizedBox(height: 8),
                  ],
                  DropdownButtonFormField<String>(
                    key: ValueKey('adj_type_$reqType'),
                    initialValue: reqType,
                    isExpanded: true,
                    dropdownColor: tokens.surfaceElevated,
                    decoration: umInputDecoration(context, label: 'Request Type'),
                    items: const [
                      DropdownMenuItem(value: 'DAMAGE_WRITE_OFF', child: Text('Damaged Stock Write-Off')),
                      DropdownMenuItem(value: 'LOSS_THEFT', child: Text('Lost / Stolen Write-Off')),
                      DropdownMenuItem(value: 'PHYSICAL_COUNT_SHORTAGE', child: Text('Physical Count Shortage')),
                      DropdownMenuItem(value: 'PHYSICAL_COUNT_SURPLUS', child: Text('Physical Count Surplus Found')),
                    ],
                    onChanged: (v) => setDlg(() => reqType = v ?? 'DAMAGE_WRITE_OFF'),
                  ),
                  const SizedBox(height: 10),
                  DropdownButtonFormField<String>(
                    key: ValueKey('adj_sku_$pickedItemId'),
                    initialValue: pickedItemId,
                    isExpanded: true,
                    dropdownColor: tokens.surfaceElevated,
                    decoration: umInputDecoration(context, label: 'Catalog Item'),
                    items: branchItems
                        .map(
                          (it) => DropdownMenuItem(
                            value: it.itemId,
                            child: Text(
                              '${it.itemName} (${it.skuCode}) — On Hand: ${it.quantityOnHand}',
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        )
                        .toList(),
                    onChanged: (v) => setDlg(() => pickedItemId = v),
                  ),
                  if (item != null) ...[
                    const SizedBox(height: 6),
                    Text(
                      'Current On Hand: ${item.quantityOnHand}  |  Reserved / Held: ${item.quantityReserved + item.quantityPendingTransfer}',
                      style: TextStyle(fontSize: 12, color: tokens.textMuted),
                    ),
                  ],
                  const SizedBox(height: 10),
                  TextField(
                    controller: countedCtrl,
                    keyboardType: TextInputType.number,
                    decoration: umInputDecoration(context, label: 'Physical Counted Remaining Quantity'),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: reasonCtrl,
                    maxLines: 2,
                    decoration: umInputDecoration(context, label: 'Mandatory Explanation / Audit Reason'),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: evCtrl,
                    decoration: umInputDecoration(context, label: 'Incident / Count Sheet Ref (optional)'),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: saving ? null : () => Navigator.of(ctx).pop(false),
              child: const Text('Cancel'),
            ),
            ElevatedButton(
              onPressed: saving || pickedItemId == null
                  ? null
                  : () async {
                      final cq = int.tryParse(countedCtrl.text.trim());
                      if (cq == null || cq < 0) {
                        setDlg(() => err = 'Enter a valid non-negative counted quantity.');
                        return;
                      }
                      if (reasonCtrl.text.trim().length < 4) {
                        setDlg(() => err = 'Provide a clear reason (at least 4 characters).');
                        return;
                      }
                      setDlg(() {
                        saving = true;
                        err = null;
                      });
                      try {
                        final res = await ref.read(branchStockApiServiceProvider).createAdjustmentRequest({
                          'branch_id': branchId,
                          'item_id': pickedItemId,
                          'request_type': reqType,
                          'counted_quantity': cq,
                          'reason': reasonCtrl.text.trim(),
                          if (evCtrl.text.trim().isNotEmpty) 'evidence_note': evCtrl.text.trim(),
                        });
                        onFlash('Request ${res['request_code']} submitted for Head Office approval.');
                        if (ctx.mounted) Navigator.of(ctx).pop(true);
                      } catch (e) {
                        setDlg(() {
                          saving = false;
                          err = AppErrorDetails.from(e).message;
                        });
                      }
                    },
              style: ElevatedButton.styleFrom(
                backgroundColor: tokens.brandPrimary,
                foregroundColor: Colors.white,
              ),
              child: Text(saving ? 'Submitting...' : 'Submit Request'),
            ),
          ],
        );
      },
    ),
  );
}
