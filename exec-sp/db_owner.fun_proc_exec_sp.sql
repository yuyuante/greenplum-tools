-- 部署時函式建立與收回 PUBLIC 的 EXECUTE 在同一交易內完成，避免中間有人能呼叫
BEGIN;

CREATE OR REPLACE FUNCTION db_owner.proc_exec_sp(
    p_sp_call TEXT   -- 被執行的 SP 完整呼叫，例如 db_owner.proc_gen_daily_report('20261201')
)
RETURNS TEXT
LANGUAGE plpgsql
SECURITY DEFINER                       -- 以擁有者權限執行被呼叫的 SP；使用者本身只需 EXECUTE 此函式
EXECUTE ON MASTER                      -- 只能在 master 執行，避免被分散式查詢派送到 segment
SET search_path = db_owner, pg_temp    -- 固定 search_path；pg_temp 放最後，未限定名稱不會先解析到呼叫者的暫存物件
SET standard_conforming_strings = on   -- 固定字串常值規則，驗證用的正規表示式與 LIKE 不受呼叫者設定影響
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
    v_debug_me          TEXT := NULL; -- 累積 debug 訊息字串

    -- 業務邏輯變數
    v_m        TEXT[];               -- 呼叫字串解析結果：{schema, 函式名, 參數字串}
    v_schema   TEXT;                 -- 目標 SP 的 Schema（小寫）
    v_name     TEXT;                 -- 目標 SP 名稱（小寫）
    v_args     TEXT;                 -- 目標 SP 的參數字串（僅允許常值）
    v_total    INT;                  -- db_owner 內同名函式筆數（含各種多載）
    v_ok       INT;                  -- 其中符合全部條件的筆數
    v_sqlcmd   TEXT;                 -- 實際執行的命令
    v_result   TEXT;                 -- 目標 SP 的回傳值（原樣轉傳）
    v_before   OID[];                -- 執行前已存在的暫存表，之後只授權本次新建的
    v_rec      RECORD;               -- 迴圈用：目標 SP 本次新建的暫存表

    -- 單一常值：字串（'' 為跳脫的單引號）、數字、NULL、TRUE、FALSE；不支援 ::型別（避免解析到呼叫者自建的型別）
    c_lit      CONSTANT TEXT := '(''([^'']|'''')*''|[+-]?[0-9]+([.][0-9]+)?|NULL|TRUE|FALSE)';
BEGIN
/****************************************************************
** 安全等級 : 機密
** 程序代碼 : db_owner.proc_exec_sp
** 程序名稱 : 通用 SP 執行器
** 設 計 者 :
** 編碼日期 : 2026-12-21
** 說    明 : 以 SECURITY DEFINER 代使用者執行 db_owner 內 proc_ 開頭的 SP。
**            輸入為 SP 完整呼叫字串（含 Schema 與參數），僅允許常值參數（不含型別轉換），
**            以避免擁有者權限被用來執行任意 SQL。回傳目標 SP 的回傳值。
**            目標限定：Schema 為 db_owner、擁有者為本函式擁有者、非彙總與窗函式、不回傳多列。
**            錯誤訊息：本函式自己的驗證訊息原樣回傳；其餘錯誤（含目標 SP 失敗）只回傳
**            固定文字與 SQLSTATE，不附原訊息與 context，避免參數值外洩。
** 資 料 表 : pg_catalog.pg_proc         ([R]ead)
**            pg_catalog.pg_class        ([R]ead)
**            pg_catalog.pg_roles        ([R]ead)
**            db_owner.debug_log_s       ([W]rite)
**            db_owner.debug_log_f       ([W]rite)
** 異動日期 :
** 異動人員 :
** 異動說明 :
*****************************************************************/
/*
參數：p_sp_call  目標 SP 完整呼叫（Schema 必為 db_owner，不加引號；參數僅限字串、數字、NULL、TRUE、FALSE）
測試參數：SELECT db_owner.proc_exec_sp('db_owner.proc_gen_daily_report(''20261201'')');
回傳值：目標 SP 的回傳值（如 'T1,T2' 或 'S'）；目標 SP 本次新建的暫存表留在同一 session，
        且已授與呼叫者（session_user）SELECT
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
    -- 格式必須是「db_owner.name(參數)」，名稱僅限未加引號的識別字；
    -- 規則一律用方括號表示字元（[.] [(] [)]），不依賴反斜線跳脫；
    -- 錯誤訊息一律使用固定文字，不回顯輸入內容，避免參數中的敏感資料外洩
    v_m := regexp_matches(p_sp_call,
        '^[[:space:]]*([a-z_][a-z0-9_]*)[[:space:]]*[.][[:space:]]*([a-z_][a-z0-9_]*)[[:space:]]*[(](.*)[)][[:space:]]*;?[[:space:]]*$',
        'i');
    IF v_m IS NULL THEN
        RAISE EXCEPTION 'proc_exec_sp: 呼叫格式不正確，須為 db_owner.name(參數)';
    END IF;
    v_schema := LOWER(v_m[1]);
    v_name   := LOWER(v_m[2]);
    v_args   := v_m[3];

    -- 只允許 db_owner：其他 Schema（含呼叫者可建立物件的暫存 Schema、public）都不執行
    IF v_schema <> 'db_owner' THEN
        RAISE EXCEPTION 'proc_exec_sp: Schema 須為 db_owner';
    END IF;

    -- 參數必須完全由常值組成（可為空）；括號、分號、註解、子查詢、函式呼叫、型別轉換皆無法通過
    IF v_args !~* ('^[[:space:]]*(' || c_lit || '([[:space:]]*,[[:space:]]*' || c_lit || ')*)?[[:space:]]*$') THEN
        RAISE EXCEPTION 'proc_exec_sp: 參數僅允許字串、數字、NULL、TRUE、FALSE 常值';
    END IF;
    -- 已固定 standard_conforming_strings = on，反斜線不會跳脫；仍一律拒絕，作為額外防護
    IF POSITION(CHR(92) IN v_args) > 0 THEN
        RAISE EXCEPTION 'proc_exec_sp: 參數不得含反斜線';
    END IF;
  -----------------------------------------------------------------------------------------------------------------------------------------------------------------------
  SELECT db_owner.func_gen_debug_me(v_debug_me, v_debug_date, v_debug_start_time, v_debug_func_schema, v_debug_func_name, '00001', '解析並驗證呼叫格式') INTO v_debug_me;
  -----------------------------------------------------------------------------------------------------------------------------------------------------------------------

    -- ========================================================
    -- 【00002】檢查目標 SP
    -- ========================================================
    -- 同名的所有多載都必須符合條件才放行（避免多載解析到不合格的函式）：
    -- proc_ 開頭、擁有者為本函式擁有者（current_user）、非彙總與窗函式、不回傳多列、不是本函式自身
    SELECT COUNT(*),
           COALESCE(SUM(CASE WHEN LEFT(p.proname, 5) = 'proc_'
                              AND p.proname <> 'proc_exec_sp'
                              AND p.proowner = (SELECT r.oid FROM pg_catalog.pg_roles r WHERE r.rolname = current_user)
                              AND NOT p.proisagg
                              AND NOT p.proiswindow
                              AND NOT p.proretset
                             THEN 1 ELSE 0 END), 0)
      INTO v_total, v_ok
      FROM pg_catalog.pg_proc p
      JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace
     WHERE n.nspname = 'db_owner'
       AND p.proname = v_name;
    IF v_total = 0 OR v_total <> v_ok THEN
        RAISE EXCEPTION 'proc_exec_sp: 找不到可執行的 SP（須為 db_owner 內 proc_ 開頭、單一回傳值）';
    END IF;
  ---------------------------------------------------------------------------------------------------------------------------------------------------------------
  SELECT db_owner.func_gen_debug_me(v_debug_me, v_debug_date, v_debug_start_time, v_debug_func_schema, v_debug_func_name, '00002', '檢查目標SP') INTO v_debug_me;
  ---------------------------------------------------------------------------------------------------------------------------------------------------------------

    -- ========================================================
    -- 【00003】執行目標 SP
    -- ========================================================
    -- 先記下既有暫存表，執行後只授權本次新建的；名稱以 %I 處理識別字，參數已通過常值驗證，直接串接
    v_before := ARRAY(SELECT c.oid FROM pg_catalog.pg_class c
                       WHERE c.relnamespace = pg_catalog.pg_my_temp_schema() AND c.relkind = 'r');
    v_sqlcmd := FORMAT('SELECT %I.%I(%s)', v_schema, v_name, v_args);
    EXECUTE v_sqlcmd INTO v_result;
  ---------------------------------------------------------------------------------------------------------------------------------------------------------------
  SELECT db_owner.func_gen_debug_me(v_debug_me, v_debug_date, v_debug_start_time, v_debug_func_schema, v_debug_func_name, '00003', '執行目標SP') INTO v_debug_me;
  ---------------------------------------------------------------------------------------------------------------------------------------------------------------

    -- ========================================================
    -- 【00004】授與呼叫者讀取暫存表
    -- ========================================================
    -- SECURITY DEFINER 下，目標 SP 建立的暫存表擁有者是函式擁有者，呼叫者無法查詢；
    -- 只授與 SELECT（不給寫入），範圍限於本次新建且由函式擁有者持有的暫存表，對象為實際登入者 session_user
    IF session_user <> current_user THEN
        FOR v_rec IN
            SELECT c.relname
              FROM pg_catalog.pg_class c
             WHERE c.relnamespace = pg_catalog.pg_my_temp_schema()
               AND c.relkind = 'r'
               AND NOT (c.oid = ANY (v_before))
               AND c.relowner = (SELECT r.oid FROM pg_catalog.pg_roles r WHERE r.rolname = current_user)
        LOOP
            EXECUTE FORMAT('GRANT SELECT ON pg_temp.%I TO %I', v_rec.relname, session_user);
        END LOOP;
    END IF;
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
        v_t2 = RETURNED_SQLSTATE;
    -- 刻意與標準結構不同：不附 PG_EXCEPTION_CONTEXT，也不回傳非本函式產生的原訊息，
    -- 因為型別轉換失敗與目標 SP 的錯誤訊息可能帶出參數值（含敏感資料）
    IF v_t1 LIKE 'proc_exec_sp: %' THEN
        RAISE EXCEPTION '%', v_t1;   -- 本函式自己的驗證訊息，內容固定、不含輸入
    END IF;
    RAISE EXCEPTION USING ERRCODE = v_t2, MESSAGE = 'proc_exec_sp: 目標 SP 執行失敗，SQLSTATE ' || v_t2;

END LMAIN;
$$;

-- 只有指定使用者能呼叫（函式預設授權給 PUBLIC，須先收回）；授權由 create_user_apusr4.sql 負責
REVOKE ALL ON FUNCTION db_owner.proc_exec_sp(TEXT) FROM PUBLIC;

COMMIT;
