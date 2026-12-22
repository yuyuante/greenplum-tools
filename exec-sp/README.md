# exec-sp

通用 SP 執行器 `db_owner.proc_exec_sp`：以 `SECURITY DEFINER` 代使用者執行 `db_owner` 內 `proc_` 開頭的 SP，讓使用者本身不需要資料表的寫入權限，只需要此函式的 `EXECUTE` 與 Schema 的 `USAGE`。

> 狀態（2026-12-21）：已部署到測試環境並以負面案例與實際 SP 驗證；第 1 輪三方審查的意見已修正，**增量審查進行中，尚未走正式開發流程**，不可部署到正式環境。

## 用法

```sql
SELECT db_owner.proc_exec_sp('db_owner.proc_gen_daily_report(''20261201'')');
```

- 輸入為目標 SP 的完整呼叫字串，Schema 必須是 `db_owner`，名稱不加引號；只能用常值在 master 端呼叫，不可嵌入分散式資料表的查詢。
- 回傳目標 SP 的回傳值（例如 `T1,T2` 或 `S`）；目標 SP **本次新建**的暫存表留在同一個 session，函式會授與呼叫者（`session_user`）這些暫存表的 SELECT，不給寫入。暫存表若為 `ON COMMIT DROP`，在自動提交下一句就不存在。
- 目標 SP 失敗或查詢被取消時，只回傳固定文字與 SQLSTATE，不附原訊息與 context。但伺服器記錄（`log_min_error_statement`、`log_statement`、`log_min_duration_statement`）仍可能留下完整呼叫字串含參數，須由記錄設定與存取控制處理。

## 安全設計

函式以擁有者權限執行輸入的文字，因此做了下列限制：

1. 格式必須是 `db_owner.name(參數)`；名稱僅限未加引號的識別字。
2. 參數只能是字串、數字、`NULL`、`TRUE`、`FALSE` 常值（字串內容可含括號、分號等字元，不會被當成語法）；不支援 `::型別`；常值以外的 SQL 運算式、函式呼叫、子查詢與反斜線皆被拒；空白只認 ASCII；呼叫字串結尾可有一個分號。
3. 目標必須在 `db_owner`，名稱以 `proc_` 開頭、擁有者與本函式擁有者相同（無論擁有者是否 superuser）、不是彙總或窗函式、不回傳多列、不是 `proc_exec_sp` 自身、`db_owner` 內無同名型別；同名的所有多載都符合才放行。
3a. 呼叫者的暫存 Schema 內，只要有不屬於函式擁有者的物件（表、檢視表、序列、索引、函式、獨立型別）就拒絕執行，避免呼叫者預先放置物件，讓擁有者權限執行其程式；因此呼叫者不能先建立自己的暫存物件，只能查詢目標 SP 產生的暫存表（新連線即可清空）。
4. 固定 `search_path = db_owner, pg_temp` 與 `standard_conforming_strings = on`，驗證規則不受呼叫者設定影響，且規則不依賴反斜線跳脫。
5. `EXECUTE ON MASTER`；錯誤訊息固定文字，debug log 的 `PARAM` 只記錄有無輸入。

## 部署

- 順序：先部署函式（`db_owner.fun_proc_exec_sp.sql`，內含建立與收回 PUBLIC 的 EXECUTE，同一交易），再執行建立使用者腳本。函式檔不含任何授權。
- 部署帳號即函式擁有者，必須與目標 `proc_` SP 的擁有者相同（`db_owner` 內擁有者不同的 SP 不在可執行範圍），並具備目標 SP 所需的寫入權限與資料庫 `TEMP` 權限。正式環境應使用非 superuser 的業務擁有者角色；測試環境目前由 superuser 擁有，僅供測試。
- 使用者本身須收回資料表的寫入權限。

## 建立使用者

`create_user_apusr4.sql` 建立只能經 `proc_exec_sp` 執行 SP 的使用者 `apusr4`：連線資料庫、`proc_exec_sp` 的 `EXECUTE`、`db_owner` 與 `cr_admin` 的 `USAGE`，以及這兩個 Schema 現有與未來新增資料表的 `SELECT`，沒有任何寫入權限。

```
psql -f create_user_apusr4.sql
```

- 以 superuser 部署帳號執行；密碼在執行時以 `\password` 互動輸入，不經命令列與 shell 歷史（伺服器若記錄 DDL，雜湊值仍會被記錄）。密碼未設定時腳本停止；角色先以 `NOLOGIN` 建立，授權全部完成後，在同一交易內再確認一次密碼，才改為 `LOGIN`（互動輸入與第一次密碼檢查在交易外）；中途失敗只會留下不能登入的角色。空密碼：psql 9.4 對空字串仍會送出 md5 雜湊，腳本因此一併檢查「空密碼的雜湊」；其他版本的行為不同，部署前須在實際版本測試（兩次 Enter、EOF、輸入不一致）。
- 還原：先查 `apusr4` 在各資料庫持有的物件與相依（`DROP OWNED` 會連持有的物件一併刪除，物件與預設權限只處理目前資料庫，另會撤銷共用物件（例如資料庫 `CONNECT`）的授權，各資料庫的實際行為須確認）；確認可刪除，才在每個相關資料庫執行 `DROP OWNED BY apusr4;`，最後 `DROP ROLE apusr4;`；`DROP OWNED` 須連到授權所在的每個資料庫分別執行。若要一併移除執行器，另執行 `DROP FUNCTION db_owner.proc_exec_sp(TEXT);`。若角色已建立過物件而要保留，先用 `REASSIGN OWNED BY apusr4 TO <新擁有者>;`（每個資料庫各執行一次）移轉所有權，再用 `REVOKE` 與 `ALTER DEFAULT PRIVILEGES ... REVOKE` 回收授權，確認各資料庫無殘留相依後才 `DROP ROLE apusr4;`。
- 預設 SELECT 對這兩個 Schema 現有資料表的擁有者與 Schema 擁有者生效；其他角色新建的資料表需另行授權。

## 已知限制

- 開放範圍：有 `EXECUTE` 權限者可執行 `db_owner` 內任何符合條件的 `proc_` SP，未加白名單（使用者決定先不限制）。
- 使用者仍繼承 PUBLIC 預設的資料庫 `TEMP` 與 `public` Schema 的 `CREATE` 權限（收回會影響其他帳號）。直接呼叫其他 Schema 的函式已被拒；暫存 Schema 的預先佔位以第 3a 項擋下；`public` Schema 內的物件僅在目標 SP 使用未限定名稱且 `search_path` 解析得到時才有影響（`search_path` 固定為 `db_owner, pg_temp`）。目標 SP 若明確引用 `public` 內的物件，或自行設定 `search_path` 而未保留此安排，不在本函式保證範圍。重新部署時須確認實際 `proowner`（`CREATE OR REPLACE` 不會變更擁有者）。
- 使用者可讀取 `db_owner` 全部資料表，含 `debug_log_s`、`debug_log_f`（使用者要求讀取全部）。
- 擁有者不同的 `proc_` SP 不在可執行範圍。
- 本函式只保證參數是合法常值，不限制常值內容。目標 SP 若以 `||` 串接參數組成動態 SQL，注入內容會以擁有者權限執行。2026-12-21 於測試環境掃描：可執行的 `proc_` SP 共 862 支，其中 33 支的 `EXECUTE` 含 `||` 串接（是否串接參數須逐支確認）、2 支使用 `format` 或 `quote_*`、5 支使用 `CREATE TEMP TABLE IF NOT EXISTS`（已由第 3a 項擋下）、0 支自設 `search_path`。這只是語法特徵統計，33 支是優先檢查清單；先把參數組成變數再 `EXECUTE` 的寫法、格式化與間接呼叫，也須檢查變數來源。開放給不受信任的帳號前，須逐支確認，或改為白名單。
- `EXECUTE ON MASTER` 用於非集合回傳函式；在 Greenplum 6.26.3 測試環境可建立並正常執行（`pg_proc.proexeclocation = m`），升級版本或遷移時須重新驗證。