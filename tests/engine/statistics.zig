const std = @import("std");
const sprack = @import("sprack");
const testing = std.testing;
const ir = sprack.ir;
const Arena = std.heap.ArenaAllocator;
const helpers = @import("helpers.zig");
const readAs = helpers.readAs;
const writeAs = helpers.writeAs;
const has = helpers.has;
const reported = helpers.reported;
const clean = helpers.clean;
const tr = helpers.tr;
const jsonOf = helpers.jsonOf;
const countKind = helpers.countKind;
const writeLib = helpers.writeLib;
const sameBack = helpers.sameBack;

test "Xyce's reserved names: renamed in sweeps, data columns and alters; temper and hertz are shadowed" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var r1: ir.Report = .init(a);
    try has(try tr(a, "ngspice", "xyce", "t\n.param vt=3.5m\nV1 a 0 1\nR1 a 0 {1k*(1+vt)}\n.dc vt 1m 5m 1m\n.end\n", &r1), ".dc vt__p 1m 5m 1m\n");
    var r2: ir.Report = .init(a);
    const xy = try tr(a, "hspice", "xyce", "t\n.param vt=3.5m\nV1 a 0 1\nR1 a 0 '1k*(1+vt)'\n.tran 1n 10n sweep vt 1m 5m 1m\n.data d1 vt\n+ 1m\n+ 2m\n.enddata\n.end\n", &r2);
    try has(xy, ".step vt__p 1m 5m 1m\n");
    try has(xy, ".data d1 vt__p 1m 2m\n");
    // Spectre's temper and hertz are parameters, not its variables (temp).
    const sp = "simulator lang=spectre\nparameters temper=4 hertz=3\nV1 (a 0) vsource dc=1\nR1 (a 0) resistor r=1k*temper+hertz+temp\nop1 dc\n";
    var r3: ir.Report = .init(a);
    const sx = try tr(a, "spectre", "xyce", sp, &r3);
    try has(sx, ".param temper__p=4 hertz__p=3\n");
    try has(sx, "R1 a 0 {1k*temper__p+hertz__p+temp}\n");
    try reported(&r3, .info, "parameter 'temper' is written as 'temper__p'");
    var r4: ir.Report = .init(a);
    try has(try tr(a, "spectre", "spectre", sp, &r4), "R1 (a 0) resistor r=1k*temper+hertz+temp\n");
    // ngspice takes both words for its variables: an error each.
    var r5: ir.Report = .init(a);
    try has(try tr(a, "spectre", "ngspice", sp, &r5), "R1 a 0 {1k*temper+hertz+temper}\n");
    try reported(&r5, .@"error", "the parameter 'temper' is a variable of ngspice under that name");
    try reported(&r5, .@"error", "the parameter 'hertz' is a variable of ngspice under that name");
}

test "SPICE lines that only parse by trying alternatives" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var report: ir.Report = .init(a);
    const nl = try readAs(a, "ngspice",
        \\t
        \\.model qmod npn bf=100
        \\.model rmod r rsh=100
        \\Q1 c b e qmod
        \\Q2 c b e sub qmod
        \\Q3 c b e qmod 2
        \\Q4 c b e sub qmod 2
        \\R1 a b 1k
        \\R2 a b rmod l=10u w=1u
        \\R3 a b 1k rmod
        \\X1 a b c amp
        \\X2 a amp gain=2
        \\.end
    , &report);
    try testing.expectEqual(0, countKind(nl, .@"opaque"));
    const q = nl.stmts[2..6];
    for (q) |s| try testing.expectEqualStrings("qmod", s.get("master").atom);
    try testing.expect(q[0].get("s") == .none and q[0].get("area") == .none);
    try testing.expectEqualStrings("sub", q[1].get("s").atom);
    try testing.expect(q[2].get("s") == .none and q[2].get("area") == .num);
    try testing.expectEqualStrings("sub", q[3].get("s").atom);
    try testing.expect(q[3].get("area") == .num);
    try testing.expect(nl.stmts[6].get("r") == .num and nl.stmts[6].get("master") == .none);
    try testing.expect(nl.stmts[7].get("r") == .none);
    try testing.expectEqualStrings("rmod", nl.stmts[7].get("master").atom);
    try testing.expect(nl.stmts[8].get("r") == .num);
    try testing.expectEqualStrings("rmod", nl.stmts[8].get("master").atom);
    try testing.expectEqual(3, nl.stmts[9].get("nodes").list.len);
    try testing.expectEqualStrings("amp", nl.stmts[10].get("master").atom);

    // HSPICE: a bare name is a parameter unless a model of that name exists.
    var r2: ir.Report = .init(a);
    const hs = try readAs(a, "hspice",
        \\t
        \\.model rmod r rsh=100
        \\R1 a b rval
        \\R2 a b rmod l=10u
        \\.end
    , &r2);
    try testing.expectEqualStrings("rval", hs.stmts[1].get("r").expr);
    try testing.expect(hs.stmts[2].get("r") == .none);
    try testing.expectEqualStrings("rmod", hs.stmts[2].get("master").atom);
}

test "VACASK control block and sweep" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var report: ir.Report = .init(a);
    const xy = try tr(a, "vacask", "xyce",
        \\RC excited by a pulse
        \\model res sp_resistor
        \\model cap sp_capacitor
        \\model v vsource
        \\ground 0
        \\r1 (1 2) res r=1k
        \\c1 (2 0) cap c=1u
        \\v1 (1 0) v type="pulse" val0=0 val1=5 rise=1u delay=1m
        \\control
        \\  sweep vsw instance="v1" parameter="dc" from=0.5 to=0.9 step=0.05
        \\  analysis op2 op
        \\  analysis tran1 tran stop=10m step=1u
        \\  postprocess(PYTHON, "runme.py")
        \\endc
    , &report);
    // User-named models of built-in modules resolve to the right device letters.
    try has(xy, ".model res r\n");
    try has(xy, "r1 1 2 1k res\n");
    try has(xy, "c1 2 0 1u cap\n");
    try has(xy, "v1 1 0 pulse(0 5 1m 1u)\n");
    try has(xy, ".dc v1 0.5 0.9 0.05\n");
    try has(xy, ".tran 1u 10m\n");
    try has(xy, "* [sprack] not written: postprocess (PYTHON, \"runme.py\")\n");
    // A VACASK pulse without fall or width is not the SPICE pulse of the same words.
    // The swept op and the tran are two analyses: Xyce runs only the last.
    try testing.expectEqual(5, report.count(.@"error"));
    try reported(&report, .@"error", "dc: one of 2 analyses in this netlist (dc, tran); Xyce 7.10 runs one analysis a netlist");
    try reported(&report, .@"error", "vsource.fall is not given: a VACASK pulse without a fall time never falls");
    try reported(&report, .@"error", "vsource.width is not given: a VACASK pulse without a width has no flat top");
    try reported(&report, .info, "model 'v' only names a built-in vsource");
}

test "statistics: Spectre blocks, SPICE random functions, HSPICE variation" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const scs =
        \\// t
        \\parameters x=1 y=2 z=3
        \\statistics {
        \\process {
        \\vary x dist=gauss std=0.1
        \\vary y dist=unif N=0.2
        \\}
        \\mismatch {
        \\vary z dist=gauss std=0.05
        \\}
        \\correlate param=[x y] cc=0.5
        \\}
        \\
    ;
    // Read and written back the same.
    var r1: ir.Report = .init(a);
    const same = try tr(a, "spectre", "spectre", scs, &r1);
    try clean(&r1);
    try has(same, "statistics {\nprocess {\nvary x dist=gauss std=0.1\nvary y dist=unif N=0.2\n}\nmismatch {\nvary z dist=gauss std=0.05\n}\ncorrelate param=[x y] cc=0.5\n}\n");
    // Process variations become random functions where the parameter is
    // defined; a mismatch variation and a correlation have no SPICE form.
    var r2: ir.Report = .init(a);
    const ng = try tr(a, "spectre", "ngspice", scs, &r2);
    try has(ng, ".param x={agauss(1, 0.1, 1)} y={aunif(2, 0.2)} z=3\n");
    try reported(&r2, .@"error", "statement 'statistics' cannot be written for ngspice");
    try reported(&r2, .warning, "vary x: written as a random function");
    var r3: ir.Report = .init(a);
    const hs = try tr(a, "spectre", "hspice", scs, &r3);
    try has(hs, ".param x='agauss(1, 0.1, 1)'");
    try reported(&r3, .@"error", "statement 'correlate' cannot be written for hspice");

    // Random functions into Spectre: a whole-parameter call keeps the
    // parameter and varies it per run; a call inside a subcircuit is a new
    // parameter varied per instance, with ngspice's zero-sigma case kept.
    const lib =
        \\.lib tt
        \\.param p1 = agauss(1k, 100, 1) n0 = 0
        \\.subckt rr a b
        \\r1 a b {agauss(1k, 100, n0)}
        \\r2 a b {gauss(1k, 0.1, 1)}
        \\.ends
        \\.endl tt
        \\
    ;
    var r4: ir.Report = .init(a);
    const sp = try writeLib(a, "ngspice", "spectre", lib, &r4);
    try clean(&r4);
    try has(sp, "parameters p1=1k n0=0\n");
    try has(sp, "r1 (a b) resistor r=((1k + ((n0) == 0 ? 0 : (100)/(n0))*sprack_rv_rr_r1))\n");
    try has(sp, "r2 (a b) resistor r=((1k)*(1 + 0.1*sprack_rv_rr_r2))\n");
    try has(sp, "parameters sprack_rv_rr_r1=0 sprack_rv_rr_r2=0\nstatistics {\nprocess {\nvary p1 dist=gauss std=100\n}\nmismatch {\nvary sprack_rv_rr_r1 dist=gauss std=1\nvary sprack_rv_rr_r2 dist=gauss std=1\n}\n}\nendsection tt\n");
    try reported(&r4, .warning, "written as spectre statistics variations");

    // HSPICE's .VARIATION varies model parameters, absolutely or in percent.
    const hsv =
        \\t
        \\.model rm r rsh=1
        \\.variation
        \\.global_variation
        \\r rm rsh=0.1
        \\.end_global_variation
        \\.local_variation
        \\r rm rsh=5 %
        \\.end_local_variation
        \\.end_variation
        \\.end
        \\
    ;
    var r5: ir.Report = .init(a);
    const back = try tr(a, "hspice", "hspice", hsv, &r5);
    try clean(&r5);
    try has(back, ".variation\n.global_variation\nr rm rsh=0.1\n.end_global_variation\n.local_variation\nr rm rsh=5 %\n.end_local_variation\n.end_variation\n");
    var r6: ir.Report = .init(a);
    _ = try tr(a, "hspice", "spectre", hsv, &r6);
    try reported(&r6, .@"error", "vary.model = rm has no spelling in spectre");
}

test "HSPICE dev/gauss= and names Xyce keeps for itself" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const src = "t\n.param vt=3.5m\n.param czero=1p dev/gauss=0.1p\nC1 a 0 {czero}\n.end\n";
    var r1: ir.Report = .init(a);
    const xy = try tr(a, "ngspice", "xyce", src, &r1);
    try has(xy, ".param vt__p=3.5m\n.param czero={agauss(1p, 0.1p, 1)}\n");
    try reported(&r1, .warning, "dev/gauss=");
    try reported(&r1, .info, "parameter 'vt' is written as 'vt__p'");
    // Into Spectre the variation becomes a statistics block.
    var r2: ir.Report = .init(a);
    const sp = try tr(a, "ngspice", "spectre", src, &r2);
    try has(sp, "vary czero dist=gauss std=0.1p\n");
    // HSPICE reads the form itself.
    var r3: ir.Report = .init(a);
    try has(try tr(a, "ngspice", "hspice", src, &r3), "dev/gauss=0.1p");

    // Several on one card: each is the variation of the parameter before
    // it, in a subcircuit (per instance) and at the top level (per run).
    const two = "t\n.param a=1 dev/gauss=0.1 b=2 dev/gauss=0.2\n.subckt s p n\n.param\n+ x=1k dev/gauss=10\n+ y=2 dev/gauss=0.2\nR1 p n {x*y}\n.ends\nX1 p 0 s\nR2 p 0 {a*b}\n.end\n";
    var r5: ir.Report = .init(a);
    const sp2 = try tr(a, "ngspice", "spectre", two, &r5);
    try has(sp2, "vary a dist=gauss std=0.1\nvary b dist=gauss std=0.2\n");
    try has(sp2, "parameters x=((1k + 10*sprack_rv_s_x)) y=((2 + 0.2*sprack_rv_s_y))\n");
    try has(sp2, "mismatch {\nvary sprack_rv_s_x dist=gauss std=1\nvary sprack_rv_s_y dist=gauss std=1\n}\n");
    try testing.expectEqual(0, r5.count(.@"error"));
    var r6: ir.Report = .init(a);
    // For Xyce the subcircuit's own parameters go on its header (`hoist param`).
    try has(try tr(a, "ngspice", "xyce", two, &r6), ".subckt s p n params: x={agauss(1k, 10, 1)} y={agauss(2, 0.2, 1)}\n");
    try testing.expectEqual(0, r6.count(.@"error"));
    // A parameter given twice is still told, with variations between.
    var r7: ir.Report = .init(a);
    _ = try tr(a, "ngspice", "spectre", "t\n.param a=1 dev/gauss=0.1 a=2 dev/gauss=0.2\nR1 p 0 {a}\n.end\n", &r7);
    try reported(&r7, .@"error", "parameter 'a' is defined twice");
}

test "statistics: a variation said the other way reads back that way, and one note for the file says so" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    // Random functions as a statistics block: the note is the only entry
    // that explains the block read back (`tr` fails on a difference with none).
    var r1: ir.Report = .init(a);
    _ = try tr(a, "ngspice", "spectre", "t\n.param vth={agauss(0.4, 0.01, 3)} tox={aunif(2n, 0.1n)}\n.subckt s a b\nR1 a b {gauss(1k, 0.1, 1)}\n.ends\n.end\n", &r1);
    try reported(&r1, .info, "3 parameters varied in a statistics block in place of a random function; spectre reads back the block, not the function");
    try testing.expectEqual(1, r1.countCode(.oneway));
    // A statistics block as random functions.
    var r2: ir.Report = .init(a);
    const ng = try tr(a, "spectre", "ngspice", "// t\nparameters vth=0.4 tox=2n\nstatistics {\nprocess {\nvary vth dist=gauss std=0.01\nvary tox dist=unif N=0.1n\n}\n}\n", &r2);
    try has(ng, ".param vth={agauss(0.4, 0.01, 1)} tox={aunif(2n, 0.1n)}\n");
    try clean(&r2);
    try reported(&r2, .info, "2 parameters varied by a random function in the definition, in place of a variation given separately; ngspice reads back the function, not the variation");
    try testing.expectEqual(1, r2.countCode(.oneway));
    // HSPICE's dev/gauss= as a random function.
    var r3: ir.Report = .init(a);
    _ = try tr(a, "ngspice", "xyce", "t\n.param czero=1p dev/gauss=0.1p\nC1 a 0 {czero}\n.end\n", &r3);
    try reported(&r3, .info, "1 parameter varied by a random function in the definition, in place of a variation given separately; xyce reads back the function, not the variation");
    // Nothing varied, nothing said.
    var r4: ir.Report = .init(a);
    _ = try tr(a, "ngspice", "spectre", "t\n.param vth=0.4\n.end\n", &r4);
    _ = try tr(a, "spectre", "ngspice", "// t\nparameters vth=0.4\n", &r4);
    try testing.expectEqual(0, r4.items.items.len);
}

test "statistics: the block's own parameters are a loss where its variations are random functions" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    // No grammar reads or writes them: the block is `statistics {` in
    // Spectre and `.variation` in HSPICE, with no value of its own.
    var rj: ir.Report = .init(a);
    const with = try sprack.json.parseNetlist(a, "{\"title\":\"t\",\"stmts\":[{\"kind\":\"statistics\",\"params\":[[\"k1\",1],[\"flag\",null]]}]}", &rj);
    const bare = try sprack.json.parseNetlist(a, "{\"title\":\"t\",\"stmts\":[{\"kind\":\"statistics\"}]}", &rj);
    try testing.expectEqual(0, rj.items.items.len);
    // (Spectre is the one that keeps the block: its writer says the same.)
    for ([_][]const u8{ "ngspice", "xyce", "vacask", "hspice", "spectre" }) |to| {
        errdefer std.debug.print("to {s}\n", .{to});
        var r1: ir.Report = .init(a);
        _ = try writeAs(a, to, &with, &r1);
        try reported(&r1, .@"error", try std.fmt.allocPrint(a, "statistics: 'k1=1' has no spelling in {s}", .{to}));
        try reported(&r1, .@"error", try std.fmt.allocPrint(a, "statistics: 'flag' has no spelling in {s}", .{to}));
        try testing.expectEqual(2, r1.countCode(.loss));
        // A block that says nothing is nothing to write, and no loss.
        var r2: ir.Report = .init(a);
        _ = try writeAs(a, to, &bare, &r2);
        try testing.expectEqual(0, r2.items.items.len);
    }
}

test "Monte Carlo: Spectre montecarlo, HSPICE monte=, Xyce .sampling" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const scs = "// t\nr1 (a 0) resistor r=1k\nmc1 montecarlo numruns=30 seed=1 {\ntr1 tran stop=1u\n}\n";
    var r1: ir.Report = .init(a);
    try has(try tr(a, "spectre", "spectre", scs, &r1), "mc1 montecarlo numruns=30 seed=1 {\ntr1 tran stop=1u\n}\n");
    try clean(&r1);
    var r2: ir.Report = .init(a);
    try has(try tr(a, "spectre", "hspice", scs, &r2), ".tran '1u/1000' 1u sweep monte=30\n");
    try reported(&r2, .warning, "HSPICE takes the Monte Carlo seed from .OPTION SEED");
    var r3: ir.Report = .init(a);
    const sp = try tr(a, "hspice", "spectre", "t\nr1 a 0 1k\n.tran 1n 1u sweep monte=30\n.end\n", &r3);
    try clean(&r3);
    try has(sp, "montecarlo numruns=30 variations=all {\ntran1 tran step=1n stop=1u\n}\n");
    var r4: ir.Report = .init(a);
    const xy = try tr(a, "spectre", "xyce", scs, &r4);
    try clean(&r4);
    try has(xy, ".sampling useexpr=true\n.options samples numsamples=30 seed=1\n.tran {1u/1000} 1u\n");
    var r5: ir.Report = .init(a);
    try has(try tr(a, "xyce", "spectre", xy, &r5), "montecarlo numruns=30 seed=1 variations=all {\n");
    var r6: ir.Report = .init(a);
    _ = try tr(a, "spectre", "ngspice", scs, &r6);
    try reported(&r6, .@"error", "ngspice has no Monte Carlo statement");
}

test "sweeps: what a .dc sweeps decides how it is written" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var r: ir.Report = .init(a);
    // A parameter of the netlist.
    const param = "t\n.param rv=1k\nV1 a 0 1\nR1 a 0 rv\n.dc rv 1k 10k 1k\n.end\n";
    try has(try sameBack(a, "hspice", "spectre", param, &r), "dc1 dc param=rv start=1k stop=10k step=1k\n");
    try has(try sameBack(a, "hspice", "vacask", param, &r), "sweep sweep1 instance=\"__topinst__\" parameter=\"rv\" from=1k to=10k mode=\"lin\" points=9\n");
    try has(try sameBack(a, "hspice", "xyce", param, &r), ".dc rv 1k 10k 1k\n");
    try clean(&r);
    var r1: ir.Report = .init(a);
    _ = try tr(a, "hspice", "ngspice", param, &r1);
    try reported(&r1, .@"error", "no ngspice form of this statement");
    // A resistor: its resistance, which Spectre and VACASK sweep when no
    // instance parameter is named (param=dc is a source's).
    var r2: ir.Report = .init(a);
    const res = "t\nV1 a 0 1\nR1 a 0 1k\n.dc R1 1k 3k 1k\n.end\n";
    try has(try sameBack(a, "ngspice", "spectre", res, &r2), "dc1 dc dev=R1 start=1k stop=3k step=1k\n");
    try has(try sameBack(a, "ngspice", "vacask", res, &r2), "sweep sweep1 instance=\"R1\" from=1k to=3k mode=\"lin\" points=2\n");
    try clean(&r2);
    // An instance parameter that is not the instance's own value has no SPICE form.
    var r3: ir.Report = .init(a);
    _ = try tr(a, "spectre", "ngspice", "// t\nV1 (a 0) vsource dc=1 mag=1\nR1 (a 0) resistor r=1k\nd1 dc dev=V1 param=mag start=0 stop=1 step=0.5\n", &r3);
    try reported(&r3, .@"error", "dc.devparam = mag");
    var r4: ir.Report = .init(a);
    _ = try sameBack(a, "spectre", "vacask", "// t\nV1 (a 0) vsource dc=1\nR1 (a 0) resistor r=1k\nd1 dc dev=R1 param=r start=1k stop=2k step=1k\n", &r4);
    try clean(&r4);
    // The temperature as the outer loop.
    var r5: ir.Report = .init(a);
    const temp = "t\nV1 a 0 1\nR1 a 0 1k\n.dc V1 0 1 0.5 temp 0 50 25\n.end\n";
    try has(try sameBack(a, "ngspice", "spectre", temp, &r5), "sweep1 sweep param=temp start=0 stop=50 step=25 {\ndc1 dc dev=V1 start=0 stop=1 step=0.5\n}\n");
    try has(try sameBack(a, "ngspice", "vacask", temp, &r5), "sweep outer1 option=\"temp\" from=0 to=50 mode=\"lin\" points=2\n");
    try has(try sameBack(a, "ngspice", "xyce", temp, &r5), ".dc V1 0 1 0.5 temp 0 50 25\n");
    try clean(&r5);
}

test "sweeps: ranges by points, lists, keywords and tables" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var r: ir.Report = .init(a);
    const dec = "t\nV1 a 0 1\nR1 a 0 1k\n.dc V1 dec 2 1 100\n.end\n";
    try has(try sameBack(a, "hspice", "xyce", dec, &r), ".dc dec V1 1 100 2\n");
    try has(try sameBack(a, "hspice", "spectre", dec, &r), "dc1 dc dev=V1 start=1 stop=100 dec=2\n");
    try has(try sameBack(a, "hspice", "vacask", dec, &r), "from=1 to=100 mode=\"dec\" points=2\n");
    // LIN counts points in HSPICE, intervals in Spectre and VACASK.
    const lin = "t\nV1 a 0 1\nR1 a 0 1k\n.dc V1 lin 5 0 1\n.end\n";
    try has(try sameBack(a, "hspice", "spectre", lin, &r), "dc1 dc dev=V1 start=0 stop=1 lin=4\n");
    try has(try sameBack(a, "hspice", "vacask", lin, &r), "from=0 to=1 mode=\"lin\" points=4\n");
    // POI: a count, then the points; a second sweep may follow.
    const poi = "t\nV1 a 0 1\nI1 0 a 0\nR1 a 0 1k\n.dc V1 poi 3 0.5 -1 2 I1 lin 2 0 1m\n.end\n";
    try has(try sameBack(a, "hspice", "hspice", poi, &r), ".dc V1 poi 3 0.5 -1 2 I1 lin 2 0 1m\n");
    try has(try sameBack(a, "hspice", "spectre", poi, &r), "sweep1 sweep dev=I1 start=0 stop=1m lin=1 {\ndc1 dc dev=V1 values=[0.5 -1 2]\n}\n");
    try has(try sameBack(a, "spectre", "xyce", "// t\nV1 (a 0) vsource dc=1\nR1 (a 0) resistor r=1k\nd1 dc dev=V1 values=[1 5 7]\n", &r), ".dc list V1 1 5 7\n");
    // START= STOP= STEP= is read, and written positionally.
    try has(try tr(a, "hspice", "hspice", "t\nV1 a 0 1\n.dc V1 start=0 stop=1 step=0.25\n.end\n", &r), ".dc V1 0 1 0.25\n");
    // A table, and a sweep over its rows.
    const data = "t\n.param rl=1k\nV1 a 0 1\nR1 a 0 rl\n.data rows rl V1\n+ 1k 1\n+ 3k 2\n.enddata\n.dc data=rows\n.end\n";
    try has(try sameBack(a, "hspice", "xyce", data, &r), ".data rows rl V1 1k 1 3k 2\n.enddata\n.dc data=rows\n");
    try clean(&r);
}

test "sweeps: a sweep whose stop is its start" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var r: ir.Report = .init(a);
    // Spectre refuses stop = start; its one point goes in values=.
    const src = "t\nV1 a 0 1 ac 1\nR1 a b 1k\nC1 b 0 1n\n.dc V1 1 1 0.25\n.ac lin 1 1k 1k\n.noise v(b) V1 dec 4 100 100\n.end\n";
    const sp = try sameBack(a, "ngspice", "spectre", src, &r);
    try has(sp, "dc1 dc dev=V1 start=1 step=0.25 values=[1]\n");
    try has(sp, "ac1 ac start=1k lin=0 values=[1k]\n");
    try has(sp, "noise1 (b 0) noise iprobe=V1 start=100 dec=4 values=[100]\n");
    try clean(&r);
    // Xyce runs only the last of the three (docs: grammars/xyce.spgrammar, unique).
    var rx: ir.Report = .init(a);
    try has(try sameBack(a, "ngspice", "xyce", src, &rx), ".dc V1 1 1 0.25\n");
    try testing.expectEqual(3, rx.count(.@"error"));
    try reported(&rx, .@"error", "noise: one of 3 analyses in this netlist (dc, ac, noise)");
}

test "sweeps: a step repeats the analyses it holds" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var r: ir.Report = .init(a);
    // A .step line sweeps every analysis; nested, the first is the outer loop.
    const src = "t\n.param rv=1k\nV1 a 0 1\nR1 a b 1k\nR2 b 0 {rv}\n.step param rv list 1k 3k\n.step temp list -40 85\n.op\n.tran 1n 10n\n.end\n";
    const sp = try sameBack(a, "ltspice", "spectre", src, &r);
    try has(sp, "swp1 sweep param=rv values=[1k 3k] {\nswp2 sweep param=temp values=[-40 85] {\nop1 dc\ntran1 tran step=1n stop=10n\n}\n}\n");
    try has(try sameBack(a, "ltspice", "xyce", src, &r), ".step rv list 1k 3k\n.step temp list -40 85\n.op\n.tran 1n 10n\n");
    try has(try sameBack(a, "ltspice", "ltspice", src, &r), ".step param rv list 1k 3k\n.step temp list -40 85\n");
    try clean(&r);
    // HSPICE's .TEMP with several values is a step over the temperature.
    var r2: ir.Report = .init(a);
    try has(try sameBack(a, "hspice", "xyce", "t\nR1 a 0 1k\nI1 0 a 1m\n.temp -55 25 125\n.op\n.end\n", &r2), ".step temp list -55 25 125\n.op\n");
    try clean(&r2);
    // A sweep around one analysis of several is not a .step.
    var r3: ir.Report = .init(a);
    _ = try tr(a, "spectre", "xyce", "// t\nV1 (a 0) vsource dc=1 mag=1\nR1 (a 0) resistor r=1k\nswp1 sweep param=temp values=[0 50] {\nop1 dc\n}\nac1 ac start=1 stop=1k dec=10\n", &r3);
    try reported(&r3, .@"error", "a xyce sweep applies to every analysis of the netlist");
    // Where a sweep is one line per analysis, there is no step.
    var r4: ir.Report = .init(a);
    _ = try tr(a, "ltspice", "vacask", src, &r4);
    try reported(&r4, .@"error", "VACASK has no sweep of the whole netlist");
    // A .TEMP list in a deck with no analysis repeats nothing.
    var r5: ir.Report = .init(a);
    _ = try tr(a, "hspice", "xyce", "t\nR1 a 0 1k\n.temp -40 85\n.end\n", &r5);
    try reported(&r5, .@"error", "no analysis for the xyce sweep to repeat");
}

test "reruns with cumulative edits, in each dialect's form" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var r: ir.Report = .init(a);
    const src = "t\n.param ra=1k\nV1 a 0 1\nR1 a b 'ra'\nR2 b 0 1k\n.op\n.alter one\n.param ra=3k\n.alter two\n.temp 75\n.end\n";
    const nl = try readAs(a, "hspice", src, &r);
    try testing.expectEqual(2, countKind(nl, .alter));
    try has(try sameBack(a, "hspice", "hspice", src, &r), ".op\n.alter one\n.param ra=3k\n.alter two\n.temp 75\n.end\n");
    // Spectre runs analyses where they stand: each altergroup is followed by them.
    try has(try sameBack(a, "hspice", "spectre", src, &r), "op1 dc\none altergroup {\nparameters ra=3k\n}\nop2 dc\ntwo altergroup {\nsprackOptions2 options temp=75\n}\nop3 dc\n");
    try clean(&r);
    // Xyce: a .step over a table, a row for the netlist and one per alter.
    var r1: ir.Report = .init(a);
    try has(try tr(a, "hspice", "xyce", src, &r1), ".data alters ra temp 1k 25 3k 25 3k 75\n.enddata\n.step data=alters\n.op\n");
    // HSPICE runs at 25 when it says nothing (the default options, c4).
    try reported(&r1, .warning, "hspice assumes other defaults for temp, tnom than xyce does");
    try testing.expect(!r1.hasErrors());
    // VACASK's control block runs in order; ngspice reruns from .control.
    var r2: ir.Report = .init(a);
    try has(try tr(a, "hspice", "vacask", src, &r2), "analysis op1 op\nalter instance(\"__topinst__\") ra=3k\nanalysis op2 op\noptions temp=75\nanalysis op3 op\nendc\n");
    try has(try tr(a, "hspice", "ngspice", src, &r2), ".op\n.control\nreset\nrun\n.endc\n.control\nalterparam ra=3k\nreset\nrun\n.endc\n.control\nreset\noption temp=75\nrun\n.endc\n");
    try testing.expect(!r2.hasErrors());
    // What those forms cannot change is an error with the reason.
    var r3: ir.Report = .init(a);
    const elem = "t\nV1 a 0 1\nR1 a b 1k\nR2 b 0 1k\n.op\n.alter\nR2 b 0 3k\n.alter\nR3 b 0 1k\n.end\n";
    _ = try tr(a, "hspice", "xyce", elem, &r3);
    try reported(&r3, .@"error", "changes only parameters and the temperature, not a resistor");
    var r4: ir.Report = .init(a);
    _ = try tr(a, "hspice", "spectre", elem, &r4);
    try reported(&r4, .@"error", "resistor 'R3' is not in the netlist");
    try testing.expectEqual(1, r4.count(.@"error"));
}

test "Spectre alter and altergroup read back as alters" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var r: ir.Report = .init(a);
    // One-change alters with no analysis between them are one rerun.
    const scs = "// t\nparameters ra=1k\nv1 (a 0) vsource dc=1\nr1 (a b) resistor r=ra\nr2 (b 0) resistor r=1k\nd1 (b 0) dm\nmodel dm diode is=1e-14\n" ++
        "op0 dc\na1 alter dev=r2 param=r value=3k\na2 alter mod=dm param=is value=1e-12\nop1 dc\na3 alter param=temp value=75\nop2 dc\nag4 altergroup {\nparameters ra=2k\n}\nop3 dc\n";
    const nl = try readAs(a, "spectre", scs, &r);
    try testing.expectEqual(3, countKind(nl, .alter));
    try testing.expectEqual(1, countKind(nl, .op));
    try has(try tr(a, "spectre", "hspice", scs, &r), ".op\n.alter a1\nr2 b 0 3k\n.model dm d is=1p\n.alter a3\n.temp 75\n.alter ag4\n.param ra=2k\n.end\n");
    _ = try sameBack(a, "spectre", "spectre", scs, &r);
    try testing.expect(!r.hasErrors());
    // Analyses after an altergroup that are not the netlist's: no rerun.
    var r1: ir.Report = .init(a);
    _ = try readAs(a, "spectre", "// t\nr1 (a 0) resistor r=1k\nop0 dc\nag1 altergroup {\nr1 (a 0) resistor r=2k\n}\ntran1 tran stop=1n\n", &r1);
    try reported(&r1, .@"error", "the analyses after it are not those of the netlist");
}

test "HSPICE SWEEP at the end of an analysis line is a step around it" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var r: ir.Report = .init(a);
    const src = "t\n.param rl=1k\nV1 a 0 1 ac 1\nVdd d 0 1\nR1 a b rl\nC1 b 0 1n\n.data rows rl\n+ 1k\n+ 3k\n.enddata\n" ++
        ".tran 1n 1u SWEEP rl 1k 10k 1k\n.ac dec 10 1 1g SWEEP temp poi 3 0 27 85\n.op sweep data=rows\n.dc V1 0 1 0.1 SWEEP Vdd 1 2 0.5\n.end\n";
    const nl = try readAs(a, "hspice", src, &r);
    try testing.expectEqual(3, countKind(nl, .step));
    const back = try sameBack(a, "hspice", "hspice", src, &r);
    try has(back, ".tran 1n 1u sweep rl 1k 10k 1k\n.ac dec 10 1 1g sweep temp poi 3 0 27 85\n.op sweep data=rows\n");
    // One loop around a DC sweep is its outer loop.
    try has(back, ".dc V1 0 1 0.1 Vdd 1 2 0.5\n");
    try clean(&r);
    // Spectre has no .data tables, so the other three only.
    var r0: ir.Report = .init(a);
    const sp = try tr(a, "hspice", "spectre", src, &r0);
    try has(sp, "swp1 sweep param=rl start=1k stop=10k step=1k {\ntran1 tran step=1n stop=1u\n}\nswp2 sweep param=temp values=[0 27 85] {\nac1 ac start=1 stop=1G dec=10\n}\n");
    try has(sp, "sweep dev=Vdd start=1 stop=2 step=0.5 {\ndc1 dc dev=V1 start=0 stop=1 step=0.1\n}\n");
    // A .TEMP list around the only analysis stays a .TEMP line.
    var r1: ir.Report = .init(a);
    try has(try sameBack(a, "hspice", "hspice", "t\nR1 a 0 1k\nI1 0 a 1m\n.temp -55 25 125\n.op\n.end\n", &r1), ".temp -55 25 125\n.op\n");
    try clean(&r1);
}

test "HSPICE .op times, .dc monte= and a Monte Carlo trial list" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const src = "t\nr1 a 0 1k\n.op 1n 5n\n.dc monte=30\n.op sweep monte=list 3\n.tran 1n 1u sweep monte=list(2 5)\n.end\n";
    var r: ir.Report = .init(a);
    const nl = try readAs(a, "hspice", src, &r);
    try clean(&r);
    try testing.expectEqual(3, countKind(nl, .montecarlo));
    try testing.expectEqualStrings("[\"1e-9\",\"5e-9\"]", blk: {
        const j = try jsonOf(a, &nl);
        const at = std.mem.indexOf(u8, j, "\"times\":").? + 8;
        break :blk j[at .. std.mem.indexOfScalarPos(u8, j, at, ']').? + 1];
    });
    var r1: ir.Report = .init(a);
    const hs = try sameBack(a, "hspice", "hspice", src, &r1);
    try has(hs, ".op 1n 5n\n.op sweep monte=30\n.op sweep monte=list(3)\n.tran 1n 1u sweep monte=list(2 5)\n");
    var r2: ir.Report = .init(a);
    const sc = try tr(a, "hspice", "spectre", src, &r2);
    try has(sc, "montecarlo numruns=30 variations=all {\nop");
    try reported(&r2, .@"error", "op.times = 1n 5n has no spelling in spectre");
    try reported(&r2, .@"error", "montecarlo.trials = 3 has no spelling in spectre");
}

test "an HSPICE element variation is read, and Spectre says it has no form for it" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const src = "* ev\nv1 a 0 1\nr1 a b 1k\nc1 b 0 1p\nd1 b 0 dm\n.model dm d is=1e-14\n.variation\n.element_variation\nr r=10%\nc c=5 %\n" ++
        ".end_element_variation\n.local_variation\nd dm is=10%\n.end_local_variation\n.end_variation\n.tran 1n 10n sweep monte=10\n.end\n";
    var r: ir.Report = .init(a);
    const nl = try readAs(a, "hspice", src, &r);
    try clean(&r);
    const j = try jsonOf(a, &nl);
    try testing.expectEqual(3, std.mem.count(u8, j, "\"kind\":\"vary\""));
    try has(j, "\"scope\":\"element\"");
    try has(j, "{\"kind\":\"vary\",\"line\":9,\"param\":\"r\",\"mtype\":\"r\",\"std\":\"10\",\"rel\":\"yes\"}");
    var r1: ir.Report = .init(a);
    const hs = try sameBack(a, "hspice", "hspice", src, &r1);
    try has(hs, ".element_variation\nr r=10 %\nc c=5 %\n.end_element_variation\n");
    // A lone Monte Carlo is the ending of its analysis, not a line of its own.
    try has(hs, ".tran 1n 10n sweep monte=10\n");
    var r2: ir.Report = .init(a);
    const sc = try tr(a, "hspice", "spectre", src, &r2);
    try has(sc, "// [sprack] not written: statgroup scope=element\n// [sprack] not written: vary\n// [sprack] not written: vary\n");
    try reported(&r2, .@"error", "statgroup scope=element cannot be written for spectre: Spectre varies netlist parameters");
    try testing.expectEqual(1, r2.countCode(.unsupported));
}

test "an HSPICE optimization is the ending of its analysis, and nowhere else" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const src = "* opt\n.param rx=opt1(1k, 100, 10k)\nv1 a 0 1\nr1 a b rx\nr2 b 0 1k\n.model optmod opt itropt=30\n" ++
        ".dc v1 0 5 1 sweep optimize=opt1 results=vout model=optmod\n.end\n";
    var r: ir.Report = .init(a);
    const nl = try readAs(a, "hspice", src, &r);
    try testing.expectEqual(1, countKind(nl, .optimize));
    var r1: ir.Report = .init(a);
    try has(try sameBack(a, "hspice", "hspice", src, &r1), ".dc v1 0 5 1 sweep optimize=opt1 results=vout model=optmod\n");
    var r2: ir.Report = .init(a);
    const xy = try tr(a, "hspice", "xyce", src, &r2);
    try reported(&r2, .@"error", "model 'optmod' of type 'opt' cannot be written for xyce: HSPICE's optimizer is set by a .MODEL of type OPT");
    try reported(&r2, .@"error", "analysis 'optimize' cannot be written for xyce: Xyce has no optimizer statement");
    // What it holds is left out with it, as the report says.
    try testing.expect(std.mem.indexOf(u8, xy, "\n.dc ") == null);
}

test "a comma after = parts two values: an optimization's results=va,vb is two results" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const src = "* opt\n.param ra=opt2(1k, 100, 10k)\nv1 a 0 1\nr1 a b ra\nr2 b 0 1k\n.model optmod opt relin=1e-6\n" ++
        ".dc v1 0 5 1 sweep optimize=opt2 results=va,vb model=optmod\n.end\n";
    var r: ir.Report = .init(a);
    const nl = try readAs(a, "hspice", src, &r);
    try testing.expectEqual(1, countKind(nl, .optimize));
    try testing.expectEqual(0, countKind(nl, .@"opaque"));
    var r1: ir.Report = .init(a);
    try has(try sameBack(a, "hspice", "hspice", src, &r1), ".dc v1 0 5 1 sweep optimize=opt2 results=va,vb model=optmod\n");
}

test "an HSPICE optimization reads result= in the singular, written back as results=" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const src = "* opt\n.param rx=opt1(5k, 100, 10k)\nv1 a 0 5\nr1 a b 1k\nr2 b 0 rx\n.model optmod opt method=bisection\n" ++
        ".dc v1 0 5 1 sweep optimize=opt1 result=vout model=optmod\n.end\n";
    var r: ir.Report = .init(a);
    const nl = try readAs(a, "hspice", src, &r);
    try testing.expectEqual(1, countKind(nl, .optimize));
    var r1: ir.Report = .init(a);
    try has(try tr(a, "hspice", "hspice", src, &r1), ".dc v1 0 5 1 sweep optimize=opt1 results=vout model=optmod\n");
}

test "a Monte Carlo run into Spectre varies the mismatch block too" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const deck = "t\n.param p1=agauss(1k,30,3)\nI1 0 a 1m\nR1 a 0 p1\n.tran 1n 10n sweep monte=20\n.end\n";
    for ([_][]const u8{ "hspice", "xyce" }) |from| {
        var r0: ir.Report = .init(a);
        const src = if (std.mem.eql(u8, from, "hspice")) deck else try tr(a, "hspice", "xyce", deck, &r0);
        var r: ir.Report = .init(a);
        try has(try tr(a, from, "spectre", src, &r), "mc1 montecarlo numruns=20 variations=all {\n");
    }
    // Spectre to Spectre keeps what was said, or nothing.
    const scs = "// t\nsimulator lang=spectre\nmc1 montecarlo numruns=5 {\ntran1 tran stop=1n\n}\n";
    var r1: ir.Report = .init(a);
    try has(try tr(a, "spectre", "spectre", scs, &r1), "mc1 montecarlo numruns=5 {\n");
    // Back into HSPICE: all is what it does; process alone is a loss.
    var r2: ir.Report = .init(a);
    var r3: ir.Report = .init(a);
    _ = try tr(a, "spectre", "hspice", "// t\nsimulator lang=spectre\nmc1 montecarlo numruns=5 variations=all {\ntran1 tran stop=1n\n}\n", &r2);
    try testing.expectEqual(0, r2.countCode(.loss));
    _ = try tr(a, "spectre", "hspice", "// t\nsimulator lang=spectre\nmc1 montecarlo numruns=5 variations=process {\ntran1 tran stop=1n\n}\n", &r3);
    try reported(&r3, .@"error", "montecarlo.variations = process has no spelling in hspice");
}
