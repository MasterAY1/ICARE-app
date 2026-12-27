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
import 'package:frontend_flutter/features/admin/data/models/admin_dashboard_models.dart';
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
  int sweepExecuteCount = 0;
  int sweepPreviewCount = 0;
  _FakeSystemAdminApi(super.client, {required this.isSuperAdmin});

  @override
  Future<Map<String, dynamic>> runOverdueSweep({
    String? branchId,
    bool dryRun = false,
    bool includeGlReclassification = true,
  }) async {
    if (dryRun) {
      sweepPreviewCount++;
      return {
        'success': true,
        'dry_run': true,
        'scope': branchId ?? 'All Branches',
        'loans_evaluated': 8,
        'overdue_schedules_marked': 5,
        'new_defaulters_count': 1,
        'collection_performance_logged': 5,
        'gl_reclassified_net_delta': 82000.0,
        'warnings': [
          {
            'branch_name': 'Sagamu 1',
            'message': 'Sagamu 1: Post branch opening loan balance cutover before reclassifying.',
          },
        ],
        'message': 'Preview ready for 8 open loans.',
      };
    }
    sweepExecuteCount++;
    return {
      'success': true,
      'dry_run': false,
      'scope': branchId ?? 'All Branches',
      'loans_evaluated': 8,
      'overdue_schedules_marked': 5,
      'new_defaulters_count': 1,
      'collection_performance_logged': 5,
      'gl_reclassified_net_delta': 82000.0,
      'warnings': const [],
      'message': 'Evaluated 8 open loan(s) across 2 branch(es): 5 overdue installment(s) marked.',
    };
  }

  @override
  Future<List<Map<String, dynamic>>> getOverdueSweepHistory({int limit = 5}) async {
    if (sweepExecuteCount == 0) {
      return const [];
    }
    return [
      {
        'id': 'audit-1',
        'ran_at': '2026-12-27T00:15:00+00:00',
        'trigger_source': 'SUPER_ADMIN_MANUAL',
        'scope': 'ALL_BRANCHES',
        'summary': 'Evaluated 8 open loan(s) across 2 branch(es).',
      },
    ];
  }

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
              {'entity': 'loans', 'label': 'Loans', 'has_branch': true, 'category': 'Core Portfolio', 'immutable': false},
              {'entity': 'audit_logs', 'label': 'System Audit Logs (Immutable)', 'has_branch': false, 'category': 'Immutable Ledger', 'immutable': true},
            ]
          : const [],
    };
  }

  @override
  Future<SystemTelemetryModel> getSystemTelemetry() async =>
      const SystemTelemetryModel(
        projectionEngineStatus: 'Live (12 ms)',
        pendingEventBacklog: 0,
        offlineDeviceSyncStatus: '2/2 Field Branches EOD Closed',
        databaseCluster: 'Connected (12 ms)',
        immutableAuditState: 'Verified Balanced (188 ledger rows)',
        totalLedgerEntries: 188,
        ledgerVariance: 0.0,
        ledgerBalanced: true,
        dbLatencyMs: 12.0,
      );

  @override
  Future<Map<String, dynamic>> getApprovalsSummary({String? branchId}) async {
    return {
      'counts': {
        'withdrawals': 0,
        'reversals': 0,
        'treasury': 0,
        'profile_updates': 0,
        'transfers': 0,
        'eod': 0,
        'total': 0,
      },
      'withdrawals': const [],
      'reversals': const [],
      'treasury_requests': const [],
      'profile_updates': const [],
      'transfers': const [],
      'eod_confirmations': const [],
    };
  }

  @override
  Future<Map<String, dynamic>> listLoans({
    String? branchId,
    String? status,
    String? officerId,
    String? search,
    int limit = 50,
    int offset = 0,
  }) async {
    return {
      'total': 1,
      'items': [
        {
          'loan_id': 'loan-12345678',
          'client_id': 'c-1',
          'client_name': 'Bimbo Adeyemi',
          'client_code': 'OGI-01-001',
          'branch_id': 'b-1',
          'branch_name': 'Ogijo',
          'officer_id': 'u-co1',
          'officer_name': 'Ada Obi',
          'product_name': 'Weekly 12W',
          'status': 'Active',
          'loan_amount': 100000.0,
          'active_credit': 80000.0,
          'total_due': 112000.0,
          'admin_notes': '',
        },
      ],
    };
  }

  @override
  Future<Map<String, dynamic>> getHierarchy() async {
    return {
      'regions': [
        {'region_id': 'reg-1', 'name': 'Default Region'},
      ],
      'zones': [
        {'zone_id': 'zone-1', 'region_id': 'reg-1', 'name': 'Default Zone', 'region_name': 'Default Region'},
      ],
    };
  }

  @override
  Future<List<Map<String, dynamic>>> listEodStatus({
    String? branchId,
    String? dateFrom,
    String? dateTo,
    String? status,
  }) async =>
      const [];

  @override
  Future<List<Map<String, dynamic>>> listMonthlyReports({
    String? branchId,
    int? year,
    String? status,
  }) async =>
      const [];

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
  Future<Map<String, dynamic>> getOverview({
    String? branchId,
    String period = 'all',
    int? year,
    int? month,
    String? businessDate,
  }) async {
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
      home: const Scaffold(
        body: SingleChildScrollView(
          padding: EdgeInsets.all(16),
          child: SystemControlScreen(),
        ),
      ),
    ),
  );
}

Future<void> _tapTab(WidgetTester tester, String label) async {
  final finder = find.byKey(ValueKey<String>('sc_tab_$label'));
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
  await tester.pumpAndSettle();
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

  testWidgets('Super Admin sees all 8 tabs and unlocked technical zone, maintenance, & asset governance writes', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 900));
    await tester.pumpWidget(_wrapScreen(role: 'Super Admin', isSuperAdmin: true));
    await tester.pumpAndSettle();

    expect(find.text('System Control Hub'), findsOneWidget);
    expect(find.text('Super Admin Access'), findsOneWidget);
    expect(find.text('Weekly 12W'), findsOneWidget);
    expect(find.byKey(const ValueKey<String>('sc_tab_System Maintenance')), findsOneWidget);

    // Switch to Asset Governance: Super Admin sees Hub shortcut & Bulk Update Costs write controls
    await _tapTab(tester, 'Asset Governance');
    expect(find.text('Open Asset & Procurement Hub'), findsOneWidget);
    expect(find.text('Bulk Update Costs'), findsOneWidget);
    expect(find.text('6KG CYLINDER'), findsOneWidget);

    // Switch to Groups
    await _tapTab(tester, 'Groups');
    expect(find.text('Progressive Women'), findsOneWidget);
    expect(find.text('Sync Seq'), findsOneWidget);

    // Switch to Members
    await _tapTab(tester, 'Members');
    expect(find.text('Bimbo Adeyemi'), findsOneWidget);

    // Switch to Branches & System: Super Admin sees unlocked Technical Zone & Hierarchy
    await _tapTab(tester, 'Branches & System');
    expect(find.text('Super Admin Technical Zone'), findsOneWidget);
    expect(find.text('Super Admin Technical Controls Locked'), findsNothing);
    expect(find.text('Organization Regions & Supervisory Zones'), findsOneWidget);

    // Switch to Approvals & Reversals
    await _tapTab(tester, 'Approvals & Reversals');
    expect(find.text('Request Reversal'), findsOneWidget);

    // Switch to Loans & Schedules
    await _tapTab(tester, 'Loans & Schedules');
    expect(find.text('Repayment Schedule Alignment & Holiday Shift (Super Admin)'), findsOneWidget);

    // Switch to System Maintenance
    await _tapTab(tester, 'System Maintenance');
    expect(find.text('Dates & EOD'), findsOneWidget);
    expect(find.text('Records Explorer'), findsOneWidget);
  });

  testWidgets('Regular Admin gets 7 operational tabs while System Maintenance & asset governance writes stay locked', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 900));
    await tester.pumpWidget(_wrapScreen(role: 'Admin', isSuperAdmin: false));
    await tester.pumpAndSettle();

    expect(find.text('Administrator Access'), findsOneWidget);
    expect(find.text('Weekly 12W'), findsOneWidget);
    expect(find.byKey(const ValueKey<String>('sc_tab_Approvals & Reversals')), findsOneWidget);
    expect(find.byKey(const ValueKey<String>('sc_tab_Loans & Schedules')), findsOneWidget);
    expect(find.byKey(const ValueKey<String>('sc_tab_System Maintenance')), findsNothing);

    await _tapTab(tester, 'Asset Governance');
    expect(find.text('Catalog Governance Mode'), findsOneWidget);
    expect(find.text('Bulk Update Costs'), findsNothing);

    await _tapTab(tester, 'Branches & System');
    expect(find.text('Super Admin Technical Controls Locked'), findsOneWidget);
    expect(find.text('Super Admin Technical Zone'), findsNothing);

    await _tapTab(tester, 'Loans & Schedules');
    expect(find.byKey(const ValueKey<String>('sc_btn_preview_overdue_sweep')), findsNothing);
    expect(find.byKey(const ValueKey<String>('sc_btn_run_overdue_sweep')), findsNothing);
  });

  testWidgets('Super Admin can preview and confirm Overdue & Ledger Sync Sweep with clean corporate copy', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 900));
    await tester.pumpWidget(_wrapScreen(role: 'Super Admin', isSuperAdmin: true));
    await tester.pumpAndSettle();

    await _tapTab(tester, 'Loans & Schedules');
    expect(find.text('Overdue & Ledger Sync Sweep'), findsOneWidget);
    expect(find.text('No automated overdue sweeps recorded yet.'), findsOneWidget);

    // Zero internal codes leaked into user-facing UI
    expect(find.textContaining('1200'), findsNothing);
    expect(find.textContaining('1210'), findsNothing);
    expect(find.textContaining('BIA-'), findsNothing);
    expect(find.textContaining('BR-'), findsNothing);

    final previewBtn = find.byKey(const ValueKey<String>('sc_btn_preview_overdue_sweep'));
    await tester.ensureVisible(previewBtn);
    await tester.tap(previewBtn);
    await tester.pumpAndSettle();

    expect(find.textContaining('Preview Summary'), findsOneWidget);
    expect(find.textContaining('Sagamu 1: Post branch opening loan balance cutover'), findsOneWidget);

    final runBtn = find.byKey(const ValueKey<String>('sc_btn_run_overdue_sweep'));
    await tester.ensureVisible(runBtn);
    await tester.tap(runBtn);
    await tester.pumpAndSettle();

    expect(find.text('Confirm Overdue & Ledger Sync'), findsOneWidget);
    final confirmBtn = find.byKey(const ValueKey<String>('sc_btn_confirm_overdue_sweep'));
    await tester.tap(confirmBtn);
    await tester.pumpAndSettle();

    expect(find.textContaining('Preview Summary'), findsNothing);
    expect(find.textContaining('Super Admin: Evaluated 8 open loan(s)'), findsOneWidget);
  });
}
