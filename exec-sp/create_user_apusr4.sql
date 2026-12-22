-- ============================================================
-- 建立 apusr4：只能透過 db_owner.proc_exec_sp 執行 SP 的使用者
-- 適用平台：Greenplum 6（PostgreSQL 9.4）
-- 權限範圍：連線資料庫、proc_exec_sp 的 EXECUTE、
--           db_owner 與 cr_admin 的 USAGE，以及兩個 Schema 現有及未來新增資料表的 SELECT；
--           無任何 INSERT／UPDATE／DELETE
-- 用法    ：以 superuser 部署帳號執行；密碼在執行時以 \password 互動輸入，不經命令列參數與 shell 歷史
--           （psql 於用戶端雜湊後送出；伺服器若設 log_statement 為 ddl／all，雜湊值仍會被記錄）
--           還原：先盤點 apusr4 持有的物件；確認可一併刪除才用 DROP OWNED BY apusr4; DROP ROLE apusr4;（見 README）
--           psql -f create_user_apusr4.sql
-- 前提    ：1. db_owner.proc_exec_sp 已部署（見 db_owner.fun_proc_exec_sp.sql）。
--           2. 執行帳號須是 superuser（密碼檢查要讀 pg_authid，預設權限要以各資料表擁有者的身分設定）；
--              授權交易失敗時只會還原授權，角色與密碼已提交，維持 NOLOGIN，須 DROP ROLE 後重跑。
-- 注意    ：不收回 PUBLIC 預設的資料庫 TEMP 與 public Schema CREATE 權限（會影響其他帳號），
--           也不排除 db_owner 的 debug_log_s、debug_log_f（使用者要求讀取全部資料表）。
-- ============================================================
\set ON_ERROR_STOP on

-- 1. 建立角色並設定密碼。\password 須等人工輸入，不放在持有大量鎖的授權交易內；
--    角色先以 NOLOGIN 建立，密碼確認與授權全部成功後，才在授權交易最後改為 LOGIN；
--    中途失敗只會留下不能登入的角色（重跑前先 DROP ROLE apusr4）。
--    已存在的角色會使 CREATE ROLE 失敗而停止，不覆蓋。
CREATE ROLE apusr4 NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE;
\password apusr4

-- 密碼未設定，或是空密碼（psql 9.4 對空字串仍會送出 md5 雜湊）時停止；
-- 角色此時仍是 NOLOGIN，停止後不會留下可登入的角色
DO $$
BEGIN
    IF (SELECT rolpassword IS NULL OR rolpassword = 'md5' || md5('apusr4')
          FROM pg_catalog.pg_authid WHERE rolname = 'apusr4') THEN
        RAISE EXCEPTION '密碼未設定，已停止（請 DROP ROLE apusr4 後重跑）';
    END IF;
END
$$;

-- 其餘授權在同一交易內，任一步失敗就整批還原
BEGIN;

-- 2. 資料庫連線權限（資料庫名稱取目前連線的資料庫）
DO $$
BEGIN
    EXECUTE FORMAT('GRANT CONNECT ON DATABASE %I TO apusr4', current_database());
END
$$;

-- 3. 唯一可執行的 SP 執行器；實際寫入由函式擁有者的權限完成
GRANT EXECUTE ON FUNCTION db_owner.proc_exec_sp(TEXT) TO apusr4;

-- 4. 可唯讀的 Schema：USAGE（不給 CREATE，無法建立物件）、現有資料表與檢視表 SELECT、
--    未來新增資料表自動 SELECT。
--    預設權限只對「建立資料表的角色」生效，故對各 Schema 現有資料表的擁有者與 Schema 擁有者逐一設定
--    （Schema 內還沒有資料表時，仍會設定 Schema 擁有者）；之後由其他角色建立的資料表需另行授權
DO $$
DECLARE
    v_schema TEXT;   -- 開放唯讀的 Schema
    v_owner  TEXT;   -- 該 Schema 內資料表的擁有者，以及 Schema 擁有者
BEGIN
    FOREACH v_schema IN ARRAY ARRAY['db_owner', 'cr_admin'] LOOP
        EXECUTE FORMAT('GRANT USAGE ON SCHEMA %I TO apusr4', v_schema);
        EXECUTE FORMAT('GRANT SELECT ON ALL TABLES IN SCHEMA %I TO apusr4', v_schema);

        FOR v_owner IN
            SELECT pg_catalog.pg_get_userbyid(c.relowner)
              FROM pg_catalog.pg_class c
              JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
             WHERE n.nspname = v_schema
               AND c.relkind IN ('r', 'v')
            UNION
            SELECT pg_catalog.pg_get_userbyid(n.nspowner)
              FROM pg_catalog.pg_namespace n
             WHERE n.nspname = v_schema
        LOOP
            EXECUTE FORMAT('ALTER DEFAULT PRIVILEGES FOR ROLE %I IN SCHEMA %I GRANT SELECT ON TABLES TO apusr4', v_owner, v_schema);
        END LOOP;
    END LOOP;
END
$$;

-- 6. 全部授權成功後才允許登入
-- 開放登入前在同一交易內再確認一次：角色仍存在、密碼仍有效（查無角色視同未設定）
DO $$
BEGIN
    IF COALESCE((SELECT rolpassword IS NULL OR rolpassword = 'md5' || md5('apusr4')
                   FROM pg_catalog.pg_authid WHERE rolname = 'apusr4'), TRUE) THEN
        RAISE EXCEPTION '密碼未設定或角色不存在，不開放登入';
    END IF;
END
$$;
ALTER ROLE apusr4 LOGIN;

COMMIT;