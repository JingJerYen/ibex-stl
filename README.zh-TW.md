# ibex-stl

[English](README.md) | **繁體中文**

> 本文譯自英文版；內容不一致時，以英文版為準。

給 [Ibex](https://github.com/lowRISC/ibex) RISC-V 核心使用的 software test library（STL，軟體測試函式庫），以及量測其診斷涵蓋率的整套環境。[faultgrade](https://github.com/JingJerYen/faultgrade) 在模擬中逐一注入每個 stuck-at fault，RTL 與 gate netlist 都做。

測試範圍包括暫存器檔、ALU、乘法器與除法器、控制與狀態暫存器（CSR）、例外、中斷、load／store、分支與指令解碼器；核心若有 Zcb／Zcmp、實體記憶體保護（PMP）與位元運算擴充（bit manipulation），也會一併測試。

## 結果

### 診斷涵蓋率

以 Yosys 通用 gate netlist 的 cell 接腳為 fault 位置，stuck-at fault 的結果：

| config | fault 總數 | safe（已 waive） | 剩餘 | 偵測到 | DC |
| --- | ---: | ---: | ---: | ---: | ---: |
| `small` | 113,240 | 5,281 | 107,959 | 101,652 | **94.16 %** |
| `maxperf` | 140,688 | 4,656 | 136,032 | 127,466 | **93.70 %** |

DC = 偵測到 / 剩餘，也就是不計入 safe fault。只有在分析證明某個 fault 沒有任何影響時才會 waive，沒有任何一個是人工 waive 的。`maxperf-pmp*` 各 config 尚未跑過 gate-level campaign。細節見 [doc/zh-TW/gate.md](doc/zh-TW/gate.md)，成立的前提見 [doc/zh-TW/assumptions.md](doc/zh-TW/assumptions.md)。

這些 fault 由什麼偵測到，以及各佔偵測到的 fault 的比例：

| | `small` | | `maxperf` | |
| --- | ---: | ---: | ---: | ---: |
| 函式庫：測試回傳失敗 | 81,069 | 79.8 % | 104,445 | 81.9 % |
| trap handler：非預期的 trap | 10,011 | 9.8 % | 11,901 | 9.3 % |
| watchdog：時限內沒有結果 | 9,648 | 9.5 % | 10,094 | 7.9 % |
| 系統：執行結束，但沒有有效的結果 | 924 | 0.9 % | 1,026 | 0.8 % |

trap 之中分別有 6,913 與 7,943 個是 bus error，數量取決於記憶體配置：testbench 對 1 MiB RAM 與控制區塊以外的所有位址都回 bus error。

### 大小與執行時間

| config | 核心 | 程式與常數 | `.stl_far` | `.stl_data`（RAM） | 段數 | cycles | 最長一段 |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| `small` | RV32IMC | 31,972 | 184 | 200 | 26 | 84,991 | 4,706 |
| `maxperf` | 加上 Zcb、Zcmp、write-back stage、branch target ALU、單週期乘法器 | 40,336 | 184 | 368 | 34 | 107,298 | 4,531 |
| `maxperf-pmp` | 再加上 PMP，16 個 entry | 59,792 | 192 | 504 | 80 | 282,909 | 4,841 |
| `maxperf-pmp-bmbalanced` | 再加上 Zba、Zbb、Zbs | 63,196 | 192 | 504 | 86 | 302,856 | 4,841 |
| `maxperf-pmp-bmfull` | 再加上 Zbc、Zbkb、Zbkx | 63,196 | 192 | 504 | 86 | 308,676 | 4,841 |

大小以 byte 計，只算函式庫本身。cycles 是在無 fault 的核心上跑完所有測試的時間，記憶體不會讓核心等待；「最長一段」就是中斷最久可能要等多久。測試完全不使用 stack。各段的數字見 [doc/zh-TW/library.md](doc/zh-TW/library.md#大小與執行時間)。

## 使用函式庫

`stl/` 不依賴其他目錄，編譯指令見 [stl/README.zh-TW.md](stl/README.zh-TW.md)。`make lib` 會把它編成 archive。每個測試都拆成數段（part）。一段就是一個函式，不依賴其他段，最多 5,000 cycles，通過時回傳 `STL_PASS`，否則回傳其他值：

```c
#include "stl.h"

if (stl_run(stl_csr_3, STL_FLOW_STEP(STL_PART(CSR, 3))) != STL_PASS) {
  /* the core is faulty */
}
```

`stl_run()` 在該段執行期間關閉中斷；段與段之間可以開中斷。`STL_PARTS()` 列出某個 config 的所有段，見 [doc/zh-TW/library.md](doc/zh-TW/library.md#呼叫測試)。

系統要提供：

- 在 machine mode 下呼叫，且不在 trap handler 內；
- 核心外部的 watchdog，以及處理非預期 trap 的 handler；
- 一個會回 bus error 的位址（`stl_trap` 使用），以及觸發中斷的方法（`stl_irq` 使用），兩者都在 `stl_config.h` 指定。改過之後要用 `make expected` 重新產生 signature；
- 在 linker script 中放置 `.stl_data` 與 `.stl_far`，見 [doc/zh-TW/library.md](doc/zh-TW/library.md#記憶體)。

完整清單見 [doc/zh-TW/assumptions.md](doc/zh-TW/assumptions.md)。

## 執行 campaign

需要：

- Ibex，commit `743aa1ac58a2`
- Verilator 5.052 以上
- 支援 `rv32imc` 的 RISC-V GCC
- Python 3.11 以上，並安裝 `pyslang` 與 `PyYAML`；FMEDA workbook 另需 `openpyxl`
- [OSS CAD Suite](https://github.com/YosysHQ/oss-cad-suite-build)（內含支援 slang 的 Yosys 與 `yices-sat`），供 `waive` 與 `gate-*` target 使用

[docker/Dockerfile](docker/Dockerfile) 已裝好上述所有工具，版本與本專案使用的相同。它預期本 repo、Ibex 與 build 目錄分別位於 `/work/ibex-stl`、`/work/ibex` 與 `/work/ibex-build`。

```sh
git clone --recurse-submodules https://github.com/JingJerYen/ibex-stl.git
git clone https://github.com/lowRISC/ibex.git
git -C ibex checkout 743aa1ac58a2
cd ibex-stl
make check-tools
```

路徑與工具在 `local.mk` 設定，見 [local.mk.example](local.mk.example)。輸出放在 `../ibex-build`。

```sh
make golden     # 在無 fault 的核心上執行函式庫
make rtl        # RTL campaign 與涵蓋率
make report     # 完整報告
make gate       # gate-level campaign 與 FMEDA workbook
```

要用 `small` 以外的 config，加上 `CONFIG=<name>`。`make rtl` 與 `make gate` 只執行必要的步驟，中斷的 campaign 會從停下的地方繼續。`make fg CMD="..."` 可執行 faultgrade 的其他指令，例如 `make fg CMD="gate report"` 或 `make fg CMD=status`。

## Repo 內容

| | |
| --- | --- |
| `stl/` | 函式庫 |
| `sw/` | 在 testbench 上執行的程式：函式庫的執行程式、檢查程式、啟動碼 |
| `tb/` | testbench |
| `faultgrade/` | fault 模擬工具，為 submodule；設定在 `faultgrade.toml` 與 `rtl.f` |
| `doc/` | [函式庫](doc/zh-TW/library.md)、[使用假設與限制](doc/zh-TW/assumptions.md)、[流程](doc/zh-TW/flow.md)、[gate level](doc/zh-TW/gate.md) |

[Releases](https://github.com/JingJerYen/ibex-stl/releases) 內含函式庫與其 campaign 報告。

## 授權

Apache License 2.0，見 [LICENSE](LICENSE)。
