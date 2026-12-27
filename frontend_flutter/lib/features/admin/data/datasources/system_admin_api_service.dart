import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../../core/network/api_client.dart';
import '../models/admin_dashboard_models.dart';

final systemControlRefreshSignalProvider = StateProvider<int>((ref) => 0);

final systemAdminApiServiceProvider = Provider<SystemAdminApiService>((ref) {
  final client = ref.watch(apiClientProvider);
  return SystemAdminApiService(client);
});

final systemTelemetryProvider =
    FutureProvider.autoDispose<SystemTelemetryModel>((ref) async {
  final api = ref.watch(systemAdminApiServiceProvider);
  return api.getSystemTelemetry();
});

/// Unified API service powering the Super Admin & Admin System Control Hub.
class SystemAdminApiService {
  final ApiClient _client;
  SystemAdminApiService(this._client);

  Future<Map<String, dynamic>> getOverview() async {
    final res = await _client.get('/api/v1/admin/system/overview');
    return Map<String, dynamic>.from(res.data as Map);
  }

  // ---------------------------------------------------------------------------
  // 1. Products & Rates
  // ---------------------------------------------------------------------------
  Future<List<Map<String, dynamic>>> listProducts({bool includeDeleted = false}) async {
    final res = await _client.get(
      '/api/v1/admin/system/products',
      queryParameters: includeDeleted ? {'include_deleted': true} : null,
    );
    final data = Map<String, dynamic>.from(res.data as Map);
    final raw = data['items'] as List<dynamic>? ?? const [];
    return raw.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
  }

  Future<Map<String, dynamic>> createProduct(Map<String, dynamic> payload) async {
    final res = await _client.post('/api/v1/admin/system/products', data: payload);
    return Map<String, dynamic>.from(res.data as Map);
  }

  Future<Map<String, dynamic>> updateProduct(String productId, Map<String, dynamic> payload) async {
    final res = await _client.patch('/api/v1/admin/system/products/$productId', data: payload);
    return Map<String, dynamic>.from(res.data as Map);
  }

  Future<Map<String, dynamic>> deleteProduct(String productId) async {
    final res = await _client.delete('/api/v1/admin/system/products/$productId');
    return Map<String, dynamic>.from(res.data as Map);
  }

  Future<Map<String, dynamic>> restoreProduct(String productId) async {
    final res = await _client.post('/api/v1/admin/system/products/$productId/restore');
    return Map<String, dynamic>.from(res.data as Map);
  }

  // ---------------------------------------------------------------------------
  // 2. Groups
  // ---------------------------------------------------------------------------
  Future<Map<String, dynamic>> listGroups({
    String? branchId,
    String? officerId,
    String? search,
    bool includeDeleted = false,
    int limit = 100,
    int offset = 0,
  }) async {
    final q = <String, dynamic>{
      'limit': limit,
      'offset': offset,
      if (includeDeleted) 'include_deleted': true,
    };
    if (branchId != null && branchId.isNotEmpty && branchId != 'ALL') q['branch_id'] = branchId;
    if (officerId != null && officerId.isNotEmpty && officerId != 'ALL') q['officer_id'] = officerId;
    if (search != null && search.trim().isNotEmpty) q['search'] = search.trim();
    final res = await _client.get('/api/v1/admin/system/groups', queryParameters: q);
    return Map<String, dynamic>.from(res.data as Map);
  }

  Future<Map<String, dynamic>> createGroup(Map<String, dynamic> payload) async {
    final res = await _client.post('/api/v1/admin/system/groups', data: payload);
    return Map<String, dynamic>.from(res.data as Map);
  }

  Future<Map<String, dynamic>> updateGroup(String groupId, Map<String, dynamic> payload) async {
    final res = await _client.patch('/api/v1/admin/system/groups/$groupId', data: payload);
    return Map<String, dynamic>.from(res.data as Map);
  }

  Future<Map<String, dynamic>> deleteGroup(String groupId) async {
    final res = await _client.delete('/api/v1/admin/system/groups/$groupId');
    return Map<String, dynamic>.from(res.data as Map);
  }

  Future<Map<String, dynamic>> restoreGroup(String groupId) async {
    final res = await _client.post('/api/v1/admin/system/groups/$groupId/restore');
    return Map<String, dynamic>.from(res.data as Map);
  }

  // ---------------------------------------------------------------------------
  // 3. Members
  // ---------------------------------------------------------------------------
  Future<Map<String, dynamic>> listMembers({
    String? branchId,
    String? groupId,
    String? status,
    String? search,
    bool includeDeleted = false,
    int limit = 50,
    int offset = 0,
  }) async {
    final q = <String, dynamic>{
      'limit': limit,
      'offset': offset,
      if (includeDeleted) 'include_deleted': true,
    };
    if (branchId != null && branchId.isNotEmpty && branchId != 'ALL') q['branch_id'] = branchId;
    if (groupId != null && groupId.isNotEmpty && groupId != 'ALL') q['group_id'] = groupId;
    if (status != null && status.isNotEmpty && status != 'ALL') q['status'] = status;
    if (search != null && search.trim().isNotEmpty) q['search'] = search.trim();
    final res = await _client.get('/api/v1/admin/system/members', queryParameters: q);
    return Map<String, dynamic>.from(res.data as Map);
  }

  Future<Map<String, dynamic>> getMemberDetail(String clientId) async {
    final res = await _client.get('/api/v1/admin/system/members/$clientId');
    return Map<String, dynamic>.from(res.data as Map);
  }

  Future<Map<String, dynamic>> updateMember(String clientId, Map<String, dynamic> payload) async {
    final res = await _client.patch('/api/v1/admin/system/members/$clientId', data: payload);
    return Map<String, dynamic>.from(res.data as Map);
  }

  Future<Map<String, dynamic>> deleteMember(String clientId) async {
    final res = await _client.delete('/api/v1/admin/system/members/$clientId');
    return Map<String, dynamic>.from(res.data as Map);
  }

  Future<Map<String, dynamic>> restoreMember(String clientId) async {
    final res = await _client.post('/api/v1/admin/system/members/$clientId/restore');
    return Map<String, dynamic>.from(res.data as Map);
  }

  // ---------------------------------------------------------------------------
  // 4. Inventory & Catalog Helpers
  // ---------------------------------------------------------------------------
  Future<Map<String, dynamic>> setReorderLevel({
    required String branchId,
    required String itemId,
    required int reorderLevel,
  }) async {
    final res = await _client.patch(
      '/api/v1/admin/system/inventory/reorder-level',
      data: {'branch_id': branchId, 'item_id': itemId, 'reorder_level': reorderLevel},
    );
    return Map<String, dynamic>.from(res.data as Map);
  }

  Future<Map<String, dynamic>> toggleCatalogItemActive(String itemId, bool isActive) async {
    final res = await _client.patch(
      '/api/v1/admin/system/catalog-item/$itemId/active',
      data: {'is_active': isActive},
    );
    return Map<String, dynamic>.from(res.data as Map);
  }

  // ---------------------------------------------------------------------------
  // 5. Branches & Misc Officer
  // ---------------------------------------------------------------------------
  Future<List<Map<String, dynamic>>> listBranches() async {
    final res = await _client.get('/api/v1/admin/system/branches');
    final data = Map<String, dynamic>.from(res.data as Map);
    final raw = data['items'] as List<dynamic>? ?? const [];
    return raw.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
  }

  Future<Map<String, dynamic>> assignMiscOfficer(String branchId, String officerId) async {
    final res = await _client.post(
      '/api/v1/admin/system/branches/$branchId/misc-officer',
      data: {'officer_id': officerId},
    );
    return Map<String, dynamic>.from(res.data as Map);
  }

  // ---------------------------------------------------------------------------
  // 6. Super Admin Exclusive Technical Controls
  // ---------------------------------------------------------------------------
  Future<Map<String, dynamic>> createBranch(Map<String, dynamic> payload) async {
    final res = await _client.post('/api/v1/admin/system/technical/branches', data: payload);
    return Map<String, dynamic>.from(res.data as Map);
  }

  Future<Map<String, dynamic>> updateBranchTechnical(String branchId, Map<String, dynamic> payload) async {
    final res = await _client.patch('/api/v1/admin/system/technical/branches/$branchId', data: payload);
    return Map<String, dynamic>.from(res.data as Map);
  }

  Future<List<Map<String, dynamic>>> listSettings() async {
    final res = await _client.get('/api/v1/admin/system/technical/settings');
    final data = Map<String, dynamic>.from(res.data as Map);
    final raw = data['items'] as List<dynamic>? ?? const [];
    return raw.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
  }

  Future<Map<String, dynamic>> upsertSetting({
    required String key,
    required String value,
    String? description,
  }) async {
    final res = await _client.put(
      '/api/v1/admin/system/technical/settings',
      data: {'key': key, 'value': value, 'description': description},
    );
    return Map<String, dynamic>.from(res.data as Map);
  }

  Future<Map<String, dynamic>> inspectRecords(
    String entity, {
    String? branchId,
    String? search,
    int limit = 25,
    int offset = 0,
  }) async {
    final q = <String, dynamic>{'limit': limit, 'offset': offset};
    if (branchId != null && branchId.isNotEmpty && branchId != 'ALL') q['branch_id'] = branchId;
    if (search != null && search.trim().isNotEmpty) q['search'] = search.trim();
    final res = await _client.get('/api/v1/admin/system/technical/records/$entity', queryParameters: q);
    return Map<String, dynamic>.from(res.data as Map);
  }

  Future<Map<String, dynamic>> flushCaches() async {
    final res = await _client.post('/api/v1/admin/system/technical/cache/flush');
    return Map<String, dynamic>.from(res.data as Map);
  }

  // ---------------------------------------------------------------------------
  // 7. Approvals, Reversals & Group/Member Extensions (Admin + Super Admin)
  // ---------------------------------------------------------------------------
  Future<Map<String, dynamic>> getApprovalsSummary({String? branchId}) async {
    final q = <String, dynamic>{};
    if (branchId != null && branchId.isNotEmpty && branchId != 'ALL') q['branch_id'] = branchId;
    final res = await _client.get('/api/v1/admin/system/approvals/summary', queryParameters: q);
    return Map<String, dynamic>.from(res.data as Map);
  }

  Future<Map<String, dynamic>> requestReversal({
    required String recordId,
    required String recordType,
    required String reason,
    String? branchId,
  }) async {
    final res = await _client.post(
      '/api/v1/admin/system/reversals/request',
      data: {
        'record_id': recordId,
        'record_type': recordType,
        'reason': reason,
        if (branchId != null && branchId.isNotEmpty) 'branch_id': branchId,
      },
    );
    return Map<String, dynamic>.from(res.data as Map);
  }

  Future<Map<String, dynamic>> actOnReversal(String requestId, String action) async {
    final res = await _client.post(
      '/api/v1/admin/approvals/reversal',
      data: {'request_id': requestId, 'action': action},
    );
    return Map<String, dynamic>.from(res.data as Map);
  }

  Future<Map<String, dynamic>> actOnWithdrawal(
    String requestId,
    String action, {
    String? reasonOrNotes,
    String? operationalDate,
  }) async {
    final res = await _client.post(
      '/api/v1/admin/system/approvals/withdrawal/$requestId',
      data: {
        'action': action,
        if (reasonOrNotes != null) 'notes_or_reason': reasonOrNotes,
        if (operationalDate != null) 'operational_date': operationalDate,
      },
    );
    return Map<String, dynamic>.from(res.data as Map);
  }

  Future<Map<String, dynamic>> actOnTreasuryRequest(
    String requestId,
    String action, {
    String? reasonOrNotes,
  }) async {
    final res = await _client.post(
      '/api/v1/admin/system/approvals/treasury/$requestId',
      data: {
        'action': action,
        if (reasonOrNotes != null) 'notes_or_reason': reasonOrNotes,
      },
    );
    return Map<String, dynamic>.from(res.data as Map);
  }

  Future<Map<String, dynamic>> actOnTransfer(
    String transferId,
    String action, {
    String? reasonOrNotes,
  }) async {
    final res = await _client.post(
      '/api/v1/admin/system/approvals/transfer/$transferId',
      data: {
        'action': action,
        if (reasonOrNotes != null) 'notes_or_reason': reasonOrNotes,
      },
    );
    return Map<String, dynamic>.from(res.data as Map);
  }

  Future<Map<String, dynamic>> actOnProfileUpdate(
    String requestId,
    String action, {
    String? reasonOrNotes,
  }) async {
    final res = await _client.post(
      '/api/v1/admin/system/approvals/profile-update/$requestId',
      data: {
        'action': action,
        if (reasonOrNotes != null) 'notes_or_reason': reasonOrNotes,
      },
    );
    return Map<String, dynamic>.from(res.data as Map);
  }

  Future<Map<String, dynamic>> actOnEodConfirmation({
    required String branchId,
    required String closureDate,
    required String action,
    String? reasonOrNotes,
  }) async {
    final res = await _client.post(
      '/api/v1/admin/system/approvals/eod',
      data: {
        'branch_id': branchId,
        'closure_date': closureDate,
        'action': action,
        if (reasonOrNotes != null) 'notes_or_reason': reasonOrNotes,
      },
    );
    return Map<String, dynamic>.from(res.data as Map);
  }

  Future<Map<String, dynamic>> resyncGroupSequence(String groupId) async {
    final res = await _client.post('/api/v1/admin/system/groups/$groupId/resync-sequence');
    return Map<String, dynamic>.from(res.data as Map);
  }

  Future<Map<String, dynamic>> getMemberGuarantors(String clientId) async {
    final res = await _client.get('/api/v1/admin/system/members/$clientId/guarantors');
    return Map<String, dynamic>.from(res.data as Map);
  }

  Future<Map<String, dynamic>> updateGuarantor(String guarantorId, Map<String, dynamic> payload) async {
    final res = await _client.patch('/api/v1/admin/system/guarantors/$guarantorId', data: payload);
    return Map<String, dynamic>.from(res.data as Map);
  }

  Future<Map<String, dynamic>> getMemberDocuments(String clientId) async {
    final res = await _client.get('/api/v1/admin/system/members/$clientId/documents');
    return Map<String, dynamic>.from(res.data as Map);
  }

  // ---------------------------------------------------------------------------
  // 8. Loans Non-Financial Metadata
  // ---------------------------------------------------------------------------
  Future<Map<String, dynamic>> listLoans({
    String? branchId,
    String? status,
    String? officerId,
    String? search,
    int limit = 50,
    int offset = 0,
  }) async {
    final q = <String, dynamic>{'limit': limit, 'offset': offset};
    if (branchId != null && branchId.isNotEmpty && branchId != 'ALL') q['branch_id'] = branchId;
    if (status != null && status.isNotEmpty && status != 'ALL') q['status'] = status;
    if (officerId != null && officerId.isNotEmpty && officerId != 'ALL') q['officer_id'] = officerId;
    if (search != null && search.trim().isNotEmpty) q['search'] = search.trim();
    final res = await _client.get('/api/v1/admin/system/loans', queryParameters: q);
    return Map<String, dynamic>.from(res.data as Map);
  }

  Future<Map<String, dynamic>> updateLoanMetadata(String loanId, {String? officerId, String? notes}) async {
    final res = await _client.patch(
      '/api/v1/admin/system/loans/$loanId',
      data: {
        if (officerId != null) 'officer_id': officerId,
        if (notes != null) 'notes': notes,
      },
    );
    return Map<String, dynamic>.from(res.data as Map);
  }

  // ---------------------------------------------------------------------------
  // 9. Super Admin Technical Operations & Maintenance
  // ---------------------------------------------------------------------------
  Future<Map<String, dynamic>> getHierarchy() async {
    final res = await _client.get('/api/v1/admin/system/technical/hierarchy');
    return Map<String, dynamic>.from(res.data as Map);
  }

  Future<Map<String, dynamic>> upsertRegion(String name, {String? regionId}) async {
    final res = regionId == null
        ? await _client.post('/api/v1/admin/system/technical/regions', data: {'name': name})
        : await _client.patch('/api/v1/admin/system/technical/regions/$regionId', data: {'name': name});
    return Map<String, dynamic>.from(res.data as Map);
  }

  Future<Map<String, dynamic>> upsertZone(String name, {String? regionId, String? zoneId}) async {
    final body = {'name': name, if (regionId != null) 'region_id': regionId};
    final res = zoneId == null
        ? await _client.post('/api/v1/admin/system/technical/zones', data: body)
        : await _client.patch('/api/v1/admin/system/technical/zones/$zoneId', data: body);
    return Map<String, dynamic>.from(res.data as Map);
  }

  Future<Map<String, dynamic>> setBranchBusinessDate({
    required String branchId,
    required String businessDate,
    required String reason,
    bool forceNonWorking = false,
  }) async {
    final res = await _client.patch(
      '/api/v1/admin/system/technical/branches/$branchId/business-date',
      data: {
        'business_date': businessDate,
        'reason': reason,
        'force_non_working': forceNonWorking,
      },
    );
    return Map<String, dynamic>.from(res.data as Map);
  }

  Future<List<Map<String, dynamic>>> listEodStatus({
    String? branchId,
    String? dateFrom,
    String? dateTo,
    String? status,
  }) async {
    final q = <String, dynamic>{};
    if (branchId != null && branchId.isNotEmpty && branchId != 'ALL') q['branch_id'] = branchId;
    if (dateFrom != null && dateFrom.isNotEmpty) q['date_from'] = dateFrom;
    if (dateTo != null && dateTo.isNotEmpty) q['date_to'] = dateTo;
    if (status != null && status.isNotEmpty && status != 'ALL') q['status'] = status;
    final res = await _client.get('/api/v1/admin/system/technical/eod-status', queryParameters: q);
    final raw = (res.data as Map)['items'] as List<dynamic>? ?? const [];
    return raw.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
  }

  Future<Map<String, dynamic>> reopenEodDay({
    required String branchId,
    required String targetDate,
    required String reason,
    bool reopenMasterCashbook = true,
    bool reopenAreaConfirmation = true,
  }) async {
    final res = await _client.post(
      '/api/v1/admin/system/technical/eod/reopen',
      data: {
        'branch_id': branchId,
        'target_date': targetDate,
        'reopen_master_cashbook': reopenMasterCashbook,
        'reopen_area_confirmation': reopenAreaConfirmation,
        'reason': reason,
      },
    );
    return Map<String, dynamic>.from(res.data as Map);
  }

  Future<List<Map<String, dynamic>>> listMonthlyReports({String? branchId, int? year, String? status}) async {
    final q = <String, dynamic>{};
    if (branchId != null && branchId.isNotEmpty && branchId != 'ALL') q['branch_id'] = branchId;
    if (year != null) q['year'] = year;
    if (status != null && status.isNotEmpty && status != 'ALL') q['status'] = status;
    final res = await _client.get('/api/v1/admin/system/technical/monthly-reports', queryParameters: q);
    final raw = (res.data as Map)['items'] as List<dynamic>? ?? const [];
    return raw.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
  }

  Future<Map<String, dynamic>> reopenMonthlyReport(String submissionId, String reason) async {
    final res = await _client.post(
      '/api/v1/admin/system/technical/monthly-reports/$submissionId/reopen',
      data: {'reason': reason},
    );
    return Map<String, dynamic>.from(res.data as Map);
  }

  Future<List<Map<String, dynamic>>> listAuthLockouts() async {
    final res = await _client.get('/api/v1/admin/system/technical/auth-lockouts');
    final raw = (res.data as Map)['items'] as List<dynamic>? ?? const [];
    return raw.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
  }

  Future<Map<String, dynamic>> unlockAuthKey(String limitKey, {String? reason}) async {
    final res = await _client.post(
      '/api/v1/admin/system/technical/auth-lockouts/unlock',
      data: {'limit_key': limitKey, if (reason != null) 'reason': reason},
    );
    return Map<String, dynamic>.from(res.data as Map);
  }

  Future<Map<String, dynamic>> clearExpiredAuthLockouts() async {
    final res = await _client.post('/api/v1/admin/system/technical/auth-lockouts/clear-expired');
    return Map<String, dynamic>.from(res.data as Map);
  }

  Future<Map<String, dynamic>> shiftLoanSchedule({
    required String branchId,
    required String fromDate,
    String? groupId,
    String? loanId,
    String? targetMeetingDay,
    String? reason,
    bool dryRun = true,
  }) async {
    final res = await _client.post(
      '/api/v1/admin/system/technical/loans/shift-schedule',
      data: {
        'branch_id': branchId,
        'from_date': fromDate,
        if (groupId != null && groupId.isNotEmpty) 'group_id': groupId,
        if (loanId != null && loanId.isNotEmpty) 'loan_id': loanId,
        if (targetMeetingDay != null && targetMeetingDay.isNotEmpty) 'target_meeting_day': targetMeetingDay,
        if (reason != null && reason.isNotEmpty) 'reason': reason,
        'dry_run': dryRun,
      },
    );
    return Map<String, dynamic>.from(res.data as Map);
  }

  Future<Map<String, dynamic>> previewLapsSweep({String? branchId, int thresholdDays = 90}) async {
    final q = <String, dynamic>{'threshold_days': thresholdDays};
    if (branchId != null && branchId.isNotEmpty && branchId != 'ALL') q['branch_id'] = branchId;
    final res = await _client.get('/api/v1/admin/system/technical/batch/sweep-laps-preview', queryParameters: q);
    return Map<String, dynamic>.from(res.data as Map);
  }

  Future<Map<String, dynamic>> executeLapsSweep({String? branchId, int thresholdDays = 90}) async {
    final q = <String, dynamic>{'threshold_days': thresholdDays};
    if (branchId != null && branchId.isNotEmpty && branchId != 'ALL') q['branch_id'] = branchId;
    final res = await _client.post('/api/v1/admin/system/technical/batch/sweep-laps', queryParameters: q);
    return Map<String, dynamic>.from(res.data as Map);
  }

  Future<Map<String, dynamic>> evaluateDefaulters({String? branchId}) async {
    final q = <String, dynamic>{};
    if (branchId != null && branchId.isNotEmpty && branchId != 'ALL') q['branch_id'] = branchId;
    final res = await _client.post('/api/v1/admin/system/technical/batch/evaluate-defaulters', queryParameters: q);
    return Map<String, dynamic>.from(res.data as Map);
  }

  Future<Map<String, dynamic>> runOverdueSweep({
    String? branchId,
    bool dryRun = false,
    bool includeGlReclassification = true,
  }) async {
    final q = <String, dynamic>{
      'dry_run': dryRun,
      'include_gl_reclassification': includeGlReclassification,
    };
    if (branchId != null && branchId.isNotEmpty && branchId != 'ALL') q['branch_id'] = branchId;
    final res = await _client.post('/api/v1/admin/system/technical/batch/overdue-sweep', queryParameters: q);
    return Map<String, dynamic>.from(res.data as Map);
  }

  Future<List<Map<String, dynamic>>> getOverdueSweepHistory({int limit = 5}) async {
    final res = await _client.get(
      '/api/v1/admin/system/technical/batch/overdue-sweep/history',
      queryParameters: {'limit': limit},
    );
    final raw = (res.data as Map)['items'] as List<dynamic>? ?? const [];
    return raw.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
  }

  Future<Map<String, dynamic>> deleteStorageObject({
    required String bucket,
    required String path,
    required String reason,
  }) async {
    final res = await _client.delete(
      '/api/v1/admin/system/technical/storage/object',
      queryParameters: {'bucket': bucket, 'path': path, 'reason': reason},
    );
    return Map<String, dynamic>.from(res.data as Map);
  }

  Future<List<Map<String, dynamic>>> listIdempotencyKeys({
    String? status,
    String? branchId,
    String? search,
  }) async {
    final q = <String, dynamic>{};
    if (status != null && status.isNotEmpty && status != 'ALL') q['status'] = status;
    if (branchId != null && branchId.isNotEmpty && branchId != 'ALL') q['branch_id'] = branchId;
    if (search != null && search.trim().isNotEmpty) q['search'] = search.trim();
    final res = await _client.get('/api/v1/admin/system/technical/idempotency-keys', queryParameters: q);
    final raw = (res.data as Map)['items'] as List<dynamic>? ?? const [];
    return raw.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
  }

  Future<Map<String, dynamic>> releaseIdempotencyLock(String key, String reason) async {
    final res = await _client.post(
      '/api/v1/admin/system/technical/idempotency-keys/release',
      data: {'key': key, 'reason': reason},
    );
    return Map<String, dynamic>.from(res.data as Map);
  }

  Future<Map<String, dynamic>> pruneSecurityTokens() async {
    final res = await _client.post('/api/v1/admin/system/technical/maintenance/prune-security-tokens');
    return Map<String, dynamic>.from(res.data as Map);
  }

  Future<List<int>> exportRecordsCsv(
    String entity, {
    String? branchId,
    String? search,
  }) async {
    final q = <String, dynamic>{};
    if (branchId != null && branchId.isNotEmpty && branchId != 'ALL') q['branch_id'] = branchId;
    if (search != null && search.trim().isNotEmpty) q['search'] = search.trim();
    final res = await _client.get(
      '/api/v1/admin/system/technical/records/$entity/export-csv',
      queryParameters: q,
      options: Options(responseType: ResponseType.bytes),
    );
    final raw = res.data;
    if (raw is List<int>) return raw;
    if (raw is List) return raw.cast<int>();
    return raw.toString().codeUnits;
  }

  Future<Map<String, dynamic>> getAccountingRules() async {
    final res = await _client.get('/api/v1/admin/system/technical/accounting-rules');
    return Map<String, dynamic>.from(res.data as Map);
  }

  Future<Map<String, dynamic>> togglePostingRule(String ruleId, bool enabled, String reason) async {
    final res = await _client.patch(
      '/api/v1/admin/system/technical/posting-rules/$ruleId/toggle',
      data: {'enabled': enabled, 'reason': reason},
    );
    return Map<String, dynamic>.from(res.data as Map);
  }

  Future<Map<String, dynamic>> createPostingRuleVersion({
    required String eventType,
    required String debitAccount,
    required String creditAccount,
    required String reason,
    String? effectiveFrom,
  }) async {
    final res = await _client.post(
      '/api/v1/admin/system/technical/posting-rules',
      data: {
        'event_type': eventType,
        'debit_account': debitAccount,
        'credit_account': creditAccount,
        'reason': reason,
        if (effectiveFrom != null && effectiveFrom.isNotEmpty) 'effective_from': effectiveFrom,
      },
    );
    return Map<String, dynamic>.from(res.data as Map);
  }

  Future<List<Map<String, dynamic>>> listClientStatusesTechnical() async {
    final res = await _client.get('/api/v1/admin/system/technical/client-statuses');
    final raw = (res.data as Map)['items'] as List<dynamic>? ?? const [];
    return raw.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
  }

  Future<Map<String, dynamic>> updateClientStatusMetadata(String statusId, Map<String, dynamic> payload) async {
    final res = await _client.patch('/api/v1/admin/system/technical/client-statuses/$statusId', data: payload);
    return Map<String, dynamic>.from(res.data as Map);
  }

  Future<List<Map<String, dynamic>>> listNotificationsTechnical() async {
    final res = await _client.get('/api/v1/admin/system/technical/notifications');
    final raw = (res.data as Map)['items'] as List<dynamic>? ?? const [];
    return raw.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
  }

  Future<Map<String, dynamic>> createNotificationTechnical({
    required String type,
    required String recipient,
    required String title,
    required String message,
  }) async {
    final res = await _client.post(
      '/api/v1/admin/system/technical/notifications',
      data: {
        'type': type,
        'recipient': recipient,
        'title': title,
        'message': message,
      },
    );
    return Map<String, dynamic>.from(res.data as Map);
  }

  Future<SystemTelemetryModel> getSystemTelemetry() async {
    final res = await _client.get('/api/v1/admin/system/telemetry');
    return SystemTelemetryModel.fromJson(
      Map<String, dynamic>.from(res.data as Map),
    );
  }
}
