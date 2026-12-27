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

// =============================================================================
// TAB 8: LOANS NON-FINANCIAL METADATA, SCHEDULE SHIFT & BATCH JOBS
// =============================================================================
class ScLoansSchedulesTab extends ConsumerStatefulWidget {
  final bool isSuperAdmin;
  final List<Map<String, dynamic>> branches;
  final List<Map<String, dynamic>> officers;
  final void Function(String message, {bool isError}) onFlash;

  const ScLoansSchedulesTab({
    super.key,
    required this.isSuperAdmin,
    required this.branches,
    required this.officers,
    required this.onFlash,
  });

  @override
  ConsumerState<ScLoansSchedulesTab> createState() => _ScLoansSchedulesTabState();
}

class _ScLoansSchedulesTabState extends ConsumerState<ScLoansSchedulesTab> {
  final _searchCtrl = TextEditingController();
  String _branchFilter = 'ALL';
  String _statusFilter = 'ALL';
  bool _loading = true;
  String? _error;
  List<Map<String, dynamic>> _items = [];
  int _total = 0;
  int _offset = 0;
  static const int _limit = 40;

  // Super Admin Schedule Shift State
  String _shiftBranchId = '';
  String? _shiftGroupId;
  String? _shiftMeetingDay;
  final _fromDateCtrl = TextEditingController(text: DateTime.now().toIso8601String().substring(0, 10));
  final _shiftReasonCtrl = TextEditingController();
  bool _shifting = false;
  List<Map<String, dynamic>> _shiftDiffs = [];
  int _shiftAffectedCount = 0;
  bool _hasShiftPreview = false;
  List<Map<String, dynamic>> _branchGroups = [];

  // Super Admin Batch Jobs State
  String _batchBranchId = 'ALL';
  final _lapsDaysCtrl = TextEditingController(text: '90');
  bool _batchBusy = false;
  List<Map<String, dynamic>> _lapsPreview = [];

  // Super Admin Overdue & Ledger Sync Sweep State
  bool _sweepBusy = false;
  Map<String, dynamic>? _sweepPreview;
  List<Map<String, dynamic>> _sweepHistory = [];

  @override
  void initState() {
    super.initState();
    if (widget.branches.isNotEmpty) {
      _shiftBranchId = widget.branches.first['branch_id'].toString();
      _loadGroupsForShiftBranch();
    }
    _loadLoans();
    if (widget.isSuperAdmin) {
      _loadSweepHistory();
    }
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    _fromDateCtrl.dispose();
    _shiftReasonCtrl.dispose();
    _lapsDaysCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadGroupsForShiftBranch() async {
    if (_shiftBranchId.isEmpty) return;
    try {
      final res = await ref.read(systemAdminApiServiceProvider).listGroups(branchId: _shiftBranchId, limit: 200);
      final raw = (res['items'] as List<dynamic>? ?? const []).whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
      if (!mounted) return;
      setState(() {
        _branchGroups = raw;
        _shiftGroupId = null;
      });
    } catch (_) {}
  }

  Future<void> _loadLoans() async {
    if (!mounted) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final res = await ref.read(systemAdminApiServiceProvider).listLoans(
            branchId: _branchFilter,
            status: _statusFilter,
            search: _searchCtrl.text.trim(),
            limit: _limit,
            offset: _offset,
          );
      if (!mounted) return;
      setState(() {
        _items = (res['items'] as List<dynamic>? ?? const []).whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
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

  Future<void> _openEditLoanDialog(Map<String, dynamic> loan) async {
    final branchId = loan['branch_id']?.toString() ?? '';
    final branchOfficers = widget.officers.where((o) => o['branch_id']?.toString() == branchId).toList();
    String? selOfficerId = loan['officer_id']?.toString();
    if (selOfficerId != null && !branchOfficers.any((o) => o['id']?.toString() == selOfficerId)) {
      selOfficerId = null;
    }
    final notesCtrl = TextEditingController(text: loan['admin_notes']?.toString() ?? '');
    String? err;
    bool saving = false;

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          title: Text('Loan Metadata · ${loan['client_name']}'),
          content: SizedBox(
            width: 460,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (err != null) ...[
                  Text(err!, style: const TextStyle(color: Colors.red, fontSize: 12.5)),
                  const SizedBox(height: 8),
                ],
                Text(
                  'Principal ${CurrencyFormatter.formatNaira((loan['loan_amount'] as num?) ?? 0)} · Total Due ${CurrencyFormatter.formatNaira((loan['total_due'] as num?) ?? 0)} · ${loan['status']} (Financial balances are read-only).',
                  style: TextStyle(fontSize: 12, color: IcareSurfaceTokens.of(ctx).textMuted),
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<String?>(
                  value: selOfficerId,
                  isExpanded: true,
                  decoration: const InputDecoration(labelText: 'Assigned Credit Officer', border: OutlineInputBorder()),
                  items: [
                    const DropdownMenuItem<String?>(value: null, child: Text('Unassigned / Keep Current')),
                    ...branchOfficers.map((o) => DropdownMenuItem<String?>(
                          value: o['id'].toString(),
                          child: Text('${o['full_name']} (${o['username']})'),
                        )),
                  ],
                  onChanged: (v) => setS(() => selOfficerId = v),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: notesCtrl,
                  minLines: 2,
                  maxLines: 4,
                  decoration: const InputDecoration(labelText: 'Supervisory Notes', border: OutlineInputBorder()),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: saving ? null : () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            ElevatedButton(
              onPressed: saving
                  ? null
                  : () async {
                      setS(() => saving = true);
                      try {
                        await ref.read(systemAdminApiServiceProvider).updateLoanMetadata(
                              loan['loan_id'].toString(),
                              officerId: selOfficerId,
                              notes: notesCtrl.text.trim(),
                            );
                        if (ctx.mounted) Navigator.pop(ctx, true);
                      } catch (e) {
                        setS(() {
                          err = AppErrorDetails.from(e).message;
                          saving = false;
                        });
                      }
                    },
              child: Text(saving ? 'Saving...' : 'Save Metadata'),
            ),
          ],
        ),
      ),
    );
    notesCtrl.dispose();
    if (saved == true) {
      widget.onFlash('Updated loan supervisory metadata.');
      await _loadLoans();
    }
  }

  Future<void> _runScheduleShift({required bool dryRun}) async {
    if (_shiftBranchId.isEmpty) return;
    if (!dryRun && _shiftReasonCtrl.text.trim().length < 10) {
      widget.onFlash('Enter a justification (at least 10 characters) before applying the schedule shift.', isError: true);
      return;
    }
    setState(() => _shifting = true);
    try {
      final res = await ref.read(systemAdminApiServiceProvider).shiftLoanSchedule(
            branchId: _shiftBranchId,
            fromDate: _fromDateCtrl.text.trim(),
            groupId: _shiftGroupId,
            targetMeetingDay: _shiftMeetingDay,
            reason: _shiftReasonCtrl.text.trim(),
            dryRun: dryRun,
          );
      if (!mounted) return;
      setState(() {
        _shiftDiffs = (res['diffs'] as List<dynamic>? ?? const []).whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
        _shiftAffectedCount = (res['affected_count'] as num?)?.toInt() ?? _shiftDiffs.length;
        _hasShiftPreview = dryRun;
        _shifting = false;
      });
      widget.onFlash(res['message']?.toString() ?? 'Schedule operation finished.');
      if (!dryRun) {
        _shiftReasonCtrl.clear();
        await _loadLoans();
      }
    } catch (e) {
      if (mounted) setState(() => _shifting = false);
      widget.onFlash(AppErrorDetails.from(e).message, isError: true);
    }
  }

  Future<void> _runLapsPreview() async {
    final days = int.tryParse(_lapsDaysCtrl.text.trim()) ?? 90;
    setState(() => _batchBusy = true);
    try {
      final res = await ref.read(systemAdminApiServiceProvider).previewLapsSweep(branchId: _batchBranchId, thresholdDays: days);
      if (!mounted) return;
      final items = (res['items'] as List<dynamic>? ?? const []).whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
      setState(() {
        _lapsPreview = items;
        _batchBusy = false;
      });
      widget.onFlash('Found ${items.length} eligible inactive savings balance(s) for transfer.');
    } catch (e) {
      if (mounted) setState(() => _batchBusy = false);
      widget.onFlash(AppErrorDetails.from(e).message, isError: true);
    }
  }

  Future<void> _runLapsExecute() async {
    final days = int.tryParse(_lapsDaysCtrl.text.trim()) ?? 90;
    setState(() => _batchBusy = true);
    try {
      final res = await ref.read(systemAdminApiServiceProvider).executeLapsSweep(branchId: _batchBranchId, thresholdDays: days);
      if (!mounted) return;
      setState(() {
        _lapsPreview = [];
        _batchBusy = false;
      });
      widget.onFlash(res['message']?.toString() ?? 'LAPS sweep completed.');
    } catch (e) {
      if (mounted) setState(() => _batchBusy = false);
      widget.onFlash(AppErrorDetails.from(e).message, isError: true);
    }
  }

  Future<void> _runDefaulterEval() async {
    setState(() => _batchBusy = true);
    try {
      final res = await ref.read(systemAdminApiServiceProvider).evaluateDefaulters(branchId: _batchBranchId);
      if (!mounted) return;
      setState(() => _batchBusy = false);
      widget.onFlash(res['message']?.toString() ?? 'Defaulter evaluation completed.');
      await _loadLoans();
    } catch (e) {
      if (mounted) setState(() => _batchBusy = false);
      widget.onFlash(AppErrorDetails.from(e).message, isError: true);
    }
  }

  Future<void> _loadSweepHistory() async {
    try {
      final rows = await ref.read(systemAdminApiServiceProvider).getOverdueSweepHistory(limit: 5);
      if (!mounted) return;
      setState(() => _sweepHistory = rows);
    } catch (_) {
      // Non-blocking history read; keep empty list on transient error.
    }
  }

  String _formatSweepTrigger(String raw) {
    switch (raw.toUpperCase()) {
      case 'NIGHTLY_CRON_FAILSAFE':
        return 'Nightly Failsafe';
      case 'SUPER_ADMIN_MANUAL':
        return 'Super Admin';
      default:
        return raw.replaceAll('_', ' ').trim();
    }
  }

  String _selectedBatchBranchLabel() {
    if (_batchBranchId == 'ALL') return 'All Branches';
    final match = widget.branches.where((b) => b['branch_id'].toString() == _batchBranchId);
    if (match.isNotEmpty) return match.first['name'].toString();
    return 'Selected Branch';
  }

  Future<void> _runOverdueSweep({required bool dryRun}) async {
    if (!dryRun) {
      final scopeLabel = _selectedBatchBranchLabel();
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Confirm Overdue & Ledger Sync'),
          content: Text(
            'Scope: $scopeLabel\n\n'
            'This will mark past-due unpaid installments as overdue, update defaulter statuses '
            '(3 or more missed installments), log missed meetings, and reclassify overdue loan '
            'balances without changing Vault Cash.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('Cancel'),
            ),
            ElevatedButton(
              key: const ValueKey<String>('sc_btn_confirm_overdue_sweep'),
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('Run Sync'),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
    }

    setState(() => _sweepBusy = true);
    try {
      final res = await ref.read(systemAdminApiServiceProvider).runOverdueSweep(
            branchId: _batchBranchId,
            dryRun: dryRun,
            includeGlReclassification: true,
          );
      if (!mounted) return;
      setState(() {
        _sweepBusy = false;
        _sweepPreview = dryRun ? res : null;
      });
      final msg = res['message']?.toString() ??
          (dryRun ? 'Overdue sweep preview ready.' : 'Overdue and ledger sync completed.');
      widget.onFlash(msg);
      if (!dryRun) {
        await _loadLoans();
        await _loadSweepHistory();
      }
    } catch (e) {
      if (mounted) setState(() => _sweepBusy = false);
      widget.onFlash(AppErrorDetails.from(e).message, isError: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = IcareSurfaceTokens.of(context);
    ref.listen<int>(systemControlRefreshSignalProvider, (p, n) {
      if (n != p) _loadLoans();
    });

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ScToolbar(
          searchController: _searchCtrl,
          searchHint: 'Search member name, code, or loan ID...',
          onSearchSubmitted: () {
            setState(() => _offset = 0);
            _loadLoans();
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
                _loadLoans();
              },
            ),
            ScFilterDropdown<String>(
              label: 'Status',
              value: _statusFilter,
              items: const [
                DropdownMenuItem(value: 'ALL', child: Text('All Statuses')),
                DropdownMenuItem(value: 'Active', child: Text('Active')),
                DropdownMenuItem(value: 'Pending', child: Text('Pending')),
                DropdownMenuItem(value: 'Defaulter', child: Text('Defaulter')),
                DropdownMenuItem(value: 'Completed', child: Text('Completed')),
              ],
              onChanged: (v) {
                setState(() {
                  _statusFilter = v ?? 'ALL';
                  _offset = 0;
                });
                _loadLoans();
              },
            ),
          ],
          actions: [
            ElevatedButton.icon(
              onPressed: _loadLoans,
              icon: const Icon(Icons.search, size: 17),
              label: const Text('Query'),
            ),
          ],
        ),
        const SizedBox(height: 12),
        if (_loading)
          const IcareDashboardSkeleton()
        else if (_error != null)
          ScEmptyState(icon: Icons.error_outline, title: 'Unable to Load Loans', subtitle: _error!)
        else if (_items.isEmpty)
          const ScEmptyState(icon: Icons.receipt_long_outlined, title: 'No Matching Loans', subtitle: 'Adjust branch, status, or search filters.')
        else
          ScTableCard(
            columns: const [
              DataColumn(label: Text('Code')),
              DataColumn(label: Text('Member')),
              DataColumn(label: Text('Branch')),
              DataColumn(label: Text('Product')),
              DataColumn(label: Text('Officer')),
              DataColumn(label: Text('Principal')),
              DataColumn(label: Text('Active Credit')),
              DataColumn(label: Text('Status')),
              DataColumn(label: Text('Action')),
            ],
            rows: _items.map((l) {
              return DataRow(
                cells: [
                  DataCell(Text(l['client_code']?.toString() ?? '-', style: TextStyle(fontSize: 12, color: tokens.textSecondary))),
                  DataCell(Text(l['client_name']?.toString() ?? '', style: TextStyle(fontWeight: FontWeight.w700, color: tokens.textPrimary))),
                  DataCell(Text(l['branch_name']?.toString() ?? '', style: TextStyle(color: tokens.textSecondary))),
                  DataCell(Text(l['product_name']?.toString() ?? '', style: TextStyle(color: tokens.textSecondary))),
                  DataCell(Text(l['officer_name']?.toString() ?? '', style: TextStyle(color: tokens.textPrimary))),
                  DataCell(Text(CurrencyFormatter.formatNaira((l['loan_amount'] as num?) ?? 0), style: TextStyle(color: tokens.textPrimary))),
                  DataCell(Text(CurrencyFormatter.formatNaira((l['active_credit'] as num?) ?? 0), style: TextStyle(fontWeight: FontWeight.w700, color: tokens.brandPrimary))),
                  DataCell(IcareStatusBadge.fromStatus(l['status']?.toString() ?? '')),
                  DataCell(
                    TextButton.icon(
                      onPressed: () => _openEditLoanDialog(l),
                      icon: const Icon(Icons.edit_outlined, size: 15),
                      label: const Text('Metadata'),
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
                _loadLoans();
              },
              onNext: () {
                setState(() => _offset += _limit);
                _loadLoans();
              },
            ),
          ),
        if (widget.isSuperAdmin) ...[
          const SizedBox(height: 18),
          IcareCard(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Repayment Schedule Alignment & Holiday Shift (Super Admin)', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800, color: tokens.textPrimary)),
                const SizedBox(height: 4),
                Text(
                  'Shifts only future unpaid pending installments away from holidays or closures, or realigns them to a target meeting weekday.',
                  style: TextStyle(fontSize: 12, color: tokens.textMuted),
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    if (widget.branches.isNotEmpty)
                      ScFilterDropdown<String>(
                        label: 'Branch',
                        value: widget.branches.any((b) => b['branch_id'].toString() == _shiftBranchId)
                            ? _shiftBranchId
                            : widget.branches.first['branch_id'].toString(),
                        items: widget.branches.map((b) => DropdownMenuItem(value: b['branch_id'].toString(), child: Text(b['name'].toString()))).toList(),
                        onChanged: (v) {
                          if (v != null) {
                            setState(() {
                              _shiftBranchId = v;
                              _hasShiftPreview = false;
                              _shiftDiffs = [];
                            });
                            _loadGroupsForShiftBranch();
                          }
                        },
                      ),
                    ScFilterDropdown<String?>(
                      label: 'Group (Optional)',
                      value: _shiftGroupId,
                      items: [
                        const DropdownMenuItem<String?>(value: null, child: Text('All Groups in Branch')),
                        ..._branchGroups.map((g) => DropdownMenuItem<String?>(value: g['group_id'].toString(), child: Text(g['name'].toString()))),
                      ],
                      onChanged: (v) => setState(() {
                        _shiftGroupId = v;
                        _hasShiftPreview = false;
                      }),
                    ),
                    ScFilterDropdown<String?>(
                      label: 'Meeting Weekday (Optional)',
                      value: _shiftMeetingDay,
                      items: const [
                        DropdownMenuItem<String?>(value: null, child: Text('Keep Existing Weekday')),
                        DropdownMenuItem<String?>(value: 'Monday', child: Text('Monday')),
                        DropdownMenuItem<String?>(value: 'Tuesday', child: Text('Tuesday')),
                        DropdownMenuItem<String?>(value: 'Wednesday', child: Text('Wednesday')),
                        DropdownMenuItem<String?>(value: 'Thursday', child: Text('Thursday')),
                        DropdownMenuItem<String?>(value: 'Friday', child: Text('Friday')),
                      ],
                      onChanged: (v) => setState(() {
                        _shiftMeetingDay = v;
                        _hasShiftPreview = false;
                      }),
                    ),
                    SizedBox(
                      width: 170,
                      child: TextField(
                        controller: _fromDateCtrl,
                        decoration: const InputDecoration(labelText: 'From Date (YYYY-MM-DD)', isDense: true, border: OutlineInputBorder()),
                      ),
                    ),
                    SizedBox(
                      width: 260,
                      child: TextField(
                        controller: _shiftReasonCtrl,
                        decoration: const InputDecoration(labelText: 'Audit Justification (>= 10 chars)', isDense: true, border: OutlineInputBorder()),
                      ),
                    ),
                    OutlinedButton.icon(
                      onPressed: _shifting ? null : () => _runScheduleShift(dryRun: true),
                      icon: const Icon(Icons.preview_outlined, size: 17),
                      label: const Text('Preview Shift'),
                    ),
                    ElevatedButton.icon(
                      onPressed: (_shifting || !_hasShiftPreview || _shiftAffectedCount == 0)
                          ? null
                          : () => _runScheduleShift(dryRun: false),
                      icon: const Icon(Icons.event_repeat_outlined, size: 17),
                      label: Text(_shifting ? 'Applying...' : 'Apply Shift ($_shiftAffectedCount)'),
                    ),
                  ],
                ),
                if (_shiftDiffs.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  Text('Preview Changes (Showing ${_shiftDiffs.take(15).length} of $_shiftAffectedCount):', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 12.5, color: tokens.textSecondary)),
                  const SizedBox(height: 6),
                  ..._shiftDiffs.take(15).map((d) => Text(
                        'Installment #${d['installment_number']} (${d['loan_id'].toString().substring(0, 8)}): ${d['old_due_date']} -> ${d['new_due_date']}',
                        style: TextStyle(fontSize: 12, color: tokens.textPrimary),
                      )),
                ],
              ],
            ),
          ),
          const SizedBox(height: 14),
          IcareCard(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Cross-Branch Automated Batch Operations (Super Admin)', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800, color: tokens.textPrimary)),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    ScFilterDropdown<String>(
                      label: 'Target Branch',
                      value: _batchBranchId,
                      items: [
                        const DropdownMenuItem(value: 'ALL', child: Text('All Branches')),
                        ...widget.branches.map((b) => DropdownMenuItem(value: b['branch_id'].toString(), child: Text(b['name'].toString()))),
                      ],
                      onChanged: (v) => setState(() => _batchBranchId = v ?? 'ALL'),
                    ),
                    SizedBox(
                      width: 140,
                      child: TextField(
                        controller: _lapsDaysCtrl,
                        keyboardType: TextInputType.number,
                        decoration: const InputDecoration(labelText: 'Inactivity Days', isDense: true, border: OutlineInputBorder()),
                      ),
                    ),
                    OutlinedButton.icon(
                      onPressed: _batchBusy ? null : _runLapsPreview,
                      icon: const Icon(Icons.visibility_outlined, size: 17),
                      label: const Text('Preview LAPS Sweep'),
                    ),
                    ElevatedButton.icon(
                      onPressed: (_batchBusy || _lapsPreview.isEmpty) ? null : _runLapsExecute,
                      icon: const Icon(Icons.cleaning_services_outlined, size: 17),
                      label: Text('Execute Sweep (${_lapsPreview.length})'),
                    ),
                    OutlinedButton.icon(
                      onPressed: _batchBusy ? null : _runDefaulterEval,
                      icon: const Icon(Icons.rule_folder_outlined, size: 17),
                      label: const Text('Run Defaulter Evaluation'),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                Divider(height: 1, color: tokens.borderSubtle),
                const SizedBox(height: 14),
                Text(
                  'Overdue & Ledger Sync Sweep',
                  style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800, color: tokens.textPrimary),
                ),
                const SizedBox(height: 4),
                Text(
                  'Marks past-due unpaid installments, updates defaulter flags, logs missed meetings, and reclassifies overdue loan balances without altering Vault Cash.',
                  style: TextStyle(fontSize: 12, color: tokens.textMuted),
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    OutlinedButton.icon(
                      key: const ValueKey<String>('sc_btn_preview_overdue_sweep'),
                      onPressed: _sweepBusy ? null : () => _runOverdueSweep(dryRun: true),
                      icon: const Icon(Icons.preview_outlined, size: 17),
                      label: const Text('Preview Overdue Sweep'),
                    ),
                    ElevatedButton.icon(
                      key: const ValueKey<String>('sc_btn_run_overdue_sweep'),
                      onPressed: _sweepBusy ? null : () => _runOverdueSweep(dryRun: false),
                      icon: const Icon(Icons.sync_outlined, size: 17),
                      label: Text(_sweepBusy ? 'Syncing...' : 'Run Overdue Sweep'),
                    ),
                  ],
                ),
                if (_sweepPreview != null) ...[
                  const SizedBox(height: 12),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: tokens.surfaceSubtle,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: tokens.borderSubtle),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Preview Summary (${_sweepPreview!['scope'] ?? 'All Branches'})',
                          style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: tokens.textPrimary),
                        ),
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 18,
                          runSpacing: 8,
                          children: [
                            _SweepStatItem(label: 'Loans Evaluated', value: '${_sweepPreview!['loans_evaluated'] ?? 0}', tokens: tokens),
                            _SweepStatItem(label: 'Overdue to Mark', value: '${_sweepPreview!['overdue_schedules_marked'] ?? 0}', tokens: tokens),
                            _SweepStatItem(label: 'New Defaulters', value: '${_sweepPreview!['new_defaulters_count'] ?? 0}', tokens: tokens),
                            _SweepStatItem(label: 'Missed Meetings', value: '${_sweepPreview!['collection_performance_logged'] ?? 0}', tokens: tokens),
                            _SweepStatItem(
                              label: 'Ledger Adjustment',
                              value: CurrencyFormatter.formatNaira((_sweepPreview!['gl_reclassified_net_delta'] as num?) ?? 0),
                              tokens: tokens,
                            ),
                          ],
                        ),
                        if ((_sweepPreview!['warnings'] as List<dynamic>? ?? const []).isNotEmpty) ...[
                          const SizedBox(height: 10),
                          ...((_sweepPreview!['warnings'] as List<dynamic>).whereType<Map>()).map(
                            (w) => Padding(
                              padding: const EdgeInsets.only(top: 4),
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  const Icon(Icons.warning_amber_rounded, size: 15, color: Color(0xFFB45309)),
                                  const SizedBox(width: 6),
                                  Expanded(
                                    child: Text(
                                      w['message']?.toString() ?? 'Branch requires attention.',
                                      softWrap: true,
                                      style: const TextStyle(fontSize: 12, color: Color(0xFFB45309), fontWeight: FontWeight.w600),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
                const SizedBox(height: 14),
                Text(
                  'Recent Overdue Sweep Runs',
                  style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: tokens.textSecondary),
                ),
                const SizedBox(height: 6),
                if (_sweepHistory.isEmpty)
                  Text(
                    'No automated overdue sweeps recorded yet.',
                    style: TextStyle(fontSize: 12, color: tokens.textMuted),
                  )
                else
                  Column(
                    children: _sweepHistory.take(5).map((item) {
                      final ranAt = item['ran_at']?.toString() ?? '';
                      final tsShort = ranAt.length >= 16 ? ranAt.substring(0, 16).replaceAll('T', ' ') : ranAt;
                      final trigLabel = _formatSweepTrigger(item['trigger_source']?.toString() ?? '');
                      return Padding(
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Container(
                              width: 6,
                              height: 6,
                              margin: const EdgeInsets.only(top: 6, right: 8),
                              decoration: BoxDecoration(
                                color: tokens.brandPrimary,
                                shape: BoxShape.circle,
                              ),
                            ),
                            Expanded(
                              child: Text(
                                '$tsShort | $trigLabel: ${item['summary'] ?? ''}',
                                softWrap: true,
                                style: TextStyle(fontSize: 12, color: tokens.textPrimary),
                              ),
                            ),
                          ],
                        ),
                      );
                    }).toList(),
                  ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}

class _SweepStatItem extends StatelessWidget {
  final String label;
  final String value;
  final IcareSurfaceTokens tokens;

  const _SweepStatItem({
    required this.label,
    required this.value,
    required this.tokens,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(label, style: TextStyle(fontSize: 11, color: tokens.textMuted, fontWeight: FontWeight.w600)),
        const SizedBox(height: 2),
        Text(
          value,
          softWrap: false,
          maxLines: 1,
          style: TextStyle(
            fontSize: 13.5,
            fontWeight: FontWeight.w800,
            color: tokens.textPrimary,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ],
    );
  }
}
