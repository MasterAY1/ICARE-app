import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:frontend_flutter/core/network/api_client.dart';
import 'package:frontend_flutter/core/theme/icare_theme.dart';
import 'package:frontend_flutter/features/admin/data/datasources/system_admin_api_service.dart';
import 'package:frontend_flutter/features/admin/presentation/widgets/sc_loans_schedules_tab.dart';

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

class _FakeOverdueSweepAdminApi extends SystemAdminApiService {
  int previewCalls = 0;
  int executeCalls = 0;

  _FakeOverdueSweepAdminApi(super.client);

  @override
  Future<Map<String, dynamic>> listLoans({
    String? branchId,
    String? status,
    String? officerId,
    String? search,
    int limit = 50,
    int offset = 0,
  }) async {
    return {'items': const <Map<String, dynamic>>[], 'total': 0};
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
    return {'items': const <Map<String, dynamic>>[], 'total': 0};
  }

  @override
  Future<Map<String, dynamic>> runOverdueSweep({
    String? branchId,
    bool dryRun = false,
    bool includeGlReclassification = true,
  }) async {
    if (dryRun) {
      previewCalls++;
      return {
        'success': true,
        'dry_run': true,
        'scope': branchId == null || branchId == 'ALL' ? 'All Branches' : branchId,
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

    executeCalls++;
    return {
      'success': true,
      'dry_run': false,
      'scope': branchId == null || branchId == 'ALL' ? 'All Branches' : branchId,
      'loans_evaluated': 8,
      'overdue_schedules_marked': 5,
      'new_defaulters_count': 1,
      'collection_performance_logged': 5,
      'gl_reclassified_net_delta': 82000.0,
      'warnings': const <Map<String, dynamic>>[],
      'message': 'Evaluated 8 open loan(s) across 2 branch(es): 5 overdue installment(s) marked.',
    };
  }

  @override
  Future<List<Map<String, dynamic>>> getOverdueSweepHistory({int limit = 5}) async {
    if (executeCalls == 0) {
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
}

Widget _wrapTab({
  required bool isSuperAdmin,
  required _FakeOverdueSweepAdminApi api,
  required List<String> flashMessages,
}) {
  return ProviderScope(
    overrides: [
      systemAdminApiServiceProvider.overrideWithValue(api),
    ],
    child: MaterialApp(
      theme: IcareTheme.lightTheme,
      home: Scaffold(
        body: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: ScLoansSchedulesTab(
            isSuperAdmin: isSuperAdmin,
            branches: const [
              {'branch_id': 'br-kol', 'name': 'Kola'},
              {'branch_id': 'br-sag', 'name': 'Sagamu 1'},
            ],
            officers: const [
              {'id': 'u-co1', 'full_name': 'Ada Obi', 'branch_id': 'br-kol'},
            ],
            onFlash: (message, {bool isError = false}) {
              flashMessages.add(message);
            },
          ),
        ),
      ),
    ),
  );
}

void main() {
  testWidgets('Regular Admin does not see Overdue & Ledger Sync Sweep controls', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final api = _FakeOverdueSweepAdminApi(
      ApiClient(baseUrl: 'https://test.local', adapter: _NoopHttpAdapter(), isWebOverride: false),
    );
    final flashes = <String>[];

    await tester.pumpWidget(_wrapTab(isSuperAdmin: false, api: api, flashMessages: flashes));
    await tester.pumpAndSettle();

    expect(find.text('Overdue & Ledger Sync Sweep'), findsNothing);
    expect(find.byKey(const ValueKey<String>('sc_btn_preview_overdue_sweep')), findsNothing);
    expect(find.byKey(const ValueKey<String>('sc_btn_run_overdue_sweep')), findsNothing);
  });

  testWidgets('Super Admin previews, confirms, and runs Overdue & Ledger Sync Sweep with clean corporate copy on desktop and mobile', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final api = _FakeOverdueSweepAdminApi(
      ApiClient(baseUrl: 'https://test.local', adapter: _NoopHttpAdapter(), isWebOverride: false),
    );
    final flashes = <String>[];

    await tester.pumpWidget(_wrapTab(isSuperAdmin: true, api: api, flashMessages: flashes));
    await tester.pumpAndSettle();

    expect(find.text('Overdue & Ledger Sync Sweep'), findsOneWidget);
    expect(find.text('No automated overdue sweeps recorded yet.'), findsOneWidget);

    // Zero internal codes leaked into user-facing UI
    expect(find.textContaining('1200'), findsNothing);
    expect(find.textContaining('1210'), findsNothing);
    expect(find.textContaining('BIA-'), findsNothing);
    expect(find.textContaining('BR-'), findsNothing);
    expect(find.textContaining('FP-'), findsNothing);

    final previewBtn = find.byKey(const ValueKey<String>('sc_btn_preview_overdue_sweep'));
    await tester.ensureVisible(previewBtn);
    await tester.tap(previewBtn);
    await tester.pumpAndSettle();

    expect(api.previewCalls, 1);
    expect(find.textContaining('Preview Summary'), findsOneWidget);
    expect(find.textContaining('Sagamu 1: Post branch opening loan balance cutover before reclassifying.'), findsOneWidget);

    final runBtn = find.byKey(const ValueKey<String>('sc_btn_run_overdue_sweep'));
    await tester.ensureVisible(runBtn);
    await tester.tap(runBtn);
    await tester.pumpAndSettle();

    expect(find.text('Confirm Overdue & Ledger Sync'), findsOneWidget);
    final confirmBtn = find.byKey(const ValueKey<String>('sc_btn_confirm_overdue_sweep'));
    await tester.tap(confirmBtn);
    await tester.pumpAndSettle();

    expect(api.executeCalls, 1);
    expect(find.textContaining('Preview Summary'), findsNothing);
    expect(flashes.last, contains('Evaluated 8 open loan(s) across 2 branch(es)'));
    expect(find.textContaining('Super Admin: Evaluated 8 open loan(s) across 2 branch(es).'), findsOneWidget);

    // Verify clean mobile layout with zero overflow exceptions
    await tester.binding.setSurfaceSize(const Size(390, 844));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
