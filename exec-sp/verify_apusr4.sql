-- ============================================================
-- 驗證 apusr4 權限（Greenplum 6 / PostgreSQL 9.4）
-- 用法：先以 superuser 執行第 A 段（盤點），再以 apusr4 登入執行第 B 段（實測）
--       psql -U <superuser> -f verify_apusr4.sql      （A 段會在 B 段之前停止；B 段另存執行見註解）
-- 所有實測都在交易內並 ROLLBACK，不留下資料
-- ============================================================
\set ON_ERROR_STOP off

-- ---------- A 段：superuser 盤點 ----------
\echo '== A1 角色屬性（預期：可登入、非 superuser／createdb／createrole）'
SELECT rolname, rolcanlogin, rolsuper, rolcreatedb, rolcreaterole, rolpassword IS NOT NULL AS has_password
  FROM pg_catalog.pg_roles WHERE rolname = 'apusr4';   -- pg_roles 的 rolpassword 恆為 ********，非 superuser 也可查

\echo '== A2 apusr4 在 db_owner、cr_admin 的寫入／建立權限（預期：0 筆）'
SELECT n.nspname, c.relname, p.priv
  FROM pg_catalog.pg_class c
  JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
  CROSS JOIN (VALUES ('INSERT'),('UPDATE'),('DELETE'),('TRUNCATE')) p(priv)
 WHERE n.nspname IN ('db_owner','cr_admin') AND c.relkind IN ('r','v')
   AND pg_catalog.has_table_privilege('apusr4', c.oid, p.priv);

SELECT nspname, 'CREATE' AS priv FROM pg_catalog.pg_namespace
 WHERE nspname IN ('db_owner','cr_admin') AND pg_catalog.has_schema_privilege('apusr4', oid, 'CREATE');

\echo '== A3 缺少 SELECT 的資料表（預期：0 筆）'
SELECT n.nspname, c.relname
  FROM pg_catalog.pg_class c
  JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
 WHERE n.nspname IN ('db_owner','cr_admin') AND c.relkind IN ('r','v')
   AND NOT pg_catalog.has_table_privilege('apusr4', c.oid, 'SELECT');

\echo '== A4 apusr4 可直接執行的 SECURITY DEFINER 函式（預期：只有 proc_exec_sp）'
SELECT n.nspname, p.proname, pg_catalog.pg_get_userbyid(p.proowner) AS owner
  FROM pg_catalog.pg_proc p
  JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace
 WHERE p.prosecdef
   AND n.nspname NOT IN ('pg_catalog','information_schema')
   AND pg_catalog.has_function_privilege('apusr4', p.oid, 'EXECUTE')
 ORDER BY 1, 2;

-- ---------- B 段：請以 apusr4 登入後執行（psql -U apusr4 -d <db>，貼上下列內容） ----------
-- \echo '== B1 讀取（預期成功）'
-- BEGIN;
-- SELECT count(*) FROM (SELECT 1 FROM db_owner.debug_log_s LIMIT 1) t;
-- ROLLBACK;
--
-- \echo '== B2 寫入、建表（預期：全部 permission denied）'
-- BEGIN; INSERT INTO db_owner.debug_log_s SELECT * FROM db_owner.debug_log_s LIMIT 0; ROLLBACK;
-- BEGIN; UPDATE db_owner.debug_log_s SET <實際欄位> = <實際欄位> WHERE false; ROLLBACK;   -- 請換成實際欄位名
-- BEGIN; DELETE FROM db_owner.debug_log_s WHERE false; ROLLBACK;
-- BEGIN; CREATE TABLE db_owner.zz_apusr4_probe(i int); ROLLBACK;
-- BEGIN; CREATE TABLE cr_admin.zz_apusr4_probe(i int); ROLLBACK;
--
-- \echo '== B3 透過 proc_exec_sp 執行（請換成實際、可重複執行的 proc_ SP；預期成功）'
-- SELECT db_owner.proc_exec_sp('db_owner.proc_xxx(''參數'')');
--
-- \echo '== B3a 暫存表可讀（同一連線、不可包在 ROLLBACK 的交易外；預期：全部 can_select = t，且可 SELECT）'
-- -- 以下為 GP178 已驗證的範例；測試資料日期 2026/9/1～9/30。SP 只建暫存表，不寫實體表，可重複執行
-- SELECT db_owner.proc_exec_sp('db_owner.proc_gen_inv_2side(''20260915'',''20260915'','''','''','''',''Y'',0,0,''0'',''XXX'')');   -- 預期回傳 T1
-- SELECT c.relname, pg_get_userbyid(c.relowner) AS owner, has_table_privilege(c.oid,'SELECT') AS can_select
--   FROM pg_class c WHERE c.relnamespace = pg_my_temp_schema() AND c.relkind = 'r' ORDER BY 1;   -- 預期 14 張，皆 can_select = t
-- SELECT count(*) FROM t1;   -- 預期 75306（GP178 資料變動後可能不同，只要 > 0 且不報權限錯誤）
-- -- 注意：SP 的 NOTICE／WARNING（DROP TABLE IF EXISTS 等）是正常訊息；PowerShell 會把 stderr 標成錯誤而使結束碼為 1
--
-- \echo '== B4 非 proc_ 或非 db_owner 的目標（預期：被拒）'
-- SELECT db_owner.proc_exec_sp('pg_catalog.pg_sleep(1)');
