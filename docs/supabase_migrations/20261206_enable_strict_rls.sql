-- =============================================================================
-- Migration: Bật Row Level Security (RLS) theo vai trò & chi nhánh (21 bảng)
-- Ngày tạo: 2026-12-06
-- Yêu cầu tiên quyết: Đã chạy `20261206_auth_and_rls_security.sql` trước đó.
-- =============================================================================
--
-- [BƯỚC KIỂM TRA PRE-FLIGHT BẮT BUỘC TRƯỚC KHI CHẠY FILE NÀY]
-- Đảm bảo tất cả tài khoản đang hoạt động đều có Email & bản ghi auth.users tương ứng
-- để khi bật RLS, người dùng có JWT hợp lệ từ `signInWithPassword` / `verifyOtp`.
-- Chạy thử câu lệnh sau trong SQL Editor trước:
--
--   SELECT "AccountId", "Username", "Role", "BranchId", "Email", "AuthUserId"
--   FROM public."Accounts"
--   WHERE "IsActive" = TRUE
--     AND (COALESCE(TRIM("Email"), '') = '' OR "AuthUserId" IS NULL);
--
-- Lưu ý: Với tài khoản chưa đồng bộ AuthUserId nhưng đã có Email trùng khớp
-- trong auth.users, hàm `public.current_app_account()` vẫn tự đối chiếu qua
-- `lower(auth.jwt() ->> 'email')`.
-- =============================================================================

-- Helper kiểm tra tài khoản hiện tại có cùng chủ sở hữu Customer hay không
CREATE OR REPLACE FUNCTION public.is_own_customer(p_customer_id INTEGER)
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT EXISTS (
    SELECT 1
    FROM public."Customers" c
    WHERE c."CustomerId" = p_customer_id
      AND (
        (
          COALESCE(auth.jwt() ->> 'email', '') <> ''
          AND lower(TRIM(COALESCE(c."Email", ''))) = lower(TRIM(auth.jwt() ->> 'email'))
        )
        OR EXISTS (
          SELECT 1
          FROM public.current_app_account() acc
          JOIN public."Accounts" a ON a."AccountId" = acc."AccountId"
          WHERE (
            COALESCE(TRIM(a."Email"), '') <> ''
            AND lower(TRIM(COALESCE(c."Email", ''))) = lower(TRIM(a."Email"))
          )
          OR (
            COALESCE(TRIM(a."Phone"), '') <> ''
            AND TRIM(COALESCE(c."Phone", '')) = TRIM(a."Phone")
          )
        )
      )
  );
$$;

-- Helper kiểm tra TableId có thuộc chi nhánh hiện tại của nhân viên hay không
CREATE OR REPLACE FUNCTION public.is_table_in_current_branch(p_table_id INTEGER)
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT EXISTS (
    SELECT 1
    FROM public."DiningTables" dt
    WHERE dt."TableId" = p_table_id
      AND dt."BranchId" = public.current_app_branch()
  );
$$;

-- Helper kiểm tra OrderId có thuộc chi nhánh hiện tại của nhân viên hay không
CREATE OR REPLACE FUNCTION public.is_order_in_current_branch(p_order_id INTEGER)
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT EXISTS (
    SELECT 1
    FROM public."Orders" o
    JOIN public."DiningTables" dt ON dt."TableId" = o."TableId"
    WHERE o."OrderId" = p_order_id
      AND dt."BranchId" = public.current_app_branch()
  );
$$;

-- =============================================================================
-- 1. Nhóm danh mục công khai (Public Read, Owner/Manager Write)
--    Branches, MenuCategories, MenuItems, PointRewards, DiscountCampaigns
-- =============================================================================

-- 1.1 Branches
ALTER TABLE public."Branches" ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "branches_select_policy" ON public."Branches";
DROP POLICY IF EXISTS "branches_owner_write_policy" ON public."Branches";

CREATE POLICY "branches_select_policy" ON public."Branches"
  FOR SELECT
  USING ("IsActive" = TRUE OR public.is_owner());

CREATE POLICY "branches_owner_write_policy" ON public."Branches"
  FOR ALL
  TO anon, authenticated
  USING (public.is_owner())
  WITH CHECK (public.is_owner());

-- 1.2 MenuCategories
ALTER TABLE public."MenuCategories" ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "menucategories_select_policy" ON public."MenuCategories";
DROP POLICY IF EXISTS "menucategories_manage_policy" ON public."MenuCategories";

CREATE POLICY "menucategories_select_policy" ON public."MenuCategories"
  FOR SELECT
  USING ("IsActive" = TRUE OR public.is_staff_or_above());

CREATE POLICY "menucategories_manage_policy" ON public."MenuCategories"
  FOR ALL
  TO anon, authenticated
  USING (public.is_manager_or_owner())
  WITH CHECK (public.is_manager_or_owner());

-- 1.3 MenuItems
ALTER TABLE public."MenuItems" ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "menuitems_select_policy" ON public."MenuItems";
DROP POLICY IF EXISTS "menuitems_manage_policy" ON public."MenuItems";

CREATE POLICY "menuitems_select_policy" ON public."MenuItems"
  FOR SELECT
  USING ("IsAvailable" = TRUE OR public.is_staff_or_above());

CREATE POLICY "menuitems_manage_policy" ON public."MenuItems"
  FOR ALL
  TO anon, authenticated
  USING (public.is_manager_or_owner())
  WITH CHECK (public.is_manager_or_owner());

-- 1.4 PointRewards
ALTER TABLE public."PointRewards" ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "pointrewards_select_policy" ON public."PointRewards";
DROP POLICY IF EXISTS "pointrewards_manage_policy" ON public."PointRewards";

CREATE POLICY "pointrewards_select_policy" ON public."PointRewards"
  FOR SELECT
  USING ("IsActive" = TRUE OR public.is_manager_or_owner());

CREATE POLICY "pointrewards_manage_policy" ON public."PointRewards"
  FOR ALL
  TO anon, authenticated
  USING (public.is_manager_or_owner())
  WITH CHECK (public.is_manager_or_owner());

-- 1.5 DiscountCampaigns
ALTER TABLE public."DiscountCampaigns" ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "discountcampaigns_select_policy" ON public."DiscountCampaigns";
DROP POLICY IF EXISTS "discountcampaigns_manage_policy" ON public."DiscountCampaigns";

CREATE POLICY "discountcampaigns_select_policy" ON public."DiscountCampaigns"
  FOR SELECT
  USING ("IsActive" = TRUE OR public.is_staff_or_above());

CREATE POLICY "discountcampaigns_manage_policy" ON public."DiscountCampaigns"
  FOR ALL
  TO anon, authenticated
  USING (
    public.is_owner()
    OR (
      public.current_app_role() = 2
      AND ("BranchId" IS NULL OR "BranchId" = public.current_app_branch())
    )
  )
  WITH CHECK (
    public.is_owner()
    OR (
      public.current_app_role() = 2
      AND ("BranchId" IS NULL OR "BranchId" = public.current_app_branch())
    )
  );

-- =============================================================================
-- 2. Nhóm vận hành nhà hàng theo chi nhánh
--    DiningTables, Orders, OrderItems, OrderTables, Invoices, InvoiceItems,
--    ServiceRecoveries, RestaurantAssets, DamageReports
-- =============================================================================

-- 2.1 DiningTables
ALTER TABLE public."DiningTables" ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "diningtables_staff_select" ON public."DiningTables";
DROP POLICY IF EXISTS "diningtables_staff_update" ON public."DiningTables";
DROP POLICY IF EXISTS "diningtables_manage_write" ON public."DiningTables";

CREATE POLICY "diningtables_staff_select" ON public."DiningTables"
  FOR SELECT
  TO anon, authenticated
  USING (
    public.is_owner()
    OR (public.is_staff_or_above() AND "BranchId" = public.current_app_branch())
    OR (public.current_app_role() = 3 AND "IsActive" = TRUE)
  );

CREATE POLICY "diningtables_staff_update" ON public."DiningTables"
  FOR UPDATE
  TO anon, authenticated
  USING (
    public.is_owner()
    OR (public.is_staff_or_above() AND "BranchId" = public.current_app_branch())
  )
  WITH CHECK (
    public.is_owner()
    OR (public.is_staff_or_above() AND "BranchId" = public.current_app_branch())
  );

CREATE POLICY "diningtables_manage_write" ON public."DiningTables"
  FOR INSERT
  TO anon, authenticated
  WITH CHECK (
    public.is_owner()
    OR (public.current_app_role() = 2 AND "BranchId" = public.current_app_branch())
  );

DROP POLICY IF EXISTS "diningtables_manage_delete" ON public."DiningTables";
CREATE POLICY "diningtables_manage_delete" ON public."DiningTables"
  FOR DELETE
  TO anon, authenticated
  USING (
    public.is_owner()
    OR (public.current_app_role() = 2 AND "BranchId" = public.current_app_branch())
  );

-- 2.2 Orders
ALTER TABLE public."Orders" ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "orders_branch_access" ON public."Orders";

CREATE POLICY "orders_branch_access" ON public."Orders"
  FOR ALL
  TO anon, authenticated
  USING (
    public.is_owner()
    OR (public.is_staff_or_above() AND public.is_table_in_current_branch("TableId"))
  )
  WITH CHECK (
    public.is_owner()
    OR (public.is_staff_or_above() AND public.is_table_in_current_branch("TableId"))
  );

-- 2.3 OrderItems
ALTER TABLE public."OrderItems" ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "orderitems_branch_access" ON public."OrderItems";

CREATE POLICY "orderitems_branch_access" ON public."OrderItems"
  FOR ALL
  TO anon, authenticated
  USING (
    public.is_owner()
    OR (public.is_staff_or_above() AND public.is_order_in_current_branch("OrderId"))
  )
  WITH CHECK (
    public.is_owner()
    OR (public.is_staff_or_above() AND public.is_order_in_current_branch("OrderId"))
  );

-- 2.4 OrderTables
ALTER TABLE public."OrderTables" ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "ordertables_branch_access" ON public."OrderTables";

CREATE POLICY "ordertables_branch_access" ON public."OrderTables"
  FOR ALL
  TO anon, authenticated
  USING (
    public.is_owner()
    OR (public.is_staff_or_above() AND public.is_order_in_current_branch("OrderId"))
  )
  WITH CHECK (
    public.is_owner()
    OR (public.is_staff_or_above() AND public.is_order_in_current_branch("OrderId"))
  );

-- 2.5 Invoices
ALTER TABLE public."Invoices" ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "invoices_select_policy" ON public."Invoices";
DROP POLICY IF EXISTS "invoices_staff_write" ON public."Invoices";

CREATE POLICY "invoices_select_policy" ON public."Invoices"
  FOR SELECT
  TO anon, authenticated
  USING (
    public.is_owner()
    OR (public.is_staff_or_above() AND public.is_table_in_current_branch("TableId"))
    OR ("CustomerId" IS NOT NULL AND public.is_own_customer("CustomerId"))
  );

CREATE POLICY "invoices_staff_write" ON public."Invoices"
  FOR ALL
  TO anon, authenticated
  USING (
    public.is_owner()
    OR (public.is_staff_or_above() AND public.is_table_in_current_branch("TableId"))
  )
  WITH CHECK (
    public.is_owner()
    OR (public.is_staff_or_above() AND public.is_table_in_current_branch("TableId"))
  );

-- 2.6 InvoiceItems
ALTER TABLE public."InvoiceItems" ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "invoiceitems_select_policy" ON public."InvoiceItems";
DROP POLICY IF EXISTS "invoiceitems_staff_write" ON public."InvoiceItems";

CREATE POLICY "invoiceitems_select_policy" ON public."InvoiceItems"
  FOR SELECT
  TO anon, authenticated
  USING (
    public.is_owner()
    OR EXISTS (
      SELECT 1
      FROM public."Invoices" inv
      WHERE inv."InvoiceId" = "InvoiceId"
        AND (
          (public.is_staff_or_above() AND public.is_table_in_current_branch(inv."TableId"))
          OR (inv."CustomerId" IS NOT NULL AND public.is_own_customer(inv."CustomerId"))
        )
    )
  );

CREATE POLICY "invoiceitems_staff_write" ON public."InvoiceItems"
  FOR ALL
  TO anon, authenticated
  USING (
    public.is_owner()
    OR EXISTS (
      SELECT 1
      FROM public."Invoices" inv
      WHERE inv."InvoiceId" = "InvoiceId"
        AND public.is_staff_or_above()
        AND public.is_table_in_current_branch(inv."TableId")
    )
  )
  WITH CHECK (
    public.is_owner()
    OR EXISTS (
      SELECT 1
      FROM public."Invoices" inv
      WHERE inv."InvoiceId" = "InvoiceId"
        AND public.is_staff_or_above()
        AND public.is_table_in_current_branch(inv."TableId")
    )
  );

-- 2.7 ServiceRecoveries
ALTER TABLE public."ServiceRecoveries" ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "servicerecoveries_branch_access" ON public."ServiceRecoveries";

CREATE POLICY "servicerecoveries_branch_access" ON public."ServiceRecoveries"
  FOR ALL
  TO anon, authenticated
  USING (
    public.is_owner()
    OR (public.is_staff_or_above() AND public.is_order_in_current_branch("OrderId"))
  )
  WITH CHECK (
    public.is_owner()
    OR (public.is_staff_or_above() AND public.is_order_in_current_branch("OrderId"))
  );

-- 2.8 RestaurantAssets
ALTER TABLE public."RestaurantAssets" ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "restaurantassets_branch_select" ON public."RestaurantAssets";
DROP POLICY IF EXISTS "restaurantassets_manage_write" ON public."RestaurantAssets";

CREATE POLICY "restaurantassets_branch_select" ON public."RestaurantAssets"
  FOR SELECT
  TO anon, authenticated
  USING (
    public.is_owner()
    OR (public.is_staff_or_above() AND "BranchId" = public.current_app_branch())
  );

CREATE POLICY "restaurantassets_manage_write" ON public."RestaurantAssets"
  FOR ALL
  TO anon, authenticated
  USING (
    public.is_owner()
    OR (public.current_app_role() = 2 AND "BranchId" = public.current_app_branch())
  )
  WITH CHECK (
    public.is_owner()
    OR (public.current_app_role() = 2 AND "BranchId" = public.current_app_branch())
  );

-- 2.9 DamageReports
ALTER TABLE public."DamageReports" ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "damagereports_branch_select" ON public."DamageReports";
DROP POLICY IF EXISTS "damagereports_staff_insert" ON public."DamageReports";
DROP POLICY IF EXISTS "damagereports_manage_update" ON public."DamageReports";

CREATE POLICY "damagereports_branch_select" ON public."DamageReports"
  FOR SELECT
  TO anon, authenticated
  USING (
    public.is_owner()
    OR (public.is_staff_or_above() AND "BranchId" = public.current_app_branch())
  );

CREATE POLICY "damagereports_staff_insert" ON public."DamageReports"
  FOR INSERT
  TO anon, authenticated
  WITH CHECK (
    public.is_owner()
    OR (public.is_staff_or_above() AND "BranchId" = public.current_app_branch())
  );

CREATE POLICY "damagereports_manage_update" ON public."DamageReports"
  FOR UPDATE
  TO anon, authenticated
  USING (
    public.is_owner()
    OR (public.current_app_role() = 2 AND "BranchId" = public.current_app_branch())
  )
  WITH CHECK (
    public.is_owner()
    OR (public.current_app_role() = 2 AND "BranchId" = public.current_app_branch())
  );

-- =============================================================================
-- 3. Nhóm khách hàng & đặt bàn
--    Customers, CustomerVouchers, PointTransactions, Reservations
-- =============================================================================

-- 3.1 Customers
ALTER TABLE public."Customers" ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "customers_access_policy" ON public."Customers";

CREATE POLICY "customers_access_policy" ON public."Customers"
  FOR ALL
  TO anon, authenticated
  USING (
    public.is_staff_or_above()
    OR public.is_own_customer("CustomerId")
  )
  WITH CHECK (
    public.is_staff_or_above()
    OR public.is_own_customer("CustomerId")
  );

-- 3.2 CustomerVouchers
ALTER TABLE public."CustomerVouchers" ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "customervouchers_access_policy" ON public."CustomerVouchers";

CREATE POLICY "customervouchers_access_policy" ON public."CustomerVouchers"
  FOR ALL
  TO anon, authenticated
  USING (
    public.is_staff_or_above()
    OR public.is_own_customer("CustomerId")
  )
  WITH CHECK (
    public.is_staff_or_above()
    OR public.is_own_customer("CustomerId")
  );

-- 3.3 PointTransactions
ALTER TABLE public."PointTransactions" ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "pointtransactions_select_policy" ON public."PointTransactions";
DROP POLICY IF EXISTS "pointtransactions_insert_policy" ON public."PointTransactions";
DROP POLICY IF EXISTS "pointtransactions_update_policy" ON public."PointTransactions";

CREATE POLICY "pointtransactions_select_policy" ON public."PointTransactions"
  FOR SELECT
  TO anon, authenticated
  USING (
    public.is_staff_or_above()
    OR public.is_own_customer("CustomerId")
  );

CREATE POLICY "pointtransactions_insert_policy" ON public."PointTransactions"
  FOR INSERT
  TO anon, authenticated
  WITH CHECK (
    public.is_staff_or_above()
    OR public.is_own_customer("CustomerId")
  );

CREATE POLICY "pointtransactions_update_policy" ON public."PointTransactions"
  FOR UPDATE
  TO anon, authenticated
  USING (
    public.is_staff_or_above()
    OR public.is_own_customer("CustomerId")
  )
  WITH CHECK (
    public.is_staff_or_above()
    OR public.is_own_customer("CustomerId")
  );

-- 3.4 Reservations
ALTER TABLE public."Reservations" ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "reservations_access_policy" ON public."Reservations";

CREATE POLICY "reservations_access_policy" ON public."Reservations"
  FOR ALL
  TO anon, authenticated
  USING (
    public.is_owner()
    OR (public.is_staff_or_above() AND "BranchId" = public.current_app_branch())
    OR public.is_own_customer("CustomerId")
  )
  WITH CHECK (
    public.is_owner()
    OR (public.is_staff_or_above() AND "BranchId" = public.current_app_branch())
    OR public.is_own_customer("CustomerId")
  );

-- =============================================================================
-- 4. Nhóm kiểm toán & cảnh báo AI (ActionLogs, Alerts)
-- =============================================================================

-- 4.1 ActionLogs
ALTER TABLE public."ActionLogs" ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "actionlogs_insert_staff" ON public."ActionLogs";
DROP POLICY IF EXISTS "actionlogs_select_managers" ON public."ActionLogs";
DROP POLICY IF EXISTS "actionlogs_select_kitchen_oos_staff" ON public."ActionLogs";

CREATE POLICY "actionlogs_insert_staff" ON public."ActionLogs"
  FOR INSERT
  TO anon, authenticated
  WITH CHECK (public.is_staff_or_above());

CREATE POLICY "actionlogs_select_managers" ON public."ActionLogs"
  FOR SELECT
  TO anon, authenticated
  USING (
    public.is_owner()
    OR (
      public.current_app_role() = 2
      AND (
        ("OrderId" IS NOT NULL AND public.is_order_in_current_branch("OrderId"))
        OR (
          "OrderId" IS NULL
          AND EXISTS (
            SELECT 1 FROM public."Accounts" a
            WHERE a."AccountId" = "ActionLogs"."AccountId"
              AND a."BranchId" = public.current_app_branch()
          )
        )
      )
    )
  );

CREATE POLICY "actionlogs_select_kitchen_oos_staff" ON public."ActionLogs"
  FOR SELECT
  TO anon, authenticated
  USING (
    public.is_staff_or_above()
    AND "ActionType" = 38
    AND "OrderId" IS NOT NULL
    AND public.is_order_in_current_branch("OrderId")
  );

-- 4.2 Alerts
ALTER TABLE public."Alerts" ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "alerts_insert_staff" ON public."Alerts";
DROP POLICY IF EXISTS "alerts_select_managers" ON public."Alerts";
DROP POLICY IF EXISTS "alerts_update_managers" ON public."Alerts";

CREATE POLICY "alerts_insert_staff" ON public."Alerts"
  FOR INSERT
  TO anon, authenticated
  WITH CHECK (public.is_staff_or_above());

CREATE POLICY "alerts_select_managers" ON public."Alerts"
  FOR SELECT
  TO anon, authenticated
  USING (
    public.is_owner()
    OR (
      public.current_app_role() = 2
      AND (
        ("OrderId" IS NOT NULL AND public.is_order_in_current_branch("OrderId"))
        OR (
          "OrderId" IS NULL
          AND EXISTS (
            SELECT 1 FROM public."Accounts" a
            WHERE a."AccountId" = "Alerts"."AccountId"
              AND a."BranchId" = public.current_app_branch()
          )
        )
      )
    )
  );

CREATE POLICY "alerts_update_managers" ON public."Alerts"
  FOR UPDATE
  TO anon, authenticated
  USING (
    public.is_owner()
    OR (
      public.current_app_role() = 2
      AND (
        ("OrderId" IS NOT NULL AND public.is_order_in_current_branch("OrderId"))
        OR (
          "OrderId" IS NULL
          AND EXISTS (
            SELECT 1 FROM public."Accounts" a
            WHERE a."AccountId" = "Alerts"."AccountId"
              AND a."BranchId" = public.current_app_branch()
          )
        )
      )
    )
  )
  WITH CHECK (
    public.is_owner()
    OR (
      public.current_app_role() = 2
      AND (
        ("OrderId" IS NOT NULL AND public.is_order_in_current_branch("OrderId"))
        OR (
          "OrderId" IS NULL
          AND EXISTS (
            SELECT 1 FROM public."Accounts" a
            WHERE a."AccountId" = "Alerts"."AccountId"
              AND a."BranchId" = public.current_app_branch()
          )
        )
      )
    )
  );

-- =============================================================================
-- 5. Bảng Accounts (tự đọc/sửa hồ sơ an toàn; Owner quản lý toàn hệ thống;
--    Manager quản lý nhân viên Role IN (1,4,5) trong cùng chi nhánh)
-- =============================================================================
ALTER TABLE public."Accounts" ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "accounts_select_policy" ON public."Accounts";
DROP POLICY IF EXISTS "accounts_insert_policy" ON public."Accounts";
DROP POLICY IF EXISTS "accounts_update_policy" ON public."Accounts";
DROP POLICY IF EXISTS "accounts_delete_policy" ON public."Accounts";

CREATE POLICY "accounts_select_policy" ON public."Accounts"
  FOR SELECT
  TO anon, authenticated
  USING (
    "AccountId" = public.current_app_account_id()
    OR public.is_owner()
    OR (
      public.is_staff_or_above()
      AND "BranchId" = public.current_app_branch()
      AND "Role" IN (1, 2, 4, 5)
    )
  );

CREATE POLICY "accounts_insert_policy" ON public."Accounts"
  FOR INSERT
  TO anon, authenticated
  WITH CHECK (
    public.is_owner()
    OR (
      public.current_app_role() = 2
      AND "BranchId" = public.current_app_branch()
      AND "Role" IN (1, 4, 5)
    )
  );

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
  );

CREATE POLICY "accounts_delete_policy" ON public."Accounts"
  FOR DELETE
  TO anon, authenticated
  USING (
    public.is_owner()
    OR (
      public.current_app_role() = 2
      AND "BranchId" = public.current_app_branch()
      AND "Role" IN (1, 4, 5)
    )
  );
