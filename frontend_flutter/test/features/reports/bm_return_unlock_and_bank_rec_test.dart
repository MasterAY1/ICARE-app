import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:frontend_flutter/core/theme/icare_theme.dart';
import 'package:frontend_flutter/features/reports/data/models/report_models.dart';
import 'package:frontend_flutter/features/reports/presentation/widgets/bank_reconciliation_form_widget.dart';

MonthlyReconciliationData _buildReconData({
  double bank1Closing = 250000.0,
  double bank1Book = 250000.0,
  double bank2Book = 0.0,
  double bank1Charges = 0.0,
  double ledgerCharges = 0.0,
  double bank1Interest = 0.0,
  double ledgerInterest = 0.0,
}) {
  return MonthlyReconciliationData(
    banks: [
      BankStatementItem(
        bankName: 'First Bank',
        accountNumber: '2010203040',
        openingBalance: 100000.0,
        bankCharges: bank1Charges,
        bankInterest: bank1Interest,
        closingBalance: bank1Closing,
      ),
    ],
    cashInHandBf: 0.0,
    overdueBf: 0.0,
    salesProfitMarkup: 0.0,
    salesCashAndCarry: 0.0,
    fundCashHoAssetReceipt: 0.0,
    fundCashHoMainReceipt: 0.0,
    fundCashOtherAreaReceipt: 0.0,
    fundCashBranchReceipt: 0.0,
    fundCashHoAssetPayment: 0.0,
    fundCashHoMainPayment: 0.0,
    fundCashBranchPayment: 0.0,
    depositWithdrawal: 0.0,
    lapseDepositReturn: 0.0,
    paidToOtherSources: 0.0,
    receivedFromOtherSources: 0.0,
    retainedEarnings: 0.0,
    headOfficeAssetAllocation: 0.0,
    lapseDepositReserve: 0.0,
    disbursedPrincipal: 0.0,
    upfrontFees: 0.0,
    savingsDeposits: 0.0,
    collections: 0.0,
    tbSalary: 0.0,
    tbRent: 0.0,
    tbElectricity: 0.0,
    tbStationery: 0.0,
    tbEntertainment: 0.0,
    tbTelephone: 0.0,
    tbRepairOffice: 0.0,
    tbTransport: 0.0,
    tbTraining: 0.0,
    tbOtherExpenses: 0.0,
    tbSalesProfit: 0.0,
    tbDamagesFine: 0.0,
    tbPassbook: 0.0,
    tbScrapsSales: 0.0,
    tbApplicationFee: 0.0,
    tbFundHoMain: 0.0,
    tbFundBranch: 0.0,
    tbFundOtherArea: 0.0,
    tbFundInternal: 0.0,
    tbContingency: 0.0,
    bank1BookBalance: bank1Book,
    bank2BookBalance: bank2Book,
    bookBankBalance: bank1Book + bank2Book,
    bookVaultBalance: 50000.0,
    bankVariance: bank1Closing - (bank1Book + bank2Book),
    ledgerBankChargesMonth: ledgerCharges,
    ledgerBankInterestMonth: ledgerInterest,
  );
}

void main() {
  testWidgets('BM RETURNED_FOR_CORRECTION enables editing, hides Secondary Bank by default, and detects unposted charges', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1024, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: IcareTheme.lightTheme,
          home: Scaffold(
            body: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: BankReconciliationFormWidget(
                initialData: _buildReconData(
                  bank1Closing: 250000.0,
                  bank1Book: 250000.0,
                  bank2Book: 0.0,
                  bank1Charges: 750.0,
                  ledgerCharges: 500.0,
                ),
                branchName: 'Ogijo',
                year: 2026,
                month: 11,
                isReadOnly: false,
                isBmRole: true,
                canEditBankStatement: true,
                onSaved: () {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Save Bank Reconciliation'), findsOneWidget);
    expect(find.text('Post Bank Interest'), findsOneWidget);
    expect(find.text('Post Bank Charges'), findsOneWidget);
    expect(find.text('Secondary Commercial Bank Account (Optional)'), findsNothing);
    expect(find.textContaining('Balanced'), findsOneWidget);
    expect(
      find.textContaining('Entered statement bank charges or interest differ from posted ledger entries'),
      findsOneWidget,
    );

    // Zero internal GL codes leaked into UI copy
    expect(find.textContaining('1050'), findsNothing);
    expect(find.textContaining('1051'), findsNothing);
    expect(find.textContaining('1052'), findsNothing);
    expect(find.textContaining('1000'), findsNothing);
  });

  testWidgets('Unified month-end bank note renders when Secondary Bank has residual balance and statement matches total', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1024, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: IcareTheme.lightTheme,
          home: Scaffold(
            body: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: BankReconciliationFormWidget(
                initialData: _buildReconData(
                  bank1Closing: 400000.0,
                  bank1Book: 250000.0,
                  bank2Book: 150000.0,
                ),
                branchName: 'Kola',
                year: 2026,
                month: 11,
                isReadOnly: true,
                isBmRole: true,
                canEditBankStatement: false,
                onSaved: () {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Save Bank Reconciliation'), findsNothing);
    expect(find.textContaining('Balanced'), findsOneWidget);
    expect(
      find.text('Unified bank view: Primary and Secondary bank balances are combined for month-end reconciliation.'),
      findsOneWidget,
    );
  });
}
