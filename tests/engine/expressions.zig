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
const tinyGrammar = helpers.tinyGrammar;

test "M is milli in SPICE and mega in Spectre" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var report: ir.Report = .init(a);

    const sp = try tr(a, "ngspice", "spectre",
        \\t
        \\R1 a 0 1M
        \\R2 a 0 1MEG
        \\R3 a 0 2.2K
        \\C1 a 0 10pF
        \\C2 a 0 1e-18
        \\.end
    , &report);
    try has(sp, "R1 (a 0) resistor r=1m\n");
    try has(sp, "R2 (a 0) resistor r=1M\n");
    try has(sp, "R3 (a 0) resistor r=2.2k\n");
    try has(sp, "C1 (a 0) capacitor c=10p\n");
    try has(sp, "C2 (a 0) capacitor c=1a\n");

    const ng = try tr(a, "spectre", "ngspice",
        \\// t
        \\r1 (a 0) resistor r=1M
        \\r2 (a 0) resistor r=1m
        \\r3 (a 0) resistor r=3*1M
    , &report);
    try has(ng, "r1 a 0 1meg\n");
    try has(ng, "r2 a 0 1m\n");
    // Inside an expression too.
    try has(ng, "r3 a 0 {3*1meg}\n");

    // Xyce has no atto and no X: fall back to an exponent rather than a wrong suffix.
    const xy = try tr(a, "hspice", "xyce",
        \\t
        \\C1 a 0 1a
        \\R1 a 0 3x
        \\.end
    , &report);
    try has(xy, "C1 a 0 1e-18\n");
    try has(xy, "R1 a 0 3meg\n");
    try clean(&report);
}

test "an analysis the target cannot express is an error naming who can, and why" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var report: ir.Report = .init(a);
    const out = try tr(a, "ngspice", "xyce",
        \\t
        \\R1 in out 1k
        \\.pz in 0 out 0 vol pz
        \\.end
    , &report);
    try testing.expect(report.hasErrors());
    try reported(&report, .@"error", "analysis 'pz' cannot be written for xyce: Xyce has no pole-zero analysis. Dialects that define it: espice, hspice, ngspice, spectre");
    // The rest of the netlist is still produced.
    try has(out, "R1 in out 1k\n");
    try has(out, "* [sprack] not written: analysis 'pz'");

    // Where the grammar simply has no rule, it says that instead.
    // No shipped grammar has such a gap any more; a tiny one does.
    const tiny = tinyGrammar(
        \\dialect tiny
        \\lexer
        \\  title yes
        \\end
        \\rule op = ".op"
    );
    var r2: ir.Report = .init(a);
    const nl = try readAs(a, "ngspice", "t\n.op\n.tran 1n 1u\n.end\n", &r2);
    var aw: std.Io.Writer.Allocating = .init(a);
    try sprack.write(a, &tiny, &aw.writer, &nl, &r2);
    try reported(&r2, .@"error", "analysis 'tran' cannot be written for tiny: tiny.spgrammar defines no rule for it.");
}

test "a name an expression refers to keeps its spelling when its definition is elsewhere" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    // No .param here: VCM, Voff, Vamp, Rval and the subcircuit's Wn are
    // defined in another file, or another block of a Python deck. Spectre
    // is case-sensitive, so `vcm` would be an unknown parameter there.
    const src =
        \\t
        \\VP inp 0 dc {VCM} ac 1
        \\VDD vdd 0 {VDD}
        \\V3 b 0 pulse(0 {VCM} 1n 1n 1n 5n 10n)
        \\V4 c 0 sin({Voff} {Vamp} 1k)
        \\V5 d 0 pwl(0 0 1n {VCM})
        \\R1 a b {2*Rval}
        \\X1 a b sub Wn=1u
        \\X2 a b sub wn=2u
        \\M1 d g 0 0 nch W=1u L=1u
        \\.end
        \\
    ;
    var r: ir.Report = .init(a);
    // Not the same read back: M1's model is declared in no file here, so
    // Spectre's reader cannot tell it from a subcircuit instance
    // (`ir.resolveInstances`), and the report says so.
    const sp = try tr(a, "ngspice", "spectre", src, &r);
    try reported(&r, .warning, "mosfet 'M1': its model 'nch' is declared in no file read; spectre tells a mosfet from a subcircuit instance only by its model");
    for ([_][]const u8{
        "VP (inp 0) vsource dc=VCM mag=1\n",
        // The source VDD, its node vdd and the parameter VDD are three names.
        "VDD (vdd 0) vsource dc=VDD\n",
        "V3 (b 0) vsource type=pulse val0=0 val1=VCM ",
        "V4 (c 0) vsource type=sine sinedc=Voff ampl=Vamp freq=1k\n",
        "V5 (d 0) vsource type=pwl wave=[0 0 1n VCM]\n",
        "R1 (a b) resistor r=2*Rval\n",
        // One spelling for the subcircuit's parameter; a device's are lower case.
        "X1 (a b) sub Wn=1u\n",
        "X2 (a b) sub Wn=2u\n",
        "M1 (d g 0 0) nch w=1u l=1u\n",
    }) |line| try has(sp, line);
}

test "expressions: functions, operators and variables are mapped" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var r1: ir.Report = .init(a);
    const src = "t\n.param a=2 b={a^2 + LOG(a)*Temper}\n.func dbl(x) {2*x}\nR1 n 0 {dbl(b) * 1k}\n.end\n";
    const sp = try tr(a, "ngspice", "spectre", src, &r1);
    // `^` is power in ngspice and exclusive-or in Spectre; log is natural in both.
    try has(sp, "parameters a=2 b=(a**2 + log(a)*temp)\n");
    const xy = try tr(a, "ngspice", "xyce", src, &r1);
    try has(xy, ".param a=2 b={a**2 + ln(a)*temp}\n.func dbl(x) {2*x}\nR1 n 0 {dbl(b) * 1k}\n");
    const hs = try tr(a, "ngspice", "hspice", src, &r1);
    try has(hs, ".param a=2 b='a**2 + log(a)*temper'\n.param dbl(x) = '2*x'\nR1 n 0 'dbl(b) * 1k'\n");

    // Spectre's `^` has no ngspice spelling; a statistical function is a
    // statistics variation in Spectre.
    var r2: ir.Report = .init(a);
    _ = try tr(a, "spectre", "ngspice", "// t\nparameters m=(3 ^ 5)\n", &r2);
    try reported(&r2, .@"error", "operator 'xor' has no spelling in ngspice. Dialects that have it: ltspice, spectre");
    var r3: ir.Report = .init(a);
    const st = try tr(a, "ngspice", "spectre", "t\n.param vth={agauss(0.4, 0.01, 3)}\n.end\n", &r3);
    try clean(&r3);
    try has(st, "parameters vth=0.4\n");
    try has(st, "vary vth dist=gauss std=(0.01)/(3)\n");
    // A function nobody defines is not passed along on trust.
    var r4: ir.Report = .init(a);
    _ = try tr(a, "ngspice", "xyce", "t\n.param q={mystery(2)}\n.end\n", &r4);
    try reported(&r4, .@"error", "function 'mystery' has no spelling in xyce");
}

test "braces inside an expression group as parentheses do" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    // ngspice, Xyce and LTspice read the inner braces as a group; the whole
    // expression was written into the others as it stood.
    const src = "t\n.param vth=1\nB1 c 0 V={if(v(a)>{vth},1,0)}\n.end\n";
    var r: ir.Report = .init(a);
    try has(try tr(a, "xyce", "ngspice", src, &r), "v={ternary_fcn(v(a)>(vth),1,0)}\n");
    try has(try tr(a, "xyce", "spectre", src, &r), "bsource v=((v(a)>(vth) ? 1 : 0))\n");
    try testing.expect(!r.hasErrors());
}

test "Xyce log is base 10 and ^ is exclusive-or" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var r1: ir.Report = .init(a);
    const xy = try tr(a, "ngspice", "xyce", "t\n.param x=2 y={log(x) + x^3}\n.end\n", &r1);
    try has(xy, ".param x=2 y={ln(x) + pow(abs(x),3)}\n");
    try clean(&r1);
    // Xyce's own LOG is decimal, and its `^` has no ngspice spelling.
    var r2: ir.Report = .init(a);
    const ng = try tr(a, "xyce", "ngspice", "t\n.param x=2 y={log(x) + ln(x)}\n.end\n", &r2);
    try has(ng, ".param x=2 y={log10(x) + ln(x)}\n");
    try clean(&r2);
    var r3: ir.Report = .init(a);
    // It is one of truth values, which ngspice can say.
    try has(try tr(a, "xyce", "ngspice", "t\n.param y={1 ^ 0}\n.end\n", &r3), ".param y={(1!=0)!=(0!=0)}\n");
    try clean(&r3);
}

test "VACASK functions, operators and variables" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var r1: ir.Report = .init(a);
    const va = try tr(a, "ngspice", "vacask", "t\n.param p={log(2) + asinh(1) + temper + agauss(1,0.1,3)}\n.end\n", &r1);
    try has(va, "parameters p=(ln(2) + asinh(1) + $temp + agauss(1,0.1,3))\n");
    try clean(&r1);
    // VACASK's log is natural, and its ^ is exclusive-or.
    var r2: ir.Report = .init(a);
    const sp = try tr(a, "vacask", "spectre", "t\nparameters q=log(2)+(3^5)+integer(2.5)\n", &r2);
    try has(sp, "parameters q=log(2)+(3^5)+int(2.5)\n");
    try clean(&r2);
    // VACASK's sgn(0) is 1: not the SPICE function, which is said otherwise.
    var r3: ir.Report = .init(a);
    try has(try tr(a, "ngspice", "vacask", "t\n.param x=0 s={2*sgn(x)}\n.end\n", &r3), "s=2*((x>0)-(x<0))\n");
    try clean(&r3);
    try reported(&r3, .info, "sgn(x) is written (x>0)-(x<0) for vacask");
}

test "Spectre: conditionals, functions, xf, pz, sens, fourier, hb, nested dc, switches" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var report: ir.Report = .init(a);
    const src =
        \\t
        \\V1 in 0 dc 1 ac 1
        \\V2 b 0 dc 0
        \\R1 in out 1k
        \\S1 out 0 in 0 smod on
        \\W1 out 0 V1 wmod
        \\.model smod sw vt=0.5
        \\.model wmod csw it=1m
        \\.func f1(x,y) {x*2+y}
        \\.param a=2
        \\.if (a > 1)
        \\R9 out 0 1k
        \\.elseif (a < 0)
        \\R9 out 0 2k
        \\.else
        \\R9 out 0 3k
        \\.endif
        \\.tf v(out) V1
        \\.sens v(out)
        \\.dc V1 0 1 0.1 V2 0 1 0.5
        \\.tran 1u 1m
        \\.four 1k v(out)
        \\.end
    ;
    const sp = try tr(a, "ngspice", "spectre", src, &report);
    try has(sp, "S1 (out 0 in 0) smod region=on\n");
    try has(sp, "W1 (out 0) wmod probe=V1\n");
    try has(sp, "model wmod iswitch it=1m\n");
    try has(sp, "real f1(real x,real y) {\nreturn (x*2+y)\n}\n");
    try has(sp, "if ((a > 1)) {\nR9 (out 0) resistor r=1k\n} else if ((a < 0)) {\n");
    try has(sp, "} else {\nR9 (out 0) resistor r=3k\n}\n");
    try has(sp, "xf1 (out 0) xf freq=0\n");
    try reported(&report, .warning, "tf.src: xf gives the transfer function from every source");
    try has(sp, "sens1 dc\nsens (out) for (sens1)\n");
    try has(sp, "four1 (out 0) fourier fund=1k\n");
    try testing.expect(!report.hasErrors());

    // Read back: the same circuit, the conditional and the function included.
    var r2: ir.Report = .init(a);
    const back = try tr(a, "spectre", "ngspice", sp, &r2);
    try has(back, ".if (a > 1)\n");
    try has(back, ".elseif (a < 0)\n");
    try has(back, ".sens v(out)\n");
    try has(back, ".dc V1 0 1 0.1 V2 0 1 0.5\n");
    try has(back, ".four 1k v(out)\n");

    // The Fourier analyser watches one signal; two cannot be one instance.
    var r3: ir.Report = .init(a);
    _ = try tr(a, "ngspice", "spectre", "t\n.tran 1u 1m\n.four 1k v(a) v(b)\n.end\n", &r3);
    try testing.expect(r3.hasErrors());

    // hb: frequencies and harmonics as vectors.
    var r4: ir.Report = .init(a);
    try has(try tr(a, "hspice", "spectre", "t\n.hb tones=1k nharms=5\n.end\n", &r4), "hb1 hb fundfreqs=[1k] maxharms=[5]\n");

    // Functions Spectre has under the SPICE names.
    var r5: ir.Report = .init(a);
    const fx = try tr(a, "ngspice", "spectre", "t\n.param p={pwr(a,2)+sgn(b)+nint(c)}\n.end\n", &r5);
    // ngspice's pwr drops the sign in a .param, Spectre's keeps it.
    try has(fx, "pow(a,2)+sgn(b)+nint(c)");
    try testing.expect(!r5.hasErrors());
}

test "an unquoted function call is a value in an HSPICE .param" {
    // gap: hspice reader. `( , )` are blanks in the HSPICE lexer, so a bare
    // call such as agauss(0,1,3) splits and the whole .param is untranslated.
    // Model libraries write Monte Carlo parameters this way.
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var report: ir.Report = .init(a);
    const xy = try tr(a, "hspice", "xyce",
        \\t
        \\.param dvt=agauss(0,1,3) du=aunif(0,1) wr = wmin*max(nf,2)/2
        \\.param xr = aunif('xc/2','xc/2')
        \\.end
    , &report);
    try testing.expectEqual(0, report.countCode(.untranslated));
    try has(xy, "agauss(0,1,3)");
    try has(xy, "wmin*max(nf,2)/2");
}

test "function definitions and values in one HSPICE .param" {
    // gap: hspice reader. A .param holding one function definition is read;
    // several definitions, or a definition next to a plain value, are not.
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var report: ir.Report = .init(a);
    const ng = try tr(a, "hspice", "ngspice",
        \\t
        \\.param
        \\+ sq(x,y)='(x+y)**2'
        \\+ k0 = 1
        \\+ cu(x)='x**3'
        \\.param z='sq(k0,2)+cu(2)'
        \\.end
    , &report);
    try testing.expectEqual(0, report.countCode(.untranslated));
    try has(ng, ".param k0=1");
    try clean(&report);
}

test "a $ comment after a backslash-continued HSPICE expression" {
    // gap: hspice reader. The continued expression is read without the
    // comment; with a trailing `$` comment on its last line the statement
    // is untranslated.
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var report: ir.Report = .init(a);
    const sp = try tr(a, "hspice", "spectre",
        \\t
        \\.param b=1 c=2
        \\.param a='(b == 1 ? c : \\
        \\        (b == 2 ? 3 : 4))' $ note (x), y
        \\.end
    , &report);
    try testing.expectEqual(0, report.countCode(.untranslated));
    try has(sp, "a=((b == 1 ? c : (b == 2 ? 3 : 4)))");
}

test "Spectre user functions" {
    // gap: spectre grammar has no rule for `func` (README, Known limits).
    // Spectre accepts `real f(real a) { return ... }` at top level and inside
    // a subcircuit, where the body may use the subcircuit's parameters
    // (checked with a synthetic deck). A library of model wrappers defines
    // its geometry helpers this way, so without it nothing loads.
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var report: ir.Report = .init(a);
    const sp = try tr(a, "hspice", "spectre",
        \\t
        \\.subckt rr a b w=2
        \\.param f(x)='x*w'
        \\r1 a b 'f(3)'
        \\.ends rr
        \\.end
    , &report);
    // Loads in Spectre with the subcircuit's w (checked: f(3) is 6 ohm).
    try has(sp, "real f(real x) {\nreturn (x*w)\n}\n");
    try clean(&report);
}

test "expression semantics: a choice in the target's form, and what evaluates differently" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    // ngspice ternary_fcn is if() here; HSPICE and Spectre have only ?:.
    var r1: ir.Report = .init(a);
    const hs = try tr(a, "ngspice", "hspice", "t\n.param x=2\n.param p={ternary_fcn(x > 1, 3, 4)}\n.end\n", &r1);
    try has(hs, ".param p='(x > 1 ? 3 : 4)'\n");
    try clean(&r1);
    // LTspice has if() and no ?:.
    var r2: ir.Report = .init(a);
    const lt = try tr(a, "ngspice", "ltspice", "t\n.param x=2\n.param q={x>1 ? 1 : 0}\n.end\n", &r2);
    try has(lt, ".param q={if(x>1, 1, 0)}\n");
    // CDL has neither.
    var r3: ir.Report = .init(a);
    _ = try tr(a, "ngspice", "cdl", "t\n.param q={x>1 ? 1 : 0}\n.end\n", &r3);
    try reported(&r3, .@"error", "operator 'ternary' has no spelling in cdl");
    // Measured differences: ngspice's .param pwr, Xyce's nint, HSPICE's log.
    var r4: ir.Report = .init(a);
    _ = try tr(a, "ngspice", "xyce", "t\n.param p={pwr(x,2)+nint(y)+2**-2**2}\n.end\n", &r4);
    try reported(&r4, .info, "pwr(x, y) in ngspice is pow(abs(x),y), and in xyce it is not");
    try reported(&r4, .warning, "nint in xyce: halves round away from zero");
    try reported(&r4, .warning, "negpow in ngspice");
    var r5: ir.Report = .init(a);
    _ = try tr(a, "spectre", "hspice", "// t\nparameters p=log(x)\n", &r5);
    try reported(&r5, .warning, "ln in hspice: a negative argument gives -ln|x|");
}

test "a function the target lacks is written as what the source means by it (means)" {
    // VACASK has no pwr.
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    // ngspice's .param pwr drops the sign; its B sources keep it.
    var r1: ir.Report = .init(a);
    const va = try tr(a, "ngspice", "vacask", "t\n.param p={pwr(-2,3)}\nR1 a 0 {p*1k}\nB1 b 0 V={pwr(v(a),3)}\nR2 b 0 1k\nV1 a 0 1\n.op\n.end\n", &r1);
    try has(va, "parameters p=pow(abs(-2),3)\n");
    // A behavioural source has no sign(): the sign is a choice there.
    try has(va, "b1 (b 0) v=(v(a)<0 ? -pow(abs(v(a)),3) : pow(abs(v(a)),3))\n");
    try reported(&r1, .info, "expression 'pwr(-2,3)': vacask has no pwr; written as what ngspice means by it, pow(abs(x),y)");
    try testing.expectEqual(0, r1.count(.@"error"));
    // HSPICE keeps the sign everywhere; Xyce's is pow.
    var r2: ir.Report = .init(a);
    try has(try tr(a, "hspice", "vacask", "t\n.param p=pwr(x,2) x=-2\n.end\n", &r2), "p=sign(pow(x,2),x)");
    var r3: ir.Report = .init(a);
    try has(try tr(a, "xyce", "vacask", "t\n.param x=-2\n.param p={pwr(x,2)}\n.end\n", &r3), "p=pow(x,2)");
    // A target that has pwr gets it as it was where it means the same.
    var r4: ir.Report = .init(a);
    try has(try tr(a, "ngspice", "ltspice", "t\n.param p={pwr(-2,3)}\n.end\n", &r4), "pwr(-2,3)");
    try has(try tr(a, "hspice", "spectre", "t\n.param p=pwr(-2,3)\n.end\n", &r4), "pwr(-2,3)");
    try has(try tr(a, "ngspice", "hspice", "t\n.param p={pwr(b,3)}\n.end\n", &r4), "'pow(abs(b),3)'");
}

test "ngspice's power drops the sign of a negative base, and is written so into the others (#78)" {
    // ngspice 45 gives b**2.5 = 4.051 for b=-1.75,
    // (-8)**(1/3) = 2 and 2**3**2 = 64, in .param and B sources alike.
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var r1: ir.Report = .init(a);
    const va = try tr(a, "ngspice", "vacask", "t\n.param b=-1.75 p={2**3**2} q={-b**2} r={1e-3**2} s={f(b)**-1}\nV1 a 0 {b^2.5}\nV4 e 0 {(-8)**(1/3)}\nB1 c 0 V={v(a)**2}\n.op\n.end\n", &r1);
    try has(va, "V1 (a 0) vsource dc=pow(abs(b),2.5)\n");
    // Two whole numbers divide to a whole number in VACASK.
    try has(va, "V4 (e 0) vsource dc=pow(abs(-8),1*1.0/3)\n");
    // From the left, before a unary minus, where VACASK has both otherwise;
    // an even power or a base with no sign is no power of ngspice's own.
    try has(va, "b1 (c 0) v=v(a)**2\n");
    try has(va, "p=(2**3)**2 q=-(b**2) r=1m**2 s=pow(abs(f(b)),-1)");
    try reported(&r1, .info, "x ** y in ngspice is pow(abs(x),y), and in vacask it is not");
    // Written as what it means, the operator is no caveat.
    try testing.expect(!r1.contains(.warning, "pow in ngspice"));
    // A minus after another operator is a number's sign, or the exponent's.
    var r2: ir.Report = .init(a);
    const signs = "t\n.param x=3 p={1+-2**2} q={1--2**3} r={2*-x**2} s={x>1?-2**2:0} t={1+-2*3} u={2*(-x**2)}\n.end\n";
    const xy = try tr(a, "ngspice", "xyce", signs, &r2);
    try has(xy, "p={1+(-2)**2} q={1-pow(abs(-2),3)} r={2*x**(-2)}");
    try has(xy, "t={1+-2*3}");
    try has(xy, "u={2*(-x**2)}");
    try has(try tr(a, "ngspice", "xyce", "t\n.param p={1+-2**2*3}\n.end\n", &r2), "p={1+(-2)**2*3}");
    try reported(&r2, .info, "a + -2**y in ngspice is a + (-2)**y, and in xyce it is not");
    try testing.expect(!r2.contains(.warning, "negpow in ngspice"));
    // Not in a behavioural source, and what stays unsaid is a caveat.
    try has(try tr(a, "ngspice", "xyce", "t\nB1 a 0 V={1+-v(b)**2}\nR1 a 0 1\nR2 b 0 1\n.end\n", &r2), "v={1+-v(b)**2}");
    _ = try tr(a, "ngspice", "xyce", "t\n.param p={2**-2**2}\n.end\n", &r2);
    try reported(&r2, .warning, "negpow in ngspice");
    // HSPICE's pow cuts the exponent, its pwr does not.
    var r3: ir.Report = .init(a);
    try has(try tr(a, "ngspice", "hspice", "t\n.param p={b**2.5}\n.end\n", &r3), "p='pwr(abs(b),2.5)'");
    // pow() keeps the sign in a .param and drops it in a B source.
    var r4: ir.Report = .init(a);
    const both = try tr(a, "ngspice", "vacask", "t\n.param p={pow(b,3)}\nB1 a 0 V={pow(v(c),3)}\n.end\n", &r4);
    try has(both, "parameters p=pow(b,3)\n");
    try has(both, "b1 (a 0) v=pow(abs(v(c)),3)\n");
    // Into ngspice a power keeps its sign: an odd one is not `**`.
    var r5: ir.Report = .init(a);
    const ng = try tr(a, "xyce", "ngspice", "t\n.param p={b**3} q={b**2} r={2**b}\nB1 a 0 V={v(c)**3}\n.end\n", &r5);
    try has(ng, ".param p={pow(b,3)} q={b**2} r={2**b}\n");
    try has(ng, "B1 a 0 v={pwr(v(c),3)}\n");
}

test ".parameters is .param in HSPICE" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var r: ir.Report = .init(a);
    try has(try tr(a, "hspice", "ngspice", "t\n.parameters a=2 b=3\n.end\n", &r), ".param a=2 b=3\n");
    try clean(&r);
}

test "unary ! and % are written only where the target has them" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    // HSPICE refuses `%` (measured): an error on reading.
    var r1: ir.Report = .init(a);
    _ = try tr(a, "hspice", "ngspice", "t\nv1 a 0 1\nr1 a 0 '10 % 3'\n.end\n", &r1);
    try reported(&r1, .@"error", "% is not an operator the hspice grammar lists");
    // HSPICE, ngspice and Spectre take a unary `!`; Xyce's is `~`, below the
    // comparisons.
    var r2: ir.Report = .init(a);
    try has(try tr(a, "hspice", "ngspice", "t\nr1 a 0 '1k*(!0)'\n.end\n", &r2), "r1 a 0 {1k*(!0)}\n");
    try clean(&r2);
    var r3: ir.Report = .init(a);
    try has(try tr(a, "hspice", "xyce", "t\nr1 a 0 '1k*(!0) + (!a==b)'\n.end\n", &r3), "r1 a 0 {1k*(~0) + ((~a)==b)}\n");
    // `!=` is a comparison, not a not.
    var r4: ir.Report = .init(a);
    _ = try tr(a, "hspice", "xyce", "t\n.param t='(2!=3)'\n.end\n", &r4);
    try clean(&r4);
    // ngspice's % (in .param) is refused by Spectre, which has fmod().
    var r5: ir.Report = .init(a);
    try has(try tr(a, "ngspice", "spectre", "t\n.param q={10 % 3}\n.end\n", &r5), "q=fmod(10,3)\n");
}

test "a delimited expression joined to more by an operator is one expression" {
    // ngspice 45 takes `.param a = {1+1}*3 + 0*gauss(0,1,1)` as 4: the
    // braces dropped, the rest of the line kept (measured).
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var r: ir.Report = .init(a);
    const src = "t\n.param sw = {0.0+cf*0.0} + pm*mc*agauss(0,1.5e-09,1)\n.param b = {2}*{cf} c = 1 + {cf} d={1+1}*3 e={cf}\n.end\n";
    const ng = try tr(a, "ngspice", "ngspice", src, &r);
    try has(ng, ".param sw={0.0+cf*0.0 + pm*mc*agauss(0,1.5n,1)}\n");
    try has(ng, ".param b={2*cf} c={1 + cf} d={1+1*3} e={cf}\n");
    try testing.expectEqual(0, r.count(.@"error"));
    var r2: ir.Report = .init(a);
    try has(try tr(a, "ngspice", "hspice", src, &r2), ".param b='2*cf' c='1 + cf' d='1+1*3' e='cf'\n");
    try testing.expectEqual(0, r2.countCode(.untranslated));
    // Undelimited where a bare expression may follow `=`; a sign alone is a number.
    var r3: ir.Report = .init(a);
    const ng3 = try tr(a, "ngspice", "ngspice", "t\n.param p = 0.0 + mc*agauss(0,1.0,1)\n.param q = 1 r=-2 s = -3\n.end\n", &r3);
    try has(ng3, ".param p={0.0 + mc*agauss(0,1.0,1)}\n");
    try has(ng3, ".param q=1 r=-2 s=-3\n");
    // A list of values (CPL matrices) is no subtraction.
    try has(try tr(a, "ngspice", "ngspice", "t\n.model cm cpl c = 100p -60p 100p\n.end\n", &r3), "c=100p -60p 100p");
    // A stray `+` between two parameters joins nothing.
    try has(try tr(a, "ngspice", "ngspice", "t\n.param x = '-1*y' + z = '0 - 2.5'\n.end\n", &r3), ".param x={-1*y} z={0 - 2.5}\n");
    try testing.expectEqual(0, r3.count(.@"error"));
}

test "a double-quoted HSPICE value is an expression; a path or label stays a string" {
    // Measured in HSPICE on decks written for it: `.param t2="a^3"` is 8
    // with a=2, and `"2*rv"` is 2k as an instance, `r=`, subcircuit, model,
    // source, `.temp` and `.meas param=` value; `.include`, `.lib` and
    // `.option search` keep a path, `.meas "ia"` is the measurement ia, and
    // `tstonefile=` / `rlgcfile=` take a file name quoted or not.
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const src =
        \\t
        \\.param a=2 t2="a^3" n="4"
        \\.option search="sub"
        \\.include "dir/inc-a.sp"
        \\.temp "a*2"
        \\.subckt ld n rv="3*a"
        \\r1 n 0 rv
        \\.ends ld
        \\r1 n1 0 "2*a"
        \\r2 n2 0 r="2 * a"
        \\x1 n3 ld rv="2*a"
        \\.model rmod r rsh="a/10"
        \\.model smod s tstonefile="m.s1p"
        \\v1 n1 0 "a*3"
        \\.dc v1 1 1 1
        \\.meas dc "ia" find i(v1) at=1
        \\.meas dc ib param="ia*2"
        \\.end
        \\
    ;
    var r: ir.Report = .init(a);
    const ng = try tr(a, "hspice", "ngspice", src, &r);
    // ngspice's a**3 is |a|**3.
    try has(ng, ".param a=2 t2={pow(a,3)} n=4\n");
    try has(ng, ".temp {a*2}\n");
    try has(ng, ".include \"dir/inc-a.sp\"\n");
    try has(ng, ".subckt ld n rv={3*a}\n");
    try has(ng, "r1 n1 0 {2*a}\nr2 n2 0 {2 * a}\nx1 n3 ld rv={2*a}\n");
    try has(ng, ".model rmod r rsh={a/10}\n.model smod s tstonefile=\"m.s1p\"\n");
    try has(ng, "v1 n1 0 dc {a*3}\n");
    try has(ng, ".meas dc ia find i(v1) at=1\n.meas dc ib param={ia*2}\n");
    try testing.expectEqual(0, r.countCode(.untranslated));
    var r2: ir.Report = .init(a);
    const hs = try tr(a, "hspice", "hspice", src, &r2);
    try has(hs, ".param a=2 t2='a**3' n=4\n");
    try has(hs, ".option search=\"sub\"\n.include \"dir/inc-a.sp\"\n");
    try has(hs, "r1 n1 0 '2*a'\n");
    try testing.expectEqual(0, r2.count(.@"error"));
    // ngspice 45, Xyce 7.10 and Spectre refuse a double-quoted value or
    // keep it a string: there it stays one.
    var r3: ir.Report = .init(a);
    try has(try tr(a, "ngspice", "ngspice", "t\n.param t=\"a*3\"\n.end\n", &r3), ".param t=\"a*3\"\n");
}

test "Spectre's != is written with blanks; one global line" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // Spectre 25.10 reads the `!` of `a!=b` as part of the name `a!`.
    const src = "t\n.global vdd\n.param a=2 b=3\n.param t1='(a<b) && (a!=b) || 0' t2='a != b' t3='(a)!=-b' t4='a&&!b'\n.end\n";
    var r: ir.Report = .init(a);
    const sp = try tr(a, "hspice", "spectre", src, &r);
    try has(sp, "parameters t1=((a<b) && (a != b) || 0) t2=(a != b) t3=((a) != -b) t4=a&&!b\n");
    // `global 0 vdd` says what the preamble's `global 0` does: once only.
    try has(sp, "\nglobal 0 vdd\n");
    try testing.expect(std.mem.indexOf(u8, sp, "global 0\n") == null);
    // Read back from Spectre, either spacing is `!=`.
    var r2: ir.Report = .init(a);
    const ng = try tr(a, "spectre", "ngspice", "// t\nsimulator lang=spectre\nparameters a=2 b=3 t=a!=b u=(a != b)\n", &r2);
    try has(ng, ".param a=2 b=3 t={a!=b} u={a != b}\n");
    // Without a global statement the preamble stays.
    var r3: ir.Report = .init(a);
    try has(try tr(a, "hspice", "spectre", "t\nr1 a 0 1k\n.end\n", &r3), "insensitive=yes\nglobal 0\n");
}

test "a Spectre condition keeps its two-character operators, whatever its first token" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    // The lexer cuts at every `=`; joined with blanks that was `a = = 1`.
    // And `a` alone is a value, which the `)` does not follow.
    const conds = [_][]const u8{ "a == 1", "a != 1", "a <= b", "a >= b", "a > 1 && b < 3", "a > 1 || b < 3", "a==1", "a<=b&&a>=b||a==b", "(a == 1) && (b != 2)" };
    for (conds) |c| {
        const src = try std.fmt.allocPrint(a, "// t\nsimulator lang=spectre\nparameters a=1 b=2\nif ({s}) {{\nR1 (p 0) resistor r=1k\n}} else if ({s}) {{\nR1 (p 0) resistor r=2k\n}} else {{\nR1 (p 0) resistor r=3k\n}}\n", .{ c, c });
        var r: ir.Report = .init(a);
        const nl = try readAs(a, "spectre", src, &r);
        const block = for (nl.stmts) |*s| {
            if (s.kind == .cond_if) break s;
        } else return error.TestExpectedBlock;
        try testing.expectEqualStrings(c, block.get("cond").expr);
        try testing.expectEqualStrings(c, block.body[1].get("cond").expr);
        var r2: ir.Report = .init(a);
        const ng = try tr(a, "spectre", "ngspice", src, &r2);
        try has(ng, try std.fmt.allocPrint(a, "\n.if ({s})\nR1 p 0 1k\n.elseif ({s})\nR1 p 0 2k\n.else\n", .{ c, c }));
        try testing.expectEqual(0, r2.countCode(.untranslated));
    }
    // VACASK's condition is the rest of its line: the same operators.
    var r3: ir.Report = .init(a);
    const va = "t\nground 0\nparameters a=1 b=2\n@if a==1&&b<=2||b>=3\nR1 (p 0) resistor r=1k\n@elseif (a != 1) && (b >= 2)\nR1 (p 0) resistor r=2k\n@else\nR1 (p 0) resistor r=3k\n@end\n";
    try has(try tr(a, "vacask", "ngspice", va, &r3), "\n.if (a==1&&b<=2||b>=3)\nR1 p 0 1k\n.elseif ((a != 1) && (b >= 2))\n");
}

test "a choice with blanks around its operators is read after an equals sign, in LTspice and in ngspice" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const src = "t\nV1 c 0 1\nB1 a 0 I=v(c) > 0.5 ? 1m : 2m\nB2 b 0 V=v(c) != 2 ? v(c) * 2 : 0\nR1 a 0 1k\nR2 b 0 1k\n.param p = 1 >= 0 ? 5 : 6 q = 2\n.op\n.end\n";
    inline for (.{ "ltspice", "ngspice" }) |from| {
        var r: ir.Report = .init(a);
        const out = try tr(a, from, "xyce", src, &r);
        try has(out, "B1 a 0 i={v(c) > 0.5 ? 1m : 2m}\nB2 b 0 v={v(c) != 2 ? v(c) * 2 : 0}\n");
        try has(out, ".param p={1 >= 0 ? 5 : 6} q=2\n");
        try clean(&r);
    }
    // Two parameters, not a comparison: the second `=` assigns.
    var r2: ir.Report = .init(a);
    try has(try tr(a, "ngspice", "xyce", "t\n.param x = 2 * 3 y = 4\n.end\n", &r2), ".param x={2 * 3} y=4\n");
}

test "names in probes and function arguments keep their own spellings" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const src = "t\nV1 OUT 0 1\nM1 OUT OUT 0 0 nch w=1u l=1u\n.model nch nmos level=1\n.func f(X) {X*2}\n" ++
        "B1 a 0 v={f(1)*id(m1)*vdb(out)*@m1[gm]}\nR1 a 0 1k\n.dc V1 0 1 0.1\n.end\n";
    var r: ir.Report = .init(a);
    var nl = try sprack.read(a, sprack.find("ngspice").?, src, &r);
    // Spectre told the names are as written: no insensitive=yes, so each
    // name must be the one its device or node is written with.
    nl.folds_case = false;
    nl.dialect = "sprack";
    var w: std.Io.Writer.Allocating = .init(a);
    try sprack.write(a, sprack.find("spectre").?, &w.writer, &nl, &r);
    const out = w.written();
    try testing.expect(std.mem.indexOf(u8, out, "insensitive") == null);
    try has(out, "id(M1)*vdb(OUT)");
    try has(out, "real f(real x) {\nreturn (x*2)\n}\n");
    // ngspice's own device-quantity form names the device as written.
    var r1: ir.Report = .init(a);
    try has(try tr(a, "ngspice", "ngspice", src, &r1), "@M1[gm]");
    // A terminal current read from a print list: one spelling of its letter.
    var r2: ir.Report = .init(a);
    try has(try tr(a, "xyce", "xyce", "t\nV1 OUT 0 1\nM1 OUT OUT 0 0 nch w=1u l=1u\n.model nch nmos level=1\n.print dc ID(M1) vdb(out)\n.dc V1 0 1 0.1\n.end\n", &r2), ".print dc id(M1) vdb(OUT)\n");
}

test "ngspice: quotes around all that braces hold say nothing" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var r: ir.Report = .init(a);
    // Run: the resistor of dw={"a/2+b"} is that of dw={a/2+b}; sky130's cards are written so.
    const deck = "t\n.param a=0.2u b=0.05u\n.model rm r rsh=1000 dw={\"-a/2-b\"}\nR1 n 0 rm w=1u l=10u\n.end\n";
    try has(try tr(a, "ngspice", "vacask", deck, &r), "rsh=1000 narrow=(-a)*1.0/2-b)");
    try has(try tr(a, "ngspice", "ngspice", "t\n.param s=\"a b\"\n.end\n", &r), "s=\"a b\"");
}

test "a probe a kind of statement does not take is said there alone (differs kind probe)" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    // Run in circuit-spice: a formula with a current is refused, a measurement of one is not.
    var r1: ir.Report = .init(a);
    const out = try tr(a, "ngspice", "espice", "t\nV1 a 0 1\nR1 a 0 1k\nB1 b 0 V=2*i(V1)\nR2 b 0 1k\n.op\n.end\n", &r1);
    try has(out, "B1 b 0 v={2*i(V1)}\n");
    try reported(&r1, .warning, "expression '2*i(V1)': i in espice: ESpice refuses a formula that holds a current");
    var r2: ir.Report = .init(a);
    const deck = "t\nV1 a 0 1\nR1 a 0 1k\n.tran 1n 10n\n.meas tran p avg par('v(a)*i(V1)')\n.end\n";
    try has(try tr(a, "espice", "espice", deck, &r2), ".meas tran p avg par('v(a)*i(V1)')\n");
    try testing.expectEqual(0, r2.items.items.len);
}
