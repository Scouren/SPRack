//! A source controlled by a polynomial or a table, for a target that has no
//! form of it: the behavioural source of the expression it computes.

const std = @import("std");
const schema = @import("schema");
const ir = @import("ir");
const expr = @import("expr");
const statement = @import("statement.zig");
const Allocator = std.mem.Allocator;
const Stmt = ir.Stmt;
const Value = ir.Value;
const Writer = statement.Writer;
const assert = std.debug.assert;

/// `st` as a behavioural source, or null: it is no polynomial and no table,
/// or the target has no such source either.
pub fn behavioural(w: *Writer, st: *const Stmt) Allocator.Error!?Stmt {
    if (st.kind != .ctlsrc or !w.canWriteHere(.bsource)) return null;
    const a = w.arena;
    const form = st.get("form");
    const name = st.get("name");
    if (form != .atom or name != .atom or name.atom.len == 0) return null;
    const text = if (std.mem.eql(u8, form.atom, "poly"))
        try polynomial(a, st) orelse return null
    else if (std.mem.eql(u8, form.atom, "table"))
        try table(a, st) orelse return null
    else
        return null;
    assert(text.len > 0);
    // The letter says what it drives (`schema.zig`).
    const drives: u8 = switch (std.ascii.toLower(name.atom[0])) {
        'e', 'h' => schema.slot(.bsource, "v"),
        'g', 'f' => schema.slot(.bsource, "i"),
        else => return null,
    };
    var b = try ir.newStmt(a, .bsource, st.line);
    b.dialect = st.dialect;
    b.tail = st.tail;
    inline for (.{ "name", "pos", "neg", "params" }) |s|
        try b.set(a, schema.slot(.bsource, s), st.get(s));
    try b.set(a, drives, .{ .expr = text });
    w.report.add(.info, .oneway, st.line, "ctlsrc '{s}': {s} has no {s} form of it; it is " ++
        "written as the behavioural source of its expression, which reads back as that", .{
        name.atom, w.g.name, form.atom,
    });
    return b;
}

// ---- private ----

/// The polynomial of the voltages between the control nodes, or of the
/// currents of the control sources.
fn polynomial(a: Allocator, st: *const Stmt) Allocator.Error!?[]const u8 {
    const pos = items(st.get("cpos"));
    const neg = items(st.get("cneg"));
    const srcs = items(st.get("vsrcs"));
    const coeffs = items(st.get("coeffs"));
    const n = if (srcs.len > 0) srcs.len else pos.len;
    if (n == 0 or coeffs.len == 0 or (srcs.len == 0 and neg.len != pos.len)) return null;
    const inputs = try a.alloc([]const u8, n);
    for (inputs, 0..) |*x, i| {
        if (srcs.len > 0) {
            if (srcs[i] != .atom) return null;
            x.* = try a.print("i({s})", .{srcs[i].atom});
            continue;
        }
        if (pos[i] != .atom or neg[i] != .atom) return null;
        const ground = std.mem.eql(u8, neg[i].atom, "0");
        x.* = if (ground)
            try a.print("v({s})", .{pos[i].atom})
        else
            try a.print("v({s},{s})", .{ pos[i].atom, neg[i].atom });
    }
    assert(inputs.len == n);
    return try expr.poly.sum(a, inputs, coeffs);
}

/// `table(x, x0, y0, ...)` of the points.
fn table(a: Allocator, st: *const Stmt) Allocator.Error!?[]const u8 {
    const xs = items(st.get("xs"));
    const ys = items(st.get("ys"));
    if (xs.len < 2 or xs.len != ys.len) return null;
    var out: std.ArrayList(u8) = .empty;
    try out.print(a, "table({s}", .{try expr.canonText(a, st.get("expr"))});
    for (xs, ys) |x, y| try out.print(a, ", {s}, {s}", .{
        try expr.canonText(a, x), try expr.canonText(a, y),
    });
    try out.append(a, ')');
    return out.items;
}

fn items(v: Value) []const Value {
    return if (v == .list) v.list else &.{};
}
