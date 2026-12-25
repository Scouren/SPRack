"""Schematic research in Python: amplifiers described once, measured in a simulator and drawn by cktImg.

    python docs/examples/amplifiers.py [pdk] [simulator] [out-dir]        (sky130A, ngspice, .)

Each amplifier is a function that puts transistors in a circuit. The same function makes the netlist that is
simulated, on whichever open PDK and in whichever simulator, and the schematic: `Circuit.draw` hands it to cktImg
(its package `cktimg` must be importable), which places and routes it. No coordinate is given anywhere; the `hint`
lines say what the netlist cannot: which devices match and which belong together.

ngspice reads all of sky130's models for each run, most of a minute; Xyce and VACASK take a second.
"""
import math
import os
import sys

import sprack


def five_transistor(c, l):
    """A differential pair with a mirror load."""
    c.nmos("M1", "x", "inp", "tail", 0, w="4u", l=l)
    c.nmos("M2", "out", "inn", "tail", 0, w="4u", l=l)
    c.pmos("M3", "x", "x", "vdd", "vdd", w="4u", l=l)
    c.pmos("M4", "out", "x", "vdd", "vdd", w="4u", l=l)
    c.nmos("M5", "tail", "vb", 0, 0, w="4u", l=l)
    c.hint("match", "M1", "M2")
    c.hint("match", "M3", "M4")


def two_stage(c, l):
    """The same, a common-source stage after it, compensated around that."""
    c.nmos("M1", "x", "inn", "tail", 0, w="4u", l=l)
    c.nmos("M2", "y", "inp", "tail", 0, w="4u", l=l)
    c.pmos("M3", "x", "x", "vdd", "vdd", w="4u", l=l)
    c.pmos("M4", "y", "x", "vdd", "vdd", w="4u", l=l)
    c.nmos("M5", "tail", "vb", 0, 0, w="4u", l=l)
    c.pmos("M6", "out", "y", "vdd", "vdd", w="16u", l=l)
    c.nmos("M7", "out", "vb", 0, 0, w="8u", l=l)
    c.R("z", "y", "z", "5k")
    c.C("c", "z", "out", "500f")
    c.hint("stage", "in", ":", "M1", "M2", "M3", "M4", "M5")
    c.hint("stage", "out", ":", "M6", "M7", "Rz", "Cc")
    c.hint("match", "M1", "M2")
    c.hint("match", "M3", "M4")


def measured(amplifier, pdk, l, simulator):
    """(gain in dB, unity-gain frequency in Hz, supply current in A) of the amplifier into 1 pF."""
    c = sprack.Circuit(amplifier.__name__, pdk=pdk)
    amplifier(c, l)
    c.V("dd", "vdd", 0, pdk.vdd)
    c.V("in", "inp", 0, pdk.vdd / 2, ac=1)
    c.nmos("Mb", "vb", "vb", 0, 0, w="4u", l=l)
    c.I("b", "vdd", "vb", "20u")
    c.C("load", "out", 0, "1p")
    # The output holds its own input at DC and is let go of at any frequency measured.
    c.L("fb", "out", "inn", "1G")
    c.C("fb", "inn", 0, "1m")
    c.options(temp=27, tnom=27)
    c.op()
    c.ac("dec", 20, 10, "10G")
    r = c.simulate(simulator)
    f, size = r["ac"].axis, [abs(v) for v in r["ac"]["v(out)"]]
    unity = next((x for x, m in zip(f, size) if m < 1), math.nan)
    return 20 * math.log10(size[0]), unity, -r["op"]["i(vdd)"]


def main(name="sky130A", simulator="ngspice", out="."):
    pdk = sprack.PDK(name)
    for amplifier in (five_transistor, two_stage):
        for times in (1, 2, 4):
            gain, unity, current = measured(amplifier, pdk, times * pdk.lmin, simulator)
            print(f"{amplifier.__name__:16} L={times}x  {gain:5.1f} dB  {unity / 1e6:6.0f} MHz  {current * 1e6:4.0f} uA")
        try:
            import cktimg  # noqa: F401
        except ImportError:
            print("  (cktimg is not importable: no drawing)")
            continue
        c = sprack.Circuit(amplifier.__name__, pdk=pdk)
        amplifier(c, pdk.lmin)
        svg, report = c.draw()
        path = os.path.join(out, f"{amplifier.__name__}.svg")
        with open(path, "w", encoding="utf-8") as file:
            file.write(svg)
        print(f"  {path}: {'legal' if report['legal'] else report['findings']}")


if __name__ == "__main__":
    main(*sys.argv[1:])
