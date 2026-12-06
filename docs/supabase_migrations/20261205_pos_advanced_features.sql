-- Migration: Advanced POS Features (Table Transfer, Merge/Split Tables, Slow Dish SLA & Recovery, Property Damage)
-- Idempotent script for Supabase PostgreSQL.

-- 1. OrderTables: liên kết 1 đơn với nhiều bàn (gộp bàn)
CREATE TABLE IF NOT EXISTS public."OrderTables" (
  "OrderTableId" SERIAL PRIMARY KEY,
  "OrderId" INTEGER NOT NULL REFERENCES public."Orders"("OrderId") ON DELETE CASCADE,
  "TableId" INTEGER NOT NULL REFERENCES public."DiningTables"("TableId") ON DELETE CASCADE,
  "IsPrimary" BOOLEAN NOT NULL DEFAULT FALSE,
  "JoinedAt" TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  "LeftAt" TIMESTAMPTZ NULL
);

CREATE INDEX IF NOT EXISTS "idx_ordertables_order_active"
  ON public."OrderTables"("OrderId") WHERE "LeftAt" IS NULL;
CREATE INDEX IF NOT EXISTS "idx_ordertables_table_active"
  ON public."OrderTables"("TableId") WHERE "LeftAt" IS NULL;

-- 2. Mở rộng Orders & OrderItems & MenuCategories/MenuItems cho gộp/tách và SLA
ALTER TABLE public."Orders"
  ADD COLUMN IF NOT EXISTS "MergedIntoOrderId" INTEGER NULL REFERENCES public."Orders"("OrderId");

ALTER TABLE public."OrderItems"
  ADD COLUMN IF NOT EXISTS "SplitFromItemId" INTEGER NULL REFERENCES public."OrderItems"("OrderItemId"),
  ADD COLUMN IF NOT EXISTS "CookingStartedAt" TIMESTAMPTZ NULL,
  ADD COLUMN IF NOT EXISTS "ReadyAt" TIMESTAMPTZ NULL,
  ADD COLUMN IF NOT EXISTS "ServedAt" TIMESTAMPTZ NULL,
  ADD COLUMN IF NOT EXISTS "ItemStatus" INTEGER NOT NULL DEFAULT 0;

ALTER TABLE public."MenuCategories"
  ADD COLUMN IF NOT EXISTS "TargetPrepMinutes" INTEGER NOT NULL DEFAULT 15;

ALTER TABLE public."MenuItems"
  ADD COLUMN IF NOT EXISTS "TargetPrepMinutes" INTEGER NULL;

-- 3. ServiceRecoveries: ghi nhận bồi hoàn món chậm
CREATE TABLE IF NOT EXISTS public."ServiceRecoveries" (
  "RecoveryId" SERIAL PRIMARY KEY,
  "OrderId" INTEGER NOT NULL REFERENCES public."Orders"("OrderId") ON DELETE CASCADE,
  "OrderItemId" INTEGER NULL REFERENCES public."OrderItems"("OrderItemId") ON DELETE SET NULL,
  "RecoveryType" TEXT NOT NULL, -- URGE | CANCEL_NO_PENALTY | DISCOUNT_PCT
  "DiscountPercent" NUMERIC(5,2) NOT NULL DEFAULT 0,
  "Reason" TEXT NOT NULL DEFAULT '',
  "ApprovedBy" INTEGER NULL REFERENCES public."Accounts"("AccountId"),
  "CreatedBy" INTEGER NOT NULL REFERENCES public."Accounts"("AccountId"),
  "CreatedAt" TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- 4. RestaurantAssets & DamageReports: quản lý hư hại tài sản
CREATE TABLE IF NOT EXISTS public."RestaurantAssets" (
  "AssetId" SERIAL PRIMARY KEY,
  "BranchId" INTEGER NOT NULL REFERENCES public."Branches"("BranchId") ON DELETE CASCADE,
  "Name" TEXT NOT NULL,
  "Category" TEXT NOT NULL DEFAULT 'Dụng cụ ăn uống',
  "UnitCost" NUMERIC(12,2) NOT NULL DEFAULT 0,
  "Quantity" INTEGER NOT NULL DEFAULT 0,
  "Status" INTEGER NOT NULL DEFAULT 1,
  "CreatedAt" TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS public."DamageReports" (
  "ReportId" SERIAL PRIMARY KEY,
  "BranchId" INTEGER NOT NULL REFERENCES public."Branches"("BranchId") ON DELETE CASCADE,
  "AssetId" INTEGER NULL REFERENCES public."RestaurantAssets"("AssetId") ON DELETE SET NULL,
  "AssetName" TEXT NOT NULL,
  "TableId" INTEGER NULL REFERENCES public."DiningTables"("TableId") ON DELETE SET NULL,
  "OrderId" INTEGER NULL REFERENCES public."Orders"("OrderId") ON DELETE SET NULL,
  "Quantity" INTEGER NOT NULL DEFAULT 1,
  "UnitCost" NUMERIC(12,2) NOT NULL DEFAULT 0,
  "Amount" NUMERIC(12,2) NOT NULL DEFAULT 0,
  "Cause" TEXT NOT NULL DEFAULT 'CUSTOMER', -- CUSTOMER | STAFF | RESTAURANT
  "ResponsibleParty" TEXT NOT NULL DEFAULT 'CUSTOMER',
  "Note" TEXT NULL,
  "PhotoUrl" TEXT NULL,
  "Status" TEXT NOT NULL DEFAULT 'PENDING', -- PENDING | APPROVED | REJECTED | BILLED
  "ReportedBy" INTEGER NOT NULL REFERENCES public."Accounts"("AccountId"),
  "ApprovedBy" INTEGER NULL REFERENCES public."Accounts"("AccountId"),
  "ReviewNote" TEXT NULL,
  "CreatedAt" TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  "ReviewedAt" TIMESTAMPTZ NULL
);

ALTER TABLE public."ActionLogs"
  ALTER COLUMN "IsFlagged" SET DEFAULT FALSE;

-- 5. RPC chuyển bàn nguyên tử với khóa dòng FOR UPDATE
CREATE OR REPLACE FUNCTION public.transfer_table(
  p_order_id INTEGER,
  p_from_table INTEGER,
  p_to_table INTEGER,
  p_account_id INTEGER,
  p_reason TEXT DEFAULT ''
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
DECLARE
  v_order RECORD;
  v_from RECORD;
  v_to RECORD;
  v_open_other INTEGER;
BEGIN
  IF p_from_table = p_to_table THEN
    RAISE EXCEPTION 'Bàn nguồn và bàn đích trùng nhau';
  END IF;

  SELECT * INTO v_order FROM public."Orders" WHERE "OrderId" = p_order_id FOR UPDATE;
  IF NOT FOUND OR v_order."Status" <> 0 THEN
    RAISE EXCEPTION 'Đơn hàng không ở trạng thái đang mở';
  END IF;
  IF v_order."TableId" <> p_from_table THEN
    RAISE EXCEPTION 'Đơn hàng không nằm ở bàn nguồn chỉ định';
  END IF;

  -- Khóa 2 bàn theo thứ tự ID để tránh deadlock
  IF p_from_table < p_to_table THEN
    SELECT * INTO v_from FROM public."DiningTables" WHERE "TableId" = p_from_table FOR UPDATE;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Không tìm thấy bàn nguồn';
    END IF;
    SELECT * INTO v_to   FROM public."DiningTables" WHERE "TableId" = p_to_table   FOR UPDATE;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Không tìm thấy bàn đích';
    END IF;
  ELSE
    SELECT * INTO v_to   FROM public."DiningTables" WHERE "TableId" = p_to_table   FOR UPDATE;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Không tìm thấy bàn đích';
    END IF;
    SELECT * INTO v_from FROM public."DiningTables" WHERE "TableId" = p_from_table FOR UPDATE;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Không tìm thấy bàn nguồn';
    END IF;
  END IF;

  IF v_to."IsActive" = FALSE OR v_to."Status" <> 0 THEN
    RAISE EXCEPTION 'Bàn đích không trống hoặc đã tạm ngưng';
  END IF;
  IF v_from."BranchId" <> v_to."BranchId" THEN
    RAISE EXCEPTION 'Không thể chuyển bàn khác chi nhánh';
  END IF;

  SELECT COUNT(*) INTO v_open_other
  FROM public."Orders"
  WHERE "TableId" = p_to_table AND "Status" = 0 AND "OrderId" <> p_order_id;
  IF v_open_other > 0 THEN
    RAISE EXCEPTION 'Bàn đích đang có đơn hàng mở';
  END IF;

  UPDATE public."Orders" SET "TableId" = p_to_table WHERE "OrderId" = p_order_id;
  UPDATE public."DiningTables" SET "Status" = 1 WHERE "TableId" = p_to_table;

  IF NOT EXISTS (
    SELECT 1 FROM public."Orders" WHERE "TableId" = p_from_table AND "Status" = 0
  ) THEN
    UPDATE public."DiningTables" SET "Status" = 0 WHERE "TableId" = p_from_table;
  END IF;

  UPDATE public."OrderTables"
  SET "TableId" = p_to_table
  WHERE "OrderId" = p_order_id AND "TableId" = p_from_table AND "LeftAt" IS NULL;

  INSERT INTO public."ActionLogs"("AccountId", "OrderId", "ActionType", "Description", "Timestamp", "IsFlagged")
  VALUES (
    p_account_id,
    p_order_id,
    30,
    jsonb_build_object('action', 'TRANSFER', 'fromTableId', p_from_table, 'toTableId', p_to_table, 'reason', COALESCE(p_reason, ''))::TEXT,
    NOW(),
    FALSE
  );

  RETURN jsonb_build_object('orderId', p_order_id, 'fromTableId', p_from_table, 'toTableId', p_to_table);
END;
$$;

-- 6. RPC gộp đơn nguyên tử
CREATE OR REPLACE FUNCTION public.merge_orders(
  p_target_order INTEGER,
  p_source_order INTEGER,
  p_account_id INTEGER
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
DECLARE
  v_target RECORD;
  v_source RECORD;
BEGIN
  IF p_target_order = p_source_order THEN
    RAISE EXCEPTION 'Không thể gộp cùng một đơn hàng';
  END IF;

  IF p_target_order < p_source_order THEN
    SELECT * INTO v_target FROM public."Orders" WHERE "OrderId" = p_target_order FOR UPDATE;
    SELECT * INTO v_source FROM public."Orders" WHERE "OrderId" = p_source_order FOR UPDATE;
  ELSE
    SELECT * INTO v_source FROM public."Orders" WHERE "OrderId" = p_source_order FOR UPDATE;
    SELECT * INTO v_target FROM public."Orders" WHERE "OrderId" = p_target_order FOR UPDATE;
  END IF;

  IF v_target."Status" <> 0 OR v_source."Status" <> 0 THEN
    RAISE EXCEPTION 'Cả hai đơn phải đang mở để thực hiện gộp';
  END IF;

  UPDATE public."OrderItems"
  SET "OrderId" = p_target_order
  WHERE "OrderId" = p_source_order AND COALESCE("IsDeleted", FALSE) = FALSE;

  UPDATE public."Orders"
  SET "Status" = 3,
      "MergedIntoOrderId" = p_target_order,
      "ClosedAt" = NOW()
  WHERE "OrderId" = p_source_order;

  UPDATE public."Orders"
  SET "OpenedAt" = LEAST(v_target."OpenedAt", v_source."OpenedAt")
  WHERE "OrderId" = p_target_order;

  INSERT INTO public."OrderTables"("OrderId", "TableId", "IsPrimary")
  VALUES (p_target_order, v_source."TableId", FALSE)
  ON CONFLICT DO NOTHING;

  INSERT INTO public."ActionLogs"("AccountId", "OrderId", "ActionType", "Description", "Timestamp", "IsFlagged")
  VALUES (
    p_account_id,
    p_target_order,
    31,
    jsonb_build_object('action', 'MERGE', 'targetOrderId', p_target_order, 'sourceOrderId', p_source_order, 'sourceTableId', v_source."TableId")::TEXT,
    NOW(),
    FALSE
  );

  RETURN jsonb_build_object('targetOrderId', p_target_order, 'sourceOrderId', p_source_order);
END;
$$;

-- 7. RPC tách đơn nguyên tử
CREATE OR REPLACE FUNCTION public.split_order(
  p_source_order INTEGER,
  p_target_table INTEGER,
  p_items JSONB,
  p_account_id INTEGER
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
DECLARE
  v_source RECORD;
  v_target_order_id INTEGER;
  v_elem JSONB;
  v_item RECORD;
  v_move_qty INTEGER;
BEGIN
  SELECT * INTO v_source FROM public."Orders" WHERE "OrderId" = p_source_order FOR UPDATE;
  IF NOT FOUND OR v_source."Status" <> 0 THEN
    RAISE EXCEPTION 'Đơn nguồn không hợp lệ hoặc đã đóng';
  END IF;
  IF v_source."TableId" = p_target_table THEN
    RAISE EXCEPTION 'Vui lòng chọn bàn khác bàn chính của đơn nguồn để tách';
  END IF;

  SELECT "OrderId" INTO v_target_order_id
  FROM public."Orders"
  WHERE "TableId" = p_target_table AND "Status" = 0
  ORDER BY "OpenedAt" DESC
  LIMIT 1
  FOR UPDATE;

  IF v_target_order_id IS NULL THEN
    INSERT INTO public."Orders"("TableId", "AccountId", "Status", "OpenedAt", "Note")
    VALUES (p_target_table, p_account_id, 0, NOW(), '')
    RETURNING "OrderId" INTO v_target_order_id;
    UPDATE public."DiningTables" SET "Status" = 1 WHERE "TableId" = p_target_table;
  END IF;

  FOR v_elem IN SELECT * FROM jsonb_array_elements(p_items) LOOP
    SELECT * INTO v_item
    FROM public."OrderItems"
    WHERE "OrderItemId" = (v_elem->>'order_item_id')::INTEGER
      AND "OrderId" = p_source_order
      AND COALESCE("IsDeleted", FALSE) = FALSE
    FOR UPDATE;

    IF FOUND THEN
      v_move_qty := LEAST(v_item."Quantity", GREATEST(1, (v_elem->>'qty')::INTEGER));
      IF v_move_qty >= v_item."Quantity" THEN
        UPDATE public."OrderItems"
        SET "OrderId" = v_target_order_id
        WHERE "OrderItemId" = v_item."OrderItemId";
      ELSE
        UPDATE public."OrderItems"
        SET "Quantity" = v_item."Quantity" - v_move_qty
        WHERE "OrderItemId" = v_item."OrderItemId";

        INSERT INTO public."OrderItems"("OrderId", "ItemId", "Quantity", "UnitPrice", "Note", "AddedAt", "IsDeleted", "SplitFromItemId")
        VALUES (v_target_order_id, v_item."ItemId", v_move_qty, v_item."UnitPrice", v_item."Note", v_item."AddedAt", FALSE, v_item."OrderItemId");
      END IF;
    END IF;
  END LOOP;

  UPDATE public."OrderTables"
  SET "LeftAt" = NOW()
  WHERE "OrderId" = p_source_order AND "TableId" = p_target_table AND "LeftAt" IS NULL;

  INSERT INTO public."ActionLogs"("AccountId", "OrderId", "ActionType", "Description", "Timestamp", "IsFlagged")
  VALUES (
    p_account_id,
    p_source_order,
    32,
    jsonb_build_object('action', 'SPLIT', 'sourceOrderId', p_source_order, 'targetOrderId', v_target_order_id, 'targetTableId', p_target_table)::TEXT,
    NOW(),
    FALSE
  );

  RETURN jsonb_build_object('sourceOrderId', p_source_order, 'targetOrderId', v_target_order_id);
END;
$$;
