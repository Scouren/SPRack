//! What a simulator wrote, read back: SPICE's raw file (binary in either byte
//! order, or text) and HSPICE's binary POST file, each as plots of columns
//! under the names a netlist records them by, `v(net)`, `i(device)`,
//! `p(device,param)`, whatever the simulator calls them (`vector` lines of
//! the grammar's `run`).

const std = @import("std");
const grammar = @import("grammar");
const reader = @import("reader");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const Grammar = grammar.Grammar;

pub const Error = error{ Malformed, OutOfMemory };

/// `op`, `dc`, `ac`, `noise`, `tran`, or empty for another.
pub const Plot = struct {
    title: []const u8,
    kind: []const u8,
    names: []const []const u8,
    complex: bool,
    points: usize,
    /// Column after column; of a complex one its real parts, then its
    /// imaginary ones.
    data: []f64,

    pub fn width(p: *const Plot) usize {
        return p.points * (1 + @as(usize, @intFromBool(p.complex)));
    }
};

const points_max = 1 << 31;

pub fn read(a: Allocator, g: *const Grammar, bytes: []const u8) Error![]Plot {
    const r = g.run orelse return error.Malformed;
    // The names are read as signals are, by the templates of the file.
    var names = g.*;
    names.signals = r.vectors;
    names.names = null;
    names.lex.case_sensitive = false;
    const plots = switch (r.format) {
        .raw => try readRaw(a, bytes),
        .post => try readPost(a, bytes),
    };
    for (plots) |*p| {
        try axisFirst(a, p, r.sweep);
        const out = try a.alloc([]const u8, p.names.len);
        for (out, p.names) |*to, from| {
            // A simulator that writes names in a case of its own says nothing by it.
            const word = if (r.case == .keep) from else try std.ascii.allocLowerString(a, from);
            to.* = try reader.signalCanon(a, &names, word) orelse
                try grammar.paths.canon(a, &names, word, false);
        }
        p.kind = kindOf(p, r.sweep);
        const axis = p.kind.len > 0 and !std.mem.eql(u8, p.kind, "op");
        if (axis) out[0] = if (std.mem.eql(u8, p.kind, "tran"))
            "time"
        else if (std.mem.eql(u8, p.kind, "dc")) "sweep" else "frequency";
        p.names = out;
    }
    return plots;
}

/// What the simulator of `g` calls the canonical `signal` in its results.
pub fn vectorName(a: Allocator, g: *const Grammar, signal: []const u8) Allocator.Error!?[]const u8 {
    const r = g.run orelse return null;
    var names = g.*;
    names.signals = r.vectors;
    names.names = null;
    const text = try reader.signalWrite(a, &names, signal, null) orelse return null;
    return switch (r.case) {
        .keep => text,
        .lower => try std.ascii.allocLowerString(a, text),
        .upper => try std.ascii.allocUpperString(a, text),
    };
}

/// The plots as a binary raw file in the machine's byte order, for a reader
/// that knows only that.
pub fn writeRaw(w: *Writer, plots: []const Plot) Writer.Error!void {
    for (plots) |*p| {
        try w.print("Title: {s}\nDate: \nPlotname: {s}\nFlags: {s}\nNo. Variables: {d}\n" ++
            "No. Points: {d}\nVariables:\n", .{
            p.title,     p.title,  if (p.complex) "complex" else "real",
            p.names.len, p.points,
        });
        for (p.names, 0..) |n, i| try w.print("\t{d}\t{s}\t{s}\n", .{
            i, n, if (std.mem.startsWith(u8, n, "i(")) "current" else "voltage",
        });
        try w.writeAll("Binary:\n");
        for (0..p.points) |k| for (0..p.names.len) |c| {
            const col = p.data[c * p.width() ..];
            try w.writeAll(std.mem.asBytes(&col[k]));
            if (p.complex) try w.writeAll(std.mem.asBytes(&col[p.points + k]));
        };
    }
}

// ---- private ----

/// The column of a swept value before the others: where an outer sweep's
/// value stands before it, that takes its place.
fn axisFirst(a: Allocator, p: *Plot, sweep: [2][]const u8) Error!void {
    const at = for (p.names, 0..) |n, i| {
        if (std.ascii.eqlIgnoreCase(n, sweep[0]) or std.ascii.eqlIgnoreCase(n, sweep[1])) break i;
    } else return;
    if (at == 0) return;
    const names = try a.dupe([]const u8, p.names);
    std.mem.swap([]const u8, &names[0], &names[at]);
    p.names = names;
    const w = p.width();
    for (p.data[0..w], p.data[at * w ..][0..w]) |*x, *y| std.mem.swap(f64, x, y);
}

/// Of what analysis a plot is, by its axis: simulators title plots freely.
fn kindOf(p: *const Plot, sweep: [2][]const u8) []const u8 {
    if (p.names.len == 0) return "";
    const axis = p.names[0];
    if (std.ascii.eqlIgnoreCase(axis, "time")) return "tran";
    if (std.ascii.startsWithIgnoreCase(axis, "freq") or std.ascii.eqlIgnoreCase(axis, "hertz")) {
        const noise = holds(p.title, "noise");
        return if (noise) "noise" else if (p.points > 0) "ac" else "";
    }
    for (sweep) |s| if (std.ascii.eqlIgnoreCase(axis, s)) return "dc";
    if (std.ascii.eqlIgnoreCase(axis, "temp-sweep") or std.ascii.eqlIgnoreCase(axis, "sweep"))
        return "dc";
    // ngspice names the axis of a resistor's sweep res-sweep: SPICE's title
    // tells what it is.
    if (std.ascii.startsWithIgnoreCase(p.title, "DC transfer characteristic")) return "dc";
    return if (p.points == 1) "op" else "";
}

/// Is `word` in `text`, case aside?
fn holds(text: []const u8, word: []const u8) bool {
    var it = std.mem.tokenizeAny(u8, text, " \t\r`'");
    while (it.next()) |w| if (std.ascii.startsWithIgnoreCase(w, word)) return true;
    return false;
}

/// `Plotname:` to its data, for each plot: a second one may have no title.
fn readRaw(a: Allocator, bytes: []const u8) Error![]Plot {
    var plots: std.ArrayList(Plot) = .empty;
    var at: usize = 0;
    // Bound: the plots of the file; each pass ends after the data of one.
    while (std.mem.indexOfPos(u8, bytes, at, "Plotname:")) |start| {
        const vars = std.mem.indexOfPos(u8, bytes, start, "Variables:") orelse
            return error.Malformed;
        const list = std.mem.indexOfPos(u8, bytes, vars + 1, "\nVariables:") orelse
            return error.Malformed;
        const head = bytes[start..list];
        const cols = try count(head, "No. Variables:");
        const points = try count(head, "No. Points:");
        const complex = holds(try field(head, "Flags:"), "complex");
        if (cols == 0) return error.Malformed;
        const names = try a.alloc([]const u8, cols);
        var pos = list + "\nVariables:".len;
        for (names) |*n| {
            const end = std.mem.indexOfScalarPos(u8, bytes, pos, '\n') orelse
                return error.Malformed;
            var line = std.mem.trim(u8, bytes[pos..end], " \t\r");
            // The first may stand on the line of the heading.
            if (line.len == 0) {
                const next = std.mem.indexOfScalarPos(u8, bytes, end + 1, '\n') orelse
                    return error.Malformed;
                line = bytes[end + 1 .. next];
                pos = next + 1;
            } else pos = end + 1;
            var it = std.mem.tokenizeAny(u8, line, " \t\r");
            _ = it.next() orelse return error.Malformed;
            n.* = it.next() orelse return error.Malformed;
        }
        var p: Plot = .{
            .title = std.mem.trim(u8, try field(head, "Plotname:"), " \t\r"),
            .kind = "",
            .names = names,
            .complex = complex,
            .points = points,
            .data = &.{},
        };
        if (std.mem.startsWith(u8, bytes[pos..], "Values:")) {
            at = try values(a, bytes, pos + "Values:".len, &p);
        } else {
            const data = (std.mem.indexOfScalarPos(u8, bytes, pos, '\n') orelse
                return error.Malformed) + 1;
            at = try binary(a, bytes, data, &p);
        }
        try plots.append(a, p);
    }
    if (plots.items.len == 0) return error.Malformed;
    return plots.items;
}

fn field(head: []const u8, key: []const u8) Error![]const u8 {
    const i = std.mem.indexOf(u8, head, key) orelse return error.Malformed;
    const end = std.mem.indexOfScalarPos(u8, head, i, '\n') orelse head.len;
    return head[i + key.len .. end];
}

fn count(head: []const u8, key: []const u8) Error!usize {
    const text = std.mem.trim(u8, try field(head, key), " \t\r");
    const n = std.fmt.parseInt(usize, text, 10) catch return error.Malformed;
    return if (n > points_max) error.Malformed else n;
}

/// Rows of doubles, each column's one after another (a complex one's real
/// and imaginary part): where they end. The byte order is the one that reads
/// the axis as rising or falling numbers of a size an axis has.
fn binary(a: Allocator, bytes: []const u8, from: usize, p: *Plot) Error!usize {
    const parts: usize = if (p.complex) 2 else 1;
    const row = p.names.len * parts;
    // No points: not known when the header was written; the rest is the data.
    const next = std.mem.indexOfPos(u8, bytes, from, "Plotname:") orelse bytes.len;
    if (p.points == 0) p.points = (next - from) / (8 * row);
    const n = std.math.mul(usize, p.points, row) catch return error.Malformed;
    if (n > (bytes.len - from) / 8) return error.Malformed;
    const raw = bytes[from..][0 .. n * 8];
    const order: std.builtin.Endian = if (swapped(raw, row)) .big else .little;
    p.data = try a.alloc(f64, n);
    for (0..n) |i| {
        const x: f64 = @bitCast(std.mem.readInt(u64, raw[i * 8 ..][0..8], order));
        p.data[place(p, i, parts)] = x;
    }
    return from + n * 8;
}

/// Where value `i` of the file, row by row, goes in the columns.
fn place(p: *const Plot, i: usize, parts: usize) usize {
    const row = p.names.len * parts;
    const col = (i % row) / parts;
    const part = (i % row) % parts;
    return (col * parts + part) * p.points + i / row;
}

/// Are the doubles in the other byte order? Read so, most of them are of a
/// size nothing in a circuit has.
fn swapped(raw: []const u8, row: usize) bool {
    var little: usize = 0;
    var big: usize = 0;
    for (0..@min(raw.len / 8, 64 * row)) |i| {
        const bits = std.mem.readInt(u64, raw[i * 8 ..][0..8], .little);
        little += @intFromBool(sane(@bitCast(bits)));
        big += @intFromBool(sane(@bitCast(@byteSwap(bits))));
    }
    return big > little;
}

fn sane(x: f64) bool {
    return x == 0 or (@abs(x) > 1e-60 and @abs(x) < 1e60);
}

/// `index value value ...` a point, a complex value `re,im`.
fn values(a: Allocator, bytes: []const u8, from: usize, p: *Plot) Error!usize {
    const parts: usize = if (p.complex) 2 else 1;
    const n = std.math.mul(usize, p.points, p.names.len * parts) catch return error.Malformed;
    if (n > bytes.len) return error.Malformed;
    p.data = try a.alloc(f64, n);
    const end = std.mem.indexOfPos(u8, bytes, from, "Plotname:") orelse bytes.len;
    var it = std.mem.tokenizeAny(u8, bytes[from..end], " \t\r\n,");
    for (0..n) |i| {
        if (i % (p.names.len * parts) == 0) _ = it.next() orelse return error.Malformed;
        const word = it.next() orelse return error.Malformed;
        p.data[place(p, i, parts)] = std.fmt.parseFloat(f64, word) catch return error.Malformed;
    }
    return end;
}

/// HSPICE's POST file, version 2001 (doubles): a run of blocks, `4 n 4 bytes`
/// as 32-bit words, the data, `bytes` again. The text of the first ones ends
/// at `$&%#`: 4-character counts (variables of two sorts, outer sweeps, the
/// version), the title, then a code for each variable and the names. The rest
/// is rows of one value a variable, 1e30 after the last; with an outer sweep
/// its value goes before the rows of each.
fn readPost(a: Allocator, bytes: []const u8) Error![]Plot {
    if (bytes.len < 20) return error.Malformed;
    const order: std.builtin.Endian = if (std.mem.readInt(u32, bytes[0..4], .little) == 4)
        .little
    else
        .big;
    var head: std.ArrayList(u8) = .empty;
    var body: std.ArrayList(u8) = .empty;
    var at: usize = 0;
    // Bound: the blocks; each pass goes past one, of 20 bytes or more.
    while (at < bytes.len) {
        if (bytes.len - at < 20) return error.Malformed;
        const size = std.mem.readInt(u32, bytes[at + 12 ..][0..4], order);
        if (std.mem.readInt(u32, bytes[at..][0..4], order) != 4 or size > bytes.len - at - 20)
            return error.Malformed;
        const data = bytes[at + 16 ..][0..size];
        const text = std.mem.indexOf(u8, head.items, "$&%#") == null;
        try (if (text) &head else &body).appendSlice(a, data);
        at += 20 + size;
    }
    const end = std.mem.indexOf(u8, head.items, "$&%#") orelse return error.Malformed;
    const text = head.items[0..end];
    if (text.len < 24 or !std.mem.eql(u8, text[20..24], "2001")) return error.Malformed;
    const cols = try digits(text[0..4]) + try digits(text[4..8]);
    const outer = try digits(text[8..12]);
    if (cols == 0) return error.Malformed;
    var words: std.ArrayList([]const u8) = .empty;
    var it = std.mem.tokenizeAny(u8, text[24..], " \t\r\n");
    while (it.next()) |w| try words.append(a, w);
    // The last ones: a type for each variable, the names, the outer sweeps.
    const need = 2 * cols + outer;
    if (words.items.len < need) return error.Malformed;
    const tail = words.items[words.items.len - need ..];
    const names = try a.alloc([]const u8, cols);
    // `lx4(x1.m1`: the closing parenthesis is not written.
    for (names, tail[cols..][0..cols]) |*n, w| {
        const open = std.mem.indexOfScalar(u8, w, '(') != null and w[w.len - 1] != ')';
        n.* = if (open) try std.mem.concat(a, u8, &.{ w, ")" }) else w;
    }
    const complex = std.ascii.eqlIgnoreCase(names[0], "hertz");
    return postPlots(a, .{
        .title = "",
        .kind = "",
        .names = names,
        .complex = complex,
        .points = 0,
        .data = &.{},
    }, body.items, order, outer);
}

fn digits(s: []const u8) Error!usize {
    return std.fmt.parseInt(usize, std.mem.trim(u8, s, " "), 10) catch error.Malformed;
}

/// A plot for each value of the outer sweep, or the one there is.
fn postPlots(
    a: Allocator,
    like: Plot,
    body: []const u8,
    order: std.builtin.Endian,
    outer: usize,
) Error![]Plot {
    const last = 1e29;
    const cols = like.names.len;
    // The axis is real; every other column of an AC has two parts.
    const row = if (like.complex) 1 + 2 * (cols - 1) else cols;
    const n = body.len / 8;
    const all = try a.alloc(f64, n);
    for (all, 0..) |*x, i| x.* = @bitCast(std.mem.readInt(u64, body[i * 8 ..][0..8], order));
    var plots: std.ArrayList(Plot) = .empty;
    var i: usize = 0;
    // Bound: the values; each pass goes past an end mark or stops.
    while (i + outer < n and all[i] < last) {
        i += outer;
        const from = i;
        while (i + row <= n and all[i] < last) i += row;
        var p = like;
        p.points = (i - from) / row;
        const parts: usize = if (p.complex) 2 else 1;
        p.data = try a.alloc(f64, p.points * cols * parts);
        for (0..p.points) |k| {
            const r = all[from + k * row ..][0..row];
            for (0..cols) |c| {
                const re = if (!p.complex or c == 0) r[c] else r[2 * c - 1];
                p.data[c * p.width() + k] = re;
                if (p.complex) p.data[c * p.width() + p.points + k] = if (c == 0) 0 else r[2 * c];
            }
        }
        try plots.append(a, p);
        i += 1; // past the end mark
        if (outer == 0) break;
    }
    if (plots.items.len == 0) return error.Malformed;
    return plots.items;
}
