import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../../core/network/api_client.dart';

final systemControlRefreshSignalProvider = StateProvider<int>((ref) => 0);

final systemAdminApiServiceProvider = Provider<SystemAdminApiService>((ref) {
  final client = ref.watch(apiClientProvider);
  return SystemAdminApiService(client);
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
}
