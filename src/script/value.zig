//! What a name or a formula of a control script stands for: real text, or
//! the real and the imaginary part of a small signal, in the canonical
//! spelling of expressions (`expr.zig`), and the arithmetic on it.
//!
//! A simulator without scripts computes with real numbers alone: of a small
//! signal its formulas take a part (`vr(a)`, `vdb(a)`). So a complex value
//! is kept as its two parts and, while it is a product of recorded signals,
//! as that too: `db(v(a)/v(b))` is `vdb(a)-vdb(b)`, and needs no logarithm.

const std = @import("std");
const ir = @import("ir");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;

pub const Error = Allocator.Error || error{NoForm};

/// How tightly the outermost operator of a text binds.
pub const Prec = enum(u8) { compare, sum, product, sign, power, atom };

/// Canonical text of a real value; `num` where it is a number.
pub const Text = struct {
    s: []const u8,
    p: Prec = .atom,
    num: ?f64 = null,

    fn is(t: Text, x: f64) bool {
        return if (t.num) |n| n == x else false;
    }
};

/// Where a value is known: written in the script, a parameter of the
/// netlist, what a measurement found, or a value at each point of a result.
pub const Level = enum { number, param, measure, wave };

/// `c` times each signal, or one over it.
pub const Product = struct {
    c: Text,
    over: []const Factor,

    /// A recorded signal, `v(out)`, and whether it divides.
    pub const Factor = struct { signal: []const u8, divides: bool = false };
};

pub const Val = struct {
    re: Text,
    im: ?Text = null,
    level: Level,
    /// The result a wave or a measurement is of, 0 for neither.
    plot: u32 = 0,
    /// The one recorded signal it is, whole: `v(out)`, `v(a,b)`.
    signal: []const u8 = "",
    product: ?Product = null,
    /// The axis of its result (`time`): no formula of a netlist has it.
    axis: bool = false,
    /// The values of a vector written in the script.
    items: []const Val = &.{},
    /// A vector the script fills run by run: each run has its value.
    gathered: bool = false,
};

/// The constructors and the operations; what has no form leaves its reason.
pub const Maker = struct {
    a: Allocator,
    why: []const u8 = "",

    pub fn fail(m: *Maker, comptime fmt: []const u8, args: anytype) Error {
        m.why = try std.fmt.allocPrint(m.a, fmt, args);
        return error.NoForm;
    }

    pub fn number(m: *Maker, x: f64) Allocator.Error!Val {
        return .{ .re = try m.numText(x), .level = .number };
    }

    /// A number as it was written.
    pub fn literal(m: *Maker, n: ir.Number) Allocator.Error!Val {
        return .{ .re = .{ .s = try n.text(m.a), .num = n.toFloat() }, .level = .number };
    }

    /// A recorded signal: real, or with two parts.
    pub fn signalVal(m: *Maker, name: []const u8, plot: u32, complex: bool) Allocator.Error!Val {
        assert(name.len > 3);
        var v: Val = .{ .re = .{ .s = name }, .level = .wave, .plot = plot, .signal = name };
        if (!complex) return v;
        v.re.s = try m.part(name, "r");
        v.im = .{ .s = try m.part(name, "i") };
        v.product = .{ .c = .{ .s = "1", .num = 1 }, .over = try m.a.dupe(Product.Factor, &.{
            .{ .signal = name },
        }) };
        return v;
    }

    /// `v(out)` in decibels: `vdb(out)`.
    pub fn part(m: *Maker, signal: []const u8, what: []const u8) Allocator.Error![]const u8 {
        assert(signal[1] == '(');
        return std.fmt.allocPrint(m.a, "{s}{s}{s}", .{ signal[0..1], what, signal[1..] });
    }

    pub fn neg(m: *Maker, x: Val) Error!Val {
        return m.mul(try m.number(-1), x);
    }

    pub fn add(m: *Maker, x: Val, y: Val, minus: bool) Error!Val {
        var v = try m.joined(x, y);
        if (minus and isNode(x.signal) and isNode(y.signal)) {
            const pair = try std.fmt.allocPrint(m.a, "{s},{s}", .{
                x.signal[0 .. x.signal.len - 1], y.signal[2..],
            });
            return m.signalVal(pair, v.plot, x.im != null);
        }
        v.re = try m.sum(x.re, y.re, minus);
        if (x.im != null or y.im != null)
            v.im = try m.sum(x.im orelse zero, y.im orelse zero, minus);
        return v;
    }

    pub fn mul(m: *Maker, x: Val, y: Val) Error!Val {
        var v = try m.joined(x, y);
        v.product = try m.productOf(x, y, false);
        if (x.im == null and y.im == null) {
            v.re = try m.times(x.re, y.re);
            return v;
        }
        const xi = x.im orelse zero;
        const yi = y.im orelse zero;
        v.re = try m.sum(try m.times(x.re, y.re), try m.times(xi, yi), true);
        v.im = try m.sum(try m.times(x.re, yi), try m.times(xi, y.re), false);
        return m.whole(v);
    }

    pub fn div(m: *Maker, x: Val, y: Val) Error!Val {
        var v = try m.joined(x, y);
        v.product = try m.productOf(x, y, true);
        const yi = y.im orelse {
            v.re = try m.over(x.re, y.re);
            if (x.im) |xi| v.im = try m.over(xi, y.re);
            return m.whole(v);
        };
        const xi = x.im orelse zero;
        const squared = try m.sum(try m.times(y.re, y.re), try m.times(yi, yi), false);
        const re = try m.sum(try m.times(x.re, y.re), try m.times(xi, yi), false);
        const im = try m.sum(try m.times(xi, y.re), try m.times(x.re, yi), true);
        v.re = try m.over(re, squared);
        v.im = try m.over(im, squared);
        return v;
    }

    pub fn pow(m: *Maker, x: Val, y: Val) Error!Val {
        var v = try m.joined(x, y);
        if (x.im != null or y.im != null)
            return m.fail("no card has a power of a complex value", .{});
        if (x.re.num != null and y.re.num != null)
            return m.number(std.math.pow(f64, x.re.num.?, y.re.num.?));
        v.re = .{ .p = .power, .s = try std.fmt.allocPrint(m.a, "{s}**{s}", .{
            try m.tight(x.re, .atom), try m.tight(y.re, .atom),
        }) };
        return v;
    }

    /// The size of `x`.
    pub fn size(m: *Maker, x: Val) Error!Val {
        var v = try m.real(x);
        const im = x.im orelse {
            v.re = if (x.re.num) |n| try m.numText(@abs(n)) else try m.call("abs", x.re);
            return v;
        };
        if (x.product) |p| {
            v.re = if (p.c.num) |n| try m.numText(@abs(n)) else try m.call("abs", p.c);
            for (p.over) |f| {
                const s: Text = .{ .s = try m.part(f.signal, "m") };
                v.re = if (f.divides) try m.over(v.re, s) else try m.times(v.re, s);
            }
            return v;
        }
        v.re = try m.call("sqrt", try m.squares(x.re, im));
        return v;
    }

    /// `x` in decibels.
    pub fn decibel(m: *Maker, x: Val) Error!Val {
        var v = try m.real(x);
        if (x.re.num != null and x.im == null)
            return m.number(20 * std.math.log10(@abs(x.re.num.?)));
        const im = x.im orelse {
            v.re = try m.times(twenty, try m.call("log10", try m.call("abs", x.re)));
            return v;
        };
        if (x.product) |p| {
            v.re = if (p.c.num) |n|
                try m.numText(20 * std.math.log10(@abs(n)))
            else
                try m.times(twenty, try m.call("log10", try m.call("abs", p.c)));
            for (p.over) |f|
                v.re = try m.sum(v.re, .{ .s = try m.part(f.signal, "db") }, f.divides);
            return v;
        }
        v.re = try m.times(ten, try m.call("log10", try m.squares(x.re, im)));
        return v;
    }

    /// The angle of `x`, from -pi to pi.
    pub fn angle(m: *Maker, x: Val) Error!Val {
        var v = try m.real(x);
        const im = x.im orelse return m.fail("a real value has no angle", .{});
        if (x.product) |p| if (p.over.len == 1 and !p.over[0].divides and p.c.num != null and
            p.c.num.? > 0)
        {
            v.re = .{ .s = try m.part(p.over[0].signal, "p") };
            return v;
        };
        v.re = .{ .s = try std.fmt.allocPrint(m.a, "atan2({s},{s})", .{ im.s, x.re.s }) };
        return v;
    }

    /// A function of real values that canonical text has.
    pub fn function(m: *Maker, name: []const u8, x: Val) Error!Val {
        if (x.im != null) return m.fail("no card has '{s}' of a complex value", .{name});
        var v = try m.real(x);
        v.re = try m.call(name, x.re);
        if (x.re.num) |n| if (evaluated(name, n)) |y| return m.number(y);
        return v;
    }

    /// A value of `x`'s level and result, its text to be given.
    pub fn real(m: *Maker, x: Val) Error!Val {
        if (x.axis) return m.fail("no card computes with the axis of a result", .{});
        if (x.gathered) return m.fail("no card computes with what several runs gave", .{});
        if (x.items.len > 0) return m.fail("no card computes with a vector of numbers", .{});
        return .{ .re = zero, .level = x.level, .plot = x.plot };
    }

    // ---- private ----

    /// What `x` and `y` give together: of one result alone.
    fn joined(m: *Maker, x: Val, y: Val) Error!Val {
        var v = try m.real(x);
        const other = try m.real(y);
        if (v.plot != 0 and other.plot != 0 and v.plot != other.plot)
            return m.fail("it takes the results of two analyses together", .{});
        v.plot = @max(v.plot, other.plot);
        v.level = @fromBackingInt(@max(@backingInt(v.level), @backingInt(other.level)));
        return v;
    }

    /// `v` is the signal it is a product of, where that is one, whole.
    fn whole(m: *Maker, v: Val) Error!Val {
        const p = v.product orelse return v;
        if (p.over.len != 1 or p.over[0].divides or !p.c.is(1)) return v;
        return m.signalVal(p.over[0].signal, v.plot, true);
    }

    /// The product or the quotient of two, where each is a product of
    /// signals or a real value that is no wave.
    fn productOf(m: *Maker, x: Val, y: Val, divide: bool) Error!?Product {
        if (x.im == null and y.im == null) return null;
        const p = asProduct(x) orelse return null;
        const q = asProduct(y) orelse return null;
        var all: std.ArrayList(Product.Factor) = .empty;
        try all.appendSlice(m.a, p.over);
        for (q.over) |f|
            try all.append(m.a, .{ .signal = f.signal, .divides = f.divides != divide });
        return .{
            .c = if (divide) try m.over(p.c, q.c) else try m.times(p.c, q.c),
            .over = all.items,
        };
    }

    fn squares(m: *Maker, x: Text, y: Text) Error!Text {
        return m.sum(try m.times(x, x), try m.times(y, y), false);
    }

    pub fn call(m: *Maker, name: []const u8, x: Text) Error!Text {
        return .{ .s = try std.fmt.allocPrint(m.a, "{s}({s})", .{ name, x.s }) };
    }

    fn sum(m: *Maker, x: Text, y: Text, minus: bool) Error!Text {
        if (x.num != null and y.num != null)
            return m.numText(if (minus) x.num.? - y.num.? else x.num.? + y.num.?);
        if (y.is(0)) return x;
        if (x.is(0)) return if (minus) m.times(minus_one, y) else y;
        // `a + -b`, `a - -b`: one sign.
        const turned = y.s[0] == '-' and y.p != .sum and y.p != .compare;
        const rest: Text = if (turned) .{ .s = y.s[1..], .p = .product } else y;
        const sign: []const u8 = if (minus != turned) "-" else "+";
        const right = if (minus != turned) try m.tight(rest, .product) else try m.tight(rest, .sum);
        return .{ .p = .sum, .s = try std.fmt.allocPrint(m.a, "{s}{s}{s}", .{
            try m.tight(x, .sum), sign, right,
        }) };
    }

    fn times(m: *Maker, x: Text, y: Text) Error!Text {
        if (x.num != null and y.num != null) return m.numText(x.num.? * y.num.?);
        if (x.is(0) or y.is(0)) return zero;
        if (x.is(1)) return y;
        if (y.is(1)) return x;
        if (x.is(-1)) return if (y.s[0] == '-' and y.p == .sign)
            .{ .s = y.s[1..], .p = .product }
        else
            .{ .p = .sign, .s = try std.fmt.allocPrint(m.a, "-{s}", .{try m.tight(y, .product)}) };
        return .{ .p = .product, .s = try std.fmt.allocPrint(m.a, "{s}*{s}", .{
            try m.tight(x, .product), try m.tight(y, .power),
        }) };
    }

    fn over(m: *Maker, x: Text, y: Text) Error!Text {
        if (y.is(0)) return m.fail("it divides by 0", .{});
        if (x.num != null and y.num != null) return m.numText(x.num.? / y.num.?);
        if (y.is(1)) return x;
        return .{ .p = .product, .s = try std.fmt.allocPrint(m.a, "{s}/{s}", .{
            try m.tight(x, .product), try m.tight(y, .power),
        }) };
    }

    /// `t`, in parentheses where it binds looser than `least`.
    fn tight(m: *Maker, t: Text, least: Prec) Allocator.Error![]const u8 {
        const tightly = @backingInt(least) >= @backingInt(Prec.power);
        const loose = @backingInt(t.p) < @backingInt(least) or
            (t.num != null and t.s[0] == '-' and tightly);
        return if (loose) std.fmt.allocPrint(m.a, "({s})", .{t.s}) else t.s;
    }

    fn numText(m: *Maker, x: f64) Allocator.Error!Text {
        // To 15 digits: what a product leaves behind them is no part of it.
        const n = trimmed(try std.fmt.allocPrint(m.a, "{e:.14}", .{x}));
        return .{ .s = try plain(m.a, n), .num = x };
    }
};

const zero: Text = .{ .s = "0", .num = 0 };
const ten: Text = .{ .s = "10", .num = 10 };
const twenty: Text = .{ .s = "20", .num = 20 };
const minus_one: Text = .{ .s = "-1", .num = -1 };

/// `v(a)`, the voltage of one node.
fn isNode(signal: []const u8) bool {
    return signal.len > 0 and signal[0] == 'v' and std.mem.indexOfScalar(u8, signal, ',') == null;
}

fn asProduct(x: Val) ?Product {
    if (x.product) |p| return p;
    return if (x.im == null and x.level != .wave) .{ .c = x.re, .over = &.{} } else null;
}

/// The digits of `1.50000000000e-3` without the zeros behind them.
fn trimmed(text: []const u8) ir.Number {
    const e = std.mem.indexOfScalar(u8, text, 'e').?;
    const digits = std.mem.trimEnd(u8, std.mem.trimEnd(u8, text[0..e], "0"), ".");
    return .init(digits, std.fmt.parseInt(i32, text[e + 1 ..], 10) catch 0);
}

/// `n` without an exponent where that is short: 0.632, 1500.
fn plain(a: Allocator, n: ir.Number) Allocator.Error![]const u8 {
    if (n.exp10 < -4 or n.exp10 > 5 or std.mem.eql(u8, n.digits(), "0")) return n.text(a);
    return std.fmt.allocPrint(a, "{d}", .{n.toFloat()});
}

fn evaluated(name: []const u8, x: f64) ?f64 {
    const Fn = enum { ln, log10, exp, sqrt, sin, cos, tan, atan, floor, ceil, abs };
    return switch (std.meta.stringToEnum(Fn, name) orelse return null) {
        .ln => @log(x),
        .log10 => @log10(x),
        .exp => @exp(x),
        .sqrt => @sqrt(x),
        .sin => @sin(x),
        .cos => @cos(x),
        .tan => @tan(x),
        .atan => std.math.atan(x),
        .floor => @floor(x),
        .ceil => @ceil(x),
        .abs => @abs(x),
    };
}

test "a small signal by its parts" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var m: Maker = .{ .a = arena.allocator() };
    const expect = std.testing.expectEqualStrings;
    const a = try m.signalVal("v(a)", 1, true);
    const b = try m.signalVal("v(b)", 1, true);
    try expect("vdb(a)-vdb(b)", (try m.decibel(try m.div(a, b))).re.s);
    // 20*log10(2), and a sign has no size.
    try expect("6.02059991327962+vdb(a)", (try m.decibel(try m.mul(try m.number(-2), a))).re.s);
    try expect("vdb(a,b)", (try m.decibel(try m.add(a, b, true))).re.s);
    try expect("vm(a)/vm(b)", (try m.size(try m.div(a, b))).re.s);
    try expect("vp(a)", (try m.angle(a)).re.s);
    try expect("sqrt((vr(a)+vr(b))*(vr(a)+vr(b))+(vi(a)+vi(b))*(vi(a)+vi(b)))", (try m.size(try m.add(a, b, false))).re.s);
    // (a+bi)/(c+di) = (ac+bd + (bc-ad)i)/(cc+dd), by hand.
    const q = try m.div(a, b);
    try expect("(vr(a)*vr(b)+vi(a)*vi(b))/(vr(b)*vr(b)+vi(b)*vi(b))", q.re.s);
    try expect("(vi(a)*vr(b)-vr(a)*vi(b))/(vr(b)*vr(b)+vi(b)*vi(b))", q.im.?.s);
}

test "real text has the parentheses it needs and no more" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var m: Maker = .{ .a = arena.allocator() };
    const expect = std.testing.expectEqualStrings;
    const x = try m.signalVal("v(x)", 1, false);
    const y = try m.signalVal("i(y)", 1, false);
    const two = try m.number(2);
    try expect("2*(v(x)+i(y))", (try m.mul(two, try m.add(x, y, false))).re.s);
    try expect("v(x)-(v(x)+i(y))", (try m.add(x, try m.add(x, y, false), true)).re.s);
    try expect("-i(y)*2", (try m.mul(try m.neg(y), two)).re.s);
    try expect("v(x)+i(y)", (try m.add(x, try m.neg(y), true)).re.s);
    try expect("v(x)/(2*i(y))", (try m.div(x, try m.mul(two, y))).re.s);
    try expect("(-i(y))**2", (try m.pow(try m.neg(y), two)).re.s);
    try expect("v(x)*(-0.5)", (try m.mul(x, try m.number(-0.5))).re.s);
    try expect("1.5e-7", (try m.number(1.5e-7)).re.s);
    // Two results are two analyses', and no netlist line takes both.
    try std.testing.expectError(error.NoForm, m.add(x, try m.signalVal("v(x)", 2, false), false));
}
