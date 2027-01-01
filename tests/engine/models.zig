const std = @import("std");
const sprack = @import("sprack");
const testing = std.testing;
const ir = sprack.ir;
const Arena = std.heap.ArenaAllocator;
const helpers = @import("helpers.zig");
const dialects = helpers.dialects;
const readAs = helpers.readAs;
const has = helpers.has;
const reported = helpers.reported;
const clean = helpers.clean;
const tr = helpers.tr;
const countKind = helpers.countKind;
const writeLib = helpers.writeLib;

test "the URC line: ngspice's U is a lossyline of family urc; Xyce's U is digital" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const src = "t\nV1 in 0 1\nU1 in out 0 umod L=100u N=10\nRL out 0 10k\n.model umod URC(K=1.5 FMAX=1G RPERL=1000 CPERL=1p)\n.op\n.end\n";
    var r1: ir.Report = .init(a);
    const nl = try readAs(a, "ngspice", src, &r1);
    try testing.expectEqual(1, countKind(nl, .lossyline));
    const same = try tr(a, "ngspice", "ngspice", src, &r1);
    try has(same, "U1 in out 0 umod l=100u n=10\n");
    try has(same, ".model umod urc k=1.5 fmax=1g rperl=1000 cperl=1p\n");
    try clean(&r1);
    var r2: ir.Report = .init(a);
    _ = try tr(a, "ngspice", "xyce", src, &r2);
    try reported(&r2, .@"error", "Xyce's U is a digital device");
}

test "model cards: level numbers and master names are mapped, with a warning" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const src =
        \\t
        \\.model nch nmos level=54 version=4.5 vth0=0.4
        \\.model pch pmos (level=54 version=4.5 vth0=-0.4)
        \\.model dx d is=1e-14
        \\M1 out in 0 0 nch w=1u l=0.18u
        \\M2 out in vdd vdd pch w=2u l=0.18u
        \\.end
    ;
    var report: ir.Report = .init(a);
    const xy = try tr(a, "ngspice", "xyce", src, &report);
    try has(xy, ".model nch nmos level=14 version=4.5 vth0=0.4\n");
    // Three cards, one caveat: it names the first and counts the rest.
    try reported(&report, .warning, "model 'nch' (bsim4) and 2 more model cards: ngspice and xyce ship different implementations and versions");
    try testing.expectEqual(1, report.countCode(.caveat));

    var r2: ir.Report = .init(a);
    const sp = try tr(a, "ngspice", "spectre", src, &r2);
    try has(sp, "model nch bsim4 type=n version=4.5 vth0=0.4\n");
    try has(sp, "model pch bsim4 type=p version=4.5 vth0=-0.4\n");
    try has(sp, "model dx diode is=1e-14\n");
    try has(sp, "M1 (out in 0 0) nch w=1u l=0.18u\n");

    // And back: Spectre does not say what kind of device M1 is. The model does.
    var r3: ir.Report = .init(a);
    const hs = try tr(a, "spectre", "hspice", sp, &r3);
    try has(hs, ".model nch nmos level=54 version=4.5 vth0=0.4\n");
    try has(hs, "M1 out in 0 0 nch w=1u l=0.18u\n");
    try clean(&r3);

    // VACASK: the model names the OSDI module, which has to be loaded.
    var r4: ir.Report = .init(a);
    const va = try tr(a, "ngspice", "vacask", src, &r4);
    try has(va, "load \"spice/bsim4v8.osdi\"\n");
    try has(va, "model nch sp_bsim4v8 (type=1 vth0=0.4)\n");
    try reported(&r4, .warning, "model 'nch' and 1 more card in this file: version not written");
    try has(va, "M1 (out in 0 0) nch w=1u l=0.18u\n");
    // It ships no HiSIM2: say so, and say who has.
    _ = try tr(a, "ngspice", "vacask", "t\n.model nh nmos level=68\n.end\n", &r4);
    try reported(&r4, .@"error", "vacask.spgrammar has no spelling for model family 'hisim2 n'. Defined by: hspice, ngspice, spectre");

    // FinFET models: HSPICE level 72 is the Xyce level of its version; ngspice has it only as a module given.
    var r5: ir.Report = .init(a);
    const fin = "t\n.model nfet nmos level=72 version=107\nM1 d g 0 0 nfet nfin=2\n.end\n";
    try has(try tr(a, "hspice", "xyce", fin, &r5), ".model nfet nmos level=107\n");
    try reported(&r5, .info, "model 'nfet': version=107 is said by the xyce nmos level=107 spelling and is not written");
    try has(try tr(a, "hspice", "spectre", fin, &r5), "model nfet bsimcmg type=n version=107\n");
    try clean(&r5);
    _ = try tr(a, "hspice", "ngspice", fin, &r5);
    try reported(&r5, .@"error", "ngspice has no built-in bsimcmg; it runs one as a compiled module given to the translation: --provide bsimcmg=FILE");
}

test "a model card's level by its version or by its instances' terminals (when)" {
    // Xyce's VBIC is level 11 with three terminals
    // and 12 with four; its BSIM-CMG one level per version.
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var r1: ir.Report = .init(a);
    const v = try tr(a, "ngspice", "xyce", "t\n.model q1 npn level=4 is=1e-16\nQ1 c b e s t q1\n.model q2 npn level=4 is=1e-16\nQ2 c b e q2\nV1 c 0 1\nV2 b 0 0.8\nV3 e 0 0\nV4 s 0 0\nR1 t 0 1k\n.op\n.end\n", &r1);
    try has(v, ".model q1 npn level=12 is=0.1f\n");
    try has(v, ".model q2 npn level=11 is=0.1f\n");
    // Instances of both counts: the one model, and a warning.
    var r2: ir.Report = .init(a);
    try has(try tr(a, "ngspice", "xyce", "t\n.model q3 npn level=4\nQ3 c b e q3\nQ4 c b e s q3\n.end\n", &r2), ".model q3 npn level=11\n");
    try reported(&r2, .warning, "model 'q3' (vbic): instances with 3 and with 4 terminals name it");
    // No instance to tell by (a library): the plain spelling, said.
    var r3: ir.Report = .init(a);
    try has(try tr(a, "ngspice", "xyce", "t\n.model q4 npn level=4\n.end\n", &r3), ".model q4 npn level=11\n");
    try reported(&r3, .warning, "model 'q4' (vbic): xyce writes another model by its conditions, and no instance in this file names it");
    // A version none of the levels is: the newest, said.
    var r4: ir.Report = .init(a);
    try has(try tr(a, "hspice", "xyce", "t\n.model nf nmos level=72 version=109\n.end\n", &r4), ".model nf nmos level=111 version=109\n");
    try reported(&r4, .warning, "version=109 is none of the values the spellings name");
    var r5: ir.Report = .init(a);
    try has(try tr(a, "hspice", "xyce", "t\n.model nf pmos level=72\n.end\n", &r5), ".model nf pmos level=111\n");
    try reported(&r5, .warning, "it gives no version");
    // Read back, any of the levels is the family.
    var r6: ir.Report = .init(a);
    try has(try tr(a, "xyce", "hspice", "t\n.model nf nmos level=107\n.model q npn level=12\n.end\n", &r6), ".model nf nmos level=72\n");
}

test "a MESA or an HFET card keeps its level: each is a model of its own" {
    // Run in ngspice 47: nmf level 2, 3 and 4 carry 1.82, 11.2 and 1.85 mA at
    // one bias, nhfet level 5 and 6 38 and 12 nA.
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    for ([_][2][]const u8{ .{ "ngspice", "ngspice" }, .{ "ngspice", "espice" }, .{ "espice", "ngspice" } }) |way| {
        for ([_][]const u8{ "nmf level=2", "nmf level=3", "nmf level=4 vto=-1", "nhfet level=5", "nhfet level=6 vto=0.1", "phfet level=6" }) |card| {
            var r: ir.Report = .init(a);
            const out = try tr(a, way[0], way[1], try a.print("t\n.model zm {s}\n.end\n", .{card}), &r);
            try has(out, try a.print(".model zm {s}\n", .{card}));
            try testing.expectEqual(0, r.count(.@"error") + r.countCode(.oneway) + r.countCode(.loss));
        }
    }
}

test "resistor and capacitor cards: ngspice's other names, and Xyce's cards take only theirs" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const src = "t\n.model rnd r rsh=120 tc1r=1.422e-3 tc2r=6.569e-7 tnom=30 w=1u\nr1 a 0 rnd w=0.42 l=4.2\n.model cm c cox=1m capsw=1n w=1u\nc1 a 0 cm l=1u\nV1 a 0 1\n.op\n.end\n";
    var r1: ir.Report = .init(a);
    const xy = try tr(a, "ngspice", "xyce", src, &r1);
    try has(xy, ".model rnd r rsh=120 tc1=1.422m tc2=0.6569u tnom=30 defw=1u\n");
    try has(xy, ".model cm c cj=1m cjsw=1n defw=1u\n");
    try reported(&r1, .info, "model 'rnd': the parameter 'tc1r' is spelled 'tc1' in xyce");
    try reported(&r1, .info, "model 'cm': the parameter 'cox' is spelled 'cj' in xyce");
    try clean(&r1);
    // A name Xyce's card does not take: a loss, not a copy Xyce ignores.
    var r2: ir.Report = .init(a);
    const lost = try tr(a, "ngspice", "xyce", "t\n.model rk r rsh=1k kf=1e-25 af=1\n.model cc c cap=1p\n.model rr r res=5\n.end\n", &r2);
    try has(lost, ".model rk r rsh=1k\n");
    try has(lost, ".model cc c\n");
    try reported(&r2, .@"error", "model 'rk': kf=1e-25 not written: the resistor card of xyce takes no such parameter; it takes narrow, defw, r, rsh, tc1, tc2, tce, tnom");
    try reported(&r2, .@"error", "model 'rk': af=1 not written");
    try reported(&r2, .@"error", "model 'cc': cap=1p not written: the capacitor card of xyce takes no such parameter");
    try reported(&r2, .@"error", "model 'rr': r not written: Xyce lists R among its resistor card's parameters");
    try testing.expectEqual(4, r2.count(.@"error"));
    // From a dialect with no table for the family: each name as written.
    var r3: ir.Report = .init(a);
    _ = try tr(a, "hspice", "xyce", "t\n.model cm c cj=1m cox=2m\n.end\n", &r3);
    try reported(&r3, .@"error", "model 'cm': cox=2m not written: the capacitor card of xyce takes no such parameter");
    // A target without `only` keeps the name as written.
    var r4: ir.Report = .init(a);
    try has(try tr(a, "ngspice", "hspice", src, &r4), ".model rnd r rsh=120 tc1r=1.422m tc2r=0.6569u tnom=30 w=1u\n");
}

test "card parameters into Xyce: every name its device declares, ngspice's other names, the rest a loss" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var r1: ir.Report = .init(a);
    const xy = try tr(a, "ngspice", "xyce", "t\n.model d1 d is=1e-14 mj=0.3 ik=1m tref=25 tlev=1 cta=1m\n.model q1 npn tref=25 trc=1m\n.model n1 nmos level=54 version=4.5 vth0=0.4\n.end\n", &r1);
    try has(xy, ".model d1 d is=1e-14 m=0.3 ikf=1m tnom=25\n");
    try has(xy, ".model q1 npn tnom=25\n");
    try has(xy, ".model n1 nmos level=14 version=4.5 vth0=0.4\n");
    try reported(&r1, .info, "model 'd1': the parameter 'mj' is spelled 'm' in xyce");
    try reported(&r1, .@"error", "model 'd1': tlev=1 not written: the diode card of xyce takes no such parameter");
    try reported(&r1, .@"error", "model 'd1': cta=1m not written");
    try reported(&r1, .@"error", "model 'q1': trc=1m not written: the bjt card of xyce takes no such parameter");
    try testing.expectEqual(3, r1.count(.@"error"));
    // A card Xyce refuses by its level is another model: no name of it is checked.
    var r2: ir.Report = .init(a);
    _ = try tr(a, "ngspice", "xyce", "t\n.model d3 d level=3 is=1e-14 tlev=1 xw=1u\n.end\n", &r2);
    try testing.expectEqual(1, r2.count(.@"error"));
    // Safe-operating-area parameters change no current: one warning a file.
    var r3: ir.Report = .init(a);
    _ = try tr(a, "ngspice", "xyce", "t\n.model q2 npn level=4 vbe_max=1.6 is=1e-16\nQ1 c b e s t q2\n.end\n", &r3);
    try reported(&r3, .warning, "vbe_max not written: Xyce's VBIC has no safe-operating-area check");
    try clean(&r3);
}

test "an unknown level is an error across dialects, not a guess" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var report: ir.Report = .init(a);
    const out = try tr(a, "ngspice", "xyce", "t\n.model nx nmos level=11 foo=1\n.end\n", &report);
    try reported(&report, .warning, "model type 'nmos' with these parameters is not in the ngspice models table");
    try reported(&report, .@"error", "type 'nmos' with these parameters is not in the ngspice models table");
    try has(out, ".model nx nmos level=11 foo=1\n");
    // 99 and up: ngspice runs level 1, and says so (#48).
    var r1: ir.Report = .init(a);
    try has(try tr(a, "ngspice", "xyce", "t\n.model nx nmos level=1040\n.end\n", &r1), ".model nx nmos level=1\n");
    try reported(&r1, .warning, "with level=1040: ngspice takes it as the mos1 model");
}

test "the catalogue says what a wrapper subcircuit holds, and the bins of its model" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const lib = ".subckt w d g s b\nr1 d d1 1\nm1 d1 g s b wm l=1\n.model wm.0 nmos level=54 lmin=1e-6 lmax=2e-6\n" ++
        ".model wm.1 nmos level=54 lmin=2e-6 lmax=4e-6\n.ends\n.subckt bare a b\nr1 a b 1\n.ends\n";
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "w.lib", .data = lib });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "top.sp", .data = "top\n.include \"w.lib\"\n.end\n" });
    const base = try std.fmt.allocPrint(a, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    var log: std.Io.Writer.Allocating = .init(a);
    var cat: std.Io.Writer.Allocating = .init(a);
    _ = try sprack.project.run(testing.io, testing.allocator, .{
        .from = sprack.find("ngspice").?,
        .tops = &.{try std.fmt.allocPrint(a, "{s}/top.sp", .{base})},
        .out_dir = try std.fmt.allocPrint(a, "{s}/out", .{base}),
        .log = &log.writer,
        .catalog = &cat.writer,
    });
    const text = cat.written();
    try has(text, "\"prim\":{\"name\":\"m1\",\"kind\":\"mosfet\",\"master\":\"wm\",\"nodes\":[\"d1\",\"g\",\"s\",\"b\"],\"cards\":[");
    try has(text, "\"family\":\"bsim4\",\"polarity\":\"n\",\"type\":\"\",\"bin\":{\"lmin\":\"1e-6\",\"lmax\":\"2e-6\"}");
    try has(text, "\"bin\":{\"lmin\":\"2e-6\",\"lmax\":\"4e-6\"}");
    // A subcircuit of passives alone is the passive; the resistor of the first is a parasitic.
    try has(text, "\"name\":\"bare\"");
    try has(text, "\"prim\":{\"name\":\"r1\",\"kind\":\"resistor\"");
}

test "Xyce VBIC levels and switch model types" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var r1: ir.Report = .init(a);
    const xy = try tr(a, "ngspice", "xyce",
        \\t
        \\.model qv npn level=4
        \\.model swm sw vt=0.5 vh=0.1
        \\.model cwm csw it=1m ih=0.1m
        \\.end
    , &r1);
    try has(xy, ".model qv npn level=11\n");
    try has(xy, ".model swm vswitch von=600m voff=400m\n");
    try has(xy, ".model cwm iswitch ion=1100u ioff=900u\n");
    // There is no level 10.
    var r2: ir.Report = .init(a);
    _ = try tr(a, "xyce", "ngspice", "t\n.model qv npn level=10\n.end\n", &r2);
    try reported(&r2, .@"error", "type 'npn' with these parameters is not in the xyce models table");
}

test "an ngspice nhfet card without a level is not an HFET" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var report: ir.Report = .init(a);
    const nl = try readAs(a, "ngspice", "t\n.model h1 nhfet level=5\n.model h2 nhfet\n.end\n", &report);
    try testing.expectEqualStrings("hfet", nl.stmts[0].get("family").atom);
    const f2 = nl.stmts[1].get("family");
    try testing.expect(f2 != .atom or !std.mem.eql(u8, f2.atom, "hfet"));
    // A Z device points at that card; it cannot be dropped as boilerplate.
    var r2: ir.Report = .init(a);
    _ = try tr(a, "ngspice", "xyce", "t\nZ1 d g 0 hm\n.model hm nhfet level=6\n.end\n", &r2);
    try reported(&r2, .@"error", "no spelling for model family 'hfet n'");
}

test "VACASK model families load their modules" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var r1: ir.Report = .init(a);
    const va = try tr(a, "ngspice", "vacask",
        \\t
        \\Q1 c b 0 qn
        \\Q2 c b 0 qv
        \\J1 d g 0 jp
        \\M1 d g 0 0 m3
        \\M2 d g 0 vd
        \\.model qn npn bf=100
        \\.model qv pnp level=4
        \\.model jp pjf
        \\.model m3 nmos level=3
        \\.model vd vdmos
        \\.end
    , &r1);
    const want = [_][]const u8{
        "load \"spice/bjt.osdi\"\n",      "load \"vbic_1p3_4t.osdi\"\n",   "load \"spice/jfet1.osdi\"\n",
        "load \"spice/mos3.osdi\"\n",     "load \"spice/vdmos.osdi\"\n",   "model qn sp_bjt (type=1 bf=100)\n",
        "model qv vbic13_4t (type=-1)\n", "model jp sp_jfet1 (type=-1)\n", "model m3 sp_mos3 (type=1)\n",
        "model vd sp_vdmos\n",
    };
    for (want) |w| try has(va, w);
    try testing.expect(std.mem.indexOf(u8, va, "mos1.osdi") == null);
}

// every line written here was run in
// ngspice 45, Xyce 7.10 or VACASK b2c1551 and the inductance read back.
test "an inductor's model between ngspice, Xyce and VACASK; a loss where no form is measured" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const ng =
        \\t
        \\I1 0 a dc 0 ac 1
        \\L1 a 0 lmod 1m tc1=0.03
        \\.model lmod l tc1=0.01
        \\.end
    ;
    var r1: ir.Report = .init(a);
    try has(try tr(a, "ngspice", "xyce", ng, &r1), "L1 a 0 lmod 1m tc1=0.03\n.model lmod l tc1=0.01\n");
    try clean(&r1);
    var r2: ir.Report = .init(a);
    const va = try tr(a, "ngspice", "vacask", ng, &r2);
    try has(va, "L1 (a 0) lmod l=1m tc1=0.03\nmodel lmod sp_inductor (tc1=0.01)\n");
    try clean(&r2);

    // Xyce takes the model on either side of the value, or the value by key,
    // and the model card as `l` or `ind`.
    inline for (.{ "L1 a 0 1m lmod", "L1 a 0 lmod 1m", "L1 a 0 lmod l=1m" }) |line| {
        var r: ir.Report = .init(a);
        const xy = "t\nI1 0 a dc 0 ac 1\n" ++ line ++ "\n.model lmod ind tc1=0.01\n.end\n";
        try has(try tr(a, "xyce", "ngspice", xy, &r), "L1 a 0 lmod 1m\n.model lmod l tc1=0.01\n");
        try clean(&r);
    }

    var r3: ir.Report = .init(a);
    var r4: ir.Report = .init(a);
    try has(try tr(a, "vacask", "ngspice", va, &r3), "L1 a 0 lmod 1m tc1=0.03\n");
    try has(try tr(a, "vacask", "xyce", va, &r4), "L1 a 0 lmod 1m tc1=0.03\n");
    try clean(&r3);
    try clean(&r4);

    // The model alone gives the value in ngspice (`ind`) and VACASK; a Xyce
    // instance must say it, so the model has nowhere to go there.
    const alone = "t\nI1 0 a dc 0 ac 1\nL1 a 0 lmod\n.model lmod l ind=1m\n.end\n";
    var r5: ir.Report = .init(a);
    try has(try tr(a, "ngspice", "vacask", alone, &r5), "L1 (a 0) lmod\n");
    try clean(&r5);
    var r6: ir.Report = .init(a);
    _ = try tr(a, "ngspice", "xyce", alone, &r6);
    try reported(&r6, .@"error", "inductor.master = lmod has no spelling in xyce");

    // LTspice 26.0.2 refuses the line and the card: neither is written.
    var r7: ir.Report = .init(a);
    try has(try tr(a, "ngspice", "ltspice", ng, &r7), "L1 a 0 1m tc1=0.03\n");
    try reported(&r7, .@"error", "inductor.master = lmod has no spelling in ltspice");
    try reported(&r7, .@"error", "ltspice.spgrammar has no spelling for model family 'inductor'");

    // HSPICE Y-2026.03-SP2-1 refuses every form tried: the model stays an error.
    var r8: ir.Report = .init(a);
    try has(try tr(a, "ngspice", "hspice", ng, &r8), "L1 a 0 1m tc1=0.03\n");
    try reported(&r8, .@"error", "inductor.master = lmod has no spelling in hspice");
}

test "HSPICE: .pz, .noise interval, .lin, .sn, MESFETs, model before value, pow" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var report: ir.Report = .init(a);
    const src =
        \\t
        \\vin in 0 dc 1 ac 1
        \\r1 in out rm 1k
        \\.model rm r tc1=1m
        \\j1 out in 0 mm 2
        \\.model mm njf level=3
        \\.pz v(out) vin
        \\.ac dec 10 1 1meg
        \\.noise v(out) vin 10
        \\.ac dec 10 1meg 1g
        \\.lin
        \\.sn tone=1k nharms=5 trinit=1m
        \\.end
    ;
    const nl = try readAs(a, "hspice", src, &report);
    try testing.expectEqual(1, countKind(nl, .mesfet));
    try testing.expectEqual(1, countKind(nl, .pz));
    try testing.expectEqual(1, countKind(nl, .sp));
    try testing.expectEqual(1, countKind(nl, .pss));
    try testing.expectEqual(0, countKind(nl, .ac));
    const same = try tr(a, "hspice", "hspice", src, &report);
    try has(same, "r1 in out rm 1k\n");
    try has(same, ".pz v(out) vin\n");
    try has(same, ".noise v(out) vin 10\n");
    try has(same, ".ac dec 10 1meg 1g\n.lin\n");
    try has(same, ".sn tone=1k nharms=5 trinit=1m\n");

    // A SPICE resistor with a model is written model first.
    var r2: ir.Report = .init(a);
    try has(try tr(a, "ngspice", "hspice", "t\nR1 a 0 1k rm\n.model rm r tc1=1m\n.end\n", &r2), "R1 a 0 rm 1k\n");
    // A MESFET is a J element with a level-3 model.
    var r3: ir.Report = .init(a);
    const ms = try tr(a, "ngspice", "hspice", "t\nZ1 d g 0 zm\n.model zm nmf\n.end\n", &r3);
    try has(ms, ".model zm njf level=3\n");
    // The pole-zero output and source go to Spectre; the interval does not.
    var r4: ir.Report = .init(a);
    const sx = try tr(a, "hspice", "spectre", src, &r4);
    try has(sx, "pz1 (out 0) pz iprobe=vin\n");
    try reported(&r4, .@"error", "noise.interval = 10 has no spelling in spectre");
    // ngspice's points-per-summary is the same number.
    var r8: ir.Report = .init(a);
    try has(try tr(a, "hspice", "ngspice", src, &r8), ".noise v(out) vin dec 10 1 1meg 10\n");
    // HSPICE cuts a power's exponent to an integer: its pwr() does not, and
    // is written where the base has no sign to lose.
    var r5: ir.Report = .init(a);
    try has(try tr(a, "ngspice", "hspice", "t\n.param p={2**x} q={pow(b,x)} r={pow(b,3)}\n.end\n", &r5), "p='pwr(2,x)' q='pow(b,x)' r='pow(b,3)'\n");
    try reported(&r5, .warning, "expression 'pow(b,x)': pow in hspice: the exponent is cut to an integer");
    try testing.expect(!r5.contains(.warning, "'2**x'") and !r5.contains(.warning, "'pow(b,3)'"));
    var r6: ir.Report = .init(a);
    try has(try tr(a, "hspice", "ngspice", "t\n.param p='pow(2,x)'\n.end\n", &r6), "p={pow(2,int(x))}\n");
    // HSPICE's limit() is not the clamp of the other dialects.
    var r7: ir.Report = .init(a);
    _ = try tr(a, "ngspice", "hspice", "t\n.param p={limit(x,0,1)}\n.end\n", &r7);
    try reported(&r7, .info, "limit(x, y, z) is written min(max(x,y),z) for hspice");
}

test "ngspice MESA and HFET cards are not plain MESFETs" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    // nmf level=2 is MESA, which Xyce does not have; it was written as Xyce's Z level 1 card.
    var r1: ir.Report = .init(a);
    _ = try tr(a, "ngspice", "xyce", "t\nZ1 d g 0 nm\n.model nm nmf level=2 vto=-1\n.end\n", &r1);
    try reported(&r1, .@"error", "model 'nm' (mesa n) cannot be written for xyce: Xyce's MESFET (Z) has one level");
    // An HFET card with nothing but its level still names a model Xyce lacks.
    var r2: ir.Report = .init(a);
    _ = try tr(a, "ngspice", "xyce", "t\nZ1 d g 0 hm\n.model hm nhfet level=6\n.end\n", &r2);
    try reported(&r2, .@"error", "xyce.spgrammar has no spelling for model family 'hfet n'");
    // A plain MESFET still translates.
    var r3: ir.Report = .init(a);
    const out = try tr(a, "ngspice", "xyce", "t\nZ1 d g 0 zm\n.model zm nmf vto=-1\n.end\n", &r3);
    try has(out, ".model zm nmf vto=-1\n");
}

test "a model parameter given twice keeps the last, as SPICE does" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    // FreePDK45's PMOS_VTL gives toxref twice; Xyce rejects such a card.
    var r: ir.Report = .init(a);
    const out = try tr(a, "hspice", "xyce", "t\n.model p1 pmos level=54 toxref=1.26n vsat=69000 toxref=1.3n\n.end\n", &r);
    try has(out, ".model p1 pmos level=14 vsat=69000 toxref=1.3n\n");
    try reported(&r, .warning, "model 'p1': 'toxref' is given twice; the last value is kept");
}

test "a switch's threshold and hysteresis become Xyce's on and off levels" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    // Xyce ignores VT/VH (with a warning) and switched at its default levels.
    var r: ir.Report = .init(a);
    const src = "t\nS1 a 0 c 0 sw1\n.model sw1 sw(vt=2.5 vh=0.5 ron=1 roff=1meg)\n.model cw csw(it=1m ih=0.2m)\n.end\n";
    const xy = try tr(a, "ngspice", "xyce", src, &r);
    try has(xy, ".model sw1 vswitch von=3 voff=2 ron=1 roff=1meg\n");
    try has(xy, ".model cw iswitch ion=1200u ioff=800u\n");
    try reported(&r, .warning, "model 'sw1': the threshold and hysteresis are written as on and off levels");
    try testing.expect(!r.hasErrors());
    // Read back, the levels of a card are SPICE's midpoint and half-width again.
    var r2: ir.Report = .init(a);
    const card = "t\n.model sw1 vswitch von=3 voff=2 ron=1 roff=1meg\n.end\n";
    try has(try tr(a, "xyce", "ngspice", card, &r2), ".model sw1 sw vt=2.5 vh=0.5 ron=1 roff=1meg\n");
    // Without hysteresis the two levels would be equal, which Xyce cannot run.
    var r3: ir.Report = .init(a);
    _ = try tr(a, "ngspice", "xyce", "t\n.model s0 sw(vt=1)\n.end\n", &r3);
    try reported(&r3, .@"error", "model 's0': a switch with no hysteresis has no xyce form");
}

test "a switch that moves smoothly becomes a resistor of its formula where switches jump" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const src = "t\nS1 a 0 c 0 ss\nW1 b 0 vm ww on\n" ++
        ".model ss vswitch(ron=1 roff=1meg von=2 voff=0.5)\n.model ww iswitch\n.end\n";
    // Xyce 7.10 for the card, to the last digit it prints; ngspice's own
    // switch stays open up to `von` on the way up.
    var r: ir.Report = .init(a);
    const ng = try tr(a, "xyce", "ngspice", src, &r);
    const t = "min(max((v(c,0)-500m)/1500m,0),1)";
    try has(try unwrapped(a, ng), "a 0 {1meg*exp(ln(1/1meg)*" ++ t ++ "*" ++ t ++ "*(3-2*" ++ t ++ "))}\n");
    // A card that says nothing has Xyce's own levels and resistances.
    const i = "min(max((i(vm)-0)/1m,0),1)";
    try has(try unwrapped(a, ng), "b 0 {1meg*exp(ln(1/1meg)*" ++ i ++ "*" ++ i ++ "*(3-2*" ++ i ++ "))}\n");
    try testing.expect(std.mem.indexOf(u8, ng, ".model") == null);
    try reported(&r, .info, "'S1': xyce's switch goes smoothly from one level to the other");
    try testing.expect(!r.hasErrors());
    // Where there is no switch at all, the resistor says it too.
    var r2: ir.Report = .init(a);
    try has(try tr(a, "xyce", "hspice", src, &r2), "exp(");
    try testing.expect(!r2.hasErrors());
    // Its own dialect keeps the switch.
    var r3: ir.Report = .init(a);
    try has(try tr(a, "xyce", "xyce", src, &r3), "S1 a 0 c 0 ss\n");
    // A card alone, its switches in another file, is written as SPICE's
    // switch, and that is said in so many words.
    var r4: ir.Report = .init(a);
    try has(try tr(a, "xyce", "ngspice", "t\n.model ss vswitch(von=1 voff=0)\n.end\n", &r4), "sw vt=0.5 vh=0.5\n");
    try reported(&r4, .warning, "model 'ss': xyce's switch goes smoothly from one level to the other and ngspice's jumps");
    // Equal levels jump there too.
    var r5: ir.Report = .init(a);
    try has(try tr(a, "xyce", "ngspice", "t\nS1 a 0 c 0 ss\n.model ss vswitch(von=1 voff=1)\n.end\n", &r5), "sw vt=1 vh=0\n");
    // `RS1` is taken, and ngspice would have two of them.
    var r7: ir.Report = .init(a);
    try has(try tr(a, "xyce", "ngspice", "t\nS1 a 0 c 0 ss\nRS1 a 0 1k\n.model ss vswitch\n.end\n", &r7), "RS1_ a 0\n");
    // The card is the one of the switch's own subcircuit.
    var r6: ir.Report = .init(a);
    const sub = "t\n.subckt x a c\nS1 a 0 c 0 ss\n.model ss vswitch(von=3 voff=1)\n.ends\nS2 a 0 c 0 ss\n.model ss vswitch(von=5 voff=1)\n.end\n";
    const two = try tr(a, "xyce", "ngspice", sub, &r6);
    try has(two, "(v(c,0)-1)/2");
    try has(two, "(v(c,0)-1)/4");
}

/// `text` with the continuation lines of SPICE joined.
fn unwrapped(a: std.mem.Allocator, text: []const u8) ![]const u8 {
    return std.mem.replaceOwned(u8, a, text, "\n+ ", " ");
}

test "what a maker writes for PSpice" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    // The forms are those of the makers' files that ngspice ships as
    // examples; what each means is what ngspice's PSpice mode makes of it.
    const src =
        \\t
        \\R1 a b RQUIET 30K
        \\C1 a b 1p TC=0,0
        \\R3 a 0 1 TC=2.25M,-15U
        \\G1 a 0 TABLE {V(b,0)} ((-1,-1n)(0,0)(2,1))
        \\E1 c 0 VALUE { IF(V(a)>{VTH} | V(b)<0, PWRS(V(a),2), VT) }
        \\E2 d 0 VALUE={LIMIT(V(a),5,0)}
        \\Q1 a b 0 QB
        \\.param VTH=1
        \\.model RQUIET RES(T_ABS=-273.15)
        \\.model QA PNP(IS=1.4f BF=70 RE=20)
        \\.model QB AKO:QA PNP(BF=150)
        \\.end
        \\
    ;
    var r: ir.Report = .init(a);
    const es = try tr(a, "pspice", "espice", src, &r);
    try testing.expect(!r.hasErrors());
    try has(es, "R1 a b 30k RQUIET\n");
    try has(es, "C1 a b 1p tc1=0 tc2=0\n");
    try has(es, "R3 a 0 1 tc1=2.25m tc2=-15u\n");
    try has(es, "G1 a 0 table {v(b,0)} =(-1,-1n)(0,0)(2,1)\n");
    const flat = try unwrapped(a, es);
    try has(flat, "v(a)>(VTH) || v(b)<0");
    try has(flat, "sgn(v(a))*pow(v(a),2)"); // pow() there drops the sign
    try has(flat, "8.6173303e-5*(temper+273.15)");
    // 5 and 0: between the two, whichever is the larger.
    try has(flat, "min(max(v(a),min(5,0)),max(5,0))");
    try has(es, ".model RQUIET r temp=-273.15\n");
    try has(es, ".model QB pnp is=1.4f re=20 bf=150\n");
    // A kind of a card that is not here says so.
    var r2: ir.Report = .init(a);
    _ = try tr(a, "pspice", "espice", "t\n.model QB AKO:QZ PNP(BF=150)\n.end\n", &r2);
    try reported(&r2, .@"error", "model 'QB' is a kind of 'qz', and no card of that name is here");
}

test "binned HSPICE models become one Spectre model group" {
    // gap: spectre writer. `.model nch.1 ...` / `.model nch.2 ...` are
    // written as `model nch.1 bsim4 ...`, and Spectre does not pick a bin
    // for an instance of `nch` from those: it reports `nch` undefined.
    // A model group `model nch bsim4 { 1: ... 2: ... }` loads and selects
    // by lmin/lmax (checked with a synthetic deck). No diagnostic today.
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var report: ir.Report = .init(a);
    const sp = try tr(a, "hspice", "spectre",
        \\t
        \\M1 d g 0 0 nch l=100n w=1u
        \\.model nch.1 nmos level=54 lmin=50n lmax=200n vth0=0.4
        \\.model nch.2 nmos level=54 lmin=200n lmax=10u vth0=0.4
        \\.end
    , &report);
    try has(sp, "model nch bsim4 {\n");
    try has(sp, "1: type=n lmin=50n lmax=200n vth0=0.4\n");
}

test "a subcircuit named like the model its transistor uses" {
    // HSPICE resolves `m0 ... nch` to the model inside subckt nch; Spectre
    // resolves it to the subcircuit and stops on a recursive call. The
    // model is renamed, and the transistor with it.
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var report: ir.Report = .init(a);
    const sp = try tr(a, "hspice", "spectre",
        \\t
        \\.subckt nch d g s b l=100n w=1u
        \\m0 d g s b nch l=l w=w
        \\.ends nch
        \\.model nch.1 nmos level=54 lmin=50n lmax=200n
        \\.model nch.2 nmos level=54 lmin=200n lmax=10u
        \\.end
    , &report);
    try has(sp, "subckt nch (d g s b)\n");
    try has(sp, "m0 (d g s b) nch__m l=l w=w\n");
    try has(sp, "model nch__m bsim4 {\n");
    try reported(&report, .info, "'nch' names both a model and a subcircuit: the model is written as 'nch__m'");
    try testing.expectEqual(0, report.count(.@"error"));

    // The new name is a declared model: a resistor that names it is not
    // told its model is nowhere.
    var r2: ir.Report = .init(a);
    try has(try tr(a, "ngspice", "spectre", "t\n.model rm r rsh=10\n.subckt rm a b\nR1 a b rm w=1u\n.ends rm\nR9 a 0 rm w=1u\n.end\n", &r2), "R9 (a 0) rm__m w=1u\n");
    try testing.expect(!r2.contains(.warning, "is a model name in"));
}

test "Spectre structure: binned models, inline subcircuits, libraries" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    // SPICE bins are separate cards; Spectre groups them under one model.
    const ng = "t\n.model nch.1 nmos level=54 lmin=0.1u lmax=1u\n.model nch.2 nmos level=54 lmin=1u lmax=10u\nM1 d g 0 0 nch w=1u l=2u\n.end\n";
    var r1: ir.Report = .init(a);
    const sp = try tr(a, "ngspice", "spectre", ng, &r1);
    try clean(&r1);
    try has(sp, "model nch bsim4 {\n1: type=n lmin=0.1u lmax=1u\n2: type=n lmin=1u lmax=10u\n}\n");
    var r2: ir.Report = .init(a);
    const back = try tr(a, "spectre", "ngspice", sp, &r2);
    try clean(&r2);
    try has(back, ".model nch.1 nmos level=14 lmin=0.1u lmax=1u\n.model nch.2 nmos level=14 lmin=1u lmax=10u\nM1 d g 0 0 nch w=1u l=2u\n");
    // An inline subcircuit is an ordinary one elsewhere, with a caveat.
    const inl = "// t\ninline subckt cell (a b)\ncell (a b) resistor r=1k\nends cell\nx1 (n 0) cell\n";
    var r3: ir.Report = .init(a);
    try has(try tr(a, "spectre", "spectre", inl, &r3), "inline subckt cell (a b)\n");
    var r4: ir.Report = .init(a);
    try has(try tr(a, "spectre", "ngspice", inl, &r4), ".subckt cell a b\n");
    try reported(&r4, .warning, "ngspice has no inline subcircuits");
    // A library wraps sections; elsewhere its name is a comment.
    var r5: ir.Report = .init(a);
    const libs = "simulator lang=spectre\nlibrary mylib\nsection tt\nparameters r0=1k\nendsection tt\nendlibrary mylib\n";
    try has(try writeLib(a, "spectre", "spectre", libs, &r5), "library mylib\nsection tt\nparameters r0=1k\nendsection tt\nendlibrary mylib\n");
    try has(try writeLib(a, "spectre", "ngspice", libs, &r5), "* library mylib\n.lib tt\n.param r0=1k\n.endl tt\n* endlibrary\n");
}

test "a rule that depends on the model's family: Xyce HICUM's thermal node" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const src = "t\nq1 c b 0 0 hm\nq2 c b 0 gp\n.model hm npn level=8\n.model gp npn\n.end\n";
    var r1: ir.Report = .init(a);
    const x = try tr(a, "ngspice", "xyce", src, &r1);
    try has(x, "q1 c b 0 0 dtq1 hm\n");
    try has(x, "q2 c b 0 gp\n");
    try reported(&r1, .warning, "xyce needs 'tj' but the source gave none; wrote dtq1");
    // Without the card in the file the plain forms are used.
    var r2: ir.Report = .init(a);
    try has(try tr(a, "ngspice", "xyce", "t\nq1 c b 0 0 hm\n.end\n", &r2), "q1 c b 0 0 hm\n");
}

test "lossy and coupled lines take their letter from the model" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const src =
        \\t
        \\o1 a 0 b 0 lline
        \\.model lline ltra r=1 l=250n g=0 c=100p len=2
        \\y1 a 0 c 0 ymod
        \\.model ymod txl r=1u l=250n g=0 c=100p length=1
        \\P1 a1 a2 0 b1 b2 0 pline
        \\.model pline cpl r=0.2 0 0.2 l=9.13n 3.3n 9.13n length=10
        \\.end
    ;
    var r1: ir.Report = .init(a);
    const nl = try readAs(a, "ngspice", src, &r1);
    try testing.expectEqual(3, countKind(nl, .lossyline));
    try clean(&r1);
    // The same dialect: each letter back, the CPL matrix as numbers after its key.
    const same = try tr(a, "ngspice", "ngspice", src, &r1);
    try has(same, "o1 a 0 b 0 lline\n");
    try has(same, "y1 a 0 c 0 ymod\n");
    try has(same, "P1 a1 a2 0 b1 b2 0 pline\n");
    try has(same, ".model pline cpl r=0.2 0 0.2 l=9.13n 3.3n 9.13n length=10\n");
    try clean(&r1);
    // Xyce has the LTRA line only.
    var r2: ir.Report = .init(a);
    const x = try tr(a, "ngspice", "xyce", src, &r2);
    try has(x, "o1 a 0 b 0 lline\n");
    try reported(&r2, .@"error", "no xyce form of this statement can say a model of family 'txl'");
    try reported(&r2, .@"error", "no spelling for model family 'cpl'. Defined by: ngspice");
    // HSPICE's W element with an RLGC model, read and written.
    const w = "t\nW1 a1 a2 0 b1 b2 0 RLGCmodel=pline N=2 l=10\n.model pline W modeltype=RLGC N=2 Lo=9.13n 3.3n 9.13n\n.end\n";
    var r3: ir.Report = .init(a);
    const hs = try tr(a, "hspice", "hspice", w, &r3);
    try has(hs, "W1 a1 a2 0 b1 b2 0 rlgcmodel=pline n=2 l=10\n");
    try has(hs, ".model pline w modeltype=rlgc n=2 lo=9.13n 3.3n 9.13n\n");
    try clean(&r3);
    var r4: ir.Report = .init(a);
    _ = try tr(a, "hspice", "ngspice", w, &r4);
    try reported(&r4, .@"error", "no ngspice form of this statement can say a model of family 'rlgc'");
}

test "VACASK model cards: a refused version is a warning, a refused JFET level 2 an error" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var report: ir.Report = .init(a);
    const va = try tr(a, "ngspice", "vacask", "t\n.model n3 nmos level=8 version=3.3 vth0=0.4\n.model nj njf level=2 vto=-1\n.model n1 njf level=1 vto=-2\n.end\n", &report);
    try has(va, "model n3 sp_bsim3v3 (type=1 vth0=0.4)\n");
    try has(va, "model nj sp_jfet1 (type=1 vto=-1)\n");
    try has(va, "model n1 sp_jfet1 (type=1 vto=-2)\n");
    try reported(&report, .warning, "model 'n3': version not written: sp_bsim3v3 implements BSIM3 3.3.0 only");
    try reported(&report, .@"error", "model 'nj': level not written: sp_jfet1 is the level 1 JFET");
    try reported(&report, .warning, "model 'n1': level not written: sp_jfet1 is the level 1 JFET");
    try testing.expectEqual(1, report.count(.@"error"));
    // sp_bjt refuses `level` too ("Parameter 'level' not found" in VACASK b2c1551).
    var r2: ir.Report = .init(a);
    try has(try tr(a, "ngspice", "vacask", "t\n.model qq npn level=1 bf=80\n.end\n", &r2), "model qq sp_bjt (type=1 bf=80)\n");
    try reported(&r2, .warning, "model 'qq': level not written: sp_bjt is the level 1 (Gummel-Poon) BJT");
    try testing.expectEqual(0, r2.count(.@"error"));
}

test "VACASK model cards: a refused version is one warning per file, a refused level an error per card" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const two = "t\n.model b.0 nmos level=54 version=4.5\n.model b.1 nmos level=54 version=4.5\n.end\n";
    var report: ir.Report = .init(a);
    _ = try tr(a, "ngspice", "vacask", two, &report);
    // Read whole and as a stream: one entry for the two cards, and no error.
    for ([_]bool{ true, false }) |whole| {
        var r: ir.Report = .init(a);
        var aw: std.Io.Writer.Allocating = .init(a);
        const why = try sprack.stream.translate(a, sprack.find("ngspice").?, sprack.find("vacask").?, two, &aw.writer, &r, &sprack.caps, .{ .whole = whole });
        if (!whole) try testing.expectEqual(null, why);
        try reported(&r, .warning, "model 'b.0' and 1 more card in this file: version not written: VACASK ships BSIM4 4.8");
        var n: usize = 0;
        for (r.items.items) |d| n += @intFromBool(std.mem.indexOf(u8, d.msg, "version not written") != null);
        try testing.expectEqual(1, n);
        try testing.expectEqual(0, r.count(.@"error"));
    }
    var r2: ir.Report = .init(a);
    _ = try tr(a, "ngspice", "vacask", "t\n.model j.0 njf level=2\n.model j.1 njf level=2\n.end\n", &r2);
    try reported(&r2, .@"error", "model 'j.0': level not written");
    try reported(&r2, .@"error", "model 'j.1': level not written");
    try testing.expectEqual(2, r2.count(.@"error"));
}

test "Xyce: a diode card of ngspice's level 3 is an error, a level 1 card is not" {
    // Xyce 7.10 has diode levels 1, 2, 200 and 2002.
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var r1: ir.Report = .init(a);
    const xy = try tr(a, "ngspice", "xyce", "t\n.model dd d level=3.0 is=1e-15 mj=0.3\nD1 a 0 dd area=1 pj=4\nV1 a 0 0.7\n.op\n.end\n", &r1);
    try has(xy, ".model dd d is=1f mj=0.3\n");
    try reported(&r1, .@"error", "model 'dd': level not written: Xyce 7.10's diode has levels 1, 2, 200 and 2002");
    try testing.expectEqual(1, r1.count(.@"error"));
    var r2: ir.Report = .init(a);
    _ = try tr(a, "ngspice", "xyce", "t\n.model dd d level=1 is=1e-15\nD1 a 0 dd\nV1 a 0 0.7\n.op\n.end\n", &r2);
    try clean(&r2);
}

test "a model renamed for Spectre across the files of a project" {
    // The model in one file, the subcircuit of its name in another, the
    // transistor that uses the model in a third: each file gets the rename.
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const g = sprack.find("ngspice").?;
    const files = [_][]const u8{
        ".model nch.1 nmos level=14 lmin=0 lmax=1\n",
        ".subckt nch d g s b\nm0 d g s b nch\n.ends nch\n",
        "M1 d g 0 0 nch\nX1 d g 0 0 nch\n",
    };
    var env: ir.Env = .{};
    for (files) |f| {
        var r: ir.Report = .init(a);
        const nl = try sprack.reader.read(g, a, f, &r, .{ .library = true });
        try env.absorb(a, nl.stmts);
    }
    var out: [3][]const u8 = undefined;
    var r: ir.Report = .init(a);
    for (files, 0..) |f, i| {
        const nl = try sprack.reader.read(g, a, f, &r, .{ .env = &env, .library = true });
        var aw: std.Io.Writer.Allocating = .init(a);
        try sprack.writeIn(a, sprack.find("spectre").?, &aw.writer, &nl, &r, &env);
        out[i] = aw.written();
    }
    try has(out[0], "model nch__m bsim4 {\n");
    try has(out[1], "m0 (d g s b) nch__m\n");
    try has(out[2], "M1 (d g 0 0) nch__m\n");
    try has(out[2], "X1 (d g 0 0) nch\n");
    try testing.expectEqual(0, r.count(.@"error"));
}

test "a model in another file of a project decides its instances' form" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const g = sprack.find("ngspice").?;
    const files = [_][]const u8{
        ".model nm psp103va type=1 tr=27\n",
        ".subckt nfet d g s b w=1u l=1u\nN1 d g s b nm w=w l=l\n.ends nfet\n",
    };
    var env: ir.Env = .{};
    for (files) |f| {
        var r: ir.Report = .init(a);
        const nl = try sprack.reader.read(g, a, f, &r, .{ .library = true });
        try env.absorb(a, nl.stmts);
    }
    var r: ir.Report = .init(a);
    const nl = try sprack.reader.read(g, a, files[1], &r, .{ .env = &env, .library = true });
    inline for (.{ "xyce", "ngspice" }, .{ "MN1 d g s b nm w={w} l={l}\n", "N1 d g s b nm w={w} l={l}\n" }) |to, want| {
        var aw: std.Io.Writer.Allocating = .init(a);
        try sprack.writeIn(a, sprack.find(to).?, &aw.writer, &nl, &r, &env);
        try has(aw.written(), want);
    }
    try testing.expectEqual(0, r.count(.@"error"));
}

test "a resistor model's NARROW and SHORT are written by the target's names" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const deck = "t\n.model rm R RSH=1000 {s}\nR1 1 0 rm L=11u W=5u\nV1 1 0 1\n.op\n.end\n";
    // { from, to, the card's parameters, the card written, a rename reported }
    const cases = [_][5][]const u8{
        .{ "ngspice", "hspice", "narrow=1u short=0.5u", ".model rm r rsh=1000 dw=1u dlr=0.5u\n", "the parameter 'narrow' is spelled 'dw' in hspice" },
        .{ "hspice", "ngspice", "dw=1u dlr=0.5u", ".model rm r rsh=1000 narrow=1u short=0.5u\n", "the parameter 'dlr' is spelled 'short' in ngspice" },
        .{ "ngspice", "spectre", "narrow=1u short=0.5u", "model rm resistor rsh=1000 etch=1u etchl=0.5u\n", "the parameter 'short' is spelled 'etchl' in spectre" },
        .{ "hspice", "spectre", "dw=1u dlr=0.5u", "model rm resistor rsh=1000 etch=1u etchl=0.5u\n", "the parameter 'dw' is spelled 'etch' in spectre" },
        .{ "hspice", "vacask", "dw=1u", "model rm sp_resistor (rsh=1000 narrow=1u)\n", "the parameter 'dw' is spelled 'narrow' in vacask" },
        // ngspice and VACASK take DW and DLR for the two as well.
        .{ "ngspice", "spectre", "dw=1u dlr=0.5u", "model rm resistor rsh=1000 etch=1u etchl=0.5u\n", "the parameter 'dw' is spelled 'etch' in spectre" },
        .{ "vacask", "hspice", "narrow=1u short=0.5u", ".model rm r rsh=1000 dw=1u dlr=0.5u\n", "the parameter 'short' is spelled 'dlr' in hspice" },
    };
    for (cases) |c| {
        var r: ir.Report = .init(a);
        const src = if (std.mem.eql(u8, c[0], "vacask"))
            try std.fmt.allocPrint(a, "t\nground 0\nload \"spice/resistor.osdi\"\nmodel rm sp_resistor (rsh=1000 {s})\nR1 (1 0) rm l=11u w=5u\n", .{c[2]})
        else
            try std.fmt.allocPrint(a, deck, .{c[2]});
        try has(try tr(a, c[0], c[1], src, &r), c[3]);
        try reported(&r, .info, c[4]);
        try clean(&r);
    }
    var back: ir.Report = .init(a);
    try has(try tr(a, "spectre", "ngspice", "// t\nsimulator lang=spectre\nmodel rm resistor rsh=1000 etch=1u etchl=0.5u\nR1 (1 0) rm l=11u w=5u\n", &back), ".model rm r rsh=1000 narrow=1u short=0.5u\n");
    try reported(&back, .info, "the parameter 'etch' is spelled 'narrow' in ngspice");

    // Between ngspice and VACASK the names are the same, and a card with
    // neither parameter is the card it was: nothing is renamed.
    const kept = [_][4][]const u8{
        .{ "ngspice", "vacask", "narrow=1u short=0.5u", "model rm sp_resistor (rsh=1000 narrow=1u short=0.5u)\n" },
        .{ "ngspice", "hspice", "TC1=0.01", ".model rm r rsh=1000 tc1=0.01\n" },
        .{ "ngspice", "xyce", "TC1=0.01", ".model rm r rsh=1000 tc1=0.01\n" },
        .{ "xyce", "spectre", "TC1=0.01", "model rm resistor rsh=1000 tc1=0.01\n" },
    };
    for (kept) |c| {
        var r: ir.Report = .init(a);
        try has(try tr(a, c[0], c[1], try std.fmt.allocPrint(a, deck, .{c[2]}), &r), c[3]);
        try testing.expectEqual(0, r.countCode(.rename) + r.countCode(.loss));
    }

    // The name itself is no parameter of HSPICE's model or Spectre's
    // (ignored there with a warning): it is not handed to one that takes it.
    var r1: ir.Report = .init(a);
    try has(try tr(a, "hspice", "ngspice", try std.fmt.allocPrint(a, deck, .{"dw=1u narrow=3u"}), &r1), ".model rm r rsh=1000 narrow=1u\n");
    try reported(&r1, .warning, "model 'rm': narrow not written: the resistor model of hspice does not take it; that parameter is 'dw' there");
}

test "Xyce's NARROW is ngspice's NARROW and SHORT at twice the number, or the card has no Xyce form" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const deck = "t\n.model rm R RSH=1000 {s}\nR1 1 0 rm L=11u W=5u\nV1 1 0 1\n.op\n.end\n";
    const ng = "ngspice computes R = RSH (L - 2 SHORT) / (W - 2 NARROW)";
    const xy = "xyce computes R = RSH (L - NARROW) / (W - NARROW), with no SHORT";
    // { from, to, the card's parameters, the card written, an info reported }
    const exact = [_][5][]const u8{
        .{ "xyce", "ngspice", "NARROW=1u", ".model rm r rsh=1000 narrow=500n short=500n\n", "model 'rm': narrow=1u of xyce is narrow=500n short=500n, each half its value" },
        .{ "xyce", "vacask", "NARROW=1u", "model rm sp_resistor (rsh=1000 narrow=500n short=500n)\n", "each half its value" },
        .{ "xyce", "hspice", "NARROW=1u", ".model rm r rsh=1000 dw=500n dlr=500n\n", "the parameter 'short' is spelled 'dlr' in hspice" },
        .{ "xyce", "spectre", "NARROW=1u", "model rm resistor rsh=1000 etch=500n etchl=500n\n", "the parameter 'narrow' is spelled 'etch' in spectre" },
        .{ "xyce", "ngspice", "NARROW={a}", ".model rm r rsh=1000 narrow={(a)/2} short={(a)/2}\n", "each half its value" },
        .{ "ngspice", "xyce", "NARROW=1u SHORT=1u", ".model rm r rsh=1000 narrow=2u\n", "model 'rm': narrow=1u short=1u is written narrow=2u, twice the value: xyce has the one parameter for narrow and short" },
        .{ "ngspice", "xyce", "SHORT=0.25u DW=250n", ".model rm r rsh=1000 narrow=500n\n", "twice the value" },
        .{ "hspice", "xyce", "DW='a' DLR='a'", ".model rm r rsh=1000 narrow={(a) * (2)}\n", "twice the value" },
        .{ "spectre", "xyce", "etch=1u etchl=1u", ".model rm r rsh=1000 narrow=2u\n", "twice the value" },
    };
    for (exact) |c| {
        var r: ir.Report = .init(a);
        const src = if (std.mem.eql(u8, c[0], "spectre"))
            try std.fmt.allocPrint(a, "// t\nsimulator lang=spectre\nmodel rm resistor rsh=1000 {s}\nR1 (1 0) rm l=11u w=5u\n", .{c[2]})
        else
            try std.fmt.allocPrint(a, deck, .{c[2]});
        try has(try tr(a, c[0], c[1], src, &r), c[3]);
        try reported(&r, .info, c[4]);
        try clean(&r);
    }
    // Xyce's own SHORT is ignored there with a warning: it is not handed on.
    var r1: ir.Report = .init(a);
    try has(try tr(a, "xyce", "ngspice", try std.fmt.allocPrint(a, deck, .{"NARROW=1u SHORT=0.3u"}), &r1), ".model rm r rsh=1000 narrow=500n short=500n\n");
    try reported(&r1, .warning, "model 'rm': short not written: the resistor model of xyce does not take it; that parameter is 'narrow' there");

    // SHORT is not NARROW (one left out is 0): no Xyce card computes the
    // same, so neither is written and the error states both formulas.
    const none = [_][2][]const u8{ .{ "NARROW=1u", "narrow=1u" }, .{ "SHORT=1u", "short=1u" }, .{ "NARROW=1u SHORT=0.5u", "narrow=1u short=0.5u" }, .{ "NARROW={a} SHORT={b}", "narrow=a short=b" } };
    for (none) |c| {
        var r: ir.Report = .init(a);
        try has(try tr(a, "ngspice", "xyce", try std.fmt.allocPrint(a, deck, .{c[0]}), &r), ".model rm r rsh=1000\n");
        try reported(&r, .@"error", try std.fmt.allocPrint(a, "model 'rm': {s} not written: xyce has the one parameter 'narrow' for narrow and short, and they are not equal here (one left out is 0): " ++ xy, .{c[1]}));
        try reported(&r, .@"error", "; " ++ ng);
    }
    var r2: ir.Report = .init(a);
    _ = try tr(a, "hspice", "xyce", try std.fmt.allocPrint(a, deck, .{"DW=1u"}), &r2);
    try reported(&r2, .@"error", "model 'rm': dw=1u not written: xyce has the one parameter 'narrow' for narrow and short, and they are not equal here (one left out is 0): " ++ xy);
    try reported(&r2, .@"error", "; hspice computes R = RSH (L - 2 DLR) / (W - 2 DW)");
    // NARROW = 0 with no SHORT is Xyce's NARROW = 0: nothing to say.
    var r3: ir.Report = .init(a);
    try has(try tr(a, "ngspice", "xyce", try std.fmt.allocPrint(a, deck, .{"NARROW=0"}), &r3), ".model rm r rsh=1000 narrow=0\n");
    try testing.expectEqual(0, r3.countCode(.rename) + r3.countCode(.loss));
}

test "an inductor's model in Spectre, and its IND" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    // The card's IND is the inductance of a line that gives none: Spectre's
    // card says `l` for it, and the line names the model as its master.
    const ng = "t\nI1 0 a dc 0 ac 1\nL1 a 0 lmod 1m tc1=0.03\nI2 0 b dc 0 ac 1\nL2 b 0 lmod\n.model lmod l tc1=0.01 ind=3m\n.end\n";
    var r1: ir.Report = .init(a);
    const sp = try tr(a, "ngspice", "spectre", ng, &r1);
    try has(sp, "L1 (a 0) lmod l=1m tc1=0.03\n");
    try has(sp, "L2 (b 0) lmod\n");
    try has(sp, "model lmod inductor tc1=0.01 l=3m\n");
    try reported(&r1, .info, "model 'lmod': the parameter 'ind' is spelled 'l' in spectre");
    try clean(&r1);
    var r2: ir.Report = .init(a);
    const back = try tr(a, "spectre", "ngspice", sp, &r2);
    try has(back, "L1 a 0 lmod 1m tc1=0.03\n");
    try has(back, "L2 b 0 lmod\n");
    try has(back, ".model lmod l tc1=0.01 ind=3m\n");
    try reported(&r2, .info, "model 'lmod': the parameter 'l' is spelled 'ind' in ngspice");
    try clean(&r2);
    var r3: ir.Report = .init(a);
    try has(try tr(a, "spectre", "vacask", sp, &r3), "model lmod sp_inductor (tc1=0.01 ind=3m)\n");
    try clean(&r3);
    // Xyce's model has no IND (a warning there, and the line's value is
    // read): not written, from ngspice's `ind` or from Spectre's `l`, which
    // is a multiplier on a Xyce card.
    inline for (.{ .{ "ngspice", ng }, .{ "spectre", sp } }) |c| {
        var r: ir.Report = .init(a);
        try has(try tr(a, c[0], "xyce", c[1], &r), ".model lmod l tc1=0.01\n");
        try reported(&r, .warning, "model 'lmod': ind not written: Xyce's inductor model has no IND");
    }
}

test "each family ngspice gained has a row or a reason in every target" {
    const fams = [_][]const u8{ "mos6", "mos9", "bsim1", "bsim2", "b3soifd", "b3soidd", "b3soipd", "mesa" };
    for ([_][]const u8{ "xyce", "hspice", "spectre", "vacask", "ltspice", "ngspice" }) |d| {
        const g = sprack.find(d).?;
        for (fams) |f| {
            const row = for (g.models) |e| {
                if (std.mem.eql(u8, e.family, f)) break true;
            } else false;
            if (!row and g.noFamilyReason(f) == null) {
                std.debug.print("{s}: family {s} has neither a row nor a reason\n", .{ d, f });
                return error.TestMissingFamily;
            }
        }
    }
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var r: ir.Report = .init(a);
    const out = try tr(a, "ngspice", "xyce", "t\nm1 d g 0 0 m6 l=1u w=1u\n.model m6 nmos level=6 vto=0.5\n.model b1 pmos level=4\n.end\n", &r);
    try has(out, ".model m6 nmos level=6 vto=0.5\n");
    try reported(&r, .@"error", "model 'b1' (bsim1 p) cannot be written for xyce");
    var r1: ir.Report = .init(a);
    try has(try tr(a, "ngspice", "hspice", "t\n.model b1 nmos level=4 k1=0.5\n.model b2 nmos level=5\n.end\n", &r1), ".model b1 nmos level=13 k1=0.5\n.model b2 nmos level=39\n");
}

test "a binned model for a simulator that picks no bin: the bin, or a block with each" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const deck = "t\n.option scale=1u wnflag=1\n.model n.0 nmos level=14 lmin=1.5e-7 lmax=1e-6 wmin=1e-7 wmax=1e-6\n" ++
        ".model n.1 nmos level=14 lmin=1.5e-7 lmax=1e-6 wmin=1e-6 wmax=1e-5\n" ++
        ".subckt q d g w=1 l=0.15 nf=1\nM1 d g 0 0 n w={w} l={l} nf={nf}\n.ends\nX1 d d q w=2\n" ++
        "M2 d d 0 0 n w=4 l=0.15 nf=4\nM3 d d 0 0 n w=0.5 l=0.15\nM4 d d 0 0 n w=0.5 l=2\nM5 d d 0 0 n w=1\n.end\n";
    var r: ir.Report = .init(a);
    const va = try tr(a, "ngspice", "vacask", deck, &r);
    // The width is a finger's (wnflag=1), and a bound is the bin's above it.
    try has(va, "M2 (d d 0 0) 'n.1' w=4 l=0.15 nf=4\n");
    try has(va, "M3 (d d 0 0) 'n.0' w=0.5 l=0.15\n");
    try has(va, "&&(w)*1u/(nf)<9.99999999e-7)\nM1 (d g 0 0) 'n.0' w=w l=l nf=nf\n@elseif");
    try has(va, "M1 (d g 0 0) 'n.1' w=w l=l nf=nf\n@else\nM1 (d g 0 0) n__no_bin w=w l=l nf=nf\n@end\n");
    try reported(&r, .@"error", "no bin of model 'n' is for l=2e-6 and w=5e-7, the width of one finger");
    try reported(&r, .@"error", "gives no l to pick one by");
    try testing.expectEqual(2, r.count(.@"error"));
    // Any other simulator picks it itself.
    try has(try tr(a, "ngspice", "xyce", deck, &r), "M1 d g 0 0 n w={w} l={l} nf={nf}\n");
    // A netlist on a library knows its bins and its scale.
    const on = "{\"stmts\":[{\"kind\":\"mosfet\",\"name\":\"M1\",\"d\":\"d\",\"g\":\"g\",\"s\":\"0\",\"b\":\"0\",\"master\":\"n\"," ++
        "\"params\":{\"w\":\"2\",\"l\":\"0.15\"}},{\"kind\":\"op\"}],\"env\":{\"models\":{\"n\":\"mosfet\"},\"scale\":\"1e-6\"," ++
        "\"bins\":{\"n\":[\"1.5e-7 1e-6 1e-7 1e-6 n.0\",\"1.5e-7 1e-6 1e-6 1e-5 n.1\"]}}}";
    var r2: ir.Report = .init(a);
    const net = try helpers.fromJson(a, "vacask", on, &r2);
    try has(net, "M1 (d g 0 0) 'n.1' w=2 l=0.15\n");
    try has(net, "control\noptions scale=1u\n");
}

test "a module given in the place of a model the dialect has: its own tables say nothing of it" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const net = "{\"stmts\":[{\"kind\":\"model\",\"name\":\"n\",\"family\":\"psp103\",\"polarity\":\"n\",\"params\":{\"thecso\":\"1.2\"}}," ++
        "{\"kind\":\"mosfet\",\"name\":\"M1\",\"d\":\"d\",\"g\":\"g\",\"s\":\"0\",\"b\":\"0\",\"master\":\"n\"}],\"dialect\":\"ngspice\"";
    var own: ir.Report = .init(a);
    const without = try helpers.fromJson(a, "vacask", net ++ "}", &own);
    try has(without, "load \"psp103v4.osdi\"\n");
    try reported(&own, .@"error", "thecso not written");
    var given: ir.Report = .init(a);
    const with = try helpers.fromJson(a, "vacask", net ++ ",\"env\":{\"provided\":{\"psp103\":\"/pdk/psp103.osdi\"}}}", &given);
    try has(with, "load \"/pdk/psp103.osdi\"\n");
    try has(with, "thecso=1.2");
    try testing.expectEqual(0, given.count(.@"error"));
}

test "a bin is picked by the width the source picks it by" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    // Two bins that meet at 1u. Of w=1.6u nf=2 the whole width is in the
    // second, one finger's in the first.
    const deck = "t\n.model n.0 nmos level=54 lmin=1e-7 lmax=1e-6 wmin=1e-7 wmax=1e-6\n" ++
        ".model n.1 nmos level=54 lmin=1e-7 lmax=1e-6 wmin=1e-6 wmax=1e-5\n" ++
        ".subckt x d g w=1u nf=1\nM1 d g 0 0 n w=w l=.2u nf=nf\n.ends\n" ++
        "M1 d g 0 0 n w=1.6u l=.2u nf=2\nM2 d g 0 0 n w=.8u l=.2u nf=2\nX1 d g x w=1.6u nf=2\nX2 d g x w=1.6u\n{s}.end\n";
    const plain = try a.print(deck, .{""});
    const told = try a.print(deck, .{".option wnflag=1\n"});
    var r: ir.Report = .init(a);
    // HSPICE goes by the finger, ngspice by the whole width; both can be told.
    try has(try tr(a, "hspice", "ngspice", plain, &r), ".options wnflag=1\n");
    try has(try tr(a, "ngspice", "hspice", plain, &r), ".option wnflag=0\n");
    try testing.expect(std.mem.indexOf(u8, try tr(a, "ngspice", "ngspice", plain, &r), "wnflag") == null);
    // VACASK picks none: the translation does, as the source would.
    try has(try tr(a, "ngspice", "vacask", plain, &r), "M1 (d g 0 0) 'n.1' w=1.6u");
    try has(try tr(a, "ngspice", "vacask", told, &r), "M1 (d g 0 0) 'n.0' w=1.6u");
    try has(try tr(a, "hspice", "vacask", plain, &r), "M1 (d g 0 0) 'n.0' w=1.6u");
    // Xyce goes by the whole width and cannot be told: the bin by its name,
    // and a warning where the size is a parameter.
    var x: ir.Report = .init(a);
    const xy = try tr(a, "hspice", "xyce", plain, &x);
    try has(xy, "M1 d g 0 0 n.0 w=1.6u l=.2u nf=2\nM2 d g 0 0 n w=.8u l=.2u nf=2\n");
    var said: u32 = 0;
    for (x.items.items) |d| if (std.mem.indexOf(u8, d.msg, "with NF other than 1") != null) {
        said += 1;
        // The device in the subcircuit, and the instance that gives it two fingers.
        try testing.expect(d.line == 5 or d.line == 9);
    };
    try testing.expectEqual(2, said);
    var same: ir.Report = .init(a);
    _ = try tr(a, "ngspice", "xyce", plain, &same);
    for (same.items.items) |d| try testing.expect(std.mem.indexOf(u8, d.msg, "with NF") == null);
}
