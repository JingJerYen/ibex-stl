# 在 Ibex 上量測函式庫

[English](../flow.md) | **繁體中文**

> 本文譯自英文版；內容不一致時，以英文版為準。

campaign 由 [faultgrade](https://github.com/JingJerYen/faultgrade) 執行，它是本 repo 的 submodule。fault 如何列出、注入與判定，請看它的文件：[RTL flow](https://github.com/JingJerYen/faultgrade/blob/main/doc/zh-TW/flow.md)、[gate-level flow](https://github.com/JingJerYen/faultgrade/blob/main/doc/zh-TW/gate.md)、[閱讀報告](https://github.com/JingJerYen/faultgrade/blob/main/doc/zh-TW/report.md)。本頁只說明 Ibex 特有的部分：testbench、程式，以及分析在這個核心中找到哪些沒有影響的 fault。gate level 的數字在 [gate.md](gate.md)。

```sh
make rtl                # RTL flow 的所有步驟，以及涵蓋率
make report             # 完整報告
make gate               # gate-level flow 的所有步驟，以及 FMEDA workbook
make fg CMD="..."       # faultgrade 的其他任何指令
```

`make rtl` 與 `make gate` 會編譯函式庫的測試程式 `sw/stl`，再交給 `faultgrade rtl` 與 `faultgrade gate`；它們只執行結果已過期的步驟。所有輸出都放在 build 目錄，畫面上的內容也會存進 `faultgrade.log`。`faultgrade.toml` 是本專案的設定；Makefile 補上它無法得知的資訊：以巨集表示的核心 config、build 目錄、`IBEX_ROOT`、程式、報告中使用的各段名稱，以及 `local.mk` 中的工具。`FLAGS` 會把選項傳給 `rtl`、`gate` 與 `report`，`fg` 則接受完整的指令：

```sh
make rtl FLAGS="-j 48"                                  # 同時執行 48 個模擬
make report FLAGS="--csv faults.csv"                    # 另外輸出每個 fault 一列的檔案
make fg CMD="rtl campaign --group c36 --limit 100"      # 快速看一個 group
make fg CMD="gate report"
make fg CMD=status                                      # 每個 flow 進行到哪裡
```

## Testbench

`tb/stl_core.sv` 只有核心本身：一個 `ibex_top`，並把視為固定的輸入接到常數。模擬器與分析都讀取這個檔案，因此它固定下來的東西對兩者都相同。

它的參數就是 Ibex 的 `ibex_configs.yaml` 中某個 config 的參數：`make CONFIG=<name>`，預設為 `small`。Makefile 用 Ibex 自己的腳本 `util/ibex_config.py` 讀取 config，並把每個欄位以巨集 `IBEX_CFG_<field>` 傳入。`small` 以外的 config，其產物會放在 build 目錄中以該 config 命名的子目錄。

`tb/stl_tb.sv` 在它周圍加上記憶體與控制區塊：

| 位址 | |
| --- | --- |
| `0x0002_0000` - `0x0002_0fff` | 控制區塊 |
| `0x0010_0000` - `0x001f_ffff` | RAM，1 MiB，內容由 `+program=` 檔案載入 |
| 其他位址 | bus error |

request 在發出的 cycle 就會得到 grant，並在下一個 cycle 得到回應。使用 `+bus_wait=<seed>` 時，部分 cycle 會延後 grant，每個 seed 的方式都不同；`make golden` 用它來檢查 signature 不受時序影響。中斷由程式自己透過控制區塊驅動。debug request 不是 testbench 中核心的輸入：`tb/stl_core.sv` 把它接到 0。

reset 一開始是高位準，之後才下降。Ibex 在 reset 期間會關閉自己的 clock，因此使用非同步 reset 的 flip-flop 只有靠這個邊緣才會 reset。

寫入控制區塊就會成為[送給模擬器的回報](https://github.com/JingJerYen/faultgrade/blob/main/doc/zh-TW/testbench.md#回報)。

### 控制區塊

程式透過它回報。暫存器與數值定義在 `sw/common/stl_regs.h`。

| offset | 暫存器 | 寫入的作用 |
| --- | --- | --- |
| `0x00` | `CHAR_OUT` | 印出最低的 byte |
| `0x08` | `SIM_CTRL` | bit 0 停止模擬 |
| `0x10` | `SIGNATURE` | 設定程式的結果 word |
| `0x14` | `STATUS` | 見下方 |
| `0x18` | `TEST_ID` | 指出下一個結果屬於測試的哪一段 |
| `0x1c` | `TEST_SIG` | 記錄該段的回傳值 |
| `0x20` | `IRQ` | 從下一個 cycle 起驅動核心的中斷輸入 |
| `0x24` | `IRQ_LATER` | 同上，但在寫入後 64 cycles 才生效 |
| `0x28` | `GUARD_LO` | write guard 允許範圍的第一個位址 |
| `0x2c` | `GUARD_HI` | 範圍最後一個位址的下一個位址；0 表示關閉 guard |

`IRQ` 的每個 bit 對應 `mip` 中相同 bit 的中斷：3 是 software、7 是 timer、11 是 external、16 到 30 是 fast interrupt、31 是不可遮罩中斷。只要該 bit 為 1，輸入就維持高位準。

`GUARD_HI` 不為 0 時，每次對範圍外 RAM 的寫入都會以 `STL GUARD test=... addr=...` 這一行回報；寫入仍會完成，執行也會繼續。`sw/stl_check` 用它找出寫入不屬於自己的記憶體的測試。只會印出前八筆。

| `STATUS` 的值 | 意義 |
| --- | --- |
| `"INJT"` | 從這裡開始可以注入 fault |
| `"PASS"` | 通過；結束執行 |
| `"FAIL"` | 失敗；結束執行 |
| `"TRAP"` | 非預期的 trap，`SIGNATURE` 存放 `mcause`；結束執行 |

這些值就是 faultgrade 定義的值，是 ASCII word，單一個 stuck bit 不會讓其中一個變成另一個。

### 核心的輸出

testbench 的 `obs_o` 是 `stl_core` 的輸出：兩個匯流排 request，在有效時包含位址、strobe 與寫入資料，以及狀態輸出（sleep、alert、double fault）。每個 cycle 都會與無 fault 的執行比對，如同 lockstep 核心的做法；不論程式得出什麼結論，都能知道 fault 是否到達核心的邊界。

### 查看一次執行

```sh
../ibex-build/sim/golden/Vfaultgrade +program=../ibex-build/sw/stl/stl.vmem
```

`FG TEST` 是測試某一段的回傳值：0 表示通過，否則顯示哪些 bit 不同。`test` 是它的編號：1027 就是 `0x403`，即測試 4 的第 3 段，`stl_csr_3`。若數值等於該編號的 `STL_FLOW_STEP`，表示它沒有執行就回傳通過，見 [library.md](library.md#flow-counter)。若執行以 trap 結束，`value` 就是 `mcause`。程式的反組譯放在旁邊的 `sw/stl/stl.dis`。

## Fault list 與模擬器

除了 lint 用的 sink `unused_*` 以外，`u_core.u_top` 之下的每個 net 與變數都是 fault 位置：在 `small` 中共 25,612 個 bit，每個 bit 兩個 fault，分散在 38 個模擬器中。

## 沒有影響的 fault

waive 分析（`make fg CMD="rtl waive"`；有 Yosys 時也是 `make rtl` 的一個步驟）把 `tb/stl_core.sv` 當作核心所處的整個世界。在 `small` 中，51,224 個 fault 裡有 13,159 個沒有影響，其中許多位於這個 config 關閉的功能的邏輯中。

solver 則補上需要同時考慮多個 bit 才看得出來的情況。對這個核心，它找出 `debug_mode_q` 始終為 0，`dcsr`、`depc` 與兩個 `dscratch` 暫存器都維持 reset 值，controller 從不進入 debug 狀態，並由此推出只在 debug mode 有意義的 net：debug 暫存器的寫入致能，以及進入 debug mode 的請求。這些全都源自 debug request 接到 0。

仍留在清單中的例子：`depc` 的某個 bit stuck 在與它原本不同的值，就會使 `depc` 不同，而分析看不出在 debug mode 之外沒有指令能讀取它。

分析大約需要一分半鐘。`maxperf` 各 config 使用單週期乘法器，需要六到八分鐘。

## 程式

`make sw PROG=<name>` 會把 `sw/<name>/` 與 `sw/common/` 中的啟動碼一起編譯到 `$BUILD/sw/<name>/`：

```
sources -> gcc -> .elf -> objcopy -> .bin -> scripts/bin2vmem.py -> .vmem
```

`.vmem` 檔案由 `$readmemh` 載入 RAM：每行一個 32-bit word，從 RAM 底部開始計算，程式也連結到從那裡開始。一長串的 0 會省略，並為其後的 word 標上位址，因此即使程式在 RAM 遠端放了東西，檔案仍然很小。`.dis` 是反組譯。

`sw/smoke/` 是用來試用 testbench 的小型 C 程式；`sw/stl/` 執行 `stl/` 中的函式庫；`sw/stl_check/` 檢查函式庫的測試不會更動呼叫者的暫存器與記憶體；`sw/stl_interrupts/` 檢查段與段之間可以開中斷（見 [library.md](library.md#函式庫的檢查)）。名稱列在 Makefile 的 `STL_USERS` 中的程式會與函式庫連結。

## 製作 release

```sh
make release VERSION=v0.1.0    # ../ibex-build/release/ibex-stl-v0.1.0.tar.gz
```

套件包含函式庫的原始碼與 archive、兩種 campaign 的涵蓋率報告（每個 fault 一列）、輸入欄位留空的 [FMEDA workbook](https://github.com/JingJerYen/faultgrade/blob/main/doc/zh-TW/fmeda.md)、文件，以及說明製作版本的 `VERSIONS.txt`。若有尚未 commit 的內容，或 campaign 所用的程式與這個 commit 編譯出來的不同，就會拒絕製作。若 campaign 放在別的 build 目錄，用 `CAMPAIGNS=<directory>` 指定。加上 `CONFIG` 時，套件就是該 config 的，名稱也會包含它。
