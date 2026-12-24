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
import 'package:frontend_flutter/features/hr/data/hr_api_service.dart';
import 'package:frontend_flutter/features/hr/presentation/hr_dashboard_screen.dart';
import 'package:frontend_flutter/features/procurement/data/datasources/procurement_api_service.dart';
import 'package:frontend_flutter/features/procurement/presentation/procurement_dashboard_screen.dart';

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

class _FakeProcurementApi extends ProcurementApiService {
  String lastPeriod = '';

  _FakeProcurementApi(super.client);

  @override
  Future<Map<String, dynamic>> getOverview({
    String? branchId,
    String period = 'all',
    int? year,
    int? month,
    String? businessDate,
  }) async {
    lastPeriod = period;
    return {
      'period': period,
      'branches': [
        {'branch_id': 'b-1', 'name': 'Ogijo'},
      ],
      'catalog_readiness': {
        'total_catalog_skus': 5,
        'cost_configured_skus': 4,
        'cost_pending_skus': 1,
      },
      'inventory_summary': {
        'units_available': 10,
        'units_on_hand': 12,
        'units_reserved': 2,
        'stocked_skus': 4,
        'inventory_cash_value': 500000.0,
        'inventory_60d_value': 600000.0,
        'inventory_cost_value': 350000.0,
      },
      'pnl_summary': {
        'units_sold': period == 'today' ? 1 : 8,
        'realized_package_revenue': 250000.0,
        'gross_profit': 70000.0,
        'net_realized_profit': 65000.0,
        'write_off_units': 0,
        'write_off_cost_loss': 0.0,
        'net_margin_pct': 26.0,
      },
      'pending_requisitions_count': 2,
      'pending_transfers_count': 1,
      'pending_adjustments_count': 3,
      'low_stock_alerts': [
        {
          'item_name': 'Generator',
          'sku_code': 'SKU-GEN',
          'location_name': 'Head Office Central Warehouse',
          'available_qty': 0,
          'reorder_level': 3,
        },
      ],
      'branch_summaries': [],
      'profit_breakdown_by_item': [],
      'recent_movements': [],
    };
  }

  @override
  Future<Map<String, dynamic>> getStockMatrix({
    String? category,
    String? search,
    bool inStockOnly = false,
  }) async {
    return {'branches': [], 'items': []};
  }
}

void main() {
  final hrUser = AuthUser(
    id: 'u-hr',
    username: 'hr1',
    fullName: 'HR Officer',
    role: 'HR',
    branch: 'Head Office',
    branchId: '',
  );
  final procUser = AuthUser(
    id: 'u-po',
    username: 'po1',
    fullName: 'Procurement Lead',
    role: 'Procurement Officer',
    branch: 'Head Office',
    branchId: '',
  );

  for (final size in [const Size(360, 800), const Size(1280, 900)]) {
    testWidgets('HrDashboardScreen shows staffing table and shortcuts at ${size.width.toInt()}px', (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() => tester.view.resetPhysicalSize());
      final (api, db) = _makeTestDeps();

      const summary = HrDashboardSummaryModel(
        schemaReady: true,
        totalStaff: 12,
        activeStaff: 10,
        inactiveStaff: 2,
        verifiedEmailCount: 8,
        unverifiedEmailCount: 2,
        email2faEnabledCount: 7,
        incompleteDossierCount: 3,
        failedLogins24h: 1,
        branchesMissingBm: 1,
        newHires30d: 2,
        exitsOrDeactivations30d: 1,
        transfers30d: 3,
        branchStaffingCoverage: [
          HrBranchStaffingItem(
            branchId: 'b-1',
            branchName: 'Kola',
            areaName: 'Area 1',
            hasBranchManager: false,
            branchManagerName: null,
            activeCoCount: 3,
            activeStaffCount: 3,
            inactiveCount: 0,
            incompleteDossiersCount: 1,
            unverifiedEmailCount: 1,
          ),
        ],
        byRole: [HrCountBreakdownItem(label: 'CO', count: 8)],
        byBranch: [HrCountBreakdownItem(label: 'Kola', count: 3)],
        recentTransfers: [],
        recentLogins: [],
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            authControllerProvider.overrideWith((ref) => _FakeAuthController(hrUser, api, db)),
            hrDashboardProvider.overrideWith((ref) async => summary),
          ],
          child: const MaterialApp(
            home: Scaffold(
              body: SingleChildScrollView(
                padding: EdgeInsets.all(12),
                child: HrDashboardScreen(),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Post / Transfer Staff'), findsOneWidget);
      expect(find.text('Branch Staffing Health'), findsOneWidget);
      expect(find.text('Vacant'), findsOneWidget);
      expect(find.text('View Staff'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  for (final size in [const Size(360, 800), const Size(1280, 900)]) {
    testWidgets('ProcurementDashboardScreen shows period switcher and action queue strip at ${size.width.toInt()}px', (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() => tester.view.resetPhysicalSize());
      final (api, db) = _makeTestDeps();
      final fakeApi = _FakeProcurementApi(api);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            authControllerProvider.overrideWith((ref) => _FakeAuthController(procUser, api, db)),
            procurementApiServiceProvider.overrideWithValue(fakeApi),
          ],
          child: const MaterialApp(
            home: Scaffold(
              body: SingleChildScrollView(
                padding: EdgeInsets.all(12),
                child: ProcurementDashboardScreen(),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Pending Branch Requisitions'), findsOneWidget);
      expect(find.text('Pending Stock Transfers'), findsOneWidget);
      expect(find.text('Pending Stock Adjustments'), findsOneWidget);
      expect(find.text('Low-Stock SKUs'), findsOneWidget);
      expect(find.text('All-Time'), findsOneWidget);
      await tester.ensureVisible(find.text('Today'));
      await tester.tap(find.text('Today'));
      await tester.pumpAndSettle();
      expect(fakeApi.lastPeriod, 'today');
      expect(tester.takeException(), isNull);
    });
  }
}
