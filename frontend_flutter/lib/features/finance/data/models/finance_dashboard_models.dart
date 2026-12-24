import 'package:flutter/foundation.dart';

enum FinancePeriod {
  today('today', 'Today'),
  month('month', 'Monthly'),
  ytd('ytd', 'YTD');

  final String apiValue;
  final String label;
  const FinancePeriod(this.apiValue, this.label);
}

@immutable
class FinanceDashboardQuery {
  final String period; // 'today' | 'month' | 'ytd'
  final int? year;
  final int? month;
  final String? businessDate;

  const FinanceDashboardQuery({
    this.period = 'today',
    this.year,
    this.month,
    this.businessDate,
  });

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is FinanceDashboardQuery &&
          other.period == period &&
          other.year == year &&
          other.month == month &&
          other.businessDate == businessDate);

  @override
  int get hashCode => Object.hash(period, year, month, businessDate);
}

@immutable
class FinancePeriodMetaModel {
  final String period;
  final String startDate;
  final String endDate;
  final String evalCutoff;
  final String label;
  final int elapsedMonths;
  final int year;
  final int month;
  final String businessDate;

  const FinancePeriodMetaModel({
    this.period = 'today',
    this.startDate = '',
    this.endDate = '',
    this.evalCutoff = '',
    this.label = '',
    this.elapsedMonths = 1,
    this.year = 2026,
    this.month = 1,
    this.businessDate = '',
  });

  factory FinancePeriodMetaModel.fromJson(Map<String, dynamic> j) =>
      FinancePeriodMetaModel(
        period: j['period']?.toString() ?? 'today',
        startDate: j['start_date']?.toString() ?? '',
        endDate: j['end_date']?.toString() ?? '',
        evalCutoff: j['eval_cutoff']?.toString() ?? '',
        label: j['label']?.toString() ?? '',
        elapsedMonths: (j['elapsed_months'] as num?)?.toInt() ?? 1,
        year: (j['year'] as num?)?.toInt() ?? DateTime.now().year,
        month: (j['month'] as num?)?.toInt() ?? DateTime.now().month,
        businessDate: j['business_date']?.toString() ?? '',
      );
}

@immutable
class FinanceLiquiditySummaryModel {
  final double totalVaultCash;
  final double totalBank1;
  final double totalBank1Raw;
  final double totalLegacyBank;
  final double totalBank2;
  final double totalBankBalances;
  final double totalCashAndBank;
  final int branchesCount;
  final int branchesWithVariance;
  final int branchesStatementReconciled;
  final int branchesEodClosed;

  const FinanceLiquiditySummaryModel({
    this.totalVaultCash = 0.0,
    this.totalBank1 = 0.0,
    this.totalBank1Raw = 0.0,
    this.totalLegacyBank = 0.0,
    this.totalBank2 = 0.0,
    this.totalBankBalances = 0.0,
    this.totalCashAndBank = 0.0,
    this.branchesCount = 0,
    this.branchesWithVariance = 0,
    this.branchesStatementReconciled = 0,
    this.branchesEodClosed = 0,
  });

  factory FinanceLiquiditySummaryModel.fromJson(Map<String, dynamic> j) =>
      FinanceLiquiditySummaryModel(
        totalVaultCash: (j['total_vault_cash'] as num?)?.toDouble() ?? 0.0,
        totalBank1: (j['total_bank_1'] as num?)?.toDouble() ?? 0.0,
        totalBank1Raw: (j['total_bank_1_raw'] as num?)?.toDouble() ?? 0.0,
        totalLegacyBank: (j['total_legacy_bank'] as num?)?.toDouble() ?? 0.0,
        totalBank2: (j['total_bank_2'] as num?)?.toDouble() ?? 0.0,
        totalBankBalances: (j['total_bank_balances'] as num?)?.toDouble() ?? 0.0,
        totalCashAndBank: (j['total_cash_and_bank'] as num?)?.toDouble() ?? 0.0,
        branchesCount: (j['branches_count'] as num?)?.toInt() ?? 0,
        branchesWithVariance: (j['branches_with_variance'] as num?)?.toInt() ?? 0,
        branchesStatementReconciled:
            (j['branches_statement_reconciled'] as num?)?.toInt() ?? 0,
        branchesEodClosed: (j['branches_eod_closed'] as num?)?.toInt() ?? 0,
      );
}

@immutable
class FinanceBranchLiquidityModel {
  final String branchId;
  final String branchName;
  final String areaName;
  final double vaultCash;
  final double bank1Balance;
  final double bank1RawBalance;
  final double legacyBankBalance;
  final double bank2Balance;
  final double totalBankBalance;
  final double totalCashAndBank;
  final double cashbookClosingBalance;
  final double cashbookVariance;
  final bool bankStatementEntered;
  final double? bankStatementClosing;
  final double? bankStatementVariance;
  final bool hasVariance;
  final String varianceStatus;
  final String varianceLabel;
  final String eodStatus;
  final String eodLabel;

  const FinanceBranchLiquidityModel({
    required this.branchId,
    required this.branchName,
    this.areaName = 'Assigned Region',
    this.vaultCash = 0.0,
    this.bank1Balance = 0.0,
    this.bank1RawBalance = 0.0,
    this.legacyBankBalance = 0.0,
    this.bank2Balance = 0.0,
    this.totalBankBalance = 0.0,
    this.totalCashAndBank = 0.0,
    this.cashbookClosingBalance = 0.0,
    this.cashbookVariance = 0.0,
    this.bankStatementEntered = false,
    this.bankStatementClosing,
    this.bankStatementVariance,
    this.hasVariance = false,
    this.varianceStatus = 'LEDGER_MATCHED',
    this.varianceLabel = 'Ledger Balanced',
    this.eodStatus = 'OPEN',
    this.eodLabel = 'Open',
  });

  factory FinanceBranchLiquidityModel.fromJson(Map<String, dynamic> j) =>
      FinanceBranchLiquidityModel(
        branchId: j['branch_id']?.toString() ?? '',
        branchName: j['branch_name']?.toString() ?? 'Branch',
        areaName: j['area_name']?.toString() ?? 'Assigned Region',
        vaultCash: (j['vault_cash'] as num?)?.toDouble() ?? 0.0,
        bank1Balance: (j['bank_1_balance'] as num?)?.toDouble() ?? 0.0,
        bank1RawBalance: (j['bank_1_raw_balance'] as num?)?.toDouble() ?? 0.0,
        legacyBankBalance: (j['legacy_bank_balance'] as num?)?.toDouble() ?? 0.0,
        bank2Balance: (j['bank_2_balance'] as num?)?.toDouble() ?? 0.0,
        totalBankBalance: (j['total_bank_balance'] as num?)?.toDouble() ?? 0.0,
        totalCashAndBank: (j['total_cash_and_bank'] as num?)?.toDouble() ?? 0.0,
        cashbookClosingBalance:
            (j['cashbook_closing_balance'] as num?)?.toDouble() ?? 0.0,
        cashbookVariance: (j['cashbook_variance'] as num?)?.toDouble() ?? 0.0,
        bankStatementEntered: j['bank_statement_entered'] == true,
        bankStatementClosing: (j['bank_statement_closing'] as num?)?.toDouble(),
        bankStatementVariance:
            (j['bank_statement_variance'] as num?)?.toDouble(),
        hasVariance: j['has_variance'] == true,
        varianceStatus: j['variance_status']?.toString() ?? 'LEDGER_MATCHED',
        varianceLabel: j['variance_label']?.toString() ?? 'Ledger Balanced',
        eodStatus: j['eod_status']?.toString() ?? 'OPEN',
        eodLabel: j['eod_label']?.toString() ?? 'Open',
      );
}

@immutable
class FinanceFundChannelModel {
  final String key;
  final String label;
  final double receivedIn;
  final double transferredOut;
  final double netFlow;

  const FinanceFundChannelModel({
    required this.key,
    required this.label,
    this.receivedIn = 0.0,
    this.transferredOut = 0.0,
    this.netFlow = 0.0,
  });

  factory FinanceFundChannelModel.fromJson(Map<String, dynamic> j) =>
      FinanceFundChannelModel(
        key: j['key']?.toString() ?? '',
        label: j['label']?.toString() ?? 'Fund Channel',
        receivedIn: (j['received_in'] as num?)?.toDouble() ?? 0.0,
        transferredOut: (j['transferred_out'] as num?)?.toDouble() ?? 0.0,
        netFlow: (j['net_flow'] as num?)?.toDouble() ?? 0.0,
      );
}

@immutable
class FinanceTreasuryFlowsModel {
  final double totalFundsSentToBranches;
  final double totalRemittancesReceived;
  final double netHoFundFlow;
  final double contingencyRemittances;
  final double contingencyCollected;
  final double salariesPaid;
  final double cashOperatingExpenses;
  final double bankOperatingExpenses;
  final double bankCharges;
  final double totalOperatingExpenses;
  final double totalSalariesAndExpenses;
  final List<FinanceFundChannelModel> channels;

  const FinanceTreasuryFlowsModel({
    this.totalFundsSentToBranches = 0.0,
    this.totalRemittancesReceived = 0.0,
    this.netHoFundFlow = 0.0,
    this.contingencyRemittances = 0.0,
    this.contingencyCollected = 0.0,
    this.salariesPaid = 0.0,
    this.cashOperatingExpenses = 0.0,
    this.bankOperatingExpenses = 0.0,
    this.bankCharges = 0.0,
    this.totalOperatingExpenses = 0.0,
    this.totalSalariesAndExpenses = 0.0,
    this.channels = const [],
  });

  factory FinanceTreasuryFlowsModel.fromJson(Map<String, dynamic> j) =>
      FinanceTreasuryFlowsModel(
        totalFundsSentToBranches:
            (j['total_funds_sent_to_branches'] as num?)?.toDouble() ?? 0.0,
        totalRemittancesReceived:
            (j['total_remittances_received'] as num?)?.toDouble() ?? 0.0,
        netHoFundFlow: (j['net_ho_fund_flow'] as num?)?.toDouble() ?? 0.0,
        contingencyRemittances:
            (j['contingency_remittances'] as num?)?.toDouble() ?? 0.0,
        contingencyCollected:
            (j['contingency_collected'] as num?)?.toDouble() ?? 0.0,
        salariesPaid: (j['salaries_paid'] as num?)?.toDouble() ?? 0.0,
        cashOperatingExpenses:
            (j['cash_operating_expenses'] as num?)?.toDouble() ?? 0.0,
        bankOperatingExpenses:
            (j['bank_operating_expenses'] as num?)?.toDouble() ?? 0.0,
        bankCharges: (j['bank_charges'] as num?)?.toDouble() ?? 0.0,
        totalOperatingExpenses:
            (j['total_operating_expenses'] as num?)?.toDouble() ?? 0.0,
        totalSalariesAndExpenses:
            (j['total_salaries_and_expenses'] as num?)?.toDouble() ?? 0.0,
        channels: (j['channels'] as List<dynamic>? ?? const [])
            .whereType<Map>()
            .map((e) => FinanceFundChannelModel.fromJson(Map<String, dynamic>.from(e)))
            .toList(),
      );
}

@immutable
class FinanceBonusTargetsModel {
  final double branchMonthlyTarget;
  final double coMonthlyTarget;
  final double branchPeriodTarget;
  final double coPeriodTarget;
  final int elapsedMonths;
  final String period;

  const FinanceBonusTargetsModel({
    this.branchMonthlyTarget = 0.0,
    this.coMonthlyTarget = 0.0,
    this.branchPeriodTarget = 0.0,
    this.coPeriodTarget = 0.0,
    this.elapsedMonths = 1,
    this.period = 'today',
  });

  factory FinanceBonusTargetsModel.fromJson(Map<String, dynamic> j) =>
      FinanceBonusTargetsModel(
        branchMonthlyTarget:
            (j['branch_monthly_target'] as num?)?.toDouble() ?? 0.0,
        coMonthlyTarget: (j['co_monthly_target'] as num?)?.toDouble() ?? 0.0,
        branchPeriodTarget:
            (j['branch_period_target'] as num?)?.toDouble() ?? 0.0,
        coPeriodTarget: (j['co_period_target'] as num?)?.toDouble() ?? 0.0,
        elapsedMonths: (j['elapsed_months'] as num?)?.toInt() ?? 1,
        period: j['period']?.toString() ?? 'today',
      );
}

@immutable
class FinanceBonusItemModel {
  final String id;
  final String name;
  final String branchId;
  final String branchName;
  final String areaName;
  final String managerOrUsername;
  final double disbursedAmount;
  final int disbCount;
  final double targetAmount;
  final double monthlyTarget;
  final double attainmentPct;
  final bool bonusQualified;
  final int monthsQualifiedYtd;
  final double parPct;
  final double overdueAmount;
  final int defaultersCount;
  final String preventionTier;
  final String qualificationStatus;

  const FinanceBonusItemModel({
    required this.id,
    required this.name,
    this.branchId = '',
    this.branchName = '',
    this.areaName = 'Assigned Region',
    this.managerOrUsername = '',
    this.disbursedAmount = 0.0,
    this.disbCount = 0,
    this.targetAmount = 0.0,
    this.monthlyTarget = 0.0,
    this.attainmentPct = 0.0,
    this.bonusQualified = false,
    this.monthsQualifiedYtd = 0,
    this.parPct = 0.0,
    this.overdueAmount = 0.0,
    this.defaultersCount = 0,
    this.preventionTier = '',
    this.qualificationStatus = 'In Progress',
  });

  factory FinanceBonusItemModel.fromJson(Map<String, dynamic> j) =>
      FinanceBonusItemModel(
        id: j['id']?.toString() ??
            j['branch_id']?.toString() ??
            j['officer_id']?.toString() ??
            '',
        name: j['name']?.toString() ??
            j['branch_name']?.toString() ??
            j['officer_name']?.toString() ??
            'Unnamed',
        branchId: j['branch_id']?.toString() ?? '',
        branchName: j['branch_name']?.toString() ?? '',
        areaName: j['area_name']?.toString() ?? 'Assigned Region',
        managerOrUsername: j['manager_name']?.toString() ??
            j['officer_username']?.toString() ??
            '',
        disbursedAmount: (j['disbursed_amount'] as num?)?.toDouble() ?? 0.0,
        disbCount: (j['disb_count'] as num?)?.toInt() ?? 0,
        targetAmount: (j['target_amount'] as num?)?.toDouble() ?? 0.0,
        monthlyTarget: (j['monthly_target'] as num?)?.toDouble() ?? 0.0,
        attainmentPct: (j['attainment_pct'] as num?)?.toDouble() ?? 0.0,
        bonusQualified: j['bonus_qualified'] == true,
        monthsQualifiedYtd: (j['months_qualified_ytd'] as num?)?.toInt() ?? 0,
        parPct: (j['par_pct'] as num?)?.toDouble() ?? 0.0,
        overdueAmount: (j['overdue_amount'] as num?)?.toDouble() ?? 0.0,
        defaultersCount: (j['defaulters_count'] as num?)?.toInt() ?? 0,
        preventionTier: j['prevention_tier']?.toString() ?? '',
        qualificationStatus:
            j['qualification_status']?.toString() ?? 'In Progress',
      );
}

@immutable
class FinanceBonusQualificationModel {
  final FinanceBonusTargetsModel targets;
  final int branchesQualifiedCount;
  final int branchesTotalCount;
  final int officersQualifiedCount;
  final int officersTotalCount;
  final List<FinanceBonusItemModel> branches;
  final List<FinanceBonusItemModel> officers;

  const FinanceBonusQualificationModel({
    this.targets = const FinanceBonusTargetsModel(),
    this.branchesQualifiedCount = 0,
    this.branchesTotalCount = 0,
    this.officersQualifiedCount = 0,
    this.officersTotalCount = 0,
    this.branches = const [],
    this.officers = const [],
  });

  factory FinanceBonusQualificationModel.fromJson(Map<String, dynamic> j) =>
      FinanceBonusQualificationModel(
        targets: FinanceBonusTargetsModel.fromJson(
          Map<String, dynamic>.from((j['targets'] as Map?) ?? const {}),
        ),
        branchesQualifiedCount:
            (j['branches_qualified_count'] as num?)?.toInt() ?? 0,
        branchesTotalCount: (j['branches_total_count'] as num?)?.toInt() ?? 0,
        officersQualifiedCount:
            (j['officers_qualified_count'] as num?)?.toInt() ?? 0,
        officersTotalCount: (j['officers_total_count'] as num?)?.toInt() ?? 0,
        branches: (j['branches'] as List<dynamic>? ?? const [])
            .whereType<Map>()
            .map((e) => FinanceBonusItemModel.fromJson(Map<String, dynamic>.from(e)))
            .toList(),
        officers: (j['officers'] as List<dynamic>? ?? const [])
            .whereType<Map>()
            .map((e) => FinanceBonusItemModel.fromJson(Map<String, dynamic>.from(e)))
            .toList(),
      );
}

@immutable
class FinanceCloseCountsModel {
  final int draft;
  final int submittedByBm;
  final int returned;
  final int endorsedByAm;
  final int areaSealed;
  final int locked;
  final int totalBranches;
  final int branchesWithUnclosedEod;
  final int totalUnclosedEodDates;

  const FinanceCloseCountsModel({
    this.draft = 0,
    this.submittedByBm = 0,
    this.returned = 0,
    this.endorsedByAm = 0,
    this.areaSealed = 0,
    this.locked = 0,
    this.totalBranches = 0,
    this.branchesWithUnclosedEod = 0,
    this.totalUnclosedEodDates = 0,
  });

  factory FinanceCloseCountsModel.fromJson(Map<String, dynamic> j) =>
      FinanceCloseCountsModel(
        draft: (j['draft'] as num?)?.toInt() ?? 0,
        submittedByBm: (j['submitted_by_bm'] as num?)?.toInt() ?? 0,
        returned: (j['returned'] as num?)?.toInt() ?? 0,
        endorsedByAm: (j['endorsed_by_am'] as num?)?.toInt() ?? 0,
        areaSealed: (j['area_sealed'] as num?)?.toInt() ?? 0,
        locked: (j['locked'] as num?)?.toInt() ?? 0,
        totalBranches: (j['total_branches'] as num?)?.toInt() ?? 0,
        branchesWithUnclosedEod:
            (j['branches_with_unclosed_eod'] as num?)?.toInt() ?? 0,
        totalUnclosedEodDates:
            (j['total_unclosed_eod_dates'] as num?)?.toInt() ?? 0,
      );
}

@immutable
class FinanceMonthlyCloseItemModel {
  final String branchId;
  final String branchName;
  final String areaName;
  final String status;
  final String statusLabel;
  final bool bmSubmitted;
  final String? bmName;
  final String? bmSubmittedAt;
  final bool amEndorsed;
  final String? amName;
  final String? amVerifiedAt;
  final bool areaSealed;
  final String? areaSealedAt;
  final bool adminLocked;
  final String? adminLockedAt;
  final bool isGlBalanced;
  final double glVariance;
  final int unclosedEodCount;
  final List<String> unclosedEodDates;

  const FinanceMonthlyCloseItemModel({
    required this.branchId,
    required this.branchName,
    this.areaName = 'Assigned Region',
    this.status = 'DRAFT',
    this.statusLabel = 'Draft',
    this.bmSubmitted = false,
    this.bmName,
    this.bmSubmittedAt,
    this.amEndorsed = false,
    this.amName,
    this.amVerifiedAt,
    this.areaSealed = false,
    this.areaSealedAt,
    this.adminLocked = false,
    this.adminLockedAt,
    this.isGlBalanced = true,
    this.glVariance = 0.0,
    this.unclosedEodCount = 0,
    this.unclosedEodDates = const [],
  });

  factory FinanceMonthlyCloseItemModel.fromJson(Map<String, dynamic> j) =>
      FinanceMonthlyCloseItemModel(
        branchId: j['branch_id']?.toString() ?? '',
        branchName: j['branch_name']?.toString() ?? 'Branch',
        areaName: j['area_name']?.toString() ?? 'Assigned Region',
        status: j['status']?.toString() ?? 'DRAFT',
        statusLabel: j['status_label']?.toString() ?? 'Draft',
        bmSubmitted: j['bm_submitted'] == true,
        bmName: j['bm_name']?.toString(),
        bmSubmittedAt: j['bm_submitted_at']?.toString(),
        amEndorsed: j['am_endorsed'] == true,
        amName: j['am_name']?.toString(),
        amVerifiedAt: j['am_verified_at']?.toString(),
        areaSealed: j['area_sealed'] == true,
        areaSealedAt: j['area_sealed_at']?.toString(),
        adminLocked: j['admin_locked'] == true,
        adminLockedAt: j['admin_locked_at']?.toString(),
        isGlBalanced: j['is_gl_balanced'] != false,
        glVariance: (j['gl_variance'] as num?)?.toDouble() ?? 0.0,
        unclosedEodCount: (j['unclosed_eod_count'] as num?)?.toInt() ?? 0,
        unclosedEodDates: (j['unclosed_eod_dates'] as List<dynamic>? ?? const [])
            .map((e) => e.toString())
            .toList(),
      );
}

@immutable
class FinanceMonthlyCloseModel {
  final int year;
  final int month;
  final String periodLabel;
  final FinanceCloseCountsModel counts;
  final List<FinanceMonthlyCloseItemModel> branches;

  const FinanceMonthlyCloseModel({
    this.year = 2026,
    this.month = 1,
    this.periodLabel = '',
    this.counts = const FinanceCloseCountsModel(),
    this.branches = const [],
  });

  factory FinanceMonthlyCloseModel.fromJson(Map<String, dynamic> j) =>
      FinanceMonthlyCloseModel(
        year: (j['year'] as num?)?.toInt() ?? DateTime.now().year,
        month: (j['month'] as num?)?.toInt() ?? DateTime.now().month,
        periodLabel: j['period_label']?.toString() ?? '',
        counts: FinanceCloseCountsModel.fromJson(
          Map<String, dynamic>.from((j['counts'] as Map?) ?? const {}),
        ),
        branches: (j['branches'] as List<dynamic>? ?? const [])
            .whereType<Map>()
            .map(
              (e) => FinanceMonthlyCloseItemModel.fromJson(
                Map<String, dynamic>.from(e),
              ),
            )
            .toList(),
      );
}

@immutable
class FinanceDashboardModel {
  final String period;
  final FinancePeriodMetaModel periodMeta;
  final FinanceLiquiditySummaryModel liquiditySummary;
  final List<FinanceBranchLiquidityModel> branchLiquidity;
  final FinanceTreasuryFlowsModel treasuryFlows;
  final FinanceBonusQualificationModel bonusQualification;
  final FinanceMonthlyCloseModel monthlyClose;

  const FinanceDashboardModel({
    this.period = 'today',
    this.periodMeta = const FinancePeriodMetaModel(),
    this.liquiditySummary = const FinanceLiquiditySummaryModel(),
    this.branchLiquidity = const [],
    this.treasuryFlows = const FinanceTreasuryFlowsModel(),
    this.bonusQualification = const FinanceBonusQualificationModel(),
    this.monthlyClose = const FinanceMonthlyCloseModel(),
  });

  factory FinanceDashboardModel.fromJson(Map<String, dynamic> j) =>
      FinanceDashboardModel(
        period: j['period']?.toString() ?? 'today',
        periodMeta: FinancePeriodMetaModel.fromJson(
          Map<String, dynamic>.from((j['period_meta'] as Map?) ?? const {}),
        ),
        liquiditySummary: FinanceLiquiditySummaryModel.fromJson(
          Map<String, dynamic>.from(
            (j['liquidity_summary'] as Map?) ?? const {},
          ),
        ),
        branchLiquidity: (j['branch_liquidity'] as List<dynamic>? ?? const [])
            .whereType<Map>()
            .map(
              (e) => FinanceBranchLiquidityModel.fromJson(
                Map<String, dynamic>.from(e),
              ),
            )
            .toList(),
        treasuryFlows: FinanceTreasuryFlowsModel.fromJson(
          Map<String, dynamic>.from((j['treasury_flows'] as Map?) ?? const {}),
        ),
        bonusQualification: FinanceBonusQualificationModel.fromJson(
          Map<String, dynamic>.from(
            (j['bonus_qualification'] as Map?) ?? const {},
          ),
        ),
        monthlyClose: FinanceMonthlyCloseModel.fromJson(
          Map<String, dynamic>.from((j['monthly_close'] as Map?) ?? const {}),
        ),
      );
}
