class StockBranchOptionModel {
  final String branchId;
  final String name;
  final String code;

  const StockBranchOptionModel({
    required this.branchId,
    required this.name,
    this.code = '',
  });

  factory StockBranchOptionModel.fromJson(Map<String, dynamic> j) => StockBranchOptionModel(
        branchId: j['branch_id']?.toString() ?? '',
        name: j['name']?.toString() ?? 'Branch',
        code: j['code']?.toString() ?? '',
      );
}

class StockPermissionsModel {
  final bool canBranchWrite;
  final bool canHoApprove;
  final bool canSeeCost;
  final bool isReadOnly;

  const StockPermissionsModel({
    this.canBranchWrite = false,
    this.canHoApprove = false,
    this.canSeeCost = false,
    this.isReadOnly = true,
  });

  factory StockPermissionsModel.fromJson(Map<String, dynamic> j) => StockPermissionsModel(
        canBranchWrite: j['can_branch_write'] == true,
        canHoApprove: j['can_ho_approve'] == true,
        canSeeCost: j['can_see_cost'] == true,
        isReadOnly: j['is_read_only'] != false,
      );
}

class BranchStockSummaryModel {
  final int totalCatalogSkus;
  final int stockedSkus;
  final int lowStockSkus;
  final int outOfStockSkus;
  final int totalUnitsOnHand;
  final int totalUnitsReserved;
  final int totalUnitsPendingTransfer;
  final int totalUnitsInTransitOut;
  final int totalUnitsAvailable;
  final int incomingInTransitUnits;
  final double totalInventoryCashValue;
  final double totalInventoryEasyBuy60dValue;
  final double totalInventoryEasyBuy120dValue;
  final double? totalInventoryCostValue;

  const BranchStockSummaryModel({
    this.totalCatalogSkus = 0,
    this.stockedSkus = 0,
    this.lowStockSkus = 0,
    this.outOfStockSkus = 0,
    this.totalUnitsOnHand = 0,
    this.totalUnitsReserved = 0,
    this.totalUnitsPendingTransfer = 0,
    this.totalUnitsInTransitOut = 0,
    this.totalUnitsAvailable = 0,
    this.incomingInTransitUnits = 0,
    this.totalInventoryCashValue = 0,
    this.totalInventoryEasyBuy60dValue = 0,
    this.totalInventoryEasyBuy120dValue = 0,
    this.totalInventoryCostValue,
  });

  factory BranchStockSummaryModel.fromJson(Map<String, dynamic> j) => BranchStockSummaryModel(
        totalCatalogSkus: (j['total_catalog_skus'] as num?)?.toInt() ?? 0,
        stockedSkus: (j['stocked_skus'] as num?)?.toInt() ?? 0,
        lowStockSkus: (j['low_stock_skus'] as num?)?.toInt() ?? 0,
        outOfStockSkus: (j['out_of_stock_skus'] as num?)?.toInt() ?? 0,
        totalUnitsOnHand: (j['total_units_on_hand'] as num?)?.toInt() ?? 0,
        totalUnitsReserved: (j['total_units_reserved'] as num?)?.toInt() ?? 0,
        totalUnitsPendingTransfer: (j['total_units_pending_transfer'] as num?)?.toInt() ?? 0,
        totalUnitsInTransitOut: (j['total_units_in_transit_out'] as num?)?.toInt() ?? 0,
        totalUnitsAvailable: (j['total_units_available'] as num?)?.toInt() ?? 0,
        incomingInTransitUnits: (j['incoming_in_transit_units'] as num?)?.toInt() ?? 0,
        totalInventoryCashValue: (j['total_inventory_cash_value'] as num?)?.toDouble() ?? 0.0,
        totalInventoryEasyBuy60dValue: (j['total_inventory_easy_buy_60d_value'] as num?)?.toDouble() ?? 0.0,
        totalInventoryEasyBuy120dValue: (j['total_inventory_easy_buy_120d_value'] as num?)?.toDouble() ?? 0.0,
        totalInventoryCostValue: (j['total_inventory_cost_value'] as num?)?.toDouble(),
      );
}

class BranchStockPendingCountsModel {
  final int incomingDispatches;
  final int pendingTransfersOut;
  final int openRequisitions;
  final int pendingAdjustments;

  const BranchStockPendingCountsModel({
    this.incomingDispatches = 0,
    this.pendingTransfersOut = 0,
    this.openRequisitions = 0,
    this.pendingAdjustments = 0,
  });

  factory BranchStockPendingCountsModel.fromJson(Map<String, dynamic> j) =>
      BranchStockPendingCountsModel(
        incomingDispatches: (j['incoming_dispatches'] as num?)?.toInt() ?? 0,
        pendingTransfersOut: (j['pending_transfers_out'] as num?)?.toInt() ?? 0,
        openRequisitions: (j['open_requisitions'] as num?)?.toInt() ?? 0,
        pendingAdjustments: (j['pending_adjustments'] as num?)?.toInt() ?? 0,
      );
}

class BranchStockItemModel {
  final String itemId;
  final String skuCode;
  final String category;
  final String itemName;
  final String? branchItemAlias;
  final double cashAndCarryPrice;
  final double easyBuy60dPrice;
  final double easyBuy120dPrice;
  final double? unitCostPrice;
  final int quantityOnHand;
  final int quantityReserved;
  final int quantityPendingTransfer;
  final int quantityInTransitOut;
  final int reorderLevel;
  final int quantityAvailable;
  final bool isLowStock;
  final bool inStock;

  const BranchStockItemModel({
    required this.itemId,
    required this.skuCode,
    required this.category,
    required this.itemName,
    this.branchItemAlias,
    this.cashAndCarryPrice = 0,
    this.easyBuy60dPrice = 0,
    this.easyBuy120dPrice = 0,
    this.unitCostPrice,
    this.quantityOnHand = 0,
    this.quantityReserved = 0,
    this.quantityPendingTransfer = 0,
    this.quantityInTransitOut = 0,
    this.reorderLevel = 0,
    this.quantityAvailable = 0,
    this.isLowStock = false,
    this.inStock = false,
  });

  factory BranchStockItemModel.fromJson(Map<String, dynamic> j) => BranchStockItemModel(
        itemId: j['item_id']?.toString() ?? '',
        skuCode: j['sku_code']?.toString() ?? '',
        category: j['category']?.toString() ?? '',
        itemName: j['item_name']?.toString() ?? '',
        branchItemAlias: j['branch_item_alias']?.toString(),
        cashAndCarryPrice: (j['cash_and_carry_price'] as num?)?.toDouble() ?? 0.0,
        easyBuy60dPrice: (j['easy_buy_60d_price'] as num?)?.toDouble() ?? 0.0,
        easyBuy120dPrice: (j['easy_buy_120d_price'] as num?)?.toDouble() ?? 0.0,
        unitCostPrice: (j['unit_cost_price'] as num?)?.toDouble(),
        quantityOnHand: (j['quantity_on_hand'] as num?)?.toInt() ?? 0,
        quantityReserved: (j['quantity_reserved'] as num?)?.toInt() ?? 0,
        quantityPendingTransfer: (j['quantity_pending_transfer'] as num?)?.toInt() ?? 0,
        quantityInTransitOut: (j['quantity_in_transit_out'] as num?)?.toInt() ?? 0,
        reorderLevel: (j['reorder_level'] as num?)?.toInt() ?? 0,
        quantityAvailable: (j['quantity_available'] as num?)?.toInt() ?? 0,
        isLowStock: j['is_low_stock'] == true,
        inStock: j['in_stock'] == true,
      );
}

class BranchStockOverviewModel {
  final String? branchId;
  final String branchName;
  final List<StockBranchOptionModel> branches;
  final List<StockBranchOptionModel> allDestinationBranches;
  final List<String> categories;
  final StockPermissionsModel permissions;
  final BranchStockPendingCountsModel pendingCounts;
  final BranchStockSummaryModel summary;
  final List<BranchStockItemModel> items;
  final Map<String, dynamic> hoAvailableSummary;
  final List<Map<String, dynamic>> hoAvailableItems;

  const BranchStockOverviewModel({
    this.branchId,
    this.branchName = '',
    this.branches = const [],
    this.allDestinationBranches = const [],
    this.categories = const [],
    this.permissions = const StockPermissionsModel(),
    this.pendingCounts = const BranchStockPendingCountsModel(),
    this.summary = const BranchStockSummaryModel(),
    this.items = const [],
    this.hoAvailableSummary = const {},
    this.hoAvailableItems = const [],
  });

  factory BranchStockOverviewModel.fromJson(Map<String, dynamic> j) => BranchStockOverviewModel(
        branchId: j['branch_id']?.toString(),
        branchName: j['branch_name']?.toString() ?? '',
        branches: (j['branches'] as List<dynamic>? ?? const [])
            .whereType<Map>()
            .map((e) => StockBranchOptionModel.fromJson(Map<String, dynamic>.from(e)))
            .toList(),
        allDestinationBranches: (j['all_destination_branches'] as List<dynamic>? ?? const [])
            .whereType<Map>()
            .map((e) => StockBranchOptionModel.fromJson(Map<String, dynamic>.from(e)))
            .toList(),
        categories: (j['categories'] as List<dynamic>? ?? const [])
            .map((e) => e.toString())
            .toList(),
        permissions: StockPermissionsModel.fromJson(
          Map<String, dynamic>.from((j['permissions'] as Map?) ?? const {}),
        ),
        pendingCounts: BranchStockPendingCountsModel.fromJson(
          Map<String, dynamic>.from((j['pending_counts'] as Map?) ?? const {}),
        ),
        summary: BranchStockSummaryModel.fromJson(
          Map<String, dynamic>.from((j['summary'] as Map?) ?? const {}),
        ),
        items: (j['items'] as List<dynamic>? ?? const [])
            .whereType<Map>()
            .map((e) => BranchStockItemModel.fromJson(Map<String, dynamic>.from(e)))
            .toList(),
        hoAvailableSummary: Map<String, dynamic>.from((j['ho_available_summary'] as Map?) ?? const {}),
        hoAvailableItems: (j['ho_available_items'] as List<dynamic>? ?? const [])
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList(),
      );
}

class ConsolidatedBranchStockRowModel {
  final String branchId;
  final String branchName;
  final String branchCode;
  final int stockedSkus;
  final int unitsOnHand;
  final int unitsReserved;
  final int unitsPendingTransfer;
  final int unitsAvailable;
  final int incomingDispatches;
  final double inventoryCashValue;
  final double? inventoryCostValue;

  const ConsolidatedBranchStockRowModel({
    required this.branchId,
    required this.branchName,
    this.branchCode = '',
    this.stockedSkus = 0,
    this.unitsOnHand = 0,
    this.unitsReserved = 0,
    this.unitsPendingTransfer = 0,
    this.unitsAvailable = 0,
    this.incomingDispatches = 0,
    this.inventoryCashValue = 0.0,
    this.inventoryCostValue,
  });

  factory ConsolidatedBranchStockRowModel.fromJson(Map<String, dynamic> j) =>
      ConsolidatedBranchStockRowModel(
        branchId: j['branch_id']?.toString() ?? '',
        branchName: j['branch_name']?.toString() ?? 'Branch',
        branchCode: j['branch_code']?.toString() ?? '',
        stockedSkus: (j['stocked_skus'] as num?)?.toInt() ?? 0,
        unitsOnHand: (j['units_on_hand'] as num?)?.toInt() ?? 0,
        unitsReserved: (j['units_reserved'] as num?)?.toInt() ?? 0,
        unitsPendingTransfer: (j['units_pending_transfer'] as num?)?.toInt() ?? 0,
        unitsAvailable: (j['units_available'] as num?)?.toInt() ?? 0,
        incomingDispatches: (j['incoming_dispatches'] as num?)?.toInt() ?? 0,
        inventoryCashValue: (j['inventory_cash_value'] as num?)?.toDouble() ?? 0.0,
        inventoryCostValue: (j['inventory_cost_value'] as num?)?.toDouble(),
      );
}

class ConsolidatedStockOverviewModel {
  final Map<String, dynamic> hoSummary;
  final List<Map<String, dynamic>> hoItems;
  final List<ConsolidatedBranchStockRowModel> branches;
  final Map<String, dynamic> institutionTotals;
  final bool canSeeCost;

  const ConsolidatedStockOverviewModel({
    this.hoSummary = const {},
    this.hoItems = const [],
    this.branches = const [],
    this.institutionTotals = const {},
    this.canSeeCost = false,
  });

  factory ConsolidatedStockOverviewModel.fromJson(Map<String, dynamic> j) {
    final hoW = Map<String, dynamic>.from((j['ho_warehouse'] as Map?) ?? const {});
    final perms = Map<String, dynamic>.from((j['permissions'] as Map?) ?? const {});
    return ConsolidatedStockOverviewModel(
      hoSummary: Map<String, dynamic>.from((hoW['summary'] as Map?) ?? const {}),
      hoItems: (hoW['items'] as List<dynamic>? ?? const [])
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList(),
      branches: (j['branches'] as List<dynamic>? ?? const [])
          .whereType<Map>()
          .map((e) => ConsolidatedBranchStockRowModel.fromJson(Map<String, dynamic>.from(e)))
          .toList(),
      institutionTotals: Map<String, dynamic>.from((j['institution_totals'] as Map?) ?? const {}),
      canSeeCost: perms['can_see_cost'] == true,
    );
  }
}

class InstitutionMonthlyStockBranchRowModel {
  final String branchId;
  final String branchName;
  final String status;
  final int openingUnits;
  final int receivedHoUnits;
  final int receivedBranchUnits;
  final int transferredOutUnits;
  final int soldAssetLoanUnits;
  final double soldAssetLoanRetailValue;
  final int soldCashAndCarryUnits;
  final double soldCashAndCarryRetailValue;
  final int writeOffAndLossUnits;
  final int countSurplusUnits;
  final int closingUnitsOnHand;
  final int closingUnitsAvailable;
  final double closingRetailValue;

  const InstitutionMonthlyStockBranchRowModel({
    required this.branchId,
    required this.branchName,
    this.status = 'DRAFT',
    this.openingUnits = 0,
    this.receivedHoUnits = 0,
    this.receivedBranchUnits = 0,
    this.transferredOutUnits = 0,
    this.soldAssetLoanUnits = 0,
    this.soldAssetLoanRetailValue = 0.0,
    this.soldCashAndCarryUnits = 0,
    this.soldCashAndCarryRetailValue = 0.0,
    this.writeOffAndLossUnits = 0,
    this.countSurplusUnits = 0,
    this.closingUnitsOnHand = 0,
    this.closingUnitsAvailable = 0,
    this.closingRetailValue = 0.0,
  });

  factory InstitutionMonthlyStockBranchRowModel.fromJson(Map<String, dynamic> j) =>
      InstitutionMonthlyStockBranchRowModel(
        branchId: j['branch_id']?.toString() ?? '',
        branchName: j['branch_name']?.toString() ?? 'Branch',
        status: j['status']?.toString() ?? 'DRAFT',
        openingUnits: (j['opening_units'] as num?)?.toInt() ?? 0,
        receivedHoUnits: (j['received_ho_units'] as num?)?.toInt() ?? 0,
        receivedBranchUnits: (j['received_branch_units'] as num?)?.toInt() ?? 0,
        transferredOutUnits: (j['transferred_out_units'] as num?)?.toInt() ?? 0,
        soldAssetLoanUnits: (j['sold_asset_loan_units'] as num?)?.toInt() ?? 0,
        soldAssetLoanRetailValue: (j['sold_asset_loan_retail_value'] as num?)?.toDouble() ?? 0.0,
        soldCashAndCarryUnits: (j['sold_cash_and_carry_units'] as num?)?.toInt() ?? 0,
        soldCashAndCarryRetailValue: (j['sold_cash_and_carry_retail_value'] as num?)?.toDouble() ?? 0.0,
        writeOffAndLossUnits: (j['write_off_and_loss_units'] as num?)?.toInt() ?? 0,
        countSurplusUnits: (j['count_surplus_units'] as num?)?.toInt() ?? 0,
        closingUnitsOnHand: (j['closing_units_on_hand'] as num?)?.toInt() ?? 0,
        closingUnitsAvailable: (j['closing_units_available'] as num?)?.toInt() ?? 0,
        closingRetailValue: (j['closing_retail_value'] as num?)?.toDouble() ?? 0.0,
      );
}

class InstitutionMonthlyStockSummaryModel {
  final int year;
  final int month;
  final String periodLabel;
  final Map<String, dynamic> totals;
  final Map<String, dynamic> hoWarehouse;
  final List<InstitutionMonthlyStockBranchRowModel> branches;

  const InstitutionMonthlyStockSummaryModel({
    this.year = 2026,
    this.month = 1,
    this.periodLabel = '',
    this.totals = const {},
    this.hoWarehouse = const {},
    this.branches = const [],
  });

  factory InstitutionMonthlyStockSummaryModel.fromJson(Map<String, dynamic> j) =>
      InstitutionMonthlyStockSummaryModel(
        year: (j['year'] as num?)?.toInt() ?? 2026,
        month: (j['month'] as num?)?.toInt() ?? 1,
        periodLabel: j['period_label']?.toString() ?? '',
        totals: Map<String, dynamic>.from((j['totals'] as Map?) ?? const {}),
        hoWarehouse: Map<String, dynamic>.from((j['ho_warehouse'] as Map?) ?? const {}),
        branches: (j['branches'] as List<dynamic>? ?? const [])
            .whereType<Map>()
            .map((e) => InstitutionMonthlyStockBranchRowModel.fromJson(Map<String, dynamic>.from(e)))
            .toList(),
      );
}

class StockDispatchLineModel {
  final String lineId;
  final String itemId;
  final String skuCode;
  final String itemName;
  final String category;
  final int quantityDispatched;
  final int quantityReceived;
  final int quantityShortage;
  final int quantityDamaged;
  final int sourceAvailable;
  final int destinationAvailable;
  final double unitCashPriceSnapshot;
  final String? serialOrWarrantyNote;
  final String? varianceReason;

  const StockDispatchLineModel({
    required this.lineId,
    required this.itemId,
    required this.skuCode,
    required this.itemName,
    this.category = '',
    this.quantityDispatched = 0,
    this.quantityReceived = 0,
    this.quantityShortage = 0,
    this.quantityDamaged = 0,
    this.sourceAvailable = 0,
    this.destinationAvailable = 0,
    this.unitCashPriceSnapshot = 0,
    this.serialOrWarrantyNote,
    this.varianceReason,
  });

  factory StockDispatchLineModel.fromJson(Map<String, dynamic> j) => StockDispatchLineModel(
        lineId: j['line_id']?.toString() ?? '',
        itemId: j['item_id']?.toString() ?? '',
        skuCode: j['sku_code']?.toString() ?? '',
        itemName: j['item_name']?.toString() ?? '',
        category: j['category']?.toString() ?? '',
        quantityDispatched: (j['quantity_dispatched'] as num?)?.toInt() ?? 0,
        quantityReceived: (j['quantity_received'] as num?)?.toInt() ?? 0,
        quantityShortage: (j['quantity_shortage'] as num?)?.toInt() ?? 0,
        quantityDamaged: (j['quantity_damaged'] as num?)?.toInt() ?? 0,
        sourceAvailable: (j['source_available'] as num?)?.toInt() ?? 0,
        destinationAvailable: (j['destination_available'] as num?)?.toInt() ?? 0,
        unitCashPriceSnapshot: (j['unit_cash_price_snapshot'] as num?)?.toDouble() ?? 0.0,
        serialOrWarrantyNote: j['serial_or_warranty_note']?.toString(),
        varianceReason: j['variance_reason']?.toString(),
      );
}

class StockDispatchModel {
  final String dispatchId;
  final String waybillCode;
  final String dispatchType;
  final String sourceLocationType;
  final String? sourceBranchId;
  final String sourceName;
  final String destinationBranchId;
  final String destinationName;
  final String status;
  final String? courierInfo;
  final String? notes;
  final String? requestedByName;
  final String? approvedByName;
  final String? receivedByName;
  final String? approvalNotes;
  final String? receiptNotes;
  final String createdAt;
  final int totalUnits;
  final int totalReceivedUnits;
  final bool canConfirm;
  final bool canHoReview;
  final bool canCancel;
  final List<StockDispatchLineModel> lines;

  const StockDispatchModel({
    required this.dispatchId,
    required this.waybillCode,
    required this.dispatchType,
    required this.sourceLocationType,
    this.sourceBranchId,
    required this.sourceName,
    required this.destinationBranchId,
    required this.destinationName,
    required this.status,
    this.courierInfo,
    this.notes,
    this.requestedByName,
    this.approvedByName,
    this.receivedByName,
    this.approvalNotes,
    this.receiptNotes,
    this.createdAt = '',
    this.totalUnits = 0,
    this.totalReceivedUnits = 0,
    this.canConfirm = false,
    this.canHoReview = false,
    this.canCancel = false,
    this.lines = const [],
  });

  factory StockDispatchModel.fromJson(Map<String, dynamic> j) => StockDispatchModel(
        dispatchId: j['dispatch_id']?.toString() ?? '',
        waybillCode: j['waybill_code']?.toString() ?? '',
        dispatchType: j['dispatch_type']?.toString() ?? 'HO_TO_BRANCH',
        sourceLocationType: j['source_location_type']?.toString() ?? 'HO_WAREHOUSE',
        sourceBranchId: j['source_branch_id']?.toString(),
        sourceName: j['source_name']?.toString() ?? '',
        destinationBranchId: j['destination_branch_id']?.toString() ?? '',
        destinationName: j['destination_name']?.toString() ?? '',
        status: j['status']?.toString() ?? '',
        courierInfo: j['courier_info']?.toString(),
        notes: j['notes']?.toString(),
        requestedByName: j['requested_by_name']?.toString(),
        approvedByName: j['approved_by_name']?.toString(),
        receivedByName: j['received_by_name']?.toString(),
        approvalNotes: j['approval_notes']?.toString(),
        receiptNotes: j['receipt_notes']?.toString(),
        createdAt: j['created_at']?.toString() ?? '',
        totalUnits: (j['total_units'] as num?)?.toInt() ?? 0,
        totalReceivedUnits: (j['total_received_units'] as num?)?.toInt() ?? 0,
        canConfirm: j['can_confirm'] == true,
        canHoReview: j['can_ho_review'] == true,
        canCancel: j['can_cancel'] == true,
        lines: (j['lines'] as List<dynamic>? ?? const [])
            .whereType<Map>()
            .map((e) => StockDispatchLineModel.fromJson(Map<String, dynamic>.from(e)))
            .toList(),
      );
}

class StockRequisitionLineModel {
  final String itemId;
  final String skuCode;
  final String itemName;
  final int quantityRequested;
  final int quantityApproved;
  final int quantityDispatched;
  final int branchAvailable;
  final int hoAvailable;
  final String? notes;

  const StockRequisitionLineModel({
    required this.itemId,
    required this.skuCode,
    required this.itemName,
    this.quantityRequested = 0,
    this.quantityApproved = 0,
    this.quantityDispatched = 0,
    this.branchAvailable = 0,
    this.hoAvailable = 0,
    this.notes,
  });

  factory StockRequisitionLineModel.fromJson(Map<String, dynamic> j) => StockRequisitionLineModel(
        itemId: j['item_id']?.toString() ?? '',
        skuCode: j['sku_code']?.toString() ?? '',
        itemName: j['item_name']?.toString() ?? '',
        quantityRequested: (j['quantity_requested'] as num?)?.toInt() ?? 0,
        quantityApproved: (j['quantity_approved'] as num?)?.toInt() ?? 0,
        quantityDispatched: (j['quantity_dispatched'] as num?)?.toInt() ?? 0,
        branchAvailable: (j['branch_available'] as num?)?.toInt() ?? 0,
        hoAvailable: (j['ho_available'] as num?)?.toInt() ?? 0,
        notes: j['notes']?.toString(),
      );
}

class StockRequisitionModel {
  final String requisitionId;
  final String requisitionCode;
  final String branchId;
  final String branchName;
  final String status;
  final String priority;
  final String requestedByName;
  final String reason;
  final String? reviewedByName;
  final String? reviewNotes;
  final String createdAt;
  final int totalRequestedUnits;
  final int totalApprovedUnits;
  final int totalDispatchedUnits;
  final List<StockRequisitionLineModel> lines;

  const StockRequisitionModel({
    required this.requisitionId,
    required this.requisitionCode,
    required this.branchId,
    required this.branchName,
    required this.status,
    required this.priority,
    this.requestedByName = '',
    this.reason = '',
    this.reviewedByName,
    this.reviewNotes,
    this.createdAt = '',
    this.totalRequestedUnits = 0,
    this.totalApprovedUnits = 0,
    this.totalDispatchedUnits = 0,
    this.lines = const [],
  });

  factory StockRequisitionModel.fromJson(Map<String, dynamic> j) => StockRequisitionModel(
        requisitionId: j['requisition_id']?.toString() ?? '',
        requisitionCode: j['requisition_code']?.toString() ?? '',
        branchId: j['branch_id']?.toString() ?? '',
        branchName: j['branch_name']?.toString() ?? '',
        status: j['status']?.toString() ?? '',
        priority: j['priority']?.toString() ?? 'NORMAL',
        requestedByName: j['requested_by_name']?.toString() ?? '',
        reason: j['reason']?.toString() ?? '',
        reviewedByName: j['reviewed_by_name']?.toString(),
        reviewNotes: j['review_notes']?.toString(),
        createdAt: j['created_at']?.toString() ?? '',
        totalRequestedUnits: (j['total_requested_units'] as num?)?.toInt() ?? 0,
        totalApprovedUnits: (j['total_approved_units'] as num?)?.toInt() ?? 0,
        totalDispatchedUnits: (j['total_dispatched_units'] as num?)?.toInt() ?? 0,
        lines: (j['lines'] as List<dynamic>? ?? const [])
            .whereType<Map>()
            .map((e) => StockRequisitionLineModel.fromJson(Map<String, dynamic>.from(e)))
            .toList(),
      );
}

class StockAdjustmentRequestModel {
  final String requestId;
  final String requestCode;
  final String branchId;
  final String branchName;
  final String itemId;
  final String skuCode;
  final String itemName;
  final String requestType;
  final int systemQuantity;
  final int countedQuantity;
  final int quantityDelta;
  final double retailImpactValue;
  final double? costValue;
  final String reason;
  final String? evidenceNote;
  final String status;
  final String requestedByName;
  final String? reviewedByName;
  final String? reviewNotes;
  final String createdAt;
  final bool canHoReview;
  final bool canCancel;

  const StockAdjustmentRequestModel({
    required this.requestId,
    required this.requestCode,
    required this.branchId,
    required this.branchName,
    required this.itemId,
    required this.skuCode,
    required this.itemName,
    required this.requestType,
    this.systemQuantity = 0,
    this.countedQuantity = 0,
    this.quantityDelta = 0,
    this.retailImpactValue = 0,
    this.costValue,
    this.reason = '',
    this.evidenceNote,
    this.status = 'PENDING_APPROVAL',
    this.requestedByName = '',
    this.reviewedByName,
    this.reviewNotes,
    this.createdAt = '',
    this.canHoReview = false,
    this.canCancel = false,
  });

  factory StockAdjustmentRequestModel.fromJson(Map<String, dynamic> j) => StockAdjustmentRequestModel(
        requestId: j['request_id']?.toString() ?? '',
        requestCode: j['request_code']?.toString() ?? '',
        branchId: j['branch_id']?.toString() ?? '',
        branchName: j['branch_name']?.toString() ?? '',
        itemId: j['item_id']?.toString() ?? '',
        skuCode: j['sku_code']?.toString() ?? '',
        itemName: j['item_name']?.toString() ?? '',
        requestType: j['request_type']?.toString() ?? '',
        systemQuantity: (j['system_quantity'] as num?)?.toInt() ?? 0,
        countedQuantity: (j['counted_quantity'] as num?)?.toInt() ?? 0,
        quantityDelta: (j['quantity_delta'] as num?)?.toInt() ?? 0,
        retailImpactValue: (j['retail_impact_value'] as num?)?.toDouble() ?? 0.0,
        costValue: (j['cost_value'] as num?)?.toDouble(),
        reason: j['reason']?.toString() ?? '',
        evidenceNote: j['evidence_note']?.toString(),
        status: j['status']?.toString() ?? '',
        requestedByName: j['requested_by_name']?.toString() ?? '',
        reviewedByName: j['reviewed_by_name']?.toString(),
        reviewNotes: j['review_notes']?.toString(),
        createdAt: j['created_at']?.toString() ?? '',
        canHoReview: j['can_ho_review'] == true,
        canCancel: j['can_cancel'] == true,
      );
}

class MonthlyStockReportLineModel {
  final String itemId;
  final String skuCode;
  final String itemName;
  final String category;
  final int openingUnits;
  final int receivedHoUnits;
  final int receivedBranchUnits;
  final int transferredOutUnits;
  final int soldAssetLoanUnits;
  final double soldAssetLoanRetailValue;
  final int soldCashAndCarryUnits;
  final double soldCashAndCarryRetailValue;
  final int writeOffAndLossUnits;
  final int countSurplusUnits;
  final int closingUnits;
  final double closingRetailValue;

  const MonthlyStockReportLineModel({
    required this.itemId,
    required this.skuCode,
    required this.itemName,
    this.category = '',
    this.openingUnits = 0,
    this.receivedHoUnits = 0,
    this.receivedBranchUnits = 0,
    this.transferredOutUnits = 0,
    this.soldAssetLoanUnits = 0,
    this.soldAssetLoanRetailValue = 0,
    this.soldCashAndCarryUnits = 0,
    this.soldCashAndCarryRetailValue = 0,
    this.writeOffAndLossUnits = 0,
    this.countSurplusUnits = 0,
    this.closingUnits = 0,
    this.closingRetailValue = 0,
  });

  factory MonthlyStockReportLineModel.fromJson(Map<String, dynamic> j) => MonthlyStockReportLineModel(
        itemId: j['item_id']?.toString() ?? '',
        skuCode: j['sku_code']?.toString() ?? '',
        itemName: j['item_name']?.toString() ?? '',
        category: j['category']?.toString() ?? '',
        openingUnits: (j['opening_units'] as num?)?.toInt() ?? 0,
        receivedHoUnits: (j['received_ho_units'] as num?)?.toInt() ?? 0,
        receivedBranchUnits: (j['received_branch_units'] as num?)?.toInt() ?? 0,
        transferredOutUnits: (j['transferred_out_units'] as num?)?.toInt() ?? 0,
        soldAssetLoanUnits: (j['sold_asset_loan_units'] as num?)?.toInt() ?? 0,
        soldAssetLoanRetailValue: (j['sold_asset_loan_retail_value'] as num?)?.toDouble() ?? 0.0,
        soldCashAndCarryUnits: (j['sold_cash_and_carry_units'] as num?)?.toInt() ?? 0,
        soldCashAndCarryRetailValue: (j['sold_cash_and_carry_retail_value'] as num?)?.toDouble() ?? 0.0,
        writeOffAndLossUnits: (j['write_off_and_loss_units'] as num?)?.toInt() ?? 0,
        countSurplusUnits: (j['count_surplus_units'] as num?)?.toInt() ?? 0,
        closingUnits: (j['closing_units'] as num?)?.toInt() ?? 0,
        closingRetailValue: (j['closing_retail_value'] as num?)?.toDouble() ?? 0.0,
      );
}

class MonthlyStockReportModel {
  final String? reportId;
  final String branchId;
  final String branchName;
  final int year;
  final int month;
  final String periodLabel;
  final String status;
  final int openingUnits;
  final int receivedHoUnits;
  final int receivedBranchUnits;
  final int transferredOutUnits;
  final int soldAssetLoanUnits;
  final double soldAssetLoanRetailValue;
  final int soldCashAndCarryUnits;
  final double soldCashAndCarryRetailValue;
  final int writeOffAndLossUnits;
  final int countSurplusUnits;
  final int closingUnitsOnHand;
  final int closingUnitsReserved;
  final int closingUnitsAvailable;
  final double closingRetailValue;
  final String? bmSubmittedByName;
  final String? bmNotes;
  final String? verifiedByName;
  final String? reviewNotes;
  final bool canSubmit;
  final bool canHoReview;
  final List<MonthlyStockReportLineModel> lines;

  const MonthlyStockReportModel({
    this.reportId,
    required this.branchId,
    required this.branchName,
    required this.year,
    required this.month,
    required this.periodLabel,
    this.status = 'DRAFT',
    this.openingUnits = 0,
    this.receivedHoUnits = 0,
    this.receivedBranchUnits = 0,
    this.transferredOutUnits = 0,
    this.soldAssetLoanUnits = 0,
    this.soldAssetLoanRetailValue = 0,
    this.soldCashAndCarryUnits = 0,
    this.soldCashAndCarryRetailValue = 0,
    this.writeOffAndLossUnits = 0,
    this.countSurplusUnits = 0,
    this.closingUnitsOnHand = 0,
    this.closingUnitsReserved = 0,
    this.closingUnitsAvailable = 0,
    this.closingRetailValue = 0,
    this.bmSubmittedByName,
    this.bmNotes,
    this.verifiedByName,
    this.reviewNotes,
    this.canSubmit = false,
    this.canHoReview = false,
    this.lines = const [],
  });

  factory MonthlyStockReportModel.fromJson(Map<String, dynamic> j) => MonthlyStockReportModel(
        reportId: j['report_id']?.toString(),
        branchId: j['branch_id']?.toString() ?? '',
        branchName: j['branch_name']?.toString() ?? '',
        year: (j['year'] as num?)?.toInt() ?? 2026,
        month: (j['month'] as num?)?.toInt() ?? 1,
        periodLabel: j['period_label']?.toString() ?? '',
        status: j['status']?.toString() ?? 'DRAFT',
        openingUnits: (j['opening_units'] as num?)?.toInt() ?? 0,
        receivedHoUnits: (j['received_ho_units'] as num?)?.toInt() ?? 0,
        receivedBranchUnits: (j['received_branch_units'] as num?)?.toInt() ?? 0,
        transferredOutUnits: (j['transferred_out_units'] as num?)?.toInt() ?? 0,
        soldAssetLoanUnits: (j['sold_asset_loan_units'] as num?)?.toInt() ?? 0,
        soldAssetLoanRetailValue: (j['sold_asset_loan_retail_value'] as num?)?.toDouble() ?? 0.0,
        soldCashAndCarryUnits: (j['sold_cash_and_carry_units'] as num?)?.toInt() ?? 0,
        soldCashAndCarryRetailValue: (j['sold_cash_and_carry_retail_value'] as num?)?.toDouble() ?? 0.0,
        writeOffAndLossUnits: (j['write_off_and_loss_units'] as num?)?.toInt() ?? 0,
        countSurplusUnits: (j['count_surplus_units'] as num?)?.toInt() ?? 0,
        closingUnitsOnHand: (j['closing_units_on_hand'] as num?)?.toInt() ?? 0,
        closingUnitsReserved: (j['closing_units_reserved'] as num?)?.toInt() ?? 0,
        closingUnitsAvailable: (j['closing_units_available'] as num?)?.toInt() ?? 0,
        closingRetailValue: (j['closing_retail_value'] as num?)?.toDouble() ?? 0.0,
        bmSubmittedByName: j['bm_submitted_by_name']?.toString(),
        bmNotes: j['bm_notes']?.toString(),
        verifiedByName: j['verified_by_name']?.toString(),
        reviewNotes: j['review_notes']?.toString(),
        canSubmit: j['can_submit'] == true,
        canHoReview: j['can_ho_review'] == true,
        lines: (j['lines'] as List<dynamic>? ?? const [])
            .whereType<Map>()
            .map((e) => MonthlyStockReportLineModel.fromJson(Map<String, dynamic>.from(e)))
            .toList(),
      );
}

class StockMovementModel {
  final String movementId;
  final String createdAt;
  final String branchName;
  final String? counterpartyBranchName;
  final String skuCode;
  final String itemName;
  final String movementType;
  final String? saleType;
  final String? serialOrWarrantyNote;
  final int quantityDelta;
  final int reservedDelta;
  final int balanceAfter;
  final double unitCashPrice;
  final double unitSellingPrice;
  final String? referenceCode;
  final String performedBy;
  final String remarks;

  const StockMovementModel({
    required this.movementId,
    required this.createdAt,
    this.branchName = '',
    this.counterpartyBranchName,
    this.skuCode = '',
    this.itemName = '',
    this.movementType = '',
    this.saleType,
    this.serialOrWarrantyNote,
    this.quantityDelta = 0,
    this.reservedDelta = 0,
    this.balanceAfter = 0,
    this.unitCashPrice = 0,
    this.unitSellingPrice = 0,
    this.referenceCode,
    this.performedBy = '',
    this.remarks = '',
  });

  factory StockMovementModel.fromJson(Map<String, dynamic> j) => StockMovementModel(
        movementId: j['movement_id']?.toString() ?? '',
        createdAt: j['created_at']?.toString() ?? '',
        branchName: j['branch_name']?.toString() ?? '',
        counterpartyBranchName: j['counterparty_branch_name']?.toString(),
        skuCode: j['sku_code']?.toString() ?? '',
        itemName: j['item_name']?.toString() ?? '',
        movementType: j['movement_type']?.toString() ?? '',
        saleType: j['sale_type']?.toString(),
        serialOrWarrantyNote: j['serial_or_warranty_note']?.toString(),
        quantityDelta: (j['quantity_delta'] as num?)?.toInt() ?? 0,
        reservedDelta: (j['reserved_delta'] as num?)?.toInt() ?? 0,
        balanceAfter: (j['balance_after'] as num?)?.toInt() ?? 0,
        unitCashPrice: (j['unit_cash_price'] as num?)?.toDouble() ?? 0.0,
        unitSellingPrice: (j['unit_selling_price'] as num?)?.toDouble() ?? 0.0,
        referenceCode: j['reference_code']?.toString(),
        performedBy: j['performed_by']?.toString() ?? '',
        remarks: j['remarks']?.toString() ?? '',
      );
}
