import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/auth_controller.dart';
import '../../../core/network/api_client.dart';

final bfGovernanceApiServiceProvider = Provider<BfGovernanceApiService>((ref) {
  return BfGovernanceApiService(ref.watch(apiClientProvider));
});

final bfGovernanceOverviewProvider =
    FutureProvider<Map<String, dynamic>>((ref) async {
  ref.watch(authSessionScopeProvider);
  return ref.watch(bfGovernanceApiServiceProvider).getOverview();
});

final bfBranchWorkspaceProvider =
    FutureProvider.family<Map<String, dynamic>, String>((ref, branchId) async {
  ref.watch(authSessionScopeProvider);
  return ref.watch(bfGovernanceApiServiceProvider).getBranchWorkspace(branchId);
});

class BfGovernanceApiService {
  final ApiClient _client;
  BfGovernanceApiService(this._client);

  Future<Map<String, dynamic>> getOverview() async {
    final res = await _client.get('/api/v1/bf-governance/overview');
    return Map<String, dynamic>.from(res.data as Map);
  }

  Future<Map<String, dynamic>> getBranchWorkspace(
    String branchId, {
    int? year,
    int? month,
  }) async {
    final qp = <String, dynamic>{};
    if (year != null) qp['year'] = year;
    if (month != null) qp['month'] = month;
    final res = await _client.get(
      '/api/v1/bf-governance/branch/$branchId',
      queryParameters: qp.isNotEmpty ? qp : null,
    );
    return Map<String, dynamic>.from(res.data as Map);
  }

  Future<Map<String, dynamic>> sealCutover(Map<String, dynamic> payload) async {
    final res = await _client.post('/api/v1/bf-governance/seal', data: payload);
    return Map<String, dynamic>.from(res.data as Map);
  }

  Future<Map<String, dynamic>> lockCutover(String cutoverId) async {
    final res = await _client.post('/api/v1/bf-governance/$cutoverId/lock', data: {});
    return Map<String, dynamic>.from(res.data as Map);
  }

  Future<Map<String, dynamic>> reverseCutover(
    String cutoverId,
    String reason,
  ) async {
    final res = await _client.post(
      '/api/v1/bf-governance/$cutoverId/reverse',
      data: {'reason': reason},
    );
    return Map<String, dynamic>.from(res.data as Map);
  }
}
