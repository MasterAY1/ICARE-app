import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/auth/auth_controller.dart';
import '../../../../core/auth/auth_state.dart';
import '../../../../core/errors/app_error_formatter.dart';
import '../../../../core/theme/icare_theme_tokens.dart';
import '../../../../core/utils/currency_formatter.dart';
import '../../../../core/widgets/icare_card.dart';
import '../../../../core/widgets/icare_skeleton_loader.dart';
import '../../../../core/widgets/icare_status_badge.dart';
import '../../data/datasources/system_admin_api_service.dart';
import 'system_control_common.dart';

// =============================================================================
// TAB 7: CENTRALIZED APPROVALS & REVERSAL CONSOLE (ADMIN + SUPER ADMIN)
// =============================================================================
class ScApprovalsReversalsTab extends ConsumerStatefulWidget {
  final bool isSuperAdmin;
  final List<Map<String, dynamic>> branches;
  final void Function(String message, {bool isError}) onFlash;

  const ScApprovalsReversalsTab({
    super.key,
    required this.isSuperAdmin,
    required this.branches,
    required this.onFlash,
  });

  @override
  ConsumerState<ScApprovalsReversalsTab> createState() => _ScApprovalsReversalsTabState();
}

class _ScApprovalsReversalsTabState extends ConsumerState<ScApprovalsReversalsTab> {
  String _branchFilter = 'ALL';
  String _queueFilter = 'ALL';
  bool _loading = true;
  bool _acting = false;
  String? _error;
  Map<String, dynamic> _summary = const {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    if (!mounted) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final res = await ref.read(systemAdminApiServiceProvider).getApprovalsSummary(branchId: _branchFilter);
      if (!mounted) return;
      setState(() {
        _summary = res;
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

  bool _isSelfOwned(String? requesterId, String? requesterName) {
    final auth = ref.read(authControllerProvider);
    final user = auth is AuthStateAuthenticated ? auth.user : null;
    if (user == null) return false;
    final uid = user.id.trim().toLowerCase();
    final uname = user.username.trim().toLowerCase();
    final rid = (requesterId ?? '').trim().toLowerCase();
    final rname = (requesterName ?? '').trim().toLowerCase();
    return (rid.isNotEmpty && (rid == uid || rid == uname)) ||
        (rname.isNotEmpty && (rname == uid || rname == uname));
  }

  Future<void> _openRequestReversalDialog() async {
    final recIdCtrl = TextEditingController();
    final reasonCtrl = TextEditingController();
    String recType = 'Repayment';
    String? selBranch = widget.branches.isNotEmpty ? widget.branches.first['branch_id']?.toString() : null;
    String? err;
    bool busy = false;

    const recordTypes = [
      'Repayment',
      'SavingsDeposit',
      'SavingsWithdrawal',
      'GroupSavings',
      'MiscSavings',
      'LapsSavings',
      'Treasury',
    ];

    final submitted = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          title: const Text('Submit Transaction Reversal Request'),
          content: SizedBox(
            width: 480,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (err != null) ...[
                    Text(err!, style: const TextStyle(color: Colors.red, fontSize: 12.5)),
                    const SizedBox(height: 8),
                  ],
                  Text(
                    'All corrections post balanced reversing ledger entries and require a different administrator or manager to approve.',
                    style: TextStyle(fontSize: 12, color: IcareSurfaceTokens.of(ctx).textMuted),
                  ),
                  const SizedBox(height: 10),
                  DropdownButtonFormField<String>(
                    value: recType,
                    decoration: const InputDecoration(labelText: 'Transaction Type', border: OutlineInputBorder()),
                    items: recordTypes.map((t) => DropdownMenuItem(value: t, child: Text(t))).toList(),
                    onChanged: (v) => setS(() => recType = v ?? 'Repayment'),
                  ),
                  const SizedBox(height: 10),
                  if (widget.branches.isNotEmpty)
                    DropdownButtonFormField<String?>(
                      value: selBranch,
                      decoration: const InputDecoration(labelText: 'Branch', border: OutlineInputBorder()),
                      items: [
                        const DropdownMenuItem<String?>(value: null, child: Text('Unscoped / System')),
                        ...widget.branches.map((b) => DropdownMenuItem<String?>(
                              value: b['branch_id'].toString(),
                              child: Text(b['name'].toString()),
                            )),
                      ],
                      onChanged: (v) => setS(() => selBranch = v),
                    ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: recIdCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Transaction Record ID (UUID)',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: reasonCtrl,
                    minLines: 2,
                    maxLines: 4,
                    decoration: const InputDecoration(
                      labelText: 'Audit Justification (Minimum 10 characters)',
                      border: OutlineInputBorder(),
                    ),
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
                      final rid = recIdCtrl.text.trim();
                      final rsn = reasonCtrl.text.trim();
                      if (rid.isEmpty || rsn.length < 10) {
                        setS(() => err = 'Valid Record ID and justification (>= 10 characters) are required.');
                        return;
                      }
                      setS(() => busy = true);
                      try {
                        await ref.read(systemAdminApiServiceProvider).requestReversal(
                              recordId: rid,
                              recordType: recType,
                              reason: rsn,
                              branchId: selBranch,
                            );
                        if (ctx.mounted) Navigator.pop(ctx, true);
                      } catch (e) {
                        setS(() {
                          err = AppErrorDetails.from(e).message;
                          busy = false;
                        });
                      }
                    },
              child: Text(busy ? 'Submitting...' : 'Submit Reversal Request'),
            ),
          ],
        ),
      ),
    );
    recIdCtrl.dispose();
    reasonCtrl.dispose();
    if (submitted == true) {
      widget.onFlash('Reversal request created. Another authorized reviewer must approve.');
      await _load();
    }
  }

  Future<String?> _promptReasonDialog(String title, String hint, {bool requiredText = false}) async {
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
              if (err != null) ...[
                Text(err!, style: const TextStyle(color: Colors.red, fontSize: 12.5)),
                const SizedBox(height: 8),
              ],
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
                final txt = ctrl.text.trim();
                if (requiredText && txt.length < 5) {
                  setS(() => err = 'Please enter at least 5 characters.');
                  return;
                }
                Navigator.pop(ctx, txt);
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

  Future<void> _executeAction(Future<Map<String, dynamic>> Function() fn, String fallbackMsg) async {
    setState(() => _acting = true);
    try {
      final res = await fn();
      widget.onFlash(res['message']?.toString() ?? fallbackMsg);
      await _load();
    } catch (e) {
      widget.onFlash(AppErrorDetails.from(e).message, isError: true);
    } finally {
      if (mounted) setState(() => _acting = false);
    }
  }

  List<Map<String, dynamic>> _listOf(String key) {
    final raw = _summary[key] as List<dynamic>? ?? const [];
    return raw.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = IcareSurfaceTokens.of(context);
    ref.listen<int>(systemControlRefreshSignalProvider, (p, n) {
      if (n != p) _load();
    });

    final counts = (_summary['counts'] as Map?)?.cast<String, dynamic>() ?? const {};
    final withdrawals = _listOf('withdrawals');
    final reversals = _listOf('reversals');
    final treasury = _listOf('treasury_requests');
    final profileUpdates = _listOf('profile_updates');
    final transfers = _listOf('transfers');
    final eods = _listOf('eod_confirmations');
    final api = ref.read(systemAdminApiServiceProvider);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ScToolbar(
          filters: [
            ScFilterDropdown<String>(
              label: 'Branch Scope',
              value: _branchFilter,
              items: [
                const DropdownMenuItem(value: 'ALL', child: Text('All Branches')),
                ...widget.branches.map((b) => DropdownMenuItem(value: b['branch_id'].toString(), child: Text(b['name'].toString()))),
              ],
              onChanged: (v) {
                setState(() => _branchFilter = v ?? 'ALL');
                _load();
              },
            ),
            ChoiceChip(
              label: Text('All (${counts['total'] ?? 0})'),
              selected: _queueFilter == 'ALL',
              onSelected: (_) => setState(() => _queueFilter = 'ALL'),
            ),
            ChoiceChip(
              label: Text('Withdrawals (${counts['withdrawals'] ?? 0})'),
              selected: _queueFilter == 'WITHDRAWALS',
              onSelected: (_) => setState(() => _queueFilter = 'WITHDRAWALS'),
            ),
            ChoiceChip(
              label: Text('Reversals (${counts['reversals'] ?? 0})'),
              selected: _queueFilter == 'REVERSALS',
              onSelected: (_) => setState(() => _queueFilter = 'REVERSALS'),
            ),
            ChoiceChip(
              label: Text('Treasury (${counts['treasury'] ?? 0})'),
              selected: _queueFilter == 'TREASURY',
              onSelected: (_) => setState(() => _queueFilter = 'TREASURY'),
            ),
            ChoiceChip(
              label: Text('Profile Updates (${counts['profile_updates'] ?? 0})'),
              selected: _queueFilter == 'PROFILE_UPDATES',
              onSelected: (_) => setState(() => _queueFilter = 'PROFILE_UPDATES'),
            ),
            ChoiceChip(
              label: Text('Transfers (${counts['transfers'] ?? 0})'),
              selected: _queueFilter == 'TRANSFERS',
              onSelected: (_) => setState(() => _queueFilter = 'TRANSFERS'),
            ),
            ChoiceChip(
              label: Text('EOD Sign-Off (${counts['eod'] ?? 0})'),
              selected: _queueFilter == 'EOD',
              onSelected: (_) => setState(() => _queueFilter = 'EOD'),
            ),
          ],
          actions: [
            ElevatedButton.icon(
              onPressed: _acting ? null : _openRequestReversalDialog,
              icon: const Icon(Icons.undo_outlined, size: 17),
              label: const Text('Request Reversal'),
            ),
          ],
        ),
        const SizedBox(height: 12),
        if (_loading)
          const IcareDashboardSkeleton()
        else if (_error != null)
          ScEmptyState(icon: Icons.error_outline, title: 'Unable to Load Approval Queues', subtitle: _error!)
        else if ((counts['total'] ?? 0) == 0)
          const ScEmptyState(
            icon: Icons.verified_outlined,
            title: 'All Approval Queues Clear',
            subtitle: 'No pending withdrawals, reversals, treasury requests, transfers, profile edits, or EOD sign-offs match the current filter.',
          )
        else ...[
          if ((_queueFilter == 'ALL' || _queueFilter == 'WITHDRAWALS') && withdrawals.isNotEmpty) ...[
            _buildSectionCard(
              context,
              title: 'Pending Savings Withdrawals (${withdrawals.length})',
              rows: withdrawals.map((w) {
                final selfOwned = _isSelfOwned(null, w['requested_by']?.toString());
                return _ApprovalRowItem(
                  title: '${w['client_name']} (${w['savings_type']} · ${w['operation_type']})',
                  subtitle: '${w['branch_name']} · ${CurrencyFormatter.formatNaira((w['amount'] as num?) ?? 0)} · Req by ${w['requested_by']} · ${w['operational_date']}',
                  status: w['status']?.toString() ?? 'PENDING',
                  selfOwned: selfOwned,
                  acting: _acting,
                  onApprove: () => _executeAction(
                    () => api.actOnWithdrawal(w['id'].toString(), 'APPROVE'),
                    'Withdrawal approved and posted.',
                  ),
                  onReject: () async {
                    final rsn = await _promptReasonDialog('Reject Withdrawal', 'Rejection Reason', requiredText: true);
                    if (rsn != null) {
                      await _executeAction(
                        () => api.actOnWithdrawal(w['id'].toString(), 'REJECT', reasonOrNotes: rsn),
                        'Withdrawal rejected.',
                      );
                    }
                  },
                );
              }).toList(),
            ),
            const SizedBox(height: 12),
          ],
          if ((_queueFilter == 'ALL' || _queueFilter == 'REVERSALS') && reversals.isNotEmpty) ...[
            _buildSectionCard(
              context,
              title: 'Pending Transaction Reversals (${reversals.length})',
              rows: reversals.map((c) {
                final selfOwned = _isSelfOwned(c['requested_by']?.toString(), c['requested_by_name']?.toString());
                return _ApprovalRowItem(
                  title: '${c['record_type']} · Record ${c['record_id'].toString().substring(0, c['record_id'].toString().length.clamp(0, 8))}',
                  subtitle: '${c['branch_name']} · Req by ${c['requested_by_name']} · Reason: ${c['reason']}',
                  status: c['status']?.toString() ?? 'Pending',
                  selfOwned: selfOwned,
                  acting: _acting,
                  onApprove: () => _executeAction(
                    () => api.actOnReversal(c['id'].toString(), 'APPROVE'),
                    'Reversal approved and posted.',
                  ),
                  onReject: () => _executeAction(
                    () => api.actOnReversal(c['id'].toString(), 'REJECT'),
                    'Reversal request rejected.',
                  ),
                );
              }).toList(),
            ),
            const SizedBox(height: 12),
          ],
          if ((_queueFilter == 'ALL' || _queueFilter == 'TREASURY') && treasury.isNotEmpty) ...[
            _buildSectionCard(
              context,
              title: 'Pending Branch Treasury Requests (${treasury.length})',
              rows: treasury.map((t) {
                final selfOwned = _isSelfOwned(t['requested_by']?.toString(), t['requested_by_name']?.toString());
                return _ApprovalRowItem(
                  title: '${t['request_kind']} (${t['category']}) · ${CurrencyFormatter.formatNaira((t['amount'] as num?) ?? 0)}',
                  subtitle: '${t['branch_name']} · ${t['posting_date']} · Req by ${t['requested_by_name']} · ${t['reason']}',
                  status: t['status']?.toString() ?? 'PENDING',
                  selfOwned: selfOwned,
                  acting: _acting,
                  onApprove: () => _executeAction(
                    () => api.actOnTreasuryRequest(t['id'].toString(), 'APPROVE'),
                    'Treasury request approved.',
                  ),
                  onReject: () async {
                    final rsn = await _promptReasonDialog('Reject Treasury Request', 'Review Reason', requiredText: true);
                    if (rsn != null) {
                      await _executeAction(
                        () => api.actOnTreasuryRequest(t['id'].toString(), 'REJECT', reasonOrNotes: rsn),
                        'Treasury request rejected.',
                      );
                    }
                  },
                );
              }).toList(),
            ),
            const SizedBox(height: 12),
          ],
          if ((_queueFilter == 'ALL' || _queueFilter == 'PROFILE_UPDATES') && profileUpdates.isNotEmpty) ...[
            _buildSectionCard(
              context,
              title: 'Pending Member Profile Update Requests (${profileUpdates.length})',
              rows: profileUpdates.map((p) {
                final selfOwned = _isSelfOwned(p['requested_by']?.toString(), p['requested_by_name']?.toString());
                return _ApprovalRowItem(
                  title: '${p['client_name']} (${p['client_code']})',
                  subtitle: '${p['branch_name']} · Req by ${p['requested_by_name']}',
                  status: 'PENDING',
                  selfOwned: selfOwned,
                  acting: _acting,
                  onApprove: () => _executeAction(
                    () => api.actOnProfileUpdate(p['request_id'].toString(), 'APPROVE'),
                    'Member profile update approved.',
                  ),
                  onReject: () async {
                    final rsn = await _promptReasonDialog('Reject Profile Update', 'Rejection Reason', requiredText: true);
                    if (rsn != null) {
                      await _executeAction(
                        () => api.actOnProfileUpdate(p['request_id'].toString(), 'REJECT', reasonOrNotes: rsn),
                        'Profile update rejected.',
                      );
                    }
                  },
                );
              }).toList(),
            ),
            const SizedBox(height: 12),
          ],
          if ((_queueFilter == 'ALL' || _queueFilter == 'TRANSFERS') && transfers.isNotEmpty) ...[
            _buildSectionCard(
              context,
              title: 'Pending Inter-Branch Transfers (${transfers.length})',
              rows: transfers.map((tr) {
                final selfOwned = _isSelfOwned(tr['transferred_by']?.toString(), tr['transferred_by_name']?.toString());
                return _ApprovalRowItem(
                  title: '${tr['transfer_type']} · ${tr['from_branch_name']} -> ${tr['to_branch_name']}',
                  subtitle: 'Reason: ${tr['reason']}',
                  status: tr['status']?.toString() ?? 'PENDING',
                  selfOwned: selfOwned,
                  acting: _acting,
                  onApprove: () => _executeAction(
                    () => api.actOnTransfer(tr['transfer_id'].toString(), 'APPROVE'),
                    'Transfer signed off cleanly.',
                  ),
                  onReject: () async {
                    final rsn = await _promptReasonDialog('Reject Transfer', 'Rejection Reason', requiredText: true);
                    if (rsn != null) {
                      await _executeAction(
                        () => api.actOnTransfer(tr['transfer_id'].toString(), 'REJECT', reasonOrNotes: rsn),
                        'Transfer rejected.',
                      );
                    }
                  },
                );
              }).toList(),
            ),
            const SizedBox(height: 12),
          ],
          if ((_queueFilter == 'ALL' || _queueFilter == 'EOD') && eods.isNotEmpty)
            _buildSectionCard(
              context,
              title: 'Pending / Returned End-of-Day Confirmations (${eods.length})',
              rows: eods.map((eod) {
                return _ApprovalRowItem(
                  title: '${eod['branch_name']} · ${eod['closure_date']}',
                  subtitle: 'Area: ${eod['area_name']} · Variance ${CurrencyFormatter.formatNaira((eod['cash_variance'] as num?) ?? 0)} · ${eod['notes']}',
                  status: eod['status']?.toString() ?? 'PENDING',
                  selfOwned: false,
                  acting: _acting,
                  onApprove: () => _executeAction(
                    () => api.actOnEodConfirmation(
                      branchId: eod['branch_id'].toString(),
                      closureDate: eod['closure_date'].toString(),
                      action: 'APPROVE',
                    ),
                    'Branch EOD confirmed.',
                  ),
                  onReject: () async {
                    final rsn = await _promptReasonDialog('Return Branch EOD', 'Supervisory Correction Notes', requiredText: true);
                    if (rsn != null) {
                      await _executeAction(
                        () => api.actOnEodConfirmation(
                          branchId: eod['branch_id'].toString(),
                          closureDate: eod['closure_date'].toString(),
                          action: 'REJECT',
                          reasonOrNotes: rsn,
                        ),
                        'Branch EOD returned for correction.',
                      );
                    }
                  },
                );
              }).toList(),
            ),
          if (tokens.surface == Colors.transparent) const SizedBox.shrink(),
        ],
      ],
    );
  }

  Widget _buildSectionCard(BuildContext context, {required String title, required List<Widget> rows}) {
    final tokens = IcareSurfaceTokens.of(context);
    return IcareCard(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w800, color: tokens.textPrimary)),
          const Divider(height: 18),
          ...rows,
        ],
      ),
    );
  }
}

class _ApprovalRowItem extends StatelessWidget {
  final String title;
  final String subtitle;
  final String status;
  final bool selfOwned;
  final bool acting;
  final VoidCallback onApprove;
  final VoidCallback onReject;

  const _ApprovalRowItem({
    required this.title,
    required this.subtitle,
    required this.status,
    required this.selfOwned,
    required this.acting,
    required this.onApprove,
    required this.onReject,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = IcareSurfaceTokens.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5, color: tokens.textPrimary)),
                const SizedBox(height: 2),
                Text(subtitle, style: TextStyle(fontSize: 12, color: tokens.textMuted)),
              ],
            ),
          ),
          const SizedBox(width: 10),
          IcareStatusBadge.fromStatus(status),
          const SizedBox(width: 10),
          if (selfOwned)
            const IcareStatusBadge(label: 'Two-person approval required', variant: IcareBadgeVariant.warning, showDot: false)
          else ...[
            OutlinedButton(
              onPressed: acting ? null : onReject,
              child: Text('Reject', style: TextStyle(color: tokens.dangerText)),
            ),
            const SizedBox(width: 6),
            ElevatedButton(
              onPressed: acting ? null : onApprove,
              child: const Text('Approve'),
            ),
          ],
        ],
      ),
    );
  }
}
