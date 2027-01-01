//! Formulas of a control script, read into values (`value.zig`): `let`'s
//! right side, what `print` is given, the level of a `meas`, a condition.
//!
//! Binding, measured in ngspice 47: a power first and from the right
//! (`2^3^2` is 512), then a sign (`-2^2` is -4), `*` `/` `%`, `+` `-`, the
//! comparisons, `&`, `|`. A name ends at a blank, and so does a formula
//! where no operator follows: `print v(a) v(b)` has two.

const std = @import("std");
const ir = @import("ir");
const grammar = @import("grammar");
const lexer = @import("lexer");
const value = @import("value.zig");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const Grammar = grammar.Grammar;
const Maker = value.Maker;
const Val = value.Val;
const Error = value.Error;

/// What a formula asks of the script it stands in.
pub const Scope = struct {
    ctx: *anyopaque,
    /// A vector by its name; `in`: of the result of that name (`ac1`), ""
    /// for the one looked at. Fails where there is none.
    vector: *const fn (ctx: *anyopaque, in: []const u8, name: []const u8) Error!Val,
    /// Is there a result of that name?
    is_plot: *const fn (ctx: *anyopaque, name: []const u8) bool,
    /// Point `n` of `v`, `last` where it is counted from its length.
    point: *const fn (ctx: *anyopaque, v: Val, n: Point) Error!Val,
    /// The greatest or the least value of a wave.
    extreme: *const fn (ctx: *anyopaque, v: Val, greatest: bool) Error!Val,
    /// The result looked at: whether its values have two parts, its number.
    complex: bool,
    plot: u32,
    /// Angles are in degrees (`set units=degrees`).
    degrees: bool,

    pub const Point = union(enum) { at: f64, last };
};

/// How deep a formula may nest: deeper is no formula here.
const max_depth = 100;

pub const Parser = struct {
    m: *Maker,
    /// The grammar of the script, its functions and constants.
    g: *const Grammar,
    scope: *const Scope,
    text: []const u8,
    at: usize = 0,
    depth: usize = 0,

    /// Nothing but blanks is left.
    pub fn done(p: *Parser) bool {
        p.blanks();
        return p.at >= p.text.len;
    }

    /// The next formula, up to where no operator goes on. `compares`: a
    /// comparison is part of it, and no level stands behind a `=`.
    pub fn next(p: *Parser, compares: bool) Error!Val {
        return p.binary(if (compares) 0 else first_sum);
    }

    /// The word at the cursor, taken; null where none starts there.
    pub fn takeWord(p: *Parser) ?[]const u8 {
        p.blanks();
        const from = p.at;
        while (p.at < p.text.len and isName(p.text[p.at])) p.at += 1;
        return if (p.at > from) p.text[from..p.at] else null;
    }

    /// Is `w` the word at the cursor?
    pub fn isWord(p: *Parser, w: []const u8) bool {
        const from = p.at;
        defer p.at = from;
        return std.ascii.eqlIgnoreCase(p.takeWord() orelse return false, w);
    }

    /// A `,` at the cursor, taken.
    pub fn comma(p: *Parser) bool {
        p.blanks();
        return p.take(',');
    }

    /// A word of digits at the cursor, taken.
    pub fn digits(p: *Parser) ?[]const u8 {
        const from = p.at;
        const text = p.takeWord() orelse return null;
        for (text) |c| if (!std.ascii.isDigit(c)) {
            p.at = from;
            return null;
        };
        return text;
    }

    /// A `=` at the cursor, taken.
    pub fn equals(p: *Parser) bool {
        p.blanks();
        return p.take('=');
    }

    pub fn blanks(p: *Parser) void {
        while (p.at < p.text.len and (p.text[p.at] == ' ' or p.text[p.at] == '\t')) p.at += 1;
    }

    // ---- private ----

    const Op = enum { bor, band, eq, ne, le, ge, lt, gt, add, sub, mul, div, mod };
    const Level = struct { []const u8, Op, u8 };
    /// Longest spellings first. A word is one only between blanks.
    const operators = [_]Level{
        .{ "or", .bor, 0 }, .{ "|", .bor, 0 }, .{ "and", .band, 1 }, .{ "&", .band, 1 },
        .{ "<>", .ne, 2 },  .{ "!=", .ne, 2 }, .{ "<=", .le, 2 },    .{ ">=", .ge, 2 },
        .{ "==", .eq, 2 },  .{ "=", .eq, 2 },  .{ "<", .lt, 2 },     .{ ">", .gt, 2 },
        .{ "eq", .eq, 2 },  .{ "ne", .ne, 2 }, .{ "le", .le, 2 },    .{ "ge", .ge, 2 },
        .{ "lt", .lt, 2 },  .{ "gt", .gt, 2 }, .{ "+", .add, 3 },    .{ "-", .sub, 3 },
        .{ "*", .mul, 4 },  .{ "/", .div, 4 }, .{ "%", .mod, 4 },
    };
    const first_sum = 3;
    const levels = 5;

    // Recursion: one level of `operators` a call, and `max_depth` in parentheses
    fn binary(p: *Parser, level: u8) Error!Val {
        if (level == levels) return p.signed();
        var x = try p.binary(level + 1);
        while (p.operator(level)) |op| x = try p.apply(op, x, try p.binary(level + 1));
        return x;
    }

    /// The operator of this level at the cursor, taken.
    fn operator(p: *Parser, level: u8) ?Op {
        p.blanks();
        const rest = p.text[p.at..];
        for (operators) |o| {
            if (!std.ascii.startsWithIgnoreCase(rest, o[0])) continue;
            const word = std.ascii.isAlphabetic(o[0][0]);
            if (word and (rest.len == o[0].len or isName(rest[o[0].len]) or
                p.at == 0 or isName(p.text[p.at - 1]))) continue;
            if (o[2] != level) return null;
            p.at += o[0].len;
            // `run < = 100`, as ngspice reads it.
            const angle = o[1] == .lt or o[1] == .gt;
            if (!angle or word or !p.equals()) return o[1];
            return if (o[1] == .lt) .le else .ge;
        }
        return null;
    }

    fn apply(p: *Parser, op: Op, x: Val, y: Val) Error!Val {
        const m = p.m;
        switch (op) {
            .add => return m.add(x, y, false),
            .sub => return m.add(x, y, true),
            .mul => return m.mul(x, y),
            .div => return m.div(x, y),
            else => {},
        }
        const unknown = "'{t}' is of a value the script does not know";
        const a = x.re.num orelse return m.fail(unknown, .{op});
        const b = y.re.num orelse return m.fail(unknown, .{op});
        if (op == .mod) return m.number(@rem(@floor(@abs(a)), @max(1, @floor(@abs(b)))));
        const holds = switch (op) {
            .bor => a != 0 or b != 0,
            .band => a != 0 and b != 0,
            .eq => a == b,
            .ne => a != b,
            .le => a <= b,
            .ge => a >= b,
            .lt => a < b,
            .gt => a > b,
            .add, .sub, .mul, .div, .mod => unreachable,
        };
        return m.number(if (holds) 1 else 0);
    }

    // Recursion: each call takes a sign; `max_depth`
    fn signed(p: *Parser) Error!Val {
        try p.deeper();
        defer p.depth -= 1;
        p.blanks();
        if (p.take('-')) return p.m.neg(try p.signed());
        if (p.take('+')) return p.signed();
        const rest = p.text[p.at..];
        if (p.take('!') or p.take('~') or
            (std.ascii.startsWithIgnoreCase(rest, "not ") and p.skip(3)))
        {
            const x = try p.signed();
            const n = x.re.num orelse
                return p.m.fail("'not' is of a value the script does not know", .{});
            return p.m.number(if (n == 0) 1 else 0);
        }
        const x = try p.indexed();
        p.blanks();
        const stars = std.mem.startsWith(u8, p.text[p.at..], "**");
        if (!p.take('^') and !(stars and p.skip(2))) return x;
        return p.m.pow(x, try p.signed());
    }

    fn indexed(p: *Parser) Error!Val {
        var x = try p.operand();
        while (p.take('[')) {
            const close = std.mem.indexOfScalarPos(u8, p.text, p.at, ']') orelse
                return p.m.fail("a '[' is not closed", .{});
            const inner = std.mem.trim(u8, p.text[p.at..close], " \t");
            // `x[length(x)-1]`, its last point.
            if (std.ascii.startsWithIgnoreCase(inner, "length(") and
                std.mem.endsWith(u8, std.mem.trimEnd(u8, inner, " \t"), "1") and
                std.mem.indexOf(u8, inner, ")") != null and minusOne(inner))
            {
                x = try p.scope.point(p.scope.ctx, x, .last);
            } else {
                var q = p.*;
                q.text = p.text[0..close];
                const n = try q.next(false);
                if (!q.done() or n.re.num == null)
                    return p.m.fail("no card has the points '[{s}]' of a vector", .{inner});
                x = try p.scope.point(p.scope.ctx, x, .{ .at = n.re.num.? });
            }
            p.at = close + 1;
        }
        return x;
    }

    /// A number, a name, a call, or a formula in parentheses or braces.
    fn operand(p: *Parser) Error!Val {
        const m = p.m;
        p.blanks();
        if (p.at >= p.text.len) return m.fail("a formula ends where a value is wanted", .{});
        const c = p.text[p.at];
        if (c == '(' or c == '{' or c == '\'') {
            p.at += 1;
            const x = try p.next(true);
            p.blanks();
            if (!p.take(switch (c) {
                '(' => ')',
                '{' => '}',
                else => c,
            }))
                return m.fail("a '{c}' is not closed", .{c});
            return x;
        }
        if (std.ascii.isDigit(c) or c == '.') return p.literal();
        if (c == '"') {
            const end = std.mem.indexOfScalarPos(u8, p.text, p.at + 1, '"') orelse
                return m.fail("a '\"' is not closed", .{});
            defer p.at = end + 1;
            return p.scope.vector(p.scope.ctx, "", p.text[p.at + 1 .. end]);
        }
        if (c == '@') return p.inside();
        const from = p.at;
        while (p.at < p.text.len and isName(p.text[p.at])) p.at += 1;
        const word = p.text[from..p.at];
        if (word.len == 0) return m.fail("'{s}' is no formula", .{p.text[from..]});
        if (p.at < p.text.len and p.text[p.at] == '(') return p.called(word);
        // A net's own name may hold an index: `p[0]`.
        if (p.at < p.text.len and p.text[p.at] == '[') {
            const end = std.mem.indexOfScalarPos(u8, p.text, p.at, ']') orelse p.at;
            if (p.scope.vector(p.scope.ctx, "", p.text[from .. end + 1])) |v| {
                p.at = end + 1;
                return v;
            } else |e| if (e != error.NoForm) return e;
        }
        return p.named(word);
    }

    /// `ac1.gain`, `const.pi`, or a name of the result looked at.
    fn named(p: *Parser, word: []const u8) Error!Val {
        const dot = std.mem.indexOfScalar(u8, word, '.') orelse
            return p.scope.vector(p.scope.ctx, "", word);
        if (p.scope.vector(p.scope.ctx, word[0..dot], word[dot + 1 ..])) |v|
            return v
        else |e| if (e != error.NoForm) return e;
        // `x1.out` is a node in a call; with a result of that name, the reason is its own.
        const why = p.m.why;
        return p.scope.vector(p.scope.ctx, "", word) catch |e| {
            if (p.scope.is_plot(p.scope.ctx, word[0..dot])) p.m.why = why;
            return e;
        };
    }

    fn literal(p: *Parser) Error!Val {
        const from = p.at;
        while (p.at < p.text.len) : (p.at += 1) {
            const c = p.text[p.at];
            const exponent = (c == '-' or c == '+') and p.at > from and
                std.ascii.toLower(p.text[p.at - 1]) == 'e' and p.at + 1 < p.text.len and
                std.ascii.isDigit(p.text[p.at + 1]) and std.ascii.isDigit(p.text[p.at - 2]);
            if (!std.ascii.isAlphanumeric(c) and c != '.' and !exponent) break;
        }
        const word = try std.ascii.allocLowerString(p.m.a, p.text[from..p.at]);
        const n = lexer.parseNumber(p.m.a, &p.g.lex, word) orelse
            return p.m.fail("'{s}' is no number", .{word});
        return p.m.literal(n);
    }

    /// `@m1[gm]`, a value inside a device.
    fn inside(p: *Parser) Error!Val {
        const end = std.mem.indexOfScalarPos(u8, p.text, p.at, ']') orelse
            return p.m.fail("'{s}' is no value of a device", .{p.text[p.at..]});
        defer p.at = end + 1;
        return p.scope.vector(p.scope.ctx, "", p.text[p.at .. end + 1]);
    }

    /// `word(`: a signal of the circuit, or a function of a formula.
    fn called(p: *Parser, word: []const u8) Error!Val {
        const m = p.m;
        const from = p.at - word.len;
        const dot = if (std.mem.lastIndexOfScalar(u8, word, '.')) |d| d + 1 else 0;
        if (signalPart(word[dot..])) |what| {
            const end = std.mem.indexOfScalarPos(u8, p.text, p.at, ')') orelse
                return m.fail("a '(' is not closed", .{});
            const names = p.text[p.at .. end + 1];
            p.at = end + 1;
            const text = try std.mem.concat(m.a, u8, &.{ word[dot .. dot + 1], names });
            const in = word[0..dot -| 1];
            const whole = try p.scope.vector(p.scope.ctx, in, text);
            return p.partOf(whole, what);
        }
        const fn_name = found: for (p.g.vectors) |f| {
            for (f.spellings) |s| if (std.ascii.eqlIgnoreCase(s, word)) break :found f.canon;
        } else return m.fail("no card has the function '{s}'", .{p.text[from..p.at]});
        p.at += 1;
        const x = try p.next(true);
        p.blanks();
        if (std.mem.eql(u8, fn_name, "empty") and p.take(')')) return .{
            .re = x.re,
            .level = .wave,
            .gathered = true,
        };
        if (!p.take(')')) return m.fail("'{s}' takes one value here", .{word});
        return p.function(fn_name, x);
    }

    /// `vdb(a)` of a small signal, and of any other what the function gives.
    fn partOf(p: *Parser, v: Val, what: []const u8) Error!Val {
        if (what.len == 0) return v;
        return p.function(switch (what[0]) {
            'd' => "db",
            'm' => "mag",
            'p' => "ph",
            'r' => "real",
            else => "imag",
        }, v);
    }

    fn function(p: *Parser, name: []const u8, x: Val) Error!Val {
        const m = p.m;
        const Own = enum { mag, db, ph, cph, real, imag, max, min };
        switch (std.meta.stringToEnum(Own, name) orelse {
            if (p.scope.degrees and isTurn(name))
                return m.fail("no card has '{s}' of an angle in degrees", .{name});
            return m.function(name, x);
        }) {
            .mag => return m.size(x),
            .db => return m.decibel(x),
            .ph => {
                const v = try m.angle(x);
                return if (p.scope.degrees) m.mul(v, try m.number(180.0 / std.math.pi)) else v;
            },
            .cph => return m.fail("'cph' goes on past half a turn, and no card says that", .{}),
            .real => {
                if (x.axis) return x;
                var v = try m.real(x);
                v.re = x.re;
                return v;
            },
            .imag => {
                var v = try m.real(x);
                v.re = x.im orelse v.re;
                return v;
            },
            .max => return p.scope.extreme(p.scope.ctx, x, true),
            .min => return p.scope.extreme(p.scope.ctx, x, false),
        }
    }

    fn deeper(p: *Parser) Error!void {
        p.depth += 1;
        if (p.depth > max_depth) return p.m.fail("it is nested too deep", .{});
    }

    fn take(p: *Parser, c: u8) bool {
        if (p.at >= p.text.len or p.text[p.at] != c) return false;
        p.at += 1;
        return true;
    }

    fn skip(p: *Parser, n: usize) bool {
        p.at += n;
        return true;
    }
};

/// The part of a signal `word` asks for before its parenthesis: "" of `v`
/// and `i`, `db` of `vdb`; null where it is no signal's name.
fn signalPart(word: []const u8) ?[]const u8 {
    if (word.len == 0 or word.len > 4) return null;
    const c = std.ascii.toLower(word[0]);
    if (c != 'v' and c != 'i') return null;
    if (word.len == 1) return "";
    // `im(` is the imaginary part, no current's size.
    if (c == 'v' and std.ascii.eqlIgnoreCase(word, "vmag")) return "m";
    for ([_][]const u8{ "db", "m", "p", "r", "i" }) |part|
        if (std.ascii.eqlIgnoreCase(word[1..], part))
            return if (c == 'i' and part[0] == 'm') null else part;
    return null;
}

/// `... - 1` behind the call that `text` starts with.
fn minusOne(text: []const u8) bool {
    var rest = std.mem.trimEnd(u8, text[0 .. text.len - 1], " \t");
    if (rest.len == 0 or rest[rest.len - 1] != '-') return false;
    rest = std.mem.trimEnd(u8, rest[0 .. rest.len - 1], " \t");
    return rest.len > 0 and rest[rest.len - 1] == ')';
}

fn isTurn(name: []const u8) bool {
    for ([_][]const u8{ "sin", "cos", "tan", "atan" }) |f|
        if (std.mem.eql(u8, f, name)) return true;
    return false;
}

/// A letter of a vector's name: `v1#branch`, `xdut.out`, `net$1`.
fn isName(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c >= 0x80 or
        std.mem.indexOfScalar(u8, "_.#$:", c) != null;
}
