//! A canonical expression made one the target computes to the same value:
//! what the source means by a function where that is its own (`means`), what
//! the target has no word for said with what it has (`says`), the netlist's
//! own functions put in place for a dialect with none, a choice in the form
//! there is. The facts are the two grammars'; the algebra is here.
//!
//! The text that comes out is spelled canonically and binds as the target
//! binds (`precedence`): `expr.write` respells it word by word.

const std = @import("std");
const grammar = @import("grammar");
const ir = @import("ir");
const schema = @import("schema");
const tree = @import("tree");
const expr_poly = @import("expr_poly.zig");
const expr_scan = @import("expr_scan.zig");
const Allocator = std.mem.Allocator;
const Grammar = grammar.Grammar;
const Meaning = grammar.Meaning;
const Node = tree.Node;
const Tree = tree.Tree;
const none = tree.none;
const assert = std.debug.assert;
const spellingOf = expr_scan.spellingOf;
const lowered = expr_scan.lowered;
const testing = std.testing;

/// What was done to an expression, or holds of what was left.
pub const Note = struct {
    /// `means` and `says`: `rule` put in place, `kept` where the target has
    /// one of that name that means something else. `differs`: `text`, what
    /// the grammar `of` says of the function or operator `name`, which stays.
    kind: enum { means, says, differs },
    rule: ?*const Meaning = null,
    kept: bool = false,
    name: []const u8 = "",
    text: []const u8 = "",
    of: []const u8 = "",
};

pub const Adapt = struct {
    /// The grammar the expression was read with; null for one built in the
    /// canonical vocabulary.
    from: ?*const Grammar,
    to: *const Grammar,
    kind: schema.Kind,
    funcs: ?*const ir.Funcs = null,
    notes: *std.ArrayList(Note),
    /// `run` was given text that is no expression by these rules.
    unread: bool = false,
    t: Tree = undefined,

    /// Which lines still apply to a node: all, to one the netlist wrote;
    /// the target's, to one of a `means` body; none, to one of a `says`.
    const Stage = enum { written, meant, said };

    /// How deep functions may stand in functions.
    const max_calls = 32;

    /// `text`, canonical, as canonical text the target reads as the same
    /// value. Text that is no expression comes back as it is.
    pub fn run(ad: *Adapt, arena: Allocator, text: []const u8) Allocator.Error![]const u8 {
        if (isOneWord(text) and ad.wordMeant(text) == null) return text;
        ad.t = (try tree.parse(arena, text, &schema.canonical)) orelse {
            ad.unread = true;
            return text;
        };
        const root = try ad.rewrite(ad.t.root, 0);
        return tree.print(arena, &ad.t, root, ad.to.binds());
    }

    // ---- private ----

    /// The node that stands for `at` in the target; its parts first.
    // Recursion: bounded by the depth the parser caps
    fn rewrite(ad: *Adapt, at: u32, calls: u8) Allocator.Error!u32 {
        try ad.signed(at);
        inline for (.{ "a", "b", "c", "next" }) |part| {
            const k = @field(ad.t.node(at), part);
            if (k != none) {
                const to = try ad.rewrite(k, calls);
                @field(ad.t.node(at), part) = to;
            }
        }
        return ad.settle(at, .written, calls);
    }

    const number_sign: Meaning = .{
        .lhs = "a + -2**y",
        .canon = "-",
        .args = &.{},
        .body = "a + (-2)**y",
    };
    const exponent_sign: Meaning = .{
        .lhs = "a + -x**y",
        .canon = "-",
        .args = &.{},
        .body = "a + x**(-y)",
    };

    /// A minus after another operator and before a power, where the source
    /// reads it apart (`differs negpow`) and outside a behavioural source: it
    /// is of a number's own sign, `1+(-2)**2`, else of the exponent,
    /// `1+x**(-2)`. Left, and said: after a power, and before a power of a
    /// power, whose parentheses may be the author's or the reader's.
    fn signed(ad: *Adapt, at: u32) Allocator.Error!void {
        const g = ad.from orelse return;
        if (g == ad.to or ad.kind == .bsource or for (g.differs) |*d| {
            if (std.mem.eql(u8, d.canon, "negpow")) break false;
        } else true) return;
        const n = ad.t.node(at).*;
        if (n.tag != .choice and (n.tag != .infix or n.op == .pow)) return;
        // What stands next to the operator: the first of `-2**2*3`.
        var place = &ad.t.node(at).b;
        while (ad.t.node(place.*).tag == .infix and !ad.isPow(place.*))
            place = &ad.t.node(place.*).a;
        const minus = ad.t.node(place.*).*;
        if (minus.tag != .prefix or !std.mem.eql(u8, std.mem.trim(u8, minus.text, " \t"), "-"))
            return;
        // The first of the powers: they are taken from the left.
        var first = minus.a;
        if (!ad.isPow(first)) return;
        while (ad.isPow(ad.t.node(first).a)) first = ad.t.node(first).a;
        const base = ad.t.node(first).a;
        if (ad.isPow(ad.bare(base))) return;
        place.* = minus.a;
        const number = ad.t.node(base).tag == .leaf and ad.isDigits(base, .any);
        const of = if (number) base else ad.t.node(first).b;
        const sign = try ad.t.add(.{ .tag = .prefix, .text = "-", .op = .sign, .a = of });
        const group = try ad.t.add(.{ .tag = .group, .text = "", .a = sign });
        if (number) ad.t.node(first).a = group else ad.t.node(first).b = group;
        const rule = if (number) &number_sign else &exponent_sign;
        try ad.notes.append(ad.t.arena, .{ .kind = .means, .rule = rule, .kept = true });
    }

    /// What `word` is where the source alone has such a variable (`means vt
    /// = ...`).
    fn wordMeant(ad: *const Adapt, word: []const u8) ?*const Meaning {
        const g = ad.from orelse return null;
        if (g == ad.to) return null;
        for (g.means) |*m|
            if (m.args.len == 0 and std.ascii.eqlIgnoreCase(m.canon, word)) return m;
        return null;
    }

    fn isPow(ad: *const Adapt, at: u32) bool {
        const n = ad.t.node(at);
        return n.tag == .infix and n.op == .pow;
    }

    /// The node for `at`, whose parts are settled, by the lines of `stage`.
    // Recursion: a body is settled by a later stage, or a call deeper, to max_calls
    fn settle(ad: *Adapt, at: u32, stage: Stage, calls: u8) Allocator.Error!u32 {
        switch (ad.t.node(at).tag) {
            .leaf => {
                const word = std.mem.trim(u8, ad.t.node(at).text, " \t");
                const m = (if (stage == .written) ad.wordMeant(word) else null) orelse return at;
                try ad.notes.append(ad.t.arena, .{ .kind = .means, .rule = m });
                return ad.put(m.body, m.args, at, .meant, calls);
            },
            .group, .arg => return at,
            .call, .infix, .prefix, .choice => {},
        }
        if (stage == .written) {
            if (try ad.inlined(at, calls)) |body| return body;
            if (ad.from) |g| if (ad.find(g.means, at)) |m| if (!isItself(m)) {
                try ad.differingAlways(g, at);
                const kept = ad.spelled(at);
                if (kept) if (ad.find(ad.to.means, at)) |o|
                    if (std.mem.eql(u8, o.body, m.body)) return at;
                try ad.notes.append(ad.t.arena, .{ .kind = .means, .rule = m, .kept = kept });
                return ad.put(m.body, m.args, at, .meant, calls);
            };
            if (ad.from) |g| try ad.differing(g, at);
        }
        if (stage != .said) if (ad.find(ad.to.says, at)) |m| {
            // `says x ** y = x ** y when x number`: as it is, there.
            if (isItself(m)) return at;
            try ad.differingAlways(ad.to, at);
            try ad.notes.append(ad.t.arena, .{ .kind = .says, .rule = m });
            return ad.put(m.body, m.args, at, .said, calls);
        };
        try ad.differing(ad.to, at);
        if (stage != .said and !ad.spelled(at)) if (try ad.tabled(at, calls)) |t| return t;
        return ad.choiceForm(at);
    }

    /// `table(x, x0, y0, x1, y1, ...)`, whose ends hold, or `pwl(...)`, whose
    /// ends go on, as choices, for a target with no such function.
    // Recursion: `settle` of the body, whose operators are later stages'
    fn tabled(ad: *Adapt, at: u32, calls: u8) Allocator.Error!?u32 {
        if (ad.t.node(at).tag != .call) return null;
        const clamp = ad.t.isWord(at, "table");
        if (!clamp and !ad.t.isWord(at, "pwl")) return null;
        const n = ad.count(at);
        if (n < 5 or n % 2 == 0) return null;
        const names = try ad.t.arena.alloc([]const u8, n);
        for (names, 0..) |*name, i| name.* = try ad.t.arena.print("p{d}", .{i});
        const body = try expr_poly.table(ad.t.arena, (n - 1) / 2, clamp);
        return try ad.put(body, names, at, .meant, calls);
    }

    /// The body of the netlist's own function `at` calls, where the target
    /// has no functions of a netlist.
    // Recursion: `settle` of the body, a call deeper, to max_calls
    fn inlined(ad: *Adapt, at: u32, calls: u8) Allocator.Error!?u32 {
        const funcs = ad.funcs orelse return null;
        const n = ad.t.node(at);
        if (n.tag != .call or ad.to.canWrite(.func) or calls == max_calls) return null;
        const name = std.mem.trim(u8, n.text, " \t");
        if (schema.isFunction(name)) return null;
        const f = funcs.get(try lowered(ad.t.arena, name)) orelse return null;
        if (f.body.len == 0 or f.args.len != ad.count(at)) return null;
        return try ad.put(f.body, f.args, at, .written, calls + 1);
    }

    /// `body` in the place of `at`: each name of `names` in it is that
    /// argument or operand of `at`. Its nodes are settled by `stage`.
    // Recursion: see `settle`
    fn put(
        ad: *Adapt,
        body: []const u8,
        names: []const []const u8,
        at: u32,
        stage: Stage,
        calls: u8,
    ) Allocator.Error!u32 {
        const root = (try tree.parseInto(&ad.t, body, &schema.canonical)) orelse return at;
        return ad.fill(root, names, at, stage, calls);
    }

    /// Node `k` of a body, its arguments put in and settled.
    // Recursion: bounded by the depth the parser caps
    fn fill(
        ad: *Adapt,
        k: u32,
        names: []const []const u8,
        at: u32,
        stage: Stage,
        calls: u8,
    ) Allocator.Error!u32 {
        if (ad.t.node(k).tag == .leaf) {
            for (names, 0..) |name, i|
                if (std.ascii.eqlIgnoreCase(name, ad.t.node(k).text)) return ad.given(at, i);
            return k;
        }
        inline for (.{ "a", "b", "c", "next" }) |part| {
            const x = @field(ad.t.node(k), part);
            if (x != none) {
                const to = try ad.fill(x, names, at, stage, calls);
                const as = switch (ad.t.node(k).tag) {
                    // An argument of a call needs no parentheses.
                    .arg => if (part[0] == 'a') ad.bare(to) else to,
                    // `x-(-1)`, not `x--1`.
                    .infix, .prefix => if (ad.t.node(to).tag == .prefix)
                        try ad.t.add(.{ .tag = .group, .text = "", .a = to })
                    else
                        to,
                    else => to,
                };
                @field(ad.t.node(k), part) = as;
            }
        }
        // The author's parentheses and the body's, but around one word.
        if (ad.t.node(k).tag == .group) {
            const in = ad.bare(k);
            return switch (ad.t.node(in).tag) {
                .leaf, .call => in,
                else => if (ad.t.node(ad.t.node(k).a).tag == .group) ad.t.node(k).a else k,
            };
        }
        const plain = ad.simpler(k);
        if (plain != k) return plain;
        return ad.settle(k, stage, calls);
    }

    /// A node the algebra knows a shorter form of: a magnitude of what has
    /// no sign, an even power of a magnitude, a whole number cut to one.
    fn simpler(ad: *Adapt, at: u32) u32 {
        const n = ad.t.node(at);
        if (n.tag != .call and n.tag != .infix) return at;
        if (ad.t.isWord(at, "abs") and ad.count(at) == 1) {
            if (ad.isPositive(ad.operand(at, 0))) return ad.operand(at, 0);
        }
        if (ad.t.isWord(at, "int") and ad.count(at) == 1) {
            if (ad.isDigits(ad.operand(at, 0), .whole)) return ad.operand(at, 0);
        }
        if ((ad.t.isWord(at, "pow") or ad.t.isWord(at, "**")) and ad.count(at) == 2) {
            const x = ad.operand(at, 0);
            const even = ad.isDigits(ad.operand(at, 1), .even);
            if (even and ad.t.node(x).tag == .call and ad.t.isWord(x, "abs")) {
                const inner = ad.operand(x, 0);
                if (n.tag == .call) ad.t.node(n.a).a = inner else n.a = inner;
            }
        }
        return at;
    }

    /// The line of `list` for the function or operator `at` is: one for
    /// this kind of statement before one for all.
    fn find(ad: *const Adapt, list: []const Meaning, at: u32) ?*const Meaning {
        var general: ?*const Meaning = null;
        for (list) |*m| {
            if (m.kind != null and m.kind.? != ad.kind) continue;
            if (!ad.t.isWord(at, m.canon) or ad.count(at) != m.args.len) continue;
            if (m.when) |w| if (!ad.holds(w, at)) continue;
            if (m.kind != null) return m;
            if (general == null) general = m;
        }
        return general;
    }

    /// As `differing`, only the lines with no condition: they hold of what
    /// is rewritten too.
    fn differingAlways(ad: *Adapt, g: *const Grammar, at: u32) Allocator.Error!void {
        for (g.differs) |*d| {
            if (d.when != null or std.mem.eql(u8, d.canon, "negpow")) continue;
            if (ad.t.isWord(at, d.canon)) return ad.differing(g, at);
        }
    }

    /// Notes what grammar `g` says of `at`, which stays as it is.
    fn differing(ad: *Adapt, g: *const Grammar, at: u32) Allocator.Error!void {
        for (g.differs) |*d| {
            if (d.kind != null and d.kind.? != ad.kind) continue;
            if (std.mem.eql(u8, d.canon, "negpow")) {
                // What is written there has parentheses (`precedence`).
                if (g == ad.to or !ad.isNegPow(at)) continue;
            } else {
                if (!ad.t.isWord(at, d.canon)) continue;
                // A sign is spelled as a difference is.
                if (ad.t.node(at).tag == .prefix and d.canon[0] == '-') continue;
                if (d.when) |w| if (!ad.holds(w, at)) continue;
            }
            const known = for (ad.notes.items) |k| {
                if (k.kind == .differs and k.text.ptr == d.text.ptr) break true;
            } else false;
            if (!known) try ad.notes.append(ad.t.arena, .{
                .kind = .differs,
                .name = d.canon,
                .text = d.text,
                .of = g.name,
            });
        }
    }

    /// `c ? a : b` as `if(c, a, b)`, or the other way round, where the
    /// target has the other form only.
    fn choiceForm(ad: *Adapt, at: u32) Allocator.Error!u32 {
        const n = ad.t.node(at).*;
        const ternary = spellingOf(ad.to.operators, "ternary") != null;
        const call = spellingOf(ad.to.functions, "if") != null;
        if (ternary == call) return at;
        if (n.tag == .choice and call) {
            const c = try ad.t.add(.{ .tag = .arg, .text = " ", .a = ad.bare(n.c) });
            const b = try ad.t.add(.{ .tag = .arg, .text = " ", .a = ad.bare(n.b), .next = c });
            const a = try ad.t.add(.{ .tag = .arg, .text = "", .a = ad.bare(n.a), .next = b });
            return ad.t.add(.{ .tag = .call, .text = "if", .a = a });
        }
        if (n.tag == .call and ternary and ad.t.isWord(at, "if") and ad.count(at) == 3) {
            const pick = try ad.t.add(.{
                .tag = .choice,
                .op = .ternary,
                .text = " ? ",
                .text2 = " : ",
                .a = ad.operand(at, 0),
                .b = ad.operand(at, 1),
                .c = ad.operand(at, 2),
            });
            // A choice inside a choice keeps its own parentheses.
            return ad.t.add(.{ .tag = .group, .text = "", .a = pick });
        }
        return at;
    }

    // What a node is.

    /// A minus after another operator, before a power: `1+-2**2`.
    fn isNegPow(ad: *const Adapt, at: u32) bool {
        const n = ad.t.node(at);
        if (n.tag != .infix and n.tag != .choice) return false;
        var next = n.b;
        while (ad.t.node(next).tag == .infix and !ad.isPow(next)) next = ad.t.node(next).a;
        const r = ad.t.node(next);
        if (r.tag != .prefix or r.op != .sign) return false;
        const x = ad.t.node(r.a);
        return x.tag == .infix and x.op == .pow;
    }

    fn holds(ad: *const Adapt, w: grammar.When, at: u32) bool {
        var left = w.args;
        const all = while (left != 0) : (left &= left - 1) {
            const x = ad.operand(at, @ctz(left));
            const is = switch (w.is) {
                .live => ad.isLive(x),
                .positive => ad.isPositive(x),
                .whole => ad.mayBeWhole(x),
                .round => ad.isRound(x),
                .number => ad.isDigits(x, .any),
                .integer => ad.isDigits(x, .plain),
                .even => ad.isDigits(x, .even),
                .odd => ad.isDigits(x, .whole) and !ad.isDigits(x, .even),
                .fraction => ad.isDigits(x, .any) and !ad.isDigits(x, .whole),
            };
            if (!is) break false;
        } else true;
        return all != w.unless;
    }

    /// Read from the circuit: a probe, or the time, somewhere in it.
    // Recursion: bounded by the depth the parser caps
    fn isLive(ad: *const Adapt, at: u32) bool {
        if (at == none) return false;
        const n = ad.t.node(at);
        if (n.tag == .leaf) return n.text[0] == '@' or std.mem.eql(u8, n.text, "time") or
            std.mem.indexOfScalar(u8, n.text, '(') != null;
        return ad.isLive(n.a) or ad.isLive(n.b) or ad.isLive(n.c) or ad.isLive(n.next);
    }

    /// Could a dialect that keeps whole numbers apart take it for one?
    // Recursion: bounded by the depth the parser caps
    fn mayBeWhole(ad: *const Adapt, at: u32) bool {
        const n = ad.t.node(at);
        return switch (n.tag) {
            .leaf => ad.isDigits(at, .plain) or !(ad.isDigits(at, .any) or ad.isLive(at)),
            .group, .arg, .prefix => ad.mayBeWhole(n.a),
            .infix => switch (n.op) {
                .add, .sub, .mul, .div, .mod, .idiv, .pow => ad.mayBeWhole(n.a) and
                    ad.mayBeWhole(n.b),
                else => true,
            },
            .choice => ad.mayBeWhole(n.b) or ad.mayBeWhole(n.c),
            .call => for ([_][]const u8{ "abs", "min", "max", "int", "sgn", "if" }) |f| {
                if (ad.t.isWord(at, f)) break true;
            } else false,
        };
    }

    /// Only numbers in it, each of a whole value?
    // Recursion: bounded by the depth the parser caps
    fn isRound(ad: *const Adapt, at: u32) bool {
        const n = ad.t.node(at);
        return switch (n.tag) {
            .leaf => ad.isDigits(at, .whole),
            .group, .arg, .prefix => ad.isRound(n.a),
            .infix => ad.isRound(n.a) and ad.isRound(n.b),
            .choice, .call => false,
        };
    }

    /// Known not to be below 0?
    // Recursion: bounded by the depth the parser caps
    fn isPositive(ad: *const Adapt, at: u32) bool {
        const n = ad.t.node(at);
        switch (n.tag) {
            .leaf => return ad.isDigits(at, .any),
            .group => return ad.isPositive(n.a),
            .infix => return switch (n.op) {
                .pow => ad.isPositive(n.a) or ad.isDigits(n.b, .even),
                .add, .mul, .div => ad.isPositive(n.a) and ad.isPositive(n.b),
                else => false,
            },
            .call => {},
            else => return false,
        }
        for ([_][]const u8{ "abs", "sqrt", "exp" }) |f| if (ad.t.isWord(at, f)) return true;
        return ad.t.isWord(at, "pow") and ad.count(at) == 2 and
            (ad.isPositive(ad.operand(at, 0)) or ad.isDigits(ad.operand(at, 1), .even));
    }

    /// A number written out: any, digits alone, a whole one, or an even one.
    fn isDigits(ad: *const Adapt, at: u32, what: enum { any, plain, whole, even }) bool {
        const n = ad.t.node(ad.bare(at));
        if (n.tag == .prefix and n.op == .sign) return ad.isDigits(n.a, what);
        if (n.tag != .leaf or !(std.ascii.isDigit(n.text[0]) or n.text[0] == '.')) return false;
        const x = std.fmt.parseFloat(f64, n.text) catch return false;
        return switch (what) {
            .any => true,
            .plain => std.mem.indexOfAny(u8, n.text, ".eE") == null,
            .whole => @trunc(x) == x,
            .even => @trunc(x / 2) * 2 == x,
        };
    }

    /// Does the target spell the function or operator `at` is?
    fn spelled(ad: *const Adapt, at: u32) bool {
        const n = ad.t.node(at);
        if (n.tag == .call) return spellingOf(
            ad.to.functions,
            std.mem.trim(u8, n.text, " \t"),
        ) != null;
        return hasOperator(ad.to, n.op);
    }

    /// How many arguments or operands `at` has.
    fn count(ad: *const Adapt, at: u32) usize {
        const n = ad.t.node(at);
        if (n.tag != .call) return @as(usize, 1) + @intFromBool(n.b != none) +
            @intFromBool(n.c != none);
        var k: usize = 0;
        var arg = n.a;
        while (arg != none) : (arg = ad.t.node(arg).next) k += 1;
        return k;
    }

    /// Argument or operand `i` of `at`, without its parentheses.
    fn operand(ad: *const Adapt, at: u32, i: usize) u32 {
        return ad.bare(ad.given(at, i));
    }

    /// Argument or operand `i` of `at`, as it was written.
    fn given(ad: *const Adapt, at: u32, i: usize) u32 {
        const n = ad.t.node(at);
        if (n.tag != .call) return switch (i) {
            0 => n.a,
            1 => n.b,
            else => n.c,
        };
        var arg = n.a;
        for (0..i) |_| arg = ad.t.node(arg).next;
        return ad.t.node(arg).a;
    }

    fn bare(ad: *const Adapt, at: u32) u32 {
        var k = at;
        while (ad.t.node(k).tag == .group) k = ad.t.node(k).a;
        return k;
    }
};

/// `text` read by the bindings `from`, as text the bindings `to` read the
/// same way. Text that is no expression comes back as it is.
pub fn regroup(
    arena: Allocator,
    text: []const u8,
    from: *const schema.Bindings,
    to: *const schema.Bindings,
) Allocator.Error![]const u8 {
    if (from == to or isOneWord(text)) return text;
    const t = (try tree.parse(arena, text, from)) orelse return text;
    return tree.print(arena, &t, t.root, to);
}

/// `x ** y = x ** y when y even`: there it is the canonical one.
fn isItself(m: *const Meaning) bool {
    return std.mem.eql(u8, m.lhs, m.body);
}

/// Has the dialect the operator? Those every dialect has need no line.
pub fn hasOperator(g: *const Grammar, op: schema.Op) bool {
    return switch (op) {
        .sign, .mul, .div, .add, .sub, .lt, .gt, .le, .ge, .eq, .ne, .@"and", .@"or" => true,
        else => spellingOf(g.operators, @tagName(op)) != null,
    };
}

// ---- private ----

/// One name or number: nothing in it binds or is called.
fn isOneWord(text: []const u8) bool {
    for (text) |c| if (!std.ascii.isAlphanumeric(c) and c != '_' and c != '.') return false;
    return true;
}

test "what two small dialects mean and say" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var diag: grammar.Diag = .{};
    errdefer std.debug.print("{s}\n", .{diag.msg});
    // The power drops a sign and binds from the left; functions of a netlist.
    const from = try grammar.compile(a,
        \\dialect a
        \\lexer
        \\end
        \\rule func = ".func" name args* expr
        \\functions
        \\  same abs pow pwr sgn ln
        \\end
        \\operators
        \\  pow "**"
        \\  ternary "?"
        \\  not "!"
        \\end
        \\means x ** y = pow(abs(x),y)
        \\means pwr(x, y) = pow(abs(x),y)
        \\means bsource pwr(x, y) = sgn(x)*pow(abs(x),y)
    , "", &diag);
    // Whole numbers divide to a whole number, no `!`, no `sgn`.
    const to = try grammar.compile(a,
        \\dialect b
        \\lexer
        \\end
        \\functions
        \\  same abs pow if ln max
        \\end
        \\operators
        \\  pow "**"
        \\end
        \\precedence
        \\  sign
        \\  pow right
        \\  mul div
        \\  add sub
        \\  lt gt le ge
        \\  eq ne
        \\  and
        \\  or
        \\end
        \\says sgn(x) = (x>0)-(x<0)
        \\says !x = x==0
        \\says x / y = x*1.0/y when x y whole
        \\says bsource ln(x) = ln(max(x,1e-38)) when x live
        \\differs pow(x, y) unless y integer : the exponent is cut
    , "", &diag);
    var funcs: ir.Funcs = .empty;
    try funcs.put(a, "f", .{ .args = &.{ "u", "v" }, .body = "u*v+1" });
    try funcs.put(a, "g", .{ .args = &.{"u"}, .body = "f(u,2)-u" });
    const cases = [_]struct { schema.Kind, []const u8, []const u8 }{
        .{ .param, "a/b/2", "a*1.0/b/2" },
        .{ .param, "a/2.5 + 1e3/b", "a/2.5 + 1e3/b" },
        .{ .bsource, "v(a)/2", "v(a)/2" },
        .{ .param, "-x**2", "-pow(x,2)" },
        .{ .param, "x**3", "pow(abs(x),3)" },
        .{ .param, "2**y", "pow(2,y)" },
        .{ .param, "pwr(x,3)", "pow(abs(x),3)" },
        .{ .bsource, "2*pwr(v(a), 3)", "2*(((v(a)>0)-(v(a)<0))*pow(abs(v(a)),3))" },
        .{ .param, "!(a>2)+1", "((a>2)==0)+1" },
        .{ .param, "a>0 ? b : c", "if(a>0, b, c)" },
        .{ .param, "g(x+1)*2", "((x+1)*2+1-(x+1))*2" },
        .{ .bsource, "ln(v(a))", "ln(max(v(a),1e-38))" },
        .{ .bsource, "ln(a)", "ln(a)" },
        .{ .param, "[1, 2]", "[1, 2]" },
    };
    for (cases) |k| {
        var notes: std.ArrayList(Note) = .empty;
        var ad: Adapt = .{
            .from = &from,
            .to = &to,
            .kind = k[0],
            .funcs = &funcs,
            .notes = &notes,
        };
        try testing.expectEqualStrings(k[2], try ad.run(a, k[1]));
    }
    // What stays and means something else is noted, once, where it does.
    var notes: std.ArrayList(Note) = .empty;
    var ad: Adapt = .{ .from = null, .to = &to, .kind = .param, .notes = &notes };
    _ = try ad.run(a, "pow(a,b)+pow(b,a)+pow(a,2)");
    try testing.expectEqual(1, notes.items.len);
    try testing.expectEqualStrings("the exponent is cut", notes.items[0].text);
    try testing.expectEqualStrings("(2**3)**2", try regroup(a, "2**3**2", blk: {
        var left = schema.canonical;
        left.set(.pow, .{ .level = left.get(.pow).level });
        break :blk &left;
    }, &schema.canonical));
}
