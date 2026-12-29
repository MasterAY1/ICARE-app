// lib/features/am/data/datasources/am_api_service.dart
import 'dart:typed_data';
import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../../core/network/api_client.dart';
import '../models/am_dashboard_models.dart';

final amApiServiceProvider = Provider<AmApiService>((ref) {
  final apiClient = ref.watch(apiClientProvider);
  return AmApiService(apiClient);
});

class AmApiService {
  final ApiClient _apiClient;

  AmApiService(this._apiClient);

  /// Fetch raw JSON map of AM dashboard data
  Future<Map<String, dynamic>> getAmDashboardDataRaw({
    String? businessDate,
    String? startDate,
    String? endDate,
    String period = 'today',
  }) async {
    final queryParams = <String, dynamic>{'period': period};
    if (businessDate != null && businessDate.isNotEmpty) {
      queryParams['business_date'] = businessDate;
    }
    if (startDate != null && startDate.isNotEmpty) {
      queryParams['start_date'] = startDate;
    }
    if (endDate != null && endDate.isNotEmpty) {
      queryParams['end_date'] = endDate;
    }

    final response = await _apiClient.get(
      '/api/v1/am/dashboard',
      queryParameters: queryParams,
    );

    return response.data as Map<String, dynamic>;
  }

  /// Fetch Area-scoped Branch & Credit Officer peer rankings (zero salary bonus targets)
  Future<Map<String, dynamic>> getAreaRankings({
    String period = 'today',
    String? businessDate,
  }) async {
    final queryParams = <String, dynamic>{'period': period};
    if (businessDate != null && businessDate.isNotEmpty) {
      queryParams['business_date'] = businessDate;
    }
    final response = await _apiClient.get(
      '/api/v1/am/rankings',
      queryParameters: queryParams,
    );
    return Map<String, dynamic>.from(response.data as Map);
  }

  /// Fetch presentation-ready AM dashboard data
  Future<AmDashboardDataModel> getAmDashboardData({
    String? businessDate,
    String? startDate,
    String? endDate,
  }) async {
    final raw = await getAmDashboardDataRaw(
      businessDate: businessDate,
      startDate: startDate,
      endDate: endDate,
    );
    return AmDashboardDataModel.fromJson(raw);
  }

  /// Fetch officer productivity metrics for an assigned branch
  Future<BranchOfficerProductivityResponseModel> getBranchOfficerProductivity({
    required String branchId,
    String? startDate,
    String? endDate,
  }) async {
    final queryParams = <String, dynamic>{};
    if (startDate != null && startDate.isNotEmpty) {
      queryParams['start_date'] = startDate;
    }
    if (endDate != null && endDate.isNotEmpty) {
      queryParams['end_date'] = endDate;
    }

    final response = await _apiClient.get(
      '/api/v1/am/branch-officer-productivity/$branchId',
      queryParameters: queryParams.isNotEmpty ? queryParams : null,
    );

    return BranchOfficerProductivityResponseModel.fromJson(response.data as Map<String, dynamic>);
  }

  /// Fetch Area Approvals Hub
  Future<AreaApprovalsHubModel> getAmApprovals({String? businessDate}) async {
    final queryParams = <String, dynamic>{};
    if (businessDate != null && businessDate.isNotEmpty) {
      queryParams['business_date'] = businessDate;
    }

    final response = await _apiClient.get(
      '/api/v1/am/approvals',
      queryParameters: queryParams.isNotEmpty ? queryParams : null,
    );

    return AreaApprovalsHubModel.fromJson(response.data as Map<String, dynamic>);
  }

  /// Confirm individual branch EOD
  Future<Map<String, dynamic>> confirmBranchEod({
    required String branchId,
    required String closureDate,
    String? notes,
  }) async {
    final response = await _apiClient.post(
      '/api/v1/am/confirm-branch-eod',
      data: {
        'branch_id': branchId,
        'closure_date': closureDate,
        'notes': notes,
      },
    );
    return response.data as Map<String, dynamic>;
  }

  /// Return/reject individual branch EOD with notes for BM correction
  Future<Map<String, dynamic>> rejectBranchEod({
    required String branchId,
    required String closureDate,
    required String reason,
  }) async {
    final response = await _apiClient.post(
      '/api/v1/am/reject-branch-eod',
      data: {
        'branch_id': branchId,
        'closure_date': closureDate,
        'reason': reason,
      },
    );
    return response.data as Map<String, dynamic>;
  }

  /// Master Area 1 daily closure lock
  Future<Map<String, dynamic>> confirmAreaClosure({
    required String areaName,
    required String closureDate,
  }) async {
    final response = await _apiClient.post(
      '/api/v1/am/confirm-area-closure',
      data: {
        'area_name': areaName,
        'closure_date': closureDate,
      },
    );
    return response.data as Map<String, dynamic>;
  }

  /// Approve high-value loan (> ₦300k)
  Future<Map<String, dynamic>> approveHighValueLoan({
    required String loanId,
    required String disbursementDate,
  }) async {
    final response = await _apiClient.post(
      '/api/v1/am/approve-loan',
      data: {
        'loan_id': loanId,
        'disbursement_date': disbursementDate,
      },
    );
    return response.data as Map<String, dynamic>;
  }

  /// Reject high-value loan
  Future<Map<String, dynamic>> rejectHighValueLoan({
    required String loanId,
    String? reason,
  }) async {
    final response = await _apiClient.post(
      '/api/v1/am/reject-loan',
      data: {
        'loan_id': loanId,
        'reason': reason ?? 'Rejected by Area Manager',
      },
    );
    return response.data as Map<String, dynamic>;
  }

  /// Sign off inter-branch client transfer
  Future<Map<String, dynamic>> signOffTransfer({
    required String transferId,
    String? notes,
  }) async {
    final response = await _apiClient.post(
      '/api/v1/am/sign-off-transfer',
      data: {
        'transfer_id': transferId,
        'notes': notes,
      },
    );
    return response.data as Map<String, dynamic>;
  }

  /// Reject inter-branch client transfer
  Future<Map<String, dynamic>> rejectTransfer({
    required String transferId,
    required String reason,
  }) async {
    final response = await _apiClient.post(
      '/api/v1/am/reject-transfer',
      data: {
        'transfer_id': transferId,
        'reason': reason,
      },
    );
    return response.data as Map<String, dynamic>;
  }

  /// Approve branch-level reversal / correction request
  Future<Map<String, dynamic>> approveBranchReversal(
    String requestId, {
    required String idempotencyKey,
  }) async {
    final response = await _apiClient.post(
      '/api/v1/am/approve-branch-reversal',
      data: {'request_id': requestId, 'idempotency_key': idempotencyKey},
      options: Options(headers: {'X-Idempotency-Key': idempotencyKey}),
    );
    return response.data as Map<String, dynamic>;
  }

  /// Reject branch-level reversal / correction request
  Future<Map<String, dynamic>> rejectBranchReversal(
    String requestId,
    String reason, {
    required String idempotencyKey,
  }) async {
    final response = await _apiClient.post(
      '/api/v1/am/reject-branch-reversal',
      data: {'request_id': requestId, 'reason': reason, 'idempotency_key': idempotencyKey},
      options: Options(headers: {'X-Idempotency-Key': idempotencyKey}),
    );
    return response.data as Map<String, dynamic>;
  }

  /// Approve manual branch-level bank withdrawal request
  Future<Map<String, dynamic>> approveBranchWithdrawal({
    required String requestId,
    required String idempotencyKey,
    String? notes,
  }) async {
    final response = await _apiClient.post(
      '/api/v1/am/approve-branch-withdrawal',
      data: {
        'request_id': requestId,
        'idempotency_key': idempotencyKey,
        if (notes != null && notes.trim().isNotEmpty) 'notes': notes.trim(),
      },
      options: Options(headers: {'X-Idempotency-Key': idempotencyKey}),
    );
    return response.data as Map<String, dynamic>;
  }

  /// Reject manual branch-level bank withdrawal request
  Future<Map<String, dynamic>> rejectBranchWithdrawal({
    required String requestId,
    required String notes,
    required String idempotencyKey,
  }) async {
    final response = await _apiClient.post(
      '/api/v1/am/reject-branch-withdrawal',
      data: {
        'request_id': requestId,
        'reason': notes.trim(),
        'idempotency_key': idempotencyKey,
      },
      options: Options(headers: {'X-Idempotency-Key': idempotencyKey}),
    );
    return response.data as Map<String, dynamic>;
  }

  /// Fetch Branch Handover Summary for read-only inspection & downloads
  Future<BranchHandoverSummaryModel> getBranchHandover({
    required String branchId,
    String? businessDate,
  }) async {
    final queryParams = <String, dynamic>{};
    if (businessDate != null && businessDate.isNotEmpty) {
      queryParams['business_date'] = businessDate;
    }

    final response = await _apiClient.get(
      '/api/v1/am/branch-handover/$branchId',
      queryParameters: queryParams.isNotEmpty ? queryParams : null,
    );

    return BranchHandoverSummaryModel.fromJson(response.data as Map<String, dynamic>);
  }

  /// Fetch Branch Supervisory Inspection Data
  Future<Map<String, dynamic>> getBranchInspection({
    required String branchId,
    String? businessDate,
  }) async {
    final queryParams = <String, dynamic>{};
    if (businessDate != null && businessDate.isNotEmpty) {
      queryParams['business_date'] = businessDate;
    }

    final response = await _apiClient.get(
      '/api/v1/am/branch-inspection/$branchId',
      queryParameters: queryParams.isNotEmpty ? queryParams : null,
    );

    return response.data as Map<String, dynamic>;
  }

  /// Download Area Excel Report as Bytes
  Future<Uint8List> downloadAreaExcel({String? businessDate}) async {
    final queryParams = <String, dynamic>{};
    if (businessDate != null && businessDate.isNotEmpty) {
      queryParams['business_date'] = businessDate;
    }

    final response = await _apiClient.get(
      '/api/v1/am/reports/excel',
      queryParameters: queryParams.isNotEmpty ? queryParams : null,
      options: Options(responseType: ResponseType.bytes),
    );

    return Uint8List.fromList(response.data as List<int>);
  }
}
