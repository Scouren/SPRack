//! What the engine's tests share: sample netlists, translations checked for what must
//! always hold, and looks into a report.

const std = @import("std");
const sprack = @import("sprack");
const testing = std.testing;
const ir = sprack.ir;
const schema = sprack.schema;
const Arena = std.heap.ArenaAllocator;

pub const dialects = [_][]const u8{ "ngspice", "hspice", "spectre", "vacask", "xyce", "ltspice", "espice", "pspice", "cdl" };

/// Dialects only written, never read (structural Verilog): tested by what
/// they write.
pub const outputs = [_][]const u8{"verilog"};

pub const core_ngspice =
    \\Core test circuit
    \\* comment line
    \\.param rload=2k cval=10p
    \\.subckt rcdiv in out vss r1=1k r2=1k
    \\R1 in out {r1}
    \\R2 out vss {r2}
    \\C1 out vss 1.5p
    \\.ends rcdiv
    \\V1 in 0 DC 1 AC 1 PULSE(0 1.8 1n 100p 100p 5n 10n)
    \\I1 0 out DC 1M $ one milliamp, not one megaamp
    \\X1 in out 0 rcdiv
    \\+ r1=1MEG r2={rload*2}
    \\Cl out 0 {cval}
    \\Ll out 0 10n
    \\.op
    \\.dc V1 0 1.8 0.1
    \\.ac dec 10 1 1G
    \\.tran 10p 20n
    \\.noise v(out) V1 dec 10 1k 1MEG
    \\.end
;

pub const core_hspice =
    \\Core test circuit
    \\.param rload=2k cval=10p
    \\.subckt rcdiv in out vss r1=1k r2=1k
    \\R1 in out 'r1'
    \\R2 out vss r2           $ a bare identifier is a value in HSPICE
    \\C1 out vss 1.5p
    \\.ends rcdiv
    \\V1 in 0 DC 1 AC 1 PULSE(0 1.8 1n 100p 100p 5n 10n)
    \\I1 0 out DC 1M
    \\X1 in out 0 rcdiv r1=1X r2='rload*2'
    \\Cl out 0 cval
    \\Ll out 0 10n
    \\.op
    \\.dc V1 0 1.8 0.1
    \\.ac dec 10 1 1G
    \\.tran 10p 20n
    \\.end
;

pub const core_xyce =
    \\Core test circuit
    \\.param rload=2k cval=10p
    \\.subckt rcdiv in out vss PARAMS: r1=1k r2=1k
    \\R1 in out {r1}
    \\R2 out vss {r2}
    \\C1 out vss 1.5p
    \\.ends rcdiv
    \\V1 in 0 DC 1 AC 1 PULSE(0 1.8 1n 100p 100p 5n 10n)
    \\I1 0 out DC 1M ; one milliamp
    \\X1 in out 0 rcdiv PARAMS: r1=1MEG r2={rload*2}
    \\Cl out 0 {cval}
    \\Ll out 0 10n
    \\.op
    \\.dc V1 0 1.8 0.1
    \\.ac dec 10 1 1G
    \\.tran 10p 20n
    \\.noise v(out) V1 dec 10 1k 1MEG
    \\.end
;

pub const core_spectre =
    \\// Core test circuit
    \\simulator lang=spectre
    \\global 0
    \\parameters rload=2k cval=10p
    \\subckt rcdiv (in out vss)
    \\parameters r1=1k r2=1k
    \\    r1 (in out) resistor r=r1
    \\    r2 (out vss) resistor r=r2
    \\    c1 (out vss) capacitor c=1.5p
    \\ends rcdiv
    \\v1 (in 0) vsource dc=1 mag=1 type=pulse val0=0 val1=1.8 delay=1n \
    \\    rise=100p fall=100p width=5n period=10n
    \\i1 (0 out) isource dc=1m  // one milliamp
    \\x1 (in out 0) rcdiv r1=1M r2=rload*2
    \\cl (out 0) capacitor c=cval
    \\ll (out 0) inductor l=10n
    \\op1 dc
    \\dc1 dc dev=v1 param=dc start=0 stop=1.8 step=0.1
    \\ac1 ac start=1 stop=1G dec=10
    \\tran1 tran step=10p stop=20n
    \\noise1 (out 0) noise iprobe=v1 start=1k stop=1M dec=10
;

pub const core_vacask =
    \\Core test circuit
    \\ground 0
    \\load "spice/resistor.osdi"
    \\load "spice/capacitor.osdi"
    \\load "spice/inductor.osdi"
    \\model resistor sp_resistor
    \\model capacitor sp_capacitor
    \\model inductor sp_inductor
    \\model vsource vsource
    \\model isource isource
    \\parameters rload=2k cval=10p
    \\subckt rcdiv(in out vss)
    \\  parameters r1=1k r2=1k
    \\  r1 (in out) resistor r=r1
    \\  r2 (out vss) resistor r=r2
    \\  c1 (out vss) capacitor c=1.5p
    \\ends
    \\v1 (in 0) vsource dc=1 mag=1 type="pulse" val0=0 val1=1.8 delay=1n \
    \\   rise=100p fall=100p width=5n period=10n
    \\i1 (0 out) isource dc=1m
    \\x1 (in out 0) rcdiv r1=1M r2=rload*2
    \\cl (out 0) capacitor c=cval
    \\ll (out 0) inductor l=10n
    \\control
    \\  analysis op1 op
    \\  sweep s1 instance="v1" parameter="dc" from=0 to=1.8 step=0.1
    \\  analysis dc1 op
    \\  analysis ac1 ac from=1 to=1G mode="dec" points=10
    \\  analysis tran1 tran step=10p stop=20n
    \\  analysis noise1 noise out="out" in="v1" from=1k to=1M mode="dec" points=10
    \\endc
;

pub const core_ltspice =
    \\Core test circuit
    \\* comment line
    \\.param rload=2k cval=10p
    \\.subckt rcdiv in out vss r1=1k r2=1k
    \\R1 in out {r1}
    \\R2 out vss {r2}
    \\C1 out vss 1.5p
    \\.ends rcdiv
    \\V1 in 0 DC 1 PULSE(0 1.8 1n 100p 100p 5n 10n) AC 1
    \\I1 0 out DC 1M ; one milliamp
    \\X1 in out 0 rcdiv params:
    \\+ r1=1MEG r2={rload*2}
    \\Cl out 0 {cval}
    \\Ll out 0 10n
    \\.op
    \\.dc V1 0 1.8 0.1
    \\.ac dec 10 1 1G
    \\.tran 10p 20n
    \\.noise V(out) V1 dec 10 1k 1MEG
    \\.end
;

pub const core_espice =
    \\Core test circuit
    \\# comment line
    \\.param rload=2k cval=10p
    \\.subckt rcdiv in out vss r1=1k r2=1k
    \\R1 in out r1 $ a bare name is a parameter
    \\R2 out vss {r2}
    \\C1 out vss 1.5p
    \\.ends
    \\V1 in 0 dc 1 ac 1 pulse(0 1.8 1n 100p 100p 5n 10n)
    \\I1 0 out 1m ; one milliamp
    \\X1 in out 0 rcdiv r1=1meg r2='rload*2'
    \\Cl out 0 {cval}
    \\Ll out 0 10n
    \\.op
    \\.dc V1 0 1.8 0.1
    \\.ac dec 10 1 1g
    \\.tran 10p 20n
    \\.noise v(out) V1 dec 10 1k 1meg
    \\.end
;

pub const core_pspice =
    \\Core test circuit
    \\* comment line
    \\.param rload=2k cval=10p
    \\.subckt rcdiv in out vss params: r1=1k r2=1k
    \\R1 in out {r1}
    \\R2 out vss {r2}
    \\C1 out vss 1.5p
    \\.ends rcdiv
    \\V1 in 0 DC 1 AC 1 PULSE(0 1.8 1n 100p 100p 5n 10n)
    \\I1 0 out DC 1M ; one milliamp
    \\X1 in out 0 rcdiv params:
    \\+ r1=1MEG r2={rload*2}
    \\Cl out 0 {cval}
    \\Ll out 0 10n
    \\.op
    \\.dc V1 0 1.8 0.1
    \\.ac dec 10 1 1G
    \\.tran 10p 20n
    \\.noise V(out) V1
    \\.end
;

// CDL is connectivity only: the circuit without its sources and analyses.
pub const core_cdl =
    \\* Core test circuit
    \\.PARAM rload=2k cval=10p
    \\.SUBCKT rcdiv in out vss r1=1k r2=1k
    \\R1 in out r1
    \\R2 out vss r2 $ a bare identifier is a value
    \\C1 out vss 1.5p
    \\.ENDS rcdiv
    \\V1 in 0 DC 1 $ a bench's sources, their DC value only
    \\I1 0 out DC 1m
    \\X1 in out 0 / rcdiv r1=1MEG r2='rload*2'
    \\Cl out 0 cval
    \\Ll out 0 10n
    \\.END
;

pub fn sample(name: []const u8) []const u8 {
    if (std.mem.eql(u8, name, "ngspice")) return core_ngspice;
    if (std.mem.eql(u8, name, "ltspice")) return core_ltspice;
    if (std.mem.eql(u8, name, "espice")) return core_espice;
    if (std.mem.eql(u8, name, "pspice")) return core_pspice;
    if (std.mem.eql(u8, name, "cdl")) return core_cdl;
    if (std.mem.eql(u8, name, "hspice")) return core_hspice;
    if (std.mem.eql(u8, name, "xyce")) return core_xyce;
    if (std.mem.eql(u8, name, "spectre")) return core_spectre;
    return core_vacask;
}

/// Differences that are spelling, not meaning: analysis labels (SPICE has
/// none), and a noise reference node of ground (implicit where omitted).
/// `drop_noise` removes noise analyses, which the HSPICE grammar cannot say.
pub fn normalize(arena: std.mem.Allocator, nl: ir.Netlist, drop_noise: bool) !ir.Netlist {
    var out: std.ArrayList(ir.Stmt) = .empty;
    for (nl.stmts) |s| {
        if (drop_noise and s.kind == .noise) continue;
        var c = s;
        try c.own(arena);
        if (schema.info(s.kind).class == .analysis) try c.set(arena, schema.slotOf(s.kind, "name").?, .none);
        if (s.kind == .noise) {
            const ri = schema.slot(.noise, "ref");
            if (c.at(ri) == .atom and std.mem.eql(u8, c.at(ri).atom, "0")) try c.set(arena, ri, .none);
        }
        try out.append(arena, c);
    }
    return .{ .title = nl.title, .dialect = nl.dialect, .stmts = out.items };
}

pub fn readAs(arena: std.mem.Allocator, dialect: []const u8, text: []const u8, report: *ir.Report) !ir.Netlist {
    return sprack.read(arena, sprack.find(dialect).?, text, report);
}

pub fn writeAs(arena: std.mem.Allocator, dialect: []const u8, nl: *const ir.Netlist, report: *ir.Report) ![]const u8 {
    var aw: std.Io.Writer.Allocating = .init(arena);
    try sprack.write(arena, sprack.find(dialect).?, &aw.writer, nl, report);
    return aw.written();
}

pub fn has(text: []const u8, needle: []const u8) !void {
    if (std.mem.indexOf(u8, text, needle) == null) {
        std.debug.print("\n--- expected to find:\n{s}\n--- in:\n{s}\n", .{ needle, text });
        return error.TestExpectedText;
    }
}

pub fn reported(report: *const ir.Report, sev: ir.Severity, needle: []const u8) !void {
    if (!report.contains(sev, needle)) {
        std.debug.print("\n--- expected a report entry ({s}) containing:\n{s}\n--- report:\n", .{ @tagName(sev), needle });
        dumpReport(report);
        return error.TestExpectedReport;
    }
}

pub fn clean(report: *const ir.Report) !void {
    if (report.count(.@"error") != 0) {
        dumpReport(report);
        return error.TestUnexpectedErrors;
    }
}

/// Translate, and check what must hold for every translation (`invariants`).
/// Nearly every test below goes through here, so each example in this file
/// is also a test of those.
pub fn tr(a: std.mem.Allocator, from: []const u8, to: []const u8, src: []const u8, report: *ir.Report) ![]const u8 {
    return trx(a, from, to, src, report, .{});
}

pub fn trx(a: std.mem.Allocator, from: []const u8, to: []const u8, src: []const u8, report: *ir.Report, skip: Skip) ![]const u8 {
    const out = try sprack.translateAlloc(a, from, to, src, report);
    try invariants(a, from, to, src, out, skip);
    return out;
}

pub const Skip = struct {
    /// The target reads the output as other statements than the source's
    /// and no report entry says so. Each use says why that is known.
    silent: bool = false,
};

/// Report entries that explain a translation not reading back the same.
pub fn excuses(r: *const ir.Report) usize {
    var n: usize = 0;
    inline for (.{ .untranslated, .unsupported, .loss, .synthesized, .invalid, .ambiguous, .oneway, .rename }) |c| n += r.countCode(c);
    return n;
}

pub fn jsonOf(a: std.mem.Allocator, nl: *const ir.Netlist) ![]const u8 {
    var j: std.Io.Writer.Allocating = .init(a);
    try sprack.json.writeNetlist(&j.writer, nl);
    return j.written();
}

pub var loaded_arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);

pub var loaded_grammars: [dialects.len + outputs.len]?*const sprack.Grammar = @splat(null);

/// The dialect's grammar file compiled now, at run time, once per process.
pub fn loadedGrammar(name: []const u8) !*const sprack.Grammar {
    const i = for (dialects ++ outputs, 0..) |d, k| {
        if (std.mem.eql(u8, d, name)) break k;
    } else unreachable;
    if (loaded_grammars[i]) |g| return g;
    const la = loaded_arena.allocator();
    var diag: sprack.grammar.Diag = .{};
    // CDL is defined in HSPICE's file, structural Verilog in ngspice's.
    const file = if (std.mem.eql(u8, name, "cdl")) "hspice" else if (std.mem.eql(u8, name, "verilog")) "ngspice" else name;
    const path = try std.fmt.allocPrint(la, "grammars/{s}.spgrammar", .{file});
    var src: []const u8 = try std.Io.Dir.cwd().readFileAlloc(testing.io, path, la, .limited(1 << 20));
    if (!std.mem.eql(u8, name, file)) src = (try sprack.grammar.next(la, src)).?;
    const g = try la.create(sprack.Grammar);
    g.* = sprack.grammar.compile(la, src, path, &diag) catch |e| {
        std.debug.print("{s}\n", .{diag.msg});
        return e;
    };
    try sprack.grammar.complete(la, g, path, &diag);
    loaded_grammars[i] = g;
    return g;
}

/// A small grammar for one test, compiled now; it lives until the process ends.
pub fn tinyGrammar(comptime src: []const u8) sprack.Grammar {
    var diag: sprack.grammar.Diag = .{};
    return sprack.grammar.compile(loaded_arena.allocator(), src, "", &diag) catch |e| {
        std.debug.panic("{s}: {s}", .{ @errorName(e), diag.msg });
    };
}

/// What holds for any input at all, damaged ones included: `out` is `src`
/// read as `from` and written as `to`.
///  - Twice gives the same bytes.
///  - The JSON form is the netlist: read back it is the same JSON, and
///    writes the same output.
///  - The grammar file compiled at run time reads and writes as the one
///    compiled into the binary.
pub fn anyInput(a: std.mem.Allocator, from: []const u8, to: []const u8, src: []const u8, out: []const u8) !ir.Netlist {
    var r1: ir.Report = .init(a);
    return anyInputReport(a, from, to, src, out, &r1);
}

/// `r1` gets the report of reading and writing.
pub fn anyInputReport(a: std.mem.Allocator, from: []const u8, to: []const u8, src: []const u8, out: []const u8, r1: *ir.Report) !ir.Netlist {
    const nl = try readAs(a, from, src, r1);
    try testing.expectEqualStrings(out, try writeAs(a, to, &nl, r1));

    const json = try jsonOf(a, &nl);
    var r2: ir.Report = .init(a);
    const from_json = try sprack.json.parseNetlist(a, json, &r2);
    try testing.expectEqual(0, r2.items.items.len);
    if (std.unicode.utf8ValidateSlice(src)) {
        try testing.expectEqualStrings(json, try jsonOf(a, &from_json));
        try testing.expectEqualStrings(out, try writeAs(a, to, &from_json, &r2));
    } else {
        // A byte that is not UTF-8 comes back from the JSON as the Latin-1
        // character of its value: from there on the form is stable.
        const again = try jsonOf(a, &from_json);
        try testing.expectEqualStrings(again, try jsonOf(a, &try sprack.json.parseNetlist(a, again, &r2)));
        try testing.expectEqual(0, r2.items.items.len);
    }

    var r3: ir.Report = .init(a);
    try testing.expectEqualStrings(json, try jsonOf(a, &try sprack.read(a, try loadedGrammar(from), src, &r3)));
    var w: std.Io.Writer.Allocating = .init(a);
    try sprack.write(a, try loadedGrammar(to), &w.writer, &nl, &r3);
    try testing.expectEqualStrings(out, w.written());
    return nl;
}

pub fn invariants(a: std.mem.Allocator, from: []const u8, to: []const u8, src: []const u8, out: []const u8, skip: Skip) !void {
    errdefer std.debug.print("\n--- {s} -> {s}:\n{s}\n--- written:\n{s}\n", .{ from, to, src, out });
    var r1: ir.Report = .init(a);
    const nl = try anyInputReport(a, from, to, src, out, &r1);
    const gt = sprack.find(to).?;
    var rb: ir.Report = .init(a);
    const back = try readAs(a, to, out, &rb);
    if (!skip.silent and excuses(&r1) == 0 and !try sprack.sameTranslation(a, gt, &nl, &back)) {
        std.debug.print("\n--- source statements:\n{s}--- read back from {s}:\n{s}", .{ try jsonOf(a, &nl), to, try jsonOf(a, &back) });
        return error.TestSilentDifference;
    }
    if (r1.hasErrors()) return;
    var r2: ir.Report = .init(a);
    const again = try writeAs(a, to, &back, &r2);
    errdefer {
        std.debug.print("\n--- written again by {s}:\n{s}\n", .{ to, again });
        dumpReport(&r2);
    }
    try testing.expectEqual(0, r2.count(.@"error"));
    if (excuses(&r2) > 0) return;
    const back2 = try readAs(a, to, again, &r2);
    try testing.expect(ir.sameCircuit(&back, &back2));
}

pub fn dumpReport(report: *const ir.Report) void {
    for (report.items.items) |d| std.debug.print("  {s}: line {d}: {s}\n", .{ @tagName(d.sev), d.line, d.msg });
}

pub fn countKind(nl: ir.Netlist, kind: schema.Kind) usize {
    var n: usize = 0;
    for (nl.stmts) |s| n += @intFromBool(s.kind == kind);
    return n;
}

/// A value of the kind a slot holds, for statements made up by the tests.
pub fn sampleValue(a: std.mem.Allocator, sl: schema.Slot, n: usize) !ir.Value {
    if (sl.list) {
        var one = sl;
        one.list = false;
        return .{ .list = try a.dupe(ir.Value, &.{ try sampleValue(a, one, n), try sampleValue(a, one, n + 1) }) };
    }
    return switch (sl.ty) {
        .name => .{ .atom = "X1" },
        .node => .{ .atom = try std.fmt.allocPrint(a, "n{d}", .{n}) },
        .ident => .{ .atom = "m1" },
        .ref => .{ .atom = "V1" },
        .value => .{ .num = .init("1.5", -9) },
        .atom => .{ .atom = "a1" },
        .path => .{ .str = "lib/f.inc" },
        .text => .{ .atom = "some text" },
        .signal => .{ .atom = "v(n1)" },
        .params => .{ .params = try a.dupe(ir.Param, &.{ .{ .key = "k1", .val = .{ .num = .init("1", 3) } }, .{ .key = "k2", .val = .{ .expr = "2*k1" } }, .{ .key = "flag", .val = .none } }) },
    };
}

/// A statement of `kind` with every slot given (`only` null), or with its
/// name and one slot.
pub fn sampleStmt(a: std.mem.Allocator, kind: schema.Kind, only: ?usize) !ir.Stmt {
    var st = try ir.newStmt(a, kind, 1);
    for (schema.info(kind).slots, 0..) |sl, i| {
        if (only == null or only.? == i or sl.ty == .name) try st.set(a, i, try sampleValue(a, sl, i));
    }
    return st;
}

/// How many report entries the translation of `src` gave.
pub fn translateOnce(gpa: std.mem.Allocator, from: []const u8, to: []const u8, src: []const u8) !usize {
    var arena_state: Arena = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var report: ir.Report = .init(a);
    _ = try sprack.translateAlloc(a, from, to, src, &report);
    return report.items.items.len;
}

/// The samples spell names the way each dialect's users do (`R1` in SPICE,
/// `r1` in Spectre). Spelling is preserved, so compare without it.
pub fn lowerNames(arena: std.mem.Allocator, stmts: []ir.Stmt) !void {
    for (stmts) |*st| {
        for (st.values()) |*v| v.* = try lowerValue(arena, v.*);
        try lowerNames(arena, st.body);
    }
}

pub fn lowerValue(arena: std.mem.Allocator, v: ir.Value) !ir.Value {
    return switch (v) {
        .atom => |x| .{ .atom = try std.ascii.allocLowerString(arena, x) },
        .expr => |x| .{ .expr = try std.ascii.allocLowerString(arena, x) },
        .list => |items| blk: {
            const out = try arena.alloc(ir.Value, items.len);
            for (items, 0..) |it, i| out[i] = try lowerValue(arena, it);
            break :blk .{ .list = out };
        },
        .params => |ps| blk: {
            const out = try arena.dupe(ir.Param, ps);
            for (out) |*q| q.val = try lowerValue(arena, q.val);
            break :blk .{ .params = out };
        },
        else => v,
    };
}

pub fn withoutNoise(arena: std.mem.Allocator, nl: ir.Netlist) !ir.Netlist {
    var out: std.ArrayList(ir.Stmt) = .empty;
    for (nl.stmts) |s| if (s.kind != .noise and s.kind != .comment) try out.append(arena, s);
    return .{ .title = nl.title, .dialect = nl.dialect, .stmts = out.items };
}

/// The statements `g` has a form for: what a netlist-only dialect (CDL)
/// keeps of a simulation deck.
pub fn writableIn(arena: std.mem.Allocator, nl: ir.Netlist, g: *const sprack.Grammar) !ir.Netlist {
    var out: std.ArrayList(ir.Stmt) = .empty;
    for (nl.stmts) |s| if (s.kind == .comment or g.canWrite(s.kind)) try out.append(arena, s);
    const kept: ir.Netlist = .{ .title = nl.title, .dialect = nl.dialect, .stmts = out.items };
    return sprack.withoutInert(arena, g, &kept);
}

pub fn droppedIn(nl: ir.Netlist, g: *const sprack.Grammar) usize {
    var n: usize = 0;
    for (nl.stmts) |s| n += @intFromBool(s.kind != .comment and !g.canWrite(s.kind));
    return n;
}

/// `src` read as `from`, through the JSON the Python package uses, then
/// written as `to`.
pub fn viaJson(a: std.mem.Allocator, from: []const u8, to: []const u8, src: []const u8, report: *ir.Report) ![]const u8 {
    const nl = try readAs(a, from, src, report);
    var j: std.Io.Writer.Allocating = .init(a);
    try sprack.json.writeNetlist(&j.writer, &nl);
    const back = try sprack.json.parseNetlist(a, j.written(), report);
    return writeAs(a, to, &back, report);
}

pub fn fuzzOne(_: void, smith: *std.testing.Smith) anyerror!void {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    // Up to 64 KiB, so repetition and nesting are reachable (issue 64).
    const buf = try a.alloc(u8, 64 << 10);
    const n = smith.slice(buf);
    for (dialects) |from| {
        var report: ir.Report = .init(a);
        const nl = try readAs(a, from, buf[0..n], &report);
        for (dialects) |to| _ = try writeAs(a, to, &nl, &report);
    }
    // No crash is the least of it: one pair, chosen by the input, must
    // also keep what holds for any input.
    if (n < 2) return;
    const from = dialects[buf[0] % dialects.len];
    const to = dialects[buf[1] % dialects.len];
    var report: ir.Report = .init(a);
    _ = try anyInput(a, from, to, buf[0..n], try tr0(a, from, to, buf[0..n], &report));
}

/// Translate, with no checks: for input that is not a valid netlist.
pub fn tr0(a: std.mem.Allocator, from: []const u8, to: []const u8, src: []const u8, report: *ir.Report) ![]const u8 {
    return sprack.translateAlloc(a, from, to, src, report);
}

/// Any bytes as the JSON form: read, then written in every dialect.
pub fn fuzzJson(_: void, smith: *std.testing.Smith) anyerror!void {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const buf = try a.alloc(u8, 64 << 10);
    const n = smith.slice(buf);
    var report: ir.Report = .init(a);
    const nl = (try sprack.json.parseDocument(a, buf[0..n], &report)) orelse return;
    for (dialects) |to| _ = try writeAs(a, to, &nl, &report);
}

/// Any bytes as a grammar file: compiled, and where it compiles, a sample
/// read and written with it.
pub fn fuzzGrammar(_: void, smith: *std.testing.Smith) anyerror!void {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const buf = try a.alloc(u8, 16 << 10);
    const n = smith.slice(buf);
    var diag: sprack.grammar.Diag = .{};
    const g = sprack.grammar.compile(a, buf[0..n], "fuzz.spgrammar", &diag) catch return;
    var report: ir.Report = .init(a);
    const nl = try sprack.read(a, &g, core_ngspice, &report);
    var aw: std.Io.Writer.Allocating = .init(a);
    try sprack.write(a, &g, &aw.writer, &nl, &report);
    const back = try readAs(a, "ngspice", core_ngspice, &report);
    var aw2: std.Io.Writer.Allocating = .init(a);
    try sprack.write(a, &g, &aw2.writer, &back, &report);
}

/// A small tree of files whose include lines the input chooses (cycles,
/// a missing file, sections), run as a project with and without a target.
pub fn fuzzProject(_: void, smith: *std.testing.Smith) anyerror!void {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var pick: [16]u8 = undefined;
    const n = smith.slice(&pick);
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const names = [_][]const u8{ "top.sp", "a.sp", "sub/b.sp", "missing.sp", "lib.lib" };
    const base = try std.fmt.allocPrint(a, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    for (names[0..3], 0..) |name, k| {
        var text: std.ArrayList(u8) = .empty;
        try text.appendSlice(a, if (k == 0) "top\n" else "* part\n");
        var j: usize = k;
        while (j < n) : (j += 3) {
            const to = names[pick[j] % names.len];
            if (pick[j] & 0x80 != 0) {
                try text.print(a, ".lib \"{s}/{s}\" {s}\n", .{ base, to, if (pick[j] & 0x40 != 0) "tt" else "ff" });
            } else try text.print(a, ".include \"{s}\"\n", .{to});
        }
        try text.print(a, "R{d} n{d} 0 1k\n", .{ k, k });
        if (k == 0) try text.appendSlice(a, ".op\n.end\n");
        try tmp.dir.createDirPath(testing.io, "sub");
        try tmp.dir.writeFile(testing.io, .{ .sub_path = name, .data = text.items });
    }
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "lib.lib", .data = ".lib tt\n.include \"a.sp\"\n.endl tt\n.lib ff\n.include \"lib.lib\"\n.endl ff\n" });
    var log: std.Io.Writer.Allocating = .init(a);
    const top = try std.fmt.allocPrint(a, "{s}/top.sp", .{base});
    for ([_]?*const sprack.Grammar{ null, sprack.find("xyce").? }) |to| {
        _ = try sprack.project.run(testing.io, testing.allocator, .{
            .from = sprack.find("ngspice").?,
            .to = to,
            .tops = &.{top},
            .out_dir = try std.fmt.allocPrint(a, "{s}/out", .{base}),
            .log = &log.writer,
            .catalog = if (to == null) &log.writer else null,
        });
    }
}

// Grammar files the fuzzer broke, minimised. Each must be refused with a
// diagnostic, not crash the compiler or hang the reader it would build.
pub const fuzzed_grammars = [_]struct { src: []const u8, msg: []const u8 }{
    // An empty model spelling word indexed past its end.
    .{ .src = "dialect x\nlexer\nend\nmodels\n  bjt npn = npn ''\nend\n", .msg = "f.spgrammar:5: empty string" },
    // An empty operator spelling matched without moving: the reader looped
    // on `B1 o 0 V={v(a)+1}` until it ran out of memory.
    .{ .src = "dialect x\nlexer\n  expr after-equals\nend\nrule bsource = name~\"B\" pos neg { v=v ...params }\noperators\n  pow \"\"\nend\n", .msg = "f.spgrammar:7: empty string" },
    // The wildcard `_` where only a named slot can stand indexed the
    // kind's slots with it.
    .{ .src = "dialect x\nlexer\nend\nrule resistor = name pos neg r _...\n", .msg = "f.spgrammar:4: unknown slot '_' for kind 'resistor'" },
    .{ .src = "dialect x\nlexer\nend\nrule resistor = name pos neg r _:\"a\"\n", .msg = "f.spgrammar:4: unknown slot '_'" },
    .{ .src = "dialect x\nlexer\nend\nrule resistor = name pos neg r { ..._ }\n", .msg = "f.spgrammar:4: unknown slot '_'" },
    .{ .src = "dialect x\nlexer\nend\nrule resistor = name pos neg r -_\n", .msg = "f.spgrammar:4: unknown slot '_'" },
};

/// Counts the bytes held through it and the most ever held at once.
pub const Counting = struct {
    child: std.mem.Allocator,
    now: usize = 0,
    peak: usize = 0,

    pub fn allocator(c: *Counting) std.mem.Allocator {
        return .{ .ptr = c, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }

    pub fn grow(c: *Counting, old: usize, new: usize) void {
        c.now = c.now - old + new;
        c.peak = @max(c.peak, c.now);
    }

    pub fn alloc(ctx: *anyopaque, len: usize, a: std.mem.Alignment, ra: usize) ?[*]u8 {
        const c: *Counting = @ptrCast(@alignCast(ctx));
        const p = c.child.rawAlloc(len, a, ra) orelse return null;
        c.grow(0, len);
        return p;
    }

    pub fn resize(ctx: *anyopaque, m: []u8, a: std.mem.Alignment, new: usize, ra: usize) bool {
        const c: *Counting = @ptrCast(@alignCast(ctx));
        if (!c.child.rawResize(m, a, new, ra)) return false;
        c.grow(m.len, new);
        return true;
    }

    pub fn remap(ctx: *anyopaque, m: []u8, a: std.mem.Alignment, new: usize, ra: usize) ?[*]u8 {
        const c: *Counting = @ptrCast(@alignCast(ctx));
        const p = c.child.rawRemap(m, a, new, ra) orelse return null;
        c.grow(m.len, new);
        return p;
    }

    pub fn free(ctx: *anyopaque, m: []u8, a: std.mem.Alignment, ra: usize) void {
        const c: *Counting = @ptrCast(@alignCast(ctx));
        c.child.rawFree(m, a, ra);
        c.grow(m.len, 0);
    }
};

// What a stream has to know of the whole netlist before its first
// statement: two option lines that are one, a subcircuit the top level and
// another subcircuit use before it is defined, dev/gauss and agauss(); and
// what it reads again after the last: two islands at the top level, one fed
// by a current source (LTspice's `cutset`).
pub const stream_deck =
    \\* t
    \\.option temp=30
    \\X1 a 0 top
    \\V1 a 0 1
    \\C8 a f 1p
    \\C9 f 0 1p
    \\C10 a g 1p
    \\I1 g 0 1m
    \\.subckt top p n
    \\X1 p m leaf
    \\C1 m n 1p
    \\.ends
    \\.option tnom=25 temp=40
    \\.subckt leaf p n
    \\.param r0=1k dev/gauss=10
    \\R1 p q {r0}
    \\C1 q n 1p
    \\C2 q2 n 1p
    \\C3 q2 p 1p
    \\.ends
    \\.param w=agauss(1u, 0.1u, 3)
    \\.op
    \\.end
    \\
;

pub fn anyMsgHasAll(report: *const ir.Report, needles: []const []const u8) bool {
    for (report.items.items) |d| {
        for (needles) |n| {
            if (std.mem.indexOf(u8, d.msg, n) == null) break;
        } else return true;
    }
    return false;
}

pub fn writeLib(a: std.mem.Allocator, from: []const u8, to: []const u8, src: []const u8, report: *ir.Report) ![]const u8 {
    const nl = try sprack.reader.read(sprack.find(from).?, a, src, report, .{ .library = true });
    var aw: std.Io.Writer.Allocating = .init(a);
    try sprack.write(a, sprack.find(to).?, &aw.writer, &nl, report);
    return aw.written();
}

/// `from` to `to` and back: the netlist read back is the same circuit.
pub fn sameBack(a: std.mem.Allocator, from: []const u8, to: []const u8, src: []const u8, report: *ir.Report) ![]const u8 {
    const nl = try readAs(a, from, src, report);
    const out = try writeAs(a, to, &nl, report);
    const back = try readAs(a, to, out, report);
    if (!try sprack.sameTranslation(a, sprack.find(to).?, &nl, &back)) {
        std.debug.print("\n--- not the same circuit read back from {s}:\n{s}\n", .{ to, out });
        return error.TestNotSame;
    }
    return out;
}

/// The topology entries of translating `src` from ngspice to `to`.
pub fn topo(a: std.mem.Allocator, to: []const u8, src: []const u8) !ir.Report {
    var report: ir.Report = .init(a);
    _ = try tr(a, "ngspice", to, src, &report);
    var out: ir.Report = .init(a);
    for (report.items.items) |d| {
        if (std.mem.indexOf(u8, d.msg, "DC path") != null or std.mem.indexOf(u8, d.msg, "form a loop") != null) try out.items.append(a, d);
    }
    return out;
}

pub const split_lib =
    \\.model ra r tc1=0
    \\.model rb r tc1=0.01
    \\.subckt msel a b r0=1k rfmode=0
    \\.if (rfmode == 0)
    \\R1 a b ra r=r0
    \\.else
    \\R1 a b rb r=r0
    \\.endif
    \\.ends
    \\.subckt csel a b
    \\.param r0=1k
    \\.param tc=1E10
    \\.if (tc>1E9)
    \\R1 a b r=r0
    \\.else
    \\R1 a b r=r0 tc1=tc
    \\.endif
    \\.ends
    \\.subckt dsel a b
    \\.param xd=0 scaling=1e-6 xds=xd/scaling
    \\.if (xds<0.6)
    \\Rin a b ra r=4k
    \\.else
    \\Rout a b rb r=4k
    \\.endif
    \\.ends
    \\
;

/// Schemify's dig_tb: an inverter of Verilog at the top and in a subcircuit.
pub const dig_tb_json =
    \\{"title":"dig_tb","stmts":[
    \\{"kind":"verilog","name":"UX","nodes":["q[0]","qb"],"master":"dinv","file":"dinv.v",
    \\ "pins":["A","Y"],"dirs":["in","out"],
    \\ "code":"module dinv(input A, output Y);\n  assign Y = ~A;\nendmodule"},
    \\{"kind":"instance","name":"B[0]","nodes":["d[0]","q[0]"],"master":"dbuf"},
    \\{"kind":"instance","name":"B[1]","nodes":["d[1]","q[1]"],"master":"dbuf"},
    \\{"kind":"subckt","name":"dbuf","ports":["A","Y"],"body":[
    \\ {"kind":"verilog","name":"U1","nodes":["A","net_0w0001"],"master":"dinv","file":"dinv.v",
    \\  "pins":["A","Y"],"dirs":["in","out"]},
    \\ {"kind":"verilog","name":"U2","nodes":["net_0w0001","Y"],"master":"dinv","file":"dinv.v",
    \\  "pins":["A","Y"],"dirs":["in","out"]}]}]}
;

/// Schemify's sar_tb, cut down: a Verilog-A DAC and the Verilog SAR logic.
pub const sar_tb_json =
    \\{"title":"sar_tb","stmts":[
    \\{"kind":"device","name":"NDAC","nodes":["d[1]","d[0]","vdac"],"master":"cdac_m",
    \\ "params":{"m":"2"}},
    \\{"kind":"verilog","name":"U1","nodes":["clk","cmp","d[1]","d[0]","eoc"],"master":"sar_m",
    \\ "module":"sar","file":"rtl/sar.v","pins":["clk","cmp","d","d","eoc"],
    \\ "dirs":["in","in","out","out","out"],"params":{"vdd":"1.8","vth":"0.9"}},
    \\{"kind":"verilog","name":"U2","nodes":["eoc","done"],"master":"dbuf_m","module":"dbuf",
    \\ "file":"rtl/sar.v","pins":["A","Y"],"dirs":["in","out"]},
    \\{"kind":"hdl","path":"cdac.va"},
    \\{"kind":"model","name":"cdac_m","type":"cdac"}]}
;

pub fn fromJson(a: std.mem.Allocator, to: []const u8, json: []const u8, report: *ir.Report) ![]const u8 {
    const nl = try sprack.json.parseNetlist(a, json, report);
    return writeAs(a, to, &nl, report);
}
