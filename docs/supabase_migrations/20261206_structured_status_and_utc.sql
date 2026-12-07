-- =============================================================================
-- Migration: Tách cột trạng thái có cấu trúc khỏi Note & đồng bộ dữ liệu cũ
-- Ngày tạo: 2026-12-06
-- An toàn chạy nhiều lần (idempotent), tương thích ngược với code đọc tag Note.
-- =============================================================================

-- 1. Mở rộng bảng Orders với các cột trạng thái có cấu trúc
ALTER TABLE public."Orders"
  ADD COLUMN IF NOT EXISTS "IsKitchenReady" BOOLEAN NOT NULL DEFAULT FALSE,
  ADD COLUMN IF NOT EXISTS "IsPaymentRequested" BOOLEAN NOT NULL DEFAULT FALSE,
  ADD COLUMN IF NOT EXISTS "SlaCompPercent" NUMERIC(5,2) NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS "CustomerPhone" TEXT NULL,
  ADD COLUMN IF NOT EXISTS "MergeSplitCount" INTEGER NOT NULL DEFAULT 0;

-- 2. Mở rộng bảng OrderItems với các cờ nghiệp vụ có cấu trúc
ALTER TABLE public."OrderItems"
  ADD COLUMN IF NOT EXISTS "IsUrged" BOOLEAN NOT NULL DEFAULT FALSE,
  ADD COLUMN IF NOT EXISTS "IsDamageFee" BOOLEAN NOT NULL DEFAULT FALSE;

-- 3. Backfill dữ liệu từ cột Note sang các cột có cấu trúc mới
UPDATE public."Orders"
SET
  "IsKitchenReady" = CASE
    WHEN COALESCE("Note", '') LIKE '%[KDS_READY]%' THEN TRUE
    ELSE "IsKitchenReady"
  END,
  "IsPaymentRequested" = CASE
    WHEN COALESCE("Note", '') LIKE '%[BILL_REQ]%' THEN TRUE
    ELSE "IsPaymentRequested"
  END,
  "SlaCompPercent" = CASE
    WHEN COALESCE("Note", '') ~ '\[SLACOMP:[0-9]+(\.[0-9]+)?\]'
      THEN (regexp_match("Note", '\[SLACOMP:([0-9]+(?:\.[0-9]+)?)\]'))[1]::NUMERIC(5,2)
    ELSE "SlaCompPercent"
  END,
  "CustomerPhone" = CASE
    WHEN "CustomerPhone" IS NULL AND COALESCE("Note", '') ~ '\[CUS_PHONE:[^\]]+\]'
      THEN (regexp_match("Note", '\[CUS_PHONE:([^\]]+)\]'))[1]
    ELSE "CustomerPhone"
  END,
  "MergeSplitCount" = CASE
    WHEN COALESCE("Note", '') ~ '\[MS_CNT:[0-9]+\]'
      THEN (regexp_match("Note", '\[MS_CNT:([0-9]+)\]'))[1]::INTEGER
    ELSE "MergeSplitCount"
  END
WHERE COALESCE("Note", '') <> '';

UPDATE public."OrderItems"
SET
  "IsUrged" = CASE
    WHEN COALESCE("Note", '') LIKE '%[URGE]%' THEN TRUE
    ELSE "IsUrged"
  END,
  "IsDamageFee" = CASE
    WHEN COALESCE("Note", '') LIKE '%[DAMAGE_FEE]%' THEN TRUE
    ELSE "IsDamageFee"
  END
WHERE COALESCE("Note", '') <> '';

-- 4. Chỉ mục hỗ trợ truy vấn KDS & thu ngân theo trạng thái mới
CREATE INDEX IF NOT EXISTS "idx_orders_open_payment_req"
  ON public."Orders"("Status", "IsPaymentRequested")
  WHERE "Status" = 0;

CREATE INDEX IF NOT EXISTS "idx_orders_open_kds_ready"
  ON public."Orders"("Status", "IsKitchenReady")
  WHERE "Status" = 0;
