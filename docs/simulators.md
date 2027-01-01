# Simulators

SPRack reads and writes eight simulators' languages. Each is one file, `grammars/<name>.spgrammar`, and any of them
translates to any other.

```console
$ sprack dialects
espice
hspice
ltspice
ngspice
pspice
spectre
vacask
xyce
```

| name | checked against | Verilog-A | digital Verilog |
|---|---|---|---|
| `ngspice` | ngspice 45 | compiled (`.osdi`) | yes, with `d_cosim` |
| `xyce` | Xyce 7.10 | as a plugin, given on the command line | no |
| `vacask` | VACASK b2c1551 | `.va` or compiled (`.osdi`) | no |
| `spectre` | Spectre 25.10 | `.va` | no |
| `hspice` | HSPICE Y-2026.03 | `.va` | no |
| `ltspice` | LTspice 26.0.2 | no | no |
| `pspice` | nine makers' files, not PSpice itself | no | no |
| `espice` | circuit-spice ad266708 (26 December 2026) | no: its models are built in | no |

Two more names can be written to, for tools that are not simulators. They have no file of their own and
`sprack dialects` does not list them:

* `cdl`, the netlist a layout-versus-schematic check compares with: connectivity only. It is a section of HSPICE's
  grammar.
* `verilog`, structural Verilog: a module for each subcircuit, ports by name. It is a section of ngspice's grammar, and
  is written, never read.

## Verilog-A and Verilog

A circuit can hold Verilog-A models, digital Verilog modules, or both. A simulator that lacks one is an error that says
so, and where a circuit has both, the error names the simulators that take the two together. Today that is ngspice.

```python
import sprack

for name, takes in sprack.HDL.items():
    print(f"{name:8} {takes['verilog-a']:9} {takes['verilog']}")

c = sprack.Circuit("mixed")
c.hdl("comparator.va")
c.verilog("U1", "clk", "q", model="counter", module="counter", pins=["clk", "q"], dirs=["in", "out"])
print(c.check("vacask").errors[-1].message)
```

```text
espice   none      none
hspice   source    none
ltspice  none      none
ngspice  compiled  modules
pspice   none      none
spectre  source    none
vacask   source    none
xyce     plugin    none
device 'verilog' cannot be written for vacask: VACASK has no digital Verilog co-simulation; its devices are Verilog-A modules compiled with OpenVAF. The netlist has Verilog-A and Verilog, which only ngspice takes together. Dialects that define it: ngspice
```

ngspice runs a digital module through its code model `d_cosim`: SPRack writes the instance and
`.model counter d_cosim simulation="counter.vvp"`, the module as Icarus Verilog compiles it
(`iverilog -o counter.vvp counter.v`).

## ESpice

`espice` is the language circuit-spice reads: ngspice's, with `.step`, `.mc`, `.fft`, `.pss`, `.hb` and what goes with
them, and without a control language. An ngspice `.control` block is followed and comes out as cards
([which](grammar-reference.md#a-script-as-cards)). `Circuit.simulate("espice")` finds the program on PATH or by
`$SPRACK_CIRCUIT_SPICE`; it is to be called circuit-spice, for it looks at its own name. Build it with every model
(`-Dmodels=all`): a default build refuses a bipolar transistor, a JFET and most MOS levels by name.

A run that ends exactly on the jump of a pulse, where its period starts again at another value, has the value before the
jump as its last point in ESpice and the value after it in ngspice.

`.pac` and `.hbac` are right from circuit-spice 35c93857 on. Before, every sideband but the carrier was 0 at the default
options, and nothing said so.

From 2d149d05 on it reads `poly` and `table`, `tce`, a condition on a call's own parameters, the current of a V, E, H, L or
B in a formula (one in the same subcircuit), and `N` lines, IHP's resistors (`r3_cmc`) and varactor (`mosvar`) among them:
an older one refuses each. The lines of ngspice that load those models, `pre_osdi`, are left out with a note. `.hb` takes
100 harmonics at most.

The temperature of a HICUM transistor (level 2) is a node on an `N` line from ad266708 on, and ngspice's `Q` with five nodes
is written so. A VBIC does not heat itself in ESpice, and its temperature node is an error.

In a formula `exp` of more than 709 is infinite. `1/(1+exp(1000*(2-v(g))))` has its answer all the same from circuit-spice
9fc660f3 on; `ln(1+exp(x))` and quotients of two such exponentials have none, and the program says that it found none, where
ngspice holds `exp` at 1e99 and gives 227.96 without a word. `max(x,0)+ln(1+exp(-abs(x)))` and `tanh(x)` are right in both.

`.pz`, `.trannoise`, `.pss`, `.hb` and what rests on them have no way to say a line's delay. Beside a T each is an error
of the translation; beside an O or a Y the program says it and gives no answer.

From a `.control` block SPRack writes two things that circuit-spice 3fbd031d does not read yet: `.alter`, for runs that are
no list of values, and the functions `abs`, `sqrt`, `log10` and `atan2` in a `.meas`, which a formula of several small
signals needs (`db(v(a)+v(b))`). It refuses each by name.

Not in the engine yet, and an error that says so: coupled lines (P), a line that leaks along its way (`g`), `ic=` on a
transistor or a diode under UIC (the program refuses it), and the levels of BSIM-SOI, HiSIM-HV and BSIM-BULK. HiSIM2 is
refused on purpose: two compilers of its file are far apart.
`python3 tests/espice.py` runs every line of the grammar in the program, and tells when one of these is there.

## PSpice

`pspice` is for the models that makers of parts write for it, to be read. Five op-amps of Texas Instruments', their TLC555, an
amplifier each of Microchip's and Analog Devices', a relay and a thermistor go through it into ESpice's language without an
error, and give in circuit-spice the numbers they gave where that program read the files itself.

What it knows that ngspice's language has not: a model before the value (`R1 a b RMOD 30k`), a card that is a kind of another
(`.model q2 ako:q1 pnp(bf=150)`), `PWRS`, `VT` (the thermal voltage), `T_ABS`, `LIMIT` whichever of its ends is the larger, `TABLE`
and `VALUE` without the `=`, one `&` and one `|`, and a switch that goes smoothly from one resistance to the other.

There is no PSpice here. What those files do not use was taken from its Reference Guide and not run, and a netlist written for
`pspice` was not read by it. `LAPLACE`, `FREQ`, `DEV=`, `LOT=` and `.MC` are not read: each such line is an error that names it.

## What each can say

`sprack caps` is the whole table. Some rows:

```console
$ sprack caps | grep -E '^( |verilog-a|modules|resistor|diode|ic |pz|hb|montecarlo)'
            espice   hspice   ltspice  ngspice  pspice   spectre  vacask   xyce     
verilog-a   none     source   none     compiled none     source   source   plugin   
modules     none     none     none     yes      none     none     none     none     
resistor    yes      yes      yes      yes      yes      yes      yes      yes      
diode       yes      yes      yes      yes      yes      inst     inst     yes      
ic          yes      yes      yes      yes      yes      yes      param    yes      
pz          yes      yes      none     yes      none     yes      none     none     
hb          yes      yes      none     none     none     yes      yes      yes      
montecarlo  yes      yes      none     none     none     yes      none     yes      
```

| mark | meaning |
|---|---|
| `yes` | it has its own statement |
| `inst` | written as an instance of its model |
| `param` | written on another statement |
| `none` | the simulator has no such thing: using it is an error that says why |

In Python, `sprack.can_write(kind, dialect)` and `sprack.why_not(kind, dialect)` answer for one kind.

## Where simulators differ

The same line can mean different things. What SPRack does about it, each measured in the simulator:

| | who differs | what is written |
|---|---|---|
| `1M` | milli in SPICE, mega in Spectre and VACASK | the same number: `1m` |
| `-2**2`, `a**b**c` | the order operators bind in | parentheses where the two differ |
| `(-2)**3` | ngspice drops the sign of the base; HSPICE cuts the exponent to an integer | what the source computes, in functions the target has |
| `v(x1.n)` | `v(x1:n)` in Xyce, `v('x1:n')` in VACASK, `i(v.x1.v1)` for a current in ngspice | the target's path |
| nominal temperature | 25 °C in HSPICE, 27 °C elsewhere | the source's, stated |
| `reltol`, `abstol`, `vntol` | each has its own defaults | the source's, where the target would be looser |
| a source with a waveform and no DC value | the waveform's start; 0 in Xyce | the start, stated |
| a source with a waveform, in `.op`, `.dc` and `.ac` | its DC value; in VACASK the waveform's start | VACASK is told to switch the waveform off for them |
| `.ic` in `.op` | held by HSPICE and Xyce, not by the others | the value where it acts, a warning where it cannot |
| a parameter a subcircuit does not define | the caller's or the netlist's, by the simulator | the value the source finds, passed down |
| `m=3` on a subcircuit | does nothing by itself in VACASK | a parameter handed to its devices |
| `.option scale` | reaches every size in HSPICE and Spectre; not `sa` in ngspice (BSIM4 from 4.6), Xyce and VACASK, not a capacitor's `w` in Xyce | the size with the factor, where the target leaves it out |
| a binned model | VACASK picks no bin | the bin, or an `@if` on `w` and `l` |
| a binned model, `nf=2` | HSPICE and Spectre pick the bin by the width of one finger; ngspice and Xyce by the whole width | `wnflag` in ngspice and HSPICE; in Xyce the bin by its name, or a warning in a subcircuit |
| a pulse of five values, `pulse(0 1 1n 1n 1n)` | it falls at once in ESpice and ngspice 47, and stays up in ngspice 45 | the width, stated |
| a power of a negative base in a B source | ngspice 45 drops its sign, ESpice and ngspice 47 keep it | what the source computes |
| several analyses in a netlist | Xyce and LTspice run one | an error on each; `Circuit.simulate` runs them one at a time |

What cannot be made the same is a warning in the report. Two simulators also ship their own versions of the device
models, so one card can give two currents: every translation that has a model card says so once.
[ISSUES.md](../ISSUES.md) lists what the simulators themselves get wrong.

## Reading the report

Every translation has a report: on standard error from the command, `.report` in Python. An entry is
`severity[code]: line N: message`, with the line of the source.

* An **error** means the output does not say all the input said. The exit status is 1, and Python raises `Unsupported`.
  The line is left in the output as a comment, `* [sprack] not written: ...`.
* A **warning** means it is written, and you should look.
* An **info** is a change that loses nothing.

| code | meaning |
|---|---|
| `untranslated` | no rule of the source's grammar understood the line |
| `unsupported` | the target has no such statement, model, function or operator |
| `loss` | one value of a statement has no place in the target |
| `invalid` | the input is wrong, or cannot run in the target (a loop of voltage sources, a floating node) |
| `synthesized` | the target needs a value the source left out; one was written |
| `caveat` | written, but the two simulators do not mean quite the same |
| `ambiguous` | the text means different things in the two dialects |
| `rename` | a name got the letter or the spelling the target needs |
| `oneway` | written in a form that does not read back as the same statement |
| `cosmetic` | something without meaning was left out |

## A simulator that is not here

Write its grammar and give the file's path wherever a name goes: `--to mine.spgrammar`, `c.netlist("mine.spgrammar")`.
[Adding a simulator](adding-a-simulator.md) builds one step by step.
