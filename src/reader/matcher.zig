//! Matcher: one token line against one pattern of a grammar, with real
//! backtracking, and what the match captured folded into a statement.
//! The values a token is read as are `values.zig`; captures that take
//! several tokens (lists, bags, the rest of a line) are `capture.zig`.

const std = @import("std");
const grammar = @import("grammar");
const schema = @import("schema");
const ir = @import("ir");
const lexer = @import("lexer");
const dialects = @import("dialects");
const values = @import("values.zig");
const capture = @import("capture.zig");
const bag = @import("bag.zig");
const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const Grammar = grammar.Grammar;
const Node = grammar.Node;
const Kind = schema.Kind;
const Tok = lexer.Tok;
const Value = ir.Value;

pub const Capture = struct { slot: u8, key: []const u8 = "", val: Value };

pub const Cont = struct { items: []const Node, next: ?*const Cont };

pub const Declared = std.StringHashMapUnmanaged(void);

pub const Matcher = struct {
    g: *const Grammar,
    arena: Allocator,
    win: *lexer.Window,
    lines: *lexer.Lines,
    declared: *const Declared,
    /// The parameters the netlist defines, by lower-cased name.
    params: ?*const std.StringHashMapUnmanaged([]const u8) = null,
    kind: Kind = .@"opaque",
    /// The capture in progress is followed by a literal `=`, so a word in
    /// front of `=` is a value here and not the key of a parameter.
    allow_key: bool = false,
    /// Token index where the innermost `~"("` of the pattern was passed.
    paren_open: usize = 0,
    log: std.ArrayList(Capture) = .empty,
    /// What the option statements built so far in this pass said, slot by
    /// slot, copied to outlive them: a later one may say it again under
    /// another heading (`reltol=reltol+`).
    said: std.ArrayList(Capture) = .empty,
    keep: ir.Keep,
    /// Index of the `nl` token that ended the last successful match.
    end: usize = 0,
    /// Stack address where the match began: see `max_stack`.
    stack_top: usize = 0,

    /// Stack a match may use. `m` recurses once per item with more than one
    /// way to go on and per pass of a repeated group that has one, so a
    /// statement of thousands of them would overflow the stack; past this
    /// much it simply does not match.
    // ponytail: a byte budget, not a depth, since Debug frames are several
    // times larger; an explicit backtracking stack if a real deck needs more.
    const max_stack = 1 << 20;

    pub fn run(self: *Matcher, kind: Kind, pat: []const Node, ti: usize) Allocator.Error!bool {
        // A pattern whose first item cannot take this token fails at once,
        // as `m` would find (most rules start with a keyword or a letter).
        if (pat.len > 0) {
            const n = &pat[0];
            const t = self.toks()[ti];
            switch (n.tag) {
                .lit => if (!litMatches(n, t)) return false,
                .cap => if (n.prefix.len > 0 and !n.star and !n.plus and
                    n.count == grammar.no_slot and n.slot != grammar.wild_slot)
                {
                    const ty = schema.info(kind).slots[n.slot].ty;
                    if (ty != .value and ty != .signal and !std.mem.startsWith(
                        u8,
                        t.text,
                        n.prefix,
                    )) return false;
                },
                else => {},
            }
        }
        assert(ti < self.toks().len);
        self.kind = kind;
        self.log.clearRetainingCapacity();
        self.stack_top = @frameAddress();
        return self.m(pat, ti, null);
    }

    /// The tokens lexed so far. Only the `.nl` node reads past the line it
    /// is on, and it asks the window for the next one first.
    pub fn toks(self: *const Matcher) []const Tok {
        return self.win.toks.items;
    }

    pub const own = values.own;
    pub const spelled = values.spelled;
    pub const number = values.number;
    pub const toValue = values.toValue;

    pub const signalAt = values.signalAt;
    pub const quotedExpr = values.quotedExpr;
    pub const anyValue = values.anyValue;
    pub const vector = values.vector;
    pub const pairs = values.pairs;
    pub const parenRun = capture.parenRun;
    pub const joinRaw = capture.joinRaw;
    pub const joinTokens = capture.joinTokens;
    pub const capOne = capture.capOne;
    pub const bagEntry = bag.bagEntry;

    pub fn slot(self: *const Matcher, idx: u8) schema.Slot {
        return schema.info(self.kind).slots[idx];
    }

    inline fn litMatches(node: *const Node, t: Tok) bool {
        return switch (t.tag) {
            .word => schema.eq(t.text, node.text),
            .lparen => schema.eq(node.text, "("),
            .rparen => schema.eq(node.text, ")"),
            .eq => schema.eq(node.text, "="),
            else => false,
        };
    }

    /// Does an optional group right after this point start with a literal
    /// equal to this token? Then a capture must leave the token alone: in
    /// `.subckt name ports* ["params:"] ...` the word `params:` is not a port.
    /// A mandatory literal is no reason to refuse (`ac ac start=1` is an
    /// analysis named ac).
    pub fn followLit(items: []const Node, t: Tok) bool {
        for (items) |*n| {
            switch (n.tag) {
                .glue, .drop => continue,
                .opt => if (startsWithLit(n.kids, t)) return true,
                .rep => if (startsWithLit(n.kids, t)) return true else if (n.plus) return false,
                .alt => {
                    for (n.kids) |*alt| if (startsWithLit(alt.kids, t)) return true;
                    return false;
                },
                else => return false,
            }
        }
        return false;
    }

    pub fn beforeEq(items: []const Node) bool {
        for (items) |*n| {
            switch (n.tag) {
                .glue => if (schema.eq(n.text, "=")) return true else continue,
                .drop => continue,
                .lit => return schema.eq(n.text, "="),
                else => return false,
            }
        }
        return false;
    }

    // Recursion: bounded by the nesting of a pattern (the grammar parser's max_depth)
    fn startsWithLit(items: []const Node, t: Tok) bool {
        for (items) |*n| {
            switch (n.tag) {
                .lit, .taglit => return litMatches(n, t),
                .glue, .drop => continue,
                .opt => if (startsWithLit(n.kids, t)) return true,
                .rep => if (startsWithLit(n.kids, t)) return true else if (n.plus) return false,
                .alt => {
                    for (n.kids) |*alt| if (startsWithLit(alt.kids, t)) return true;
                    return false;
                },
                else => return false,
            }
        }
        return false;
    }

    /// Match `items` and then what `k` goes on with, from token `ti` to the
    /// `nl` that ends the statement. True leaves the captures in `log` and
    /// that `nl` in `end`; false leaves `log` as it was.
    // Recursion: bounded by max_stack, the stack a match may use (checked first)
    pub fn m(
        self: *Matcher,
        items_in: []const Node,
        ti_in: usize,
        k_in: ?*const Cont,
    ) Allocator.Error!bool {
        if (self.stack_top -% @frameAddress() > max_stack) return false;
        // Entered only through `run`, which marks where the match began.
        assert(self.stack_top != 0);
        var items = items_in;
        var ti = ti_in;
        var k = k_in;
        // What has one way to go on goes on here and not in a call: a table
        // of sixty pairs is sixty times two brackets and a comma.
        while (true) {
            if (items.len == 0) {
                if (k) |c| {
                    items = c.items;
                    k = c.next;
                    continue;
                }
                if (self.toks()[ti].tag != .nl) return false;
                self.end = ti;
                return true;
            }
            const node = &items[0];
            const rest = items[1..];
            const t = self.toks()[ti];
            const mark = self.log.items.len;
            switch (node.tag) {
                .lit => {
                    if (!litMatches(node, t)) return false;
                    ti += 1;
                },
                .glue => ti = self.glue(node, ti) orelse return false,
                .drop => {},
                .nl => return self.newline(rest, ti, k),
                .taglit => return self.tagLit(node, rest, ti, k),
                .cap => return capture.cap(self, node, rest, ti, k),
                .opt => {
                    const c: Cont = .{ .items = rest, .next = k };
                    if (try self.m(node.kids, ti, &c)) return true;
                    self.log.shrinkRetainingCapacity(mark);
                },
                .alt => {
                    const c: Cont = .{ .items = rest, .next = k };
                    for (node.kids) |alt| {
                        if (try self.m(alt.kids, ti, &c)) return true;
                        self.log.shrinkRetainingCapacity(mark);
                    }
                    return false;
                },
                .seq => {
                    const c: Cont = .{ .items = rest, .next = k };
                    return self.m(node.kids, ti, &c);
                },
                .rep => return if (node.count != grammar.no_slot)
                    self.repCount(node, rest, ti, k)
                else
                    self.repGreedy(node, rest, ti, k),
                .rest => return capture.restOfLine(self, node, rest, ti, k),
                .bag => return bag.bag(self, node, rest, ti, k),
            }
            items = rest;
        }
    }

    /// A literal glued to its neighbours: matched where the lexer kept it,
    /// passed over where the lexer dropped it. The token to go on from.
    inline fn glue(self: *Matcher, node: *const Node, ti: usize) ?usize {
        // The lexer already dropped commas, and parentheses too in SPICE dialects.
        const dropped = schema.eq(node.text, ",") or
            (self.g.lex.parens_are_space and
                (schema.eq(node.text, "(") or schema.eq(node.text, ")")));
        if (dropped and node.text[0] == '(') self.paren_open = ti;
        if (dropped and node.text[0] == ')' and ti > self.paren_open + 1) {
            // Where parentheses are blanks the lexer still noted where
            // they close. `sin(0 1 1k) ac 1`: the group ends at `1k`,
            // so `ac` and `1` are not its fourth and fifth values.
            for (self.toks()[self.paren_open .. ti - 1]) |inner| {
                if (inner.closes > 0) return null;
            }
        }
        if (dropped) return ti;
        return if (litMatches(node, self.toks()[ti])) ti + 1 else null;
    }

    /// The end of a line inside a statement, and the comment lines after it.
    inline fn newline(
        self: *Matcher,
        rest: []const Node,
        ti: usize,
        k: ?*const Cont,
    ) Allocator.Error!bool {
        if (self.toks()[ti].tag != .nl) return false;
        // Comment lines inside a multi-line statement do not break it.
        var j = ti + 1;
        while (try self.win.has(j) and
            (self.toks()[j].tag == .comment or self.toks()[j].tag == .blank)) j += 2;
        return try self.win.has(j) and try self.m(rest, j, k);
    }

    /// A literal that also sets a slot to the value it stands for.
    inline fn tagLit(
        self: *Matcher,
        node: *const Node,
        rest: []const Node,
        ti: usize,
        k: ?*const Cont,
    ) Allocator.Error!bool {
        if (!litMatches(node, self.toks()[ti])) return false;
        const mark = self.log.items.len;
        const num = if (self.slot(node.slot).ty == .value)
            lexer.parseNumber(self.arena, &self.g.lex, node.atom)
        else
            null;
        try self.log.append(self.arena, .{ .slot = node.slot, .val = if (num) |n|
            .{ .num = n }
        else
            .{ .atom = node.atom } });
        if (try self.m(rest, ti + 1, k)) return true;
        self.log.shrinkRetainingCapacity(mark);
        return false;
    }

    /// Exactly as many passes of a repeated group as the count says: written out.
    inline fn repCount(
        self: *Matcher,
        node: *const Node,
        rest: []const Node,
        ti: usize,
        k: ?*const Cont,
    ) Allocator.Error!bool {
        assert(node.count != grammar.no_slot);
        const mark = self.log.items.len;
        const want = self.countOf(node.count) orelse return false;
        var seq: std.ArrayList(Node) = .empty;
        for (0..want) |i| {
            if (i > 0) try seq.appendSlice(self.arena, node.sep);
            try seq.appendSlice(self.arena, node.kids);
        }
        const c: Cont = .{ .items = rest, .next = k };
        if (try self.m(seq.items, ti, &c)) return true;
        self.log.shrinkRetainingCapacity(mark);
        return false;
    }

    /// Greedy: one more pass, then this node again; else stop here. `star`
    /// on the node marks a pass already taken, so the next one starts with
    /// the separator.
    inline fn repGreedy(
        self: *Matcher,
        node: *const Node,
        rest: []const Node,
        ti: usize,
        k: ?*const Cont,
    ) Allocator.Error!bool {
        assert(node.count == grammar.no_slot);
        const mark = self.log.items.len;
        // The parser puts a group's one alternative into an `alt` of one.
        const only = node.kids.len == 1 and node.kids[0].tag == .alt and
            node.kids[0].kids.len == 1;
        const kids = if (only) node.kids[0].kids[0].kids else node.kids;
        if (self.oneWay(kids) and self.oneWay(node.sep))
            return self.repOneWay(node, kids, rest, ti, k);
        var again = node.*;
        again.star = true;
        again.plus = false;
        const tail = [1]Node{again};
        const after: Cont = .{ .items = rest, .next = k };
        const loop: Cont = .{ .items = &tail, .next = &after };
        const pass: Cont = .{ .items = node.kids, .next = &loop };
        const ok = if (node.star)
            try self.m(node.sep, ti, &pass)
        else
            try self.m(node.kids, ti, &loop);
        if (ok) return true;
        self.log.shrinkRetainingCapacity(mark);
        return !node.plus and try self.m(rest, ti, k);
    }

    /// Whether `items` match in one way at most from any token: single words
    /// and values and what stands between them.
    fn oneWay(self: *const Matcher, items: []const Node) bool {
        for (items, 0..) |*n, i| switch (n.tag) {
            .glue, .drop => {},
            // Before a `)` of its own a value may be a run (`capSingle`).
            .lit => if (i > 0 and schema.eq(n.text, ")")) return false,
            .cap => {
                if (n.star or n.plus or n.count != grammar.no_slot) return false;
                if (n.slot != grammar.wild_slot and self.slot(n.slot).ty == .signal) return false;
            },
            else => return false,
        };
        return true;
    }

    /// `items`, of one way, from token `ti`: the token behind them.
    fn onePass(self: *Matcher, items: []const Node, from: usize) Allocator.Error!?usize {
        var ti = from;
        defer self.allow_key = false;
        for (items, 0..) |*n, i| switch (n.tag) {
            .drop => {},
            .glue => ti = self.glue(n, ti) orelse return null,
            .lit => {
                if (!litMatches(n, self.toks()[ti])) return null;
                ti += 1;
            },
            .cap => {
                self.allow_key = beforeEq(items[i + 1 ..]);
                const v = try self.capOne(n, self.toks()[ti]) orelse return null;
                if (n.slot != grammar.wild_slot)
                    try self.log.append(self.arena, .{ .slot = n.slot, .val = v });
                ti += 1;
            },
            else => unreachable, // `oneWay`
        };
        return ti;
    }

    /// `repGreedy` where every pass has one way to go: all there are, then
    /// given back one at a time. A table of two hundred points is no deeper
    /// than one of two.
    fn repOneWay(
        self: *Matcher,
        node: *const Node,
        kids: []const Node,
        rest: []const Node,
        ti: usize,
        k: ?*const Cont,
    ) Allocator.Error!bool {
        const End = struct { ti: usize, log: usize };
        var ends: std.ArrayList(End) = .empty;
        try ends.append(self.arena, .{ .ti = ti, .log = self.log.items.len });
        // Bound: each pass is a token farther.
        while (true) {
            const last = ends.items[ends.items.len - 1];
            const begin = if (node.star or ends.items.len > 1)
                try self.onePass(node.sep, last.ti)
            else
                last.ti;
            const at = if (begin) |b| try self.onePass(kids, b) else null;
            if (at == null or at.? == last.ti) break;
            try ends.append(self.arena, .{ .ti = at.?, .log = self.log.items.len });
        }
        const least: usize = @intFromBool(node.plus);
        while (ends.items.len > least) {
            const end = ends.pop().?;
            self.log.shrinkRetainingCapacity(end.log);
            if (try self.m(rest, end.ti, k)) return true;
        }
        if (ends.items.len > 0) self.log.shrinkRetainingCapacity(ends.items[0].log);
        return false;
    }

    /// The count captured earlier in this match for `#slot`; at most 64.
    pub fn countOf(self: *const Matcher, want: u8) ?usize {
        var i = self.log.items.len;
        while (i > 0) {
            i -= 1;
            const c = self.log.items[i];
            if (c.slot != want or c.key.len > 0) continue;
            if (c.val != .num) return null;
            const f = c.val.num.toFloat();
            if (!(f >= 1 and f <= 64 and f == @floor(f))) return null;
            return @intFromFloat(f);
        }
        return null;
    }

    /// Fold the captures of the last match into a statement.
    pub fn applyTo(self: *const Matcher, st: *ir.Stmt) Allocator.Error!void {
        const slots = schema.info(st.kind).slots;
        var buf: [schema.max_slots]Value = undefined;
        assert(slots.len <= buf.len);
        const vals = st.unpack(&buf);
        for (slots, 0..) |sl, i| {
            if (sl.ty == .params) {
                var ps: std.ArrayList(ir.Param) = .empty;
                if (vals[i] == .params) try ps.appendSlice(self.arena, vals[i].params);
                for (self.log.items) |c| {
                    if (c.slot == i and c.key.len > 0)
                        try ps.append(self.arena, .{ .key = c.key, .val = c.val });
                }
                if (ps.items.len > 0) vals[i] = .{ .params = try ps.toOwnedSlice(self.arena) };
            } else if (sl.list) {
                var vs: std.ArrayList(Value) = .empty;
                if (vals[i] == .list) try vs.appendSlice(self.arena, vals[i].list);
                var touched = false;
                for (self.log.items) |c| {
                    if (c.slot == i) {
                        try vs.append(self.arena, c.val);
                        touched = true;
                    }
                }
                if (touched) vals[i] = .{ .list = try vs.toOwnedSlice(self.arena) };
            } else {
                for (self.log.items) |c| {
                    if (c.slot == i) vals[i] = c.val;
                }
            }
        }
        try st.store(self.arena, vals);
    }

    /// A one-value slot two keys of the last match gave different values
    /// (HSPICE RELV and RELTOL are one option): the last is kept. Checked
    /// for options, where aliases are; a device line read in the wrong
    /// dialect would trip it with no use.
    pub fn clash(self: *const Matcher) ?u8 {
        const slots = schema.info(self.kind).slots;
        for (self.log.items, 0..) |a, i| {
            if (a.key.len > 0 or slots[a.slot].list or slots[a.slot].ty == .params) continue;
            for (self.log.items[i + 1 ..]) |b| {
                if (b.slot == a.slot and b.key.len == 0 and !b.val.eql(a.val)) return a.slot;
            }
        }
        return null;
    }

    pub fn build(self: *Matcher, line: u32) Allocator.Error!ir.Stmt {
        var st = try ir.newStmt(self.arena, self.kind, line);
        try self.applyTo(&st);
        if (self.kind == .options) for (self.log.items) |c| {
            if (c.key.len == 0)
                try self.said.append(
                    self.keep.perm,
                    .{ .slot = c.slot, .val = try ir.cloneValue(self.keep, c.val) },
                );
        };
        return st;
    }
};
