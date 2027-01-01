//! Expressions, translated token by token.
//!
//! An expression is stored in the IR in one canonical spelling: numbers as
//! `1.5e-12`, functions and simulator variables under the names listed in
//! `schema.zig`, operators as `schema.Op` says, binding as
//! `schema.canonical` says. The author's spacing, parentheses and operand
//! order are kept.
//!
//! `read` maps a dialect's spelling onto the canonical one and `write` maps
//! it back, both driven by the `functions`, `variables`, `operators` and
//! `precedence` sections of the grammar. What an expression computes, where
//! two dialects differ, is settled between the two, by `Adapt`. What else
//! is done with canonical text is in the files below, re-exported under the
//! same names.

const std = @import("std");
const grammar = @import("grammar");
const schema = @import("schema");
const tree = @import("tree");
const lexer = @import("lexer");
const ir = @import("ir");
const Allocator = std.mem.Allocator;
const Grammar = grammar.Grammar;
const expr_scan = @import("expr_scan.zig");
const isWordChar = expr_scan.isWordChar;
const wordEnd = expr_scan.wordEnd;
const canonOf = expr_scan.canonOf;
const spellingOf = expr_scan.spellingOf;
const nextIsCall = expr_scan.nextIsCall;
const numberEnd = expr_scan.numberEnd;
const lowered = expr_scan.lowered;
const expr_eval = @import("expr_eval.zig");
const expr_adapt = @import("expr_adapt.zig");
pub const poly = @import("expr_poly.zig");
const expr_rename = @import("expr_rename.zig");
const expr_arith = @import("expr_arith.zig");
const testing = std.testing;

pub const isPlainNumber = expr_eval.isPlainNumber;
pub const eval = expr_eval.eval;
pub const rename = expr_rename.rename;
pub const Adapt = expr_adapt.Adapt;
pub const Note = expr_adapt.Note;
pub const regroup = expr_adapt.regroup;
pub const canonText = expr_arith.canonText;
pub const Op = expr_arith.Op;
pub const arith = expr_arith.arith;
pub const halve = expr_arith.halve;
pub const Thresholds = expr_arith.Thresholds;
pub const thresholds = expr_arith.thresholds;
pub const convert = expr_arith.convert;
pub const convertFlat = expr_arith.convertFlat;

pub const Problem = struct {
    /// `shadowed`: a parameter whose name the target takes for a variable.
    kind: enum { function, variable, operator, shadowed },
    text: []const u8,
};

/// Settles the spelling of a name the netlist itself defines: a call
/// (`space` null), or a name of `space`.
pub const Resolver = struct {
    ctx: ?*const anyopaque = null,
    func: ?*const fn (
        ctx: ?*const anyopaque,
        arena: Allocator,
        word: []const u8,
        space: ?schema.Space,
    ) Allocator.Error![]const u8 = null,

    fn resolve(
        r: Resolver,
        arena: Allocator,
        word: []const u8,
        space: ?schema.Space,
    ) Allocator.Error![]const u8 {
        const f = r.func orelse return word;
        return f(r.ctx, arena, word, space);
    }
};

pub const canon_ne = "!=";

/// Before a parameter whose name is a simulator variable's canonical name
/// in a dialect where that word is no variable (Spectre's `temper`,
/// LTspice's `hertz`): in canonical text it is the parameter, and the
/// plain word the variable.
pub const param_mark = '`';

/// A name `readWord` read: where it ends, its canonical spelling, and
/// whether the parameter mark goes before it.
const ReadWord = struct { end: usize, name: []const u8, mark: bool };

/// An operator and the length of the spelling matched.
const OpMatch = struct { op: schema.Op, len: usize };

/// What `write` was given, for the parts of the text it writes.
const Writing = struct {
    arena: Allocator,
    g: *const Grammar,
    user_funcs: ?*const ir.Funcs,
    foreign: bool,
    problems: *std.ArrayList(Problem),
    flat: ?*const ir.CaselessSet,

    /// The names of the probe `v(x1.n,b)` whose `(` is at `text[open]`, as
    /// the target writes a path; null where they are more than names. The end.
    fn writeProbe(
        wr: Writing,
        w: *std.Io.Writer,
        text: []const u8,
        open: usize,
        device: bool,
    ) Allocator.Error!?usize {
        const close = std.mem.indexOfScalarPos(u8, text, open + 1, ')') orelse return null;
        const inner = text[open + 1 .. close];
        if (std.mem.indexOfAny(u8, inner, "({" ++ .{param_mark}) != null) return null;
        w.writeByte('(') catch return error.OutOfMemory;
        var it = std.mem.splitScalar(u8, inner, ',');
        var first = true;
        while (it.next()) |arg| : (first = false) {
            const name = std.mem.trim(u8, arg, " ");
            const flat = if (wr.flat) |f| f.contains(name) else false;
            const said = try grammar.paths.write(wr.arena, wr.g, name, device, flat);
            w.print("{s}{s}", .{ if (first) "" else ",", said }) catch return error.OutOfMemory;
        }
        w.writeByte(')') catch return error.OutOfMemory;
        return close + 1;
    }

    /// The marked parameter at `text[i..]`, under its own name; where the
    /// target spells a variable so, the word is the variable there. Its end.
    fn writeMarked(
        wr: Writing,
        w: *std.Io.Writer,
        text: []const u8,
        i: usize,
    ) Allocator.Error!usize {
        std.debug.assert(text[i] == param_mark);
        const cfg = &wr.g.lex;
        const j = wordEnd(text, i + 1);
        const word = text[i + 1 .. j];
        for (wr.g.variables) |v| for (v.spellings) |sp| {
            if (if (cfg.case_sensitive) schema.eq(
                sp,
                word,
            ) else std.ascii.eqlIgnoreCase(sp, word)) try wr.problems.append(
                wr.arena,
                .{ .kind = .shadowed, .text = word },
            );
        };
        w.writeAll(word) catch return error.OutOfMemory;
        return j;
    }

    /// The name at `text[i..]` in the target's spelling: a function or a
    /// variable the target lists, else as it is, noted where the target
    /// may not know it. Its end.
    fn writeWord(wr: Writing, w: *std.Io.Writer, text: []const u8, i: usize) Allocator.Error!usize {
        const j = wordEnd(text, i);
        std.debug.assert(j > i);
        const name = text[i..j];
        if (nextIsCall(text, j)) {
            if (schema.isFunction(name)) {
                if (spellingOf(wr.g.functions, name)) |s| {
                    w.writeAll(s) catch return error.OutOfMemory;
                    return j;
                }
                try wr.problems.append(wr.arena, .{ .kind = .function, .text = name });
            } else if (probeForm(wr.g, name)) |head| {
                w.writeAll(head) catch return error.OutOfMemory;
                return j;
            } else if (wr.foreign) {
                const key = try lowered(wr.arena, name);
                const defined = if (wr.user_funcs) |uf| uf.contains(key) else false;
                if (!defined or !wr.g.canWrite(.func))
                    try wr.problems.append(wr.arena, .{ .kind = .function, .text = name });
            }
        } else if (schema.isVariable(name)) {
            if (spellingOf(wr.g.variables, name)) |s| {
                w.writeAll(s) catch return error.OutOfMemory;
                return j;
            }
            try wr.problems.append(wr.arena, .{ .kind = .variable, .text = name });
        }
        w.writeAll(name) catch return error.OutOfMemory;
        return j;
    }

    /// The operator `op` before `rest`, as the target spells it, or as it
    /// is and noted where the target has none.
    fn writeOperator(
        wr: Writing,
        aw: *std.Io.Writer.Allocating,
        op: schema.Op,
        rest: []const u8,
    ) Allocator.Error!void {
        if (spellingOf(wr.g.operators, @tagName(op))) |s| return writeOp(aw, s, rest);
        if (wr.foreign and !expr_adapt.hasOperator(wr.g, op))
            try wr.problems.append(wr.arena, .{ .kind = .operator, .text = @tagName(op) });
        aw.writer.writeAll(tree.spelling(op)) catch return error.OutOfMemory;
    }
};

/// How the dialect calls the part of a signal `name` is (`vdb`), where its
/// `signals` say it as a call.
fn probeForm(g: *const Grammar, name: []const u8) ?[]const u8 {
    if (name.len < 2 or !tree.isProbe(name)) return null;
    for (g.signals) |sf| if (std.ascii.eqlIgnoreCase(sf.form, name)) {
        const t = sf.template;
        return if (std.mem.endsWith(u8, t, "(%)")) t[0 .. t.len - 3] else null;
    };
    return null;
}

/// Does canonical `text` read the circuit: a probe, or the time?
pub fn readsCircuit(text: []const u8) bool {
    var i: usize = 0;
    while (i < text.len) {
        if (!isWordChar(text[i])) {
            i += 1;
            continue;
        }
        const j = @max(wordEnd(text, i), i + 1);
        if (std.mem.eql(u8, text[i..j], "time")) return true;
        if (j < text.len and text[j] == '(' and tree.isProbe(text[i..j])) return true;
        i = j;
    }
    return false;
}

/// What the names in the parentheses of a call to `word` are: the nodes of
/// a voltage probe (`v(a,b)`, `vdb(out)`, the forms a `signals` section
/// spells), the device of a current probe (`i(v1)`, `idb(v1)`) or of a
/// terminal current (`id(m1)`, `ig(m1)`), parameters in any other (#72).
pub fn argSpace(word: []const u8) schema.Space {
    if (!tree.isProbe(word)) return .param;
    return if (std.ascii.toLower(word[0]) == 'v') .node else .instance;
}

/// Dialect spelling to canonical spelling.
pub fn read(
    arena: Allocator,
    g: *const Grammar,
    text: []const u8,
    names: Resolver,
    problems: *std.ArrayList(Problem),
) Allocator.Error![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    const src = std.mem.trim(u8, text, " \t");
    var i: usize = 0;
    // What a name is here: a parameter, or what `v(` or `i(` names.
    var space: schema.Space = .param;
    while (i < src.len) {
        const c = src[i];
        const prev_word = i > 0 and isWordChar(src[i - 1]);
        if (c == ')') space = .param;
        // `v(X1:n)`, `v('a[0]')`: all up to the comma is one name.
        if (space != .param and i > 0 and (src[i - 1] == '(' or src[i - 1] == ',')) {
            if (std.mem.indexOfAnyPos(u8, src, i, "(),")) |end| if (src[end] != '(' and end > i) {
                const said = std.mem.trim(u8, src[i..end], " ");
                const marks = g.lex.escape.len > 0;
                const raw = if (marks) try lexer.unescaped(arena, &g.lex, said) else said;
                const path = try grammar.paths.canon(arena, g, raw, space == .instance);
                try out.appendSlice(arena, try names.resolve(arena, path, space));
                i = end;
                continue;
            };
        }
        if (c == '"' or c == '\'') {
            const end = std.mem.indexOfScalarPos(u8, src, i + 1, c) orelse (src.len - 1);
            try out.appendSlice(arena, src[i .. end + 1]);
            i = end + 1;
            continue;
        }
        if (startsNumber(src, i) and !prev_word) {
            i = try readNumber(arena, g, src, i, &out);
            continue;
        }
        if ((std.ascii.isAlphabetic(c) or c == '_' or c == '$') and !prev_word) {
            const word = try readWord(arena, g, names, src, i, &space);
            if (word.mark) try out.append(arena, param_mark);
            try out.appendSlice(arena, word.name);
            i = word.end;
            continue;
        }
        // Operators that differ between dialects; the longest spelling wins.
        if (longestOp(g, src[i..])) |b| {
            try out.appendSlice(arena, tree.spelling(b.op));
            i += b.len;
            continue;
        }
        // An operator this dialect does not list (its spellings were taken
        // above): copied, and noted.
        const op = operatorAt(src[i..]);
        const text_op = if (op) |o| tree.spelling(o) else src[i .. i + 1];
        const known = c != '^' and (op == null or expr_adapt.hasOperator(g, op.?) or
            op.? == .ternary);
        if (!known) try problems.append(arena, .{ .kind = .operator, .text = text_op });
        if (op != null) {
            try out.appendSlice(arena, text_op);
            i += text_op.len;
            continue;
        }
        // Braces in an expression group as parentheses do (`if(v(a)>{vth},1,0)`).
        try out.append(arena, switch (c) {
            '{' => '(',
            '}' => ')',
            else => c,
        });
        i += 1;
    }
    std.debug.assert(i == src.len);
    return regroup(arena, out.items, g.binds(), &schema.canonical);
}

/// Can the dialect say a choice inside an expression, `c ? a : b` or
/// `if(c, a, b)`?
pub fn hasChoice(g: *const Grammar) bool {
    return spellingOf(g.operators, "ternary") != null or spellingOf(g.functions, "if") != null;
}

/// Canonical spelling to dialect spelling. `foreign` is false when the
/// expression came from this same dialect; names its tables do not list
/// are then written back as they were read.
///
/// Words only: what an expression of another dialect computes, and how its
/// operators bind, is settled before, by `Adapt`; `text` binds as `g` says.
/// `flat`: the netlist's names with a dot in them that are no path.
pub fn write(
    arena: Allocator,
    g: *const Grammar,
    text: []const u8,
    user_funcs: ?*const ir.Funcs,
    foreign: bool,
    problems: *std.ArrayList(Problem),
    flat: ?*const ir.CaselessSet,
) Allocator.Error![]const u8 {
    const wr: Writing = .{
        .flat = flat,
        .arena = arena,
        .g = g,
        .user_funcs = user_funcs,
        .foreign = foreign,
        .problems = problems,
    };
    var aw: std.Io.Writer.Allocating = .init(arena);
    const w = &aw.writer;
    var i: usize = 0;
    while (i < text.len) {
        const c = text[i];
        const prev_word = i > 0 and isWordChar(text[i - 1]);
        if (c == '"' or c == '\'') {
            const end = std.mem.indexOfScalarPos(u8, text, i + 1, c) orelse (text.len - 1);
            w.writeAll(text[i .. end + 1]) catch return error.OutOfMemory;
            i = end + 1;
            continue;
        }
        if (startsNumber(text, i) and !prev_word) {
            i = try writeNumber(g, w, text, i);
            continue;
        }
        if (c == param_mark and i + 1 < text.len) {
            i = try wr.writeMarked(w, text, i);
            continue;
        }
        if ((std.ascii.isAlphabetic(c) or c == '_' or c == '$') and !prev_word) {
            const word = text[i..wordEnd(text, i)];
            i = try wr.writeWord(w, text, i);
            const space = argSpace(word);
            if (space != .param and i < text.len and text[i] == '(')
                i = try wr.writeProbe(w, text, i, space == .instance) orelse i;
            continue;
        }
        // A `%` glued to a number is the number's suffix (`30%`), not a modulo.
        if (operatorAt(text[i..])) |op| if (op != .mod or !prev_word) {
            i += tree.spelling(op).len;
            try wr.writeOperator(&aw, op, text[i..]);
            continue;
        };
        i += 1;
        if (c == ':') {
            try writeOp(&aw, spellingOf(g.operators, "else") orelse ":", text[i..]);
            continue;
        }
        w.writeByte(c) catch return error.OutOfMemory;
    }
    std.debug.assert(i == text.len);
    return aw.written();
}

// ---- private ----

/// The canonical operator that `rest` starts with, the longest of them.
fn operatorAt(rest: []const u8) ?schema.Op {
    var best: ?schema.Op = null;
    var len: usize = 0;
    for (std.enums.values(schema.Op)) |op| {
        const s = tree.spelling(op);
        if (s.len <= len or !std.mem.startsWith(u8, rest, s)) continue;
        best = op;
        len = s.len;
    }
    return best;
}

/// A numeric literal starts at `i`: a digit, or a point before one.
fn startsNumber(text: []const u8, i: usize) bool {
    const c = text[i];
    const digit_next = i + 1 < text.len and std.ascii.isDigit(text[i + 1]);
    return std.ascii.isDigit(c) or (c == '.' and digit_next);
}

/// The numeric literal at `src[i..]` onto `out` in canonical spelling, or
/// as written where it is no number; its end.
fn readNumber(
    arena: Allocator,
    g: *const Grammar,
    src: []const u8,
    i: usize,
    out: *std.ArrayList(u8),
) Allocator.Error!usize {
    const cfg = &g.lex;
    const j = numberEnd(src, i);
    const word = if (cfg.case_sensitive) src[i..j] else try lowered(arena, src[i..j]);
    if (lexer.parseNumber(arena, cfg, word)) |n| {
        try out.appendSlice(arena, n.digits());
        if (n.exp10 != 0) try out.print(arena, "e{d}", .{n.exp10});
    } else try out.appendSlice(arena, src[i..j]);
    return j;
}

/// The name at `src[i..]` in canonical spelling, and whether it takes the
/// parameter mark; a call sets what the names in its parentheses are.
fn readWord(
    arena: Allocator,
    g: *const Grammar,
    names: Resolver,
    src: []const u8,
    i: usize,
    space: *schema.Space,
) Allocator.Error!ReadWord {
    const cfg = &g.lex;
    const j = wordEnd(src, i);
    std.debug.assert(j > i);
    const word = src[i..j];
    const folded = if (cfg.case_sensitive) word else try lowered(arena, word);
    const is_call = nextIsCall(src, j);
    const known = if (is_call)
        canonOf(g.functions, folded)
    else
        canonOf(g.variables, folded);
    // `@m1[gm]`: the device whose quantity is read.
    const at_device = i > 0 and src[i - 1] == '@';
    const name = known orelse try names.resolve(arena, word, if (is_call)
        null
    else if (at_device) .instance else space.*);
    // A parameter that a variable's canonical name would take for the variable.
    const mark = known == null and !is_call and space.* == .param and schema.isVariable(name);
    if (is_call) space.* = argSpace(word);
    return .{ .end = j, .name = name, .mark = mark };
}

/// The operator of the grammar that `rest` starts with, the longest
/// spelling where several do; null where a longer one that every dialect
/// spells alike stands there (`&&`, of which a `&` listed is no part).
fn longestOp(g: *const Grammar, rest: []const u8) ?OpMatch {
    var best: ?OpMatch = null;
    for (g.operators) |op| {
        const canon = std.meta.stringToEnum(schema.Op, op.canon) orelse continue;
        for (op.spellings) |spelled| {
            const s = std.mem.trim(u8, spelled, " ");
            if (std.mem.startsWith(u8, rest, s) and (best == null or s.len > best.?.len))
                best = .{ .op = canon, .len = s.len };
        }
    }
    const len = if (best) |b| b.len else return null;
    for ([_][]const u8{ "&&", "||", "<=", ">=", "==", canon_ne }) |s|
        if (len < s.len and std.mem.startsWith(u8, rest, s)) return null;
    return best;
}

/// The canonical number at `text[i..]` in the target's spelling: with a
/// scale suffix only where it is exact, since inside an expression the
/// digits stay as written, so it reads back the same. Its end.
fn writeNumber(
    g: *const Grammar,
    w: *std.Io.Writer,
    text: []const u8,
    i: usize,
) Allocator.Error!usize {
    const cfg = &g.lex;
    var j = i;
    while (j < text.len and (std.ascii.isDigit(text[j]) or text[j] == '.')) j += 1;
    std.debug.assert(j > i);
    if (j < text.len and text[j] == 'e') {
        var k = j + 1;
        if (k < text.len and text[k] == '-') k += 1;
        if (k < text.len and std.ascii.isDigit(text[k])) {
            while (k < text.len and std.ascii.isDigit(text[k])) k += 1;
            j = k;
        }
    }
    j = wordEnd(text, j);
    const exact = if (canonNumber(text[i..j])) |n| blk: {
        if (n.exp10 == 0) break :blk false;
        for (cfg.scales) |sc| {
            if (sc.exp10 != n.exp10) continue;
            w.writeAll(n.digits()) catch return error.OutOfMemory;
            w.writeAll(sc.suffix) catch return error.OutOfMemory;
            break :blk true;
        }
        break :blk false;
    } else false;
    if (!exact) w.writeAll(text[i..j]) catch return error.OutOfMemory;
    return j;
}

/// An operator's spelling. A blank at either end of it is one the target
/// needs there (Spectre's ` != `), written unless the text has one already.
fn writeOp(
    aw: *std.Io.Writer.Allocating,
    spelling: []const u8,
    rest: []const u8,
) Allocator.Error!void {
    const done = aw.written();
    const lead = spelling[0] == ' ' and done.len > 0 and done[done.len - 1] != ' ';
    const trail = spelling[spelling.len - 1] == ' ' and rest.len > 0 and rest[0] != ' ';
    const op = std.mem.trim(u8, spelling, " ");
    aw.writer.print("{s}{s}{s}", .{ if (lead)
        " "
    else
        "", op, if (trail) " " else "" }) catch return error.OutOfMemory;
}

fn canonNumber(text: []const u8) ?ir.Number {
    const e = std.mem.indexOfScalar(u8, text, 'e') orelse return .init(text, 0);
    const exp = std.fmt.parseInt(i32, text[e + 1 ..], 10) catch return null;
    return .init(text[0..e], exp);
}

test "argSpace: probes name nodes and devices, other calls parameters" {
    try std.testing.expectEqual(.node, argSpace("VDB"));
    try std.testing.expectEqual(.instance, argSpace("id"));
    try std.testing.expectEqual(.instance, argSpace("I"));
    try std.testing.expectEqual(.param, argSpace("max"));
    try std.testing.expectEqual(.param, argSpace("vt"));
}

test "expressions between two small tables" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var diag: grammar.Diag = .{};
    const spice = try grammar.compile(a,
        \\dialect a
        \\lexer
        \\  case insensitive
        \\  scale meg=6 k=3 m=-3 u=-6
        \\end
        \\functions
        \\  same sqrt exp abs
        \\  ln = log ln
        \\end
        \\operators
        \\  pow "**" "^"
        \\end
        \\variables
        \\  temper = temper
        \\end
    , "", &diag);
    const spectre = try grammar.compile(a,
        \\dialect b
        \\lexer
        \\  case sensitive
        \\  scale M=6 k=3 m=-3 u=-6
        \\end
        \\functions
        \\  same sqrt exp
        \\  ln = log
        \\end
        \\operators
        \\  pow "**"
        \\  xor "^"
        \\end
        \\variables
        \\  temper = temp
        \\end
    , "", &diag);
    var problems: std.ArrayList(Problem) = .empty;

    const canon = try read(a, &spice, "2M * LOG(x)^2 + Temper", .{}, &problems);
    try testing.expectEqualStrings("2e-3 * ln(x)**2 + temper", canon);
    try testing.expectEqualStrings(
        "2m * log(x)**2 + temp",
        try write(a, &spectre, canon, null, true, &problems, null),
    );
    try testing.expectEqual(0, problems.items.len);

    // `^` is exclusive-or in the second dialect, and the first has none.
    const x = try read(a, &spectre, "a ^ b", .{}, &problems);
    try testing.expectEqualStrings("a ^^ b", x);
    _ = try write(a, &spice, x, null, true, &problems, null);
    try testing.expectEqual(1, problems.items.len);
    try testing.expectEqualStrings("xor", problems.items[0].text);

    // A function the target does not list, and one nobody defines.
    problems.clearRetainingCapacity();
    _ = try write(a, &spectre, "abs(x) + mystery(y)", null, true, &problems, null);
    try testing.expectEqual(2, problems.items.len);
}

test {
    _ = expr_adapt;
    _ = poly;
    _ = expr_arith;
    _ = expr_eval;
    _ = expr_rename;
    _ = expr_scan;
}
