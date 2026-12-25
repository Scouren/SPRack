# Python

Describe a circuit once, write it for any simulator, run it, and read the results under the circuit's own names. No
method below belongs to one simulator: the package builds statements, and the grammars write them.

## A circuit

```python
import sprack

c = sprack.Circuit("inverter")
c.param(vdd=1.8, wn="1u")
c.model("nch", "mos1", "n", vto=0.42, kp="200u")
c.model("pch", "mos1", "p", vto=-0.41, kp="80u")
with c.subckt("inv", "in", "out", "vdd", "vss", wp="2u") as s:
    s.M("1", "out", "in", "vss", "vss", "nch", w="wn", l="0.18u")
    s.M("2", "out", "in", "vdd", "vdd", "pch", w="wp", l="0.18u")
c.V("dd", "vdd", 0, "vdd")
c.V("in", "in", 0, 0, pulse=(0, "vdd", "1n", "50p", "50p", "2n", "4n"))
c.X("1", "in", "out", "vdd", 0, "inv", wp="3u")
c.C("load", "out", 0, "20f")
c.op()
c.tran("5p", "4n")
print(c.netlist("ngspice"))
print(c.netlist("spectre"))
```

```text
inverter
.param vdd=1.8 wn=1u
.model nch nmos level=1 vto=0.42 kp=200u
.model pch pmos level=1 vto=-0.41 kp=80u
.subckt inv in out vdd vss wp=2u
M1 out in vss vss nch w={wn} l=0.18u
M2 out in vdd vdd pch w={wp} l=0.18u
.ends inv
Vdd vdd 0 dc {vdd}
Vin in 0 dc 0 pulse(0 {vdd} 1n 50p 50p 2n 4n)
X1 in out vdd 0 inv wp=3u
Cload out 0 20f
.op
.tran 5p 4n
.end

// inverter
simulator lang=spectre
global 0
parameters vdd=1.8 wn=1u
model nch mos1 type=n vto=0.42 kp=200u
model pch mos1 type=p vto=-0.41 kp=80u
subckt inv (in out vdd vss)
parameters wp=2u
M1 (out in vss vss) nch w=wn l=0.18u
M2 (out in vdd vdd) pch w=wp l=0.18u
ends inv
Vdd (vdd 0) vsource dc=vdd
Vin (in 0) vsource dc=0 type=pulse val0=0 val1=vdd delay=1n rise=50p fall=50p width=2n period=4n
X1 (in out vdd 0) inv wp=3u
Cload (out 0) capacitor c=20f
op1 dc
tran1 tran step=5p stop=4n
```

* **Devices** are methods by their SPICE letter, `R C L K V I B E G F H D Q M J Z S W T N X`: the name without its
  letter, the terminals, then the value or the model's name, and any parameter by keyword. `c.resistor("Rload", ...)`
  is the same by kind, with the whole name.
* **Sources** take a DC value, `ac=1` or `ac=(mag, phase)`, and a waveform: `pulse=(...)`, `sin=(...)`, `exp=(...)`,
  `sffm=(...)`, `am=(...)`, `pwl=[(t, v), ...]`.
* **Models** are `c.model(name, family, polarity, **parameters)`, with a family every simulator spells its own way
  (`"bsim4"`, `"psp103"`, `"diode"`, `"bjt"`).
* **Analyses** are methods too: `op`, `dc`, `ac`, `tran`, `noise`, `tf`, `pz`, `sens`, `hb`, `pss`, `sp`, `stb` and the
  rest.
* **Everything else**: `param`, `subckt`, `options`, `temp`, `save`, `ic`, `nodeset`, `measure`, `func`, `include`,
  `lib`, `hdl`, `verilog`, `comment`. `print_`, `global_` and `lambda_=` end in an underscore because Python keeps the
  words.
* `dir(c)` lists them all, `help(c.tran)` says what one takes, and a word a statement does not have is an error that
  lists those it has.

A value is a number, text with an SI suffix (`"4.7k"`, `"20f"`), or an expression (`"2*wn"`). The suffixes are
`T G meg k m u n p f a`, in that case: `"1M"` is refused, because M is milli in SPICE and mega elsewhere.

## Running it

`c.simulate(simulator)` writes the netlist, runs the program and reads its results. Another simulator is another word:

```python
r = c.simulate("ngspice")
print(f"{r['op']['v(out)']:.3f} V")
print(f"falls through half the supply at {r['tran'].cross('v(out)', 0.9)[0] * 1e9:.2f} ns")
print(r["tran"].names)
```

```text
1.800 V
falls through half the supply at 1.05 ns
('v(vdd)', 'v(in)', 'v(out)', 'i(vin)', 'i(vdd)')
```

* `r["tran"]`, `r["dc"]`, `r["ac"]`, `r["noise"]` are plots: `.axis` (time, the swept value, frequency), `plot["v(out)"]`,
  `plot.at("v(out)", 1e-9)`, `plot.cross("v(out)", level)`. `r["op"]["v(out)"]` is a number.
* Names are the circuit's in every simulator: `v(node)`, `i(Vdd)`, `v(x1.n)` inside a subcircuit, and
  `sprack.p("x1.m1", "gm")` for a device's own parameter, where `c.save(...)` asks for it.
* `r.report` is what the translation had to say. A model that lost a parameter on the way is an error, since the result
  would not be the circuit's; `strict=False` runs it anyway.
* The programs are found on `PATH`, or by `$SPRACK_NGSPICE`, `$SPRACK_XYCE`, `$SPRACK_VACASK`, `$SPRACK_SPECTRE`,
  `$SPRACK_HSPICE`.

To run it elsewhere, `c.job(simulator, directory)` writes the netlist and returns the command and the files as plain
data. `sprack.run(job)` runs one, and `sprack.read_results(path, simulator)` reads what it wrote.

## On a PDK

```python
pdk = sprack.PDK("sky130A", root="pdks/sky130_fd_pr")
d = sprack.Circuit("inverter", pdk=pdk)
d.V("dd", "vdd", 0, pdk.vdd)
d.V("in", "in", 0, 0)
d.pmos("Mp", "out", "in", "vdd", "vdd", w="2u")
d.nmos("Mn", "out", "in", 0, 0, w="1u")
d.dc("Vin", 0, pdk.vdd, 0.01)
print(d.netlist("ngspice"))
```

```text
inverter
.options wnflag=1
.lib "…/pdks/sky130_fd_pr/models/sky130.lib.spice" tt
Vdd vdd 0 dc 1.8
Vin in 0 dc 0
XMp out in vdd vdd sky130_fd_pr__pfet_01v8 l=0.15 w=2
XMn out in 0 0 sky130_fd_pr__nfet_01v8 l=0.15 w=1
.dc Vin 0 1.8 0.01
.end
```

`c.nmos` and `c.pmos` are the plain transistors of whichever PDK it is, with `w` and `l` in metres, so the same circuit
runs on another PDK by its name alone. Every other device of a PDK is a method as well. See [PDKs](pdks.md), and
[`inverter.py`](examples/inverter.py), which runs one inverter on five PDKs in any simulator.

## When something cannot be said

`c.netlist(dialect)` raises `sprack.Unsupported` where the simulator has no form for something. `strict=False` returns
the netlist all the same, the errors in its `.report`; `c.check(dialect)` returns only the report.

```python
c.hdl("mydiode.va")
try:
    c.netlist("ltspice")
except sprack.Unsupported as e:
    for entry in e.report.errors:
        print(entry.code, "-", entry.message)
print(sprack.why_not("pz", "xyce"))
```

```text
unsupported - statement 'hdl' cannot be written for ltspice: LTspice cannot load Verilog-A. Dialects that define it: hspice, ngspice, spectre, vacask
Xyce has no pole-zero analysis. Dialects that define it: espice, hspice, ngspice, spectre
```

## Netlists you already have

```python
print(sprack.translate("t\nR1 a 0 1M\n.tran 1n 1u\n.end\n", frm="ngspice", to="spectre"))

r = sprack.read("t\nR1 a 0 1k\n.tran 1n 1u\n.end\n", "ngspice")
r.C("1", "a", 0, "1p")
print(r.netlist("hspice"))
```

```text
// t
simulator lang=spectre insensitive=yes
global 0
R1 (a 0) resistor r=1m
tran1 tran step=1n stop=1u

t
.option abstol=1p vntol=1u tnom=27
R1 a 0 1k
.tran 1n 1u
C1 a 0 1p
.end
```

`c.code(text, dialect)` adds lines in a dialect's own words to a circuit. They become statements like any others, and
are written for whatever simulator the netlist is for:

```python
k = sprack.Circuit("code blocks")
k.R("1", "in", "out", "1k")
k.code(".tran 1n 1u\n.save v(out)\n", "ngspice")
with k.subckt("buf", "a", "b") as s:
    s.code("rb (a b) resistor r=10\n", "spectre")
print(k.netlist("spectre"))
```

```text
// code blocks
simulator lang=spectre
global 0
R1 (in out) resistor r=1k
tran1 tran step=1n stop=1u
save out
subckt buf (a b)
rb (a b) resistor r=10
ends buf
```

`sprack.to_python(text, dialect)` is the other way round: the Python script that builds the netlist. From a shell,
`python -m sprack --from ngspice inv.sp > inv.py`. With [`inv.sp`](examples/inv.sp):

```python
print(sprack.to_python(open("inv.sp").read(), "ngspice"))
```

```python
import sprack

c = sprack.Circuit("inverter", dialect="ngspice")
c.param(vdd=1.8, wn="1u")
c.model("nch", "bsim4", "n", vth0=0.42)
c.model("pch", "bsim4", "p", vth0=-0.41)
with c.subckt("inv", "in", "out", "vdd", "vss", wp="2u") as s:
    s.M("1", "out", "in", "vss", "vss", "nch", w="wn", l="0.18u")
    s.M("2", "out", "in", "vdd", "vdd", "pch", w="wp", l="0.18u")
c.V("1", "vdd", 0, "vdd")
c.X("1", "in", "out", "vdd", 0, "inv", wp="3u")
c.C("1", "out", 0, "20f")
c.R("1", "out", 0, "sqrt(wn)*1e9")
c.tran("5p", "12n", uic=True)
```

## Drawing it

`c.draw()` gives the circuit to cktImg, whose Python package `cktimg` must be importable,
and returns the schematic as SVG with its report. No coordinate is given. `c.hint(...)` adds what a netlist cannot say:
which devices match, what belongs together, which way the signal goes.

```text
c.hint("match", "M1", "M2")
c.hint("flow", "inp", "->", "M1", "->", "out")
svg, report = c.draw()
```

`c.place()` returns the placement as data instead, and `start=` keeps the devices of an earlier one where they stood.
[`amplifiers.py`](examples/amplifiers.py) measures two amplifiers on any PDK and draws them from the same functions.
