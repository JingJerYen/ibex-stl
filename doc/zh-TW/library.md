# 函式庫

[English](../library.md) | **繁體中文**

> 本文譯自英文版；內容不一致時，以英文版為準。

`stl/` 就是 software test library（STL），也是系統唯一需要從本 repo 取用的部分。`stl.h` 是介面，呼叫者需要的一切都在這個標頭檔裡。

| `stl/` 內的檔案 | 內容 |
| --- | --- |
| `include/stl.h` | 各測試與其分段、它們的編號、flow counter、`stl_run()` |
| `src/stl_<name>.S` | 測試本身，一個測試一個檔案 |
| `src/stl_asm.h` | 各測試共用的部分：signature 步驟、一段的開頭與結尾 |
| `src/stl_operands.inc` | 資料路徑測試使用的運算元表 |
| `src/stl_flow.S` | flow counter |
| `config/<name>/stl_config.h` | 某些測試需要知道的系統與核心資訊；這個核心要跑的段的清單 |
| `config/<name>/stl_expected.h` | 每一段在無 fault 核心上產生的 signature |

`<name>` 是 Ibex 的 config，除非對 `make` 指定別的 `CONFIG`，否則為 `small`（[有哪些 config](../../README.zh-TW.md#大小與執行時間)）。同一目錄下的兩個檔案是一組：signature 對應的就是這個 config，以及 `stl_config.h` 所描述的系統，也就是 testbench。`make STL_CONFIG=<directory>` 可以改用另一組來編譯。

`make lib` 把函式庫編成 archive，輸出到 build 目錄的 `lib/libstl.a`，三個標頭檔放在 `lib/include/`。`stl_config.h` 與 `stl_expected.h` 的內容已經編進 archive：放在旁邊的副本只是說明這個 archive 是為什麼環境編的，改它們不會有任何效果。連結方式與一般 archive 相同，只要 linker script 有放置函式庫的[兩個 section](#記憶體)。`make golden` 也會執行由它連結出來的版本。

`sw/stl/stl_main.c` 不屬於函式庫。它在 testbench 上執行每個測試的每一段，可以當作呼叫端的範例。

## 呼叫測試

每個測試都分成數段（part）。每一段都是獨立的函式，沒有參數，回傳 `STL_PASS`（0）；如果核心的行為和無 fault 時不同，就回傳其他值。例如 CSR 測試的第 3 段是 `stl_csr_3()`。各段互不依賴，同一個測試的各段之間也一樣：可以在任何有空的時候，以任何順序呼叫任何一段。

```c
#include "stl.h"

if (stl_run(stl_csr_3, STL_FLOW_STEP(STL_PART(CSR, 3))) != STL_PASS) {
  /* the core is faulty */
}
```

`stl_run()` 會關閉中斷、呼叫該段、檢查 flow counter，再還原中斷致能。`STL_PART(CSR, 3)` 是該段的編號：bit 15 到 8 是測試的編號 `STL_ID_CSR`，bit 7 到 0 是段的編號。

要執行全部的段，不必自己一一列出。`stl_config.h` 裡的 `STL_PARTS(X)` 就是該 config 所有段的清單，它是一個巨集，會對每一段呼叫 `X(TEST, test, n)`：

```c
#define ENTRY(TEST, test, n) \
  {STL_FLOW_STEP(STL_PART(TEST, n)), stl_##test##_##n},

static const struct { uint32_t flow_step; uint32_t (*run)(void); } parts[] = {
    STL_PARTS(ENTRY)
};
```

呼叫者還必須提供什麼，見 [assumptions.md](assumptions.md)。

### 中斷，以及為什麼要分段

一段必須從頭到尾執行完，中間不能被中斷：許多段會拿 stack pointer 存放資料，或接管 trap vector、PMP，或使用中斷會寫入的暫存器。因此在某段執行期間到來的中斷，要等到該段結束；最長的一段就是函式庫對中斷延遲增加的最長時間。在 testbench 上，任何一段都不超過 5,000 cycles，以 100 MHz 計是 50 us；所有段的時間列在[下方](#大小與執行時間)，可用 `make cycles` 量測。若有任何一段超過，`make golden` 會失敗。

段與段之間可以開中斷。應用程式可以每個 timer 週期執行一段，也可以在剩餘時間內能跑幾段就跑幾段。必須遵守的是：所有的段都要在容錯時間區間（fault tolerant time interval）內執行完。

這些 cycles 是記憶體在下一個 cycle 就回應時的數字。若系統的記憶體比較慢，就必須重新量測。

## 測試如何判定

一段會執行它要測試的指令，並把每個結果摺入 32-bit 的 signature。結束時回傳 signature 與無 fault 核心產生的值做 XOR 的結果。兩者一致時結果是 0，不一致時則顯示哪些 bit 不同；過程中不做任何比較。

signature 的計算步驟是 `stl_asm.h` 中的 `SIG_ACC`，也就是使用 primitive polynomial 的 32-bit MISR 的一步：

```
sig = (sig << 1) ^ (sig[31] ? 0xaf : 0) ^ value
```

單純的 rotate-and-xor 比較省，但每 32 步就會重複：同一個錯誤的 bit 若相隔 32 步摺入兩次，會自己抵消。對 16 個暫存器做 march、每個讀兩次，剛好就是 32 步，而實際上確實有 fault 因此漏掉。

這個步驟展開後是五道指令；每個用到的地方都展開一份時，它曾佔函式庫程式碼的五分之二。因此 `stl_csr`、`stl_loadstore` 與 `stl_trap` 各只保留一份，寫成副程式，呼叫時用 `ra` 以外的暫存器存返回位址。`stl_regfile` 的兩個半部各有一份，而且一個暫存器的兩次讀取只走一步：第一個值在這一步之前進入 signature，第二個值在之後，所以兩個 read port 讀到同一個錯誤值時不會自己抵消。在 `small` 中，這讓程式碼少了 12 KB，代價是多 2,400 cycles，gate netlist 上偵測到的 101,663 個 fault 少了 11 個。其他測試仍然把這個步驟展開。`stl_alu` 對每一對運算元的每個結果都要執行它，改成呼叫會讓各段超過一段允許的長度；`stl_branch` 在 `.stl_far` 中用到它，從那裡呼叫回來會限制這個 section 能放多遠。

不論函式庫連結到哪裡、由誰組譯，signature 都必須相同。因此：

- 只有受測指令的結果會進入 signature：沒有位址、沒有返回位址，也沒有任何與執行時間有關的東西。若結果本身就是位址，例如返回位址或儲存下來的 program counter，摺入的是它與正確位址的差，也就是 0。
- 測試全部以組合語言撰寫，並設定 `.option norvc`；否則組譯器會自行選用 16-bit 編碼。要測試的壓縮指令會明確寫成壓縮指令（`c.addi` 等）。

## 預期的 signature

`stl_expected.h` 保存在 repo 裡，因此編譯函式庫不需要模擬器。每當測試有修改，就必須重新產生：

```sh
make expected         # 重新產生該 config 的 stl_expected.h
make check-expected   # 若內容與 `make expected` 會寫出的不同，就失敗
```

兩者都需要無 fault 的模擬器（`make sim`）。它們會定義 `STL_GENERATE_EXPECTED` 來編譯函式庫，這會改變兩件事：每一段直接回傳 signature，不做 XOR；`stl_main` 會執行每一段並回報各段的回傳值，而不是在第一個非零值停下。testbench 記錄這些值，再由 `scripts/gen_expected.py` 寫成 `STL_EXPECTED_<NAME>_<n>`，名稱取自 `stl.h` 的 `STL_ID_<NAME>`。每個 config 各有自己的檔案，因此要以 `CONFIG=<name>` 對每個 config 各做一次。

修改了某一段卻沒有做這一步，`make golden` 就不會通過，每個 campaign 開頭的無 fault 執行也不會通過。

`make golden` 還會讓 testbench 的匯流排使核心等待，每次等待的方式不同（`+bus_wait=<seed>`），把函式庫再執行三次。signature 不能因此改變。

signature 也不能因函式庫所在的位置而改變。`make golden` 會用第二份 linker script `sw/stl_check/alternate_layout.ld` 再連結一次，把程式、資料、`.stl_far` 與 stack 放到別的位置，並且必須以同一份 `stl_expected.h` 通過。若某一段讓位址（stack pointer 或其資料的位址）混進了 signature，就會在這裡失敗；它在原本的位置會通過，因為預期值就是在那裡產生的。

會隨位置改變的是執行時間：全部跑完需要 84,991 或 85,465 cycles，取決於程式從一個 word 的哪一半開始。fault campaign 找到的 fault 也會隨之改變：位址 bit 上的 fault，只有在該 bit 應為相反值的地方才看得出來。

## Flow counter

回傳 0 只有在該段真的執行過時，才代表通過。fault 可能把呼叫帶到別的地方，而那裡的程式剛好立刻返回，且 `a0` 是 0。

因此每一段在開始時會把一個常數加到 `stl_flow` 這個 word，在返回前再加另一個。編號為 `id` 的段：

| | 加上 |
| --- | --- |
| 進入時 | `STL_FLOW_ENTER(id)` = `0x1e2d0000 + id` |
| 返回前 | `STL_FLOW_EXIT(id)` = `0x00003c4b + (id << 16)` |
| 完整執行一次 | `STL_FLOW_STEP(id)`，即兩者之和 |

`stl_run()` 在呼叫前後各讀一次 counter，並回傳

```c
result | ((stl_flow - before) ^ flow_step)
```

只有在該段回傳 0，且 counter 剛好增加 `flow_step` 時，結果才是 0。兩者是用 OR 合在一起，而不是先後各做一次判斷。

| 發生的情況 | counter 增加了 | `stl_run()` 回傳 |
| --- | --- | --- |
| 該段有執行 | `STEP` | 該段的結果 |
| 該段完全沒有執行 | 0 | 非零 |
| 進入了，但沒有執行到結尾 | `ENTER` | 非零 |
| 從中間進入 | `EXIT` | 非零 |
| 執行到別的段 | 那一段的 `STEP` | 非零 |

以下是 campaign 中的實例：從匯流排讀回的資料 bit 4 stuck at 0。`stl_main` 從表中載入 `stl_regfile_0` 的位址 `0x001070d4`，卻得到 `0x001070c4`。那裡是前一段結尾前的四個指令：它們執行後就返回，而 `a0` 從啟動以來仍是 0。沒有 counter 的話，這會被當成通過。有了 counter：

```
FG TEST cycle=117 test=256 value=0x1f2d3d4b
FG END cycle=127 result=FAIL test=256 value=0x1f2d3d4b
```

256 是 `STL_PART(REGFILE, 0)`，`0x1f2d3d4b` 是它的 `STL_FLOW_STEP`：該段回傳了 0，而 counter 沒有動過。

counter 無法發現的是：呼叫者根本沒有發出呼叫，或呼叫者跳到失敗處理路徑的分支本身失效。見 [assumptions.md](assumptions.md)。

## 新增測試

1. 在 `stl.h` 給它一個編號（`STL_ID_<NAME>`）、一份段的清單（`STL_PARTS_<NAME>`），以及一行宣告它們的 `STL_PARTS_<NAME>(STL_DECLARE)`。
2. 撰寫 `stl/src/stl_<name>.S`。include `stl_asm.h` 並設定 `.option norvc`。每一段寫在 `STL_PART_BEGIN(<NAME>, <name>, <n>)` 與 `STL_PART_END(<NAME>, <name>, <n>)` 之間，結束時 signature 要在 `a0`。這兩個巨集會使用 `t0`-`t2`。
3. 對每個具備受測功能的 config，把 `STL_PARTS_<NAME>(X)` 加進其 `stl_config.h` 的 `STL_PARTS(X)`。測試程式與函式庫的檢查程式都依照這份清單執行。
4. 對每個 config 執行 `make expected`，並把新的 `stl_expected.h` 與測試一起 commit。
5. 執行 `make golden`。若它指出某一段時間過長，就把該段拆開。

為既有測試新增一段時，要在 `STL_PARTS_<NAME>` 加上對應項目，再做步驟 4 與 5。

每一段都必須讓 callee-saved 暫存器、`sp`、`gp` 與 `tp` 維持原狀。`stl_regfile` 會用到所有暫存器，因此把它們存到自己的區塊，而不是 stack。若某一段會更改控制與狀態暫存器，就要在返回前還原；各檔案都有註明它會動到哪些。

測試只能寫入自己的記憶體，這些記憶體放在 `.stl_data` section：

```
  .section .stl_data, "aw", @nobits
```

測試不能依賴被呼叫時那裡已有的內容，也不能依賴呼叫者留在控制與狀態暫存器中的狀態。`make golden` 會檢查以上所有事項，見[下方](#函式庫的檢查)。

## 系統必須告訴函式庫的資訊

除了兩個測試以外，其餘都不需要核心外部的任何東西。這兩個測試需要系統配合，而 `stl_config.h` 就是指定的地方。`stl/config/` 裡的檔案描述的是 testbench。

| | 使用者 | 用途 |
| --- | --- | --- |
| `STL_CFG_BUS_ERROR_ADDR_0`、`_1` | `stl_trap` | 兩個位址，對它們做 load、store 與 fetch 都會得到 bus error；緊接其後的 word 也會被讀取 |
| `STL_CFG_IRQ_REG`、`STL_CFG_IRQ_LATER_REG` | `stl_irq` | 用來觸發核心中斷的暫存器，分別是立即觸發與延遲觸發 |
| `STL_CFG_IRQ_MASK`、`STL_CFG_IRQ_NMI` | `stl_irq` | 可以觸發哪些中斷 |

沒有 bus error 位址，就不會編譯 `stl_trap_1`；沒有中斷暫存器，就不會編譯 `stl_irq_0`。這時也要把 `STL_PARTS_TRAP_BUS(X)` 或 `STL_PARTS_IRQ(X)` 從清單 `STL_PARTS(X)` 中移除。更改這裡會改變 signature，必須重新執行 `make expected`。

同一個檔案也說明核心在 RV32IMC 之外還有什麼：`STL_CFG_ZCB`、`STL_CFG_ZCMP`、`STL_CFG_PMP`、`STL_CFG_BITMANIP`，以及 RV32BFull 的 `STL_CFG_BITMANIP_FULL`。有五個測試與它們有關。`stl_zc` 測試 Zcb 與 Zcmp，`stl_pmp` 測試 PMP，`stl_bitmanip` 測試位元運算；核心沒有對應功能時，就不會有這個測試。檔案中的 `STL_PARTS(X)` 對每個存在的測試各有一行。`stl_decode` 與 `stl_trap` 預期核心在沒有某個指令或暫存器時會 trap，因此會略過這個核心實際具備的那些。有 PMP 時，在某個 entry 開放之前，user mode 什麼都不能做，所以 `stl_trap_0` 在 user mode 期間會開放 entry 0。

其他測試在所有 config 中都是相同的程式。不過 `stl_csr` 的 signature 仍然不同：它會量測乘法花多少 cycles；它會在 `minstret` 計數時讀取它，而有 write-back stage 時讀到的值會多 1；`misa` 則說明核心是否具備位元運算。

## 記憶體

除了一般的 `.text` 與 `.rodata`，函式庫還有自己的兩個 section，系統的 linker script 必須放置它們。

| section | 內容 | 大小 | 位置 |
| --- | --- | --- | --- |
| `.stl_data` | 測試會寫入的所有 word：暫存起來的暫存器、`stl_loadstore` 操作的 word、flow counter | 200 bytes；有 Zcb 或 Zcmp 時多 168，有 PMP 時多 136 | RAM 的任何位置；不需要初始值 |
| `.stl_far` | `stl_branch` 的少量程式、`stl_loadstore` 的四個常數；只讀不寫 | 184 bytes；有 PMP 時多 8 | 與程式放在一起，但在記憶體允許的範圍內離函式庫其餘部分越遠越好 |

測試不使用 stack，也不會寫入其他任何地方。

`.stl_far` 是為了位址的高位 bit 而存在的。函式庫其餘部分都放在一起，執行期間那些 bit 從不改變。跳到 `.stl_far` 再跳回來，會改變 program counter 的那些 bit；從那裡載入常數，則會改變資料位址的那些 bit。這個 section 離得越遠，能涵蓋的 bit 就越多：最好的情況是每個可能改變的位址 bit 都剛好相反；若函式庫位於記憶體開頭，那就是放在記憶體尾端。距離沒有上限。

它和 `.text` 一樣是程式的一部分：由誰把程式放進記憶體，就由誰一起放這個 section，系統不必多做什麼。若是由核心自己在啟動時把程式複製到 RAM，有一點要注意：位址 bit stuck 的核心會把常數複製到錯誤的位置，之後又從同一個錯誤位置讀回來，這些 load 就無法再反映資料位址的問題，但測試仍然會通過。

這兩個 section 放在哪裡都不會改變 signature。即使 `.stl_far` 緊接在其餘部分後面，函式庫也會通過，只是就無法測到那些位址 bit。

`sw/common/link.ld` 是 testbench 上的配置，所有東西共用一塊 1 MiB 的 RAM：

```
0x0010_0000  +--------------------------+
             | .vectors                 |  start-up code's vector table
0x0010_0100  | .text                    |  start-up code, main, the tests
             | .rodata                  |  operand tables
             | .data, .bss              |  of the program around the library
             | .stl_data      200 bytes |  all the tests write to, in `small`
             +--------------------------+
             |                          |
             | free                     |  one piece
             |                          |
             | stack, growing down      |
0x001f_ff00  +--------------------------+  _stack_top
             | .stl_far       256 bytes |  reserved; 184 used
0x0020_0000  +--------------------------+
```

函式庫其餘部分在最前面的 64 KiB 內，位址 bit 19 到 16 都是 0（有 PMP 時，最後幾 KB 會超出這個範圍）；在 `.stl_far` 內，bit 19 到 8 都是 1。bit 20 以上在整塊 RAM 中都相同，怎麼放都不會改變。

## 各個測試

沒有編號的名稱代表該測試的所有段。各段的內容見[下方](#大小與執行時間)的表格，更詳細的說明在各原始檔開頭。

**`stl_regfile`** 把暫存器檔當作一個有一個寫入埠、兩個讀取埠的小型記憶體。以全 0 與全 1 為背景的 March C- 涵蓋 stuck bit 與寫入解碼器；另有一輪讓每個暫存器持有各自不同的值，涵蓋兩個讀取多工器。每次讀取都做兩遍，兩個讀取埠各一次。由於測試本身也需要暫存器，因此分成兩半進行：先測 x16-x31，以 x10-x15 作為工作暫存器；再測 x1-x15，以 x28-x31 作為工作暫存器。

**`stl_alu`** 的運算元取自一張表，共 78 個值，包括邊界值、walking one 與 walking zero。其中 12 個作為第一運算元：0、1、全 1、有號數範圍的兩端，以及交錯圖樣。每個都與另外 8 個值配對，且各自搭配的組合不同，因此表中每個值都至少當過一次第二運算元。對每一對，會執行加法、減法、邏輯運算、移位與比較，並把每個結果摺入。六種分支比較的結果則以 bit 的形式加入。立即值形式放在最後一段，每種只用少數幾個運算元。

這些指令的 16-bit 形式也在最後一段：`c.addi`、`c.li`、`c.lui`、`c.slli`、`c.srli`、`c.srai`、`c.andi`、`c.sub`、`c.xor`、`c.or`、`c.and`、`c.mv`、`c.add`、`c.addi4spn` 與 `c.addi16sp`。它們測的是把 16-bit 指令展開的解碼器，而不是 ALU，所以每個只用少數幾個運算元，挑選的原則是讓立即值與暫存器編號的每個 bit 都出現過 0 與 1。16-bit 的 load、store、跳躍與分支在 `stl_loadstore` 與 `stl_branch`，`c.ebreak` 在 `stl_trap`。展開指令的邏輯中的 fault 位於 RTL 的 `case` 敘述內部，沒有自己的 signal，因此這些指令的偵測效果會顯示在 gate-level campaign，而不是 RTL 的 campaign。

**`stl_muldiv`** 用同一張表中的配對執行四種乘法，共 13 個第一運算元，每個搭配另外六個值。一次除法約需四十個 cycles，因此四種除法使用較少的配對，並依除法器的構造挑選：全 1 與交錯圖樣的被除數、長短不同的除數、除以零，以及有號數溢位。

這兩個測試原本把表中每個值都當過第一運算元，並讓 walking one 通過除法器。那些部分所花的時間，差不多等於現在 `small` 整個函式庫的執行時間，但在 gate netlist 上只換到 0.1 到 0.2 個百分點的涵蓋率：

| | `small` | | `maxperf` | |
| --- | ---: | ---: | ---: | ---: |
| | cycles | DC | cycles | DC |
| 使用所有第一運算元 | 162,305 | 94.26 % | 177,580 | 93.88 % |
| 使用較少的第一運算元 | 82,582 | 94.17 % | 104,689 | 93.70 % |

不再偵測到的 fault 大多在乘法器。這是通用的 netlist；若合成出不同的乘法器，差距也可能不同。這兩列都是在部分測試把 signature 步驟改成副程式之前量的（見[測試如何判定](#測試如何判定)）；現在的函式庫需要 84,991 與 107,298 cycles，DC 為 94.16 % 與 93.70 %。

**`stl_csr`** 做四件事。在這個 config 中持有常數的暫存器會被讀取，其中可寫的那些會先嘗試寫入再讀。持有狀態的暫存器會透過六種 CSR 指令寫入各種圖樣再讀回；`mscratch` 具備全部 32 個 bit，因此還會透過 set 與 clear 形式，測試「原有 bit」與「運算元 bit」的每種組合。兩個 counter 先停止、寫入、讀取，再對每個 k 從 2^k - 1 開始計數，這會剛好進位通過 k 個 bit。最後，把每個持有狀態的暫存器填滿 1，然後讀取那些讀值為 0 的暫存器，並逐一在「只有它是 0」的情況下讀取其他暫存器。若讀取時混入了別的暫存器的內容，就會在這裡顯現。

`minstret` 計算指令數，所以在它計數的同時讀取。若指令寫入的是位址與它相鄰的 counter，則和其他指令一樣計入。

`mcycle` 計算 cycle 數，而一個指令花多久並非在每個系統都相同：fetch 要等記憶體。不受記憶體影響的，是核心已經 fetch 進來的指令。因此測試在要計時的指令前面放三個除法。它們要花一百多個 cycles，在這段時間核心會先 fetch 並保存接下來的三個 word；這些 word 中的指令便能接連執行，中間不需要 fetch。counter 由其中第一個指令啟動，由最後一個停止，因此剛好計數一個 cycle，或計數中間那一個指令所花的 cycles。`mcycle` 的進位就是這樣測試的，同時這也是一種量測：加法、四種乘法、三種除法、不成立的分支，以及兩類暫存器寫入（核心之後會重新開始的，與不會的），每一種都必須花和無 fault 核心相同的 cycles。這個測試假設一次 fetch 少於 32 cycles，且其程式從 4 的倍數位址開始，後者由原始檔本身確保。

**`stl_trap`** 在 machine mode 與 user mode 中觸發核心自己能產生的每一種例外；若系統有提供位址，也會觸發 bus error。為此它會接管 trap vector。它的 handler 會摺入 cause、trap value、status 暫存器，以及儲存的位址與「應該 trap 的指令」位址之差，然後返回到該指令之後。bus error 會在每個位址的 word 的每個 byte 上觸發，也會由跨到下一個 word 的 load 觸發。在這些前後，還會安排不記錄任何值的 trap，以及由幾乎全是 1 的指令所做的存取：核心為某個 trap 記錄的內容，必須只屬於那個 trap。

**`stl_irq`** 透過 `stl_config.h` 指定的暫存器觸發核心的中斷，並用自己的 handler 處理：每個中斷單獨觸發、依優先順序同時觸發全部、在致能 bit 開與關的情況下觸發、在 user mode 中觸發、作為 `wfi` 的喚醒來源，以及不可遮罩中斷與它返回時還原的內容。在不可遮罩中斷的 handler 內，會寫入並讀回 `mepc`、`mcause` 與 `mstatus`：此時核心把它們原來的值保存在別處，寫入的內容中不能出現那些舊值。handler 會摺入進入了哪個 vector、cause、status 暫存器，以及中斷是否在致能它的指令之後的那個指令被接受。

**`stl_loadstore`** 在自己的幾個 word 上操作：寫入並讀回各種圖樣；在四種 byte offset 上做各種寬度的 store 與 load，包括跨 word 邊界的存取；使用讓立即值每個 bit 都出現 0 與 1 的 offset；以及 offset 直到最大值的 16-bit 形式。針對位址的高位 bit，它會從 `.stl_far` 載入常數，其中有些跨 word 邊界。這裡不能用「寫入再讀回」的方式：錯誤的位址 bit 會讓兩次存取都到同一個錯誤的位置。

**`stl_branch`** 測試程式的流向：向前與向後的 `jal`、`jalr` 以及它們留下的返回位址、每種條件分支的成立與不成立、16-bit 的跳躍與分支、從 word 中間開始的 32-bit 指令，以及跳到 `.stl_far` 的程式再跳回來。程式每經過一個地方，就會把一個編號加入 signature。

**`stl_decode`** 測試解碼器會拒絕什麼。測試合法指令可以證明每個指令都能被認出，卻不能證明除此之外沒有別的會被接受。這個測試執行約六百個在該 config 中不是指令的編碼，每個都與某個合法指令只差一個 bit 或一個欄位：RV32IMC 不使用的 major opcode、opcode 沒有的 function code、有一個 bit 錯誤的特權指令、每個控制與狀態暫存器旁邊的位址，以及保留的 16-bit 編碼。若有位元運算，還會加上那些指令的相鄰編碼。每一個都必須觸發 illegal-instruction 例外。handler 會摺入 cause、trap value（即該編碼本身），以及與前一個 trap 的距離，後者可以說明每個編碼都 trap 了，沒有任何一個被跳過。接著是合法但在這裡沒有作用的 `fence` 與 `fence.i`，以及一連串會 trap、`minstret` 不得計入的指令。這個測試與 `stl_trap` 一樣會接管 trap vector。

**`stl_zc`** 測試 Zcb 與 Zcmp 的 16-bit 指令，核心有哪個就測哪個。Zcb 的指令是其他指令的縮短形式，處理方式和 `stl_alu` 中的 16-bit 形式一樣：每個用少數幾個運算元。Zcmp 的一個指令則由解碼器依序產生一連串指令來完成。`cm.push` 與 `cm.pop` 會以每種暫存器清單與每種 stack pointer 調整量執行，期間 stack pointer 指向測試自己的資料；push 可能寫入的所有內容，以及 pop 可能載入的所有暫存器，都會進入 signature。`cm.popret` 與 `cm.popretz` 返回到先前 push 的位址；`cm.mvsa01` 與 `cm.mva01s` 則對它們能指定的每個暫存器做搬移。只要前一個步驟還沒完成，解碼器就必須停在目前的步驟。為了造成這種情況，會使用未對齊的 stack pointer，使每次 store 與 load 變成兩次存取，並把搬移指令放在它們必須等待的除法或 load 之後。push 或 pop 的第一次存取就 trap 時會發生什麼，在 `stl_trap` 中測試。

**`stl_pmp`** 在核心具備 PMP 時測試實體記憶體保護，共 16 個 entry。PMP 會檢查三個位址：load 或 store 的位址、正在 fetch 的指令的位址，以及延伸到下一個 word 的指令的後半部位址。每個 entry 對這三者各有自己的比較器，所以測試對每個 entry 都從三方面各問一遍：緊鄰該位址結束或開始的範圍，位址的每個 bit 各一個；與該位址只差一個 bit 的區域，涵蓋每種大小；每種權限，包括 user mode，以及設了 lock bit 時的 machine mode；以及多個 entry 都符合時由哪一個決定。測試在兩個位置進行，一個在程式旁邊，一個在 `.stl_far`，因為比較器只有在位址 bit 為相反值的地方才看得出該 bit 的 fault。預期每個 entry 都拒絕時，一次存取就同時詢問 16 個；必須由某個 entry 允許時，則逐一詢問。接著是只有一半被允許的存取，最後讓 PMP 的每個暫存器各持有一次自己獨有的值。

這個測試可以在系統啟動時執行，也可以在應用程式執行期間執行。它會先保存整個 PMP，之後再還原；這對應用程式有什麼要求，見 [assumptions.md](assumptions.md#stl_trapstl_irqstl_csr-與-stl_pmp-周圍的系統)。

**`stl_bitmanip`** 在核心具備位元運算時測試它們：Zba、Zbb 與 Zbs，若為 RV32BFull 則再加上 Zbc、Zbkb 與 Zbkx。每個指令都以相同的 102 對運算元執行。前 78 對就是 `stl_alu` 的表，每個值與下一個值配對。另外 24 對是不規則的值，由 ALU netlist 的 fault 模擬挑選出來，因為那張表漏掉的都是需要多個 bit 同時配合的 fault：位於 carry-less 乘法的 XOR 樹，以及 `xperm4`、`xperm8` 背後的 crossbar。它們的第二運算元許多在每個 nibble 或 byte 中都是小數值，讓 crossbar 真的選到東西，而不是回傳 0。接著是第二運算元寫在指令中的形式，用來測試解碼器，其中包含 RV32I 的移位：有些常數與單運算元指令的編碼只差一或兩個 bit，例如 `rori` 7 與 `orc.b`。

## 大小與執行時間

在 testbench 上、無 fault 的核心、沒有匯流排等待時的 cycles：

| 段 | 內容 | `small` | `maxperf` | `maxperf-pmp` | `-bmbalanced` | `-bmfull` |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| `stl_regfile_0` | 整個暫存器檔 | 2,646 | 2,593 | 2,593 | 2,593 | 2,593 |
| `stl_alu_0`、`_1` | 運算元配對 | 4,470 | 4,219 | 4,219 | 4,219 | 4,219 |
| `stl_alu_2` | 帶常數的形式、16-bit 形式 | 519 | 507 | 507 | 507 | 507 |
| `stl_muldiv_0` | 乘法 | 3,667 | 2,863 | 2,863 | 2,863 | 2,863 |
| `stl_muldiv_1`、`_2` | 除法 | 3,712 | 3,653 | 3,653 | 3,653 | 3,653 |
| `stl_muldiv_3` | 標準特別規定的除法 | 1,926 | 1,889 | 1,889 | 1,889 | 1,889 |
| `stl_csr_0` | 持有常數的暫存器 | 3,906 | 3,894 | 3,894 | 3,894 | 3,894 |
| `stl_csr_1` | 持有狀態的暫存器 | 2,716 | 2,700 | 2,700 | 2,700 | 2,700 |
| `stl_csr_2` | `minstret` 計數 | 4,124 | 4,044 | 4,044 | 4,044 | 4,044 |
| `stl_csr_3` 到 `_5` | `mcycle` 計數 | 3,852 | 3,815 | 3,815 | 3,815 | 3,815 |
| `stl_csr_6` | 一個指令花多久 | 3,235 | 3,211 | 3,211 | 3,211 | 3,211 |
| `stl_csr_7` | 在其他暫存器之中的單一暫存器 | 1,023 | 1,007 | 1,007 | 1,007 | 1,007 |
| `stl_trap_0` | 核心的例外 | 3,966 | 3,946 | 3,730 | 3,730 | 3,730 |
| `stl_trap_1` | bus error | 3,351 | 3,999 | 3,999 | 3,999 | 3,999 |
| `stl_irq_0` | 中斷 | 4,082 | 3,926 | 3,926 | 3,926 | 3,926 |
| `stl_loadstore_0` | load 與 store | 2,834 | 2,439 | 2,439 | 2,439 | 2,439 |
| `stl_branch_0` | 跳躍與分支 | 572 | 544 | 544 | 544 | 544 |
| `stl_decode_0` | major opcode、特權指令 | 3,990 | 3,971 | 3,971 | 3,971 | 3,971 |
| `stl_decode_1` | function code | 3,530 | 3,511 | 3,511 | 4,771 | 4,471 |
| `stl_decode_2`、`_3` | 控制與狀態暫存器 | 4,550 | 4,531 | 4,531 | 4,531 | 4,531 |
| `stl_decode_4` | 16-bit 編碼、`fence`、`minstret` | 2,134 | 2,865 | 2,865 | 2,775 | 2,775 |
| `stl_zc_0` | Zcb | - | 488 | 488 | 578 | 578 |
| `stl_zc_1` 到 `_4` | `cm.push`、`cm.pop` | - | 3,866 | 3,866 | 3,866 | 3,866 |
| `stl_zc_5` | `cm.popret`、`cm.popretz` | - | 3,499 | 3,499 | 3,499 | 3,499 |
| `stl_zc_6`、`_7` | `cm.mvsa01`、`cm.mva01s` | - | 3,992 | 3,992 | 3,992 | 3,992 |
| `stl_pmp_0` | 暫存器、跨兩個 word 的存取 | - | - | 1,157 | 1,157 | 1,157 |
| `stl_pmp_1` 到 `_10` | load 的位址 | - | - | 4,525 | 4,525 | 4,525 |
| `stl_pmp_11`、`_12` | 權限與優先順序，load 與 store | - | - | 4,383 | 4,383 | 4,383 |
| `stl_pmp_13` 到 `_41` | fetch 的位址 | - | - | 4,841 | 4,841 | 4,841 |
| `stl_pmp_42` 到 `_45` | 權限與優先順序，fetch | - | - | 4,406 | 4,406 | 4,406 |
| `stl_bitmanip_0` 到 `_3` | 運算元表 | - | - | - | 3,112 | 4,312 |
| `stl_bitmanip_4`、`_5` | 不規則的配對；帶常數的形式 | - | - | - | 2,500 | 3,460 |
| **段數** | | 26 | 34 | 80 | 86 | 86 |
| **全部執行一次** | | 84,991 | 107,298 | 282,909 | 302,856 | 308,676 |

最後兩欄是 `maxperf-pmp-bmbalanced` 與 `maxperf-pmp-bmfull`。一列有多段時，數字是其中最長的一段。它量的是 `sw/stl` 中兩次回報之間的時間，因此包含呼叫端約十個 cycles，`stl_regfile_0` 還包含啟動碼。`make cycles` 會列出每一段的時間。若程式從 word 的另一半開始，`stl_alu_0` 與 `_1` 在 `small` 中需要 4,706 cycles，其他段都不會這麼長。

有五段的時間與函式庫的位置有關。`stl_pmp_6` 與 `stl_pmp_26` 到 `_29` 對測試所用位址中每個為 1 的 bit 各詢問一個區域，每個分別花 165 與 693 cycles。不論放在 testbench RAM 的哪裡，它們都低於 5,000 cycles。若系統的位址在 bit 16 以上有超過五個 bit 為 1，`stl_pmp_29` 會花更久。

把測試分段會增加時間與程式大小：每段都要有開頭與結尾；接管 trap vector 或 PMP 的段，還必須先保存、之後再還原應用程式的值。

程式與常數的大小（bytes）：`stl_regfile` 3,928、`stl_alu` 2,716、`stl_muldiv` 1,308、`stl_csr` 8,684、`stl_trap` 3,840、`stl_irq` 2,304、`stl_loadstore` 3,060、`stl_branch` 2,576、`stl_decode` 4,096、`stl_zc` 7,852、`stl_pmp` 19,472、`stl_bitmanip` 3,128。這是 `maxperf-pmp` 的數字，`stl_bitmanip` 則是 `maxperf-pmp-bmfull` 的；量測時 linker 尚未縮短部分指令，並包含 vector table 及其對齊。在其他 config 中，各測試的大小最多相差 336 bytes。

## 函式庫的檢查

`sw/stl_check/` 是檢查函式庫的程式；它不屬於函式庫，也不會放進系統。它會把每一段呼叫兩次，第二次時呼叫者狀態的每個 bit 都相反，段的順序也相反。每次呼叫前後，它會：

- 用圖樣填滿 `.stl_data`，讓各段無法依賴原有內容、啟動碼或前一段；
- 給 callee-saved 暫存器、`gp` 與 `tp` 各自不同的值，`mstatus`、`mie`、`mtvec`、`mscratch`、`mepc`、`mcause`、`mtval`、`mcounteren`、`mcountinhibit` 與兩個 counter 也一樣；
- 讓 testbench 回報所有寫到 `.stl_data` 以外 RAM 的動作（[flow.md](flow.md#控制區塊) 的 write guard），stack 也涵蓋在內；
- 在呼叫後比對：上述暫存器、`sp`、控制與狀態暫存器（包括 `cpuctrlsts` 與 `mip`，有 PMP 時還有整個 PMP）、flow counter，以及結果；不論呼叫者處於什麼狀態，結果都必須是通過。

counter 停止的那一輪會要求完全相同。另一輪中 counter 仍在計數，增加的量不得超過一段可能花費的時間。

`make golden` 會在執行函式庫之後執行它，有匯流排等待與沒有的情況都做。若有差異，就以失敗結束，其 `signature` 說明發生的位置：`part << 16 | round << 8 | item`，各 item 列在 `stl_check.S` 開頭。`STL GUARD` 這一行則會指出測試不該寫入卻寫入的位址。

`sw/stl_interrupts/` 是第二個檢查程式。它全程致能一個中斷，並在除了中斷測試以外的每一段執行期間觸發它。`stl_run()` 必須把它擋到該段結束，該段仍然必須通過，之後中斷必須被接受，而且只有一次。

`sw/stl_check/` 目錄中還有 `alternate_layout.ld`，也就是 `make golden` 執行函式庫的第二種配置所用的 linker script（見[預期的 signature](#預期的-signature)）。它和這些程式一樣，只供檢查使用。

每次 push 時，GitHub 會對 `stl/config/` 中的每個 config，分別用 GCC 與 clang 執行 `make golden` 與 `make check-expected`，見 `.github/workflows/library.yml`。在本機使用 clang：

```sh
make golden CROSS=llvm- RISCV_CC="clang --target=riscv32-unknown-elf -fuse-ld=lld"
```

這些文件中的大小與 cycles 都是 GCC 的。兩者為對齊所做的填充不同，程式的位址也就不同，因此用 clang 時這兩項數字會略有差異。一段的長度上限則對兩者都會檢查。
