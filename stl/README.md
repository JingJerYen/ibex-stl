# The software test library

**English** | [繁體中文](README.zh-TW.md)

Everything a system needs of this repository is in this directory. No source
file here includes one outside it.

| | |
| --- | --- |
| `include/stl.h` | the interface: the tests and their parts, and what the caller has to provide |
| `src/` | the tests, in assembly, one file each |
| `config/<name>/` | for Ibex in the configuration of that name, on the testbench of this repository: what the tests are told about the system and the core, with the list of the parts it gets (`stl_config.h`), and the signatures a fault-free core produces there (`stl_expected.h`) |

To build it, assemble `src/*.S` with the C preprocessor, and `include/` and
the directory of your configuration on the include path:

```sh
riscv64-unknown-elf-gcc -march=rv32imc_zicsr -mabi=ilp32 -mcmodel=medany \
    -Iinclude -Iconfig/small -c src/*.S
```

clang assembles it too, from version 20 on, with
`--target=riscv32-unknown-elf`; the signatures are the same.

In the repository, `make lib` does this and makes an archive of it, with the
headers next to it.

For another system, copy the directory, change `stl_config.h` and generate
`stl_expected.h` again. For a configuration of the core that is not there,
that may not be enough: what some of the tests expect depends on what the core
has.

No part of a test takes more than 5,000 cycles on the testbench. Measure this
again in another system: it is how long an interrupt may have to wait.

The linker script has to place two sections, `.stl_data` and `.stl_far`. That,
and everything else about the library, is in
[doc/library.md](../doc/library.md); what the library takes for granted about
the system is in [doc/assumptions.md](../doc/assumptions.md).
