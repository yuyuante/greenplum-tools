CREATE OR REPLACE FUNCTION db_owner.proc_exec_sp(
    p_sp_call TEXT   -- 被執行的 SP 完整呼叫，例如 db_owner.proc_gen_daily_report('20261201')
)
RETURNS TEXT
LANGUAGE plpgsql
SECURITY DEFINER                       -- 以擁有者權限執行被呼叫的 SP；使用者本身只需 EXECUTE 此函式
SET search_path = db_owner, pg_temp    -- 固定 search_path，防止被同名暫存物件劫持
AS $$
<<LMAIN>>
DECLARE
    -- Debug 固定宣告變數
    v_debug_date        TEXT;        -- 執行日期
    v_debug_start_time  TEXT;        -- 執行開始時間
    v_debug_func_schema TEXT;        -- 所在 Schema
    v_debug_func_name   TEXT;        -- Function 名稱
    v_debug_msg_id      TEXT;        -- 目前執行段落代碼
    v_debug_msg_desc    TEXT;        -- 目前執行段落描述
    v_t1                TEXT;        -- 例外：message_text
    v_t2                TEXT;        -- 例外：returned_sqlstate
    v_t3                TEXT;        -- 例外：pg_exception_context
    v_debug_me          TEXT := NULL; -- 累積 debug 訊息字串

    -- 業務邏輯變數
    v_m        TEXT[];               -- 呼叫字串解析結果：{schema, 函式名, 參數字串}
    v_schema   TEXT;                 -- 目標 SP 的 Schema（小寫）
    v_name     TEXT;                 -- 目標 SP 名稱（小寫）
    v_args     TEXT;                 -- 目標 SP 的參數字串（僅允許常值）
    v_cnt      INT;                  -- 目標 SP 在 pg_proc 的符合筆數
    v_sqlcmd   TEXT;                 -- 實際執行的命令
    v_result   TEXT;                 -- 目標 SP 的回傳值（原樣轉傳）
    v_rec      RECORD;               -- 迴圈用：目標 SP 建立的暫存表

    -- 單一常值：字串（'' 為跳脫的單引號）、數字、NULL、TRUE、FALSE，可接 ::型別
    c_lit      CONSTANT TEXT := '(''([^'']|'''')*''|[+-]?[0-9]+(\.[0-9]+)?|NULL|TRUE|FALSE)(::[a-z_][a-z0-9_]*)?';
BEGIN
/****************************************************************
** 安全等級 : 機密
** 程序代碼 : db_owner.proc_exec_sp
** 程序名稱 : 通用 SP 執行器
** 設 計 者 :
** 編碼日期 : 2026-12-17
** 說    明 : 以 SECURITY DEFINER 代使用者執行 db_owner.proc_* 開頭的 SP。
**            輸入為 SP 完整呼叫字串（含 Schema 與參數），僅允許常值參數，
**            以避免擁有者權限被用來執行任意 SQL。回傳目標 SP 的回傳值。
** 資 料 表 : pg_catalog.pg_proc         ([R]ead)
**            db_owner.debug_log_s       ([W]rite)
**            db_owner.debug_log_f       ([W]rite)
** 異動日期 :
** 異動人員 :
** 異動說明 :
*****************************************************************/
/*
參數：p_sp_call  目標 SP 完整呼叫（Schema 必填，不加引號；參數僅限字串、數字、NULL、TRUE、FALSE，可接 ::型別）
測試參數：SELECT db_owner.proc_exec_sp('db_owner.proc_gen_daily_report(''20261201'')');
回傳值：目標 SP 的回傳值（如 'T1,T2' 或 'S'）；目標 SP 建立的暫存表留在同一 session，可直接查詢
*/
    -- ========================================================
    -- 【01000】初始化 Debug 資訊
    -- ========================================================
    SELECT * FROM db_owner.func_init_dateandtime_out()
        INTO v_debug_date, v_debug_start_time;

    v_debug_func_schema := current_schema();
    GET DIAGNOSTICS v_debug_func_name = PG_CONTEXT;
    SELECT * FROM db_owner.func_fname_sname_out(v_debug_func_name)
        INTO v_debug_func_schema, v_debug_func_name;

    -- 目標 SP 的參數可能含敏感資料，PARAM 只記錄「有無輸入」，不記錄內容
    v_debug_msg_id   := 'PARAM';
    v_debug_msg_desc := 'SELECT ' || v_debug_func_schema || '.' || v_debug_func_name
                        || '(' || CASE WHEN $1 IS NULL THEN 'NULL' ELSE '''***''' END || ')';
    SELECT db_owner.func_gen_debug_me(
        v_debug_me, v_debug_date, v_debug_start_time,
        v_debug_func_schema, v_debug_func_name,
        v_debug_msg_id, v_debug_msg_desc
    ) INTO v_debug_me;

    -- ========================================================
    -- 【00001】解析並驗證呼叫格式
    -- ========================================================
    -- 格式必須是「schema.name(參數)」，名稱僅限未加引號的識別字；
    -- 錯誤訊息一律不回顯輸入內容，避免參數中的敏感資料外洩
    v_m := regexp_matches(p_sp_call,
        '^[[:space:]]*([a-z_][a-z0-9_]*)[[:space:]]*\.[[:space:]]*([a-z_][a-z0-9_]*)[[:space:]]*\((.*)\)[[:space:]]*;?[[:space:]]*$',
        'i');
    IF v_m IS NULL THEN
        RAISE EXCEPTION 'proc_exec_sp: 呼叫格式不正確，須為 schema.name(參數)';
    END IF;
    v_schema := LOWER(v_m[1]);
    v_name   := LOWER(v_m[2]);
    v_args   := v_m[3];

    -- 參數必須完全由常值組成（可為空）；括號、分號、註解、子查詢、函式呼叫皆無法通過
    IF v_args !~* ('^[[:space:]]*(' || c_lit || '([[:space:]]*,[[:space:]]*' || c_lit || ')*)?[[:space:]]*$') THEN
        RAISE EXCEPTION 'proc_exec_sp: 參數僅允許字串、數字、NULL、TRUE、FALSE 常值';
    END IF;
    -- 反斜線在 standard_conforming_strings = off 時可跳脫單引號，一律拒絕
    IF POSITION(CHR(92) IN v_args) > 0 THEN
        RAISE EXCEPTION 'proc_exec_sp: 參數不得含反斜線';
    END IF;
  -----------------------------------------------------------------------------------------------------------------------------------------------------------------------
  SELECT db_owner.func_gen_debug_me(v_debug_me, v_debug_date, v_debug_start_time, v_debug_func_schema, v_debug_func_name, '00001', '解析並驗證呼叫格式') INTO v_debug_me;
  -----------------------------------------------------------------------------------------------------------------------------------------------------------------------

    -- ========================================================
    -- 【00002】檢查目標 SP
    -- ========================================================
    -- 只允許 proc_ 開頭的 SP（\_ 跳脫底線萬用字元），排除系統 Schema 與 proc_exec_sp 自身
    SELECT COUNT(*) INTO v_cnt
      FROM pg_catalog.pg_proc p
      JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace
     WHERE n.nspname = v_schema
       AND p.proname = v_name
       AND p.proname LIKE 'proc\_%'
       AND p.proname <> 'proc_exec_sp'   -- 排除自身，避免遞迴呼叫
       AND n.nspname NOT IN ('pg_catalog', 'information_schema');
    IF v_cnt = 0 THEN
        RAISE EXCEPTION 'proc_exec_sp: 找不到可執行的 SP（須為 proc_ 開頭）：%.%', v_schema, v_name;
    END IF;
  ---------------------------------------------------------------------------------------------------------------------------------------------------------------
  SELECT db_owner.func_gen_debug_me(v_debug_me, v_debug_date, v_debug_start_time, v_debug_func_schema, v_debug_func_name, '00002', '檢查目標SP') INTO v_debug_me;
  ---------------------------------------------------------------------------------------------------------------------------------------------------------------

    -- ========================================================
    -- 【00003】執行目標 SP
    -- ========================================================
    -- 名稱以 %I 處理識別字；參數已通過常值驗證，直接串接
    v_sqlcmd := FORMAT('SELECT %I.%I(%s)', v_schema, v_name, v_args);
    EXECUTE v_sqlcmd INTO v_result;
  ---------------------------------------------------------------------------------------------------------------------------------------------------------------
  SELECT db_owner.func_gen_debug_me(v_debug_me, v_debug_date, v_debug_start_time, v_debug_func_schema, v_debug_func_name, '00003', '執行目標SP') INTO v_debug_me;
  ---------------------------------------------------------------------------------------------------------------------------------------------------------------

    -- ========================================================
    -- 【00004】授與呼叫者讀取暫存表
    -- ========================================================
    -- SECURITY DEFINER 下，目標 SP 建立的暫存表擁有者是函式擁有者，呼叫者無法查詢；
    -- 只授與 SELECT（不給寫入），對象為實際登入者 session_user
    FOR v_rec IN
        SELECT c.relname
          FROM pg_catalog.pg_class c
         WHERE c.relnamespace = pg_catalog.pg_my_temp_schema()
           AND c.relkind = 'r'
           AND c.relowner <> (SELECT r.oid FROM pg_catalog.pg_roles r WHERE r.rolname = session_user)
    LOOP
        EXECUTE FORMAT('GRANT SELECT ON pg_temp.%I TO %I', v_rec.relname, session_user);
    END LOOP;
  -------------------------------------------------------------------------------------------------------------------------------------------------------------------------
  SELECT db_owner.func_gen_debug_me(v_debug_me, v_debug_date, v_debug_start_time, v_debug_func_schema, v_debug_func_name, '00004', '授與呼叫者讀取暫存表') INTO v_debug_me;
  -------------------------------------------------------------------------------------------------------------------------------------------------------------------------

    -- ========================================================
    -- 【99999】程式結尾
    -- ========================================================
  ---------------------------------------------------------------------------------------------------------------------------------------------------
  SELECT db_owner.func_gen_debug_me(v_debug_me, v_debug_date, v_debug_start_time, v_debug_func_schema, v_debug_func_name, 'END', '') INTO v_debug_me;
  ---------------------------------------------------------------------------------------------------------------------------------------------------
    PERFORM db_owner.func_py_insert_debug(
        'insert into db_owner.debug_log_s ' || v_debug_me || ')'
    );

    RETURN v_result;   -- 原樣轉傳目標 SP 的回傳值

EXCEPTION WHEN OTHERS THEN
    PERFORM db_owner.func_py_insert_debug(
        'insert into db_owner.debug_log_f ' || v_debug_me || ')'
    );
    GET STACKED DIAGNOSTICS
        v_t1 = MESSAGE_TEXT,
        v_t2 = RETURNED_SQLSTATE,
        v_t3 = PG_EXCEPTION_CONTEXT;
    v_t1 := 'SQLSTATE ' || v_t2 || '  ' || v_t1 || '  ' || v_t3;
    RAISE EXCEPTION '%', v_t1;

END LMAIN;
$$;

-- 只有指定使用者能呼叫（函式預設授權給 PUBLIC，須先收回）
REVOKE ALL ON FUNCTION db_owner.proc_exec_sp(TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION db_owner.proc_exec_sp(TEXT) TO apusr4;
