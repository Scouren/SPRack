//! A parameter several files of a library define, for a target that stops on
//! one defined twice (`unique param`): where it is one number in all of them,
//! that number is written wherever it is used, and no file defines it.

const std = @import("std");
const schema = @import("schema");
const ir = @import("ir");
const names = @import("names.zig");
const renames = @import("renames.zig");
const statement = @import("statement.zig");
const Allocator = std.mem.Allocator;
const Writer = statement.Writer;

/// Each such parameter with its number.
pub fn find(a: Allocator, env: *const ir.Env) Allocator.Error!names.CaselessMap {
    var out: names.CaselessMap = .empty;
    var it = env.constants.iterator();
    while (it.next()) |c| {
        if (!c.value_ptr.repeated) continue;
        const text = env.repeated(c.key_ptr.*) orelse continue;
        const signed = text[0] == '-';
        try out.put(a, c.key_ptr.*, if (signed)
            try std.fmt.allocPrint(a, "({s})", .{text})
        else
            text);
    }
    return out;
}

/// `stmts` with the numbers in the parameters' places.
// Recursion: bounded by the nesting of blocks, ir.max_depth
pub fn inlined(
    w: *Writer,
    stmts: []const ir.Stmt,
    map: *const names.CaselessMap,
) Allocator.Error![]ir.Stmt {
    const a = w.arena;
    var out: std.ArrayList(ir.Stmt) = try .initCapacity(a, stmts.len);
    for (stmts) |*st| {
        var cur = st.*;
        if (st.body.len > 0) cur.body = try inlined(w, st.body, map);
        var hit: std.ArrayList([]const u8) = .empty;
        var own = false;
        for (0..schema.info(st.kind).slots.len) |i| {
            const v = st.at(i);
            const new = if (st.kind == .param and v == .params)
                try without(w, st.line, v.params, map)
            else
                try renames.value(a, v, map, .{ .keys = false, .words = false }, &hit);
            if (new == null) continue;
            if (!own) try cur.own(a);
            own = true;
            try cur.set(a, i, new.?);
        }
        // A `.param` line of nothing else is gone.
        const params = st.kind == .param and cur.get("params") == .params;
        if (params and cur.get("params").params.len == 0) continue;
        out.appendAssumeCapacity(cur);
    }
    return out.items;
}

// ---- private ----

/// The parameters `map` does not name, the numbers in their values; null
/// where nothing changes.
fn without(
    w: *Writer,
    line: u32,
    params: []const ir.Param,
    map: *const names.CaselessMap,
) Allocator.Error!?ir.Value {
    const a = w.arena;
    var out: std.ArrayList(ir.Param) = .empty;
    var hit: std.ArrayList([]const u8) = .empty;
    for (params) |p| {
        if (map.get(p.key)) |text| {
            w.report.add(.info, .oneway, line, "parameter '{s}' is defined in several files, as " ++
                "{s} in each; {s}: the number is written wherever it is used", .{
                p.key, text, w.g.unique_param,
            });
            continue;
        }
        const new = try renames.value(a, p.val, map, .{ .keys = false, .words = false }, &hit);
        try out.append(a, .{ .key = p.key, .val = new orelse p.val });
    }
    if (out.items.len == params.len and hit.items.len == 0) return null;
    return .{ .params = out.items };
}
