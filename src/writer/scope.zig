//! Parameters of subcircuits, for a target that looks a name up in other
//! places than the netlist's own simulator does (`lookup`), or lets an
//! instance set fewer of them (`derived`). Each value stays what it was:
//!
//! - a name found in a calling subcircuit, for a target that does not look
//!   there: a parameter `x__up` of the called one, given by its instances;
//! - a name of the netlist's, for a target that would find a caller's
//!   first: the netlist's parameter under a second name, `x__top`;
//! - a parameter of a subcircuit that one of the netlist's overrides, for a
//!   target where it does not: left out, on the header and the instances;
//!   and the other way round, the target's option that says so;
//! - a parameter an instance sets whose default names another, for a target
//!   that refuses that: declared and read as its grammar says;
//! - a parameter an instance leaves to its default, for a target that would
//!   take the netlist's of the name in another's default (`states`): said.
//!
//! What the subcircuits declare and use is gathered beforehand
//! (`ir.Scopes`); a subcircuit is then changed alone, as it comes.

const std = @import("std");
const dialects = @import("dialects");
const grammar = @import("grammar");
const schema = @import("schema");
const ir = @import("ir");
const tree = @import("tree");
const expr = @import("expr");
const renames_file = @import("renames.zig");
const statement = @import("statement.zig");
const Allocator = std.mem.Allocator;
const Grammar = grammar.Grammar;
const Lookup = grammar.Lookup;
const Stmt = ir.Stmt;
const Sub = ir.Sub;
const Writer = statement.Writer;
const Map = renames_file.CaselessMap;
const assert = std.debug.assert;

/// What is to be done for one netlist and one target.
pub const Scoping = struct {
    scopes: *const ir.Scopes,
    /// What becomes of a name found in a caller (`Sub.up`).
    up: enum { same, given, second, unknown } = .same,
    /// One of the netlist's wins over a subcircuit's own, and here not.
    top_wins: bool = false,
    /// Why a multiplier of the instance takes the place of a device's own in
    /// the netlist's simulator, where it does and in the target it does not.
    replaces: []const u8 = "",
    /// The option of the target to look names up as the source does.
    option: ?*const Lookup = null,
};

/// How many defaults may name one another in a row.
const defaults_max = 16;

/// Do the two look parameters up otherwise, or does the target take fewer
/// from an instance? Else nothing need be gathered.
pub fn wanted(source: ?*const Grammar, target: *const Grammar) bool {
    if (target.derived != null or target.states_default.len > 0) return true;
    if (target.multiplier_declared.len > 0) return true;
    const from = orderOf(source, &.{});
    const to = orderOf(target, &.{});
    return !std.mem.eql(schema.Place, from, to);
}

/// What the netlist with these `scopes` and top-level `options` needs.
pub fn settle(
    perm: Allocator,
    target: *const Grammar,
    source: ?*const Grammar,
    scopes: *ir.Scopes,
    options: []const Stmt,
) Allocator.Error!Scoping {
    var out: Scoping = .{ .scopes = scopes };
    assert(source != target);
    const from = orderOf(source, options);
    var to = orderOf(target, &.{});
    // The option that has the target look as the source does, or as near as
    // it can: whether the netlist's wins is the first question.
    if (from.len > 0 and to.len > 0 and (from[0] == .top) != (to[0] == .top)) {
        for (target.lookups[1..]) |*l| {
            if ((l.order[0] == .top) != (from[0] == .top)) continue;
            out.option = l;
            to = l.order;
            break;
        }
    }
    if (source) |g| if (target.multiplier_replaces.len == 0) {
        out.replaces = g.multiplier_replaces;
    };
    const from_top = from.len > 0 and from[0] == .top;
    out.top_wins = from_top and to.len > 0 and to[0] != .top;
    try findUps(perm, scopes);
    const from_up = std.mem.indexOfScalar(schema.Place, from, .caller) != null;
    const to_up = std.mem.indexOfScalar(schema.Place, to, .caller) != null;
    if (from.len == 0 or to.len == 0) out.up = if (from.len == to.len) .same else .unknown;
    if (from.len > 0 and to.len > 0 and from_up != to_up) out.up = if (from_up) .given else .second;
    return out;
}

/// The statements that go before the netlist's first: the target's option,
/// and the netlist's parameters under their second names.
pub fn first(w: *Writer, s: *const Scoping) Allocator.Error![]const Stmt {
    const a = w.perm;
    assert(!w.library);
    var out: std.ArrayList(Stmt) = .empty;
    const params = schema.slot(.options, "params");
    const holds = w.used[@backingInt(ir.Kind.subckt)] or w.used[@backingInt(ir.Kind.include)] or
        w.used[@backingInt(ir.Kind.lib)];
    if (s.option) |l| if (holds) {
        var st = try ir.newStmt(a, .options, 0);
        // The target's own option, not one of the netlist's dialect.
        st.dialect = try dialects.intern(w.g.name) orelse 0;
        try st.set(a, params, .{ .params = try a.dupe(
            ir.Param,
            &.{.{ .key = l.option, .val = .{ .atom = l.value } }},
        ) });
        try out.append(a, st);
        w.report.add(.info, .oneway, 0, "options: {s}={s} has {s} look a subcircuit's " ++
            "parameters up as the netlist's own simulator does", .{ l.option, l.value, w.g.name });
    };
    if (s.up != .second) return out.items;
    var seconds: std.ArrayList(ir.Param) = .empty;
    var it = s.scopes.top.keyIterator();
    while (it.next()) |x| {
        if (!anyUp(s.scopes, x.*)) continue;
        try seconds.append(a, .{
            .key = try a.print("{s}__top", .{x.*}),
            .val = .{ .expr = x.* },
        });
        w.report.add(.info, .oneway, 0, "parameter '{s}': {s} would take a calling " ++
            "subcircuit's in its place, so subcircuits read it as {s}__top", .{
            x.*, w.g.name, x.*,
        });
    }
    if (seconds.items.len > 0) {
        var st = try ir.newStmt(a, .param, 0);
        try st.set(a, schema.slot(.param, "params"), .{ .params = seconds.items });
        try out.append(a, st);
    }
    return out.items;
}

/// The next top-level statements with the parameters of their subcircuits,
/// and of the instances of them, as `s` says.
pub fn apply(w: *Writer, s: *const Scoping, stmts: []Stmt) Allocator.Error![]Stmt {
    return body(w, s, stmts, null);
}

// ---- private ----

/// Where `g` looks a parameter up in a netlist with these options; none
/// where its grammar does not say. A netlist of no dialect is one of
/// lexical scopes.
fn orderOf(g_in: ?*const Grammar, options: []const Stmt) []const schema.Place {
    const g = g_in orelse return &.{ .own, .top };
    if (g.lookups.len == 0) return &.{};
    for (g.lookups[1..]) |*l| for (options) |*st| {
        if (st.kind != .options or st.get("params") != .params) continue;
        for (st.get("params").params) |p| {
            if (!std.ascii.eqlIgnoreCase(p.key, l.option)) continue;
            const v: []const u8 = switch (p.val) {
                .atom, .expr, .str => |x| x,
                else => continue,
            };
            if (std.ascii.eqlIgnoreCase(v, l.value)) return l.order;
        }
    };
    return g.lookups[0].order;
}

/// Fills `Sub.up`: the names a subcircuit uses, or passes on to one it
/// calls, that it has not and a subcircuit it is called from has.
fn findUps(perm: Allocator, scopes: *ir.Scopes) Allocator.Error!void {
    // Only a name some subcircuit declares can come from a caller.
    var anyone: ir.CaselessSet = .empty;
    var it = scopes.subs.valueIterator();
    while (it.next()) |s| {
        var own = s.*.own.keyIterator();
        while (own.next()) |x| try anyone.put(perm, x.*, {});
    }
    const Needs = std.AutoArrayHashMapUnmanaged(*Sub, ir.CaselessSet);
    var needs: Needs = .empty;
    it = scopes.subs.valueIterator();
    while (it.next()) |s| {
        var free: ir.CaselessSet = .empty;
        var used = s.*.used.keyIterator();
        while (used.next()) |x| {
            if (anyone.contains(x.*) and !s.*.own.contains(x.*)) try free.put(perm, x.*, {});
        }
        try needs.put(perm, s.*, free);
    }
    // What a called one needs and the caller has not, the caller needs.
    // Bound: each round adds a name to a subcircuit, or is the last.
    while (true) {
        var grew = false;
        for (needs.keys(), needs.values()) |s, *mine| {
            var calls = s.calls.keyIterator();
            while (calls.next()) |c| {
                const called = scopes.subs.get(c.*) orelse continue;
                if (called == s) continue;
                var theirs = needs.getPtr(called).?.keyIterator();
                while (theirs.next()) |x| {
                    if (s.own.contains(x.*) or mine.contains(x.*)) continue;
                    try mine.put(perm, x.*, {});
                    grew = true;
                }
            }
        }
        if (!grew) break;
    }
    assert(needs.count() <= scopes.subs.count());
    // Of those, the ones a caller has, or itself has from a caller.
    // Bound: as above.
    while (true) {
        var grew = false;
        for (needs.keys()) |s| {
            var calls = s.calls.keyIterator();
            while (calls.next()) |c| {
                const called = scopes.subs.get(c.*) orelse continue;
                var theirs = needs.getPtr(called).?.keyIterator();
                while (theirs.next()) |x| {
                    if (!s.own.contains(x.*) and !s.up.contains(x.*)) continue;
                    if ((try called.up.getOrPut(perm, x.*)).found_existing) continue;
                    grew = true;
                }
            }
        }
        if (!grew) break;
    }
}

fn anyUp(scopes: *const ir.Scopes, x: []const u8) bool {
    var it = scopes.subs.valueIterator();
    while (it.next()) |s| if (s.*.up.contains(x)) return true;
    return false;
}

/// `stmts`, the body of `owner` (null: the top level), changed.
// Recursion: bounded by the nesting of blocks, ir.max_depth
fn body(w: *Writer, s: *const Scoping, stmts: []Stmt, owner: ?*const Sub) Allocator.Error![]Stmt {
    var out: ?[]Stmt = null;
    assert(owner != null or w.depth == 0);
    for (stmts, 0..) |*st, i| {
        const new: ?Stmt = switch (st.kind) {
            .instance => if (s.scopes.sub(st.get("master"))) |to|
                try instance(w, s, st, to, owner)
            else
                null,
            .subckt => if (s.scopes.sub(st.get("name"))) |sub|
                try subckt(w, s, st, sub)
            else
                null,
            else => inner: {
                if (st.body.len == 0) break :inner null;
                const b = try body(w, s, st.body, owner);
                if (b.ptr == st.body.ptr) break :inner null;
                var c = st.*;
                c.body = b;
                break :inner c;
            },
        };
        const n = new orelse continue;
        if (out == null) out = try w.arena.dupe(Stmt, stmts);
        out.?[i] = n;
    }
    return out orelse stmts;
}

/// An instance of `to` in `owner`, given what `to` takes from a caller,
/// and not what the netlist's own overrides.
fn instance(
    w: *Writer,
    s: *const Scoping,
    st: *const Stmt,
    to: *const Sub,
    owner: ?*const Sub,
) Allocator.Error!?Stmt {
    assert(st.kind == .instance);
    const a = w.arena;
    const slot = schema.slot(.instance, "params");
    const given: []const ir.Param = if (st.at(slot) == .params) st.at(slot).params else &.{};
    var ps: std.ArrayList(ir.Param) = .empty;
    var changed = false;
    for (given) |p| {
        if (s.top_wins and s.scopes.top.contains(p.key) and to.own.contains(p.key))
            changed = true
        else
            try ps.append(a, p);
    }
    if (s.up == .given) if (owner) |o| {
        var it = to.up.keyIterator();
        while (it.next()) |x| {
            if (!o.own.contains(x.*) and !o.up.contains(x.*)) continue;
            // Read in the caller, whose own renames come after this.
            try ps.append(a, .{ .key = try a.print("{s}__up", .{x.*}), .val = .{ .expr = x.* } });
            changed = true;
        }
    };
    if (w.g.states_default.len > 0) {
        var it = to.named.keyIterator();
        while (it.next()) |x| {
            if (!to.own.contains(x.*) or !s.scopes.top.contains(x.*)) continue;
            const set = for (given) |p| {
                if (std.ascii.eqlIgnoreCase(p.key, x.*)) break true;
            } else false;
            if (set) continue;
            const v = try defaultOf(w, st, to, owner, x.*, 0) orelse continue;
            try ps.append(a, .{ .key = x.*, .val = v });
            changed = true;
        }
    }
    if (!changed) return null;
    std.mem.sort(ir.Param, ps.items[@min(ps.items.len, given.len)..], {}, byKey);
    var c = st.*;
    try c.own(a);
    try c.set(a, slot, if (ps.items.len > 0) .{ .params = ps.items } else .none);
    return c;
}

/// The value parameter `x` of `to` has in its instance `st`, which leaves it
/// to its default, in terms its caller can say: the parameters the default
/// names are given their own values. Null, with a warning, where the caller
/// has another of a name the default takes from the netlist.
// Recursion: bounded by `defaults_max`
fn defaultOf(
    w: *Writer,
    st: *const Stmt,
    to: *const Sub,
    owner: ?*const Sub,
    x: []const u8,
    depth: u8,
) Allocator.Error!?ir.Value {
    assert(depth <= defaults_max);
    const v = to.values.get(x) orelse return null;
    if (v != .expr or depth == defaults_max) return if (v == .expr) null else v;
    const text = v.expr;
    var out: std.ArrayList(u8) = .empty;
    var copied: usize = 0;
    var it: tree.Names = .{ .text = text };
    while (it.next()) |n| {
        const given = st.get("params");
        const set: ?ir.Value = if (given != .params) null else for (given.params) |p| {
            if (std.ascii.eqlIgnoreCase(p.key, n.word)) break p.val;
        } else null;
        const own = if (set) |y| y else if (to.own.contains(n.word))
            try defaultOf(w, st, to, owner, n.word, depth + 1) orelse return null
        else {
            if (owner == null or !owner.?.own.contains(n.word)) continue;
            w.report.add(.warning, .ambiguous, st.line, "instance '{s}': the default of " ++
                "parameter '{s}' takes '{s}' from the netlist, and the calling subcircuit has " ++
                "one of the name; {s}", .{ st.get("name").atom, x, n.word, w.g.states_default });
            return null;
        };
        try out.print(w.arena, "{s}({s})", .{
            text[copied..n.from],
            try expr.canonText(w.arena, own),
        });
        copied = n.to;
    }
    try out.appendSlice(w.arena, text[copied..]);
    return .{ .expr = out.items };
}

/// Subcircuit `st` with its header and its body changed.
// Recursion: bounded by the nesting of blocks, ir.max_depth
fn subckt(
    w: *Writer,
    s: *const Scoping,
    st: *const Stmt,
    sub: *const Sub,
) Allocator.Error!?Stmt {
    assert(st.kind == .subckt);
    const a = w.arena;
    const name = st.get("name").atom;
    var renames: Map = .empty;
    var ups: std.ArrayList(ir.Param) = .empty;
    var it = sub.up.keyIterator();
    while (it.next()) |x| switch (s.up) {
        .same => {},
        .unknown => w.report.add(.warning, .ambiguous, st.line, "subckt '{s}': parameter " ++
            "'{s}' is not its own, and a subcircuit it is called from has one; whose value " ++
            "it takes is not known for both {s} and {s}", .{ name, x.*, w.source, w.g.name }),
        .second => if (s.scopes.top.contains(x.*))
            try renames.put(a, x.*, try a.print("{s}__top", .{x.*})),
        .given => {
            const up = try a.print("{s}__up", .{x.*});
            const top = s.scopes.top.contains(x.*);
            if (w.g.derived != null and top) {
                // Its default names another too: the netlist's.
                const read = try a.print("{s}{s}", .{ up, w.g.derived.?.suffix });
                try renames.put(a, x.*, read);
                try declareAs(w, st, .{ .key = up, .val = .{ .expr = x.* } }, read, &ups);
            } else {
                try renames.put(a, x.*, up);
                const none: ir.Value = .{ .num = .init("0", 0) };
                try ups.append(a, .{ .key = up, .val = if (top) .{ .expr = x.* } else none });
            }
            w.report.add(.info, .oneway, st.line, "subckt '{s}': parameter '{s}' is one of the " ++
                "subcircuits it is called from, where {s} does not look: written as a " ++
                "parameter {s} that its instances give", .{ name, x.*, w.g.name, up });
        },
    };
    if (s.replaces.len > 0 and sub.given.contains("m") and !sub.own.contains("m"))
        for (st.body) |*d| if (hasOwn(d, "m"))
            w.report.add(.warning, .caveat, d.line, "subckt '{s}': a device in it has a " ++
                "multiplier, and an instance of it another: {s}", .{ name, s.replaces });
    var c = st.*;
    c.body = try body(w, s, st.body, sub);
    var changed = c.body.ptr != st.body.ptr;
    if (s.top_wins) changed = try overridden(w, s, &c, sub) or changed;
    changed = try settable(w, &c, sub, &renames) or changed;
    if (renames.count() == 0) return if (changed) c else null;
    c = try renames_file.uses(a, &c, &renames) orelse c;
    if (ups.items.len > 0) {
        const slot = schema.slot(.subckt, "params");
        if (c.at(slot) == .params) try ups.insertSlice(a, 0, c.at(slot).params);
        try c.own(a);
        try c.set(a, slot, .{ .params = ups.items });
    }
    return c;
}

/// Leaves out of `c`'s header and body the parameters one of the netlist's
/// overrides. Whether there are any.
fn overridden(w: *Writer, s: *const Scoping, c: *Stmt, sub: *const Sub) Allocator.Error!bool {
    assert(s.top_wins);
    const drop = struct {
        fn from(a: Allocator, st: *Stmt, top: *const ir.CaselessSet) Allocator.Error!bool {
            const slot = schema.slotOf(st.kind, "params").?;
            if (st.at(slot) != .params) return false;
            const all = st.at(slot).params;
            var ps: std.ArrayList(ir.Param) = try .initCapacity(a, all.len);
            for (all) |p| if (!top.contains(p.key)) ps.appendAssumeCapacity(p);
            if (ps.items.len == all.len) return false;
            try st.own(a);
            try st.set(a, slot, if (ps.items.len > 0) .{ .params = ps.items } else .none);
            return true;
        }
    };
    var any = false;
    var it = sub.own.keyIterator();
    while (it.next()) |x| any = any or s.scopes.top.contains(x.*);
    if (!any) return false;
    w.report.add(.info, .oneway, c.line, "subckt '{s}': a parameter of the netlist overrides " ++
        "its own of the same name in {s}, and not in {s}: its own is not written", .{
        c.get("name").atom, w.source, w.g.name,
    });
    _ = try drop.from(w.arena, c, &s.scopes.top);
    c.body = try w.arena.dupe(Stmt, c.body);
    for (c.body) |*st| if (st.kind == .param) {
        _ = try drop.from(w.arena, st, &s.scopes.top);
    };
    return true;
}

/// The parameters of `c` an instance sets and the target would refuse it
/// to (`derived`), declared as its grammar says; `renames` gets the names
/// they are read under. In a library, whose instances are elsewhere, every
/// one of the header.
fn settable(w: *Writer, c: *Stmt, sub: *const Sub, renames: *Map) Allocator.Error!bool {
    const d = w.g.derived orelse return false;
    const a = w.arena;
    var n: usize = 0;
    var it = sub.derived.keyIterator();
    while (it.next()) |x| {
        const set = sub.given.contains(x.*) or (w.library and sub.header.contains(x.*));
        if (!set) continue;
        try renames.put(a, x.*, try a.print("{s}{s}", .{ x.*, d.suffix }));
        n += 1;
    }
    if (n == 0) return false;
    assert(n <= renames.count());
    w.report.add(.info, .oneway, c.line, "subckt '{s}': {d} parameter{s} an instance sets " ++
        "{s} a default that names others, which {s} lets no instance set: declared as {s} and " ++
        "read under the name with {s} after it", .{
        c.get("name").atom,
        n,
        if (n == 1) "" else "s",
        if (n == 1) "has" else "have",
        w.g.name,
        d.given,
        d.suffix,
    });
    try declared(w, c, c, renames);
    c.body = try a.dupe(Stmt, c.body);
    for (c.body) |*st| if (st.kind == .param) try declared(w, st, c, renames);
    return true;
}

/// The parameter list of `st` with each one of `renames` it declares by a
/// name of the dialect's own (`Derived`): `k=""` and `k__v=...`.
fn declared(w: *Writer, st: *Stmt, of: *const Stmt, renames: *const Map) Allocator.Error!void {
    const a = w.arena;
    const slot = schema.slotOf(st.kind, "params").?;
    if (st.at(slot) != .params) return;
    var ps: std.ArrayList(ir.Param) = .empty;
    for (st.at(slot).params) |p| {
        const read = renames.get(p.key) orelse {
            try ps.append(a, p);
            continue;
        };
        const default = try renames_file.text(a, p.val, renames);
        try declareAs(w, of, .{ .key = p.key, .val = .{ .expr = default } }, read, &ps);
    }
    assert(ps.items.len >= st.at(slot).params.len);
    try st.own(a);
    try st.set(a, slot, .{ .params = ps.items });
}

/// Parameter `p` of `of` onto `out` in the form an instance may set
/// (`Derived`): under its own name, and read under `read`.
fn declareAs(
    w: *Writer,
    of: *const Stmt,
    p: ir.Param,
    read: []const u8,
    out: *std.ArrayList(ir.Param),
) Allocator.Error!void {
    const d = w.g.derived.?;
    assert(p.val == .expr);
    var e = w.emitter(w.arena, of);
    const text = try fill(w.arena, d.text, p.key, try e.exprText(p.val.expr));
    try out.append(w.arena, .{ .key = p.key, .val = .{ .atom = d.given } });
    try out.append(w.arena, .{ .key = read, .val = .{ .atom = text } });
}

/// `text` with `x` as the parameter's name and `value` as its default, in
/// parentheses: it is one value of a list.
fn fill(a: Allocator, text: []const u8, x: []const u8, value: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    try out.append(a, '(');
    var i: usize = 0;
    while (i < text.len) {
        var j = i;
        while (j < text.len and (std.ascii.isAlphanumeric(text[j]) or text[j] == '_')) j += 1;
        const word = text[i..j];
        try out.appendSlice(a, if (std.mem.eql(u8, word, "x"))
            x
        else if (std.mem.eql(u8, word, "value")) value else if (j > i) word else text[i .. i + 1]);
        i = @max(j, i + 1);
    }
    try out.append(a, ')');
    assert(out.items.len >= 2);
    return out.items;
}

/// Is `st` a device, or an instance, with a parameter `key` of its own?
fn hasOwn(st: *const Stmt, key: []const u8) bool {
    if (schema.info(st.kind).class != .device or st.get("params") != .params) return false;
    for (st.get("params").params) |p| if (std.ascii.eqlIgnoreCase(p.key, key)) return true;
    return false;
}

fn byKey(_: void, x: ir.Param, y: ir.Param) bool {
    return std.ascii.lessThanIgnoreCase(x.key, y.key);
}
