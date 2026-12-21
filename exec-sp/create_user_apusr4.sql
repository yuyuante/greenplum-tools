-- ============================================================
-- 建立 apusr4：只能透過 db_owner.proc_exec_sp 執行 SP 的使用者
-- 適用平台：Greenplum 6（PostgreSQL 9.4）
-- 權限範圍：連線資料庫、proc_exec_sp 的 EXECUTE、
--           db_owner 與 cr_admin 的 USAGE，以及兩個 Schema 現有及未來新增資料表的 SELECT；
--           無任何 INSERT／UPDATE／DELETE
-- 用法    ：以部署帳號（資料表與函式擁有者）執行，密碼由命令列傳入，不寫在檔案內
--           psql -v apusr4_password='<密碼>' -f create_user_apusr4.sql
-- 前提    ：db_owner.proc_exec_sp 已部署（見 db_owner.fun_proc_exec_sp.sql）
-- ============================================================
\set ON_ERROR_STOP on

-- 1. 建立角色（已存在時會失敗，不覆蓋既有角色）
CREATE ROLE apusr4 LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE PASSWORD :'apusr4_password';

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
--    預設權限只對「建立資料表的角色」生效，故依各 Schema 現有資料表的擁有者逐一設定；
--    之後由其他角色建立的資料表需另行授權
DO $$
DECLARE
    v_schema TEXT;   -- 開放唯讀的 Schema
    v_owner  TEXT;   -- 該 Schema 內資料表的擁有者
BEGIN
    FOREACH v_schema IN ARRAY ARRAY['db_owner', 'cr_admin'] LOOP
        EXECUTE FORMAT('GRANT USAGE ON SCHEMA %I TO apusr4', v_schema);
        EXECUTE FORMAT('GRANT SELECT ON ALL TABLES IN SCHEMA %I TO apusr4', v_schema);

        FOR v_owner IN
            SELECT DISTINCT pg_catalog.pg_get_userbyid(c.relowner)
              FROM pg_catalog.pg_class c
              JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
             WHERE n.nspname = v_schema
               AND c.relkind IN ('r', 'v')
        LOOP
            EXECUTE FORMAT('ALTER DEFAULT PRIVILEGES FOR ROLE %I IN SCHEMA %I GRANT SELECT ON TABLES TO apusr4', v_owner, v_schema);
        END LOOP;
    END LOOP;
END
$$;
