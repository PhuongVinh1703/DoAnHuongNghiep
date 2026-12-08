-- =============================================================================
-- Migration: Enterprise POS Integrity, Constraints, Atomic Checkout & Damage RPC
-- Bao phủ: TASK-01, TASK-02, TASK-03, TASK-04
-- Ngày tạo: 2026-12-08
-- An toàn chạy lại nhiều lần (idempotent), bảo vệ dữ liệu hiện có.
-- =============================================================================

-- =============================================================================
-- TASK-01: Ràng buộc toàn vẹn, Khóa ngoại & Dọn cột thừa EF Core
-- =============================================================================

-- 1. Bổ sung các cột còn thiếu
ALTER TABLE public."Alerts"
  ADD COLUMN IF NOT EXISTS "ResolvedBy" INTEGER REFERENCES public."Accounts"("AccountId") ON DELETE SET NULL;

ALTER TABLE public."Reservations"
  ADD COLUMN IF NOT EXISTS "AssignedTableId" INTEGER REFERENCES public."DiningTables"("TableId") ON DELETE SET NULL;

-- Backfill AssignedTableId từ ManagerNote dạng [TABLE:id|name] nếu hợp lệ
UPDATE public."Reservations" r
SET "AssignedTableId" = dt."TableId"
FROM public."DiningTables" dt
WHERE r."AssignedTableId" IS NULL
  AND COALESCE(r."ManagerNote", '') ~ '\[TABLE:[0-9]+\|[^\]]+\]'
  AND (regexp_match(r."ManagerNote", '\[TABLE:([0-9]+)\|'))[1]::INTEGER = dt."TableId";

-- 2. Đảm bảo các cột trạng thái có cấu trúc (phòng trường hợp chạy độc lập)
ALTER TABLE public."Orders"
  ADD COLUMN IF NOT EXISTS "IsKitchenReady" BOOLEAN NOT NULL DEFAULT FALSE,
  ADD COLUMN IF NOT EXISTS "IsPaymentRequested" BOOLEAN NOT NULL DEFAULT FALSE,
  ADD COLUMN IF NOT EXISTS "SlaCompPercent" NUMERIC(5,2) NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS "CustomerPhone" TEXT NULL,
  ADD COLUMN IF NOT EXISTS "MergeSplitCount" INTEGER NOT NULL DEFAULT 0;

ALTER TABLE public."OrderItems"
  ADD COLUMN IF NOT EXISTS "IsUrged" BOOLEAN NOT NULL DEFAULT FALSE,
  ADD COLUMN IF NOT EXISTS "IsDamageFee" BOOLEAN NOT NULL DEFAULT FALSE;

-- 3. Dọn bỏ 2 cột rác do EF Core tạo ra (đã xác minh Mobile App không tham chiếu)
ALTER TABLE public."Orders" DROP COLUMN IF EXISTS "DiningTableTableId";
ALTER TABLE public."Invoices" DROP COLUMN IF EXISTS "DiningTableTableId";

-- 4. Khóa ngoại cho DiscountCampaigns(BranchId) & CHECK (UsedCount <= UsageLimit)
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint WHERE conname = 'fk_discountcampaigns_branches'
  ) THEN
    -- Dọn BranchId không tồn tại trước khi gắn FK
    UPDATE public."DiscountCampaigns" dc
    SET "BranchId" = NULL
    WHERE "BranchId" IS NOT NULL
      AND NOT EXISTS (
        SELECT 1 FROM public."Branches" b WHERE b."BranchId" = dc."BranchId"
      );

    ALTER TABLE public."DiscountCampaigns"
      ADD CONSTRAINT fk_discountcampaigns_branches
      FOREIGN KEY ("BranchId") REFERENCES public."Branches"("BranchId") ON DELETE SET NULL;
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint WHERE conname = 'chk_discountcampaigns_usage_limit'
  ) THEN
    UPDATE public."DiscountCampaigns"
    SET "UsedCount" = "UsageLimit"
    WHERE "UsageLimit" IS NOT NULL AND "UsageLimit" > 0 AND "UsedCount" > "UsageLimit";

    ALTER TABLE public."DiscountCampaigns"
      ADD CONSTRAINT chk_discountcampaigns_usage_limit
      CHECK ("UsageLimit" IS NULL OR "UsageLimit" <= 0 OR "UsedCount" <= "UsageLimit");
  END IF;
END $$;

-- 5. Khóa ngoại cho ActionLogs(AccountId, OrderId, InvoiceId)
DO $$
BEGIN
  UPDATE public."ActionLogs" al
  SET "OrderId" = NULL
  WHERE "OrderId" IS NOT NULL
    AND NOT EXISTS (SELECT 1 FROM public."Orders" o WHERE o."OrderId" = al."OrderId");

  UPDATE public."ActionLogs" al
  SET "InvoiceId" = NULL
  WHERE "InvoiceId" IS NOT NULL
    AND NOT EXISTS (SELECT 1 FROM public."Invoices" i WHERE i."InvoiceId" = al."InvoiceId");

  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint WHERE conname = 'fk_actionlogs_accounts'
  ) THEN
    -- Chỉ gắn FK nếu không có AccountId mồ côi
    IF NOT EXISTS (
      SELECT 1 FROM public."ActionLogs" al
      WHERE NOT EXISTS (SELECT 1 FROM public."Accounts" a WHERE a."AccountId" = al."AccountId")
    ) THEN
      ALTER TABLE public."ActionLogs"
        ADD CONSTRAINT fk_actionlogs_accounts
        FOREIGN KEY ("AccountId") REFERENCES public."Accounts"("AccountId") ON DELETE RESTRICT;
    END IF;
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint WHERE conname = 'fk_actionlogs_orders'
  ) THEN
    ALTER TABLE public."ActionLogs"
      ADD CONSTRAINT fk_actionlogs_orders
      FOREIGN KEY ("OrderId") REFERENCES public."Orders"("OrderId") ON DELETE SET NULL;
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint WHERE conname = 'fk_actionlogs_invoices'
  ) THEN
    ALTER TABLE public."ActionLogs"
      ADD CONSTRAINT fk_actionlogs_invoices
      FOREIGN KEY ("InvoiceId") REFERENCES public."Invoices"("InvoiceId") ON DELETE SET NULL;
  END IF;
END $$;

-- 6. UNIQUE INDEX chống trùng lặp dữ liệu (bọc kiểm tra an toàn nếu DB cũ chưa sạch)
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM public."Invoices" GROUP BY "OrderId" HAVING COUNT(*) > 1
  ) THEN
    CREATE UNIQUE INDEX IF NOT EXISTS "idx_invoices_order_id_unique"
      ON public."Invoices"("OrderId");
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM public."Accounts" GROUP BY lower(TRIM("Username")) HAVING COUNT(*) > 1
  ) THEN
    CREATE UNIQUE INDEX IF NOT EXISTS "idx_accounts_username_unique"
      ON public."Accounts"(lower(TRIM("Username")));
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM public."Customers"
    WHERE "Phone" IS NOT NULL AND TRIM("Phone") <> ''
    GROUP BY TRIM("Phone") HAVING COUNT(*) > 1
  ) THEN
    CREATE UNIQUE INDEX IF NOT EXISTS "idx_customers_phone_unique"
      ON public."Customers"(TRIM("Phone"))
      WHERE "Phone" IS NOT NULL AND TRIM("Phone") <> '';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM public."Customers" GROUP BY "SerialCode" HAVING COUNT(*) > 1
  ) THEN
    CREATE UNIQUE INDEX IF NOT EXISTS "idx_customers_serial_unique"
      ON public."Customers"("SerialCode");
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM public."CustomerVouchers" GROUP BY upper(TRIM("Code")) HAVING COUNT(*) > 1
  ) THEN
    CREATE UNIQUE INDEX IF NOT EXISTS "idx_customervouchers_code_unique"
      ON public."CustomerVouchers"(upper(TRIM("Code")));
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM public."DiscountCampaigns" GROUP BY upper(TRIM("Code")) HAVING COUNT(*) > 1
  ) THEN
    CREATE UNIQUE INDEX IF NOT EXISTS "idx_discountcampaigns_code_unique"
      ON public."DiscountCampaigns"(upper(TRIM("Code")));
  END IF;
END $$;

-- =============================================================================
-- TASK-02: RPC checkout_order nguyên tử
-- - Chống double-checkout (ORDER_ALREADY_CLOSED)
-- - Chặn phiếu hư hại đang PENDING (trừ khi p_allow_pending_damage = TRUE)
-- - Tách FoodSubtotal vs DamageFeeTotal (không giảm giá / không cộng điểm trên đền bù)
-- - Đánh dấu CustomerVouchers / tăng DiscountCampaigns.UsedCount nguyên tử
-- - Đóng OrderTables & giải phóng toàn bộ bàn chính + bàn phụ đã gộp
-- =============================================================================

DROP FUNCTION IF EXISTS public.checkout_order(INTEGER, INTEGER, INTEGER, INTEGER, NUMERIC, INTEGER, TEXT, TEXT);
DROP FUNCTION IF EXISTS public.checkout_order(INTEGER, INTEGER, INTEGER, INTEGER, NUMERIC, INTEGER, TEXT, TEXT, BOOLEAN);

CREATE OR REPLACE FUNCTION public.checkout_order(
  p_order_id INTEGER,
  p_account_id INTEGER,
  p_table_id INTEGER,
  p_payment_method INTEGER,
  p_vat_percent NUMERIC DEFAULT 8,
  p_customer_id INTEGER DEFAULT NULL,
  p_voucher_code TEXT DEFAULT NULL,
  p_discount_campaign_code TEXT DEFAULT NULL,
  p_allow_pending_damage BOOLEAN DEFAULT FALSE
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_order RECORD;
  v_item RECORD;
  v_food_subtotal NUMERIC(12,2) := 0;
  v_damage_total NUMERIC(12,2) := 0;
  v_subtotal NUMERIC(12,2) := 0;
  v_discount_code VARCHAR := NULL;
  v_discount_percent NUMERIC(6,2) := 0;
  v_manual_discount NUMERIC(12,2) := 0;
  v_sla_pct NUMERIC(6,2) := 0;
  v_sla_discount NUMERIC(12,2) := 0;
  v_discount_amount NUMERIC(12,2) := 0;
  v_food_net NUMERIC(12,2) := 0;
  v_taxable NUMERIC(12,2) := 0;
  v_vat_pct NUMERIC(6,2) := GREATEST(0, COALESCE(p_vat_percent, 8));
  v_vat_amount NUMERIC(12,2) := 0;
  v_total_amount NUMERIC(12,2) := 0;
  v_voucher RECORD;
  v_campaign RECORD;
  v_invoice_id INTEGER;
  v_invoice_no VARCHAR;
  v_earned_points INTEGER := 0;
  v_customer RECORD;
  v_new_points INTEGER := 0;
  v_new_tier INTEGER := 0;
  v_now_utc TIMESTAMP WITHOUT TIME ZONE := (NOW() AT TIME ZONE 'UTC');
  v_table_ids INTEGER[];
  v_note_merged INTEGER[] := ARRAY[]::INTEGER[];
  v_tid INTEGER;
  v_effective_table_id INTEGER;
  v_raw_merged TEXT;
BEGIN
  -- 1. Khóa đơn hàng & chống double-checkout
  SELECT * INTO v_order
  FROM public."Orders"
  WHERE "OrderId" = p_order_id
  FOR UPDATE;

  IF NOT FOUND OR v_order."Status" <> 0 OR EXISTS (
    SELECT 1 FROM public."Invoices" WHERE "OrderId" = p_order_id
  ) THEN
    RAISE EXCEPTION 'ORDER_ALREADY_CLOSED: Đơn hàng đã thanh toán hoặc đã đóng trước đó.';
  END IF;

  v_effective_table_id := COALESCE(v_order."TableId", p_table_id);

  -- 2. Kiểm tra báo cáo hư hại đang chờ duyệt
  IF NOT COALESCE(p_allow_pending_damage, FALSE) AND EXISTS (
    SELECT 1 FROM public."DamageReports"
    WHERE "OrderId" = p_order_id AND "Status" = 'PENDING'
  ) THEN
    RAISE EXCEPTION 'PENDING_DAMAGE_REPORT: Đơn hàng có phiếu hư hại tài sản đang chờ Quản lý duyệt.';
  END IF;

  -- 3. Tách bạch FoodSubtotal và DamageFeeTotal
  SELECT
    COALESCE(SUM(CASE
      WHEN COALESCE("IsDamageFee", FALSE) = FALSE
       AND COALESCE("Note", '') NOT LIKE '%[DAMAGE_FEE]%'
      THEN "Quantity" * "UnitPrice" ELSE 0 END), 0),
    COALESCE(SUM(CASE
      WHEN COALESCE("IsDamageFee", FALSE) = TRUE
        OR COALESCE("Note", '') LIKE '%[DAMAGE_FEE]%'
      THEN "Quantity" * "UnitPrice" ELSE 0 END), 0)
  INTO v_food_subtotal, v_damage_total
  FROM public."OrderItems"
  WHERE "OrderId" = p_order_id
    AND COALESCE("IsDeleted", FALSE) = FALSE;

  v_subtotal := v_food_subtotal + v_damage_total;
  IF v_subtotal <= 0 THEN
    RAISE EXCEPTION 'Đơn hàng chưa có món hoặc giá trị thanh toán hợp lệ.';
  END IF;

  -- 4. Áp dụng Voucher / Campaign / SLA Comp CHỈ trên v_food_subtotal
  IF COALESCE(TRIM(p_voucher_code), '') <> '' THEN
    UPDATE public."CustomerVouchers"
    SET "IsUsed" = TRUE,
        "UsedAt" = v_now_utc
    WHERE upper(TRIM("Code")) = upper(TRIM(p_voucher_code))
      AND "IsUsed" = FALSE
      AND ("ExpiresAt" IS NULL OR "ExpiresAt" >= v_now_utc)
      AND ("CustomerId" IS NULL OR "CustomerId" = p_customer_id)
    RETURNING * INTO v_voucher;

    IF NOT FOUND THEN
      RAISE EXCEPTION 'Mã Voucher không hợp lệ, đã sử dụng, hết hạn hoặc thuộc về khách hàng khác.';
    END IF;
    IF v_food_subtotal < COALESCE(v_voucher."MinOrderAmount", 0) THEN
      RAISE EXCEPTION 'Giá trị món ăn chưa đạt mức tối thiểu của Voucher.';
    END IF;

    v_discount_code := v_voucher."Code";
    v_discount_percent := COALESCE(v_voucher."DiscountPercent", 0);
    v_manual_discount := ROUND(v_food_subtotal * v_discount_percent / 100.0, 2);
  ELSIF COALESCE(TRIM(p_discount_campaign_code), '') <> '' THEN
    UPDATE public."DiscountCampaigns"
    SET "UsedCount" = "UsedCount" + 1
    WHERE upper(TRIM("Code")) = upper(TRIM(p_discount_campaign_code))
      AND "IsActive" = TRUE
      AND ("UsageLimit" IS NULL OR "UsageLimit" <= 0 OR "UsedCount" < "UsageLimit")
    RETURNING * INTO v_campaign;

    IF NOT FOUND THEN
      RAISE EXCEPTION 'Mã khuyến mãi không tồn tại, đã hết hạn hoặc đã hết lượt sử dụng.';
    END IF;
    IF v_food_subtotal < COALESCE(v_campaign."MinOrderValue", 0) THEN
      RAISE EXCEPTION 'Giá trị món ăn chưa đạt mức tối thiểu của mã khuyến mãi.';
    END IF;

    v_discount_code := v_campaign."Code";
    v_discount_percent := COALESCE(v_campaign."DiscountPercent", 0);
    v_manual_discount := ROUND(v_food_subtotal * v_discount_percent / 100.0, 2);
    IF v_campaign."MaxDiscountAmount" IS NOT NULL
       AND v_campaign."MaxDiscountAmount" > 0
       AND v_manual_discount > v_campaign."MaxDiscountAmount" THEN
      v_manual_discount := v_campaign."MaxDiscountAmount";
    END IF;
  END IF;

  -- Trích xuất mức bồi hoàn SLA (ưu tiên cột cấu trúc, fallback tag [SLACOMP:x])
  v_sla_pct := COALESCE(v_order."SlaCompPercent", 0);
  IF v_sla_pct <= 0 AND COALESCE(v_order."Note", '') ~ '\[SLACOMP:[0-9]+(\.[0-9]+)?\]' THEN
    v_sla_pct := (regexp_match(v_order."Note", '\[SLACOMP:([0-9]+(?:\.[0-9]+)?)\]'))[1]::NUMERIC(6,2);
  END IF;
  IF v_sla_pct > 0 THEN
    v_sla_discount := ROUND(v_food_subtotal * LEAST(50, v_sla_pct) / 100.0, 2);
    IF COALESCE(v_discount_code, '') = '' THEN
      v_discount_code := 'SLA_COMP';
      v_discount_percent := v_sla_pct;
    ELSE
      v_discount_percent := LEAST(100, v_discount_percent + v_sla_pct);
    END IF;
  END IF;

  v_discount_amount := LEAST(v_food_subtotal, v_manual_discount + v_sla_discount);
  v_food_net := GREATEST(0, v_food_subtotal - v_discount_amount);
  v_taxable := v_food_net + v_damage_total;
  v_vat_amount := ROUND(v_taxable * v_vat_pct / 100.0, 2);
  v_total_amount := ROUND(v_taxable + v_vat_amount, 2);

  -- 5. Tạo hóa đơn & sao chép chi tiết
  v_invoice_no := 'INV-' || to_char(v_now_utc, 'YYYYMMDD') || '-' || LPAD(p_order_id::TEXT, 5, '0');

  INSERT INTO public."Invoices"(
    "InvoiceNo", "OrderId", "TableId", "AccountId",
    "Subtotal", "DiscountCode", "DiscountPercent", "DiscountAmount",
    "VatPercent", "VatAmount", "TotalAmount",
    "PaymentMethod", "PaidAt", "CustomerId"
  ) VALUES (
    v_invoice_no, p_order_id, v_effective_table_id, p_account_id,
    v_subtotal, v_discount_code, v_discount_percent, v_discount_amount,
    v_vat_pct, v_vat_amount, v_total_amount,
    p_payment_method, v_now_utc, p_customer_id
  )
  RETURNING "InvoiceId" INTO v_invoice_id;

  INSERT INTO public."InvoiceItems"(
    "InvoiceId", "ItemId", "ItemName", "Quantity", "UnitPrice", "Note"
  )
  SELECT
    v_invoice_id,
    oi."ItemId",
    CASE
      WHEN COALESCE(oi."IsDamageFee", FALSE) = TRUE
        OR COALESCE(oi."Note", '') LIKE '%[DAMAGE_FEE]%'
      THEN COALESCE(NULLIF(TRIM(regexp_replace(COALESCE(oi."Note", ''), '\[[^\]]+\]', '', 'g')), ''), COALESCE(mi."Name", 'Phụ thu hư hại tài sản'))
      ELSE COALESCE(mi."Name", 'Món ăn #' || oi."ItemId")
    END,
    oi."Quantity",
    oi."UnitPrice",
    oi."Note"
  FROM public."OrderItems" oi
  LEFT JOIN public."MenuItems" mi ON mi."ItemId" = oi."ItemId"
  WHERE oi."OrderId" = p_order_id
    AND COALESCE(oi."IsDeleted", FALSE) = FALSE;

  -- Đóng Order
  UPDATE public."Orders"
  SET "Status" = 1,
      "ClosedAt" = v_now_utc
  WHERE "OrderId" = p_order_id;

  -- 6. Tích điểm thành viên (CHỈ tính trên thực thu món ăn v_food_net, không cộng trên tiền đền bù)
  IF p_customer_id IS NOT NULL THEN
    v_earned_points := FLOOR(v_food_net / 100000)::INTEGER;
    IF v_earned_points > 0 THEN
      SELECT * INTO v_customer
      FROM public."Customers"
      WHERE "CustomerId" = p_customer_id
      FOR UPDATE;

      IF FOUND THEN
        v_new_points := COALESCE(v_customer."LoyaltyPoints", 0) + v_earned_points;
        v_new_tier := GREATEST(
          COALESCE(v_customer."Tier", 0),
          CASE
            WHEN v_new_points >= 2000 THEN 4
            WHEN v_new_points >= 1000 THEN 3
            WHEN v_new_points >= 500  THEN 2
            WHEN v_new_points >= 100  THEN 1
            ELSE 0
          END
        );

        UPDATE public."Customers"
        SET "LoyaltyPoints" = v_new_points,
            "Tier" = v_new_tier
        WHERE "CustomerId" = p_customer_id;

        INSERT INTO public."PointTransactions"(
          "CustomerId", "InvoiceId", "PointDelta", "Note", "CreatedAt"
        ) VALUES (
          p_customer_id, v_invoice_id, v_earned_points,
          'Tích điểm hóa đơn ' || v_invoice_no, v_now_utc
        );
      END IF;
    END IF;
  END IF;

  -- 7. Đóng toàn bộ OrderTables & giải phóng bàn chính + tất cả bàn phụ đã gộp
  IF COALESCE(v_order."Note", '') ~ '\[MERGED_TABLES:[0-9,]+\]' THEN
    v_raw_merged := (regexp_match(v_order."Note", '\[MERGED_TABLES:([0-9,]+)\]'))[1];
    SELECT COALESCE(array_agg(DISTINCT val::INTEGER), ARRAY[]::INTEGER[])
    INTO v_note_merged
    FROM unnest(string_to_array(v_raw_merged, ',')) AS val
    WHERE val ~ '^[0-9]+$';
  END IF;

  SELECT COALESCE(array_agg(DISTINCT tid), ARRAY[]::INTEGER[])
  INTO v_table_ids
  FROM (
    SELECT v_effective_table_id AS tid
    UNION ALL
    SELECT ot."TableId" AS tid
    FROM public."OrderTables" ot
    WHERE ot."OrderId" = p_order_id AND ot."LeftAt" IS NULL
    UNION ALL
    SELECT unnest(v_note_merged) AS tid
  ) t
  WHERE tid IS NOT NULL;

  UPDATE public."OrderTables"
  SET "LeftAt" = NOW()
  WHERE "OrderId" = p_order_id AND "LeftAt" IS NULL;

  IF v_table_ids IS NOT NULL THEN
    FOREACH v_tid IN ARRAY v_table_ids LOOP
      IF NOT EXISTS (
        SELECT 1
        FROM public."Orders" o
        WHERE o."TableId" = v_tid
          AND o."Status" = 0
          AND o."OrderId" <> p_order_id
      ) THEN
        UPDATE public."DiningTables"
        SET "Status" = 0
        WHERE "TableId" = v_tid AND "Status" <> 2;
      END IF;
    END LOOP;
  END IF;

  RETURN jsonb_build_object(
    'invoiceId', v_invoice_id,
    'invoiceNo', v_invoice_no,
    'totalAmount', v_total_amount,
    'earnedPoints', v_earned_points,
    'foodSubtotal', v_food_subtotal,
    'damageFeeTotal', v_damage_total,
    'discountAmount', v_discount_amount,
    'vatAmount', v_vat_amount
  );
END;
$$;

-- =============================================================================
-- TASK-03: Hoàn thiện transfer_table, merge_orders, split_order
-- - Chặn bàn Status = 2 (Reserved) / IsActive = FALSE
-- - Chặn vòng lặp MergedIntoOrderId
-- - Bảo toàn ItemStatus / timestamps / IsUrged / SplitFromItemId khi tách 1 phần món
-- - Tăng MergeSplitCount & gắn ActionLogs.IsFlagged khi >= 3
-- =============================================================================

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
SET search_path = public
AS $$
DECLARE
  v_order RECORD;
  v_from RECORD;
  v_to RECORD;
  v_open_other INTEGER;
  v_ms_count INTEGER;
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

  IF p_from_table < p_to_table THEN
    SELECT * INTO v_from FROM public."DiningTables" WHERE "TableId" = p_from_table FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Không tìm thấy bàn nguồn'; END IF;
    SELECT * INTO v_to   FROM public."DiningTables" WHERE "TableId" = p_to_table   FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Không tìm thấy bàn đích'; END IF;
  ELSE
    SELECT * INTO v_to   FROM public."DiningTables" WHERE "TableId" = p_to_table   FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Không tìm thấy bàn đích'; END IF;
    SELECT * INTO v_from FROM public."DiningTables" WHERE "TableId" = p_from_table FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Không tìm thấy bàn nguồn'; END IF;
  END IF;

  IF v_to."IsActive" = FALSE OR v_to."Status" = 2 OR v_to."Status" <> 0 THEN
    RAISE EXCEPTION 'Bàn đích không trống, đang giữ chỗ đặt trước hoặc đã tạm ngưng';
  END IF;
  IF v_from."BranchId" IS DISTINCT FROM v_to."BranchId" THEN
    RAISE EXCEPTION 'Không thể chuyển bàn khác chi nhánh';
  END IF;

  SELECT COUNT(*) INTO v_open_other
  FROM public."Orders"
  WHERE "TableId" = p_to_table AND "Status" = 0 AND "OrderId" <> p_order_id;
  IF v_open_other > 0 THEN
    RAISE EXCEPTION 'Bàn đích đang có đơn hàng mở';
  END IF;

  v_ms_count := COALESCE(v_order."MergeSplitCount", 0) + 1;

  UPDATE public."Orders"
  SET "TableId" = p_to_table,
      "MergeSplitCount" = v_ms_count
  WHERE "OrderId" = p_order_id;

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
    jsonb_build_object(
      'action', 'TRANSFER',
      'fromTableId', p_from_table,
      'toTableId', p_to_table,
      'reason', COALESCE(p_reason, ''),
      'mergeSplitCount', v_ms_count
    )::TEXT,
    (NOW() AT TIME ZONE 'UTC'),
    (v_ms_count >= 3)
  );

  RETURN jsonb_build_object('orderId', p_order_id, 'fromTableId', p_from_table, 'toTableId', p_to_table);
END;
$$;

CREATE OR REPLACE FUNCTION public.merge_orders(
  p_target_order INTEGER,
  p_source_order INTEGER,
  p_account_id INTEGER
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_target RECORD;
  v_source RECORD;
  v_target_tbl RECORD;
  v_source_tbl RECORD;
  v_ms_count INTEGER;
BEGIN
  IF p_target_order = p_source_order THEN
    RAISE EXCEPTION 'Không thể gộp cùng một đơn hàng';
  END IF;

  IF p_target_order < p_source_order THEN
    SELECT * INTO v_target FROM public."Orders" WHERE "OrderId" = p_target_order FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Không tìm thấy đơn chính'; END IF;
    SELECT * INTO v_source FROM public."Orders" WHERE "OrderId" = p_source_order FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Không tìm thấy đơn phụ'; END IF;
  ELSE
    SELECT * INTO v_source FROM public."Orders" WHERE "OrderId" = p_source_order FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Không tìm thấy đơn phụ'; END IF;
    SELECT * INTO v_target FROM public."Orders" WHERE "OrderId" = p_target_order FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Không tìm thấy đơn chính'; END IF;
  END IF;

  IF v_target."Status" <> 0 OR v_source."Status" <> 0 THEN
    RAISE EXCEPTION 'Cả hai đơn phải đang mở để thực hiện gộp';
  END IF;

  -- Chặn vòng lặp MergedIntoOrderId
  IF v_target."MergedIntoOrderId" IS NOT NULL OR v_source."MergedIntoOrderId" IS NOT NULL THEN
    RAISE EXCEPTION 'Không thể gộp đơn đã từng được gộp vào đơn khác';
  END IF;

  SELECT * INTO v_target_tbl FROM public."DiningTables" WHERE "TableId" = v_target."TableId";
  SELECT * INTO v_source_tbl FROM public."DiningTables" WHERE "TableId" = v_source."TableId";
  IF COALESCE(v_target_tbl."IsActive", FALSE) = FALSE OR COALESCE(v_source_tbl."IsActive", FALSE) = FALSE THEN
    RAISE EXCEPTION 'Không thể gộp với bàn đã tạm ẩn';
  END IF;
  IF v_target_tbl."Status" = 2 OR v_source_tbl."Status" = 2 THEN
    RAISE EXCEPTION 'Không thể gộp bàn đang ở trạng thái Giữ chỗ (Reserved)';
  END IF;

  UPDATE public."OrderItems"
  SET "OrderId" = p_target_order
  WHERE "OrderId" = p_source_order AND COALESCE("IsDeleted", FALSE) = FALSE;

  UPDATE public."Orders"
  SET "Status" = 2,
      "MergedIntoOrderId" = p_target_order,
      "ClosedAt" = (NOW() AT TIME ZONE 'UTC')
  WHERE "OrderId" = p_source_order;

  v_ms_count := COALESCE(v_target."MergeSplitCount", 0) + 1;

  UPDATE public."Orders"
  SET "OpenedAt" = LEAST(v_target."OpenedAt", v_source."OpenedAt"),
      "MergeSplitCount" = v_ms_count
  WHERE "OrderId" = p_target_order;

  IF NOT EXISTS (
    SELECT 1 FROM public."OrderTables"
    WHERE "OrderId" = p_target_order AND "TableId" = v_target."TableId" AND "LeftAt" IS NULL
  ) THEN
    INSERT INTO public."OrderTables"("OrderId", "TableId", "IsPrimary")
    VALUES (p_target_order, v_target."TableId", TRUE);
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM public."OrderTables"
    WHERE "OrderId" = p_target_order AND "TableId" = v_source."TableId" AND "LeftAt" IS NULL
  ) THEN
    INSERT INTO public."OrderTables"("OrderId", "TableId", "IsPrimary")
    VALUES (p_target_order, v_source."TableId", FALSE);
  END IF;

  UPDATE public."DiningTables" SET "Status" = 1 WHERE "TableId" = v_source."TableId";

  INSERT INTO public."ActionLogs"("AccountId", "OrderId", "ActionType", "Description", "Timestamp", "IsFlagged")
  VALUES (
    p_account_id,
    p_target_order,
    31,
    jsonb_build_object(
      'action', 'MERGE',
      'targetOrderId', p_target_order,
      'sourceOrderId', p_source_order,
      'sourceTableId', v_source."TableId",
      'mergeSplitCount', v_ms_count
    )::TEXT,
    (NOW() AT TIME ZONE 'UTC'),
    (v_ms_count >= 3)
  );

  RETURN jsonb_build_object('targetOrderId', p_target_order, 'sourceOrderId', p_source_order);
END;
$$;

CREATE OR REPLACE FUNCTION public.split_order(
  p_source_order INTEGER,
  p_target_table INTEGER,
  p_items JSONB,
  p_account_id INTEGER
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_source RECORD;
  v_target_tbl RECORD;
  v_target_order_id INTEGER;
  v_elem JSONB;
  v_item RECORD;
  v_move_qty INTEGER;
  v_ms_count INTEGER;
BEGIN
  SELECT * INTO v_source FROM public."Orders" WHERE "OrderId" = p_source_order FOR UPDATE;
  IF NOT FOUND OR v_source."Status" <> 0 THEN
    RAISE EXCEPTION 'Đơn nguồn không hợp lệ hoặc đã đóng';
  END IF;
  IF v_source."TableId" = p_target_table THEN
    RAISE EXCEPTION 'Vui lòng chọn bàn khác bàn chính của đơn nguồn để tách';
  END IF;

  SELECT * INTO v_target_tbl FROM public."DiningTables" WHERE "TableId" = p_target_table FOR UPDATE;
  IF NOT FOUND OR v_target_tbl."IsActive" = FALSE OR v_target_tbl."Status" = 2 THEN
    RAISE EXCEPTION 'Bàn đích đang giữ chỗ đặt trước hoặc đã tạm ngưng';
  END IF;

  SELECT "OrderId" INTO v_target_order_id
  FROM public."Orders"
  WHERE "TableId" = p_target_table AND "Status" = 0
  ORDER BY "OpenedAt" DESC
  LIMIT 1
  FOR UPDATE;

  IF v_target_order_id IS NULL THEN
    INSERT INTO public."Orders"("TableId", "AccountId", "Status", "OpenedAt", "Note", "MergeSplitCount")
    VALUES (p_target_table, p_account_id, 0, (NOW() AT TIME ZONE 'UTC'), '', 1)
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

        -- Bảo toàn toàn bộ trạng thái KDS & thời gian chế biến khi tách 1 phần món
        INSERT INTO public."OrderItems"(
          "OrderId", "ItemId", "Quantity", "UnitPrice", "Note", "AddedAt", "IsDeleted",
          "SplitFromItemId", "ItemStatus", "CookingStartedAt", "ReadyAt", "ServedAt",
          "IsUrged", "IsDamageFee"
        ) VALUES (
          v_target_order_id, v_item."ItemId", v_move_qty, v_item."UnitPrice", v_item."Note",
          v_item."AddedAt", FALSE, v_item."OrderItemId",
          COALESCE(v_item."ItemStatus", 0), v_item."CookingStartedAt",
          v_item."ReadyAt", v_item."ServedAt",
          COALESCE(v_item."IsUrged", FALSE), COALESCE(v_item."IsDamageFee", FALSE)
        );
      END IF;
    END IF;
  END LOOP;

  UPDATE public."OrderTables"
  SET "LeftAt" = NOW()
  WHERE "OrderId" = p_source_order AND "TableId" = p_target_table AND "LeftAt" IS NULL;

  v_ms_count := COALESCE(v_source."MergeSplitCount", 0) + 1;
  UPDATE public."Orders"
  SET "MergeSplitCount" = v_ms_count
  WHERE "OrderId" = p_source_order;

  INSERT INTO public."ActionLogs"("AccountId", "OrderId", "ActionType", "Description", "Timestamp", "IsFlagged")
  VALUES (
    p_account_id,
    p_source_order,
    32,
    jsonb_build_object(
      'action', 'SPLIT',
      'sourceOrderId', p_source_order,
      'targetOrderId', v_target_order_id,
      'targetTableId', p_target_table,
      'mergeSplitCount', v_ms_count
    )::TEXT,
    (NOW() AT TIME ZONE 'UTC'),
    (v_ms_count >= 3)
  );

  RETURN jsonb_build_object('sourceOrderId', p_source_order, 'targetOrderId', v_target_order_id);
END;
$$;

-- =============================================================================
-- TASK-04: RPC review_damage_report nguyên tử (chống duyệt trùng trừ kho 2 lần)
-- =============================================================================

DROP FUNCTION IF EXISTS public.review_damage_report(INTEGER, INTEGER, TEXT, TEXT);

CREATE OR REPLACE FUNCTION public.review_damage_report(
  p_report_id INTEGER,
  p_approver_id INTEGER,
  p_status TEXT,
  p_review_note TEXT DEFAULT ''
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_rep RECORD;
  v_next_status TEXT := upper(TRIM(COALESCE(p_status, '')));
  v_damage_item_id INTEGER;
  v_first_cat_id INTEGER;
  v_order_status INTEGER;
  v_final_status TEXT;
  v_dmg_tag TEXT := '[DMG_ID:' || p_report_id || ']';
BEGIN
  IF v_next_status NOT IN ('APPROVED', 'REJECTED') THEN
    RAISE EXCEPTION 'Trạng thái duyệt không hợp lệ (chỉ chấp nhận APPROVED hoặc REJECTED)';
  END IF;

  SELECT * INTO v_rep
  FROM public."DamageReports"
  WHERE "ReportId" = p_report_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Không tìm thấy báo cáo hư hại tài sản #%', p_report_id;
  END IF;

  IF v_rep."Status" <> 'PENDING' THEN
    RAISE EXCEPTION 'REPORT_ALREADY_REVIEWED: Báo cáo hư hại #% đã được xử lý trước đó.', p_report_id;
  END IF;

  v_final_status := v_next_status;

  IF v_next_status = 'APPROVED' THEN
    -- Trừ tồn kho tài sản đúng 1 lần
    IF v_rep."AssetId" IS NOT NULL THEN
      UPDATE public."RestaurantAssets"
      SET "Quantity" = GREATEST(0, "Quantity" - COALESCE(v_rep."Quantity", 1))
      WHERE "AssetId" = v_rep."AssetId";
    END IF;

    -- Nếu khách làm vỡ và có đơn mở -> tự động chèn 1 dòng phụ thu IsDamageFee = TRUE
    IF upper(COALESCE(v_rep."ResponsibleParty", '')) = 'CUSTOMER' AND v_rep."OrderId" IS NOT NULL THEN
      SELECT "Status" INTO v_order_status
      FROM public."Orders"
      WHERE "OrderId" = v_rep."OrderId"
      FOR UPDATE;

      IF v_order_status = 0 AND NOT EXISTS (
        SELECT 1 FROM public."OrderItems"
        WHERE "OrderId" = v_rep."OrderId"
          AND COALESCE("IsDeleted", FALSE) = FALSE
          AND COALESCE("Note", '') LIKE '%' || v_dmg_tag || '%'
      ) THEN
        SELECT "ItemId" INTO v_damage_item_id
        FROM public."MenuItems"
        WHERE "Name" = 'Phụ thu đền bù tài sản'
        LIMIT 1;

        IF v_damage_item_id IS NULL THEN
          SELECT "CategoryId" INTO v_first_cat_id
          FROM public."MenuCategories"
          ORDER BY "CategoryId" ASC
          LIMIT 1;

          INSERT INTO public."MenuItems"(
            "CategoryId", "Name", "Description", "Price", "Emoji", "IsAvailable", "CreatedAt"
          ) VALUES (
            v_first_cat_id,
            'Phụ thu đền bù tài sản',
            'Khoản phụ thu đền bù hư hại tài sản tại bàn',
            1000,
            '💥',
            FALSE,
            (NOW() AT TIME ZONE 'UTC')
          )
          RETURNING "ItemId" INTO v_damage_item_id;
        END IF;

        INSERT INTO public."OrderItems"(
          "OrderId", "ItemId", "Quantity", "UnitPrice", "Note",
          "AddedAt", "IsDeleted", "ItemStatus", "IsDamageFee"
        ) VALUES (
          v_rep."OrderId",
          v_damage_item_id,
          COALESCE(v_rep."Quantity", 1),
          COALESCE(v_rep."UnitCost", 0),
          'Đền bù: ' || v_rep."AssetName" || ' [DAMAGE_FEE] [DONE] ' || v_dmg_tag,
          (NOW() AT TIME ZONE 'UTC'),
          FALSE,
          3,
          TRUE
        );

        v_final_status := 'BILLED';
      END IF;
    END IF;
  ELSE
    -- REJECTED: xóa mềm mọi dòng phụ thu gắn với report này nếu có
    IF v_rep."OrderId" IS NOT NULL THEN
      UPDATE public."OrderItems"
      SET "IsDeleted" = TRUE
      WHERE "OrderId" = v_rep."OrderId"
        AND COALESCE("IsDeleted", FALSE) = FALSE
        AND (
          COALESCE("Note", '') LIKE '%' || v_dmg_tag || '%'
          OR (COALESCE("IsDamageFee", FALSE) = TRUE AND COALESCE("Note", '') LIKE '%' || v_rep."AssetName" || '%')
        );
    END IF;
  END IF;

  UPDATE public."DamageReports"
  SET "Status" = v_final_status,
      "ApprovedBy" = p_approver_id,
      "ReviewNote" = NULLIF(TRIM(COALESCE(p_review_note, '')), ''),
      "ReviewedAt" = NOW()
  WHERE "ReportId" = p_report_id;

  INSERT INTO public."ActionLogs"("AccountId", "OrderId", "ActionType", "Description", "Timestamp", "IsFlagged")
  VALUES (
    p_approver_id,
    v_rep."OrderId",
    37,
    jsonb_build_object(
      'reportId', p_report_id,
      'status', v_final_status,
      'assetName', v_rep."AssetName",
      'amount', v_rep."Amount",
      'reviewNote', COALESCE(p_review_note, '')
    )::TEXT,
    (NOW() AT TIME ZONE 'UTC'),
    FALSE
  );

  RETURN jsonb_build_object('reportId', p_report_id, 'status', v_final_status);
END;
$$;

-- Cấp quyền EXECUTE cho RPC mới
REVOKE ALL ON FUNCTION public.checkout_order(INTEGER, INTEGER, INTEGER, INTEGER, NUMERIC, INTEGER, TEXT, TEXT, BOOLEAN) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.checkout_order(INTEGER, INTEGER, INTEGER, INTEGER, NUMERIC, INTEGER, TEXT, TEXT, BOOLEAN) TO anon, authenticated;

REVOKE ALL ON FUNCTION public.transfer_table(INTEGER, INTEGER, INTEGER, INTEGER, TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.transfer_table(INTEGER, INTEGER, INTEGER, INTEGER, TEXT) TO anon, authenticated;

REVOKE ALL ON FUNCTION public.merge_orders(INTEGER, INTEGER, INTEGER) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.merge_orders(INTEGER, INTEGER, INTEGER) TO anon, authenticated;

REVOKE ALL ON FUNCTION public.split_order(INTEGER, INTEGER, JSONB, INTEGER) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.split_order(INTEGER, INTEGER, JSONB, INTEGER) TO anon, authenticated;

REVOKE ALL ON FUNCTION public.review_damage_report(INTEGER, INTEGER, TEXT, TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.review_damage_report(INTEGER, INTEGER, TEXT, TEXT) TO anon, authenticated;

-- =============================================================================
-- FIX-01: Tự động khóa chống leo thang quyền trên public."Accounts" nếu RLS đã bật
-- =============================================================================
DO $$
BEGIN
  IF EXISTS (
    SELECT 1
    FROM pg_class c
    JOIN pg_namespace n ON n.oid = c.relnamespace
    WHERE n.nspname = 'public'
      AND c.relname = 'Accounts'
      AND c.relrowsecurity = TRUE
  )
  AND to_regprocedure('public.current_app_role()') IS NOT NULL
  AND to_regprocedure('public.current_app_account_id()') IS NOT NULL
  AND to_regprocedure('public.current_app_branch()') IS NOT NULL
  AND to_regprocedure('public.is_owner()') IS NOT NULL THEN
    EXECUTE 'DROP POLICY IF EXISTS "accounts_update_policy" ON public."Accounts"';
    EXECUTE $policy$
      CREATE POLICY "accounts_update_policy" ON public."Accounts"
        FOR UPDATE
        TO anon, authenticated
        USING (
          "AccountId" = public.current_app_account_id()
          OR public.is_owner()
          OR (
            public.current_app_role() = 2
            AND "BranchId" = public.current_app_branch()
            AND "Role" IN (1, 4, 5)
          )
        )
        WITH CHECK (
          (
            "AccountId" = public.current_app_account_id()
            AND "Role" = public.current_app_role()
            AND "BranchId" IS NOT DISTINCT FROM public.current_app_branch()
            AND "IsActive" = TRUE
          )
          OR public.is_owner()
          OR (
            public.current_app_role() = 2
            AND "BranchId" = public.current_app_branch()
            AND "Role" IN (1, 4, 5)
          )
        )
    $policy$;
  END IF;
END $$;
