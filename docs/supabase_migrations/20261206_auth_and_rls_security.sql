-- =============================================================================
-- Migration: Bảo mật xác thực phía server & khóa quyền đọc PasswordHash
-- Ngày tạo: 2026-12-06
-- An toàn chạy ngay (idempotent), tương thích với toàn bộ tài khoản hiện có.
-- =============================================================================

CREATE EXTENSION IF NOT EXISTS pgcrypto;

-- 1. Liên kết tài khoản ứng dụng với Supabase Auth (auth.users)
ALTER TABLE public."Accounts"
  ADD COLUMN IF NOT EXISTS "AuthUserId" UUID;

CREATE UNIQUE INDEX IF NOT EXISTS "idx_accounts_auth_user_id_unique"
  ON public."Accounts"("AuthUserId")
  WHERE "AuthUserId" IS NOT NULL;

-- 2. RPC đăng nhập phía server: tuyệt đối KHÔNG trả về PasswordHash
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

  RETURN jsonb_build_object(
    'AccountId', v_acc."AccountId",
    'Username', v_acc."Username",
    'FullName', v_acc."FullName",
    'Role', v_acc."Role",
    'BranchId', v_acc."BranchId",
    'Avatar', v_acc."Avatar",
    'Email', v_acc."Email",
    'IsActive', v_acc."IsActive",
    'AuthUserId', v_acc."AuthUserId"
  );
END;
$$;

-- 3. RPC kiểm tra tên đăng nhập tồn tại (dùng cho màn Đăng ký, không lộ dữ liệu)
CREATE OR REPLACE FUNCTION public.check_username_exists(p_username TEXT)
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT EXISTS (
    SELECT 1
    FROM public."Accounts"
    WHERE lower("Username") = lower(TRIM(COALESCE(p_username, '')))
  );
$$;

-- 4. RPC kiểm tra Email đang hoạt động tồn tại (dùng cho Quên mật khẩu)
CREATE OR REPLACE FUNCTION public.check_active_email_exists(p_email TEXT)
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT EXISTS (
    SELECT 1
    FROM public."Accounts"
    WHERE lower(COALESCE("Email", '')) = lower(TRIM(COALESCE(p_email, '')))
      AND "IsActive" = TRUE
  );
$$;

-- 5. RPC kiểm tra trạng thái phiên tự động đăng nhập (chỉ trả cột an toàn)
CREATE OR REPLACE FUNCTION public.get_account_session_status(p_account_id INTEGER)
RETURNS JSONB
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT to_jsonb(t)
  FROM (
    SELECT
      "AccountId",
      "Username",
      "FullName",
      "Role",
      "BranchId",
      "Avatar",
      "IsActive"
    FROM public."Accounts"
    WHERE "AccountId" = p_account_id
    LIMIT 1
  ) t;
$$;

-- 6. RPC liên kết auth.uid() với AccountId khi đăng nhập Supabase Auth
CREATE OR REPLACE FUNCTION public.link_account_auth_user(p_account_id INTEGER)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid UUID := auth.uid();
  v_jwt_email TEXT := lower(TRIM(COALESCE(auth.jwt() ->> 'email', '')));
BEGIN
  IF v_uid IS NULL OR v_jwt_email = '' THEN
    RETURN;
  END IF;

  UPDATE public."Accounts"
  SET "AuthUserId" = v_uid
  WHERE "AccountId" = p_account_id
    AND "IsActive" = TRUE
    AND lower(TRIM(COALESCE("Email", ''))) = v_jwt_email
    AND ("AuthUserId" IS NULL OR "AuthUserId" = v_uid);
END;
$$;

-- 7. RPC đặt lại mật khẩu: BẮT BUỘC phiên JWT OTP khớp đúng Email
DROP FUNCTION IF EXISTS public.reset_account_password(TEXT, TEXT);
CREATE OR REPLACE FUNCTION public.reset_account_password(
  p_email TEXT,
  p_new_password TEXT
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
DECLARE
  v_jwt_email TEXT := lower(TRIM(COALESCE(auth.jwt() ->> 'email', '')));
  v_target_email TEXT := lower(TRIM(COALESCE(p_email, '')));
  v_updated INTEGER;
BEGIN
  IF auth.uid() IS NULL OR v_jwt_email = '' OR v_jwt_email <> v_target_email THEN
    RAISE EXCEPTION 'Phiên xác thực OTP không hợp lệ hoặc không khớp Email.';
  END IF;

  IF char_length(COALESCE(p_new_password, '')) < 6 THEN
    RAISE EXCEPTION 'Mật khẩu mới phải có ít nhất 6 ký tự.';
  END IF;

  UPDATE public."Accounts"
  SET "PasswordHash" = crypt(p_new_password, gen_salt('bf')),
      "AuthUserId" = COALESCE("AuthUserId", auth.uid())
  WHERE lower(TRIM(COALESCE("Email", ''))) = v_target_email
    AND "IsActive" = TRUE;

  GET DIAGNOSTICS v_updated = ROW_COUNT;
  IF v_updated = 0 THEN
    RAISE EXCEPTION 'Không tìm thấy tài khoản hoạt động gắn với Email này.';
  END IF;
END;
$$;

-- 8. Thu hồi quyền đọc PasswordHash trực tiếp từ client (anon & authenticated)
REVOKE SELECT ON public."Accounts" FROM anon, authenticated;
GRANT SELECT (
  "AccountId",
  "Username",
  "Role",
  "FullName",
  "Phone",
  "Email",
  "Avatar",
  "Gender",
  "BranchId",
  "IsActive",
  "JoinDate",
  "CreatedAt",
  "AuthUserId"
) ON public."Accounts" TO anon, authenticated;

-- Cấp quyền EXECUTE đúng mức tối thiểu
REVOKE ALL ON FUNCTION public.login_account(TEXT, TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.login_account(TEXT, TEXT) TO anon, authenticated;

REVOKE ALL ON FUNCTION public.check_username_exists(TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.check_username_exists(TEXT) TO anon, authenticated;

REVOKE ALL ON FUNCTION public.check_active_email_exists(TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.check_active_email_exists(TEXT) TO anon, authenticated;

REVOKE ALL ON FUNCTION public.get_account_session_status(INTEGER) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.get_account_session_status(INTEGER) TO anon, authenticated;

REVOKE ALL ON FUNCTION public.link_account_auth_user(INTEGER) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.link_account_auth_user(INTEGER) TO authenticated;

REVOKE ALL ON FUNCTION public.reset_account_password(TEXT, TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.reset_account_password(TEXT, TEXT) TO authenticated;

-- 9. Các hàm helper phục vụ RLS theo vai trò & chi nhánh (dùng ở migration RLS)
CREATE OR REPLACE FUNCTION public.current_app_account()
RETURNS TABLE(
  "AccountId" INTEGER,
  "Role" INTEGER,
  "BranchId" INTEGER,
  "Email" VARCHAR,
  "IsActive" BOOLEAN
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT
    a."AccountId",
    a."Role",
    a."BranchId",
    a."Email",
    a."IsActive"
  FROM public."Accounts" a
  WHERE a."IsActive" = TRUE
    AND (
      (auth.uid() IS NOT NULL AND a."AuthUserId" = auth.uid())
      OR (
        COALESCE(auth.jwt() ->> 'email', '') <> ''
        AND lower(COALESCE(a."Email", '')) = lower(auth.jwt() ->> 'email')
      )
    )
  ORDER BY (a."AuthUserId" = auth.uid()) DESC
  LIMIT 1;
$$;

CREATE OR REPLACE FUNCTION public.current_app_account_id()
RETURNS INTEGER
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT "AccountId" FROM public.current_app_account() LIMIT 1;
$$;

CREATE OR REPLACE FUNCTION public.current_app_role()
RETURNS INTEGER
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT "Role" FROM public.current_app_account() LIMIT 1;
$$;

CREATE OR REPLACE FUNCTION public.current_app_branch()
RETURNS INTEGER
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT "BranchId" FROM public.current_app_account() LIMIT 1;
$$;

CREATE OR REPLACE FUNCTION public.is_owner()
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT COALESCE(public.current_app_role() = 0, FALSE);
$$;

CREATE OR REPLACE FUNCTION public.is_manager_or_owner()
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT COALESCE(public.current_app_role() IN (0, 2), FALSE);
$$;

CREATE OR REPLACE FUNCTION public.is_staff_or_above()
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT COALESCE(public.current_app_role() IN (0, 1, 2, 4, 5), FALSE);
$$;
