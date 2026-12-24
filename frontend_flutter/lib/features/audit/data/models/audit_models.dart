// Dart Data Models for Phase 9: Audit Ledger & Audit Center.
// Matches api/schemas/audit.py schemas with null-safety and robust JSON parsing.

class BranchOptionModel {
  final String branchId;
  final String name;
  final String? code;

  BranchOptionModel({
    required this.branchId,
    required this.name,
    this.code,
  });

  factory BranchOptionModel.fromJson(Map<String, dynamic> json) {
    return BranchOptionModel(
      branchId: json['branch_id']?.toString() ?? '',
      name: json['name']?.toString() ?? '',
      code: json['code']?.toString(),
    );
  }
}

class OfficerOptionModel {
  final String id;
  final String username;
  final String fullName;
  final String displayName;
  final String? role;

  OfficerOptionModel({
    required this.id,
    required this.username,
    required this.fullName,
    required this.displayName,
    this.role,
  });

  factory OfficerOptionModel.fromJson(Map<String, dynamic> json) {
    return OfficerOptionModel(
      id: json['id']?.toString() ?? '',
      username: json['username']?.toString() ?? '',
      fullName: json['full_name']?.toString() ?? '',
      displayName: json['display_name']?.toString() ?? '',
      role: json['role']?.toString(),
    );
  }
}

class ProductOptionModel {
  final String productId;
  final String name;
  final String? code;

  ProductOptionModel({
    required this.productId,
    required this.name,
    this.code,
  });

  factory ProductOptionModel.fromJson(Map<String, dynamic> json) {
    return ProductOptionModel(
      productId: json['product_id']?.toString() ?? '',
      name: json['name']?.toString() ?? '',
      code: json['code']?.toString(),
    );
  }
}

class AuditMetaModel {
  final List<BranchOptionModel> branches;
  final List<OfficerOptionModel> officers;
  final List<ProductOptionModel> products;

  AuditMetaModel({
    required this.branches,
    required this.officers,
    required this.products,
  });

  factory AuditMetaModel.fromJson(Map<String, dynamic> json) {
    return AuditMetaModel(
      branches: (json['branches'] as List<dynamic>?)
              ?.map((e) => BranchOptionModel.fromJson(e as Map<String, dynamic>))
              .toList() ??
          [],
      officers: (json['officers'] as List<dynamic>?)
              ?.map((e) => OfficerOptionModel.fromJson(e as Map<String, dynamic>))
              .toList() ??
          [],
      products: (json['products'] as List<dynamic>?)
              ?.map((e) => ProductOptionModel.fromJson(e as Map<String, dynamic>))
              .toList() ??
          [],
    );
  }
}

class VarianceItemModel {
  final String source;
  final double expected;
  final double actual;
  final double variance;
  final String cause;

  VarianceItemModel({
    required this.source,
    required this.expected,
    required this.actual,
    required this.variance,
    required this.cause,
  });

  factory VarianceItemModel.fromJson(Map<String, dynamic> json) {
    return VarianceItemModel(
      source: json['source']?.toString() ?? '',
      expected: (json['expected'] as num?)?.toDouble() ?? 0.0,
      actual: (json['actual'] as num?)?.toDouble() ?? 0.0,
      variance: (json['variance'] as num?)?.toDouble() ?? 0.0,
      cause: json['cause']?.toString() ?? '',
    );
  }
}

class Integrity6WayModel {
  final String branchId;
  final String postingDate;
  final bool isBalanced;
  final String statusText;
  final String statusBadge;
  final double ledgerTotal;
  final double auditViewsTotal;
  final double coCashbooksTotal;
  final double masterCashbookTotal;
  final double dashboardTotal;
  final double reportsTotal;
  final List<VarianceItemModel> variances;

  Integrity6WayModel({
    required this.branchId,
    required this.postingDate,
    required this.isBalanced,
    required this.statusText,
    required this.statusBadge,
    required this.ledgerTotal,
    required this.auditViewsTotal,
    required this.coCashbooksTotal,
    required this.masterCashbookTotal,
    required this.dashboardTotal,
    required this.reportsTotal,
    required this.variances,
  });

  factory Integrity6WayModel.fromJson(Map<String, dynamic> json) {
    return Integrity6WayModel(
      branchId: json['branch_id']?.toString() ?? '',
      postingDate: json['posting_date']?.toString() ?? '',
      isBalanced: json['is_balanced'] == true,
      statusText: json['status_text']?.toString() ?? '',
      statusBadge: json['status_badge']?.toString() ?? 'MISMATCH',
      ledgerTotal: (json['ledger_total'] as num?)?.toDouble() ?? 0.0,
      auditViewsTotal: (json['audit_views_total'] as num?)?.toDouble() ?? 0.0,
      coCashbooksTotal: (json['co_cashbooks_total'] as num?)?.toDouble() ?? 0.0,
      masterCashbookTotal: (json['master_cashbook_total'] as num?)?.toDouble() ?? 0.0,
      dashboardTotal: (json['dashboard_total'] as num?)?.toDouble() ?? 0.0,
      reportsTotal: (json['reports_total'] as num?)?.toDouble() ?? 0.0,
      variances: (json['variances'] as List<dynamic>?)
              ?.map((e) => VarianceItemModel.fromJson(e as Map<String, dynamic>))
              .toList() ??
          [],
    );
  }
}

class AuditSummaryMetricsModel {
  final double totalAmount;
  final int totalCount;
  final double averageAmount;
  final String lastTransactionDate;
  final double highestAmount;

  AuditSummaryMetricsModel({
    required this.totalAmount,
    required this.totalCount,
    required this.averageAmount,
    required this.lastTransactionDate,
    required this.highestAmount,
  });

  factory AuditSummaryMetricsModel.fromJson(Map<String, dynamic> json) {
    return AuditSummaryMetricsModel(
      totalAmount: (json['total_amount'] as num?)?.toDouble() ?? 0.0,
      totalCount: (json['total_count'] as num?)?.toInt() ?? 0,
      averageAmount: (json['average_amount'] as num?)?.toDouble() ?? 0.0,
      lastTransactionDate: json['last_transaction_date']?.toString() ?? 'N/A',
      highestAmount: (json['highest_amount'] as num?)?.toDouble() ?? 0.0,
    );
  }
}

class FeeLedgerResponseModel {
  final AuditSummaryMetricsModel metrics;
  final List<Map<String, dynamic>> records;

  FeeLedgerResponseModel({
    required this.metrics,
    required this.records,
  });

  factory FeeLedgerResponseModel.fromJson(Map<String, dynamic> json) {
    return FeeLedgerResponseModel(
      metrics: AuditSummaryMetricsModel.fromJson(json['metrics'] as Map<String, dynamic>? ?? {}),
      records: (json['records'] as List<dynamic>?)
              ?.map((e) => Map<String, dynamic>.from(e as Map))
              .toList() ??
          [],
    );
  }
}

class TreasuryLedgerResponseModel {
  final AuditSummaryMetricsModel metrics;
  final List<Map<String, dynamic>> records;

  TreasuryLedgerResponseModel({
    required this.metrics,
    required this.records,
  });

  factory TreasuryLedgerResponseModel.fromJson(Map<String, dynamic> json) {
    return TreasuryLedgerResponseModel(
      metrics: AuditSummaryMetricsModel.fromJson(json['metrics'] as Map<String, dynamic>? ?? {}),
      records: (json['records'] as List<dynamic>?)
              ?.map((e) => Map<String, dynamic>.from(e as Map))
              .toList() ??
          [],
    );
  }
}

class SavingsSummaryMetricsModel {
  final double totalDeposits;
  final double totalWithdrawals;
  final double netSavingsMovement;
  final int transactionsCount;
  final int activeAccountsCount;

  SavingsSummaryMetricsModel({
    required this.totalDeposits,
    required this.totalWithdrawals,
    required this.netSavingsMovement,
    required this.transactionsCount,
    required this.activeAccountsCount,
  });

  factory SavingsSummaryMetricsModel.fromJson(Map<String, dynamic> json) {
    return SavingsSummaryMetricsModel(
      totalDeposits: (json['total_deposits'] as num?)?.toDouble() ?? 0.0,
      totalWithdrawals: (json['total_withdrawals'] as num?)?.toDouble() ?? 0.0,
      netSavingsMovement: (json['net_savings_movement'] as num?)?.toDouble() ?? 0.0,
      transactionsCount: (json['transactions_count'] as num?)?.toInt() ?? 0,
      activeAccountsCount: (json['active_accounts_count'] as num?)?.toInt() ?? 0,
    );
  }
}

class SavingsLedgerResponseModel {
  final SavingsSummaryMetricsModel metrics;
  final List<Map<String, dynamic>> records;

  SavingsLedgerResponseModel({
    required this.metrics,
    required this.records,
  });

  factory SavingsLedgerResponseModel.fromJson(Map<String, dynamic> json) {
    return SavingsLedgerResponseModel(
      metrics: SavingsSummaryMetricsModel.fromJson(json['metrics'] as Map<String, dynamic>? ?? {}),
      records: (json['records'] as List<dynamic>?)
              ?.map((e) => Map<String, dynamic>.from(e as Map))
              .toList() ??
          [],
    );
  }
}

class LoanDisbursementMetricsModel {
  final double totalPrincipalDisbursed;
  final int loansDisbursed;
  final double averagePrincipal;
  final int borrowersCount;
  final double activePortfolio;

  LoanDisbursementMetricsModel({
    required this.totalPrincipalDisbursed,
    required this.loansDisbursed,
    required this.averagePrincipal,
    required this.borrowersCount,
    required this.activePortfolio,
  });

  factory LoanDisbursementMetricsModel.fromJson(Map<String, dynamic> json) {
    return LoanDisbursementMetricsModel(
      totalPrincipalDisbursed: (json['total_principal_disbursed'] as num?)?.toDouble() ?? 0.0,
      loansDisbursed: (json['loans_disbursed'] as num?)?.toInt() ?? 0,
      averagePrincipal: (json['average_principal'] as num?)?.toDouble() ?? 0.0,
      borrowersCount: (json['borrowers_count'] as num?)?.toInt() ?? 0,
      activePortfolio: (json['active_portfolio'] as num?)?.toDouble() ?? 0.0,
    );
  }
}

class LoanRepaymentMetricsModel {
  final double totalRepaymentsCollected;
  final int repaymentCount;
  final double averageRepayment;
  final int activePayingClients;

  LoanRepaymentMetricsModel({
    required this.totalRepaymentsCollected,
    required this.repaymentCount,
    required this.averageRepayment,
    required this.activePayingClients,
  });

  factory LoanRepaymentMetricsModel.fromJson(Map<String, dynamic> json) {
    return LoanRepaymentMetricsModel(
      totalRepaymentsCollected: (json['total_repayments_collected'] as num?)?.toDouble() ?? 0.0,
      repaymentCount: (json['repayment_count'] as num?)?.toInt() ?? 0,
      averageRepayment: (json['average_repayment'] as num?)?.toDouble() ?? 0.0,
      activePayingClients: (json['active_paying_clients'] as num?)?.toInt() ?? 0,
    );
  }
}

class LoanLedgerResponseModel {
  final String viewType;
  final LoanDisbursementMetricsModel? disbursementMetrics;
  final LoanRepaymentMetricsModel? repaymentMetrics;
  final List<Map<String, dynamic>> records;

  LoanLedgerResponseModel({
    required this.viewType,
    this.disbursementMetrics,
    this.repaymentMetrics,
    required this.records,
  });

  factory LoanLedgerResponseModel.fromJson(Map<String, dynamic> json) {
    return LoanLedgerResponseModel(
      viewType: json['view_type']?.toString() ?? 'Loan Disbursements',
      disbursementMetrics: json['disbursement_metrics'] != null
          ? LoanDisbursementMetricsModel.fromJson(json['disbursement_metrics'] as Map<String, dynamic>)
          : null,
      repaymentMetrics: json['repayment_metrics'] != null
          ? LoanRepaymentMetricsModel.fromJson(json['repayment_metrics'] as Map<String, dynamic>)
          : null,
      records: (json['records'] as List<dynamic>?)
              ?.map((e) => Map<String, dynamic>.from(e as Map))
              .toList() ??
          [],
    );
  }
}

class CollectionPerformanceMetricsModel {
  final double expectedCollections;
  final double actualCollections;
  final double collectionVariance;
  final double meetingComplianceRatio;
  final int meetingsAudited;
  final int paidCount;

  CollectionPerformanceMetricsModel({
    required this.expectedCollections,
    required this.actualCollections,
    required this.collectionVariance,
    required this.meetingComplianceRatio,
    required this.meetingsAudited,
    required this.paidCount,
  });

  factory CollectionPerformanceMetricsModel.fromJson(Map<String, dynamic> json) {
    return CollectionPerformanceMetricsModel(
      expectedCollections: (json['expected_collections'] as num?)?.toDouble() ?? 0.0,
      actualCollections: (json['actual_collections'] as num?)?.toDouble() ?? 0.0,
      collectionVariance: (json['collection_variance'] as num?)?.toDouble() ?? 0.0,
      meetingComplianceRatio: (json['meeting_compliance_ratio'] as num?)?.toDouble() ?? 0.0,
      meetingsAudited: (json['meetings_audited'] as num?)?.toInt() ?? 0,
      paidCount: (json['paid_count'] as num?)?.toInt() ?? 0,
    );
  }
}

class CollectionPerformanceResponseModel {
  final CollectionPerformanceMetricsModel metrics;
  final List<Map<String, dynamic>> records;

  CollectionPerformanceResponseModel({
    required this.metrics,
    required this.records,
  });

  factory CollectionPerformanceResponseModel.fromJson(Map<String, dynamic> json) {
    return CollectionPerformanceResponseModel(
      metrics: CollectionPerformanceMetricsModel.fromJson(json['metrics'] as Map<String, dynamic>? ?? {}),
      records: (json['records'] as List<dynamic>?)
              ?.map((e) => Map<String, dynamic>.from(e as Map))
              .toList() ??
          [],
    );
  }
}

class ExceptionReportsResponseModel {
  final int totalExceptions;
  final int exceptionRulesEvaluated;
  final Map<String, List<Map<String, dynamic>>> details;

  ExceptionReportsResponseModel({
    required this.totalExceptions,
    required this.exceptionRulesEvaluated,
    required this.details,
  });

  factory ExceptionReportsResponseModel.fromJson(Map<String, dynamic> json) {
    final rawDetails = json['details'] as Map<String, dynamic>? ?? {};
    final parsedDetails = <String, List<Map<String, dynamic>>>{};
    rawDetails.forEach((key, value) {
      if (value is List) {
        parsedDetails[key] = value.map((e) => Map<String, dynamic>.from(e as Map)).toList();
      } else {
        parsedDetails[key] = [];
      }
    });

    return ExceptionReportsResponseModel(
      totalExceptions: (json['total_exceptions'] as num?)?.toInt() ?? 0,
      exceptionRulesEvaluated: (json['exception_rules_evaluated'] as num?)?.toInt() ?? parsedDetails.length,
      details: parsedDetails,
    );
  }
}

class UniversalExplorerResponseModel {
  final String query;
  final bool found;
  final List<Map<String, dynamic>> loans;
  final List<Map<String, dynamic>> repayments;
  final List<Map<String, dynamic>> savings;
  final List<Map<String, dynamic>> fees;
  final List<Map<String, dynamic>> treasuryTransactions;
  final List<Map<String, dynamic>> ledgerTransactions;
  final List<Map<String, dynamic>> auditLogs;

  UniversalExplorerResponseModel({
    required this.query,
    required this.found,
    required this.loans,
    required this.repayments,
    required this.savings,
    required this.fees,
    required this.treasuryTransactions,
    required this.ledgerTransactions,
    required this.auditLogs,
  });

  factory UniversalExplorerResponseModel.fromJson(Map<String, dynamic> json) {
    List<Map<String, dynamic>> parseList(dynamic val) {
      if (val is List) {
        return val.map((e) => Map<String, dynamic>.from(e as Map)).toList();
      }
      return [];
    }

    return UniversalExplorerResponseModel(
      query: json['query']?.toString() ?? '',
      found: json['found'] == true,
      loans: parseList(json['loans']),
      repayments: parseList(json['repayments']),
      savings: parseList(json['savings']),
      fees: parseList(json['fees']),
      treasuryTransactions: parseList(json['treasury_transactions']),
      ledgerTransactions: parseList(json['ledger_transactions']),
      auditLogs: parseList(json['audit_logs']),
    );
  }
}

class LoanTimelineResponseModel {
  final String loanId;
  final List<Map<String, dynamic>> timeline;

  LoanTimelineResponseModel({
    required this.loanId,
    required this.timeline,
  });

  factory LoanTimelineResponseModel.fromJson(Map<String, dynamic> json) {
    return LoanTimelineResponseModel(
      loanId: json['loan_id']?.toString() ?? '',
      timeline: (json['timeline'] as List<dynamic>?)
              ?.map((e) => Map<String, dynamic>.from(e as Map))
              .toList() ??
          [],
    );
  }
}

class RiskDistributionResponseModel {
  final String branchId;
  final Map<String, int> distribution;

  RiskDistributionResponseModel({
    required this.branchId,
    required this.distribution,
  });

  factory RiskDistributionResponseModel.fromJson(Map<String, dynamic> json) {
    final rawDist = json['distribution'] as Map<String, dynamic>? ?? {};
    final dist = <String, int>{};
    rawDist.forEach((key, val) {
      dist[key] = (val as num?)?.toInt() ?? 0;
    });
    return RiskDistributionResponseModel(
      branchId: json['branch_id']?.toString() ?? '',
      distribution: dist,
    );
  }
}

class ReconciliationRepairResponseModel {
  final int rebuiltOfficerCount;
  final bool masterCashbookRebuilt;
  final Integrity6WayModel verificationAfterRepair;

  ReconciliationRepairResponseModel({
    required this.rebuiltOfficerCount,
    required this.masterCashbookRebuilt,
    required this.verificationAfterRepair,
  });

  factory ReconciliationRepairResponseModel.fromJson(Map<String, dynamic> json) {
    return ReconciliationRepairResponseModel(
      rebuiltOfficerCount: (json['rebuilt_officer_count'] as num?)?.toInt() ?? 0,
      masterCashbookRebuilt: json['master_cashbook_rebuilt'] == true,
      verificationAfterRepair: Integrity6WayModel.fromJson(
        json['verification_after_repair'] as Map<String, dynamic>? ?? {},
      ),
    );
  }
}

class WithdrawalAuditSummaryModel {
  final int totalRequests;
  final int pendingCount;
  final int approvedCount;
  final int rejectedCount;
  final double approvedAmount;
  final double pendingAmount;

  WithdrawalAuditSummaryModel({
    required this.totalRequests,
    required this.pendingCount,
    required this.approvedCount,
    required this.rejectedCount,
    required this.approvedAmount,
    required this.pendingAmount,
  });

  factory WithdrawalAuditSummaryModel.fromJson(Map<String, dynamic> json) {
    return WithdrawalAuditSummaryModel(
      totalRequests: (json['total_requests'] as num?)?.toInt() ?? 0,
      pendingCount: (json['pending_count'] as num?)?.toInt() ?? 0,
      approvedCount: (json['approved_count'] as num?)?.toInt() ?? 0,
      rejectedCount: (json['rejected_count'] as num?)?.toInt() ?? 0,
      approvedAmount: (json['approved_amount'] as num?)?.toDouble() ?? 0.0,
      pendingAmount: (json['pending_amount'] as num?)?.toDouble() ?? 0.0,
    );
  }
}

class WithdrawalAuditResponseModel {
  final WithdrawalAuditSummaryModel summary;
  final List<Map<String, dynamic>> requests;
  final List<Map<String, dynamic>> auditEvents;

  WithdrawalAuditResponseModel({
    required this.summary,
    required this.requests,
    required this.auditEvents,
  });

  factory WithdrawalAuditResponseModel.fromJson(Map<String, dynamic> json) {
    return WithdrawalAuditResponseModel(
      summary: WithdrawalAuditSummaryModel.fromJson(
        json['summary'] as Map<String, dynamic>? ?? {},
      ),
      requests: (json['requests'] as List<dynamic>?)
              ?.map((e) => Map<String, dynamic>.from(e as Map))
              .toList() ??
          [],
      auditEvents: (json['audit_events'] as List<dynamic>?)
              ?.map((e) => Map<String, dynamic>.from(e as Map))
              .toList() ??
          [],
    );
  }
}

class OverdueRecoveriesSummaryModel {
  final double totalRecovered;
  final int recoveryCount;
  final int fullCount;
  final int partialCount;
  final double currentOverdue;
  final double recoveryRatePct;

  OverdueRecoveriesSummaryModel({
    required this.totalRecovered,
    required this.recoveryCount,
    required this.fullCount,
    required this.partialCount,
    required this.currentOverdue,
    required this.recoveryRatePct,
  });

  factory OverdueRecoveriesSummaryModel.fromJson(Map<String, dynamic> json) {
    return OverdueRecoveriesSummaryModel(
      totalRecovered: (json['total_recovered'] as num?)?.toDouble() ?? 0.0,
      recoveryCount: (json['recovery_count'] as num?)?.toInt() ?? 0,
      fullCount: (json['full_count'] as num?)?.toInt() ?? 0,
      partialCount: (json['partial_count'] as num?)?.toInt() ?? 0,
      currentOverdue: (json['current_overdue'] as num?)?.toDouble() ?? 0.0,
      recoveryRatePct: (json['recovery_rate_pct'] as num?)?.toDouble() ?? 0.0,
    );
  }
}

class OverdueRecoveriesAuditResponseModel {
  final List<Map<String, dynamic>> records;
  final int totalCount;
  final OverdueRecoveriesSummaryModel summary;

  OverdueRecoveriesAuditResponseModel({
    required this.records,
    required this.totalCount,
    required this.summary,
  });

  factory OverdueRecoveriesAuditResponseModel.fromJson(Map<String, dynamic> json) {
    return OverdueRecoveriesAuditResponseModel(
      records: (json['records'] as List<dynamic>?)
              ?.map((e) => Map<String, dynamic>.from(e as Map))
              .toList() ??
          [],
      totalCount: (json['total_count'] as num?)?.toInt() ?? 0,
      summary: OverdueRecoveriesSummaryModel.fromJson(
        json['summary'] as Map<String, dynamic>? ?? {},
      ),
    );
  }
}

class AuditCommandBranchOption {
  final String branchId;
  final String name;
  final String areaName;

  const AuditCommandBranchOption({
    required this.branchId,
    required this.name,
    required this.areaName,
  });

  factory AuditCommandBranchOption.fromJson(Map<String, dynamic> json) {
    return AuditCommandBranchOption(
      branchId: json['branch_id']?.toString() ?? '',
      name: json['name']?.toString() ?? 'Branch',
      areaName: json['area_name']?.toString() ?? 'Assigned Region',
    );
  }
}

class AuditCommandSixWayWatch {
  final int totalBranches;
  final int balancedBranches;
  final int unbalancedBranches;
  final bool institutionGlBalanced;
  final double institutionGlVariance;
  final double ledgerVarianceExposure;

  const AuditCommandSixWayWatch({
    required this.totalBranches,
    required this.balancedBranches,
    required this.unbalancedBranches,
    required this.institutionGlBalanced,
    required this.institutionGlVariance,
    required this.ledgerVarianceExposure,
  });

  factory AuditCommandSixWayWatch.fromJson(Map<String, dynamic> json) {
    return AuditCommandSixWayWatch(
      totalBranches: (json['total_branches'] as num?)?.toInt() ?? 0,
      balancedBranches: (json['balanced_branches'] as num?)?.toInt() ?? 0,
      unbalancedBranches: (json['unbalanced_branches'] as num?)?.toInt() ?? 0,
      institutionGlBalanced: json['institution_gl_balanced'] != false,
      institutionGlVariance:
          (json['institution_gl_variance'] as num?)?.toDouble() ?? 0.0,
      ledgerVarianceExposure:
          (json['ledger_variance_exposure'] as num?)?.toDouble() ?? 0.0,
    );
  }
}

class AuditCommandExceptionsSummary {
  final int totalOpen;
  final int criticalCount;
  final int warningCount;
  final int infoCount;
  final double totalExposure;

  const AuditCommandExceptionsSummary({
    required this.totalOpen,
    required this.criticalCount,
    required this.warningCount,
    required this.infoCount,
    required this.totalExposure,
  });

  factory AuditCommandExceptionsSummary.fromJson(Map<String, dynamic> json) {
    return AuditCommandExceptionsSummary(
      totalOpen: (json['total_open'] as num?)?.toInt() ?? 0,
      criticalCount: (json['critical_count'] as num?)?.toInt() ?? 0,
      warningCount: (json['warning_count'] as num?)?.toInt() ?? 0,
      infoCount: (json['info_count'] as num?)?.toInt() ?? 0,
      totalExposure: (json['total_exposure'] as num?)?.toDouble() ?? 0.0,
    );
  }
}

class AuditCommandReversalsSummary {
  final int total;
  final int pending;
  final int approved;
  final int rejected;

  const AuditCommandReversalsSummary({
    required this.total,
    required this.pending,
    required this.approved,
    required this.rejected,
  });

  factory AuditCommandReversalsSummary.fromJson(Map<String, dynamic> json) {
    return AuditCommandReversalsSummary(
      total: (json['total'] as num?)?.toInt() ?? 0,
      pending: (json['pending'] as num?)?.toInt() ?? 0,
      approved: (json['approved'] as num?)?.toInt() ?? 0,
      rejected: (json['rejected'] as num?)?.toInt() ?? 0,
    );
  }
}

class AuditCommandEodCompliance {
  final int branchesWithUnclosedEod;
  final int totalUnclosedPriorEodDays;
  final int totalBranches;

  const AuditCommandEodCompliance({
    required this.branchesWithUnclosedEod,
    required this.totalUnclosedPriorEodDays,
    required this.totalBranches,
  });

  factory AuditCommandEodCompliance.fromJson(Map<String, dynamic> json) {
    return AuditCommandEodCompliance(
      branchesWithUnclosedEod:
          (json['branches_with_unclosed_eod'] as num?)?.toInt() ?? 0,
      totalUnclosedPriorEodDays:
          (json['total_unclosed_prior_eod_days'] as num?)?.toInt() ?? 0,
      totalBranches: (json['total_branches'] as num?)?.toInt() ?? 0,
    );
  }
}

class AuditCommandBranchMatrixRow {
  final String branchId;
  final String branchName;
  final String areaName;
  final String sixWayStatus;
  final int checksPassed;
  final int checksTotal;
  final double vaultVariance;
  final double bankVariance;
  final double loanVariance;
  final double savingsVariance;
  final double lapsVariance;
  final double trialBalanceVariance;
  final double cashBankVariance;
  final double ledgerVarianceExposure;
  final int openExceptions;
  final int criticalExceptions;
  final int warningExceptions;
  final int pendingReversals;
  final String eodStatus;
  final String eodLabel;
  final int unclosedPriorDays;
  final String monthlyCloseStatus;
  final String monthlyCloseLabel;

  const AuditCommandBranchMatrixRow({
    required this.branchId,
    required this.branchName,
    required this.areaName,
    required this.sixWayStatus,
    required this.checksPassed,
    required this.checksTotal,
    required this.vaultVariance,
    required this.bankVariance,
    required this.loanVariance,
    required this.savingsVariance,
    required this.lapsVariance,
    required this.trialBalanceVariance,
    required this.cashBankVariance,
    required this.ledgerVarianceExposure,
    required this.openExceptions,
    required this.criticalExceptions,
    required this.warningExceptions,
    required this.pendingReversals,
    required this.eodStatus,
    required this.eodLabel,
    required this.unclosedPriorDays,
    required this.monthlyCloseStatus,
    required this.monthlyCloseLabel,
  });

  bool get isBalanced => sixWayStatus == 'BALANCED';

  factory AuditCommandBranchMatrixRow.fromJson(Map<String, dynamic> json) {
    return AuditCommandBranchMatrixRow(
      branchId: json['branch_id']?.toString() ?? '',
      branchName: json['branch_name']?.toString() ?? 'Branch',
      areaName: json['area_name']?.toString() ?? 'Assigned Region',
      sixWayStatus: json['six_way_status']?.toString() ?? 'VARIANCE',
      checksPassed: (json['checks_passed'] as num?)?.toInt() ?? 0,
      checksTotal: (json['checks_total'] as num?)?.toInt() ?? 6,
      vaultVariance: (json['vault_variance'] as num?)?.toDouble() ?? 0.0,
      bankVariance: (json['bank_variance'] as num?)?.toDouble() ?? 0.0,
      loanVariance: (json['loan_variance'] as num?)?.toDouble() ?? 0.0,
      savingsVariance: (json['savings_variance'] as num?)?.toDouble() ?? 0.0,
      lapsVariance: (json['laps_variance'] as num?)?.toDouble() ?? 0.0,
      trialBalanceVariance:
          (json['trial_balance_variance'] as num?)?.toDouble() ?? 0.0,
      cashBankVariance: (json['cash_bank_variance'] as num?)?.toDouble() ?? 0.0,
      ledgerVarianceExposure:
          (json['ledger_variance_exposure'] as num?)?.toDouble() ?? 0.0,
      openExceptions: (json['open_exceptions'] as num?)?.toInt() ?? 0,
      criticalExceptions: (json['critical_exceptions'] as num?)?.toInt() ?? 0,
      warningExceptions: (json['warning_exceptions'] as num?)?.toInt() ?? 0,
      pendingReversals: (json['pending_reversals'] as num?)?.toInt() ?? 0,
      eodStatus: json['eod_status']?.toString() ?? 'OPEN',
      eodLabel: json['eod_label']?.toString() ?? 'Open',
      unclosedPriorDays: (json['unclosed_prior_days'] as num?)?.toInt() ?? 0,
      monthlyCloseStatus: json['monthly_close_status']?.toString() ?? 'DRAFT',
      monthlyCloseLabel: json['monthly_close_label']?.toString() ?? 'Draft',
    );
  }
}

class AuditCommandAlertItem {
  final String severity;
  final String category;
  final String branchId;
  final String branchName;
  final String title;
  final String detail;
  final double amount;
  final int count;

  const AuditCommandAlertItem({
    required this.severity,
    required this.category,
    required this.branchId,
    required this.branchName,
    required this.title,
    required this.detail,
    required this.amount,
    required this.count,
  });

  factory AuditCommandAlertItem.fromJson(Map<String, dynamic> json) {
    return AuditCommandAlertItem(
      severity: json['severity']?.toString() ?? 'Info',
      category: json['category']?.toString() ?? 'Control',
      branchId: json['branch_id']?.toString() ?? '',
      branchName: json['branch_name']?.toString() ?? 'Branch',
      title: json['title']?.toString() ?? '',
      detail: json['detail']?.toString() ?? '',
      amount: (json['amount'] as num?)?.toDouble() ?? 0.0,
      count: (json['count'] as num?)?.toInt() ?? 1,
    );
  }
}

class AuditCommandReversalItem {
  final String id;
  final String branchId;
  final String branchName;
  final String recordId;
  final String recordType;
  final String reason;
  final String status;
  final String requestedBy;
  final String? reviewedBy;
  final String? approvalDate;
  final String createdAt;

  const AuditCommandReversalItem({
    required this.id,
    required this.branchId,
    required this.branchName,
    required this.recordId,
    required this.recordType,
    required this.reason,
    required this.status,
    required this.requestedBy,
    this.reviewedBy,
    this.approvalDate,
    required this.createdAt,
  });

  factory AuditCommandReversalItem.fromJson(Map<String, dynamic> json) {
    return AuditCommandReversalItem(
      id: json['id']?.toString() ?? '',
      branchId: json['branch_id']?.toString() ?? '',
      branchName: json['branch_name']?.toString() ?? 'Branch',
      recordId: json['record_id']?.toString() ?? '',
      recordType: json['record_type']?.toString() ?? 'Transaction',
      reason: json['reason']?.toString() ?? '',
      status: json['status']?.toString() ?? 'PENDING',
      requestedBy: json['requested_by']?.toString() ?? 'Staff',
      reviewedBy: json['reviewed_by']?.toString(),
      approvalDate: json['approval_date']?.toString(),
      createdAt: json['created_at']?.toString() ?? '',
    );
  }
}

class AuditCommandSummaryModel {
  final String period;
  final String periodLabel;
  final List<String> areaOptions;
  final List<AuditCommandBranchOption> branchOptions;
  final AuditCommandSixWayWatch sixWayWatch;
  final AuditCommandExceptionsSummary exceptionsSummary;
  final AuditCommandReversalsSummary reversalsSummary;
  final AuditCommandEodCompliance eodCompliance;
  final List<AuditCommandBranchMatrixRow> branchMatrix;
  final List<AuditCommandAlertItem> exceptionAlerts;
  final List<AuditCommandReversalItem> recentReversals;

  const AuditCommandSummaryModel({
    required this.period,
    required this.periodLabel,
    required this.areaOptions,
    required this.branchOptions,
    required this.sixWayWatch,
    required this.exceptionsSummary,
    required this.reversalsSummary,
    required this.eodCompliance,
    required this.branchMatrix,
    required this.exceptionAlerts,
    required this.recentReversals,
  });

  factory AuditCommandSummaryModel.fromJson(Map<String, dynamic> json) {
    final pMeta = json['period_meta'] as Map<String, dynamic>? ?? const {};
    final filters = json['filters'] as Map<String, dynamic>? ?? const {};
    return AuditCommandSummaryModel(
      period: json['period']?.toString() ?? 'today',
      periodLabel: pMeta['label']?.toString() ?? 'Today',
      areaOptions: (filters['areas'] as List<dynamic>? ?? const [])
          .map((e) => e.toString())
          .toList(),
      branchOptions: (filters['branches'] as List<dynamic>? ?? const [])
          .whereType<Map>()
          .map((e) =>
              AuditCommandBranchOption.fromJson(Map<String, dynamic>.from(e)))
          .toList(),
      sixWayWatch: AuditCommandSixWayWatch.fromJson(
        json['six_way_watch'] as Map<String, dynamic>? ?? const {},
      ),
      exceptionsSummary: AuditCommandExceptionsSummary.fromJson(
        json['exceptions_summary'] as Map<String, dynamic>? ?? const {},
      ),
      reversalsSummary: AuditCommandReversalsSummary.fromJson(
        json['reversals_summary'] as Map<String, dynamic>? ?? const {},
      ),
      eodCompliance: AuditCommandEodCompliance.fromJson(
        json['eod_compliance'] as Map<String, dynamic>? ?? const {},
      ),
      branchMatrix: (json['branch_matrix'] as List<dynamic>? ?? const [])
          .whereType<Map>()
          .map((e) => AuditCommandBranchMatrixRow.fromJson(
              Map<String, dynamic>.from(e)))
          .toList(),
      exceptionAlerts: (json['exception_alerts'] as List<dynamic>? ?? const [])
          .whereType<Map>()
          .map((e) =>
              AuditCommandAlertItem.fromJson(Map<String, dynamic>.from(e)))
          .toList(),
      recentReversals: (json['recent_reversals'] as List<dynamic>? ?? const [])
          .whereType<Map>()
          .map((e) =>
              AuditCommandReversalItem.fromJson(Map<String, dynamic>.from(e)))
          .toList(),
    );
  }
}
