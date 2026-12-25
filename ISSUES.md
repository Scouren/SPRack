# Known issues in the simulators

Problems of a simulator, not of a translation. SPRack writes these devices as
if they worked: the line is the right one for the simulator, there is no error
and no refusal, and it gives the right result once the simulator does. Each was
run in the version named.

| simulator | device | models | what happens |
|---|---|---|---|
| Xyce 7.10 | ideal delay line, `T` | none (`Z0`, `TD`) | In `.AC` the line has no delay: both ends read the DC divider at every frequency (0.667 V at each end of a 50 ohm line into 100 ohm, where ngspice has 0.333 to 0.667 V). `.OP`, `.DC` and `.TRAN` are right |
| Xyce 7.10 | lossy line, `O` | `ltra` | The same in `.AC`, lossless and lossy cards alike. `.TRAN` is right |
| ngspice 45 | S-parameters of one port, `.sp` | none | ngspice stops with a fatal error; with two ports or more it runs |
| VACASK b2c1551 | ideal delay line | `tline_ideal` (`tline_ideal.osdi`) | The operating point is not a number (`NaN found in vector, row node 'T1:flow(br1)'`), so no analysis runs. VACASK's own `demo/delay/tline.sim` stops the same way |
| Xyce 7.10 | MOSFET with `NF` | binned (`nch.1`, `nch.2`, ...) | The card is picked by the whole width, with no option for the width of one finger, which HSPICE, Spectre and sky130 mean. A device whose sizes are numbers is given its card by name; one in a subcircuit (every sky130 transistor) is a warning. `w` of one finger and `m=2` in place of `nf=2` picks the right one |
| ngspice 45 | MOSFET | BSIM4 below 4.8 | The mobility part of the stress and well-proximity effects is computed and not used: `KU0` with `SA`, `SB`, and `KU0WE` with `SC` or `SCA`, change no current (309.22 uA with and without, where version 4.8 and Xyce go to 298.44; HSPICE and Spectre follow Xyce). sky130's cards give `KU0`. The threshold part is right |
| VACASK b2c1551 | MOSFET | BSIM4 (`spice/bsim4v8.osdi`) | The same, at every version |
| Xyce 7.10 | MOSFET | BSIM4 4.6.1 | `RGEOMOD` with `DMCG` and no `NRD`, `NRS` opens the device: no current. From version 4.7 the contact resistance is left out, 0.1 % |
| VACASK b2c1551 | MOSFET | level 3 (`spice/mos3.osdi`) | Without `NSUB` on its card it has no operating point in saturation: `Homotopy failed` for `vto=0.4 kp=1e-4` at VDS 1.2 V and VGS 1.5 V, where at 1 V it agrees with ngspice. With `NSUB` it runs |
| VACASK b2c1551 | behavioural source, `b` | none | An expression that names a parameter with a capital letter stops the run: `parameters Nx=2` with `i=v(a,b)*Nx` gives `Parameter '__p3_Nx' not found`; `nx` runs. IHP's `sg13_hv_svaricap` has one |

## Not translated yet

Said as an error by the translation, with what to do by hand:

* S-parameter ports into VACASK: a port there is a source and a resistor,
  named as a pair in the analysis.
* A PWL waveform on a port into Spectre: its values would have to be halved.
* A device's `ic=` with `uic` into Spectre: `skipdc=yes` takes no device's
  `ic=`, a warning.

## Known decks

`tests/suite.py` reads the table below, and lists a deck it covers as `known`: the simulator, a line the deck must have, and
another it must have.

```known
xyce    ^\s*[to]\w*\s+\S+\s+\S+\s+\S+\s+\S+    ^\s*\.ac\b
vacask  ^\s*t\w*\s+\S+\s+\S+\s+\S+\s+\S+       .
```
