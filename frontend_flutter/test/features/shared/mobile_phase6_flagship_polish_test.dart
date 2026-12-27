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
import 'package:frontend_flutter/core/theme/icare_spacing.dart';
import 'package:frontend_flutter/core/theme/icare_theme.dart';
import 'package:frontend_flutter/core/theme/theme_controller.dart';
import 'package:frontend_flutter/core/widgets/icare_data_table.dart';
import 'package:frontend_flutter/core/widgets/icare_fintech_mobile_widgets.dart';
import 'package:frontend_flutter/core/widgets/icare_grouped_list_card.dart';
import 'package:frontend_flutter/core/widgets/icare_sheet_container.dart';
import 'package:frontend_flutter/core/widgets/icare_skeleton_loader.dart';
import 'package:frontend_flutter/features/bm/data/datasources/bm_api_service.dart';
import 'package:frontend_flutter/features/bm/data/datasources/master_cashbook_api_service.dart';
import 'package:frontend_flutter/features/bm/data/models/bm_dashboard_models.dart';
import 'package:frontend_flutter/features/bm/data/models/master_cashbook_models.dart';
import 'package:frontend_flutter/features/bm/presentation/bm_dashboard_screen.dart';
import 'package:frontend_flutter/features/bm/presentation/master_cashbook_screen.dart';
import 'package:frontend_flutter/features/co/data/datasources/co_api_service.dart';
import 'package:frontend_flutter/features/co/data/models/co_dashboard_models.dart';
import 'package:frontend_flutter/features/co/presentation/co_dashboard_screen.dart';
import 'package:frontend_flutter/features/co/presentation/daily_cashbook_screen.dart';
import 'package:frontend_flutter/features/co/presentation/daily_collections_screen.dart';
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
    state = AuthStateAuthenticated(user: user, token: 'phase6-token');
  }
}

class _Phase6CoApi extends CoApiService {
  _Phase6CoApi(super.client);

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
          {
            'group_name': 'Hope Traders',
            'Group Name': 'Hope Traders',
            'Meeting Day': 'Wednesday',
            'Clients Expected': 4,
            'Expected (₦)': 55000.0,
            'Collected (₦)': 55000.0,
            'Status': 'Completed',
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
  Future<Map<String, dynamic>> getCoCashbook({
    String? dateStr,
    String? officer,
  }) async =>
      {
        'date': '2026-11-25',
        'branch': 'Ikeja Branch',
        'officer': 'co_1',
        'is_open': true,
        'open_reason': 'Working Day',
        'inflows': {
          'opening_balance': 30000.0,
          'rep_12_weeks': 55000.0,
          'savings_deposit': 18000.0,
          'total_inflows': 103000.0,
        },
        'outflows': {
          'active_loan_12w': 50000.0,
          'total_outflows': 50000.0,
        },
        'opening_balance': 30000.0,
        'total_inflows': 103000.0,
        'total_outflows': 50000.0,
        'closing_balance': 53000.0,
        'difference': 0.0,
        'status': 'Balanced',
      };

  @override
  Future<List<dynamic>> getClientFees({
    String? dateStr,
    String? officer,
  }) async =>
      [];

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
            'is_meeting_today': true,
            'is_off_meeting_locked': false,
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
        'clients': [],
      };
}

class _Phase6BmApi extends BmApiService {
  _Phase6BmApi(super.client);

  @override
  Future<BmDashboardDataModel> getBmDashboardData({String? date}) async =>
      _bmDashboardData();

  @override
  Future<List<dynamic>> getPendingClientUpdates({String? branchId}) async => [];
}

class _Phase6MasterCashbookApi extends MasterCashbookApiService {
  _Phase6MasterCashbookApi(super.client);

  @override
  Future<MasterCashbookDailyData> getMasterCashbookDaily({
    String? date,
    String? branch,
  }) async =>
      const MasterCashbookDailyData(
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
          notPaidAmount: 0.0,
          notPaidCount: 0,
          notPaidClients: [],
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
      );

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
}

BmDashboardDataModel _bmDashboardData() => BmDashboardDataModel(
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
        bankBalance: 1250000.0,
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

void _assertGovernance(WidgetTester tester) {
  expect(tester.takeException(), isNull);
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

List<Override> _coOverrides() {
  final conn = _OnlineConn();
  final db = OfflineDatabaseService(useMemoryStore: true);
  final client = ApiClient(
    connectivityService: conn,
    offlineDb: db,
    adapter: _NoopAdapter(),
    isWebOverride: false,
  );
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
  return [
    connectivityServiceProvider.overrideWithValue(conn),
    offlineDatabaseServiceProvider.overrideWithValue(db),
    apiClientProvider.overrideWithValue(client),
    coApiServiceProvider.overrideWithValue(_Phase6CoApi(client)),
    authControllerProvider.overrideWith((_) => _FakeAuth(user, client, db)),
    themeControllerProvider.overrideWith((_) => ThemeController(autoLoad: false)),
    activeCoPageProvider.overrideWith((_) => 'Dashboard'),
    selectedCollectionGroupProvider.overrideWith((_) => null),
  ];
}

List<Override> _bmOverrides() {
  final conn = _OnlineConn();
  final db = OfflineDatabaseService(
    useMemoryStore: true,
    userId: 'bm_ikeja',
    branchId: 'br-ikeja',
  );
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
    role: 'Branch Manager',
    branch: 'Ikeja Branch',
    branchId: 'br-ikeja',
  );
  return [
    connectivityServiceProvider.overrideWithValue(conn),
    offlineDatabaseServiceProvider.overrideWithValue(db),
    apiClientProvider.overrideWithValue(client),
    authControllerProvider.overrideWith((_) => _FakeAuth(user, client, db)),
    themeControllerProvider.overrideWith((_) => ThemeController(autoLoad: false)),
    bmApiServiceProvider.overrideWithValue(_Phase6BmApi(client)),
    bmDashboardDataProvider.overrideWith((_) async => _bmDashboardData()),
    masterCashbookApiServiceProvider
        .overrideWithValue(_Phase6MasterCashbookApi(client)),
    activeCoPageProvider.overrideWith((_) => 'Dashboard'),
  ];
}

class _NoopHttpAdapter extends _NoopAdapter {}

Future<void> _pumpScreen(
  WidgetTester tester, {
  required Widget child,
  required Size size,
  required List<Override> overrides,
  ThemeMode themeMode = ThemeMode.light,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  await tester.pumpWidget(
    ProviderScope(
      key: UniqueKey(),
      overrides: overrides,
      child: MaterialApp(
        theme: IcareTheme.lightTheme,
        darkTheme: IcareTheme.darkTheme,
        themeMode: themeMode,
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
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('Mobile Phase 6 Flagship CO & BM Craft', () {
    for (final cfg in const [
      (Size(360, 800), ThemeMode.light),
      (Size(390, 844), ThemeMode.dark),
    ]) {
      testWidgets(
        'CO Hero Wallet (20px, 30px balance, privacy toggle), Quick Dock, and Grouped Feeds at ${cfg.$1.width.toInt()}px (${cfg.$2.name})',
        (tester) async {
          await _pumpScreen(
            tester,
            child: const CoDashboardScreen(),
            size: cfg.$1,
            overrides: _coOverrides(),
            themeMode: cfg.$2,
          );
          _assertGovernance(tester);

          // Hero card radius 20px + height < 195px
          final heroFinder = find
              .ancestor(
                of: find.text('PRIMARY VAULT CASH'),
                matching: find.byWidgetPredicate(
                  (w) =>
                      w is Container &&
                      w.decoration is BoxDecoration &&
                      (w.decoration as BoxDecoration).gradient is LinearGradient,
                ),
              )
              .first;
          final heroContainer = tester.widget<Container>(heroFinder);
          expect(
            (heroContainer.decoration as BoxDecoration).borderRadius,
            equals(IcareSpacing.roundedHeroMobile),
          );
          expect(tester.getSize(heroFinder).height, lessThan(195.0));

          // 30px ExtraBold balance + privacy toggle masks/unmasks
          final balanceText = tester.widget<Text>(
            find.descendant(
              of: heroFinder,
              matching: find.textContaining('89,000'),
            ),
          );
          expect(balanceText.style?.fontSize, equals(30.0));
          expect(balanceText.style?.fontWeight, equals(FontWeight.w800));

          await tester.tap(find.byKey(const Key('co_hero_privacy_toggle')));
          await tester.pumpAndSettle();
          expect(find.text('₦ ••••••'), findsOneWidget);
          expect(find.text('•••• / ••••'), findsOneWidget);

          await tester.tap(find.byKey(const Key('co_hero_privacy_toggle')));
          await tester.pumpAndSettle();
          expect(find.text('₦ ••••••'), findsNothing);

          // 4-column circular Quick Action Dock
          expect(find.byType(IcareQuickActionDock), findsOneWidget);
          for (final label in const ['Collect', 'Cashbook', 'Withdraw', 'New Loan']) {
            expect(find.text(label), findsOneWidget);
          }

          // Grouped inset list on Meetings & Attention
          expect(find.byType(IcareGroupedListCard), findsOneWidget);
          expect(find.byType(IcareGroupedListTile), findsNWidgets(2));

          final alertsTab = find.text('Alerts');
          await tester.ensureVisible(alertsTab);
          await tester.pumpAndSettle();
          await tester.tap(alertsTab);
          await tester.pumpAndSettle();
          expect(find.byType(IcareGroupedListCard), findsOneWidget);
          expect(find.text('Seyi Ade'), findsOneWidget);
          _assertGovernance(tester);
        },
      );

      testWidgets(
        'BM Hero Wallet, Quick Action Dock, Badge Switcher, Grouped Feeds & Confirm Sheet at ${cfg.$1.width.toInt()}px (${cfg.$2.name})',
        (tester) async {
          late ProviderContainer container;
          tester.view.physicalSize = cfg.$1;
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.reset);

          await tester.pumpWidget(
            ProviderScope(
              key: UniqueKey(),
              overrides: _bmOverrides(),
              child: Consumer(
                builder: (context, ref, _) {
                  container = ProviderScope.containerOf(context);
                  return MaterialApp(
                    theme: IcareTheme.lightTheme,
                    darkTheme: IcareTheme.darkTheme,
                    themeMode: cfg.$2,
                    home: const Scaffold(
                      body: SingleChildScrollView(
                        padding: EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                        child: BmDashboardScreen(),
                      ),
                    ),
                  );
                },
              ),
            ),
          );
          await tester.pumpAndSettle();
          _assertGovernance(tester);

          // Hero card 20px radius & 30px Vault Cash figure
          final heroFinder = find
              .ancestor(
                of: find.text('VAULT CASH (PHYSICAL)'),
                matching: find.byWidgetPredicate(
                  (w) =>
                      w is Container &&
                      w.decoration is BoxDecoration &&
                      (w.decoration as BoxDecoration).gradient is LinearGradient,
                ),
              )
              .first;
          final heroContainer = tester.widget<Container>(heroFinder);
          expect(
            (heroContainer.decoration as BoxDecoration).borderRadius,
            equals(IcareSpacing.roundedHeroMobile),
          );
          final vaultText = tester.widget<Text>(find.textContaining('460,000'));
          expect(vaultText.style?.fontSize, equals(30.0));
          expect(vaultText.style?.fontWeight, equals(FontWeight.w800));

          // Privacy toggle masks Vault Cash, Bank Balance, and Today Collected
          await tester.tap(find.byKey(const Key('bm_hero_privacy_toggle')));
          await tester.pumpAndSettle();
          expect(find.text('₦ ••••••'), findsNWidgets(3));
          await tester.tap(find.byKey(const Key('bm_hero_privacy_toggle')));
          await tester.pumpAndSettle();
          expect(find.text('₦ ••••••'), findsNothing);

          // Quick Action Dock items & route keys
          expect(find.byType(IcareQuickActionDock), findsOneWidget);
          await tester.tap(find.byKey(const Key('bm_dock_stock')));
          await tester.pumpAndSettle();
          expect(container.read(activeCoPageProvider), equals('Stock Inventory'));

          await tester.tap(find.byKey(const Key('bm_dock_reports')));
          await tester.pumpAndSettle();
          expect(container.read(activeCoPageProvider), equals('Reports & Export'));

          // Mobile Approvals switcher badge counts & grouped feed
          expect(find.text('Loans (1)'), findsOneWidget);
          expect(find.text('Withdrawals (1)'), findsOneWidget);
          expect(find.text('Corrections (1)'), findsOneWidget);
          expect(find.byType(IcareGroupedListCard), findsAtLeastNWidgets(1));

          // Open Approve Loan adaptive confirmation sheet (zero AlertDialog)
          await tester.ensureVisible(find.text('Loans (1)'));
          await tester.tap(find.text('Loans (1)'));
          await tester.pumpAndSettle();
          final approveBtn = find.widgetWithText(ElevatedButton, 'Approve').first;
          await tester.ensureVisible(approveBtn);
          await tester.tap(approveBtn);
          await tester.pumpAndSettle();
          expect(find.byType(AlertDialog), findsNothing);
          expect(find.byType(IcareSheetContainer), findsOneWidget);
          expect(find.text('Approve Loan'), findsOneWidget);
          await tester.tap(find.widgetWithText(OutlinedButton, 'Cancel'));
          await tester.pumpAndSettle();

          // Officers tab renders IcareGroupedListCard
          await tester.ensureVisible(find.text('Officers'));
          await tester.tap(find.text('Officers'));
          await tester.pumpAndSettle();
          expect(find.byType(IcareGroupedListCard), findsOneWidget);
          expect(find.text('Ada Obi'), findsOneWidget);
          _assertGovernance(tester);
        },
      );
    }

    testWidgets(
      'CO DailyCashbook & BM MasterCashbook use grouped inset lists on mobile and preserve desktop tables',
      (tester) async {
        // CO Daily Cashbook mobile
        await _pumpScreen(
          tester,
          child: const DailyCashbookScreen(),
          size: const Size(360, 800),
          overrides: _coOverrides(),
        );
        expect(find.byType(IcareGroupedListCard), findsOneWidget);
        expect(find.byType(IcareGroupedListTile), findsAtLeastNWidgets(1));
        _assertGovernance(tester);

        // BM Master Cashbook mobile Daily & Tab 2 CO Breakdown
        await _pumpScreen(
          tester,
          child: const MasterCashbookScreen(),
          size: const Size(390, 844),
          overrides: _bmOverrides(),
        );
        expect(find.byType(IcareGroupedListCard), findsAtLeastNWidgets(1));
        expect(find.byType(IcareDataTable), findsNothing);

        final coTab = find.text('CO Cashbooks');
        await tester.ensureVisible(coTab);
        await tester.tap(coTab);
        await tester.pumpAndSettle();
        expect(find.byType(IcareGroupedListCard), findsNWidgets(2));
        expect(find.byType(IcareDataTable), findsNothing);
        _assertGovernance(tester);

        // BM Master Cashbook desktop preserves IcareDataTable
        await _pumpScreen(
          tester,
          child: const MasterCashbookScreen(),
          size: const Size(1280, 900),
          overrides: _bmOverrides(),
        );
        final desktopCoTab = find.text('CO Cashbooks');
        await tester.ensureVisible(desktopCoTab);
        await tester.tap(desktopCoTab);
        await tester.pumpAndSettle();
        final spreadsheetBtn = find.text('Spreadsheet');
        await tester.ensureVisible(spreadsheetBtn);
        await tester.tap(spreadsheetBtn);
        await tester.pumpAndSettle();
        expect(find.byType(IcareDataTable), findsAtLeastNWidgets(1));
        _assertGovernance(tester);
      },
    );

    testWidgets(
      'DailyCollectionsScreen mobile 1-tap Exact Due and Clear update Total Collected without expanding card',
      (tester) async {
        await _pumpScreen(
          tester,
          child: const DailyCollectionsScreen(),
          size: const Size(360, 800),
          overrides: _coOverrides(),
        );
        _assertGovernance(tester);

        final exactBtn = find.byKey(const Key('exact_due_btn_c-1'));
        expect(exactBtn, findsOneWidget);
        expect(find.text('₦10,000'), findsWidgets);

        final clearBtn = find.byKey(const Key('clear_rep_btn_c-1'));
        await tester.ensureVisible(clearBtn);
        await tester.tap(clearBtn);
        await tester.pumpAndSettle();
        expect(find.text('₦0'), findsWidgets);

        await tester.ensureVisible(exactBtn);
        await tester.tap(exactBtn);
        await tester.pumpAndSettle();
        expect(find.text('₦10,000'), findsWidgets);
        _assertGovernance(tester);
      },
    );

    for (final cfg in const [
      (Size(360, 800), ThemeMode.light),
      (Size(390, 844), ThemeMode.dark),
      (Size(1280, 900), ThemeMode.light),
    ]) {
      testWidgets(
        'IcareDashboardSkeleton & IcareTableSkeleton render cleanly at ${cfg.$1.width.toInt()}px (${cfg.$2.name})',
        (tester) async {
          tester.view.physicalSize = cfg.$1;
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.reset);

          await tester.pumpWidget(
            MaterialApp(
              theme: IcareTheme.lightTheme,
              darkTheme: IcareTheme.darkTheme,
              themeMode: cfg.$2,
              home: const MediaQuery(
                data: MediaQueryData(disableAnimations: true),
                child: Scaffold(body: IcareDashboardSkeleton()),
              ),
            ),
          );
          await tester.pump(const Duration(milliseconds: 200));
          expect(tester.takeException(), isNull);

          await tester.pumpWidget(
            MaterialApp(
              theme: IcareTheme.lightTheme,
              darkTheme: IcareTheme.darkTheme,
              themeMode: cfg.$2,
              home: const MediaQuery(
                data: MediaQueryData(disableAnimations: true),
                child: Scaffold(body: IcareTableSkeleton(rowCount: 4)),
              ),
            ),
          );
          await tester.pump(const Duration(milliseconds: 200));
          expect(tester.takeException(), isNull);
        },
      );
    }
  });
}
