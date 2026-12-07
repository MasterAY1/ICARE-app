import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/errors/app_error_formatter.dart';
import '../../../../core/theme/icare_theme_tokens.dart';
import '../../../../core/utils/currency_formatter.dart';
import '../../../../core/widgets/icare_skeleton_loader.dart';
import '../../../../core/widgets/icare_status_badge.dart';
import '../../data/datasources/system_admin_api_service.dart';
import 'system_control_common.dart';

// =============================================================================
// TAB 4: GROUPS MANAGEMENT (SYSTEM-WIDE)
// =============================================================================
class ScGroupsTab extends ConsumerStatefulWidget {
  final bool isSuperAdmin;
  final List<Map<String, dynamic>> branches;
  final List<Map<String, dynamic>> officers;
  final void Function(String message, {bool isError}) onFlash;

  const ScGroupsTab({
    super.key,
    required this.isSuperAdmin,
    required this.branches,
    required this.officers,
    required this.onFlash,
  });

  @override
  ConsumerState<ScGroupsTab> createState() => _ScGroupsTabState();
}

class _ScGroupsTabState extends ConsumerState<ScGroupsTab> {
  final _searchCtrl = TextEditingController();
  String _branchFilter = 'ALL';
  String _officerFilter = 'ALL';
  bool _showArchived = false;
  bool _loading = true;
  String? _error;
  int _offset = 0;
  static const int _limit = 50;

  List<Map<String, dynamic>> _items = [];
  int _total = 0;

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
      final res = await ref.read(systemAdminApiServiceProvider).listGroups(
        branchId: _branchFilter,
        officerId: _officerFilter,
        search: _searchCtrl.text.trim(),
        includeDeleted: widget.isSuperAdmin && _showArchived,
        limit: _limit,
        offset: _offset,
      );
      final raw = res['items'] as List<dynamic>? ?? const [];
      if (!mounted) return;
      setState(() {
        _items = raw.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
        _total = (res['total'] as num?)?.toInt() ?? _items.length;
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

  Future<void> _openEditor([Map<String, dynamic>? existing]) async {
    final saved = await showDialog<bool>(
      context: context,
      builder: (_) => _GroupEditorDialog(
        existing: existing,
        branches: widget.branches,
        officers: widget.officers,
        api: ref.read(systemAdminApiServiceProvider),
        onSaved: (msg) => widget.onFlash(msg),
      ),
    );
    if (saved == true) await _load();
  }

  Future<void> _archiveOrRestore(Map<String, dynamic> group, bool restore) async {
    final gid = group['group_id']?.toString() ?? '';
    final name = group['name']?.toString() ?? 'Group';
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(restore ? 'Restore Group' : 'Archive Group'),
        content: Text(
          restore
              ? 'Restore "$name" to active branch directories?'
              : 'Archive "$name"? Groups with active members must have members moved first.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          ElevatedButton(onPressed: () => Navigator.pop(ctx, true), child: Text(restore ? 'Restore' : 'Archive')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      final api = ref.read(systemAdminApiServiceProvider);
      if (restore) {
        await api.restoreGroup(gid);
        widget.onFlash('Restored group "$name".');
      } else {
        await api.deleteGroup(gid);
        widget.onFlash('Archived group "$name".');
      }
      await _load();
    } catch (e) {
      widget.onFlash(AppErrorDetails.from(e).message, isError: true);
    }
  }

  Future<void> _resyncSequence(Map<String, dynamic> group) async {
    final gid = group['group_id']?.toString() ?? '';
    final name = group['name']?.toString() ?? 'Group';
    try {
      final res = await ref.read(systemAdminApiServiceProvider).resyncGroupSequence(gid);
      widget.onFlash('Resynced "$name" sequence to ${res['current_member_sequence']}.');
      await _load();
    } catch (e) {
      widget.onFlash(AppErrorDetails.from(e).message, isError: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = IcareSurfaceTokens.of(context);
    ref.listen<int>(systemControlRefreshSignalProvider, (p, n) {
      if (n != p) _load();
    });

    final branchOfficers = _branchFilter == 'ALL'
        ? widget.officers
        : widget.officers.where((o) => o['branch_id']?.toString() == _branchFilter).toList();
    if (_officerFilter != 'ALL' && !branchOfficers.any((o) => o['id']?.toString() == _officerFilter)) {
      _officerFilter = 'ALL';
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ScToolbar(
          searchController: _searchCtrl,
          searchHint: 'Search group name, number, or leader...',
          onSearchSubmitted: () {
            setState(() => _offset = 0);
            _load();
          },
          filters: [
            ScFilterDropdown<String>(
              label: 'Branch',
              value: _branchFilter,
              items: [
                const DropdownMenuItem(value: 'ALL', child: Text('All Branches')),
                ...widget.branches.map((b) => DropdownMenuItem(value: b['branch_id'].toString(), child: Text(b['name'].toString()))),
              ],
              onChanged: (v) {
                setState(() {
                  _branchFilter = v ?? 'ALL';
                  _officerFilter = 'ALL';
                  _offset = 0;
                });
                _load();
              },
            ),
            ScFilterDropdown<String>(
              label: 'Credit Officer',
              value: _officerFilter,
              items: [
                const DropdownMenuItem(value: 'ALL', child: Text('All Officers')),
                ...branchOfficers.map((o) => DropdownMenuItem(value: o['id'].toString(), child: Text(o['full_name'].toString()))),
              ],
              onChanged: (v) {
                setState(() {
                  _officerFilter = v ?? 'ALL';
                  _offset = 0;
                });
                _load();
              },
            ),
            if (widget.isSuperAdmin)
              FilterChip(
                label: const Text('Show Archived', style: TextStyle(fontSize: 12.5)),
                selected: _showArchived,
                onSelected: (v) {
                  setState(() {
                    _showArchived = v;
                    _offset = 0;
                  });
                  _load();
                },
              ),
          ],
          actions: [
            ElevatedButton.icon(
              onPressed: widget.branches.isEmpty ? null : () => _openEditor(),
              icon: const Icon(Icons.add, size: 18),
              label: const Text('New Group'),
            ),
          ],
        ),
        const SizedBox(height: 12),
        if (_loading)
          const IcareDashboardSkeleton()
        else if (_error != null)
          ScEmptyState(icon: Icons.error_outline, title: 'Unable to Load Groups', subtitle: _error!)
        else if (_items.isEmpty)
          const ScEmptyState(icon: Icons.groups_outlined, title: 'No Groups Found', subtitle: 'Adjust filters or create a new group.')
        else
          ScTableCard(
            columns: const [
              DataColumn(label: Text('Group #')),
              DataColumn(label: Text('Group Name')),
              DataColumn(label: Text('Branch')),
              DataColumn(label: Text('Meeting Day')),
              DataColumn(label: Text('Officer')),
              DataColumn(label: Text('Leader')),
              DataColumn(label: Text('Members')),
              DataColumn(label: Text('Status')),
              DataColumn(label: Text('Actions')),
            ],
            rows: _items.map((g) {
              final isDel = g['is_deleted'] == true;
              final statusLabel = isDel ? 'Archived' : (g['status']?.toString() ?? 'Active');
              return DataRow(
                cells: [
                  DataCell(Text(g['group_number']?.toString().isNotEmpty == true ? g['group_number'].toString() : '-', style: TextStyle(color: tokens.textSecondary, fontWeight: FontWeight.w600))),
                  DataCell(Text(g['name']?.toString() ?? '', style: TextStyle(fontWeight: FontWeight.w700, color: tokens.textPrimary))),
                  DataCell(Text(g['branch_name']?.toString() ?? '', style: TextStyle(color: tokens.textSecondary))),
                  DataCell(Text(g['meeting_day']?.toString() ?? '', style: TextStyle(color: tokens.textPrimary))),
                  DataCell(Text(g['officer_name']?.toString() ?? '', style: TextStyle(color: tokens.textSecondary))),
                  DataCell(Text(g['leader_name']?.toString().isNotEmpty == true ? g['leader_name'].toString() : '-', style: TextStyle(color: tokens.textMuted))),
                  DataCell(Text('${g['member_count'] ?? 0}', style: TextStyle(fontWeight: FontWeight.w700, color: tokens.brandPrimary))),
                  DataCell(IcareStatusBadge.fromStatus(statusLabel)),
                  DataCell(
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        TextButton.icon(
                          onPressed: isDel ? null : () => _openEditor(g),
                          icon: const Icon(Icons.edit_outlined, size: 15),
                          label: const Text('Edit'),
                        ),
                        if (!isDel)
                          TextButton(
                            onPressed: () => _resyncSequence(g),
                            child: const Text('Sync Seq'),
                          ),
                        if (widget.isSuperAdmin)
                          IconButton(
                            tooltip: isDel ? 'Restore Group' : 'Archive Group',
                            icon: Icon(
                              isDel ? Icons.restore_from_trash_outlined : Icons.archive_outlined,
                              size: 18,
                              color: isDel ? tokens.successDot : tokens.dangerDot,
                            ),
                            onPressed: () => _archiveOrRestore(g, isDel),
                          ),
                      ],
                    ),
                  ),
                ],
              );
            }).toList(),
            footer: ScPagerBar(
              offset: _offset,
              limit: _limit,
              total: _total,
              currentCount: _items.length,
              onPrevious: () {
                setState(() => _offset = (_offset - _limit).clamp(0, _total));
                _load();
              },
              onNext: () {
                setState(() => _offset += _limit);
                _load();
              },
            ),
          ),
      ],
    );
  }
}

class _GroupEditorDialog extends StatefulWidget {
  final Map<String, dynamic>? existing;
  final List<Map<String, dynamic>> branches;
  final List<Map<String, dynamic>> officers;
  final SystemAdminApiService api;
  final void Function(String message) onSaved;

  const _GroupEditorDialog({
    required this.existing,
    required this.branches,
    required this.officers,
    required this.api,
    required this.onSaved,
  });

  @override
  State<_GroupEditorDialog> createState() => _GroupEditorDialogState();
}

class _GroupEditorDialogState extends State<_GroupEditorDialog> {
  late final TextEditingController _nameCtrl;
  late final TextEditingController _numCtrl;
  late final TextEditingController _leaderCtrl;
  late String _branchId;
  String? _officerId;
  late String _meetingDay;
  late String _status;
  bool _cascadeMembers = true;
  bool _saving = false;
  String? _error;

  bool get _isEdit => widget.existing != null;

  static const _meetingDays = [
    'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Daily', 'Monthly',
  ];

  @override
  void initState() {
    super.initState();
    final g = widget.existing ?? {};
    _nameCtrl = TextEditingController(text: g['name']?.toString() ?? '');
    _numCtrl = TextEditingController(text: g['group_number']?.toString() ?? '');
    _leaderCtrl = TextEditingController(text: g['leader_name']?.toString() ?? '');
    _branchId = g['branch_id']?.toString().isNotEmpty == true
        ? g['branch_id'].toString()
        : (widget.branches.isNotEmpty ? widget.branches.first['branch_id'].toString() : '');
    _officerId = g['officer_id']?.toString().isNotEmpty == true ? g['officer_id'].toString() : null;
    final md = g['meeting_day']?.toString() ?? 'Monday';
    _meetingDay = _meetingDays.contains(md) ? md : 'Monday';
    _status = g['status']?.toString() == 'Inactive' ? 'Inactive' : 'Active';
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _numCtrl.dispose();
    _leaderCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_nameCtrl.text.trim().isEmpty || _branchId.isEmpty) {
      setState(() => _error = 'Group name and branch are required.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    final payload = <String, dynamic>{
      'name': _nameCtrl.text.trim(),
      'group_number': _numCtrl.text.trim().isNotEmpty ? _numCtrl.text.trim() : null,
      'meeting_day': _meetingDay,
      'branch_id': _branchId,
      'officer_id': _officerId,
      'leader_name': _leaderCtrl.text.trim().isNotEmpty ? _leaderCtrl.text.trim() : null,
      'status': _status,
      if (_isEdit) 'cascade_members_officer': _cascadeMembers,
    };

    try {
      final res = _isEdit
          ? await widget.api.updateGroup(widget.existing!['group_id'].toString(), payload)
          : await widget.api.createGroup(payload);
      widget.onSaved(res['message']?.toString() ?? 'Group saved.');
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
    final branchOfficers = widget.officers.where((o) => o['branch_id']?.toString() == _branchId).toList();
    if (_officerId != null && !branchOfficers.any((o) => o['id']?.toString() == _officerId)) {
      _officerId = null;
    }

    return AlertDialog(
      title: Text(_isEdit ? 'Edit Group' : 'Create Group'),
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
              Row(
                children: [
                  Expanded(
                    flex: 2,
                    child: TextField(controller: _nameCtrl, decoration: const InputDecoration(labelText: 'Group Name', border: OutlineInputBorder())),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: TextField(controller: _numCtrl, decoration: const InputDecoration(labelText: 'Group #', border: OutlineInputBorder())),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              DropdownButtonFormField<String>(
                value: _branchId.isNotEmpty ? _branchId : null,
                decoration: const InputDecoration(labelText: 'Branch', border: OutlineInputBorder()),
                items: widget.branches.map((b) => DropdownMenuItem(value: b['branch_id'].toString(), child: Text(b['name'].toString()))).toList(),
                onChanged: (v) {
                  if (v != null) {
                    setState(() {
                      _branchId = v;
                      _officerId = null;
                    });
                  }
                },
              ),
              const SizedBox(height: 10),
              DropdownButtonFormField<String?>(
                value: _officerId,
                decoration: const InputDecoration(labelText: 'Assigned Credit Officer', border: OutlineInputBorder()),
                items: [
                  const DropdownMenuItem<String?>(value: null, child: Text('Unassigned')),
                  ...branchOfficers.map((o) => DropdownMenuItem<String?>(
                    value: o['id'].toString(),
                    child: Text('${o['full_name']} (${o['username']})'),
                  )),
                ],
                onChanged: (v) => setState(() => _officerId = v),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: DropdownButtonFormField<String>(
                      value: _meetingDay,
                      decoration: const InputDecoration(labelText: 'Meeting Day', border: OutlineInputBorder()),
                      items: _meetingDays.map((d) => DropdownMenuItem(value: d, child: Text(d))).toList(),
                      onChanged: (v) => setState(() => _meetingDay = v ?? 'Monday'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: DropdownButtonFormField<String>(
                      value: _status,
                      decoration: const InputDecoration(labelText: 'Status', border: OutlineInputBorder()),
                      items: const [
                        DropdownMenuItem(value: 'Active', child: Text('Active')),
                        DropdownMenuItem(value: 'Inactive', child: Text('Inactive')),
                      ],
                      onChanged: (v) => setState(() => _status = v ?? 'Active'),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              TextField(controller: _leaderCtrl, decoration: const InputDecoration(labelText: 'Group Leader Name (Optional)', border: OutlineInputBorder())),
              if (_isEdit) ...[
                const SizedBox(height: 8),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  value: _cascadeMembers,
                  onChanged: (v) => setState(() => _cascadeMembers = v == true),
                  title: const Text('Update all active group members if officer or branch changes', style: TextStyle(fontSize: 12.5)),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: _saving ? null : () => Navigator.pop(context, false), child: const Text('Cancel')),
        ElevatedButton(onPressed: _saving ? null : _submit, child: Text(_saving ? 'Saving...' : 'Save Group')),
      ],
    );
  }
}

// =============================================================================
// TAB 5: MEMBERS MANAGEMENT (CLIENTS, MEMBERSHIPS & LIFECYCLE STATUS)
// =============================================================================
class ScMembersTab extends ConsumerStatefulWidget {
  final bool isSuperAdmin;
  final List<Map<String, dynamic>> branches;
  final List<Map<String, dynamic>> officers;
  final List<Map<String, dynamic>> statuses;
  final void Function(String message, {bool isError}) onFlash;

  const ScMembersTab({
    super.key,
    required this.isSuperAdmin,
    required this.branches,
    required this.officers,
    required this.statuses,
    required this.onFlash,
  });

  @override
  ConsumerState<ScMembersTab> createState() => _ScMembersTabState();
}

class _ScMembersTabState extends ConsumerState<ScMembersTab> {
  final _searchCtrl = TextEditingController();
  String _branchFilter = 'ALL';
  String _statusFilter = 'ALL';
  bool _showArchived = false;
  bool _loading = true;
  String? _error;
  int _offset = 0;
  static const int _limit = 50;

  List<Map<String, dynamic>> _items = [];
  List<Map<String, dynamic>> _allGroups = [];
  int _total = 0;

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
      final api = ref.read(systemAdminApiServiceProvider);
      final results = await Future.wait([
        api.listMembers(
          branchId: _branchFilter,
          status: _statusFilter,
          search: _searchCtrl.text.trim(),
          includeDeleted: widget.isSuperAdmin && _showArchived,
          limit: _limit,
          offset: _offset,
        ),
        api.listGroups(limit: 200),
      ]);
      final memRes = results[0];
      final grpRes = results[1];
      if (!mounted) return;
      setState(() {
        _items = (memRes['items'] as List<dynamic>? ?? const []).whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
        _total = (memRes['total'] as num?)?.toInt() ?? _items.length;
        _allGroups = (grpRes['items'] as List<dynamic>? ?? const []).whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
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

  Future<void> _openMemberModal(Map<String, dynamic> member) async {
    final saved = await showDialog<bool>(
      context: context,
      builder: (_) => _MemberManagerDialog(
        member: member,
        isSuperAdmin: widget.isSuperAdmin,
        branches: widget.branches,
        groups: _allGroups,
        officers: widget.officers,
        statuses: widget.statuses,
        api: ref.read(systemAdminApiServiceProvider),
        onSaved: (msg) => widget.onFlash(msg),
      ),
    );
    if (saved == true) await _load();
  }

  Future<void> _archiveOrRestore(Map<String, dynamic> member, bool restore) async {
    final cid = member['client_id']?.toString() ?? '';
    final name = member['name']?.toString() ?? 'Member';
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(restore ? 'Restore Member' : 'Archive Member'),
        content: Text(
          restore
              ? 'Restore "$name" back to active client directories?'
              : 'Archive "$name"? Members with pending or active loans cannot be archived.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          ElevatedButton(onPressed: () => Navigator.pop(ctx, true), child: Text(restore ? 'Restore' : 'Archive')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      final api = ref.read(systemAdminApiServiceProvider);
      if (restore) {
        await api.restoreMember(cid);
        widget.onFlash('Restored member "$name".');
      } else {
        await api.deleteMember(cid);
        widget.onFlash('Archived member "$name".');
      }
      await _load();
    } catch (e) {
      widget.onFlash(AppErrorDetails.from(e).message, isError: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = IcareSurfaceTokens.of(context);
    ref.listen<int>(systemControlRefreshSignalProvider, (p, n) {
      if (n != p) _load();
    });

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ScToolbar(
          searchController: _searchCtrl,
          searchHint: 'Search member name, code, or phone...',
          onSearchSubmitted: () {
            setState(() => _offset = 0);
            _load();
          },
          filters: [
            ScFilterDropdown<String>(
              label: 'Branch',
              value: _branchFilter,
              items: [
                const DropdownMenuItem(value: 'ALL', child: Text('All Branches')),
                ...widget.branches.map((b) => DropdownMenuItem(value: b['branch_id'].toString(), child: Text(b['name'].toString()))),
              ],
              onChanged: (v) {
                setState(() {
                  _branchFilter = v ?? 'ALL';
                  _offset = 0;
                });
                _load();
              },
            ),
            ScFilterDropdown<String>(
              label: 'Lifecycle Status',
              value: _statusFilter,
              items: [
                const DropdownMenuItem(value: 'ALL', child: Text('All Statuses')),
                ...widget.statuses.map((s) => DropdownMenuItem(value: s['name'].toString(), child: Text(s['name'].toString()))),
              ],
              onChanged: (v) {
                setState(() {
                  _statusFilter = v ?? 'ALL';
                  _offset = 0;
                });
                _load();
              },
            ),
            if (widget.isSuperAdmin)
              FilterChip(
                label: const Text('Show Archived', style: TextStyle(fontSize: 12.5)),
                selected: _showArchived,
                onSelected: (v) {
                  setState(() {
                    _showArchived = v;
                    _offset = 0;
                  });
                  _load();
                },
              ),
          ],
          actions: [
            ElevatedButton.icon(
              onPressed: () {
                setState(() => _offset = 0);
                _load();
              },
              icon: const Icon(Icons.search, size: 17),
              label: const Text('Apply Filter'),
            ),
          ],
        ),
        const SizedBox(height: 12),
        if (_loading)
          const IcareDashboardSkeleton()
        else if (_error != null)
          ScEmptyState(icon: Icons.error_outline, title: 'Unable to Load Members', subtitle: _error!)
        else if (_items.isEmpty)
          const ScEmptyState(icon: Icons.person_search_outlined, title: 'No Members Match Filters', subtitle: 'Try clearing your search or status filter.')
        else
          ScTableCard(
            columns: const [
              DataColumn(label: Text('Code')),
              DataColumn(label: Text('Member Name')),
              DataColumn(label: Text('Phone')),
              DataColumn(label: Text('Branch')),
              DataColumn(label: Text('Group')),
              DataColumn(label: Text('Officer')),
              DataColumn(label: Text('Status')),
              DataColumn(label: Text('Active Loans')),
              DataColumn(label: Text('Actions')),
            ],
            rows: _items.map((m) {
              final isDel = m['is_deleted'] == true;
              final actLoans = (m['active_loans_count'] as num?)?.toInt() ?? 0;
              return DataRow(
                cells: [
                  DataCell(Text(m['client_code']?.toString().isNotEmpty == true ? m['client_code'].toString() : '-', style: TextStyle(fontWeight: FontWeight.w600, color: tokens.textSecondary, fontSize: 12))),
                  DataCell(Text(m['name']?.toString() ?? '', style: TextStyle(fontWeight: FontWeight.w700, color: tokens.textPrimary))),
                  DataCell(Text(m['phone']?.toString().isNotEmpty == true ? m['phone'].toString() : '-', style: TextStyle(color: tokens.textSecondary))),
                  DataCell(Text(m['branch_name']?.toString() ?? '', style: TextStyle(color: tokens.textSecondary))),
                  DataCell(Text(m['group_name']?.toString() ?? '', style: TextStyle(color: tokens.textPrimary))),
                  DataCell(Text(m['officer_name']?.toString() ?? '', style: TextStyle(color: tokens.textSecondary))),
                  DataCell(IcareStatusBadge.fromStatus(isDel ? 'Archived' : (m['status']?.toString() ?? 'Registered'))),
                  DataCell(Text('$actLoans', style: TextStyle(fontWeight: FontWeight.w700, color: actLoans > 0 ? tokens.infoText : tokens.textMuted))),
                  DataCell(
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        TextButton.icon(
                          onPressed: isDel ? null : () => _openMemberModal(m),
                          icon: const Icon(Icons.manage_accounts_outlined, size: 15),
                          label: const Text('Manage'),
                        ),
                        if (widget.isSuperAdmin)
                          IconButton(
                            tooltip: isDel ? 'Restore Member' : 'Archive Member',
                            icon: Icon(
                              isDel ? Icons.restore_from_trash_outlined : Icons.archive_outlined,
                              size: 18,
                              color: isDel ? tokens.successDot : tokens.dangerDot,
                            ),
                            onPressed: () => _archiveOrRestore(m, isDel),
                          ),
                      ],
                    ),
                  ),
                ],
              );
            }).toList(),
            footer: ScPagerBar(
              offset: _offset,
              limit: _limit,
              total: _total,
              currentCount: _items.length,
              onPrevious: () {
                setState(() => _offset = (_offset - _limit).clamp(0, _total));
                _load();
              },
              onNext: () {
                setState(() => _offset += _limit);
                _load();
              },
            ),
          ),
      ],
    );
  }
}

class _MemberManagerDialog extends StatefulWidget {
  final Map<String, dynamic> member;
  final bool isSuperAdmin;
  final List<Map<String, dynamic>> branches;
  final List<Map<String, dynamic>> groups;
  final List<Map<String, dynamic>> officers;
  final List<Map<String, dynamic>> statuses;
  final SystemAdminApiService api;
  final void Function(String message) onSaved;

  const _MemberManagerDialog({
    required this.member,
    required this.isSuperAdmin,
    required this.branches,
    required this.groups,
    required this.officers,
    required this.statuses,
    required this.api,
    required this.onSaved,
  });

  @override
  State<_MemberManagerDialog> createState() => _MemberManagerDialogState();
}

class _MemberManagerDialogState extends State<_MemberManagerDialog> {
  late final TextEditingController _nameCtrl;
  late final TextEditingController _nickCtrl;
  late final TextEditingController _phoneCtrl;
  late final TextEditingController _addrCtrl;
  late final TextEditingController _bizCtrl;
  late final TextEditingController _idNumCtrl;
  late final TextEditingController _guarNameCtrl;
  late final TextEditingController _guarPhoneCtrl;
  late final TextEditingController _statusReasonCtrl;

  late String _branchId;
  String? _groupId;
  String? _officerId;
  late String _initialStatus;
  late String _targetStatus;

  bool _loadingDetail = true;
  bool _saving = false;
  String? _error;
  List<Map<String, dynamic>> _loans = [];
  List<Map<String, dynamic>> _normalizedGuarantors = [];
  List<Map<String, dynamic>> _documents = [];

  static const _manualTargets = <String>{
    'Inactive (Savings Only)',
    'Closed',
    'Suspended',
    'Registered',
  };

  @override
  void initState() {
    super.initState();
    final m = widget.member;
    _nameCtrl = TextEditingController(text: m['name']?.toString() ?? '');
    _nickCtrl = TextEditingController(text: m['nickname']?.toString() ?? '');
    _phoneCtrl = TextEditingController(text: m['phone']?.toString() ?? '');
    _addrCtrl = TextEditingController(text: m['address']?.toString() ?? '');
    _bizCtrl = TextEditingController(text: m['business_type']?.toString() ?? '');
    _idNumCtrl = TextEditingController(text: m['id_number']?.toString() ?? '');
    _guarNameCtrl = TextEditingController();
    _guarPhoneCtrl = TextEditingController();
    _statusReasonCtrl = TextEditingController();

    _branchId = m['branch_id']?.toString() ?? '';
    _groupId = m['group_id']?.toString();
    _officerId = m['officer_id']?.toString();
    _initialStatus = m['status']?.toString() ?? 'Registered';
    _targetStatus = _initialStatus;
    _loadDetail();
  }

  @override
  void dispose() {
    for (final c in [_nameCtrl, _nickCtrl, _phoneCtrl, _addrCtrl, _bizCtrl, _idNumCtrl, _guarNameCtrl, _guarPhoneCtrl, _statusReasonCtrl]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _loadDetail() async {
    final cid = widget.member['client_id'].toString();
    try {
      final res = await widget.api.getMemberDetail(cid);
      Map<String, dynamic> gRes = const {};
      Map<String, dynamic> dRes = const {};
      try {
        gRes = await widget.api.getMemberGuarantors(cid);
      } catch (_) {}
      try {
        dRes = await widget.api.getMemberDocuments(cid);
      } catch (_) {}

      final guar = (res['guarantor'] as Map?)?.cast<String, dynamic>() ?? {};
      final loans = (res['loans'] as List<dynamic>? ?? const []).whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
      final normGuars = (gRes['normalized_guarantors'] as List<dynamic>? ?? const [])
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
      final docs = (dRes['documents'] as List<dynamic>? ?? const [])
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
      if (!mounted) return;
      setState(() {
        _guarNameCtrl.text = guar['full_name']?.toString() ?? guar['name']?.toString() ?? '';
        _guarPhoneCtrl.text = guar['phone']?.toString() ?? '';
        _loans = loans;
        _normalizedGuarantors = normGuars;
        _documents = docs;
        _loadingDetail = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loadingDetail = false);
    }
  }

  Future<void> _openEditGuarantorDialog(Map<String, dynamic> g) async {
    final nameCtrl = TextEditingController(text: g['name']?.toString() ?? '');
    final phoneCtrl = TextEditingController(text: g['phone']?.toString() ?? '');
    final addrCtrl = TextEditingController(text: g['address']?.toString() ?? '');
    final occCtrl = TextEditingController(text: g['occupation']?.toString() ?? '');
    final idCtrl = TextEditingController(text: g['id_number']?.toString() ?? '');
    bool busy = false;
    String? err;

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          title: const Text('Edit Linked Guarantor'),
          content: SizedBox(
            width: 440,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (err != null) Text(err!, style: const TextStyle(color: Colors.red, fontSize: 12.5)),
                  TextField(controller: nameCtrl, decoration: const InputDecoration(labelText: 'Full Name', border: OutlineInputBorder())),
                  const SizedBox(height: 8),
                  TextField(controller: phoneCtrl, decoration: const InputDecoration(labelText: 'Phone', border: OutlineInputBorder())),
                  const SizedBox(height: 8),
                  TextField(controller: addrCtrl, decoration: const InputDecoration(labelText: 'Address', border: OutlineInputBorder())),
                  const SizedBox(height: 8),
                  TextField(controller: occCtrl, decoration: const InputDecoration(labelText: 'Occupation', border: OutlineInputBorder())),
                  const SizedBox(height: 8),
                  TextField(controller: idCtrl, decoration: const InputDecoration(labelText: 'ID Number', border: OutlineInputBorder())),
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
                      if (nameCtrl.text.trim().isEmpty) {
                        setS(() => err = 'Guarantor name is required.');
                        return;
                      }
                      setS(() => busy = true);
                      try {
                        await widget.api.updateGuarantor(g['guarantor_id'].toString(), {
                          'name': nameCtrl.text.trim(),
                          'phone': phoneCtrl.text.trim(),
                          'address': addrCtrl.text.trim(),
                          'occupation': occCtrl.text.trim(),
                          'id_number': idCtrl.text.trim(),
                        });
                        if (ctx.mounted) Navigator.pop(ctx, true);
                      } catch (e) {
                        setS(() {
                          err = AppErrorDetails.from(e).message;
                          busy = false;
                        });
                      }
                    },
              child: Text(busy ? 'Saving...' : 'Save Guarantor'),
            ),
          ],
        ),
      ),
    );
    for (final c in [nameCtrl, phoneCtrl, addrCtrl, occCtrl, idCtrl]) {
      c.dispose();
    }
    if (saved == true) {
      widget.onSaved('Updated linked guarantor details.');
      await _loadDetail();
    }
  }

  Future<void> _deleteStorageDoc(Map<String, dynamic> doc) async {
    final reasonCtrl = TextEditingController();
    String? err;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          title: const Text('Remove Stored Document'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('Delete ${doc['bucket']}/${doc['path']} from storage?'),
              const SizedBox(height: 8),
              if (err != null) Text(err!, style: const TextStyle(color: Colors.red, fontSize: 12.5)),
              TextField(
                controller: reasonCtrl,
                decoration: const InputDecoration(labelText: 'Audit Reason (>= 5 chars)', border: OutlineInputBorder()),
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            ElevatedButton(
              onPressed: () {
                if (reasonCtrl.text.trim().length < 5) {
                  setS(() => err = 'Reason must be at least 5 characters.');
                  return;
                }
                Navigator.pop(ctx, true);
              },
              child: const Text('Remove'),
            ),
          ],
        ),
      ),
    );
    final reason = reasonCtrl.text.trim();
    reasonCtrl.dispose();
    if (ok != true) return;
    try {
      await widget.api.deleteStorageObject(
        bucket: doc['bucket'].toString(),
        path: doc['path'].toString(),
        reason: reason,
      );
      widget.onSaved('Removed stored KYC document cleanly.');
      await _loadDetail();
    } catch (e) {
      if (mounted) setState(() => _error = AppErrorDetails.from(e).message);
    }
  }

  List<String> get _selectableStatuses {
    final allNames = widget.statuses.map((s) => s['name'].toString()).toList();
    if (widget.isSuperAdmin) return allNames;
    return allNames.where((s) => s == _initialStatus || _manualTargets.contains(s)).toList();
  }

  Future<void> _submit() async {
    if (_nameCtrl.text.trim().isEmpty) {
      setState(() => _error = 'Member name is required.');
      return;
    }
    if (_targetStatus != _initialStatus && _statusReasonCtrl.text.trim().isEmpty) {
      setState(() => _error = 'Please enter a reason for changing the member lifecycle status.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });

    try {
      final payload = <String, dynamic>{
        'name': _nameCtrl.text.trim(),
        'nickname': _nickCtrl.text.trim(),
        'phone': _phoneCtrl.text.trim(),
        'address': _addrCtrl.text.trim(),
        'business_type': _bizCtrl.text.trim(),
        'id_number': _idNumCtrl.text.trim(),
        'branch_id': _branchId,
        'group_id': _groupId,
        'officer_id': _officerId,
        if (_guarNameCtrl.text.trim().isNotEmpty || _guarPhoneCtrl.text.trim().isNotEmpty)
          'guarantor': {
            'full_name': _guarNameCtrl.text.trim(),
            'phone': _guarPhoneCtrl.text.trim(),
          },
        if (_targetStatus != _initialStatus) ...{
          'target_status': _targetStatus,
          'status_reason': _statusReasonCtrl.text.trim(),
        },
      };
      final res = await widget.api.updateMember(widget.member['client_id'].toString(), payload);
      widget.onSaved(res['message']?.toString() ?? 'Member updated.');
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
    final branchGroups = widget.groups.where((g) => g['branch_id']?.toString() == _branchId).toList();
    final branchOfficers = widget.officers.where((o) => o['branch_id']?.toString() == _branchId).toList();
    if (_groupId != null && !branchGroups.any((g) => g['group_id']?.toString() == _groupId)) {
      _groupId = null;
    }
    if (_officerId != null && !branchOfficers.any((o) => o['id']?.toString() == _officerId)) {
      _officerId = null;
    }

    return AlertDialog(
      title: Text('Manage Member · ${widget.member['name']} (${widget.member['client_code'] ?? ''})'),
      content: SizedBox(
        width: 580,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_error != null) ...[
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(color: tokens.dangerBg, borderRadius: BorderRadius.circular(8)),
                  child: Text(_error!, style: TextStyle(color: tokens.dangerText, fontSize: 12.5)),
                ),
                const SizedBox(height: 10),
              ],
              Text('Profile & Business Details', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13, color: tokens.textSecondary)),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(flex: 2, child: TextField(controller: _nameCtrl, decoration: const InputDecoration(labelText: 'Full Name', border: OutlineInputBorder()))),
                  const SizedBox(width: 10),
                  Expanded(child: TextField(controller: _nickCtrl, decoration: const InputDecoration(labelText: 'Nickname', border: OutlineInputBorder()))),
                ],
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(child: TextField(controller: _phoneCtrl, decoration: const InputDecoration(labelText: 'Phone Number', border: OutlineInputBorder()))),
                  const SizedBox(width: 10),
                  Expanded(child: TextField(controller: _bizCtrl, decoration: const InputDecoration(labelText: 'Business Type', border: OutlineInputBorder()))),
                  const SizedBox(width: 10),
                  Expanded(child: TextField(controller: _idNumCtrl, decoration: const InputDecoration(labelText: 'ID Number', border: OutlineInputBorder()))),
                ],
              ),
              const SizedBox(height: 10),
              TextField(controller: _addrCtrl, decoration: const InputDecoration(labelText: 'Residential Address', border: OutlineInputBorder())),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(child: TextField(controller: _guarNameCtrl, decoration: const InputDecoration(labelText: 'Guarantor Name', border: OutlineInputBorder()))),
                  const SizedBox(width: 10),
                  Expanded(child: TextField(controller: _guarPhoneCtrl, decoration: const InputDecoration(labelText: 'Guarantor Phone', border: OutlineInputBorder()))),
                ],
              ),
              const Divider(height: 24),
              Text('Branch, Group & Officer Assignment', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13, color: tokens.textSecondary)),
              const SizedBox(height: 8),
              DropdownButtonFormField<String>(
                value: _branchId.isNotEmpty ? _branchId : null,
                decoration: const InputDecoration(labelText: 'Branch', border: OutlineInputBorder()),
                items: widget.branches.map((b) => DropdownMenuItem(value: b['branch_id'].toString(), child: Text(b['name'].toString()))).toList(),
                onChanged: (v) {
                  if (v != null) {
                    setState(() {
                      _branchId = v;
                      _groupId = null;
                      _officerId = null;
                    });
                  }
                },
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: DropdownButtonFormField<String?>(
                      value: _groupId,
                      isExpanded: true,
                      decoration: const InputDecoration(labelText: 'Assigned Group', border: OutlineInputBorder()),
                      items: [
                        const DropdownMenuItem<String?>(value: null, child: Text('Individual (No Group)')),
                        ...branchGroups.map((g) => DropdownMenuItem<String?>(
                          value: g['group_id'].toString(),
                          child: Text('${g['name']} (#${g['group_number'] ?? '-'})', overflow: TextOverflow.ellipsis),
                        )),
                      ],
                      onChanged: (v) => setState(() => _groupId = v),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: DropdownButtonFormField<String?>(
                      value: _officerId,
                      isExpanded: true,
                      decoration: const InputDecoration(labelText: 'Assigned Officer', border: OutlineInputBorder()),
                      items: [
                        const DropdownMenuItem<String?>(value: null, child: Text('Unassigned')),
                        ...branchOfficers.map((o) => DropdownMenuItem<String?>(
                          value: o['id'].toString(),
                          child: Text(o['full_name'].toString(), overflow: TextOverflow.ellipsis),
                        )),
                      ],
                      onChanged: (v) => setState(() => _officerId = v),
                    ),
                  ),
                ],
              ),
              const Divider(height: 24),
              Text(
                widget.isSuperAdmin
                    ? 'Lifecycle Status (Super Admin Override Available)'
                    : 'Lifecycle Status',
                style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13, color: tokens.textSecondary),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: DropdownButtonFormField<String>(
                      value: _selectableStatuses.contains(_targetStatus) ? _targetStatus : _initialStatus,
                      decoration: const InputDecoration(labelText: 'Status', border: OutlineInputBorder()),
                      items: _selectableStatuses.map((s) => DropdownMenuItem(value: s, child: Text(s))).toList(),
                      onChanged: (v) => setState(() => _targetStatus = v ?? _initialStatus),
                    ),
                  ),
                  if (_targetStatus != _initialStatus) ...[
                    const SizedBox(width: 10),
                    Expanded(
                      flex: 2,
                      child: TextField(
                        controller: _statusReasonCtrl,
                        decoration: const InputDecoration(labelText: 'Audit Reason (Required)', border: OutlineInputBorder()),
                      ),
                    ),
                  ],
                ],
              ),
              const Divider(height: 24),
              Text('Recent Loans Summary', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13, color: tokens.textSecondary)),
              const SizedBox(height: 6),
              if (_loadingDetail)
                const LinearProgressIndicator()
              else if (_loans.isEmpty)
                Text('No loan records linked to this member.', style: TextStyle(color: tokens.textMuted, fontSize: 12.5))
              else
                ..._loans.take(4).map((l) => ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: Text('${l['product_name']} (${l['product_category']})', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: tokens.textPrimary)),
                  subtitle: Text('Principal ${CurrencyFormatter.formatNaira((l['loan_amount'] as num?) ?? 0)} · Active Credit ${CurrencyFormatter.formatNaira((l['active_credit'] as num?) ?? 0)} · ${l['date']}', style: TextStyle(fontSize: 11.5, color: tokens.textMuted)),
                  trailing: IcareStatusBadge.fromStatus(l['status']?.toString() ?? ''),
                )),
              if (_normalizedGuarantors.isNotEmpty) ...[
                const Divider(height: 24),
                Text('Linked Guarantors', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13, color: tokens.textSecondary)),
                const SizedBox(height: 6),
                ..._normalizedGuarantors.map((g) => ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: Text('${g['name']} (${g['relationship']?.toString().isNotEmpty == true ? g['relationship'] : 'Guarantor'})', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: tokens.textPrimary)),
                      subtitle: Text('Phone: ${g['phone'] ?? '-'} · ID: ${g['id_number'] ?? '-'}', style: TextStyle(fontSize: 11.5, color: tokens.textMuted)),
                      trailing: TextButton(
                        onPressed: () => _openEditGuarantorDialog(g),
                        child: const Text('Edit'),
                      ),
                    )),
              ],
              if (_documents.isNotEmpty) ...[
                const Divider(height: 24),
                Text('KYC & Verification Documents', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13, color: tokens.textSecondary)),
                const SizedBox(height: 6),
                ..._documents.map((doc) => ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: Text(doc['label']?.toString() ?? 'Document', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: tokens.textPrimary)),
                      subtitle: Text('${doc['bucket'] ?? 'storage'}/${doc['path'] ?? ''}', overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 11.5, color: tokens.textMuted)),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          TextButton(
                            onPressed: (doc['signed_url']?.toString().isNotEmpty == true)
                                ? () async {
                                    await Clipboard.setData(ClipboardData(text: doc['signed_url'].toString()));
                                    widget.onSaved('Copied signed URL for ${doc['label']}.');
                                  }
                                : null,
                            child: const Text('Copy URL'),
                          ),
                          if (widget.isSuperAdmin && doc['bucket'] != null && doc['path'] != null)
                            IconButton(
                              tooltip: 'Remove Stored Document',
                              icon: Icon(Icons.delete_outline, size: 17, color: tokens.dangerDot),
                              onPressed: () => _deleteStorageDoc(doc),
                            ),
                        ],
                      ),
                    )),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: _saving ? null : () => Navigator.pop(context, false), child: const Text('Cancel')),
        ElevatedButton(onPressed: _saving ? null : _submit, child: Text(_saving ? 'Saving...' : 'Save Changes')),
      ],
    );
  }
}
