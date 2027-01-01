//! Signals: a dialect's spelling of `v(a,b)` or `i(vdd)` matched against
//! the templates of its `signals` section, to and from the canonical form.

const std = @import("std");
const grammar = @import("grammar");
const schema = @import("schema");
const expr = @import("expr");
const ir = @import("ir");
const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const Grammar = grammar.Grammar;
const Space = schema.Space;

const paths = grammar.paths;

/// The canonical spelling of a signal written in this dialect, or null if
/// the dialect's `signals` section has no form for it.
pub fn signalCanon(
    arena: Allocator,
    g: *const Grammar,
    text: []const u8,
) Allocator.Error!?[]const u8 {
    const folded = if (g.lex.case_sensitive) text else try std.ascii.allocLowerString(arena, text);
    var args: [3][]const u8 = undefined;
    for (g.signals) |sf| {
        // An expression is told by its syntax, not by a template.
        if (std.mem.eql(u8, sf.form, "expr") or isOwn(sf.form)) continue;
        const n = matchTemplate(sf.template, folded, text, &args) orelse continue;
        assert(n <= args.len);
        // A terminal is one letter: `M1:ds` is a parameter where `M1:d` is a terminal.
        if (std.mem.eql(u8, sf.form, "ix") and args[1].len != 1) continue;
        // A parameter is a word: `net.1` is a node where `m1.gm` is a device's.
        if (std.mem.eql(u8, sf.form, "p") and std.ascii.isDigit(args[1][0])) continue;
        if (std.mem.eql(u8, sf.form, "all")) return "all";
        for (args[0..n], 0..) |*a, k| if (signalSpace(sf.form, k)) |space| {
            a.* = try paths.canon(arena, g, a.*, space == .instance);
        };
        // A terminal (`ID(M1)`'s D) is no name: one spelling, the folded one.
        if (!g.lex.case_sensitive) for (args[0..n], 0..) |*a, k| {
            if (signalSpace(sf.form, k) == null) a.* = try std.ascii.allocLowerString(arena, a.*);
        };
        // `p.gm = "lx7(%)"` read: the parameter is the form's.
        if (std.mem.startsWith(u8, sf.form, "p.") and n == 1)
            return try std.fmt.allocPrint(arena, "p({s},{s})", .{ args[0], sf.form[2..] });
        const name = if (std.mem.eql(u8, sf.form, "vdiff")) "v" else sf.form;
        var out: std.ArrayList(u8) = .empty;
        try out.print(arena, "{s}(", .{name});
        for (args[0..n], 0..) |a, i| {
            if (i > 0) try out.append(arena, ',');
            try out.appendSlice(arena, a);
        }
        try out.append(arena, ')');
        return out.items;
    }
    return null;
}

/// A canonical signal as this dialect writes it, or null. `flat`: the names
/// of the netlist that hold a dot and are no path.
pub fn signalWrite(
    arena: Allocator,
    g: *const Grammar,
    canon: []const u8,
    flat: ?*const ir.CaselessSet,
) Allocator.Error!?[]const u8 {
    var args: [3][]const u8 = undefined;
    const form, const n = signalParts(canon, &args) orelse return null;
    assert(n <= args.len);
    // `p.gm = "lx7(%)"`: a parameter this dialect names otherwise goes
    // before the form of every parameter (`p`), with the device alone.
    if (std.mem.eql(u8, form, "p") and n == 2) for (g.signals) |sf| {
        const own = std.mem.startsWith(u8, sf.form, "p.");
        if (own and std.ascii.eqlIgnoreCase(sf.form[2..], args[1]))
            return fillSignal(arena, g, sf, &args, 1, flat);
    };
    for (g.signals) |sf| {
        if (!std.mem.eql(u8, sf.form, form)) continue;
        if (try fillSignal(arena, g, sf, &args, n, flat)) |t| return t;
    }
    return null;
}

/// Split canonical `name(a,b)` into its form and arguments.
pub fn signalParts(text: []const u8, args: *[3][]const u8) ?struct { []const u8, usize } {
    if (std.mem.eql(u8, text, "all")) return .{ "all", 0 };
    const open = std.mem.indexOfScalar(u8, text, '(') orelse return null;
    if (text[text.len - 1] != ')') return null;
    var n: usize = 0;
    var it = std.mem.splitScalar(u8, text[open + 1 .. text.len - 1], ',');
    while (it.next()) |a| {
        if (n == args.len) return null;
        args[n] = a;
        n += 1;
    }
    const name = text[0..open];
    return .{ if (std.mem.eql(u8, name, "v") and n == 2) "vdiff" else name, n };
}

/// The space of the `k`th name of a signal of this form: the nodes of a
/// voltage, the device of a current or of a parameter (`p`). The terminal
/// of `ix` and the parameter of `p` are no names.
pub fn signalSpace(form: []const u8, k: usize) ?Space {
    if (form.len == 0) return null;
    if (form[0] == 'v') return .node;
    const p = std.mem.eql(u8, form, "p") or std.mem.startsWith(u8, form, "p.");
    const device = form[0] == 'i' or p;
    return if (device and k == 0) .instance else null;
}

/// A dotted version number, `3.3.0`: digits with two or more dots.
pub fn isVersion(s: []const u8) bool {
    if (s.len == 0 or !std.ascii.isDigit(s[0])) return false;
    var dots: usize = 0;
    for (s) |c| {
        if (c == '.') dots += 1 else if (!std.ascii.isDigit(c)) return false;
    }
    return dots >= 2;
}

// ---- private ----

/// The form's template with its `%` filled by the first `n` names, or null
/// where it holds another number.
fn fillSignal(
    arena: Allocator,
    g: *const Grammar,
    sf: grammar.SignalForm,
    args: *const [3][]const u8,
    n: usize,
    flat: ?*const ir.CaselessSet,
) Allocator.Error!?[]const u8 {
    const template = sf.template;
    assert(n <= args.len);
    assert(template.len > 0);
    var out: std.ArrayList(u8) = .empty;
    var k: usize = 0;
    var i: usize = 0;
    while (i < template.len) : (i += 1) {
        const c = template[i];
        if (c != '%') {
            try out.append(arena, c);
            continue;
        }
        // `%2`: that name, not the next one.
        var at = k;
        if (i + 1 < template.len and template[i + 1] >= '1' and template[i + 1] <= '3') {
            at = template[i + 1] - '1';
            i += 1;
        }
        if (at < n) try out.appendSlice(arena, if (signalSpace(sf.form, at)) |space|
            try paths.write(arena, g, args[at], space == .instance, if (flat) |f|
                f.contains(args[at])
            else
                false)
        else
            args[at]);
        k += 1;
    }
    return if (k == n) out.items else null;
}

/// A line that says how something is written, and no signal is read by.
fn isOwn(form: []const u8) bool {
    for ([_][]const u8{ "hier", "hierl", "col", "level" }) |f| if (std.mem.eql(u8, form, f))
        return true;
    return false;
}

/// Match `text` against a template such as `v(%,%)`; `%` stands for a name.
fn matchTemplate(
    tmpl: []const u8,
    folded: []const u8,
    raw: []const u8,
    args: *[3][]const u8,
) ?usize {
    var it = std.mem.splitScalar(u8, tmpl, '%');
    const head = it.first();
    if (!std.mem.startsWith(u8, folded, head)) return null;
    var pos = head.len;
    var n: usize = 0;
    var seen: usize = 0;
    while (it.next()) |whole| {
        // `%2`: the second name, where this dialect gives them in another order.
        var lit = whole;
        var at = n;
        if (lit.len > 0 and lit[0] >= '1' and lit[0] <= '3') {
            at = lit[0] - '1';
            lit = lit[1..];
        }
        const last = it.peek() == null;
        const end = if (last) blk: {
            if (folded.len < pos + lit.len or !std.mem.endsWith(u8, folded[pos..], lit))
                return null;
            break :blk folded.len - lit.len;
        } else blk: {
            // The literal before the last name is the last one there is:
            // `n(x1:m1:gm)` is the device `x1:m1` and the parameter `gm`.
            var ahead = it;
            _ = ahead.next();
            if (ahead.peek() == null and lit.len > 0)
                break :blk (std.mem.lastIndexOf(u8, folded[pos..], lit) orelse return null) + pos;
            break :blk std.mem.indexOfPos(u8, folded, pos, lit) orelse return null;
        };
        if (end <= pos or n == args.len) return null;
        if (std.mem.indexOfAny(u8, raw[pos..end], "(), \t") != null) return null;
        args[at] = raw[pos..end];
        seen = @max(seen, at + 1);
        n += 1;
        pos = end + lit.len;
    }
    assert(n <= args.len);
    return if (pos == folded.len and seen == n) n else null;
}
