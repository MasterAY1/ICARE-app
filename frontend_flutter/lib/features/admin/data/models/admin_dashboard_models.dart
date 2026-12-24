import 'package:flutter/foundation.dart';

enum AdminPeriod {
  today('today', 'Today'),
  month('month', 'Monthly'),
  ytd('ytd', 'YTD');

  final String apiValue;
  final String label;
  const AdminPeriod(this.apiValue, this.label);
}

@immutable
class AdminOpsQuery {
  final String period; // 'today' | 'month' | 'ytd'
  final String? businessDate;
  final int? year;
  final int? month;

  const AdminOpsQuery({
    this.period = 'today',
    this.businessDate,
    this.year,
    this.month,
  });

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is AdminOpsQuery &&
          other.period == period &&
          other.businessDate == businessDate &&
          other.year == year &&
          other.month == month);

  @override
  int get hashCode => Object.hash(period, businessDate, year, month);
}

@immutable
class AdminPerfQuery {
  final String period; // 'today' | 'month' | 'ytd'
  final int year;
  final int? month;
  final String? businessDate;
  final String? branchId;

  const AdminPerfQuery({
    this.period = 'ytd',
    this.year = 2026,
    this.month,
    this.businessDate,
    this.branchId,
  });

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is AdminPerfQuery &&
          other.period == period &&
          other.year == year &&
          other.month == month &&
          other.businessDate == businessDate &&
          other.branchId == branchId);

  @override
  int get hashCode => Object.hash(period, year, month, businessDate, branchId);
}

@immutable
class AdminRiskQuery {
  final String period; // 'today' | 'month' | 'ytd'
  final int? year;
  final int? month;
  final String? businessDate;

  const AdminRiskQuery({
    this.period = 'ytd',
    this.year,
    this.month,
    this.businessDate,
  });

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is AdminRiskQuery &&
          other.period == period &&
          other.year == year &&
          other.month == month &&
          other.businessDate == businessDate);

  @override
  int get hashCode => Object.hash(period, year, month, businessDate);
}

@immutable
class AdminPeriodMetaModel {
  final String period;
  final String startDate;
  final String endDate;
  final String evalCutoff;
  final String label;
  final int elapsedMonths;

  const AdminPeriodMetaModel({
    this.period = 'today',
    this.startDate = '',
    this.endDate = '',
    this.evalCutoff = '',
    this.label = '',
    this.elapsedMonths = 1,
  });

  factory AdminPeriodMetaModel.fromJson(Map<String, dynamic> j) => AdminPeriodMetaModel(
        period: j['period']?.toString() ?? 'today',
        startDate: j['start_date']?.toString() ?? '',
        endDate: j['end_date']?.toString() ?? '',
        evalCutoff: j['eval_cutoff']?.toString() ?? '',
        label: j['label']?.toString() ?? '',
        elapsedMonths: (j['elapsed_months'] as num?)?.toInt() ?? 1,
      );
}

@immutable
class AdminBonusTargetsModel {
  final double coMonthlyTarget;
  final double branchMonthlyTarget;
  final double coPeriodTarget;
  final double branchPeriodTarget;
  final int branchesQualified;
  final int totalBranches;
  final int officersQualified;
  final int totalOfficers;

  const AdminBonusTargetsModel({
    this.coMonthlyTarget = 5000000.0,
    this.branchMonthlyTarget = 20000000.0,
    this.coPeriodTarget = 5000000.0,
    this.branchPeriodTarget = 20000000.0,
    this.branchesQualified = 0,
    this.totalBranches = 0,
    this.officersQualified = 0,
    this.totalOfficers = 0,
  });

  factory AdminBonusTargetsModel.fromJson(Map<String, dynamic> j) => AdminBonusTargetsModel(
        coMonthlyTarget: (j['co_monthly_target'] as num?)?.toDouble() ?? 5000000.0,
        branchMonthlyTarget: (j['branch_monthly_target'] as num?)?.toDouble() ?? 20000000.0,
        coPeriodTarget: (j['co_period_target'] ?? j['period_co_target'] as num?)?.toDouble() ?? 5000000.0,
        branchPeriodTarget: (j['branch_period_target'] ?? j['period_branch_target'] as num?)?.toDouble() ?? 20000000.0,
        branchesQualified: (j['branches_qualified'] ?? j['branches_bonus_qualified'] as num?)?.toInt() ?? 0,
        totalBranches: (j['total_branches'] as num?)?.toInt() ?? 0,
        officersQualified: (j['officers_qualified'] ?? j['officers_bonus_qualified'] as num?)?.toInt() ?? 0,
        totalOfficers: (j['total_officers'] as num?)?.toInt() ?? 0,
      );
}

@immutable
class AdminAgingBucketsModel {
  final double days1To7;
  final int days1To7Count;
  final double days8To30;
  final int days8To30Count;
  final double over30Days;
  final int over30DaysCount;

  const AdminAgingBucketsModel({
    this.days1To7 = 0.0,
    this.days1To7Count = 0,
    this.days8To30 = 0.0,
    this.days8To30Count = 0,
    this.over30Days = 0.0,
    this.over30DaysCount = 0,
  });

  factory AdminAgingBucketsModel.fromJson(Map<String, dynamic> j) => AdminAgingBucketsModel(
        days1To7: (j['1_7_days'] as num?)?.toDouble() ?? 0.0,
        days1To7Count: (j['1_7_days_count'] as num?)?.toInt() ?? 0,
        days8To30: (j['8_30_days'] as num?)?.toDouble() ?? 0.0,
        days8To30Count: (j['8_30_days_count'] as num?)?.toInt() ?? 0,
        over30Days: (j['over_30_days'] as num?)?.toDouble() ?? 0.0,
        over30DaysCount: (j['over_30_days_count'] as num?)?.toInt() ?? 0,
      );
}

@immutable
class HeadOfficePulseModel {
  final double fundsSentToBranches;
  final double remittancesReceivedFromBranches;
  final int stockDispatchesCount;
  final int stockUnitsDispatched;
  final double stockDispatchValue;
  final int branchesEodClosed;
  final int branchesEodPending;
  final int totalOperationalBranches;
  final int pendingReversalsCount;

  const HeadOfficePulseModel({
    this.fundsSentToBranches = 0.0,
    this.remittancesReceivedFromBranches = 0.0,
    this.stockDispatchesCount = 0,
    this.stockUnitsDispatched = 0,
    this.stockDispatchValue = 0.0,
    this.branchesEodClosed = 0,
    this.branchesEodPending = 0,
    this.totalOperationalBranches = 0,
    this.pendingReversalsCount = 0,
  });

  factory HeadOfficePulseModel.fromJson(Map<String, dynamic> j) => HeadOfficePulseModel(
        fundsSentToBranches: (j['funds_sent_to_branches'] as num?)?.toDouble() ?? 0.0,
        remittancesReceivedFromBranches: (j['remittances_received_from_branches'] as num?)?.toDouble() ?? 0.0,
        stockDispatchesCount: (j['stock_dispatches_count'] as num?)?.toInt() ?? 0,
        stockUnitsDispatched: (j['stock_units_dispatched'] as num?)?.toInt() ?? 0,
        stockDispatchValue: (j['stock_dispatch_value'] as num?)?.toDouble() ?? 0.0,
        branchesEodClosed: (j['branches_eod_closed'] as num?)?.toInt() ?? 0,
        branchesEodPending: (j['branches_eod_pending'] as num?)?.toInt() ?? 0,
        totalOperationalBranches: (j['total_operational_branches'] as num?)?.toInt() ?? 0,
        pendingReversalsCount: (j['pending_reversals_count'] as num?)?.toInt() ?? 0,
      );
}

@immutable
class SystemTelemetryModel {
  final String projectionEngineStatus;
  final int pendingEventBacklog;
  final String offlineDeviceSyncStatus;
  final String databaseCluster;
  final String immutableAuditState;
  final int totalLedgerEntries;
  final double ledgerVariance;
  final bool ledgerBalanced;
  final double dbLatencyMs;
  final int pendingReversals;
  final int pendingLoans;
  final int pendingEod;

  const SystemTelemetryModel({
    this.projectionEngineStatus = 'Unavailable',
    this.pendingEventBacklog = 0,
    this.offlineDeviceSyncStatus = 'Unavailable',
    this.databaseCluster = 'Unavailable',
    this.immutableAuditState = 'Unavailable',
    this.totalLedgerEntries = 0,
    this.ledgerVariance = 0.0,
    this.ledgerBalanced = false,
    this.dbLatencyMs = 0.0,
    this.pendingReversals = 0,
    this.pendingLoans = 0,
    this.pendingEod = 0,
  });

  factory SystemTelemetryModel.fromJson(Map<String, dynamic> json) {
    final eng = json['engine_health'] as Map<String, dynamic>? ?? {};
    final q = json['queues'] as Map<String, dynamic>? ?? {};
    return SystemTelemetryModel(
      projectionEngineStatus: eng['projection_engine_status']?.toString() ?? 'Unavailable',
      pendingEventBacklog: (eng['pending_event_backlog'] as num?)?.toInt() ?? 0,
      offlineDeviceSyncStatus: eng['offline_device_sync_status']?.toString() ?? 'Unavailable',
      databaseCluster: eng['database_cluster']?.toString() ?? 'Unavailable',
      immutableAuditState: eng['immutable_audit_state']?.toString() ?? 'Unavailable',
      totalLedgerEntries: (eng['total_ledger_entries'] as num?)?.toInt() ?? 0,
      ledgerVariance: (eng['ledger_variance'] as num?)?.toDouble() ?? 0.0,
      ledgerBalanced: eng['ledger_balanced'] == true,
      dbLatencyMs: (eng['db_latency_ms'] as num?)?.toDouble() ?? 0.0,
      pendingReversals: (q['pending_reversals'] as num?)?.toInt() ?? 0,
      pendingLoans: (q['pending_loans'] as num?)?.toInt() ?? 0,
      pendingEod: (q['pending_eod'] as num?)?.toInt() ?? 0,
    );
  }
}

@immutable
class AdminOperationsSnapshotModel {
  final String businessDate;
  final String period;
  final AdminPeriodMetaModel periodMeta;
  final bool showBonusTargets;
  final bool canApproveReversals;
  final bool canManageBf;
  final AdminBonusTargetsModel? bonusTargets;
  final HeadOfficePulseModel headOfficePulse;
  final BusinessDateStatusModel businessDateStatus;
  final InstitutionalOverviewModel overview;
  final double vaultCashInCustody;
  final double bankCashInCustody;
  final double todayCollections;
  final double expectedRepayment;
  final double periodOverdue;
  final double overdueRecovered;
  final double todayDisbursements;
  final int todayDisbursedCount;
  final double todaySavingsDeposit;
  final double todaySavingsWithdrawal;
  final double todayNetSavings;
  final double collectionCompliancePct;
  final List<FinancialActivityDayModel> financialActivityWeek;
  final List<BranchPerformanceRowModel> branchPerformanceSummary;
  final List<BranchOperationalStatusModel> branchMatrix;
  final int pendingReversalsCount;
  final List<PendingReversalItemModel> pendingReversals;

  const AdminOperationsSnapshotModel({
    required this.businessDate,
    this.period = 'today',
    this.periodMeta = const AdminPeriodMetaModel(),
    this.showBonusTargets = false,
    this.canApproveReversals = false,
    this.canManageBf = false,
    this.bonusTargets,
    this.headOfficePulse = const HeadOfficePulseModel(),
    required this.businessDateStatus,
    required this.overview,
    required this.vaultCashInCustody,
    this.bankCashInCustody = 0.0,
    required this.todayCollections,
    this.expectedRepayment = 0.0,
    this.periodOverdue = 0.0,
    this.overdueRecovered = 0.0,
    required this.todayDisbursements,
    required this.todayDisbursedCount,
    required this.todaySavingsDeposit,
    required this.todaySavingsWithdrawal,
    required this.todayNetSavings,
    required this.collectionCompliancePct,
    required this.financialActivityWeek,
    required this.branchPerformanceSummary,
    required this.branchMatrix,
    required this.pendingReversalsCount,
    required this.pendingReversals,
  });

  factory AdminOperationsSnapshotModel.fromJson(Map<String, dynamic> json) {
    final liq = json['liquidity'] as Map<String, dynamic>? ?? {};
    final ac = json['action_center'] as Map<String, dynamic>? ?? {};
    final bds = json['business_date_status'] as Map<String, dynamic>? ?? {};
    final ov = json['overview'] as Map<String, dynamic>? ?? {};
    final pm = json['period_meta'] as Map<String, dynamic>? ?? {};
    final bt = json['bonus_targets'] as Map<String, dynamic>?;
    final hop = json['head_office_pulse'] as Map<String, dynamic>? ?? {};

    final bList = (json['branch_matrix'] as List<dynamic>? ?? [])
        .map((e) => BranchOperationalStatusModel.fromJson(e as Map<String, dynamic>))
        .toList();

    final rList = (ac['pending_reversals'] as List<dynamic>? ?? [])
        .map((e) => PendingReversalItemModel.fromJson(e as Map<String, dynamic>))
        .toList();

    final fawList = (json['financial_activity_week'] as List<dynamic>? ?? [])
        .map((e) => FinancialActivityDayModel.fromJson(e as Map<String, dynamic>))
        .toList();

    final bpsList = (json['branch_performance_summary'] as List<dynamic>? ?? [])
        .map((e) => BranchPerformanceRowModel.fromJson(e as Map<String, dynamic>))
        .toList();

    return AdminOperationsSnapshotModel(
      businessDate: json['business_date']?.toString() ?? '',
      period: json['period']?.toString() ?? 'today',
      periodMeta: AdminPeriodMetaModel.fromJson(pm),
      showBonusTargets: json['show_bonus_targets'] == true,
      canApproveReversals: json['can_approve_reversals'] == true,
      canManageBf: json['can_manage_bf'] == true,
      bonusTargets: (json['show_bonus_targets'] == true && bt != null) ? AdminBonusTargetsModel.fromJson(bt) : null,
      headOfficePulse: HeadOfficePulseModel.fromJson(hop),
      businessDateStatus: BusinessDateStatusModel.fromJson(bds),
      overview: InstitutionalOverviewModel.fromJson(ov),
      vaultCashInCustody: (liq['vault_cash_in_custody'] as num?)?.toDouble() ?? 0.0,
      bankCashInCustody: (liq['bank_cash_in_custody'] as num?)?.toDouble() ?? 0.0,
      todayCollections: (liq['today_collections'] as num?)?.toDouble() ?? 0.0,
      expectedRepayment: (liq['expected_repayment'] as num?)?.toDouble() ?? 0.0,
      periodOverdue: (liq['period_overdue'] as num?)?.toDouble() ?? 0.0,
      overdueRecovered: (liq['overdue_recovered'] as num?)?.toDouble() ?? 0.0,
      todayDisbursements: (liq['today_disbursements'] as num?)?.toDouble() ?? 0.0,
      todayDisbursedCount: (liq['today_disbursed_count'] as num?)?.toInt() ?? 0,
      todaySavingsDeposit: (liq['today_savings_deposit'] as num?)?.toDouble() ?? 0.0,
      todaySavingsWithdrawal: (liq['today_savings_withdrawal'] as num?)?.toDouble() ?? 0.0,
      todayNetSavings: (liq['today_net_savings'] as num?)?.toDouble() ?? 0.0,
      collectionCompliancePct: (liq['collection_compliance_pct'] as num?)?.toDouble() ?? 0.0,
      financialActivityWeek: fawList,
      branchPerformanceSummary: bpsList,
      branchMatrix: bList,
      pendingReversalsCount: (ac['pending_reversals_count'] as num?)?.toInt() ?? rList.length,
      pendingReversals: rList,
    );
  }
}

@immutable
class BranchOperationalStatusModel {
  final String branchId;
  final String branchName;
  final String branchCode;
  final String managerName;
  final String operationalStatus;
  final double vaultCash;
  final double bankCash;
  final double todayCollected;
  final bool isHeadOffice;

  const BranchOperationalStatusModel({
    required this.branchId,
    required this.branchName,
    required this.branchCode,
    required this.managerName,
    required this.operationalStatus,
    required this.vaultCash,
    this.bankCash = 0.0,
    required this.todayCollected,
    this.isHeadOffice = false,
  });

  factory BranchOperationalStatusModel.fromJson(Map<String, dynamic> json) {
    final name = json['branch_name']?.toString() ?? 'Branch';
    final isHo = json['is_head_office'] as bool? ??
        (name.trim().toLowerCase().contains('head office') || name.trim().toLowerCase().contains('headquarters'));
    return BranchOperationalStatusModel(
      branchId: json['branch_id']?.toString() ?? '',
      branchName: name,
      branchCode: json['branch_code']?.toString() ?? '',
      managerName: json['manager_name']?.toString() ?? 'Unassigned',
      operationalStatus: json['operational_status']?.toString() ?? 'UNVERIFIED',
      vaultCash: (json['vault_cash'] as num?)?.toDouble() ?? 0.0,
      bankCash: (json['bank_cash'] as num?)?.toDouble() ?? 0.0,
      todayCollected: (json['today_collected'] as num?)?.toDouble() ?? 0.0,
      isHeadOffice: isHo,
    );
  }
}

@immutable
class PendingReversalItemModel {
  final String requestId;
  final String branchName;
  final String recordType;
  final String recordId;
  final String reason;
  final String requestedBy;
  final String createdAt;

  const PendingReversalItemModel({
    required this.requestId,
    required this.branchName,
    required this.recordType,
    required this.recordId,
    required this.reason,
    required this.requestedBy,
    required this.createdAt,
  });

  factory PendingReversalItemModel.fromJson(Map<String, dynamic> json) {
    return PendingReversalItemModel(
      requestId: json['request_id']?.toString() ?? '',
      branchName: json['branch_name']?.toString() ?? 'Branch',
      recordType: json['record_type']?.toString() ?? 'Transaction',
      recordId: json['record_id']?.toString() ?? '',
      reason: json['reason']?.toString() ?? 'Correction needed',
      requestedBy: json['requested_by']?.toString() ?? 'Officer',
      createdAt: json['created_at']?.toString() ?? '',
    );
  }
}

@immutable
class AreaPerformanceItemModel {
  final int rank;
  final String areaName;
  final String areaManagerName;
  final int branchCount;
  final int zeroOverdueBranchesCount;
  final double disbPrincipal;
  final int disbCount;
  final double expectedRepayment;
  final double collectedAmount;
  final double collectionRatePct;
  final double compliancePct;
  final double activeCreditBook;
  final int activeLoansCount;
  final double overdueAmount;
  final double parPct;
  final int defaultersCount;
  final double overdueRecovered;
  final double recoveryRatePct;
  final String preventionTier;
  final bool zeroOverdueChampion;
  final int newMembersRegistered;
  final int closedMembers;
  final int netMemberGrowth;
  final double netSavingsBalance;
  final double periodNetSavings;
  final int assetsSoldUnits;
  final double assetsSoldValue;
  final double vaultCash;
  final double bankCash;
  final double compositeScore;
  final ScorecardBreakdownModel scorecard;

  const AreaPerformanceItemModel({
    required this.rank,
    required this.areaName,
    this.areaManagerName = 'Unassigned',
    this.branchCount = 0,
    this.zeroOverdueBranchesCount = 0,
    this.disbPrincipal = 0.0,
    this.disbCount = 0,
    this.expectedRepayment = 0.0,
    this.collectedAmount = 0.0,
    this.collectionRatePct = 0.0,
    this.compliancePct = 0.0,
    this.activeCreditBook = 0.0,
    this.activeLoansCount = 0,
    this.overdueAmount = 0.0,
    this.parPct = 0.0,
    this.defaultersCount = 0,
    this.overdueRecovered = 0.0,
    this.recoveryRatePct = 0.0,
    this.preventionTier = '',
    this.zeroOverdueChampion = false,
    this.newMembersRegistered = 0,
    this.closedMembers = 0,
    this.netMemberGrowth = 0,
    this.netSavingsBalance = 0.0,
    this.periodNetSavings = 0.0,
    this.assetsSoldUnits = 0,
    this.assetsSoldValue = 0.0,
    this.vaultCash = 0.0,
    this.bankCash = 0.0,
    this.compositeScore = 0.0,
    this.scorecard = const ScorecardBreakdownModel(),
  });

  factory AreaPerformanceItemModel.fromJson(Map<String, dynamic> j) => AreaPerformanceItemModel(
        rank: (j['rank'] as num?)?.toInt() ?? 0,
        areaName: j['area_name']?.toString() ?? 'Assigned Region',
        areaManagerName: j['area_manager_name']?.toString() ?? 'Unassigned',
        branchCount: (j['branch_count'] as num?)?.toInt() ?? 0,
        zeroOverdueBranchesCount: (j['zero_overdue_branches_count'] as num?)?.toInt() ?? 0,
        disbPrincipal: (j['disb_principal'] as num?)?.toDouble() ?? 0.0,
        disbCount: (j['disb_count'] as num?)?.toInt() ?? 0,
        expectedRepayment: (j['expected_repayment'] as num?)?.toDouble() ?? 0.0,
        collectedAmount: (j['collected_amount'] as num?)?.toDouble() ?? 0.0,
        collectionRatePct: (j['collection_rate_pct'] as num?)?.toDouble() ?? 0.0,
        compliancePct: (j['compliance_pct'] as num?)?.toDouble() ?? 0.0,
        activeCreditBook: (j['active_credit_book'] as num?)?.toDouble() ?? 0.0,
        activeLoansCount: (j['active_loans_count'] as num?)?.toInt() ?? 0,
        overdueAmount: (j['overdue_amount'] as num?)?.toDouble() ?? 0.0,
        parPct: (j['par_pct'] as num?)?.toDouble() ?? 0.0,
        defaultersCount: (j['defaulters_count'] as num?)?.toInt() ?? 0,
        overdueRecovered: (j['overdue_recovered'] as num?)?.toDouble() ?? 0.0,
        recoveryRatePct: (j['recovery_rate_pct'] as num?)?.toDouble() ?? 0.0,
        preventionTier: j['prevention_tier']?.toString() ?? '',
        zeroOverdueChampion: j['zero_overdue_champion'] == true,
        newMembersRegistered: (j['new_members_registered'] as num?)?.toInt() ?? 0,
        closedMembers: (j['closed_members'] as num?)?.toInt() ?? 0,
        netMemberGrowth: (j['net_member_growth'] as num?)?.toInt() ?? 0,
        netSavingsBalance: (j['net_savings_balance'] as num?)?.toDouble() ?? 0.0,
        periodNetSavings: (j['period_net_savings'] as num?)?.toDouble() ?? 0.0,
        assetsSoldUnits: (j['assets_sold_units'] as num?)?.toInt() ?? 0,
        assetsSoldValue: (j['assets_sold_value'] as num?)?.toDouble() ?? 0.0,
        vaultCash: (j['vault_cash'] as num?)?.toDouble() ?? 0.0,
        bankCash: (j['bank_cash'] as num?)?.toDouble() ?? 0.0,
        compositeScore: (j['composite_score'] as num?)?.toDouble() ?? 0.0,
        scorecard: ScorecardBreakdownModel.fromJson(j['scorecard'] as Map<String, dynamic>? ?? const {}),
      );
}

@immutable
class InstitutionPerformanceModel {
  final int year;
  final int month;
  final String period;
  final AdminPeriodMetaModel periodMeta;
  final bool showBonusTargets;
  final AdminBonusTargetsModel? targets;
  final List<AreaPerformanceItemModel> areaRankings;
  final List<BranchPerformanceItemModel> branchRankings;
  final List<OfficerPerformanceItemModel> officerRankings;
  final PerformanceSummaryModel summary;

  const InstitutionPerformanceModel({
    required this.year,
    this.month = 1,
    this.period = 'ytd',
    this.periodMeta = const AdminPeriodMetaModel(),
    this.showBonusTargets = false,
    this.targets,
    this.areaRankings = const [],
    required this.branchRankings,
    required this.officerRankings,
    required this.summary,
  });

  factory InstitutionPerformanceModel.fromJson(Map<String, dynamic> json) {
    final ap = json['area_performance'] as Map<String, dynamic>? ?? {};
    final bp = json['branch_performance'] as Map<String, dynamic>? ?? {};
    final op = json['officer_performance'] as Map<String, dynamic>? ?? {};
    final showBonus = json['show_bonus_targets'] == true;
    final rawTargets = json['targets'] as Map<String, dynamic>?;

    final aList = (ap['rankings'] as List<dynamic>? ?? json['area_rankings'] as List<dynamic>? ?? [])
        .map((e) => AreaPerformanceItemModel.fromJson(e as Map<String, dynamic>))
        .toList();

    final bList = (bp['rankings'] as List<dynamic>? ?? json['branch_rankings'] as List<dynamic>? ?? [])
        .map((e) => BranchPerformanceItemModel.fromJson(e as Map<String, dynamic>))
        .toList();

    final oList = (op['rankings'] as List<dynamic>? ?? json['officer_rankings'] as List<dynamic>? ?? [])
        .map((e) => OfficerPerformanceItemModel.fromJson(e as Map<String, dynamic>))
        .toList();

    final sumMap = bp['summary'] as Map<String, dynamic>? ?? json['summary'] as Map<String, dynamic>? ?? {};

    return InstitutionPerformanceModel(
      year: (json['year'] as num?)?.toInt() ?? DateTime.now().year,
      month: (json['month'] as num?)?.toInt() ?? DateTime.now().month,
      period: json['period']?.toString() ?? 'ytd',
      periodMeta: AdminPeriodMetaModel.fromJson(json['period_meta'] as Map<String, dynamic>? ?? const {}),
      showBonusTargets: showBonus,
      targets: (showBonus && rawTargets != null) ? AdminBonusTargetsModel.fromJson(rawTargets) : null,
      areaRankings: aList,
      branchRankings: bList,
      officerRankings: oList,
      summary: PerformanceSummaryModel.fromJson(sumMap),
    );
  }
}

@immutable
class PerformanceSummaryModel {
  final double totalDisbursedYtd;
  final int totalDisbursedCount;
  final double totalExpectedRepayment;
  final double totalCollected;
  final double totalOverdueRecoveredYtd;
  final int totalActiveBorrowers;
  final int totalRegisteredClients;
  final int totalActiveLoans;
  final double totalActiveCredit;
  final double totalOpenRemainingBalance;
  final double totalNetSavings;
  final double totalPeriodNetSavings;
  final int totalNewMembersRegistered;
  final int totalClosedMembers;
  final int totalNetMemberGrowth;
  final int totalAssetsSoldUnits;
  final double totalAssetsSoldValue;
  final int totalFullCompletionsCount;
  final double totalFullCompletionsAmount;
  final int branchesBonusQualified;
  final double branchPeriodTarget;
  final double branchMonthlyTarget;
  final double totalOverdue;
  final double averagePar;

  const PerformanceSummaryModel({
    this.totalDisbursedYtd = 0.0,
    this.totalDisbursedCount = 0,
    this.totalExpectedRepayment = 0.0,
    this.totalCollected = 0.0,
    this.totalOverdueRecoveredYtd = 0.0,
    this.totalActiveBorrowers = 0,
    this.totalRegisteredClients = 0,
    this.totalActiveLoans = 0,
    this.totalActiveCredit = 0.0,
    this.totalOpenRemainingBalance = 0.0,
    this.totalNetSavings = 0.0,
    this.totalPeriodNetSavings = 0.0,
    this.totalNewMembersRegistered = 0,
    this.totalClosedMembers = 0,
    this.totalNetMemberGrowth = 0,
    this.totalAssetsSoldUnits = 0,
    this.totalAssetsSoldValue = 0.0,
    this.totalFullCompletionsCount = 0,
    this.totalFullCompletionsAmount = 0.0,
    this.branchesBonusQualified = 0,
    this.branchPeriodTarget = 20000000.0,
    this.branchMonthlyTarget = 20000000.0,
    this.totalOverdue = 0.0,
    this.averagePar = 0.0,
  });

  factory PerformanceSummaryModel.fromJson(Map<String, dynamic> json) {
    return PerformanceSummaryModel(
      totalDisbursedYtd: (json['total_disbursed_ytd'] as num?)?.toDouble() ?? 0.0,
      totalDisbursedCount: (json['total_disbursed_count'] as num?)?.toInt() ?? 0,
      totalExpectedRepayment: (json['total_expected_repayment'] as num?)?.toDouble() ?? 0.0,
      totalCollected: (json['total_collected'] as num?)?.toDouble() ?? 0.0,
      totalOverdueRecoveredYtd: (json['total_overdue_recovered_ytd'] as num?)?.toDouble() ?? 0.0,
      totalActiveBorrowers: (json['total_active_borrowers'] as num?)?.toInt() ?? 0,
      totalRegisteredClients: (json['total_registered_clients'] as num?)?.toInt() ?? 0,
      totalActiveLoans: (json['total_active_loans'] as num?)?.toInt() ?? 0,
      totalActiveCredit: (json['total_active_credit'] as num?)?.toDouble() ?? 0.0,
      totalOpenRemainingBalance: (json['total_open_remaining_balance'] as num?)?.toDouble() ?? 0.0,
      totalNetSavings: (json['total_net_savings'] as num?)?.toDouble() ?? 0.0,
      totalPeriodNetSavings: (json['total_period_net_savings'] as num?)?.toDouble() ?? 0.0,
      totalNewMembersRegistered: (json['total_new_members_registered'] as num?)?.toInt() ?? 0,
      totalClosedMembers: (json['total_closed_members'] as num?)?.toInt() ?? 0,
      totalNetMemberGrowth: (json['total_net_member_growth'] as num?)?.toInt() ?? 0,
      totalAssetsSoldUnits: (json['total_assets_sold_units'] as num?)?.toInt() ?? 0,
      totalAssetsSoldValue: (json['total_assets_sold_value'] as num?)?.toDouble() ?? 0.0,
      totalFullCompletionsCount: (json['total_full_completions_count'] ?? json['total_full_payoffs_count'] as num?)?.toInt() ?? 0,
      totalFullCompletionsAmount: (json['total_full_completions_amount'] ?? json['total_full_payoffs_amount'] as num?)?.toDouble() ?? 0.0,
      branchesBonusQualified: (json['branches_bonus_qualified'] as num?)?.toInt() ?? 0,
      branchPeriodTarget: (json['branch_period_target'] as num?)?.toDouble() ?? 20000000.0,
      branchMonthlyTarget: (json['branch_monthly_target'] as num?)?.toDouble() ?? 20000000.0,
      totalOverdue: (json['total_overdue'] as num?)?.toDouble() ?? 0.0,
      averagePar: (json['average_par'] as num?)?.toDouble() ?? 0.0,
    );
  }
}

@immutable
class BranchPerformanceItemModel {
  final int rank;
  final String branchId;
  final String branchName;
  final String branchCode;
  final String areaName;
  final String bmName;
  final double disbPrincipal;
  final int disbCount;
  final double disbursementTarget;
  final double monthlyTarget;
  final double targetAchievementPct;
  final bool bonusQualified;
  final int monthsBonusMet;
  final int totalRegisteredClients;
  final int activeMembers;
  final int activeLoansCount;
  final double activeCreditBook;
  final double openRemainingBalance;
  final int newMembersRegistered;
  final int closedMembers;
  final int netMemberGrowth;
  final double expectedRepayment;
  final double periodNewOverdues;
  final double parPct;
  final double overdueAmount;
  final int overdueLoansCount;
  final int defaultersCount;
  final double overdueRecovered;
  final int recoveriesCount;
  final int fullRecoveriesCount;
  final double recoveryRatePct;
  final double collectedAmount;
  final double compliancePct;
  final double vaultCash;
  final double bankCash;
  final double netSavingsBalance;
  final double periodNetSavings;
  final int assetsSoldUnits;
  final double assetsSoldValue;
  final int fullCompletionsCount;
  final double fullCompletionsAmount;
  final double excessCashCollected;
  final String topOfficerName;
  final double compositeScore;
  final String preventionTier;
  final bool zeroOverdueChampion;
  final ScorecardBreakdownModel scorecard;

  const BranchPerformanceItemModel({
    required this.rank,
    required this.branchId,
    required this.branchName,
    required this.branchCode,
    this.areaName = 'Assigned Region',
    required this.bmName,
    required this.disbPrincipal,
    required this.disbCount,
    this.disbursementTarget = 20000000.0,
    this.monthlyTarget = 20000000.0,
    this.targetAchievementPct = 0.0,
    this.bonusQualified = false,
    this.monthsBonusMet = 0,
    this.totalRegisteredClients = 0,
    required this.activeMembers,
    this.activeLoansCount = 0,
    required this.activeCreditBook,
    this.openRemainingBalance = 0.0,
    this.newMembersRegistered = 0,
    this.closedMembers = 0,
    this.netMemberGrowth = 0,
    this.expectedRepayment = 0.0,
    this.periodNewOverdues = 0.0,
    required this.parPct,
    required this.overdueAmount,
    this.overdueLoansCount = 0,
    required this.defaultersCount,
    required this.overdueRecovered,
    required this.recoveriesCount,
    required this.fullRecoveriesCount,
    required this.recoveryRatePct,
    required this.collectedAmount,
    required this.compliancePct,
    required this.vaultCash,
    this.bankCash = 0.0,
    this.netSavingsBalance = 0.0,
    this.periodNetSavings = 0.0,
    this.assetsSoldUnits = 0,
    this.assetsSoldValue = 0.0,
    this.fullCompletionsCount = 0,
    this.fullCompletionsAmount = 0.0,
    this.excessCashCollected = 0.0,
    this.topOfficerName = 'Lead Officer',
    required this.compositeScore,
    this.preventionTier = '',
    this.zeroOverdueChampion = false,
    required this.scorecard,
  });

  factory BranchPerformanceItemModel.fromJson(Map<String, dynamic> json) {
    return BranchPerformanceItemModel(
      rank: (json['rank'] as num?)?.toInt() ?? 0,
      branchId: json['branch_id']?.toString() ?? '',
      branchName: json['branch_name']?.toString() ?? 'Branch',
      branchCode: json['branch_code']?.toString() ?? '',
      areaName: json['area_name']?.toString() ?? 'Assigned Region',
      bmName: json['bm_name']?.toString() ?? 'Manager',
      disbPrincipal: (json['disb_principal'] as num?)?.toDouble() ?? 0.0,
      disbCount: (json['disb_count'] as num?)?.toInt() ?? 0,
      disbursementTarget: (json['disbursement_target'] as num?)?.toDouble() ?? 20000000.0,
      monthlyTarget: (json['monthly_target'] as num?)?.toDouble() ?? 20000000.0,
      targetAchievementPct: (json['target_achievement_pct'] as num?)?.toDouble() ?? 0.0,
      bonusQualified: json['bonus_qualified'] == true,
      monthsBonusMet: (json['months_bonus_met'] as num?)?.toInt() ?? 0,
      totalRegisteredClients: (json['total_registered_clients'] as num?)?.toInt() ?? 0,
      activeMembers: (json['active_members'] as num?)?.toInt() ?? 0,
      activeLoansCount: (json['active_loans_count'] as num?)?.toInt() ?? 0,
      activeCreditBook: (json['active_credit_book'] as num?)?.toDouble() ?? 0.0,
      openRemainingBalance: (json['open_remaining_balance'] as num?)?.toDouble() ?? 0.0,
      newMembersRegistered: (json['new_members_registered'] as num?)?.toInt() ?? 0,
      closedMembers: (json['closed_members'] as num?)?.toInt() ?? 0,
      netMemberGrowth: (json['net_member_growth'] as num?)?.toInt() ?? 0,
      expectedRepayment: (json['expected_repayment'] as num?)?.toDouble() ?? 0.0,
      periodNewOverdues: (json['period_new_overdues'] as num?)?.toDouble() ?? 0.0,
      parPct: (json['par_pct'] as num?)?.toDouble() ?? 0.0,
      overdueAmount: (json['overdue_amount'] as num?)?.toDouble() ?? 0.0,
      overdueLoansCount: (json['overdue_loans_count'] as num?)?.toInt() ?? 0,
      defaultersCount: (json['defaulters_count'] as num?)?.toInt() ?? 0,
      overdueRecovered: (json['overdue_recovered'] as num?)?.toDouble() ?? 0.0,
      recoveriesCount: (json['recoveries_count'] as num?)?.toInt() ?? 0,
      fullRecoveriesCount: (json['full_recoveries_count'] as num?)?.toInt() ?? 0,
      recoveryRatePct: (json['recovery_rate_pct'] as num?)?.toDouble() ?? 0.0,
      collectedAmount: (json['collected_amount'] as num?)?.toDouble() ?? 0.0,
      compliancePct: (json['compliance_pct'] as num?)?.toDouble() ?? 0.0,
      vaultCash: (json['vault_cash'] as num?)?.toDouble() ?? 0.0,
      bankCash: (json['bank_cash'] as num?)?.toDouble() ?? 0.0,
      netSavingsBalance: (json['net_savings_balance'] as num?)?.toDouble() ?? 0.0,
      periodNetSavings: (json['period_net_savings'] as num?)?.toDouble() ?? 0.0,
      assetsSoldUnits: (json['assets_sold_units'] as num?)?.toInt() ?? 0,
      assetsSoldValue: (json['assets_sold_value'] as num?)?.toDouble() ?? 0.0,
      fullCompletionsCount: (json['full_completions_count'] ?? json['full_payoffs_count'] as num?)?.toInt() ?? 0,
      fullCompletionsAmount: (json['full_completions_amount'] ?? json['full_payoffs_amount'] as num?)?.toDouble() ?? 0.0,
      excessCashCollected: (json['excess_cash_collected'] as num?)?.toDouble() ?? 0.0,
      topOfficerName: json['top_officer_name']?.toString() ?? 'Lead Officer',
      compositeScore: (json['composite_score'] as num?)?.toDouble() ?? 0.0,
      preventionTier: json['prevention_tier']?.toString() ?? '',
      zeroOverdueChampion: json['zero_overdue_champion'] == true,
      scorecard: ScorecardBreakdownModel.fromJson(json['scorecard'] as Map<String, dynamic>? ?? {}),
    );
  }
}

@immutable
class ScorecardBreakdownModel {
  final double disbursementScore; // Max 25 pts (peer-based)
  final double overdueRecoveryScore; // Max 25 pts (clean period-end = 25/25; unrecovered capped 18/25)
  final double collectionsScore; // Max 20 pts (Actual vs Expected)
  final double portfolioGrowthScore; // Max 15 pts (Net Member Growth)
  final double netSavingsScore; // Max 5 pts
  final double assetSalesScore; // Max 5 pts
  final double savingsAssetsScore; // Max 10 pts
  final double clientComplianceScore; // Max 5 pts (lowest weight)
  final double delinquencyControlScore;
  final double capitalDeploymentScore;
  final double repaymentComplianceScore;
  final double borrowerOutreachScore;
  final double vaultDisciplineScore;
  final double compositeScore;

  const ScorecardBreakdownModel({
    this.disbursementScore = 0.0,
    this.overdueRecoveryScore = 0.0,
    this.collectionsScore = 0.0,
    this.portfolioGrowthScore = 0.0,
    this.netSavingsScore = 0.0,
    this.assetSalesScore = 0.0,
    this.savingsAssetsScore = 0.0,
    this.clientComplianceScore = 0.0,
    this.delinquencyControlScore = 0.0,
    this.capitalDeploymentScore = 0.0,
    this.repaymentComplianceScore = 0.0,
    this.borrowerOutreachScore = 0.0,
    this.vaultDisciplineScore = 0.0,
    this.compositeScore = 0.0,
  });

  factory ScorecardBreakdownModel.fromJson(Map<String, dynamic> json) {
    final disb = (json['disbursement_score'] ?? json['capital_deployment_score'] as num?)?.toDouble() ?? 0.0;
    final growth = (json['portfolio_growth_score'] ?? json['borrower_outreach_score'] as num?)?.toDouble() ?? 0.0;
    final comply = (json['client_compliance_score'] ?? json['repayment_compliance_score'] as num?)?.toDouble() ?? 0.0;
    final netSav = (json['net_savings_score'] as num?)?.toDouble() ?? 0.0;
    final assets = (json['asset_sales_score'] as num?)?.toDouble() ?? 0.0;
    return ScorecardBreakdownModel(
      disbursementScore: disb,
      overdueRecoveryScore: (json['overdue_recovery_score'] as num?)?.toDouble() ?? 0.0,
      collectionsScore: (json['collections_score'] as num?)?.toDouble() ?? 0.0,
      portfolioGrowthScore: growth,
      netSavingsScore: netSav,
      assetSalesScore: assets,
      savingsAssetsScore: (json['savings_assets_score'] as num?)?.toDouble() ?? (netSav + assets),
      clientComplianceScore: comply,
      delinquencyControlScore: (json['delinquency_control_score'] as num?)?.toDouble() ?? 0.0,
      capitalDeploymentScore: (json['capital_deployment_score'] as num?)?.toDouble() ?? disb,
      repaymentComplianceScore: (json['repayment_compliance_score'] as num?)?.toDouble() ?? comply,
      borrowerOutreachScore: (json['borrower_outreach_score'] as num?)?.toDouble() ?? growth,
      vaultDisciplineScore: (json['vault_discipline_score'] as num?)?.toDouble() ?? 0.0,
      compositeScore: (json['composite_score'] as num?)?.toDouble() ?? 0.0,
    );
  }
}

@immutable
class OfficerPerformanceItemModel {
  final int rank;
  final String officerId;
  final String officerName;
  final String officerUsername;
  final String branchId;
  final String branchName;
  final int totalClients;
  final int activeClients;
  final int activeLoansCount;
  final double activeCredit;
  final double disbPrincipal;
  final int disbCount;
  final double disbursementTarget;
  final double monthlyTarget;
  final double targetAchievementPct;
  final bool bonusQualified;
  final int monthsBonusMet;
  final int newMembersRegistered;
  final int closedMembers;
  final int netMemberGrowth;
  final int assetsSoldUnits;
  final double assetsSoldValue;
  final double periodNetSavings;
  final double overdueAmount;
  final double parPct;
  final int defaultersCount;
  final double overdueRecovered;
  final int fullRecoveriesCount;
  final double collectedAmount;
  final double expectedRepayment;
  final double compliancePct;
  final double compositeScore;
  final int recoveriesCount;
  final double recoveryRatePct;
  final String preventionTier;
  final bool zeroOverdueChampion;
  final ScorecardBreakdownModel scorecard;

  const OfficerPerformanceItemModel({
    required this.rank,
    required this.officerId,
    required this.officerName,
    required this.officerUsername,
    required this.branchId,
    required this.branchName,
    this.totalClients = 0,
    required this.activeClients,
    this.activeLoansCount = 0,
    required this.activeCredit,
    required this.disbPrincipal,
    required this.disbCount,
    this.disbursementTarget = 5000000.0,
    this.monthlyTarget = 5000000.0,
    this.targetAchievementPct = 0.0,
    this.bonusQualified = false,
    this.monthsBonusMet = 0,
    this.newMembersRegistered = 0,
    this.closedMembers = 0,
    this.netMemberGrowth = 0,
    this.assetsSoldUnits = 0,
    this.assetsSoldValue = 0.0,
    this.periodNetSavings = 0.0,
    required this.overdueAmount,
    required this.parPct,
    required this.defaultersCount,
    required this.overdueRecovered,
    required this.fullRecoveriesCount,
    required this.collectedAmount,
    this.expectedRepayment = 0.0,
    required this.compliancePct,
    required this.compositeScore,
    this.recoveriesCount = 0,
    this.recoveryRatePct = 0.0,
    this.preventionTier = '',
    this.zeroOverdueChampion = false,
    this.scorecard = const ScorecardBreakdownModel(),
  });

  factory OfficerPerformanceItemModel.fromJson(Map<String, dynamic> json) {
    return OfficerPerformanceItemModel(
      rank: (json['rank'] as num?)?.toInt() ?? 0,
      officerId: json['officer_id']?.toString() ?? '',
      officerName: json['officer_name']?.toString() ?? 'Officer',
      officerUsername: json['officer_username']?.toString() ?? 'CO',
      branchId: json['branch_id']?.toString() ?? '',
      branchName: json['branch_name']?.toString() ?? 'Branch',
      totalClients: (json['total_clients'] as num?)?.toInt() ?? 0,
      activeClients: (json['active_clients'] as num?)?.toInt() ?? 0,
      activeLoansCount: (json['active_loans_count'] as num?)?.toInt() ?? 0,
      activeCredit: (json['active_credit'] as num?)?.toDouble() ?? 0.0,
      disbPrincipal: (json['disb_principal'] as num?)?.toDouble() ?? 0.0,
      disbCount: (json['disb_count'] as num?)?.toInt() ?? 0,
      disbursementTarget: (json['disbursement_target'] as num?)?.toDouble() ?? 5000000.0,
      monthlyTarget: (json['monthly_target'] as num?)?.toDouble() ?? 5000000.0,
      targetAchievementPct: (json['target_achievement_pct'] as num?)?.toDouble() ?? 0.0,
      bonusQualified: json['bonus_qualified'] == true,
      monthsBonusMet: (json['months_bonus_met'] as num?)?.toInt() ?? 0,
      newMembersRegistered: (json['new_members_registered'] as num?)?.toInt() ?? 0,
      closedMembers: (json['closed_members'] as num?)?.toInt() ?? 0,
      netMemberGrowth: (json['net_member_growth'] as num?)?.toInt() ?? 0,
      assetsSoldUnits: (json['assets_sold_units'] as num?)?.toInt() ?? 0,
      assetsSoldValue: (json['assets_sold_value'] as num?)?.toDouble() ?? 0.0,
      periodNetSavings: (json['period_net_savings'] as num?)?.toDouble() ?? 0.0,
      overdueAmount: (json['overdue_amount'] as num?)?.toDouble() ?? 0.0,
      parPct: (json['par_pct'] as num?)?.toDouble() ?? 0.0,
      defaultersCount: (json['defaulters_count'] as num?)?.toInt() ?? 0,
      overdueRecovered: (json['overdue_recovered'] as num?)?.toDouble() ?? 0.0,
      fullRecoveriesCount: (json['full_recoveries_count'] as num?)?.toInt() ?? 0,
      collectedAmount: (json['collected_amount'] as num?)?.toDouble() ?? 0.0,
      expectedRepayment: (json['expected_repayment'] as num?)?.toDouble() ?? 0.0,
      compliancePct: (json['compliance_pct'] as num?)?.toDouble() ?? 0.0,
      compositeScore: (json['composite_score'] as num?)?.toDouble() ?? 0.0,
      recoveriesCount: (json['recoveries_count'] as num?)?.toInt() ?? 0,
      recoveryRatePct: (json['recovery_rate_pct'] as num?)?.toDouble() ?? 0.0,
      preventionTier: json['prevention_tier']?.toString() ?? '',
      zeroOverdueChampion: json['zero_overdue_champion'] == true,
      scorecard: ScorecardBreakdownModel.fromJson(json['scorecard'] as Map<String, dynamic>? ?? {}),
    );
  }
}

@immutable
class AdminRiskHealthModel {
  final String period;
  final AdminPeriodMetaModel periodMeta;
  final double parPct;
  final double totalActiveCredit;
  final int activeLoansCount;
  final double totalOverdueAmount;
  final int overdueLoansCount;
  final int defaultersCount;
  final int zeroOverdueBranchesCount;
  final int atRiskBranchesCount;
  final AdminAgingBucketsModel agingBuckets;
  final double totalOverdueRecovered;
  final int recoveryEventsCount;
  final int fullClientRestorations;
  final double recoveryRatePct;
  final double fullCompletionsAmount;
  final int fullCompletionsCount;
  final double excessCashCollected;
  final int excessEventsCount;

  const AdminRiskHealthModel({
    this.period = 'ytd',
    this.periodMeta = const AdminPeriodMetaModel(),
    required this.parPct,
    required this.totalActiveCredit,
    this.activeLoansCount = 0,
    this.totalOverdueAmount = 0.0,
    this.overdueLoansCount = 0,
    this.defaultersCount = 0,
    this.zeroOverdueBranchesCount = 0,
    this.atRiskBranchesCount = 0,
    this.agingBuckets = const AdminAgingBucketsModel(),
    required this.totalOverdueRecovered,
    required this.recoveryEventsCount,
    required this.fullClientRestorations,
    this.recoveryRatePct = 0.0,
    required this.fullCompletionsAmount,
    required this.fullCompletionsCount,
    required this.excessCashCollected,
    this.excessEventsCount = 0,
  });

  factory AdminRiskHealthModel.fromJson(Map<String, dynamic> json) {
    final ri = json['risk_indicators'] as Map<String, dynamic>? ?? {};
    final rec = ri['recovery_overview'] as Map<String, dynamic>? ?? {};
    final set = ri['settlement_overview'] as Map<String, dynamic>? ?? {};
    final pm = json['period_meta'] as Map<String, dynamic>? ?? {};

    return AdminRiskHealthModel(
      period: json['period']?.toString() ?? 'ytd',
      periodMeta: AdminPeriodMetaModel.fromJson(pm),
      parPct: (ri['par_pct'] as num?)?.toDouble() ?? 0.0,
      totalActiveCredit: (ri['total_active_credit'] as num?)?.toDouble() ?? 0.0,
      activeLoansCount: (ri['active_loans_count'] as num?)?.toInt() ?? 0,
      totalOverdueAmount: (ri['total_overdue_amount'] as num?)?.toDouble() ?? 0.0,
      overdueLoansCount: (ri['overdue_loans_count'] as num?)?.toInt() ?? 0,
      defaultersCount: (ri['defaulters_count'] as num?)?.toInt() ?? 0,
      zeroOverdueBranchesCount: (ri['zero_overdue_branches_count'] as num?)?.toInt() ?? 0,
      atRiskBranchesCount: (ri['at_risk_branches_count'] as num?)?.toInt() ?? 0,
      agingBuckets: AdminAgingBucketsModel.fromJson(ri['aging_buckets'] as Map<String, dynamic>? ?? const {}),
      totalOverdueRecovered: (rec['total_overdue_recovered'] as num?)?.toDouble() ?? 0.0,
      recoveryEventsCount: (rec['recovery_events_count'] as num?)?.toInt() ?? 0,
      fullClientRestorations: (rec['full_client_restorations'] as num?)?.toInt() ?? 0,
      recoveryRatePct: (rec['recovery_rate_pct'] as num?)?.toDouble() ?? 0.0,
      fullCompletionsAmount: (set['full_completions_amount'] ?? set['full_payoffs_settled_amount'] as num?)?.toDouble() ?? 0.0,
      fullCompletionsCount: (set['full_completions_count'] ?? set['full_payoff_count'] as num?)?.toInt() ?? 0,
      excessCashCollected: (set['excess_cash_collected'] as num?)?.toDouble() ?? 0.0,
      excessEventsCount: (set['excess_events_count'] as num?)?.toInt() ?? 0,
    );
  }
}

@immutable
class BusinessDateStatusModel {
  final bool isWorkingDay;
  final String statusReason;
  final String nextWorkingDay;

  const BusinessDateStatusModel({
    required this.isWorkingDay,
    required this.statusReason,
    required this.nextWorkingDay,
  });

  factory BusinessDateStatusModel.fromJson(Map<String, dynamic> json) {
    return BusinessDateStatusModel(
      isWorkingDay: json['is_working_day'] as bool? ?? false,
      statusReason: json['status_reason']?.toString() ?? '',
      nextWorkingDay: json['next_working_day']?.toString() ?? '',
    );
  }
}

@immutable
class InstitutionalOverviewModel {
  final int totalClientsCount;
  final String totalClientsDisplay;
  final int activeBranchesCount;
  final double totalPortfolio;
  final double openRemainingBalance;
  final int activeLoansCount;
  final int defaulterLoansCount;
  final int openLoansCount;
  final double todayCollections;
  final double expectedRepayment;
  final double actualCollection;
  final double periodOverdue;
  final double overdueExposure;
  final double parPct;
  final double overdueRecovered;
  final double recoveryRatePct;
  final double netSavings;
  final double totalActiveSavingsBook;
  final double disbursementsAmount;
  final int disbursementsCount;
  final double disbursedToday;
  final int disbursedTodayCount;
  final double disbursedMonth;
  final int disbursedMonthCount;
  final double disbursedYtd;
  final int disbursedYtdCount;
  final int assetSalesUnits;
  final double assetSalesValue;
  final int assetLoansUnits;
  final double assetLoansValue;
  final int cashAndCarryUnits;
  final double cashAndCarryValue;
  final int newMembersRegistered;
  final int closedMembers;
  final int netMemberGrowth;
  final double vaultCashBalance;
  final double bankCashBalance;

  const InstitutionalOverviewModel({
    required this.totalClientsCount,
    required this.totalClientsDisplay,
    required this.activeBranchesCount,
    required this.totalPortfolio,
    this.openRemainingBalance = 0.0,
    this.activeLoansCount = 0,
    this.defaulterLoansCount = 0,
    this.openLoansCount = 0,
    required this.todayCollections,
    this.expectedRepayment = 0.0,
    this.actualCollection = 0.0,
    this.periodOverdue = 0.0,
    this.overdueExposure = 0.0,
    this.parPct = 0.0,
    this.overdueRecovered = 0.0,
    this.recoveryRatePct = 0.0,
    this.netSavings = 0.0,
    this.totalActiveSavingsBook = 0.0,
    this.disbursementsAmount = 0.0,
    this.disbursementsCount = 0,
    this.disbursedToday = 0.0,
    this.disbursedTodayCount = 0,
    this.disbursedMonth = 0.0,
    this.disbursedMonthCount = 0,
    this.disbursedYtd = 0.0,
    this.disbursedYtdCount = 0,
    this.assetSalesUnits = 0,
    this.assetSalesValue = 0.0,
    this.assetLoansUnits = 0,
    this.assetLoansValue = 0.0,
    this.cashAndCarryUnits = 0,
    this.cashAndCarryValue = 0.0,
    this.newMembersRegistered = 0,
    this.closedMembers = 0,
    this.netMemberGrowth = 0,
    this.vaultCashBalance = 0.0,
    this.bankCashBalance = 0.0,
  });

  factory InstitutionalOverviewModel.fromJson(Map<String, dynamic> json) {
    final totalClients = (json['total_clients_count'] as num?)?.toInt() ?? 0;
    return InstitutionalOverviewModel(
      totalClientsCount: totalClients,
      totalClientsDisplay: json['total_clients_display']?.toString() ?? '$totalClients',
      activeBranchesCount: (json['active_branches_count'] as num?)?.toInt() ?? 0,
      totalPortfolio: (json['total_portfolio'] as num?)?.toDouble() ?? 0.0,
      openRemainingBalance: (json['open_remaining_balance'] as num?)?.toDouble() ?? 0.0,
      activeLoansCount: (json['active_loans_count'] as num?)?.toInt() ?? 0,
      defaulterLoansCount: (json['defaulter_loans_count'] as num?)?.toInt() ?? 0,
      openLoansCount: (json['open_loans_count'] as num?)?.toInt() ?? 0,
      todayCollections: (json['today_collections'] as num?)?.toDouble() ?? 0.0,
      expectedRepayment: (json['expected_repayment'] as num?)?.toDouble() ?? 0.0,
      actualCollection: (json['actual_collection'] ?? json['today_collections'] as num?)?.toDouble() ?? 0.0,
      periodOverdue: (json['period_overdue'] as num?)?.toDouble() ?? 0.0,
      overdueExposure: (json['overdue_exposure'] as num?)?.toDouble() ?? 0.0,
      parPct: (json['par_pct'] as num?)?.toDouble() ?? 0.0,
      overdueRecovered: (json['overdue_recovered'] as num?)?.toDouble() ?? 0.0,
      recoveryRatePct: (json['recovery_rate_pct'] as num?)?.toDouble() ?? 0.0,
      netSavings: (json['net_savings'] as num?)?.toDouble() ?? 0.0,
      totalActiveSavingsBook: (json['total_active_savings_book'] as num?)?.toDouble() ?? 0.0,
      disbursementsAmount: (json['disbursements_amount'] as num?)?.toDouble() ?? 0.0,
      disbursementsCount: (json['disbursements_count'] as num?)?.toInt() ?? 0,
      disbursedToday: (json['disbursed_today'] as num?)?.toDouble() ?? 0.0,
      disbursedTodayCount: (json['disbursed_today_count'] as num?)?.toInt() ?? 0,
      disbursedMonth: (json['disbursed_month'] as num?)?.toDouble() ?? 0.0,
      disbursedMonthCount: (json['disbursed_month_count'] as num?)?.toInt() ?? 0,
      disbursedYtd: (json['disbursed_ytd'] as num?)?.toDouble() ?? 0.0,
      disbursedYtdCount: (json['disbursed_ytd_count'] as num?)?.toInt() ?? 0,
      assetSalesUnits: (json['asset_sales_units'] as num?)?.toInt() ?? 0,
      assetSalesValue: (json['asset_sales_value'] as num?)?.toDouble() ?? 0.0,
      assetLoansUnits: (json['asset_loans_units'] as num?)?.toInt() ?? 0,
      assetLoansValue: (json['asset_loans_value'] as num?)?.toDouble() ?? 0.0,
      cashAndCarryUnits: (json['cash_and_carry_units'] as num?)?.toInt() ?? 0,
      cashAndCarryValue: (json['cash_and_carry_value'] as num?)?.toDouble() ?? 0.0,
      newMembersRegistered: (json['new_members_registered'] as num?)?.toInt() ?? 0,
      closedMembers: (json['closed_members'] as num?)?.toInt() ?? 0,
      netMemberGrowth: (json['net_member_growth'] as num?)?.toInt() ?? 0,
      vaultCashBalance: (json['vault_cash_balance'] as num?)?.toDouble() ?? 0.0,
      bankCashBalance: (json['bank_cash_balance'] as num?)?.toDouble() ?? 0.0,
    );
  }
}

@immutable
class FinancialActivityDayModel {
  final String day;
  final String date;
  final bool isWorkingDay;
  final String statusReason;
  final double collections;
  final double disbursements;

  const FinancialActivityDayModel({
    required this.day,
    required this.date,
    required this.isWorkingDay,
    required this.statusReason,
    required this.collections,
    required this.disbursements,
  });

  factory FinancialActivityDayModel.fromJson(Map<String, dynamic> json) {
    return FinancialActivityDayModel(
      day: json['day']?.toString() ?? '',
      date: json['date']?.toString() ?? '',
      isWorkingDay: json['is_working_day'] as bool? ?? false,
      statusReason: json['status_reason']?.toString() ?? '',
      collections: (json['collections'] as num?)?.toDouble() ?? 0.0,
      disbursements: (json['disbursements'] as num?)?.toDouble() ?? 0.0,
    );
  }
}

@immutable
class BranchPerformanceRowModel {
  final String branchId;
  final String branchName;
  final String areaName;
  final double volume;
  final double relativePct;
  final double vaultCash;
  final double bankCash;
  final double expectedRepayment;
  final double periodOverdue;
  final double overdueAmount;
  final double parPct;
  final double overdueRecovered;
  final double recoveryRatePct;
  final double disbPrincipal;
  final double disbursementTarget;
  final double targetAchievementPct;
  final bool bonusQualified;
  final double periodNetSavings;
  final double netSavingsBalance;
  final int assetsSoldUnits;
  final double assetsSoldValue;
  final int newMembersRegistered;
  final int closedMembers;
  final int netMemberGrowth;
  final int activeLoansCount;
  final String managerName;
  final String status;
  final bool isHeadOffice;

  const BranchPerformanceRowModel({
    required this.branchId,
    required this.branchName,
    this.areaName = 'Assigned Region',
    required this.volume,
    required this.relativePct,
    required this.vaultCash,
    this.bankCash = 0.0,
    this.expectedRepayment = 0.0,
    this.periodOverdue = 0.0,
    this.overdueAmount = 0.0,
    this.parPct = 0.0,
    this.overdueRecovered = 0.0,
    this.recoveryRatePct = 0.0,
    this.disbPrincipal = 0.0,
    this.disbursementTarget = 0.0,
    this.targetAchievementPct = 0.0,
    this.bonusQualified = false,
    this.periodNetSavings = 0.0,
    this.netSavingsBalance = 0.0,
    this.assetsSoldUnits = 0,
    this.assetsSoldValue = 0.0,
    this.newMembersRegistered = 0,
    this.closedMembers = 0,
    this.netMemberGrowth = 0,
    this.activeLoansCount = 0,
    required this.managerName,
    required this.status,
    this.isHeadOffice = false,
  });

  factory BranchPerformanceRowModel.fromJson(Map<String, dynamic> json) {
    final name = json['branch_name']?.toString() ?? 'Branch';
    final isHo = json['is_head_office'] as bool? ??
        (name.trim().toLowerCase().contains('head office') || name.trim().toLowerCase().contains('headquarters'));
    return BranchPerformanceRowModel(
      branchId: json['branch_id']?.toString() ?? '',
      branchName: name,
      areaName: json['area_name']?.toString() ?? 'Assigned Region',
      volume: (json['volume'] as num?)?.toDouble() ?? 0.0,
      relativePct: (json['relative_pct'] as num?)?.toDouble() ?? 0.0,
      vaultCash: (json['vault_cash'] as num?)?.toDouble() ?? 0.0,
      bankCash: (json['bank_cash'] as num?)?.toDouble() ?? 0.0,
      expectedRepayment: (json['expected_repayment'] as num?)?.toDouble() ?? 0.0,
      periodOverdue: (json['period_overdue'] as num?)?.toDouble() ?? 0.0,
      overdueAmount: (json['overdue_amount'] as num?)?.toDouble() ?? 0.0,
      parPct: (json['par_pct'] as num?)?.toDouble() ?? 0.0,
      overdueRecovered: (json['overdue_recovered'] as num?)?.toDouble() ?? 0.0,
      recoveryRatePct: (json['recovery_rate_pct'] as num?)?.toDouble() ?? 0.0,
      disbPrincipal: (json['disb_principal'] as num?)?.toDouble() ?? 0.0,
      disbursementTarget: (json['disbursement_target'] as num?)?.toDouble() ?? 0.0,
      targetAchievementPct: (json['target_achievement_pct'] as num?)?.toDouble() ?? 0.0,
      bonusQualified: json['bonus_qualified'] == true,
      periodNetSavings: (json['period_net_savings'] as num?)?.toDouble() ?? 0.0,
      netSavingsBalance: (json['net_savings_balance'] as num?)?.toDouble() ?? 0.0,
      assetsSoldUnits: (json['assets_sold_units'] as num?)?.toInt() ?? 0,
      assetsSoldValue: (json['assets_sold_value'] as num?)?.toDouble() ?? 0.0,
      newMembersRegistered: (json['new_members_registered'] as num?)?.toInt() ?? 0,
      closedMembers: (json['closed_members'] as num?)?.toInt() ?? 0,
      netMemberGrowth: (json['net_member_growth'] as num?)?.toInt() ?? 0,
      activeLoansCount: (json['active_loans_count'] as num?)?.toInt() ?? 0,
      managerName: json['manager_name']?.toString() ?? 'Unassigned',
      status: json['status']?.toString() ?? 'UNVERIFIED',
      isHeadOffice: isHo,
    );
  }
}

@immutable
class BranchOfficerSummaryModel {
  final String officerId;
  final String name;
  final String username;

  const BranchOfficerSummaryModel({
    required this.officerId,
    required this.name,
    required this.username,
  });

  factory BranchOfficerSummaryModel.fromJson(Map<String, dynamic> json) {
    return BranchOfficerSummaryModel(
      officerId: json['officer_id']?.toString() ?? '',
      name: json['name']?.toString() ?? 'Officer',
      username: json['username']?.toString() ?? '',
    );
  }
}

@immutable
class AdminBranchDetailModel {
  final String branchId;
  final String branchName;
  final String areaName;
  final String managerName;
  final String operationalStatus;
  final double vaultCashInCustody;
  final double bankCashBalance;
  final double activeCreditBook;
  final int activeBorrowersCount;
  final double todayCollections;
  final double expectedRepaymentToday;
  final double overdueAmount;
  final double parPct;
  final int defaultersCount;
  final double overdueRecovered;
  final int fullRecoveriesCount;
  final double recoveryRatePct;
  final String preventionTier;
  final double disbursedToday;
  final double disbursedMonth;
  final double totalDisbursedYtd;
  final int totalDisbursedCount;
  final double netSavingsBalance;
  final double assetsSoldValue;
  final int officersCount;
  final List<BranchOfficerSummaryModel> officers;

  const AdminBranchDetailModel({
    required this.branchId,
    required this.branchName,
    this.areaName = 'Assigned Region',
    required this.managerName,
    required this.operationalStatus,
    required this.vaultCashInCustody,
    this.bankCashBalance = 0.0,
    required this.activeCreditBook,
    required this.activeBorrowersCount,
    required this.todayCollections,
    this.expectedRepaymentToday = 0.0,
    required this.overdueAmount,
    required this.parPct,
    required this.defaultersCount,
    required this.overdueRecovered,
    required this.fullRecoveriesCount,
    this.recoveryRatePct = 0.0,
    this.preventionTier = '',
    this.disbursedToday = 0.0,
    this.disbursedMonth = 0.0,
    required this.totalDisbursedYtd,
    required this.totalDisbursedCount,
    this.netSavingsBalance = 0.0,
    this.assetsSoldValue = 0.0,
    required this.officersCount,
    required this.officers,
  });

  factory AdminBranchDetailModel.fromJson(Map<String, dynamic> json) {
    final offList = (json['officers'] as List<dynamic>? ?? [])
        .map((e) => BranchOfficerSummaryModel.fromJson(e as Map<String, dynamic>))
        .toList();

    return AdminBranchDetailModel(
      branchId: json['branch_id']?.toString() ?? '',
      branchName: json['branch_name']?.toString() ?? 'Unnamed Branch',
      areaName: json['area_name']?.toString() ?? 'Assigned Region',
      managerName: json['manager_name']?.toString() ?? 'Unassigned',
      operationalStatus: json['operational_status']?.toString() ?? 'UNVERIFIED',
      vaultCashInCustody: (json['vault_cash_in_custody'] as num?)?.toDouble() ?? 0.0,
      bankCashBalance: (json['bank_cash_balance'] as num?)?.toDouble() ?? 0.0,
      activeCreditBook: (json['active_credit_book'] as num?)?.toDouble() ?? 0.0,
      activeBorrowersCount: (json['active_borrowers_count'] as num?)?.toInt() ?? 0,
      todayCollections: (json['today_collections'] as num?)?.toDouble() ?? 0.0,
      expectedRepaymentToday: (json['expected_repayment_today'] as num?)?.toDouble() ?? 0.0,
      overdueAmount: (json['overdue_amount'] as num?)?.toDouble() ?? 0.0,
      parPct: (json['par_pct'] as num?)?.toDouble() ?? 0.0,
      defaultersCount: (json['defaulters_count'] as num?)?.toInt() ?? 0,
      overdueRecovered: (json['overdue_recovered'] as num?)?.toDouble() ?? 0.0,
      fullRecoveriesCount: (json['full_recoveries_count'] as num?)?.toInt() ?? 0,
      recoveryRatePct: (json['recovery_rate_pct'] as num?)?.toDouble() ?? 0.0,
      preventionTier: json['prevention_tier']?.toString() ?? '',
      disbursedToday: (json['disbursed_today'] as num?)?.toDouble() ?? 0.0,
      disbursedMonth: (json['disbursed_month'] as num?)?.toDouble() ?? 0.0,
      totalDisbursedYtd: (json['total_disbursed_ytd'] as num?)?.toDouble() ?? 0.0,
      totalDisbursedCount: (json['total_disbursed_count'] as num?)?.toInt() ?? 0,
      netSavingsBalance: (json['net_savings_balance'] as num?)?.toDouble() ?? 0.0,
      assetsSoldValue: (json['assets_sold_value'] as num?)?.toDouble() ?? 0.0,
      officersCount: (json['officers_count'] as num?)?.toInt() ?? offList.length,
      officers: offList,
    );
  }
}
