"""What `zig build lint` holds the engine to, beside `zig fmt`.

    python3 -I tools/lint.py <grammars-dir> <directory or file.zig>...

* No dialect is named in a string of the engine: what one simulator means and
  another does not is a line of its grammar. A test names them freely, and so
  does a line that says why: `// lint: dialect-name <reason>`.
* A function is at most 90 lines of code, a line 100 columns.
* An empty `catch {}` says why in a comment on it or above it.
* A function that calls itself says what bounds it: `// Recursion: <bound>`.

Prints `path:line: message` for each finding; exit status 1 if there is one.
"""
import os
import re
import sys

LINES, COLUMNS = 90, 100
STRING = re.compile(r'"((?:[^"\\]|\\.)*)"')
FUNCTION = re.compile(r"^(\s*)(?:pub |export |inline )*fn (\w+)\(")


def findings(path, names):
    with open(path, encoding="utf-8") as f:
        lines = f.read().split("\n")
    test = False
    for n, line in enumerate(lines, 1):
        if re.match(r"test\b", line):
            test = True
        if not test:
            code = line.split("//")[0]
            if len(line) > COLUMNS:
                yield n, f"{len(line)} columns; the limit is {COLUMNS}"
            if re.search(r"catch\s*\{\s*\}", code) and "//" not in line + lines[n - 2]:
                yield n, "an error is swallowed, and no comment says why"
            named = [s for s in STRING.findall(code) if s in names]
            if named and "lint: dialect-name" not in line + lines[n - 2]:
                yield n, f"'{named[0]}' is a dialect: what it alone means is a line of its grammar"
            m = FUNCTION.match(line)
            if m:
                indent, name = m[1], m[2]
                end = next((k for k in range(n, len(lines)) if lines[k] == indent + "}"), n)
                size = sum(1 for l in lines[n - 1 : end + 1] if l.strip() and not l.strip().startswith("//"))
                if size > LINES:
                    yield n, f"`{name}` is {size} lines of code; the limit is {LINES}"
                calls = re.compile(r"(?<![\w.])(?:self\.)?" + name + r"\(")
                above = "\n".join(lines[max(0, n - 12) : n])
                if any(calls.search(STRING.sub("", l).split("//")[0]) for l in lines[n:end]) and "Recursion:" not in above.split("}\n")[-1]:
                    yield n, f"`{name}` calls itself: say what bounds it (`// Recursion: ...`)"
        elif line == "}":
            test = False


def main(grammars, *paths):
    names = set()
    for g in os.listdir(grammars):
        with open(os.path.join(grammars, g), encoding="utf-8") as f:
            names |= set(re.findall(r"^dialect (\w+)", f.read(), re.M))
    files = [p for p in paths if p.endswith(".zig")]
    files += [os.path.join(d, f) for p in paths if os.path.isdir(p) for d, _, fs in os.walk(p) for f in fs if f.endswith(".zig")]
    bad = 0
    for path in sorted(files):
        for n, message in findings(path, names):
            bad += 1
            print(f"{path}:{n}: error: {message}")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main(*sys.argv[1:]))
