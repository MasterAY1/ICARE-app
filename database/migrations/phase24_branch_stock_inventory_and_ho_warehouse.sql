-- =============================================================================
-- PHASE 24: BRANCH STOCK INVENTORY, HO CENTRAL WAREHOUSE & TRACEABLE DISPATCHES
-- BIA-BM-STOCK-001 (Rev 3 — Option B Phased, HO-Approved Inter-Branch Transfers)
-- =============================================================================
-- 1. Creates public.ho_warehouse_inventory scoped to HO-PROC (Head Office stays
--    separated from public.branches per BIA-SYS-HO-001).
-- 2. Creates traceable stock workflow tables:
--    - public.stock_restock_requisitions & stock_restock_requisition_lines
--    - public.stock_dispatches & stock_dispatch_lines
--    - public.stock_adjustment_requests (damage/loss/physical count requests)
--    - public.branch_monthly_stock_reports (sale_type split + workflow)
-- 3. Extends public.branch_asset_inventory and public.asset_stock_movements
--    for pending inter-branch holds, in-transit tracking, HO warehouse rows,
--    sale_type tagging, and serial/warranty notes.
-- 4. Applies RLS and covering indexes across all new tables.
-- =============================================================================

-- 1. Head Office Central Warehouse Inventory (HO-PROC unit)
CREATE TABLE IF NOT EXISTS public.ho_warehouse_inventory (
    warehouse_inventory_id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    head_office_unit_id UUID NOT NULL DEFAULT '10000000-0000-4000-8000-000000000004'::uuid
        REFERENCES public.head_office_units(unit_id),
    item_id UUID NOT NULL REFERENCES public.asset_catalog_items(item_id),
    quantity_on_hand INTEGER NOT NULL DEFAULT 0 CHECK (quantity_on_hand >= 0),
    quantity_in_transit_out INTEGER NOT NULL DEFAULT 0 CHECK (quantity_in_transit_out >= 0),
    reorder_level INTEGER NOT NULL DEFAULT 0 CHECK (reorder_level >= 0),
    updated_at TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT NOW(),
    UNIQUE (head_office_unit_id, item_id)
);

CREATE INDEX IF NOT EXISTS idx_ho_warehouse_inventory_unit
    ON public.ho_warehouse_inventory(head_office_unit_id);
CREATE INDEX IF NOT EXISTS idx_ho_warehouse_inventory_item
    ON public.ho_warehouse_inventory(item_id);

-- 2. Branch Restock Requisitions
CREATE TABLE IF NOT EXISTS public.stock_restock_requisitions (
    requisition_id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    requisition_code TEXT NOT NULL UNIQUE,
    branch_id UUID NOT NULL REFERENCES public.branches(branch_id),
    status TEXT NOT NULL DEFAULT 'PENDING' CHECK (
        status IN ('PENDING', 'APPROVED', 'PARTIALLY_DISPATCHED', 'FULFILLED', 'REJECTED', 'CANCELLED')
    ),
    priority TEXT NOT NULL DEFAULT 'NORMAL' CHECK (
        priority IN ('LOW', 'NORMAL', 'URGENT')
    ),
    requested_by_id UUID REFERENCES public.app_users(id),
    requested_by_name TEXT,
    reason TEXT NOT NULL DEFAULT '',
    reviewed_by_id UUID REFERENCES public.app_users(id),
    reviewed_by_name TEXT,
    reviewed_at TIMESTAMP WITH TIME ZONE,
    review_notes TEXT,
    created_at TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT NOW(),
    updated_at TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_stock_requisitions_branch_status
    ON public.stock_restock_requisitions(branch_id, status, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_stock_requisitions_requested_by
    ON public.stock_restock_requisitions(requested_by_id);
CREATE INDEX IF NOT EXISTS idx_stock_requisitions_reviewed_by
    ON public.stock_restock_requisitions(reviewed_by_id);

-- 3. Branch Restock Requisition Lines
CREATE TABLE IF NOT EXISTS public.stock_restock_requisition_lines (
    line_id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    requisition_id UUID NOT NULL REFERENCES public.stock_restock_requisitions(requisition_id),
    item_id UUID NOT NULL REFERENCES public.asset_catalog_items(item_id),
    quantity_requested INTEGER NOT NULL CHECK (quantity_requested > 0),
    quantity_approved INTEGER NOT NULL DEFAULT 0 CHECK (quantity_approved >= 0),
    quantity_dispatched INTEGER NOT NULL DEFAULT 0 CHECK (quantity_dispatched >= 0),
    notes TEXT,
    created_at TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT NOW(),
    UNIQUE (requisition_id, item_id)
);

CREATE INDEX IF NOT EXISTS idx_stock_req_lines_requisition
    ON public.stock_restock_requisition_lines(requisition_id);
CREATE INDEX IF NOT EXISTS idx_stock_req_lines_item
    ON public.stock_restock_requisition_lines(item_id);

-- 4. Waybilled Stock Dispatches & Inter-Branch Transfers
CREATE TABLE IF NOT EXISTS public.stock_dispatches (
    dispatch_id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    waybill_code TEXT NOT NULL UNIQUE,
    dispatch_type TEXT NOT NULL CHECK (
        dispatch_type IN ('HO_TO_BRANCH', 'INTER_BRANCH')
    ),
    source_location_type TEXT NOT NULL CHECK (
        source_location_type IN ('HO_WAREHOUSE', 'BRANCH')
    ),
    source_branch_id UUID REFERENCES public.branches(branch_id),
    source_ho_unit_id UUID REFERENCES public.head_office_units(unit_id),
    destination_branch_id UUID NOT NULL REFERENCES public.branches(branch_id),
    origin_requisition_id UUID REFERENCES public.stock_restock_requisitions(requisition_id),
    status TEXT NOT NULL CHECK (
        status IN (
            'PENDING_HO_APPROVAL',
            'IN_TRANSIT',
            'RECEIVED',
            'RECEIVED_WITH_VARIANCE',
            'REJECTED_BY_HO',
            'RETURNED',
            'CANCELLED'
        )
    ),
    courier_info TEXT,
    notes TEXT,
    requested_by_id UUID REFERENCES public.app_users(id),
    requested_by_name TEXT,
    approved_by_id UUID REFERENCES public.app_users(id),
    approved_by_name TEXT,
    approved_at TIMESTAMP WITH TIME ZONE,
    dispatched_at TIMESTAMP WITH TIME ZONE,
    approval_notes TEXT,
    received_by_id UUID REFERENCES public.app_users(id),
    received_by_name TEXT,
    received_at TIMESTAMP WITH TIME ZONE,
    receipt_notes TEXT,
    created_at TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT NOW(),
    updated_at TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_stock_dispatches_dest_status
    ON public.stock_dispatches(destination_branch_id, status, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_stock_dispatches_src_branch_status
    ON public.stock_dispatches(source_branch_id, status, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_stock_dispatches_status
    ON public.stock_dispatches(status, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_stock_dispatches_origin_req
    ON public.stock_dispatches(origin_requisition_id);
CREATE INDEX IF NOT EXISTS idx_stock_dispatches_src_ho
    ON public.stock_dispatches(source_ho_unit_id);

-- 5. Dispatch Line Items
CREATE TABLE IF NOT EXISTS public.stock_dispatch_lines (
    line_id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    dispatch_id UUID NOT NULL REFERENCES public.stock_dispatches(dispatch_id),
    item_id UUID NOT NULL REFERENCES public.asset_catalog_items(item_id),
    quantity_dispatched INTEGER NOT NULL CHECK (quantity_dispatched > 0),
    quantity_received INTEGER NOT NULL DEFAULT 0 CHECK (quantity_received >= 0),
    quantity_shortage INTEGER NOT NULL DEFAULT 0 CHECK (quantity_shortage >= 0),
    quantity_damaged INTEGER NOT NULL DEFAULT 0 CHECK (quantity_damaged >= 0),
    unit_cost_snapshot NUMERIC(15, 2) NOT NULL DEFAULT 0.00,
    unit_cash_price_snapshot NUMERIC(15, 2) NOT NULL DEFAULT 0.00,
    serial_or_warranty_note TEXT,
    variance_reason TEXT,
    created_at TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT NOW(),
    UNIQUE (dispatch_id, item_id)
);

CREATE INDEX IF NOT EXISTS idx_stock_dispatch_lines_dispatch
    ON public.stock_dispatch_lines(dispatch_id);
CREATE INDEX IF NOT EXISTS idx_stock_dispatch_lines_item
    ON public.stock_dispatch_lines(item_id);

-- 6. Physical Count & Damage Write-Off Requests (Four-Eyes Maker-Checker)
CREATE TABLE IF NOT EXISTS public.stock_adjustment_requests (
    request_id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    request_code TEXT NOT NULL UNIQUE,
    branch_id UUID NOT NULL REFERENCES public.branches(branch_id),
    item_id UUID NOT NULL REFERENCES public.asset_catalog_items(item_id),
    request_type TEXT NOT NULL CHECK (
        request_type IN (
            'DAMAGE_WRITE_OFF',
            'LOSS_THEFT',
            'PHYSICAL_COUNT_SHORTAGE',
            'PHYSICAL_COUNT_SURPLUS'
        )
    ),
    system_quantity INTEGER NOT NULL CHECK (system_quantity >= 0),
    counted_quantity INTEGER NOT NULL CHECK (counted_quantity >= 0),
    quantity_delta INTEGER NOT NULL CHECK (quantity_delta <> 0),
    reason TEXT NOT NULL,
    evidence_note TEXT,
    status TEXT NOT NULL DEFAULT 'PENDING_APPROVAL' CHECK (
        status IN ('PENDING_APPROVAL', 'APPROVED', 'REJECTED', 'CANCELLED')
    ),
    requested_by_id UUID REFERENCES public.app_users(id),
    requested_by_name TEXT,
    reviewed_by_id UUID REFERENCES public.app_users(id),
    reviewed_by_name TEXT,
    reviewed_at TIMESTAMP WITH TIME ZONE,
    review_notes TEXT,
    created_at TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT NOW(),
    updated_at TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_stock_adjustments_branch_status
    ON public.stock_adjustment_requests(branch_id, status, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_stock_adjustments_item
    ON public.stock_adjustment_requests(item_id);

-- 7. Monthly Branch Stock Reports (with Asset Loan vs Cash & Carry Sale Split)
CREATE TABLE IF NOT EXISTS public.branch_monthly_stock_reports (
    report_id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    branch_id UUID NOT NULL REFERENCES public.branches(branch_id),
    year INTEGER NOT NULL CHECK (year >= 2020 AND year <= 2100),
    month INTEGER NOT NULL CHECK (month >= 1 AND month <= 12),
    status TEXT NOT NULL DEFAULT 'DRAFT' CHECK (
        status IN ('DRAFT', 'BM_SUBMITTED', 'PROCUREMENT_VERIFIED', 'RETURNED', 'LOCKED')
    ),
    opening_units INTEGER NOT NULL DEFAULT 0,
    received_ho_units INTEGER NOT NULL DEFAULT 0,
    received_branch_units INTEGER NOT NULL DEFAULT 0,
    transferred_out_units INTEGER NOT NULL DEFAULT 0,
    sold_asset_loan_units INTEGER NOT NULL DEFAULT 0,
    sold_asset_loan_retail_value NUMERIC(15, 2) NOT NULL DEFAULT 0.00,
    sold_cash_and_carry_units INTEGER NOT NULL DEFAULT 0,
    sold_cash_and_carry_retail_value NUMERIC(15, 2) NOT NULL DEFAULT 0.00,
    write_off_and_loss_units INTEGER NOT NULL DEFAULT 0,
    count_surplus_units INTEGER NOT NULL DEFAULT 0,
    closing_units_on_hand INTEGER NOT NULL DEFAULT 0,
    closing_units_reserved INTEGER NOT NULL DEFAULT 0,
    closing_units_available INTEGER NOT NULL DEFAULT 0,
    closing_retail_value NUMERIC(15, 2) NOT NULL DEFAULT 0.00,
    snapshot_lines JSONB NOT NULL DEFAULT '[]'::jsonb,
    bm_submitted_by_id UUID REFERENCES public.app_users(id),
    bm_submitted_by_name TEXT,
    bm_submitted_at TIMESTAMP WITH TIME ZONE,
    bm_notes TEXT,
    verified_by_id UUID REFERENCES public.app_users(id),
    verified_by_name TEXT,
    verified_at TIMESTAMP WITH TIME ZONE,
    review_notes TEXT,
    created_at TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT NOW(),
    updated_at TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT NOW(),
    UNIQUE (branch_id, year, month)
);

CREATE INDEX IF NOT EXISTS idx_monthly_stock_reports_period_status
    ON public.branch_monthly_stock_reports(year, month, status);

-- 8. Extend Branch Asset Inventory with Pending Inter-Branch & In-Transit Tracking
ALTER TABLE public.branch_asset_inventory
    ADD COLUMN IF NOT EXISTS quantity_pending_transfer INTEGER NOT NULL DEFAULT 0
        CHECK (quantity_pending_transfer >= 0),
    ADD COLUMN IF NOT EXISTS quantity_in_transit_out INTEGER NOT NULL DEFAULT 0
        CHECK (quantity_in_transit_out >= 0);

-- 9. Extend Asset Stock Movements for HO Warehouse, Waybill Traceability, Sale Type & Serial Notes
ALTER TABLE public.asset_stock_movements
    ALTER COLUMN branch_id DROP NOT NULL;

ALTER TABLE public.asset_stock_movements
    ADD COLUMN IF NOT EXISTS location_type TEXT NOT NULL DEFAULT 'BRANCH',
    ADD COLUMN IF NOT EXISTS head_office_unit_id UUID REFERENCES public.head_office_units(unit_id),
    ADD COLUMN IF NOT EXISTS dispatch_id UUID REFERENCES public.stock_dispatches(dispatch_id),
    ADD COLUMN IF NOT EXISTS sale_type TEXT,
    ADD COLUMN IF NOT EXISTS serial_or_warranty_note TEXT;

ALTER TABLE public.asset_stock_movements
    DROP CONSTRAINT IF EXISTS asset_stock_movements_movement_type_check;

ALTER TABLE public.asset_stock_movements
    ADD CONSTRAINT asset_stock_movements_movement_type_check CHECK (
        movement_type IN (
            'INITIAL_SEED',
            'RESTOCK',
            'RESERVE_ON_APPLY',
            'DEDUCT_ON_DISBURSE',
            'RELEASE_ON_REJECT',
            'ADJUSTMENT',
            'TRANSFER_OUT',
            'TRANSFER_IN',
            'DAMAGE_WRITE_OFF',
            'PRICE_UPDATE',
            'HO_RECEIPT',
            'HO_DISPATCH_OUT',
            'HO_DISPATCH_IN',
            'HO_DISPATCH_RETURNED',
            'TRANSFER_DISPATCH_OUT',
            'TRANSFER_IN_CONFIRMED',
            'DISPATCH_RETURNED',
            'DISPATCH_VARIANCE',
            'COUNT_SHORTAGE',
            'COUNT_SURPLUS'
        )
    );

ALTER TABLE public.asset_stock_movements
    DROP CONSTRAINT IF EXISTS asset_stock_movements_location_check;

ALTER TABLE public.asset_stock_movements
    ADD CONSTRAINT asset_stock_movements_location_check CHECK (
        (location_type = 'BRANCH' AND branch_id IS NOT NULL)
        OR (location_type = 'HO_WAREHOUSE' AND head_office_unit_id IS NOT NULL)
    );

CREATE INDEX IF NOT EXISTS idx_asset_stock_movements_created_at
    ON public.asset_stock_movements(created_at DESC);
CREATE INDEX IF NOT EXISTS idx_asset_stock_movements_dispatch
    ON public.asset_stock_movements(dispatch_id);
CREATE INDEX IF NOT EXISTS idx_asset_stock_movements_ho_unit
    ON public.asset_stock_movements(head_office_unit_id);

-- 10. Security Hardening: RLS & service_role-only grants on all 7 new tables
ALTER TABLE public.ho_warehouse_inventory ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.stock_restock_requisitions ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.stock_restock_requisition_lines ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.stock_dispatches ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.stock_dispatch_lines ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.stock_adjustment_requests ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.branch_monthly_stock_reports ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE public.ho_warehouse_inventory FROM anon, authenticated;
REVOKE ALL ON TABLE public.stock_restock_requisitions FROM anon, authenticated;
REVOKE ALL ON TABLE public.stock_restock_requisition_lines FROM anon, authenticated;
REVOKE ALL ON TABLE public.stock_dispatches FROM anon, authenticated;
REVOKE ALL ON TABLE public.stock_dispatch_lines FROM anon, authenticated;
REVOKE ALL ON TABLE public.stock_adjustment_requests FROM anon, authenticated;
REVOKE ALL ON TABLE public.branch_monthly_stock_reports FROM anon, authenticated;

GRANT ALL ON TABLE public.ho_warehouse_inventory TO service_role;
GRANT ALL ON TABLE public.stock_restock_requisitions TO service_role;
GRANT ALL ON TABLE public.stock_restock_requisition_lines TO service_role;
GRANT ALL ON TABLE public.stock_dispatches TO service_role;
GRANT ALL ON TABLE public.stock_dispatch_lines TO service_role;
GRANT ALL ON TABLE public.stock_adjustment_requests TO service_role;
GRANT ALL ON TABLE public.branch_monthly_stock_reports TO service_role;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_policies WHERE schemaname = 'public' AND tablename = 'ho_warehouse_inventory' AND policyname = 'service_role_all_ho_warehouse_inventory') THEN
        CREATE POLICY service_role_all_ho_warehouse_inventory ON public.ho_warehouse_inventory FOR ALL TO service_role USING (true) WITH CHECK (true);
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_policies WHERE schemaname = 'public' AND tablename = 'stock_restock_requisitions' AND policyname = 'service_role_all_stock_restock_requisitions') THEN
        CREATE POLICY service_role_all_stock_restock_requisitions ON public.stock_restock_requisitions FOR ALL TO service_role USING (true) WITH CHECK (true);
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_policies WHERE schemaname = 'public' AND tablename = 'stock_restock_requisition_lines' AND policyname = 'service_role_all_stock_restock_requisition_lines') THEN
        CREATE POLICY service_role_all_stock_restock_requisition_lines ON public.stock_restock_requisition_lines FOR ALL TO service_role USING (true) WITH CHECK (true);
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_policies WHERE schemaname = 'public' AND tablename = 'stock_dispatches' AND policyname = 'service_role_all_stock_dispatches') THEN
        CREATE POLICY service_role_all_stock_dispatches ON public.stock_dispatches FOR ALL TO service_role USING (true) WITH CHECK (true);
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_policies WHERE schemaname = 'public' AND tablename = 'stock_dispatch_lines' AND policyname = 'service_role_all_stock_dispatch_lines') THEN
        CREATE POLICY service_role_all_stock_dispatch_lines ON public.stock_dispatch_lines FOR ALL TO service_role USING (true) WITH CHECK (true);
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_policies WHERE schemaname = 'public' AND tablename = 'stock_adjustment_requests' AND policyname = 'service_role_all_stock_adjustment_requests') THEN
        CREATE POLICY service_role_all_stock_adjustment_requests ON public.stock_adjustment_requests FOR ALL TO service_role USING (true) WITH CHECK (true);
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_policies WHERE schemaname = 'public' AND tablename = 'branch_monthly_stock_reports' AND policyname = 'service_role_all_branch_monthly_stock_reports') THEN
        CREATE POLICY service_role_all_branch_monthly_stock_reports ON public.branch_monthly_stock_reports FOR ALL TO service_role USING (true) WITH CHECK (true);
    END IF;
END $$;
