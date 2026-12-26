"""Running a circuit. A `Job` is plain data (a program, its arguments, the files it reads and writes), so a caller can
run it here with `run` or anywhere else; `Circuit.job` plans one and `Circuit.simulate` does it all.

Nothing here knows a simulator: which program runs a dialect, with what arguments, what it needs in the netlist and
what its result file calls a node are the `run` section of the dialect's grammar, and the core reads the file."""
from __future__ import annotations

import dataclasses
import functools
import json
import os
import re
import shutil
import subprocess
import tempfile
from typing import Any

from . import _INFO, SprackError, _core, _dialect

_RUN: dict[str, dict] = _INFO["run"]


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


class Results(dict):
    """What a run gave: a plot for each analysis, by its kind (`r["tran"]`; a second one of the kind is
    `r["tran", 1]`). `r("v(out)")` is a signal of the first plot that has it, `r.report` what writing the circuit for
    the simulator had to say: where two simulators may differ."""

    report: Any = ()

    def __call__(self, signal: str) -> Any:
        for plot in self.values():
            if signal in plot:
                return plot[signal]
        raise KeyError(f"no {signal!r}; there are: {', '.join(n for p in self.values() for n in p.names)}")


class Plot:
    """One analysis: `axis` (a time, a frequency or a swept value for each point; None at an operating point) and the
    signals recorded, under the names the circuit gives them, whatever the simulator's: `plot["v(out)"]`,
    `plot[sprack.p("x1.m1", "gm")]`. A signal is a sequence with a value a point, complex in an AC analysis, and at
    an operating point the value itself."""

    def __init__(self, head: dict, data: memoryview):
        self.kind, self.title, self.points, self.complex = head["kind"], head["title"], head["points"], head["complex"]
        self._at = {n.lower().replace(" ", ""): k for k, n in reversed(list(enumerate(head["names"])))}
        self._names, self._data = head["names"], data
        self.names = tuple(head["names"][1:] if self.kind not in ("op", "") else head["names"])
        self.axis = None if self.kind in ("op", "") else self._column(0, real=True)

    def _column(self, k: int, real: bool = False) -> Any:
        n = self.points
        at = k * n * (2 if self.complex else 1)
        if not self.complex or real:
            return self._data[at : at + n]
        return [complex(a, b) for a, b in zip(self._data[at : at + n], self._data[at + n : at + 2 * n])]

    def __contains__(self, signal: str) -> bool:
        return self._key(signal) in self._at

    @staticmethod
    def _key(signal: str) -> str:
        return str(signal).lower().replace(" ", "")

    def __getitem__(self, signal: str) -> Any:
        k = self._at.get(self._key(signal))
        if k is None:
            raise KeyError(f"no {signal!r} in the {self.kind} results; there are: {', '.join(self.names)}")
        col = self._column(k)
        return col[0] if self.kind == "op" else col

    def at(self, signal: str, x: float) -> Any:
        """The signal at `x` of the axis, between two points by a straight line."""
        import bisect
        ys, xs = self[signal], self.axis
        k = min(max(bisect.bisect_right(xs, x), 1), len(xs) - 1)
        a, b = xs[k - 1], xs[k]
        return ys[k] if a == b else ys[k - 1] + (x - a) / (b - a) * (ys[k] - ys[k - 1])

    def cross(self, signal: str, level: float) -> list[float]:
        """Where on the axis the signal goes through `level`, in order."""
        ys, xs = self[signal], self.axis
        return [xs[k] + (level - ys[k]) / (ys[k + 1] - ys[k]) * (xs[k + 1] - xs[k])
                for k in range(len(xs) - 1) if (ys[k] - level) * (ys[k + 1] - level) < 0 or ys[k] == level != ys[k + 1]]

    def __repr__(self) -> str:
        return f"Plot({self.kind!r}, {self.points} points: {', '.join(self.names)})"


def _runs(dialect: str) -> tuple[str, dict]:
    """The dialect and how its simulator is run."""
    try:
        d = _dialect(dialect)
    except ValueError as e:
        raise SprackError(str(e)) from None
    if d not in _RUN:
        raise SprackError(f"{d}: SPRack writes this dialect but cannot run it (its grammar has no `run`); it runs: {', '.join(_RUN)}")
    return d, _RUN[d]["how"]


def _exe(how: dict, dialect: str) -> str:
    """The program: $SPRACK_<NAME> (SPRACK_XYCE; a hyphen is `_`, which a shell can set), else the name on PATH."""
    var = "SPRACK_" + how["program"].upper().replace("-", "_")
    p = os.environ.get(var) or shutil.which(how["program"])
    if not p:
        raise SprackError(f"{how['program']} not found for {dialect}: put it on PATH or set ${var}")
    return p


@functools.cache
def _version(exe: str, program: str, flag: str) -> str:
    out = subprocess.run([exe, flag], capture_output=True, text=True, stdin=subprocess.DEVNULL, timeout=60)
    said = [s.strip("* ") for s in (out.stdout + out.stderr).splitlines()]
    line = next((s for s in said if program.lower() in s.lower()), next((s for s in said if s), program))
    # A build that does not know its version is told apart by where it is (a nix store path holds a hash).
    return f"{line.split(' : ')[0]} [{os.path.realpath(exe)}]"


def tool_version(dialect: str) -> str:
    """The version line of the program that runs `dialect` and where it is (cached): for a cache key. SprackError if
    SPRack cannot run that dialect or the program is missing."""
    d, how = _runs(dialect)
    return _version(_exe(how, d), how["program"], how["version"])


def vector_name(signal: str, dialect: str, family: str = "") -> str:
    """The name the simulator of `dialect` gives `signal` in its result file, for `v(n)`, `i(x)` and `p(path, param)`
    with the path as the circuit names it (`x1.m1`). A parameter keeps the name the model gives it (`id`, `ids`);
    `family` is the device's model family, where a simulator names a parameter by it. `Circuit.simulate` gives the
    results under the circuit's names and needs none of this."""
    m = re.fullmatch(r"\s*(v|i|p)\(([^()]*)\)\s*", str(signal))
    if not m or (m[1] == "p") != ("," in m[2]) and m[1] != "v":
        raise ValueError(f"{signal!r} is not v(node), i(device) or p(device, param)")
    d, _ = _runs(dialect)
    name = _core.vector(d, re.sub(r"\s", "", _alias(d, str(signal), family)))
    if not name:
        raise ValueError(f"{d} has no name for {signal}")
    return name


def sweep_name(dialect: str, source: str = "Vd") -> str:
    """The name of the axis of a dc sweep of `source` in the results of `dialect`."""
    return _runs(dialect)[1]["sweep"][str(source)[:1] in "iI"]


def _alias(d: str, signal: str, family: str) -> str:
    """A device's parameter under the name its model family has for it in `d` (`alias` lines of the grammar)."""
    m = re.fullmatch(r"\s*p\(([^(),]*),\s*(\w+)\s*\)\s*", signal)
    for a in _RUN[d]["how"]["aliases"] if m and family else ():
        if a["param"] == m[2].lower() and family in a["families"]:
            return f"p({m[1]},{a['name']})"
    return signal


def model_signal(circuit: Any, signal: str, dialect: str) -> str:
    """`signal` as the model of its instance needs it named (`_alias`)."""
    m = re.fullmatch(r"\s*p\(([^(),]*),.*\)\s*", str(signal))
    if not m or circuit.pdk is None:
        return str(signal)
    bare = lambda n: re.sub(r"^[a-z]{0,2}", "", str(n).split(".")[0].strip().lower())
    for st in circuit.statements:
        dev = circuit.pdk.device(st["master"]) if isinstance(st.get("master"), str) else None
        if dev is not None and bare(st.get("name", "")) == bare(m[1]):
            return _alias(_dialect(dialect), str(signal), dev.family)
    return str(signal)


def _params(words: list[str]) -> dict:
    """`key=value` words as a statement's parameters, a word alone a flag."""
    return {k: {"raw": v} if eq else None for k, eq, v in (w.partition("=") for w in words)}


def analyses(stmts: list) -> list:
    """The statements that are runs of the simulator, in order; what looks at the result of one is none."""
    return [s for s in stmts if _INFO["kinds"].get(s.get("kind"), {}).get("class") == "analysis" and s["kind"] not in ("alter", "four", "fft")]


def make(circuit: Any, dialect: str, workdir: str) -> Job:
    return _make(circuit, dialect, workdir, "circuit")[0]


def _make(circuit: Any, dialect: str, workdir: str, strict: Any, stmts: "list | None" = None) -> tuple[Job, Any]:
    """The job, and the netlist it runs with its report."""
    d, how = _runs(dialect)
    exe = _exe(how, d)
    os.makedirs(workdir, exist_ok=True)
    work = os.path.abspath(workdir)
    stmts = circuit.statements if stmts is None else stmts
    kinds = [s["kind"] for s in analyses(stmts)]
    main = next((k for k in kinds if k != "op"), kinds[0] if kinds else "")
    files = dict(how["raws"])
    if not main or main not in files and "*" not in files:
        raise SprackError(f"{d}: a result file needs {'an analysis' if '*' in files else 'one of ' + ', '.join(files)} in the circuit")
    saves = [model_signal(circuit, x, d) for s in stmts if s.get("kind") == "save" for x in s["signals"]]
    printed = bool(saves and how["save"] and main != "op")
    if printed:
        # Recorded by a print of the analysis, not by a statement of their own.
        stmts = [s for s in stmts if s.get("kind") != "save"]
        stmts.append({"kind": "print", "dialect": d, "analysis": main, "signals": saves, "style": "print", "params": _params(how["save"])})
    elif saves:
        stmts = [{**s, "signals": [model_signal(circuit, x, d) for x in s["signals"]]} if s.get("kind") == "save" else s for s in stmts]
    # An option that is a flag keeps to what is saved: only where something is.
    options = [w for w in how["option"] if saves or "=" in w]
    if options:
        stmts = stmts + [{"kind": "options", "params": _params(options), "dialect": d}]
    out = os.path.join(work, "out")
    paths = {"out": out, "deck": os.path.join(work, "deck.sp"), "log": os.path.join(work, how["log"].format(out=out)),
             "raw": os.path.join(work, _file(files, main, out))}
    text = circuit._netlist_of(stmts, d, strict)
    with open(paths["deck"], "w", encoding="utf-8", newline="\n") as f:
        f.write(text)
    argv = [exe, *(circuit.pdk.run_options(d) if circuit.pdk is not None else []), *([] if printed else how["all"]), *how["command"]]
    outputs = {"raw": paths["raw"], "log": paths["log"]}
    if how["format"] != "raw":
        # `collect` makes the raw file of what the program writes.
        outputs = {"raw": out + ".raw", "log": paths["log"], how["format"]: paths["raw"]}
    job = Job(how["program"], "simulate", [w.format(**paths) if "{" in w else w for w in argv], work, {}, {"netlist": paths["deck"]}, outputs)
    return job, text


def _file(files: dict, kind: str, out: str, n: int = 1) -> str:
    """The result file of the `n`th analysis of a kind."""
    return files.get(kind, files.get("*", "")).format(out=out, analysis=kind, n=n)


def run(job: Job, timeout: "float | None" = None) -> subprocess.CompletedProcess:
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
    if p.returncode == 0 and all(os.path.exists(f) for k, f in job.outputs.items() if k not in ("raw", "log")):
        collect(job)  # a run that wrote nothing is left for the caller to see
    return p


def collect(job: Job) -> None:
    """Make `outputs["raw"]` the SPICE raw file of a run done elsewhere (`run` calls it), where the program writes
    another format of its own; a missing or malformed file raises SprackError."""
    own = next((f for k, f in job.outputs.items() if k not in ("raw", "log")), None)
    if own is None:
        return
    d = next(k for k, r in _RUN.items() if r["how"]["program"] == job.tool)
    if not os.path.exists(own):
        raise SprackError(f"{job.tool}: no {os.path.basename(own)} was written (see {job.outputs.get('log')})")
    with open(own, "rb") as f:
        data = f.read()
    try:
        raw = _core.results(d, data, True)[1]
    except ValueError as e:
        raise SprackError(f"{own}: {e}") from None
    with open(job.outputs["raw"], "wb") as f:
        f.write(raw)


def read_results(path: str, dialect: str, kind: str = "") -> list[Plot]:
    """The plots of a result file the simulator of `dialect` wrote, under the names of the circuit. `kind`: of what
    analysis they are, where one is known; a plot's axis says it otherwise."""
    d, _ = _runs(dialect)
    with open(path, "rb") as f:
        data = f.read()
    try:
        heads, body = _core.results(d, data)
    except ValueError as e:
        raise SprackError(f"{path}: {e}") from None
    plots, at, view = [], 0, memoryview(body).cast("d")
    for h in json.loads(heads):
        n = len(h["names"]) * h["points"] * (2 if h["complex"] else 1)
        # An operating point may be written as a sweep of one point.
        if kind == "op" and h["points"] == 1 and h["kind"] == "dc":
            h["kind"] = "op"
        plots.append(Plot(h, view[at : at + n]))
        at += n
    return plots


def _said(log: str) -> str:
    """What a run that failed said of it: about its first error, the two lines before it and those after; else its last."""
    with open(log, encoding="utf-8", errors="replace") as f:
        lines = [line.strip() for line in f if line.strip()]
    at = next((k for k, line in enumerate(lines) if re.search(r"error|fatal|abort|unknown|not (found|defined)", line, re.I)), max(0, len(lines) - 6))
    return "\n  ".join(lines[max(0, at - 2) : at + 6])


def simulate(circuit: Any, dialect: str, workdir: "str | None" = None, timeout: "float | None" = None, strict: bool = True) -> Results:
    d, how = _runs(dialect)
    runs = analyses(circuit.statements)
    if not runs:
        raise SprackError("the circuit asks for no analysis")
    if workdir is None:
        with tempfile.TemporaryDirectory(prefix="sprack-") as tmp:
            return simulate(circuit, dialect, tmp, timeout, strict)
    # A simulator that takes one analysis a netlist is run once for each.
    apart = [[r] for r in runs] if _RUN[d]["one_analysis"] and len(runs) > 1 else [runs]
    found = Results()
    for k, part in enumerate(apart):
        stmts = [s for s in circuit.statements if not any(s is r for r in runs) or any(s is r for r in part)]
        job, text = _make(circuit, d, os.path.join(workdir, str(k)) if len(apart) > 1 else workdir, "circuit" if strict else False, stmts)
        found.report = text.report
        p = run(job, timeout)
        kinds = [r["kind"] for r in part]
        files = {os.path.join(job.cwd, _file(dict(how["raws"]), kind, os.path.join(job.cwd, "out"), kinds[:n].count(kind) + 1)) for n, kind in enumerate(kinds)}
        there = sorted(f for f in files if f and os.path.exists(f))
        if p.returncode != 0 or not there:
            raise SprackError(f"{job.tool} failed (status {p.returncode}): " + _said(job.outputs["log"]))
        for f in there:
            for plot in read_results(f, d, kinds[0] if len(kinds) == 1 else ""):
                n = sum(1 for key in found if plot.kind == (key if isinstance(key, str) else key[0]))
                found[(plot.kind, n) if n else plot.kind] = plot
    return found
