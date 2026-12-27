// ignore_for_file: deprecated_member_use, unnecessary_const
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import '../../../core/utils/currency_formatter.dart';
import '../data/datasources/master_cashbook_api_service.dart';
import '../data/models/master_cashbook_models.dart';
import '../../shared/utils/file_download_helper.dart';
import '../../../core/theme/icare_spacing.dart';
import '../../../core/theme/icare_theme_tokens.dart';
import '../../../core/errors/app_error_formatter.dart';
import '../../../core/widgets/icare_skeleton_loader.dart';
import '../../../core/auth/auth_controller.dart';
import '../../../core/auth/auth_state.dart';
import '../../../core/auth/role_utils.dart';
import '../../admin/data/datasources/system_admin_api_service.dart';
import '../../shared/presentation/co_app_scaffold.dart';
import 'package:frontend_flutter/core/theme/icare_motion.dart';
import '../../../core/widgets/icare_card.dart';
import '../../../core/widgets/icare_data_table.dart';
import '../../../core/widgets/icare_fintech_mobile_widgets.dart';
import '../../../core/widgets/icare_grouped_list_card.dart';
import '../../../core/widgets/icare_metric_card.dart';
import '../../../core/widgets/icare_status_badge.dart';
import 'widgets/bm_analytics_charts.dart';

/// Target branch filter passed from external navigation (AM Dashboard, Handover modal, etc.)
final masterCashbookTargetBranchProvider = StateProvider<String?>((ref) => null);

/// Target operational date passed from external navigation (e.g., BM Dashboard Prior-Day Close alert)
final masterCashbookTargetDateProvider = StateProvider<DateTime?>((ref) => null);

/// Riverpod family providers using composite keys to eliminate infinite refetches
final masterDailyCashbookProvider = FutureProvider.family<MasterCashbookDailyData, String>((ref, key) async {
  final parts = key.split('||');
  final date = parts.isNotEmpty && parts[0] != 'null' && parts[0].isNotEmpty ? parts[0] : null;
  final branch = parts.length > 1 && parts[1] != 'null' && parts[1].isNotEmpty ? parts[1] : null;

  final api = ref.watch(masterCashbookApiServiceProvider);
  return api.getMasterCashbookDaily(date: date, branch: branch);
});

final coAggregationProvider = FutureProvider.family<CoAggregationData, String>((ref, key) async {
  final parts = key.split('||');
  final date = parts.isNotEmpty && parts[0] != 'null' && parts[0].isNotEmpty ? parts[0] : null;
  final officer = parts.length > 1 && parts[1] != 'null' && parts[1].isNotEmpty ? parts[1] : null;
  final branch = parts.length > 2 && parts[2] != 'null' && parts[2].isNotEmpty ? parts[2] : null;

  final api = ref.watch(masterCashbookApiServiceProvider);
  return api.getCoAggregation(date: date, officer: officer, branch: branch);
});

final monthlyLedgerProvider = FutureProvider.family<MonthlyLedgerData, String>((ref, key) async {
  final parts = key.split('||');
  final month = int.tryParse(parts[0]) ?? DateTime.now().month;
  final year = int.tryParse(parts[1]) ?? DateTime.now().year;
  final branch = parts.length > 2 && parts[2] != 'null' && parts[2].isNotEmpty ? parts[2] : null;

  final api = ref.watch(masterCashbookApiServiceProvider);
  return api.getMonthlyLedger(month: month, year: year, branch: branch);
});

final masterCashbookAdminBranchesProvider = FutureProvider<List<String>>((ref) async {
  final auth = ref.watch(authControllerProvider);
  final role = auth is AuthStateAuthenticated ? auth.user.role : '';
  if (!IcareRoleUtils.isAdmin(role) &&
      !IcareRoleUtils.isAuditor(role) &&
      !IcareRoleUtils.isDirector(role) &&
      !IcareRoleUtils.isAccountManager(role)) {
    return const <String>[];
  }
  try {
    if (IcareRoleUtils.isAdmin(role)) {
      final raw = await ref.watch(systemAdminApiServiceProvider).listBranches();
      final names = raw
          .where((b) =>
              b['is_active'] != false &&
              b['is_operational'] != false &&
              (b['code']?.toString().trim().toUpperCase() ?? '') != 'HO' &&
              (b['name']?.toString().trim().toLowerCase() ?? '') != 'head office')
          .map((b) => (b['name']?.toString() ?? '').trim())
          .where((n) => n.isNotEmpty)
          .toSet()
          .toList()
        ..sort();
      return names;
    }
    final now = DateTime.now();
    final monthly = await ref
        .watch(masterCashbookApiServiceProvider)
        .getMonthlyLedger(month: now.month, year: now.year);
    return monthly.availableBranches
        .map((n) => n.trim())
        .where((n) => n.isNotEmpty && n.toLowerCase() != 'head office')
        .toList()
      ..sort();
  } catch (_) {
    return const <String>[];
  }
});

/// Branch Manager Master Cashbook & Branch Treasury Workspace.
/// Backed by Vault Cash, Bank Ledger reconciliation, and MasterCashbookProjectionBuilder.
/// Strict Zero-Emoji Governance (Material/SVG Icons only).
class MasterCashbookScreen extends ConsumerStatefulWidget {
  const MasterCashbookScreen({super.key});

  @override
  ConsumerState<MasterCashbookScreen> createState() => _MasterCashbookScreenState();
}

class _MasterCashbookScreenState extends ConsumerState<MasterCashbookScreen> with SingleTickerProviderStateMixin {
  late TabController _tabController;

  bool get _isAmRole {
    final auth = ref.watch(authControllerProvider);
    final user = auth is AuthStateAuthenticated ? auth.user : null;
    final role = (user?.role ?? '').trim().toLowerCase();
    return role == 'area manager' || role == 'am';
  }

  bool get _isAdminRole {
    final auth = ref.watch(authControllerProvider);
    final user = auth is AuthStateAuthenticated ? auth.user : null;
    return IcareRoleUtils.isAdmin(user?.role) ||
        IcareRoleUtils.isAuditor(user?.role) ||
        IcareRoleUtils.isDirector(user?.role) ||
        IcareRoleUtils.isAccountManager(user?.role);
  }

  bool get _isAm => _isAmRole || _isAdminRole;

  void _changeActiveBranch(String newBranch) {
    setState(() {
      _selectedBranchTab1 = newBranch;
      _selectedBranchTab2 = newBranch;
      _selectedBranchTab3 = newBranch;
      _selectedOfficerTab2 = null;
      _lastLoadedTab1Key = null;
    });
  }

  void _changeOperationalDate(DateTime dt) {
    setState(() {
      _selectedDateTab1 = dt;
      _selectedDateTab2 = dt;
      _lastLoadedTab1Key = null;
    });
  }

  // Shared Operational Date & Branch state
  String? _selectedBranchTab1;
  DateTime _selectedDateTab1 = DateTime.now();

  // Tab 1 (Treasury & Bank Ops) append-only form state
  int _treasuryActionTab = 0; // 0: Bank Deposit, 1: Local Cash Expense, 2: Bank Withdrawal Request, 3: Bank Funding In
  String _depositOfficer = '';
  String _depositBankCode = '1051';
  final TextEditingController _depAmtCtrl = TextEditingController();
  final TextEditingController _depRefCtrl = TextEditingController();
  final TextEditingController _depReasonCtrl = TextEditingController();

  String _expenseOfficer = '';
  String? _expenseSubCode;
  final TextEditingController _expAmtCtrl = TextEditingController();
  final TextEditingController _expRefCtrl = TextEditingController();
  final TextEditingController _expReasonCtrl = TextEditingController();

  String _wdCategory = 'BANK_OFFICE_EXPENSE';
  String? _wdSubCode;
  String _wdBankCode = '1051';
  final TextEditingController _wdAmtCtrl = TextEditingController();
  final TextEditingController _wdBeneficiaryCtrl = TextEditingController();
  final TextEditingController _wdRefCtrl = TextEditingController();
  final TextEditingController _wdReasonCtrl = TextEditingController();

  String _fundingSource = 'HO_TRANSFER_IN';
  String _fundingBankCode = '1051';
  final TextEditingController _fundAmtCtrl = TextEditingController();
  final TextEditingController _fundRefCtrl = TextEditingController();
  final TextEditingController _fundReasonCtrl = TextEditingController();

  // Tab 1 Reversal Flagging
  String? _selectedTreasuryTxId;
  final TextEditingController _treasuryRevReasonCtrl = TextEditingController();

  // Tab 2 state (CO Cashbooks)
  DateTime _selectedDateTab2 = DateTime.now();
  String? _selectedOfficerTab2;
  String? _selectedBranchTab2;

  // Tab 3 state (Monthly Ledger)
  int _selectedMonth = DateTime.now().month;
  int _selectedYear = DateTime.now().year;
  String? _selectedBranchTab3;

  // UI Modernization & Responsive View States
  bool _tab1HideZeroRows = true;
  int _tab1TAccountTab = 0; // 0: Dual Columns / Both, 1: Inflows Only, 2: Outflows Only
  bool _tab1UseSpreadsheet = false;
  bool _tab2HideZeroRows = true;
  bool _tab2UseSpreadsheet = false;
  int _tab2TAccountTab = 0; // 0: Dual Columns / Both, 1: Inflows Only, 2: Outflows Only
  bool _tab3DailyFeedView = true;

  // Banner & submitting states
  String? _bannerMessage;
  String _bannerSeverity = 'success';
  IconData _bannerIcon = Icons.check_circle_outline;

  bool _isSubmittingTreasury = false;
  bool _isSubmittingReversal = false;
  bool _isExecutingEod = false;
  bool _isDownloadingExcel = false;
  String? _lastLoadedTab1Key;
  MasterCashbookDailyData? _lastLoadedTab1Data;

  @override
  void initState() {
    super.initState();
    final targetBranch = ref.read(masterCashbookTargetBranchProvider);
    if (targetBranch != null) {
      _selectedBranchTab1 = targetBranch;
      _selectedBranchTab2 = targetBranch;
      _selectedBranchTab3 = targetBranch;
    }
    final targetDate = ref.read(masterCashbookTargetDateProvider);
    if (targetDate != null) {
      _selectedDateTab1 = targetDate;
      _selectedDateTab2 = targetDate;
      _lastLoadedTab1Key = null;
    }
    Future.microtask(() {
      if (mounted) {
        ref.read(masterCashbookTargetBranchProvider.notifier).state = null;
        ref.read(masterCashbookTargetDateProvider.notifier).state = null;
      }
    });
    _tabController = TabController(length: 4, vsync: this);
    _tabController.addListener(() {
      if (!_tabController.indexIsChanging && mounted) {
        setState(() {});
      }
    });
  }

  @override
  void dispose() {
    _tabController.dispose();
    _depAmtCtrl.dispose();
    _depRefCtrl.dispose();
    _depReasonCtrl.dispose();
    _expAmtCtrl.dispose();
    _expRefCtrl.dispose();
    _expReasonCtrl.dispose();
    _wdAmtCtrl.dispose();
    _wdBeneficiaryCtrl.dispose();
    _wdRefCtrl.dispose();
    _wdReasonCtrl.dispose();
    _fundAmtCtrl.dispose();
    _fundRefCtrl.dispose();
    _fundReasonCtrl.dispose();
    _treasuryRevReasonCtrl.dispose();
    super.dispose();
  }

  void _showBanner(String message, String severity, IconData icon) {
    if (!mounted) return;
    setState(() {
      _bannerMessage = message;
      _bannerSeverity = severity;
      _bannerIcon = icon;
    });
    Future.delayed(const Duration(seconds: 5), () {
      if (mounted && _bannerMessage == message) {
        setState(() => _bannerMessage = null);
      }
    });
  }

  String _formatDate(DateTime dt) => DateFormat('yyyy-MM-dd').format(dt);
  String _formatCurrency(double val) => CurrencyFormatter.format(val);

  String _formatLedgerCell(double val) {
    if (val == 0.0) return '0';
    return NumberFormat('#,##0').format(val);
  }

  String _formatIntegerCurrency(double val) {
    return '₦${NumberFormat('#,##0').format(val)}';
  }

  Future<void> _handleDownloadExcel(String branch) async {
    setState(() => _isDownloadingExcel = true);
    try {
      final bytes = await ref.read(masterCashbookApiServiceProvider).downloadMonthlyLedgerExcel(
        _selectedMonth,
        _selectedYear,
        branch,
      );
      final monthName = DateFormat('MMMM').format(DateTime(_selectedYear, _selectedMonth, 1));
      final fileName = 'ICARE_Master_Cashbook_${branch}_${monthName}_$_selectedYear.xlsx';
      downloadBlobFile(bytes, fileName, 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet');
      _showBanner('Downloaded $fileName successfully', 'success', Icons.check_circle_outline);
    } catch (e) {
      _showBanner('Failed to download Excel ledger: ${AppErrorDetails.from(e).message}', 'error', Icons.error_outline);
    } finally {
      setState(() => _isDownloadingExcel = false);
    }
  }

  void _invalidateTreasuryProviders() {
    _lastLoadedTab1Key = null;
    ref.invalidate(masterDailyCashbookProvider);
    ref.invalidate(coAggregationProvider);
    ref.invalidate(monthlyLedgerProvider);
    ref.read(globalRefreshSignalProvider.notifier).state++;
  }

  // ==========================================
  // TREASURY & CASH EXPENSE ACTIONS
  // ==========================================

  Future<void> _handlePostBankDeposit(MasterCashbookDailyData data) async {
    if (!data.isOpen) {
      _showBanner('Cannot post bank deposit: Operational Activity Suspended (${data.openReason}).', 'error', Icons.error_outline);
      return;
    }
    final amt = double.tryParse(_depAmtCtrl.text.replaceAll(',', '').trim()) ?? 0.0;
    final reason = _depReasonCtrl.text.trim();
    final refTxt = _depRefCtrl.text.trim();
    if (amt <= 0) {
      _showBanner('Enter a valid deposit amount greater than zero.', 'warning', Icons.warning_amber_rounded);
      return;
    }
    if (reason.length < 3) {
      _showBanner('Provide a clear narration for the bank deposit.', 'warning', Icons.warning_amber_rounded);
      return;
    }

    setState(() => _isSubmittingTreasury = true);
    try {
      final api = ref.read(masterCashbookApiServiceProvider);
      final res = await api.postBankDeposit(
        date: data.date,
        amount: amt,
        reason: reason,
        officer: _depositOfficer.isEmpty ? null : _depositOfficer,
        reference: refTxt.isEmpty ? null : refTxt,
        branch: _selectedBranchTab1,
        bankAccountCode: _depositBankCode,
      );
      _depAmtCtrl.clear();
      _depRefCtrl.clear();
      _depReasonCtrl.clear();
      _showBanner(res['message'] ?? 'Vault-to-Bank deposit posted and reconciled.', 'success', Icons.check_circle_outline);
      _invalidateTreasuryProviders();
    } catch (e) {
      _showBanner('Bank deposit failed: ${AppErrorDetails.from(e).message}', 'error', Icons.error_outline);
    } finally {
      if (mounted) setState(() => _isSubmittingTreasury = false);
    }
  }

  Future<void> _handlePostCashExpense(MasterCashbookDailyData data) async {
    if (!data.isOpen) {
      _showBanner('Cannot record local cash expense: Operational Activity Suspended (${data.openReason}).', 'error', Icons.error_outline);
      return;
    }
    final amt = double.tryParse(_expAmtCtrl.text.replaceAll(',', '').trim()) ?? 0.0;
    final reason = _expReasonCtrl.text.trim();
    final refTxt = _expRefCtrl.text.trim();
    if (amt <= 0) {
      _showBanner('Enter a valid expense amount greater than zero.', 'warning', Icons.warning_amber_rounded);
      return;
    }
    if (reason.length < 5) {
      _showBanner('Provide a clear operational reason (at least 5 characters).', 'warning', Icons.warning_amber_rounded);
      return;
    }

    setState(() => _isSubmittingTreasury = true);
    try {
      final api = ref.read(masterCashbookApiServiceProvider);
      final res = await api.postCashExpense(
        date: data.date,
        amount: amt,
        reason: reason,
        officer: _expenseOfficer.isEmpty ? null : _expenseOfficer,
        reference: refTxt.isEmpty ? null : refTxt,
        branch: _selectedBranchTab1,
        subAccountCode: _expenseSubCode,
      );
      _expAmtCtrl.clear();
      _expRefCtrl.clear();
      _expReasonCtrl.clear();
      setState(() => _expenseSubCode = null);
      _showBanner(res['message'] ?? 'Local physical cash expense authorized and posted.', 'success', Icons.check_circle_outline);
      _invalidateTreasuryProviders();
    } catch (e) {
      _showBanner('Local cash expense failed: ${AppErrorDetails.from(e).message}', 'error', Icons.error_outline);
    } finally {
      if (mounted) setState(() => _isSubmittingTreasury = false);
    }
  }

  Future<void> _handleSubmitBankWithdrawal(MasterCashbookDailyData data) async {
    if (!data.isOpen) {
      _showBanner('Cannot submit withdrawal request: Operational Activity Suspended (${data.openReason}).', 'error', Icons.error_outline);
      return;
    }
    final amt = double.tryParse(_wdAmtCtrl.text.replaceAll(',', '').trim()) ?? 0.0;
    final reason = _wdReasonCtrl.text.trim();
    final benTxt = _wdBeneficiaryCtrl.text.trim();
    final refTxt = _wdRefCtrl.text.trim();
    if (amt <= 0) {
      _showBanner('Enter a valid withdrawal amount greater than zero.', 'warning', Icons.warning_amber_rounded);
      return;
    }
    if (reason.length < 5) {
      _showBanner('Provide a clear operational justification (at least 5 characters) for Area Manager review.', 'warning', Icons.warning_amber_rounded);
      return;
    }

    setState(() => _isSubmittingTreasury = true);
    try {
      final api = ref.read(masterCashbookApiServiceProvider);
      final res = await api.submitBankWithdrawalRequest(
        date: data.date,
        category: _wdCategory,
        amount: amt,
        reason: reason,
        beneficiary: benTxt.isEmpty ? null : benTxt,
        reference: refTxt.isEmpty ? null : refTxt,
        branch: _selectedBranchTab1,
        subAccountCode: _wdSubCode,
        bankAccountCode: _wdBankCode,
      );
      _wdAmtCtrl.clear();
      _wdBeneficiaryCtrl.clear();
      _wdRefCtrl.clear();
      _wdReasonCtrl.clear();
      setState(() => _wdSubCode = null);
      _showBanner(res['message'] ?? 'Branch bank withdrawal request submitted for Area Manager approval.', 'success', Icons.check_circle_outline);
      _invalidateTreasuryProviders();
    } catch (e) {
      _showBanner('Bank withdrawal request failed: ${AppErrorDetails.from(e).message}', 'error', Icons.error_outline);
    } finally {
      if (mounted) setState(() => _isSubmittingTreasury = false);
    }
  }

  Future<void> _handlePostBankFundingIn(MasterCashbookDailyData data) async {
    if (!data.isOpen) {
      _showBanner('Cannot record bank funding: Operational Activity Suspended (${data.openReason}).', 'error', Icons.error_outline);
      return;
    }
    final amt = double.tryParse(_fundAmtCtrl.text.replaceAll(',', '').trim()) ?? 0.0;
    final reason = _fundReasonCtrl.text.trim();
    final refTxt = _fundRefCtrl.text.trim();
    if (amt <= 0) {
      _showBanner('Enter a valid funding amount greater than zero.', 'warning', Icons.warning_amber_rounded);
      return;
    }
    if (reason.length < 3) {
      _showBanner('Provide a clear reason or source narration.', 'warning', Icons.warning_amber_rounded);
      return;
    }

    setState(() => _isSubmittingTreasury = true);
    try {
      final api = ref.read(masterCashbookApiServiceProvider);
      final res = await api.postBankFundingIn(
        date: data.date,
        sourceType: _fundingSource,
        amount: amt,
        reason: reason,
        reference: refTxt.isEmpty ? null : refTxt,
        branch: _selectedBranchTab1,
        bankAccountCode: _fundingBankCode,
      );
      _fundAmtCtrl.clear();
      _fundRefCtrl.clear();
      _fundReasonCtrl.clear();
      _showBanner(res['message'] ?? 'Branch bank funding receipt recorded.', 'success', Icons.check_circle_outline);
      _invalidateTreasuryProviders();
    } catch (e) {
      _showBanner('Bank funding entry failed: ${AppErrorDetails.from(e).message}', 'error', Icons.error_outline);
    } finally {
      if (mounted) setState(() => _isSubmittingTreasury = false);
    }
  }

  Future<void> _handleApproveCoExpense(BranchTreasuryRequestData req, String? branch) async {
    final amtStr = CurrencyFormatter.format(req.amount);
    final confirm = await showIcareAdaptiveSheet<bool>(
      context: context,
      fitContent: true,
      desktopConstraints: const BoxConstraints(maxWidth: 460, maxHeight: 500),
      builder: (ctx, isDialog) {
        final tokens = IcareSurfaceTokens.of(ctx);
        return Material(
          color: tokens.surfaceElevated,
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Approve Field Cash Expense', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: tokens.textPrimary)),
                const SizedBox(height: 10),
                Text(
                  'Approve $amtStr local cash expense submitted by ${req.officerName ?? req.requestedByName} for ${req.postingDate}?',
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: tokens.textPrimary),
                ),
                const SizedBox(height: 6),
                Text('Reason: ${req.reason}', style: TextStyle(fontSize: 12.5, color: tokens.textSecondary)),
                if (req.reference != null && req.reference!.isNotEmpty)
                  Text('Reference: ${req.reference}', style: TextStyle(fontSize: 12, color: tokens.textMuted)),
                const SizedBox(height: 16),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Cancel')),
                    const SizedBox(width: 8),
                    ElevatedButton(
                      onPressed: () => Navigator.of(ctx).pop(true),
                      style: ElevatedButton.styleFrom(backgroundColor: tokens.brandPrimaryDark, foregroundColor: Colors.white),
                      child: const Text('Approve & Post', style: TextStyle(fontWeight: FontWeight.w700)),
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
    if (confirm != true) return;

    setState(() => _isSubmittingTreasury = true);
    try {
      final api = ref.read(masterCashbookApiServiceProvider);
      final res = await api.approveCoCashExpense(requestId: req.id, branch: branch);
      _showBanner(res['message'] ?? 'Field cash expense approved and posted.', 'success', Icons.check_circle_outline);
      _invalidateTreasuryProviders();
    } catch (e) {
      _showBanner('Expense approval failed: ${AppErrorDetails.from(e).message}', 'error', Icons.error_outline);
    } finally {
      if (mounted) setState(() => _isSubmittingTreasury = false);
    }
  }

  Future<void> _handleRejectCoExpense(BranchTreasuryRequestData req, String? branch) async {
    final notesCtrl = TextEditingController();
    final confirm = await showIcareDialog<bool>(
      context: context,
      builder: (ctx) {
        final tokens = IcareSurfaceTokens.of(ctx);
        return AlertDialog(
          backgroundColor: tokens.surfaceElevated,
          title: Text('Reject Field Cash Expense', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16, color: tokens.dangerText)),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Decline ${CurrencyFormatter.format(req.amount)} cash expense submitted by ${req.officerName ?? req.requestedByName}?',
                style: TextStyle(fontSize: 13, color: tokens.textSecondary),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: notesCtrl,
                maxLines: 3,
                decoration: InputDecoration(
                  labelText: 'Rejection Reason',
                  hintText: 'State why this expense request was rejected...',
                  filled: true,
                  fillColor: tokens.surfaceSubtle,
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                ),
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Cancel')),
            ElevatedButton(
              onPressed: () {
                if (notesCtrl.text.trim().length < 3) return;
                Navigator.of(ctx).pop(true);
              },
              style: ElevatedButton.styleFrom(backgroundColor: tokens.dangerDot, foregroundColor: Colors.white),
              child: const Text('Confirm Reject', style: TextStyle(fontWeight: FontWeight.w700)),
            ),
          ],
        );
      },
    );
    final notes = notesCtrl.text.trim();
    notesCtrl.dispose();
    if (confirm != true || notes.isEmpty) return;

    setState(() => _isSubmittingTreasury = true);
    try {
      final api = ref.read(masterCashbookApiServiceProvider);
      final res = await api.rejectCoCashExpense(requestId: req.id, notes: notes, branch: branch);
      _showBanner(res['message'] ?? 'Field cash expense rejected.', 'info', Icons.info_outline);
      _invalidateTreasuryProviders();
    } catch (e) {
      _showBanner('Expense rejection failed: ${AppErrorDetails.from(e).message}', 'error', Icons.error_outline);
    } finally {
      if (mounted) setState(() => _isSubmittingTreasury = false);
    }
  }

  Future<void> _handleApproveReversal(MasterPendingReversalData req) async {
    final amtStr = CurrencyFormatter.format(req.amount);
    final confirm = await showIcareAdaptiveSheet<bool>(
      context: context,
      fitContent: true,
      desktopConstraints: const BoxConstraints(maxWidth: 460, maxHeight: 540),
      builder: (ctx, isDialog) {
        final tokens = IcareSurfaceTokens.of(ctx);
        return Material(
          color: tokens.surfaceElevated,
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (!isDialog)
                  Center(
                    child: Container(
                      width: 36,
                      height: 4,
                      margin: const EdgeInsets.only(bottom: 14),
                      decoration: BoxDecoration(
                        color: tokens.borderStrong,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),
                Row(
                  children: [
                    Icon(Icons.assignment_turned_in_outlined, size: 20, color: tokens.brandPrimary),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Confirm Reversal — [${req.recordType}]',
                        style: TextStyle(fontWeight: FontWeight.w800, fontSize: 16, color: tokens.textPrimary),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                if (req.clientName != null && req.clientName!.isNotEmpty) ...[
                  Text(
                    'Client / Entity: ${req.clientName!} ${req.clientCode != null && req.clientCode!.isNotEmpty ? "(${req.clientCode})" : ""}',
                    style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: tokens.textPrimary),
                  ),
                  const SizedBox(height: 4),
                ],
                Text(
                  'Amount to Reverse: $amtStr',
                  style: bmTabularStyle(fontSize: 14, fontWeight: FontWeight.w700, color: tokens.dangerText),
                ),
                const SizedBox(height: 6),
                Text('Reason: ${req.reason}', style: TextStyle(fontSize: 12, fontStyle: FontStyle.italic, color: tokens.textSecondary)),
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: tokens.warningBg,
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: tokens.warningBorder),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(Icons.info_outline, size: 16, color: tokens.warningDot),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'Approving this reversal will deduct $amtStr from Vault Cash. Ensure physical cash has been counted and aligned.',
                          style: TextStyle(fontSize: 11.5, color: tokens.warningText),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 18),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
                    const SizedBox(width: 8),
                    ElevatedButton(
                      onPressed: () => Navigator.pop(ctx, true),
                      style: ElevatedButton.styleFrom(backgroundColor: tokens.brandPrimaryDark, foregroundColor: Colors.white),
                      child: const Text('Approve Reversal', style: TextStyle(fontWeight: FontWeight.w700)),
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );

    if (confirm != true) return;

    try {
      final api = ref.read(masterCashbookApiServiceProvider);
      final res = await api.approveReversal(req.id);
      _showBanner(
        res['message'] ?? 'Reversal approved and posted cleanly!',
        'success',
        Icons.check_circle_outline,
      );
      ref.invalidate(masterDailyCashbookProvider);
    } catch (e) {
      _showBanner(
        'Approval failed: ${AppErrorDetails.from(e).message}',
        'error',
        Icons.error_outline,
      );
    }
  }

  Future<void> _handleRejectReversal(MasterPendingReversalData req) async {
    final confirm = await showIcareAdaptiveSheet<bool>(
      context: context,
      fitContent: true,
      desktopConstraints: const BoxConstraints(maxWidth: 440, maxHeight: 420),
      builder: (ctx, isDialog) {
        final tokens = IcareSurfaceTokens.of(ctx);
        final dangerFill = tokens.isDark ? tokens.dangerBorder : tokens.dangerText;
        return Material(
          color: tokens.surfaceElevated,
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (!isDialog)
                  Center(
                    child: Container(
                      width: 36,
                      height: 4,
                      margin: const EdgeInsets.only(bottom: 14),
                      decoration: BoxDecoration(
                        color: tokens.borderStrong,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),
                Text(
                  'Reject Reversal Request',
                  style: TextStyle(fontWeight: FontWeight.w800, fontSize: 16, color: tokens.textPrimary),
                ),
                const SizedBox(height: 10),
                Text(
                  'Are you sure you want to reject this reversal request for [${req.recordType}] (Ref: #${req.recordId.length > 8 ? req.recordId.substring(0, 8) : req.recordId})?',
                  style: TextStyle(fontSize: 13, color: tokens.textSecondary),
                ),
                const SizedBox(height: 18),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
                    const SizedBox(width: 8),
                    ElevatedButton(
                      onPressed: () => Navigator.pop(ctx, true),
                      style: ElevatedButton.styleFrom(backgroundColor: dangerFill, foregroundColor: Colors.white),
                      child: const Text('Reject Request', style: TextStyle(fontWeight: FontWeight.w700)),
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );

    if (confirm != true) return;

    try {
      final api = ref.read(masterCashbookApiServiceProvider);
      final res = await api.rejectReversal(req.id);
      _showBanner(
        res['message'] ?? 'Reversal rejected.',
        'info',
        Icons.info_outline,
      );
      ref.invalidate(masterDailyCashbookProvider);
    } catch (e) {
      _showBanner(
        'Rejection failed: ${AppErrorDetails.from(e).message}',
        'error',
        Icons.error_outline,
      );
    }
  }

  Future<void> _handleFlagTreasuryReversal() async {
    if (_selectedTreasuryTxId == null || _selectedTreasuryTxId!.isEmpty) {
      _showBanner('Please select a Treasury Entry to flag.', 'warning', Icons.warning_amber);
      return;
    }
    final reason = _treasuryRevReasonCtrl.text.trim();
    if (reason.isEmpty) {
      _showBanner('Please provide a reason for the reversal.', 'warning', Icons.warning_amber);
      return;
    }

    setState(() => _isSubmittingReversal = true);
    try {
      final api = ref.read(masterCashbookApiServiceProvider);
      final res = await api.flagTreasuryReversal(_selectedTreasuryTxId!, reason);
      _showBanner(
        res['message'] ?? 'Treasury reversal request submitted!',
        'success',
        Icons.check_circle_outline,
      );
      _treasuryRevReasonCtrl.clear();
      setState(() => _selectedTreasuryTxId = null);
      ref.invalidate(masterDailyCashbookProvider);
    } catch (e) {
      _showBanner(
        'Failed to submit request: ${AppErrorDetails.from(e).message}',
        'error',
        Icons.error_outline,
      );
    } finally {
      setState(() => _isSubmittingReversal = false);
    }
  }

  // ==========================================
  // TAB 2 ACTIONS
  // ==========================================

  Future<void> _handleExecuteEod(String dateStr, {String? reasonTag, String? notes}) async {
    setState(() => _isExecutingEod = true);
    try {
      final api = ref.read(masterCashbookApiServiceProvider);
      final res = await api.executeEodClose(dateStr, reasonTag: reasonTag, notes: notes);
      _showBanner(
        res['message'] ?? 'Successfully executed Day Close! Operational date advanced.',
        'success',
        Icons.check_circle_outline,
      );
      ref.invalidate(coAggregationProvider);
      ref.invalidate(masterDailyCashbookProvider);
      ref.invalidate(monthlyLedgerProvider);
      ref.read(globalRefreshSignalProvider.notifier).state++;
    } catch (e) {
      _showBanner(
        'EOD Day Close failed: ${AppErrorDetails.from(e).message}',
        'error',
        Icons.error_outline,
      );
    } finally {
      setState(() => _isExecutingEod = false);
    }
  }

  List<String> _getAvailableBranches() {
    final auth = ref.read(authControllerProvider);
    final user = auth is AuthStateAuthenticated ? auth.user : null;
    final role = (user?.role ?? '').trim().toLowerCase();
    final isAm = role == 'area manager' || role == 'am';
    if (IcareRoleUtils.isAdmin(user?.role) ||
        IcareRoleUtils.isAuditor(user?.role) ||
        IcareRoleUtils.isDirector(user?.role) ||
        IcareRoleUtils.isAccountManager(user?.role)) {
      final adminBranches = ref.watch(masterCashbookAdminBranchesProvider).valueOrNull ?? const <String>[];
      if (adminBranches.isNotEmpty) return adminBranches;
      final b = (user?.branch ?? '').trim();
      return (b.isNotEmpty && b.toLowerCase() != 'head office') ? [b] : <String>[];
    }
    if (isAm) {
      return user?.assignedBranches.isNotEmpty == true ? user!.assignedBranches : <String>[];
    }
    final b = (user?.branch ?? '').trim();
    return (b.isNotEmpty && b.toLowerCase() != 'head office') ? [b] : <String>[];
  }

  @override
  Widget build(BuildContext context) {
    // Reactive listener for target branch when already mounted
    ref.listen<String?>(masterCashbookTargetBranchProvider, (prev, next) {
      if (next != null) {
        _changeActiveBranch(next);
        Future.microtask(() {
          if (mounted) ref.read(masterCashbookTargetBranchProvider.notifier).state = null;
        });
      }
    });

    // Reactive listener for target operational date when already mounted
    ref.listen<DateTime?>(masterCashbookTargetDateProvider, (prev, next) {
      if (next != null) {
        setState(() {
          _selectedDateTab1 = next;
          _selectedDateTab2 = next;
          _lastLoadedTab1Key = null;
        });
        Future.microtask(() {
          if (mounted) ref.read(masterCashbookTargetDateProvider.notifier).state = null;
        });
      }
    });

    ref.listen<int>(globalRefreshSignalProvider, (prev, next) {
      if (prev != next) {
        _lastLoadedTab1Key = null;
      }
    });

    // Ensure Head Office institutional users start on first operational branch when loaded asynchronously
    if (_isAdminRole &&
        (_selectedBranchTab1 == null ||
            _selectedBranchTab1!.isEmpty ||
            _selectedBranchTab1 == 'Head Office')) {
      final avail = _getAvailableBranches();
      if (avail.isNotEmpty && avail.first != 'Head Office') {
        Future.microtask(() {
          if (mounted) _changeActiveBranch(avail.first);
        });
      }
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final isMobile = IcareSpacing.isMobile(context);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _buildHeader(isMobile),
            const SizedBox(height: 14),
            if (_bannerMessage != null) ...[
              _buildFeedbackBanner(),
              const SizedBox(height: 14),
            ],
            _buildPillTabs(),
            const SizedBox(height: 18),
            _buildTabContent(isMobile),
          ],
        );
      },
    );
  }

  Widget _buildHeader(bool isMobile) {
    final tokens = IcareSurfaceTokens.of(context);
    final isAm = _isAm;
    final isAdminRole = _isAdminRole;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    isMobile
                        ? (isAdminRole
                            ? 'Enterprise Cashbook'
                            : (isAm ? 'Area Cashbook' : 'Master Cashbook'))
                        : (isAdminRole
                            ? 'Enterprise Supervisory Master Cashbook'
                            : (isAm ? 'Area Supervisory Master Cashbook' : 'Branch Manager Master Cashbook')),
                    style: TextStyle(
                      fontSize: isMobile ? 20 : 25,
                      fontWeight: FontWeight.w700,
                      color: tokens.textPrimary,
                      letterSpacing: -0.5,
                    ),
                  ),
                  if (!isMobile) ...[
                    const SizedBox(height: 3),
                    Text(
                      isAdminRole
                          ? 'Institution-Wide Branch Vault Cashbook & Audit Inspection'
                          : (isAm
                              ? 'Regional Treasury & Supervised Branch Vault Audit'
                              : 'Branch Treasury & Vault Cashbook'),
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w500,
                        color: tokens.textMuted,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            if (!isMobile) ...[
              const SizedBox(width: 12),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: BoxDecoration(
                  color: isAm ? tokens.brandSoftBg : tokens.successBg,
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: isAm ? tokens.brandSoftBorder : tokens.successBorder),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      isAm ? Icons.visibility_outlined : Icons.verified_user_outlined,
                      size: 14,
                      color: isAm ? tokens.brandPrimary : tokens.successText,
                    ),
                    const SizedBox(width: 5),
                    Text(
                      isAm ? 'Supervisory Audit Mode • Read-Only' : 'Certified Vault Reserve',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        color: isAm ? tokens.brandSoftText : tokens.successText,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ],
    );
  }

  Widget _buildFeedbackBanner() {
    final tokens = IcareSurfaceTokens.of(context);
    final (fg, bg, border) = switch (_bannerSeverity) {
      'error' => (tokens.dangerText, tokens.dangerBg, tokens.dangerBorder),
      'warning' => (tokens.warningText, tokens.warningBg, tokens.warningBorder),
      'info' => (tokens.infoText, tokens.infoBg, tokens.infoBorder),
      _ => (tokens.successText, tokens.successBg, tokens.successBorder),
    };
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: border),
      ),
      child: Row(
        children: [
          Icon(_bannerIcon, size: 20, color: fg),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              _bannerMessage!,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: fg,
              ),
            ),
          ),
          IconButton(
            icon: Icon(Icons.close, size: 16, color: fg),
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(),
            onPressed: () => setState(() => _bannerMessage = null),
          ),
        ],
      ),
    );
  }

  Widget _buildPillTabs() {
    final tokens = IcareSurfaceTokens.of(context);
    final isAm = _isAm;
    final activeTabColor = tokens.brandPrimaryDark;
    final branches = _getAvailableBranches();
    final activeBranch = _selectedBranchTab1 ?? (branches.isNotEmpty ? branches.first : '');
    final dailyKey = '${_formatDate(_selectedDateTab1)}||$activeBranch';
    final dailySnap = ref.watch(masterDailyCashbookProvider(dailyKey)).valueOrNull ?? _lastLoadedTab1Data;
    final treasuryAlertCount = (dailySnap?.pendingCoExpenses.length ?? 0) + (dailySnap?.pendingReversals.length ?? 0);

    final tabs = [
      (0, isAm ? 'Daily Cashbook Audit' : 'Master Cashbook & EOD', Icons.account_balance_wallet_outlined, 0),
      (1, isAm ? 'Treasury & Audit Log' : 'Treasury & Bank Ops', Icons.account_balance_outlined, isAm ? 0 : treasuryAlertCount),
      (2, isAm ? 'CO Cashbooks Inspection' : 'CO Cashbooks', Icons.groups_outlined, 0),
      (3, isAm ? 'Monthly Ledger Review' : 'Monthly Ledger', Icons.calendar_month_outlined, 0),
    ];

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: tabs.map((t) {
          final isSelected = _tabController.index == t.$1;
          final badgeCount = t.$4;
          return Padding(
            padding: const EdgeInsets.only(right: 8),
            child: InkWell(
              onTap: () {
                setState(() {
                  _tabController.animateTo(t.$1);
                });
              },
              borderRadius: BorderRadius.circular(10),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 150),
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
                decoration: BoxDecoration(
                  color: isSelected ? activeTabColor : tokens.surface,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: isSelected ? activeTabColor : tokens.borderStrong,
                    width: isSelected ? 1.5 : 1.0,
                  ),
                  boxShadow: tokens.isDark
                      ? null
                      : isSelected
                          ? [
                              BoxShadow(
                                color: activeTabColor.withValues(alpha: 0.22),
                                blurRadius: 6,
                                offset: const Offset(0, 2),
                              ),
                            ]
                          : [
                              BoxShadow(
                                color: Colors.black.withValues(alpha: 0.02),
                                blurRadius: 2,
                                offset: const Offset(0, 1),
                              ),
                            ],
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      t.$3,
                      size: 16,
                      color: isSelected ? Colors.white : tokens.textMuted,
                    ),
                    const SizedBox(width: 8),
                    Text(
                      t.$2,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: isSelected ? FontWeight.w700 : FontWeight.w600,
                        color: isSelected ? Colors.white : tokens.textSecondary,
                      ),
                    ),
                    if (badgeCount > 0) ...[
                      const SizedBox(width: 6),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
                        decoration: BoxDecoration(
                          color: isSelected ? Colors.black.withValues(alpha: 0.25) : tokens.warningBg,
                          borderRadius: BorderRadius.circular(10),
                          border: isSelected ? null : Border.all(color: tokens.warningBorder),
                        ),
                        child: Text(
                          '$badgeCount',
                          style: bmTabularStyle(
                            fontSize: 10.5,
                            fontWeight: FontWeight.w800,
                            color: isSelected ? Colors.white : tokens.warningText,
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

  Widget _buildTabContent(bool isMobile) {
    switch (_tabController.index) {
      case 0:
        return _buildTab1Daily(isMobile);
      case 1:
        return _buildTabTreasuryOps(isMobile);
      case 2:
        return _buildTab2CoAggregation(isMobile);
      case 3:
        return _buildTab3MonthlyLedger(isMobile);
      default:
        return const SizedBox.shrink();
    }
  }

  // ==========================================
  // TAB 1: DAILY CASHBOOK ENTRY
  // ==========================================

  Widget _buildTab1Daily(bool isMobile) {
    final tokens = IcareSurfaceTokens.of(context);
    final branches = _getAvailableBranches();
    if (_selectedBranchTab1 == null && branches.isNotEmpty) {
      _selectedBranchTab1 = branches.first;
    }
    final activeBranch = _selectedBranchTab1;
    final key = '${_formatDate(_selectedDateTab1)}||${activeBranch ?? ""}';
    final asyncDaily = ref.watch(masterDailyCashbookProvider(key));

    return asyncDaily.when(
      loading: () => const IcareTableSkeleton(rowCount: 8, hasFilterBar: false),
      error: (err, _) {
        final errDetails = AppErrorDetails.from(err);
        return IcareCard(
          topAccentColor: tokens.dangerDot,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(Icons.error_outline, size: 18, color: tokens.dangerDot),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      errDetails.title,
                      style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: tokens.dangerText),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(errDetails.message, style: TextStyle(fontSize: 12.5, color: tokens.textSecondary)),
              const SizedBox(height: 12),
              OutlinedButton.icon(
                onPressed: () => ref.invalidate(masterDailyCashbookProvider),
                icon: const Icon(Icons.refresh, size: 15),
                label: const Text('Retry'),
              ),
            ],
          ),
        );
      },
      data: (data) {
        final isAm = _isAm;
        if (_lastLoadedTab1Key != key || !identical(_lastLoadedTab1Data, data)) {
          _lastLoadedTab1Key = key;
          _lastLoadedTab1Data = data;
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _buildTab1ControlBar(data, isMobile),
            const SizedBox(height: 14),
            if (data.unclosedPreviousDates.isNotEmpty) ...[
              _buildUnclosedPriorDaysBanner(data, isMobile, isAm),
              const SizedBox(height: 14),
            ],
            _buildClosingBalanceBanner(data.closingBalance, data.bankBalance),
            if (isMobile && !isAm) ...[
              const SizedBox(height: 12),
              _buildMobileTreasuryQuickGrid(data),
            ],
            const SizedBox(height: 16),
            if (data.tally != null) ...[
              _buildReconciliationTally(data.tally!, data.branch),
              const SizedBox(height: 20),
              Divider(color: tokens.borderSubtle),
              const SizedBox(height: 16),
            ],
            _buildDailyLedgerTAccount(data, isMobile),
            if (!isMobile) ...[
              const SizedBox(height: 16),
              MasterCashbookDailyAnalyticsSection(data: data),
            ],
            const SizedBox(height: 22),
            Divider(color: tokens.borderSubtle),
            const SizedBox(height: 16),
            _buildMasterEodControls(data, isMobile),
          ],
        );
      },
    );
  }

  Widget _buildUnclosedPriorDaysBanner(
    MasterCashbookDailyData data,
    bool isMobile,
    bool isAm,
  ) {
    final tokens = IcareSurfaceTokens.of(context);
    final count = data.unclosedPreviousDates.length;
    return Container(
      width: double.infinity,
      padding: EdgeInsets.all(isMobile ? 12 : 16),
      decoration: BoxDecoration(
        color: tokens.warningBg,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: tokens.warningBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.history_toggle_off_rounded, color: tokens.warningDot, size: 20),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Pending Prior-Day Close ($count ${count == 1 ? 'Day' : 'Days'})',
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w800,
                        color: tokens.warningText,
                      ),
                    ),
                    if (!isMobile) ...[
                      const SizedBox(height: 3),
                      Text(
                        isAm
                            ? 'The following prior working days have open branch cashbooks pending Branch Manager close.'
                            : 'Previous working days remain open. Review entries and execute Catch-Up Day Close to finalize carry-forward balances.',
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w500,
                          color: tokens.warningText,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: data.unclosedPreviousDates.map((item) {
              final parsed = DateTime.tryParse(item.date);
              final dateLabel = parsed != null ? DateFormat('EEE, dd MMM yyyy').format(parsed) : item.date;
              final isViewingThisDate = data.date == item.date;
              return Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                decoration: BoxDecoration(
                  color: tokens.surface,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: tokens.warningBorder),
                ),
                child: Wrap(
                  spacing: 10,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          dateLabel,
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w700,
                            color: tokens.textPrimary,
                          ),
                        ),
                        Text(
                          'Closing Cash: ${_formatCurrency(item.closingBalance)}',
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                            color: tokens.textSecondary,
                          ),
                        ),
                      ],
                    ),
                    if (!isViewingThisDate)
                      OutlinedButton.icon(
                        onPressed: parsed == null
                            ? null
                            : () => _changeOperationalDate(parsed),
                        icon: Icon(Icons.calendar_today_outlined, size: 14, color: tokens.brandPrimaryDark),
                        label: Text(
                          'Review Date',
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700,
                            color: tokens.brandPrimaryDark,
                          ),
                        ),
                        style: OutlinedButton.styleFrom(
                          side: BorderSide(color: tokens.brandPrimaryDark),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                          minimumSize: const Size(0, 32),
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                      )
                    else if (!isAm && data.isOpen)
                      ElevatedButton.icon(
                        onPressed: _isExecutingEod ? null : () => _confirmAndExecuteEod(data.date, data.closingBalance),
                        icon: _isExecutingEod
                            ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2))
                            : const Icon(Icons.shield_outlined, size: 14, color: Colors.white),
                        label: const Text(
                          'Execute Catch-Up Day Close',
                          style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: Colors.white),
                        ),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: tokens.brandPrimaryDark,
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                          minimumSize: const Size(0, 32),
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                      ),
                  ],
                ),
              );
            }).toList(),
          ),
        ],
      ),
    );
  }

  Widget _buildTab1ControlBar(MasterCashbookDailyData data, bool isMobile) {
    final tokens = IcareSurfaceTokens.of(context);
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final yesterday = today.subtract(const Duration(days: 1));
    final curDate = DateTime(_selectedDateTab1.year, _selectedDateTab1.month, _selectedDateTab1.day);
    final isToday = curDate == today;
    final isYesterday = curDate == yesterday;

    final branches = _getAvailableBranches();

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: tokens.surface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: tokens.borderSubtle),
        boxShadow: tokens.isDark
            ? null
            : [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.02),
                  blurRadius: 4,
                  offset: const Offset(0, 1),
                ),
              ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (branches.length > 1) ...[
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              physics: const BouncingScrollPhysics(),
              child: Row(
                children: [
                  Icon(Icons.apartment, size: 16, color: tokens.brandPrimary),
                  const SizedBox(width: 8),
                  Text('Supervised Branch:', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: tokens.textSecondary)),
                  const SizedBox(width: 8),
                  for (final b in branches) ...[
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: ChoiceChip(
                        avatar: Icon(Icons.storefront, size: 14, color: _selectedBranchTab1 == b ? Colors.white : tokens.brandPrimary),
                        label: Text(b, style: TextStyle(fontSize: 12, fontWeight: _selectedBranchTab1 == b ? FontWeight.w800 : FontWeight.w600, color: _selectedBranchTab1 == b ? Colors.white : tokens.textPrimary)),
                        selected: _selectedBranchTab1 == b,
                        selectedColor: tokens.brandPrimaryDark,
                        backgroundColor: tokens.surfaceSubtle,
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        side: BorderSide(color: _selectedBranchTab1 == b ? tokens.brandPrimaryDark : tokens.borderStrong),
                        onSelected: (selected) {
                          if (selected && _selectedBranchTab1 != b) {
                            _changeActiveBranch(b);
                          }
                        },
                      ),
                    ),
                  ],
                ],
              ),
            ),
            Divider(height: 18, color: tokens.borderSubtle),
          ],
          Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              // Calendar picker button
              OutlinedButton.icon(
                onPressed: () async {
                  final picked = await showDatePicker(
                    context: context,
                    initialDate: _selectedDateTab1,
                    firstDate: DateTime(2024),
                    lastDate: DateTime(2030),
                  );
                  if (picked != null) {
                    _changeOperationalDate(picked);
                  }
                },
                icon: Icon(Icons.calendar_today_outlined, size: 15, color: tokens.textPrimary),
                label: Text(
                  DateFormat(isMobile ? 'EEE, dd MMM yyyy' : 'EEEE, dd MMMM yyyy').format(_selectedDateTab1),
                  style: TextStyle(fontWeight: FontWeight.w700, color: tokens.textPrimary, fontSize: 13),
                ),
                style: OutlinedButton.styleFrom(
                  backgroundColor: tokens.surfaceSubtle,
                  side: BorderSide(color: tokens.borderStrong),
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                ),
              ),

              // Quick chip: Today
              InkWell(
                onTap: () => _changeOperationalDate(today),
                borderRadius: BorderRadius.circular(6),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                  decoration: BoxDecoration(
                    color: isToday ? tokens.brandPrimaryDark : tokens.surfaceHover,
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: isToday ? tokens.brandPrimaryDark : tokens.borderStrong),
                  ),
                  child: Text(
                    'Today',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: isToday ? FontWeight.w700 : FontWeight.w600,
                      color: isToday ? Colors.white : tokens.textSecondary,
                    ),
                  ),
                ),
              ),

              // Quick chip: Yesterday
              InkWell(
                onTap: () => _changeOperationalDate(yesterday),
                borderRadius: BorderRadius.circular(6),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                  decoration: BoxDecoration(
                    color: isYesterday ? tokens.brandPrimaryDark : tokens.surfaceHover,
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: isYesterday ? tokens.brandPrimaryDark : tokens.borderStrong),
                  ),
                  child: Text(
                    'Yesterday',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: isYesterday ? FontWeight.w700 : FontWeight.w600,
                      color: isYesterday ? Colors.white : tokens.textSecondary,
                    ),
                  ),
                ),
              ),

              if (isMobile)
                IconButton(
                  icon: Icon(Icons.refresh, size: 19, color: tokens.textPrimary),
                  tooltip: 'Refresh Daily Cashbook',
                  onPressed: () {
                    _lastLoadedTab1Key = null;
                    ref.invalidate(masterDailyCashbookProvider);
                    ref.invalidate(coAggregationProvider);
                    ref.invalidate(monthlyLedgerProvider);
                  },
                )
              else
                OutlinedButton.icon(
                  onPressed: () {
                    _lastLoadedTab1Key = null;
                    ref.invalidate(masterDailyCashbookProvider);
                    ref.invalidate(coAggregationProvider);
                    ref.invalidate(monthlyLedgerProvider);
                  },
                  icon: Icon(Icons.refresh, size: 15, color: tokens.textPrimary),
                  label: Text(
                    'Refresh',
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: tokens.textPrimary),
                  ),
                  style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                    side: BorderSide(color: tokens.borderStrong),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                  ),
                ),

              // Operational Status Pill
              Builder(
                builder: (_) {
                  final stLower = data.status.trim().toLowerCase();
                  final eodUpper = (data.eodConfirmationStatus ?? '').trim().toUpperCase();
                  final String badgeLabel;
                  final IcareBadgeVariant badgeVariant;
                  if (stLower == 'verified' || eodUpper == 'CONFIRMED' || eodUpper == 'AREA_LOCKED') {
                    badgeLabel = 'Verified';
                    badgeVariant = IcareBadgeVariant.success;
                  } else if (stLower == 'closed') {
                    badgeLabel = 'Closed • Pending Area Manager';
                    badgeVariant = IcareBadgeVariant.info;
                  } else if (stLower == 'returned' || eodUpper == 'REJECTED') {
                    badgeLabel = 'Returned for Correction';
                    badgeVariant = IcareBadgeVariant.warning;
                  } else if (!data.isOpen) {
                    badgeLabel = data.openReason.toLowerCase().contains('closed') ? 'Closed' : 'Operational Hold';
                    badgeVariant = IcareBadgeVariant.warning;
                  } else {
                    badgeLabel = 'Open';
                    badgeVariant = IcareBadgeVariant.success;
                  }
                  return IcareStatusBadge(label: badgeLabel, variant: badgeVariant);
                },
              ),
            ],
          ),

          // Operational Status Warning Banner if closed
          if (!data.isOpen) ...[
            const SizedBox(height: 10),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: data.openReason.toLowerCase().contains('closed') ? tokens.successBg : tokens.warningBg,
                borderRadius: BorderRadius.circular(6),
                border: Border.all(
                  color: data.openReason.toLowerCase().contains('closed') ? tokens.successBorder : tokens.warningBorder,
                ),
              ),
              child: Row(
                children: [
                  Icon(
                    data.openReason.toLowerCase().contains('closed') ? Icons.check_circle_outline : Icons.warning_amber_rounded,
                    size: 15,
                    color: data.openReason.toLowerCase().contains('closed') ? tokens.successDot : tokens.warningDot,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      data.openReason.toLowerCase().contains('closed')
                          ? (IcareSpacing.isMobile(context)
                              ? 'Day closed · Balance carried forward'
                              : 'Master Cashbook Closed for this date. Closing balance rolled forward.')
                          : (IcareSpacing.isMobile(context)
                              ? 'Closed · ${data.openReason}'
                              : 'Operational Activity Suspended (${data.openReason}): Read-only mode.'),
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: data.openReason.toLowerCase().contains('closed') ? tokens.successText : tokens.warningText,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildReconciliationTally(MasterReconciliationTallyData tally, String branch) {
    final tokens = IcareSurfaceTokens.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Collection & Arrears Reconciliation Tally',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: tokens.textPrimary),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '$branch Branch reconciliation',
                    style: TextStyle(fontSize: 12, color: tokens.textMuted),
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 14),
        LayoutBuilder(
          builder: (context, constraints) {
            final isWide = constraints.maxWidth > 700;
            final cardWidth = isWide ? (constraints.maxWidth - 36) / 4 : (constraints.maxWidth - 12) / 2;
            return Wrap(
              spacing: 12,
              runSpacing: 12,
              children: [
                _buildMetricCard(
                  width: cardWidth,
                  label: 'Scheduled Inflows',
                  value: _formatCurrency(tally.scheduledExpected),
                  icon: Icons.schedule_outlined,
                  iconColor: tokens.infoDot,
                  iconBg: tokens.infoBg,
                ),
                _buildMetricCard(
                  width: cardWidth,
                  label: 'Overdue Arrears',
                  value: _formatCurrency(tally.notPaidAmount),
                  icon: Icons.warning_amber_rounded,
                  iconColor: tokens.dangerDot,
                  iconBg: tokens.dangerBg,
                  delta: tally.notPaidCount > 0 ? '${tally.notPaidCount} Not Paid' : '0 Arrears',
                  isDeltaInverse: true,
                ),
                _buildMetricCard(
                  width: cardWidth,
                  label: 'Physical Cash Collected',
                  value: _formatCurrency(tally.actualCashCollected),
                  icon: Icons.payments_outlined,
                  iconColor: tokens.successDot,
                  iconBg: tokens.successBg,
                  delta: tally.excessAmount > 0 ? '+${_formatCurrency(tally.excessAmount)} Excess' : null,
                ),
                _buildMetricCard(
                  width: cardWidth,
                  label: 'Bank Deposited',
                  value: _formatCurrency(tally.bankDeposited),
                  icon: Icons.account_balance_outlined,
                  iconColor: tokens.brandPrimary,
                  iconBg: tokens.brandSoftBg,
                ),
              ],
            );
          },
        ),
        const SizedBox(height: 12),
        _buildTallyCallout(tally),
        if (tally.notPaidClients.isNotEmpty) ...[
          const SizedBox(height: 10),
          _buildNonPayingClientsExpander(tally.notPaidClients),
        ],
      ],
    );
  }

  Widget _buildTallyCallout(MasterReconciliationTallyData tally) {
    final tokens = IcareSurfaceTokens.of(context);
    final closing = tally.closingCashBalance;
    if (closing.abs() < 0.01) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: tokens.successBg,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: tokens.successBorder),
        ),
        child: Row(
          children: [
            Icon(Icons.check_circle_outline, color: tokens.successDot, size: 18),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                'Reconciled: ₦0 net variance • Arrears: ${_formatCurrency(tally.notPaidAmount)}',
                style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: tokens.successText),
              ),
            ),
          ],
        ),
      );
    } else if (closing > 0) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: tokens.infoBg,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: tokens.infoBorder),
        ),
        child: Row(
          children: [
            Icon(Icons.info_outline, color: tokens.infoDot, size: 18),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                'Vault Cash: ${_formatCurrency(closing)} unbanked • Arrears: ${_formatCurrency(tally.notPaidAmount)}',
                style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: tokens.infoText),
              ),
            ),
          ],
        ),
      );
    } else {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: tokens.warningBg,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: tokens.warningBorder),
        ),
        child: Row(
          children: [
            Icon(Icons.warning_amber_rounded, color: tokens.warningDot, size: 18),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                'Excess Deposited: Surplus ${_formatCurrency(closing.abs())} banked',
                style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: tokens.warningText),
              ),
            ),
          ],
        ),
      );
    }
  }

  Widget _buildNonPayingClientsExpander(List<MasterNotPaidClientData> clients) {
    final tokens = IcareSurfaceTokens.of(context);
    final isMobile = IcareSpacing.isMobile(context);
    return Material(
      color: tokens.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: BorderSide(color: tokens.borderSubtle),
      ),
      clipBehavior: Clip.antiAlias,
      child: ExpansionTile(
        tilePadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 2),
        leading: Container(
          padding: const EdgeInsets.all(6),
          decoration: BoxDecoration(
            color: tokens.dangerBg,
            borderRadius: BorderRadius.circular(6),
          ),
          child: Icon(Icons.people_outline, size: 16, color: tokens.dangerDot),
        ),
        title: Text(
          isMobile
              ? 'Non-Paying Clients (${clients.length})'
              : 'View Non-Paying Clients (${clients.length} Arrears Records)',
          style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: tokens.textPrimary),
        ),
        children: [
          if (isMobile)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
              child: Column(
                children: clients.map((c) {
                  return Container(
                    margin: const EdgeInsets.only(bottom: 8),
                    padding: const EdgeInsets.all(10),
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
                              child: Text(
                                c.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w700,
                                  color: tokens.textPrimary,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Text(
                              _formatCurrency(c.shortfall),
                              style: bmTabularStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w800,
                                color: tokens.dangerText,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 4),
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                '${c.code} · Due ${_formatCurrency(c.expected)}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: bmTabularStyle(
                                  fontSize: 11.5,
                                  color: tokens.textMuted,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            IcareStatusBadge(
                              label: c.isPartial ? 'Partial' : 'Not Paid',
                              variant: c.isPartial ? IcareBadgeVariant.warning : IcareBadgeVariant.danger,
                              showDot: false,
                            ),
                          ],
                        ),
                      ],
                    ),
                  );
                }).toList(),
              ),
            )
          else
            IcareDataTable(
              minWidth: 560,
              columns: [
                DataColumn(label: Text('Client Name', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 12, color: tokens.textPrimary))),
                DataColumn(label: Text('Client Code', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 12, color: tokens.textPrimary))),
                DataColumn(label: Text('Expected Installment', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 12, color: tokens.textPrimary))),
                DataColumn(label: Text('Shortfall / Arrears', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 12, color: tokens.textPrimary))),
                DataColumn(label: Text('Type', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 12, color: tokens.textPrimary))),
              ],
              rows: clients.map((c) {
                return DataRow(cells: [
                  DataCell(Text(c.name, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: tokens.textPrimary))),
                  DataCell(Text(c.code, style: bmTabularStyle(fontSize: 12, fontWeight: FontWeight.w600, color: tokens.textSecondary))),
                  DataCell(Text(_formatCurrency(c.expected), style: bmTabularStyle(fontSize: 12, fontWeight: FontWeight.w600, color: tokens.textPrimary))),
                  DataCell(Text(_formatCurrency(c.shortfall), style: bmTabularStyle(fontSize: 12, fontWeight: FontWeight.w700, color: tokens.dangerText))),
                  DataCell(
                    IcareStatusBadge(
                      label: c.isPartial ? 'Partial Shortfall' : 'Not Paid (₦0)',
                      variant: c.isPartial ? IcareBadgeVariant.warning : IcareBadgeVariant.danger,
                    ),
                  ),
                ]);
              }).toList(),
            ),
        ],
      ),
    );
  }

  Widget _buildDailyLedgerTAccount(MasterCashbookDailyData data, bool isMobile) {
    final tokens = IcareSurfaceTokens.of(context);
    final inf = data.inflows;
    final out = data.outflows;

    final inflowRows = [
      ('Opening Balance', inf.openingBalance),
      ('Savings Deposit (Amount)', inf.savingsDeposit),
      ('Credit Repayment (60 days)', inf.repDaily),
      ('Credit Repayment (120 days)', inf.rep120Days),
      ('Credit Repayment (12 weeks)', inf.rep12Weeks),
      ('Credit Repayment (24 weeks)', inf.rep24Weeks),
      ('Credit Repayment (Monthly)', inf.repMonthly),
      ('Laps Reserve', inf.lapsReserve),
      ('Funds Received from Head Office', inf.fundsReceivedHo),
      ('Funds Received from Branch Office', inf.fundsReceivedOtherBranch),
      ('Funds Received from Other Areas', inf.fundsReceivedOtherArea),
      ('Asset Credit Sales', inf.assetCreditSales),
      ('Cash & Carry', inf.cashAndCarry),
      ('Funds Received from Asset', inf.loanReceivedAsset),
      ('Funds from Finance', inf.loanReceivedFinance),
      ('Daily 11%', inf.daily11Pct),
      ('Daily 20%', inf.daily20Pct),
      ('Weekly 11%', inf.weekly11Pct),
      ('Weekly 20%', inf.weekly20Pct),
      ('Monthly 11%/20%', inf.riskPremiumReturns),
      ('Contingency (1%)', inf.contingency),
      ('Credit Form Damage', inf.creditFormDamage),
      ('Bonus', inf.bonus),
      ('Credit Form / App Fee', inf.appFee),
      ('Pass Book', inf.passbook),
      ('Bank Withdrawal', inf.bankWithdrawal),
      ('Adjustment In', inf.adjustmentIn),
    ];

    final outflowRows = [
      ('Active Loan (60 Days)', out.disb60d),
      ('Active Loan (120 Days)', out.disb120d),
      ('Active Loan (12 Weeks)', out.disb12w),
      ('Active Loan (24 Weeks)', out.disb24w),
      ('Active Loan (Monthly)', out.disbMth),
      ('Fund Transferred to Branch Office', out.fundTransferredOtherBranch),
      ('Fund Transferred to Head Office', out.fundTransferredHo),
      ('Fund Transferred to Other Areas', out.fundToOtherArea),
      ('Fund to Asset Program', out.fundToAssetProgram),
      ('Fund to Finance', out.fundToProductFinance),
      ('Product/Savings Withdrawal', out.productWithdrawal),
      ('Staff Salaries', out.staffSalaries),
      ('Office Expenses', out.officeExpenses),
      ('Laps Return', out.lapsReturns),
      ('Bank Deposit', out.bankDeposit),
      ('Contingency Out', out.contingencyOut),
      ('Adjustment Out', out.adjustmentOut),
    ];

    final activeInflows = inflowRows.where((r) => r.$1 == 'Opening Balance' || r.$2.abs() > 0.001).toList();
    final activeOutflows = outflowRows.where((r) => r.$2.abs() > 0.001).toList();
    final totalActive = activeInflows.length + activeOutflows.length;

    final displayedInflows = _tab1HideZeroRows ? activeInflows : inflowRows;
    final displayedOutflows = _tab1HideZeroRows ? activeOutflows : outflowRows;
    final maxLen = displayedInflows.length > displayedOutflows.length ? displayedInflows.length : displayedOutflows.length;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Daily Ledger (T-Account Sheet)',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: tokens.textPrimary),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    _tab1HideZeroRows ? '$totalActive active accounts' : 'All 42 accounts',
                    style: TextStyle(fontSize: 11.5, color: tokens.textMuted),
                  ),
                ],
              ),
            ),
            Row(
              children: [
                if (!isMobile) ...[
                  OutlinedButton.icon(
                    onPressed: () => setState(() => _tab1UseSpreadsheet = !_tab1UseSpreadsheet),
                    icon: Icon(
                      _tab1UseSpreadsheet ? Icons.dashboard_outlined : Icons.table_chart_outlined,
                      size: 14,
                      color: tokens.textSecondary,
                    ),
                    label: Text(
                      _tab1UseSpreadsheet ? 'T-Panels' : 'Spreadsheet',
                      style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: tokens.textSecondary),
                    ),
                    style: OutlinedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                      side: BorderSide(color: tokens.borderStrong),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
                      backgroundColor: tokens.surface,
                    ),
                  ),
                  const SizedBox(width: 8),
                ],
                OutlinedButton.icon(
                  onPressed: () => setState(() => _tab1HideZeroRows = !_tab1HideZeroRows),
                  icon: Icon(
                    _tab1HideZeroRows ? Icons.visibility_outlined : Icons.filter_alt_outlined,
                    size: 14,
                    color: tokens.textSecondary,
                  ),
                  label: Text(
                    _tab1HideZeroRows ? 'Show All' : 'Active Only',
                    style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: tokens.textSecondary),
                  ),
                  style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    side: BorderSide(color: tokens.borderStrong),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
                    backgroundColor: tokens.surface,
                  ),
                ),
              ],
            ),
          ],
        ),
        const SizedBox(height: 12),

        // Mobile Segment Selector for Inflows / Outflows
        if (isMobile) ...[
          Container(
            decoration: BoxDecoration(
              color: tokens.surfaceHover,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: tokens.borderSubtle),
            ),
            padding: const EdgeInsets.all(3),
            child: Row(
              children: [
                Expanded(
                  child: InkWell(
                    onTap: () => setState(() => _tab1TAccountTab = 0),
                    child: Container(
                      padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 4),
                      decoration: BoxDecoration(
                        color: _tab1TAccountTab == 0 ? tokens.surface : Colors.transparent,
                        borderRadius: BorderRadius.circular(6),
                        boxShadow: (_tab1TAccountTab == 0 && !tokens.isDark)
                            ? [BoxShadow(color: Colors.black.withValues(alpha: 0.05), blurRadius: 2)]
                            : null,
                      ),
                      alignment: Alignment.center,
                      child: Text(
                        'Both (T-Panels)',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: _tab1TAccountTab == 0 ? FontWeight.w700 : FontWeight.w500,
                          color: _tab1TAccountTab == 0 ? tokens.textPrimary : tokens.textMuted,
                        ),
                      ),
                    ),
                  ),
                ),
                Expanded(
                  child: InkWell(
                    onTap: () => setState(() => _tab1TAccountTab = 1),
                    child: Container(
                      padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 4),
                      decoration: BoxDecoration(
                        color: _tab1TAccountTab == 1 ? tokens.surface : Colors.transparent,
                        borderRadius: BorderRadius.circular(6),
                        boxShadow: (_tab1TAccountTab == 1 && !tokens.isDark)
                            ? [BoxShadow(color: Colors.black.withValues(alpha: 0.05), blurRadius: 2)]
                            : null,
                      ),
                      alignment: Alignment.center,
                      child: Text(
                        'Inflows (${_formatCurrency(data.totalInflows)})',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: bmTabularStyle(
                          fontSize: 11,
                          fontWeight: _tab1TAccountTab == 1 ? FontWeight.w700 : FontWeight.w500,
                          color: _tab1TAccountTab == 1 ? tokens.successText : tokens.textMuted,
                        ),
                      ),
                    ),
                  ),
                ),
                Expanded(
                  child: InkWell(
                    onTap: () => setState(() => _tab1TAccountTab = 2),
                    child: Container(
                      padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 4),
                      decoration: BoxDecoration(
                        color: _tab1TAccountTab == 2 ? tokens.surface : Colors.transparent,
                        borderRadius: BorderRadius.circular(6),
                        boxShadow: (_tab1TAccountTab == 2 && !tokens.isDark)
                            ? [BoxShadow(color: Colors.black.withValues(alpha: 0.05), blurRadius: 2)]
                            : null,
                      ),
                      alignment: Alignment.center,
                      child: Text(
                        'Outflows (${_formatCurrency(data.totalOutflows)})',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: bmTabularStyle(
                          fontSize: 11,
                          fontWeight: _tab1TAccountTab == 2 ? FontWeight.w700 : FontWeight.w500,
                          color: _tab1TAccountTab == 2 ? tokens.dangerText : tokens.textMuted,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
        ],

        // Views Content
        if (!isMobile && !_tab1UseSpreadsheet) ...[
          // Authentic Dual-Column T-Account Panel on Desktop/Tablet
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: _buildTAccountPanel(
                  title: 'DEBIT (INFLOWS & OPENING B/F)',
                  totalLabel: 'Total Debit (B/F + Inflows)',
                  totalAmount: data.totalInflows,
                  headerColor: tokens.successText,
                  headerBg: tokens.successBg,
                  headerBorder: tokens.successBorder,
                  items: displayedInflows,
                  icon: Icons.south_west_rounded,
                  isCredit: false,
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: _buildTAccountPanel(
                  title: 'CREDIT (CASH OUTFLOWS)',
                  totalLabel: 'Total Outflows',
                  totalAmount: data.totalOutflows,
                  headerColor: tokens.dangerText,
                  headerBg: tokens.dangerBg,
                  headerBorder: tokens.dangerBorder,
                  items: displayedOutflows,
                  icon: Icons.north_east_rounded,
                  isCredit: true,
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          _buildTAccountBalancingBar(data),
        ] else if (isMobile && _tab1TAccountTab == 1)
          _buildSingleLedgerList(
            title: 'Daily Inflows (Debit)',
            items: displayedInflows,
            totalLabel: 'Total Inflows',
            totalValue: data.totalInflows,
            accentColor: tokens.successText,
            icon: Icons.south_west_rounded,
          )
        else if (isMobile && _tab1TAccountTab == 2)
          _buildSingleLedgerList(
            title: 'Daily Outflows (Credit)',
            items: displayedOutflows,
            totalLabel: 'Total Outflows',
            totalValue: data.totalOutflows,
            accentColor: tokens.dangerText,
            icon: Icons.north_east_rounded,
            isCredit: true,
          )
        else if (isMobile && _tab1TAccountTab == 0) ...[
          _buildSingleLedgerList(
            title: 'Daily Inflows (Debit)',
            items: displayedInflows,
            totalLabel: 'Total Inflows',
            totalValue: data.totalInflows,
            accentColor: tokens.successText,
            icon: Icons.south_west_rounded,
          ),
          const SizedBox(height: 14),
          _buildSingleLedgerList(
            title: 'Daily Outflows (Credit)',
            items: displayedOutflows,
            totalLabel: 'Total Outflows',
            totalValue: data.totalOutflows,
            accentColor: tokens.dangerText,
            icon: Icons.north_east_rounded,
            isCredit: true,
          ),
          const SizedBox(height: 14),
          _buildTAccountBalancingBar(data),
        ] else ...[
          // Spreadsheet Data Table
          IcareDataTable(
            minWidth: 620,
            columns: [
              DataColumn(label: Text('Inflows (Left / Debit)', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 12, color: tokens.textPrimary))),
              DataColumn(label: Text('Amount (₦)', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 12, color: tokens.textPrimary))),
              DataColumn(label: Text('Outflows (Right / Credit)', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 12, color: tokens.textPrimary))),
              DataColumn(label: Text('Amount (₦)', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 12, color: tokens.textPrimary))),
            ],
            rows: [
              ...List.generate(maxLen, (idx) {
                final infItem = idx < displayedInflows.length ? displayedInflows[idx] : ('', 0.0);
                final outItem = idx < displayedOutflows.length ? displayedOutflows[idx] : ('', 0.0);

                return DataRow(
                  cells: [
                    DataCell(Text(infItem.$1, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w500, color: tokens.textPrimary))),
                    DataCell(Text(infItem.$1.isNotEmpty ? _formatCurrency(infItem.$2) : '', style: bmTabularStyle(fontSize: 12, fontWeight: FontWeight.w600, color: tokens.successText))),
                    DataCell(Text(outItem.$1, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w500, color: tokens.textPrimary))),
                    DataCell(Text(outItem.$1.isNotEmpty ? _formatCurrency(outItem.$2) : '', style: bmTabularStyle(fontSize: 12, fontWeight: FontWeight.w600, color: tokens.dangerText))),
                  ],
                );
              }),
              DataRow(
                color: WidgetStateProperty.all(tokens.surfaceHover),
                cells: [
                  DataCell(Text('Total Debit (Opening + Receipts)', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: tokens.successText))),
                  DataCell(Text(_formatCurrency(data.totalInflows), style: bmTabularStyle(fontSize: 12, fontWeight: FontWeight.w800, color: tokens.successText))),
                  DataCell(Text('Total Credit (Outflows)', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: tokens.dangerText))),
                  DataCell(Text(_formatCurrency(data.totalOutflows), style: bmTabularStyle(fontSize: 12, fontWeight: FontWeight.w800, color: tokens.dangerText))),
                ],
              ),
            ],
          ),
          const SizedBox(height: 14),
          _buildTAccountBalancingBar(data),
        ],
      ],
    );
  }

  Widget _buildTAccountPanel({
    required String title,
    required String totalLabel,
    required double totalAmount,
    required Color headerColor,
    required Color headerBg,
    required Color headerBorder,
    required List<(String, double)> items,
    required IconData icon,
    required bool isCredit,
  }) {
    final tokens = IcareSurfaceTokens.of(context);
    return Container(
      decoration: BoxDecoration(
        color: tokens.surface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: tokens.borderSubtle),
        boxShadow: tokens.isDark
            ? null
            : [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.02),
                  blurRadius: 4,
                  offset: const Offset(0, 1),
                ),
              ],
      ),
      child: Column(
        children: [
          // Header Bar
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
            decoration: BoxDecoration(
              color: headerBg,
              borderRadius: const BorderRadius.only(topLeft: Radius.circular(9), topRight: Radius.circular(9)),
              border: Border(bottom: BorderSide(color: headerBorder)),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                  child: Row(
                    children: [
                      Icon(icon, size: 16, color: headerColor),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          title,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: headerColor, letterSpacing: 0.3),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: tokens.surface,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: headerBorder),
                  ),
                  child: Text(
                    _formatCurrency(totalAmount),
                    style: bmTabularStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: headerColor,
                    ),
                  ),
                ),
              ],
            ),
          ),

          // Items list
          if (items.isEmpty)
            Padding(
              padding: const EdgeInsets.all(20),
              child: Text('No active accounts recorded.', style: TextStyle(fontSize: 12, color: tokens.textMuted)),
            )
          else
            ListView.separated(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              itemCount: items.length,
              separatorBuilder: (_, __) => Divider(height: 1, color: tokens.borderSubtle),
              itemBuilder: (context, idx) {
                final item = items[idx];
                final isOpening = item.$1.contains('Opening');
                return Container(
                  color: isOpening ? tokens.successBg : (idx.isEven ? tokens.surface : tokens.surfaceSubtle),
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Expanded(
                        child: Row(
                          children: [
                            if (isOpening) ...[
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
                                margin: const EdgeInsets.only(right: 6),
                                decoration: BoxDecoration(color: tokens.brandPrimaryDark, borderRadius: BorderRadius.circular(3)),
                                child: const Text('OPEN', style: TextStyle(fontSize: 9, fontWeight: FontWeight.w700, color: Colors.white)),
                              ),
                            ],
                            Expanded(
                              child: Text(
                                item.$1,
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: isOpening ? FontWeight.w700 : FontWeight.w500,
                                  color: tokens.textSecondary,
                                ),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        _formatCurrency(item.$2),
                        style: bmTabularStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                          color: isCredit ? tokens.dangerText : tokens.successText,
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),

          // Footer total
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: tokens.surfaceSubtle,
              borderRadius: const BorderRadius.only(bottomLeft: Radius.circular(9), bottomRight: Radius.circular(9)),
              border: Border(top: BorderSide(color: tokens.borderSubtle)),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                  child: Text(
                    totalLabel,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: tokens.textSecondary),
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  _formatCurrency(totalAmount),
                  style: bmTabularStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w800,
                    color: headerColor,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTAccountBalancingBar(MasterCashbookDailyData data) {
    final tokens = IcareSurfaceTokens.of(context);
    final closing = data.closingBalance;
    final isZero = closing.abs() < 0.01;
    final isExcessBanked = closing <= -0.01;
    final statusTitle = isZero
        ? 'VAULT FULLY REMITTED & BALANCED'
        : (isExcessBanked ? 'EXCESS BANKED (COLLECTION SURPLUS)' : 'UNBANKED CASH IN VAULT');
    final bgColor = isZero ? tokens.successBg : (isExcessBanked ? tokens.warningBg : tokens.infoBg);
    final borderColor = isZero ? tokens.successBorder : (isExcessBanked ? tokens.warningBorder : tokens.infoBorder);
    final textColor = isZero ? tokens.successText : (isExcessBanked ? tokens.warningText : tokens.infoText);
    final dotColor = isZero ? tokens.successDot : (isExcessBanked ? tokens.warningDot : tokens.infoDot);
    final statusIcon = isZero
        ? Icons.check_circle_outline
        : (isExcessBanked ? Icons.trending_up_rounded : Icons.account_balance_wallet_outlined);

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: borderColor),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Expanded(
            child: Row(
              children: [
                Icon(
                  statusIcon,
                  size: 20,
                  color: dotColor,
                ),
                const SizedBox(width: 10),
                Flexible(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        statusTitle,
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          color: textColor,
                          letterSpacing: 0.4,
                        ),
                      ),
                      Text(
                        'Opening (${_formatCurrency(data.inflows.openingBalance)}) + Receipts (${_formatCurrency(data.totalInflows - data.inflows.openingBalance)}) - Outflows (${_formatCurrency(data.totalOutflows)})',
                        style: TextStyle(
                          fontSize: 11.5,
                          color: textColor,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 16),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text('Closing Vault Balance', style: TextStyle(fontSize: 11, color: tokens.textMuted, fontWeight: FontWeight.w500)),
              Text(
                _formatCurrency(closing),
                style: bmTabularStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w800,
                  color: textColor,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                'Branch Bank Balance: ${_formatCurrency(data.bankBalance)}',
                style: bmTabularStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  color: data.bankBalance >= 0 ? tokens.textSecondary : tokens.dangerText,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildSingleLedgerList({
    required String title,
    required List<(String, double)> items,
    required String totalLabel,
    required double totalValue,
    required Color accentColor,
    required IconData icon,
    bool isCredit = false,
  }) {
    final tokens = IcareSurfaceTokens.of(context);
    if (IcareSpacing.isMobile(context)) {
      return IcareGroupedListCard(
        dividerIndent: 64,
        dividerEndIndent: 14,
        header: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
          color: accentColor.withValues(alpha: tokens.isDark ? 0.14 : 0.07),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(
                child: Row(
                  children: [
                    Icon(icon, size: 16, color: accentColor),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        title,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: accentColor),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Text(
                _formatCurrency(totalValue),
                style: bmTabularStyle(fontSize: 13, fontWeight: FontWeight.w800, color: accentColor),
              ),
            ],
          ),
        ),
        emptyState: IcareCompactEmptyState(
          icon: icon,
          title: 'No active entries',
        ),
        children: items.map((item) {
          final isOpening = item.$1.contains('Opening');
          final isNonZero = item.$2 > 0;
          return IcareGroupedListTile(
            leadingIcon: isCredit
                ? Icons.north_east_rounded
                : Icons.south_west_rounded,
            leadingBg: isNonZero
                ? (isCredit ? tokens.dangerBg : tokens.successBg)
                : tokens.surfaceHover,
            leadingColor: isNonZero
                ? (isCredit ? tokens.dangerText : tokens.successText)
                : tokens.textMuted,
            title: item.$1,
            subtitle: isOpening
                ? 'Opening vault balance'
                : (isCredit ? 'Branch outflow · Credit' : 'Branch inflow · Debit'),
            trailingAmount: _formatCurrency(item.$2),
            trailingAmountColor: isNonZero
                ? (isCredit ? tokens.dangerText : tokens.successText)
                : tokens.textLight,
          );
        }).toList(),
      );
    }

    return IcareCard(
      padding: EdgeInsets.zero,
      child: Column(
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: accentColor.withValues(alpha: tokens.isDark ? 0.14 : 0.07),
              borderRadius: const BorderRadius.only(topLeft: Radius.circular(9), topRight: Radius.circular(9)),
              border: Border(bottom: BorderSide(color: accentColor.withValues(alpha: 0.25))),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                  child: Row(
                    children: [
                      Icon(icon, size: 16, color: accentColor),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          title,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: accentColor),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  _formatCurrency(totalValue),
                  style: bmTabularStyle(fontSize: 13, fontWeight: FontWeight.w800, color: accentColor),
                ),
              ],
            ),
          ),
          if (items.isEmpty)
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text('No active entries recorded.', style: TextStyle(fontSize: 12, color: tokens.textMuted)),
            )
          else
            ListView.separated(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              itemCount: items.length,
              separatorBuilder: (_, __) => Divider(height: 1, color: tokens.borderSubtle),
              itemBuilder: (context, idx) {
                final item = items[idx];
                final isOpening = item.$1.contains('Opening');
                return Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Expanded(
                        child: Text(
                          item.$1,
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: isOpening ? FontWeight.w700 : FontWeight.w500,
                            color: tokens.textSecondary,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        _formatCurrency(item.$2),
                        style: bmTabularStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                          color: item.$2 > 0 ? (isCredit ? tokens.dangerText : tokens.successText) : tokens.textLight,
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
        ],
      ),
    );
  }

  Widget _buildMasterEodControls(MasterCashbookDailyData data, bool isMobile) {
    final tokens = IcareSurfaceTokens.of(context);
    final isAm = _isAm;
    final stLower = data.status.trim().toLowerCase();
    final eodUpper = (data.eodConfirmationStatus ?? '').trim().toUpperCase();
    final isVerified = stLower == 'verified' || eodUpper == 'CONFIRMED' || eodUpper == 'AREA_LOCKED';
    final isClosed = isVerified || stLower == 'closed' || (!data.isOpen && data.openReason.toLowerCase().contains('closed'));
    final isReturned = stLower == 'returned' || eodUpper == 'REJECTED';
    final hasPendingExpenses = data.pendingCoExpenses.isNotEmpty;
    final canTriggerClose = !isAm && data.canCloseDay && data.isOpen && !isClosed && !hasPendingExpenses;

    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: tokens.surface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: tokens.borderSubtle),
        boxShadow: tokens.isDark
            ? null
            : [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.02),
                  blurRadius: 4,
                  offset: const Offset(0, 1),
                ),
              ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(7),
                decoration: BoxDecoration(
                  color: tokens.surfaceSubtle,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Icon(Icons.shield_outlined, size: 20, color: tokens.textPrimary),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      isMobile
                          ? (isAm ? 'Vault Status' : 'Day Close')
                          : (isAm ? 'Daily Vault Verification Status' : 'Master Cashbook End-of-Day Close'),
                      style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: tokens.textPrimary),
                    ),
                    Text(
                      isMobile
                          ? '${data.date} · ${_formatCurrency(data.closingBalance)}'
                          : 'Operational Date: ${data.date} • Branch Closing Balance: ${_formatCurrency(data.closingBalance)}',
                      style: bmTabularStyle(fontSize: 12, color: tokens.textMuted),
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (data.eodNotes != null && data.eodNotes!.trim().isNotEmpty) ...[
            const SizedBox(height: 12),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: isReturned ? tokens.dangerBg : tokens.infoBg,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: isReturned ? tokens.dangerBorder : tokens.infoBorder),
              ),
              child: Text(
                isReturned
                    ? '${isMobile ? 'Return Note' : 'Area Manager Return Note'}: ${data.eodNotes!}'
                    : '${isMobile ? 'Note' : 'Supervisory Note'}: ${data.eodNotes!}',
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: isReturned ? tokens.dangerText : tokens.infoText,
                ),
              ),
            ),
          ],
          const SizedBox(height: 14),
          if (isVerified)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: tokens.successBg,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: tokens.successBorder),
              ),
              child: Row(
                children: [
                  Icon(Icons.verified_outlined, color: tokens.successDot, size: 20),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      isMobile
                          ? 'Verified · ${data.date}'
                          : 'Verified by Area Manager for ${data.date} • Branch closing balance finalized.',
                      style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: tokens.successText),
                    ),
                  ),
                ],
              ),
            )
          else if (isClosed)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: tokens.infoBg,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: tokens.infoBorder),
              ),
              child: Row(
                children: [
                  Icon(Icons.check_circle_outline, color: tokens.infoText, size: 20),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      isMobile
                          ? 'Closed · Awaiting AM review'
                          : 'Day Close Executed for ${data.date} • Pending Area Manager sign-off.',
                      style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: tokens.infoText),
                    ),
                  ),
                ],
              ),
            )
          else if (isAm)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: tokens.brandSoftBg,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: tokens.brandSoftBorder),
              ),
              child: Row(
                children: [
                  Icon(Icons.visibility_outlined, color: tokens.brandPrimary, size: 20),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      isMobile
                          ? 'Read-only · BM closes day'
                          : 'Read-only supervisory view for ${data.date}. Day Close is initiated by the Branch Manager from this panel.',
                      style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: tokens.brandSoftText),
                    ),
                  ),
                ],
              ),
            )
          else ...[
            if (!data.isOpen)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: tokens.warningBg,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: tokens.warningBorder),
                ),
                child: Row(
                  children: [
                    Icon(Icons.lock_outlined, color: tokens.warningDot, size: 20),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        isMobile
                            ? 'Day close unavailable · ${data.openReason}'
                            : 'Day Close is unavailable (${data.openReason}).',
                        style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: tokens.warningText),
                      ),
                    ),
                  ],
                ),
              )
            else ...[
              if (hasPendingExpenses) ...[
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: tokens.warningBg,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: tokens.warningBorder),
                  ),
                  child: isMobile
                      ? Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Text(
                              '${data.pendingCoExpenses.length} pending expense${data.pendingCoExpenses.length == 1 ? '' : 's'} to review',
                              style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: tokens.warningText),
                            ),
                            const SizedBox(height: 8),
                            OutlinedButton.icon(
                              onPressed: () => setState(() => _tabController.animateTo(1)),
                              icon: const Icon(Icons.pending_actions_outlined, size: 15),
                              label: Text('Review Expenses (${data.pendingCoExpenses.length})'),
                            ),
                          ],
                        )
                      : Row(
                          children: [
                            Icon(Icons.pending_actions_outlined, size: 18, color: tokens.warningDot),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                'Approve or reject ${data.pendingCoExpenses.length} pending field cash expense request(s) before closing the business day.',
                                style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: tokens.warningText),
                              ),
                            ),
                            const SizedBox(width: 10),
                            OutlinedButton(
                              onPressed: () => setState(() => _tabController.animateTo(1)),
                              child: Text('Review Pending Expenses (${data.pendingCoExpenses.length})'),
                            ),
                          ],
                        ),
                ),
                const SizedBox(height: 12),
              ],
              SizedBox(
                width: isMobile ? double.infinity : null,
                child: ElevatedButton.icon(
                  onPressed: (_isExecutingEod || !canTriggerClose)
                      ? null
                      : () => _confirmAndExecuteEod(data.date, data.closingBalance),
                  icon: _isExecutingEod
                      ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2))
                      : const Icon(Icons.shield_outlined, size: 17),
                  label: Text(
                    _isExecutingEod
                        ? 'Closing Day...'
                        : (isMobile ? 'Close Day' : 'Execute EOD Day Close'),
                    style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5),
                  ),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: tokens.brandPrimaryDark,
                    foregroundColor: Colors.white,
                    disabledBackgroundColor: tokens.surfaceHover,
                    disabledForegroundColor: tokens.textMuted,
                    minimumSize: isMobile ? const Size(0, 46) : null,
                    padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 14),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                  ),
                ),
              ),
            ],
          ],
        ],
      ),
    );
  }

  // ==========================================
  // TAB 1 (INDEX 1): TREASURY & BANK OPS
  // ==========================================

  Widget _buildTabTreasuryOps(bool isMobile) {
    final tokens = IcareSurfaceTokens.of(context);
    final branches = _getAvailableBranches();
    if (_selectedBranchTab1 == null && branches.isNotEmpty) {
      _selectedBranchTab1 = branches.first;
    }
    final activeBranch = _selectedBranchTab1;
    final key = '${_formatDate(_selectedDateTab1)}||${activeBranch ?? ""}';
    final asyncDaily = ref.watch(masterDailyCashbookProvider(key));

    return asyncDaily.when(
      loading: () => const IcareTableSkeleton(rowCount: 6, hasFilterBar: false),
      error: (err, _) {
        final errDetails = AppErrorDetails.from(err);
        return IcareCard(
          topAccentColor: tokens.dangerDot,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(errDetails.title, style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: tokens.dangerText)),
              const SizedBox(height: 6),
              Text(errDetails.message, style: TextStyle(fontSize: 12.5, color: tokens.textSecondary)),
            ],
          ),
        );
      },
      data: (data) {
        final isAm = _isAm;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _buildTab1ControlBar(data, isMobile),
            const SizedBox(height: 14),
            _buildClosingBalanceBanner(data.closingBalance, data.bankBalance),
            const SizedBox(height: 18),
            if (!isAm) ...[
              _buildPendingCoExpensesSection(data, isMobile),
              const SizedBox(height: 18),
              _buildTreasuryActionPanel(data, isMobile),
              const SizedBox(height: 18),
            ],
            _buildBranchWithdrawalsTracker(data, isMobile),
            const SizedBox(height: 20),
            _buildErrorCorrectionHub(data, isMobile),
            const SizedBox(height: 20),
            _buildTreasuryActivityLog(data, isMobile),
          ],
        );
      },
    );
  }

  Widget _buildPendingCoExpensesSection(MasterCashbookDailyData data, bool isMobile) {
    final tokens = IcareSurfaceTokens.of(context);
    final pending = data.pendingCoExpenses;
    return IcareCard(
      padding: EdgeInsets.all(isMobile ? 14 : 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.receipt_long_outlined, size: 18, color: pending.isNotEmpty ? tokens.warningDot : tokens.successDot),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  isMobile
                      ? 'Pending CO Expenses (${pending.length})'
                      : 'Pending CO Field Cash Expense Requests (${pending.length})',
                  style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: tokens.textPrimary),
                ),
              ),
            ],
          ),
          if (!isMobile) ...[
            const SizedBox(height: 4),
            Text(
              'Field expenses paid out of unbanked physical collections require Branch Manager authorization.',
              style: TextStyle(fontSize: 12, color: tokens.textMuted),
            ),
          ],
          const SizedBox(height: 12),
          if (pending.isEmpty)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: tokens.successBg,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: tokens.successBorder),
              ),
              child: Text(
                isMobile ? 'No pending expense requests.' : 'No pending officer field cash expense requests.',
                style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: tokens.successText),
              ),
            )
          else
            ...pending.map((req) {
              return Container(
                margin: const EdgeInsets.only(bottom: 10),
                padding: const EdgeInsets.all(12),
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
                                  req.officerName ?? req.requestedByName,
                                  style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700, color: tokens.textPrimary),
                                ),
                              ),
                              Text(
                                _formatCurrency(req.amount),
                                style: bmTabularStyle(fontSize: 14, fontWeight: FontWeight.w800, color: tokens.dangerText),
                              ),
                            ],
                          ),
                          const SizedBox(height: 4),
                          Text('Date: ${req.postingDate}${req.subAccountLabel != null && req.subAccountLabel!.isNotEmpty ? " • ${req.subAccountLabel}" : ""}${req.reference != null ? " • Ref: ${req.reference}" : ""}',
                              style: TextStyle(fontSize: 11.5, color: tokens.textMuted)),
                          const SizedBox(height: 4),
                          Text('Reason: ${req.reason}', style: TextStyle(fontSize: 12.5, color: tokens.textSecondary)),
                          const SizedBox(height: 10),
                          Row(
                            children: [
                              Expanded(
                                child: OutlinedButton(
                                  onPressed: _isSubmittingTreasury ? null : () => _handleRejectCoExpense(req, _selectedBranchTab1),
                                  style: OutlinedButton.styleFrom(
                                    foregroundColor: tokens.dangerText,
                                    side: BorderSide(color: tokens.dangerBorder),
                                    minimumSize: const Size(0, 44),
                                  ),
                                  child: const Text('Reject', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 12)),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: ElevatedButton(
                                  onPressed: _isSubmittingTreasury ? null : () => _handleApproveCoExpense(req, _selectedBranchTab1),
                                  style: ElevatedButton.styleFrom(
                                    backgroundColor: tokens.brandPrimaryDark,
                                    foregroundColor: Colors.white,
                                    minimumSize: const Size(0, 44),
                                  ),
                                  child: const Text('Approve & Post', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 12)),
                                ),
                              ),
                            ],
                          ),
                        ],
                      )
                    : Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Text(req.officerName ?? req.requestedByName, style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700, color: tokens.textPrimary)),
                                    const SizedBox(width: 10),
                                    Text(_formatCurrency(req.amount), style: bmTabularStyle(fontSize: 13.5, fontWeight: FontWeight.w800, color: tokens.dangerText)),
                                  ],
                                ),
                                const SizedBox(height: 3),
                                Text('Date: ${req.postingDate}${req.subAccountLabel != null && req.subAccountLabel!.isNotEmpty ? " • ${req.subAccountLabel}" : ""}${req.reference != null ? " • Ref: ${req.reference}" : ""} • Reason: ${req.reason}',
                                    style: TextStyle(fontSize: 12, color: tokens.textSecondary)),
                              ],
                            ),
                          ),
                          const SizedBox(width: 10),
                          OutlinedButton(
                            onPressed: _isSubmittingTreasury ? null : () => _handleRejectCoExpense(req, _selectedBranchTab1),
                            style: OutlinedButton.styleFrom(foregroundColor: tokens.dangerText, side: BorderSide(color: tokens.dangerBorder)),
                            child: const Text('Reject', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 12)),
                          ),
                          const SizedBox(width: 8),
                          ElevatedButton(
                            onPressed: _isSubmittingTreasury ? null : () => _handleApproveCoExpense(req, _selectedBranchTab1),
                            style: ElevatedButton.styleFrom(backgroundColor: tokens.brandPrimaryDark, foregroundColor: Colors.white),
                            child: const Text('Approve & Post', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 12)),
                          ),
                        ],
                      ),
              );
            }),
        ],
      ),
    );
  }

  Widget _buildMobileTreasuryQuickGrid(MasterCashbookDailyData data, {bool includeCloseDay = true}) {
    final tokens = IcareSurfaceTokens.of(context);
    final stLower = data.status.trim().toLowerCase();
    final eodUpper = (data.eodConfirmationStatus ?? '').trim().toUpperCase();
    final isVerified = stLower == 'verified' || eodUpper == 'CONFIRMED' || eodUpper == 'AREA_LOCKED';
    final isClosed = isVerified || stLower == 'closed' || (!data.isOpen && data.openReason.toLowerCase().contains('closed'));
    final canTriggerClose = includeCloseDay && !_isAm && data.canCloseDay && data.isOpen && !isClosed && data.pendingCoExpenses.isEmpty;

    Widget buildActionTile({
      required IconData icon,
      required String label,
      required Color color,
      required int tabIdx,
    }) {
      return Expanded(
        child: Material(
          color: tokens.surface,
          borderRadius: BorderRadius.circular(10),
          child: InkWell(
            onTap: () => _openTreasuryFormSheet(data, tabIdx),
            borderRadius: BorderRadius.circular(10),
            child: Container(
              constraints: const BoxConstraints(minHeight: 50),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: tokens.borderSubtle),
              ),
              child: Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(6),
                    decoration: BoxDecoration(
                      color: color.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Icon(icon, size: 17, color: color),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                        color: tokens.textPrimary,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            buildActionTile(
              icon: Icons.upload_outlined,
              label: 'Bank Deposit',
              color: tokens.brandPrimary,
              tabIdx: 0,
            ),
            const SizedBox(width: 8),
            buildActionTile(
              icon: Icons.receipt_long_outlined,
              label: 'Cash Expense',
              color: tokens.warningDot,
              tabIdx: 1,
            ),
          ],
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            buildActionTile(
              icon: Icons.send_outlined,
              label: 'Bank Withdrawal',
              color: tokens.infoDot,
              tabIdx: 2,
            ),
            const SizedBox(width: 8),
            buildActionTile(
              icon: Icons.south_west_rounded,
              label: 'Bank Funding',
              color: tokens.successDot,
              tabIdx: 3,
            ),
          ],
        ),
        if (canTriggerClose) ...[
          const SizedBox(height: 8),
          SizedBox(
            width: double.infinity,
            child: ElevatedButton.icon(
              onPressed: _isExecutingEod ? null : () => _confirmAndExecuteEod(data.date, data.closingBalance),
              icon: _isExecutingEod
                  ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2))
                  : const Icon(Icons.shield_outlined, size: 17),
              label: Text(
                _isExecutingEod ? 'Closing Day...' : 'Close Day',
                style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
              ),
              style: ElevatedButton.styleFrom(
                backgroundColor: tokens.brandPrimaryDark,
                foregroundColor: Colors.white,
                minimumSize: const Size(0, 46),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
              ),
            ),
          ),
        ],
      ],
    );
  }

  Future<void> _openTreasuryFormSheet(MasterCashbookDailyData data, int tabIdx) async {
    setState(() => _treasuryActionTab = tabIdx);
    const titles = ['Bank Deposit', 'Cash Expense', 'Bank Withdrawal', 'Bank Funding'];
    final title = titles[tabIdx.clamp(0, titles.length - 1)];

    await showIcareAdaptiveSheet<void>(
      context: context,
      mobileBreakpoint: IcareSpacing.breakpointMobile,
      enablePeekSnap: false,
      mobileHeightFactor: 0.90,
      desktopConstraints: const BoxConstraints(maxWidth: 540, maxHeight: 720),
      builder: (sheetCtx, isDialog) {
        final tokens = IcareSurfaceTokens.of(sheetCtx);
        return StatefulBuilder(
          builder: (ctx, setSheetState) {
            return Material(
              color: tokens.surfaceElevated,
              child: SafeArea(
                top: false,
                child: Padding(
                  padding: EdgeInsets.only(bottom: MediaQuery.of(ctx).viewInsets.bottom),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(
                                title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800, color: tokens.textPrimary),
                              ),
                            ),
                            IconButton(
                              onPressed: () => Navigator.of(ctx).pop(),
                              icon: const Icon(Icons.close, size: 20),
                            ),
                          ],
                        ),
                      ),
                      Divider(height: 1, color: tokens.borderSubtle),
                      Flexible(
                        child: SingleChildScrollView(
                          padding: const EdgeInsets.all(16),
                          child: _buildTreasuryFormContent(
                            data,
                            tabIdx,
                            isMobile: true,
                            setSheetState: setSheetState,
                            sheetCtx: ctx,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }

  Widget _buildTreasuryFormContent(
    MasterCashbookDailyData data,
    int tabIdx, {
    required bool isMobile,
    StateSetter? setSheetState,
    BuildContext? sheetCtx,
  }) {
    final tokens = IcareSurfaceTokens.of(context);
    void updateState(VoidCallback fn) {
      setState(fn);
      if (setSheetState != null) setSheetState(() {});
    }

    final officerUsernames = {'', ...data.officers.map((o) => o.username)};
    final safeDepositOfficer = officerUsernames.contains(_depositOfficer) ? _depositOfficer : '';
    final safeExpenseOfficer = officerUsernames.contains(_expenseOfficer) ? _expenseOfficer : '';

    final catalog = ref.watch(treasuryCategoriesCatalogProvider).valueOrNull ?? TreasuryCategoriesCatalog.fallback;
    final bankOptions = catalog.bankAccounts.isNotEmpty ? catalog.bankAccounts : TreasuryCategoriesCatalog.fallback.bankAccounts;
    final withdrawalCatOptions = catalog.withdrawalCategories.isNotEmpty ? catalog.withdrawalCategories : TreasuryCategoriesCatalog.fallback.withdrawalCategories;
    final fundingSourceOptions = catalog.fundingSources.isNotEmpty ? catalog.fundingSources : TreasuryCategoriesCatalog.fallback.fundingSources;
    final vaultExpenseItems = catalog.itemsForChannel('VAULT', nonSalaryOnly: true);
    final bankSalaryItems = catalog.itemsForChannel('BANK', salaryOnly: true);
    final bankExpenseItems = catalog.itemsForChannel('BANK', nonSalaryOnly: true);

    Widget buildBankDropdown(String value, ValueChanged<String> onChanged) {
      final safeVal = bankOptions.any((b) => b.code == value) ? value : bankOptions.first.code;
      return DropdownButtonFormField<String>(
        value: safeVal,
        isExpanded: true,
        dropdownColor: tokens.surfaceElevated,
        decoration: InputDecoration(
          labelText: isMobile ? 'Bank Account' : 'Commercial Bank Account',
          filled: true,
          fillColor: tokens.surfaceSubtle,
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide(color: tokens.borderSubtle)),
          contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        ),
        items: bankOptions.map((b) => DropdownMenuItem(value: b.code, child: Text(b.label, overflow: TextOverflow.ellipsis))).toList(),
        onChanged: (v) {
          if (v != null) onChanged(v);
        },
      );
    }

    Widget buildSubCategoryDropdown({
      required List<ExpenseCategoryOption> items,
      required String? value,
      required ValueChanged<String?> onChanged,
      required String label,
      required String defaultLabel,
    }) {
      final safeVal = (value != null && items.any((i) => i.code == value)) ? value : null;
      return DropdownButtonFormField<String?>(
        value: safeVal,
        isExpanded: true,
        dropdownColor: tokens.surfaceElevated,
        decoration: InputDecoration(
          labelText: label,
          filled: true,
          fillColor: tokens.surfaceSubtle,
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide(color: tokens.borderSubtle)),
          contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        ),
        items: [
          DropdownMenuItem<String?>(value: null, child: Text(defaultLabel, overflow: TextOverflow.ellipsis)),
          ...items.map((item) => DropdownMenuItem<String?>(value: item.code, child: Text(item.label, overflow: TextOverflow.ellipsis))),
        ],
        onChanged: onChanged,
      );
    }

    Widget buildOfficerDropdown(String value, ValueChanged<String> onChanged, String label) {
      return DropdownButtonFormField<String>(
        value: value,
        isExpanded: true,
        dropdownColor: tokens.surfaceElevated,
        decoration: InputDecoration(
          labelText: label,
          filled: true,
          fillColor: tokens.surfaceSubtle,
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide(color: tokens.borderSubtle)),
          contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        ),
        items: [
          const DropdownMenuItem<String>(value: '', child: Text('Branch Custody (Direct)', overflow: TextOverflow.ellipsis)),
          ...data.officers.map((o) => DropdownMenuItem<String>(value: o.username, child: Text(o.display, overflow: TextOverflow.ellipsis))),
        ],
        onChanged: (v) {
          if (v != null) onChanged(v);
        },
      );
    }

    if (tabIdx == 0) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (!isMobile) ...[
            Text('Deposit Unbanked Physical Cash to Branch Bank Account', style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700, color: tokens.textPrimary)),
            const SizedBox(height: 4),
            Text('Reduces physical unbanked vault cash and posts directly to Branch Bank Reserve.', style: TextStyle(fontSize: 11.5, color: tokens.textMuted)),
            const SizedBox(height: 12),
          ] else ...[
            Text('Vault to Branch Bank', style: TextStyle(fontSize: 12, color: tokens.textMuted)),
            const SizedBox(height: 10),
          ],
          buildOfficerDropdown(safeDepositOfficer, (v) => updateState(() => _depositOfficer = v), isMobile ? 'Officer' : 'Officer / Vault Attribution'),
          const SizedBox(height: 10),
          buildBankDropdown(_depositBankCode, (v) => updateState(() => _depositBankCode = v)),
          const SizedBox(height: 10),
          if (isMobile) ...[
            _buildNumberInputField('Amount', _depAmtCtrl),
            const SizedBox(height: 10),
            _buildTextInputField('Slip Ref (Optional)', _depRefCtrl, placeholder: 'SLIP-2041'),
          ] else
            Row(
              children: [
                Expanded(child: _buildNumberInputField('Deposit Amount', _depAmtCtrl)),
                const SizedBox(width: 12),
                Expanded(child: _buildTextInputField('Deposit Slip / Reference (Optional)', _depRefCtrl, placeholder: 'e.g., SLIP-2041')),
              ],
            ),
          const SizedBox(height: 10),
          _buildTextInputField(isMobile ? 'Narration' : 'Reason / Narration', _depReasonCtrl, placeholder: isMobile ? 'Daily cash sweep' : 'e.g., Cash sweep from daily collections to bank'),
          const SizedBox(height: 14),
          SizedBox(
            width: isMobile ? double.infinity : null,
            height: isMobile ? 46 : 42,
            child: ElevatedButton.icon(
              onPressed: (_isSubmittingTreasury || !data.isOpen)
                  ? null
                  : () async {
                      await _handlePostBankDeposit(data);
                      if (setSheetState != null && sheetCtx != null && sheetCtx.mounted) {
                        if (_depAmtCtrl.text.isEmpty && _depReasonCtrl.text.isEmpty) {
                          Navigator.of(sheetCtx).pop();
                        } else {
                          setSheetState(() {});
                        }
                      }
                    },
              icon: _isSubmittingTreasury ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2)) : const Icon(Icons.upload_outlined, size: 17),
              label: const Text('Record Bank Deposit', style: TextStyle(fontWeight: FontWeight.w700)),
              style: ElevatedButton.styleFrom(backgroundColor: tokens.brandPrimaryDark, foregroundColor: Colors.white),
            ),
          ),
        ],
      );
    } else if (tabIdx == 1) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (!isMobile) ...[
            Text('Post Local Physical Field Cash Expense (BM Authority)', style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700, color: tokens.textPrimary)),
            const SizedBox(height: 4),
            Text('Records cash removed from field collections for approved local branch expenses.', style: TextStyle(fontSize: 11.5, color: tokens.textMuted)),
            const SizedBox(height: 12),
          ] else ...[
            Text('BM approval applied', style: TextStyle(fontSize: 12, color: tokens.textMuted)),
            const SizedBox(height: 10),
          ],
          buildOfficerDropdown(safeExpenseOfficer, (v) => updateState(() => _expenseOfficer = v), isMobile ? 'Officer / Branch' : 'Attributed Officer / Branch'),
          const SizedBox(height: 10),
          buildSubCategoryDropdown(
            items: vaultExpenseItems,
            value: _expenseSubCode,
            onChanged: (v) => updateState(() => _expenseSubCode = v),
            label: 'Expense Category',
            defaultLabel: 'General Office Expense',
          ),
          const SizedBox(height: 10),
          if (isMobile) ...[
            _buildNumberInputField('Amount', _expAmtCtrl),
            const SizedBox(height: 10),
            _buildTextInputField('Voucher Ref (Optional)', _expRefCtrl, placeholder: 'VCH-104'),
          ] else
            Row(
              children: [
                Expanded(child: _buildNumberInputField('Expense Amount', _expAmtCtrl)),
                const SizedBox(width: 12),
                Expanded(child: _buildTextInputField('Voucher / Receipt Ref (Optional)', _expRefCtrl, placeholder: 'e.g., VCH-104')),
              ],
            ),
          const SizedBox(height: 10),
          _buildTextInputField(isMobile ? 'Reason' : 'Operational Reason', _expReasonCtrl, placeholder: isMobile ? 'Recovery visit transport' : 'e.g., Field transport for loan recovery visit'),
          const SizedBox(height: 14),
          SizedBox(
            width: isMobile ? double.infinity : null,
            height: isMobile ? 46 : 42,
            child: ElevatedButton.icon(
              onPressed: (_isSubmittingTreasury || !data.isOpen)
                  ? null
                  : () async {
                      await _handlePostCashExpense(data);
                      if (setSheetState != null && sheetCtx != null && sheetCtx.mounted) {
                        if (_expAmtCtrl.text.isEmpty && _expReasonCtrl.text.isEmpty) {
                          Navigator.of(sheetCtx).pop();
                        } else {
                          setSheetState(() {});
                        }
                      }
                    },
              icon: _isSubmittingTreasury ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2)) : const Icon(Icons.receipt_long_outlined, size: 17),
              label: Text(isMobile ? 'Post Expense' : 'Authorize & Post Local Expense', style: const TextStyle(fontWeight: FontWeight.w700)),
              style: ElevatedButton.styleFrom(backgroundColor: tokens.warningDot, foregroundColor: Colors.white),
            ),
          ),
        ],
      );
    } else if (tabIdx == 2) {
      final safeWdCat = withdrawalCatOptions.any((c) => c.code == _wdCategory) ? _wdCategory : withdrawalCatOptions.first.code;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (!isMobile) ...[
            Text('Request Manual Branch Bank Withdrawal (Area Manager Approval)', style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700, color: tokens.textPrimary)),
            const SizedBox(height: 4),
            Text('Paid directly from Branch Commercial Bank Reserve upon Area Manager approval (zero physical Vault cash impact).', style: TextStyle(fontSize: 11.5, color: tokens.textMuted)),
            const SizedBox(height: 12),
          ] else ...[
            Text('Requires AM approval', style: TextStyle(fontSize: 12, color: tokens.textMuted)),
            const SizedBox(height: 10),
          ],
          DropdownButtonFormField<String>(
            value: safeWdCat,
            isExpanded: true,
            dropdownColor: tokens.surfaceElevated,
            decoration: InputDecoration(
              labelText: 'Withdrawal Category',
              filled: true,
              fillColor: tokens.surfaceSubtle,
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide(color: tokens.borderSubtle)),
              contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            ),
            items: withdrawalCatOptions.map((e) => DropdownMenuItem(value: e.code, child: Text(e.label, overflow: TextOverflow.ellipsis))).toList(),
            onChanged: (v) {
              if (v != null) {
                updateState(() {
                  _wdCategory = v;
                  _wdSubCode = null;
                });
              }
            },
          ),
          if (safeWdCat == 'STAFF_SALARY') ...[
            const SizedBox(height: 10),
            buildSubCategoryDropdown(
              items: bankSalaryItems,
              value: _wdSubCode,
              onChanged: (v) => updateState(() => _wdSubCode = v),
              label: 'Salary Breakdown',
              defaultLabel: 'General Staff Salary',
            ),
          ] else if (safeWdCat == 'BANK_OFFICE_EXPENSE' || safeWdCat == 'OTHER_BANK_WITHDRAWAL') ...[
            const SizedBox(height: 10),
            buildSubCategoryDropdown(
              items: bankExpenseItems,
              value: _wdSubCode,
              onChanged: (v) => updateState(() => _wdSubCode = v),
              label: 'Expense Classification',
              defaultLabel: 'General Office Expense',
            ),
          ],
          const SizedBox(height: 10),
          buildBankDropdown(_wdBankCode, (v) => updateState(() => _wdBankCode = v)),
          const SizedBox(height: 10),
          if (isMobile) ...[
            _buildNumberInputField('Amount', _wdAmtCtrl),
            const SizedBox(height: 10),
            _buildTextInputField('Payee (Optional)', _wdBeneficiaryCtrl, placeholder: 'Office diesel'),
          ] else
            Row(
              children: [
                Expanded(child: _buildNumberInputField('Withdrawal Amount', _wdAmtCtrl)),
                const SizedBox(width: 12),
                Expanded(child: _buildTextInputField('Beneficiary / Payee (Optional)', _wdBeneficiaryCtrl, placeholder: 'e.g., Office Diesel / Staff Payroll')),
              ],
            ),
          const SizedBox(height: 10),
          _buildTextInputField(isMobile ? 'Bank Ref (Optional)' : 'Bank Reference / Memo (Optional)', _wdRefCtrl, placeholder: isMobile ? 'TRF-998' : 'e.g., TRF-998'),
          const SizedBox(height: 10),
          _buildTextInputField(isMobile ? 'Reason' : 'Mandatory Reason for Area Manager', _wdReasonCtrl, placeholder: isMobile ? 'Purpose of outflow' : 'Explain exact purpose of this branch bank outflow...'),
          const SizedBox(height: 14),
          SizedBox(
            width: isMobile ? double.infinity : null,
            height: isMobile ? 46 : 42,
            child: ElevatedButton.icon(
              onPressed: (_isSubmittingTreasury || !data.isOpen)
                  ? null
                  : () async {
                      await _handleSubmitBankWithdrawal(data);
                      if (setSheetState != null && sheetCtx != null && sheetCtx.mounted) {
                        if (_wdAmtCtrl.text.isEmpty && _wdReasonCtrl.text.isEmpty) {
                          Navigator.of(sheetCtx).pop();
                        } else {
                          setSheetState(() {});
                        }
                      }
                    },
              icon: _isSubmittingTreasury ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2)) : const Icon(Icons.send_outlined, size: 17),
              label: Text(isMobile ? 'Submit Request' : 'Submit to Area Manager', style: const TextStyle(fontWeight: FontWeight.w700)),
              style: ElevatedButton.styleFrom(backgroundColor: tokens.brandPrimaryDark, foregroundColor: Colors.white),
            ),
          ),
        ],
      );
    } else {
      final safeFundSrc = fundingSourceOptions.any((s) => s.code == _fundingSource) ? _fundingSource : fundingSourceOptions.first.code;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (!isMobile) ...[
            Text('Record Branch Bank Funding Received', style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700, color: tokens.textPrimary)),
            const SizedBox(height: 4),
            Text('Records inbound funds credited to Branch Bank Account from Head Office, Asset, Branch Office, Other Area, or Internal Fund.', style: TextStyle(fontSize: 11.5, color: tokens.textMuted)),
            const SizedBox(height: 12),
          ] else ...[
            Text('Posted to Branch Bank', style: TextStyle(fontSize: 12, color: tokens.textMuted)),
            const SizedBox(height: 10),
          ],
          DropdownButtonFormField<String>(
            value: safeFundSrc,
            isExpanded: true,
            dropdownColor: tokens.surfaceElevated,
            decoration: InputDecoration(
              labelText: 'Funding Source',
              filled: true,
              fillColor: tokens.surfaceSubtle,
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide(color: tokens.borderSubtle)),
              contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            ),
            items: fundingSourceOptions.map((e) => DropdownMenuItem(value: e.code, child: Text(e.label, overflow: TextOverflow.ellipsis))).toList(),
            onChanged: (v) {
              if (v != null) updateState(() => _fundingSource = v);
            },
          ),
          const SizedBox(height: 10),
          buildBankDropdown(_fundingBankCode, (v) => updateState(() => _fundingBankCode = v)),
          const SizedBox(height: 10),
          if (isMobile) ...[
            _buildNumberInputField('Amount', _fundAmtCtrl),
            const SizedBox(height: 10),
            _buildTextInputField('Transfer Ref (Optional)', _fundRefCtrl, placeholder: 'HO-CR-551'),
          ] else
            Row(
              children: [
                Expanded(child: _buildNumberInputField('Amount Credited', _fundAmtCtrl)),
                const SizedBox(width: 12),
                Expanded(child: _buildTextInputField('Transfer Reference (Optional)', _fundRefCtrl, placeholder: 'e.g., HO-CR-551')),
              ],
            ),
          const SizedBox(height: 10),
          _buildTextInputField(isMobile ? 'Narration' : 'Reason / Narration', _fundReasonCtrl, placeholder: isMobile ? 'HO float allocation' : 'e.g., Weekly disbursement float allocation from Head Office'),
          const SizedBox(height: 14),
          SizedBox(
            width: isMobile ? double.infinity : null,
            height: isMobile ? 46 : 42,
            child: ElevatedButton.icon(
              onPressed: (_isSubmittingTreasury || !data.isOpen)
                  ? null
                  : () async {
                      await _handlePostBankFundingIn(data);
                      if (setSheetState != null && sheetCtx != null && sheetCtx.mounted) {
                        if (_fundAmtCtrl.text.isEmpty && _fundReasonCtrl.text.isEmpty) {
                          Navigator.of(sheetCtx).pop();
                        } else {
                          setSheetState(() {});
                        }
                      }
                    },
              icon: _isSubmittingTreasury ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2)) : const Icon(Icons.south_west_rounded, size: 17),
              label: Text(isMobile ? 'Record Funding' : 'Record Funding Receipt', style: const TextStyle(fontWeight: FontWeight.w700)),
              style: ElevatedButton.styleFrom(backgroundColor: tokens.brandPrimaryDark, foregroundColor: Colors.white),
            ),
          ),
        ],
      );
    }
  }

  Widget _buildTreasuryActionPanel(MasterCashbookDailyData data, bool isMobile) {
    final tokens = IcareSurfaceTokens.of(context);
    if (isMobile) {
      return IcareCard(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Treasury Actions', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: tokens.textPrimary)),
            if (!data.isOpen) ...[
              const SizedBox(height: 8),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(color: tokens.warningBg, borderRadius: BorderRadius.circular(6), border: Border.all(color: tokens.warningBorder)),
                child: Text(
                  'Closed · ${data.openReason}',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: tokens.warningText),
                ),
              ),
            ],
            const SizedBox(height: 12),
            _buildMobileTreasuryQuickGrid(data, includeCloseDay: false),
          ],
        ),
      );
    }

    final actionTabs = [
      (0, 'Bank Deposit'),
      (1, 'Local Cash Expense'),
      (2, 'Request Bank Withdrawal'),
      (3, 'Bank Funding In'),
    ];
    final activeForm = _buildTreasuryFormContent(data, _treasuryActionTab, isMobile: false);

    return IcareCard(
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Record Branch Treasury Movement', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: tokens.textPrimary)),
          const SizedBox(height: 3),
          Text('Append-only audited postings across Vault Custody and Branch Bank Reserve.', style: TextStyle(fontSize: 11.5, color: tokens.textMuted)),
          if (!data.isOpen) ...[
            const SizedBox(height: 10),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(color: tokens.warningBg, borderRadius: BorderRadius.circular(6), border: Border.all(color: tokens.warningBorder)),
              child: Text('Operational date ${data.date} is closed (${data.openReason}). New postings are disabled.',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: tokens.warningText)),
            ),
          ],
          const SizedBox(height: 12),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: actionTabs.map((t) {
                final sel = _treasuryActionTab == t.$1;
                return Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: ChoiceChip(
                    label: Text(t.$2, style: TextStyle(fontSize: 12, fontWeight: sel ? FontWeight.w700 : FontWeight.w600, color: sel ? Colors.white : tokens.textSecondary)),
                    selected: sel,
                    selectedColor: tokens.brandPrimaryDark,
                    backgroundColor: tokens.surfaceSubtle,
                    side: BorderSide(color: sel ? tokens.brandPrimaryDark : tokens.borderStrong),
                    onSelected: (_) => setState(() => _treasuryActionTab = t.$1),
                  ),
                );
              }).toList(),
            ),
          ),
          const SizedBox(height: 14),
          activeForm,
        ],
      ),
    );
  }

  Widget _buildBranchWithdrawalsTracker(MasterCashbookDailyData data, bool isMobile) {
    final tokens = IcareSurfaceTokens.of(context);
    final reqs = data.branchWithdrawalRequests;
    return IcareCard(
      padding: EdgeInsets.all(isMobile ? 14 : 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.account_balance_outlined, size: 18, color: tokens.infoText),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  isMobile
                      ? 'Bank Withdrawals (${reqs.length})'
                      : 'Branch Bank Withdrawal Requests Tracker (${reqs.length})',
                  style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: tokens.textPrimary),
                ),
              ),
            ],
          ),
          if (!isMobile) ...[
            const SizedBox(height: 4),
            Text('Tracks manual branch bank withdrawal approvals with Area Manager sign-off status.', style: TextStyle(fontSize: 11.5, color: tokens.textMuted)),
          ],
          const SizedBox(height: 12),
          if (reqs.isEmpty)
            Text(
              isMobile
                  ? 'No bank withdrawals today.'
                  : 'No manual branch bank withdrawal requests recorded for ${data.date}.',
              style: TextStyle(fontSize: 12.5, color: tokens.textMuted),
            )
          else
            ...reqs.map((r) {
              final stU = r.status.trim().toUpperCase();
              final isApproved = stU == 'APPROVED';
              final isRejected = stU == 'REJECTED';
              final fg = isApproved ? tokens.successText : (isRejected ? tokens.dangerText : tokens.warningText);
              final bg = isApproved ? tokens.successBg : (isRejected ? tokens.dangerBg : tokens.warningBg);
              final border = isApproved ? tokens.successBorder : (isRejected ? tokens.dangerBorder : tokens.warningBorder);
              final statusText = r.statusLabel.isNotEmpty
                  ? r.statusLabel
                  : (isApproved ? 'Approved & Posted' : (isRejected ? 'Rejected' : 'Pending Area Manager'));

              return Container(
                margin: const EdgeInsets.only(bottom: 8),
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: tokens.surfaceSubtle,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: tokens.borderSubtle),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '${r.categoryLabel.isNotEmpty ? r.categoryLabel : r.category.replaceAll('_', ' ')} • ${_formatCurrency(r.amount)}',
                            style: bmTabularStyle(fontSize: 13.5, fontWeight: FontWeight.w700, color: tokens.textPrimary),
                          ),
                          const SizedBox(height: 3),
                          Text(
                            'Date: ${r.postingDate}${r.subAccountLabel != null && r.subAccountLabel!.isNotEmpty ? " • ${r.subAccountLabel}" : ""}${r.bankAccountLabel != null && r.bankAccountLabel!.isNotEmpty ? " • ${r.bankAccountLabel}" : ""}${r.beneficiary != null && r.beneficiary!.isNotEmpty ? " • Beneficiary: ${r.beneficiary}" : ""}${r.reference != null && r.reference!.isNotEmpty ? " • Ref: ${r.reference}" : ""}',
                            style: TextStyle(fontSize: 11.5, color: tokens.textMuted),
                          ),
                          const SizedBox(height: 2),
                          Text('Reason: ${r.reason}', style: TextStyle(fontSize: 12, color: tokens.textSecondary)),
                          if (r.reviewNotes != null && r.reviewNotes!.trim().isNotEmpty) ...[
                            const SizedBox(height: 2),
                            Text('Reviewer Note: ${r.reviewNotes}', style: TextStyle(fontSize: 11.5, color: fg, fontStyle: FontStyle.italic)),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(6), border: Border.all(color: border)),
                      child: Text(statusText, style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w700, color: fg)),
                    ),
                  ],
                ),
              );
            }),
        ],
      ),
    );
  }

  Widget _buildTreasuryActivityLog(MasterCashbookDailyData data, bool isMobile) {
    final tokens = IcareSurfaceTokens.of(context);
    final txs = data.treasuryTransactions;
    return IcareCard(
      padding: EdgeInsets.all(isMobile ? 14 : 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            isMobile
                ? 'Activity Log (${txs.length})'
                : 'Treasury & Bank Activity Log (${txs.length})',
            style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: tokens.textPrimary),
          ),
          if (!isMobile) ...[
            const SizedBox(height: 4),
            Text('Auditable record of branch bank deposits, local cash expenses, funding receipts, withdrawals, and reversals.',
                style: TextStyle(fontSize: 11.5, color: tokens.textMuted)),
          ],
          const SizedBox(height: 12),
          if (txs.isEmpty)
            Text(
              isMobile
                  ? 'No treasury movements today.'
                  : 'No treasury movements recorded for ${data.date}.',
              style: TextStyle(fontSize: 12.5, color: tokens.textMuted),
            )
          else
            ...txs.map((t) {
              final chanUpper = (t.paymentChannel ?? 'VAULT').trim().toUpperCase();
              final isBank = chanUpper == 'BANK';
              final title = (t.categoryLabel != null && t.categoryLabel!.isNotEmpty)
                  ? t.categoryLabel!
                  : t.transactionType.replaceAll('_', ' ');

              return Container(
                margin: const EdgeInsets.only(bottom: 8),
                padding: const EdgeInsets.all(11),
                decoration: BoxDecoration(
                  color: t.isReversal ? tokens.dangerBg : tokens.surfaceSubtle,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: t.isReversal ? tokens.dangerBorder : tokens.borderSubtle),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Wrap(
                            spacing: 6,
                            runSpacing: 4,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              Text(title, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: tokens.textPrimary)),
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
                                decoration: BoxDecoration(
                                  color: isBank ? tokens.infoBg : tokens.successBg,
                                  borderRadius: BorderRadius.circular(4),
                                  border: Border.all(color: isBank ? tokens.infoBorder : tokens.successBorder),
                                ),
                                child: Text(
                                  isBank ? 'Bank' : 'Vault',
                                  style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700, color: isBank ? tokens.infoText : tokens.successText),
                                ),
                              ),
                              if (t.isReversal)
                                Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
                                  decoration: BoxDecoration(color: tokens.dangerBg, borderRadius: BorderRadius.circular(4), border: Border.all(color: tokens.dangerBorder)),
                                  child: Text('Reversal', style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700, color: tokens.dangerText)),
                                ),
                            ],
                          ),
                          const SizedBox(height: 3),
                          Text(
                            'Date: ${t.postingDate}${t.officerName != null ? " • Officer: ${t.officerName}" : ""}${t.reference != null && t.reference!.isNotEmpty ? " • Ref: ${t.reference}" : ""}',
                            style: TextStyle(fontSize: 11, color: tokens.textMuted),
                          ),
                          if (t.remarks.trim().isNotEmpty) ...[
                            const SizedBox(height: 2),
                            Text(t.remarks, style: TextStyle(fontSize: 12, color: tokens.textSecondary)),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(width: 10),
                    Text(
                      _formatCurrency(t.amount),
                      style: bmTabularStyle(fontSize: 13.5, fontWeight: FontWeight.w800, color: t.isReversal ? tokens.dangerText : tokens.textPrimary),
                    ),
                  ],
                ),
              );
            }),
        ],
      ),
    );
  }

  Widget _buildClosingBalanceBanner(double closing, double bankBalance) {
    final tokens = IcareSurfaceTokens.of(context);
    final isZero = closing.abs() < 0.01;
    final isExcess = closing <= -0.01;
    final color = isZero ? tokens.successText : (isExcess ? tokens.warningText : tokens.infoText);
    final bg = isZero ? tokens.successBg : (isExcess ? tokens.warningBg : tokens.infoBg);
    final border = isZero ? tokens.successBorder : (isExcess ? tokens.warningBorder : tokens.infoBorder);
    final labelText = isZero
        ? 'Closing Vault Balance (Fully Remitted)'
        : (isExcess ? 'Closing Vault Balance (Excess Banked)' : 'Closing Vault Balance (Unbanked Cash)');

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: border),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Expanded(
            child: Row(
              children: [
                Icon(
                  isExcess ? Icons.trending_up_rounded : Icons.account_balance_wallet_outlined,
                  size: 18,
                  color: color,
                ),
                const SizedBox(width: 8),
                Flexible(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        labelText,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: color),
                      ),
                      Text(
                        'Branch Bank Position: ${_formatCurrency(bankBalance)}',
                        overflow: TextOverflow.ellipsis,
                        style: bmTabularStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: tokens.textSecondary),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Text(
            _formatCurrency(closing),
            style: bmTabularStyle(fontSize: 17, fontWeight: FontWeight.w800, color: color),
          ),
        ],
      ),
    );
  }

  Widget _buildErrorCorrectionHub(MasterCashbookDailyData data, bool isMobile) {
    final tokens = IcareSurfaceTokens.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Branch Error Correction & Reversals Hub',
          style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700, color: tokens.textPrimary),
        ),
        const SizedBox(height: 2),
        Text(
          'Pending reversal requests and branch corrections.',
          style: TextStyle(fontSize: 12, color: tokens.textMuted),
        ),
        const SizedBox(height: 16),
        Text(
          'Pending Branch Reversal Requests',
          style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: tokens.textSecondary),
        ),
        const SizedBox(height: 10),
        if (data.pendingReversals.isEmpty)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(color: tokens.successBg, borderRadius: BorderRadius.circular(6), border: Border.all(color: tokens.successBorder)),
            child: Text('No pending reversal requests for this branch.', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: tokens.successText)),
          )
        else
          ...data.pendingReversals.map((r) => _buildPendingReversalCard(r, isMobile)),
        const SizedBox(height: 16),
        _buildFlagTreasuryExpander(data.treasuryTransactions),
      ],
    );
  }

  (IconData, Color, Color, Color, String) _getReversalTypeInfo(String recordType, IcareSurfaceTokens tokens) {
    if (recordType.contains('Savings')) {
      return (Icons.savings_outlined, tokens.successText, tokens.successBg, tokens.successBorder, 'Savings Deposit');
    }
    if (recordType.contains('Fee')) {
      return (Icons.receipt_long_outlined, tokens.warningText, tokens.warningBg, tokens.warningBorder, 'EOD Fee');
    }
    if (recordType.contains('Expense')) {
      return (Icons.shopping_cart_outlined, tokens.dangerText, tokens.dangerBg, tokens.dangerBorder, 'Office Expense');
    }
    if (recordType.contains('Treasury')) {
      final purple = tokens.isDark ? const Color(0xFFA78BFA) : const Color(0xFF7C3AED);
      return (Icons.account_balance_outlined, purple, purple.withValues(alpha: tokens.isDark ? 0.16 : 0.08), purple.withValues(alpha: 0.35), 'Treasury Transfer');
    }
    return (Icons.payments_outlined, tokens.infoText, tokens.infoBg, tokens.infoBorder, 'Loan Repayment');
  }

  Widget _buildPendingReversalCard(MasterPendingReversalData req, bool isMobile) {
    final tokens = IcareSurfaceTokens.of(context);
    final typeInfo = _getReversalTypeInfo(req.recordType, tokens);

    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: IcareCard(
        padding: const EdgeInsets.all(16),
        topAccentColor: typeInfo.$2,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                        decoration: BoxDecoration(
                          color: typeInfo.$3,
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(color: typeInfo.$4),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(typeInfo.$1, size: 14, color: typeInfo.$2),
                            const SizedBox(width: 5),
                            Flexible(
                              child: Text(
                                typeInfo.$5,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: typeInfo.$2),
                              ),
                            ),
                          ],
                        ),
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                        decoration: BoxDecoration(color: tokens.surfaceHover, borderRadius: BorderRadius.circular(4)),
                        child: Text(
                          'Ref #${req.recordId.length > 8 ? req.recordId.substring(0, 8) : req.recordId}',
                          style: bmTabularStyle(fontSize: 11, fontWeight: FontWeight.w600, color: tokens.textSecondary),
                        ),
                      ),
                      Text(
                        CurrencyFormatter.format(req.amount),
                        style: bmTabularStyle(fontWeight: FontWeight.w800, fontSize: 13, color: tokens.dangerText),
                      ),
                      if (req.clientName != null && req.clientName!.isNotEmpty)
                        Text(
                          '• ${req.clientName!} ${req.clientCode != null && req.clientCode!.isNotEmpty ? "(${req.clientCode})" : ""}',
                          style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: tokens.textPrimary),
                        ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                const IcareStatusBadge(
                  label: 'Pending Approval',
                  variant: IcareBadgeVariant.warning,
                ),
              ],
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.person_outline, size: 13, color: tokens.textMuted),
                    const SizedBox(width: 4),
                    Text(
                      'Requested by ${req.requestedByName}',
                      style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: tokens.textSecondary),
                    ),
                  ],
                ),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.access_time, size: 13, color: tokens.textMuted),
                    const SizedBox(width: 4),
                    Text(
                      req.createdAt.length > 16 ? req.createdAt.substring(0, 16).replaceAll('T', ' ') : req.createdAt,
                      style: bmTabularStyle(fontSize: 11.5, fontWeight: FontWeight.w500, color: tokens.textMuted),
                    ),
                  ],
                ),
              ],
            ),
            const SizedBox(height: 8),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: tokens.surfaceSubtle,
                borderRadius: BorderRadius.circular(6),
                border: Border.all(color: tokens.borderSubtle),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.format_quote_outlined, size: 15, color: tokens.textLight),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      req.reason,
                      style: TextStyle(fontSize: 12, fontStyle: FontStyle.italic, color: tokens.textSecondary),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            Align(
              alignment: Alignment.centerRight,
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                alignment: WrapAlignment.end,
                children: [
                  OutlinedButton.icon(
                    onPressed: () => _handleRejectReversal(req),
                    icon: Icon(Icons.close, size: 14, color: tokens.textSecondary),
                    label: Text('Reject', style: TextStyle(color: tokens.textSecondary, fontSize: 12, fontWeight: FontWeight.w600)),
                    style: OutlinedButton.styleFrom(
                      side: BorderSide(color: tokens.borderStrong),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                    ),
                  ),
                  ElevatedButton.icon(
                    onPressed: () => _handleApproveReversal(req),
                    icon: const Icon(Icons.check, size: 14),
                    label: const Text('Approve Reversal', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: tokens.brandPrimaryDark,
                      foregroundColor: Colors.white,
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildFlagTreasuryExpander(List<MasterTreasuryTransactionData> transactions) {
    final tokens = IcareSurfaceTokens.of(context);
    final isMobile = IcareSpacing.isMobile(context);
    final eligible = transactions.where((t) => !t.isReversal).toList();
    final safeSelectedId = eligible.any((t) => t.id == _selectedTreasuryTxId) ? _selectedTreasuryTxId : null;
    return Material(
      color: tokens.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: BorderSide(color: tokens.borderSubtle),
      ),
      clipBehavior: Clip.antiAlias,
      child: ExpansionTile(
        tilePadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 2),
        leading: Container(
          padding: const EdgeInsets.all(6),
          decoration: BoxDecoration(
            color: tokens.warningBg,
            borderRadius: BorderRadius.circular(6),
          ),
          child: Icon(Icons.flag_outlined, size: 16, color: tokens.warningDot),
        ),
        title: Text(
          isMobile ? 'Flag Entry for Reversal' : 'Flag Branch Treasury Entry for Reversal',
          style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: tokens.textPrimary),
        ),
        childrenPadding: const EdgeInsets.all(16),
        children: [
          if (eligible.isEmpty)
            Text(
              isMobile ? 'No reversible entries.' : 'No reversible branch treasury transactions found for this period.',
              style: TextStyle(fontSize: 12, color: tokens.textMuted),
            )
          else ...[
            DropdownButtonFormField<String>(
              value: safeSelectedId,
              isExpanded: true,
              dropdownColor: tokens.surfaceElevated,
              decoration: const InputDecoration(
                labelText: 'Select Treasury Entry to Flag',
                border: OutlineInputBorder(),
                contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              ),
              items: eligible.map((t) {
                return DropdownMenuItem<String>(
                  value: t.id,
                  child: Text(t.label, style: const TextStyle(fontSize: 12), overflow: TextOverflow.ellipsis),
                );
              }).toList(),
              onChanged: (val) => setState(() => _selectedTreasuryTxId = val),
            ),
            const SizedBox(height: 12),
            _buildTextInputField('Reason for Reversal', _treasuryRevReasonCtrl, placeholder: 'e.g., Wrong salary amount entered.'),
            const SizedBox(height: 14),
            SizedBox(
              width: double.infinity,
              height: 42,
              child: ElevatedButton.icon(
                onPressed: _isSubmittingReversal ? null : _handleFlagTreasuryReversal,
                icon: _isSubmittingReversal
                    ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.flag_outlined, size: 18),
                label: Text(
                  _isSubmittingReversal ? 'Submitting Request...' : 'Submit Treasury Reversal Request',
                  style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
                ),
                style: ElevatedButton.styleFrom(
                  backgroundColor: tokens.isDark ? tokens.dangerBorder : tokens.dangerText,
                  foregroundColor: Colors.white,
                  disabledBackgroundColor: tokens.surfaceHover,
                  disabledForegroundColor: tokens.textMuted,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  // ==========================================
  // TAB 2: CO CASHBOOKS AGGREGATION
  // ==========================================

  Widget _buildTab2CoAggregation(bool isMobile) {
    final tokens = IcareSurfaceTokens.of(context);
    final branches = _getAvailableBranches();
    if (_selectedBranchTab2 == null && branches.isNotEmpty) {
      _selectedBranchTab2 = _selectedBranchTab1 ?? branches.first;
    }
    final activeBranch = _selectedBranchTab2 ?? _selectedBranchTab1;
    final key = '${_formatDate(_selectedDateTab2)}||${_selectedOfficerTab2 ?? ""}||${activeBranch ?? ""}';
    final asyncCo = ref.watch(coAggregationProvider(key));

    return asyncCo.when(
      loading: () => const IcareTableSkeleton(rowCount: 8, hasFilterBar: false),
      error: (err, _) {
        final errDetails = AppErrorDetails.from(err);
        return IcareCard(
          topAccentColor: tokens.dangerDot,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(Icons.error_outline, size: 18, color: tokens.dangerDot),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      errDetails.title,
                      style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: tokens.dangerText),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(errDetails.message, style: TextStyle(fontSize: 12.5, color: tokens.textSecondary)),
              const SizedBox(height: 12),
              OutlinedButton.icon(
                onPressed: () => ref.invalidate(coAggregationProvider),
                icon: const Icon(Icons.refresh, size: 15),
                label: const Text('Retry'),
              ),
            ],
          ),
        );
      },
      data: (data) {
        if (_selectedOfficerTab2 == null && data.officers.isNotEmpty) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            setState(() => _selectedOfficerTab2 = data.officers[0].username);
          });
        }

        final inflowEntries = data.inflows.entries.map((e) => (e.key, e.value)).toList();
        final outflowEntries = data.outflows.entries.map((e) => (e.key, e.value)).toList();

        final activeInflows = inflowEntries.where((e) => e.$1.toLowerCase().contains('opening') || e.$2.abs() > 0.001).toList();
        final activeOutflows = outflowEntries.where((e) => e.$2.abs() > 0.001).toList();

        final displayedInflows = _tab2HideZeroRows ? activeInflows : inflowEntries;
        final displayedOutflows = _tab2HideZeroRows ? activeOutflows : outflowEntries;

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _buildTab2ControlBar(data, isMobile),
            const SizedBox(height: 16),
            // High-priority KPI Summary Cards at the top of Tab 2
            LayoutBuilder(
              builder: (context, constraints) {
                final isWide = constraints.maxWidth > 700;
                final cardW = isWide ? (constraints.maxWidth - 36) / 4 : (constraints.maxWidth - 12) / 2;
                final isPos = data.closingBalance >= 0;
                return Wrap(
                  spacing: 12,
                  runSpacing: 12,
                  children: [
                    _buildMetricCard(
                      width: cardW,
                      label: 'Opening Balance',
                      value: _formatCurrency(data.openingBalance),
                      icon: Icons.account_balance_wallet_outlined,
                      iconColor: tokens.textSecondary,
                      iconBg: tokens.surfaceHover,
                    ),
                    _buildMetricCard(
                      width: cardW,
                      label: 'Total Inflows',
                      value: _formatCurrency(data.totalInflows),
                      icon: Icons.south_west_rounded,
                      iconColor: tokens.successDot,
                      iconBg: tokens.successBg,
                    ),
                    _buildMetricCard(
                      width: cardW,
                      label: 'Total Outflows',
                      value: _formatCurrency(data.totalOutflows),
                      icon: Icons.north_east_rounded,
                      iconColor: tokens.dangerDot,
                      iconBg: tokens.dangerBg,
                    ),
                    _buildMetricCard(
                      width: cardW,
                      label: 'Closing Balance',
                      value: _formatCurrency(data.closingBalance),
                      icon: Icons.savings_outlined,
                      iconColor: isPos ? tokens.successDot : tokens.dangerDot,
                      iconBg: isPos ? tokens.successBg : tokens.dangerBg,
                      valueColor: isPos ? tokens.successText : tokens.dangerText,
                    ),
                  ],
                );
              },
            ),
            const SizedBox(height: 20),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _isAm ? 'Area Supervisory Credit Officer Inspection' : 'Credit Officer Daily Cashbook Ledger',
                        style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: tokens.textPrimary),
                      ),
                      Text(
                        '${data.officer.isNotEmpty ? data.officer : "All Officers"}${data.branch.isNotEmpty ? " • ${data.branch}" : (activeBranch != null && activeBranch.isNotEmpty ? " • $activeBranch" : "")} • ${DateFormat("dd MMM yyyy").format(_selectedDateTab2)}',
                        style: TextStyle(fontSize: 11.5, color: tokens.textMuted),
                      ),
                    ],
                  ),
                ),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    OutlinedButton.icon(
                      onPressed: () => setState(() => _tab2HideZeroRows = !_tab2HideZeroRows),
                      icon: Icon(
                        _tab2HideZeroRows ? Icons.visibility_outlined : Icons.filter_alt_outlined,
                        size: 14,
                        color: tokens.textSecondary,
                      ),
                      label: Text(
                        _tab2HideZeroRows ? 'Active Only' : 'Show All',
                        style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: tokens.textSecondary),
                      ),
                      style: OutlinedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                        side: BorderSide(color: tokens.borderStrong),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
                        backgroundColor: tokens.surface,
                      ),
                    ),
                    if (!isMobile) ...[
                      const SizedBox(width: 8),
                      OutlinedButton.icon(
                        onPressed: () => setState(() => _tab2UseSpreadsheet = !_tab2UseSpreadsheet),
                        icon: Icon(
                          _tab2UseSpreadsheet ? Icons.view_agenda_outlined : Icons.table_chart_outlined,
                          size: 14,
                          color: tokens.textSecondary,
                        ),
                        label: Text(
                          _tab2UseSpreadsheet ? 'T-Panels' : 'Spreadsheet',
                          style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: tokens.textSecondary),
                        ),
                        style: OutlinedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                          side: BorderSide(color: tokens.borderStrong),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
                          backgroundColor: tokens.surface,
                        ),
                      ),
                    ],
                  ],
                ),
              ],
            ),
            const SizedBox(height: 12),
            if (isMobile) ...[
              // Mobile Segmented Selector for Inflows / Outflows / Both
              Container(
                decoration: BoxDecoration(
                  color: tokens.surfaceHover,
                  borderRadius: BorderRadius.circular(8),
                ),
                padding: const EdgeInsets.all(3),
                child: Row(
                  children: [
                    Expanded(
                      child: InkWell(
                        onTap: () => setState(() => _tab2TAccountTab = 0),
                        borderRadius: BorderRadius.circular(6),
                        child: Container(
                          padding: const EdgeInsets.symmetric(vertical: 7),
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: _tab2TAccountTab == 0 ? tokens.surface : Colors.transparent,
                            borderRadius: BorderRadius.circular(6),
                            boxShadow: (_tab2TAccountTab == 0 && !tokens.isDark) ? [BoxShadow(color: Colors.black.withValues(alpha: 0.05), blurRadius: 2)] : null,
                          ),
                          child: Text('Both', style: TextStyle(fontSize: 12, fontWeight: _tab2TAccountTab == 0 ? FontWeight.w700 : FontWeight.w500, color: _tab2TAccountTab == 0 ? tokens.textPrimary : tokens.textMuted)),
                        ),
                      ),
                    ),
                    Expanded(
                      child: InkWell(
                        onTap: () => setState(() => _tab2TAccountTab = 1),
                        borderRadius: BorderRadius.circular(6),
                        child: Container(
                          padding: const EdgeInsets.symmetric(vertical: 7),
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: _tab2TAccountTab == 1 ? tokens.surface : Colors.transparent,
                            borderRadius: BorderRadius.circular(6),
                            boxShadow: (_tab2TAccountTab == 1 && !tokens.isDark) ? [BoxShadow(color: Colors.black.withValues(alpha: 0.05), blurRadius: 2)] : null,
                          ),
                          child: Text('Inflows', style: TextStyle(fontSize: 12, fontWeight: _tab2TAccountTab == 1 ? FontWeight.w700 : FontWeight.w500, color: _tab2TAccountTab == 1 ? tokens.successText : tokens.textMuted)),
                        ),
                      ),
                    ),
                    Expanded(
                      child: InkWell(
                        onTap: () => setState(() => _tab2TAccountTab = 2),
                        borderRadius: BorderRadius.circular(6),
                        child: Container(
                          padding: const EdgeInsets.symmetric(vertical: 7),
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: _tab2TAccountTab == 2 ? tokens.surface : Colors.transparent,
                            borderRadius: BorderRadius.circular(6),
                            boxShadow: (_tab2TAccountTab == 2 && !tokens.isDark) ? [BoxShadow(color: Colors.black.withValues(alpha: 0.05), blurRadius: 2)] : null,
                          ),
                          child: Text('Outflows', style: TextStyle(fontSize: 12, fontWeight: _tab2TAccountTab == 2 ? FontWeight.w700 : FontWeight.w500, color: _tab2TAccountTab == 2 ? tokens.dangerText : tokens.textMuted)),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              if (_tab2TAccountTab == 0 || _tab2TAccountTab == 1) ...[
                _buildSingleLedgerList(
                  title: 'DEBIT (Cash Inflows)',
                  items: displayedInflows,
                  totalLabel: 'Total Inflows',
                  totalValue: data.totalInflows,
                  accentColor: tokens.successText,
                  icon: Icons.south_west_rounded,
                ),
                const SizedBox(height: 12),
              ],
              if (_tab2TAccountTab == 0 || _tab2TAccountTab == 2) ...[
                _buildSingleLedgerList(
                  title: 'CREDIT (Cash Outflows)',
                  items: displayedOutflows,
                  totalLabel: 'Total Outflows',
                  totalValue: data.totalOutflows,
                  accentColor: tokens.dangerText,
                  icon: Icons.north_east_rounded,
                  isCredit: true,
                ),
                const SizedBox(height: 12),
              ],
              _buildCoTAccountBalancingBar(data),
            ] else if (!_tab2UseSpreadsheet) ...[
              // Desktop/Tablet Dual Column T-Account Panels
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: _buildTAccountPanel(
                      title: 'DEBIT (Cash Inflows)',
                      totalLabel: 'Total Inflows',
                      totalAmount: data.totalInflows,
                      headerColor: tokens.successText,
                      headerBg: tokens.successBg,
                      headerBorder: tokens.successBorder,
                      items: displayedInflows,
                      icon: Icons.south_west_rounded,
                      isCredit: false,
                    ),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: _buildTAccountPanel(
                      title: 'CREDIT (Cash Outflows)',
                      totalLabel: 'Total Outflows',
                      totalAmount: data.totalOutflows,
                      headerColor: tokens.dangerText,
                      headerBg: tokens.dangerBg,
                      headerBorder: tokens.dangerBorder,
                      items: displayedOutflows,
                      icon: Icons.north_east_rounded,
                      isCredit: true,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              _buildCoTAccountBalancingBar(data),
            ] else ...[
              _buildCoLedgerTable(data, isMobile),
            ],
            const SizedBox(height: 20),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: tokens.surfaceSubtle,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: tokens.borderSubtle),
              ),
              child: isMobile
                  ? Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          children: [
                            Icon(Icons.shield_outlined, size: 18, color: tokens.brandPrimary),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                isMobile
                                    ? 'Close day in Master Cashbook'
                                    : 'End-of-Day Close is completed in Master Cashbook & EOD',
                                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: tokens.textPrimary),
                              ),
                            ),
                          ],
                        ),
                        if (!isMobile) ...[
                          const SizedBox(height: 6),
                          Text(
                            'Day close reconciles the complete branch master closing balance and pending CO expense requests.',
                            style: TextStyle(fontSize: 11.5, color: tokens.textMuted),
                          ),
                        ],
                        const SizedBox(height: 10),
                        OutlinedButton.icon(
                          onPressed: () => setState(() => _tabController.animateTo(0)),
                          icon: const Icon(Icons.arrow_forward, size: 15),
                          label: Text(
                            isMobile ? 'Open Master Cashbook' : 'Go to Master Cashbook & EOD',
                            style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 12),
                          ),
                        ),
                      ],
                    )
                  : Row(
                      children: [
                        Icon(Icons.shield_outlined, size: 20, color: tokens.brandPrimary),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'End-of-Day Close is completed in Master Cashbook & EOD',
                                style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700, color: tokens.textPrimary),
                              ),
                              Text(
                                'Closes and carries forward the Branch Master closing balance rather than a single officer snapshot.',
                                style: TextStyle(fontSize: 11.5, color: tokens.textMuted),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 12),
                        OutlinedButton.icon(
                          onPressed: () => setState(() => _tabController.animateTo(0)),
                          icon: const Icon(Icons.arrow_forward, size: 15),
                          label: const Text('Go to Master Cashbook & EOD', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 12)),
                        ),
                      ],
                    ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildTab2ControlBar(CoAggregationData data, bool isMobile) {
    final tokens = IcareSurfaceTokens.of(context);
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final yesterday = today.subtract(const Duration(days: 1));
    final curDate = DateTime(_selectedDateTab2.year, _selectedDateTab2.month, _selectedDateTab2.day);
    final isToday = curDate == today;
    final isYesterday = curDate == yesterday;
    final isClosed = !data.isOpen && data.openReason.toLowerCase().contains('closed');
    final branches = _getAvailableBranches();
    final activeBranch = _selectedBranchTab2 ?? _selectedBranchTab1;

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: tokens.surface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: tokens.borderSubtle),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: tokens.isDark ? 0.14 : 0.02),
            blurRadius: 4,
            offset: const Offset(0, 1),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (branches.length > 1) ...[
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              physics: const BouncingScrollPhysics(),
              child: Row(
                children: [
                  Icon(Icons.apartment, size: 16, color: tokens.brandPrimary),
                  const SizedBox(width: 8),
                  Text('Supervised Branch:', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: tokens.textSecondary)),
                  const SizedBox(width: 8),
                  for (final b in branches) ...[
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: ChoiceChip(
                        avatar: Icon(Icons.storefront, size: 14, color: activeBranch == b ? Colors.white : tokens.brandPrimary),
                        label: Text(b, style: TextStyle(fontSize: 12, fontWeight: activeBranch == b ? FontWeight.w800 : FontWeight.w600, color: activeBranch == b ? Colors.white : tokens.textPrimary)),
                        selected: activeBranch == b,
                        selectedColor: tokens.brandPrimaryDark,
                        backgroundColor: tokens.surfaceSubtle,
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        side: BorderSide(color: activeBranch == b ? tokens.brandPrimaryDark : tokens.borderStrong),
                        onSelected: (selected) {
                          if (selected && activeBranch != b) {
                            _changeActiveBranch(b);
                          }
                        },
                      ),
                    ),
                  ],
                ],
              ),
            ),
            Divider(height: 18, color: tokens.borderSubtle),
          ],
          if (isMobile) ...[
            // Mobile: Date picker and chips wrap cleanly on 360px
            Wrap(
              spacing: 6,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                OutlinedButton.icon(
                  onPressed: () async {
                    final picked = await showDatePicker(
                      context: context,
                      initialDate: _selectedDateTab2,
                      firstDate: DateTime(2024),
                      lastDate: DateTime(2030),
                    );
                    if (picked != null) {
                      _changeOperationalDate(picked);
                    }
                  },
                  icon: Icon(Icons.calendar_today_outlined, size: 15, color: tokens.textPrimary),
                  label: Text(
                    DateFormat('EEE, dd MMM yyyy').format(_selectedDateTab2),
                    style: TextStyle(fontWeight: FontWeight.w700, color: tokens.textPrimary, fontSize: 12.5),
                  ),
                  style: OutlinedButton.styleFrom(
                    backgroundColor: tokens.surfaceSubtle,
                    side: BorderSide(color: tokens.borderStrong),
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                  ),
                ),
                InkWell(
                  onTap: () => _changeOperationalDate(today),
                  borderRadius: BorderRadius.circular(6),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
                    decoration: BoxDecoration(
                      color: isToday ? tokens.brandPrimaryDark : tokens.surfaceSubtle,
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(color: isToday ? tokens.brandPrimaryDark : tokens.borderStrong),
                    ),
                    child: Text(
                      'Today',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: isToday ? FontWeight.w700 : FontWeight.w600,
                        color: isToday ? Colors.white : tokens.textSecondary,
                      ),
                    ),
                  ),
                ),
                InkWell(
                  onTap: () => _changeOperationalDate(yesterday),
                  borderRadius: BorderRadius.circular(6),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
                    decoration: BoxDecoration(
                      color: isYesterday ? tokens.brandPrimaryDark : tokens.surfaceSubtle,
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(color: isYesterday ? tokens.brandPrimaryDark : tokens.borderStrong),
                    ),
                    child: Text(
                      'Y\'day',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: isYesterday ? FontWeight.w700 : FontWeight.w600,
                        color: isYesterday ? Colors.white : tokens.textSecondary,
                      ),
                    ),
                  ),
                ),
              ],
            ),
            if (data.officers.isNotEmpty) ...[
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
                decoration: BoxDecoration(
                  color: tokens.surfaceSubtle,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: tokens.borderStrong),
                ),
                child: Row(
                  children: [
                    Icon(Icons.badge_outlined, size: 16, color: tokens.textMuted),
                    const SizedBox(width: 8),
                    Expanded(
                      child: DropdownButtonHideUnderline(
                        child: DropdownButton<String>(
                          isExpanded: true,
                          dropdownColor: tokens.surfaceElevated,
                          iconEnabledColor: tokens.textSecondary,
                          value: _selectedOfficerTab2 ?? (data.officers.isNotEmpty ? data.officers[0].username : null),
                          items: data.officers.map((o) {
                            return DropdownMenuItem<String>(
                              value: o.username,
                              child: Text(o.display, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: tokens.textPrimary), overflow: TextOverflow.ellipsis),
                            );
                          }).toList(),
                          onChanged: (val) {
                            if (val != null) setState(() => _selectedOfficerTab2 = val);
                          },
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 8),
            IcareStatusBadge(
              label: isClosed ? 'Day Closed' : (data.isOpen ? 'Ledger Open' : 'Ledger Frozen'),
              variant: isClosed
                  ? IcareBadgeVariant.info
                  : (data.isOpen ? IcareBadgeVariant.success : IcareBadgeVariant.warning),
            ),
          ] else ...[
            // Desktop/Tablet: Single row
            Row(
              children: [
                OutlinedButton.icon(
                  onPressed: () async {
                    final picked = await showDatePicker(
                      context: context,
                      initialDate: _selectedDateTab2,
                      firstDate: DateTime(2024),
                      lastDate: DateTime(2030),
                    );
                    if (picked != null) {
                      _changeOperationalDate(picked);
                    }
                  },
                  icon: Icon(Icons.calendar_today_outlined, size: 15, color: tokens.textPrimary),
                  label: Text(
                    DateFormat('EEEE, dd MMMM yyyy').format(_selectedDateTab2),
                    style: TextStyle(fontWeight: FontWeight.w700, color: tokens.textPrimary, fontSize: 13),
                  ),
                  style: OutlinedButton.styleFrom(
                    backgroundColor: tokens.surfaceSubtle,
                    side: BorderSide(color: tokens.borderStrong),
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                  ),
                ),
                const SizedBox(width: 8),
                InkWell(
                  onTap: () => _changeOperationalDate(today),
                  borderRadius: BorderRadius.circular(6),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                    decoration: BoxDecoration(
                      color: isToday ? tokens.brandPrimaryDark : tokens.surfaceSubtle,
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(color: isToday ? tokens.brandPrimaryDark : tokens.borderStrong),
                    ),
                    child: Text(
                      'Today',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: isToday ? FontWeight.w700 : FontWeight.w600,
                        color: isToday ? Colors.white : tokens.textSecondary,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                InkWell(
                  onTap: () => _changeOperationalDate(yesterday),
                  borderRadius: BorderRadius.circular(6),
                      child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                    decoration: BoxDecoration(
                      color: isYesterday ? tokens.brandPrimaryDark : tokens.surfaceSubtle,
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(color: isYesterday ? tokens.brandPrimaryDark : tokens.borderStrong),
                    ),
                    child: Text(
                      'Yesterday',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: isYesterday ? FontWeight.w700 : FontWeight.w600,
                        color: isYesterday ? Colors.white : tokens.textSecondary,
                      ),
                    ),
                  ),
                ),
                if (data.officers.isNotEmpty) ...[
                  const SizedBox(width: 14),
                  Container(
                    height: 24,
                    width: 1,
                    color: tokens.borderSubtle,
                  ),
                  const SizedBox(width: 14),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 250),
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
                      decoration: BoxDecoration(
                        color: tokens.surfaceSubtle,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: tokens.borderStrong),
                      ),
                      child: Row(
                        children: [
                          Icon(Icons.badge_outlined, size: 15, color: tokens.textMuted),
                          const SizedBox(width: 6),
                          Expanded(
                            child: DropdownButtonHideUnderline(
                              child: DropdownButton<String>(
                                isExpanded: true,
                                dropdownColor: tokens.surfaceElevated,
                                iconEnabledColor: tokens.textSecondary,
                                value: _selectedOfficerTab2 ?? (data.officers.isNotEmpty ? data.officers[0].username : null),
                                items: data.officers.map((o) {
                                  return DropdownMenuItem<String>(
                                    value: o.username,
                                    child: Text(o.display, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: tokens.textPrimary)),
                                  );
                                }).toList(),
                                onChanged: (val) {
                                  if (val != null) setState(() => _selectedOfficerTab2 = val);
                                },
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
                const Spacer(),
                IcareStatusBadge(
                  label: isClosed ? 'Day Closed' : (data.isOpen ? 'Ledger Open' : 'Ledger Frozen'),
                  variant: isClosed
                      ? IcareBadgeVariant.info
                      : (data.isOpen ? IcareBadgeVariant.success : IcareBadgeVariant.warning),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildCoTAccountBalancingBar(CoAggregationData data) {
    final tokens = IcareSurfaceTokens.of(context);
    final closing = data.closingBalance;
    final isPos = closing >= 0;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        color: isPos ? tokens.successBg : tokens.dangerBg,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: isPos ? tokens.successBorder : tokens.dangerBorder),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Expanded(
            child: Row(
              children: [
                Icon(
                  isPos ? Icons.check_circle_outline : Icons.warning_amber_rounded,
                  size: 20,
                  color: isPos ? tokens.successDot : tokens.dangerDot,
                ),
                const SizedBox(width: 10),
                Flexible(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        isPos ? 'CO LEDGER BALANCED' : 'CO DEFICIT DETECTED',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          color: isPos ? tokens.successText : tokens.dangerText,
                          letterSpacing: 0.4,
                        ),
                      ),
                      Text(
                        'Opening (${_formatCurrency(data.openingBalance)}) + Receipts (${_formatCurrency(data.totalInflows - data.openingBalance)}) - Outflows (${_formatCurrency(data.totalOutflows)})',
                        style: TextStyle(
                          fontSize: 11.5,
                          color: (isPos ? tokens.successText : tokens.dangerText).withValues(alpha: 0.9),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text('Closing Balance', style: TextStyle(fontSize: 11, color: tokens.textMuted, fontWeight: FontWeight.w500)),
              Text(
                _formatCurrency(closing),
                style: bmTabularStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w800,
                  color: isPos ? tokens.successText : tokens.dangerText,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildCoLedgerTable(CoAggregationData data, bool isMobile) {
    final tokens = IcareSurfaceTokens.of(context);
    final inflowItems = data.inflows.entries.toList();
    final outflowItems = data.outflows.entries.toList();

    final activeInflows = inflowItems.where((e) => e.key.toLowerCase().contains('opening') || e.value.abs() > 0.001).toList();
    final activeOutflows = outflowItems.where((e) => e.value.abs() > 0.001).toList();

    final displayedInflows = _tab2HideZeroRows ? activeInflows : inflowItems;
    final displayedOutflows = _tab2HideZeroRows ? activeOutflows : outflowItems;

    if (isMobile) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          IcareGroupedListCard(
            dividerIndent: 64,
            dividerEndIndent: 14,
            header: Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
              color: tokens.successBg.withValues(alpha: tokens.isDark ? 0.35 : 0.6),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Expanded(
                    child: Row(
                      children: [
                        Icon(Icons.south_west_rounded, size: 16, color: tokens.successText),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'Inflows (Debit)',
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: tokens.successText),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    _formatCurrency(data.totalInflows),
                    style: bmTabularStyle(fontSize: 13, fontWeight: FontWeight.w800, color: tokens.successText),
                  ),
                ],
              ),
            ),
            emptyState: const IcareCompactEmptyState(
              icon: Icons.south_west_rounded,
              title: 'No CO inflows',
            ),
            children: displayedInflows.map((e) {
              return IcareGroupedListTile(
                leadingIcon: Icons.south_west_rounded,
                leadingBg: tokens.successBg,
                leadingColor: tokens.successText,
                title: e.key,
                subtitle: 'Officer inflow · Debit',
                trailingAmount: _formatCurrency(e.value),
                trailingAmountColor: tokens.successText,
              );
            }).toList(),
          ),
          const SizedBox(height: 12),
          IcareGroupedListCard(
            dividerIndent: 64,
            dividerEndIndent: 14,
            header: Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
              color: tokens.dangerBg.withValues(alpha: tokens.isDark ? 0.35 : 0.6),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Expanded(
                    child: Row(
                      children: [
                        Icon(Icons.north_east_rounded, size: 16, color: tokens.dangerText),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'Outflows (Credit)',
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: tokens.dangerText),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    _formatCurrency(data.totalOutflows),
                    style: bmTabularStyle(fontSize: 13, fontWeight: FontWeight.w800, color: tokens.dangerText),
                  ),
                ],
              ),
            ),
            emptyState: const IcareCompactEmptyState(
              icon: Icons.north_east_rounded,
              title: 'No CO outflows',
            ),
            children: displayedOutflows.map((e) {
              return IcareGroupedListTile(
                leadingIcon: Icons.north_east_rounded,
                leadingBg: tokens.dangerBg,
                leadingColor: tokens.dangerText,
                title: e.key,
                subtitle: 'Officer outflow · Credit',
                trailingAmount: _formatCurrency(e.value),
                trailingAmountColor: tokens.dangerText,
              );
            }).toList(),
          ),
        ],
      );
    }

    final maxLen = displayedInflows.length > displayedOutflows.length ? displayedInflows.length : displayedOutflows.length;

    return IcareDataTable(
      minWidth: 620,
      columns: [
        DataColumn(label: Text('Inflows (Left / Debit)', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 12, color: tokens.textPrimary))),
        DataColumn(label: Text('Amount (₦)', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 12, color: tokens.textPrimary))),
        DataColumn(label: Text('Outflows (Right / Credit)', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 12, color: tokens.textPrimary))),
        DataColumn(label: Text('Amount (₦)', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 12, color: tokens.textPrimary))),
      ],
      rows: [
        ...List.generate(maxLen, (idx) {
          final inf = idx < displayedInflows.length ? displayedInflows[idx] : null;
          final out = idx < displayedOutflows.length ? displayedOutflows[idx] : null;

          return DataRow(
            cells: [
              DataCell(Text(inf?.key ?? '', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w500, color: tokens.textPrimary))),
              DataCell(Text(inf != null ? _formatCurrency(inf.value) : '', style: bmTabularStyle(fontSize: 12, fontWeight: FontWeight.w600, color: tokens.successText))),
              DataCell(Text(out?.key ?? '', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w500, color: tokens.textPrimary))),
              DataCell(Text(out != null ? _formatCurrency(out.value) : '', style: bmTabularStyle(fontSize: 12, fontWeight: FontWeight.w600, color: tokens.dangerText))),
            ],
          );
        }),
        DataRow(
          color: WidgetStateProperty.all(tokens.neutralBg),
          cells: [
            DataCell(Text('Total Debit (Opening + Receipts)', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: tokens.successText))),
            DataCell(Text(_formatCurrency(data.totalInflows), style: bmTabularStyle(fontSize: 12, fontWeight: FontWeight.w800, color: tokens.successText))),
            DataCell(Text('Total Credit (Outflows)', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: tokens.dangerText))),
            DataCell(Text(_formatCurrency(data.totalOutflows), style: bmTabularStyle(fontSize: 12, fontWeight: FontWeight.w800, color: tokens.dangerText))),
          ],
        ),
      ],
    );
  }

  void _confirmAndExecuteEod(String dateStr, double closingBal) {
    String selectedTag = closingBal == 0
        ? 'Balanced'
        : (closingBal > 0
            ? 'Cash locked in office safe overnight'
            : 'Advance payments (loans & savings) banked ahead of schedule');
    final notesController = TextEditingController();

    final isZero = closingBal == 0;
    final isPos = closingBal > 0;
    final statusText = isZero
        ? 'Balanced (₦0.00)'
        : (isPos
            ? 'Cash in Safe / Office (+${_formatCurrency(closingBal)})'
            : 'Advance Money Banked Ahead (-${_formatCurrency(closingBal.abs())})');

    final options = isZero
        ? ['All collections banked today']
        : (isPos
            ? [
                'Cash locked in office safe overnight',
                'Advance client marked present on sheet',
                'Other reason'
              ]
            : [
                'Advance payments (loans & savings) banked ahead of schedule',
                'Savings withdrawals paid out to clients',
                'Other reason'
              ]);

    showIcareAdaptiveSheet<void>(
      context: context,
      fitContent: true,
      desktopConstraints: const BoxConstraints(maxWidth: 500, maxHeight: 640),
      builder: (ctx, isDialog) => StatefulBuilder(
        builder: (ctx, setDlgState) {
          final tokens = IcareSurfaceTokens.of(ctx);
          final statusColor = isZero
              ? tokens.successText
              : (isPos ? tokens.infoText : tokens.warningText);
          final statusBg = isZero
              ? tokens.successBg
              : (isPos ? tokens.infoBg : tokens.warningBg);
          final statusBorder = isZero
              ? tokens.successBorder
              : (isPos ? tokens.infoBorder : tokens.warningBorder);

          return Material(
            color: tokens.surfaceElevated,
            child: SingleChildScrollView(
              padding: EdgeInsets.fromLTRB(
                20,
                isDialog ? 20 : 12,
                20,
                20 + MediaQuery.viewInsetsOf(ctx).bottom,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (!isDialog)
                    Center(
                      child: Container(
                        width: 36,
                        height: 4,
                        margin: const EdgeInsets.only(bottom: 14),
                        decoration: BoxDecoration(
                          color: tokens.borderStrong,
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                    ),
                  Row(
                    children: [
                      Icon(Icons.shield_outlined, color: tokens.textPrimary, size: 22),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'Confirm Day Close',
                          style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: tokens.textPrimary),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Text(
                    'Are you ready to close business operations for $dateStr?',
                    style: TextStyle(fontSize: 13, color: tokens.textSecondary, height: 1.4),
                  ),
                  const SizedBox(height: 12),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: statusBg,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: statusBorder),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          statusText,
                          style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800, color: statusColor),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          isZero
                              ? 'All collections were paid into the commercial bank today.'
                              : (isPos
                                  ? 'Cash remains in office custody overnight or advance credit logged.'
                                  : 'Cash was banked ahead for future meetings or client savings paid out.'),
                          style: TextStyle(fontSize: 11.5, color: statusColor.withValues(alpha: 0.9)),
                        ),
                      ],
                    ),
                  ),
                  if (!isZero) ...[
                    const SizedBox(height: 14),
                    Text(
                      'Reason for Balance:',
                      style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: tokens.textSecondary),
                    ),
                    const SizedBox(height: 6),
                    ...options.map((opt) => RadioListTile<String>(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      activeColor: tokens.brandPrimary,
                      value: opt,
                      groupValue: selectedTag,
                      title: Text(opt, style: TextStyle(fontSize: 12.5, color: tokens.textPrimary)),
                      onChanged: (val) {
                        if (val != null) setDlgState(() => selectedTag = val);
                      },
                    )),
                  ],
                  const SizedBox(height: 10),
                  TextField(
                    controller: notesController,
                    style: TextStyle(fontSize: 13, color: tokens.textPrimary),
                    decoration: InputDecoration(
                      labelText: 'Add Note for Area Manager (Optional)',
                      labelStyle: TextStyle(color: tokens.textMuted),
                      hintText: 'e.g. Mama Chinedu paid 4 weeks advance into bank.',
                      hintStyle: TextStyle(color: tokens.textMuted),
                      filled: true,
                      fillColor: tokens.surfaceSubtle,
                      border: OutlineInputBorder(borderSide: BorderSide(color: tokens.borderSubtle)),
                      enabledBorder: OutlineInputBorder(borderSide: BorderSide(color: tokens.borderStrong)),
                      focusedBorder: OutlineInputBorder(borderSide: BorderSide(color: tokens.brandPrimary, width: 1.5)),
                      isDense: true,
                    ),
                    maxLines: 2,
                  ),
                  const SizedBox(height: 12),
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: tokens.surfaceSubtle,
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(color: tokens.borderSubtle),
                    ),
                    child: Row(
                      children: [
                        Icon(Icons.info_outline, size: 16, color: tokens.textMuted),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'Closing balance rolls forward as tomorrow morning opening money.',
                            style: TextStyle(fontSize: 11, color: tokens.textMuted),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 18),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      OutlinedButton(
                        onPressed: () => Navigator.of(ctx).pop(),
                        style: OutlinedButton.styleFrom(
                          side: BorderSide(color: tokens.borderStrong),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
                        ),
                        child: Text('Cancel', style: TextStyle(color: tokens.textSecondary, fontWeight: FontWeight.w600)),
                      ),
                      const SizedBox(width: 10),
                      ElevatedButton(
                        onPressed: () {
                          final note = notesController.text.trim();
                          Navigator.of(ctx).pop();
                          _handleExecuteEod(
                            dateStr,
                            reasonTag: selectedTag,
                            notes: note.isNotEmpty ? note : null,
                          );
                        },
                        style: ElevatedButton.styleFrom(
                          backgroundColor: tokens.brandPrimaryDark,
                          foregroundColor: Colors.white,
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
                        ),
                        child: const Text('Confirm & Close Day', style: TextStyle(fontWeight: FontWeight.w700)),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          );
        },
      ),
    ).whenComplete(() {
      WidgetsBinding.instance.addPostFrameCallback((_) => notesController.dispose());
    });
  }

  // ==========================================
  // TAB 3: MONTHLY LEDGER
  // ==========================================

  Widget _buildTab3MonthlyLedger(bool isMobile) {
    final tokens = IcareSurfaceTokens.of(context);
    final key = '$_selectedMonth||$_selectedYear||${_selectedBranchTab3 ?? ""}';
    final asyncMonthly = ref.watch(monthlyLedgerProvider(key));

    return asyncMonthly.when(
      loading: () => const IcareTableSkeleton(rowCount: 8, hasFilterBar: false),
      error: (err, _) {
        final errDetails = AppErrorDetails.from(err);
        return IcareCard(
          topAccentColor: tokens.dangerDot,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(Icons.error_outline, size: 18, color: tokens.dangerDot),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      errDetails.title,
                      style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: tokens.dangerText),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(errDetails.message, style: TextStyle(fontSize: 12.5, color: tokens.textSecondary)),
              const SizedBox(height: 12),
              OutlinedButton.icon(
                onPressed: () => ref.invalidate(monthlyLedgerProvider),
                icon: const Icon(Icons.refresh, size: 15),
                label: const Text('Retry'),
              ),
            ],
          ),
        );
      },
      data: (data) {
        if (_selectedBranchTab3 == null && data.availableBranches.isNotEmpty) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            setState(() => _selectedBranchTab3 = data.branch);
          });
        }

        final currentBranch = _selectedBranchTab3 ?? data.branch;
        final isHeadOffice = currentBranch == 'Head Office';

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _buildTab3ControlCard(data, currentBranch, isMobile),
            const SizedBox(height: 18),
            if (isHeadOffice || currentBranch.isEmpty)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: tokens.infoBg,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: tokens.infoBorder),
                ),
                child: Row(
                  children: [
                    Icon(Icons.info_outline, color: tokens.infoText, size: 20),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        IcareSpacing.isMobile(context)
                            ? 'Select a branch first.'
                            : 'Please select an operational branch to view the monthly ledger.',
                        style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: tokens.infoText),
                      ),
                    ),
                  ],
                ),
              )
            else if (data.rows.isEmpty)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: tokens.infoBg,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: tokens.infoBorder),
                ),
                child: Row(
                  children: [
                    Icon(Icons.info_outline, color: tokens.infoText, size: 20),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        IcareSpacing.isMobile(context)
                            ? 'No entries for this month.'
                            : 'No ledger entries found for $currentBranch in ${DateFormat('MMMM yyyy').format(DateTime(_selectedYear, _selectedMonth, 1))}.',
                        style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: tokens.infoText),
                      ),
                    ),
                  ],
                ),
              )
            else ...[
              // Top-level Month Summary Cards
              LayoutBuilder(
                builder: (context, constraints) {
                  final isWide = !IcareSpacing.isMobile(context) && constraints.maxWidth > 700;
                  final cardW = isWide ? (constraints.maxWidth - 36) / 4 : (constraints.maxWidth - 12) / 2;
                  final isPos = data.monthClosing >= 0;
                  return Wrap(
                    spacing: 12,
                    runSpacing: 12,
                    children: [
                      _buildMetricCard(
                        width: cardW,
                        label: 'Month Opening Balance',
                        value: _formatIntegerCurrency(data.monthOpening),
                        icon: Icons.account_balance_outlined,
                        iconColor: tokens.textSecondary,
                        iconBg: tokens.surfaceSubtle,
                      ),
                      _buildMetricCard(
                        width: cardW,
                        label: 'Total Monthly Inflows',
                        value: _formatIntegerCurrency(data.totalMonthInflows),
                        icon: Icons.south_west_rounded,
                        iconColor: tokens.successText,
                        iconBg: tokens.successBg,
                      ),
                      _buildMetricCard(
                        width: cardW,
                        label: 'Total Monthly Outflows',
                        value: _formatIntegerCurrency(data.totalMonthOutflows),
                        icon: Icons.north_east_rounded,
                        iconColor: tokens.dangerText,
                        iconBg: tokens.dangerBg,
                      ),
                      _buildMetricCard(
                        width: cardW,
                        label: 'Month-End Closing Balance',
                        value: _formatIntegerCurrency(data.monthClosing),
                        icon: Icons.account_balance_wallet_outlined,
                        iconColor: isPos ? tokens.successText : tokens.dangerText,
                        iconBg: isPos ? tokens.successBg : tokens.dangerBg,
                        valueColor: isPos ? tokens.successText : tokens.dangerText,
                      ),
                    ],
                  );
                },
              ),
              if (!IcareSpacing.isMobile(context)) ...[
                const SizedBox(height: 16),
                MasterCashbookMonthlyAnalyticsSection(rows: data.rows),
              ],
              const SizedBox(height: 16),

              // Export Card
              IcareCard(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                child: Wrap(
                  spacing: 12,
                  runSpacing: 10,
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          padding: const EdgeInsets.all(8),
                          decoration: BoxDecoration(
                            color: tokens.successBg,
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(color: tokens.successBorder),
                          ),
                          child: Icon(Icons.description_outlined, size: 20, color: tokens.successText),
                        ),
                        const SizedBox(width: 12),
                        Flexible(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                IcareSpacing.isMobile(context)
                                    ? 'Monthly Ledger Export'
                                    : 'Monthly Ledger Workbook Export',
                                style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700, color: tokens.textPrimary),
                              ),
                              if (!IcareSpacing.isMobile(context))
                                Text(
                                  'Complete 42-column Vault Cash Ledger matrix (.xlsx)',
                                  style: TextStyle(fontSize: 11.5, color: tokens.textMuted),
                                  overflow: TextOverflow.ellipsis,
                                ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    ElevatedButton.icon(
                      onPressed: _isDownloadingExcel ? null : () => _handleDownloadExcel(currentBranch),
                      icon: _isDownloadingExcel
                          ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                          : const Icon(Icons.file_download_outlined, size: 16),
                      label: Text(
                        _isDownloadingExcel ? 'Generating...' : 'Export Excel',
                        style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
                      ),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: tokens.brandPrimaryDark,
                        foregroundColor: Colors.white,
                        disabledBackgroundColor: tokens.surfaceHover,
                        disabledForegroundColor: tokens.textMuted,
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 20),

              // View Header & Toggle
              if (isMobile) ...[
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Expanded(
                      child: Text(
                        _tab3DailyFeedView ? 'Daily Entries (${data.rows.length} days)' : 'Full Matrix Spreadsheet',
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: tokens.textPrimary),
                      ),
                    ),
                    const SizedBox(width: 8),
                    OutlinedButton.icon(
                      onPressed: () => setState(() => _tab3DailyFeedView = !_tab3DailyFeedView),
                      icon: Icon(_tab3DailyFeedView ? Icons.table_chart_outlined : Icons.view_agenda_outlined, size: 14, color: tokens.textSecondary),
                      label: Text(
                        _tab3DailyFeedView ? 'Table View' : 'Card View',
                        style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: tokens.textSecondary),
                      ),
                      style: OutlinedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                        side: BorderSide(color: tokens.borderStrong),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
                        backgroundColor: tokens.surface,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                if (_tab3DailyFeedView)
                  _buildMonthlyLedgerDailyFeed(data.rows)
                else
                  _buildMonthlyLedgerTable(data.rows, isMobile),
              ] else ...[
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      'Monthly Ledger Details (${data.rows.length} Active Days)',
                      style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: tokens.textPrimary),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                _buildMonthlyLedgerTable(data.rows, isMobile),
              ],
            ],
          ],
        );
      },
    );
  }

  Widget _buildTab3ControlCard(MonthlyLedgerData data, String currentBranch, bool isMobile) {
    final tokens = IcareSurfaceTokens.of(context);
    final monthSelector = DropdownButtonFormField<int>(
      value: _selectedMonth,
      isExpanded: true,
      dropdownColor: tokens.surfaceElevated,
      style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: tokens.textPrimary),
      decoration: InputDecoration(
        labelText: 'Month',
        labelStyle: TextStyle(fontSize: 12, color: tokens.textMuted),
        prefixIcon: Icon(Icons.calendar_month_outlined, size: 18, color: tokens.textMuted),
        filled: true,
        fillColor: tokens.surfaceSubtle,
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide(color: tokens.borderSubtle)),
        enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide(color: tokens.borderStrong)),
        focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide(color: tokens.brandPrimary, width: 1.5)),
        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      ),
      items: List.generate(12, (index) {
        final m = index + 1;
        return DropdownMenuItem<int>(
          value: m,
          child: Text(DateFormat('MMMM').format(DateTime(2026, m, 1)), overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: tokens.textPrimary)),
        );
      }),
      onChanged: (val) {
        if (val != null) setState(() => _selectedMonth = val);
      },
    );

    final yearField = TextFormField(
      initialValue: _selectedYear.toString(),
      keyboardType: TextInputType.number,
      decoration: InputDecoration(
        labelText: 'Year',
        labelStyle: TextStyle(fontSize: 12, color: tokens.textMuted),
        prefixIcon: Icon(Icons.schedule_outlined, size: 18, color: tokens.textMuted),
        filled: true,
        fillColor: tokens.surfaceSubtle,
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide(color: tokens.borderSubtle)),
        enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide(color: tokens.borderStrong)),
        focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide(color: tokens.brandPrimary, width: 1.5)),
        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      ),
      style: bmTabularStyle(fontSize: 13, fontWeight: FontWeight.w600, color: tokens.textPrimary),
      onChanged: (val) {
        final parsed = int.tryParse(val);
        if (parsed != null && parsed >= 2024 && parsed <= 2030) {
          setState(() => _selectedYear = parsed);
        }
      },
    );

    final branchSelector = DropdownButtonFormField<String>(
      value: currentBranch,
      isExpanded: true,
      dropdownColor: tokens.surfaceElevated,
      style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: tokens.textPrimary),
      decoration: InputDecoration(
        labelText: 'Operating Branch',
        labelStyle: TextStyle(fontSize: 12, color: tokens.textMuted),
        prefixIcon: Icon(Icons.business_outlined, size: 18, color: tokens.textMuted),
        filled: true,
        fillColor: tokens.surfaceSubtle,
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide(color: tokens.borderSubtle)),
        enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide(color: tokens.borderStrong)),
        focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide(color: tokens.brandPrimary, width: 1.5)),
        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        enabled: data.availableBranches.length > 1,
      ),
      items: data.availableBranches.map((b) => DropdownMenuItem(value: b, child: Text(b, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: tokens.textPrimary)))).toList(),
      onChanged: data.availableBranches.length > 1
          ? (val) {
              if (val != null) _changeActiveBranch(val);
            }
          : null,
    );

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: tokens.surface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: tokens.borderSubtle),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: tokens.isDark ? 0.14 : 0.02),
            blurRadius: 4,
            offset: const Offset(0, 1),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(7),
                decoration: BoxDecoration(
                  color: tokens.surfaceSubtle,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Icon(Icons.tune_outlined, size: 18, color: tokens.textPrimary),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Monthly Ledger Parameters', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: tokens.textPrimary)),
                    Text('Historical Vault Cash Reserve review.', style: TextStyle(fontSize: 11.5, color: tokens.textMuted)),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          if (isMobile) ...[
            Row(
              children: [
                Expanded(child: monthSelector),
                const SizedBox(width: 10),
                Expanded(child: yearField),
              ],
            ),
            const SizedBox(height: 10),
            branchSelector,
          ] else ...[
            Row(
              children: [
                Expanded(child: monthSelector),
                const SizedBox(width: 12),
                Expanded(child: yearField),
                const SizedBox(width: 12),
                Expanded(child: branchSelector),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildMonthlyLedgerDailyFeed(List<MonthlyLedgerRowData> rows) {
    final tokens = IcareSurfaceTokens.of(context);
    return Column(
      children: rows.map((r) {
        final netCash = (r.totalInflows - r.openingBalance) - r.totalOutflows;
        final isPos = netCash >= 0;
        return Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: Material(
            color: tokens.surface,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(8),
              side: BorderSide(color: tokens.borderSubtle),
            ),
            clipBehavior: Clip.antiAlias,
            child: ExpansionTile(
            shape: const Border(),
            iconColor: tokens.textMuted,
            collapsedIconColor: tokens.textMuted,
            tilePadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
            leading: Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
              decoration: BoxDecoration(
                color: tokens.surfaceSubtle,
                borderRadius: BorderRadius.circular(6),
                border: Border.all(color: tokens.borderSubtle),
              ),
              child: Text(
                r.date.length >= 10 ? r.date.substring(5) : r.date,
                style: bmTabularStyle(fontWeight: FontWeight.w700, fontSize: 12, color: tokens.textSecondary),
              ),
            ),
            title: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                  child: Text(
                    'Close: ${_formatIntegerCurrency(r.closingBalance)}',
                    overflow: TextOverflow.ellipsis,
                    style: bmTabularStyle(fontWeight: FontWeight.w700, fontSize: 13, color: tokens.textPrimary),
                  ),
                ),
                const SizedBox(width: 8),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
                  decoration: BoxDecoration(
                    color: isPos ? tokens.successBg : tokens.dangerBg,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: isPos ? tokens.successBorder : tokens.dangerBorder),
                  ),
                  child: Text(
                    '${isPos ? '+' : ''}${_formatIntegerCurrency(netCash)}',
                    style: bmTabularStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w700,
                      color: isPos ? tokens.successText : tokens.dangerText,
                    ),
                  ),
                ),
              ],
            ),
            subtitle: Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Wrap(
                spacing: 8,
                runSpacing: 2,
                children: [
                  Text('In: ${_formatIntegerCurrency(r.totalInflows)}', style: bmTabularStyle(fontSize: 11, color: tokens.successText, fontWeight: FontWeight.w600)),
                  Text('Out: ${_formatIntegerCurrency(r.totalOutflows)}', style: bmTabularStyle(fontSize: 11, color: tokens.dangerText, fontWeight: FontWeight.w600)),
                  Text('Open: ${_formatIntegerCurrency(r.openingBalance)}', style: bmTabularStyle(fontSize: 11, color: tokens.textMuted, fontWeight: FontWeight.w500)),
                ],
              ),
            ),
            childrenPadding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
            children: [
              Divider(color: tokens.borderSubtle),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text('Savings Deposits', style: TextStyle(fontSize: 11.5, color: tokens.textMuted)),
                  Text(_formatIntegerCurrency(r.savingsDeposit), style: bmTabularStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: tokens.textPrimary)),
                ],
              ),
              const SizedBox(height: 4),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text('Daily Collections (60d/120d)', style: TextStyle(fontSize: 11.5, color: tokens.textMuted)),
                  Text(_formatIntegerCurrency(r.repDaily + r.rep120Days), style: bmTabularStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: tokens.textPrimary)),
                ],
              ),
              const SizedBox(height: 4),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text('Bank Deposits', style: TextStyle(fontSize: 11.5, color: tokens.textMuted)),
                  Text(_formatIntegerCurrency(r.bankDeposit), style: bmTabularStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: tokens.dangerText)),
                ],
              ),
              const SizedBox(height: 4),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text('Active Loan Disbursements', style: TextStyle(fontSize: 11.5, color: tokens.textMuted)),
                  Text(_formatIntegerCurrency(r.disb60d + r.disb120d + r.disb12w + r.disb24w + r.disbMth), style: bmTabularStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: tokens.dangerText)),
                ],
              ),
            ],
          ),
          ),
        );
      }).toList(),
    );
  }

  Widget _buildMonthlyLedgerTable(List<MonthlyLedgerRowData> rows, bool isMobile) {
    final tokens = IcareSurfaceTokens.of(context);
    // Column Totals for Summary Row (every numeric column summed; Opening/Closing reflect Day-1 / Month-End)
    final monthOpening = rows.isNotEmpty ? rows.first.openingBalance : 0.0;
    final monthClosing = rows.isNotEmpty ? rows.last.closingBalance : 0.0;
    final totalSavings = rows.fold(0.0, (s, r) => s + r.savingsDeposit);
    final totalRepDaily = rows.fold(0.0, (s, r) => s + r.repDaily);
    final totalRep120 = rows.fold(0.0, (s, r) => s + r.rep120Days);
    final totalRep12w = rows.fold(0.0, (s, r) => s + r.rep12Weeks);
    final totalRep24w = rows.fold(0.0, (s, r) => s + r.rep24Weeks);
    final totalRepMth = rows.fold(0.0, (s, r) => s + r.repMonthly);
    final totalLapsReserve = rows.fold(0.0, (s, r) => s + r.lapsReserve);
    final totalFundsHo = rows.fold(0.0, (s, r) => s + r.fundsReceivedHo);
    final totalFundsBranch = rows.fold(0.0, (s, r) => s + r.fundsReceivedOtherBranch);
    final totalFundsArea = rows.fold(0.0, (s, r) => s + r.fundsReceivedOtherArea);
    final totalAssetCredit = rows.fold(0.0, (s, r) => s + r.assetCreditSales);
    final totalCashAndCarry = rows.fold(0.0, (s, r) => s + r.cashAndCarry);
    final totalLoanRecAsset = rows.fold(0.0, (s, r) => s + r.loanReceivedAsset);
    final totalLoanRecFinance = rows.fold(0.0, (s, r) => s + r.loanReceivedFinance);
    final totalDaily11 = rows.fold(0.0, (s, r) => s + r.daily11Pct);
    final totalDaily20 = rows.fold(0.0, (s, r) => s + r.daily20Pct);
    final totalWeekly11 = rows.fold(0.0, (s, r) => s + r.weekly11Pct);
    final totalWeekly20 = rows.fold(0.0, (s, r) => s + r.weekly20Pct);
    final totalRiskPremium = rows.fold(0.0, (s, r) => s + r.riskPremiumReturns);
    final totalContingency = rows.fold(0.0, (s, r) => s + r.contingency);
    final totalFormDamage = rows.fold(0.0, (s, r) => s + r.creditFormDamage);
    final totalBonus = rows.fold(0.0, (s, r) => s + r.bonus);
    final totalAppFee = rows.fold(0.0, (s, r) => s + r.appFee);
    final totalPassbook = rows.fold(0.0, (s, r) => s + r.passbook);
    final totalBankWithdr = rows.fold(0.0, (s, r) => s + r.bankWithdrawal);
    final totalAdjIn = rows.fold(0.0, (s, r) => s + r.adjustmentIn);
    final totalInflows = monthOpening + rows.fold(0.0, (s, r) => s + (r.totalInflows - r.openingBalance));
    final totalDisb60d = rows.fold(0.0, (s, r) => s + r.disb60d);
    final totalDisb120d = rows.fold(0.0, (s, r) => s + r.disb120d);
    final totalDisb12w = rows.fold(0.0, (s, r) => s + r.disb12w);
    final totalDisb24w = rows.fold(0.0, (s, r) => s + r.disb24w);
    final totalDisbMth = rows.fold(0.0, (s, r) => s + r.disbMth);
    final totalXferBranch = rows.fold(0.0, (s, r) => s + r.fundTransferredOtherBranch);
    final totalXferHo = rows.fold(0.0, (s, r) => s + r.fundTransferredHo);
    final totalXferArea = rows.fold(0.0, (s, r) => s + r.fundToOtherArea);
    final totalToAssets = rows.fold(0.0, (s, r) => s + r.fundToAssetProgram);
    final totalToFinance = rows.fold(0.0, (s, r) => s + r.fundToProductFinance);
    final totalProdWithdr = rows.fold(0.0, (s, r) => s + r.productWithdrawal);
    final totalSalaries = rows.fold(0.0, (s, r) => s + r.staffSalaries);
    final totalOfficeExp = rows.fold(0.0, (s, r) => s + r.officeExpenses);
    final totalLapsRet = rows.fold(0.0, (s, r) => s + r.lapsReturns);
    final totalBankDep = rows.fold(0.0, (s, r) => s + r.bankDeposit);
    final totalContingencyOut = rows.fold(0.0, (s, r) => s + r.contingencyOut);
    final totalAdjOut = rows.fold(0.0, (s, r) => s + r.adjustmentOut);
    final totalOutflows = rows.fold(0.0, (s, r) => s + r.totalOutflows);

    final totalAssetReceipts = totalLoanRecAsset + totalAssetCredit + totalCashAndCarry;
    final assetVariance = totalAssetReceipts - totalToAssets;
    final isAssetSettled = assetVariance.abs() < 0.01;
    final headerStyle = TextStyle(fontWeight: FontWeight.w700, fontSize: 11.5, color: tokens.textPrimary);
    final cellStyle = bmTabularStyle(fontSize: 11, fontWeight: FontWeight.w500, color: tokens.textPrimary);
    final totalStyle = bmTabularStyle(fontSize: 11, fontWeight: FontWeight.w700, color: tokens.textPrimary);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (isMobile)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Row(
              children: [
                Icon(Icons.swipe_outlined, size: 14, color: tokens.textMuted),
                const SizedBox(width: 4),
                Text('Scroll horizontally to view all columns', style: TextStyle(fontSize: 11, color: tokens.textMuted, fontStyle: FontStyle.italic)),
              ],
            ),
          ),
        IcareDataTable(
          minWidth: 3300,
          columns: [
                DataColumn(label: Text('Date', style: headerStyle)),
                DataColumn(label: Text('Opening Balance', style: headerStyle)),
                DataColumn(label: Text('Savings Deposit', style: headerStyle)),
                DataColumn(label: Text('Repay (60d)', style: headerStyle)),
                DataColumn(label: Text('Repay (120d)', style: headerStyle)),
                DataColumn(label: Text('Repay (12w)', style: headerStyle)),
                DataColumn(label: Text('Repay (24w)', style: headerStyle)),
                DataColumn(label: Text('Repay (Mth)', style: headerStyle)),
                DataColumn(label: Text('Laps Reserve', style: headerStyle)),
                DataColumn(label: Text('Funds from HO', style: headerStyle)),
                DataColumn(label: Text('Funds from Branch', style: headerStyle)),
                DataColumn(label: Text('Funds from Area', style: headerStyle)),
                DataColumn(label: Text('Asset Credit', style: headerStyle)),
                DataColumn(label: Text('Cash & Carry', style: headerStyle)),
                DataColumn(label: Text('Funds from Asset', style: headerStyle)),
                DataColumn(label: Text('Loan Finance', style: headerStyle)),
                DataColumn(label: Text('Daily 11%', style: headerStyle)),
                DataColumn(label: Text('Daily 20%', style: headerStyle)),
                DataColumn(label: Text('Weekly 11%', style: headerStyle)),
                DataColumn(label: Text('Weekly 20%', style: headerStyle)),
                DataColumn(label: Text('Risk Premium', style: headerStyle)),
                DataColumn(label: Text('Contingency', style: headerStyle)),
                DataColumn(label: Text('Form Damage', style: headerStyle)),
                DataColumn(label: Text('Bonus', style: headerStyle)),
                DataColumn(label: Text('App Fee', style: headerStyle)),
                DataColumn(label: Text('Passbook', style: headerStyle)),
                DataColumn(label: Text('Bank Withdr.', style: headerStyle)),
                DataColumn(label: Text('Adjustment In', style: headerStyle)),
                DataColumn(label: Text('Total Inflows', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 11.5, color: tokens.successText))),
                // Outflows
                DataColumn(label: Text('Disb 60d', style: headerStyle)),
                DataColumn(label: Text('Disb 120d', style: headerStyle)),
                DataColumn(label: Text('Disb 12w', style: headerStyle)),
                DataColumn(label: Text('Disb 24w', style: headerStyle)),
                DataColumn(label: Text('Disb Mth', style: headerStyle)),
                DataColumn(label: Text('Xfer Branch', style: headerStyle)),
                DataColumn(label: Text('Xfer HO', style: headerStyle)),
                DataColumn(label: Text('Xfer Area', style: headerStyle)),
                DataColumn(label: Text('To Assets', style: headerStyle)),
                DataColumn(label: Text('To Finance', style: headerStyle)),
                DataColumn(label: Text('Prod/Sav Withdr.', style: headerStyle)),
                DataColumn(label: Text('Staff Salaries', style: headerStyle)),
                DataColumn(label: Text('Office Expenses', style: headerStyle)),
                DataColumn(label: Text('Laps Return', style: headerStyle)),
                DataColumn(label: Text('Bank Deposit', style: headerStyle)),
                DataColumn(label: Text('Contingency Out', style: headerStyle)),
                DataColumn(label: Text('Adjustment Out', style: headerStyle)),
                DataColumn(label: Text('Total Outflows', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 11.5, color: tokens.dangerText))),
                DataColumn(label: Text('Closing Balance', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 11.5, color: tokens.textPrimary))),
              ],
              rows: [
                ...rows.map((r) {
                  return DataRow(
                    color: WidgetStateProperty.resolveWith<Color?>((states) {
                      final idx = rows.indexOf(r);
                      if (idx.isOdd) return tokens.surfaceSubtle;
                      return tokens.surface;
                    }),
                    cells: [
                      DataCell(Text(r.date, style: bmTabularStyle(fontSize: 11, fontWeight: FontWeight.w600, color: tokens.textPrimary))),
                      DataCell(Text(_formatLedgerCell(r.openingBalance), style: cellStyle)),
                      DataCell(Text(_formatLedgerCell(r.savingsDeposit), style: cellStyle)),
                      DataCell(Text(_formatLedgerCell(r.repDaily), style: cellStyle)),
                      DataCell(Text(_formatLedgerCell(r.rep120Days), style: cellStyle)),
                      DataCell(Text(_formatLedgerCell(r.rep12Weeks), style: cellStyle)),
                      DataCell(Text(_formatLedgerCell(r.rep24Weeks), style: cellStyle)),
                      DataCell(Text(_formatLedgerCell(r.repMonthly), style: cellStyle)),
                      DataCell(Text(_formatLedgerCell(r.lapsReserve), style: cellStyle)),
                      DataCell(Text(_formatLedgerCell(r.fundsReceivedHo), style: cellStyle)),
                      DataCell(Text(_formatLedgerCell(r.fundsReceivedOtherBranch), style: cellStyle)),
                      DataCell(Text(_formatLedgerCell(r.fundsReceivedOtherArea), style: cellStyle)),
                      DataCell(Text(_formatLedgerCell(r.assetCreditSales), style: cellStyle)),
                      DataCell(Text(_formatLedgerCell(r.cashAndCarry), style: cellStyle)),
                      DataCell(Text(_formatLedgerCell(r.loanReceivedAsset), style: cellStyle)),
                      DataCell(Text(_formatLedgerCell(r.loanReceivedFinance), style: cellStyle)),
                      DataCell(Text(_formatLedgerCell(r.daily11Pct), style: cellStyle)),
                      DataCell(Text(_formatLedgerCell(r.daily20Pct), style: cellStyle)),
                      DataCell(Text(_formatLedgerCell(r.weekly11Pct), style: cellStyle)),
                      DataCell(Text(_formatLedgerCell(r.weekly20Pct), style: cellStyle)),
                      DataCell(Text(_formatLedgerCell(r.riskPremiumReturns), style: cellStyle)),
                      DataCell(Text(_formatLedgerCell(r.contingency), style: cellStyle)),
                      DataCell(Text(_formatLedgerCell(r.creditFormDamage), style: cellStyle)),
                      DataCell(Text(_formatLedgerCell(r.bonus), style: cellStyle)),
                      DataCell(Text(_formatLedgerCell(r.appFee), style: cellStyle)),
                      DataCell(Text(_formatLedgerCell(r.passbook), style: cellStyle)),
                      DataCell(Text(_formatLedgerCell(r.bankWithdrawal), style: cellStyle)),
                      DataCell(Text(_formatLedgerCell(r.adjustmentIn), style: cellStyle)),
                      DataCell(Text(_formatLedgerCell(r.totalInflows), style: bmTabularStyle(fontSize: 11, fontWeight: FontWeight.w700, color: tokens.successText))),
                      DataCell(Text(_formatLedgerCell(r.disb60d), style: cellStyle)),
                      DataCell(Text(_formatLedgerCell(r.disb120d), style: cellStyle)),
                      DataCell(Text(_formatLedgerCell(r.disb12w), style: cellStyle)),
                      DataCell(Text(_formatLedgerCell(r.disb24w), style: cellStyle)),
                      DataCell(Text(_formatLedgerCell(r.disbMth), style: cellStyle)),
                      DataCell(Text(_formatLedgerCell(r.fundTransferredOtherBranch), style: cellStyle)),
                      DataCell(Text(_formatLedgerCell(r.fundTransferredHo), style: cellStyle)),
                      DataCell(Text(_formatLedgerCell(r.fundToOtherArea), style: cellStyle)),
                      DataCell(Text(_formatLedgerCell(r.fundToAssetProgram), style: cellStyle)),
                      DataCell(Text(_formatLedgerCell(r.fundToProductFinance), style: cellStyle)),
                      DataCell(Text(_formatLedgerCell(r.productWithdrawal), style: cellStyle)),
                      DataCell(Text(_formatLedgerCell(r.staffSalaries), style: cellStyle)),
                      DataCell(Text(_formatLedgerCell(r.officeExpenses), style: cellStyle)),
                      DataCell(Text(_formatLedgerCell(r.lapsReturns), style: cellStyle)),
                      DataCell(Text(_formatLedgerCell(r.bankDeposit), style: cellStyle)),
                      DataCell(Text(_formatLedgerCell(r.contingencyOut), style: cellStyle)),
                      DataCell(Text(_formatLedgerCell(r.adjustmentOut), style: cellStyle)),
                      DataCell(Text(_formatLedgerCell(r.totalOutflows), style: bmTabularStyle(fontSize: 11, fontWeight: FontWeight.w700, color: tokens.dangerText))),
                      DataCell(Text(_formatLedgerCell(r.closingBalance), style: bmTabularStyle(fontSize: 11, fontWeight: FontWeight.w800, color: tokens.textPrimary))),
                    ],
                  );
                }),
                // Total Summary Row
                DataRow(
                  color: WidgetStateProperty.all(tokens.neutralBg),
                  cells: [
                    DataCell(Text('MONTH TOTAL', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: tokens.textPrimary))),
                    DataCell(Text(_formatLedgerCell(monthOpening), style: totalStyle)),
                    DataCell(Text(_formatLedgerCell(totalSavings), style: totalStyle)),
                    DataCell(Text(_formatLedgerCell(totalRepDaily), style: totalStyle)),
                    DataCell(Text(_formatLedgerCell(totalRep120), style: totalStyle)),
                    DataCell(Text(_formatLedgerCell(totalRep12w), style: totalStyle)),
                    DataCell(Text(_formatLedgerCell(totalRep24w), style: totalStyle)),
                    DataCell(Text(_formatLedgerCell(totalRepMth), style: totalStyle)),
                    DataCell(Text(_formatLedgerCell(totalLapsReserve), style: totalStyle)),
                    DataCell(Text(_formatLedgerCell(totalFundsHo), style: totalStyle)),
                    DataCell(Text(_formatLedgerCell(totalFundsBranch), style: totalStyle)),
                    DataCell(Text(_formatLedgerCell(totalFundsArea), style: totalStyle)),
                    DataCell(Text(_formatLedgerCell(totalAssetCredit), style: totalStyle)),
                    DataCell(Text(_formatLedgerCell(totalCashAndCarry), style: totalStyle)),
                    DataCell(Text(_formatLedgerCell(totalLoanRecAsset), style: totalStyle)),
                    DataCell(Text(_formatLedgerCell(totalLoanRecFinance), style: totalStyle)),
                    DataCell(Text(_formatLedgerCell(totalDaily11), style: totalStyle)),
                    DataCell(Text(_formatLedgerCell(totalDaily20), style: totalStyle)),
                    DataCell(Text(_formatLedgerCell(totalWeekly11), style: totalStyle)),
                    DataCell(Text(_formatLedgerCell(totalWeekly20), style: totalStyle)),
                    DataCell(Text(_formatLedgerCell(totalRiskPremium), style: totalStyle)),
                    DataCell(Text(_formatLedgerCell(totalContingency), style: totalStyle)),
                    DataCell(Text(_formatLedgerCell(totalFormDamage), style: totalStyle)),
                    DataCell(Text(_formatLedgerCell(totalBonus), style: totalStyle)),
                    DataCell(Text(_formatLedgerCell(totalAppFee), style: totalStyle)),
                    DataCell(Text(_formatLedgerCell(totalPassbook), style: totalStyle)),
                    DataCell(Text(_formatLedgerCell(totalBankWithdr), style: totalStyle)),
                    DataCell(Text(_formatLedgerCell(totalAdjIn), style: totalStyle)),
                    DataCell(Text(_formatLedgerCell(totalInflows), style: bmTabularStyle(fontSize: 11.5, fontWeight: FontWeight.w800, color: tokens.successText))),
                    DataCell(Text(_formatLedgerCell(totalDisb60d), style: totalStyle)),
                    DataCell(Text(_formatLedgerCell(totalDisb120d), style: totalStyle)),
                    DataCell(Text(_formatLedgerCell(totalDisb12w), style: totalStyle)),
                    DataCell(Text(_formatLedgerCell(totalDisb24w), style: totalStyle)),
                    DataCell(Text(_formatLedgerCell(totalDisbMth), style: totalStyle)),
                    DataCell(Text(_formatLedgerCell(totalXferBranch), style: totalStyle)),
                    DataCell(Text(_formatLedgerCell(totalXferHo), style: totalStyle)),
                    DataCell(Text(_formatLedgerCell(totalXferArea), style: totalStyle)),
                    DataCell(Text(_formatLedgerCell(totalToAssets), style: totalStyle)),
                    DataCell(Text(_formatLedgerCell(totalToFinance), style: totalStyle)),
                    DataCell(Text(_formatLedgerCell(totalProdWithdr), style: totalStyle)),
                    DataCell(Text(_formatLedgerCell(totalSalaries), style: totalStyle)),
                    DataCell(Text(_formatLedgerCell(totalOfficeExp), style: totalStyle)),
                    DataCell(Text(_formatLedgerCell(totalLapsRet), style: totalStyle)),
                    DataCell(Text(_formatLedgerCell(totalBankDep), style: totalStyle)),
                    DataCell(Text(_formatLedgerCell(totalContingencyOut), style: totalStyle)),
                    DataCell(Text(_formatLedgerCell(totalAdjOut), style: totalStyle)),
                    DataCell(Text(_formatLedgerCell(totalOutflows), style: bmTabularStyle(fontSize: 11.5, fontWeight: FontWeight.w800, color: tokens.dangerText))),
                    DataCell(Text(_formatLedgerCell(monthClosing), style: bmTabularStyle(fontSize: 11.5, fontWeight: FontWeight.w800, color: tokens.textPrimary))),
                  ],
                ),
              ],
            ),
        const SizedBox(height: 14),
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: isAssetSettled ? tokens.successBg : tokens.warningBg,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: isAssetSettled ? tokens.successBorder : tokens.warningBorder,
            ),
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
                        Icon(
                          isAssetSettled ? Icons.check_circle_outline : Icons.pending_actions_outlined,
                          size: 18,
                          color: isAssetSettled ? tokens.successDot : tokens.warningDot,
                        ),
                        const SizedBox(width: 8),
                        Flexible(
                          child: Text(
                            isAssetSettled
                                ? 'Month-End Asset Program Settled'
                                : 'Month-End Asset Program Settlement Variance',
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w700,
                              color: isAssetSettled ? tokens.successText : tokens.warningText,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    decoration: BoxDecoration(
                      color: tokens.surfaceElevated,
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(color: isAssetSettled ? tokens.successBorder : tokens.warningBorder),
                    ),
                    child: Text(
                      isAssetSettled
                          ? 'Balanced'
                          : 'Variance: ${_formatCurrency(assetVariance)}',
                      style: bmTabularStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        color: isAssetSettled ? tokens.successText : tokens.warningText,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 16,
                runSpacing: 6,
                children: [
                  Text(
                    'Funds from Asset: ${_formatCurrency(totalLoanRecAsset)}',
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: tokens.textSecondary),
                  ),
                  Text(
                    'Asset Credit Sales: ${_formatCurrency(totalAssetCredit)}',
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: tokens.textSecondary),
                  ),
                  Text(
                    'Cash & Carry: ${_formatCurrency(totalCashAndCarry)}',
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: tokens.textSecondary),
                  ),
                  Text(
                    'Total Asset Receipts: ${_formatCurrency(totalAssetReceipts)}',
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: tokens.successText),
                  ),
                  Text(
                    'Fund to Asset Program: ${_formatCurrency(totalToAssets)}',
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: tokens.dangerText),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  // ==========================================
  // SHARED FORM / METRIC HELPERS
  // ==========================================

  Widget _buildMetricCard({
    required double width,
    required String label,
    required String value,
    IconData? icon,
    Color? iconColor,
    Color? iconBg,
    String? delta,
    bool isDeltaInverse = false,
    Color? valueColor,
  }) {
    final tokens = IcareSurfaceTokens.of(context);
    return SizedBox(
      width: width,
      child: IcareMetricCard(
        label: label,
        value: value,
        icon: icon,
        delta: delta,
        isInverseDelta: isDeltaInverse,
        topBorderColor: iconColor ?? tokens.brandPrimary,
        statusTextColor: valueColor,
      ),
    );
  }

  Widget _buildNumberInputField(String label, TextEditingController ctrl) {
    final tokens = IcareSurfaceTokens.of(context);
    return TextFormField(
      controller: ctrl,
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
      decoration: InputDecoration(
        labelText: label,
        labelStyle: TextStyle(fontSize: 12, color: tokens.textMuted),
        prefixIcon: Container(
          padding: const EdgeInsets.only(left: 12, right: 8),
          alignment: Alignment.centerLeft,
          width: 32,
          child: Text('₦', style: TextStyle(fontWeight: FontWeight.w700, color: tokens.textSecondary, fontSize: 13)),
        ),
        filled: true,
        fillColor: tokens.surfaceSubtle,
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide(color: tokens.borderSubtle)),
        enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide(color: tokens.borderStrong)),
        focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide(color: tokens.brandPrimary, width: 1.5)),
        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      ),
      style: bmTabularStyle(fontSize: 13, fontWeight: FontWeight.w600, color: tokens.textPrimary),
    );
  }

  Widget _buildTextInputField(String label, TextEditingController ctrl, {String? placeholder}) {
    final tokens = IcareSurfaceTokens.of(context);
    return TextFormField(
      controller: ctrl,
      decoration: InputDecoration(
        labelText: label,
        labelStyle: TextStyle(fontSize: 12, color: tokens.textMuted),
        hintText: placeholder,
        hintStyle: TextStyle(fontSize: 12, color: tokens.textMuted),
        filled: true,
        fillColor: tokens.surfaceSubtle,
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide(color: tokens.borderSubtle)),
        enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide(color: tokens.borderStrong)),
        focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide(color: tokens.brandPrimary, width: 1.5)),
        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      ),
      style: TextStyle(fontSize: 13, color: tokens.textPrimary),
    );
  }
}
