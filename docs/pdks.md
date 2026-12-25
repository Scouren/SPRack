# PDKs

A PDK's model library is a tree of netlist files in one simulator's language. For another simulator, SPRack translates
the whole tree once into a cache and points the netlist at the copy; for the PDK's own simulator the netlist names the
PDK's files. Nothing is installed, and the PDK is never changed.

## The PDKs it knows

```python
import sprack

print(sprack.PDK.known())
```

```text
['ASAP7', 'FreePDK45', 'gf180mcuD', 'ihp-sg13g2', 'sky130A']
```

| name | written for | corners | found by |
|---|---|---|---|
| `sky130A` | ngspice | `tt ff ss sf fs ll hh hl lh` | `$PDK_ROOT` |
| `ihp-sg13g2` | ngspice | `tt ss ff sf fs` | `$PDK_ROOT` |
| `gf180mcuD` | ngspice | `tt ss ff sf fs` | `$PDK_ROOT` |
| `ASAP7` | HSPICE | `tt ff ss` | `$ASAP7_ROOT`, `$PDK_ROOT` |
| `FreePDK45` | HSPICE | `nom tt ff ss` | `$PDK_DIR`, `$FREEPDK45_ROOT`, `$PDK_ROOT` |

```python
pdk = sprack.PDK("sky130A", root="pdks/sky130_fd_pr", corner="tt")
print(pdk.vdd, pdk.lmin, len(pdk.devices))
```

```text
1.8 1.5e-07 258
```

`root=` is the PDK's directory, as installed or as its source repository; without it, the variables of the table are
tried in order.

## Its devices

Two methods are the same on every PDK: `c.nmos` and `c.pmos`, its plain transistors, with `w` and `l` in metres. Without
`l` they have the shortest gate; on a FinFET process `w` is the total width, to the nearest fin.

```python
c = sprack.Circuit("inverter", pdk=pdk)
c.V("dd", "vdd", 0, pdk.vdd)
c.V("in", "in", 0, 0)
c.pmos("Mp", "out", "in", "vdd", "vdd", w="2u")
c.nmos("Mn", "out", "in", 0, 0, w="1u")
c.dc("Vin", 0, pdk.vdd, 0.01)
print(c.netlist("ngspice"))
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

The same script on ASAP7, with nothing changed but the name:

```python
finfet = sprack.PDK("ASAP7", root="pdks/asap7")
a = sprack.Circuit("one transistor", pdk=finfet)
a.nmos("M1", "d", "g", 0, 0, w="0.2u")
print(a.netlist("hspice"))
```

```text
one transistor
.option parhier=local
.include "…/pdks/asap7/models/hspice/7nm_TT.pm"
M1 d g 0 0 nmos_rvt nfin=3 l=21n
.end
```

Every device the library defines is a method under its own name, in the PDK's own units. Its terminals and parameters
are checked against the library:

```python
c.nfet_01v8_lvt("M2", "a", "b", 0, 0, w=1, l=0.15)
for wrong in (lambda: c.nfet_01v8("M3", "a", "b", 0), lambda: c.nfet_01v8("M3", "a", "b", 0, 0, fingers=2), lambda: c.nfet_01v9):
    try:
        wrong()
    except (TypeError, AttributeError) as e:
        print(e)
```

```text
sky130_fd_pr__nfet_01v8 has 4 terminals (d, g, s, b), got 3
sky130_fd_pr__nfet_01v8 has no parameter 'fingers'; it has: l, w, nf, ad, as, pd, ps, nrd, nrs, sa, sb, sd, mult
'nfet_01v9' is neither a statement kind nor a device of sky130A. Did you mean: nfet_01v8, pfet_01v8, nfet_20v0, nfet_01v8_lvt, esd_nfet_01v8?
```

`pdk.devices` maps each name to a `Device`: its `cls` (`"nmos"`, `"res"`, ...), `terminals`, `params` with their
ranges, `vdd` and `tags` (`"lvt"`, `"thick_ox"`, ...), so a program can choose by what a device is:

```python
print(sorted(d.short for d in pdk.devices.values() if d.cls == "npn"))
```

```text
['npn_05v5_W1p00L1p00', 'npn_05v5_W1p00L2p00', 'npn_11v0_W1p00L1p00']
```

## In every simulator

The transfer curve of that inverter ([`inverter.py`](examples/inverter.py)), where the output crosses half the supply:

| PDK | ngspice 45 | Xyce 7.10 | VACASK b2c1551 |
|---|---|---|---|
| sky130A | 0.8676 V | 0.8676 V | 0.8676 V |
| ihp-sg13g2 | 0.6181 V | refused | 0.6181 V |
| gf180mcuD | 1.5263 V | 1.5263 V | 1.5263 V |
| ASAP7 | 0.3598 V | 0.3598 V | 0.3598 V |
| FreePDK45 | 0.5695 V | 0.5695 V | 0.5695 V |

* IHP's low-voltage transistors set a parameter Xyce's PSP103 does not have (`thecso`). Without it their current is
  12 % off, so `simulate` refuses; `strict=False` runs it anyway.
* ASAP7 needs a compiled BSIM-CMG for ngspice and VACASK, which have none built in: `$BSIMCMG_OSDI` names the file.
  `nix build .#bsimcmg-osdi` makes it.
* ngspice reads all of sky130 for each run, most of a minute. Xyce and VACASK take a second.

A library can hold devices a simulator has no model of. They are errors only for a circuit that uses one;
`pdk.library_errors("xyce")` lists them all.

## A PDK it does not know

By its path alone, a library works as it is: name it in the dialect it is written in.

```python
d = sprack.Circuit("one device", dialect="ngspice")
d.lib("mine/models.lib", "tt")
d.X("n", "out", "in", 0, 0, "mine_nfet")
print(d.netlist("xyce"))
```

```text
one device
.lib "…/cache/libs/models.lib-373c553ad584c387/tree/models.lib" tt
Xn out in 0 0 mine_nfet
.end
```

For checked devices and corners by name, write a manifest: a JSON file of about ten lines that says where the files are.
The devices are read from the library. For [`mine/models.lib`](examples/mine/models.lib),

```spice
* mine: a made-up PDK in one file (ngspice dialect)
.lib tt
.param vth_n=0.42 vth_p=-0.41
.lib "models.lib" devices
.endl tt

.lib ff
.param vth_n=0.38 vth_p=-0.37
.lib "models.lib" devices
.endl ff

.lib devices
.model nch nmos level=1 vto={vth_n} kp=200u
.model pch pmos level=1 vto={vth_p} kp=80u
.subckt mine_nfet d g s b w=1u l=0.18u
M1 d g s b nch w={w} l={l}
.ends mine_nfet
.subckt mine_pfet d g s b w=2u l=0.18u
M1 d g s b pch w={w} l={l}
.ends mine_pfet
.endl devices
```

it is [`mine.json`](examples/mine.json):

```json
{
  "name": "mine",
  "dialect": "ngspice",
  "layouts": [{"probe": "models.lib"}],
  "corners": {
    "tt": [["models.lib", "tt"]],
    "ff": [["models.lib", "ff"]]
  },
  "core": {"nmos": "mine_nfet", "pmos": "mine_pfet", "l": "0.18u"},
  "devices": [{"match": "^mine_[np]fet$", "vdd": 1.8}]
}
```

```python
mine = sprack.PDK("mine", root="mine", manifest="mine.json")
e = sprack.Circuit("inverter", pdk=mine)
e.V("dd", "vdd", 0, mine.vdd)
e.pmos("Xp", "out", "in", "vdd", "vdd", w="2u")
e.mine_nfet("Xn", "out", "in", 0, 0, w="1u", l="0.18u")
print(e.netlist("ngspice"))
```

```text
inverter
.lib "…/mine/models.lib" tt
Vdd vdd 0 dc 1.8
Xp out in vdd vdd mine_pfet l=0.18u w=2u
Xn out in 0 0 mine_nfet w=1u l=0.18u
.end
```

| field | |
|---|---|
| `name`, `dialect` | the PDK's name and the language of its files |
| `layouts` | the directory layouts it comes in: the first whose `probe` file exists is used. `vars` name paths for the other fields, `{lib}` |
| `corners` | for each corner, its `[file, section]` pairs; the section is `null` for a whole file |
| `default_corner` | the first, without it |
| `core` | the plain transistors `c.nmos` and `c.pmos` are, and their shortest gate `l` |
| `scale` | the unit of lengths and widths where it is not the metre: `"1u"` for sky130 |
| `devices` | rules by name: `{"match": regex, "vdd": 1.8, "tags": ["lvt"]}` |
| `prefix` | what every device's name starts with, and a method may leave out |
| `env`, `aliases` | variables tried for the root, other names of the PDK |
| `define` | values of `$NAME` in the library's own include lines |
| `load` | compiled Verilog-A modules a netlist loads first |
| `provide`, `plugins` | a compiled module in the place of a model a simulator lacks, and a simulator's plugins, by dialect |
| `errata` | lines of the PDK's files and what to read instead: one its own simulator refuses, or an option its setup file sets |

A file in `python/pdks/` is known by its name; the five there are examples.

### How far the simulators agree

`tests/pdks.py` puts every device of a PDK that stands by itself at one bias, in
ngspice with the PDK's own files and in the others with the translated ones. To
0.1 %:

| | Xyce: same | differs, said | refused | VACASK: same | differs, said | refused |
|---|---|---|---|---|---|---|
| sky130A | 145 | 15 | 15 | 170 | 1 | 4 |
| GF180MCU | 30 | 0 | 44 | 73 | 1 | 0 |
| IHP SG13G2 | 13 | 6 | 23 | 36 | 4 | 0 |
| ASAP7 | 8 | 0 | 0 | 8 | 0 | 0 |
| FreePDK45 | 8 | 0 | 0 | 8 | 0 | 0 |

"Said" is a warning of the translation, or a fault in [ISSUES.md](../ISSUES.md);
it includes the devices that then do not run. What Xyce refuses are diodes (it
has not ngspice's level 3), bipolars, resistors and capacitors whose cards give
parameters it lacks, and IHP's low-voltage transistors (`THECSO` of PSP 103.6).

### Transistors of several fingers

A binned library picks a model card by a width: the whole one, or that of one
finger. sky130's own setup of ngspice says one finger, and so does its manifest
here: a netlist states `.options wnflag=1`. GF180MCU says nothing, and is read as
ngspice reads it by itself, by the whole width. In Xyce, which has the whole width
alone, a sky130 transistor with `nf=2` is a warning: give it the width of one
finger, and `m=2`.

## From the shell

`sprack project` writes the translated tree where you say:

```console
$ sprack project --from ngspice --to spectre --lib --section tt --out mine-spectre mine/models.lib
mine/models.lib: info[cosmetic]: section 'ff' not followed: it is not among the sections asked for, so the files it includes are not translated
mine/models.lib:13: warning[caveat]: model 'nch' (mos1) and 1 more model cards: ngspice and spectre ship different implementations and versions of these models; parameters were copied as written, check them against spectre
1 file, 0 errors, 1 warning
```

## The cache

`~/.cache/sprack`, or `$SPRACK_CACHE`, or `cache_dir=`, is the only place SPRack writes to that you did not name. An
entry is used while every file it was made from is unchanged, and may be deleted at any time.
