"""Running a circuit: a `Job` is plain data (a program, its arguments, the files it reads and writes), so a
caller can run it here with `run` or anywhere else. `Circuit.job` plans one; `tool_version` names the program's
version for a cache key. Which program, which arguments and which output file each dialect needs live here."""
from __future__ import annotations

import dataclasses
import functools
import os
import re
import shutil
import subprocess
from typing import Any

from . import SprackError


@dataclasses.dataclass(frozen=True)
class Job:
    """One run of one tool. `tool` is the program's name, `stage` what it does ("simulate"), `argv` the full command
    (the program resolved), `cwd` where to run it, `env` the extra environment variables only, `inputs` the files the
    planner wrote ({name: path}: "netlist") and `outputs` the files the run produces ({name: path}: "raw", "log")."""
    tool: str
    stage: str
    argv: list
    cwd: str
    env: dict
    inputs: dict
    outputs: dict


# dialect -> program name. Only dialects whose output has been run are here: ngspice, Xyce, VACASK (dc), Spectre and
# HSPICE (whose binary POST file `collect` turns into the raw file).
_TOOLS = {"ngspice": "ngspice", "xyce": "Xyce", "vacask": "vacask", "spectre": "spectre", "hspice": "hspice"}


def _tool(dialect: str) -> str:
    from . import _dialect
    try:
        d = _dialect(dialect)
    except ValueError as e:
        raise SprackError(str(e)) from None
    if d not in _TOOLS:
        raise SprackError(f"{d}: SPRack writes this dialect but cannot run it (no verified raw output); "
                          f"it runs: {', '.join(_TOOLS)}")
    return d


def _exe(dialect: str) -> str:
    """The program: $SPRACK_<NAME> (SPRACK_XYCE), else the name on PATH."""
    name = _TOOLS[dialect]
    p = os.environ.get(f"SPRACK_{name.upper()}") or shutil.which(name)
    if not p:
        raise SprackError(f"{name} not found for {dialect}: put it on PATH or set $SPRACK_{name.upper()}")
    return p


@functools.cache
def _version(exe: str, dialect: str) -> str:
    out = subprocess.run([exe, {"spectre": "-V", "hspice": "-vers"}.get(dialect, "-v")], capture_output=True, text=True, stdin=subprocess.DEVNULL, timeout=60)
    text = out.stdout + out.stderr
    if dialect == "ngspice":
        line = next((s.strip("* ") for s in text.splitlines() if "ngspice-" in s), "")
        return line.split(" : ")[0] or "ngspice"
    line = next((s.strip("* ") for s in text.splitlines() if s.strip("* ")), dialect)
    # VACASK reports "unknown" for a nix build: the resolved path (a store hash) says which.
    return f"{line} [{os.path.realpath(exe)}]"


def tool_version(dialect: str) -> str:
    """The version line of the program that runs `dialect` (cached): for a cache key. SprackError if SPRack cannot
    run that dialect or the program is missing."""
    d = _tool(dialect)
    return _version(_exe(d), d)


_HS_CMG = ("bsimcmg", "bsim6", "bsimimg")


def model_signal(circuit, signal: str, dialect: str) -> str:
    """`signal` as the model of its instance needs it written: HSPICE's cgg is lx568 in the output templates of
    BSIM-CMG, BSIM6 and BSIM-IMG (levels 72, 77, 78), lx18 elsewhere."""
    import re
    m = re.fullmatch(r"\s*p\(([^(),]*),\s*cgg\s*\)\s*", str(signal), re.I)
    if not m or _tool_name(dialect) != "hspice" or circuit.pdk is None:
        return signal
    inst = re.sub(r"^[a-z]{0,2}", "", m.group(1).split(".")[0].strip().lower())
    for st in circuit.statements:
        nm = re.sub(r"^[a-z]{0,2}", "", str(st.get("name", "")).lower())
        dev = circuit.pdk.device(st["master"]) if isinstance(st.get("master"), str) else None
        if nm == inst and dev is not None:
            return f"p({m.group(1)},lx568)" if dev.family in _HS_CMG else signal
    return signal


def _tool_name(dialect: str) -> str:
    from . import _dialect
    try:
        return _dialect(dialect)
    except ValueError:
        return ""


def netlist(circuit, stmts: list, d: str, strict: Any):
    """`circuit`'s netlist for `d` as if it held `stmts` (what the run needs, see `_vacask_fixups`)."""
    from . import _vacask_fixups
    saved = circuit.statements
    circuit.statements = _vacask_fixups(stmts, d == "vacask") if d in ("vacask", "spectre") else stmts
    try:
        return circuit.netlist(d, strict=strict)
    finally:
        circuit.statements = saved


def make(circuit, dialect: str, workdir: str, strict: Any = "circuit") -> Job:
    from . import Unsupported, _core  # noqa: F401
    d = _tool(dialect)
    exe = _exe(d)
    os.makedirs(workdir, exist_ok=True)
    work = os.path.abspath(workdir)
    deck, log = os.path.join(work, "deck.sp"), os.path.join(work, "run.log")
    stmts = circuit.statements
    analyses = [s["kind"] for s in stmts if s.get("kind") in ("dc", "tran", "ac", "noise", "op")]
    raw = os.path.join(work, "out.raw")
    if d == "xyce":
        # Xyce records only what a .print lists, and writes a raw file when asked to: the circuit's saves become
        # one raw print of its (one) analysis.
        kind = next((a for a in analyses if a != "op"), None)
        sigs = [x for s in stmts if s.get("kind") == "save" for x in s["signals"]]
        if kind is None:
            raise SprackError("xyce: a raw file needs an analysis (dc, tran, ac or noise) in the circuit")
        pr = {"kind": "print", "dialect": "xyce", "analysis": kind, "signals": sigs, "style": "print",
              "params": {"format": {"raw": "raw"}, "file": {"raw": "out.raw"}}}
        kept, put = [], False
        for s in stmts:
            if s.get("kind") == "save":
                if not put:
                    kept.append(pr)
                    put = True
            else:
                kept.append(s)
        stmts = kept
    elif d == "vacask":
        # VACASK names a raw file after the analysis the writer gives it: dc1, tran1, ...
        if not analyses:
            raise SprackError("vacask: a raw file needs an analysis in the circuit")
        raw = os.path.join(work, f"{analyses[0]}1.raw")
    post = None
    if d == "hspice":
        # Binary POST (.sw0 of a dc sweep, .tr0 of a transient) in double precision: ASCII would cut names to 16
        # characters. Only the probed signals are written; a dc capacitance is only evaluated with dccap=1.
        kind = next((a for a in analyses if a != "op"), None)
        if kind not in ("dc", "tran"):
            raise SprackError("hspice: a raw file needs a dc or tran analysis in the circuit")
        stmts = [{**s, "signals": [model_signal(circuit, x, d) for x in s["signals"]]} if s.get("kind") == "save" else s
                 for s in stmts]
        sigs = [x for s in stmts if s.get("kind") == "save" for x in s["signals"]]
        opts = {"post": "1", "post_version": "2001", "probe": None}
        if any(re.search(r",(cgg|lx568)\)", str(x)) for x in sigs):
            opts["dccap"] = "1"
        stmts = stmts + [{"kind": "options", "params": opts, "dialect": "hspice"}]
        post = os.path.join(work, "out." + {"dc": "sw0", "tran": "tr0"}[kind])
        log = os.path.join(work, "out.lis")
    text = netlist(circuit, stmts, d, strict)
    with open(deck, "w", encoding="utf-8", newline="\n") as f:
        f.write(text)
    # Spectre (25.1 ISR13): an ASCII raw file (-format nutascii; its nutbin is big-endian) of one plot per point of
    # an outer sweep, the log by +log.
    argv = {"ngspice": [exe, "-b", "-r", raw, "-o", log, deck],
            "spectre": [exe, "-format", "nutascii", "-raw", raw, "+log", log, deck],
            "hspice": [exe, "-i", deck, "-o", os.path.join(work, "out")]}.get(d, [exe, deck])
    return Job(_TOOLS[d], "simulate", argv, work, {}, {"netlist": deck},
               {"raw": raw, "log": log, **({"post": post} if post else {})})


def run(job: Job, timeout: float | None = None) -> subprocess.CompletedProcess:
    """Run `job` here. The tool's console output goes to `outputs["log"]` unless the tool wrote that file itself.
    A job that times out raises SprackError; a nonzero exit is the caller's to read (`returncode`). `collect` is
    applied when the run succeeded."""
    try:
        p = subprocess.run(job.argv, cwd=job.cwd, env={**os.environ, **job.env}, capture_output=True,
                           stdin=subprocess.DEVNULL, timeout=timeout)
    except subprocess.TimeoutExpired:
        raise SprackError(f"{job.tool} did not finish in {timeout} s") from None
    log = job.outputs.get("log")
    if log and not os.path.exists(log):
        with open(log, "wb") as f:
            f.write(p.stdout + p.stderr)
    post = job.outputs.get("post")
    if p.returncode == 0 and (not post or os.path.exists(post)):
        collect(job)   # a run that wrote nothing is left for the caller to see, as with every tool
    return p


def collect(job: Job) -> None:
    """Make `job.outputs["raw"]` the SPICE raw file of a run done elsewhere (`run` calls it): for HSPICE the
    binary POST file `outputs["post"]` is converted; the other tools write the raw file themselves. A missing or
    malformed POST file raises SprackError."""
    post = job.outputs.get("post")
    if post:
        from . import hspice_post
        if not os.path.exists(post):
            raise SprackError(f"{job.tool}: no {os.path.basename(post)} was written (see {job.outputs.get('log')})")
        hspice_post.to_raw(post, job.outputs["raw"])
