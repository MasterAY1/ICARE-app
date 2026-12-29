import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../../../core/errors/app_error_formatter.dart';
import '../../../../core/theme/icare_motion.dart';
import '../../../../core/theme/icare_spacing.dart';
import '../../../../core/theme/icare_theme_tokens.dart';
import '../../../../core/widgets/icare_card.dart';
import '../../../../core/widgets/icare_sheet_container.dart';
import '../../../../core/widgets/icare_status_badge.dart';
import '../../data/datasources/reports_api_service.dart';
import '../../data/models/report_models.dart';

/// Streamlined Commercial Bank Statement Reconciliation Workspace.
///
/// Compares live Commercial Bank Statement balances against the branch
/// General Ledger bank balance and displays read-only automated GL treasury
/// feeds (Vault Cash, Overdue Balance, Monthly Salaries, Operating Expenses).
class BankReconciliationFormWidget extends ConsumerStatefulWidget {
  final MonthlyReconciliationData initialData;
  final String? branchName;
  final int year;
  final int month;
  final VoidCallback onSaved;
  final bool isReadOnly;
  final bool isBmRole;
  final bool? canEditBankStatement;

  const BankReconciliationFormWidget({
    super.key,
    required this.initialData,
    required this.branchName,
    required this.year,
    required this.month,
    required this.onSaved,
    this.isReadOnly = false,
    this.isBmRole = false,
    this.canEditBankStatement,
  });

  @override
  ConsumerState<BankReconciliationFormWidget> createState() =>
      _BankReconciliationFormWidgetState();
}

class _BankReconciliationFormWidgetState
    extends ConsumerState<BankReconciliationFormWidget> {
  static final _currencyFormat = NumberFormat('#,##0.00', 'en_US');
  String _formatNgn(double value) => '₦${_currencyFormat.format(value)}';

  bool _isSaving = false;
  final Map<String, String> _attemptIdemKeys = {};
  int _attemptSeq = 0;
  late bool _showSecondaryBank;

  // Primary Commercial Bank
  late TextEditingController _b1NameController;
  late TextEditingController _b1AccController;
  late TextEditingController _b1ChgController;
  late TextEditingController _b1IntController;
  late TextEditingController _b1CloseController;

  // Optional Secondary Commercial Bank
  late TextEditingController _b2NameController;
  late TextEditingController _b2AccController;
  late TextEditingController _b2ChgController;
  late TextEditingController _b2IntController;
  late TextEditingController _b2CloseController;

  // External Statement Metadata
  late TextEditingController _statementRefController;
  late TextEditingController _notesController;

  late double _b1OpeningLocked;
  late double _b2OpeningLocked;

  bool get _canEdit => widget.canEditBankStatement ?? !widget.isReadOnly;

  @override
  void initState() {
    super.initState();
    _initControllers();
  }

  void _initControllers() {
    final banks = widget.initialData.banks;
    final b1 = banks.isNotEmpty ? banks[0] : null;
    final b2 = banks.length > 1 ? banks[1] : null;

    _b1OpeningLocked = b1?.openingBalance ?? 0.0;
    _b2OpeningLocked = b2?.openingBalance ?? 0.0;

    _showSecondaryBank = b2 != null &&
        (b2.bankName.trim().isNotEmpty ||
            b2.accountNumber.trim().isNotEmpty ||
            b2.closingBalance.abs() > 0.001 ||
            b2.openingBalance.abs() > 0.001);

    _b1NameController = TextEditingController(text: b1?.bankName ?? '');
    _b1AccController = TextEditingController(text: b1?.accountNumber ?? '');
    _b1ChgController = TextEditingController(
        text: b1 != null && b1.bankCharges > 0
            ? b1.bankCharges.toStringAsFixed(2)
            : '');
    _b1IntController = TextEditingController(
        text: b1 != null && b1.bankInterest > 0
            ? b1.bankInterest.toStringAsFixed(2)
            : '');
    _b1CloseController = TextEditingController(
        text: b1 != null && b1.closingBalance != 0
            ? b1.closingBalance.toStringAsFixed(2)
            : '');

    _b2NameController = TextEditingController(text: b2?.bankName ?? '');
    _b2AccController = TextEditingController(text: b2?.accountNumber ?? '');
    _b2ChgController = TextEditingController(
        text: b2 != null && b2.bankCharges > 0
            ? b2.bankCharges.toStringAsFixed(2)
            : '');
    _b2IntController = TextEditingController(
        text: b2 != null && b2.bankInterest > 0
            ? b2.bankInterest.toStringAsFixed(2)
            : '');
    _b2CloseController = TextEditingController(
        text: b2 != null && b2.closingBalance != 0
            ? b2.closingBalance.toStringAsFixed(2)
            : '');

    _statementRefController =
        TextEditingController(text: widget.initialData.statementReference);
    _notesController =
        TextEditingController(text: widget.initialData.reconciliationNotes);
  }

  @override
  void didUpdateWidget(covariant BankReconciliationFormWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.branchName != widget.branchName ||
        oldWidget.year != widget.year ||
        oldWidget.month != widget.month ||
        oldWidget.initialData != widget.initialData) {
      _disposeControllers();
      _initControllers();
    }
  }

  void _disposeControllers() {
    for (final c in [
      _b1NameController,
      _b1AccController,
      _b1ChgController,
      _b1IntController,
      _b1CloseController,
      _b2NameController,
      _b2AccController,
      _b2ChgController,
      _b2IntController,
      _b2CloseController,
      _statementRefController,
      _notesController,
    ]) {
      c.dispose();
    }
  }

  @override
  void dispose() {
    _disposeControllers();
    super.dispose();
  }

  double _parseNum(TextEditingController c) =>
      double.tryParse(c.text.replaceAll(',', '').trim()) ?? 0.0;

  void _onLiveValueChanged() {
    if (mounted) setState(() {});
  }

  List<BankStatementItem> _collectBankItems() {
    final banks = <BankStatementItem>[];
    if (_b1NameController.text.trim().isNotEmpty ||
        _b1AccController.text.trim().isNotEmpty ||
        _b1OpeningLocked != 0.0 ||
        _parseNum(_b1CloseController) != 0.0 ||
        _parseNum(_b1ChgController) != 0.0 ||
        _parseNum(_b1IntController) != 0.0) {
      banks.add(BankStatementItem(
        bankName: _b1NameController.text.trim().isNotEmpty
            ? _b1NameController.text.trim()
            : 'Primary Commercial Bank',
        accountNumber: _b1AccController.text.trim(),
        openingBalance: _b1OpeningLocked,
        bankCharges: _parseNum(_b1ChgController),
        bankInterest: _parseNum(_b1IntController),
        closingBalance: _parseNum(_b1CloseController),
      ));
    }
    if (_showSecondaryBank &&
        (_b2NameController.text.trim().isNotEmpty ||
            _b2AccController.text.trim().isNotEmpty ||
            _b2OpeningLocked != 0.0 ||
            _parseNum(_b2CloseController) != 0.0 ||
            _parseNum(_b2ChgController) != 0.0 ||
            _parseNum(_b2IntController) != 0.0)) {
      banks.add(BankStatementItem(
        bankName: _b2NameController.text.trim().isNotEmpty
            ? _b2NameController.text.trim()
            : 'Secondary Commercial Bank',
        accountNumber: _b2AccController.text.trim(),
        openingBalance: _b2OpeningLocked,
        bankCharges: _parseNum(_b2ChgController),
        bankInterest: _parseNum(_b2IntController),
        closingBalance: _parseNum(_b2CloseController),
      ));
    }
    return banks;
  }

  Future<void> _showQuickPostBankItemDialog(String entryType) async {
    final isInterest = entryType == 'BANK_INTEREST';
    final amtCtrl = TextEditingController();
    final refCtrl = TextEditingController();
    final reasonCtrl = TextEditingController();
    String selectedBank = '1051';
    final lastDay = DateTime(widget.year, widget.month + 1, 0).day;
    final postDate =
        '${widget.year.toString().padLeft(4, '0')}-${widget.month.toString().padLeft(2, '0')}-${lastDay.toString().padLeft(2, '0')}';

    final formTag = 'bank_rec_item_${entryType}_$postDate';
    String attemptKey = _attemptIdemKeys.putIfAbsent(
      formTag,
      () => '$formTag-${DateTime.now().microsecondsSinceEpoch}-${_attemptSeq++}',
    );
    void resetKey() {
      _attemptIdemKeys.remove(formTag);
      attemptKey = _attemptIdemKeys.putIfAbsent(
        formTag,
        () => '$formTag-${DateTime.now().microsecondsSinceEpoch}-${_attemptSeq++}',
      );
    }

    amtCtrl.addListener(resetKey);
    refCtrl.addListener(resetKey);
    reasonCtrl.addListener(resetKey);

    final confirmed = await showIcareAdaptiveSheet<bool>(
      context: context,
      fitContent: true,
      desktopConstraints: const BoxConstraints(maxWidth: 440, maxHeight: 540),
      builder: (ctx, isDialog) {
        final tokens = IcareSurfaceTokens.of(ctx);
        return StatefulBuilder(
          builder: (ctx, setDlgState) => IcareSheetContainer(
            isDialog: isDialog,
            title: isDialog
                ? (isInterest ? 'Post Bank Interest Earned' : 'Post Bank Charges')
                : (isInterest ? 'Bank Interest' : 'Bank Charges'),
            metaLabel: isDialog ? null : postDate,
            icon: isInterest ? Icons.trending_up_rounded : Icons.receipt_long_outlined,
            onClose: () => Navigator.pop(ctx, false),
            body: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                DropdownButtonFormField<String>(
                  value: selectedBank,
                  isExpanded: true,
                  dropdownColor: tokens.surfaceElevated,
                  decoration: const InputDecoration(
                    labelText: 'Commercial Bank Account',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                  items: const [
                    DropdownMenuItem(value: '1051', child: Text('Primary Commercial Bank')),
                    DropdownMenuItem(value: '1052', child: Text('Secondary Commercial Bank')),
                  ],
                  onChanged: (v) {
                    if (v != null) {
                      resetKey();
                      setDlgState(() => selectedBank = v);
                    }
                  },
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: amtCtrl,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: const InputDecoration(
                    labelText: 'Amount (NGN)',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: refCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Bank Advice / Reference (Optional)',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: reasonCtrl,
                  decoration: InputDecoration(
                    labelText: 'Description / Narration',
                    hintText: isInterest
                        ? (isDialog
                            ? 'e.g. Monthly interest credit from bank statement'
                            : 'Monthly interest credit')
                        : (isDialog
                            ? 'e.g. SMS alerts and account maintenance charge'
                            : 'Bank fee or charge'),
                    border: const OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
              ],
            ),
            secondaryAction: OutlinedButton(
              onPressed: () => Navigator.pop(ctx, false),
              style: IcareSheetContainer.secondaryButtonStyle(tokens, isDialog: isDialog),
              child: const Text('Cancel'),
            ),
            primaryAction: ElevatedButton(
              onPressed: () => Navigator.pop(ctx, true),
              style: IcareSheetContainer.primaryButtonStyle(tokens, isDialog: isDialog),
              child: const Text('Post Entry'),
            ),
          ),
        );
      },
    );

    if (confirmed != true) return;
    final amt = double.tryParse(amtCtrl.text.replaceAll(',', '').trim()) ?? 0.0;
    final reason = reasonCtrl.text.trim();
    if (amt <= 0 || reason.length < 3) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Enter a positive amount and a brief description.'),
            backgroundColor: Color(0xFFDC2626),
          ),
        );
      }
      return;
    }

    setState(() => _isSaving = true);
    try {
      final api = ref.read(reportsApiServiceProvider);
      final res = await api.postBankReconciliationItem(
        branchName: widget.branchName,
        date: postDate,
        entryType: entryType,
        amount: amt,
        idempotencyKey: attemptKey,
        bankAccountCode: selectedBank,
        reason: reason,
        reference: refCtrl.text.trim().isEmpty ? null : refCtrl.text.trim(),
      );
      _attemptIdemKeys.remove(formTag);
      if (mounted) {
        final tokens = IcareSurfaceTokens.of(context);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(res['message']?.toString() ?? 'Bank journal entry posted.'),
            backgroundColor: tokens.brandPrimaryDark,
          ),
        );
      }
      widget.onSaved();
    } catch (e) {
      if (mounted) {
        final msg = e is DioException ? AppErrorDetails.from(e).message : e.toString();
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Failed to post bank entry: $msg'),
            backgroundColor: const Color(0xFFDC2626),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  Future<void> _handleSave() async {
    if (!_canEdit || _isSaving) return;
    setState(() => _isSaving = true);
    try {
      final api = ref.read(reportsApiServiceProvider);
      final banks = _collectBankItems();
      final stmtRef = _statementRefController.text.trim();
      final notes = _notesController.text.trim();

      if (widget.isBmRole) {
        await api.saveMonthlyBankStatement(
          branchName: widget.branchName,
          year: widget.year,
          month: widget.month,
          banks: banks,
          statementReference: stmtRef,
          reconciliationNotes: notes,
        );
      } else {
        final orig = widget.initialData;
        final payload = MonthlyReconciliationData(
          banks: banks,
          cashInHandBf: orig.cashInHandBf,
          overdueBf: orig.overdueBf,
          overdueCf: orig.liveOverdueCf,
          salesProfitMarkup: orig.salesProfitMarkup,
          salesCashAndCarry: orig.salesCashAndCarry,
          fundCashHoAssetReceipt: orig.fundCashHoAssetReceipt,
          fundCashHoMainReceipt: orig.fundCashHoMainReceipt,
          fundCashOtherAreaReceipt: orig.fundCashOtherAreaReceipt,
          fundCashBranchReceipt: orig.fundCashBranchReceipt,
          fundCashHoAssetPayment: orig.fundCashHoAssetPayment,
          fundCashHoMainPayment: orig.fundCashHoMainPayment,
          fundCashBranchPayment: orig.fundCashBranchPayment,
          depositWithdrawal: orig.depositWithdrawal,
          lapseDepositReturn: orig.lapseDepositReturn,
          paidToOtherSources: orig.paidToOtherSources,
          receivedFromOtherSources: orig.receivedFromOtherSources,
          retainedEarnings: orig.retainedEarnings,
          headOfficeAssetAllocation: orig.headOfficeAssetAllocation,
          lapseDepositReserve: orig.lapseDepositReserve,
          disbursedPrincipal: orig.disbursedPrincipal,
          upfrontFees: orig.upfrontFees,
          savingsDeposits: orig.savingsDeposits,
          collections: orig.collections,
          tbSalary: orig.tbSalary,
          tbRent: orig.tbRent,
          tbElectricity: orig.tbElectricity,
          tbStationery: orig.tbStationery,
          tbEntertainment: orig.tbEntertainment,
          tbTelephone: orig.tbTelephone,
          tbRepairOffice: orig.tbRepairOffice,
          tbTransport: orig.tbTransport,
          tbTraining: orig.tbTraining,
          tbOtherExpenses: orig.tbOtherExpenses,
          tbSalesProfit: orig.tbSalesProfit,
          tbDamagesFine: orig.tbDamagesFine,
          tbPassbook: orig.tbPassbook,
          tbScrapsSales: orig.tbScrapsSales,
          tbApplicationFee: orig.tbApplicationFee,
          tbFundHoMain: orig.tbFundHoMain,
          tbFundBranch: orig.tbFundBranch,
          tbFundOtherArea: orig.tbFundOtherArea,
          tbFundInternal: orig.tbFundInternal,
          tbContingency: orig.tbContingency,
          statementReference: stmtRef,
          reconciliationNotes: notes,
        );
        await api.saveMonthlyReconciliation(
          branchName: widget.branchName,
          year: widget.year,
          month: widget.month,
          data: payload,
        );
      }

      if (mounted) {
        final tokens = IcareSurfaceTokens.of(context);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text(
              'Commercial bank statement reconciliation saved.',
              style: TextStyle(fontWeight: FontWeight.w600),
            ),
            backgroundColor: tokens.brandPrimaryDark,
          ),
        );
      }
      widget.onSaved();
    } catch (e) {
      if (mounted) {
        final msg = e is DioException
            ? AppErrorDetails.from(e).message
            : e.toString();
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Failed to save reconciliation: $msg'),
            backgroundColor: const Color(0xFFDC2626),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = IcareSurfaceTokens.of(context);
    final data = widget.initialData;
    final double systemBankBook = data.bookBankBalance;
    final double statementClosingTotal = _parseNum(_b1CloseController) +
        (_showSecondaryBank ? _parseNum(_b2CloseController) : 0.0);
    final double liveVariance = statementClosingTotal - systemBankBook;
    final bool isMatched = liveVariance.abs() < 0.01;
    final periodTitle =
        '${DateFormat.MMMM().format(DateTime(widget.year, widget.month))} ${widget.year}';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // 1. Live System Bank Book vs Statement Variance Banner
        IcareCard(
          padding: const EdgeInsets.all(18),
          topAccentColor: isMatched ? tokens.successDot : tokens.warningDot,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 10,
                runSpacing: 8,
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        IcareSpacing.isMobile(context)
                            ? 'Bank Reconciliation'
                            : 'Commercial Bank Statement Reconciliation — ${widget.branchName ?? 'Branch'}',
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w800,
                          color: tokens.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        IcareSpacing.isMobile(context)
                            ? periodTitle
                            : '$periodTitle  •  Automated treasury balances pulled directly from the General Ledger',
                        style: TextStyle(fontSize: 12, color: tokens.textSecondary),
                      ),
                    ],
                  ),
                  IcareStatusBadge(
                    label: isMatched
                        ? 'Balanced (₦0.00 Variance)'
                        : 'Variance: ${_formatNgn(liveVariance)}',
                    variant: isMatched
                        ? IcareBadgeVariant.success
                        : IcareBadgeVariant.warning,
                    showDot: false,
                  ),
                ],
              ),
              const SizedBox(height: 14),
              LayoutBuilder(
                builder: (context, constraints) {
                  final wide = !IcareSpacing.isMobile(context);
                  final tiles = [
                    _summaryMetric(
                      tokens,
                      'System Bank Ledger',
                      _formatNgn(systemBankBook),
                      'Live General Ledger bank position',
                      tokens.infoText,
                    ),
                    _summaryMetric(
                      tokens,
                      'Bank Statement Closing',
                      _formatNgn(statementClosingTotal),
                      'Sum of entered statement balances',
                      tokens.textPrimary,
                    ),
                    _summaryMetric(
                      tokens,
                      'Reconciliation Variance',
                      _formatNgn(liveVariance),
                      isMatched
                          ? 'Matched to system ledger'
                          : 'Statement minus system bank book',
                      isMatched ? tokens.successText : tokens.dangerText,
                    ),
                  ];
                  if (wide) {
                    return Row(
                      children: [
                        Expanded(child: tiles[0]),
                        const SizedBox(width: 12),
                        Expanded(child: tiles[1]),
                        const SizedBox(width: 12),
                        Expanded(child: tiles[2]),
                      ],
                    );
                  }
                  return Column(
                    children: [
                      tiles[0],
                      const SizedBox(height: 8),
                      tiles[1],
                      const SizedBox(height: 8),
                      tiles[2],
                    ],
                  );
                },
              ),
              if (!_canEdit) ...[
                const SizedBox(height: 12),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: BoxDecoration(
                    color: tokens.surfaceSubtle,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: tokens.borderSubtle),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.lock_outline, size: 15, color: tokens.textMuted),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          IcareSpacing.isMobile(context)
                              ? (widget.isBmRole ? 'Submitted · Read-only' : 'Read-only view')
                              : (widget.isBmRole
                                  ? 'This monthly return is currently submitted or locked. Return to draft for commercial bank statement edits.'
                                  : 'Read-only oversight view of branch bank reconciliation.'),
                          style: TextStyle(fontSize: 12, color: tokens.textSecondary),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 16),

        // 2. Automated General Ledger Treasury Strip (Zero Manual Inputs)
        IcareCard(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(Icons.account_balance_outlined, size: 17, color: tokens.brandPrimary),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Automated General Ledger Reference Strip',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w800,
                        color: tokens.textPrimary,
                      ),
                    ),
                  ),
                  const IcareStatusBadge(
                    label: 'Source: General Ledger',
                    variant: IcareBadgeVariant.info,
                    showDot: false,
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 12,
                runSpacing: 10,
                children: [
                  _glChip(tokens, 'Primary Bank Book', _formatNgn(data.bank1BookBalance)),
                  if (data.bank2BookBalance.abs() > 0.001)
                    _glChip(tokens, 'Secondary Bank Book', _formatNgn(data.bank2BookBalance)),
                  _glChip(tokens, 'Vault Cash Balance', _formatNgn(data.bookVaultBalance)),
                  _glChip(tokens, 'Live Overdue Balance', _formatNgn(data.liveOverdueCf)),
                  _glChip(tokens, 'Bank Interest (Month)', _formatNgn(data.ledgerBankInterestMonth)),
                  _glChip(tokens, 'Bank Charges (Month)', _formatNgn(data.ledgerBankChargesMonth)),
                  _glChip(tokens, 'Bank Deposits (Month)', _formatNgn(data.ledgerBankDepositsMonth)),
                  _glChip(tokens, 'Bank Withdrawals (Month)', _formatNgn(data.ledgerBankWithdrawalsMonth)),
                ],
              ),
              if (data.bank2BookBalance.abs() >= 0.01 && !_showSecondaryBank && isMatched) ...[
                const SizedBox(height: 10),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                  decoration: BoxDecoration(
                    color: tokens.infoBg,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.info_outline, size: 15, color: tokens.infoText),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          IcareSpacing.isMobile(context)
                              ? 'Combined primary + secondary banks'
                              : 'Unified bank view: Primary and Secondary bank balances are combined for month-end reconciliation.',
                          softWrap: true,
                          style: TextStyle(fontSize: 11.5, color: tokens.infoText, fontWeight: FontWeight.w500),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              if (_canEdit &&
                  (((_parseNum(_b1ChgController) + (_showSecondaryBank ? _parseNum(_b2ChgController) : 0.0)) -
                              data.ledgerBankChargesMonth)
                          .abs() >=
                      0.01 ||
                      ((_parseNum(_b1IntController) + (_showSecondaryBank ? _parseNum(_b2IntController) : 0.0)) -
                              data.ledgerBankInterestMonth)
                          .abs() >=
                      0.01)) ...[
                const SizedBox(height: 10),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                  decoration: BoxDecoration(
                    color: tokens.warningBg,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: tokens.warningBorder),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(Icons.warning_amber_rounded, size: 16, color: tokens.warningText),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          IcareSpacing.isMobile(context)
                              ? 'Charges/interest differ from ledger'
                              : 'Entered statement bank charges or interest differ from posted ledger entries. Use Post Bank Charges or Post Bank Interest below if not yet recorded.',
                          softWrap: true,
                          style: TextStyle(fontSize: 11.5, color: tokens.warningText, fontWeight: FontWeight.w600),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              if (_canEdit) ...[
                const SizedBox(height: 12),
                Wrap(
                  spacing: 10,
                  runSpacing: 8,
                  children: [
                    OutlinedButton.icon(
                      onPressed: _isSaving ? null : () => _showQuickPostBankItemDialog('BANK_INTEREST'),
                      icon: Icon(Icons.add_circle_outline, size: 16, color: tokens.successText),
                      label: const Text('Post Bank Interest'),
                    ),
                    OutlinedButton.icon(
                      onPressed: _isSaving ? null : () => _showQuickPostBankItemDialog('BANK_CHARGES'),
                      icon: Icon(Icons.remove_circle_outline, size: 16, color: tokens.dangerText),
                      label: const Text('Post Bank Charges'),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 16),

        // 3. External Commercial Bank Statement Entry
        IcareCard(
          padding: const EdgeInsets.all(18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 10,
                runSpacing: 8,
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    'External Commercial Bank Statements',
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w800,
                      color: tokens.textPrimary,
                    ),
                  ),
                  OutlinedButton.icon(
                    onPressed: () {
                      setState(() => _showSecondaryBank = !_showSecondaryBank);
                    },
                    icon: Icon(
                      _showSecondaryBank ? Icons.expand_less : Icons.add,
                      size: 16,
                    ),
                    label: Text(
                      _showSecondaryBank
                          ? 'Hide Secondary Bank Account'
                          : 'Add / Show Secondary Bank Account',
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              _buildBankAccountCard(
                tokens: tokens,
                title: 'Primary Commercial Bank Account',
                nameCtrl: _b1NameController,
                accCtrl: _b1AccController,
                lockedOpening: _b1OpeningLocked,
                chgCtrl: _b1ChgController,
                intCtrl: _b1IntController,
                closeCtrl: _b1CloseController,
              ),
              if (_showSecondaryBank) ...[
                const SizedBox(height: 14),
                _buildBankAccountCard(
                  tokens: tokens,
                  title: 'Secondary Commercial Bank Account (Optional)',
                  nameCtrl: _b2NameController,
                  accCtrl: _b2AccController,
                  lockedOpening: _b2OpeningLocked,
                  chgCtrl: _b2ChgController,
                  intCtrl: _b2IntController,
                  closeCtrl: _b2CloseController,
                ),
              ],
              const SizedBox(height: 16),
              TextField(
                controller: _statementRefController,
                enabled: _canEdit && !_isSaving,
                decoration: const InputDecoration(
                  labelText: 'Bank Statement Reference / Page No.',
                  hintText: 'e.g. FBN-DEC-2026-STMT-01',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _notesController,
                enabled: _canEdit && !_isSaving,
                maxLines: 2,
                decoration: const InputDecoration(
                  labelText: 'Reconciliation Notes / Timing Explanations',
                  hintText: 'Explain unpresented cheques, deposits in transit, or bank charges...',
                  border: OutlineInputBorder(),
                ),
              ),
              if (_canEdit) ...[
                const SizedBox(height: 16),
                Align(
                  alignment: Alignment.centerRight,
                  child: ElevatedButton.icon(
                    onPressed: _isSaving ? null : _handleSave,
                    icon: _isSaving
                        ? const SizedBox(
                            width: 15,
                            height: 15,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          )
                        : const Icon(Icons.save_outlined, size: 17),
                    label: Text(
                      _isSaving ? 'Saving Statement...' : 'Save Bank Reconciliation',
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: tokens.brandPrimaryDark,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 20,
                        vertical: 12,
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }

  Widget _summaryMetric(
    IcareSurfaceTokens tokens,
    String label,
    String value,
    String caption,
    Color valueColor,
  ) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: tokens.surfaceSubtle,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: tokens.borderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
              color: tokens.textSecondary,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            value,
            style: TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.w800,
              color: valueColor,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
          const SizedBox(height: 2),
          Text(
            caption,
            style: TextStyle(fontSize: 11, color: tokens.textMuted),
          ),
        ],
      ),
    );
  }

  Widget _glChip(IcareSurfaceTokens tokens, String label, String value) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: tokens.surfaceSubtle,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: tokens.borderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(label, style: TextStyle(fontSize: 11, color: tokens.textMuted)),
          const SizedBox(height: 2),
          Text(
            value,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w700,
              color: tokens.textPrimary,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBankAccountCard({
    required IcareSurfaceTokens tokens,
    required String title,
    required TextEditingController nameCtrl,
    required TextEditingController accCtrl,
    required double lockedOpening,
    required TextEditingController chgCtrl,
    required TextEditingController intCtrl,
    required TextEditingController closeCtrl,
  }) {
    final numericFmt = FilteringTextInputFormatter.allow(RegExp(r'[\d.,-]'));
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: tokens.surfaceSubtle,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: tokens.borderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: TextStyle(
              fontSize: 13.5,
              fontWeight: FontWeight.w700,
              color: tokens.textPrimary,
            ),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 12,
            runSpacing: 12,
            children: [
              SizedBox(
                width: 240,
                child: TextField(
                  controller: nameCtrl,
                  enabled: _canEdit && !_isSaving,
                  decoration: const InputDecoration(
                    labelText: 'Bank Name',
                    hintText: 'e.g. First Bank, Zenith',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
              ),
              SizedBox(
                width: 200,
                child: TextField(
                  controller: accCtrl,
                  enabled: _canEdit && !_isSaving,
                  decoration: const InputDecoration(
                    labelText: 'Account Number',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
              ),
              SizedBox(
                width: 210,
                child: InputDecorator(
                  decoration: const InputDecoration(
                    labelText: 'Opening Balance (Rollover Locked)',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                  child: Text(
                    _formatNgn(lockedOpening),
                    style: TextStyle(
                      fontWeight: FontWeight.w700,
                      color: tokens.textSecondary,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
              ),
              SizedBox(
                width: 210,
                child: TextField(
                  controller: closeCtrl,
                  enabled: _canEdit && !_isSaving,
                  onChanged: (_) => _onLiveValueChanged(),
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                    signed: true,
                  ),
                  inputFormatters: [numericFmt],
                  decoration: const InputDecoration(
                    labelText: 'Statement Closing Balance (₦)',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
              ),
              SizedBox(
                width: 190,
                child: TextField(
                  controller: chgCtrl,
                  enabled: _canEdit && !_isSaving,
                  keyboardType:
                      const TextInputType.numberWithOptions(decimal: true),
                  inputFormatters: [numericFmt],
                  decoration: const InputDecoration(
                    labelText: 'Bank Charges (₦)',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
              ),
              SizedBox(
                width: 190,
                child: TextField(
                  controller: intCtrl,
                  enabled: _canEdit && !_isSaving,
                  keyboardType:
                      const TextInputType.numberWithOptions(decimal: true),
                  inputFormatters: [numericFmt],
                  decoration: const InputDecoration(
                    labelText: 'Bank Interest Earned (₦)',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
