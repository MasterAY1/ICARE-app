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
import 'package:frontend_flutter/features/audit/data/models/audit_models.dart';
import 'package:frontend_flutter/features/audit/presentation/audit_ledger_screen.dart';
import 'package:frontend_flutter/features/audit/presentation/providers/audit_providers.dart';
import 'package:frontend_flutter/features/bm/presentation/master_cashbook_screen.dart';
import 'package:frontend_flutter/features/finance/data/datasources/finance_api_service.dart';
import 'package:frontend_flutter/features/finance/data/models/finance_dashboard_models.dart';
import 'package:frontend_flutter/features/finance/presentation/finance_dashboard_screen.dart';
import 'package:frontend_flutter/features/reports/presentation/reports_export_screen.dart';
import 'package:frontend_flutter/features/shared/presentation/co_app_scaffold.dart';

class _MemStorage implements SessionStorage {
  @override
  Future<void> clearSession() async {}
  @override
  Future<Map<String, String>?> getSession() async => null;
  @override
  Future<void> saveSession(String token, String userJson) async {}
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
  _FakeAuthController(AuthUser user, ApiClient api, OfflineDatabaseService db)
      : super(api, db, _MemStorage(), false) {
    state = AuthStateAuthenticated(user: user, token: 'test-token');
  }
}

FinanceDashboardModel _mockFinanceData() {
  return const FinanceDashboardModel(
    period: 'month',
    periodMeta: FinancePeriodMetaModel(
      period: 'month',
      startDate: '2026-12-01',
      endDate: '2026-12-31',
      label: 'December 2026',
      year: 2026,
      month: 12,
      businessDate: '2026-12-08',
    ),
    liquiditySummary: FinanceLiquiditySummaryModel(
      totalVaultCash: 150000.0,
      totalBank1: 300000.0,
      totalBank2: 150000.0,
      totalBankBalances: 450000.0,
      totalCashAndBank: 600000.0,
      branchesCount: 2,
      branchesWithVariance: 1,
      branchesStatementReconciled: 1,
      branchesEodClosed: 1,
    ),
    branchLiquidity: [
      FinanceBranchLiquidityModel(
        branchId: 'b-1',
        branchName: 'Ogijo',
        areaName: 'Lagos East',
        vaultCash: 100000.0,
        bank1Balance: 300000.0,
        bank2Balance: 150000.0,
        totalBankBalance: 450000.0,
        totalCashAndBank: 550000.0,
        cashbookClosingBalance: 100000.0,
        cashbookVariance: 0.0,
        bankStatementEntered: true,
        bankStatementClosing: 450000.0,
        bankStatementVariance: 0.0,
        hasVariance: false,
        varianceStatus: 'RECONCILED',
        varianceLabel: 'Statement Matched',
        eodStatus: 'CLOSED',
        eodLabel: 'Closed',
      ),
      FinanceBranchLiquidityModel(
        branchId: 'b-2',
        branchName: 'Ikeja',
        areaName: 'Lagos West',
        vaultCash: 50000.0,
        bank1Balance: 0.0,
        bank2Balance: 0.0,
        totalBankBalance: 0.0,
        totalCashAndBank: 50000.0,
        cashbookClosingBalance: 45000.0,
        cashbookVariance: -5000.0,
        hasVariance: true,
        varianceStatus: 'VARIANCE',
        varianceLabel: 'Variance Detected',
        eodStatus: 'EOD_PENDING',
        eodLabel: 'EOD Pending',
      ),
    ],
    treasuryFlows: FinanceTreasuryFlowsModel(
      totalFundsSentToBranches: 600000.0,
      totalRemittancesReceived: 215000.0,
      netHoFundFlow: -385000.0,
      contingencyRemittances: 35000.0,
      contingencyCollected: 50000.0,
      salariesPaid: 120000.0,
      cashOperatingExpenses: 15000.0,
      bankOperatingExpenses: 27000.0,
      bankCharges: 2000.0,
      totalOperatingExpenses: 42000.0,
      totalSalariesAndExpenses: 162000.0,
      channels: [
        FinanceFundChannelModel(
          key: 'ho_main',
          label: 'Head Office (Main)',
          receivedIn: 400000.0,
          transferredOut: 180000.0,
          netFlow: -220000.0,
        ),
        FinanceFundChannelModel(
          key: 'ho_asset',
          label: 'Head Office (Asset)',
          receivedIn: 200000.0,
          transferredOut: 0.0,
          netFlow: -200000.0,
        ),
        FinanceFundChannelModel(
          key: 'branch_office',
          label: 'Branch Office',
          receivedIn: 0.0,
          transferredOut: 40000.0,
          netFlow: 40000.0,
        ),
        FinanceFundChannelModel(
          key: 'other_area',
          label: 'Other Area',
          receivedIn: 30000.0,
          transferredOut: 0.0,
          netFlow: -30000.0,
        ),
        FinanceFundChannelModel(
          key: 'internal',
          label: 'Internal Fund',
          receivedIn: 0.0,
          transferredOut: 20000.0,
          netFlow: 20000.0,
        ),
      ],
    ),
    bonusQualification: FinanceBonusQualificationModel(
      targets: FinanceBonusTargetsModel(
        branchMonthlyTarget: 20000000.0,
        coMonthlyTarget: 5000000.0,
        branchPeriodTarget: 20000000.0,
        coPeriodTarget: 5000000.0,
        elapsedMonths: 1,
        period: 'month',
      ),
      branchesQualifiedCount: 1,
      branchesTotalCount: 2,
      officersQualifiedCount: 1,
      officersTotalCount: 2,
      branches: [
        FinanceBonusItemModel(
          id: 'b-1',
          name: 'Ogijo',
          branchId: 'b-1',
          branchName: 'Ogijo',
          areaName: 'Lagos East',
          disbursedAmount: 22000000.0,
          monthlyTarget: 20000000.0,
          targetAmount: 20000000.0,
          attainmentPct: 110.0,
          bonusQualified: true,
          monthsQualifiedYtd: 4,
          parPct: 1.2,
          overdueAmount: 100000.0,
          qualificationStatus: 'Qualified',
        ),
        FinanceBonusItemModel(
          id: 'b-2',
          name: 'Ikeja',
          branchId: 'b-2',
          branchName: 'Ikeja',
          areaName: 'Lagos West',
          disbursedAmount: 12000000.0,
          monthlyTarget: 20000000.0,
          targetAmount: 20000000.0,
          attainmentPct: 60.0,
          bonusQualified: false,
          monthsQualifiedYtd: 1,
          parPct: 6.4,
          overdueAmount: 450000.0,
          qualificationStatus: 'In Progress',
        ),
      ],
      officers: [
        FinanceBonusItemModel(
          id: 'co-1',
          name: 'Ada Obi',
          branchId: 'b-1',
          branchName: 'Ogijo',
          areaName: 'Lagos East',
          disbursedAmount: 6000000.0,
          monthlyTarget: 5000000.0,
          targetAmount: 5000000.0,
          attainmentPct: 120.0,
          bonusQualified: true,
          monthsQualifiedYtd: 3,
          parPct: 0.0,
          overdueAmount: 0.0,
          qualificationStatus: 'Qualified',
        ),
        FinanceBonusItemModel(
          id: 'co-2',
          name: 'Tunde Bello',
          branchId: 'b-2',
          branchName: 'Ikeja',
          areaName: 'Lagos West',
          disbursedAmount: 2500000.0,
          monthlyTarget: 5000000.0,
          targetAmount: 5000000.0,
          attainmentPct: 50.0,
          bonusQualified: false,
          monthsQualifiedYtd: 0,
          parPct: 4.1,
          overdueAmount: 80000.0,
          qualificationStatus: 'In Progress',
        ),
      ],
    ),
    monthlyClose: FinanceMonthlyCloseModel(
      year: 2026,
      month: 12,
      periodLabel: 'December 2026',
      counts: FinanceCloseCountsModel(
        draft: 1,
        endorsedByAm: 1,
        totalBranches: 2,
        branchesWithUnclosedEod: 1,
        totalUnclosedEodDates: 1,
      ),
      branches: [
        FinanceMonthlyCloseItemModel(
          branchId: 'b-1',
          branchName: 'Ogijo',
          areaName: 'Lagos East',
          status: 'AM_VERIFIED',
          statusLabel: 'Endorsed by AM',
          bmSubmitted: true,
          bmName: 'Bola BM',
          amEndorsed: true,
          amName: 'Kola AM',
          isGlBalanced: true,
          glVariance: 0.0,
          unclosedEodCount: 0,
        ),
        FinanceMonthlyCloseItemModel(
          branchId: 'b-2',
          branchName: 'Ikeja',
          areaName: 'Lagos West',
          status: 'DRAFT',
          statusLabel: 'Draft',
          unclosedEodCount: 1,
          unclosedEodDates: ['2026-12-07'],
        ),
      ],
    ),
  );
}

List<Override> _buildOverrides(String role, SharedPreferences prefs) {
  final conn = _StaticConn();
  final db = OfflineDatabaseService(useMemoryStore: true);
  final api = ApiClient(
    connectivityService: conn,
    offlineDb: db,
    adapter: _NoopHttpAdapter(),
    isWebOverride: false,
  );
  final user = AuthUser(
    id: 'u-fin',
    username: 'fin_ho',
    role: role,
    branch: 'Head Office',
    fullName: 'Finance Controller',
  );
  return [
    connectivityServiceProvider.overrideWithValue(conn),
    offlineDatabaseServiceProvider.overrideWithValue(db),
    apiClientProvider.overrideWithValue(api),
    themeControllerProvider.overrideWith((_) => ThemeController(autoLoad: false)),
    authControllerProvider.overrideWith((ref) => _FakeAuthController(user, api, db)),
    financeDashboardProvider.overrideWith((ref, q) async => _mockFinanceData()),
    auditMetaProvider.overrideWith(
      (ref, branch) async => AuditMetaModel(
        branches: [BranchOptionModel(branchId: 'b-1', name: 'Ogijo', code: 'OGI')],
        officers: const [],
        products: const [],
      ),
    ),
    integrity6WayProvider.overrideWith(
      (ref, q) async => Integrity6WayModel(
        branchId: 'b-1',
        postingDate: '2026-12-08',
        isBalanced: true,
        statusText: 'Balanced',
        statusBadge: 'PERFECT_MATCH',
        ledgerTotal: 100000.0,
        auditViewsTotal: 100000.0,
        coCashbooksTotal: 100000.0,
        masterCashbookTotal: 100000.0,
        dashboardTotal: 100000.0,
        reportsTotal: 100000.0,
        variances: const [],
      ),
    ),
  ];
}

void _assertNoGovernanceLeaks(WidgetTester tester) {
  final allTexts = tester
      .widgetList<Text>(find.byType(Text))
      .map((t) => t.data ?? '')
      .join(' | ');
  final rawGlRe = RegExp(r'\b(1000|1050|1051|1052|2040|3100|3110|3120|3130|3140|4100|4103|4201)\b');
  final ruleRe = RegExp(r'\b(BR-[A-Z]+-\d+|SOT-\d+|FP-\d+)\b');
  expect(rawGlRe.hasMatch(allTexts), isFalse, reason: 'Raw GL code leaked in UI: $allTexts');
  expect(ruleRe.hasMatch(allTexts), isFalse, reason: 'Internal rule code leaked in UI: $allTexts');
}

void main() {
  late SharedPreferences prefs;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
  });

  group('Phase 29 Finance Manager Workspace', () {
    for (final role in const ['Account Manager', 'Finance Manager']) {
      testWidgets(
        'CoAppScaffold routes $role to FinanceDashboardScreen with exact 6 sidebar items',
        (tester) async {
          tester.view.physicalSize = const Size(1440, 960);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.reset);

          await tester.pumpWidget(
            ProviderScope(
              overrides: _buildOverrides(role, prefs),
              child: MaterialApp(
                theme: IcareTheme.lightTheme,
                home: const CoAppScaffold(),
              ),
            ),
          );
          await tester.pumpAndSettle();

          expect(tester.takeException(), isNull);
          expect(find.byType(FinanceDashboardScreen), findsOneWidget);
          expect(find.text('Finance & Treasury Command'), findsOneWidget);
          for (final label in const [
            'Dashboard',
            'Master Cashbook',
            'Audit Ledger',
            'Stock Inventory',
            'Overdues & Recoveries',
            'Reports & Export',
          ]) {
            expect(find.text(label), findsAtLeastNWidgets(1), reason: 'Missing nav item: $label');
          }
          expect(find.text('User Management'), findsNothing);
          expect(find.text('System Control'), findsNothing);
          _assertNoGovernanceLeaks(tester);
        },
      );
    }

    for (final width in const <double>[360, 800, 1440]) {
      testWidgets(
        'FinanceDashboardScreen renders all 3 tabs cleanly without overflow at ${width.toInt()}px',
        (tester) async {
          tester.view.physicalSize = Size(width, 1200);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.reset);

          await tester.pumpWidget(
            ProviderScope(
              overrides: _buildOverrides('Finance Manager', prefs),
              child: MaterialApp(
                theme: IcareTheme.lightTheme,
                home: const Scaffold(
                  body: SingleChildScrollView(child: FinanceDashboardScreen()),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          // Tab 0: Treasury & Liquidity
          expect(tester.takeException(), isNull);
          expect(find.text('TOTAL VAULT CASH'), findsOneWidget);
          expect(find.text('Head Office (Main)'), findsOneWidget);
          expect(find.text('Ogijo'), findsOneWidget);
          _assertNoGovernanceLeaks(tester);

          // Tab 1: Bonus & Payroll
          final bonusTab = find.text('Bonus & Payroll');
          await tester.ensureVisible(bonusTab);
          await tester.pumpAndSettle();
          await tester.tap(bonusTab);
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(find.text('Branch Bonus Targets'), findsOneWidget);
          expect(find.text('Credit Officer Bonus Targets'), findsOneWidget);
          expect(find.text('Export CSV'), findsOneWidget);
          expect(find.text('Ogijo'), findsOneWidget);
          expect(find.text('Ikeja'), findsOneWidget);

          // Switch to Credit Officer Bonus Targets + Qualified Only
          final coToggle = find.text('Credit Officer Bonus Targets');
          await tester.ensureVisible(coToggle);
          await tester.pumpAndSettle();
          await tester.tap(coToggle);
          await tester.pumpAndSettle();
          expect(find.text('Ada Obi'), findsOneWidget);
          expect(find.text('Tunde Bello'), findsOneWidget);

          final qualChip = find.text('Qualified Only');
          await tester.ensureVisible(qualChip);
          await tester.pumpAndSettle();
          await tester.tap(qualChip);
          await tester.pumpAndSettle();
          expect(find.text('Ada Obi'), findsOneWidget);
          expect(find.text('Tunde Bello'), findsNothing);
          _assertNoGovernanceLeaks(tester);

          // Tab 2: Monthly Close
          final closeTab = find.text('Monthly Close');
          await tester.ensureVisible(closeTab);
          await tester.pumpAndSettle();
          await tester.tap(closeTab);
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(find.textContaining('Monthly Close Tracker'), findsOneWidget);
          expect(find.text('Endorsed by AM'), findsOneWidget);
          _assertNoGovernanceLeaks(tester);
        },
      );
    }

    testWidgets(
      'Deep links jump from Treasury row to Master Cashbook and from Monthly Close to Reports & Export',
      (tester) async {
        tester.view.physicalSize = const Size(1440, 1000);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final container = ProviderContainer(
          overrides: _buildOverrides('Account Manager', prefs),
        );
        addTearDown(container.dispose);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: IcareTheme.lightTheme,
              home: const Scaffold(
                body: SingleChildScrollView(child: FinanceDashboardScreen()),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Tap Ogijo in Branch Liquidity table -> jumps to Master Cashbook
        final ogijoFinder = find.text('Ogijo').last;
        await tester.ensureVisible(ogijoFinder);
        await tester.pumpAndSettle();
        await tester.tap(ogijoFinder);
        await tester.pumpAndSettle();
        expect(container.read(masterCashbookTargetBranchProvider), 'Ogijo');
        expect(container.read(activeCoPageProvider), 'Master Cashbook');

        // Jump to Monthly Close -> tap Statements shortcut -> jumps to Reports & Export
        final closeTab = find.text('Monthly Close');
        await tester.ensureVisible(closeTab);
        await tester.pumpAndSettle();
        await tester.tap(closeTab);
        await tester.pumpAndSettle();
        final stmtBtn = find.text('Statements').first;
        await tester.ensureVisible(stmtBtn);
        await tester.pumpAndSettle();
        await tester.tap(stmtBtn);
        await tester.pumpAndSettle();
        expect(container.read(reportsTargetBranchProvider), 'Ogijo');
        expect(container.read(reportsTargetYearProvider), 2026);
        expect(container.read(reportsTargetMonthProvider), 12);
        expect(container.read(activeCoPageProvider), 'Reports & Export');
      },
    );

    testWidgets(
      'AuditLedgerScreen grants Account Manager read-only access to the exact 6 financial tabs',
      (tester) async {
        tester.view.physicalSize = const Size(1440, 960);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        await tester.pumpWidget(
          ProviderScope(
            overrides: _buildOverrides('Finance Manager', prefs),
            child: MaterialApp(
              theme: IcareTheme.lightTheme,
              home: const Scaffold(
                body: SingleChildScrollView(child: AuditLedgerScreen()),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.text('Finance Audit Ledger'), findsOneWidget);
        for (final allowed in const [
          '6-Way Integrity Match',
          'Fees Audit',
          'Treasury Audit',
          'Savings Ledger',
          'Withdrawals Audit',
          'Collection Performance',
        ]) {
          expect(find.text(allowed), findsAtLeastNWidgets(1), reason: 'Missing tab: $allowed');
        }
        for (final hidden in const [
          'Reconciliation Wizard',
          'Exception Reports',
          'Performance Insights',
          '360° Explorer & Timeline',
        ]) {
          expect(find.text(hidden), findsNothing, reason: 'Unexpected tab for Finance: $hidden');
        }
      },
    );
  });
}
