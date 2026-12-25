//! Polynomials and tables of a controlled source (`ctlsrc`): as the
//! expression they compute, for a dialect that has a behavioural source and
//! no such form, and a polynomial's coefficients in the order a dialect
//! reads them in.
//!
//! SPICE's order, the canonical one: the constant, each input, each product
//! of two inputs once (`x1*x1 x1*x2 x2*x2`), each of three, and so on. A
//! dialect that takes the inputs of a product in every order (`poly
//! products`) has a coefficient more for `x2*x1`.

const std = @import("std");
const ir = @import("ir");
const expr_arith = @import("expr_arith.zig");
const Allocator = std.mem.Allocator;
const Value = ir.Value;
const assert = std.debug.assert;
const testing = std.testing;

/// The most factors a product has: a polynomial past it is no netlist's.
const degree_max = 16;

/// The products of a polynomial, one after another: the inputs of each, by
/// number. `every`: in every order.
const Products = struct {
    dim: usize,
    every: bool,
    at: [degree_max]usize = undefined,
    len: usize = 0,
    started: bool = false,

    /// The next product; empty, the constant, first. Null past degree_max.
    fn next(p: *Products) ?[]const usize {
        assert(p.dim > 0);
        if (!p.started) {
            p.started = true;
            return p.at[0..0];
        }
        var i = p.len;
        while (i > 0) {
            i -= 1;
            if (p.at[i] + 1 == p.dim) continue;
            p.at[i] += 1;
            // The inputs after it start over, or in one order go on from it.
            for (p.at[i + 1 .. p.len]) |*x| x.* = if (p.every) 0 else p.at[i];
            return p.at[0..p.len];
        }
        if (p.len == degree_max) return null;
        p.len += 1;
        @memset(p.at[0..p.len], 0);
        return p.at[0..p.len];
    }
};

/// The polynomial of `inputs`, each a canonical expression, with `coeffs`.
pub fn sum(
    arena: Allocator,
    inputs: []const []const u8,
    coeffs: []const Value,
) Allocator.Error![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var it: Products = .{ .dim = inputs.len, .every = false };
    assert(inputs.len > 0);
    for (coeffs) |c| {
        const product = it.next() orelse break;
        if (isZero(c)) continue;
        if (out.items.len > 0) try out.append(arena, '+');
        const text = try expr_arith.canonText(arena, c);
        // One times a product is the product.
        if (product.len > 0 and std.mem.eql(u8, text, "1")) {
            for (product, 0..) |i, k|
                try out.print(arena, "{s}{s}", .{ if (k > 0) "*" else "", inputs[i] });
            continue;
        }
        const plain = c == .num and (text[0] != '-' or out.items.len == 0);
        try out.print(arena, "{s}{s}{s}", .{
            if (plain) "" else "(", text, if (plain) "" else ")",
        });
        for (product) |i| try out.print(arena, "*{s}", .{inputs[i]});
    }
    if (out.items.len == 0) try out.append(arena, '0');
    return out.items;
}

/// `coeffs`, in SPICE's order, for a dialect that has one for a product's
/// inputs in every order: the others are 0.
pub fn everyOrder(
    arena: Allocator,
    dim: usize,
    coeffs: []const Value,
) Allocator.Error![]const Value {
    var out: std.ArrayList(Value) = .empty;
    var it: Products = .{ .dim = dim, .every = true };
    var left = coeffs.len;
    var taken: usize = 0;
    // Bound: each round takes a coefficient or writes a 0 between two.
    while (left > 0) {
        const product = it.next() orelse break;
        if (!std.sort.isSorted(usize, product, {}, std.sort.asc(usize))) {
            try out.append(arena, .{ .num = .init("0", 0) });
            continue;
        }
        try out.append(arena, coeffs[taken]);
        taken += 1;
        left -= 1;
    }
    assert(out.items.len >= taken);
    return out.items;
}

/// `coeffs`, one for a product's inputs in every order, in SPICE's: those of
/// one product added.
pub fn oneOrder(
    arena: Allocator,
    dim: usize,
    coeffs: []const Value,
) Allocator.Error![]const Value {
    var sums: std.ArrayList(Value) = .empty;
    var keys: std.StringArrayHashMapUnmanaged(void) = .empty;
    var it: Products = .{ .dim = dim, .every = true };
    for (coeffs) |c| {
        const product = it.next() orelse break;
        const key = try arena.alloc(u8, product.len);
        for (product, key) |i, *k| k.* = @intCast(i);
        std.mem.sort(u8, key, {}, std.sort.asc(u8));
        const e = try keys.getOrPut(arena, key);
        if (!e.found_existing) {
            try sums.append(arena, c);
        } else if (!isZero(c)) {
            const was = sums.items[e.index];
            sums.items[e.index] = if (isZero(was)) c else try expr_arith.arith(arena, .add, was, c);
        }
    }
    assert(sums.items.len <= coeffs.len);
    return sums.items;
}

/// A table of `n` points as choices, a body for the arguments `p0`, the
/// input, then `p1 p2` ..., each point's place and value: straight lines
/// between them, and beyond the ends the end's value (`clamp`) or the line
/// of the last two points.
pub fn table(arena: Allocator, n: usize, clamp: bool) Allocator.Error![]const u8 {
    assert(n > 1);
    var out: std.ArrayList(u8) = .empty;
    if (clamp) try out.print(arena, "p0<=p1 ? p2 : ", .{});
    for (0..n - 1) |i| {
        const x, const y = .{ 2 * i + 1, 2 * i + 2 };
        const line = "p{d}+(p0-p{d})*((p{d}-p{d})/(p{d}-p{d}))";
        const last = i == n - 2 and !clamp;
        if (!last) try out.print(arena, "p0<p{d} ? ", .{x + 2});
        try out.print(arena, line, .{ y, x, y + 2, y, x + 2, x });
        if (!last) try out.appendSlice(arena, " : ");
    }
    if (clamp) try out.print(arena, "p{d}", .{2 * n});
    return out.items;
}

// ---- private ----

fn isZero(v: Value) bool {
    if (v != .num) return false;
    for (v.num.digits()) |c| if (c != '0' and c != '.' and c != '-' and c != '+') return false;
    return true;
}

test "a polynomial's products, and its coefficients in the two orders" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var c: [10]Value = undefined;
    for (&c, 1..) |*v, i| v.* = .{ .num = .init(try a.print("{d}", .{i}), 0) };
    try testing.expectEqualStrings(
        "1+2*x+3*y+4*x*x+5*x*y+6*y*y+7*x*x*x+8*x*x*y+9*x*y*y+10*y*y*y",
        try sum(a, &.{ "x", "y" }, &c),
    );
    try testing.expectEqualStrings("0", try sum(a, &.{"x"}, &.{.{ .num = .init("0.0", 0) }}));
    const every = try everyOrder(a, 2, c[0..6]);
    try testing.expectEqual(7, every.len);
    try testing.expectEqualStrings("0", every[5].num.digits());
    try testing.expectEqualStrings("6", every[6].num.digits());
    const back = try oneOrder(a, 2, every);
    try testing.expectEqual(6, back.len);
    for (back, c[0..6]) |x, y| try testing.expect(x.eql(y));
    // x1*x2 and x2*x1 are one product.
    const both = [_]Value{ c[0], c[0], c[0], c[0], c[1], c[2] };
    try testing.expectEqualStrings("5", (try oneOrder(a, 2, &both))[4].num.digits());
    try testing.expectEqualStrings(
        "p0<=p1 ? p2 : p0<p3 ? p2+(p0-p1)*((p4-p2)/(p3-p1)) : p4",
        try table(a, 2, true),
    );
}
