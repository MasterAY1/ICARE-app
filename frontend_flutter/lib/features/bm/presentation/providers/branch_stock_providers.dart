import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../../core/auth/auth_controller.dart';
import '../../data/datasources/branch_stock_api_service.dart';
import '../../data/models/branch_stock_models.dart';

final bsSelectedBranchProvider = StateProvider<String?>((ref) => null);
final bsShowHoConsolidatedStockProvider = StateProvider<bool>((ref) => false);
final bsShowConsolidatedReportProvider = StateProvider<bool>((ref) => true);
final bsCategoryFilterProvider = StateProvider<String>((ref) => 'ALL');
final bsStockStatusFilterProvider = StateProvider<String>((ref) => 'ALL');
final bsSearchProvider = StateProvider<String>((ref) => '');

final bsDispatchDirectionFilterProvider = StateProvider<String>((ref) => 'ALL');
final bsDispatchStatusFilterProvider = StateProvider<String>((ref) => 'ALL');
final bsRequisitionStatusFilterProvider = StateProvider<String>((ref) => 'ALL');
final bsAdjustmentStatusFilterProvider = StateProvider<String>((ref) => 'ALL');

final bsReportYearProvider = StateProvider<int>((ref) => DateTime.now().year);
final bsReportMonthProvider = StateProvider<int>((ref) => DateTime.now().month);

final bsMovementTypeFilterProvider = StateProvider<String>((ref) => 'ALL');
final bsMovementSaleTypeFilterProvider = StateProvider<String>((ref) => 'ALL');
final bsMovementSearchProvider = StateProvider<String>((ref) => '');

final branchStockOverviewProvider = FutureProvider<BranchStockOverviewModel>((ref) async {
  ref.watch(authSessionScopeProvider);
  final api = ref.watch(branchStockApiServiceProvider);
  return api.getOverview(
    branchId: ref.watch(bsSelectedBranchProvider),
    category: ref.watch(bsCategoryFilterProvider),
    search: ref.watch(bsSearchProvider),
    stockFilter: ref.watch(bsStockStatusFilterProvider),
  );
});

final branchStockDispatchesProvider = FutureProvider<List<StockDispatchModel>>((ref) async {
  ref.watch(authSessionScopeProvider);
  final api = ref.watch(branchStockApiServiceProvider);
  return api.listDispatches(
    branchId: ref.watch(bsSelectedBranchProvider),
    direction: ref.watch(bsDispatchDirectionFilterProvider),
    statusFilter: ref.watch(bsDispatchStatusFilterProvider),
  );
});

final branchStockRequisitionsProvider = FutureProvider<List<StockRequisitionModel>>((ref) async {
  ref.watch(authSessionScopeProvider);
  final api = ref.watch(branchStockApiServiceProvider);
  return api.listRequisitions(
    branchId: ref.watch(bsSelectedBranchProvider),
    statusFilter: ref.watch(bsRequisitionStatusFilterProvider),
  );
});

final branchStockAdjustmentsProvider = FutureProvider<List<StockAdjustmentRequestModel>>((ref) async {
  ref.watch(authSessionScopeProvider);
  final api = ref.watch(branchStockApiServiceProvider);
  return api.listAdjustments(
    branchId: ref.watch(bsSelectedBranchProvider),
    statusFilter: ref.watch(bsAdjustmentStatusFilterProvider),
  );
});

final branchMonthlyStockReportProvider = FutureProvider<MonthlyStockReportModel>((ref) async {
  ref.watch(authSessionScopeProvider);
  final api = ref.watch(branchStockApiServiceProvider);
  return api.getMonthlyReport(
    branchId: ref.watch(bsSelectedBranchProvider),
    year: ref.watch(bsReportYearProvider),
    month: ref.watch(bsReportMonthProvider),
  );
});

final branchStockMovementsProvider = FutureProvider<List<StockMovementModel>>((ref) async {
  ref.watch(authSessionScopeProvider);
  final api = ref.watch(branchStockApiServiceProvider);
  return api.listMovements(
    branchId: ref.watch(bsSelectedBranchProvider),
    movementType: ref.watch(bsMovementTypeFilterProvider),
    saleType: ref.watch(bsMovementSaleTypeFilterProvider),
    search: ref.watch(bsMovementSearchProvider),
  );
});

final consolidatedStockOverviewProvider =
    FutureProvider<ConsolidatedStockOverviewModel>((ref) async {
  ref.watch(authSessionScopeProvider);
  final api = ref.watch(branchStockApiServiceProvider);
  return api.getConsolidatedOverview(
    category: ref.watch(bsCategoryFilterProvider),
    search: ref.watch(bsSearchProvider),
  );
});

final institutionMonthlyStockSummaryProvider =
    FutureProvider<InstitutionMonthlyStockSummaryModel>((ref) async {
  ref.watch(authSessionScopeProvider);
  final api = ref.watch(branchStockApiServiceProvider);
  return api.getInstitutionMonthlySummary(
    year: ref.watch(bsReportYearProvider),
    month: ref.watch(bsReportMonthProvider),
  );
});

void invalidateBranchStockProviders(WidgetRef ref) {
  ref.invalidate(branchStockOverviewProvider);
  ref.invalidate(branchStockDispatchesProvider);
  ref.invalidate(branchStockRequisitionsProvider);
  ref.invalidate(branchStockAdjustmentsProvider);
  ref.invalidate(branchMonthlyStockReportProvider);
  ref.invalidate(branchStockMovementsProvider);
  ref.invalidate(consolidatedStockOverviewProvider);
  ref.invalidate(institutionMonthlyStockSummaryProvider);
}
