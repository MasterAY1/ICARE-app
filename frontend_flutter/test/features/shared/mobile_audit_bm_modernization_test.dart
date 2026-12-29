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
import 'package:frontend_flutter/core/widgets/icare_data_table.dart';
import 'package:frontend_flutter/core/widgets/icare_fintech_mobile_widgets.dart';
import 'package:frontend_flutter/core/widgets/icare_grouped_list_card.dart';
import 'package:frontend_flutter/features/audit/data/datasources/audit_api_service.dart';
import 'package:frontend_flutter/features/audit/data/models/audit_models.dart';
import 'package:frontend_flutter/features/audit/presentation/audit_ledger_screen.dart';
import 'package:frontend_flutter/features/audit/presentation/auditor_dashboard_screen.dart';
import 'package:frontend_flutter/features/audit/presentation/providers/audit_providers.dart';
import 'package:frontend_flutter/features/bm/data/datasources/branch_stock_api_service.dart';
import 'package:frontend_flutter/features/bm/data/datasources/groups_directory_api_service.dart';
import 'package:frontend_flutter/features/bm/data/datasources/user_management_api_service.dart';
import 'package:frontend_flutter/features/bm/data/models/branch_stock_models.dart';
import 'package:frontend_flutter/features/bm/data/models/groups_directory_models.dart';
import 'package:frontend_flutter/features/bm/data/models/user_management_models.dart';
import 'package:frontend_flutter/features/bm/presentation/branch_stock_screen.dart';
import 'package:frontend_flutter/features/bm/presentation/groups_members_screen.dart';
import 'package:frontend_flutter/features/bm/presentation/user_management_screen.dart';
import 'package:frontend_flutter/features/shared/data/overdue_monitor_api_service.dart';
import 'package:frontend_flutter/features/shared/presentation/widgets/overdue_monitor_view.dart';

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

class _StaticConn implements ConnectivityService {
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

class _FakeAuthController extends AuthController {
  _FakeAuthController(
    AuthUser user,
    ApiClient api,
    OfflineDatabaseService db,
  ) : super(api, db, _MemStorage(), false) {
    state = AuthStateAuthenticated(user: user, token: 'test-token');
  }
}

(ApiClient, OfflineDatabaseService) _makeDeps() {
  final conn = _StaticConn();
  final db = OfflineDatabaseService(useMemoryStore: true);
  final api = ApiClient(
    connectivityService: conn,
    offlineDb: db,
    adapter: _NoopHttpAdapter(),
  );
  return (api, db);
}

AuditCommandSummaryModel _auditSummary() => const AuditCommandSummaryModel(
      period: 'today',
      periodLabel: 'Today',
      areaOptions: ['Area 1'],
      branchOptions: [
        AuditCommandBranchOption(branchId: 'b-1', name: 'Sagamu Branch', areaName: 'Area 1'),
      ],
      sixWayWatch: AuditCommandSixWayWatch(
        totalBranches: 2,
        balancedBranches: 1,
        unbalancedBranches: 1,
        institutionGlBalanced: true,
        institutionGlVariance: 0.0,
        ledgerVarianceExposure: 15000.0,
      ),
      exceptionsSummary: AuditCommandExceptionsSummary(
        totalOpen: 2,
        criticalCount: 1,
        warningCount: 1,
        infoCount: 0,
        totalExposure: 15000.0,
      ),
      reversalsSummary: AuditCommandReversalsSummary(
        total: 1,
        pending: 1,
        approved: 0,
        rejected: 0,
      ),
      eodCompliance: AuditCommandEodCompliance(
        branchesWithUnclosedEod: 1,
        totalUnclosedPriorEodDays: 1,
        totalBranches: 2,
      ),
      branchMatrix: [
        AuditCommandBranchMatrixRow(
          branchId: 'b-1',
          branchName: 'Sagamu Branch',
          areaName: 'Area 1',
          sixWayStatus: 'VARIANCE',
          checksPassed: 5,
          checksTotal: 6,
          vaultVariance: 15000.0,
          bankVariance: 0.0,
          loanVariance: 0.0,
          savingsVariance: 0.0,
          lapsVariance: 0.0,
          trialBalanceVariance: 0.0,
          cashBankVariance: 15000.0,
          ledgerVarianceExposure: 15000.0,
          openExceptions: 2,
          criticalExceptions: 1,
          warningExceptions: 1,
          pendingReversals: 1,
          eodStatus: 'OPEN',
          eodLabel: 'Open',
          unclosedPriorDays: 1,
          monthlyCloseStatus: 'DRAFT',
          monthlyCloseLabel: 'Draft',
        ),
      ],
      exceptionAlerts: [
        AuditCommandAlertItem(
          severity: 'Critical',
          category: 'Vault Cash',
          branchId: 'b-1',
          branchName: 'Sagamu Branch',
          title: 'Vault cash variance detected',
          detail: 'Cashbook closing differs from primary vault ledger.',
          amount: 15000.0,
          count: 1,
        ),
      ],
      recentReversals: [
        AuditCommandReversalItem(
          id: 'rev-1',
          branchId: 'b-1',
          branchName: 'Sagamu Branch',
          recordId: 'r-1',
          recordType: 'Repayment',
          reason: 'Duplicate entry',
          status: 'PENDING',
          requestedBy: 'CO1',
          createdAt: '2026-12-20 09:00:00',
        ),
      ],
    );

class _FakeAuditApi extends AuditApiService {
  _FakeAuditApi(super.apiClient);

  @override
  Future<AuditMetaModel> getMetadata({String? branchId}) async => AuditMetaModel(
        branches: [
          BranchOptionModel(branchId: 'b-1', name: 'Sagamu Branch', code: 'SAG'),
        ],
        officers: [
          OfficerOptionModel(
            id: 'u-co1',
            username: 'CO1',
            fullName: 'Ada Obi',
            displayName: 'Ada Obi (CO1)',
          ),
        ],
        products: [
          ProductOptionModel(productId: 'p-1', name: 'Business Weekly', code: 'BW'),
        ],
      );

  @override
  Future<Integrity6WayModel> get6WayIntegrity({
    String? branchId,
    String? postingDate,
  }) async =>
      Integrity6WayModel(
        branchId: branchId ?? 'b-1',
        postingDate: postingDate ?? '2026-12-20',
        isBalanced: true,
        statusText: 'All projections balanced.',
        statusBadge: 'BALANCED',
        ledgerTotal: 250000.0,
        auditViewsTotal: 250000.0,
        coCashbooksTotal: 250000.0,
        masterCashbookTotal: 250000.0,
        dashboardTotal: 250000.0,
        reportsTotal: 250000.0,
        variances: const [],
      );

  @override
  Future<ExceptionReportsResponseModel> getExceptionReports({
    String? branchId,
  }) async =>
      ExceptionReportsResponseModel(
        totalExceptions: 1,
        exceptionRulesEvaluated: 15,
        details: {
          'overdue_repayments': [
            {
              'Loan': 'LN-101',
              'Client': 'Ada Obi',
              'Amount': 5000.0,
              'Status': 'OVERDUE',
            },
          ],
          'orphan_ledger_entries': const [],
        },
      );

  @override
  Future<RiskDistributionResponseModel> getPerformanceInsights({
    String? branchId,
  }) async =>
      RiskDistributionResponseModel(
        branchId: branchId ?? 'ALL',
        distribution: const {
          'EXCELLENT': 40,
          'GOOD': 25,
          'FAIR': 15,
          'RISKY': 12,
          'HIGH_RISK': 8,
          'total_clients': 100,
        },
      );

  @override
  Future<WithdrawalAuditResponseModel> getWithdrawalAudit({
    String? dateFrom,
    String? dateTo,
    String statusFilter = 'ALL',
    String? branchId,
    String? search,
  }) async =>
      WithdrawalAuditResponseModel(
        summary: WithdrawalAuditSummaryModel(
          totalRequests: 1,
          pendingCount: 0,
          approvedCount: 1,
          rejectedCount: 0,
          approvedAmount: 15000.0,
          pendingAmount: 0.0,
        ),
        requests: [
          {
            'operational_date': '2026-12-20',
            'client_name': 'Ada Obi',
            'savings_type': 'Individual',
            'operation_type': 'Withdrawal',
            'amount': 15000.0,
            'payout_method': 'Cash',
            'requested_by': 'CO1',
            'approved_by': 'BM_Sagamu',
            'branch': 'Sagamu Branch',
            'reference': 'WR-001',
            'status': 'APPROVED',
          },
        ],
        auditEvents: const [],
      );
}

class _FakeUserManagementApi extends UserManagementApiService {
  _FakeUserManagementApi(super.apiClient);

  List<BranchOptionItemModel> get _branches => [
        BranchOptionItemModel(branchId: 'b-1', name: 'Sagamu Branch'),
      ];

  @override
  Future<UserListResponseModel> getUsers() async => UserListResponseModel(
        totalCount: 2,
        availableBranches: _branches,
        users: [
          UserListItemModel(
            id: 'u-co1',
            username: 'CO1',
            fullName: 'Ada Obi',
            role: 'Credit Officer',
            branchName: 'Sagamu Branch',
            branchId: 'b-1',
            isActive: true,
            lastLogin: '2026-12-20 08:15:00',
            createdAt: '2026-01-10',
          ),
          UserListItemModel(
            id: 'u-bm1',
            username: 'BM_Sagamu',
            fullName: 'Bola Ade',
            role: 'Branch Manager',
            branchName: 'Sagamu Branch',
            branchId: 'b-1',
            isActive: true,
            lastLogin: '2026-12-20 07:45:00',
            createdAt: '2026-01-05',
          ),
        ],
      );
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
            'meeting_location': 'Sagamu Hall',
            'branch_id': 'b-1',
            'branch_name': 'Sagamu Branch',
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
          {'branch_id': 'b-1', 'name': 'Sagamu Branch', 'code': 'SAG'},
        ],
        'available_officers': [
          {
            'officer_id': 'co-1',
            'username': 'co_ada',
            'full_name': 'Ada Obi',
            'branch_id': 'b-1',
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
            'client_code': 'SAG-001',
            'name': 'Grace Okafor',
            'branch_id': 'b-1',
            'branch_name': 'Sagamu Branch',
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
          {'branch_id': 'b-1', 'name': 'Sagamu Branch', 'code': 'SAG'},
        ],
        'available_officers': [
          {
            'officer_id': 'co-1',
            'username': 'co_ada',
            'full_name': 'Ada Obi',
            'branch_id': 'b-1',
          },
        ],
        'available_groups': [
          {
            'group_id': 'grp-1',
            'name': 'Unity Market',
            'group_number': 'G-01',
            'branch_id': 'b-1',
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
      const [];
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
        'branch_id': 'b-1',
        'branch_name': 'Sagamu Branch',
        'branches': [
          {'branch_id': 'b-1', 'name': 'Sagamu Branch', 'code': 'SAG'},
        ],
        'all_destination_branches': [
          {'branch_id': 'b-1', 'name': 'Sagamu Branch', 'code': 'SAG'},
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
  Future<List<StockMovementModel>> listMovements({
    String? branchId,
    String? movementType,
    String? saleType,
    String? search,
  }) async =>
      const [
        StockMovementModel(
          movementId: 'mv-1',
          createdAt: '2026-12-20T09:00:00Z',
          branchName: 'Sagamu Branch',
          skuCode: 'PHN-001',
          itemName: 'Samsung A06 4/64',
          movementType: 'HO_DISPATCH_IN',
          quantityDelta: 10,
          reservedDelta: 0,
          balanceAfter: 10,
          unitCashPrice: 135000.0,
          unitSellingPrice: 135000.0,
          referenceCode: 'DSP-001',
          performedBy: 'Adebayo T.',
          remarks: 'Received from Head Office',
        ),
      ];

  @override
  Future<MonthlyStockReportModel> getMonthlyReport({
    String? branchId,
    required int year,
    required int month,
  }) async =>
      MonthlyStockReportModel.fromJson({
        'report_id': null,
        'branch_id': 'b-1',
        'branch_name': 'Sagamu Branch',
        'year': year,
        'month': month,
        'period_label': 'December $year',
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
}

OverdueMonitorResponseModel _execOverdueData() =>
    const OverdueMonitorResponseModel(
      granularity: 'INSTITUTION_BRANCH_OFFICER',
      clientDetailsIncluded: false,
      role: 'Auditor',
      period: 'month',
      periodLabel: 'December 2026',
      summary: OverdueMonitorSummaryModel(
        openLoansCount: 14,
        totalActiveCredit: 1400000.0,
        totalOutstandingBalance: 980000.0,
        totalOverdueAmount: 45000.0,
        overdueLoansCount: 2,
        overdueClientsCount: 2,
        defaultersCount: 1,
        parPct: 4.6,
        totalOverdueRecovered: 15000.0,
        recoveryEventsCount: 1,
        recoveryRatePct: 25.0,
        zeroOverdueBranchesCount: 0,
        branchesCount: 1,
        officersCarryingOverdueCount: 1,
      ),
      branches: [
        OverdueBranchItemModel(
          branchId: 'b-1',
          branchName: 'Sagamu Branch',
          branchCode: 'SAG',
          areaName: 'Area 1',
          openLoansCount: 14,
          activeCredit: 1400000.0,
          overdueAmount: 45000.0,
          defaultersCount: 1,
          parPct: 4.6,
          overdueRecovered: 15000.0,
          recoveryRatePct: 25.0,
          officersWithOverdueCount: 1,
          officers: [
            OverdueOfficerItemModel(
              officerId: 'co-1',
              officerName: 'Ada Obi',
              branchId: 'b-1',
              branchName: 'Sagamu Branch',
              overdueAmount: 45000.0,
              overdueLoansCount: 2,
              defaultersCount: 1,
              parPct: 4.6,
              overdueRecovered: 15000.0,
            ),
          ],
        ),
      ],
    );

OverdueMonitorResponseModel _coOverdueData() =>
    const OverdueMonitorResponseModel(
      granularity: 'CLIENT',
      clientDetailsIncluded: true,
      role: 'Credit Officer',
      period: 'month',
      periodLabel: 'December 2026',
      summary: OverdueMonitorSummaryModel(
        openLoansCount: 5,
        totalActiveCredit: 500000.0,
        totalOutstandingBalance: 320000.0,
        totalOverdueAmount: 18000.0,
        overdueLoansCount: 1,
        overdueClientsCount: 1,
        defaultersCount: 0,
        parPct: 3.6,
        totalOverdueRecovered: 5000.0,
        recoveryEventsCount: 1,
        recoveryRatePct: 21.7,
      ),
      clients: [
        OverdueClientLoanItemModel(
          clientId: 'cli-1',
          clientCode: 'SAG-001',
          clientName: 'Grace Okafor',
          groupName: 'Unity Market',
          branchId: 'b-1',
          branchName: 'Sagamu Branch',
          officerId: 'co-1',
          officerName: 'Ada Obi',
          loanId: 'ln-1',
          productName: 'Business Weekly',
          statusBadge: 'OVERDUE',
          remainingBalance: 50000.0,
          overdueAmount: 18000.0,
          missedInstallments: 2,
          daysOverdue: 14,
          canRecordRecovery: true,
        ),
      ],
    );

Widget _wrap({
  Key? scopeKey,
  required Widget child,
  required List<Override> overrides,
  required bool isDark,
}) {
  return ProviderScope(
    key: scopeKey,
    overrides: overrides,
    child: MaterialApp(
      theme: isDark ? IcareTheme.darkTheme : IcareTheme.lightTheme,
      home: Scaffold(
        body: SingleChildScrollView(
          padding: const EdgeInsets.all(12),
          child: child,
        ),
      ),
    ),
  );
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  final auditor = AuthUser(
    id: 'u-aud',
    username: 'auditor1',
    fullName: 'Chief Auditor',
    role: 'Auditor',
    branch: 'Head Office',
    branchId: '',
  );

  final bm = AuthUser(
    id: 'u-bm',
    username: 'bm_sagamu',
    fullName: 'Bola Ade',
    role: 'Branch Manager',
    branch: 'Sagamu Branch',
    branchId: 'b-1',
  );

  final viewports = <({String label, Size size, bool isDark, bool isMobile})>[
    (label: '360x800 Light', size: const Size(360, 800), isDark: false, isMobile: true),
    (label: '390x844 Dark', size: const Size(390, 844), isDark: true, isMobile: true),
    (label: '1280x900 Light', size: const Size(1280, 900), isDark: false, isMobile: false),
  ];

  for (final vp in viewports) {
    testWidgets('AuditorDashboardScreen at ${vp.label}', (tester) async {
      tester.view.physicalSize = vp.size;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() => tester.view.resetPhysicalSize());
      final (api, db) = _makeDeps();

      await tester.pumpWidget(
        _wrap(
          isDark: vp.isDark,
          overrides: [
            authControllerProvider.overrideWith((ref) => _FakeAuthController(auditor, api, db)),
            auditCommandSummaryProvider.overrideWith((ref, q) async => _auditSummary()),
          ],
          child: const AuditorDashboardScreen(),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      if (vp.isMobile) {
        expect(find.text('Ledger Variance Exposure'), findsWidgets);
        expect(find.byType(IcareQuickActionDock), findsOneWidget);
        expect(find.byType(IcareGroupedListCard), findsWidgets);
        expect(find.byType(IcareDataTable), findsNothing);
      } else {
        expect(find.text('LEDGER VARIANCE EXPOSURE'), findsWidgets);
        expect(find.text('Branch Control & Integrity Matrix'), findsOneWidget);
      }
    });

    testWidgets('AuditLedgerScreen tabs at ${vp.label}', (tester) async {
      tester.view.physicalSize = vp.size;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() => tester.view.resetPhysicalSize());
      final (api, db) = _makeDeps();

      await tester.pumpWidget(
        _wrap(
          isDark: vp.isDark,
          overrides: [
            authControllerProvider.overrideWith((ref) => _FakeAuthController(auditor, api, db)),
            auditApiServiceProvider.overrideWithValue(_FakeAuditApi(api)),
          ],
          child: const AuditLedgerScreen(),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('6-Way Integrity Match'), findsOneWidget);
      if (vp.isMobile) {
        expect(find.byType(BarChart), findsNothing);
        expect(find.byType(IcareGroupedListCard), findsWidgets);
      } else {
        expect(find.byType(BarChart), findsWidgets);
      }

      // Exception Reports tab
      await tester.ensureVisible(find.text('Exception Reports'));
      await tester.tap(find.text('Exception Reports'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      if (vp.isMobile) {
        expect(find.byType(BarChart), findsNothing);
        expect(find.byType(IcareGroupedListCard), findsWidgets);
      }

      // Performance Insights tab
      await tester.ensureVisible(find.text('Performance Insights'));
      await tester.tap(find.text('Performance Insights'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      if (vp.isMobile) {
        expect(find.byType(PieChart), findsNothing);
        expect(find.byType(IcareGroupedListCard), findsWidgets);
      } else {
        expect(find.byType(PieChart), findsWidgets);
      }

      // Withdrawals Audit ledger tab
      await tester.ensureVisible(find.text('Withdrawals Audit'));
      await tester.tap(find.text('Withdrawals Audit'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      if (vp.isMobile) {
        expect(find.byType(IcareDataTable), findsNothing);
        expect(find.byType(IcareGroupedListCard), findsWidgets);
      } else {
        expect(find.byType(IcareDataTable), findsWidgets);
      }
    });

    testWidgets('UserManagementScreen at ${vp.label}', (tester) async {
      tester.view.physicalSize = vp.size;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() => tester.view.resetPhysicalSize());
      final (api, db) = _makeDeps();

      await tester.pumpWidget(
        _wrap(
          isDark: vp.isDark,
          overrides: [
            authControllerProvider.overrideWith((ref) => _FakeAuthController(bm, api, db)),
            userManagementApiServiceProvider.overrideWithValue(_FakeUserManagementApi(api)),
          ],
          child: const UserManagementScreen(),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.text('Ada Obi'), findsWidgets);
      if (vp.isMobile) {
        expect(find.byType(IcareGroupedListCard), findsWidgets);
        expect(find.byType(IcareDataTable), findsNothing);
        expect(find.byType(BarChart), findsNothing);
      } else {
        expect(find.byType(IcareDataTable), findsWidgets);
      }
    });

    testWidgets('GroupsMembersScreen tabs at ${vp.label}', (tester) async {
      tester.view.physicalSize = vp.size;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() => tester.view.resetPhysicalSize());
      final (api, db) = _makeDeps();

      await tester.pumpWidget(
        _wrap(
          isDark: vp.isDark,
          overrides: [
            authControllerProvider.overrideWith((ref) => _FakeAuthController(bm, api, db)),
            groupsDirectoryApiServiceProvider.overrideWithValue(_FakeGroupsDirectoryApi(api)),
          ],
          child: const GroupsMembersScreen(),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.textContaining('Unity Market'), findsWidgets);
      if (vp.isMobile) {
        expect(find.byType(IcareGroupedListCard), findsWidgets);
        expect(find.byType(IcareDataTable), findsNothing);
        expect(find.text('Filters'), findsOneWidget);

        // Tap group tile to verify adaptive action sheet renders without overflow
        await tester.ensureVisible(find.textContaining('Unity Market').first);
        await tester.tap(find.textContaining('Unity Market').first);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.text('Roster'), findsOneWidget);
        expect(find.text('Reassign CO'), findsOneWidget);
        Navigator.of(tester.element(find.text('Roster'))).pop();
        await tester.pumpAndSettle();
      } else {
        expect(find.byType(IcareDataTable), findsWidgets);
      }

      // Members tab
      await tester.ensureVisible(find.text('Members').first);
      await tester.tap(find.text('Members').first);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.textContaining('Grace Okafor'), findsWidgets);
      if (vp.isMobile) {
        expect(find.byType(IcareGroupedListCard), findsWidgets);
        expect(find.byType(IcareDataTable), findsNothing);
      } else {
        expect(find.byType(IcareDataTable), findsWidgets);
      }

      // Profile Requests tab
      await tester.ensureVisible(find.text('Profile Requests').first);
      await tester.tap(find.text('Profile Requests').first);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });

    testWidgets('BranchStockScreen tabs at ${vp.label}', (tester) async {
      tester.view.physicalSize = vp.size;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() => tester.view.resetPhysicalSize());
      final (api, db) = _makeDeps();

      await tester.pumpWidget(
        _wrap(
          isDark: vp.isDark,
          overrides: [
            authControllerProvider.overrideWith((ref) => _FakeAuthController(bm, api, db)),
            branchStockApiServiceProvider.overrideWithValue(_FakeBranchStockApi(api)),
          ],
          child: const BranchStockScreen(),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      if (vp.isMobile) {
        expect(find.byType(IcareGroupedListCard), findsWidgets);
        expect(find.byType(IcareDataTable), findsNothing);
        expect(find.text('Filters'), findsOneWidget);
        expect(find.text('On-Hand: 10'), findsOneWidget);
        expect(find.text('Reserved: 2'), findsOneWidget);
        expect(find.text('Avail: 8'), findsOneWidget);
      } else {
        expect(find.byType(IcareDataTable), findsWidgets);
      }

      // Monthly Report tab
      await tester.ensureVisible(find.text('Monthly Report').first);
      await tester.tap(find.text('Monthly Report').first);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      if (vp.isMobile) {
        expect(find.byType(IcareGroupedListCard), findsWidgets);
        expect(find.byType(IcareDataTable), findsNothing);
      } else {
        expect(find.byType(IcareDataTable), findsWidgets);
      }

      // Movement Audit Log tab
      await tester.ensureVisible(find.text('Movement Audit Log').first);
      await tester.tap(find.text('Movement Audit Log').first);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      if (vp.isMobile) {
        expect(find.byType(IcareGroupedListCard), findsWidgets);
        expect(find.byType(IcareDataTable), findsNothing);
      } else {
        expect(find.byType(IcareDataTable), findsWidgets);
      }
    });

    testWidgets('OverdueMonitorView (Executive & CO) at ${vp.label}', (tester) async {
      tester.view.physicalSize = vp.size;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() => tester.view.resetPhysicalSize());
      final (api, db) = _makeDeps();

      await tester.pumpWidget(
        _wrap(
          scopeKey: const ValueKey('exec_overdue'),
          isDark: vp.isDark,
          overrides: [
            authControllerProvider.overrideWith((ref) => _FakeAuthController(auditor, api, db)),
            overdueMonitorProvider.overrideWith((ref, q) async => _execOverdueData()),
          ],
          child: const OverdueMonitorView(),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.text('Sagamu Branch (SAG)'), findsOneWidget);
      if (vp.isMobile) {
        expect(find.text('Branch & officer totals only'), findsOneWidget);
        expect(find.byType(IcareGroupedListCard), findsWidgets);
      }

      await tester.pumpWidget(
        _wrap(
          scopeKey: const ValueKey('co_overdue'),
          isDark: vp.isDark,
          overrides: [
            authControllerProvider.overrideWith((ref) => _FakeAuthController(bm, api, db)),
            overdueMonitorProvider.overrideWith((ref, q) async => _coOverdueData()),
          ],
          child: const OverdueMonitorView(),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(
        find.text(vp.isMobile ? 'Grace Okafor' : 'Grace Okafor (SAG-001)'),
        findsOneWidget,
      );
      expect(find.text('Record Recovery'), findsOneWidget);
      if (vp.isMobile) {
        expect(find.byType(IcareGroupedListCard), findsWidgets);
      }
    });
  }
}
