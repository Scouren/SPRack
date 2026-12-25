"""One inverter, any open PDK, any simulator: where it switches, at each corner.

    python docs/examples/inverter.py [pdk] [simulator ...]        (sky130A, ngspice)

The PDK is found through its environment variable ($PDK_ROOT for sky130A, ihp-sg13g2 and gf180mcuD, $ASAP7_ROOT,
$PDK_DIR for FreePDK45). Nothing below names a PDK's device or its units, or a simulator's syntax.
"""
import sys

import sprack


def inverter(pdk):
    c = sprack.Circuit("inverter", pdk=pdk)
    c.V("dd", "vdd", 0, pdk.vdd)
    c.V("in", "in", 0, 0)
    c.pmos("Mp", "out", "in", "vdd", "vdd", w="2u")
    c.nmos("Mn", "out", "in", 0, 0, w="1u")
    c.options(temp=27, tnom=27)
    c.dc("Vin", 0, pdk.vdd, pdk.vdd / 50)
    return c


def main(name="sky130A", *simulators):
    for corner in sprack.PDK(name).corners[:3]:
        c = inverter(sprack.PDK(name, corner=corner))
        for simulator in simulators or ["ngspice"]:
            try:
                dc = c.simulate(simulator)["dc"]
            except sprack.Unsupported as e:  # a model the simulator does not have the like of
                print(f"{name:11} {corner:4} {simulator:8} {e.report.errors[0].message}")
                continue
            print(f"{name:11} {corner:4} {simulator:8} {dc.cross('v(out)', c.pdk.vdd / 2)[0]:.4f} V")


if __name__ == "__main__":
    main(*sys.argv[1:])
