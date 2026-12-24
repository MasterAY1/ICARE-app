import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:frontend_flutter/core/auth/auth_controller.dart';
import 'package:frontend_flutter/core/auth/auth_state.dart';
import 'package:frontend_flutter/core/auth/session_storage_base.dart';
import 'package:frontend_flutter/core/network/api_client.dart';
import 'package:frontend_flutter/core/offline/connectivity_service.dart';
import 'package:frontend_flutter/core/offline/offline_database_service.dart';
import 'package:frontend_flutter/features/admin/data/datasources/admin_api_service.dart';
import 'package:frontend_flutter/features/admin/data/models/admin_dashboard_models.dart';
import 'package:frontend_flutter/features/admin/presentation/admin_dashboard_screen.dart';
import 'package:frontend_flutter/features/shared/data/overdue_monitor_api_service.dart';

class _MemStorage implements SessionStorage {
  @override
  Future<void> clearSession() async {}
  @override
  Future<Map<String, String>?> getSession() async => null;
  @override
  Future<void> saveSession(String token, String userJson) async {}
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
  Future<bool> checkActualConnection({bool forceImmediateOffline = false}) async => true;
  @override
  void dispose() => _ctrl.close();
}

class _FakeAuthController extends AuthController {
  _FakeAuthController(AuthUser user, ApiClient api, OfflineDatabaseService db)
      : super(api, db, _MemStorage(), false) {
    state = AuthStateAuthenticated(user: user, token: 'test-token');
  }
}

AdminOperationsSnapshotModel _buildMockOperations({
  bool showBonusTargets = false,
  bool canApprove = true,
  bool canManageBf = true,
}) {
  return AdminOperationsSnapshotModel(
    businessDate: '2026-12-08',
    showBonusTargets: showBonusTargets,
    canApproveReversals: canApprove,
    canManageBf: canManageBf,
    bonusTargets: showBonusTargets
        ? const AdminBonusTargetsModel(
            coMonthlyTarget: 5000000.0,
            branchMonthlyTarget: 20000000.0,
            coPeriodTarget: 5000000.0,
            branchPeriodTarget: 20000000.0,
            branchesQualified: 1,
            totalBranches: 2,
            officersQualified: 2,
            totalOfficers: 4,
          )
        : null,
    headOfficePulse: const HeadOfficePulseModel(
      fundsSentToBranches: 400000.0,
      remittancesReceivedFromBranches: 100000.0,
      stockDispatchesCount: 1,
      stockUnitsDispatched: 5,
      stockDispatchValue: 500000.0,
      branchesEodClosed: 1,
      branchesEodPending: 1,
      totalOperationalBranches: 2,
      pendingReversalsCount: 1,
    ),
    businessDateStatus: const BusinessDateStatusModel(
      isWorkingDay: true,
      statusReason: 'Valid working day',
      nextWorkingDay: '2026-12-09',
    ),
    overview: const InstitutionalOverviewModel(
      totalClientsCount: 1420,
      totalClientsDisplay: '1,420',
      activeBranchesCount: 2,
      totalPortfolio: 48500000.0,
      openLoansCount: 180,
      activeLoansCount: 172,
      defaulterLoansCount: 8,
      todayCollections: 1850000.0,
      expectedRepayment: 1920000.0,
      actualCollection: 1850000.0,
      overdueExposure: 1200000.0,
      parPct: 2.5,
      overdueRecovered: 600000.0,
      recoveryRatePct: 33.3,
      netSavings: 270000.0,
      totalActiveSavingsBook: 12400000.0,
      disbursementsAmount: 600000.0,
      disbursementsCount: 4,
      disbursedToday: 600000.0,
      disbursedMonth: 8500000.0,
      disbursedYtd: 65000000.0,
      assetSalesUnits: 6,
      assetSalesValue: 900000.0,
      assetLoansUnits: 4,
      assetLoansValue: 650000.0,
      cashAndCarryUnits: 2,
      cashAndCarryValue: 250000.0,
      newMembersRegistered: 14,
      closedMembers: 3,
      netMemberGrowth: 11,
    ),
    vaultCashInCustody: 3420000.0,
    bankCashInCustody: 8500000.0,
    todayCollections: 1850000.0,
    expectedRepayment: 1920000.0,
    todayDisbursements: 600000.0,
    todayDisbursedCount: 4,
    todaySavingsDeposit: 320000.0,
    todaySavingsWithdrawal: 50000.0,
    todayNetSavings: 270000.0,
    collectionCompliancePct: 96.4,
    financialActivityWeek: const [],
    branchPerformanceSummary: const [
      BranchPerformanceRowModel(
        branchId: 'b-1',
        branchName: 'Ikeja Branch',
        areaName: 'Area 1',
        volume: 850000,
        relativePct: 1.0,
        vaultCash: 1200000,
        bankCash: 5000000,
        expectedRepayment: 900000,
        overdueAmount: 0,
        parPct: 0.0,
        disbPrincipal: 400000,
        netSavingsBalance: 7200000,
        assetsSoldUnits: 4,
        assetsSoldValue: 600000,
        newMembersRegistered: 9,
        closedMembers: 2,
        netMemberGrowth: 7,
        activeLoansCount: 95,
        managerName: 'Adebayo T.',
        status: 'OPEN',
      ),
      BranchPerformanceRowModel(
        branchId: 'b-2',
        branchName: 'Surulere Branch',
        areaName: 'Area 2',
        volume: 600000,
        relativePct: 0.7,
        vaultCash: 950000,
        bankCash: 3500000,
        expectedRepayment: 700000,
        overdueAmount: 180000,
        parPct: 4.1,
        disbPrincipal: 200000,
        netSavingsBalance: 5200000,
        assetsSoldUnits: 2,
        assetsSoldValue: 300000,
        newMembersRegistered: 5,
        closedMembers: 1,
        netMemberGrowth: 4,
        activeLoansCount: 77,
        managerName: 'Ngozi K.',
        status: 'OPEN',
      ),
    ],
    branchMatrix: const [],
    pendingReversalsCount: 1,
    pendingReversals: const [
      PendingReversalItemModel(
        requestId: 'rev-101',
        branchName: 'Ikeja Branch',
        recordType: 'Repayment',
        recordId: 'rep-889',
        reason: 'Duplicate teller entry on receipt',
        requestedBy: 'Chinedu O.',
        createdAt: '2026-12-08 09:30',
      ),
    ],
  );
}

InstitutionPerformanceModel _buildMockPerformance(int year, {bool showBonusTargets = false}) {
  const scorecard = ScorecardBreakdownModel(
    disbursementScore: 25.0,
    overdueRecoveryScore: 25.0,
    collectionsScore: 19.0,
    portfolioGrowthScore: 15.0,
    netSavingsScore: 5.0,
    assetSalesScore: 5.0,
    savingsAssetsScore: 10.0,
    clientComplianceScore: 4.8,
    compositeScore: 93.8,
  );

  return InstitutionPerformanceModel(
    year: year,
    showBonusTargets: showBonusTargets,
    targets: showBonusTargets
        ? const AdminBonusTargetsModel(
            branchPeriodTarget: 20000000.0,
            coPeriodTarget: 5000000.0,
            branchesQualified: 1,
            officersQualified: 2,
          )
        : null,
    summary: const PerformanceSummaryModel(
      totalDisbursedYtd: 65000000.0,
      totalDisbursedCount: 420,
      totalActiveBorrowers: 1420,
      totalActiveCredit: 48500000.0,
      totalNetSavings: 12400000.0,
      totalOverdue: 1200000.0,
      averagePar: 2.5,
    ),
    areaRankings: const [
      AreaPerformanceItemModel(
        rank: 1,
        areaName: 'Area 1',
        areaManagerName: 'Ade Region',
        branchCount: 1,
        disbPrincipal: 28000000.0,
        expectedRepayment: 20000000.0,
        collectedAmount: 19500000.0,
        activeLoansCount: 95,
        parPct: 0.0,
        overdueAmount: 0.0,
        overdueRecovered: 400000.0,
        recoveryRatePct: 100.0,
        preventionTier: 'FULLY_RECOVERED',
        newMembersRegistered: 12,
        closedMembers: 2,
        netMemberGrowth: 10,
        netSavingsBalance: 7200000.0,
        assetsSoldUnits: 4,
        assetsSoldValue: 600000.0,
        compositeScore: 93.8,
        scorecard: scorecard,
      ),
    ],
    branchRankings: const [
      BranchPerformanceItemModel(
        rank: 1,
        branchId: 'b-1',
        branchName: 'Ikeja Branch',
        branchCode: 'IKJ',
        areaName: 'Area 1',
        bmName: 'Adebayo T.',
        disbPrincipal: 28000000.0,
        disbCount: 180,
        disbursementTarget: 20000000.0,
        targetAchievementPct: 140.0,
        bonusQualified: true,
        activeMembers: 610,
        activeLoansCount: 95,
        activeCreditBook: 21000000.0,
        parPct: 0.0,
        overdueAmount: 0.0,
        defaultersCount: 0,
        overdueRecovered: 0.0,
        recoveriesCount: 0,
        fullRecoveriesCount: 0,
        recoveryRatePct: 100.0,
        collectedAmount: 19500000.0,
        compliancePct: 98.2,
        vaultCash: 1200000.0,
        preventionTier: 'ZERO_OVERDUE_CHAMPION',
        zeroOverdueChampion: true,
        compositeScore: 93.8,
        scorecard: scorecard,
      ),
      BranchPerformanceItemModel(
        rank: 2,
        branchId: 'b-2',
        branchName: 'Surulere Branch',
        branchCode: 'SRL',
        areaName: 'Area 2',
        bmName: 'Ngozi K.',
        disbPrincipal: 21000000.0,
        disbCount: 140,
        activeMembers: 480,
        activeLoansCount: 77,
        activeCreditBook: 16500000.0,
        parPct: 4.1,
        overdueAmount: 676500.0,
        defaultersCount: 2,
        overdueRecovered: 850000.0,
        recoveriesCount: 11,
        fullRecoveriesCount: 3,
        recoveryRatePct: 55.7,
        collectedAmount: 14200000.0,
        compliancePct: 91.0,
        vaultCash: 950000.0,
        preventionTier: 'RECOVERING',
        compositeScore: 76.2,
        scorecard: scorecard,
      ),
    ],
    officerRankings: List.generate(
      12,
      (idx) => OfficerPerformanceItemModel(
        rank: idx + 1,
        officerId: 'off-${idx + 1}',
        officerName: 'Officer ${idx + 1}',
        officerUsername: 'co_${idx + 1}',
        branchId: idx.isEven ? 'b-1' : 'b-2',
        branchName: idx.isEven ? 'Ikeja Branch' : 'Surulere Branch',
        activeClients: 120 - (idx * 5),
        activeCredit: 4500000.0 - (idx * 200000),
        disbPrincipal: 6200000.0 - (idx * 300000),
        disbCount: 45 - idx,
        overdueAmount: 50000.0 * idx,
        parPct: 1.2 + idx,
        defaultersCount: idx,
        overdueRecovered: 250000.0,
        fullRecoveriesCount: 2,
        collectedAmount: 5100000.0,
        compliancePct: 97.5 - idx,
        compositeScore: 90.0 - (idx * 2.0),
        scorecard: scorecard,
      ),
    ),
  );
}

AdminRiskHealthModel _buildMockRiskHealth() {
  return const AdminRiskHealthModel(
    parPct: 2.5,
    totalActiveCredit: 48500000.0,
    activeLoansCount: 180,
    totalOverdueAmount: 1200000.0,
    overdueLoansCount: 8,
    defaultersCount: 3,
    zeroOverdueBranchesCount: 1,
    atRiskBranchesCount: 1,
    agingBuckets: AdminAgingBucketsModel(
      days1To7: 300000.0,
      days1To7Count: 3,
      days8To30: 500000.0,
      days8To30Count: 3,
      over30Days: 400000.0,
      over30DaysCount: 2,
    ),
    totalOverdueRecovered: 600000.0,
    recoveryEventsCount: 12,
    fullClientRestorations: 5,
    recoveryRatePct: 33.3,
    fullCompletionsAmount: 5700000.0,
    fullCompletionsCount: 38,
    excessCashCollected: 1890000.0,
    excessEventsCount: 14,
  );
}

List<Override> _buildOverrides({
  String role = 'Admin',
  bool showBonusTargets = false,
  bool canApprove = true,
  bool canManageBf = true,
}) {
  final api = ApiClient(baseUrl: 'https://test.local', connectivityService: _StaticConn());
  final db = OfflineDatabaseService();
  final user = AuthUser(
    id: 'u-1',
    username: 'exec_user',
    role: role,
    branch: 'Head Office',
    branchId: '',
    fullName: 'Executive User',
  );
  return [
    authControllerProvider.overrideWith((ref) => _FakeAuthController(user, api, db)),
    adminOperationsProvider.overrideWith(
      (ref, q) async => _buildMockOperations(
        showBonusTargets: showBonusTargets,
        canApprove: canApprove,
        canManageBf: canManageBf,
      ),
    ),
    institutionPerformanceProvider.overrideWith(
      (ref, q) async => _buildMockPerformance(q.year, showBonusTargets: showBonusTargets),
    ),
    adminRiskHealthProvider.overrideWith(
      (ref, q) async => _buildMockRiskHealth(),
    ),
    overdueMonitorProvider.overrideWith(
      (ref, q) async => OverdueMonitorResponseModel.fromJson(const {
        'granularity': 'INSTITUTION_BRANCH_OFFICER',
        'period': 'today',
        'summary': {
          'total_overdue_amount': 1200000.0,
          'total_overdue_recovered': 600000.0,
          'par_pct': 2.5,
        },
        'branches': [
          {
            'branch_id': 'b-1',
            'branch_name': 'Ikeja Branch',
            'area_name': 'Area 1',
            'overdue_amount': 0.0,
            'overdue_recovered': 400000.0,
            'par_pct': 0.0,
            'officers': [],
          },
        ],
      }),
    ),
  ];
}

void main() {
  group('AdminDashboardScreen Phase 28 Executive Redesign', () {
    for (final viewportWidth in <double>[360, 800, 1440]) {
      testWidgets(
        'renders 3 tabs cleanly without overflow at ${viewportWidth.toInt()}px (Admin — zero bonus targets)',
        (tester) async {
          await tester.binding.setSurfaceSize(Size(viewportWidth, 1200));
          addTearDown(() => tester.binding.setSurfaceSize(null));

          await tester.pumpWidget(
            ProviderScope(
              overrides: _buildOverrides(role: 'Admin'),
              child: const MaterialApp(
                home: Scaffold(body: AdminDashboardScreen()),
              ),
            ),
          );
          await tester.pumpAndSettle();

          expect(tester.takeException(), isNull);
          // 6 KPI cards & Head Office Pulse
          expect(find.textContaining('MONEY DISBURSED'), findsOneWidget);
          expect(find.textContaining('COLLECTIONS VS EXPECTED'), findsOneWidget);
          expect(find.textContaining('OVERDUES & RECOVERY'), findsOneWidget);
          expect(find.textContaining('PORTFOLIO GROWTH'), findsOneWidget);
          expect(find.textContaining('NET SAVINGS POOL'), findsOneWidget);
          expect(find.textContaining('ASSET SALES'), findsOneWidget);
          expect(find.text('Head Office Activity Pulse'), findsOneWidget);
          // Bonus targets strictly hidden for Admin
          expect(find.textContaining('Bonus Target'), findsNothing);
          expect(find.textContaining('Payroll Disbursement Bonus'), findsNothing);

          // Tab 1: Rankings (Areas -> Branches -> Credit Officers)
          await tester.tap(find.byKey(const ValueKey('admin_tab_1')));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(find.text('Area Performance Rankings (1)'), findsOneWidget);
          expect(find.text('100% Recovered'), findsOneWidget);

          await tester.tap(find.byKey(const ValueKey('ranking_scope_1')));
          await tester.pumpAndSettle();
          expect(find.text('Ikeja Branch'), findsWidgets);
          expect(find.text('Zero Overdue'), findsOneWidget);
          expect(find.textContaining('Bonus Target Met'), findsNothing);

          await tester.tap(find.byKey(const ValueKey('ranking_scope_2')));
          await tester.pumpAndSettle();
          expect(find.text('Officer 1'), findsOneWidget);

          // Tab 2: Loan Health & Overdues (consolidated — no telemetry)
          await tester.tap(find.byKey(const ValueKey('admin_tab_2')));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(find.text('Loan Health & Credit Quality Summary'), findsOneWidget);
          expect(find.text('Overdue Aging Distribution'), findsOneWidget);
          expect(find.text('Live System & Ledger Telemetry'), findsNothing);
        },
      );
    }

    testWidgets(
      'Director sees read-only Pending Reversals (zero Approve/Reject buttons) & zero bonus targets',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(1280, 1200));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.pumpWidget(
          ProviderScope(
            overrides: _buildOverrides(
              role: 'Director',
              showBonusTargets: false,
              canApprove: false,
              canManageBf: false,
            ),
            child: const MaterialApp(
              home: Scaffold(body: AdminDashboardScreen()),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final revTile = find.text('Pending Reversals');
        await tester.ensureVisible(revTile);
        await tester.tap(revTile);
        await tester.pumpAndSettle();

        expect(find.text('Admin Approval Required'), findsOneWidget);
        expect(find.text('Approve'), findsNothing);
        expect(find.text('Reject'), findsNothing);
        expect(find.textContaining('Bonus Target'), findsNothing);
      },
    );

    testWidgets(
      'Finance Manager (Account Manager) sees salary-linked disbursement bonus targets',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(1280, 1200));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.pumpWidget(
          ProviderScope(
            overrides: _buildOverrides(
              role: 'Account Manager',
              showBonusTargets: true,
              canApprove: false,
              canManageBf: false,
            ),
            child: const MaterialApp(
              home: Scaffold(body: AdminDashboardScreen()),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Finance Payroll Disbursement Bonus Qualification'), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('admin_tab_1')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('ranking_scope_1')));
        await tester.pumpAndSettle();
        expect(find.text('Bonus Target Met'), findsOneWidget);
      },
    );
  });
}
