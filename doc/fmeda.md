# The FMEDA workbook

`make fmeda` turns the results of a gate-level campaign into a spreadsheet for
a failure-mode analysis (FMEDA) after ISO 26262-5. The measured numbers are in
it. Whoever integrates the core adds the failure rates and the judgements, and
the metrics follow by formulas in the sheet.

**It is a template to support an analysis, not a certified FMEDA.** It does
not say that a product reaches an ASIL, and neither does this repository.

```sh
make gate-report      # the campaign has to be complete, see gate.md
make fmeda
```

| file in `$BUILD/gate/fmeda` | |
| --- | --- |
| `stl-fmeda.xlsx` | the workbook |
| `stl-fmeda.csv` | the measured rows, one per part, for tools |

`stl` is the name of the campaign (`CAMPAIGN`). The workbook needs the Python
package [openpyxl](https://pypi.org/project/openpyxl/) (3.1 was used); nothing
else in the flow does, and without it only the CSV file is written. `make
fmeda` needs no Yosys and no simulator, only the campaign's `results.db`,
`sites.csv` and `waive.csv`. Like the report, it reads the waive list again
into the database.

The file holds formulas and no results. Excel and LibreOffice calculate when
they open it; a viewer that does not shows empty cells.

## The sheets

| sheet | |
| --- | --- |
| Read me | how to fill it in, the colours |
| Inputs | what holds for the whole core: failure rate, how the library is used, defaults for the parts |
| Metrics | SPFM, LFM, the contribution to PMHF, the targets of ASIL B, C and D, checks |
| Parts | one row per part of the core, and one for transient faults |
| Other hardware | free rows: first the safety mechanisms outside the core, then any other element |
| Instances | the measured rows, one per instance, as in `make gate-report` |
| Sources | commits, hashes, netlist, fault model, what is not covered, references |

Yellow cells are inputs, blue ones measured, violet ones targets, white ones
calculated.

Nothing is assumed silently. The failure rate, when the library runs, the
watchdog, the trap handler and the waived faults have no default: until they
are answered, the metrics show `-`. The shares have a placeholder (all of the
core safety related, no safe fraction, no other mechanism). Every input has a
cell for its source or reason, and counts as not confirmed while that is
empty. The first line of Metrics says how many are missing or not confirmed.

## The parts

A part is one or more instances of the RTL hierarchy, listed under
`[[gate.part]]` in `stl.toml`; the first prefix that matches wins, and an
instance that matches none goes to a part called `other`. The sheet Parts adds
up the sheet Instances by the name in its first column, so the cut can be
changed in the workbook too.

## The formulas

For each part, with λ in FIT (failures in 10^9 hours):

| | |
| --- | --- |
| λ | failure rate of the core × the part's share of the cells, or of the area you enter |
| K | coverage of the library: detected / (faults − waived) |
| λ<sub>SR</sub> | λ × share that is safety related; the rest is in no metric |
| λ<sub>S</sub> | safe: the waived share of λ<sub>SR</sub>, and the safe fraction of what remains |
| λ<sub>D</sub> | λ<sub>SR</sub> − λ<sub>S</sub> |
| λ<sub>SPF</sub>, λ<sub>RF</sub> | λ<sub>D</sub> × (1 − K) × (1 − coverage of other mechanisms): single-point if nothing covers the part, residual otherwise |
| λ<sub>MPF</sub> | λ<sub>D</sub> − λ<sub>SPF</sub> − λ<sub>RF</sub> |
| λ<sub>MPF,L</sub> | latent: what only another mechanism controls, and does not report |

and over all parts

- SPFM = 1 − Σ(λ<sub>SPF</sub> + λ<sub>RF</sub>) / Σλ<sub>SR</sub>
- LFM = 1 − Σλ<sub>MPF,L</sub> / Σ(λ<sub>SR</sub> − λ<sub>SPF</sub> − λ<sub>RF</sub>)

The answers on Inputs change K and where it counts:

- **Without a watchdog**, faults that ended in `hang` or `abnormal` count as
  not detected; **without a trap handler** that reports, those that ended in
  `trap`. See [report.md](report.md#the-outcomes).
- **The waived faults are safe faults** if the system keeps to
  [assumptions.md](assumptions.md), debug being off among it. Otherwise they
  stay in λ<sub>D</sub> and in the denominator of K, as faults that are not
  detected.
- **If the library does not run within the fault-tolerant time interval**, K
  is 0 in SPFM. If it runs often enough to find latent faults, at start-up for
  example, it takes its share off λ<sub>MPF,L</sub> instead. That share is K,
  taken to be the same for the faults another mechanism controls as for all.

The coverage of other mechanisms is asked for as a share of the faults the
library leaves, not of all faults. Two coverages of the same faults cannot
simply be multiplied; how far they overlap is for the integrator to know.

## What the numbers can carry

- **Permanent faults only.** The campaign injects stuck-at faults. A transient
  fault is gone, or has done its harm, before a test that runs now and then
  comes by. Transient faults have a row and an SPFM of their own, in which the
  library counts for nothing. Without a failure rate for them they are in no
  figure, and the sheet says so next to the figure.
- **Shares are approximations.** They are shares of the cells of a generic
  netlist made by Yosys ([gate.md](gate.md#limits)), and count a flop like a
  NAND gate. With a netlist of your own, enter the area of every part. The
  coverage remains that of the generic netlist.
- **Within a part, all pin faults weigh the same.**
- **The safe fraction applies to detected and undetected faults alike.** The
  ones a test does not find may well be harmless more often; the workbook does
  not claim it.
- **The time interval is yours to state.** The campaign does not know how often
  the library runs, how long the system takes to react, or how long the safety
  goal allows.
- **LFM needs the safety mechanisms.** Their own faults are a large part of the
  latent ones. It is only calculated once they are listed on Other hardware and
  Inputs says that all are. Transient faults are not in it.
- **PMHF is only a contribution**: the single-point and residual faults of what
  was entered. The part of two faults that meet is missing, which needs the
  lifetime and which mechanism guards what. The figure can show that a target
  is exceeded, never that it is met, and the targets are for the whole item.
- **No failure modes.** The campaign counts faults, it does not say what a
  fault does to the application. The column for it on Parts is empty.

For scale: with the campaign in [gate.md](gate.md#what-it-gives-today), all
questions answered in the library's favour and the placeholders left as they
are, SPFM of the core for permanent faults is 94.5 %. That is a property of
the template's defaults, not of a system.

## Sources

The standard was not at hand when this was written. The definitions and
targets are from what others have published about it; check them against the
standard before you use them. The targets are cells in the workbook and can be
changed.

- D. Johansson, P. Karlsson,
  [Safety mechanisms for random ECU hardware failures in compliance with ISO 26262](https://publications.lib.chalmers.se/records/fulltext/218280/218280.pdf),
  Chalmers University of Technology, 2015, section 2.6: the fault classes, and
  the formulas of SPFM (2.4), LFM (2.5) and PMHF (2.6, 2.7), after the edition
  of 2011. Safe faults are in the denominators of both metrics.
- Texas Instruments,
  [SLOA294A](https://www.ti.com/lit/SLOA294), table 2-1: the targets. SPFM 90,
  97 and 99 %, LFM 60, 80 and 90 %, PMHF 100, 100 and 10 FIT for ASIL B, C, D.
- iso26262.academy,
  [SPFM, LFM and PMHF Calculator](https://iso26262.academy/features/hardware-metrics-calculator):
  the same formulas and targets for the edition of 2018 (part 5, equations C.7
  and C.8, tables 4 to 6); no targets for ASIL A; those for ASIL B, and the LFM
  for ASIL C, are recommendations.
- Siemens EDA,
  [Similar but different – The tale of transient and permanent faults](https://static.sw.cdn.siemens.com/siemens-disw-assets/public/1cJxQvFPDlqp9ZGrEoY3xG/en-US/siemens-eda-wp_similar-but-different-the-tale-of-transient-and-permanent-faults.pdf):
  SPFM and PMHF for transient and permanent faults, LFM for permanent ones
  only; a software test library covers few transient faults or none.
