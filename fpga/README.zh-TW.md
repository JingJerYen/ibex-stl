# 在 FPGA 上執行 library

[English](README.md) | **繁體中文**

這裡把 software test library 放到真實硬體上執行：一塊 Digilent Cmod A7-35T，
上面跑 Ibex。這個 repository 的其他地方，library 都是在模擬器裡執行；在這裡
由板子執行每一段，並從 USB UART 印出每一段的回傳值。

目的：`stl_expected.h` 裡的 signature 是在模擬裡得到的。在板子上，不改這個
檔案，結果也必須相同。

## 系統

`rtl/stl_fpga_soc.sv` 是 `tb/stl_tb.sv` 的可合成版本。core 就是 testbench 用的
`tb/stl_core.sv`，配置是 `small`，所以 `stl/config/small/stl_config.h` 對這個
系統同樣適用。

| 位址 | |
| --- | --- |
| `0x0002_0000` - `0x0002_0fff` | control block |
| `0x0010_0000` - `0x0010_efff` | RAM 的前 60 KiB |
| `0x001f_f000` - `0x001f_ffff` | RAM 的最後 4 KiB |
| 其他位址 | bus error |

testbench 有 1 MiB 的 RAM。它的 linker script 把程式放在最低處，stack 和
library 的 `.stl_far` 放在最頂端。這顆 FPGA 的 block RAM 遠小於 1 MiB，所以
這裡的 RAM 是 64 KiB，其中最後 4 KiB 映射到那 1 MiB 的頂端。程式直接用
testbench 的 `sw/common/link.ld` 連結，library 的位址和在 testbench 上相同。

control block 的暫存器和 testbench 的相同
（見 [doc/flow.md](../doc/zh-TW/flow.md)），差異如下：

| offset | 暫存器 | |
| --- | --- | --- |
| `0x00` | `CHAR_OUT` | 這個 byte 會從 UART 送出；UART 忙碌時，寫入會等到它空下來 |
| `0x14` | `STATUS` | 會保留下來，並顯示在 LED 上 |
| `0x30` | `BUS_WAIT` | 新增。寫入非 0 的 seed 後，記憶體會在一部分的 cycle 延後 grant，和 testbench 的 `+bus_wait=<seed>` 相同；寫 0 停止 |
| `0x34` | `PART_CYCLES` | 新增，唯讀。從最近一次寫 `TEST_ID` 到最近一次寫 `TEST_SIG` 之間的 clock cycle 數 |
| `0x08`、`0x28`、`0x2c` | `SIM_CTRL`、write guard | 沒有作用 |

clock 直接用板上的 12 MHz 振盪器，中間沒有其他電路。core 可以跑到這個頻率的
好幾倍；用 12 MHz 是為了讓時序留很大的餘裕。

## 程式

`sw/stl_fpga_main.c` 把全部 26 段執行四輪：第一輪記憶體立即回應，後三輪加入
等待週期，每輪用不同的 seed。每一段在每一輪都必須回傳 0，因為 signature 不能
隨記憶體的快慢而變。cycle 數會跟著變，由此可以看出等待確實發生了。

每一段印一行：名稱、編號、回傳值（signature 與期望值的 XOR，所以 0 是通過）、
花費的 cycle 數，以及 `PASS` 或 `FAIL`。有一段失敗時不會停下來。
[`expected_uart.txt`](expected_uart.txt) 是完整的輸出，共 106 行：

```
ibex-stl: 26 parts, 4 runs

run 1: the memory answers at once
stl_regfile_0    id 0x0100  result 0x00000000  cycles   3000  PASS
stl_alu_0        id 0x0200  result 0x00000000  cycles   4703  PASS
...
run 1: 0 failed, 82881 cycles

run 2: the memory makes the core wait, seed 1
stl_regfile_0    id 0x0100  result 0x00000000  cycles   3968  PASS
...
RESULT: PASS, 0 of 104 failed
```

這個系統除了 clock 和 reset 以外沒有其他輸入，所以板子送出的文字會和這個檔案
一字不差，連 cycle 數也相同。如果發生沒有任何一段預期的 trap，會印出 `TRAP`
和 `mcause`、`mepc`、`mtval`，接著印 `RESULT: FAIL`。

第一輪的 cycle 數是 [doc/library.md](../doc/zh-TW/library.md) 那張表的數字
減 3：表裡量的是兩次回報之間的時間，這裡量的是那一段本身。`stl_alu_0` 和
`_1` 是 4,703，原因在那張表下方有說明：這是另一個程式，它們的程式碼落在一個
word 的另一半。

## 板子上

| | |
| --- | --- |
| UART | 115200 baud、8 個資料位元、無同位元、1 個停止位元、無流量控制 |
| BTN0 | reset：程式重新執行 |
| LD1 | 程式跑完而且每一段都通過時亮起 |
| LD2 | 只要 FPGA 已載入設計就會閃爍，約 1.4 秒一次 |
| LD0（RGB） | 程式執行中是藍色，全部通過是綠色，有一段沒通過或程式發生 trap 是紅色 |

程式執行一次約 0.7 秒，幾乎都花在等 UART。FPGA 一載入設計程式就開始跑，可能
比終端機打開得還早：按 BTN0 就能再看一次輸出。

用 [openFPGALoader](https://github.com/trabucayre/openFPGALoader) 把 bitstream
載入 FPGA（斷電後消失）：

```sh
openFPGALoader -b cmoda7_35t stl_fpga_cmod_a7.bit
```

加上 `-f` 會寫進板上的 flash，每次上電自動載入。

## 建置

所有東西都從這個目錄建置。`IBEX_ROOT`、`BUILD` 和工具的設定與上一層的
Makefile 相同，這裡也會讀 `../local.mk`。產出放在 `$(BUILD)/fpga`。

```sh
make sw        # 程式，也就是 block RAM 的初始內容
make sim       # 用 Verilator 模擬整塊板子；UART 送出的必須是 expected_uart.txt
make package   # Vivado 需要的所有檔案，放在 $(BUILD)/fpga/package
make bit       # 用開源流程產生 bitstream
make sim-netlist   # 用 Verilator 模擬該流程的 netlist，做法同 make sim
```

`make sim` 從接腳模擬整塊板子，也就是 `rtl/stl_fpga_cmod_a7.sv`，另一端接一個
UART 接收器。它執行兩次：一次是載入設計之後，一次是按下 BTN0 之後，這時 RAM
裡留著第一次執行的內容。兩次都必須送出 `expected_uart.txt`。改了 library 或
程式之後，用 `make expected-uart` 重新產生這個檔案。

### 用 Vivado

`make package` 產生一個目錄，裡面有系統的原始碼、用到的 Ibex 原始碼、程式、
constraints 和 `build.tcl`。它不需要其他東西，可以整個帶到另一台機器。
在那裡執行：

```sh
vivado -mode batch -source build.tcl
```

bitstream 是 `output/stl_fpga_cmod_a7.bit`，時序和資源用量的報告在同一個
目錄。時序不過，或程式沒有進到 block RAM，腳本都會失敗。

### 用開源流程

`make bit` 需要有 slang frontend 的 Yosys（OSS CAD Suite 兩者都有）、有
`xilinx` 架構的 nextpnr 和該元件的資料庫，以及 Project X-Ray 的工具和資料庫；
後三項 [openXC7](https://github.com/openXC7) 有打包好的版本。路徑寫在
`../local.mk`：

```make
YOSYS         := $(HOME)/oss-cad-suite/bin/yosys
NEXTPNR       := <openXC7>/bin/nextpnr-himbaechel
CHIPDB        := <建置的位置>/chipdb-xc7a50t.bin
PRJXRAY_DB    := <prjxray-db>/artix7
FASM2FRAMES   := <prjxray>/bin/fasm2frames
XC7FRAMES2BIT := <prjxray>/bin/xc7frames2bit
```

XC7A35T 和 XC7A50T 是同一顆 die，nextpnr 用的是後者的資料庫。

兩種流程都有兩處和模擬不同，因為 FPGA 需要這樣做。core 的 clock gate 用的是
lowRISC 給 Xilinx 元件的版本（`prim_xilinx`），是一個帶 enable 的 clock
buffer；模擬用的是通用的 latch 加 AND gate。register file 則維持配置所指定
的、用 flop 做的版本，沒有換成 Ibex 的 FPGA 版本。

在開源流程裡，gated clock 的 buffer 會在合成後改接：Yosys 把它接在主 clock
buffer 的後面，`make bit` 把它改接到接腳，和主 buffer 並排，讓兩個 clock 同時
到達。

## 驗證了什麼

- 模擬，`make sim`：用 repository 裡的 `stl_expected.h`，104 個結果全部是 0，
  載入設計之後和按 BTN0 之後都是，兩次的文字也相同。
- 開源流程，`make bit`。Yosys 產生的 netlist 在模擬裡送出相同的文字
  （`make sim-netlist`，元件的行為寫在 `sim/xilinx_cells.v`）。nextpnr 回報
  時序通過：最長的路徑是 17 ns，一個週期有 83 ns，也沒有過短的路徑。設計用了
  20,800 個 LUT 中的 5,812 個、2,173 個 flop、50 個 block RAM 中的 16 個。
  用 Project X-Ray 把 bitstream 讀回來，和 nextpnr 寫出的設定逐位元相同。
  placement 和 routing 沒有其他工具檢查過，nextpnr 對這顆元件用的延遲數字
  是它自己的，不是 Xilinx 的。
- Vivado 流程：package 裡的原始碼，照 `build.tcl` 讀入的順序，Verilator 和
  slang 都能讀入而沒有錯誤。`build.tcl` 本身還沒有執行過。
- **還沒有在板子上執行過。**第一個執行的人請把終端機的文字和
  `expected_uart.txt` 比對。
