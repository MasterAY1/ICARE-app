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
import 'package:frontend_flutter/core/widgets/icare_metric_card.dart';
import 'package:frontend_flutter/features/co/data/datasources/co_api_service.dart';
import 'package:frontend_flutter/features/co/data/models/co_dashboard_models.dart';
import 'package:frontend_flutter/features/co/presentation/client_dossier_screen.dart';
import 'package:frontend_flutter/features/co/presentation/co_dashboard_screen.dart';
import 'package:frontend_flutter/features/co/presentation/daily_cashbook_screen.dart';
import 'package:frontend_flutter/features/co/presentation/daily_collections_screen.dart';
import 'package:frontend_flutter/features/co/presentation/loan_origination_screen.dart';
import 'package:frontend_flutter/features/co/presentation/portfolio_overview_screen.dart';
import 'package:frontend_flutter/features/co/presentation/withdrawal_operations_screen.dart';
import 'package:frontend_flutter/features/shared/presentation/co_app_scaffold.dart';

class _MemStorage implements SessionStorage {
  Map<String, String>? _data;
  @override
  Future<void> clearSession() async => _data = null;
  @override
  Future<Map<String, String>?> getSession() async => _data;
  @override
  Future<void> saveSession(String token, String userJson) async =>
      _data = {'token': token, 'user': userJson};
}

class _NoopAdapter implements HttpClientAdapter {
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async =>
      ResponseBody.fromBytes(
        Uint8List.fromList(utf8.encode('{}')),
        200,
        headers: {
          Headers.contentTypeHeader: [Headers.jsonContentType],
        },
      );

  @override
  void close({bool force = false}) {}
}

class _OnlineConn implements ConnectivityService {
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

class _FakeAuth extends AuthController {
  _FakeAuth(AuthUser user, ApiClient client, OfflineDatabaseService db)
      : super(client, db, _MemStorage(), false) {
    state = AuthStateAuthenticated(user: user, token: 'phase2-token');
  }
}

class _Phase2CoApi extends CoApiService {
  _Phase2CoApi(super.client);

  @override
  Future<CoDashboardData> getCoDashboardData([String? dateStr]) async =>
      CoDashboardData.fromJson({
        'welcome': {
          'officer_name': 'Ada Obi',
          'branch': 'Ikeja Branch',
          'branch_name': 'Ikeja Branch',
          'date_str': '2026-11-25',
          'meeting_day': 'Wednesday',
          'time_str': '09:30 AM',
        },
        'branch_closure': {'is_open': true, 'is_closed': false, 'reason': ''},
        'repayment_summary': {
          'expected_today': 120000.0,
          'collected_today': 95000.0,
          'total_collected_today': 95000.0,
          'rep_12_weeks_amt': 55000.0,
          'rep_12_weeks_clients': 6,
          'rep_24_weeks_amt': 25000.0,
          'rep_24_weeks_clients': 2,
          'rep_120_days_amt': 15000.0,
          'rep_120_days_clients': 1,
          'rep_daily_amt': 0.0,
          'rep_daily_clients': 0,
          'rep_monthly_amt': 0.0,
          'rep_monthly_clients': 0,
          'compliance_pct': 79.2,
          'paid_count': 9,
          'not_paid_count': 2,
        },
        'meeting_portfolio': [
          {
            'group_name': 'Unity Group',
            'Group Name': 'Unity Group',
            'Meeting Day': 'Wednesday',
            'Clients Expected': 6,
            'Expected (₦)': 65000.0,
            'Collected (₦)': 55000.0,
            'Status': 'In Progress',
          },
        ],
        'savings': {
          'deposits_today': 18000.0,
          'withdrawals_today': 4000.0,
          'net_savings_today': 14000.0,
          'net_savings': 14000.0,
          'deposited_clients': 5,
          'withdrawn_clients': 1,
        },
        'repayment_status': {
          'full_payment': {'amount': 35000.0, 'count': 1},
          'normal_payment': {'amount': 48000.0, 'count': 6},
          'excess_payment': {'amount': 5000.0, 'count': 1},
          'part_payment': {'amount': 7000.0, 'count': 1},
          'not_paid': {'amount': 24000.0, 'count': 2},
          'overdue_arrears': {'amount': 24000.0, 'count': 2},
        },
        'cash_position': {
          'opening_balance': 30000.0,
          'cash_in': 113000.0,
          'cash_out': 54000.0,
          'closing_balance': 89000.0,
          'difference': 0.0,
          'status': 'Balanced',
        },
        'attention_list': [
          {
            'client_name': 'Seyi Ade',
            'Client Name': 'Seyi Ade',
            'client_code': 'CL-002',
            'group_name': 'Unity Group',
            'Group': 'Unity Group',
            'expected_amount': 12000.0,
            'paid_amount': 0.0,
            'shortfall': 12000.0,
            'status': 'NOT PAID',
          },
        ],
        'overdue_portfolio': {
          'overdue_count': 2,
          'total_overdue_amount': 24000.0,
          'overdue_groups_count': 1,
        },
      });

  @override
  Future<List<dynamic>> getOriginationGroups() async => [
        {'id': 'g-1', 'name': 'Unity Group', 'meeting_day': 'Wednesday'},
      ];

  @override
  Future<Map<String, dynamic>> getOriginationBusinessDate() async => {
        'business_date': '2026-11-25',
        'is_open': true,
        'open_reason': 'Working Day',
      };

  @override
  Future<Map<String, dynamic>> getPendingDisbursements() async => {
        'is_open': true,
        'can_authorize': false,
        'pending_loans': [
          {
            'loan_id': 'ln-p1',
            'client_name': 'Amina Bello',
            'client_code': 'CL-001',
            'group_name': 'Unity Group',
            'loan_product': '12-Week Cash',
            'loan_amount': 100000.0,
            'date': '2026-11-25',
            'credit_officer': 'Ada Obi',
            'asset_summary': '—',
          },
        ],
      };

  @override
  Future<Map<String, dynamic>> getBranchAssetCatalog({
    String? branchId,
    String? category,
    String? search,
    bool inStockOnly = false,
  }) async =>
      {
        'branch_name': 'Ikeja Branch',
        'summary': {'total_units_available': 3},
        'categories': [],
        'items': [],
      };

  @override
  Future<Map<String, dynamic>> getCollectionSheet({
    String? groupName,
    String? date,
  }) async =>
      {
        'date': '2026-11-25',
        'is_open': true,
        'open_reason': 'Working Day',
        'available_groups': ['Unity Group'],
        'group_name': 'Unity Group',
        'meeting_day': 'Wednesday',
        'group_meeting_day': 'Wednesday',
        'is_group_meeting_today': true,
        'group_savings_balance': 40000.0,
        'members': [
          {
            'client_id': 'c-1',
            'client_code': 'CL-001',
            'client_name': 'Amina Bello',
            'loan_id': 'ln-1',
            'has_active_loan': true,
            'expected_repayment': 10000.0,
            'remaining_balance': 50000.0,
            'product': '12-Week Cash',
            'repayment_paid': 0.0,
            'savings_deposited': 0.0,
          },
        ],
      };

  @override
  Future<Map<String, dynamic>> getSingleClientOptions({String? date}) async => {
        'date': '2026-11-25',
        'is_open': true,
        'open_reason': 'Working Day',
        'clients': [
          {
            'client_id': 'c-1',
            'client_code': 'CL-001',
            'client_name': 'Amina Bello',
            'group_name': 'Unity Group',
            'eligible_loans': [
              {
                'loan_id': 'ln-1',
                'product': '12-Week Cash',
                'expected_repayment': 10000.0,
                'remaining_balance': 50000.0,
              },
            ],
          },
        ],
      };

  @override
  Future<Map<String, dynamic>> getCollectionsHistory({
    String? date,
    String? search,
    String? officer,
  }) async =>
      {
        'total_repayments': 50000.0,
        'paid_repayments_count': 5,
        'not_paid_repayments_count': 0,
        'total_savings': 10000.0,
        'savings_deposits_count': 5,
        'grand_total_cash': 60000.0,
        'groups': [
          {
            'group_name': 'Unity Group',
            'total_repayment': 50000.0,
            'member_savings': 10000.0,
            'group_savings': 0.0,
            'total_savings': 10000.0,
            'grand_total': 60000.0,
            'paying_members_count': 5,
          },
        ],
        'repayments': [],
        'savings': [],
        'fees': [],
        'reversed_records': [
          {
            'type': 'Savings',
            'client': 'Amina Bello',
            'amount': 2000.0,
            'ref_id': 'REV-1',
            'reason': 'Duplicate entry',
          },
        ],
        'eod_summary': <String, dynamic>{},
        'eod_log': [],
      };

  @override
  Future<Map<String, dynamic>> getIndividualWithdrawalOptions() async => {
        'groups': ['All Groups', 'Unity Group'],
        'all_groups': [
          {'group_id': 'g-1', 'name': 'Unity Group'},
        ],
        'clients': [
          {
            'client_id': 'c-1',
            'client_code': 'CL-001',
            'name': 'Amina Bello',
            'group_name': 'Unity Group',
            'savings_balance': 25000.0,
            'eligible_loans': [],
          },
        ],
      };

  @override
  Future<Map<String, dynamic>> getDailyWithdrawals({
    String? date,
    bool showAll = false,
    String? category,
    String? search,
  }) async =>
      {
        'kpis': {
          'total_withdrawn': 25000.0,
          'loan_fees_deducted': 8000.0,
          'cash_bank_paid': 17000.0,
          'debt_fee_offsets': 0.0,
          'laps_reserved': 0.0,
          'waiting_for_approval_count': 0,
          'waiting_for_approval_amount': 0.0,
        },
        'all_records': [
          {
            'date': '2026-11-25',
            'client_name': 'Amina Bello',
            'client_code': 'CL-001',
            'group': 'Unity Group',
            'category': 'Cash Withdrawal',
            'amount': 17000.0,
            'reference': 'WD-1',
            'status': 'APPROVED',
          },
        ],
        'loan_fee_deductions': [
          {
            'date': '2026-11-25',
            'client_name': 'Amina Bello',
            'client_code': 'CL-001',
            'loan_ref': 'LN-1',
            'interest_deducted': 6000.0,
            'gap_fee_deducted': 2000.0,
            'total_deducted': 8000.0,
            'status': 'SETTLED',
          },
        ],
        'cash_bank_payouts': [
          {
            'date': '2026-11-25',
            'client_name': 'Amina Bello',
            'group': 'Unity Group',
            'payment_type': 'Bank Transfer',
            'amount': 17000.0,
            'reference': 'WD-1',
          },
        ],
        'my_requests': [],
      };

  @override
  Future<Map<String, dynamic>> getCoCashbook({
    String? dateStr,
    String? officer,
  }) async =>
      {
        'is_open': true,
        'open_reason': 'Working Day',
        'can_select_officer': false,
        'officers': [],
        'officer': 'co_1',
        'branch': 'Ikeja Branch',
        'date': '2026-11-25',
        'inflows': {'opening_balance': 25000.0, 'rep_12_weeks': 50000.0},
        'outflows': {'bank_deposit': 20000.0, 'office_expenses': 2500.0},
        'total_inflows': 75000.0,
        'total_outflows': 22500.0,
        'closing_balance': 52500.0,
        'tally': {'not_paid_count': 0, 'not_paid_list': []},
        'reversal_options': [],
        'submitted_reversals': [],
      };

  @override
  Future<List<dynamic>> getClientFees({String? dateStr, String? officer}) async => [];

  @override
  Future<Map<String, dynamic>> getPortfolioData({
    String? branch,
    String? officer,
    String? group,
    String? product,
    String? timePeriod,
    String? startDate,
    String? endDate,
  }) async =>
      {
        'summary': {
          'active_clients': 12,
          'total_savings_balance': 240000.0,
          'total_active_credit': 600000.0,
          'total_outstanding_balance': 350000.0,
          'par': '1.2%',
          'repayment_rate': '98.8%',
        },
        'category_summary': {
          '12_week': {
            'total_count': 12,
            'active_credit': 600000.0,
            'outstanding_balance': 350000.0,
            'cash_count': 12,
            'asset_count': 0,
          },
        },
        'group_matrix': [
          {
            'Group Name': 'Unity Group',
            'Meeting Day': 'Wednesday',
            '12W Cash': 12,
            '12W Asset': 0,
            '24W Cash': 0,
            '24W Asset': 0,
            'Daily': 0,
            'Monthly': 0,
            'Total Active Loans': 12,
            'Total Active Credit': 600000.0,
            'Total Outstanding Balance': 350000.0,
          },
        ],
        'client_table': [
          {
            'Client Code': 'CL-001',
            'Client Name': 'Amina Bello',
            'Group': 'Unity Group',
            'Loan Product': '12-Week Cash',
            'Savings Balance': 25000.0,
            'Active Loan': 112000.0,
            'Outstanding Balance': 62000.0,
            'Status': 'Active',
            'Lifecycle Status': 'On Loan',
          },
        ],
        'group_table': [],
        'payoff_excess_table': [],
        'overdue_recovery_table': [],
        'filter_options': {
          'available_branches': ['All', 'Ikeja Branch'],
          'available_officers': ['All', 'co_1'],
          'available_groups': ['All', 'Unity Group'],
          'available_products': ['All', '12-Week Cash'],
        },
      };

  @override
  Future<Map<String, dynamic>> getClientDossier(String clientCode) async => {
        'customer_info': <String, dynamic>{
          'name': 'Amina Bello',
          'client_code': clientCode,
          'group_name': 'Unity Group',
        },
        'guarantor_info': <String, dynamic>{},
        'executive_banner': <String, dynamic>{
          'total_active_credit': 112000.0,
          'outstanding_balance': 62000.0,
          'savings_balance': 25000.0,
          'account_status': 'On Loan',
        },
        'loan_schedule': [
          {
            'installment_number': 1,
            'product_name': '12-Week Cash',
            'due_date': '2026-11-25',
            'principal_due': 8333.0,
            'interest_due': 1667.0,
            'total_due': 10000.0,
            'paid_amount': 10000.0,
            'remaining_due': 0.0,
            'status': 'Paid',
          },
          {
            'installment_number': 2,
            'product_name': '12-Week Cash',
            'due_date': '2026-12-02',
            'principal_due': 8333.0,
            'interest_due': 1667.0,
            'total_due': 10000.0,
            'paid_amount': 0.0,
            'remaining_due': 10000.0,
            'status': 'Pending',
          },
        ],
        'loan_history': <dynamic>[],
        'repayment_ledger': <dynamic>[],
        'savings_ledger': <dynamic>[],
      };
}

void _assertCleanUi(WidgetTester tester) {
  expect(tester.takeException(), isNull);
  final emojiPat = RegExp(
    r'[\u{1F300}-\u{1FAFF}\u{2600}-\u{26FF}\u{2700}-\u{27BF}]',
    unicode: true,
  );
  final rulePat = RegExp(r'\b(BIA-|BR-|FP-|Account 1000|Account 1050|Account 1200)\b');
  for (final w in tester.allWidgets) {
    if (w is Text && w.data != null) {
      expect(emojiPat.hasMatch(w.data!), isFalse, reason: 'Emoji found: ${w.data}');
      expect(rulePat.hasMatch(w.data!), isFalse, reason: 'Internal code found: ${w.data}');
    }
  }
}

Future<void> _pump(
  WidgetTester tester, {
  required Widget child,
  required Size size,
  List<Override> extraOverrides = const [],
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  final conn = _OnlineConn();
  final db = OfflineDatabaseService(useMemoryStore: true);
  final apiClient = ApiClient(
    connectivityService: conn,
    offlineDb: db,
    adapter: _NoopAdapter(),
    isWebOverride: false,
  );
  final coApi = _Phase2CoApi(apiClient);
  final user = AuthUser(
    id: 'co-1',
    username: 'co_1',
    fullName: 'Ada Obi',
    role: 'Credit Officer',
    branch: 'Ikeja Branch',
    branchId: 'br-ikeja',
    assignedBranches: ['Ikeja Branch'],
    assignedBranchIds: ['br-ikeja'],
  );

  await tester.pumpWidget(
    ProviderScope(
      key: UniqueKey(),
      overrides: [
        connectivityServiceProvider.overrideWithValue(conn),
        offlineDatabaseServiceProvider.overrideWithValue(db),
        apiClientProvider.overrideWithValue(apiClient),
        coApiServiceProvider.overrideWithValue(coApi),
        authControllerProvider.overrideWith((_) => _FakeAuth(user, apiClient, db)),
        themeControllerProvider.overrideWith((_) => ThemeController(autoLoad: false)),
        activeCoPageProvider.overrideWith((_) => 'Dashboard'),
        selectedCollectionGroupProvider.overrideWith((_) => null),
        ...extraOverrides,
      ],
      child: MaterialApp(
        theme: IcareTheme.lightTheme,
        home: Scaffold(
          body: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            child: child,
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  _assertCleanUi(tester);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('CoDashboardScreen mobile (360px/390px) hides Operational Date box, shows short date + 4 quick actions; desktop (1280px) retains full layout', (tester) async {
    for (final size in const [Size(360, 800), Size(390, 844)]) {
      await _pump(tester, child: const CoDashboardScreen(), size: size);
      expect(find.textContaining('Operational Date:', findRichText: true), findsNothing);
      expect(find.text('Wed, 25 Nov'), findsOneWidget);
      for (final label in const ['Collect', 'Cashbook', 'Withdraw', 'New Loan']) {
        expect(find.text(label), findsOneWidget);
      }
      expect(find.text('OPERATIONAL HUB'), findsNothing);
      for (final label in const ['Meetings', 'Stats', 'Cash', 'Alerts']) {
        expect(find.text(label), findsOneWidget);
      }
      expect(find.byType(IcareDataTable), findsNothing);
    }

    await _pump(tester, child: const CoDashboardScreen(), size: const Size(1280, 900));
    expect(find.textContaining('Operational Date:', findRichText: true), findsOneWidget);
    expect(find.text('Live Ledger'), findsOneWidget);
    expect(find.byType(IcareDataTable), findsWidgets);
  });

  testWidgets('DailyCollectionsScreen mobile hides fee paragraph & history charts and shows Total Collected + Review & Submit bar', (tester) async {
    await _pump(tester, child: const DailyCollectionsScreen(), size: const Size(360, 800));
    expect(find.text('Daily Collections'), findsNothing);
    expect(find.text('Total Collected'), findsOneWidget);
    expect(find.text('Review & Submit'), findsOneWidget);
    expect(find.text('Select Solidarity Group'), findsNothing);

    await _pump(
      tester,
      child: const DailyCollectionsScreen(),
      size: const Size(390, 844),
      extraOverrides: [
        collectionsModeProvider.overrideWith((_) => 'Single Client Quick Entry'),
      ],
    );
    expect(
      find.textContaining('Record App Fee, Pass Book, Misc Fee'),
      findsNothing,
    );
    expect(find.text('Credit Form / App Fee (₦)'), findsOneWidget);

    await _pump(
      tester,
      child: const DailyCollectionsScreen(),
      size: const Size(390, 844),
      extraOverrides: [collectionsTabProvider.overrideWith((_) => 1)],
    );
    expect(find.byType(BarChart), findsNothing);
    expect(find.byType(PieChart), findsNothing);
  });

  testWidgets('WithdrawalOperationsScreen hides charts & DataTable across all 3 tabs on 360px/640px; desktop keeps them', (tester) async {
    for (final size in const [Size(360, 800), Size(640, 900)]) {
      await _pump(tester, child: const WithdrawalOperationsScreen(), size: size);
      await tester.ensureVisible(find.text('Daily Withdrawals').first);
      await tester.tap(find.text('Daily Withdrawals').first);
      await tester.pumpAndSettle();
      _assertCleanUi(tester);

      expect(find.byType(BarChart), findsNothing);
      expect(find.byType(PieChart), findsNothing);
      expect(find.byType(IcareDataTable), findsNothing);

      await tester.ensureVisible(find.textContaining('Loan Fee Deductions').first);
      await tester.tap(find.textContaining('Loan Fee Deductions').first);
      await tester.pumpAndSettle();
      _assertCleanUi(tester);
      expect(find.byType(IcareDataTable), findsNothing);
      expect(find.textContaining('markup interest and gap fees'), findsNothing);

      await tester.ensureVisible(find.textContaining('Cash & Bank Payouts').first);
      await tester.tap(find.textContaining('Cash & Bank Payouts').first);
      await tester.pumpAndSettle();
      _assertCleanUi(tester);
      expect(find.byType(IcareDataTable), findsNothing);
    }

    await _pump(tester, child: const WithdrawalOperationsScreen(), size: const Size(1280, 900));
    await tester.ensureVisible(find.text('Daily Withdrawals').first);
    await tester.tap(find.text('Daily Withdrawals').first);
    await tester.pumpAndSettle();
    _assertCleanUi(tester);
    expect(find.byType(BarChart), findsOneWidget);
    expect(find.byType(PieChart), findsOneWidget);
    expect(find.byType(IcareDataTable), findsOneWidget);
  });

  testWidgets('DailyCashbookScreen mobile shows 2x2 KPI grid & quick action buttons without charts; desktop retains charts & subtitle', (tester) async {
    for (final size in const [Size(360, 800), Size(390, 844)]) {
      await _pump(tester, child: const DailyCashbookScreen(), size: size);
      expect(find.byType(BarChart), findsNothing);
      expect(find.byType(PieChart), findsNothing);
      expect(find.descendant(of: find.byType(IcareMetricCard), matching: find.text('OPENING')), findsOneWidget);
      expect(find.descendant(of: find.byType(IcareMetricCard), matching: find.text('INFLOWS')), findsOneWidget);
      expect(find.descendant(of: find.byType(IcareMetricCard), matching: find.text('OUTFLOWS')), findsOneWidget);
      expect(find.descendant(of: find.byType(IcareMetricCard), matching: find.text('CLOSING')), findsOneWidget);
      expect(find.text('Record Deposit'), findsOneWidget);
      expect(find.text('Request Expense'), findsOneWidget);
    }

    await _pump(tester, child: const DailyCashbookScreen(), size: const Size(1280, 900));
    expect(find.text('Primary Vault Ledger'), findsOneWidget);
    expect(find.byType(BarChart), findsOneWidget);
    expect(find.byType(PieChart), findsOneWidget);
  });

  testWidgets('LoanOriginationScreen hides helper copy, chart & table on 360px/640px; desktop keeps them', (tester) async {
    for (final size in const [Size(360, 800), Size(640, 900)]) {
      await _pump(tester, child: const LoanOriginationScreen(), size: size);
      expect(
        find.text('Provide client legal identification and contact details.'),
        findsNothing,
      );
      await tester.ensureVisible(find.textContaining('Pending Disbursements').first);
      await tester.tap(find.textContaining('Pending Disbursements').first);
      await tester.pumpAndSettle();
      _assertCleanUi(tester);
      expect(find.byType(BarChart), findsNothing);
      expect(find.byType(PieChart), findsNothing);
      expect(find.byType(IcareDataTable), findsNothing);
    }

    await _pump(tester, child: const LoanOriginationScreen(), size: const Size(1280, 900));
    expect(
      find.text('Provide client legal identification and contact details.'),
      findsOneWidget,
    );
    await tester.ensureVisible(find.textContaining('Pending Disbursements').first);
    await tester.tap(find.textContaining('Pending Disbursements').first);
    await tester.pumpAndSettle();
    _assertCleanUi(tester);
    expect(find.byType(BarChart), findsOneWidget);
    expect(find.byType(PieChart), findsOneWidget);
    expect(find.byType(IcareDataTable), findsOneWidget);
  });

  testWidgets('PortfolioOverviewScreen renders zero DataTables on mobile across Directory, Products Matrix & Loan Schedule dossier', (tester) async {
    await _pump(tester, child: const PortfolioOverviewScreen(), size: const Size(360, 800));
    expect(find.byType(DataTable), findsNothing);

    await tester.ensureVisible(find.text('Products').first);
    await tester.tap(find.text('Products').first);
    await tester.pumpAndSettle();
    _assertCleanUi(tester);
    expect(find.byType(BarChart), findsNothing);
    expect(find.byType(PieChart), findsNothing);
    expect(find.text('Group-by-Product Distribution Matrix'), findsOneWidget);
    expect(find.text('Matrix'), findsNothing);
    expect(find.byType(DataTable), findsNothing);

    await _pump(
      tester,
      child: const ClientDossierScreen(),
      size: const Size(390, 844),
      extraOverrides: [
        selectedClientCodeProvider.overrideWith((_) => 'CL-001'),
        clientDossierSubTabProvider.overrideWith((_) => 'Loan Schedule'),
      ],
    );
    expect(find.text('#1 · 12-Week Cash'), findsOneWidget);
    expect(find.text('#2 · 12-Week Cash'), findsOneWidget);
    expect(find.byType(DataTable), findsNothing);
  });
}
