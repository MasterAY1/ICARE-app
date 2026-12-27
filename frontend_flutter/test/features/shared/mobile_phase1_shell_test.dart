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
import 'package:frontend_flutter/core/widgets/icare_metric_card.dart';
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
  Future<bool> checkActualConnection({bool forceImmediateOffline = false}) async => true;
  @override
  void dispose() => _ctrl.close();
}

class _FakeAuthController extends AuthController {
  _FakeAuthController(AuthUser user, ApiClient api, OfflineDatabaseService db)
      : super(api, db, _MemStorage(), false) {
    state = AuthStateAuthenticated(user: user, token: 'phase1-token');
  }
}

Widget _wrapScaffold({
  required AuthUser user,
  required String activePage,
}) {
  final conn = _OnlineConn();
  final offlineDb = OfflineDatabaseService(useMemoryStore: true);
  final apiClient = ApiClient(
    connectivityService: conn,
    offlineDb: offlineDb,
    adapter: _NoopHttpAdapter(),
    isWebOverride: false,
  );
  return ProviderScope(
    overrides: [
      connectivityServiceProvider.overrideWithValue(conn),
      offlineDatabaseServiceProvider.overrideWithValue(offlineDb),
      apiClientProvider.overrideWithValue(apiClient),
      authControllerProvider.overrideWith((_) => _FakeAuthController(user, apiClient, offlineDb)),
      themeControllerProvider.overrideWith((_) => ThemeController(autoLoad: false)),
      activeCoPageProvider.overrideWith((_) => activePage),
    ],
    child: MaterialApp(
      theme: IcareTheme.lightTheme,
      home: const CoAppScaffold(),
    ),
  );
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('IcareSpacing uses unified 680px mobile and 900px tablet breakpoints', () {
    expect(IcareSpacing.breakpointMobile, 680.0);
    expect(IcareSpacing.breakpointTablet, 900.0);
  });

  for (final size in <Size>[const Size(360, 800), const Size(640, 900)]) {
    testWidgets('CO mobile shell at ${size.width.toInt()}px shows streamlined AppBar, no welcome banner, and field-first bottom bar', (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final coUser = AuthUser(
        id: 'u-co-1',
        username: 'co_ogijo',
        fullName: 'Ada Okafor',
        role: 'Credit Officer',
        branch: 'Ogijo',
        branchId: 'b-1',
      );

      await tester.pumpWidget(_wrapScaffold(user: coUser, activePage: 'Placeholder'));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      // Streamlined mobile AppBar: page title + branch sub-label, no ICARE logo header or AppBar Refresh button
      expect(find.text('Ogijo Branch'), findsOneWidget);
      expect(find.text('ICARE'), findsNothing);
      expect(find.byTooltip('Refresh Page'), findsNothing);
      expect(find.byTooltip('Online · Tap to verify'), findsOneWidget);
      // Redundant welcome banner is removed on mobile sub-pages
      expect(
        find.textContaining(RegExp(r'Good (morning|afternoon|evening), Ada Okafor')),
        findsNothing,
      );
      expect(find.textContaining('Ogijo Branch ·'), findsNothing);

      // CO mobile bottom navigation destinations (5 daily field workflows)
      for (final label in const ['Dashboard', 'Collections', 'Cashbook', 'Origination', 'Portfolio']) {
        expect(find.text(label), findsOneWidget);
      }
      expect(find.text('Withdrawals'), findsNothing);
    });
  }

  testWidgets('BM mobile shell at 390px shows Cashbook/Stock/Portfolio/Reports nav and keeps Drawer modules + Refresh Data', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final bmUser = AuthUser(
      id: 'u-bm-1',
      username: 'bm_ogijo',
      fullName: 'Tunde Bello',
      role: 'Branch Manager',
      branch: 'Ogijo',
      branchId: 'b-1',
    );

    await tester.pumpWidget(_wrapScaffold(user: bmUser, activePage: 'Placeholder'));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    for (final label in const ['Dashboard', 'Cashbook', 'Stock', 'Portfolio', 'Reports']) {
      expect(find.text(label), findsOneWidget);
    }

    // Open Drawer and confirm full module access + Refresh Data control
    final scaffoldState = tester.state<ScaffoldState>(find.byType(Scaffold).first);
    scaffoldState.openDrawer();
    await tester.pumpAndSettle();

    expect(find.text('Groups & Members'), findsOneWidget);
    expect(find.text('User Management'), findsOneWidget);
    expect(find.text('Audit Ledger'), findsOneWidget);
    expect(find.text('Refresh Data'), findsOneWidget);
  });

  testWidgets('Desktop 1280px shell retains sidebar and welcome banner without mobile AppBar or bottom bar', (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final coUser = AuthUser(
      id: 'u-co-1',
      username: 'co_ogijo',
      fullName: 'Ada Okafor',
      role: 'Credit Officer',
      branch: 'Ogijo',
      branchId: 'b-1',
    );

    await tester.pumpWidget(_wrapScaffold(user: coUser, activePage: 'Placeholder'));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.byType(AppBar), findsNothing);
    expect(
      find.textContaining(RegExp(r'^Good (morning|afternoon|evening), Ada Okafor$')),
      findsOneWidget,
    );
  });

  testWidgets('2-column IcareMetricCard grid renders cleanly at 360px mobile width without overflow', (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MaterialApp(
        theme: IcareTheme.lightTheme,
        home: const Scaffold(
          body: Padding(
            padding: EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            child: Row(
              children: [
                Expanded(
                  child: IcareMetricCard(
                    label: 'Vault Cash',
                    value: '₦12,450,800.00',
                    delta: 'Balanced',
                    icon: Icons.account_balance_wallet_outlined,
                    isFullEmerald: true,
                  ),
                ),
                SizedBox(width: 8),
                Expanded(
                  child: IcareMetricCard(
                    label: 'Today Collected',
                    value: '₦1,845,250.00',
                    delta: '18 clients',
                    icon: Icons.payments_outlined,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('₦12,450,800.00'), findsOneWidget);
    expect(find.text('₦1,845,250.00'), findsOneWidget);
  });
}
