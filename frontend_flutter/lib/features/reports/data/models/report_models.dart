/// Report and Export Data Models for 1:1 Streamlit Parity Migration (Phase 11)
library;

class BranchOption {
  final String? branchId;
  final String name;

  const BranchOption({this.branchId, required this.name});

  factory BranchOption.fromJson(Map<String, dynamic> json) {
    return BranchOption(
      branchId: json['branch_id'] as String?,
      name: (json['name'] ?? '') as String,
    );
  }
}

class OfficerOption {
  final String userId;
  final String username;
  final String fullName;
  final String? branchId;
  final String? branchName;

  const OfficerOption({
    required this.userId,
    required this.username,
    required this.fullName,
    this.branchId,
    this.branchName,
  });

  factory OfficerOption.fromJson(Map<String, dynamic> json) {
    return OfficerOption(
      userId: (json['user_id'] ?? '') as String,
      username: (json['username'] ?? '') as String,
      fullName: (json['full_name'] ?? json['username'] ?? '') as String,
      branchId: json['branch_id'] as String?,
      branchName: json['branch_name'] as String?,
    );
  }
}

class ReportsMeta {
  final List<BranchOption> branches;
  final List<String> products;
  final List<OfficerOption> officers;
  final String? defaultBranch;
  final String scopeLevel;

  const ReportsMeta({
    required this.branches,
    required this.products,
    required this.officers,
    this.defaultBranch,
    required this.scopeLevel,
  });

  factory ReportsMeta.fromJson(Map<String, dynamic> json) {
    return ReportsMeta(
      branches: (json['branches'] as List<dynamic>? ?? [])
          .map((e) => BranchOption.fromJson(e as Map<String, dynamic>))
          .toList(),
      products: (json['products'] as List<dynamic>? ?? [])
          .map((e) => e.toString())
          .toList(),
      officers: (json['officers'] as List<dynamic>? ?? [])
          .map((e) => OfficerOption.fromJson(e as Map<String, dynamic>))
          .toList(),
      defaultBranch: json['default_branch'] as String?,
      scopeLevel: (json['scope_level'] ?? 'INSTITUTION') as String,
    );
  }
}

// --- TRIAL BALANCE ---

class TrialBalanceRow {
  final String accountCode;
  final String accountName;
  final String accountType;
  final String normalBalance;
  final double grossDebits;
  final double grossCredits;
  final double debitBalance;
  final double creditBalance;
  final double netPosition;

  const TrialBalanceRow({
    required this.accountCode,
    required this.accountName,
    required this.accountType,
    required this.normalBalance,
    required this.grossDebits,
    required this.grossCredits,
    required this.debitBalance,
    required this.creditBalance,
    required this.netPosition,
  });

  factory TrialBalanceRow.fromJson(Map<String, dynamic> json) {
    return TrialBalanceRow(
      accountCode: (json['account_code'] ?? '') as String,
      accountName: (json['account_name'] ?? '') as String,
      accountType: (json['account_type'] ?? '') as String,
      normalBalance: (json['normal_balance'] ?? 'Debit') as String,
      grossDebits: (json['gross_debits'] as num? ?? 0.0).toDouble(),
      grossCredits: (json['gross_credits'] as num? ?? 0.0).toDouble(),
      debitBalance: (json['debit_balance'] as num? ?? 0.0).toDouble(),
      creditBalance: (json['credit_balance'] as num? ?? 0.0).toDouble(),
      netPosition: (json['net_position'] as num? ?? 0.0).toDouble(),
    );
  }
}

class TrialBalanceData {
  final bool isBalanced;
  final String status;
  final double totalDebits;
  final double totalCredits;
  final double totalNetDebits;
  final double totalNetCredits;
  final double variance;
  final String? asOfDate;
  final String? startDate;
  final String? endDate;
  final List<TrialBalanceRow> rows;

  const TrialBalanceData({
    required this.isBalanced,
    required this.status,
    required this.totalDebits,
    required this.totalCredits,
    required this.totalNetDebits,
    required this.totalNetCredits,
    required this.variance,
    this.asOfDate,
    this.startDate,
    this.endDate,
    required this.rows,
  });

  factory TrialBalanceData.fromJson(Map<String, dynamic> json) {
    return TrialBalanceData(
      isBalanced: json['is_balanced'] as bool? ?? false,
      status: (json['status'] ?? 'UNVERIFIED') as String,
      totalDebits: (json['total_debits'] as num? ?? 0.0).toDouble(),
      totalCredits: (json['total_credits'] as num? ?? 0.0).toDouble(),
      totalNetDebits: (json['total_net_debits'] as num? ?? 0.0).toDouble(),
      totalNetCredits: (json['total_net_credits'] as num? ?? 0.0).toDouble(),
      variance: (json['variance'] as num? ?? 0.0).toDouble(),
      asOfDate: json['as_of_date'] as String?,
      startDate: json['start_date'] as String?,
      endDate: json['end_date'] as String?,
      rows: (json['rows'] as List<dynamic>? ?? [])
          .map((e) => TrialBalanceRow.fromJson(e as Map<String, dynamic>))
          .toList(),
    );
  }
}

// --- SAVINGS SUMMARY ---

class SaverRow {
  final String clientId;
  final String clientName;
  final String group;
  final String branch;
  final String officer;
  final double totalDeposited;
  final double totalWithdrawn;
  final double netSavingsBalance;
  final String? lastTransactionDate;

  const SaverRow({
    required this.clientId,
    required this.clientName,
    required this.group,
    required this.branch,
    required this.officer,
    required this.totalDeposited,
    required this.totalWithdrawn,
    required this.netSavingsBalance,
    this.lastTransactionDate,
  });

  factory SaverRow.fromJson(Map<String, dynamic> json) {
    return SaverRow(
      clientId: (json['client_id'] ?? '') as String,
      clientName: (json['client_name'] ?? '') as String,
      group: (json['group'] ?? 'Independent') as String,
      branch: (json['branch'] ?? '') as String,
      officer: (json['officer'] ?? '') as String,
      totalDeposited: (json['total_deposited'] as num? ?? 0.0).toDouble(),
      totalWithdrawn: (json['total_withdrawn'] as num? ?? 0.0).toDouble(),
      netSavingsBalance:
          (json['net_savings_balance'] as num? ?? 0.0).toDouble(),
      lastTransactionDate: json['last_transaction_date'] as String?,
    );
  }
}

class SavingsSummaryData {
  final double totalIndividualDeposits;
  final double totalIndividualWithdrawals;
  final double netIndividualSavings;
  final double totalGroupDeposits;
  final double totalGroupWithdrawals;
  final double netGroupSavings;
  final double lapsReserve;
  final double totalConsolidatedSavings;
  final int activeSaversCount;
  final int totalSaversRecorded;
  final List<SaverRow> savers;

  const SavingsSummaryData({
    required this.totalIndividualDeposits,
    required this.totalIndividualWithdrawals,
    required this.netIndividualSavings,
    required this.totalGroupDeposits,
    required this.totalGroupWithdrawals,
    required this.netGroupSavings,
    required this.lapsReserve,
    required this.totalConsolidatedSavings,
    required this.activeSaversCount,
    required this.totalSaversRecorded,
    required this.savers,
  });

  factory SavingsSummaryData.fromJson(Map<String, dynamic> json) {
    return SavingsSummaryData(
      totalIndividualDeposits:
          (json['total_individual_deposits'] as num? ?? 0.0).toDouble(),
      totalIndividualWithdrawals:
          (json['total_individual_withdrawals'] as num? ?? 0.0).toDouble(),
      netIndividualSavings:
          (json['net_individual_savings'] as num? ?? 0.0).toDouble(),
      totalGroupDeposits:
          (json['total_group_deposits'] as num? ?? 0.0).toDouble(),
      totalGroupWithdrawals:
          (json['total_group_withdrawals'] as num? ?? 0.0).toDouble(),
      netGroupSavings: (json['net_group_savings'] as num? ?? 0.0).toDouble(),
      lapsReserve: (json['laps_reserve'] as num? ?? 0.0).toDouble(),
      totalConsolidatedSavings:
          (json['total_consolidated_savings'] as num? ?? 0.0).toDouble(),
      activeSaversCount: json['active_savers_count'] as int? ?? 0,
      totalSaversRecorded: json['total_savers_recorded'] as int? ?? 0,
      savers: (json['savers'] as List<dynamic>? ?? [])
          .map((e) => SaverRow.fromJson(e as Map<String, dynamic>))
          .toList(),
    );
  }
}

// --- REPAYMENT SUMMARY ---

class ProductCollectionRow {
  final String loanProduct;
  final double collectionsNgn;
  final int transactions;
  final int uniqueClients;

  const ProductCollectionRow({
    required this.loanProduct,
    required this.collectionsNgn,
    required this.transactions,
    required this.uniqueClients,
  });

  factory ProductCollectionRow.fromJson(Map<String, dynamic> json) {
    return ProductCollectionRow(
      loanProduct: (json['loan_product'] ?? '') as String,
      collectionsNgn: (json['collections_ngn'] as num? ?? 0.0).toDouble(),
      transactions: json['transactions'] as int? ?? 0,
      uniqueClients: json['unique_clients'] as int? ?? 0,
    );
  }
}

class RepaymentLogRow {
  final String date;
  final String clientCode;
  final String clientName;
  final String loanProduct;
  final String officer;
  final String branch;
  final double amountPaid;
  final double expectedAmount;
  final String paymentStatus;
  final String transactionType;

  const RepaymentLogRow({
    required this.date,
    required this.clientCode,
    required this.clientName,
    required this.loanProduct,
    required this.officer,
    required this.branch,
    required this.amountPaid,
    required this.expectedAmount,
    required this.paymentStatus,
    required this.transactionType,
  });

  factory RepaymentLogRow.fromJson(Map<String, dynamic> json) {
    return RepaymentLogRow(
      date: (json['date'] ?? '') as String,
      clientCode: (json['client_code'] ?? '') as String,
      clientName: (json['client_name'] ?? '') as String,
      loanProduct: (json['loan_product'] ?? '') as String,
      officer: (json['officer'] ?? '') as String,
      branch: (json['branch'] ?? '') as String,
      amountPaid: (json['amount_paid'] as num? ?? 0.0).toDouble(),
      expectedAmount: (json['expected_amount'] as num? ?? 0.0).toDouble(),
      paymentStatus: (json['payment_status'] ?? 'UNRECORDED') as String,
      transactionType: (json['transaction_type'] ?? 'Collection') as String,
    );
  }
}

class RepaymentSummaryData {
  final double totalCollected;
  final double totalExpected;
  final double baseCollections;
  final double collectionEfficiency;
  final double totalOverdueCollected;
  final double totalOverdueRecovered;
  final double totalOverdueShortfall;
  final double fullPayoffAmount;
  final int fullPayoffCount;
  final double excessPaymentAmount;
  final int excessPaymentCount;
  final Map<String, int> statusCounts;
  final int totalTransactions;
  final List<ProductCollectionRow> products;
  final List<RepaymentLogRow> repayments;

  const RepaymentSummaryData({
    required this.totalCollected,
    required this.totalExpected,
    required this.baseCollections,
    required this.collectionEfficiency,
    required this.totalOverdueCollected,
    this.totalOverdueRecovered = 0.0,
    this.totalOverdueShortfall = 0.0,
    required this.fullPayoffAmount,
    required this.fullPayoffCount,
    required this.excessPaymentAmount,
    required this.excessPaymentCount,
    required this.statusCounts,
    required this.totalTransactions,
    required this.products,
    required this.repayments,
  });

  factory RepaymentSummaryData.fromJson(Map<String, dynamic> json) {
    final rawCounts = json['status_counts'] as Map<String, dynamic>? ?? {};
    final counts = rawCounts.map((k, v) => MapEntry(k, (v as num).toInt()));
    final ovCollected =
        (json['total_overdue_collected'] as num? ?? 0.0).toDouble();
    final ovRecovered = (json['total_overdue_recovered'] as num? ??
            json['total_overdue_collected'] as num? ??
            0.0)
        .toDouble();

    return RepaymentSummaryData(
      totalCollected: (json['total_collected'] as num? ?? 0.0).toDouble(),
      totalExpected: (json['total_expected'] as num? ?? 0.0).toDouble(),
      baseCollections: (json['base_collections'] as num? ?? 0.0).toDouble(),
      collectionEfficiency:
          (json['collection_efficiency'] as num? ?? 0.0).toDouble(),
      totalOverdueCollected: ovCollected,
      totalOverdueRecovered: ovRecovered,
      totalOverdueShortfall:
          (json['total_overdue_shortfall'] as num? ?? 0.0).toDouble(),
      fullPayoffAmount: (json['full_payoff_amount'] as num? ?? 0.0).toDouble(),
      fullPayoffCount: json['full_payoff_count'] as int? ?? 0,
      excessPaymentAmount:
          (json['excess_payment_amount'] as num? ?? 0.0).toDouble(),
      excessPaymentCount: json['excess_payment_count'] as int? ?? 0,
      statusCounts: counts,
      totalTransactions: json['total_transactions'] as int? ?? 0,
      products: (json['products'] as List<dynamic>? ?? [])
          .map((e) => ProductCollectionRow.fromJson(e as Map<String, dynamic>))
          .toList(),
      repayments: (json['repayments'] as List<dynamic>? ?? [])
          .map((e) => RepaymentLogRow.fromJson(e as Map<String, dynamic>))
          .toList(),
    );
  }
}

// --- PORTFOLIO & OFFICER PERFORMANCE ---

class OfficerPerformanceRow {
  final String clientId;
  final String clientName;
  final String phone;
  final String group;
  final String product;
  final double activeCredit;
  final double loanRepay;
  final double paidToLoan;
  final double loanBalance;
  final double savings;
  final double overdue;
  final String status;

  const OfficerPerformanceRow({
    required this.clientId,
    required this.clientName,
    required this.phone,
    required this.group,
    required this.product,
    required this.activeCredit,
    required this.loanRepay,
    required this.paidToLoan,
    required this.loanBalance,
    required this.savings,
    required this.overdue,
    required this.status,
  });

  factory OfficerPerformanceRow.fromJson(Map<String, dynamic> json) {
    return OfficerPerformanceRow(
      clientId: (json['client_id'] ?? '') as String,
      clientName: (json['client_name'] ?? '') as String,
      phone: (json['phone'] ?? '') as String,
      group: (json['group'] ?? '') as String,
      product: (json['product'] ?? '') as String,
      activeCredit: (json['active_credit'] as num? ?? 0.0).toDouble(),
      loanRepay: (json['loan_repay'] as num? ?? 0.0).toDouble(),
      paidToLoan: (json['paid_to_loan'] as num? ?? 0.0).toDouble(),
      loanBalance: (json['loan_balance'] as num? ?? 0.0).toDouble(),
      savings: (json['savings'] as num? ?? 0.0).toDouble(),
      overdue: (json['overdue'] as num? ?? 0.0).toDouble(),
      status: (json['status'] ?? 'Unknown') as String,
    );
  }
}

class PortfolioPerformanceData {
  final int activeLoans;
  final double totalPortfolio;
  final double parPercentage;
  final List<String> officersList;
  final List<OfficerPerformanceRow> officerRecords;
  final Map<String, int> riskDistribution;

  const PortfolioPerformanceData({
    required this.activeLoans,
    required this.totalPortfolio,
    required this.parPercentage,
    required this.officersList,
    required this.officerRecords,
    required this.riskDistribution,
  });

  factory PortfolioPerformanceData.fromJson(Map<String, dynamic> json) {
    final rawRisk = json['risk_distribution'] as Map<String, dynamic>? ?? {};
    final risk = rawRisk.map((k, v) => MapEntry(k, (v as num).toInt()));

    return PortfolioPerformanceData(
      activeLoans: json['active_loans'] as int? ?? 0,
      totalPortfolio: (json['total_portfolio'] as num? ?? 0.0).toDouble(),
      parPercentage: (json['par_percentage'] as num? ?? 0.0).toDouble(),
      officersList: (json['officers_list'] as List<dynamic>? ?? [])
          .map((e) => e.toString())
          .toList(),
      officerRecords: (json['officer_records'] as List<dynamic>? ?? [])
          .map((e) => OfficerPerformanceRow.fromJson(e as Map<String, dynamic>))
          .toList(),
      riskDistribution: risk,
    );
  }
}

// --- AREA COMPARISON (AM EXCLUSIVE) ---

class AreaBranchRow {
  final String branch;
  final int peopleOnLoan;
  final int activeLoans;
  final int activeSavers;
  final double totalSavings;
  final double collectionsReceived;
  final double expectedCollections;
  final double collectionEfficiency;
  final double outstandingPortfolio;
  final double parPercentage;
  final String status;
  final double overdueAmount;
  final double overdueRecovered;
  final double recoveryRatePct;

  const AreaBranchRow({
    required this.branch,
    required this.peopleOnLoan,
    required this.activeLoans,
    required this.activeSavers,
    required this.totalSavings,
    required this.collectionsReceived,
    required this.expectedCollections,
    required this.collectionEfficiency,
    required this.outstandingPortfolio,
    required this.parPercentage,
    required this.status,
    this.overdueAmount = 0.0,
    this.overdueRecovered = 0.0,
    this.recoveryRatePct = 0.0,
  });

  factory AreaBranchRow.fromJson(Map<String, dynamic> json) {
    return AreaBranchRow(
      branch: (json['branch'] ?? '') as String,
      peopleOnLoan: json['people_on_loan'] as int? ?? 0,
      activeLoans: json['active_loans'] as int? ?? 0,
      activeSavers: json['active_savers'] as int? ?? 0,
      totalSavings: (json['total_savings'] as num? ?? 0.0).toDouble(),
      collectionsReceived:
          (json['collections_received'] as num? ?? 0.0).toDouble(),
      expectedCollections:
          (json['expected_collections'] as num? ?? 0.0).toDouble(),
      collectionEfficiency:
          (json['collection_efficiency'] as num? ?? 0.0).toDouble(),
      outstandingPortfolio:
          (json['outstanding_portfolio'] as num? ?? 0.0).toDouble(),
      parPercentage: (json['par_percentage'] as num? ?? 0.0).toDouble(),
      status: (json['status'] ?? 'INACTIVE') as String,
      overdueAmount: (json['overdue_amount'] as num? ?? 0.0).toDouble(),
      overdueRecovered: (json['overdue_recovered'] as num? ?? 0.0).toDouble(),
      recoveryRatePct: (json['recovery_rate_pct'] as num? ?? 0.0).toDouble(),
    );
  }
}

class AreaComparisonData {
  final int totalBranches;
  final int totalPeopleOnLoan;
  final int totalActiveLoans;
  final int totalActiveSavers;
  final double totalAreaCollections;
  final double totalAreaExpected;
  final double overallEfficiency;
  final double totalAreaSavings;
  final double totalAreaPortfolio;
  final double overallPar;
  final double totalAreaOverdue;
  final double totalAreaRecovered;
  final double overallRecoveryRatePct;
  final List<AreaBranchRow> rows;

  const AreaComparisonData({
    required this.totalBranches,
    required this.totalPeopleOnLoan,
    required this.totalActiveLoans,
    required this.totalActiveSavers,
    required this.totalAreaCollections,
    required this.totalAreaExpected,
    required this.overallEfficiency,
    required this.totalAreaSavings,
    required this.totalAreaPortfolio,
    required this.overallPar,
    this.totalAreaOverdue = 0.0,
    this.totalAreaRecovered = 0.0,
    this.overallRecoveryRatePct = 0.0,
    required this.rows,
  });

  factory AreaComparisonData.fromJson(Map<String, dynamic> json) {
    return AreaComparisonData(
      totalBranches: json['total_branches'] as int? ?? 0,
      totalPeopleOnLoan: json['total_people_on_loan'] as int? ?? 0,
      totalActiveLoans: json['total_active_loans'] as int? ?? 0,
      totalActiveSavers: json['total_active_savers'] as int? ?? 0,
      totalAreaCollections:
          (json['total_area_collections'] as num? ?? 0.0).toDouble(),
      totalAreaExpected:
          (json['total_area_expected'] as num? ?? 0.0).toDouble(),
      overallEfficiency:
          (json['overall_efficiency'] as num? ?? 0.0).toDouble(),
      totalAreaSavings: (json['total_area_savings'] as num? ?? 0.0).toDouble(),
      totalAreaPortfolio:
          (json['total_area_portfolio'] as num? ?? 0.0).toDouble(),
      overallPar: (json['overall_par'] as num? ?? 0.0).toDouble(),
      totalAreaOverdue:
          (json['total_area_overdue'] as num? ?? 0.0).toDouble(),
      totalAreaRecovered:
          (json['total_area_recovered'] as num? ?? 0.0).toDouble(),
      overallRecoveryRatePct:
          (json['overall_recovery_rate_pct'] as num? ?? 0.0).toDouble(),
      rows: (json['rows'] as List<dynamic>? ?? [])
          .map((e) => AreaBranchRow.fromJson(e as Map<String, dynamic>))
          .toList(),
    );
  }
}

// --- MONTHLY EXECUTIVE SUITE ---

class MonthlyParityOfficer {
  final String officerId;
  final String name;
  final String? username;
  final String? fullName;

  const MonthlyParityOfficer({
    required this.officerId,
    required this.name,
    this.username,
    this.fullName,
  });

  factory MonthlyParityOfficer.fromJson(Map<String, dynamic> json) {
    return MonthlyParityOfficer(
      officerId: (json['officer_id'] ?? '') as String,
      name: (json['name'] ?? '') as String,
      username: json['username'] as String?,
      fullName: json['full_name'] as String?,
    );
  }
}

class MonthlyParityMetricRow {
  final String metric;
  final Map<String, dynamic> values;

  const MonthlyParityMetricRow({
    required this.metric,
    required this.values,
  });

  factory MonthlyParityMetricRow.fromJson(Map<String, dynamic> json) {
    return MonthlyParityMetricRow(
      metric: (json['metric'] ?? '') as String,
      values: (json['values'] as Map<String, dynamic>? ?? {}),
    );
  }
}

class MonthlyParitySummaryCards {
  final double disbursedPrincipal;
  final double upfrontFees;
  final double netActiveCredit;
  final double openingCredit;
  final double collections;
  final double closingCredit;
  final double openingSavings;
  final double savingsDeposits;
  final double savingsWithdrawals;
  final double closingSavings;
  final double bankDeposits;
  final double transportExpenses;
  final double stationeryExpenses;
  final double entertainmentExpenses;
  final double utilitiesExpenses;
  final double officeExpenses;
  final int activeLoans;
  final int activeSavers;
  final double glDebits;
  final double glCredits;
  final double glDiff;
  final bool isGlBalanced;

  const MonthlyParitySummaryCards({
    required this.disbursedPrincipal,
    required this.upfrontFees,
    required this.netActiveCredit,
    required this.openingCredit,
    required this.collections,
    required this.closingCredit,
    required this.openingSavings,
    required this.savingsDeposits,
    required this.savingsWithdrawals,
    required this.closingSavings,
    required this.bankDeposits,
    this.transportExpenses = 0.0,
    this.stationeryExpenses = 0.0,
    this.entertainmentExpenses = 0.0,
    this.utilitiesExpenses = 0.0,
    required this.officeExpenses,
    required this.activeLoans,
    required this.activeSavers,
    required this.glDebits,
    required this.glCredits,
    required this.glDiff,
    required this.isGlBalanced,
  });

  factory MonthlyParitySummaryCards.fromJson(Map<String, dynamic> json) {
    return MonthlyParitySummaryCards(
      disbursedPrincipal:
          (json['disbursed_principal'] as num? ?? 0.0).toDouble(),
      upfrontFees: (json['upfront_fees'] as num? ?? 0.0).toDouble(),
      netActiveCredit: (json['net_active_credit'] as num? ?? 0.0).toDouble(),
      openingCredit: (json['opening_credit'] as num? ?? 0.0).toDouble(),
      collections: (json['collections'] as num? ?? 0.0).toDouble(),
      closingCredit: (json['closing_credit'] as num? ?? 0.0).toDouble(),
      openingSavings: (json['opening_savings'] as num? ?? 0.0).toDouble(),
      savingsDeposits: (json['savings_deposits'] as num? ?? 0.0).toDouble(),
      savingsWithdrawals:
          (json['savings_withdrawals'] as num? ?? 0.0).toDouble(),
      closingSavings: (json['closing_savings'] as num? ?? 0.0).toDouble(),
      bankDeposits: (json['bank_deposits'] as num? ?? 0.0).toDouble(),
      transportExpenses: (json['transport_expenses'] as num? ?? 0.0).toDouble(),
      stationeryExpenses:
          (json['stationery_expenses'] as num? ?? 0.0).toDouble(),
      entertainmentExpenses:
          (json['entertainment_expenses'] as num? ?? 0.0).toDouble(),
      utilitiesExpenses: (json['utilities_expenses'] as num? ?? 0.0).toDouble(),
      officeExpenses: (json['office_expenses'] as num? ?? 0.0).toDouble(),
      activeLoans: json['active_loans'] as int? ?? 0,
      activeSavers: json['active_savers'] as int? ?? 0,
      glDebits: (json['gl_debits'] as num? ?? 0.0).toDouble(),
      glCredits: (json['gl_credits'] as num? ?? 0.0).toDouble(),
      glDiff: (json['gl_diff'] as num? ?? 0.0).toDouble(),
      isGlBalanced: json['is_gl_balanced'] as bool? ?? false,
    );
  }
}

class MonthlyParityData {
  final int year;
  final int month;
  final String monthLabel;
  final String branchId;
  final String branchName;
  final String totalColName;
  final List<MonthlyParityOfficer> officers;
  final List<MonthlyParityMetricRow> rows;
  final MonthlyParitySummaryCards summaryCards;

  const MonthlyParityData({
    required this.year,
    required this.month,
    required this.monthLabel,
    required this.branchId,
    required this.branchName,
    required this.totalColName,
    required this.officers,
    required this.rows,
    required this.summaryCards,
  });

  factory MonthlyParityData.fromJson(Map<String, dynamic> json) {
    final now = DateTime.now();
    return MonthlyParityData(
      year: json['year'] as int? ?? now.year,
      month: json['month'] as int? ?? now.month,
      monthLabel: (json['month_label'] ?? '') as String,
      branchId: (json['branch_id'] ?? '') as String,
      branchName: (json['branch_name'] ?? '') as String,
      totalColName: (json['total_col_name'] ?? 'Branch Total') as String,
      officers: (json['officers'] as List<dynamic>? ?? [])
          .map((e) => MonthlyParityOfficer.fromJson(e as Map<String, dynamic>))
          .toList(),
      rows: (json['rows'] as List<dynamic>? ?? [])
          .map(
              (e) => MonthlyParityMetricRow.fromJson(e as Map<String, dynamic>))
          .toList(),
      summaryCards: MonthlyParitySummaryCards.fromJson(
          json['summary_cards'] as Map<String, dynamic>? ?? {}),
    );
  }
}

class OfficialTrialBalanceRow {
  final String section;
  final String item;
  final double debit;
  final double credit;

  const OfficialTrialBalanceRow({
    required this.section,
    required this.item,
    required this.debit,
    required this.credit,
  });

  factory OfficialTrialBalanceRow.fromJson(Map<String, dynamic> json) {
    return OfficialTrialBalanceRow(
      section: (json['section'] ?? '') as String,
      item: (json['item'] ?? '') as String,
      debit: (json['debit'] as num? ?? 0.0).toDouble(),
      credit: (json['credit'] as num? ?? 0.0).toDouble(),
    );
  }
}

class OfficialTrialBalanceData {
  final List<OfficialTrialBalanceRow> rows;
  final double totalDebits;
  final double totalCredits;
  final double variance;
  final bool isBalanced;

  const OfficialTrialBalanceData({
    required this.rows,
    required this.totalDebits,
    required this.totalCredits,
    required this.variance,
    required this.isBalanced,
  });

  factory OfficialTrialBalanceData.fromJson(Map<String, dynamic> json) {
    return OfficialTrialBalanceData(
      rows: (json['rows'] as List<dynamic>? ?? [])
          .map((e) =>
              OfficialTrialBalanceRow.fromJson(e as Map<String, dynamic>))
          .toList(),
      totalDebits: (json['total_debits'] as num? ?? 0.0).toDouble(),
      totalCredits: (json['total_credits'] as num? ?? 0.0).toDouble(),
      variance: (json['variance'] as num? ?? 0.0).toDouble(),
      isBalanced: json['is_balanced'] as bool? ?? false,
    );
  }
}

class ReceiptsPaymentsItem {
  final String item;
  final String? subDetail;
  final double amount;

  const ReceiptsPaymentsItem({
    required this.item,
    this.subDetail,
    required this.amount,
  });

  factory ReceiptsPaymentsItem.fromJson(Map<String, dynamic> json) {
    return ReceiptsPaymentsItem(
      item: (json['item'] ?? '') as String,
      subDetail: json['sub_detail'] as String?,
      amount: (json['amount'] as num? ?? 0.0).toDouble(),
    );
  }
}

class OverdueMovementMemo {
  final double overdueBf;
  final double newlyOverdue;
  final double overdueRecovered;
  final double overdueCf;
  final double liveScheduleOverdueCf;

  const OverdueMovementMemo({
    this.overdueBf = 0.0,
    this.newlyOverdue = 0.0,
    this.overdueRecovered = 0.0,
    this.overdueCf = 0.0,
    this.liveScheduleOverdueCf = 0.0,
  });

  factory OverdueMovementMemo.fromJson(Map<String, dynamic> json) {
    return OverdueMovementMemo(
      overdueBf: (json['overdue_bf'] as num? ?? 0.0).toDouble(),
      newlyOverdue: (json['newly_overdue'] as num? ?? 0.0).toDouble(),
      overdueRecovered: (json['overdue_recovered'] as num? ?? 0.0).toDouble(),
      overdueCf: (json['overdue_cf'] as num? ?? 0.0).toDouble(),
      liveScheduleOverdueCf:
          (json['live_schedule_overdue_cf'] as num? ?? 0.0).toDouble(),
    );
  }
}

class ReceiptsPaymentsData {
  final List<ReceiptsPaymentsItem> receipts;
  final List<ReceiptsPaymentsItem> payments;
  final double totalReceipts;
  final double totalPayments;
  final double variance;
  final OverdueMovementMemo? overdueMovementMemo;

  const ReceiptsPaymentsData({
    required this.receipts,
    required this.payments,
    required this.totalReceipts,
    required this.totalPayments,
    required this.variance,
    this.overdueMovementMemo,
  });

  factory ReceiptsPaymentsData.fromJson(Map<String, dynamic> json) {
    final rawMemo = json['overdue_movement_memo'];
    return ReceiptsPaymentsData(
      receipts: (json['receipts'] as List<dynamic>? ?? [])
          .map((e) => ReceiptsPaymentsItem.fromJson(e as Map<String, dynamic>))
          .toList(),
      payments: (json['payments'] as List<dynamic>? ?? [])
          .map((e) => ReceiptsPaymentsItem.fromJson(e as Map<String, dynamic>))
          .toList(),
      totalReceipts: (json['total_receipts'] as num? ?? 0.0).toDouble(),
      totalPayments: (json['total_payments'] as num? ?? 0.0).toDouble(),
      variance: (json['variance'] as num? ?? 0.0).toDouble(),
      overdueMovementMemo: rawMemo is Map<String, dynamic>
          ? OverdueMovementMemo.fromJson(rawMemo)
          : null,
    );
  }
}

// --- STATEMENT A: MONTHLY DEPOSIT STATEMENT ---
class DepositStatementRow {
  final String programme;
  final int memberPrev;
  final int memberCurr;
  final int memberTotal;
  final double depositPrev;
  final double depositCurr;
  final double depositTotal;
  final int withdrawalPrevNo;
  final double withdrawalPrevAmount;
  final int withdrawalCurrNo;
  final double withdrawalCurrAmount;
  final int withdrawalTotalNo;
  final double withdrawalTotalAmount;
  final int returnPrevNo;
  final double returnPrevAmount;
  final int returnCurrNo;
  final double returnCurrAmount;
  final int returnTotalNo;
  final double returnTotalAmount;
  final int balanceNo;
  final double balanceAmount;

  const DepositStatementRow({
    required this.programme,
    required this.memberPrev,
    required this.memberCurr,
    required this.memberTotal,
    required this.depositPrev,
    required this.depositCurr,
    required this.depositTotal,
    required this.withdrawalPrevNo,
    required this.withdrawalPrevAmount,
    required this.withdrawalCurrNo,
    required this.withdrawalCurrAmount,
    required this.withdrawalTotalNo,
    required this.withdrawalTotalAmount,
    required this.returnPrevNo,
    required this.returnPrevAmount,
    required this.returnCurrNo,
    required this.returnCurrAmount,
    required this.returnTotalNo,
    required this.returnTotalAmount,
    required this.balanceNo,
    required this.balanceAmount,
  });

  factory DepositStatementRow.fromJson(Map<String, dynamic> json) {
    return DepositStatementRow(
      programme: (json['programme'] ?? '') as String,
      memberPrev: (json['member_prev'] as num?)?.toInt() ?? 0,
      memberCurr: (json['member_curr'] as num?)?.toInt() ?? 0,
      memberTotal: (json['member_total'] as num?)?.toInt() ?? 0,
      depositPrev: (json['deposit_prev'] as num? ?? 0.0).toDouble(),
      depositCurr: (json['deposit_curr'] as num? ?? 0.0).toDouble(),
      depositTotal: (json['deposit_total'] as num? ?? 0.0).toDouble(),
      withdrawalPrevNo: (json['withdrawal_prev_no'] as num?)?.toInt() ?? 0,
      withdrawalPrevAmount:
          (json['withdrawal_prev_amount'] as num? ?? 0.0).toDouble(),
      withdrawalCurrNo: (json['withdrawal_curr_no'] as num?)?.toInt() ?? 0,
      withdrawalCurrAmount:
          (json['withdrawal_curr_amount'] as num? ?? 0.0).toDouble(),
      withdrawalTotalNo: (json['withdrawal_total_no'] as num?)?.toInt() ?? 0,
      withdrawalTotalAmount:
          (json['withdrawal_total_amount'] as num? ?? 0.0).toDouble(),
      returnPrevNo: (json['return_prev_no'] as num?)?.toInt() ?? 0,
      returnPrevAmount: (json['return_prev_amount'] as num? ?? 0.0).toDouble(),
      returnCurrNo: (json['return_curr_no'] as num?)?.toInt() ?? 0,
      returnCurrAmount: (json['return_curr_amount'] as num? ?? 0.0).toDouble(),
      returnTotalNo: (json['return_total_no'] as num?)?.toInt() ?? 0,
      returnTotalAmount:
          (json['return_total_amount'] as num? ?? 0.0).toDouble(),
      balanceNo: (json['balance_no'] as num?)?.toInt() ?? 0,
      balanceAmount: (json['balance_amount'] as num? ?? 0.0).toDouble(),
    );
  }
}

class DepositStatementData {
  final List<DepositStatementRow> rows;

  const DepositStatementData({required this.rows});

  factory DepositStatementData.fromJson(Map<String, dynamic> json) {
    return DepositStatementData(
      rows: (json['rows'] as List<dynamic>? ?? [])
          .map((e) => DepositStatementRow.fromJson(e as Map<String, dynamic>))
          .toList(),
    );
  }
}

// --- STATEMENT B: MONTHLY CREDIT STATEMENT ---
class CreditStatementRow {
  final String section;
  final String item;
  final double monthly;
  final double weekly;
  final double daily;
  final double total;

  const CreditStatementRow({
    required this.section,
    required this.item,
    required this.monthly,
    required this.weekly,
    required this.daily,
    required this.total,
  });

  factory CreditStatementRow.fromJson(Map<String, dynamic> json) {
    return CreditStatementRow(
      section: (json['section'] ?? '') as String,
      item: (json['item'] ?? '') as String,
      monthly: (json['monthly'] as num? ?? 0.0).toDouble(),
      weekly: (json['weekly'] as num? ?? 0.0).toDouble(),
      daily: (json['daily'] as num? ?? 0.0).toDouble(),
      total: (json['total'] as num? ?? 0.0).toDouble(),
    );
  }
}

class CreditStatementData {
  final List<CreditStatementRow> rows;

  const CreditStatementData({required this.rows});

  factory CreditStatementData.fromJson(Map<String, dynamic> json) {
    return CreditStatementData(
      rows: (json['rows'] as List<dynamic>? ?? [])
          .map((e) => CreditStatementRow.fromJson(e as Map<String, dynamic>))
          .toList(),
    );
  }
}

class MonthlyExecutiveStatementsData {
  final String branchName;
  final String areaName;
  final String monthLabel;
  final int year;
  final int month;
  final OfficialTrialBalanceData trialBalance;
  final ReceiptsPaymentsData receiptsAndPayments;
  final DepositStatementData? depositStatement;
  final CreditStatementData? creditStatement;
  final OverdueMovementMemo? overdueMovementMemo;

  const MonthlyExecutiveStatementsData({
    required this.branchName,
    required this.areaName,
    required this.monthLabel,
    required this.year,
    required this.month,
    required this.trialBalance,
    required this.receiptsAndPayments,
    this.depositStatement,
    this.creditStatement,
    this.overdueMovementMemo,
  });

  factory MonthlyExecutiveStatementsData.fromJson(Map<String, dynamic> json) {
    final tb = OfficialTrialBalanceData.fromJson(
        json['trial_balance'] as Map<String, dynamic>? ?? {});
    final rp = ReceiptsPaymentsData.fromJson(
        json['receipts_and_payments'] as Map<String, dynamic>? ?? {});
    final now = DateTime.now();
    final yr = (json['year'] as num?)?.toInt() ?? now.year;
    final mo = (json['month'] as num?)?.toInt() ?? now.month;

    DepositStatementData? ds;
    if (json['deposit_statement'] != null &&
        json['deposit_statement'] is Map<String, dynamic>) {
      ds = DepositStatementData.fromJson(
          json['deposit_statement'] as Map<String, dynamic>);
    } else {
      ds = const DepositStatementData(rows: []);
    }

    CreditStatementData? cs;
    if (json['credit_statement'] != null &&
        json['credit_statement'] is Map<String, dynamic>) {
      cs = CreditStatementData.fromJson(
          json['credit_statement'] as Map<String, dynamic>);
    } else {
      cs = const CreditStatementData(rows: []);
    }

    final rawMemo = json['overdue_movement_memo'];
    return MonthlyExecutiveStatementsData(
      branchName: (json['branch_name'] ?? '') as String,
      areaName: (json['area_name'] ?? '') as String,
      monthLabel: (json['month_label'] ?? '') as String,
      year: yr,
      month: mo,
      trialBalance: tb,
      receiptsAndPayments: rp,
      depositStatement: ds,
      creditStatement: cs,
      overdueMovementMemo: rawMemo is Map<String, dynamic>
          ? OverdueMovementMemo.fromJson(rawMemo)
          : rp.overdueMovementMemo,
    );
  }
}

class BankStatementItem {
  final String bankName;
  final String accountNumber;
  final double openingBalance;
  final double bankCharges;
  final double bankInterest;
  final double closingBalance;

  const BankStatementItem({
    required this.bankName,
    required this.accountNumber,
    required this.openingBalance,
    required this.bankCharges,
    required this.bankInterest,
    required this.closingBalance,
  });

  factory BankStatementItem.fromJson(Map<String, dynamic> json) {
    return BankStatementItem(
      bankName: (json['bank_name'] ?? '') as String,
      accountNumber: (json['account_number'] ?? '') as String,
      openingBalance: (json['opening_balance'] as num? ?? 0.0).toDouble(),
      bankCharges: (json['bank_charges'] as num? ?? 0.0).toDouble(),
      bankInterest: (json['bank_interest'] as num? ?? 0.0).toDouble(),
      closingBalance: (json['closing_balance'] as num? ?? 0.0).toDouble(),
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'bank_name': bankName,
      'account_number': accountNumber,
      'opening_balance': openingBalance,
      'bank_charges': bankCharges,
      'bank_interest': bankInterest,
      'closing_balance': closingBalance,
    };
  }
}

class MonthlyReconciliationData {
  final List<BankStatementItem> banks;
  final double cashInHandBf;
  final double overdueBf;
  final double overdueCf;
  final double salesProfitMarkup;
  final double salesCashAndCarry;
  final double fundCashHoAssetReceipt;
  final double fundCashHoMainReceipt;
  final double fundCashOtherAreaReceipt;
  final double fundCashBranchReceipt;
  final double fundCashHoAssetPayment;
  final double fundCashHoMainPayment;
  final double fundCashBranchPayment;
  final double depositWithdrawal;
  final double lapseDepositReturn;
  final double paidToOtherSources;
  final double receivedFromOtherSources;
  final double retainedEarnings;
  final double headOfficeAssetAllocation;
  final double lapseDepositReserve;
  final double disbursedPrincipal;
  final double upfrontFees;
  final double savingsDeposits;
  final double collections;

  // Cumulative Trial Balance Expenses (Year-To-Date)
  final double tbSalary;
  final double tbRent;
  final double tbElectricity;
  final double tbStationery;
  final double tbEntertainment;
  final double tbTelephone;
  final double tbRepairOffice;
  final double tbTransport;
  final double tbTraining;
  final double tbOtherExpenses;

  // Cumulative Trial Balance Income (Year-To-Date)
  final double tbSalesProfit;
  final double tbDamagesFine;
  final double tbPassbook;
  final double tbScrapsSales;
  final double tbApplicationFee;

  // Cumulative Trial Balance Funds & Reserves (Year-To-Date)
  final double tbFundHoMain;
  final double tbFundBranch;
  final double tbFundOtherArea;
  final double tbFundInternal;
  final double tbContingency;

  // Authoritative GL Feeds & Bank Reconciliation Variance (BIA-SYS-RPO-001)
  final double bank1BookBalance;
  final double bank2BookBalance;
  final double bookBankBalance;
  final double bookVaultBalance;
  final double bankVariance;
  final double liveOverdueCf;
  final double ledgerSalariesMonth;
  final double ledgerExpensesMonth;
  final double ledgerBankDepositsMonth;
  final double ledgerBankWithdrawalsMonth;
  final double ledgerBankInterestMonth;
  final double ledgerBankChargesMonth;
  final String statementReference;
  final String reconciliationNotes;
  final String dataSource;

  const MonthlyReconciliationData({
    required this.banks,
    required this.cashInHandBf,
    required this.overdueBf,
    this.overdueCf = 0.0,
    required this.salesProfitMarkup,
    required this.salesCashAndCarry,
    required this.fundCashHoAssetReceipt,
    required this.fundCashHoMainReceipt,
    required this.fundCashOtherAreaReceipt,
    required this.fundCashBranchReceipt,
    required this.fundCashHoAssetPayment,
    required this.fundCashHoMainPayment,
    required this.fundCashBranchPayment,
    required this.depositWithdrawal,
    required this.lapseDepositReturn,
    required this.paidToOtherSources,
    required this.receivedFromOtherSources,
    required this.retainedEarnings,
    required this.headOfficeAssetAllocation,
    this.lapseDepositReserve = 0.0,
    this.disbursedPrincipal = 0.0,
    this.upfrontFees = 0.0,
    this.savingsDeposits = 0.0,
    this.collections = 0.0,
    this.tbSalary = 0.0,
    this.tbRent = 0.0,
    this.tbElectricity = 0.0,
    this.tbStationery = 0.0,
    this.tbEntertainment = 0.0,
    this.tbTelephone = 0.0,
    this.tbRepairOffice = 0.0,
    this.tbTransport = 0.0,
    this.tbTraining = 0.0,
    this.tbOtherExpenses = 0.0,
    this.tbSalesProfit = 0.0,
    this.tbDamagesFine = 0.0,
    this.tbPassbook = 0.0,
    this.tbScrapsSales = 0.0,
    this.tbApplicationFee = 0.0,
    this.tbFundHoMain = 0.0,
    this.tbFundBranch = 0.0,
    this.tbFundOtherArea = 0.0,
    this.tbFundInternal = 0.0,
    this.tbContingency = 0.0,
    this.bank1BookBalance = 0.0,
    this.bank2BookBalance = 0.0,
    this.bookBankBalance = 0.0,
    this.bookVaultBalance = 0.0,
    this.bankVariance = 0.0,
    this.liveOverdueCf = 0.0,
    this.ledgerSalariesMonth = 0.0,
    this.ledgerExpensesMonth = 0.0,
    this.ledgerBankDepositsMonth = 0.0,
    this.ledgerBankWithdrawalsMonth = 0.0,
    this.ledgerBankInterestMonth = 0.0,
    this.ledgerBankChargesMonth = 0.0,
    this.statementReference = '',
    this.reconciliationNotes = '',
    this.dataSource = 'GENERAL_LEDGER',
  });

  factory MonthlyReconciliationData.fromJson(Map<String, dynamic> json) {
    final rawBanks = json['banks'] as List<dynamic>? ?? [];
    return MonthlyReconciliationData(
      banks: rawBanks
          .map((b) => BankStatementItem.fromJson(b as Map<String, dynamic>))
          .toList(),
      cashInHandBf: (json['cash_in_hand_bf'] as num? ?? 0.0).toDouble(),
      overdueBf: (json['overdue_bf'] as num? ?? 0.0).toDouble(),
      overdueCf:
          (json['overdue_cf'] as num? ?? json['tb_overdue'] as num? ?? 0.0)
              .toDouble(),
      salesProfitMarkup:
          (json['sales_profit_markup'] as num? ?? 0.0).toDouble(),
      salesCashAndCarry:
          (json['sales_cash_and_carry'] as num? ?? 0.0).toDouble(),
      fundCashHoAssetReceipt:
          (json['fund_cash_ho_asset_receipt'] as num? ?? 0.0).toDouble(),
      fundCashHoMainReceipt:
          (json['fund_cash_ho_main_receipt'] as num? ?? 0.0).toDouble(),
      fundCashOtherAreaReceipt:
          (json['fund_cash_other_area_receipt'] as num? ?? 0.0).toDouble(),
      fundCashBranchReceipt:
          (json['fund_cash_branch_receipt'] as num? ?? 0.0).toDouble(),
      fundCashHoAssetPayment:
          (json['fund_cash_ho_asset_payment'] as num? ?? 0.0).toDouble(),
      fundCashHoMainPayment:
          (json['fund_cash_ho_main_payment'] as num? ?? 0.0).toDouble(),
      fundCashBranchPayment:
          (json['fund_cash_branch_payment'] as num? ?? 0.0).toDouble(),
      depositWithdrawal: (json['deposit_withdrawal'] as num? ?? 0.0).toDouble(),
      lapseDepositReturn:
          (json['lapse_deposit_return'] as num? ?? 0.0).toDouble(),
      paidToOtherSources:
          (json['paid_to_other_sources'] as num? ?? 0.0).toDouble(),
      receivedFromOtherSources:
          (json['received_from_other_sources'] as num? ?? 0.0).toDouble(),
      retainedEarnings: (json['retained_earnings'] as num? ?? 0.0).toDouble(),
      headOfficeAssetAllocation:
          (json['head_office_asset_allocation'] as num? ?? 0.0).toDouble(),
      lapseDepositReserve:
          (json['lapse_deposit_reserve'] as num? ?? 0.0).toDouble(),
      disbursedPrincipal:
          (json['disbursed_principal'] as num? ?? 0.0).toDouble(),
      upfrontFees: (json['upfront_fees'] as num? ?? 0.0).toDouble(),
      savingsDeposits: (json['savings_deposits'] as num? ?? 0.0).toDouble(),
      collections: (json['collections'] as num? ?? 0.0).toDouble(),
      tbSalary: (json['tb_salary'] as num? ?? 0.0).toDouble(),
      tbRent: (json['tb_rent'] as num? ?? 0.0).toDouble(),
      tbElectricity: (json['tb_electricity'] as num? ?? 0.0).toDouble(),
      tbStationery: (json['tb_stationery'] as num? ?? 0.0).toDouble(),
      tbEntertainment: (json['tb_entertainment'] as num? ?? 0.0).toDouble(),
      tbTelephone: (json['tb_telephone'] as num? ?? 0.0).toDouble(),
      tbRepairOffice: (json['tb_repair_office'] as num? ?? 0.0).toDouble(),
      tbTransport: (json['tb_transport'] as num? ?? 0.0).toDouble(),
      tbTraining: (json['tb_training'] as num? ?? 0.0).toDouble(),
      tbOtherExpenses: (json['tb_other_expenses'] as num? ?? 0.0).toDouble(),
      tbSalesProfit: (json['tb_sales_profit'] as num? ?? 0.0).toDouble(),
      tbDamagesFine: (json['tb_damages_fine'] as num? ?? 0.0).toDouble(),
      tbPassbook: (json['tb_passbook'] as num? ?? 0.0).toDouble(),
      tbScrapsSales: (json['tb_scraps_sales'] as num? ?? 0.0).toDouble(),
      tbApplicationFee: (json['tb_application_fee'] as num? ?? 0.0).toDouble(),
      tbFundHoMain: (json['tb_fund_ho_main'] as num? ?? 0.0).toDouble(),
      tbFundBranch: (json['tb_fund_branch'] as num? ?? 0.0).toDouble(),
      tbFundOtherArea: (json['tb_fund_other_area'] as num? ?? 0.0).toDouble(),
      tbFundInternal: (json['tb_fund_internal'] as num? ?? 0.0).toDouble(),
      tbContingency: (json['tb_contingency'] as num? ?? 0.0).toDouble(),
      bank1BookBalance: (json['bank1_book_balance'] as num? ?? 0.0).toDouble(),
      bank2BookBalance: (json['bank2_book_balance'] as num? ?? 0.0).toDouble(),
      bookBankBalance: (json['book_bank_balance'] as num? ?? 0.0).toDouble(),
      bookVaultBalance: (json['book_vault_balance'] as num? ?? 0.0).toDouble(),
      bankVariance: (json['bank_variance'] as num? ?? 0.0).toDouble(),
      liveOverdueCf:
          (json['live_overdue_cf'] as num? ?? json['overdue_cf'] as num? ?? 0.0)
              .toDouble(),
      ledgerSalariesMonth:
          (json['ledger_salaries_month'] as num? ?? 0.0).toDouble(),
      ledgerExpensesMonth:
          (json['ledger_expenses_month'] as num? ?? 0.0).toDouble(),
      ledgerBankDepositsMonth:
          (json['ledger_bank_deposits_month'] as num? ?? 0.0).toDouble(),
      ledgerBankWithdrawalsMonth:
          (json['ledger_bank_withdrawals_month'] as num? ?? 0.0).toDouble(),
      ledgerBankInterestMonth:
          (json['ledger_bank_interest_month'] as num? ?? 0.0).toDouble(),
      ledgerBankChargesMonth:
          (json['ledger_bank_charges_month'] as num? ?? 0.0).toDouble(),
      statementReference:
          (json['statement_reference'] ?? '').toString(),
      reconciliationNotes:
          (json['reconciliation_notes'] ?? '').toString(),
      dataSource:
          (json['data_source'] ?? 'GENERAL_LEDGER').toString(),
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'banks': banks.map((b) => b.toJson()).toList(),
      'cash_in_hand_bf': cashInHandBf,
      'overdue_bf': overdueBf,
      'overdue_cf': overdueCf,
      'tb_overdue': overdueCf,
      'sales_profit_markup': salesProfitMarkup,
      'sales_cash_and_carry': salesCashAndCarry,
      'fund_cash_ho_asset_receipt': fundCashHoAssetReceipt,
      'fund_cash_ho_main_receipt': fundCashHoMainReceipt,
      'fund_cash_other_area_receipt': fundCashOtherAreaReceipt,
      'fund_cash_branch_receipt': fundCashBranchReceipt,
      'fund_cash_ho_asset_payment': fundCashHoAssetPayment,
      'fund_cash_ho_main_payment': fundCashHoMainPayment,
      'fund_cash_branch_payment': fundCashBranchPayment,
      'deposit_withdrawal': depositWithdrawal,
      'lapse_deposit_return': lapseDepositReturn,
      'paid_to_other_sources': paidToOtherSources,
      'received_from_other_sources': receivedFromOtherSources,
      'retainedEarnings': retainedEarnings,
      'headOfficeAssetAllocation': headOfficeAssetAllocation,
      'retained_earnings': retainedEarnings,
      'head_office_asset_allocation': headOfficeAssetAllocation,
      'lapse_deposit_reserve': lapseDepositReserve,
      'disbursed_principal': disbursedPrincipal,
      'upfront_fees': upfrontFees,
      'savings_deposits': savingsDeposits,
      'collections': collections,
      'tb_salary': tbSalary,
      'tb_rent': tbRent,
      'tb_electricity': tbElectricity,
      'tb_stationery': tbStationery,
      'tb_entertainment': tbEntertainment,
      'tb_telephone': tbTelephone,
      'tb_repair_office': tbRepairOffice,
      'tb_transport': tbTransport,
      'tb_training': tbTraining,
      'tb_other_expenses': tbOtherExpenses,
      'tb_sales_profit': tbSalesProfit,
      'tb_damages_fine': tbDamagesFine,
      'tb_passbook': tbPassbook,
      'tb_scraps_sales': tbScrapsSales,
      'tb_application_fee': tbApplicationFee,
      'tb_fund_ho_main': tbFundHoMain,
      'tb_fund_branch': tbFundBranch,
      'tb_fund_other_area': tbFundOtherArea,
      'tb_fund_internal': tbFundInternal,
      'tb_contingency': tbContingency,
      'statement_reference': statementReference,
      'reconciliation_notes': reconciliationNotes,
    };
  }
}

// --- ANNEX-1 SUNDRY ACCOUNTS MODELS ---

class Annex1LineItem {
  final String code;
  final String name;
  final double amount;

  const Annex1LineItem({
    required this.code,
    required this.name,
    required this.amount,
  });

  factory Annex1LineItem.fromJson(Map<String, dynamic> json) {
    return Annex1LineItem(
      code: (json['code'] ?? '') as String,
      name: (json['name'] ?? '') as String,
      amount: (json['amount'] as num? ?? 0.0).toDouble(),
    );
  }
}

class Annex1CategoryGroup {
  final String categoryCode;
  final String categoryName;
  final double subtotal;
  final List<Annex1LineItem> items;

  const Annex1CategoryGroup({
    required this.categoryCode,
    required this.categoryName,
    required this.subtotal,
    required this.items,
  });

  factory Annex1CategoryGroup.fromJson(Map<String, dynamic> json) {
    return Annex1CategoryGroup(
      categoryCode: (json['category_code'] ?? '') as String,
      categoryName: (json['category_name'] ?? '') as String,
      subtotal: (json['subtotal'] as num? ?? 0.0).toDouble(),
      items: (json['items'] as List<dynamic>? ?? [])
          .map((e) => Annex1LineItem.fromJson(e as Map<String, dynamic>))
          .toList(),
    );
  }
}

class Annex1ReportData {
  final String branchName;
  final int year;
  final int month;
  final String monthLabel;
  final List<Annex1LineItem> sundryReceipts;
  final List<Annex1CategoryGroup> sundryReceiptsGroups;
  final double totalSundryReceipts;
  final List<Annex1CategoryGroup> sundryPaymentsGroups;
  final double totalSundryPayments;

  const Annex1ReportData({
    required this.branchName,
    required this.year,
    required this.month,
    required this.monthLabel,
    required this.sundryReceipts,
    this.sundryReceiptsGroups = const [],
    required this.totalSundryReceipts,
    required this.sundryPaymentsGroups,
    required this.totalSundryPayments,
  });

  factory Annex1ReportData.fromJson(Map<String, dynamic> json) {
    final now = DateTime.now();
    return Annex1ReportData(
      branchName: (json['branch_name'] ?? '') as String,
      year: json['year'] as int? ?? now.year,
      month: json['month'] as int? ?? now.month,
      monthLabel: (json['month_label'] ?? '') as String,
      sundryReceipts: (json['sundry_receipts'] as List<dynamic>? ?? [])
          .map((e) => Annex1LineItem.fromJson(e as Map<String, dynamic>))
          .toList(),
      sundryReceiptsGroups: (json['sundry_receipts_groups'] as List<dynamic>? ?? [])
          .map((e) => Annex1CategoryGroup.fromJson(e as Map<String, dynamic>))
          .toList(),
      totalSundryReceipts:
          (json['total_sundry_receipts'] as num? ?? 0.0).toDouble(),
      sundryPaymentsGroups: (json['sundry_payments_groups'] as List<dynamic>? ??
              [])
          .map((e) => Annex1CategoryGroup.fromJson(e as Map<String, dynamic>))
          .toList(),
      totalSundryPayments:
          (json['total_sundry_payments'] as num? ?? 0.0).toDouble(),
    );
  }
}

// =============================================================================
// THREE-TIER MONTHLY REPORT VERIFICATION, SUBMISSION & ARCHIVAL WORKFLOW
// =============================================================================

class MonthlyWorkflowStatusModel {
  final String? id;
  final String branchId;
  final String areaName;
  final int year;
  final int month;
  final String status;
  final double disbursedPrincipal;
  final double upfrontFees;
  final double netActiveCredit;
  final double collections;
  final double closingCredit;
  final double closingSavings;
  final double vaultCashAcct1000;
  final double bankDepositsAcct1050;
  final bool isGlBalanced;
  final double glVariance;
  final String? bmName;
  final String? bmNotes;
  final String? bmSubmittedAt;
  final String? amName;
  final String? amNotes;
  final String? amEndorsedAt;
  final String? amQueryNotes;
  final String? adminName;
  final String? adminNotes;
  final String? adminLockedAt;
  final double parPct;
  final double overdueAmount;
  final double overdueRecovered;
  final double recoveryRatePct;
  final int defaultersCount;

  const MonthlyWorkflowStatusModel({
    this.id,
    required this.branchId,
    required this.areaName,
    required this.year,
    required this.month,
    required this.status,
    required this.disbursedPrincipal,
    required this.upfrontFees,
    required this.netActiveCredit,
    required this.collections,
    required this.closingCredit,
    required this.closingSavings,
    required this.vaultCashAcct1000,
    required this.bankDepositsAcct1050,
    required this.isGlBalanced,
    required this.glVariance,
    this.bmName,
    this.bmNotes,
    this.bmSubmittedAt,
    this.amName,
    this.amNotes,
    this.amEndorsedAt,
    this.amQueryNotes,
    this.adminName,
    this.adminNotes,
    this.adminLockedAt,
    this.parPct = 0.0,
    this.overdueAmount = 0.0,
    this.overdueRecovered = 0.0,
    this.recoveryRatePct = 0.0,
    this.defaultersCount = 0,
  });

  factory MonthlyWorkflowStatusModel.fromJson(Map<String, dynamic> json) {
    final now = DateTime.now();
    return MonthlyWorkflowStatusModel(
      id: json['id'] as String?,
      branchId: (json['branch_id'] ?? '') as String,
      areaName: (json['area_name'] ?? '') as String,
      year: json['year'] as int? ?? now.year,
      month: json['month'] as int? ?? now.month,
      status: (json['status'] ?? 'DRAFT') as String,
      disbursedPrincipal:
          (json['disbursed_principal'] as num? ?? 0.0).toDouble(),
      upfrontFees: (json['upfront_fees'] as num? ?? 0.0).toDouble(),
      netActiveCredit: (json['net_active_credit'] as num? ?? 0.0).toDouble(),
      collections: (json['collections'] as num? ?? 0.0).toDouble(),
      closingCredit: (json['closing_credit'] as num? ?? 0.0).toDouble(),
      closingSavings: (json['closing_savings'] as num? ?? 0.0).toDouble(),
      vaultCashAcct1000:
          (json['vault_cash_acct_1000'] as num? ?? 0.0).toDouble(),
      bankDepositsAcct1050:
          (json['bank_deposits_acct_1050'] as num? ?? 0.0).toDouble(),
      isGlBalanced: json['is_gl_balanced'] as bool? ?? false,
      glVariance: (json['gl_variance'] as num? ?? 0.0).toDouble(),
      bmName: json['bm_name'] as String?,
      bmNotes: json['bm_notes'] as String?,
      bmSubmittedAt: json['bm_submitted_at'] as String?,
      amName: json['am_name'] as String?,
      amNotes: json['am_notes'] as String?,
      amEndorsedAt: json['am_endorsed_at'] as String?,
      amQueryNotes: json['am_query_notes'] as String?,
      adminName: json['admin_name'] as String?,
      adminNotes: json['admin_notes'] as String?,
      adminLockedAt: json['admin_locked_at'] as String?,
      parPct: (json['par_pct'] as num? ?? 0.0).toDouble(),
      overdueAmount: (json['overdue_amount'] as num? ?? 0.0).toDouble(),
      overdueRecovered: (json['overdue_recovered'] as num? ?? 0.0).toDouble(),
      recoveryRatePct: (json['recovery_rate_pct'] as num? ?? 0.0).toDouble(),
      defaultersCount: (json['defaulters_count'] as num? ?? 0).toInt(),
    );
  }
}

class MonthlyWorkflowPendingBranchModel {
  final String branchId;
  final String branchName;
  final String? areaName;
  final int year;
  final int month;
  final String status;
  final double disbursedPrincipal;
  final double upfrontFees;
  final double netActiveCredit;
  final double collections;
  final double closingCredit;
  final double closingSavings;
  final double vaultCash;
  final double bankDeposits;
  final bool isGlBalanced;
  final double glVariance;
  final String? bmName;
  final String? bmNotes;
  final String? submittedAt;
  final String? amName;
  final String? amNotes;
  final String? amEndorsedAt;
  final String? amQueryNotes;
  final String? adminName;
  final String? adminNotes;
  final String? adminLockedAt;
  final double parPct;
  final double overdueAmount;
  final double overdueRecovered;
  final double recoveryRatePct;
  final int defaultersCount;

  const MonthlyWorkflowPendingBranchModel({
    required this.branchId,
    required this.branchName,
    this.areaName,
    required this.year,
    required this.month,
    required this.status,
    required this.disbursedPrincipal,
    this.upfrontFees = 0.0,
    this.netActiveCredit = 0.0,
    required this.collections,
    required this.closingCredit,
    required this.closingSavings,
    required this.vaultCash,
    this.bankDeposits = 0.0,
    required this.isGlBalanced,
    this.glVariance = 0.0,
    this.bmName,
    this.bmNotes,
    this.submittedAt,
    this.amName,
    this.amNotes,
    this.amEndorsedAt,
    this.amQueryNotes,
    this.adminName,
    this.adminNotes,
    this.adminLockedAt,
    this.parPct = 0.0,
    this.overdueAmount = 0.0,
    this.overdueRecovered = 0.0,
    this.recoveryRatePct = 0.0,
    this.defaultersCount = 0,
  });

  factory MonthlyWorkflowPendingBranchModel.fromJson(
      Map<String, dynamic> json) {
    final now = DateTime.now();
    return MonthlyWorkflowPendingBranchModel(
      branchId: (json['branch_id'] ?? '') as String,
      branchName: (json['branch_name'] ?? '') as String,
      areaName: json['area_name'] as String?,
      year: json['year'] as int? ?? now.year,
      month: json['month'] as int? ?? now.month,
      status: (json['status'] ?? 'DRAFT') as String,
      disbursedPrincipal:
          (json['disbursed_principal'] as num? ?? 0.0).toDouble(),
      upfrontFees: (json['upfront_fees'] as num? ?? 0.0).toDouble(),
      netActiveCredit: (json['net_active_credit'] as num? ?? 0.0).toDouble(),
      collections: (json['collections'] as num? ?? 0.0).toDouble(),
      closingCredit: (json['closing_credit'] as num? ?? 0.0).toDouble(),
      closingSavings: (json['closing_savings'] as num? ?? 0.0).toDouble(),
      vaultCash: (json['vault_cash'] as num? ?? 0.0).toDouble(),
      bankDeposits: (json['bank_deposits'] as num? ?? 0.0).toDouble(),
      isGlBalanced: json['is_gl_balanced'] as bool? ?? false,
      glVariance: (json['gl_variance'] as num? ?? 0.0).toDouble(),
      bmName: json['bm_name'] as String?,
      bmNotes: json['bm_notes'] as String?,
      submittedAt: json['submitted_at'] as String?,
      amName: json['am_name'] as String?,
      amNotes: json['am_notes'] as String?,
      amEndorsedAt: json['am_endorsed_at'] as String?,
      amQueryNotes: json['am_query_notes'] as String?,
      adminName: json['admin_name'] as String?,
      adminNotes: json['admin_notes'] as String?,
      adminLockedAt: json['admin_locked_at'] as String?,
      parPct: (json['par_pct'] as num? ?? 0.0).toDouble(),
      overdueAmount: (json['overdue_amount'] as num? ?? 0.0).toDouble(),
      overdueRecovered: (json['overdue_recovered'] as num? ?? 0.0).toDouble(),
      recoveryRatePct: (json['recovery_rate_pct'] as num? ?? 0.0).toDouble(),
      defaultersCount: (json['defaulters_count'] as num? ?? 0).toInt(),
    );
  }
}
