import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/network/api_client.dart';

final hrApiServiceProvider = Provider<HrApiService>((ref) {
  final client = ref.watch(apiClientProvider);
  return HrApiService(client);
});

final hrDashboardProvider =
    FutureProvider.autoDispose<HrDashboardSummaryModel>((ref) async {
  return ref.read(hrApiServiceProvider).getDashboard();
});

class HrCountBreakdownItem {
  final String label;
  final int count;

  const HrCountBreakdownItem({
    required this.label,
    required this.count,
  });
}

class HrTransferRecordModel {
  final String id;
  final String userId;
  final String username;
  final String fullName;
  final String? fromBranchId;
  final String fromBranchName;
  final String? toBranchId;
  final String toBranchName;
  final String? fromRole;
  final String? toRole;
  final String effectiveDate;
  final String reason;
  final String transferredByName;
  final String createdAt;

  const HrTransferRecordModel({
    required this.id,
    required this.userId,
    required this.username,
    required this.fullName,
    this.fromBranchId,
    required this.fromBranchName,
    this.toBranchId,
    required this.toBranchName,
    this.fromRole,
    this.toRole,
    required this.effectiveDate,
    required this.reason,
    required this.transferredByName,
    required this.createdAt,
  });

  factory HrTransferRecordModel.fromJson(Map<String, dynamic> json) {
    return HrTransferRecordModel(
      id: json['id']?.toString() ?? '',
      userId: json['user_id']?.toString() ?? '',
      username: json['username']?.toString() ?? '',
      fullName: json['full_name']?.toString() ??
          json['username']?.toString() ??
          '',
      fromBranchId: json['from_branch_id']?.toString(),
      fromBranchName: json['from_branch_name']?.toString() ?? '-',
      toBranchId: json['to_branch_id']?.toString(),
      toBranchName: json['to_branch_name']?.toString() ?? '-',
      fromRole: json['from_role']?.toString(),
      toRole: json['to_role']?.toString(),
      effectiveDate: json['effective_date']?.toString() ?? '',
      reason: json['reason']?.toString() ?? '',
      transferredByName: json['transferred_by_name']?.toString() ?? 'System',
      createdAt: json['created_at']?.toString() ?? '',
    );
  }
}

class HrRecentLoginModel {
  final String id;
  final String username;
  final String status;
  final String loginTime;
  final String? deviceName;
  final String? browser;
  final String? operatingSystem;

  const HrRecentLoginModel({
    required this.id,
    required this.username,
    required this.status,
    required this.loginTime,
    this.deviceName,
    this.browser,
    this.operatingSystem,
  });

  factory HrRecentLoginModel.fromJson(Map<String, dynamic> json) {
    return HrRecentLoginModel(
      id: json['id']?.toString() ?? '',
      username: json['username']?.toString() ?? '',
      status: json['status']?.toString() ?? 'SUCCESS',
      loginTime: json['login_time']?.toString() ?? '',
      deviceName: json['device_name']?.toString(),
      browser: json['browser']?.toString(),
      operatingSystem: json['operating_system']?.toString(),
    );
  }
}

class HrBranchStaffingItem {
  final String branchId;
  final String branchName;
  final String areaName;
  final bool hasBranchManager;
  final String? branchManagerName;
  final int activeCoCount;
  final int activeStaffCount;
  final int inactiveCount;
  final int incompleteDossiersCount;
  final int unverifiedEmailCount;

  const HrBranchStaffingItem({
    required this.branchId,
    required this.branchName,
    required this.areaName,
    required this.hasBranchManager,
    this.branchManagerName,
    required this.activeCoCount,
    required this.activeStaffCount,
    required this.inactiveCount,
    required this.incompleteDossiersCount,
    required this.unverifiedEmailCount,
  });

  factory HrBranchStaffingItem.fromJson(Map<String, dynamic> json) {
    return HrBranchStaffingItem(
      branchId: json['branch_id']?.toString() ?? '',
      branchName: json['branch_name']?.toString() ?? 'Branch',
      areaName: json['area_name']?.toString() ?? 'Assigned Region',
      hasBranchManager: json['has_branch_manager'] == true,
      branchManagerName: json['branch_manager_name']?.toString(),
      activeCoCount: (json['active_co_count'] as num?)?.toInt() ?? 0,
      activeStaffCount: (json['active_staff_count'] as num?)?.toInt() ?? 0,
      inactiveCount: (json['inactive_count'] as num?)?.toInt() ?? 0,
      incompleteDossiersCount:
          (json['incomplete_dossiers_count'] as num?)?.toInt() ?? 0,
      unverifiedEmailCount:
          (json['unverified_email_count'] as num?)?.toInt() ?? 0,
    );
  }
}

class HrDashboardSummaryModel {
  final bool schemaReady;
  final int totalStaff;
  final int activeStaff;
  final int inactiveStaff;
  final int verifiedEmailCount;
  final int unverifiedEmailCount;
  final int email2faEnabledCount;
  final int incompleteDossierCount;
  final int failedLogins24h;
  final int branchesMissingBm;
  final int newHires30d;
  final int exitsOrDeactivations30d;
  final int transfers30d;
  final List<HrBranchStaffingItem> branchStaffingCoverage;
  final List<HrCountBreakdownItem> byRole;
  final List<HrCountBreakdownItem> byBranch;
  final List<HrTransferRecordModel> recentTransfers;
  final List<HrRecentLoginModel> recentLogins;

  const HrDashboardSummaryModel({
    required this.schemaReady,
    required this.totalStaff,
    required this.activeStaff,
    required this.inactiveStaff,
    required this.verifiedEmailCount,
    required this.unverifiedEmailCount,
    required this.email2faEnabledCount,
    required this.incompleteDossierCount,
    required this.failedLogins24h,
    this.branchesMissingBm = 0,
    this.newHires30d = 0,
    this.exitsOrDeactivations30d = 0,
    this.transfers30d = 0,
    this.branchStaffingCoverage = const [],
    required this.byRole,
    required this.byBranch,
    required this.recentTransfers,
    required this.recentLogins,
  });

  factory HrDashboardSummaryModel.fromJson(Map<String, dynamic> json) {
    final roleRows = (json['by_role'] as List<dynamic>? ?? const [])
        .whereType<Map>()
        .map((m) => HrCountBreakdownItem(
              label: m['role']?.toString() ?? 'Staff',
              count: (m['count'] as num?)?.toInt() ?? 0,
            ))
        .toList();
    final branchRows = (json['by_branch'] as List<dynamic>? ?? const [])
        .whereType<Map>()
        .map((m) => HrCountBreakdownItem(
              label: m['branch']?.toString() ?? 'Head Office',
              count: (m['count'] as num?)?.toInt() ?? 0,
            ))
        .toList();
    final coverageRows =
        (json['branch_staffing_coverage'] as List<dynamic>? ?? const [])
            .whereType<Map>()
            .map((m) =>
                HrBranchStaffingItem.fromJson(Map<String, dynamic>.from(m)))
            .toList();
    final transfers = (json['recent_transfers'] as List<dynamic>? ?? const [])
        .whereType<Map>()
        .map((m) =>
            HrTransferRecordModel.fromJson(Map<String, dynamic>.from(m)))
        .toList();
    final logins = (json['recent_logins'] as List<dynamic>? ?? const [])
        .whereType<Map>()
        .map((m) => HrRecentLoginModel.fromJson(Map<String, dynamic>.from(m)))
        .toList();

    return HrDashboardSummaryModel(
      schemaReady: json['schema_ready'] != false,
      totalStaff: (json['total_staff'] as num?)?.toInt() ?? 0,
      activeStaff: (json['active_staff'] as num?)?.toInt() ?? 0,
      inactiveStaff: (json['inactive_staff'] as num?)?.toInt() ?? 0,
      verifiedEmailCount: (json['verified_email_count'] as num?)?.toInt() ?? 0,
      unverifiedEmailCount:
          (json['unverified_email_count'] as num?)?.toInt() ?? 0,
      email2faEnabledCount:
          (json['email_2fa_enabled_count'] as num?)?.toInt() ?? 0,
      incompleteDossierCount:
          (json['incomplete_dossier_count'] as num?)?.toInt() ?? 0,
      failedLogins24h: (json['failed_logins_24h'] as num?)?.toInt() ?? 0,
      branchesMissingBm: (json['branches_missing_bm'] as num?)?.toInt() ?? 0,
      newHires30d: (json['new_hires_30d'] as num?)?.toInt() ?? 0,
      exitsOrDeactivations30d:
          (json['exits_or_deactivations_30d'] as num?)?.toInt() ?? 0,
      transfers30d: (json['transfers_30d'] as num?)?.toInt() ?? 0,
      branchStaffingCoverage: coverageRows,
      byRole: roleRows,
      byBranch: branchRows,
      recentTransfers: transfers,
      recentLogins: logins,
    );
  }
}

class HrStaffHeaderModel {
  final String id;
  final String username;
  final String fullName;
  final String role;
  final String branchName;
  final bool isActive;
  final String phone;
  final String email;
  final bool emailVerified;

  const HrStaffHeaderModel({
    required this.id,
    required this.username,
    required this.fullName,
    required this.role,
    required this.branchName,
    required this.isActive,
    required this.phone,
    required this.email,
    required this.emailVerified,
  });

  factory HrStaffHeaderModel.fromJson(Map<String, dynamic> json) {
    return HrStaffHeaderModel(
      id: json['id']?.toString() ?? '',
      username: json['username']?.toString() ?? '',
      fullName: json['full_name']?.toString() ?? '',
      role: json['role']?.toString() ?? '',
      branchName: json['branch_name']?.toString() ?? 'Head Office',
      isActive: json['is_active'] != false,
      phone: json['phone']?.toString() ?? '',
      email: json['email']?.toString() ?? '',
      emailVerified: json['email_verified'] == true,
    );
  }
}

class HrStaffDossierModel {
  final String userId;
  final String employeeCode;
  final String jobTitle;
  final String gradeLevel;
  final String employmentType;
  final String employmentStatus;
  final String? hireDate;
  final String? confirmationDate;
  final String? exitDate;
  final String residentialAddress;
  final String guarantorName;
  final String guarantorPhone;
  final String guarantorRelationship;
  final String nextOfKinName;
  final String nextOfKinPhone;
  final String notes;
  final String? updatedAt;

  const HrStaffDossierModel({
    required this.userId,
    this.employeeCode = '',
    this.jobTitle = '',
    this.gradeLevel = '',
    this.employmentType = 'Full-Time',
    this.employmentStatus = 'Active',
    this.hireDate,
    this.confirmationDate,
    this.exitDate,
    this.residentialAddress = '',
    this.guarantorName = '',
    this.guarantorPhone = '',
    this.guarantorRelationship = '',
    this.nextOfKinName = '',
    this.nextOfKinPhone = '',
    this.notes = '',
    this.updatedAt,
  });

  factory HrStaffDossierModel.fromJson(Map<String, dynamic> json) {
    return HrStaffDossierModel(
      userId: json['user_id']?.toString() ?? '',
      employeeCode: json['employee_code']?.toString() ?? '',
      jobTitle: json['job_title']?.toString() ?? '',
      gradeLevel: json['grade_level']?.toString() ?? '',
      employmentType: json['employment_type']?.toString() ?? 'Full-Time',
      employmentStatus: json['employment_status']?.toString() ?? 'Active',
      hireDate: json['hire_date']?.toString(),
      confirmationDate: json['confirmation_date']?.toString(),
      exitDate: json['exit_date']?.toString(),
      residentialAddress: json['residential_address']?.toString() ?? '',
      guarantorName: json['guarantor_name']?.toString() ?? '',
      guarantorPhone: json['guarantor_phone']?.toString() ?? '',
      guarantorRelationship: json['guarantor_relationship']?.toString() ?? '',
      nextOfKinName: json['next_of_kin_name']?.toString() ?? '',
      nextOfKinPhone: json['next_of_kin_phone']?.toString() ?? '',
      notes: json['notes']?.toString() ?? '',
      updatedAt: json['updated_at']?.toString(),
    );
  }
}

class HrStaffDossierResponseModel {
  final bool schemaReady;
  final bool canEdit;
  final HrStaffHeaderModel staff;
  final HrStaffDossierModel dossier;

  const HrStaffDossierResponseModel({
    required this.schemaReady,
    required this.canEdit,
    required this.staff,
    required this.dossier,
  });

  factory HrStaffDossierResponseModel.fromJson(Map<String, dynamic> json) {
    return HrStaffDossierResponseModel(
      schemaReady: json['schema_ready'] != false,
      canEdit: json['can_edit'] == true,
      staff: HrStaffHeaderModel.fromJson(
        Map<String, dynamic>.from((json['staff'] as Map?) ?? const {}),
      ),
      dossier: HrStaffDossierModel.fromJson(
        Map<String, dynamic>.from((json['dossier'] as Map?) ?? const {}),
      ),
    );
  }
}

class HrApiService {
  final ApiClient _client;

  HrApiService(this._client);

  Future<HrDashboardSummaryModel> getDashboard() async {
    final res = await _client.get(
      '/api/v1/hr/dashboard',
      options: Options(extra: {'bypass_offline_cache': true}),
    );
    return HrDashboardSummaryModel.fromJson(
      Map<String, dynamic>.from(res.data as Map),
    );
  }

  Future<HrStaffDossierResponseModel> getStaffDossier(String userId) async {
    final res = await _client.get(
      '/api/v1/hr/staff/$userId/dossier',
      options: Options(extra: {'bypass_offline_cache': true}),
    );
    return HrStaffDossierResponseModel.fromJson(
      Map<String, dynamic>.from(res.data as Map),
    );
  }

  Future<HrStaffDossierResponseModel> saveStaffDossier(
    String userId,
    Map<String, dynamic> payload,
  ) async {
    final res = await _client.put(
      '/api/v1/hr/staff/$userId/dossier',
      data: payload,
    );
    return HrStaffDossierResponseModel.fromJson(
      Map<String, dynamic>.from(res.data as Map),
    );
  }

  Future<List<HrTransferRecordModel>> getTransfers({
    String? userId,
    String? branchId,
    int limit = 100,
  }) async {
    final res = await _client.get(
      '/api/v1/hr/transfers',
      queryParameters: {
        if (userId != null && userId.isNotEmpty) 'user_id': userId,
        if (branchId != null && branchId.isNotEmpty) 'branch_id': branchId,
        'limit': limit,
      },
      options: Options(extra: {'bypass_offline_cache': true}),
    );
    final data = Map<String, dynamic>.from(res.data as Map);
    final rawItems = data['items'] as List<dynamic>? ?? const [];
    return rawItems
        .whereType<Map>()
        .map((m) =>
            HrTransferRecordModel.fromJson(Map<String, dynamic>.from(m)))
        .toList();
  }
}
