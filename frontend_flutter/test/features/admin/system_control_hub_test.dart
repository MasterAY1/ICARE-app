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
import 'package:frontend_flutter/core/auth/role_utils.dart';
import 'package:frontend_flutter/core/auth/session_storage_base.dart';
import 'package:frontend_flutter/core/network/api_client.dart';
import 'package:frontend_flutter/core/offline/connectivity_service.dart';
import 'package:frontend_flutter/core/offline/offline_database_service.dart';
import 'package:frontend_flutter/core/theme/icare_theme.dart';
import 'package:frontend_flutter/core/theme/theme_controller.dart';
import 'package:frontend_flutter/features/admin/data/datasources/system_admin_api_service.dart';
import 'package:frontend_flutter/features/admin/presentation/system_control_screen.dart';
import 'package:frontend_flutter/features/procurement/data/datasources/procurement_api_service.dart';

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

class _FakeSystemAdminApi extends SystemAdminApiService {
  final bool isSuperAdmin;
  _FakeSystemAdminApi(super.client, {required this.isSuperAdmin});

  @override
  Future<Map<String, dynamic>> getOverview() async {
    return {
      'is_super_admin': isSuperAdmin,
      'counts': {
        'branches': 1,
        'products_active': 1,
        'products_total': 1,
        'groups': 1,
        'members': 1,
        'catalog_items': 1,
        'inventory_rows': 1,
      },
      'branches': [
        {
          'branch_id': 'b-1',
          'name': 'Ogijo',
          'code': 'OGI',
          'is_active': true,
          'dormancy_threshold_days': 90,
        },
      ],
      'officers': [
        {
          'id': 'u-co1',
          'username': 'OGI_CO1',
          'full_name': 'Ada Obi',
          'branch_id': 'b-1',
          'role': 'Credit Officer',
          'is_active': true,
        },
      ],
      'client_statuses': [
        {'status_id': 's-1', 'name': 'Registered', 'is_system': true},
        {'status_id': 's-2', 'name': 'Inactive (Savings Only)', 'is_system': false},
      ],
      'inspectable_tables': isSuperAdmin
          ? [
              {'entity': 'loans', 'label': 'Loans', 'has_branch': true},
              {'entity': 'audit_logs', 'label': 'System Audit Logs (Immutable)', 'has_branch': false},
            ]
          : const [],
    };
  }

  @override
  Future<List<Map<String, dynamic>>> listProducts({bool includeDeleted = false}) async {
    return [
      {
        'product_id': 'p-1',
        'name': 'Weekly 12W',
        'product_category': 'Finance',
        'repayment_cycle': 'Weekly',
        'freq': 'Weekly',
        'installments': 12,
        'max_term': 12,
        'interest_rate': 12.0,
        'markup_rate': 11.0,
        'contingency_rate': 1.0,
        'rounding_rule': 50,
        'is_active': true,
        'is_deleted': false,
        'is_one_time': false,
        'active_loans_count': 2,
        'linked_loans_count': 5,
      },
    ];
  }

  @override
  Future<Map<String, dynamic>> listGroups({
    String? branchId,
    String? officerId,
    String? search,
    bool includeDeleted = false,
    int limit = 100,
    int offset = 0,
  }) async {
    return {
      'total': 1,
      'items': [
        {
          'group_id': 'g-1',
          'name': 'Progressive Women',
          'group_number': '01',
          'meeting_day': 'Monday',
          'branch_id': 'b-1',
          'branch_name': 'Ogijo',
          'officer_id': 'u-co1',
          'officer_name': 'Ada Obi',
          'leader_name': 'Iya Bose',
          'status': 'Active',
          'member_count': 12,
          'is_deleted': false,
        },
      ],
    };
  }

  @override
  Future<Map<String, dynamic>> listMembers({
    String? branchId,
    String? groupId,
    String? status,
    String? search,
    bool includeDeleted = false,
    int limit = 50,
    int offset = 0,
  }) async {
    return {
      'total': 1,
      'items': [
        {
          'client_id': 'c-1',
          'client_code': 'OGI-01-001',
          'name': 'Bimbo Adeyemi',
          'phone': '08012345678',
          'branch_id': 'b-1',
          'branch_name': 'Ogijo',
          'group_id': 'g-1',
          'group_name': 'Progressive Women (#01)',
          'officer_id': 'u-co1',
          'officer_name': 'Ada Obi',
          'status': 'Registered',
          'active_loans_count': 0,
          'is_deleted': false,
        },
      ],
    };
  }

  @override
  Future<List<Map<String, dynamic>>> listBranches() async {
    return [
      {
        'branch_id': 'b-1',
        'name': 'Ogijo',
        'code': 'OGI',
        'is_active': true,
        'dormancy_threshold_days': 90,
        'staff_count': 5,
        'misc_officer_id': 'u-co1',
        'misc_officer_name': 'Ada Obi',
      },
    ];
  }

  @override
  Future<List<Map<String, dynamic>>> listSettings() async {
    return [
      {
        'key': 'core_banking_version',
        'value': '2.4',
        'description': 'Core schema status',
        'is_protected': false,
      },
    ];
  }
}

class _FakeProcurementApi extends ProcurementApiService {
  _FakeProcurementApi(super.client);

  @override
  Future<Map<String, dynamic>> getOverview({String? branchId}) async {
    return {
      'catalog_items': [
        {
          'item_id': 'sku-1',
          'sku_code': 'CYL-06',
          'item_name': '6KG CYLINDER',
          'category': 'GAS CYLINDER',
          'supplier_name': 'Prime Gas',
          'unit_cost_price': 20000.0,
          'cash_and_carry_price': 26000.0,
          'easy_buy_60d_price': 29120.0,
          'easy_buy_120d_price': 31460.0,
          'total_on_hand': 5,
          'is_active': true,
        },
      ],
      'recent_movements': const [],
    };
  }

  @override
  Future<Map<String, dynamic>> getStockMatrix({
    String? category,
    String? search,
    bool inStockOnly = false,
  }) async {
    return {
      'branches': [
        {'branch_id': 'b-1', 'name': 'Ogijo', 'code': 'OGI'},
      ],
      'rows': [
        {
          'item_id': 'sku-1',
          'sku_code': 'CYL-06',
          'item_name': '6KG CYLINDER',
          'category': 'GAS CYLINDER',
          'total_available': 5,
          'branch_counts': {
            'b-1': {'on_hand': 5, 'reserved': 0, 'available': 5},
          },
        },
      ],
    };
  }
}

Widget _wrapScreen({required String role, required bool isSuperAdmin}) {
  final conn = _StaticConn();
  final db = OfflineDatabaseService(useMemoryStore: true);
  final client = ApiClient(
    connectivityService: conn,
    offlineDb: db,
    adapter: _NoopHttpAdapter(),
    isWebOverride: false,
  );
  final user = AuthUser(
    id: 'u-admin',
    username: isSuperAdmin ? 'Master' : 'admin',
    fullName: isSuperAdmin ? 'Master_AY' : 'Regular Admin',
    role: role,
    branch: 'Head Office',
    branchId: 'ho-1',
  );

  return ProviderScope(
    overrides: [
      connectivityServiceProvider.overrideWithValue(conn),
      offlineDatabaseServiceProvider.overrideWithValue(db),
      apiClientProvider.overrideWithValue(client),
      authControllerProvider.overrideWith((_) => _FakeAuthController(user, client, db)),
      themeControllerProvider.overrideWith((_) => ThemeController(autoLoad: false)),
      systemAdminApiServiceProvider.overrideWithValue(_FakeSystemAdminApi(client, isSuperAdmin: isSuperAdmin)),
      procurementApiServiceProvider.overrideWithValue(_FakeProcurementApi(client)),
    ],
    child: MaterialApp(
      theme: IcareTheme.lightTheme,
      home: Scaffold(
        body: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: const SystemControlScreen(),
        ),
      ),
    ),
  );
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('IcareRoleUtils distinguishes Super Admin from regular Admin cleanly', () {
    expect(IcareRoleUtils.isAdmin('Admin'), isTrue);
    expect(IcareRoleUtils.isAdmin('Super Admin'), isTrue);
    expect(IcareRoleUtils.isSuperAdmin('Super Admin'), isTrue);
    expect(IcareRoleUtils.isSuperAdmin('SUPER_ADMIN'), isTrue);
    expect(IcareRoleUtils.isSuperAdmin('Admin'), isFalse);
  });

  testWidgets('Super Admin sees all 6 tabs and unlocked technical zone & procurement writes', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 900));
    await tester.pumpWidget(_wrapScreen(role: 'Super Admin', isSuperAdmin: true));
    await tester.pumpAndSettle();

    expect(find.text('System Control Hub'), findsOneWidget);
    expect(find.text('Super Admin Access'), findsOneWidget);
    expect(find.text('Weekly 12W'), findsOneWidget);

    // Switch to Procurement: Super Admin sees Add SKU write control
    await tester.tap(find.byKey(const ValueKey<String>('sc_tab_Procurement')));
    await tester.pumpAndSettle();
    expect(find.text('Add SKU'), findsOneWidget);
    expect(find.text('6KG CYLINDER'), findsOneWidget);

    // Switch to Inventory: Super Admin sees Transfer Stock
    await tester.tap(find.byKey(const ValueKey<String>('sc_tab_Inventory')));
    await tester.pumpAndSettle();
    expect(find.text('Transfer Stock'), findsOneWidget);

    // Switch to Groups
    await tester.tap(find.byKey(const ValueKey<String>('sc_tab_Groups')));
    await tester.pumpAndSettle();
    expect(find.text('Progressive Women'), findsOneWidget);

    // Switch to Members
    await tester.tap(find.byKey(const ValueKey<String>('sc_tab_Members')));
    await tester.pumpAndSettle();
    expect(find.text('Bimbo Adeyemi'), findsOneWidget);

    // Switch to Branches & System: Super Admin sees unlocked Technical Zone
    await tester.tap(find.byKey(const ValueKey<String>('sc_tab_Branches & System')));
    await tester.pumpAndSettle();
    expect(find.text('Super Admin Technical Zone'), findsOneWidget);
    expect(find.text('Super Admin Technical Controls Locked'), findsNothing);
  });

  testWidgets('Regular Admin gets shared operational tabs while technical & procurement writes stay locked', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 900));
    await tester.pumpWidget(_wrapScreen(role: 'Admin', isSuperAdmin: false));
    await tester.pumpAndSettle();

    expect(find.text('Administrator Access'), findsOneWidget);
    expect(find.text('Weekly 12W'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey<String>('sc_tab_Procurement')));
    await tester.pumpAndSettle();
    expect(find.text('Read-Only Catalog View'), findsOneWidget);
    expect(find.text('Add SKU'), findsNothing);

    await tester.tap(find.byKey(const ValueKey<String>('sc_tab_Branches & System')));
    await tester.pumpAndSettle();
    expect(find.text('Super Admin Technical Controls Locked'), findsOneWidget);
    expect(find.text('Super Admin Technical Zone'), findsNothing);
  });
}
