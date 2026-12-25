const std = @import("std");
const sprack = @import("sprack");
const testing = std.testing;
const ir = sprack.ir;
const Arena = std.heap.ArenaAllocator;
const helpers = @import("helpers.zig");
const dialects = helpers.dialects;
const outputs = helpers.outputs;
const sample = helpers.sample;
const readAs = helpers.readAs;
const has = helpers.has;
const reported = helpers.reported;
const clean = helpers.clean;
const tr = helpers.tr;
const jsonOf = helpers.jsonOf;
const anyInput = helpers.anyInput;
const countKind = helpers.countKind;
const sameBack = helpers.sameBack;

test "a pulse of width 0, a sine of frequency 0, a port's values and a device's ic=" {
    // measured in all five simulators.
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var r: ir.Report = .init(a);
    const src = "t\nV1 a 0 PULSE(0 1 0 1n 1n 0)\nV2 b 0 SIN(0 1 0)\nC1 a b 1n ic=0.5\n.tran 10n 1u\n.end\n";
    const hs = try tr(a, "ngspice", "hspice", src, &r);
    try has(hs, "V1 a 0 pulse(0 1 0 1n 1n 1u)\nV2 b 0 sin(0 1 1meg)\nC1 a b 1n\n");
    try has(try tr(a, "ngspice", "xyce", src, &r), "V1 a 0 pulse(0 1 0 1n 1n 1u)\nV2 b 0 sin(0 1 1meg)\n");
    // Its own dialect means the same by both, and no width is one kept everywhere.
    try has(try tr(a, "ngspice", "ngspice", src, &r), "pulse(0 1 0 1n 1n 0)");
    try has(try tr(a, "ngspice", "hspice", "t\nV1 a 0 PULSE(0 1 0 1n 1n)\n.op\n.end\n", &r), "V1 a 0 pulse(0 1 0 1n 1n)\n");
    // An .ic starts a .tran in ngspice, and holds .op as well in the others.
    var ro: ir.Report = .init(a);
    const held = "t\nV1 a 0 1\nR1 a 0 1k\n.ic v(a)=0.2\n.op\n.end\n";
    try testing.expect(std.mem.indexOf(u8, try tr(a, "ngspice", "xyce", held, &ro), ".ic v(a)") == null);
    try reported(&ro, .info, "ic: it is not written: ngspice starts a .tran from an .ic");
    try has(try tr(a, "ngspice", "xyce", "t\nR1 a 0 1k\n.ic v(a)=0.2\n.tran 1n 1u\n.end\n", &ro), ".ic v(a)=0.2\n");
    // HSPICE's .dc takes no resistor.
    _ = try tr(a, "ngspice", "hspice", "t\nV1 a 0 1\nR1 a 0 1k\n.dc R1 1k 5k 1k\n.end\n", &ro);
    try reported(&ro, .@"error", "dc.src = R1: HSPICE's .DC sweeps a source");
    // A Spectre port gives half the open-circuit value, there and back.
    const port = try tr(a, "hspice", "spectre", "t\nP1 a 0 port=1 z0=50 dc=1\nR1 a 0 150\n.op\n.end\n", &r);
    try has(port, "port num=1 r=50 dc=500m\n");
    try has(try tr(a, "spectre", "hspice", port, &r), "dc=1");
}

test "a value the target requires but the source lacks is synthesised and reported" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var report: ir.Report = .init(a);
    const ng = try tr(a, "spectre", "ngspice",
        \\// t
        \\fast tran stop=2u errpreset=conservative
    , &report);
    try has(ng, ".tran {2u/1000} 2u\n");
    try reported(&report, .warning, "ngspice needs 'step' but the source gave none");
    // A Spectre-only setting is not copied into another dialect, and not dropped quietly either.
    try reported(&report, .@"error", "tran: 'errpreset=conservative' has no spelling in ngspice");

    // Same dialect: it is kept.
    var r2: ir.Report = .init(a);
    const sp = try tr(a, "spectre", "spectre", "// t\nfast tran stop=2u errpreset=conservative\n", &r2);
    try has(sp, "fast tran stop=2u errpreset=conservative\n");
    try testing.expectEqual(0, r2.items.items.len);
}

test "the report says what crosses: a dropped block's statements, text in another syntax, a block's lines" {
    // Issue 36.
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    // A block the target has not: its statements are counted and kept as comments.
    var r1: ir.Report = .init(a);
    const ng = try tr(a, "hspice", "ngspice", "* t\n.variation\n.element_variation\nr r=10%\nc c=5%\n.end_element_variation\n.end_variation\nR1 a 0 1k\n.end\n", &r1);
    try has(ng, "* [sprack] not written: statgroup\n* [sprack] not written: vary\n* [sprack] not written: vary\n");
    try reported(&r1, .@"error", "statement 'statistics' cannot be written for ngspice: ngspice has no statistics block");
    try reported(&r1, .@"error", ". The 3 statements it holds are not written either, and are in the output as comments");
    // A measure carried as text is the source's syntax: an error between dialects.
    var r2: ir.Report = .init(a);
    _ = try tr(a, "hspice", "ngspice", "t\nV1 out 0 sin(0 1 1k)\nR1 out 0 1k\n.tran 1u 2m\n.meas tran pn1 find phnoise at=1m\n.end\n", &r2);
    try reported(&r2, .@"error", "measure.spec: carried as text: the probes, expressions and numbers in it were not translated; it is hspice text, written as it was");
    // A raw block of three lines: the message says the rest.
    var r3: ir.Report = .init(a);
    _ = try tr(a, "ngspice", "hspice", "t\nR1 a 0 1k\n.control\nsave all\nop\n.endc\n.end\n", &r3);
    // A control script (#50): its analyses are the deck's in a dialect without one.
    try reported(&r3, .info, "script: hspice has no control script; the ngspice script's analyses and outputs are written as the netlist's own");
    // A word ending in a colon is no port: HSPICE reads ngspice's params: as no rule's.
    var r4: ir.Report = .init(a);
    const xy = try tr(a, "hspice", "xyce", "t\n.subckt div a b params: rt=1k\nR1 a b rt\n.ends\nx1 in mid div params: rt=2k\n.end\n", &r4);
    try testing.expect(std.mem.indexOf(u8, xy, "params: params:") == null);
    try reported(&r4, .@"error", "no hspice rule understood this line; it is in the output only as a comment: .subckt div a b params: rt=1k");
    // An instance given parameters, its subcircuit in another file: said once.
    var r5: ir.Report = .init(a);
    _ = try tr(a, "ngspice", "xyce", "t\nX1 a 0 msel rfmode=1\nX2 b 0 msel rfmode=0\n.end\n", &r5);
    try reported(&r5, .warning, "instance 'X1' gives parameters to subcircuit 'msel', which is not in this file; xyce has no conditional blocks");
    try testing.expectEqual(1, r5.countCode(.ambiguous));
    var r6: ir.Report = .init(a);
    _ = try tr(a, "ngspice", "xyce", "t\n.subckt msel a b rfmode=0\nR1 a b 1k\n.ends\nX1 a 0 msel rfmode=1\n.end\n", &r6);
    try testing.expectEqual(0, r6.countCode(.ambiguous));
}

test "ngspice forms ngspice 45 takes: .opt, .opts, .width, .parameters, % and \\ after a blank, dc before a waveform" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var r0: ir.Report = .init(a);
    const nl = try readAs(a, "ngspice", "t\n.opt temp=127\n.opts tnom=77\n.width in=72\n.parameters a=2 b=3\n.param p1=10 %3\n.param p2=10 \\ 3\nVin1 I1 0 dc pulse(0 1 1n 1n 1n 5n 10n)\nI2 I1 0 dc pwl(0 0 1n 1m)\n.end\n", &r0);
    for (nl.stmts) |st| try testing.expect(st.kind != .@"opaque");
    var r1: ir.Report = .init(a);
    const xy = try tr(a, "ngspice", "xyce", "t\n.opt temp=127\n.opts tnom=77\n.width in=72\n.parameters c=4\nV1 a 0 dc pulse(0 1 1n 1n 1n 5n 10n)\nR1 a 0 {1k*c}\n.tran 1n 20n\n.end\n", &r1);
    try has(xy, ".options device temp=127 tnom=77\n");
    try has(xy, ".param c=4\n");
    try has(xy, "V1 a 0 pulse(0 1 1n 1n 1n 5n 10n)\n");
    try reported(&r1, .info, "options: 'in=72' is not written: ngspice's .width in= only sets the columns of printed input");
    try clean(&r1);
    // ngspice's modulo and integer division: none of the others has the
    // second, which is said by what it means.
    var r2: ir.Report = .init(a);
    try has(try tr(a, "ngspice", "xyce", "t\n.param p1=10 %3\n.param p2=10 \\ 3\n.end\n", &r2), ".param p1={10 %3}\n.param p2={int(10/3)}\n");
    try clean(&r2);
    var r3: ir.Report = .init(a);
    try has(try tr(a, "ngspice", "ngspice", "t\n.param p2=10 \\ 3\n.end\n", &r3), ".param p2={10 \\ 3}\n");
}

test "sources: every waveform, and what each target can say" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var report: ir.Report = .init(a);
    const sp = try tr(a, "ngspice", "spectre",
        \\t
        \\V1 a 0 SIN(0.9 0.1 1MEG)
        \\V2 b 0 PWL(0 0 1n 1.8 2n 0)
        \\V3 c 0 EXP(0 5 1u 2u 6u 3u)
        \\V4 d 0 sin(0 1 1k) ac 1
        \\.end
    , &report);
    try has(sp, "V1 (a 0) vsource type=sine sinedc=0.9 ampl=0.1 freq=1M\n");
    try has(sp, "V2 (b 0) vsource type=pwl wave=[0 0 1n 1.8 2n 0]\n");
    try has(sp, "V3 (c 0) vsource type=exp val0=0 val1=5 td1=1u tau1=2u td2=6u tau2=3u\n");
    try has(sp, "V4 (d 0) vsource mag=1 type=sine sinedc=0 ampl=1 freq=1k\n");
    const xy = try tr(a, "spectre", "xyce", sp, &report);
    // The file has no analysis, so what V1 is worth without time is said.
    try has(xy, "V1 a 0 dc 0.9 sin(0.9 0.1 1meg)\n");
    try has(xy, "V2 b 0 pwl(0 0 1n 1.8 2n 0)\n");
    try testing.expectEqual(0, report.count(.@"error") + report.count(.warning));

    // Frequency modulation exists in the SPICE family only.
    var r2: ir.Report = .init(a);
    // ngspice puts the modulating frequency third and the carrier fifth.
    try has(try tr(a, "ngspice", "hspice", "t\nV1 a 0 SFFM(0 1 20k 5 1k)\n.end\n", &r2), "V1 a 0 sffm(0 1 1k 5 20k)\n");
    try clean(&r2);
    _ = try tr(a, "ngspice", "spectre", "t\nV1 a 0 SFFM(0 1 20k 5 1k)\n.end\n", &r2);
    try reported(&r2, .@"error", "vsource.wave = sffm has no spelling in spectre");

    // VACASK: a PWL is a vector of time, value pairs.
    var r3: ir.Report = .init(a);
    const va = try tr(a, "ngspice", "vacask", "t\nV1 a 0 SIN(0.9 0.1 1MEG)\nV2 b 0 PWL(0 0 1n 1)\n.end\n", &r3);
    try has(va, "V1 (a 0) vsource type=\"sine\" sinedc=0.9 ampl=0.1 freq=1M\n");
    try has(va, "V2 (b 0) vsource type=\"pwl\" wave=[0, 0, 1n, 1]\n");
    try clean(&r3);
}

test "a broken grammar file is reported with its path and line" {
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    try tmp.dir.writeFile(io, .{ .sub_path = "bad.spgrammar", .data = "dialect bad\nlexer\nend\n\nrule tran = \".tran\" stop [ step\n" });
    const path = try std.fmt.allocPrint(a, ".zig-cache/tmp/{s}/bad.spgrammar", .{tmp.sub_path});
    var diag: sprack.grammar.Diag = .{};
    try testing.expectError(error.BadGrammar, sprack.resolve(a, io, path, &diag));
    try has(diag.msg, try std.fmt.allocPrint(a, "{s}:5: missing ']' in pattern", .{path}));
    try testing.expectError(error.CannotRead, sprack.resolve(a, io, "no/such.spgrammar", &diag));
    try has(diag.msg, "cannot read no/such.spgrammar");
    try testing.expectError(error.UnknownDialect, sprack.resolve(a, io, "nosuch", &diag));
}

test "behavioural and controlled sources, coupling, switches, lines" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const src =
        \\t
        \\V1 in 0 1
        \\L1 in a 1u
        \\L2 b 0 1u
        \\K1 L1 L2 0.9
        \\B1 out 0 V={v(in)*2}
        \\F1 x 0 V1 3
        \\H1 y 0 V1 50
        \\T1 a 0 b 0 z0=50 td=1n
        \\S1 p 0 in 0 swm on
        \\.model swm sw vt=0.5 vh=0.1 ron=1
        \\.end
    ;
    var r1: ir.Report = .init(a);
    const sp = try tr(a, "ngspice", "spectre", src, &r1);
    try has(sp, "K1 mutual_inductor coupling=0.9 ind1=L1 ind2=L2\n");
    try has(sp, "B1 (out 0) bsource v=v(in)*2\n");
    try has(sp, "F1 (x 0) cccs probe=V1 gain=3\n");
    try has(sp, "H1 (y 0) ccvs probe=V1 rm=50\n");
    try has(sp, "T1 (a 0 b 0) tline z0=50 td=1n\n");
    // Spectre has the switch, as an instance of a vswitch model.
    try has(sp, "S1 (p 0 in 0) swm region=on\n");
    try has(sp, "model swm vswitch vt=0.5 vh=0.1 ron=1\n");

    var r2: ir.Report = .init(a);
    const hs = try tr(a, "ngspice", "hspice", src, &r2);
    // HSPICE has no B element: a voltage expression is an E source with VOL=.
    try has(hs, "EB1 out 0 vol='v(in)*2'\n");
    try reported(&r2, .info, "renamed 'B1' to 'EB1'");
    var r3: ir.Report = .init(a);
    const xy = try tr(a, "ngspice", "xyce", src, &r3);
    try has(xy, "S1 p 0 in 0 swm on\n.model swm vswitch von=600m voff=400m ron=1\n");
    try clean(&r3);
    // References are checked: a sweep over something that is neither a
    // device nor a parameter of the netlist.
    var r4: ir.Report = .init(a);
    _ = try tr(a, "hspice", "spectre", "t\n.param rv=1k\nR1 a 0 rv\n.dc rx 1k 10k 1k\n.end\n", &r4);
    try reported(&r4, .@"error", "dc.src = rx does not name a device in this netlist");
    // A temperature sweep is its own thing.
    var r5: ir.Report = .init(a);
    try has(try tr(a, "ngspice", "spectre", "t\nR1 a 0 1k\n.dc temp -40 125 5\n.end\n", &r5), "dc1 dc param=temp start=-40 stop=125 step=5\n");
    try clean(&r5);
}

test "Xyce S-parameters through .LIN and P ports" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var report: ir.Report = .init(a);
    const src = "t\nV1 in 0 dc 0 ac 1 portnum 1 z0 50\nR1 in 0 50\n.sp lin 3 1meg 3meg\n.end\n";
    const xy = try tr(a, "ngspice", "xyce", src, &report);
    try has(xy, "PV1 in 0 dc 0 port=1 z0=50 ac 1\n");
    try has(xy, ".ac lin 3 1meg 3meg\n.lin\n");
    try clean(&report);
    const back = try readAs(a, "xyce", xy, &report);
    try testing.expectEqual(1, countKind(back, .sp));
    try testing.expectEqual(0, countKind(back, .ac));
}

test "VACASK behavioural sources, dcxf, subckt parentheses, val0/val1" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var r1: ir.Report = .init(a);
    const va = try tr(a, "ngspice", "vacask",
        \\t
        \\.subckt div in out
        \\R1 in out 1k
        \\.ends div
        \\V1 in 0 1
        \\B1 b 0 V={v(in)*2}
        \\B2 0 c I={v(in)*1m}
        \\.tf v(b) V1
        \\.end
    , &r1);
    try has(va, "subckt div (in out)\n");
    try has(va, "ends div\n");
    try has(va, "b1 (b 0) v=v(in)*2\n");
    try has(va, "b2 (0 c) i=v(in)*1m\n");
    try has(va, "analysis tf1 dcxf out=\"b\"\n");
    // dcxf has no input source of its own: it reports every source.
    // dcxf reports every source: the one named is among them.
    try reported(&r1, .warning, "tf.src: dcxf reports tf() and zin() for every independent source");
    try reported(&r1, .warning, "tf.out: dcxf reports tf(), zin() and yin() for every independent source");
    // v0/v1 are not VACASK source parameters, so they are not pulse levels.
    var r2: ir.Report = .init(a);
    const nl = try readAs(a, "vacask", "t\nv1 (a 0) vsource type=\"pulse\" v0=0 v1=1 rise=1n fall=1n width=1n\n", &r2);
    try testing.expect(nl.stmts[0].get("val1") == .none);
}

test "VACASK sources: sine phase, exp origin, pwl, fm, and SPICE defaults" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var r1: ir.Report = .init(a);
    const src =
        \\t
        \\Va a 0 sin(0.5 1 1meg 100n 1e5 30)
        \\Vb b 0 exp(0 1 100n 200n 1u 300n)
        \\Vc c 0 pwl(0 0 1u 1)
        \\Vd d 0 sffm(0 1 2meg 3 200k)
        \\.end
    ;
    const va = try tr(a, "ngspice", "vacask", src, &r1);
    try has(va, "Va (a 0) vsource type=\"sine\" delay=100n sinedc=0.5 ampl=1 freq=1M theta=1e5 tdphase=30\n");
    // td2 counts from delay in VACASK.
    try has(va, "Vb (b 0) vsource type=\"exp\" val0=0 val1=1 delay=100n td2=900n tau1=200n tau2=300n\n");
    try has(va, "Vc (c 0) vsource type=\"pwl\" wave=[0, 0, 1u, 1]\n");
    try has(va, "Vd (d 0) vsource type=\"fm\" sinedc=0 ampl=1 freq=200k modindex=3 modfreq=2M\n");
    try clean(&r1);
    // And back, exactly.
    var r2: ir.Report = .init(a);
    const ng = try tr(a, "vacask", "ngspice", va, &r2);
    try has(ng, "Vb b 0 exp(0 1 100n 200n 1u 300n)\n");
    try has(ng, "Va a 0 sin(0.5 1 1meg 100n 1e5 30)\n");
    // What VACASK defaults differently is an error, never a quiet change.
    var r3: ir.Report = .init(a);
    _ = try tr(a, "ngspice", "vacask", "t\nV1 a 0 pulse(0 1 0 0)\nV2 b 0 sin(0 1)\nV3 c 0 exp(0 1)\n.end\n", &r3);
    try reported(&r3, .@"error", "vsource.rise is 0: VACASK needs rise > 0");
    try reported(&r3, .@"error", "vsource.fall is not given: a VACASK pulse without a fall time never falls");
    try reported(&r3, .@"error", "vsource.width is not given");
    try reported(&r3, .@"error", "vsource.freq is not given: VACASK's default frequency is 1k");
    try reported(&r3, .@"error", "vsource.td2 is not given");
}

test "VACASK coupling, controlled sources, lines, libraries, conditionals" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var r1: ir.Report = .init(a);
    const src =
        \\t
        \\.lib 'models.lib' typ
        \\V1 in 0 1
        \\L1 in 0 1u
        \\L2 b 0 1u
        \\K1 L1 L2 0.9
        \\E1 e 0 in 0 2
        \\G1 0 g in 0 1m
        \\F1 0 f V1 3
        \\H1 h 0 V1 500
        \\T1 c 0 d 0 z0=50 td=1n
        \\.if (a == 1)
        \\R3 x 0 1k
        \\.elseif (a == 2)
        \\R3 x 0 2k
        \\.else
        \\R3 x 0 3k
        \\.endif
        \\.end
    ;
    const va = try tr(a, "ngspice", "vacask", src, &r1);
    const want = [_][]const u8{
        "model mutual mutual\n",                 "load \"tline_ideal.osdi\"\nmodel tline tline_ideal\n",
        "include \"models.lib\" section=typ\n",  "K1 () mutual k=0.9 ind1=\"L1\" ind2=\"L2\"\n",
        "E1 (e 0 in 0) vcvs gain=2\n",           "G1 (0 g in 0) vccs gain=1m\n",
        "F1 (0 f) cccs ctlinst=\"V1\" gain=3\n", "H1 (h 0) ccvs ctlinst=\"V1\" gain=500\n",
        "T1 (c 0 d 0) tline z0=50 td=1n\n",      "@if (a == 1)\n",
        "@elseif (a == 2)\n",                    "@else\n",
        "@end\n",
    };
    for (want) |w| try has(va, w);
    // Read back: the same circuit.
    var r2: ir.Report = .init(a);
    const orig = try readAs(a, "ngspice", src, &r2);
    const back = try readAs(a, "vacask", va, &r2);
    try testing.expectEqual(orig.stmts.len, back.stmts.len + 0);
    var r3: ir.Report = .init(a);
    try has(try tr(a, "ngspice", "vacask", "* lib\n.lib typ\n.param r=1k\n.endl typ\n", &r3), "section typ\nparameters r=1k\nendsection\n");
}

test "controlled sources in POLY, TABLE, LAPLACE, POLE, VCR and VCCAP form" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const src =
        \\t
        \\e1 o1 0 poly(2) a 0 b 0 0 1 1
        \\g2 0 o2 poly(1) a 0 0 1m
        \\f3 0 o3 poly(1) vs 0 2
        \\h4 o4 0 poly(1) vs 0 1k
        \\e5 o5 0 table {v(a)} = (0,0) (1,2) (2,2)
        \\vs s 0 0
        \\.end
    ;
    var r1: ir.Report = .init(a);
    const nl = try readAs(a, "ngspice", src, &r1);
    try testing.expectEqual(5, countKind(nl, .ctlsrc));
    for ([_][]const u8{ "xyce", "hspice" }) |to| {
        var r: ir.Report = .init(a);
        const out = try tr(a, "ngspice", to, src, &r);
        try has(out, "e1 o1 0 poly(2) a 0 b 0 0 1 1\n");
        try has(out, "f3 0 o3 poly(1) vs 0 2\n");
    }
    var r2: ir.Report = .init(a);
    try has(try tr(a, "ngspice", "xyce", src, &r2), "e5 o5 0 table {v(a)} =(0,0)(1,2)(2,2)\n");
    try clean(&r2);
    // A one-input polynomial is Spectre's pvccs; the others are the sources
    // of what they compute.
    var r3: ir.Report = .init(a);
    const sx = try tr(a, "ngspice", "spectre", src, &r3);
    try has(sx, "g2 (0 o2 a 0) pvccs coeffs=[0 1m]\n");
    try has(sx, "e1 (o1 0) bsource v=v(a)+v(b)\n");
    try clean(&r3);
    const h =
        \\t
        \\e1 b 0 laplace a 0 1 / 1 1e-3
        \\e2 b 0 pole a 0 1e4 1e3,0 / 1 1e2,0 1e4,0
        \\g8 o8 0 vcr c 0 2
        \\g9 o9 0 vccap c 0 1u
        \\.end
    ;
    var r4: ir.Report = .init(a);
    const hs = try tr(a, "hspice", "hspice", h, &r4);
    try has(hs, "e1 b 0 laplace a 0 1 / 1 1m\n");
    try has(hs, "e2 b 0 pole a 0 1e4 1k,0 / 1 100,0 1e4,0\n");
    try has(hs, "g8 o8 0 vcr c 0 2\n");
    try clean(&r4);
    var r5: ir.Report = .init(a);
    _ = try tr(a, "hspice", "ngspice", h, &r5);
    try reported(&r5, .@"error", "no ngspice form of this statement can say form = laplace");
}

test "source forms" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const src =
        \\t
        \\v1 a 0 pulse(0 1 0 1n 1n 5n 10n 2)
        \\v2 b 0 dc 0 trnoise(0.1 1n 0 0)
        \\v3 c 0 am(0 0.5 1 100k 1meg 1u 30 45)
        \\v4 d 0 am(0 0.5 1 100k 1meg)
        \\i1 e 0 ac
        \\v5 f 0 dc=0 sin 0 50 100k
        \\.end
    ;
    var r1: ir.Report = .init(a);
    const same = try tr(a, "ngspice", "ngspice", src, &r1);
    try clean(&r1);
    try has(same, "v1 a 0 pulse(0 1 0 1n 1n 5n 10n 2)\n");
    try has(same, "v2 b 0 dc 0 trnoise(0.1 1n 0 0)\n");
    try has(same, "v3 c 0 am(0 0.5 1 100k 1meg 1u 30 45)\n");
    try has(same, "i1 e 0 ac 1\n");
    try has(same, "v5 f 0 dc 0 sin(0 50 100k)\n");
    // HSPICE's AM has no offset and gives the modulation offset relative
    // to the amplitude; it has no pulse count and no trnoise.
    var r2: ir.Report = .init(a);
    const hs = try tr(a, "ngspice", "hspice", src, &r2);
    try has(hs, "v4 d 0 am(1 500m 100k 1meg)\n");
    try reported(&r2, .@"error", "vsource.count = 2 has no spelling in hspice");
    try reported(&r2, .@"error", "vsource.wave = trnoise has no spelling in hspice");
    try reported(&r2, .@"error", "vsource.sinedc = 0 has no spelling in hspice");
    var r3: ir.Report = .init(a);
    try has(try tr(a, "hspice", "ngspice", "t\nv4 d 0 am(2 0.5 100k 1meg)\nv5 e 0 pat (1 0 0 1n 1n 5n b1011)\n.end\n", &r3), "v4 d 0 am(0 1 2 100k 1meg)\n");
    try reported(&r3, .@"error", "vsource.wave = pat has no spelling in ngspice");
}

test "a bare ac in an HSPICE source is a magnitude of 1, not the DC value" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    // HSPICE reads a bare name as a value, so `ac` was the DC value
    // (`v1 a 0 dc {ac}`) and `dc 0 ac` no rule's. ngspice 45 gives 0.5 on
    // this divider for both forms.
    const src = "t\nv1 a 0 ac\nv2 b 0 dc 0 ac\ni1 c 0 ac sin(0 1 1k)\nv3 d 0 1 ac 2 90\nr1 a 0 1k\n.end\n";
    var r: ir.Report = .init(a);
    const ng = try tr(a, "hspice", "ngspice", src, &r);
    try clean(&r);
    try has(ng, "v1 a 0 ac 1\n");
    try has(ng, "v2 b 0 dc 0 ac 1\n");
    try has(ng, "i1 c 0 ac 1 sin(0 1 1k)\n");
    try has(ng, "v3 d 0 dc 1 ac 2 90\n");
}

test "a node is spelled within its scope: a subcircuit's port IN is not the top level's net in" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const src =
        \\* tb (schemify ngspice)
        \\VVIN in 0 dc 0.9
        \\X1 in out vdd! chain
        \\.subckt chain IN OUT VDD
        \\R1 IN out 1k
        \\B1 OUT 0 v={v(in)*2}
        \\.ends chain
        \\.global Vcc
        \\.subckt two a b
        \\R1 a VCC 1
        \\.ends
        \\.end
        \\
    ;
    for ([_][]const u8{ "ngspice", "spectre" }) |to| {
        var r: ir.Report = .init(a);
        const out = try tr(a, "ngspice", to, src, &r);
        const top = if (std.mem.eql(u8, to, "ngspice")) "VVIN in 0 dc 0.9\nX1 in out vdd! chain\n" else "VVIN (in 0) vsource dc=0.9\nX1 (in out vdd!) chain\n";
        try has(out, top);
        // Within one scope, one name: out and OUT, in and IN.
        try has(out, if (std.mem.eql(u8, to, "ngspice")) "R1 IN OUT 1k\n" else "R1 (IN OUT) resistor r=1k\n");
        try has(out, "v(IN)*2");
        // A global node is one name everywhere.
        try has(out, if (std.mem.eql(u8, to, "ngspice")) "R1 a Vcc 1\n" else "R1 (a Vcc) resistor r=1\n");
    }
}

test "Spectre relay and port, VACASK control commands" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const s = "// t\nsimulator lang=spectre\nk1 (a b c 0) relay vt1=1 vt2=0.5\np1 (b 0) port r=50 num=1\n";
    var r1: ir.Report = .init(a);
    const nl = try readAs(a, "spectre", s, &r1);
    try testing.expectEqual(1, countKind(nl, .relay));
    try testing.expectEqual(1, countKind(nl, .vsource));
    var r2: ir.Report = .init(a);
    const x = try tr(a, "spectre", "xyce", s, &r2);
    try has(x, "p1 b 0 port=1 z0=50\n");
    try reported(&r2, .@"error", "Xyce has no relay element");
    const v = "t\ncontrol\n  print stats\n  postprocess(PYTHON, \"runme.py\")\nendc\nembed \"runme.py\" <<<FILE\nprint(1)\n>>>FILE\n";
    var r3: ir.Report = .init(a);
    const vn = try readAs(a, "vacask", v, &r3);
    try testing.expectEqual(2, countKind(vn, .simctl));
    var r4: ir.Report = .init(a);
    const same = try tr(a, "vacask", "vacask", v, &r4);
    try has(same, "control\nprint stats\npostprocess (PYTHON, \"runme.py\")\nendc\n");
    try clean(&r4);
    var r5: ir.Report = .init(a);
    _ = try tr(a, "vacask", "ngspice", v, &r5);
    try reported(&r5, .@"error", "simctl: 'print stats' is a command of vacask's control language");
    try reported(&r5, .@"error", "VACASK embeds a file");
}

test "a zero or missing pulse rise is SPICE's .tran step, written out where the target needs it" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const src = "t\nV1 a 0 pulse(0 1 0 0 0 10n 20n)\nV2 b 0 pulse(0 1 1n)\nR1 a b 1k\n.tran 2n 50n\n.end\n";
    var r1: ir.Report = .init(a);
    const sp = try tr(a, "ngspice", "spectre", src, &r1);
    try has(sp, "V1 (a 0) vsource type=pulse val0=0 val1=1 delay=0 rise=2n fall=2n width=10n period=20n\n");
    try has(sp, "V2 (b 0) vsource type=pulse val0=0 val1=1 delay=1n rise=2n fall=2n\n");
    try reported(&r1, .warning, "vsource.rise is 0: ngspice means the tran.step by that, and spectre needs it said; wrote 2n");
    try clean(&r1);
    var r2: ir.Report = .init(a);
    const va = try tr(a, "ngspice", "vacask", src, &r2);
    try has(va, "delay=1n rise=2n fall=2n width=50n\n");
    try clean(&r2);
    // No .tran to take the step from: the value cannot be known.
    var r3: ir.Report = .init(a);
    _ = try tr(a, "ngspice", "spectre", "t\nV1 a 0 pulse(0 1 0 0 0 10n 20n)\n.op\n.end\n", &r3);
    try reported(&r3, .@"error", "vsource.rise is 0: Spectre refuses a zero rise time");
}

test "VACASK pulse: a width given as 0 is SPICE's TSTOP, as a missing one" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var report: ir.Report = .init(a);
    // ngspice takes a zero PW as the final time; VACASK's width=0 has no flat top.
    const va = try tr(a, "ngspice", "vacask", "t\nV1 a 0 PULSE(0 1 0 1n 1n 0 0)\nR1 a 0 1k\n.tran 10n 1u\n.end\n", &report);
    try has(va, "width=1u period=0\n");
    try reported(&report, .warning, "vsource.width is 0: ngspice means the tran.stop by that");
}

test "SFFM argument order, HSPICE and Xyce against ngspice" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    // HSPICE SFFM(VO VA FC MDI FS); ngspice SFFM(VO VA FM MDI FC), MDI 90 when left out.
    {
        var r: ir.Report = .init(a);
        const out = try tr(a, "hspice", "ngspice", "t\nv1 a 0 sffm(0 1 10meg 0.5 1meg)\nv2 b 0 sffm(0 1 10meg)\n.tran 1n 2u\n.end\n", &r);
        try has(out, "v1 a 0 sffm(0 1 1meg 0.5 10meg)\n");
        try has(out, "v2 b 0 sffm(0 1 0 0 10meg)\n");
        try reported(&r, .warning, "limits the SFFM modulation index");
    }
    var r2: ir.Report = .init(a);
    try has(try tr(a, "hspice", "xyce", "t\nv1 a 0 sffm(0 1 10meg 0.5 1meg)\n.end\n", &r2), "v1 a 0 sffm(0 1 10meg 0.5 1meg)\n");
}

test "an EXP source's left-out values are written out where the target means others" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const src = "t\nV1 a 0 EXP(0 1)\nR1 a 0 1k\n.tran 1n 20n\n.end\n";
    // ngspice's TD1 is the time step, Xyce's is 0; the other three agree.
    var r: ir.Report = .init(a);
    try has(try tr(a, "ngspice", "xyce", src, &r), "V1 a 0 exp(0 1 1n)\n");
    try reported(&r, .warning, "vsource.td1 is not given: ngspice means the tran.step by that, and xyce needs it said; wrote 1n");
    try testing.expectEqual(1, r.countCode(.synthesized));
    try testing.expectEqual(0, r.count(.@"error"));
    // And back: Xyce's 0 is said by the smallest delay ngspice takes as
    // given, where it reads a 0 as left out (y1).
    var r2: ir.Report = .init(a);
    try has(try tr(a, "xyce", "ngspice", src, &r2), "V1 a 0 exp(0 1 1a)\n");
    try reported(&r2, .warning, "vsource.td1 is 0: ngspice reads a 0 there as not given and would take the tran.step; wrote 1a, which it takes as given");
    try testing.expectEqual(0, r2.count(.@"error"));
    try testing.expectEqual(1, r2.countCode(.synthesized));
    // A 0 that Xyce assumes is still written where a later value needs its
    // place (HSPICE's TD1 is 0 too; a 0 in ngspice is its step, y1).
    var r3: ir.Report = .init(a);
    try has(try tr(a, "hspice", "xyce", "t\nV1 a 0 EXP(0 1 0 2n 5n 1n)\nR1 a 0 1k\n.tran 1n 20n\n.end\n", &r3), "V1 a 0 exp(0 1 0 2n 5n 1n)\n");
    try testing.expectEqual(0, r3.count(.@"error") + r3.countCode(.synthesized));
    // LTspice assumes 0 for all four; TD2 counts from TD1.
    var r4: ir.Report = .init(a);
    try has(try tr(a, "ngspice", "ltspice", src, &r4), "V1 a 0 exp(0 1 1n 1n 2n 1n)\n");
    try reported(&r4, .warning, "vsource.td2 is not given: ngspice means td1 plus the tran.step by that, and ltspice needs it said; wrote 2n");
    try testing.expectEqual(0, r4.count(.@"error"));
    var r5: ir.Report = .init(a);
    try has(try tr(a, "xyce", "ltspice", src, &r5), "V1 a 0 exp(0 1 0 1n 1n 1n)\n");
    // VACASK's delay is 0 and its td2 counts from the delay.
    var r6: ir.Report = .init(a);
    try has(try tr(a, "ngspice", "vacask", src, &r6), "V1 (a 0) vsource type=\"exp\" val0=0 val1=1 delay=1n td2=1n tau1=1n tau2=1n\n");
    try testing.expectEqual(0, r6.count(.@"error"));
    var r7: ir.Report = .init(a);
    const va = "t\nground 0\nmodel vsource vsource\nV1 (a 0) vsource type=\"exp\" val0=0 val1=1 td2=3n tau1=1n tau2=1n\ncontrol\nanalysis tran1 tran step=1n stop=20n\nendc\n";
    try has(try tr(a, "vacask", "ngspice", va, &r7), "V1 a 0 exp(0 1 1a 1n 3n 1n)\n");
    // What LTspice leaves out is an instant edge: no other dialect means that.
    var r8: ir.Report = .init(a);
    _ = try tr(a, "ltspice", "ngspice", src, &r8);
    try reported(&r8, .@"error", "vsource.tau1 is not given: LTspice's default rise time constant is 0, an instant rise");
    // Nothing in the netlist to take the step from.
    var r9: ir.Report = .init(a);
    _ = try tr(a, "ngspice", "xyce", "t\nV1 a 0 EXP(0 1)\nR1 a 0 1k\n.op\n.end\n", &r9);
    try reported(&r9, .warning, "vsource.td1 is not given: ngspice means the tran.step by that and xyce does not, and this netlist has no tran to take it from");
}

test "an EXP source crossing into or out of HSPICE and Spectre says what was left out" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const tran = "R1 a 0 1k\n.tran 2n 50n\n.end\n";
    const ng = "t\nV1 a 0 EXP(0 1)\nI1 0 a EXP(0 1 3n 0.5n 6n)\n" ++ tran;
    // Into them: ngspice's step, and TD1 plus the step.
    var r: ir.Report = .init(a);
    const hs = try tr(a, "ngspice", "hspice", ng, &r);
    try has(hs, "V1 a 0 exp(0 1 2n 2n 4n 2n)\n");
    try has(hs, "I1 0 a exp(0 1 3n 0.5n 6n 2n)\n");
    try reported(&r, .warning, "vsource.tau1 is not given: ngspice means the tran.step by that, and hspice needs it said; wrote 2n");
    try reported(&r, .warning, "isource.tau2 is not given: ngspice means the tran.step by that, and hspice needs it said; wrote 2n");
    try testing.expectEqual(0, r.count(.@"error"));
    var r1: ir.Report = .init(a);
    const sp = try tr(a, "ngspice", "spectre", ng, &r1);
    try has(sp, "V1 (a 0) vsource type=exp val0=0 val1=1 td1=2n tau1=2n td2=4n tau2=2n\n");
    try has(sp, "I1 (0 a) isource type=exp val0=0 val1=1 td1=3n tau1=0.5n td2=6n tau2=2n\n");
    try testing.expectEqual(0, r1.count(.@"error"));
    // Xyce's TD1 is 0, as theirs; the rest is the step.
    var r2: ir.Report = .init(a);
    try has(try tr(a, "xyce", "hspice", ng, &r2), "V1 a 0 exp(0 1 0 2n 2n 2n)\n");
    var r3: ir.Report = .init(a);
    try has(try tr(a, "xyce", "spectre", ng, &r3), "V1 (a 0) vsource type=exp val0=0 val1=1 tau1=2n td2=2n tau2=2n\n");

    // Out of HSPICE: TAU1 is half of what is left after TD1, nothing falls
    // within the run (TD2 is the stop, and TAU2 then plays no part), TAU2 is
    // half of what is left after TD2.
    const hsrc = "t\nV1 a 0 EXP(0 1)\nV2 b 0 EXP(0 1 3n)\nI1 0 a EXP(0 1 3n 0.5n 6n)\nR2 b 0 1k\n" ++ tran;
    var r4: ir.Report = .init(a);
    const xy = try tr(a, "hspice", "xyce", hsrc, &r4);
    try has(xy, "V1 a 0 exp(0 1 0 25n 50n)\n");
    try has(xy, "V2 b 0 exp(0 1 3n 23500p 50n)\n");
    try has(xy, "I1 0 a exp(0 1 3n 0.5n 6n 22n)\n");
    try reported(&r4, .warning, "vsource.tau1 is not given: hspice means (tran.stop - td1) / 2 by that, and xyce needs it said; wrote 23500p");
    try reported(&r4, .warning, "vsource.td2 is not given: hspice means the tran.stop by that, and xyce needs it said; wrote 50n");
    try reported(&r4, .warning, "isource.tau2 is not given: hspice means (tran.stop - td2) / 2 by that, and xyce needs it said; wrote 22n");
    try testing.expectEqual(0, r4.count(.@"error") + r4.countCode(.ambiguous));
    // Spectre's TAU1 and TAU2 are a hundredth of the stop: only those differ.
    var r5: ir.Report = .init(a);
    const hsp = try tr(a, "hspice", "spectre", hsrc, &r5);
    try has(hsp, "V1 (a 0) vsource type=exp val0=0 val1=1 tau1=25n\n");
    try has(hsp, "I1 (0 a) isource type=exp val0=0 val1=1 td1=3n tau1=0.5n td2=6n tau2=22n\n");
    try testing.expectEqual(0, r5.count(.@"error"));
    // Out of Spectre.
    const ssrc = "// t\nsimulator lang=spectre\nV1 (a 0) vsource type=exp val0=0 val1=1\nI1 (0 a) isource type=exp val0=0 val1=1 td1=3n tau1=0.3n td2=6n\nR1 (a 0) resistor r=1k\ntran1 tran step=2n stop=50n\n";
    var r6: ir.Report = .init(a);
    const sx = try tr(a, "spectre", "xyce", ssrc, &r6);
    try has(sx, "V1 a 0 exp(0 1 0 500p 50n)\n");
    try has(sx, "I1 0 a exp(0 1 3n 0.3n 6n 500p)\n");
    try reported(&r6, .warning, "vsource.tau1 is not given: spectre means tran.stop / 100 by that, and xyce needs it said; wrote 500p");
    try testing.expectEqual(0, r6.count(.@"error"));
    var r7: ir.Report = .init(a);
    const sh = try tr(a, "spectre", "hspice", ssrc, &r7);
    try has(sh, "V1 a 0 exp(0 1 0 500p)\n");
    try has(sh, "I1 0 a exp(0 1 3n 0.3n 6n 500p)\n");
    try testing.expectEqual(0, r7.count(.@"error"));
    // LTspice and VACASK cannot leave TAU2 out: where it plays no part (no
    // TD2, so no fall within the run) it is written as the step (#75).
    var r8: ir.Report = .init(a);
    try has(try tr(a, "hspice", "ltspice", hsrc, &r8), "V2 b 0 exp(0 1 3n 23500p 50n 2n)\n");
    try reported(&r8, .warning, "vsource.tau2 is not given: without vsource.td2 hspice means it plays no part within the run, and ltspice needs it said; wrote 2n");
    try testing.expectEqual(0, r8.count(.@"error"));
    const one = "t\nV1 a 0 EXP(0 1 3n 0.5n)\n" ++ tran;
    for ([_][]const u8{ "ltspice", "vacask" }) |to| {
        var rt: ir.Report = .init(a);
        _ = try tr(a, "hspice", to, one, &rt);
        try testing.expectEqual(0, rt.count(.@"error"));
    }
    // A Spectre run with no step: a hundredth of the stop.
    var r11: ir.Report = .init(a);
    try has(try tr(a, "spectre", "ltspice", "// t\nsimulator lang=spectre\nV1 (a 0) vsource type=exp val0=0 val1=1 td1=3n tau1=0.5n\nR1 (a 0) resistor r=1k\ntran1 tran stop=50n\n", &r11), "V1 a 0 exp(0 1 3n 0.5n 50n 500p)\n");
    try testing.expectEqual(0, r11.count(.@"error"));

    // No .tran to take the stop from.
    var r9: ir.Report = .init(a);
    _ = try tr(a, "hspice", "xyce", "t\nV1 a 0 EXP(0 1)\nR1 a 0 1k\n.op\n.end\n", &r9);
    try reported(&r9, .warning, "vsource.tau1 is not given: hspice means (tran.stop - td1) / 2 by that and xyce does not, and this netlist has no tran to take it from");
    var r10: ir.Report = .init(a);
    _ = try tr(a, "spectre", "hspice", "// t\nsimulator lang=spectre\nV1 (a 0) vsource type=exp val0=0 val1=1\nR1 (a 0) resistor r=1k\n", &r10);
    try reported(&r10, .warning, "vsource.tau1 is not given: spectre means tran.stop / 100 by that and hspice does not, and this netlist has no tran to take it from");
}

test "a 0 in an ngspice EXP source is a value left out" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    // Out of ngspice a 0 is its default, said where the target reads a 0 as 0.
    const src = "t\nV1 a 0 EXP(0 1 0 0.5n 0 0)\nR1 a 0 1k\n.tran 2n 50n\n.end\n";
    var r: ir.Report = .init(a);
    try has(try tr(a, "ngspice", "xyce", src, &r), "V1 a 0 exp(0 1 2n 0.5n 4n 2n)\n");
    try reported(&r, .warning, "vsource.td1 is 0: ngspice means the tran.step by that, and xyce needs it said; wrote 2n");
    try reported(&r, .warning, "vsource.td2 is 0: ngspice means td1 plus the tran.step by that, and xyce needs it said; wrote 4n");
    try testing.expectEqual(0, r.count(.@"error"));
    // Into ngspice a 0 delay is the smallest one it takes as given.
    var r2: ir.Report = .init(a);
    const out = try tr(a, "hspice", "ngspice", "t\nV1 a 0 EXP(0 1 3n 0.5n)\nI2 0 b EXP(0 1)\nR1 a 0 1k\nR2 b 0 1k\n.tran 2n 50n\n.end\n", &r2);
    try has(out, "V1 a 0 exp(0 1 3n 0.5n 50n)\n");
    try has(out, "I2 0 b exp(0 1 1a 25n 50n)\n");
    try reported(&r2, .warning, "isource.td1 is 0: ngspice reads a 0 there as not given and would take the tran.step; wrote 1a, which it takes as given");
    try testing.expectEqual(0, r2.count(.@"error"));
    // An instant edge has no ngspice form, and neither has a TD2 of 0.
    var r3: ir.Report = .init(a);
    _ = try tr(a, "xyce", "ngspice", "t\nV1 a 0 EXP(0 1 3n 0 0 0)\nR1 a 0 1k\n.tran 2n 50n\n.end\n", &r3);
    try reported(&r3, .@"error", "vsource.tau1 is 0: ngspice reads a 0 there as not given and takes the tran.step for it; a 0 cannot be said");
    try reported(&r3, .@"error", "vsource.td2 is 0: ngspice reads a 0 there as not given and takes td1 plus the tran.step for it; a 0 cannot be said");
    try testing.expectEqual(3, r3.count(.@"error"));
}

test "a PWL's repeat into LTspice: from the first point REPEAT FOREVER, from another a loss (#73)" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var r1: ir.Report = .init(a);
    const out = try tr(a, "ngspice", "ltspice", "t\nV1 a 0 pwl(0 0 1m 1 2m 0) r=0\nI1 0 b pwl(0 0 1m 1m 2m 0) r=1m td=1m m=2\nR1 a 0 1k\nR2 b 0 1k\n.tran 10u 5m\n.end\n", &r1);
    try has(out, "V1 a 0 pwl repeat forever (0 0 1m 1 2m 0) endrepeat\nI1 0 b pwl(0 0 1m 2m 2m 0)\n");
    try reported(&r1, .@"error", "isource.repeat = 1m has no spelling in ltspice: LTspice repeats a PWL from its first point only");
    try reported(&r1, .@"error", "isource: 'td=1m' has no spelling in ltspice, whose isource takes no such instance parameter");
    try testing.expectEqual(2, r1.countCode(.loss));
    // And back: REPEAT FOREVER is SPICE's r=0.
    var r3: ir.Report = .init(a);
    try has(try tr(a, "ltspice", "ngspice", "t\nV1 a 0 PWL REPEAT FOREVER (0 0 1m 1 2m 0) ENDREPEAT\nR1 a 0 1k\n.tran 10u 5m\n.end\n", &r3), "V1 a 0 pwl(0 0 1m 1 2m 0) r=0\n");
    // What LTspice's own sources take stays, and is a loss elsewhere.
    const lt = "t\nV1 a 0 pwl(0 0 1m 1) Rser=1 Cpar=1p\nI1 0 b 1m load\nR1 a 0 1k\nR2 b 0 1k\n.tran 10u 5m\n.end\n";
    var r2: ir.Report = .init(a);
    try has(try tr(a, "ltspice", "ltspice", lt, &r2), "V1 a 0 pwl(0 0 1m 1) rser=1 cpar=1p\nI1 0 b dc 1m load\n");
    try testing.expectEqual(0, r2.items.items.len);
    var r4: ir.Report = .init(a);
    try has(try tr(a, "ltspice", "ngspice", lt, &r4), "V1 a 0 pwl(0 0 1m 1)\nI1 0 b dc 1m\n");
    try reported(&r4, .@"error", "vsource.rser = 1 has no spelling in ngspice");
    try reported(&r4, .@"error", "isource.load = yes has no spelling in ngspice");
    // LTspice's r= on a current source is no repeat: never written as ngspice's r=.
    var r5: ir.Report = .init(a);
    try has(try tr(a, "ltspice", "ngspice", "t\nI1 0 b 1m r=1k\nR2 b 0 1k\n.op\n.end\n", &r5), "I1 0 b dc 1m\n");
    try reported(&r5, .@"error", "isource: 'r=1k' has no spelling in ngspice");
}

test "the cycles of an LTspice sine have a slot, and are a loss where a sine has none" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const src = "t\nV1 a 0 sine(0 1 1k 0 0 0 3)\nI1 0 b sine(0 1m 1k 0.5m 0 90 2.5)\nR1 a 0 1k\nR2 b 0 1k\n.tran 10u 5m\n.end\n";
    var r1: ir.Report = .init(a);
    try has(try tr(a, "ltspice", "ltspice", src, &r1), "V1 a 0 sine(0 1 1k 0 0 0 3)\nI1 0 b sine(0 1m 1k 0.5m 0 90 2.5)\n");
    try testing.expectEqual(0, r1.items.items.len);
    var r2: ir.Report = .init(a);
    try has(try tr(a, "ltspice", "ngspice", src, &r2), "V1 a 0 sin(0 1 1k 0 0 0)\n");
    try reported(&r2, .@"error", "vsource.count = 3 has no spelling in ngspice");
    try reported(&r2, .@"error", "isource.count = 2.5 has no spelling in ngspice");
    // A pulse's number of pulses is the same in both (two, then the first value).
    var r3: ir.Report = .init(a);
    try has(try tr(a, "ngspice", "ltspice", "t\nV1 a 0 pulse(0 1 0 1u 1u 0.5m 1m 2)\nR1 a 0 1k\n.tran 10u 5m\n.end\n", &r3), "V1 a 0 pulse(0 1 0 1u 1u 0.5m 1m 2)\n");
    try clean(&r3);
}

test "a balanced HSPICE port, its legs against a third node" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const src = "t\nP1 a b 0 port=1 z0=50\nP2 c 0 port=2 z0=50\nr1 a b 100\nr2 b c 1k\n.ac dec 10 1 1g\n.lin\n.end\n";
    var r: ir.Report = .init(a);
    try has(try sameBack(a, "hspice", "hspice", src, &r), "P1 a b 0 port=1 z0=50\nP2 c 0 port=2 z0=50\n");
    var r1: ir.Report = .init(a);
    try has(try tr(a, "hspice", "spectre", src, &r1), "P1 (a b) port num=1 r=50\n");
    try reported(&r1, .@"error", "vsource.portref = 0 has no spelling in spectre");
}

test "HSPICE PAT sources: repeats between bit groups, and a named .pat" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const src = "t\n.pat a2=[b10 b01] r=1\nv1 a 0 pat (1 0 1n 0.2n 0.4n 2n b1011 r=1 rb=2 b0m1)\nv2 b 0 pat 2 0 0 0.1n 0.1n 1n a2\nr1 a b 1k\n.tran 1n 10n\n.end\n";
    var r: ir.Report = .init(a);
    const nl = try readAs(a, "hspice", src, &r);
    try clean(&r);
    try testing.expectEqual(1, countKind(nl, .pattern));
    try testing.expectEqual(2, countKind(nl, .vsource));
    var r1: ir.Report = .init(a);
    const hs = try sameBack(a, "hspice", "hspice", src, &r1);
    try has(hs, ".pat a2=[b10 b01] r=1\n");
    try has(hs, "v1 a 0 pat(1 0 1n 0.2n 0.4n 2n b1011 r=1 rb=2 b0m1)\n");
    var r2: ir.Report = .init(a);
    _ = try tr(a, "hspice", "spectre", src, &r2);
    try reported(&r2, .@"error", "statement 'pattern' cannot be written for spectre");
    // A function's arguments are not taken for such repeats.
    var r3: ir.Report = .init(a);
    const f = try readAs(a, "hspice", "t\n.param f(x)='x*2'\n.end\n", &r3);
    try testing.expectEqual(1, countKind(f, .func));
}

test "HSPICE .data read from files" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const src = "t\n.param rl=1k\nr1 a 0 rl\nv1 a 0 1\n.data rows LAM FILE='l1.dat' rl=1\n.enddata\n.dc data=rows\n.end\n";
    var r: ir.Report = .init(a);
    const nl = try readAs(a, "hspice", src, &r);
    try clean(&r);
    try testing.expectEqual(1, countKind(nl, .data));
    try has(try jsonOf(a, &nl), "\"join\":\"lam\",\"files\":\"FILE='l1.dat' rl=1\"");
    var r1: ir.Report = .init(a);
    try has(try sameBack(a, "hspice", "hspice", src, &r1), ".data rows lam FILE='l1.dat' rl=1\n.enddata\n");
    var r2: ir.Report = .init(a);
    _ = try tr(a, "hspice", "xyce", src, &r2);
    try testing.expect(r2.countCode(.unsupported) >= 1);
}

test "HSPICE statements of its own are unsupported elsewhere, with the reason" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const lines = [_][]const u8{
        ".connect b c",                          ".dcsens v(d)",                   ".acmatch v(d)",       ".net v(out) vin",
        ".power v1",                             ".check edge (a b) 1n 2n",        ".dout a 0.5 (0n 1)",  ".biaschk 'nmos' region=cutoff",
        ".mosra reltotaltime=1e8",               ".appendmodel m1 mosra nch nmos", ".ptdnoise v(a) 1n",   ".sample fs=1meg",
        ".acphasenoise v(a) (v1) dec 10 1 1meg", ".load file=load_ic.ic0",         ".vec 'vec_stim.vec'", "s1 p1 p2 mname=smod",
    };
    for (lines) |l| {
        const src = try std.fmt.allocPrint(a, "t\nr1 a 0 1k\n{s}\n.end\n", .{l});
        var r: ir.Report = .init(a);
        _ = try tr(a, "hspice", "spectre", src, &r);
        try testing.expectEqual(0, r.countCode(.untranslated));
        try testing.expectEqual(1, r.countCode(.unsupported));
        // In HSPICE itself the line is understood: no note that it was not.
        var r1: ir.Report = .init(a);
        try has(try tr(a, "hspice", "hspice", src, &r1), l);
        try testing.expectEqual(0, r1.countCode(.oneway));
    }
}

test "an S-parameter port into VACASK says how to rebuild it" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var r: ir.Report = .init(a);
    _ = try tr(a, "ngspice", "vacask", "t\nV1 in 0 dc 0 ac 1 portnum 1 z0 50\nV2 out 0 dc 0 ac 0 portnum 2 z0 50\nr1 in out 1k\n.sp dec 10 1k 1g\n.end\n", &r);
    try reported(&r, .@"error", "vsource.portnum = 1 has no spelling in vacask: a VACASK acsp port is a voltage source and a series resistor");
    try reported(&r, .@"error", "vsource.z0 = 50 has no spelling in vacask: the port impedance is a series resistor");
    try testing.expectEqual(4, r.countCode(.loss));
}

test "a source with a waveform is worth the same without time in every dialect" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const deck = "t\nV1 a 0 DC 1 SIN(0.5 0.1 1meg)\nV2 b 0 PULSE(0.2 1 0 1n 1n)\nV3 c 0 PWL(0 0.3 1n 1)\n" ++
        "R1 a b 1k\nR2 c 0 1k\n.op\n.dc V1 0 2 1\n.tran 1n 10n\n.ac dec 1 1 10\n.end\n";
    var r: ir.Report = .init(a);
    // Xyce takes a source with no DC value for 0.
    const xy = try tr(a, "ngspice", "xyce", deck, &r);
    try has(xy, "V1 a 0 dc 1 sin(0.5 0.1 1meg)\n");
    try has(xy, "V2 b 0 dc 0.2 pulse(0.2 1 0 1n 1n");
    try has(xy, "V3 c 0 dc 0.3 pwl(0 0.3 1n 1)\n");
    // ... and the others for the waveform's start.
    try has(try tr(a, "xyce", "hspice", deck, &r), "V2 b 0 dc 0 pulse(0.2 1 0 1n 1n");
    try has(try tr(a, "ngspice", "hspice", deck, &r), "V2 b 0 pulse(0.2 1 0 1n 1n");
    // VACASK looks at the waveform whatever the DC value says.
    const va = try tr(a, "ngspice", "vacask", deck, &r);
    try has(va, "control\nalter instance(\"V1\") type=\"dc\"\nanalysis op1 op\nsweep sweep1 instance=\"V1\"");
    try has(va, "analysis dc1 op\nalter instance(\"V1\") type=\"sine\"\nanalysis tran1 tran ");
    try has(va, "alter instance(\"V1\") type=\"dc\"\nanalysis ac1 ac ");
    try testing.expect(std.mem.indexOf(u8, va, "instance(\"V2\")") == null);
    // Read back, that is the source's DC value again, and not a command.
    var back: ir.Report = .init(a);
    const ng = try tr(a, "vacask", "ngspice", va, &back);
    try has(ng, "V1 a 0 dc 1 sin(0.5 0.1 1meg)\n");
    try testing.expect(std.mem.indexOf(u8, ng, "alter") == null);
    try testing.expectEqual(0, back.count(.@"error"));
    // A netlist of VACASK's own that says no such thing means the waveform.
    const own = "t\nground 0\nmodel vsource vsource\nV1 (a 0) vsource dc=1 type=\"pulse\" val0=0.2 val1=1 rise=1n\n" ++
        "control\nanalysis op1 op\nendc\n";
    try has(try tr(a, "vacask", "ngspice", own, &back), "V1 a 0 dc 0.2 pulse(0.2 1)\n");
    // With no analysis but a transient nothing is said.
    const only = "t\nV1 a 0 DC 1 SIN(0.5 0.1 1meg)\nR1 a 0 1k\n.tran 1n 10n\n.end\n";
    const plain = try tr(a, "ngspice", "vacask", only, &r);
    try testing.expect(std.mem.indexOf(u8, plain, "alter") == null);
}
