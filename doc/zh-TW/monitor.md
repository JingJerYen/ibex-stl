# 結果監視器

[English](../monitor.md) | **繁體中文**

> 本文譯自英文版；內容不一致時，以英文版為準。

`extra/stl_monitor.sv` 是一個小型硬體區塊，從核心外部判定函式庫的測試。核心執行測試並把每個結果回報給它；決定這次執行是否通過的是 monitor，不是核心。

fault campaign 不使用這個區塊，而是用不需要暫存器的模型對每次執行再判定一次，見[在 campaign 中](#在-campaign-中)。

## 為什麼需要

測試在受測的核心上執行，判定測試的程式也是。讓測試出錯的 fault，同樣可能讓判定程式出錯：如果分支失效，以分支收尾的比較就沒有用處。測試可能找到了 fault 並回傳非零結果，呼叫者卻仍然回報通過。

系統的處理方式，是把結果交給核心的 fault 影響不到的東西。常見的例子是安全用電源管理晶片中的問答式 watchdog：核心必須在時間窗內、依序、給出正確的答案，而不正確的結果會產生不正確的答案。monitor 做的是其中在此處重要的部分：檢查每個結果、測試的順序與時序。

## 使用函式庫的兩種方式

| | 自我檢查 | 由 monitor 判定 |
| --- | --- | --- |
| 由誰判定 | 核心上的程式 | monitor |
| 程式做的事 | 執行測試、比較每個結果、遇到第一個失敗就停止 | 執行測試、把每個結果回報給 monitor |
| 一次執行的結果 | 程式寫出的狀態 | monitor 的 alarm |
| 代表的系統 | 只有計時的 watchdog | 有會檢查數值的 watchdog 或 monitor |

兩者使用相同的測試。它們涵蓋率的差距，就是核心自我判定所損失的部分；兩組數字都在[報告](https://github.com/JingJerYen/faultgrade/blob/main/doc/zh-TW/report.md#由-monitor-判定)中。

## 協定

```
CMD   <- KeyStart
for every part of every test, in the order the monitor was built with:
  ID    <- the number of the part, STL_PART(TEST, n)
  VALUE <- its result: 0 if it passed
  INV   <- ~result
CMD   <- KeyDone
```

本頁與原始碼中的「測試」（test）指的就是這樣的一段：它是回傳結果的單位。

結果就是函式庫各段的回傳值：signature 與預期值的 XOR，再 OR 上 flow counter 的檢查（`stl_run()`），因此 0 表示通過。

另外送出反相值，可以保護回報在傳送途中不受影響。資料 bit stuck at 0 時，若要讓非零結果讀起來是 0，就必須破壞反相值，因為反相值此時必須讀為全 1；bit stuck at 1 則會讓 0 變成非零。

flow counter 仍然需要。monitor 只看得到寫入的內容。如果測試的呼叫被跳過，存放結果的暫存器可能仍是前一個測試的 0，monitor 無法分辨，flow counter 則可以。

### 暫存器

offset 以 byte 計。交握方式與 Ibex 資料匯流排相同：request 立即得到 grant，並在下一個 cycle 得到回應。寫入必須是完整且對齊的 word。

| offset | 名稱 | | |
| --- | --- | --- | --- |
| `0x00` | `CMD` | W | command key |
| `0x04` | `ID` | W | 正在回報的測試編號 |
| `0x08` | `VALUE` | W | 其結果 |
| `0x0c` | `INV` | W | 結果的反相值；寫入後即完成回報 |
| `0x10` | `STATUS` | R | `[0]` alarm、`[1]` done、`[3:2]` 狀態、`[4]` 診斷通過 |
| `0x14` | `CAUSE` | R | alarm 的第一個原因，沒有則為 0 |
| `0x18` | `FAIL_ID` | R | 發出 alarm 時所回報的 ID |
| `0x1c` | `FAIL_VALUE` | R | 違反規則的值 |
| `0x20` | `COUNT` | R | 這次執行已接受的回報數 |

### Command key

| key | 值 | |
| --- | --- | --- |
| `KeyStart` | `0x3a5c96e1` | 開始一次執行 |
| `KeyDone` | `0xc5a3691e` | 結束一次執行；所有測試都必須已回報 |
| `KeyDiag` | `0x6e19a53c` | 進入診斷模式 |
| `KeyDiagEnd` | `0x91e65ac3` | 離開診斷模式；只有在 alarm 已發出時才會清除它 |

任兩個 key 至少有 16 個 bit 不同，且每個 key 都有 16 個 bit 為 1，因此少數幾個 bit 出錯不會讓一個 key 變成另一個，全 0 與全 1 也都不是 key。對 `CMD` 寫入其他任何值都會發出 alarm。

### 何時發出 alarm

| 原因 | | |
| --- | --- | --- |
| 1 | `BadCmd` | 對 `CMD` 寫入不是 key 的值 |
| 2 | `Protocol` | 寫入暫存器的順序不對：在 `KeyStart` 之前或 `KeyDone` 之後回報、在 `ID` 之前寫 `VALUE`、第二次 `KeyStart` 等 |
| 3 | `BadWrite` | 沒有寫入全部四個 byte |
| 4 | `BadAddr` | 寫入不可寫的暫存器，或未對齊 |
| 5 | `NonZero` | 測試回報失敗 |
| 6 | `NotInverted` | `INV` 不是 `VALUE` 的反相值 |
| 7 | `WrongId` | 測試順序錯誤、遺漏、重複或多出 |
| 8 | `TooEarly` | 與前一個事件相隔不到 `MinCycles` 就完成回報 |
| 9 | `Timeout` | 經過 `TimeoutCycles` 都沒有事件：沒有開始、沒有回報或沒有結束 |
| 10 | `Count` | 還有測試未回報就寫入 `KeyDone` |
| 11 | `DiagMissed` | 寫入 `KeyDiagEnd` 時沒有 alarm 可清除 |

事件是指 reset、改變狀態的 command，以及被接受的回報。執行結束後計時器就會停止。

alarm 會維持到 reset，只有下述的診斷模式能清除它。monitor 會保留第一個原因，以及當時的測試 ID 與數值。

### 輸出

| 輸出 | |
| --- | --- |
| `alarm_o[1:0]` | 一切正常時為 `2'b01`，發出 alarm 後為 `2'b10`。只要不是 `2'b01` 就應視為 alarm，這樣任何一條線 stuck 在 0 或 1 都無法掩蓋它。 |
| `done_o` | 所有測試都依序回報、`KeyDone` 已接受，且沒有 alarm |
| `diag_o` | 處於診斷模式 |

### 參數

| 參數 | |
| --- | --- |
| `NumTests`、`TestIds` | 一次執行必須依序回報的測試；`TestIds[0]` 最先 |
| `MinCycles` | 與前一個事件相隔少於此值就回報會發出 alarm；0 表示沒有下限 |
| `TimeoutCycles` | 多少 cycles 沒有事件就發出 alarm |

測試清單是參數，而不是暫存器：不能由受測核心告訴 monitor 該預期什麼。`make monitor-ids` 會依 `stl_config.h` 中 `STL_PARTS` 的順序，印出某個 config 的函式庫所對應的 `NumTests` 與 `TestIds`，以及在 testbench 上兩次回報之間時間的上下限。在實際系統中，還要加上應用程式在兩段之間所花的時間。

### 診斷模式

在依賴 monitor 之前，軟體可以先檢查它的 alarm 是否有效：

```
CMD <- KeyDiag
ID, VALUE, INV <- a report with a non-zero VALUE     (the alarm must rise)
CMD <- KeyDiagEnd                                    (clears it; DiagMissed if it did not rise)
```

之後 `STATUS[4]` 會設為 1，便可開始執行。在診斷模式中，只檢查回報的數值，不檢查測試的順序。

## Monitor 本身的 fault

沒有任何區塊能自己證明自己沒問題，monitor 和核心一樣。它的 fault 不在任何 fault list 中：由 monitor 判定的數字，假設 monitor 獨立於核心且運作正常。這是一項使用假設，系統通常以下列方式來滿足：

- **獨立性**：使用與核心不同的晶片、clock 或電源，讓單一原因不會同時影響兩者。
- **失效時偏向 alarm**：上述的互補 alarm 輸出；線路 stuck 時會讀成 alarm。
- **強制失敗**：在啟動時或固定間隔刻意送出錯誤的回報，確認 alarm 以及對它的反應仍然有效。診斷模式就是為此而設。
- **自身的自我測試與 alarm 路徑的 ping**：不包含在這個區塊中。

以 ISO 26262 的術語來說，它的 fault 屬於 latent fault：在核心也失效之前不會造成危害。整合者要在系統的 FMEDA 中計入它們；[workbook](https://github.com/JingJerYen/faultgrade/blob/main/doc/zh-TW/fmeda.md) 的 Other hardware 工作表中有對應的列。

## 這個版本沒有的功能

- challenge（由 monitor 提問，答案必須取決於問題）。它能防止重播舊答案；在一次只有一個 stuck-at fault 的情況下，測試 ID 與順序在這裡有同樣的效果。
- alarm 路徑上的 ping 或 heartbeat。
- monitor 內部的冗餘或錯誤檢查碼。
- 自己的 clock，或 SPI 之類的介面。

## 單元測試

```sh
make -C extra
```

`extra/stl_monitor_tb.sv` 對每條規則各執行一個案例，每次都從 reset 開始，最後以 `PASS` 或 `FAIL` 結束。編譯時使用 `-Wall`。輸出放在 `$BUILD/monitor_test`。

## 在 campaign 中

testbench 中沒有這個區塊的實體。這個區塊要回答的問題，也就是核心自我判定會損失多少，campaign 是用模擬器中的模型來回答的：它觀察程式本來就會送到 testbench 控制區塊的回報，即每個測試的編號與結果，以及最後的狀態。它檢查的內容與這個區塊對一次執行的檢查相同：每個測試都依序、以通過的結果、在時限內回報。faultgrade 的文件中有[規則](https://github.com/JingJerYen/faultgrade/blob/main/doc/zh-TW/testbench.md#monitor)與[數字](https://github.com/JingJerYen/faultgrade/blob/main/doc/zh-TW/report.md#由-monitor-判定)。

如此一來，同一個程式在一次執行中就以兩種方式判定，兩組數字的差異只來自判定者。

模型省略的部分，正是讓這個區塊適合實際系統而不只是 testbench 的部分：自己的暫存器、command key、每個值的反相、診斷模式，以及兩條線的 alarm。先前曾把這個區塊接到 testbench 的匯流排上，並依其協定撰寫程式。在 campaign 的 51,224 個 fault 中，它抓到了模型抓到的所有 fault，另外多抓到一個，那個 fault 剛好干擾了反相值的計算。但這需要第二個程式與第二次 campaign，而兩個程式的程式碼位置不同，又使另外兩個 fault 的結果反過來。

## 相關設計

- 安全用電源管理晶片中的問答式 watchdog，例如 TI TPS65381-Q1（[SLVA528D](https://ti.com/document-viewer/lit/html/SLVA528D/GUID-4DB6C92A-6916-4A1E-8309-841CE4C6548D)）。
- 安全微控制器中的 fault 收集與控制單元，例如 ST 的 FCCU（[AN6042](https://www.st.com/resource/en/application_note/an6042-sr5-e1-line--fccu-fault-sources-and-reaction-stmicroelectronics.pdf)）。
- AUTOSAR 的 watchdog manager：對 checkpoint 做 alive、deadline 與 logical supervision（[SWS WatchdogManager](https://www.autosar.org/fileadmin/standards/R23-11/CP/AUTOSAR_CP_SWS_WatchdogManager.pdf)）。
- OpenTitan 的 alert handler：差動 alert 訊號與 alert 路徑的 ping（[theory of operation](https://opentitan.org/book/hw/top_earlgrey/ip_autogen/alert_handler/doc/theory_of_operation.html)）。
