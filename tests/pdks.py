"""Every device of the open PDKs, in every simulator: one bias each, one answer.

    python3 tests/pdks.py [pdk ...] [--in ngspice,xyce,vacask]        (`nix develop .#verify` has all it needs)

All the devices of a PDK that can be told apart by what they are stand in one netlist: a transistor turned on, a
resistor or a diode at a voltage, a capacitor at 1 MHz. Its currents in ngspice are held against each other simulator's,
to 0.1 %. A device whose model has no exact form in a simulator is `refused` there, as `Circuit.simulate` refuses it.
Where a run fails, the devices are run by halves until the one it fails for is found. Status 1 where one
differs or fails and nothing in the report says why.
"""
import argparse
import os
import re
import sys

import _src  # noqa: F401  python/ as the package `sprack`
import sprack

INSTALLED, CHECKOUTS = os.environ.get("SPRACK_TEST_PDKS_INSTALLED", ""), os.environ.get("SPRACK_TEST_PDKS", "")
ROOTS = {"sky130A": (INSTALLED, "sky130"), "ihp-sg13g2": (INSTALLED, "ihp"), "gf180mcuD": (CHECKOUTS, "gf180mcu"),
         "ASAP7": (CHECKOUTS, "asap7"), "FreePDK45": (CHECKOUTS, "freepdk45")}
# What each terminal is held at, in supplies of the device or in volts, for its n form.
BIAS = {"mos": {"drain": 1, "gate": 1}, "bjt": {"collector": 1.0, "base": 0.7}, "diode": {"anode": 0.6}, "res": {"": 1.0}, "cap": {"": 0.0}}
# Devices that differ or fail for a reason the report gives on a line inside the device, not by its model's name.
KNOWN = {
    "schottky_nbl1": "ngspice takes the area of its bipolar twice for the base-collector junction",
    "dpwdnw": "the knee of its sidewall diode, `edge diode ikf jsw` of vacask.spgrammar",
    "isolbox": "its default sizes give ln(0), which VACASK stops on",
    "sg13_hv_svaricap": "VACASK does not find a parameter with a capital letter in a behavioural source",
    "sky130_fd_pr__res_xhigh_po": "VACASK does not find a parameter with a capital letter in a behavioural source",
}


def binned(dev, pdk):
    """A size in the middle of the first bin of the transistor's model, in the PDK's unit; its defaults may be in none."""
    bins = {k.lower(): v for k, v in pdk._env.get("bins", {}).items()}
    first = next((bins[m] for m in (dev.name.lower(), pdk._holds(dev.name.lower())) if m in bins), None)
    given = {k.lower(): k for k in dev.params}
    if not first or not {"l", "w"} <= set(given) or dev.params[given["l"]].default is None:
        return {}
    unit = {"1u": 1e-6}.get(pdk.scale, 1.0)
    l0, l1, w0, w1 = (float(x) for x in first[0].split()[:4])
    return {given["l"]: f"{(l0 + l1) / 2 / unit:.6g}", given["w"]: f"{(w0 + w1) / 2 / unit:.6g}"}


def stand(c, k, dev, pdk):
    """The device on sources of its own, the first of them measuring its current; its name, or None for one with no bias here."""
    sort = {"nmos": "mos", "pmos": "mos", "npn": "bjt", "pnp": "bjt"}.get(dev.cls, dev.cls)
    if sort not in BIAS or len(dev.terminals) < 2 or "hidden" in dev.tags:
        return None
    sign = -1 if dev.cls in ("pmos", "pnp") else 1
    nodes = []
    for t, (terminal, role) in enumerate(zip(dev.terminals, dev.roles)):
        first = sort in ("res", "cap") and t == 0
        volts = BIAS[sort].get(role if not first else "", 0) if role or first else 0
        if sort == "mos":
            volts *= dev.vdd or 1.8
        if not volts and not first:
            nodes.append(0)
            continue
        node = f"n{k}_{terminal}"
        c.V(f"{k}_{t}", node, 0, sign * volts, **({"ac": 1} if sort == "cap" else {}))
        nodes.append(node)
    if nodes[0] == 0 or dev.kind == "model" and sort in ("res", "cap"):
        return None
    if dev.kind == "model" and sort == "mos":
        # A bare card has no sizes of its own; a FinFET's has its length.
        sizes = {"nfin": 4} if "finfet" in dev.tags else {"w": "2u", "l": max(pdk.lmin, dev.params["l"].min or 0) * 2 if "l" in dev.params else 2 * pdk.lmin}
    else:
        # A size the library leaves to the caller: it names itself, or is nothing.
        named = {k: "5u" for k, p in dev.params.items() if p.default in ("l", "w", "lr", "wr") and p.default not in set(dev.params) - {k}}
        sizes = named or (binned(dev, pdk) if sort == "mos" else {}) or ({"a": 1, "p": 4} if sort == "diode" and {"a", "p"} <= set(dev.params) and dev.params["a"].default == "0" else {})
    getattr(c, dev.name)(f"D{k}", *nodes, **sizes)
    return f"i(v{k}_0)", sort


def said(pdk, dev, messages):
    """The first of `messages` about a model of the device, if any."""
    probe = sprack.Circuit("one", pdk=pdk)
    stand(probe, 0, dev, pdk)
    return next((text for text in messages for m in probe._masters() if f"'{m}'" in text.lower()), None)


def warned(pdk, dialect):
    """What the translation of the libraries warned of by a model's name: where the two simulators compute otherwise."""
    with open(os.path.join(pdk.translate(dialect, strict=False), "sprack.log"), encoding="utf-8") as f:
        return [line.split("]: ", 1)[1].strip() for line in f if "warning[caveat]: " in line and "ship different implementations" not in line]


def measured(pdk, devices, simulator):
    """{device: its current}, and {device: why} of those that fail."""
    c, asked = sprack.Circuit("devices", pdk=pdk), {}
    for k, dev in enumerate(devices):
        if (got := stand(c, k, dev, pdk)) is not None:
            asked[dev.name] = got
    if not asked:
        return {}, {}
    print(f"... {pdk.name} {simulator}: {len(asked)} devices", file=sys.stderr, flush=True)
    c.options(temp=27, tnom=27)
    c.op()
    c.ac("dec", 1, "1meg", "1meg")
    try:
        r = c.simulate(simulator, timeout=3600)
        return {name: r["ac"][i][0] if sort == "cap" else r["op"][i] for name, (i, sort) in asked.items()}, {}
    except (sprack.SprackError, KeyError) as e:
        if len(asked) == 1:
            return {}, {next(iter(asked)): str(e)}
        # A device the message names (`xd12.m1`, `n12_d`) is tried by itself, and the others together; where it runs, or
        # none is named, the devices are halved.
        named = {int(k) for k in re.findall(r"\b(?:[a-z]*d(?=\d+[.:\s])|n(?=\d+_))(\d+)", str(e).lower())}
        out = [d for k, d in enumerate(devices) if k in named and d.name in asked]
        if len(out) == 1:
            alone = measured(pdk, out, simulator)
            if alone[1]:
                got, fails = measured(pdk, [d for d in devices if d not in out], simulator)
                return got, {**fails, **alone[1]}
    half = len(devices) // 2
    (a, fa), (b, fb) = measured(pdk, devices[:half], simulator), measured(pdk, devices[half:], simulator)
    return {**a, **b}, {**fa, **fb}


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("pdks", nargs="*", default=list(ROOTS))
    ap.add_argument("--in", dest="simulators", default="ngspice,xyce,vacask")
    o = ap.parse_args()
    if os.environ.get("SPRACK_BSIMCMG_OSDI"):
        os.environ["BSIMCMG_OSDI"] = os.environ["SPRACK_BSIMCMG_OSDI"]
    first, *others = o.simulators.split(",")
    failed = 0
    for name in o.pdks:
        pdk = sprack.PDK(name, root=os.path.join(*ROOTS[name]))
        devices = [d for _, d in sorted(pdk.devices.items()) if stand(sprack.Circuit("one", pdk=pdk), 0, d, pdk)]
        want, broken = measured(pdk, devices, first)
        for n, why in broken.items():
            print(f"{name:11} {first:8} {n} does not run: {why[:200]!r}")
        for d in others:
            errors, warnings = [e.message for e in pdk.library_errors(d).errors], warned(pdk, d)
            refused = {x.name for x in devices if said(pdk, x, errors)}
            got, fails = measured(pdk, [x for x in devices if x.name in want and x.name not in refused], d)
            off = {n: (want[n], x) for n, x in got.items() if abs(x - want[n]) > 1e-3 * abs(want[n]) + 1e-13}
            print(f"{name:11} {d:8} {len(got) - len(off):3} the same as {first}, {len(off)} not, {len(fails)} fail, {len(refused)} refused")
            for n, (a, b) in off.items():
                why = said(pdk, pdk.devices[n], warnings) or KNOWN.get(n, "")
                failed += not why
                print(f"    {n}: {first} {a:.6g}, {d} {b:.6g} {'(' + why[:110] + ')' if why else 'SILENT'}")
            for n, text in fails.items():
                why = said(pdk, pdk.devices[n], warnings) or KNOWN.get(n, "")
                failed += not why
                print(f"    {n}: {'(' + why[:110] + ')' if why else text[-300:]!r}")
    sys.exit(failed > 0)


if __name__ == "__main__":
    main()
