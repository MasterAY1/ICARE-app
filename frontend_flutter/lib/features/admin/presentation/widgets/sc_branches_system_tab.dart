import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/errors/app_error_formatter.dart';
import '../../../../core/theme/icare_theme_tokens.dart';
import '../../../../core/widgets/icare_card.dart';
import '../../../../core/widgets/icare_skeleton_loader.dart';
import '../../../../core/widgets/icare_status_badge.dart';
import '../../data/datasources/system_admin_api_service.dart';
import 'sc_live_telemetry_card.dart';
import 'system_control_common.dart';

class ScBranchesSystemTab extends ConsumerStatefulWidget {
  final bool isSuperAdmin;
  final List<Map<String, dynamic>> officers;
  final List<Map<String, dynamic>> inspectableTables;
  final VoidCallback onOverviewRefreshRequested;
  final VoidCallback? onOpenDatabaseExplorer;
  final void Function(String message, {bool isError}) onFlash;

  const ScBranchesSystemTab({
    super.key,
    required this.isSuperAdmin,
    required this.officers,
    required this.inspectableTables,
    required this.onOverviewRefreshRequested,
    this.onOpenDatabaseExplorer,
    required this.onFlash,
  });

  @override
  ConsumerState<ScBranchesSystemTab> createState() => _ScBranchesSystemTabState();
}

class _ScBranchesSystemTabState extends ConsumerState<ScBranchesSystemTab> {
  static const _weekdays = <String>[
    'Monday',
    'Tuesday',
    'Wednesday',
    'Thursday',
    'Friday',
  ];

  bool _loadingBranches = true;
  List<Map<String, dynamic>> _branches = [];
  String? _branchErr;

  // Super Admin exclusive mode: 0=Branch & Hierarchy Setup, 1=System Parameters
  int _techMode = 0;

  bool _loadingSettings = false;
  List<Map<String, dynamic>> _settings = [];

  List<Map<String, dynamic>> _regions = [];
  List<Map<String, dynamic>> _zones = [];
  List<Map<String, dynamic>> _products = [];

  @override
  void initState() {
    super.initState();
    _loadBranches();
    if (widget.isSuperAdmin) {
      _loadSettings();
      _loadHierarchyAndProducts();
    }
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

  Future<void> _loadHierarchyAndProducts() async {
    if (!widget.isSuperAdmin || !mounted) return;
    final api = ref.read(systemAdminApiServiceProvider);
    try {
      final hier = await api.getHierarchy();
      final prods = await api.listProducts();
      if (!mounted) return;
      setState(() {
        _regions = (hier['regions'] as List<dynamic>? ?? const [])
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
        _zones = (hier['zones'] as List<dynamic>? ?? const [])
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
        _products = prods.where((p) => p['is_active'] != false).toList();
      });
    } catch (_) {}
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
    if (_zones.isEmpty && _products.isEmpty) {
      await _loadHierarchyAndProducts();
    }
    if (!mounted) return;
    final isEdit = existing != null;
    final nameCtrl = TextEditingController(text: existing?['name']?.toString() ?? '');
    final codeCtrl = TextEditingController(text: existing?['code']?.toString() ?? '');
    final dormancyCtrl = TextEditingController(text: (existing?['dormancy_threshold_days'] ?? 90).toString());
    bool isActive = existing?['is_active'] != false;
    String? selectedZoneId = existing?['zone_id']?.toString();
    if (selectedZoneId != null && selectedZoneId.isEmpty) selectedZoneId = null;
    if (selectedZoneId != null && !_zones.any((z) => z['zone_id']?.toString() == selectedZoneId)) {
      selectedZoneId = null;
    }

    final workingDays = <String>{
      ...(existing?['working_days'] as List<dynamic>? ?? const ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday'])
          .map((e) => e.toString()),
    };
    final meetingDays = <String>{
      ...(existing?['meeting_days'] as List<dynamic>? ?? const []).map((e) => e.toString()),
    };
    final defaultProds = <String>{
      ...(existing?['default_loan_products'] as List<dynamic>? ?? const []).map((e) => e.toString()),
    };

    String? err;
    bool busy = false;

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          title: Text(isEdit ? 'Edit Branch Configuration' : 'Create New Branch'),
          content: SizedBox(
            width: 540,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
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
                  const SizedBox(height: 10),
                  DropdownButtonFormField<String?>(
                    value: selectedZoneId,
                    isExpanded: true,
                    decoration: const InputDecoration(labelText: 'Supervisory Zone', border: OutlineInputBorder()),
                    items: [
                      const DropdownMenuItem<String?>(value: null, child: Text('Unassigned Zone')),
                      ..._zones.map((z) => DropdownMenuItem<String?>(
                            value: z['zone_id'].toString(),
                            child: Text('${z['name']} (${z['region_name'] ?? 'Region'})'),
                          )),
                    ],
                    onChanged: (v) => setS(() => selectedZoneId = v),
                  ),
                  const SizedBox(height: 12),
                  const Text('Operating Working Days', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700)),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: _weekdays.map((d) {
                      final sel = workingDays.contains(d);
                      return FilterChip(
                        label: Text(d.substring(0, 3)),
                        selected: sel,
                        onSelected: (v) => setS(() => v ? workingDays.add(d) : workingDays.remove(d)),
                      );
                    }).toList(),
                  ),
                  const SizedBox(height: 12),
                  const Text('Group Collection Meeting Days', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700)),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: _weekdays.map((d) {
                      final sel = meetingDays.contains(d);
                      return FilterChip(
                        label: Text(d.substring(0, 3)),
                        selected: sel,
                        onSelected: (v) => setS(() => v ? meetingDays.add(d) : meetingDays.remove(d)),
                      );
                    }).toList(),
                  ),
                  if (_products.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    const Text('Default Branch Loan Products', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700)),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: _products.map((p) {
                        final pname = p['name']?.toString() ?? '';
                        final sel = defaultProds.contains(pname);
                        return FilterChip(
                          label: Text(pname),
                          selected: sel,
                          onSelected: (v) => setS(() => v ? defaultProds.add(pname) : defaultProds.remove(pname)),
                        );
                      }).toList(),
                    ),
                  ],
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
                        final body = <String, dynamic>{
                          'name': nameCtrl.text.trim(),
                          'code': codeCtrl.text.trim().toUpperCase(),
                          'zone_id': selectedZoneId ?? '',
                          'dormancy_threshold_days': int.tryParse(dormancyCtrl.text.trim()) ?? 90,
                          'is_active': isActive,
                          'working_days': workingDays.toList(),
                          'meeting_days': meetingDays.toList(),
                          'default_loan_products': defaultProds.toList(),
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

  Future<void> _openRegionDialog([Map<String, dynamic>? existing]) async {
    final ctrl = TextEditingController(text: existing?['name']?.toString() ?? '');
    String? err;
    bool busy = false;
    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          title: Text(existing != null ? 'Rename Region' : 'Create Region'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (err != null) Text(err!, style: const TextStyle(color: Colors.red, fontSize: 12.5)),
              TextField(controller: ctrl, decoration: const InputDecoration(labelText: 'Region Name', border: OutlineInputBorder())),
            ],
          ),
          actions: [
            TextButton(onPressed: busy ? null : () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            ElevatedButton(
              onPressed: busy
                  ? null
                  : () async {
                      if (ctrl.text.trim().isEmpty) {
                        setS(() => err = 'Region name is required.');
                        return;
                      }
                      setS(() => busy = true);
                      try {
                        await ref.read(systemAdminApiServiceProvider).upsertRegion(
                              ctrl.text.trim(),
                              regionId: existing?['region_id']?.toString(),
                            );
                        if (ctx.mounted) Navigator.pop(ctx, true);
                      } catch (e) {
                        setS(() {
                          err = AppErrorDetails.from(e).message;
                          busy = false;
                        });
                      }
                    },
              child: Text(busy ? 'Saving...' : 'Save Region'),
            ),
          ],
        ),
      ),
    );
    ctrl.dispose();
    if (saved == true) {
      widget.onFlash('Organization region saved.');
      await _loadHierarchyAndProducts();
    }
  }

  Future<void> _openZoneDialog([Map<String, dynamic>? existing]) async {
    final ctrl = TextEditingController(text: existing?['name']?.toString() ?? '');
    String? selRegion = existing?['region_id']?.toString();
    if (selRegion != null && !_regions.any((r) => r['region_id']?.toString() == selRegion)) {
      selRegion = null;
    }
    selRegion ??= _regions.isNotEmpty ? _regions.first['region_id'].toString() : null;
    String? err;
    bool busy = false;

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          title: Text(existing != null ? 'Edit Supervisory Zone' : 'Create Supervisory Zone'),
          content: SizedBox(
            width: 420,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (err != null) Text(err!, style: const TextStyle(color: Colors.red, fontSize: 12.5)),
                TextField(controller: ctrl, decoration: const InputDecoration(labelText: 'Zone Name', border: OutlineInputBorder())),
                const SizedBox(height: 10),
                DropdownButtonFormField<String?>(
                  value: selRegion,
                  decoration: const InputDecoration(labelText: 'Parent Region', border: OutlineInputBorder()),
                  items: [
                    const DropdownMenuItem<String?>(value: null, child: Text('Unassigned')),
                    ..._regions.map((r) => DropdownMenuItem<String?>(value: r['region_id'].toString(), child: Text(r['name'].toString()))),
                  ],
                  onChanged: (v) => setS(() => selRegion = v),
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
                      if (ctrl.text.trim().isEmpty) {
                        setS(() => err = 'Zone name is required.');
                        return;
                      }
                      setS(() => busy = true);
                      try {
                        await ref.read(systemAdminApiServiceProvider).upsertZone(
                              ctrl.text.trim(),
                              regionId: selRegion,
                              zoneId: existing?['zone_id']?.toString(),
                            );
                        if (ctx.mounted) Navigator.pop(ctx, true);
                      } catch (e) {
                        setS(() {
                          err = AppErrorDetails.from(e).message;
                          busy = false;
                        });
                      }
                    },
              child: Text(busy ? 'Saving...' : 'Save Zone'),
            ),
          ],
        ),
      ),
    );
    ctrl.dispose();
    if (saved == true) {
      widget.onFlash('Supervisory zone saved.');
      await _loadHierarchyAndProducts();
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
      widget.onFlash('Backend metadata and operational date caches flushed.');
    } catch (e) {
      widget.onFlash(AppErrorDetails.from(e).message, isError: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = IcareSurfaceTokens.of(context);
    ref.listen<int>(systemControlRefreshSignalProvider, (p, n) {
      if (n != p) {
        ref.invalidate(systemTelemetryProvider);
        _loadBranches();
        if (widget.isSuperAdmin) {
          _loadSettings();
          _loadHierarchyAndProducts();
        }
      }
    });

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const ScLiveTelemetryCard(),
        const SizedBox(height: 14),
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
                        'Branch structural setup, regions & zones, system parameters, and cache management are reserved strictly for the Super Admin role.',
                        style: TextStyle(color: tokens.textSecondary, fontSize: 12.5),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          )
        else ...[
          Wrap(
            spacing: 12,
            runSpacing: 10,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.admin_panel_settings_outlined, color: tokens.brandPrimary, size: 20),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text('Super Admin Technical Zone', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800, color: tokens.textPrimary)),
                  ),
                ],
              ),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  ChoiceChip(label: const Text('Branch & Hierarchy Setup'), selected: _techMode == 0, onSelected: (_) => setState(() => _techMode = 0)),
                  ChoiceChip(label: const Text('System Parameters'), selected: _techMode == 1, onSelected: (_) => setState(() => _techMode = 1)),
                  if (widget.onOpenDatabaseExplorer != null)
                    ActionChip(
                      avatar: const Icon(Icons.table_view_outlined, size: 16),
                      label: Text('Open Full Records Explorer (${widget.inspectableTables.length})'),
                      onPressed: widget.onOpenDatabaseExplorer,
                    ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 12),
          if (_techMode == 0) ...[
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
            ),
            const SizedBox(height: 12),
            IcareCard(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: double.infinity,
                    child: Wrap(
                      spacing: 12,
                      runSpacing: 10,
                      alignment: WrapAlignment.spaceBetween,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text('Organization Regions & Supervisory Zones', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w800, color: tokens.textPrimary)),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            OutlinedButton.icon(
                              onPressed: () => _openRegionDialog(),
                              icon: const Icon(Icons.add, size: 16),
                              label: const Text('New Region'),
                            ),
                            ElevatedButton.icon(
                              onPressed: () => _openZoneDialog(),
                              icon: const Icon(Icons.add_location_alt_outlined, size: 16),
                              label: const Text('New Zone'),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 10),
                  if (_regions.isNotEmpty) ...[
                    Text('Regions', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: tokens.textMuted)),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: _regions
                          .map((r) => ActionChip(
                                avatar: const Icon(Icons.public_outlined, size: 15),
                                label: Text(r['name']?.toString() ?? ''),
                                onPressed: () => _openRegionDialog(r),
                              ))
                          .toList(),
                    ),
                    const SizedBox(height: 10),
                  ],
                  if (_zones.isNotEmpty) ...[
                    Text('Supervisory Zones', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: tokens.textMuted)),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: _zones
                          .map((z) => ActionChip(
                                avatar: const Icon(Icons.map_outlined, size: 15),
                                label: Text('${z['name']} (${z['region_name'] ?? 'Region'})'),
                                onPressed: () => _openZoneDialog(z),
                              ))
                          .toList(),
                    ),
                  ],
                ],
              ),
            ),
          ] else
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
            ),
        ],
      ],
    );
  }
}
