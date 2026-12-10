// Ibex sources for the "small" configuration, plus the lowRISC primitives
// ibex_top needs. Paths are relative to IBEX_ROOT, which the Makefile exports.
//
// Packages are listed in dependency order; modules are found by name through
// the -y directories.

+incdir+${IBEX_ROOT}/rtl
+incdir+${IBEX_ROOT}/vendor/lowrisc_ip/ip/prim/rtl
+incdir+${IBEX_ROOT}/vendor/lowrisc_ip/dv/sv/dv_utils

${IBEX_ROOT}/vendor/lowrisc_ip/ip/prim/rtl/prim_util_pkg.sv
${IBEX_ROOT}/vendor/lowrisc_ip/ip/prim/rtl/prim_mubi_pkg.sv
${IBEX_ROOT}/vendor/lowrisc_ip/ip/prim/rtl/prim_secded_pkg.sv
${IBEX_ROOT}/vendor/lowrisc_ip/ip/prim/rtl/prim_count_pkg.sv
${IBEX_ROOT}/vendor/lowrisc_ip/ip/prim/rtl/prim_cipher_pkg.sv
${IBEX_ROOT}/vendor/lowrisc_ip/ip/prim_generic/rtl/prim_ram_1p_pkg.sv
${IBEX_ROOT}/rtl/ibex_pkg.sv
${IBEX_ROOT}/rtl/ibex_cheriot_pkg.sv

-y ${IBEX_ROOT}/rtl
-y ${IBEX_ROOT}/vendor/lowrisc_ip/ip/prim/rtl
-y ${IBEX_ROOT}/vendor/lowrisc_ip/ip/prim_generic/rtl
+libext+.sv
