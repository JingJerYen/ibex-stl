# 在 gate netlist 上的函式庫

[English](../gate.md) | **繁體中文**

> 本文譯自英文版；內容不一致時，以英文版為準。

這是與 RTL 相同的 campaign，但對象是核心的 gate netlist：fault 位置是 cell 的接腳，而不是 RTL 的 signal。它的運作方式與限制，見執行它的 [faultgrade](https://github.com/JingJerYen/faultgrade/blob/main/doc/zh-TW/gate.md) 的文件。本頁說明 Ibex 特有的部分與結果。

```sh
make gate                  # 所有步驟，以及 FMEDA workbook
make fg CMD="gate report"  # 完整報告
```

## Netlist

Yosys 把 `tb/stl_core.sv` 對映到它自己的通用邏輯閘。

- 有定義 `SYNTHESIS`，因此 Ibex 只供模擬使用的程式碼（assertion、coverage signal、`$display`）不會出現在 netlist 中。
- 核心的四個狀態機重新編碼為 one-hot，與 Ibex 自己的合成腳本相同：controller 的狀態在 netlist 中是十個 flip-flop，在 RTL 中則是四個 bit。
- Ibex 為了分散負載，在 ID stage 保存了兩份指令。合成只保留其中一份。
- 唯一的 latch 是 clock gate 中的那個。

## 目前的結果

使用 Yosys 0.68 時，核心有 16,977 個 cell，其中 1,991 個是 flip-flop、一個是 latch；共 56,620 個接腳，也就是 113,240 個 fault，分成 111 個 group。在 48 核的機器上，合成需要十秒，編譯模擬器需要四到七分鐘，campaign 約需十一分鐘。模擬器佔 1 GB，各 group 的 netlist 佔 230 MB。

以目前的函式庫（82,582 cycles）：

| | fault 數 | 偵測到 | |
| --- | --- | --- | --- |
| 所有 fault | 113,240 | 101,663 | 89.78 % |
| 扣除已 waive 的 5,281 個 | 107,959 | 101,663 | 94.17 % |
| 所有 fault，由 monitor 判定 | 113,240 | 101,690 | 89.80 % |

同一個程式在 RTL flow 中偵測到 51,224 個 fault 的 56.52 %，也就是未 waive 的 fault 的 76.06 %。兩者並不矛盾：RTL 的 fault list 有四分之一沒有對應的硬體，或把同一個 net 計算了好幾次；而 netlist 的 fault 有四分之三位於 RTL 中沒有 signal 的邏輯，其中大部分都被測試充分執行到。

函式庫對永久性 fault 的診斷涵蓋率（DC）應取第二列的數字，[原因](https://github.com/JingJerYen/faultgrade/blob/main/doc/zh-TW/gate.md#該採用哪個數字)見 faultgrade 的文件。它以 [assumptions.md](assumptions.md) 對系統的要求為前提，其中包括 debug 是關閉的。

以所有 fault 來看，兩種 flow 中較弱的區塊相同：控制與狀態暫存器（`cs_registers_i` 本身的 fault 偵測到 74 %）、prefetch buffer（51 %），以及程式無法存取的四個 debug 暫存器。暫存器中的未偵測 fault 有許多其實沒有影響，包括 debug 邏輯的 fault：扣除已 waive 的之後，`cs_registers_i` 為 92 %；四個 debug 暫存器的 1,280 個 fault 中，有 1,024 個已 waive。prefetch buffer 則沒有任何 fault 被 waive。

## 兩種 flow 的對照

flip-flop 輸出接腳 stuck，相當於 RTL 中該暫存器 bit 的 fault，前提是 RTL 的 fault 位於暫存器本身，而不是它複製過去的 port。這類 fault 中有 3,810 個的名稱也出現在 RTL fault list，其中 3,655 個在兩邊的結果、最後一個 cycle 與 signature 都相同。其餘 155 個中，64 個是同一編號對應到不同的 bit（宣告為 `[31:8]` 與 `[31:1]` 的暫存器；編號校正後也相同），50 個是 RTL 有兩份、合成只有一份的指令暫存器，9 個屬於重新編碼的狀態機。最後 32 個在 `instr_expanded_id_o` 上，沒有追查原因。

## 速度

| | 每秒 cycles |
| --- | --- |
| RTL，沒有任何可 force 的點 | 2,300,000 |
| netlist 原樣 | 350,000 |
| netlist，512 個接腳可以 stuck | 240,000 |
| netlist，全部 56,620 個接腳可以 stuck | 約 4,000 |
