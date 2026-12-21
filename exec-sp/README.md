# exec-sp

通用 SP 執行器 `db_owner.proc_exec_sp`：以 `SECURITY DEFINER` 代使用者執行 `db_owner` 內 `proc_` 開頭的 SP，讓使用者本身不需要資料表的寫入權限，只需要此函式的 `EXECUTE` 與 Schema 的 `USAGE`。

> 狀態（2026-12-21）：已部署到測試環境並以負面案例與實際 SP 驗證；第 1 輪三方審查的意見已修正，**增量審查進行中，尚未走正式開發流程**，不可部署到正式環境。

## 用法

```sql
SELECT db_owner.proc_exec_sp('db_owner.proc_gen_daily_report(''20261201'')');
```

- 輸入為目標 SP 的完整呼叫字串，Schema 必須是 `db_owner`，名稱不加引號；只能用常值在 master 端呼叫，不可嵌入分散式資料表的查詢。
- 回傳目標 SP 的回傳值（例如 `T1,T2` 或 `S`）；目標 SP **本次新建**的暫存表留在同一個 session，函式會授與呼叫者（`session_user`）這些暫存表的 SELECT，不給寫入。暫存表若為 `ON COMMIT DROP`，在自動提交下一句就不存在。
- 目標 SP 失敗時，只回傳固定文字與 SQLSTATE，不附原訊息與 context（避免參數值外洩）；要看原因請在測試環境直接執行該 SP。

## 安全設計

函式以擁有者權限執行輸入的文字，因此做了下列限制：

1. 格式必須是 `db_owner.name(參數)`；名稱僅限未加引號的識別字。
2. 參數只能是字串、數字、`NULL`、`TRUE`、`FALSE` 常值；不支援 `::型別`（避免解析到呼叫者自建的型別）；分號、子查詢、函式呼叫、註解皆無法通過，也不允許反斜線。
3. 目標必須在 `db_owner`，名稱以 `proc_` 開頭、擁有者與本函式擁有者相同、不是彙總或窗函式、不回傳多列、不是 `proc_exec_sp` 自身；同名的所有多載都符合才放行。
4. 固定 `search_path = db_owner, pg_temp` 與 `standard_conforming_strings = on`，驗證規則不受呼叫者設定影響，且規則不依賴反斜線跳脫。
5. `EXECUTE ON MASTER`；錯誤訊息固定文字，debug log 的 `PARAM` 只記錄有無輸入。

## 部署

- 順序：先部署函式（`db_owner.fun_proc_exec_sp.sql`，內含建立與收回 PUBLIC 的 EXECUTE，同一交易），再執行建立使用者腳本。函式檔不含任何授權。
- 擁有者角色須對目標 SP 用到的資料表有寫入權限，並具備資料庫的 `TEMP` 權限；擁有者不是 superuser 時，函式只能執行同擁有者的 `proc_` SP。
- 使用者本身須收回資料表的寫入權限。

## 建立使用者

`create_user_apusr4.sql` 建立只能經 `proc_exec_sp` 執行 SP 的使用者 `apusr4`：連線資料庫、`proc_exec_sp` 的 `EXECUTE`、`db_owner` 與 `cr_admin` 的 `USAGE`，以及這兩個 Schema 現有與未來新增資料表的 `SELECT`，沒有任何寫入權限。

```
psql -f create_user_apusr4.sql
```

- 以 superuser 部署帳號執行；密碼在執行時以 `\password` 互動輸入，不經命令列與 shell 歷史。全部授權在同一交易內，失敗整批還原。
- 預設 SELECT 對這兩個 Schema 現有資料表的擁有者與 Schema 擁有者生效；其他角色新建的資料表需另行授權。

## 已知限制

- 開放範圍：有 `EXECUTE` 權限者可執行 `db_owner` 內任何符合條件的 `proc_` SP，未加白名單（使用者決定先不限制）。
- 使用者仍繼承 PUBLIC 預設的資料庫 `TEMP` 與 `public` Schema 的 `CREATE` 權限（收回會影響其他帳號）；因目標限定 `db_owner`，這兩項不再能用來提權。
- 使用者可讀取 `db_owner` 全部資料表，含 `debug_log_s`、`debug_log_f`（使用者要求讀取全部）。
- 擁有者不同的 `proc_` SP 不在可執行範圍。
