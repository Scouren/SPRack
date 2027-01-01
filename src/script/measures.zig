//! The measurements of a script: their signals and levels may be names the
//! script made, which a card has written out.

const std = @import("std");
const schema = @import("schema");
const ir = @import("ir");
const reader = @import("reader");
const value = @import("value.zig");
const formula = @import("formula.zig");
const run = @import("run.zig");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const Stmt = ir.Stmt;
const Value = ir.Value;
const Val = value.Val;
const Error = value.Error;
const Run = run.Run;

/// `cmd args` by the source's rules for a line of a script; null where it
/// is none of them, or not one line.
pub fn read(r: *Run, cmd: []const u8, args: []const u8) Allocator.Error!?Stmt {
    const block = r.from.blockOf(.script) orelse return null;
    const src = try std.fmt.allocPrint(r.m.a, "\n{s}\n{s} {s}\n{s}\n", .{
        block.open[0].text, cmd, args, block.close[0].text,
    });
    const got = try readLine(r, src) orelse return null;
    if (got.body.len != 1) return null;
    var line = got.body[0];
    line.line = r.line;
    return line;
}

/// The one statement of `src`, a netlist behind its title.
pub fn readLine(r: *Run, src: []const u8) Allocator.Error!?Stmt {
    var said: ir.Report = .init(r.m.a);
    const nl = try reader.read(r.from, r.m.a, src, &said, .{});
    return if (said.hasErrors() or nl.stmts.len != 1) null else nl.stmts[0];
}

/// A `.meas` of the netlist that the rules carry as text, as a script's own
/// rules read it: `trig at=1n targ`, `max_at`.
pub fn ofNetlist(r: *Run, st: *const Stmt) Allocator.Error!Stmt {
    if (st.kind != .measure or st.get("spec") != .atom) return st.*;
    const text = try std.fmt.allocPrint(r.m.a, "{s} {s} {s}", .{
        if (st.get("analysis") == .atom) st.get("analysis").atom else "",
        if (st.get("name") == .atom) st.get("name").atom else "",
        st.get("spec").atom,
    });
    r.line = st.line;
    const got = try read(r, r.wordFor(.measure), text) orelse return st.*;
    return if (got.kind == .measure and got.get("spec") == .none) got else st.*;
}

/// A measurement as the card that makes it, and its name as a value.
pub fn follow(r: *Run, st: *const Stmt) Error!void {
    const over = try r.analysis();
    const kind = st.get("analysis");
    const name = st.get("name");
    if (kind != .atom or name != .atom) return r.m.fail("it names no analysis and no result", .{});
    if (!std.ascii.eqlIgnoreCase(kind.atom, @tagName(over.kind)))
        return r.m.fail("the result looked at is of the {t}", .{over.kind});
    var c = if (st.get("spec") == .atom) try fromText(r, st) else try fromSlots(r, st);
    const op = c.get("op");
    // `find frequency when v(a)=1`: where it happens.
    if (c.get("out") == .expr and std.mem.eql(u8, c.get("out").expr, axis_mark)) {
        if (op != .atom or !std.mem.eql(u8, op.atom, "find") or c.get("when") == .none)
            return r.m.fail("it measures the axis of the result", .{});
        try c.set(r.m.a, schema.slot(.measure, "out"), .none);
        try c.set(r.m.a, schema.slot(.measure, "op"), .{ .atom = "when" });
    }
    const own = if (r.net.measures.contains(name.atom)) try r.ownName(name.atom) else name.atom;
    if (own.ptr != name.atom.ptr) {
        r.report.add(.info, .rename, r.line, "measure: '{s}' is measured before: this one is " ++
            "'{s}', for {s} takes the first of a name", .{ name.atom, own, r.to.name });
        try c.set(r.m.a, schema.slot(.measure, "name"), .{ .atom = own });
    }
    try r.card(c);
    _ = try r.named(name.atom, own);
}

// ---- private ----

/// Stands for the axis until the whole measurement is read.
const axis_mark = "the axis";
const held_mark = "v(held";

/// A measurement the rules read: each name in it may still be the script's.
fn fromSlots(r: *Run, st: *const Stmt) Error!Stmt {
    var c = st.*;
    try c.own(r.m.a);
    for (schema.info(.measure).slots, 0..) |sl, i| {
        const v = c.at(i);
        if (sl.ty == .signal and v != .none) {
            const text = if (v == .expr) v.expr else if (v == .atom) v.atom else continue;
            if (std.mem.startsWith(u8, text, "p(")) continue;
            try c.set(r.m.a, i, try signal(r, try r.eval(text, false)));
        } else if (sl.ty == .value and v == .expr)
            try c.set(r.m.a, i, try level(r, try r.eval(v.expr, false)));
    }
    return c;
}

/// A measurement with a name or a formula where the rules want a signal:
/// each is worked out, its place is held by a node's while the rules read
/// the line, and then it is put there.
fn fromText(r: *Run, st: *const Stmt) Error!Stmt {
    const a = r.m.a;
    const text = st.get("spec").atom;
    const sc = r.scope();
    var p: formula.Parser = .{ .m = &r.m, .g = r.from, .scope = &sc, .text = text };
    var out: std.ArrayList(u8) = .empty;
    try out.print(a, "{s} {s}", .{ st.get("analysis").atom, st.get("name").atom });
    var held: std.ArrayList(Val) = .empty;
    while (!p.done()) {
        const word = p.takeWord() orelse
            return r.m.fail("'{s}' is no measurement", .{text[p.at..]});
        try out.print(a, " {s}", .{word});
        if (p.equals()) {
            // `rise=last`, `at=gbw/2`.
            if (p.isWord("last")) {
                try out.print(a, "={s}", .{p.takeWord().?});
            } else try out.print(a, "={s}", .{try levelText(r, try p.next(false))});
            continue;
        }
        if (p.isWord("at")) continue;
        try out.print(a, " v(held{d})", .{held.items.len});
        try held.append(a, try p.next(false));
        if (!p.equals()) continue;
        const v = try p.next(false);
        if (v.level == .wave) {
            try out.print(a, "=v(held{d})", .{held.items.len});
            try held.append(a, v);
        } else try out.print(a, "={s}", .{try levelText(r, v)});
    }
    var c = try read(r, r.wordFor(.measure), out.items) orelse
        return r.m.fail("'{s}' is no measurement", .{text});
    if (c.kind != .measure or c.get("spec") != .none)
        return r.m.fail("'{s}' is no measurement with a card", .{text});
    try c.own(a);
    for (c.values()) |*v| {
        const said = if (v.* == .atom) v.atom else if (v.* == .expr) v.expr else continue;
        if (!std.mem.startsWith(u8, said, held_mark)) continue;
        const digits = said[held_mark.len .. said.len - 1];
        const k = std.fmt.parseInt(usize, digits, 10) catch continue;
        v.* = if (v.* == .expr) try level(r, held.items[k]) else try signal(r, held.items[k]);
    }
    return c;
}

/// What is measured: of a small signal without a part the real one, as in
/// the source.
fn signal(r: *Run, v: Val) Error!Value {
    if (v.axis) return .{ .expr = axis_mark };
    if (v.level != .wave or v.plot != r.cur)
        return r.m.fail("'{s}' is no curve of this result", .{v.re.s});
    return (try r.signalOf(v)).?;
}

/// What it is held against, or where: a value, or another curve.
fn level(r: *Run, v: Val) Error!Value {
    if (v.level != .wave) return r.valueOf(v, .measure);
    const s = try signal(r, v);
    return .{ .expr = if (s == .atom) s.atom else s.expr };
}

fn levelText(r: *Run, v: Val) Error![]const u8 {
    const got = try r.valueOf(v, .measure);
    return if (got == .num) v.re.s else std.fmt.allocPrint(r.m.a, "{{{s}}}", .{v.re.s});
}
