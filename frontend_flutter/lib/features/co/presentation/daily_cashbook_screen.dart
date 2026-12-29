import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import '../../../core/theme/icare_motion.dart';
import '../../../core/theme/icare_spacing.dart';
import '../../../core/theme/icare_theme_tokens.dart';
import '../../../core/widgets/icare_card.dart';
import '../../../core/widgets/icare_fintech_mobile_widgets.dart';
import '../../../core/widgets/icare_grouped_list_card.dart';
import '../../../core/widgets/icare_metric_card.dart';
import '../../../core/widgets/icare_section_header.dart';
import '../../../core/widgets/icare_skeleton_loader.dart';
import '../../../core/widgets/icare_status_badge.dart';
import '../../../core/auth/auth_state.dart';
import '../../../core/auth/auth_controller.dart';
import '../../../core/auth/role_utils.dart';
import '../../../core/errors/app_error_formatter.dart';
import '../../../core/utils/currency_formatter.dart';
import 'widgets/co_cashbook_charts.dart';
import 'widgets/co_shared_widgets.dart';
import '../data/datasources/co_api_service.dart';
import '../../bm/data/datasources/master_cashbook_api_service.dart';
import '../../bm/data/models/master_cashbook_models.dart';
import '../../shared/presentation/co_app_scaffold.dart';
import 'co_dashboard_screen.dart';
import 'providers/co_collections_navigation_provider.dart';

/// Riverpod family provider using composite String key "$dateStr||$officer" to guarantee value equality and eliminate infinite refetches
final coCashbookDataProvider = FutureProvider.family<Map<String, dynamic>, String>((ref, key) async {
  ref.watch(authSessionScopeProvider);
  final parts = key.split('||');
  final dateStr = parts.isNotEmpty && parts[0] != 'null' && parts[0].isNotEmpty ? parts[0] : null;
  final officer = parts.length > 1 && parts[1] != 'null' && parts[1].isNotEmpty ? parts[1] : null;

  final api = ref.watch(coApiServiceProvider);
  return api.getCoCashbook(dateStr: dateStr, officer: officer);
});

/// Riverpod family provider for retrieving today's attributed client fees for the CO
final clientFeesProvider = FutureProvider.family<List<dynamic>, String>((ref, key) async {
  ref.watch(authSessionScopeProvider);
  final parts = key.split('||');
  final dateStr = parts.isNotEmpty && parts[0] != 'null' && parts[0].isNotEmpty ? parts[0] : null;
  final officer = parts.length > 1 && parts[1] != 'null' && parts[1].isNotEmpty ? parts[1] : null;

  final api = ref.watch(coApiServiceProvider);
  return api.getClientFees(dateStr: dateStr, officer: officer);
});

/// Credit Officer Daily Cashbook & Reconciliation
/// Double-entry physical cashbook verified against the Primary Vault Ledger.
/// Strict Zero-Emoji Governance (Material / SVG Icons only).
class DailyCashbookScreen extends ConsumerStatefulWidget {
  const DailyCashbookScreen({super.key});

  @override
  ConsumerState<DailyCashbookScreen> createState() => _DailyCashbookScreenState();
}

class _DailyCashbookScreenState extends ConsumerState<DailyCashbookScreen> {
  DateTime? _userSelectedDate;
  DateTime _displayDate = DateTime.now();
  String? _selectedOfficer;
  final Map<String, String> _initialEodTexts = {};

  // Mobile Operational Hub Navigation
  int _mobileCashbookTab = 0; // 0: T-Ledger, 1: EOD Controls, 2: Field Tally, 3: Reversals
  int _mobileNotPaidLimit = 10;
  int _mobileLedgerSubTab = 0; // 0: Inflows (Debit), 1: Outflows (Credit)
  bool _mobileShowAllLedgerItems = false;

  // EOD Form & Itemized Treasury Controllers
  final TextEditingController _openingCtrl = TextEditingController();
  final TextEditingController _depositAmtCtrl = TextEditingController();
  final TextEditingController _depositRefCtrl = TextEditingController();
  final TextEditingController _depositReasonCtrl = TextEditingController();
  String _selectedDepositBankCode = '1051';
  final TextEditingController _expenseAmtCtrl = TextEditingController();
  final TextEditingController _expenseRefCtrl = TextEditingController();
  final TextEditingController _expenseReasonCtrl = TextEditingController();
  String? _selectedExpenseSubCode;

  // Reversal Hub Controllers
  String? _selectedRevOptionId;
  String? _selectedRevOptionType;
  final TextEditingController _revReasonCtrl = TextEditingController();

  // Feedback states
  String? _statusBannerText;
  String _statusBannerSeverity = 'success';
  IconData _statusBannerIcon = Icons.check_circle_outline;

  bool _isSubmittingEod = false;
  bool _isSubmittingDeposit = false;
  bool _isSubmittingExpense = false;
  bool _isSubmittingReversal = false;
  String? _lastLoadedKey;

  final Map<String, String> _attemptIdemKeys = {};
  int _attemptSeq = 0;

  String _getAttemptIdemKey(String formTag) {
    return _attemptIdemKeys.putIfAbsent(
      formTag,
      () => '$formTag-${DateTime.now().microsecondsSinceEpoch}-${_attemptSeq++}',
    );
  }

  void _clearAttemptIdemKey(String formTag) {
    _attemptIdemKeys.remove(formTag);
  }

  @override
  void initState() {
    super.initState();
    _openingCtrl.addListener(() => _clearAttemptIdemKey('co_eod_open'));
    for (final ctrl in [_depositAmtCtrl, _depositRefCtrl, _depositReasonCtrl]) {
      ctrl.addListener(() => _clearAttemptIdemKey('co_bdep'));
    }
    for (final ctrl in [_expenseAmtCtrl, _expenseRefCtrl, _expenseReasonCtrl]) {
      ctrl.addListener(() => _clearAttemptIdemKey('co_cexp'));
    }
    _revReasonCtrl.addListener(() => _clearAttemptIdemKey('co_rev'));
  }

  @override
  void dispose() {
    _openingCtrl.dispose();
    _depositAmtCtrl.dispose();
    _depositRefCtrl.dispose();
    _depositReasonCtrl.dispose();
    _expenseAmtCtrl.dispose();
    _expenseRefCtrl.dispose();
    _expenseReasonCtrl.dispose();
    _revReasonCtrl.dispose();
    super.dispose();
  }

  DateTime get _selectedDate => _userSelectedDate ?? _displayDate;
  String get _dateQueryStr =>
      _userSelectedDate != null ? DateFormat('yyyy-MM-dd').format(_userSelectedDate!) : '';
  String get _dateStr => DateFormat('yyyy-MM-dd').format(_selectedDate);
  String get _currentKey => '$_dateQueryStr||${_selectedOfficer ?? ""}';

  String _formatInputNum(num val) {
    if (val == 0) return '';
    return val % 1 == 0 ? val.toStringAsFixed(0) : val.toStringAsFixed(2);
  }

  void _populateEodControllers(Map<String, dynamic> data) {
    final inflows = (data['inflows'] as Map<String, dynamic>?) ?? {};
    final op = (inflows['opening_balance'] ?? 0.0) as num;
    _openingCtrl.text = _formatInputNum(op);
    _initialEodTexts['opening_balance'] = _openingCtrl.text;
  }

  void _syncReversalDefaults(List<Map<String, dynamic>> reversalOptions) {
    if (reversalOptions.isEmpty) {
      if (_selectedRevOptionId != null || _selectedRevOptionType != null) {
        setState(() {
          _selectedRevOptionId = null;
          _selectedRevOptionType = null;
        });
      }
      return;
    }
    final stillValid = reversalOptions.any((o) => o['record_id'] == _selectedRevOptionId);
    if (!stillValid) {
      final first = reversalOptions.first;
      setState(() {
        _selectedRevOptionId = first['record_id']?.toString();
        _selectedRevOptionType = first['record_type']?.toString() ?? 'Cashbook';
      });
    }
  }

  Widget _buildClientFeesList() {
    final tokens = IcareSurfaceTokens.of(context);
    final feesAsync = ref.watch(clientFeesProvider(_currentKey));
    return feesAsync.when(
      loading: () => const Padding(
        padding: EdgeInsets.symmetric(vertical: 8),
        child: Center(child: SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))),
      ),
      error: (e, _) => CoInlineErrorCard(
        error: e,
        onRetry: () => ref.invalidate(clientFeesProvider(_currentKey)),
      ),
      data: (fees) {
        if (fees.isEmpty) {
          return Container(
            width: double.infinity,
            margin: const EdgeInsets.only(top: 8),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: tokens.surfaceSubtle,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: tokens.borderSubtle),
            ),
            child: Row(
              children: [
                Icon(Icons.info_outline, size: 16, color: tokens.textMuted),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'No client fees recorded for this date yet. Tap "Record Client Fee" to open Single Client Quick Entry.',
                    style: TextStyle(fontSize: 11.5, color: tokens.textMuted),
                  ),
                ),
              ],
            ),
          );
        }

        return Container(
          width: double.infinity,
          margin: const EdgeInsets.only(top: 10),
          decoration: BoxDecoration(
            color: tokens.surfaceSubtle,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: tokens.borderSubtle),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                child: SizedBox(
                  width: double.infinity,
                  child: Wrap(
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 8,
                    runSpacing: 4,
                    children: [
                      Text(
                        'Recorded Client Fees (${fees.length})',
                        style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: tokens.textSecondary),
                      ),
                      Text(
                        'Attributed in Audit View',
                        style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: tokens.successText),
                      ),
                    ],
                  ),
                ),
              ),
              Divider(height: 1, color: tokens.borderSubtle),
              ...fees.map((f) {
                final m = f as Map<String, dynamic>;
                final cName = m['client_name'] ?? 'Unknown';
                final cCode = m['client_code'] ?? 'N/A';
                final fType = m['fee_type'] ?? 'FEE';
                final amt = (m['amount'] as num?)?.toDouble() ?? 0.0;

                return Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: BoxDecoration(
                    border: Border(bottom: BorderSide(color: tokens.borderSubtle)),
                  ),
                  child: Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(
                          color: tokens.infoBg,
                          borderRadius: BorderRadius.circular(4),
                          border: Border.all(color: tokens.infoBorder),
                        ),
                        child: Text(
                          fType,
                          style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700, color: tokens.infoText),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '$cCode — $cName',
                          style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: tokens.textPrimary),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      Text(
                        CurrencyFormatter.formatNaira(amt, showDecimals: true),
                        style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800, color: tokens.successText),
                      ),
                    ],
                  ),
                );
              }),
            ],
          ),
        );
      },
    );
  }

  void _routeToSingleClientFeeCollection() {
    ref.read(collectionsTabProvider.notifier).state = 0;
    ref.read(collectionsModeProvider.notifier).state = 'Single Client Quick Entry';
    ref.read(activeCoPageProvider.notifier).state = 'Collections';
  }

  Future<void> _handleSaveEod(bool isOpen, String openReason) async {
    if (!isOpen) {
      _showBanner(
        'Cannot update Opening Balance today ($openReason).',
        'danger',
        Icons.error_outline,
      );
      return;
    }

    final currentOp = _openingCtrl.text.replaceAll(',', '').trim();
    if (_initialEodTexts['opening_balance'] == currentOp) {
      _showBanner('No change detected in Opening Balance.', 'warning', Icons.info_outline);
      return;
    }
    final opVal = currentOp.isEmpty ? 0.0 : (double.tryParse(currentOp) ?? 0.0);

    final idemKey = _getAttemptIdemKey('co_eod_open');
    setState(() => _isSubmittingEod = true);
    try {
      final api = ref.read(coApiServiceProvider);
      final payload = <String, dynamic>{
        'date': _dateStr,
        if (_selectedOfficer != null && _selectedOfficer!.isNotEmpty) 'officer': _selectedOfficer,
        'opening_balance': opVal,
      };

      final res = await api.submitEodAdjustments(payload, idempotencyKey: idemKey);
      _clearAttemptIdemKey('co_eod_open');
      _showBanner(
        res['message'] ?? 'Opening Balance updated successfully.',
        'success',
        Icons.check_circle_outline,
      );
      _lastLoadedKey = null;
      ref.invalidate(coCashbookDataProvider(_currentKey));
      ref.invalidate(coDashboardProvider);
      ref.invalidate(clientFeesProvider(_currentKey));
      ref.read(globalRefreshSignalProvider.notifier).state++;
    } catch (e) {
      _showBanner(
        'Error updating Opening Balance: ${AppErrorDetails.from(e).message}',
        'danger',
        Icons.error_outline,
      );
    } finally {
      if (mounted) setState(() => _isSubmittingEod = false);
    }
  }

  Future<void> _handlePostCoBankDeposit(bool isOpen, String openReason) async {
    if (!isOpen) {
      _showBanner('Cannot post bank deposit today ($openReason).', 'danger', Icons.error_outline);
      return;
    }
    final amt = double.tryParse(_depositAmtCtrl.text.replaceAll(',', '').trim()) ?? 0.0;
    final reason = _depositReasonCtrl.text.trim();
    final reference = _depositRefCtrl.text.trim();
    if (amt <= 0) {
      _showBanner('Enter a valid deposit amount greater than zero.', 'warning', Icons.warning_amber_rounded);
      return;
    }
    if (reason.length < 3) {
      _showBanner('Provide a brief deposit reason or narration.', 'warning', Icons.warning_amber_rounded);
      return;
    }

    final idemKey = _getAttemptIdemKey('co_bdep');
    setState(() => _isSubmittingDeposit = true);
    try {
      final api = ref.read(coApiServiceProvider);
      final res = await api.postBankDeposit(
        amount: amt,
        reason: reason,
        idempotencyKey: idemKey,
        reference: reference.isEmpty ? null : reference,
        date: _dateStr,
        officer: _selectedOfficer,
        bankAccountCode: _selectedDepositBankCode,
      );
      _clearAttemptIdemKey('co_bdep');
      _depositAmtCtrl.clear();
      _depositRefCtrl.clear();
      _depositReasonCtrl.clear();
      _showBanner(
        res['message'] ?? 'Bank deposit recorded and deducted from unbanked vault cash.',
        'success',
        Icons.check_circle_outline,
      );
      _lastLoadedKey = null;
      ref.invalidate(coCashbookDataProvider(_currentKey));
      ref.invalidate(coDashboardProvider);
      ref.read(globalRefreshSignalProvider.notifier).state++;
    } catch (e) {
      _showBanner('Bank deposit failed: ${AppErrorDetails.from(e).message}', 'danger', Icons.error_outline);
    } finally {
      if (mounted) setState(() => _isSubmittingDeposit = false);
    }
  }

  Future<void> _handleSubmitCoCashExpense(bool isOpen, String openReason) async {
    if (!isOpen) {
      _showBanner('Cannot record local cash expense today ($openReason).', 'danger', Icons.error_outline);
      return;
    }
    final amt = double.tryParse(_expenseAmtCtrl.text.replaceAll(',', '').trim()) ?? 0.0;
    final reason = _expenseReasonCtrl.text.trim();
    final reference = _expenseRefCtrl.text.trim();
    if (amt <= 0) {
      _showBanner('Enter a valid cash expense amount greater than zero.', 'warning', Icons.warning_amber_rounded);
      return;
    }
    if (reason.length < 5) {
      _showBanner('Provide a detailed operational reason (at least 5 characters) for auditability.', 'warning', Icons.warning_amber_rounded);
      return;
    }

    final idemKey = _getAttemptIdemKey('co_cexp');
    setState(() => _isSubmittingExpense = true);
    try {
      final api = ref.read(coApiServiceProvider);
      final res = await api.submitCashExpenseRequest(
        amount: amt,
        reason: reason,
        idempotencyKey: idemKey,
        reference: reference.isEmpty ? null : reference,
        date: _dateStr,
        officer: _selectedOfficer,
        subAccountCode: _selectedExpenseSubCode,
      );
      _clearAttemptIdemKey('co_cexp');
      _expenseAmtCtrl.clear();
      _expenseRefCtrl.clear();
      _expenseReasonCtrl.clear();
      setState(() => _selectedExpenseSubCode = null);
      _showBanner(
        res['message'] ?? 'Cash expense request submitted for Branch Manager approval.',
        'success',
        Icons.check_circle_outline,
      );
      _lastLoadedKey = null;
      ref.invalidate(coCashbookDataProvider(_currentKey));
      ref.invalidate(coDashboardProvider);
      ref.read(globalRefreshSignalProvider.notifier).state++;
    } catch (e) {
      _showBanner('Cash expense submission failed: ${AppErrorDetails.from(e).message}', 'danger', Icons.error_outline);
    } finally {
      if (mounted) setState(() => _isSubmittingExpense = false);
    }
  }

  Future<void> _handleReversalRequest(bool isOpen, String openReason) async {
    if (!isOpen) {
      _showBanner(
        'Cannot submit reversal request today ($openReason).',
        'danger',
        Icons.error_outline,
      );
      return;
    }

    final reason = _revReasonCtrl.text.trim();
    if (_selectedRevOptionId == null || _selectedRevOptionId!.isEmpty) {
      _showBanner(
        'Please select an EOD transaction to flag for reversal.',
        'warning',
        Icons.warning_amber_rounded,
      );
      return;
    }
    if (reason.isEmpty) {
      _showBanner(
        'Please provide a valid reason for the reversal.',
        'warning',
        Icons.warning_amber_rounded,
      );
      return;
    }

    final idemKey = _getAttemptIdemKey('co_rev');
    setState(() => _isSubmittingReversal = true);
    try {
      final api = ref.read(coApiServiceProvider);
      final res = await api.requestCashbookReversal(
        {
          'record_id': _selectedRevOptionId!,
          'record_type': _selectedRevOptionType ?? 'Cashbook',
          'reason': reason,
        },
        idempotencyKey: idemKey,
      );
      _clearAttemptIdemKey('co_rev');

      _showBanner(
        res['message'] ?? 'Cashbook reversal request submitted to BM.',
        'success',
        Icons.check_circle_outline,
      );
      _revReasonCtrl.clear();
      _lastLoadedKey = null;
      setState(() {
        _selectedRevOptionId = null;
        _selectedRevOptionType = null;
      });
      ref.invalidate(coCashbookDataProvider(_currentKey));
      ref.invalidate(coDashboardProvider);
      ref.read(globalRefreshSignalProvider.notifier).state++;
    } catch (e) {
      _showBanner(
        'Failed to submit reversal request: ${AppErrorDetails.from(e).message}',
        'danger',
        Icons.error_outline,
      );
    } finally {
      if (mounted) setState(() => _isSubmittingReversal = false);
    }
  }

  void _showBanner(String msg, String severity, IconData icon) {
    setState(() {
      _statusBannerText = msg;
      _statusBannerSeverity = severity;
      _statusBannerIcon = icon;
    });
  }

  @override
  Widget build(BuildContext context) {
    final tokens = IcareSurfaceTokens.of(context);
    final authState = ref.watch(authControllerProvider);
    final user = authState is AuthStateAuthenticated ? authState.user : null;
    final cashbookAsync = ref.watch(coCashbookDataProvider(_currentKey));

    ref.listen<int>(globalRefreshSignalProvider, (prev, next) {
      if (prev != next) {
        _lastLoadedKey = null;
      }
    });

    final Color bannerFg;
    final Color bannerBg;
    final Color bannerBorder;
    switch (_statusBannerSeverity) {
      case 'danger':
        bannerFg = tokens.dangerText;
        bannerBg = tokens.dangerBg;
        bannerBorder = tokens.dangerBorder;
        break;
      case 'warning':
        bannerFg = tokens.warningText;
        bannerBg = tokens.warningBg;
        bannerBorder = tokens.warningBorder;
        break;
      case 'success':
      default:
        bannerFg = tokens.successText;
        bannerBg = tokens.successBg;
        bannerBorder = tokens.successBorder;
        break;
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Page Title & Subtitle (app.py L10749-10750)
        IcareSectionHeader(
          title: 'Daily Cashbook',
          subtitle: IcareSpacing.isMobile(context) ? null : 'Primary Vault Ledger',
        ),
        const SizedBox(height: 14),

        // Status Notification Banner (if any feedback)
        if (_statusBannerText != null) ...[
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            margin: const EdgeInsets.only(bottom: 16),
            decoration: BoxDecoration(
              color: bannerBg,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: bannerBorder),
            ),
            child: Row(
              children: [
                Icon(_statusBannerIcon, color: bannerFg, size: 18),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    _statusBannerText!,
                    style: TextStyle(
                      color: bannerFg,
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                IconButton(
                  icon: Icon(Icons.close, size: 16, color: bannerFg),
                  onPressed: () => setState(() => _statusBannerText = null),
                  splashRadius: 16,
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(),
                ),
              ],
            ),
          ),
        ],

        // Operational Header Controls (Date & Officer Selector, app.py L10756-10785)
        cashbookAsync.when(
          loading: () => const _LoadingSkeleton(),
          error: (err, _) => _buildErrorCard(AppErrorDetails.from(err).message),
          data: (data) {
            // Check if key changed to pre-populate inputs and sync business date / reversal defaults
            if (_lastLoadedKey != _currentKey) {
              _lastLoadedKey = _currentKey;
              final serverDateStr = (data['date'] ?? '').toString();
              final serverDate = DateTime.tryParse(serverDateStr);
              final revOpts = (data['reversal_options'] as List?)?.cast<Map<String, dynamic>>() ?? [];
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (!mounted) return;
                if (serverDate != null && _userSelectedDate == null &&
                    DateFormat('yyyy-MM-dd').format(_displayDate) != serverDateStr) {
                  setState(() => _displayDate = serverDate);
                }
                _populateEodControllers(data);
                _syncReversalDefaults(revOpts);
              });
            }
            return _buildContent(context, data, user);
          },
        ),
      ],
    );
  }

  Widget _buildContent(BuildContext context, Map<String, dynamic> data, dynamic user) {
    final isOpen = data['is_open'] == true;
    final openReason = (data['open_reason'] ?? 'Working Day').toString();
    final canSelectOfficer = data['can_select_officer'] == true;
    final officers = (data['officers'] as List?)?.cast<Map<String, dynamic>>() ?? [];
    final currentOfficer = (data['officer'] ?? user?.username ?? '').toString();
    final branchName = (data['branch'] ?? user?.branch ?? '').toString();

    final tally = data['tally'] as Map<String, dynamic>?;
    final inflows = (data['inflows'] as Map<String, dynamic>?) ?? {};
    final outflows = (data['outflows'] as Map<String, dynamic>?) ?? {};

    final totalInflows = (data['total_inflows'] ?? 0.0) as num;
    final totalOutflows = (data['total_outflows'] ?? 0.0) as num;
    final closingBalance = (data['closing_balance'] ?? 0.0) as num;
    final openingBalance = (inflows['opening_balance'] ?? 0.0) as num;

    final reversalOptions = (data['reversal_options'] as List?)?.cast<Map<String, dynamic>>() ?? [];
    final submittedReversals = (data['submitted_reversals'] as List?)?.cast<Map<String, dynamic>>() ?? [];
    final expenseRequests = (data['expense_requests'] as List?)?.cast<Map<String, dynamic>>() ?? [];
    final bankDeposits = (data['bank_deposits'] as List?)?.cast<Map<String, dynamic>>() ?? [];
    final roleStr = (user?.role ?? '').toString();
    final isBmAuthority = {'BM', 'Branch Manager', 'Admin', 'Super Admin', 'Accountant'}.contains(roleStr);
    final canEditOpeningBalance = IcareRoleUtils.isAm(roleStr) || IcareRoleUtils.isAdmin(roleStr);

    final isCompactLayout = MediaQuery.of(context).size.width < IcareSpacing.breakpointTablet;
    final isMobilePhone = IcareSpacing.isMobile(context);
    final tokens = IcareSurfaceTokens.of(context);
    final notPaidCnt = (tally?['not_paid_count'] ?? 0) as int;

    final controlsBar = _buildControlsBar(
      context: context,
      isMobile: isCompactLayout,
      canSelectOfficer: canSelectOfficer,
      officers: officers,
      currentOfficer: currentOfficer,
      branchName: branchName,
    );

    if (isCompactLayout) {
      Widget mobileTabContent;
      switch (_mobileCashbookTab) {
        case 0:
          mobileTabContent = Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (isMobilePhone) ...[
                Row(
                  children: [
                    Expanded(
                      child: IcareMetricCard(
                        label: 'Opening',
                        value: CurrencyFormatter.formatNaira(openingBalance),
                        icon: Icons.lock_clock_outlined,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: IcareMetricCard(
                        label: 'Inflows',
                        value: CurrencyFormatter.formatNaira(totalInflows),
                        icon: Icons.arrow_downward_rounded,
                        statusTextColor: tokens.successText,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: IcareMetricCard(
                        label: 'Outflows',
                        value: CurrencyFormatter.formatNaira(totalOutflows),
                        icon: Icons.arrow_upward_rounded,
                        statusTextColor: tokens.dangerText,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: IcareMetricCard(
                        label: 'Closing',
                        value: CurrencyFormatter.formatNaira(closingBalance),
                        icon: Icons.account_balance_wallet_outlined,
                        isFullEmerald: true,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: SizedBox(
                        height: 44,
                        child: ElevatedButton.icon(
                          onPressed: () => setState(() => _mobileCashbookTab = 1),
                          icon: const Icon(Icons.account_balance_outlined, size: 16),
                          label: const Text(
                            'Record Deposit',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
                          ),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: tokens.brandPrimaryDark,
                            foregroundColor: Colors.white,
                            padding: const EdgeInsets.symmetric(horizontal: 10),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                            elevation: 0,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: SizedBox(
                        height: 44,
                        child: OutlinedButton.icon(
                          onPressed: () => setState(() => _mobileCashbookTab = 1),
                          icon: Icon(Icons.receipt_long_outlined, size: 16, color: tokens.warningText),
                          label: Text(
                            'Request Expense',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: tokens.warningText),
                          ),
                          style: OutlinedButton.styleFrom(
                            side: BorderSide(color: tokens.warningBorder),
                            backgroundColor: tokens.warningBg,
                            padding: const EdgeInsets.symmetric(horizontal: 10),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
              ] else ...[
                CoCashbookAnalyticsSection(
                  openingBalance: openingBalance.toDouble(),
                  totalInflows: totalInflows.toDouble(),
                  totalOutflows: totalOutflows.toDouble(),
                  closingBalance: closingBalance.toDouble(),
                  outflows: outflows,
                ),
                const SizedBox(height: 14),
              ],
              _buildMobileTAccountLedger(
                inflows,
                outflows,
                totalInflows,
                totalOutflows,
              ),
            ],
          );
          break;
        case 1:
          mobileTabContent = _buildEodForm(
            isOpen,
            openReason,
            expenseRequests: expenseRequests,
            bankDeposits: bankDeposits,
            isBmAuthority: isBmAuthority,
            canEditOpeningBalance: canEditOpeningBalance,
            isMobile: isMobilePhone,
          );
          break;
        case 2:
          mobileTabContent = tally != null
              ? _buildArrearsTallySection(tally, currentOfficer, isMobile: true)
              : _buildInfoCard('No field tally data available for this date.');
          break;
        case 3:
        default:
          mobileTabContent = _buildCorrectionHub(
            reversalOptions,
            submittedReversals,
            isOpen: isOpen,
            openReason: openReason,
            isMobile: true,
          );
          break;
      }

      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 1. Mobile Controls Bar: Date Picker + Officer Selector
          controlsBar,
          const SizedBox(height: 12),

          // Operational Status Banner if Day is Closed or Suspended (app.py L10764-10766)
          if (!isOpen) ...[
            _buildSuspendedBanner(openReason),
            const SizedBox(height: 12),
          ],

          // Executive Hero Card (Primary Vault Custody)
          _buildMobileExecutiveCashbookHero(
            openingBalance: openingBalance,
            totalInflows: totalInflows,
            totalOutflows: totalOutflows,
            closingBalance: closingBalance,
            officerName: currentOfficer,
            branchName: branchName,
          ),
          const SizedBox(height: 14),

          // 3. Tactile 4-Pill Segmented Operational Hub Bar
          _buildMobileCashbookPills(
            selectedTab: _mobileCashbookTab,
            onSelect: (idx) => setState(() => _mobileCashbookTab = idx),
            arrearsCount: notPaidCnt,
            reversalsCount: submittedReversals.length,
          ),
          const SizedBox(height: 14),

          // 4. Active Tab Content
          mobileTabContent,
          const SizedBox(height: 28),
        ],
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // 1. Controls Bar: Date Picker + Officer Selector
        controlsBar,
        const SizedBox(height: 14),

        // Operational Status Banner if Day is Closed or Suspended (app.py L10764-10766)
        if (!isOpen) ...[
          _buildSuspendedBanner(openReason),
          const SizedBox(height: 14),
        ],

        // 1. Summary KPI Metric Cards
        _buildSummaryKpiCards(openingBalance, totalInflows, totalOutflows, closingBalance),
        const SizedBox(height: 16),

        CoCashbookAnalyticsSection(
          openingBalance: openingBalance.toDouble(),
          totalInflows: totalInflows.toDouble(),
          totalOutflows: totalOutflows.toDouble(),
          closingBalance: closingBalance.toDouble(),
          outflows: outflows,
        ),
        const SizedBox(height: 16),

        // 2. Balanced 2-Column T-Account Ledger Display (app.py L11020-11076)
        _buildTAccountLedger(inflows, outflows, totalInflows, totalOutflows),
        const SizedBox(height: 20),

        // 2. Daily Field Collection & Arrears Reconciliation Tally (app.py L11005-11019)
        if (tally != null) ...[
          _buildArrearsTallySection(tally, currentOfficer, isMobile: false),
          const SizedBox(height: 20),
        ],

        // 3. Itemized Bank Deposits & Field Cash Expense Requests
        _buildEodForm(
          isOpen,
          openReason,
          expenseRequests: expenseRequests,
          bankDeposits: bankDeposits,
          isBmAuthority: isBmAuthority,
          canEditOpeningBalance: canEditOpeningBalance,
          isMobile: false,
        ),
        const SizedBox(height: 20),

        // 4. Cashbook Error Correction & Reversal Hub (app.py L11078-11185)
        _buildCorrectionHub(
          reversalOptions,
          submittedReversals,
          isOpen: isOpen,
          openReason: openReason,
          isMobile: false,
        ),
        const SizedBox(height: 32),
      ],
    );
  }

  // ==========================================
  // SHARED HEADER CONTROLS & BANNERS
  // ==========================================
  Widget _buildControlsBar({
    required BuildContext context,
    required bool isMobile,
    required bool canSelectOfficer,
    required List<Map<String, dynamic>> officers,
    required String currentOfficer,
    required String branchName,
  }) {
    final tokens = IcareSurfaceTokens.of(context);
    final dateCol = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Select Date',
          style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: tokens.textSecondary),
        ),
        const SizedBox(height: 6),
        InkWell(
          onTap: () async {
            final picked = await showDatePicker(
              context: context,
              initialDate: _selectedDate,
              firstDate: DateTime(2020),
              lastDate: DateTime(2030),
            );
            if (picked != null) {
              setState(() {
                _userSelectedDate = picked;
                _displayDate = picked;
                _lastLoadedKey = null;
              });
            }
          },
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: tokens.surfaceSubtle,
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: tokens.borderStrong),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                  child: Text(
                    DateFormat('dd MMMM yyyy').format(_selectedDate),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: tokens.textPrimary),
                  ),
                ),
                const SizedBox(width: 6),
                Icon(Icons.calendar_today_outlined, size: 16, color: tokens.textMuted),
              ],
            ),
          ),
        ),
      ],
    );

    final officerCol = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          canSelectOfficer ? 'Select Credit Officer' : 'Assigned Officer',
          style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: tokens.textSecondary),
        ),
        const SizedBox(height: 6),
        if (canSelectOfficer && officers.isNotEmpty) ...[
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            decoration: BoxDecoration(
              color: tokens.surfaceSubtle,
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: tokens.borderStrong),
            ),
            child: DropdownButtonHideUnderline(
              child: DropdownButton<String>(
                isExpanded: true,
                dropdownColor: tokens.surfaceElevated,
                value: officers.any((o) => o['username'] == (_selectedOfficer ?? currentOfficer))
                    ? (_selectedOfficer ?? currentOfficer)
                    : (officers.first['username'] as String),
                icon: Icon(Icons.keyboard_arrow_down, size: 18, color: tokens.textMuted),
                items: officers.map((o) {
                  final u = o['username'] as String;
                  final disp = (o['display'] ?? u).toString();
                  return DropdownMenuItem<String>(
                    value: u,
                    child: Text(
                      disp,
                      style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: tokens.textPrimary),
                    ),
                  );
                }).toList(),
                onChanged: (val) {
                  if (val != null) {
                    setState(() => _selectedOfficer = val);
                  }
                },
              ),
            ),
          ),
        ] else ...[
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: tokens.infoBg,
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: tokens.infoBorder),
            ),
            child: Row(
              children: [
                Icon(Icons.info_outline, size: 15, color: tokens.infoText),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '$currentOfficer • $branchName Branch',
                    style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: tokens.infoText),
                  ),
                ),
              ],
            ),
          ),
        ],
      ],
    );

    final refreshBtn = OutlinedButton.icon(
      onPressed: () {
        _lastLoadedKey = null;
        ref.invalidate(coCashbookDataProvider(_currentKey));
      ref.invalidate(coDashboardProvider);
      ref.read(globalRefreshSignalProvider.notifier).state++;
        ref.invalidate(clientFeesProvider(_currentKey));
      },
      icon: Icon(Icons.refresh, size: 16, color: tokens.textPrimary),
      label: Text(
        'Refresh',
        style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: tokens.textPrimary),
      ),
      style: OutlinedButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        side: BorderSide(color: tokens.borderStrong),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      ),
    );

    return IcareCard(
      padding: EdgeInsets.all(isMobile ? 10 : 14),
      child: isMobile
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Expanded(child: dateCol),
                    const SizedBox(width: 8),
                    Container(
                      height: 42,
                      width: 42,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: tokens.borderStrong),
                      ),
                      child: IconButton(
                        tooltip: 'Refresh',
                        onPressed: () {
                          _lastLoadedKey = null;
                          ref.invalidate(coCashbookDataProvider(_currentKey));
                          ref.invalidate(coDashboardProvider);
                          ref.read(globalRefreshSignalProvider.notifier).state++;
                          ref.invalidate(clientFeesProvider(_currentKey));
                        },
                        icon: Icon(Icons.refresh, size: 18, color: tokens.textPrimary),
                      ),
                    ),
                  ],
                ),
                if (canSelectOfficer && officers.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  officerCol,
                ],
              ],
            )
          : Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Expanded(flex: 1, child: dateCol),
                const SizedBox(width: 16),
                Expanded(flex: 2, child: officerCol),
                const SizedBox(width: 12),
                refreshBtn,
              ],
            ),
    );
  }

  Widget _buildSuspendedBanner(String openReason) {
    final tokens = IcareSurfaceTokens.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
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
              'Operations Suspended ($openReason) — Read-Only mode.',
              style: TextStyle(fontSize: 13, color: tokens.warningText, fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildInfoCard(String message) {
    final tokens = IcareSurfaceTokens.of(context);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: tokens.surfaceSubtle,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: tokens.borderSubtle),
      ),
      child: Row(
        children: [
          Icon(Icons.info_outline, size: 16, color: tokens.textMuted),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              style: TextStyle(fontSize: 12.5, color: tokens.textMuted, fontStyle: FontStyle.italic),
            ),
          ),
        ],
      ),
    );
  }

  // ==========================================
  // MOBILE EXECUTIVE CASHBOOK HERO & TABS
  // ==========================================

  Widget _buildMobileExecutiveCashbookHero({
    required num openingBalance,
    required num totalInflows,
    required num totalOutflows,
    required num closingBalance,
    required String officerName,
    required String branchName,
  }) {
    final tokens = IcareSurfaceTokens.of(context);
    final isReconciled = closingBalance.abs() < 0.01;
    final isPositive = closingBalance > 0;

    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: tokens.heroGradientColors,
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: tokens.heroBorderColor),
        boxShadow: [
          BoxShadow(
            color: tokens.heroShadowColor,
            blurRadius: 12,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Stack(
        children: [
          // Ambient decorative circles
          Positioned(
            right: -18,
            bottom: -18,
            child: Container(
              width: 84,
              height: 84,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: Colors.white.withValues(alpha: 0.04),
              ),
            ),
          ),
          Positioned(
            left: -12,
            top: -12,
            child: Container(
              width: 56,
              height: 56,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: tokens.heroAccent.withValues(alpha: 0.09),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Top row: Primary vault badge + Reconciliation status badge
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Expanded(
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            width: 6.5,
                            height: 6.5,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: tokens.heroAccent,
                            ),
                          ),
                          const SizedBox(width: 6),
                          Flexible(
                            child: Text(
                              'PRIMARY VAULT CASH',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.w700,
                                color: tokens.heroLabelMuted,
                                letterSpacing: 0.6,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2.5),
                      decoration: BoxDecoration(
                        color: isReconciled
                            ? const Color(0x2610B981)
                            : (isPositive ? const Color(0x2638BDF8) : const Color(0x26F59E0B)),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: isReconciled
                              ? const Color(0x4010B981)
                              : (isPositive ? const Color(0x4038BDF8) : const Color(0x40F59E0B)),
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            isReconciled
                                ? Icons.check_circle_outline
                                : (isPositive ? Icons.account_balance_wallet_outlined : Icons.warning_amber_rounded),
                            size: 11,
                            color: isReconciled
                                ? const Color(0xFFD1FAE5)
                                : (isPositive ? const Color(0xFFBAE6FD) : const Color(0xFFFDE68A)),
                          ),
                          const SizedBox(width: 4),
                          Text(
                            isReconciled ? 'Reconciled (₦0)' : (isPositive ? 'Cash in Hand' : 'Over-Deposited'),
                            style: TextStyle(
                              fontSize: 9.5,
                              fontWeight: FontWeight.w700,
                              color: isReconciled
                                  ? const Color(0xFFD1FAE5)
                                  : (isPositive ? const Color(0xFFBAE6FD) : const Color(0xFFFDE68A)),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),

                // Cash in Custody Hero Number
                Text(
                  'Physical Cash in Custody (Closing)',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w500,
                    color: tokens.heroLabelMuted,
                  ),
                ),
                const SizedBox(height: 1),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text(
                    CurrencyFormatter.formatNaira(closingBalance),
                    style: const TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.w800,
                      color: Colors.white,
                      fontFeatures: [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
                const SizedBox(height: 1),
                Text(
                  '${DateFormat('dd MMM yyyy').format(_selectedDate)} · $officerName ($branchName)',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 10,
                    color: Colors.white.withValues(alpha: 0.85),
                    fontWeight: FontWeight.w500,
                  ),
                ),
                const SizedBox(height: 8),

                // 3-Metric Bottom Bar: Opening, Inflows, Outflows
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: tokens.isDark ? 0.28 : 0.16),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: Colors.white.withValues(alpha: 0.12)),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: _buildHeroMiniMetric(
                          label: 'OPENING',
                          value: CurrencyFormatter.formatNaira(openingBalance),
                          valueColor: const Color(0xFFBAE6FD),
                          labelColor: tokens.heroLabelMuted,
                        ),
                      ),
                      Container(width: 1, height: 22, color: Colors.white.withValues(alpha: 0.16)),
                      Expanded(
                        child: _buildHeroMiniMetric(
                          label: 'INFLOWS',
                          value: CurrencyFormatter.formatNaira(totalInflows),
                          valueColor: const Color(0xFF6EE7B7),
                          labelColor: tokens.heroLabelMuted,
                        ),
                      ),
                      Container(width: 1, height: 22, color: Colors.white.withValues(alpha: 0.16)),
                      Expanded(
                        child: _buildHeroMiniMetric(
                          label: 'OUTFLOWS',
                          value: CurrencyFormatter.formatNaira(totalOutflows),
                          valueColor: const Color(0xFFFCA5A5),
                          labelColor: tokens.heroLabelMuted,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildHeroMiniMetric({
    required String label,
    required String value,
    required Color valueColor,
    Color? labelColor,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Text(
          label,
          style: TextStyle(
            fontSize: 9.0,
            fontWeight: FontWeight.w700,
            color: labelColor ?? const Color(0xFFA7F3D0),
            letterSpacing: 0.45,
          ),
        ),
        const SizedBox(height: 1.5),
        FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            value,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w800,
              color: valueColor,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildMobileCashbookPills({
    required int selectedTab,
    required Function(int) onSelect,
    int? arrearsCount,
    int? reversalsCount,
  }) {
    final tokens = IcareSurfaceTokens.of(context);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: tokens.surfaceSubtle,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: tokens.borderSubtle),
      ),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            _buildCashbookPill(
              tokens: tokens,
              index: 0,
              currentIndex: selectedTab,
              label: 'T-Ledger',
              icon: Icons.account_balance_wallet_outlined,
              onTap: () => onSelect(0),
            ),
            const SizedBox(width: 4),
            _buildCashbookPill(
              tokens: tokens,
              index: 1,
              currentIndex: selectedTab,
              label: 'Deposits & Expenses',
              icon: Icons.account_balance_outlined,
              onTap: () => onSelect(1),
            ),
            const SizedBox(width: 4),
            _buildCashbookPill(
              tokens: tokens,
              index: 2,
              currentIndex: selectedTab,
              label: 'Field Tally',
              icon: Icons.summarize_outlined,
              badgeCount: arrearsCount,
              isAlertBadge: arrearsCount != null && arrearsCount > 0,
              onTap: () => onSelect(2),
            ),
            const SizedBox(width: 4),
            _buildCashbookPill(
              tokens: tokens,
              index: 3,
              currentIndex: selectedTab,
              label: 'Reversals',
              icon: Icons.history_outlined,
              badgeCount: reversalsCount,
              onTap: () => onSelect(3),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCashbookPill({
    required IcareSurfaceTokens tokens,
    required int index,
    required int currentIndex,
    required String label,
    required IconData icon,
    required VoidCallback onTap,
    int? badgeCount,
    bool isAlertBadge = false,
  }) {
    final isSelected = index == currentIndex;

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            color: isSelected ? tokens.surfaceElevated : Colors.transparent,
            borderRadius: BorderRadius.circular(10),
            border: isSelected ? Border.all(color: tokens.borderSubtle) : null,
            boxShadow: isSelected
                ? [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: tokens.isDark ? 0.18 : 0.06),
                      blurRadius: 6,
                      offset: const Offset(0, 2),
                    ),
                  ]
                : null,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                icon,
                size: 16,
                color: isSelected ? tokens.brandPrimary : tokens.textMuted,
              ),
              const SizedBox(width: 6),
              Text(
                label,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: isSelected ? FontWeight.w700 : FontWeight.w500,
                  color: isSelected ? tokens.textPrimary : tokens.textMuted,
                ),
              ),
              if (badgeCount != null && badgeCount > 0) ...[
                const SizedBox(width: 6),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(
                    color: isAlertBadge
                        ? tokens.dangerBg
                        : (isSelected ? tokens.brandSoftBg : tokens.neutralBg),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    '$badgeCount',
                    style: TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w700,
                      color: isAlertBadge
                          ? tokens.dangerText
                          : (isSelected ? tokens.brandSoftText : tokens.textSecondary),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildMobileTAccountLedger(
    Map<String, dynamic> inflows,
    Map<String, dynamic> outflows,
    num totalInflows,
    num totalOutflows,
  ) {
    final tokens = IcareSurfaceTokens.of(context);
    final inflowItems = [
      ('Opening Balance', (inflows['opening_balance'] ?? 0.0) as num),
      ('Savings Deposit', (inflows['savings_deposit'] ?? 0.0) as num),
      ('Credit Rep (Daily)', (inflows['rep_daily'] ?? 0.0) as num),
      ('Credit Rep (120 Days)', (inflows['rep_120_days'] ?? 0.0) as num),
      ('Credit Rep (12 Weeks)', (inflows['rep_12_weeks'] ?? 0.0) as num),
      ('Credit Rep (24 Weeks)', (inflows['rep_24_weeks'] ?? 0.0) as num),
      ('Credit Rep (Monthly)', (inflows['rep_monthly'] ?? 0.0) as num),
      ('Laps Reserve', (inflows['laps_reserve'] ?? 0.0) as num),
      ('Asset Credit Sales', (inflows['asset_credit_sales'] ?? 0.0) as num),
      ('Cash & Carry', (inflows['cash_and_carry'] ?? 0.0) as num),
      ('Daily 11% Markup', (inflows['daily_11_pct'] ?? 0.0) as num),
      ('Daily 20% Markup', (inflows['daily_20_pct'] ?? 0.0) as num),
      ('Weekly 11% Markup', (inflows['weekly_11_pct'] ?? 0.0) as num),
      ('Weekly 20% Markup', (inflows['weekly_20_pct'] ?? 0.0) as num),
      ('Monthly / 20% Markup', (inflows['risk_premium_returns'] ?? 0.0) as num),
      ('Contingency (1%)', (inflows['contingency'] ?? 0.0) as num),
      ('Credit Form / App Fee', (inflows['app_fee'] ?? 0.0) as num),
      ('Credit Form Damage', (inflows['credit_form_damage'] ?? 0.0) as num),
      ('Pass Book', (inflows['passbook'] ?? 0.0) as num),
      ('Bonus', (inflows['bonus'] ?? 0.0) as num),
      ('Bank Withdrawal', (inflows['bank_withdrawal'] ?? 0.0) as num),
    ];

    final outflowItems = [
      ('Active Loan (Daily)', (outflows['active_loan_daily'] ?? 0.0) as num),
      ('Active Loan (120 Days)', (outflows['active_loan_120d'] ?? 0.0) as num),
      ('Active Loan (12 Weeks)', (outflows['active_loan_12w'] ?? 0.0) as num),
      ('Active Loan (24 Weeks)', (outflows['active_loan_24w'] ?? 0.0) as num),
      ('Active Loan (Monthly)', (outflows['active_loan_monthly'] ?? 0.0) as num),
      ('Product / Savings Withdrawal', (outflows['product_withdrawal'] ?? 0.0) as num),
      ('Office Expenses', (outflows['office_expenses'] ?? 0.0) as num),
      ('LAPS Returns / Payouts', (outflows['laps_returns'] ?? 0.0) as num),
      ('Bank Deposit', (outflows['bank_deposit'] ?? 0.0) as num),
    ];

    final isInflow = _mobileLedgerSubTab == 0;
    final activeInflows = inflowItems.where((i) => i.$2 != 0).length;
    final activeOutflows = outflowItems.where((i) => i.$2 != 0).length;
    final currentItems = isInflow ? inflowItems : outflowItems;
    final displayedItems = _mobileShowAllLedgerItems
        ? currentItems
        : currentItems.where((i) => i.$2 != 0).toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Sub-tab switcher: Inflows (Debit) vs Outflows (Credit)
        Container(
          padding: const EdgeInsets.all(4),
          decoration: BoxDecoration(
            color: tokens.surfaceSubtle,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: tokens.borderStrong),
          ),
          child: Row(
            children: [
              Expanded(
                child: InkWell(
                  onTap: () {
                    IcareFluidMotion.selectionHaptic(!IcareFluidMotion.isReduced(context));
                    setState(() => _mobileLedgerSubTab = 0);
                  },
                  borderRadius: BorderRadius.circular(8),
                  child: Container(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    decoration: BoxDecoration(
                      color: isInflow ? tokens.successBg : Colors.transparent,
                      borderRadius: BorderRadius.circular(8),
                      border: isInflow ? Border.all(color: tokens.successBorder) : null,
                    ),
                    child: Column(
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Container(
                              width: 6,
                              height: 6,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: tokens.successDot,
                              ),
                            ),
                            const SizedBox(width: 6),
                            Flexible(
                              child: Text(
                                'Inflows (Debit)',
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: isInflow ? FontWeight.w700 : FontWeight.w500,
                                  color: isInflow ? tokens.successText : tokens.textMuted,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 2),
                        Text(
                          CurrencyFormatter.formatNaira(totalInflows),
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w800,
                            color: isInflow ? tokens.successText : tokens.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: InkWell(
                  onTap: () {
                    IcareFluidMotion.selectionHaptic(!IcareFluidMotion.isReduced(context));
                    setState(() => _mobileLedgerSubTab = 1);
                  },
                  borderRadius: BorderRadius.circular(8),
                  child: Container(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    decoration: BoxDecoration(
                      color: !isInflow ? tokens.dangerBg : Colors.transparent,
                      borderRadius: BorderRadius.circular(8),
                      border: !isInflow ? Border.all(color: tokens.dangerBorder) : null,
                    ),
                    child: Column(
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Container(
                              width: 6,
                              height: 6,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: tokens.dangerDot,
                              ),
                            ),
                            const SizedBox(width: 6),
                            Flexible(
                              child: Text(
                                'Outflows (Credit)',
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: !isInflow ? FontWeight.w700 : FontWeight.w500,
                                  color: !isInflow ? tokens.dangerText : tokens.textMuted,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 2),
                        Text(
                          CurrencyFormatter.formatNaira(totalOutflows),
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w800,
                            color: !isInflow ? tokens.dangerText : tokens.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),

        // Filter toggle row: Active non-zero vs All items
        Wrap(
          spacing: 8,
          runSpacing: 6,
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              isInflow ? 'Inflow Accounts' : 'Outflow Accounts',
              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: tokens.textSecondary),
            ),
            InkWell(
              onTap: () => setState(() => _mobileShowAllLedgerItems = !_mobileShowAllLedgerItems),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: tokens.surfaceSubtle,
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: tokens.borderStrong),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      _mobileShowAllLedgerItems ? Icons.filter_list_off : Icons.filter_list,
                      size: 13,
                      color: tokens.textSecondary,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      _mobileShowAllLedgerItems
                          ? 'Showing All (${currentItems.length})'
                          : 'Active Only (${isInflow ? activeInflows : activeOutflows})',
                      style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: tokens.textSecondary),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),

        // Grouped Inset Ledger Card
        IcareGroupedListCard(
          dividerIndent: 64,
          dividerEndIndent: 14,
          emptyState: IcareCompactEmptyState(
            icon: Icons.receipt_long_outlined,
            title: isInflow ? 'No inflows today' : 'No outflows today',
            action: TextButton(
              onPressed: () => setState(() => _mobileShowAllLedgerItems = true),
              child: const Text(
                'Show all accounts',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
              ),
            ),
          ),
          children: displayedItems.map((entry) {
            final name = entry.$1;
            final amount = entry.$2;
            final isNonZero = amount > 0;
            return IcareGroupedListTile(
              leadingIcon: isInflow
                  ? Icons.south_west_rounded
                  : Icons.north_east_rounded,
              leadingBg: isNonZero
                  ? (isInflow ? tokens.successBg : tokens.dangerBg)
                  : tokens.surfaceHover,
              leadingColor: isNonZero
                  ? (isInflow ? tokens.successText : tokens.dangerText)
                  : tokens.textMuted,
              title: name,
              subtitle: isInflow
                  ? 'Cash inflow · Debit'
                  : 'Cash outflow · Credit',
              trailingAmount: _formatLedgerAmount(amount),
              trailingAmountColor: isNonZero
                  ? (isInflow ? tokens.successText : tokens.dangerText)
                  : tokens.textMuted,
              trailingBadge: isNonZero
                  ? IcareStatusBadge(
                      label: isInflow ? 'Inflow' : 'Outflow',
                      variant: isInflow
                          ? IcareBadgeVariant.success
                          : IcareBadgeVariant.danger,
                      showDot: false,
                    )
                  : null,
            );
          }).toList(),
        ),
      ],
    );
  }

  Widget _buildClientFeesHeaderAndNote(IcareSurfaceTokens tokens, {bool isCompact = false}) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: isCompact ? 8 : 10,
          runSpacing: 8,
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              'Client Fees (Recorded in Single Collection)',
              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: tokens.textSecondary),
            ),
            ElevatedButton.icon(
              onPressed: _routeToSingleClientFeeCollection,
              icon: const Icon(Icons.person_add_alt_1_outlined, size: 14),
              label: Text(
                'Record Client Fee',
                style: TextStyle(fontSize: isCompact ? 11.5 : 12, fontWeight: FontWeight.w700),
              ),
              style: ElevatedButton.styleFrom(
                backgroundColor: tokens.brandPrimaryDark,
                foregroundColor: Colors.white,
                disabledBackgroundColor: tokens.surfaceSubtle,
                disabledForegroundColor: tokens.textMuted,
                padding: EdgeInsets.symmetric(horizontal: isCompact ? 10 : 12, vertical: isCompact ? 6 : 8),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
                elevation: 0,
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            color: tokens.surfaceSubtle,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: tokens.borderSubtle),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.route_outlined, size: 16, color: tokens.brandPrimary),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  IcareSpacing.isMobile(context)
                      ? 'Recorded in Collections · Single Entry'
                      : 'All 5 client fee types (Credit Form / App Fee, Pass Book, Misc Fee, Credit Form Damage, Bonus) are recorded on Daily Collections -> Single Client Quick Entry for full client attribution and audit tracking.',
                  style: TextStyle(fontSize: 11.5, color: tokens.textSecondary, height: 1.35),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  String _formatExpenseStatusLabel(Map<String, dynamic> item) {
    final pre = (item['status_label'] ?? '').toString().trim();
    if (pre.isNotEmpty) return pre;
    switch ((item['status'] ?? '').toString().trim().toUpperCase()) {
      case 'APPROVED':
        return 'Approved & Posted';
      case 'REJECTED':
        return 'Rejected';
      default:
        return 'Pending Branch Manager';
    }
  }

  Widget _buildTreasuryPanelField({
    required IcareSurfaceTokens tokens,
    required String label,
    required TextEditingController controller,
    String? hint,
    bool isNumber = false,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: tokens.textSecondary),
        ),
        const SizedBox(height: 5),
        TextField(
          controller: controller,
          keyboardType: isNumber ? const TextInputType.numberWithOptions(decimal: true) : TextInputType.text,
          style: TextStyle(fontSize: 13.5, fontWeight: isNumber ? FontWeight.w700 : FontWeight.w500, color: tokens.textPrimary),
          decoration: InputDecoration(
            prefixText: isNumber ? '₦ ' : null,
            prefixStyle: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700, color: tokens.textMuted),
            hintText: hint,
            hintStyle: TextStyle(fontSize: 12.5, color: tokens.textMuted),
            filled: true,
            fillColor: tokens.surfaceSubtle,
            contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide(color: tokens.borderSubtle)),
            enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide(color: tokens.borderSubtle)),
            focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide(color: tokens.brandPrimary, width: 1.4)),
          ),
        ),
      ],
    );
  }

  Widget _buildEodForm(
    bool isOpen,
    String openReason, {
    required List<Map<String, dynamic>> expenseRequests,
    required List<Map<String, dynamic>> bankDeposits,
    required bool isBmAuthority,
    bool canEditOpeningBalance = false,
    bool isMobile = false,
  }) {
    final tokens = IcareSurfaceTokens.of(context);
    final bankDepositCard = Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: tokens.surfaceSubtle,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: tokens.successBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.account_balance_outlined, size: 17, color: tokens.successText),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Deposit Unbanked Cash to Bank',
                  style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700, color: tokens.textPrimary),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            isMobile
                ? 'Vault → Bank ledger'
                : 'Reduces physical unbanked vault cash and posts directly to the Branch Bank ledger.',
            style: TextStyle(fontSize: 11.5, color: tokens.textMuted),
          ),
          const SizedBox(height: 12),
          Consumer(builder: (context, wRef, _) {
            final catalog = wRef.watch(treasuryCategoriesCatalogProvider).valueOrNull ?? TreasuryCategoriesCatalog.fallback;
            final banks = catalog.bankAccounts.isNotEmpty ? catalog.bankAccounts : TreasuryCategoriesCatalog.fallback.bankAccounts;
            final safeBank = banks.any((b) => b.code == _selectedDepositBankCode) ? _selectedDepositBankCode : banks.first.code;
            return DropdownButtonFormField<String>(
              value: safeBank,
              isExpanded: true,
              dropdownColor: tokens.surfaceElevated,
              decoration: InputDecoration(
                labelText: 'Commercial Bank Account',
                filled: true,
                fillColor: tokens.surface,
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide(color: tokens.borderSubtle)),
                contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              ),
              items: banks.map((b) => DropdownMenuItem(value: b.code, child: Text(b.label, overflow: TextOverflow.ellipsis))).toList(),
              onChanged: (v) {
                if (v != null) {
                  _clearAttemptIdemKey('co_bdep');
                  setState(() => _selectedDepositBankCode = v);
                }
              },
            );
          }),
          const SizedBox(height: 10),
          _buildTreasuryPanelField(
            tokens: tokens,
            label: 'Deposit Amount',
            controller: _depositAmtCtrl,
            hint: 'e.g., 8000',
            isNumber: true,
          ),
          const SizedBox(height: 10),
          _buildTreasuryPanelField(
            tokens: tokens,
            label: 'Deposit Slip / Reference (Optional)',
            controller: _depositRefCtrl,
            hint: 'e.g., SLIP-1042',
          ),
          const SizedBox(height: 10),
          _buildTreasuryPanelField(
            tokens: tokens,
            label: 'Reason / Narration',
            controller: _depositReasonCtrl,
            hint: 'e.g., End of field collection bank deposit',
          ),
          const SizedBox(height: 12),
          SizedBox(
            width: double.infinity,
            height: isMobile ? 46 : 40,
            child: ElevatedButton.icon(
              onPressed: (_isSubmittingDeposit || !isOpen) ? null : () => _handlePostCoBankDeposit(isOpen, openReason),
              icon: _isSubmittingDeposit
                  ? const SizedBox(width: 15, height: 15, child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2))
                  : const Icon(Icons.upload_outlined, size: 17),
              label: Text(
                _isSubmittingDeposit ? 'Recording Deposit...' : 'Record Bank Deposit',
                style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
              ),
              style: ElevatedButton.styleFrom(
                backgroundColor: tokens.brandPrimaryDark,
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
              ),
            ),
          ),
        ],
      ),
    );

    final cashExpenseCard = Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: tokens.surfaceSubtle,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: tokens.warningBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.receipt_long_outlined, size: 17, color: tokens.warningText),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Local Field Cash Expense',
                  style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700, color: tokens.textPrimary),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            isMobile
                ? 'Requires BM approval'
                : 'Submits an itemized request for Branch Manager approval before deducting from Vault Cash.',
            style: TextStyle(fontSize: 11.5, color: tokens.textMuted),
          ),
          const SizedBox(height: 12),
          Consumer(builder: (context, wRef, _) {
            final catalog = wRef.watch(treasuryCategoriesCatalogProvider).valueOrNull ?? TreasuryCategoriesCatalog.fallback;
            final vaultItems = catalog.itemsForChannel('VAULT', nonSalaryOnly: true);
            final safeSub = (vaultItems.any((e) => e.code == _selectedExpenseSubCode)) ? _selectedExpenseSubCode : null;
            return DropdownButtonFormField<String?>(
              value: safeSub,
              isExpanded: true,
              dropdownColor: tokens.surfaceElevated,
              decoration: InputDecoration(
                labelText: 'Expense Category',
                filled: true,
                fillColor: tokens.surface,
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide(color: tokens.borderSubtle)),
                contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              ),
              items: [
                const DropdownMenuItem<String?>(value: null, child: Text('General Office Expense', overflow: TextOverflow.ellipsis)),
                ...vaultItems.map((item) => DropdownMenuItem<String?>(value: item.code, child: Text(item.label, overflow: TextOverflow.ellipsis))),
              ],
              onChanged: (v) {
                _clearAttemptIdemKey('co_cexp');
                setState(() => _selectedExpenseSubCode = v);
              },
            );
          }),
          const SizedBox(height: 10),
          _buildTreasuryPanelField(
            tokens: tokens,
            label: 'Expense Amount',
            controller: _expenseAmtCtrl,
            hint: 'e.g., 2000',
            isNumber: true,
          ),
          const SizedBox(height: 10),
          _buildTreasuryPanelField(
            tokens: tokens,
            label: 'Receipt / Reference (Optional)',
            controller: _expenseRefCtrl,
            hint: 'e.g., TRN-201',
          ),
          const SizedBox(height: 10),
          _buildTreasuryPanelField(
            tokens: tokens,
            label: 'Operational Reason',
            controller: _expenseReasonCtrl,
            hint: 'e.g., Transport to client collection point',
          ),
          const SizedBox(height: 12),
          SizedBox(
            width: double.infinity,
            height: isMobile ? 46 : 40,
            child: ElevatedButton.icon(
              onPressed: (_isSubmittingExpense || !isOpen)
                  ? null
                  : () => _handleSubmitCoCashExpense(isOpen, openReason),
              icon: _isSubmittingExpense
                  ? const SizedBox(width: 15, height: 15, child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2))
                  : const Icon(Icons.send_outlined, size: 16),
              label: Text(
                _isSubmittingExpense ? 'Submitting...' : 'Submit Cash Expense Request',
                style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
              ),
              style: ElevatedButton.styleFrom(
                backgroundColor: tokens.warningDot,
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
              ),
            ),
          ),
        ],
      ),
    );

    return Material(
      color: tokens.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8),
        side: BorderSide(color: tokens.borderSubtle),
      ),
      clipBehavior: Clip.antiAlias,
      child: Theme(
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          initiallyExpanded: true,
          iconColor: tokens.textMuted,
          collapsedIconColor: tokens.textMuted,
          tilePadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 4),
          title: Row(
            children: [
              Icon(Icons.account_balance_outlined, size: 18, color: tokens.textPrimary),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Bank Deposits & Field Cash Expenses',
                  style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w700, color: tokens.textPrimary),
                ),
              ),
            ],
          ),
          subtitle: isMobile
              ? null
              : Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Text(
                    isBmAuthority
                        ? 'Review submitted field cash expenses and posted deposits. Officers initiate cash movements here.'
                        : 'Deposit unbanked field cash or request Branch Manager approval for local cash expenses. End-of-Day Close is completed in Master Cashbook.',
                    style: TextStyle(fontSize: 12, color: tokens.textMuted),
                  ),
                ),
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 0, 18, 18),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Divider(color: tokens.borderSubtle, height: 24),

                  if (isBmAuthority)
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: tokens.infoBg,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: tokens.infoBorder),
                      ),
                      child: Row(
                        children: [
                          Icon(Icons.info_outline, size: 16, color: tokens.infoText),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              'Credit Officer custody only. Approve pending cash expenses in Master Cashbook.',
                              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: tokens.infoText),
                            ),
                          ),
                        ],
                      ),
                    )
                  else
                    LayoutBuilder(
                      builder: (context, constraints) {
                        final isNarrow = IcareSpacing.isMobile(context) || constraints.maxWidth < 720;
                        if (isNarrow) {
                          return Column(
                            children: [
                              bankDepositCard,
                              const SizedBox(height: 12),
                              cashExpenseCard,
                            ],
                          );
                        }
                        return Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(child: bankDepositCard),
                            const SizedBox(width: 14),
                            Expanded(child: cashExpenseCard),
                          ],
                        );
                      },
                    ),

                  if (expenseRequests.isNotEmpty) ...[
                    const SizedBox(height: 18),
                    Text(
                      'Field Cash Expense Approval Status (${expenseRequests.length})',
                      style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: tokens.textPrimary),
                    ),
                    const SizedBox(height: 8),
                    ...expenseRequests.map((req) {
                      final rawSt = (req['status'] ?? '').toString().toUpperCase();
                      final isApproved = rawSt == 'APPROVED';
                      final isRejected = rawSt == 'REJECTED';
                      final pillBg = isApproved ? tokens.successBg : (isRejected ? tokens.dangerBg : tokens.warningBg);
                      final pillFg = isApproved ? tokens.successText : (isRejected ? tokens.dangerText : tokens.warningText);
                      final pillBorder = isApproved ? tokens.successBorder : (isRejected ? tokens.dangerBorder : tokens.warningBorder);
                      return Container(
                        margin: const EdgeInsets.only(bottom: 8),
                        padding: const EdgeInsets.all(11),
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
                                    '${CurrencyFormatter.formatNaira((req['amount'] as num?) ?? 0)} — ${req['reason'] ?? ''}',
                                    style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: tokens.textPrimary),
                                  ),
                                  const SizedBox(height: 3),
                                  Text(
                                    'Date: ${req['posting_date'] ?? _dateStr}${req['sub_account_label'] != null && req['sub_account_label'].toString().isNotEmpty ? " • ${req['sub_account_label']}" : ""}${req['reference'] != null ? " • Ref: ${req['reference']}" : ""}${req['reviewed_by_name'] != null ? " • Reviewed by ${req['reviewed_by_name']}" : ""}',
                                    style: TextStyle(fontSize: 11, color: tokens.textMuted),
                                  ),
                                  if (req['review_notes'] != null && req['review_notes'].toString().trim().isNotEmpty) ...[
                                    const SizedBox(height: 3),
                                    Text('Note: ${req['review_notes']}', style: TextStyle(fontSize: 11.5, color: pillFg, fontStyle: FontStyle.italic)),
                                  ],
                                ],
                              ),
                            ),
                            const SizedBox(width: 8),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                              decoration: BoxDecoration(
                                color: pillBg,
                                borderRadius: BorderRadius.circular(6),
                                border: Border.all(color: pillBorder),
                              ),
                              child: Text(
                                _formatExpenseStatusLabel(req),
                                style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w700, color: pillFg),
                              ),
                            ),
                          ],
                        ),
                      );
                    }),
                  ],

                  if (bankDeposits.isNotEmpty) ...[
                    const SizedBox(height: 16),
                    Text(
                      'Posted Deposits & Approved Expenses Today (${bankDeposits.length})',
                      style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: tokens.textPrimary),
                    ),
                    const SizedBox(height: 8),
                    ...bankDeposits.map((tx) {
                      final isRev = tx['is_reversal'] == true;
                      return Container(
                        margin: const EdgeInsets.only(bottom: 7),
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                        decoration: BoxDecoration(
                          color: isRev ? tokens.dangerBg : tokens.surfaceSubtle,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: isRev ? tokens.dangerBorder : tokens.borderSubtle),
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    (tx['type_label'] ?? tx['transaction_type'] ?? 'Treasury Entry').toString(),
                                    style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: tokens.textPrimary),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    '${tx['remarks'] ?? ''}${tx['reference'] != null ? " • Ref: ${tx['reference']}" : ""}',
                                    style: TextStyle(fontSize: 11, color: tokens.textMuted),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 10),
                            Text(
                              CurrencyFormatter.formatNaira((tx['amount'] as num?) ?? 0),
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w800,
                                color: isRev ? tokens.dangerText : tokens.textPrimary,
                                fontFeatures: const [FontFeature.tabularFigures()],
                              ),
                            ),
                          ],
                        ),
                      );
                    }),
                  ],

                  if (isBmAuthority || canEditOpeningBalance) ...[
                    const SizedBox(height: 18),
                    Divider(color: tokens.borderSubtle),
                    const SizedBox(height: 10),
                    LayoutBuilder(
                      builder: (context, constraints) {
                        final isNarrow = IcareSpacing.isMobile(context);
                        final openingField = _buildNumberField(
                          'Opening Balance (B/F Cash)',
                          _openingCtrl,
                          step: 500,
                          readOnly: !canEditOpeningBalance,
                        );
                        if (!canEditOpeningBalance) {
                          return Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              openingField,
                              const SizedBox(height: 6),
                              Text(
                                isNarrow
                                    ? 'Managed via Cutover Workbench'
                                    : 'Managed by Area Manager or Head Office via the B/F Cutover Workbench.',
                                style: TextStyle(fontSize: 11.5, color: tokens.textMuted),
                              ),
                            ],
                          );
                        }
                        final btn = SizedBox(
                          height: 44,
                          child: OutlinedButton.icon(
                            onPressed: (_isSubmittingEod || !isOpen) ? null : () => _handleSaveEod(isOpen, openReason),
                            icon: _isSubmittingEod
                                ? const SizedBox(width: 15, height: 15, child: CircularProgressIndicator(strokeWidth: 2))
                                : const Icon(Icons.save_outlined, size: 17),
                            label: Text(
                              _isSubmittingEod ? 'Updating...' : 'Update Opening Balance',
                              style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
                            ),
                          ),
                        );
                        if (isNarrow) {
                          return Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              openingField,
                              const SizedBox(height: 10),
                              btn,
                            ],
                          );
                        }
                        return Row(
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: [
                            Expanded(child: openingField),
                            const SizedBox(width: 12),
                            btn,
                          ],
                        );
                      },
                    ),
                  ],

                  const SizedBox(height: 16),
                  _buildClientFeesHeaderAndNote(tokens, isCompact: isMobile),
                  const SizedBox(height: 10),
                  _buildClientFeesList(),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildNumberField(
    String label,
    TextEditingController ctrl, {
    String? help,
    double step = 500.0,
    bool readOnly = false,
  }) {
    final tokens = IcareSurfaceTokens.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: tokens.textSecondary),
              ),
            ),
            if (help != null) ...[
              const SizedBox(width: 4),
              Tooltip(
                message: help,
                child: Icon(Icons.help_outline, size: 13, color: tokens.textMuted),
              ),
            ],
          ],
        ),
        const SizedBox(height: 6),
        Container(
          height: 38,
          decoration: BoxDecoration(
            color: readOnly ? tokens.canvas : tokens.surfaceSubtle,
            borderRadius: BorderRadius.circular(6),
            border: Border.all(color: readOnly ? tokens.borderSubtle : tokens.borderStrong),
          ),
          child: TextField(
            controller: ctrl,
            readOnly: readOnly,
            enabled: !readOnly,
            keyboardType: TextInputType.number,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: readOnly ? tokens.textMuted : tokens.textPrimary,
            ),
            decoration: InputDecoration(
              isDense: true,
              contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
              border: InputBorder.none,
              prefixText: '₦ ',
              prefixStyle: TextStyle(fontSize: 13, fontWeight: FontWeight.w500, color: tokens.textMuted),
              hintText: '0',
              hintStyle: TextStyle(fontSize: 13, color: tokens.textMuted),
            ),
          ),
        ),
      ],
    );
  }

  // ==========================================
  // ARREARS RECONCILIATION TALLY
  // ==========================================
  Widget _buildArrearsTallySection(Map<String, dynamic> tally, String officerName, {bool isMobile = false}) {
    final tokens = IcareSurfaceTokens.of(context);
    final exp = (tally['scheduled_expected'] ?? 0.0) as num;
    final notPaid = (tally['not_paid_amount'] ?? 0.0) as num;
    final notPaidCnt = (tally['not_paid_count'] ?? 0) as int;
    final cashCol = (tally['actual_cash_collected'] ?? 0.0) as num;
    final excess = (tally['excess_amount'] ?? 0.0) as num;
    final bankDep = (tally['bank_deposited'] ?? 0.0) as num;
    final closing = (tally['closing_cash_balance'] ?? 0.0) as num;
    final notPaidList = (tally['not_paid_clients'] as List?)?.cast<Map<String, dynamic>>() ?? [];

    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: tokens.surface,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: tokens.borderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Section Title & Subtitle (app.py L1088-1090)
          Text(
            'Collections & Arrears Reconciliation',
            style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: tokens.textPrimary),
          ),
          const SizedBox(height: 2),
          Text(
            'Field collections vs bank deposits & arrears',
            style: TextStyle(fontSize: 12, color: tokens.textMuted),
          ),
          const SizedBox(height: 14),

          // 4 Tally Metric Cards (app.py L1091-1104)
          LayoutBuilder(
            builder: (context, constraints) {
              final w = constraints.maxWidth;
              if (w < 600) {
                return Column(
                  children: [
                    IntrinsicHeight(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Expanded(
                            child: _buildTallyKpi('Scheduled Inflows', CurrencyFormatter.formatNaira(exp), null, null),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: _buildTallyKpi(
                              'Overdue Arrears',
                              CurrencyFormatter.formatNaira(notPaid),
                              notPaidCnt > 0 ? '$notPaidCnt Not Paid' : '0 Arrears',
                              tokens.dangerText,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 10),
                    IntrinsicHeight(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Expanded(
                            child: _buildTallyKpi(
                              'Physical Cash Collected',
                              CurrencyFormatter.formatNaira(cashCol),
                              excess > 0 ? '+${CurrencyFormatter.formatNaira(excess)} Excess' : null,
                              tokens.successText,
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: _buildTallyKpi('Bank Deposited', CurrencyFormatter.formatNaira(bankDep), null, null),
                          ),
                        ],
                      ),
                    ),
                  ],
                );
              } else if (w < 900) {
                return Column(
                  children: [
                    IntrinsicHeight(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Expanded(
                            child: _buildTallyKpi('Scheduled Inflows', CurrencyFormatter.formatNaira(exp), null, null),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: _buildTallyKpi(
                              'Overdue Arrears',
                              CurrencyFormatter.formatNaira(notPaid),
                              notPaidCnt > 0 ? '$notPaidCnt Not Paid' : '0 Arrears',
                              tokens.dangerText,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),
                    IntrinsicHeight(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Expanded(
                            child: _buildTallyKpi(
                              'Physical Cash Collected',
                              CurrencyFormatter.formatNaira(cashCol),
                              excess > 0 ? '+${CurrencyFormatter.formatNaira(excess)} Excess' : null,
                              tokens.successText,
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: _buildTallyKpi('Bank Deposited', CurrencyFormatter.formatNaira(bankDep), null, null),
                          ),
                        ],
                      ),
                    ),
                  ],
                );
              }
              return IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(
                      child: _buildTallyKpi('Scheduled Inflows', CurrencyFormatter.formatNaira(exp), null, null),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: _buildTallyKpi(
                        'Overdue Arrears',
                        CurrencyFormatter.formatNaira(notPaid),
                        notPaidCnt > 0 ? '$notPaidCnt Not Paid' : '0 Arrears',
                        tokens.dangerText,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: _buildTallyKpi(
                        'Physical Cash Collected',
                        CurrencyFormatter.formatNaira(cashCol),
                        excess > 0 ? '+${CurrencyFormatter.formatNaira(excess)} Excess' : null,
                        tokens.successText,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: _buildTallyKpi('Bank Deposited', CurrencyFormatter.formatNaira(bankDep), null, null),
                    ),
                  ],
                ),
              );
            },
          ),
          const SizedBox(height: 14),

          // Physical Cash Reconciliation Status Banner (app.py L1105-1111)
          if (closing.abs() < 0.01) ...[
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: BoxDecoration(
                color: tokens.successBg,
                borderRadius: BorderRadius.circular(6),
                border: Border.all(color: tokens.successBorder),
              ),
              child: Row(
                children: [
                  Icon(Icons.check_circle_outline, color: tokens.successDot, size: 16),
                  const SizedBox(width: 8),
                  Expanded(
                    child: RichText(
                      text: TextSpan(
                        style: TextStyle(fontSize: 12.5, color: tokens.successText),
                        children: [
                          const TextSpan(text: 'Physical Cash Reconciled: ', style: TextStyle(fontWeight: FontWeight.w700)),
                          const TextSpan(text: 'Balanced (₦0.00). '),
                          TextSpan(text: 'Arrears: ${CurrencyFormatter.formatNaira(notPaid)}.'),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ] else if (closing > 0) ...[
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: BoxDecoration(
                color: tokens.infoBg,
                borderRadius: BorderRadius.circular(6),
                border: Border.all(color: tokens.infoBorder),
              ),
              child: Row(
                children: [
                  Icon(Icons.info_outline, color: tokens.infoText, size: 16),
                  const SizedBox(width: 8),
                  Expanded(
                    child: RichText(
                      text: TextSpan(
                        style: TextStyle(fontSize: 12.5, color: tokens.infoText),
                        children: [
                          const TextSpan(text: 'Cash in Vault: ', style: TextStyle(fontWeight: FontWeight.w700)),
                          TextSpan(text: '${CurrencyFormatter.formatNaira(closing)} remaining. '),
                          TextSpan(text: 'Arrears: ${CurrencyFormatter.formatNaira(notPaid)}.'),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ] else ...[
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: BoxDecoration(
                color: tokens.warningBg,
                borderRadius: BorderRadius.circular(6),
                border: Border.all(color: tokens.warningBorder),
              ),
              child: Row(
                children: [
                  Icon(Icons.warning_amber_rounded, color: tokens.warningDot, size: 18),
                  const SizedBox(width: 8),
                  Expanded(
                    child: RichText(
                      text: TextSpan(
                        style: TextStyle(fontSize: 12.5, color: tokens.warningText),
                        children: [
                          const TextSpan(text: 'Extra Cash Deposited: ', style: TextStyle(fontWeight: FontWeight.w700)),
                          TextSpan(text: 'Surplus deposit of ${CurrencyFormatter.formatNaira(closing.abs())}.'),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],

          // Non-Paying Clients Collapsible Table (app.py L1113-1126)
          if (notPaidList.isNotEmpty) ...[
            const SizedBox(height: 12),
            Material(
              color: tokens.surfaceSubtle,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(6),
                side: BorderSide(color: tokens.borderSubtle),
              ),
              clipBehavior: Clip.antiAlias,
              child: Theme(
                data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
                child: ExpansionTile(
                  initiallyExpanded: isMobile,
                  iconColor: tokens.textMuted,
                  collapsedIconColor: tokens.textMuted,
                  title: Text(
                    'Non-Paying Clients (${notPaidList.length})',
                    style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: tokens.textSecondary),
                  ),
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          ClipRRect(
                            borderRadius: BorderRadius.circular(6),
                            child: CoControlledHorizontalScroll(
                              child: ConstrainedBox(
                                constraints: const BoxConstraints(minWidth: 600),
                                child: Table(
                                  border: TableBorder.all(color: tokens.borderSubtle, width: 1),
                                  columnWidths: const {
                                    0: FlexColumnWidth(2.5),
                                    1: FlexColumnWidth(1.5),
                                    2: FlexColumnWidth(1.8),
                                    3: FlexColumnWidth(1.8),
                                    4: FlexColumnWidth(2.2),
                                  },
                                  children: [
                                    TableRow(
                                      decoration: BoxDecoration(color: tokens.neutralBg),
                                      children: const [
                                        _TableHeaderCell('Client Name'),
                                        _TableHeaderCell('Client Code'),
                                        _TableHeaderCell('Expected'),
                                        _TableHeaderCell('Shortfall'),
                                        _TableHeaderCell('Type'),
                                      ],
                                    ),
                                    ...(isMobile ? notPaidList.take(_mobileNotPaidLimit) : notPaidList).map((c) {
                                      final name = (c['name'] ?? '').toString();
                                      final code = (c['code'] ?? '').toString();
                                      final expVal = (c['expected'] ?? 0.0) as num;
                                      final shortVal = (c['shortfall'] ?? 0.0) as num;
                                      final isPart = c['is_partial'] == true;
                                      return TableRow(
                                        children: [
                                          _TableCell(name, fontWeight: FontWeight.w600),
                                          _TableCell(code),
                                          _TableCell(CurrencyFormatter.formatNaira(expVal)),
                                          _TableCell(CurrencyFormatter.formatNaira(shortVal), textColor: tokens.dangerText, fontWeight: FontWeight.w700),
                                          _TableCell(isPart ? 'Partial Shortfall' : 'NOT PAID (₦0)', textColor: isPart ? tokens.warningText : tokens.dangerText),
                                        ],
                                      );
                                    }),
                                  ],
                                ),
                              ),
                            ),
                          ),
                          if (isMobile && notPaidList.length > 10) ...[
                            const SizedBox(height: 10),
                            Center(
                              child: OutlinedButton(
                                style: OutlinedButton.styleFrom(
                                  side: BorderSide(color: tokens.borderStrong),
                                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
                                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                                ),
                                onPressed: () {
                                  setState(() {
                                    _mobileNotPaidLimit = (_mobileNotPaidLimit == 10) ? notPaidList.length : 10;
                                  });
                                },
                                child: Text(
                                  _mobileNotPaidLimit == 10
                                      ? 'View All ${notPaidList.length} Arrears Records'
                                      : 'Show Top 10 Only',
                                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: tokens.textPrimary),
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildTallyKpi(String label, String value, String? delta, Color? deltaColor) {
    final tokens = IcareSurfaceTokens.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: tokens.surfaceSubtle,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: tokens.borderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: TextStyle(fontSize: 11.5, color: tokens.textMuted, fontWeight: FontWeight.w600)),
          const SizedBox(height: 4),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              value,
              maxLines: 1,
              softWrap: false,
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800, color: tokens.textPrimary),
            ),
          ),
          if (delta != null) ...[
            const SizedBox(height: 2),
            Text(
              delta,
              style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: deltaColor ?? tokens.textMuted),
            ),
          ],
        ],
      ),
    );
  }

  // ==========================================
  // TOP SUMMARY KPI METRIC CARDS
  // ==========================================
  Widget _buildSummaryKpiCards(
    num openingBalance,
    num totalInflows,
    num totalOutflows,
    num closingBalance,
  ) {
    final tokens = IcareSurfaceTokens.of(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final w = constraints.maxWidth;
        final c1 = _buildSummaryKpiCard('Opening Balance', CurrencyFormatter.formatNaira(openingBalance), tokens.infoText);
        final c2 = _buildSummaryKpiCard('Total Inflows', CurrencyFormatter.formatNaira(totalInflows), tokens.successText);
        final c3 = _buildSummaryKpiCard('Total Outflows', CurrencyFormatter.formatNaira(totalOutflows), tokens.dangerText);
        final c4 = _buildClosingCard(closingBalance);

        if (w < 600) {
          return Column(
            children: [
              IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(child: c1),
                    const SizedBox(width: 10),
                    Expanded(child: c2),
                  ],
                ),
              ),
              const SizedBox(height: 10),
              IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(child: c3),
                    const SizedBox(width: 10),
                    Expanded(child: c4),
                  ],
                ),
              ),
            ],
          );
        } else if (w < 900) {
          return Column(
            children: [
              IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(child: c1),
                    const SizedBox(width: 12),
                    Expanded(child: c2),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(child: c3),
                    const SizedBox(width: 12),
                    Expanded(child: c4),
                  ],
                ),
              ),
            ],
          );
        }
        return IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(child: c1),
              const SizedBox(width: 12),
              Expanded(child: c2),
              const SizedBox(width: 12),
              Expanded(child: c3),
              const SizedBox(width: 12),
              Expanded(child: c4),
            ],
          ),
        );
      },
    );
  }

  // ==========================================
  // BALANCED 2-COLUMN T-ACCOUNT LEDGER
  // ==========================================
  Widget _buildTAccountLedger(
    Map<String, dynamic> inflows,
    Map<String, dynamic> outflows,
    num totalInflows,
    num totalOutflows,
  ) {
    final tokens = IcareSurfaceTokens.of(context);
    // 22 Authoritative Inflow Items
    final inflowItems = [
      ('Opening Balance', (inflows['opening_balance'] ?? 0.0) as num),
      ('Savings Deposit', (inflows['savings_deposit'] ?? 0.0) as num),
      ('Credit Rep (Daily)', (inflows['rep_daily'] ?? 0.0) as num),
      ('Credit Rep (120 Days)', (inflows['rep_120_days'] ?? 0.0) as num),
      ('Credit Rep (12 Weeks)', (inflows['rep_12_weeks'] ?? 0.0) as num),
      ('Credit Rep (24 Weeks)', (inflows['rep_24_weeks'] ?? 0.0) as num),
      ('Credit Rep (Monthly)', (inflows['rep_monthly'] ?? 0.0) as num),
      ('Laps Reserve', (inflows['laps_reserve'] ?? 0.0) as num),
      ('Asset Credit Sales', (inflows['asset_credit_sales'] ?? 0.0) as num),
      ('Cash & Carry', (inflows['cash_and_carry'] ?? 0.0) as num),
      ('Daily 11% Markup', (inflows['daily_11_pct'] ?? 0.0) as num),
      ('Daily 20% Markup', (inflows['daily_20_pct'] ?? 0.0) as num),
      ('Weekly 11% Markup', (inflows['weekly_11_pct'] ?? 0.0) as num),
      ('Weekly 20% Markup', (inflows['weekly_20_pct'] ?? 0.0) as num),
      ('Monthly / 20% Markup', (inflows['risk_premium_returns'] ?? 0.0) as num),
      ('Contingency (1%)', (inflows['contingency'] ?? 0.0) as num),
      ('Credit Form / App Fee', (inflows['app_fee'] ?? 0.0) as num),
      ('Credit Form Damage', (inflows['credit_form_damage'] ?? 0.0) as num),
      ('Pass Book', (inflows['passbook'] ?? 0.0) as num),
      ('Bonus', (inflows['bonus'] ?? 0.0) as num),
      ('Bank Withdrawal', (inflows['bank_withdrawal'] ?? 0.0) as num),
    ];

    // 9 Authoritative Outflow Items
    final outflowItems = [
      ('Active Loan (Daily)', (outflows['active_loan_daily'] ?? 0.0) as num),
      ('Active Loan (120 Days)', (outflows['active_loan_120d'] ?? 0.0) as num),
      ('Active Loan (12 Weeks)', (outflows['active_loan_12w'] ?? 0.0) as num),
      ('Active Loan (24 Weeks)', (outflows['active_loan_24w'] ?? 0.0) as num),
      ('Active Loan (Monthly)', (outflows['active_loan_monthly'] ?? 0.0) as num),
      ('Product / Savings Withdrawal', (outflows['product_withdrawal'] ?? 0.0) as num),
      ('Office Expenses', (outflows['office_expenses'] ?? 0.0) as num),
      ('LAPS Returns / Payouts', (outflows['laps_returns'] ?? 0.0) as num),
      ('Bank Deposit', (outflows['bank_deposit'] ?? 0.0) as num),
    ];

    return IcareCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Table Title (app.py L11020)
          const IcareSectionHeader(
            title: 'Daily Cashbook Ledger',
          ),
          const SizedBox(height: 12),

          // Double-Entry Balanced Table
          ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: CoControlledHorizontalScroll(
              child: ConstrainedBox(
                constraints: const BoxConstraints(minWidth: 650),
                child: Table(
                  border: TableBorder.all(color: tokens.borderSubtle, width: 1),
                  columnWidths: const {
                    0: FlexColumnWidth(3),
                    1: FlexColumnWidth(2),
                    2: FlexColumnWidth(3),
                    3: FlexColumnWidth(2),
                  },
                  children: [
                    // Header Row
                    TableRow(
                      decoration: BoxDecoration(color: tokens.surfaceSubtle),
                      children: [
                        _TableHeaderCell('Inflows (Left / Debit)', color: tokens.successText),
                        _TableHeaderCell('Amount (₦)', align: TextAlign.right, color: tokens.successText),
                        _TableHeaderCell('Outflows (Right / Credit)', color: tokens.dangerText),
                        _TableHeaderCell('Amount (₦)', align: TextAlign.right, color: tokens.dangerText),
                      ],
                    ),
                    // 19 Data Rows
                    for (int i = 0; i < inflowItems.length; i++) ...[
                      TableRow(
                        decoration: BoxDecoration(color: i % 2 == 0 ? tokens.surface : tokens.surfaceSubtle),
                        children: [
                          // Inflow item name
                          _TableCell(inflowItems[i].$1, fontWeight: FontWeight.w500),
                          // Inflow item amount
                          _TableCell(
                            _formatLedgerAmount(inflowItems[i].$2),
                            align: TextAlign.right,
                            fontWeight: FontWeight.w700,
                          ),
                          // Outflow item name
                          _TableCell(
                            i < outflowItems.length ? outflowItems[i].$1 : '',
                            fontWeight: FontWeight.w500,
                          ),
                          // Outflow item amount
                          _TableCell(
                            i < outflowItems.length ? _formatLedgerAmount(outflowItems[i].$2) : '',
                            align: TextAlign.right,
                            fontWeight: FontWeight.w700,
                          ),
                        ],
                      ),
                    ],
                    // Totals Footer Row
                    TableRow(
                      decoration: BoxDecoration(color: tokens.neutralBg),
                      children: [
                        _TableCell(
                          'TOTAL INFLOWS (LEFT)',
                          textColor: tokens.successText,
                          fontWeight: FontWeight.w800,
                        ),
                        _TableCell(
                          CurrencyFormatter.formatNaira(totalInflows),
                          align: TextAlign.right,
                          textColor: tokens.successText,
                          fontWeight: FontWeight.w800,
                        ),
                        _TableCell(
                          'TOTAL OUTFLOWS (RIGHT)',
                          textColor: tokens.dangerText,
                          fontWeight: FontWeight.w800,
                        ),
                        _TableCell(
                          CurrencyFormatter.formatNaira(totalOutflows),
                          align: TextAlign.right,
                          textColor: tokens.dangerText,
                          fontWeight: FontWeight.w800,
                        ),
                      ],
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

  String _formatLedgerAmount(num val) {
    if (val == 0) return '₦0';
    return CurrencyFormatter.formatNaira(val);
  }

  Widget _buildSummaryKpiCard(String label, String value, Color color) {
    final tokens = IcareSurfaceTokens.of(context);
    return IcareCard(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      topAccentColor: color,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label.toUpperCase(), style: TextStyle(fontSize: 10.5, color: tokens.textMuted, fontWeight: FontWeight.w700, letterSpacing: 0.4)),
          const SizedBox(height: 4),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              value,
              maxLines: 1,
              softWrap: false,
              style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w800,
                color: color,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildClosingCard(num closing) {
    final tokens = IcareSurfaceTokens.of(context);
    final isPos = closing >= 0;
    final accentCol = isPos ? tokens.successDot : tokens.dangerDot;
    final textCol = isPos ? tokens.successText : tokens.dangerText;

    return IcareCard(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      topAccentColor: accentCol,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'CLOSING BALANCE',
            style: TextStyle(fontSize: 10.5, color: tokens.textMuted, fontWeight: FontWeight.w700, letterSpacing: 0.4),
          ),
          const SizedBox(height: 4),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              CurrencyFormatter.formatNaira(closing),
              maxLines: 1,
              softWrap: false,
              style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w800,
                color: textCol,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ==========================================
  // ERROR CORRECTION & REVERSAL HUB
  // ==========================================
  Widget _buildCorrectionHub(
    List<Map<String, dynamic>> reversalOptions,
    List<Map<String, dynamic>> submittedReversals, {
    required bool isOpen,
    required String openReason,
    bool isMobile = false,
  }) {
    final tokens = IcareSurfaceTokens.of(context);
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: tokens.surface,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: tokens.borderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Header & Caption (app.py L11081-11082)
          Text(
            'Error Corrections & Reversals',
            style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: tokens.textPrimary),
          ),
          const SizedBox(height: 2),
          Text(
            IcareSpacing.isMobile(context)
                ? 'Request BM reversal approval'
                : 'Request BM approval to reverse an erroneous fee, expense, or deposit.',
            style: TextStyle(fontSize: 12, color: tokens.textMuted),
          ),
          const SizedBox(height: 14),

          // Expander: Flag an EOD Fee / Expense / Deposit for Reversal (app.py L11084-11153)
          Material(
            color: tokens.surfaceSubtle,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(6),
              side: BorderSide(color: tokens.borderSubtle),
            ),
            clipBehavior: Clip.antiAlias,
            child: Theme(
              data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
              child: ExpansionTile(
                initiallyExpanded: isMobile,
                iconColor: tokens.textMuted,
                collapsedIconColor: tokens.textMuted,
                title: Text(
                  'Request Transaction Reversal',
                  style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700, color: tokens.textPrimary),
                ),
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        // Info banner (app.py L11085)
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                          decoration: BoxDecoration(
                            color: tokens.infoBg,
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(color: tokens.infoBorder),
                          ),
                          child: Row(
                            children: [
                              Icon(Icons.info_outline, color: tokens.infoText, size: 16),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  'Select a recent EOD transaction to flag for BM approval.',
                                  style: TextStyle(fontSize: 12, color: tokens.infoText),
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 14),

                        if (reversalOptions.isNotEmpty) ...[
                          // Select Transaction Dropdown (app.py L11132)
                          Text(
                            'Select Transaction',
                            style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: tokens.textSecondary),
                          ),
                          const SizedBox(height: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 12),
                            decoration: BoxDecoration(
                              color: tokens.surface,
                              borderRadius: BorderRadius.circular(6),
                              border: Border.all(color: tokens.borderStrong),
                            ),
                            child: DropdownButtonHideUnderline(
                              child: DropdownButton<String>(
                                isExpanded: true,
                                dropdownColor: tokens.surfaceElevated,
                                value: reversalOptions.any((o) => o['record_id'] == _selectedRevOptionId)
                                    ? _selectedRevOptionId
                                    : reversalOptions.first['record_id'] as String,
                                icon: Icon(Icons.keyboard_arrow_down, size: 18, color: tokens.textMuted),
                                items: reversalOptions.map((o) {
                                  final id = o['record_id'] as String;
                                  final label = (o['label'] ?? id).toString();
                                  return DropdownMenuItem<String>(
                                    value: id,
                                    child: Text(
                                      label,
                                      style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: tokens.textPrimary),
                                    ),
                                  );
                                }).toList(),
                                onChanged: !isOpen
                                    ? null
                                    : (val) {
                                        if (val != null) {
                                          final found = reversalOptions.firstWhere((o) => o['record_id'] == val);
                                          _clearAttemptIdemKey('co_rev');
                                          setState(() {
                                            _selectedRevOptionId = val;
                                            _selectedRevOptionType = found['record_type'] as String?;
                                          });
                                        }
                                      },
                              ),
                            ),
                          ),
                          const SizedBox(height: 12),

                          // Reason Text Input (app.py L11134)
                          Text(
                            'Reason for Reversal',
                            style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: tokens.textSecondary),
                          ),
                          const SizedBox(height: 6),
                          Container(
                            decoration: BoxDecoration(
                              color: isOpen ? tokens.surface : tokens.surfaceSubtle,
                              borderRadius: BorderRadius.circular(6),
                              border: Border.all(color: tokens.borderStrong),
                            ),
                            child: TextField(
                              controller: _revReasonCtrl,
                              enabled: isOpen,
                              style: TextStyle(fontSize: 13, color: tokens.textPrimary),
                              decoration: InputDecoration(
                                hintText: 'e.g., Typo in expense amount',
                                hintStyle: TextStyle(fontSize: 12, color: tokens.textMuted),
                                border: InputBorder.none,
                                contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                              ),
                            ),
                          ),
                          const SizedBox(height: 14),

                          // Submit Button (app.py L11135)
                          ElevatedButton.icon(
                            onPressed: (_isSubmittingReversal || !isOpen)
                                ? null
                                : () => _handleReversalRequest(isOpen, openReason),
                            icon: _isSubmittingReversal
                                ? const SizedBox(
                                    width: 14,
                                    height: 14,
                                    child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2),
                                  )
                                : const Icon(Icons.send_outlined, size: 16),
                            label: Text(
                              _isSubmittingReversal ? 'Submitting...' : 'Submit Reversal Request',
                              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
                            ),
                            style: ElevatedButton.styleFrom(
                              backgroundColor: tokens.brandPrimaryDark,
                              foregroundColor: Colors.white,
                              disabledBackgroundColor: tokens.surfaceSubtle,
                              disabledForegroundColor: tokens.textMuted,
                              elevation: 0,
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
                              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
                            ),
                          ),
                        ] else ...[
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 8),
                            child: Text(
                              'No recent EOD transactions available to flag.',
                              style: TextStyle(fontSize: 12.5, color: tokens.textMuted, fontStyle: FontStyle.italic),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 18),

          // Submitted Reversal Requests History (app.py L11156-11182)
          Text(
            'Submitted Requests',
            style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: tokens.textPrimary),
          ),
          const SizedBox(height: 8),

          if (submittedReversals.isEmpty) ...[
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Text(
                'No reversal requests submitted yet.',
                style: TextStyle(fontSize: 12.5, color: tokens.textMuted, fontStyle: FontStyle.italic),
              ),
            ),
          ] else ...[
            ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: CoControlledHorizontalScroll(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minWidth: 700),
                  child: Table(
                    border: TableBorder.all(color: tokens.borderSubtle, width: 1),
                    columnWidths: const {
                      0: FlexColumnWidth(2.2),
                      1: FlexColumnWidth(1.2),
                      2: FlexColumnWidth(1.4),
                      3: FlexColumnWidth(3.5),
                      4: FlexColumnWidth(1.4),
                      5: FlexColumnWidth(1.8),
                    },
                    children: [
                      TableRow(
                        decoration: BoxDecoration(color: tokens.neutralBg),
                        children: const [
                          _TableHeaderCell('Date'),
                          _TableHeaderCell('Type'),
                          _TableHeaderCell('Record Ref'),
                          _TableHeaderCell('Reason'),
                          _TableHeaderCell('Status'),
                          _TableHeaderCell('Approved By'),
                        ],
                      ),
                      ...submittedReversals.map((r) {
                        final date = (r['date'] ?? '').toString();
                        final type = (r['record_type'] ?? '').toString();
                        final refId = (r['record_id'] ?? '').toString();
                        final reason = (r['reason'] ?? '').toString();
                        final status = (r['status'] ?? 'Pending').toString();
                        final approver = (r['approved_by'] ?? '—').toString();
                        return TableRow(
                          children: [
                            _TableCell(date),
                            _TableCell(type, fontWeight: FontWeight.w600),
                            _TableCell(refId),
                            _TableCell(reason),
                            _TableStatusBadgeCell(status),
                            _TableCell(approver),
                          ],
                        );
                      }),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildErrorCard(String error) {
    return CoInlineErrorCard(
      error: error,
      onRetry: () => ref.refresh(coCashbookDataProvider(_currentKey)),
    );
  }
}

// ==========================================
// TABLE HELPER WIDGETS
// ==========================================
class _TableHeaderCell extends StatelessWidget {
  final String text;
  final TextAlign align;
  final Color? color;

  const _TableHeaderCell(this.text, {this.align = TextAlign.left, this.color});

  @override
  Widget build(BuildContext context) {
    final tokens = IcareSurfaceTokens.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
      child: Text(
        text,
        textAlign: align,
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w700,
          color: color ?? tokens.textSecondary,
        ),
      ),
    );
  }
}

class _TableCell extends StatelessWidget {
  final String text;
  final TextAlign align;
  final Color? textColor;
  final FontWeight fontWeight;

  const _TableCell(
    this.text, {
    this.align = TextAlign.left,
    this.textColor,
    this.fontWeight = FontWeight.w400,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = IcareSurfaceTokens.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7.5),
      child: Text(
        text,
        textAlign: align,
        style: TextStyle(
          fontSize: 12,
          color: textColor ?? tokens.textPrimary,
          fontWeight: fontWeight,
        ),
      ),
    );
  }
}

class _TableStatusBadgeCell extends StatelessWidget {
  final String status;

  const _TableStatusBadgeCell(this.status);

  @override
  Widget build(BuildContext context) {
    final tokens = IcareSurfaceTokens.of(context);
    Color bg = tokens.warningBg;
    Color text = tokens.warningText;

    final sLower = status.toLowerCase();
    if (sLower.contains('approved') || sLower.contains('active')) {
      bg = tokens.successBg;
      text = tokens.successText;
    } else if (sLower.contains('reject') || sLower.contains('denied')) {
      bg = tokens.dangerBg;
      text = tokens.dangerText;
    }

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Text(
          status,
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: text),
        ),
      ),
    );
  }
}

class _LoadingSkeleton extends StatelessWidget {
  const _LoadingSkeleton();

  @override
  Widget build(BuildContext context) {
    return const IcareTableSkeleton(rowCount: 8, hasFilterBar: false, padding: EdgeInsets.zero);
  }
}

