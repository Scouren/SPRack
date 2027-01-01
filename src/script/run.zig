//! A script followed line by line: what it has computed so far, by result,
//! and the cards that ask for the same. `commands.zig` has the commands.

const std = @import("std");
const schema = @import("schema");
const ir = @import("ir");
const grammar = @import("grammar");
const reader = @import("reader");
const tree = @import("tree");
const value = @import("value.zig");
const formula = @import("formula.zig");
const net_ = @import("net.zig");
const changes = @import("changes.zig");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const Grammar = grammar.Grammar;
const Stmt = ir.Stmt;
const Kind = schema.Kind;
const Val = value.Val;
const Maker = value.Maker;
const Error = value.Error;
const NameMap = net_.NameMap;

/// A name of a result: its value, or why it has none here.
pub const Named = struct { val: ?Val, why: []const u8 = "", let: ?usize = null };

/// A result of the script, `ac1`: the constants' own first.
pub const Plot = struct {
    name: []const u8,
    /// The analysis it is of; null for the constants and a `setplot new`.
    st: ?*const Stmt = null,
    names: NameMap(Named) = .empty,

    fn complex(p: *const Plot) bool {
        const st = p.st orelse return false;
        return st.kind == .ac or st.kind == .sp or st.kind == .disto;
    }
};

/// A line that is noted once the whole script is read: a `let`, or a
/// variable that means nothing to the simulator itself.
pub const Kept = struct { said: []const u8, line: u32, used: bool = false, st: ?Stmt = null };

pub const Variable = struct { text: []const u8, kept: ?usize };

pub const Run = struct {
    m: Maker,
    from: *const Grammar,
    to: *const Grammar,
    report: *ir.Report,
    net: net_.Net,
    plots: std.ArrayList(Plot) = .empty,
    cur: u32 = 0,
    vars: NameMap(Variable) = .empty,
    lets: std.ArrayList(Kept) = .empty,
    settings: std.ArrayList(Kept) = .empty,
    /// What the values inside devices that a card names need saved.
    inside: ir.CaselessSet = .empty,
    degrees: bool = false,
    /// Since the last change an analysis has run, and one of a small signal.
    runs: bool = false,
    small: bool = false,
    /// So have the netlist's own analyses.
    own: bool = false,
    /// The first result of the circuit as it is.
    first: u32 = 0,
    /// What the script has changed, and what it will have at its `reset`.
    edits: std.ArrayList(changes.Edit) = .empty,
    pending: std.ArrayList(changes.Edit) = .empty,
    segments: std.ArrayList(changes.Segment) = .empty,
    /// The netlist.
    stmts: []const Stmt,
    /// How many loops and choices the line is in, and the lines so far.
    depth: usize = 0,
    lines: usize = 0,
    cards: std.ArrayList(Stmt) = .empty,
    line: u32 = 0,

    pub fn init(
        a: Allocator,
        from: *const Grammar,
        to: *const Grammar,
        stmts: []const Stmt,
        report: *ir.Report,
    ) Allocator.Error!Run {
        var r: Run = .{
            .m = .{ .a = a },
            .from = from,
            .to = to,
            .report = report,
            .net = try .of(a, stmts),
            .stmts = stmts,
        };
        try r.plots.append(a, .{ .name = "const" });
        return r;
    }

    pub fn plot(r: *Run) *Plot {
        return &r.plots.items[r.cur];
    }

    /// The analysis whose result is looked at.
    pub fn analysis(r: *Run) Error!*const Stmt {
        return r.plot().st orelse r.m.fail("no analysis of the script stands before it", .{});
    }

    pub fn card(r: *Run, st: Stmt) Allocator.Error!void {
        var c = st;
        c.line = r.line;
        try r.cards.append(r.m.a, c);
    }

    pub fn scope(r: *Run) formula.Scope {
        return .{
            .ctx = r,
            .vector = vector,
            .is_plot = isPlot,
            .point = point,
            .extreme = extreme,
            .complex = r.plot().complex(),
            .plot = r.cur,
            .degrees = r.degrees,
        };
    }

    /// The value of the whole of `text`.
    pub fn eval(r: *Run, text: []const u8, compares: bool) Error!Val {
        const sc = r.scope();
        var p: formula.Parser = .{ .m = &r.m, .g = r.from, .scope = &sc, .text = text };
        const v = try p.next(compares);
        if (!p.done()) return r.m.fail("'{s}' goes on where it cannot", .{text});
        return v;
    }

    /// `v` as the slot of a card that records or measures a signal; null
    /// for the axis, which every result has.
    pub fn signalOf(r: *Run, v: Val) Allocator.Error!?ir.Value {
        if (v.axis) return null;
        if (v.signal.len == 0) {
            const text = v.re.s;
            const one = v.re.p == .atom and std.mem.indexOfAny(u8, text, "+-*/ ") == null and
                std.mem.count(u8, text, "(") == 1 and isProbe(text);
            return if (one) .{ .atom = text } else .{ .expr = text };
        }
        if (v.re.s[0] == '@') try r.inside.put(r.m.a, v.signal, {});
        return .{ .atom = v.signal };
    }

    /// `v` as the number or the formula of a slot: nothing of a wave.
    pub fn valueOf(r: *Run, v: Val, most: value.Level) Error!ir.Value {
        if (@backingInt(v.level) > @backingInt(most) or v.axis or v.im != null)
            return r.m.fail("a value {s} is wanted", .{
                if (most == .param) "known before the run" else "that a measurement gives",
            });
        if (v.plot != 0 and v.plot != r.cur)
            return r.m.fail("'{s}' was measured in another analysis", .{v.re.s});
        if (v.re.num) |x| return .{ .num = digits(v.re.s) orelse try .of(r.m.a, x) };
        return .{ .expr = v.re.s };
    }

    /// The measurement `name` with what `slots` say, over the analysis
    /// looked at, and the value it gives.
    pub fn measured(
        r: *Run,
        name: []const u8,
        slots: []const struct { []const u8, ir.Value },
    ) Error!Val {
        const over = try r.analysis();
        const a = r.m.a;
        var st = try ir.newStmt(a, .measure, r.line);
        try st.set(a, schema.slot(.measure, "analysis"), .{ .atom = @tagName(over.kind) });
        try st.set(a, schema.slot(.measure, "name"), .{ .atom = name });
        for (slots) |s| try st.set(a, schema.slotIndex(.measure, s[0]).?, s[1]);
        try r.card(st);
        return r.named(name, name);
    }

    /// The measurement `own` of the analysis looked at, which the script
    /// calls `name`, as a value.
    pub fn named(r: *Run, name: []const u8, own: []const u8) Allocator.Error!Val {
        const v: Val = .{ .re = .{ .s = own }, .level = .measure, .plot = r.cur };
        try r.net.measures.put(r.m.a, own, {});
        try r.plot().names.put(r.m.a, own, .{ .val = v });
        try r.plot().names.put(r.m.a, name, .{ .val = v });
        return v;
    }

    /// The word the source writes the command `role` with.
    pub fn wordFor(r: *const Run, role: grammar.Command) []const u8 {
        for (r.from.commands) |c|
            if (std.mem.eql(u8, c.canon, @tagName(role))) return c.spellings[0];
        return "";
    }

    /// A name for a measurement of our own.
    pub fn ownName(r: *Run, stem: []const u8) Allocator.Error![]const u8 {
        var n: usize = 1;
        // Bounded by the measurements there are.
        while (true) : (n += 1) {
            const name = try std.fmt.allocPrint(r.m.a, "{s}__{d}", .{ stem, n });
            if (!r.net.measures.contains(name)) return name;
        }
    }

    // ---- what a formula asks (`formula.Scope`) ----

    fn vector(ctx: *anyopaque, in: []const u8, name: []const u8) Error!Val {
        const r: *Run = @ptrCast(@alignCast(ctx));
        const v = try r.found(in, name);
        if (v.plot != 0 and v.plot < r.first)
            return r.m.fail("'{s}' is of a run with other values", .{name});
        return v;
    }

    fn isPlot(ctx: *anyopaque, name: []const u8) bool {
        const r: *Run = @ptrCast(@alignCast(ctx));
        for (r.plots.items) |p| if (std.ascii.eqlIgnoreCase(p.name, name)) return true;
        return false;
    }

    fn found(r: *Run, in: []const u8, name: []const u8) Error!Val {
        const at: u32 = if (in.len == 0) r.cur else for (r.plots.items, 0..) |p, i| {
            if (std.ascii.eqlIgnoreCase(p.name, in)) break @intCast(i);
        } else return r.m.fail("there is no result '{s}'", .{in});
        if (name.len == 0) return r.m.fail("a name is missing", .{});
        if (try r.ofResult(at, name)) |v| return v;
        if (in.len == 0) if (try r.let(0, name)) |v| return v;
        if (at == 0 or in.len == 0) {
            for (r.from.constants) |c| if (std.ascii.eqlIgnoreCase(c.canon, name))
                return r.m.number(std.fmt.parseFloat(f64, c.spellings[0]) catch unreachable);
            if (r.net.handed.get(name)) |v| return switch (v) {
                .num => |n| r.m.literal(n),
                .expr => |e| .{ .level = .param, .re = .{ .s = e, .p = if (isWord(e))
                    .atom
                else
                    .compare } },
                else => r.m.fail("'{s}' is given no number", .{name}),
            };
        }
        // A file the netlist includes may hold the node.
        if (r.net.open and isWord(name)) if (r.plots.items[at].st) |_|
            return r.probe(at, try std.fmt.allocPrint(r.m.a, "v({s})", .{name}));
        return r.m.fail("no vector is called '{s}'", .{name});
    }

    /// What the script called `name` in result `at`.
    fn let(r: *Run, at: u32, name: []const u8) Error!?Val {
        const n = r.plots.items[at].names.get(name) orelse return null;
        if (n.let) |k| r.lets.items[k].used = true;
        return n.val orelse r.m.fail("{s}", .{n.why});
    }

    /// The vector `name` of result `at`: the script's own, a node, a
    /// current, a value inside a device, the axis, a column of a noise.
    fn ofResult(r: *Run, at: u32, name: []const u8) Error!?Val {
        if (try r.let(at, name)) |v| return v;
        const p = &r.plots.items[at];
        const over = p.st orelse {
            const signal = name[0] == '@' or std.mem.indexOfScalar(u8, name, '(') != null;
            if (!signal) return null;
            return r.m.fail("no analysis of the script stands before it", .{});
        };
        const a = r.m.a;
        if (name[0] == '@') return try r.insideDevice(at, name);
        if (std.mem.indexOfScalar(u8, name, '(') != null) return try r.probe(at, name);
        if (std.ascii.endsWithIgnoreCase(name, "#branch"))
            return try r.probe(at, try std.fmt.allocPrint(a, "i({s})", .{name[0 .. name.len - 7]}));
        const axis: []const u8 = switch (over.kind) {
            .tran => "time",
            .ac, .noise, .sp, .disto => "frequency",
            else => "",
        };
        if (std.ascii.eqlIgnoreCase(name, axis))
            return .{ .re = .{ .s = axis }, .level = .wave, .plot = at, .axis = true };
        if (over.kind == .noise and (std.ascii.startsWithIgnoreCase(name, "onoise") or
            std.ascii.startsWithIgnoreCase(name, "inoise")))
        {
            const col = try std.ascii.allocLowerString(a, name);
            return .{
                .re = .{ .s = col },
                .level = .wave,
                .plot = at,
                .signal = try std.fmt.allocPrint(a, "col({s})", .{col}),
            };
        }
        if (!r.net.hasNode(name)) return null;
        return try r.probe(at, try std.fmt.allocPrint(a, "v({s})", .{name}));
    }

    /// `v(a, b)` or `i(v1)`, as the source writes it.
    fn probe(r: *Run, at: u32, text: []const u8) Error!Val {
        const a = r.m.a;
        const open = std.mem.indexOfScalar(u8, text, '(').?;
        var said: std.ArrayList(u8) = .empty;
        try said.append(a, std.ascii.toLower(text[0]));
        try said.append(a, '(');
        var it = std.mem.tokenizeAny(u8, text[open + 1 ..], " \t,)\"");
        while (it.next()) |n| {
            if (said.items.len > 2) try said.append(a, ',');
            try said.appendSlice(a, n);
        }
        try said.append(a, ')');
        const canon = try reader.signalCanon(a, r.from, said.items) orelse
            return r.m.fail("'{s}' is no voltage and no current", .{text});
        return r.m.signalVal(canon, at, r.plots.items[at].complex());
    }

    /// `@m1[gm]`; `@v1[i]` is the current `i(v1)`.
    fn insideDevice(r: *Run, at: u32, text: []const u8) Error!Val {
        const open = std.mem.indexOfScalar(u8, text, '[') orelse
            return r.m.fail("'{s}' is no value of a device", .{text});
        const device = text[1..open];
        if (std.ascii.eqlIgnoreCase(text[open + 1 .. text.len - 1], "i") and r.net.isSource(device))
            return r.probe(at, try std.fmt.allocPrint(r.m.a, "i({s})", .{device}));
        const canon = try reader.signalCanon(r.m.a, r.from, text) orelse
            return r.m.fail("'{s}' is no value of a device", .{text});
        return .{ .re = .{ .s = text }, .level = .wave, .plot = at, .signal = canon };
    }

    fn point(ctx: *anyopaque, v: Val, n: formula.Scope.Point) Error!Val {
        const r: *Run = @ptrCast(@alignCast(ctx));
        if (v.items.len > 0) {
            const k = if (n == .last) v.items.len - 1 else std.math.lossyCast(usize, n.at);
            if (k >= v.items.len) return r.m.fail("it wants a point past the end", .{});
            return v.items[k];
        }
        if (v.axis and v.plot == r.cur) return r.m.number(try r.place(n));
        if (v.im != null or v.level != .wave or v.plot != r.cur)
            return r.m.fail("it wants one point of what is no curve of this result", .{});
        const at = try r.place(n);
        return r.measured(try r.ownName("at"), &.{
            .{ "op", .{ .atom = "find" } },
            .{ "out", (try r.signalOf(v)).? },
            .{ "at", .{ .num = try .of(r.m.a, at) } },
        });
    }

    /// Where the `n`th point of the result looked at stands on its axis.
    fn place(r: *Run, n: formula.Scope.Point) Error!f64 {
        const st = try r.analysis();
        const stop = try r.numberOf(st, if (st.kind == .ac) "fstop" else "stop");
        if (st.kind == .tran) {
            if (n == .last) return stop;
            return r.m.fail("it wants a point of a transient by its number, and the steps are " ++
                "the simulator's own", .{});
        }
        if (st.kind == .ac) {
            const from = try r.numberOf(st, "fstart");
            const points = try r.numberOf(st, "points");
            const sweep = if (st.get("sweep") == .atom) st.get("sweep").atom else "";
            if (n == .last) return stop;
            if (std.mem.eql(u8, sweep, "dec")) return from * std.math.pow(f64, 10, n.at / points);
            if (std.mem.eql(u8, sweep, "oct")) return from * std.math.pow(f64, 2, n.at / points);
            return from + (stop - from) * n.at / @max(points - 1, 1);
        }
        if (st.kind != .dc or n == .last) return r.m.fail("it wants a point by its number", .{});
        const from = try r.numberOf(st, "start");
        const step = try r.numberOf(st, "step");
        // Of the first turn of two loops: its points come first.
        if (@abs(step * n.at) > @abs(stop - from) * (1 + 1e-9))
            return r.m.fail("it wants a point past the first turn of the sweep", .{});
        return from + step * n.at;
    }

    fn numberOf(r: *Run, st: *const Stmt, slot: []const u8) Error!f64 {
        const v = st.at(schema.slotIndex(st.kind, slot) orelse
            return r.m.fail("it wants a point by its number", .{}));
        return if (v == .num) v.num.toFloat() else r.m.fail("it wants a point of a " ++
            "sweep whose ends are no numbers", .{});
    }

    fn extreme(ctx: *anyopaque, v: Val, greatest: bool) Error!Val {
        const r: *Run = @ptrCast(@alignCast(ctx));
        if (v.re.num != null and v.im == null) return v;
        if (v.im != null or v.level != .wave or v.plot != r.cur)
            return r.m.fail("it wants the extreme of what is no curve of this result", .{});
        const op: []const u8 = if (greatest) "max" else "min";
        const signal = try r.signalOf(v) orelse
            return r.m.fail("it wants the extreme of an axis", .{});
        return r.measured(try r.ownName(op), &.{
            .{ "op", .{ .atom = op } }, .{ "out", signal },
        });
    }
};

/// A call to a probe, and nothing else: `vdb(a)`.
fn isProbe(text: []const u8) bool {
    const open = std.mem.indexOfScalar(u8, text, '(') orelse return false;
    return tree.isProbe(text[0..open]) and text[text.len - 1] == ')';
}

/// A `simctl` statement's command and the words behind it, "" for none.
pub fn commandOf(st: *const Stmt) struct { []const u8, []const u8 } {
    assert(st.kind == .simctl);
    return .{ if (st.get("cmd") == .atom) st.get("cmd").atom else "", switch (st.get("args")) {
        .atom, .str, .expr => |x| x,
        else => "",
    } };
}

fn isWord(text: []const u8) bool {
    for (text) |c| if (!std.ascii.isAlphanumeric(c) and c != '_') return false;
    return text.len > 0;
}

/// Canonical digits as the number they are, to the last one written.
fn digits(text: []const u8) ?ir.Number {
    const e = std.mem.indexOfScalar(u8, text, 'e') orelse return .init(text, 0);
    return .init(text[0..e], std.fmt.parseInt(i32, text[e + 1 ..], 10) catch return null);
}
