![SPRack](https://raw.githubusercontent.com/Scouren/SPRack/main/docs/icon.png)

# SPRack

One circuit, any SPICE simulator. SPRack translates netlists between ngspice, Xyce, VACASK, Spectre, HSPICE, LTspice
and ESpice, in any direction, and gives Python one way to describe a circuit, run it in any of them and read the results.

    pip install sprack --find-links https://github.com/Scouren/SPRack/releases/expanded_assets/v0.10.0

That takes the wheel for Linux (x86_64), macOS (arm64) or Windows; anywhere else it builds with
[Zig](https://ziglang.org) 0.18.0-dev.1151 on the `PATH`.

```python
import sprack

c = sprack.Circuit("RC low-pass")
c.V("in", "in", 0, 0, ac=1)
c.R("1", "in", "out", "1k")
c.C("1", "out", 0, "100n")
c.ac("dec", 20, 10, "100k")
print(c.netlist("spectre"))
```

```text
// RC low-pass
simulator lang=spectre
global 0
Vin (in 0) vsource dc=0 mag=1
R1 (in out) resistor r=1k
C1 (out 0) capacitor c=100n
ac1 ac start=10 stop=100k dec=20
```

`c.simulate("ngspice")` runs it, and `c.simulate("xyce")` runs it there. The results have the circuit's names either
way: `r["ac"]["v(out)"]`.

## On a PDK

The same script on any open PDK, with nothing of the PDK or of the simulator in it:

```python
pdk = sprack.PDK("sky130A", root="pdks/sky130_fd_pr")
c = sprack.Circuit("inverter", pdk=pdk)
c.V("dd", "vdd", 0, pdk.vdd)
c.V("in", "in", 0, 0)
c.pmos("Mp", "out", "in", "vdd", "vdd", w="2u")
c.nmos("Mn", "out", "in", 0, 0, w="1u")
c.dc("Vin", 0, pdk.vdd, 0.01)
```

sky130A, IHP SG13G2, GF180MCU, ASAP7 and FreePDK45 are known by name; another needs a
[manifest of ten lines](docs/pdks.md#a-pdk-it-does-not-know). Where that inverter switches:

| PDK | ngspice | Xyce | VACASK |
|---|---|---|---|
| sky130A | 0.8676 V | 0.8676 V | 0.8676 V |
| ihp-sg13g2 | 0.6181 V | refused: its PSP103 lacks a parameter | 0.6181 V |
| gf180mcuD | 1.5263 V | 1.5263 V | 1.5263 V |
| ASAP7 | 0.3598 V | 0.3598 V | 0.3598 V |
| FreePDK45 | 0.5695 V | 0.5695 V | 0.5695 V |

[`docs/examples`](docs/examples) has that script, and one that measures two amplifiers and has cktImg draw their
schematics from the same description.

## A netlist you have

```console
$ sprack translate --from ngspice --to spectre rc.sp
// RC low-pass
simulator lang=spectre insensitive=yes
global 0
// a divider with a capacitor
V1 (in 0) vsource dc=1 mag=1
R1 (in out) resistor r=1k
C1 (out 0) capacitor c=100n // load
tran1 tran step=1u stop=1m
$ sprack translate --from ngspice --to vacask rc.sp -o rc.sim
warning[synthesized]: line 6: tran: vacask needs 'maxstep' to behave as ngspice does without it; wrote 1u
```

## What it promises

* **Nothing is dropped in silence.** What the target cannot say is an error with the reason, the exit status is 1, and
  the line is left in the output as a comment.
* **A difference between two simulators is translated, or said.** Operators that bind differently, defaults, sources
  without a DC value, names through subcircuits: [the list](docs/simulators.md#where-simulators-differ).
* **Numbers are exact.** `1.5p` is the digits and the exponent, never a float.

It is not perfect. Of the 951 netlists of a conformance suite, 669 have an answer to be held to: ngspice's own run, or
one the suite gives. Each was turned into a Python script, written for the three open simulators, run there and
compared, to 0.1 % (transients to 1 %):

| written for | same | differs, with a warning | refused, with the reason | differs in silence |
|---|---|---|---|---|
| ngspice | 581 | 0 | 29 | 0 |
| Xyce | 436 | 26 | 203 | 0 |
| VACASK | 392 | 17 | 254 | 0 |

The few missing from a row draw random numbers, or meet a fault of the simulator that [ISSUES.md](ISSUES.md) lists.
A warning does not always name the cause: a few of those netlists stop in the simulator over something the translation
does not say yet, a noise output's name ([#79](https://github.com/Scouren/SPRack/issues/79)) or a parameter the model does
not have ([#33](https://github.com/Scouren/SPRack/issues/33)).

A netlist is refused where the simulator lacks an analysis or a model it uses. Spectre and HSPICE were compared the same
way on an earlier build; LTspice was checked on netlists written for it.

## Documentation

* [Python](docs/python.md): describe, write, run, read, draw
* [PDKs](docs/pdks.md)
* [Command line](docs/cli.md)
* [Simulators](docs/simulators.md): what each can say, Verilog-A and Verilog, where they differ, the report
* [Adding a simulator](docs/adding-a-simulator.md) and the [grammar reference](docs/grammar-reference.md)

## Building it

SPRack is written in Zig (`nix develop` gives the version, or see `build.zig.zon`). Each simulator is one file in
`grammars/`, and no simulator is named in the code.

    zig build            # the command, zig-out/bin/sprack
    zig build py         # the Python package, zig-out/python/sprack
    zig build test       # the tests
    pip wheel .          # a wheel

License: MIT.
