//! Parameters under other names: in a value, in a statement with all it
//! holds, and as the text of an expression.

const std = @import("std");
const schema = @import("schema");
const ir = @import("ir");
const expr = @import("expr");
const Allocator = std.mem.Allocator;
const Value = ir.Value;
const assert = std.debug.assert;

/// Names that ignore case, each with another.
pub const CaselessMap = std.HashMapUnmanaged(
    []const u8,
    []const u8,
    ir.Caseless,
    std.hash_map.default_max_load_percentage,
);

/// What in a value `value` takes for a parameter: `keys`, the keys
/// of a parameter list; `words`, bare words.
pub const Names = struct { keys: bool, words: bool };

/// `st` with the parameters `renames` names under their new names in every
/// expression of it and of its body, a subcircuit in it apart; null where
/// none is named.
// Recursion: bounded by the nesting of blocks, ir.max_depth
pub fn uses(
    arena: Allocator,
    st: *const ir.Stmt,
    renames: *const CaselessMap,
) Allocator.Error!?ir.Stmt {
    var out = st.*;
    var changed = false;
    var hit: std.ArrayList([]const u8) = .empty;
    const plain: Names = .{ .keys = false, .words = false };
    for (0..schema.info(st.kind).slots.len) |i| {
        const v = try value(arena, st.at(i), renames, plain, &hit) orelse continue;
        if (!changed) try out.own(arena);
        changed = true;
        try out.set(arena, i, v);
    }
    var list: ?[]ir.Stmt = null;
    for (st.body, 0..) |*c, i| {
        if (c.kind == .subckt) continue;
        const new = try uses(arena, c, renames) orelse continue;
        if (list == null) list = try arena.dupe(ir.Stmt, st.body);
        list.?[i] = new;
    }
    if (list) |l| out.body = l;
    // Names are what changes, never how many there are.
    assert(out.body.len == st.body.len);
    return if (changed or list != null) out else null;
}

/// A number or an expression as canonical text, its parameters renamed.
pub fn text(
    arena: Allocator,
    v: Value,
    renames: *const CaselessMap,
) Allocator.Error![]const u8 {
    var hit: std.ArrayList([]const u8) = .empty;
    return expr.rename(arena, try expr.canonText(arena, v), renames, &hit);
}

/// `v` with its parameters renamed, or null when none is.
// Recursion: bounded by the nesting of a value's lists, ir.max_depth
pub fn value(
    arena: Allocator,
    v: Value,
    renames: *const CaselessMap,
    names: Names,
    hit: *std.ArrayList([]const u8),
) Allocator.Error!?Value {
    switch (v) {
        .expr => |e| {
            const t = try expr.rename(arena, e, renames, hit);
            return if (t.ptr == e.ptr) null else .{ .expr = t };
        },
        .atom => |a| {
            const to = renames.get(a) orelse return null;
            if (!names.words) return null;
            try hit.append(arena, a);
            return .{ .atom = to };
        },
        .list => |l| {
            var out: ?[]Value = null;
            for (l, 0..) |x, i| if (try value(arena, x, renames, names, hit)) |n| {
                if (out == null) out = try arena.dupe(Value, l);
                out.?[i] = n;
            };
            return if (out) |o| .{ .list = o } else null;
        },
        .params => |ps| {
            var out: ?[]ir.Param = null;
            for (ps, 0..) |p, i| {
                var n = p;
                if (names.keys) if (renames.get(p.key)) |to| {
                    try hit.append(arena, p.key);
                    n.key = to;
                };
                const none: Names = .{ .keys = false, .words = false };
                if (try value(arena, p.val, renames, none, hit)) |val| n.val = val;
                if (n.key.ptr == p.key.ptr and n.val.eql(p.val)) continue;
                if (out == null) out = try arena.dupe(ir.Param, ps);
                out.?[i] = n;
            }
            const o = out orelse return null;
            // A renamed list has a parameter for each of the original's.
            assert(o.len == ps.len);
            return .{ .params = o };
        },
        else => return null,
    }
}
