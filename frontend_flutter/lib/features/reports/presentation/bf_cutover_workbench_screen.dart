import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../../core/auth/auth_controller.dart';
import '../../../core/auth/auth_state.dart';
import '../../../core/auth/role_utils.dart';
import '../../../core/errors/app_error_formatter.dart';
import '../../../core/theme/icare_motion.dart';
import '../../../core/theme/icare_theme_tokens.dart';
import '../../../core/utils/currency_formatter.dart';
import '../../../core/widgets/icare_card.dart';
import '../../../core/widgets/icare_data_table.dart';
import '../../../core/widgets/icare_sheet_container.dart';
import '../../../core/widgets/icare_skeleton_loader.dart';
import '../../../core/widgets/icare_status_badge.dart';
import '../data/bf_governance_api_service.dart';

/// Tamper-Proof Brought Forward (B/F) & Cutover Balances Governance Workbench.
/// Strictly accessible ONLY to Area Managers (assigned branches) and Head Office Admin / Super Admin.
class BfCutoverWorkbenchScreen extends ConsumerStatefulWidget {
  const BfCutoverWorkbenchScreen({super.key});

  @override
  ConsumerState<BfCutoverWorkbenchScreen> createState() =>
      _BfCutoverWorkbenchScreenState();
}

class _BfCutoverWorkbenchScreenState
    extends ConsumerState<BfCutoverWorkbenchScreen> {
  String? _selectedBranchId;
  String? _loadedWorkspaceBranchId;
  String? _flashMsg;
  bool _flashErr = false;
  bool _busy = false;
  bool _lockImmediately = false;
  DateTime _cutoverDate = DateTime.now();

  final _vaultBfCtrl = TextEditingController();
  final _bankBfCtrl = TextEditingController();
  final _overdueBfCtrl = TextEditingController();
  final _bank1NameCtrl = TextEditingController();
  final _bank1AccCtrl = TextEditingController();
  final _bank1BalCtrl = TextEditingController();
  final _bank2NameCtrl = TextEditingController();
  final _bank2AccCtrl = TextEditingController();
  final _bank2BalCtrl = TextEditingController();
  final _retainedCtrl = TextEditingController();
  final _hoAllocCtrl = TextEditingController();
  final _lapseResCtrl = TextEditingController();
  final _tbInternalCtrl = TextEditingController();
  final _notesCtrl = TextEditingController();
  final Map<String, TextEditingController> _coOpeningCtrls = {};

  @override
  void dispose() {
    for (final c in [
      _vaultBfCtrl,
      _bankBfCtrl,
      _overdueBfCtrl,
      _bank1NameCtrl,
      _bank1AccCtrl,
      _bank1BalCtrl,
      _bank2NameCtrl,
      _bank2AccCtrl,
      _bank2BalCtrl,
      _retainedCtrl,
      _hoAllocCtrl,
      _lapseResCtrl,
      _tbInternalCtrl,
      _notesCtrl,
    ]) {
      c.dispose();
    }
    for (final c in _coOpeningCtrls.values) {
      c.dispose();
    }
    super.dispose();
  }

  void _populateWorkspaceFields(Map<String, dynamic> ws) {
    final activeCut = ws['active_cutover'] as Map<String, dynamic>?;
    final recon = ws['reconciliation'] as Map<String, dynamic>? ?? const {};
    final banks = (recon['banks'] as List<dynamic>? ?? const [])
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();

    final vBf = (activeCut?['vault_cash_bf'] ?? recon['cash_in_hand_bf'] as num?)
            ?.toDouble() ??
        0.0;
    final bBf = (activeCut?['bank_cash_bf'] as num?)?.toDouble() ??
        banks.fold<double>(
            0.0, (s, b) => s + ((b['opening_balance'] as num?)?.toDouble() ?? 0.0));
    final oBf = (activeCut?['overdue_bf'] ?? recon['overdue_bf'] as num?)
            ?.toDouble() ??
        0.0;

    _vaultBfCtrl.text = vBf > 0 ? vBf.toStringAsFixed(2) : '';
    _bankBfCtrl.text = bBf > 0 ? bBf.toStringAsFixed(2) : '';
    _overdueBfCtrl.text = oBf > 0 ? oBf.toStringAsFixed(2) : '';

    final b1 = banks.isNotEmpty ? banks[0] : const <String, dynamic>{};
    final b2 = banks.length > 1 ? banks[1] : const <String, dynamic>{};
    _bank1NameCtrl.text = b1['bank_name']?.toString() ?? '';
    _bank1AccCtrl.text = b1['account_number']?.toString() ?? '';
    _bank1BalCtrl.text = ((b1['opening_balance'] as num?)?.toDouble() ?? 0.0) > 0
        ? ((b1['opening_balance'] as num).toDouble()).toStringAsFixed(2)
        : '';
    _bank2NameCtrl.text = b2['bank_name']?.toString() ?? '';
    _bank2AccCtrl.text = b2['account_number']?.toString() ?? '';
    _bank2BalCtrl.text = ((b2['opening_balance'] as num?)?.toDouble() ?? 0.0) > 0
        ? ((b2['opening_balance'] as num).toDouble()).toStringAsFixed(2)
        : '';

    final ret = (recon['retained_earnings'] as num?)?.toDouble() ?? 0.0;
    final hoAl =
        (recon['head_office_asset_allocation'] as num?)?.toDouble() ?? 0.0;
    final lapR = (recon['lapse_deposit_reserve'] as num?)?.toDouble() ?? 0.0;
    final tbInt = (recon['tb_fund_internal'] as num?)?.toDouble() ?? 0.0;

    _retainedCtrl.text = ret > 0 ? ret.toStringAsFixed(2) : '';
    _hoAllocCtrl.text = hoAl > 0 ? hoAl.toStringAsFixed(2) : '';
    _lapseResCtrl.text = lapR > 0 ? lapR.toStringAsFixed(2) : '';
    _tbInternalCtrl.text = tbInt > 0 ? tbInt.toStringAsFixed(2) : '';
    _notesCtrl.text = activeCut?['notes']?.toString() ?? '';

    for (final c in _coOpeningCtrls.values) {
      c.dispose();
    }
    _coOpeningCtrls.clear();

    final savedCo = (activeCut?['co_opening_balances'] as List<dynamic>? ?? const [])
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
    final savedByOid = {
      for (final item in savedCo)
        (item['officer_id']?.toString() ?? ''):
            ((item['opening_balance'] as num?)?.toDouble() ?? 0.0),
    };

    final officers = (ws['officers'] as List<dynamic>? ?? const [])
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
    for (final o in officers) {
      final oid = o['officer_id']?.toString() ?? '';
      if (oid.isEmpty) continue;
      final existingBal = savedByOid[oid] ?? 0.0;
      _coOpeningCtrls[oid] = TextEditingController(
        text: existingBal > 0 ? existingBal.toStringAsFixed(2) : '',
      );
    }

    if (activeCut != null && activeCut['cutover_date'] != null) {
      final parsed = DateTime.tryParse(activeCut['cutover_date'].toString());
      if (parsed != null) _cutoverDate = parsed;
    }
  }

  double _parse(TextEditingController ctrl) {
    final clean = ctrl.text.replaceAll(',', '').trim();
    return double.tryParse(clean) ?? 0.0;
  }

  void _showFlash(String msg, {bool isErr = false}) {
    if (!mounted) return;
    setState(() {
      _flashMsg = msg;
      _flashErr = isErr;
    });
  }

  Future<void> _sealCutover(
    String branchId,
    Map<String, dynamic> ws,
    bool isAdmin,
  ) async {
    final officers = (ws['officers'] as List<dynamic>? ?? const [])
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();

    final coInputs = officers
        .where((o) => (o['officer_id']?.toString() ?? '').isNotEmpty)
        .map((o) {
      final oid = o['officer_id'].toString();
      final ctrl = _coOpeningCtrls[oid];
      return {
        'officer_id': oid,
        'officer_name': o['full_name']?.toString() ?? 'Officer',
        'opening_balance': ctrl != null ? _parse(ctrl) : 0.0,
      };
    }).toList();

    final banks = <Map<String, dynamic>>[];
    if (_bank1NameCtrl.text.trim().isNotEmpty || _parse(_bank1BalCtrl) > 0) {
      banks.add({
        'bank_name': _bank1NameCtrl.text.trim(),
        'account_number': _bank1AccCtrl.text.trim(),
        'opening_balance': _parse(_bank1BalCtrl),
      });
    }
    if (_bank2NameCtrl.text.trim().isNotEmpty || _parse(_bank2BalCtrl) > 0) {
      banks.add({
        'bank_name': _bank2NameCtrl.text.trim(),
        'account_number': _bank2AccCtrl.text.trim(),
        'opening_balance': _parse(_bank2BalCtrl),
      });
    }

    setState(() => _busy = true);
    try {
      final api = ref.read(bfGovernanceApiServiceProvider);
      await api.sealCutover({
        'branch_id': branchId,
        'cutover_date': DateFormat('yyyy-MM-dd').format(_cutoverDate),
        'vault_cash_bf': _parse(_vaultBfCtrl),
        'bank_cash_bf': _parse(_bankBfCtrl),
        'overdue_bf': _parse(_overdueBfCtrl),
        'co_opening_balances': coInputs,
        if (banks.isNotEmpty) 'banks': banks,
        if (_retainedCtrl.text.trim().isNotEmpty)
          'retained_earnings': _parse(_retainedCtrl),
        if (_hoAllocCtrl.text.trim().isNotEmpty)
          'head_office_asset_allocation': _parse(_hoAllocCtrl),
        if (_lapseResCtrl.text.trim().isNotEmpty)
          'lapse_deposit_reserve': _parse(_lapseResCtrl),
        if (_tbInternalCtrl.text.trim().isNotEmpty)
          'tb_fund_internal': _parse(_tbInternalCtrl),
        'lock_immediately': isAdmin && _lockImmediately,
        if (_notesCtrl.text.trim().isNotEmpty) 'notes': _notesCtrl.text.trim(),
      });
      _showFlash('Brought-Forward Cutover Balances sealed and posted cleanly.');
      ref.invalidate(bfGovernanceOverviewProvider);
      ref.invalidate(bfBranchWorkspaceProvider(branchId));
      _loadedWorkspaceBranchId = null;
    } catch (e) {
      _showFlash(AppErrorDetails.from(e).message, isErr: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _lockCutover(String cutoverId, String branchId) async {
    setState(() => _busy = true);
    try {
      await ref.read(bfGovernanceApiServiceProvider).lockCutover(cutoverId);
      _showFlash('B/F Cutover permanently locked by Head Office Administration.');
      ref.invalidate(bfGovernanceOverviewProvider);
      ref.invalidate(bfBranchWorkspaceProvider(branchId));
      _loadedWorkspaceBranchId = null;
    } catch (e) {
      _showFlash(AppErrorDetails.from(e).message, isErr: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _reverseCutover(String cutoverId, String branchId) async {
    final reasonCtrl = TextEditingController();
    final ok = await showIcareAdaptiveSheet<bool>(
      context: context,
      fitContent: true,
      desktopConstraints: const BoxConstraints(maxWidth: 460),
      builder: (ctx, isDialog) => IcareSheetContainer(
        isDialog: isDialog,
        title: 'Reverse B/F Cutover',
        icon: Icons.history_rounded,
        body: TextField(
          controller: reasonCtrl,
          maxLines: 3,
          decoration: const InputDecoration(
            labelText: 'Audit Reason (min 5 chars)',
            hintText: 'Explain why cutover is reversed',
          ),
        ),
        secondaryAction: OutlinedButton(
          onPressed: () => Navigator.pop(ctx, false),
          style: IcareSheetContainer.secondaryButtonStyle(
            IcareSurfaceTokens.of(ctx),
            isDialog: isDialog,
          ),
          child: const Text('Cancel'),
        ),
        primaryAction: ElevatedButton(
          onPressed: () => Navigator.pop(ctx, true),
          style: IcareSheetContainer.primaryButtonStyle(
            IcareSurfaceTokens.of(ctx),
            backgroundColor: const Color(0xFFDC2626),
            isDialog: isDialog,
          ),
          child: const Text('Reverse Cutover'),
        ),
      ),
    );
    final reason = reasonCtrl.text.trim();
    reasonCtrl.dispose();
    if (ok != true || reason.length < 5) {
      if (ok == true) {
        _showFlash('Please provide a clear audit reason (minimum 5 characters).', isErr: true);
      }
      return;
    }

    setState(() => _busy = true);
    try {
      await ref.read(bfGovernanceApiServiceProvider).reverseCutover(cutoverId, reason);
      _showFlash('B/F Cutover reversed cleanly with full audit entries.');
      ref.invalidate(bfGovernanceOverviewProvider);
      ref.invalidate(bfBranchWorkspaceProvider(branchId));
      _loadedWorkspaceBranchId = null;
    } catch (e) {
      _showFlash(AppErrorDetails.from(e).message, isErr: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = IcareSurfaceTokens.of(context);
    final auth = ref.watch(authControllerProvider);
    final user = auth is AuthStateAuthenticated ? auth.user : null;
    final role = user?.role ?? '';
    final isAm = IcareRoleUtils.isAm(role);
    final isAdmin = IcareRoleUtils.isAdmin(role);

    if (!isAm && !isAdmin) {
      return IcareCard(
        topAccentColor: tokens.dangerDot,
        child: Row(
          children: [
            Icon(Icons.lock_outline, color: tokens.dangerDot, size: 22),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                'Access Restricted: Brought-Forward & Cutover Balances are governed exclusively by Area Management and Head Office Administration.',
                style: TextStyle(color: tokens.dangerText, fontWeight: FontWeight.w700),
              ),
            ),
          ],
        ),
      );
    }

    final overviewAsync = ref.watch(bfGovernanceOverviewProvider);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        IcareCard(
          topAccentColor: tokens.brandPrimary,
          padding: const EdgeInsets.all(16),
          child: Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 12,
            runSpacing: 8,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Brought-Forward (B/F) & Cutover Governance Workbench',
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w800,
                      color: tokens.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    isAm
                        ? 'Seal verified opening branch vault, bank reserve, overdue B/F, and officer closing cash balances for clean migration from manual books.'
                        : 'Head Office oversight over branch cutover seals, permanent lock controls, and symmetric ledger reversals.',
                    style: TextStyle(fontSize: 12, color: tokens.textMuted),
                  ),
                ],
              ),
              IconButton(
                tooltip: 'Refresh B/F Governance',
                onPressed: () {
                  ref.invalidate(bfGovernanceOverviewProvider);
                  if (_selectedBranchId != null) {
                    _loadedWorkspaceBranchId = null;
                    ref.invalidate(bfBranchWorkspaceProvider(_selectedBranchId!));
                  }
                },
                icon: const Icon(Icons.refresh_rounded),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        if (_flashMsg != null) ...[
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: _flashErr ? tokens.dangerBg : tokens.successBg,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                  color: _flashErr ? tokens.dangerBorder : tokens.successBorder),
            ),
            child: Row(
              children: [
                Icon(
                  _flashErr ? Icons.error_outline : Icons.check_circle_outline,
                  color: _flashErr ? tokens.dangerDot : tokens.successDot,
                  size: 18,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    _flashMsg!,
                    style: TextStyle(
                      fontWeight: FontWeight.w600,
                      color: _flashErr ? tokens.dangerText : tokens.successText,
                    ),
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.close, size: 16),
                  onPressed: () => setState(() => _flashMsg = null),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
        ],
        overviewAsync.when(
          loading: () => const IcareDashboardSkeleton(),
          error: (e, _) => IcareCard(
            topAccentColor: tokens.dangerDot,
            child: Text(AppErrorDetails.from(e).message,
                style: TextStyle(color: tokens.dangerText)),
          ),
          data: (ov) {
            final branches = (ov['branches'] as List<dynamic>? ?? const [])
                .whereType<Map>()
                .map((e) => Map<String, dynamic>.from(e))
                .toList();

            if (branches.isEmpty) {
              return const IcareCard(
                child: Text('No operational branches assigned to your B/F governance scope.'),
              );
            }

            final effectiveBid = _selectedBranchId != null &&
                    branches.any((b) => b['branch_id'].toString() == _selectedBranchId)
                ? _selectedBranchId!
                : branches.first['branch_id'].toString();

            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                IcareCard(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Scoped Branches Cutover Status (${branches.length})',
                        style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w800,
                            color: tokens.textPrimary),
                      ),
                      const SizedBox(height: 10),
                      IcareDataTable(
                        minWidth: 920,
                        columns: const [
                          DataColumn(label: Text('Branch')),
                          DataColumn(label: Text('Status')),
                          DataColumn(label: Text('Cutover Date')),
                          DataColumn(label: Text('Live Vault'), numeric: true),
                          DataColumn(label: Text('Live Bank'), numeric: true),
                          DataColumn(label: Text('Vault B/F'), numeric: true),
                          DataColumn(label: Text('Bank B/F'), numeric: true),
                          DataColumn(label: Text('Overdue B/F'), numeric: true),
                          DataColumn(label: Text('Action')),
                        ],
                        rows: branches.map((b) {
                          final bid = b['branch_id'].toString();
                          final st = b['status']?.toString() ?? 'NOT_STARTED';
                          final isSel = bid == effectiveBid;
                          return DataRow(
                            selected: isSel,
                            cells: [
                              DataCell(Text(
                                b['branch_name']?.toString() ?? 'Branch',
                                style: TextStyle(
                                  fontWeight: FontWeight.w700,
                                  color: isSel ? tokens.brandPrimary : tokens.textPrimary,
                                ),
                              )),
                              DataCell(IcareStatusBadge.fromStatus(st.replaceAll('_', ' '))),
                              DataCell(Text(b['cutover_date']?.toString() ?? '—')),
                              DataCell(Text(CurrencyFormatter.formatNaira((b['live_vault_cash'] as num?)?.toDouble() ?? 0.0))),
                              DataCell(Text(CurrencyFormatter.formatNaira((b['live_bank_cash'] as num?)?.toDouble() ?? 0.0))),
                              DataCell(Text(CurrencyFormatter.formatNaira((b['vault_cash_bf'] as num?)?.toDouble() ?? 0.0))),
                              DataCell(Text(CurrencyFormatter.formatNaira((b['bank_cash_bf'] as num?)?.toDouble() ?? 0.0))),
                              DataCell(Text(CurrencyFormatter.formatNaira((b['overdue_bf'] as num?)?.toDouble() ?? 0.0))),
                              DataCell(
                                TextButton(
                                  onPressed: () {
                                    setState(() {
                                      _selectedBranchId = bid;
                                      _loadedWorkspaceBranchId = null;
                                    });
                                  },
                                  child: Text(isSel ? 'Active' : 'Configure B/F'),
                                ),
                              ),
                            ],
                          );
                        }).toList(),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 16),
                _buildWorkspacePanel(context, tokens, effectiveBid, isAdmin),
              ],
            );
          },
        ),
      ],
    );
  }

  Widget _buildWorkspacePanel(
    BuildContext context,
    IcareSurfaceTokens tokens,
    String branchId,
    bool isAdmin,
  ) {
    final wsAsync = ref.watch(bfBranchWorkspaceProvider(branchId));
    return wsAsync.when(
      loading: () => const IcareSkeletonLoader(height: 240),
      error: (e, _) => IcareCard(
        topAccentColor: tokens.dangerDot,
        child: Text(AppErrorDetails.from(e).message,
            style: TextStyle(color: tokens.dangerText)),
      ),
      data: (ws) {
        if (_loadedWorkspaceBranchId != branchId) {
          _loadedWorkspaceBranchId = branchId;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) {
              setState(() => _populateWorkspaceFields(ws));
            }
          });
        }

        final branch = ws['branch'] as Map<String, dynamic>? ?? const {};
        final activeCut = ws['active_cutover'] as Map<String, dynamic>?;
        final canSeal = ws['can_seal'] == true;
        final canAdminLock = ws['can_admin_lock'] == true;
        final canReverse = ws['can_reverse'] == true;
        final liveVault = (ws['live_vault_cash'] as num?)?.toDouble() ?? 0.0;
        final liveBank = (ws['live_bank_cash'] as num?)?.toDouble() ?? 0.0;
        final officers = (ws['officers'] as List<dynamic>? ?? const [])
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList();

        final activeStatus = activeCut?['status']?.toString() ?? 'UNSEALED';
        final activeCutId = activeCut?['cutover_id']?.toString();
        final isLocked = activeStatus == 'ADMIN_LOCKED';

        return IcareCard(
          padding: const EdgeInsets.all(16),
          topAccentColor: isLocked ? tokens.textPrimary : tokens.brandPrimary,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 12,
                runSpacing: 8,
                children: [
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '${branch['name'] ?? 'Branch'} — Cutover Balance Configuration',
                        style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w800,
                            color: tokens.textPrimary),
                      ),
                      Text(
                        'Live Branch Vault Cash: ${CurrencyFormatter.formatNaira(liveVault)} • Live Bank Reserve: ${CurrencyFormatter.formatNaira(liveBank)}',
                        style: TextStyle(fontSize: 12, color: tokens.textMuted),
                      ),
                    ],
                  ),
                  Wrap(
                    spacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      IcareStatusBadge.fromStatus(activeStatus.replaceAll('_', ' ')),
                      if (canAdminLock &&
                          activeCutId != null &&
                          activeStatus == 'AM_SEALED')
                        ElevatedButton.icon(
                          onPressed: _busy ? null : () => _lockCutover(activeCutId, branchId),
                          icon: const Icon(Icons.lock_outline, size: 15, color: Colors.white),
                          label: const Text('Lock Permanently',
                              style: TextStyle(color: Colors.white, fontWeight: FontWeight.w700)),
                          style: ElevatedButton.styleFrom(backgroundColor: tokens.brandPrimaryDark),
                        ),
                      if (canReverse && activeCutId != null)
                        OutlinedButton.icon(
                          onPressed: _busy ? null : () => _reverseCutover(activeCutId, branchId),
                          icon: Icon(Icons.undo_outlined, size: 15, color: tokens.dangerText),
                          label: Text('Reverse Cutover',
                              style: TextStyle(color: tokens.dangerText, fontWeight: FontWeight.w700)),
                          style: OutlinedButton.styleFrom(
                            side: BorderSide(color: tokens.dangerBorder),
                          ),
                        ),
                    ],
                  ),
                ],
              ),
              const SizedBox(height: 14),
              Wrap(
                spacing: 12,
                runSpacing: 12,
                children: [
                  SizedBox(
                    width: 210,
                    child: OutlinedButton.icon(
                      onPressed: canSeal && !_busy
                          ? () async {
                              final d = await showDatePicker(
                                context: context,
                                initialDate: _cutoverDate,
                                firstDate: DateTime(2024),
                                lastDate: DateTime.now().add(const Duration(days: 30)),
                              );
                              if (d != null) setState(() => _cutoverDate = d);
                            }
                          : null,
                      icon: const Icon(Icons.event_outlined, size: 16),
                      label: Text(
                          'Cutover Date: ${DateFormat('yyyy-MM-dd').format(_cutoverDate)}'),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              LayoutBuilder(
                builder: (ctx, c) {
                  final w = c.maxWidth < 640 ? c.maxWidth : (c.maxWidth - 24) / 3;
                  return Wrap(
                    spacing: 12,
                    runSpacing: 12,
                    children: [
                      _numField('Branch Vault Cash B/F (₦)', _vaultBfCtrl, w, enabled: canSeal),
                      _numField('Bank Reserve B/F (₦)', _bankBfCtrl, w, enabled: canSeal),
                      _numField('Opening Overdue B/F (₦)', _overdueBfCtrl, w, enabled: canSeal),
                      _numField('Bank 1 Name', _bank1NameCtrl, w, enabled: canSeal, isNumber: false),
                      _numField('Bank 1 Account No.', _bank1AccCtrl, w, enabled: canSeal, isNumber: false),
                      _numField('Bank 1 Opening Balance (₦)', _bank1BalCtrl, w, enabled: canSeal),
                      _numField('Bank 2 Name', _bank2NameCtrl, w, enabled: canSeal, isNumber: false),
                      _numField('Bank 2 Account No.', _bank2AccCtrl, w, enabled: canSeal, isNumber: false),
                      _numField('Bank 2 Opening Balance (₦)', _bank2BalCtrl, w, enabled: canSeal),
                      _numField('Retained Earnings B/F (₦)', _retainedCtrl, w, enabled: canSeal),
                      _numField('HO Asset Allocation B/F (₦)', _hoAllocCtrl, w, enabled: canSeal),
                      _numField('Lapse Deposit Reserve B/F (₦)', _lapseResCtrl, w, enabled: canSeal),
                      _numField('Internal Capital Fund B/F (₦)', _tbInternalCtrl, w, enabled: canSeal),
                    ],
                  );
                },
              ),
              if (officers.isNotEmpty) ...[
                const SizedBox(height: 16),
                Text(
                  'Credit Officer Verified Closing Cashbook Balances (B/F)',
                  style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w700,
                      color: tokens.textPrimary),
                ),
                const SizedBox(height: 8),
                LayoutBuilder(
                  builder: (ctx, c) {
                    final w = c.maxWidth < 640 ? c.maxWidth : (c.maxWidth - 12) / 2;
                    return Wrap(
                      spacing: 12,
                      runSpacing: 10,
                      children: officers.map((o) {
                        final oid = o['officer_id']?.toString() ?? '';
                        final ctrl = _coOpeningCtrls[oid];
                        if (ctrl == null) return const SizedBox.shrink();
                        return _numField(
                          '${o['full_name'] ?? 'Officer'} Closing Cash B/F (₦)',
                          ctrl,
                          w,
                          enabled: canSeal,
                        );
                      }).toList(),
                    );
                  },
                ),
              ],
              const SizedBox(height: 14),
              TextField(
                controller: _notesCtrl,
                enabled: canSeal,
                maxLines: 2,
                decoration: const InputDecoration(
                  labelText: 'Migration / Verification Audit Notes',
                  border: OutlineInputBorder(),
                ),
              ),
              if (canSeal) ...[
                const SizedBox(height: 12),
                Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 12,
                  runSpacing: 8,
                  children: [
                    if (isAdmin)
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Checkbox(
                            value: _lockImmediately,
                            onChanged: (v) =>
                                setState(() => _lockImmediately = v ?? false),
                          ),
                          const Text('Lock Permanently Upon Seal'),
                        ],
                      )
                    else
                      const SizedBox.shrink(),
                    ElevatedButton.icon(
                      onPressed:
                          _busy ? null : () => _sealCutover(branchId, ws, isAdmin),
                      icon: const Icon(Icons.verified_user_outlined,
                          size: 16, color: Colors.white),
                      label: Text(
                        _busy ? 'Posting B/F Seal...' : 'Seal B/F Cutover & Post Ledgers',
                        style: const TextStyle(
                            color: Colors.white, fontWeight: FontWeight.w700),
                      ),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: tokens.brandPrimaryDark,
                        padding: const EdgeInsets.symmetric(
                            horizontal: 18, vertical: 12),
                      ),
                    ),
                  ],
                ),
              ] else ...[
                const SizedBox(height: 12),
                Text(
                  'This branch already has an active sealed cutover. Head Office Administration can reverse it above if an adjustment is needed.',
                  style: TextStyle(fontSize: 12, color: tokens.textMuted),
                ),
              ],
            ],
          ),
        );
      },
    );
  }

  Widget _numField(
    String label,
    TextEditingController ctrl,
    double width, {
    bool enabled = true,
    bool isNumber = true,
  }) {
    return SizedBox(
      width: width,
      child: TextField(
        controller: ctrl,
        enabled: enabled,
        keyboardType: isNumber
            ? const TextInputType.numberWithOptions(decimal: true)
            : TextInputType.text,
        decoration: InputDecoration(
          isDense: true,
          labelText: label,
          border: const OutlineInputBorder(),
        ),
      ),
    );
  }
}
