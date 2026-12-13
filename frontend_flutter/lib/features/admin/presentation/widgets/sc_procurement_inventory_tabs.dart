import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/errors/app_error_formatter.dart';
import '../../../../core/theme/icare_theme_tokens.dart';
import '../../../../core/utils/currency_formatter.dart';
import '../../../../core/widgets/icare_skeleton_loader.dart';
import '../../../../core/widgets/icare_status_badge.dart';
import '../../../procurement/data/datasources/procurement_api_service.dart';
import '../../../shared/presentation/co_app_scaffold.dart';
import '../../data/datasources/system_admin_api_service.dart';
import 'system_control_common.dart';

// =============================================================================
// TAB 2: PROCUREMENT (CATALOG ITEMS, SUPPLIERS, PRICING & GRN RECEIPTS)
// =============================================================================
class ScProcurementTab extends ConsumerStatefulWidget {
  final bool canWrite;
  final List<Map<String, dynamic>> branches;
  final void Function(String message, {bool isError}) onFlash;

  const ScProcurementTab({
    super.key,
    required this.canWrite,
    required this.branches,
    required this.onFlash,
  });

  @override
  ConsumerState<ScProcurementTab> createState() => _ScProcurementTabState();
}

class _ScProcurementTabState extends ConsumerState<ScProcurementTab> {
  final _searchCtrl = TextEditingController();
  String _categoryFilter = 'ALL';
  bool _missingCostOnly = false;
  bool _loading = true;
  String? _error;
  int _page = 0;
  static const int _pageSize = 35;

  List<Map<String, dynamic>> _catalog = [];
  List<String> _categories = [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    if (!mounted) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final api = ref.read(procurementApiServiceProvider);
      final overview = await api.getOverview();
      final rawCat = (overview['catalog_items'] as List<dynamic>? ?? const [])
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
      final cats = rawCat
          .map((e) => e['category']?.toString() ?? '')
          .where((c) => c.isNotEmpty)
          .toSet()
          .toList()
        ..sort();
      if (!mounted) return;
      setState(() {
        _catalog = rawCat;
        _categories = cats;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = AppErrorDetails.from(e).message;
        _loading = false;
      });
    }
  }

  List<Map<String, dynamic>> get _filtered {
    final q = _searchCtrl.text.trim().toLowerCase();
    return _catalog.where((item) {
      final cat = item['category']?.toString() ?? '';
      if (_categoryFilter != 'ALL' && cat != _categoryFilter) return false;
      final cost = (item['unit_cost_price'] as num?)?.toDouble() ?? 0.0;
      if (_missingCostOnly && cost > 0) return false;
      if (q.isNotEmpty) {
        final name = (item['item_name']?.toString() ?? '').toLowerCase();
        final sku = (item['sku_code']?.toString() ?? '').toLowerCase();
        final sup = (item['supplier_name']?.toString() ?? '').toLowerCase();
        if (!name.contains(q) && !sku.contains(q) && !sup.contains(q)) return false;
      }
      return true;
    }).toList();
  }

  Future<void> _toggleActive(Map<String, dynamic> item) async {
    final id = item['item_id']?.toString() ?? '';
    final cur = item['is_active'] != false;
    try {
      await ref.read(systemAdminApiServiceProvider).toggleCatalogItemActive(id, !cur);
      widget.onFlash('Updated "${item['item_name']}" availability.');
      await _load();
    } catch (e) {
      widget.onFlash(AppErrorDetails.from(e).message, isError: true);
    }
  }

  Future<void> _openBulkPricingDialog(List<Map<String, dynamic>> scopeRows) async {
    final saved = await showDialog<bool>(
      context: context,
      builder: (_) => BulkCostPricingDialog(
        catalogRows: scopeRows,
        allCatalogRows: _catalog,
        api: ref.read(procurementApiServiceProvider),
        onSaved: (msg) => widget.onFlash(msg),
      ),
    );
    if (saved == true) await _load();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = IcareSurfaceTokens.of(context);
    ref.listen<int>(systemControlRefreshSignalProvider, (p, n) {
      if (n != p) _load();
    });

    final all = _filtered;
    final maxPage = all.isEmpty ? 0 : ((all.length - 1) ~/ _pageSize);
    final safePage = _page.clamp(0, maxPage);
    final offset = safePage * _pageSize;
    final pageRows = all.skip(offset).take(_pageSize).toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ScToolbar(
          searchController: _searchCtrl,
          searchHint: 'Search SKU, item name, or supplier...',
          onSearchChanged: (_) => setState(() => _page = 0),
          filters: [
            ScFilterDropdown<String>(
              label: 'Category',
              value: _categoryFilter,
              items: [
                const DropdownMenuItem(value: 'ALL', child: Text('All Categories')),
                ..._categories.map((c) => DropdownMenuItem(value: c, child: Text(c))),
              ],
              onChanged: (v) => setState(() {
                _categoryFilter = v ?? 'ALL';
                _page = 0;
              }),
            ),
            FilterChip(
              label: const Text('Missing Cost Only', style: TextStyle(fontSize: 12.5)),
              selected: _missingCostOnly,
              onSelected: (v) => setState(() {
                _missingCostOnly = v;
                _page = 0;
              }),
            ),
          ],
            actions: [
            ElevatedButton.icon(
              onPressed: () {
                ref.read(activeCoPageProvider.notifier).state = 'Asset & Procurement';
              },
              icon: const Icon(Icons.open_in_new_rounded, size: 17),
              label: const Text('Open Asset & Procurement Hub'),
            ),
            if (widget.canWrite)
              OutlinedButton.icon(
                onPressed: all.isEmpty ? null : () => _openBulkPricingDialog(all),
                icon: const Icon(Icons.price_change_outlined, size: 17),
                label: const Text('Bulk Update Costs'),
              )
            else
              const IcareStatusBadge(label: 'Catalog Governance Mode', variant: IcareBadgeVariant.info, showDot: false),
          ],
        ),
        const SizedBox(height: 12),
        if (_loading)
          const IcareDashboardSkeleton()
        else if (_error != null)
          ScEmptyState(icon: Icons.error_outline, title: 'Unable to Load Catalog', subtitle: _error!)
        else if (pageRows.isEmpty)
          const ScEmptyState(
            icon: Icons.storefront_outlined,
            title: 'No Catalog Items Match Filter',
            subtitle: 'Try clearing your search or add a new item.',
          )
        else
          ScTableCard(
            columns: const [
              DataColumn(label: Text('SKU')),
              DataColumn(label: Text('Item Name')),
              DataColumn(label: Text('Category')),
              DataColumn(label: Text('Supplier')),
              DataColumn(label: Text('Unit Cost')),
              DataColumn(label: Text('Cash Price')),
              DataColumn(label: Text('60-Day')),
              DataColumn(label: Text('120-Day')),
              DataColumn(label: Text('Stock')),
              DataColumn(label: Text('Status')),
              DataColumn(label: Text('Actions')),
            ],
            rows: pageRows.map((it) {
              final sku = it['sku_code']?.toString() ?? '';
              final name = it['item_name']?.toString() ?? '';
              final cat = it['category']?.toString() ?? '';
              final sup = it['supplier_name']?.toString() ?? 'Unassigned';
              final cost = (it['unit_cost_price'] as num?)?.toDouble() ?? 0.0;
              final cash = (it['cash_and_carry_price'] as num?)?.toDouble() ?? 0.0;
              final p60 = (it['easy_buy_60d_price'] as num?)?.toDouble() ?? 0.0;
              final p120 = (it['easy_buy_120d_price'] as num?)?.toDouble() ?? 0.0;
              final onHand = (it['total_on_hand'] as num?)?.toInt() ?? 0;
              final isActive = it['is_active'] != false;

              return DataRow(
                cells: [
                  DataCell(Text(sku, style: TextStyle(fontWeight: FontWeight.w600, color: tokens.textSecondary, fontSize: 12))),
                  DataCell(Text(name, style: TextStyle(fontWeight: FontWeight.w700, color: tokens.textPrimary))),
                  DataCell(Text(cat, style: TextStyle(color: tokens.textSecondary, fontSize: 12.5))),
                  DataCell(Text(sup, style: TextStyle(color: tokens.textSecondary, fontSize: 12.5))),
                  DataCell(Text(cost > 0 ? CurrencyFormatter.formatNaira(cost) : 'Not Set', style: TextStyle(color: cost > 0 ? tokens.textPrimary : tokens.warningText))),
                  DataCell(Text(CurrencyFormatter.formatNaira(cash), style: TextStyle(fontWeight: FontWeight.w600, color: tokens.textPrimary))),
                  DataCell(Text(CurrencyFormatter.formatNaira(p60), style: TextStyle(color: tokens.textSecondary))),
                  DataCell(Text(CurrencyFormatter.formatNaira(p120), style: TextStyle(color: tokens.textSecondary))),
                  DataCell(Text('$onHand', style: TextStyle(fontWeight: FontWeight.w700, color: onHand > 0 ? tokens.successText : tokens.textMuted))),
                  DataCell(IcareStatusBadge.fromStatus(isActive ? 'Active' : 'Inactive')),
                  DataCell(
                    widget.canWrite
                        ? Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              TextButton(onPressed: () => _toggleActive(it), child: Text(isActive ? 'Disable SKU' : 'Enable SKU')),
                            ],
                          )
                        : Text('Managed in Hub', style: TextStyle(color: tokens.textMuted, fontSize: 12)),
                  ),
                ],
              );
            }).toList(),
            footer: ScPagerBar(
              offset: offset,
              limit: _pageSize,
              total: all.length,
              currentCount: pageRows.length,
              onPrevious: () => setState(() => _page = (safePage - 1).clamp(0, maxPage)),
              onNext: () => setState(() => _page = (safePage + 1).clamp(0, maxPage)),
            ),
          ),
      ],
    );
  }
}

class BulkCostPricingDialog extends StatefulWidget {
  final List<Map<String, dynamic>> catalogRows;
  final List<Map<String, dynamic>> allCatalogRows;
  final ProcurementApiService api;
  final void Function(String message) onSaved;

  const BulkCostPricingDialog({
    super.key,
    required this.catalogRows,
    required this.allCatalogRows,
    required this.api,
    required this.onSaved,
  });

  @override
  State<BulkCostPricingDialog> createState() => _BulkCostPricingDialogState();
}

class _BulkCostPricingDialogState extends State<BulkCostPricingDialog> {
  bool _csvMode = false;
  bool _saving = false;
  String? _error;
  final _csvCtrl = TextEditingController();
  final Map<String, TextEditingController> _rowCtrls = {};
  late final List<Map<String, dynamic>> _editableRows;
  late final Map<String, Map<String, dynamic>> _bySku;

  @override
  void initState() {
    super.initState();
    _bySku = {
      for (final row in widget.allCatalogRows)
        if ((row['sku_code']?.toString() ?? '').trim().isNotEmpty)
          row['sku_code'].toString().trim().toUpperCase(): row,
    };
    _editableRows = widget.catalogRows.take(50).toList();
    for (final row in _editableRows) {
      final id = row['item_id']?.toString() ?? '';
      final cost = (row['unit_cost_price'] as num?)?.toDouble() ?? 0.0;
      _rowCtrls[id] = TextEditingController(text: cost > 0 ? cost.toStringAsFixed(0) : '');
    }
  }

  @override
  void dispose() {
    _csvCtrl.dispose();
    for (final c in _rowCtrls.values) {
      c.dispose();
    }
    super.dispose();
  }

  List<Map<String, dynamic>> _buildPayloadPreserveRetail(
    Map<String, dynamic> cat,
    double costVal, {
    double? cashOverride,
  }) {
    final cash = cashOverride ?? ((cat['cash_and_carry_price'] as num?)?.toDouble() ?? 0.0);
    final p60 = (cat['easy_buy_60d_price'] as num?)?.toDouble();
    final p120 = (cat['easy_buy_120d_price'] as num?)?.toDouble();
    return [
      {
        'item_id': cat['item_id']?.toString(),
        'sku_code': cat['sku_code']?.toString(),
        'unit_cost_price': costVal,
        'cash_and_carry_price': cash,
        if (p60 != null && p60 > 0) 'easy_buy_60d_price': p60,
        if (p120 != null && p120 > 0) 'easy_buy_120d_price': p120,
      }
    ];
  }

  List<Map<String, dynamic>> _parseUpdates() {
    final updates = <Map<String, dynamic>>[];
    if (!_csvMode) {
      for (final row in _editableRows) {
        final id = row['item_id']?.toString() ?? '';
        final raw = _rowCtrls[id]?.text.trim() ?? '';
        if (raw.isEmpty) continue;
        final val = double.tryParse(raw.replaceAll(',', ''));
        if (val == null || val < 0) {
          throw FormatException('Invalid unit cost "$raw" for ${row['sku_code'] ?? row['item_name']}.');
        }
        final oldCost = (row['unit_cost_price'] as num?)?.toDouble() ?? 0.0;
        if ((val - oldCost).abs() > 0.001) {
          updates.addAll(_buildPayloadPreserveRetail(row, val));
        }
      }
      return updates;
    }

    final lines = _csvCtrl.text.split(RegExp(r'\r?\n'));
    for (var i = 0; i < lines.length; i++) {
      final line = lines[i].trim();
      if (line.isEmpty) continue;
      if (i == 0 && line.toLowerCase().contains('sku')) continue;
      final parts = line.split(',').map((p) => p.trim()).toList();
      if (parts.length < 2) {
        throw FormatException('Line ${i + 1}: expected "sku_code,unit_cost_price".');
      }
      final sku = parts[0].toUpperCase();
      final costVal = double.tryParse(parts[1]);
      if (costVal == null || costVal < 0) {
        throw FormatException('Line ${i + 1}: invalid cost price "${parts[1]}".');
      }
      double? cashOverride;
      if (parts.length >= 3 && parts[2].isNotEmpty) {
        cashOverride = double.tryParse(parts[2]);
        if (cashOverride == null || cashOverride < 0) {
          throw FormatException('Line ${i + 1}: invalid cash price "${parts[2]}".');
        }
      }
      final existing = _bySku[sku];
      if (existing != null) {
        updates.addAll(_buildPayloadPreserveRetail(existing, costVal, cashOverride: cashOverride));
      } else {
        updates.add({
          'sku_code': sku,
          'unit_cost_price': costVal,
          if (cashOverride != null) 'cash_and_carry_price': cashOverride,
        });
      }
    }
    return updates;
  }

  Future<void> _submit() async {
    List<Map<String, dynamic>> updates;
    try {
      updates = _parseUpdates();
    } on FormatException catch (e) {
      setState(() => _error = e.message);
      return;
    }
    if (updates.isEmpty) {
      setState(() => _error = 'Enter at least one changed unit cost price before submitting.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final res = await widget.api.bulkUpdatePrices(updates);
      final count = res['updated_count'] ?? updates.length;
      widget.onSaved('Updated unit costs for $count catalog SKU(s).');
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = AppErrorDetails.from(e).message;
        _saving = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = IcareSurfaceTokens.of(context);
    return AlertDialog(
      title: const Text('Bulk Update Asset Cost Prices'),
      content: SizedBox(
        width: 660,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  ChoiceChip(
                    label: Text('Inline Grid (Top ${_editableRows.length})'),
                    selected: !_csvMode,
                    onSelected: (_) => setState(() {
                      _csvMode = false;
                      _error = null;
                    }),
                  ),
                  ChoiceChip(
                    label: const Text('CSV Paste (Unlimited SKUs)'),
                    selected: _csvMode,
                    onSelected: (_) => setState(() {
                      _csvMode = true;
                      _error = null;
                    }),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              if (_error != null) ...[
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(color: tokens.dangerBg, borderRadius: BorderRadius.circular(8)),
                  child: Text(_error!, style: TextStyle(color: tokens.dangerText, fontSize: 12.5)),
                ),
                const SizedBox(height: 10),
              ],
              if (!_csvMode) ...[
                Text(
                  'Enter unit cost prices for filtered catalog items. Existing Cash & Easy-Buy selling prices are preserved automatically.',
                  style: TextStyle(fontSize: 12, color: tokens.textMuted),
                ),
                const SizedBox(height: 8),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 340),
                  child: ListView.separated(
                    shrinkWrap: true,
                    itemCount: _editableRows.length,
                    separatorBuilder: (_, __) => Divider(height: 8, color: tokens.borderSubtle),
                    itemBuilder: (_, idx) {
                      final row = _editableRows[idx];
                      final id = row['item_id']?.toString() ?? '';
                      return Row(
                        children: [
                          SizedBox(
                            width: 110,
                            child: Text(
                              row['sku_code']?.toString() ?? '',
                              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: tokens.textSecondary),
                            ),
                          ),
                          Expanded(
                            child: Text(
                              row['item_name']?.toString() ?? '',
                              style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: tokens.textPrimary),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          const SizedBox(width: 10),
                          SizedBox(
                            width: 135,
                            child: TextField(
                              controller: _rowCtrls[id],
                              keyboardType: const TextInputType.numberWithOptions(decimal: true),
                              decoration: const InputDecoration(
                                labelText: 'Unit Cost',
                                isDense: true,
                                border: OutlineInputBorder(),
                              ),
                            ),
                          ),
                        ],
                      );
                    },
                  ),
                ),
              ] else ...[
                Text(
                  'Paste lines formatted as: sku_code,unit_cost_price[,cash_and_carry_price]',
                  style: TextStyle(fontSize: 12, color: tokens.textMuted),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: _csvCtrl,
                  minLines: 7,
                  maxLines: 12,
                  decoration: const InputDecoration(
                    hintText: 'sku_code,unit_cost_price\nTV-001,185000\nFRG-002,240000',
                    border: OutlineInputBorder(),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: _saving ? null : () => Navigator.pop(context, false), child: const Text('Cancel')),
        ElevatedButton.icon(
          onPressed: _saving ? null : _submit,
          icon: const Icon(Icons.save_outlined, size: 17),
          label: Text(_saving ? 'Updating...' : 'Apply Cost Updates'),
        ),
      ],
    );
  }
}
