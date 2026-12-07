import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/errors/app_error_formatter.dart';
import '../../../../core/theme/icare_theme_tokens.dart';
import '../../../../core/utils/currency_formatter.dart';
import '../../../../core/widgets/icare_card.dart';
import '../../../../core/widgets/icare_skeleton_loader.dart';
import '../../../../core/widgets/icare_status_badge.dart';
import '../../../co/data/datasources/co_api_service.dart';
import '../../../procurement/data/datasources/procurement_api_service.dart';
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

  Future<void> _openCatalogDialog([Map<String, dynamic>? item]) async {
    final saved = await showDialog<bool>(
      context: context,
      builder: (_) => _CatalogItemDialog(
        existing: item,
        branches: widget.branches,
        categories: _categories,
        api: ref.read(procurementApiServiceProvider),
        onSaved: (msg) => widget.onFlash(msg),
      ),
    );
    if (saved == true) await _load();
  }

  Future<void> _openGrnDialog([Map<String, dynamic>? preselectedItem]) async {
    final saved = await showDialog<bool>(
      context: context,
      builder: (_) => _ReceiveStockDialog(
        branches: widget.branches,
        catalog: _catalog,
        initialItem: preselectedItem,
        api: ref.read(procurementApiServiceProvider),
        onSaved: (msg) => widget.onFlash(msg),
      ),
    );
    if (saved == true) await _load();
  }

  Future<void> _openBulkPricingDialog(List<Map<String, dynamic>> scopeRows) async {
    final saved = await showDialog<bool>(
      context: context,
      builder: (_) => _BulkCostPricingDialog(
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
            if (widget.canWrite) ...[
              OutlinedButton.icon(
                onPressed: all.isEmpty ? null : () => _openBulkPricingDialog(all),
                icon: const Icon(Icons.price_change_outlined, size: 17),
                label: const Text('Bulk Update Costs'),
              ),
              OutlinedButton.icon(
                onPressed: _catalog.isEmpty ? null : () => _openGrnDialog(),
                icon: const Icon(Icons.local_shipping_outlined, size: 17),
                label: const Text('Receive Stock (GRN)'),
              ),
              ElevatedButton.icon(
                onPressed: () => _openCatalogDialog(),
                icon: const Icon(Icons.add, size: 18),
                label: const Text('Add SKU'),
              ),
            ] else
              const IcareStatusBadge(label: 'Read-Only Catalog View', variant: IcareBadgeVariant.info, showDot: false),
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
                              TextButton(onPressed: () => _openCatalogDialog(it), child: const Text('Edit')),
                              TextButton(onPressed: () => _openGrnDialog(it), child: const Text('Restock')),
                              TextButton(onPressed: () => _toggleActive(it), child: Text(isActive ? 'Disable' : 'Enable')),
                            ],
                          )
                        : Text('View Only', style: TextStyle(color: tokens.textMuted, fontSize: 12)),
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

class _CatalogItemDialog extends StatefulWidget {
  final Map<String, dynamic>? existing;
  final List<Map<String, dynamic>> branches;
  final List<String> categories;
  final ProcurementApiService api;
  final void Function(String message) onSaved;

  const _CatalogItemDialog({
    required this.existing,
    required this.branches,
    required this.categories,
    required this.api,
    required this.onSaved,
  });

  @override
  State<_CatalogItemDialog> createState() => _CatalogItemDialogState();
}

class _CatalogItemDialogState extends State<_CatalogItemDialog> {
  late final TextEditingController _skuCtrl;
  late final TextEditingController _nameCtrl;
  late final TextEditingController _catCtrl;
  late final TextEditingController _supCtrl;
  late final TextEditingController _costCtrl;
  late final TextEditingController _cashCtrl;
  late final TextEditingController _p60Ctrl;
  late final TextEditingController _p120Ctrl;
  late final TextEditingController _initQtyCtrl;
  String? _initBranchId;
  bool _saving = false;
  String? _error;

  bool get _isEdit => widget.existing != null;

  @override
  void initState() {
    super.initState();
    final e = widget.existing ?? {};
    _skuCtrl = TextEditingController(text: e['sku_code']?.toString() ?? '');
    _nameCtrl = TextEditingController(text: e['item_name']?.toString() ?? '');
    _catCtrl = TextEditingController(text: e['category']?.toString() ?? (widget.categories.isNotEmpty ? widget.categories.first : 'ELECTRONICS'));
    _supCtrl = TextEditingController(text: e['supplier_name']?.toString() ?? '');
    _costCtrl = TextEditingController(text: ((e['unit_cost_price'] as num?)?.toDouble() ?? 0.0).toStringAsFixed(0));
    _cashCtrl = TextEditingController(text: ((e['cash_and_carry_price'] as num?)?.toDouble() ?? 0.0).toStringAsFixed(0));
    _p60Ctrl = TextEditingController(text: ((e['easy_buy_60d_price'] as num?)?.toDouble() ?? 0.0).toStringAsFixed(0));
    _p120Ctrl = TextEditingController(text: ((e['easy_buy_120d_price'] as num?)?.toDouble() ?? 0.0).toStringAsFixed(0));
    _initQtyCtrl = TextEditingController(text: '0');
    if (widget.branches.isNotEmpty) {
      _initBranchId = widget.branches.first['branch_id']?.toString();
    }
  }

  @override
  void dispose() {
    for (final c in [_skuCtrl, _nameCtrl, _catCtrl, _supCtrl, _costCtrl, _cashCtrl, _p60Ctrl, _p120Ctrl, _initQtyCtrl]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _submit() async {
    final name = _nameCtrl.text.trim();
    final cat = _catCtrl.text.trim();
    if (name.isEmpty || cat.isEmpty) {
      setState(() => _error = 'Item name and category are required.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    final cash = double.tryParse(_cashCtrl.text.trim()) ?? 0.0;
    final cost = double.tryParse(_costCtrl.text.trim()) ?? 0.0;
    final p60 = double.tryParse(_p60Ctrl.text.trim());
    final p120 = double.tryParse(_p120Ctrl.text.trim());
    final initQty = int.tryParse(_initQtyCtrl.text.trim()) ?? 0;

    try {
      await widget.api.upsertCatalogItem({
        if (_isEdit) 'item_id': widget.existing!['item_id']?.toString(),
        if (_skuCtrl.text.trim().isNotEmpty) 'sku_code': _skuCtrl.text.trim().toUpperCase(),
        'category': cat,
        'item_name': name,
        'supplier_name': _supCtrl.text.trim().isNotEmpty ? _supCtrl.text.trim() : null,
        'unit_cost_price': cost,
        'cash_and_carry_price': cash,
        if (p60 != null && p60 > 0) 'easy_buy_60d_price': p60,
        if (p120 != null && p120 > 0) 'easy_buy_120d_price': p120,
        if (!_isEdit && initQty > 0 && _initBranchId != null) 'initial_branch_id': _initBranchId,
        if (!_isEdit && initQty > 0) 'initial_quantity': initQty,
      });
      widget.onSaved(_isEdit ? 'Updated "$name".' : 'Added "$name" to Asset Catalog.');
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
      title: Text(_isEdit ? 'Edit Catalog Item & Pricing' : 'Add New Catalog Item'),
      content: SizedBox(
        width: 520,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (_error != null) ...[
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(color: tokens.dangerBg, borderRadius: BorderRadius.circular(8)),
                  child: Text(_error!, style: TextStyle(color: tokens.dangerText, fontSize: 12.5)),
                ),
                const SizedBox(height: 10),
              ],
              Row(
                children: [
                  Expanded(child: TextField(controller: _skuCtrl, decoration: const InputDecoration(labelText: 'SKU Code (Optional auto)', border: OutlineInputBorder()))),
                  const SizedBox(width: 10),
                  Expanded(child: TextField(controller: _catCtrl, decoration: const InputDecoration(labelText: 'Category', border: OutlineInputBorder()))),
                ],
              ),
              const SizedBox(height: 10),
              TextField(controller: _nameCtrl, decoration: const InputDecoration(labelText: 'Item Name', border: OutlineInputBorder())),
              const SizedBox(height: 10),
              TextField(controller: _supCtrl, decoration: const InputDecoration(labelText: 'Supplier Name', border: OutlineInputBorder())),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(child: TextField(controller: _costCtrl, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Unit Cost (₦)', border: OutlineInputBorder()))),
                  const SizedBox(width: 10),
                  Expanded(child: TextField(controller: _cashCtrl, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Cash & Carry Price (₦)', border: OutlineInputBorder()))),
                ],
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(child: TextField(controller: _p60Ctrl, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: '60-Day / 12W Price (₦)', border: OutlineInputBorder()))),
                  const SizedBox(width: 10),
                  Expanded(child: TextField(controller: _p120Ctrl, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: '120-Day / 24W Price (₦)', border: OutlineInputBorder()))),
                ],
              ),
              if (!_isEdit && widget.branches.isNotEmpty) ...[
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: DropdownButtonFormField<String>(
                        value: _initBranchId,
                        decoration: const InputDecoration(labelText: 'Initial Stock Branch', border: OutlineInputBorder()),
                        items: widget.branches.map((b) => DropdownMenuItem(value: b['branch_id'].toString(), child: Text(b['name'].toString()))).toList(),
                        onChanged: (v) => setState(() => _initBranchId = v),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(child: TextField(controller: _initQtyCtrl, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Initial Qty', border: OutlineInputBorder()))),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: _saving ? null : () => Navigator.pop(context, false), child: const Text('Cancel')),
        ElevatedButton(
          onPressed: _saving ? null : _submit,
          child: Text(_saving ? 'Saving...' : 'Save Item'),
        ),
      ],
    );
  }
}

class _ReceiveStockDialog extends StatefulWidget {
  final List<Map<String, dynamic>> branches;
  final List<Map<String, dynamic>> catalog;
  final Map<String, dynamic>? initialItem;
  final ProcurementApiService api;
  final void Function(String message) onSaved;

  const _ReceiveStockDialog({
    required this.branches,
    required this.catalog,
    this.initialItem,
    required this.api,
    required this.onSaved,
  });

  @override
  State<_ReceiveStockDialog> createState() => _ReceiveStockDialogState();
}

class _ReceiveStockDialogState extends State<_ReceiveStockDialog> {
  String? _branchId;
  String? _itemId;
  final _qtyCtrl = TextEditingController(text: '1');
  final _costCtrl = TextEditingController();
  final _supCtrl = TextEditingController();
  final _refCtrl = TextEditingController();
  final _remarksCtrl = TextEditingController();
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    if (widget.branches.isNotEmpty) _branchId = widget.branches.first['branch_id']?.toString();
    final firstItem = widget.initialItem ?? (widget.catalog.isNotEmpty ? widget.catalog.first : null);
    if (firstItem != null) {
      _itemId = firstItem['item_id']?.toString();
      _costCtrl.text = ((firstItem['unit_cost_price'] as num?)?.toDouble() ?? 0).toStringAsFixed(0);
      _supCtrl.text = firstItem['supplier_name']?.toString() ?? '';
    }
  }

  @override
  void dispose() {
    for (final c in [_qtyCtrl, _costCtrl, _supCtrl, _refCtrl, _remarksCtrl]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _submit() async {
    final qty = int.tryParse(_qtyCtrl.text.trim()) ?? 0;
    if (_branchId == null || _itemId == null || qty <= 0) {
      setState(() => _error = 'Please choose a branch, catalog item, and quantity greater than 0.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    final cost = double.tryParse(_costCtrl.text.trim());
    try {
      final res = await widget.api.receiveStockBatch({
        'branch_id': _branchId,
        'supplier_name': _supCtrl.text.trim(),
        'reference_code': _refCtrl.text.trim(),
        'remarks': _remarksCtrl.text.trim(),
        'items': [
          {
            'item_id': _itemId,
            'quantity_received': qty,
            if (cost != null && cost >= 0) 'unit_cost_price': cost,
          },
        ],
      });
      widget.onSaved('Received ${res['total_units_received'] ?? qty} units at ${res['branch_name'] ?? 'branch'}.');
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
      title: const Text('Receive Supplier Stock (GRN)'),
      content: SizedBox(
        width: 480,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (_error != null) ...[
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(color: tokens.dangerBg, borderRadius: BorderRadius.circular(8)),
                  child: Text(_error!, style: TextStyle(color: tokens.dangerText, fontSize: 12.5)),
                ),
                const SizedBox(height: 10),
              ],
              DropdownButtonFormField<String>(
                value: _branchId,
                decoration: const InputDecoration(labelText: 'Destination Branch', border: OutlineInputBorder()),
                items: widget.branches.map((b) => DropdownMenuItem(value: b['branch_id'].toString(), child: Text(b['name'].toString()))).toList(),
                onChanged: (v) => setState(() => _branchId = v),
              ),
              const SizedBox(height: 10),
              DropdownButtonFormField<String>(
                value: _itemId,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'Catalog Item', border: OutlineInputBorder()),
                items: widget.catalog
                    .map((it) => DropdownMenuItem(
                          value: it['item_id'].toString(),
                          child: Text('${it['item_name']} (${it['sku_code']})', overflow: TextOverflow.ellipsis),
                        ))
                    .toList(),
                onChanged: (v) {
                  setState(() => _itemId = v);
                  final match = widget.catalog.cast<Map<String, dynamic>?>().firstWhere(
                    (it) => it?['item_id']?.toString() == v,
                    orElse: () => null,
                  );
                  if (match != null) {
                    _costCtrl.text = ((match['unit_cost_price'] as num?)?.toDouble() ?? 0).toStringAsFixed(0);
                    _supCtrl.text = match['supplier_name']?.toString() ?? '';
                  }
                },
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(child: TextField(controller: _qtyCtrl, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Quantity Received', border: OutlineInputBorder()))),
                  const SizedBox(width: 10),
                  Expanded(child: TextField(controller: _costCtrl, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Unit Cost (₦)', border: OutlineInputBorder()))),
                ],
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(child: TextField(controller: _supCtrl, decoration: const InputDecoration(labelText: 'Supplier', border: OutlineInputBorder()))),
                  const SizedBox(width: 10),
                  Expanded(child: TextField(controller: _refCtrl, decoration: const InputDecoration(labelText: 'GRN Reference', border: OutlineInputBorder()))),
                ],
              ),
              const SizedBox(height: 10),
              TextField(controller: _remarksCtrl, decoration: const InputDecoration(labelText: 'Remarks', border: OutlineInputBorder())),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: _saving ? null : () => Navigator.pop(context, false), child: const Text('Cancel')),
        ElevatedButton(onPressed: _saving ? null : _submit, child: Text(_saving ? 'Posting...' : 'Receive Stock')),
      ],
    );
  }
}

// =============================================================================
// TAB 3: INVENTORY (BRANCH STOCK MATRIX, ADJUSTMENTS, TRANSFERS, WRITE-OFFS)
// =============================================================================
class ScInventoryTab extends ConsumerStatefulWidget {
  final bool canWrite;
  final List<Map<String, dynamic>> branches;
  final void Function(String message, {bool isError}) onFlash;

  const ScInventoryTab({
    super.key,
    required this.canWrite,
    required this.branches,
    required this.onFlash,
  });

  @override
  ConsumerState<ScInventoryTab> createState() => _ScInventoryTabState();
}

class _ScInventoryTabState extends ConsumerState<ScInventoryTab> {
  final _searchCtrl = TextEditingController();
  String _selectedBranchId = 'ALL';
  String _categoryFilter = 'ALL';
  bool _inStockOnly = false;
  bool _loading = true;
  String? _error;
  int _page = 0;
  static const int _pageSize = 35;

  Map<String, dynamic> _overview = {};
  Map<String, dynamic> _matrix = {};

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
      final results = await Future.wait([
        api.getOverview(branchId: _selectedBranchId == 'ALL' ? null : _selectedBranchId),
        api.getStockMatrix(
          category: _categoryFilter == 'ALL' ? null : _categoryFilter,
          search: _searchCtrl.text.trim(),
          inStockOnly: _inStockOnly,
        ),
      ]);
      if (!mounted) return;
      setState(() {
        _overview = results[0];
        _matrix = results[1];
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

  Future<void> _openAdjustDialog(Map<String, dynamic> skuRow, {String? presetBranchId}) async {
    final targetBranchId = presetBranchId ?? (_selectedBranchId != 'ALL' ? _selectedBranchId : (widget.branches.isNotEmpty ? widget.branches.first['branch_id'].toString() : ''));
    if (targetBranchId.isEmpty) return;

    final deltaCtrl = TextEditingController(text: '0');
    final reorderCtrl = TextEditingController(text: (skuRow['reorder_level'] ?? 0).toString());
    final remarksCtrl = TextEditingController();

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Adjust Stock · ${skuRow['item_name']}'),
        content: SizedBox(
          width: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: deltaCtrl,
                keyboardType: const TextInputType.numberWithOptions(signed: true),
                decoration: const InputDecoration(
                  labelText: 'Quantity Adjustment (+/-)',
                  helperText: 'Use positive numbers to add or negative to reduce.',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: reorderCtrl,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(labelText: 'Reorder Alert Level', border: OutlineInputBorder()),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: remarksCtrl,
                decoration: const InputDecoration(labelText: 'Audit Reason / Note', border: OutlineInputBorder()),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          ElevatedButton(
            onPressed: () async {
              final delta = int.tryParse(deltaCtrl.text.trim()) ?? 0;
              final reorder = int.tryParse(reorderCtrl.text.trim()) ?? 0;
              try {
                if (delta != 0) {
                  await ref.read(coApiServiceProvider).adjustBranchAssetInventory({
                    'branch_id': targetBranchId,
                    'item_id': skuRow['item_id'],
                    'quantity_delta': delta,
                    'remarks': remarksCtrl.text.trim().isNotEmpty ? remarksCtrl.text.trim() : 'System Control adjustment',
                  });
                }
                await ref.read(systemAdminApiServiceProvider).setReorderLevel(
                  branchId: targetBranchId,
                  itemId: skuRow['item_id'].toString(),
                  reorderLevel: reorder,
                );
                if (ctx.mounted) Navigator.pop(ctx, true);
              } catch (e) {
                widget.onFlash(AppErrorDetails.from(e).message, isError: true);
              }
            },
            child: const Text('Apply'),
          ),
        ],
      ),
    );
    deltaCtrl.dispose();
    reorderCtrl.dispose();
    remarksCtrl.dispose();
    if (ok == true) {
      widget.onFlash('Updated stock configuration for "${skuRow['item_name']}".');
      await _load();
    }
  }

  Future<void> _openTransferOrWriteOff({required bool isTransfer}) async {
    final rows = (_matrix['rows'] as List<dynamic>? ?? const []).whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
    if (widget.branches.isEmpty || rows.isEmpty) return;

    String fromBranchId = _selectedBranchId != 'ALL' ? _selectedBranchId : widget.branches.first['branch_id'].toString();
    String toBranchId = widget.branches.length > 1 ? widget.branches[1]['branch_id'].toString() : fromBranchId;
    String itemId = rows.first['item_id'].toString();
    final qtyCtrl = TextEditingController(text: '1');
    final reasonCtrl = TextEditingController();
    final refCtrl = TextEditingController();
    String? err;
    bool busy = false;

    final done = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          title: Text(isTransfer ? 'Transfer Stock Between Branches' : 'Write Off Damaged or Lost Stock'),
          content: SizedBox(
            width: 460,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (err != null) ...[
                  Text(err!, style: const TextStyle(color: Colors.red, fontSize: 12.5)),
                  const SizedBox(height: 8),
                ],
                DropdownButtonFormField<String>(
                  value: fromBranchId,
                  decoration: InputDecoration(labelText: isTransfer ? 'From Branch' : 'Branch', border: const OutlineInputBorder()),
                  items: widget.branches.map((b) => DropdownMenuItem(value: b['branch_id'].toString(), child: Text(b['name'].toString()))).toList(),
                  onChanged: (v) => setS(() => fromBranchId = v ?? fromBranchId),
                ),
                if (isTransfer) ...[
                  const SizedBox(height: 10),
                  DropdownButtonFormField<String>(
                    value: toBranchId,
                    decoration: const InputDecoration(labelText: 'To Branch', border: OutlineInputBorder()),
                    items: widget.branches.map((b) => DropdownMenuItem(value: b['branch_id'].toString(), child: Text(b['name'].toString()))).toList(),
                    onChanged: (v) => setS(() => toBranchId = v ?? toBranchId),
                  ),
                ],
                const SizedBox(height: 10),
                DropdownButtonFormField<String>(
                  value: itemId,
                  isExpanded: true,
                  decoration: const InputDecoration(labelText: 'Asset Item', border: OutlineInputBorder()),
                  items: rows.map((r) => DropdownMenuItem(value: r['item_id'].toString(), child: Text('${r['item_name']} (${r['sku_code']})', overflow: TextOverflow.ellipsis))).toList(),
                  onChanged: (v) => setS(() => itemId = v ?? itemId),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(child: TextField(controller: qtyCtrl, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Quantity', border: OutlineInputBorder()))),
                    const SizedBox(width: 10),
                    Expanded(child: TextField(controller: refCtrl, decoration: const InputDecoration(labelText: 'Reference Code', border: OutlineInputBorder()))),
                  ],
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: reasonCtrl,
                  decoration: InputDecoration(labelText: isTransfer ? 'Transfer Note' : 'Write-Off Reason (Required)', border: const OutlineInputBorder()),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: busy ? null : () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            ElevatedButton(
              onPressed: busy
                  ? null
                  : () async {
                      final qty = int.tryParse(qtyCtrl.text.trim()) ?? 0;
                      if (qty <= 0) {
                        setS(() => err = 'Quantity must be greater than zero.');
                        return;
                      }
                      if (!isTransfer && reasonCtrl.text.trim().length < 2) {
                        setS(() => err = 'A write-off reason is required.');
                        return;
                      }
                      setS(() => busy = true);
                      try {
                        final api = ref.read(procurementApiServiceProvider);
                        if (isTransfer) {
                          await api.transferStock({
                            'from_branch_id': fromBranchId,
                            'to_branch_id': toBranchId,
                            'item_id': itemId,
                            'quantity': qty,
                            'reference_code': refCtrl.text.trim(),
                            'remarks': reasonCtrl.text.trim(),
                          });
                        } else {
                          await api.recordWriteOff({
                            'branch_id': fromBranchId,
                            'item_id': itemId,
                            'quantity': qty,
                            'reason': reasonCtrl.text.trim(),
                            'reference_code': refCtrl.text.trim(),
                          });
                        }
                        if (ctx.mounted) Navigator.pop(ctx, true);
                      } catch (e) {
                        setS(() {
                          err = AppErrorDetails.from(e).message;
                          busy = false;
                        });
                      }
                    },
              child: Text(busy ? 'Processing...' : (isTransfer ? 'Transfer' : 'Write Off')),
            ),
          ],
        ),
      ),
    );
    qtyCtrl.dispose();
    reasonCtrl.dispose();
    refCtrl.dispose();
    if (done == true) {
      widget.onFlash(isTransfer ? 'Stock transferred cleanly between branches.' : 'Stock write-off recorded.');
      await _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = IcareSurfaceTokens.of(context);
    ref.listen<int>(systemControlRefreshSignalProvider, (p, n) {
      if (n != p) _load();
    });

    final matrixRows = (_matrix['rows'] as List<dynamic>? ?? const []).whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
    final matrixBranches = (_matrix['branches'] as List<dynamic>? ?? const []).whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
    final movements = (_overview['recent_movements'] as List<dynamic>? ?? const []).whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
    final catalogCats = (_overview['catalog_items'] as List<dynamic>? ?? const [])
        .whereType<Map>()
        .map((e) => e['category']?.toString() ?? '')
        .where((c) => c.isNotEmpty)
        .toSet()
        .toList()
      ..sort();

    final maxPage = matrixRows.isEmpty ? 0 : ((matrixRows.length - 1) ~/ _pageSize);
    final safePage = _page.clamp(0, maxPage);
    final offset = safePage * _pageSize;
    final pageRows = matrixRows.skip(offset).take(_pageSize).toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ScToolbar(
          searchController: _searchCtrl,
          searchHint: 'Search SKU or item name...',
          onSearchSubmitted: () {
            setState(() => _page = 0);
            _load();
          },
          filters: [
            ScFilterDropdown<String>(
              label: 'Branch View',
              value: _selectedBranchId,
              items: [
                const DropdownMenuItem(value: 'ALL', child: Text('All Branches Matrix')),
                ...widget.branches.map((b) => DropdownMenuItem(value: b['branch_id'].toString(), child: Text(b['name'].toString()))),
              ],
              onChanged: (v) {
                setState(() {
                  _selectedBranchId = v ?? 'ALL';
                  _page = 0;
                });
                _load();
              },
            ),
            ScFilterDropdown<String>(
              label: 'Category',
              value: _categoryFilter,
              items: [
                const DropdownMenuItem(value: 'ALL', child: Text('All Categories')),
                ...catalogCats.map((c) => DropdownMenuItem(value: c, child: Text(c))),
              ],
              onChanged: (v) {
                setState(() {
                  _categoryFilter = v ?? 'ALL';
                  _page = 0;
                });
                _load();
              },
            ),
            FilterChip(
              label: const Text('In Stock Only', style: TextStyle(fontSize: 12.5)),
              selected: _inStockOnly,
              onSelected: (v) {
                setState(() {
                  _inStockOnly = v;
                  _page = 0;
                });
                _load();
              },
            ),
          ],
          actions: [
            if (widget.canWrite) ...[
              OutlinedButton.icon(
                onPressed: () => _openTransferOrWriteOff(isTransfer: false),
                icon: const Icon(Icons.remove_circle_outline, size: 17),
                label: const Text('Write Off'),
              ),
              ElevatedButton.icon(
                onPressed: () => _openTransferOrWriteOff(isTransfer: true),
                icon: const Icon(Icons.swap_horiz, size: 18),
                label: const Text('Transfer Stock'),
              ),
            ] else
              const IcareStatusBadge(label: 'Read-Only Inventory View', variant: IcareBadgeVariant.info, showDot: false),
          ],
        ),
        const SizedBox(height: 12),
        if (_loading)
          const IcareDashboardSkeleton()
        else if (_error != null)
          ScEmptyState(icon: Icons.error_outline, title: 'Unable to Load Inventory', subtitle: _error!)
        else if (pageRows.isEmpty)
          const ScEmptyState(icon: Icons.inventory_2_outlined, title: 'No Matching Inventory Records', subtitle: 'Try clearing filters or selecting another branch.')
        else
          ScTableCard(
            columns: [
              const DataColumn(label: Text('SKU')),
              const DataColumn(label: Text('Item Name')),
              const DataColumn(label: Text('Category')),
              if (_selectedBranchId == 'ALL')
                ...matrixBranches.map((mb) => DataColumn(label: Text(mb['code']?.toString().isNotEmpty == true ? mb['code'].toString() : mb['name'].toString())))
              else ...const [
                DataColumn(label: Text('On Hand')),
                DataColumn(label: Text('Reserved')),
                DataColumn(label: Text('Available')),
              ],
              const DataColumn(label: Text('Total Stock')),
              const DataColumn(label: Text('Action')),
            ],
            rows: pageRows.map((row) {
              final branchCounts = (row['branch_counts'] as Map?)?.map((k, v) => MapEntry(k.toString(), Map<String, dynamic>.from(v as Map))) ?? {};
              final selStats = _selectedBranchId != 'ALL' ? (branchCounts[_selectedBranchId] ?? {}) : {};
              final oh = (selStats['on_hand'] as num?)?.toInt() ?? 0;
              final rsv = (selStats['reserved'] as num?)?.toInt() ?? 0;
              final avail = (selStats['available'] as num?)?.toInt() ?? 0;
              final totalAvail = (row['total_available'] as num?)?.toInt() ?? 0;

              return DataRow(
                cells: [
                  DataCell(Text(row['sku_code']?.toString() ?? '', style: TextStyle(color: tokens.textSecondary, fontSize: 12))),
                  DataCell(Text(row['item_name']?.toString() ?? '', style: TextStyle(fontWeight: FontWeight.w700, color: tokens.textPrimary))),
                  DataCell(Text(row['category']?.toString() ?? '', style: TextStyle(color: tokens.textSecondary, fontSize: 12.5))),
                  if (_selectedBranchId == 'ALL')
                    ...matrixBranches.map((mb) {
                      final bid = mb['branch_id'].toString();
                      final bAvail = (branchCounts[bid]?['available'] as num?)?.toInt() ?? 0;
                      return DataCell(
                        InkWell(
                          onTap: widget.canWrite ? () => _openAdjustDialog(row, presetBranchId: bid) : null,
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                            decoration: BoxDecoration(
                              color: bAvail > 0 ? tokens.successBg : tokens.surfaceSubtle,
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              '$bAvail',
                              style: TextStyle(
                                fontWeight: FontWeight.w700,
                                color: bAvail > 0 ? tokens.successText : tokens.textMuted,
                              ),
                            ),
                          ),
                        ),
                      );
                    })
                  else ...[
                    DataCell(Text('$oh', style: TextStyle(color: tokens.textPrimary))),
                    DataCell(Text('$rsv', style: TextStyle(color: rsv > 0 ? tokens.warningText : tokens.textMuted))),
                    DataCell(Text('$avail', style: TextStyle(fontWeight: FontWeight.w700, color: avail > 0 ? tokens.successText : tokens.textMuted))),
                  ],
                  DataCell(Text('$totalAvail', style: TextStyle(fontWeight: FontWeight.w800, color: tokens.brandPrimary))),
                  DataCell(
                    widget.canWrite
                        ? TextButton(
                            onPressed: () => _openAdjustDialog(row),
                            child: const Text('Adjust'),
                          )
                        : Text('View Only', style: TextStyle(color: tokens.textMuted, fontSize: 12)),
                  ),
                ],
              );
            }).toList(),
            footer: ScPagerBar(
              offset: offset,
              limit: _pageSize,
              total: matrixRows.length,
              currentCount: pageRows.length,
              onPrevious: () => setState(() => _page = (safePage - 1).clamp(0, maxPage)),
              onNext: () => setState(() => _page = (safePage + 1).clamp(0, maxPage)),
            ),
          ),
        if (movements.isNotEmpty) ...[
          const SizedBox(height: 16),
          IcareCard(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Recent Stock Movements', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w800, color: tokens.textPrimary)),
                const SizedBox(height: 10),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: DataTable(
                    headingRowColor: WidgetStateProperty.all(tokens.surfaceSubtle),
                    dataRowMinHeight: 40,
                    dataRowMaxHeight: 48,
                    columns: const [
                      DataColumn(label: Text('Type')),
                      DataColumn(label: Text('Item')),
                      DataColumn(label: Text('Branch')),
                      DataColumn(label: Text('Delta')),
                      DataColumn(label: Text('Balance After')),
                      DataColumn(label: Text('Actor')),
                      DataColumn(label: Text('Remarks')),
                    ],
                    rows: movements.take(15).map((m) {
                      final delta = (m['quantity_delta'] as num?)?.toInt() ?? 0;
                      return DataRow(
                        cells: [
                          DataCell(IcareStatusBadge.fromStatus(m['movement_type']?.toString() ?? '')),
                          DataCell(Text(m['item_name']?.toString() ?? '', style: TextStyle(color: tokens.textPrimary, fontWeight: FontWeight.w600))),
                          DataCell(Text(m['branch_name']?.toString() ?? '', style: TextStyle(color: tokens.textSecondary))),
                          DataCell(Text('${delta >= 0 ? '+' : ''}$delta', style: TextStyle(fontWeight: FontWeight.w700, color: delta >= 0 ? tokens.successText : tokens.dangerText))),
                          DataCell(Text('${m['balance_after'] ?? 0}', style: TextStyle(color: tokens.textPrimary))),
                          DataCell(Text(m['performed_by']?.toString() ?? '', style: TextStyle(color: tokens.textSecondary, fontSize: 12))),
                          DataCell(Text(m['remarks']?.toString() ?? '', style: TextStyle(color: tokens.textMuted, fontSize: 12))),
                        ],
                      );
                    }).toList(),
                  ),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}

class _BulkCostPricingDialog extends StatefulWidget {
  final List<Map<String, dynamic>> catalogRows;
  final List<Map<String, dynamic>> allCatalogRows;
  final ProcurementApiService api;
  final void Function(String message) onSaved;

  const _BulkCostPricingDialog({
    required this.catalogRows,
    required this.allCatalogRows,
    required this.api,
    required this.onSaved,
  });

  @override
  State<_BulkCostPricingDialog> createState() => _BulkCostPricingDialogState();
}

class _BulkCostPricingDialogState extends State<_BulkCostPricingDialog> {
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
