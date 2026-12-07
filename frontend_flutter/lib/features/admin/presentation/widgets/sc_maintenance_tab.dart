import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/errors/app_error_formatter.dart';
import '../../../../core/theme/icare_theme_tokens.dart';
import '../../../../core/utils/currency_formatter.dart';
import '../../../../core/widgets/icare_card.dart';
import '../../../../core/widgets/icare_skeleton_loader.dart';
import '../../../../core/widgets/icare_status_badge.dart';
import '../../../shared/utils/file_download_helper.dart';
import '../../data/datasources/system_admin_api_service.dart';
import 'system_control_common.dart';

// =============================================================================
// TAB 9: SYSTEM MAINTENANCE & FULL DATABASE EXPLORER (SUPER ADMIN ONLY)
// =============================================================================
class ScMaintenanceTab extends ConsumerStatefulWidget {
  final List<Map<String, dynamic>> branches;
  final List<Map<String, dynamic>> inspectableTables;
  final int initialSection;
  final VoidCallback onOverviewRefreshRequested;
  final void Function(String message, {bool isError}) onFlash;

  const ScMaintenanceTab({
    super.key,
    required this.branches,
    required this.inspectableTables,
    this.initialSection = 0,
    required this.onOverviewRefreshRequested,
    required this.onFlash,
  });

  @override
  ConsumerState<ScMaintenanceTab> createState() => _ScMaintenanceTabState();
}

class _ScMaintenanceTabState extends ConsumerState<ScMaintenanceTab> {
  static const _sections = <({String label, IconData icon})>[
    (label: 'Dates & EOD', icon: Icons.event_available_outlined),
    (label: 'Security & Lockouts', icon: Icons.lock_open_outlined),
    (label: 'Sync & Tokens', icon: Icons.sync_lock_outlined),
    (label: 'Records Explorer', icon: Icons.table_view_outlined),
    (label: 'Accounting Rules', icon: Icons.account_balance_outlined),
    (label: 'Statuses & Notices', icon: Icons.campaign_outlined),
  ];

  late int _sectionIdx;
  bool _loading = false;
  String? _error;

  // 0: Dates & EOD & Monthly
  List<Map<String, dynamic>> _eodItems = [];
  List<Map<String, dynamic>> _monthlyReports = [];
  String _eodBranchFilter = 'ALL';

  // 1: Security & Lockouts
  List<Map<String, dynamic>> _lockouts = [];

  // 2: Idempotency & Tokens
  List<Map<String, dynamic>> _idempotencyKeys = [];
  String _idemStatusFilter = 'ALL';

  // 3: Explorer (All 64 public entities)
  String _explorerCategory = 'ALL';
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

  // 4: Accounting Rules
  List<Map<String, dynamic>> _accounts = [];
  List<Map<String, dynamic>> _postingRules = [];

  // 5: Statuses & Notices
  List<Map<String, dynamic>> _clientStatuses = [];
  List<Map<String, dynamic>> _notifications = [];

  @override
  void initState() {
    super.initState();
    _sectionIdx = widget.initialSection.clamp(0, _sections.length - 1);
    if (widget.inspectableTables.isNotEmpty) {
      _selectedEntity = widget.inspectableTables.first['entity']?.toString();
    }
    _loadCurrentSection();
  }

  @override
  void didUpdateWidget(covariant ScMaintenanceTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initialSection != oldWidget.initialSection &&
        widget.initialSection >= 0 &&
        widget.initialSection < _sections.length) {
      _sectionIdx = widget.initialSection;
      _loadCurrentSection();
    }
  }

  @override
  void dispose() {
    _recordSearchCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadCurrentSection() async {
    switch (_sectionIdx) {
      case 0:
        await _loadDatesAndEod();
      case 1:
        await _loadLockouts();
      case 2:
        await _loadIdempotency();
      case 3:
        await _loadExplorerRecords();
      case 4:
        await _loadAccountingRules();
      case 5:
        await _loadStatusesAndNotices();
    }
  }

  Future<void> _loadDatesAndEod() async {
    if (!mounted) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final api = ref.read(systemAdminApiServiceProvider);
      final eod = await api.listEodStatus(branchId: _eodBranchFilter);
      final mr = await api.listMonthlyReports(branchId: _eodBranchFilter);
      if (!mounted) return;
      setState(() {
        _eodItems = eod;
        _monthlyReports = mr;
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

  Future<void> _loadLockouts() async {
    if (!mounted) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final rows = await ref.read(systemAdminApiServiceProvider).listAuthLockouts();
      if (!mounted) return;
      setState(() {
        _lockouts = rows;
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

  Future<void> _loadIdempotency() async {
    if (!mounted) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final rows = await ref.read(systemAdminApiServiceProvider).listIdempotencyKeys(status: _idemStatusFilter);
      if (!mounted) return;
      setState(() {
        _idempotencyKeys = rows;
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

  Future<void> _loadExplorerRecords() async {
    if (_selectedEntity == null || !mounted) return;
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

  Future<void> _exportCurrentExplorerCsv() async {
    if (_selectedEntity == null) return;
    try {
      final bytes = await ref.read(systemAdminApiServiceProvider).exportRecordsCsv(
            _selectedEntity!,
            branchId: _recordBranchFilter,
            search: _recordSearchCtrl.text.trim(),
          );
      final saved = await downloadBlobFile(
        bytes,
        'icare_${_selectedEntity}_${DateTime.now().toIso8601String().substring(0, 10)}.csv',
        'text/csv',
      );
      widget.onFlash(saved != null ? 'Exported CSV to $saved' : 'CSV export downloaded.');
    } catch (e) {
      widget.onFlash(AppErrorDetails.from(e).message, isError: true);
    }
  }

  Future<void> _loadAccountingRules() async {
    if (!mounted) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final res = await ref.read(systemAdminApiServiceProvider).getAccountingRules();
      if (!mounted) return;
      setState(() {
        _accounts = (res['accounts'] as List<dynamic>? ?? const []).whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
        _postingRules = (res['posting_rules'] as List<dynamic>? ?? const []).whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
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

  Future<void> _loadStatusesAndNotices() async {
    if (!mounted) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final api = ref.read(systemAdminApiServiceProvider);
      final st = await api.listClientStatusesTechnical();
      final nt = await api.listNotificationsTechnical();
      if (!mounted) return;
      setState(() {
        _clientStatuses = st;
        _notifications = nt;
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

  Future<void> _openShiftBusinessDateDialog(Map<String, dynamic> branch) async {
    final dateCtrl = TextEditingController(text: branch['business_date']?.toString() ?? '');
    final reasonCtrl = TextEditingController();
    bool forceNonWorking = false;
    bool busy = false;
    String? err;

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          title: Text('Shift Operational Date · ${branch['name']}'),
          content: SizedBox(
            width: 440,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (err != null) ...[
                  Text(err!, style: const TextStyle(color: Colors.red, fontSize: 12.5)),
                  const SizedBox(height: 8),
                ],
                TextField(
                  controller: dateCtrl,
                  decoration: const InputDecoration(labelText: 'Operational Date (YYYY-MM-DD)', border: OutlineInputBorder()),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: reasonCtrl,
                  minLines: 2,
                  maxLines: 3,
                  decoration: const InputDecoration(labelText: 'Audit Reason (>= 10 characters)', border: OutlineInputBorder()),
                ),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  value: forceNonWorking,
                  onChanged: (v) => setS(() => forceNonWorking = v ?? false),
                  title: const Text('Allow weekend / holiday override', style: TextStyle(fontSize: 12.5)),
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
                      if (dateCtrl.text.trim().length < 10 || reasonCtrl.text.trim().length < 10) {
                        setS(() => err = 'Valid YYYY-MM-DD date and >= 10 character reason required.');
                        return;
                      }
                      setS(() => busy = true);
                      try {
                        await ref.read(systemAdminApiServiceProvider).setBranchBusinessDate(
                              branchId: branch['branch_id'].toString(),
                              businessDate: dateCtrl.text.trim(),
                              reason: reasonCtrl.text.trim(),
                              forceNonWorking: forceNonWorking,
                            );
                        if (ctx.mounted) Navigator.pop(ctx, true);
                      } catch (e) {
                        setS(() {
                          err = AppErrorDetails.from(e).message;
                          busy = false;
                        });
                      }
                    },
              child: Text(busy ? 'Updating...' : 'Update Operational Date'),
            ),
          ],
        ),
      ),
    );
    dateCtrl.dispose();
    reasonCtrl.dispose();
    if (saved == true) {
      widget.onFlash('Updated branch operational date.');
      widget.onOverviewRefreshRequested();
      await _loadDatesAndEod();
    }
  }

  Future<void> _openReopenEodDialog(Map<String, dynamic> eod) async {
    final reasonCtrl = TextEditingController();
    bool reopenMc = true;
    bool reopenArea = true;
    bool busy = false;
    String? err;

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          title: Text('Reopen End-of-Day · ${eod['branch_name']} (${eod['date']})'),
          content: SizedBox(
            width: 440,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (err != null) Text(err!, style: const TextStyle(color: Colors.red, fontSize: 12.5)),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  value: reopenMc,
                  onChanged: (v) => setS(() => reopenMc = v ?? true),
                  title: const Text('Reopen Master Cashbook status to Open'),
                ),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  value: reopenArea,
                  onChanged: (v) => setS(() => reopenArea = v ?? true),
                  title: const Text('Reset Area EOD Confirmation to Pending'),
                ),
                TextField(
                  controller: reasonCtrl,
                  minLines: 2,
                  maxLines: 3,
                  decoration: const InputDecoration(labelText: 'Audit Justification (>= 10 characters)', border: OutlineInputBorder()),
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
                      if (reasonCtrl.text.trim().length < 10) {
                        setS(() => err = 'Justification must be at least 10 characters.');
                        return;
                      }
                      setS(() => busy = true);
                      try {
                        await ref.read(systemAdminApiServiceProvider).reopenEodDay(
                              branchId: eod['branch_id'].toString(),
                              targetDate: eod['date'].toString(),
                              reason: reasonCtrl.text.trim(),
                              reopenMasterCashbook: reopenMc,
                              reopenAreaConfirmation: reopenArea,
                            );
                        if (ctx.mounted) Navigator.pop(ctx, true);
                      } catch (e) {
                        setS(() {
                          err = AppErrorDetails.from(e).message;
                          busy = false;
                        });
                      }
                    },
              child: Text(busy ? 'Reopening...' : 'Reopen Day'),
            ),
          ],
        ),
      ),
    );
    reasonCtrl.dispose();
    if (saved == true) {
      widget.onFlash('Reopened End-of-Day status.');
      await _loadDatesAndEod();
    }
  }

  Future<String?> _promptReasonMin10(String title, String hint) async {
    final ctrl = TextEditingController();
    String? err;
    final res = await showDialog<String?>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          title: Text(title),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (err != null) Text(err!, style: const TextStyle(color: Colors.red, fontSize: 12.5)),
              TextField(
                controller: ctrl,
                minLines: 2,
                maxLines: 3,
                decoration: InputDecoration(labelText: hint, border: const OutlineInputBorder()),
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, null), child: const Text('Cancel')),
            ElevatedButton(
              onPressed: () {
                if (ctrl.text.trim().length < 10) {
                  setS(() => err = 'Please enter at least 10 characters.');
                  return;
                }
                Navigator.pop(ctx, ctrl.text.trim());
              },
              child: const Text('Confirm'),
            ),
          ],
        ),
      ),
    );
    ctrl.dispose();
    return res;
  }

  void _showRecordDetailDialog(Map<String, dynamic> row) {
    final prettyJson = const JsonEncoder.withIndent('  ').convert(row);
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Record Detail (Read-Only)'),
        content: SizedBox(
          width: 580,
          child: SingleChildScrollView(
            child: SelectableText(prettyJson, style: const TextStyle(fontFamily: 'monospace', fontSize: 12)),
          ),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Close'))],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = IcareSurfaceTokens.of(context);
    ref.listen<int>(systemControlRefreshSignalProvider, (p, n) {
      if (n != p) _loadCurrentSection();
    });

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        IcareCard(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: List.generate(_sections.length, (i) {
                final sec = _sections[i];
                final sel = _sectionIdx == i;
                return Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: ChoiceChip(
                    avatar: Icon(sec.icon, size: 15, color: sel ? Colors.white : tokens.textSecondary),
                    label: Text(sec.label),
                    selected: sel,
                    selectedColor: tokens.brandPrimary,
                    labelStyle: TextStyle(
                      color: sel ? Colors.white : tokens.textPrimary,
                      fontWeight: sel ? FontWeight.w700 : FontWeight.w600,
                      fontSize: 12.5,
                    ),
                    onSelected: (_) {
                      setState(() => _sectionIdx = i);
                      _loadCurrentSection();
                    },
                  ),
                );
              }),
            ),
          ),
        ),
        const SizedBox(height: 12),
        if (_sectionIdx == 3)
          _buildExplorerSection(tokens)
        else if (_loading)
          const IcareDashboardSkeleton()
        else if (_error != null)
          ScEmptyState(icon: Icons.error_outline, title: 'Unable to Load Maintenance Data', subtitle: _error!)
        else
          switch (_sectionIdx) {
            0 => _buildDatesEodSection(tokens),
            1 => _buildSecurityLockoutsSection(tokens),
            2 => _buildSyncTokensSection(tokens),
            4 => _buildAccountingRulesSection(tokens),
            _ => _buildStatusesNoticesSection(tokens),
          },
      ],
    );
  }

  Widget _buildDatesEodSection(IcareSurfaceTokens tokens) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ScTableCard(
          columns: const [
            DataColumn(label: Text('Branch')),
            DataColumn(label: Text('Code')),
            DataColumn(label: Text('Current Operational Date')),
            DataColumn(label: Text('Action')),
          ],
          rows: widget.branches.map((b) {
            return DataRow(
              cells: [
                DataCell(Text(b['name']?.toString() ?? '', style: TextStyle(fontWeight: FontWeight.w700, color: tokens.textPrimary))),
                DataCell(Text(b['code']?.toString() ?? '', style: TextStyle(color: tokens.textSecondary))),
                DataCell(Text(b['business_date']?.toString().isNotEmpty == true ? b['business_date'].toString() : 'Auto (Today WAT)', style: TextStyle(fontWeight: FontWeight.w600, color: tokens.brandPrimary))),
                DataCell(
                  TextButton.icon(
                    onPressed: () => _openShiftBusinessDateDialog(b),
                    icon: const Icon(Icons.edit_calendar_outlined, size: 16),
                    label: const Text('Shift Date'),
                  ),
                ),
              ],
            );
          }).toList(),
        ),
        const SizedBox(height: 16),
        ScToolbar(
          filters: [
            ScFilterDropdown<String>(
              label: 'EOD / Monthly Branch Filter',
              value: _eodBranchFilter,
              items: [
                const DropdownMenuItem(value: 'ALL', child: Text('All Branches')),
                ...widget.branches.map((b) => DropdownMenuItem(value: b['branch_id'].toString(), child: Text(b['name'].toString()))),
              ],
              onChanged: (v) {
                setState(() => _eodBranchFilter = v ?? 'ALL');
                _loadDatesAndEod();
              },
            ),
          ],
          actions: [
            ElevatedButton.icon(onPressed: _loadDatesAndEod, icon: const Icon(Icons.refresh, size: 17), label: const Text('Refresh')),
          ],
        ),
        const SizedBox(height: 12),
        if (_eodItems.isNotEmpty)
          ScTableCard(
            columns: const [
              DataColumn(label: Text('Date')),
              DataColumn(label: Text('Branch')),
              DataColumn(label: Text('Cashbook')),
              DataColumn(label: Text('Area Sign-Off')),
              DataColumn(label: Text('Closing Balance')),
              DataColumn(label: Text('Override')),
            ],
            rows: _eodItems.take(25).map((e) {
              return DataRow(
                cells: [
                  DataCell(Text(e['date']?.toString() ?? '', style: TextStyle(fontWeight: FontWeight.w600, color: tokens.textPrimary))),
                  DataCell(Text(e['branch_name']?.toString() ?? '', style: TextStyle(color: tokens.textSecondary))),
                  DataCell(IcareStatusBadge.fromStatus(e['master_status']?.toString() ?? 'Open')),
                  DataCell(IcareStatusBadge.fromStatus(e['area_status']?.toString() ?? 'PENDING')),
                  DataCell(Text(CurrencyFormatter.formatNaira((e['closing_balance'] as num?) ?? 0))),
                  DataCell(
                    TextButton(
                      onPressed: () => _openReopenEodDialog(e),
                      child: const Text('Reopen Day'),
                    ),
                  ),
                ],
              );
            }).toList(),
          ),
        if (_monthlyReports.isNotEmpty) ...[
          const SizedBox(height: 16),
          ScTableCard(
            columns: const [
              DataColumn(label: Text('Period')),
              DataColumn(label: Text('Branch')),
              DataColumn(label: Text('Status')),
              DataColumn(label: Text('Notes')),
              DataColumn(label: Text('Override')),
            ],
            rows: _monthlyReports.map((r) {
              final st = r['status']?.toString() ?? 'DRAFT';
              final canReopen = st == 'ADMIN_LOCKED' || st == 'AREA_SEALED' || st == 'AM_VERIFIED' || st == 'BM_SUBMITTED';
              return DataRow(
                cells: [
                  DataCell(Text('${r['year']}-${r['month'].toString().padLeft(2, '0')}', style: TextStyle(fontWeight: FontWeight.w700, color: tokens.textPrimary))),
                  DataCell(Text(r['branch_name']?.toString() ?? '')),
                  DataCell(IcareStatusBadge.fromStatus(st)),
                  DataCell(ConstrainedBox(constraints: const BoxConstraints(maxWidth: 240), child: Text(r['admin_notes']?.toString() ?? '-', overflow: TextOverflow.ellipsis))),
                  DataCell(
                    canReopen
                        ? TextButton(
                            onPressed: () async {
                              final rsn = await _promptReasonMin10('Reopen Monthly Report', 'Justification (>= 10 characters)');
                              if (rsn == null) return;
                              try {
                                final res = await ref.read(systemAdminApiServiceProvider).reopenMonthlyReport(r['id'].toString(), rsn);
                                widget.onFlash(res['message']?.toString() ?? 'Monthly report reopened.');
                                await _loadDatesAndEod();
                              } catch (e) {
                                widget.onFlash(AppErrorDetails.from(e).message, isError: true);
                              }
                            },
                            child: const Text('Reopen'),
                          )
                        : Text('-', style: TextStyle(color: tokens.textMuted)),
                  ),
                ],
              );
            }).toList(),
          ),
        ],
      ],
    );
  }

  Widget _buildSecurityLockoutsSection(IcareSurfaceTokens tokens) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ScToolbar(
          actions: [
            OutlinedButton.icon(
              onPressed: () async {
                try {
                  final res = await ref.read(systemAdminApiServiceProvider).clearExpiredAuthLockouts();
                  widget.onFlash(res['message']?.toString() ?? 'Cleared expired lockouts.');
                  await _loadLockouts();
                } catch (e) {
                  widget.onFlash(AppErrorDetails.from(e).message, isError: true);
                }
              },
              icon: const Icon(Icons.cleaning_services_outlined, size: 17),
              label: const Text('Clear Expired'),
            ),
            ElevatedButton.icon(onPressed: _loadLockouts, icon: const Icon(Icons.refresh, size: 17), label: const Text('Refresh')),
          ],
        ),
        const SizedBox(height: 12),
        if (_lockouts.isEmpty)
          const ScEmptyState(icon: Icons.verified_user_outlined, title: 'No Rate-Limit Entries', subtitle: 'No usernames or IP addresses are currently rate-limited.')
        else
          ScTableCard(
            columns: const [
              DataColumn(label: Text('Key (Username / IP)')),
              DataColumn(label: Text('Failures')),
              DataColumn(label: Text('State')),
              DataColumn(label: Text('Updated')),
              DataColumn(label: Text('Action')),
            ],
            rows: _lockouts.map((l) {
              final active = l['is_currently_locked'] == true;
              return DataRow(
                cells: [
                  DataCell(Text(l['limit_key']?.toString() ?? '', style: TextStyle(fontWeight: FontWeight.w700, color: tokens.textPrimary))),
                  DataCell(Text('${l['failure_count'] ?? 0}')),
                  DataCell(IcareStatusBadge(label: active ? 'Locked (${l['retry_after_seconds']}s)' : 'Expired', variant: active ? IcareBadgeVariant.danger : IcareBadgeVariant.neutral)),
                  DataCell(Text(l['updated_at']?.toString().substring(0, (l['updated_at']?.toString().length ?? 0).clamp(0, 19)) ?? '')),
                  DataCell(
                    TextButton(
                      onPressed: () async {
                        try {
                          final res = await ref.read(systemAdminApiServiceProvider).unlockAuthKey(l['limit_key'].toString());
                          widget.onFlash(res['message']?.toString() ?? 'Cleared lockout.');
                          await _loadLockouts();
                        } catch (e) {
                          widget.onFlash(AppErrorDetails.from(e).message, isError: true);
                        }
                      },
                      child: const Text('Unlock'),
                    ),
                  ),
                ],
              );
            }).toList(),
          ),
      ],
    );
  }

  Widget _buildSyncTokensSection(IcareSurfaceTokens tokens) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        IcareCard(
          padding: const EdgeInsets.all(14),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Security Token & 2FA Nonce Hygiene', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 14, color: tokens.textPrimary)),
                    const SizedBox(height: 2),
                    Text('Removes only already-expired revoked session hashes and replay nonces.', style: TextStyle(fontSize: 12, color: tokens.textMuted)),
                  ],
                ),
              ),
              ElevatedButton.icon(
                onPressed: () async {
                  try {
                    final res = await ref.read(systemAdminApiServiceProvider).pruneSecurityTokens();
                    widget.onFlash(res['message']?.toString() ?? 'Security tokens pruned.');
                  } catch (e) {
                    widget.onFlash(AppErrorDetails.from(e).message, isError: true);
                  }
                },
                icon: const Icon(Icons.cleaning_services_outlined, size: 17),
                label: const Text('Prune Expired Tokens'),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        ScToolbar(
          filters: [
            ScFilterDropdown<String>(
              label: 'Sync Status',
              value: _idemStatusFilter,
              items: const [
                DropdownMenuItem(value: 'ALL', child: Text('All Statuses')),
                DropdownMenuItem(value: 'IN_PROGRESS', child: Text('In Progress')),
                DropdownMenuItem(value: 'FAILED', child: Text('Failed')),
                DropdownMenuItem(value: 'COMMITTED', child: Text('Committed')),
              ],
              onChanged: (v) {
                setState(() => _idemStatusFilter = v ?? 'ALL');
                _loadIdempotency();
              },
            ),
          ],
          actions: [
            ElevatedButton.icon(onPressed: _loadIdempotency, icon: const Icon(Icons.refresh, size: 17), label: const Text('Refresh')),
          ],
        ),
        const SizedBox(height: 12),
        if (_idempotencyKeys.isEmpty)
          const ScEmptyState(icon: Icons.sync, title: 'No Sync Keys Match Filter')
        else
          ScTableCard(
            columns: const [
              DataColumn(label: Text('Idempotency Key')),
              DataColumn(label: Text('Scope')),
              DataColumn(label: Text('Status')),
              DataColumn(label: Text('Code')),
              DataColumn(label: Text('Action')),
            ],
            rows: _idempotencyKeys.map((k) {
              final stale = k['is_stale_lock'] == true;
              return DataRow(
                cells: [
                  DataCell(ConstrainedBox(constraints: const BoxConstraints(maxWidth: 220), child: Text(k['key']?.toString() ?? '', overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12)))),
                  DataCell(Text(k['scope']?.toString() ?? '')),
                  DataCell(IcareStatusBadge.fromStatus(k['status']?.toString() ?? '')),
                  DataCell(Text('${k['response_code'] ?? '-'}')),
                  DataCell(
                    stale
                        ? TextButton(
                            onPressed: () async {
                              final rsn = await _promptReasonMin10('Release Stale Sync Lock', 'Reason (>= 10 characters)');
                              if (rsn == null) return;
                              try {
                                final res = await ref.read(systemAdminApiServiceProvider).releaseIdempotencyLock(k['key'].toString(), rsn);
                                widget.onFlash(res['message']?.toString() ?? 'Lock released.');
                                await _loadIdempotency();
                              } catch (e) {
                                widget.onFlash(AppErrorDetails.from(e).message, isError: true);
                              }
                            },
                            child: const Text('Release Lock'),
                          )
                        : Text(k['status'] == 'IN_PROGRESS' ? 'Active (<10m)' : 'Read-Only', style: TextStyle(fontSize: 12, color: tokens.textMuted)),
                  ),
                ],
              );
            }).toList(),
          ),
      ],
    );
  }

  Widget _buildExplorerSection(IcareSurfaceTokens tokens) {
    final categories = <String>{
      'ALL',
      ...widget.inspectableTables.map((t) => t['category']?.toString() ?? 'Core Operations'),
    }.toList();
    final filteredTables = _explorerCategory == 'ALL'
        ? widget.inspectableTables
        : widget.inspectableTables.where((t) => (t['category']?.toString() ?? '') == _explorerCategory).toList();
    if (filteredTables.isNotEmpty && !filteredTables.any((t) => t['entity'].toString() == _selectedEntity)) {
      _selectedEntity = filteredTables.first['entity'].toString();
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        IcareCard(
          padding: const EdgeInsets.all(12),
          child: Text(
            'Read-only explorer across all ${widget.inspectableTables.length} system datasets & views (security credentials scrubbed). Virtual audit ledgers remain available in Audit Ledger.',
            style: TextStyle(fontSize: 12.5, color: tokens.textMuted),
          ),
        ),
        const SizedBox(height: 10),
        ScToolbar(
          searchController: _recordSearchCtrl,
          searchHint: 'Filter text fields or reference...',
          onSearchSubmitted: () {
            setState(() => _recordOffset = 0);
            _loadExplorerRecords();
          },
          filters: [
            ScFilterDropdown<String>(
              label: 'Group',
              value: _explorerCategory,
              items: categories.map((c) => DropdownMenuItem(value: c, child: Text(c))).toList(),
              onChanged: (v) {
                setState(() {
                  _explorerCategory = v ?? 'ALL';
                  _recordOffset = 0;
                });
                _loadExplorerRecords();
              },
            ),
            ScFilterDropdown<String?>(
              label: 'Dataset',
              value: _selectedEntity,
              maxWidth: 260,
              items: filteredTables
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
                _loadExplorerRecords();
              },
            ),
            ScFilterDropdown<String>(
              label: 'Branch',
              value: _recordBranchFilter,
              items: [
                const DropdownMenuItem(value: 'ALL', child: Text('All Branches')),
                ...widget.branches.map((b) => DropdownMenuItem(value: b['branch_id'].toString(), child: Text(b['name'].toString()))),
              ],
              onChanged: (v) {
                setState(() {
                  _recordBranchFilter = v ?? 'ALL';
                  _recordOffset = 0;
                });
                _loadExplorerRecords();
              },
            ),
          ],
          actions: [
            OutlinedButton.icon(
              onPressed: _selectedEntity == null ? null : _exportCurrentExplorerCsv,
              icon: const Icon(Icons.download_outlined, size: 17),
              label: const Text('Export CSV'),
            ),
            ElevatedButton.icon(
              onPressed: _loadExplorerRecords,
              icon: const Icon(Icons.refresh, size: 17),
              label: const Text('Query'),
            ),
          ],
        ),
        const SizedBox(height: 12),
        if (_loadingRecords)
          const IcareDashboardSkeleton()
        else if (_recordsErr != null)
          ScEmptyState(icon: Icons.error_outline, title: 'Query Error', subtitle: _recordsErr!)
        else if (_recordRows.isEmpty)
          const ScEmptyState(icon: Icons.table_rows_outlined, title: 'No Matching Records', subtitle: 'Select a dataset and run Query.')
        else
          ScTableCard(
            columns: [
              const DataColumn(label: Text('Inspect')),
              ..._recordColumns.take(7).map((c) => DataColumn(label: Text(c))),
            ],
            rows: _recordRows.map((row) {
              return DataRow(
                cells: [
                  DataCell(TextButton(onPressed: () => _showRecordDetailDialog(row), child: const Text('View'))),
                  ..._recordColumns.take(7).map((col) {
                    final raw = row[col];
                    return DataCell(
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 180),
                        child: Text(raw == null ? '-' : raw.toString(), overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: tokens.textPrimary)),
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
                _loadExplorerRecords();
              },
              onNext: () {
                setState(() => _recordOffset += _recordLimit);
                _loadExplorerRecords();
              },
            ),
          ),
      ],
    );
  }

  Widget _buildAccountingRulesSection(IcareSurfaceTokens tokens) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_accounts.isNotEmpty) ...[
          Text('Chart of Accounts (Read-Only)', style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w800, color: tokens.textPrimary)),
          const SizedBox(height: 8),
          ScTableCard(
            columns: const [
              DataColumn(label: Text('Code')),
              DataColumn(label: Text('Account Name')),
              DataColumn(label: Text('Type')),
              DataColumn(label: Text('Normal Side')),
              DataColumn(label: Text('Status')),
            ],
            rows: _accounts.map((a) {
              return DataRow(
                cells: [
                  DataCell(Text(a['account_code']?.toString() ?? '', style: const TextStyle(fontWeight: FontWeight.w700))),
                  DataCell(Text(a['account_name']?.toString() ?? '')),
                  DataCell(Text(a['account_type']?.toString() ?? '')),
                  DataCell(Text(a['normal_balance']?.toString() ?? '')),
                  DataCell(IcareStatusBadge.fromStatus(a['is_active'] != false ? 'Active' : 'Inactive')),
                ],
              );
            }).toList(),
          ),
          const SizedBox(height: 16),
        ],
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text('Event Posting Rules (${_postingRules.length})', style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w800, color: tokens.textPrimary)),
            ElevatedButton.icon(
              onPressed: _openCreatePostingRuleDialog,
              icon: const Icon(Icons.add, size: 17),
              label: const Text('New Rule Version'),
            ),
          ],
        ),
        const SizedBox(height: 8),
        ScTableCard(
          columns: const [
            DataColumn(label: Text('Event Type')),
            DataColumn(label: Text('Debit')),
            DataColumn(label: Text('Credit')),
            DataColumn(label: Text('Version')),
            DataColumn(label: Text('Enabled')),
            DataColumn(label: Text('Action')),
          ],
          rows: _postingRules.map((r) {
            final enabled = r['enabled'] != false;
            return DataRow(
              cells: [
                DataCell(Text(r['event_type']?.toString() ?? '', style: const TextStyle(fontWeight: FontWeight.w700))),
                DataCell(Text(r['debit_account']?.toString() ?? '')),
                DataCell(Text(r['credit_account']?.toString() ?? '')),
                DataCell(Text('v${r['version'] ?? 1}')),
                DataCell(IcareStatusBadge.fromStatus(enabled ? 'Active' : 'Inactive')),
                DataCell(
                  TextButton(
                    onPressed: () async {
                      final rsn = await _promptReasonMin10('${enabled ? 'Disable' : 'Enable'} Posting Rule', 'Audit Justification (>= 10 characters)');
                      if (rsn == null) return;
                      try {
                        await ref.read(systemAdminApiServiceProvider).togglePostingRule(r['id'].toString(), !enabled, rsn);
                        widget.onFlash('Updated posting rule status.');
                        await _loadAccountingRules();
                      } catch (e) {
                        widget.onFlash(AppErrorDetails.from(e).message, isError: true);
                      }
                    },
                    child: Text(enabled ? 'Disable' : 'Enable'),
                  ),
                ),
              ],
            );
          }).toList(),
        ),
      ],
    );
  }

  Future<void> _openCreatePostingRuleDialog() async {
    final evCtrl = TextEditingController();
    final reasonCtrl = TextEditingController();
    String drCode = _accounts.isNotEmpty ? _accounts.first['account_code'].toString() : '1000';
    String crCode = _accounts.length > 1 ? _accounts[1]['account_code'].toString() : '2000';
    String? err;
    bool busy = false;

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          title: const Text('Create Versioned Posting Rule'),
          content: SizedBox(
            width: 460,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (err != null) Text(err!, style: const TextStyle(color: Colors.red, fontSize: 12.5)),
                TextField(controller: evCtrl, decoration: const InputDecoration(labelText: 'Event Type', border: OutlineInputBorder())),
                const SizedBox(height: 10),
                if (_accounts.isNotEmpty) ...[
                  DropdownButtonFormField<String>(
                    value: drCode,
                    decoration: const InputDecoration(labelText: 'Debit Account', border: OutlineInputBorder()),
                    items: _accounts.map((a) => DropdownMenuItem(value: a['account_code'].toString(), child: Text('${a['account_code']} - ${a['account_name']}'))).toList(),
                    onChanged: (v) => setS(() => drCode = v ?? drCode),
                  ),
                  const SizedBox(height: 10),
                  DropdownButtonFormField<String>(
                    value: crCode,
                    decoration: const InputDecoration(labelText: 'Credit Account', border: OutlineInputBorder()),
                    items: _accounts.map((a) => DropdownMenuItem(value: a['account_code'].toString(), child: Text('${a['account_code']} - ${a['account_name']}'))).toList(),
                    onChanged: (v) => setS(() => crCode = v ?? crCode),
                  ),
                  const SizedBox(height: 10),
                ],
                TextField(
                  controller: reasonCtrl,
                  minLines: 2,
                  maxLines: 3,
                  decoration: const InputDecoration(labelText: 'Audit Reason (>= 10 characters)', border: OutlineInputBorder()),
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
                      if (evCtrl.text.trim().isEmpty || reasonCtrl.text.trim().length < 10) {
                        setS(() => err = 'Event type and >= 10 character reason are required.');
                        return;
                      }
                      setS(() => busy = true);
                      try {
                        await ref.read(systemAdminApiServiceProvider).createPostingRuleVersion(
                              eventType: evCtrl.text.trim(),
                              debitAccount: drCode,
                              creditAccount: crCode,
                              reason: reasonCtrl.text.trim(),
                            );
                        if (ctx.mounted) Navigator.pop(ctx, true);
                      } catch (e) {
                        setS(() {
                          err = AppErrorDetails.from(e).message;
                          busy = false;
                        });
                      }
                    },
              child: Text(busy ? 'Creating...' : 'Create Rule'),
            ),
          ],
        ),
      ),
    );
    evCtrl.dispose();
    reasonCtrl.dispose();
    if (saved == true) {
      widget.onFlash('Created versioned posting rule.');
      await _loadAccountingRules();
    }
  }

  Widget _buildStatusesNoticesSection(IcareSurfaceTokens tokens) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('Client Lifecycle Statuses (Display Metadata)', style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w800, color: tokens.textPrimary)),
        const SizedBox(height: 8),
        ScTableCard(
          columns: const [
            DataColumn(label: Text('Status Name')),
            DataColumn(label: Text('Order')),
            DataColumn(label: Text('Color')),
            DataColumn(label: Text('System Locked')),
            DataColumn(label: Text('Description')),
            DataColumn(label: Text('Action')),
          ],
          rows: _clientStatuses.map((s) {
            return DataRow(
              cells: [
                DataCell(Text(s['name']?.toString() ?? '', style: const TextStyle(fontWeight: FontWeight.w700))),
                DataCell(Text('${s['sort_order'] ?? 0}')),
                DataCell(Text(s['color_code']?.toString() ?? '-')),
                DataCell(IcareStatusBadge.fromStatus(s['is_system'] == true ? 'Active' : 'Custom')),
                DataCell(ConstrainedBox(constraints: const BoxConstraints(maxWidth: 260), child: Text(s['description']?.toString() ?? '-', overflow: TextOverflow.ellipsis))),
                DataCell(
                  TextButton(
                    onPressed: () => _openEditClientStatusDialog(s),
                    child: const Text('Edit Metadata'),
                  ),
                ),
              ],
            );
          }).toList(),
        ),
        const SizedBox(height: 16),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text('System Broadcast Notices (${_notifications.length})', style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w800, color: tokens.textPrimary)),
            ElevatedButton.icon(
              onPressed: _openCreateNoticeDialog,
              icon: const Icon(Icons.campaign_outlined, size: 17),
              label: const Text('Create Notice'),
            ),
          ],
        ),
        const SizedBox(height: 8),
        if (_notifications.isEmpty)
          const ScEmptyState(icon: Icons.notifications_none_outlined, title: 'No System Broadcasts Logged')
        else
          ScTableCard(
            columns: const [
              DataColumn(label: Text('Type')),
              DataColumn(label: Text('Recipient')),
              DataColumn(label: Text('Payload')),
              DataColumn(label: Text('Status')),
            ],
            rows: _notifications.map((n) {
              return DataRow(
                cells: [
                  DataCell(Text(n['type']?.toString() ?? '')),
                  DataCell(Text(n['recipient']?.toString() ?? '')),
                  DataCell(ConstrainedBox(constraints: const BoxConstraints(maxWidth: 320), child: Text(n['payload']?.toString() ?? '', overflow: TextOverflow.ellipsis))),
                  DataCell(IcareStatusBadge.fromStatus(n['status']?.toString() ?? 'PENDING')),
                ],
              );
            }).toList(),
          ),
      ],
    );
  }

  Future<void> _openEditClientStatusDialog(Map<String, dynamic> st) async {
    final descCtrl = TextEditingController(text: st['description']?.toString() ?? '');
    final colorCtrl = TextEditingController(text: st['color_code']?.toString() ?? '');
    final sortCtrl = TextEditingController(text: (st['sort_order'] ?? 0).toString());
    bool busy = false;
    String? err;

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          title: Text('Edit Status Display · ${st['name']}'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (err != null) Text(err!, style: const TextStyle(color: Colors.red, fontSize: 12.5)),
              TextField(controller: descCtrl, decoration: const InputDecoration(labelText: 'Description', border: OutlineInputBorder())),
              const SizedBox(height: 10),
              TextField(controller: colorCtrl, decoration: const InputDecoration(labelText: 'Color Hex (e.g. #16A34A)', border: OutlineInputBorder())),
              const SizedBox(height: 10),
              TextField(controller: sortCtrl, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Sort Order', border: OutlineInputBorder())),
            ],
          ),
          actions: [
            TextButton(onPressed: busy ? null : () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            ElevatedButton(
              onPressed: busy
                  ? null
                  : () async {
                      setS(() => busy = true);
                      try {
                        await ref.read(systemAdminApiServiceProvider).updateClientStatusMetadata(
                          st['status_id'].toString(),
                          {
                            'description': descCtrl.text.trim(),
                            'color_code': colorCtrl.text.trim(),
                            'sort_order': int.tryParse(sortCtrl.text.trim()) ?? 0,
                          },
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
    descCtrl.dispose();
    colorCtrl.dispose();
    sortCtrl.dispose();
    if (saved == true) {
      widget.onFlash('Updated status display metadata.');
      await _loadStatusesAndNotices();
    }
  }

  Future<void> _openCreateNoticeDialog() async {
    final titleCtrl = TextEditingController();
    final msgCtrl = TextEditingController();
    final recCtrl = TextEditingController(text: 'ALL');
    bool busy = false;
    String? err;

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          title: const Text('Create System Broadcast Notice'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (err != null) Text(err!, style: const TextStyle(color: Colors.red, fontSize: 12.5)),
              TextField(controller: recCtrl, decoration: const InputDecoration(labelText: 'Recipient Scope (ALL or Branch)', border: OutlineInputBorder())),
              const SizedBox(height: 10),
              TextField(controller: titleCtrl, decoration: const InputDecoration(labelText: 'Title', border: OutlineInputBorder())),
              const SizedBox(height: 10),
              TextField(controller: msgCtrl, minLines: 2, maxLines: 4, decoration: const InputDecoration(labelText: 'Message', border: OutlineInputBorder())),
            ],
          ),
          actions: [
            TextButton(onPressed: busy ? null : () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            ElevatedButton(
              onPressed: busy
                  ? null
                  : () async {
                      if (titleCtrl.text.trim().length < 2 || msgCtrl.text.trim().length < 5) {
                        setS(() => err = 'Title and message (>= 5 chars) are required.');
                        return;
                      }
                      setS(() => busy = true);
                      try {
                        await ref.read(systemAdminApiServiceProvider).createNotificationTechnical(
                              type: 'SYSTEM_BROADCAST',
                              recipient: recCtrl.text.trim().isEmpty ? 'ALL' : recCtrl.text.trim(),
                              title: titleCtrl.text.trim(),
                              message: msgCtrl.text.trim(),
                            );
                        if (ctx.mounted) Navigator.pop(ctx, true);
                      } catch (e) {
                        setS(() {
                          err = AppErrorDetails.from(e).message;
                          busy = false;
                        });
                      }
                    },
              child: Text(busy ? 'Publishing...' : 'Publish Notice'),
            ),
          ],
        ),
      ),
    );
    titleCtrl.dispose();
    msgCtrl.dispose();
    recCtrl.dispose();
    if (saved == true) {
      widget.onFlash('System broadcast created.');
      await _loadStatusesAndNotices();
    }
  }
}
