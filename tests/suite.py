"""The conformance suite, through SPRack. Two checks, each over every deck of $SPRACK_SUITE (`nix develop .#verify` sets it):

    python3 tests/suite.py audit [sprack]
    python3 tests/suite.py run [deck.sp ...] [--in ngspice,xyce,vacask,espice] [--scripts DIR]

`audit` translates each deck from its dialect into every other, reads the result back, and stops on a circuit that is
not the one read where the report does not say why (SILENT), on a crash, and on more errors than BASELINE.

`run` is the package end to end: each deck as a Python script (sprack.to_python), the script run, the circuit it builds
written for each simulator and run in it, and every node voltage and noise spectrum compared with ngspice running the
deck itself. A deck ngspice does not run is held to the values the suite stores with it. A difference is `SILENT` when
the report warned of nothing, `known` when ISSUES.md lists it as the simulator's own problem, else `differs`, with the
warnings after it; `refused` is a translation whose report has errors. SILENT and a script that fails are failures.
`zig build py` first. `--scripts` keeps the scripts.

A SILENT may be this script's own. `--in espice` was added without a run; the first one told 36 of them, and most were
columns of ESpice's that `column` and SWEEP did not read. Run a new simulator here before believing its count.
"""
import argparse, bisect, importlib.util, json, os, re, shutil, subprocess, sys, tempfile
from collections import Counter
from concurrent.futures import ThreadPoolExecutor

import _src  # noqa: F401  python/ as the package `sprack`
import sprack

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SUITE = os.environ.get("SPRACK_SUITE", "")
rawcheck = None  # the suite's own reader of raw files, loaded by main

# Errors of the audit by target: of decks read in their own dialect, and of the same read as another.
BASELINE = {
    "own": {"cdl": 4278, "espice": 691, "hspice": 480, "ltspice": 986, "ngspice": 241, "pspice": 1012, "spectre": 704, "vacask": 829, "xyce": 800},
    "other": {"cdl": 4476, "espice": 1138, "hspice": 257, "ltspice": 1249, "ngspice": 762, "pspice": 1266, "spectre": 1023, "vacask": 1079, "xyce": 1221},
}
EXCUSES = ("untranslated", "unsupported", "loss", "synthesized", "invalid", "ambiguous", "oneway", "rename")
COLUMNS = ("name stmts opaque same errors untranslated unsupported loss synthesized caveat rename cosmetic invalid "
           "ambiguous oneway reread_opaque keys").split()

PLOT = {  # target plot names that are ngspice's under another name
    "ac small signal analysis": "AC Analysis",
    "small-signal noise analysis": "Noise Spectral Density Curves",
    "noise analysis": "Noise Spectral Density Curves",
}
AXES = {"time", "frequency"}
SWEEP = re.compile(r"sweep\d*|v\(v-sweep\)|i\(i-sweep\)|(temp|res|param)-sweep")  # Xyce `sweep`, VACASK `sweep1`, ESpice as ngspice
COMPARED = ("operating point", "transient analysis", "ac analysis", "dc transfer characteristic", "noise spectral density curves", "sp analysis")
RANDOM = re.compile(r"\b(trnoise|trrandom|a?gauss|a?unif|limit)\b", re.I)  # another draw each run
NOISE = ("onoise_spectrum", "inoise_spectrum")
INNER = re.compile(r"_int\d+\)$|#")  # nodes ngspice adds of its own: E and G by expression, lines

def column(name):
    """A target's column name in ngspice's spelling."""
    n = name.lower().replace(":", ".")
    if n in AXES:
        return n
    if SWEEP.fullmatch(n):
        return "v(v-sweep)"
    m = re.fullmatch(r"(.+)\.flow\(br\)", n)  # VACASK branch current
    if m:
        return m.group(1) + "#branch"
    if n == "onoise":
        return "onoise_spectrum"
    if re.fullmatch(r"(pole|zero)\(\d+\)", n):
        return f"v({n})"
    return n if "(" in n or "#" in n or n.endswith("_spectrum") else f"v({n})"


def transfer(name, cols):
    """The names of a `.tf` result, ngspice's or VACASK's, as v(tf.v1) and v(zin.v1) of the source it is for."""
    if name.lower() not in ("transfer function", "dc transfer function analysis"):
        return name, cols
    low = [c.lower() for c in cols]
    source = next((m[1] for c in low if (m := re.fullmatch(r"(?:v\()?(.+?)#input_impedance\)?", c))), "")
    names = []
    for c in low:
        m = re.fullmatch(r"(tf|zin)\((.+)\)", c)
        names.append(f"v({m[1]}.{m[2]})" if m else f"v(tf.{source})" if "transfer_function" in c else f"v(zin.{source})" if "#input" in c
                     else c.removeprefix("v("))  # the output resistance, which VACASK does not give
    return "Transfer Function", names


def fold(plots):
    out = []
    for name, cols, rows, cplx, tab in plots:
        name, cols = transfer(PLOT.get(name.lower(), name), cols)
        swept = any(SWEEP.fullmatch(c.lower()) for c in cols)
        if name.lower() in ("dc transfer characteristic", "operating point"):
            # Xyce writes .op as a one-point DC sweep over `sweep`; VACASK writes a DC sweep (over `sweep1`) as an operating point.
            name = "DC transfer characteristic" if swept and (rows > 1 or any(re.fullmatch(r"sweep\d+", c.lower()) for c in cols)) else "Operating Point"
            if name == "Operating Point" and swept:
                keep = [i for i, c in enumerate(cols) if not SWEEP.fullmatch(c.lower())]
                cols, tab = [cols[i] for i in keep], [[r[i] for i in keep] for r in tab]
        low = [c.lower() for c in cols]
        if "onoise" in low and "gain" in low:
            # VACASK writes noise as power densities and the power gain; ngspice as V/sqrt(Hz), in and out.
            o, g = low.index("onoise"), low.index("gain")
            tab = [r[:o] + [abs(r[o]) ** 0.5] + r[o + 1:] + [abs(r[o] / r[g]) ** 0.5 if r[g] else float("inf")] for r in tab]
            cols = cols + ["inoise_spectrum"]
        out.append((name, [column(c) for c in cols], rows, cplx, tab))
    return out


def command(sim, deck, raw):
    if sim == "ngspice":
        return ["ngspice", "-b", "-n", "-r", raw, deck]
    if sim == "xyce":
        return ["Xyce", "-r", raw, deck]
    if sim == "espice":
        return [os.environ.get("SPRACK_CIRCUIT_SPICE", "circuit-spice"), deck, "out=" + raw, "format=raw"]
    return ["vacask", "-qp", "-sp", deck]  # one <analysis>.raw per analysis in the cwd


def simulate(sim, path, text, timeout, work):
    """(rc, stdout, raw bytes) of one run in a directory of symlinks beside the deck."""
    d = tempfile.mkdtemp(dir=work)
    try:
        src_dir = os.path.dirname(path)
        for e in os.listdir(src_dir):
            if e != os.path.basename(path):
                os.symlink(os.path.join(src_dir, e), os.path.join(d, e))
        deck = os.path.join(d, "deck.x" + (".sim" if sim == "vacask" else ".cir"))
        with open(deck, "w", encoding="utf-8") as f:
            f.write(text)
        raw = os.path.join(d, "result.raw")
        before = set(os.listdir(d))
        try:
            p = subprocess.run(command(sim, os.path.basename(deck), raw), cwd=d, capture_output=True, timeout=timeout, stdin=subprocess.DEVNULL)
        except subprocess.TimeoutExpired:
            return None, "timeout", b""
        files = sorted(os.path.join(d, f) for f in set(os.listdir(d)) - before if f.endswith(".raw")) if sim == "vacask" else [raw]
        files = [f for f in files if os.path.exists(f)]
        # Read, a table takes some eight times its size in memory.
        size = sum(map(os.path.getsize, files))
        if size > 1e9:
            return None, f"error: a result of {size / 1e6:.0f} MB is not read", b""
        data = b"".join(open(f, "rb").read() for f in files)
        return p.returncode, p.stdout.decode(errors="replace"), data
    finally:
        shutil.rmtree(d, ignore_errors=True)


def suite_oracle(deck):
    """(dialect, plots) of a deck of the conformance suite, from the values
    it is stored with; the plots None where it has none this can compare."""
    try:
        with open(os.path.splitext(deck)[0] + ".expected.json", encoding="utf-8") as f:
            d = json.load(f)
    except (OSError, ValueError):
        return "ngspice", None
    dialect = d.get("tokenizer") or ("hspice" if os.path.basename(os.path.dirname(deck)) == "hspice" else "ngspice")
    number = lambda v: complex(*v) if isinstance(v, list) else complex(v)
    found = {}
    for p in d.get("expect", {}).get("plots") or []:
        name, axis = p["name"].lower(), p.get("axis") or {}
        cols = {c.lower(): v["values"] for c, v in p.get("columns", {}).items() if compared(c.lower())}
        at = axis.get("values") or ([0] if name == "operating point" else None)
        if name not in COMPARED or not cols or not at or any(len(v) != len(at) or None in v for v in cols.values()):
            continue
        tab = [[complex(t)] + [number(v[k]) for v in cols.values()] for k, t in enumerate(at)]
        found.setdefault(name, (axis.get("name") or "", {c: k + 1 for k, c in enumerate(cols)}, tab))
    return dialect, found or None


def compared(col):
    return (col.startswith("v(") or col in NOISE) and col != "v(v-sweep)" and not INNER.search(col)


def compiled(path, text, work):
    """`text` with each Verilog-A file ngspice would load compiled, where
    OpenVAF is here to do it."""
    def build(m):
        source = os.path.join(os.path.dirname(path), m[2] + ".va")
        fd, out = tempfile.mkstemp(".osdi", dir=work)
        os.close(fd)
        if not shutil.which("openvaf-r") or not os.path.exists(source):
            return m[0]
        ok = subprocess.run(["openvaf-r", source, "-o", out], capture_output=True, timeout=300).returncode == 0
        return m[1] + out if ok else m[0]
    return re.sub(r"(?m)^(pre_osdi )(\S+)\.osdi$", build, text)


def touchstone(rows):
    """An S-parameter plot, as ngspice names it, of Touchstone rows (Hz, RI)."""
    n = round(((len(rows[0]) - 1) / 2) ** 0.5)
    tab = [[complex(r[0])] + [complex(*r[k : k + 2]) for k in range(1, len(r), 2)] for r in rows]
    return {"sp analysis": ("frequency", {f"v(s_{i + 1}_{j + 1})": 1 + n * i + j for i in range(n) for j in range(n)}, tab)}


def xyce_noise(path, text, work):
    """The noise spectra of a deck in Xyce, whose raw file has none: printed,
    as mean squares, to a table."""
    end = [m.start() for m in re.finditer(r"^\.end\b", text, re.I | re.M)] or [len(text)]
    text = text[: end[-1]] + ".print noise file=noise.txt onoise inoise\n" + text[end[-1] :]
    tab = [[complex(r[1]), complex(r[2] ** 0.5), complex(r[3] ** 0.5)] for r in xyce_printed(path, text, work, r"^noise\.txt$", r"\s*\d+\s")]
    return ("frequency", {"onoise_spectrum": 1, "inoise_spectrum": 2}, tab) if tab else None


def xyce_printed(path, text, work, name, row):
    """The rows of numbers of the file Xyce writes for a deck."""
    with tempfile.TemporaryDirectory(dir=work) as d:
        for e in os.listdir(os.path.dirname(path)):
            os.symlink(os.path.join(os.path.dirname(path), e), os.path.join(d, e))
        with open(os.path.join(d, "deck.x.cir"), "w", encoding="utf-8") as f:
            f.write(text)
        subprocess.run(["Xyce", "deck.x.cir"], cwd=d, capture_output=True, timeout=60, stdin=subprocess.DEVNULL)
        for e in os.listdir(d):
            if re.search(name, e):
                with open(os.path.join(d, e), encoding="utf-8") as f:
                    return [[float(x) for x in l.split()] for l in f if re.match(row, l)]
    return []


def plots(sim, path, text, work):
    """{plot name: (axis name, {node: column}, rows)} of one run, or a message."""
    if sim == "ngspice":
        text = compiled(path, text, work)
    if sim == "xyce" and re.search(r"^\.lin\b", text, re.I | re.M):
        found = xyce_printed(path, text, work, r"\.s\d+p$", r"\s*[\d.]+e")
        return touchstone(found) if found else "does not run, or writes no Touchstone file"
    rc, out, raw = simulate(sim, path, text, 300, work)
    # Xyce titles the first plot of a file alone.
    raw = re.sub(rb"(?<!\d\n)Plotname:", b"Title: deck\nDate: today\nPlotname:", raw) if sim == "xyce" else raw
    if not raw:
        said = [l for l in out.splitlines() if "rror" in l or "nknown" in l] or out.splitlines()[-1:]
        return f"does not run (status {rc}): {' | '.join(said)[:300]}"
    found = {}
    try:
        read = rawcheck.parse_raw(raw)
        # ngspice's own names stay; another simulator's are folded to them.
        read = fold(read) if sim != "ngspice" else [(n, [c.lower() for c in names], r, x, t) for n, names, r, x, t in ((*transfer(n, c), r, x, t) for n, c, r, x, t in read)]
    except (ValueError, IndexError) as e:
        return f"no raw file to read: {e}"
    for name, cols, _, _, tab in read:
        nodes = {c: i for i, c in enumerate(cols) if compared(c)}
        if tab:
            found.setdefault(name.lower(), (cols[0], nodes, tab))
    if sim == "xyce" and re.search(r"^\.noise\b", text, re.I | re.M):
        noise = xyce_noise(path, text, work)
        if noise:
            found["noise spectral density curves"] = noise
    return found


def sample(tab, xs, col, t):
    """Column `col` of a plot at `t` of its axis, whose values are `xs`."""
    if not xs:
        raise ValueError("no samples")
    end = 0 if t < xs[0] else len(xs) - 1 if t > xs[-1] else None
    if end is not None:
        if abs(xs[end] - t) <= 1e-6 * max(abs(t), 1e-9):
            return tab[end][col]
        raise ValueError(f"axis does not reach {t:.6g}")
    hi = min(max(bisect.bisect_right(xs, t), 1), len(xs) - 1)
    lo = hi - 1
    if xs[hi] == xs[lo]:
        return tab[lo][col]
    return tab[lo][col] + (t - xs[lo]) / (xs[hi] - xs[lo]) * (tab[hi][col] - tab[lo][col])


def compare(a, b, rtol, who):
    """What differs between the plots of the oracle and of a translation."""
    if isinstance(b, str):
        return [b]
    bad = []
    for name, (axis, nodes, tab) in a.items():
        if name == "integrated noise":
            continue  # ngspice's own sum over the band
        if name not in b and name.startswith("dc ") and len(tab) == 1 and "operating point" in b:
            b = {**b, name: b["operating point"]}  # one point of a sweep is an operating point
        if name not in b:
            bad.append(f"no plot '{name}' (has {', '.join(b)})")
            continue
        _, nodes_b, tab_b = b[name]
        swept = name not in ("operating point", "transfer function")
        if axis == "frequency":  # a grid of its own is no difference: only the points both have
            grid = [r[0].real for r in tab_b]
            tab = [r for r in tab if any(abs(f / r[0].real - 1) < 1e-6 for f in grid[bisect.bisect_left(grid, r[0].real * 0.999) :][:3] if r[0].real)]
            if not tab:
                bad.append(f"{name}: no frequency in common")
                continue
        if name.startswith("dc ") and swept:
            # Row by row: a nested or a descending sweep has no rising axis.
            # Of a nested sweep's axes another simulator may write the outer first.
            axes = [0] + [k for k in range(1, min(3, len(tab_b[0]))) if k not in nodes_b.values()]
            tab, tab_b = max((rows_of(tab, tab_b, k) for k in axes), key=lambda p: len(p[0])) if len(tab) > 1 else (tab, tab_b)
            if not tab:
                bad.append(f"{name}: no point of the sweep in common")
                continue
        by_row = name.startswith("dc ")
        xs = [r[0].real for r in tab_b]
        for node, i in nodes.items():
            if name == "sp analysis" and not node.startswith("v(s_"):
                continue  # ngspice's Y and Z of the same
            if node not in nodes_b:
                bad.append(f"{name}: no {node}")
                continue
            j = nodes_b[node]
            big = max(abs(r[i]) for r in tab)
            worst = (0, None)
            tol = 10 * rtol if axis == "time" else rtol
            for at_row in range(0, len(tab), max(1, len(tab) // 200)):
                r = tab[at_row]
                try:
                    y = tab_b[at_row][j] if by_row else sample(tab_b, xs, j, r[0].real) if swept else tab_b[-1][j]
                except ValueError as e:
                    bad.append(f"{name}: {node}: {e}")
                    break
                off = abs(y - r[i])
                if axis == "time" and off > tol * big:
                    off = near(tab, i, tab_b, j, r[0].real)
                if off > tol * max(big, 1e-6) and off > worst[0]:
                    worst = (off, (r[0], r[i], y))
            if worst[1]:
                at, x, y = worst[1]
                show = lambda z: f"{z.real:.6g}" + (f"{z.imag:+.6g}j" if z.imag else "")
                bad.append(f"{name}: {node}{f' at {at.real:.4g}' if swept else ''}: {who} {show(x)}, here {show(y)}")
    return bad


def judge(a, b, rtol, who):
    """`compare`, a raw file no reader takes said as that."""
    try:
        return compare(a, b, rtol, who)
    except (IndexError, KeyError, ZeroDivisionError) as e:
        return [f"cannot be compared: {type(e).__name__}: {e}"]


def rows_of(a, b, axis):
    """The rows of two DC sweeps at the same points of the axis, in order;
    `axis`: its column in b."""
    out_a, out_b, k = [], [], 0
    tol = 1e-6 * max((abs(r[0].real) for r in a), default=0) + 1e-15
    for r in a:
        m = next((n for n in range(k, min(len(b), k + 3)) if abs(b[n][axis].real - r[0].real) <= tol), None)
        if m is not None:
            out_a.append(r)
            out_b.append(b[m])
            k = m + 1
    return out_a, out_b


def near(a, i, b, j, t):
    """How far column j of b is from column i of a around time t: the least
    distance to its curve within a hundredth of the run, where another
    simulator's steps may put an edge."""
    axis, span = [r[0].real for r in b], (a[-1][0].real - a[0][0].real) / 100
    x = sample(a, [r[0].real for r in a], i, t).real
    ends = [sample(b, axis, j, min(max(s, axis[0]), axis[-1])).real for s in (t - span, t + span)]
    ys = ends + [r[j].real for r in b[bisect.bisect_left(axis, t - span) : bisect.bisect_right(axis, t + span)]]
    return max(min(ys) - x, x - max(ys), 0)


def known_issues():
    """(simulator, pattern, pattern) of each line of ISSUES.md's `known` block."""
    with open(os.path.join(ROOT, "ISSUES.md"), encoding="utf-8") as f:
        block = f.read().split("```known\n")[1].split("```")[0]
    return [tuple(line.split(None, 2)) for line in block.splitlines() if line.strip()]


def is_known(issues, sim, text):
    """Is the difference a problem of the simulator that ISSUES.md lists?"""
    body = text.partition("\n")[2]  # the title is no device
    has = lambda pattern: re.search(pattern.strip(), body, re.I | re.M)
    return any(sim == s and has(a) and has(b) for s, a, b in issues)


def scripted(deck, frm, to, text, scripts):
    """(errors, warnings, netlist) of the deck written for `to`, by way of the Python script it is."""
    script = sprack.to_python(text, frm)
    if scripts:
        name = re.sub(r"\W", "_", os.path.splitext(deck)[0].split("netlist/")[-1]).strip("_")
        with open(os.path.join(scripts, name + ".py"), "w", encoding="utf-8") as f:
            f.write(script)
    built = {}
    exec(compile(script, deck + ".py", "exec"), built)
    out = built["c"].netlist(to, strict=False)
    said = [f"{e.severity}[{e.code}]: {e.message}" for e in out.report]
    return [l for l in said if l.startswith("error")], [l for l in said if l.startswith("warning")], str(out)


def run(decks, targets, scripts, rtol=1e-3, jobs=max(1, (os.cpu_count() or 2) // 2), max_bytes=600000):
    global rawcheck
    spec = importlib.util.spec_from_file_location("rawcheck", os.path.join(SUITE, "tools", "rawcheck.py"))
    rawcheck = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(rawcheck)
    issues = known_issues()
    if scripts:
        os.makedirs(scripts, exist_ok=True)

    def one(deck):
        with open(deck, encoding="utf-8") as f:
            text = f.read()
        if len(text) > max_bytes:
            return [("source", "large", [f"{len(text)} bytes"])]
        frm, stored = suite_oracle(deck)
        a, who, stops = plots("ngspice", deck, text, work) if frm == "ngspice" else "", "ngspice", None
        if isinstance(a, str):
            if not stored:
                return [(f"{frm} source", "no", [f"oracle: {a}"])]
            a, who, stops = stored, "the suite", frm  # its own dialect's simulator stops on it as given
        rows = []
        for t in targets:
            if t == stops:
                continue
            try:
                errors, warned, out = scripted(deck, frm, t, text, scripts)
            except Exception as e:
                rows.append((t, "fails", [f"{type(e).__name__}: {e}"]))
                continue
            if errors:
                rows.append((t, "refused", errors))
                continue
            b = plots(t, deck, out, work)
            bad = judge(a, b, rtol, who)
            if not bad:
                status = "same"
            elif RANDOM.search(text) and not isinstance(b, str):
                status = "random"
            else:
                status = "known" if is_known(issues, t, text) else "differs" if warned else "SILENT"
            rows.append((t, status, bad + warned if bad else bad))
        return rows

    tally = Counter()
    with tempfile.TemporaryDirectory(prefix="sprack-suite-") as work, ThreadPoolExecutor(jobs) as pool:
        for deck, rows in zip(decks, pool.map(one, decks)):
            for t, status, said in rows:
                tally[t, status] += 1
                if status != "same" or len(decks) < 20:
                    print(f"{status:8}{t:8} {os.path.basename(deck)}")
                for line in said[:12]:
                    print(f"           {line[:260]}")
    for (t, status), n in sorted(tally.items()):
        print(f"{t:16} {status:8} {n}")
    failed = sum(n for (_, status), n in tally.items() if status in ("SILENT", "fails"))
    print(f"{len(decks)} decks, {failed} failures")
    return failed


def audit(binary):
    """Every deck into every dialect and back, by the command (`sprack audit`). It reads the decks and runs nothing."""
    jobs = []
    for folder, _, files in os.walk(os.path.join(SUITE, "tests")):
        for f in sorted(files):
            deck = os.path.join(folder, f)
            if not f.endswith((".sp", ".sim")):
                continue
            own, refused = "vacask" if f.endswith(".sim") else "ngspice", False
            try:
                with open(os.path.splitext(deck)[0] + ".expected.json", encoding="utf-8") as e:
                    said = json.load(e)
                own, refused = said.get("tokenizer") or own, (said.get("expect") or {}).get("status") == "error"
            except (OSError, ValueError, AttributeError):
                pass
            # Read as a dialect it is not in, a deck still finds what a reader gets wrong.
            for frm in dict.fromkeys([own] + (["ngspice", "hspice"] if f.endswith(".sp") else [])):
                jobs += [(deck, frm, to, "own" if frm == own else "other", refused) for to in BASELINE["own"]]

    def one(job):
        deck, frm, to, _, _ = job
        try:
            r = subprocess.run([binary, "audit", "--from", frm, "--to", to, deck], capture_output=True, timeout=120)
        except subprocess.TimeoutExpired:
            return None
        cols = r.stdout.decode("utf-8", "replace").strip().split("\t")
        return dict(zip(COLUMNS, cols)) if r.returncode in (0, 1) and len(cols) > 5 else None

    errors, wrong = {"own": Counter(), "other": Counter()}, 0
    with ThreadPoolExecutor(max(1, (os.cpu_count() or 2) // 2)) as pool:
        for (deck, frm, to, group, refused), row in zip(jobs, pool.map(one, jobs)):
            silent = row is not None and row["same"] != "1" and not any(int(row[c]) for c in EXCUSES)
            if row is None or silent:
                wrong += 1
                print("SILENT " if row else "CRASH  ", frm, "->", to, os.path.relpath(deck, SUITE))
            elif not (refused and int(row["errors"])):
                errors[group][to] += int(row["errors"])
    for group, base in BASELINE.items():
        for to, before in base.items():
            rose = errors[group][to] > before
            wrong += rose
            print(f"errors {group:6}{to:9}{before:6} -> {errors[group][to]}{'  <- rose' if rose else ''}")
    print(f"{len(jobs)} translations, {wrong} failures")
    return wrong


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("check", choices=("audit", "run"))
    ap.add_argument("files", nargs="*", help="audit: the sprack command; run: decks")
    ap.add_argument("--in", dest="targets", default="ngspice,xyce,vacask")
    ap.add_argument("--scripts", default="")
    o = ap.parse_args()
    if not SUITE:
        sys.exit("SPRACK_SUITE does not name the conformance suite (nix develop .#verify)")
    if o.check == "audit":
        sys.exit(audit(os.path.abspath(o.files[0] if o.files else os.path.join(ROOT, "zig-out", "bin", "sprack"))) > 0)
    decks = [os.path.abspath(d) for d in o.files] or sorted(
        os.path.join(folder, f) for folder, _, files in os.walk(os.path.join(SUITE, "tests", "netlist")) for f in files if f.endswith(".sp"))
    sys.exit(run(decks, o.targets.split(","), o.scripts) > 0)


if __name__ == "__main__":
    main()
