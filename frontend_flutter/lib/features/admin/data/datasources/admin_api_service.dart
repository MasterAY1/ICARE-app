import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../../core/auth/auth_controller.dart';
import '../../../../core/auth/auth_state.dart';
import '../../../../core/network/api_client.dart';
import '../../../procurement/data/datasources/procurement_api_service.dart';
import '../models/admin_dashboard_models.dart';

final adminApiServiceProvider = Provider<AdminApiService>((ref) {
  final apiClient = ref.watch(apiClientProvider);
  return AdminApiService(apiClient);
});

final adminOperationsProvider =
    FutureProvider.family<AdminOperationsSnapshotModel, AdminOpsQuery>((ref, query) async {
  final api = ref.watch(adminApiServiceProvider);
  return api.getOperations(
    period: query.period,
    businessDate: query.businessDate,
    year: query.year,
    month: query.month,
  );
});

final institutionPerformanceProvider =
    FutureProvider.family<InstitutionPerformanceModel, AdminPerfQuery>((ref, query) async {
  final api = ref.watch(adminApiServiceProvider);
  return api.getPerformance(
    period: query.period,
    year: query.year,
    month: query.month,
    businessDate: query.businessDate,
    branchId: query.branchId,
  );
});

final adminRiskHealthProvider =
    FutureProvider.family<AdminRiskHealthModel, AdminRiskQuery>((ref, query) async {
  final api = ref.watch(adminApiServiceProvider);
  return api.getRiskHealth(
    period: query.period,
    year: query.year,
    month: query.month,
    businessDate: query.businessDate,
  );
});

final adminBranchDetailProvider =
    FutureProvider.family<AdminBranchDetailModel, String>((ref, branchId) async {
  final api = ref.watch(adminApiServiceProvider);
  return api.getBranchDetail(branchId);
});

/// Read-only executive asset portfolio overview for the Admin Dashboard.
/// Only fetches when authenticated; returns `null` if unavailable so core KPIs never fail.
final adminProcurementPulseProvider = FutureProvider.autoDispose<Map<String, dynamic>?>((ref) async {
  final authState = ref.watch(authControllerProvider);
  if (authState is! AuthStateAuthenticated) {
    return null;
  }
  final procApi = ref.watch(procurementApiServiceProvider);
  try {
    return await procApi.getOverview();
  } catch (_) {
    return null;
  }
});

class AdminApiService {
  final ApiClient _apiClient;

  AdminApiService(this._apiClient);

  Future<AdminOperationsSnapshotModel> getOperations({
    String period = 'today',
    String? businessDate,
    int? year,
    int? month,
  }) async {
    final queryParams = <String, dynamic>{'period': period};
    if (businessDate != null && businessDate.isNotEmpty) {
      queryParams['business_date'] = businessDate;
    }
    if (year != null) queryParams['year'] = year;
    if (month != null) queryParams['month'] = month;

    final response = await _apiClient.get(
      '/api/v1/admin/dashboard/operations',
      queryParameters: queryParams,
    );

    return AdminOperationsSnapshotModel.fromJson(response.data as Map<String, dynamic>);
  }

  Future<InstitutionPerformanceModel> getPerformance({
    String period = 'ytd',
    int year = 2026,
    int? month,
    String? businessDate,
    String? branchId,
  }) async {
    final queryParams = <String, dynamic>{
      'period': period,
      'year': year,
    };
    if (month != null) queryParams['month'] = month;
    if (businessDate != null && businessDate.isNotEmpty) {
      queryParams['business_date'] = businessDate;
    }
    if (branchId != null && branchId.isNotEmpty && branchId != 'all') {
      queryParams['branch_id'] = branchId;
    }

    final response = await _apiClient.get(
      '/api/v1/admin/dashboard/performance',
      queryParameters: queryParams,
    );

    return InstitutionPerformanceModel.fromJson(response.data as Map<String, dynamic>);
  }

  Future<AdminRiskHealthModel> getRiskHealth({
    String period = 'ytd',
    int? year,
    int? month,
    String? businessDate,
  }) async {
    final queryParams = <String, dynamic>{'period': period};
    if (year != null) queryParams['year'] = year;
    if (month != null) queryParams['month'] = month;
    if (businessDate != null && businessDate.isNotEmpty) {
      queryParams['business_date'] = businessDate;
    }
    final response = await _apiClient.get(
      '/api/v1/admin/dashboard/risk-health',
      queryParameters: queryParams,
    );
    return AdminRiskHealthModel.fromJson(response.data as Map<String, dynamic>);
  }

  Future<AdminBranchDetailModel> getBranchDetail(String branchId, {String? businessDate}) async {
    final queryParams = <String, dynamic>{};
    if (businessDate != null && businessDate.isNotEmpty) {
      queryParams['business_date'] = businessDate;
    }

    final response = await _apiClient.get(
      '/api/v1/admin/dashboard/branch/$branchId',
      queryParameters: queryParams.isNotEmpty ? queryParams : null,
    );

    return AdminBranchDetailModel.fromJson(response.data as Map<String, dynamic>);
  }

  Future<bool> approveReversal(String requestId, {String? notes}) async {
    final response = await _apiClient.post(
      '/api/v1/admin/dashboard/approvals/reversal',
      data: {
        'request_id': requestId,
        'action': 'APPROVE',
        'notes': notes,
      },
    );
    final data = response.data as Map<String, dynamic>? ?? {};
    return data['success'] == true;
  }

  Future<bool> rejectReversal(String requestId, {String? notes}) async {
    final response = await _apiClient.post(
      '/api/v1/admin/dashboard/approvals/reversal',
      data: {
        'request_id': requestId,
        'action': 'REJECT',
        'notes': notes,
      },
    );
    final data = response.data as Map<String, dynamic>? ?? {};
    return data['success'] == true;
  }

  Future<bool> approveLoan(String loanId, {String? disbursementDate, String? notes}) async {
    final response = await _apiClient.post(
      '/api/v1/admin/dashboard/approvals/loan',
      data: {
        'loan_id': loanId,
        'action': 'APPROVE',
        'disbursement_date': disbursementDate,
        'notes': notes,
      },
    );
    final data = response.data as Map<String, dynamic>? ?? {};
    return data['success'] == true;
  }

  Future<bool> rejectLoan(String loanId, {String? notes}) async {
    final response = await _apiClient.post(
      '/api/v1/admin/dashboard/approvals/loan',
      data: {
        'loan_id': loanId,
        'action': 'REJECT',
        'notes': notes,
      },
    );
    final data = response.data as Map<String, dynamic>? ?? {};
    return data['success'] == true;
  }
}
