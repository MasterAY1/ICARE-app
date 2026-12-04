import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/errors/app_error_formatter.dart';
import '../../../../core/theme/icare_theme_tokens.dart';
import '../../../../core/utils/currency_formatter.dart';
import '../../../../core/widgets/icare_card.dart';
import '../../../../core/widgets/icare_skeleton_loader.dart';
import '../../../../core/widgets/icare_status_badge.dart';
import '../../data/datasources/system_admin_api_service.dart';
import 'system_control_common.dart';

class ScProductsTab extends ConsumerStatefulWidget {
  final bool isSuperAdmin;
  final void Function(String message, {bool isError}) onFlash;

  const ScProductsTab({
    super.key,
    required this.isSuperAdmin,
    required this.onFlash,
  });

  @override
  ConsumerState<ScProductsTab> createState() => _ScProductsTabState();
}

class _ScProductsTabState extends ConsumerState<ScProductsTab> {
  final _searchCtrl = TextEditingController();
  String _categoryFilter = 'ALL';
  bool _showArchived = false;
  bool _isLoading = true;
  String? _loadError;
  List<Map<String, dynamic>> _products = [];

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
      _isLoading = true;
      _loadError = null;
    });
    try {
      final api = ref.read(systemAdminApiServiceProvider);
      final items = await api.listProducts(includeDeleted: widget.isSuperAdmin && _showArchived);
      if (!mounted) return;
      setState(() {
        _products = items;
        _isLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loadError = AppErrorDetails.from(e).message;
        _isLoading = false;
      });
    }
  }

  List<Map<String, dynamic>> get _filteredProducts {
    final q = _searchCtrl.text.trim().toLowerCase();
    return _products.where((p) {
      final cat = (p['product_category']?.toString() ?? 'Finance').toUpperCase();
      if (_categoryFilter != 'ALL' && cat != _categoryFilter) return false;
      if (q.isNotEmpty) {
        final name = (p['name']?.toString() ?? '').toLowerCase();
        final cycle = (p['freq']?.toString() ?? p['repayment_cycle']?.toString() ?? '').toLowerCase();
        if (!name.contains(q) && !cycle.contains(q)) return false;
      }
      return true;
    }).toList();
  }

  Future<void> _toggleActive(Map<String, dynamic> product) async {
    final pid = product['product_id']?.toString() ?? '';
    final cur = product['is_active'] == true;
    try {
      final api = ref.read(systemAdminApiServiceProvider);
      final res = await api.updateProduct(pid, {'is_active': !cur});
      widget.onFlash(res['message']?.toString() ?? 'Product status updated.');
      await _load();
    } catch (e) {
      widget.onFlash(AppErrorDetails.from(e).message, isError: true);
    }
  }

  Future<void> _archiveOrRestore(Map<String, dynamic> product, bool restore) async {
    final pid = product['product_id']?.toString() ?? '';
    final name = product['name']?.toString() ?? 'Product';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(restore ? 'Restore Product' : 'Archive Product'),
        content: Text(
          restore
              ? 'Restore "$name" so it can be activated and assigned again?'
              : 'Archive "$name"? This keeps existing loan history intact and removes it from active origination.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          ElevatedButton(onPressed: () => Navigator.pop(ctx, true), child: Text(restore ? 'Restore' : 'Archive')),
        ],
      ),
    );
    if (confirmed != true) return;

    try {
      final api = ref.read(systemAdminApiServiceProvider);
      if (restore) {
        await api.restoreProduct(pid);
        widget.onFlash('Restored product "$name".');
      } else {
        await api.deleteProduct(pid);
        widget.onFlash('Archived product "$name".');
      }
      await _load();
    } catch (e) {
      widget.onFlash(AppErrorDetails.from(e).message, isError: true);
    }
  }

  Future<void> _openEditor([Map<String, dynamic>? existing]) async {
    final result = await showDialog<bool>(
      context: context,
      builder: (ctx) => _ProductEditorDialog(
        existing: existing,
        api: ref.read(systemAdminApiServiceProvider),
        onSaved: (msg) => widget.onFlash(msg),
      ),
    );
    if (result == true) {
      await _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = IcareSurfaceTokens.of(context);
    ref.listen<int>(systemControlRefreshSignalProvider, (prev, next) {
      if (next != prev) _load();
    });

    final rows = _filteredProducts;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        IcareCard(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          topAccentColor: tokens.brandPrimary,
          child: Row(
            children: [
              Icon(Icons.info_outline, size: 18, color: tokens.brandPrimary),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Interest Rate equals Markup plus Contingency. Updates apply automatically to new loan applications while active running loans keep their contracted rate.',
                  style: TextStyle(color: tokens.textSecondary, fontSize: 12.5, fontWeight: FontWeight.w500),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        ScToolbar(
          searchController: _searchCtrl,
          searchHint: 'Search product name or cycle...',
          onSearchChanged: (_) => setState(() {}),
          filters: [
            ScFilterDropdown<String>(
              label: 'Category',
              value: _categoryFilter,
              items: const [
                DropdownMenuItem(value: 'ALL', child: Text('All Categories')),
                DropdownMenuItem(value: 'FINANCE', child: Text('Finance Loans')),
                DropdownMenuItem(value: 'ASSET', child: Text('Asset Loans')),
              ],
              onChanged: (v) => setState(() => _categoryFilter = v ?? 'ALL'),
            ),
            if (widget.isSuperAdmin)
              FilterChip(
                label: const Text('Show Archived', style: TextStyle(fontSize: 12.5)),
                selected: _showArchived,
                onSelected: (v) {
                  setState(() => _showArchived = v);
                  _load();
                },
              ),
          ],
          actions: [
            ElevatedButton.icon(
              onPressed: () => _openEditor(),
              icon: const Icon(Icons.add, size: 18),
              label: const Text('New Product'),
            ),
          ],
        ),
        const SizedBox(height: 12),
        if (_isLoading)
          const IcareDashboardSkeleton()
        else if (_loadError != null)
          ScEmptyState(icon: Icons.error_outline, title: 'Unable to Load Products', subtitle: _loadError!)
        else if (rows.isEmpty)
          const ScEmptyState(
            icon: Icons.percent_outlined,
            title: 'No Matching Products Found',
            subtitle: 'Adjust your search or create a new loan product.',
          )
        else
          ScTableCard(
            columns: const [
              DataColumn(label: Text('Product Name')),
              DataColumn(label: Text('Category')),
              DataColumn(label: Text('Cycle & Term')),
              DataColumn(label: Text('Markup')),
              DataColumn(label: Text('Contingency')),
              DataColumn(label: Text('Total Rate')),
              DataColumn(label: Text('Rounding')),
              DataColumn(label: Text('Loans')),
              DataColumn(label: Text('Status')),
              DataColumn(label: Text('Actions')),
            ],
            rows: rows.map((p) {
              final name = p['name']?.toString() ?? '';
              final category = p['product_category']?.toString() ?? 'Finance';
              final freq = p['freq']?.toString() ?? p['repayment_cycle']?.toString() ?? '';
              final inst = (p['installments'] ?? p['max_term'] ?? 1).toString();
              final markup = (p['markup_rate'] as num?)?.toDouble() ?? 0.0;
              final cont = (p['contingency_rate'] as num?)?.toDouble() ?? 0.0;
              final total = (p['interest_rate'] as num?)?.toDouble() ?? 0.0;
              final round = (p['rounding_rule'] as num?)?.toInt() ?? 50;
              final activeLoans = (p['active_loans_count'] as num?)?.toInt() ?? 0;
              final linkedLoans = (p['linked_loans_count'] as num?)?.toInt() ?? 0;
              final isActive = p['is_active'] == true;
              final isDeleted = p['is_deleted'] == true;
              final isOneTime = p['is_one_time'] == true;

              return DataRow(
                cells: [
                  DataCell(
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(name, style: TextStyle(fontWeight: FontWeight.w700, color: tokens.textPrimary)),
                        if (isOneTime) ...[
                          const SizedBox(width: 6),
                          const IcareStatusBadge(label: 'One-Time', variant: IcareBadgeVariant.info, showDot: false),
                        ],
                      ],
                    ),
                  ),
                  DataCell(Text(category, style: TextStyle(color: tokens.textSecondary))),
                  DataCell(Text(isOneTime ? 'One-Time (1)' : '$freq · $inst', style: TextStyle(color: tokens.textPrimary))),
                  DataCell(Text('${markup.toStringAsFixed(markup % 1 == 0 ? 0 : 2)}%', style: TextStyle(color: tokens.textPrimary, fontWeight: FontWeight.w600))),
                  DataCell(Text('${cont.toStringAsFixed(cont % 1 == 0 ? 0 : 2)}%', style: TextStyle(color: tokens.textSecondary))),
                  DataCell(
                    Text(
                      '${total.toStringAsFixed(total % 1 == 0 ? 0 : 2)}%',
                      style: TextStyle(color: tokens.brandPrimary, fontWeight: FontWeight.w800),
                    ),
                  ),
                  DataCell(Text(CurrencyFormatter.formatNaira(round), style: TextStyle(color: tokens.textSecondary))),
                  DataCell(Text('$activeLoans active / $linkedLoans total', style: TextStyle(color: tokens.textSecondary, fontSize: 12))),
                  DataCell(
                    IcareStatusBadge.fromStatus(
                      isDeleted ? 'Archived' : (isActive ? 'Active' : 'Inactive'),
                    ),
                  ),
                  DataCell(
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        TextButton.icon(
                          onPressed: isDeleted ? null : () => _openEditor(p),
                          icon: const Icon(Icons.edit_outlined, size: 15),
                          label: const Text('Edit'),
                        ),
                        if (!isDeleted)
                          TextButton(
                            onPressed: () => _toggleActive(p),
                            child: Text(isActive ? 'Disable' : 'Enable'),
                          ),
                        if (widget.isSuperAdmin)
                          IconButton(
                            tooltip: isDeleted ? 'Restore Product' : 'Archive Product',
                            icon: Icon(
                              isDeleted ? Icons.restore_from_trash_outlined : Icons.archive_outlined,
                              size: 18,
                              color: isDeleted ? tokens.successDot : tokens.dangerDot,
                            ),
                            onPressed: () => _archiveOrRestore(p, isDeleted),
                          ),
                      ],
                    ),
                  ),
                ],
              );
            }).toList(),
          ),
      ],
    );
  }
}

class _ProductEditorDialog extends StatefulWidget {
  final Map<String, dynamic>? existing;
  final SystemAdminApiService api;
  final void Function(String message) onSaved;

  const _ProductEditorDialog({
    required this.existing,
    required this.api,
    required this.onSaved,
  });

  @override
  State<_ProductEditorDialog> createState() => _ProductEditorDialogState();
}

class _ProductEditorDialogState extends State<_ProductEditorDialog> {
  late final TextEditingController _nameCtrl;
  late final TextEditingController _markupCtrl;
  late final TextEditingController _contCtrl;
  late final TextEditingController _instCtrl;
  late final TextEditingController _roundCtrl;
  late final TextEditingController _formFeeCtrl;
  late final TextEditingController _riskPremCtrl;
  late final TextEditingController _savReqCtrl;
  late final TextEditingController _graceCtrl;
  late final TextEditingController _eligCtrl;

  late String _category;
  late String _cycle;
  late bool _isOneTime;
  late bool _isActive;
  late int _forceGapMultiple;
  bool _saving = false;
  String? _error;

  bool get _isEdit => widget.existing != null;

  @override
  void initState() {
    super.initState();
    final p = widget.existing ?? {};
    _nameCtrl = TextEditingController(text: p['name']?.toString() ?? '');
    _markupCtrl = TextEditingController(text: ((p['markup_rate'] as num?)?.toDouble() ?? 11.0).toString());
    _contCtrl = TextEditingController(text: ((p['contingency_rate'] as num?)?.toDouble() ?? 1.0).toString());
    _instCtrl = TextEditingController(text: ((p['installments'] ?? p['max_term'] ?? 12) as num).toInt().toString());
    _roundCtrl = TextEditingController(text: ((p['rounding_rule'] ?? 50) as num).toInt().toString());
    _formFeeCtrl = TextEditingController(text: ((p['credit_form_fee'] ?? 0) as num).toDouble().toString());
    _riskPremCtrl = TextEditingController(text: ((p['risk_premium'] ?? 0) as num).toDouble().toString());
    _savReqCtrl = TextEditingController(text: ((p['savings_requirement'] ?? 0) as num).toDouble().toString());
    _graceCtrl = TextEditingController(text: ((p['grace_period'] ?? 0) as num).toInt().toString());
    _eligCtrl = TextEditingController(text: ((p['eligibility_threshold'] ?? 90) as num).toDouble().toString());

    _category = (p['product_category']?.toString() == 'Asset') ? 'Asset' : 'Finance';
    final rawFreq = p['freq']?.toString() ?? p['repayment_cycle']?.toString() ?? 'Weekly';
    _isOneTime = p['is_one_time'] == true || rawFreq == 'One-Time';
    _cycle = _isOneTime ? 'One-Time' : (['Daily', 'Weekly', 'Monthly'].contains(rawFreq) ? rawFreq : 'Weekly');
    _isActive = p['is_active'] != false;
    _forceGapMultiple = (p['force_gap_multiple'] as num?)?.toInt() ?? (_category == 'Finance' && _cycle == 'Weekly' ? 1000 : 0);
  }

  @override
  void dispose() {
    for (final c in [
      _nameCtrl, _markupCtrl, _contCtrl, _instCtrl, _roundCtrl,
      _formFeeCtrl, _riskPremCtrl, _savReqCtrl, _graceCtrl, _eligCtrl,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  double get _markup => double.tryParse(_markupCtrl.text.trim()) ?? 0.0;
  double get _cont => double.tryParse(_contCtrl.text.trim()) ?? 0.0;
  double get _totalRate => _markup + _cont;
  int get _inst => int.tryParse(_instCtrl.text.trim()) ?? 1;

  Future<void> _submit() async {
    final name = _nameCtrl.text.trim();
    if (name.isEmpty) {
      setState(() => _error = 'Product name is required.');
      return;
    }
    if (_markup < 0 || _cont < 0) {
      setState(() => _error = 'Markup and Contingency percentages cannot be negative.');
      return;
    }
    if (_inst < 1) {
      setState(() => _error = 'Installments must be at least 1.');
      return;
    }

    setState(() {
      _saving = true;
      _error = null;
    });

    final payload = <String, dynamic>{
      'name': name,
      'product_category': _category,
      'repayment_cycle': _cycle,
      'markup_rate': _markup,
      'contingency_rate': _cont,
      'installments': _inst,
      'max_term': _inst,
      'rounding_rule': int.tryParse(_roundCtrl.text.trim()) ?? 50,
      'force_gap_multiple': _forceGapMultiple,
      'is_one_time': _cycle == 'One-Time',
      'is_active': _isActive,
      'credit_form_fee': double.tryParse(_formFeeCtrl.text.trim()) ?? 0.0,
      'risk_premium': double.tryParse(_riskPremCtrl.text.trim()) ?? 0.0,
      'savings_requirement': double.tryParse(_savReqCtrl.text.trim()) ?? 0.0,
      'grace_period': int.tryParse(_graceCtrl.text.trim()) ?? 0,
      'eligibility_threshold': double.tryParse(_eligCtrl.text.trim()) ?? 90.0,
    };

    try {
      Map<String, dynamic> res;
      if (_isEdit) {
        final pid = widget.existing!['product_id'].toString();
        res = await widget.api.updateProduct(pid, payload);
      } else {
        res = await widget.api.createProduct(payload);
      }
      widget.onSaved(res['message']?.toString() ?? 'Product saved.');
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
    const samplePrincipal = 100000.0;
    final sampleInterest = samplePrincipal * (_totalRate / 100.0);
    final sampleMarkup = samplePrincipal * (_markup / 100.0);
    final sampleCont = samplePrincipal * (_cont / 100.0);
    final sampleInst = _category == 'Asset'
        ? (samplePrincipal + sampleInterest) / (_inst > 0 ? _inst : 1)
        : samplePrincipal / (_inst > 0 ? _inst : 1);

    return AlertDialog(
      title: Text(_isEdit ? 'Edit Loan Product & Rate' : 'Create Loan Product'),
      content: SizedBox(
        width: 540,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_error != null) ...[
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: tokens.dangerBg,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: tokens.dangerBorder),
                  ),
                  child: Text(_error!, style: TextStyle(color: tokens.dangerText, fontSize: 12.5)),
                ),
                const SizedBox(height: 12),
              ],
              TextField(
                controller: _nameCtrl,
                decoration: const InputDecoration(labelText: 'Product Name', border: OutlineInputBorder()),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: DropdownButtonFormField<String>(
                      value: _category,
                      decoration: const InputDecoration(labelText: 'Category', border: OutlineInputBorder()),
                      items: const [
                        DropdownMenuItem(value: 'Finance', child: Text('Finance Loan')),
                        DropdownMenuItem(value: 'Asset', child: Text('Asset Financing')),
                      ],
                      onChanged: (v) {
                        if (v != null) {
                          setState(() {
                            _category = v;
                            _forceGapMultiple = (v == 'Finance' && _cycle == 'Weekly') ? 1000 : 0;
                          });
                        }
                      },
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: DropdownButtonFormField<String>(
                      value: _cycle,
                      decoration: const InputDecoration(labelText: 'Repayment Cycle', border: OutlineInputBorder()),
                      items: const [
                        DropdownMenuItem(value: 'Daily', child: Text('Daily')),
                        DropdownMenuItem(value: 'Weekly', child: Text('Weekly')),
                        DropdownMenuItem(value: 'Monthly', child: Text('Monthly')),
                        DropdownMenuItem(value: 'One-Time', child: Text('One-Time (Cash & Carry)')),
                      ],
                      onChanged: (v) {
                        if (v != null) {
                          setState(() {
                            _cycle = v;
                            _isOneTime = v == 'One-Time';
                            if (_isOneTime) _instCtrl.text = '1';
                            _forceGapMultiple = (_category == 'Finance' && v == 'Weekly') ? 1000 : 0;
                          });
                        }
                      },
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _markupCtrl,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      onChanged: (_) => setState(() {}),
                      decoration: const InputDecoration(
                        labelText: 'Markup Rate (%)',
                        helperText: 'Core yield portion',
                        border: OutlineInputBorder(),
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: TextField(
                      controller: _contCtrl,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      onChanged: (_) => setState(() {}),
                      decoration: const InputDecoration(
                        labelText: 'Contingency (%)',
                        helperText: 'Default 1% reserve',
                        border: OutlineInputBorder(),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _instCtrl,
                      keyboardType: TextInputType.number,
                      onChanged: (_) => setState(() {}),
                      decoration: const InputDecoration(labelText: 'Installments / Term', border: OutlineInputBorder()),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: TextField(
                      controller: _roundCtrl,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(labelText: 'Installment Step (₦)', border: OutlineInputBorder()),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: tokens.brandSoftBg,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: tokens.brandSoftBorder),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Live Sample on ${CurrencyFormatter.formatNaira(samplePrincipal)}: Total Rate ${_totalRate.toStringAsFixed(2)}%',
                      style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13, color: tokens.brandSoftText),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Interest: ${CurrencyFormatter.formatNaira(sampleInterest)} (Markup ${CurrencyFormatter.formatNaira(sampleMarkup)} + Contingency ${CurrencyFormatter.formatNaira(sampleCont)}) · Est. Installment: ${CurrencyFormatter.formatNaira(sampleInst)}',
                      style: TextStyle(fontSize: 12, color: tokens.textPrimary),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              ExpansionTile(
                tilePadding: EdgeInsets.zero,
                title: Text('Advanced Fees & Eligibility Rules', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: tokens.textSecondary)),
                children: [
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _formFeeCtrl,
                          keyboardType: const TextInputType.numberWithOptions(decimal: true),
                          decoration: const InputDecoration(labelText: 'Form Fee (₦)', border: OutlineInputBorder()),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: TextField(
                          controller: _riskPremCtrl,
                          keyboardType: const TextInputType.numberWithOptions(decimal: true),
                          decoration: const InputDecoration(labelText: 'Risk Premium (₦)', border: OutlineInputBorder()),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _savReqCtrl,
                          keyboardType: const TextInputType.numberWithOptions(decimal: true),
                          decoration: const InputDecoration(labelText: 'Min Savings Ratio (0.0-1.0)', border: OutlineInputBorder()),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: TextField(
                          controller: _eligCtrl,
                          keyboardType: const TextInputType.numberWithOptions(decimal: true),
                          decoration: const InputDecoration(labelText: 'Eligibility Threshold (%)', border: OutlineInputBorder()),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _graceCtrl,
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(labelText: 'Grace Period (Days)', border: OutlineInputBorder()),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          title: const Text('Active for New Loans', style: TextStyle(fontSize: 13)),
                          value: _isActive,
                          onChanged: (v) => setState(() => _isActive = v),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: _saving ? null : () => Navigator.pop(context, false), child: const Text('Cancel')),
        ElevatedButton.icon(
          onPressed: _saving ? null : _submit,
          icon: _saving
              ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
              : const Icon(Icons.check, size: 17),
          label: Text(_isEdit ? 'Save Changes' : 'Create Product'),
        ),
      ],
    );
  }
}
