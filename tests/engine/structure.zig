const std = @import("std");
const sprack = @import("sprack");
const testing = std.testing;
const ir = sprack.ir;
const Arena = std.heap.ArenaAllocator;
const helpers = @import("helpers.zig");
const readAs = helpers.readAs;
const has = helpers.has;
const reported = helpers.reported;
const clean = helpers.clean;
const tr = helpers.tr;
const excuses = helpers.excuses;
const jsonOf = helpers.jsonOf;
const loadedGrammar = helpers.loadedGrammar;
const tinyGrammar = helpers.tinyGrammar;
const countKind = helpers.countKind;
const anyMsgHasAll = helpers.anyMsgHasAll;
const split_lib = helpers.split_lib;

test "comments, blank lines and trailing comments are carried over" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var report: ir.Report = .init(a);
    const sp = try tr(a, "ngspice", "spectre",
        \\Bias network
        \\* --- supplies ---
        \\V1 vdd 0 1.8 $ core supply
        \\
        \\
        \\* divider
        \\R1 vdd mid 10k ; top
        \\R2 mid 0
        \\* (ten kilohm, see spec)
        \\+ 10k
        \\.end
    , &report);
    try has(sp,
        \\// Bias network
        \\simulator lang=spectre insensitive=yes
        \\global 0
        \\// --- supplies ---
        \\V1 (vdd 0) vsource dc=1.8 // core supply
        \\
        \\// divider
        \\R1 (vdd mid) resistor r=10k // top
        \\R2 (mid 0) resistor r=10k
        \\// (ten kilohm, see spec)
        \\
    );
    try testing.expectEqual(0, report.items.items.len);

    // VACASK block comments come out as comment lines.
    var r2: ir.Report = .init(a);
    const ng = try tr(a, "vacask", "ngspice", "t\nmodel r sp_resistor\n/* two\n   lines */\nr1 (a 0) r r=1k // load\n", &r2);
    try has(ng, "* two\n* lines\nr1 a 0 1k r $ load\n");
}

test "libraries and includes" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var report: ir.Report = .init(a);
    const sp = try tr(a, "hspice", "spectre",
        \\t
        \\.lib '/pdk/Models/corners.lib' TT
        \\.include "Cells/inv.sp"
        \\.lib ff
        \\.param vth=0.3
        \\.endl ff
        \\.end
    , &report);
    try has(sp, "include \"/pdk/Models/corners.lib\" section=TT\n");
    try has(sp, "include \"Cells/inv.sp\"\n");
    try has(sp, "section ff\nparameters vth=0.3\nendsection ff\n");
    const ng = try tr(a, "spectre", "ngspice", sp, &report);
    try has(ng, ".lib \"/pdk/Models/corners.lib\" TT\n");
    try clean(&report);
}

test "a device's own parameter is read through the dialect's path: hier, hierl and a one-letter terminal" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var r: ir.Report = .init(a);
    // ngspice joins with `.` and puts the leaf's letter first (`m.x1.m1`, hierl): it is dropped where it is the
    // leaf's own, kept where it is not; a terminal is one letter (`d`), a longer name a parameter.
    const ng = try readAs(a, "ngspice", "t\n.save @m.x1.m1[gm] @m1[ids] @q.x1.m1[gm] @m.x1.x2.m3[id] @m1[d]\n.end\n", &r);
    try has(try jsonOf(a, &ng), "\"signals\":[\"p(x1.m1,gm)\",\"p(m1,ids)\",\"p(q.x1.m1,gm)\",\"ix(x1.x2.m3,d)\",\"p(m1,d)\"]");
    // Xyce joins with `:` (hier), and keeps case; Spectre's `device:terminal` is one letter, `x1.m1:ds` a parameter.
    const xy = try readAs(a, "xyce", "t\n.print dc N(X1:M1:GM) ID(X1:M1) ID(X1:M1:D)\n.end\n", &r);
    try has(try jsonOf(a, &xy), "\"signals\":[\"p(X1.M1,gm)\",\"ix(X1.M1,d)\",\"ix(X1.M1.D,d)\"]");
    const sp = try readAs(a, "spectre", "// t\nsimulator lang=spectre\nsave x1.m1:gm x1.m1:d x1.m1:ds\n", &r);
    try has(try jsonOf(a, &sp), "\"signals\":[\"p(x1.m1,gm)\",\"ix(x1.m1,d)\",\"p(x1.m1,ds)\"]");
    const hs = try readAs(a, "hspice", "t\n.probe lx7(x1.m1)\n.end\n", &r);
    try has(try jsonOf(a, &hs), "\"signals\":[\"p(x1.m1,gm)\"]");
}

test "Spectre globals, dotted versions, Spectre pow" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    // The first node of a Spectre global statement is ground: `global vdd`
    // alone shorted vdd to ground.
    var r1: ir.Report = .init(a);
    const g = try tr(a, "ngspice", "spectre", "t\n.global vdd\nvdd vdd 0 1\n.end\n", &r1);
    try has(g, "global 0 vdd\n");
    try testing.expect(std.mem.indexOf(u8, g, "global vdd") == null);
    // ngspice reads version=3.3.0; HSPICE and Spectre refuse it.
    for ([_][]const u8{ "spectre", "hspice" }) |to| {
        var r2: ir.Report = .init(a);
        _ = try tr(a, "ngspice", to, "t\n.model n3 nmos(level=49 version=3.3.0)\n.end\n", &r2);
        try reported(&r2, .@"error", "version=3.3.0 is not a number");
    }
    // Spectre stops on pow(-1.75,2.5).
    var r3: ir.Report = .init(a);
    _ = try tr(a, "ngspice", "spectre", "t\nV1 a 0 {pow(b,2.5)}\n.end\n", &r3);
    try reported(&r3, .warning, "a negative base with a fractional exponent stops the run");
}

test "a long .lib or .include line is never wrapped" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const long = "/a/very/long/path/to/a/process/design/kit/that/goes/on/and/on/and/on/models/sky130.lib.spice";
    var r: ir.Report = .init(a);
    // ngspice takes `.lib` with its path on a `+` line for an unknown subcircuit library.
    const out = try tr(a, "ngspice", "xyce", "t\n.lib \"" ++ long ++ "\" tt\n.include \"" ++ long ++ long ++ "\"\n.end\n", &r);
    try has(out, ".lib \"" ++ long ++ "\" tt\n");
    try has(out, ".include \"" ++ long ++ long ++ "\"\n");
}

test "a parameter defined twice" {
    // gap: spectre writer. HSPICE takes a repeated .param silently; Spectre
    // stops with an error unless told otherwise. A library repeats some 100
    // parameters across its include files. Wanted: a report entry (or the
    // option that makes Spectre accept it, with a caveat).
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var report: ir.Report = .init(a);
    _ = try tr(a, "hspice", "spectre", "t\n.param vt0=0.3\n.param vt0=0.35\n.end\n", &report);
    try testing.expect(anyMsgHasAll(&report, &.{"vt0"}));
}

test "Spectre: a simulator lang=spice section is read as HSPICE" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const src =
        \\// t
        \\simulator lang=spectre
        \\r0 (a 0) resistor r=1k
        \\simulator lang=spice
        \\.param rv=2k
        \\R1 a b 'rv*2'
        \\simulator lang=spectre
        \\r2 (b 0) resistor r=3k
        \\
    ;
    var r1: ir.Report = .init(a);
    const ng = try tr(a, "spectre", "ngspice", src, &r1);
    try clean(&r1);
    try has(ng, "r0 a 0 1k\n.param rv=2k\nR1 a b {rv*2}\nr2 b 0 3k\n");
    var r2: ir.Report = .init(a);
    const sp = try tr(a, "spectre", "spectre", src, &r2);
    try clean(&r2);
    try has(sp, "r0 (a 0) resistor r=1k\nparameters rv=2k\nR1 (a b) resistor r=rv*2\nr2 (b 0) resistor r=3k\n");
    // Spectre reads the spice section ignoring case; written in Spectre's
    // syntax, it keeps that only with insensitive=yes.
    try has(sp, "// t\nsimulator lang=spectre insensitive=yes\nglobal 0\n");
    // Line numbers are the file's.
    var r3: ir.Report = .init(a);
    _ = try tr(a, "spectre", "ngspice", "// t\nsimulator lang=spice\n.bogus x\n", &r3);
    try reported(&r3, .@"error", "no hspice rule understood this line");
    try testing.expectEqual(@as(u32, 3), r3.items.items[0].line);
    // Read with the grammar loaded from its file, back in Spectre is back in
    // that grammar: once it was the built-in of the name, and r0 and r2
    // came out as statements of another dialect.
    var r4: ir.Report = .init(a);
    const nl = try sprack.read(a, try loadedGrammar("spectre"), src, &r4);
    try testing.expectEqual(@as(u8, 0), nl.stmts[0].dialect);
    try testing.expectEqual(@as(u8, 0), nl.stmts[nl.stmts.len - 1].dialect);
    try testing.expect(nl.stmts[1].dialect != 0);
}

test "instance parameters: renamed for the target, a loss where its device lacks one" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const src =
        \\t
        \\R1 a b 1k ac=2k noisy=0 m=-2 tc=1m
        \\I1 a 0 1m m=2
        \\D1 a 0 dm w=1u l=1u off
        \\Q1 c b e s1 t qm dtemp=1
        \\.model dm d
        \\.model qm npn
        \\.end
    ;
    var r1: ir.Report = .init(a);
    const xy = try tr(a, "ngspice", "xyce", src, &r1);
    try has(xy, "R1 a b 1k m=-2 tc1=1m\n");
    try has(xy, "I1 a 0 dc 2m\n");
    try reported(&r1, .@"error", "resistor: 'ac=2k' has no spelling in xyce, whose resistor takes no such instance parameter");
    try reported(&r1, .info, "isource 'I1': xyce's current source takes no multiplier; its currents are written m times as large");
    try reported(&r1, .@"error", "diode: 'w=1u' has no spelling in xyce");
    try reported(&r1, .@"error", "resistor: m=-2: xyce refuses m of zero or less");

    var r2: ir.Report = .init(a);
    const sp = try tr(a, "ngspice", "spectre", src, &r2);
    try has(sp, "R1 (a b) resistor r=1k ac=2k isnoisy=0 m=-2 tc1=1m\n");
    // OFF changes no result (`inert diode off`): a note, not an error.
    try reported(&r2, .info, "diode: 'off' is not written");
    // A model name after the nodes is no flag: Q1 has a thermal node.
    try has(sp, "Q1 (c b e s1 t) qm dtemp=1\n");

    // And back: Spectre's spelling reads as the canonical one.
    var r3: ir.Report = .init(a);
    const ng = try tr(a, "spectre", "ngspice", "// t\nR1 (a b) resistor r=1k isnoisy=0 trise=2\n", &r3);
    try has(ng, "R1 a b 1k noisy=0 dtemp=2\n");
    try clean(&r3);
}

test "VACASK instance parameters: m is $mfactor, resistor ac has no place" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var report: ir.Report = .init(a);
    const src = "t\nR1 a 0 1k m=2 tc=1m\nC1 a 0 1n ic=0.5\nR2 a b 1k ac=2k\nM1 d g 0 0 nm w=1u l=1u m=3 sa=1u\nVg g 0 1\n.model nm nmos level=1\n.end\n";
    const va = try tr(a, "ngspice", "vacask", src, &report);
    try has(va, "R1 (a 0) resistor r=1k $mfactor=2 tc=1m\n");
    try has(va, "C1 (a C1__ic) capacitor c=1n\n");
    // An open table renames m and copies the rest.
    try has(va, "M1 (d g 0 0) nm w=1u l=1u $mfactor=3 sa=1u\n");
    try reported(&report, .@"error", "resistor: 'ac=2k' has no spelling in vacask");
    try testing.expectEqual(1, report.count(.@"error"));
    // And back: $mfactor is m again, where ngspice has a table and where it has none.
    var r2: ir.Report = .init(a);
    const ng = try tr(a, "vacask", "ngspice", va, &r2);
    try has(ng, "R1 a 0 1k m=2 tc=1m\n");
    try has(ng, "M1 d g 0 0 nm w=1u l=1u m=3 sa=1u\n");
}

test "a parameter named like a variable Xyce keeps is renamed where it is defined and used" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    // Xyce refuses `.param vt=` and a subcircuit parameter `vt`. A node and a model parameter of the name
    // are not the parameter.
    const src = "t\n.param vt=3.5m Temp=2 vt__p=1\n.func f(vt,b) {vt*b}\n.subckt s a b vt=1 w=1\nr1 a b {vt*w}\nr3 a b r=vt\n.ends\n" ++
        "X1 a 0 s vt=2 w={vt}\nB1 a 0 v={v(vt)*vt+temp+f(1,2)}\nV1 vt 0 1\n.model sm sw vt=0.5 vh=0.1\nS1 a 0 vt 0 sm\n.op\n.end\n";
    var r1: ir.Report = .init(a);
    const xy = try tr(a, "ngspice", "xyce", src, &r1);
    try has(xy, ".param vt__p2=3.5m temp__p=2 vt__p=1\n.func f(vt__p2,b) {vt__p2*b}\n.subckt s a b params: vt__p2=1 w=1\nr1 a b {vt__p2*w}\nr3 a b {vt__p2}\n.ends s\n");
    try has(xy, "X1 a 0 s params: vt__p2=2 w={vt__p2}\nB1 a 0 v={v(vt)*vt__p2+temp__p+f(1,2)}\nV1 vt 0 dc 1\n");
    try has(xy, ".model sm vswitch von=600m voff=400m\nS1 a 0 vt 0 sm\n");
    try reported(&r1, .info, "parameter 'vt' is written as 'vt__p2', where it is defined and wherever it is used: Xyce keeps this name");
    try reported(&r1, .info, "parameter 'Temp' is written as 'temp__p'");
    try testing.expectEqual(0, r1.count(.@"error"));
    try testing.expectEqual(2, r1.countCode(.rename));
    // Nothing is renamed for a dialect that keeps no such names.
    var r2: ir.Report = .init(a);
    try has(try tr(a, "ngspice", "hspice", src, &r2), ".param vt=3.5m Temp=2 vt__p=1\n");
    // `time` is the variable wherever it is used: that one stays an error.
    var r3: ir.Report = .init(a);
    _ = try tr(a, "ngspice", "xyce", "t\n.param time=1\nR1 a 0 {time}\n.end\n", &r3);
    try reported(&r3, .@"error", "parameter 'time': Xyce keeps this name for a variable of its own and refuses a parameter called so; rename it");
    // In a project: defined in one file, used in another.
    const g = sprack.find("ngspice").?;
    const xyce = sprack.find("xyce").?;
    const files = [_][]const u8{ ".param vt=3.5m\n", ".subckt s a b\nr1 a b {1k*vt}\n.ends s\n" };
    var env: ir.Env = .{};
    for (files) |f| {
        var r: ir.Report = .init(a);
        const nl = try sprack.reader.read(g, a, f, &r, .{ .library = true });
        try env.absorb(a, nl.stmts);
        try sprack.writer.collectReserved(a, xyce, nl.stmts, &env.params, null);
    }
    var r4: ir.Report = .init(a);
    inline for (.{ ".param vt__p=3.5m\n", "r1 a b {1k*vt__p}\n" }, files) |want, f| {
        const nl = try sprack.reader.read(g, a, f, &r4, .{ .env = &env, .library = true });
        var aw: std.Io.Writer.Allocating = .init(a);
        try sprack.writeIn(a, xyce, &aw.writer, &nl, &r4, &env);
        try has(aw.written(), want);
    }
    try testing.expectEqual(0, r4.count(.@"error"));
}

test "an instance parameter the target says under another name, or that changes no result" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    // ngspice's capacitor scale multiplies the capacitance as m does, and
    // Xyce has only m.
    const cap = "t\n.model cm c cj=1.5m cjsw=40p\nV1 a 0 dc 0 ac 1\nC1 a 0 cm l=10u w=10u ";
    var r1: ir.Report = .init(a);
    try has(try tr(a, "ngspice", "xyce", cap ++ "scale=3\n.end\n", &r1), "C1 a 0 cm l=10u w=10u m=3\n");
    try reported(&r1, .info, "capacitor: the instance parameter 'scale' is spelled 'm' in xyce");
    try testing.expectEqual(0, r1.count(.@"error"));
    // Both on one instance: their product is not something the table can say.
    var r2: ir.Report = .init(a);
    try has(try tr(a, "ngspice", "xyce", cap ++ "m=2 scale=3\n.end\n", &r2), "C1 a 0 cm l=10u w=10u m=2\n");
    try reported(&r2, .@"error", "capacitor: 'scale=3' is 'm' in xyce, which the instance gives as well");
    var r3: ir.Report = .init(a);
    try has(try tr(a, "ngspice", "xyce", cap ++ "scale=3 m=2\n.end\n", &r3), "C1 a 0 cm l=10u w=10u m=3\n");
    try reported(&r3, .@"error", "capacitor: 'm=2' is 'm' in xyce, which the instance gives as well");
    // Xyce's own m is still m.
    var r4: ir.Report = .init(a);
    try has(try tr(a, "xyce", "ngspice", "t\nV1 a 0 1\nC1 a 0 1p m=3\n.end\n", &r4), "C1 a 0 1p m=3\n");
    // A diode's OFF only starts the operating-point iteration elsewhere:
    // left out, with a note, where the target's diode has none.
    const dio = "t\n.model dm d is=1e-14\nV1 a 0 0.8\nR1 a k 100\nD1 k 0 dm off area=2\n.op\n.end\n";
    inline for (.{ "spectre", "vacask" }) |to| {
        var r: ir.Report = .init(a);
        try has(try tr(a, "ngspice", to, dio, &r), "D1 (k 0) dm area=2\n");
        try reported(&r, .info, "diode: 'off' is not written: OFF only sets where ngspice starts the operating-point iteration");
        try testing.expectEqual(0, r.count(.@"error"));
    }
    var r5: ir.Report = .init(a);
    try has(try tr(a, "ngspice", "xyce", dio, &r5), "D1 k 0 dm area=2 off\n");
    // VACASK has no initial condition on a device: a DC source in series says it.
    var r6: ir.Report = .init(a);
    try has(try tr(a, "ngspice", "vacask", "t\nV1 a 0 1\nC1 a 0 1n ic=0.5\n.end\n", &r6), "VC1__ic (C1__ic 0) vsource dc=0.5\n");
    try testing.expectEqual(0, r6.count(.@"error"));
}

test "a conditional block of the same statements is written once, with conditional values" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const sub =
        \\.subckt rsel a b n=1 sw=0
        \\.if (sw == 0)
        \\  .if (floor(n/2)*2 != n)
        \\* n is odd
        \\R1 a b r={1k*n} tc1=0
        \\  .else
        \\R1 a b tc1=0 r={2k*n}
        \\  .endif
        \\.elseif (sw == 1)
        \\R1 a b r=5k tc1=0
        \\.else
        \\R1 a b r={7k+n} tc1=0
        \\.endif
        \\.ends
        \\
    ;
    const src = "t\n" ++ sub ++ "V1 1 0 1\nX1 1 0 rsel n=3 sw=0\n.op\n.end\n";
    // Xyce has `c ? a : b`; the nested block is merged first.
    const xyce = "\n* n is odd\nR1 a b {(sw == 0) ? ((floor(n/2)*2 != n) ? (1k*n) : (2k*n)) : ((sw == 1) ? (5k) : (7k+n))} tc1=0\n.ends rsel\n";
    var r: ir.Report = .init(a);
    try has(try tr(a, "ngspice", "xyce", src, &r), xyce);
    try testing.expectEqual(0, r.count(.@"error"));
    try testing.expectEqual(1, r.countCode(.oneway));
    try reported(&r, .info, "cond_if: xyce has no conditional blocks; every branch holds the same statements, so they are written once");
    // LTspice has only `if()`.
    var r2: ir.Report = .init(a);
    try has(try tr(a, "ngspice", "ltspice", src, &r2), "\nR1 a b {if(sw == 0, if(floor(n/2)*2 != n, 1k*n, 2k*n), if(sw == 1, 5k, 7k+n))} tc1=0\n");
    try testing.expectEqual(0, r2.count(.@"error"));
    // CDL has neither: the error it was.
    var r3: ir.Report = .init(a);
    _ = try tr(a, "ngspice", "cdl", "t\n" ++ sub ++ ".end\n", &r3);
    try reported(&r3, .@"error", "statement 'cond_if' cannot be written for cdl: CDL has no conditional blocks; nor is its subcircuit written once for each branch: 'floor' in the condition 'floor(n/2)*2 != n' is not a number, an operator or one of the subcircuit's own parameters. Dialects");
    // A file of a project.
    var r4: ir.Report = .init(a);
    var env: ir.Env = .{};
    const nl = try sprack.reader.read(sprack.find("ngspice").?, a, sub, &r4, .{ .env = &env, .library = true });
    var aw: std.Io.Writer.Allocating = .init(a);
    try sprack.writeIn(a, sprack.find("xyce").?, &aw.writer, &nl, &r4, &env);
    try has(aw.written(), xyce);
    try testing.expectEqual(0, r4.count(.@"error"));

    // What is not the same statements with other values stays an error,
    // which says what it was, where the subcircuit's own parameters do not
    // decide the condition (`s` is not one of them).
    const refused = [_][2][]const u8{
        .{ ".if (s == 0)\nR1 p n 1k\n.endif\n", "it has no else branch" },
        .{ ".if (s == 0)\nR1 p n 1k\n.else\nR1 p n 2k\nR2 p n 2k\n.endif\n", "a statement is in one branch only" },
        .{ ".if (s == 0)\nR1 p n 1k\n.else\nC1 p n 1p\n.endif\n", "'resistor' stands in one branch where 'capacitor' stands in another" },
        .{ ".if (s == 0)\nR1 p n 1k\n.else\nR1 p x 1k\n.endif\n", "'R1' has another node in another branch ('n', 'x')" },
        .{ ".if (s == 0)\nR1 p n 1k\n.else\nR2 p n 1k\n.endif\n", "'R1' has another name in another branch ('R1', 'R2')" },
        .{ ".if (s == 0)\nM1 p n n n nch w=1u\n.else\nM1 p n n n pch w=1u\n.endif\n", "'M1' has another model in another branch ('nch', 'pch')" },
        .{ ".if (s == 0)\nC1 p n 1p\n.else\nC1 p n 1p ic=1\n.endif\n", "'C1' has parameter 'ic' in one branch only" },
        .{ ".if (s == 0)\nC1 p n 1p ic=1\n.else\nC1 p n 1p\n.endif\n", "'C1' has parameter 'ic' in one branch only" },
        .{ ".if (s == 0)\nR1 p n rm l=1u\n.model rm r rsh=1\n.else\nR1 p n rm l=2u\n.model rm r rsh=2\n.endif\n", "a branch holds a model card" },
        .{ ".if (s == 0)\n.param k=1\n.else\n.param k=2\n.endif\n", "'param' is not the same in every branch, and only a device's value is written as a choice" },
        .{ ".if (s == 0)\nR1 p n 1k\n.else\n.if (s == 1)\nR1 p n 2k\n.endif\n.endif\n", "in the block at line 6 inside it, it has no else branch" },
    };
    for (refused) |c| {
        var rr: ir.Report = .init(a);
        const out = try tr(a, "ngspice", "xyce", try std.fmt.allocPrint(a, "t\n.subckt q p n\n{s}.ends\n.end\n", .{c[0]}), &rr);
        try has(out, "* [sprack] not written: statement 'cond_if' has no xyce form\n");
        try testing.expectEqual(1, rr.countCode(.unsupported));
        try reported(&rr, .@"error", try std.fmt.allocPrint(a, "Xyce has no conditional blocks in a netlist, and this block is not the same statements with other values in every branch: {s}; nor is its subcircuit written once for each branch: ", .{c[1]}));
    }
}

test "a subcircuit is written once for each branch of a conditional block" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    // By default and by value: a header parameter, a body parameter, one derived from it.
    const top = "V1 1 0 1\nX1 1 0 msel\nX2 1 0 msel rfmode=0\nX3 1 0 msel r0=2k rfmode=1\nX4 1 0 csel\nX5 1 0 csel tc=0.03\nX6 1 0 dsel\nX7 1 0 dsel xd=1u\n";
    const instances = "X1 1 0 msel\nX2 1 0 msel params: rfmode=0\nX3 1 0 msel__1 params: r0=2k rfmode=1\nX4 1 0 csel\nX5 1 0 csel__1 params: tc=0.03\nX6 1 0 dsel\nX7 1 0 dsel__1 params: xd=1u\n";
    var r: ir.Report = .init(a);
    const out = try tr(a, "ngspice", "xyce", "t\n" ++ split_lib ++ top ++ ".op\n.end\n", &r);
    try has(out,
        \\* [sprack] 'msel' where (rfmode == 0)
        \\.subckt msel a b params: r0=1k rfmode=0
        \\R1 a b {r0} ra
        \\.ends msel
        \\* [sprack] 'msel' where !(rfmode == 0)
        \\.subckt msel__1 a b params: r0=1k rfmode=0
        \\R1 a b {r0} rb
        \\.ends msel__1
        \\* [sprack] 'csel' where (tc>1e9)
        \\.subckt csel a b
    );
    try has(out, "R1 a b {r0}\n.ends csel\n* [sprack] 'csel' where !(tc>1e9)\n.subckt csel__1 a b");
    try has(out, "R1 a b {r0} tc1={tc}\n.ends csel__1\n* [sprack] 'dsel' where (xds<0.6)\n.subckt dsel a b");
    try has(out, "Rin a b 4k ra\n.ends dsel\n* [sprack] 'dsel' where !(xds<0.6)\n.subckt dsel__1 a b");
    try has(out, "Rout a b 4k rb\n.ends dsel__1\n");
    try has(out, instances);
    try testing.expectEqual(0, r.count(.@"error"));
    // One for each subcircuit, and one for the body's parameters on the header.
    try testing.expectEqual(4, r.countCode(.oneway));
    try reported(&r, .info, "subckt 'csel': xyce has no conditional blocks, so the subcircuit is written once for each branch of the block at line 14: 'csel' where (tc>1e9), 'csel__1' where !(tc>1e9); an instance is written with the one its parameters select; it reads back as 2 subcircuits");
    // A target with no choice in an expression either: every block is the subcircuit's branches.
    var rc: ir.Report = .init(a);
    try has(try tr(a, "ngspice", "cdl", "t\n" ++ split_lib ++ top ++ ".end\n", &rc), "X5 1 0 / csel__1 tc=0.03\n");

    // The subcircuits in another file of a project: what the files declare chooses.
    const ng = sprack.find("ngspice").?;
    const xy = sprack.find("xyce").?;
    var r2: ir.Report = .init(a);
    var env: ir.Env = .{};
    const lib = try sprack.reader.read(ng, a, split_lib, &r2, .{ .library = true });
    try env.absorb(a, lib.stmts);
    try testing.expectEqual(3, env.conditional.items.len);
    const nl = try sprack.reader.read(ng, a, "t\n" ++ top ++ ".end\n", &r2, .{ .env = &env });
    var aw: std.Io.Writer.Allocating = .init(a);
    try sprack.writeIn(a, xy, &aw.writer, &nl, &r2, &env);
    try has(aw.written(), instances);
    // Written as it is read.
    var sw: std.Io.Writer.Allocating = .init(a);
    try testing.expectEqual(null, try sprack.stream.translate(a, ng, xy, "t\n" ++ top ++ ".end\n", &sw.writer, &r2, &sprack.caps, .{ .env = &env, .whole = false }));
    try has(sw.written(), instances);
    try testing.expectEqual(0, r2.count(.@"error"));
    // Through the JSON form, as the Python package gives a PDK's declarations.
    var ej: std.Io.Writer.Allocating = .init(a);
    try sprack.json.writeEnv(&ej.writer, &env);
    const doc = try std.fmt.allocPrint(a, "{{\"stmts\":[{{\"kind\":\"instance\",\"name\":\"X1\",\"nodes\":[\"1\",\"0\"],\"master\":\"dsel\",\"params\":{{\"xd\":\"1u\"}}}}],\"env\":{s}}}", .{ej.written()});
    const jn = try sprack.json.parseNetlist(a, doc, &r2);
    var again: std.Io.Writer.Allocating = .init(a);
    try sprack.json.writeEnv(&again.writer, jn.env.?);
    try testing.expectEqualStrings(ej.written(), again.written());
    var jw: std.Io.Writer.Allocating = .init(a);
    try sprack.write(a, xy, &jw.writer, &jn, &r2);
    try has(jw.written(), "X1 1 0 dsel__1 params: xd=1u\n");
    try testing.expectEqual(0, r2.count(.@"error"));
}

test "a subcircuit written once for each branch: constant values, and values passed down from a parent" {
    // Issue 41: IHP's isolbox gives ddnwpsub xds=xds, its own parameter.
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const src =
        \\t
        \\.subckt msel a b r0=1k rfmode=0
        \\.if (rfmode == 0)
        \\R1 a b ra r={r0}
        \\.else
        \\R1 a b rb r={r0}
        \\.endif
        \\.ends
        \\.subckt wrap a b mode=0
        \\X1 a b msel rfmode=mode
        \\.ends
        \\X1 n1 0 wrap mode=1
        \\X2 n2 0 msel rfmode={1}
        \\X3 n3 0 msel rfmode='2-1'
        \\X4 n4 0 msel RFMODE=1
        \\X5 n5 0 wrap
        \\V1 n 0 1
        \\.model ra r tc1=0
        \\.model rb r tc1=0.01
        \\.op
        \\.end
    ;
    var r1: ir.Report = .init(a);
    const xy = try tr(a, "ngspice", "xyce", src, &r1);
    try has(xy, ".subckt wrap a b params: mode=0\nX1 a b msel params: rfmode={mode}\n.ends wrap\n");
    try has(xy, ".subckt wrap__1 a b params: mode=0\nX1 a b msel__1 params: rfmode={mode}\n.ends wrap__1\n");
    try has(xy, "X1 n1 0 wrap__1 params: mode=1\n");
    try has(xy, "X2 n2 0 msel__1 params: rfmode={1}\n");
    try has(xy, "X3 n3 0 msel__1 params: rfmode={2-1}\n");
    try has(xy, "X5 n5 0 wrap\n");
    try clean(&r1);
    // A global parameter can be swept or altered: still an error, in a parent too.
    var r2: ir.Report = .init(a);
    _ = try tr(a, "ngspice", "xyce", "t\n.param m=1\n.model ra r tc1=0\n.model rb r tc1=0.01\n.subckt msel a b rfmode=0\n.if (rfmode == 0)\nR1 a b ra r=1k\n.else\nR1 a b rb r=1k\n.endif\n.ends\n.subckt wrap a b\nX1 a 0 msel rfmode=m\n.ends\n.end\n", &r2);
    try reported(&r2, .@"error", "depends on parameter 'rfmode', which is not a number here");
}

test "where a subcircuit is not written once for each branch, the error says why" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    // An instance whose deciding value is a global parameter: never the default one silently.
    var r: ir.Report = .init(a);
    const out = try tr(a, "ngspice", "xyce", "t\n" ++ split_lib ++ ".param m=0\nX1 a b msel rfmode=m\nX2 a b msel r0={m*1k} rfmode=1\n.end\n", &r);
    try has(out, "\n* [sprack] not written: instance 'X1'\nX2 a b msel__1 params: r0={m*1k} rfmode=1\n");
    try testing.expectEqual(1, r.count(.@"error"));
    try reported(&r, .@"error", "instance 'X1': subcircuit 'msel' is written once for each branch of its conditional block, and which of them this instance is depends on parameter 'rfmode', which is not a number here");

    const refused = [_][2][]const u8{
        // A global, a function: not the subcircuit's own parameters.
        .{ ".if (g == 0)\nR1 p n 1k\n.endif\n", "'g' in the condition 'g == 0' is not a number, an operator or one of the subcircuit's own parameters" },
        .{ ".if (floor(k) == 0)\nR1 p n 1k\n.endif\n", "'floor' in the condition 'floor(k) == 0' is not a number, an operator or one of the subcircuit's own parameters" },
        .{ ".param d=g\n.if (d == 0)\nR1 p n 1k\n.endif\n", "'g' in the condition 'd == 0' is not a number, an operator or one of the subcircuit's own parameters" },
        .{ ".if (k == 0)\n.param z=1\nR1 p n 1k\n.endif\n", "a branch of the block at line 3 holds something other than devices" },
        .{ ".if (k == 0)\nR1 p n 1k\n.endif\n.ends\n.subckt q__1 p n\n", "'q__1', the name one of them would take, is already declared" },
    };
    for (refused) |c| {
        var rr: ir.Report = .init(a);
        _ = try tr(a, "ngspice", "xyce", try std.fmt.allocPrint(a, "t\n.subckt q p n k=0\n{s}.ends\n.param g=1\n.end\n", .{c[0]}), &rr);
        try testing.expectEqual(1, rr.countCode(.unsupported));
        try reported(&rr, .@"error", try std.fmt.allocPrint(a, "it has no else branch; nor is its subcircuit written once for each branch: {s}. Dialects", .{c[1]}));
    }
    // What a statement outside the block reports is said once, though each subcircuit holds it.
    var r2: ir.Report = .init(a);
    const twice = try tr(a, "ngspice", "xyce", "t\n.subckt q p n k=0\nR9 p n r={nosuch(2)}\n.if (k == 0)\nR1 p n 1k\n.endif\n.ends\n.end\n", &r2);
    try testing.expectEqual(2, std.mem.count(u8, twice, "R9 p n {nosuch(2)}\n"));
    try testing.expectEqual(1, r2.count(.@"error"));
    // A parameter of the header that the body gives again: the later value is the default.
    var r7: ir.Report = .init(a);
    const later = try tr(a, "ngspice", "xyce", "t\n.subckt q p n k=0\n.param k=1\n.if (k == 0)\nR1 p n 1k\n.endif\n.ends\nX1 1 0 q\nX2 1 0 q k=0\n.end\n", &r7);
    try has(later, "R1 p n 1k\n.ends q__1\n");
    try has(later, "X1 1 0 q\nX2 1 0 q__1 params: k=0\n");
    // An instance of one that a name keeps from it.
    var r3: ir.Report = .init(a);
    _ = try tr(a, "ngspice", "xyce", "t\n.subckt q p n k=0\n.if (k == 0)\nR1 p n 1k\n.endif\n.ends\n.subckt q__1 p n\n.ends\nX1 1 0 q k=1\n.end\n", &r3);
    try reported(&r3, .@"error", "instance 'X1': subcircuit 'q' holds a conditional block, which xyce has not, and is not written once for each branch: 'q__1', the name one of them would take, is already declared");
    // No else, and a block after it: a subcircuit for every choice, up to eight.
    var r4: ir.Report = .init(a);
    const many = "t\n.subckt q p n k=0\n.if (k == 0)\nR1 p n 1k\n.elseif (k == 1)\nR1 p n 2k\n.endif\n.if (k < 2)\nR2 p n 1k\n.endif\n.ends\nX1 1 0 q k=1\nX2 1 0 q k=7\n.end\n";
    const out4 = try tr(a, "ngspice", "xyce", many, &r4);
    try has(out4, "* [sprack] 'q' where !(k == 0) && (k == 1) && (k < 2)\n.subckt q__2 p n params: k=0\nR1 p n 2k\nR2 p n 1k\n.ends q__2\n");
    try has(out4, "* [sprack] 'q' where !(k == 0) && !(k == 1) && !(k < 2)\n.subckt q__5 p n params: k=0\n.ends q__5\nX1 1 0 q__2 params: k=1\nX2 1 0 q__5 params: k=7\n");
    try reported(&r4, .info, "written once for each branch of the blocks from line 3: 'q' where (k == 0) && (k < 2), 'q__1' where");
    var r5: ir.Report = .init(a);
    _ = try tr(a, "ngspice", "xyce", "t\n.subckt q p n k=0\n.if (k == 0)\nR1 p n 1k\n.endif\n.if (k == 1)\nR2 p n 1k\n.endif\n.if (k == 2)\nR3 p n 1k\n.endif\n.if (k == 3)\nR4 p n 1k\n.endif\n.ends\n.end\n", &r5);
    try testing.expectEqual(4, r5.countCode(.unsupported));
    try reported(&r5, .@"error", "nor is its subcircuit written once for each branch: that would be more than 8 subcircuits. Dialects");
    // Outside any subcircuit: the error it was.
    var r6: ir.Report = .init(a);
    _ = try tr(a, "ngspice", "xyce", "t\n.param k=0\n.if (k == 0)\nR1 1 0 1k\n.endif\n.end\n", &r6);
    try reported(&r6, .@"error", "in every branch: it has no else branch. Dialects");
}

test "a subcircuit's inner parameters are written on the header where an instance sets only those" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const rr = "t\n.subckt rr a b\n.param r0=1k\nR1 a b {r0}\n.ends\n.end\n";
    const src = "t\n.subckt rr a b\n.param r0=1k $ ohms\n.param k={2*r0}\nR1 a b {k}\n.ends\n" ++
        ".subckt cc a b\n.param c0=1p\nC1 a b {c0}\n.ends\nV1 1 0 1\nX1 1 0 rr r0=4k\nX2 1 0 rr\n.op\n.end\n";
    // Xyce: all of them, in order, the derived one too; one entry for the file.
    var r: ir.Report = .init(a);
    const out = try tr(a, "ngspice", "xyce", src, &r);
    try has(out, ".subckt rr a b params: r0=1k k={2*r0}\n* ohms\nR1 a b {k}\n.ends rr\n.subckt cc a b params: c0=1p\nC1");
    try has(out, "X1 1 0 rr params: r0=4k\nX2 1 0 rr\n");
    try reported(&r, .info, "subckt 'rr' and 1 more in this file: the parameters defined inside are written on the header, which reads back there; xyce gives an instance's value to that instance alone only for a parameter of the header");
    try testing.expectEqual(1, r.countCode(.oneway));
    try testing.expectEqual(0, r.count(.@"error") + r.count(.warning));
    // Back in ngspice they are header parameters, per instance there too.
    var r2: ir.Report = .init(a);
    try has(try tr(a, "xyce", "ngspice", out, &r2), ".subckt rr a b r0=1k k={2*r0}\n");
    try testing.expectEqual(0, excuses(&r2));
    // Where the header has the name too, the inner value is the default (ngspice 45).
    var r3: ir.Report = .init(a);
    try has(try tr(a, "ngspice", "xyce", "t\n.subckt rr a b r0=1k w=2\n.param r0=3k\nR1 a b {r0*w}\n.ends\n.end\n", &r3), ".subckt rr a b params: r0=3k w=2\nR1");
    // LTspice means the same by an inner parameter.
    var r4: ir.Report = .init(a);
    try has(try tr(a, "ltspice", "xyce", rr, &r4), ".subckt rr a b params: r0=1k\nR1");
    try testing.expectEqual(1, r4.countCode(.oneway));
    // The targets that take an inner parameter per instance keep it inside.
    for ([_][]const u8{ "ngspice", "ltspice" }) |to| {
        var r5: ir.Report = .init(a);
        try has(try tr(a, "ngspice", to, rr, &r5), ".subckt rr a b\n.param r0=1k\nR1");
        try testing.expectEqual(0, excuses(&r5));
    }
    // So does Xyce one of its own.
    var r6: ir.Report = .init(a);
    try has(try tr(a, "xyce", "xyce", rr, &r6), ".subckt rr a b\n.param r0=1k\nR1");
    try testing.expectEqual(0, excuses(&r6));
    // HSPICE is not measured: written as it was, and the report says so.
    var r7: ir.Report = .init(a);
    try has(try tr(a, "hspice", "xyce", "t\n.subckt rr a b\n.param r0=1k\nR1 a b r0\n.ends\n.end\n", &r7), ".subckt rr a b\n.param r0=1k\nR1");
    try reported(&r7, .warning, "subckt 'rr': the parameters defined inside are written as they were; xyce gives an instance's value to that instance alone only for a parameter of the header, and what hspice does with one defined inside is not measured");
    try testing.expectEqual(1, r7.countCode(.ambiguous));
}

test "an LTspice .lib with no section loads the whole file; a section is one an .endl closes" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var r1: ir.Report = .init(a);
    const deck = try tr(a, "ltspice", "ngspice", "t\nR1 a 0 {rv}\n.lib f.lib\n.lib \"g.lib\"\n.lib \"s.lib\" slow\n.op\n.end\n", &r1);
    try has(deck, ".include \"f.lib\"\n.include \"g.lib\"\n.lib \"s.lib\" slow\n");
    try clean(&r1);
    // In a file of sections every opening line has an .endl after it.
    var r2: ir.Report = .init(a);
    const lib = try tr(a, "ltspice", "ngspice", "* sections\n.lib fast\n.param rv=100\n.endl fast\n.lib slow\n.param rv=400\n.lib \"o.lib\" slow\n.endl\n", &r2);
    try has(lib, ".lib fast\n.param rv=100\n.endl fast\n.lib slow\n.param rv=400\n.lib \"o.lib\" slow\n.endl slow\n");
    try clean(&r2);
}

test "tc=1m,2u is the two parameters tc1 and tc2" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    // ngspice 47 reads the two as the linear and the quadratic coefficient.
    // Xyce 7.10 stopped at `tc1=1m 2u`, VACASK at a list.
    const src = "t\nR1 a 0 1k tc=1m,2u\nC1 a 0 1p tc=0,0\n.end\n";
    var r: ir.Report = .init(a);
    try has(try tr(a, "ngspice", "xyce", src, &r), "R1 a 0 1k tc1=1m tc2=2u\nC1 a 0 1p tc1=0 tc2=0\n");
    try has(try tr(a, "ngspice", "vacask", src, &r), "R1 (a 0) resistor r=1k tc1=1m tc2=2u\n");
    try has(try tr(a, "ngspice", "spectre", src, &r), "R1 (a 0) resistor r=1k tc1=1m tc2=2u\n");
    try testing.expect(!r.hasErrors());
}

test "an instance parameter LTspice 26.0.2 does not take is a loss into it, and its own are a loss out" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var r1: ir.Report = .init(a);
    const lt = try tr(a, "ngspice", "ltspice", "t\nR1 a b 1k tc=1m dtemp=2 m=2\nC1 b 0 1p tc1=1m ic=0\nL1 b c 1u tc1=1m\nD1 a 0 dm l=1u off\nQ1 c b 0 qm areab=2 m=2\nJ1 c b 0 jm l=1u\n.model dm d\n.model qm npn\n.model jm njf\n.op\n.end\n", &r1);
    try has(lt, "R1 a b 1k tc=1m m=2\nC1 b 0 1p ic=0\nL1 b c 1u tc1=1m\nD1 a 0 dm off\nQ1 c b 0 qm m=2\nJ1 c b 0 jm\n");
    try reported(&r1, .@"error", "resistor: 'dtemp=2' has no spelling in ltspice");
    try reported(&r1, .@"error", "capacitor: 'tc1=1m' has no spelling in ltspice");
    try reported(&r1, .@"error", "diode: 'l=1u' has no spelling in ltspice");
    try reported(&r1, .@"error", "bjt: 'areab=2' has no spelling in ltspice");
    try reported(&r1, .@"error", "jfet: 'l=1u' has no spelling in ltspice");
    try testing.expectEqual(5, r1.countCode(.loss));
    // LTspice's own: kept in LTspice, a loss in ngspice; noiseless is read.
    const src = "t\nR1 a b 1k noiseless\nC1 b 0 1p Rser=1 Lser=1n\nL1 b 0 1u Rpar=1k\nD1 a 0 dm n=2\n.model dm d\n.op\n.end\n";
    var r2: ir.Report = .init(a);
    try has(try tr(a, "ltspice", "ltspice", src, &r2), "R1 a b 1k noiseless\nC1 b 0 1p rser=1 lser=1n\nL1 b 0 1u rpar=1k\nD1 a 0 dm n=2\n");
    try clean(&r2);
    var r3: ir.Report = .init(a);
    try has(try tr(a, "ltspice", "ngspice", src, &r3), "C1 b 0 1p\nL1 b 0 1u\nD1 a 0 dm\n");
    try reported(&r3, .@"error", "resistor: 'noiseless' has no spelling in ngspice");
    try reported(&r3, .@"error", "capacitor: 'rser=1' has no spelling in ngspice");
    try reported(&r3, .@"error", "diode: 'n=2' has no spelling in ngspice");
}

test "a bracketed parameter value with blanks in it is one value, in HSPICE and ngspice" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    for ([_][]const u8{ "hspice", "ngspice" }) |d| {
        var r: ir.Report = .init(a);
        const nl = try readAs(a, d, "t\nr1 a b 1k foo=[1, -1]\n.end\n", &r);
        try testing.expectEqual(1, countKind(nl, .resistor));
        try has(try jsonOf(a, &nl), "\"foo\":\"[1, -1]\"");
        var r1: ir.Report = .init(a);
        try has(try tr(a, d, d, "t\nr1 a b 1k foo=[1, -1]\n.end\n", &r1), "r1 a b 1k foo=[1, -1]\n");
    }
    var r2: ir.Report = .init(a);
    const nl = try readAs(a, "hspice", "t\nP2 if 0 port=2 z0=50 dc=5 hblin=[1, -1]\n.end\n", &r2);
    try testing.expectEqual(1, countKind(nl, .vsource));
}

// The engine names no device and no dialect for this: what a dialect's device
// does not take and its other statements can say is a `rewrite` block of its
// grammar. VACASK's capacitor (ic=, q=) is two such blocks; here a grammar
// made up for the test does the same for a resistor.
test "rewrite: a parameter a dialect's device lacks is said by other statements, from grammar lines alone" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const tiny = tinyGrammar(
        \\dialect tiny
        \\lexer
        \\  title yes
        \\  scale k=3 u=-6
        \\end
        \\rule resistor = name~"R" pos neg r {...params}
        \\rule isource  = name~"I" pos neg dc
        \\rule bsource  = name~"B" pos neg { i=i }
        \\functions
        \\  same v
        \\end
        \\params resistor
        \\  same m
        \\end
        \\rewrite resistor gleak
        \\  when   bsource
        \\  become bsource name={name} pos={pos} neg={neg} i=[{m}*]{gleak}*v({pos},{neg})
        \\  loss   : resistor '{name}': {what} has no place on the source it is written as for {to}
        \\  oneway : resistor '{name}': a leak alone is the current {i}
        \\end
        \\rewrite resistor leak
        \\  when   isource
        \\  keep
        \\  add    isource name=I{name}__leak pos={pos} neg={neg} dc={leak}
        \\  oneway : resistor '{name}': {to} has no leak= ({leak}); the source I{name}__leak carries it
        \\end
    );
    var report: ir.Report = .init(a);
    const nl = try readAs(a, "ngspice", "t\nR1 a 0 1k leak=1u m=2\nR2 b 0 gleak={g0*2} m=3\n.end\n", &report);
    var out: std.Io.Writer.Allocating = .init(a);
    try sprack.write(a, &tiny, &out.writer, &nl, &report);
    // The statement stays, without the parameter, and another is added.
    try has(out.written(), "R1 a 0 1k m=2\nIR1__leak a 0 1u\n");
    try reported(&report, .info, "resistor 'R1': tiny has no leak= (1u); the source IR1__leak carries it");
    // Another statement in its place: an expression among operands is
    // parenthesised, a parameter the template names is used up, and what
    // has no place is a loss in the grammar's words. (The source is a B
    // device here, so its name gets the letter, as any renamed device.)
    try has(out.written(), "BR2 b 0 i=3*(g0*2)*v(b,0)\n");
    try reported(&report, .info, "resistor 'R2': a leak alone is the current 3*(g0*2)*v(b,0)");
    try testing.expectEqual(0, report.count(.@"error"));

    // The same netlist for a dialect whose grammar has no such block: the
    // parameter is the loss it always was.
    var r2: ir.Report = .init(a);
    _ = try tr(a, "ngspice", "xyce", "t\nR1 a 0 1k leak=1u\n.end\n", &r2);
    try reported(&r2, .@"error", "'leak=1u' has no spelling in xyce");
}

test "names through subcircuits, and names no dialect takes bare, in every spelling" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    // `net.1` and `R.9` are names of the top level, `x1.n` a path.
    const deck = "t\n.subckt s a\nR1 a n 1k\nV1 n k 0\nR2 k 0 1k\n.ends\nX1 a s\nV1 a 0 1\nR.9 a net.1 1k\n" ++
        "R4 net.1 b[0] 1k\nR5 b[0] 0 1k\nB1 q 0 v=2*v(x1.n)+v(b[0])+v(net.1)\nR7 q 0 1k\n.dc V1 1 1 1\n" ++
        ".save v(x1.n) v(net.1) v(b[0]) i(x1.v1)\n.end\n";
    const Said = struct { []const u8, []const u8, []const u8 };
    for ([_]Said{
        .{ "ngspice", ".save v(X1.n) v(net.1) v(b[0]) i(v.X1.V1)\n", "2*v(X1.n)+v(b[0])+v(net.1)" },
        .{ "hspice", ".probe v(X1.n) v(net.1) v(b[0]) i(X1.V1)\n", "2*v(X1.n)+v(b[0])+v(net.1)" },
        .{ "xyce", ".print dc v(X1:n) v(net.1) v(b[0]) i(X1:V1)\n", "2*v(X1:n)+v(b[0])+v(net.1)" },
        .{ "vacask", "save v('X1:n') v('net.1') v('b[0]') i('X1:V1')\n", "2*v('X1:n')+v('b[0]')+v('net.1')" },
        .{ "spectre", "save X1.n net\\.1 b\\[0\\] X1.V1:p\n", "2*v(X1.n)+v(b\\[0\\])+v(net\\.1)" },
    }) |want| {
        var r: ir.Report = .init(a);
        const out = try tr(a, "ngspice", want[0], deck, &r);
        try has(out, want[1]);
        try has(out, want[2]);
        // Read, they are the names they were.
        var back: ir.Report = .init(a);
        const nl = try helpers.readAs(a, want[0], out, &back);
        const text = try helpers.jsonOf(a, &nl);
        try has(text, "v(X1.n)");
        try has(text, "2*v(X1.n)+v(b[0])+v(net.1)");
        try has(text, "\"b[0]\"");
        try has(text, "\"net.1\"");
    }
    // A path is spelled as the names it leads through, whatever its own case.
    var rc: ir.Report = .init(a);
    const cased = "t\n.subckt s a\nR1 a Mid 1k\nV1 Mid 0 0\n.ends\nX1 a s\nV1 a 0 1\n.op\n.save v(x1.mid) i(X1.v1) v(X1.a)\n.end\n";
    try has(try tr(a, "ngspice", "vacask", cased, &rc), "save v('X1:Mid') i('X1:V1') v('X1:a')\n");
    // What VACASK takes bare, and what only between quotes.
    var r: ir.Report = .init(a);
    const va = try tr(a, "ngspice", "vacask", "t\nR1 1 2a 1k\nR2 2a model 1k\nR3 a! x# 1k\n.end\n", &r);
    try has(va, "R1 (1 '2a') resistor r=1k\n");
    try has(va, "R2 ('2a' 'model') resistor r=1k\n");
    try has(va, "R3 ('a!' 'x#') resistor r=1k\n");
}

test "a condition on the netlist's parameters stays, one on the subcircuit's own does not (conditions global)" {
    // Run in circuit-spice and in ngspice 47: 1.85 mA in both.
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const src =
        \\conditions
        \\.param corner=1
        \\.subckt s a b k=1
        \\.if (corner==1)
        \\R0 a b 10k
        \\.else
        \\R0 a b 20k
        \\.endif
        \\.if (k==1)
        \\R1 a b 1k
        \\.else
        \\R1 a b 2k
        \\.endif
        \\.ends
        \\.subckt t a b k=1
        \\.if (k==1)
        \\R1 a b 1k
        \\.elseif (k==2)
        \\R1 a m 1k
        \\R2 m b 3k
        \\.endif
        \\.ends
        \\V1 a 0 1
        \\X1 a 0 s k=2
        \\X2 a 0 t k=2
        \\X3 a 0 t
        \\.op
        \\.end
    ;
    var r: ir.Report = .init(a);
    const out = try tr(a, "ngspice", "espice", src, &r);
    try has(out, ".if (corner==1)\nR0 a b 10k\n.else\nR0 a b 20k\n.endif\nR1 a b {(k==1) ? (1k) : (2k)}\n.ends s\n");
    try has(out, ".subckt t__1 a b k=1\nR1 a m 1k\nR2 m b 3k\n.ends t__1\n");
    try has(out, "X2 a 0 t__1 k=2\nX3 a 0 t\n");
    try reported(&r, .info, "subckt 't': espice takes no condition on a subcircuit's own parameters, so the subcircuit is written once");
    try clean(&r);
    // In its own dialect a block is written as it was, and the program says what it does not take.
    var r2: ir.Report = .init(a);
    try has(try tr(a, "espice", "espice", src, &r2), ".if (k==1)\nR1 a b 1k\n.elseif (k==2)\n");
    // A block that is no choice and no subcircuit of its own (a model in it) is an error with the reason.
    var r3: ir.Report = .init(a);
    _ = try tr(a, "ngspice", "espice", "t\n.subckt s a b k=1\n.if (k==1)\n.model d1 d\n.else\n.model d1 d is=1e-15\n.endif\nD1 a b d1\n.ends\nX1 a 0 s\n.end\n", &r3);
    try reported(&r3, .@"error", "ESpice decides an .if once for the whole netlist");
}
