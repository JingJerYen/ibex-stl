# Software test library

[English](README.md) | **繁體中文**

> 本文譯自英文版；內容不一致時，以英文版為準。

系統需要從本 repo 取用的東西全都在這個目錄裡。這裡的原始檔不會 include 目錄以外的檔案。

| | |
| --- | --- |
| `include/stl.h` | 介面：各測試與其分段，以及呼叫者必須提供什麼 |
| `src/` | 測試本身，以組合語言撰寫，一個測試一個檔案 |
| `config/<name>/` | 對應該名稱的 Ibex config，在本 repo 的 testbench 上使用：告訴測試系統與核心的資訊，以及這個核心要跑的段的清單（`stl_config.h`），還有無 fault 核心在該環境產生的 signature（`stl_expected.h`） |

編譯方法：用 C 前處理器組譯 `src/*.S`，並把 `include/` 與所用 config 的目錄加入 include 路徑：

```sh
riscv64-unknown-elf-gcc -march=rv32imc_zicsr -mabi=ilp32 -mcmodel=medany \
    -Iinclude -Iconfig/small -c src/*.S
```

clang 從 20 版起也可以，加上 `--target=riscv32-unknown-elf`；signature 不變。

在本 repo 內，`make lib` 會做這件事並打包成 archive，標頭檔放在旁邊。

要用在別的系統，請複製整個目錄，修改 `stl_config.h`，再重新產生 `stl_expected.h`。若核心的 config 不在清單內，只做這些可能不夠：有些測試的預期行為取決於核心具備哪些功能。

在 testbench 上，任何一段都不超過 5,000 cycles。換到別的系統請重新量測：這就是中斷最久可能要等的時間。

linker script 必須放置 `.stl_data` 與 `.stl_far` 兩個 section。這部分以及函式庫的其他說明見 [doc/zh-TW/library.md](../doc/zh-TW/library.md)；函式庫對系統的假設見 [doc/zh-TW/assumptions.md](../doc/zh-TW/assumptions.md)。
