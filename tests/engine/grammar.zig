const std = @import("std");
const sprack = @import("sprack");
const testing = std.testing;
const ir = sprack.ir;
const schema = sprack.schema;
const Arena = std.heap.ArenaAllocator;
const helpers = @import("helpers.zig");
const dialects = helpers.dialects;
const outputs = helpers.outputs;
const sample = helpers.sample;
const readAs = helpers.readAs;
const writeAs = helpers.writeAs;
const has = helpers.has;
const reported = helpers.reported;
const clean = helpers.clean;
const tr = helpers.tr;
const jsonOf = helpers.jsonOf;
const loadedGrammar = helpers.loadedGrammar;
const tinyGrammar = helpers.tinyGrammar;
const invariants = helpers.invariants;
const dumpReport = helpers.dumpReport;
const countKind = helpers.countKind;
const sampleStmt = helpers.sampleStmt;
const lowerNames = helpers.lowerNames;
const withoutNoise = helpers.withoutNoise;
const writableIn = helpers.writableIn;
const droppedIn = helpers.droppedIn;
const sameBack = helpers.sameBack;

test "all grammars compiled" {
    try testing.expectEqual(dialects.len + outputs.len, sprack.dialect_count);
    for (dialects ++ outputs) |n| try testing.expect(sprack.find(n) != null);
}

test "each grammar file compiled at run time is the grammar built into the binary" {
    // One compiler, run when the binary is built and again now: every table
    // of every dialect, field for field.
    for (dialects ++ outputs) |d| {
        errdefer std.debug.print("dialect {s}\n", .{d});
        try testing.expectEqualDeep(sprack.find(d).?.*, (try loadedGrammar(d)).*);
    }
}

test "caps: every kind has a rule, a place or a reason in every dialect" {
    // `sprack caps` shows no `-`.
    for (sprack.grammars) |*g| for (schema.table) |info| {
        if (info.kind == .@"opaque" or info.kind == .comment or info.kind == .annotation) continue;
        const scoped = for (g.rules) |r| {
            if (r.kind == info.kind and r.dir != .read and r.within != null) break true;
        } else false;
        const said = g.canWrite(info.kind) or scoped or g.movedTo(info.kind) != null or g.absentReason(info.kind) != null or
            g.statementInert(info.kind) != null or
            (info.class == .device and g.canWrite(.instance) and schema.slotOf(info.kind, "master") != null);
        if (!said) {
            std.debug.print("{s} has no rule for '{s}' and no `no {s} : reason` line\n", .{ g.name, @tagName(info.kind), @tagName(info.kind) });
            return error.TestCapsGap;
        }
    };
}

test "every `no` line: the kind is an error in that dialect, and the reason is the grammar's" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var count: usize = 0;
    var bad: usize = 0;
    for (sprack.grammars) |*g| for (g.absent) |no| {
        // Two kinds a dialect without the statement may still say another
        // way, so their reason is only given when that way fails: variations
        // as agauss() in the parameter (`stats.zig`), alters of parameters as
        // a table of runs (`alter.zig`).
        if (no.kind == .statistics or no.kind == .alter) continue;
        // A function goes out as its body where it is called, with the reason.
        const says: ir.Severity = if (no.kind == .func) .info else .@"error";
        // One value of a kind the dialect has: "xyce: a tolerance is three options".
        if (no.slot != sprack.grammar.no_slot) continue;
        var stmts = [_]ir.Stmt{try sampleStmt(a, no.kind, null)};
        const nl: ir.Netlist = .{ .title = "t", .dialect = "sprack", .stmts = &stmts };
        var r: ir.Report = .init(a);
        var w: std.Io.Writer.Allocating = .init(a);
        try sprack.write(a, g, &w.writer, &nl, &r);
        if (!r.contains(says, no.reason) or (no.kind != .func and r.countCode(.unsupported) == 0)) {
            std.debug.print("MISSING {s}: no {s} : {s}\n", .{ g.name, @tagName(no.kind), no.reason });
            dumpReport(&r);
            bad += 1;
        }
        count += 1;
    };
    try testing.expectEqual(0, bad);
    try testing.expect(count > 100);
}

test "the five readers agree on what the circuit is" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    for (dialects) |d1| {
        for (dialects) |d2| {
            var report: ir.Report = .init(a);
            const cdl = sprack.find("cdl").?;
            var n1 = try writableIn(a, try withoutNoise(a, try readAs(a, d1, sample(d1), &report)), cdl);
            var n2 = try writableIn(a, try withoutNoise(a, try readAs(a, d2, sample(d2), &report)), cdl);
            if (!std.mem.eql(u8, d1, "cdl") and !std.mem.eql(u8, d2, "cdl")) {
                n1 = try withoutNoise(a, try readAs(a, d1, sample(d1), &report));
                n2 = try withoutNoise(a, try readAs(a, d2, sample(d2), &report));
            }
            try lowerNames(a, n1.stmts);
            try lowerNames(a, n2.stmts);
            errdefer std.debug.print("{s} vs {s}\n", .{ d1, d2 });
            try testing.expect(ir.sameCircuit(&n1, &n2));
        }
    }
}

test "every pair of dialects: write, read back, same circuit, no errors" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    for (dialects) |from| {
        for (dialects) |to| {
            var report: ir.Report = .init(a);
            const read_nl = try readAs(a, from, sample(from), &report);
            const text = try writeAs(a, to, &read_nl, &report);
            errdefer {
                std.debug.print("{s} -> {s}\n{s}\n", .{ from, to, text });
                dumpReport(&report);
            }
            try invariants(a, from, to, sample(from), text, .{});
            // A netlist-only target has no form for the sources and
            // analyses: one `unsupported` error each, and the rest intact.
            const gt = sprack.find(to).?;
            const dropped = droppedIn(read_nl, gt);
            // The samples with analyses have four or five, and LTspice loads
            // one a deck: an `invalid` error on each, with all of them written.
            var many: usize = 0;
            if (gt.unique_analysis) |u| if (!std.mem.eql(u8, from, to)) {
                for (u.kinds) |k| many += countKind(read_nl, k);
            };
            try testing.expectEqual(dropped + many, report.count(.@"error"));
            try testing.expectEqual(dropped, report.countCode(.unsupported));
            try testing.expectEqual(many, report.countCode(.invalid));
            const src_nl = try writableIn(a, read_nl, gt);

            var report2: ir.Report = .init(a);
            const back = try readAs(a, to, text, &report2);
            try testing.expectEqual(0, countKind(back, .@"opaque"));
            // VACASK is given SPICE's step cap explicitly (a `synthesized` warning).
            const mi = schema.slot(.tran, "maxstep");
            const src_tran = for (src_nl.stmts) |s| {
                if (s.kind == .tran) break s;
            } else null;
            if (report.countCode(.synthesized) > 0) for (back.stmts) |*b| {
                if (b.kind == .tran and src_tran != null and src_tran.?.at(mi) == .none) {
                    try b.own(a);
                    try b.set(a, mi, .none);
                }
            };
            try testing.expect(try sprack.sameTranslation(a, gt, &src_nl, &back));
        }
    }
}

test "lines no rule understands are errors across dialects and untouched within one" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const src =
        \\t
        \\R1 a 0 1k
        \\.alter second run
        \\.control
        \\run
        \\plot v(a) $ nutmeg
        \\.endc
        \\.end
    ;
    var report: ir.Report = .init(a);
    const sp = try tr(a, "ngspice", "spectre", src, &report);
    try has(sp, "// [sprack] untranslated ngspice: .alter second run\n");
    // The control script is read (#50); Spectre has none, and nothing to say for these two.
    try reported(&report, .info, "simctl: 'run' is not written");
    try reported(&report, .info, "simctl: 'plot v(a)' is not written: it shows or says something");
    try testing.expectEqual(1, report.countCode(.untranslated));
    try testing.expectEqual(1, report.count(.@"error"));

    // Same dialect: untouched, case and all.
    var r2: ir.Report = .init(a);
    const ng = try tr(a, "ngspice", "ngspice", src, &r2);
    try has(ng, ".alter second run\n.control\nrun\nplot v(a) $ nutmeg\n.endc\n");
    // One note says so: ngspice itself may refuse such a line.
    try testing.expectEqual(1, r2.items.items.len);
    try reported(&r2, .info, "1 statement no ngspice rule understood is written back as it was");
    try testing.expectEqual(0, r2.count(.@"error"));
}

test "a dialect chosen at compile time" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const Ng = sprack.Dialect("ngspice");
    const Sp = sprack.Dialect("spectre");
    var report: ir.Report = .init(a);
    const nl = try Ng.read(a, "t\nR1 a 0 1k\n.end\n", &report);
    var aw: std.Io.Writer.Allocating = .init(a);
    try Sp.write(a, &aw.writer, &nl, &report);
    try has(aw.written(), "R1 (a 0) resistor r=1k\n");
}

test "a grammar loaded at run time writes and reads byte for byte as the built-in" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var diag: sprack.grammar.Diag = .{};
    const loaded = try sprack.resolve(a, testing.io, "grammars/ngspice.spgrammar", &diag);
    const builtin = sprack.find("ngspice").?;
    try testing.expect(loaded != builtin);
    for (dialects) |d| {
        var r1: ir.Report = .init(a);
        var r2: ir.Report = .init(a);
        const nl = try readAs(a, d, sample(d), &r1);
        _ = try readAs(a, d, sample(d), &r2);
        var w1: std.Io.Writer.Allocating = .init(a);
        var w2: std.Io.Writer.Allocating = .init(a);
        try sprack.write(a, builtin, &w1.writer, &nl, &r1);
        try sprack.write(a, loaded, &w2.writer, &nl, &r2);
        try testing.expectEqualStrings(w1.written(), w2.written());
        try testing.expectEqual(r1.items.items.len, r2.items.items.len);

        // Read back with each: the same statements, as JSON.
        var j1: std.Io.Writer.Allocating = .init(a);
        var j2: std.Io.Writer.Allocating = .init(a);
        try sprack.json.writeNetlist(&j1.writer, &try sprack.read(a, builtin, w1.written(), &r1));
        try sprack.json.writeNetlist(&j2.writer, &try sprack.read(a, loaded, w1.written(), &r2));
        try testing.expectEqualStrings(j1.written(), j2.written());
    }
}

test "ngspice line syntax corners" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var report: ir.Report = .init(a);
    const xy = try tr(a, "ngspice", "xyce",
        \\* title
        \\//  only a comment
        \\+ a continuation of nothing
        \\.subckt div a b params: rt=1k
        \\r1 a b {rt} ; semicolon
        \\.ends div
        \\x1 in mid div params: rt=2k
        \\r3 in 0 \\
        \\1e6mil
        \\.temp 27
        \\.end
    , &report);
    // params: is a keyword, not the subcircuit name.
    try has(xy, "x1 in mid div params: rt=2k\n");
    // Two backslashes continue the line; 1e6 mil is 25.4.
    try has(xy, "r3 in 0 25.4\n");
    try has(xy, ".options device temp=27\n");
    // The stray lines are comments in ngspice and stay comments.
    try has(xy, "*  only a comment\n* + a continuation of nothing\n");
    try has(xy, "r1 a b {rt} ; semicolon\n");
    try testing.expectEqual(0, report.items.items.len);
}

test "define: a named pattern compiles to the same nodes as writing it out" {
    const g = tinyGrammar(
        \\dialect tiny
        \\lexer
        \\end
        \\define pre = "dc" dc
        \\define both = <pre> [ "ac" acmag ]
        \\rule vsource = name~"V" pos neg <both>
        \\rule isource = name~"I" pos neg "dc" dc [ "ac" acmag ]
    );
    const a = g.rules[0].pat;
    const b = g.rules[1].pat;
    try testing.expectEqual(b.len, a.len);
    for (a[3..], b[3..]) |x, y| {
        try testing.expectEqual(y.tag, x.tag);
        try testing.expectEqualStrings(y.text, x.text);
        try testing.expectEqual(y.slot, x.slot);
    }
    // The shipped grammars use it for the source waveforms.
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    var report: ir.Report = .init(arena_state.allocator());
    const out = try tr(arena_state.allocator(), "hspice", "xyce", "t\nV1 a 0 SIN(0 1 1k)\nI1 a 0 PWL(0 0 1n 1)\n.end\n", &report);
    try has(out, "V1 a 0 sin(0 1 1k)");
    try has(out, "I1 a 0 pwl(0 0 1n 1)");
}

test "a name has one spelling among the names of its kind: a source Vdd leaves the node vdd" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    // The most common line in SPICE: the node is not the source.
    const deck = "t\nVdd vdd 0 1\nR1 vdd out 1k\nR2 out 0 1k\n.print dc v(vdd) i(vdd)\n.ic v(vdd)=1\n.op\n.tran 1n 1u\n.end\n";
    for ([_][]const u8{ "ngspice", "xyce" }) |to| {
        var r: ir.Report = .init(a);
        const out = try tr(a, "ngspice", to, deck, &r);
        try has(out, "Vdd vdd 0 dc 1\nR1 vdd out 1k\n");
        // A voltage names nodes, a current a device.
        try has(out, ".print dc v(vdd) i(Vdd)\n.ic v(vdd)=1\n");
    }
    var r1: ir.Report = .init(a);
    const scs = try tr(a, "ngspice", "spectre", deck, &r1);
    try has(scs, "Vdd (vdd 0) vsource dc=1\nR1 (vdd out) resistor r=1k\n");
    try has(scs, "save vdd Vdd:p\nic vdd=1\n");
    // A node written with capitals once is still one node, spelled so everywhere.
    var r2: ir.Report = .init(a);
    const one = try tr(a, "ngspice", "ngspice", "t\nVdd vdd 0 1\nR1 VDD out 1k\nR2 out 0 1k\n.ic v(vdd)=1\n.end\n", &r2);
    try has(one, "Vdd VDD 0 dc 1\nR1 VDD out 1k\nR2 out 0 1k\n.ic v(VDD)=1\n");
    // A model, a parameter and a node of the same letters; a subcircuit's
    // port; the names in an expression, each in its own space.
    var r3: ir.Report = .init(a);
    const all = try tr(a, "ngspice", "ngspice",
        \\t
        \\.param Out=2 nch=1u
        \\.model Out nmos
        \\.model NCH nmos
        \\.subckt Inv in OUT vdd
        \\M1 OUT in 0 0 out w={NCH} l={out*1u}
        \\M2 nch in vdd vdd nch
        \\.ends
        \\Vdd VDD 0 {out}
        \\X1 a out vdd inv
        \\Rnch nch 0 1k
        \\B1 b 0 v={v(vdd)*out + i(vdd)*nch}
        \\.end
        \\
    , &r3);
    try has(all, ".param Out=2 nch=1u\n.model Out nmos level=1\n.model NCH nmos level=1\n");
    // The port vdd is the subcircuit's own, not the top level's VDD.
    try has(all, ".subckt Inv in OUT vdd\nM1 OUT in 0 0 Out w={nch} l={Out*1u}\nM2 nch in vdd vdd NCH\n.ends Inv\n");
    try has(all, "Vdd VDD 0 dc {Out}\nX1 a out VDD Inv\nRnch nch 0 1k\n");
    try has(all, "B1 b 0 v={v(VDD)*Out + i(Vdd)*nch}\n");
    // A device named in a list, and a terminal, which is no name: the node d stays.
    var r4: ir.Report = .init(a);
    const refs = try tr(a, "xyce", "xyce", "t\nV1 a 0 1\nv2 d 0 1\nR1 a v1 1k\nF1 c 0 poly(2) v1 V2 0 1 1\nM1 d a 0 0 nch\n.model nch nmos\n.print dc ID(m1)\n.end\n", &r4);
    try has(refs, "V2 d 0 dc 1\nR1 a v1 1k\nF1 c 0 poly(2) V1 V2 0 1 1\nM1 d a 0 0 nch\n");
    // A swept parameter is spelled as its definition, in a target that tells case.
    var r5: ir.Report = .init(a);
    const va = try tr(a, "xyce", "vacask", "t\n.param vcm=1\nV1 a 0 {vcm}\nR1 a VCM 1k\nR2 vcm 0 1k\n.dc VCM 0 1 0.1\n.end\n", &r5);
    try has(va, "parameters vcm=1\n");
    try has(va, "R1 (a VCM) resistor r=1k\nR2 (VCM 0) resistor r=1k\n");
    try has(va, "parameter=\"vcm\" from=0 to=1 mode=\"lin\" points=10\n");
}

test "Schemify: a command of no dialect is the target's own; an inert line names elsewhere" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    // What the Python builder makes of `with c.script() as s: s.op();
    // s.simctl("run")`: ngspice's own `run`, kept in its script.
    const json =
        \\{"title":"t","dialect":"sprack","stmts":[{"kind":"resistor","name":"R1","pos":"a","neg":"0","r":"1k"},
        \\{"kind":"script","body":[{"kind":"op"},{"kind":"simctl","cmd":"run"},{"kind":"simctl","cmd":"let","args":"x = 1"}]}]}
    ;
    var r1: ir.Report = .init(a);
    const nl = try sprack.json.parseNetlist(a, json, &r1);
    try has(try writeAs(a, "ngspice", &nl, &r1), ".control\nop\nrun\nlet x = 1\n.endc\n");
    try clean(&r1);
    // Into Xyce, `run` has nothing to say (ngspice's inert line).
    var r2: ir.Report = .init(a);
    _ = try writeAs(a, "xyce", &nl, &r2);
    try reported(&r2, .info, "simctl: 'run' is not written");
}

test "a statement only its dialect has is its words; HSPICE measure forms; VACASK embed" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const hs = "t\nr1 d 0 1k\n.acmatch v(d)\ns1 p1 p2 mname=smod\n.end\n";
    var r: ir.Report = .init(a);
    const nl = try readAs(a, "hspice", hs, &r);
    try testing.expectEqual(2, countKind(nl, .native));
    try testing.expectEqual(0, countKind(nl, .@"opaque"));
    var r1: ir.Report = .init(a);
    try has(try sameBack(a, "hspice", "hspice", hs, &r1), ".acmatch v(d)\ns1 p1 p2 mname=smod\n");
    var r2: ir.Report = .init(a);
    _ = try tr(a, "hspice", "spectre", hs, &r2);
    try reported(&r2, .@"error", "'.acmatch v(d)' is a hspice statement and cannot be written for spectre: HSPICE's .ACMATCH");
    // Spectrum measurements and goal= are typed, not text.
    var r3: ir.Report = .init(a);
    const m = try readAs(a, "hspice", "t\n.meas tran thd1 thd v(out)\n.meas fft s1 snr v(out) binsiz=1\n.meas tran a1 avg v(out) from=0 to=1m goal=0.5\n.end\n", &r3);
    try testing.expect(std.mem.indexOf(u8, try jsonOf(a, &m), "\"spec\"") == null);
    var r4: ir.Report = .init(a);
    try has(try tr(a, "hspice", "xyce", "t\nv1 o 0 sin(0 1 1k)\n.tran 1u 2m\n.fft v(o)\n.meas fft s1 snr v(o)\n.end\n", &r4), ".measure fft s1 snr v(o)\n");
    // An embedded file is a name and a text.
    const v = "t\nembed \"runme.py\" <<<FILE\nprint(1)\n>>>FILE\n";
    var r5: ir.Report = .init(a);
    const vn = try readAs(a, "vacask", v, &r5);
    try testing.expectEqual(1, countKind(vn, .embed));
    var r6: ir.Report = .init(a);
    try has(try sameBack(a, "vacask", "vacask", v, &r6), "embed \"runme.py\" <<<FILE\nprint(1)\n>>>FILE\n");
}

test "names: Spectre escapes a name a character at a time, and reads it back without the marks" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const ng = "t\nXB[0] a vdd! sub\nR<1> net<3> 0 1k\n.subckt sub p n\nR1 p n 1k\n.ends\n.end\n";
    var r1: ir.Report = .init(a);
    const sp = try tr(a, "ngspice", "spectre", ng, &r1);
    try has(sp, "XB\\[0\\] (a vdd!) sub\nR\\<1\\> (net\\<3\\> 0) resistor r=1k\n");
    var r2: ir.Report = .init(a);
    try has(try tr(a, "spectre", "ngspice", sp, &r2), "XB[0] a vdd! sub\nR<1> net<3> 0 1k\n");
}
