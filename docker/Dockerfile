# Copyright ibex-stl contributors.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0

# The tools of the flow, in the versions the figures in doc/ were made with.
# This repository and the Ibex sources are not in the image, they are mounted
# into it, see README.md. For x86-64 only, as the packages below are.

FROM docker.io/library/ubuntu:24.04 AS packages
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates curl

# Of the OSS CAD Suite (2.5 GB), Yosys with its slang frontend and the solver.
ARG OSS_CAD_SUITE=20260902
ARG OSS_CAD_SUITE_SHA256=d7d24ec3bdecfbc1a8f69c42b5190045571546f4f8293446bc08fc3139e641da
RUN date=$(echo $OSS_CAD_SUITE | sed 's/\(....\)\(..\)\(..\)/\1-\2-\3/') && \
    curl -sSfL --retry 3 -o /tmp/suite.tgz https://github.com/YosysHQ/oss-cad-suite-build/releases/download/$date/oss-cad-suite-linux-x64-$OSS_CAD_SUITE.tgz && \
    echo "$OSS_CAD_SUITE_SHA256  /tmp/suite.tgz" | sha256sum -c && \
    cd /opt && tar xzf /tmp/suite.tgz --wildcards \
        oss-cad-suite/VERSION oss-cad-suite/license oss-cad-suite/share/yosys \
        'oss-cad-suite/*/yosys' 'oss-cad-suite/*/yosys-abc' 'oss-cad-suite/*/yices-sat' \
        oss-cad-suite/bin/yosys-config \
        oss-cad-suite/lib/tcl8.6 'oss-cad-suite/lib/ld-linux-x86-64.so*' \
        'oss-cad-suite/lib/libc.so*' 'oss-cad-suite/lib/libm.so*' \
        'oss-cad-suite/lib/libstdc++.so*' 'oss-cad-suite/lib/libgcc_s.so*' \
        'oss-cad-suite/lib/libffi.so*' 'oss-cad-suite/lib/libz.so*' \
        'oss-cad-suite/lib/libtcl8.6.so*' 'oss-cad-suite/lib/libreadline.so*' \
        'oss-cad-suite/lib/libtinfo.so*' && \
    rm /tmp/suite.tgz

# Of the RISC-V GCC, what compiles C and assembly. The programs link nothing
# of the compiler's own, so its libraries for 32 other targets can go.
ARG RISCV_GCC=15.2.0-1
ARG RISCV_GCC_SHA256=aaaa8060c914851a3e5ee1ba82cc3d6f80972f90638a05c6e823a37557a33758
RUN curl -sSfL --retry 3 -o /tmp/gcc.tgz https://github.com/xpack-dev-tools/riscv-none-elf-gcc-xpack/releases/download/v$RISCV_GCC/xpack-riscv-none-elf-gcc-$RISCV_GCC-linux-x64.tar.gz && \
    echo "$RISCV_GCC_SHA256  /tmp/gcc.tgz" | sha256sum -c && \
    mkdir /opt/riscv-gcc && tar xzf /tmp/gcc.tgz -C /opt/riscv-gcc --strip-components=1 \
        --exclude='*/riscv-none-elf/lib/rv*' --exclude='*/lib/gcc/riscv-none-elf/*/rv*' \
        --exclude='*/bin/*-lto-dump' --exclude='*/bin/*-gdb*' --exclude='*/lib/python*' \
        --exclude='*/cc1plus' --exclude='*/share/doc' && \
    rm /tmp/gcc.tgz

FROM docker.io/verilator/verilator:v5.052 AS verilator

FROM docker.io/library/ubuntu:24.04
RUN apt-get update && apt-get install -y --no-install-recommends \
        ca-certificates g++ git make perl python3 python3-venv sqlite3 && \
    rm -rf /var/lib/apt/lists/*
RUN python3 -m venv /opt/venv && /opt/venv/bin/pip install --no-cache-dir \
        pyslang==11.0.0 PyYAML==6.0.3 openpyxl==3.1.5
COPY --from=verilator /usr/local /usr/local
COPY --from=packages /opt/oss-cad-suite /opt/oss-cad-suite
COPY --from=packages /opt/riscv-gcc /opt/riscv-gcc

# The mounted repositories belong to whoever mounts them.
RUN git config --system --add safe.directory '*'

# The environment wins over a local.mk, whose paths are those of the host.
# OBJCACHE: the Verilator image compiles through ccache, which is not here and
# would lose its cache with the container.
ENV PATH=/opt/venv/bin:/opt/riscv-gcc/bin:$PATH \
    IBEX_ROOT=/work/ibex \
    BUILD=/work/ibex-build \
    VERILATOR=verilator \
    CROSS=riscv-none-elf- \
    PYTHON=python3 \
    YOSYS=/opt/oss-cad-suite/bin/yosys \
    SAT_SOLVER="yices-sat -m" \
    OBJCACHE= \
    LANG=C.UTF-8 \
    HOME=/tmp
WORKDIR /work/ibex-stl
CMD ["make", "check-tools"]
