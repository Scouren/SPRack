"""The ESpice grammar, held by the program itself: every line of grammars/espice.spgrammar in a small circuit.

    python3 tests/espice.py [-v] [part of a name ...]        (`zig build py` first)

circuit-spice is $SPRACK_CIRCUIT_SPICE, or on PATH, built with every model (-Dmodels=all). Without it this says so and
ends with 0. The tables name no grammar: where the package `sprack` is not at hand, a copy of this file alone still
runs every circuit as it is written and every refusal of the program.

ANSWERS holds circuits whose answer is known by hand, or from ngspice 47 where a comment says so. Each is run as it is
written, as SPRack writes it after reading it as ESpice, and, where it is ngspice's language too, after reading it as
that: every run gives the value beside it. TRANSLATED holds what another dialect says and ESpice says otherwise. REFUSED
holds the evidence of the `no` lines: circuit-spice refuses the line, and SPRack says so before it. When the engine
learns one of them that part fails, and the line of the grammar is to be turned on.
"""
import os
import re
import shutil
import subprocess
import struct
import sys
import tempfile
import time

try:
    import _src  # noqa: F401  python/ as the package `sprack`
    import sprack
except ImportError:
    sprack = None  # the program alone

DIVIDER = "v1 a 0 1\nr1 a b 1k\nr2 b 0 1k\n"
RC = "v1 a 0 {}\nr1 a b 1k\nc1 b 0 159.154943p\n"  # its corner is at 1 MHz
NMOS = "vd d 0 1\nvg g 0 1\nm1 d g 0 0 mm w=1u l=0.5u {}\n.model mm nmos {}\n.op\n"
SOURCE = "v1 a 0 {}\nr1 a 0 1k\n.tran 0.1u 10u\n.meas tran q integ v(a)\n"
FORMULA = ".param k=3\nv9 c 0 {}\nr9 c 0 1k\nb1 a 0 v='{}'\nr1 a 0 1k\n.op\n"
PARAM = ".param p='{}'\nv1 a 0 {{p}}\nr1 a 0 1k\n.op\n"
OSC = "l1 a 0 1u\nc1 a 0 1n\nb1 a 0 i=-1m*v(a)+1.333333m*v(a)*v(a)*v(a)\n.option reltol=1e-6\n"
PUMPED = "vp p 0 sin(0 1 1meg)\nrp p 0 1k\nv1 a 0 dc 0 ac 1\nr1 a b 1k\nb1 b 0 i=1m*(1+0.8*v(p))*v(b)\n"
LINE = "vs s 0 {}\nrs s a 50\n{}\nrl b 0 50\n"
TWO_BINS = ("vd d 0 1\nvg g 0 1\nm1 d g 0 0 nch w=1.6u l=0.5u nf=2\n.op\n"
            ".model nch.1 nmos level=54 vth0=0.3 lmin=0.1u lmax=1u wmin=0.1u wmax=1u\n"
            ".model nch.2 nmos level=54 vth0=0.6 lmin=0.1u lmax=1u wmin=1u wmax=10u\n")

# (name, deck without its title and .end, {what: value}), and "own" where the deck is not ngspice's language as SPRack
# reads it.
# `what` is a signal, at its last point or `@x` of the axis, or a measurement; `2:` before it: of the second plot.
ANSWERS = [
    # lexer
    ("comments", "# one\n* two\nv1 a 0 2 ; three\nr1 a 0 1k // four\nr2 a 0 1k $ five\n.op\n", {"i(v1)": -4e-3}, "own"),
    ("continued", "v1 a 0 2\nr1 a 0\n* between\n+ 1k\n.op\n", {"i(v1)": -2e-3}),
    ("two tc", "v1 a 0 1\nr1 a 0 1k temp=127 tc=0.01 0.001\n.op\n", {"i(v1)": -1e-3 / 12}),
    ("continued by its end", "v1 a 0 2\nr1 a 0 \\\\\n1k\n.op\n", {"i(v1)": -2e-3}),
    ("scales", "v1 a 0 2\nr1 a 0 5kOhm\nr2 a 0 1mil\nr3 a 0 1meg\n.op\n", {"i(v1)": -(2 / 5e3 + 2 / 25.4e-6 + 2e-6)}),
    ("quoted", '.param rv=1k t="rv*3"\nv1 a 0 2\nr1 a 0 "2*rv"\nr2 a 0 r="2*rv"\nr3 a 0 {t}\n.op\n', {"i(v1)": -(2e-3 + 2 / 3e3)}, "own"),
    ("bare names", ".param rv=2k vv=1\n.model rm r rsh=1000\nv1 a 0 vv\nr1 a 0 rv\nr2 a 0 rm w=1u l=2u\nr3 a 0 rm 500\n.op\n", {"i(v1)": -3e-3}, "own"),
    # structure
    ("subcircuit", ".subckt s a b params: r=1k\nr1 a b {r}\n.ends s\nv1 a 0 1\nx1 a 0 s r=2k\nx2 a 0 s params: r=4k\n.op\n", {"i(v1)": -0.75e-3}),
    ("name from the caller", ".param w=1k\n.subckt inner a b\nr1 a b {w}\n.ends\n.subckt outer a b w=3k\nx1 a b inner\n.ends\nv1 a 0 1\nx1 a 0 outer\n.op\n", {"i(v1)": -1 / 3e3}),
    ("default of another", ".param wn=5k\n.subckt s a b wn=1k w=wn\nr1 a b {w}\n.ends\nv1 a 0 1\nx1 a 0 s\nv2 b 0 1\nx2 b 0 s wn=2k\n.op\n", {"i(v1)": -1e-3, "i(v2)": -0.5e-3}),
    ("body parameter given", ".subckt s a b\n.param rr=1k\nr1 a b {rr}\n.ends\nv1 a 0 1\nx1 a 0 s rr=4k\n.op\n", {"i(v1)": -0.25e-3}),
    ("two multipliers", ".subckt s a b\nr1 a b 1k m=2\n.ends\nv1 a 0 1\nx1 a 0 s m=3\n.op\n", {"i(v1)": -6e-3}, "own"),
    ("functions", ".func f(a,b) {a*b}\n.param h(a)='a*3'\nv1 a 0 {f(2,3)}\nv2 b 0 {h(1)}\nr1 a 0 1k\nr2 b 0 1k\n.op\n", {"v(a)": 6, "v(b)": 3}),
    ("conditions", ".param k=2\nv1 a 0 1\n.if (k==1)\nr1 a 0 1k\n.elseif (k==2)\nr1 a 0 2k\n.else\nr1 a 0 3k\n.endif\n.op\n", {"i(v1)": -0.5e-3}),
    ("global", ".global vdd\n.subckt s a\nr1 a vdd 1k\n.ends\nv1 vdd 0 1\nx1 b s\nr2 b 0 1k\n.op\n", {"v(b)": 0.5}),
    ("parameter twice", ".param r=1k\n.param r=2k\nv1 a 0 1\nr1 a 0 {r}\n.op\n", {"i(v1)": -0.5e-3}),
    ("section", '.lib "{dir}/l.lib" fast\nv1 a 0 1\nr1 a 0 {q}\n.op\n', {"i(v1)": -1 / 3e3}, "own"),
    ("include", '.include "{dir}/a.inc"\nv1 a 0 1\nr1 a 0 {q}\n.op\n', {"i(v1)": -0.5e-3}),
    # passive elements
    ("resistors", ".model rm r rsh=1000\nv1 a 0 1\nr1 a 0 1k tc1=1m tc2=1u temp=127\nr2 a 0 1k dtemp=100 tc1=0.01\nr3 a 0 rm w=1u l=5u\nr4 a 0 1k m=2 scale=3 noisy=0\n.op\n",
     {"i(v1)": -(1e-3 / 1.11 + 1e-3 / 2 + 2e-4 + 2e-3 / 3)}),
    ("resistor of a formula", "v1 a 0 2\nr1 a 0 '500*(1+v(a))'\n.op\n", {"i(v1)": -2 / 1500}),
    ("capacitor card", ".model cm c cj=1m\nv1 a 0 dc 1 ac 1\nc1 a 0 cm w=1u l=5u\nr1 a 0 1k\n.ac lin 1 1meg 1meg\n", {"i(v1)": -(1e-3 + 1j * 6.283185307e6 * 5e-15)}),
    ("coil card", ".model lm l ind=2m\nv1 a 0 dc 0 ac 1\nr1 a b 1k\nl1 b 0 1m lm\n.ac lin 1 159.15494k 159.15494k\n", {"v(b)": 0.5 + 0.5j}, "own"),
    # Two coils of 1 mH at 1e6 rad/s, k 0.5, 1 kohm on each side.
    ("coupled coils", "v1 a 0 dc 0 ac 1\nr1 a b 1k\nl1 b 0 1m\nl2 c 0 1m\nr2 c 0 1k\nk1 l1 l2 0.5\n.ac lin 1 159.15494k 159.15494k\n", {"v(b)": 0.446154 + 0.430769j}),
    ("RC line", "v1 in 0 pulse(0 1 0 1p 1p 1 2)\nu1 in out 0 wire l=1m\n.model wire urc(rperl=1meg cperl=200p)\n.tran 1p 1n\n.meas tran half when v(out)=0.5\n", {"half": 7.60691e-11}),
    # A line of 50 ohms between 50 ohms: half of it, a delay later; a quarter of a wave turns it by 90 degrees.
    ("T line", LINE.format("pulse(0 1 0 1p 1p 1)", "t1 a 0 b 0 z0=50 td=1n") + ".tran 10p 3n\n", {"v(b)": 0.5, "v(b)@9e-10": 0, "v(a)@9e-10": 0.5}),
    ("T line by its wave", LINE.format("ac 1", "t1 a 0 b 0 zo=50 f=1g nl=0.25") + ".ac lin 1 1g 1g\n", {"v(b)": -0.5j}, "own"),
    ("T line let go", "t1 a 0 b 0 z0=50 td=1n ic=1,0,1,0\nr1 a 0 50\nr2 b 0 50\n.tran 10p 3n uic\n", {"v(a)": 0, "v(a)@9e-10": 0.5}),
    ("O line", LINE.format("dc 1 ac 1", "o1 a 0 b 0 lm") + ".model lm ltra l=250n c=100p len=1\n.ac lin 1 50meg 50meg\n", {"v(b)": -0.5j}),
    ("O line at rest", LINE.format("1", "o1 a 0 b 0 lm") + ".model lm ltra r=10 l=250n c=100p len=2\n.op\n", {"v(b)": 50 / 120}),
    ("Y line", LINE.format("dc 1 ac 1", "y1 a 0 b 0 lm len=1") + ".model lm txl l=250n c=100p length=7\n.ac lin 1 50meg 50meg\n", {"v(b)": -0.5j}),
    ("Y line at rest", LINE.format("1", "y1 a 0 b 0 lm") + ".model lm txl r=10 l=250n c=100p length=2\n.op\n", {"v(b)": 50 / 120}),
    # sources
    ("other names of a value", "v1 a 0 dc 0 ac 1\nr1 a b resistance=1k\nc1 b 0 capacitance=1n\nc2 b 0 cap=1n\nl1 b 0 inductance=0.5m\n.ac lin 1 159.15494k 159.15494k\n", {"v(b)": 1}, "own"),
    ("ac of a source", "v1 a 0 ac 2 90 dc 1\nr1 a 0 1k\n.op\n.ac lin 1 1k 1k\n", {"v(a)": 1, "2:v(a)": 2j}),
    ("dc= and ac=", "v1 a 0 dc=2 ac=3\nr1 a 0 1k\n.op\n.ac lin 1 1k 1k\n", {"v(a)": 2, "2:v(a)": 3}, "own"),
    ("rest and start", "v1 a 0 dc 3 sin(1 1 1meg)\nr1 a 0 1k\nv2 b 0 sin(1 1 1meg)\nr2 b 0 1k\n.op\n.tran 0.1u 1u\n", {"v(a)": 3, "v(b)": 1, "2:v(a)@0": 1}),
    ("pulse of 4", SOURCE.format("pulse(0 1 1u 0.1u)"), {"q": 8.95e-6}),
    ("pulse of 5", SOURCE.format("pulse(0 1 1u 0.1u 0.1u)"), {"q": 1e-7}, "own"),  # ngspice 47's; 45 holds it up
    ("pulse with zeros", SOURCE.format("pulse(0 1 1u 0 0 3u 0)"), {"q": 3.1e-6}),
    ("sine without a frequency", SOURCE.format("sin(0 1)").replace("v(a)\n", "v(a) from=0 to=5u\n"), {"q": 1e-5 / 3.14159265}),
    ("damped sine", "v1 a 0 sin(0 1 1meg 1u 1e5 90)\nr1 a 0 1k\n.tran 0.01u 10u\n", {"v(a)@1.1e-6": 0.809017 * 0.990050, "v(a)@5e-7": 1}),
    ("exp without its times", "v1 a 0 exp(0 1)\nr1 a 0 1k\n.tran 1u 10u\n.meas tran x find v(a) at=1.5u\n", {"x": 0.393469}),
    ("moved pwl", "v1 a 0 pwl(0 0 1u 1 2u 0) td=1u\nr1 a 0 1k\n.tran 0.1u 10u\n", {"v(a)@1.5e-6": 0.5}),
    ("two currents that balance", "i1 0 a 1m\ni2 a b 1m\nr1 b 0 1k\nc1 a 0 1p\n.op\n.tran 1n 10n\n", {"v(a)": 0, "v(b)": 1, "2:v(a)": 0, "2:v(b)": 1}),
    ("current source", "i1 0 a 1m m=3\nr1 a 0 1k\n.op\n", {"v(a)": 3}),
    ("controlled sources", "v1 in 0 1\nr1 in x 1k\nvs x 0 0\ne1 e 0 in 0 2\ng1 0 g in 0 1m m=2\nf1 0 f vs 3 m=2\nh1 h 0 vs 500\nre e 0 1k\nrg g 0 1k\nrf f 0 1k\nrh h 0 1k\n.op\n",
     {"v(e)": 2, "v(g)": 2, "v(f)": 6, "v(h)": 0.5, "i(e1)": -2e-3}, "own"),
    ("controlled sources by their words", "v1 in 0 1\nr1 in x 1k\nvs x 0 0\ne1 e 0 vcvs in 0 2\ne2 e2 0 in 0 gain=2\ne3 e3 0 vcvs in 0 gain=2\ng1 0 g vccs in 0 1m m=2\ng2 0 g2 vccs in 0 gain=1m m=2\n"
     "f1 0 f cccs vs 3 m=2\nf2 0 f2 vs gain=3\nh1 h 0 ccvs vs 500\nh2 h2 0 ccvs vs gain=500\nrg g 0 1k\nrg2 g2 0 1k\nrf f 0 1k\nrf2 f2 0 1k\n.op\n",
     {"v(e)": 2, "v(e2)": 2, "v(e3)": 2, "v(g)": 2, "v(g2)": 2, "v(f)": 6, "v(f2)": 3, "v(h)": 0.5, "v(h2)": 0.5}, "own"),
    ("formula sources", "v1 in 0 1\ne1 e 0 value={2*v(in)}\ne2 f 0 vol='3*v(in)'\ng1 0 g value={1m*v(in)}\ng2 0 h cur='2m*v(in)'\nb1 k 0 v=2*v(in) tc1=0.01 temp=127\nb2 0 l i=1m*v(in) m=2\n"
     "re e 0 1k\nrf f 0 1k\nrg g 0 1k\nrh h 0 1k\nrk k 0 1k\nrl l 0 1k\n.op\n", {"v(e)": 2, "v(f)": 3, "v(g)": 1, "v(h)": 2, "v(k)": 4, "v(l)": 2}),
    # Between the two levels the word decides, of an S. A W is open there whatever it says, as in ngspice 47.
    ("switches", "va a 0 1\nvc c 0 0.5\ns1 a 0 c 0 sm on\nvb b 0 1\ns2 b 0 c 0 sm off\n.model sm sw vt=0.5 vh=0.2 ron=1 roff=1k\n"
     "rc c 0 1k\nvd d 0 1\nw1 d 0 vc wm on\n.model wm csw it=-0.5m ih=0.2m ron=1 roff=1k\n.op\n", {"i(va)": -1, "i(vb)": -1e-3, "i(vd)": -1e-3}),
    ("current switch", "v1 a 0 1\ni1 0 c 2m\nvc c 0 0\nw1 a 0 vc wm\n.model wm csw it=1m ih=0.2m ron=1 roff=1k\n.op\n", {"i(v1)": -1}),
    # transistors and diodes: level 1 by hand, the others from ngspice 47
    ("diode", "va a 0 0.6\nd1 a 0 dm area=2\n.model dm d is=1e-14\n.op\n", {"i(va)": -2 * 1.187196e-4}),
    ("diode with a bare area", "va a 0 0.6\nd1 a 0 dm 2\n.model dm d is=1e-14\n.op\n", {"i(va)": -2 * 1.187196e-4}, "own"),
    ("diode by size", ".option scale=1u\nva a 0 0.6\nd1 a 0 dm w=1 l=5\n.model dm d level=3 is=1e-3\n.op\n", {"i(va)": -5.935982e-5}),
    # ngspice 47's numbers. Up to 9100cc19 circuit-spice took the second value for the area.
    ("bipolar ic= with a blank", "vc c 0 1\nvb b 0 0.7\nq1 c b 0 qm ic=0.7 2\n.model qm npn\n.op\n", {"i(vc)": -5.67035e-5}),
    ("jfet ic= with a blank", "vd d 0 1\nvg g 0 0\nj1 d g 0 jm ic=1 2\n.model jm njf\n.op\n", {"i(vd)": -3e-4}),
    ("mesfet ic= with a blank", "vd d 0 1\nvg g 0 0\nz1 d g 0 zm ic=1 2\n.model zm nmf level=1\n.op\n", {"i(vd)": -6.01852e-3}),
    ("start values of a mos", NMOS.format("ic=1,1,0", "level=1"), {"i(vd)": -2e-5}),
    ("start values of a bipolar", "vc c 0 1\nvb b 0 0.7\nq1 c b 0 qm ic=0.7,2\n.model qm npn\n.op\n", {"i(vc)": -5.67035e-5}),
    ("mos level 1", NMOS.format("m=2", "level=1"), {"i(vd)": -4e-5}),
    ("mos without a level", NMOS.format("", "vto=0.5"), {"i(vd)": -5e-6}),
    *[(f"mos level {n}", NMOS.format("", f"level={n}"), {"i(vd)": x}) for n, x in
      ((2, -2.071886e-5), (3, -2.071886e-5), (4, -2.038662e-12), (5, -2.177381e-5), (6, -7.5e-5), (8, -1.010001e-12), (49, -1.010001e-12),
       (14, -1.936145e-4), (54, -1.936145e-4), (55, -1.067467e-11), (56, -7.160207e-9))],
    # ngspice stops on the card's defaults; ESpice's own number, to see that the level is there.
    ("mos level 9", NMOS.format("", "level=9"), {"i(vd)": -2.071886e-5}, "own"),
    ("mos level 1040", NMOS.format("", "level=1040"), {"i(vd)": -2.014634e-4}, "own"),
    ("psp103va", NMOS.format("", "").replace(" nmos ", " psp103va type=1"), {"i(vd)": -2.014634e-4}, "own"),
    ("mos level 72", NMOS.format("", "level=72").replace("w=1u l=0.5u", "l=20n nfin=3").replace(" 1\n", " 0.7\n"), {"i(vd)": -7.208764e-5}, "own"),
    ("bsim4 sizes", NMOS.format("nf=2 sa=1 sb=1 sd=1", "level=54 version=4.8 kvth0=1e-9").replace("w=1u l=0.5u", "w=1 l=0.5") + ".option scale=1u\n", {"i(vd)": -1.895148e-4}, "own"),
    ("bsim4 warm", NMOS.format("dtemp=50", "level=54"), {"i(vd)": -1.653972e-4}, "own"),
    ("vdmos", "vd d 0 5\nvg g 0 5\nm1 d g 0 mm\n.model mm vdmos vto=2\n.op\n", {"i(vd)": -90}),
    *[(f"bipolar {t}", f"vc c 0 1\nvb b 0 0.7\nq1 c b 0 {s}qm\n.model qm {t}\n.op\n", {"i(vc)": x}) for t, s, x in
      (("npn", "", -5.670347e-5), ("npn level=2", "0 ", -5.670347e-5), ("npn level=4", "", -5.670022e-5), ("npn level=9", "", -5.670022e-5))],
    ("bipolar npn level=8", "vc c 0 1\nvb b 0 0.7\nq1 c b 0 qm\n.model qm npn level=8\n.op\n", {"i(vc)": -5.667525e-5}, "own"),  # HICUM 3.2.0
    ("bipolar area", "vc c 0 1\nvb b 0 0.7\nq1 c b 0 qm 2\n.model qm npn\n.op\n", {"i(vc)": -1.134069e-4}),
    *[(f"jfet level {n}", f"vd d 0 2\nvg g 0 -0.5\nj1 d g 0 jm {a}\n.model jm njf level={n}\n.op\n", {"i(vd)": x}) for n, a, x in ((1, "2", -4.5e-4), (2, "", -2.205142e-4))],
    *[(f"{t} level {n}", f"vd d 0 2\nvg g 0 -0.2\nz1 d g 0 zm {a}\n.model zm {t} level={n}\n.op\n", {"i(vd)": x}) for t, n, a, x in
      (("nmf", 1, "area=2", -1.051948e-2), ("nmf", 2, "w=20u l=1u", -1.824142e-3), ("nmf", 3, "", -1.123544e-2), ("nmf", 4, "", -1.850002e-3), ("nhfet", 5, "", -3.826448e-8), ("nhfet", 6, "", -1.182336e-8))],
    ("bins by the whole width", TWO_BINS, {"i(vd)": -6.179118e-5}),
    ("bins by a finger", TWO_BINS + ".option wnflag=1\n", {"i(vd)": -2.158843e-4}),
    # options and starts
    ("temperature", "v1 a 0 1\nr1 a 0 1k tc1=0.01\n.opt temp=127\n.opts tnom=77\n.op\n", {"i(v1)": -1e-3 / 1.5}),
    ("temp card", "v1 a 0 1\nr1 a 0 1k tc1=0.01\n.temp 127\n.op\n", {"i(v1)": -0.5e-3}),
    ("shunt", "i1 0 a 1m\nr1 a 0 1k\n.option gshunt=1m\n.op\n", {"v(a)": 0.5}, "own"),
    ("every option", "v1 a 0 1\nr1 a 0 1k\nc1 a 0 1n\n.option reltol=1e-4 abstol=1e-13 vntol=1e-7 gmin=1e-13 chgtol=1e-15 trtol=5 itl1=200 itl2=100 itl4=20 method=gear maxord=2 delmax=1n klu\n.tran 1n 10n\n", {"i(v1)": -1e-3}, "own"),
    ("ic", "v1 a 0 1\nr1 a b 1k\nc1 b 0 1n\n.ic v(b)=0.25\n.op\n.tran 0.1u 0.2u\n", {"v(b)": 1, "2:v(b)@0": 0.25, "2:v(b)": 0.385952}),
    ("ic and uic", "v1 a 0 1\nr1 a b 1k\nc1 b 0 1n\n.ic v(b)=0.25\n.tran 0.1u 0.2u uic\n", {"v(b)": 0.385952}),
    ("ic on a capacitor and a coil, uic", "v1 a 0 1\nr1 a b 1k\nc1 b 0 1n ic=0.25\nl1 a c 1m ic=0.25m\nr2 c 0 1k\n.tran 0.1u 0.2u uic\n", {"v(b)": 0.385952, "v(c)": 0.385952}),
    ("ic on an element, no uic", "v1 a 0 1\nr1 a b 1k\nc1 b 0 1n ic=0.25\n.tran 0.1u 0.2u\n", {"v(b)": 1}),
    ("nodeset", DIVIDER + ".nodeset v(b)=0.3\n.op\n", {"v(b)": 0.5}),
    # analyses
    ("dc", DIVIDER + ".dc v1 0 1 0.5\n.dc r1 1k 3k 1k\n.dc temp 0 50 25 v1 0 1 0.5\n", {"v(b)": 0.5, "2:v(b)": 0.25}, "own"),
    ("dc of a parameter", ".param rv=1k\nv1 a 0 1\nr1 a b 1k\nr2 b 0 {rv}\n.dc rv 1k 3k 1k v1 1 2 1\n", {"v(b)": 1.5}, "own"),
    ("ac", RC.format("dc 0 ac 1") + ".ac dec 5 1k 1meg\n.ac oct 2 250k 1meg\n.ac lin 3 0.5meg 1meg\n", {"v(b)": 0.5 - 0.5j, "2:v(b)": 0.5 - 0.5j, "3:v(b)": 0.5 - 0.5j}, "own"),
    ("tran from later", RC.format("sin(0 1 1meg)") + ".tran 10n 20u 19u 5n\n.meas tran top max v(b)\n", {"top": 0.707107}),
    ("noise", RC.format("dc 0 ac 1").replace("c1 b", "r2 b").replace("159.154943p", "1k") + ".noise v(b) v1 dec 5 1k 1meg\n", {"onoise_spectrum": 2.878895e-9, "inoise_spectrum": 5.757790e-9}),
    ("tf", DIVIDER + "vm b c 0\nr3 c 0 1k\n.tf v(b) v1\n.tf i(vm) v1\n", {"transfer_function": 1 / 3, "2:transfer_function": 1 / 3e3}, "own"),
    ("between two nodes", "v1 a 0 dc 0 ac 1\nr1 a b 1k\nr2 b 0 1k\n.noise v(a,b) v1 dec 1 1 10\n", {"onoise_spectrum": 2.878895e-9, "inoise_spectrum": 5.757790e-9}),
    ("transfer between two nodes", DIVIDER + ".tf v(a,b) v1\n", {"transfer_function": 0.5, "output_impedance_at_v(a,b)": 500}, "own"),
    ("sensitivity between two nodes", DIVIDER.replace("0 1k", "0 3k") + ".sens v(a,b)\n", {"r1": 1.875e-4, "r2": -6.25e-5}, "own"),
    ("periodic noise between two nodes", RC.format("dc 0 ac 1 sin(0 1 1meg)").replace("c1 b 0 159.154943p", "r2 b 0 1k") + ".hb 1meg 3\n.hbnoise v(a,b) v1 dec 1 1k 1meg\n.pnoise v(a,b) v1 dec 1 1k 1meg 1meg\n",
     {"2:onoise_spectrum": 2.878895e-9, "3:onoise_spectrum": 2.878895e-9}, "own"),
    ("transient noise between two nodes", "r1 a b 1k\nc1 a b 1p\nr2 b 0 1k\nc2 b 0 1p\n.tran 5p 3n\n.trannoise v(a,b) time=1n\n", {"onoise": 5.985972e-5}, "own"),
    ("sens", DIVIDER + ".sens v(b)\n", {"r1": -2.5e-4, "r2": 2.5e-4, "v1": 0.5}, "own"),
    ("pz", "v1 in 0 1\nr1 in a 20\nl1 a out 1u\nc1 out 0 1n\n.pz in 0 out 0 vol pz\n.pz v(out) v1\n", {"pole(1)": -1e7 - 3e7j, "2:pole(2)": -1e7 + 3e7j}, "own"),
    ("sp", "v1 in 0 portnum 1 z0 50\nr1 in 0 150\nr2 in out 50\nr3 out 0 150\nv2 out 0 portnum 2 z0 50\n.sp lin 1 1meg 1meg\n", {"s_1_1": 0.05, "s_2_1": 0.45, "z_1_1": 600 / 7}, "own"),
    ("four", "v1 a 0 sin(0 1 1k)\nr1 a 0 1k\n.tran 10u 2m\n.four 1k v(a)\n", {"v(a)@2.5e-4": 1}),
    ("four, a count of harmonics", "v1 a 0 sin(0 1 1k)\nv2 b a sin(0 0.1 12k)\nr1 b 0 1k\n.option reltol=1e-6\n.tran 1u 2m\n.four 1k v(b) 12\n", {"2:magnitude": 0.1, "2:harmonic": 12}, "own"),
    ("fft", "v1 a 0 sin(0 1 1k)\nv2 b a sin(0 1m 3k)\nr1 b 0 1k\n.tran 1u 10m\n.fft v(b) np=1024 window=rect start=0 stop=10m format=unorm freq=1k\n", {"thd_percent": 0.1}, "own"),
    ("pss", RC.format("sin(0 1 1meg)") + ".pss 1meg 1024\n", {"v(b)": -0.5}, "own"),
    ("hb and about it", RC.format("dc 0 ac 1 sin(0 1 1meg)") + ".hb 1meg 3\n.hbac dec 1 1k 1meg\n.hbnoise v(b) v1 dec 1 1k 1meg\n", {"v(b)@1e6": -0.5 - 0.5j, "2:v(b)_h0": 0.5 - 0.5j, "3:onoise_spectrum": 2.878895e-9}, "own"),
    # A tank of 1 uH and 1 nF beside a current of -g v + 4/3 g v^3, van der Pol's: 1 V at (1 - (g^2 L/C)/16) / (2 pi sqrt(LC)). The card has a guess.
    ("an oscillator by its harmonics", OSC + ".hb v(a) 5meg 5\n", {"2:frequency": 5.032607e6}, "own"),
    ("an oscillator by its period", OSC + ".pss v(a) 5meg 256\n", {"2:frequency": 5.032607e6}, "own"),
    ("hb by keys", RC.format("sin(0 1 1meg)") + ".hb tones=1meg nharms=3\n", {"v(b)@1e6": -0.5 - 0.5j}, "own"),
    # A conductance of 1 mS (1 + 0.8 sin wt) behind 1 kOhm, its harmonics solved by hand (25 of them).
    ("sidebands of a pumped conductance", PUMPED + ".pac 1meg lin 1 1k 1k 2\n.hbac lin 1 1k 1k 1meg 2\n.pnoise v(b) v1 lin 1 1k 1k 1meg\n",
     {"v(b)_h0": 0.5455447, "v(b)_h1": 0.1138618j, "v(b)_h-1": -0.1138618j, "v(b)_h2": -0.02376434, "2:v(b)_h0": 0.5455447, "2:v(b)_h1": 0.1138618j, "3:onoise_spectrum": 2.320071e-9}, "own"),
    ("pac and pnoise", RC.format("dc 0 ac 1 sin(0 1 1meg)") + ".pac 1meg dec 1 1k 1meg 1\n.pnoise v(b) v1 dec 1 1k 1meg 1meg\n", {"v(b)_h0": 0.5 - 0.5j, "2:onoise_spectrum": 2.878895e-9}, "own"),
    ("hbac and hbnoise with a tone", RC.format("dc 0 ac 1 sin(0 1 1meg)") + ".hbac dec 1 1k 1meg 1meg 3\n.hbnoise v(b) v1 dec 1 1k 1meg 1meg 3\n", {"v(b)_h0": 0.5 - 0.5j, "2:onoise_spectrum": 2.878895e-9}, "own"),
    ("poles alone", RC.format("1") + ".pz\n", {"pole(1)": -6.283185e6}, "own"),
    ("ac from 0", RC.format("dc 0 ac 1") + ".ac lin 2 0 1meg\n", {"v(b)": 0.5 - 0.5j}),
    ("gmindc", "v1 a 0 1\nd1 0 a dm\n.model dm d\n.option gmindc=1m\n.op\n", {"i(v1)": -1e-3}, "own"),
    ("trannoise", "r1 out 0 1k\nc1 out 0 1p\n.tran 5p 3n\n.trannoise v(out) time=1n\n", {"onoise": 5.985972e-5}, "own"),
    # steps and runs
    ("step list", ".param rv=1k\nv1 a 0 1\nr1 a b 1k\nr2 b 0 {rv}\n.step param rv list 1k 3k\n.op\n", {"v(b)": 0.5, "2:v(b)": 0.75}, "own"),
    ("step by a step", ".param rv=1k\nv1 a 0 1\nr1 a b 1k\nr2 b 0 {rv}\n.step rv 1k 3k 2k\n.step v1 1 2 1\n.op\n", {"2:v(b)": 1, "3:v(b)": 0.75}, "own"),
    ("step by decades", ".param rv=1k\nv1 a 0 1\nr1 a b 1k\nr2 b 0 {rv}\n.step dec param rv 1k 100k 1\n.op\n", {"3:v(b)": 100 / 101}, "own"),
    ("step of the temperature", "v1 a 0 1\nr1 a b 1k tc1=0.01\nr2 b 0 1k\n.temp 27 127\n.op\n", {"2:v(b)": 1 / 3}, "own"),
    ("monte carlo", "v1 a 0 1\nr1 a b {agauss(1k,0,1)}\nr2 b 0 1k\n.op\n.mc 3 seed=2 first=1\n", {"v(b)": 0.5}, "own"),
    # outputs
    ("saves", DIVIDER + ".save v(b) i(v1)\n.op\n", {"v(b)": 0.5, "i(v1)": -0.5e-3, "v(a)": None}),
    ("save by branch", DIVIDER + ".save b v1#branch\n.op\n", {"v(b)": 0.5, "i(v1)": -0.5e-3}, "own"),
    ("save inside a device", ".subckt s a b\nr1 a m 1k\nv9 m n 0\nm1 n a b b mm w=1u l=0.5u\n.ends\n.model mm nmos level=54\nv1 a 0 1\nx1 a 0 s\n.op\n.save v(x1.m) i(x1.v9) @x1.m1[id]\n",
     {"v(x1.m)": 0.8117023, "i(x1.v9)": 1.882977e-4, "@x1.m1[id]": 1.882977e-4}, "own"),
    ("prints", DIVIDER + ".op\n.print op v(b)\n.plot op v(b)\n.probe v(b)\n.csparam x=1\n.width out=80\n", {"v(b)": 0.5}, "own"),
    # By hand: b follows a with 100 ns; the ramp of 0.1 us from 1 us passes 0.5 at 1.05 us. m4 is ngspice 47's.
    ("measures", "v1 a 0 pulse(0 1 1u 0.1u 0.1u 2u 5u)\nr1 a b 1k\nc1 b 0 100p\n.tran 10n 12u\n.meas tran m1 trig v(a) val=0.5 rise=1 targ v(b) val=0.5 rise=1\n.meas tran m3 trig at=1u targ v(b) val=0.5 cross=2\n"
     ".meas tran m4 find v(b) when v(a)=0.5 rise=2\n.meas tran m5 find v(b) at=2u\n.meas tran m6 when v(b)=0.5 fall=1\n.meas tran m8 avg v(a) from=0 to=5u\n.meas tran m10 max v(b)\n.meas tran m11 min v(b) from=2.2u to=3u\n"
     ".meas tran m13 integ i(v1) from=0 to=5u\n.meas tran m14 param='m1*2'\n.meas tran m15 deriv v(b) at=1.3u\n.meas tran m16 max_at v(b)\n.meas tran m18 max par('v(a)*v(b)')\n",
     {"m1": 7.354e-8, "m3": 2.2235e-6, "m4": 0.1070884, "m5": 0.999922, "m6": 3.2235e-6, "m8": 0.42, "m10": 1, "m11": 1, "m13": 0, "m14": 1.4709e-7, "m15": 8.555e5, "m16": 3.1e-6, "m18": 1}, "own"),
    ("measures of ac and dc", "v1 a 0 dc 1 ac 1\nr1 a b 1k\nr2 b 0 1k\nc1 b 0 1n\n.dc v1 0 2 0.5\n.ac dec 10 1k 10meg\n.measure dc d1 find v(b) at=1\n.measure dc d2 when v(b)=0.6\n.measure ac a1 find vdb(b) at=1k\n.measure ac a6 max vm(b)\n",
     {"d1": 0.5, "d2": 1.2, "a1": -6.020643, "a6": 0.4999975}),
    # By hand: at the corner half of the voltage is at r1 and half at c1, 45 degrees to either side; the noise of 500 ohms.
    ("parts of a pair and of a current", RC.format("dc 0 ac 1") + ".ac dec 20 10k 100meg\n.meas ac x find vdb(a,b) at=1meg\n.meas ac p find vp(a,b) at=1meg\n.meas ac r find vr(a,b) at=1meg\n"
     ".meas ac m find vm(a,b) at=1meg\n.meas ac i find vi(a,b) at=1meg\n.meas ac y find idb(v1) at=1meg\n.meas ac u find ir(v1) at=1meg\n.meas ac w find ii(v1) at=1meg\n.meas ac z find im(v1) at=1meg\n.meas ac q find ip(v1) at=1meg\n",
     {"x": -3.0103, "p": 0.785398, "r": 0.5, "m": 0.707107, "i": 0.5, "y": -63.0103, "u": -5e-4, "w": -5e-4, "z": 7.07107e-4, "q": -2.356194}, "own"),
    ("a level that is a signal", "v1 a 0 pwl(0 0 1u 1)\nr1 a 0 1k\nv2 b 0 0.25\nr2 b 0 1k\n.tran 10n 1u\n.meas tran t when v(a)=v(b) cross=last\n.meas tran u when v(a)=par('2*v(b)')\n", {"t": 2.5e-7, "u": 5e-7}, "own"),
    ("a column of a noise", "v1 a 0 dc 0 ac 1\nr1 a b 1k\nr2 b 0 1k\n.noise v(b) v1 dec 1 1k 10k\n.save all onoise_spectrum\n.print noise onoise_spectrum\n", {"onoise_spectrum": 2.87787e-9}, "own"),
    # The loop starts without flux: 1 mA goes through both by their inductances, three to one.
    # A coil straight across a source that stands at 0 V at rest, as a transformer is: 1 V over 2 pi 1 MHz 1 uH.
    ("coil across a source", "v1 a 0 ac 1\nl1 a 0 1u\nr1 a 0 1k\n.ac lin 1 1meg 1meg\n", {"i(l1)": -0.15915494j}),
    ("coils side by side", "v1 a 0 1\nr1 a b 1k\nl1 b 0 1u\nl2 b 0 3u\n.op\n", {"i(l1)": 0.75e-3, "i(l2)": 0.25e-3}),
    ("ac= of a source", "v1 a 0 dc 1 ac=2\nr1 a 0 1k\ni1 0 b dc 0 ac=3\nr2 b 0 1k\n.ac lin 1 1k 1k\n", {"v(a)": 2, "v(b)": 3000}),
    # topology: solved, with a warning
    ("island", "v1 a 0 1\nc1 a b 1n\nc2 b 0 3n\n.op\n", {"v(b)": 0.25}),
    # expressions in .param
    *[(f".param {e}", PARAM.format(e), {"v(a)": x}) for e, x in
      (("(-2)**3", 8), ("(-2)^2", 4), ("-2**2", -4), ("2**3**2", 64), ("2**-1", 0.5), ("1-(-2)**3", -7), ("10%3", 1), ("-10%3", -1), ("10\\3", 3), ("(-10)\\3", 3), ("-10\\3", -3), ("pow(-2,3)", -8),
       ("pwr(-2,3)", 8), ("int(-2.7)", -2), ("nint(2.5)", 2), ("nint(3.5)", 4), ("floor(-2.5)", -3), ("ceil(-2.5)", -2), ("sgn(-3)", -1), ("sqr(-3)", 9), ("abs(-3)", 3), ("ln(2)", 0.6931472), ("log(2)", 0.6931472),
       ("log10(100)", 2), ("min(1,2)+max(1,2)", 3), ("atan(1)", 0.7853982), ("asinh(1)", 0.8813736), ("acosh(2)", 1.316958), ("atanh(0.5)", 0.5493061), ("sinh(1)", 1.175201), ("cosh(1)", 1.543081), ("tanh(1)", 0.7615942),
       ("asin(0.5)", 0.5235988), ("acos(0.5)", 1.047198), ("tan(0.5)", 0.5463025), ("exp(1)+sqrt(2)+sin(1)+cos(1)", 5.514269), ("ternary_fcn(1,2,3)", 2), ("1<>2", 1), ("1!=1", 0), ("!0", 1), ("1&&0||1", 1),
       ("0?1:0?2:3", 3), ("8/4/2", 1), ("2-3-4", -5), ("1<2==1", 1))],
    # A minus is of the power behind it wherever it stands; ngspice's .param has 5 here, SPRack's ngspice says so.
    ("a sign after an operator", PARAM.format("1+-2**2"), {"v(a)": -3}, "own"),
    (".param temper", PARAM.format("temper"), {"v(a)": 27}, "own"),
    ("nominal of a draw", PARAM.format("agauss(1,2,3)+gauss(1,2,3)+aunif(1,2)+unif(1,2)+limit(5,1)"), {"v(a)": 9}, "own"),
    # expressions of the circuit
    *[(f"formula {e} at {x}", FORMULA.format(x, e), {"v(a)": y}) for e, x, y in
      (("v(c)**2", -1.5, 2.25), ("v(c)^3", 2.5, 15.625), ("pwr(v(c),2)", -1.5, -2.25), ("pwr(v(c),0.5)", -1.5, -1.224745), ("2**v(c)", 2.5, 5.656854), ("-v(c)**2", -1.5, -2.25),
       ("sgn(v(c))", -1.5, -1), ("abs(v(c))", -1.5, 1.5), ("floor(v(c))", -1.5, -2), ("ceil(v(c))", 2.5, 3), ("sqrt(abs(v(c)))", -1.5, 1.224745), ("atan(v(c))", 2.5, 1.19029), ("asinh(v(c))", 2.5, 1.647231), ("tanh(v(c))", 2.5, 0.9866143),
       ("exp(v(c))", -1.5, 0.2231302), ("ln(abs(v(c)))", 2.5, 0.9162907), ("log10(abs(v(c)))", 2.5, 0.39794), ("min(v(c),1)+max(v(c),1)", 2.5, 3.5), ("v(c)>0?1:2", -1.5, 2), ("v(c)>0&&v(c)<3", 2.5, 1), ("!v(c)", 2.5, 0),
       ("temper*v(c)", 2.5, 67.5), ("v(c)*k", 2.5, 7.5), ("v(c)/(1+v(c))", 2.5, 0.7142857), ("v(c)==2", 2.5, 0))],
    ("formula sqr", FORMULA.format(-1.5, "sqr(v(c))"), {"v(a)": 2.25}, "own"),
    # The sign of a negative base: kept, as in ngspice 47; SPRack's ngspice is 45, which drops it.
    # Numbers alone in a formula go by the formula's rules.
    ("formula of numbers", FORMULA.format(1, "pwr(-2,3)*v(c)"), {"v(a)": -8}, "own"),
    ("formula with a sign", FORMULA.format(-1.5, "2*-v(c)**2"), {"v(a)": -4.5}),
    # Currents: 1 mA leaves v1 into r1, so i(v1) is -1 mA; e1 gives 2 V into 1 kohm, a coil carries 1 mA.
    ("current in a formula", "v1 a 0 1\nr1 a 0 1k\nb1 b 0 v='2k*i(v1)'\nr2 b 0 1k\n.op\n", {"v(b)": -2}),
    ("currents of E and L", "v1 a 0 1\ne1 c 0 a 0 2\nr1 c 0 1k\nr3 a d 1k\nl1 d 0 1n\nb1 b 0 v='1k*i(e1)+3k*i(l1)'\nr2 b 0 1k\n.op\n", {"v(b)": 1}, "own"),
    ("current in a subcircuit", ".subckt s a b\nv1 a c 0\nr1 c 0 1k\nb1 b 0 v='2k*i(v1)'\n.ends\nvv a 0 1\nx1 a b s\nr2 b 0 1k\n.op\n", {"v(b)": 2}),
    ("tce", "v1 a 0 1\nr1 a 0 1k tce=1 temp=127\n.op\n", {"i(v1)": -1e-3 / 1.01**100}),
    ("tce of a model", "v1 a 0 1\nr1 a 0 1k rm temp=127\n.model rm r(tce=1)\n.op\n", {"i(v1)": -1e-3 / 1.01**100}),
    ("condition of a call", ".subckt s a b k=1\n.if (k==1)\nr1 a b 1k\n.else\nr1 a b 2k\n.endif\n.ends\nv1 a 0 1\nx1 a 0 s k=2\nx2 a 0 s\n.op\n", {"i(v1)": -1.5e-3}),
    # At 0 V, where Newton begins, its exponential is e^2000: infinite, with the slope 0.
    ("steep logistic", "vg g 0 5\nb1 o 0 v='1/(1+exp(1000*(2-v(g))))'\nr1 o 0 1k\n.op\n", {"v(o)": 1}),
    # 1 + 2 a + 3 b + a b / 2 at a = 2, b = 3; the table on its second line, far from a corner.
    ("poly", "va a 0 2\nvb b 0 3\ne1 y 0 poly(2) a 0 b 0 1 2 3 0 0.5\nr1 y 0 1k\ng1 0 z poly(1) a 0 0 1m 1m\nr2 z 0 1k\n.op\n", {"v(y)": 17, "v(z)": 6}),
    ("poly of currents", "va a 0 2\nra a 0 1k\nvb b 0 1\nrb b 0 1k\nf1 0 y poly(1) va 0 1 100\nr1 y 0 1k\nh1 z 0 poly(2) va vb 0 1k 2k\nr2 z 0 1k\n.op\n", {"v(y)": -1.6, "v(z)": -4}),
    ("table", "va a 0 2\ne1 y 0 table {v(a)} = (0,0) (1,2) (4,3)\nr1 y 0 1k\ng1 0 z table {v(a)} = (0,0) (1,2m) (4,3m)\nr2 z 0 1k\n.op\n", {"v(y)": 7 / 3, "v(z)": 7 / 3}),
    # ngspice 45 with the modules of IHP's kit: 2 V over 10 squares and two ends at 85 degrees; the varactor's gate at -1 V, in amperes.
    ("r3_cmc", "va a 0 2 ac 1\nvc c 0 0\nn1 a c 0 t r w=1u l=10u a1=4p a2=4p p1=8u p2=8u c1=1 c2=1\n.temp 85\n"
     ".model r r3_cmc rsh=100 xw=0.02 xl=0.01 rc=20 ca=1e-15 cp=2e-16 tc1=1e-3 tc2=1e-6 ecrit=2 dfinf=0.05 dp=2 gth0=1e-6 cth0=1e-12\n.op\n", {"i(va)": -1.126938932e-3}, "own"),
    ("mosvar", "vb g 0 -1 ac 1\nn1 g bi 0 c w=5u l=0.5u m=2\n.temp 85\n.model c mosvar level=1000 lmin=0.1u lmax=10u wmin=0.1u wmax=100u vfbo=-0.04 nsubo=3.8e23 rshs=700 rend=4e-4\n"
     "+uac=0.06 cfrl=1e-9 toxo=2.2n rshg=5 rpv=1e-11 swigate=1 lov=2e-8 iginvlw=1e6 igovw=1e6\n.ac lin 1 1g 1g\n", {"i(vb)": -1.77725794e-7 - 7.47268044e-5j}, "own"),
    ("N of a transistor", "vd d 0 1\nve e 0 1\nvg g 0 1\nn1 d g 0 0 nn w=1u l=0.13u\nm1 e g 0 0 nn w=1u l=0.13u\n.model nn psp103va type=1\nb1 z 0 v='i(vd)/i(ve)'\nr1 z 0 1k\n.op\n", {"v(z)": 1}, "own"),
    # Kelvins are RTH times all the power it takes: 1 kohm, of the two sources' currents.
    ("hicum's temperature", "vc c 0 1\nvb b 0 0.75\nn1 c b 0 0 t qm\n.model qm npn level=8 flcomp=2.4 c10=2e-32 qp0=2e-14 t0=5p ibeis=1e-19 mbei=1 rth=1k flsh=2\nb1 z 0 v='v(t)/(1k*(0-i(vc)*v(c)-i(vb)*v(b)))'\nr1 z 0 1k\n.op\n", {"v(z)": 1}, "own"),
    ("a module's loading lines", ".control\npre_osdi ./r3_cmc.osdi\n.endc\nv1 a 0 1\nr1 a 0 1k\n.op\n", {"i(v1)": -1e-3}),
    ("formula cube", FORMULA.format(-1.5, "v(c)**3"), {"v(a)": -3.375}, "own"),
    ("formula pow", FORMULA.format(-1.5, "pow(v(c),3)"), {"v(a)": -3.375}, "own"),
]

# (name, dialect, deck, {what: value}): said otherwise in ESpice.
TRANSLATED = [
    # Run in ngspice 47: 1.85 mA. Each call answers for itself, by its values and the defaults.
    ("conditions of a call", "ngspice", ".param corner=1\n.subckt s a b k=1\n.if (corner==1)\nr0 a b 10k\n.else\nr0 a b 20k\n.endif\n.if (k==1)\nr1 a b 1k\n.else\nr1 a b 2k\n.endif\n.ends\n"
     ".subckt t a b k=1\n.if (k==1)\nr1 a b 1k\n.elseif (k==2)\nr1 a m 1k\nr2 m b 3k\n.endif\n.ends\nv1 a 0 1\nx1 a 0 s k=2\nx2 a 0 t k=2\nx3 a 0 t\n.op\n", {"i(v1)": -1.85e-3}),
    ("hicum's temperature on a Q", "ngspice", "vc c 0 1\nvb b 0 0.75\nq1 c b 0 0 t qm\n.model qm npn level=8 flcomp=2.4 c10=2e-32 qp0=2e-14 t0=5p ibeis=1e-19 mbei=1 rth=1k flsh=2\nb1 z 0 v='v(t)/(1k*(0-i(vc)*v(c)-i(vb)*v(b)))'\nr1 z 0 1k\n.op\n", {"v(z)": 1}),
    # One coefficient of one input is HSPICE's slope: 5 times 2 V. In ESpice it is a constant.
    ("hspice's one coefficient", "hspice", "va a 0 2\ne1 y 0 poly(1) a 0 5\nr1 y 0 1k\n.op\n", {"v(y)": 10}),
    ("a T of LTspice", "ltspice", LINE.format("AC 1", "T1 a 0 b 0 Td=5n Z0=50") + ".ac lin 1 50meg 50meg\n", {"v(b)": -0.5j}),
    ("a Y that says it does not leak", "ngspice", LINE.format("1", "y1 a 0 b 0 lm") + ".model lm txl r=10 l=250n g=0 c=100p length=2\n.op\n", {"v(b)": 50 / 120}),
    ("ngspice's sign of a number", "ngspice", PARAM.format("1+-2**2"), {"v(a)": 5}),
    ("ngspice's sign of an exponent", "ngspice", ".param x=3\n" + PARAM.format("1+-x**2"), {"v(a)": 1 + 1 / 9}),
    ("order six", "ngspice", RC.format("sin(0 1 1meg)") + ".option method=gear maxord=6\n.tran 10n 20u\n.meas tran top max v(b) from=15u\n", {"top": 0.707107}),
    ("a power of two volts", "ngspice", "v1 a 0 1.5\nv2 b 0 3\nb1 c 0 v=v(a)^v(b)\nr1 c 0 1k\nb2 d 0 v=pow(v(b)-3,v(a))\nr2 d 0 1k\nb3 e 0 v=2^v(a)\nr3 e 0 1k\n.op\n", {"v(c)": 3.375, "v(d)": 0, "v(e)": 2.828427}),
    ("a polynomial is a formula", "ngspice", "v1 a 0 2\ne1 b 0 poly(1) a 0 1 2 3\nr1 b 0 1k\n.op\n", {"v(b)": 17}),
    ("step functions", "ngspice", "v9 c 0 2.5\nb1 a 0 v='u(v(c))+uramp(v(c)-1)+10*limit(v(c),0,1)'\nr1 a 0 1k\n.op\n", {"v(a)": 12.5}),
    ("rounding", "xyce", "v9 c 0 -2.7\nb1 a 0 v={int(v(c))}\nr1 a 0 1k\n.op\n", {"v(a)": -2}),
    ("a table is a formula", "ngspice", "v1 a 0 1.5\ne1 b 0 table {v(a)} = (0,0) (1,3) (2,4)\nr1 b 0 1k\n.op\n", {"v(b)": 3.5}),
    ("a pole of a current", "ngspice", "i1 0 b 1\nr1 b 0 1k\nc1 b 0 1n\n.pz 0 b b 0 cur pol\n", {"pole(1)": -1e6}),
    # HSPICE measures its devices at 25 degrees.
    ("a list of temperatures", "hspice", "v1 a 0 1\nr1 a b 1k tc1=0.01\nr2 b 0 1k\n.temp 25 125\n.op\n", {"v(b)": 0.5, "2:v(b)": 1 / 3}),
    ("a pulse of two values", "ngspice", SOURCE.format("pulse(0 1)"), {"q": 9.95e-6}),
    ("a pulse without its edges", "ngspice", SOURCE.format("pulse(0 1 1u)"), {"q": 8.95e-6}),
    ("a control script's lines", "ngspice", DIVIDER + ".control\nop\nrun\n.endc\n", {"v(b)": 0.5}),
    ("a control script's loop", "ngspice", DIVIDER + ".control\nforeach r 1k 2k 3k\nalter r2 = $r\nop\nprint v(b)\nend\n.endc\n", {"v(b)": 0.5, "2:v(b)": 2 / 3, "3:v(b)": 0.75}),
    ("a control script's loops in each other", "ngspice", ".param k=1k\nv1 a 0 1\nr1 a b {k} tc1=0.01\nr2 b 0 1k tc1=0\n.control\nforeach t 27 127\nforeach v 1 2\nset temp = $t\nalter v1 dc = $v\nop\nend\nend\n.endc\n",
     {"v(b)": 0.5, "2:v(b)": 1, "3:v(b)": 1 / 3, "4:v(b)": 2 / 3}),
    ("a control script's formulas", "ngspice", RC.format("dc 0 ac 2") + ".control\nac dec 20 10k 100meg\nlet g = db(v(b)/v(a))\nlet lag = 180/pi*ph(v(b))\nmeas ac top max g\nlet half = top-3.0103\n"
     "meas ac f when g=half\nmeas ac l find lag at=f\nlet margin = 180 + l\nprint margin\nlet start = g[0]\nprint start\n.endc\n", {"f": 1e6, "l": -45, "margin": 135, "start": -4.3427e-4}),
    ("a control script's values inside a device", "ngspice", NMOS.replace(".op\n", "").format("", "level=54") + ".control\nop\nprint @m1[gm] @m1[id] @vd[i]\n.endc\n", {"i(vd)": -1.936145e-4, "@m1[id]": 1.936145e-4}),
    ("a longest step", "hspice", "v1 a 0 sin(0 1 1meg)\nr1 a 0 1k\n.option delmax=10n\n.tran 0.1u 1u\n", {"v(a)@2.5e-7": 1}),
    ("an exponential from 0", "xyce", "v1 a 0 exp(0 1 0 1u 5u 1u)\nr1 a 0 1k\n.tran 0.1u 10u\n", {"v(a)@1e-6": 0.632121}),
    ("a hold of 25 degrees", "hspice", "v1 a 0 1\nr1 a 0 1k tc1=0.01\n.temp 35\n.op\n", {"i(v1)": -1e-3 / 1.1}),
    ("a run's number", "hspice", "v1 a 0 1\nr1 a b 1k\nr2 b 0 1k\n.op\n.dc v1 1 1 1 sweep monte=3\n", None),
]

# (name, dialect it is read in, deck, a word of circuit-spice's refusal, a word of what SPRack says of it: an error, but
# of a current in a formula, of an ic= under UIC and of a current into an island, a warning).
REFUSED = [
    # NOT YET lines: when one of these is no longer refused, turn the grammar's line on.
    ("P lines", "ngspice", "v1 a 0 1\np1 a b 0 c d 0 lm\nr1 c 0 50\nr2 d 0 50\nr3 b 0 50\n.model lm cpl r=1 0 1 l=1n 0 1n c=1p 0 1p g=0 0 0 length=1\n.op\n", "refused", "no coupled lines"),
    ("two T side by side", "ngspice", "v1 a 0 1\nt1 a 0 b 0 z0=50 td=1n m=2\nr1 b 0 50\n.op\n", "refused", "m=2"),
    ("the poles of a T", "ngspice", LINE.format("1", "t1 a 0 b 0 z0=50 td=1n") + ".pz s 0 b 0 vol pz\n", "NOT COMPLETE", "a line's delay"),
    ("the period of a T", "espice", LINE.format("sin(0 1 1meg)", "t1 a 0 b 0 z0=50 td=1n") + ".pss 1meg 64\n", "NOT COMPLETE", "a line's delay"),
    ("O that leaks", "ngspice", "v1 a 0 1\no1 a 0 b 0 lm\nr1 b 0 50\n.model lm ltra r=1 l=1n g=1m c=1p len=1\n.op\n", "leaks", "leaks"),
    ("Y that leaks", "ngspice", "v1 a 0 1\ny1 a 0 b 0 lm\nr1 b 0 50\n.model lm txl r=1 l=1n g=1m c=1p length=1\n.op\n", "leaks", "leaks"),
    ("O without a coil", "ngspice", "v1 a 0 1\no1 a 0 b 0 lm\nr1 b 0 50\n.model lm ltra r=1 l=0 c=1p len=1\n.op\n", "urc", "urc"),
    ("bsimsoi", "ngspice", NMOS.format("", "level=10"), "no model", "no build of the engine"),
    ("hisimhv", "ngspice", NMOS.format("", "level=73"), "no model", "no build of the engine"),
    ("bsimbulk", "hspice", NMOS.format("", "level=77"), "no model", "no build of the engine"),
    ("b3soipd", "ngspice", NMOS.format("", "level=57"), "level 57", "partially depleted"),
    # what it does not have
    ("N device", "ngspice", "v1 a 0 1\nn1 a 0 mm\n.model mm mymod\n.op\n", "no type of a model", "compiled into it"),
    ("A device", "ngspice", "v1 a 0 1\na1 a b mm\n.model mm gain\nr1 b 0 1\n.op\n", "refused", "code models"),
    ("laplace", "hspice", "v1 a 0 1\ne1 b 0 laplace a 0 1 / 1 1e-6\nr1 b 0 1k\n.op\n", "laplace", "form = laplace"),
    ("current of a resistor", "ngspice", "v1 a 0 1\nr1 a 0 1k\nb1 b 0 v='2*i(r1)'\nr2 b 0 1k\n.op\n", "no V, E, H, L or B", None),
    ("a second node left blank", "ngspice", "v1 a 0 1\nr1 a b 1k\nr2 b 0 1k\nb1 c 0 v='v(b,)'\nr3 c 0 1k\n.op\n", "a node or two", None),
    ("time in a formula", "ngspice", "b1 b 0 v='time'\nr2 b 0 1k\n.tran 1n 10n\n", "time", "time"),
    ("sffm", "ngspice", SOURCE.format("sffm(0 1 1k 5 1meg)"), "sffm", "PULSE, SIN, EXP and PWL"),
    ("am", "ngspice", SOURCE.format("am(1 0 1k 1meg 0)"), "am", "PULSE, SIN, EXP and PWL"),
    ("trnoise", "ngspice", SOURCE.format("trnoise(1 1n 0 0)"), "trnoise", "PULSE, SIN, EXP and PWL"),
    ("repeating pwl", "ngspice", SOURCE.format("pwl(0 0 1u 1 2u 0) r=0"), "repeats", "does not repeat"),
    ("counted pulse", "ngspice", SOURCE.format("pulse(0 1 1u 0.1u 0.1u 1u 3u 2)"), "number of periods", "number of periods"),
    ("ac value of a resistor", "ngspice", "v1 a 0 1\nr1 a 0 1k ac=2k\n.op\n", "small signals", "ac"),
    ("thermal node", "ngspice", "vc c 0 1\nvb b 0 0.7\nq1 c b 0 0 tj qm\nrt tj 0 1k\n.model qm npn level=4\n.op\n", "more nodes", "temperature as a node"),
    ("disto", "ngspice", "v1 a 0 1 distof1 1\nr1 a 0 1k\n.disto dec 1 1 10\n", ".disto", ".disto"),
    ("stb", "xyce", "v1 a 0 1\nr1 a 0 1k\n.op\n.stb v1 dec 1 1 10\n", ".stb", ""),
    ("order one", "ngspice", RC.format("1") + ".option maxord=1\n.tran 1n 10n\n", "order", "euler"),
    ("tolerance of 0", "ngspice", DIVIDER + ".option abstol=0\n.op\n", "out of its range", "tolerance of 0"),
    ("negative resistance", "ngspice", "i1 0 a 1m\nr1 a 0 -1k\nr2 a 0 500\n.op\n", "positive resistance", "negative resistance"),
    ("alter", "hspice", DIVIDER + ".op\n.alter\nr1 a b 2k\n", ".alter", None),
    ("dcmatch", "hspice", DIVIDER + ".op\n.dcmatch v(b)\n", ".dcmatch", "mismatch"),
    ("dc by decades", "hspice", DIVIDER + ".dc v1 dec 10 1 10\n", "refused", "by a step"),
    ("window", "hspice", "v1 a 0 sin(0 1 1k)\nr1 a 0 1k\n.tran 1u 10m\n.fft v(a) np=64 window=gauss\n", "window", "window"),
    ("two tones", "hspice", RC.format("sin(0 1 1meg)") + ".hb tones=1meg 1.1meg nharms=3 3\n", "refused", "one tone"),
    ("sens by nothing", "ngspice", "b1 a 0 v=1\nb2 a 0 i='1m*v(a)'\n.sens v(a)\n", "can be varied", None),
    ("softplus past 709", "ngspice", "vg g 0 5\nb1 o 0 v='ln(1+exp(1000*(v(g)-2)))'\nr1 o 0 1k\n.op\n", "NOT COMPLETE", None),
    ("two of one name", "espice", DIVIDER + "r1 b 0 1k\n.op\n", "is there already", None),
    ("loop of sources", "ngspice", "v1 a 0 1\nv2 a 0 1\nr1 a 0 1k\n.op\n", "NOT COMPLETE", "NOT COMPLETE"),
    ("current into an island", "ngspice", "i1 0 b 1m\nc2 b 0 1n\n.op\n", "NOT COMPLETE", "NOT COMPLETE"),
    ("two currents that do not balance", "ngspice", "i1 0 a 1m\ni2 a b 2m\nr1 b 0 1k\nc1 a 0 1p\n.op\n", "NOT COMPLETE", "NOT COMPLETE"),
    ("diode rsw", "ngspice", "va a 0 1\nd1 a 0 dm\n.model dm d rsw=1\n.op\n", "rsw", "RSW"),
    ("bsim3 nqsmod", "ngspice", NMOS.format("", "level=8 nqsmod=1"), "nqsmod", "NQSMOD"),
    ("ic under uic", "ngspice", "v1 a 0 1\nr1 a b 1k\nd1 b 0 dm ic=0.25\n.model dm d cjo=1n\n.tran 0.1u 0.2u uic\n", "under 'uic'", "refuses an ic="),
]

# What the engine still gets wrong, by its row and how it is run: expected to fail, and a failure when it holds.
KNOWN = {}


def run(text, there):
    """(status, what it said, measurements, plots) of one deck."""
    raw = os.path.join(there, "out.raw")
    if os.path.exists(raw):
        os.remove(raw)
    with open(os.path.join(there, "deck.sp"), "w", encoding="utf-8") as f:
        f.write(text)
    try:
        p = subprocess.run([PROGRAM, "deck.sp", "out=out.raw", "format=raw"], cwd=there, capture_output=True, text=True, timeout=20, stdin=subprocess.DEVNULL)
    except subprocess.TimeoutExpired:
        return "none", "no end in 20 s", {}, []
    found = {m[1]: float(m[2]) for m in re.finditer(r"^(\S+)\s+=\s+(\S+)", p.stdout, re.M)}
    return p.returncode, p.stdout + p.stderr, found, plots_of(raw) if os.path.exists(raw) else []


def plots_of(path):
    """The plots of a binary raw file, each its columns by name and, under None, its axis."""
    with open(path, "rb") as f:
        data = f.read()
    plots, at = [], 0
    while (at := data.find(b"Plotname:", at)) >= 0:
        start = data.index(b"Binary:\n", at) + 8
        head = data[at:start].decode()
        names = [line.split("\t")[2].lower() for line in head.splitlines() if line.startswith("\t")]
        parts = 2 if re.search(r"Flags:.*complex", head) else 1
        width, rows = parts * len(names), int(re.search(r"No. Points:\s*(\d+)", head)[1])
        at = start + 8 * width * rows
        x = struct.unpack(f"<{width * rows}d", data[start:at])
        columns = [[complex(*x[k:k + 2]) if parts == 2 else x[k] for k in range(parts * c, len(x), width)] for c in range(len(names))]
        plots.append({None: columns[0], **dict(zip(names, columns))})
    return plots


def value(what, found, plots):
    if what in found:
        return found[what]
    m = re.fullmatch(r"(?:(\d+):)?([^@]+|@[^@]+)(?:@(.+))?", what)
    for plot in plots[int(m[1]) - 1:][:1] if m[1] else plots:
        ys, xs = plot.get(m[2]), [abs(x) for x in plot[None]]
        if not ys or not m[3]:
            if ys:
                return ys[-1]
            continue
        x = float(m[3])
        k = min(max(sum(1 for t in xs if t <= x), 1), len(xs) - 1)
        return ys[k - 1] + (x - xs[k - 1]) / (xs[k] - xs[k - 1]) * (ys[k] - ys[k - 1])
    return None


def wrong(text, want, there):
    """What a deck's run has other than it should."""
    status, said, found, plots = run(text, there)
    if status:
        return [f"status {status}: {' '.join(said.split())[-300:]}"]
    bad = []
    for what, x in want.items():
        y = value(what, found, plots)
        if (x is None) != (y is None) or x is not None and abs(y - x) > 2e-3 * abs(x) + (1e-6 if x == 0 else 0):
            bad.append(f"{what} is {y}, and not {x}")
    return bad


def written(text, frm):
    """The deck as SPRack writes it for ESpice, its errors, and all it says."""
    out = sprack.translate(text, frm=frm, to="espice", strict=False)
    return str(out), [e.message for e in out.report.errors], [e.message for e in out.report]


def main(words):
    global PROGRAM
    PROGRAM = os.environ.get("SPRACK_CIRCUIT_SPICE") or shutil.which("circuit-spice")
    if not PROGRAM:
        print("skip  tests/espice.py (no circuit-spice: put it on PATH or set $SPRACK_CIRCUIT_SPICE)")
        return 0
    loud = "-v" in words
    words = [w for w in words if w != "-v"]
    ran, failed, began = 0, 0, time.monotonic()

    def held(name, how, text, bad):
        nonlocal ran, failed
        ran += 1
        row = f"{name} [{how}]"
        if row in KNOWN:
            bad = [] if bad else [f"holds now, so take it out of KNOWN: {KNOWN[row]}"]
        failed += bool(bad)
        if bad or loud:
            print(f"{'FAIL' if bad else 'ok  '}  {row}" + "".join(f"\n        {b}" for b in bad) + (f"\n{text}" if bad else ""))

    with tempfile.TemporaryDirectory(prefix="sprack-espice-") as there:
        with open(os.path.join(there, "a.inc"), "w", encoding="utf-8") as f:
            f.write(".param q=2k\n")
        with open(os.path.join(there, "l.lib"), "w", encoding="utf-8") as f:
            f.write(".lib fast\n.param q=3k\n.endl fast\n.lib slow\n.include \"missing.inc\"\n.endl slow\n")
        chosen = lambda name: not words or any(w in name for w in words)
        for name, body, want, *own in ANSWERS:
            if not chosen(name):
                continue
            deck = f"{name}\n{body.replace('{dir}', there)}.end\n"
            held(name, "as written", deck, wrong(deck, want, there))
            for frm in [] if not sprack else ["espice"] if own else ["espice", "ngspice"]:
                text, errors, _ = written(deck, frm)
                held(name, f"from {frm}", text, errors or wrong(text, want, there))
        for name, frm, body, want in TRANSLATED:
            if chosen(name) and sprack:
                text, errors, _ = written(f"{name}\n{body}.end\n", frm)
                held(name, f"from {frm}", text, errors or wrong(text, want or {}, there))
        for name, frm, body, word, reason in REFUSED:
            if not chosen(name):
                continue
            deck = f"{name}\n{body}.end\n"
            status, said, _, _ = run(deck, there)
            held(name, "refused by the program", deck, [] if status and word in said else [f"status {status}, and no {word!r} in: {' '.join(said.split())[-300:]}"])
            if reason is not None and sprack:
                text, _, all_said = written(deck, frm)
                held(name, "refused by SPRack", text, [] if any(reason in e for e in all_said) else [f"nothing with {reason!r}: {all_said}"])
    print(f"{ran} runs, {failed} failures, {time.monotonic() - began:.0f} s")
    return failed > 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
