import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../../core/network/api_client.dart';

final procurementRefreshSignalProvider = StateProvider<int>((ref) => 0);

final procurementApiServiceProvider = Provider<ProcurementApiService>((ref) {
  final client = ref.watch(apiClientProvider);
  return ProcurementApiService(client);
});

/// API service powering the dedicated Procurement Officer & Admin Asset Hub.
class ProcurementApiService {
  final ApiClient _client;
  ProcurementApiService(this._client);

  Future<Map<String, dynamic>> getOverview({
    String? branchId,
    String period = 'all',
    int? year,
    int? month,
    String? businessDate,
  }) async {
    final query = <String, dynamic>{'period': period};
    if (branchId != null && branchId.isNotEmpty && branchId != 'ALL') {
      query['branch_id'] = branchId;
    }
    if (year != null) query['year'] = year;
    if (month != null) query['month'] = month;
    if (businessDate != null && businessDate.isNotEmpty) {
      query['business_date'] = businessDate;
    }
    final response = await _client.get('/api/v1/procurement/overview', queryParameters: query);
    return Map<String, dynamic>.from(response.data as Map);
  }

  Future<Map<String, dynamic>> getStockMatrix({
    String? category,
    String? search,
    bool inStockOnly = false,
  }) async {
    final query = <String, dynamic>{
      'in_stock_only': inStockOnly,
    };
    if (category != null && category.isNotEmpty && category != 'ALL') {
      query['category'] = category;
    }
    if (search != null && search.trim().isNotEmpty) {
      query['search'] = search.trim();
    }
    final response = await _client.get('/api/v1/procurement/stock-matrix', queryParameters: query);
    return Map<String, dynamic>.from(response.data as Map);
  }

  Future<Map<String, dynamic>> receiveStockBatch(Map<String, dynamic> payload) async {
    final response = await _client.post('/api/v1/procurement/receive-stock', data: payload);
    return Map<String, dynamic>.from(response.data as Map);
  }

  Future<Map<String, dynamic>> transferStock(Map<String, dynamic> payload) async {
    final response = await _client.post('/api/v1/procurement/transfer-stock', data: payload);
    return Map<String, dynamic>.from(response.data as Map);
  }

  Future<Map<String, dynamic>> recordWriteOff(Map<String, dynamic> payload) async {
    final response = await _client.post('/api/v1/procurement/write-off', data: payload);
    return Map<String, dynamic>.from(response.data as Map);
  }

  Future<Map<String, dynamic>> upsertCatalogItem(Map<String, dynamic> payload) async {
    final response = await _client.post('/api/v1/procurement/catalog-item', data: payload);
    return Map<String, dynamic>.from(response.data as Map);
  }

  Future<Map<String, dynamic>> bulkUpdatePrices(List<Map<String, dynamic>> updates) async {
    final response = await _client.post('/api/v1/procurement/catalog-prices/bulk', data: {'updates': updates});
    return Map<String, dynamic>.from(response.data as Map);
  }

  Future<Map<String, dynamic>> getHoWarehouseStock({
    String? category,
    String? search,
    bool inStockOnly = false,
  }) async {
    final query = <String, dynamic>{'in_stock_only': inStockOnly};
    if (category != null && category.isNotEmpty && category != 'ALL') {
      query['category'] = category;
    }
    if (search != null && search.trim().isNotEmpty) {
      query['search'] = search.trim();
    }
    final response = await _client.get('/api/v1/procurement/ho-warehouse', queryParameters: query);
    return Map<String, dynamic>.from(response.data as Map);
  }

  Future<Map<String, dynamic>> updateHoReorderLevel({
    required String itemId,
    required int reorderLevel,
  }) async {
    final response = await _client.patch(
      '/api/v1/procurement/ho-warehouse/reorder-level',
      data: {'item_id': itemId, 'reorder_level': reorderLevel},
    );
    return Map<String, dynamic>.from(response.data as Map);
  }

  Future<Map<String, dynamic>> listDispatches({String? branchId, String? statusFilter}) async {
    final query = <String, dynamic>{};
    if (branchId != null && branchId.isNotEmpty) query['branch_id'] = branchId;
    if (statusFilter != null && statusFilter.isNotEmpty && statusFilter != 'ALL') {
      query['status'] = statusFilter;
    }
    final response = await _client.get('/api/v1/procurement/dispatches', queryParameters: query);
    return Map<String, dynamic>.from(response.data as Map);
  }

  Future<Map<String, dynamic>> dispatchFromHo(Map<String, dynamic> payload) async {
    final response = await _client.post('/api/v1/procurement/dispatches/ho-send', data: payload);
    return Map<String, dynamic>.from(response.data as Map);
  }

  Future<Map<String, dynamic>> reviewTransferRequest(
    String dispatchId,
    Map<String, dynamic> payload,
  ) async {
    final response = await _client.post('/api/v1/procurement/transfers/$dispatchId/review', data: payload);
    return Map<String, dynamic>.from(response.data as Map);
  }

  Future<Map<String, dynamic>> listRequisitions({String? branchId, String? statusFilter}) async {
    final query = <String, dynamic>{};
    if (branchId != null && branchId.isNotEmpty) query['branch_id'] = branchId;
    if (statusFilter != null && statusFilter.isNotEmpty && statusFilter != 'ALL') {
      query['status'] = statusFilter;
    }
    final response = await _client.get('/api/v1/procurement/requisitions', queryParameters: query);
    return Map<String, dynamic>.from(response.data as Map);
  }

  Future<Map<String, dynamic>> reviewRequisition(
    String requisitionId,
    Map<String, dynamic> payload,
  ) async {
    final response = await _client.post('/api/v1/procurement/requisitions/$requisitionId/review', data: payload);
    return Map<String, dynamic>.from(response.data as Map);
  }

  Future<Map<String, dynamic>> listAdjustments({String? branchId, String? statusFilter}) async {
    final query = <String, dynamic>{};
    if (branchId != null && branchId.isNotEmpty) query['branch_id'] = branchId;
    if (statusFilter != null && statusFilter.isNotEmpty && statusFilter != 'ALL') {
      query['status'] = statusFilter;
    }
    final response = await _client.get('/api/v1/procurement/adjustments', queryParameters: query);
    return Map<String, dynamic>.from(response.data as Map);
  }

  Future<Map<String, dynamic>> reviewAdjustment(
    String requestId,
    Map<String, dynamic> payload,
  ) async {
    final response = await _client.post('/api/v1/procurement/adjustments/$requestId/review', data: payload);
    return Map<String, dynamic>.from(response.data as Map);
  }

  Future<Map<String, dynamic>> listMonthlyReports({String? statusFilter}) async {
    final query = <String, dynamic>{};
    if (statusFilter != null && statusFilter.isNotEmpty && statusFilter != 'ALL') {
      query['status'] = statusFilter;
    }
    final response = await _client.get('/api/v1/procurement/monthly-reports', queryParameters: query);
    return Map<String, dynamic>.from(response.data as Map);
  }

  Future<Map<String, dynamic>> reviewMonthlyReport(
    String reportId,
    Map<String, dynamic> payload,
  ) async {
    final response = await _client.post('/api/v1/procurement/monthly-reports/$reportId/review', data: payload);
    return Map<String, dynamic>.from(response.data as Map);
  }
}
