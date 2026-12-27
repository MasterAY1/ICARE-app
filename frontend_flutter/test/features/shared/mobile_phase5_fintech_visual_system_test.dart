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
import 'package:frontend_flutter/core/theme/icare_theme_tokens.dart';
import 'package:frontend_flutter/core/theme/icare_typography.dart';
import 'package:frontend_flutter/core/theme/theme_controller.dart';
import 'package:frontend_flutter/core/widgets/icare_card.dart';
import 'package:frontend_flutter/core/widgets/icare_grouped_list_card.dart';
import 'package:frontend_flutter/core/widgets/icare_sheet_container.dart';
import 'package:frontend_flutter/core/widgets/icare_status_badge.dart';
import 'package:frontend_flutter/features/bm/presentation/widgets/um_shared_widgets.dart';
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
    state = AuthStateAuthenticated(user: user, token: 'phase5-token');
  }
}

final _internalCodePattern = RegExp(r'\b(BR|FP|BIA)-[A-Z0-9-]+|\bAccount\s+1\d{3}\b');
final _emojiPattern = RegExp(
  r'[\u{1F300}-\u{1FAFF}\u{2600}-\u{27BF}]',
  unicode: true,
);

void _expectCleanCopy(WidgetTester tester) {
  for (final t in tester.widgetList<Text>(find.byType(Text))) {
    final data = t.data ?? '';
    expect(_emojiPattern.hasMatch(data), isFalse, reason: 'Emoji found in "$data"');
    expect(_internalCodePattern.hasMatch(data), isFalse, reason: 'Internal code found in "$data"');
  }
}

Widget _wrapScaffold({
  required AuthUser user,
  required ThemeData theme,
  String activePage = 'Placeholder',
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
    key: UniqueKey(),
    overrides: [
      connectivityServiceProvider.overrideWithValue(conn),
      offlineDatabaseServiceProvider.overrideWithValue(offlineDb),
      apiClientProvider.overrideWithValue(apiClient),
      authControllerProvider.overrideWith((_) => _FakeAuthController(user, apiClient, offlineDb)),
      themeControllerProvider.overrideWith((_) => ThemeController(autoLoad: false)),
      activeCoPageProvider.overrideWith((_) => activePage),
    ],
    child: MaterialApp(
      theme: theme,
      home: const CoAppScaffold(),
    ),
  );
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  final coUser = AuthUser(
    id: 'u-co-1',
    username: 'co_ogijo',
    fullName: 'Ada Okafor',
    role: 'Credit Officer',
    branch: 'Ogijo',
    branchId: 'b-1',
  );

  test('Mobile fintech radii and typography tokens match Phase 5 spec', () {
    expect(IcareSpacing.radiusInputMobile, 12.0);
    expect(IcareSpacing.radiusCardMobile, 16.0);
    expect(IcareSpacing.radiusHeroMobile, 20.0);

    expect(IcareTypography.heroBalanceMobile.fontSize, 30);
    expect(IcareTypography.heroBalanceMobile.fontWeight, FontWeight.w800);
    expect(IcareTypography.heroBalanceMobile.letterSpacing, -0.9);
    expect(
      IcareTypography.heroBalanceMobile.fontFeatures,
      contains(const FontFeature.tabularFigures()),
    );

    expect(IcareTypography.sheetTitleMobile.fontSize, 17);
    expect(IcareTypography.sheetTitleMobile.fontWeight, FontWeight.w800);
    expect(IcareTypography.sheetTitleMobile.letterSpacing, -0.3);
  });

  group('All 4 accent presets x Light & Dark modes across 360px, 390px, and 1280px', () {
    for (final preset in IcareAccentPreset.values) {
      for (final brightness in const [Brightness.light, Brightness.dark]) {
        final tokens = brightness == Brightness.dark
            ? IcareSurfaceTokens.dark(preset)
            : IcareSurfaceTokens.light(preset);
        final theme = IcareTheme.buildTheme(brightness: brightness, accent: preset);
        final label = '${preset.keyName} ${brightness.name}';

        testWidgets('CoAppScaffold canvas-first mobile AppBar, no 3px strip & desktop parity ($label)', (tester) async {
          addTearDown(tester.view.reset);

          // Mobile 360x800 and 390x844
          for (final size in const [Size(360, 800), Size(390, 844)]) {
            tester.view.physicalSize = size;
            tester.view.devicePixelRatio = 1.0;

            await tester.pumpWidget(_wrapScaffold(user: coUser, theme: theme));
            await tester.pumpAndSettle();
            expect(tester.takeException(), isNull);
            _expectCleanCopy(tester);

            // Canvas-matched AppBar
            final appBar = tester.widget<AppBar>(find.byType(AppBar));
            expect(appBar.backgroundColor, tokens.canvas);
            expect(appBar.surfaceTintColor, Colors.transparent);

            // Title uses textPrimary, branch sub-label uses textMuted
            final branchText = tester.widget<Text>(find.text('Ogijo Branch'));
            expect(branchText.style?.color, tokens.textMuted);

            final menuIcon = tester.widget<Icon>(find.byIcon(Icons.menu_rounded));
            expect(menuIcon.color, tokens.textPrimary);

            // 3px brand running strip is removed on mobile
            final stripFinder = find.byWidgetPredicate(
              (w) => w is Container && w.constraints?.maxHeight == 3.0 && w.color == tokens.brandPrimary,
            );
            expect(stripFinder, findsNothing);

            // Online dot tooltip preserved on mobile
            expect(find.byTooltip('Online · Tap to verify'), findsOneWidget);

            // Active pill in bottom nav uses 16px border radius
            final pillFinder = find.byWidgetPredicate((w) {
              if (w is! AnimatedContainer) return false;
              final dec = w.decoration;
              if (dec is! BoxDecoration) return false;
              return dec.borderRadius == BorderRadius.circular(16);
            });
            expect(pillFinder, findsAtLeastNWidgets(1));
          }

          // Desktop 1280x900 retains 3px brand bar and no mobile AppBar
          tester.view.physicalSize = const Size(1280, 900);
          tester.view.devicePixelRatio = 1.0;
          await tester.pumpWidget(_wrapScaffold(user: coUser, theme: theme));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(find.byType(AppBar), findsNothing);
          final desktopStrip = find.byWidgetPredicate(
            (w) => w is Container && w.constraints?.maxHeight == 3.0 && w.color == tokens.brandPrimary,
          );
          expect(desktopStrip, findsOneWidget);
        });

        testWidgets('Soft-filled InputDecorationTheme and modal radii ($label)', (tester) async {
          final inputTheme = theme.inputDecorationTheme;
          expect(inputTheme.filled, isTrue);
          expect(inputTheme.fillColor, tokens.surfaceHover);

          final enabled = inputTheme.enabledBorder as OutlineInputBorder;
          expect(enabled.borderRadius, IcareSpacing.roundedInputMobile);
          expect(enabled.borderSide.width, 0.8);

          final focused = inputTheme.focusedBorder as OutlineInputBorder;
          expect(focused.borderRadius, IcareSpacing.roundedInputMobile);
          expect(focused.borderSide.width, 1.5);
          expect(focused.borderSide.color, tokens.brandPrimary);

          expect(
            (theme.dialogTheme.shape as RoundedRectangleBorder).borderRadius,
            BorderRadius.circular(16),
          );
          expect(
            (theme.bottomSheetTheme.shape as RoundedRectangleBorder).borderRadius,
            const BorderRadius.vertical(top: Radius.circular(20)),
          );

          tester.view.physicalSize = const Size(390, 844);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.reset);

          late InputDecoration softDec;
          late InputDecoration umDec;
          await tester.pumpWidget(
            ProviderScope(
              key: UniqueKey(),
              child: MaterialApp(
                theme: theme,
                home: Scaffold(
                  body: Builder(
                    builder: (ctx) {
                      softDec = IcareTheme.softInputDecoration(ctx, labelText: 'Amount');
                      umDec = umInputDecoration(ctx, label: 'Staff Name');
                      return Column(
                        children: [
                          TextField(decoration: softDec),
                          TextField(decoration: umDec),
                        ],
                      );
                    },
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(softDec.fillColor, tokens.surfaceHover);
          expect(umDec.fillColor, tokens.surfaceHover);
          expect((umDec.enabledBorder as OutlineInputBorder).borderRadius, IcareSpacing.roundedInputMobile);
        });
      }
    }
  });

  testWidgets('Mobile AppBar hairline border stays transparent at top and turns visible when scrolled', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final tokens = IcareSurfaceTokens.light(IcareAccentPreset.emerald);
    await tester.pumpWidget(
      _wrapScaffold(
        user: coUser,
        theme: IcareTheme.lightTheme,
        activePage: 'Placeholder',
      ),
    );
    await tester.pumpAndSettle();

    // At top: hairline divider is transparent
    final bottomBarTop = tester.widget<AnimatedContainer>(
      find.descendant(
        of: find.byType(AppBar),
        matching: find.byType(AnimatedContainer),
      ),
    );
    expect((bottomBarTop.decoration as BoxDecoration?)?.color, Colors.transparent);

    // Dispatch vertical scroll notification past 2px threshold at depth 0
    final scrollMetrics = FixedScrollMetrics(
      minScrollExtent: 0,
      maxScrollExtent: 500,
      pixels: 48,
      viewportDimension: 700,
      axisDirection: AxisDirection.down,
      devicePixelRatio: 1.0,
    );
    final scrollableElement = tester.element(find.byType(RefreshIndicator));
    ScrollUpdateNotification(
      metrics: scrollMetrics,
      context: scrollableElement,
      scrollDelta: 48,
    ).dispatch(scrollableElement);
    await tester.pumpAndSettle();

    final bottomBarScrolled = tester.widget<AnimatedContainer>(
      find.descendant(
        of: find.byType(AppBar),
        matching: find.byType(AnimatedContainer),
      ),
    );
    expect(
      (bottomBarScrolled.decoration as BoxDecoration?)?.color,
      tokens.borderSubtle.withValues(alpha: 0.9),
    );
  });

  testWidgets('IcareCard uses 16px radius and hides topAccentColor on mobile while preserving desktop 8px + stripe', (tester) async {
    addTearDown(tester.view.reset);
    const accent = Color(0xFFEF4444);

    // Mobile 390px
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    await tester.pumpWidget(
      ProviderScope(
        key: UniqueKey(),
        child: MaterialApp(
          theme: IcareTheme.lightTheme,
          home: const Scaffold(
            body: IcareCard(
              topAccentColor: accent,
              child: Text('Card Content'),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final mobileContainer = tester.widget<Container>(
      find.descendant(of: find.byType(IcareCard), matching: find.byType(Container)).first,
    );
    final mobileDec = mobileContainer.decoration as BoxDecoration;
    expect(mobileDec.borderRadius, IcareSpacing.roundedCardMobile);
    expect(
      find.byWidgetPredicate((w) => w is Container && w.color == accent),
      findsNothing,
    );

    // Desktop 1280px
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    await tester.pumpWidget(
      ProviderScope(
        key: UniqueKey(),
        child: MaterialApp(
          theme: IcareTheme.lightTheme,
          home: const Scaffold(
            body: IcareCard(
              topAccentColor: accent,
              child: Text('Card Content'),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final desktopContainer = tester.widget<Container>(
      find.descendant(of: find.byType(IcareCard), matching: find.byType(Container)).first,
    );
    final desktopDec = desktopContainer.decoration as BoxDecoration;
    expect(desktopDec.borderRadius, IcareSpacing.roundedMd);
    expect(
      find.byWidgetPredicate((w) => w is Container && w.color == accent),
      findsOneWidget,
    );
  });

  testWidgets('IcareStatusBadge is borderless on mobile and bordered on desktop across all 5 variants', (tester) async {
    addTearDown(tester.view.reset);

    for (final brightness in const [Brightness.light, Brightness.dark]) {
      final theme = IcareTheme.buildTheme(brightness: brightness);

      // Mobile 360px
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1.0;
      await tester.pumpWidget(
        ProviderScope(
          key: UniqueKey(),
          child: MaterialApp(
            theme: theme,
            home: Scaffold(
              body: Wrap(
                children: IcareBadgeVariant.values
                    .map((v) => IcareStatusBadge(label: v.name, variant: v))
                    .toList(),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      for (final v in IcareBadgeVariant.values) {
        final badgeFinder = find.ancestor(
          of: find.text(v.name),
          matching: find.byType(Container),
        );
        final dec = tester.widget<Container>(badgeFinder.first).decoration as BoxDecoration;
        expect(dec.border, isNull, reason: 'Mobile badge ${v.name} (${brightness.name}) should be borderless');
        final txt = tester.widget<Text>(find.text(v.name));
        expect(txt.style?.fontSize, 10.5);
        expect(txt.style?.fontWeight, FontWeight.w700);
      }

      // Desktop 1280px
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      await tester.pumpWidget(
        ProviderScope(
          key: UniqueKey(),
          child: MaterialApp(
            theme: theme,
            home: Scaffold(
              body: Wrap(
                children: IcareBadgeVariant.values
                    .map((v) => IcareStatusBadge(label: v.name, variant: v))
                    .toList(),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      for (final v in IcareBadgeVariant.values) {
        final badgeFinder = find.ancestor(
          of: find.text(v.name),
          matching: find.byType(Container),
        );
        final dec = tester.widget<Container>(badgeFinder.first).decoration as BoxDecoration;
        expect(dec.border, isNotNull, reason: 'Desktop badge ${v.name} (${brightness.name}) should keep border');
      }
    }
  });

  testWidgets('IcareGroupedListCard renders 16px surface, N-1 inset dividers, handles taps, and avoids 360px overflow', (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    int taps = 0;
    await tester.pumpWidget(
      ProviderScope(
        key: UniqueKey(),
        child: MaterialApp(
          theme: IcareTheme.lightTheme,
          home: Scaffold(
            body: Padding(
              padding: const EdgeInsets.all(12),
              child: IcareGroupedListCard(
                header: const Padding(
                  padding: EdgeInsets.all(14),
                  child: Text('Recent Movements'),
                ),
                children: [
                  IcareGroupedListTile(
                    leadingIcon: Icons.payments_outlined,
                    title: 'Very Long Solidarity Group Name Market Association',
                    subtitle: 'Monday Meeting · 14 Active Borrowers Present',
                    trailingAmount: '₦1,250,000.00',
                    trailingBadge: const IcareStatusBadge(
                      label: 'Collected',
                      variant: IcareBadgeVariant.success,
                    ),
                    onTap: () => taps++,
                  ),
                  const IcareGroupedListTile(
                    monogramText: 'GO',
                    title: 'Grace Okafor',
                    subtitle: 'Loan repayment',
                    trailingAmount: '₦25,000.00',
                    trailingBadge: IcareStatusBadge(
                      label: 'Pending',
                      variant: IcareBadgeVariant.warning,
                    ),
                  ),
                  const IcareGroupedListTile(
                    leadingIcon: Icons.account_balance_outlined,
                    title: 'Vault Deposit',
                    subtitle: 'Cash Reserve to Branch Bank',
                    trailingAmount: '₦400,000.00',
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    _expectCleanCopy(tester);

    final outerContainer = tester.widget<Container>(
      find.descendant(
        of: find.byType(IcareGroupedListCard),
        matching: find.byType(Container),
      ).first,
    );
    final dec = outerContainer.decoration as BoxDecoration;
    expect(dec.borderRadius, IcareSpacing.roundedCardMobile);

    // 1 header divider + 2 row inset dividers = 3 dividers total (N-1 between rows)
    expect(find.byType(Divider), findsNWidgets(3));

    await tester.tap(find.text('Very Long Solidarity Group Name Market Association'));
    await tester.pumpAndSettle();
    expect(taps, 1);

    // Also verify IcareSheetContainer mobile title uses sheetTitleMobile token
    await tester.pumpWidget(
      ProviderScope(
        key: UniqueKey(),
        child: MaterialApp(
          theme: IcareTheme.lightTheme,
          home: const Scaffold(
            body: IcareSheetContainer(
              isDialog: false,
              title: 'Quick Entry',
              body: Text('Body'),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final sheetTitle = tester.widget<Text>(find.text('Quick Entry'));
    expect(sheetTitle.style?.fontSize, 17);
    expect(sheetTitle.style?.fontWeight, FontWeight.w800);
    expect(sheetTitle.style?.letterSpacing, -0.3);
  });
}
