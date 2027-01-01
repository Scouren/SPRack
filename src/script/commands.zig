//! The commands of a script, each as the cards that ask for the same: an
//! analysis is its own card, what is printed or written is a `.print` of
//! the analysis before it, and a `let` is written out where it is named.

const std = @import("std");
const schema = @import("schema");
const ir = @import("ir");
const grammar = @import("grammar");
const value = @import("value.zig");
const formula = @import("formula.zig");
const run = @import("run.zig");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const Grammar = grammar.Grammar;
const Stmt = ir.Stmt;
const Value = ir.Value;
const Val = value.Val;
const Error = value.Error;
const Run = run.Run;
const measures = @import("measures.zig");
const changes = @import("changes.zig");
const commandOf = run.commandOf;

/// A statement of the script. One with no form here is an error that says
/// why, and a comment in its place.
pub fn statement(r: *Run, st: *const Stmt) Allocator.Error!void {
    r.line = st.line;
    follow(r, st) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.NoForm => try refuse(r, try saidOf(r, st), r.m.why),
    };
}

/// The error of a line that has no form, and its comment.
fn refuse(r: *Run, said: []const u8, why: []const u8) Allocator.Error!void {
    r.report.add(.@"error", .unsupported, r.line, "simctl: '{s}' is not written for {s}: {s}", .{
        said, r.to.name, why,
    });
    try r.card(.{
        .kind = .comment,
        .raw = try std.fmt.allocPrint(r.m.a, "[sprack] not written: {s}", .{said}),
    });
}

/// What is said of the script once all of it is read: each `let`, each
/// variable, and the values inside devices that the cards name.
pub fn finish(r: *Run) Allocator.Error!void {
    for (r.lets.items, 0..) |l, i| {
        // A line of a loop is one line: used by any turn, it is used.
        const before = for (r.lets.items[0..i]) |o| {
            if (o.line == l.line) break true;
        } else false;
        if (before) continue;
        const used = for (r.lets.items[i..]) |o| {
            if (o.line == l.line and o.used) break true;
        } else false;
        r.report.add(.info, if (used) .oneway else .loss, l.line, "simctl: '{s}' is {s}", .{
            l.said,
            if (used)
                "written out where a later line names it"
            else
                "not written: no later line that is written asks for it",
        });
    }
    for (r.settings.items) |s| {
        if (!s.used) {
            r.line = s.line;
            try r.card(s.st.?);
        } else r.report.add(.info, .oneway, s.line, "simctl: '{s}' is written out where a " ++
            "later line names it", .{s.said});
    }
    try ambiguous(r);
    var names: std.ArrayList(Value) = .empty;
    if (!r.net.saves) try names.append(r.m.a, .{ .atom = "all" });
    const all = names.items.len;
    var it = r.inside.keyIterator();
    while (it.next()) |k| if (!r.net.saved.contains(k.*))
        try names.append(r.m.a, .{ .atom = k.* });
    if (names.items.len == all) return;
    std.sort.block(Value, names.items[all..], {}, struct {
        fn lt(_: void, x: Value, y: Value) bool {
            return std.mem.lessThan(u8, x.atom, y.atom);
        }
    }.lt);
    try r.card(try cardOf(r, .save, "signals", .{ .list = names.items }));
}

// ---- private ----

fn follow(r: *Run, st: *const Stmt) Error!void {
    if (schema.runs(st.kind)) return analysis(r, st);
    return switch (st.kind) {
        .simctl => command(r, st),
        .measure => measures.follow(r, st),
        .save => {
            try r.net.save(r.m.a, st);
            try r.card(st.*);
        },
        else => r.card(st.*),
    };
}

/// A line no kind holds, by what its first word is for.
fn command(r: *Run, st: *const Stmt) Error!void {
    const cmd, const written = commandOf(st);
    const role = Grammar.roleOf(grammar.Command, r.from.commands, cmd);
    // What only shows something may name what it likes.
    if (role == null and r.from.inertCommand(cmd, written) != null) return r.card(st.*);
    const args = if (role == .let or role == .set) written else try expanded(r, written);
    switch (role orelse return reread(r, st, cmd, args)) {
        .let => try let(r, args, try saidOf(r, st)),
        .compose => try compose(r, args),
        .set => try set(r, st, args),
        .print => try print(r, args),
        .write => try write(r, args, std.mem.indexOfAny(u8, cmd, "dD") == null),
        .save => try save(r, args),
        .setplot => try choose(r, std.mem.trim(u8, args, " \t")),
        .run => {
            r.own = true;
            for (r.net.analyses.items) |own| try opened(r, own);
        },
        .option => try option(r, st, cmd, args),
        .linearize => try linearize(r, args),
        else => try reread(r, st, cmd, args),
    }
}

/// A line whose variables are written out, by the rules of the script; as
/// it was where they make nothing of it.
fn reread(r: *Run, st: *const Stmt, cmd: []const u8, args: []const u8) Error!void {
    if (args.ptr == commandOf(st)[1].ptr) return r.card(st.*);
    const got = try measures.read(r, cmd, args) orelse return r.card(st.*);
    if (got.kind == .simctl) return r.card(got);
    return follow(r, &got);
}

/// An analysis, with the numbers the script worked out.
fn analysis(r: *Run, st: *const Stmt) Error!void {
    var c = st.*;
    try c.own(r.m.a);
    for (c.values()) |*v| if (v.* == .expr) {
        v.* = try r.valueOf(try r.eval(v.expr, false), .param);
    };
    for (r.net.analyses.items) |own| if (own.eql(&c)) {
        r.report.add(.info, .cosmetic, st.line, "the netlist has this {t} itself: it is " ++
            "written once", .{st.kind});
        r.own = true;
        return opened(r, own);
    };
    for (r.cards.items) |*own| if (own.eql(&c)) {
        r.report.add(.info, .cosmetic, st.line, "the script has this {t} before, with " ++
            "nothing changed since: it is written once", .{st.kind});
        return opened(r, try kept(r, c));
    };
    try r.card(c);
    try opened(r, try kept(r, c));
}

/// `st` where it stays: the cards move as they grow.
fn kept(r: *Run, st: Stmt) Allocator.Error!*const Stmt {
    const own = try r.m.a.create(Stmt);
    own.* = st;
    return own;
}

/// `option x=1` is the card of that name, for the analyses after it.
fn option(r: *Run, st: *const Stmt, cmd: []const u8, args: []const u8) Error!void {
    if (r.from.inertCommand(cmd, args) != null) return r.card(st.*);
    const line = try std.fmt.allocPrint(r.m.a, "\n.{s} {s}\n", .{ cmd, args });
    const got = try measures.readLine(r, line) orelse return r.card(st.*);
    const temp = schema.slot(.options, "temp");
    if (got.kind == .options and got.at(temp) != .none) {
        var rest = got;
        try rest.own(r.m.a);
        try rest.set(r.m.a, temp, .none);
        try changes.temperature(r, got.at(temp));
        for (rest.values()) |v| {
            if (v != .none) break;
        } else return;
        return r.card(rest);
    }
    if (r.runs or r.segments.items.len > 0)
        return r.m.fail("the analyses before it ran without it", .{});
    return r.card(got);
}

/// `linearize`: the result at even steps, as a result of its own.
fn linearize(r: *Run, args: []const u8) Error!void {
    const st = try r.analysis();
    const old = r.cur;
    var names = try r.plot().names.clone(r.m.a);
    r.report.add(.warning, .caveat, r.line, "simctl: 'linearize{s}{s}' is not written: {s} " ++
        "gives a curve at the times of its own steps, not at even ones", .{
        if (args.len > 0) " " else "", args, r.to.name,
    });
    try opened(r, st);
    // Its curves are in the new result too.
    var it = names.valueIterator();
    while (it.next()) |n| if (n.val) |*v| {
        if (v.level == .wave and v.plot == old) v.plot = r.cur;
    };
    r.plot().names = names;
}

/// The results of an analysis, the last of them the one looked at.
fn opened(r: *Run, st: *const Stmt) Error!void {
    r.runs = true;
    r.small = r.small or st.kind == .ac or st.kind == .sp or st.kind == .disto;
    // A noise has its curves and then its totals.
    for (0..if (st.kind == .noise) 2 else 1) |_| {
        var n: usize = 1;
        for (r.plots.items) |p| {
            if (p.st) |own| n += @intFromBool(own.kind == st.kind);
        }
        try r.plots.append(r.m.a, .{
            .name = try std.fmt.allocPrint(r.m.a, "{t}{d}", .{ st.kind, n }),
            .st = st,
        });
    }
    r.cur = @intCast(r.plots.items.len - 1);
}

/// `setplot name`, `set curplot = name`; without one it only lists them.
fn choose(r: *Run, name: []const u8) Error!void {
    if (name.len == 0) return;
    for (r.plots.items, 0..) |p, i| if (std.ascii.eqlIgnoreCase(p.name, name)) {
        r.cur = @intCast(i);
        return;
    };
    if (!std.ascii.eqlIgnoreCase(name, "new"))
        return r.m.fail("there is no result '{s}'", .{name});
    try r.plots.append(r.m.a, .{ .name = try std.fmt.allocPrint(r.m.a, "unknown{d}", .{
        r.plots.items.len,
    }) });
    r.cur = @intCast(r.plots.items.len - 1);
}

/// `name = formula`. One with no form is an error where it is asked for.
fn let(r: *Run, args: []const u8, said: []const u8) Error!void {
    const eq = std.mem.indexOfScalar(u8, args, '=') orelse
        return r.m.fail("it is 'name = formula'", .{});
    const name = std.mem.trim(u8, args[0..eq], " \t");
    if (name.len > 0) if (std.mem.indexOfScalar(u8, name, '[')) |open| if (open > 0)
        return element(r, name[0..open], name[open + 1 ..], args[eq + 1 ..], said);
    if (name.len == 0 or std.mem.indexOfAny(u8, name, "[{$. ") != null)
        return r.m.fail("a name of the result looked at is wanted before the '='", .{});
    const text = try expanded(r, args[eq + 1 ..]);
    var n: run.Named = .{ .val = null, .let = r.lets.items.len };
    try r.lets.append(r.m.a, .{ .said = said, .line = r.line });
    if (r.eval(std.mem.trim(u8, text, " \t"), true)) |v| {
        n.val = v;
    } else |e| {
        if (e != error.NoForm) return e;
        n.why = try std.fmt.allocPrint(r.m.a, "'{s}' is '{s}': {s}", .{
            name, std.mem.trim(u8, args[eq + 1 ..], " \t"), r.m.why,
        });
    }
    // One of the constants is set where it is; a new one is the result's, and
    // so is one the result has: a node's own name.
    const here = r.plot().names.contains(name) or (r.plot().st != null and r.net.hasNode(name));
    const at = if (here or !r.plots.items[0].names.contains(name))
        r.plot()
    else
        &r.plots.items[0];
    try at.names.put(r.m.a, name, n);
}

/// `let x[k] = formula`: a number of the script's own list, or what one run
/// of several gives, which is asked for of every run.
fn element(
    r: *Run,
    name: []const u8,
    index: []const u8,
    text: []const u8,
    said: []const u8,
) Error!void {
    const a = r.m.a;
    const v = try r.eval(std.mem.trim(u8, try expanded(r, text), " \t"), true);
    const at = for ([_]*run.Plot{ r.plot(), &r.plots.items[0] }) |p| {
        if (p.names.getPtr(name)) |n| break n;
    } else null;
    if (at) |n| if (n.val) |*old| if (old.items.len > 0 and v.re.num != null) {
        const k = (try r.eval(std.mem.trim(u8, index, " \t]"), false)).re.num orelse -1;
        if (k < 0 or k >= @as(f64, @floatFromInt(old.items.len)))
            return r.m.fail("it sets a point past the end", .{});
        const items = try a.dupe(Val, old.items);
        items[@intFromFloat(k)] = v;
        n.val = .{ .re = v.re, .level = .number, .items = items };
        return;
    };
    try r.plots.items[0].names.put(a, name, .{
        .val = .{ .re = v.re, .level = .wave, .gathered = true },
    });
    if (v.level == .wave) return asked(r, &.{v});
    if (v.level == .measure) return scalar(r, name, v);
    r.report.add(.info, .oneway, r.line, "simctl: '{s}' is {s} in this run", .{ said, v.re.s });
}

/// `compose x values 1 2 3`, `compose x start=0 stop=1 step=0.1`: a list of
/// numbers.
fn compose(r: *Run, args: []const u8) Error!void {
    const a = r.m.a;
    const sc = r.scope();
    var p: formula.Parser = .{ .m = &r.m, .g = r.from, .scope = &sc, .text = args };
    const name = p.takeWord() orelse return r.m.fail("it names no vector", .{});
    var items: std.ArrayList(Val) = .empty;
    if (p.isWord("values")) {
        _ = p.takeWord();
        while (!p.done()) try items.append(a, try p.next(false));
    } else {
        var by: [3]?f64 = @splat(null);
        while (p.takeWord()) |word| {
            const k: usize = if (std.ascii.eqlIgnoreCase(word, "start"))
                0
            else if (std.ascii.eqlIgnoreCase(word, "stop"))
                1
            else if (std.ascii.eqlIgnoreCase(word, "step")) 2 else 3;
            if (k == 3 or !p.equals()) return r.m.fail("no card has its '{s}'", .{word});
            by[k] = (try p.next(false)).re.num;
        }
        const from = by[0] orelse return r.m.fail("it says no start", .{});
        const stop = by[1] orelse return r.m.fail("it says no stop", .{});
        const step = by[2] orelse return r.m.fail("it says no step", .{});
        const count = @floor((stop - from) / step + 1e-9);
        if (!(count >= 0 and count < 1e5)) return r.m.fail("its step leads nowhere", .{});
        var n: f64 = 0;
        while (n <= count) : (n += 1) try items.append(a, try r.m.number(from + n * step));
    }
    for (items.items) |v| if (v.re.num == null) return r.m.fail("it holds a result", .{});
    if (items.items.len == 0) return r.m.fail("it is empty", .{});
    try r.plot().names.put(a, name, .{
        .val = .{ .re = items.items[0].re, .level = .number, .items = items.items },
    });
}

/// `set name = value`: one that steers the simulator, or a variable that a
/// later line reads.
fn set(r: *Run, st: *const Stmt, args: []const u8) Error!void {
    const a = r.m.a;
    const end = std.mem.indexOfAny(u8, args, " \t=") orelse args.len;
    const name = args[0..end];
    const rest = std.mem.trimStart(u8, args[end..], " \t");
    const raw = if (rest.len > 0 and rest[0] == '=') std.mem.trim(u8, rest[1..], " \t\"") else "";
    const text = try expanded(r, raw);
    const what = Grammar.roleOf(grammar.Setting, r.from.settings, name);
    const cmd, const all = commandOf(st);
    if (what == null and r.from.inertCommand(cmd, all) != null) {
        try r.vars.put(a, name, .{ .text = text, .kept = null });
        return r.card(st.*);
    }
    const index: ?usize = if (what == null) r.settings.items.len else null;
    try r.vars.put(a, name, .{ .text = text, .kept = index });
    switch (what orelse return r.settings.append(a, .{
        .said = try saidOf(r, st),
        .line = r.line,
        .st = st.*,
    })) {
        .temp => {
            const v = try r.valueOf(try r.eval(text, false), .param);
            try changes.temperature(r, v);
        },
        .units => {
            r.degrees = std.ascii.startsWithIgnoreCase(text, "deg");
            r.report.add(.info, .oneway, r.line, "simctl: '{s}' is written out in each angle " ++
                "after it", .{try saidOf(r, st)});
        },
        .curplot => try choose(r, text),
        .file => r.report.add(.warning, .loss, r.line, "simctl: '{s}' is not written: it is " ++
            "how a file the script writes is laid out, and {s} writes its results to the one " ++
            "its command names", .{ try saidOf(r, st), r.to.name }),
    }
}

/// What is printed: curves as a `.print` of their analysis, a number that
/// measurements give as one more of them.
fn print(r: *Run, args: []const u8) Error!void {
    const text = cut(args);
    if (std.ascii.eqlIgnoreCase(text, "all")) return everything(r);
    const sc = r.scope();
    var p: formula.Parser = .{ .m = &r.m, .g = r.from, .scope = &sc, .text = text };
    if (p.done()) return r.m.fail("it names nothing", .{});
    var seen: std.ArrayList(Val) = .empty;
    while (!p.done()) {
        // `print v(a), v(b)`
        if (p.comma()) continue;
        const from = p.at;
        const v = try p.next(false);
        const said = std.mem.trim(u8, text[from..p.at], " \t");
        if (v.gathered or v.items.len > 0) continue;
        if (v.level != .wave) {
            try scalar(r, said, v);
        } else try seen.append(r.m.a, v);
    }
    try asked(r, seen.items);
}

/// The one number `said` stands for, where it is not known already.
fn scalar(r: *Run, said: []const u8, v: Val) Error!void {
    if (v.level != .measure) return r.report.add(.info, .oneway, r.line, "simctl: '{s}' is " ++
        "{s}, whatever the simulation gives", .{ said, v.re.s });
    // What a measurement gives under its own name is printed by itself.
    if (r.net.measures.contains(v.re.s) and (std.ascii.eqlIgnoreCase(said, v.re.s) or
        std.mem.startsWith(u8, v.re.s, said))) return;
    if (v.plot != r.cur) return r.m.fail("'{s}' is of another result", .{said});
    const name = for (said) |c| {
        if (!std.ascii.isAlphanumeric(c) and c != '_') break try ownNameOf(r);
    } else if (r.net.measures.contains(said)) try ownNameOf(r) else said;
    // A later line has the formula again, and not this name of it: a level
    // that names a `param` finds nothing in circuit-spice 3fbd031d.
    const before = r.plot().names.get(said);
    _ = try r.measured(name, &.{
        .{ "op", .{ .atom = "param" } }, .{ "expr", .{ .expr = v.re.s } },
    });
    if (before) |b| try r.plot().names.put(r.m.a, said, b);
}

fn ownNameOf(r: *Run) Allocator.Error![]const u8 {
    return r.ownName("printed");
}

/// A `.print` of each analysis that `vals` are of.
fn asked(r: *Run, vals: []const Val) Error!void {
    var at: u32 = 0;
    while (at < r.plots.items.len) : (at += 1) {
        var items: std.ArrayList(Value) = .empty;
        for (vals) |v| if (v.plot == at and !v.gathered) {
            if (v.signal.len == 0) if (v.im) |im| {
                // Two parts of a formula: a column each.
                try items.append(r.m.a, .{ .expr = v.re.s });
                try items.append(r.m.a, .{ .expr = im.s });
                continue;
            };
            try items.append(r.m.a, try r.signalOf(v) orelse continue);
        };
        if (items.items.len == 0) continue;
        const st = r.plots.items[at].st orelse return r.m.fail("no analysis gives it", .{});
        var c = try cardOf(r, .print, "signals", .{ .list = items.items });
        try c.set(r.m.a, schema.slot(.print, "style"), .{ .atom = "print" });
        try c.set(r.m.a, schema.slot(.print, "analysis"), .{ .atom = @tagName(st.kind) });
        try r.card(c);
    }
}

/// `write file v(a) gain`, `wrdata file v(a)`: as printed. Without a name
/// (`whole`) or with `all` the file holds all there is.
fn write(r: *Run, args: []const u8, whole: bool) Error!void {
    const end = std.mem.indexOfAny(u8, args, " \t") orelse args.len;
    const what = std.mem.trim(u8, args[end..], " \t");
    r.report.add(.info, .oneway, r.line, "the file '{s}' is not written: {s} writes its " ++
        "results to the one its command names, and what the file holds is among them", .{
        args[0..end], r.to.name,
    });
    if (what.len == 0 and !whole) return r.m.fail("it names nothing", .{});
    if (what.len == 0 or std.ascii.endsWithIgnoreCase(what, "all")) return everything(r);
    return print(r, what);
}

/// Every vector of the result: the simulator's own are there, and those
/// the script made are asked for.
fn everything(r: *Run) Error!void {
    _ = try r.analysis();
    var vals: std.ArrayList(Val) = .empty;
    for (r.lets.items, 0..) |*l, k| {
        var it = r.plot().names.valueIterator();
        while (it.next()) |n| if (n.let == k) {
            const v = n.val orelse return r.m.fail("{s}", .{n.why});
            if (v.level != .wave) continue;
            l.used = true;
            try vals.append(r.m.a, v);
        };
    }
    return asked(r, vals.items);
}

/// `save all out v1#branch @m1[gm]`, before the analysis it is for.
fn save(r: *Run, args: []const u8) Error!void {
    const c = try cardOf(r, .save, "signals", try recorded(r, args));
    try r.net.save(r.m.a, &c);
    try r.card(c);
}

/// A `.save` or a `.print` of the netlist that its rules leave unread for a
/// bare name in it (`.print tran out`), by the names a script has; a `.title`
/// as a comment; the `ac=1` of a source as its magnitude.
pub fn ofNetlist(r: *Run, st: *const Stmt) Allocator.Error!Stmt {
    if (st.kind == .vsource or st.kind == .isource) return withMagnitude(r, st);
    if (st.kind != .@"opaque" or st.raw.len < 2 or st.raw[0] != '.') return st.*;
    const end = std.mem.indexOfAny(u8, st.raw, " \t") orelse return st.*;
    const role = Grammar.roleOf(grammar.Command, r.from.commands, st.raw[1..end]);
    var args = std.mem.trim(u8, st.raw[end..], " \t");
    r.line = st.line;
    if (role == .title) {
        r.report.add(.info, .cosmetic, st.line, "'{s}' is a comment: {s} takes the title of a " ++
            "netlist from its first line", .{ st.raw, r.to.name });
        return .{ .kind = .comment, .raw = st.raw, .line = st.line };
    }
    if (role == .print) {
        const to = std.mem.indexOfAny(u8, args, " \t") orelse return st.*;
        const kind = schema.kindFromName(args[0..to]) orelse return st.*;
        if (!schema.runs(kind)) return st.*;
        const items = recorded(r, args[to..]) catch return st.*;
        var c = try cardOf(r, .print, "signals", items);
        try c.set(r.m.a, schema.slot(.print, "style"), .{ .atom = "print" });
        try c.set(r.m.a, schema.slot(.print, "analysis"), .{ .atom = @tagName(kind) });
        return c;
    }
    if (role != .save) return st.*;
    args = st.raw[end..];
    return cardOf(r, .save, "signals", recorded(r, args) catch return st.*);
}

fn withMagnitude(r: *Run, st: *const Stmt) Allocator.Error!Stmt {
    const ps = st.get("params");
    if (st.get("acmag") != .none or ps != .params) return st.*;
    const at = for (ps.params, 0..) |p, i| {
        if (std.ascii.eqlIgnoreCase(p.key, "ac")) break i;
    } else return st.*;
    var c = st.*;
    c.bound = (try r.m.a.dupe(Value, st.values())).ptr;
    const rest = try std.mem.concat(r.m.a, ir.Param, &.{ ps.params[0..at], ps.params[at + 1 ..] });
    try c.set(r.m.a, schema.slotOf(st.kind, "params").?, .{ .params = rest });
    try c.set(r.m.a, schema.slotOf(st.kind, "acmag").?, ps.params[at].val);
    return c;
}

/// The names of `args` as the slot of a `.save` holds them.
fn recorded(r: *Run, args: []const u8) Error!Value {
    const a = r.m.a;
    var items: std.ArrayList(Value) = .empty;
    // The names are of an analysis still to come: any one's.
    const before = r.cur;
    defer r.cur = before;
    try r.plots.append(a, .{ .name = "", .st = &any_analysis });
    defer _ = r.plots.pop();
    r.cur = @intCast(r.plots.items.len - 1);
    const sc = r.scope();
    var p: formula.Parser = .{ .m = &r.m, .g = r.from, .scope = &sc, .text = args };
    while (!p.done()) {
        if (p.isWord("all")) {
            _ = p.takeWord();
            try items.append(a, .{ .atom = "all" });
            continue;
        }
        // A node may be called by digits alone.
        if (p.digits()) |n| {
            try items.append(a, .{ .atom = try std.fmt.allocPrint(a, "v({s})", .{n}) });
            continue;
        }
        // A noise is saved by the names of its columns.
        const from = p.at;
        if (p.takeWord()) |w| if (std.ascii.startsWithIgnoreCase(w, "onoise") or
            std.ascii.startsWithIgnoreCase(w, "inoise"))
        {
            try items.append(a, .{ .atom = try std.fmt.allocPrint(a, "col({s})", .{w}) });
            continue;
        };
        p.at = from;
        const v = try p.next(false);
        if (v.signal.len == 0) return r.m.fail("it wants a name", .{});
        try items.append(a, .{ .atom = v.signal });
    }
    return .{ .list = items.items };
}

const any_analysis: Stmt = .{ .kind = .op };

/// A measurement of a kind of analysis the netlist has twice: every one of
/// them would be measured.
fn ambiguous(r: *Run) Allocator.Error!void {
    for (r.cards.items) |*c| {
        if (c.kind != .measure or c.get("analysis") != .atom) continue;
        var n: usize = 0;
        for (r.net.analyses.items) |own|
            n += @intFromBool(std.mem.eql(u8, @tagName(own.kind), c.get("analysis").atom));
        for (r.cards.items) |*own| n += @intFromBool(schema.runs(own.kind) and
            std.mem.eql(u8, @tagName(own.kind), c.get("analysis").atom));
        if (n < 2) continue;
        r.line = c.line;
        r.report.add(.@"error", .unsupported, c.line, "measure: '{s}' is of one {s} of the " ++
            "script, and {s} measures each of the {d} there are", .{
            if (c.get("name") == .atom) c.get("name").atom else "",
            c.get("analysis").atom,
            r.to.name,
            n,
        });
    }
}

/// `text` with its `$x`, `$&v` and `${x}` written out; itself without one.
pub fn expanded(r: *Run, text: []const u8) Error![]const u8 {
    const a = r.m.a;
    if (std.mem.indexOfScalar(u8, text, '$') == null) return text;
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < text.len) {
        if (text[i] != '$') {
            try out.append(a, text[i]);
            i += 1;
            continue;
        }
        i += 1;
        const mark: u8 = if (i < text.len and (text[i] == '&' or text[i] == '?')) text[i] else 0;
        i += @intFromBool(mark != 0);
        const braced = i < text.len and text[i] == '{';
        i += @intFromBool(braced);
        const from = i;
        while (i < text.len and (std.ascii.isAlphanumeric(text[i]) or text[i] == '_' or
            (mark == '&' and text[i] == '.'))) i += 1;
        const name = text[from..i];
        if (braced and i < text.len and text[i] == '}') i += 1;
        switch (mark) {
            '&' => {
                const v = try r.eval(name, false);
                for (v.items) |x| try out.print(a, "{s} ", .{x.re.s});
                if (v.items.len > 0) continue;
                if (v.level == .wave or v.axis) return r.m.fail("'$&{s}' is a curve", .{name});
                const plain = v.re.num != null or v.re.p == .atom;
                try out.print(a, "{s}{s}{s}", .{
                    if (plain) "" else "{", v.re.s, if (plain) "" else "}",
                });
            },
            '?' => try out.append(a, if (r.vars.contains(name) or isBatch(name)) '1' else '0'),
            else => if (std.ascii.eqlIgnoreCase(name, "curplot")) {
                try out.appendSlice(a, r.plot().name);
            } else {
                const v = r.vars.get(name) orelse
                    return r.m.fail("the script sets no variable '{s}'", .{name});
                if (v.kept) |k| r.settings.items[k].used = true;
                try out.appendSlice(a, v.text);
            },
        }
    }
    return out.items;
}

/// A card translated is one that is run, without a hand at the keys.
fn isBatch(name: []const u8) bool {
    return std.ascii.eqlIgnoreCase(name, "batchmode");
}

/// What is printed, without the file it goes to (`> file`).
fn cut(args: []const u8) []const u8 {
    const end = std.mem.indexOf(u8, args, " >") orelse args.len;
    return std.mem.trim(u8, args[0..end], " \t");
}

fn cardOf(
    r: *Run,
    comptime kind: schema.Kind,
    comptime slot: []const u8,
    v: Value,
) Allocator.Error!Stmt {
    var c = try ir.newStmt(r.m.a, kind, r.line);
    try c.set(r.m.a, schema.slot(kind, slot), v);
    return c;
}

/// A statement of the script as its line was.
fn saidOf(r: *Run, st: *const Stmt) Allocator.Error![]const u8 {
    if (st.kind != .simctl) {
        const name = st.get("name");
        return std.fmt.allocPrint(r.m.a, "{t}{s}{s}", .{
            st.kind, if (name == .atom) " " else "", if (name == .atom) name.atom else "",
        });
    }
    const cmd, const args = commandOf(st);
    return std.fmt.allocPrint(r.m.a, "{s}{s}{s}", .{ cmd, if (args.len > 0) " " else "", args });
}
