const std = @import("std");
const sprack = @import("sprack");
const testing = std.testing;
const ir = sprack.ir;
const Arena = std.heap.ArenaAllocator;
const helpers = @import("helpers.zig");
const outputs = helpers.outputs;
const readAs = helpers.readAs;
const has = helpers.has;
const reported = helpers.reported;
const clean = helpers.clean;
const tr = helpers.tr;
const jsonOf = helpers.jsonOf;
const countKind = helpers.countKind;
const sameBack = helpers.sameBack;

test "a number the simulator stops on, and a value it refuses beside an analysis" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var r1: ir.Report = .init(a);
    _ = try tr(a, "ngspice", "xyce", "t\nV1 a 0 1\nR1 a 0 1k\n.ac dec 1.5 -1 100\n.end\n", &r1);
    try reported(&r1, .@"error", "ac.points = 1.5: Xyce stops on a sweep");
    try reported(&r1, .@"error", "ac.fstart = -1: Xyce stops on a frequency");
    // METHOD stops an .ac there, and is what a .tran integrates by.
    var r2: ir.Report = .init(a);
    const ac = try tr(a, "ngspice", "xyce", "t\nV1 a 0 1\nR1 a 0 1k\n.options method=gear reltol=1e-4\n.ac dec 1 1 100\n.end\n", &r2);
    try has(ac, ".options timeint reltol=1e-4\n");
    try reported(&r2, .warning, "options.method is not written beside ac");
    var r3: ir.Report = .init(a);
    const tran = try tr(a, "ngspice", "xyce", "t\nV1 a 0 1\nR1 a 0 1k\n.options method=gear reltol=1e-4\n.tran 1n 1u\n.end\n", &r3);
    try has(tran, ".options timeint reltol=1e-4 method=gear\n");
}

test "a current as the output of .tf: ngspice i(), VACASK's branch unknown, an error where it is not measured" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const src = "t\nVin in 0 1\nR1 in out 1k\nVmeasure out 0 0\n.tf i(Vmeasure) Vin\n.end\n";
    var r1: ir.Report = .init(a);
    const nl = try readAs(a, "ngspice", src, &r1);
    try testing.expectEqual(1, countKind(nl, .tf));
    try has(try tr(a, "ngspice", "ngspice", src, &r1), ".tf i(Vmeasure) Vin\n");
    try clean(&r1);
    var r2: ir.Report = .init(a);
    const va = try tr(a, "ngspice", "vacask", src, &r2);
    try has(va, "analysis tf1 dcxf out=\"Vmeasure:flow(br)\"\n");
    try testing.expectEqual(0, r2.count(.@"error"));
    // Read back, the suffix marks the current; a plain node is still `out`.
    var r3: ir.Report = .init(a);
    const back = try readAs(a, "vacask", va, &r3);
    try testing.expectEqual(1, countKind(back, .tf));
    for (back.stmts) |st| if (st.kind == .tf) try testing.expectEqualStrings("Vmeasure", st.get("iout").atom);
    var r4: ir.Report = .init(a);
    try has(try tr(a, "ngspice", "vacask", "t\nV1 a 0 1\nR1 a 0 1k\n.tf v(a) V1\n.end\n", &r4), "analysis tf1 dcxf out=\"a\"\n");
    var r5: ir.Report = .init(a);
    _ = try tr(a, "ngspice", "hspice", src, &r5);
    try reported(&r5, .@"error", "tf.iout: this grammar has no HSPICE form for a current as the output of .TF");
}

test "outputs, initial conditions and measurements" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const src =
        \\t
        \\V1 in 0 1
        \\R1 in out 1k
        \\.ic v(out)=0.5 V(in)=1
        \\.save v(out) i(V1)
        \\.print tran v(out) v(in,out)
        \\.meas tran trise trig v(out) val=0.2 rise=1 targ v(out) val=0.8 rise=1
        \\.four 1k v(out)
        \\.end
    ;
    var r1: ir.Report = .init(a);
    const xy = try tr(a, "ngspice", "xyce", src, &r1);
    try has(xy, ".ic v(out)=0.5 v(in)=1\n");
    try has(xy, ".print tran v(out) v(in,out)\n");
    try has(xy, ".measure tran trise trig v(out)=0.2 rise=1 targ v(out)=0.8 rise=1\n");
    try has(xy, ".four 1k v(out)\n");
    try reported(&r1, .@"error", "statement 'save' cannot be written for xyce: Xyce records only what .PRINT lists");
    try testing.expectEqual(1, r1.count(.@"error"));
    // With an analysis to print for, the save is a .print of each.
    var r1b: ir.Report = .init(a);
    const xy2 = try tr(a, "ngspice", "xyce", "t\nV1 in 0 1\nR1 in out 1k\n.save v(out) i(V1)\n" ++
        ".tran 1n 10n\n.dc V1 0 1 0.1\n.end\n", &r1b);
    try has(xy2, ".print dc v(out) i(V1)\n.print tran v(out) i(V1)\n");
    try reported(&r1b, .info, "save: written as a print for each analysis the netlist runs (dc, tran)");

    var r2: ir.Report = .init(a);
    const sp = try tr(a, "ngspice", "spectre", src, &r2);
    try has(sp, "ic out=0.5 in=1\n");
    try has(sp, "save out V1:p\n");
    // A differential voltage is not something Spectre's save can name.
    try reported(&r2, .@"error", "print: no spectre form of this statement can say the signal v(in,out)");
    try reported(&r2, .@"error", "statement 'measure' cannot be written for spectre: Spectre's own language has no measure statement");
    // Without the differential probe, print becomes save, and says so.
    var r3: ir.Report = .init(a);
    try has(try tr(a, "ngspice", "spectre", "t\nR1 out 0 1\n.print tran v(out)\n.end\n", &r3), "save out\n");
    try reported(&r3, .warning, "print.signals: Spectre has no print statement; the signals are saved instead");
    try clean(&r3);
    // Spectre back to SPICE.
    var r4: ir.Report = .init(a);
    try has(try tr(a, "spectre", "hspice", "// t\nv1 (a 0) vsource dc=1\nsave a v1:p\nic a=1\n", &r4), ".probe v(a) i(v1)\n.ic v(a)=1\n");
    try clean(&r4);
}

test "more source and analysis forms" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var report: ir.Report = .init(a);
    const sp = try tr(a, "ngspice", "spectre",
        \\t
        \\.model jm njf vto=-2
        \\J1 d g 0 jm
        \\VDS d 0 1
        \\VGS g 0 1
        \\.dc VDS 0 5 0.1 VGS 1 3 0.5
        \\.end
    , &report);
    try has(sp, "model jm jfet type=n vto=-2\n");
    try has(sp, "J1 (d g 0) jm\n");
    // Spectre nests sweeps with a sweep statement around the inner dc.
    try has(sp, "sweep1 sweep dev=VGS start=1 stop=3 step=0.5 {\ndc1 dc dev=VDS start=0 stop=5 step=0.1\n}\n");

    var r2: ir.Report = .init(a);
    const va = try tr(a, "ngspice", "vacask", "t\nV1 d 0 1\nV2 g 0 1\n.dc V1 0 5 0.1 V2 1 3 0.5\n.end\n", &r2);
    try has(va,
        \\sweep outer1 instance="V2" from=1 to=3 mode="lin" points=4
        \\sweep sweep1 instance="V1" from=0 to=5 mode="lin" points=50
        \\analysis dc1 op
    );
    try has(try tr(a, "vacask", "hspice", va, &r2), ".dc V1 lin 51 0 5 V2 lin 5 1 3\n");
    try clean(&r2);
}

test "HSPICE .ac plus .noise is one noise analysis" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var report: ir.Report = .init(a);
    // Adjacent, with a comment between: one statement.
    const one = try readAs(a, "hspice", "t\n.ac dec 10 1k 1meg\n* noise\n.noise v(out) vin\n.end\n", &report);
    try testing.expectEqual(0, countKind(one, .ac));
    try testing.expectEqual(1, countKind(one, .noise));
    try testing.expectEqual(1, countKind(one, .comment));
    const ng = try tr(a, "hspice", "ngspice", "t\nVin in 0 ac 1\n.ac dec 10 1k 1meg\n.noise v(out,ref) vin\n.end\n", &report);
    try has(ng, ".noise v(out,ref) Vin dec 10 1k 1meg\n");
    try testing.expect(std.mem.indexOf(u8, ng, ".ac") == null);
    // Apart: the .ac stays an analysis of its own and lends its sweep.
    const two = try tr(a, "hspice", "ngspice", "t\nVin in 0 ac 1\n.ac dec 10 1k 1meg\n.print ac v(out)\n.noise v(out) vin\n.end\n", &report);
    try has(two, ".ac dec 10 1k 1meg\n");
    try has(two, ".noise v(out) Vin dec 10 1k 1meg\n");
    try clean(&report);
}

test "VACASK analyses: acsp, acstb, pss period, ic and nodeset on the analysis" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var r1: ir.Report = .init(a);
    const va = try tr(a, "spectre", "vacask",
        \\// t
        \\simulator lang=spectre
        \\V1 (in 0) vsource type=sine ampl=1 freq=1M
        \\pss1 pss fund=1M harms=10 tstab=1u
        \\stb1 stb start=1k stop=1G dec=10 probe=V1
    , &r1);
    try has(va, "analysis pss1 pss tper=1u tstab=1u maxharm=10\n");
    try has(va, "analysis stb1 acstb probe=\"V1\" from=1k to=1G mode=\"dec\" points=10\n");
    // The period goes back to a frequency.
    var r2: ir.Report = .init(a);
    try has(try tr(a, "vacask", "spectre", va, &r2), "pss1 pss fund=1M harms=10 tstab=1u\n");

    var r3: ir.Report = .init(a);
    const src = "t\nR1 out 0 1k\nC1 out 0 1u\n.ic v(out)=0.2\n.nodeset v(out)=0.1\n.op\n.ac lin 5 1k 5k\n.sp dec 10 1k 1meg\n.tran 1u 1m uic\n.end\n";
    const out = try tr(a, "ngspice", "vacask", src, &r3);
    try has(out, "analysis op1 op nodeset={\"out\",0.1}\n");
    // A linear sweep counts intervals in VACASK.
    try has(out, "analysis ac1 ac from=1k to=5k mode=\"lin\" points=4 nodeset={\"out\",0.1}\n");
    try has(out, "analysis sp1 acsp from=1k to=1M mode=\"dec\" points=10 nodeset={\"out\",0.1}\n");
    try has(out, "analysis tran1 tran step=1u stop=1m maxstep=1u icmode=\"uic\" ic={\"out\",0.2} nodeset={\"out\",0.1}\n");
    // Reading lifts them back out into statements of their own.
    var r4: ir.Report = .init(a);
    const ng = try tr(a, "vacask", "ngspice", out, &r4);
    try has(ng, ".ic v(out)=0.2\n");
    try has(ng, ".nodeset v(out)=0.1\n");
    try has(ng, ".ac lin 5 1k 5k\n");
    // With nothing to carry them, an ic says why it cannot be written.
    var r5: ir.Report = .init(a);
    _ = try tr(a, "ngspice", "vacask", "t\nR1 out 0 1k\n.ic v(out)=0.2\n.op\n.end\n", &r5);
    try reported(&r5, .@"error", "vacask says it as tran.ic, and this netlist has no tran");
    var r6: ir.Report = .init(a);
    _ = try tr(a, "ngspice", "vacask", "t\n.sens v(out)\nS1 a 0 b 0 sw\n.model sw sw\n.end\n", &r6);
    try reported(&r6, .@"error", "VACASK has no sensitivity analysis");
    try reported(&r6, .@"error", "VACASK has no switch device");
}

test "periodic small-signal, mismatch, transient noise, loop stability" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    // HSPICE SN and HB forms keep their engine through Spectre and back.
    const hs =
        \\t
        \\Vin in 0 ac 1 sin(0 1 1k)
        \\R1 in out 1k
        \\E1 b 0 0 fb 10
        \\Vprobe b fb 0
        \\.sn tone=1k nharms=8
        \\.snac lin 3 100 300
        \\.snnoise v(out) Vin dec 3 10 10k
        \\.snxf v(out,in) dec 3 10 10k
        \\.hb tones=1k nharms=5
        \\.hbac dec 4 10 10k
        \\.hbnoise v(out) Vin dec 3 10 10k
        \\.hbxf v(out) dec 3 10 10k
        \\.dcmatch v(out)
        \\.ac dec 10 1 1meg
        \\.lstb mode=single vsource=Vprobe
        \\.end
    ;
    var r1: ir.Report = .init(a);
    const sp = try tr(a, "hspice", "spectre", hs, &r1);
    try clean(&r1);
    try has(sp, "pac1 pac start=100 stop=300 lin=3\n");
    try has(sp, "pnoise1 (out 0) pnoise iprobe=Vin refsideband=0 start=10 stop=10k dec=3\n");
    try has(sp, "pxf1 (out in) pxf start=10 stop=10k dec=3\n");
    try has(sp, "pac2 hbac start=10 stop=10k dec=4\n");
    try has(sp, "pnoise2 (out 0) hbnoise iprobe=Vin refsideband=0 start=10 stop=10k dec=3\n");
    try has(sp, "pxf2 (out 0) hbxf start=10 stop=10k dec=3\n");
    try has(sp, "dcmatch1 (out 0) dcmatch\n");
    try has(sp, "stb1 stb start=1 stop=1M dec=10 probe=Vprobe\n");
    var r2: ir.Report = .init(a);
    const back = try tr(a, "spectre", "hspice", sp, &r2);
    try clean(&r2);
    try has(back, ".snac lin 3 100 300\n");
    try has(back, ".hbnoise v(out) Vin dec 3 10 10k\n");
    try has(back, ".snxf v(out,in) dec 3 10 10k\n");
    try has(back, ".ac dec 10 1 1meg\n.lstb mode=single vsource=Vprobe\n");

    // Spectre-only analyses read as statements, not as instances.
    var r3: ir.Report = .init(a);
    const only = try readAs(a, "spectre", "t\nxf1 (out 0) xf start=1 stop=1k dec=10\nenv1 envlp clockname=\"clk\" stop=5m\nqp1 qpss funds=[\"f1\" \"f2\"] maxharms=[2 2]\n", &r3);
    try testing.expectEqual(1, countKind(only, .xf));
    try testing.expectEqual(1, countKind(only, .envelope));
    try testing.expectEqual(1, countKind(only, .qpss));

    // VACASK: acxf, and pac on the period it is given.
    var r4: ir.Report = .init(a);
    const va = try tr(a, "spectre", "vacask", "t\nxf1 (out 0) xf start=1 stop=1k dec=10\n", &r4);
    try clean(&r4);
    try has(va, "analysis xf1 acxf out=\"out\" from=1 to=1k mode=\"dec\" points=10\n");
    var r5: ir.Report = .init(a);
    const vp = try tr(a, "vacask", "vacask", "t\ncontrol\nanalysis pac1 pac tper=1m from=10 to=10k mode=\"lin\" points=9\nendc\n", &r5);
    try clean(&r5);
    try has(vp, "analysis pac1 pac tper=1m from=10 to=10k mode=\"lin\" points=9\n");
    var r6: ir.Report = .init(a);
    _ = try tr(a, "spectre", "vacask", "t\npss1 pss fund=1k\npac1 pac start=10 stop=10k dec=4\n", &r6);
    try reported(&r6, .@"error", "pac: no vacask form of this statement can say a statement without 'fund'");

    // HSPICE transient noise: its own card there, an error naming why elsewhere.
    var r7: ir.Report = .init(a);
    const tn = try tr(a, "hspice", "hspice", "t\nR1 out 0 1k\n.tran 1u 1m\n.trannoise v(out) samples=2 seed=1\n", &r7);
    try has(tn, ".trannoise v(out) samples=2 seed=1\n");
    var r8: ir.Report = .init(a);
    _ = try tr(a, "hspice", "spectre", "t\nR1 out 0 1k\n.tran 1u 1m\n.trannoise v(out) samples=2\n", &r8);
    try reported(&r8, .@"error", "Spectre runs transient noise as parameters of the tran analysis");
}

test "output forms and measurements" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const src =
        \\t
        \\.print ac db(i(vm)) ph(i(vm))
        \\.print dc -i(vc) vids#branch
        \\.meas tran tb trig v(b) val=0.2 rise=1 targ v(b) val=0.4 rise=1
        \\.meas tran fw find v(o4) when v(c)=0.5 rise=1
        \\.meas tran vb find v(b) at=30n
        \\.meas tran av avg v(o5) from=0 to=50n
        \\.meas tran ii integ v(o5) from=0 to=50n
        \\.meas tran q1 param='tb*2'
        \\.meas tran z1 max v(b) from=1n rise=last
        \\.end
    ;
    var r1: ir.Report = .init(a);
    const same = try tr(a, "ngspice", "ngspice", src, &r1);
    try clean(&r1);
    try has(same, ".print ac db(i(vm)) ph(i(vm))\n");
    try has(same, ".print dc -i(vc) i(vids)\n");
    try has(same, ".meas tran fw find v(o4) when v(c)=0.5 rise=1\n");
    var r2: ir.Report = .init(a);
    const x = try tr(a, "ngspice", "xyce", src, &r2);
    try has(x, ".print ac idb(vm) ip(vm)\n");
    try has(x, ".print dc {-i(vc)} i(vids)\n");
    try has(x, ".measure tran tb trig v(b)=0.2 rise=1 targ v(b)=0.4 rise=1\n");
    try has(x, ".measure tran q1 param={tb*2}\n");
    try reported(&r2, .@"error", "measure.spec: carried as text");
    var r3: ir.Report = .init(a);
    const hs = try tr(a, "ngspice", "hspice", src, &r3);
    try has(hs, ".print dc par('-i(vc)') i(vids)\n");
    try has(hs, ".meas tran q1 param='tb*2'\n");
    // A terminal current in Spectre is a device and a terminal.
    var r4: ir.Report = .init(a);
    try has(try tr(a, "xyce", "ngspice", "t\n.print dc id(m1)\n.end\n", &r4), ".print dc @m1[id]\n");
    var r5: ir.Report = .init(a);
    try has(try tr(a, "spectre", "ngspice", "// t\nsimulator lang=spectre\nsave m1:d\n", &r5), ".save @m1[id]\n");
}

test "a device's parameter is the signal p(dev,param); a target with no spelling for it says so" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const src = "t\nM1 d g 0 0 nch\n.model nch nmos level=8\n.save @M1[gm] @m1[id] v(d)\n.end\n";
    var r0: ir.Report = .init(a);
    const nl = try readAs(a, "ngspice", src, &r0);
    try clean(&r0);
    var found = false;
    for (nl.stmts) |st| if (st.kind == .save) {
        const sigs = st.get("signals").list;
        try testing.expectEqualStrings("p(M1,gm)", sigs[0].atom);
        // A device named as the netlist declares it.
        try testing.expectEqualStrings("ix(M1,d)", sigs[1].atom);
        found = true;
    };
    try testing.expect(found);
    var r1: ir.Report = .init(a);
    try has(try tr(a, "ngspice", "ngspice", src, &r1), ".save @M1[gm] @M1[id] v(d)\n");
    try clean(&r1);
    var r2: ir.Report = .init(a);
    _ = try tr(a, "ngspice", "ltspice", src, &r2);
    try reported(&r2, .@"error", "can say the signal p(M1,gm)");
}

test "VACASK tran: SPICE's step cap is written as maxstep" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var report: ir.Report = .init(a);
    // SPICE never steps past TSTEP; VACASK only limits the step to stop/50.
    const va = try tr(a, "ngspice", "vacask", "t\nV1 in 0 1\nR1 in 0 1k\n.tran 1u 1m\n.end\n", &report);
    try has(va, "analysis tran1 tran step=1u stop=1m maxstep=1u\n");
    try reported(&report, .warning, "tran: vacask needs 'maxstep' to behave as ngspice does without it; wrote 1u");
    // A given maxstep is kept, and a VACASK deck is left as it was.
    try has(try tr(a, "ngspice", "vacask", "t\nV1 in 0 1\nR1 in 0 1k\n.tran 1u 1m 0 5u\n.end\n", &report), "maxstep=5u\n");
    var r2: ir.Report = .init(a);
    const same = try tr(a, "vacask", "vacask", "t\nmodel v vsource\nv1 (a 0) v dc=1\ncontrol\nanalysis tran1 tran step=1u stop=1m\nendc\n", &r2);
    try has(same, "analysis tran1 tran step=1u stop=1m\n");
    try clean(&r2);
    // A step at or above the stop time is a ceiling that limits nothing:
    // one given is not written, so none is made up.
    var r3: ir.Report = .init(a);
    try has(try tr(a, "ngspice", "vacask", "t\nV1 in 0 1\nR1 in 0 1k\n.tran 101 20n\n.end\n", &r3), "analysis tran1 tran step=101 stop=20n\n");
    try has(try tr(a, "ngspice", "vacask", "t\nV1 in 0 1\nR1 in 0 1k\n.tran 20n 20n\n.end\n", &r3), "analysis tran1 tran step=20n stop=20n\n");
    try testing.expectEqual(0, r3.items.items.len);
    var r4: ir.Report = .init(a);
    try has(try tr(a, "ngspice", "vacask", "t\nV1 in 0 1\nR1 in 0 1k\n.tran 101 20n 0 101\n.end\n", &r4), "analysis tran1 tran step=101 stop=20n start=0\n");
    try reported(&r4, .info, "tran.maxstep at or above the stop time limits nothing and is not written");
    try testing.expectEqual(0, r4.countCode(.synthesized));
}

test "VACASK nodeset: a caveat, since it holds for one Newton iteration only" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var report: ir.Report = .init(a);
    const va = try tr(a, "ngspice", "vacask", "t\nV1 q 0 1\nR1 q 0 1k\n.nodeset v(q)=5\n.op\n.end\n", &report);
    try has(va, "analysis op1 op nodeset={\"q\",5}\n");
    try reported(&report, .warning, "op.nodeset: VACASK pulls toward a nodeset only during its first Newton iteration");
}

test ".dcvolt in both spellings is the initial condition" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var r: ir.Report = .init(a);
    const out = try tr(a, "hspice", "ngspice", "t\nc1 a 0 1n\nc2 b 0 1n\n.dcvolt v(a)=1\n.dcvolt b 2\n.tran 10n 5u uic\n.end\n", &r);
    try has(out, ".ic v(a)=1\n");
    try has(out, ".ic v(b)=2\n");
    try clean(&r);
}

test "HSPICE .pz output and source as ngspice node pairs" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const src = "t\nvin in 0 dc 0 ac 1\nr1 in out 1k\nc1 out 0 1n\n.pz v(out) vin\n.end\n";
    {
        var r: ir.Report = .init(a);
        try has(try tr(a, "hspice", "ngspice", src, &r), ".pz in 0 out 0 vol pz\n");
        try clean(&r);
    }
    var r2: ir.Report = .init(a);
    try has(try tr(a, "hspice", "ngspice", "t\nib 0 in 1m\nr1 in 0 1k\n.pz v(in,0) ib\n.end\n", &r2), ".pz 0 in in 0 cur pz\n");
    // HSPICE to HSPICE and Spectre keep the source.
    var r3: ir.Report = .init(a);
    try has(try tr(a, "hspice", "spectre", src, &r3), "iprobe=vin");
    var r4: ir.Report = .init(a);
    _ = try tr(a, "hspice", "ngspice", "t\nr1 in out 1k\n.pz v(out) vx\n.end\n", &r4);
    try reported(&r4, .@"error", "no voltage or current source 'vx'");
}

test "a multi-segment .tran runs to its last stop at its smallest step" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var r: ir.Report = .init(a);
    const out = try tr(a, "hspice", "ngspice", "t\nr1 a 0 1k\n.tran 0.1n 10n 1n 40n\n.end\n", &r);
    try has(out, ".tran 0.1n 40n\n");
    try reported(&r, .warning, "multi-segment .tran is one run to its last stop");
    try clean(&r);
    var r2: ir.Report = .init(a);
    _ = try tr(a, "hspice", "ngspice", "t\n.tran 1n 10n 1n 5n 2n\n.end\n", &r2);
    try testing.expect(r2.count(.@"error") > 0);
    // Numbers that do not rise are SPICE's start time and step ceiling;
    // HSPICE takes the ceiling as nothing (y1), so it is not carried.
    var r3: ir.Report = .init(a);
    try has(try tr(a, "hspice", "ngspice", "t\n.tran 10n 1m 0 10n uic\n.end\n", &r3), ".tran 10n 1m 0 uic\n");
    try clean(&r3);
    try reported(&r3, .info, "tran: HSPICE takes a fourth .TRAN number that is no second segment as nothing (its step cap is .OPTION DELMAX), so it is left out");
    var r6: ir.Report = .init(a);
    try has(try tr(a, "hspice", "ngspice", "t\n.tran 1n 100n 90n\n.end\n", &r6), ".tran 1n 100n 90n\n");
    var r4: ir.Report = .init(a);
    try has(try tr(a, "hspice", "ngspice", "t\n.tran 1n 10n 2n 40n uic\n.end\n", &r4), ".tran 1n 40n uic\n");
    // A ceiling above the stop is no segment either way.
    var r7: ir.Report = .init(a);
    try has(try tr(a, "ngspice", "hspice", "t\n.tran 0.1n 10n 1n 40n\n.end\n", &r7), ".tran 0.1n 10n start=1n\n");
    // A `%` glued to a number is its suffix, not a modulo.
    var r5: ir.Report = .init(a);
    _ = try tr(a, "ngspice", "hspice", "t\nr1 a 0 r={2k%3}\n.end\n", &r5);
    try testing.expect(!r5.contains(.@"error", "operator 'mod'"));
}

test "a .measure that names no analysis measures the last one" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var r: ir.Report = .init(a);
    const out = try tr(a, "hspice", "xyce", "t\nr1 a 0 1k\n.tran 10n 5u\n.measure t50 when v(out)=0.5\n.measure tran slope derivative v(out) at=1u\n.end\n", &r);
    try has(out, ".measure tran t50 when v(out)=0.5\n");
    try has(out, ".measure tran slope deriv v(out) at=1u\n");
    try clean(&r);
    // ngspice 45 measures no derivative.
    var r2: ir.Report = .init(a);
    _ = try tr(a, "hspice", "ngspice", "t\n.tran 10n 5u\n.measure tran slope deriv v(out) at=1u\n.end\n", &r2);
    try testing.expect(r2.count(.@"error") > 0);
}

test "ngspice .noise takes the summary interval" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var r: ir.Report = .init(a);
    const out = try tr(a, "hspice", "ngspice", "t\nvin in 0 ac 1\nr1 in out 1k\n.ac dec 10 1 1meg\n.noise v(out) vin 1\n.end\n", &r);
    try has(out, ".noise v(out) vin dec 10 1 1meg 1\n");
    try clean(&r);
}

test "ngspice .pz node pairs as HSPICE and Spectre output and source" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const src = "t\nvin in 0 dc 0 ac 1\nr1 in out 1k\nc1 out 0 1n\n.pz in 0 out 0 vol pz\n.end\n";
    var r: ir.Report = .init(a);
    const hs = try tr(a, "ngspice", "hspice", src, &r);
    try has(hs, ".pz v(out) vin\n");
    try clean(&r);
    // Round trip: the same .pz.
    var r1: ir.Report = .init(a);
    try has(try tr(a, "hspice", "ngspice", hs, &r1), ".pz in 0 out 0 vol pz\n");
    try clean(&r1);
    var r2: ir.Report = .init(a);
    const sx = try tr(a, "ngspice", "spectre", src, &r2);
    try has(sx, "pz1 (out 0) pz iprobe=vin\n");
    try clean(&r2);
    var r3: ir.Report = .init(a);
    try has(try tr(a, "spectre", "ngspice", sx, &r3), ".pz in 0 out 0 vol pz\n");
    // Read back by HSPICE the output is a signal, not the node pair: said.
    var r3h: ir.Report = .init(a);
    try has(try tr(a, "spectre", "hspice", sx, &r3h), ".pz v(out) vin\n");
    try reported(&r3h, .info, "pz: the output nodes out 0 are the signal v(out), as hspice names it");

    // A current input is the current source across the pair, either way round.
    var r4: ir.Report = .init(a);
    try has(try tr(a, "ngspice", "hspice", "t\niin 0 in ac 1\nr1 in 0 1k\n.pz in 0 in 0 cur pol\n.end\n", &r4), ".pz v(in) iin\n");
    try reported(&r4, .info, "the reverse of the input pair; the transfer function changes sign, its poles and zeros do not");
    try reported(&r4, .warning, "pz: hspice finds both poles and zeros; only the poles were asked for");

    // A differential output: Spectre takes both nodes, HSPICE only the first.
    const diff = "t\nvin in 0 ac 1\nr1 in a 1k\nr2 a b 1k\nc1 b 0 1n\n.pz in 0 a b vol pz\n.end\n";
    var r5: ir.Report = .init(a);
    try has(try tr(a, "ngspice", "spectre", diff, &r5), "pz1 (a b) pz iprobe=vin\n");
    try clean(&r5);
    var r6: ir.Report = .init(a);
    _ = try tr(a, "ngspice", "hspice", diff, &r6);
    try reported(&r6, .@"error", "hspice takes the poles and zeros of v(a) alone for v(a,b)");
    var r7: ir.Report = .init(a);
    try has(try tr(a, "hspice", "ngspice", "t\nvin in 0 ac 1\nr1 in a 1k\nr2 a b 1k\n.pz v(a,b) vin\n.end\n", &r7), ".pz in 0 a b vol pz\n");
    try reported(&r7, .warning, "hspice took the poles and zeros of v(a) alone for v(a,b)");

    // No source across the pair, or two: no source is made up.
    var r8: ir.Report = .init(a);
    _ = try tr(a, "ngspice", "hspice", "t\nvin x 0 ac 1\nr1 x in 1k\nr2 in 0 1k\n.pz in 0 in 0 vol pz\n.end\n", &r8);
    try reported(&r8, .@"error", "no voltage sources connect nodes in and 0");
    var r9: ir.Report = .init(a);
    _ = try tr(a, "ngspice", "spectre", "t\ni1 in 0 1m\ni2 0 in 1m\nr1 in 0 1k\n.pz in 0 in 0 cur pz\n.end\n", &r9);
    try reported(&r9, .@"error", "several current sources connect nodes in and 0");
}

test "more analyses than LTspice loads in one deck are an error on each that names them" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const ckt = "t\nV1 a 0 1\nR1 a 0 1k\n";
    const why = "LTspice refuses a deck with more than one analysis (\"More than one analysis specified.\"), unless there are two and one is .op, which it then does not run on its own";
    // Both are written: none is dropped or picked.
    var r1: ir.Report = .init(a);
    try has(try tr(a, "ngspice", "ltspice", ckt ++ ".dc V1 0 1 0.5\n.ac dec 2 1 1k\n.end\n", &r1), ".dc V1 0 1 0.5\n.ac dec 2 1 1k\n");
    try reported(&r1, .@"error", "dc: one of 2 analyses in this netlist (dc, ac); " ++ why);
    try reported(&r1, .@"error", "ac: one of 2 analyses in this netlist (dc, ac); " ++ why);
    try testing.expectEqual(2, r1.count(.@"error"));
    try testing.expectEqual(4, r1.items.items[0].line);
    try testing.expectEqual(5, r1.items.items[1].line);
    // A second .op is one too many beside another analysis.
    var r2: ir.Report = .init(a);
    _ = try tr(a, "ngspice", "ltspice", ckt ++ ".op\n.tran 1u 1m\n.op\n.end\n", &r2);
    try reported(&r2, .@"error", "tran: one of 3 analyses in this netlist (op, tran, op); " ++ why);
    try testing.expectEqual(3, r2.count(.@"error"));
    // One .op beside one other loads, and only the other runs.
    var r3: ir.Report = .init(a);
    try has(try tr(a, "ngspice", "ltspice", ckt ++ ".tran 1u 1m\n.op\n.end\n", &r3), ".tran 1u 1m\n.op\n");
    try clean(&r3);
    try reported(&r3, .warning, "op beside tran; " ++ why);
    // A Fourier line and a measure do not count, and neither does a sweep.
    var r4: ir.Report = .init(a);
    _ = try tr(a, "ngspice", "ltspice", ckt ++ ".tran 1u 1m\n.four 1k v(a)\n.meas tran m1 max v(a)\n.end\n", &r4);
    try testing.expectEqual(0, r4.count(.@"error") + r4.countCode(.caveat));
    // Two .op are one analysis said twice; a deck of LTspice's own is not judged.
    var r5: ir.Report = .init(a);
    _ = try tr(a, "ngspice", "ltspice", ckt ++ ".op\n.op\n.end\n", &r5);
    try testing.expectEqual(0, r5.count(.@"error") + r5.countCode(.caveat));
    var r6: ir.Report = .init(a);
    _ = try tr(a, "ltspice", "ltspice", ckt ++ ".dc V1 0 1 0.5\n.ac dec 2 1 1k\n.end\n", &r6);
    try testing.expectEqual(0, r6.items.items.len);
    // Where every analysis runs, nothing is said.
    var r7: ir.Report = .init(a);
    _ = try tr(a, "ltspice", "ngspice", ckt ++ ".op\n.tran 1u 1m\n.end\n", &r7);
    try clean(&r7);
    try testing.expect(!r7.contains(.warning, "beside"));
}

test "an HSPICE .ac POI list of frequencies is the ac's values" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const src = "t\nv1 in 0 dc 0 ac 1\nr1 in out 1k\nc1 out 0 1p\n.ac poi 3 10 159.1549431 1k\n.end\n";
    var r: ir.Report = .init(a);
    try has(try tr(a, "hspice", "spectre", src, &r), "ac1 ac values=[10 159.1549431 1k]\n");
    try clean(&r);
    var r1: ir.Report = .init(a);
    try has(try sameBack(a, "hspice", "hspice", src, &r1), ".ac poi 3 10 159.1549431 1k\n");
    // A list before an .LSTB, which has no list: the .ac stays an analysis.
    var r2: ir.Report = .init(a);
    const nl = try readAs(a, "hspice", "t\nv1 in 0 dc 0 ac 1\nr1 in 0 1k\n.ac poi 2 1k 2k\n.lstb mode=single vsource=v1\n.end\n", &r2);
    try testing.expectEqual(1, countKind(nl, .ac));
    try testing.expectEqual(1, countKind(nl, .stb));
}

test "HSPICE .lin parameters, .hblin POI and a positional .hb" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const src = "t\nv1 in 0 dc 0 ac 1 sin 0 1 1meg\nr1 in 0 1k\n.ac dec 10 1 1g\n.lin gdcalc=1 noisecalc=1\n.hb 1meg 4\n.hblin poi 2 1meg 2meg\n.end\n";
    var r: ir.Report = .init(a);
    const nl = try readAs(a, "hspice", src, &r);
    try clean(&r);
    try testing.expectEqual(1, countKind(nl, .sp));
    try testing.expectEqual(1, countKind(nl, .hb));
    try testing.expectEqual(1, countKind(nl, .psp));
    var r1: ir.Report = .init(a);
    const hs = try sameBack(a, "hspice", "hspice", src, &r1);
    try has(hs, ".ac dec 10 1 1g\n.lin gdcalc=1 noisecalc=1\n");
    try has(hs, ".hb tones=1meg nharms=4\n");
    try has(hs, ".hblin poi 2 1meg 2meg\n");
    var r2: ir.Report = .init(a);
    const sc = try tr(a, "hspice", "spectre", src, &r2);
    try has(sc, "hb1 hb fundfreqs=[1M] maxharms=[4]\n");
    try has(sc, "hbsp values=[1M 2M]");
    try reported(&r2, .@"error", "sp: 'gdcalc=1' has no spelling in spectre");
    // Another dialect's S-parameter options have no place on .LIN.
    var r3: ir.Report = .init(a);
    _ = try tr(a, "spectre", "hspice", "simulator lang=spectre\nsp1 sp start=1 stop=1G dec=10 ports=[p1 p2]\n", &r3);
    try reported(&r3, .@"error", "whose sp takes no such parameter");
}

test "HSPICE .sn by period and time resolution, and an .snnoise band" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const src = "t\nv1 in 0 sin 0 1 100meg\nr1 in out 1k\nc1 out 0 1p\n.sn tres=1n period=10n trinit=5n\n" ++
        ".snnoise v(out) v1 dec 10 1k 1meg 0 1\n.snnoise v(out) v1 dec 10 1k 1meg 1, -1\n.end\n";
    var r: ir.Report = .init(a);
    const hs = try tr(a, "hspice", "hspice", src, &r);
    // NHARMS = round(PERIOD/TRES), TONE = 1/PERIOD.
    try has(hs, ".sn tone=100000000 nharms=10 trinit=5n\n");
    // `0 1` is the output band itself: as without it.
    try has(hs, ".snnoise v(out) v1 dec 10 1k 1meg\n.snnoise v(out) v1 dec 10 1k 1meg 1 -1\n");
    try clean(&r);
    var r1: ir.Report = .init(a);
    const sc = try tr(a, "hspice", "spectre", src, &r1);
    try has(sc, "pss1 pss fund=100000000 harms=10 tstab=5n\n");
    try reported(&r1, .@"error", "pnoise.band = 1 -1 has no spelling in spectre");
    try testing.expectEqual(1, r1.count(.@"error"));
    var r2: ir.Report = .init(a);
    try has(try tr(a, "hspice", "vacask", src, &r2), "analysis pss1 pss tper=1e-8 tstab=5n maxharm=10\n");
}

test "an oscillator's node stands in .hb and .pss, and is a loss where only a driven form is known" {
    // Run in circuit-spice: `.hb v(a) 5meg 5` finds the frequency of a tank.
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const src = "t\nx1 b osc\n.subckt osc a\nr1 a 0 1k\n.ends\n.hb v(x1.a) 1g 16\n.pss v(b) 1g 256\n.hb 1meg 8\n.end\n";
    var r: ir.Report = .init(a);
    const nl = try readAs(a, "espice", src, &r);
    try clean(&r);
    var nodes: [3][]const u8 = undefined;
    var n: usize = 0;
    for (nl.stmts) |st| if (st.kind == .hb or st.kind == .pss) {
        nodes[n] = if (st.get("oscnode") == .atom) st.get("oscnode").atom else "";
        n += 1;
    };
    try testing.expectEqualStrings("x1.a", nodes[0]);
    try testing.expectEqualStrings("b", nodes[1]);
    // Without one the circuit is driven, as before.
    try testing.expectEqualStrings("", nodes[2]);
    var r1: ir.Report = .init(a);
    const es = try sameBack(a, "espice", "espice", src, &r1);
    try has(es, ".hb v(x1.a) 1g 16\n.pss v(b) 1g 256\n.hb 1meg 8\n");
    for ([_][]const u8{ "spectre", "hspice", "vacask" }) |to| {
        var r2: ir.Report = .init(a);
        _ = try tr(a, "espice", to, src, &r2);
        try reported(&r2, .@"error", "hb.oscnode = x1.a has no spelling in");
        try reported(&r2, .@"error", "pss.oscnode = b has no spelling in");
        try testing.expectEqual(2, r2.count(.@"error"));
    }
}

test "how many harmonics a .four gives is a number of ESpice's, and a loss elsewhere" {
    // Run: ngspice 44.2 and 47 print an error for the number and give ten rows
    // all the same; Xyce 7.10 refuses it.
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const src = "t\nv1 b 0 sin(0 1 1k)\nr1 b 0 1k\n.tran 1u 5m\n.four 1k v(b) i(v1) 16\n.end\n";
    var r: ir.Report = .init(a);
    try has(try sameBack(a, "espice", "espice", src, &r), ".four 1k v(b) i(v1) 16\n");
    try clean(&r);
    for ([_][]const u8{ "ngspice", "xyce", "hspice", "ltspice" }) |to| {
        var r1: ir.Report = .init(a);
        try has(try tr(a, "espice", to, src, &r1), ".four 1k v(b) i(v1)\n");
        try reported(&r1, .@"error", "four.harms = 16 has no spelling in");
        try testing.expectEqual(1, r1.count(.@"error"));
    }
    // Without one, nothing is said: each gives its own number.
    var r2: ir.Report = .init(a);
    try has(try tr(a, "ngspice", "espice", "t\nv1 b 0 1\n.tran 1u 5m\n.four 1k v(b)\n.end\n", &r2), ".four 1k v(b)\n");
    try testing.expectEqual(0, r2.count(.@"error"));
}

test ".fft is a statement of HSPICE and Xyce, its windows and keys checked" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const src = "* fft\nv1 a 0 sin(0 1 1meg)\nr1 a 0 1k\n.tran 10n 8u\n.fft v(a)\n" ++
        ".fft v(a) start=0 stop=8u np=256 format=unorm window=hann alfa=3 freq=1meg fmin=1meg fmax=5meg\n.end\n";
    var r: ir.Report = .init(a);
    const xy = try tr(a, "hspice", "xyce", src, &r);
    try has(xy, ".fft v(a)\n.fft v(a) start=0 stop=8u np=256 window=hann alfa=3 format=unorm freq=1meg fmin=1meg fmax=5meg\n");
    try clean(&r);
    var r1: ir.Report = .init(a);
    _ = try sameBack(a, "xyce", "hspice", xy, &r1);
    // Xyce has no Kaiser window; ngspice no .FFT statement.
    var r2: ir.Report = .init(a);
    _ = try tr(a, "hspice", "xyce", "t\nv1 a 0 1\n.tran 1n 1u\n.fft v(a) window=kaiser\n.end\n", &r2);
    try reported(&r2, .@"error", "fft.window = kaiser has no spelling in xyce");
    var r3: ir.Report = .init(a);
    _ = try tr(a, "hspice", "ngspice", src, &r3);
    try reported(&r3, .@"error", "statement 'fft' cannot be written for ngspice: ngspice's spectrum is the fft command of its control language");
    // A key HSPICE does not take: it drops the statement.
    var r4: ir.Report = .init(a);
    _ = try readAs(a, "hspice", "t\n.fft v(a) zzfoo=1\n.end\n", &r4);
    try reported(&r4, .@"error", "fft: 'zzfoo' is not a key hspice takes there");
    // Xyce's own spellings of a window.
    var r5: ir.Report = .init(a);
    try has(try tr(a, "xyce", "hspice", "t\nv1 a 0 1\n.tran 1n 1u\n.fft v(a) window=hanning\n.end\n", &r5), ".fft v(a) window=hann\n");
}

test "noise between two nodes into Xyce is a loss that says why; one node is not" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var r: ir.Report = .init(a);
    const out = try tr(a, "ngspice", "xyce", "t\nV1 in 0 dc 0 ac 1\nR1 in a 1k\nR2 a b 1k\nR3 b 0 1k\n.noise v(a,b) V1 dec 1 1k 10k\n.end\n", &r);
    try has(out, ".noise v(a) V1 dec 1 1k 10k\n");
    try reported(&r, .@"error", "noise.ref = b has no spelling in xyce: Xyce 7.10 takes one output node");
    var r1: ir.Report = .init(a);
    _ = try tr(a, "ngspice", "xyce", "t\nV1 in 0 dc 0 ac 1\nR1 in a 1k\nR2 a 0 1k\n.noise v(a) V1 dec 1 1k 10k\n.end\n", &r1);
    try testing.expectEqual(0, r1.countCode(.loss));
}

test "an ngspice .control block is a script of statements" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const src = "* control\n.param freq=1k\n.csparam freq = {freq}\nv1 a 0 dc 1\nr1 a 0 1k\n.control\nop\ndc v1 0 1 0.1\n" ++
        "print v(a)\nlet vth = v(a)*2\nmeas dc vmax max v(a)\nrun\nquit\n.endc\n.end\n";
    var r: ir.Report = .init(a);
    const nl = try readAs(a, "ngspice", src, &r);
    try clean(&r);
    try testing.expectEqual(0, countKind(nl, .@"opaque"));
    try testing.expectEqual(1, countKind(nl, .script));
    try testing.expectEqual(1, countKind(nl, .csparam));
    const j = try jsonOf(a, &nl);
    try has(j, "{\"kind\":\"op\",\"line\":7}");
    try has(j, "{\"kind\":\"simctl\",\"line\":10,\"cmd\":\"let\",\"args\":\"vth = v(a)*2\"}");
    var r1: ir.Report = .init(a);
    try has(try sameBack(a, "ngspice", "ngspice", src, &r1), ".control\nop\ndc v1 0 1 0.1\nprint v(a)\nlet vth = v(a)*2\nmeas dc vmax max v(a)\nrun\nquit\n.endc\n");
    try testing.expectEqual(0, r1.countCode(.oneway));
    // Into Xyce: the analyses and the measure are the deck's; run and quit
    // have nothing to say; print and let are ngspice's.
    var r2: ir.Report = .init(a);
    const xy = try tr(a, "ngspice", "xyce", src, &r2);
    try has(xy, ".op\n.dc v1 0 1 0.1\n");
    try has(xy, ".measure dc vmax max v(a)\n");
    try reported(&r2, .@"error", "simctl: 'let vth = v(a)*2' is a command of ngspice's control language");
    try reported(&r2, .info, "simctl: 'run' is not written");
    try reported(&r2, .@"error", "statement 'csparam' cannot be written for xyce");
    // What SPRack writes for an .alter reads back as a script, not as text.
    var r3: ir.Report = .init(a);
    const ng = try tr(a, "hspice", "ngspice", "t\n.param r=1k\nR1 a 0 r\nV1 a 0 1\n.op\n.alter\n.param r=2k\n.end\n", &r3);
    var r4: ir.Report = .init(a);
    try testing.expectEqual(0, countKind(try readAs(a, "ngspice", ng, &r4), .@"opaque"));
}

test "a statement the target refuses beside another kind is an error and not written (apart)" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var r: ir.Report = .init(a);
    const x = try tr(a, "ngspice", "xyce", "t\nR1 a 0 1k\n.nodeset v(a)=1\n.ic v(a)=0.2\n.tran 1n 10n\n.end\n", &r);
    try has(x, ".ic v(a)=0.2\n");
    try testing.expect(std.mem.indexOf(u8, x, ".nodeset") == null);
    try reported(&r, .@"error", "nodeset beside ic: Xyce 7.10 stops on a netlist with both");
    // Alone, a nodeset is written.
    var r2: ir.Report = .init(a);
    try has(try tr(a, "ngspice", "xyce", "t\nR1 a 0 1k\n.nodeset v(a)=1\n.op\n.end\n", &r2), ".nodeset v(a)=1\n");
}

test "names: a Spectre save escapes each segment of a signal's path, as the instance line does" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const ng = "t\nXB[0] d[0] q[0] inv\nV1 d[0] 0 1\n.subckt inv a y\nR1 a y 1k\n.ends\n" ++
        ".save v(d[0]) v(XB[0].y) i(V1)\n.op\n.end\n";
    var r: ir.Report = .init(a);
    const sp = try tr(a, "ngspice", "spectre", ng, &r);
    try has(sp, "XB\\[0\\] (d\\[0\\] q\\[0\\]) inv\n");
    try has(sp, "save d\\[0\\] XB\\[0\\].y V1:p\n");
}

test "a sweep by its step, and by its number of points, are one sweep" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    // 0.7 / 0.1 is a hair under 7: a simulator that counts steps with no tolerance loses the last point.
    inline for (.{
        .{ "0 0.7 0.1", "from=0 to=0.7 mode=\"lin\" points=7" },
        .{ "0 1.8 0.01", "from=0 to=1.8 mode=\"lin\" points=180" },
        .{ "1 -1 -0.5", "from=1 to=-1 mode=\"lin\" points=4" },
        .{ "0 1 0.3", "from=0 to=1 step=0.3" },
        .{ "0 {vm} 0.1", "from=0 to=vm step=0.1" },
    }) |x| {
        var r: ir.Report = .init(a);
        const deck = "t\n.param vm=1\nV1 a 0 1\nR1 a 0 1k\n.dc V1 " ++ x[0] ++ "\n.end\n";
        const va = try tr(a, "ngspice", "vacask", deck, &r);
        try has(va, x[1]);
        try has(try tr(a, "vacask", "ngspice", va, &r), ".dc V1 " ++ x[0] ++ "\n");
    }
}

test "a device named by a digit gets its letter where names are identifiers" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const net = "{\"stmts\":[{\"kind\":\"resistor\",\"name\":\"1\",\"pos\":\"a\",\"neg\":\"0\",\"r\":\"1e3\"}]}";
    var r: ir.Report = .init(a);
    try has(try helpers.fromJson(a, "spectre", net, &r), "r1 (a 0) resistor r=1k\n");
    try has(try helpers.fromJson(a, "vacask", net, &r), "r1 (a 0) resistor r=1k\n");
    try has(try helpers.fromJson(a, "ngspice", net, &r), "r1 a 0 1k\n");
}
