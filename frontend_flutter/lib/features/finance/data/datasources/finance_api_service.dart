import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/auth/auth_controller.dart';
import '../../../../core/network/api_client.dart';
import '../models/finance_dashboard_models.dart';

final financeApiServiceProvider = Provider<FinanceApiService>((ref) {
  return FinanceApiService(ref.watch(apiClientProvider));
});

final financeDashboardProvider =
    FutureProvider.family<FinanceDashboardModel, FinanceDashboardQuery>(
  (ref, query) async {
    ref.watch(authSessionScopeProvider);
    final api = ref.watch(financeApiServiceProvider);
    return api.fetchDashboard(query);
  },
);

class FinanceApiService {
  final ApiClient _client;
  FinanceApiService(this._client);

  Future<FinanceDashboardModel> fetchDashboard(
    FinanceDashboardQuery query,
  ) async {
    final qp = <String, dynamic>{
      'period': query.period,
    };
    if (query.year != null) qp['year'] = query.year;
    if (query.month != null) qp['month'] = query.month;
    if (query.businessDate != null && query.businessDate!.trim().isNotEmpty) {
      qp['business_date'] = query.businessDate!.trim();
    }
    final res = await _client.get('/api/v1/finance/dashboard', queryParameters: qp);
    return FinanceDashboardModel.fromJson(
      Map<String, dynamic>.from((res.data as Map?) ?? const {}),
    );
  }
}
