import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smooth_sheets/smooth_sheets.dart';

import 'package:frontend_flutter/core/auth/auth_controller.dart';
import 'package:frontend_flutter/core/auth/auth_state.dart';
import 'package:frontend_flutter/core/auth/session_storage_base.dart';
import 'package:frontend_flutter/core/network/api_client.dart';
import 'package:frontend_flutter/core/offline/connectivity_service.dart';
import 'package:frontend_flutter/core/offline/offline_database_service.dart';
import 'package:frontend_flutter/core/theme/icare_motion.dart';
import 'package:frontend_flutter/core/theme/icare_theme.dart';
import 'package:frontend_flutter/core/theme/icare_theme_tokens.dart';
import 'package:frontend_flutter/core/theme/theme_controller.dart';
import 'package:frontend_flutter/core/widgets/icare_sheet_container.dart';
import 'package:frontend_flutter/features/bm/data/datasources/branch_stock_api_service.dart';
import 'package:frontend_flutter/features/bm/data/datasources/groups_directory_api_service.dart';
import 'package:frontend_flutter/features/bm/data/models/branch_stock_models.dart';
import 'package:frontend_flutter/features/bm/data/models/groups_directory_models.dart';
import 'package:frontend_flutter/features/bm/presentation/widgets/bs_dialogs.dart';
import 'package:frontend_flutter/features/bm/presentation/widgets/gd_dialogs.dart';
import 'package:frontend_flutter/features/reports/data/datasources/reports_api_service.dart';
import 'package:frontend_flutter/features/reports/data/models/report_models.dart';
import 'package:frontend_flutter/features/reports/presentation/reports_export_screen.dart';
import 'package:frontend_flutter/features/reports/presentation/widgets/bank_reconciliation_form_widget.dart';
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
    state = AuthStateAuthenticated(user: user, token: 'phase4-token');
  }
}

class _FakeGroupsApi extends GroupsDirectoryApiService {
  _FakeGroupsApi(super.apiClient);

  @override
  Future<GroupMembersDetailResponseModel> getGroupMembers(String groupId) async {
    return GroupMembersDetailResponseModel.fromJson({
      'group': {
        'group_id': groupId,
        'name': 'Unity Market',
        'group_number': 'G-01',
        'meeting_day': 'Monday',
        'meeting_location': 'Ogijo Town Hall',
        'branch_id': 'br-ogi',
        'branch_name': 'Ogijo',
        'officer_id': 'co-1',
        'officer_name': 'Ada Obi',
        'leader_name': 'Grace Okafor',
        'status': 'Active',
        'member_count': 1,
        'active_loan_count': 1,
        'outstanding_balance': 85000,
        'group_savings_balance': 12000,
      },
      'members': [
        {
          'client_id': 'cli-1',
          'client_code': 'OGI-001',
          'name': 'Grace Okafor',
          'phone': '08012345678',
          'branch_id': 'br-ogi',
          'branch_name': 'Ogijo',
          'group_id': groupId,
          'group_name': 'Unity Market',
          'meeting_day': 'Monday',
          'officer_id': 'co-1',
          'officer_name': 'Ada Obi',
          'raw_status': 'On Loan',
          'display_status': 'On Loan',
          'is_group_leader': true,
          'outstanding_balance': 85000,
          'savings_balance': 12000,
        },
      ],
    });
  }

  @override
  Future<Map<String, dynamic>> getClientDossier(String clientCode) async {
    return {
      'customer_info': {
        'phone': '08012345678',
        'address': '12 Market Road',
        'occupation': 'Trader',
        'business_type': 'Retail',
        'group_name': 'Unity Market',
        'status': 'On Loan',
      },
      'executive_banner': {
        'outstanding_balance': 85000,
        'total_active_credit': 120000,
        'savings_balance': 12000,
      },
      'guarantor_info': {
        'name': 'Chika Obi',
        'phone': '08098765432',
        'relationship': 'Sibling',
      },
      'lifecycle_status': {'current_status': 'On Loan'},
      'loan_history': [],
      'savings_ledger': [],
    };
  }
}

class _FakeBranchStockApi extends BranchStockApiService {
  _FakeBranchStockApi(super.apiClient);
}

class _FakeReportsApi extends ReportsApiService {
  _FakeReportsApi(super.apiClient);

  @override
  Future<ReportsMeta> getReportsMeta() async {
    return const ReportsMeta(
      branches: [
        BranchOption(branchId: 'b-1', name: 'Ogijo Branch'),
      ],
      products: ['Monthly Loan'],
      officers: [
        OfficerOption(
          userId: 'u-1',
          username: 'co_ogijo',
          fullName: 'Ada Obi',
          branchId: 'b-1',
          branchName: 'Ogijo Branch',
        ),
      ],
      defaultBranch: 'Ogijo Branch',
      scopeLevel: 'BRANCH',
    );
  }

  @override
  Future<MonthlyParityData> getMonthlyParity({
    String? branchName,
    int? year,
    int? month,
    String? officerName,
    String? productName,
  }) async {
    return const MonthlyParityData(
      year: 2026,
      month: 9,
      monthLabel: 'September 2026',
      branchId: 'b-1',
      branchName: 'Ogijo Branch',
      totalColName: 'Branch Total',
      officers: [],
      rows: [],
      summaryCards: MonthlyParitySummaryCards(
        disbursedPrincipal: 500000.0,
        upfrontFees: 25000.0,
        netActiveCredit: 575000.0,
        openingCredit: 1000000.0,
        collections: 250000.0,
        closingCredit: 1325000.0,
        openingSavings: 200000.0,
        savingsDeposits: 50000.0,
        savingsWithdrawals: 10000.0,
        closingSavings: 240000.0,
        bankDeposits: 150000.0,
        officeExpenses: 15000.0,
        activeLoans: 12,
        activeSavers: 15,
        glDebits: 1500000.0,
        glCredits: 1500000.0,
        glDiff: 0.0,
        isGlBalanced: true,
      ),
    );
  }

  @override
  Future<MonthlyExecutiveStatementsData> getOfficialStatements({
    String? branchName,
    int? year,
    int? month,
    String? officerName,
    String? productName,
  }) async {
    return const MonthlyExecutiveStatementsData(
      branchName: 'Ogijo Branch',
      areaName: 'Area 1',
      monthLabel: 'September 2026',
      year: 2026,
      month: 9,
      trialBalance: OfficialTrialBalanceData(
        rows: [],
        totalDebits: 1500000.0,
        totalCredits: 1500000.0,
        variance: 0.0,
        isBalanced: true,
      ),
      receiptsAndPayments: ReceiptsPaymentsData(
        receipts: [],
        payments: [],
        totalReceipts: 250000.0,
        totalPayments: 250000.0,
        variance: 0.0,
      ),
      depositStatement: DepositStatementData(rows: []),
      creditStatement: CreditStatementData(rows: []),
    );
  }

  @override
  Future<MonthlyReconciliationData> getMonthlyReconciliation({
    String? branchName,
    int? year,
    int? month,
  }) async {
    return _buildReconData();
  }

  @override
  Future<Annex1ReportData> getAnnex1Report({
    String? branchName,
    int? year,
    int? month,
  }) async {
    return const Annex1ReportData(
      branchName: 'Ogijo Branch',
      year: 2026,
      month: 9,
      monthLabel: 'September 2026',
      sundryReceipts: [],
      totalSundryReceipts: 0.0,
      sundryPaymentsGroups: [],
      totalSundryPayments: 0.0,
    );
  }

  @override
  Future<MonthlyWorkflowStatusModel> getMonthlyWorkflowStatus({
    String? branchName,
    int? year,
    int? month,
  }) async {
    return const MonthlyWorkflowStatusModel(
      id: 'wf-1',
      branchId: 'b-1',
      areaName: 'Area 1',
      year: 2026,
      month: 9,
      status: 'DRAFT',
      disbursedPrincipal: 500000.0,
      upfrontFees: 25000.0,
      netActiveCredit: 575000.0,
      collections: 250000.0,
      closingCredit: 1325000.0,
      closingSavings: 240000.0,
      vaultCashAcct1000: 100000.0,
      bankDepositsAcct1050: 150000.0,
      isGlBalanced: true,
      glVariance: 0.0,
      bmName: 'Tunde Bello',
    );
  }

  @override
  Future<List<MonthlyWorkflowPendingBranchModel>> getPendingAmMonthlySubmissions({
    int? year,
    int? month,
  }) async =>
      [];

  @override
  Future<List<MonthlyWorkflowPendingBranchModel>> getAdminSignedMonthlySubmissions({
    int? year,
    int? month,
  }) async =>
      [];
}

MonthlyReconciliationData _buildReconData() {
  return const MonthlyReconciliationData(
    banks: [
      BankStatementItem(
        bankName: 'First Bank',
        accountNumber: '2010203040',
        openingBalance: 100000.0,
        bankCharges: 500.0,
        bankInterest: 0.0,
        closingBalance: 250000.0,
      ),
    ],
    cashInHandBf: 0.0,
    overdueBf: 0.0,
    salesProfitMarkup: 0.0,
    salesCashAndCarry: 0.0,
    fundCashHoAssetReceipt: 0.0,
    fundCashHoMainReceipt: 0.0,
    fundCashOtherAreaReceipt: 0.0,
    fundCashBranchReceipt: 0.0,
    fundCashHoAssetPayment: 0.0,
    fundCashHoMainPayment: 0.0,
    fundCashBranchPayment: 0.0,
    depositWithdrawal: 0.0,
    lapseDepositReturn: 0.0,
    paidToOtherSources: 0.0,
    receivedFromOtherSources: 0.0,
    retainedEarnings: 0.0,
    headOfficeAssetAllocation: 0.0,
    lapseDepositReserve: 0.0,
    disbursedPrincipal: 0.0,
    upfrontFees: 0.0,
    savingsDeposits: 0.0,
    collections: 0.0,
    tbSalary: 0.0,
    tbRent: 0.0,
    tbElectricity: 0.0,
    tbStationery: 0.0,
    tbEntertainment: 0.0,
    tbTelephone: 0.0,
    tbRepairOffice: 0.0,
    tbTransport: 0.0,
    tbTraining: 0.0,
    tbOtherExpenses: 0.0,
    tbSalesProfit: 0.0,
    tbDamagesFine: 0.0,
    tbPassbook: 0.0,
    tbScrapsSales: 0.0,
    tbApplicationFee: 0.0,
    tbFundHoMain: 0.0,
    tbFundBranch: 0.0,
    tbFundOtherArea: 0.0,
    tbFundInternal: 0.0,
    tbContingency: 0.0,
    bank1BookBalance: 250000.0,
    bank2BookBalance: 0.0,
    bookBankBalance: 250000.0,
    bookVaultBalance: 50000.0,
    bankVariance: 0.0,
    ledgerBankChargesMonth: 0.0,
    ledgerBankInterestMonth: 0.0,
  );
}

final _internalCodePattern = RegExp(r'\b(BR|FP|BIA)-[A-Z0-9-]+|\bAccount\s+1\d{3}\b');
final _emojiPattern = RegExp(
  r'[\u{1F300}-\u{1FAFF}\u{2600}-\u{27BF}]',
  unicode: true,
);

Widget _buildHarness({
  required Widget child,
  ThemeData? theme,
  List<Override> overrides = const [],
}) {
  return ProviderScope(
    key: UniqueKey(),
    overrides: overrides,
    child: MaterialApp(
      theme: theme ?? IcareTheme.lightTheme,
      home: child,
    ),
  );
}

Widget _wrapScaffold({
  required AuthUser user,
  required ThemeData theme,
}) {
  final conn = _OnlineConn();
  final offlineDb = OfflineDatabaseService(useMemoryStore: true);
  final apiClient = ApiClient(
    connectivityService: conn,
    offlineDb: offlineDb,
    adapter: _NoopHttpAdapter(),
    isWebOverride: false,
  );
  return _buildHarness(
    theme: theme,
    overrides: [
      connectivityServiceProvider.overrideWithValue(conn),
      offlineDatabaseServiceProvider.overrideWithValue(offlineDb),
      apiClientProvider.overrideWithValue(apiClient),
      authControllerProvider.overrideWith((_) => _FakeAuthController(user, apiClient, offlineDb)),
      themeControllerProvider.overrideWith((_) => ThemeController(autoLoad: false)),
      activeCoPageProvider.overrideWith((_) => 'Placeholder'),
    ],
    child: const CoAppScaffold(),
  );
}

class _SheetLauncher extends ConsumerWidget {
  final Future<void> Function(BuildContext context, WidgetRef ref) onOpen;
  const _SheetLauncher({required this.onOpen});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Scaffold(
      body: Center(
        child: ElevatedButton(
          onPressed: () => onOpen(context, ref),
          child: const Text('Open Sheet'),
        ),
      ),
    );
  }
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  final bmUser = AuthUser(
    id: 'u-bm-1',
    username: 'bm_ogijo',
    fullName: 'Tunde Bello',
    role: 'Branch Manager',
    branch: 'Ogijo',
    branchId: 'b-1',
  );
  final coUser = AuthUser(
    id: 'u-co-1',
    username: 'co_ogijo',
    fullName: 'Ada Okafor',
    role: 'Credit Officer',
    branch: 'Ogijo',
    branchId: 'b-1',
  );

  final branches = [
    DirectoryBranchOptionModel.fromJson({'branch_id': 'br-ogi', 'name': 'Ogijo', 'code': 'OGI'}),
  ];
  final officers = [
    DirectoryOfficerOptionModel.fromJson(
        {'officer_id': 'co-1', 'username': 'co1', 'full_name': 'Ada Obi', 'branch_id': 'br-ogi'}),
    DirectoryOfficerOptionModel.fromJson(
        {'officer_id': 'co-2', 'username': 'co2', 'full_name': 'Bola Ade', 'branch_id': 'br-ogi'}),
  ];
  final sampleGroup = GroupDirectoryItemModel.fromJson({
    'group_id': 'grp-1',
    'name': 'Unity Market',
    'group_number': 'G-01',
    'meeting_day': 'Monday',
    'meeting_location': 'Ogijo Hall',
    'branch_id': 'br-ogi',
    'branch_name': 'Ogijo',
    'officer_id': 'co-1',
    'officer_name': 'Ada Obi',
    'leader_name': 'Grace Okafor',
    'status': 'Active',
    'member_count': 2,
    'active_loan_count': 1,
    'outstanding_balance': 85000,
    'group_savings_balance': 12000,
  });
  final member = MemberDirectoryItemModel.fromJson({
    'client_id': 'cli-1',
    'client_code': 'OGI-001',
    'name': 'Grace Okafor',
    'branch_id': 'br-ogi',
    'branch_name': 'Ogijo',
    'group_id': 'grp-1',
    'group_name': 'Unity Market',
    'meeting_day': 'Monday',
    'officer_id': 'co-1',
    'officer_name': 'Ada Obi',
    'raw_status': 'On Loan',
    'display_status': 'On Loan',
    'is_group_leader': true,
    'outstanding_balance': 85000,
    'savings_balance': 4000,
  });
  final memberGroups = [
    MemberGroupFilterOptionModel.fromJson({
      'group_id': 'grp-2',
      'name': 'Hope Women',
      'group_number': 'G-02',
      'branch_id': 'br-ogi',
      'officer_id': 'co-1',
      'officer_name': 'Ada Obi',
      'member_count': 5,
    }),
  ];

  final stockItem = BranchStockItemModel.fromJson({
    'item_id': 'item-phn',
    'sku_code': 'PHN-001',
    'category': 'PHONES',
    'item_name': 'Samsung A06',
    'cash_and_carry_price': 135000.0,
    'easy_buy_60d_price': 150000.0,
    'easy_buy_120d_price': 165000.0,
    'quantity_on_hand': 10,
    'quantity_reserved': 2,
    'quantity_pending_transfer': 0,
    'quantity_in_transit_out': 0,
    'reorder_level': 4,
    'quantity_available': 8,
    'is_low_stock': false,
    'in_stock': true,
  });
  final stockBranches = [
    StockBranchOptionModel.fromJson({'branch_id': 'br-ogi', 'name': 'Ogijo', 'code': 'OGI'}),
    StockBranchOptionModel.fromJson({'branch_id': 'br-ibd', 'name': 'Ibadan', 'code': 'IBD'}),
  ];
  final stockDispatch = StockDispatchModel.fromJson({
    'dispatch_id': 'dsp-1',
    'waybill_code': 'DSP-2026-1001',
    'dispatch_type': 'HO_TO_BRANCH',
    'source_location_type': 'HO_WAREHOUSE',
    'source_name': 'Central Warehouse',
    'destination_branch_id': 'br-ogi',
    'destination_name': 'Ogijo',
    'status': 'IN_TRANSIT',
    'created_at': '2026-12-06T10:00:00Z',
    'total_units': 4,
    'total_received_units': 0,
    'can_confirm': true,
    'can_ho_review': false,
    'can_cancel': false,
    'lines': [
      {
        'line_id': 'ln-1',
        'item_id': 'item-phn',
        'sku_code': 'PHN-001',
        'item_name': 'Samsung A06',
        'quantity_dispatched': 4,
        'source_available': 20,
        'destination_available': 8,
        'unit_cash_price_snapshot': 135000.0,
      },
    ],
  });

  group('Modern floating pill-dock bottom nav', () {
    for (final size in const [Size(360, 800), Size(390, 844), Size(640, 900)]) {
      for (final isDark in const [false, true]) {
        for (final isBm in const [false, true]) {
          final modeLabel = isDark ? 'Dark' : 'Light';
          final roleLabel = isBm ? 'BM' : 'CO';
          testWidgets('$roleLabel $modeLabel at ${size.width.toInt()}x${size.height.toInt()} renders cleanly and switches tabs', (tester) async {
            tester.view.physicalSize = size;
            tester.view.devicePixelRatio = 1.0;
            addTearDown(tester.view.reset);

            await tester.pumpWidget(
              _wrapScaffold(
                user: isBm ? bmUser : coUser,
                theme: isDark ? IcareTheme.darkTheme : IcareTheme.lightTheme,
              ),
            );
            await tester.pumpAndSettle();

            expect(tester.takeException(), isNull);
            final expectedLabels = isBm
                ? const ['Dashboard', 'Cashbook', 'Stock', 'Portfolio', 'Reports']
                : const ['Dashboard', 'Collections', 'Cashbook', 'Origination', 'Portfolio'];
            for (final label in expectedLabels) {
              expect(find.text(label), findsOneWidget);
            }

            // Verify zero emojis or internal codes across rendered text widgets.
            for (final t in tester.widgetList<Text>(find.byType(Text))) {
              final data = t.data ?? '';
              expect(_emojiPattern.hasMatch(data), isFalse, reason: 'Emoji found in "$data"');
              expect(_internalCodePattern.hasMatch(data), isFalse, reason: 'Internal code in "$data"');
            }

            // Verify active tab pill highlight container and tab tap interaction.
            await tester.tap(find.text(expectedLabels[2]));
            await tester.pumpAndSettle();
            expect(tester.takeException(), isNull);
            expect(find.byType(AnimatedContainer), findsWidgets);
          });
        }
      }
    }
  });

  group('IcareSheetContainer & showIcareAdaptiveSheet keyboard safety', () {
    testWidgets('Mobile 360x800 with 300px keyboard inset keeps 46px CTA tappable', (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1.0;
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      addTearDown(tester.view.reset);

      bool? result;
      await tester.pumpWidget(
        _buildHarness(
          child: _SheetLauncher(
            onOpen: (ctx, _) async {
              result = await showIcareAdaptiveSheet<bool>(
                context: ctx,
                fitContent: true,
                builder: (sCtx, isDialog) => IcareSheetContainer(
                  isDialog: isDialog,
                  title: 'Quick Entry',
                  metaLabel: 'Ogijo Branch',
                  onClose: () => Navigator.of(sCtx).pop(false),
                  body: const TextField(
                    keyboardType: TextInputType.numberWithOptions(decimal: true),
                    decoration: InputDecoration(labelText: 'Amount'),
                  ),
                  secondaryAction: OutlinedButton(
                    onPressed: () => Navigator.of(sCtx).pop(false),
                    style: IcareSheetContainer.secondaryButtonStyle(
                      IcareSurfaceTokens.of(sCtx),
                      isDialog: isDialog,
                    ),
                    child: const Text('Cancel'),
                  ),
                  primaryAction: ElevatedButton(
                    onPressed: () => Navigator.of(sCtx).pop(true),
                    style: IcareSheetContainer.primaryButtonStyle(
                      IcareSurfaceTokens.of(sCtx),
                      isDialog: isDialog,
                    ),
                    child: const Text('Submit Entry'),
                  ),
                ),
              );
            },
          ),
        ),
      );
      await tester.tap(find.text('Open Sheet'));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.byType(Sheet), findsOneWidget);
      expect(find.byType(AlertDialog), findsNothing);
      final submitSize = tester.getSize(find.widgetWithText(ElevatedButton, 'Submit Entry'));
      expect(submitSize.height, greaterThanOrEqualTo(46.0));

      await tester.tap(find.text('Submit Entry'));
      await tester.pumpAndSettle();
      expect(result, isTrue);
    });

    testWidgets('Desktop 1280x900 renders Dialog', (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        _buildHarness(
          child: _SheetLauncher(
            onOpen: (ctx, _) => showIcareAdaptiveSheet<void>(
              context: ctx,
              fitContent: true,
              builder: (sCtx, isDialog) => IcareSheetContainer(
                isDialog: isDialog,
                title: 'Quick Entry',
                body: const Text('Desktop content'),
                primaryAction: ElevatedButton(
                  onPressed: () => Navigator.of(sCtx).pop(),
                  child: const Text('Done'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open Sheet'));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.byType(Dialog), findsOneWidget);
      expect(find.byType(Sheet), findsNothing);
    });
  });

  group('All 7 gd_dialogs adaptive mobile sheets & desktop dialogs', () {
    final cases = <(String, Future<void> Function(BuildContext, WidgetRef))>[
      (
        'createOrEditGroup',
        (ctx, ref) => showCreateOrEditGroupDialog(
              context: ctx,
              ref: ref,
              isAdmin: false,
              availableBranches: branches,
              availableOfficers: officers,
              defaultBranchId: 'br-ogi',
              onFlash: (_, {isError = false}) {},
            ),
      ),
      (
        'reassignGroupOfficer',
        (ctx, ref) => showReassignGroupOfficerDialog(
              context: ctx,
              ref: ref,
              group: sampleGroup,
              availableOfficers: officers,
              onFlash: (_, {isError = false}) {},
            ),
      ),
      (
        'moveMemberGroup',
        (ctx, ref) => showMoveMemberGroupDialog(
              context: ctx,
              ref: ref,
              member: member,
              availableGroups: memberGroups,
              onFlash: (_, {isError = false}) {},
            ),
      ),
      (
        'groupRoster',
        (ctx, ref) => showGroupRosterDialog(context: ctx, ref: ref, group: sampleGroup),
      ),
      (
        'memberDossier',
        (ctx, ref) => showMemberDossierDialog(
              context: ctx,
              ref: ref,
              clientCode: 'OGI-001',
              memberName: 'Grace Okafor',
            ),
      ),
      (
        'rejectProfileRequest',
        (ctx, ref) => showRejectProfileRequestDialog(ctx, 'Grace Okafor'),
      ),
      (
        'portfolioTransfer',
        (ctx, ref) => showPortfolioTransferDialog(
              context: ctx,
              ref: ref,
              canSelectBranch: true,
              availableBranches: branches,
              availableOfficers: officers,
              defaultBranchId: 'br-ogi',
              onFlash: (_, {isError = false}) {},
            ),
      ),
    ];

    for (final (name, opener) in cases) {
      testWidgets('gd_dialogs.$name renders Sheet on 360x800 and Dialog on 1280x900', (tester) async {
        final api = _FakeGroupsApi(ApiClient(adapter: _NoopHttpAdapter(), isWebOverride: false));

        // Mobile check
        tester.view.physicalSize = const Size(360, 800);
        tester.view.devicePixelRatio = 1.0;
        await tester.pumpWidget(
          _buildHarness(
            overrides: [groupsDirectoryApiServiceProvider.overrideWithValue(api)],
            child: _SheetLauncher(onOpen: opener),
          ),
        );
        await tester.tap(find.text('Open Sheet'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull, reason: 'Mobile overflow/error in $name');
        expect(find.byType(Sheet), findsOneWidget, reason: '$name should render Sheet on 360px');
        expect(find.byType(AlertDialog), findsNothing, reason: '$name must not render AlertDialog on mobile');

        // Verify sticky CTA buttons meet 46px height target
        for (final btn in [
          ...tester.widgetList<ElevatedButton>(find.byType(ElevatedButton)),
          ...tester.widgetList<OutlinedButton>(find.byType(OutlinedButton)),
        ]) {
          final box = tester.getSize(find.byWidget(btn));
          if (box.height > 0 && box.width > 100) {
            expect(box.height, greaterThanOrEqualTo(46.0), reason: 'CTA too short in mobile $name');
          }
        }

        // Close sheet cleanly via close icon
        final closeBtn = find.byTooltip('Close');
        if (closeBtn.evaluate().isNotEmpty) {
          await tester.tap(closeBtn.first);
        } else {
          await tester.tap(find.text('Cancel').first);
        }
        await tester.pumpAndSettle();

        // Desktop check
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        await tester.pumpWidget(
          _buildHarness(
            overrides: [groupsDirectoryApiServiceProvider.overrideWithValue(api)],
            child: _SheetLauncher(onOpen: opener),
          ),
        );
        await tester.tap(find.text('Open Sheet'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull, reason: 'Desktop error in $name');
        expect(find.byType(Dialog), findsOneWidget, reason: '$name should render Dialog on 1280px');
        expect(find.byType(Sheet), findsNothing);
        tester.view.reset();
      });
    }
  });

  group('All 5 bs_dialogs adaptive mobile sheets, decimal keypads & desktop dialogs', () {
    final cases = <(String, Future<void> Function(BuildContext, WidgetRef))>[
      (
        'editReorderLevel',
        (ctx, ref) => showEditReorderLevelDialog(
              context: ctx,
              ref: ref,
              branchId: 'br-ogi',
              item: stockItem,
              onFlash: (_, {isError = false}) {},
            ),
      ),
      (
        'confirmDispatch',
        (ctx, ref) => showConfirmDispatchDialog(
              context: ctx,
              ref: ref,
              dispatch: stockDispatch,
              onFlash: (_, {isError = false}) {},
            ),
      ),
      (
        'createRequisition',
        (ctx, ref) => showCreateRequisitionDialog(
              context: ctx,
              ref: ref,
              branchId: 'br-ogi',
              catalogItems: [stockItem],
              onFlash: (_, {isError = false}) {},
            ),
      ),
      (
        'requestInterBranchTransfer',
        (ctx, ref) => showRequestInterBranchTransferDialog(
              context: ctx,
              ref: ref,
              sourceBranchId: 'br-ogi',
              destinationBranches: stockBranches,
              branchItems: [stockItem],
              onFlash: (_, {isError = false}) {},
            ),
      ),
      (
        'createAdjustmentRequest',
        (ctx, ref) => showCreateAdjustmentRequestDialog(
              context: ctx,
              ref: ref,
              branchId: 'br-ogi',
              branchItems: [stockItem],
              onFlash: (_, {isError = false}) {},
            ),
      ),
    ];

    for (final (name, opener) in cases) {
      testWidgets('bs_dialogs.$name renders Sheet + decimal keypad on 360x800 and Dialog on 1280x900', (tester) async {
        final api = _FakeBranchStockApi(ApiClient(adapter: _NoopHttpAdapter(), isWebOverride: false));

        tester.view.physicalSize = const Size(360, 800);
        tester.view.devicePixelRatio = 1.0;
        await tester.pumpWidget(
          _buildHarness(
            overrides: [branchStockApiServiceProvider.overrideWithValue(api)],
            child: _SheetLauncher(onOpen: opener),
          ),
        );
        await tester.tap(find.text('Open Sheet'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull, reason: 'Mobile overflow/error in $name');
        expect(find.byType(Sheet), findsOneWidget);
        expect(find.byType(AlertDialog), findsNothing);

        final numericFields = tester
            .widgetList<TextField>(find.byType(TextField))
            .where((f) => f.keyboardType == const TextInputType.numberWithOptions(decimal: true));
        expect(numericFields.isNotEmpty, isTrue, reason: '$name should expose decimal keypad');

        // Close sheet
        await tester.tap(find.text('Cancel').first);
        await tester.pumpAndSettle();

        // Desktop check
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        await tester.pumpWidget(
          _buildHarness(
            overrides: [branchStockApiServiceProvider.overrideWithValue(api)],
            child: _SheetLauncher(onOpen: opener),
          ),
        );
        await tester.tap(find.text('Open Sheet'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.byType(Dialog), findsOneWidget);
        expect(find.byType(Sheet), findsNothing);
        tester.view.reset();
      });
    }
  });

  group('Bank reconciliation & reports workflow adaptive modals', () {
    testWidgets('Post Bank Charges opens Sheet on 360x800 and Dialog on 1280x900', (tester) async {
      addTearDown(tester.view.reset);
      Widget buildRec() => _buildHarness(
            child: Scaffold(
              body: SingleChildScrollView(
                padding: const EdgeInsets.all(12),
                child: BankReconciliationFormWidget(
                  initialData: _buildReconData(),
                  branchName: 'Ogijo',
                  year: 2026,
                  month: 11,
                  isReadOnly: false,
                  isBmRole: true,
                  canEditBankStatement: true,
                  onSaved: () {},
                ),
              ),
            ),
          );

      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1.0;
      await tester.pumpWidget(buildRec());
      await tester.pumpAndSettle();

      final btn = find.text('Post Bank Charges');
      await tester.ensureVisible(btn);
      await tester.pumpAndSettle();
      await tester.tap(btn);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byType(Sheet), findsOneWidget);
      expect(find.text('Bank Charges'), findsOneWidget);
      expect(
        tester
            .widgetList<TextField>(find.byType(TextField))
            .any((f) => f.keyboardType == const TextInputType.numberWithOptions(decimal: true)),
        isTrue,
      );
      await tester.tap(find.text('Cancel').first);
      await tester.pumpAndSettle();

      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      await tester.pumpWidget(buildRec());
      await tester.pumpAndSettle();

      final desktopBtn = find.text('Post Bank Charges');
      await tester.ensureVisible(desktopBtn);
      await tester.pumpAndSettle();
      await tester.tap(desktopBtn);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byType(Dialog), findsOneWidget);
      expect(find.byType(Sheet), findsNothing);
      tester.view.reset();
    });

    testWidgets('BM Verify & Submit opens Submit Report Sheet on 360x800 and Dialog on 1280x900', (tester) async {
      addTearDown(tester.view.reset);
      final conn = _OnlineConn();
      final offlineDb = OfflineDatabaseService(useMemoryStore: true);
      final apiClient = ApiClient(
        connectivityService: conn,
        offlineDb: offlineDb,
        adapter: _NoopHttpAdapter(),
        isWebOverride: false,
      );
      final reportsApi = _FakeReportsApi(apiClient);

      Widget buildReports() => _buildHarness(
            overrides: [
              connectivityServiceProvider.overrideWithValue(conn),
              offlineDatabaseServiceProvider.overrideWithValue(offlineDb),
              apiClientProvider.overrideWithValue(apiClient),
              authControllerProvider.overrideWith((_) => _FakeAuthController(bmUser, apiClient, offlineDb)),
              themeControllerProvider.overrideWith((_) => ThemeController(autoLoad: false)),
              reportsApiServiceProvider.overrideWithValue(reportsApi),
            ],
            child: const Scaffold(
              body: SingleChildScrollView(
                padding: EdgeInsets.all(12),
                child: ReportsExportScreen(),
              ),
            ),
          );

      // Mobile 360x800
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1.0;
      await tester.pumpWidget(buildReports());
      await tester.pumpAndSettle();

      final submitBtn = find.text('Verify & Submit to Area Manager');
      await tester.ensureVisible(submitBtn);
      await tester.pumpAndSettle();
      await tester.tap(submitBtn);
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.byType(Sheet), findsOneWidget);
      expect(find.text('Submit Report'), findsOneWidget);
      await tester.tap(find.text('Cancel').first);
      await tester.pumpAndSettle();

      // Desktop 1280x900
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      await tester.pumpWidget(buildReports());
      await tester.pumpAndSettle();

      final desktopSubmit = find.text('Verify & Submit to Area Manager');
      await tester.ensureVisible(desktopSubmit);
      await tester.pumpAndSettle();
      await tester.tap(desktopSubmit);
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.byType(Dialog), findsOneWidget);
      expect(find.byType(Sheet), findsNothing);
      tester.view.reset();
    });
  });
}
