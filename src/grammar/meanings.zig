//! Directives of what an expression computes in a dialect: the section
//! `precedence`, how its operators bind, and the lines `means`, `says` and
//! `differs`, what a function or an operator computes here, how one this
//! dialect lacks is written, and what no line can say exactly.

const std = @import("std");
const schema = @import("schema");
const tree = @import("tree");
const context = @import("context.zig");
const tables = @import("tables.zig");
const types = @import("types.zig");
const C = context.C;
const Error = context.Error;
const Lines = context.Lines;
const args = context.args;
const Grammar = tables.Grammar;
const Differs = types.Differs;
const Meaning = types.Meaning;
const When = types.When;
const Op = schema.Op;
const assert = std.debug.assert;

/// The operators a dialect must place: the ones every dialect has, and
/// those its `operators` section spells.
const always = [_]Op{ .pow, .sign, .mul, .div, .add, .sub, .lt, .gt, .le, .ge, .eq, .ne };

/// `precedence`, then a line a level up to `end`, the tightest first: the
/// operators that bind alike, and `right` or `alone` for the level.
pub fn precedence(c: *C, g: *Grammar, lines: *Lines) Error!void {
    const open = lines.no;
    // An operator with no line is one this dialect does not have: below all.
    var out: schema.Bindings = .initFill(.{ .level = 0 });
    var seen: std.enums.EnumSet(Op) = .empty;
    // Counted down from above any line there can be: every operator its own.
    var level: u8 = std.enums.values(Op).len;
    while (lines.next()) |line| {
        if (std.mem.eql(u8, line, "end")) break;
        if (level == 0) return c.fail(lines.no, "more levels than operators", .{});
        var bind: schema.Binding = .{ .level = level };
        for (try args(c, lines.no, line)) |w| {
            bind.right = bind.right or std.mem.eql(u8, w, "right");
            bind.alone = bind.alone or std.mem.eql(u8, w, "alone");
        }
        for (try args(c, lines.no, line)) |w| {
            if (std.mem.eql(u8, w, "right") or std.mem.eql(u8, w, "alone")) continue;
            const op = std.meta.stringToEnum(Op, w) orelse
                return c.fail(lines.no, "unknown operator '{s}'", .{w});
            if (seen.contains(op)) return c.fail(lines.no, "'{s}' has two levels", .{w});
            seen.insert(op);
            out.set(op, bind);
        }
        level -= 1;
    } else return c.fail(lines.no, "precedence is missing 'end'", .{});
    assert(lines.no > open);
    for (always) |op| if (!seen.contains(op))
        return c.fail(open, "precedence has no level for '{s}'", .{@tagName(op)});
    g.bindings = out;
}

/// `means [kind] f(x, y) = expression [when|unless x live]`, and the same
/// after `says`; an operator stands between its operands (`x ** y`, `!x`).
pub fn meaning(
    c: *C,
    list: []const Meaning,
    no: u32,
    head: []const u8,
    rest: []const u8,
) Error![]const Meaning {
    const eq = std.mem.indexOf(u8, rest, " = ") orelse
        return c.fail(no, "{s} is `{s} [kind] f(x, y) = expression`", .{ head, head });
    var m: Meaning = .{ .lhs = "", .canon = "", .args = &.{}, .body = "" };
    m.kind, m.lhs = splitKind(std.mem.trim(u8, rest[0..eq], " \t"));
    m.canon, m.args = try pattern(c, no, head, m.lhs);
    m.body, m.when = try splitWhen(c, no, rest[eq + 3 ..], m.args);
    try checkBody(c, no, &m);
    return c.add(Meaning, list, m);
}

/// `differs name : reason`, or
/// `differs [kind] f(x, y) [when|unless x live] : reason`.
pub fn differs(c: *C, g: *Grammar, no: u32, rest: []const u8) Error!void {
    const colon = std.mem.indexOf(u8, rest, " : ") orelse
        return c.fail(no, "differs is `differs function-or-operator : reason`", .{});
    const what = std.mem.trim(u8, rest[0..colon], " \t");
    const text = rest[colon + 3 ..];
    if (std.mem.indexOfAny(u8, what, " (") == null) {
        // `pow` is a function and an operator: both are meant.
        const op = std.meta.stringToEnum(Op, what);
        const quirk = op == null and for (schema.operators) |k| {
            if (std.mem.eql(u8, k, what)) break true;
        } else false;
        if (op) |o|
            g.differs = try c.add(Differs, g.differs, .{ .canon = tree.spelling(o), .text = text });
        if (schema.isFunction(what) or quirk)
            g.differs = try c.add(Differs, g.differs, .{ .canon = what, .text = text })
        else if (op == null)
            return c.fail(no, "unknown function or operator '{s}'", .{what});
        return;
    }
    // The condition stands after the arguments: split it off before them.
    const at = whenAt(what) orelse what.len;
    assert(at <= what.len);
    const kind, const lhs = splitKind(std.mem.trim(u8, what[0..at], " "));
    const canon, const names = try pattern(c, no, "differs", lhs);
    _, const when = try splitWhen(c, no, what, names);
    g.differs = try c.add(Differs, g.differs, .{
        .kind = kind,
        .canon = canon,
        .text = text,
        .when = when,
    });
}

// ---- private ----

/// The kind of statement a line is for, where it names one first
/// (`bsource pwr(x, y)`), and the rest.
fn splitKind(text: []const u8) struct { ?schema.Kind, []const u8 } {
    const sp = std.mem.indexOfScalar(u8, text, ' ') orelse return .{ null, text };
    const kind = schema.kindFromName(text[0..sp]) orelse return .{ null, text };
    return .{ kind, std.mem.trim(u8, text[sp..], " \t") };
}

/// The function or operator on the left of a line, and its arguments.
fn pattern(
    c: *C,
    no: u32,
    head: []const u8,
    text: []const u8,
) Error!struct { []const u8, []const []const u8 } {
    const t = (try tree.parse(c.gpa, text, &schema.canonical)) orelse
        return c.fail(no, "{s} needs `f(x, y)` or `x ** y`, found '{s}'", .{ head, text });
    const n = t.node(t.root);
    var names: []const []const u8 = &.{};
    switch (n.tag) {
        .call => {
            var arg = n.a;
            while (arg != tree.none) : (arg = t.node(arg).next)
                names = try c.add([]const u8, names, t.node(t.node(arg).a).text);
            const canon = std.mem.trim(u8, n.text, " \t");
            // A function only this dialect has may be given its meaning.
            if (!schema.isFunction(canon) and !std.mem.eql(u8, head, "means"))
                return c.fail(no, "unknown function '{s}'", .{canon});
            return .{ canon, names };
        },
        // A variable only this dialect has (PSpice's VT).
        .leaf => {
            const word = std.mem.trim(u8, n.text, " \t");
            if (!std.mem.eql(u8, head, "means") or schema.isVariable(word))
                return c.fail(no, "{s} of a name is for a variable of this dialect alone", .{head});
            return .{ word, names };
        },
        .infix, .prefix => {
            for ([_]u32{ n.a, n.b }) |k| if (k != tree.none) {
                names = try c.add([]const u8, names, t.node(k).text);
            };
            return .{ tree.spelling(n.op), names };
        },
        else => return c.fail(no, "{s} needs `f(x, y)` or `x ** y`, found '{s}'", .{ head, text }),
    }
}

/// Where the ` when ` or ` unless ` of `text` stands.
fn whenAt(text: []const u8) ?usize {
    return std.mem.lastIndexOf(u8, text, " when ") orelse
        std.mem.lastIndexOf(u8, text, " unless ");
}

/// `body` and its condition (`when x y live`) apart.
fn splitWhen(
    c: *C,
    no: u32,
    text: []const u8,
    names: []const []const u8,
) Error!struct { []const u8, ?When } {
    const at = whenAt(text) orelse return .{ std.mem.trim(u8, text, " \t"), null };
    const words = try args(c, no, text[at..]);
    if (words.len < 3) return c.fail(no, "a condition is `when x live`", .{});
    const is = std.meta.stringToEnum(When.Is, words[words.len - 1]) orelse return c.fail(
        no,
        "unknown condition '{s}' (grammar-reference.md lists them)",
        .{words[words.len - 1]},
    );
    var when: When = .{ .args = 0, .is = is, .unless = std.mem.eql(u8, words[0], "unless") };
    for (words[1 .. words.len - 1]) |w| {
        const i = for (names, 0..) |n, i| {
            if (std.mem.eql(u8, n, w)) break i;
        } else return c.fail(no, "'{s}' is no argument of this line", .{w});
        when.args |= @as(u32, 1) << @intCast(i);
    }
    assert(when.args != 0);
    return .{ std.mem.trim(u8, text[0..at], " \t"), when };
}

/// The body is an expression of the arguments: a mistyped name would be
/// written out as a parameter no netlist has.
fn checkBody(c: *C, no: u32, m: *const Meaning) Error!void {
    const t = (try tree.parse(c.gpa, m.body, &schema.canonical)) orelse
        return c.fail(no, "'{s}' is no expression", .{m.body});
    for (t.nodes.items) |n| switch (n.tag) {
        .call => {
            const name = std.mem.trim(u8, n.text, " \t");
            if (!schema.isFunction(name)) return c.fail(no, "unknown function '{s}'", .{name});
        },
        .leaf => if (std.ascii.isAlphabetic(n.text[0])) {
            for (m.args) |a| {
                if (std.mem.eql(u8, a, n.text)) break;
            } else if (!schema.isVariable(n.text))
                return c.fail(no, "'{s}' is no argument of {s}", .{ n.text, m.canon });
        },
        else => {},
    };
}
