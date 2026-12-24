// ignore_for_file: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../shared/presentation/co_app_scaffold.dart';
import '../../../core/auth/auth_controller.dart';
import '../../../core/auth/auth_state.dart';
import '../../../core/auth/role_utils.dart';
import '../../../core/errors/app_error_formatter.dart';
import '../../../core/theme/icare_theme_tokens.dart';
import '../data/datasources/reports_api_service.dart';
import '../data/models/report_models.dart';
import '../../../core/widgets/icare_skeleton_loader.dart';
import 'widgets/admin_reports_export_view.dart';
import 'widgets/am_reports_export_view.dart';
import 'widgets/bank_reconciliation_form_widget.dart';
import 'widgets/bm_reports_export_view.dart';
import 'reports_navigation.dart';
import 'package:frontend_flutter/core/theme/icare_motion.dart';

export 'reports_navigation.dart';

/// Target branch filter passed from external navigation (AM Dashboard, AM Portfolio, etc.)
final reportsTargetBranchProvider = StateProvider<String?>((ref) => null);

/// Target reporting year/month passed from external navigation (Finance Monthly Close tracker, etc.)
final reportsTargetYearProvider = StateProvider<int?>((ref) => null);
final reportsTargetMonthProvider = StateProvider<int?>((ref) => null);

/// Target tab index (0: Monthly Executive Statements, 1: Area Branches Comparison, 2: Data Exports & Downloads)
final reportsTargetTabProvider = StateProvider<int?>((ref) => null);

/// Target sub-tab index within Monthly Executive Statements (0: Deposits, 1: Credit, 2: Receipts & Payments, 3: Annex-1, 4: Trial Balance, 5: CO Summary, 6: Bank Rec)
final reportsTargetSubTabProvider = StateProvider<int?>((ref) => null);

class ReportsExportScreen extends ConsumerStatefulWidget {
  const ReportsExportScreen({super.key});

  @override
  ConsumerState<ReportsExportScreen> createState() =>
      _ReportsExportScreenState();
}

class _ReportsExportScreenState extends ConsumerState<ReportsExportScreen> {
  // Filter State
  String? _selectedBranchName;
  String _selectedProductName = 'All Products';
  String _selectedOfficerName = 'All Officers';
  String _dateMode = 'As of Date'; // 'As of Date', 'Date Range', 'All Time'
  DateTime _asOfDate = DateTime.now();
  DateTime _startDate = DateTime(DateTime.now().year, DateTime.now().month, 1);
  DateTime _endDate = DateTime.now();

  // Monthly Executive Parity State (defaults to current calendar month & year)
  int _selectedExecMonth = DateTime.now().month;
  int _selectedExecYear = DateTime.now().year;
  int _selectedExecSubTab =
      0; // 0: A. Deposit Statement, 1: B. Credit Statement, 2: Receipts & Payments, 3: Annex-1 Sundry, 4: Trial Balance, 5: CO Summary, 6: Bank Reconciliation
  String _selectedDepositProgramFilter =
      'All'; // 'All', 'Monthly', 'Weekly', 'Daily'
  String _selectedCreditProgramFilter =
      'Consolidated Total'; // 'Consolidated Total', 'Monthly', 'Weekly', 'Daily'
  bool _showRawTableOnMobile = false;
  String _selectedTbSectionFilter = 'All';
  int _selectedRpSegmentIndex =
      0; // 0: All Movements, 1: Receipts (Inflows), 2: Payments (Outflows)

  // Futures & Cache
  ReportsMeta? _cachedMeta;
  Future<AreaComparisonData>? _areaFuture;
  Future<MonthlyParityData>? _parityFuture;
  Future<MonthlyExecutiveStatementsData>? _statementsFuture;
  Future<Annex1ReportData>? _annex1Future;
  Future<MonthlyReconciliationData>? _reconciliationFuture;
  Future<MonthlyWorkflowStatusModel>? _workflowStatusFuture;
  Future<List<MonthlyWorkflowPendingBranchModel>>? _pendingSubmissionsFuture;
  Future<List<MonthlyWorkflowPendingBranchModel>>? _adminSignedFuture;
  bool _isWorkflowSubmitting = false;

  bool _isExecutiveAdminRole(String role) {
    final normalized = role.trim().toLowerCase();
    return normalized == 'admin' ||
        normalized == 'super admin' ||
        normalized == 'superadmin';
  }

  bool _isHoOversightRole(String role) {
    return _isExecutiveAdminRole(role) ||
        IcareRoleUtils.isDirector(role) ||
        IcareRoleUtils.isAuditor(role) ||
        IcareRoleUtils.isAccountManager(role);
  }

  final _currencyFormat = NumberFormat('#,##0.00');
  final _dateFormat = DateFormat('yyyy-MM-dd');

  @override
  void initState() {
    super.initState();
    // Resolve user branch immediately if Branch Manager
    final authState = ref.read(authControllerProvider);
    if (authState is AuthStateAuthenticated) {
      final user = authState.user;
      final role = user.role.trim();
      if (role == 'Branch Manager' || role == 'BM') {
        _selectedBranchName = user.branch;
      }
    }

    // Resolve external target parameters if passed from AM dashboard, portfolio, or Finance workspace
    final targetBranch = ref.read(reportsTargetBranchProvider);
    if (targetBranch != null) {
      _selectedBranchName = targetBranch;
    }
    final targetYear = ref.read(reportsTargetYearProvider);
    if (targetYear != null) {
      _selectedExecYear = targetYear;
    }
    final targetMonth = ref.read(reportsTargetMonthProvider);
    if (targetMonth != null && targetMonth >= 1 && targetMonth <= 12) {
      _selectedExecMonth = targetMonth;
    }
    final targetTab = ref.read(reportsTargetTabProvider);
    final targetSubTab = ref.read(reportsTargetSubTabProvider);
    ReportSection? initialTargetSection;
    if (targetSubTab != null) {
      _selectedExecSubTab = targetSubTab;
      initialTargetSection = sectionForSubTabIndex(targetSubTab);
    } else if (targetTab != null) {
      final auth = ref.read(authControllerProvider);
      final u = auth is AuthStateAuthenticated ? auth.user : null;
      final roleStr = u?.role ?? '';
      final isAmUser = roleStr == 'Area Manager' || roleStr == 'AM';
      if (_isHoOversightRole(roleStr)) {
        initialTargetSection = targetTab == 1
            ? ReportSection.depositStatement
            : (targetTab == 2 ? ReportSection.exports : ReportSection.overview);
      } else if (isAmUser) {
        initialTargetSection = targetTab == 0
            ? ReportSection.depositStatement
            : (targetTab == 2 ? ReportSection.exports : ReportSection.overview);
      } else {
        initialTargetSection =
            targetTab == 1 ? ReportSection.exports : ReportSection.overview;
      }
    }

    Future.microtask(() {
      if (mounted) {
        if (initialTargetSection != null) {
          ref.read(activeReportSectionProvider.notifier).state =
              initialTargetSection;
          ref.read(reportsSidebarExpandedProvider.notifier).state = true;
        }
        ref.read(reportsTargetBranchProvider.notifier).state = null;
        ref.read(reportsTargetYearProvider.notifier).state = null;
        ref.read(reportsTargetMonthProvider.notifier).state = null;
        ref.read(reportsTargetTabProvider.notifier).state = null;
        ref.read(reportsTargetSubTabProvider.notifier).state = null;
      }
    });

    _initFutures();
  }

  void _initFutures() {
    final authState = ref.read(authControllerProvider);
    final user = authState is AuthStateAuthenticated ? authState.user : null;
    if (user == null) return;
    final role = user.role.trim();
    final isCoUser =
        role == 'Credit Officer' || role == 'CO' || role == 'Officer';
    if (isCoUser) return;

    final isAmUser = role == 'Area Manager' || role == 'AM';
    final isHoOversight = _isHoOversightRole(role);

    final api = ref.read(reportsApiServiceProvider);
    final asOfStr =
        _dateMode == 'As of Date' ? _dateFormat.format(_asOfDate) : null;
    final startStr =
        _dateMode == 'Date Range' ? _dateFormat.format(_startDate) : null;
    final endStr =
        _dateMode == 'Date Range' ? _dateFormat.format(_endDate) : null;

    if (isHoOversight) {
      api.getReportsMeta().then((meta) {
        if (mounted) {
          setState(() => _cachedMeta = meta);
        }
      }).catchError((_) {});
      _loadAdminSignedWorkflowAndStatements(api);
      return;
    }

    // Initialize all business futures immediately for BM / AM views
    _parityFuture = api.getMonthlyParity(
      branchName: _selectedBranchName,
      year: _selectedExecYear,
      month: _selectedExecMonth,
      officerName: _selectedOfficerName,
      productName: _selectedProductName,
    );
    _statementsFuture = api.getOfficialStatements(
      branchName: _selectedBranchName,
      year: _selectedExecYear,
      month: _selectedExecMonth,
      officerName: _selectedOfficerName,
      productName: _selectedProductName,
    );
    _annex1Future = api.getAnnex1Report(
      branchName: _selectedBranchName,
      year: _selectedExecYear,
      month: _selectedExecMonth,
    );
    _reconciliationFuture = api.getMonthlyReconciliation(
      branchName: _selectedBranchName,
      year: _selectedExecYear,
      month: _selectedExecMonth,
    );
    _workflowStatusFuture = api.getMonthlyWorkflowStatus(
      branchName: _selectedBranchName,
      year: _selectedExecYear,
      month: _selectedExecMonth,
    );
    if (isAmUser) {
      _pendingSubmissionsFuture = api.getPendingAmMonthlySubmissions(
        year: _selectedExecYear,
        month: _selectedExecMonth,
      );
      _areaFuture = api.getAreaComparison(
        productName: _selectedProductName,
        asOfDate: asOfStr,
        startDate: startStr,
        endDate: endStr,
        year: _selectedExecYear,
        month: _selectedExecMonth,
      );
    }

    // Fetch metadata asynchronously for branch/product/officer options
    api.getReportsMeta().then((meta) {
      if (mounted) {
        setState(() {
          _cachedMeta = meta;
          if (_selectedBranchName == null) {
            if (meta.scopeLevel == 'BRANCH' && meta.defaultBranch != null) {
              _selectedBranchName = meta.defaultBranch;
            } else {
              _selectedBranchName = meta.defaultBranch ??
                  (meta.branches.isNotEmpty ? meta.branches.first.name : null);
            }
            _refreshCurrentTabData();
          }
        });
      }
    }).catchError((_) {});
  }

  void _loadAdminSignedWorkflowAndStatements(ReportsApiService api) {
    _adminSignedFuture = api
        .getAdminSignedMonthlySubmissions(
      year: _selectedExecYear,
      month: _selectedExecMonth,
    )
        .then((items) {
      final operational = items;

      if (mounted) {
        if (operational.isEmpty) {
          setState(() {
            _selectedBranchName = null;
            _parityFuture = null;
            _statementsFuture = null;
            _annex1Future = null;
            _reconciliationFuture = null;
            _workflowStatusFuture = null;
          });
        } else {
          final stillPresent =
              operational.any((s) => s.branchName == _selectedBranchName);
          final resolvedBranch =
              stillPresent ? _selectedBranchName! : operational.first.branchName;
          _loadStatementsForVerifiedBranch(api, resolvedBranch);
        }
      }
      return operational;
    });
  }

  void _loadStatementsForVerifiedBranch(
    ReportsApiService api,
    String verifiedBranchName,
  ) {
    setState(() {
      _selectedBranchName = verifiedBranchName;
      _parityFuture = api.getMonthlyParity(
        branchName: verifiedBranchName,
        year: _selectedExecYear,
        month: _selectedExecMonth,
        officerName: _selectedOfficerName,
        productName: _selectedProductName,
      );
      _statementsFuture = api.getOfficialStatements(
        branchName: verifiedBranchName,
        year: _selectedExecYear,
        month: _selectedExecMonth,
        officerName: _selectedOfficerName,
        productName: _selectedProductName,
      );
      _annex1Future = api.getAnnex1Report(
        branchName: verifiedBranchName,
        year: _selectedExecYear,
        month: _selectedExecMonth,
      );
      _reconciliationFuture = api.getMonthlyReconciliation(
        branchName: verifiedBranchName,
        year: _selectedExecYear,
        month: _selectedExecMonth,
      );
      _workflowStatusFuture = api.getMonthlyWorkflowStatus(
        branchName: verifiedBranchName,
        year: _selectedExecYear,
        month: _selectedExecMonth,
      );
    });
  }

  void _refreshCurrentTabData() {
    final authState = ref.read(authControllerProvider);
    final user = authState is AuthStateAuthenticated ? authState.user : null;
    if (user == null) return;
    final role = user.role.trim();
    final isCoUser =
        role == 'Credit Officer' || role == 'CO' || role == 'Officer';
    if (isCoUser) return;

    final api = ref.read(reportsApiServiceProvider);
    if (_isHoOversightRole(role)) {
      setState(() {
        _loadAdminSignedWorkflowAndStatements(api);
      });
      return;
    }

    final isAmUser = role == 'Area Manager' || role == 'AM';

    final asOfStr =
        _dateMode == 'As of Date' ? _dateFormat.format(_asOfDate) : null;
    final startStr =
        _dateMode == 'Date Range' ? _dateFormat.format(_startDate) : null;
    final endStr =
        _dateMode == 'Date Range' ? _dateFormat.format(_endDate) : null;

    setState(() {
      if (isAmUser) {
        _areaFuture = api.getAreaComparison(
          productName: _selectedProductName,
          asOfDate: asOfStr,
          startDate: startStr,
          endDate: endStr,
          year: _selectedExecYear,
          month: _selectedExecMonth,
        );
        _pendingSubmissionsFuture = api.getPendingAmMonthlySubmissions(
          year: _selectedExecYear,
          month: _selectedExecMonth,
        );
      }
      _parityFuture = api.getMonthlyParity(
        branchName: _selectedBranchName,
        year: _selectedExecYear,
        month: _selectedExecMonth,
        officerName: _selectedOfficerName,
        productName: _selectedProductName,
      );
      _statementsFuture = api.getOfficialStatements(
        branchName: _selectedBranchName,
        year: _selectedExecYear,
        month: _selectedExecMonth,
        officerName: _selectedOfficerName,
        productName: _selectedProductName,
      );
      _annex1Future = api.getAnnex1Report(
        branchName: _selectedBranchName,
        year: _selectedExecYear,
        month: _selectedExecMonth,
      );
      _reconciliationFuture = api.getMonthlyReconciliation(
        branchName: _selectedBranchName,
        year: _selectedExecYear,
        month: _selectedExecMonth,
      );
      _workflowStatusFuture = api.getMonthlyWorkflowStatus(
        branchName: _selectedBranchName,
        year: _selectedExecYear,
        month: _selectedExecMonth,
      );
    });
  }

  String _formatNgn(double value) => '₦${_currencyFormat.format(value)}';

  @override
  Widget build(BuildContext context) {
    // Reactive listeners for context updates while already mounted
    ref.listen<String?>(reportsTargetBranchProvider, (prev, next) {
      if (next != null) {
        setState(() => _selectedBranchName = next);
        _refreshCurrentTabData();
        Future.microtask(() {
          if (mounted)
            ref.read(reportsTargetBranchProvider.notifier).state = null;
        });
      }
    });

    ref.listen<int?>(reportsTargetYearProvider, (prev, next) {
      if (next != null) {
        setState(() => _selectedExecYear = next);
        Future.microtask(() {
          if (mounted) {
            ref.read(reportsTargetYearProvider.notifier).state = null;
          }
        });
        _refreshCurrentTabData();
      }
    });

    ref.listen<int?>(reportsTargetMonthProvider, (prev, next) {
      if (next != null && next >= 1 && next <= 12) {
        setState(() => _selectedExecMonth = next);
        Future.microtask(() {
          if (mounted) {
            ref.read(reportsTargetMonthProvider.notifier).state = null;
          }
        });
        _refreshCurrentTabData();
      }
    });

    ref.listen<int?>(reportsTargetTabProvider, (prev, next) {
      if (next != null) {
        final auth = ref.read(authControllerProvider);
        final u = auth is AuthStateAuthenticated ? auth.user : null;
        final roleStr = u?.role ?? '';
        final isAmUser = roleStr == 'Area Manager' || roleStr == 'AM';
        final ReportSection mapped;
        if (_isHoOversightRole(roleStr)) {
          mapped = next == 1
              ? ReportSection.depositStatement
              : (next == 2 ? ReportSection.exports : ReportSection.overview);
        } else if (isAmUser) {
          mapped = next == 0
              ? ReportSection.depositStatement
              : (next == 2 ? ReportSection.exports : ReportSection.overview);
        } else {
          mapped = next == 1 ? ReportSection.exports : ReportSection.overview;
        }
        Future.microtask(() {
          if (mounted) {
            ref.read(activeReportSectionProvider.notifier).state = mapped;
            ref.read(reportsSidebarExpandedProvider.notifier).state = true;
            ref.read(reportsTargetTabProvider.notifier).state = null;
          }
        });
        _refreshCurrentTabData();
      }
    });

    ref.listen<int?>(reportsTargetSubTabProvider, (prev, next) {
      if (next != null) {
        setState(() => _selectedExecSubTab = next);
        Future.microtask(() {
          if (mounted) {
            ref.read(activeReportSectionProvider.notifier).state =
                sectionForSubTabIndex(next);
            ref.read(reportsSidebarExpandedProvider.notifier).state = true;
            ref.read(reportsTargetSubTabProvider.notifier).state = null;
          }
        });
        _refreshCurrentTabData();
      }
    });

    final ReportSection activeSection = ref.watch(activeReportSectionProvider);
    final int? mappedSubTab = subTabIndexForSection(activeSection);
    if (mappedSubTab != null && _selectedExecSubTab != mappedSubTab) {
      _selectedExecSubTab = mappedSubTab;
    }

    final authState = ref.watch(authControllerProvider);
    final user = authState is AuthStateAuthenticated ? authState.user : null;

    if (user == null) {
      return const Center(child: Text('Session expired. Please re-login.'));
    }

    final role = user.role.trim();
    final isCo = role == 'Credit Officer' || role == 'CO' || role == 'Officer';
    final isExecutiveAdmin = _isExecutiveAdminRole(role);
    final isHoOversight = _isHoOversightRole(role);
    final isBm = role == 'Branch Manager' || role == 'BM';
    final isAm = role == 'Area Manager' || role == 'AM';
    final tokens = IcareSurfaceTokens.of(context);

    // Access guard: CO prohibited
    if (isCo) {
      return Container(
        padding: const EdgeInsets.all(24),
        decoration: BoxDecoration(
          color: tokens.dangerBg,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: tokens.dangerBorder),
        ),
        child: Row(
          children: [
            Icon(Icons.gpp_bad, color: tokens.dangerDot, size: 24),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                'Access Denied: You do not have permission to access Reports & Export.',
                style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.bold,
                    color: tokens.dangerText),
              ),
            ),
          ],
        ),
      );
    }

    ref.listen<int>(globalRefreshSignalProvider, (prev, next) {
      if (next != prev) {
        _refreshCurrentTabData();
      }
    });

    if (isHoOversight) {
      final api = ref.read(reportsApiServiceProvider);
      final title = IcareRoleUtils.isDirector(role)
          ? 'Director Executive Financial Oversight'
          : (IcareRoleUtils.isAuditor(role)
              ? 'Internal Audit & General Ledger Oversight'
              : (IcareRoleUtils.isAccountManager(role)
                  ? 'Account Manager Treasury & Ledger Control'
                  : 'Head Office Financial Reporting Control'));
      return AdminReportsExportView(
        selectedYear: _selectedExecYear,
        selectedMonth: _selectedExecMonth,
        activeSection: activeSection,
        selectedBranchName: _selectedBranchName,
        selectedProductName: _selectedProductName,
        selectedOfficerName: _selectedOfficerName,
        cachedMeta: _cachedMeta,
        adminSignedFuture: _adminSignedFuture,
        isWorkflowSubmitting: _isWorkflowSubmitting,
        isReadOnlyOversight: !isExecutiveAdmin,
        workspaceTitle: title,
        onSectionChanged: _selectReportSection,
        onPeriodChanged: (year, month) {
          setState(() {
            _selectedExecYear = year;
            _selectedExecMonth = month;
            _loadAdminSignedWorkflowAndStatements(api);
          });
        },
        onSelectBranch: (branch) {
          _loadStatementsForVerifiedBranch(api, branch.branchName);
        },
        onInspectBranch: (branch) {
          _selectReportSection(ReportSection.depositStatement);
          _loadStatementsForVerifiedBranch(api, branch.branchName);
        },
        onLockReport: (branch) => _lockSignedBranchFromAdminQueue(branch),
        onProductChanged: (product) {
          setState(() => _selectedProductName = product);
          if (_selectedBranchName != null) {
            _loadStatementsForVerifiedBranch(api, _selectedBranchName!);
          }
        },
        onOfficerChanged: (officer) {
          setState(() => _selectedOfficerName = officer);
          if (_selectedBranchName != null) {
            _loadStatementsForVerifiedBranch(api, _selectedBranchName!);
          }
        },
        onRefresh: () {
          setState(() => _loadAdminSignedWorkflowAndStatements(api));
        },
        statementsInspectorBuilder: (_) =>
            _buildAuditedStatementsSubTabsPanel(),
      );
    }

    if (isAm) {
      return AmReportsExportView(
        selectedYear: _selectedExecYear,
        selectedMonth: _selectedExecMonth,
        activeSection: activeSection,
        selectedBranchName: _selectedBranchName,
        selectedProductName: _selectedProductName,
        selectedOfficerName: _selectedOfficerName,
        dateMode: _dateMode,
        asOfDate: _asOfDate,
        startDate: _startDate,
        endDate: _endDate,
        cachedMeta: _cachedMeta,
        areaFuture: _areaFuture,
        pendingSubmissionsFuture: _pendingSubmissionsFuture,
        parityFuture: _parityFuture,
        workflowStatusFuture: _workflowStatusFuture,
        isWorkflowSubmitting: _isWorkflowSubmitting,
        onSectionChanged: _selectReportSection,
        onPeriodChanged: (year, month) {
          setState(() {
            _selectedExecYear = year;
            _selectedExecMonth = month;
          });
          _refreshCurrentTabData();
        },
        onSelectBranchName: (branchName) {
          setState(() => _selectedBranchName = branchName);
          _refreshCurrentTabData();
        },
        onInspectBranchName: (branchName) {
          setState(() {
            _selectedBranchName = branchName;
          });
          _selectReportSection(ReportSection.depositStatement);
          _refreshCurrentTabData();
        },
        onProductChanged: (product) {
          setState(() => _selectedProductName = product);
          _refreshCurrentTabData();
        },
        onOfficerChanged: (officer) {
          setState(() => _selectedOfficerName = officer);
          _refreshCurrentTabData();
        },
        onDateFilterChanged: ({mode, asOf, start, end}) {
          setState(() {
            if (mode != null) _dateMode = mode;
            if (asOf != null) _asOfDate = asOf;
            if (start != null) _startDate = start;
            if (end != null) _endDate = end;
          });
          _refreshCurrentTabData();
        },
        onEndorseStatus: (st) => _showAmEndorseDialog(st),
        onReturnStatus: (st) => _showAmReturnDialog(st),
        onEndorseQueueItem: (branch) => _endorseBranchFromAmQueue(branch),
        onReturnQueueItem: (branch) => _returnBranchFromAmQueue(branch),
        onSealRegionalPackage: () => _sealAreaMonthlyPackage(),
        onRefresh: _refreshCurrentTabData,
        statementsInspectorBuilder: _buildAuditedStatementsSubTabsPanel,
      );
    }

    if (isBm) {
      final effectiveBmBranch = (_selectedBranchName != null &&
              _selectedBranchName!.isNotEmpty &&
              !_selectedBranchName!.startsWith('All'))
          ? _selectedBranchName!
          : user.branch;
      return BmReportsExportView(
        branchName: effectiveBmBranch,
        selectedYear: _selectedExecYear,
        selectedMonth: _selectedExecMonth,
        activeSection: activeSection,
        selectedProductName: _selectedProductName,
        selectedOfficerName: _selectedOfficerName,
        dateMode: _dateMode,
        asOfDate: _asOfDate,
        startDate: _startDate,
        endDate: _endDate,
        cachedMeta: _cachedMeta,
        parityFuture: _parityFuture,
        workflowStatusFuture: _workflowStatusFuture,
        isWorkflowSubmitting: _isWorkflowSubmitting,
        onSectionChanged: _selectReportSection,
        onPeriodChanged: (year, month) {
          setState(() {
            _selectedExecYear = year;
            _selectedExecMonth = month;
          });
          _refreshCurrentTabData();
        },
        onProductChanged: (product) {
          setState(() => _selectedProductName = product);
          _refreshCurrentTabData();
        },
        onOfficerChanged: (officer) {
          setState(() => _selectedOfficerName = officer);
          _refreshCurrentTabData();
        },
        onDateFilterChanged: ({mode, asOf, start, end}) {
          setState(() {
            if (mode != null) _dateMode = mode;
            if (asOf != null) _asOfDate = asOf;
            if (start != null) _startDate = start;
            if (end != null) _endDate = end;
          });
          _refreshCurrentTabData();
        },
        onSubmitReport: (st) => _showBmSubmitDialog(st),
        onRefresh: _refreshCurrentTabData,
        statementsInspectorBuilder: _buildAuditedStatementsSubTabsPanel,
      );
    }

    return Container(
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: tokens.dangerBg,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: tokens.dangerBorder),
      ),
      child: Row(
        children: [
          Icon(Icons.gpp_bad, color: tokens.dangerDot, size: 24),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              'Access Denied: Your role does not have permission to access Financial Reports.',
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.bold,
                color: tokens.dangerText,
              ),
            ),
          ),
        ],
      ),
    );
  }

  void _selectReportSection(ReportSection section) {
    final int? subIdx = subTabIndexForSection(section);
    if (subIdx != null && _selectedExecSubTab != subIdx) {
      setState(() => _selectedExecSubTab = subIdx);
    }
    ref.read(activeReportSectionProvider.notifier).state = section;
  }

  // ---------------------------------------------------------------------------
  // Focused Statement Renderer (sub-tabs live in side menu / single section bar)
  // ---------------------------------------------------------------------------
  Widget _buildAuditedStatementsSubTabsPanel({
    bool showInternalSubTabBar = false,
  }) {
    final tokens = IcareSurfaceTokens.of(context);
    final int activeIdx =
        subTabIndexForSection(ref.watch(activeReportSectionProvider)) ??
            _selectedExecSubTab;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (showInternalSubTabBar) ...[
          Container(
            width: double.infinity,
            decoration: BoxDecoration(
              color: tokens.surfaceHover,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: tokens.borderSubtle),
            ),
            padding: const EdgeInsets.all(4),
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              physics: const BouncingScrollPhysics(),
              child: Row(
                children: [
                  _buildSubTabButton('A. Deposit Statement', 0,
                      icon: Icons.savings_outlined),
                  const SizedBox(width: 4),
                  _buildSubTabButton('B. Credit Statement', 1,
                      icon: Icons.credit_card_outlined),
                  const SizedBox(width: 4),
                  _buildSubTabButton('Receipts & Payments Account', 2,
                      icon: Icons.receipt_long_outlined),
                  const SizedBox(width: 4),
                  _buildSubTabButton('Annex-1 Sundry', 3,
                      icon: Icons.pie_chart_outline),
                  const SizedBox(width: 4),
                  _buildSubTabButton('Official Trial Balance', 4,
                      icon: Icons.balance_outlined),
                  const SizedBox(width: 4),
                  _buildSubTabButton('Credit Officers Summary', 5,
                      icon: Icons.people_alt_outlined),
                  const SizedBox(width: 4),
                  _buildSubTabButton('Bank & Treasury Reconciliation', 6,
                      icon: Icons.account_balance_outlined),
                ],
              ),
            ),
          ),
          const SizedBox(height: 14),
        ],
        if (activeIdx == 0)
          _buildDepositStatementView()
        else if (activeIdx == 1)
          _buildCreditStatementView()
        else if (activeIdx == 2)
          _buildReceiptsAndPaymentsView()
        else if (activeIdx == 3)
          _buildAnnex1View()
        else if (activeIdx == 4)
          _buildOfficialTrialBalanceView()
        else if (activeIdx == 5)
          FutureBuilder<MonthlyParityData>(
            future: _parityFuture,
            builder: (context, snapshot) {
              if (_parityFuture == null ||
                  snapshot.connectionState == ConnectionState.waiting ||
                  !snapshot.hasData) {
                if (snapshot.hasError) {
                  return _buildErrorCard(snapshot.error!,
                      onRetry: _refreshCurrentTabData);
                }
                return const IcareTableSkeleton(
                    rowCount: 6, hasFilterBar: false);
              }
              return _buildCoMonthlySummaryTable(snapshot.data!);
            },
          )
        else
          _buildBankReconciliationView(),
      ],
    );
  }

  Widget _buildSubTabButton(String label, int index, {IconData? icon}) {
    final tokens = IcareSurfaceTokens.of(context);
    final isSelected = _selectedExecSubTab == index;
    return InkWell(
      onTap: () {
        setState(() {
          _selectedExecSubTab = index;
        });
      },
      borderRadius: BorderRadius.circular(6),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: isSelected ? tokens.surface : Colors.transparent,
          borderRadius: BorderRadius.circular(6),
          boxShadow: isSelected
              ? [
                  BoxShadow(
                      color: Colors.black
                          .withValues(alpha: tokens.isDark ? 0.2 : 0.06),
                      blurRadius: 4,
                      offset: const Offset(0, 1))
                ]
              : null,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null) ...[
              Icon(
                icon,
                size: 14,
                color: isSelected ? tokens.brandPrimary : tokens.textMuted,
              ),
              const SizedBox(width: 6),
            ],
            Text(
              label,
              style: TextStyle(
                fontSize: 12,
                fontWeight: isSelected ? FontWeight.w700 : FontWeight.w500,
                color: isSelected ? tokens.textPrimary : tokens.textMuted,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildProgramFilterChips(List<String> options, String selectedValue,
      ValueChanged<String> onSelected) {
    final tokens = IcareSurfaceTokens.of(context);
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      physics: const BouncingScrollPhysics(),
      child: Row(
        children: options.map((opt) {
          final isSelected = selectedValue == opt ||
              (selectedValue == 'All' && opt == 'All Programmes');
          return Padding(
            padding: const EdgeInsets.only(right: 8.0),
            child: ChoiceChip(
              label: Text(opt,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: isSelected ? FontWeight.w700 : FontWeight.w500,
                    color: isSelected ? Colors.white : tokens.textSecondary,
                  )),
              selected: isSelected,
              selectedColor: tokens.brandPrimaryDark,
              backgroundColor: tokens.surfaceHover,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(20),
                  side: BorderSide(
                      color: isSelected
                          ? tokens.brandPrimaryDark
                          : tokens.borderSubtle)),
              onSelected: (val) {
                if (val) {
                  onSelected(opt);
                }
              },
            ),
          );
        }).toList(),
      ),
    );
  }

  Widget _buildMobileDetailRow(String label, String value,
      {bool isPrimary = false}) {
    final tokens = IcareSurfaceTokens.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2.0),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Expanded(
            child: Text(
              label,
              style: TextStyle(
                fontSize: 12,
                color: isPrimary ? tokens.textPrimary : tokens.textMuted,
                fontWeight: isPrimary ? FontWeight.w700 : FontWeight.w500,
              ),
            ),
          ),
          Text(
            value,
            style: TextStyle(
              fontSize: isPrimary ? 13 : 12,
              fontWeight: isPrimary ? FontWeight.w800 : FontWeight.w600,
              color: isPrimary ? tokens.brandPrimary : tokens.textPrimary,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }

  String _cleanCoMetricLabel(String metric) {
    return metric
        .replaceAll('(PC1)', '')
        .replaceAll('(PB3)', '')
        .replaceAll('(PB4)', '')
        .replaceAll('(PB2/PB6)', '')
        .replaceAll('(Acct 1050)', '')
        .replaceAll('(Acct 4000)', '')
        .replaceAll('•', '')
        .trim();
  }

  Widget _buildCoMonthlySummaryTable(MonthlyParityData data) {
    final tokens = IcareSurfaceTokens.of(context);
    final officers = data.officers;

    return LayoutBuilder(
      builder: (context, constraints) {
        final isMobile = constraints.maxWidth < 600;

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (isMobile)
              Padding(
                padding: const EdgeInsets.only(bottom: 8.0),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text('Credit Officers Summary',
                        style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.bold,
                            color: tokens.textPrimary)),
                    IconButton(
                      tooltip: _showRawTableOnMobile
                          ? 'Switch to Cards'
                          : 'Switch to Table',
                      icon: Icon(
                          _showRawTableOnMobile
                              ? Icons.view_agenda_outlined
                              : Icons.table_chart_outlined,
                          color: tokens.brandPrimary),
                      onPressed: () {
                        setState(() {
                          _showRawTableOnMobile = !_showRawTableOnMobile;
                        });
                      },
                    ),
                  ],
                ),
              ),
            if (isMobile && !_showRawTableOnMobile) ...[
              // Mobile Cards per Officer
              ...officers.map((o) {
                double getMetric(String m, [String? fallback]) {
                  final row = data.rows.firstWhere(
                    (r) =>
                        r.metric == m ||
                        (fallback != null && r.metric == fallback) ||
                        r.metric.toLowerCase().contains(m.toLowerCase()),
                    orElse: () => MonthlyParityMetricRow(metric: m, values: {}),
                  );
                  return (row.values[o.name] as num? ?? 0.0).toDouble();
                }

                int getCount(String m) => (data.rows
                            .firstWhere((r) => r.metric == m,
                                orElse: () => MonthlyParityMetricRow(
                                    metric: m, values: {}))
                            .values[o.name] as num? ??
                        0)
                    .toInt();

                final disb = getMetric('Sales (Credit) / Principal Disbursed');
                final col = getMetric('Installment Collection (Repayments)');
                final closeCredit = getMetric('Closing Credit Balance');
                final sDep = getMetric('Savings Deposit (Month)');
                final sWth = getMetric('Savings Withdrawal (Month)');
                final sClose = getMetric('Savings Closing Balance');
                final bd = getMetric('Transit Bank Deposits Remitted',
                    'Bank Deposits Remitted (Acct 1050)');

                final trans = getMetric(
                    'Field Transport & Travel', 'Field Transport (PC1)');
                final stat =
                    getMetric('Printing & Stationery', 'Stationery (PB3)');
                final ent = getMetric(
                    'Entertainment & Refreshment', 'Entertainment (PB4)');
                final util = getMetric(
                    'Utilities & Communication', 'Utilities & Phone (PB2/PB6)');
                final totOpEx = getMetric('Total Operating Expenses (OpEx)',
                    'Office Expenses (Acct 4000)');

                final actLoans = getCount('Active Loans Count');
                final actSavers = getCount('Active Savers Count');

                return Container(
                  margin: const EdgeInsets.only(bottom: 12),
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: tokens.surface,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: tokens.borderSubtle),
                    boxShadow: [
                      BoxShadow(
                          color: Colors.black
                              .withValues(alpha: tokens.isDark ? 0.16 : 0.025),
                          blurRadius: 4,
                          offset: const Offset(0, 1))
                    ],
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Expanded(
                            child: Text(
                              o.name,
                              style: TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w800,
                                  color: tokens.brandPrimary),
                            ),
                          ),
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 8, vertical: 3),
                            decoration: BoxDecoration(
                                color: tokens.surfaceHover,
                                borderRadius: BorderRadius.circular(12)),
                            child: Text(o.username ?? 'Credit Officer',
                                style: TextStyle(
                                    fontSize: 10,
                                    fontWeight: FontWeight.bold,
                                    color: tokens.textSecondary)),
                          ),
                        ],
                      ),
                      const Divider(height: 16),
                      _buildMobileDetailRow(
                          'Transit Bank Deposits Remitted', _formatNgn(bd),
                          isPrimary: true),
                      const SizedBox(height: 6),
                      _buildMobileDetailRow('Active Portfolio',
                          '$actLoans loans | ${_formatNgn(closeCredit)}'),
                      _buildMobileDetailRow(
                          'Month Collections', _formatNgn(col)),
                      _buildMobileDetailRow(
                          'Month Disbursements', _formatNgn(disb)),
                      const Divider(height: 16),
                      _buildMobileDetailRow('Active Savers',
                          '$actSavers savers | ${_formatNgn(sClose)}'),
                      _buildMobileDetailRow('Month Savings (In / Out)',
                          '${_formatNgn(sDep)} / ${_formatNgn(sWth)}'),
                      const Divider(height: 16),
                      Text('Analysed Operational Expenses (OpEx):',
                          style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.bold,
                              color: tokens.textMuted)),
                      const SizedBox(height: 4),
                      _buildMobileDetailRow(
                          'Field Transport & Travel', _formatNgn(trans)),
                      _buildMobileDetailRow(
                          'Printing & Stationery', _formatNgn(stat)),
                      _buildMobileDetailRow(
                          'Entertainment & Refreshment', _formatNgn(ent)),
                      _buildMobileDetailRow(
                          'Utilities & Communication', _formatNgn(util)),
                      _buildMobileDetailRow(
                          'Total Analysed OpEx Disbursed', _formatNgn(totOpEx),
                          isPrimary: true),
                    ],
                  ),
                );
              }),
            ] else ...[
              _buildContainedTable(
                hint: 'Swipe horizontally to view all credit officers',
                child: DataTable(
                  headingRowColor:
                      MaterialStateProperty.all(tokens.surfaceSubtle),
                  headingTextStyle: TextStyle(
                      fontWeight: FontWeight.w700,
                      color: tokens.textPrimary,
                      fontSize: 12),
                  dataTextStyle:
                      TextStyle(fontSize: 12, color: tokens.textSecondary),
                  columnSpacing: 20,
                  columns: [
                    const DataColumn(label: Text('Financial Metric')),
                    ...officers.map(
                        (o) => DataColumn(numeric: true, label: Text(o.name))),
                    DataColumn(
                        numeric: true,
                        label: Text(data.totalColName,
                            style: TextStyle(
                                fontWeight: FontWeight.w800,
                                color: tokens.textPrimary))),
                  ],
                  rows: data.rows.map((r) {
                    final isCount = r.metric.contains('Count');
                    final isHighlight = r.metric.contains('Total') ||
                        r.metric.contains('Expenses') ||
                        r.metric.contains('Bank');
                    return DataRow(
                      cells: [
                        DataCell(Text(_cleanCoMetricLabel(r.metric),
                            style: TextStyle(
                                fontWeight: isHighlight
                                    ? FontWeight.w700
                                    : FontWeight.w600,
                                color: isHighlight
                                    ? tokens.brandPrimary
                                    : tokens.textSecondary))),
                        ...officers.map((o) {
                          final val = r.values[o.name];
                          String disp;
                          if (val == null) {
                            disp = '-';
                          } else if (isCount) {
                            disp = '${(val as num).toInt()}';
                          } else {
                            disp = _formatNgn((val as num).toDouble());
                          }
                          return DataCell(Text(disp));
                        }),
                        DataCell(
                          Builder(builder: (_) {
                            final val = r.values[data.totalColName];
                            String disp;
                            if (val == null) {
                              disp = '-';
                            } else if (isCount) {
                              disp = '${(val as num).toInt()}';
                            } else {
                              disp = _formatNgn((val as num).toDouble());
                            }
                            return Text(disp,
                                style: TextStyle(
                                    fontWeight: FontWeight.w800,
                                    color: tokens.textPrimary));
                          }),
                        ),
                      ],
                    );
                  }).toList(),
                ),
              ),
            ],
          ],
        );
      },
    );
  }

  Widget _buildDepositStatementView() {
    final tokens = IcareSurfaceTokens.of(context);
    return FutureBuilder<MonthlyExecutiveStatementsData>(
      future: _statementsFuture,
      builder: (context, snapshot) {
        if (_statementsFuture == null ||
            snapshot.connectionState == ConnectionState.waiting ||
            !snapshot.hasData) {
          if (snapshot.hasError) {
            return _buildErrorCard(snapshot.error!,
                onRetry: _refreshCurrentTabData);
          }
          return const IcareTableSkeleton(rowCount: 6, hasFilterBar: false);
        }
        final data = snapshot.data!;
        final ds = data.depositStatement;
        if (ds == null || ds.rows.isEmpty) {
          return Center(
              child: Padding(
            padding: const EdgeInsets.all(32.0),
            child: Text(
                'No Deposit Statement records available for this period.',
                style: TextStyle(color: tokens.textMuted)),
          ));
        }

        final totRow = ds.rows.firstWhere((r) => r.programme == 'Total',
            orElse: () => ds.rows.last);
        final isAllPrograms = _selectedDepositProgramFilter == 'All' ||
            _selectedDepositProgramFilter == 'All Programmes';
        final activeKpiRow = isAllPrograms
            ? totRow
            : ds.rows.firstWhere(
                (r) =>
                    r.programme.toLowerCase() ==
                    _selectedDepositProgramFilter.toLowerCase(),
                orElse: () => totRow,
              );

        return LayoutBuilder(
          builder: (context, constraints) {
            final isMobile = constraints.maxWidth < 600;
            final cardW = isMobile
                ? (constraints.maxWidth - 8) / 2
                : (constraints.maxWidth - 24) / 4;

            final filteredRows = isAllPrograms
                ? ds.rows
                : ds.rows
                    .where((r) =>
                        r.programme.toLowerCase() ==
                            _selectedDepositProgramFilter.toLowerCase() ||
                        r.programme == 'Total')
                    .toList();

            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Top KPI Summary cards (dynamically reflects selected programme filter)
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    _buildMetricCard(
                        isAllPrograms
                            ? 'Active Savers'
                            : '$_selectedDepositProgramFilter Savers',
                        '${activeKpiRow.balanceNo} Savers',
                        width: cardW),
                    _buildMetricCard(
                        isAllPrograms
                            ? 'Deposit Balance'
                            : '$_selectedDepositProgramFilter Balance',
                        _formatNgn(activeKpiRow.balanceAmount),
                        width: cardW),
                    _buildMetricCard(
                        isAllPrograms
                            ? 'Month Deposits'
                            : '$_selectedDepositProgramFilter Deposits',
                        _formatNgn(activeKpiRow.depositCurr),
                        width: cardW),
                    _buildMetricCard(
                        isAllPrograms
                            ? 'Month Payouts'
                            : '$_selectedDepositProgramFilter Payouts',
                        _formatNgn(activeKpiRow.withdrawalCurrAmount +
                            activeKpiRow.returnCurrAmount),
                        width: cardW),
                  ],
                ),
                const SizedBox(height: 16),

                // Program Filter Chips & View Mode Toggle
                Row(
                  children: [
                    Expanded(
                      child: _buildProgramFilterChips(
                        ['All Programmes', 'Monthly', 'Weekly', 'Daily'],
                        _selectedDepositProgramFilter,
                        (val) {
                          setState(() {
                            _selectedDepositProgramFilter =
                                val == 'All Programmes' ? 'All' : val;
                          });
                        },
                      ),
                    ),
                    if (isMobile)
                      IconButton(
                        tooltip: _showRawTableOnMobile
                            ? 'Switch to Cards'
                            : 'Switch to Table',
                        icon: Icon(
                            _showRawTableOnMobile
                                ? Icons.view_agenda_outlined
                                : Icons.table_chart_outlined,
                            color: tokens.brandPrimary),
                        onPressed: () {
                          setState(() {
                            _showRawTableOnMobile = !_showRawTableOnMobile;
                          });
                        },
                      ),
                  ],
                ),
                const SizedBox(height: 12),

                if (isMobile && !_showRawTableOnMobile) ...[
                  ...filteredRows.map((r) {
                    final isTot = r.programme == 'Total';
                    return Container(
                      margin: const EdgeInsets.only(bottom: 8),
                      decoration: BoxDecoration(
                        color: isTot ? tokens.successBg : tokens.surface,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                            color: isTot
                                ? tokens.successBorder
                                : tokens.borderSubtle),
                      ),
                      child: Material(
                        color: Colors.transparent,
                        child: Theme(
                          data: Theme.of(context)
                              .copyWith(dividerColor: Colors.transparent),
                          child: ExpansionTile(
                            initiallyExpanded:
                                isTot || filteredRows.length == 1,
                            tilePadding: const EdgeInsets.symmetric(
                                horizontal: 12, vertical: 0),
                            childrenPadding:
                                const EdgeInsets.fromLTRB(12, 0, 12, 12),
                            title: Text(
                              isTot
                                  ? 'Consolidated Total'
                                  : '${r.programme} Programme',
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w800,
                                color: isTot
                                    ? tokens.successText
                                    : tokens.brandPrimary,
                              ),
                            ),
                            trailing: Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 8, vertical: 2),
                              decoration: BoxDecoration(
                                color: isTot
                                    ? tokens.successBg
                                    : tokens.surfaceHover,
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: Text(
                                '${r.balanceNo} Savers',
                                style: TextStyle(
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.bold,
                                  color: isTot
                                      ? tokens.successText
                                      : tokens.textSecondary,
                                ),
                              ),
                            ),
                            children: [
                              const Divider(height: 10),
                              _buildMobileDetailRow('Net Savings Balance',
                                  _formatNgn(r.balanceAmount),
                                  isPrimary: true),
                              const SizedBox(height: 4),
                              _buildMobileDetailRow('Month Deposits Received',
                                  _formatNgn(r.depositCurr)),
                              _buildMobileDetailRow(
                                  'Cumulative Deposits (B/F + Month)',
                                  _formatNgn(r.depositTotal)),
                              const Divider(height: 10),
                              _buildMobileDetailRow(
                                  'Normal Withdrawals (Partial)',
                                  '${r.withdrawalCurrNo} savers (${_formatNgn(r.withdrawalCurrAmount)})'),
                              _buildMobileDetailRow(
                                  'Deposit Returns (Zero-Balance)',
                                  '${r.returnCurrNo} savers (${_formatNgn(r.returnCurrAmount)})'),
                              _buildMobileDetailRow(
                                  'Cumulative Payouts',
                                  _formatNgn(r.withdrawalTotalAmount +
                                      r.returnTotalAmount)),
                              const Divider(height: 10),
                              _buildMobileDetailRow(
                                  'Members Registered (B/F + Added)',
                                  '${r.memberPrev} + ${r.memberCurr} = ${r.memberTotal} members'),
                            ],
                          ),
                        ),
                      ),
                    );
                  }),
                ] else ...[
                  _buildContainedTable(
                    hint:
                        'Swipe horizontally to view all deposit columns across programmes',
                    child: DataTable(
                      headingRowColor:
                          MaterialStateProperty.all(tokens.surfaceSubtle),
                      headingTextStyle: TextStyle(
                          fontWeight: FontWeight.w700,
                          color: tokens.textPrimary,
                          fontSize: 11),
                      dataTextStyle:
                          TextStyle(fontSize: 11, color: tokens.textSecondary),
                      columnSpacing: 14,
                      columns: const [
                        DataColumn(label: Text('Programme')),
                        DataColumn(numeric: true, label: Text('Members\nB/F')),
                        DataColumn(numeric: true, label: Text('New\nMembers')),
                        DataColumn(
                            numeric: true, label: Text('Total\nMembers')),
                        DataColumn(
                            numeric: true, label: Text('Deposit\nB/F (₦)')),
                        DataColumn(
                            numeric: true, label: Text('Current\nDeposit (₦)')),
                        DataColumn(
                            numeric: true, label: Text('Total\nDeposit (₦)')),
                        DataColumn(
                            numeric: true,
                            label: Text('Withdrawals\nB/F (No, ₦)')),
                        DataColumn(
                            numeric: true,
                            label: Text('Current\nWithdrawals (No, ₦)')),
                        DataColumn(
                            numeric: true,
                            label: Text('Total\nWithdrawals (No, ₦)')),
                        DataColumn(
                            numeric: true,
                            label: Text('Cancellations\nB/F (No, ₦)')),
                        DataColumn(
                            numeric: true,
                            label: Text('Current\nCancellations (No, ₦)')),
                        DataColumn(
                            numeric: true,
                            label: Text('Total\nCancellations (No, ₦)')),
                        DataColumn(
                            numeric: true, label: Text('Active\nSavers')),
                        DataColumn(
                            numeric: true,
                            label: Text('Net Deposit\nBalance (₦)')),
                      ],
                      rows: filteredRows.map((r) {
                        final isTot = r.programme == 'Total';
                        final boldStyle = isTot
                            ? TextStyle(
                                fontWeight: FontWeight.w800,
                                color: tokens.textPrimary,
                                fontSize: 11)
                            : TextStyle(
                                fontSize: 11, color: tokens.textSecondary);
                        return DataRow(
                          color: isTot
                              ? MaterialStateProperty.all(tokens.surfaceHover)
                              : null,
                          cells: [
                            DataCell(Text(r.programme,
                                style: isTot
                                    ? TextStyle(
                                        fontWeight: FontWeight.w800,
                                        color: tokens.brandPrimary)
                                    : TextStyle(
                                        fontWeight: FontWeight.w600,
                                        color: tokens.textPrimary))),
                            DataCell(Text('${r.memberPrev}', style: boldStyle)),
                            DataCell(Text('${r.memberCurr}', style: boldStyle)),
                            DataCell(
                                Text('${r.memberTotal}', style: boldStyle)),
                            DataCell(Text(_formatNgn(r.depositPrev),
                                style: boldStyle)),
                            DataCell(Text(_formatNgn(r.depositCurr),
                                style: boldStyle)),
                            DataCell(Text(_formatNgn(r.depositTotal),
                                style: boldStyle)),
                            DataCell(Text(
                                '${r.withdrawalPrevNo} (${_formatNgn(r.withdrawalPrevAmount)})',
                                style: boldStyle)),
                            DataCell(Text(
                                '${r.withdrawalCurrNo} (${_formatNgn(r.withdrawalCurrAmount)})',
                                style: boldStyle)),
                            DataCell(Text(
                                '${r.withdrawalTotalNo} (${_formatNgn(r.withdrawalTotalAmount)})',
                                style: boldStyle)),
                            DataCell(Text(
                                '${r.returnPrevNo} (${_formatNgn(r.returnPrevAmount)})',
                                style: boldStyle)),
                            DataCell(Text(
                                '${r.returnCurrNo} (${_formatNgn(r.returnCurrAmount)})',
                                style: boldStyle)),
                            DataCell(Text(
                                '${r.returnTotalNo} (${_formatNgn(r.returnTotalAmount)})',
                                style: boldStyle)),
                            DataCell(Text('${r.balanceNo}',
                                style: isTot
                                    ? TextStyle(
                                        fontWeight: FontWeight.w800,
                                        color: tokens.brandPrimary)
                                    : TextStyle(
                                        fontWeight: FontWeight.w700,
                                        color: tokens.textPrimary))),
                            DataCell(Text(_formatNgn(r.balanceAmount),
                                style: isTot
                                    ? TextStyle(
                                        fontWeight: FontWeight.w800,
                                        color: tokens.brandPrimary)
                                    : TextStyle(
                                        fontWeight: FontWeight.w700,
                                        color: tokens.textPrimary))),
                          ],
                        );
                      }).toList(),
                    ),
                  ),
                ],
              ],
            );
          },
        );
      },
    );
  }

  String _cleanCreditItemLabel(String rawItem) {
    var s = rawItem.replaceAll('•', '').trim();
    s = s.replaceAll(
        RegExp(r'\s*\((₦\s*)?Col[^)]+\)', caseSensitive: false), '');
    s = s.replaceAll(RegExp(r'\s+'), ' ').trim();
    return s;
  }

  Widget _buildCreditSectionCard(
      List<CreditStatementRow> rows, String sectionTitle, IconData icon,
      {bool isHighlight = false}) {
    final tokens = IcareSurfaceTokens.of(context);
    final sectionRows = rows.where((r) {
      final s = r.section.toLowerCase();
      final target = sectionTitle.toLowerCase();
      if (target.contains('disbursed')) return s.contains('disbursed');
      if (target.contains('excess')) return s.contains('excess');
      if (target.contains('installment') || target.contains('repayment')) {
        return (s.contains('installment') || s.contains('collection')) &&
            !s.contains('full') &&
            !s.contains('excess');
      }
      if (target.contains('balance')) return s.contains('balance');
      if (target.contains('full')) return s.contains('full');
      return false;
    }).toList();

    if (sectionRows.isEmpty) return const SizedBox.shrink();

    double getRowVal(CreditStatementRow r) {
      if (_selectedCreditProgramFilter == 'Monthly')
        return r.monthly.toDouble();
      if (_selectedCreditProgramFilter == 'Weekly') return r.weekly.toDouble();
      if (_selectedCreditProgramFilter == 'Daily') return r.daily.toDouble();
      return r.total.toDouble();
    }

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: isHighlight ? tokens.successBg : tokens.surface,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
            color: isHighlight ? tokens.successBorder : tokens.borderSubtle),
      ),
      child: Material(
        color: Colors.transparent,
        child: Theme(
          data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
          child: ExpansionTile(
            initiallyExpanded: isHighlight ||
                sectionTitle.contains('Disbursed') ||
                sectionTitle.contains('Closing'),
            tilePadding:
                const EdgeInsets.symmetric(horizontal: 12, vertical: 0),
            childrenPadding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
            leading: Icon(icon,
                size: 16,
                color: isHighlight ? tokens.successText : tokens.brandPrimary),
            title: Text(
              sectionTitle,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w700,
                color: isHighlight ? tokens.successText : tokens.textPrimary,
              ),
            ),
            trailing: Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                  color: tokens.surfaceHover,
                  borderRadius: BorderRadius.circular(10)),
              child: Text(_selectedCreditProgramFilter,
                  style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.bold,
                      color: tokens.textSecondary)),
            ),
            children: [
              const Divider(height: 10),
              ...sectionRows.map((r) {
                final cleanItem = _cleanCreditItemLabel(r.item);
                final isCount = cleanItem.contains('Count');
                final val = getRowVal(r);
                final disp = isCount ? '${val.toInt()}' : _formatNgn(val);
                final isTot = cleanItem.contains('Total') ||
                    cleanItem.contains('Balance') ||
                    cleanItem.contains('Current');
                return _buildMobileDetailRow(cleanItem, disp, isPrimary: isTot);
              }),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildCreditStatementView() {
    final tokens = IcareSurfaceTokens.of(context);
    return FutureBuilder<MonthlyExecutiveStatementsData>(
      future: _statementsFuture,
      builder: (context, snapshot) {
        if (_statementsFuture == null ||
            snapshot.connectionState == ConnectionState.waiting ||
            !snapshot.hasData) {
          if (snapshot.hasError) {
            return _buildErrorCard(snapshot.error!,
                onRetry: _refreshCurrentTabData);
          }
          return const IcareTableSkeleton(rowCount: 6, hasFilterBar: false);
        }
        final data = snapshot.data!;
        final cs = data.creditStatement;
        if (cs == null || cs.rows.isEmpty) {
          return Center(
              child: Padding(
            padding: const EdgeInsets.all(32.0),
            child: Text(
                'No Credit Statement records available for this period.',
                style: TextStyle(color: tokens.textMuted)),
          ));
        }

        const emptyRow = CreditStatementRow(
            section: '', item: '', monthly: 0, weekly: 0, daily: 0, total: 0);

        final balCountRow = cs.rows.firstWhere(
          (r) => r.item.contains('Active Loans'),
          orElse: () => emptyRow,
        );
        final balAmtRow = cs.rows.firstWhere(
          (r) =>
              r.item.contains('Outstanding Credit') ||
              r.item.contains('Credit Balance'),
          orElse: () => emptyRow,
        );
        final instCurrRow = cs.rows.firstWhere(
          (r) =>
              r.item.contains('Current Month Installment') ||
              (r.item.contains('Current') && r.item.contains('Installment')),
          orElse: () => emptyRow,
        );
        final payoffRow = cs.rows.firstWhere(
          (r) =>
              r.item.contains('Current Full Repayment Count') ||
              (r.item.contains('Current') &&
                  r.item.contains('Full') &&
                  r.item.contains('Count')),
          orElse: () => emptyRow,
        );

        double getCardVal(CreditStatementRow r) {
          if (_selectedCreditProgramFilter == 'Monthly') return r.monthly;
          if (_selectedCreditProgramFilter == 'Weekly') return r.weekly;
          if (_selectedCreditProgramFilter == 'Daily') return r.daily;
          return r.total;
        }

        return LayoutBuilder(
          builder: (context, constraints) {
            final isMobile = constraints.maxWidth < 600;
            final cardW = isMobile
                ? (constraints.maxWidth - 8) / 2
                : (constraints.maxWidth - 24) / 4;

            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Top KPI Summary cards
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    _buildMetricCard('Active Loans',
                        '${getCardVal(balCountRow).toInt()} Loans',
                        width: cardW),
                    _buildMetricCard(
                        'Active Credit', _formatNgn(getCardVal(balAmtRow)),
                        width: cardW),
                    _buildMetricCard('Month Collections',
                        _formatNgn(getCardVal(instCurrRow)),
                        width: cardW),
                    _buildMetricCard('Month Full Payoffs',
                        '${getCardVal(payoffRow).toInt()} Settled',
                        width: cardW),
                  ],
                ),
                const SizedBox(height: 16),

                // Program Filter Chips & View Mode Toggle
                Row(
                  children: [
                    Expanded(
                      child: _buildProgramFilterChips(
                        ['Consolidated Total', 'Monthly', 'Weekly', 'Daily'],
                        _selectedCreditProgramFilter,
                        (val) {
                          setState(() {
                            _selectedCreditProgramFilter = val;
                          });
                        },
                      ),
                    ),
                    if (isMobile)
                      IconButton(
                        tooltip: _showRawTableOnMobile
                            ? 'Switch to Cards'
                            : 'Switch to Table',
                        icon: Icon(
                            _showRawTableOnMobile
                                ? Icons.view_agenda_outlined
                                : Icons.table_chart_outlined,
                            color: tokens.brandPrimary),
                        onPressed: () {
                          setState(() {
                            _showRawTableOnMobile = !_showRawTableOnMobile;
                          });
                        },
                      ),
                  ],
                ),
                const SizedBox(height: 12),

                if (isMobile && !_showRawTableOnMobile) ...[
                  // Mobile Cards grouped by Section
                  _buildCreditSectionCard(cs.rows, '1. Disbursed Principal',
                      Icons.payments_outlined),
                  _buildCreditSectionCard(cs.rows, '2. Excess Collections',
                      Icons.trending_up_outlined),
                  _buildCreditSectionCard(cs.rows, '3. Installment Repayments',
                      Icons.event_repeat_outlined),
                  _buildCreditSectionCard(cs.rows, '4. Balance (Portfolio)',
                      Icons.account_balance_wallet_outlined,
                      isHighlight: true),
                  _buildCreditSectionCard(
                      cs.rows,
                      '5. Full Repayment (Settled Loans)',
                      Icons.task_alt_outlined),
                ] else ...[
                  // Desktop / Table View
                  _buildContainedTable(
                    hint:
                        'Swipe horizontally to view credit metrics across Monthly, Weekly, Daily programmes',
                    child: DataTable(
                      headingRowColor:
                          MaterialStateProperty.all(tokens.surfaceSubtle),
                      headingTextStyle: TextStyle(
                          fontWeight: FontWeight.w700,
                          color: tokens.textPrimary,
                          fontSize: 11),
                      dataTextStyle:
                          TextStyle(fontSize: 11, color: tokens.textSecondary),
                      columnSpacing: 16,
                      columns: [
                        const DataColumn(label: Text('Category')),
                        const DataColumn(label: Text('Reporting Metric')),
                        DataColumn(
                          numeric: true,
                          label: Text(
                            'Monthly',
                            style: TextStyle(
                              color: _selectedCreditProgramFilter == 'Monthly'
                                  ? tokens.brandPrimary
                                  : null,
                              fontWeight:
                                  _selectedCreditProgramFilter == 'Monthly'
                                      ? FontWeight.w800
                                      : null,
                            ),
                          ),
                        ),
                        DataColumn(
                          numeric: true,
                          label: Text(
                            'Weekly',
                            style: TextStyle(
                              color: _selectedCreditProgramFilter == 'Weekly'
                                  ? tokens.brandPrimary
                                  : null,
                              fontWeight:
                                  _selectedCreditProgramFilter == 'Weekly'
                                      ? FontWeight.w800
                                      : null,
                            ),
                          ),
                        ),
                        DataColumn(
                          numeric: true,
                          label: Text(
                            'Daily',
                            style: TextStyle(
                              color: _selectedCreditProgramFilter == 'Daily'
                                  ? tokens.brandPrimary
                                  : null,
                              fontWeight:
                                  _selectedCreditProgramFilter == 'Daily'
                                      ? FontWeight.w800
                                      : null,
                            ),
                          ),
                        ),
                        DataColumn(
                          numeric: true,
                          label: Text(
                            'Consolidated\nTotal',
                            style: TextStyle(
                              color: _selectedCreditProgramFilter ==
                                      'Consolidated Total'
                                  ? tokens.brandPrimary
                                  : null,
                              fontWeight: _selectedCreditProgramFilter ==
                                      'Consolidated Total'
                                  ? FontWeight.w800
                                  : null,
                            ),
                          ),
                        ),
                      ],
                      rows: cs.rows
                          .where((r) =>
                              !r.section.toLowerCase().contains('overdue') &&
                              (!r.item.toLowerCase().contains('overdue') ||
                                  r.item.toLowerCase().contains('recovered')))
                          .map((r) {
                        final cleanItem = _cleanCreditItemLabel(r.item);
                        final isCount = cleanItem.contains('Count');
                        final isHighlight = cleanItem.contains('Total') ||
                            cleanItem.contains('Balance') ||
                            cleanItem.contains('Active');
                        final rowColor =
                            isHighlight ? tokens.surfaceSubtle : null;
                        final textStyle = isHighlight
                            ? TextStyle(
                                fontWeight: FontWeight.w700,
                                fontSize: 11,
                                color: tokens.textPrimary)
                            : TextStyle(
                                fontSize: 11, color: tokens.textSecondary);
                        final totStyle = isHighlight
                            ? TextStyle(
                                fontWeight: FontWeight.w800,
                                color: tokens.brandPrimary,
                                fontSize: 11)
                            : TextStyle(
                                fontWeight: FontWeight.w600,
                                fontSize: 11,
                                color: tokens.textPrimary);

                        final isMonthlySel =
                            _selectedCreditProgramFilter == 'Monthly';
                        final isWeeklySel =
                            _selectedCreditProgramFilter == 'Weekly';
                        final isDailySel =
                            _selectedCreditProgramFilter == 'Daily';
                        final isTotalSel = _selectedCreditProgramFilter ==
                            'Consolidated Total';

                        TextStyle colStyle(bool isSelected, TextStyle base) {
                          if (isSelected) {
                            return base.copyWith(
                              fontWeight: FontWeight.w800,
                              color: tokens.brandPrimary,
                            );
                          }
                          return base;
                        }

                        String formatVal(double v) => isCount
                            ? '${v.toInt()}'
                            : (v > 0 ? _formatNgn(v) : '-');

                        var sectionName = r.section;
                        if (sectionName.startsWith('5. Balance'))
                          sectionName = '4. Balance (Portfolio)';
                        if (sectionName.startsWith('6. Full Repayment'))
                          sectionName = '5. Full Repayment (Settled Loans)';

                        return DataRow(
                          color: rowColor != null
                              ? MaterialStateProperty.all(rowColor)
                              : null,
                          cells: [
                            DataCell(Text(sectionName,
                                style: TextStyle(
                                    fontWeight: FontWeight.w600,
                                    color: tokens.brandPrimary,
                                    fontSize: 11))),
                            DataCell(Text(cleanItem, style: textStyle)),
                            DataCell(Text(formatVal(r.monthly),
                                style: colStyle(isMonthlySel, textStyle))),
                            DataCell(Text(formatVal(r.weekly),
                                style: colStyle(isWeeklySel, textStyle))),
                            DataCell(Text(formatVal(r.daily),
                                style: colStyle(isDailySel, textStyle))),
                            DataCell(Text(formatVal(r.total),
                                style: colStyle(isTotalSel, totStyle))),
                          ],
                        );
                      }).toList(),
                    ),
                  ),
                ],
              ],
            );
          },
        );
      },
    );
  }

  Widget _buildAnnex1View() {
    final tokens = IcareSurfaceTokens.of(context);
    return FutureBuilder<Annex1ReportData>(
      future: _annex1Future,
      builder: (context, snapshot) {
        if (_annex1Future == null ||
            snapshot.connectionState == ConnectionState.waiting ||
            !snapshot.hasData) {
          if (snapshot.hasError) {
            return _buildErrorCard(snapshot.error!,
                onRetry: _refreshCurrentTabData);
          }
          return const IcareTableSkeleton(rowCount: 6, hasFilterBar: false);
        }
        final data = snapshot.data!;

        return LayoutBuilder(
          builder: (context, constraints) {
            final isMobile = constraints.maxWidth < 600;
            final cardW = isMobile
                ? (constraints.maxWidth - 8) / 2
                : (constraints.maxWidth - 16) / 3;

            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Top KPI Summary cards
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    _buildMetricCard(
                        'Sundry Receipts', _formatNgn(data.totalSundryReceipts),
                        width: cardW),
                    _buildMetricCard('OpEx Paid (Annex-1)',
                        _formatNgn(data.totalSundryPayments),
                        width: cardW),
                    _buildMetricCard('Branch & Period',
                        '${data.branchName} (${data.monthLabel})',
                        width: isMobile ? constraints.maxWidth : cardW),
                  ],
                ),
                const SizedBox(height: 16),

                // Section A: Sundry Receipts
                Container(
                  margin: const EdgeInsets.only(bottom: 16),
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: tokens.surface,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: tokens.borderSubtle),
                    boxShadow: [
                      BoxShadow(
                          color: Colors.black
                              .withValues(alpha: tokens.isDark ? 0.16 : 0.025),
                          blurRadius: 4,
                          offset: const Offset(0, 1))
                    ],
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Expanded(
                            child: Row(
                              children: [
                                Icon(Icons.arrow_downward,
                                    color: tokens.successText, size: 18),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    'Section A: Sundry Inflows / Auxiliary Receipts',
                                    style: TextStyle(
                                        fontSize: 13,
                                        fontWeight: FontWeight.w700,
                                        color: tokens.textPrimary),
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            _formatNgn(data.totalSundryReceipts),
                            style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w800,
                                color: tokens.successText,
                                fontFeatures: const [
                                  FontFeature.tabularFigures()
                                ]),
                          ),
                        ],
                      ),
                      const Divider(height: 20),
                      if (data.sundryReceiptsGroups.isNotEmpty)
                        ...data.sundryReceiptsGroups.map((rg) => Padding(
                              padding: const EdgeInsets.only(bottom: 10),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      Expanded(
                                        child: Text(
                                          '${rg.categoryCode} - ${rg.categoryName}',
                                          style: TextStyle(
                                              fontSize: 12.5,
                                              fontWeight: FontWeight.w700,
                                              color: tokens.textPrimary),
                                        ),
                                      ),
                                      Text(
                                        _formatNgn(rg.subtotal),
                                        style: TextStyle(
                                            fontSize: 12,
                                            fontWeight: FontWeight.w700,
                                            color: tokens.successText,
                                            fontFeatures: const [FontFeature.tabularFigures()]),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 3),
                                  ...rg.items.map((r) => Padding(
                                        padding: const EdgeInsets.symmetric(vertical: 3.0),
                                        child: Row(
                                          children: [
                                            Icon(Icons.subdirectory_arrow_right,
                                                size: 14, color: tokens.textMuted),
                                            const SizedBox(width: 8),
                                            Expanded(
                                                child: Text(r.name,
                                                    style: TextStyle(
                                                        fontSize: 12,
                                                        fontWeight: FontWeight.w500,
                                                        color: tokens.textSecondary))),
                                            Text(_formatNgn(r.amount),
                                                style: TextStyle(
                                                    fontSize: 12,
                                                    fontWeight: FontWeight.w700,
                                                    color: tokens.textPrimary,
                                                    fontFeatures: const [
                                                      FontFeature.tabularFigures()
                                                    ])),
                                          ],
                                        ),
                                      )),
                                ],
                              ),
                            ))
                      else
                        ...data.sundryReceipts.map((r) => Padding(
                              padding: const EdgeInsets.symmetric(vertical: 4.0),
                              child: Row(
                                children: [
                                  Icon(Icons.subdirectory_arrow_right,
                                      size: 14, color: tokens.textMuted),
                                  const SizedBox(width: 8),
                                  Expanded(
                                      child: Text(r.name,
                                          style: TextStyle(
                                              fontSize: 12,
                                              fontWeight: FontWeight.w500,
                                              color: tokens.textSecondary))),
                                  Text(_formatNgn(r.amount),
                                      style: TextStyle(
                                          fontSize: 12,
                                          fontWeight: FontWeight.w700,
                                          color: tokens.textPrimary,
                                          fontFeatures: const [
                                            FontFeature.tabularFigures()
                                          ])),
                                ],
                              ),
                            )),
                    ],
                  ),
                ),

                // Section B: Sundry Payments / Operating Expenses Groups
                ...data.sundryPaymentsGroups.map((g) {
                  return Container(
                    margin: const EdgeInsets.only(bottom: 12),
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: tokens.surface,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: tokens.borderSubtle),
                      boxShadow: [
                        BoxShadow(
                            color: Colors.black.withValues(
                                alpha: tokens.isDark ? 0.16 : 0.025),
                            blurRadius: 4,
                            offset: const Offset(0, 1))
                      ],
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Expanded(
                              child: Row(
                                children: [
                                  Icon(Icons.folder_open_outlined,
                                      size: 16, color: tokens.infoText),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      g.categoryName,
                                      style: TextStyle(
                                          fontSize: 13,
                                          fontWeight: FontWeight.w700,
                                          color: tokens.textPrimary),
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 8),
                            Text(
                              _formatNgn(g.subtotal),
                              style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w800,
                                  color: tokens.infoText,
                                  fontFeatures: const [
                                    FontFeature.tabularFigures()
                                  ]),
                            ),
                          ],
                        ),
                        const Divider(height: 16),
                        ...g.items.map((item) => Padding(
                              padding:
                                  const EdgeInsets.symmetric(vertical: 3.0),
                              child: Row(
                                children: [
                                  Icon(Icons.remove,
                                      size: 12, color: tokens.textLight),
                                  const SizedBox(width: 8),
                                  Expanded(
                                      child: Text(item.name,
                                          style: TextStyle(
                                              fontSize: 12,
                                              color: tokens.textSecondary))),
                                  Text(_formatNgn(item.amount),
                                      style: TextStyle(
                                          fontSize: 12,
                                          fontWeight: FontWeight.w600,
                                          color: tokens.textPrimary,
                                          fontFeatures: const [
                                            FontFeature.tabularFigures()
                                          ])),
                                ],
                              ),
                            )),
                      ],
                    ),
                  );
                }),
              ],
            );
          },
        );
      },
    );
  }

  String _cleanTbItemName(String item) {
    final cleaned = item
        .replaceAll(
            RegExp(r'\s*\((?:Account|Acct)\s*\d+\)', caseSensitive: false), '')
        .replaceAll(RegExp(r'\s*Account\s*\d+', caseSensitive: false), '')
        .replaceAll(RegExp(r'\s*\(\d{4}\)'), '')
        .replaceAll(
            RegExp(r'\s*\((?:PC|PB|RA)\d+(?:/(?:PC|PB|RA)\d+)?\)',
                caseSensitive: false),
            '')
        .trim();
    if (cleaned.toLowerCase() == 'cash in hand') {
      return 'Vault Cash';
    }
    return cleaned;
  }

  IconData _getSectionIcon(String section) {
    final s = section.toUpperCase();
    if (s.contains('ASSET')) return Icons.account_balance;
    if (s.contains('LIABILIT')) return Icons.receipt_long;
    if (s.contains('CAPITAL') || s.contains('RESERVE'))
      return Icons.corporate_fare;
    if (s.contains('INCOME')) return Icons.arrow_downward;
    if (s.contains('EXPENSE')) return Icons.arrow_upward;
    return Icons.folder_outlined;
  }

  Widget _buildOfficialTrialBalanceView() {
    final tokens = IcareSurfaceTokens.of(context);
    return FutureBuilder<MonthlyExecutiveStatementsData>(
      future: _statementsFuture,
      builder: (context, snapshot) {
        if (_statementsFuture == null ||
            snapshot.connectionState == ConnectionState.waiting ||
            !snapshot.hasData) {
          if (snapshot.hasError) {
            return _buildErrorCard(snapshot.error!,
                onRetry: _refreshCurrentTabData);
          }
          return const IcareTableSkeleton(rowCount: 8, hasFilterBar: false);
        }
        final data = snapshot.data!;
        final tb = data.trialBalance;

        // Group rows by section
        final Map<String, List<OfficialTrialBalanceRow>> groupedRows = {};
        for (final row in tb.rows) {
          groupedRows.putIfAbsent(row.section, () => []).add(row);
        }

        final sectionNames = ['All Sections', ...groupedRows.keys];
        final activeSections = (_selectedTbSectionFilter == 'All' ||
                _selectedTbSectionFilter == 'All Sections')
            ? groupedRows
            : {
                if (groupedRows.containsKey(_selectedTbSectionFilter))
                  _selectedTbSectionFilter:
                      groupedRows[_selectedTbSectionFilter]!
              };

        return LayoutBuilder(
          builder: (context, constraints) {
            final isMobile = constraints.maxWidth < 600;
            final isExpanded = constraints.maxWidth >= 1024;
            final cardW = isMobile
                ? (constraints.maxWidth - 8) / 2
                : (constraints.maxWidth - 24) / 4;

            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Top Executive KPI Strip
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    _buildMetricCard(
                      'Total Debits',
                      _formatNgn(tb.totalDebits),
                      subtitle: 'Assets & Operating Expenses',
                      width: cardW,
                    ),
                    _buildMetricCard(
                      'Total Credits',
                      _formatNgn(tb.totalCredits),
                      subtitle: 'Liabilities, Equity & Income',
                      width: cardW,
                    ),
                    _buildMetricCard(
                      'Equality Status',
                      tb.isBalanced ? 'Balanced' : 'Unbalanced',
                      subtitle: tb.isBalanced
                          ? 'Zero Variance (₦0.00)'
                          : 'Diff: ${_formatNgn(tb.variance)}',
                      isAccent: tb.isBalanced,
                      width: cardW,
                    ),
                    _buildMetricCard(
                      'Ledger Accounts',
                      '${tb.rows.length} Accounts',
                      subtitle: '${groupedRows.keys.length} Categories',
                      width: cardW,
                    ),
                  ],
                ),
                const SizedBox(height: 16),

                // Filter Chips & Mobile View Toggle
                Row(
                  children: [
                    Expanded(
                      child: SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        physics: const BouncingScrollPhysics(),
                        child: Row(
                          children: sectionNames.map((sec) {
                            final isSel = _selectedTbSectionFilter == sec;
                            return Padding(
                              padding: const EdgeInsets.only(right: 6),
                              child: ChoiceChip(
                                label: Text(sec),
                                selected: isSel,
                                onSelected: (val) {
                                  if (val) {
                                    setState(
                                        () => _selectedTbSectionFilter = sec);
                                  }
                                },
                                selectedColor: tokens.brandPrimaryDark,
                                labelStyle: TextStyle(
                                  fontSize: 12,
                                  fontWeight:
                                      isSel ? FontWeight.w700 : FontWeight.w500,
                                  color: isSel
                                      ? Colors.white
                                      : tokens.textSecondary,
                                ),
                                backgroundColor: tokens.surfaceHover,
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(16),
                                  side: BorderSide(
                                    color: isSel
                                        ? tokens.brandPrimaryDark
                                        : tokens.borderSubtle,
                                  ),
                                ),
                              ),
                            );
                          }).toList(),
                        ),
                      ),
                    ),
                    if (isMobile)
                      IconButton(
                        tooltip: _showRawTableOnMobile
                            ? 'Switch to Cards'
                            : 'Switch to Table',
                        icon: Icon(
                          _showRawTableOnMobile
                              ? Icons.view_agenda_outlined
                              : Icons.table_chart_outlined,
                          color: tokens.brandPrimary,
                        ),
                        onPressed: () {
                          setState(() {
                            _showRawTableOnMobile = !_showRawTableOnMobile;
                          });
                        },
                      ),
                  ],
                ),
                const SizedBox(height: 14),

                if (isMobile && !_showRawTableOnMobile) ...[
                  // Mobile Cards grouped by Section
                  ...activeSections.entries.map((entry) {
                    final secName = entry.key;
                    final rows = entry.value;
                    final secDebits =
                        rows.fold<double>(0.0, (sum, r) => sum + r.debit);
                    final secCredits =
                        rows.fold<double>(0.0, (sum, r) => sum + r.credit);

                    return Container(
                      margin: const EdgeInsets.only(bottom: 12),
                      decoration: BoxDecoration(
                        color: tokens.surface,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: tokens.borderSubtle),
                        boxShadow: [
                          BoxShadow(
                              color: Colors.black.withValues(
                                  alpha: tokens.isDark ? 0.16 : 0.025),
                              blurRadius: 4,
                              offset: const Offset(0, 1))
                        ],
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          // Section Header
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 14, vertical: 10),
                            decoration: BoxDecoration(
                              color: tokens.surfaceSubtle,
                              borderRadius: const BorderRadius.vertical(
                                  top: Radius.circular(10)),
                              border: Border(
                                  bottom:
                                      BorderSide(color: tokens.borderSubtle)),
                            ),
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Expanded(
                                  child: Row(
                                    children: [
                                      Icon(_getSectionIcon(secName),
                                          size: 16, color: tokens.brandPrimary),
                                      const SizedBox(width: 8),
                                      Expanded(
                                        child: Text(
                                          secName,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                              fontSize: 13,
                                              fontWeight: FontWeight.w800,
                                              color: tokens.textPrimary),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Text(
                                  secDebits > 0
                                      ? _formatNgn(secDebits)
                                      : _formatNgn(secCredits),
                                  softWrap: false,
                                  maxLines: 1,
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w800,
                                    fontFeatures: const [
                                      FontFeature.tabularFigures()
                                    ],
                                    color: tokens.brandPrimary,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          // Section Items
                          ...rows.map((r) {
                            final cleanTitle = _cleanTbItemName(r.item);
                            final hasDebit = r.debit > 0;
                            final hasCredit = r.credit > 0;

                            return Padding(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 14, vertical: 9),
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.center,
                                children: [
                                  Expanded(
                                    child: Text(
                                      cleanTitle,
                                      style: TextStyle(
                                          fontSize: 12,
                                          fontWeight: FontWeight.w600,
                                          color: tokens.textPrimary),
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  if (hasDebit)
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 8, vertical: 3),
                                      decoration: BoxDecoration(
                                        color: tokens.successBg,
                                        borderRadius: BorderRadius.circular(4),
                                        border: Border.all(
                                            color: tokens.successBorder),
                                      ),
                                      child: Text(
                                        'Dr ${_formatNgn(r.debit)}',
                                        style: TextStyle(
                                          fontSize: 11,
                                          fontWeight: FontWeight.w700,
                                          color: tokens.successText,
                                          fontFeatures: const [
                                            FontFeature.tabularFigures()
                                          ],
                                        ),
                                      ),
                                    ),
                                  if (hasCredit)
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 8, vertical: 3),
                                      decoration: BoxDecoration(
                                        color: tokens.infoBg,
                                        borderRadius: BorderRadius.circular(4),
                                        border: Border.all(
                                            color: tokens.infoBorder),
                                      ),
                                      child: Text(
                                        'Cr ${_formatNgn(r.credit)}',
                                        style: TextStyle(
                                          fontSize: 11,
                                          fontWeight: FontWeight.w700,
                                          color: tokens.infoText,
                                          fontFeatures: const [
                                            FontFeature.tabularFigures()
                                          ],
                                        ),
                                      ),
                                    ),
                                  if (!hasDebit && !hasCredit)
                                    Text('-',
                                        style: TextStyle(
                                            fontSize: 12,
                                            color: tokens.textLight)),
                                ],
                              ),
                            );
                          }),
                        ],
                      ),
                    );
                  }),
                ] else ...[
                  // Desktop / Tablet Structured Material 3 Table
                  _buildContainedTable(
                    hint:
                        'Swipe horizontally to view full trial balance ledger accounts',
                    child: DataTable(
                      headingRowColor:
                          MaterialStateProperty.all(tokens.surfaceSubtle),
                      headingTextStyle: TextStyle(
                          fontWeight: FontWeight.w700,
                          color: tokens.textPrimary,
                          fontSize: 12),
                      dataTextStyle:
                          TextStyle(fontSize: 12, color: tokens.textSecondary),
                      columnSpacing: isExpanded ? 32 : 18,
                      columns: const [
                        DataColumn(label: Text('Section')),
                        DataColumn(label: Text('Account / Line Item')),
                        DataColumn(numeric: true, label: Text('Debit (₦)')),
                        DataColumn(numeric: true, label: Text('Credit (₦)')),
                      ],
                      rows: [
                        ...activeSections.entries.expand((entry) {
                          return entry.value.map((r) {
                            return DataRow(
                              cells: [
                                DataCell(
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 7, vertical: 2),
                                    decoration: BoxDecoration(
                                      color: tokens.surfaceHover,
                                      borderRadius: BorderRadius.circular(4),
                                    ),
                                    child: Text(
                                      r.section,
                                      style: TextStyle(
                                          fontSize: 10,
                                          fontWeight: FontWeight.w700,
                                          color: tokens.brandPrimary),
                                    ),
                                  ),
                                ),
                                DataCell(
                                  Text(
                                    _cleanTbItemName(r.item),
                                    style: TextStyle(
                                        fontWeight: FontWeight.w600,
                                        color: tokens.textPrimary),
                                  ),
                                ),
                                DataCell(
                                  Text(
                                    r.debit > 0 ? _formatNgn(r.debit) : '-',
                                    style: TextStyle(
                                      fontWeight: r.debit > 0
                                          ? FontWeight.w700
                                          : FontWeight.normal,
                                      color: r.debit > 0
                                          ? tokens.successText
                                          : tokens.textLight,
                                      fontFeatures: const [
                                        FontFeature.tabularFigures()
                                      ],
                                    ),
                                  ),
                                ),
                                DataCell(
                                  Text(
                                    r.credit > 0 ? _formatNgn(r.credit) : '-',
                                    style: TextStyle(
                                      fontWeight: r.credit > 0
                                          ? FontWeight.w700
                                          : FontWeight.normal,
                                      color: r.credit > 0
                                          ? tokens.infoText
                                          : tokens.textLight,
                                      fontFeatures: const [
                                        FontFeature.tabularFigures()
                                      ],
                                    ),
                                  ),
                                ),
                              ],
                            );
                          });
                        }),
                        // Grand Total Row
                        DataRow(
                          color: MaterialStateProperty.all(tokens.successBg),
                          cells: [
                            DataCell(
                              Text(
                                'TOTALS',
                                style: TextStyle(
                                    fontWeight: FontWeight.w900,
                                    color: tokens.successText,
                                    fontSize: 12),
                              ),
                            ),
                            DataCell(
                              Row(
                                children: [
                                  Icon(Icons.verified,
                                      size: 14, color: tokens.successText),
                                  const SizedBox(width: 6),
                                  Text(
                                    tb.isBalanced
                                        ? 'Trial Balance Balanced'
                                        : 'Unbalanced Variance',
                                    style: TextStyle(
                                        fontWeight: FontWeight.w800,
                                        color: tokens.successText,
                                        fontSize: 12),
                                  ),
                                ],
                              ),
                            ),
                            DataCell(
                              Text(
                                _formatNgn(tb.totalDebits),
                                style: TextStyle(
                                  fontWeight: FontWeight.w900,
                                  color: tokens.successText,
                                  fontSize: 12,
                                  fontFeatures: const [
                                    FontFeature.tabularFigures()
                                  ],
                                ),
                              ),
                            ),
                            DataCell(
                              Text(
                                _formatNgn(tb.totalCredits),
                                style: TextStyle(
                                  fontWeight: FontWeight.w900,
                                  color: tokens.successText,
                                  fontSize: 12,
                                  fontFeatures: const [
                                    FontFeature.tabularFigures()
                                  ],
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            );
          },
        );
      },
    );
  }

  Widget _buildReceiptsAndPaymentsView() {
    final tokens = IcareSurfaceTokens.of(context);
    return FutureBuilder<MonthlyExecutiveStatementsData>(
      future: _statementsFuture,
      builder: (context, snapshot) {
        if (_statementsFuture == null ||
            snapshot.connectionState == ConnectionState.waiting ||
            !snapshot.hasData) {
          if (snapshot.hasError) {
            return _buildErrorCard(snapshot.error!,
                onRetry: _refreshCurrentTabData);
          }
          return const IcareTableSkeleton(rowCount: 8, hasFilterBar: false);
        }
        final data = snapshot.data!;
        final rp = data.receiptsAndPayments;

        return LayoutBuilder(
          builder: (context, constraints) {
            final isMobile = constraints.maxWidth < 600;
            final isExpanded = constraints.maxWidth >= 1024;

            final cardW = isMobile
                ? (constraints.maxWidth - 8) / 2
                : (constraints.maxWidth - 16) / 3;

            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Top Cash Flow KPI Strip
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    _buildMetricCard(
                      'Total Inflows',
                      _formatNgn(rp.totalReceipts),
                      subtitle: 'Collections, Deposits & Sundry',
                      width: cardW,
                    ),
                    _buildMetricCard(
                      'Total Outflows',
                      _formatNgn(rp.totalPayments),
                      subtitle: 'Disbursements, Payouts & OpEx',
                      width: cardW,
                    ),
                    _buildMetricCard(
                      'Net Cash Float',
                      _formatNgn(rp.variance),
                      subtitle: rp.variance == 0.0
                          ? 'Balanced Reconciled Float'
                          : 'Float Variance',
                      isAccent: rp.variance == 0.0,
                      width: isMobile ? constraints.maxWidth : cardW,
                    ),
                  ],
                ),
                const SizedBox(height: 16),

                if (isExpanded) ...[
                  // Desktop Web: Two Balanced Side-by-Side Inflow & Outflow Cards
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // Left: Cash Receipts (Inflows)
                      Expanded(
                        child: _buildCashFlowSideCard(
                          title: 'Cash Inflows (Receipts)',
                          icon: Icons.arrow_downward,
                          accentColor: tokens.successText,
                          headerBg: tokens.successBg,
                          borderColor: tokens.successBorder,
                          items: rp.receipts,
                          totalAmount: rp.totalReceipts,
                          isReceipt: true,
                        ),
                      ),
                      const SizedBox(width: 16),
                      // Right: Cash Payments (Outflows)
                      Expanded(
                        child: _buildCashFlowSideCard(
                          title: 'Cash Outflows (Payments)',
                          icon: Icons.arrow_upward,
                          accentColor: tokens.infoText,
                          headerBg: tokens.infoBg,
                          borderColor: tokens.infoBorder,
                          items: rp.payments,
                          totalAmount: rp.totalPayments,
                          isReceipt: false,
                        ),
                      ),
                    ],
                  ),
                ] else ...[
                  // Mobile & Tablet: Segmented Toggle View
                  Container(
                    width: double.infinity,
                    decoration: BoxDecoration(
                      color: tokens.surfaceHover,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: tokens.borderSubtle),
                    ),
                    padding: const EdgeInsets.all(4),
                    child: Row(
                      children: [
                        _buildRpSegmentBtn('All Movements', 0, Icons.swap_vert),
                        const SizedBox(width: 4),
                        _buildRpSegmentBtn(
                            'Inflows (Receipts)', 1, Icons.arrow_downward),
                        const SizedBox(width: 4),
                        _buildRpSegmentBtn(
                            'Outflows (Payments)', 2, Icons.arrow_upward),
                      ],
                    ),
                  ),
                  const SizedBox(height: 14),

                  if (_selectedRpSegmentIndex == 0) ...[
                    // Combined List
                    _buildCashFlowCardList(
                      receipts: rp.receipts,
                      payments: rp.payments,
                      totalInflows: rp.totalReceipts,
                      totalOutflows: rp.totalPayments,
                    ),
                  ] else if (_selectedRpSegmentIndex == 1) ...[
                    // Receipts Only
                    _buildCashFlowSideCard(
                      title: 'Cash Inflows (Receipts)',
                      icon: Icons.arrow_downward,
                      accentColor: tokens.successText,
                      headerBg: tokens.successBg,
                      borderColor: tokens.successBorder,
                      items: rp.receipts,
                      totalAmount: rp.totalReceipts,
                      isReceipt: true,
                    ),
                  ] else ...[
                    // Payments Only
                    _buildCashFlowSideCard(
                      title: 'Cash Outflows (Payments)',
                      icon: Icons.arrow_upward,
                      accentColor: tokens.infoText,
                      headerBg: tokens.infoBg,
                      borderColor: tokens.infoBorder,
                      items: rp.payments,
                      totalAmount: rp.totalPayments,
                      isReceipt: false,
                    ),
                  ],
                  if (rp.overdueMovementMemo != null) ...[
                    const SizedBox(height: 16),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: tokens.surfaceSubtle,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: tokens.borderSubtle),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Overdue Movement Summary (Non-Cash Memo)',
                            style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w800,
                              color: tokens.textPrimary,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            'Tracked separately from physical vault cash and bank balances.',
                            style: TextStyle(fontSize: 11.5, color: tokens.textMuted),
                          ),
                          const SizedBox(height: 10),
                          Wrap(
                            spacing: 12,
                            runSpacing: 8,
                            children: [
                              _buildMetricCard('Opening Overdue B/F', _formatNgn(rp.overdueMovementMemo!.overdueBf), width: 170),
                              _buildMetricCard('Newly Overdue', _formatNgn(rp.overdueMovementMemo!.newlyOverdue), width: 170),
                              _buildMetricCard('Overdue Recovered', _formatNgn(rp.overdueMovementMemo!.overdueRecovered), width: 170),
                              _buildMetricCard('Closing Overdue C/F', _formatNgn(rp.overdueMovementMemo!.overdueCf), width: 170),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              ],
            );
          },
        );
      },
    );
  }

  Widget _buildRpSegmentBtn(String label, int index, IconData icon) {
    final tokens = IcareSurfaceTokens.of(context);
    final isSelected = _selectedRpSegmentIndex == index;
    return Expanded(
      child: InkWell(
        onTap: () => setState(() => _selectedRpSegmentIndex = index),
        borderRadius: BorderRadius.circular(6),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 8),
          decoration: BoxDecoration(
            color: isSelected ? tokens.surface : Colors.transparent,
            borderRadius: BorderRadius.circular(6),
            boxShadow: isSelected
                ? [
                    BoxShadow(
                        color: Colors.black
                            .withValues(alpha: tokens.isDark ? 0.2 : 0.06),
                        blurRadius: 4,
                        offset: const Offset(0, 1))
                  ]
                : null,
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon,
                  size: 13,
                  color: isSelected ? tokens.brandPrimary : tokens.textMuted),
              const SizedBox(width: 4),
              Flexible(
                child: Text(
                  label,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: isSelected ? FontWeight.w800 : FontWeight.w600,
                    color: isSelected ? tokens.brandPrimary : tokens.textMuted,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildCashFlowSideCard({
    required String title,
    required IconData icon,
    required Color accentColor,
    required Color headerBg,
    required Color borderColor,
    required List<ReceiptsPaymentsItem> items,
    required double totalAmount,
    required bool isReceipt,
  }) {
    final tokens = IcareSurfaceTokens.of(context);
    return Container(
      decoration: BoxDecoration(
        color: tokens.surface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: tokens.borderSubtle),
        boxShadow: [
          BoxShadow(
              color:
                  Colors.black.withValues(alpha: tokens.isDark ? 0.16 : 0.025),
              blurRadius: 4,
              offset: const Offset(0, 1))
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Header
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            decoration: BoxDecoration(
              color: headerBg,
              borderRadius:
                  const BorderRadius.vertical(top: Radius.circular(10)),
              border: Border(bottom: BorderSide(color: borderColor)),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Row(
                  children: [
                    Icon(icon, size: 16, color: accentColor),
                    const SizedBox(width: 8),
                    Text(
                      title,
                      style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w800,
                          color: accentColor),
                    ),
                  ],
                ),
                Text(
                  _formatNgn(totalAmount),
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w900,
                    color: accentColor,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
          ),
          // Items
          if (items.isEmpty)
            Padding(
              padding: const EdgeInsets.all(24.0),
              child: Center(
                child: Text(
                  'No transactions recorded in this category.',
                  style: TextStyle(fontSize: 12, color: tokens.textLight),
                ),
              ),
            )
          else
            ListView.separated(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              itemCount: items.length,
              separatorBuilder: (_, __) =>
                  Divider(height: 1, color: tokens.borderSubtle),
              itemBuilder: (context, index) {
                final it = items[index];
                return Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              it.item,
                              style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                  color: tokens.textPrimary),
                            ),
                            if (it.subDetail != null &&
                                it.subDetail!.isNotEmpty) ...[
                              const SizedBox(height: 2),
                              Text(
                                it.subDetail!,
                                style: TextStyle(
                                    fontSize: 11, color: tokens.textMuted),
                              ),
                            ],
                          ],
                        ),
                      ),
                      const SizedBox(width: 12),
                      Text(
                        _formatNgn(it.amount),
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w800,
                          color:
                              isReceipt ? tokens.successText : tokens.infoText,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          // Subtotal footer
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: tokens.surfaceSubtle,
              borderRadius:
                  const BorderRadius.vertical(bottom: Radius.circular(10)),
              border: Border(top: BorderSide(color: tokens.borderSubtle)),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  'Subtotal',
                  style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: tokens.textSecondary),
                ),
                Text(
                  _formatNgn(totalAmount),
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w900,
                    color: accentColor,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCashFlowCardList({
    required List<ReceiptsPaymentsItem> receipts,
    required List<ReceiptsPaymentsItem> payments,
    required double totalInflows,
    required double totalOutflows,
  }) {
    final tokens = IcareSurfaceTokens.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _buildCashFlowSideCard(
          title: 'Cash Inflows (Receipts)',
          icon: Icons.arrow_downward,
          accentColor: tokens.successText,
          headerBg: tokens.successBg,
          borderColor: tokens.successBorder,
          items: receipts,
          totalAmount: totalInflows,
          isReceipt: true,
        ),
        const SizedBox(height: 14),
        _buildCashFlowSideCard(
          title: 'Cash Outflows (Payments)',
          icon: Icons.arrow_upward,
          accentColor: tokens.infoText,
          headerBg: tokens.infoBg,
          borderColor: tokens.infoBorder,
          items: payments,
          totalAmount: totalOutflows,
          isReceipt: false,
        ),
      ],
    );
  }

  Widget _buildBankReconciliationView() {
    final authState = ref.watch(authControllerProvider);
    final user = authState is AuthStateAuthenticated ? authState.user : null;
    final role = user?.role.trim() ?? '';
    final isAm = role == 'Area Manager' || role == 'AM';
    final isBm = role == 'Branch Manager' || role == 'BM';
    final isDirector = role == 'Director' ||
        role == 'DIRECTOR' ||
        role == 'Executive Director';

    return FutureBuilder<MonthlyReconciliationData>(
      future: _reconciliationFuture,
      builder: (context, snapshot) {
        if (_reconciliationFuture == null ||
            snapshot.connectionState == ConnectionState.waiting ||
            !snapshot.hasData) {
          if (snapshot.hasError) {
            return _buildErrorCard(snapshot.error!,
                onRetry: _refreshCurrentTabData);
          }
          return const IcareTableSkeleton(rowCount: 6, hasFilterBar: false);
        }
        final data = snapshot.data!;

        final effectiveBranchName = (_selectedBranchName != null &&
                !_selectedBranchName!.startsWith('All'))
            ? _selectedBranchName
            : (_cachedMeta?.branches.isNotEmpty == true
                ? _cachedMeta!.branches.first.name
                : _selectedBranchName);

        return FutureBuilder<MonthlyWorkflowStatusModel>(
          future: _workflowStatusFuture,
          builder: (context, wfSnapshot) {
            final wfStatus = wfSnapshot.data?.status ?? 'DRAFT';
            final isAdminActor = _isExecutiveAdminRole(role) &&
                !isDirector &&
                !IcareRoleUtils.isAuditor(role) &&
                !IcareRoleUtils.isAccountManager(role);
            final bool bmCanEditStatement =
                isBm && (wfStatus == 'DRAFT' || wfStatus == 'RETURNED');
            final bool amOrAdminCanEdit =
                (isAm && wfStatus != 'ADMIN_LOCKED') || isAdminActor;
            final bool canEditBankStatement =
                bmCanEditStatement || amOrAdminCanEdit;

            return BankReconciliationFormWidget(
              initialData: data,
              branchName: effectiveBranchName,
              year: _selectedExecYear,
              month: _selectedExecMonth,
              isReadOnly: !canEditBankStatement,
              isBmRole: isBm,
              canEditBankStatement: canEditBankStatement,
              onSaved: () {
                _refreshCurrentTabData();
              },
            );
          },
        );
      },
    );
  }

  // ---------------------------------------------------------------------------
  // Tab: Workflow Dialog Helpers
  // ---------------------------------------------------------------------------
  Widget _buildSnapshotRow(String label, String value,
      {bool isAccent = false, bool isDanger = false}) {
    final tokens = IcareSurfaceTokens.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(label,
              style: TextStyle(fontSize: 12.5, color: tokens.textSecondary)),
          Text(
            value,
            style: TextStyle(
              fontSize: 13,
              fontWeight: isAccent ? FontWeight.w800 : FontWeight.w600,
              fontFeatures: const [FontFeature.tabularFigures()],
              color: isDanger
                  ? tokens.dangerText
                  : (isAccent ? tokens.successText : tokens.textPrimary),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _sealAreaMonthlyPackage() async {
    setState(() => _isWorkflowSubmitting = true);
    try {
      final api = ref.read(reportsApiServiceProvider);
      final res = await api.sealAreaMonthlyWorkflow(
        areaName: _selectedBranchName ?? 'Regional Area',
        year: _selectedExecYear,
        month: _selectedExecMonth,
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(res['message'] ??
                'Regional monthly package sealed for all supervised branches.'),
            backgroundColor: const Color(0xFF1D4ED8),
          ),
        );
        _refreshCurrentTabData();
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
                'Regional seal failed: ${AppErrorDetails.from(e).message}'),
            backgroundColor: const Color(0xFFDC2626),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isWorkflowSubmitting = false);
    }
  }

  Future<void> _showBmSubmitDialog(MonthlyWorkflowStatusModel st) async {
    final notesController = TextEditingController();
    final confirm = await showIcareDialog<bool>(
      context: context,
      builder: (ctx) {
        final dTokens = IcareSurfaceTokens.of(ctx);
        return AlertDialog(
          backgroundColor: dTokens.surfaceElevated,
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          title: Row(
            children: [
              Container(
                padding: const EdgeInsets.all(6),
                decoration: BoxDecoration(
                    color: dTokens.successBg,
                    borderRadius: BorderRadius.circular(6)),
                child: Icon(Icons.assignment_turned_in_outlined,
                    color: dTokens.successText, size: 20),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Verify & Submit Monthly Report',
                  style: TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 16,
                      color: dTokens.textPrimary),
                ),
              ),
            ],
          ),
          content: Container(
            constraints: const BoxConstraints(maxWidth: 480),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Branch: ${_selectedBranchName ?? "Current"} • Period: $_selectedExecYear-${_selectedExecMonth.toString().padLeft(2, '0')}',
                    style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: dTokens.brandPrimary),
                  ),
                  const SizedBox(height: 12),
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: dTokens.surfaceSubtle,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: dTokens.borderSubtle),
                    ),
                    child: Column(
                      children: [
                        _buildSnapshotRow('Disbursed Principal',
                            _formatNgn(st.disbursedPrincipal)),
                        _buildSnapshotRow('Upfront Fees Deducted',
                            _formatNgn(st.upfrontFees)),
                        _buildSnapshotRow('Period Loan Collections',
                            _formatNgn(st.collections)),
                        _buildSnapshotRow('Closing Active Credit',
                            _formatNgn(st.closingCredit),
                            isAccent: true),
                        _buildSnapshotRow('Closing Savings Balance',
                            _formatNgn(st.closingSavings)),
                        _buildSnapshotRow('Physical Vault Cash',
                            _formatNgn(st.vaultCashAcct1000)),
                        const Divider(height: 12),
                        _buildSnapshotRow(
                          'General Ledger Status',
                          st.isGlBalanced
                              ? 'Balanced (₦0.00)'
                              : 'Variance: ${_formatNgn(st.glVariance)}',
                          isDanger: !st.isGlBalanced,
                          isAccent: st.isGlBalanced,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: dTokens.infoBg,
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(color: dTokens.infoBorder),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(Icons.info_outline,
                            size: 16, color: dTokens.infoText),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'Submitting certifies the branch books and locks the statement for Area Manager review.',
                            style: TextStyle(
                                fontSize: 11.5, color: dTokens.infoText),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 14),
                  TextField(
                    controller: notesController,
                    decoration: const InputDecoration(
                      labelText: 'Manager Verification Notes (Optional)',
                      hintText: 'Enter verification notes...',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                    maxLines: 2,
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Cancel')),
            ElevatedButton.icon(
              onPressed: () => Navigator.pop(ctx, true),
              icon: const Icon(Icons.send, size: 14, color: Colors.white),
              label: const Text('Certify & Submit',
                  style: TextStyle(
                      color: Colors.white, fontWeight: FontWeight.bold)),
              style: ElevatedButton.styleFrom(
                  backgroundColor: dTokens.brandPrimaryDark,
                  foregroundColor: Colors.white),
            ),
          ],
        );
      },
    );

    if (confirm != true) return;

    setState(() => _isWorkflowSubmitting = true);
    try {
      final api = ref.read(reportsApiServiceProvider);
      final res = await api.submitMonthlyWorkflow(
        branchName: _selectedBranchName,
        year: _selectedExecYear,
        month: _selectedExecMonth,
        notes: notesController.text.trim().isNotEmpty
            ? notesController.text.trim()
            : null,
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(res['message'] ??
                'Monthly report certified and submitted to Area Manager.'),
            backgroundColor: const Color(0xFF065F46),
          ),
        );
        _refreshCurrentTabData();
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
              content:
                  Text('Submission failed: ${AppErrorDetails.from(e).message}'),
              backgroundColor: const Color(0xFFDC2626)),
        );
      }
    } finally {
      if (mounted) setState(() => _isWorkflowSubmitting = false);
    }
  }

  Future<void> _showAmEndorseDialog(MonthlyWorkflowStatusModel st) async {
    final notesController = TextEditingController();
    final confirm = await showIcareDialog<bool>(
      context: context,
      builder: (ctx) {
        final dTokens = IcareSurfaceTokens.of(ctx);
        return AlertDialog(
          backgroundColor: dTokens.surfaceElevated,
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          title: Row(
            children: [
              Container(
                padding: const EdgeInsets.all(6),
                decoration: BoxDecoration(
                    color: dTokens.successBg,
                    borderRadius: BorderRadius.circular(6)),
                child: Icon(Icons.check_circle_outline,
                    color: dTokens.successDot, size: 20),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Endorse & Sign Off Monthly Report',
                  style: TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 16,
                      color: dTokens.textPrimary),
                ),
              ),
            ],
          ),
          content: Container(
            constraints: const BoxConstraints(maxWidth: 480),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Branch: ${_selectedBranchName ?? "Current"} • Certified by: ${st.bmName ?? "Branch Manager"}',
                    style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: dTokens.brandPrimary),
                  ),
                  const SizedBox(height: 12),
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: dTokens.surfaceSubtle,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: dTokens.borderSubtle),
                    ),
                    child: Column(
                      children: [
                        _buildSnapshotRow('Disbursed Principal',
                            _formatNgn(st.disbursedPrincipal)),
                        _buildSnapshotRow('Period Loan Collections',
                            _formatNgn(st.collections)),
                        _buildSnapshotRow('Closing Active Credit',
                            _formatNgn(st.closingCredit),
                            isAccent: true),
                        _buildSnapshotRow('Closing Savings Balance',
                            _formatNgn(st.closingSavings)),
                        _buildSnapshotRow('Physical Vault Cash',
                            _formatNgn(st.vaultCashAcct1000)),
                        _buildSnapshotRow(
                          'General Ledger Status',
                          st.isGlBalanced
                              ? 'Balanced (₦0.00)'
                              : 'Variance: ${_formatNgn(st.glVariance)}',
                          isDanger: !st.isGlBalanced,
                          isAccent: st.isGlBalanced,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 14),
                  TextField(
                    controller: notesController,
                    decoration: const InputDecoration(
                      labelText: 'Area Supervisory Remarks (Optional)',
                      hintText: 'Enter supervisory remarks...',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                    maxLines: 2,
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Cancel')),
            ElevatedButton.icon(
              onPressed: () => Navigator.pop(ctx, true),
              icon: const Icon(Icons.check, size: 14, color: Colors.white),
              label: const Text('Confirm Endorsement',
                  style: TextStyle(
                      color: Colors.white, fontWeight: FontWeight.bold)),
              style: ElevatedButton.styleFrom(
                  backgroundColor: dTokens.brandPrimaryDark,
                  foregroundColor: Colors.white),
            ),
          ],
        );
      },
    );

    if (confirm != true) return;

    setState(() => _isWorkflowSubmitting = true);
    try {
      final api = ref.read(reportsApiServiceProvider);
      final res = await api.endorseMonthlyWorkflow(
        branchName: _selectedBranchName,
        year: _selectedExecYear,
        month: _selectedExecMonth,
        notes: notesController.text.trim().isNotEmpty
            ? notesController.text.trim()
            : null,
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(res['message'] ??
                'Branch monthly report successfully endorsed.'),
            backgroundColor: const Color(0xFF065F46),
          ),
        );
        _refreshCurrentTabData();
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
              content: Text(
                  'Endorsement failed: ${AppErrorDetails.from(e).message}'),
              backgroundColor: const Color(0xFFDC2626)),
        );
      }
    } finally {
      if (mounted) setState(() => _isWorkflowSubmitting = false);
    }
  }

  Future<void> _showAmReturnDialog(MonthlyWorkflowStatusModel st) async {
    final queryController = TextEditingController();
    final confirm = await showIcareDialog<bool>(
      context: context,
      builder: (ctx) {
        final dTokens = IcareSurfaceTokens.of(ctx);
        return AlertDialog(
          backgroundColor: dTokens.surfaceElevated,
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          title: Row(
            children: [
              Container(
                padding: const EdgeInsets.all(6),
                decoration: BoxDecoration(
                    color: dTokens.dangerBg,
                    borderRadius: BorderRadius.circular(6)),
                child: Icon(Icons.assignment_return_outlined,
                    color: dTokens.dangerDot, size: 20),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Return Report with Queries',
                  style: TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 16,
                      color: dTokens.textPrimary),
                ),
              ),
            ],
          ),
          content: Container(
            constraints: const BoxConstraints(maxWidth: 480),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Specify corrections or discrepancies required from ${st.bmName ?? "Branch Manager"} before endorsement.',
                  style:
                      TextStyle(fontSize: 12.5, color: dTokens.textSecondary),
                ),
                const SizedBox(height: 14),
                TextField(
                  controller: queryController,
                  decoration: const InputDecoration(
                    labelText: 'Supervisory Query Notes (Required)',
                    hintText: 'Enter supervisory query notes...',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                  maxLines: 3,
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Cancel')),
            ElevatedButton.icon(
              onPressed: () {
                if (queryController.text.trim().isEmpty) return;
                Navigator.pop(ctx, true);
              },
              icon: const Icon(Icons.send, size: 14, color: Colors.white),
              label: const Text('Return to Branch',
                  style: TextStyle(
                      color: Colors.white, fontWeight: FontWeight.bold)),
              style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFFDC2626),
                  foregroundColor: Colors.white),
            ),
          ],
        );
      },
    );

    if (confirm != true || queryController.text.trim().isEmpty) return;

    setState(() => _isWorkflowSubmitting = true);
    try {
      final api = ref.read(reportsApiServiceProvider);
      final res = await api.returnMonthlyWorkflow(
        branchName: _selectedBranchName,
        year: _selectedExecYear,
        month: _selectedExecMonth,
        queryNotes: queryController.text.trim(),
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(res['message'] ??
                'Report returned to Branch Manager with queries.'),
            backgroundColor: const Color(0xFFB45309),
          ),
        );
        _refreshCurrentTabData();
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
              content:
                  Text('Action failed: ${AppErrorDetails.from(e).message}'),
              backgroundColor: const Color(0xFFDC2626)),
        );
      }
    } finally {
      if (mounted) setState(() => _isWorkflowSubmitting = false);
    }
  }

  MonthlyWorkflowStatusModel _workflowStatusFromPendingBranch(
    MonthlyWorkflowPendingBranchModel branch,
  ) {
    return MonthlyWorkflowStatusModel(
      branchId: branch.branchId,
      areaName: branch.areaName ?? '',
      year: branch.year,
      month: branch.month,
      status: branch.status,
      disbursedPrincipal: branch.disbursedPrincipal,
      upfrontFees: branch.upfrontFees,
      netActiveCredit: branch.netActiveCredit,
      collections: branch.collections,
      closingCredit: branch.closingCredit,
      closingSavings: branch.closingSavings,
      vaultCashAcct1000: branch.vaultCash,
      bankDepositsAcct1050: branch.bankDeposits,
      isGlBalanced: branch.isGlBalanced,
      glVariance: branch.glVariance,
      bmName: branch.bmName,
      bmNotes: branch.bmNotes,
      bmSubmittedAt: branch.submittedAt,
      amName: branch.amName,
      amNotes: branch.amNotes,
      amEndorsedAt: branch.amEndorsedAt,
      amQueryNotes: branch.amQueryNotes,
      adminName: branch.adminName,
      adminNotes: branch.adminNotes,
      adminLockedAt: branch.adminLockedAt,
    );
  }

  Future<void> _endorseBranchFromAmQueue(
    MonthlyWorkflowPendingBranchModel branch,
  ) async {
    _selectedBranchName = branch.branchName;
    await _showAmEndorseDialog(_workflowStatusFromPendingBranch(branch));
  }

  Future<void> _returnBranchFromAmQueue(
    MonthlyWorkflowPendingBranchModel branch,
  ) async {
    _selectedBranchName = branch.branchName;
    await _showAmReturnDialog(_workflowStatusFromPendingBranch(branch));
  }

  Future<void> _lockSignedBranchFromAdminQueue(
    MonthlyWorkflowPendingBranchModel branch,
  ) async {
    _selectedBranchName = branch.branchName;
    await _showAdminLockDialog(_workflowStatusFromPendingBranch(branch));
  }

  Future<void> _showAdminLockDialog(MonthlyWorkflowStatusModel st) async {
    final notesController = TextEditingController();
    final confirm = await showIcareDialog<bool>(
      context: context,
      builder: (ctx) {
        final dTokens = IcareSurfaceTokens.of(ctx);
        return AlertDialog(
          backgroundColor: dTokens.surfaceElevated,
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          title: Row(
            children: [
              Container(
                padding: const EdgeInsets.all(6),
                decoration: BoxDecoration(
                    color: dTokens.surfaceHover,
                    borderRadius: BorderRadius.circular(6)),
                child: Icon(Icons.lock, color: dTokens.textPrimary, size: 20),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Institutional Lock & Permanent Archival',
                  style: TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 16,
                      color: dTokens.textPrimary),
                ),
              ),
            ],
          ),
          content: Container(
            constraints: const BoxConstraints(maxWidth: 480),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'This executive action permanently locks the monthly statements into institutional archive records. Once locked, no further adjustments or operational entries can be posted.',
                  style:
                      TextStyle(fontSize: 12.5, color: dTokens.textSecondary),
                ),
                const SizedBox(height: 14),
                TextField(
                  controller: notesController,
                  decoration: const InputDecoration(
                    labelText: 'Executive Archival Remarks (Optional)',
                    hintText: 'Enter archival remarks...',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                  maxLines: 2,
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Cancel')),
            ElevatedButton.icon(
              onPressed: () => Navigator.pop(ctx, true),
              icon: const Icon(Icons.lock, size: 14, color: Colors.white),
              label: const Text('Execute Lock',
                  style: TextStyle(
                      color: Colors.white, fontWeight: FontWeight.bold)),
              style: ElevatedButton.styleFrom(
                backgroundColor: dTokens.isDark
                    ? const Color(0xFF1E293B)
                    : const Color(0xFF0F172A),
                foregroundColor: Colors.white,
              ),
            ),
          ],
        );
      },
    );

    if (confirm != true) return;

    setState(() => _isWorkflowSubmitting = true);
    try {
      final api = ref.read(reportsApiServiceProvider);
      final res = await api.lockMonthlyWorkflow(
        branchName: _selectedBranchName,
        year: _selectedExecYear,
        month: _selectedExecMonth,
        notes: notesController.text.trim().isNotEmpty
            ? notesController.text.trim()
            : null,
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(res['message'] ??
                'Monthly report permanently locked and archived.'),
            backgroundColor: const Color(0xFF0F172A),
          ),
        );
        _refreshCurrentTabData();
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
              content: Text('Lock failed: ${AppErrorDetails.from(e).message}'),
              backgroundColor: const Color(0xFFDC2626)),
        );
      }
    } finally {
      if (mounted) setState(() => _isWorkflowSubmitting = false);
    }
  }

  // ---------------------------------------------------------------------------
  // Reusable Component Helpers
  // ---------------------------------------------------------------------------
  Widget _buildMetricCard(String label, String value,
      {String? subtitle, bool isAccent = false, double? width}) {
    final tokens = IcareSurfaceTokens.of(context);
    return Container(
      width: width ?? 170,
      constraints: const BoxConstraints(minHeight: 68),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: isAccent ? tokens.brandPrimaryDark : tokens.surfaceSubtle,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
            color: isAccent ? tokens.brandPrimaryDark : tokens.borderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color: isAccent ? const Color(0xFFA7F3D0) : tokens.textMuted,
            ),
          ),
          const SizedBox(height: 4),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              value,
              maxLines: 1,
              softWrap: false,
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w800,
                fontFeatures: const [FontFeature.tabularFigures()],
                color: isAccent ? Colors.white : tokens.textPrimary,
              ),
            ),
          ),
          if (subtitle != null) ...[
            const SizedBox(height: 2),
            Text(
              subtitle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 10,
                color: isAccent ? const Color(0xFFA7F3D0) : tokens.textMuted,
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildContainedTable({
    required Widget child,
    String? hint,
  }) {
    final isMobile = MediaQuery.of(context).size.width < 750;
    final tokens = IcareSurfaceTokens.of(context);
    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: tokens.surface,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: tokens.borderSubtle),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (isMobile)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              decoration: BoxDecoration(
                color: tokens.surfaceSubtle,
                border: Border(bottom: BorderSide(color: tokens.borderSubtle)),
              ),
              child: Row(
                children: [
                  Icon(Icons.swap_horiz, size: 14, color: tokens.textMuted),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      hint ?? 'Swipe horizontally to view all columns',
                      style: TextStyle(
                          fontSize: 11,
                          color: tokens.textMuted,
                          fontWeight: FontWeight.w500),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            physics: const ClampingScrollPhysics(),
            child: child,
          ),
        ],
      ),
    );
  }

  Widget _buildErrorCard(Object error, {VoidCallback? onRetry}) {
    final details = AppErrorDetails.from(error);
    final tokens = IcareSurfaceTokens.of(context);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: tokens.dangerBg,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: tokens.dangerBorder),
      ),
      child: Wrap(
        spacing: 12,
        runSpacing: 8,
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.error_outline, color: tokens.dangerDot, size: 20),
              const SizedBox(width: 8),
              Flexible(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      details.title,
                      style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          color: tokens.dangerText),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      details.message,
                      style: TextStyle(fontSize: 12, color: tokens.dangerText),
                    ),
                  ],
                ),
              ),
            ],
          ),
          OutlinedButton.icon(
            onPressed: onRetry ?? _refreshCurrentTabData,
            icon: Icon(Icons.refresh, size: 14, color: tokens.dangerText),
            label: Text('Retry',
                style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: tokens.dangerText)),
            style: OutlinedButton.styleFrom(
              side: BorderSide(color: tokens.dangerBorder),
              visualDensity: VisualDensity.compact,
            ),
          ),
        ],
      ),
    );
  }
}
