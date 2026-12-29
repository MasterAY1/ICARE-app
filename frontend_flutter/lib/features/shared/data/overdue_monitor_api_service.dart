import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/auth_controller.dart';
import '../../../core/network/api_client.dart';

@immutable
class OverdueMonitorQuery {
  final String period; // 'today' | 'month' | 'ytd'
  final int? year;
  final int? month;
  final String? businessDate;
  final String? branchId;
  final String? officerId;
  final String filterStatus; // 'all' | 'overdue_only' | 'recovered' | 'defaulters'

  const OverdueMonitorQuery({
    this.period = 'month',
    this.year,
    this.month,
    this.businessDate,
    this.branchId,
    this.officerId,
    this.filterStatus = 'all',
  });

  OverdueMonitorQuery copyWith({
    String? period,
    int? year,
    int? month,
    String? businessDate,
    String? branchId,
    String? officerId,
    String? filterStatus,
  }) {
    return OverdueMonitorQuery(
      period: period ?? this.period,
      year: year ?? this.year,
      month: month ?? this.month,
      businessDate: businessDate ?? this.businessDate,
      branchId: branchId ?? this.branchId,
      officerId: officerId ?? this.officerId,
      filterStatus: filterStatus ?? this.filterStatus,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is OverdueMonitorQuery &&
        other.period == period &&
        other.year == year &&
        other.month == month &&
        other.businessDate == businessDate &&
        other.branchId == branchId &&
        other.officerId == officerId &&
        other.filterStatus == filterStatus;
  }

  @override
  int get hashCode => Object.hash(
        period,
        year,
        month,
        businessDate,
        branchId,
        officerId,
        filterStatus,
      );
}

final overdueMonitorApiServiceProvider = Provider<OverdueMonitorApiService>((ref) {
  return OverdueMonitorApiService(ref.watch(apiClientProvider));
});

final overdueMonitorProvider =
    FutureProvider.family<OverdueMonitorResponseModel, OverdueMonitorQuery>((ref, query) async {
  ref.watch(authSessionScopeProvider);
  final api = ref.watch(overdueMonitorApiServiceProvider);
  return api.fetchMonitor(query);
});

class OverdueMonitorApiService {
  final ApiClient _client;
  OverdueMonitorApiService(this._client);

  Future<OverdueMonitorResponseModel> fetchMonitor(OverdueMonitorQuery query) async {
    final qp = <String, dynamic>{
      'period': query.period,
      'filter_status': query.filterStatus,
    };
    if (query.year != null) qp['year'] = query.year;
    if (query.month != null) qp['month'] = query.month;
    if (query.businessDate != null && query.businessDate!.trim().isNotEmpty) {
      qp['business_date'] = query.businessDate!.trim();
    }
    if (query.branchId != null && query.branchId!.trim().isNotEmpty && query.branchId != 'all') {
      qp['branch_id'] = query.branchId!.trim();
    }
    if (query.officerId != null && query.officerId!.trim().isNotEmpty && query.officerId != 'all') {
      qp['officer_id'] = query.officerId!.trim();
    }
    final res = await _client.get('/api/v1/overdues/monitor', queryParameters: qp);
    return OverdueMonitorResponseModel.fromJson(Map<String, dynamic>.from(res.data as Map));
  }
}

@immutable
class OverdueMonitorSummaryModel {
  final int openLoansCount;
  final double totalActiveCredit;
  final double totalOutstandingBalance;
  final double totalOverdueAmount;
  final int overdueLoansCount;
  final int overdueClientsCount;
  final int defaultersCount;
  final double parPct;
  final String parBand;
  final double totalOverdueRecovered;
  final int recoveryEventsCount;
  final int fullRecoveriesCount;
  final int partialRecoveriesCount;
  final double recoveryRatePct;
  final int zeroOverdueBranchesCount;
  final int branchesCount;
  final int officersCarryingOverdueCount;

  const OverdueMonitorSummaryModel({
    this.openLoansCount = 0,
    this.totalActiveCredit = 0.0,
    this.totalOutstandingBalance = 0.0,
    this.totalOverdueAmount = 0.0,
    this.overdueLoansCount = 0,
    this.overdueClientsCount = 0,
    this.defaultersCount = 0,
    this.parPct = 0.0,
    this.parBand = 'HEALTHY',
    this.totalOverdueRecovered = 0.0,
    this.recoveryEventsCount = 0,
    this.fullRecoveriesCount = 0,
    this.partialRecoveriesCount = 0,
    this.recoveryRatePct = 0.0,
    this.zeroOverdueBranchesCount = 0,
    this.branchesCount = 0,
    this.officersCarryingOverdueCount = 0,
  });

  factory OverdueMonitorSummaryModel.fromJson(Map<String, dynamic> j) =>
      OverdueMonitorSummaryModel(
        openLoansCount: (j['open_loans_count'] as num?)?.toInt() ?? 0,
        totalActiveCredit: (j['total_active_credit'] as num?)?.toDouble() ?? 0.0,
        totalOutstandingBalance: (j['total_outstanding_balance'] as num?)?.toDouble() ?? 0.0,
        totalOverdueAmount: (j['total_overdue_amount'] as num?)?.toDouble() ?? 0.0,
        overdueLoansCount: (j['overdue_loans_count'] as num?)?.toInt() ?? 0,
        overdueClientsCount: (j['overdue_clients_count'] as num?)?.toInt() ?? 0,
        defaultersCount: (j['defaulters_count'] as num?)?.toInt() ?? 0,
        parPct: (j['par_pct'] as num?)?.toDouble() ?? 0.0,
        parBand: j['par_band']?.toString() ?? 'HEALTHY',
        totalOverdueRecovered: (j['total_overdue_recovered'] as num?)?.toDouble() ?? 0.0,
        recoveryEventsCount: (j['recovery_events_count'] as num?)?.toInt() ?? 0,
        fullRecoveriesCount: (j['full_recoveries_count'] as num?)?.toInt() ?? 0,
        partialRecoveriesCount: (j['partial_recoveries_count'] as num?)?.toInt() ?? 0,
        recoveryRatePct: (j['recovery_rate_pct'] as num?)?.toDouble() ?? 0.0,
        zeroOverdueBranchesCount: (j['zero_overdue_branches_count'] as num?)?.toInt() ?? 0,
        branchesCount: (j['branches_count'] as num?)?.toInt() ?? 0,
        officersCarryingOverdueCount: (j['officers_carrying_overdue_count'] as num?)?.toInt() ?? 0,
      );
}

@immutable
class OverdueClientLoanItemModel {
  final String clientId;
  final String clientCode;
  final String clientName;
  final String phone;
  final String groupId;
  final String groupName;
  final String branchId;
  final String branchName;
  final String officerId;
  final String officerName;
  final String loanId;
  final String productName;
  final String repaymentCycle;
  final String loanStatus;
  final String statusBadge;
  final bool isDefaulter;
  final double activeCredit;
  final double remainingBalance;
  final double overdueAmount;
  final int missedInstallments;
  final int daysOverdue;
  final int historicalDefaultCount;
  final double periodRecoveredAmount;
  final int recoveryEventsCount;
  final String? lastRecoveryDate;
  final String? lastRecoveryType;
  final String? nextDueDate;
  final bool canRecordRecovery;

  const OverdueClientLoanItemModel({
    required this.clientId,
    required this.clientCode,
    required this.clientName,
    this.phone = '',
    this.groupId = '',
    this.groupName = '',
    this.branchId = '',
    this.branchName = '',
    this.officerId = '',
    this.officerName = '',
    required this.loanId,
    this.productName = 'Loan',
    this.repaymentCycle = 'Weekly',
    this.loanStatus = 'ACTIVE',
    this.statusBadge = 'OVERDUE',
    this.isDefaulter = false,
    this.activeCredit = 0.0,
    this.remainingBalance = 0.0,
    this.overdueAmount = 0.0,
    this.missedInstallments = 0,
    this.daysOverdue = 0,
    this.historicalDefaultCount = 0,
    this.periodRecoveredAmount = 0.0,
    this.recoveryEventsCount = 0,
    this.lastRecoveryDate,
    this.lastRecoveryType,
    this.nextDueDate,
    this.canRecordRecovery = false,
  });

  factory OverdueClientLoanItemModel.fromJson(Map<String, dynamic> j) =>
      OverdueClientLoanItemModel(
        clientId: j['client_id']?.toString() ?? '',
        clientCode: j['client_code']?.toString() ?? '',
        clientName: j['client_name']?.toString() ?? 'Client',
        phone: j['phone']?.toString() ?? '',
        groupId: j['group_id']?.toString() ?? '',
        groupName: j['group_name']?.toString() ?? 'Individual / Unassigned',
        branchId: j['branch_id']?.toString() ?? '',
        branchName: j['branch_name']?.toString() ?? '',
        officerId: j['officer_id']?.toString() ?? '',
        officerName: j['officer_name']?.toString() ?? 'Officer',
        loanId: j['loan_id']?.toString() ?? '',
        productName: j['product_name']?.toString() ?? 'Loan',
        repaymentCycle: j['repayment_cycle']?.toString() ?? 'Weekly',
        loanStatus: j['loan_status']?.toString() ?? 'ACTIVE',
        statusBadge: j['status_badge']?.toString() ?? 'OVERDUE',
        isDefaulter: j['is_defaulter'] == true,
        activeCredit: (j['active_credit'] as num?)?.toDouble() ?? 0.0,
        remainingBalance: (j['remaining_balance'] as num?)?.toDouble() ?? 0.0,
        overdueAmount: (j['overdue_amount'] as num?)?.toDouble() ?? 0.0,
        missedInstallments: (j['missed_installments'] as num?)?.toInt() ?? 0,
        daysOverdue: (j['days_overdue'] as num?)?.toInt() ?? 0,
        historicalDefaultCount: (j['historical_default_count'] as num?)?.toInt() ?? 0,
        periodRecoveredAmount: (j['period_recovered_amount'] as num?)?.toDouble() ?? 0.0,
        recoveryEventsCount: (j['recovery_events_count'] as num?)?.toInt() ?? 0,
        lastRecoveryDate: j['last_recovery_date']?.toString(),
        lastRecoveryType: j['last_recovery_type']?.toString(),
        nextDueDate: j['next_due_date']?.toString(),
        canRecordRecovery: j['can_record_recovery'] == true,
      );
}

@immutable
class OverdueOfficerItemModel {
  final String officerId;
  final String officerName;
  final String officerUsername;
  final String branchId;
  final String branchName;
  final int openLoansCount;
  final double activeCredit;
  final double outstandingBalance;
  final double overdueAmount;
  final int overdueLoansCount;
  final int overdueClientsCount;
  final int defaultersCount;
  final double parPct;
  final String parBand;
  final bool zeroOverdue;
  final double overdueRecovered;
  final int recoveryEventsCount;
  final int fullRecoveriesCount;
  final int partialRecoveriesCount;
  final double recoveryRatePct;
  final String? lastRecoveryDate;
  final List<OverdueClientLoanItemModel> clients;

  const OverdueOfficerItemModel({
    required this.officerId,
    required this.officerName,
    this.officerUsername = '',
    required this.branchId,
    required this.branchName,
    this.openLoansCount = 0,
    this.activeCredit = 0.0,
    this.outstandingBalance = 0.0,
    this.overdueAmount = 0.0,
    this.overdueLoansCount = 0,
    this.overdueClientsCount = 0,
    this.defaultersCount = 0,
    this.parPct = 0.0,
    this.parBand = 'HEALTHY',
    this.zeroOverdue = false,
    this.overdueRecovered = 0.0,
    this.recoveryEventsCount = 0,
    this.fullRecoveriesCount = 0,
    this.partialRecoveriesCount = 0,
    this.recoveryRatePct = 0.0,
    this.lastRecoveryDate,
    this.clients = const [],
  });

  factory OverdueOfficerItemModel.fromJson(Map<String, dynamic> j) => OverdueOfficerItemModel(
        officerId: j['officer_id']?.toString() ?? '',
        officerName: j['officer_name']?.toString() ?? 'Officer',
        officerUsername: j['officer_username']?.toString() ?? '',
        branchId: j['branch_id']?.toString() ?? '',
        branchName: j['branch_name']?.toString() ?? 'Branch',
        openLoansCount: (j['open_loans_count'] as num?)?.toInt() ?? 0,
        activeCredit: (j['active_credit'] as num?)?.toDouble() ?? 0.0,
        outstandingBalance: (j['outstanding_balance'] as num?)?.toDouble() ?? 0.0,
        overdueAmount: (j['overdue_amount'] as num?)?.toDouble() ?? 0.0,
        overdueLoansCount: (j['overdue_loans_count'] as num?)?.toInt() ?? 0,
        overdueClientsCount: (j['overdue_clients_count'] as num?)?.toInt() ?? 0,
        defaultersCount: (j['defaulters_count'] as num?)?.toInt() ?? 0,
        parPct: (j['par_pct'] as num?)?.toDouble() ?? 0.0,
        parBand: j['par_band']?.toString() ?? 'HEALTHY',
        zeroOverdue: j['zero_overdue'] == true,
        overdueRecovered: (j['overdue_recovered'] as num?)?.toDouble() ?? 0.0,
        recoveryEventsCount: (j['recovery_events_count'] as num?)?.toInt() ?? 0,
        fullRecoveriesCount: (j['full_recoveries_count'] as num?)?.toInt() ?? 0,
        partialRecoveriesCount: (j['partial_recoveries_count'] as num?)?.toInt() ?? 0,
        recoveryRatePct: (j['recovery_rate_pct'] as num?)?.toDouble() ?? 0.0,
        lastRecoveryDate: j['last_recovery_date']?.toString(),
        clients: (j['clients'] as List<dynamic>? ?? const [])
            .whereType<Map>()
            .map((e) => OverdueClientLoanItemModel.fromJson(Map<String, dynamic>.from(e)))
            .toList(),
      );
}

@immutable
class OverdueBranchItemModel {
  final String branchId;
  final String branchName;
  final String branchCode;
  final String areaName;
  final int openLoansCount;
  final double activeCredit;
  final double outstandingBalance;
  final double overdueAmount;
  final int overdueLoansCount;
  final int overdueClientsCount;
  final int defaultersCount;
  final double parPct;
  final String parBand;
  final bool zeroOverdue;
  final double overdueRecovered;
  final int recoveryEventsCount;
  final int fullRecoveriesCount;
  final int partialRecoveriesCount;
  final double recoveryRatePct;
  final int officersWithOverdueCount;
  final List<OverdueOfficerItemModel> officers;

  const OverdueBranchItemModel({
    required this.branchId,
    required this.branchName,
    this.branchCode = '',
    this.areaName = 'Assigned Region',
    this.openLoansCount = 0,
    this.activeCredit = 0.0,
    this.outstandingBalance = 0.0,
    this.overdueAmount = 0.0,
    this.overdueLoansCount = 0,
    this.overdueClientsCount = 0,
    this.defaultersCount = 0,
    this.parPct = 0.0,
    this.parBand = 'HEALTHY',
    this.zeroOverdue = false,
    this.overdueRecovered = 0.0,
    this.recoveryEventsCount = 0,
    this.fullRecoveriesCount = 0,
    this.partialRecoveriesCount = 0,
    this.recoveryRatePct = 0.0,
    this.officersWithOverdueCount = 0,
    this.officers = const [],
  });

  factory OverdueBranchItemModel.fromJson(Map<String, dynamic> j) => OverdueBranchItemModel(
        branchId: j['branch_id']?.toString() ?? '',
        branchName: j['branch_name']?.toString() ?? 'Branch',
        branchCode: j['branch_code']?.toString() ?? '',
        areaName: j['area_name']?.toString() ?? 'Assigned Region',
        openLoansCount: (j['open_loans_count'] as num?)?.toInt() ?? 0,
        activeCredit: (j['active_credit'] as num?)?.toDouble() ?? 0.0,
        outstandingBalance: (j['outstanding_balance'] as num?)?.toDouble() ?? 0.0,
        overdueAmount: (j['overdue_amount'] as num?)?.toDouble() ?? 0.0,
        overdueLoansCount: (j['overdue_loans_count'] as num?)?.toInt() ?? 0,
        overdueClientsCount: (j['overdue_clients_count'] as num?)?.toInt() ?? 0,
        defaultersCount: (j['defaulters_count'] as num?)?.toInt() ?? 0,
        parPct: (j['par_pct'] as num?)?.toDouble() ?? 0.0,
        parBand: j['par_band']?.toString() ?? 'HEALTHY',
        zeroOverdue: j['zero_overdue'] == true,
        overdueRecovered: (j['overdue_recovered'] as num?)?.toDouble() ?? 0.0,
        recoveryEventsCount: (j['recovery_events_count'] as num?)?.toInt() ?? 0,
        fullRecoveriesCount: (j['full_recoveries_count'] as num?)?.toInt() ?? 0,
        partialRecoveriesCount: (j['partial_recoveries_count'] as num?)?.toInt() ?? 0,
        recoveryRatePct: (j['recovery_rate_pct'] as num?)?.toDouble() ?? 0.0,
        officersWithOverdueCount: (j['officers_with_overdue_count'] as num?)?.toInt() ?? 0,
        officers: (j['officers'] as List<dynamic>? ?? const [])
            .whereType<Map>()
            .map((e) => OverdueOfficerItemModel.fromJson(Map<String, dynamic>.from(e)))
            .toList(),
      );
}

@immutable
class OverdueMonitorResponseModel {
  final String granularity;
  final bool clientDetailsIncluded;
  final String role;
  final String period;
  final String filterStatus;
  final String periodLabel;
  final OverdueMonitorSummaryModel summary;
  final List<OverdueBranchItemModel> branches;
  final List<OverdueOfficerItemModel> officers;
  final List<OverdueClientLoanItemModel> clients;

  const OverdueMonitorResponseModel({
    required this.granularity,
    required this.clientDetailsIncluded,
    this.role = '',
    this.period = 'month',
    this.filterStatus = 'all',
    this.periodLabel = '',
    this.summary = const OverdueMonitorSummaryModel(),
    this.branches = const [],
    this.officers = const [],
    this.clients = const [],
  });

  factory OverdueMonitorResponseModel.fromJson(Map<String, dynamic> j) {
    final meta = j['period_meta'] as Map<String, dynamic>? ?? const {};
    return OverdueMonitorResponseModel(
      granularity: j['granularity']?.toString() ?? 'INSTITUTION_BRANCH_OFFICER',
      clientDetailsIncluded: j['client_details_included'] == true,
      role: j['role']?.toString() ?? '',
      period: j['period']?.toString() ?? 'month',
      filterStatus: j['filter_status']?.toString() ?? 'all',
      periodLabel: meta['label']?.toString() ?? '',
      summary: OverdueMonitorSummaryModel.fromJson(
        Map<String, dynamic>.from((j['summary'] as Map?) ?? const {}),
      ),
      branches: (j['branches'] as List<dynamic>? ?? const [])
          .whereType<Map>()
          .map((e) => OverdueBranchItemModel.fromJson(Map<String, dynamic>.from(e)))
          .toList(),
      officers: (j['officers'] as List<dynamic>? ?? const [])
          .whereType<Map>()
          .map((e) => OverdueOfficerItemModel.fromJson(Map<String, dynamic>.from(e)))
          .toList(),
      clients: (j['clients'] as List<dynamic>? ?? const [])
          .whereType<Map>()
          .map((e) => OverdueClientLoanItemModel.fromJson(Map<String, dynamic>.from(e)))
          .toList(),
    );
  }
}
