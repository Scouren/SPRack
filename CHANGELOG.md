# Changelog

What changed for someone translating netlists or using the Python package.
Newest first within each section.

## 0.10.0 (2027-01-01)

### Added

- `espice`, the language of ESpice's circuit-spice: read, written and run (`Circuit.simulate("espice")`, the program on PATH or `$SPRACK_CIRCUIT_SPICE`), with its `.step`, `.mc`, `.fft`, `.pss`, `.hb`, `.pac`, `.pnoise`, `.hbac`, `.hbnoise` and `.trannoise`. Every line of its grammar was run in the program (`tests/espice.py`).

- `pspice`, to read the models that makers of parts write for PSpice.

- The node of an oscillator, `oscnode` of `hb` and `pss`, and the number of harmonics of a `.four`, `harms`: ESpice's `.hb v(a) 1g 16` and `.four 1k v(out) 16`. An error where the target has no word for them.

- An ngspice `.control` block into ESpice: what it prints or writes (`print`, `write`, `wrdata`, `save`) is a `.print` or a `.save` of the analysis before it, and `set temp=`, `option` and `$x` are followed.
- A loop of such a block that sets a value and runs again (`foreach`, `while`, `dowhile`, `repeat` around `alter`, `alterparam`, `set temp`) is a `.step` over the values, loops in each other steps in each other; runs that are no list of values are an `.alter` each, and a loop that only resets a circuit with random numbers is a `.mc`. A script whose runs hang on a result is refused whole.
- A `let` of such a block is written out where a `meas` or a `print` names it: `let g=db(v(out)/v(in))`, `meas ac f3 when g=-3` is `.meas ac f3 when par('vdb(out)-vdb(in)')=-3`. What no line can say of one (`deriv`, `cph`) is an error where it is asked for.
- The measurements of such a block (`meas`): a node by its bare name, a level that is a formula of earlier results, `cross=last`, `min_at` and `max_at`, `trig at=`.

### Changed

- Into ESpice: the options that only say how ngspice looks for a solution or prints (`itl1`, `pivtol`, `noinit`, `seed`, ...) are a note and no longer an error; `.alter` is written, which circuit-spice 3fbd031d does not read yet.
- A command of an ngspice `.control` block that only shows something (`plot`, `echo`, `settype`, `set color0=white`, ...) is a note and no longer an error, in every other simulator's language; and a block that holds no analysis is no longer one.

### Fixed

- HiSIM2 (`level=68`) into ESpice is written and no longer refused: the program agrees with ngspice 47 on it.
- A coil across a source (a transformer on a sine) and coils side by side are a warning into ESpice and no longer an error: the program has had their operating point since 1 January 2027.
- `ac=2` on an ngspice source is `ac 2`, into every other simulator; the value was lost.
- ngspice netlists lost lines, or were refused, over what ngspice 47 reads: text behind a `.end`; an `.include` or a `.lib` on the first line, which was taken for the title; `$PDK_ROOT` in those two, which was taken for a comment; `v1 a 0 dc vdd` and `pulse(0 vdd 1n)` with a parameter's bare name; `SINE(`; `.temp=25`; a comment behind a `;` without a blank; a subcircuit called `3bitdac`; `.model rm r(resistance=2k)`; a `.control` block without its `.endc`, or with a `.end` in it.
- A `.meas` into ESpice with `cross=last`, or that holds one voltage against another (`when v(a)=v(b)`), was written as an expression, which the program refuses.
- In an ngspice `.control` block `$x` is a variable; all from it on was read as a comment, without a word.
- `Circuit.simulate` stopped with an IndexError behind a plot of no analysis it knows.

## 0.9.3 (2026-12-28)

### Fixed

- `tc=1m,2u` on a resistor was written as one parameter with two values, which Xyce and VACASK refuse; it is `tc1=` and `tc2=` now, and a capacitor's is translated too.
- A TABLE of more than some twenty points, and any other long repeated group, was not read in any dialect: "no rule understood this line".
- Braces inside an expression (`if(v(a)>{vth},1,0)`) group as parentheses do; the expression was carried over untranslated.
- Xyce's smooth switch was written as one that jumps, or not at all; it is a resistor of its formula where the target has no such switch.
- HSPICE's `poly(1)` with one coefficient is a linear source; the other simulators took the coefficient for a constant.

## 0.9.2 (2026-12-26)

### Fixed

- A program with a hyphen in its name, in a grammar's `run` section, is found by a variable a shell can set: `SPRACK_MY_SPICE` for `my-spice`.
- A minus before a power in an ngspice `.param` gave another value in the other simulators: `1+-2**2` is written `1+(-2)**2`, and `1+-x**2` is `1+x**(-2)`.
- An ngspice MESA or HFET card lost its level, with no warning: `nmf level=3` and `level=4` were written as level 2, `nhfet level=6` as level 5.
- `Circuit.simulate("ngspice")` gave no `dc` plot for a sweep of a resistor.

## 0.9.1 (2026-12-25)

### Fixed

- A VACASK netlist with a `/* comment */` in its title crashed the reader (0.4.2 too).
- A node whose name holds a bracket (`a(1`, between quotes in VACASK) was refused as a signal by the Python package.

## 0.9.0 (2026-12-24)

### Changed: may need action

- `sprack dialects` and `sprack.DIALECTS` are the six simulators. `cdl` and `verilog` are formats (`sprack.FORMATS`), written by name as before. The `espice` and `cktimg` dialects are gone; `Circuit.draw` needs neither.
- A `.spgrammar` file must say `verilog-a` and `verilog`: whether the simulator takes the two languages.
- `--xyce-plugin` is `--provide`.
- `Circuit.job` and `Circuit.simulate` raise `Unsupported` where a model the circuit uses, also inside a PDK's device, lost a parameter in the translation.
- `sprack.jobs` is written anew, with no simulator in it: how each is run is the `run` section of its grammar.
- A tolerance the target cannot say is a warning, not an error.
- `docs/` is one directory of six pages.

### Added

- `Circuit.simulate(simulator)` runs a circuit and gives its results under the circuit's names: `r["tran"]["v(out)"]`, `r["op"]["i(vdd)"]`, `plot.cross`, `plot.at`, `r.report`. `sprack.read_results` reads a result file.
- `c.nmos`, `c.pmos`, `pdk.vdd` and `pdk.lmin`: the plain transistors of any PDK, their sizes in metres (`core` in a manifest).
- `sprack.HDL`, and an error for a netlist with both Verilog-A and Verilog that names who takes the two together.
- sky130A, GF180MCU and IHP SG13G2 run in VACASK: models with bins, a library's `scale`, names shared by a model and a subcircuit, the PDK's own compiled modules.
- Examples: an inverter on any PDK in any simulator, and amplifiers measured and drawn by cktImg.
- Grammar directives: `precedence`, `means`, `says`, `differs ... when`, `tolerances`, `lookup`, `states`, `derived`, `multiplier`, `initial`, `wavedc`, `stepcount`, `takes`, `bins`, `nobins`, `unscaled`, `modulecard`, `poly`, `run`, `format`, `digitname`, `no *`, `inert *`.
- A netlist under 8 MB is read whole and once, 1.4 to 1.9 times as fast, for some twenty times its size in memory. `SPRACK_WHOLE=0` streams it.

### Fixed

Each of these gave another result, or a netlist the simulator refuses, with no warning:

- A source with a waveform in `.op`, `.dc` and `.ac`: 0 in Xyce without a DC value, the waveform's start in VACASK whatever its DC value.
- Names through subcircuits: `v(x1.n)` into Xyce and VACASK, `i(x1.v1)` into ngspice, in saves, measures and expressions; and names VACASK takes only between quotes (`a[0]`, `net-1`).
- A parameter dropped from a PDK's model: IHP's low-voltage transistors were 12 % off in Xyce and VACASK.
- A resistor or a capacitor whose value reads the circuit (`r='1k*(1+v(a,b))'`, GF180's and IHP's) stopped VACASK: it is a behavioural source there.
- ngspice's `mulu0` on a transistor stopped Xyce: it is an error of the translation. VBIC with a thermal terminal gets VACASK's five-terminal module.
- A parameter of a model card took the capitals of a subcircuit's parameter of the same name, which VACASK does not find.
- `{"expr"}` in ngspice, which sky130's resistor cards use, was a string.
- A parameter defined in one file of a library and used in another in other letters, into Spectre and VACASK.
- Two differences no line can undo are warned of by the model's name: a diode's knee (`IKF`) in Xyce, and beside a sidewall current in VACASK; the area of a saturated bipolar in ngspice.
- A transistor of several fingers got the model card of another width: ngspice and Xyce pick a bin by the whole width, HSPICE, Spectre and sky130's setup of ngspice by that of one finger. A sky130 `nfet_01v8_lvt` of w=6 and nf=2 had 37 % too little current. Where Xyce cannot be told, it is a warning.
- The mobility part of the stress (`SA`, `SB`) and well (`SC`) effects, which ngspice's BSIM4 below 4.8 and VACASK's leave out, is warned of.
- Sizes `.option scale` reaches in one simulator only (`sa`, `sb`, `sc` of a BSIM4, a capacitor's `w` and `l`, a BSIMSOI's in Xyce) were a million times off in sky130.
- `pow()` in a resistor that reads the circuit, from ngspice, which drops the sign of its base there.
- Parameters ngspice ignores on a resistor's card (`sw_et`, `p2` in sky130) stopped VACASK: they are left out, with a warning.
- Expressions two simulators bind or compute differently: a power, a sign before it, integer division, `pwr`, `&&` beside `||`, functions of the netlist.
- A parameter is looked for where the source's simulator looks (subcircuit, caller, netlist), and a multiplier on a subcircuit's instance multiplies what it did.
- A pulse of width 0 and a sine without a frequency; a device's `ic=` in Xyce, HSPICE and Spectre; the values of a Spectre `port`; a polynomial's cross terms in Xyce.
- Xyce stops on `METHOD` beside `.ac` and `.noise`: it is not written there.
- A Verilog-A module named on an instance gets the model card VACASK, ngspice and Xyce want.
- Building a circuit of n statements in a Python script took n^2 time: 200,000 devices take 1.7 s.

## 0.4.2 (2026-11-30)

### Added

- `Circuit.place` and `Circuit.draw` take `devices=`: the caller's device knowledge as cktImg takes it (keyed by a model, a cell or, with cktImg 0.1.2, a device's own name), over the PDK's. Schemify passes each instance's class, polarity and pin roles from its cell.

## 0.4.1 (2026-11-30)

### Fixed

- cktimg: a Verilog-A instance (`device`, an `N` card) is written as it is, and loading its model (`hdl`) is left out with a note; both were refused, so a cell of OSDI devices (ASAP7's BSIM-CMG FinFETs) could not be drawn. cktImg 0.1.1 reads the `N` card.

## 0.4.0 (2026-11-29)

### Changed: may need action

- A checkout's `python/` is the package itself (`python/sprack/*` moved up); the wheel and the shipped bundle still name it `sprack/`. A checkout imports it through `tools/_src.py`, and the tests are `tests/test_sprack.py`. (8a9dddb)
- Zig 0.18.0-dev.1151 is the minimum, as Schemify and LCGF. `build.zig` names the extension `_core` for a project that builds SPRack as a dependency. (412d12c)

### Added

- `PDK.devices`: device records found in the model files (class, polarity, family, terminals and their roles, the primitive inside a wrapper, bin ranges, `fin_width` for BSIM-CMG), with manifest `devices` rules for vdd, tags, hide, class and open-ended bins. `PDK.scale`, and `PDK.sources(dialect)`: every file the libraries read, with its sha1. (311c4df)
- Running a circuit: `Circuit.job(dialect, workdir)` returns a plain `sprack.Job`, `sprack.run` runs it, `sprack.tool_version` gives the program's version line. ngspice, Xyce, VACASK (dc), Spectre and HSPICE run; HSPICE's binary `.sw0` is converted to a SPICE raw file, so `outputs["raw"]` is raw for every simulator. (311c4df, ebbcf83, cc7513f)
- `sprack.p()` takes one instance path and spells it per dialect; `vector_name()` and `sweep_name()` give the names each simulator writes, and `Circuit.vector_name` picks HSPICE's cgg template by model level. (311c4df, cc7513f)
- Spectre libraries: `library ... endlibrary` wrappers are looked through, with `+` continuation lines, unquoted expressions after `=`, and `inline subckt` recorded as `Device.inline`. (ebbcf83)
- `Circuit.draw` and `Circuit.place` call cktImg in-process with the PDK's devices, `symbols=` and `start=`; the cktimg dialect writes the title as a `*` comment. (311c4df)
- The PDK simulator's nominal temperature is written when the target's default differs. (311c4df)

### Fixed

- VACASK: the case of device references. Spectre: `x1.m1:gm` read back as a parameter. Xyce: `.print ... format=raw`. A wrapper that shares its model's name. (311c4df)

## 0.3.0 (2026-11-27)

### Changed: may need action

- A `sprack.Circuit` on a PDK that sets no `temp` or `tnom` is now an error when the target's default temperature is not the PDK simulator's. HSPICE assumes 25 °C and ngspice 27 °C, so the result used to depend on which simulator ran it. Set them with `c.options(temp=..., tnom=...)`. Plain translations still write the defaults, with a warning. (f2d3eb02)
- sky130 is read from FOSSi Foundation's `skywater-pdk-libs-sky130_fd_pr` (29b5515); Google's repository is archived. The two lines ngspice refused are corrected upstream, so their errata are gone. Their errors now cover all corners: 319 files, 312 errors to Xyce, 2 to Spectre, 18 to VACASK. (#25)
- Every name on a diode, BJT, VBIC, BSIM3, BSIM4 or PSP103 card going into VACASK is checked against the module's parameter list. VACASK refuses a card with an unknown name, so libraries that used to translate "cleanly" now report the names that would have stopped VACASK loading them. IHP: 3 errors. sky130: 18. (#33)
- Into LTspice, the instance parameters of R, C, L, D, Q and J are checked against what LTspice 26.0.2 takes. A name it refuses (which makes it refuse the whole deck) is a loss. LTspice's own names (Rser, Lser, Rpar, Cpar, RLshunt, noiseless, a diode's n) are a loss going out. (#73)
- A capacitor's `q=` into Spectre is an error; Spectre has no such parameter and drops it with a warning. (#57)
- ngspice's power operator is written as what ngspice computes, `pow(abs(x), y)`, into every other target. ngspice drops the sign of a negative base; the others keep it, and VACASK failed its operating point on the NaN. (#78)

### Added

- BSIM-CMG for ngspice and VACASK, through a module given to the translation: `--provide bsimcmg=FILE`, or `BSIMCMG_OSDI` for ASAP7. It agrees with Xyce's level 107 to 9 digits. (#27, #53)
- Xyce plugins for a PDK's Verilog-A modules (`--xyce-plugin MODULE=FILE`), written as `Y` devices. (#52)
- Errata in a PDK manifest for lines the PDK's own simulator refuses (`--errata`). (#42)
- Model families: ngspice MOS levels 4, 5, 6, 9, 55–57, 1040 and MESA (#48). A card's level found from its version or its instances' terminals (#31).
- Reader:
  - ngspice forms that ngspice 45 takes, a current as the `.tf` output, and the URC line (#43).
  - HSPICE analysis forms, element variation, port, pattern and data forms (#45, #46).
  - HSPICE statements that had no kind now get one or a reason; the optimizer reads `results=a,b` and `result=` (#47).
  - An ngspice `.control` block is read as a script (#50).
- Writer: `print all`, `.plot`, hb harmonics and maxord where the target has them (#44). A subcircuit is written once for each branch (#41). A function the target lacks is written as what the source means by it (#40).
- Python: dialect-only statements, embedded files and measures are typed (#51). Streamed translation (#67). The env JSON keeps every field (#71).
- CLI: `audit` says when a difference is silent; `-D` paths start where sprack runs (#54). On Windows, `$NAME` works in any case and there is an ARM64 tag (#55).
- Limits: inputs that are not regular files or are too large, and blocks nested over 100 deep, are refused with a reason (#37).

### Fixed

- HSPICE: a bare `ac` in a source is a magnitude of 1. It was read as the DC value and written `dc {ac}`. (#56)
- JSON: a byte that is not UTF-8 (a Latin-1 `µ` in a PDK comment) is written as its Latin-1 character. Before, the whole document was refused by `sprack write` and by Python. (#64)
- An HSPICE or Spectre EXP source with no TD2 is no longer an error into LTspice and VACASK, and it gives HSPICE's waveform in both. (#75)
- VACASK:
  - A capacitor's `ic=` and `q=` (#28).
  - A transient's start, a node pair in noise and dcxf, and gshunt (#38).
  - An S-parameter port's loss says how to rebuild it (#49).
  - `sp_bjt` has no level.
- Xyce:
  - A level 3 diode card is an error (#30).
  - Resistor and capacitor cards take only their own names (#32).
  - Reserved names in sweeps, data columns and alters (#34).
  - Noise between two nodes is a loss that says why (#68).
  - One analysis per netlist; the others are errors.
- Spectre: a Monte Carlo run from HSPICE or Xyce varies the mismatch block too (#70).
- Options that change no result are no longer errors (#39). An options statement none of whose values cross is not written.
- A library copied for one section loads in ngspice (#35). The report says what crosses: dropped blocks, foreign syntax, lines written back (#36). Names in probes and function arguments keep their spellings (#72).

### Tooling and CI

- Every pull request runs the format check, the documentation's examples and the corpus audit (#62). LTspice and CDL are audit targets (#59, #60).
- The nightly run fuzzes JSON, grammar and include-tree inputs and fails on a crash (#64). It compares every PDK device between its own simulator and Xyce and VACASK, against `tools/pdk-devices-baseline.tsv` (#61).
- Coverage: `zig build coverage` with kcov, a Python line tracer, and a floor per file (#65). Memory is bounded in the Python tests (#63).
- The `.#verify` shell's Xyce is built with plugin support (#26). Measurement decks for HSPICE and Spectre are in `tools/measure/` (#56, #57).
