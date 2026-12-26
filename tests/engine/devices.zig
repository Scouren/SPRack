const std = @import("std");
const sprack = @import("sprack");
const testing = std.testing;
const ir = sprack.ir;
const schema = sprack.schema;
const Arena = std.heap.ArenaAllocator;
const helpers = @import("helpers.zig");
const dialects = helpers.dialects;
const sample = helpers.sample;
const readAs = helpers.readAs;
const writeAs = helpers.writeAs;
const has = helpers.has;
const reported = helpers.reported;
const clean = helpers.clean;
const tr = helpers.tr;
const tinyGrammar = helpers.tinyGrammar;
const countKind = helpers.countKind;

test "hand-written samples parse completely" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    for (dialects) |d| {
        var report: ir.Report = .init(a);
        const nl = try readAs(a, d, sample(d), &report);
        errdefer std.debug.print("dialect {s}\n", .{d});
        try testing.expectEqualStrings("Core test circuit", nl.title);
        try testing.expectEqual(0, countKind(nl, .@"opaque"));
        try testing.expectEqual(0, report.items.items.len);
        try testing.expectEqual(1, countKind(nl, .subckt));
        if (std.mem.eql(u8, d, "cdl")) continue;
        try testing.expectEqual(1, countKind(nl, .tran));
        try testing.expectEqual(1, countKind(nl, .dc));
    }
}

test "nothing is dropped: a value with no place in the target is an error" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();

    var r1: ir.Report = .init(a);
    const va = try tr(a, "ngspice", "vacask", "t\n.tran 1n 100n 5n 0.5n uic\n.end\n", &r1);
    try has(va, "analysis tran1 tran step=1n stop=100n start=5n maxstep=0.5n icmode=\"uic\"\n");
    // VACASK records from start= on (docs/cmd-analysis-tran.md:34).
    try has(va, "start=5n");
    try testing.expect(!r1.contains(.@"error", "tran.start"));

    // HSPICE's step cap is .OPTION DELMAX; a fourth .TRAN number is nothing
    // to it (y1).
    var r2: ir.Report = .init(a);
    const hs = try tr(a, "ngspice", "hspice", "t\n.tran 1n 100n 5n 0.5n uic\n.end\n", &r2);
    try has(hs, ".option abstol=1p vntol=1u tnom=27 delmax=0.5n\n.tran 1n 100n start=5n uic\n");
    try reported(&r2, .info, "tran.maxstep is written as options.delmax, which reads back there");
    try testing.expectEqual(0, r2.count(.@"error"));

    // Spectre can say all of it, with a caveat about what UIC means.
    var r3: ir.Report = .init(a);
    const sp = try tr(a, "ngspice", "spectre", "t\n.tran 1n 100n 5n 0.5n uic\n.end\n", &r3);
    try has(sp, "tran1 tran step=1n stop=100n start=5n maxstep=0.5n skipdc=yes\n");
    try reported(&r3, .warning, "tran.skip_dc: skipdc=yes skips the DC solve");
    try clean(&r3);
}

test "small forms a target has: print all and .plot into Xyce, HB harmonics, maxord into Spectre" {
    // Issue 44.
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const src = "t\nV1 in 0 1\nR1 in out 1k\nR2 out 0 1k\n.tran 1u 2u\n.print tran all\n.plot tran v(out)\n.options method=gear maxord=1\n.end\n";
    var r1: ir.Report = .init(a);
    const xy = try tr(a, "ngspice", "xyce", src, &r1);
    try has(xy, ".print tran v(*)\n.print tran v(out)\n");
    try reported(&r1, .warning, "print.style: Xyce has no .plot; the signals are printed instead");
    try clean(&r1);
    var r2: ir.Report = .init(a);
    try has(try tr(a, "ngspice", "spectre", src, &r2), "tran1 tran step=1u stop=2u method=euler\n");
    try reported(&r2, .info, "options.maxord = 1 is backward Euler: spectre has no maximum order, so it is written as the method euler");
    var r3: ir.Report = .init(a);
    _ = try tr(a, "ngspice", "spectre", "t\nV1 a 0 1\nR1 a 0 1k\n.options method=gear maxord=4\n.tran 1u 2u\n.end\n", &r3);
    try reported(&r3, .info, "options.maxord = 4 is not written: spectre has no maximum order");
    try testing.expectEqual(0, r3.count(.@"error"));
    var r4: ir.Report = .init(a);
    try has(try tr(a, "hspice", "xyce", "t\nV1 a 0 1\nR1 a 0 1k\n.hb tones=1k nharms=2\n.end\n", &r4), ".hb 1k\n.options hbint numfreq=2\n");
    try clean(&r4);
}

test "names: prefix letters and case" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();

    // Spectre names carry no type letter; SPICE needs one.
    var r1: ir.Report = .init(a);
    const ng = try tr(a, "spectre", "ngspice",
        \\// t
        \\load (out 0) resistor r=50
        \\bias (vdd 0) vsource dc=1.8
        \\amp (in out) opamp gain=10
        \\I0 (in out) opamp gain=10
    , &r1);
    try has(ng, "rload out 0 50\n");
    try has(ng, "vbias vdd 0 dc 1.8\n");
    try has(ng, "xamp in out opamp gain=10\n");
    try has(ng, "XI0 in out opamp gain=10\n");
    try reported(&r1, .info, "renamed 'load' to 'rload'");
    try clean(&r1);

    // Two names that differ only by case cannot both exist in SPICE.
    var r2: ir.Report = .init(a);
    _ = try tr(a, "spectre", "ngspice",
        \\// t
        \\r1 (Vdd 0) resistor r=1k
        \\r2 (vdd 0) resistor r=1k
    , &r2);
    try reported(&r2, .@"error", "'Vdd' and 'vdd' are different names in the source but the same name in ngspice");

    // Spectre to VACASK keeps both: both are case sensitive.
    var r3: ir.Report = .init(a);
    _ = try tr(a, "spectre", "vacask", "// t\nr1 (Vdd 0) resistor r=1k\nr2 (vdd 0) resistor r=1k\n", &r3);
    try clean(&r3);
}

test "an ADE-style Spectre netlist" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var report: ir.Report = .init(a);
    const ng = try tr(a, "spectre", "ngspice",
        \\// Generated for: spectre
        \\simulator lang=spectre
        \\global 0 vdd!
        \\include "models/tt.scs" section=tt
        \\model nch bsim4 type=n version=4.8
        \\subckt cs_amp (in out)
        \\parameters w=2u l=180n
        \\    M0 (out in 0 0) nch w=w l=l m=2
        \\ends cs_amp
        \\I0 (in out) cs_amp w=4u
        \\V0 (vdd! 0) vsource dc=1.8 type=dc
        \\V1 (in 0) vsource dc=0.6 mag=1 type=sine ampl=1m freq=1M
        \\simulatorOptions options reltol=1e-3 temp=27 tnom=27
        \\dcOp dc
        \\ac ac start=1k stop=1G dec=20
        \\tran tran stop=5u
        \\save out in
    , &report);
    const want = [_][]const u8{
        ".global vdd!\n",
        ".lib \"models/tt.scs\" tt\n",
        ".model nch nmos level=14 version=4.8\n",
        // The transistor is recognised through its model and gets no X.
        "M0 out in 0 0 nch w={w} l={l} m=2\n",
        // A subcircuit call named I0 would be a current source in SPICE.
        "XI0 in out cs_amp w=4u\n",
        "V0 vdd! 0 dc 1.8\n",
        "V1 in 0 dc 0.6 ac 1 sin(0.6 1m 1meg)\n",
        ".options temp=27 reltol=1m tnom=27\n",
        // Analyses named after their own type, as ADE writes them.
        ".op\n",
        ".ac dec 20 1k 1g\n",
        ".tran {5u/1000} 5u\n",
        ".save v(out) v(in)\n",
    };
    for (want) |w| try has(ng, w);
    try clean(&report);
    try reported(&report, .warning, "\"models/tt.scs\" is still spectre syntax");
    try reported(&report, .info, "renamed 'I0' to 'XI0'");
    try reported(&report, .warning, "ngspice needs 'sinedc' but the source gave none; wrote 0.6");
}

test "things that would otherwise change meaning without a word" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    // A bare name after the nodes is a model in ngspice and a parameter in HSPICE.
    var r1: ir.Report = .init(a);
    _ = try tr(a, "ngspice", "hspice", "t\nR1 a 0 rv\n.end\n", &r1);
    try reported(&r1, .warning, "'rv' on R1 names no model declared here; it is written as the value, a parameter of that name");

    // A diode line on a transistor model.
    var r3: ir.Report = .init(a);
    _ = try tr(a, "ngspice", "spectre", "t\nD1 a 0 qm\n.model qm npn\n.end\n", &r3);
    try reported(&r3, .warning, "'D1' is a diode but its model 'qm' is declared as a bjt model");

    // Parentheses added to protect blanks are not part of the expression.
    var r4: ir.Report = .init(a);
    const nl = try readAs(a, "ngspice", "t\nR1 a 0 '10 - 3'\n.end\n", &r4);
    const sp = try writeAs(a, "spectre", &nl, &r4);
    try has(sp, "R1 (a 0) resistor r=(10 - 3)\n");
    const back = try readAs(a, "spectre", sp, &r4);
    try testing.expect(ir.sameCircuit(&nl, &back));

    // Braces are not expressions in HSPICE: flagged, never reinterpreted.
    var r5: ir.Report = .init(a);
    _ = try readAs(a, "hspice", "t\nX1 a b sub w={wn}\n.end\n", &r5);
    try reported(&r5, .warning, "not a number, a name or a delimited expression in hspice");
}

test "a VACASK deck the way upstream writes them" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var report: ir.Report = .init(a);
    const ng = try tr(a, "vacask", "ngspice",
        \\Full-wave rectifier
        \\load "spice/resistor.osdi"
        \\model r sp_resistor
        \\model vsource vsource
        \\model dx sp_diode ( is=76.9p rs=42.0m /* tt=4.32u */ n=1.45 )
        \\vs (inp inn) vsource dc=0 type="sine" sinedc=0.0 ampl=20 freq=50.0
        \\d1 (inp outp) dx
        \\rl (outp 0) r r=1k
        \\control
        \\  options tran_method="gear2"
        \\  analysis tran1 tran step=1u stop=1 maxstep=1u
        \\endc
    , &report);
    try has(ng, ".model dx d is=76.9p rs=42.0m n=1.45\n");
    try has(ng, "* tt=4.32u\n");
    try has(ng, "vs inp inn dc 0 sin(0.0 20 50.0)\n");
    try has(ng, "d1 inp outp dx\n");
    try has(ng, "rl outp 0 1k r\n");
    try has(ng, ".options method=gear\n");
    try has(ng, ".tran 1u 1 0 1u\n");
    try clean(&report);
}

test "repeated groups: list slots in lockstep, with a separator" {
    const g = tinyGrammar(
        \\dialect tiny
        \\lexer
        \\  title yes
        \\  scale k=3
        \\end
        \\rule hb = ".hb" ( "f" freqs "h" harms )+"and"
    );
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var report: ir.Report = .init(a);
    const nl = try sprack.read(a, &g, "t\n.hb f 1k h 3 and f 2k h 5\n.hb f 1k h 3 and\n", &report);
    try testing.expectEqual(2, nl.stmts.len);
    const hb = nl.stmts[0];
    try testing.expectEqual(schema.Kind.hb, hb.kind);
    try testing.expectEqual(2, hb.get("freqs").list.len);
    try testing.expectEqual(5, hb.get("harms").list[1].num.toFloat());
    // A separator with nothing after it is not a pass.
    try testing.expectEqual(schema.Kind.@"opaque", nl.stmts[1].kind);
    var aw: std.Io.Writer.Allocating = .init(a);
    try sprack.write(a, &g, &aw.writer, &nl, &report);
    try has(aw.written(), ".hb f 1k h 3 and f 2k h 5\n");

    // HSPICE `.hb tones=f1 f2 ... nharms=h1 h2 ...`, both ways.
    var r2: ir.Report = .init(a);
    const src = "t\n.hb tones=1k 1.3k nharms=7 7 intmodmax=7\n.end\n";
    const xy = try tr(a, "hspice", "xyce", src, &r2);
    try has(xy, ".hb 1k 1.3k\n");
    var r3: ir.Report = .init(a);
    try has(try tr(a, "hspice", "hspice", src, &r3), ".hb tones=1k 1.3k nharms=7 7 intmodmax=7\n");
    try clean(&r3);
    try has(try tr(a, "xyce", "hspice", "t\n.hb 1k 2k\n.end\n", &r3), ".hb tones=1k 2k\n");
}

test "LTspice 26.0.2, what running it showed" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    // Into LTspice: its defaults are 27 degrees and are not written; a pulse
    // gets the four values it needs; round, a quoted library path, Zo, .print
    // and the measure forms are its own.
    var r1: ir.Report = .init(a);
    const lt = try tr(a, "ngspice", "ltspice",
        \\t
        \\V1 a 0 pulse(0 1 1m)
        \\R1 a 0 1k
        \\T1 a 0 b 0 z0=50 td=1n
        \\R2 b 0 50
        \\.param x=2 c=0
        \\.param q={nint(2.5) + -x**2 + pwr(x,2)} w={x > 1 && !c} v={5 % 3}
        \\.lib 'f.lib' tt
        \\.print tran v(a)
        \\.meas tran m1 find v(a) at=1m
        \\.meas tran m2 param='m1*2'
        \\.tran 10u 6m
        \\.end
        \\
    , &r1);
    try testing.expectEqualStrings(
        \\t
        \\V1 a 0 pulse(0 1 1m 10u 10u 6m)
        \\R1 a 0 1k
        \\T1 a 0 b 0 zo=50 td=1n
        \\R2 b 0 50
        \\.param x=2 c=0
        \\.param q={round(2.5) + x**(-2) + pwr(x,2)} w={x > 1 & !c} v={5 % 3}
        \\.lib "f.lib" tt
        \\.print tran v(a)
        \\.meas tran m1 find v(a) at=1m
        \\.meas tran m2 param={m1*2}
        \\.tran 10u 6m
        \\.end
        \\
    , lt);
    try clean(&r1);
    try reported(&r1, .warning, "vsource.width is not given: ngspice means the tran.stop by that, and ltspice needs it said; wrote 6m");
    try reported(&r1, .warning, "nint in ltspice: halves round away from zero");
    // A minus binds before a power there, and & and | are one level: both
    // are in the parentheses, not in the report.
    var r9: ir.Report = .init(a);
    const bound = "t\n.param x=2 q='-x**2' w='x>1 || x>2 && x>3'\n.end\n";
    try has(try tr(a, "hspice", "ltspice", bound, &r9), ".param x=2 q={-(x**2)} w={x>1 | (x>2 & x>3)}\n");
    var r10: ir.Report = .init(a);
    try has(try tr(a, "ltspice", "hspice", "t\n.param x=2 q={-x**2} w={x>1 | x>2 & x>3}\n.end\n", &r10), ".param x=2 q='(-x)**2' w='(x>1 || x>2) && x>3'\n");
    try reported(&r1, .warning, "print.style: LTspice reads the line and prints nothing");
    // What it refuses or means otherwise is an error: a sine without a
    // frequency, the frequency variable, .probe.
    var r2: ir.Report = .init(a);
    const no = try tr(a, "ngspice", "ltspice", "t\nV1 a 0 sin(0 1)\nR1 a 0 1k\nB1 b 0 V=hertz*v(a)\nR2 b 0 1k\n.probe v(a)\n.tran 1u 1m\n.end\n", &r2);
    try has(no, "V1 a 0 sine(0 1 1k)\n");
    try reported(&r2, .warning, "vsource.freq is not given: ngspice means 1 / tran.stop by that");
    try reported(&r2, .@"error", "variable 'hertz' has no spelling in ltspice");
    try reported(&r2, .@"error", "no ltspice form of this statement can say style = probe");
    // Out of LTspice: expressions after `=` with blanks in them, Z0, one
    // number after .tran. A zero rise time is a tenth of the width there.
    var r3: ir.Report = .init(a);
    const ng = try tr(a, "ltspice", "ngspice", "t\nV1 a 0 1\nR1 a 0 1k\nB1 c 0 V=v(a) * 2 + 1\nR2 c 0 1k\n.param s = 2 * 3 t = 5\nT1 a 0 b 0 Z0=75 Td=1n\nR3 b 0 75\nE1 d 0 value={2*v(a)}\nR4 d 0 1k\n.tran 1m\n.end\n", &r3);
    try has(ng, "B1 c 0 v={v(a) * 2 + 1}\n");
    try has(ng, ".param s={2 * 3} t=5\n");
    try has(ng, "T1 a 0 b 0 z0=75 td=1n\n");
    try has(ng, "E1 d 0 vol={2*v(a)}\n");
    try has(ng, ".tran {1m/1000} 1m\n");
    try clean(&r3);
    var r4: ir.Report = .init(a);
    _ = try tr(a, "ltspice", "ngspice", "t\nV1 a 0 pulse(0 1 0 0 0 1m 2m)\nR1 a 0 1k\n.tran 1u 4m\n.end\n", &r4);
    try reported(&r4, .@"error", "vsource.rise is 0: LTspice takes a tenth of the pulse width");
    // Topologies: parallel voltage sources stop it, a current source into
    // a floating node is its error, the rest it solves in its own way.
    var r5: ir.Report = .init(a);
    _ = try tr(a, "ngspice", "ltspice", "t\nV1 a 0 1\nV2 a 0 1\nL1 a 0 1m\nC1 a b 1n\nC2 b 0 1n\nI1 0 c 1m\nC3 c 0 1n\nL2 a d 1m\nL3 a d 1m\nR1 d 0 1k\n.op\n.end\n", &r5);
    try reported(&r5, .@"error", "LTspice stops on voltage sources in parallel");
    try reported(&r5, .@"error", "node 'c' has no DC path to ground");
    try reported(&r5, .warning, "node 'b' has no DC path to ground");
    try reported(&r5, .warning, "V1, L1 form a loop of voltage sources and inductors");
    try reported(&r5, .warning, "L2, L3 form a loop of inductors");
}

test "forms ngspice and Xyce reject when they load the netlist" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const src =
        \\t
        \\.func g(x, y) {x+y}
        \\D1 a 0 dm 2 pj=1m
        \\.model n3 nmos level=49 version=3.3.0
        \\.end
    ;
    for ([_][]const u8{ "ngspice", "xyce" }) |to| {
        var r: ir.Report = .init(a);
        const out = try tr(a, "ngspice", to, src, &r);
        // `g(x y)`: ngspice and Xyce both refuse a .func without commas.
        try has(out, ".func g(x,y) {x+y}\n");
        // `D1 a 0 dm 2`: ngspice 45 takes the bare area for a thermal node's model.
        try has(out, "D1 a 0 dm area=2 pj=1m\n");
        // `{3.3.0}` is not an expression.
        try has(out, "version=3.3.0\n");
    }
    // Xyce's .noise parser handles only V(out); SIN needs its frequency.
    var r1: ir.Report = .init(a);
    _ = try tr(a, "ngspice", "xyce", "t\nV1 a 0 1 ac 1\n.noise v(a,b) V1 dec 3 10 10k\n.end\n", &r1);
    try testing.expect(r1.hasErrors());
    var r2: ir.Report = .init(a);
    try has(try tr(a, "ngspice", "xyce", "t\nV1 a 0 SIN(0 1)\n.tran 10n 1u\n.end\n", &r2), "V1 a 0 sin(0 1 1meg)\n");
    try testing.expect(!r2.hasErrors());
}

test "HSPICE coupling written with k=" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var r1: ir.Report = .init(a);
    const kw = try tr(a, "hspice", "spectre", "t\nL1 a 0 1n\nL2 b 0 1n\nK1 L1 L2 k=0.5\n.end\n", &r1);
    var r2: ir.Report = .init(a);
    const pos = try tr(a, "hspice", "spectre", "t\nL1 a 0 1n\nL2 b 0 1n\nK1 L1 L2 0.5\n.end\n", &r2);
    try testing.expectEqual(0, r1.countCode(.untranslated));
    try testing.expectEqualStrings(pos, kw);
}

test "ngspice .func with several arguments needs commas" {
    // gap: ngspice grammar (xyce's has the same rule, not checked): `args*`
    // writes `.func sq(a b) {...}`, which ngspice 45 rejects ("failed to
    // parse .func"); `.func sq(a, b)` loads.
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var report: ir.Report = .init(a);
    const ng = try tr(a, "hspice", "ngspice", "t\n.param sq(a,b)='(a+b)**2'\n.end\n", &report);
    try has(ng, ".func sq(a,b) {(a+b)**2}");
}

test "Spectre: insensitive=yes from a source that folds case, kept from Spectre" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const folded = "simulator lang=spectre insensitive=yes\nglobal 0\n";
    var r1: ir.Report = .init(a);
    try has(try tr(a, "ngspice", "spectre", "t\nV1 IN 0 1\nr1 in 0 1k\n.end\n", &r1), "// t\n" ++ folded ++ "V1 (IN 0) vsource dc=1\nr1 (IN 0) resistor r=1k\n");
    try clean(&r1);
    // Spectre to Spectre: the header the source had, first line or a later switch.
    var r2: ir.Report = .init(a);
    try has(try tr(a, "spectre", "spectre", "// t\nsimulator lang=spectre\nr1 (a 0) resistor r=1k\n", &r2), "// t\nsimulator lang=spectre\nglobal 0\nr1");
    var r3: ir.Report = .init(a);
    const ins = "// t\nsimulator lang=spectre insensitive=yes\nr1 (a 0) resistor r=1k\n";
    try has(try tr(a, "spectre", "spectre", ins, &r3), "// t\n" ++ folded ++ "r1 (a 0) resistor r=1k\n");
    try clean(&r3);
    var r4: ir.Report = .init(a);
    try has(try tr(a, "spectre", "spectre", "// t\nsimulator lang=spectre\nr1 (a 0) resistor r=1k\nsimulator lang=spectre insensitive=yes\nr2 (a 0) resistor r=1k\n", &r4), "// t\n" ++ folded ++ "r1 (a 0) resistor r=1k\nr2 (a 0) resistor r=1k\n");
    // Folding merges names the source kept apart.
    var r5: ir.Report = .init(a);
    _ = try tr(a, "spectre", "spectre", "// t\nsimulator lang=spectre\nr1 (a 0) resistor r=1k\nsimulator lang=spectre insensitive=yes\nR1 (b 0) resistor r=1k\n", &r5);
    try reported(&r5, .@"error", "'r1' and 'R1' are different names in the source but the same name in spectre");
    // Nothing of it reaches a SPICE dialect, which folds case anyway.
    var r6: ir.Report = .init(a);
    try has(try tr(a, "spectre", "ngspice", ins, &r6), "t\nr1 a 0 1k\n.end\n");
    try clean(&r6);
    // The reader records it; the JSON form carries it as `folds_case`.
    var r7: ir.Report = .init(a);
    const nl = try sprack.read(a, sprack.find("spectre").?, ins, &r7);
    try testing.expect(nl.folds_case);
}

test "the spelling table holds names only: a keyword DC does not respell a node dc" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var r: ir.Report = .init(a);
    const sp = try tr(a, "ngspice", "spectre", "t\nV1 a 0 DC 1\nR1 a dc 1k\nR2 dc Out 1k\nC1 out 0 1p W=1\n.save v(OUT)\n.end\n", &r);
    try has(sp, "R1 (a dc) resistor r=1k\n");
    // A name is still spelled the way it is first capitalised, everywhere.
    try has(sp, "C1 (Out 0) capacitor c=1p");
    try has(sp, "R2 (dc Out) resistor r=1k\n");
}

test "VACASK capacitor: ic= is a DC source in series, q= a behavioural source of ddt(q)" {
    // both measured in ngspice 45 and VACASK b2c1551.
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    // In a subcircuit, and in a branch of a conditional block (IHP's twelve).
    const sub =
        \\t
        \\.subckt cic a b
        \\C1 a b 1n ic=0.5
        \\.ends
        \\.subckt cc a b s=0
        \\.if (s == 0)
        \\C2 a b 1p ic=0.1
        \\.else
        \\C2 a b 2p ic=0.2
        \\.endif
        \\.ends
        \\V1 in 0 1
        \\R1 in b 1k
        \\X1 b 0 cic
        \\X2 b 0 cc
        \\.tran 1n 50n uic
        \\.end
    ;
    var r1: ir.Report = .init(a);
    const va = try tr(a, "ngspice", "vacask", sub, &r1);
    try has(va, "C1 (a C1__ic) capacitor c=1n\nVC1__ic (C1__ic b) vsource dc=0.5\n");
    try has(va, "C2 (a C2__ic) capacitor c=1p\nVC2__ic (C2__ic b) vsource dc=0.1\n");
    try has(va, "model vsource vsource\n");
    try reported(&r1, .info, "capacitor 'C1': vacask's capacitor takes no initial voltage (ic=0.5); it is written to node C1__ic");
    try clean(&r1);
    // Read whole and as a stream: the same.
    var outs: [2][]const u8 = undefined;
    for ([_]bool{ true, false }, 0..) |whole, i| {
        var r: ir.Report = .init(a);
        var aw: std.Io.Writer.Allocating = .init(a);
        _ = try sprack.stream.translate(a, sprack.find("ngspice").?, sprack.find("vacask").?, sub, &aw.writer, &r, &sprack.caps, .{ .whole = whole });
        outs[i] = aw.written();
    }
    try testing.expectEqualStrings(outs[0], outs[1]);
    // An .ic on one of its nodes: ngspice takes the capacitor's, the series
    // source would add the two.
    var r2: ir.Report = .init(a);
    _ = try tr(a, "ngspice", "vacask", "t\nV1 in 0 1\nR1 in b 1k\nC1 b 0 1n ic=0.5\n.ic v(b)=0.2\n.tran 1n 50n uic\n.end\n", &r2);
    try reported(&r2, .@"error", "capacitor 'C1': ic=0.5, and an .ic sets node b too");
    // Inside a subcircuit only a hierarchical name ending in the node counts.
    var r3: ir.Report = .init(a);
    _ = try tr(a, "ngspice", "vacask", "t\n.subckt cic a b\nC1 a b 1n ic=0.5\n.ends\nX1 b 0 cic\nV1 b 0 1\n.ic v(x1.a)=0.2 v(b)=1\n.tran 1n 50n uic\n.end\n", &r3);
    try reported(&r3, .@"error", "capacitor 'C1': ic=0.5, and an .ic sets node a too");
    try testing.expectEqual(1, r3.count(.@"error"));
    // A charge: the current is its time derivative, times m.
    var r4: ir.Report = .init(a);
    const q = try tr(a, "ngspice", "vacask", "t\nV1 a 0 1\nR1 a b 100k\nCg b 0 q='1p*v(b)+min(v(b),0)*1f' m=2\n.tran 1n 300n\n.end\n", &r4);
    try has(q, "cg (b 0) i=2*ddt(1p*v(b)+min(v(b),0)*1f)\n");
    try reported(&r4, .info, "capacitor 'Cg': vacask's capacitor takes no charge (q=)");
    try clean(&r4);
    // ngspice has no such restriction: its own capacitor, and ddt read back.
    var r5: ir.Report = .init(a);
    try has(try tr(a, "vacask", "ngspice", q, &r5), "bcg b 0 i={2*ddt(1p*v(b)+min(v(b),0)*1f)}\n");
    // HSPICE has no ddt.
    var r6: ir.Report = .init(a);
    _ = try tr(a, "ngspice", "hspice", "t\nB1 a 0 i='ddt(1p*v(a))'\nR1 a 0 1k\n.end\n", &r6);
    try reported(&r6, .@"error", "function 'ddt' has no spelling in hspice");
}

test "Spectre capacitor: q= is an error, not written" {
    // the Components Reference (23.1) lists no
    // charge among the capacitor's instance parameters; not run in Spectre.
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var r: ir.Report = .init(a);
    const out = try tr(a, "ngspice", "spectre", "t\nV1 a 0 1\nR1 a b 100k\nCg b 0 q='1p*v(b)'\n.tran 1n 300n\n.end\n", &r);
    try testing.expect(std.mem.indexOf(u8, out, "q=") == null);
    try reported(&r, .@"error", "capacitor: 'q=1e-12*v(b)' has no spelling in spectre");
}

test "HSPICE's floor resistance and Xyce's inductor multiplier are said" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var r: ir.Report = .init(a);
    try has(try tr(a, "ngspice", "hspice", "t\n.model rm r rsh=1k narrow=1u\nR1 a 0 rm l=11u w=2u\nV1 a 0 1\n.op\n.end\n", &r), ".model rm r rsh=1k dw=1u\n");
    try reported(&r, .warning, "model 'rm': narrow: where W - 2 DW is 0, HSPICE takes a floor resistance");
    // Within one dialect nothing crosses.
    var r1: ir.Report = .init(a);
    _ = try tr(a, "hspice", "hspice", "t\n.model rm r rsh=1k dw=1u\nR1 a 0 rm l=11u w=2u\nV1 a 0 1\n.op\n.end\n", &r1);
    try testing.expect(!r1.contains(.warning, "floor resistance"));
    const xy = "t\nL1 a 0 1m lmod\n.model lmod ind l=3 tc1=0.01\nI1 0 a ac 1\n.ac lin 1 159 159\n.end\n";
    var r2: ir.Report = .init(a);
    try has(try tr(a, "xyce", "ngspice", xy, &r2), ".model lmod l tc1=0.01\n");
    try reported(&r2, .@"error", "Xyce's inductor card L multiplies the line's inductance");
    var r3: ir.Report = .init(a);
    try has(try tr(a, "xyce", "xyce", xy, &r3), ".model lmod l l=3 tc1=0.01\n");
}

test "a netlist says what the files it names declare" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var report: ir.Report = .init(a);
    // What a library declares, as its project's catalogue lists it.
    const lib = try sprack.json.parseNetlist(a,
        \\{"stmts":[{"kind":"model","name":"Rmod","family":"resistor"},{"kind":"func","name":"twice","args":["x"],"body":"2*x"},
        \\ {"kind":"subckt","name":"cell","ports":["a"],"body":[{"kind":"model","name":"nch.1","family":"bsim4"}]}]}
    , &report);
    var env: ir.Env = .{};
    try env.absorb(a, lib.stmts);
    var listed: std.Io.Writer.Allocating = .init(a);
    try sprack.json.writeEnv(&listed.writer, &env);

    // A netlist of its own that uses them, written for HSPICE with and without.
    for ([_][]const u8{ "", listed.written() }) |e| {
        const text = try std.fmt.allocPrint(a,
            \\{{"stmts":[{{"kind":"resistor","name":"R1","pos":"a","neg":0,"master":"rmod","params":{{"w":"1u"}}}},
            \\ {{"kind":"resistor","name":"R2","pos":"a","neg":0,"master":"nowhere","params":{{"w":"1u"}}}},
            \\ {{"kind":"vsource","name":"V1","pos":"a","neg":0,"dc":{{"expr":"twice(1)"}}}}]{s}{s}}}
        , .{ if (e.len > 0) ",\"env\":" else "", e });
        var r: ir.Report = .init(a);
        const nl = try sprack.json.parseNetlist(a, text, &r);
        if (nl.env) |back| {
            // Nothing is lost on the way.
            var again: std.Io.Writer.Allocating = .init(a);
            try sprack.json.writeEnv(&again.writer, back);
            try testing.expectEqualStrings(listed.written(), again.written());
        }
        var aw: std.Io.Writer.Allocating = .init(a);
        try sprack.write(a, sprack.find("hspice").?, &aw.writer, &nl, &r);
        try testing.expect(r.contains(.warning, "'nowhere' on R2 is a model name in sprack, but no model of that name is declared here"));
        try testing.expectEqual(e.len == 0, r.contains(.warning, "'rmod' on R1"));
        try testing.expectEqual(e.len == 0, r.contains(.@"error", "function 'twice' has no spelling in hspice"));
    }
}

test "a unit after a value is ignored, in any script: 15kΩ is 15k" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var report: ir.Report = .init(a);
    // ngspice 45 solves R1 a b 15kΩ as 15k: v(b) = 2.439024e-02 with 375Ω
    // to ground, as with 15k and 375.
    const out = try tr(a, "ngspice", "spectre", "t\nV1 a 0 1\nR1 a b 15kΩ\nR2 b 0 375Ω\n.op\n.end\n", &report);
    try has(out, "R1 (a b) resistor r=15k\n");
    try has(out, "R2 (b 0) resistor r=375\n");
    try testing.expectEqual(0, report.count(.@"error"));
}

test "a value that reads the circuit, for a simulator whose resistor is constant" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const deck = "t\nR1 a b r='1k*(1+v(a,b))' tc1=1m m=2 dtemp=5\nC1 a b c='1p*(1+v(a))'\nR2 a b r='1k*2' tc1=1m\n.end\n";
    var r: ir.Report = .init(a);
    const va = try tr(a, "ngspice", "vacask", deck, &r);
    // Run: v / r, times 1 + tc1 dT + tc2 dT^2, and c dv/dt.
    try has(va, "i=(2*v(a,b)/(((1k*(1+v(a,b)))*(1+1m*($temp-$tnom+5)+0*($temp-$tnom+5)**2))");
    try has(va, "i=1*(1p*(1+v(a)))*(1+0*($temp-$tnom+0)+0*($temp-$tnom+0)**2)*ddt(v(a,b))\n");
    try has(va, "R2 (a b) resistor r=1k*2 tc1=1m\n");
    try reported(&r, .info, "one that reads the circuit is written as a behavioural source");
    // A resistor that follows the circuit is one elsewhere.
    try has(try tr(a, "ngspice", "xyce", deck, &r), "R1 a b {1k*(1+v(a,b))}");
}

test "what is said of a device is said where it is an instance of its model" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const deck = "t\n.model q npn is=1e-16\n.model d1 d is=1e-14 ikf=1 jsw=1e-15\n.model d2 d is=1e-14 ikf=1\n" ++
        "Q1 a b 0 q area=0.3\nD1 a 0 d1\nD2 a 0 d2\n.end\n";
    var r: ir.Report = .init(a);
    _ = try tr(a, "ngspice", "vacask", deck, &r);
    try reported(&r, .warning, "bjt.area: ngspice takes the area twice for the base-collector junction, and vacask once");
    // The knee differs only beside a sidewall current.
    try reported(&r, .warning, "model 'd1': ikf: VACASK's diode bends the current of the bottom junction alone");
    for (r.items.items) |d| try testing.expect(std.mem.indexOf(u8, d.msg, "'d2': ikf") == null);
    // Xyce's instance takes no mulu0, and stops on one.
    var x: ir.Report = .init(a);
    const xy = try tr(a, "ngspice", "xyce", "t\n.model n nmos level=54\nM1 d g 0 0 n w=1u l=1u mulu0=1.1 nf=2\n.end\n", &x);
    try has(xy, "M1 d g 0 0 n w=1u l=1u nf=2\n");
    try reported(&x, .@"error", "'mulu0=1.1' has no spelling in xyce");
}

test "a size options.scale does not reach is written with the factor" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const deck = "t\n.option scale=1u\n.param k=0.3\n.model n nmos level=14 version=4.5\n.model n8 nmos level=14 version=4.8\n" ++
        ".model s nmos level=10\n.model c1 c cj=1m\nM1 d g 0 0 n w=1 l=.15 sa=.3 sb='k+.1' ad=2\n" ++
        "M2 d g 0 0 n8 w=1 l=.15 sa=.3\nM3 d g 0 0 s w=2 l=1 ad=4\nC1 d 0 c1 w=2 l=10\n.end\n";
    var r: ir.Report = .init(a);
    const xy = try tr(a, "ngspice", "xyce", deck, &r);
    // ngspice multiplies SA below version 4.6 alone, Xyce never.
    try has(xy, "M1 d g 0 0 n w=1 l=.15 sa=300n sb={(k+.1) * (1u)} ad=2\n");
    try has(xy, "M2 d g 0 0 n8 w=1 l=.15 sa=.3\n");
    try has(xy, "M3 d g 0 0 s w=2u l=1u ad=4p\n");
    try has(xy, "C1 d 0 c1 w=2u l=10u\n");
    // Spectre multiplies all; VACASK writes the device as an instance, once.
    const sp = try tr(a, "ngspice", "spectre", deck, &r);
    try has(sp, "M1 (d g 0 0) n w=1 l=.15 sa=.3 sb=k+.1 ad=2\n");
    try has(sp, "M2 (d g 0 0) n8 w=1 l=.15 sa=300k\n");
    try has(try tr(a, "ngspice", "vacask", deck, &r), "M1 (d g 0 0) n w=1 l=.15 sa=300n");
    // And back.
    try has(try tr(a, "xyce", "ngspice", "t\n.options parser scale=1u\n.model c1 c cj=1m\nC1 d 0 c1 w=2u l=10u\n.end\n", &r), "C1 d 0 c1 w=2 l=10\n");
}

test "a stress effect only one of two simulators has is said, once" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const text = "takes from a diffusion's length";
    // The version, the target, and how often it is said of two devices.
    for ([_]struct { []const u8, []const u8, u32 }{
        .{ "version=4.5", "xyce", 1 },
        .{ "version=4.5", "vacask", 0 },
        .{ "version=4.8", "xyce", 0 },
        .{ "", "vacask", 1 },
    }) |c| {
        var r: ir.Report = .init(a);
        _ = try tr(a, "ngspice", c[1], try a.print("t\n.model n nmos level=14 {s} ku0=-2e-8\n" ++
            "M1 d g 0 0 n w=1u l=1u sa=.3u\nM2 d g 0 0 n w=1u l=1u sa=.3u\nM3 d g 0 0 n w=1u l=1u sb=0 sa=0\n.end\n", .{c[0]}), &r);
        var said: u32 = 0;
        for (r.items.items) |d| said += @intFromBool(std.mem.indexOf(u8, d.msg, text) != null);
        try testing.expectEqual(c[2], said);
    }
}

test "a value that reads the circuit is computed as a behavioural source's" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var r: ir.Report = .init(a);
    // Run: ngspice drops the sign of the base in the first, which is a B
    // source there, and keeps it in the second; Xyce keeps both.
    const out = try tr(a, "ngspice", "xyce", "t\nR1 a 0 r='1k+pow(v(a),3)'\nR2 a 0 r='1k+pow(-2,3)'\n.end\n", &r);
    try has(out, "R1 a 0 {1k+pow(abs(v(a)),3)}\nR2 a 0 {1k+pow(-2,3)}\n");
}

test "a parameter the source's card does not have is left out, with a warning" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var r: ir.Report = .init(a);
    const out = try tr(a, "ngspice", "vacask", "t\n.model r1 r sw_et=0 rsh=100 tc1=1m\nR1 a 0 r1 w=1u l=2u\n.end\n", &r);
    try has(out, "model r1 sp_resistor (rsh=100 tc1=1m)\n");
    try reported(&r, .warning, "model 'r1': sw_et not written: the resistor model of ngspice has no such parameter");
}
