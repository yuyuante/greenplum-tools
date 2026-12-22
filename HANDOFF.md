HANDOFF — 2026-12-22

## 完成了什麼
- 2026-12-22：exec-sp PR #8 已 squash 合併（`2c459f4`）；遠端 `wip/auto-20261221-1955` 已刪除；`feat/exec-sp` 本機與遠端分支已刪除（目前在 `main`）。第 4 輪審查的修正（`4ab85e0`）未再複審。
- 2026-12-22：審查流程改為「非 change-request 專案一方審查，製作方隨機抽選」，`dispatch.py` 已支援 `plan --reviewer random`（見工作區 PROGRESS.md 同日條目）。
- 2026-12-21 第 3 輪審查（Codex gpt-6.3-astra 登錄有效；Claude 參考）的意見已修正並簽入；使用者決定自即日起非 change-request 專案只走一方審查，本批以 Codex 為準，不再補 Antigravity。
- 2026-12-21 第 1、2 輪三方審查（批次 execsp-r1，run 20261221-133403 與 20261221-142916）；意見已修正並重新部署 GP178，負面與正向案例通過；apusr4 已重新授與 EXECUTE。
- 新增子目錄 `exec-sp/`：`db_owner.proc_exec_sp.sql`（SECURITY DEFINER 通用 SP 執行器）與 `README.md`。
- 頂層 `README.md` 工具清單加入 `exec-sp`。
- 尚未簽入（工作目錄未提交）。
- 已部署 `db_owner.proc_exec_sp` 到 GP178（SP 名稱 `proc_exec_sp`，檔名 `db_owner.fun_proc_exec_sp.sql`；`fun_proc_` 只用於檔名；已收回 PUBLIC 的 EXECUTE，僅授權給 `apusr4`）。負面案例（格式錯誤、注入、子查詢參數、反斜線、非 `proc_` 目標、自身遞迴、不存在的 SP）皆被拒絕。

- 已在 GP178 建立測試用角色 `apusr4`（LOGIN、非 superuser）：資料庫 CONNECT、`db_owner` schema USAGE、`proc_exec_sp` EXECUTE、`db_owner` 現有資料表／檢視表 SELECT；無任何 INSERT／UPDATE／DELETE。連線設定檔在專案外的 env 目錄（`GP_apusr4.txt`）。

- 已用 `apusr4` 經 `db_owner.proc_exec_sp` 執行 `db_owner.proc_gen_inv_2side('20260717','20260717','','','','Y',0,0,'0','XXX')`，回傳 `T1`；`proc_exec_sp` 因此新增兩項：目標 SP 前綴限定 `proc_`，並在執行後授與呼叫者讀取暫存表的 SELECT（暫存表擁有者是函式擁有者，否則呼叫者查詢會被拒絕）。已重新部署 GP178。
- 以 20260717 執行時 14 個暫存表筆數皆為 0，原因是 GP178 資料日期為 2026/9/1～9/30（使用者 2026-12-21 更正）；改用 20260915 重跑，T1 75,306 筆、tmp_2side 2,363,752 筆，`apusr4` 可全數查詢。
- 已用 `apusr4` 經 `db_owner.proc_exec_sp` 執行 `db_owner.proc_gen_hpoiacct2('20260915','XXX')`，回傳 `S`；實體表 `db_owner.hpoiacct2` 由 0 筆變為 `20260915` 共 36,467 筆（session 0／1／2 為 15,121／15,064／6,282），`hpoiacct2_flx` 仍為 0；`apusr4` 本身對 `hpoiacct2` 無 INSERT／DELETE 權限，證實可經 SP 寫入實體表。這批資料留在 GP178，未清除。
- 新增 `exec-sp/create_user_apusr4.sql`（建立 `apusr4` 並授權；唯讀範圍為 `db_owner` 與 `cr_admin` 兩個 Schema，2026-12-21 依使用者指示納入 `cr_admin`，GP178 的 `apusr4` 已補授權並以權限查詢驗證：`cr_admin` 3,931 個資料表／檢視表皆可 SELECT、無寫入權限、無 CREATE）。已用改名的暫用角色在交易內執行後 ROLLBACK，確認語法可執行且不留物件；GP178 上實際的 `apusr4` 是先前手動建立的，未以此腳本重建。
## 待決定的事項
- 第 3 輪 Codex 提的 4 項必須修改已修正，但未再送 Codex 複審（輪數已達上限 3，需使用者裁決是否結案）。
- 最後一次修改（空密碼雜湊檢查、註解與 README）未在 GP178 驗證腳本語法，驗證指令卡在權限提示。
- 呼叫者暫存 Schema 有自己的物件時會被拒（行為改變，來自第 2 輪意見），是否接受。
- 第 2 輪 p2、p3 被判寫入範圍違規，原因是平行 session 改了 dispatch.py 與 dispatch_spec.md；登錄為有效的指令被自動模式擋下，待使用者允許。
- 第 3 輪增量審查是否現在執行。
- 開放範圍：目前不限制可呼叫的 `proc_` 開頭 SP，是否加白名單（使用者決定先不限制）。
- 例外訊息的 `PG_EXCEPTION_CONTEXT` 會帶出含參數的呼叫文字，是否改為不附 context（使用者決定先觀察）。

## 下一步建議
- 在 GP178 以暫用角色（交易內 ROLLBACK）驗證 create_user_apusr4.sql 的語法與空密碼判定，再決定是否結案。
- 走開發與審查流程：大級變更（新增 SQL 物件、涉及權限），TDD 與三方審查，並補安全性測試案例（注入字串、非 `proc_` 目標、含反斜線參數、自身遞迴）。
- 部署到測試環境驗證：擁有者的 `TEMP` 權限、暫存表是否留在呼叫者 session、`SET search_path` 對目標 SP 的影響。

## 已知問題
- 既有設計（非本批），使用者決定維持現狀（2026-12-21）：db_owner.func_py_insert_debug／func_py_execute_debug_sql 對 PUBLIC 開放 EXECUTE，接受任意 SQL 並以獨立連線的除錯帳號執行；憑證表僅少數角色成員可讀，PUBLIC 與 apusr4 不可讀，故不影響 proc_exec_sp。除錯帳號非 superuser，但對多個 Schema 的大量資料表有寫入權限。已列為已知風險，未更動任何權限。
- 測試環境函式擁有者為 superuser，正式環境須改用非 superuser 擁有者。
- `apusr4` 透過 PUBLIC 預設權限，仍可執行 `db_owner` 其他 1046 支函式，並可在 `public` schema 建表、建立暫存表；若要嚴格「只能執行 exec_sp」，需另行處理（會影響其他帳號）。
- `apusr4` 的 SELECT 預設授權（`ALTER DEFAULT PRIVILEGES`）只對下列建立者角色在 `db_owner` 新建的資料表生效：cooc、apusr3、apusr1、gp_migrant、osusr1、mover_user、gpadmin、apusr2；其他角色新建的資料表需另行授權。
- GP178 的部署帳號是 superuser，函式以其權限執行；正式使用前應改由非 superuser 的擁有者角色持有。
- 正向案例已驗證可執行並可查詢暫存表，但輸出筆數為 0，尚未驗證有資料的情況。
- `proc_exec_sp` 的檔名與函式命名依使用者同意的建議（原指定 `execute_sp`）。