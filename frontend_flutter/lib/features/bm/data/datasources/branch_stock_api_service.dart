import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../../core/network/api_client.dart';
import '../models/branch_stock_models.dart';

final branchStockApiServiceProvider = Provider<BranchStockApiService>((ref) {
  return BranchStockApiService(ref.watch(apiClientProvider));
});

class BranchStockApiService {
  final ApiClient _client;
  BranchStockApiService(this._client);

  static String? _cleanBranchParam(String? branchId) {
    if (branchId == null || branchId.isEmpty || branchId == 'ALL_HO') return null;
    return branchId;
  }

  Future<BranchStockOverviewModel> getOverview({
    String? branchId,
    String? category,
    String? search,
    String? stockFilter,
    bool inStockOnly = false,
  }) async {
    final q = <String, dynamic>{'in_stock_only': inStockOnly};
    final effBid = _cleanBranchParam(branchId);
    if (effBid != null) q['branch_id'] = effBid;
    if (category != null && category.isNotEmpty && category != 'ALL') {
      q['category'] = category;
    }
    if (search != null && search.trim().isNotEmpty) q['search'] = search.trim();
    if (stockFilter != null && stockFilter.isNotEmpty && stockFilter != 'ALL') {
      q['stock_filter'] = stockFilter;
    }
    final res = await _client.get('/api/v1/bm/stock/overview', queryParameters: q);
    return BranchStockOverviewModel.fromJson(Map<String, dynamic>.from(res.data as Map));
  }

  Future<ConsolidatedStockOverviewModel> getConsolidatedOverview({
    String? category,
    String? search,
  }) async {
    final q = <String, dynamic>{};
    if (category != null && category.isNotEmpty && category != 'ALL') {
      q['category'] = category;
    }
    if (search != null && search.trim().isNotEmpty) q['search'] = search.trim();
    final res = await _client.get('/api/v1/bm/stock/consolidated-overview', queryParameters: q);
    return ConsolidatedStockOverviewModel.fromJson(Map<String, dynamic>.from(res.data as Map));
  }

  Future<InstitutionMonthlyStockSummaryModel> getInstitutionMonthlySummary({
    required int year,
    required int month,
  }) async {
    final res = await _client.get(
      '/api/v1/bm/stock/monthly-report/institution-summary',
      queryParameters: {'year': year, 'month': month},
    );
    return InstitutionMonthlyStockSummaryModel.fromJson(Map<String, dynamic>.from(res.data as Map));
  }

  Future<Map<String, dynamic>> updateReorderLevel({
    String? branchId,
    required String itemId,
    required int reorderLevel,
  }) async {
    final res = await _client.patch(
      '/api/v1/bm/stock/reorder-level',
      data: {
        if (branchId != null) 'branch_id': branchId,
        'item_id': itemId,
        'reorder_level': reorderLevel,
      },
    );
    return Map<String, dynamic>.from(res.data as Map);
  }

  Future<List<StockDispatchModel>> listDispatches({
    String? branchId,
    String? direction,
    String? statusFilter,
  }) async {
    final q = <String, dynamic>{};
    final effBid = _cleanBranchParam(branchId);
    if (effBid != null) q['branch_id'] = effBid;
    if (direction != null && direction.isNotEmpty && direction != 'ALL') {
      q['direction'] = direction;
    }
    if (statusFilter != null && statusFilter.isNotEmpty && statusFilter != 'ALL') {
      q['status'] = statusFilter;
    }
    final res = await _client.get('/api/v1/bm/stock/dispatches', queryParameters: q);
    final raw = (res.data as Map)['items'] as List<dynamic>? ?? const [];
    return raw
        .whereType<Map>()
        .map((e) => StockDispatchModel.fromJson(Map<String, dynamic>.from(e)))
        .toList();
  }

  Future<Map<String, dynamic>> requestInterBranchTransfer(Map<String, dynamic> payload) async {
    final res = await _client.post('/api/v1/bm/stock/transfers/request', data: payload);
    return Map<String, dynamic>.from(res.data as Map);
  }

  Future<Map<String, dynamic>> confirmDispatchReceipt(
    String dispatchId,
    Map<String, dynamic> payload,
  ) async {
    final res = await _client.post('/api/v1/bm/stock/dispatches/$dispatchId/confirm', data: payload);
    return Map<String, dynamic>.from(res.data as Map);
  }

  Future<Map<String, dynamic>> cancelDispatch(String dispatchId) async {
    final res = await _client.post('/api/v1/bm/stock/dispatches/$dispatchId/cancel', data: {});
    return Map<String, dynamic>.from(res.data as Map);
  }

  Future<List<StockRequisitionModel>> listRequisitions({
    String? branchId,
    String? statusFilter,
  }) async {
    final q = <String, dynamic>{};
    final effBid = _cleanBranchParam(branchId);
    if (effBid != null) q['branch_id'] = effBid;
    if (statusFilter != null && statusFilter.isNotEmpty && statusFilter != 'ALL') {
      q['status'] = statusFilter;
    }
    final res = await _client.get('/api/v1/bm/stock/requisitions', queryParameters: q);
    final raw = (res.data as Map)['items'] as List<dynamic>? ?? const [];
    return raw
        .whereType<Map>()
        .map((e) => StockRequisitionModel.fromJson(Map<String, dynamic>.from(e)))
        .toList();
  }

  Future<Map<String, dynamic>> createRequisition(Map<String, dynamic> payload) async {
    final res = await _client.post('/api/v1/bm/stock/requisitions', data: payload);
    return Map<String, dynamic>.from(res.data as Map);
  }

  Future<Map<String, dynamic>> cancelRequisition(String requisitionId) async {
    final res = await _client.post('/api/v1/bm/stock/requisitions/$requisitionId/cancel', data: {});
    return Map<String, dynamic>.from(res.data as Map);
  }

  Future<List<StockAdjustmentRequestModel>> listAdjustments({
    String? branchId,
    String? statusFilter,
  }) async {
    final q = <String, dynamic>{};
    final effBid = _cleanBranchParam(branchId);
    if (effBid != null) q['branch_id'] = effBid;
    if (statusFilter != null && statusFilter.isNotEmpty && statusFilter != 'ALL') {
      q['status'] = statusFilter;
    }
    final res = await _client.get('/api/v1/bm/stock/adjustments', queryParameters: q);
    final raw = (res.data as Map)['items'] as List<dynamic>? ?? const [];
    return raw
        .whereType<Map>()
        .map((e) => StockAdjustmentRequestModel.fromJson(Map<String, dynamic>.from(e)))
        .toList();
  }

  Future<Map<String, dynamic>> createAdjustmentRequest(Map<String, dynamic> payload) async {
    final res = await _client.post('/api/v1/bm/stock/adjustments', data: payload);
    return Map<String, dynamic>.from(res.data as Map);
  }

  Future<Map<String, dynamic>> cancelAdjustmentRequest(String requestId) async {
    final res = await _client.post('/api/v1/bm/stock/adjustments/$requestId/cancel', data: {});
    return Map<String, dynamic>.from(res.data as Map);
  }

  Future<MonthlyStockReportModel> getMonthlyReport({
    String? branchId,
    required int year,
    required int month,
  }) async {
    final effBid = _cleanBranchParam(branchId);
    final res = await _client.get(
      '/api/v1/bm/stock/monthly-report',
      queryParameters: {
        if (effBid != null) 'branch_id': effBid,
        'year': year,
        'month': month,
      },
    );
    return MonthlyStockReportModel.fromJson(Map<String, dynamic>.from(res.data as Map));
  }

  Future<MonthlyStockReportModel> submitMonthlyReport({
    String? branchId,
    required int year,
    required int month,
    String? bmNotes,
  }) async {
    final res = await _client.post(
      '/api/v1/bm/stock/monthly-report/submit',
      data: {
        if (branchId != null && branchId.isNotEmpty) 'branch_id': branchId,
        'year': year,
        'month': month,
        if (bmNotes != null && bmNotes.trim().isNotEmpty) 'bm_notes': bmNotes.trim(),
      },
    );
    return MonthlyStockReportModel.fromJson(Map<String, dynamic>.from(res.data as Map));
  }

  Future<List<StockMovementModel>> listMovements({
    String? branchId,
    String? movementType,
    String? saleType,
    String? search,
  }) async {
    final q = <String, dynamic>{'limit': 150, 'offset': 0};
    final effBid = _cleanBranchParam(branchId);
    if (effBid != null) q['branch_id'] = effBid;
    if (movementType != null && movementType.isNotEmpty && movementType != 'ALL') {
      q['movement_type'] = movementType;
    }
    if (saleType != null && saleType.isNotEmpty && saleType != 'ALL') {
      q['sale_type'] = saleType;
    }
    if (search != null && search.trim().isNotEmpty) q['search'] = search.trim();
    final res = await _client.get('/api/v1/bm/stock/movements', queryParameters: q);
    final raw = (res.data as Map)['items'] as List<dynamic>? ?? const [];
    return raw
        .whereType<Map>()
        .map((e) => StockMovementModel.fromJson(Map<String, dynamic>.from(e)))
        .toList();
  }

  Future<Uint8List> exportFile({
    required String dataset,
    String format = 'csv',
    String? branchId,
    int? year,
    int? month,
    String? category,
    String? search,
  }) async {
    final q = <String, dynamic>{
      'dataset': dataset,
      'format': format,
    };
    final effBid = _cleanBranchParam(branchId);
    if (effBid != null) q['branch_id'] = effBid;
    if (year != null) q['year'] = year;
    if (month != null) q['month'] = month;
    if (category != null && category.isNotEmpty && category != 'ALL') {
      q['category'] = category;
    }
    if (search != null && search.trim().isNotEmpty) q['search'] = search.trim();
    final res = await _client.get(
      '/api/v1/bm/stock/export',
      queryParameters: q,
      options: Options(responseType: ResponseType.bytes),
    );
    final raw = res.data;
    if (raw is Uint8List) return raw;
    if (raw is List<int>) return Uint8List.fromList(raw);
    if (raw is List) {
      return Uint8List.fromList(raw.map((e) => (e as num).toInt()).toList());
    }
    return Uint8List(0);
  }
}
