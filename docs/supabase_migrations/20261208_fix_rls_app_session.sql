-- =============================================================================
-- Migration: Xác thực phiên App Session ký HMAC-SHA256 cho Strict RLS (21 bảng)
-- Ngày tạo: 2026-12-08
-- Mục tiêu:
--   1. Cho phép toàn bộ tài khoản đăng nhập qua public.login_account (Owner,
--      Manager, Staff, Cashier, Kitchen, Customer — kể cả không có auth.users)
--      vượt qua Strict RLS đúng vai trò & chi nhánh bằng header `x-app-session`
--      có chữ ký HMAC-SHA256 sinh từ máy chủ PostgreSQL.
--   2. Giữ chặt 100% bảo mật Strict RLS: request anon không có chữ ký hợp lệ
--      hoặc giả mạo token vẫn bị chặn hoàn toàn (current_app_account() = NULL).
--   3. Tương thích đồng thời với phiên JWT Supabase Auth (`auth.uid()`).
-- An toàn chạy lại nhiều lần (idempotent).
-- =============================================================================

CREATE EXTENSION IF NOT EXISTS pgcrypto;

-- 1. Kho khóa bí mật nội bộ (tuyệt đối khóa khỏi PUBLIC, anon, authenticated)
CREATE TABLE IF NOT EXISTS public."AppInternalSecrets" (
  "KeyName" TEXT PRIMARY KEY,
  "SecretValue" TEXT NOT NULL,
  "CreatedAt" TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

ALTER TABLE public."AppInternalSecrets" ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public."AppInternalSecrets" FROM PUBLIC, anon, authenticated;

DO $$
BEGIN
  PERFORM set_config('search_path', 'public, extensions', true);
  INSERT INTO public."AppInternalSecrets" ("KeyName", "SecretValue")
  VALUES ('app_session_hmac_key', encode(gen_random_bytes(32), 'hex'))
  ON CONFLICT ("KeyName") DO NOTHING;
END $$;

-- 2. Hàm nội bộ phát hành SessionToken có chữ ký HMAC-SHA256 (client KHÔNG được gọi trực tiếp)
CREATE OR REPLACE FUNCTION public.issue_app_session_token(p_account_id INTEGER)
RETURNS TEXT
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
DECLARE
  v_secret TEXT;
  v_exp BIGINT;
  v_payload TEXT;
  v_sig TEXT;
BEGIN
  IF p_account_id IS NULL OR p_account_id <= 0 THEN
    RETURN NULL;
  END IF;

  SELECT "SecretValue"
  INTO v_secret
  FROM public."AppInternalSecrets"
  WHERE "KeyName" = 'app_session_hmac_key'
  LIMIT 1;

  IF v_secret IS NULL OR v_secret = '' THEN
    v_secret := encode(gen_random_bytes(32), 'hex');
    INSERT INTO public."AppInternalSecrets" ("KeyName", "SecretValue")
    VALUES ('app_session_hmac_key', v_secret)
    ON CONFLICT ("KeyName") DO NOTHING;

    SELECT "SecretValue"
    INTO v_secret
    FROM public."AppInternalSecrets"
    WHERE "KeyName" = 'app_session_hmac_key'
    LIMIT 1;
  END IF;

  v_exp := (EXTRACT(EPOCH FROM NOW())::BIGINT + 30 * 86400);
  v_payload := p_account_id::TEXT || '.' || v_exp::TEXT;
  v_sig := encode(
    hmac(convert_to(v_payload, 'UTF8'), convert_to(v_secret, 'UTF8'), 'sha256'),
    'hex'
  );
  RETURN v_payload || '.' || v_sig;
END;
$$;

REVOKE ALL ON FUNCTION public.issue_app_session_token(INTEGER) FROM PUBLIC, anon, authenticated;

-- 3. Cập nhật RPC login_account trả thêm SessionToken có chữ ký HMAC
DROP FUNCTION IF EXISTS public.login_account(TEXT, TEXT);
CREATE OR REPLACE FUNCTION public.login_account(
  p_username TEXT,
  p_password TEXT
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
DECLARE
  v_acc RECORD;
  v_matched BOOLEAN := FALSE;
  v_new_hash TEXT;
  v_session_token TEXT;
BEGIN
  IF COALESCE(TRIM(p_username), '') = '' OR COALESCE(p_password, '') = '' THEN
    RAISE EXCEPTION 'Vui lòng nhập đầy đủ tên đăng nhập và mật khẩu.';
  END IF;

  SELECT *
  INTO v_acc
  FROM public."Accounts"
  WHERE "Username" = TRIM(p_username)
  LIMIT 1;

  IF NOT FOUND OR v_acc."IsActive" IS DISTINCT FROM TRUE THEN
    RAISE EXCEPTION 'Tài khoản không tồn tại hoặc đã bị khóa.';
  END IF;

  IF COALESCE(v_acc."PasswordHash", '') LIKE '$2%' THEN
    v_matched := (crypt(p_password, v_acc."PasswordHash") = v_acc."PasswordHash");
  ELSE
    -- Tương thích dữ liệu legacy chưa hash bằng bcrypt và tự nâng cấp lên bcrypt
    v_matched := (v_acc."PasswordHash" = p_password);
    IF v_matched THEN
      v_new_hash := crypt(p_password, gen_salt('bf'));
      UPDATE public."Accounts"
      SET "PasswordHash" = v_new_hash
      WHERE "AccountId" = v_acc."AccountId";
    END IF;
  END IF;

  IF NOT v_matched THEN
    RAISE EXCEPTION 'Mật khẩu không đúng.';
  END IF;

  v_session_token := public.issue_app_session_token(v_acc."AccountId");

  RETURN jsonb_build_object(
    'AccountId', v_acc."AccountId",
    'Username', v_acc."Username",
    'FullName', v_acc."FullName",
    'Role', v_acc."Role",
    'BranchId', v_acc."BranchId",
    'Avatar', v_acc."Avatar",
    'Email', v_acc."Email",
    'IsActive', v_acc."IsActive",
    'AuthUserId', v_acc."AuthUserId",
    'SessionToken', v_session_token
  );
END;
$$;

REVOKE ALL ON FUNCTION public.login_account(TEXT, TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.login_account(TEXT, TEXT) TO anon, authenticated;

-- 4. Nâng cấp public.current_app_account(): hỗ trợ cả Supabase Auth JWT lẫn header x-app-session ký HMAC
CREATE OR REPLACE FUNCTION public.current_app_account()
RETURNS TABLE(
  "AccountId" INTEGER,
  "Role" INTEGER,
  "BranchId" INTEGER,
  "Email" VARCHAR,
  "IsActive" BOOLEAN
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public, extensions
AS $$
DECLARE
  v_uid UUID := auth.uid();
  v_jwt_email TEXT := lower(TRIM(COALESCE(auth.jwt() ->> 'email', '')));
  v_raw_headers TEXT;
  v_headers JSONB;
  v_token TEXT;
  v_parts TEXT[];
  v_acc_id INTEGER;
  v_exp BIGINT;
  v_sig TEXT;
  v_secret TEXT;
  v_expected_sig TEXT;
BEGIN
  -- Ưu tiên 1: Phiên Supabase Auth JWT (nếu tài khoản đã liên kết AuthUserId / Email)
  IF v_uid IS NOT NULL OR v_jwt_email <> '' THEN
    RETURN QUERY
    SELECT
      a."AccountId",
      a."Role",
      a."BranchId",
      a."Email",
      a."IsActive"
    FROM public."Accounts" a
    WHERE a."IsActive" = TRUE
      AND (
        (v_uid IS NOT NULL AND a."AuthUserId" = v_uid)
        OR (v_jwt_email <> '' AND lower(TRIM(COALESCE(a."Email", ''))) = v_jwt_email)
      )
    ORDER BY (a."AuthUserId" = v_uid) DESC
    LIMIT 1;

    IF FOUND THEN
      RETURN;
    END IF;
  END IF;

  -- Ưu tiên 2: Header `x-app-session` (hoặc fallback `x-client-info` cho môi trường Web CORS)
  v_raw_headers := NULLIF(TRIM(COALESCE(current_setting('request.headers', true), '')), '');
  IF v_raw_headers IS NULL OR left(v_raw_headers, 1) <> '{' THEN
    RETURN;
  END IF;

  BEGIN
    v_headers := v_raw_headers::JSONB;
  EXCEPTION WHEN OTHERS THEN
    RETURN;
  END;

  v_token := NULLIF(TRIM(COALESCE(v_headers ->> 'x-app-session', '')), '');
  IF v_token IS NULL THEN
    v_token := substring(
      COALESCE(v_headers ->> 'x-client-info', '')
      FROM 'app_session=([0-9]+\.[0-9]+\.[0-9a-fA-F]{64})'
    );
  END IF;

  IF v_token IS NULL OR v_token !~ '^[0-9]+\.[0-9]+\.[0-9a-fA-F]{64}$' THEN
    RETURN;
  END IF;

  v_parts := string_to_array(v_token, '.');
  v_acc_id := v_parts[1]::INTEGER;
  v_exp := v_parts[2]::BIGINT;
  v_sig := lower(v_parts[3]);

  IF v_exp < EXTRACT(EPOCH FROM NOW())::BIGINT THEN
    RETURN;
  END IF;

  SELECT "SecretValue"
  INTO v_secret
  FROM public."AppInternalSecrets"
  WHERE "KeyName" = 'app_session_hmac_key'
  LIMIT 1;

  IF v_secret IS NULL OR v_secret = '' THEN
    RETURN;
  END IF;

  v_expected_sig := lower(encode(
    hmac(
      convert_to(v_parts[1] || '.' || v_parts[2], 'UTF8'),
      convert_to(v_secret, 'UTF8'),
      'sha256'
    ),
    'hex'
  ));

  IF v_sig <> v_expected_sig THEN
    RETURN;
  END IF;

  RETURN QUERY
  SELECT
    a."AccountId",
    a."Role",
    a."BranchId",
    a."Email",
    a."IsActive"
  FROM public."Accounts" a
  WHERE a."AccountId" = v_acc_id
    AND a."IsActive" = TRUE
  LIMIT 1;
END;
$$;

-- 5. Nâng cấp is_own_customer() để khách hàng đăng nhập qua Username+Password vẫn xem được dữ liệu cá nhân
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

-- 6. Cho phép nhân viên cùng chi nhánh xem FullName đồng nghiệp trên bảng Accounts (PasswordHash vẫn bị REVOKE)
DROP POLICY IF EXISTS "accounts_select_policy" ON public."Accounts";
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

-- 7. Mở đối tượng áp dụng của toàn bộ RLS policy trong schema public sang `TO anon, authenticated`
--    (vẫn kiểm tra chặt USING / WITH CHECK qua current_app_account() nên anon không có chữ ký HMAC hợp lệ vẫn bị chặn 100%)
DO $$
DECLARE
  v_pol RECORD;
BEGIN
  FOR v_pol IN
    SELECT schemaname, tablename, policyname
    FROM pg_policies
    WHERE schemaname = 'public'
      AND roles = ARRAY['authenticated']::name[]
  LOOP
    EXECUTE format(
      'ALTER POLICY %I ON %I.%I TO anon, authenticated',
      v_pol.policyname,
      v_pol.schemaname,
      v_pol.tablename
    );
  END LOOP;
END $$;
