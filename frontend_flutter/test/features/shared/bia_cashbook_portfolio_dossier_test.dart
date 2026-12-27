import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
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
import 'package:frontend_flutter/core/widgets/icare_grouped_list_card.dart';
import 'package:frontend_flutter/features/am/data/models/am_dashboard_models.dart';
import 'package:frontend_flutter/features/am/presentation/am_dashboard_screen.dart';
import 'package:frontend_flutter/features/bm/data/models/bm_dashboard_models.dart';
import 'package:frontend_flutter/features/bm/presentation/bm_dashboard_screen.dart';
import 'package:frontend_flutter/features/co/data/datasources/co_api_service.dart';
import 'package:frontend_flutter/features/co/presentation/client_dossier_screen.dart';
import 'package:frontend_flutter/features/co/presentation/daily_cashbook_screen.dart';
import 'package:frontend_flutter/features/co/presentation/portfolio_overview_screen.dart';
import 'package:frontend_flutter/features/onboarding/data/onboarding_api_service.dart';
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

class _StaticAuth extends AuthController {
  _StaticAuth(AuthUser user, ApiClient client, OfflineDatabaseService db)
      : super(client, db, _MemStorage(), false) {
    state = AuthStateAuthenticated(user: user, token: 'bia-test-token');
  }
}

Map<String, dynamic> _richDossierPayload(String clientCode) => {
      'customer_info': <String, dynamic>{
        'name': 'Chinedu Okafor',
        'client_code': clientCode,
        'group_name': 'Unity Group',
        'officer_name': 'Ada Obi',
        'branch_name': 'Ikeja Branch',
        'phone': '08030001122',
        'address': '14 Allen Avenue, Ikeja',
        'occupation': 'Wholesale Trader',
        'registration_date': '2026-01-12',
        'bvn_verified': true,
      },
      'guarantor_info': <String, dynamic>{
        'name': 'Seyi Adeyemi',
        'phone': '08039994455',
        'relationship': 'Business Partner',
        'address': '22 Toyin Street, Ikeja',
      },
      'executive_banner': <String, dynamic>{
        'total_active_credit': 150000.0,
        'outstanding_balance': 62500.0,
        'savings_balance': 35000.0,
        'account_status': 'On Loan',
        'expected_installment': 12500.0,
      },
      'loan_history': [
        {
          'loan_id': 'ln-1',
          'product_name': '12-Week Cash',
          'principal_amount': 120000.0,
          'total_repayable': 150000.0,
          'amount_paid': 87500.0,
          'outstanding_balance': 62500.0,
          'disbursement_date': '2026-10-01',
          'maturity_date': '2026-12-24',
          'status': 'Active',
        },
      ],
      'loan_schedule': [
        {
          'installment_number': 1,
          'product_name': '12-Week Cash',
          'due_date': '2026-11-25',
          'principal_due': 10000.0,
          'interest_due': 2500.0,
          'total_due': 12500.0,
          'paid_amount': 12500.0,
          'remaining_due': 0.0,
          'status': 'Paid',
        },
        {
          'installment_number': 2,
          'product_name': '12-Week Cash',
          'due_date': '2026-12-02',
          'principal_due': 10000.0,
          'interest_due': 2500.0,
          'total_due': 12500.0,
          'paid_amount': 0.0,
          'remaining_due': 12500.0,
          'status': 'Pending',
        },
      ],
      'repayment_ledger': [
        {
          'id': 'rep-1',
          'payment_date': '2026-11-25',
          'amount_paid': 12500.0,
          'expected_amount': 12500.0,
          'excess_amount': 0.0,
          'payment_method': 'Cash',
          'officer_name': 'Ada Obi',
          'status': 'Posted',
        },
      ],
      'savings_ledger': [
        {
          'id': 'sav-1',
          'transaction_date': '2026-11-25',
          'transaction_type': 'Deposit',
          'amount': 5000.0,
          'balance_after': 35000.0,
          'description': 'Weekly mandatory deposit',
          'status': 'Posted',
        },
      ],
      'collection_compliance': <String, dynamic>{
        'compliance_rate': 91.7,
        'total_meetings': 12,
        'paid_on_time': 10,
        'partial_payments': 1,
        'missed_meetings': 1,
        'compliance_table': [
          {
            'meeting_date': '2026-11-25',
            'expected': 12500.0,
            'paid': 12500.0,
            'shortfall': 0.0,
            'status': 'Paid',
          },
          {
            'meeting_date': '2026-11-18',
            'expected': 12500.0,
            'paid': 0.0,
            'shortfall': 12500.0,
            'status': 'Missed',
          },
        ],
      },
      'risk_rating': <String, dynamic>{
        'tier': 'Low Risk',
        'score': 86,
        'recommendation': 'Eligible for repeat credit review',
        'on_time_rate': 91.7,
        'overdue_count': 0,
        'savings_ratio': 56.0,
        'completed_loans': 2,
      },
      'credit_history': <String, dynamic>{
        'historical_missed_count': 1,
        'past_defaulter_flags': 0,
        'recovered_count': 1,
        'qualification_action': 'STANDARD',
      },
      'overdue_recovery_history': [
        {
          'recovery_date': '2026-11-20',
          'overdue_before': 12500.0,
          'recovered_amount': 12500.0,
          'overdue_after': 0.0,
          'recovery_type': 'Full Recovery',
          'notes': 'Cleared prior week arrears',
        },
      ],
      'lifecycle_status': <String, dynamic>{
        'current_status': 'On Loan',
        'can_transition': true,
        'history': [
          {
            'changed_at': '2026-10-01',
            'from_status': 'Registered',
            'to_status': 'On Loan',
            'reason': 'Loan disbursed',
            'changed_by': 'bm_ikeja',
          },
        ],
      },
      'audit_trail': [
        {
          'timestamp': '2026-11-25 10:15',
          'action': 'Repayment Posted',
          'actor': 'Ada Obi',
          'details': 'Installment 1 collected in cash',
        },
      ],
    };

class _FakeBiaCoApi extends CoApiService {
  _FakeBiaCoApi(super.client);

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
        // Intentionally inject legacy key to verify CO UI never renders it.
        'outflows': {
          'bank_deposit': 20000.0,
          'office_expenses': 2500.0,
          'contingency_out': 99999.0,
        },
        'total_inflows': 75000.0,
        'total_outflows': 22500.0,
        'closing_balance': 52500.0,
        'tally': {'not_paid_count': 0, 'not_paid_list': []},
        'reversal_options': [],
        'submitted_reversals': [],
      };

  @override
  Future<List<dynamic>> getClientFees({String? dateStr, String? officer}) async =>
      const [];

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
          'active_loans_count': 12,
          'total_savings_balance': 240000.0,
          'total_active_credit': 600000.0,
          'total_outstanding_balance': 350000.0,
          'total_actual_collection': 145000.0,
          'par': '1.2%',
          'repayment_rate': '98.8%',
          'overdue': {'count': 1, 'amount': 12500.0},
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
        'client_codes': ['IKJ-0041', 'IKJ-0042'],
        'client_lookup': {
          'IKJ-0041': 'Chinedu Okafor',
          'IKJ-0042': 'Amina Bello',
        },
        'client_table': [
          {
            'Client Code': 'IKJ-0041',
            'Client Name': 'Chinedu Okafor',
            'Group': 'Unity Group',
            'Loan Product': '12-Week Cash',
            'Savings Balance': 35000.0,
            'Active Loan': 150000.0,
            'Outstanding Balance': 62500.0,
            'Overdue Amount': 0.0,
            'Status': 'Active',
            'Lifecycle Status': 'On Loan',
          },
          {
            'Client Code': 'IKJ-0042',
            'Client Name': 'Amina Bello',
            'Group': 'Unity Group',
            'Loan Product': '12-Week Cash',
            'Savings Balance': 25000.0,
            'Active Loan': 112000.0,
            'Outstanding Balance': 62000.0,
            'Overdue Amount': 12500.0,
            'Missed Meetings': 1,
            'Status': 'Overdue',
            'Lifecycle Status': 'On Loan',
          },
        ],
        'group_table': [
          {
            'Group Name': 'Unity Group',
            'Total Clients': 2,
            'Total Savings Balance': 60000.0,
            'Total Active Loan': 262000.0,
            'Total Outstanding Balance': 124500.0,
            'Total Fixed Repayment': 22500.0,
            'Total Paid': 137500.0,
          },
        ],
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
  Future<List<dynamic>> getIncomingTransfers({String? branchId}) async => const [];

  @override
  Future<Map<String, dynamic>> getClientDossier(String clientCode) async =>
      _richDossierPayload(clientCode);
}

BmDashboardDataModel _buildBmData() => BmDashboardDataModel(
      branchName: 'Ikeja Branch',
      businessDate: '2026-11-26',
      meetingDay: 'Thursday',
      isClosed: false,
      closureReason: '',
      unclosedPreviousDates: const [],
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
      officerCollectionStatus: const [],
      pendingLoans: [
        PendingLoanApprovalModel(
          loanId: 'ln-1',
          clientName: 'Chinedu Okafor',
          clientCode: 'IKJ-0041',
          officer: 'Ada Obi',
          loanProduct: '12-Week Cash',
          loanAmount: 150000.0,
          disbursementDate: '2026-11-26',
        ),
      ],
      pendingWithdrawals: const [],
      pendingCorrections: const [],
    );

AmDashboardDataModel _buildAmData() => AmDashboardDataModel(
      regionalSummary: RegionalSummaryModel(
        areaName: 'Area 1',
        businessDate: '2026-11-25',
        branchesCount: 1,
        openBranchesCount: 1,
        activeClients: 185,
        activeCredit: 1200000.0,
        outstandingPortfolio: 800000.0,
        totalSavings: 450000.0,
        todayExpected: 200000.0,
        todayCollected: 190000.0,
        compliancePct: 95.0,
        vaultCashAcct1000: 460000.0,
        par: '1.8%',
        defaultersCount: 1,
        assignedBranches: const ['Ikeja Branch'],
      ),
      branchPerformance: [
        BranchPerformanceItemModel(
          branchId: 'br-ikeja',
          branchName: 'Ikeja Branch',
          bmName: 'Adebayo T.',
          isClosed: false,
          closureReason: '',
          expectedCollection: 200000.0,
          collected: 190000.0,
          outstandingToday: 10000.0,
          compliancePct: 95.0,
          vaultCashAcct1000: 460000.0,
          par: '1.8%',
          defaultersCount: 1,
          cashVariance: 0.0,
          eodStatus: 'PENDING',
          operationalStatus: 'Operational',
        ),
      ],
      approvalsHub: AreaApprovalsHubModel(
        pendingHighValueLoans: [
          PendingHighValueLoanItemModel(
            loanId: 'ln-high-1',
            branchId: 'br-ikeja',
            branchName: 'Ikeja Branch',
            clientId: 'cl-1',
            clientName: 'Chinedu Okafor',
            clientCode: 'IKJ-0041',
            officer: 'Tunde B.',
            loanProduct: 'SME Capital Loan',
            loanAmount: 450000.0,
            applicationDate: '2026-11-25',
            escalationReason: 'Above Branch Limit (> ₦300k)',
          ),
        ],
        pendingBranchTransfers: const [],
        pendingBranchEods: const [],
        pendingBranchReversals: const [],
        canLockArea: false,
      ),
    );

void _assertCleanUi(WidgetTester tester) {
  expect(tester.takeException(), isNull);
  final emojiPat = RegExp(
    r'[\u{1F300}-\u{1FAFF}\u{2600}-\u{26FF}\u{2700}-\u{27BF}]',
    unicode: true,
  );
  final rulePat =
      RegExp(r'\b(BIA-|BR-|FP-|PROJ-|Account 1000|Account 1050|Account 1200)\b');
  for (final w in tester.allWidgets) {
    if (w is Text && w.data != null) {
      expect(emojiPat.hasMatch(w.data!), isFalse,
          reason: 'Emoji found in UI: ${w.data}');
      expect(rulePat.hasMatch(w.data!), isFalse,
          reason: 'Internal code found in UI: ${w.data}');
    }
  }
}

Future<ProviderContainer> _pumpWithRole(
  WidgetTester tester, {
  required Widget child,
  required String role,
  required Size size,
  ThemeMode themeMode = ThemeMode.light,
  bool wrapInScroll = true,
  List<Override> extraOverrides = const [],
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  SharedPreferences.setMockInitialValues({});
  final conn = _OnlineConn();
  final db = OfflineDatabaseService(
    useMemoryStore: true,
    userId: 'user-1',
    branchId: 'br-ikeja',
  );
  final apiClient = ApiClient(
    baseUrl: 'http://localhost',
    connectivityService: conn,
    offlineDb: db,
    adapter: _NoopAdapter(),
  );
  final user = AuthUser(
    id: 'user-1',
    username: 'test_${role.toLowerCase().replaceAll(' ', '_')}',
    fullName: 'Ada Obi',
    role: role,
    branch: 'Ikeja Branch',
    branchId: 'br-ikeja',
  );
  final coApi = _FakeBiaCoApi(apiClient);
  final overrides = <Override>[
    connectivityServiceProvider.overrideWithValue(conn),
    offlineDatabaseServiceProvider.overrideWithValue(db),
    apiClientProvider.overrideWithValue(apiClient),
    authControllerProvider.overrideWith((_) => _StaticAuth(user, apiClient, db)),
    themeControllerProvider
        .overrideWith((_) => ThemeController(autoLoad: false)),
    coApiServiceProvider.overrideWithValue(coApi),
    ...extraOverrides,
  ];

  final key = GlobalKey();
  await tester.pumpWidget(
    ProviderScope(
      key: UniqueKey(),
      overrides: overrides,
      child: MaterialApp(
        theme: IcareTheme.lightTheme,
        darkTheme: IcareTheme.darkTheme,
        themeMode: themeMode,
        home: KeyedSubtree(
          key: key,
          child: wrapInScroll
              ? Scaffold(
                  body: SingleChildScrollView(
                    padding: const EdgeInsets.all(12),
                    child: child,
                  ),
                )
              : child,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return ProviderScope.containerOf(key.currentContext!);
}

void main() {
  testWidgets(
      'BIA-CO-CASHBOOK-001: DailyCashbookScreen never renders Contingency Out at 360px or 1280px',
      (tester) async {
    for (final size in [const Size(360, 800), const Size(1280, 900)]) {
      await _pumpWithRole(
        tester,
        child: const DailyCashbookScreen(),
        role: 'CO',
        size: size,
      );
      expect(find.textContaining('Contingency Out'), findsNothing);
      expect(find.textContaining('99,999'), findsNothing);
      _assertCleanUi(tester);
    }
  });

  testWidgets(
      'BIA-CO-PORTFOLIO-001: PortfolioOverviewScreen cleans duplicate tabs, modernizes hero/list, and routes client taps to Client Dossier',
      (tester) async {
    final coContainer = await _pumpWithRole(
      tester,
      child: const PortfolioOverviewScreen(),
      role: 'CO',
      size: const Size(360, 800),
    );
    expect(find.text('Overdues & Recoveries'), findsNothing);
    expect(find.text('Client Dossier & Inquiry'), findsNothing);
    expect(find.text('Incoming'), findsNothing);
    expect(find.text('PORTFOLIO EXECUTIVE PULSE'), findsOneWidget);

    final heroFinder = find.ancestor(
      of: find.text('PORTFOLIO EXECUTIVE PULSE'),
      matching: find.byWidgetPredicate(
        (w) =>
            w is Container &&
            w.decoration is BoxDecoration &&
            (w.decoration as BoxDecoration).gradient is LinearGradient,
      ),
    );
    expect(heroFinder, findsAtLeastNWidgets(1));
    expect(tester.getSize(heroFinder.first).height, lessThan(165.0));

    // Privacy toggle masks & unmasks balances
    await tester.tap(find.byKey(const Key('portfolio_hero_privacy_toggle')));
    await tester.pumpAndSettle();
    expect(find.text('••••••'), findsWidgets);
    await tester.tap(find.byKey(const Key('portfolio_hero_privacy_toggle')));
    await tester.pumpAndSettle();
    expect(find.text('••••••'), findsNothing);

    // Mobile directory uses grouped list and navigates to Client Dossier
    expect(find.byType(IcareGroupedListCard), findsAtLeastNWidgets(1));
    await tester.ensureVisible(find.text('Chinedu Okafor').first);
    await tester.tap(find.text('Chinedu Okafor').first);
    await tester.pumpAndSettle();
    expect(coContainer.read(selectedClientCodeProvider), 'IKJ-0041');
    expect(coContainer.read(activeCoPageProvider), 'Client Dossier');
    _assertCleanUi(tester);

    // Desktop CO also has no removed tabs
    await _pumpWithRole(
      tester,
      child: const PortfolioOverviewScreen(),
      role: 'CO',
      size: const Size(1280, 900),
    );
    expect(find.text('Overdues & Recoveries'), findsNothing);
    expect(find.text('Client Dossier & Inquiry'), findsNothing);
    _assertCleanUi(tester);

    // BM sees Portfolio & Incoming pills
    await _pumpWithRole(
      tester,
      child: const PortfolioOverviewScreen(),
      role: 'Branch Manager',
      size: const Size(390, 844),
    );
    expect(find.text('Portfolio'), findsOneWidget);
    expect(find.text('Incoming'), findsOneWidget);
    expect(find.text('Overdues & Recoveries'), findsNothing);
    expect(find.text('Client Dossier & Inquiry'), findsNothing);
    _assertCleanUi(tester);
  });

  testWidgets(
      'BIA-CO-PORTFOLIO-001: CoAppScaffold exposes Client Dossier to CO and BM only, blocking AM',
      (tester) async {
    // CO desktop sidebar includes Client Dossier
    await _pumpWithRole(
      tester,
      child: const CoAppScaffold(),
      role: 'CO',
      size: const Size(1280, 900),
      wrapInScroll: false,
      extraOverrides: [
        activeCoPageProvider.overrideWith((_) => 'Portfolio'),
      ],
    );
    expect(find.text('Client Dossier'), findsWidgets);

    // BM desktop sidebar includes Client Dossier
    await _pumpWithRole(
      tester,
      child: const CoAppScaffold(),
      role: 'Branch Manager',
      size: const Size(1280, 900),
      wrapInScroll: false,
      extraOverrides: [
        bmDashboardDataProvider.overrideWith((_) async => _buildBmData()),
        activeCoPageProvider.overrideWith((_) => 'Portfolio'),
      ],
    );
    expect(find.text('Client Dossier'), findsWidgets);

    // AM desktop sidebar excludes Client Dossier & direct navigation redirects safely away
    await _pumpWithRole(
      tester,
      child: const CoAppScaffold(),
      role: 'Area Manager',
      size: const Size(1280, 900),
      wrapInScroll: false,
      extraOverrides: [
        amDashboardDataProvider.overrideWith((_) async => _buildAmData()),
        amMonthlyWorkflowSubmissionsProvider.overrideWith((_) async => const []),
        adminOnboardingSessionsProvider.overrideWith((_) async => const []),
        activeCoPageProvider.overrideWith((_) => 'Client Dossier'),
      ],
    );
    expect(find.text('Client Dossier'), findsNothing);
    expect(find.byType(ClientDossierScreen), findsNothing);
    expect(find.byType(AmDashboardScreen), findsOneWidget);
  });

  testWidgets(
      'BIA-CO-PORTFOLIO-001: ClientDossierScreen renders all 9 redesigned sub-tabs cleanly on 360px Light, 390px Dark, and 1280px Light',
      (tester) async {
    const mobileLabels = [
      'Profile',
      'Loans',
      'Schedule',
      'Repayments',
      'Savings',
      'Compliance',
      'Risk',
      'Status',
      'Audit',
    ];

    for (final cfg in [
      (size: const Size(360, 800), mode: ThemeMode.light, isMobile: true),
      (size: const Size(390, 844), mode: ThemeMode.dark, isMobile: true),
      (size: const Size(1280, 900), mode: ThemeMode.light, isMobile: false),
    ]) {
      await _pumpWithRole(
        tester,
        child: const ClientDossierScreen(),
        role: 'CO',
        size: cfg.size,
        themeMode: cfg.mode,
        extraOverrides: [
          selectedClientCodeProvider.overrideWith((_) => 'IKJ-0041'),
          clientDossierSubTabProvider.overrideWith((_) => 'Customer Profile'),
        ],
      );

      if (cfg.isMobile) {
        await tester.tap(find.byKey(const Key('dossier_hero_privacy_toggle')));
        await tester.pumpAndSettle();
        expect(find.text('₦ ••••••'), findsOneWidget);
        expect(find.text('••••'), findsNWidgets(2));
        await tester.tap(find.byKey(const Key('dossier_hero_privacy_toggle')));
        await tester.pumpAndSettle();

        for (final lbl in mobileLabels) {
          final tabFinder = find.byKey(Key('dossier_subtab_${lbl.toLowerCase()}'));
          await tester.ensureVisible(tabFinder);
          await tester.tap(tabFinder);
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull,
              reason: 'Exception on tab "$lbl" at ${cfg.size}');
          expect(find.byType(DataTable), findsNothing,
              reason: 'Mobile ClientDossierScreen tab "$lbl" must not use DataTable');
          _assertCleanUi(tester);
        }

        // Open client picker sheet
        final switchBtn = find.byKey(const Key('dossier_switch_client_btn'));
        await tester.ensureVisible(switchBtn);
        await tester.tap(switchBtn);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('dossier_client_picker_search')), findsOneWidget);
        _assertCleanUi(tester);
      } else {
        expect(find.text('Chinedu Okafor'), findsWidgets);
        _assertCleanUi(tester);
      }
    }
  });

  testWidgets(
      'BIA-APPROVAL-DOSSIER-001: BM Loan Approval client click opens eligibility popup with Full Dossier CTA',
      (tester) async {
    for (final size in [const Size(390, 844), const Size(1280, 900)]) {
      await _pumpWithRole(
        tester,
        child: const BmDashboardScreen(),
        role: 'Branch Manager',
        size: size,
        extraOverrides: [
          bmDashboardDataProvider.overrideWith((_) async => _buildBmData()),
        ],
      );

      final clientBtn = find.byKey(const Key('bm_loan_client_btn_ln-1')).first;
      await tester.ensureVisible(clientBtn);
      await tester.tap(clientBtn);
      await tester.pumpAndSettle();

      expect(find.text('Risk & Eligibility'), findsOneWidget);
      await tester.ensureVisible(find.text('Collections').first);
      await tester.tap(find.text('Collections').first);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('eligibility_sheet_full_dossier_btn')), findsOneWidget);

      await tester.tap(find.byKey(const Key('eligibility_sheet_done_btn')));
      await tester.pumpAndSettle();
      expect(find.byType(BmDashboardScreen), findsOneWidget);
      _assertCleanUi(tester);
    }
  });

  testWidgets(
      'BIA-APPROVAL-DOSSIER-001: AM High-Value (> ₦300k) Loan Approval opens popup-only eligibility view without Full Dossier CTA',
      (tester) async {
    for (final size in [const Size(390, 844), const Size(1280, 900)]) {
      await _pumpWithRole(
        tester,
        child: const AmDashboardScreen(),
        role: 'Area Manager',
        size: size,
        extraOverrides: [
          amDashboardDataProvider.overrideWith((_) async => _buildAmData()),
          amMonthlyWorkflowSubmissionsProvider.overrideWith((_) async => const []),
          adminOnboardingSessionsProvider.overrideWith((_) async => const []),
        ],
      );

      await tester.ensureVisible(find.text('Supervisory Approvals').first);
      await tester.tap(find.text('Supervisory Approvals').first);
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.textContaining('High-Value Loans').first);
      await tester.tap(find.textContaining('High-Value Loans').first);
      await tester.pumpAndSettle();

      final clientBtn = find.byKey(const Key('am_loan_client_btn_ln-high-1')).first;
      await tester.ensureVisible(clientBtn);
      await tester.tap(clientBtn);
      await tester.pumpAndSettle();

      expect(find.text('Risk & Eligibility'), findsOneWidget);
      await tester.ensureVisible(find.text('Collections').first);
      await tester.tap(find.text('Collections').first);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('eligibility_sheet_full_dossier_btn')), findsNothing);

      await tester.tap(find.byKey(const Key('eligibility_sheet_done_btn')));
      await tester.pumpAndSettle();
      expect(find.byType(AmDashboardScreen), findsOneWidget);
      _assertCleanUi(tester);
    }
  });
}
