# exec-sp

通用 SP 執行器 `db_owner.proc_exec_sp`：以 `SECURITY DEFINER` 代使用者執行 `proc_` 開頭的 SP，讓使用者本身不需要資料表的寫入權限，只需要此函式的 `EXECUTE` 權限。

> 狀態（2026-12-21）：已部署到測試環境並以負面案例與實際 SP 驗證，**尚未走正式開發流程與獨立審查**，不可部署到正式環境。

## 用法

```sql
SELECT db_owner.proc_exec_sp('db_owner.proc_gen_daily_report(''20261201'')');
```

- 輸入為目標 SP 的完整呼叫字串，Schema 必填，名稱不加引號。
- 回傳目標 SP 的回傳值（例如 `T1,T2` 或 `S`）；目標 SP 建立的暫存表留在同一個 session，可直接查詢。
- 目標 SP 建立的暫存表擁有者是函式擁有者，執行後函式會自動授與呼叫者（`session_user`）這些暫存表的 SELECT，不給寫入。

## 安全設計

函式以擁有者權限執行輸入的文字，因此做了下列限制：

1. 格式必須是 `schema.name(參數)`。
2. 參數只能是字串、數字、`NULL`、`TRUE`、`FALSE` 常值（可接 `::型別`）；分號、子查詢、函式呼叫、註解皆無法通過，也不允許反斜線。
3. 目標必須存在於 `pg_proc`，名稱以 `proc_` 開頭，且不是 `proc_exec_sp` 自身。
4. 錯誤訊息不回顯輸入內容；debug log 的 `PARAM` 只記錄有無輸入。
5. 固定 `search_path = db_owner, pg_temp`。

## 建立使用者

`create_user_apusr4.sql` 建立只能經 `proc_exec_sp` 執行 SP 的使用者 `apusr4`：連線資料庫、`proc_exec_sp` 的 `EXECUTE`、`db_owner` 與 `cr_admin` 的 `USAGE`，以及這兩個 Schema 現有與未來新增資料表的 `SELECT`，沒有任何寫入權限。

```
psql -v apusr4_password='<密碼>' -f create_user_apusr4.sql
```

- 以部署帳號執行，須先部署 `proc_exec_sp`；密碼從命令列傳入，不寫在檔案內。
- 未來資料表的預設 SELECT 只對這兩個 Schema 現有資料表的擁有者生效；其他角色新建的資料表需另行授權。

## 部署前提

- 擁有者角色（非 superuser）須對目標 SP 用到的資料表有寫入權限，並具備資料庫的 `TEMP` 權限。
- 部署檔最後的 `REVOKE`／`GRANT` 授權對象為 `apusr4`，請依實際使用者角色調整。
- 使用者本身須收回資料表的寫入權限，並只保留 Schema 的 `USAGE`。

## 已知限制（待後續處理）

- 開放範圍未限制：有 `EXECUTE` 權限者可執行該 Schema 內任何 `proc_` 開頭的 SP；之後視需要加白名單。
- 目標 SP 失敗時，標準例外處理附上的 `PG_EXCEPTION_CONTEXT` 會帶出含參數的呼叫文字；參數若含敏感資料，需改為不附 context。先觀察，之後再處理。
