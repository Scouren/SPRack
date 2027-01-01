//! What a script changes between its runs, and how a netlist says so: one
//! value that takes one after another is a `.step` over them, loops in each
//! other are steps in each other, and any other changes are an `.alter` each.

const std = @import("std");
const schema = @import("schema");
const ir = @import("ir");
const value = @import("value.zig");
const formula = @import("formula.zig");
const run = @import("run.zig");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const Stmt = ir.Stmt;
const Value = ir.Value;
const Error = value.Error;
const Run = run.Run;

/// One value the script set: of a device (`slot` says which), a parameter,
/// or the temperature (no name).
pub const Edit = struct {
    name: []const u8 = "",
    slot: []const u8 = "",
    value: Value,

    fn same(a: Edit, b: Edit) bool {
        return std.ascii.eqlIgnoreCase(a.name, b.name) and std.mem.eql(u8, a.slot, b.slot);
    }
};

/// What ran with one set of values: the cards that ask for it, and whether
/// the netlist's own analyses are among them (`run`).
pub const Segment = struct {
    cards: []const Stmt,
    edits: []const Edit,
    drawn: bool,
    own: bool,
};

/// More runs than this are no list anybody reads.
const max_runs = 5000;

/// `alter r1 = 2k`, `alter v1 dc 1.2`, `alter @v1[dc] = 0`.
pub fn alter(r: *Run, args: []const u8) Error!void {
    const sc = r.scope();
    var p: formula.Parser = .{ .m = &r.m, .g = r.from, .scope = &sc, .text = args };
    p.blanks();
    var key: []const u8 = "";
    const inside = p.at < args.len and args[p.at] == '@';
    if (inside) p.at += 1;
    const name = p.takeWord() orelse return r.m.fail("it names no element", .{});
    if (inside) {
        const end = std.mem.indexOfScalarPos(u8, args, p.at, ']') orelse args.len;
        if (p.at >= args.len or args[p.at] != '[' or end == args.len)
            return r.m.fail("it is '@element[value] = ...'", .{});
        key = args[p.at + 1 .. end];
        p.at = end + 1;
    }
    const st = r.net.devices.get(name) orelse
        return r.m.fail("no element of the netlist itself is called '{s}'", .{name});
    const slot: []const u8 = found: {
        if (slotOf(st.kind, key)) |s| if (inside) break :found s;
        if (inside) return r.m.fail("'{s}' of a {t} is changed", .{ key, st.kind });
        const from = p.at;
        // `alter r1 r`: behind it stands nothing, so the word is the value.
        if (p.takeWord()) |w| if (slotOf(st.kind, w)) |s| if (!p.done()) break :found s;
        p.at = from;
        break :found ir.principalParam(st.kind) orelse
            return r.m.fail("a {t} has no one value", .{st.kind});
    };
    _ = p.equals();
    const v = try p.next(false);
    if (!p.done()) return r.m.fail("'{s}' goes on where it cannot", .{args});
    try change(r, .{ .name = name, .slot = slot, .value = try r.valueOf(v, .param) });
}

/// `alterparam p = 3`: it acts from the next `reset` on.
pub fn alterparam(r: *Run, args: []const u8) Error!void {
    const eq = std.mem.indexOfScalar(u8, args, '=') orelse
        return r.m.fail("it is 'parameter = value'", .{});
    const name = std.mem.trim(u8, args[0..eq], " \t");
    const v = try r.valueOf(try r.eval(args[eq + 1 ..], false), .param);
    if (!r.net.params.contains(name))
        return r.m.fail("no parameter of the netlist itself is called '{s}'", .{name});
    try put(r, &r.pending, .{ .name = name, .value = v });
}

pub fn temperature(r: *Run, v: Value) Error!void {
    return change(r, .{ .value = v });
}

/// `reset`: the netlist read anew, with the parameters as they were altered.
pub fn reset(r: *Run) Error!void {
    var next: std.ArrayList(Edit) = .empty;
    for (r.edits.items) |e| if (isParam(e)) try next.append(r.m.a, e);
    for (r.pending.items) |e| try put(r, &next, e);
    r.pending = .empty;
    const moved = !try sameState(r, r.edits.items, next.items);
    // Random numbers are drawn anew: another run, with nothing changed.
    if (r.runs and (moved or r.net.random or (r.net.open and r.depth > 0)))
        try close(r, !moved);
    r.edits = next;
}

/// A change from here on: what has run so far ran without it. One of a
/// small signal's source is none to an analysis that has no small signal.
fn change(r: *Run, e: Edit) Error!void {
    for (r.edits.items) |old| {
        if (old.same(e) and old.value.eql(e.value)) return;
    }
    const known = for (r.edits.items) |old| {
        if (old.same(e)) break true;
    } else false;
    if (!known) if (original(r, e)) |v| if (v.eql(e.value)) return;
    const quiet = std.mem.startsWith(u8, e.slot, "ac") and !r.small;
    if (r.runs and !quiet) try close(r, false);
    try put(r, &r.edits, e);
}

/// Ends the cards that run with the values there are.
fn close(r: *Run, drawn: bool) Allocator.Error!void {
    try r.segments.append(r.m.a, .{
        .cards = try r.cards.toOwnedSlice(r.m.a),
        .edits = try r.m.a.dupe(Edit, r.edits.items),
        .drawn = drawn,
        .own = r.own,
    });
    r.runs = false;
    r.own = false;
    r.small = false;
    r.first = @intCast(r.plots.items.len);
    r.net.measures = try r.net.own.clone(r.m.a);
}

/// The netlist with the values its script set, and the cards of its runs.
pub fn settle(r: *Run, stmts: []Stmt) Error![]Stmt {
    const a = r.m.a;
    if (r.runs or r.segments.items.len == 0) {
        try close(r, false);
    } else for (r.cards.items) |*c| if (asks(c) and c.kind != .save)
        return r.m.fail("it ends with lines no analysis is behind", .{});
    const all = r.segments.items;
    if (all.len > max_runs) return r.m.fail("it comes to {d} runs", .{all.len});
    if (all.len == 1) return applied(r, stmts, all[0].edits, all[0].cards);
    const cards = try std.mem.concat(a, Stmt, &.{ try apart(r, all), try shared(r, all) });
    for (all[1..]) |s| {
        if (!try sameState(r, s.edits, all[0].edits)) break;
    } else {
        // The same runs again and again, each from other random numbers.
        var mc = try ir.newStmt(a, .montecarlo, r.line);
        const count: Value = .{ .num = try .of(a, @floatFromInt(all.len)) };
        try mc.set(a, schema.slot(.montecarlo, "runs"), count);
        r.report.add(.warning, .caveat, r.line, "script: its {d} runs of one circuit, each " ++
            "after a reset, are a Monte Carlo of as many; the random numbers are others", .{
            all.len,
        });
        return applied(r, stmts, all[0].edits, try std.mem.concat(a, Stmt, &.{ &.{mc}, cards }));
    }
    for (all[0 .. all.len - 1], all[1..]) |s, t| if (s.drawn and
        try sameState(r, s.edits, t.edits))
        return r.m.fail("it draws random numbers anew between runs with other values", .{});
    return try steps(r, stmts, cards) orelse try alters(r, stmts, cards);
}

// ---- private ----

/// Is `c` of the runs at all: not a comment, a note, a file to load or an
/// option, which stands before all of them?
fn asks(c: *const Stmt) bool {
    return c.kind != .comment and c.kind != .simctl and c.kind != .hdl and c.kind != .options;
}

/// The lines of all the runs that ask nothing of one, each once.
fn apart(r: *Run, all: []const Segment) Allocator.Error![]const Stmt {
    var out: std.ArrayList(Stmt) = .empty;
    for (all) |s| for (s.cards) |*c| {
        if (asks(c)) continue;
        for (out.items) |*o| {
            if (o.line == c.line) break;
        } else try out.append(r.m.a, c.*);
    };
    return out.items;
}

/// The cards every run has. What one alone prints or runs the others have
/// beside it; a measurement of one alone would be another's too.
fn shared(r: *Run, all: []const Segment) Error![]const Stmt {
    const a = r.m.a;
    var out: std.ArrayList(Stmt) = .empty;
    for (all[0].cards) |*c| if (asks(c)) try out.append(a, c.*);
    var alike = true;
    for (all[1..]) |s| alike = alike and sameCards(all[0].cards, s.cards);
    // The netlist's analyses run with every value, asked for or not.
    if (r.net.analyses.items.len > 0) for (all) |s| {
        alike = alike and s.own;
    };
    if (alike) return out.items;
    if (r.net.own.count() > 0)
        return r.m.fail("the netlist's own measurements are of one run", .{});
    for (all) |s| for (s.cards) |*c| {
        if (!asks(c)) continue;
        if (c.kind == .measure and !(try inAll(all, c)))
            return r.m.fail("what it measures with one value is not what it measures with " ++
                "another, and a netlist measures the same in every run", .{});
        for (out.items) |*o| {
            if (o.eql(c)) break;
        } else try out.append(a, c.*);
    };
    r.report.add(.warning, .caveat, r.line, "script: it does not ask the same of each of its " ++
        "{d} runs; {s} gives all of it for each", .{ all.len, r.to.name });
    return out.items;
}

/// Does every run ask for `c`?
fn inAll(all: []const Segment, c: *const Stmt) Allocator.Error!bool {
    for (all) |s| for (s.cards) |*o| {
        if (o.eql(c)) break;
    } else return false;
    return true;
}

/// Do two runs ask the same, in whatever order?
fn sameCards(x: []const Stmt, y: []const Stmt) bool {
    for ([_][2][]const Stmt{ .{ x, y }, .{ y, x } }) |pair| for (pair[0]) |*c| {
        if (!asks(c)) continue;
        for (pair[1]) |*o| {
            if (o.eql(c)) break;
        } else return false;
    };
    return true;
}

/// One thing that is not the same in all runs: its value in each, and
/// which of its own values that is, counted as they come.
const Target = struct { key: Edit, in_run: []Value, which: []u32, list: []const Value };

fn targets(r: *Run) Error![]const Target {
    const a = r.m.a;
    var out: std.ArrayList(Target) = .empty;
    for (r.segments.items) |s| for (s.edits) |e| {
        for (out.items) |t| {
            if (t.key.same(e)) break;
        } else {
            const n = r.segments.items.len;
            var t: Target = .{
                .key = e,
                .in_run = try a.alloc(Value, n),
                .which = try a.alloc(u32, n),
                .list = &.{},
            };
            var list: std.ArrayList(Value) = .empty;
            for (r.segments.items, t.in_run, t.which) |own, *v, *k| {
                v.* = for (own.edits) |x| {
                    if (x.same(e)) break x.value;
                } else original(r, e) orelse
                    return r.m.fail("what '{s}' is before it is changed", .{e.name});
                k.* = for (list.items, 0..) |x, i| {
                    if (x.eql(v.*)) break @intCast(i);
                } else @intCast(list.items.len);
                if (k.* == list.items.len) try list.append(a, v.*);
            }
            t.list = list.items;
            try out.append(a, t);
        }
    };
    return out.items;
}

/// The runs as steps over the values, the slowest first; null where they
/// are no product of lists.
fn steps(r: *Run, stmts: []Stmt, cards: []const Stmt) Error!?[]Stmt {
    const a = r.m.a;
    const n = r.segments.items.len;
    var fixed: std.ArrayList(Edit) = .empty;
    var moving: std.ArrayList(Target) = .empty;
    for (try targets(r)) |t| {
        if (t.list.len == 1) {
            try fixed.append(a, .{ .name = t.key.name, .slot = t.key.slot, .value = t.list[0] });
        } else try moving.append(a, t);
    }
    // The fastest first: the one whose second value comes soonest.
    std.sort.block(Target, moving.items, {}, struct {
        fn lt(_: void, x: Target, y: Target) bool {
            const at = std.mem.indexOfScalar(u32, x.which, 1).?;
            return at < std.mem.indexOfScalar(u32, y.which, 1).?;
        }
    }.lt);
    var params: std.ArrayList(Stmt) = .empty;
    var loops: std.ArrayList(Stmt) = .empty;
    var size: usize = 1;
    var i: usize = 0;
    while (i < moving.items.len) {
        const t = moving.items[i];
        // Those that change together, in one step through a parameter.
        var j = i + 1;
        while (j < moving.items.len and std.mem.eql(u32, moving.items[j].which, t.which)) : (j += 1)
            for (moving.items[j].list, t.list) |x, y| if (!x.eql(y)) return null;
        // One thing alone may come back to a value it had.
        const alone = i == 0 and j == moving.items.len;
        const list = if (alone) t.in_run else t.list;
        if (!alone) for (t.which, 0..) |w, k| if (w != (k / size) % t.list.len) return null;
        size *= list.len;
        const direct = j == i + 1 and (t.key.slot.len == 0 or
            std.mem.eql(u8, t.key.slot, principal(r, t.key.name)));
        const key: Edit = if (direct) t.key else .{
            .name = try freeParam(r, t.key),
            .value = list[0],
        };
        if (!direct) {
            try params.append(a, try changed(r, key, &.{key}));
            for (moving.items[i..j]) |m| try fixed.append(a, .{
                .name = m.key.name,
                .slot = m.key.slot,
                .value = .{ .expr = key.name },
            });
        }
        try loops.insert(a, 0, try stepOf(r, key, list));
        i = j;
    }
    if (size != n) return null;
    r.report.add(.info, .oneway, r.line, "script: its {d} runs are {s}'s .step over the values " ++
        "it gives", .{ n, r.to.name });
    const own = try std.mem.concat(a, Stmt, &.{ params.items, loops.items, cards });
    return try applied(r, stmts, fixed.items, own);
}

fn stepOf(r: *Run, key: Edit, list: []const Value) Allocator.Error!Stmt {
    const a = r.m.a;
    var st = try ir.newStmt(a, .step, r.line);
    const slot: []const u8 = if (key.name.len == 0)
        "var"
    else if (key.slot.len == 0) "param" else "src";
    const name = if (key.name.len == 0) "temp" else key.name;
    try st.set(a, schema.slotIndex(.step, slot).?, .{ .atom = name });
    try st.set(a, schema.slot(.step, "values"), .{ .list = list });
    return st;
}

/// Each run behind the first as an `.alter` with what changed before it.
fn alters(r: *Run, stmts: []Stmt, cards: []const Stmt) Error![]Stmt {
    if (!r.to.canWrite(.alter))
        return r.m.fail("its runs are no list of values, and {s} has no .alter", .{r.to.name});
    const a = r.m.a;
    const all = r.segments.items;
    const list = try targets(r);
    var out: std.ArrayList(Stmt) = .empty;
    try out.appendSlice(a, try applied(r, stmts, all[0].edits, cards));
    for (1..all.len) |k| {
        var now: std.ArrayList(Edit) = .empty;
        var moved: std.ArrayList(Stmt) = .empty;
        for (list) |t| try now.append(a, .{
            .name = t.key.name,
            .slot = t.key.slot,
            .value = t.in_run[k],
        });
        for (list, 0..) |t, i| {
            if (t.in_run[k].eql(t.in_run[k - 1])) continue;
            // An element is written whole, once, with all that is set of it.
            const again = for (list[0..i]) |u| {
                if (u.key.slot.len > 0 and std.ascii.eqlIgnoreCase(u.key.name, t.key.name) and
                    !u.in_run[k].eql(u.in_run[k - 1])) break true;
            } else false;
            if (!again) try moved.append(a, try changed(r, now.items[i], now.items));
        }
        var st = try ir.newStmt(a, .alter, r.line);
        st.body = moved.items;
        try out.append(a, st);
    }
    r.report.add(.info, .oneway, r.line, "script: its {d} runs are the netlist's and {s}'s " ++
        ".alter for each after it", .{ all.len, r.to.name });
    return out.items;
}

/// The statement that says `e`: the element with every value set of it, a
/// parameter, the temperature.
fn changed(r: *Run, e: Edit, all: []const Edit) Allocator.Error!Stmt {
    const a = r.m.a;
    if (e.name.len == 0) {
        var st = try ir.newStmt(a, .options, r.line);
        try st.set(a, schema.slot(.options, "temp"), e.value);
        return st;
    }
    if (e.slot.len == 0) {
        var st = try ir.newStmt(a, .param, r.line);
        const one: ir.Param = .{ .key = e.name, .val = e.value };
        try st.set(a, schema.slot(.param, "params"), .{ .params = try a.dupe(ir.Param, &.{one}) });
        return st;
    }
    var st = r.net.devices.get(e.name).?.*;
    try st.own(a);
    st.tail = "";
    for (all) |x| if (x.slot.len > 0 and std.ascii.eqlIgnoreCase(x.name, e.name))
        try st.set(a, schema.slotIndex(st.kind, x.slot).?, x.value);
    return st;
}

/// The netlist with `edits` made where it says the values, and `cards` at
/// the place of its first script, which is left out.
fn applied(
    r: *Run,
    stmts: []Stmt,
    edits: []const Edit,
    cards: []const Stmt,
) Allocator.Error![]Stmt {
    const a = r.m.a;
    var out: std.ArrayList(Stmt) = .empty;
    const made = try a.alloc(bool, edits.len);
    @memset(made, false);
    var placed = false;
    for (stmts) |*st| {
        if (st.kind == .script) {
            if (!placed) try out.append(a, st.*);
            placed = true;
            continue;
        }
        var s = st.*;
        for (edits, made) |e, *is| is.* = try apply(a, &s, e) or is.*;
        try out.append(a, s);
    }
    var more: std.ArrayList(Stmt) = .empty;
    for (edits, made) |e, is| if (!is) try more.append(a, try changed(r, e, &.{e}));
    try more.appendSlice(a, cards);
    // The script's own place, by its kind until here.
    for (out.items, 0..) |*s, i| if (s.kind == .script) {
        _ = out.orderedRemove(i);
        try out.insertSlice(a, i, more.items);
        break;
    };
    return out.items;
}

/// Makes `e` in `st`, where that says it.
fn apply(a: Allocator, st: *Stmt, e: Edit) Allocator.Error!bool {
    if (e.name.len == 0) {
        const slot = schema.slot(.options, "temp");
        if (st.kind != .options or st.at(slot) == .none) return false;
        try st.own(a);
        try st.set(a, slot, e.value);
        return true;
    }
    if (e.slot.len > 0) {
        if (schema.info(st.kind).class != .device or st.get("name") != .atom) return false;
        if (!std.ascii.eqlIgnoreCase(st.get("name").atom, e.name)) return false;
        try st.own(a);
        try st.set(a, schema.slotIndex(st.kind, e.slot).?, e.value);
        return true;
    }
    if (st.kind != .param or st.get("params") != .params) return false;
    const old = st.get("params").params;
    const at = for (old, 0..) |p, i| {
        if (std.ascii.eqlIgnoreCase(p.key, e.name)) break i;
    } else return false;
    const ps = try a.dupe(ir.Param, old);
    ps[at].val = e.value;
    try st.own(a);
    try st.set(a, schema.slot(.param, "params"), .{ .params = ps });
    return true;
}

/// What the netlist itself gives the thing `e` sets; null where it is no
/// one value.
fn original(r: *const Run, e: Edit) ?Value {
    if (e.name.len == 0) {
        for (r.stmts) |*st| if (st.kind == .options and st.get("temp") != .none)
            return st.get("temp");
        for (r.from.implied) |im| if (im.kind == .options and
            im.slot == schema.slot(.options, "temp")) return .{ .num = .init(im.text, 0) };
        return null;
    }
    if (e.slot.len == 0) {
        for (r.stmts) |*st| if (st.kind == .param and st.get("params") == .params)
            for (st.get("params").params) |p|
                if (std.ascii.eqlIgnoreCase(p.key, e.name)) return p.val;
        return null;
    }
    const st = r.net.devices.get(e.name) orelse return null;
    const v = st.at(schema.slotIndex(st.kind, e.slot) orelse return null);
    if (v != .none) return v;
    const source = st.kind == .vsource or st.kind == .isource;
    const at_rest = source and (std.mem.startsWith(u8, e.slot, "ac") or st.get("wave") == .none);
    return if (at_rest) .{ .num = .init("0", 0) } else null;
}

fn sameState(r: *const Run, x: []const Edit, y: []const Edit) Allocator.Error!bool {
    for ([_][2][]const Edit{ .{ x, y }, .{ y, x } }) |pair| for (pair[0]) |e| {
        const other = for (pair[1]) |o| {
            if (o.same(e)) break o.value;
        } else original(r, e) orelse return false;
        if (!other.eql(e.value)) return false;
    };
    return true;
}

fn isParam(e: Edit) bool {
    return e.name.len > 0 and e.slot.len == 0;
}

fn put(r: *Run, list: *std.ArrayList(Edit), e: Edit) Allocator.Error!void {
    for (list.items) |*old| if (old.same(e)) {
        old.value = e.value;
        return;
    };
    try list.append(r.m.a, e);
}

/// The slot a word of `alter` names in an element of `kind`.
fn slotOf(kind: schema.Kind, word: []const u8) ?[]const u8 {
    const words = [_]struct { []const u8, []const u8 }{
        .{ "dc", "dc" },           .{ "ac", "acmag" },      .{ "acmag", "acmag" },
        .{ "acphase", "acphase" }, .{ "r", "r" },           .{ "resistance", "r" },
        .{ "c", "c" },             .{ "capacitance", "c" }, .{ "l", "l" },
        .{ "inductance", "l" },
    };
    for (words) |w| if (std.ascii.eqlIgnoreCase(w[0], word) and
        schema.slotIndex(kind, w[1]) != null) return w[1];
    return null;
}

/// The slot a step over the element itself sets; "" of a source with a
/// waveform, which such a step would hold at its value (run: `.step v1` in
/// circuit-spice 3fbd031d, beside a pulse).
fn principal(r: *const Run, name: []const u8) []const u8 {
    const st = r.net.devices.get(name) orelse return "";
    if (st.get("wave") != .none) return "";
    return ir.principalParam(st.kind) orelse "";
}

/// A name for the parameter a step goes through: `vin_ac`.
fn freeParam(r: *Run, e: Edit) Allocator.Error![]const u8 {
    var n: usize = 0;
    // Bounded by the parameters there are.
    while (true) : (n += 1) {
        const name = if (n == 0)
            try std.fmt.allocPrint(r.m.a, "{s}_{s}", .{ e.name, e.slot })
        else
            try std.fmt.allocPrint(r.m.a, "{s}_{s}{d}", .{ e.name, e.slot, n });
        if (r.net.params.contains(name)) continue;
        try r.net.params.put(r.m.a, name, {});
        return name;
    }
}
