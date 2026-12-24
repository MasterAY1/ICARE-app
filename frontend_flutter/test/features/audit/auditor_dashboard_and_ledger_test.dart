import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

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
import 'package:frontend_flutter/features/audit/data/models/audit_models.dart';
import 'package:frontend_flutter/features/audit/presentation/audit_ledger_screen.dart';
import 'package:frontend_flutter/features/audit/presentation/auditor_dashboard_screen.dart';
import 'package:frontend_flutter/features/audit/presentation/providers/audit_providers.dart';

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
      headers: {Headers.contentTypeHeader: [Headers.jsonContentType]},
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

(ApiClient, OfflineDatabaseService) _makeTestDeps() {
  final conn = _StaticConn();
  final db = OfflineDatabaseService(useMemoryStore: true);
  final api = ApiClient(
    connectivityService: conn,
    offlineDb: db,
    adapter: _NoopHttpAdapter(),
  );
  return (api, db);
}

AuditCommandSummaryModel _sampleAuditSummary() {
  return AuditCommandSummaryModel(
    period: 'today',
    periodLabel: 'Today',
    areaOptions: const ['Area 1'],
    branchOptions: const [
      AuditCommandBranchOption(branchId: 'b-1', name: 'Ogijo', areaName: 'Area 1'),
    ],
    sixWayWatch: const AuditCommandSixWayWatch(
      totalBranches: 2,
      balancedBranches: 1,
      unbalancedBranches: 1,
      institutionGlBalanced: true,
      institutionGlVariance: 0.0,
      ledgerVarianceExposure: 15000.0,
    ),
    exceptionsSummary: const AuditCommandExceptionsSummary(
      totalOpen: 3,
      criticalCount: 1,
      warningCount: 1,
      infoCount: 1,
      totalExposure: 15000.0,
    ),
    reversalsSummary: const AuditCommandReversalsSummary(
      total: 2,
      pending: 1,
      approved: 1,
      rejected: 0,
    ),
    eodCompliance: const AuditCommandEodCompliance(
      branchesWithUnclosedEod: 1,
      totalUnclosedPriorEodDays: 2,
      totalBranches: 2,
    ),
    branchMatrix: const [
      AuditCommandBranchMatrixRow(
        branchId: 'b-1',
        branchName: 'Ogijo',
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
        unclosedPriorDays: 2,
        monthlyCloseStatus: 'DRAFT',
        monthlyCloseLabel: 'Draft',
      ),
    ],
    exceptionAlerts: const [
      AuditCommandAlertItem(
        severity: 'Critical',
        category: 'Vault Cash',
        branchId: 'b-1',
        branchName: 'Ogijo',
        title: 'Vault cash vs master cashbook mismatch',
        detail: 'Physical vault balance differs from latest cashbook closing.',
        amount: 15000.0,
        count: 1,
      ),
    ],
    recentReversals: const [
      AuditCommandReversalItem(
        id: 'rev-1',
        branchId: 'b-1',
        branchName: 'Ogijo',
        recordId: 'r-1',
        recordType: 'Repayment',
        reason: 'Duplicate entry',
        status: 'PENDING',
        requestedBy: 'Officer One',
        createdAt: '2026-12-14 09:00:00',
      ),
    ],
  );
}

void main() {
  final auditor = AuthUser(
    id: 'u-aud',
    username: 'auditor1',
    fullName: 'Chief Auditor',
    role: 'Auditor',
    branch: 'Head Office',
    branchId: '',
  );

  testWidgets('Auditor gains 11 read-only tabs in AuditLedgerScreen (no Reconciliation Wizard)', (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() => tester.view.resetPhysicalSize());
    final (api, db) = _makeTestDeps();

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          authControllerProvider.overrideWith((ref) => _FakeAuthController(auditor, api, db)),
          auditMetaProvider(null).overrideWith(
            (ref) async => AuditMetaModel(
              branches: [BranchOptionModel(branchId: 'b-1', name: 'Ogijo')],
              officers: const [],
              products: const [],
            ),
          ),
          integrity6WayProvider.overrideWith(
            (ref, q) async => Integrity6WayModel(
              branchId: 'b-1',
              postingDate: '2026-12-14',
              isBalanced: true,
              statusText: 'Verified',
              statusBadge: 'PERFECT_MATCH',
              ledgerTotal: 0,
              auditViewsTotal: 0,
              coCashbooksTotal: 0,
              masterCashbookTotal: 0,
              dashboardTotal: 0,
              reportsTotal: 0,
              variances: const [],
            ),
          ),
        ],
        child: const MaterialApp(
          home: Scaffold(body: SingleChildScrollView(child: AuditLedgerScreen())),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('You do not have permission to access the Audit Ledger.'), findsNothing);
    expect(find.text('Internal Audit Ledger & Verification Center'), findsOneWidget);
    expect(find.text('6-Way Integrity Match'), findsOneWidget);
    expect(find.text('Exception Reports'), findsOneWidget);
    expect(find.text('Performance Insights'), findsOneWidget);
    expect(find.text('Reconciliation Wizard'), findsNothing);
  });

  for (final size in [const Size(360, 800), const Size(1280, 900)]) {
    testWidgets('AuditorDashboardScreen renders cleanly at ${size.width.toInt()}px', (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() => tester.view.resetPhysicalSize());
      final (api, db) = _makeTestDeps();

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            authControllerProvider.overrideWith((ref) => _FakeAuthController(auditor, api, db)),
            auditCommandSummaryProvider.overrideWith(
              (ref, q) async => _sampleAuditSummary(),
            ),
          ],
          child: const MaterialApp(
            home: Scaffold(
              body: SingleChildScrollView(
                padding: EdgeInsets.all(12),
                child: AuditorDashboardScreen(),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Internal Audit & Controls Command Center'), findsOneWidget);
      expect(find.text('Read-Only Audit Scope'), findsOneWidget);
      expect(find.text('Branch Control & Integrity Matrix'), findsOneWidget);
      expect(find.text('Drill Into Audit Ledger'), findsOneWidget);
      expect(find.text('Live Exception Alerts'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}
