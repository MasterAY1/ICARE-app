import 'dart:typed_data';
import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../../core/network/api_client.dart';
import '../models/report_models.dart';

final reportsApiServiceProvider = Provider<ReportsApiService>((ref) {
  final apiClient = ref.watch(apiClientProvider);
  return ReportsApiService(apiClient);
});

class ReportsApiService {
  final ApiClient _apiClient;

  ReportsApiService(this._apiClient);

  List<int> _extractBytes(dynamic data) {
    if (data is Uint8List) return data;
    if (data is List<int>) return Uint8List.fromList(data);
    return Uint8List.fromList((data as List).cast<int>());
  }

  /// 1. Dynamic metadata (branches, products, officers) scoped to role
  Future<ReportsMeta> getReportsMeta() async {
    final response = await _apiClient.get('/api/v1/reports/meta');
    return ReportsMeta.fromJson(response.data as Map<String, dynamic>);
  }

  /// 2. General Ledger Trial Balance
  Future<TrialBalanceData> getTrialBalance({
    String? branchName,
    String? asOfDate,
    String? startDate,
    String? endDate,
  }) async {
    final params = <String, dynamic>{};
    if (branchName != null &&
        branchName.isNotEmpty &&
        !branchName.startsWith('All')) {
      params['branch_name'] = branchName;
    }
    if (asOfDate != null && asOfDate.isNotEmpty)
      params['as_of_date'] = asOfDate;
    if (startDate != null && startDate.isNotEmpty)
      params['start_date'] = startDate;
    if (endDate != null && endDate.isNotEmpty) params['end_date'] = endDate;

    final response = await _apiClient.get(
      '/api/v1/reports/trial-balance',
      queryParameters: params.isNotEmpty ? params : null,
    );
    return TrialBalanceData.fromJson(response.data as Map<String, dynamic>);
  }

  /// 3. Savings Portfolio & Savers Breakdown
  Future<SavingsSummaryData> getSavingsSummary({
    String? branchName,
    String? productName,
    String? officerName,
    String? asOfDate,
    String? startDate,
    String? endDate,
  }) async {
    final params = <String, dynamic>{};
    if (branchName != null &&
        branchName.isNotEmpty &&
        !branchName.startsWith('All')) {
      params['branch_name'] = branchName;
    }
    if (productName != null &&
        productName.isNotEmpty &&
        !productName.startsWith('All')) {
      params['product_name'] = productName;
    }
    if (officerName != null &&
        officerName.isNotEmpty &&
        !officerName.startsWith('All')) {
      params['officer_name'] = officerName;
    }
    if (asOfDate != null && asOfDate.isNotEmpty)
      params['as_of_date'] = asOfDate;
    if (startDate != null && startDate.isNotEmpty)
      params['start_date'] = startDate;
    if (endDate != null && endDate.isNotEmpty) params['end_date'] = endDate;

    final response = await _apiClient.get(
      '/api/v1/reports/savings-summary',
      queryParameters: params.isNotEmpty ? params : null,
    );
    return SavingsSummaryData.fromJson(response.data as Map<String, dynamic>);
  }

  /// 4. Repayments & Collections Performance
  Future<RepaymentSummaryData> getRepaymentSummary({
    String? branchName,
    String? productName,
    String? officerName,
    String? startDate,
    String? endDate,
  }) async {
    final params = <String, dynamic>{};
    if (branchName != null &&
        branchName.isNotEmpty &&
        !branchName.startsWith('All')) {
      params['branch_name'] = branchName;
    }
    if (productName != null &&
        productName.isNotEmpty &&
        !productName.startsWith('All')) {
      params['product_name'] = productName;
    }
    if (officerName != null &&
        officerName.isNotEmpty &&
        !officerName.startsWith('All')) {
      params['officer_name'] = officerName;
    }
    if (startDate != null && startDate.isNotEmpty)
      params['start_date'] = startDate;
    if (endDate != null && endDate.isNotEmpty) params['end_date'] = endDate;

    final response = await _apiClient.get(
      '/api/v1/reports/repayment-summary',
      queryParameters: params.isNotEmpty ? params : null,
    );
    return RepaymentSummaryData.fromJson(response.data as Map<String, dynamic>);
  }

  /// 5. Portfolio Health, Officer Performance & Risk Rating
  Future<PortfolioPerformanceData> getPortfolioPerformance({
    String? branchName,
    String? productName,
    String? officerName,
    String? inspectOfficer,
  }) async {
    final params = <String, dynamic>{};
    if (branchName != null &&
        branchName.isNotEmpty &&
        !branchName.startsWith('All')) {
      params['branch_name'] = branchName;
    }
    if (productName != null &&
        productName.isNotEmpty &&
        !productName.startsWith('All')) {
      params['product_name'] = productName;
    }
    if (officerName != null &&
        officerName.isNotEmpty &&
        !officerName.startsWith('All')) {
      params['officer_name'] = officerName;
    }
    if (inspectOfficer != null &&
        inspectOfficer.isNotEmpty &&
        !inspectOfficer.startsWith('All')) {
      params['inspect_officer'] = inspectOfficer;
    }

    final response = await _apiClient.get(
      '/api/v1/reports/portfolio-performance',
      queryParameters: params.isNotEmpty ? params : null,
    );
    return PortfolioPerformanceData.fromJson(
        response.data as Map<String, dynamic>);
  }

  /// 6. Area Manager Branch Comparison (AM Exclusive / Admin Signed Scope)
  Future<AreaComparisonData> getAreaComparison({
    String? productName,
    String? asOfDate,
    String? startDate,
    String? endDate,
    int? year,
    int? month,
  }) async {
    final params = <String, dynamic>{
      if (year != null) 'year': year,
      if (month != null) 'month': month,
    };
    if (productName != null &&
        productName.isNotEmpty &&
        !productName.startsWith('All')) {
      params['product_name'] = productName;
    }
    if (asOfDate != null && asOfDate.isNotEmpty)
      params['as_of_date'] = asOfDate;
    if (startDate != null && startDate.isNotEmpty)
      params['start_date'] = startDate;
    if (endDate != null && endDate.isNotEmpty) params['end_date'] = endDate;

    final response = await _apiClient.get(
      '/api/v1/reports/area-comparison',
      queryParameters: params.isNotEmpty ? params : null,
    );
    return AreaComparisonData.fromJson(response.data as Map<String, dynamic>);
  }

  /// 7. Download Consolidated Excel
  Future<List<int>> downloadExcel({
    String? branchName,
    String? productName,
    String? officerName,
    String? asOfDate,
    String? startDate,
    String? endDate,
    int? year,
    int? month,
  }) async {
    final params = <String, dynamic>{
      if (year != null) 'year': year,
      if (month != null) 'month': month,
    };
    if (branchName != null &&
        branchName.isNotEmpty &&
        !branchName.startsWith('All')) {
      params['branch_name'] = branchName;
    }
    if (productName != null &&
        productName.isNotEmpty &&
        !productName.startsWith('All')) {
      params['product_name'] = productName;
    }
    if (officerName != null &&
        officerName.isNotEmpty &&
        !officerName.startsWith('All')) {
      params['officer_name'] = officerName;
    }
    if (asOfDate != null && asOfDate.isNotEmpty)
      params['as_of_date'] = asOfDate;
    if (startDate != null && startDate.isNotEmpty)
      params['start_date'] = startDate;
    if (endDate != null && endDate.isNotEmpty) params['end_date'] = endDate;

    final response = await _apiClient.get(
      '/api/v1/reports/export/excel',
      queryParameters: params.isNotEmpty ? params : null,
      options: Options(responseType: ResponseType.bytes),
    );
    return _extractBytes(response.data);
  }

  /// 8. Download Individual CSV
  Future<List<int>> downloadCsv({
    required String reportType,
    String? branchName,
    String? productName,
    String? officerName,
    String? asOfDate,
    String? startDate,
    String? endDate,
    int? year,
    int? month,
  }) async {
    final params = <String, dynamic>{
      'report_type': reportType,
      if (year != null) 'year': year,
      if (month != null) 'month': month,
    };
    if (branchName != null &&
        branchName.isNotEmpty &&
        !branchName.startsWith('All')) {
      params['branch_name'] = branchName;
    }
    if (productName != null &&
        productName.isNotEmpty &&
        !productName.startsWith('All')) {
      params['product_name'] = productName;
    }
    if (officerName != null &&
        officerName.isNotEmpty &&
        !officerName.startsWith('All')) {
      params['officer_name'] = officerName;
    }
    if (asOfDate != null && asOfDate.isNotEmpty)
      params['as_of_date'] = asOfDate;
    if (startDate != null && startDate.isNotEmpty)
      params['start_date'] = startDate;
    if (endDate != null && endDate.isNotEmpty) params['end_date'] = endDate;

    final response = await _apiClient.get(
      '/api/v1/reports/export/csv',
      queryParameters: params,
      options: Options(responseType: ResponseType.bytes),
    );
    return _extractBytes(response.data);
  }

  /// 9. Get Monthly Parity Matrix
  Future<MonthlyParityData> getMonthlyParity({
    String? branchName,
    int? year,
    int? month,
    String? officerName,
    String? productName,
  }) async {
    final params = <String, dynamic>{
      if (year != null) 'year': year,
      if (month != null) 'month': month,
    };
    if (branchName != null &&
        branchName.isNotEmpty &&
        !branchName.startsWith('All')) {
      params['branch_name'] = branchName;
    }
    if (officerName != null &&
        officerName.isNotEmpty &&
        !officerName.startsWith('All')) {
      params['officer_name'] = officerName;
    }
    if (productName != null &&
        productName.isNotEmpty &&
        !productName.startsWith('All')) {
      params['product_name'] = productName;
    }

    final response = await _apiClient.get(
      '/api/v1/reports/monthly-parity',
      queryParameters: params.isNotEmpty ? params : null,
    );
    return MonthlyParityData.fromJson(response.data as Map<String, dynamic>);
  }

  /// 10. Get Official Executive Statements (Trial Balance & Receipts/Payments)
  Future<MonthlyExecutiveStatementsData> getOfficialStatements({
    String? branchName,
    int? year,
    int? month,
    String? officerName,
    String? productName,
  }) async {
    final params = <String, dynamic>{
      if (year != null) 'year': year,
      if (month != null) 'month': month,
    };
    if (branchName != null &&
        branchName.isNotEmpty &&
        !branchName.startsWith('All')) {
      params['branch_name'] = branchName;
    }
    if (officerName != null &&
        officerName.isNotEmpty &&
        !officerName.startsWith('All')) {
      params['officer_name'] = officerName;
    }
    if (productName != null &&
        productName.isNotEmpty &&
        !productName.startsWith('All')) {
      params['product_name'] = productName;
    }

    final response = await _apiClient.get(
      '/api/v1/reports/official-statements',
      queryParameters: params.isNotEmpty ? params : null,
    );
    return MonthlyExecutiveStatementsData.fromJson(
        response.data as Map<String, dynamic>);
  }

  /// 11. Download Executive Monthly Excel Workbook
  Future<List<int>> downloadMonthlyParityExcel({
    String? branchName,
    int? year,
    int? month,
    String? officerName,
    String? productName,
  }) async {
    final params = <String, dynamic>{
      if (year != null) 'year': year,
      if (month != null) 'month': month,
    };
    if (branchName != null &&
        branchName.isNotEmpty &&
        !branchName.startsWith('All')) {
      params['branch_name'] = branchName;
    }
    if (officerName != null &&
        officerName.isNotEmpty &&
        !officerName.startsWith('All')) {
      params['officer_name'] = officerName;
    }
    if (productName != null &&
        productName.isNotEmpty &&
        !productName.startsWith('All')) {
      params['product_name'] = productName;
    }

    final response = await _apiClient.get(
      '/api/v1/reports/export/monthly-parity-excel',
      queryParameters: params.isNotEmpty ? params : null,
      options: Options(responseType: ResponseType.bytes),
    );
    return _extractBytes(response.data);
  }

  /// 12. Download CO Monthly Summary CSV
  Future<List<int>> downloadMonthlyParityCsv({
    String? branchName,
    int? year,
    int? month,
    String? officerName,
    String? productName,
  }) async {
    final params = <String, dynamic>{
      if (year != null) 'year': year,
      if (month != null) 'month': month,
    };
    if (branchName != null &&
        branchName.isNotEmpty &&
        !branchName.startsWith('All')) {
      params['branch_name'] = branchName;
    }
    if (officerName != null &&
        officerName.isNotEmpty &&
        !officerName.startsWith('All')) {
      params['officer_name'] = officerName;
    }
    if (productName != null &&
        productName.isNotEmpty &&
        !productName.startsWith('All')) {
      params['product_name'] = productName;
    }

    final response = await _apiClient.get(
      '/api/v1/reports/export/monthly-parity-csv',
      queryParameters: params.isNotEmpty ? params : null,
      options: Options(responseType: ResponseType.bytes),
    );
    return _extractBytes(response.data);
  }

  /// 12b. Download Executive Monthly Financial Statement PDF (Paper Grade)
  Future<List<int>> downloadMonthlyParityPdf({
    String? branchName,
    int? year,
    int? month,
    String? officerName,
    String? productName,
  }) async {
    final params = <String, dynamic>{
      if (year != null) 'year': year,
      if (month != null) 'month': month,
    };
    if (branchName != null &&
        branchName.isNotEmpty &&
        !branchName.startsWith('All')) {
      params['branch_name'] = branchName;
    }
    if (officerName != null &&
        officerName.isNotEmpty &&
        !officerName.startsWith('All')) {
      params['officer_name'] = officerName;
    }
    if (productName != null &&
        productName.isNotEmpty &&
        !productName.startsWith('All')) {
      params['product_name'] = productName;
    }

    final response = await _apiClient.get(
      '/api/v1/reports/export/monthly-parity-pdf',
      queryParameters: params.isNotEmpty ? params : null,
      options: Options(responseType: ResponseType.bytes),
    );
    return _extractBytes(response.data);
  }

  /// 13. Get Monthly Reconciliation Data
  Future<MonthlyReconciliationData> getMonthlyReconciliation({
    String? branchName,
    int? year,
    int? month,
  }) async {
    final params = <String, dynamic>{
      if (year != null) 'year': year,
      if (month != null) 'month': month,
    };
    if (branchName != null &&
        branchName.isNotEmpty &&
        !branchName.startsWith('All')) {
      params['branch_name'] = branchName;
    }

    final response = await _apiClient.get(
      '/api/v1/reports/monthly-reconciliation',
      queryParameters: params.isNotEmpty ? params : null,
    );
    final body = response.data as Map<String, dynamic>;
    final data = (body['data'] ?? {}) as Map<String, dynamic>;
    return MonthlyReconciliationData.fromJson(data);
  }

  /// 14. Save Monthly Reconciliation Data
  Future<Map<String, dynamic>> saveMonthlyReconciliation({
    String? branchName,
    String? branchId,
    int? year,
    int? month,
    required MonthlyReconciliationData data,
  }) async {
    final payload = <String, dynamic>{
      if (year != null) 'year': year,
      if (month != null) 'month': month,
      'data': data.toJson(),
    };
    if (branchId != null && branchId.isNotEmpty) {
      payload['branch_id'] = branchId;
    }
    if (branchName != null &&
        branchName.isNotEmpty &&
        !branchName.startsWith('All')) {
      payload['branch_name'] = branchName;
    }

    final response = await _apiClient.post(
      '/api/v1/reports/monthly-reconciliation',
      data: payload,
    );
    return response.data as Map<String, dynamic>;
  }

  /// 14b. Save Commercial Bank Statement Only (BM Decision 1A)
  Future<Map<String, dynamic>> saveMonthlyBankStatement({
    String? branchName,
    String? branchId,
    int? year,
    int? month,
    required List<BankStatementItem> banks,
    String? statementReference,
    String? reconciliationNotes,
  }) async {
    final payload = <String, dynamic>{
      if (year != null) 'year': year,
      if (month != null) 'month': month,
      'data': {
        'banks': banks.map((b) => b.toJson()).toList(),
        if (statementReference != null)
          'statement_reference': statementReference,
        if (reconciliationNotes != null)
          'reconciliation_notes': reconciliationNotes,
      },
    };
    if (branchId != null && branchId.isNotEmpty) {
      payload['branch_id'] = branchId;
    }
    if (branchName != null &&
        branchName.isNotEmpty &&
        !branchName.startsWith('All')) {
      payload['branch_name'] = branchName;
    }

    final response = await _apiClient.post(
      '/api/v1/reports/monthly-reconciliation',
      data: payload,
    );
    return response.data as Map<String, dynamic>;
  }

  /// 15. Retrieve Annex-1 Sundry Accounts & OpEx Analysis
  Future<Annex1ReportData> getAnnex1Report({
    String? branchName,
    int? year,
    int? month,
  }) async {
    final params = <String, dynamic>{
      if (year != null) 'year': year,
      if (month != null) 'month': month,
    };
    if (branchName != null &&
        branchName.isNotEmpty &&
        !branchName.startsWith('All')) {
      params['branch_name'] = branchName;
    }

    final response = await _apiClient.get(
      '/api/v1/reports/annex-1',
      queryParameters: params.isNotEmpty ? params : null,
    );
    return Annex1ReportData.fromJson(response.data as Map<String, dynamic>);
  }

  // ===========================================================================
  // MONTHLY REPORT THREE-TIER WORKFLOW ENDPOINTS (BM -> AM -> ADMIN)
  // ===========================================================================

  /// 16. Get current monthly workflow submission status for a branch
  Future<MonthlyWorkflowStatusModel> getMonthlyWorkflowStatus({
    String? branchName,
    int? year,
    int? month,
  }) async {
    final params = <String, dynamic>{
      if (year != null) 'year': year,
      if (month != null) 'month': month,
    };
    if (branchName != null &&
        branchName.isNotEmpty &&
        !branchName.startsWith('All')) {
      params['branch_name'] = branchName;
    }

    final response = await _apiClient.get(
      '/api/v1/reports/monthly-workflow/status',
      queryParameters: params.isNotEmpty ? params : null,
    );
    return MonthlyWorkflowStatusModel.fromJson(
        response.data as Map<String, dynamic>);
  }

  /// 17. Tier 1: Branch Manager verifies and submits monthly report to Area Manager
  Future<Map<String, dynamic>> submitMonthlyWorkflow({
    String? branchName,
    int year = 2026,
    int month = 9,
    String? notes,
  }) async {
    final payload = <String, dynamic>{
      'year': year,
      'month': month,
      if (notes != null) 'notes': notes,
    };
    if (branchName != null &&
        branchName.isNotEmpty &&
        !branchName.startsWith('All')) {
      payload['branch_name'] = branchName;
    }

    final response = await _apiClient.post(
      '/api/v1/reports/monthly-workflow/submit',
      data: payload,
    );
    return response.data as Map<String, dynamic>;
  }

  /// 18. Tier 2: Area Manager endorses and signs off on branch monthly report
  Future<Map<String, dynamic>> endorseMonthlyWorkflow({
    String? branchName,
    int year = 2026,
    int month = 9,
    String? notes,
  }) async {
    final payload = <String, dynamic>{
      'year': year,
      'month': month,
      if (notes != null) 'notes': notes,
    };
    if (branchName != null &&
        branchName.isNotEmpty &&
        !branchName.startsWith('All')) {
      payload['branch_name'] = branchName;
    }

    final response = await _apiClient.post(
      '/api/v1/reports/monthly-workflow/endorse',
      data: payload,
    );
    return response.data as Map<String, dynamic>;
  }

  /// 19. Tier 2: Area Manager returns branch report for correction with query notes
  Future<Map<String, dynamic>> returnMonthlyWorkflow({
    String? branchName,
    int year = 2026,
    int month = 9,
    required String queryNotes,
  }) async {
    final payload = <String, dynamic>{
      'year': year,
      'month': month,
      'query_notes': queryNotes,
    };
    if (branchName != null &&
        branchName.isNotEmpty &&
        !branchName.startsWith('All')) {
      payload['branch_name'] = branchName;
    }

    final response = await _apiClient.post(
      '/api/v1/reports/monthly-workflow/return',
      data: payload,
    );
    return response.data as Map<String, dynamic>;
  }

  /// 20. Tier 2: Area Manager seals regional package once all supervised branches are endorsed
  Future<Map<String, dynamic>> sealAreaMonthlyWorkflow({
    String areaName = 'Area 1',
    int year = 2026,
    int month = 9,
    String? notes,
  }) async {
    final payload = <String, dynamic>{
      'area_name': areaName,
      'year': year,
      'month': month,
      if (notes != null) 'notes': notes,
    };

    final response = await _apiClient.post(
      '/api/v1/reports/monthly-workflow/seal-area',
      data: payload,
    );
    return response.data as Map<String, dynamic>;
  }

  /// 21. Tier 3: Executive Admin locks and permanently archives monthly reports
  Future<Map<String, dynamic>> lockMonthlyWorkflow({
    String? branchName,
    int year = 2026,
    int month = 9,
    String? notes,
  }) async {
    final payload = <String, dynamic>{
      'year': year,
      'month': month,
      if (notes != null) 'notes': notes,
    };
    if (branchName != null &&
        branchName.isNotEmpty &&
        !branchName.startsWith('All')) {
      payload['branch_name'] = branchName;
    }

    final response = await _apiClient.post(
      '/api/v1/reports/monthly-workflow/lock',
      data: payload,
    );
    return response.data as Map<String, dynamic>;
  }

  /// 22. Area Manager Approvals Hub: List supervised branches monthly submission statuses
  Future<List<MonthlyWorkflowPendingBranchModel>>
      getPendingAmMonthlySubmissions({
    int? year,
    int? month,
  }) async {
    final params = <String, dynamic>{
      if (year != null) 'year': year,
      if (month != null) 'month': month,
    };

    final response = await _apiClient.get(
      '/api/v1/reports/monthly-workflow/pending-am',
      queryParameters: params.isNotEmpty ? params : null,
    );
    final list = response.data as List<dynamic>? ?? [];
    return list
        .map((e) => MonthlyWorkflowPendingBranchModel.fromJson(
            e as Map<String, dynamic>))
        .toList();
  }

  /// 23. Executive Admin Reports Queue: List ONLY AM-signed & reviewed branch reports
  Future<List<MonthlyWorkflowPendingBranchModel>>
      getAdminSignedMonthlySubmissions({
    int? year,
    int? month,
  }) async {
    final params = <String, dynamic>{
      if (year != null) 'year': year,
      if (month != null) 'month': month,
    };

    final response = await _apiClient.get(
      '/api/v1/reports/monthly-workflow/admin-signed',
      queryParameters: params.isNotEmpty ? params : null,
    );
    final list = response.data as List<dynamic>? ?? [];
    return list
        .map((e) => MonthlyWorkflowPendingBranchModel.fromJson(
            e as Map<String, dynamic>))
        .toList();
  }

  /// Download Printable Landscape Monthly Master Cashbook PDF
  Future<List<int>> downloadMonthlyCashbookPdf({
    String? branchName,
    required int year,
    required int month,
  }) async {
    final params = <String, dynamic>{'year': year, 'month': month};
    if (branchName != null && branchName.isNotEmpty && !branchName.startsWith('All')) {
      params['branch_name'] = branchName;
    }
    final response = await _apiClient.get(
      '/api/v1/reports/export/monthly-cashbook-pdf',
      queryParameters: params,
      options: Options(responseType: ResponseType.bytes),
    );
    return _extractBytes(response.data);
  }

  /// Download Monthly Master Cashbook Excel (.xlsx)
  Future<List<int>> downloadMonthlyCashbookExcel({
    String? branchName,
    required int year,
    required int month,
  }) async {
    final params = <String, dynamic>{'year': year, 'month': month};
    if (branchName != null && branchName.isNotEmpty && !branchName.startsWith('All')) {
      params['branch_name'] = branchName;
    }
    final response = await _apiClient.get(
      '/api/v1/reports/export/monthly-cashbook-excel',
      queryParameters: params,
      options: Options(responseType: ResponseType.bytes),
    );
    return _extractBytes(response.data);
  }

  /// Post real Bank Interest or Bank Charges journal entry directly from Bank Reconciliation
  Future<Map<String, dynamic>> postBankReconciliationItem({
    String? branchName,
    String? branchId,
    required String date,
    required String entryType, // BANK_INTEREST | BANK_CHARGES
    required double amount,
    required String idempotencyKey,
    String? bankAccountCode,
    required String reason,
    String? reference,
  }) async {
    final response = await _apiClient.post(
      '/api/v1/reports/bank-reconciliation/post-bank-item',
      data: {
        if (branchName != null && branchName.isNotEmpty) 'branch_name': branchName,
        if (branchId != null && branchId.isNotEmpty) 'branch_id': branchId,
        'date': date,
        'entry_type': entryType,
        'amount': amount,
        'idempotency_key': idempotencyKey,
        if (bankAccountCode != null && bankAccountCode.isNotEmpty) 'bank_account_code': bankAccountCode,
        'reason': reason,
        if (reference != null && reference.trim().isNotEmpty) 'reference': reference.trim(),
      },
      options: Options(headers: {'X-Idempotency-Key': idempotencyKey}),
    );
    return response.data as Map<String, dynamic>;
  }

  /// Query Fiscal Year-End Close status for a branch
  Future<Map<String, dynamic>> getFiscalYearCloseStatus({
    String? branchName,
    String? branchId,
    required int fiscalYear,
  }) async {
    final params = <String, dynamic>{'fiscal_year': fiscalYear};
    if (branchName != null && branchName.isNotEmpty && !branchName.startsWith('All')) {
      params['branch_name'] = branchName;
    }
    if (branchId != null && branchId.isNotEmpty) params['branch_id'] = branchId;
    final response = await _apiClient.get('/api/v1/reports/fiscal-year-close/status', queryParameters: params);
    return response.data as Map<String, dynamic>;
  }

  /// Admin / Super Admin only: Execute Fiscal Year-End Close into Retained Earnings
  Future<Map<String, dynamic>> executeFiscalYearClose({
    String? branchName,
    String? branchId,
    required int fiscalYear,
    String? notes,
  }) async {
    final response = await _apiClient.post(
      '/api/v1/reports/fiscal-year-close',
      data: {
        if (branchName != null && branchName.isNotEmpty && !branchName.startsWith('All')) 'branch_name': branchName,
        if (branchId != null && branchId.isNotEmpty) 'branch_id': branchId,
        'fiscal_year': fiscalYear,
        if (notes != null && notes.trim().isNotEmpty) 'notes': notes.trim(),
      },
    );
    return response.data as Map<String, dynamic>;
  }
}
