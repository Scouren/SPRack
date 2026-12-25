//! An expression as a tree: canonical text parsed by one table of operator
//! bindings and printed by another, so that text read where a minus binds
//! before a power means the same where it binds after.
//!
//! What a tree is made from is kept as it was written, blanks and the
//! author's own parentheses included: printing a tree by the bindings it was
//! parsed with gives the text back byte for byte, and printing it by others
//! adds parentheses where they are needed and nowhere else.
//!
//! The spelling is the canonical one (`schema.Op`): what a dialect spells
//! otherwise is respelled around this, by `expr.zig`. The tree knows no
//! dialect: how operators bind in one is its grammar's `precedence` section.

const std = @import("std");
const schema = @import("schema");
const Allocator = std.mem.Allocator;
const Op = schema.Op;
const Bindings = schema.Bindings;
const assert = std.debug.assert;
const testing = std.testing;

pub const Tag = enum {
    /// A number, a name, a string, `@m1[gm]`, or a whole probe `v(a,b)`,
    /// whose parentheses hold names and no expression.
    leaf,
    /// `( a )`: the author's own parentheses.
    group,
    /// `text( a, ... )`: the arguments are `arg` nodes, linked by `next`.
    call,
    /// One argument `a` of a call, the blanks around it kept.
    arg,
    /// `a text b`.
    infix,
    /// `text a`.
    prefix,
    /// `a ? b : c`, `text` the `?` and `text2` the `:`.
    choice,
};

pub const Node = struct {
    /// A leaf's text; a call's name up to its parenthesis; an operator with
    /// the blanks around it; the blanks after an opening parenthesis.
    text: []const u8,
    /// A choice's `:`; the blanks before a closing parenthesis.
    text2: []const u8 = "",
    a: u32 = none,
    b: u32 = none,
    c: u32 = none,
    next: u32 = none,
    tag: Tag,
    op: Op = .pow,
};

/// No node.
pub const none: u32 = std.math.maxInt(u32);

pub const Tree = struct {
    arena: Allocator,
    nodes: std.ArrayList(Node) = .empty,
    root: u32 = none,

    pub fn node(t: *const Tree, at: u32) *Node {
        assert(at < t.nodes.items.len);
        return &t.nodes.items[at];
    }

    pub fn add(t: *Tree, n: Node) Allocator.Error!u32 {
        const at: u32 = @intCast(t.nodes.items.len);
        try t.nodes.append(t.arena, n);
        return at;
    }

    /// Node `at` is the call or the operator `word` names (`pwr`, `**`).
    pub fn isWord(t: *const Tree, at: u32, word: []const u8) bool {
        const n = t.node(at);
        return switch (n.tag) {
            .call => schema.eq(std.mem.trimEnd(u8, n.text, " \t"), word),
            .infix, .prefix, .choice => schema.eq(spelling(n.op), word),
            else => false,
        };
    }

    /// Is the node a probe of this name, `i(v1)`?
    pub fn isProbe(t: *const Tree, at: u32, word: []const u8) bool {
        assert(word.len > 0);
        const n = t.node(at);
        return n.tag == .leaf and n.text.len > word.len and n.text[word.len] == '(' and
            schema.eq(n.text[0..word.len], word);
    }
};

/// The parameters an expression names, in order: not a call, a variable of
/// the simulator (but one marked as a parameter), or what a probe holds.
pub const Names = struct {
    text: []const u8,
    at: usize = 0,

    /// `word`, and where it stands, its mark included.
    pub const Name = struct { word: []const u8, from: usize, to: usize };

    pub fn next(it: *Names) ?Name {
        const text = it.text;
        var i = it.at;
        assert(i <= text.len);
        while (i < text.len) {
            const c = text[i];
            const from = i;
            const marked = c == '`';
            const starts = marked or std.ascii.isAlphabetic(c) or c == '_' or c == '$';
            if (c == '"' or c == '\'') {
                i = (std.mem.indexOfScalarPos(u8, text, i + 1, c) orelse (text.len - 1)) + 1;
                continue;
            }
            if (!starts or (i > 0 and isWordChar(text[i - 1]))) {
                i += 1;
                continue;
            }
            const word_at = i + @intFromBool(marked);
            i = wordEnd(text, word_at);
            const word = text[word_at..i];
            const open = if (std.mem.indexOfNonePos(u8, text, i, " \t")) |o| o else text.len;
            const called = !marked and open < text.len and text[open] == '(';
            if (called and isProbe(word)) i = (matching(text, open) orelse (text.len - 1)) + 1;
            if (called or (!marked and schema.isVariable(word)) or word.len == 0) {
                i = @max(i, from + 1);
                continue;
            }
            it.at = i;
            return .{ .word = word, .from = from, .to = i };
        }
        it.at = i;
        return null;
    }
};

/// How deep an expression may nest: deeper is no expression here, and its
/// text is left as it is.
const max_depth = 128;

const spellings: std.enums.EnumArray(Op, []const u8) = .init(.{
    .pow = "**",
    .sign = "-",
    .not = "!",
    .mul = "*",
    .div = "/",
    .mod = "%",
    .idiv = "\\",
    .add = "+",
    .sub = "-",
    .lt = "<",
    .gt = ">",
    .le = "<=",
    .ge = ">=",
    .eq = "==",
    .ne = "!=",
    .band = "&",
    .xor = "^^",
    .bor = "|",
    .@"and" = "&&",
    .@"or" = "||",
    .ternary = "?",
});

/// The infix operators, those that another starts with after it.
const infix_ops = [_]Op{
    .pow, .xor, .@"and", .@"or", .le,  .ge,  .eq,   .ne,  .lt, .gt,
    .mul, .div, .mod,    .idiv,  .add, .sub, .band, .bor,
};

const Parser = struct {
    t: *Tree,
    text: []const u8,
    table: *const Bindings,
    at: usize = 0,

    /// An operand and the operators after it that bind at `min` or tighter.
    // Recursion: bounded by `max_depth`
    fn expression(p: *Parser, min: u8, depth: u8) Allocator.Error!?u32 {
        assert(depth <= max_depth);
        if (depth == max_depth) return null;
        var left = try p.operand(depth) orelse return null;
        // Each round takes an operator, until one binds looser than `min`.
        while (true) {
            const from = p.at;
            p.blanks();
            if (p.next('?')) {
                const b = p.table.get(.ternary);
                if (b.level < min) {
                    p.at = from;
                    return left;
                }
                left = try p.choice(left, from, depth) orelse return null;
                continue;
            }
            const op = p.infix() orelse {
                p.at = from;
                return left;
            };
            const b = p.table.get(op);
            if (b.level < min) {
                p.at = from;
                return left;
            }
            p.skip(spelling(op).len);
            const text = p.text[from..p.at];
            const right = try p.expression(b.level + @intFromBool(!b.right), depth + 1) orelse
                return null;
            left = try p.t.add(.{ .tag = .infix, .op = op, .text = text, .a = left, .b = right });
        }
    }

    /// `? b : c` after the condition `left`, the `?` not yet taken; its
    /// blanks start at `from`.
    // Recursion: bounded by `max_depth`
    fn choice(p: *Parser, left: u32, from: usize, depth: u8) Allocator.Error!?u32 {
        assert(p.next('?'));
        p.at += 1;
        p.blanks();
        const text = p.text[from..p.at];
        const b = try p.expression(0, depth + 1) orelse return null;
        const colon = p.at;
        p.blanks();
        if (!p.next(':')) return null;
        p.at += 1;
        p.blanks();
        const text2 = p.text[colon..p.at];
        const bind = p.table.get(.ternary);
        const c = try p.expression(bind.level + @intFromBool(!bind.right), depth + 1) orelse
            return null;
        return try p.t.add(.{
            .tag = .choice,
            .op = .ternary,
            .text = text,
            .text2 = text2,
            .a = left,
            .b = b,
            .c = c,
        });
    }

    // Recursion: bounded by `max_depth`
    fn operand(p: *Parser, depth: u8) Allocator.Error!?u32 {
        if (p.at == p.text.len) return null;
        const from = p.at;
        switch (p.text[p.at]) {
            '-', '+', '!' => |c| {
                const op: Op = if (c == '!') .not else .sign;
                p.at += 1;
                p.blanks();
                const text = p.text[from..p.at];
                const a = try p.expression(p.table.get(op).level, depth + 1) orelse return null;
                return try p.t.add(.{ .tag = .prefix, .op = op, .text = text, .a = a });
            },
            '(' => {
                p.at += 1;
                p.blanks();
                const pre = p.text[from + 1 .. p.at];
                const a = try p.expression(0, depth + 1) orelse return null;
                const end = p.at;
                p.blanks();
                if (!p.next(')')) return null;
                p.at += 1;
                return try p.t.add(.{
                    .tag = .group,
                    .text = pre,
                    .text2 = p.text[end .. p.at - 1],
                    .a = a,
                });
            },
            '"', '\'' => |c| {
                const end = std.mem.indexOfScalarPos(u8, p.text, p.at + 1, c) orelse return null;
                p.at = end + 1;
            },
            // `@m1[gm]`: a device's own quantity.
            '@' => {
                const end = std.mem.indexOfScalarPos(u8, p.text, p.at, ']') orelse return null;
                p.at = end + 1;
            },
            '0'...'9', '.' => p.number(),
            else => return p.word(depth),
        }
        assert(p.at > from);
        return try p.t.add(.{ .tag = .leaf, .text = p.text[from..p.at] });
    }

    /// A name, or a call of it.
    // Recursion: bounded by `max_depth`
    fn word(p: *Parser, depth: u8) Allocator.Error!?u32 {
        const from = p.at;
        assert(from < p.text.len);
        // The mark of a parameter named as a variable is (`expr.param_mark`).
        const end = wordEnd(p.text, from + @intFromBool(p.text[from] == '`'));
        if (end == from) return null;
        const name = p.text[from..end];
        p.at = end;
        p.blanks();
        if (!p.next('(')) {
            p.at = end;
            return try p.t.add(.{ .tag = .leaf, .text = name });
        }
        if (isProbe(name)) {
            const close = matching(p.text, p.at) orelse return null;
            p.at = close + 1;
            return try p.t.add(.{ .tag = .leaf, .text = p.text[from..p.at] });
        }
        const text = p.text[from..p.at];
        p.at += 1;
        const at = try p.t.add(.{ .tag = .call, .text = text });
        const first = p.at;
        p.blanks();
        if (p.next(')')) {
            p.t.node(at).text2 = p.text[first..p.at];
            p.at += 1;
            return at;
        }
        p.at = first;
        // Taken after the arguments are read, which moves the nodes.
        const args = try p.arguments(depth) orelse return null;
        p.t.node(at).a = args;
        return at;
    }

    /// The arguments of a call and its closing parenthesis; the first.
    // Recursion: bounded by `max_depth`
    fn arguments(p: *Parser, depth: u8) Allocator.Error!?u32 {
        assert(p.at > 0);
        var first: u32 = none;
        var last: u32 = none;
        // Each round takes an argument, until one a comma does not end.
        while (true) {
            const from = p.at;
            p.blanks();
            const pre = p.text[from..p.at];
            const a = try p.expression(0, depth + 1) orelse return null;
            const end = p.at;
            p.blanks();
            const at = try p.t.add(.{
                .tag = .arg,
                .text = pre,
                .text2 = p.text[end..p.at],
                .a = a,
            });
            if (last == none) first = at else p.t.node(last).next = at;
            last = at;
            // The blanks after a comma are the next argument's.
            const more = p.next(',');
            if (!more and !p.next(')')) return null;
            p.at = p.at + 1;
            if (!more) return first;
        }
    }

    fn number(p: *Parser) void {
        const t = p.text;
        var i = p.at;
        while (i < t.len and (std.ascii.isDigit(t[i]) or t[i] == '.')) i += 1;
        if (i < t.len and (t[i] == 'e' or t[i] == 'E')) {
            var k = i + 1;
            if (k < t.len and (t[k] == '+' or t[k] == '-')) k += 1;
            if (k < t.len and std.ascii.isDigit(t[k])) i = k;
        }
        while (i < t.len and (std.ascii.isAlphanumeric(t[i]) or t[i] == '_')) i += 1;
        p.at = i;
    }

    fn infix(p: *const Parser) ?Op {
        for (infix_ops) |op| {
            if (std.mem.startsWith(u8, p.text[p.at..], spelling(op))) return op;
        }
        return null;
    }

    fn blanks(p: *Parser) void {
        var i = p.at;
        while (i < p.text.len and (p.text[i] == ' ' or p.text[i] == '\t')) i += 1;
        p.at = i;
    }

    /// Past `n` characters and the blanks after them.
    fn skip(p: *Parser, n: usize) void {
        p.at += n;
        p.blanks();
    }

    fn next(p: *const Parser, c: u8) bool {
        return p.at < p.text.len and p.text[p.at] == c;
    }
};

const Printer = struct {
    t: *const Tree,
    arena: Allocator,
    table: *const Bindings,
    out: std.ArrayList(u8) = .empty,

    /// The operators a node stands between, which would take part of it for
    /// themselves if they bind tighter than its own.
    const Between = struct { left: ?Op = null, right: ?Op = null };

    // Recursion: bounded by `max_depth`, and by the bodies a grammar puts in place
    fn emit(p: *Printer, at: u32, in: Between) Allocator.Error!void {
        assert(at != none);
        const n = p.t.node(at);
        switch (n.tag) {
            .leaf => return p.text(n.text),
            .group => {
                try p.text("(");
                try p.text(n.text);
                try p.emit(n.a, .{});
                try p.text(n.text2);
                return p.text(")");
            },
            .call => {
                try p.text(n.text);
                try p.text("(");
                var arg = n.a;
                while (arg != none) : (arg = p.t.node(arg).next) {
                    if (arg != n.a) try p.text(",");
                    const x = p.t.node(arg);
                    try p.text(x.text);
                    try p.emit(x.a, .{});
                    try p.text(x.text2);
                }
                if (n.a == none) try p.text(n.text2);
                return p.text(")");
            },
            .arg => return p.emit(n.a, in),
            .infix, .prefix, .choice => {},
        }
        const wrap = p.taken(n, in);
        const l: ?Op = if (wrap) null else in.left;
        const r: ?Op = if (wrap) null else in.right;
        if (wrap) try p.text("(");
        if (n.tag != .prefix) try p.emit(n.a, .{ .left = l, .right = n.op });
        try p.text(n.text);
        switch (n.tag) {
            .prefix => try p.emit(n.a, .{ .left = n.op, .right = r }),
            .infix => try p.emit(n.b, .{ .left = n.op, .right = r }),
            .choice => {
                try p.emit(n.b, .{});
                try p.text(n.text2);
                try p.emit(n.c, .{ .left = n.op, .right = r });
            },
            else => unreachable,
        }
        if (wrap) try p.text(")");
    }

    /// Would an operator beside node `n` take part of it?
    fn taken(p: *const Printer, n: *const Node, in: Between) bool {
        const own = p.table.get(n.op);
        if (in.right) |op| {
            const b = p.table.get(op);
            if (b.level > own.level) return true;
            // A prefix has its operand after it: an equal level reads on.
            if (n.tag != .prefix and b.level == own.level and (own.right or own.alone)) return true;
        }
        const op = in.left orelse return false;
        // A sign may follow any operator, but where a dialect reads that
        // its own way.
        if (n.tag == .prefix) return own.alone and p.t.node(n.a).tag == .infix;
        const b = p.table.get(op);
        return b.level > own.level or (b.level == own.level and (!own.right or own.alone));
    }

    fn text(p: *Printer, s: []const u8) Allocator.Error!void {
        try p.out.appendSlice(p.arena, s);
    }
};

/// `text` as a tree by the bindings of `table`; null where it is no
/// expression this knows (a vector, a word after a word), which a caller
/// leaves as written. The tree points into `text`.
pub fn parse(arena: Allocator, text: []const u8, table: *const Bindings) Allocator.Error!?Tree {
    var t: Tree = .{ .arena = arena };
    t.root = try parseInto(&t, text, table) orelse return null;
    return t;
}

/// As `parse`, the nodes added to `t`; the root of what was read.
pub fn parseInto(t: *Tree, text: []const u8, table: *const Bindings) Allocator.Error!?u32 {
    var p: Parser = .{ .t = t, .text = text, .table = table };
    const root = try p.expression(0, 0) orelse return null;
    return if (p.at == text.len) root else null;
}

/// The tree under `root` as text that `table`'s bindings read as that tree.
pub fn print(
    arena: Allocator,
    t: *const Tree,
    root: u32,
    table: *const Bindings,
) Allocator.Error![]const u8 {
    var p: Printer = .{ .t = t, .arena = arena, .table = table };
    try p.emit(root, .{});
    return p.out.items;
}

/// The two trees say the same, whatever their blanks, the parentheses that
/// change nothing, and which of its two forms a choice has.
// Recursion: bounded by `max_depth`, which the parser caps
pub fn same(a: *const Tree, at: u32, b: *const Tree, bt: u32) bool {
    if (at == none or bt == none) return at == bt;
    assert(at < a.nodes.items.len);
    assert(bt < b.nodes.items.len);
    const x = a.node(bare(a, at));
    const y = b.node(bare(b, bt));
    if (picks(a, x)) |p| {
        const q = picks(b, y) orelse return false;
        for (p, q) |i, j| if (!same(a, i, b, j)) return false;
        return true;
    }
    if (x.tag != y.tag) return false;
    switch (x.tag) {
        .leaf, .call => if (!squashedEql(x.text, y.text)) return false,
        .infix, .prefix => if (x.op != y.op) return false,
        .choice, .arg => {},
        .group => unreachable,
    }
    return same(a, x.a, b, y.a) and same(a, x.b, b, y.b) and same(a, x.c, b, y.c) and
        same(a, x.next, b, y.next);
}

/// Two canonical expressions say the same: `same` of their trees. False
/// where either is no expression, or there is no memory to tell.
pub fn sameText(gpa: Allocator, a: []const u8, b: []const u8) bool {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const x = (parse(arena.allocator(), a, &schema.canonical) catch return false) orelse
        return false;
    const y = (parse(arena.allocator(), b, &schema.canonical) catch return false) orelse
        return false;
    return same(&x, x.root, &y, y.root);
}

/// An operator in canonical text.
pub fn spelling(op: Op) []const u8 {
    return spellings.get(op);
}

/// `name(` reads the circuit: a voltage or a current, whose arguments are
/// names of nodes and devices.
pub fn isProbe(name: []const u8) bool {
    if (name.len == 0 or name.len > 3) return false;
    var buf: [3]u8 = undefined;
    const w = std.ascii.lowerString(&buf, name);
    for ([_][]const u8{
        "v", "vdb", "vm", "vp", "vr", "vi", "i", "idb", "im", "ip", "ir", "ii",
    }) |f| if (schema.eq(w, f)) return true;
    // A terminal current: `i` and the terminal's letter or number.
    return w.len == 2 and w[0] == 'i' and std.mem.indexOfScalar(u8, "dgsbec1234", w[1]) != null;
}

// ---- private ----

/// The condition and the two values of a choice, in either form it has:
/// `c ? a : b` or `if(c, a, b)`.
fn picks(t: *const Tree, n: *const Node) ?[3]u32 {
    if (n.tag == .choice) return .{ n.a, n.b, n.c };
    if (n.tag != .call or !schema.eq(std.mem.trimEnd(u8, n.text, " \t"), "if")) return null;
    var out: [3]u32 = undefined;
    var arg = n.a;
    for (&out) |*o| {
        if (arg == none) return null;
        o.* = t.node(arg).a;
        arg = t.node(arg).next;
    }
    return if (arg == none) out else null;
}

/// Node `at` without the parentheses around it.
fn bare(t: *const Tree, at: u32) u32 {
    var k = at;
    while (t.node(k).tag == .group) k = t.node(k).a;
    return k;
}

fn squashedEql(a: []const u8, b: []const u8) bool {
    var i: usize = 0;
    var j: usize = 0;
    // Until either text has no character left.
    while (true) {
        while (i < a.len and (a[i] == ' ' or a[i] == '\t')) i += 1;
        while (j < b.len and (b[j] == ' ' or b[j] == '\t')) j += 1;
        if (i == a.len or j == b.len) return i == a.len and j == b.len;
        if (a[i] != b[j]) return false;
        i += 1;
        j += 1;
    }
}

/// The end of a name from `from` on. A `!` may be part of one, but not the
/// one of `!=`.
fn wordEnd(text: []const u8, from: usize) usize {
    var i = from;
    while (i < text.len and isWordChar(text[i]) and !std.mem.startsWith(u8, text[i..], "!="))
        i += 1;
    return i;
}

fn isWordChar(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_' or c == '.' or c == '$' or c == '#' or c == '!';
}

/// The `)` that closes the `(` at `open`.
fn matching(text: []const u8, open: usize) ?usize {
    var depth: usize = 0;
    for (text[open..], open..) |c, i| switch (c) {
        '(' => depth += 1,
        ')' => {
            depth -= 1;
            if (depth == 0) return i;
        },
        else => {},
    };
    return null;
}

/// `text` read by `from` and written by `to`, in a test.
fn moved(
    arena: Allocator,
    text: []const u8,
    from: *const Bindings,
    to: *const Bindings,
) ![]const u8 {
    const t = (try parse(arena, text, from)) orelse return error.TestUnexpectedResult;
    return print(arena, &t, t.root, to);
}

test "a tree printed by its own bindings is its text" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_][]const u8{
        "a",                "-2**2",       "1+-x **2",
        "2**3**2",          "a? b :c?d:e", "max( a ,b*(c + d) )*1.5e-12",
        "v(x1.n, 0)*i(v1)", "@m1[gm]*2",   "!(a > 2) && b != 3 || c<=1",
        "f()",              "a!=b",        "'x y' == \"z\"",
        "`time + time",     "a\\b%c",      "a&b|c^^d",
        "2 - -3",           "--x",         "(a ? b : c)*2",
        "1e-3*2.5e+6",      "-(a+b)**-c",  "f( )",
    }) |s| try testing.expectEqualStrings(s, try moved(a, s, &schema.canonical, &schema.canonical));
    // More nodes than the first room for them, inside a call.
    const long = "max(a+b*(c-d)/e, f(g, h(i, j+k), l)-m**n)*(o ? p : q)";
    try testing.expectEqualStrings(long, try moved(a, long, &schema.canonical, &schema.canonical));
    for ([_][]const u8{ "", "[1, 2]", "a b", "(a", "a+", "f(a,)", "a ? b", "5 %" }) |s|
        try testing.expect(try parse(a, s, &schema.canonical) == null);
}

test "parentheses where the other bindings would read another tree, and nowhere else" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // A power from the left; a minus before a power; one level for the
    // logical operators; a modulo looser than a product.
    var left = schema.canonical;
    left.set(.pow, .{ .level = left.get(.pow).level });
    var minus = schema.canonical;
    minus.set(.sign, .{ .level = left.get(.pow).level + 1 });
    minus.set(.not, .{ .level = left.get(.pow).level + 1 });
    var flat = schema.canonical;
    flat.set(.@"and", flat.get(.@"or"));
    const c = &schema.canonical;
    const cases = [_]struct { []const u8, *const Bindings, *const Bindings, []const u8 }{
        .{ "2**3**2", &left, c, "(2**3)**2" },
        .{ "2**3**2", c, &left, "2**(3**2)" },
        .{ "-2**2", &minus, c, "(-2)**2" },
        .{ "-2**2", c, &minus, "-(2**2)" },
        .{ "1 + -x**2*3", c, &minus, "1 + -(x**2)*3" },
        .{ "!a**2", &minus, c, "(!a)**2" },
        .{ "2**-1", c, &minus, "2**-1" },
        .{ "a || b && c", c, &flat, "a || (b && c)" },
        .{ "a || b && c", &flat, c, "(a || b) && c" },
        .{ "a && b || c", c, &flat, "a && b || c" },
        .{ "max(-x**2,1)", c, &minus, "max(-(x**2),1)" },
        .{ "a-b-c+d*e/f", c, &minus, "a-b-c+d*e/f" },
    };
    for (cases) |k| try testing.expectEqualStrings(k[3], try moved(a, k[0], k[1], k[2]));
    try testing.expect(sameText(testing.allocator, "(a*b) + c", "a*b+(c)"));
    try testing.expect(sameText(testing.allocator, "if(a>1, (b), 2)", "a > 1 ? b : 2"));
    try testing.expect(!sameText(testing.allocator, "if(a,b)", "a ? b : 2"));
    try testing.expect(!sameText(testing.allocator, "a*(b+c)", "a*b+c"));
    try testing.expect(!sameText(testing.allocator, "a b", "a b"));
}

test "a tree that is built gets the parentheses its operators need" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // `x*y` with a sum for x and a choice for y.
    var t = (try parse(a, "x*y", &schema.canonical)).?;
    const sum = (try parseInto(&t, "a+b", &schema.canonical)).?;
    const pick = (try parseInto(&t, "c ? 1 : 2", &schema.canonical)).?;
    t.node(t.root).a = sum;
    t.node(t.root).b = pick;
    try testing.expectEqualStrings(
        "(a+b)*(c ? 1 : 2)",
        try print(a, &t, t.root, &schema.canonical),
    );
}

test "the parameters an expression names" {
    var it: Names = .{ .text = "a*max(b1, v(n)+1e-3) + `time - time*'q' + i(v1) != $c" };
    for ([_][]const u8{ "a", "b1", "time", "$c" }) |w|
        try testing.expectEqualStrings(w, it.next().?.word);
    try testing.expectEqual(null, it.next());
}

test "a text of any bytes parses to a tree or to none" {
    try testing.fuzz({}, struct {
        fn one(_: void, smith: *testing.Smith) !void {
            var buf: [256]u8 = undefined;
            const text = buf[0..smith.slice(&buf)];
            var arena: std.heap.ArenaAllocator = .init(testing.allocator);
            defer arena.deinit();
            var it: Names = .{ .text = text };
            while (it.next()) |n| try testing.expect(n.to > n.from);
            const t = (try parse(arena.allocator(), text, &schema.canonical)) orelse return;
            const back = try print(arena.allocator(), &t, t.root, &schema.canonical);
            try testing.expectEqualStrings(text, back);
        }
    }.one, .{});
}
