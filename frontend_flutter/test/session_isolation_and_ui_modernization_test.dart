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
import 'package:frontend_flutter/core/theme/icare_theme.dart';
import 'package:frontend_flutter/features/onboarding/presentation/widgets/icare_onboarding_token_gate.dart';
import 'package:frontend_flutter/features/profile/presentation/widgets/profile_identity_hero_card.dart';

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
  Future<bool> checkActualConnection({bool forceImmediateOffline = false}) async =>
      true;

  @override
  void dispose() => _ctrl.close();
}

class _MutableAuthController extends AuthController {
  _MutableAuthController(ApiClient api, OfflineDatabaseService db)
      : super(api, db, _MemStorage(), false);

  void setTestState(AuthState next) {
    state = next;
  }
}

void main() {
  test('authSessionScopeProvider changes on account switch and resets on logout', () {
    final conn = _OnlineConn();
    final db = OfflineDatabaseService(useMemoryStore: true);
    final api = ApiClient(
      connectivityService: conn,
      offlineDb: db,
      adapter: _NoopHttpAdapter(),
      isWebOverride: false,
    );
    final auth = _MutableAuthController(api, db);

    final container = ProviderContainer(
      overrides: [
        connectivityServiceProvider.overrideWithValue(conn),
        offlineDatabaseServiceProvider.overrideWithValue(db),
        apiClientProvider.overrideWithValue(api),
        authControllerProvider.overrideWith((_) => auth),
      ],
    );
    addTearDown(() {
      container.dispose();
      conn.dispose();
    });

    expect(container.read(authSessionScopeProvider), 'anon');

    final bmOgijo = AuthUser(
      id: 'user-ogijo',
      username: 'BM_Ogijo',
      fullName: 'Mrs. Sidiq',
      role: 'Branch Manager',
      branch: 'Ogijo',
      branchId: 'branch-ogijo',
    );
    auth.setTestState(AuthStateAuthenticated(user: bmOgijo, token: 't1'));
    final ogijoScope = container.read(authSessionScopeProvider);
    expect(ogijoScope, 'user-ogijo::Branch Manager::branch-ogijo');

    final bmKola = AuthUser(
      id: 'user-kola',
      username: 'BM_Kola',
      fullName: 'Mr. Ade',
      role: 'Branch Manager',
      branch: 'Kola',
      branchId: 'branch-kola',
    );
    auth.setTestState(AuthStateAuthenticated(user: bmKola, token: 't2'));
    final kolaScope = container.read(authSessionScopeProvider);
    expect(kolaScope, 'user-kola::Branch Manager::branch-kola');
    expect(kolaScope, isNot(ogijoScope));

    auth.setTestState(const AuthStateInitial());
    expect(container.read(authSessionScopeProvider), 'anon');
  });

  for (final size in [const Size(360, 800), const Size(390, 844)]) {
    for (final entry in {
      'light': IcareTheme.lightTheme,
      'dark': IcareTheme.darkTheme,
    }.entries) {
      testWidgets(
        'IcareOnboardingTokenGate renders cleanly at ${size.width.toInt()}x${size.height.toInt()} (${entry.key})',
        (tester) async {
          tester.view.physicalSize = size;
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.reset);

          final ctrl = TextEditingController();
          addTearDown(ctrl.dispose);
          var submitCount = 0;
          var backCount = 0;

          await tester.pumpWidget(
            MaterialApp(
              theme: entry.value,
              home: IcareOnboardingTokenGate(
                title: 'Branch Onboarding',
                subtitle: 'Enter your invitation token to continue.',
                fieldLabel: 'Invitation Token',
                fieldHint: 'onb_branch_...',
                submitLabel: 'Open Portal',
                tokenController: ctrl,
                errorMessage: 'Invalid or expired invitation token.',
                onSubmit: () => submitCount += 1,
                onBackToLogin: () => backCount += 1,
                badgeLabel: 'BRANCH PORTAL',
              ),
            ),
          );
          await tester.pumpAndSettle();

          expect(tester.takeException(), isNull);
          expect(find.text('Branch Onboarding'), findsOneWidget);
          expect(find.text('Invalid or expired invitation token.'), findsOneWidget);

          await tester.tap(find.text('Open Portal'));
          await tester.pump();
          expect(submitCount, 1);

          await tester.tap(find.text('Back to Staff Sign-In'));
          await tester.pump();
          expect(backCount, 1);
        },
      );
    }
  }

  for (final entry in {
    'light': IcareTheme.lightTheme,
    'dark': IcareTheme.darkTheme,
  }.entries) {
    testWidgets(
      'ProfileIdentityHeroCard renders without overflow at 360x800 (${entry.key})',
      (tester) async {
        tester.view.physicalSize = const Size(360, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final user = AuthUser(
          id: 'u1',
          username: 'BM_Ogijo',
          fullName: 'Mrs. Sidiq Oluwakemi',
          role: 'Branch Manager',
          branch: 'Ogijo',
          branchId: 'b1',
          email: 'bm.ogijo@icare.ng',
          emailVerified: true,
          mfaEnabled: true,
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: entry.value,
            home: Scaffold(
              body: SingleChildScrollView(
                padding: const EdgeInsets.all(12),
                child: ProfileIdentityHeroCard(
                  user: user,
                  isUploadingAvatar: false,
                  onPickAvatar: () {},
                  onRemoveAvatar: () {},
                  isOnline: true,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.text('Mrs. Sidiq Oluwakemi'), findsOneWidget);
        expect(find.text('Branch Manager'), findsOneWidget);
      },
    );
  }
}
