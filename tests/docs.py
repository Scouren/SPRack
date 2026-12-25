"""The documentation does what it says: every example of docs/*.md and README.md is run, and its output compared.

    python3 tests/docs.py [--write] [page.md ...]        (`zig build` and `zig build py` first)

A page's `python` blocks run in one namespace; the block after one that prints is what it prints. In a `console` block
each line `$ command` runs and the lines under it are its output, a line `...` any number of them. All of a page runs in
a copy of docs/examples, with `pdks/` the PDK checkouts where SPRACK_TEST_PDKS names them; without, what needs them is
skipped. `mini.spgrammar` there ends where the last fragment shown so far ends, so the page that grows it is run as it
is read. An example that runs a circuit is skipped where ngspice is not here. Each file of docs/examples is shown by a page, whole. `--write` puts in the pages what came out.
"""
import ast
import contextlib
import glob
import io
import os
import re
import shutil
import subprocess
import sys
import tempfile
import traceback

import _src  # noqa: F401  python/ as the package `sprack`

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
EXAMPLES = os.path.join(ROOT, "docs", "examples")
PDKS = os.environ.get("SPRACK_TEST_PDKS", "")
BLOCK = re.compile(r"^```(\w+)\n(.*?)^```$", re.S | re.M)
with open(os.path.join(EXAMPLES, "mini.spgrammar"), encoding="utf-8") as f:
    GRAMMAR = f.read()
FRAGMENT = ("dialect ", "rule ", "block ", "no ", "functions", "verilog-a ")


def lines(text, here):
    """Output as a page shows it: the directory it ran in is `…`, a cache key any other, a blank line nothing."""
    text = re.sub(r"(?<=-)[0-9a-f]{16}\b", "<key>", text.replace(here, "…"))
    return [line.rstrip() for line in text.splitlines() if line.strip()]


def same(got, want):
    if "..." not in want:
        return got == want
    cut = want.index("...")
    tail = want[cut + 1:]
    return got[:cut] == want[:cut] and (not tail or got[-len(tail):] == tail)


def names(body):
    tree = ast.parse(body)
    stored = {n.id for n in ast.walk(tree) if isinstance(n, ast.Name) and isinstance(n.ctx, ast.Store)}
    return stored, {n.id for n in ast.walk(tree) if isinstance(n, ast.Name)} - stored


class Page:
    def __init__(self, path):
        self.path = path
        with open(path, encoding="utf-8") as f:
            self.text = f.read()
        self.blocks = list(BLOCK.finditer(self.text))
        self.edits, self.ran, self.bad, self.skipped = [], 0, 0, 0
        self.ns, self.missing = {}, set()
        self.here = os.path.realpath(tempfile.mkdtemp(prefix="sprack-docs-"))
        shutil.copytree(EXAMPLES, self.here, dirs_exist_ok=True)
        if PDKS:
            os.symlink(PDKS, os.path.join(self.here, "pdks"))
        os.mkdir(os.path.join(self.here, ".bin"))
        os.symlink(sys.executable, os.path.join(self.here, ".bin", "python"))
        # `python -m sprack` in a shell is the bundle of `zig build py`.
        path = [os.path.join(self.here, ".bin"), os.path.join(ROOT, "zig-out", "bin"), os.environ["PATH"]]
        self.env = {**os.environ, "PYTHONPATH": os.path.join(ROOT, "zig-out", "python"), "PATH": os.pathsep.join(path),
                    "SPRACK_CACHE": os.path.join(self.here, "cache")}

    def differs(self, what, span, got, want):
        self.bad += 1
        self.edits.append((span, got.replace(self.here, "…").strip("\n") + "\n"))
        print(f"=== {os.path.basename(self.path)}: {what}\n--- got:\n{got}\n--- the page says:\n{want}")

    def run(self):
        k = 0
        while k < len(self.blocks):
            lang, body = self.blocks[k].groups()
            k += 1
            if lang == "console":
                self.console(self.blocks[k - 1])
            elif lang == "python":
                k += self.python(body, self.blocks[k] if k < len(self.blocks) else None)
            elif body in GRAMMAR and body.startswith(FRAGMENT):
                with open("mini.spgrammar", "w", encoding="utf-8") as f:
                    f.write(GRAMMAR[:GRAMMAR.index(body) + len(body)])

    def python(self, body, after):
        """Run a block; 1 where the block `after` it is its output."""
        prints = "print(" in body and after is not None and after[1] in ("text", "python")
        stored, used = names(body)
        no_simulator = ".simulate(" in body and not shutil.which("ngspice")
        if no_simulator or not PDKS and ("pdks/" in body or used & self.missing):
            self.missing |= stored
            self.skipped += 1
            return int(prints)
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            try:
                exec(body, self.ns)
            except Exception:
                traceback.print_exc(file=out)
        self.ran += 1
        got = out.getvalue()
        if not lines(got, self.here):
            return 0
        if not prints:
            self.differs(body, (0, 0), got, "(no output shown)")
            self.edits.pop()
            return 0
        if not same(lines(got, self.here), lines(after[2], self.here)):
            self.differs(body, after.span(2), got, after[2])
        return 1

    def console(self, block):
        cmds = []  # (command, where its output is)
        at = block.start(2)
        for line in block[2].splitlines(keepends=True):
            if line.startswith("$ "):
                cmds.append((line[2:-1], [at + len(line), at + len(line)]))
            else:
                cmds[-1][1][1] = at + len(line)
            at += len(line)
        # One shell a block, so `echo $?` sees the command before it.
        skip = [("pdks/" in c and not PDKS) or ("| jq" in c and not shutil.which("jq")) for c, _ in cmds]
        script = "__s=0\n" + "".join("printf '\\001'\n" if s else f"(exit $__s); {c} 2>&1; __s=$?; printf '\\001'\n" for (c, _), s in zip(cmds, skip))
        said = subprocess.run(["sh", "-c", script], capture_output=True, text=True, env=self.env).stdout.split("\001")
        for (cmd, span), skipped, got in zip(cmds, skip, said):
            self.skipped += skipped
            self.ran += not skipped
            want = self.text[slice(*span)]
            if not skipped and not same(lines(got, self.here), lines(want, self.here)):
                self.differs(f"$ {cmd}", tuple(span), got, want)

    def write(self):
        for (a, b), text in sorted(self.edits, reverse=True):
            self.text = self.text[:a] + text + self.text[b:]
        with open(self.path, "w", encoding="utf-8") as f:
            f.write(self.text)


def shown(pages):
    """The example files no page shows as they are."""
    blocks = [b[2] for p in pages for b in p.blocks]
    grown = "".join(b for p in pages for b in (m[2] for m in p.blocks) if os.path.basename(p.path) == "adding-a-simulator.md" and b in GRAMMAR and b.startswith(FRAGMENT))
    bare = lambda text: [line for line in text.splitlines() if line.strip() and not line.startswith("#")]
    missing = [] if bare(grown) == bare(GRAMMAR) else ["mini.spgrammar"]
    for path in glob.glob(os.path.join(EXAMPLES, "**", "*"), recursive=True):
        name = os.path.relpath(path, EXAMPLES)
        if os.path.isfile(path) and not name.startswith("tree") and name != "mini.spgrammar" and not name.endswith((".py", ".svg")):
            with open(path, encoding="utf-8") as f:
                missing += [] if f.read() in blocks else [name]
    return missing


def main(args):
    if not os.path.isfile(os.path.join(ROOT, "zig-out", "bin", "sprack")):
        sys.exit("zig-out/bin/sprack is not built: run `zig build` first")
    named = [os.path.abspath(a) for a in args if a != "--write"]
    paths = named or [os.path.join(ROOT, "README.md"), *sorted(glob.glob(os.path.join(ROOT, "docs", "*.md")))]
    pages, was = [], os.getcwd()
    for path in paths:
        page = Page(path)
        pages.append(page)
        os.chdir(page.here)
        os.environ["SPRACK_CACHE"] = page.env["SPRACK_CACHE"]
        page.run()
        os.chdir(was)
        shutil.rmtree(page.here, ignore_errors=True)
        if "--write" in args:
            page.write()
    unshown = [] if named else shown(pages)
    for name in unshown:
        print(f"docs/examples/{name} is not what the pages show")
    bad = sum(p.bad for p in pages) + len(unshown)
    print(f"{sum(p.ran for p in pages)} examples run, {bad} wrong, {sum(p.skipped for p in pages)} skipped" + ("" if PDKS else " (set SPRACK_TEST_PDKS)"))
    return bad > 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
