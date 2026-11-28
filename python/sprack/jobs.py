"""Running a circuit: a `Job` is plain data (a program, its arguments, the files it reads and writes), so a
caller can run it here with `run` or anywhere else. `Circuit.job` plans one; `tool_version` names the program's
version for a cache key. Which program, which arguments and which output file each dialect needs live here."""
from __future__ import annotations

import dataclasses
import functools
import os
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


# dialect -> program name. Only dialects whose raw-file naming has been run are here: ngspice, Xyce, VACASK (dc) and
# Spectre. HSPICE is written by SPRack but has no job (no raw-compatible output verified).
_TOOLS = {"ngspice": "ngspice", "xyce": "Xyce", "vacask": "vacask", "spectre": "spectre"}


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
    out = subprocess.run([exe, "-V" if dialect == "spectre" else "-v"], capture_output=True, text=True, stdin=subprocess.DEVNULL, timeout=60)
    text = out.stdout + out.stderr
    if dialect == "ngspice":
        line = next((s.strip("* ") for s in text.splitlines() if "ngspice-" in s), "")
        return line.split(" : ")[0] or "ngspice"
    line = next((s.strip() for s in text.splitlines() if s.strip()), dialect)
    # VACASK reports "unknown" for a nix build: the resolved path (a store hash) says which.
    return f"{line} [{os.path.realpath(exe)}]"


def tool_version(dialect: str) -> str:
    """The version line of the program that runs `dialect` (cached): for a cache key. SprackError if SPRack cannot
    run that dialect or the program is missing."""
    d = _tool(dialect)
    return _version(_exe(d), d)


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
    text = netlist(circuit, stmts, d, strict)
    with open(deck, "w", encoding="utf-8", newline="\n") as f:
        f.write(text)
    # Spectre (25.1 ISR13): an ASCII raw file (-format nutascii; its nutbin is big-endian) of one plot per point of
    # an outer sweep, the log by +log.
    argv = {"ngspice": [exe, "-b", "-r", raw, "-o", log, deck],
            "spectre": [exe, "-format", "nutascii", "-raw", raw, "+log", log, deck]}.get(d, [exe, deck])
    return Job(_TOOLS[d], "simulate", argv, work, {}, {"netlist": deck}, {"raw": raw, "log": log})


def run(job: Job, timeout: float | None = None) -> subprocess.CompletedProcess:
    """Run `job` here. The tool's console output goes to `outputs["log"]` unless the tool wrote that file itself.
    A job that times out raises SprackError; a nonzero exit is the caller's to read (`returncode`)."""
    try:
        p = subprocess.run(job.argv, cwd=job.cwd, env={**os.environ, **job.env}, capture_output=True,
                           stdin=subprocess.DEVNULL, timeout=timeout)
    except subprocess.TimeoutExpired:
        raise SprackError(f"{job.tool} did not finish in {timeout} s") from None
    log = job.outputs.get("log")
    if log and not os.path.exists(log):
        with open(log, "wb") as f:
            f.write(p.stdout + p.stderr)
    return p
