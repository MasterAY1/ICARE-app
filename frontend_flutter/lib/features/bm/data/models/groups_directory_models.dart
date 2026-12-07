class DirectoryBranchOptionModel {
  final String branchId;
  final String name;
  final String code;

  const DirectoryBranchOptionModel({
    required this.branchId,
    required this.name,
    this.code = '',
  });

  factory DirectoryBranchOptionModel.fromJson(Map<String, dynamic> json) {
    return DirectoryBranchOptionModel(
      branchId: json['branch_id']?.toString() ?? '',
      name: json['name']?.toString() ?? '',
      code: json['code']?.toString() ?? '',
    );
  }
}

class DirectoryOfficerOptionModel {
  final String officerId;
  final String username;
  final String fullName;
  final String branchId;
  final bool isActive;

  const DirectoryOfficerOptionModel({
    required this.officerId,
    required this.username,
    required this.fullName,
    required this.branchId,
    this.isActive = true,
  });

  factory DirectoryOfficerOptionModel.fromJson(Map<String, dynamic> json) {
    return DirectoryOfficerOptionModel(
      officerId: json['officer_id']?.toString() ?? '',
      username: json['username']?.toString() ?? '',
      fullName: json['full_name']?.toString() ?? json['username']?.toString() ?? '',
      branchId: json['branch_id']?.toString() ?? '',
      isActive: json['is_active'] != false,
    );
  }

  String get displayLabel =>
      fullName.trim().isNotEmpty ? fullName.trim() : username;
}

class LifecycleBreakdownModel {
  final int registered;
  final int pendingLoanIncluded;
  final int onLoan;
  final int completed;
  final int defaulters;
  final int closed;
  final Map<String, int> extraCounts;
  final int total;

  const LifecycleBreakdownModel({
    this.registered = 0,
    this.pendingLoanIncluded = 0,
    this.onLoan = 0,
    this.completed = 0,
    this.defaulters = 0,
    this.closed = 0,
    this.extraCounts = const {},
    this.total = 0,
  });

  factory LifecycleBreakdownModel.fromJson(Map<String, dynamic>? json) {
    if (json == null) return const LifecycleBreakdownModel();
    final rawExtras = json['extra_counts'];
    final extras = <String, int>{};
    if (rawExtras is Map) {
      rawExtras.forEach((k, v) {
        final cnt = (v as num?)?.toInt() ?? 0;
        if (cnt > 0) extras[k.toString()] = cnt;
      });
    }
    return LifecycleBreakdownModel(
      registered: (json['registered'] as num?)?.toInt() ?? 0,
      pendingLoanIncluded: (json['pending_loan_included'] as num?)?.toInt() ?? 0,
      onLoan: (json['on_loan'] as num?)?.toInt() ?? 0,
      completed: (json['completed'] as num?)?.toInt() ?? 0,
      defaulters: (json['defaulters'] as num?)?.toInt() ?? 0,
      closed: (json['closed'] as num?)?.toInt() ?? 0,
      extraCounts: extras,
      total: (json['total'] as num?)?.toInt() ?? 0,
    );
  }
}

class GroupDirectoryItemModel {
  final String groupId;
  final String name;
  final String groupNumber;
  final String meetingDay;
  final String meetingLocation;
  final String branchId;
  final String branchName;
  final String? officerId;
  final String officerName;
  final String officerUsername;
  final String? leaderClientId;
  final String leaderName;
  final String leaderClientCode;
  final String? leaderPhone;
  final bool leaderLinked;
  final String status;
  final int memberCount;
  final int activeLoanCount;
  final double outstandingBalance;
  final double groupSavingsBalance;
  final int overdueMemberCount;
  final LifecycleBreakdownModel lifecycle;
  final String? createdAt;

  const GroupDirectoryItemModel({
    required this.groupId,
    required this.name,
    this.groupNumber = '',
    this.meetingDay = '',
    this.meetingLocation = '',
    required this.branchId,
    this.branchName = '',
    this.officerId,
    this.officerName = 'Unassigned',
    this.officerUsername = '',
    this.leaderClientId,
    this.leaderName = '',
    this.leaderClientCode = '',
    this.leaderPhone,
    this.leaderLinked = false,
    this.status = 'Active',
    this.memberCount = 0,
    this.activeLoanCount = 0,
    this.outstandingBalance = 0.0,
    this.groupSavingsBalance = 0.0,
    this.overdueMemberCount = 0,
    this.lifecycle = const LifecycleBreakdownModel(),
    this.createdAt,
  });

  factory GroupDirectoryItemModel.fromJson(Map<String, dynamic> json) {
    final rawPhone = json['leader_phone']?.toString().trim();
    return GroupDirectoryItemModel(
      groupId: json['group_id']?.toString() ?? '',
      name: json['name']?.toString() ?? '',
      groupNumber: json['group_number']?.toString() ?? '',
      meetingDay: json['meeting_day']?.toString() ?? '',
      meetingLocation: json['meeting_location']?.toString() ?? '',
      branchId: json['branch_id']?.toString() ?? '',
      branchName: json['branch_name']?.toString() ?? '',
      officerId: json['officer_id']?.toString(),
      officerName: json['officer_name']?.toString() ?? 'Unassigned',
      officerUsername: json['officer_username']?.toString() ?? '',
      leaderClientId: json['leader_client_id']?.toString(),
      leaderName: json['leader_name']?.toString() ?? '',
      leaderClientCode: json['leader_client_code']?.toString() ?? '',
      leaderPhone: (rawPhone == null || rawPhone.isEmpty) ? null : rawPhone,
      leaderLinked: json['leader_linked'] == true,
      status: json['status']?.toString() ?? 'Active',
      memberCount: (json['member_count'] as num?)?.toInt() ?? 0,
      activeLoanCount: (json['active_loan_count'] as num?)?.toInt() ?? 0,
      outstandingBalance: (json['outstanding_balance'] as num?)?.toDouble() ?? 0.0,
      groupSavingsBalance: (json['group_savings_balance'] as num?)?.toDouble() ?? 0.0,
      overdueMemberCount: (json['overdue_member_count'] as num?)?.toInt() ?? 0,
      lifecycle: LifecycleBreakdownModel.fromJson(
        json['lifecycle'] is Map ? Map<String, dynamic>.from(json['lifecycle']) : null,
      ),
      createdAt: json['created_at']?.toString(),
    );
  }
}

class GroupDirectoryListResponseModel {
  final List<GroupDirectoryItemModel> items;
  final int total;
  final int limit;
  final int offset;
  final int summaryTotalGroups;
  final int summaryEmptyGroups;
  final int summaryTotalMembers;
  final int summaryUngroupedMembers;
  final int summaryActiveLoans;
  final double summaryOutstandingBalance;
  final double summaryGroupSavings;
  final LifecycleBreakdownModel lifecycleSummary;
  final List<DirectoryBranchOptionModel> availableBranches;
  final List<DirectoryOfficerOptionModel> availableOfficers;
  final List<String> meetingDays;
  final bool isReadOnly;

  const GroupDirectoryListResponseModel({
    this.items = const [],
    this.total = 0,
    this.limit = 50,
    this.offset = 0,
    this.summaryTotalGroups = 0,
    this.summaryEmptyGroups = 0,
    this.summaryTotalMembers = 0,
    this.summaryUngroupedMembers = 0,
    this.summaryActiveLoans = 0,
    this.summaryOutstandingBalance = 0.0,
    this.summaryGroupSavings = 0.0,
    this.lifecycleSummary = const LifecycleBreakdownModel(),
    this.availableBranches = const [],
    this.availableOfficers = const [],
    this.meetingDays = const [],
    this.isReadOnly = false,
  });

  factory GroupDirectoryListResponseModel.fromJson(Map<String, dynamic> json) {
    return GroupDirectoryListResponseModel(
      items: (json['items'] as List<dynamic>?)
              ?.map((e) => GroupDirectoryItemModel.fromJson(Map<String, dynamic>.from(e as Map)))
              .toList() ??
          const [],
      total: (json['total'] as num?)?.toInt() ?? 0,
      limit: (json['limit'] as num?)?.toInt() ?? 50,
      offset: (json['offset'] as num?)?.toInt() ?? 0,
      summaryTotalGroups: (json['summary_total_groups'] as num?)?.toInt() ?? 0,
      summaryEmptyGroups: (json['summary_empty_groups'] as num?)?.toInt() ?? 0,
      summaryTotalMembers: (json['summary_total_members'] as num?)?.toInt() ?? 0,
      summaryUngroupedMembers: (json['summary_ungrouped_members'] as num?)?.toInt() ?? 0,
      summaryActiveLoans: (json['summary_active_loans'] as num?)?.toInt() ?? 0,
      summaryOutstandingBalance: (json['summary_outstanding_balance'] as num?)?.toDouble() ?? 0.0,
      summaryGroupSavings: (json['summary_group_savings'] as num?)?.toDouble() ?? 0.0,
      lifecycleSummary: LifecycleBreakdownModel.fromJson(
        json['lifecycle_summary'] is Map
            ? Map<String, dynamic>.from(json['lifecycle_summary'])
            : null,
      ),
      availableBranches: (json['available_branches'] as List<dynamic>?)
              ?.map((e) => DirectoryBranchOptionModel.fromJson(Map<String, dynamic>.from(e as Map)))
              .toList() ??
          const [],
      availableOfficers: (json['available_officers'] as List<dynamic>?)
              ?.map((e) => DirectoryOfficerOptionModel.fromJson(Map<String, dynamic>.from(e as Map)))
              .toList() ??
          const [],
      meetingDays: (json['meeting_days'] as List<dynamic>?)
              ?.map((e) => e.toString())
              .toList() ??
          const [],
      isReadOnly: json['is_read_only'] == true,
    );
  }
}

class MemberDirectoryItemModel {
  final String clientId;
  final String clientCode;
  final String name;
  final String? phone;
  final String gender;
  final String branchId;
  final String branchName;
  final String? groupId;
  final String groupName;
  final String groupNumber;
  final String meetingDay;
  final String? officerId;
  final String officerName;
  final String officerUsername;
  final String rawStatus;
  final String displayStatus;
  final bool hasPendingLoan;
  final bool isGroupLeader;
  final bool isOverdue;
  final double overdueAmount;
  final int activeLoanCount;
  final double outstandingBalance;
  final double savingsBalance;
  final String? registrationDate;

  const MemberDirectoryItemModel({
    required this.clientId,
    this.clientCode = '',
    required this.name,
    this.phone,
    this.gender = '',
    required this.branchId,
    this.branchName = '',
    this.groupId,
    this.groupName = 'Ungrouped / Individual',
    this.groupNumber = '',
    this.meetingDay = '',
    this.officerId,
    this.officerName = 'Unassigned',
    this.officerUsername = '',
    this.rawStatus = 'Registered',
    this.displayStatus = 'Registered',
    this.hasPendingLoan = false,
    this.isGroupLeader = false,
    this.isOverdue = false,
    this.overdueAmount = 0.0,
    this.activeLoanCount = 0,
    this.outstandingBalance = 0.0,
    this.savingsBalance = 0.0,
    this.registrationDate,
  });

  factory MemberDirectoryItemModel.fromJson(Map<String, dynamic> json) {
    final rawPhone = json['phone']?.toString().trim();
    return MemberDirectoryItemModel(
      clientId: json['client_id']?.toString() ?? '',
      clientCode: json['client_code']?.toString() ?? '',
      name: json['name']?.toString() ?? '',
      phone: (rawPhone == null || rawPhone.isEmpty) ? null : rawPhone,
      gender: json['gender']?.toString() ?? '',
      branchId: json['branch_id']?.toString() ?? '',
      branchName: json['branch_name']?.toString() ?? '',
      groupId: json['group_id']?.toString(),
      groupName: json['group_name']?.toString() ?? 'Ungrouped / Individual',
      groupNumber: json['group_number']?.toString() ?? '',
      meetingDay: json['meeting_day']?.toString() ?? '',
      officerId: json['officer_id']?.toString(),
      officerName: json['officer_name']?.toString() ?? 'Unassigned',
      officerUsername: json['officer_username']?.toString() ?? '',
      rawStatus: json['raw_status']?.toString() ?? 'Registered',
      displayStatus: json['display_status']?.toString() ?? 'Registered',
      hasPendingLoan: json['has_pending_loan'] == true,
      isGroupLeader: json['is_group_leader'] == true,
      isOverdue: json['is_overdue'] == true,
      overdueAmount: (json['overdue_amount'] as num?)?.toDouble() ?? 0.0,
      activeLoanCount: (json['active_loan_count'] as num?)?.toInt() ?? 0,
      outstandingBalance: (json['outstanding_balance'] as num?)?.toDouble() ?? 0.0,
      savingsBalance: (json['savings_balance'] as num?)?.toDouble() ?? 0.0,
      registrationDate: json['registration_date']?.toString(),
    );
  }
}

class MemberGroupFilterOptionModel {
  final String groupId;
  final String name;
  final String groupNumber;
  final String branchId;
  final String? officerId;
  final String officerName;
  final int memberCount;

  const MemberGroupFilterOptionModel({
    required this.groupId,
    required this.name,
    this.groupNumber = '',
    required this.branchId,
    this.officerId,
    this.officerName = 'Unassigned',
    this.memberCount = 0,
  });

  factory MemberGroupFilterOptionModel.fromJson(Map<String, dynamic> json) {
    return MemberGroupFilterOptionModel(
      groupId: json['group_id']?.toString() ?? '',
      name: json['name']?.toString() ?? '',
      groupNumber: json['group_number']?.toString() ?? '',
      branchId: json['branch_id']?.toString() ?? '',
      officerId: json['officer_id']?.toString(),
      officerName: json['officer_name']?.toString() ?? 'Unassigned',
      memberCount: (json['member_count'] as num?)?.toInt() ?? 0,
    );
  }
}

class MemberDirectoryListResponseModel {
  final List<MemberDirectoryItemModel> items;
  final int total;
  final int limit;
  final int offset;
  final LifecycleBreakdownModel lifecycleSummary;
  final int ungroupedCount;
  final int overdueCount;
  final List<DirectoryBranchOptionModel> availableBranches;
  final List<DirectoryOfficerOptionModel> availableOfficers;
  final List<MemberGroupFilterOptionModel> availableGroups;
  final bool isReadOnly;

  const MemberDirectoryListResponseModel({
    this.items = const [],
    this.total = 0,
    this.limit = 50,
    this.offset = 0,
    this.lifecycleSummary = const LifecycleBreakdownModel(),
    this.ungroupedCount = 0,
    this.overdueCount = 0,
    this.availableBranches = const [],
    this.availableOfficers = const [],
    this.availableGroups = const [],
    this.isReadOnly = false,
  });

  factory MemberDirectoryListResponseModel.fromJson(Map<String, dynamic> json) {
    return MemberDirectoryListResponseModel(
      items: (json['items'] as List<dynamic>?)
              ?.map((e) => MemberDirectoryItemModel.fromJson(Map<String, dynamic>.from(e as Map)))
              .toList() ??
          const [],
      total: (json['total'] as num?)?.toInt() ?? 0,
      limit: (json['limit'] as num?)?.toInt() ?? 50,
      offset: (json['offset'] as num?)?.toInt() ?? 0,
      lifecycleSummary: LifecycleBreakdownModel.fromJson(
        json['lifecycle_summary'] is Map
            ? Map<String, dynamic>.from(json['lifecycle_summary'])
            : null,
      ),
      ungroupedCount: (json['ungrouped_count'] as num?)?.toInt() ?? 0,
      overdueCount: (json['overdue_count'] as num?)?.toInt() ?? 0,
      availableBranches: (json['available_branches'] as List<dynamic>?)
              ?.map((e) => DirectoryBranchOptionModel.fromJson(Map<String, dynamic>.from(e as Map)))
              .toList() ??
          const [],
      availableOfficers: (json['available_officers'] as List<dynamic>?)
              ?.map((e) => DirectoryOfficerOptionModel.fromJson(Map<String, dynamic>.from(e as Map)))
              .toList() ??
          const [],
      availableGroups: (json['available_groups'] as List<dynamic>?)
              ?.map((e) => MemberGroupFilterOptionModel.fromJson(Map<String, dynamic>.from(e as Map)))
              .toList() ??
          const [],
      isReadOnly: json['is_read_only'] == true,
    );
  }
}

class GroupMembersDetailResponseModel {
  final GroupDirectoryItemModel group;
  final List<MemberDirectoryItemModel> members;
  final List<DirectoryOfficerOptionModel> availableOfficers;
  final bool isReadOnly;

  const GroupMembersDetailResponseModel({
    required this.group,
    this.members = const [],
    this.availableOfficers = const [],
    this.isReadOnly = false,
  });

  factory GroupMembersDetailResponseModel.fromJson(Map<String, dynamic> json) {
    return GroupMembersDetailResponseModel(
      group: GroupDirectoryItemModel.fromJson(
        Map<String, dynamic>.from(json['group'] as Map? ?? const {}),
      ),
      members: (json['members'] as List<dynamic>?)
              ?.map((e) => MemberDirectoryItemModel.fromJson(Map<String, dynamic>.from(e as Map)))
              .toList() ??
          const [],
      availableOfficers: (json['available_officers'] as List<dynamic>?)
              ?.map((e) => DirectoryOfficerOptionModel.fromJson(Map<String, dynamic>.from(e as Map)))
              .toList() ??
          const [],
      isReadOnly: json['is_read_only'] == true,
    );
  }
}

class PendingClientProfileRequestModel {
  final String requestId;
  final String clientId;
  final String clientName;
  final String clientCode;
  final String branchId;
  final String branchName;
  final String requestedByName;
  final Map<String, dynamic> proposedChanges;
  final Map<String, dynamic> previousValues;
  final String? createdAt;

  const PendingClientProfileRequestModel({
    required this.requestId,
    required this.clientId,
    required this.clientName,
    this.clientCode = '',
    required this.branchId,
    this.branchName = '',
    this.requestedByName = '',
    this.proposedChanges = const {},
    this.previousValues = const {},
    this.createdAt,
  });

  factory PendingClientProfileRequestModel.fromJson(Map<String, dynamic> json) {
    return PendingClientProfileRequestModel(
      requestId: json['request_id']?.toString() ?? '',
      clientId: json['client_id']?.toString() ?? '',
      clientName: json['client_name']?.toString() ?? 'Unknown Member',
      clientCode: json['client_code']?.toString() ?? '',
      branchId: json['branch_id']?.toString() ?? '',
      branchName: json['branch_name']?.toString() ?? '',
      requestedByName: json['requested_by_name']?.toString() ?? '',
      proposedChanges: json['proposed_changes'] is Map
          ? Map<String, dynamic>.from(json['proposed_changes'])
          : const {},
      previousValues: json['previous_values'] is Map
          ? Map<String, dynamic>.from(json['previous_values'])
          : const {},
      createdAt: json['created_at']?.toString(),
    );
  }
}

class PortfolioOfficerSummaryModel {
  final String officerId;
  final String username;
  final String fullName;
  final int groupsCount;
  final int groupedClientsCount;
  final int ungroupedClientsCount;
  final int affectedClientsCount;
  final int openLoansCount;

  const PortfolioOfficerSummaryModel({
    required this.officerId,
    required this.username,
    required this.fullName,
    this.groupsCount = 0,
    this.groupedClientsCount = 0,
    this.ungroupedClientsCount = 0,
    this.affectedClientsCount = 0,
    this.openLoansCount = 0,
  });

  factory PortfolioOfficerSummaryModel.fromJson(Map<String, dynamic> json) {
    return PortfolioOfficerSummaryModel(
      officerId: json['officer_id']?.toString() ?? '',
      username: json['username']?.toString() ?? '',
      fullName: json['full_name']?.toString() ?? '',
      groupsCount: (json['groups_count'] as num?)?.toInt() ?? 0,
      groupedClientsCount: (json['grouped_clients_count'] as num?)?.toInt() ?? 0,
      ungroupedClientsCount:
          (json['ungrouped_clients_count'] as num?)?.toInt() ?? 0,
      affectedClientsCount:
          (json['affected_clients_count'] as num?)?.toInt() ?? 0,
      openLoansCount: (json['open_loans_count'] as num?)?.toInt() ?? 0,
    );
  }
}

class PortfolioTransferPreviewModel {
  final String mode;
  final String branchId;
  final String branchName;
  final bool includeUngrouped;
  final PortfolioOfficerSummaryModel fromOfficer;
  final PortfolioOfficerSummaryModel toOfficer;

  const PortfolioTransferPreviewModel({
    required this.mode,
    required this.branchId,
    this.branchName = '',
    this.includeUngrouped = true,
    required this.fromOfficer,
    required this.toOfficer,
  });

  factory PortfolioTransferPreviewModel.fromJson(Map<String, dynamic> json) {
    return PortfolioTransferPreviewModel(
      mode: json['mode']?.toString() ?? 'transfer',
      branchId: json['branch_id']?.toString() ?? '',
      branchName: json['branch_name']?.toString() ?? '',
      includeUngrouped: json['include_ungrouped'] != false,
      fromOfficer: PortfolioOfficerSummaryModel.fromJson(
        Map<String, dynamic>.from(json['from_officer'] as Map? ?? const {}),
      ),
      toOfficer: PortfolioOfficerSummaryModel.fromJson(
        Map<String, dynamic>.from(json['to_officer'] as Map? ?? const {}),
      ),
    );
  }
}

class PortfolioTransferExecuteResultModel {
  final bool success;
  final String mode;
  final String branchId;
  final String fromOfficerName;
  final String toOfficerName;
  final int groupsUpdated;
  final int clientsUpdated;
  final int membershipsUpdated;
  final int loansUpdated;
  final String message;

  const PortfolioTransferExecuteResultModel({
    required this.success,
    required this.mode,
    required this.branchId,
    required this.fromOfficerName,
    required this.toOfficerName,
    this.groupsUpdated = 0,
    this.clientsUpdated = 0,
    this.membershipsUpdated = 0,
    this.loansUpdated = 0,
    required this.message,
  });

  factory PortfolioTransferExecuteResultModel.fromJson(
      Map<String, dynamic> json) {
    return PortfolioTransferExecuteResultModel(
      success: json['success'] != false,
      mode: json['mode']?.toString() ?? 'transfer',
      branchId: json['branch_id']?.toString() ?? '',
      fromOfficerName: json['from_officer_name']?.toString() ?? '',
      toOfficerName: json['to_officer_name']?.toString() ?? '',
      groupsUpdated: (json['groups_updated'] as num?)?.toInt() ?? 0,
      clientsUpdated: (json['clients_updated'] as num?)?.toInt() ?? 0,
      membershipsUpdated: (json['memberships_updated'] as num?)?.toInt() ?? 0,
      loansUpdated: (json['loans_updated'] as num?)?.toInt() ?? 0,
      message: json['message']?.toString() ?? 'Portfolio updated.',
    );
  }
}
