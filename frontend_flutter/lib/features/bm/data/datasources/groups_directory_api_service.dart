import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../../core/network/api_client.dart';
import '../models/groups_directory_models.dart';

final groupsDirectoryApiServiceProvider = Provider<GroupsDirectoryApiService>((ref) {
  return GroupsDirectoryApiService(ref.watch(apiClientProvider));
});

class GroupsDirectoryApiService {
  final ApiClient _apiClient;

  GroupsDirectoryApiService(this._apiClient);

  Future<GroupDirectoryListResponseModel> listGroups({
    String? branchId,
    String? officerId,
    String? meetingDay,
    String? statusFilter,
    String? search,
    int limit = 50,
    int offset = 0,
  }) async {
    final queryParams = <String, dynamic>{
      'limit': limit,
      'offset': offset,
    };
    if (branchId != null && branchId.isNotEmpty) queryParams['branch_id'] = branchId;
    if (officerId != null && officerId.isNotEmpty) queryParams['officer_id'] = officerId;
    if (meetingDay != null && meetingDay.isNotEmpty) queryParams['meeting_day'] = meetingDay;
    if (statusFilter != null && statusFilter.isNotEmpty) queryParams['status'] = statusFilter;
    if (search != null && search.trim().isNotEmpty) queryParams['search'] = search.trim();

    final res = await _apiClient.get('/api/v1/bm/directory/groups', queryParameters: queryParams);
    return GroupDirectoryListResponseModel.fromJson(Map<String, dynamic>.from(res.data as Map));
  }

  Future<GroupMembersDetailResponseModel> getGroupMembers(String groupId) async {
    final res = await _apiClient.get('/api/v1/bm/directory/groups/$groupId/members');
    return GroupMembersDetailResponseModel.fromJson(Map<String, dynamic>.from(res.data as Map));
  }

  Future<MemberDirectoryListResponseModel> listMembers({
    String? branchId,
    String? groupId,
    String? officerId,
    String? meetingDay,
    String? statusFilter,
    bool overdueOnly = false,
    String? search,
    int limit = 50,
    int offset = 0,
  }) async {
    final queryParams = <String, dynamic>{
      'limit': limit,
      'offset': offset,
      'overdue_only': overdueOnly,
    };
    if (branchId != null && branchId.isNotEmpty) queryParams['branch_id'] = branchId;
    if (groupId != null && groupId.isNotEmpty) queryParams['group_id'] = groupId;
    if (officerId != null && officerId.isNotEmpty) queryParams['officer_id'] = officerId;
    if (meetingDay != null && meetingDay.isNotEmpty) queryParams['meeting_day'] = meetingDay;
    if (statusFilter != null && statusFilter.isNotEmpty) queryParams['status'] = statusFilter;
    if (search != null && search.trim().isNotEmpty) queryParams['search'] = search.trim();

    final res = await _apiClient.get('/api/v1/bm/directory/members', queryParameters: queryParams);
    return MemberDirectoryListResponseModel.fromJson(Map<String, dynamic>.from(res.data as Map));
  }

  Future<Map<String, dynamic>> createGroup({
    required String name,
    String? branchId,
    String? groupNumber,
    required String meetingDay,
    String? meetingLocation,
    String? officerId,
    String? leaderName,
    String status = 'Active',
  }) async {
    final res = await _apiClient.post(
      '/api/v1/bm/directory/groups',
      data: {
        'name': name,
        if (branchId != null && branchId.isNotEmpty) 'branch_id': branchId,
        if (groupNumber != null && groupNumber.isNotEmpty) 'group_number': groupNumber,
        'meeting_day': meetingDay,
        if (meetingLocation != null && meetingLocation.isNotEmpty)
          'meeting_location': meetingLocation,
        if (officerId != null && officerId.isNotEmpty) 'officer_id': officerId,
        if (leaderName != null && leaderName.isNotEmpty) 'leader_name': leaderName,
        'status': status,
      },
    );
    return Map<String, dynamic>.from(res.data as Map);
  }

  Future<Map<String, dynamic>> updateGroup({
    required String groupId,
    String? name,
    String? groupNumber,
    String? meetingDay,
    String? meetingLocation,
    String? leaderClientId,
    bool clearLeader = false,
    String? status,
  }) async {
    final body = <String, dynamic>{};
    if (name != null) body['name'] = name;
    if (groupNumber != null) body['group_number'] = groupNumber;
    if (meetingDay != null) body['meeting_day'] = meetingDay;
    if (meetingLocation != null) body['meeting_location'] = meetingLocation;
    if (clearLeader) {
      body['clear_leader'] = true;
    } else if (leaderClientId != null) {
      body['leader_client_id'] = leaderClientId;
    }
    if (status != null) body['status'] = status;

    final res = await _apiClient.patch('/api/v1/bm/directory/groups/$groupId', data: body);
    return Map<String, dynamic>.from(res.data as Map);
  }

  Future<Map<String, dynamic>> reassignGroupOfficer({
    required String groupId,
    required String toOfficerId,
    required String reason,
  }) async {
    final res = await _apiClient.post(
      '/api/v1/bm/directory/groups/$groupId/reassign-officer',
      data: {
        'to_officer_id': toOfficerId,
        'reason': reason,
      },
    );
    return Map<String, dynamic>.from(res.data as Map);
  }

  Future<Map<String, dynamic>> moveMemberGroup({
    required String clientId,
    required String targetGroupId,
    required String reason,
  }) async {
    final res = await _apiClient.post(
      '/api/v1/bm/directory/members/$clientId/move-group',
      data: {
        'target_group_id': targetGroupId,
        'reason': reason,
      },
    );
    return Map<String, dynamic>.from(res.data as Map);
  }

  Future<List<int>> exportDirectory({
    required String dataset,
    required String format,
    String? branchId,
    String? groupId,
    String? officerId,
    String? meetingDay,
    String? statusFilter,
    bool overdueOnly = false,
    String? search,
  }) async {
    final queryParams = <String, dynamic>{
      'dataset': dataset,
      'fmt': format,
      'overdue_only': overdueOnly,
    };
    if (branchId != null && branchId.isNotEmpty) queryParams['branch_id'] = branchId;
    if (groupId != null && groupId.isNotEmpty) queryParams['group_id'] = groupId;
    if (officerId != null && officerId.isNotEmpty) queryParams['officer_id'] = officerId;
    if (meetingDay != null && meetingDay.isNotEmpty) queryParams['meeting_day'] = meetingDay;
    if (statusFilter != null && statusFilter.isNotEmpty) queryParams['status'] = statusFilter;
    if (search != null && search.trim().isNotEmpty) queryParams['search'] = search.trim();

    final res = await _apiClient.get(
      '/api/v1/bm/directory/export',
      queryParameters: queryParams,
      options: Options(responseType: ResponseType.bytes),
    );
    final raw = res.data;
    if (raw is List<int>) return raw;
    if (raw is List) return raw.map((e) => (e as num).toInt()).toList();
    return const <int>[];
  }

  Future<List<PendingClientProfileRequestModel>> getPendingProfileRequests({
    String? branchId,
  }) async {
    final queryParams = <String, dynamic>{};
    if (branchId != null && branchId.isNotEmpty) queryParams['branch_id'] = branchId;
    final res = await _apiClient.get(
      '/api/v1/bm/approvals/client-updates/pending',
      queryParameters: queryParams.isNotEmpty ? queryParams : null,
    );
    final list = res.data as List<dynamic>? ?? const [];
    return list
        .map((e) => PendingClientProfileRequestModel.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();
  }

  Future<Map<String, dynamic>> approveProfileRequest(String requestId) async {
    final res = await _apiClient.post('/api/v1/bm/approvals/client-updates/$requestId/approve');
    return Map<String, dynamic>.from(res.data as Map);
  }

  Future<Map<String, dynamic>> rejectProfileRequest(String requestId, String reason) async {
    final res = await _apiClient.post(
      '/api/v1/bm/approvals/client-updates/$requestId/reject',
      data: {'reason': reason},
    );
    return Map<String, dynamic>.from(res.data as Map);
  }

  Future<Map<String, dynamic>> getClientDossier(String clientCode) async {
    final res = await _apiClient.get(
      '/api/v1/co/portfolio/dossier',
      queryParameters: {'client_code': clientCode},
    );
    return Map<String, dynamic>.from(res.data as Map);
  }

  Future<PortfolioTransferPreviewModel> previewPortfolioTransfer({
    required String mode,
    String? branchId,
    required String fromOfficerId,
    required String toOfficerId,
    bool includeUngrouped = true,
  }) async {
    final res = await _apiClient.post(
      '/api/v1/bm/directory/portfolio/preview',
      data: {
        'mode': mode,
        if (branchId != null && branchId.isNotEmpty) 'branch_id': branchId,
        'from_officer_id': fromOfficerId,
        'to_officer_id': toOfficerId,
        'include_ungrouped': includeUngrouped,
      },
    );
    return PortfolioTransferPreviewModel.fromJson(
      Map<String, dynamic>.from(res.data as Map),
    );
  }

  Future<PortfolioTransferExecuteResultModel> executePortfolioTransfer({
    required String mode,
    String? branchId,
    required String fromOfficerId,
    required String toOfficerId,
    bool includeUngrouped = true,
    required String reason,
  }) async {
    final res = await _apiClient.post(
      '/api/v1/bm/directory/portfolio/execute',
      data: {
        'mode': mode,
        if (branchId != null && branchId.isNotEmpty) 'branch_id': branchId,
        'from_officer_id': fromOfficerId,
        'to_officer_id': toOfficerId,
        'include_ungrouped': includeUngrouped,
        'reason': reason.trim(),
      },
    );
    return PortfolioTransferExecuteResultModel.fromJson(
      Map<String, dynamic>.from(res.data as Map),
    );
  }
}
