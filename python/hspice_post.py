"""HSPICE's binary POST file (`.option post=1 post_version=2001`: .sw0 of a dc sweep, .tr0 of a transient) as a SPICE
raw file.

Format, as measured on HSPICE Y-2026.03-SP2-1 (little-endian; the byte order is read from the first block):
the file is a run of blocks, each `int32 4, int32 n, int32 4, int32 nbytes`, `nbytes` of data, `int32 nbytes`.
The first blocks hold the header text, ended by `$&%#`; the rest are doubles.

Header text (80-character lines, run together): 4-character fields `nauto nprobe nsweep 0 0 version` (variables are
nauto + nprobe, the first the independent one; version must be 2001: doubles), then title, date and copyright; then
the token `type of the outer sweep` (0 without one), a type code per variable, the independent variable's name
(`VOLTS` for a dc sweep, `TIME`), the probes' names, and the `nsweep` outer sweep names (`0:vd`). A probe's name loses
its closing parenthesis (`lx4(x1.m1`); names are blank-separated.

Data: per outer sweep value, `nsweep` doubles (the outer value), then rows of one value per variable, ended by one
double of 1e30; without an outer sweep, just the rows and the 1e30.
"""
from __future__ import annotations

import struct
from array import array

from . import SprackError

_END = 1e30
_KINDS = {"VOLTS": "voltage", "TIME": "time", "AMPS": "current", "HERTZ": "frequency"}


def _blocks(data: bytes):
    """(payload) of every block; SprackError for a file that is not a POST binary."""
    if len(data) < 20:
        raise SprackError("not an HSPICE binary POST file: too short")
    end = "<" if struct.unpack("<i", data[:4])[0] == 4 else ">"
    if struct.unpack(end + "i", data[:4])[0] != 4:
        raise SprackError("not an HSPICE binary POST file: bad first block")
    at = 0
    while at < len(data):
        if at + 20 > len(data):
            raise SprackError("HSPICE POST file: truncated block header")
        a, _n, b, nbytes = struct.unpack(end + "4i", data[at:at + 16])
        if a != 4 or b != 4 or nbytes < 0 or at + 20 + nbytes > len(data):
            raise SprackError("HSPICE POST file: bad or truncated block")
        if struct.unpack(end + "i", data[at + 16 + nbytes:at + 20 + nbytes])[0] != nbytes:
            raise SprackError("HSPICE POST file: block trailer does not match its header")
        yield end, data[at + 16:at + 16 + nbytes]
        at += 20 + nbytes


def read(data: bytes) -> tuple[list[tuple[str, str]], list[array]]:
    """`(variables, columns)`: (name, kind) and the values of each variable, every outer sweep value after the
    other (the outer sweep's own values are the last variables, named as HSPICE does). SprackError if malformed."""
    head, body, end = b"", bytearray(), "<"
    for end, payload in _blocks(data):
        if b"$&%#" in head:
            body += payload
        else:
            head += payload
    text = head.decode("latin-1")
    if "$&%#" not in text:
        raise SprackError("HSPICE POST file: no end of header")
    text = text.split("$&%#")[0]
    try:
        nvars, nsweep, version = int(text[0:4]) + int(text[4:8]), int(text[8:12]), text[20:24]
    except ValueError:
        raise SprackError("HSPICE POST file: bad header counts") from None
    if version != "2001":
        raise SprackError(f"HSPICE POST file: version {version}, only 2001 (double precision) is read: "
                          "write it with .option post=1 post_version=2001")
    # the 80-character lines are run together and the title is free text: the codes and names are the last tokens
    need = 1 + 2 * nvars + nsweep
    tail = text[24:].split()[-need:]
    if len(tail) != need or not all(t.isdigit() for t in tail[:1 + nvars]):
        raise SprackError(f"HSPICE POST file: header does not list {nvars} variables and {nsweep} outer sweeps")
    names = tail[1 + nvars:]
    # `lx4(x1.m1`: the closing parenthesis is not written
    names = [n + ")" if n.count("(") > n.count(")") else n for n in names]
    if len(body) % 8:
        raise SprackError("HSPICE POST file: data is not a whole number of doubles")
    vals = array("d")
    vals.frombytes(bytes(body))
    if end == ">":
        vals.byteswap()
    cols = [array("d") for _ in range(nvars + nsweep)]
    i, n = 0, len(vals)
    while i < n:
        outer = vals[i:i + nsweep]
        if len(outer) < nsweep:
            raise SprackError("HSPICE POST file: truncated sweep value")
        i += nsweep
        if nsweep and outer[0] >= _END:
            break
        rows = 0
        while True:
            if i >= n:
                raise SprackError("HSPICE POST file: data ends without its end marker")
            if vals[i] >= _END:
                i += 1
                break
            if i + nvars > n:
                raise SprackError("HSPICE POST file: truncated row")
            for k in range(nvars):
                cols[k].append(vals[i + k])
            for k in range(nsweep):
                cols[nvars + k].append(outer[k])
            i += nvars
            rows += 1
        if not nsweep:
            break
    kinds = [_KINDS.get(names[0].upper(), "voltage")] + [
        "current" if nm.lower().startswith("i(") else "voltage" for nm in names[1:nvars]]
    kinds += ["voltage"] * nsweep
    return [(nm.lower(), k) for nm, k in zip(names, kinds)], cols


def to_raw(post: str, raw: str, title: str = "hspice") -> None:
    """Write `post` (a .sw0 or .tr0) as an ASCII-header, binary SPICE raw file `raw`: one real plot."""
    with open(post, "rb") as f:
        variables, cols = read(f.read())
    points = len(cols[0]) if cols else 0
    head = (f"Title: {title}\nDate: \nPlotname: {variables[0][0]} analysis\nFlags: real\n"
            f"No. Variables: {len(variables)}\nNo. Points: {points}\nVariables:\n")
    head += "".join(f"\t{k}\t{nm}\t{kind}\n" for k, (nm, kind) in enumerate(variables)) + "Binary:\n"
    body = array("d")
    for p in range(points):
        for c in cols:
            body.append(c[p])
    with open(raw, "wb") as f:
        f.write(head.encode("latin-1"))
        f.write(body.tobytes())
