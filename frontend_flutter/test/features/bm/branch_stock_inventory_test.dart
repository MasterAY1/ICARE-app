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
import 'package:frontend_flutter/features/bm/data/datasources/branch_stock_api_service.dart';
import 'package:frontend_flutter/features/bm/data/models/branch_stock_models.dart';
import 'package:frontend_flutter/features/bm/presentation/branch_stock_screen.dart';
import 'package:frontend_flutter/features/procurement/data/datasources/procurement_api_service.dart';
import 'package:frontend_flutter/features/procurement/presentation/widgets/ho_stock_operations_tab.dart';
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

class _FakeBranchStockApi extends BranchStockApiService {
  final bool canBranchWrite;
  final bool canHoApprove;
  final bool canSeeCost;

  _FakeBranchStockApi(
    super.apiClient, {
    required this.canBranchWrite,
    this.canHoApprove = false,
    this.canSeeCost = false,
  });

  @override
  Future<BranchStockOverviewModel> getOverview({
    String? branchId,
    String? category,
    String? search,
    String? stockFilter,
    bool inStockOnly = false,
  }) async {
    return BranchStockOverviewModel.fromJson({
      'branch_id': 'br-ogi',
      'branch_name': 'Ogijo',
      'branches': [
        {'branch_id': 'br-ogi', 'name': 'Ogijo', 'code': 'OGI'},
        {'branch_id': 'br-ibd', 'name': 'Ibadan', 'code': 'IBD'},
      ],
      'all_destination_branches': [
        {'branch_id': 'br-ogi', 'name': 'Ogijo', 'code': 'OGI'},
        {'branch_id': 'br-ibd', 'name': 'Ibadan', 'code': 'IBD'},
      ],
      'categories': ['PHONES'],
      'permissions': {
        'can_branch_write': canBranchWrite,
        'can_ho_approve': canHoApprove,
        'can_see_cost': canSeeCost,
        'is_read_only': !canBranchWrite && !canHoApprove,
      },
      'pending_counts': {
        'incoming_dispatches': 1,
        'pending_transfers_out': 0,
        'open_requisitions': 1,
        'pending_adjustments': 1,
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
        'incoming_in_transit_units': 4,
        'total_inventory_cash_value': 1350000.0,
        'total_inventory_easy_buy_60d_value': 1500000.0,
        'total_inventory_easy_buy_120d_value': 1650000.0,
        if (canSeeCost) 'total_inventory_cost_value': 1000000.0,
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
          if (canSeeCost) 'unit_cost_price': 100000.0,
          'quantity_on_hand': 10,
          'quantity_reserved': 2,
          'quantity_pending_transfer': 0,
          'quantity_in_transit_out': 0,
          'reorder_level': 4,
          'quantity_available': 8,
          'is_low_stock': false,
          'in_stock': true,
        }
      ],
    });
  }

  @override
  Future<List<StockDispatchModel>> listDispatches({
    String? branchId,
    String? direction,
    String? statusFilter,
  }) async {
    return [
      StockDispatchModel.fromJson({
        'dispatch_id': 'dsp-1',
        'waybill_code': 'DSP-2026-1001',
        'dispatch_type': 'HO_TO_BRANCH',
        'source_location_type': 'HO_WAREHOUSE',
        'source_name': 'Head Office Central Warehouse',
        'destination_branch_id': 'br-ogi',
        'destination_name': 'Ogijo',
        'status': 'IN_TRANSIT',
        'created_at': '2026-12-06T10:00:00Z',
        'total_units': 4,
        'total_received_units': 0,
        'can_confirm': canBranchWrite,
        'can_ho_review': false,
        'can_cancel': false,
        'lines': [
          {
            'line_id': 'ln-1',
            'item_id': 'item-phn',
            'sku_code': 'PHN-001',
            'item_name': 'Samsung A06 4/64',
            'quantity_dispatched': 4,
            'source_available': 20,
            'destination_available': 8,
            'unit_cash_price_snapshot': 135000.0,
          }
        ],
      }),
    ];
  }

  @override
  Future<List<StockRequisitionModel>> listRequisitions({String? branchId, String? statusFilter}) async => [];

  @override
  Future<List<StockAdjustmentRequestModel>> listAdjustments({String? branchId, String? statusFilter}) async => [];

  @override
  Future<MonthlyStockReportModel> getMonthlyReport({
    String? branchId,
    required int year,
    required int month,
  }) async {
    return MonthlyStockReportModel.fromJson({
      'report_id': null,
      'branch_id': 'br-ogi',
      'branch_name': 'Ogijo',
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
      'can_submit': canBranchWrite,
      'can_ho_review': canHoApprove,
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
        }
      ],
    });
  }

  @override
  Future<List<StockMovementModel>> listMovements({
    String? branchId,
    String? movementType,
    String? saleType,
    String? search,
  }) async =>
      [];
}

class _FakeProcurementApi extends ProcurementApiService {
  _FakeProcurementApi(super.client);

  @override
  Future<Map<String, dynamic>> getHoWarehouseStock({
    String? category,
    String? search,
    bool inStockOnly = false,
  }) async {
    return {
      'head_office_unit_id': '10000000-0000-4000-8000-000000000004',
      'unit_name': 'Procurement & Assets',
      'summary': {
        'units_available': 25,
        'units_in_transit_out': 0,
      },
      'items': [
        {
          'item_id': 'item-phn',
          'sku_code': 'PHN-001',
          'category': 'PHONES',
          'item_name': 'Samsung A06 4/64',
          'quantity_on_hand': 25,
          'quantity_available': 25,
          'quantity_in_transit_out': 0,
          'reorder_level': 5,
          'cash_and_carry_price': 135000.0,
          'unit_cost_price': 100000.0,
        }
      ],
    };
  }

  @override
  Future<Map<String, dynamic>> listDispatches({String? branchId, String? statusFilter}) async {
    return {
      'items': [
        {
          'dispatch_id': 'trf-1',
          'waybill_code': 'TRF-2026-2001',
          'dispatch_type': 'INTER_BRANCH',
          'source_name': 'Ogijo',
          'destination_name': 'Ibadan',
          'status': 'PENDING_HO_APPROVAL',
          'can_ho_review': true,
          'lines': [
            {
              'item_id': 'item-phn',
              'sku_code': 'PHN-001',
              'item_name': 'Samsung A06 4/64',
              'quantity_dispatched': 3,
              'source_available': 8,
              'destination_available': 1,
            }
          ],
        }
      ],
    };
  }

  @override
  Future<Map<String, dynamic>> listRequisitions({String? branchId, String? statusFilter}) async => {'items': []};

  @override
  Future<Map<String, dynamic>> listAdjustments({String? branchId, String? statusFilter}) async => {'items': []};

  @override
  Future<Map<String, dynamic>> listMonthlyReports({String? statusFilter}) async => {'items': []};
}

AuthUser _user(String role) => AuthUser(
      id: 'u-${role.toLowerCase().replaceAll(' ', '_')}',
      username: 'test_user',
      fullName: '$role User',
      role: role,
      branch: role == 'Branch Manager' || role == 'Credit Officer' ? 'Ogijo' : 'Head Office',
      branchId: role == 'Branch Manager' || role == 'Credit Officer' ? 'br-ogi' : null,
      orgScope: role == 'Branch Manager' || role == 'Credit Officer' ? 'BRANCH' : 'HEAD_OFFICE',
    );

List<Override> _overrides(
  AuthUser user, {
  bool canBranchWrite = false,
  bool canHoApprove = false,
  bool canSeeCost = false,
  String activePage = 'Stock Inventory',
}) {
  final conn = _StaticConn();
  final db = OfflineDatabaseService(useMemoryStore: true);
  final client = ApiClient(
    connectivityService: conn,
    offlineDb: db,
    adapter: _NoopAdapter(),
    isWebOverride: false,
  );
  return [
    connectivityServiceProvider.overrideWithValue(conn),
    offlineDatabaseServiceProvider.overrideWithValue(db),
    apiClientProvider.overrideWithValue(client),
    authControllerProvider.overrideWith((_) => _FakeAuthController(user, client, db)),
    themeControllerProvider.overrideWith((_) => ThemeController(autoLoad: false)),
    activeCoPageProvider.overrideWith((_) => activePage),
    branchStockApiServiceProvider.overrideWithValue(
      _FakeBranchStockApi(
        client,
        canBranchWrite: canBranchWrite,
        canHoApprove: canHoApprove,
        canSeeCost: canSeeCost,
      ),
    ),
    procurementApiServiceProvider.overrideWithValue(_FakeProcurementApi(client)),
  ];
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('Branch Stock Inventory Screen & RBAC', () {
    testWidgets('Branch Manager sees 6 tabs, retail-only prices, confirm receipt, monthly split, and zero local purchase controls', (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        ProviderScope(
          key: const ValueKey('scope-bm-screen'),
          overrides: _overrides(_user('Branch Manager'), canBranchWrite: true, canSeeCost: false),
          child: MaterialApp(
            theme: IcareTheme.lightTheme,
            home: const Scaffold(
              body: SingleChildScrollView(child: BranchStockScreen()),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Branch Stock Inventory Control'), findsOneWidget);
      expect(find.text('Read-Only Oversight'), findsNothing);
      expect(find.text('Branch Stock'), findsOneWidget);
      expect(find.text('Dispatches & Transfers'), findsOneWidget);
      expect(find.text('Requisitions'), findsOneWidget);
      expect(find.text('Count & Write-Offs'), findsOneWidget);
      expect(find.text('Monthly Report'), findsOneWidget);
      expect(find.text('Movement Audit Log'), findsOneWidget);

      // Retail-only cost masking & no local purchase controls
      expect(find.text('Unit Cost'), findsNothing);
      expect(find.text('Reorder'), findsOneWidget);
      expect(find.textContaining('Local Purchase'), findsNothing);

      // Switch to Dispatches & Transfers -> confirm button present
      await tester.tap(find.text('Dispatches & Transfers').first);
      await tester.pumpAndSettle();
      expect(find.text('Inspect & Confirm Receipt'), findsOneWidget);

      // Switch to Monthly Report -> Asset Loan vs Cash & Carry split + submit button
      await tester.tap(find.text('Monthly Report').first);
      await tester.pumpAndSettle();
      expect(find.text('SOLD (ASSET LOAN)'), findsOneWidget);
      expect(find.text('SOLD (CASH & CARRY)'), findsOneWidget);
      expect(find.text('Asset Loan Sales'), findsOneWidget);
      expect(find.text('Cash & Carry Sales'), findsOneWidget);
      expect(find.text('Submit Monthly Stock Report'), findsOneWidget);
    });

    testWidgets('Read-only oversight roles see badge and zero mutating branch buttons', (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      for (final roRole in ['Auditor', 'Area Manager', 'Director', 'Account Manager', 'Procurement Officer']) {
        await tester.pumpWidget(
          ProviderScope(
            key: ValueKey('scope-ro-$roRole'),
            overrides: _overrides(
              _user(roRole),
              canBranchWrite: false,
              canHoApprove: roRole == 'Procurement Officer',
              canSeeCost: roRole != 'Area Manager',
            ),
            child: MaterialApp(
              theme: IcareTheme.lightTheme,
              home: const Scaffold(
                body: SingleChildScrollView(child: BranchStockScreen()),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Read-Only Oversight'), findsOneWidget, reason: '$roRole should see read-only badge');
        expect(find.text('Reorder'), findsNothing, reason: '$roRole should not see Reorder edit action');

        await tester.tap(find.text('Monthly Report').first);
        await tester.pumpAndSettle();
        expect(find.text('Submit Monthly Stock Report'), findsNothing);
      }
    });

    testWidgets('CoAppScaffold shows Stock Inventory for permitted roles and hides for CO & HR', (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      for (final allowedRole in [
        'Branch Manager',
        'Area Manager',
        'Account Manager',
        'Director',
        'Auditor',
        'Procurement Officer',
        'Admin',
      ]) {
        await tester.pumpWidget(
          ProviderScope(
            key: ValueKey('scope-nav-$allowedRole'),
            overrides: _overrides(
              _user(allowedRole),
              canBranchWrite: allowedRole == 'Branch Manager' || allowedRole == 'Admin',
              canHoApprove: allowedRole == 'Procurement Officer',
              canSeeCost: allowedRole != 'Branch Manager' && allowedRole != 'Area Manager',
              activePage: 'Stock Inventory',
            ),
            child: MaterialApp(theme: IcareTheme.lightTheme, home: const CoAppScaffold()),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        expect(find.text('Stock Inventory'), findsOneWidget, reason: '$allowedRole should see Stock Inventory nav');
        expect(find.text('Branch Stock Inventory Control'), findsOneWidget);
      }

      for (final deniedRole in ['Credit Officer', 'HR']) {
        await tester.pumpWidget(
          ProviderScope(
            key: ValueKey('scope-nav-denied-$deniedRole'),
            overrides: _overrides(_user(deniedRole), activePage: 'Settings & Profile'),
            child: MaterialApp(theme: IcareTheme.lightTheme, home: const CoAppScaffold()),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        expect(find.text('Stock Inventory'), findsNothing, reason: '$deniedRole must not see Stock Inventory nav');
      }
    });

    testWidgets('HoStockOperationsTab renders HO Central Warehouse and transfer approval queue with live branch availability at 1280px', (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        ProviderScope(
          key: const ValueKey('scope-ho-ops'),
          overrides: _overrides(_user('Procurement Officer'), canHoApprove: true, canSeeCost: true),
          child: MaterialApp(
            theme: IcareTheme.lightTheme,
            home: Scaffold(
              body: SingleChildScrollView(
                child: HoStockOperationsTab(
                  canEdit: true,
                  branches: const [
                    {'branch_id': 'br-ogi', 'name': 'Ogijo'},
                    {'branch_id': 'br-ibd', 'name': 'Ibadan'},
                  ],
                  matrixItems: const [],
                  onParentReload: () {},
                  onFlash: ({String? success, String? error}) {},
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('HO Central Warehouse'), findsOneWidget);
      expect(find.text('Dispatch Stock to Branch'), findsOneWidget);
      expect(find.text('Samsung A06 4/64'), findsOneWidget);

      await tester.tap(find.textContaining('Transfers & Waybills').first);
      await tester.pumpAndSettle();

      expect(find.textContaining('TRF-2026-2001'), findsOneWidget);
      expect(find.textContaining('Source Avail: 8 | Dest Avail: 1'), findsOneWidget);
      expect(find.text('Approve & Dispatch'), findsOneWidget);
    });
  });
}
