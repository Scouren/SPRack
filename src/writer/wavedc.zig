//! What a source with a waveform is worth in an analysis without time (an
//! operating point, a DC sweep, the point an AC is taken around): its DC
//! value, and without one the waveform's start, or 0, or the start whatever
//! its DC value says (`wavedc` of the grammars). Where the target means
//! another by the same line, the value is written out, or the waveform is
//! switched off for those analyses.

const std = @import("std");
const grammar = @import("grammar");
const schema = @import("schema");
const dialects = @import("dialects");
const ir = @import("ir");
const initial = @import("initial.zig");
const tables = @import("tables.zig");
const Allocator = std.mem.Allocator;
const Grammar = grammar.Grammar;
const Stmt = ir.Stmt;
const Value = ir.Value;

/// `from` null: a netlist of no dialect, whose sources start as their
/// waveforms do.
pub fn apply(
    a: Allocator,
    from: ?*const Grammar,
    to: *const Grammar,
    runs: *const initial.Runs,
    stmts: []const Stmt,
    report: *ir.Report,
) Allocator.Error![]const Stmt {
    const was = if (from) |f| f.wave_dc orelse return stmts else start_first;
    const is = to.wave_dc orelse return stmts;
    if (was.how == is.how or !hasStatic(runs)) return stmts;
    // A file with no analysis is of a netlist that has them elsewhere.
    const apart = runs.kinds.count() == 0;
    var p: Pass = .{ .a = a, .was = was, .is = is, .top = stmts, .apart = apart, .report = report };
    const own = if (was.how == .ignored) try p.folded(from.?) else stmts;
    const out = try p.written(own, true);
    if (p.switched.items.len == 0) return out;
    return around(a, to, is, out, p.switched.items);
}

/// The statements of a netlist of `dialect` as `apply` leaves them for `to`.
pub fn meant(
    a: Allocator,
    to: *const Grammar,
    dialect: []const u8,
    stmts: []const Stmt,
) Allocator.Error![]const Stmt {
    if (std.mem.eql(u8, dialect, to.name)) return stmts;
    var runs: initial.Runs = .{};
    runs.add(stmts);
    var report: ir.Report = .{ .arena = a, .mute = true };
    return apply(a, dialects.find(dialect), to, &runs, stmts, &report);
}

// ---- private ----

const start_first: grammar.WaveDc = .{ .how = .start, .why = "" };

const Pass = struct {
    a: Allocator,
    was: grammar.WaveDc,
    is: grammar.WaveDc,
    top: []const Stmt,
    /// The analyses are in another file.
    apart: bool,
    report: *ir.Report,
    /// The sources whose waveform the target is to switch off.
    switched: std.ArrayList(Stmt) = .empty,
    /// The sources the netlist itself switches so, which leaves their DC
    /// value what it is elsewhere.
    held: ir.CaselessSet = .empty,

    /// The statements without the commands that do what `around` writes.
    fn folded(p: *Pass, from: *const Grammar) Allocator.Error![]const Stmt {
        const cmd = p.was.command;
        for (p.top) |*st| {
            if (isCommand(st, cmd)) break;
        } else return p.top;
        var drop: std.ArrayList(usize) = .empty;
        for (p.top) |*src| {
            if (!hasWave(src) or src.get("name") != .atom) continue;
            const off = try commandArgs(p.a, from, p.was, src, false);
            const on = try commandArgs(p.a, from, p.was, src, true);
            const before = drop.items.len;
            var waves = true;
            const as_given = for (p.top, 0..) |*st, i| {
                if (isCommand(st, cmd)) {
                    const text = st.get("args").atom;
                    const to_off = std.mem.eql(u8, text, off);
                    if (!to_off and !std.mem.eql(u8, text, on)) continue;
                    waves = !to_off;
                    try drop.append(p.a, i);
                } else if (schema.runs(st.kind) and isStatic(st.kind) == waves) break false;
            } else true;
            if (as_given and drop.items.len > before) {
                try p.held.put(p.a, src.get("name").atom, {});
            } else drop.shrinkRetainingCapacity(before);
        }
        std.mem.sort(usize, drop.items, {}, std.sort.asc(usize));
        var out: std.ArrayList(Stmt) = .empty;
        var next: usize = 0;
        for (p.top, 0..) |st, i| {
            if (next < drop.items.len and drop.items[next] == i) {
                next += 1;
            } else try out.append(p.a, st);
        }
        return out.items;
    }

    /// The sources with the DC value they are worth said; those whose
    /// waveform the target would look at instead go in `switched`.
    // Recursion: bounded by the nesting of blocks, ir.max_depth
    fn written(p: *Pass, stmts: []const Stmt, at_top: bool) Allocator.Error![]const Stmt {
        const out = try p.a.dupe(Stmt, stmts);
        for (out) |*st| {
            if (st.body.len > 0) st.body = @constCast(try p.written(st.body, false));
            if (!hasWave(st)) continue;
            const start = startOf(st);
            const given = st.get("dc");
            const name = st.get("name");
            const held = at_top and name == .atom and p.held.contains(name.atom);
            // What the netlist's simulator takes it for.
            const worth = switch (p.was.how) {
                .ignored => if (!held) start else if (given == .none) zero else given,
                .start => if (given == .none) start else given,
                .zero => if (given == .none) zero else given,
            };
            if (worth == .none) continue;
            const theirs = switch (p.is.how) {
                .ignored => start,
                .start => if (given == .none) start else given,
                .zero => if (given == .none) zero else given,
            };
            const swept = p.is.how == .ignored and at_top and isSwept(p.top, name);
            if (theirs.eql(worth) and !swept) continue;
            try st.own(p.a);
            try st.set(p.a, schema.slotOf(st.kind, "dc").?, worth);
            if (!theirs.eql(worth)) p.report.add(.info, .cosmetic, st.line, "{s}.dc: {s}; what " ++
                "the netlist's simulator takes it for without time is written out", .{
                @tagName(st.kind), p.is.why,
            });
            if (p.is.how != .ignored) continue;
            if (at_top and !p.apart) {
                try p.switched.append(p.a, st.*);
            } else p.report.add(.warning, .caveat, st.line, "{s}.dc: {s}; one in a " ++
                "subcircuit, or in a file without the analyses, is not switched to its dc", .{
                @tagName(st.kind), p.is.why,
            });
        }
        return out;
    }
};

const zero: Value = .{ .num = .init("0", 0) };

fn hasWave(st: *const Stmt) bool {
    return (st.kind == .vsource or st.kind == .isource) and st.get("wave") == .atom;
}

fn isCommand(st: *const Stmt, cmd: []const u8) bool {
    if (st.kind != .simctl or st.get("args") != .atom or st.get("cmd") != .atom) return false;
    return std.mem.eql(u8, st.get("cmd").atom, cmd);
}

/// An analysis that looks at no waveform.
fn isStatic(kind: ir.Kind) bool {
    return switch (kind) {
        .op, .dc, .ac, .noise, .tf, .pz, .sens, .disto, .sp, .stb, .xf, .dcmatch => true,
        else => false,
    };
}

fn hasStatic(runs: *const initial.Runs) bool {
    if (runs.kinds.count() == 0) return true;
    var it = runs.kinds.iterator();
    while (it.next()) |k| if (isStatic(k)) return true;
    return false;
}

/// The value at the start of the waveform, where it is a number of the line.
fn startOf(st: *const Stmt) Value {
    const wave = st.get("wave").atom;
    if (std.mem.eql(u8, wave, "pulse") or std.mem.eql(u8, wave, "exp")) return st.get("val0");
    if (std.mem.eql(u8, wave, "sine")) {
        const phase = st.get("sphase");
        const flat = phase == .none or (phase == .num and phase.num.toFloat() == 0);
        return if (flat) st.get("sinedc") else .none;
    }
    if (std.mem.eql(u8, wave, "pwl")) {
        const points = st.get("pwl");
        if (points == .list and points.list.len > 1) return points.list[1];
    }
    return .none;
}

fn isSwept(stmts: []const Stmt, name: Value) bool {
    if (name != .atom) return false;
    for (stmts) |*s| if (s.kind == .dc) for ([_]Value{ s.get("src"), s.get("src2") }) |v| {
        if (v == .atom and std.ascii.eqlIgnoreCase(v.atom, name.atom)) return true;
    };
    return false;
}

/// A command that switches the waveforms off before the first analysis that
/// is to take the DC value, and on before the next that is not.
fn around(
    a: Allocator,
    g: *const Grammar,
    is: grammar.WaveDc,
    stmts: []const Stmt,
    sources: []const Stmt,
) Allocator.Error![]const Stmt {
    var out: std.ArrayList(Stmt) = .empty;
    var waves = true;
    for (stmts) |*st| {
        const static = isStatic(st.kind);
        if (schema.runs(st.kind) and static == waves) {
            waves = !static;
            for (sources) |*src| try out.append(a, try command(a, g, is, src, waves, st.line));
        }
        try out.append(a, st.*);
    }
    return out.items;
}

fn command(
    a: Allocator,
    g: *const Grammar,
    is: grammar.WaveDc,
    src: *const Stmt,
    on: bool,
    line: u32,
) Allocator.Error!Stmt {
    var st = try ir.newStmt(a, .simctl, line);
    // The target's own command, not one of the netlist's.
    if (try dialects.intern(g.name)) |id| st.dialect = id;
    try st.set(a, schema.slot(.simctl, "cmd"), .{ .atom = is.command });
    try st.set(a, schema.slot(.simctl, "args"), .{ .atom = try commandArgs(a, g, is, src, on) });
    return st;
}

/// The command's text: `src` with its waveform `on`, or its DC value alone.
fn commandArgs(
    a: Allocator,
    g: *const Grammar,
    how: grammar.WaveDc,
    src: *const Stmt,
    on: bool,
) Allocator.Error![]const u8 {
    const wave = src.get("wave").atom;
    const form = form: {
        if (!on) break :form "dc";
        const table = g.enumOf(src.kind, schema.slotOf(src.kind, "wave").?) orelse break :form wave;
        for (table.pairs) |p| if (std.mem.eql(u8, p.canon, wave)) break :form p.spelling;
        break :form wave;
    };
    const vars = [_][2][]const u8{ .{ "{name}", src.get("name").atom }, .{ "{wave}", form } };
    return tables.filled(a, how.args, &vars);
}
