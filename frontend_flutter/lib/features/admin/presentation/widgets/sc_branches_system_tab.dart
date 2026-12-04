import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/errors/app_error_formatter.dart';
import '../../../../core/theme/icare_theme_tokens.dart';
import '../../../../core/widgets/icare_card.dart';
import '../../../../core/widgets/icare_skeleton_loader.dart';
import '../../../../core/widgets/icare_status_badge.dart';
import '../../data/datasources/system_admin_api_service.dart';
import 'system_control_common.dart';

class ScBranchesSystemTab extends ConsumerStatefulWidget {
  final bool isSuperAdmin;
  final List<Map<String, dynamic>> officers;
  final List<Map<String, dynamic>> inspectableTables;
  final VoidCallback onOverviewRefreshRequested;
  final void Function(String message, {bool isError}) onFlash;

  const ScBranchesSystemTab({
    super.key,
    required this.isSuperAdmin,
    required this.officers,
    required this.inspectableTables,
    required this.onOverviewRefreshRequested,
    required this.onFlash,
  });

  @override
  ConsumerState<ScBranchesSystemTab> createState() => _ScBranchesSystemTabState();
}

class _ScBranchesSystemTabState extends ConsumerState<ScBranchesSystemTab> {
  bool _loadingBranches = true;
  List<Map<String, dynamic>> _branches = [];
  String? _branchErr;

  // Super Admin exclusive technical mode: 0=Branch Setup, 1=System Parameters, 2=Record Inspector
  int _techMode = 0;

  bool _loadingSettings = false;
  List<Map<String, dynamic>> _settings = [];

  String? _selectedEntity;
  String _recordBranchFilter = 'ALL';
  final _recordSearchCtrl = TextEditingController();
  bool _loadingRecords = false;
  String? _recordsErr;
  List<String> _recordColumns = [];
  List<Map<String, dynamic>> _recordRows = [];
  int _recordTotal = 0;
  int _recordOffset = 0;
  static const int _recordLimit = 25;

  @override
  void initState() {
    super.initState();
    if (widget.inspectableTables.isNotEmpty) {
      _selectedEntity = widget.inspectableTables.first['entity']?.toString();
    }
    _loadBranches();
    if (widget.isSuperAdmin) {
      _loadSettings();
    }
  }

  @override
  void dispose() {
    _recordSearchCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadBranches() async {
    if (!mounted) return;
    setState(() {
      _loadingBranches = true;
      _branchErr = null;
    });
    try {
      final items = await ref.read(systemAdminApiServiceProvider).listBranches();
      if (!mounted) return;
      setState(() {
        _branches = items;
        _loadingBranches = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _branchErr = AppErrorDetails.from(e).message;
        _loadingBranches = false;
      });
    }
  }

  Future<void> _loadSettings() async {
    if (!widget.isSuperAdmin || !mounted) return;
    setState(() => _loadingSettings = true);
    try {
      final items = await ref.read(systemAdminApiServiceProvider).listSettings();
      if (!mounted) return;
      setState(() {
        _settings = items;
        _loadingSettings = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loadingSettings = false);
    }
  }

  Future<void> _loadRecords() async {
    if (!widget.isSuperAdmin || _selectedEntity == null || !mounted) return;
    setState(() {
      _loadingRecords = true;
      _recordsErr = null;
    });
    try {
      final res = await ref.read(systemAdminApiServiceProvider).inspectRecords(
        _selectedEntity!,
        branchId: _recordBranchFilter,
        search: _recordSearchCtrl.text.trim(),
        limit: _recordLimit,
        offset: _recordOffset,
      );
      if (!mounted) return;
      setState(() {
        _recordColumns = (res['columns'] as List<dynamic>? ?? const []).map((e) => e.toString()).toList();
        _recordRows = (res['rows'] as List<dynamic>? ?? const []).whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
        _recordTotal = (res['total'] as num?)?.toInt() ?? _recordRows.length;
        _loadingRecords = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _recordsErr = AppErrorDetails.from(e).message;
        _loadingRecords = false;
      });
    }
  }

  Future<void> _assignMiscOfficer(Map<String, dynamic> branch) async {
    final bid = branch['branch_id'].toString();
    final branchOfficers = widget.officers.where((o) => o['branch_id']?.toString() == bid).toList();
    if (branchOfficers.isEmpty) {
      widget.onFlash('No active Credit Officers found in ${branch['name']}.', isError: true);
      return;
    }
    String selectedId = branch['misc_officer_id']?.toString().isNotEmpty == true &&
            branchOfficers.any((o) => o['id'].toString() == branch['misc_officer_id'].toString())
        ? branch['misc_officer_id'].toString()
        : branchOfficers.first['id'].toString();

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          title: Text('Designated Misc Manager · ${branch['name']}'),
          content: DropdownButtonFormField<String>(
            value: selectedId,
            decoration: const InputDecoration(labelText: 'Select Credit Officer', border: OutlineInputBorder()),
            items: branchOfficers
                .map((o) => DropdownMenuItem(value: o['id'].toString(), child: Text('${o['full_name']} (${o['username']})')))
                .toList(),
            onChanged: (v) => setS(() => selectedId = v ?? selectedId),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            ElevatedButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Assign Officer')),
          ],
        ),
      ),
    );
    if (ok != true) return;
    try {
      final res = await ref.read(systemAdminApiServiceProvider).assignMiscOfficer(bid, selectedId);
      widget.onFlash('Designated ${res['misc_officer_name']} as Misc Manager for ${branch['name']}.');
      await _loadBranches();
    } catch (e) {
      widget.onFlash(AppErrorDetails.from(e).message, isError: true);
    }
  }

  Future<void> _openBranchTechDialog([Map<String, dynamic>? existing]) async {
    final isEdit = existing != null;
    final nameCtrl = TextEditingController(text: existing?['name']?.toString() ?? '');
    final codeCtrl = TextEditingController(text: existing?['code']?.toString() ?? '');
    final dormancyCtrl = TextEditingController(text: (existing?['dormancy_threshold_days'] ?? 90).toString());
    bool isActive = existing?['is_active'] != false;
    String? err;
    bool busy = false;

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          title: Text(isEdit ? 'Edit Branch Configuration' : 'Create New Branch'),
          content: SizedBox(
            width: 440,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (err != null) ...[
                  Text(err!, style: const TextStyle(color: Colors.red, fontSize: 12.5)),
                  const SizedBox(height: 8),
                ],
                TextField(controller: nameCtrl, decoration: const InputDecoration(labelText: 'Branch Name', border: OutlineInputBorder())),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(child: TextField(controller: codeCtrl, decoration: const InputDecoration(labelText: 'Branch Code (e.g. OGI)', border: OutlineInputBorder()))),
                    const SizedBox(width: 10),
                    Expanded(child: TextField(controller: dormancyCtrl, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Dormancy Days', border: OutlineInputBorder()))),
                  ],
                ),
                const SizedBox(height: 8),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Branch Active Status'),
                  value: isActive,
                  onChanged: (v) => setS(() => isActive = v),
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
                      if (nameCtrl.text.trim().isEmpty || codeCtrl.text.trim().isEmpty) {
                        setS(() => err = 'Branch name and code are required.');
                        return;
                      }
                      setS(() => busy = true);
                      try {
                        final api = ref.read(systemAdminApiServiceProvider);
                        final body = {
                          'name': nameCtrl.text.trim(),
                          'code': codeCtrl.text.trim().toUpperCase(),
                          'dormancy_threshold_days': int.tryParse(dormancyCtrl.text.trim()) ?? 90,
                          'is_active': isActive,
                        };
                        if (isEdit) {
                          await api.updateBranchTechnical(existing['branch_id'].toString(), body);
                        } else {
                          await api.createBranch(body);
                        }
                        if (ctx.mounted) Navigator.pop(ctx, true);
                      } catch (e) {
                        setS(() {
                          err = AppErrorDetails.from(e).message;
                          busy = false;
                        });
                      }
                    },
              child: Text(busy ? 'Saving...' : 'Save Branch'),
            ),
          ],
        ),
      ),
    );
    nameCtrl.dispose();
    codeCtrl.dispose();
    dormancyCtrl.dispose();
    if (saved == true) {
      widget.onFlash(isEdit ? 'Updated branch configuration.' : 'Created new branch.');
      widget.onOverviewRefreshRequested();
      await _loadBranches();
    }
  }

  Future<void> _openSettingDialog([Map<String, dynamic>? existing]) async {
    final keyCtrl = TextEditingController(text: existing?['key']?.toString() ?? '');
    final valCtrl = TextEditingController(text: existing?['value']?.toString() ?? '');
    final descCtrl = TextEditingController(text: existing?['description']?.toString() ?? '');
    String? err;
    bool busy = false;

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          title: Text(existing != null ? 'Edit System Parameter' : 'Add System Parameter'),
          content: SizedBox(
            width: 460,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (err != null) Text(err!, style: const TextStyle(color: Colors.red, fontSize: 12.5)),
                TextField(
                  controller: keyCtrl,
                  enabled: existing == null,
                  decoration: const InputDecoration(labelText: 'Parameter Key', border: OutlineInputBorder()),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: valCtrl,
                  decoration: const InputDecoration(labelText: 'Value', border: OutlineInputBorder()),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: descCtrl,
                  decoration: const InputDecoration(labelText: 'Description', border: OutlineInputBorder()),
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
                      if (keyCtrl.text.trim().isEmpty) {
                        setS(() => err = 'Key is required.');
                        return;
                      }
                      setS(() => busy = true);
                      try {
                        await ref.read(systemAdminApiServiceProvider).upsertSetting(
                          key: keyCtrl.text.trim(),
                          value: valCtrl.text,
                          description: descCtrl.text.trim(),
                        );
                        if (ctx.mounted) Navigator.pop(ctx, true);
                      } catch (e) {
                        setS(() {
                          err = AppErrorDetails.from(e).message;
                          busy = false;
                        });
                      }
                    },
              child: Text(busy ? 'Saving...' : 'Save'),
            ),
          ],
        ),
      ),
    );
    keyCtrl.dispose();
    valCtrl.dispose();
    descCtrl.dispose();
    if (saved == true) {
      widget.onFlash('System parameter saved.');
      await _loadSettings();
    }
  }

  Future<void> _flushServerCaches() async {
    try {
      await ref.read(systemAdminApiServiceProvider).flushCaches();
      widget.onFlash('Backend metadata and business date caches flushed.');
    } catch (e) {
      widget.onFlash(AppErrorDetails.from(e).message, isError: true);
    }
  }

  void _showRecordDetailDialog(Map<String, dynamic> row) {
    final prettyJson = const JsonEncoder.withIndent('  ').convert(row);
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Record Detail (Read-Only)'),
        content: SizedBox(
          width: 560,
          child: SingleChildScrollView(
            child: SelectableText(
              prettyJson,
              style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
            ),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Close')),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = IcareSurfaceTokens.of(context);
    ref.listen<int>(systemControlRefreshSignalProvider, (p, n) {
      if (n != p) {
        _loadBranches();
        if (widget.isSuperAdmin) _loadSettings();
      }
    });

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // SECTION 1: BRANCHES & DESIGNATED MISC MANAGER (ADMIN + SUPER ADMIN)
        Text('Branch Operations & Misc Savings Managers', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800, color: tokens.textPrimary)),
        const SizedBox(height: 8),
        if (_loadingBranches)
          const IcareDashboardSkeleton()
        else if (_branchErr != null)
          ScEmptyState(icon: Icons.error_outline, title: 'Unable to Load Branches', subtitle: _branchErr!)
        else
          ScTableCard(
            columns: const [
              DataColumn(label: Text('Branch Name')),
              DataColumn(label: Text('Code')),
              DataColumn(label: Text('Staff')),
              DataColumn(label: Text('Dormancy (Days)')),
              DataColumn(label: Text('Designated Misc Manager')),
              DataColumn(label: Text('Status')),
              DataColumn(label: Text('Action')),
            ],
            rows: _branches.map((b) {
              final miscName = b['misc_officer_name']?.toString() ?? '';
              return DataRow(
                cells: [
                  DataCell(Text(b['name']?.toString() ?? '', style: TextStyle(fontWeight: FontWeight.w700, color: tokens.textPrimary))),
                  DataCell(Text(b['code']?.toString() ?? '', style: TextStyle(color: tokens.textSecondary, fontWeight: FontWeight.w600))),
                  DataCell(Text('${b['staff_count'] ?? 0}', style: TextStyle(color: tokens.textPrimary))),
                  DataCell(Text('${b['dormancy_threshold_days'] ?? 90}', style: TextStyle(color: tokens.textSecondary))),
                  DataCell(Text(miscName.isNotEmpty ? miscName : 'Not Assigned', style: TextStyle(color: miscName.isNotEmpty ? tokens.textPrimary : tokens.warningText, fontWeight: FontWeight.w600))),
                  DataCell(IcareStatusBadge.fromStatus(b['is_active'] == true ? 'Active' : 'Inactive')),
                  DataCell(
                    TextButton.icon(
                      onPressed: () => _assignMiscOfficer(b),
                      icon: const Icon(Icons.person_pin_outlined, size: 16),
                      label: const Text('Assign Misc Manager'),
                    ),
                  ),
                ],
              );
            }).toList(),
          ),

        const SizedBox(height: 22),

        // SECTION 2: SUPER ADMIN EXCLUSIVE TECHNICAL INFRASTRUCTURE ZONE
        if (!widget.isSuperAdmin)
          IcareCard(
            topAccentColor: tokens.warningDot,
            padding: const EdgeInsets.all(16),
            child: Row(
              children: [
                Icon(Icons.lock_outline, color: tokens.warningText, size: 22),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Super Admin Technical Controls Locked', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14, color: tokens.textPrimary)),
                      const SizedBox(height: 2),
                      Text(
                        'Branch structural setup, system configuration parameters, cache management, and raw cross-table record exploration are reserved strictly for the Super Admin role.',
                        style: TextStyle(color: tokens.textSecondary, fontSize: 12.5),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          )
        else ...[
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Row(
                children: [
                  Icon(Icons.admin_panel_settings_outlined, color: tokens.brandPrimary, size: 20),
                  const SizedBox(width: 8),
                  Text('Super Admin Technical Zone', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800, color: tokens.textPrimary)),
                ],
              ),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  ChoiceChip(label: const Text('Branch Setup'), selected: _techMode == 0, onSelected: (_) => setState(() => _techMode = 0)),
                  ChoiceChip(label: const Text('System Parameters'), selected: _techMode == 1, onSelected: (_) => setState(() => _techMode = 1)),
                  ChoiceChip(
                    label: const Text('Records Inspector'),
                    selected: _techMode == 2,
                    onSelected: (_) {
                      setState(() => _techMode = 2);
                      if (_recordRows.isEmpty && !_loadingRecords) _loadRecords();
                    },
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 12),
          if (_techMode == 0)
            IcareCard(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 10,
                    runSpacing: 10,
                    children: [
                      ElevatedButton.icon(
                        onPressed: () => _openBranchTechDialog(),
                        icon: const Icon(Icons.add_business_outlined, size: 17),
                        label: const Text('Create Branch'),
                      ),
                      OutlinedButton.icon(
                        onPressed: _flushServerCaches,
                        icon: const Icon(Icons.cleaning_services_outlined, size: 17),
                        label: const Text('Flush Backend Caches'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  Wrap(
                    spacing: 10,
                    runSpacing: 10,
                    children: _branches
                        .map((b) => ActionChip(
                              avatar: const Icon(Icons.edit_outlined, size: 15),
                              label: Text('${b['name']} (${b['code']}) · ${b['dormancy_threshold_days']}d'),
                              onPressed: () => _openBranchTechDialog(b),
                            ))
                        .toList(),
                  ),
                ],
              ),
            )
          else if (_techMode == 1)
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                ScToolbar(
                  searchHint: '',
                  actions: [
                    ElevatedButton.icon(
                      onPressed: () => _openSettingDialog(),
                      icon: const Icon(Icons.add, size: 17),
                      label: const Text('Add Parameter'),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                if (_loadingSettings)
                  const IcareDashboardSkeleton()
                else if (_settings.isEmpty)
                  const ScEmptyState(icon: Icons.tune, title: 'No System Parameters Found')
                else
                  ScTableCard(
                    columns: const [
                      DataColumn(label: Text('Key')),
                      DataColumn(label: Text('Value')),
                      DataColumn(label: Text('Description')),
                      DataColumn(label: Text('Action')),
                    ],
                    rows: _settings.map((s) {
                      final protected = s['is_protected'] == true;
                      return DataRow(
                        cells: [
                          DataCell(Text(s['key']?.toString() ?? '', style: TextStyle(fontWeight: FontWeight.w700, color: tokens.textPrimary))),
                          DataCell(
                            ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 260),
                              child: Text(s['value']?.toString() ?? '', overflow: TextOverflow.ellipsis, style: TextStyle(color: tokens.textSecondary)),
                            ),
                          ),
                          DataCell(Text(s['description']?.toString() ?? '-', style: TextStyle(color: tokens.textMuted, fontSize: 12))),
                          DataCell(
                            protected
                                ? const IcareStatusBadge(label: 'Managed Automatically', variant: IcareBadgeVariant.neutral, showDot: false)
                                : TextButton(onPressed: () => _openSettingDialog(s), child: const Text('Edit')),
                          ),
                        ],
                      );
                    }).toList(),
                  ),
              ],
            )
          else
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                ScToolbar(
                  searchController: _recordSearchCtrl,
                  searchHint: 'Filter text fields or reference...',
                  onSearchSubmitted: () {
                    setState(() => _recordOffset = 0);
                    _loadRecords();
                  },
                  filters: [
                    ScFilterDropdown<String?>(
                      label: 'Dataset',
                      value: _selectedEntity,
                      maxWidth: 260,
                      items: widget.inspectableTables
                          .map((t) => DropdownMenuItem<String?>(
                                value: t['entity'].toString(),
                                child: Text(t['label'].toString(), overflow: TextOverflow.ellipsis),
                              ))
                          .toList(),
                      onChanged: (v) {
                        setState(() {
                          _selectedEntity = v;
                          _recordOffset = 0;
                        });
                        _loadRecords();
                      },
                    ),
                    ScFilterDropdown<String>(
                      label: 'Branch',
                      value: _recordBranchFilter,
                      items: [
                        const DropdownMenuItem(value: 'ALL', child: Text('All Branches')),
                        ..._branches.map((b) => DropdownMenuItem(value: b['branch_id'].toString(), child: Text(b['name'].toString()))),
                      ],
                      onChanged: (v) {
                        setState(() {
                          _recordBranchFilter = v ?? 'ALL';
                          _recordOffset = 0;
                        });
                        _loadRecords();
                      },
                    ),
                  ],
                  actions: [
                    ElevatedButton.icon(
                      onPressed: _loadRecords,
                      icon: const Icon(Icons.refresh, size: 17),
                      label: const Text('Query'),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                if (_loadingRecords)
                  const IcareDashboardSkeleton()
                else if (_recordsErr != null)
                  ScEmptyState(icon: Icons.error_outline, title: 'Query Error', subtitle: _recordsErr!)
                else if (_recordRows.isEmpty)
                  const ScEmptyState(icon: Icons.table_rows_outlined, title: 'No Matching Records', subtitle: 'Select another dataset or adjust filters.')
                else
                  ScTableCard(
                    columns: [
                      const DataColumn(label: Text('Inspect')),
                      ..._recordColumns.take(7).map((c) => DataColumn(label: Text(c))),
                    ],
                    rows: _recordRows.map((row) {
                      return DataRow(
                        cells: [
                          DataCell(
                            TextButton(
                              onPressed: () => _showRecordDetailDialog(row),
                              child: const Text('View'),
                            ),
                          ),
                          ..._recordColumns.take(7).map((col) {
                            final raw = row[col];
                            final str = raw == null ? '-' : raw.toString();
                            return DataCell(
                              ConstrainedBox(
                                constraints: const BoxConstraints(maxWidth: 180),
                                child: Text(str, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: tokens.textPrimary)),
                              ),
                            );
                          }),
                        ],
                      );
                    }).toList(),
                    footer: ScPagerBar(
                      offset: _recordOffset,
                      limit: _recordLimit,
                      total: _recordTotal,
                      currentCount: _recordRows.length,
                      onPrevious: () {
                        setState(() => _recordOffset = (_recordOffset - _recordLimit).clamp(0, _recordTotal));
                        _loadRecords();
                      },
                      onNext: () {
                        setState(() => _recordOffset += _recordLimit);
                        _loadRecords();
                      },
                    ),
                  ),
              ],
            ),
        ],
      ],
    );
  }
}
