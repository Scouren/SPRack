const std = @import("std");
const sprack = @import("sprack");
const testing = std.testing;
const ir = sprack.ir;
const schema = sprack.schema;
const Arena = std.heap.ArenaAllocator;
const helpers = @import("helpers.zig");
const sample = helpers.sample;
const readAs = helpers.readAs;
const writeAs = helpers.writeAs;
const has = helpers.has;
const reported = helpers.reported;
const clean = helpers.clean;
const tr = helpers.tr;
const sampleStmt = helpers.sampleStmt;
const sameBack = helpers.sameBack;

test "xyce: a tolerance is three options, and vntol, trtol and chgtol are none" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();

    // The time step's, an operating point's Newton and a transient's.
    var r1: ir.Report = .init(a);
    const xy = try tr(a, "ngspice", "xyce", "t\n.options gmin=1e-10 reltol=1e-5\n.op\n.end\n", &r1);
    try has(xy, ".options timeint reltol=1e-5\n.options nonlin reltol=1e-5\n.options nonlin-tran reltol=1e-5\n.options device gmin=0.1n\n");
    try clean(&r1);
    try testing.expect(!r1.contains(.warning, "ABSTOL"));
    // Read back, the three lines are the one reltol, and Xyce keeps its lines.
    var r2: ir.Report = .init(a);
    try testing.expectEqualStrings(xy, try tr(a, "xyce", "xyce", xy, &r2));
    try has(try tr(a, "xyce", "ngspice", xy, &r2), ".options reltol=1e-5\n");
    try testing.expectEqual(0, r2.count(.@"error"));
    // Under nonlin alone it is not the reltol of the others, as before.
    var r3: ir.Report = .init(a);
    const own = "t\n.options nonlin reltol=1u\n.options timeint reltol=1e-4\n.op\n.end\n";
    try testing.expectEqualStrings(own, try tr(a, "xyce", "xyce", own, &r3));
    try testing.expectEqual(0, r3.items.items.len);
    try has(try tr(a, "xyce", "ngspice", own, &r3), ".options reltol=1e-4\n");
    try reported(&r3, .@"error", "options: 'reltol=1u' has no spelling in ngspice");

    // One ABSTOL for voltages and currents; no factor on the truncation
    // error; no charge tolerance in the step control.
    var r4: ir.Report = .init(a);
    const tol = try tr(a, "ngspice", "xyce", "t\n.options abstol=1p vntol=10n trtol=1 chgtol=1e-20\n.tran 1n 1u\n.end\n", &r4);
    try has(tol, ".options timeint abstol=1p\n.options nonlin abstol=1p\n.options nonlin-tran abstol=1p\n.tran");
    try reported(&r4, .warning, "options.abstol: Xyce's ABSTOL bounds node voltages as well as branch currents");
    try reported(&r4, .warning, "options.vntol = 10n has no spelling in xyce: Xyce has no voltage tolerance: the ABSTOL of each package bounds node voltages and branch currents alike");
    try reported(&r4, .warning, "options.trtol = 1 has no spelling in xyce: Xyce has no factor on the truncation error");
    try reported(&r4, .warning, "options.chgtol = 1e-20 has no spelling in xyce: Xyce's step control bounds the error of each unknown, not of a charge");
    // No error: a tolerance is no part of the circuit.
    try testing.expectEqual(0, r4.count(.@"error"));
    // Every such line of a grammar ends the error of its slot.
    for (sprack.grammars) |*g| for (g.absent) |no| {
        if (no.slot == sprack.grammar.no_slot) continue;
        if (std.mem.eql(u8, g.name, "xyce") and no.kind == .options) {
            try testing.expect(r4.contains(.warning, no.reason));
        } else {
            // Elsewhere (VACASK's ports, #49; Xyce's noise node pair, #68):
            // a statement giving the slot.
            var st = try sampleStmt(a, no.kind, null);
            try st.set(a, no.slot, .{ .num = .init("1", 0) });
            // A sweep's kind as a dialect spells it, not the sample's atom.
            if (schema.slotOf(no.kind, "sweep")) |i| try st.set(a, i, .{ .atom = "dec" });
            var stmts = [_]ir.Stmt{st};
            const nl: ir.Netlist = .{ .title = "t", .dialect = "sprack", .stmts = &stmts };
            var rr: ir.Report = .init(a);
            errdefer std.debug.print("\n{s}: no report has: {s}\n", .{ g.name, no.reason });
            var w: std.Io.Writer.Allocating = .init(a);
            try sprack.write(a, g, &w.writer, &nl, &rr);
            const sev: ir.Severity = if (no.kind == .options) .warning else .@"error";
            try testing.expect(rr.contains(sev, no.reason));
        }
    };

    // HSPICE says one reltol twice on one line; in its own dialect a line is kept as read.
    var r5: ir.Report = .init(a);
    try has(try tr(a, "hspice", "hspice", "t\n.option reltol=1e-4\n.op\n.end\n", &r5), ".option reltol=1e-4\n");
    try has(try tr(a, "hspice", "xyce", "t\n.option absv=1u absi=1p\n.op\n.end\n", &r5), ".options nonlin abstol=1p\n");
    try reported(&r5, .warning, "options.vntol = 1u has no spelling in xyce: Xyce has no voltage tolerance");
}

test "source spelling is preserved" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var report: ir.Report = .init(a);
    // ngspice ignores case, so Vdd and vdd are one node of the top level.
    // The first spelling wins in its scope, which is what a case-sensitive
    // target needs; the port VDD of a subcircuit is its own.
    const sp = try tr(a, "ngspice", "spectre",
        \\t
        \\.param Wn=2u
        \\.subckt Inv In Out VDD
        \\MN1 Out In 0 0 NCH W={WN} L=180n
        \\.ends
        \\.model NCH nmos level=54
        \\XU1 a b Vdd INV
        \\Vsup vdd 0 1.8
        \\.dc VSUP 0 1.8 0.1
        \\.end
    , &report);
    try has(sp, "parameters Wn=2u\n");
    try has(sp, "subckt Inv (In Out VDD)\n");
    try has(sp, "MN1 (Out In 0 0) NCH w=Wn l=180n\n");
    try has(sp, "model NCH bsim4 type=n\n");
    try has(sp, "XU1 (a b Vdd) Inv\n");
    try has(sp, "Vsup (Vdd 0) vsource dc=1.8\n");
    try has(sp, "dc1 dc dev=Vsup start=0 stop=1.8 step=0.1\n");
    try clean(&report);
}

test "a dialect's own options round-trip, also as statements added from another dialect" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const src = "t\n.options plotwinsize=0 numdgt=15\n.op\n.end\n";
    var r1: ir.Report = .init(a);
    try testing.expectEqualStrings(src, try tr(a, "ltspice", "ltspice", src, &r1));
    try testing.expectEqual(0, r1.items.items.len);

    // The same statement in a netlist from elsewhere, marked as LTspice's.
    const json =
        \\{"title":"t","dialect":"sprack","stmts":[{"kind":"options","params":{"plotwinsize":"0","numdgt":"15"},"dialect":"ltspice"},{"kind":"op"}]}
    ;
    var r2: ir.Report = .init(a);
    const nl = try sprack.json.parseNetlist(a, json, &r2);
    try testing.expectEqualStrings(src, try writeAs(a, "ltspice", &nl, &r2));
    try clean(&r2);
    var r3: ir.Report = .init(a);
    _ = try writeAs(a, "ngspice", &nl, &r3);
    try reported(&r3, .@"error", "options: 'plotwinsize=0' has no spelling in ngspice");
}

test "options: one vocabulary, five ways of filing it" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const src = "t\n.options reltol=1e-4 abstol=1p vntol=1u gmin=1e-12 tnom=25 scale=1u method=gear\n.temp 85\n.tran 1n 1u\n.end\n";

    var r1: ir.Report = .init(a);
    const sp = try tr(a, "ngspice", "spectre", src, &r1);
    try has(sp, "sprackOptions1 options reltol=1e-4 iabstol=1p vabstol=1u gmin=1p temp=85 tnom=25 scale=1u\n");
    // The integration method is a tran parameter in Spectre.
    try has(sp, "tran1 tran step=1n stop=1u method=gear2\n");
    try clean(&r1);
    // And comes back as an option.
    try has(try tr(a, "spectre", "ngspice", sp, &r1), ".options temp=85 reltol=1e-4 abstol=1p vntol=1u gmin=1p tnom=25 scale=1u method=gear\n");

    var r2: ir.Report = .init(a);
    const xy = try tr(a, "ngspice", "xyce", src, &r2);
    try has(xy, ".options timeint reltol=1e-4 abstol=1p method=gear\n.options nonlin reltol=1e-4 abstol=1p\n.options nonlin-tran reltol=1e-4 abstol=1p\n" ++
        ".options device gmin=1p temp=85 tnom=25\n.options parser scale=1u\n");
    // Xyce has one absolute tolerance, not a separate voltage tolerance.
    try reported(&r2, .warning, "options.vntol = 1u has no spelling in xyce: Xyce has no voltage tolerance");
    try testing.expectEqual(0, r2.count(.@"error"));

    var r3: ir.Report = .init(a);
    const va = try tr(a, "ngspice", "vacask", src, &r3);
    try has(va, "control\noptions reltol=1e-4 abstol=1p vntol=1u gmin=1p temp=85 tnom=25 scale=1u tran_method=\"gear2\"\n");
    try clean(&r3);

    var r4: ir.Report = .init(a);
    const hs = try tr(a, "ngspice", "hspice", src, &r4);
    // One reltol and one gmin are two keys each in HSPICE (c5).
    try has(hs, ".option reltol=1e-4 reli=1e-4 abstol=1p vntol=1u gmin=1p gmindc=1p tnom=25 scale=1u method=gear\n.temp 85\n");
    try clean(&r4);

    // An option only its own simulator knows is never copied across; one
    // that changes no result is not an error.
    var r5: ir.Report = .init(a);
    _ = try tr(a, "ngspice", "spectre", "t\n.options klu noacct\n.end\n", &r5);
    try reported(&r5, .info, "options: 'klu' is not written: ngspice's KLU only picks the sparse solver");
    try reported(&r5, .info, "options: 'noacct' is not written: ngspice's NOACCT only leaves out the accounting printout");
    try testing.expectEqual(0, r5.count(.@"error"));
    // Nothing of it crosses: no bare `.options timeint`, which Xyce 7.10
    // warns "is missing one or more required parameters" about.
    var r9: ir.Report = .init(a);
    const xy9 = try tr(a, "ngspice", "xyce", "t\n.options klu noacct\nV1 a 0 1\nR1 a 0 1k\n.op\n.end\n", &r9);
    try testing.expect(std.mem.indexOf(u8, xy9, ".options") == null);
    try testing.expectEqual(0, r9.count(.@"error"));
    // A method with no transient for it to act on.
    var r8: ir.Report = .init(a);
    _ = try tr(a, "ngspice", "spectre", "t\nV1 a 0 1\nR1 a 0 1k\n.options method=gear\n.op\n.end\n", &r8);
    try reported(&r8, .info, "options.method = gear is not written: spectre says it on tran.method, and this netlist has no tran for it to act on");
    try testing.expectEqual(0, r8.count(.@"error"));
    var r6: ir.Report = .init(a);
    try has(try tr(a, "ngspice", "ngspice", "t\n.options klu noacct\n.end\n", &r6), ".options klu noacct\n");
    try testing.expectEqual(0, r6.items.items.len);
    // An integration method the target has no name for.
    var r7: ir.Report = .init(a);
    _ = try tr(a, "spectre", "ngspice", "// t\nt1 tran stop=1u method=euler\n", &r7);
    try reported(&r7, .@"error", "options.method = euler has no spelling in ngspice");
}

test "Xyce gmin and nodeset differ from ngspice and say so" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var r: ir.Report = .init(a);
    _ = try tr(a, "ngspice", "xyce", "t\n.options gmin=1e-3\n.nodeset v(a)=1\nR1 a 0 1\n.op\n.end\n", &r);
    try reported(&r, .warning, "options.gmin: Xyce adds GMIN differently from ngspice");
    try reported(&r, .warning, "nodeset.values: Xyce and ngspice apply nodesets with different algorithms");
}

test "VACASK: options and saves come before the analyses in the control block" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var report: ir.Report = .init(a);
    // VACASK runs a control block in order; options after an analysis do not reach it.
    const va = try tr(a, "ngspice", "vacask", "t\nV1 in 0 AC 1\nR1 in 0 1k\n.noise v(in) V1 dec 4 10 10k\n.options temp=0\n.save v(in)\n.end\n", &report);
    try has(va, "control\noptions temp=0\nsave v(in)\nanalysis noise1 noise");
    try reported(&report, .warning, "noise.out: VACASK writes the output noise as a power density with the power gain");
}

test "Spectre options: trtol and chgtol are warnings that give the reason" {
    // the User Guide (13.1.1) has lteratio and
    // no charge tolerance.
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var r: ir.Report = .init(a);
    _ = try tr(a, "ngspice", "spectre", "t\nV1 a 0 1\nR1 a 0 1k\n.options trtol=1 chgtol=1e-14\n.op\n.end\n", &r);
    try reported(&r, .warning, "options.trtol = 1 has no spelling in spectre: Spectre's truncation-error factor is lteratio");
    try reported(&r, .warning, "options.chgtol = 1e-14 has no spelling in spectre: Spectre has no charge tolerance");
}

test "VACASK: a node pair in noise and dcxf, gshunt, and a transient's start" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var r1: ir.Report = .init(a);
    const va = try tr(a, "ngspice", "vacask", "t\nV1 a 0 1 ac 1\nR1 a b 1k\nC1 b 0 1u\nR2 b 0 1k\n.noise v(a,b) V1 dec 10 1 1k\n.noise v(a) V1 dec 10 1 1k\n.tf v(a,b) V1\n.end\n", &r1);
    try has(va, "analysis noise1 noise out=[\"a\",\"b\"] in=\"V1\"");
    try has(va, "analysis noise2 noise out=\"a\" in=\"V1\"");
    try has(va, "analysis tf1 dcxf out=[\"a\",\"b\"]\n");
    try clean(&r1);
    var r2: ir.Report = .init(a);
    try has(try tr(a, "hspice", "vacask", "t\nI1 0 a 1m\nR1 a 0 1k\n.options gshunt=1m\n.op\n.end\n", &r2), "gshunt=1m");
    try testing.expect(!r2.contains(.@"error", "gshunt"));
}

test "a dialect's default TNOM and TEMP are written where the target's differ" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    // HSPICE: TNOM 25, and the circuit at TNOM. ngspice: 27 and 27.
    var r1: ir.Report = .init(a);
    try has(try tr(a, "hspice", "ngspice", "t\nV1 a 0 1\nR1 a 0 1k tc1=0.01\n.temp 125\n.op\n.end\n", &r1), ".options tnom=25 chgtol=1f\n");
    var r2: ir.Report = .init(a);
    const ng = try tr(a, "hspice", "ngspice", "t\nI1 0 a 1m\nD1 a 0 dm\n.model dm d\n.op\n.end\n", &r2);
    try has(ng, ".options temp=25 tnom=25 chgtol=1f\n");
    try reported(&r2, .warning, "hspice assumes other defaults for temp, tnom than ngspice does");
    // TEMP follows a TNOM the deck sets.
    var r3: ir.Report = .init(a);
    try has(try tr(a, "hspice", "ngspice", "t\n.option tnom=50\nV1 a 0 1\n.op\n.end\n", &r3), ".options temp=50 chgtol=1f\n.options tnom=50\n");
    // The other way: TNOM 27 is said; TEMP then follows it in HSPICE.
    var r4: ir.Report = .init(a);
    const hs = try tr(a, "ngspice", "hspice", "t\nV1 a 0 1\n.op\n.end\n", &r4);
    try has(hs, ".option abstol=1p vntol=1u tnom=27\n");
    try testing.expect(std.mem.indexOf(u8, hs, ".temp") == null);
    // Same defaults, nothing written; a library file gets none.
    var r5: ir.Report = .init(a);
    try testing.expect(std.mem.indexOf(u8, try tr(a, "ngspice", "xyce", "t\nV1 a 0 1\n.op\n.end\n", &r5), ".options") == null);
    try clean(&r1);
    try clean(&r4);
    var r6: ir.Report = .init(a);
    _ = try sameBack(a, "hspice", "spectre", "t\nV1 a 0 1\nR1 a 0 1k\n.op\n.end\n", &r6);
}

test "a circuit on a PDK that sets no temperature is written with the PDK simulator's" {
    // ASAP7 is an HSPICE PDK (25 degrees); a sprack.Circuit on it written for
    // Xyce ran at Xyce's 27 with nothing said: nmos_rvt 113.40477 uA against
    // 113.55035 uA at 25 in Xyce 7.10 (issue 31). The writer now says 25.
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const circuit = "{\"title\":\"t\",\"dialect\":\"sprack\",\"defaults\":\"hspice\",\"stmts\":[{\"kind\":\"resistor\",\"name\":\"R1\",\"pos\":\"a\",\"neg\":\"0\",\"r\":\"1k\"},{\"kind\":\"op\"}]}";
    var r1: ir.Report = .init(a);
    const nl = try sprack.json.parseNetlist(a, circuit, &r1);
    const xy = try writeAs(a, "xyce", &nl, &r1);
    try testing.expectEqual(0, r1.count(.@"error"));
    try testing.expect(std.mem.indexOf(u8, xy, "tnom=25") != null);
    try testing.expect(std.mem.indexOf(u8, xy, "temp=25") != null);
    // The PDK's own simulator, or a circuit that says its temperatures: nothing added.
    var r2: ir.Report = .init(a);
    const hs = try writeAs(a, "hspice", &nl, &r2);
    try testing.expectEqual(0, r2.count(.@"error"));
    try testing.expect(std.mem.indexOf(u8, hs, "tnom") == null);
    const set = "{\"title\":\"t\",\"dialect\":\"sprack\",\"defaults\":\"hspice\",\"stmts\":[{\"kind\":\"options\",\"temp\":30,\"tnom\":30},{\"kind\":\"resistor\",\"name\":\"R1\",\"pos\":\"a\",\"neg\":\"0\",\"r\":\"1k\"},{\"kind\":\"op\"}]}";
    var r3: ir.Report = .init(a);
    const nl3 = try sprack.json.parseNetlist(a, set, &r3);
    const xy3 = try writeAs(a, "xyce", &nl3, &r3);
    try testing.expectEqual(0, r3.count(.@"error"));
    try testing.expect(std.mem.indexOf(u8, xy3, "tnom=25") == null and std.mem.indexOf(u8, xy3, "tnom=30") != null);
    // A circuit with no PDK means no simulator's defaults: nothing to report.
    var r4: ir.Report = .init(a);
    const bare = try sprack.json.parseNetlist(a, "{\"title\":\"t\",\"stmts\":[{\"kind\":\"op\"}]}", &r4);
    _ = try writeAs(a, "xyce", &bare, &r4);
    try testing.expectEqual(0, r4.count(.@"error"));
}

test "gshunt, cshunt and delmax" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const src = "t\n.option gshunt=1m cshunt=1n delmax=50n\ni1 0 a pwl(0 0 1p 1m)\nr1 a 0 1k\n.tran 1u 8u\n.end\n";
    // ngspice: gshunt loads nothing at an operating point; rshunt does.
    // No step-ceiling option: the .tran maximum step.
    var r1: ir.Report = .init(a);
    const ng = try tr(a, "hspice", "ngspice", src, &r1);
    try has(ng, "rshunt=1k cshunt=1n");
    try has(ng, ".tran 1u 8u 0 50n\n");
    try clean(&r1);
    try reported(&r1, .info, "options.delmax is written as tran.maxstep");
    var r2: ir.Report = .init(a);
    try has(try tr(a, "hspice", "hspice", src, &r2), "gshunt=1m cshunt=1n delmax=50n");
    try clean(&r2);
}

test ".option search finds includes in sprack project" {
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const base = try std.fmt.allocPrint(a, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    try tmp.dir.createDirPath(io, "in/dir");
    try tmp.dir.writeFile(io, .{ .sub_path = "in/top.sp", .data = "t\n.option search='dir'\n.include 'div.inc'\n.lib 'c.lib' tt\nv1 a 0 1\n.op\n.end\n" });
    try tmp.dir.writeFile(io, .{ .sub_path = "in/dir/div.inc", .data = "r1 a b 1k\n" });
    try tmp.dir.writeFile(io, .{ .sub_path = "in/dir/c.lib", .data = ".lib tt\nr2 b 0 3k\n.endl tt\n" });
    var log: std.Io.Writer.Allocating = .init(a);
    const sum = try sprack.project.run(io, testing.allocator, .{
        .from = sprack.find("hspice").?,
        .to = sprack.find("ngspice").?,
        .tops = &.{try std.fmt.allocPrint(a, "{s}/in/top.sp", .{base})},
        .out_dir = try std.fmt.allocPrint(a, "{s}/out", .{base}),
        .log = &log.writer,
    });
    try testing.expectEqual(0, sum.errors);
    const top = try tmp.dir.readFileAlloc(io, "out/top.sp", a, .unlimited);
    try has(top, ".include \"dir/div.inc\"\n");
    try has(top, ".lib \"dir/c.lib\" tt\n");
    try testing.expect(std.mem.indexOf(u8, top, "search") == null);
    _ = try tmp.dir.readFileAlloc(io, "out/dir/div.inc", a, .unlimited);
    // A single-file translation cannot resolve it: reported, not dropped.
    var r: ir.Report = .init(a);
    _ = try tr(a, "hspice", "ngspice", "t\n.option search='dir'\n.end\n", &r);
    try reported(&r, .@"error", "options.search");
}

test "HSPICE ABSV, ABSI and RELV are vntol, abstol and reltol" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    // ABSV and ABSI are VNTOL and ABSTOL in HSPICE: plain.
    var r: ir.Report = .init(a);
    try has(try tr(a, "hspice", "ngspice", "t\n.option absv=1e-6 absi=1e-12\n.end\n", &r), ".options abstol=1p vntol=1u\n");
    try clean(&r);
    // The one caveat is the TNOM and TEMP defaults.
    try testing.expectEqual(1, r.countCode(.caveat));
    // RELV bounds voltages only there; ngspice's reltol bounds currents too.
    var r2: ir.Report = .init(a);
    try has(try tr(a, "hspice", "ngspice", "t\n.option relv=1e-3\n.end\n", &r2), ".options reltol=1m\n");
    try clean(&r2);
    try reported(&r2, .warning, "options.reltol: HSPICE's RELTOL (RELV) bounds node voltages only");
    // Into HSPICE one reltol is RELTOL and RELI; within HSPICE, RELTOL alone.
    var r3: ir.Report = .init(a);
    try has(try tr(a, "ngspice", "hspice", "t\n.options vntol=1u abstol=1p reltol=1e-3\n.end\n", &r3), ".option reltol=1m reli=1m abstol=1p vntol=1u\n");
    try clean(&r3);
    try testing.expectEqual(1, r3.countCode(.caveat));
    var r4: ir.Report = .init(a);
    try has(try tr(a, "hspice", "hspice", "t\n.option relv=1e-3 absv=1u\n.end\n", &r4), ".option reltol=1m vntol=1u\n");
    try clean(&r4);
    // RELV and RELTOL are one option: two values are a loss.
    var r5: ir.Report = .init(a);
    _ = try tr(a, "hspice", "ngspice", "t\n.option relv=1e-3 reltol=2e-3\n.end\n", &r5);
    try reported(&r5, .@"error", "options.reltol is given twice with different values");
}

test "HSPICE GMINDC and GMIN are one gmin elsewhere" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var r: ir.Report = .init(a);
    try has(try tr(a, "hspice", "ngspice", "t\n.option gmindc=1e-9\n.end\n", &r), ".options gmin=1n\n");
    try clean(&r);
    try reported(&r, .warning, "options.gmindc: HSPICE's GMINDC acts in DC");
    // Equal values say one gmin; different ones cannot both be said.
    var r2: ir.Report = .init(a);
    try has(try tr(a, "hspice", "ngspice", "t\n.option gmin=1n gmindc=1n\n.end\n", &r2), ".options gmin=1n\n");
    try clean(&r2);
    var r3: ir.Report = .init(a);
    try has(try tr(a, "hspice", "spectre", "t\n.option gmin=1n gmindc=1p\n.end\n", &r3), "options gmin=1n\n");
    try reported(&r3, .@"error", "options: gmin = 1n and gmindc = 1p are both 'gmin' in spectre");
    // ngspice's gmin is both in HSPICE; HSPICE's own GMINDC stays GMINDC.
    var r4: ir.Report = .init(a);
    try has(try tr(a, "ngspice", "hspice", "t\n.options gmin=1e-9\n.end\n", &r4), ".option gmin=1n gmindc=1n\n");
    try clean(&r4);
    var r5: ir.Report = .init(a);
    try has(try tr(a, "hspice", "hspice", "t\n.option gmindc=1e-9\n.end\n", &r5), ".option gmindc=1n\n");
    try clean(&r5);
}

test "HSPICE METHOD=BDF is gear elsewhere, with a caveat; POST is dropped" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var r: ir.Report = .init(a);
    try has(try tr(a, "hspice", "ngspice", "t\n.option method=bdf post\n.tran 1n 1u\n.end\n", &r), ".options method=gear\n");
    try clean(&r);
    try reported(&r, .warning, "options.method: HSPICE's BDF is not its GEAR");
    try reported(&r, .info, "options: 'post' is not written");
    var r2: ir.Report = .init(a);
    try has(try tr(a, "hspice", "spectre", "t\n.option method=bdf\n.tran 1n 1u\n.end\n", &r2), "method=gear2");
    try clean(&r2);
    // GEAR is GEAR: no caveat. Within HSPICE, both are kept.
    var r3: ir.Report = .init(a);
    _ = try tr(a, "hspice", "ngspice", "t\n.option method=gear\n.tran 1n 1u\n.end\n", &r3);
    try testing.expect(!r3.contains(.warning, "BDF"));
    var r4: ir.Report = .init(a);
    try has(try tr(a, "hspice", "hspice", "t\n.option method=bdf post\n.end\n", &r4), ".option method=bdf post\n");
    try clean(&r4);
}

test "HSPICE RELI and GMINDC that repeat reltol and gmin read back as one value" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var r: ir.Report = .init(a);
    try has(try tr(a, "hspice", "ngspice", "t\n.option reltol=1m reli=1m gmin=1n gmindc=1n\n.end\n", &r), ".options reltol=1m gmin=1n\n");
    try clean(&r);
    // A RELI of its own has no counterpart elsewhere.
    var r2: ir.Report = .init(a);
    _ = try tr(a, "hspice", "ngspice", "t\n.option reltol=1m reli=1e-2\n.end\n", &r2);
    try reported(&r2, .@"error", "options: 'reli=0.01' has no spelling in ngspice");
}

test "HSPICE's step cap is .OPTION DELMAX, and a fourth .TRAN number is nothing" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    // Written as the option, on the first options statement there is (here
    // the one that says ngspice's nominal temperature), or one of its own.
    var r: ir.Report = .init(a);
    const hs = try tr(a, "ngspice", "hspice", "t\nr1 a 0 1k\n.tran 2n 50n 0 0.05n\n.end\n", &r);
    try has(hs, ".option abstol=1p vntol=1u tnom=27 delmax=0.05n\n");
    try has(hs, ".tran 2n 50n start=0\n");
    // A netlist with no options statement gets one.
    var r0: ir.Report = .init(a);
    const nl = try readAs(a, "hspice", "t\nr1 a 0 1k\n.tran 2n 50n\n.end\n", &r0);
    for (@constCast(nl.stmts)) |*st| {
        if (st.kind == .tran) try st.set(a, sprack.schema.slot(.tran, "maxstep"), .{ .num = .init("50", -12) });
    }
    var aw: std.Io.Writer.Allocating = .init(a);
    try sprack.write(a, sprack.find("hspice").?, &aw.writer, &nl, &r0);
    try has(aw.written(), ".option delmax=50p\n.tran 2n 50n\n");
    try testing.expectEqual(0, r.count(.@"error"));
    // Read back as the cap by each target.
    const src = "t\n.option delmax=0.05n\nr1 a 0 1k\n.tran 2n 50n\n.end\n";
    var r1: ir.Report = .init(a);
    try has(try tr(a, "hspice", "xyce", src, &r1), ".tran 2n 50n 0 0.05n\n");
    try reported(&r1, .info, "options.delmax is written as tran.maxstep");
    try testing.expectEqual(0, r1.count(.@"error"));
    var r2: ir.Report = .init(a);
    try has(try tr(a, "hspice", "spectre", src, &r2), "tran1 tran step=2n stop=50n maxstep=0.05n\n");
    var r3: ir.Report = .init(a);
    try has(try tr(a, "hspice", "vacask", src, &r3), "analysis tran1 tran step=2n stop=50n maxstep=0.05n\n");
    var r4: ir.Report = .init(a);
    try has(try tr(a, "hspice", "ltspice", src, &r4), ".tran 2n 50n 0 0.05n\n");
    // The fourth number caps nothing in HSPICE, so no cap is carried.
    var r5: ir.Report = .init(a);
    try has(try tr(a, "hspice", "xyce", "t\nr1 a 0 1k\n.tran 2n 50n 0 0.05n\n.end\n", &r5), ".tran 2n 50n 0\n");
    try reported(&r5, .info, "tran: HSPICE takes a fourth .TRAN number that is no second segment as nothing");
    // One option holds for every .tran: another cap has no place, and a
    // .tran without one is told.
    var r6: ir.Report = .init(a);
    const two = try tr(a, "ngspice", "hspice", "t\nr1 a 0 1k\n.tran 2n 50n 0 0.05n\n.tran 2n 80n\n.tran 2n 90n 0 0.05n\n.tran 2n 99n 0 1n\n.end\n", &r6);
    try has(two, ".option abstol=1p vntol=1u tnom=27 delmax=0.05n\n");
    try has(two, ".tran 2n 50n start=0\n.tran 2n 80n\n.tran 2n 90n start=0\n");
    try reported(&r6, .warning, "tran.maxstep is not given: hspice says it once for the whole netlist (options.delmax), so the 0.05n another tran gives holds here too");
    try reported(&r6, .@"error", "tran.maxstep = 1n has no spelling in hspice");
    try testing.expectEqual(1, r6.count(.@"error"));
}

test "an option the target reads and does nothing with is a note, not a loss (inert into)" {
    // Run in circuit-spice: each is read without a word, and moves nothing.
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var r: ir.Report = .init(a);
    const deck = "t\n.options list post=1 lvlcod=2\nI1 0 a DC 1m m=3\nR1 a 0 1k\n.op\n.end\n";
    _ = try tr(a, "ngspice", "espice", deck, &r);
    try reported(&r, .info, "options: 'list' is not written: ESpice reads it for ngspice's sake");
    try reported(&r, .info, "options: 'post=1' is not written: ESpice reads it for ngspice's sake");
    // One it does not know is a loss as before.
    try reported(&r, .@"error", "options: 'lvlcod=2' has no spelling in espice");
    try testing.expectEqual(1, r.count(.@"error"));
    // Without the word a line speaks of its own dialect's netlists alone:
    // CDL's `inert isource *` says nothing of a current three times as large.
    var r2: ir.Report = .init(a);
    _ = try tr(a, "ngspice", "cdl", deck, &r2);
    try reported(&r2, .@"error", "isource: 'm=3' has no spelling in cdl");
}

test "the values of one parameter have commas or blanks between them (vectors comma except)" {
    // circuit-spice takes the 2 of `q1 c b 0 qm ic=0.7 2` for an area and refuses
    // the comma in `tc=1m, 1u`; ngspice 47 reads both as they are meant.
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var r: ir.Report = .init(a);
    const deck = "t\nR1 d 0 1k tc=1m 1u\nM1 d g 0 0 mm w=1u l=1u ic=1 0 1\n" ++
        ".model mm nmos level=1\n.end\n";
    const es = try tr(a, "ngspice", "espice", deck, &r);
    try has(es, "tc1=1m tc2=1u\n");
    try has(es, "ic=1, 0, 1\n");
    try has(try tr(a, "ngspice", "ngspice", deck, &r), "ic=1 0 1\n");
}
