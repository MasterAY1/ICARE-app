import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend_flutter/core/auth/auth_controller.dart';
import 'package:frontend_flutter/core/auth/auth_state.dart';
import 'package:frontend_flutter/core/network/api_client.dart';
import 'package:frontend_flutter/core/theme/icare_theme.dart';
import 'package:frontend_flutter/features/bm/data/datasources/master_cashbook_api_service.dart';
import 'package:frontend_flutter/features/bm/data/models/master_cashbook_models.dart';
import 'package:frontend_flutter/features/bm/presentation/master_cashbook_screen.dart';
import 'package:frontend_flutter/features/co/data/datasources/co_api_service.dart';
import 'package:frontend_flutter/features/reports/data/datasources/reports_api_service.dart';
import 'package:frontend_flutter/features/reports/data/models/report_models.dart';
import 'package:frontend_flutter/features/reports/presentation/reports_export_screen.dart';

class _FakeAuthController extends AuthController {
  _FakeAuthController(AuthUser user) : super(ApiClient()) {
    state = AuthStateAuthenticated(user: user, token: 'test-jwt-token');
  }
}

class _FakeReportsApiService extends ReportsApiService {
  _FakeReportsApiService() : super(ApiClient());

  @override
  Future<ReportsMeta> getReportsMeta() async {
    return const ReportsMeta(
      branches: [BranchOption(branchId: 'b-1', name: 'Ogijo')],
      products: ['Monthly Loan'],
      officers: [],
      defaultBranch: 'Ogijo',
      scopeLevel: 'BRANCH',
    );
  }

  @override
  Future<MonthlyParityData> getMonthlyParity({
    String? branchName,
    int? year,
    int? month,
    String? officerName,
    String? productName,
  }) async {
    return const MonthlyParityData(
      year: 2026,
      month: 12,
      monthLabel: 'December 2026',
      branchId: 'b-1',
      branchName: 'Ogijo',
      totalColName: 'Branch Total',
      officers: [],
      rows: [],
      summaryCards: MonthlyParitySummaryCards(
        disbursedPrincipal: 0,
        upfrontFees: 0,
        netActiveCredit: 0,
        openingCredit: 0,
        collections: 0,
        closingCredit: 0,
        openingSavings: 0,
        savingsDeposits: 0,
        savingsWithdrawals: 0,
        closingSavings: 0,
        bankDeposits: 0,
        officeExpenses: 0,
        activeLoans: 0,
        activeSavers: 0,
        glDebits: 0,
        glCredits: 0,
        glDiff: 0,
        isGlBalanced: true,
      ),
    );
  }

  @override
  Future<MonthlyExecutiveStatementsData> getOfficialStatements({
    String? branchName,
    int? year,
    int? month,
    String? officerName,
    String? productName,
  }) async {
    return const MonthlyExecutiveStatementsData(
      branchName: 'Ogijo',
      areaName: 'Area 1',
      monthLabel: 'December 2026',
      year: 2026,
      month: 12,
      trialBalance: OfficialTrialBalanceData(
        rows: [],
        totalDebits: 0,
        totalCredits: 0,
        variance: 0,
        isBalanced: true,
      ),
      receiptsAndPayments: ReceiptsPaymentsData(
        receipts: [],
        payments: [],
        totalReceipts: 0,
        totalPayments: 0,
        variance: 0,
      ),
      depositStatement: DepositStatementData(rows: []),
      creditStatement: CreditStatementData(rows: []),
    );
  }

  @override
  Future<MonthlyReconciliationData> getMonthlyReconciliation({
    String? branchName,
    int? year,
    int? month,
  }) async {
    return const MonthlyReconciliationData(
      banks: [],
      cashInHandBf: 0,
      overdueBf: 0,
      overdueCf: 0,
      salesProfitMarkup: 0,
      salesCashAndCarry: 0,
      fundCashHoAssetReceipt: 0,
      fundCashHoMainReceipt: 0,
      fundCashOtherAreaReceipt: 0,
      fundCashBranchReceipt: 0,
      fundCashHoAssetPayment: 0,
      fundCashHoMainPayment: 0,
      fundCashBranchPayment: 0,
      depositWithdrawal: 0,
      lapseDepositReturn: 0,
      paidToOtherSources: 0,
      receivedFromOtherSources: 0,
      retainedEarnings: 0,
      headOfficeAssetAllocation: 0,
    );
  }

  @override
  Future<MonthlyWorkflowStatusModel> getMonthlyWorkflowStatus({
    String? branchName,
    int? year,
    int? month,
  }) async {
    return const MonthlyWorkflowStatusModel(
      id: 'wf-1',
      branchId: 'b-1',
      areaName: 'Area 1',
      year: 2026,
      month: 12,
      status: 'DRAFT',
      disbursedPrincipal: 0,
      upfrontFees: 0,
      netActiveCredit: 0,
      collections: 0,
      closingCredit: 0,
      closingSavings: 0,
      vaultCashAcct1000: 0,
      bankDepositsAcct1050: 0,
      isGlBalanced: true,
      glVariance: 0,
      bmName: 'Ogijo Manager',
    );
  }

  @override
  Future<Annex1ReportData> getAnnex1Report({
    String? branchName,
    int? year,
    int? month,
  }) async {
    return const Annex1ReportData(
      branchName: 'Ogijo',
      year: 2026,
      month: 12,
      monthLabel: 'December 2026',
      sundryReceipts: [],
      sundryReceiptsGroups: [],
      totalSundryReceipts: 5000.0,
      sundryPaymentsGroups: [
        Annex1CategoryGroup(
          categoryCode: 'PA',
          categoryName: 'Personnel Gross Salary',
          subtotal: 50000.0,
          items: [
            Annex1LineItem(
              code: 'PA2',
              name: 'Branch Manager Salary',
              amount: 50000.0,
            ),
          ],
        ),
        Annex1CategoryGroup(
          categoryCode: 'PB',
          categoryName: 'Office Expenses',
          subtotal: 12000.0,
          items: [
            Annex1LineItem(
              code: 'PB2',
              name: 'Electricity, Gas & Water',
              amount: 12000.0,
            ),
          ],
        ),
      ],
      totalSundryPayments: 62000.0,
    );
  }
}

class _CapturingAdapter implements HttpClientAdapter {
  final List<RequestOptions> requests = [];
  int failCount = 0;

  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    if (failCount > 0) {
      failCount--;
      return ResponseBody.fromString(
        jsonEncode({'detail': 'Temporary outage'}),
        503,
        headers: {
          Headers.contentTypeHeader: ['application/json'],
        },
      );
    }
    return ResponseBody.fromString(
      jsonEncode({'success': true, 'message': 'OK'}),
      200,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
      },
    );
  }
}

void main() {
  test('TreasuryCategoriesCatalog.fallback includes PA1-PA5 and PD4 as BANK-only', () {
    const fallback = TreasuryCategoriesCatalog.fallback;
    final salaryItems = fallback.itemsForChannel('BANK', salaryOnly: true);
    expect(salaryItems.length, 5);
    expect(
      salaryItems.map((e) => e.annexCode).toList(),
      ['PA1', 'PA2', 'PA3', 'PA4', 'PA5'],
    );

    final vaultSalaryItems = fallback.itemsForChannel('VAULT', salaryOnly: true);
    expect(vaultSalaryItems, isEmpty);

    final vaultNonSalary = fallback.itemsForChannel('VAULT', nonSalaryOnly: true);
    expect(vaultNonSalary.any((e) => e.annexCode == 'PD4'), isFalse);

    final bankNonSalary = fallback.itemsForChannel('BANK', nonSalaryOnly: true);
    expect(bankNonSalary.any((e) => e.annexCode == 'PD4'), isTrue);
  });

  test('CoApiService and MasterCashbookApiService send body idempotency_key and X-Idempotency-Key header', () async {
    final adapter = _CapturingAdapter();
    final apiClient = ApiClient(
      baseUrl: 'http://test.local',
      adapter: adapter,
      isWebOverride: false,
    );

    final coApi = CoApiService(apiClient);
    await coApi.postBankDeposit(
      amount: 5000,
      reason: 'Cash sweep',
      idempotencyKey: 'co-dep-1',
    );
    expect(adapter.requests.last.data['idempotency_key'], 'co-dep-1');
    expect(adapter.requests.last.headers['X-Idempotency-Key'], 'co-dep-1');

    final bmApi = MasterCashbookApiService(apiClient);
    await bmApi.postBankFundingIn(
      date: '2026-12-29',
      sourceType: 'HO_TRANSFER_IN',
      amount: 100000,
      reason: 'Float',
      idempotencyKey: 'bm-fund-1',
    );
    expect(adapter.requests.last.data['idempotency_key'], 'bm-fund-1');
    expect(adapter.requests.last.headers['X-Idempotency-Key'], 'bm-fund-1');
  });

  testWidgets('BM Master Cashbook shows only Bank Withdrawal and Bank Funding (no Bank Deposit or Cash Expense actions)', (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final bmUser = AuthUser(
      id: 'bm-1',
      username: 'bm_ogijo',
      fullName: 'Ogijo Manager',
      role: 'Branch Manager',
      branch: 'Ogijo',
      branchId: 'b-1',
    );

    final dailyData = MasterCashbookDailyData.fromJson({
      'date': '2026-12-29',
      'branch': 'Ogijo',
      'is_open': true,
      'open_reason': 'Working Day',
      'status': 'Open',
      'can_close_day': true,
      'inflows': <String, dynamic>{},
      'outflows': <String, dynamic>{},
      'total_inflows': 0.0,
      'total_outflows': 0.0,
      'closing_balance': 0.0,
      'bank_balance': 50000.0,
      'pending_reversals': <Map<String, dynamic>>[],
      'treasury_transactions': <Map<String, dynamic>>[],
      'officers': <Map<String, dynamic>>[],
      'pending_co_expenses': <Map<String, dynamic>>[],
      'branch_withdrawal_requests': <Map<String, dynamic>>[],
      'unclosed_previous_dates': <Map<String, dynamic>>[],
    });

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          authControllerProvider.overrideWith((ref) => _FakeAuthController(bmUser)),
          masterDailyCashbookProvider.overrideWith((ref, key) async => dailyData),
          treasuryCategoriesCatalogProvider.overrideWith((ref) async => TreasuryCategoriesCatalog.fallback),
        ],
        child: MaterialApp(
          theme: IcareTheme.lightTheme,
          home: const Scaffold(
            body: SingleChildScrollView(child: MasterCashbookScreen()),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final opsTab = find.text('Treasury & Bank Ops');
    await tester.ensureVisible(opsTab);
    await tester.tap(opsTab);
    await tester.pumpAndSettle();

    expect(find.text('Branch Bank Operations'), findsOneWidget);
    expect(find.text('Request Bank Withdrawal'), findsOneWidget);
    expect(find.text('Bank Funding In'), findsOneWidget);
    expect(find.widgetWithText(ChoiceChip, 'Bank Deposit'), findsNothing);
    expect(find.widgetWithText(ChoiceChip, 'Local Cash Expense'), findsNothing);
  });

  testWidgets('Annex-1 tab renders Staff Salaries KPI and Bank Paid badge', (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final bmUser = AuthUser(
      id: 'bm-1',
      username: 'bm_ogijo',
      fullName: 'Ogijo Manager',
      role: 'Branch Manager',
      branch: 'Ogijo',
      branchId: 'b-1',
    );
    final fakeReportsApi = _FakeReportsApiService();

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          authControllerProvider.overrideWith((ref) => _FakeAuthController(bmUser)),
          reportsApiServiceProvider.overrideWithValue(fakeReportsApi),
          reportsTargetBranchProvider.overrideWith((ref) => 'Ogijo'),
          reportsTargetSubTabProvider.overrideWith((ref) => 3),
        ],
        child: MaterialApp(
          theme: IcareTheme.lightTheme,
          home: const Scaffold(
            body: SingleChildScrollView(
              padding: EdgeInsets.all(16),
              child: ReportsExportScreen(),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Staff Salaries'), findsAtLeastNWidgets(1));
    expect(find.text('Operating Expenses'), findsAtLeastNWidgets(1));
    expect(find.text('Total Annex-1 Paid'), findsAtLeastNWidgets(1));
    expect(find.text('Bank Paid'), findsAtLeastNWidgets(1));
  });
}
