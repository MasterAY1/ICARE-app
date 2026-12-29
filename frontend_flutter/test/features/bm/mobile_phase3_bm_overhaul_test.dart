import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:frontend_flutter/core/auth/auth_controller.dart';
import 'package:frontend_flutter/core/auth/auth_state.dart';
import 'package:frontend_flutter/core/auth/session_storage_base.dart';
import 'package:frontend_flutter/core/network/api_client.dart';
import 'package:frontend_flutter/core/offline/connectivity_service.dart';
import 'package:frontend_flutter/core/offline/offline_database_service.dart';
import 'package:frontend_flutter/core/theme/icare_theme.dart';
import 'package:frontend_flutter/core/theme/theme_controller.dart';
import 'package:frontend_flutter/core/widgets/icare_data_table.dart';
import 'package:frontend_flutter/features/bm/data/datasources/bm_api_service.dart';
import 'package:frontend_flutter/features/bm/data/datasources/branch_stock_api_service.dart';
import 'package:frontend_flutter/features/bm/data/datasources/groups_directory_api_service.dart';
import 'package:frontend_flutter/features/bm/data/datasources/master_cashbook_api_service.dart';
import 'package:frontend_flutter/features/bm/data/models/bm_dashboard_models.dart';
import 'package:frontend_flutter/features/bm/data/models/branch_stock_models.dart';
import 'package:frontend_flutter/features/bm/data/models/groups_directory_models.dart';
import 'package:frontend_flutter/features/bm/data/models/master_cashbook_models.dart';
import 'package:frontend_flutter/features/bm/data/models/user_management_models.dart';
import 'package:frontend_flutter/features/bm/presentation/bm_dashboard_screen.dart';
import 'package:frontend_flutter/features/bm/presentation/branch_stock_screen.dart';
import 'package:frontend_flutter/features/bm/presentation/groups_members_screen.dart';
import 'package:frontend_flutter/features/bm/presentation/master_cashbook_screen.dart';
import 'package:frontend_flutter/features/bm/presentation/providers/user_management_providers.dart';
import 'package:frontend_flutter/features/bm/presentation/user_management_screen.dart';
import 'package:frontend_flutter/features/bm/presentation/widgets/um_governance_tabs.dart';
import 'package:frontend_flutter/features/procurement/data/datasources/procurement_api_service.dart';
import 'package:frontend_flutter/features/reports/data/datasources/reports_api_service.dart';
import 'package:frontend_flutter/features/reports/data/models/report_models.dart';
import 'package:frontend_flutter/features/reports/presentation/reports_export_screen.dart';

class _MemStorage implements SessionStorage {
  Map<String, String>? _stored;
  @override
  Future<void> saveSession(String token, String userJson) async =>
      _stored = {'token': token, 'user': userJson};
  @override
  Future<Map<String, String>?> getSession() async => _stored;
  @override
  Future<void> clearSession() async => _stored = null;
}

class _NoopHttpAdapter implements HttpClientAdapter {
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    return ResponseBody.fromBytes(
      Uint8List.fromList(utf8.encode('{}')),
      200,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

class _QuietConn implements ConnectivityService {
  final _ctrl = StreamController<bool>.broadcast();
  @override
  Stream<bool> get statusStream => _ctrl.stream;
  @override
  bool get isOnline => true;
  @override
  void reportOffline() {}
  @override
  void reportOnline() {}
  @override
  Future<bool> checkActualConnection({bool forceImmediateOffline = false}) async =>
      true;
  @override
  void dispose() => _ctrl.close();
}

class _StaticAuthController extends AuthController {
  _StaticAuthController(
    AuthUser user,
    ApiClient apiClient,
    OfflineDatabaseService db,
  ) : super(apiClient, db, _MemStorage(), false) {
    state = AuthStateAuthenticated(user: user, token: 'test-jwt-token');
  }
}

class _FakeBmApiService extends BmApiService {
  _FakeBmApiService(super.apiClient);
  @override
  Future<BmDashboardDataModel> getBmDashboardData({String? date}) async =>
      _buildDashboardData();
  @override
  Future<List<dynamic>> getPendingClientUpdates({String? branchId}) async => [];
}

class _FakeMasterCashbookApiService extends MasterCashbookApiService {
  _FakeMasterCashbookApiService(super.apiClient);
  @override
  Future<MasterCashbookDailyData> getMasterCashbookDaily({
    String? date,
    String? branch,
  }) async =>
      _buildDailyCashbook();
  @override
  Future<CoAggregationData> getCoAggregation({
    String? date,
    String? officer,
    String? branch,
  }) async =>
      const CoAggregationData(
        date: '2026-11-26',
        branch: 'Ikeja Branch',
        officer: 'co_ada',
        officers: [
          OfficerOptionData(
            username: 'co_ada',
            fullName: 'Ada Obi',
            display: 'Ada Obi (co_ada)',
          ),
        ],
        openingBalance: 0.0,
        inflows: {'12-Week Repayment': 195000.0},
        outflows: {'Loan Disbursement': 100000.0},
        totalInflows: 195000.0,
        totalOutflows: 100000.0,
        closingBalance: 95000.0,
        isOpen: true,
        openReason: 'Working Day',
        canCloseDay: true,
      );
  @override
  Future<MonthlyLedgerData> getMonthlyLedger({
    required int month,
    required int year,
    String? branch,
  }) async =>
      const MonthlyLedgerData(
        month: 11,
        year: 2026,
        branch: 'Ikeja Branch',
        monthOpening: 250000.0,
        totalMonthInflows: 4250000.0,
        totalMonthOutflows: 3120000.0,
        monthClosing: 1380000.0,
        availableBranches: ['Ikeja Branch'],
        rows: [
          MonthlyLedgerRowData(
            date: '2026-11-25',
            openingBalance: 250000.0,
            rep12Weeks: 410000.0,
            savingsDeposit: 95000.0,
            totalInflows: 505000.0,
            disb12w: 200000.0,
            bankDeposit: 120000.0,
            totalOutflows: 320000.0,
            closingBalance: 435000.0,
          ),
        ],
      );
}

class _FakeBranchStockApi extends BranchStockApiService {
  _FakeBranchStockApi(super.apiClient);

  @override
  Future<BranchStockOverviewModel> getOverview({
    String? branchId,
    String? category,
    String? search,
    String? stockFilter,
    bool inStockOnly = false,
  }) async =>
      BranchStockOverviewModel.fromJson({
        'branch_id': 'br-ikeja',
        'branch_name': 'Ikeja Branch',
        'branches': [
          {'branch_id': 'br-ikeja', 'name': 'Ikeja Branch', 'code': 'IKJ'},
        ],
        'all_destination_branches': [
          {'branch_id': 'br-ikeja', 'name': 'Ikeja Branch', 'code': 'IKJ'},
        ],
        'categories': ['PHONES'],
        'permissions': {
          'can_branch_write': true,
          'can_ho_approve': false,
          'can_see_cost': false,
          'is_read_only': false,
        },
        'pending_counts': {
          'incoming_dispatches': 0,
          'pending_transfers_out': 0,
          'open_requisitions': 0,
          'pending_adjustments': 0,
        },
        'summary': {
          'total_catalog_skus': 1,
          'stocked_skus': 1,
          'low_stock_skus': 0,
          'out_of_stock_skus': 0,
          'total_units_on_hand': 10,
          'total_units_reserved': 2,
          'total_units_pending_transfer': 0,
          'total_units_in_transit_out': 0,
          'total_units_available': 8,
          'incoming_in_transit_units': 0,
          'total_inventory_cash_value': 1350000.0,
          'total_inventory_easy_buy_60d_value': 1500000.0,
          'total_inventory_easy_buy_120d_value': 1650000.0,
        },
        'items': [
          {
            'item_id': 'item-phn',
            'sku_code': 'PHN-001',
            'category': 'PHONES',
            'item_name': 'Samsung A06 4/64',
            'cash_and_carry_price': 135000.0,
            'easy_buy_60d_price': 150000.0,
            'easy_buy_120d_price': 165000.0,
            'quantity_on_hand': 10,
            'quantity_reserved': 2,
            'quantity_pending_transfer': 0,
            'quantity_in_transit_out': 0,
            'reorder_level': 4,
            'quantity_available': 8,
            'is_low_stock': false,
            'in_stock': true,
          },
        ],
      });

  @override
  Future<List<StockDispatchModel>> listDispatches({
    String? branchId,
    String? direction,
    String? statusFilter,
  }) async =>
      [];

  @override
  Future<List<StockRequisitionModel>> listRequisitions({
    String? branchId,
    String? statusFilter,
  }) async =>
      [];

  @override
  Future<List<StockAdjustmentRequestModel>> listAdjustments({
    String? branchId,
    String? statusFilter,
  }) async =>
      [];

  @override
  Future<MonthlyStockReportModel> getMonthlyReport({
    String? branchId,
    required int year,
    required int month,
  }) async =>
      MonthlyStockReportModel.fromJson({
        'report_id': null,
        'branch_id': 'br-ikeja',
        'branch_name': 'Ikeja Branch',
        'year': year,
        'month': month,
        'period_label': 'November $year',
        'status': 'DRAFT',
        'opening_units': 0,
        'received_ho_units': 10,
        'received_branch_units': 0,
        'transferred_out_units': 0,
        'sold_asset_loan_units': 2,
        'sold_asset_loan_retail_value': 300000.0,
        'sold_cash_and_carry_units': 1,
        'sold_cash_and_carry_retail_value': 135000.0,
        'write_off_and_loss_units': 0,
        'count_surplus_units': 0,
        'closing_units_on_hand': 7,
        'closing_units_reserved': 0,
        'closing_units_available': 7,
        'closing_retail_value': 945000.0,
        'can_submit': true,
        'can_ho_review': false,
        'lines': [
          {
            'item_id': 'item-phn',
            'sku_code': 'PHN-001',
            'item_name': 'Samsung A06 4/64',
            'category': 'PHONES',
            'opening_units': 0,
            'received_ho_units': 10,
            'received_branch_units': 0,
            'transferred_out_units': 0,
            'sold_asset_loan_units': 2,
            'sold_asset_loan_retail_value': 300000.0,
            'sold_cash_and_carry_units': 1,
            'sold_cash_and_carry_retail_value': 135000.0,
            'write_off_and_loss_units': 0,
            'count_surplus_units': 0,
            'closing_units': 7,
            'closing_retail_value': 945000.0,
          },
        ],
      });

  @override
  Future<List<StockMovementModel>> listMovements({
    String? branchId,
    String? movementType,
    String? saleType,
    String? search,
  }) async =>
      const [
        StockMovementModel(
          movementId: 'mv-1',
          createdAt: '2026-11-26T09:00:00Z',
          branchName: 'Ikeja Branch',
          skuCode: 'PHN-001',
          itemName: 'Samsung A06 4/64',
          movementType: 'DISPATCH_RECEIPT',
          quantityDelta: 10,
          reservedDelta: 0,
          balanceAfter: 10,
          unitCashPrice: 135000.0,
          unitSellingPrice: 135000.0,
          referenceCode: 'DSP-2026-1001',
          performedBy: 'Adebayo T.',
          remarks: 'Received from Head Office',
        ),
      ];
}

class _FakeProcurementApi extends ProcurementApiService {
  _FakeProcurementApi(super.apiClient);
}

class _FakeGroupsDirectoryApi extends GroupsDirectoryApiService {
  _FakeGroupsDirectoryApi(super.apiClient);

  @override
  Future<GroupDirectoryListResponseModel> listGroups({
    String? branchId,
    String? officerId,
    String? meetingDay,
    String? statusFilter,
    String? search,
    int limit = 50,
    int offset = 0,
  }) async =>
      GroupDirectoryListResponseModel.fromJson({
        'items': [
          {
            'group_id': 'grp-1',
            'name': 'Unity Market',
            'group_number': 'G-01',
            'meeting_day': 'Monday',
            'meeting_location': 'Ikeja Hall',
            'branch_id': 'br-ikeja',
            'branch_name': 'Ikeja Branch',
            'officer_id': 'co-1',
            'officer_name': 'Ada Obi',
            'leader_client_id': 'cli-1',
            'leader_name': 'Grace Okafor',
            'leader_linked': true,
            'status': 'Active',
            'member_count': 12,
            'active_loan_count': 8,
            'outstanding_balance': 850000,
            'group_savings_balance': 120000,
          },
        ],
        'total': 1,
        'limit': 25,
        'offset': 0,
        'summary_total_groups': 1,
        'summary_empty_groups': 0,
        'summary_total_members': 12,
        'summary_ungrouped_members': 0,
        'summary_active_loans': 8,
        'summary_outstanding_balance': 850000,
        'summary_group_savings': 120000,
        'available_branches': [
          {'branch_id': 'br-ikeja', 'name': 'Ikeja Branch', 'code': 'IKJ'},
        ],
        'available_officers': [
          {
            'officer_id': 'co-1',
            'username': 'co_ada',
            'full_name': 'Ada Obi',
            'branch_id': 'br-ikeja',
          },
        ],
        'meeting_days': ['Monday'],
        'is_read_only': false,
      });

  @override
  Future<MemberDirectoryListResponseModel> listMembers({
    String? branchId,
    String? groupId,
    String? officerId,
    String? meetingDay,
    String? statusFilter,
    bool overdueOnly = false,
    String? search,
    int limit = 50,
    int offset = 0,
  }) async =>
      MemberDirectoryListResponseModel.fromJson({
        'items': [
          {
            'client_id': 'cli-1',
            'client_code': 'IKJ-001',
            'name': 'Grace Okafor',
            'branch_id': 'br-ikeja',
            'branch_name': 'Ikeja Branch',
            'group_id': 'grp-1',
            'group_name': 'Unity Market',
            'meeting_day': 'Monday',
            'officer_id': 'co-1',
            'officer_name': 'Ada Obi',
            'raw_status': 'On Loan',
            'display_status': 'On Loan',
            'has_pending_loan': false,
            'is_group_leader': true,
            'outstanding_balance': 50000,
            'savings_balance': 12000,
          },
        ],
        'total': 1,
        'limit': 25,
        'offset': 0,
        'ungrouped_count': 0,
        'overdue_count': 0,
        'available_branches': [
          {'branch_id': 'br-ikeja', 'name': 'Ikeja Branch', 'code': 'IKJ'},
        ],
        'available_officers': [
          {
            'officer_id': 'co-1',
            'username': 'co_ada',
            'full_name': 'Ada Obi',
            'branch_id': 'br-ikeja',
          },
        ],
        'available_groups': [
          {
            'group_id': 'grp-1',
            'name': 'Unity Market',
            'group_number': 'G-01',
            'branch_id': 'br-ikeja',
            'officer_id': 'co-1',
            'officer_name': 'Ada Obi',
            'member_count': 1,
          },
        ],
        'is_read_only': false,
      });

  @override
  Future<List<PendingClientProfileRequestModel>> getPendingProfileRequests({
    String? branchId,
  }) async =>
      [];
}

class _FakeReportsApiService extends ReportsApiService {
  _FakeReportsApiService(super.apiClient);

  @override
  Future<ReportsMeta> getReportsMeta() async => const ReportsMeta(
        branches: [BranchOption(branchId: 'br-ikeja', name: 'Ikeja Branch')],
        products: ['Monthly Loan', 'Weekly Loan'],
        officers: [
          OfficerOption(
            userId: 'u-1',
            username: 'co_ada',
            fullName: 'Ada Obi',
            branchId: 'br-ikeja',
            branchName: 'Ikeja Branch',
          ),
        ],
        defaultBranch: 'Ikeja Branch',
        scopeLevel: 'BRANCH',
      );

  @override
  Future<MonthlyParityData> getMonthlyParity({
    String? branchName,
    int? year,
    int? month,
    String? officerName,
    String? productName,
  }) async =>
      const MonthlyParityData(
        year: 2026,
        month: 9,
        monthLabel: 'September 2026',
        branchId: 'br-ikeja',
        branchName: 'Ikeja Branch',
        totalColName: 'Branch Total',
        officers: [
          MonthlyParityOfficer(
            officerId: 'u-1',
            name: 'Ada Obi',
            username: 'co_ada',
            fullName: 'Ada Obi',
          ),
        ],
        rows: [
          MonthlyParityMetricRow(
            metric: 'Active Loans Count',
            values: {'u-1': 24, 'Branch Total': 24},
          ),
        ],
        summaryCards: MonthlyParitySummaryCards(
          disbursedPrincipal: 1800000.0,
          upfrontFees: 90000.0,
          netActiveCredit: 2100000.0,
          openingCredit: 3000000.0,
          collections: 950000.0,
          closingCredit: 4150000.0,
          openingSavings: 800000.0,
          savingsDeposits: 250000.0,
          savingsWithdrawals: 40000.0,
          closingSavings: 1010000.0,
          bankDeposits: 600000.0,
          officeExpenses: 30000.0,
          activeLoans: 24,
          activeSavers: 40,
          glDebits: 5000000.0,
          glCredits: 5000000.0,
          glDiff: 0.0,
          isGlBalanced: true,
        ),
      );

  @override
  Future<MonthlyWorkflowStatusModel> getMonthlyWorkflowStatus({
    String? branchName,
    int? year,
    int? month,
  }) async =>
      const MonthlyWorkflowStatusModel(
        id: 'wf-1',
        branchId: 'br-ikeja',
        areaName: 'Area 1',
        year: 2026,
        month: 9,
        status: 'BM_SUBMITTED',
        disbursedPrincipal: 1800000.0,
        upfrontFees: 90000.0,
        netActiveCredit: 2100000.0,
        collections: 950000.0,
        closingCredit: 4150000.0,
        closingSavings: 1010000.0,
        vaultCashAcct1000: 450000.0,
        bankDepositsAcct1050: 600000.0,
        isGlBalanced: true,
        glVariance: 0.0,
        bmName: 'Adebayo T.',
      );

  @override
  Future<MonthlyExecutiveStatementsData> getOfficialStatements({
    String? branchName,
    int? year,
    int? month,
    String? officerName,
    String? productName,
  }) async =>
      const MonthlyExecutiveStatementsData(
        branchName: 'Ikeja Branch',
        areaName: 'Area 1',
        monthLabel: 'September 2026',
        year: 2026,
        month: 9,
        trialBalance: OfficialTrialBalanceData(
          rows: [
            OfficialTrialBalanceRow(
              section: 'Cash & Bank Balances',
              item: 'Vault Cash',
              debit: 450000.0,
              credit: 0.0,
            ),
          ],
          totalDebits: 450000.0,
          totalCredits: 450000.0,
          variance: 0.0,
          isBalanced: true,
        ),
        receiptsAndPayments: ReceiptsPaymentsData(
          receipts: [
            ReceiptsPaymentsItem(item: 'Loan Collection', amount: 950000.0),
          ],
          payments: [
            ReceiptsPaymentsItem(item: 'Loan Disbursement', amount: 1800000.0),
          ],
          totalReceipts: 950000.0,
          totalPayments: 1800000.0,
          variance: 0.0,
        ),
        depositStatement: DepositStatementData(
          rows: [
            DepositStatementRow(
              programme: 'Monthly Loan',
              memberPrev: 20,
              memberCurr: 5,
              memberTotal: 25,
              depositPrev: 500000.0,
              depositCurr: 150000.0,
              depositTotal: 650000.0,
              withdrawalPrevNo: 1,
              withdrawalPrevAmount: 20000.0,
              withdrawalCurrNo: 0,
              withdrawalCurrAmount: 0.0,
              withdrawalTotalNo: 1,
              withdrawalTotalAmount: 20000.0,
              returnPrevNo: 0,
              returnPrevAmount: 0.0,
              returnCurrNo: 0,
              returnCurrAmount: 0.0,
              returnTotalNo: 0,
              returnTotalAmount: 0.0,
              balanceNo: 25,
              balanceAmount: 630000.0,
            ),
          ],
        ),
        creditStatement: CreditStatementData(
          rows: [
            CreditStatementRow(
              section: '1. Disbursed Principal',
              item: 'Monthly Loan',
              monthly: 20,
              weekly: 10,
              daily: 5,
              total: 35,
            ),
          ],
        ),
      );

  @override
  Future<MonthlyReconciliationData> getMonthlyReconciliation({
    String? branchName,
    int? year,
    int? month,
  }) async =>
      const MonthlyReconciliationData(
        banks: [],
        cashInHandBf: 320000.0,
        overdueBf: 50000.0,
        overdueCf: 40000.0,
        salesProfitMarkup: 100000.0,
        salesCashAndCarry: 0.0,
        fundCashHoAssetReceipt: 0.0,
        fundCashHoMainReceipt: 0.0,
        fundCashOtherAreaReceipt: 0.0,
        fundCashBranchReceipt: 0.0,
        fundCashHoAssetPayment: 0.0,
        fundCashHoMainPayment: 0.0,
        fundCashBranchPayment: 0.0,
        depositWithdrawal: 40000.0,
        lapseDepositReturn: 0.0,
        paidToOtherSources: 0.0,
        receivedFromOtherSources: 0.0,
        retainedEarnings: 0.0,
        headOfficeAssetAllocation: 0.0,
      );

  @override
  Future<Annex1ReportData> getAnnex1Report({
    String? branchName,
    int? year,
    int? month,
  }) async =>
      const Annex1ReportData(
        branchName: 'Ikeja Branch',
        year: 2026,
        month: 9,
        monthLabel: 'September 2026',
        sundryReceipts: [],
        totalSundryReceipts: 0.0,
        sundryPaymentsGroups: [],
        totalSundryPayments: 0.0,
      );
}

BmDashboardDataModel _buildDashboardData() => BmDashboardDataModel(
      branchName: 'Ikeja Branch',
      businessDate: '2026-11-26',
      meetingDay: 'Thursday',
      isClosed: false,
      closureReason: '',
      unclosedPreviousDates: const [
        UnclosedPreviousDateModel(
          date: '2026-11-25',
          closingBalance: 45000.0,
          totalInflows: 60000.0,
          totalOutflows: 15000.0,
          status: 'Open',
        ),
      ],
      branchSummary: BranchSummaryModel(
        activeClients: 185,
        activeLoans: 142,
        activeSavings: 4850000.0,
        collectionToday: 425000.0,
        par: '2.1%',
      ),
      branchCashPosition: BranchCashPositionModel(
        openingBalance: 320000.0,
        cashIn: 480000.0,
        cashOut: 190000.0,
        bankDeposit: 150000.0,
        bankWithdrawal: 0.0,
        closingBalance: 460000.0,
        status: 'Balanced',
        difference: 0.0,
      ),
      officerCollectionStatus: [
        OfficerCollectionStatusModel(
          officer: 'co_ada',
          officerName: 'Ada Obi',
          groupsScheduled: 4,
          scheduledGroups: 'Unity',
          expected: 250000.0,
          collected: 230000.0,
          outstanding: 20000.0,
          compliancePct: 92.0,
          closingBalance: 140000.0,
          status: 'Balanced',
        ),
      ],
      pendingLoans: [
        PendingLoanApprovalModel(
          loanId: 'ln-1',
          clientName: 'Chinedu Okafor',
          clientCode: 'IKJ-01-004',
          officer: 'Ada Obi',
          loanProduct: '12-Week Cash',
          loanAmount: 150000.0,
          disbursementDate: '2026-11-26',
        ),
      ],
      pendingWithdrawals: [
        PendingWithdrawalApprovalModel(
          id: 'wd-1',
          clientName: 'Bisi Adebayo',
          groupName: 'Unity Group',
          savingsType: 'Individual',
          operationType: 'Cash Withdrawal',
          amount: 25000.0,
          requestedBy: 'Ada Obi',
          operationalDate: '2026-11-26',
        ),
      ],
      pendingCorrections: [
        PendingCorrectionApprovalModel(
          id: 'cor-1',
          recordId: 'rep-901234',
          recordType: 'Repayment',
          reason: 'Duplicate receipt',
          requestedBy: 'Tunde Bello',
          amount: 12000.0,
          clientName: 'Kemi Ade',
          clientCode: 'IKJ-02-001',
        ),
      ],
    );

MasterCashbookDailyData _buildDailyCashbook() => const MasterCashbookDailyData(
      date: '2026-11-26',
      branch: 'Ikeja Branch',
      isOpen: true,
      openReason: 'Working Day',
      inflows: MasterCashbookInflowsData(
        openingBalance: 320000.0,
        savingsDeposit: 85000.0,
        rep12Weeks: 290000.0,
      ),
      outflows: MasterCashbookOutflowsData(
        disb12w: 150000.0,
        bankDeposit: 150000.0,
      ),
      totalInflows: 695000.0,
      totalOutflows: 300000.0,
      closingBalance: 395000.0,
      tally: MasterReconciliationTallyData(
        scheduledExpected: 460000.0,
        notPaidAmount: 20000.0,
        notPaidCount: 1,
        notPaidClients: [
          MasterNotPaidClientData(
            name: 'Folake Sanni',
            code: 'IKJ-01-011',
            expected: 20000.0,
            shortfall: 20000.0,
            isPartial: false,
          ),
        ],
        excessAmount: 0.0,
        excessCount: 0,
        actualRepayments: 290000.0,
        actualSavings: 85000.0,
        actualCashCollected: 375000.0,
        bankDeposited: 150000.0,
        closingCashBalance: 395000.0,
        isCashBalanced: true,
        arrearsFloat: 0.0,
        totalRepsCount: 20,
      ),
      treasuryTransactions: [
        MasterTreasuryTransactionData(
          id: 'tr-1',
          transactionType: 'BANK_DEPOSIT',
          amount: 150000.0,
          postingDate: '2026-11-26',
          remarks: 'Zenith Bank sweep',
          label: 'Bank Deposit',
        ),
      ],
    );

List<Override> _buildOverrides({String role = 'Branch Manager'}) {
  SharedPreferences.setMockInitialValues({});
  final db = OfflineDatabaseService(
    useMemoryStore: true,
    userId: 'bm_ikeja',
    branchId: 'br-ikeja',
  );
  final conn = _QuietConn();
  final client = ApiClient(
    baseUrl: 'http://localhost',
    connectivityService: conn,
    offlineDb: db,
    adapter: _NoopHttpAdapter(),
  );
  final user = AuthUser(
    id: 'bm-1',
    username: 'bm_ikeja',
    fullName: 'Adebayo T.',
    role: role,
    branch: 'Ikeja Branch',
    branchId: 'br-ikeja',
  );

  return [
    connectivityServiceProvider.overrideWithValue(conn),
    offlineDatabaseServiceProvider.overrideWithValue(db),
    apiClientProvider.overrideWithValue(client),
    authControllerProvider.overrideWith(
      (_) => _StaticAuthController(user, client, db),
    ),
    themeControllerProvider.overrideWith((_) => ThemeController(autoLoad: false)),
    bmApiServiceProvider.overrideWithValue(_FakeBmApiService(client)),
    bmDashboardDataProvider.overrideWith((_) async => _buildDashboardData()),
    masterCashbookApiServiceProvider
        .overrideWithValue(_FakeMasterCashbookApiService(client)),
    branchStockApiServiceProvider.overrideWithValue(_FakeBranchStockApi(client)),
    procurementApiServiceProvider.overrideWithValue(_FakeProcurementApi(client)),
    groupsDirectoryApiServiceProvider
        .overrideWithValue(_FakeGroupsDirectoryApi(client)),
    reportsApiServiceProvider.overrideWithValue(_FakeReportsApiService(client)),
    userDirectoryProvider.overrideWith(
      (_) async => UserListResponseModel(
        users: [
          UserListItemModel(
            id: 'u-co',
            username: 'co_ada',
            fullName: 'Ada Obi',
            role: 'Credit Officer',
            branchName: 'Ikeja Branch',
            branchId: 'br-ikeja',
            isActive: true,
          ),
        ],
        totalCount: 1,
        availableBranches: [
          BranchOptionItemModel(branchId: 'br-ikeja', name: 'Ikeja Branch'),
        ],
      ),
    ),
    userAuditLogsProvider.overrideWith(
      (_) async => UserAuditLogsResponseModel(
        logs: [
          UserAuditLogItemModel(
            id: 'log-1',
            timestamp: '2026-11-26 10:00',
            username: 'co_ada',
            role: 'Credit Officer',
            branch: 'Ikeja Branch',
            action: 'LOGIN_SUCCESS',
            module: 'AUTH',
            status: 'SUCCESS',
          ),
        ],
        totalCount: 1,
      ),
    ),
    loginHistoryProvider.overrideWith(
      (_) async => LoginHistoryResponseModel(
        history: [
          LoginHistoryItemModel(
            id: 'lh-1',
            loginTime: '2026-11-26 08:30',
            username: 'co_ada',
            status: 'SUCCESS',
            failedAttempts: 0,
            ipAddress: '10.0.0.1',
          ),
        ],
        totalCount: 1,
      ),
    ),
  ];
}

Future<void> _pump(
  WidgetTester tester,
  Size size,
  Widget child, {
  String role = 'Branch Manager',
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  await tester.pumpWidget(
    ProviderScope(
      key: UniqueKey(),
      overrides: _buildOverrides(role: role),
      child: MaterialApp(
        theme: IcareTheme.lightTheme,
        home: Scaffold(
          body: SingleChildScrollView(child: child),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void _assertGovernance(WidgetTester tester) {
  final emojiRe = RegExp(
    r'[\u{1F300}-\u{1FAFF}\u{2600}-\u{27BF}]',
    unicode: true,
  );
  final internalRe = RegExp(
    r'\b(BR-[A-Z0-9-]+|FP-[0-9]+|BIA-[A-Z0-9-]+|Account 1000|Account 1050|Account 1051|Account 1052|Account 1200|Account 1210)\b',
  );
  for (final t in tester.widgetList<Text>(find.byType(Text))) {
    final s = t.data ?? '';
    if (s.isEmpty) continue;
    expect(emojiRe.hasMatch(s), isFalse, reason: 'Emoji found: $s');
    expect(internalRe.hasMatch(s), isFalse, reason: 'Internal code leaked: $s');
  }
}

void main() {
  group('Mobile Phase 3 BM Command Overhaul', () {
    for (final size in const [
      Size(360, 800),
      Size(390, 844),
      Size(640, 900),
    ]) {
      testWidgets(
        'BmDashboardScreen mobile overhaul at ${size.width.toInt()}x${size.height.toInt()}',
        (tester) async {
          await _pump(tester, size, const BmDashboardScreen());
          expect(tester.takeException(), isNull);
          expect(find.text('VAULT CASH (PHYSICAL)'), findsOneWidget);
          expect(find.text('BRANCH BANK BALANCE'), findsOneWidget);
          expect(find.text('Master Cashbook'), findsOneWidget);
          expect(find.text('Approvals'), findsWidgets);
          expect(find.text('KPI'), findsOneWidget);
          expect(find.text('Officers'), findsOneWidget);
          expect(find.text('All'), findsOneWidget);
          expect(find.byType(IcareDataTable), findsNothing);
          expect(find.byType(BarChart), findsNothing);
          expect(find.byType(PieChart), findsNothing);

          // Collapsible unclosed prior-day banner
          expect(find.text('1 unclosed day · Tap to close'), findsOneWidget);
          await tester.tap(find.text('1 unclosed day · Tap to close'));
          await tester.pumpAndSettle();
          expect(find.text('Review & Close'), findsOneWidget);

          // 3-line approval cards with >= 44px Reject/Approve buttons
          for (final subTab in ['Loans (1)', 'Withdrawals (1)', 'Corrections (1)']) {
            final finder = find.text(subTab);
            if (finder.evaluate().isNotEmpty) {
              await tester.ensureVisible(finder.first);
              await tester.tap(finder.first);
              await tester.pumpAndSettle();
              expect(tester.takeException(), isNull);
              expect(
                tester.getSize(find.widgetWithText(OutlinedButton, 'Reject').first).height,
                greaterThanOrEqualTo(44),
              );
              expect(
                tester.getSize(find.widgetWithText(ElevatedButton, 'Approve').first).height,
                greaterThanOrEqualTo(44),
              );
            }
          }
          _assertGovernance(tester);
        },
      );
    }

    testWidgets('BmDashboardScreen preserves desktop layout at 1280x900', (tester) async {
      await _pump(tester, const Size(1280, 900), const BmDashboardScreen());
      expect(tester.takeException(), isNull);
      expect(find.byType(IcareDataTable), findsAtLeastNWidgets(1));
      _assertGovernance(tester);
    });

    for (final size in const [
      Size(360, 800),
      Size(390, 844),
      Size(640, 900),
    ]) {
      testWidgets(
        'MasterCashbookScreen mobile quick grid, sheet, and cards at ${size.width.toInt()}x${size.height.toInt()}',
        (tester) async {
          await _pump(tester, size, const MasterCashbookScreen());
          expect(tester.takeException(), isNull);
          expect(find.text('Master Cashbook'), findsOneWidget);
          expect(find.byType(BarChart), findsNothing);
          expect(find.byType(PieChart), findsNothing);
          expect(find.text('Cash Expense'), findsNothing);
          expect(find.text('Bank Withdrawal'), findsOneWidget);
          expect(find.text('Bank Funding'), findsOneWidget);

          // Open Bank Funding adaptive bottom sheet
          final fundingBtn = find.text('Bank Funding').first;
          await tester.ensureVisible(fundingBtn);
          await tester.tap(fundingBtn);
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          final submitBtn = find.widgetWithText(ElevatedButton, 'Record Funding');
          expect(submitBtn, findsOneWidget);
          expect(tester.getSize(submitBtn).height, greaterThanOrEqualTo(46));
          await tester.tap(find.byIcon(Icons.close).first);
          await tester.pumpAndSettle();

          // Expand Non-Paying Clients mobile cards
          final npc = find.text('Non-Paying Clients (1)');
          await tester.ensureVisible(npc);
          await tester.tap(npc);
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(find.text('Folake Sanni'), findsOneWidget);
          expect(find.text('Not Paid'), findsOneWidget);
          expect(find.byType(IcareDataTable), findsNothing);

          // Monthly Ledger hides BarChart on mobile
          final monthlyTab = find.text('Monthly Ledger');
          await tester.ensureVisible(monthlyTab);
          await tester.tap(monthlyTab);
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(find.byType(BarChart), findsNothing);
          _assertGovernance(tester);
        },
      );
    }

    testWidgets('MasterCashbookScreen preserves desktop charts and inline form at 1280x900',
        (tester) async {
      await _pump(tester, const Size(1280, 900), const MasterCashbookScreen());
      expect(tester.takeException(), isNull);
      expect(find.byType(BarChart), findsAtLeastNWidgets(1));
      expect(find.byType(PieChart), findsAtLeastNWidgets(1));
      final opsTab = find.text('Treasury & Bank Ops');
      await tester.ensureVisible(opsTab);
      await tester.tap(opsTab);
      await tester.pumpAndSettle();
      expect(find.text('Branch Bank Operations'), findsOneWidget);
      expect(find.text('Request Bank Withdrawal'), findsOneWidget);
      expect(find.text('Bank Funding In'), findsOneWidget);
      expect(find.text('Local Cash Expense'), findsNothing);
      _assertGovernance(tester);
    });

    for (final size in const [Size(360, 800), Size(640, 900)]) {
      testWidgets(
        'BranchStockScreen renders mobile cards without DataTable at ${size.width.toInt()}x${size.height.toInt()}',
        (tester) async {
          await _pump(tester, size, const BranchStockScreen());
          expect(tester.takeException(), isNull);
          expect(find.text('Branch Stock'), findsWidgets);
          expect(find.text('On-Hand: 10'), findsOneWidget);
          expect(find.text('Reserved: 2'), findsOneWidget);
          expect(find.text('Avail: 8'), findsOneWidget);
          expect(find.byType(IcareDataTable), findsNothing);

          await tester.ensureVisible(find.text('Monthly Report'));
          await tester.tap(find.text('Monthly Report'));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(find.byType(IcareDataTable), findsNothing);

          await tester.ensureVisible(find.text('Movement Audit Log'));
          await tester.tap(find.text('Movement Audit Log'));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(find.byType(IcareDataTable), findsNothing);
          _assertGovernance(tester);
        },
      );
    }

    testWidgets('BranchStockScreen preserves desktop title and table at 1280x900', (tester) async {
      await _pump(tester, const Size(1280, 900), const BranchStockScreen());
      expect(tester.takeException(), isNull);
      expect(find.text('Branch Stock Inventory Control'), findsOneWidget);
      expect(find.byType(IcareDataTable), findsAtLeastNWidgets(1));
      _assertGovernance(tester);
    });

    for (final size in const [Size(360, 800), Size(640, 900)]) {
      testWidgets(
        'GroupsMembersScreen & UserManagementScreen hide mobile tables/charts at ${size.width.toInt()}x${size.height.toInt()}',
        (tester) async {
          await _pump(tester, size, const GroupsMembersScreen());
          expect(tester.takeException(), isNull);
          expect(find.text('Groups & Members'), findsOneWidget);
          expect(find.byType(IcareDataTable), findsNothing);
          _assertGovernance(tester);

          await _pump(tester, size, const UserManagementScreen());
          expect(tester.takeException(), isNull);
          expect(find.text('Branch Staff'), findsWidgets);
          expect(find.byType(IcareDataTable), findsNothing);
          expect(find.byType(BarChart), findsNothing);

          await tester.ensureVisible(find.text('Branch Activity Logs'));
          await tester.tap(find.text('Branch Activity Logs'));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(find.byType(IcareDataTable), findsNothing);
          expect(find.byType(BarChart), findsNothing);
          _assertGovernance(tester);

          await _pump(tester, size, const UmLoginHistoryTab());
          expect(tester.takeException(), isNull);
          expect(find.byType(IcareDataTable), findsNothing);
          expect(find.byType(BarChart), findsNothing);
          _assertGovernance(tester);
        },
      );
    }

    testWidgets('GroupsMembersScreen & UserManagementScreen preserve desktop at 1280x900',
        (tester) async {
      await _pump(tester, const Size(1280, 900), const GroupsMembersScreen());
      expect(tester.takeException(), isNull);
      expect(find.text('Branch Groups & Members Directory'), findsOneWidget);
      expect(find.byType(IcareDataTable), findsAtLeastNWidgets(1));

      await _pump(tester, const Size(1280, 900), const UmLoginHistoryTab());
      expect(tester.takeException(), isNull);
      expect(find.byType(BarChart), findsOneWidget);
      expect(find.byType(IcareDataTable), findsOneWidget);
      _assertGovernance(tester);
    });

    for (final size in const [Size(390, 844), Size(640, 900)]) {
      testWidgets(
        'ReportsExportScreen BM_SUBMITTED mobile hides charts and table toggles at ${size.width.toInt()}x${size.height.toInt()}',
        (tester) async {
          await _pump(tester, size, const ReportsExportScreen());
          expect(tester.takeException(), isNull);
          expect(find.text('Submitted · Awaiting AM'), findsOneWidget);
          expect(find.textContaining('Books are locked pending Area Manager'), findsNothing);
          expect(find.byType(BarChart), findsNothing);
          expect(find.byType(PieChart), findsNothing);
          expect(find.byTooltip('Switch to Table'), findsNothing);

          // Check Executive Statements tab has zero raw DataTable on mobile
          final stTab = find.text('Executive Statements');
          if (stTab.evaluate().isNotEmpty) {
            await tester.ensureVisible(stTab.first);
            await tester.tap(stTab.first);
            await tester.pumpAndSettle();
            expect(tester.takeException(), isNull);
            expect(find.byTooltip('Switch to Table'), findsNothing);
            expect(find.byType(DataTable), findsNothing);
          }
          _assertGovernance(tester);
        },
      );
    }

    testWidgets('ReportsExportScreen BM_SUBMITTED preserves desktop charts at 1280x900',
        (tester) async {
      await _pump(tester, const Size(1280, 900), const ReportsExportScreen());
      expect(tester.takeException(), isNull);
      expect(find.text('Awaiting Supervisory Endorsement'), findsOneWidget);
      expect(find.byType(BarChart), findsOneWidget);
      expect(find.byType(PieChart), findsOneWidget);
      _assertGovernance(tester);
    });
  });
}
