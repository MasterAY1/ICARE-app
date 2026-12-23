import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../../core/network/api_client.dart';
import '../models/master_cashbook_models.dart';

final masterCashbookApiServiceProvider = Provider<MasterCashbookApiService>((ref) {
  final apiClient = ref.watch(apiClientProvider);
  return MasterCashbookApiService(apiClient);
});

final treasuryCategoriesCatalogProvider = FutureProvider<TreasuryCategoriesCatalog>((ref) async {
  final api = ref.watch(masterCashbookApiServiceProvider);
  try {
    return await api.getExpenseCategories();
  } catch (_) {
    return TreasuryCategoriesCatalog.fallback;
  }
});

class MasterCashbookApiService {
  final ApiClient _apiClient;

  MasterCashbookApiService(this._apiClient);

  /// Fetch Master Cashbook daily projection, tally and pending reversals
  Future<MasterCashbookDailyData> getMasterCashbookDaily({String? date, String? branch}) async {
    final queryParams = <String, dynamic>{'force_rebuild': true};
    if (date != null && date.isNotEmpty) queryParams['date'] = date;
    if (branch != null && branch.isNotEmpty) queryParams['branch'] = branch;

    final response = await _apiClient.get(
      '/api/v1/bm/cashbook/daily',
      queryParameters: queryParams,
    );
    return MasterCashbookDailyData.fromJson(response.data as Map<String, dynamic>);
  }

  /// Fetch grouped Annex-1 expense categories & commercial bank account options
  Future<TreasuryCategoriesCatalog> getExpenseCategories() async {
    final response = await _apiClient.get('/api/v1/bm/cashbook/expense-categories');
    return TreasuryCategoriesCatalog.fromJson(response.data as Map<String, dynamic>);
  }

  /// Post explicit append-only Vault-to-Bank cash deposit
  Future<Map<String, dynamic>> postBankDeposit({
    required String date,
    required double amount,
    required String reason,
    String? officer,
    String? reference,
    String? branch,
    String? bankAccountCode,
  }) async {
    final queryParams = <String, dynamic>{};
    if (branch != null && branch.isNotEmpty) queryParams['branch'] = branch;
    final response = await _apiClient.post(
      '/api/v1/bm/cashbook/treasury/bank-deposit',
      queryParameters: queryParams.isNotEmpty ? queryParams : null,
      data: {
        'date': date,
        'amount': amount,
        'reason': reason,
        if (officer != null && officer.isNotEmpty) 'officer': officer,
        if (reference != null && reference.trim().isNotEmpty) 'reference': reference.trim(),
        if (bankAccountCode != null && bankAccountCode.isNotEmpty) 'bank_account_code': bankAccountCode,
      },
    );
    return response.data as Map<String, dynamic>;
  }

  /// Post BM-authorized local physical field cash expense
  Future<Map<String, dynamic>> postCashExpense({
    required String date,
    required double amount,
    required String reason,
    String? officer,
    String? reference,
    String? branch,
    String? subAccountCode,
  }) async {
    final queryParams = <String, dynamic>{};
    if (branch != null && branch.isNotEmpty) queryParams['branch'] = branch;
    final response = await _apiClient.post(
      '/api/v1/bm/cashbook/treasury/cash-expense',
      queryParameters: queryParams.isNotEmpty ? queryParams : null,
      data: {
        'date': date,
        'amount': amount,
        'reason': reason,
        if (officer != null && officer.isNotEmpty) 'officer': officer,
        if (reference != null && reference.trim().isNotEmpty) 'reference': reference.trim(),
        if (subAccountCode != null && subAccountCode.isNotEmpty) 'sub_account_code': subAccountCode,
      },
    );
    return response.data as Map<String, dynamic>;
  }

  /// Record explicit bank funding received (HO Main, HO Asset, Branch Office, Other Area, Internal Fund)
  Future<Map<String, dynamic>> postBankFundingIn({
    required String date,
    required String sourceType,
    required double amount,
    required String reason,
    String? reference,
    String? branch,
    String? bankAccountCode,
  }) async {
    final queryParams = <String, dynamic>{};
    if (branch != null && branch.isNotEmpty) queryParams['branch'] = branch;
    final response = await _apiClient.post(
      '/api/v1/bm/cashbook/treasury/bank-funding-in',
      queryParameters: queryParams.isNotEmpty ? queryParams : null,
      data: {
        'date': date,
        'source_type': sourceType,
        'amount': amount,
        'reason': reason,
        if (reference != null && reference.trim().isNotEmpty) 'reference': reference.trim(),
        if (bankAccountCode != null && bankAccountCode.isNotEmpty) 'bank_account_code': bankAccountCode,
      },
    );
    return response.data as Map<String, dynamic>;
  }

  /// Submit manual branch-level bank withdrawal request requiring Area Manager approval
  Future<Map<String, dynamic>> submitBankWithdrawalRequest({
    required String date,
    required String category,
    required double amount,
    required String reason,
    String? beneficiary,
    String? reference,
    String? branch,
    String? subAccountCode,
    String? bankAccountCode,
  }) async {
    final queryParams = <String, dynamic>{};
    if (branch != null && branch.isNotEmpty) queryParams['branch'] = branch;
    final response = await _apiClient.post(
      '/api/v1/bm/cashbook/treasury/withdrawal-request',
      queryParameters: queryParams.isNotEmpty ? queryParams : null,
      data: {
        'date': date,
        'category': category,
        'amount': amount,
        'reason': reason,
        if (beneficiary != null && beneficiary.trim().isNotEmpty) 'beneficiary': beneficiary.trim(),
        if (reference != null && reference.trim().isNotEmpty) 'reference': reference.trim(),
        if (subAccountCode != null && subAccountCode.isNotEmpty) 'sub_account_code': subAccountCode,
        if (bankAccountCode != null && bankAccountCode.isNotEmpty) 'bank_account_code': bankAccountCode,
      },
    );
    return response.data as Map<String, dynamic>;
  }

  /// Approve pending CO local field cash expense request
  Future<Map<String, dynamic>> approveCoCashExpense({
    required String requestId,
    String? notes,
    String? branch,
  }) async {
    final queryParams = <String, dynamic>{};
    if (branch != null && branch.isNotEmpty) queryParams['branch'] = branch;
    final response = await _apiClient.post(
      '/api/v1/bm/cashbook/treasury/co-expenses/approve',
      queryParameters: queryParams.isNotEmpty ? queryParams : null,
      data: {
        'request_id': requestId,
        if (notes != null && notes.trim().isNotEmpty) 'notes': notes.trim(),
      },
    );
    return response.data as Map<String, dynamic>;
  }

  /// Reject pending CO local field cash expense request
  Future<Map<String, dynamic>> rejectCoCashExpense({
    required String requestId,
    required String notes,
    String? branch,
  }) async {
    final queryParams = <String, dynamic>{};
    if (branch != null && branch.isNotEmpty) queryParams['branch'] = branch;
    final response = await _apiClient.post(
      '/api/v1/bm/cashbook/treasury/co-expenses/reject',
      queryParameters: queryParams.isNotEmpty ? queryParams : null,
      data: {
        'request_id': requestId,
        'notes': notes.trim(),
      },
    );
    return response.data as Map<String, dynamic>;
  }

  /// Fetch individual Credit Officer Daily Cashbook Ledger
  Future<CoAggregationData> getCoAggregation({String? date, String? officer, String? branch}) async {
    final queryParams = <String, dynamic>{'force_rebuild': true};
    if (date != null && date.isNotEmpty) queryParams['date'] = date;
    if (officer != null && officer.isNotEmpty) queryParams['officer'] = officer;
    if (branch != null && branch.isNotEmpty) queryParams['branch'] = branch;

    final response = await _apiClient.get(
      '/api/v1/bm/cashbook/co-aggregation',
      queryParameters: queryParams,
    );
    return CoAggregationData.fromJson(response.data as Map<String, dynamic>);
  }

  /// Execute EOD Day Close to advance operational date
  Future<Map<String, dynamic>> executeEodClose(
    String date, {
    String? reasonTag,
    String? notes,
  }) async {
    final response = await _apiClient.post(
      '/api/v1/bm/cashbook/eod-close',
      data: {
        'date': date,
        if (reasonTag != null && reasonTag.isNotEmpty) 'reason_tag': reasonTag,
        if (notes != null && notes.isNotEmpty) 'notes': notes,
      },
    );
    return response.data as Map<String, dynamic>;
  }

  /// Fetch Monthly Ledger with columns A-AS and monthly KPIs
  Future<MonthlyLedgerData> getMonthlyLedger({required int month, required int year, String? branch}) async {
    final queryParams = <String, dynamic>{
      'month': month,
      'year': year,
    };
    if (branch != null && branch.isNotEmpty) queryParams['branch'] = branch;

    final response = await _apiClient.get(
      '/api/v1/bm/cashbook/monthly',
      queryParameters: queryParams,
    );
    return MonthlyLedgerData.fromJson(response.data as Map<String, dynamic>);
  }

  /// Approve pending reversal request
  Future<Map<String, dynamic>> approveReversal(String requestId) async {
    final response = await _apiClient.post(
      '/api/v1/bm/cashbook/reversals/approve',
      data: {'request_id': requestId},
    );
    return response.data as Map<String, dynamic>;
  }

  /// Reject pending reversal request
  Future<Map<String, dynamic>> rejectReversal(String requestId) async {
    final response = await _apiClient.post(
      '/api/v1/bm/cashbook/reversals/reject',
      data: {'request_id': requestId},
    );
    return response.data as Map<String, dynamic>;
  }

  /// Submit branch treasury reversal request
  Future<Map<String, dynamic>> flagTreasuryReversal(String transactionId, String reason) async {
    final response = await _apiClient.post(
      '/api/v1/bm/cashbook/reversals/flag-treasury',
      data: {
        'transaction_id': transactionId,
        'reason': reason,
      },
    );
    return response.data as Map<String, dynamic>;
  }

  /// Download Monthly Ledger as Excel (.xlsx) file bytes
  Future<List<int>> downloadMonthlyLedgerExcel(int month, int year, String? branch) async {
    final queryParams = <String, dynamic>{
      'month': month,
      'year': year,
    };
    if (branch != null && branch.isNotEmpty) queryParams['branch'] = branch;

    final response = await _apiClient.get(
      '/api/v1/bm/cashbook/monthly/export-excel',
      queryParameters: queryParams,
      options: Options(responseType: ResponseType.bytes),
    );
    return List<int>.from(response.data as List);
  }
}
