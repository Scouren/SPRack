//! The multiplier `m` of a subcircuit's instance, for a target where it
//! multiplies nothing by itself (`multiplier declared`): the subcircuit
//! declares it, 1 unless given, and gives it to each of its devices.
//!
//! Which devices: those whose current an `m` multiplies in SPICE (measured
//! in ngspice and Xyce). A voltage source is as
//! it was, so a source controlled by its current reads that of all copies.

const std = @import("std");
const schema = @import("schema");
const ir = @import("ir");
const expr = @import("expr");
const statement = @import("statement.zig");
const Allocator = std.mem.Allocator;
const Stmt = ir.Stmt;
const Sub = ir.Sub;
const Writer = statement.Writer;
const assert = std.debug.assert;

/// The subcircuits that take a multiplier and declare no `m` of their own,
/// which would be a parameter like any other.
pub const Multiplied = std.AutoHashMapUnmanaged(*const Sub, void);

const key = "m";

/// Those an instance gives one, and those they hold; of them, where the
/// target multiplies all kinds of devices but `kinds`, those that hold one
/// of these, themselves or in another.
pub fn find(
    perm: Allocator,
    scopes: *const ir.Scopes,
    kinds: []const ir.Kind,
) Allocator.Error!Multiplied {
    var out: Multiplied = .empty;
    var it = scopes.subs.valueIterator();
    while (it.next()) |s| {
        if (s.*.given.contains(key) and !s.*.own.contains(key)) try out.put(perm, s.*, {});
    }
    // Bound: each round adds a subcircuit, or is the last.
    while (true) {
        const before = out.count();
        it = scopes.subs.valueIterator();
        while (it.next()) |s| {
            if (!out.contains(s.*)) continue;
            var calls = s.*.calls.keyIterator();
            while (calls.next()) |c| {
                const called = scopes.subs.get(c.*) orelse continue;
                if (!called.own.contains(key)) try out.put(perm, called, {});
            }
        }
        assert(out.count() <= scopes.subs.count());
        if (out.count() == before) break;
    }
    if (kinds.len == 0) return out;
    var some: Multiplied = .empty;
    it = scopes.subs.valueIterator();
    while (it.next()) |s| {
        if (out.contains(s.*) and holds(scopes, s.*, kinds, 0)) try some.put(perm, s.*, {});
    }
    return some;
}

/// `stmts` with each subcircuit of `set`, and in a library every one, as
/// one that takes a multiplier.
pub fn apply(
    w: *Writer,
    set: *const Multiplied,
    scopes: *const ir.Scopes,
    stmts: []Stmt,
) Allocator.Error![]Stmt {
    var out: ?[]Stmt = null;
    var n: usize = 0;
    for (stmts, 0..) |*st, i| {
        if (st.kind != .subckt) continue;
        const sub = scopes.sub(st.get("name")) orelse continue;
        const kinds = w.g.multiplier_kinds;
        const any = w.library and !sub.own.contains(key) and
            (kinds.len == 0 or holds(scopes, sub, kinds, 0));
        if (!any and !set.contains(sub)) continue;
        var c = st.*;
        c.body = try devices(w, set, scopes, st.body);
        const slot = schema.slot(.subckt, "params");
        const own: []const ir.Param = if (c.at(slot) == .params) c.at(slot).params else &.{};
        try c.own(w.arena);
        try c.set(w.arena, slot, .{ .params = try std.mem.concat(w.arena, ir.Param, &.{
            own, &.{.{ .key = key, .val = .{ .num = .init("1", 0) } }},
        }) });
        if (out == null) out = try w.arena.dupe(Stmt, stmts);
        out.?[i] = c;
        n += 1;
    }
    w.multiplied += n;
    assert(out == null or out.?.len == stmts.len);
    return out orelse stmts;
}

/// A current source of `m` copies as one of `m` times the current: an
/// independent one for a target whose source takes no multiplier, and any
/// behavioural one of another dialect. Null: nothing changes, `st` has no
/// multiplier or a waveform that is no sum of currents.
pub fn source(w: *Writer, st: *const Stmt) Allocator.Error!?Stmt {
    if (st.kind != .isource and st.kind != .bsource) return null;
    if (st.get("params") != .params or std.mem.eql(u8, w.sourceOf(st), w.g.name)) return null;
    const a = w.arena;
    if (st.kind == .isource) {
        const table = w.g.paramsOf(.isource) orelse return null;
        for (table) |t| if (std.ascii.eqlIgnoreCase(t.canon, key)) return null;
    }
    const slot = schema.slotOf(st.kind, "params").?;
    var ps: std.ArrayList(ir.Param) = .empty;
    var m: ?ir.Value = null;
    for (st.at(slot).params) |p| {
        if (std.ascii.eqlIgnoreCase(p.key, key)) m = p.val else try ps.append(a, p);
    }
    const by = m orelse return null;
    if (st.kind == .bsource) {
        // Copies of a voltage in parallel are that voltage.
        var b = st.*;
        try b.own(a);
        try b.set(a, slot, if (ps.items.len > 0) .{ .params = ps.items } else .none);
        const i = schema.slot(.bsource, "i");
        if (st.at(i) != .none) try b.set(a, i, try expr.arith(a, .mul, st.at(i), by));
        return b;
    }
    const wave = st.get("wave");
    const sums = [_][]const u8{ "pulse", "sine", "exp", "pwl", "sffm" };
    const known = wave == .none or for (sums) |x| {
        if (wave == .atom and std.mem.eql(u8, wave.atom, x)) break true;
    } else false;
    if (!known) return null;
    var c = st.*;
    try c.own(a);
    try c.set(a, slot, if (ps.items.len > 0) .{ .params = ps.items } else .none);
    inline for (.{ "dc", "acmag", "val0", "val1", "sinedc", "ampl" }) |name| {
        const i = schema.slot(.isource, name);
        if (st.at(i) != .none) try c.set(a, i, try expr.arith(a, .mul, st.at(i), by));
    }
    const pwl = schema.slot(.isource, "pwl");
    if (st.at(pwl) == .list) {
        const points = try a.dupe(ir.Value, st.at(pwl).list);
        // A time, then the current then.
        for (points, 0..) |*v, i| if (i % 2 == 1) {
            v.* = try expr.arith(a, .mul, v.*, by);
        };
        try c.set(a, pwl, .{ .list = points });
    }
    assert(c.kind == .isource);
    w.report.add(.info, .oneway, st.line, "isource '{s}': {s}'s current source takes no " ++
        "multiplier; its currents are written m times as large", .{
        if (st.get("name") == .atom) st.get("name").atom else "", w.g.name,
    });
    return c;
}

// ---- private ----

/// Does `s` hold a device of `kinds`, itself or in one it calls?
// Recursion: bounded by ir.max_depth, past which subcircuits hold each other
fn holds(scopes: *const ir.Scopes, s: *const Sub, kinds: []const ir.Kind, depth: usize) bool {
    if (depth == ir.max_depth) return false;
    for (kinds) |k| if (s.kinds.contains(k)) return true;
    var calls = s.calls.keyIterator();
    while (calls.next()) |c| {
        const called = scopes.subs.get(c.*) orelse continue;
        assert(kinds.len > 0);
        if (holds(scopes, called, kinds, depth + 1)) return true;
    }
    return false;
}

/// The statements of a subcircuit's body, its devices multiplied.
// Recursion: bounded by the nesting of blocks, ir.max_depth
fn devices(
    w: *Writer,
    set: *const Multiplied,
    scopes: *const ir.Scopes,
    stmts: []Stmt,
) Allocator.Error![]Stmt {
    const a = w.arena;
    const out = try a.dupe(Stmt, stmts);
    assert(out.len == stmts.len);
    for (out) |*st| switch (st.kind) {
        .subckt => {},
        // What it is measured to multiply, by the slot that says the current.
        .vccs => try times(a, st, schema.slot(.vccs, "gm")),
        .cccs => try times(a, st, schema.slot(.cccs, "gain")),
        .bsource => if (st.get("i") != .none) try times(a, st, schema.slot(.bsource, "i")),
        .instance => {
            const called = scopes.sub(st.get("master"));
            // One with an `m` of its own is given it as a parameter only.
            if (called == null or set.contains(called.?) or !called.?.own.contains(key))
                try timesParam(a, st)
            else
                w.report.add(.warning, .ambiguous, st.line, "instance '{s}': its subcircuit " ++
                    "has a parameter m of its own, so the multiplier of the subcircuit it " ++
                    "stands in is not given to it", .{st.get("name").atom});
        },
        .resistor, .capacitor, .inductor, .isource, .device => try timesParam(a, st),
        .diode, .bjt, .mosfet, .jfet, .mesfet => try timesParam(a, st),
        else => if (st.body.len > 0) {
            st.body = try devices(w, set, scopes, st.body);
        },
    };
    return out;
}

/// The value in `slot` times the multiplier.
fn times(a: Allocator, st: *Stmt, slot: u8) Allocator.Error!void {
    assert(slot < schema.info(st.kind).slots.len);
    const text = try expr.canonText(a, st.at(slot));
    try st.own(a);
    try st.set(a, slot, .{ .expr = try a.print("({s})*{s}", .{ text, key }) });
}

/// The device's own `m`, or 1, times the subcircuit's.
fn timesParam(a: Allocator, st: *Stmt) Allocator.Error!void {
    const slot = schema.slotOf(st.kind, "params").?;
    const given: []const ir.Param = if (st.at(slot) == .params) st.at(slot).params else &.{};
    var ps: std.ArrayList(ir.Param) = try .initCapacity(a, given.len + 1);
    var own: ?[]const u8 = null;
    for (given) |p| {
        if (std.ascii.eqlIgnoreCase(p.key, key))
            own = try expr.canonText(a, p.val)
        else
            ps.appendAssumeCapacity(p);
    }
    const text = if (own) |o| try a.print("({s})*{s}", .{ o, key }) else key;
    ps.appendAssumeCapacity(.{ .key = key, .val = .{ .expr = text } });
    assert(ps.items.len >= given.len);
    try st.own(a);
    try st.set(a, slot, .{ .params = ps.items });
}
