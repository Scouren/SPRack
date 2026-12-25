//! Which parameters each subcircuit of a netlist declares, uses and is
//! given (`Scopes`), gathered from its statements: what tells whether two
//! simulators that look a name up in other places read another value.

const std = @import("std");
const schema = @import("schema");
const tree = @import("tree");
const ir = @import("ir.zig");
const Allocator = std.mem.Allocator;
const CaselessSet = ir.CaselessSet;
const Keep = ir.Keep;
const Stmt = ir.Stmt;
const Value = ir.Value;
const assert = std.debug.assert;

pub const ValueMap = std.HashMapUnmanaged(
    []const u8,
    Value,
    ir.Caseless,
    std.hash_map.default_max_load_percentage,
);

/// A subcircuit's parameters, by name.
pub const Sub = struct {
    /// Declared on its header or inside it.
    own: CaselessSet = .empty,
    /// Those whose value names another parameter, and those of them on the
    /// header.
    derived: CaselessSet = .empty,
    header: CaselessSet = .empty,
    /// The value it gives each of its own, the last where there are two.
    values: ValueMap = .empty,
    /// Those of any subcircuit that a value it gives one of its own names.
    named: CaselessSet = .empty,
    /// Named in its expressions, its own among them.
    used: CaselessSet = .empty,
    /// Given to it by an instance.
    given: CaselessSet = .empty,
    /// The subcircuits it holds instances of, and the kinds of its devices.
    calls: CaselessSet = .empty,
    kinds: std.enums.EnumSet(ir.Kind) = .empty,
    /// Not its own, and a subcircuit it is called from has one of the name
    /// (`writer/scope.zig`).
    up: CaselessSet = .empty,

    /// Declares parameter `p`, on the header or inside.
    pub fn declare(o: *Sub, k: Keep, p: ir.Param, header: bool) Allocator.Error!void {
        try ir.putName(&o.own, k.perm, k.src, p.key);
        try o.values.put(k.perm, o.own.getKey(p.key).?, try ir.cloneValue(k, p.val));
        if (!try uses(k, &o.used, p.val)) return;
        _ = try uses(k, &o.named, p.val);
        try ir.putName(&o.derived, k.perm, k.src, p.key);
        if (header) try ir.putName(&o.header, k.perm, k.src, p.key);
        assert(o.named.count() > 0);
    }
};

pub const Scopes = struct {
    subs: std.HashMapUnmanaged(
        []const u8,
        *Sub,
        ir.Caseless,
        std.hash_map.default_max_load_percentage,
    ) = .empty,
    /// The parameters of the top level.
    top: CaselessSet = .empty,

    /// What `stmts`, the next at the top level, say.
    pub fn add(s: *Scopes, k: Keep, stmts: []const Stmt) Allocator.Error!void {
        for (stmts) |*st| try s.note(k, st, null);
    }

    pub fn sub(s: *const Scopes, name: Value) ?*Sub {
        return if (name == .atom) s.subs.get(name.atom) else null;
    }

    /// The entry of the subcircuit `name`, made if there is none.
    pub fn entry(s: *Scopes, k: Keep, name: []const u8) Allocator.Error!*Sub {
        const e = try s.subs.getOrPut(k.perm, name);
        if (!e.found_existing) {
            e.key_ptr.* = try k.text(name);
            e.value_ptr.* = try k.perm.create(Sub);
            e.value_ptr.*.* = .{};
        }
        assert(s.subs.contains(name));
        return e.value_ptr.*;
    }

    // ---- private ----

    /// `owner`: the subcircuit whose body `st` stands in.
    // Recursion: bounded by the nesting of blocks, ir.max_depth
    fn note(s: *Scopes, k: Keep, st: *const Stmt, owner: ?*Sub) Allocator.Error!void {
        var inside = owner;
        switch (st.kind) {
            .subckt => {
                const name = st.get("name");
                if (name != .atom) return;
                inside = try s.entry(k, name.atom);
                for (paramsOf(st)) |p| try inside.?.declare(k, p, true);
            },
            .param => for (paramsOf(st)) |p| if (owner) |o|
                try o.declare(k, p, false)
            else
                try ir.putName(&s.top, k.perm, k.src, p.key),
            .instance => {
                const master = st.get("master");
                if (master != .atom) return;
                const to = try s.entry(k, master.atom);
                for (paramsOf(st)) |p| {
                    try ir.putName(&to.given, k.perm, k.src, p.key);
                    if (owner) |o| _ = try uses(k, &o.used, p.val);
                }
                if (owner) |o| try ir.putName(&o.calls, k.perm, k.src, master.atom);
            },
            else => if (owner) |o| {
                if (schema.info(st.kind).class == .device) o.kinds.insert(st.kind);
                for (0..schema.info(st.kind).slots.len) |i| _ = try uses(k, &o.used, st.at(i));
            },
        }
        for (st.body) |*c| try s.note(k, c, inside);
    }
};

// ---- private ----

fn paramsOf(st: *const Stmt) []const ir.Param {
    const v = st.get("params");
    return if (v == .params) v.params else &.{};
}

/// Notes in `set` the parameters the expressions of `v` name; whether there
/// are any.
// Recursion: bounded by the nesting of a value's lists, ir.max_depth
fn uses(k: Keep, set: *CaselessSet, v: Value) Allocator.Error!bool {
    var any = false;
    switch (v) {
        .expr => |text| {
            var it: tree.Names = .{ .text = text };
            while (it.next()) |n| {
                try ir.putName(set, k.perm, k.src, n.word);
                any = true;
            }
        },
        .list => |l| for (l) |x| {
            if (try uses(k, set, x)) any = true;
        },
        .params => |ps| for (ps) |p| {
            if (try uses(k, set, p.val)) any = true;
        },
        .none, .atom, .num, .str => {},
    }
    return any;
}

test "what subcircuits declare, use and are given" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const params = schema.slot(.subckt, "params");
    var r = try ir.newStmt(a, .resistor, 3);
    try r.set(a, schema.slot(.resistor, "r"), .{ .expr = "k*W + v(q)" });
    var x = try ir.newStmt(a, .instance, 4);
    try x.set(a, schema.slot(.instance, "master"), .{ .atom = "leaf" });
    try x.set(a, schema.slot(.instance, "params"), .{
        .params = &.{.{ .key = "m1", .val = .{ .expr = "z" } }},
    });
    var body = [_]Stmt{ r, x };
    var st = try ir.newStmt(a, .subckt, 2);
    try st.set(a, schema.slot(.subckt, "name"), .{ .atom = "Cell" });
    try st.set(a, params, .{ .params = &.{
        .{ .key = "r", .val = .{ .num = .init("1", 3) } },
        .{ .key = "k", .val = .{ .expr = "r*2" } },
    } });
    st.body = &body;
    var s: Scopes = .{};
    try s.add(.{ .perm = a, .src = null }, &.{st});
    const cell = s.sub(.{ .atom = "cell" }).?;
    try std.testing.expect(cell.own.contains("R") and cell.derived.contains("k"));
    try std.testing.expect(!cell.derived.contains("r") and cell.header.contains("k"));
    try std.testing.expect(cell.used.contains("w") and cell.used.contains("z"));
    try std.testing.expect(!cell.used.contains("q") and cell.calls.contains("LEAF"));
    try std.testing.expect(s.sub(.{ .atom = "leaf" }).?.given.contains("m1"));
}
