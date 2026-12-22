# 使用假設與限制

[English](../assumptions.md) | **繁體中文**

> 本文譯自英文版；內容不一致時，以英文版為準。

## 使用假設

testbench 代替了核心實際所在的系統。函式庫與涵蓋率數字依賴 testbench 的地方，就是對那個系統的假設。

### 核心外部的 watchdog

只要不是在預期時間出現的正確通過，系統一律視為失敗。

回報結果的軟體就在受測核心上執行。fault 可能讓測試無法返回、弄亂回報內容，或讓呼叫者漏掉某個測試而提早回報通過。由這個軟體自己做的任何檢查都無法排除這種情況，因為 fault 也可能影響檢查本身：如果分支失效，以分支收尾的比較就沒有用處。

涵蓋率數字基於這個假設，把兩種結果算作偵測到：沒有在時限內得到結果的執行（`hang`），以及結束時沒有 testbench 能讀取的結果（`abnormal`）。提早出現的通過不算，它屬於 `observed` fault。watchdog 能拒絕多早的通過，取決於它的時間窗有多窄，這由系統決定。

### 檢查結果的 monitor（第二組數字的前提）

報告會提供第二組數字，適用於做得更多的系統：系統中的 monitor 會收到每個測試每一段的結果，並檢查每一段都依序、以通過的結果、在時限內回報，然後才接受程式回報的通過。這樣就能抓到提早出現的通過，以及測試失敗後程式仍回報通過的情況。這組數字假設：

- 系統在核心外部有這樣的 monitor，並會依它的判定採取行動。
- 核心的 fault 不會同時是 monitor 的 fault。testbench 中的模型沒有 fault。
- monitor 自己知道有哪些段以及順序；不是由核心告訴它該預期什麼。
- 它對兩次回報之間的時間窗，和 campaign 使用的一樣窄；報告會列出這個時間窗。

`extra/stl_monitor.sv` 就是這樣的區塊，見 [monitor.md](monitor.md)。

### Trap handler

測試期間發生 trap 就是失敗，由 handler 回報。例外是 `stl_trap`、`stl_irq`、`stl_decode` 與 `stl_pmp`，它們會刻意觸發 trap。它們執行時會把自己的 vector 寫入 `mtvec`，返回前再還原系統的 vector，所以系統的 handler 不會看到這些 trap。

campaign 中的 trap 大多是 bus error，因為 fault 讓核心存取了 testbench 不回應的位址。記憶體配置不同的系統會看到不同的 trap，見[各種結果](https://github.com/JingJerYen/faultgrade/blob/main/doc/zh-TW/report.md#各種結果)。

### 呼叫者

- 在 machine mode 下呼叫，並在測試的一段執行期間關閉中斷。`stl_run()` 會關閉中斷，若原本是開的，之後會再打開。各段會使用中斷需要的暫存器：stack pointer 在 `stl_regfile` 中存放測試的值，在 `stl_loadstore`、`stl_zc` 以及有 Zcmp 時的 `stl_trap` 中則指向函式庫的資料；`stl_csr`、`stl_trap`、`stl_irq`、`stl_decode` 與 `stl_pmp` 會寫入 trap 相關的暫存器。段與段之間可以開中斷：中斷最多只需等一段結束，在記憶體不讓核心等待的情況下不超過 5,000 cycles。見 [library.md](library.md#中斷以及為什麼要分段)。
- 不可遮罩中斷無法關閉：若它在 `stl_csr`、`stl_trap`、`stl_irq`、`stl_decode` 或 `stl_pmp` 執行期間到來，不是中斷會遺失，就是該段會失敗。
- 應用程式在每個容錯時間區間內要把每一段各呼叫一次，順序不拘。涵蓋率數字是所有段合計的結果。漏掉某一段，就會漏掉只有它能找到的 fault。
- 不可以從 trap handler 呼叫任何一段。`stl_trap`、`stl_irq`、`stl_decode` 與 `stl_pmp` 會自己觸發 trap，那就會變成 trap 中的 trap。
- 呼叫者要檢查 flow counter，如同 `stl_run()` 的做法。
- linker script 要放置函式庫的兩個 section：`.stl_data` 放在 RAM，`.stl_far` 盡可能遠離函式庫其餘部分，見 [library.md](library.md#記憶體)。測試只會寫入 `.stl_data`，不會寫入其他任何地方，包括 stack。
- 函式庫執行之前，核心要 reset 過一次。

### 測試會改變什麼

指的是應用程式可能正在使用的核心暫存器。每一段都會在返回前還原它們，例外如下：

- `stl_csr_1` 到 `_7` 執行期間會停止 `mcycle` 與 `minstret`。返回後，counter 會少算該段執行的長度；若呼叫者原本就停止了它們，則會維持原狀。`stl_decode_4` 也會讓 `minstret` 停止幾個指令。
- `stl_trap`、`stl_irq`、`stl_decode` 與 `stl_pmp` 會觸發 trap 並從中返回，`stl_csr` 會寫入 Ibex 的 `cpuctrlsts` 暫存器。只要不是從 handler 呼叫，這些都不會使核心的 `double_fault_seen_o` 輸出變為有效。

### `stl_trap`、`stl_irq`、`stl_csr` 與 `stl_pmp` 周圍的系統

- 提供給 bus error 使用的兩個位址，對 load、store 與 fetch 都要回應錯誤，且對它們做 store 不能有其他作用。緊接其後的 word 會被一個從前一個 word 開始的 load 讀取；不會寫入該處，它是否回應錯誤都可以。
- `stl_irq` 執行期間，它所觸發的中斷不能因其他原因而處於 pending，系統中也不能有其他東西自行對這些中斷做出反應。
- `stl_csr` 假設 fetch 一個指令少於 32 cycles。
- 有 PMP 時，`stl_trap_0` 在執行 user mode 程式期間會佔用 entry 0，之後還原。entry 0 不能被 lock；若 entry 1 以 entry 0 作為下界（TOR），entry 1 也不能被 lock；`mseccfg` 必須為 0，也就是 reset 後的值。應用程式設定的 entry 必須允許 machine mode 執行函式庫並使用其記憶體。
- `stl_pmp` 的每一段在執行期間會佔用整個 PMP，之後還原。這段期間應用程式的 entry 不會生效，因此不能有別的東西依賴它們；關閉中斷時就不會有。前提是沒有任何東西被永久 lock。若已設定 `mseccfg.MML` 或 `mseccfg.MMWP`，或在 `mseccfg.RLB` 為 0 時 lock 了某個 entry，就只有 reset 才能復原；此時該段不會改變任何東西，並立即返回，且回傳值不是 `STL_PASS`。會 lock entry 的系統應在啟動時、lock 之前呼叫這些段，之後就不再呼叫。
- `stl_pmp` 只會向 PMP 詢問自己程式與資料中的位址。應被拒絕的存取不會離開核心。

### 核心的 config 與輸入

- 核心的 config 必須與編譯函式庫時的 config 相同（`stl/config/<configuration>/` 中的 `stl_config.h` 與 `stl_expected.h`）。本文件中的數字都是 Ibex `small` 的。
- 在那裡接到常數的輸入永遠不變，fault 分析把它們當作常數。其他輸入（包括中斷）可以是任何行為。
- **debug 是關閉的。** debug request 是接到 0 的輸入之一：系統在使用期間不讓 debugger 停住核心。程式無法自己進入 debug mode，因此 debug 暫存器（`dcsr`、`depc`、`dscratch0`、`dscratch1`）以及其他只在 debug mode 運作的東西都不會有任何作用；只要分析能證明，它們的 fault 就視為沒有影響。若系統會在現場使用 debug，就必須用別的方法涵蓋這些邏輯。
- 系統只監看 `tb/stl_core.sv` 接出來的輸出。影響沒有到達其中任何一個的 fault，就視為沒有影響。

## 限制

- **兩份 fault list，兩組數字。** 在 RTL flow 中，一個 fault 是 signal 的一個 bit；在 gate-level flow 中，則是 cell 的一個接腳。兩者的涵蓋率不能互相引用，見 [gate.md](gate.md#目前的結果)。gate-level flow 也有[自己的限制](https://github.com/JingJerYen/faultgrade/blob/main/doc/zh-TW/gate.md#限制)，其中最重要的是使用通用 netlist。
- **二態模擬，assertion 關閉。** fault 會讓設計進入 assertion 不允許的狀態，若開著 assertion，模擬就會停止。
- **在 campaign 中，匯流排從不讓核心等待。** testbench 會立即 grant 每個 request，並在下一個 cycle 回應。處理延遲 grant 的邏輯沒有被執行到，因此那裡的 fault 無法在此偵測。testbench 能讓核心等待（`+bus_wait`），但那是用來檢查 signature 不受時序影響，不用於 fault 執行。
- **PMP 中無法復原的功能沒有測試**：在 `mseccfg.RLB` 為 0 時 lock 的 entry 不能再寫入，以及 `mseccfg.MML` 與 `mseccfg.MMWP` 造成的改變。這些只有 reset 才能清除。被 lock 的 entry 在 machine mode 中允許什麼則有測試，測試時會設定 `mseccfg.RLB`。
- **`cm.popret` 與 `cm.popretz` 的最後幾個步驟從未被延遲。** 前一個步驟未完成時，解碼器必須停在這些指令的目前步驟。`stl_zc` 會對 load、store 與搬移造成這種情況，但核心中沒有任何東西能讓最後一個 load 之後的步驟等待。
- **沒有測試 debug mode。** debug request 被固定（見上文），程式也無法自己進入。
- **高位的位址 bit 從不改變。** 程式與資料都在 1 MB 之內，因此 program counter 與資料位址在這以上的 bit 始終相同，這些 bit 的 stuck-at fault 有一半沒有影響。
- **fault 分析是保守的**，因此未偵測到的 fault 中仍有一些其實沒有影響。特別是當 netlist 把某個 bit 直接接到常數時，若該 bit 被固定在相反值，分析無法判斷。
- **分析的一個盲點。** 若程序區塊呼叫的函式讀取了模組的變數，分析不會認為該區塊讀取了那個變數；見 faultgrade 的 `faultgrade/enumerate.py` 中的 `readback`。防範這種情況的方法，是照樣注入已 waive 的 fault。
