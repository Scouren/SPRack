//! Whole cases: a netlist, and all that its translation gives. Those of `whole` pin the
//! report too. Those of `edges` were run in ngspice, Xyce and VACASK, and gave the same
//! node voltages in all three; so did each expression of `expressions`.

const std = @import("std");
const sprack = @import("sprack");
const testing = std.testing;
const Arena = std.heap.ArenaAllocator;
const anyInput = @import("helpers.zig").anyInput;

const Case = struct {
    about: []const u8,
    from: []const u8,
    to: []const u8,
    in: []const u8,
    out: []const u8,
    said: ?[]const u8 = null,
};

const whole = [_]Case{
    .{
        .about = "a sin without its frequency into xyce",
        .from = "ngspice",
        .to = "xyce",
        .in =
        \\t
        \\V1 a 0 SIN(0 1)
        \\.tran 10n 1u
        \\.end
        \\
        ,
        .out =
        \\t
        \\.options timeint reltol=1m
        \\.options nonlin reltol=1m
        \\.options nonlin-tran reltol=1m
        \\V1 a 0 sin(0 1 1meg)
        \\.tran 10n 1u
        \\.end
        \\
        ,
        .said =
        \\warning[synthesized]: line 2: vsource.freq is not given: ngspice means 1 / tran.stop by that, and xyce needs it said; wrote 1meg
        \\info[oneway]: options: xyce holds reltol looser than ngspice does by itself, which is stated
        \\warning[caveat]: line 3: tran.step: the first .TRAN number only sets the initial step in Xyce
        \\
        ,
    },
    .{
        .about = "capacitor charge into vacask",
        .from = "ngspice",
        .to = "vacask",
        .in =
        \\t
        \\C3 a 0 q='1p*v(a)' m=2
        \\C4 b 0 q='1p*v(b)' m={2*k}
        \\C5 b 0 1p cmod q='2p*v(b)' ic=1 tc1=1
        \\.model cmod c
        \\.tran 1n 5n
        \\.end
        \\
        ,
        .out =
        \\t
        \\ground 0
        \\load "spice/capacitor.osdi"
        \\model capacitor sp_capacitor
        \\c3 (a 0) i=2*ddt(1p*v(a))
        \\c4 (b 0) i=(2*k)*ddt(1p*v(b))
        \\c5 (b 0) i=ddt(2p*v(b))
        \\model cmod sp_capacitor
        \\control
        \\analysis tran1 tran step=1n stop=5n maxstep=1n
        \\endc
        \\
        ,
        .said =
        \\error[invalid]: line 2: node 'a' has no DC path to ground: only C3 reaches it, which conducts no DC there; VACASK's operating point fails on it, where ngspice gets through with its transient operating point; a large resistor to ground gives one
        \\error[invalid]: line 3: node 'b' has no DC path to ground: only C4, C5 reach it, which conduct no DC there; VACASK's operating point fails on it, where ngspice gets through with its transient operating point; a large resistor to ground gives one
        \\info[oneway]: line 2: capacitor 'C3': vacask's capacitor takes no charge (q=); it is written as a behavioural source whose current is 2*ddt(1e-12*v(a)), which reads back as that source
        \\info[rename]: line 2: renamed 'C3' to 'c3': vacask finds it only in lower case
        \\info[oneway]: line 3: capacitor 'C4': vacask's capacitor takes no charge (q=); it is written as a behavioural source whose current is (2*k)*ddt(1e-12*v(b)), which reads back as that source
        \\info[rename]: line 3: renamed 'C4' to 'c4': vacask finds it only in lower case
        \\error[loss]: line 4: capacitor 'C5': 'c=1p' has no place on the behavioural source a capacitor given by its charge is written as for vacask
        \\error[loss]: line 4: capacitor 'C5': the model 'cmod' has no place on the behavioural source a capacitor given by its charge is written as for vacask
        \\error[loss]: line 4: capacitor 'C5': 'ic=1' has no place on the behavioural source a capacitor given by its charge is written as for vacask
        \\error[loss]: line 4: capacitor 'C5': 'tc1=1' has no place on the behavioural source a capacitor given by its charge is written as for vacask
        \\info[oneway]: line 4: capacitor 'C5': vacask's capacitor takes no charge (q=); it is written as a behavioural source whose current is ddt(2e-12*v(b)), which reads back as that source
        \\info[rename]: line 4: renamed 'C5' to 'c5': vacask finds it only in lower case
        \\warning[synthesized]: line 6: tran: vacask needs 'maxstep' to behave as ngspice does without it; wrote 1n
        \\
        ,
    },
    .{
        .about = "capacitor initial voltage into vacask",
        .from = "ngspice",
        .to = "vacask",
        .in =
        \\t
        \\C1 a 0 1p ic=0.5
        \\C2 a b 1p ic=0.5 tc1=1m
        \\.ic v(a)=1
        \\.subckt s x y
        \\Cs x y 1p ic=0.1
        \\.ends
        \\X1 a b s
        \\.tran 1n 50n uic
        \\.end
        \\
        ,
        .out =
        \\t
        \\ground 0
        \\load "spice/capacitor.osdi"
        \\model capacitor sp_capacitor
        \\model vsource vsource
        \\C1 (a C1__ic) capacitor c=1p
        \\VC1__ic (C1__ic 0) vsource dc=0.5
        \\C2 (a C2__ic) capacitor c=1p tc1=1m
        \\VC2__ic (C2__ic b) vsource dc=0.5
        \\subckt s (x y)
        \\Cs (x Cs__ic) capacitor c=1p
        \\VCs__ic (Cs__ic y) vsource dc=0.1
        \\ends s
        \\X1 (a b) s
        \\control
        \\analysis tran1 tran step=1n stop=50n maxstep=1n icmode="uic" ic={"a",1}
        \\endc
        \\
        ,
        .said =
        \\error[invalid]: line 2: capacitor 'C1': ic=0.5, and an .ic sets node a too; ngspice takes the capacitor's, and the source in series that says it for vacask adds the two
        \\info[oneway]: line 2: capacitor 'C1': vacask's capacitor takes no initial voltage (ic=0.5); it is written to node C1__ic, with a DC source of 0.5 from there to 0, which reads back as the two
        \\error[invalid]: line 3: capacitor 'C2': ic=0.5, and an .ic sets node a too; ngspice takes the capacitor's, and the source in series that says it for vacask adds the two
        \\info[oneway]: line 3: capacitor 'C2': vacask's capacitor takes no initial voltage (ic=0.5); it is written to node C2__ic, with a DC source of 0.5 from there to b, which reads back as the two
        \\info[oneway]: line 6: capacitor 'Cs': vacask's capacitor takes no initial voltage (ic=0.1); it is written to node Cs__ic, with a DC source of 0.1 from there to y, which reads back as the two
        \\warning[synthesized]: line 9: tran: vacask needs 'maxstep' to behave as ngspice does without it; wrote 1n
        \\warning[caveat]: line 9: tran.skip_dc: icmode="uic" starts every node without an ic at 0, so the first time point differs from SPICE's UIC
        \\
        ,
    },
    .{
        .about = "control commands with nothing to say",
        .from = "ngspice",
        .to = "xyce",
        .in =
        \\t
        \\R1 a 0 1k
        \\.control
        \\op
        \\run
        \\print v(a)
        \\quit
        \\.endc
        \\.end
        \\
        ,
        .out =
        \\t
        \\R1 a 0 1k
        \\.op
        \\* [sprack] not written: print v(a)
        \\.end
        \\
        ,
        .said =
        \\info[oneway]: line 3: script: xyce has no control script; the ngspice script's analyses and outputs are written as the netlist's own, in order
        \\info[loss]: line 5: simctl: 'run' is not written: a netlist for xyce runs its analyses without it
        \\error[unsupported]: line 6: simctl: 'print v(a)' is a command of ngspice's control language and cannot be written for xyce: Xyce has no control language besides its dot commands
        \\info[loss]: line 7: simctl: 'quit' is not written: a netlist for xyce runs its analyses without it
        \\
        ,
    },
    .{
        .about = "hspice has atan2 hypot fmod and asinh",
        .from = "spectre",
        .to = "hspice",
        .in =
        \\// t
        \\simulator lang=spectre
        \\parameters p=atan2(1,2)+hypot(3,4)+fmod(7,2)+asinh(1)
        \\
        ,
        .out =
        \\t
        \\.option tnom=27
        \\.param p='atan2(1,2)+hypot(3,4)+fmod(7,2)+asinh(1)'
        \\.end
        \\
        ,
        .said =
        \\warning[caveat]: options: spectre assumes other defaults for tnom than hspice does; they are written out
        \\
        ,
    },
    .{
        .about = "ngspice reads the noise summary interval hspice ngspice hspice",
        .from = "ngspice",
        .to = "hspice",
        .in =
        \\t
        \\vin in 0 ac 1
        \\r1 in out 1k
        \\.noise v(out) vin dec 10 1 1meg 5
        \\.end
        \\
        ,
        .out =
        \\t
        \\.option abstol=1p vntol=1u tnom=27
        \\vin in 0 ac 1
        \\r1 in out 1k
        \\.ac dec 10 1 1meg
        \\.noise v(out) vin 5
        \\.end
        \\
        ,
        .said =
        \\warning[caveat]: options: ngspice assumes other defaults for tnom than hspice does; they are written out
        \\info[oneway]: options: hspice holds abstol, vntol looser than ngspice does by itself, which is stated
        \\warning[caveat]: line 4: noise.src: HSPICE runs noise as part of an AC analysis, so the AC analysis itself is run as well
        \\
        ,
    },
    .{
        .about = "ngspice reads the noise summary interval hspice hspice spectre",
        .from = "hspice",
        .to = "spectre",
        .in =
        \\t
        \\vin in 0 ac 1
        \\r1 in out 1k
        \\.ac dec 10 1k 1meg
        \\.noise v(out) vin
        \\.end
        \\
        ,
        .out =
        \\// t
        \\simulator lang=spectre insensitive=yes
        \\global 0
        \\sprackOptions1 options temp=25 tnom=25
        \\vin (in 0) vsource mag=1
        \\r1 (in out) resistor r=1k
        \\noise1 (out 0) noise iprobe=vin start=1k stop=1M dec=10
        \\
        ,
        .said =
        \\warning[caveat]: options: hspice assumes other defaults for temp, tnom than spectre does; they are written out
        \\
        ,
    },
    .{
        .about = "nint crossing hspice is a caveat",
        .from = "ngspice",
        .to = "hspice",
        .in =
        \\t
        \\.param x=2.5
        \\.param p={nint(x)}
        \\.end
        \\
        ,
        .out =
        \\t
        \\.option tnom=27
        \\.param x=2.5
        \\.param p='nint(x)'
        \\.end
        \\
        ,
        .said =
        \\warning[caveat]: options: ngspice assumes other defaults for tnom than hspice does; they are written out
        \\warning[caveat]: line 3: expression 'nint(x)': nint in hspice: halves round away from zero (nint(2.5) is 3), not to even
        \\
        ,
    },
    .{
        .about = "vacask sffm defaults abstime chgtol the save ngspice vacask",
        .from = "ngspice",
        .to = "vacask",
        .in =
        \\t
        \\V1 a 0 sffm(0 1)
        \\.end
        \\
        ,
        .out =
        \\t
        \\ground 0
        \\model vsource vsource
        \\V1 (a 0) vsource type="fm" sinedc=0 ampl=1
        \\
        ,
        .said =
        \\error[invalid]: line 2: vsource.freq is not given: VACASK's default carrier frequency is 1k; SPICE's is 1/TSTOP
        \\error[invalid]: line 2: vsource.mdi is not given: VACASK's default modulation index is 0.5; SPICE's is 0
        \\error[invalid]: line 2: vsource.fsig is not given: VACASK's default modulating frequency is 1k; SPICE's is 1/TSTOP
        \\
        ,
    },
    .{
        .about = "vacask sffm defaults abstime chgtol the save ngspice vacask",
        .from = "ngspice",
        .to = "vacask",
        .in =
        \\t
        \\V1 in 0 1
        \\B1 b 0 V={v(in)*time}
        \\.end
        \\
        ,
        .out =
        \\t
        \\ground 0
        \\model vsource vsource
        \\V1 (in 0) vsource dc=1
        \\b1 (b 0) v=v(in)*$abstime
        \\
        ,
        .said =
        \\info[rename]: line 3: renamed 'B1' to 'b1': vacask finds it only in lower case
        \\
        ,
    },
    .{
        .about = "vacask sffm defaults abstime chgtol the save ngspice vacask",
        .from = "ngspice",
        .to = "vacask",
        .in =
        \\t
        \\R1 a 0 1k
        \\.options chgtol=1e-14
        \\.op
        \\.end
        \\
        ,
        .out =
        \\t
        \\ground 0
        \\load "spice/resistor.osdi"
        \\model resistor sp_resistor
        \\R1 (a 0) resistor r=1k
        \\control
        \\options chgtol=1e-14
        \\analysis op1 op
        \\endc
        \\
        ,
        .said = "",
    },
    .{
        .about = "vacask sffm defaults abstime chgtol the save ngspice vacask",
        .from = "ngspice",
        .to = "vacask",
        .in =
        \\t
        \\V1 in 0 AC 1
        \\R1 in 0 1k
        \\.ac dec 4 10 10k
        \\.save v(in)
        \\.end
        \\
        ,
        .out =
        \\t
        \\ground 0
        \\load "spice/resistor.osdi"
        \\model resistor sp_resistor
        \\model vsource vsource
        \\V1 (in 0) vsource mag=1
        \\R1 (in 0) resistor r=1k
        \\control
        \\save v(in)
        \\analysis ac1 ac from=10 to=10k mode="dec" points=4
        \\endc
        \\
        ,
        .said =
        \\warning[caveat]: line 5: save.signals: in VACASK's ac, noise, acxf and dcinc analyses v() saves the operating point; the small-signal value is dv() (docs/cmd-analysis-ac.md)
        \\warning[caveat]: line 4: ac.points: VACASK counts points per decade with no rounding tolerance and spaces a span that is not a whole number of steps evenly up to the stop, not on SPICE's per-decade grid
        \\
        ,
    },
    .{
        .about = "xyce level 57 is bsimsoi no pss xyce ngspice",
        .from = "xyce",
        .to = "ngspice",
        .in =
        \\t
        \\.model ms nmos level=57
        \\.end
        \\
        ,
        .out =
        \\t
        \\.model ms nmos level=10
        \\.end
        \\
        ,
        .said =
        \\warning[caveat]: line 2: model 'ms' (bsimsoi): xyce and ngspice ship different implementations and versions of this model; parameters were copied as written, check them against ngspice
        \\
        ,
    },
    .{
        .about = "xyce level 57 is bsimsoi no pss spectre xyce",
        .from = "spectre",
        .to = "xyce",
        .in =
        \\// t
        \\simulator lang=spectre
        \\V1 (in 0) vsource type=sine ampl=1 freq=1M
        \\pss1 pss fund=1M harms=10 tstab=1u
        \\
        ,
        .out =
        \\t
        \\V1 in 0 sin(0 1 1meg)
        \\* [sprack] not written: analysis 'pss' has no xyce form
        \\.end
        \\
        ,
        .said =
        \\warning[synthesized]: line 3: vsource: xyce needs 'sinedc' but the source gave none; wrote 0
        \\error[unsupported]: line 4: analysis 'pss' cannot be written for xyce: Xyce has no periodic steady-state (shooting) analysis; its periodic analyses are .HB and .MPDE. Dialects that define it: espice, hspice, spectre, vacask
        \\
        ,
    },
    .{
        .about = "xyce level 57 is bsimsoi no pss spectre xyce",
        .from = "spectre",
        .to = "xyce",
        .in =
        \\// t
        \\simulator lang=spectre
        \\parameters p=fmod(7,2)+db(10)
        \\
        ,
        .out =
        \\t
        \\.param p={fmod(7,2)+db(10)}
        \\.end
        \\
        ,
        .said = "",
    },
};

const edges = [_]Case{
    .{
        .about = "a multiplier through two levels of subcircuits, on every kind of device",
        .from = "ngspice",
        .to = "xyce",
        .in =
        \\multipliers
        \\.model dm d is=1e-14 rs=1
        \\.subckt leaf a b
        \\R1 a m 1k
        \\D1 m b dm area=2
        \\G1 a b a b 1u
        \\B1 a b I={v(a,b)*2u}
        \\I1 a b 1u
        \\.ends
        \\.subckt wrap a b k=2
        \\X1 a c leaf
        \\X2 c b leaf
        \\V9 c d 0
        \\F1 c b V9 2
        \\R5 d b {k*5k}
        \\E1 e 0 a b 2
        \\R6 e b 1k
        \\.ends
        \\V1 in 0 5
        \\X1 in o1 wrap m=3
        \\X2 o1 o2 wrap k=3
        \\X3 o2 0 leaf m=2
        \\.op
        \\.end
        \\
        ,
        .out =
        \\multipliers
        \\.model dm d is=1e-14 rs=1
        \\.subckt leaf a b params: m=1
        \\R1 a m 1k m={m}
        \\D1 m b dm area=2 m={m}
        \\G1 a b a b {(1u)*m}
        \\B1 a b i={(v(a,b)*2u)*m}
        \\I1 a b dc {(1u) * (m)}
        \\.ends leaf
        \\.subckt wrap a b params: k=2 m=1
        \\X1 a c leaf params: m={m}
        \\X2 c b leaf params: m={m}
        \\V9 c d dc 0
        \\F1 c b V9 {(2)*m}
        \\R5 d b {k*5k} m={m}
        \\E1 e 0 a b 2
        \\R6 e b 1k m={m}
        \\.ends wrap
        \\V1 in 0 dc 5
        \\X1 in o1 wrap params: m=3
        \\X2 o1 o2 wrap params: k=3
        \\X3 o2 0 leaf params: m=2
        \\.op
        \\.end
        \\
        ,
    },
    .{
        .about = "a multiplier through two levels of subcircuits, on every kind of device",
        .from = "ngspice",
        .to = "vacask",
        .in =
        \\multipliers
        \\.model dm d is=1e-14 rs=1
        \\.subckt leaf a b
        \\R1 a m 1k
        \\D1 m b dm area=2
        \\G1 a b a b 1u
        \\B1 a b I={v(a,b)*2u}
        \\I1 a b 1u
        \\.ends
        \\.subckt wrap a b k=2
        \\X1 a c leaf
        \\X2 c b leaf
        \\V9 c d 0
        \\F1 c b V9 2
        \\R5 d b {k*5k}
        \\E1 e 0 a b 2
        \\R6 e b 1k
        \\.ends
        \\V1 in 0 5
        \\X1 in o1 wrap m=3
        \\X2 o1 o2 wrap k=3
        \\X3 o2 0 leaf m=2
        \\.op
        \\.end
        \\
        ,
        .out =
        \\multipliers
        \\ground 0
        \\load "spice/resistor.osdi"
        \\model resistor sp_resistor
        \\load "spice/diode.osdi"
        \\model vsource vsource
        \\model isource isource
        \\model vcvs vcvs
        \\model vccs vccs
        \\model cccs cccs
        \\model dm sp_diode (is=1e-14 rs=1)
        \\subckt leaf (a b)
        \\parameters m=1
        \\R1 (a m) resistor r=1k $mfactor=m
        \\D1 (m b) dm area=2 $mfactor=m
        \\G1 (a b a b) vccs gain=(1u)*m
        \\b1 (a b) i=(v(a,b)*2u)*m
        \\I1 (a b) isource dc=1u $mfactor=m
        \\ends leaf
        \\subckt wrap (a b)
        \\parameters k=2 m=1
        \\X1 (a c) leaf m=m
        \\X2 (c b) leaf m=m
        \\V9 (c d) vsource dc=0
        \\F1 (c b) cccs ctlinst="V9" gain=(2)*m
        \\R5 (d b) resistor r=k*5k $mfactor=m
        \\E1 (e 0 a b) vcvs gain=2
        \\R6 (e b) resistor r=1k $mfactor=m
        \\ends wrap
        \\V1 (in 0) vsource dc=5
        \\X1 (in o1) wrap m=3
        \\X2 (o1 o2) wrap k=3
        \\X3 (o2 0) leaf m=2
        \\control
        \\analysis op1 op
        \\endc
        \\
        ,
    },
    .{
        .about = "a multiplier over current sources, which one simulator has none for",
        .from = "ngspice",
        .to = "xyce",
        .in =
        \\a multiplier over current sources
        \\.subckt s a b
        \\I1 a b 10u
        \\R1 a b 6k
        \\X1 a b t m=2
        \\.ends
        \\.subckt t a b
        \\I2 a b dc 5u pulse(5u 9u 1n 1n 1n 5n 20n)
        \\.ends
        \\V1 in 0 10
        \\X1 in o s m=3
        \\RL o 0 1k
        \\I3 0 o 1u m=4
        \\.tran 0.1n 20n
        \\.end
        \\
        ,
        .out =
        \\a multiplier over current sources
        \\.options timeint reltol=1m
        \\.options nonlin reltol=1m
        \\.options nonlin-tran reltol=1m
        \\.subckt s a b params: m=1
        \\I1 a b dc {(10u) * (m)}
        \\R1 a b 6k m={m}
        \\X1 a b t params: m={(2)*m}
        \\.ends s
        \\.subckt t a b params: m=1
        \\I2 a b dc {(5u) * (m)} pulse({(5u) * (m)} {(9u) * (m)} 1n 1n 1n 5n 20n)
        \\.ends t
        \\V1 in 0 dc 10
        \\X1 in o s params: m=3
        \\RL o 0 1k
        \\I3 0 o dc 4u
        \\.tran 0.1n 20n
        \\.end
        \\
        ,
    },
    .{
        .about = "a multiplier over current sources, which one simulator has none for",
        .from = "ngspice",
        .to = "vacask",
        .in =
        \\a multiplier over current sources
        \\.subckt s a b
        \\I1 a b 10u
        \\R1 a b 6k
        \\X1 a b t m=2
        \\.ends
        \\.subckt t a b
        \\I2 a b dc 5u pulse(5u 9u 1n 1n 1n 5n 20n)
        \\.ends
        \\V1 in 0 10
        \\X1 in o s m=3
        \\RL o 0 1k
        \\I3 0 o 1u m=4
        \\.tran 0.1n 20n
        \\.end
        \\
        ,
        .out =
        \\a multiplier over current sources
        \\ground 0
        \\load "spice/resistor.osdi"
        \\model resistor sp_resistor
        \\model vsource vsource
        \\model isource isource
        \\subckt s (a b)
        \\parameters m=1
        \\I1 (a b) isource dc=10u $mfactor=m
        \\R1 (a b) resistor r=6k $mfactor=m
        \\X1 (a b) t m=(2)*m
        \\ends s
        \\subckt t (a b)
        \\parameters m=1
        \\I2 (a b) isource dc=5u type="pulse" val0=5u val1=9u delay=1n rise=1n fall=1n width=5n period=20n \
        \\    $mfactor=m
        \\ends t
        \\V1 (in 0) vsource dc=10
        \\X1 (in o) s m=3
        \\RL (o 0) resistor r=1k
        \\I3 (0 o) isource dc=1u $mfactor=4
        \\control
        \\analysis tran1 tran step=0.1n stop=20n maxstep=0.1n
        \\endc
        \\
        ,
    },
    .{
        .about = "polynomials of two and three inputs, and a table",
        .from = "ngspice",
        .to = "xyce",
        .in =
        \\polynomials and tables
        \\Va a 0 2
        \\Vb b 0 -3
        \\Vc c 0 5
        \\Ra a 0 1k
        \\Rb b 0 1k
        \\Rc c sc 1k
        \\Vs sc 0 0
        \\E1 n1 0 poly(2) a 0 b 0 1 2 3 4 5 6 7 8 9 10
        \\R1 n1 0 1k
        \\E2 n2 0 poly(3) a 0 b 0 c 0 1 2 3 4 5 6 7 8 9 10
        \\R2 n2 0 1k
        \\G1 0 n3 poly(2) a b c 0 0 1m -2m 0 3m
        \\R3 n3 0 1k
        \\F1 0 n4 poly(2) Vs Vs 0 1 2 3
        \\R4 n4 0 1k
        \\H1 n5 0 poly(1) Vs 0 100 2k
        \\R5 n5 0 1k
        \\E3 n6 0 table {v(a)*v(b)} = (-10,1) (0,2) (1,3)
        \\R6 n6 0 1k
        \\E4 n7 0 table {v(c)} = (0,0) (1,2) (2,3)
        \\R7 n7 0 1k
        \\G2 0 n8 table {v(a)} = (0,0) (4,2m)
        \\R8 n8 0 1k
        \\B1 n9 0 V=pwl(v(a),0,1,1,3)
        \\R9 n9 0 1k
        \\B2 n10 0 V=pwl(v(b)/2, -2,1, -1,3, 2,0)*2
        \\R10 n10 0 1k
        \\.op
        \\.end
        \\
        ,
        .out =
        \\polynomials and tables
        \\Va a 0 dc 2
        \\Vb b 0 dc -3
        \\Vc c 0 dc 5
        \\Ra a 0 1k
        \\Rb b 0 1k
        \\Rc c sc 1k
        \\Vs sc 0 dc 0
        \\E1 n1 0 poly(2) a 0 b 0 1 2 3 4 5 0 6 7 8 0 9 0 0 0 10
        \\R1 n1 0 1k
        \\E2 n2 0 poly(3) a 0 b 0 c 0 1 2 3 4 5 6 7 0 8 9 0 0 10
        \\R2 n2 0 1k
        \\G1 0 n3 poly(2) a b c 0 0 1m -2m 0 3m
        \\R3 n3 0 1k
        \\F1 0 n4 poly(2) Vs Vs 0 1 2 3
        \\R4 n4 0 1k
        \\H1 n5 0 poly(1) Vs 0 100 2k
        \\R5 n5 0 1k
        \\E3 n6 0 table {v(a)*v(b)} =(-10,1)(0,2)(1,3)
        \\R6 n6 0 1k
        \\E4 n7 0 table {v(c)} =(0,0)(1,2)(2,3)
        \\R7 n7 0 1k
        \\G2 0 n8 table {v(a)} =(0,0)(4,2m)
        \\R8 n8 0 1k
        \\B1 n9 0 v={1+(v(a)-0)*((3-1)/(1-0))}
        \\R9 n9 0 1k
        \\B2 n10 0
        \\+ v={(v(b)/2<(-1) ? 1+(v(b)/2-(-2))*((3-1)/((-1)-(-2))) : 3+(v(b)/2-(-1))*((0-3)/(2-(-1))))*2}
        \\R10 n10 0 1k
        \\.op
        \\.end
        \\
        ,
    },
    .{
        .about = "polynomials of two and three inputs, and a table",
        .from = "ngspice",
        .to = "vacask",
        .in =
        \\polynomials and tables
        \\Va a 0 2
        \\Vb b 0 -3
        \\Vc c 0 5
        \\Ra a 0 1k
        \\Rb b 0 1k
        \\Rc c sc 1k
        \\Vs sc 0 0
        \\E1 n1 0 poly(2) a 0 b 0 1 2 3 4 5 6 7 8 9 10
        \\R1 n1 0 1k
        \\E2 n2 0 poly(3) a 0 b 0 c 0 1 2 3 4 5 6 7 8 9 10
        \\R2 n2 0 1k
        \\G1 0 n3 poly(2) a b c 0 0 1m -2m 0 3m
        \\R3 n3 0 1k
        \\F1 0 n4 poly(2) Vs Vs 0 1 2 3
        \\R4 n4 0 1k
        \\H1 n5 0 poly(1) Vs 0 100 2k
        \\R5 n5 0 1k
        \\E3 n6 0 table {v(a)*v(b)} = (-10,1) (0,2) (1,3)
        \\R6 n6 0 1k
        \\E4 n7 0 table {v(c)} = (0,0) (1,2) (2,3)
        \\R7 n7 0 1k
        \\G2 0 n8 table {v(a)} = (0,0) (4,2m)
        \\R8 n8 0 1k
        \\B1 n9 0 V=pwl(v(a),0,1,1,3)
        \\R9 n9 0 1k
        \\B2 n10 0 V=pwl(v(b)/2, -2,1, -1,3, 2,0)*2
        \\R10 n10 0 1k
        \\.op
        \\.end
        \\
        ,
        .out =
        \\polynomials and tables
        \\ground 0
        \\load "spice/resistor.osdi"
        \\model resistor sp_resistor
        \\model vsource vsource
        \\Va (a 0) vsource dc=2
        \\Vb (b 0) vsource dc=-3
        \\Vc (c 0) vsource dc=5
        \\Ra (a 0) resistor r=1k
        \\Rb (b 0) resistor r=1k
        \\Rc (c sc) resistor r=1k
        \\Vs (sc 0) vsource dc=0
        \\e1 (n1 0) \
        \\    v=1+2*v(a)+3*v(b)+4*v(a)*v(a)+5*v(a)*v(b)+6*v(b)*v(b)+7*v(a)*v(a)*v(a)+8*v(a)*v(a)*v(b)+9*v(a)*v(b)*v(b)+10*v(b)*v(b)*v(b)
        \\R1 (n1 0) resistor r=1k
        \\e2 (n2 0) \
        \\    v=1+2*v(a)+3*v(b)+4*v(c)+5*v(a)*v(a)+6*v(a)*v(b)+7*v(a)*v(c)+8*v(b)*v(b)+9*v(b)*v(c)+10*v(c)*v(c)
        \\R2 (n2 0) resistor r=1k
        \\g1 (0 n3) i=1m*v(a,b)+(-2m)*v(c)+3m*v(a,b)*v(c)
        \\R3 (n3 0) resistor r=1k
        \\f1 (0 n4) i=i(Vs)+2*i(Vs)+3*i(Vs)*i(Vs)
        \\R4 (n4 0) resistor r=1k
        \\h1 (n5 0) v=100*i(Vs)+2k*i(Vs)*i(Vs)
        \\R5 (n5 0) resistor r=1k
        \\e3 (n6 0) \
        \\    v=(v(a)*v(b)<=(-10) ? 1 : v(a)*v(b)<0 ? 1+(v(a)*v(b)-(-10))*((2-1)*0.5/((0-(-10))*0.5)) : v(a)*v(b)<1 ? 2+(v(a)*v(b)-0)*((3-2)*0.5/((1-0)*0.5)) : 3)
        \\R6 (n6 0) resistor r=1k
        \\e4 (n7 0) \
        \\    v=(v(c)<=0 ? 0 : v(c)<1 ? 0+(v(c)-0)*((2-0)*0.5/((1-0)*0.5)) : v(c)<2 ? 2+(v(c)-1)*((3-2)*0.5/((2-1)*0.5)) : 3)
        \\R7 (n7 0) resistor r=1k
        \\g2 (0 n8) i=(v(a)<=0 ? 0 : v(a)<4 ? 0+(v(a)-0)*((2m-0)/(4-0)) : 2m)
        \\R8 (n8 0) resistor r=1k
        \\b1 (n9 0) v=1+(v(a)-0)*((3-1)*0.5/((1-0)*0.5))
        \\R9 (n9 0) resistor r=1k
        \\b2 (n10 0) \
        \\    v=((v(b)/2<(-1) ? 1+(v(b)/2-(-2))*((3-1)*0.5/(((-1)-(-2))*0.5)) : 3+(v(b)/2-(-1))*((0-3)*0.5/((2-(-1))*0.5)))*2)
        \\R10 (n10 0) resistor r=1k
        \\control
        \\analysis op1 op
        \\endc
        \\
        ,
    },
    .{
        .about = "a parameter's scope: the subcircuit, its caller, the netlist",
        .from = "ngspice",
        .to = "xyce",
        .in =
        \\parameter scope
        \\.param w=2 g=5
        \\.subckt inner a b r=1k k={r*2}
        \\.param loc={k+w}
        \\R1 a m {r}
        \\R2 m b {loc}
        \\.ends
        \\.subckt outer a b w=7 rr=3k
        \\X1 a c inner r={rr}
        \\X2 c b inner r={rr*w} k=100
        \\R3 a b {w*1k+g}
        \\.ends
        \\V1 in 0 10
        \\X1 in o1 outer
        \\X2 o1 0 outer w=3 rr=1.5k
        \\X3 in o3 inner
        \\R3 o3 0 1k m=2
        \\X4 in o4 inner r=2k m=3
        \\R4 o4 0 1k
        \\.op
        \\.end
        \\
        ,
        .out =
        \\parameter scope
        \\.param w=2 g=5
        \\.subckt inner a b params: r=1k k={r*2} w__up={w} loc={k+w__up}
        \\R1 a m {r}
        \\R2 m b {loc}
        \\.ends inner
        \\.subckt outer a b params: w=7 rr=3k
        \\X1 a c inner params: r={rr} w__up={w}
        \\X2 c b inner params: r={rr*w} k=100 w__up={w}
        \\R3 a b {w*1k+g}
        \\.ends outer
        \\V1 in 0 dc 10
        \\X1 in o1 outer
        \\X2 o1 0 outer params: w=3 rr=1.5k
        \\X3 in o3 inner
        \\R3 o3 0 1k m=2
        \\X4 in o4 inner params: r=2k m=3
        \\R4 o4 0 1k
        \\.op
        \\.end
        \\
        ,
    },
    .{
        .about = "a parameter's scope: the subcircuit, its caller, the netlist",
        .from = "ngspice",
        .to = "vacask",
        .in =
        \\parameter scope
        \\.param w=2 g=5
        \\.subckt inner a b r=1k k={r*2}
        \\.param loc={k+w}
        \\R1 a m {r}
        \\R2 m b {loc}
        \\.ends
        \\.subckt outer a b w=7 rr=3k
        \\X1 a c inner r={rr}
        \\X2 c b inner r={rr*w} k=100
        \\R3 a b {w*1k+g}
        \\.ends
        \\V1 in 0 10
        \\X1 in o1 outer
        \\X2 o1 0 outer w=3 rr=1.5k
        \\X3 in o3 inner
        \\R3 o3 0 1k m=2
        \\X4 in o4 inner r=2k m=3
        \\R4 o4 0 1k
        \\.op
        \\.end
        \\
        ,
        .out =
        \\parameter scope
        \\ground 0
        \\load "spice/resistor.osdi"
        \\model resistor sp_resistor
        \\model vsource vsource
        \\parameters w=2 g=5
        \\subckt inner (a b)
        \\parameters r=1k k="" k__v=(isstring(k) ? (r*2) : k) w__up="" \
        \\    w__up__v=(isstring(w__up) ? (w) : w__up) m=1
        \\parameters loc=k__v+w__up__v
        \\R1 (a m) resistor r=r $mfactor=m
        \\R2 (m b) resistor r=loc $mfactor=m
        \\ends inner
        \\subckt outer (a b)
        \\parameters w=7 rr=3k
        \\X1 (a c) inner r=rr w__up=w
        \\X2 (c b) inner r=rr*w k=100 w__up=w
        \\R3 (a b) resistor r=w*1k+g
        \\ends outer
        \\V1 (in 0) vsource dc=10
        \\X1 (in o1) outer
        \\X2 (o1 0) outer w=3 rr=1.5k
        \\X3 (in o3) inner
        \\R3 (o3 0) resistor r=1k $mfactor=2
        \\X4 (in o4) inner r=2k m=3
        \\R4 (o4 0) resistor r=1k
        \\control
        \\analysis op1 op
        \\endc
        \\
        ,
    },
    .{
        .about = "a caller's parameter through a subcircuit that has none, and nested defaults",
        .from = "ngspice",
        .to = "xyce",
        .in =
        \\a caller's parameter through a subcircuit that has none, and nested defaults
        \\.param vt=1 gain=3
        \\.subckt leaf a b
        \\R1 a m {gain*1k}
        \\R2 m b {vt*1k}
        \\.ends
        \\.subckt mid a b
        \\X1 a b leaf
        \\.ends
        \\.subckt top1 a b gain=7
        \\X1 a c mid
        \\X2 c b leaf
        \\.ends
        \\.subckt top2 a b n=2 vt={n*3} gain={vt+1}
        \\X1 a c mid
        \\R9 c b {gain*100}
        \\.ends
        \\V1 in 0 10
        \\X1 in o1 top1
        \\X2 o1 o2 top1 gain=9
        \\X3 o2 o3 top2
        \\X4 o3 o4 top2 vt=2
        \\X5 o4 o5 top2 n=5
        \\X6 o5 0 mid
        \\.op
        \\.end
        \\
        ,
        .out =
        \\a caller's parameter through a subcircuit that has none, and nested defaults
        \\.param vt__p=1 gain=3
        \\.subckt leaf a b params: vt__up={vt__p} gain__up={gain}
        \\R1 a m {gain__up*1k}
        \\R2 m b {vt__up*1k}
        \\.ends leaf
        \\.subckt mid a b params: vt__up={vt__p} gain__up={gain}
        \\X1 a b leaf params: gain__up={gain__up} vt__up={vt__up}
        \\.ends mid
        \\.subckt top1 a b params: gain=7
        \\X1 a c mid params: gain__up={gain}
        \\X2 c b leaf params: gain__up={gain}
        \\.ends top1
        \\.subckt top2 a b params: n=2 vt__p={n*3} gain={vt__p+1}
        \\X1 a c mid params: gain__up={gain} vt__up={vt__p}
        \\R9 c b {gain*100}
        \\.ends top2
        \\V1 in 0 dc 10
        \\X1 in o1 top1
        \\X2 o1 o2 top1 params: gain=9
        \\X3 o2 o3 top2 params: vt__p={(2)*3}
        \\X4 o3 o4 top2 params: vt__p=2
        \\X5 o4 o5 top2 params: n=5 vt__p={(5)*3}
        \\X6 o5 0 mid
        \\.op
        \\.end
        \\
        ,
    },
    .{
        .about = "a caller's parameter through a subcircuit that has none, and nested defaults",
        .from = "ngspice",
        .to = "vacask",
        .in =
        \\a caller's parameter through a subcircuit that has none, and nested defaults
        \\.param vt=1 gain=3
        \\.subckt leaf a b
        \\R1 a m {gain*1k}
        \\R2 m b {vt*1k}
        \\.ends
        \\.subckt mid a b
        \\X1 a b leaf
        \\.ends
        \\.subckt top1 a b gain=7
        \\X1 a c mid
        \\X2 c b leaf
        \\.ends
        \\.subckt top2 a b n=2 vt={n*3} gain={vt+1}
        \\X1 a c mid
        \\R9 c b {gain*100}
        \\.ends
        \\V1 in 0 10
        \\X1 in o1 top1
        \\X2 o1 o2 top1 gain=9
        \\X3 o2 o3 top2
        \\X4 o3 o4 top2 vt=2
        \\X5 o4 o5 top2 n=5
        \\X6 o5 0 mid
        \\.op
        \\.end
        \\
        ,
        .out =
        \\a caller's parameter through a subcircuit that has none, and nested defaults
        \\ground 0
        \\load "spice/resistor.osdi"
        \\model resistor sp_resistor
        \\model vsource vsource
        \\parameters vt=1 gain=3
        \\subckt leaf (a b)
        \\parameters vt__up="" vt__up__v=(isstring(vt__up) ? (vt) : vt__up) gain__up="" \
        \\    gain__up__v=(isstring(gain__up) ? (gain) : gain__up)
        \\R1 (a m) resistor r=gain__up__v*1k
        \\R2 (m b) resistor r=vt__up__v*1k
        \\ends leaf
        \\subckt mid (a b)
        \\parameters vt__up="" vt__up__v=(isstring(vt__up) ? (vt) : vt__up) gain__up="" \
        \\    gain__up__v=(isstring(gain__up) ? (gain) : gain__up)
        \\X1 (a b) leaf gain__up=gain__up__v vt__up=vt__up__v
        \\ends mid
        \\subckt top1 (a b)
        \\parameters gain=7
        \\X1 (a c) mid gain__up=gain
        \\X2 (c b) leaf gain__up=gain
        \\ends top1
        \\subckt top2 (a b)
        \\parameters n=2 vt="" vt__v=(isstring(vt) ? (n*3) : vt) gain=vt__v+1
        \\X1 (a c) mid gain__up=gain vt__up=vt__v
        \\R9 (c b) resistor r=gain*100
        \\ends top2
        \\V1 (in 0) vsource dc=10
        \\X1 (in o1) top1
        \\X2 (o1 o2) top1 gain=9
        \\X3 (o2 o3) top2
        \\X4 (o3 o4) top2 vt=2
        \\X5 (o4 o5) top2 n=5
        \\X6 (o5 0) mid
        \\control
        \\analysis op1 op
        \\endc
        \\
        ,
    },
    .{
        .about = "a parameter of a name at every level",
        .from = "ngspice",
        .to = "xyce",
        .in =
        \\a parameter of the netlist and of a subcircuit under one name
        \\.param w=2 l=3
        \\.subckt inv a b w=5 l={w*2}
        \\R1 a b {w*1k+l}
        \\.ends
        \\.subckt buf a b w=4
        \\X1 a c inv w={w*2}
        \\X2 c b inv l=9
        \\.ends
        \\V1 in 0 10
        \\X1 in o1 buf
        \\X2 o1 o2 buf w=7
        \\X3 o2 0 inv
        \\.op
        \\.end
        \\
        ,
        .out =
        \\a parameter of the netlist and of a subcircuit under one name
        \\.param w=2 l=3
        \\.subckt inv a b params: w=5 l={w*2}
        \\R1 a b {w*1k+l}
        \\.ends inv
        \\.subckt buf a b params: w=4
        \\X1 a c inv params: w={w*2}
        \\X2 c b inv params: l=9 w=5
        \\.ends buf
        \\V1 in 0 dc 10
        \\X1 in o1 buf
        \\X2 o1 o2 buf params: w=7
        \\X3 o2 0 inv params: w=5
        \\.op
        \\.end
        \\
        ,
    },
    .{
        .about = "a parameter of a name at every level",
        .from = "ngspice",
        .to = "vacask",
        .in =
        \\a parameter of the netlist and of a subcircuit under one name
        \\.param w=2 l=3
        \\.subckt inv a b w=5 l={w*2}
        \\R1 a b {w*1k+l}
        \\.ends
        \\.subckt buf a b w=4
        \\X1 a c inv w={w*2}
        \\X2 c b inv l=9
        \\.ends
        \\V1 in 0 10
        \\X1 in o1 buf
        \\X2 o1 o2 buf w=7
        \\X3 o2 0 inv
        \\.op
        \\.end
        \\
        ,
        .out =
        \\a parameter of the netlist and of a subcircuit under one name
        \\ground 0
        \\load "spice/resistor.osdi"
        \\model resistor sp_resistor
        \\model vsource vsource
        \\parameters w=2 l=3
        \\subckt inv (a b)
        \\parameters w=5 l="" l__v=(isstring(l) ? (w*2) : l)
        \\R1 (a b) resistor r=w*1k+l__v
        \\ends inv
        \\subckt buf (a b)
        \\parameters w=4
        \\X1 (a c) inv w=w*2
        \\X2 (c b) inv l=9
        \\ends buf
        \\V1 (in 0) vsource dc=10
        \\X1 (in o1) buf
        \\X2 (o1 o2) buf w=7
        \\X3 (o2 0) inv
        \\control
        \\analysis op1 op
        \\endc
        \\
        ,
    },
    .{
        .about = "an AC sweep of reactive devices",
        .from = "ngspice",
        .to = "xyce",
        .in =
        \\reactive
        \\V1 in 0 PULSE(0 1 0 1n 1n 100n 200n) AC 1 45
        \\R1 in a 50
        \\L1 a b 1u
        \\C1 b 0 100p ic=0.5
        \\L2 b 0 10u ic=1m
        \\L3 s 0 40u
        \\K1 L2 L3 0.9
        \\R3 s 0 1k
        \\T1 in t2 t2r 0 z0=50 td=10n
        \\R4 t2 t2r 50
        \\R5 t2r 0 1k
        \\C2 b x 1n m=2
        \\R6 x 0 100
        \\.ac dec 5 1k 100meg
        \\.end
        \\
        ,
        .out =
        \\reactive
        \\V1 in 0 ac 1 45 pulse(0 1 0 1n 1n 100n 200n)
        \\R1 in a 50
        \\L1 a b 1u
        \\C1 b 0 100p
        \\L2 b 0 10u
        \\L3 s 0 40u
        \\K1 L2 L3 0.9
        \\R3 s 0 1k
        \\T1 in t2 t2r 0 z0=50 td=10n
        \\R4 t2 t2r 50
        \\R5 t2r 0 1k
        \\C2 b x 1n m=2
        \\R6 x 0 100
        \\.ac dec 5 1k 100meg
        \\.end
        \\
        ,
    },
    .{
        .about = "scale letters and units",
        .from = "ngspice",
        .to = "xyce",
        .in =
        \\units
        \\V1 a 0 1MEG
        \\R1 a b 1meg
        \\R2 b 0 1Megohm
        \\V2 c 0 10mV
        \\V3 d 0 1M
        \\V4 e 0 5mil
        \\V5 f 0 1.5e3m
        \\V6 g 0 2.5E-3K
        \\V7 h 0 1F
        \\V8 i 0 3T
        \\V9 j 0 4G
        \\V10 k 0 1e3
        \\V11 l 0 .5
        \\V12 m 0 -.5e-1
        \\V13 n 0 +3
        \\V14 o 0 1A
        \\V15 p 0 6u
        \\V16 q 0 2x
        \\.op
        \\.end
        \\
        ,
        .out =
        \\units
        \\V1 a 0 dc 1meg
        \\R1 a b 1meg
        \\R2 b 0 1meg
        \\V2 c 0 dc 10m
        \\V3 d 0 dc 1m
        \\V4 e 0 dc 127u
        \\V5 f 0 dc 1.5
        \\V6 g 0 dc 2.5
        \\V7 h 0 dc 1f
        \\V8 i 0 dc 3t
        \\V9 j 0 dc 4g
        \\V10 k 0 dc 1k
        \\V11 l 0 dc .5
        \\V12 m 0 dc -0.05
        \\V13 n 0 dc 3
        \\V14 o 0 dc 1e-18
        \\V15 p 0 dc 6u
        \\V16 q 0 dc 2
        \\.op
        \\.end
        \\
        ,
    },
    .{
        .about = "scale letters and units",
        .from = "ngspice",
        .to = "vacask",
        .in =
        \\units
        \\V1 a 0 1MEG
        \\R1 a b 1meg
        \\R2 b 0 1Megohm
        \\V2 c 0 10mV
        \\V3 d 0 1M
        \\V4 e 0 5mil
        \\V5 f 0 1.5e3m
        \\V6 g 0 2.5E-3K
        \\V7 h 0 1F
        \\V8 i 0 3T
        \\V9 j 0 4G
        \\V10 k 0 1e3
        \\V11 l 0 .5
        \\V12 m 0 -.5e-1
        \\V13 n 0 +3
        \\V14 o 0 1A
        \\V15 p 0 6u
        \\V16 q 0 2x
        \\.op
        \\.end
        \\
        ,
        .out =
        \\units
        \\ground 0
        \\load "spice/resistor.osdi"
        \\model resistor sp_resistor
        \\model vsource vsource
        \\V1 (a 0) vsource dc=1M
        \\R1 (a b) resistor r=1M
        \\R2 (b 0) resistor r=1M
        \\V2 (c 0) vsource dc=10m
        \\V3 (d 0) vsource dc=1m
        \\V4 (e 0) vsource dc=127u
        \\V5 (f 0) vsource dc=1.5
        \\V6 (g 0) vsource dc=2.5
        \\V7 (h 0) vsource dc=1f
        \\V8 (i 0) vsource dc=3T
        \\V9 (j 0) vsource dc=4G
        \\V10 (k 0) vsource dc=1k
        \\V11 (l 0) vsource dc=.5
        \\V12 (m 0) vsource dc=-0.05
        \\V13 (n 0) vsource dc=3
        \\V14 (o 0) vsource dc=1a
        \\V15 (p 0) vsource dc=6u
        \\V16 (q 0) vsource dc=2
        \\control
        \\analysis op1 op
        \\endc
        \\
        ,
    },
    .{
        .about = "a sine with a delay and a damping",
        .from = "ngspice",
        .to = "xyce",
        .in =
        \\src V2 b 0 SIN(0.5 1 10MEG 5n 1e7 30)
        \\V2 b 0 SIN(0.5 1 10MEG 5n 1e7 30)
        \\R1 b 0 1k
        \\.tran 0.1n 100n 0 0.1n
        \\.end
        \\
        ,
        .out =
        \\src V2 b 0 SIN(0.5 1 10MEG 5n 1e7 30)
        \\.options timeint reltol=1m
        \\.options nonlin reltol=1m
        \\.options nonlin-tran reltol=1m
        \\V2 b 0 sin(0.5 1 10meg 5n 1e7 30)
        \\R1 b 0 1k
        \\.tran 0.1n 100n 0 0.1n
        \\.end
        \\
        ,
    },
    .{
        .about = "a sine with a delay and a damping",
        .from = "ngspice",
        .to = "vacask",
        .in =
        \\src V2 b 0 SIN(0.5 1 10MEG 5n 1e7 30)
        \\V2 b 0 SIN(0.5 1 10MEG 5n 1e7 30)
        \\R1 b 0 1k
        \\.tran 0.1n 100n 0 0.1n
        \\.end
        \\
        ,
        .out =
        \\src V2 b 0 SIN(0.5 1 10MEG 5n 1e7 30)
        \\ground 0
        \\load "spice/resistor.osdi"
        \\model resistor sp_resistor
        \\model vsource vsource
        \\V2 (b 0) vsource type="sine" delay=5n sinedc=0.5 ampl=1 freq=10M theta=1e7 tdphase=30
        \\R1 (b 0) resistor r=1k
        \\control
        \\analysis tran1 tran step=0.1n stop=100n start=0 maxstep=0.1n
        \\endc
        \\
        ,
    },
    .{
        .about = "a double exponential",
        .from = "ngspice",
        .to = "xyce",
        .in =
        \\src V3 c 0 EXP(0 1 5n 3n 40n 10n)
        \\V3 c 0 EXP(0 1 5n 3n 40n 10n)
        \\R1 c 0 1k
        \\.tran 0.1n 100n 0 0.1n
        \\.end
        \\
        ,
        .out =
        \\src V3 c 0 EXP(0 1 5n 3n 40n 10n)
        \\.options timeint reltol=1m
        \\.options nonlin reltol=1m
        \\.options nonlin-tran reltol=1m
        \\V3 c 0 exp(0 1 5n 3n 40n 10n)
        \\R1 c 0 1k
        \\.tran 0.1n 100n 0 0.1n
        \\.end
        \\
        ,
    },
    .{
        .about = "a double exponential",
        .from = "ngspice",
        .to = "vacask",
        .in =
        \\src V3 c 0 EXP(0 1 5n 3n 40n 10n)
        \\V3 c 0 EXP(0 1 5n 3n 40n 10n)
        \\R1 c 0 1k
        \\.tran 0.1n 100n 0 0.1n
        \\.end
        \\
        ,
        .out =
        \\src V3 c 0 EXP(0 1 5n 3n 40n 10n)
        \\ground 0
        \\load "spice/resistor.osdi"
        \\model resistor sp_resistor
        \\model vsource vsource
        \\V3 (c 0) vsource type="exp" val0=0 val1=1 delay=5n td2=35n tau1=3n tau2=10n
        \\R1 (c 0) resistor r=1k
        \\control
        \\analysis tran1 tran step=0.1n stop=100n start=0 maxstep=0.1n
        \\endc
        \\
        ,
    },
    .{
        .about = "a controlled source by an expression",
        .from = "ngspice",
        .to = "xyce",
        .in =
        \\ct E5 n11 0 VALUE={V(a)*V(b)+1}
        \\V1 a 0 1.5
        \\V2 b 0 -0.5
        \\R1 a s 1k
        \\Vs s 0 0
        \\E5 n11 0 VALUE={V(a)*V(b)+1}
        \\R9 n11 0 1k
        \\.op
        \\.end
        \\
        ,
        .out =
        \\ct E5 n11 0 VALUE={V(a)*V(b)+1}
        \\V1 a 0 dc 1.5
        \\V2 b 0 dc -0.5
        \\R1 a s 1k
        \\Vs s 0 dc 0
        \\E5 n11 0 value={v(a)*v(b)+1}
        \\R9 n11 0 1k
        \\.op
        \\.end
        \\
        ,
    },
    .{
        .about = "a controlled source by an expression",
        .from = "ngspice",
        .to = "vacask",
        .in =
        \\ct E5 n11 0 VALUE={V(a)*V(b)+1}
        \\V1 a 0 1.5
        \\V2 b 0 -0.5
        \\R1 a s 1k
        \\Vs s 0 0
        \\E5 n11 0 VALUE={V(a)*V(b)+1}
        \\R9 n11 0 1k
        \\.op
        \\.end
        \\
        ,
        .out =
        \\ct E5 n11 0 VALUE={V(a)*V(b)+1}
        \\ground 0
        \\load "spice/resistor.osdi"
        \\model resistor sp_resistor
        \\model vsource vsource
        \\V1 (a 0) vsource dc=1.5
        \\V2 (b 0) vsource dc=-0.5
        \\R1 (a s) resistor r=1k
        \\Vs (s 0) vsource dc=0
        \\e5 (n11 0) v=v(a)*v(b)+1
        \\R9 (n11 0) resistor r=1k
        \\control
        \\analysis op1 op
        \\endc
        \\
        ,
    },
};

/// An ngspice expression, and how each target says the same value.
const Said = struct { in: []const u8, xyce: []const u8, vacask: []const u8, spectre: []const u8, hspice: []const u8 };

const expressions = [_]Said{
    .{ .in = "1-2-3", .xyce = "1-2-3", .vacask = "1-2-3", .spectre = "1-2-3", .hspice = "1-2-3" },
    .{ .in = "12/3/2", .xyce = "12/3/2", .vacask = "12*1.0/3/2", .spectre = "12/3/2", .hspice = "12/3/2" },
    .{ .in = "7/2*2", .xyce = "7/2*2", .vacask = "7*1.0/2*2", .spectre = "7/2*2", .hspice = "7/2*2" },
    .{ .in = "1/3", .xyce = "1/3", .vacask = "1*1.0/3", .spectre = "1/3", .hspice = "1/3" },
    .{ .in = "3/1k", .xyce = "3/1k", .vacask = "3/1k", .spectre = "3/1k", .hspice = "3/1k" },
    .{ .in = "1e-3/2", .xyce = "1m/2", .vacask = "1m/2", .spectre = "1m/2", .hspice = "1m/2" },
    .{ .in = "10%4", .xyce = "10%4", .vacask = "fmod(10,4)", .spectre = "fmod(10,4)", .hspice = "fmod(10,4)" },
    .{ .in = "10%4*2", .xyce = "(10%4)*2", .vacask = "fmod(10,4)*2", .spectre = "fmod(10,4)*2", .hspice = "fmod(10,4)*2" },
    .{ .in = "-10\\3", .xyce = "int(abs((-10)/3))", .vacask = "integer(abs((-10)*1.0/3))", .spectre = "int(abs((-10)/3))", .hspice = "int(abs((-10)/3))" },
    .{ .in = "2**3**2", .xyce = "(2**3)**2", .vacask = "(2**3)**2", .spectre = "(2**3)**2", .hspice = "(2**3)**2" },
    .{ .in = "-2**2", .xyce = "-2**2", .vacask = "-(2**2)", .spectre = "-2**2", .hspice = "-2**2" },
    .{ .in = "2**-1", .xyce = "2**-1", .vacask = "2**-1", .spectre = "2**-1", .hspice = "2**-1" },
    .{ .in = "a**b", .xyce = "pow(abs(a),b)", .vacask = "pow(abs(a),b)", .spectre = "pow(abs(a),b)", .hspice = "pwr(abs(a),b)" },
    .{ .in = "b**2", .xyce = "b**2", .vacask = "b**2", .spectre = "b**2", .hspice = "b**2" },
    .{ .in = "b**3", .xyce = "pow(abs(b),3)", .vacask = "pow(abs(b),3)", .spectre = "pow(abs(b),3)", .hspice = "pow(abs(b),3)" },
    .{ .in = "b**2.5", .xyce = "pow(abs(b),2.5)", .vacask = "pow(abs(b),2.5)", .spectre = "pow(abs(b),2.5)", .hspice = "pwr(abs(b),2.5)" },
    .{ .in = "(-a)**2", .xyce = "(-a)**2", .vacask = "(-a)**2", .spectre = "(-a)**2", .hspice = "(-a)**2" },
    .{ .in = "-a**2", .xyce = "-a**2", .vacask = "-(a**2)", .spectre = "-a**2", .hspice = "-a**2" },
    .{ .in = "(a-5)**3", .xyce = "pow(abs(a-5),3)", .vacask = "pow(abs(a-5),3)", .spectre = "pow(abs(a-5),3)", .hspice = "pow(abs(a-5),3)" },
    .{ .in = "-(a-1)**2", .xyce = "-(a-1)**2", .vacask = "-((a-1)**2)", .spectre = "-(a-1)**2", .hspice = "-(a-1)**2" },
    .{ .in = "a/b/2", .xyce = "a/b/2", .vacask = "a*1.0/b/2", .spectre = "a/b/2", .hspice = "a/b/2" },
    .{ .in = "a/b+b/a", .xyce = "a/b+b/a", .vacask = "a*1.0/b+b*1.0/a", .spectre = "a/b+b/a", .hspice = "a/b+b/a" },
    .{ .in = "(a+b)/(a-b)", .xyce = "(a+b)/(a-b)", .vacask = "(a+b)*1.0/(a-b)", .spectre = "(a+b)/(a-b)", .hspice = "(a+b)/(a-b)" },
    .{ .in = "1/3*a", .xyce = "1/3*a", .vacask = "1*1.0/3*a", .spectre = "1/3*a", .hspice = "1/3*a" },
    .{ .in = "a*1/3", .xyce = "a*1/3", .vacask = "a*1*1.0/3", .spectre = "a*1/3", .hspice = "a*1/3" },
    .{ .in = "2--a", .xyce = "2--a", .vacask = "2--a", .spectre = "2--a", .hspice = "2--a" },
    .{ .in = "-a*-b", .xyce = "-a*-b", .vacask = "-a*-b", .spectre = "-a*-b", .hspice = "-a*-b" },
    .{ .in = "a!=3", .xyce = "a!=3", .vacask = "a!=3", .spectre = "(a != 3)", .hspice = "a!=3" },
    .{ .in = "a==3", .xyce = "a==3", .vacask = "a==3", .spectre = "a==3", .hspice = "a==3" },
    .{ .in = "!a&&b", .xyce = "~a&&b", .vacask = "!a&&b", .spectre = "!a&&b", .hspice = "!a&&b" },
    .{ .in = "!(b>0)+1", .xyce = "(~(b>0))+1", .vacask = "!(b>0)+1", .spectre = "!(b>0)+1", .hspice = "!(b>0)+1" },
    .{ .in = "a>0||b>0&&z>0", .xyce = "a>0||(b>0&&z>0)", .vacask = "a>0||b>0&&z>0", .spectre = "a>0||b>0&&z>0", .hspice = "a>0||b>0&&z>0" },
    .{ .in = "a>=3&&b<=-2", .xyce = "a>=3&&b<=-2", .vacask = "a>=3&&b<=-2", .spectre = "a>=3&&b<=-2", .hspice = "a>=3&&b<=-2" },
    .{ .in = "(a>1)*(b<0)", .xyce = "(a>1)*(b<0)", .vacask = "(a>1)*(b<0)", .spectre = "(a>1)*(b<0)", .hspice = "(a>1)*(b<0)" },
    .{ .in = "a>0 ? b : c", .xyce = "a>0 ? b : c", .vacask = "(a>0 ? b : c)", .spectre = "(a>0 ? b : c)", .hspice = "a>0 ? b : c" },
    .{ .in = "a>2?1:a>1?2:3", .xyce = "a>2?1 : a>1?2 : 3", .vacask = "a>2?1:a>1?2:3", .spectre = "a>2?1:a>1?2:3", .hspice = "a>2?1:a>1?2:3" },
    .{ .in = "ternary_fcn(a>2,5,7)", .xyce = "if(a>2,5,7)", .vacask = "((a>2 ? 5 : 7))", .spectre = "((a>2 ? 5 : 7))", .hspice = "(a>2 ? 5 : 7)" },
    .{ .in = "pwr(b,2)", .xyce = "pow(b,2)", .vacask = "pow(b,2)", .spectre = "pow(b,2)", .hspice = "pow(b,2)" },
    .{ .in = "pwr(b,3)", .xyce = "pow(abs(b),3)", .vacask = "pow(abs(b),3)", .spectre = "pow(abs(b),3)", .hspice = "pow(abs(b),3)" },
    .{ .in = "pow(b,3)", .xyce = "pow(b,3)", .vacask = "pow(b,3)", .spectre = "pow(b,3)", .hspice = "pow(b,3)" },
    .{ .in = "sqr(a)", .xyce = "a*a", .vacask = "a*a", .spectre = "a*a", .hspice = "a*a" },
    .{ .in = "sgn(b)*2", .xyce = "sgn(b)*2", .vacask = "((b>0)-(b<0))*2", .spectre = "sgn(b)*2", .hspice = "sgn(b)*2" },
    .{ .in = "sgn(z)", .xyce = "sgn(z)", .vacask = "(z>0)-(z<0)", .spectre = "sgn(z)", .hspice = "sgn(z)" },
    .{ .in = "int(b/c*h)", .xyce = "int(b/c*h)", .vacask = "integer(b*1.0/c*h)", .spectre = "int(b/c*h)", .hspice = "int(b/c*h)" },
    .{ .in = "nint(a)", .xyce = "nint(a)", .vacask = "floor(a+0.5)", .spectre = "nint(a)", .hspice = "nint(a)" },
    .{ .in = "floor(b/2)", .xyce = "floor(b/2)", .vacask = "floor(b*1.0/2)", .spectre = "floor(b/2)", .hspice = "floor(b/2)" },
    .{ .in = "ceil(h)", .xyce = "ceil(h)", .vacask = "ceil(h)", .spectre = "ceil(h)", .hspice = "ceil(h)" },
    .{ .in = "min(a,b)-max(a,b)", .xyce = "min(a,b)-max(a,b)", .vacask = "min(a,b)-max(a,b)", .spectre = "min(a,b)-max(a,b)", .hspice = "min(a,b)-max(a,b)" },
    .{ .in = "log(a)+log10(a)", .xyce = "ln(a)+log10(a)", .vacask = "ln(a)+log10(a)", .spectre = "log(a)+log10(a)", .hspice = "log(a)+log10(a)" },
    .{ .in = "sqrt(a*a+b*b)", .xyce = "sqrt(a*a+b*b)", .vacask = "sqrt(a*a+b*b)", .spectre = "sqrt(a*a+b*b)", .hspice = "sqrt(a*a+b*b)" },
    .{ .in = "atan(b)", .xyce = "atan(b)", .vacask = "atan(b)", .spectre = "atan(b)", .hspice = "atan(b)" },
    .{ .in = "tanh(a)", .xyce = "tanh(a)", .vacask = "tanh(a)", .spectre = "tanh(a)", .hspice = "tanh(a)" },
    .{ .in = "abs(b)**c", .xyce = "abs(b)**c", .vacask = "abs(b)**c", .spectre = "abs(b)**c", .hspice = "pwr(abs(b),c)" },
    .{ .in = "exp(-a/c)", .xyce = "exp(-a/c)", .vacask = "exp((-a)*1.0/c)", .spectre = "exp(-a/c)", .hspice = "exp(-a/c)" },
};

test "whole cases: the output and the report of each" {
    for (whole) |c| try check(c);
}

test "edge cases three simulators agree on" {
    for (edges) |c| try check(c);
}

test "expressions: the same value where a dialect binds or computes them its own way" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    for (expressions) |x| inline for (.{ "xyce", "vacask", "spectre", "hspice" }) |to| {
        const deck = try std.fmt.allocPrint(a, "t\n.param a=3 b=-2 c=0.5 h=1.5 z=0\n.param q={{{s}}}\n.end\n", .{x.in});
        var report: sprack.ir.Report = .init(a);
        const out = try sprack.translateAlloc(a, "ngspice", to, deck, &report);
        const at = std.mem.indexOf(u8, out, "q=") orelse return error.TestExpectedText;
        const line = out[at + 2 .. std.mem.indexOfScalarPos(u8, out, at, '\n').?];
        const said = std.mem.trim(u8, line, "{}'");
        testing.expectEqualStrings(@field(x, to), said) catch |e| {
            std.debug.print("{s} into {s}\n", .{ x.in, to });
            return e;
        };
    };
}

fn check(c: Case) !void {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    errdefer std.debug.print("case: {s}, {s} into {s}\n", .{ c.about, c.from, c.to });
    var report: sprack.ir.Report = .init(a);
    const out = try sprack.translateAlloc(a, c.from, c.to, c.in, &report);
    try testing.expectEqualStrings(c.out, out);
    if (c.said) |said| {
        var w: std.Io.Writer.Allocating = .init(a);
        try report.print(&w.writer);
        try testing.expectEqualStrings(said, w.written());
    }
    // What holds for any translation holds for these too.
    _ = try anyInput(a, c.from, c.to, c.in, out);
}
