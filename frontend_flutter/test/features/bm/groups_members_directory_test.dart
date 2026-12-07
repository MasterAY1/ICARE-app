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
import 'package:frontend_flutter/core/widgets/icare_status_badge.dart';
import 'package:frontend_flutter/features/bm/data/datasources/groups_directory_api_service.dart';
import 'package:frontend_flutter/features/bm/data/models/groups_directory_models.dart';
import 'package:frontend_flutter/features/bm/presentation/groups_members_screen.dart';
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

class _FakeGroupsDirectoryApi extends GroupsDirectoryApiService {
  final bool readOnly;
  int portfolioExecuteCalls = 0;

  _FakeGroupsDirectoryApi(super.apiClient, {this.readOnly = false});

  @override
  Future<GroupDirectoryListResponseModel> listGroups({
    String? branchId,
    String? officerId,
    String? meetingDay,
    String? statusFilter,
    String? search,
    int limit = 50,
    int offset = 0,
  }) async {
    return GroupDirectoryListResponseModel.fromJson({
      'items': [
        {
          'group_id': 'grp-1',
          'name': 'Unity Market',
          'group_number': 'G-01',
          'meeting_day': 'Monday',
          'meeting_location': 'Ogijo Town Hall',
          'branch_id': 'br-ogi',
          'branch_name': 'Ogijo',
          'officer_id': 'co-1',
          'officer_name': 'Ada Obi',
          'leader_client_id': 'cli-1',
          'leader_name': 'Grace Okafor',
          'leader_phone': null,
          'leader_linked': true,
          'status': 'Active',
          'member_count': 2,
          'active_loan_count': 1,
          'outstanding_balance': 85000,
          'group_savings_balance': 12000,
          'lifecycle': {
            'registered': 1,
            'pending_loan_included': 1,
            'on_loan': 1,
            'completed': 0,
            'defaulters': 0,
            'closed': 0,
            'extra_counts': {},
            'total': 2,
          },
        },
        {
          'group_id': 'grp-empty',
          'name': 'Future Women',
          'group_number': 'G-02',
          'meeting_day': 'Wednesday',
          'meeting_location': '',
          'branch_id': 'br-ogi',
          'branch_name': 'Ogijo',
          'officer_id': 'co-1',
          'officer_name': 'Ada Obi',
          'leader_name': '',
          'status': 'Active',
          'member_count': 0,
          'active_loan_count': 0,
          'outstanding_balance': 0,
          'group_savings_balance': 0,
        },
      ],
      'total': 2,
      'limit': 25,
      'offset': 0,
      'summary_total_groups': 2,
      'summary_empty_groups': 1,
      'summary_total_members': 3,
      'summary_ungrouped_members': 1,
      'summary_active_loans': 1,
      'summary_outstanding_balance': 85000,
      'summary_group_savings': 12000,
      'available_branches': [
        {'branch_id': 'br-ogi', 'name': 'Ogijo', 'code': 'OGI'},
      ],
      'available_officers': [
        {'officer_id': 'co-1', 'username': 'co1', 'full_name': 'Ada Obi', 'branch_id': 'br-ogi'},
        {'officer_id': 'co-2', 'username': 'co2', 'full_name': 'Bola Ade', 'branch_id': 'br-ogi'},
      ],
      'meeting_days': ['Monday', 'Wednesday'],
      'is_read_only': readOnly,
    });
  }

  @override
  Future<MemberDirectoryListResponseModel> listMembers({
    String? branchId,
    String? groupId,
    String? officerId,
    String? meetingDay,
    String? statusFilter,
    bool overdueOnly = false,
    String? search,
    int limit = 50,
    int offset = 0,
  }) async {
    return MemberDirectoryListResponseModel.fromJson({
      'items': [
        {
          'client_id': 'cli-1',
          'client_code': 'OGI-001',
          'name': 'Grace Okafor',
          'phone': null,
          'branch_id': 'br-ogi',
          'branch_name': 'Ogijo',
          'group_id': 'grp-1',
          'group_name': 'Unity Market',
          'meeting_day': 'Monday',
          'officer_id': 'co-1',
          'officer_name': 'Ada Obi',
          'raw_status': 'Pending Loan',
          'display_status': 'Registered',
          'has_pending_loan': true,
          'is_group_leader': true,
          'outstanding_balance': 0,
          'savings_balance': 4000,
        },
      ],
      'total': 1,
      'limit': 25,
      'offset': 0,
      'lifecycle_summary': {
        'registered': 1,
        'pending_loan_included': 1,
        'on_loan': 0,
        'completed': 0,
        'defaulters': 0,
        'closed': 0,
        'extra_counts': {},
        'total': 1,
      },
      'ungrouped_count': 1,
      'overdue_count': 0,
      'available_branches': [
        {'branch_id': 'br-ogi', 'name': 'Ogijo', 'code': 'OGI'},
      ],
      'available_officers': [
        {'officer_id': 'co-1', 'username': 'co1', 'full_name': 'Ada Obi', 'branch_id': 'br-ogi'},
        {'officer_id': 'co-2', 'username': 'co2', 'full_name': 'Bola Ade', 'branch_id': 'br-ogi'},
      ],
      'available_groups': [
        {'group_id': 'grp-1', 'name': 'Unity Market', 'group_number': 'G-01', 'branch_id': 'br-ogi', 'officer_id': 'co-1', 'officer_name': 'Ada Obi', 'member_count': 1},
      ],
      'is_read_only': readOnly,
    });
  }

  @override
  Future<List<PendingClientProfileRequestModel>> getPendingProfileRequests({String? branchId}) async {
    return [
      PendingClientProfileRequestModel.fromJson({
        'request_id': 'req-1',
        'client_id': 'cli-1',
        'client_name': 'Grace Okafor',
        'client_code': 'OGI-001',
        'branch_id': 'br-ogi',
        'branch_name': 'Ogijo',
        'requested_by_name': 'Ada Obi',
        'proposed_changes': {'phone': '08012345678'},
        'previous_values': {'phone': ''},
      }),
    ];
  }
  @override
  Future<PortfolioTransferPreviewModel> previewPortfolioTransfer({
    required String mode,
    String? branchId,
    required String fromOfficerId,
    required String toOfficerId,
    bool includeUngrouped = true,
  }) async {
    return PortfolioTransferPreviewModel.fromJson({
      'mode': mode,
      'branch_id': branchId ?? 'br-ogi',
      'branch_name': 'Ogijo',
      'include_ungrouped': includeUngrouped,
      'from_officer': {
        'officer_id': fromOfficerId,
        'username': 'co1',
        'full_name': 'Ada Obi',
        'groups_count': 2,
        'grouped_clients_count': 5,
        'ungrouped_clients_count': 1,
        'affected_clients_count': 6,
        'open_loans_count': 3,
      },
      'to_officer': {
        'officer_id': toOfficerId,
        'username': 'co2',
        'full_name': 'Bola Ade',
        'groups_count': 1,
        'grouped_clients_count': 2,
        'ungrouped_clients_count': 0,
        'affected_clients_count': 2,
        'open_loans_count': 1,
      },
    });
  }

  @override
  Future<PortfolioTransferExecuteResultModel> executePortfolioTransfer({
    required String mode,
    String? branchId,
    required String fromOfficerId,
    required String toOfficerId,
    bool includeUngrouped = true,
    required String reason,
  }) async {
    portfolioExecuteCalls++;
    return PortfolioTransferExecuteResultModel.fromJson({
      'success': true,
      'mode': mode,
      'branch_id': branchId ?? 'br-ogi',
      'from_officer_name': 'Ada Obi',
      'to_officer_name': 'Bola Ade',
      'groups_updated': 2,
      'clients_updated': 6,
      'memberships_updated': 6,
      'loans_updated': 3,
      'message': 'Portfolio updated successfully.',
    });
  }
}

AuthUser _user(String role) => AuthUser(
      id: 'uid-$role',
      username: 'user_$role',
      fullName: 'Test $role',
      role: role,
      branch: role == 'Branch Manager' || role == 'Credit Officer' ? 'Ogijo' : 'Head Office',
      branchId: role == 'Branch Manager' || role == 'Credit Officer' ? 'br-ogi' : null,
      orgScope: role == 'Branch Manager' || role == 'Credit Officer' ? 'BRANCH' : (role == 'Area Manager' ? 'AREA' : 'HEAD_OFFICE'),
      assignedBranches: role == 'Area Manager' ? const ['Ogijo'] : const [],
      assignedBranchIds: role == 'Area Manager' ? const ['br-ogi'] : const [],
    );

List<Override> _overrides(AuthUser user, {bool readOnlyApi = false, String activePage = 'Groups & Members'}) {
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
    groupsDirectoryApiServiceProvider.overrideWithValue(
      _FakeGroupsDirectoryApi(client, readOnly: readOnlyApi),
    ),
  ];
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('IcareStatusBadge Inactive / Closed classification fix', () {
    test('classifies Inactive, Savings Only, Dormant, and Closed as neutral and Suspended as danger', () {
      expect(IcareStatusBadge.fromStatus('Inactive').variant, IcareBadgeVariant.neutral);
      expect(IcareStatusBadge.fromStatus('Inactive (Savings Only)').variant, IcareBadgeVariant.neutral);
      expect(IcareStatusBadge.fromStatus('Closed').variant, IcareBadgeVariant.neutral);
      expect(IcareStatusBadge.fromStatus('Dormant').variant, IcareBadgeVariant.neutral);
      expect(IcareStatusBadge.fromStatus('Suspended').variant, IcareBadgeVariant.danger);
      expect(IcareStatusBadge.fromStatus('Defaulter').variant, IcareBadgeVariant.danger);
      expect(IcareStatusBadge.fromStatus('Active').variant, IcareBadgeVariant.success);
      expect(IcareStatusBadge.fromStatus('Completed').variant, IcareBadgeVariant.success);
    });
  });

  group('Groups & Members Directory models & screen RBAC', () {
    testWidgets('Branch Manager sees + New Group, empty group, Profile Requests badge, and 5 status tiles', (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        ProviderScope(
          overrides: _overrides(_user('Branch Manager')),
          child: MaterialApp(
            theme: IcareTheme.lightTheme,
            home: const Scaffold(
              body: SingleChildScrollView(child: GroupsMembersScreen()),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('+ New Group'), findsOneWidget);
      expect(find.text('Unity Market'), findsOneWidget);
      expect(find.text('Future Women'), findsOneWidget);
      expect(find.text('Not on file'), findsNWidgets(2));
      expect(find.text('Not assigned'), findsOneWidget);
      expect(find.text('Profile Requests'), findsOneWidget);
      expect(find.text('1'), findsWidgets);

      // Switch to Members tab -> verify 5-status grid incl. Closed & Registered (rolled up Pending Loan)
      await tester.tap(find.text('Members').first);
      await tester.pumpAndSettle();
      expect(find.text('Registered'), findsWidgets);
      expect(find.text('On Loan'), findsOneWidget);
      expect(find.text('Completed'), findsOneWidget);
      expect(find.text('Defaulters'), findsOneWidget);
      expect(find.text('Closed'), findsOneWidget);

      // Switch to Profile Requests tab -> BM sees Approve & Apply
      await tester.tap(find.text('Profile Requests').first);
      await tester.pumpAndSettle();
      expect(find.text('Approve & Apply'), findsOneWidget);
    });

    testWidgets('Auditor sees strictly read-only directory without mutating controls', (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        ProviderScope(
          overrides: _overrides(_user('Auditor'), readOnlyApi: true),
          child: MaterialApp(
            theme: IcareTheme.lightTheme,
            home: const Scaffold(
              body: SingleChildScrollView(child: GroupsMembersScreen()),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Read-Only Oversight'), findsOneWidget);
      expect(find.text('+ New Group'), findsNothing);

      await tester.tap(find.text('Profile Requests').first);
      await tester.pumpAndSettle();
      expect(find.text('Grace Okafor (OGI-001)'), findsOneWidget);
      expect(find.text('Approve & Apply'), findsNothing);
    });

    testWidgets('CoAppScaffold shows Groups & Members for BM/AM/Admin/Auditor and hides for Director and CO', (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        ProviderScope(
          key: const ValueKey('scope-bm'),
          overrides: _overrides(_user('Branch Manager'), activePage: 'Groups & Members'),
          child: MaterialApp(theme: IcareTheme.lightTheme, home: const CoAppScaffold()),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Groups & Members'), findsOneWidget);
      expect(find.text('Branch Groups & Members Directory'), findsOneWidget);

      await tester.pumpWidget(
        ProviderScope(
          key: const ValueKey('scope-admin'),
          overrides: _overrides(_user('Admin'), activePage: 'Groups & Members'),
          child: MaterialApp(theme: IcareTheme.lightTheme, home: const CoAppScaffold()),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Groups & Members'), findsOneWidget);
      expect(find.text('Branch Groups & Members Directory'), findsOneWidget);

      await tester.pumpWidget(
        ProviderScope(
          key: const ValueKey('scope-auditor'),
          overrides: _overrides(_user('Auditor'), readOnlyApi: true, activePage: 'Groups & Members'),
          child: MaterialApp(theme: IcareTheme.lightTheme, home: const CoAppScaffold()),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Groups & Members'), findsOneWidget);
      expect(find.text('Read-Only Oversight'), findsOneWidget);

      await tester.pumpWidget(
        ProviderScope(
          key: const ValueKey('scope-am'),
          overrides: _overrides(_user('Area Manager'), activePage: 'Groups & Members'),
          child: MaterialApp(theme: IcareTheme.lightTheme, home: const CoAppScaffold()),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Groups & Members'), findsOneWidget);
      expect(find.text('Branch Groups & Members Directory'), findsOneWidget);
      expect(find.text('Transfer / Swap Portfolio'), findsOneWidget);

      await tester.pumpWidget(
        ProviderScope(
          key: const ValueKey('scope-director'),
          overrides: _overrides(_user('Director'), activePage: 'Settings & Profile'),
          child: MaterialApp(theme: IcareTheme.lightTheme, home: const CoAppScaffold()),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('Groups & Members'), findsNothing);

      await tester.pumpWidget(
        ProviderScope(
          key: const ValueKey('scope-co'),
          overrides: _overrides(_user('Credit Officer'), activePage: 'Settings & Profile'),
          child: MaterialApp(theme: IcareTheme.lightTheme, home: const CoAppScaffold()),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('Groups & Members'), findsNothing);
    });

    testWidgets('Area Manager previews and executes CO portfolio transfer dialog cleanly', (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final conn = _StaticConn();
      final db = OfflineDatabaseService(useMemoryStore: true);
      final apiClient = ApiClient(
        connectivityService: conn,
        offlineDb: db,
        adapter: _NoopAdapter(),
        isWebOverride: false,
      );
      final fakeApi = _FakeGroupsDirectoryApi(apiClient);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            connectivityServiceProvider.overrideWithValue(conn),
            offlineDatabaseServiceProvider.overrideWithValue(db),
            apiClientProvider.overrideWithValue(apiClient),
            authControllerProvider.overrideWith(
              (_) => _FakeAuthController(_user('Area Manager'), apiClient, db),
            ),
            themeControllerProvider.overrideWith((_) => ThemeController(autoLoad: false)),
            activeCoPageProvider.overrideWith((_) => 'Groups & Members'),
            groupsDirectoryApiServiceProvider.overrideWithValue(fakeApi),
          ],
          child: MaterialApp(
            theme: IcareTheme.lightTheme,
            home: const Scaffold(
              body: SingleChildScrollView(child: GroupsMembersScreen()),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Transfer / Swap Portfolio'));
      await tester.pumpAndSettle();
      expect(find.text('Transfer or Swap Officer Portfolio'), findsOneWidget);

      await tester.tap(find.text('Preview Impact'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Impact Preview'), findsOneWidget);

      await tester.enterText(
        find.widgetWithText(TextField, 'e.g. Territory rebalancing or officer leave coverage'),
        'Territory rebalancing',
      );
      await tester.tap(find.text('Confirm Portfolio Transfer'));
      await tester.pumpAndSettle();
      expect(fakeApi.portfolioExecuteCalls, 1);
      expect(tester.takeException(), isNull);
    });
  });
}
