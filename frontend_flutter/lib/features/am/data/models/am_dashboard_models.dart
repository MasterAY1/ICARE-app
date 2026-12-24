// lib/features/am/data/models/am_dashboard_models.dart

class RegionalSummaryModel {
  final String areaName;
  final String businessDate;
  final int branchesCount;
  final int openBranchesCount;
  final int activeClients;
  final double activeCredit;
  final double outstandingPortfolio;
  final double totalSavings;
  final double todayExpected;
  final double todayCollected;
  final double compliancePct;
  final double vaultCashAcct1000;
  final String par;
  final int defaultersCount;
  final List<String> assignedBranches;
  final double overdueAmount;
  final double overdueRecovered;
  final int recoveryEventsCount;
  final double recoveryRatePct;
  final double parPct;
  final Map<String, dynamic>? parBand;
  final String period;
  final String periodLabel;
  final double disbursedPeriod;
  final int disbursedCountPeriod;
  final double disbursedToday;
  final double disbursedMonth;
  final double disbursedYtd;
  final double expectedPeriod;
  final double collectedPeriod;
  final double collectionRatePct;
  final int newClientsPeriod;
  final int closedClientsPeriod;
  final int netClientGrowthPeriod;
  final double netSavingsMovementPeriod;
  final double assetSalesValuePeriod;
  final int assetSalesUnitsPeriod;
  final double bankBalanceTotal;

  RegionalSummaryModel({
    required this.areaName,
    required this.businessDate,
    required this.branchesCount,
    required this.openBranchesCount,
    required this.activeClients,
    required this.activeCredit,
    required this.outstandingPortfolio,
    required this.totalSavings,
    required this.todayExpected,
    required this.todayCollected,
    required this.compliancePct,
    required this.vaultCashAcct1000,
    required this.par,
    required this.defaultersCount,
    required this.assignedBranches,
    this.overdueAmount = 0.0,
    this.overdueRecovered = 0.0,
    this.recoveryEventsCount = 0,
    this.recoveryRatePct = 0.0,
    this.parPct = 0.0,
    this.parBand,
    this.period = 'today',
    this.periodLabel = 'Today',
    this.disbursedPeriod = 0.0,
    this.disbursedCountPeriod = 0,
    this.disbursedToday = 0.0,
    this.disbursedMonth = 0.0,
    this.disbursedYtd = 0.0,
    this.expectedPeriod = 0.0,
    this.collectedPeriod = 0.0,
    this.collectionRatePct = 0.0,
    this.newClientsPeriod = 0,
    this.closedClientsPeriod = 0,
    this.netClientGrowthPeriod = 0,
    this.netSavingsMovementPeriod = 0.0,
    this.assetSalesValuePeriod = 0.0,
    this.assetSalesUnitsPeriod = 0,
    this.bankBalanceTotal = 0.0,
  });

  factory RegionalSummaryModel.fromJson(Map<String, dynamic> json) {
    final parStr = json['par']?.toString() ?? '0.0%';
    final parsedPar = (json['par_pct'] as num?)?.toDouble() ??
        (double.tryParse(parStr.replaceAll('%', '').trim()) ?? 0.0);
    return RegionalSummaryModel(
      areaName: json['area_name'] ?? 'Assigned Region',
      businessDate: json['business_date'] ?? '',
      branchesCount: (json['branches_count'] as num?)?.toInt() ?? 0,
      openBranchesCount: (json['open_branches_count'] as num?)?.toInt() ?? 0,
      activeClients: (json['active_clients'] as num?)?.toInt() ?? 0,
      activeCredit: (json['active_credit'] as num?)?.toDouble() ?? 0.0,
      outstandingPortfolio: (json['outstanding_portfolio'] as num?)?.toDouble() ?? 0.0,
      totalSavings: (json['total_savings'] as num?)?.toDouble() ?? 0.0,
      todayExpected: (json['today_expected'] as num?)?.toDouble() ?? 0.0,
      todayCollected: (json['today_collected'] as num?)?.toDouble() ?? 0.0,
      compliancePct: (json['compliance_pct'] as num?)?.toDouble() ?? 0.0,
      vaultCashAcct1000: (json['vault_cash_acct_1000'] as num?)?.toDouble() ?? 0.0,
      par: parStr,
      defaultersCount: (json['defaulters_count'] as num?)?.toInt() ?? 0,
      assignedBranches: (json['assigned_branches'] as List<dynamic>?)?.map((e) => e.toString()).toList() ?? [],
      overdueAmount: (json['overdue_amount'] as num?)?.toDouble() ?? 0.0,
      overdueRecovered: (json['overdue_recovered'] as num?)?.toDouble() ?? 0.0,
      recoveryEventsCount: (json['recovery_events_count'] as num?)?.toInt() ?? 0,
      recoveryRatePct: (json['recovery_rate_pct'] as num?)?.toDouble() ?? 0.0,
      parPct: parsedPar,
      parBand: json['par_band'] as Map<String, dynamic>?,
      period: json['period']?.toString() ?? 'today',
      periodLabel: json['period_label']?.toString() ?? 'Today',
      disbursedPeriod: (json['disbursed_period'] as num?)?.toDouble() ?? 0.0,
      disbursedCountPeriod: (json['disbursed_count_period'] as num?)?.toInt() ?? 0,
      disbursedToday: (json['disbursed_today'] as num?)?.toDouble() ?? 0.0,
      disbursedMonth: (json['disbursed_month'] as num?)?.toDouble() ?? 0.0,
      disbursedYtd: (json['disbursed_ytd'] as num?)?.toDouble() ?? 0.0,
      expectedPeriod: (json['expected_period'] as num?)?.toDouble() ?? 0.0,
      collectedPeriod: (json['collected_period'] as num?)?.toDouble() ?? 0.0,
      collectionRatePct: (json['collection_rate_pct'] as num?)?.toDouble() ?? 0.0,
      newClientsPeriod: (json['new_clients_period'] as num?)?.toInt() ?? 0,
      closedClientsPeriod: (json['closed_clients_period'] as num?)?.toInt() ?? 0,
      netClientGrowthPeriod: (json['net_client_growth_period'] as num?)?.toInt() ?? 0,
      netSavingsMovementPeriod: (json['net_savings_movement_period'] as num?)?.toDouble() ?? 0.0,
      assetSalesValuePeriod: (json['asset_sales_value_period'] as num?)?.toDouble() ?? 0.0,
      assetSalesUnitsPeriod: (json['asset_sales_units_period'] as num?)?.toInt() ?? 0,
      bankBalanceTotal: (json['bank_balance_total'] as num?)?.toDouble() ?? 0.0,
    );
  }

  Map<String, dynamic> toJson() => {
    'area_name': areaName,
    'business_date': businessDate,
    'branches_count': branchesCount,
    'open_branches_count': openBranchesCount,
    'active_clients': activeClients,
    'active_credit': activeCredit,
    'outstanding_portfolio': outstandingPortfolio,
    'total_savings': totalSavings,
    'today_expected': todayExpected,
    'today_collected': todayCollected,
    'compliance_pct': compliancePct,
    'vault_cash_acct_1000': vaultCashAcct1000,
    'par': par,
    'defaulters_count': defaultersCount,
    'assigned_branches': assignedBranches,
    'overdue_amount': overdueAmount,
    'overdue_recovered': overdueRecovered,
    'recovery_events_count': recoveryEventsCount,
    'recovery_rate_pct': recoveryRatePct,
    'par_pct': parPct,
    if (parBand != null) 'par_band': parBand,
    'period': period,
    'period_label': periodLabel,
    'disbursed_period': disbursedPeriod,
    'disbursed_count_period': disbursedCountPeriod,
    'disbursed_today': disbursedToday,
    'disbursed_month': disbursedMonth,
    'disbursed_ytd': disbursedYtd,
    'expected_period': expectedPeriod,
    'collected_period': collectedPeriod,
    'collection_rate_pct': collectionRatePct,
    'new_clients_period': newClientsPeriod,
    'closed_clients_period': closedClientsPeriod,
    'net_client_growth_period': netClientGrowthPeriod,
    'net_savings_movement_period': netSavingsMovementPeriod,
    'asset_sales_value_period': assetSalesValuePeriod,
    'asset_sales_units_period': assetSalesUnitsPeriod,
    'bank_balance_total': bankBalanceTotal,
  };
}

class BranchPerformanceItemModel {
  final String branchId;
  final String branchName;
  final String bmName;
  final bool isClosed;
  final String? closureReason;
  final double expectedCollection;
  final double collected;
  final double outstandingToday;
  final double compliancePct;
  final double vaultCashAcct1000;
  final String par;
  final int defaultersCount;
  final double cashVariance;
  final String eodStatus;
  final String operationalStatus;
  final int reversalsCount;
  final int loansDisbursedCount;
  final double principalDisbursedAmount;
  final double activeCreditDisbursedAmount;
  final int fullPaymentsCount;
  final double fullPaymentsActiveCredit;
  final int netLoanCount;
  final double netActiveCreditVolume;
  final double overdueAmount;
  final double overdueRecovered;
  final int recoveryEventsCount;
  final double recoveryRatePct;
  final double parPct;
  final Map<String, dynamic>? parBand;
  final double bankBalance;
  final double totalLiquidCash;
  final double disbursedPeriod;
  final int newClientsPeriod;
  final int closedClientsPeriod;
  final int netClientGrowthPeriod;
  final double netSavingsBalance;
  final double netSavingsMovementPeriod;
  final double assetSalesValuePeriod;
  final int assetSalesUnitsPeriod;

  BranchPerformanceItemModel({
    required this.branchId,
    required this.branchName,
    required this.bmName,
    required this.isClosed,
    this.closureReason,
    required this.expectedCollection,
    required this.collected,
    required this.outstandingToday,
    required this.compliancePct,
    required this.vaultCashAcct1000,
    required this.par,
    required this.defaultersCount,
    required this.cashVariance,
    required this.eodStatus,
    required this.operationalStatus,
    this.reversalsCount = 0,
    this.loansDisbursedCount = 0,
    this.principalDisbursedAmount = 0.0,
    this.activeCreditDisbursedAmount = 0.0,
    this.fullPaymentsCount = 0,
    this.fullPaymentsActiveCredit = 0.0,
    this.netLoanCount = 0,
    this.netActiveCreditVolume = 0.0,
    this.overdueAmount = 0.0,
    this.overdueRecovered = 0.0,
    this.recoveryEventsCount = 0,
    this.recoveryRatePct = 0.0,
    this.parPct = 0.0,
    this.parBand,
    this.bankBalance = 0.0,
    this.totalLiquidCash = 0.0,
    this.disbursedPeriod = 0.0,
    this.newClientsPeriod = 0,
    this.closedClientsPeriod = 0,
    this.netClientGrowthPeriod = 0,
    this.netSavingsBalance = 0.0,
    this.netSavingsMovementPeriod = 0.0,
    this.assetSalesValuePeriod = 0.0,
    this.assetSalesUnitsPeriod = 0,
  });

  factory BranchPerformanceItemModel.fromJson(Map<String, dynamic> json) {
    final parStr = json['par']?.toString() ?? '0.0%';
    final parsedPar = (json['par_pct'] as num?)?.toDouble() ??
        (double.tryParse(parStr.replaceAll('%', '').trim()) ?? 0.0);
    final vault = (json['vault_cash_acct_1000'] as num?)?.toDouble() ?? 0.0;
    final bank = (json['bank_balance'] as num?)?.toDouble() ?? 0.0;
    return BranchPerformanceItemModel(
      branchId: json['branch_id'] ?? '',
      branchName: json['branch_name'] ?? '',
      bmName: json['bm_name'] ?? 'Unassigned',
      isClosed: json['is_closed'] ?? false,
      closureReason: json['closure_reason'],
      expectedCollection: (json['expected_collection'] as num?)?.toDouble() ?? 0.0,
      collected: (json['collected'] as num?)?.toDouble() ?? 0.0,
      outstandingToday: (json['outstanding_today'] as num?)?.toDouble() ?? 0.0,
      compliancePct: (json['compliance_pct'] as num?)?.toDouble() ?? 0.0,
      vaultCashAcct1000: vault,
      par: parStr,
      defaultersCount: (json['defaulters_count'] as num?)?.toInt() ?? 0,
      cashVariance: (json['cash_variance'] as num?)?.toDouble() ?? 0.0,
      eodStatus: json['eod_status'] ?? 'PENDING',
      operationalStatus: json['operational_status'] ?? 'Unavailable',
      reversalsCount: (json['reversals_count'] as num?)?.toInt() ?? 0,
      loansDisbursedCount: (json['loans_disbursed_count'] as num?)?.toInt() ?? 0,
      principalDisbursedAmount: (json['principal_disbursed_amount'] as num?)?.toDouble() ?? 0.0,
      activeCreditDisbursedAmount: (json['active_credit_disbursed_amount'] as num?)?.toDouble() ?? 0.0,
      fullPaymentsCount: (json['full_payments_count'] as num?)?.toInt() ?? 0,
      fullPaymentsActiveCredit: (json['full_payments_active_credit'] as num?)?.toDouble() ?? 0.0,
      netLoanCount: (json['net_loan_count'] as num?)?.toInt() ?? 0,
      netActiveCreditVolume: (json['net_active_credit_volume'] as num?)?.toDouble() ?? 0.0,
      overdueAmount: (json['overdue_amount'] as num?)?.toDouble() ?? 0.0,
      overdueRecovered: (json['overdue_recovered'] as num?)?.toDouble() ?? 0.0,
      recoveryEventsCount: (json['recovery_events_count'] as num?)?.toInt() ?? 0,
      recoveryRatePct: (json['recovery_rate_pct'] as num?)?.toDouble() ?? 0.0,
      parPct: parsedPar,
      parBand: json['par_band'] as Map<String, dynamic>?,
      bankBalance: bank,
      totalLiquidCash: (json['total_liquid_cash'] as num?)?.toDouble() ?? (vault + bank),
      disbursedPeriod: (json['disbursed_period'] as num?)?.toDouble() ?? 0.0,
      newClientsPeriod: (json['new_clients_period'] as num?)?.toInt() ?? 0,
      closedClientsPeriod: (json['closed_clients_period'] as num?)?.toInt() ?? 0,
      netClientGrowthPeriod: (json['net_client_growth_period'] as num?)?.toInt() ?? 0,
      netSavingsBalance: (json['net_savings_balance'] as num?)?.toDouble() ?? 0.0,
      netSavingsMovementPeriod: (json['net_savings_movement_period'] as num?)?.toDouble() ?? 0.0,
      assetSalesValuePeriod: (json['asset_sales_value_period'] as num?)?.toDouble() ?? 0.0,
      assetSalesUnitsPeriod: (json['asset_sales_units_period'] as num?)?.toInt() ?? 0,
    );
  }
}

class OfficerProductivityItemModel {
  final String officerId;
  final String username;
  final String fullName;
  final int activeClientsCount;
  final double activePortfolio;
  final int loansDisbursedCount;
  final double principalDisbursedAmount;
  final double activeCreditDisbursedAmount;
  final int fullPaymentsCount;
  final double fullPaymentsActiveCredit;
  final int netLoanCount;
  final double netActiveCreditVolume;
  final double compliancePct;
  final String parPct;
  final double overdueAmount;
  final double overdueRecovered;
  final double recoveryRatePct;
  final int defaultersCount;
  final Map<String, dynamic>? parBand;

  OfficerProductivityItemModel({
    required this.officerId,
    required this.username,
    required this.fullName,
    required this.activeClientsCount,
    required this.activePortfolio,
    required this.loansDisbursedCount,
    required this.principalDisbursedAmount,
    required this.activeCreditDisbursedAmount,
    required this.fullPaymentsCount,
    required this.fullPaymentsActiveCredit,
    required this.netLoanCount,
    required this.netActiveCreditVolume,
    required this.compliancePct,
    required this.parPct,
    this.overdueAmount = 0.0,
    this.overdueRecovered = 0.0,
    this.recoveryRatePct = 0.0,
    this.defaultersCount = 0,
    this.parBand,
  });

  factory OfficerProductivityItemModel.fromJson(Map<String, dynamic> json) {
    return OfficerProductivityItemModel(
      officerId: json['officer_id'] ?? '',
      username: json['username'] ?? '',
      fullName: json['full_name'] ?? json['username'] ?? 'Credit Officer',
      activeClientsCount: (json['active_clients_count'] as num?)?.toInt() ?? 0,
      activePortfolio: (json['active_portfolio'] as num?)?.toDouble() ?? 0.0,
      loansDisbursedCount: (json['loans_disbursed_count'] as num?)?.toInt() ?? 0,
      principalDisbursedAmount: (json['principal_disbursed_amount'] as num?)?.toDouble() ?? 0.0,
      activeCreditDisbursedAmount: (json['active_credit_disbursed_amount'] as num?)?.toDouble() ?? 0.0,
      fullPaymentsCount: (json['full_payments_count'] as num?)?.toInt() ?? 0,
      fullPaymentsActiveCredit: (json['full_payments_active_credit'] as num?)?.toDouble() ?? 0.0,
      netLoanCount: (json['net_loan_count'] as num?)?.toInt() ?? 0,
      netActiveCreditVolume: (json['net_active_credit_volume'] as num?)?.toDouble() ?? 0.0,
      compliancePct: (json['compliance_pct'] as num?)?.toDouble() ?? 0.0,
      parPct: json['par_pct']?.toString() ?? '0.0%',
      overdueAmount: (json['overdue_amount'] as num?)?.toDouble() ?? 0.0,
      overdueRecovered: (json['overdue_recovered'] as num?)?.toDouble() ?? 0.0,
      recoveryRatePct: (json['recovery_rate_pct'] as num?)?.toDouble() ?? 0.0,
      defaultersCount: (json['defaulters_count'] as num?)?.toInt() ?? 0,
      parBand: json['par_band'] as Map<String, dynamic>?,
    );
  }

  Map<String, dynamic> toJson() => {
    'officer_id': officerId,
    'username': username,
    'full_name': fullName,
    'active_clients_count': activeClientsCount,
    'active_portfolio': activePortfolio,
    'loans_disbursed_count': loansDisbursedCount,
    'principal_disbursed_amount': principalDisbursedAmount,
    'active_credit_disbursed_amount': activeCreditDisbursedAmount,
    'full_payments_count': fullPaymentsCount,
    'full_payments_active_credit': fullPaymentsActiveCredit,
    'net_loan_count': netLoanCount,
    'net_active_credit_volume': netActiveCreditVolume,
    'compliance_pct': compliancePct,
    'par_pct': parPct,
    'overdue_amount': overdueAmount,
    'overdue_recovered': overdueRecovered,
    'recovery_rate_pct': recoveryRatePct,
    'defaulters_count': defaultersCount,
    if (parBand != null) 'par_band': parBand,
  };
}

class BranchOfficerProductivityResponseModel {
  final String branchId;
  final String branchName;
  final String startDate;
  final String endDate;
  final List<OfficerProductivityItemModel> officers;

  BranchOfficerProductivityResponseModel({
    required this.branchId,
    required this.branchName,
    required this.startDate,
    required this.endDate,
    required this.officers,
  });

  factory BranchOfficerProductivityResponseModel.fromJson(Map<String, dynamic> json) {
    return BranchOfficerProductivityResponseModel(
      branchId: json['branch_id'] ?? '',
      branchName: json['branch_name'] ?? '',
      startDate: json['start_date'] ?? '',
      endDate: json['end_date'] ?? '',
      officers: (json['officers'] as List<dynamic>?)
              ?.map((e) => OfficerProductivityItemModel.fromJson(e as Map<String, dynamic>))
              .toList() ??
          [],
    );
  }
}

class PendingHighValueLoanItemModel {
  final String loanId;
  final String branchId;
  final String branchName;
  final String clientId;
  final String clientName;
  final String clientCode;
  final String officer;
  final String loanProduct;
  final double loanAmount;
  final String applicationDate;
  final String escalationReason;
  final String? qualificationAction;
  final String? riskGrade;
  final int historicalMissedCount;
  final int pastDefaulterFlags;
  final Map<String, dynamic>? creditHistory;

  PendingHighValueLoanItemModel({
    required this.loanId,
    required this.branchId,
    required this.branchName,
    required this.clientId,
    required this.clientName,
    required this.clientCode,
    required this.officer,
    required this.loanProduct,
    required this.loanAmount,
    required this.applicationDate,
    required this.escalationReason,
    this.qualificationAction,
    this.riskGrade,
    this.historicalMissedCount = 0,
    this.pastDefaulterFlags = 0,
    this.creditHistory,
  });

  factory PendingHighValueLoanItemModel.fromJson(Map<String, dynamic> json) {
    return PendingHighValueLoanItemModel(
      loanId: json['loan_id'] ?? '',
      branchId: json['branch_id'] ?? '',
      branchName: json['branch_name'] ?? '',
      clientId: json['client_id'] ?? '',
      clientName: json['client_name'] ?? 'Unknown Client',
      clientCode: json['client_code'] ?? '',
      officer: json['officer'] ?? 'Officer',
      loanProduct: json['loan_product'] ?? 'Standard Loan',
      loanAmount: (json['loan_amount'] as num?)?.toDouble() ?? 0.0,
      applicationDate: json['application_date'] ?? '',
      escalationReason: json['escalation_reason'] ?? '',
      qualificationAction: json['qualification_action']?.toString(),
      riskGrade: json['risk_grade']?.toString(),
      historicalMissedCount: (json['historical_missed_count'] as num?)?.toInt() ?? 0,
      pastDefaulterFlags: (json['past_defaulter_flags'] as num?)?.toInt() ?? 0,
      creditHistory: json['credit_history'] as Map<String, dynamic>?,
    );
  }
}

class PendingBranchTransferItemModel {
  final String transferId;
  final String clientId;
  final String clientName;
  final String clientCode;
  final String sourceBranchId;
  final String sourceBranchName;
  final String destBranchId;
  final String destBranchName;
  final double outstandingBalance;
  final double savingsBalance;
  final String reason;
  final String requestedAt;

  PendingBranchTransferItemModel({
    required this.transferId,
    required this.clientId,
    required this.clientName,
    required this.clientCode,
    required this.sourceBranchId,
    required this.sourceBranchName,
    required this.destBranchId,
    required this.destBranchName,
    required this.outstandingBalance,
    required this.savingsBalance,
    required this.reason,
    required this.requestedAt,
  });

  factory PendingBranchTransferItemModel.fromJson(Map<String, dynamic> json) {
    return PendingBranchTransferItemModel(
      transferId: json['transfer_id'] ?? '',
      clientId: json['client_id'] ?? '',
      clientName: json['client_name'] ?? '',
      clientCode: json['client_code'] ?? '',
      sourceBranchId: json['source_branch_id'] ?? '',
      sourceBranchName: json['source_branch_name'] ?? '',
      destBranchId: json['dest_branch_id'] ?? '',
      destBranchName: json['dest_branch_name'] ?? '',
      outstandingBalance: (json['outstanding_balance'] as num?)?.toDouble() ?? 0.0,
      savingsBalance: (json['savings_balance'] as num?)?.toDouble() ?? 0.0,
      reason: json['reason'] ?? '',
      requestedAt: json['requested_at'] ?? '',
    );
  }
}

class PendingBranchEodItemModel {
  final String branchId;
  final String branchName;
  final String closureDate;
  final String masterCashbookStatus;
  final double cashVariance;
  final double vaultCash;
  final bool isConfirmed;
  final String status;
  final String? confirmedBy;
  final String? confirmedAt;
  final String? notes;

  PendingBranchEodItemModel({
    required this.branchId,
    required this.branchName,
    required this.closureDate,
    required this.masterCashbookStatus,
    required this.cashVariance,
    required this.vaultCash,
    required this.isConfirmed,
    required this.status,
    this.confirmedBy,
    this.confirmedAt,
    this.notes,
  });

  factory PendingBranchEodItemModel.fromJson(Map<String, dynamic> json) {
    return PendingBranchEodItemModel(
      branchId: json['branch_id'] ?? '',
      branchName: json['branch_name'] ?? '',
      closureDate: json['closure_date'] ?? '',
      masterCashbookStatus: json['master_cashbook_status'] ?? 'Open',
      cashVariance: (json['cash_variance'] as num?)?.toDouble() ?? 0.0,
      vaultCash: (json['vault_cash'] as num?)?.toDouble() ?? 0.0,
      isConfirmed: json['is_confirmed'] ?? false,
      status: json['status'] ?? 'PENDING',
      confirmedBy: json['confirmed_by'],
      confirmedAt: json['confirmed_at'],
      notes: json['notes'],
    );
  }
}

class PendingBranchReversalItemModel {
  final String requestId;
  final String branchId;
  final String branchName;
  final String recordId;
  final String recordType;
  final double amount;
  final String description;
  final String requestedBy;
  final String reason;
  final String createdAt;

  PendingBranchReversalItemModel({
    required this.requestId,
    required this.branchId,
    required this.branchName,
    required this.recordId,
    required this.recordType,
    required this.amount,
    required this.description,
    required this.requestedBy,
    required this.reason,
    required this.createdAt,
  });

  factory PendingBranchReversalItemModel.fromJson(Map<String, dynamic> json) {
    return PendingBranchReversalItemModel(
      requestId: json['request_id'] ?? '',
      branchId: json['branch_id'] ?? '',
      branchName: json['branch_name'] ?? 'Branch',
      recordId: json['record_id'] ?? '',
      recordType: json['record_type'] ?? 'Transaction',
      amount: (json['amount'] as num?)?.toDouble() ?? 0.0,
      description: json['description'] ?? '',
      requestedBy: json['requested_by'] ?? 'Staff',
      reason: json['reason'] ?? '',
      createdAt: json['created_at'] ?? '',
    );
  }
}

class PendingBranchWithdrawalItemModel {
  final String id;
  final String branchId;
  final String branchName;
  final String postingDate;
  final String category;
  final String categoryLabel;
  final double amount;
  final String reason;
  final String? reference;
  final String? beneficiary;
  final String requestedBy;
  final String requestedByName;
  final String status;
  final String statusLabel;
  final String? subAccountCode;
  final String? subAccountLabel;
  final String? bankAccountCode;
  final String? bankAccountLabel;
  final String createdAt;

  PendingBranchWithdrawalItemModel({
    required this.id,
    required this.branchId,
    required this.branchName,
    required this.postingDate,
    required this.category,
    this.categoryLabel = '',
    required this.amount,
    required this.reason,
    this.reference,
    this.beneficiary,
    this.requestedBy = '',
    this.requestedByName = 'Branch Manager',
    this.status = 'PENDING_AM',
    this.statusLabel = 'Pending Area Manager',
    this.subAccountCode,
    this.subAccountLabel,
    this.bankAccountCode,
    this.bankAccountLabel,
    this.createdAt = '',
  });

  factory PendingBranchWithdrawalItemModel.fromJson(Map<String, dynamic> json) {
    return PendingBranchWithdrawalItemModel(
      id: json['id']?.toString() ?? '',
      branchId: json['branch_id']?.toString() ?? '',
      branchName: json['branch_name']?.toString() ?? 'Branch',
      postingDate: json['posting_date']?.toString() ?? '',
      category: json['category']?.toString() ?? '',
      categoryLabel: json['category_label']?.toString() ?? '',
      amount: (json['amount'] as num?)?.toDouble() ?? 0.0,
      reason: json['reason']?.toString() ?? '',
      reference: json['reference']?.toString(),
      beneficiary: json['beneficiary']?.toString(),
      requestedBy: json['requested_by']?.toString() ?? '',
      requestedByName: json['requested_by_name']?.toString() ?? 'Branch Manager',
      status: json['status']?.toString() ?? 'PENDING_AM',
      statusLabel: json['status_label']?.toString() ?? 'Pending Area Manager',
      subAccountCode: json['sub_account_code']?.toString(),
      subAccountLabel: json['sub_account_label']?.toString(),
      bankAccountCode: json['bank_account_code']?.toString(),
      bankAccountLabel: json['bank_account_label']?.toString(),
      createdAt: json['created_at']?.toString() ?? '',
    );
  }
}

class AreaApprovalsHubModel {
  final List<PendingHighValueLoanItemModel> pendingHighValueLoans;
  final List<PendingBranchTransferItemModel> pendingBranchTransfers;
  final List<PendingBranchEodItemModel> pendingBranchEods;
  final List<PendingBranchReversalItemModel> pendingBranchReversals;
  final List<PendingBranchWithdrawalItemModel> pendingBranchWithdrawals;
  final bool canLockArea;

  AreaApprovalsHubModel({
    required this.pendingHighValueLoans,
    required this.pendingBranchTransfers,
    required this.pendingBranchEods,
    required this.pendingBranchReversals,
    this.pendingBranchWithdrawals = const [],
    required this.canLockArea,
  });

  factory AreaApprovalsHubModel.fromJson(Map<String, dynamic> json) {
    return AreaApprovalsHubModel(
      pendingHighValueLoans: (json['pending_high_value_loans'] as List<dynamic>?)
              ?.map((e) => PendingHighValueLoanItemModel.fromJson(e as Map<String, dynamic>))
              .toList() ??
          [],
      pendingBranchTransfers: (json['pending_branch_transfers'] as List<dynamic>?)
              ?.map((e) => PendingBranchTransferItemModel.fromJson(e as Map<String, dynamic>))
              .toList() ??
          [],
      pendingBranchEods: (json['pending_branch_eods'] as List<dynamic>?)
              ?.map((e) => PendingBranchEodItemModel.fromJson(e as Map<String, dynamic>))
              .toList() ??
          [],
      pendingBranchReversals: (json['pending_branch_reversals'] as List<dynamic>?)
              ?.map((e) => PendingBranchReversalItemModel.fromJson(e as Map<String, dynamic>))
              .toList() ??
          [],
      pendingBranchWithdrawals: (json['pending_branch_withdrawals'] as List<dynamic>?)
              ?.map((e) => PendingBranchWithdrawalItemModel.fromJson(e as Map<String, dynamic>))
              .toList() ??
          [],
      canLockArea: json['can_lock_area'] ?? false,
    );
  }
}

class AvailableHandoverReportModel {
  final String title;
  final String format;
  final String reportType;
  final String description;
  final bool isReady;

  AvailableHandoverReportModel({
    required this.title,
    required this.format,
    required this.reportType,
    required this.description,
    required this.isReady,
  });

  factory AvailableHandoverReportModel.fromJson(Map<String, dynamic> json) {
    return AvailableHandoverReportModel(
      title: json['title'] ?? '',
      format: json['format'] ?? 'Excel (.xlsx)',
      reportType: json['report_type'] ?? '',
      description: json['description'] ?? '',
      isReady: json['is_ready'] ?? false,
    );
  }
}

class BranchHandoverSummaryModel {
  final String branchId;
  final String branchName;
  final String bmName;
  final String targetDate;
  final bool isCashbookClosed;
  final double cashVariance;
  final List<AvailableHandoverReportModel> availableReports;

  BranchHandoverSummaryModel({
    required this.branchId,
    required this.branchName,
    required this.bmName,
    required this.targetDate,
    required this.isCashbookClosed,
    required this.cashVariance,
    required this.availableReports,
  });

  factory BranchHandoverSummaryModel.fromJson(Map<String, dynamic> json) {
    return BranchHandoverSummaryModel(
      branchId: json['branch_id'] ?? '',
      branchName: json['branch_name'] ?? '',
      bmName: json['bm_name'] ?? 'Branch Manager',
      targetDate: json['target_date'] ?? '',
      isCashbookClosed: json['is_cashbook_closed'] ?? false,
      cashVariance: (json['cash_variance'] as num?)?.toDouble() ?? 0.0,
      availableReports: (json['available_reports'] as List<dynamic>?)
              ?.map((e) => AvailableHandoverReportModel.fromJson(e as Map<String, dynamic>))
              .toList() ??
          [],
    );
  }
}

class AmDashboardDataModel {
  final RegionalSummaryModel regionalSummary;
  final List<BranchPerformanceItemModel> branchPerformance;
  final AreaApprovalsHubModel approvalsHub;

  AmDashboardDataModel({
    required this.regionalSummary,
    required this.branchPerformance,
    required this.approvalsHub,
  });

  factory AmDashboardDataModel.fromJson(Map<String, dynamic> json) {
    return AmDashboardDataModel(
      regionalSummary: RegionalSummaryModel.fromJson(json['regional_summary'] as Map<String, dynamic>),
      branchPerformance: (json['branch_performance'] as List<dynamic>?)
              ?.map((e) => BranchPerformanceItemModel.fromJson(e as Map<String, dynamic>))
              .toList() ??
          [],
      approvalsHub: AreaApprovalsHubModel.fromJson(json['approvals_hub'] as Map<String, dynamic>),
    );
  }
}
