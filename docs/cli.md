# Command line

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
```

translates one netlist: the result on standard output or in the file `-o` names, the report on standard error. The
netlist is read from standard input where no file is given. [`rc.sp`](examples/rc.sp) is

```spice
RC low-pass
* a divider with a capacitor
V1 in 0 DC 1 AC 1
R1 in out 1k
C1 out 0 100n $ load
.tran 1u 1m
.end
```

A dialect is a name of `sprack dialects`, `cdl` or `verilog`, or the path of a [grammar file](adding-a-simulator.md).

| exit status | |
|---|---|
| 0 | the output says all the input said; there may be warnings |
| 1 | something has no form in the target: an error says what, and the line is left as a comment |
| 2 | nothing was translated: a wrong option, a file that cannot be read, a mistake in a grammar |

```console
$ sprack translate --from ngspice --to cdl rc.sp
* RC low-pass
* a divider with a capacitor
V1 in 0 dc 1
R1 in out 1k
C1 out 0 100n $ load
* [sprack] not written: analysis 'tran' has no cdl form
.end
warning[caveat]: line 3: vsource.name: CDL describes connectivity for LVS: the source is kept with its DC value only, and an LVS deck usually leaves sources out
info[loss]: line 3: vsource.acmag = 1 is not written: CDL describes connectivity, and only a source's DC value is kept
error[unsupported]: line 6: analysis 'tran' cannot be written for cdl: CDL is a netlist, not a simulation deck; it has no analyses. Dialects that define it: espice, hspice, ltspice, ngspice, pspice, spectre, vacask, xyce
$ echo $?
1
```

[Reading the report](simulators.md#reading-the-report) explains the entries.

## A tree of files

`sprack project` translates files and all they include into a copy of the tree. This is how a model library is
translated:

```console
$ sprack project --from ngspice --to spectre --section tt -D PDK=tree/pdk --out out-spectre tree/top.sp
tree/pdk/corners.lib: info[cosmetic]: section 'ff' not followed: it is not among the sections asked for, so the files it includes are not translated
3 files, 0 errors, 0 warnings
$ cat out-spectre/top.sp
// top
simulator lang=spectre insensitive=yes
global 0
include "inc/sub.sp"
include "pdk/corners.lib" section=tt
X1 (a 0) rdiv
op1 dc
```

| option | |
|---|---|
| `--out DIR` | where the copy goes |
| `--lib` | the files named are libraries, with no title line |
| `--section NAME` | follow only this library section, a corner; repeatable |
| `-D NAME=VALUE` | the value of `$NAME` in include paths, the environment's without it |
| `--provide NAME=FILE` | a compiled Verilog-A module, for a target that takes one only so |
| `--errata FILE` | lines the library's own simulator refuses, and what to read instead (JSON) |
| `-j N` | files at a time; the result is the same for any number |

An include that cannot be opened is an error.

## Checking a translation

`sprack audit` translates, reads the result back, and compares the two circuits. Status 1 means they differ and the
report does not say why, which is a bug in a grammar or in SPRack:

```console
$ sprack audit --from ngspice --to spectre rc.sp
rc.sp	4	0	1	0	0	0	0	0	0	0	0	0	0	0	0	
```

The columns are tab-separated: the file, the statements read, the lines no rule understood, `1` where the circuits are
the same, the errors, the entries of each report code, the lines of the output not understood, and the first words of
the lines not understood.

## The rest

| | |
|---|---|
| `sprack read --from D file` | the netlist as JSON, one object a statement |
| `sprack write --to D file.json` | a netlist of that JSON |
| `sprack catalog --from D file...` | every subcircuit and model the files define, as JSON |
| `sprack dialects` | the eight simulators |
| `sprack caps` | which statements each can say, and whether it takes Verilog-A and Verilog |
| `sprack info` | the statements, their slots and how each simulator is run, as JSON |
