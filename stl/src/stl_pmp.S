// Copyright ibex-stl contributors.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0

// Physical memory protection test.
//
//   uint32_t stl_pmp(void);   STL_PASS, or what differs in the signature
//
// Built if the core has a PMP (STL_CFG_PMP in stl_config.h), for one with 16
// entries and a granularity of 4 bytes.
//
// The PMP looks at three addresses at once: that of a load or store, that of
// the instruction being fetched, and that of the second half of an instruction
// which goes on into the next word. For each of the three, every entry has
// comparators of its own. So the test is, three times over, for all entries:
//   1. ranges (TOR) that end or begin next to the address, one for every bit
//      of it: the comparison is decided by that bit
//   2. naturally aligned regions: those that differ from the address in one
//      bit, those with all bits ones but one, which sets their size, and, with
//      the address in them, the largest, the two smallest and some in between
//   3. every permission, in user mode, and in machine mode with the lock bit
//   4. which of several entries that match decides
// The addresses are those of words of the test itself. The accesses the PMP
// has to refuse never leave the core. After that come accesses of which one
// half is allowed, and the registers: each holds a value of its own.
//
// An access that is allowed goes on, one that is refused traps. The handler
// folds in the cause, and the trap value as its distance from the address
// that was used.
//
// Loads and stores are checked as those of user mode from within machine mode
// (mstatus.MPRV). For a fetch the test goes to user mode, for one instruction
// that traps in any case.
//
// When it can be called
//   When the system starts, and while the application runs: the test puts all
//   registers of the PMP aside, and back before it returns. While it runs, the
//   application's entries are not in force. It cannot do that if an entry is
//   locked for good, or if mseccfg.MML or .MMWP is set, as nothing but a reset
//   undoes these. It then returns at once, without having changed anything,
//   and not with STL_PASS.
//
// For the lock bit the test sets mseccfg.RLB, with which a locked entry can be
// written again. What a locked entry does without it is not tested, nor what
// MML and MMWP do.
//
// The test also changes, and puts back: mtvec, mstatus, mie, mepc, mcause,
// mtval and cpuctrlsts. A trap that is not one of its own makes it fail. It
// must not be called from a trap handler.
//
// Only caller-saved registers are used, so nothing needs saving.

#include "stl_asm.h"
#include "stl_config.h"

#ifdef STL_CFG_PMP

  .option norvc

#define CSR_CPUCTRLSTS 0x7c0
#define CSR_MSECCFG 0x747
#define CSR_MSECCFGH 0x757
#define CSR_PMPCFG0 0x3a0
#define CSR_PMPADDR0 0x3b0

#define MSECCFG_MML 0x1
#define MSECCFG_MMWP 0x2
#define MSECCFG_RLB 0x4

#define MSTATUS_MPIE 0x80
#define MSTATUS_MPP 0x1800
#define MSTATUS_MPRV 0x20000

// An entry's configuration
#define R 0x01
#define W 0x02
#define X 0x04
#define TOR 0x08
#define NA4 0x10
#define NAPOT 0x18
#define L 0x80

// Registers with a fixed job, besides a0, a1 and a4 of the signature:
//   t3  the address under test, as the PMP has it: without its two low bits
//   t4  where to go on after a fetch
//   t5  the instruction to fetch
//   t6  the address to load from or store to
//   a3, a5  scratch of the handler
//   a7  what was loaded
//   ra  a choice between two kinds of ranges, see there
// and t0-t2, a2 and a6 are scratch of the parts of the test.

// ---------------------------------------------------------------------------
// The words under test: an instruction in the first, one in both
// ---------------------------------------------------------------------------
.macro PROBE_WORDS
  .balign 8
  .2byte 0x9002                    // + 0: c.ebreak
  .2byte 0x0073, 0x0000            // + 2: ecall, across the two words
  .2byte 0x0001
.endm

  .section .stl_far, "ax"
  .balign 8
stl_pmp_far:
  PROBE_WORDS

  .section .stl_data, "aw", @nobits
  .balign 8
stl_pmp_word:
  .space 8
stl_pmp_save:
  .space 4 * 9
stl_pmp_save_pmp:
  .space 4 * (4 + 16)

  .section .text
  .balign 8
stl_pmp_near:
  PROBE_WORDS

// ---------------------------------------------------------------------------
// Traps
// ---------------------------------------------------------------------------
  // Ibex takes an exception at mtvec and interrupt n at mtvec + 4n, and
  // mtvec is a multiple of 256.
  .balign 256
stl_pmp_vectors:
  j    stl_pmp_exception
  .rept 31
  j    stl_pmp_unexpected
  .endr

stl_pmp_exception:
  csrr a4, mcause
  SIG_ACC a0, a4, a1
  csrr a3, mepc
  andi a5, a4, 4
  csrr a4, mtval
  bnez a5, 2f
  // A fetch, or the instruction that was fetched: mtval is 0 for the second,
  // and the first half or the second half of the instruction for the first.
  beqz a4, 1f
  sub  a4, a4, a3
  addi a4, a4, 1
1:
  sub  a3, a3, t5                  // 0: it is the instruction it should be
  slli a3, a3, 4
  add  a4, a4, a3
  SIG_ACC a0, a4, a1
  jr   t4
2:
  // A load or store. Go on behind it; mstatus is then as it was before.
  sub  a4, a4, t6
  SIG_ACC a0, a4, a1
  addi a3, a3, 4
  csrw mepc, a3
  mret

// An interrupt: none is enabled, so only a non-maskable one gets here. The
// test cannot pass after that.
stl_pmp_unexpected:
  ori  a0, a0, 1
  slli a0, a0, 1
  mret

// Go to the instruction at t5 in the mode that mstatus.MPP has. It traps, and
// the handler goes on at t4.
stl_pmp_go:
  csrw mepc, t5
  mret

// ---------------------------------------------------------------------------
// The three ways to ask the PMP
// ---------------------------------------------------------------------------
.macro LOAD
  lw   a7, 0(t6)
.endm
.macro LOAD_STORE                   // a load, and a store that the next one sees
  lw   a7, 0(t6)
  SIG_ACC a0, a7, a1
  sw   t0, 0(t6)
.endm
.macro FETCH
  jal  t4, stl_pmp_go
.endm

// A load that has to be refused by every entry, and what a7 still holds.
.macro LOAD_BESIDE
  LOAD
  SIG_ACC a0, a7, a1
.endm

// A fetch that goes on into the word at t3, when no entry has that word, nor
// the one before. The first half is refused, whatever the PMP says of the
// second. So twice more with an entry that allows the first half: the last
// one, and then the first, with the second one off, as a range would begin at
// the address of the first. `cfg` is what the entries have. Uses a2, a6, a7.
.macro FETCH_BESIDE cfg
  FETCH
  addi a6, t3, -1
  csrrw a2, CSR_PMPADDR0 + 15, a6
  li   a6, (\cfg) * 0x00010101 | (NA4|X) << 24
  csrrw a7, CSR_PMPCFG0 + 3, a6
  FETCH
  csrw CSR_PMPCFG0 + 3, a7
  csrw CSR_PMPADDR0 + 15, a2
  addi a6, t3, -1
  csrrw a2, CSR_PMPADDR0, a6
  li   a6, (\cfg) * 0x01010000 | NA4|X
  csrrw a7, CSR_PMPCFG0, a6
  FETCH
  csrw CSR_PMPCFG0, a7
  csrw CSR_PMPADDR0, a2
.endm

// ---------------------------------------------------------------------------
// Entries
// ---------------------------------------------------------------------------
.macro FOR_ENTRIES first, last, insn:vararg
  .set entry, \first
  .rept \last - \first + 1
  \insn
  .set entry, entry + 1
  .endr
.endm

.macro SET_ADDR reg, n=entry
  csrw CSR_PMPADDR0 + \n, \reg
.endm

// The same address for a row of entries.
.macro SET_ADDRS reg, first=0, last=15
  FOR_ENTRIES \first, \last, SET_ADDR \reg
.endm

// The same configuration for all entries.
.macro SET_CFGS cfg
  li   a6, (\cfg) * 0x01010101
  csrw CSR_PMPCFG0 + 0, a6
  csrw CSR_PMPCFG0 + 1, a6
  csrw CSR_PMPCFG0 + 2, a6
  csrw CSR_PMPCFG0 + 3, a6
.endm
// ---------------------------------------------------------------------------
// 1. Ranges
// ---------------------------------------------------------------------------

// All entries are ranges, from the address of the entry before to their own.
// With `lo` in the first few and `hi` in the rest, one entry is the range from
// lo to hi, and all others are empty. It goes from entry 0 to entry 15; each
// time the access has to be allowed.
.macro RANGE_STEP ask, lo
  SET_ADDR \lo
  \ask
.endm
.macro RANGE_IN_EACH ask, lo, hi
  SET_ADDRS \hi
  \ask
  FOR_ENTRIES 0, 14, RANGE_STEP \ask, \lo
  SET_ADDR \lo, 15
.endm

// For every bit of the address: ranges whose one end differs from it in this
// bit, and in nothing above. The bits below are the other way round; or, if ra
// is all ones, the same as in the address.
//
// Then ranges that do not have it. The end that differs is in every other
// entry, and the top or the bottom of the address space in those between. So
// each entry has it as its beginning and as its end once, and never as both:
// the two comparisons are with the same register, and can go wrong together.
.macro SET_ADDRS_IN_TURN even, odd
  .set entry, 0
  .rept 8
  SET_ADDR \even
  .set entry, entry + 1
  SET_ADDR \odd
  .set entry, entry + 1
  .endr
.endm
.macro RANGES cfg, ask, ask_beside:vararg
  li   t0, 1
1:
  neg  a2, t0
  and  a2, t3, a2
  and  a6, t3, t0
  seqz a6, a6
  neg  a6, a6                      // all ones if the end is above the address
  beqz a6, 2f
  add  a2, a2, t0
  j    3f
2:
  addi a2, a2, -1
3:
  xor  t1, t3, t0
  xor  t1, t1, a2
  and  t1, t1, ra
  xor  t1, t1, a2
  li   t2, -1                      // below: from there to the top
  beqz a6, 4f
  addi t2, t1, 0                   // above: from 0 to there
  li   t1, 0
4:
  RANGE_IN_EACH \ask, t1, t2
  addi t1, a2, 0
  addi t2, a6, 0
  beqz a6, 5f
  csrci CSR_PMPCFG0, 0x1f          // entry 0 starts at 0, so it would have it
5:
  SET_ADDRS_IN_TURN t1, t2
  \ask_beside
  SET_ADDRS_IN_TURN t2, t1
  \ask_beside
  csrsi CSR_PMPCFG0, \cfg
  slli t0, t0, 1
  bnez t0, 1b
.endm

// The range from word t1 up to t2, and then one that ends where it began.
.macro RANGE_OF ask
  RANGE_IN_EACH \ask, t1, t2
  \ask
.endm

// ---------------------------------------------------------------------------
// 2. Naturally aligned regions
// ---------------------------------------------------------------------------

// Regions of 8 bytes that differ from the address in one bit. Then, unless ra
// is all ones, every size: one that differs in the bit next to the region, and
// one that has all bits ones but that which sets the size. No entry has the
// address in it.
.macro REGIONS_BESIDE ask:vararg
  li   t0, 2
1:
  andi a2, t3, -2
  xor  a2, a2, t0
  SET_ADDRS a2
  \ask
  slli t0, t0, 1
  bnez t0, 1b
  bnez ra, 3f
  li   t0, 1
2:
  addi a2, t0, -1
  or   a2, a2, t3
  not  a6, t0
  and  a2, a2, a6
  slli a6, t0, 1
  xor  a2, a2, a6
  SET_ADDRS a2
  \ask
  not  a2, t0
  SET_ADDRS a2
  \ask
  slli t0, t0, 1
  bgtz t0, 2b
3:
.endm

// The same with regions of 4 bytes, for which all bits are compared, always:
// the word next to the address, and the last one there is.
.macro WORDS_BESIDE ask:vararg
  xori a2, t3, 1
  SET_ADDRS a2
  \ask
  li   a2, -1
  SET_ADDRS a2
  \ask
.endm

// Each entry in turn is the only one that has the address in its region.
.macro REGION_STEP ask, in, out
  SET_ADDR \in
  \ask
  SET_ADDR \out
.endm
.macro REGION_IN_EACH ask, in, out
  SET_ADDRS \out
  FOR_ENTRIES 0, 15, REGION_STEP \ask, \in, \out
.endm

// Each entry in turn is the only one that has the address in its region: the
// largest there is, and then, unless ra is all ones, smaller ones. There is one
// for every bit that is 1 in the address, the one whose size is set by that
// bit, which then has to be left out of the comparison. The bits that are 0
// differ from those of the largest region.
//
// How many bits are 1 depends on where the program is linked, and the signature
// must not. So each of the smaller ones starts from the signature that the
// largest one started from, has to end with the same, and what differs is
// collected in `diff`. Uses a2, a6.
.macro REGIONS_OF_EACH_SIZE ask, diff
  addi a6, a0, 0
  li   t1, -1
  xori t2, t3, -1
  andi t2, t2, -2
  REGION_IN_EACH \ask, t1, t2
  bnez ra, 3f
  addi a2, a0, 0
  li   \diff, 0
  li   t0, 1
1:
  and  t1, t3, t0
  beqz t1, 2f
  addi t1, t0, -1
  or   t1, t1, t3
  xor  t1, t1, t0
  addi a0, a6, 0
  REGION_IN_EACH \ask, t1, t2
  xor  a0, a0, a2
  or   \diff, \diff, a0
2:
  slli t0, t0, 1
  bnez t0, 1b
  addi a0, a2, 0
  SIG_ACC a0, \diff, a1
3:
.endm

// ---------------------------------------------------------------------------
// 3. Permissions
// ---------------------------------------------------------------------------

// Each entry in turn is the only one there is: with no permission, then with
// R, RW, X and RWX.
.macro PERMISSION_STEP ask
  slli a6, t0, 8 * (entry % 4)
  csrw CSR_PMPCFG0 + entry / 4, a6
  \ask
  .if entry % 4 == 3
  csrwi CSR_PMPCFG0 + entry / 4, 0
  .endif
.endm
.macro PERMISSIONS ask, cfg
  SET_CFGS 0
  li   t1, R << 4 | (R|W) << 8 | X << 12 | (R|W|X) << 16
1:
  andi t0, t1, 0xf
  ori  t0, t0, \cfg
  FOR_ENTRIES 0, 15, PERMISSION_STEP \ask
  srli t1, t1, 4
  bnez t1, 1b
  SIG_ACC a0, a7, a1
.endm

// ---------------------------------------------------------------------------
// 4. The first entry that matches decides
// ---------------------------------------------------------------------------

// All entries have the address in their region. The first `entry` of them are
// off, the next one is `one`, the others are `rest`.
.macro PRIORITY_STEP ask, one, rest
  li   a6, (((\one) | (\rest) * 0x01010100) << (8 * (entry % 4))) & 0xffffffff
  csrw CSR_PMPCFG0 + entry / 4, a6
  \ask
  .if entry % 4 == 3
  csrwi CSR_PMPCFG0 + entry / 4, 0
  .endif
.endm
.macro PRIORITY ask, one, rest
  SET_CFGS \rest
  FOR_ENTRIES 0, 15, PRIORITY_STEP \ask, \one, \rest
.endm

// In machine mode: an entry that allows before others that refuse, the other
// way round, and one that is not locked, which is for user mode only.
.macro PRIORITIES ask
  PRIORITY \ask, L|NA4|R|X, L|NA4
  PRIORITY \ask, L|NA4, L|NA4|R|X
  PRIORITY \ask, NA4, L|NA4
.endm

// ---------------------------------------------------------------------------
// The mode that is asked for
// ---------------------------------------------------------------------------
.macro AS_MACHINE
  li   a6, MSTATUS_MPIE | MSTATUS_MPP
  csrw mstatus, a6
.endm
.macro LOADS_AS_USER
  li   a6, MSTATUS_MPIE | MSTATUS_MPRV
  csrw mstatus, a6
.endm
.macro FETCH_AS_USER
  li   a6, MSTATUS_MPIE
  csrw mstatus, a6
.endm

// ---------------------------------------------------------------------------
// Addresses: loads from the word at t6. Returns to t4. For ra see RANGES.
// ---------------------------------------------------------------------------
stl_pmp_loads:
  srli t3, t6, 2
  LOADS_AS_USER
  SET_CFGS TOR|R
  RANGES TOR|R, LOAD, LOAD_BESIDE
  addi t1, t3, 0
  addi t2, t3, 1
  RANGE_OF LOAD
  SET_CFGS NAPOT|R
  REGIONS_BESIDE LOAD_BESIDE
  // The address with all bits the other way round is what the other entries
  // have here.
  andi t1, t3, -2
  xori t2, t1, -2
  REGION_IN_EACH LOAD, t1, t2
  REGIONS_OF_EACH_SIZE LOAD, t5
  SET_CFGS NA4|R
  WORDS_BESIDE LOAD_BESIDE
  REGION_IN_EACH LOAD, t3, t2
  SIG_ACC a0, a7, a1
  jr   t4

// ---------------------------------------------------------------------------
// Addresses: fetches of the two instructions at t5. Returns to t6. For ra see
// RANGES.
//
// The second one is in two words, t3 - 1 and t3, and both have to be allowed.
// Where the first word is at a multiple of 8, the two differ in one bit only,
// so a range that begins or ends at another bit has both or neither.
// ---------------------------------------------------------------------------
stl_pmp_fetches:
  FETCH_AS_USER
  srli t3, t5, 2
  SET_CFGS TOR|X
  addi t1, t3, 0                   // the first instruction: the first word
  addi t2, t3, 1
  RANGE_OF FETCH
  addi t5, t5, 2                   // and from here on the second one
  addi t2, t3, 2
  RANGE_OF FETCH
  addi t3, t3, 1
  RANGES TOR|X, FETCH, FETCH_BESIDE TOR|X
  SET_CFGS NAPOT|X
  REGIONS_BESIDE FETCH_BESIDE NAPOT|X
  andi t1, t3, -2
  xori t2, t1, -2
  REGION_IN_EACH FETCH, t1, t2
  REGIONS_OF_EACH_SIZE FETCH, a7
  SET_CFGS NA4|X
  WORDS_BESIDE FETCH_BESIDE NA4|X
  addi t2, t3, -1
  REGION_IN_EACH FETCH, t2, t3
  REGION_IN_EACH FETCH, t3, t2
  jr   t6

  .globl stl_pmp
  .type stl_pmp, @function
stl_pmp:
  STL_ENTER STL_ID_PMP

  li   a0, 0                       // signature

  // Is there anything that could not be undone?
  csrr a5, CSR_MSECCFG
  andi a4, a5, MSECCFG_MML | MSECCFG_MMWP
  bnez a4, stl_pmp_end
  andi a5, a5, MSECCFG_RLB
  bnez a5, 1f
  csrr a4, CSR_PMPCFG0 + 0
  csrr a5, CSR_PMPCFG0 + 1
  or   a4, a4, a5
  csrr a5, CSR_PMPCFG0 + 2
  or   a4, a4, a5
  csrr a5, CSR_PMPCFG0 + 3
  or   a4, a4, a5
  li   a5, L * 0x01010101
  and  a4, a4, a5
  bnez a4, stl_pmp_end
1:

  // mstatus first: with the caller's, loads and stores may be those of user
  // mode.
  li   a5, MSTATUS_MPIE | MSTATUS_MPP
  csrrw a5, mstatus, a5
  la   a2, stl_pmp_save
  sw   a5, 0(a2)
  csrrw a5, mie, zero
  sw   a5, 4(a2)
  csrr a5, mepc
  sw   a5, 8(a2)
  csrr a5, mcause
  sw   a5, 12(a2)
  csrr a5, mtval
  sw   a5, 16(a2)
  csrr a5, CSR_CPUCTRLSTS
  sw   a5, 20(a2)
  csrr a5, CSR_MSECCFG
  sw   a5, 24(a2)
  la   a5, stl_pmp_vectors
  csrrw a5, mtvec, a5
  sw   a5, 28(a2)
  sw   ra, 32(a2)
  la   a2, stl_pmp_save_pmp
  .set i, 0
  .rept 16
  csrr a5, CSR_PMPADDR0 + i
  sw   a5, 16 + 4 * i(a2)
  .set i, i + 1
  .endr
  // The last entries go first: what this program is allowed by one of the
  // first is not refused by one behind it in the meantime.
  .irp n, 3, 2, 1, 0
  csrrw a5, CSR_PMPCFG0 + \n, zero
  sw   a5, 4 * \n(a2)
  .endr

  // ---------------------------------------------------------------------
  // The registers
  // ---------------------------------------------------------------------
  csrr a4, CSR_MSECCFGH
  SIG_ACC a0, a4, a1
  csrwi CSR_MSECCFG, 0
  csrr a4, CSR_MSECCFG
  SIG_ACC a0, a4, a1
  csrwi CSR_MSECCFG, MSECCFG_RLB   // it stays set until the end
  csrr a4, CSR_MSECCFG
  SIG_ACC a0, a4, a1

  // Each address gets a value of its own, then that value the other way round.
.macro ADDR_WRITE
  csrw CSR_PMPADDR0 + entry, t0
  add  t0, t0, t1
.endm
.macro ADDR_READ
  csrr a4, CSR_PMPADDR0 + entry
  SIG_ACC a0, a4, a1
.endm
  li   t0, 0x0f1e2d3c
  li   t1, 0x11111111
  li   t2, 2
1:
  addi a2, t0, 0
  FOR_ENTRIES 0, 15, ADDR_WRITE
  FOR_ENTRIES 0, 15, ADDR_READ
  not  t0, a2
  neg  t1, t1
  addi t2, t2, -1
  bnez t2, 1b

  // The same with the configurations. Two bits of each are always 0, and so is
  // the permission to write without that to read. The addresses are 0, so
  // that the locked ones among these entries refuse nothing to this program.
  SET_ADDRS zero
.macro CFG_PATTERN c0, c1, c2, c3
  .set i, 0
  .irp c, \c0, \c1, \c2, \c3
  li   a5, \c
  csrw CSR_PMPCFG0 + i, a5
  .set i, i + 1
  .endr
  .irp n, 0, 1, 2, 3
  csrr a4, CSR_PMPCFG0 + \n
  SIG_ACC a0, a4, a1
  .endr
.endm
  CFG_PATTERN 0x33221100, 0x77665544, 0xbbaa9988, 0xffeeddcc
  CFG_PATTERN 0xccddeeff, 0x8899aabb, 0x44556677, 0x00112233
  SET_CFGS 0

  // ---------------------------------------------------------------------
  // Loads and stores
  // ---------------------------------------------------------------------
  li   a7, 0x5a3cc3a5
  la   t6, stl_pmp_word
  sw   a7, 0(t6)
  sw   a7, 4(t6)
  li   ra, 0
  jal  t4, stl_pmp_loads

  // t3 is even, so it stands for the 8 bytes at t6.
  SET_ADDRS t3
  PERMISSIONS LOAD_STORE, NAPOT
  AS_MACHINE
  PERMISSIONS LOAD_STORE, L|NAPOT
  PRIORITIES LOAD

  // Accesses that go on into the next word, when only the first is allowed,
  // and when only the second is.
  LOADS_AS_USER
  SET_CFGS 0
  csrwi CSR_PMPCFG0, NA4|R|W
  li   a2, 0x96e1781e
.macro ACROSS_WORDS
  lw   a7, 1(t6)
  lh   a7, 3(t6)
  sw   a2, 2(t6)
  sh   a2, 3(t6)
.endm
  ACROSS_WORDS
  addi t0, t3, 1
  csrw CSR_PMPADDR0, t0
  ACROSS_WORDS
  SIG_ACC a0, a7, a1
  AS_MACHINE
  lw   a4, 0(t6)
  SIG_ACC a0, a4, a1
  lw   a4, 4(t6)
  SIG_ACC a0, a4, a1

  la   t6, stl_pmp_far
  addi t6, t6, 4                   // with the lowest bit the other way round
  li   ra, -1
  jal  t4, stl_pmp_loads

  // ---------------------------------------------------------------------
  // Fetches
  // ---------------------------------------------------------------------
  la   t5, stl_pmp_far
  jal  t6, stl_pmp_fetches
  la   t5, stl_pmp_near
  li   ra, 0
  jal  t6, stl_pmp_fetches

  // t3 is the second word. In user mode its entry refuses it, while all the
  // others allow the first word.
.macro SECOND_WORD_STEP
  csrw CSR_PMPADDR0 + entry, t3
  li   a6, (NA4|X) * 0x01010101 - (X << (8 * (entry % 4)))
  csrw CSR_PMPCFG0 + entry / 4, a6
  FETCH
  csrw CSR_PMPADDR0 + entry, t2
  .if entry % 4 == 3
  li   a6, (NA4|X) * 0x01010101
  csrw CSR_PMPCFG0 + entry / 4, a6
  .endif
.endm
  SET_ADDRS t2
  FOR_ENTRIES 0, 15, SECOND_WORD_STEP
  // In machine mode the first word is allowed with no entry.
  AS_MACHINE
  SET_CFGS 0
  SET_ADDRS t3
  PERMISSIONS FETCH, L|NA4
  PRIORITIES FETCH
  // The first instruction, which is in the first word alone
  la   t5, stl_pmp_near
  SET_CFGS 0
  SET_ADDRS t2
  PERMISSIONS FETCH, L|NA4
  PRIORITIES FETCH
  FETCH_AS_USER
  PERMISSIONS FETCH, NA4

  // ---------------------------------------------------------------------
  // Put everything back
  // ---------------------------------------------------------------------
  AS_MACHINE
  SET_CFGS 0
  la   a2, stl_pmp_save_pmp
  .set i, 0
  .rept 16
  lw   a5, 16 + 4 * i(a2)
  csrw CSR_PMPADDR0 + i, a5
  .set i, i + 1
  .endr
  .irp n, 0, 1, 2, 3
  lw   a5, 4 * \n(a2)
  csrw CSR_PMPCFG0 + \n, a5
  .endr
  la   a2, stl_pmp_save
  lw   ra, 32(a2)
  lw   a5, 28(a2)
  csrw mtvec, a5
  lw   a5, 24(a2)
  csrw CSR_MSECCFG, a5
  lw   a5, 20(a2)
  csrw CSR_CPUCTRLSTS, a5
  lw   a5, 16(a2)
  csrw mtval, a5
  lw   a5, 12(a2)
  csrw mcause, a5
  lw   a5, 8(a2)
  csrw mepc, a5
  lw   a5, 4(a2)
  csrw mie, a5
  lw   a5, 0(a2)
  csrw mstatus, a5

stl_pmp_end:
  STL_RETURN STL_ID_PMP, STL_EXPECTED_PMP
  .size stl_pmp, . - stl_pmp

#endif  // STL_CFG_PMP
