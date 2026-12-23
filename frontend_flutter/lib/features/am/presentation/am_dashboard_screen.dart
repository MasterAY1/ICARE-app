// lib/features/am/presentation/am_dashboard_screen.dart
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../../../core/errors/app_error_formatter.dart';
import '../../../../core/utils/currency_formatter.dart';
import '../../../core/utils/par_health_utils.dart';
import '../../../core/theme/icare_motion.dart';
import '../../../core/theme/icare_theme_tokens.dart';
import '../../../core/widgets/icare_card.dart';
import '../../../core/widgets/icare_data_table.dart';
import '../../../core/widgets/icare_metric_card.dart';
import '../../../core/widgets/icare_skeleton_loader.dart';
import '../../../core/widgets/icare_status_badge.dart';
import 'widgets/am_dashboard_charts.dart';
import '../../../core/offline/connectivity_service.dart';
import '../../../core/offline/offline_database_service.dart';
import '../data/datasources/am_api_service.dart';
import '../data/models/am_dashboard_models.dart';
import '../../shared/presentation/co_app_scaffold.dart';
import '../../shared/utils/file_download_helper.dart';
import '../../onboarding/presentation/branch_onboarding_admin_screen.dart';
import '../../onboarding/presentation/branch_onboarding_portal_screen.dart';
import '../../onboarding/data/onboarding_api_service.dart';
import '../../onboarding/presentation/widgets/successful_delete_dialog.dart';
import '../../reports/data/datasources/reports_api_service.dart';
import '../../reports/data/models/report_models.dart';
import '../../reports/presentation/reports_export_screen.dart';
import '../../bm/presentation/master_cashbook_screen.dart';
import '../../bm/data/datasources/master_cashbook_api_service.dart';
import 'branch_inspection_screen.dart';
import 'officer_productivity_sheet.dart';

/// Provider for selected business date in AM dashboard
final amSelectedDateProvider = StateProvider<DateTime>((ref) => DateTime.now());

/// Provider for supervised branches monthly workflow submissions in AM Approvals Hub
final amMonthlyWorkflowSubmissionsProvider = FutureProvider.autoDispose<List<MonthlyWorkflowPendingBranchModel>>((ref) async {
  final api = ref.watch(reportsApiServiceProvider);
  final selectedDate = ref.watch(amSelectedDateProvider);
  return api.getPendingAmMonthlySubmissions(year: selectedDate.year, month: selectedDate.month);
});

/// Provider for loading AM Dashboard data
final amDashboardDataProvider = FutureProvider.autoDispose<AmDashboardDataModel>((ref) async {
  final api = ref.watch(amApiServiceProvider);
  final isOnline = ref.watch(isOnlineProvider);
  final dbService = ref.watch(offlineDatabaseServiceProvider);
  final selectedDate = ref.watch(amSelectedDateProvider);
  final dateStr = DateFormat('yyyy-MM-dd').format(selectedDate);

  if (!isOnline) {
    final cached = await dbService.getCachedDashboardData(role: 'am');
    if (cached != null) {
      return AmDashboardDataModel.fromJson(cached);
    }
  }

  try {
    final raw = await api.getAmDashboardDataRaw(businessDate: dateStr);
    dbService.cacheDashboardData(raw, role: 'am').ignore();
    return AmDashboardDataModel.fromJson(raw);
  } catch (err) {
    final cached = await dbService.getCachedDashboardData(role: 'am');
    if (cached != null) {
      return AmDashboardDataModel.fromJson(cached);
    }
    rethrow;
  }
});

class AmDashboardScreen extends ConsumerStatefulWidget {
  const AmDashboardScreen({super.key});

  @override
  ConsumerState<AmDashboardScreen> createState() => _AmDashboardScreenState();
}

class _AmDashboardScreenState extends ConsumerState<AmDashboardScreen> {
  String? _flashMessage;
  bool _isProcessing = false;
  final Set<String> _deletingSessionIds = {};

  // Approvals Hub Active Tab
  String _activeApprovalTab = 'Branch EOD Sign-Off';

  // Mobile Section Navigation: 'Overview', 'Branches', 'Approvals'
  String _mobileSectionTab = 'Overview';

  void _showFlash(String msg) {
    if (!mounted) return;
    setState(() => _flashMessage = msg);
  }

  void _clearFlash() {
    if (!mounted) return;
    setState(() => _flashMessage = null);
  }

  Future<void> _handleConfirmBranchEod(String branchId, String branchName, String closureDate) async {
    final notesController = TextEditingController();
    final confirm = await showIcareDialog<bool>(
      context: context,
      builder: (ctx) {
        final tokens = IcareSurfaceTokens.of(ctx);
        return AlertDialog(
          backgroundColor: tokens.surfaceElevated,
          title: Text('Confirm EOD — $branchName', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16, color: tokens.textPrimary)),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Are you sure you want to sign off on the daily EOD reconciliation for $branchName on $closureDate?',
                  style: TextStyle(fontSize: 13, color: tokens.textSecondary)),
              const SizedBox(height: 12),
              TextField(
                controller: notesController,
                decoration: const InputDecoration(
                  labelText: 'Supervisory Notes (Optional)',
                  hintText: 'e.g. Vault cash reconciled with zero variance.',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
                maxLines: 2,
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            ElevatedButton(
              onPressed: () => Navigator.pop(ctx, true),
              style: ElevatedButton.styleFrom(backgroundColor: tokens.brandPrimaryDark, foregroundColor: Colors.white),
              child: const Text('Confirm EOD', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
            ),
          ],
        );
      },
    );

    if (confirm != true) return;

    setState(() => _isProcessing = true);
    try {
      final api = ref.read(amApiServiceProvider);
      final res = await api.confirmBranchEod(
        branchId: branchId,
        closureDate: closureDate,
        notes: notesController.text.trim().isNotEmpty ? notesController.text.trim() : null,
      );
      _showFlash(res['message'] ?? 'Branch EOD confirmed successfully.');
      ref.invalidate(amDashboardDataProvider);
    } catch (e) {
      _showFlash('Failed to confirm branch EOD: ${AppErrorDetails.from(e).message}');
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  Future<void> _handleRejectBranchEod(String branchId, String branchName, String closureDate) async {
    final reasonController = TextEditingController();
    String? validationError;

    final confirm = await showIcareDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          final tokens = IcareSurfaceTokens.of(ctx);
          return AlertDialog(
            backgroundColor: tokens.surfaceElevated,
            title: Text('Return EOD — $branchName', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16, color: tokens.textPrimary)),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Return the EOD submission for $branchName on $closureDate back to the Branch Manager for correction?',
                  style: TextStyle(fontSize: 13, color: tokens.textSecondary),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: reasonController,
                  decoration: InputDecoration(
                    labelText: 'Reason for Returning (Required)',
                    hintText: 'e.g. Please clarify cash variance or update bank deposit slips.',
                    border: const OutlineInputBorder(),
                    isDense: true,
                    errorText: validationError,
                  ),
                  maxLines: 2,
                ),
              ],
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
              ElevatedButton(
                onPressed: () {
                  if (reasonController.text.trim().isEmpty) {
                    setDialogState(() {
                      validationError = 'Please state a reason for returning this EOD.';
                    });
                    return;
                  }
                  Navigator.pop(ctx, true);
                },
                style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFFDC2626), foregroundColor: Colors.white),
                child: const Text('Return to BM', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
              ),
            ],
          );
        },
      ),
    );

    if (confirm != true) return;

    setState(() => _isProcessing = true);
    try {
      final api = ref.read(amApiServiceProvider);
      final res = await api.rejectBranchEod(
        branchId: branchId,
        closureDate: closureDate,
        reason: reasonController.text.trim(),
      );
      _showFlash(res['message'] ?? 'Branch EOD returned to Branch Manager.');
      ref.invalidate(amDashboardDataProvider);
    } catch (e) {
      _showFlash('Failed to return branch EOD: ${AppErrorDetails.from(e).message}');
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  Future<void> _handleAmEndorseSubmission(MonthlyWorkflowPendingBranchModel b) async {
    final notesController = TextEditingController();
    final confirm = await showIcareDialog<bool>(
      context: context,
      builder: (ctx) {
        final tokens = IcareSurfaceTokens.of(ctx);
        return AlertDialog(
          backgroundColor: tokens.surfaceElevated,
          title: Text('Endorse Monthly Report — ${b.branchName}', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16, color: tokens.textPrimary)),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Confirm and sign off on monthly books for ${b.branchName} (${b.year}-${b.month.toString().padLeft(2, '0')})?',
                  style: TextStyle(fontSize: 13, color: tokens.textSecondary)),
              const SizedBox(height: 12),
              TextField(
                controller: notesController,
                decoration: const InputDecoration(
                  labelText: 'Supervisory Remarks (Optional)',
                  hintText: 'e.g. Month-end figures inspected and reconciled.',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
                maxLines: 2,
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            ElevatedButton(
              onPressed: () => Navigator.pop(ctx, true),
              style: ElevatedButton.styleFrom(backgroundColor: tokens.brandPrimaryDark, foregroundColor: Colors.white),
              child: const Text('Endorse Report', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
            ),
          ],
        );
      },
    );

    if (confirm != true) return;

    setState(() => _isProcessing = true);
    try {
      final reportsApi = ref.read(reportsApiServiceProvider);
      final res = await reportsApi.endorseMonthlyWorkflow(
        branchName: b.branchName,
        year: b.year,
        month: b.month,
        notes: notesController.text.trim().isNotEmpty ? notesController.text.trim() : null,
      );
      _showFlash(res['message'] ?? 'Branch monthly report successfully endorsed.');
      ref.invalidate(amMonthlyWorkflowSubmissionsProvider);
    } catch (e) {
      _showFlash('Failed to endorse report: ${AppErrorDetails.from(e).message}');
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  Future<void> _handleAmReturnSubmission(MonthlyWorkflowPendingBranchModel b) async {
    final queryController = TextEditingController();
    final confirm = await showIcareDialog<bool>(
      context: context,
      builder: (ctx) {
        final tokens = IcareSurfaceTokens.of(ctx);
        return AlertDialog(
          backgroundColor: tokens.surfaceElevated,
          title: Text('Return Report for Correction — ${b.branchName}', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16, color: tokens.textPrimary)),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Specify required adjustments or query for ${b.bmName ?? "Branch Manager"}:',
                  style: TextStyle(fontSize: 13, color: tokens.textSecondary)),
              const SizedBox(height: 12),
              TextField(
                controller: queryController,
                decoration: const InputDecoration(
                  labelText: 'Supervisory Query Notes (Required)',
                  hintText: 'e.g. Reconcile vault cash variance before final sign-off.',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
                maxLines: 3,
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            ElevatedButton(
              onPressed: () {
                if (queryController.text.trim().isEmpty) return;
                Navigator.pop(ctx, true);
              },
              style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFFDC2626), foregroundColor: Colors.white),
              child: const Text('Return Report', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
            ),
          ],
        );
      },
    );

    if (confirm != true || queryController.text.trim().isEmpty) return;

    setState(() => _isProcessing = true);
    try {
      final reportsApi = ref.read(reportsApiServiceProvider);
      final res = await reportsApi.returnMonthlyWorkflow(
        branchName: b.branchName,
        year: b.year,
        month: b.month,
        queryNotes: queryController.text.trim(),
      );
      _showFlash(res['message'] ?? 'Report returned to Branch Manager with queries.');
      ref.invalidate(amMonthlyWorkflowSubmissionsProvider);
    } catch (e) {
      _showFlash('Failed to return report: ${AppErrorDetails.from(e).message}');
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  Future<void> _handleSealAreaMonthlyPackage(String areaName) async {
    final selectedDate = ref.read(amSelectedDateProvider);
    final notesController = TextEditingController();
    final confirm = await showIcareDialog<bool>(
      context: context,
      builder: (ctx) {
        final tokens = IcareSurfaceTokens.of(ctx);
        return AlertDialog(
          backgroundColor: tokens.surfaceElevated,
          title: Text('Seal $areaName Month-End Regional Package', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16, color: tokens.textPrimary)),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Seal and lock the consolidated monthly package for $areaName (${selectedDate.year}-${selectedDate.month.toString().padLeft(2, '0')})?\n\nAll supervised branches are certified and endorsed. Once sealed, the package will be transmitted to Executive Admin for final institutional lock.',
                  style: TextStyle(fontSize: 13, color: tokens.textSecondary)),
              const SizedBox(height: 12),
              TextField(
                controller: notesController,
                decoration: const InputDecoration(
                  labelText: 'Regional Package Notes (Optional)',
                  hintText: 'e.g. All branch accounts verified with zero unresolved queries.',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
                maxLines: 2,
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            ElevatedButton(
              onPressed: () => Navigator.pop(ctx, true),
              style: ElevatedButton.styleFrom(backgroundColor: tokens.brandPrimaryDark, foregroundColor: Colors.white),
              child: const Text('Seal Area Package', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
            ),
          ],
        );
      },
    );

    if (confirm != true) return;

    setState(() => _isProcessing = true);
    try {
      final reportsApi = ref.read(reportsApiServiceProvider);
      final res = await reportsApi.sealAreaMonthlyWorkflow(
        areaName: areaName,
        year: selectedDate.year,
        month: selectedDate.month,
        notes: notesController.text.trim().isNotEmpty ? notesController.text.trim() : null,
      );
      _showFlash(res['message'] ?? '$areaName monthly package successfully sealed.');
      ref.invalidate(amMonthlyWorkflowSubmissionsProvider);
    } catch (e) {
      _showFlash('Failed to seal regional package: ${AppErrorDetails.from(e).message}');
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  Future<void> _handleConfirmAreaClosure(String areaName, String closureDate) async {
    final confirm = await showIcareDialog<bool>(
      context: context,
      builder: (ctx) {
        final tokens = IcareSurfaceTokens.of(ctx);
        return AlertDialog(
          backgroundColor: tokens.surfaceElevated,
          title: Text('Lock & Seal Daily Closure — $areaName', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16, color: tokens.textPrimary)),
          content: Text(
            'All operational branches in $areaName have been confirmed with zero variance.\n\nDo you want to finalize and lock the daily regional operations for $closureDate?',
            style: TextStyle(fontSize: 13, color: tokens.textSecondary),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            ElevatedButton(
              onPressed: () => Navigator.pop(ctx, true),
              style: ElevatedButton.styleFrom(backgroundColor: tokens.brandPrimaryDark, foregroundColor: Colors.white),
              child: Text('Lock & Seal $areaName', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
            ),
          ],
        );
      },
    );

    if (confirm != true) return;

    setState(() => _isProcessing = true);
    try {
      final api = ref.read(amApiServiceProvider);
      final res = await api.confirmAreaClosure(areaName: areaName, closureDate: closureDate);
      _showFlash(res['message'] ?? '$areaName closure locked successfully.');
      ref.invalidate(amDashboardDataProvider);
    } catch (e) {
      _showFlash('Failed to lock Area closure: ${AppErrorDetails.from(e).message}');
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  Future<void> _handleApproveHighValueLoan(String loanId, String clientName, double amount) async {
    DateTime disbursementDate = DateTime.now();
    final confirm = await showIcareDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlgState) {
          final tokens = IcareSurfaceTokens.of(ctx);
          return AlertDialog(
            backgroundColor: tokens.surfaceElevated,
            title: Text('Confirm High-Value Loan', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16, color: tokens.textPrimary)),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Client: $clientName', style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold, color: tokens.textPrimary)),
                const SizedBox(height: 4),
                Text('Amount: ${CurrencyFormatter.format(amount)}', style: TextStyle(fontSize: 14, color: tokens.infoText, fontWeight: FontWeight.bold)),
                const SizedBox(height: 12),
                Text('Disbursement Operational Date:', style: TextStyle(fontSize: 12, color: tokens.textMuted)),
                const SizedBox(height: 6),
                OutlinedButton.icon(
                  onPressed: () async {
                    final picked = await showDatePicker(
                      context: context,
                      initialDate: disbursementDate,
                      firstDate: DateTime(2025),
                      lastDate: DateTime(2027),
                    );
                    if (picked != null) {
                      setDlgState(() => disbursementDate = picked);
                    }
                  },
                  icon: const Icon(Icons.calendar_today, size: 16),
                  label: Text(DateFormat('yyyy-MM-dd').format(disbursementDate)),
                ),
              ],
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
              ElevatedButton(
                onPressed: () => Navigator.pop(ctx, true),
                style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFF1D4ED8), foregroundColor: Colors.white),
                child: const Text('Approve & Disburse', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
              ),
            ],
          );
        },
      ),
    );

    if (confirm != true) return;

    setState(() => _isProcessing = true);
    try {
      final api = ref.read(amApiServiceProvider);
      final res = await api.approveHighValueLoan(
        loanId: loanId,
        disbursementDate: DateFormat('yyyy-MM-dd').format(disbursementDate),
      );
      _showFlash(res['message'] ?? 'Loan approved successfully.');
      ref.invalidate(amDashboardDataProvider);
    } catch (e) {
      _showFlash('Failed to approve loan: ${AppErrorDetails.from(e).message}');
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  Future<void> _handleRejectHighValueLoan(String loanId, String clientName) async {
    final reasonController = TextEditingController();
    final confirm = await showIcareDialog<bool>(
      context: context,
      builder: (ctx) {
        final tokens = IcareSurfaceTokens.of(ctx);
        return AlertDialog(
          backgroundColor: tokens.surfaceElevated,
          title: Text('Reject Loan — $clientName', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16, color: tokens.textPrimary)),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('Please provide the justification reason for rejection:', style: TextStyle(fontSize: 13, color: tokens.textMuted)),
              const SizedBox(height: 10),
              TextField(
                controller: reasonController,
                decoration: const InputDecoration(
                  labelText: 'Rejection Reason',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
                maxLines: 2,
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            ElevatedButton(
              onPressed: () => Navigator.pop(ctx, true),
              style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFFDC2626), foregroundColor: Colors.white),
              child: const Text('Confirm Rejection', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
            ),
          ],
        );
      },
    );

    if (confirm != true) return;

    setState(() => _isProcessing = true);
    try {
      final api = ref.read(amApiServiceProvider);
      final res = await api.rejectHighValueLoan(
        loanId: loanId,
        reason: reasonController.text.trim().isNotEmpty ? reasonController.text.trim() : 'Rejected by Area Manager',
      );
      _showFlash(res['message'] ?? 'Loan rejected.');
      ref.invalidate(amDashboardDataProvider);
    } catch (e) {
      _showFlash('Failed to reject loan: ${AppErrorDetails.from(e).message}');
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  Future<void> _handleSignOffTransfer(String transferId, String clientName) async {
    final confirm = await showIcareDialog<bool>(
      context: context,
      builder: (ctx) {
        final tokens = IcareSurfaceTokens.of(ctx);
        return AlertDialog(
          backgroundColor: tokens.surfaceElevated,
          title: Text('Sign Off Client Transfer', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16, color: tokens.textPrimary)),
          content: Text('Confirm and approve inter-branch client transfer for $clientName?\n\nClient loan balance and savings ledger will be transferred to the destination branch.',
              style: TextStyle(fontSize: 13, color: tokens.textSecondary)),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            ElevatedButton(
              onPressed: () => Navigator.pop(ctx, true),
              style: ElevatedButton.styleFrom(backgroundColor: tokens.brandPrimaryDark, foregroundColor: Colors.white),
              child: const Text('Sign Off Transfer', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
            ),
          ],
        );
      },
    );

    if (confirm != true) return;

    setState(() => _isProcessing = true);
    try {
      final api = ref.read(amApiServiceProvider);
      final res = await api.signOffTransfer(transferId: transferId);
      _showFlash(res['message'] ?? 'Transfer approved.');
      ref.invalidate(amDashboardDataProvider);
    } catch (e) {
      _showFlash('Failed to sign off transfer: ${AppErrorDetails.from(e).message}');
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  Future<void> _handleRejectTransfer(String transferId, String clientName) async {
    final reasonCtrl = TextEditingController();
    final confirm = await showIcareDialog<bool>(
      context: context,
      builder: (ctx) {
        final tokens = IcareSurfaceTokens.of(ctx);
        return AlertDialog(
          backgroundColor: tokens.surfaceElevated,
          title: Text('Reject Client Transfer', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16, color: tokens.dangerText)),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Provide a clear reason for rejecting the transfer request for $clientName.', style: TextStyle(fontSize: 13, color: tokens.textSecondary)),
              const SizedBox(height: 12),
              TextField(
                controller: reasonCtrl,
                maxLines: 3,
                decoration: InputDecoration(
                  labelText: 'Rejection Reason',
                  hintText: 'State why this transfer cannot proceed...',
                  filled: true,
                  fillColor: tokens.surfaceSubtle,
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                ),
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            ElevatedButton(
              onPressed: () {
                if (reasonCtrl.text.trim().length < 3) return;
                Navigator.pop(ctx, true);
              },
              style: ElevatedButton.styleFrom(backgroundColor: tokens.dangerDot, foregroundColor: Colors.white),
              child: const Text('Confirm Reject', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
            ),
          ],
        );
      },
    );
    final reason = reasonCtrl.text.trim();
    reasonCtrl.dispose();
    if (confirm != true || reason.isEmpty) return;

    setState(() => _isProcessing = true);
    try {
      final api = ref.read(amApiServiceProvider);
      final res = await api.rejectTransfer(transferId: transferId, reason: reason);
      _showFlash(res['message'] ?? 'Transfer request rejected.');
      ref.invalidate(amDashboardDataProvider);
    } catch (e) {
      _showFlash('Failed to reject transfer: ${AppErrorDetails.from(e).message}');
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  Future<void> _handleApproveBranchWithdrawal(PendingBranchWithdrawalItemModel item) async {
    final notesCtrl = TextEditingController();
    final confirm = await showIcareDialog<bool>(
      context: context,
      builder: (ctx) {
        final tokens = IcareSurfaceTokens.of(ctx);
        return AlertDialog(
          backgroundColor: tokens.surfaceElevated,
          title: Text('Approve Branch Bank Withdrawal', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16, color: tokens.textPrimary)),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Approve ${item.categoryLabel.isNotEmpty ? item.categoryLabel : item.category} of ${CurrencyFormatter.format(item.amount)} for ${item.branchName} (${item.postingDate})?',
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: tokens.textPrimary),
              ),
              const SizedBox(height: 6),
              Text('Reason: ${item.reason}', style: TextStyle(fontSize: 12.5, color: tokens.textSecondary)),
              if (item.beneficiary != null && item.beneficiary!.isNotEmpty)
                Text('Beneficiary: ${item.beneficiary}', style: TextStyle(fontSize: 12, color: tokens.textMuted)),
              const SizedBox(height: 8),
              Text('Approving posts this outflow strictly against the Branch Bank ledger (zero Vault cash change).',
                  style: TextStyle(fontSize: 11.5, color: tokens.textMuted)),
              const SizedBox(height: 12),
              TextField(
                controller: notesCtrl,
                maxLines: 2,
                decoration: InputDecoration(
                  labelText: 'Approval Note (Optional)',
                  filled: true,
                  fillColor: tokens.surfaceSubtle,
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                ),
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            ElevatedButton(
              onPressed: () => Navigator.pop(ctx, true),
              style: ElevatedButton.styleFrom(backgroundColor: tokens.brandPrimaryDark, foregroundColor: Colors.white),
              child: const Text('Approve & Post', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
            ),
          ],
        );
      },
    );
    final notes = notesCtrl.text.trim();
    notesCtrl.dispose();
    if (confirm != true) return;

    setState(() => _isProcessing = true);
    try {
      final api = ref.read(amApiServiceProvider);
      final res = await api.approveBranchWithdrawal(requestId: item.id, notes: notes.isEmpty ? null : notes);
      _showFlash(res['message'] ?? 'Branch bank withdrawal approved and posted.');
      ref.invalidate(amDashboardDataProvider);
    } catch (e) {
      _showFlash('Withdrawal approval failed: ${AppErrorDetails.from(e).message}');
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  Future<void> _handleRejectBranchWithdrawal(PendingBranchWithdrawalItemModel item) async {
    final notesCtrl = TextEditingController();
    final confirm = await showIcareDialog<bool>(
      context: context,
      builder: (ctx) {
        final tokens = IcareSurfaceTokens.of(ctx);
        return AlertDialog(
          backgroundColor: tokens.surfaceElevated,
          title: Text('Reject Branch Bank Withdrawal', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16, color: tokens.dangerText)),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Reject ${CurrencyFormatter.format(item.amount)} bank withdrawal request from ${item.branchName}?',
                style: TextStyle(fontSize: 13, color: tokens.textSecondary),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: notesCtrl,
                maxLines: 3,
                decoration: InputDecoration(
                  labelText: 'Rejection Reason',
                  hintText: 'State why this bank withdrawal was declined...',
                  filled: true,
                  fillColor: tokens.surfaceSubtle,
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                ),
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            ElevatedButton(
              onPressed: () {
                if (notesCtrl.text.trim().length < 3) return;
                Navigator.pop(ctx, true);
              },
              style: ElevatedButton.styleFrom(backgroundColor: tokens.dangerDot, foregroundColor: Colors.white),
              child: const Text('Confirm Reject', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
            ),
          ],
        );
      },
    );
    final notes = notesCtrl.text.trim();
    notesCtrl.dispose();
    if (confirm != true || notes.isEmpty) return;

    setState(() => _isProcessing = true);
    try {
      final api = ref.read(amApiServiceProvider);
      final res = await api.rejectBranchWithdrawal(requestId: item.id, notes: notes);
      _showFlash(res['message'] ?? 'Branch bank withdrawal rejected.');
      ref.invalidate(amDashboardDataProvider);
    } catch (e) {
      _showFlash('Failed to reject withdrawal: ${AppErrorDetails.from(e).message}');
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  Future<void> _handleApproveBranchReversal(PendingBranchReversalItemModel item) async {
    final confirm = await showIcareDialog<bool>(
      context: context,
      builder: (ctx) {
        final tokens = IcareSurfaceTokens.of(ctx);
        return AlertDialog(
          backgroundColor: tokens.surfaceElevated,
          title: Text('Approve Branch Reversal', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16, color: tokens.textPrimary)),
          content: Text(
            'Approve compensating reversal of ${CurrencyFormatter.format(item.amount)} for ${item.branchName}?\n\nDetails: ${item.description}\nReason: ${item.reason}',
            style: TextStyle(fontSize: 13, color: tokens.textSecondary),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            ElevatedButton(
              onPressed: () => Navigator.pop(ctx, true),
              style: ElevatedButton.styleFrom(backgroundColor: tokens.brandPrimaryDark, foregroundColor: Colors.white),
              child: const Text('Approve Reversal', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
            ),
          ],
        );
      },
    );
    if (confirm != true) return;

    setState(() => _isProcessing = true);
    try {
      final api = ref.read(amApiServiceProvider);
      final res = await api.approveBranchReversal(item.requestId);
      _showFlash(res['message'] ?? 'Branch reversal approved.');
      ref.invalidate(amDashboardDataProvider);
    } catch (e) {
      _showFlash('Failed to approve branch reversal: ${AppErrorDetails.from(e).message}');
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  Future<void> _handleRejectBranchReversal(PendingBranchReversalItemModel item) async {
    final reasonCtrl = TextEditingController();
    final confirm = await showIcareDialog<bool>(
      context: context,
      builder: (ctx) {
        final tokens = IcareSurfaceTokens.of(ctx);
        return AlertDialog(
          backgroundColor: tokens.surfaceElevated,
          title: Text('Reject Branch Reversal', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16, color: tokens.dangerText)),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Provide a reason for rejecting this ${CurrencyFormatter.format(item.amount)} reversal request from ${item.branchName}.',
                  style: TextStyle(fontSize: 13, color: tokens.textSecondary)),
              const SizedBox(height: 12),
              TextField(
                controller: reasonCtrl,
                maxLines: 3,
                decoration: InputDecoration(
                  labelText: 'Rejection Reason',
                  filled: true,
                  fillColor: tokens.surfaceSubtle,
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                ),
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            ElevatedButton(
              onPressed: () {
                if (reasonCtrl.text.trim().length < 3) return;
                Navigator.pop(ctx, true);
              },
              style: ElevatedButton.styleFrom(backgroundColor: tokens.dangerDot, foregroundColor: Colors.white),
              child: const Text('Confirm Reject', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
            ),
          ],
        );
      },
    );
    final reason = reasonCtrl.text.trim();
    reasonCtrl.dispose();
    if (confirm != true || reason.isEmpty) return;

    setState(() => _isProcessing = true);
    try {
      final api = ref.read(amApiServiceProvider);
      final res = await api.rejectBranchReversal(item.requestId, reason);
      _showFlash(res['message'] ?? 'Branch reversal rejected.');
      ref.invalidate(amDashboardDataProvider);
    } catch (e) {
      _showFlash('Failed to reject branch reversal: ${AppErrorDetails.from(e).message}');
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  Future<void> _handleDownloadAreaExcel() async {
    setState(() => _isProcessing = true);
    try {
      final api = ref.read(amApiServiceProvider);
      final dateStr = DateFormat('yyyy-MM-dd').format(ref.read(amSelectedDateProvider));
      final bytes = await api.downloadAreaExcel(businessDate: dateStr);
      final areaData = ref.read(amDashboardDataProvider).value;
      final areaName = areaData?.regionalSummary.areaName ?? 'Regional';
      final cleanArea = areaName.replaceAll(' ', '_');
      final fileName = '${cleanArea}_Report_$dateStr.xlsx';
      downloadBlobFile(bytes, fileName, 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet');
      _showFlash('$areaName report downloaded successfully.');
    } catch (e) {
      _showFlash('Failed to download Area Excel: ${AppErrorDetails.from(e).message}');
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  void _navigateToBranchReport(String reportType, String branchName) {
    if (reportType == 'master_cashbook_ledger') {
      ref.read(masterCashbookTargetBranchProvider.notifier).state = branchName;
      ref.read(activeCoPageProvider.notifier).state = 'Master Cashbook';
      return;
    }

    ref.read(reportsTargetBranchProvider.notifier).state = branchName;

    if (reportType == 'officer_portfolio') {
      showOfficerProductivitySheet(
        context: context,
        branchId: branchName,
        branchName: branchName,
        period: 'This Month',
      );
      return;
    }

    if (reportType == 'executive_parity') {
      ref.read(reportsTargetTabProvider.notifier).state = 0; // Monthly Executive Statements
      ref.read(reportsTargetSubTabProvider.notifier).state = 4; // Official Trial Balance
    } else {
      ref.read(reportsTargetTabProvider.notifier).state = 0;
    }

    ref.read(activeCoPageProvider.notifier).state = 'Reports & Export';
  }

  Future<void> _handleDownloadHandoverReport(String reportType, String branchName) async {
    setState(() => _isProcessing = true);
    try {
      final reportsApi = ref.read(reportsApiServiceProvider);
      final selectedDate = ref.read(amSelectedDateProvider);
      final dateStr = DateFormat('yyyy-MM-dd').format(selectedDate);
      final cleanBranch = branchName.replaceAll(' ', '_');

      if (reportType == 'master_cashbook_ledger') {
        final mcApi = ref.read(masterCashbookApiServiceProvider);
        final bytes = await mcApi.downloadMonthlyLedgerExcel(
          selectedDate.month,
          selectedDate.year,
          branchName,
        );
        downloadBlobFile(
          bytes,
          'ICARE_Master_Cashbook_${cleanBranch}_${selectedDate.year}_${selectedDate.month.toString().padLeft(2, '0')}.xlsx',
          'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
        );
      } else if (reportType == 'executive_parity') {
        final bytes = await reportsApi.downloadMonthlyParityExcel(
          branchName: branchName,
          year: selectedDate.year,
          month: selectedDate.month,
        );
        downloadBlobFile(
          bytes,
          'Executive_Monthly_Report_${cleanBranch}_${selectedDate.year}_${selectedDate.month.toString().padLeft(2, '0')}.xlsx',
          'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
        );
      } else if (reportType == 'officer_portfolio') {
        final bytes = await reportsApi.downloadMonthlyParityCsv(
          branchName: branchName,
          year: selectedDate.year,
          month: selectedDate.month,
        );
        downloadBlobFile(
          bytes,
          'CO_Monthly_Summary_${cleanBranch}_${selectedDate.year}_${selectedDate.month.toString().padLeft(2, '0')}.csv',
          'text/csv',
        );
      } else {
        // collections_workbook
        final bytes = await reportsApi.downloadExcel(
          branchName: branchName,
          asOfDate: dateStr,
        );
        downloadBlobFile(
          bytes,
          'Daily_Collections_Workbook_${cleanBranch}_$dateStr.xlsx',
          'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
        );
      }
      _showFlash('$branchName report downloaded successfully.');
    } catch (e) {
      _showFlash('Failed to download report: ${AppErrorDetails.from(e).message}');
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  void _showBranchHandoverModal(String branchId, String branchName) {
    final dateStr = DateFormat('yyyy-MM-dd').format(ref.read(amSelectedDateProvider));
    showIcareAdaptiveSheet<void>(
      context: context,
      fitContent: true,
      desktopConstraints: const BoxConstraints(maxWidth: 680, maxHeight: 740),
      desktopInsetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
      builder: (ctx, isDialog) => _BranchHandoverSheet(
        branchId: branchId,
        branchName: branchName,
        businessDate: dateStr,
        isDialog: isDialog,
        onNavigate: (repType, bName) {
          if (repType == 'officer_portfolio') {
            Navigator.pop(ctx);
            Future.microtask(() {
              if (mounted) {
                showOfficerProductivitySheet(
                  context: context,
                  branchId: branchId,
                  branchName: bName,
                  period: 'This Month',
                );
              }
            });
            return;
          }
          Navigator.pop(ctx);
          _navigateToBranchReport(repType, bName);
        },
        onDownload: (repType, bName) {
          Navigator.pop(ctx);
          _handleDownloadHandoverReport(repType, bName);
        },
        isProcessing: _isProcessing,
      ),
    );
  }

  void _navigateToBranchInspection(String branchId, String branchName) {
    final dateStr = DateFormat('yyyy-MM-dd').format(ref.read(amSelectedDateProvider));
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => BranchInspectionScreen(
          branchId: branchId,
          branchName: branchName,
          businessDate: dateStr,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final dashboardAsync = ref.watch(amDashboardDataProvider);
    final selectedDate = ref.watch(amSelectedDateProvider);
    final tokens = IcareSurfaceTokens.of(context);

    return dashboardAsync.when(
      loading: () => const IcareDashboardSkeleton(),
      error: (err, stack) {
        final errDetails = AppErrorDetails.from(err);
        return Center(
          child: Container(
            constraints: const BoxConstraints(maxWidth: 500),
            margin: const EdgeInsets.all(24),
            child: IcareCard(
              topAccentColor: tokens.dangerDot,
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: tokens.dangerBg,
                      shape: BoxShape.circle,
                    ),
                    child: Icon(Icons.error_outline_rounded, color: tokens.dangerDot, size: 32),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    errDetails.title,
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800, color: tokens.dangerText),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    errDetails.message,
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 13, color: tokens.textMuted, height: 1.4),
                  ),
                  const SizedBox(height: 12),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                    decoration: BoxDecoration(
                      color: tokens.infoBg,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: tokens.infoBorder),
                    ),
                    child: Text(
                      errDetails.action,
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: tokens.infoText),
                    ),
                  ),
                  const SizedBox(height: 20),
                  ElevatedButton.icon(
                    onPressed: () => ref.invalidate(amDashboardDataProvider),
                    icon: const Icon(Icons.refresh_rounded, size: 16),
                    label: const Text('Retry'),
                  ),
                ],
              ),
            ),
          ),
        );
      },
      data: (data) {
        return LayoutBuilder(
          builder: (context, constraints) {
            final isMobile = constraints.maxWidth < 600;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (_flashMessage != null) ...[
                  () {
                    final lowerFlash = _flashMessage!.toLowerCase();
                    final isErrorFlash = lowerFlash.contains('failed') ||
                        lowerFlash.contains('error') ||
                        lowerFlash.contains('cannot') ||
                        lowerFlash.contains('unable');
                    final fBg = isErrorFlash ? tokens.dangerBg : tokens.infoBg;
                    final fBorder = isErrorFlash ? tokens.dangerBorder : tokens.infoBorder;
                    final fDot = isErrorFlash ? tokens.dangerDot : tokens.infoDot;
                    final fText = isErrorFlash ? tokens.dangerText : tokens.infoText;
                    return Container(
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                      decoration: BoxDecoration(
                        color: fBg,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: fBorder),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            isErrorFlash ? Icons.error_outline : Icons.info_outline,
                            size: 18,
                            color: fDot,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(_flashMessage!, style: TextStyle(fontSize: 12.5, color: fText, fontWeight: FontWeight.w600)),
                          ),
                          IconButton(
                            icon: Icon(Icons.close, size: 16, color: fText),
                            onPressed: _clearFlash,
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints(),
                          ),
                        ],
                      ),
                    );
                  }(),
                  const SizedBox(height: 16),
                ],

                // Header Row
                _buildHeaderRow(data.regionalSummary, selectedDate, isMobile),
                const SizedBox(height: 16),

                // Mobile Segmented Switcher
                if (isMobile) ...[
                  _buildMobileSectionSwitcher(data.approvalsHub, data.branchPerformance.length),
                  const SizedBox(height: 16),
                ],

                // Content based on platform and mobile tab
                if (!isMobile || _mobileSectionTab == 'Overview') ...[
                  _buildRegionalExecutiveKpiRow(data.regionalSummary),
                  const SizedBox(height: 20),
                  AmBranchPerformanceCharts(
                    regionalSummary: data.regionalSummary,
                    branches: data.branchPerformance,
                    onInspectBranch: (b) => _navigateToBranchInspection(b.branchId, b.branchName),
                  ),
                  const SizedBox(height: 20),
                  _buildOnboardingQuickActionCard(context, ref, isMobile),
                  const SizedBox(height: 24),
                ],

                if (!isMobile || _mobileSectionTab == 'Approvals') ...[
                  _buildAreaApprovalsHub(data.approvalsHub, isMobile, areaName: data.regionalSummary.areaName),
                  const SizedBox(height: 24),
                ],

                if (!isMobile || _mobileSectionTab == 'Branches') ...[
                  _buildBranchPerformanceMatrix(data.branchPerformance, isMobile),
                  const SizedBox(height: 24),
                ],
              ],
            );
          },
        );
      },
    );
  }

  // =========================================================================
  // HEADER ROW
  // =========================================================================
  Widget _buildHeaderRow(RegionalSummaryModel reg, DateTime selectedDate, bool isMobile) {
    final tokens = IcareSurfaceTokens.of(context);
    if (isMobile) {
      return Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: tokens.surface,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: tokens.borderSubtle),
          boxShadow: tokens.isDark ? null : const [BoxShadow(color: Color(0x040F172A), blurRadius: 4, offset: Offset(0, 1))],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                  child: Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
                        decoration: BoxDecoration(
                          color: tokens.brandPrimaryDark,
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(reg.areaName.toUpperCase(), style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 10, letterSpacing: 0.5)),
                      ),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          'Regional Console',
                          style: TextStyle(fontSize: 14, fontWeight: FontWeight.w800, color: tokens.textPrimary),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 6),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    InkWell(
                      onTap: () async {
                        final picked = await showDatePicker(
                          context: context,
                          initialDate: selectedDate,
                          firstDate: DateTime(2025),
                          lastDate: DateTime(2027),
                        );
                        if (picked != null) {
                          ref.read(amSelectedDateProvider.notifier).state = picked;
                        }
                      },
                      borderRadius: BorderRadius.circular(6),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                        decoration: BoxDecoration(
                          color: tokens.surfaceHover,
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(color: tokens.borderStrong),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.calendar_today, size: 12, color: tokens.textSecondary),
                            const SizedBox(width: 4),
                            Text(
                              DateFormat('MMM dd').format(selectedDate),
                              style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: tokens.textPrimary),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(width: 4),
                    IconButton(
                      icon: Icon(Icons.domain_add, size: 18, color: tokens.brandPrimary),
                      tooltip: 'Branch Onboarding',
                      padding: const EdgeInsets.all(6),
                      constraints: const BoxConstraints(),
                      onPressed: () {
                        ref.read(activeCoPageProvider.notifier).state = 'Branch Onboarding';
                      },
                    ),
                    const SizedBox(width: 4),
                    IconButton(
                      icon: Icon(Icons.download, size: 18, color: tokens.brandPrimary),
                      tooltip: 'Download Regional Report',
                      padding: const EdgeInsets.all(6),
                      constraints: const BoxConstraints(),
                      onPressed: _isProcessing ? null : _handleDownloadAreaExcel,
                    ),
                  ],
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              'Supervising: ${reg.assignedBranches.join(' • ')}',
              style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w500, color: tokens.textMuted),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ],
        ),
      );
    }

    return IcareCard(
      padding: const EdgeInsets.all(16),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final isNarrowHeader = constraints.maxWidth < 920;
          final titleColumn = Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(color: tokens.brandPrimaryDark, borderRadius: BorderRadius.circular(6)),
                    child: Text('${reg.areaName} Supervision', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 11)),
                  ),
                  Text(
                    'Regional Operations Console',
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800, color: tokens.textPrimary),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                'Supervised Branches: ${reg.assignedBranches.join(', ')}',
                style: TextStyle(fontSize: 12, color: tokens.textMuted),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ],
          );

          final actionWrap = Wrap(
            spacing: 8,
            runSpacing: 8,
            alignment: isNarrowHeader ? WrapAlignment.start : WrapAlignment.end,
            children: [
              OutlinedButton.icon(
                onPressed: () async {
                  final picked = await showDatePicker(
                    context: context,
                    initialDate: selectedDate,
                    firstDate: DateTime(2025),
                    lastDate: DateTime(2027),
                  );
                  if (picked != null) {
                    ref.read(amSelectedDateProvider.notifier).state = picked;
                  }
                },
                icon: const Icon(Icons.calendar_today, size: 14),
                label: Text(DateFormat('yyyy-MM-dd').format(selectedDate), style: const TextStyle(fontSize: 12)),
                style: OutlinedButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8)),
              ),
              OutlinedButton.icon(
                onPressed: () {
                  ref.read(activeCoPageProvider.notifier).state = 'Branch Onboarding';
                },
                icon: Icon(Icons.domain_add, size: 14, color: tokens.brandPrimary),
                label: Text('Branch Onboarding', style: TextStyle(color: tokens.brandPrimary, fontSize: 12, fontWeight: FontWeight.bold)),
                style: OutlinedButton.styleFrom(
                  side: BorderSide(color: tokens.brandPrimary),
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                ),
              ),
              ElevatedButton.icon(
                onPressed: _isProcessing ? null : _handleDownloadAreaExcel,
                icon: const Icon(Icons.download, size: 15, color: Colors.white),
                label: const Text('Regional Report (.xlsx)', style: TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.bold)),
                style: ElevatedButton.styleFrom(backgroundColor: tokens.brandPrimaryDark, foregroundColor: Colors.white, padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10)),
              ),
            ],
          );

          if (isNarrowHeader) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                titleColumn,
                const SizedBox(height: 12),
                actionWrap,
              ],
            );
          }

          return Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(child: titleColumn),
              const SizedBox(width: 12),
              Flexible(child: actionWrap),
            ],
          );
        },
      ),
    );
  }

  // =========================================================================
  // MOBILE SECTION SWITCHER
  // =========================================================================
  Widget _buildMobileSectionSwitcher(AreaApprovalsHubModel approvals, int branchCount) {
    final tokens = IcareSurfaceTokens.of(context);
    final pendingCount = approvals.pendingBranchEods.length +
        approvals.pendingBranchWithdrawals.length +
        approvals.pendingBranchReversals.length +
        approvals.pendingHighValueLoans.length +
        approvals.pendingBranchTransfers.length;
    final sections = [
      (label: 'Overview', badge: null),
      (label: 'Branches', badge: '$branchCount'),
      (label: 'Approvals', badge: pendingCount > 0 ? '$pendingCount' : null),
    ];
    return Container(
      decoration: BoxDecoration(
        color: tokens.surfaceHover,
        borderRadius: BorderRadius.circular(10),
      ),
      padding: const EdgeInsets.all(3),
      child: Row(
        children: sections.map((s) {
          final isSel = _mobileSectionTab == s.label;
          return Expanded(
            child: InkWell(
              onTap: () => setState(() => _mobileSectionTab = s.label),
              borderRadius: BorderRadius.circular(8),
              child: Container(
                padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
                decoration: BoxDecoration(
                  color: isSel ? tokens.surface : Colors.transparent,
                  borderRadius: BorderRadius.circular(8),
                  boxShadow: (isSel && !tokens.isDark) ? const [BoxShadow(color: Color(0x10000000), blurRadius: 4, offset: Offset(0, 1))] : null,
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Flexible(
                      child: Text(
                        s.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: isSel ? FontWeight.w800 : FontWeight.w600,
                          color: isSel ? tokens.textPrimary : tokens.textMuted,
                        ),
                      ),
                    ),
                    if (s.badge != null) ...[
                      const SizedBox(width: 4),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                        decoration: BoxDecoration(
                          color: isSel ? tokens.brandPrimaryDark : tokens.surfaceElevated,
                          borderRadius: BorderRadius.circular(10),
                          border: isSel ? null : Border.all(color: tokens.borderSubtle),
                        ),
                        child: Text(
                          s.badge!,
                          style: TextStyle(
                            fontSize: 9.5,
                            fontWeight: FontWeight.bold,
                            color: isSel ? Colors.white : tokens.textSecondary,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          );
        }).toList(),
      ),
    );
  }

  // =========================================================================
  // SECTION 1: REGIONAL EXECUTIVE KPI ROW
  // =========================================================================
  Widget _buildRegionalExecutiveKpiRow(RegionalSummaryModel reg) {
    final tokens = IcareSurfaceTokens.of(context);
    final borrowerColor = tokens.isDark ? const Color(0xFFA78BFA) : const Color(0xFF7C3AED);
    final borrowerBg = borrowerColor.withValues(alpha: tokens.isDark ? 0.18 : 0.09);

    return LayoutBuilder(
      builder: (context, constraints) {
        final w = constraints.maxWidth;
        if (w < 600) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _buildHeroCollectionsCard(reg),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: _buildModernMetricCard(
                      title: 'Active Portfolio',
                      value: CurrencyFormatter.format(reg.activeCredit),
                      subtitle: 'Total Gross Credit',
                      icon: Icons.pie_chart_outline,
                      iconColor: tokens.brandPrimary,
                      iconBg: tokens.brandSoftBg,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: _buildModernMetricCard(
                      title: 'Vault Cash Reserve',
                      value: CurrencyFormatter.format(reg.vaultCashAcct1000),
                      subtitle: 'Ledger Cash Position',
                      icon: Icons.account_balance_wallet_outlined,
                      iconColor: tokens.infoDot,
                      iconBg: tokens.infoBg,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: _buildModernMetricCard(
                      title: 'Active Borrowers',
                      value: '${reg.activeClients} Clients',
                      subtitle: 'People on Loan',
                      icon: Icons.people_outline,
                      iconColor: borrowerColor,
                      iconBg: borrowerBg,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Builder(builder: (_) {
                      final parBand = classifyParHealth(reg.parPct > 0 ? reg.parPct : parseParPct(reg.par));
                      return _buildModernMetricCard(
                        title: 'Regional PAR',
                        value: reg.par,
                        subtitle: reg.overdueRecovered > 0
                            ? '${parBand.label} • Rec ${CurrencyFormatter.format(reg.overdueRecovered)}'
                            : '${reg.defaultersCount} Defaulters • ${parBand.label}',
                        icon: Icons.warning_amber_rounded,
                        iconColor: parBand.textColor(tokens),
                        iconBg: parBand.backgroundColor(tokens),
                        isAlert: !parBand.isHealthy,
                      );
                    }),
                  ),
                ],
              ),
            ],
          );
        }

        // Tablet & Desktop layout
        final c1 = _buildModernMetricCard(
          title: 'Active Branches',
          value: '${reg.openBranchesCount} / ${reg.branchesCount}',
          subtitle: 'Operational Status',
          icon: Icons.storefront_outlined,
          iconColor: tokens.infoDot,
          iconBg: tokens.infoBg,
        );
        final c2 = _buildModernMetricCard(
          title: 'Regional Borrowers',
          value: '${reg.activeClients} Clients',
          subtitle: 'Active Loan Borrowers',
          icon: Icons.people_alt_outlined,
          iconColor: borrowerColor,
          iconBg: borrowerBg,
        );
        final c3 = _buildModernMetricCard(
          title: 'Active Portfolio',
          value: CurrencyFormatter.format(reg.activeCredit),
          subtitle: 'Gross Active Credit',
          icon: Icons.account_balance_outlined,
          iconColor: tokens.brandPrimary,
          iconBg: tokens.brandSoftBg,
        );
        final c4 = _buildModernMetricCard(
          title: 'Today\'s Collections',
          value: CurrencyFormatter.format(reg.todayCollected),
          subtitle: '${reg.compliancePct.toStringAsFixed(1)}% Compliance',
          icon: Icons.payments_outlined,
          iconColor: tokens.successDot,
          iconBg: tokens.successBg,
        );
        final c5 = _buildModernMetricCard(
          title: 'Vault Cash Reserve',
          value: CurrencyFormatter.format(reg.vaultCashAcct1000),
          subtitle: '${reg.areaName} Cash Position',
          icon: Icons.account_balance_wallet_outlined,
          iconColor: tokens.warningDot,
          iconBg: tokens.warningBg,
        );
        final regParBand = classifyParHealth(reg.parPct > 0 ? reg.parPct : parseParPct(reg.par));
        final c6 = _buildModernMetricCard(
          title: 'Regional PAR',
          value: reg.par,
          subtitle: reg.overdueRecovered > 0
              ? '${regParBand.label} • Rec ${CurrencyFormatter.format(reg.overdueRecovered)} (${reg.recoveryRatePct.toStringAsFixed(0)}%)'
              : '${reg.defaultersCount} Defaulters • ${regParBand.label}',
          icon: Icons.warning_amber_rounded,
          iconColor: regParBand.textColor(tokens),
          iconBg: regParBand.backgroundColor(tokens),
          isAlert: !regParBand.isHealthy,
        );

        if (w < 1500) {
          return Column(
            children: [
              Row(children: [Expanded(child: c1), const SizedBox(width: 10), Expanded(child: c2), const SizedBox(width: 10), Expanded(child: c3)]),
              const SizedBox(height: 10),
              Row(children: [Expanded(child: c4), const SizedBox(width: 10), Expanded(child: c5), const SizedBox(width: 10), Expanded(child: c6)]),
            ],
          );
        }
        return Row(
          children: [
            Expanded(child: c1),
            const SizedBox(width: 12),
            Expanded(child: c2),
            const SizedBox(width: 12),
            Expanded(child: c3),
            const SizedBox(width: 12),
            Expanded(child: c4),
            const SizedBox(width: 12),
            Expanded(child: c5),
            const SizedBox(width: 12),
            Expanded(child: c6),
          ],
        );
      },
    );
  }

  Future<void> _handleDeleteOnboardingSession(Map<String, dynamic> session) async {
    final branchName = session['branch_name'] ?? 'Branch';
    final branchCode = session['branch_code'] ?? '';
    final sessionId = session['id']?.toString() ?? '';
    final status = (session['status'] ?? 'draft').toString().toLowerCase();

    if (status == 'approved') {
      _showFlash('Approved onboarding packages cannot be deleted because core banking records have already been committed.');
      return;
    }

    final confirmed = await showIcareDialog<bool>(
      context: context,
      builder: (ctx) {
        final tokens = IcareSurfaceTokens.of(ctx);
        return AlertDialog(
          backgroundColor: tokens.surfaceElevated,
          title: Text('Delete $branchName ($branchCode)', style: TextStyle(color: tokens.textPrimary)),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Are you sure you want to permanently delete the onboarding session for $branchName ($branchCode)?',
                style: TextStyle(fontSize: 13, height: 1.4, fontWeight: FontWeight.w600, color: tokens.textPrimary),
              ),
              const SizedBox(height: 12),
              Text(
                'All draft groups, credit officer rosters, and unposted member records will be permanently removed. This action cannot be undone.',
                style: TextStyle(fontSize: 12.5, color: tokens.textMuted, height: 1.4),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('Cancel'),
            ),
            ElevatedButton.icon(
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFFDC2626),
                foregroundColor: Colors.white,
              ),
              onPressed: () => Navigator.of(ctx).pop(true),
              icon: const Icon(Icons.delete_outline, size: 16),
              label: const Text('Delete Session'),
            ),
          ],
        );
      },
    );

    if (confirmed != true) return;

    setState(() {
      _isProcessing = true;
      _deletingSessionIds.add(sessionId);
    });
    try {
      final api = ref.read(onboardingApiServiceProvider);
      await api.deleteAdminSession(sessionId);
      if (mounted) {
        await SuccessfulDeleteAnimationDialog.show(
          context,
          branchName: branchName,
          branchCode: branchCode,
        );
      }
      ref.invalidate(adminOnboardingSessionsProvider);
    } catch (e) {
      _showFlash('Failed to delete onboarding package: ${AppErrorDetails.from(e).message}');
    } finally {
      if (mounted) {
        setState(() {
          _isProcessing = false;
          _deletingSessionIds.remove(sessionId);
        });
      }
    }
  }

  Future<void> _handleApproveOnboardingSession(Map<String, dynamic> session) async {
    final branchName = session['branch_name'] ?? 'Branch';
    final branchCode = session['branch_code'] ?? '';
    final sessionId = session['id']?.toString() ?? '';
    final notesCtrl = TextEditingController();

    final confirmed = await showIcareDialog<bool>(
      context: context,
      builder: (ctx) {
        final tokens = IcareSurfaceTokens.of(ctx);
        return AlertDialog(
          backgroundColor: tokens.surfaceElevated,
          title: Text('Approve & Commit $branchName ($branchCode)', style: TextStyle(color: tokens.textPrimary)),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Are you sure you want to approve and commit all draft groups, client records, and credit officer portfolios for $branchName ($branchCode) directly into the live core database?',
                style: TextStyle(fontSize: 13, height: 1.4, fontWeight: FontWeight.w600, color: tokens.textPrimary),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: notesCtrl,
                decoration: const InputDecoration(
                  labelText: 'Approval Notes (Optional)',
                  hintText: 'e.g. Verified by Area Manager',
                  border: OutlineInputBorder(),
                ),
                style: const TextStyle(fontSize: 12.5),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('Cancel'),
            ),
            ElevatedButton.icon(
              style: ElevatedButton.styleFrom(
                backgroundColor: tokens.brandPrimaryDark,
                foregroundColor: Colors.white,
              ),
              onPressed: () => Navigator.of(ctx).pop(true),
              icon: const Icon(Icons.check_circle_outline, size: 16),
              label: const Text('Approve & Commit'),
            ),
          ],
        );
      },
    );

    if (confirmed != true) return;

    setState(() => _isProcessing = true);
    try {
      final api = ref.read(onboardingApiServiceProvider);
      final res = await api.approveAdminSession(
        sessionId,
        notes: notesCtrl.text.trim().isEmpty ? null : notesCtrl.text.trim(),
      );
      _showFlash(res['message']?.toString() ?? 'Branch successfully approved and activated cleanly!');
      ref.invalidate(adminOnboardingSessionsProvider);
    } catch (e) {
      _showFlash('Failed to approve onboarding package: ${AppErrorDetails.from(e).message}');
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  // =========================================================================
  // ONBOARDING QUICK ACTION & MIGRATION CONSOLE CARD
  // =========================================================================
  Widget _buildOnboardingQuickActionCard(BuildContext context, WidgetRef ref, bool isMobile) {
    final sessionsAsync = ref.watch(adminOnboardingSessionsProvider);
    final tokens = IcareSurfaceTokens.of(context);

    return IcareCard(
      padding: const EdgeInsets.all(16),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final isWideHeader = !isMobile && constraints.maxWidth >= 880;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Header Row
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: tokens.brandSoftBg,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: tokens.brandSoftBorder),
                    ),
                    child: Icon(Icons.domain_add, color: tokens.brandPrimary, size: 22),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Branch Digital Onboarding & Migration Console',
                          style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w800, color: tokens.textPrimary),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          'Issue 14-day links, monitor draft/submitted packages, and manage branch activation.',
                          style: TextStyle(fontSize: 11.5, color: tokens.textMuted),
                        ),
                      ],
                    ),
                  ),
                  if (isWideHeader) ...[
                    const SizedBox(width: 12),
                    OutlinedButton.icon(
                      onPressed: () {
                        ref.read(activeCoPageProvider.notifier).state = 'Branch Onboarding';
                      },
                      icon: Icon(Icons.tune, size: 14, color: tokens.brandPrimary),
                      label: Text('Full Console', style: TextStyle(color: tokens.brandPrimary, fontSize: 11.5, fontWeight: FontWeight.bold)),
                      style: OutlinedButton.styleFrom(
                        side: BorderSide(color: tokens.brandPrimary),
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                      ),
                    ),
                    const SizedBox(width: 8),
                    ElevatedButton.icon(
                      onPressed: () => showGenerateOnboardingLinkDialog(context, ref, onCreated: () {
                        ref.invalidate(adminOnboardingSessionsProvider);
                      }),
                      icon: const Icon(Icons.add_link, size: 14, color: Colors.white),
                      label: const Text('+ Generate Link', style: TextStyle(color: Colors.white, fontSize: 11.5, fontWeight: FontWeight.bold)),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: tokens.brandPrimaryDark,
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                      ),
                    ),
                  ],
                ],
              ),

              if (!isWideHeader) ...[
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: () {
                          ref.read(activeCoPageProvider.notifier).state = 'Branch Onboarding';
                        },
                        icon: Icon(Icons.tune, size: 14, color: tokens.brandPrimary),
                        label: Text('Full Console', style: TextStyle(color: tokens.brandPrimary, fontSize: 11.5, fontWeight: FontWeight.bold)),
                        style: OutlinedButton.styleFrom(
                          side: BorderSide(color: tokens.brandPrimary),
                          padding: const EdgeInsets.symmetric(vertical: 8),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: ElevatedButton.icon(
                        onPressed: () => showGenerateOnboardingLinkDialog(context, ref, onCreated: () {
                          ref.invalidate(adminOnboardingSessionsProvider);
                        }),
                        icon: const Icon(Icons.add_link, size: 14, color: Colors.white),
                        label: const Text('+ Generate Link', style: TextStyle(color: Colors.white, fontSize: 11.5, fontWeight: FontWeight.bold)),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: tokens.brandPrimaryDark,
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(vertical: 8),
                        ),
                      ),
                    ),
                  ],
                ),
              ],

          const SizedBox(height: 14),
          Divider(height: 1, color: tokens.borderSubtle),
          const SizedBox(height: 12),

          // Active Onboarding Packages Listing (Draft & Submitted)
          sessionsAsync.when(
            loading: () => const Padding(
              padding: EdgeInsets.symmetric(vertical: 12),
              child: Center(child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))),
            ),
            error: (err, _) => Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text(AppErrorDetails.from(err).message, style: TextStyle(fontSize: 12, color: tokens.dangerText)),
            ),
            data: (allSessions) {
              final unapproved = allSessions.where((s) => (s['status'] ?? '').toString().toLowerCase() != 'approved').toList();

              if (unapproved.isEmpty) {
                return Container(
                  padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 12),
                  decoration: BoxDecoration(
                    color: tokens.surfaceSubtle,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(Icons.check_circle_outline, size: 16, color: tokens.successDot),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'Zero pending or draft onboarding sessions. All branches are fully activated.',
                          style: TextStyle(fontSize: 12, color: tokens.textMuted),
                          softWrap: true,
                        ),
                      ),
                    ],
                  ),
                );
              }

              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Expanded(
                        child: Text(
                          'Active Draft & Submitted Packages (${unapproved.length})',
                          style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: tokens.textSecondary),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      const SizedBox(width: 8),
                      InkWell(
                        onTap: () => ref.invalidate(adminOnboardingSessionsProvider),
                        borderRadius: BorderRadius.circular(4),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.refresh, size: 13, color: tokens.textMuted),
                              const SizedBox(width: 3),
                              Text('Refresh', style: TextStyle(fontSize: 11, color: tokens.textMuted)),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  ...unapproved.map((s) => _buildDashboardSessionRow(context, ref, s, isMobile)),
                ],
              );
            },
          ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildDashboardSessionRow(BuildContext context, WidgetRef ref, Map<String, dynamic> s, bool isMobile) {
    final tokens = IcareSurfaceTokens.of(context);
    final branchName = s['branch_name'] ?? 'Branch';
    final branchCode = s['branch_code'] ?? 'BR';
    final token = s['token'] ?? '';
    final status = (s['status'] ?? 'draft').toString().toLowerCase();
    final groupsCount = s['total_groups'] ?? 0;
    final membersCount = s['total_members'] ?? 0;
    final savings = double.tryParse(s['total_savings']?.toString() ?? '0') ?? 0.0;
    final balance = double.tryParse(s['total_current_balance']?.toString() ?? '0') ?? 0.0;

    final isSubmitted = status == 'submitted';
    final badgeBg = isSubmitted ? tokens.infoBg : tokens.warningBg;
    final badgeText = isSubmitted ? tokens.infoText : tokens.warningText;
    final codeBadgeBg = tokens.isDark ? const Color(0xFF1E293B) : const Color(0xFF0F2744);
    final sessionId = (s['session_id'] ?? s['id'] ?? '').toString();
    final isDeletingThis = _deletingSessionIds.contains(sessionId);

    return AnimatedOpacity(
      duration: const Duration(milliseconds: 300),
      opacity: isDeletingThis ? 0.45 : 1.0,
      child: Stack(
        children: [
              Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: tokens.surfaceSubtle,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: isSubmitted ? tokens.infoBorder : tokens.borderSubtle),
      ),
      child: isMobile
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                      decoration: BoxDecoration(color: codeBadgeBg, borderRadius: BorderRadius.circular(4)),
                      child: Text(branchCode, style: const TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: Colors.white)),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(branchName, style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13, color: tokens.textPrimary)),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                      decoration: BoxDecoration(color: badgeBg, borderRadius: BorderRadius.circular(4)),
                      child: Text(status.toUpperCase(), style: TextStyle(fontSize: 9.5, fontWeight: FontWeight.bold, color: badgeText)),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  'Groups: $groupsCount • Members: $membersCount • Savings: ${CurrencyFormatter.formatNaira(savings)} • Balance: ${CurrencyFormatter.formatNaira(balance)}',
                  style: TextStyle(fontSize: 11, color: tokens.textMuted),
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                        minimumSize: const Size(0, 28),
                      ),
                      onPressed: () {
                        Navigator.of(context).push(
                          MaterialPageRoute(
                            builder: (_) => BranchOnboardingPortalScreen(token: token, isAmView: true),
                          ),
                        );
                      },
                      icon: const Icon(Icons.open_in_browser, size: 12),
                      label: const Text('Open Portal', style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w600)),
                    ),
                    if (status.toLowerCase() == 'submitted') ...[
                      OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          foregroundColor: tokens.successText,
                          backgroundColor: tokens.successBg,
                          side: BorderSide(color: tokens.successBorder),
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                          minimumSize: const Size(0, 28),
                        ),
                        onPressed: _isProcessing ? null : () => _handleApproveOnboardingSession(s),
                        icon: Icon(Icons.check_circle_outline, size: 12, color: tokens.successText),
                        label: Text('Approve', style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.bold, color: tokens.successText)),
                      ),
                    ],
                    OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        foregroundColor: tokens.dangerText,
                        backgroundColor: tokens.dangerBg,
                        side: BorderSide(color: tokens.dangerBorder),
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                        minimumSize: const Size(0, 28),
                      ),
                      onPressed: _isProcessing ? null : () => _handleDeleteOnboardingSession(s),
                      icon: Icon(Icons.delete_outline, size: 12, color: tokens.dangerText),
                      label: Text('Delete', style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.bold, color: tokens.dangerText)),
                    ),
                  ],
                ),
              ],
            )
          : Row(
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                  decoration: BoxDecoration(color: codeBadgeBg, borderRadius: BorderRadius.circular(4)),
                  child: Text(branchCode, style: const TextStyle(fontSize: 10.5, fontWeight: FontWeight.bold, color: Colors.white)),
                ),
                const SizedBox(width: 10),
                Expanded(
                  flex: 3,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(branchName, style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13, color: tokens.textPrimary)),
                      const SizedBox(height: 2),
                      Text(
                        'Groups: $groupsCount • Members: $membersCount • Savings: ${CurrencyFormatter.formatNaira(savings)}',
                        style: TextStyle(fontSize: 11, color: tokens.textMuted),
                      ),
                    ],
                  ),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
                  decoration: BoxDecoration(color: badgeBg, borderRadius: BorderRadius.circular(4)),
                  child: Text(status.toUpperCase(), style: TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: badgeText)),
                ),
                const SizedBox(width: 12),
                OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                    minimumSize: const Size(0, 28),
                  ),
                  onPressed: () {
                    Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) => BranchOnboardingPortalScreen(token: token, isAmView: true),
                      ),
                    );
                  },
                  icon: const Icon(Icons.open_in_browser, size: 13),
                  label: const Text('Open Portal', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600)),
                ),
                if (status.toLowerCase() == 'submitted') ...[
                  const SizedBox(width: 8),
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: tokens.successText,
                      backgroundColor: tokens.successBg,
                      side: BorderSide(color: tokens.successBorder),
                      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                      minimumSize: const Size(0, 28),
                    ),
                    onPressed: _isProcessing ? null : () => _handleApproveOnboardingSession(s),
                    icon: Icon(Icons.check_circle_outline, size: 13, color: tokens.successText),
                    label: Text('Approve', style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: tokens.successText)),
                  ),
                ],
                const SizedBox(width: 8),
                OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: tokens.dangerText,
                    backgroundColor: tokens.dangerBg,
                    side: BorderSide(color: tokens.dangerBorder),
                    padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                    minimumSize: const Size(0, 28),
                  ),
                  onPressed: _isProcessing ? null : () => _handleDeleteOnboardingSession(s),
                  icon: Icon(Icons.delete_outline, size: 13, color: tokens.dangerText),
                  label: Text('Delete', style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: tokens.dangerText)),
                ),
              ],
            ),
    ),
          if (isDeletingThis)
            Positioned.fill(
              child: Container(
                margin: const EdgeInsets.only(bottom: 8),
                decoration: BoxDecoration(
                  color: tokens.surface.withValues(alpha: 0.78),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Center(
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2, color: tokens.dangerText),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        'Deleting session...',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.bold,
                          color: tokens.dangerText,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildHeroCollectionsCard(RegionalSummaryModel reg) {
    final progress = reg.todayExpected > 0
        ? (reg.compliancePct / 100.0).clamp(0.0, 1.0)
        : 0.0;

    return IcareTactileScale(
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(20),
        decoration: BoxDecoration(
          gradient: const LinearGradient(
            colors: [Color(0xFF044E3B), Color(0xFF0F766E)],
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: const Color(0x33A7F3D0), width: 1.0),
          boxShadow: const [
            BoxShadow(
              color: Color(0x18064E3B),
              blurRadius: 12,
              offset: Offset(0, 4),
            ),
          ],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 8,
              runSpacing: 8,
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 7,
                      height: 7,
                      decoration: const BoxDecoration(
                        shape: BoxShape.circle,
                        color: Color(0xFF34D399),
                      ),
                    ),
                    const SizedBox(width: 7),
                    const Flexible(
                      child: Text(
                        'TODAY\'S REGIONAL COLLECTIONS',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          color: Color(0xFFA7F3D0),
                          letterSpacing: 0.8,
                        ),
                      ),
                    ),
                  ],
                ),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: const Color(0x2EFFFFFF),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: const Color(0x40FFFFFF)),
                  ),
                  child: Text(
                    '${reg.compliancePct.toStringAsFixed(1)}% Compliance',
                    style: const TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w800,
                      color: Colors.white,
                      fontFeatures: [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Text(
                CurrencyFormatter.format(reg.todayCollected),
                style: const TextStyle(
                  fontSize: 28,
                  fontWeight: FontWeight.w900,
                  color: Colors.white,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
            ),
            const SizedBox(height: 12),
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                value: progress,
                minHeight: 7,
                backgroundColor: const Color(0x30FFFFFF),
                valueColor: const AlwaysStoppedAnimation<Color>(Color(0xFF34D399)),
              ),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: Text(
                    'Target: ${CurrencyFormatter.format(reg.todayExpected)}',
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 12,
                      color: Color(0xFFE2E8F0),
                      fontWeight: FontWeight.w600,
                      fontFeatures: [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    'Open: ${reg.openBranchesCount} of ${reg.branchesCount} Branches',
                    textAlign: TextAlign.end,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 12, color: Color(0xFFA7F3D0), fontWeight: FontWeight.w700),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildModernMetricCard({
    required String title,
    required String value,
    required String subtitle,
    required IconData icon,
    required Color iconColor,
    required Color iconBg,
    bool isAlert = false,
  }) {
    final tokens = IcareSurfaceTokens.of(context);
    return IcareMetricCard(
      label: title,
      value: value,
      delta: subtitle,
      isInverseDelta: isAlert,
      topBorderColor: isAlert ? tokens.dangerDot : iconColor,
      statusTextColor: isAlert ? tokens.dangerText : tokens.textMuted,
      icon: icon,
    );
  }

  // =========================================================================
  // SECTION 2: AREA APPROVALS HUB
  // =========================================================================
  String _formatEodStatusLabel(String rawStatus, bool isConfirmed) {
    if (isConfirmed) return 'Confirmed';
    switch (rawStatus.trim().toUpperCase()) {
      case 'PENDING_AM_SIGN_OFF':
        return 'Ready for Sign-Off';
      case 'BRANCH_NOT_CLOSED':
        return 'Awaiting Branch Close';
      case 'RETURNED':
      case 'REJECTED':
        return 'Returned to Branch';
      case 'PENDING':
        return 'Pending Review';
      default:
        return rawStatus.replaceAll('_', ' ');
    }
  }

  Widget _buildAreaApprovalsHub(AreaApprovalsHubModel approvals, bool isMobile, {String areaName = 'Area 1'}) {
    final tokens = IcareSurfaceTokens.of(context);
    final eodCount = approvals.pendingBranchEods.length;
    final withdrawalCount = approvals.pendingBranchWithdrawals.length;
    final reversalCount = approvals.pendingBranchReversals.length;
    final loanCount = approvals.pendingHighValueLoans.length;
    final transferCount = approvals.pendingBranchTransfers.length;

    final monthlyWorkflowAsync = ref.watch(amMonthlyWorkflowSubmissionsProvider);
    final monthlyList = monthlyWorkflowAsync.value ?? [];
    final monthlyPendingCount = monthlyList.where((b) => b.status == 'BM_SUBMITTED').length;

    final tabs = [
      'Branch EOD Sign-Off ($eodCount)',
      'Bank Withdrawals ($withdrawalCount)',
      'Branch Reversals ($reversalCount)',
      'High-Value Loans > ₦300k ($loanCount)',
      'Inter-Branch Transfers ($transferCount)',
      'Monthly Reports ($monthlyPendingCount)',
    ];

    return IcareCard(
      padding: EdgeInsets.all(isMobile ? 14 : 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (isMobile)
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Area Governance & Approvals Hub', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800, color: tokens.textPrimary)),
                const SizedBox(height: 3),
                Text('Operational sign-off, loan escalations, and branch transfers.', style: TextStyle(fontSize: 11.5, color: tokens.textMuted)),
                if (approvals.canLockArea) ...[
                  const SizedBox(height: 12),
                  SizedBox(
                    width: double.infinity,
                    child: ElevatedButton.icon(
                      onPressed: _isProcessing ? null : () => _handleConfirmAreaClosure(areaName, DateFormat('yyyy-MM-dd').format(ref.read(amSelectedDateProvider))),
                      icon: const Icon(Icons.lock, size: 15, color: Colors.white),
                      label: Text('Lock & Seal $areaName EOD', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 12)),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: tokens.brandPrimaryDark,
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                      ),
                    ),
                  ),
                ],
              ],
            )
          else
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Area Governance & Approvals Hub', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800, color: tokens.textPrimary)),
                      const SizedBox(height: 3),
                      Text('Operational sign-off, loan escalations, and branch transfers.', style: TextStyle(fontSize: 12, color: tokens.textMuted)),
                    ],
                  ),
                ),
                if (approvals.canLockArea) ...[
                  const SizedBox(width: 12),
                  ElevatedButton.icon(
                    onPressed: _isProcessing ? null : () => _handleConfirmAreaClosure(areaName, DateFormat('yyyy-MM-dd').format(ref.read(amSelectedDateProvider))),
                    icon: const Icon(Icons.lock, size: 15, color: Colors.white),
                    label: Text('Lock & Seal $areaName EOD', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 12)),
                    style: ElevatedButton.styleFrom(backgroundColor: tokens.brandPrimaryDark, foregroundColor: Colors.white),
                  ),
                ],
              ],
            ),
          const SizedBox(height: 14),

          // Tabs (Scrollable on mobile)
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            physics: const BouncingScrollPhysics(),
            child: Row(
              children: tabs.map((t) {
                final tabKey = t.split(' (')[0];
                final countMatch = RegExp(r'\((\d+)\)').firstMatch(t);
                final count = countMatch != null ? int.tryParse(countMatch.group(1)!) ?? 0 : 0;
                final isSel = _activeApprovalTab.startsWith(tabKey);
                return Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: InkWell(
                    onTap: () => setState(() => _activeApprovalTab = tabKey),
                    borderRadius: BorderRadius.circular(8),
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                      decoration: BoxDecoration(
                        color: isSel ? tokens.brandPrimaryDark : tokens.surfaceHover,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: isSel ? tokens.brandPrimaryDark : tokens.borderSubtle),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            tabKey,
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: isSel ? FontWeight.w700 : FontWeight.w600,
                              color: isSel ? Colors.white : tokens.textSecondary,
                            ),
                          ),
                          const SizedBox(width: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
                            decoration: BoxDecoration(
                              color: isSel ? Colors.black.withValues(alpha: 0.25) : (count > 0 ? tokens.infoBg : tokens.borderSubtle),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Text(
                              '$count',
                              style: TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.w800,
                                color: isSel ? Colors.white : (count > 0 ? tokens.infoText : tokens.textMuted),
                                fontFeatures: const [FontFeature.tabularFigures()],
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              }).toList(),
            ),
          ),
          const SizedBox(height: 14),
          Divider(height: 1, color: tokens.borderSubtle),
          const SizedBox(height: 14),

          if (_activeApprovalTab.startsWith('Branch EOD'))
            _buildBranchEodApprovalsTab(approvals.pendingBranchEods, isMobile)
          else if (_activeApprovalTab.startsWith('Bank Withdrawals'))
            _buildBranchWithdrawalsApprovalsTab(approvals.pendingBranchWithdrawals, isMobile)
          else if (_activeApprovalTab.startsWith('Branch Reversals'))
            _buildBranchReversalsApprovalsTab(approvals.pendingBranchReversals, isMobile)
          else if (_activeApprovalTab.startsWith('High-Value Loans'))
            _buildHighValueLoansApprovalsTab(approvals.pendingHighValueLoans, isMobile)
          else if (_activeApprovalTab.startsWith('Inter-Branch Transfers'))
            _buildTransfersApprovalsTab(approvals.pendingBranchTransfers, isMobile)
          else
            _buildMonthlyReportApprovalsTab(monthlyWorkflowAsync, isMobile, areaName: areaName),
        ],
      ),
    );
  }

  Widget _buildEmptyQueueCard({required IconData icon, required String title, required String subtitle}) {
    final tokens = IcareSurfaceTokens.of(context);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(vertical: 36, horizontal: 20),
      decoration: BoxDecoration(
        color: tokens.surfaceSubtle,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: tokens.borderSubtle),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: tokens.brandSoftBg,
            ),
            child: Icon(icon, size: 28, color: tokens.brandPrimary),
          ),
          const SizedBox(height: 12),
          Text(
            title,
            style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: tokens.textPrimary),
          ),
          const SizedBox(height: 4),
          Text(
            subtitle,
            style: TextStyle(fontSize: 12, color: tokens.textMuted),
            textAlign: TextAlign.center,
          ),
        ],
      ),
    );
  }

  Widget _buildBranchEodApprovalsTab(List<PendingBranchEodItemModel> eods, bool isMobile) {
    final tokens = IcareSurfaceTokens.of(context);
    if (eods.isEmpty) {
      return _buildEmptyQueueCard(
        icon: Icons.check_circle_outline,
        title: 'Zero Pending EOD Submissions',
        subtitle: 'All supervised branches are current or have not yet submitted daily reconciliations.',
      );
    }

    return Column(
      children: eods.map((e) {
        final isConfirmed = e.isConfirmed;
        final confirmedPillBg = tokens.isDark ? tokens.surface : const Color(0xFFDCFCE7);

        if (isMobile) {
          return Container(
            margin: const EdgeInsets.only(bottom: 12),
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: isConfirmed ? tokens.successBg : tokens.surfaceSubtle,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: isConfirmed ? tokens.successBorder : tokens.borderSubtle),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.all(6),
                          decoration: BoxDecoration(
                            color: isConfirmed ? confirmedPillBg : tokens.infoBg,
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Icon(
                            isConfirmed ? Icons.check_circle : Icons.pending_actions,
                            color: isConfirmed ? tokens.successText : tokens.infoText,
                            size: 16,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(e.branchName, style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14, color: tokens.textPrimary)),
                      ],
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
                      decoration: BoxDecoration(
                        color: isConfirmed ? confirmedPillBg : tokens.warningBg,
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: Text(
                        _formatEodStatusLabel(e.status, isConfirmed),
                        style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.bold,
                          color: isConfirmed ? tokens.successText : tokens.warningText,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: tokens.surface,
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: tokens.borderSubtle),
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('Primary Vault Cash', style: TextStyle(fontSize: 10.5, color: tokens.textMuted)),
                          const SizedBox(height: 2),
                          Text(
                            CurrencyFormatter.format(e.vaultCash),
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.bold,
                              color: tokens.textPrimary,
                              fontFeatures: const [FontFeature.tabularFigures()],
                            ),
                          ),
                        ],
                      ),
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          Text('Cash Variance', style: TextStyle(fontSize: 10.5, color: tokens.textMuted)),
                          const SizedBox(height: 2),
                          Text(
                            CurrencyFormatter.format(e.cashVariance),
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.bold,
                              color: e.cashVariance == 0 ? tokens.successText : tokens.dangerText,
                              fontFeatures: const [FontFeature.tabularFigures()],
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                if (e.notes != null && e.notes!.trim().isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                    decoration: BoxDecoration(
                      color: tokens.surfaceHover,
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(color: tokens.borderSubtle),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(Icons.sticky_note_2_outlined, size: 14, color: tokens.textMuted),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            'BM Note: ${e.notes!}',
                            style: TextStyle(fontSize: 11.5, color: tokens.textSecondary, fontStyle: FontStyle.italic),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                const SizedBox(height: 12),
                if (!isConfirmed)
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton(
                          onPressed: _isProcessing ? null : () => _handleRejectBranchEod(e.branchId, e.branchName, e.closureDate),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: tokens.dangerText,
                            side: BorderSide(color: tokens.dangerBorder),
                            padding: const EdgeInsets.symmetric(vertical: 10),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                          ),
                          child: const Text('Return to BM', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: ElevatedButton.icon(
                          onPressed: _isProcessing ? null : () => _handleConfirmBranchEod(e.branchId, e.branchName, e.closureDate),
                          icon: const Icon(Icons.check, size: 15, color: Colors.white),
                          label: const Text('Confirm EOD', style: TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.bold)),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: tokens.brandPrimaryDark,
                            foregroundColor: Colors.white,
                            padding: const EdgeInsets.symmetric(vertical: 10),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                          ),
                        ),
                      ),
                    ],
                  )
                else
                  Row(
                    children: [
                      Icon(Icons.verified, size: 14, color: tokens.successText),
                      const SizedBox(width: 4),
                      Text('Signed by ${e.confirmedBy ?? "AM"}', style: TextStyle(fontSize: 11.5, color: tokens.successText, fontWeight: FontWeight.w600)),
                    ],
                  ),
              ],
            ),
          );
        }

        return Container(
          margin: const EdgeInsets.only(bottom: 10),
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: isConfirmed ? tokens.successBg : tokens.surfaceSubtle,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: isConfirmed ? tokens.successBorder : tokens.borderSubtle),
          ),
          child: Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: isConfirmed ? confirmedPillBg : tokens.infoBg,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Icon(
                  isConfirmed ? Icons.check_circle : Icons.pending_actions,
                  color: isConfirmed ? tokens.successText : tokens.infoText,
                  size: 20,
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Text(e.branchName, style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14, color: tokens.textPrimary)),
                        const SizedBox(width: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                          decoration: BoxDecoration(
                            color: isConfirmed ? confirmedPillBg : tokens.warningBg,
                            borderRadius: BorderRadius.circular(4),
                          ),
                          child: Text(
                            _formatEodStatusLabel(e.status, isConfirmed),
                            style: TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.bold,
                              color: isConfirmed ? tokens.successText : tokens.warningText,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Vault Cash: ${CurrencyFormatter.format(e.vaultCash)} | Variance: ${CurrencyFormatter.format(e.cashVariance)}',
                      style: TextStyle(fontSize: 12, color: tokens.textMuted),
                    ),
                    if (e.notes != null && e.notes!.trim().isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(
                        'BM Note: ${e.notes!}',
                        style: TextStyle(fontSize: 11.5, color: tokens.textSecondary, fontStyle: FontStyle.italic),
                      ),
                    ],
                  ],
                ),
              ),
              if (!isConfirmed)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    OutlinedButton(
                      onPressed: _isProcessing ? null : () => _handleRejectBranchEod(e.branchId, e.branchName, e.closureDate),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: tokens.dangerText,
                        side: BorderSide(color: tokens.dangerBorder),
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                      ),
                      child: const Text('Return to BM', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600)),
                    ),
                    const SizedBox(width: 8),
                    ElevatedButton.icon(
                      onPressed: _isProcessing ? null : () => _handleConfirmBranchEod(e.branchId, e.branchName, e.closureDate),
                      icon: const Icon(Icons.check, size: 14, color: Colors.white),
                      label: const Text('Confirm EOD', style: TextStyle(color: Colors.white, fontSize: 11.5, fontWeight: FontWeight.bold)),
                      style: ElevatedButton.styleFrom(backgroundColor: tokens.brandPrimaryDark, foregroundColor: Colors.white),
                    ),
                  ],
                )
              else
                Text('Signed by ${e.confirmedBy ?? "AM"}', style: TextStyle(fontSize: 11.5, color: tokens.successText, fontWeight: FontWeight.w600)),
            ],
          ),
        );
      }).toList(),
    );
  }

  Widget _buildHighValueLoansApprovalsTab(List<PendingHighValueLoanItemModel> loans, bool isMobile) {
    final tokens = IcareSurfaceTokens.of(context);
    if (loans.isEmpty) {
      return _buildEmptyQueueCard(
        icon: Icons.verified_outlined,
        title: 'Zero High-Value Loans Awaiting Confirmation',
        subtitle: 'All disbursements over ₦300k have been reviewed or none are pending.',
      );
    }

    return Column(
      children: loans.map((l) {
        if (isMobile) {
          return Container(
            margin: const EdgeInsets.only(bottom: 12),
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: tokens.surfaceSubtle,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: tokens.borderSubtle),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Row(
                        children: [
                          Container(
                            padding: const EdgeInsets.all(6),
                            decoration: BoxDecoration(color: tokens.warningBg, borderRadius: BorderRadius.circular(6)),
                            child: Icon(Icons.trending_up, color: tokens.warningText, size: 16),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              l.clientName,
                              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14, color: tokens.textPrimary),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(color: tokens.infoBg, borderRadius: BorderRadius.circular(4)),
                        child: Text(
                          l.branchName,
                          style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.bold, color: tokens.infoText),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  'Officer: ${l.officer} • Product: ${l.loanProduct}',
                  style: TextStyle(fontSize: 11.5, color: tokens.textMuted),
                ),
                const SizedBox(height: 4),
                Text(
                  'Amount: ${CurrencyFormatter.format(l.loanAmount)}',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w800,
                    color: tokens.infoText,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
                if (l.escalationReason.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(l.escalationReason, style: TextStyle(fontSize: 11, color: tokens.dangerText)),
                ],
                if (l.qualificationAction != null || l.historicalMissedCount > 0 || l.pastDefaulterFlags > 0) ...[
                  const SizedBox(height: 6),
                  _buildAmCreditHistoryStrip(tokens, l),
                ],
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: _isProcessing ? null : () => _handleRejectHighValueLoan(l.loanId, l.clientName),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: tokens.dangerText,
                          side: BorderSide(color: tokens.dangerBorder),
                          padding: const EdgeInsets.symmetric(vertical: 10),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                        ),
                        child: const Text('Reject', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: ElevatedButton(
                        onPressed: _isProcessing ? null : () => _handleApproveHighValueLoan(l.loanId, l.clientName, l.loanAmount),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: const Color(0xFF1D4ED8),
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(vertical: 10),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                        ),
                        child: const Text('Confirm Loan', style: TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.bold)),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          );
        }

        return Container(
          margin: const EdgeInsets.only(bottom: 10),
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: tokens.surfaceSubtle,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: tokens.borderSubtle),
          ),
          child: Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(color: tokens.warningBg, borderRadius: BorderRadius.circular(8)),
                child: Icon(Icons.trending_up, color: tokens.warningText, size: 20),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: 8,
                      runSpacing: 2,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(l.clientName, style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14, color: tokens.textPrimary)),
                        Text('(${l.branchName} — ${l.officer})', style: TextStyle(fontSize: 11.5, color: tokens.textMuted)),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text('Amount: ${CurrencyFormatter.format(l.loanAmount)} | Product: ${l.loanProduct}',
                        style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.bold, color: tokens.infoText)),
                    Text(l.escalationReason, style: TextStyle(fontSize: 11, color: tokens.dangerText)),
                    if (l.qualificationAction != null || l.historicalMissedCount > 0 || l.pastDefaulterFlags > 0) ...[
                      const SizedBox(height: 4),
                      _buildAmCreditHistoryStrip(tokens, l),
                    ],
                  ],
                ),
              ),
              Row(
                children: [
                  OutlinedButton(
                    onPressed: _isProcessing ? null : () => _handleRejectHighValueLoan(l.loanId, l.clientName),
                    style: OutlinedButton.styleFrom(foregroundColor: tokens.dangerText, side: BorderSide(color: tokens.dangerBorder)),
                    child: const Text('Reject', style: TextStyle(fontSize: 11.5)),
                  ),
                  const SizedBox(width: 8),
                  ElevatedButton(
                    onPressed: _isProcessing ? null : () => _handleApproveHighValueLoan(l.loanId, l.clientName, l.loanAmount),
                    style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFF1D4ED8), foregroundColor: Colors.white),
                    child: const Text('Confirm', style: TextStyle(color: Colors.white, fontSize: 11.5, fontWeight: FontWeight.bold)),
                  ),
                ],
              ),
            ],
          ),
        );
      }).toList(),
    );
  }

  Widget _buildAmCreditHistoryStrip(IcareSurfaceTokens tokens, PendingHighValueLoanItemModel l) {
    final action = (l.qualificationAction ?? 'REPEAT').toUpperCase();
    final variant = action == 'UPGRADE'
        ? IcareBadgeVariant.success
        : (action == 'DOWNGRADE'
            ? IcareBadgeVariant.warning
            : (action == 'NOT_QUALIFIED' ? IcareBadgeVariant.danger : IcareBadgeVariant.info));
    final actionLabel = action == 'NOT_QUALIFIED' ? 'Not Qualified' : '${action[0]}${action.substring(1).toLowerCase()}';
    final grade = (l.riskGrade ?? 'A').isEmpty ? 'A' : (l.riskGrade ?? 'A');
    return Wrap(
      spacing: 6,
      runSpacing: 4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        IcareStatusBadge(label: '$actionLabel • Grade $grade', variant: variant, showDot: false),
        if (l.historicalMissedCount > 0)
          Text(
            '${l.historicalMissedCount} past missed${l.pastDefaulterFlags > 0 ? ' • Past Default Flag' : ''}',
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color: l.pastDefaulterFlags > 0 ? tokens.dangerText : tokens.warningText,
            ),
          ),
      ],
    );
  }

  Widget _buildBranchWithdrawalsApprovalsTab(List<PendingBranchWithdrawalItemModel> withdrawals, bool isMobile) {
    final tokens = IcareSurfaceTokens.of(context);
    if (withdrawals.isEmpty) {
      return _buildEmptyQueueCard(
        icon: Icons.account_balance_outlined,
        title: 'Zero Pending Branch Bank Withdrawals',
        subtitle: 'All branch bank expense, salary, and transfer withdrawal requests are up to date.',
      );
    }

    return Column(
      children: withdrawals.map((w) {
        final catLabel = w.categoryLabel.isNotEmpty ? w.categoryLabel : w.category.replaceAll('_', ' ');
        return Container(
          margin: EdgeInsets.only(bottom: isMobile ? 12 : 10),
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: tokens.warningBg,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: tokens.warningBorder),
          ),
          child: isMobile
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Expanded(
                          child: Text(
                            '${w.branchName} • $catLabel',
                            style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13.5, color: tokens.textPrimary),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          CurrencyFormatter.format(w.amount),
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w800,
                            color: tokens.dangerText,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text('Date: ${w.postingDate} • Requested by: ${w.requestedByName}', style: TextStyle(fontSize: 11.5, color: tokens.textMuted)),
                    if ((w.subAccountLabel != null && w.subAccountLabel!.isNotEmpty) || (w.bankAccountLabel != null && w.bankAccountLabel!.isNotEmpty)) ...[
                      const SizedBox(height: 5),
                      Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        children: [
                          if (w.subAccountLabel != null && w.subAccountLabel!.isNotEmpty)
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                              decoration: BoxDecoration(
                                color: tokens.surfaceSubtle,
                                borderRadius: BorderRadius.circular(5),
                                border: Border.all(color: tokens.borderSubtle),
                              ),
                              child: Text(w.subAccountLabel!, style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w600, color: tokens.textPrimary)),
                            ),
                          if (w.bankAccountLabel != null && w.bankAccountLabel!.isNotEmpty)
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                              decoration: BoxDecoration(
                                color: tokens.surfaceSubtle,
                                borderRadius: BorderRadius.circular(5),
                                border: Border.all(color: tokens.borderSubtle),
                              ),
                              child: Text(w.bankAccountLabel!, style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w600, color: tokens.textSecondary)),
                            ),
                        ],
                      ),
                    ],
                    if (w.beneficiary != null && w.beneficiary!.isNotEmpty)
                      Text('Beneficiary: ${w.beneficiary}', style: TextStyle(fontSize: 11.5, color: tokens.textSecondary)),
                    if (w.reference != null && w.reference!.isNotEmpty)
                      Text('Reference: ${w.reference}', style: TextStyle(fontSize: 11.5, color: tokens.textMuted)),
                    const SizedBox(height: 4),
                    Text('Reason: ${w.reason}', style: TextStyle(fontSize: 12.5, color: tokens.textPrimary)),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton(
                            onPressed: _isProcessing ? null : () => _handleRejectBranchWithdrawal(w),
                            style: OutlinedButton.styleFrom(
                              foregroundColor: tokens.dangerText,
                              side: BorderSide(color: tokens.dangerBorder),
                            ),
                            child: const Text('Reject', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: ElevatedButton(
                            onPressed: _isProcessing ? null : () => _handleApproveBranchWithdrawal(w),
                            style: ElevatedButton.styleFrom(backgroundColor: tokens.brandPrimaryDark, foregroundColor: Colors.white),
                            child: const Text('Approve & Post', style: TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.bold)),
                          ),
                        ),
                      ],
                    ),
                  ],
                )
              : Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(color: tokens.infoBg, borderRadius: BorderRadius.circular(8)),
                      child: Icon(Icons.account_balance_outlined, color: tokens.infoText, size: 20),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Text('${w.branchName} • $catLabel', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14, color: tokens.textPrimary)),
                              const SizedBox(width: 10),
                              Text(
                                CurrencyFormatter.format(w.amount),
                                style: TextStyle(
                                  fontWeight: FontWeight.w800,
                                  fontSize: 13.5,
                                  color: tokens.dangerText,
                                  fontFeatures: const [FontFeature.tabularFigures()],
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 4),
                          Text(
                            'Date: ${w.postingDate} • By: ${w.requestedByName}${w.beneficiary != null && w.beneficiary!.isNotEmpty ? " • Beneficiary: ${w.beneficiary}" : ""}${w.reference != null && w.reference!.isNotEmpty ? " • Ref: ${w.reference}" : ""}',
                            style: TextStyle(fontSize: 11.5, color: tokens.textMuted),
                          ),
                          const SizedBox(height: 2),
                          Text('Reason: ${w.reason}', style: TextStyle(fontSize: 12.5, color: tokens.textSecondary)),
                        ],
                      ),
                    ),
                    const SizedBox(width: 12),
                    OutlinedButton(
                      onPressed: _isProcessing ? null : () => _handleRejectBranchWithdrawal(w),
                      style: OutlinedButton.styleFrom(foregroundColor: tokens.dangerText, side: BorderSide(color: tokens.dangerBorder)),
                      child: const Text('Reject', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.bold)),
                    ),
                    const SizedBox(width: 8),
                    ElevatedButton(
                      onPressed: _isProcessing ? null : () => _handleApproveBranchWithdrawal(w),
                      style: ElevatedButton.styleFrom(backgroundColor: tokens.brandPrimaryDark, foregroundColor: Colors.white),
                      child: const Text('Approve & Post', style: TextStyle(color: Colors.white, fontSize: 11.5, fontWeight: FontWeight.bold)),
                    ),
                  ],
                ),
        );
      }).toList(),
    );
  }

  Widget _buildBranchReversalsApprovalsTab(List<PendingBranchReversalItemModel> reversals, bool isMobile) {
    final tokens = IcareSurfaceTokens.of(context);
    if (reversals.isEmpty) {
      return _buildEmptyQueueCard(
        icon: Icons.history_toggle_off_outlined,
        title: 'Zero Pending Branch Reversals',
        subtitle: 'No branch correction or reversal requests await Area Manager review.',
      );
    }

    return Column(
      children: reversals.map((r) {
        return Container(
          margin: EdgeInsets.only(bottom: isMobile ? 12 : 10),
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: tokens.surfaceSubtle,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: tokens.borderSubtle),
          ),
          child: isMobile
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Expanded(
                          child: Text(
                            '${r.branchName} • ${r.recordType}',
                            style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13.5, color: tokens.textPrimary),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          CurrencyFormatter.format(r.amount),
                          style: TextStyle(
                            fontWeight: FontWeight.w800,
                            fontSize: 13.5,
                            color: tokens.warningText,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(r.description, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: tokens.textPrimary)),
                    const SizedBox(height: 4),
                    Text('Requested by: ${r.requestedBy}', style: TextStyle(fontSize: 11.5, color: tokens.textMuted)),
                    Text('Reason: ${r.reason}', style: TextStyle(fontSize: 12, color: tokens.textSecondary)),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton(
                            onPressed: _isProcessing ? null : () => _handleRejectBranchReversal(r),
                            style: OutlinedButton.styleFrom(foregroundColor: tokens.dangerText, side: BorderSide(color: tokens.dangerBorder)),
                            child: const Text('Reject', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: ElevatedButton(
                            onPressed: _isProcessing ? null : () => _handleApproveBranchReversal(r),
                            style: ElevatedButton.styleFrom(backgroundColor: tokens.brandPrimaryDark, foregroundColor: Colors.white),
                            child: const Text('Approve Reversal', style: TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.bold)),
                          ),
                        ),
                      ],
                    ),
                  ],
                )
              : Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(color: tokens.warningBg, borderRadius: BorderRadius.circular(8)),
                      child: Icon(Icons.undo_outlined, color: tokens.warningText, size: 20),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Text('${r.branchName} • ${r.recordType}', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14, color: tokens.textPrimary)),
                              const SizedBox(width: 10),
                              Text(
                                CurrencyFormatter.format(r.amount),
                                style: TextStyle(
                                  fontWeight: FontWeight.w800,
                                  fontSize: 13.5,
                                  color: tokens.warningText,
                                  fontFeatures: const [FontFeature.tabularFigures()],
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 4),
                          Text('${r.description} • By: ${r.requestedBy}', style: TextStyle(fontSize: 12, color: tokens.textMuted)),
                          Text('Reason: ${r.reason}', style: TextStyle(fontSize: 12.5, color: tokens.textSecondary)),
                        ],
                      ),
                    ),
                    const SizedBox(width: 12),
                    OutlinedButton(
                      onPressed: _isProcessing ? null : () => _handleRejectBranchReversal(r),
                      style: OutlinedButton.styleFrom(foregroundColor: tokens.dangerText, side: BorderSide(color: tokens.dangerBorder)),
                      child: const Text('Reject', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.bold)),
                    ),
                    const SizedBox(width: 8),
                    ElevatedButton(
                      onPressed: _isProcessing ? null : () => _handleApproveBranchReversal(r),
                      style: ElevatedButton.styleFrom(backgroundColor: tokens.brandPrimaryDark, foregroundColor: Colors.white),
                      child: const Text('Approve', style: TextStyle(color: Colors.white, fontSize: 11.5, fontWeight: FontWeight.bold)),
                    ),
                  ],
                ),
        );
      }).toList(),
    );
  }

  Widget _buildTransfersApprovalsTab(List<PendingBranchTransferItemModel> transfers, bool isMobile) {
    final tokens = IcareSurfaceTokens.of(context);
    if (transfers.isEmpty) {
      return _buildEmptyQueueCard(
        icon: Icons.swap_horiz_outlined,
        title: 'Zero Inter-Branch Transfers Pending Sign-Off',
        subtitle: 'All client route transfers across supervised branches are fully processed.',
      );
    }

    return Column(
      children: transfers.map((t) {
        if (isMobile) {
          return Container(
            margin: const EdgeInsets.only(bottom: 12),
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: tokens.surfaceSubtle,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: tokens.borderSubtle),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(6),
                      decoration: BoxDecoration(color: tokens.infoBg, borderRadius: BorderRadius.circular(6)),
                      child: Icon(Icons.swap_horiz, color: tokens.infoText, size: 16),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(t.clientName, style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14, color: tokens.textPrimary)),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  'Route: ${t.sourceBranchName} -> ${t.destBranchName}',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: tokens.textPrimary),
                ),
                const SizedBox(height: 4),
                Text(
                  'Balance: ${CurrencyFormatter.format(t.outstandingBalance)} | Savings: ${CurrencyFormatter.format(t.savingsBalance)}',
                  style: TextStyle(fontSize: 11.5, color: tokens.textMuted),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: _isProcessing ? null : () => _handleRejectTransfer(t.transferId, t.clientName),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: tokens.dangerText,
                          side: BorderSide(color: tokens.dangerBorder),
                          padding: const EdgeInsets.symmetric(vertical: 11),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                        ),
                        child: const Text('Reject', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      flex: 2,
                      child: ElevatedButton(
                        onPressed: _isProcessing ? null : () => _handleSignOffTransfer(t.transferId, t.clientName),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: tokens.brandPrimaryDark,
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(vertical: 11),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                        ),
                        child: const Text('Sign Off Client Transfer', style: TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.bold)),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          );
        }

        return Container(
          margin: const EdgeInsets.only(bottom: 10),
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: tokens.surfaceSubtle,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: tokens.borderSubtle),
          ),
          child: Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(color: tokens.infoBg, borderRadius: BorderRadius.circular(8)),
                child: Icon(Icons.swap_horiz, color: tokens.infoText, size: 20),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(t.clientName, style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14, color: tokens.textPrimary)),
                    const SizedBox(height: 4),
                    Text('Route: ${t.sourceBranchName} -> ${t.destBranchName}', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: tokens.textPrimary)),
                    Text('Balance: ${CurrencyFormatter.format(t.outstandingBalance)} | Savings: ${CurrencyFormatter.format(t.savingsBalance)}',
                        style: TextStyle(fontSize: 11.5, color: tokens.textMuted)),
                  ],
                ),
              ),
              OutlinedButton(
                onPressed: _isProcessing ? null : () => _handleRejectTransfer(t.transferId, t.clientName),
                style: OutlinedButton.styleFrom(foregroundColor: tokens.dangerText, side: BorderSide(color: tokens.dangerBorder)),
                child: const Text('Reject', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.bold)),
              ),
              const SizedBox(width: 8),
              ElevatedButton(
                onPressed: _isProcessing ? null : () => _handleSignOffTransfer(t.transferId, t.clientName),
                style: ElevatedButton.styleFrom(backgroundColor: tokens.brandPrimaryDark, foregroundColor: Colors.white),
                child: const Text('Sign Off', style: TextStyle(color: Colors.white, fontSize: 11.5, fontWeight: FontWeight.bold)),
              ),
            ],
          ),
        );
      }).toList(),
    );
  }

  Widget _buildMonthlyReportApprovalsTab(AsyncValue<List<MonthlyWorkflowPendingBranchModel>> asyncData, bool isMobile, {String areaName = 'Area 1'}) {
    final tokens = IcareSurfaceTokens.of(context);
    return asyncData.when(
      loading: () => Padding(
        padding: const EdgeInsets.all(24),
        child: Center(
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
              const SizedBox(width: 12),
              Text('Loading supervised monthly submissions...', style: TextStyle(fontSize: 12.5, color: tokens.textMuted)),
            ],
          ),
        ),
      ),
      error: (err, _) => Padding(
        padding: const EdgeInsets.all(16),
        child: Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: tokens.dangerBg,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: tokens.dangerBorder),
          ),
          child: Row(
            children: [
              Icon(Icons.info_outline, color: tokens.dangerDot, size: 18),
              const SizedBox(width: 10),
              Expanded(child: Text('Failed to load monthly submissions: ${AppErrorDetails.from(err).message}', style: TextStyle(color: tokens.dangerText, fontSize: 12))),
              TextButton(
                onPressed: () => ref.invalidate(amMonthlyWorkflowSubmissionsProvider),
                child: const Text('Retry', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12)),
              ),
            ],
          ),
        ),
      ),
      data: (branches) {
        if (branches.isEmpty) {
          return _buildEmptyQueueCard(
            icon: Icons.assignment_turned_in_outlined,
            title: 'Zero Supervised Submissions Found',
            subtitle: 'No month-end reports have been submitted for verification for this period.',
          );
        }

        final allEndorsed = branches.isNotEmpty && branches.every((b) => b.status == 'AM_VERIFIED' || b.status == 'AREA_SEALED' || b.status == 'ADMIN_LOCKED');
        final isAreaSealed = branches.isNotEmpty && branches.every((b) => b.status == 'AREA_SEALED' || b.status == 'ADMIN_LOCKED');

        return Column(
          children: [
            // Regional Package Sealing Card when all branches are AM_VERIFIED
            if (allEndorsed && !isAreaSealed)
              Container(
                margin: const EdgeInsets.only(bottom: 14),
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: tokens.successBg,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: tokens.successBorder),
                ),
                child: Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: tokens.isDark ? tokens.surface : const Color(0xFFDCFCE7),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Icon(Icons.verified, color: tokens.successText, size: 24),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('All $areaName Branches Endorsed', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 14, color: tokens.successText)),
                          const SizedBox(height: 2),
                          Text(
                            'All assigned branches have completed Area Manager review. Seal the consolidated regional package for Executive Admin archival.',
                            style: TextStyle(fontSize: 12, color: tokens.textSecondary),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 12),
                    ElevatedButton.icon(
                      onPressed: _isProcessing ? null : () => _handleSealAreaMonthlyPackage(areaName),
                      icon: const Icon(Icons.lock, size: 14, color: Colors.white),
                      label: Text('Seal $areaName Month-End', style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.bold)),
                      style: ElevatedButton.styleFrom(backgroundColor: tokens.brandPrimaryDark, foregroundColor: Colors.white),
                    ),
                  ],
                ),
              )
            else if (isAreaSealed)
              Container(
                margin: const EdgeInsets.only(bottom: 14),
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: tokens.infoBg,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: tokens.infoBorder),
                ),
                child: Row(
                  children: [
                    Icon(Icons.folder_special, color: tokens.infoDot, size: 20),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        'Regional month-end package is sealed and submitted to Executive Admin for institutional archival.',
                        style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: tokens.infoText),
                      ),
                    ),
                  ],
                ),
              ),

            // Branch Submissions List
            ...branches.map((b) => _buildMonthlyBranchSubmissionCard(b, isMobile)),
          ],
        );
      },
    );
  }

  Widget _buildMonthlyBranchSubmissionCard(MonthlyWorkflowPendingBranchModel b, bool isMobile) {
    final tokens = IcareSurfaceTokens.of(context);
    Color pillBg;
    Color pillColor;
    String pillText;
    IconData icon;
    Color iconColor;

    switch (b.status) {
      case 'BM_SUBMITTED':
        pillBg = tokens.warningBg;
        pillColor = tokens.warningText;
        pillText = 'SUBMITTED FOR SIGN-OFF';
        icon = Icons.pending_actions;
        iconColor = tokens.warningDot;
        break;
      case 'AM_VERIFIED':
        pillBg = tokens.successBg;
        pillColor = tokens.successText;
        pillText = 'ENDORSED';
        icon = Icons.check_circle;
        iconColor = tokens.successDot;
        break;
      case 'RETURNED_FOR_CORRECTION':
        pillBg = tokens.dangerBg;
        pillColor = tokens.dangerText;
        pillText = 'RETURNED WITH QUERIES';
        icon = Icons.assignment_return;
        iconColor = tokens.dangerDot;
        break;
      case 'AREA_SEALED':
        pillBg = tokens.infoBg;
        pillColor = tokens.infoText;
        pillText = 'AREA SEALED';
        icon = Icons.folder_special;
        iconColor = tokens.infoDot;
        break;
      case 'ADMIN_LOCKED':
        pillBg = tokens.neutralBg;
        pillColor = tokens.neutralText;
        pillText = 'ARCHIVED';
        icon = Icons.lock;
        iconColor = tokens.neutralText;
        break;
      default: // DRAFT
        pillBg = tokens.surfaceHover;
        pillColor = tokens.textSecondary;
        pillText = 'DRAFT (OPEN)';
        icon = Icons.edit_note;
        iconColor = tokens.textSecondary;
        break;
    }

    final isSubmitted = b.status == 'BM_SUBMITTED';
    final innerPillBg = (isSubmitted && tokens.isDark) ? tokens.surface : pillBg;

    if (isMobile) {
      return Container(
        margin: const EdgeInsets.only(bottom: 12),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: tokens.surfaceSubtle,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: isSubmitted ? tokens.warningBorder : tokens.borderSubtle),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(6),
                      decoration: BoxDecoration(color: pillBg, borderRadius: BorderRadius.circular(6)),
                      child: Icon(icon, color: iconColor, size: 16),
                    ),
                    const SizedBox(width: 8),
                    Text(b.branchName, style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14, color: tokens.textPrimary)),
                  ],
                ),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(color: pillBg, borderRadius: BorderRadius.circular(4)),
                  child: Text(pillText, style: TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: pillColor)),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              'BM: ${b.bmName ?? "Unassigned"}${b.submittedAt != null ? " • Submitted: ${(b.submittedAt!.length > 10 ? b.submittedAt!.substring(0, 10) : b.submittedAt!)}" : ""}',
              style: TextStyle(fontSize: 11.5, color: tokens.textMuted),
            ),
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(color: tokens.surface, borderRadius: BorderRadius.circular(6), border: Border.all(color: tokens.borderSubtle)),
              child: Column(
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text('Collections: ${CurrencyFormatter.format(b.collections)}', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: tokens.textPrimary)),
                      Text('Vault Cash: ${CurrencyFormatter.format(b.vaultCash)}', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: tokens.textPrimary)),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text('Active Credit: ${CurrencyFormatter.format(b.closingCredit)}', style: TextStyle(fontSize: 11.5, color: tokens.infoText, fontWeight: FontWeight.bold)),
                      Text(
                        b.isGlBalanced ? 'Ledger Balanced' : 'Ledger Unbalanced',
                        style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.bold, color: b.isGlBalanced ? tokens.successText : tokens.dangerText),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            if (b.amQueryNotes != null && b.amQueryNotes!.isNotEmpty && b.status == 'RETURNED_FOR_CORRECTION') ...[
              const SizedBox(height: 6),
              Text('Query: ${b.amQueryNotes}', style: TextStyle(fontSize: 11, color: tokens.dangerText)),
            ],
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: () {
                      ref.read(reportsTargetBranchProvider.notifier).state = b.branchName;
                      ref.read(reportsTargetTabProvider.notifier).state = 0;
                      ref.read(activeCoPageProvider.notifier).state = 'Reports & Export';
                    },
                    icon: const Icon(Icons.visibility_outlined, size: 14),
                    label: const Text('Review Books', style: TextStyle(fontSize: 11.5)),
                  ),
                ),
                if (isSubmitted) ...[
                  const SizedBox(width: 8),
                  Expanded(
                    child: OutlinedButton(
                      onPressed: _isProcessing ? null : () => _handleAmReturnSubmission(b),
                      style: OutlinedButton.styleFrom(foregroundColor: tokens.dangerText, side: BorderSide(color: tokens.dangerBorder)),
                      child: const Text('Query', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.bold)),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: ElevatedButton(
                      onPressed: _isProcessing ? null : () => _handleAmEndorseSubmission(b),
                      style: ElevatedButton.styleFrom(backgroundColor: tokens.brandPrimaryDark, foregroundColor: Colors.white),
                      child: const Text('Endorse', style: TextStyle(color: Colors.white, fontSize: 11.5, fontWeight: FontWeight.bold)),
                    ),
                  ),
                ],
              ],
            ),
          ],
        ),
      );
    }

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: isSubmitted ? tokens.warningBg : tokens.surfaceSubtle,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: isSubmitted ? tokens.warningBorder : tokens.borderSubtle),
      ),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(color: innerPillBg, borderRadius: BorderRadius.circular(8)),
            child: Icon(icon, color: iconColor, size: 20),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Text(b.branchName, style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14, color: tokens.textPrimary)),
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                      decoration: BoxDecoration(color: innerPillBg, borderRadius: BorderRadius.circular(4)),
                      child: Text(pillText, style: TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: pillColor)),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  'BM: ${b.bmName ?? "Unassigned"}${b.submittedAt != null ? " • Submitted: ${(b.submittedAt!.length > 16 ? b.submittedAt!.substring(0, 16) : b.submittedAt!)}" : ""} | Collections: ${CurrencyFormatter.format(b.collections)} | Vault: ${CurrencyFormatter.format(b.vaultCash)} | Credit: ${CurrencyFormatter.format(b.closingCredit)}',
                  style: TextStyle(fontSize: 12, color: tokens.textMuted),
                ),
                if (b.amQueryNotes != null && b.amQueryNotes!.isNotEmpty && b.status == 'RETURNED_FOR_CORRECTION')
                  Text('Query: ${b.amQueryNotes}', style: TextStyle(fontSize: 11.5, color: tokens.dangerText)),
              ],
            ),
          ),
          const SizedBox(width: 12),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              OutlinedButton.icon(
                onPressed: () {
                  ref.read(reportsTargetBranchProvider.notifier).state = b.branchName;
                  ref.read(reportsTargetTabProvider.notifier).state = 0;
                  ref.read(activeCoPageProvider.notifier).state = 'Reports & Export';
                },
                icon: const Icon(Icons.visibility_outlined, size: 14),
                label: const Text('Review Books', style: TextStyle(fontSize: 11.5)),
              ),
              if (isSubmitted) ...[
                const SizedBox(width: 8),
                OutlinedButton(
                  onPressed: _isProcessing ? null : () => _handleAmReturnSubmission(b),
                  style: OutlinedButton.styleFrom(foregroundColor: tokens.dangerText, side: BorderSide(color: tokens.dangerBorder)),
                  child: const Text('Query', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.bold)),
                ),
                const SizedBox(width: 8),
                ElevatedButton(
                  onPressed: _isProcessing ? null : () => _handleAmEndorseSubmission(b),
                  style: ElevatedButton.styleFrom(backgroundColor: tokens.brandPrimaryDark, foregroundColor: Colors.white),
                  child: const Text('Endorse', style: TextStyle(color: Colors.white, fontSize: 11.5, fontWeight: FontWeight.bold)),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }

  // =========================================================================
  // SECTION 3: BRANCH COMPARATIVE PERFORMANCE MATRIX
  // =========================================================================
  Widget _buildBranchPerformanceMatrix(List<BranchPerformanceItemModel> branches, bool isMobile) {
    final tokens = IcareSurfaceTokens.of(context);
    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: tokens.surface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: tokens.borderSubtle),
        boxShadow: tokens.isDark ? null : const [BoxShadow(color: Color(0x040F172A), blurRadius: 4, offset: Offset(0, 1))],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(6),
                  decoration: BoxDecoration(color: tokens.brandSoftBg, borderRadius: BorderRadius.circular(6)),
                  child: Icon(Icons.table_chart_outlined, size: 16, color: tokens.brandPrimary),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Branch Comparative Performance Matrix',
                    style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800, color: tokens.textPrimary),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  '${branches.length} Supervised',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: tokens.textMuted),
                ),
              ],
            ),
          ),
          Divider(height: 1, color: tokens.borderSubtle),

          if (isMobile)
            Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                children: branches.map((b) => _buildMobileBranchCard(b)).toList(),
              ),
            )
          else
            Padding(
              padding: const EdgeInsets.all(12),
              child: IcareDataTable(
                minWidth: 880,
                columns: [
                  DataColumn(label: Text('Branch Name', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12, color: tokens.textPrimary))),
                  DataColumn(label: Text('Branch Manager', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12, color: tokens.textPrimary))),
                  DataColumn(label: Text('Expected (₦)', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12, color: tokens.textPrimary))),
                  DataColumn(label: Text('Collected (₦)', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12, color: tokens.textPrimary))),
                  DataColumn(label: Text('Compliance %', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12, color: tokens.textPrimary))),
                  DataColumn(label: Text('Vault Cash (₦)', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12, color: tokens.textPrimary))),
                  DataColumn(label: Text('PAR %', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12, color: tokens.textPrimary))),
                  DataColumn(label: Text('Status', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12, color: tokens.textPrimary))),
                  DataColumn(label: Text('Actions', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12, color: tokens.textPrimary))),
                ],
                rows: branches.map((b) {
                  final isHealthy = b.compliancePct >= 85.0 && b.cashVariance == 0.0;
                  return DataRow(
                    cells: [
                      DataCell(Text(b.branchName, style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12.5, color: tokens.textPrimary))),
                      DataCell(Text(b.bmName, style: TextStyle(fontSize: 12, color: tokens.textSecondary))),
                      DataCell(Text(CurrencyFormatter.format(b.expectedCollection), style: TextStyle(fontSize: 12, color: tokens.textPrimary, fontFeatures: const [FontFeature.tabularFigures()]))),
                      DataCell(Text(CurrencyFormatter.format(b.collected), style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: tokens.successText, fontFeatures: const [FontFeature.tabularFigures()]))),
                      DataCell(
                        IcareStatusBadge(
                          label: '${b.compliancePct.toStringAsFixed(1)}%',
                          variant: isHealthy ? IcareBadgeVariant.success : IcareBadgeVariant.danger,
                          showDot: false,
                        ),
                      ),
                      DataCell(Text(CurrencyFormatter.format(b.vaultCashAcct1000), style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: tokens.infoText, fontFeatures: const [FontFeature.tabularFigures()]))),
                      DataCell(Text(
                        b.par,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          fontFeatures: const [FontFeature.tabularFigures()],
                          color: classifyParHealth(b.parPct > 0 ? b.parPct : parseParPct(b.par)).textColor(tokens),
                        ),
                      )),
                      DataCell(IcareStatusBadge.fromStatus(b.operationalStatus)),
                      DataCell(
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            OutlinedButton.icon(
                              onPressed: () => _navigateToBranchInspection(b.branchId, b.branchName),
                              icon: const Icon(Icons.search, size: 12),
                              label: const Text('Inspect', style: TextStyle(fontSize: 11)),
                              style: OutlinedButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4)),
                            ),
                            const SizedBox(width: 6),
                            ElevatedButton.icon(
                              onPressed: () => _showBranchHandoverModal(b.branchId, b.branchName),
                              icon: const Icon(Icons.folder_open, size: 12),
                              label: const Text('Reports', style: TextStyle(fontSize: 11)),
                              style: ElevatedButton.styleFrom(backgroundColor: tokens.brandPrimaryDark, foregroundColor: Colors.white, padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4)),
                            ),
                          ],
                        ),
                      ),
                    ],
                  );
                }).toList(),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildMobileBranchCard(BranchPerformanceItemModel b) {
    final tokens = IcareSurfaceTokens.of(context);
    final isHealthy = !b.isClosed && b.compliancePct >= 85.0 && b.cashVariance == 0.0;
    final progress = (b.expectedCollection > 0)
        ? (b.collected / b.expectedCollection).clamp(0.0, 1.0)
        : 0.0;

    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: IcareCard(
        padding: const EdgeInsets.all(14),
        topAccentColor: b.isClosed
            ? tokens.dangerDot
            : (isHealthy ? tokens.successDot : tokens.warningDot),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                  child: Row(
                    children: [
                      Container(
                        width: 32,
                        height: 32,
                        decoration: BoxDecoration(
                          color: tokens.surfaceHover,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Icon(Icons.location_city, color: tokens.textPrimary, size: 16),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              b.branchName,
                              style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w800, color: tokens.textPrimary),
                              overflow: TextOverflow.ellipsis,
                            ),
                            Text(
                              'BM: ${b.bmName}',
                              style: TextStyle(fontSize: 11, color: tokens.textMuted),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Flexible(
                  child: IcareStatusBadge(
                    label: b.operationalStatus,
                    variant: b.isClosed
                        ? IcareBadgeVariant.danger
                        : (isHealthy ? IcareBadgeVariant.success : IcareBadgeVariant.warning),
                  ),
                ),
              ],
            ),
          const SizedBox(height: 12),

          // Collection Progress Bar
          Row(
            children: [
              Expanded(
                child: Text(
                  'Collection: ${CurrencyFormatter.format(b.collected)}',
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                    color: tokens.textPrimary,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                '${b.compliancePct.toStringAsFixed(1)}%',
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w800,
                  color: isHealthy ? tokens.successText : tokens.dangerText,
                ),
              ),
            ],
          ),
          const SizedBox(height: 5),
          ClipRRect(
            borderRadius: BorderRadius.circular(3),
            child: LinearProgressIndicator(
              value: progress,
              minHeight: 5,
              backgroundColor: tokens.surfaceHover,
              valueColor: AlwaysStoppedAnimation<Color>(
                isHealthy ? tokens.successDot : tokens.warningDot,
              ),
            ),
          ),
          const SizedBox(height: 10),

          // 2 mini tiles: Vault Cash & PAR
          Row(
            children: [
              Expanded(
                child: Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: tokens.surfaceSubtle,
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: tokens.borderSubtle),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Vault Cash', style: TextStyle(fontSize: 9.5, color: tokens.textMuted)),
                      const SizedBox(height: 2),
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerLeft,
                        child: Text(
                          CurrencyFormatter.format(b.vaultCashAcct1000),
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.bold,
                            color: tokens.infoText,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: tokens.surfaceSubtle,
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: tokens.borderSubtle),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('PAR %', style: TextStyle(fontSize: 9.5, color: tokens.textMuted)),
                      const SizedBox(height: 2),
                      Text(
                        b.par,
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.bold,
                          color: classifyParHealth(b.parPct > 0 ? b.parPct : parseParPct(b.par)).textColor(tokens),
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),

          // Action buttons
          Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: () => _navigateToBranchInspection(b.branchId, b.branchName),
                  style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 10),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                  ),
                  child: const Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(Icons.search, size: 14),
                      SizedBox(width: 4),
                      Flexible(
                        child: Text(
                          'Inspect',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: ElevatedButton(
                  onPressed: () => _showBranchHandoverModal(b.branchId, b.branchName),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: tokens.brandPrimaryDark,
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 10),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                  ),
                  child: const Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(Icons.folder_open, size: 14, color: Colors.white),
                      SizedBox(width: 4),
                      Flexible(
                        child: Text(
                          'Reports',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 11.5, color: Colors.white, fontWeight: FontWeight.bold),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    ),
    );
  }
}

/// Dedicated stateful bottom sheet that caches the handover future once in initState,
/// preventing touch re-renders, flickering spinners, and mobile layout clipping.
class _BranchHandoverSheet extends ConsumerStatefulWidget {
  final String branchId;
  final String branchName;
  final String businessDate;
  final bool isDialog;
  final void Function(String reportType, String branchName) onNavigate;
  final void Function(String reportType, String branchName) onDownload;
  final bool isProcessing;

  const _BranchHandoverSheet({
    required this.branchId,
    required this.branchName,
    required this.businessDate,
    this.isDialog = false,
    required this.onNavigate,
    required this.onDownload,
    required this.isProcessing,
  });

  @override
  ConsumerState<_BranchHandoverSheet> createState() => _BranchHandoverSheetState();
}

class _BranchHandoverSheetState extends ConsumerState<_BranchHandoverSheet> {
  late Future<BranchHandoverSummaryModel> _handoverFuture;

  @override
  void initState() {
    super.initState();
    _loadHandover();
  }

  void _loadHandover() {
    setState(() {
      _handoverFuture = ref.read(amApiServiceProvider).getBranchHandover(
        branchId: widget.branchId,
        businessDate: widget.businessDate,
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final tokens = IcareSurfaceTokens.of(context);
    final maxH = MediaQuery.of(context).size.height * 0.85;
    return Container(
      constraints: BoxConstraints(maxWidth: 680, maxHeight: maxH),
      decoration: BoxDecoration(
        color: tokens.surfaceElevated,
        borderRadius: widget.isDialog
            ? BorderRadius.circular(14)
            : const BorderRadius.vertical(top: Radius.circular(16)),
      ),
      padding: EdgeInsets.fromLTRB(20, widget.isDialog ? 20 : 12, 20, 20),
      child: FutureBuilder<BranchHandoverSummaryModel>(
        future: _handoverFuture,
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.waiting) {
            return const SingleChildScrollView(
              child: IcareTableSkeleton(rowCount: 4, hasFilterBar: false),
            );
          }
          if (snapshot.hasError) {
            final errDetails = AppErrorDetails.from(snapshot.error);
            return IcareCard(
              padding: const EdgeInsets.all(20),
              topAccentColor: tokens.dangerDot,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.error_outline, size: 36, color: tokens.dangerDot),
                  const SizedBox(height: 10),
                  Text(
                    errDetails.title,
                    textAlign: TextAlign.center,
                    style: TextStyle(color: tokens.dangerText, fontWeight: FontWeight.w800, fontSize: 14.5),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    errDetails.message,
                    textAlign: TextAlign.center,
                    style: TextStyle(color: tokens.textSecondary, fontSize: 12.5),
                  ),
                  const SizedBox(height: 14),
                  ElevatedButton.icon(
                    onPressed: _loadHandover,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: tokens.brandPrimaryDark,
                      foregroundColor: Colors.white,
                    ),
                    icon: const Icon(Icons.refresh, size: 15),
                    label: const Text('Retry'),
                  ),
                ],
              ),
            );
          }
          final handover = snapshot.data!;
          return SingleChildScrollView(
            physics: const BouncingScrollPhysics(),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (!widget.isDialog)
                  Center(
                    child: Container(
                      width: 36,
                      height: 4,
                      margin: const EdgeInsets.only(bottom: 12),
                      decoration: BoxDecoration(
                        color: tokens.borderStrong,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Expanded(
                      child: Row(
                        children: [
                          Icon(Icons.description_outlined, color: tokens.brandPrimary, size: 22),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              'Branch Handover — ${widget.branchName}',
                              style: TextStyle(fontSize: 16.5, fontWeight: FontWeight.bold, color: tokens.textPrimary),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.close),
                      onPressed: () => Navigator.pop(context),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  'Branch Manager: ${handover.bmName} | Date: ${widget.businessDate}',
                  style: TextStyle(fontSize: 12, color: tokens.textMuted),
                ),
                Divider(height: 24, color: tokens.borderSubtle),
                Text(
                  'Available Official Books (Read-Only)',
                  style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.bold, color: tokens.textPrimary),
                ),
                const SizedBox(height: 12),
                ...handover.availableReports.map((rep) => Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: IcareCard(
                        padding: const EdgeInsets.all(12),
                        backgroundColor: tokens.surfaceSubtle,
                        child: LayoutBuilder(
                          builder: (context, constraints) {
                            final isNarrow = constraints.maxWidth < 450;
                            final actionRow = Wrap(
                              spacing: 8,
                              runSpacing: 6,
                              children: [
                                OutlinedButton.icon(
                                  onPressed: () => widget.onNavigate(rep.reportType, widget.branchName),
                                  icon: const Icon(Icons.visibility_outlined, size: 14),
                                  label: const Text('View', style: TextStyle(fontSize: 11.5)),
                                  style: OutlinedButton.styleFrom(
                                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                                  ),
                                ),
                                ElevatedButton.icon(
                                  onPressed: widget.isProcessing
                                      ? null
                                      : () => widget.onDownload(rep.reportType, widget.branchName),
                                  icon: const Icon(Icons.download, size: 14),
                                  label: const Text('Download', style: TextStyle(fontSize: 11.5)),
                                  style: ElevatedButton.styleFrom(
                                    backgroundColor: tokens.brandPrimaryDark,
                                    foregroundColor: Colors.white,
                                    disabledBackgroundColor: tokens.surfaceHover,
                                    disabledForegroundColor: tokens.textMuted,
                                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                                  ),
                                ),
                              ],
                            );

                            if (isNarrow) {
                              return Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      Container(
                                        padding: const EdgeInsets.all(8),
                                        decoration: BoxDecoration(
                                          color: tokens.brandSoftBg,
                                          borderRadius: BorderRadius.circular(6),
                                        ),
                                        child: Icon(Icons.file_present_outlined, color: tokens.brandPrimary, size: 20),
                                      ),
                                      const SizedBox(width: 12),
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment: CrossAxisAlignment.start,
                                          children: [
                                            Text(rep.title, style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold, color: tokens.textPrimary)),
                                            Text(rep.description, style: TextStyle(fontSize: 11, color: tokens.textMuted)),
                                          ],
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 10),
                                  actionRow,
                                ],
                              );
                            }

                            return Row(
                              children: [
                                Container(
                                  padding: const EdgeInsets.all(8),
                                  decoration: BoxDecoration(
                                    color: tokens.brandSoftBg,
                                    borderRadius: BorderRadius.circular(6),
                                  ),
                                  child: Icon(Icons.file_present_outlined, color: tokens.brandPrimary, size: 20),
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(rep.title, style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold, color: tokens.textPrimary)),
                                      Text(rep.description, style: TextStyle(fontSize: 11, color: tokens.textMuted)),
                                    ],
                                  ),
                                ),
                                const SizedBox(width: 10),
                                actionRow,
                              ],
                            );
                          },
                        ),
                      ),
                    )),
              ],
            ),
          );
        },
      ),
    );
  }
}
