const std = @import("std");
const sprack = @import("sprack");
const testing = std.testing;
const ir = sprack.ir;
const schema = sprack.schema;
const Arena = std.heap.ArenaAllocator;
const helpers = @import("helpers.zig");
const readAs = helpers.readAs;
const writeAs = helpers.writeAs;
const has = helpers.has;
const reported = helpers.reported;
const tr = helpers.tr;
const jsonOf = helpers.jsonOf;
const tinyGrammar = helpers.tinyGrammar;
const dig_tb_json = helpers.dig_tb_json;
const sar_tb_json = helpers.sar_tb_json;
const fromJson = helpers.fromJson;

test "a Verilog-A module named on an instance gets the card the target wants" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const deck = "t\n.hdl \"res.va\"\nX1 a 0 va_res r=50\n.subckt s p\nX2 p 0 va_res\n.ends\nX3 a s\nV1 a 0 1\n.op\n.end\n";
    var r: ir.Report = .init(a);
    const out = try tr(a, "hspice", "vacask", deck, &r);
    try has(out, "load \"res.va\"\nmodel va_res va_res\n");
    try has(out, "X3 (a) s\n");
    try testing.expectEqual(1, std.mem.count(u8, out, "model va_res"));
    // Its own dialect takes the module itself, and a card given is not made again.
    try testing.expect(std.mem.indexOf(u8, try tr(a, "hspice", "hspice", deck, &r), ".model") == null);
    const carded = try tr(a, "hspice", "vacask", "t\n.hdl \"res.va\"\n.model m va_res\nX1 a 0 m\n.op\n.end\n", &r);
    try testing.expectEqual(1, std.mem.count(u8, carded, "\nmodel m "));
    try testing.expectEqual(0, std.mem.count(u8, carded, "model va_res"));
}

test "card parameters into VACASK: every name its module's OSDI descriptor lists, the rest a loss" {
    // VACASK refuses a card with a name its module lacks ("Parameter ... not found").
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var r1: ir.Report = .init(a);
    const va = try tr(a, "ngspice", "vacask", "t\n.model d1 d is=1e-14 mj=0.3 ik=1m tref=25 tlev=1 foo=1\n.model q1 npn tref=25 trc=1m tnf1=1e-4\n.end\n", &r1);
    try has(va, "model d1 sp_diode (is=1e-14 m=0.3 ikf=1m tnom=25 tlev=1)\n");
    try has(va, "model q1 sp_bjt (type=1 tnom=25 trc1=1m tnf1=1e-4)\n");
    try reported(&r1, .info, "model 'd1': the parameter 'ik' is spelled 'ikf' in vacask");
    try reported(&r1, .@"error", "model 'd1': foo=1 not written: the diode card of vacask takes no such parameter");
    try testing.expectEqual(1, r1.count(.@"error"));
    // BSIM4's rgeomod is an instance parameter of sp_bsim4v8: at 0, its default, a warning.
    var r2: ir.Report = .init(a);
    const b4 = try tr(a, "ngspice", "vacask", "t\n.model n1 nmos level=54 rgeomod=0 vth0=0.4\n.model n2 nmos level=54 rgeomod=1\n.end\n", &r2);
    try has(b4, "model n1 sp_bsim4v8 (type=1 vth0=0.4)\nmodel n2 sp_bsim4v8 (type=1)\n");
    try reported(&r2, .warning, "model 'n1': rgeomod not written: sp_bsim4v8 takes rgeomod on the instance only");
    try reported(&r2, .@"error", "model 'n2': rgeomod not written");
    try testing.expectEqual(1, r2.count(.@"error"));
    // PSP 103.6 names psp103v4 lacks: a warning at the neutral value, else an
    // error; the safe-operating-area check is absent: a warning.
    var r3: ir.Report = .init(a);
    const psp = try tr(a, "ngspice", "vacask", "t\n.model p1 psp103va type=1 thecso=2 swsoa=1 toxo=1.5n\n.model p2 psp103va type=1 thecso=1\n.model v1 npn level=4 vbe_max=1.6 is=1e-16\nQ1 c b e s v1\n.end\n", &r3);
    try has(psp, "model p1 psp103va (type=1 toxo=1.5n)\nmodel p2 psp103va (type=1)\n");
    try reported(&r3, .warning, "model 'p1': thecso not written: VACASK's PSP103 (psp103v4, PSP 103.4) has no such parameter; at 2 it changes nothing");
    try reported(&r3, .warning, "model 'p1': swsoa not written: VACASK's PSP103 (psp103v4) has no safe-operating-area check");
    try reported(&r3, .warning, "model 'v1': vbe_max not written: VACASK's VBIC (vbic_1p3.va) has no safe-operating-area check");
    try reported(&r3, .@"error", "model 'p2': thecso not written");
    try testing.expectEqual(1, r3.count(.@"error"));
}

test "Verilog-A: loading a module and instantiating it" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var r1: ir.Report = .init(a);
    const ng = try tr(a, "spectre", "ngspice",
        \\// t
        \\ahdl_include "mydiode.va"
        \\model dmod mydiode is=1e-14
        \\d1 (a 0) dmod area=2
    , &r1);
    // ngspice loads the module OpenVAF compiles the source to.
    try has(ng, ".control\npre_osdi mydiode.osdi\n.endc\n");
    try has(ng, ".model dmod mydiode is=1e-14\n");
    // An instance of a model that is not a built-in family is an N device.
    try has(ng, "nd1 a 0 dmod area=2\n");
    try reported(&r1, .warning, "hdl.path: 'mydiode.va' is written as 'mydiode.osdi': " ++
        "ngspice loads compiled OSDI files with pre_osdi; compile the Verilog-A source with OpenVAF");
    try reported(&r1, .warning, "model 'dmod' is of the Verilog-A module 'mydiode': ngspice must load the same module");

    var r2: ir.Report = .init(a);
    const va = try tr(a, "ngspice", "vacask", ng, &r2);
    // Read back, the compiled module stays the one named.
    try has(va, "load \"mydiode.osdi\"\n");
    var r4: ir.Report = .init(a);
    try has(try tr(a, "ngspice", "ngspice", ng, &r4), "pre_osdi mydiode.osdi\n");
    try testing.expectEqual(0, r4.countCode(.caveat));
    try testing.expect(!r1.contains(.warning, "is still spectre syntax"));
    try has(va, "nd1 (a 0) dmod area=2\n");
    var r3: ir.Report = .init(a);
    _ = try tr(a, "ngspice", "xyce", ng, &r3);
    try reported(&r3, .@"error", "statement 'hdl' cannot be written for xyce: Xyce loads Verilog-A models as compiled plugins");
    try reported(&r3, .@"error", "device: xyce instantiates the Verilog-A module 'mydiode' only through a plugin of it");
}

test "a project keeps Verilog-A sources and section spellings" {
    // gap: project. (1) A section referenced as `typ` from another file but
    // defined as `.lib Typ` is written `section=typ`; Spectre matches section
    // names exactly and does not find it. Within one file the spelling is
    // already unified. (2) `.hdl './cap.va'` stays a relative path in the
    // translated tree, but the .va file is not copied there (nor the path
    // pointed back at the source), so Spectre cannot open it. Also the
    // caveat about compiled OSDI files is attached to a .va source.
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const base = try std.fmt.allocPrint(a, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    try tmp.dir.createDirPath(io, "in");
    try tmp.dir.writeFile(io, .{ .sub_path = "in/top.lib", .data =
        \\.lib tt
        \\.lib 'w.lib' typ
        \\.hdl './cap.va'
        \\.endl tt
        \\
    });
    try tmp.dir.writeFile(io, .{ .sub_path = "in/w.lib", .data = ".lib Typ\n.param rw=1\n.endl Typ\n" });
    try tmp.dir.writeFile(io, .{ .sub_path = "in/cap.va", .data = "module cap(a, b); endmodule\n" });
    const hspice = sprack.find("hspice").?;
    const spectre = sprack.find("spectre").?;
    var log: std.Io.Writer.Allocating = .init(a);
    _ = try sprack.project.run(io, testing.allocator, .{
        .from = hspice,
        .to = spectre,
        .tops = &.{try std.fmt.allocPrint(a, "{s}/in/top.lib", .{base})},
        .out_dir = try std.fmt.allocPrint(a, "{s}/out", .{base}),
        .library = true,
        .log = &log.writer,
    });
    const top = try tmp.dir.readFileAlloc(io, "out/top.lib", a, .unlimited);
    try has(top, "include \"w.lib\" section=Typ\n");
    const va_copied = if (tmp.dir.access(io, "out/cap.va", .{})) |_| true else |_| false;
    try testing.expect(va_copied or std.mem.indexOf(u8, top, "ahdl_include \"./cap.va\"") == null);
    try testing.expect(std.mem.indexOf(u8, log.written(), "OSDI") == null);
}

test "ngspice's psp103va is PSP103; its N instances are transistors" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    // The module's own LEVEL parameter and the NQS module are on the cards
    // of a PDK; Xyce 7.10's PSP103 has no NQS.
    const src = "t\n.model nm psp103va type=+1 level=103.6 tr=27\n.model pm PSP103VA type = -1 tr=27\n.model nq pspnqs103va type=1 tr=27\n" ++
        "N1 d g 0 0 nm w=1u l=0.13u nf=1 mult=1 dta=0\nN2 d g v v pm w=1u l=0.13u\nN3 d g 0 0 nq w=1u l=0.13u\n" ++
        "Vd d 0 1.2\nVg g 0 0.6\nVv v 0 1.2\n.op\n.end\n";
    var r1: ir.Report = .init(a);
    const xy = try tr(a, "ngspice", "xyce", src, &r1);
    try has(xy, ".model nm nmos level=103 tr=27\n.model pm pmos level=103 tr=27\n");
    try has(xy, "MN1 d g 0 0 nm w=1u l=0.13u nf=1 mult=1 dta=0\nMN2 d g v v pm w=1u l=0.13u\n");
    try reported(&r1, .warning, "model 'nm': its own 'level' is not written: in xyce that parameter names the model");
    try reported(&r1, .@"error", "model 'nq' is of the Verilog-A module 'pspnqs103va'");
    try testing.expectEqual(2, r1.count(.@"error"));
    var r2: ir.Report = .init(a);
    const sp = try tr(a, "ngspice", "spectre", src, &r2);
    try has(sp, "model nm psp103 type=n level=103.6 tr=27\nmodel pm psp103 type=p tr=27\n");
    try has(sp, "N1 (d g 0 0) nm w=1u l=0.13u nf=1 mult=1 dta=0\n");
    try testing.expectEqual(0, r2.count(.@"error"));
    var r3: ir.Report = .init(a);
    const va = try tr(a, "ngspice", "vacask", src, &r3);
    try has(va, "load \"psp103v4.osdi\"\nmodel nm psp103va (type=1 level=103.6 tr=27)\n");
    try testing.expectEqual(0, r3.count(.@"error"));
    // Within ngspice nothing changes: an N card stays an N card.
    var r4: ir.Report = .init(a);
    const ng = try tr(a, "ngspice", "ngspice", src, &r4);
    try has(ng, ".model nm psp103va type=1 level=103.6 tr=27\n");
    try has(ng, "N1 d g 0 0 nm w=1u l=0.13u nf=1 mult=1 dta=0\nN2 d g v v pm w=1u l=0.13u\nN3 d g 0 0 nq w=1u l=0.13u\n");
    try testing.expectEqual(0, r4.items.items.len);
    // Into ngspice a PSP103 transistor is an N card whatever its name was,
    // and the deck is told to load the module.
    var r5: ir.Report = .init(a);
    const back = try tr(a, "xyce", "ngspice", "t\n.model nm nmos level=103 tr=27\nM1 d g 0 0 nm w=1u l=0.13u\nVd d 0 1.2\nVg g 0 0.6\n.op\n.end\n", &r5);
    try has(back, ".model nm psp103va type=1 tr=27\nNM1 d g 0 0 nm w=1u l=0.13u\n");
    try reported(&r5, .warning, "the deck must load psp103.osdi with pre_osdi");
    try testing.expectEqual(0, r5.count(.@"error"));
    // Xyce 7.10's PSP103 lacks parameters of PSP 103.6: one that acts is an
    // error by name, one at the value that changes nothing a warning.
    var r6: ir.Report = .init(a);
    try has(try tr(a, "ngspice", "xyce", "t\n.model nm psp103va type=1 ctgo=0 thecso=1.2 tr=27\n.end\n", &r6), ".model nm nmos level=103 tr=27\n");
    try reported(&r6, .@"error", "model 'nm': thecso not written: Xyce's PSP103 has no such parameter and ignores it");
    try reported(&r6, .warning, "model 'nm': ctgo not written: Xyce's PSP103 has no such parameter; at 0 it changes nothing");
    try testing.expectEqual(1, r6.count(.@"error"));
    // HSPICE's level 69 takes factuo, and the temperature offset as dtemp.
    var r7: ir.Report = .init(a);
    try has(try tr(a, "ngspice", "hspice", "t\n.model nm psp103va type=1 tr=27\nN1 d g 0 0 nm w=1u l=0.13u dta=5 factuo=1\n.end\n", &r7), "MN1 d g 0 0 nm w=1u l=0.13u dtemp=5 factuo=1\n");
    try testing.expectEqual(0, r7.count(.@"error"));
}

test "a Verilog-A instance into Xyce is a Y line of its module, with a plugin" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const src = "t\n.model rmod r3_cmc rsh=100\nN1 a b c rmod w=1u l=2u\nv1 a 0 1\n.op\n.end\n";
    // Without a plugin: the card and the instance say how to get one.
    var r: ir.Report = .init(a);
    _ = try tr(a, "ngspice", "xyce", src, &r);
    try reported(&r, .@"error", "model 'rmod' is of the Verilog-A module 'r3_cmc': xyce takes it only from a plugin of the module");
    try reported(&r, .@"error", "device: xyce instantiates the Verilog-A module 'r3_cmc' only through a plugin of it");
    // With one: `Y<module> name nodes model params`, read back the same.
    const env: ir.Env = .{ .provided = &.{.{ "r3_cmc", "r3_cmc.so" }} };
    var r1: ir.Report = .init(a);
    var aw: std.Io.Writer.Allocating = .init(a);
    _ = try sprack.stream.translate(a, sprack.find("ngspice").?, sprack.find("xyce").?, src, &aw.writer, &r1, &sprack.caps, .{ .env = &env });
    const xy = aw.written();
    try has(xy, "Yr3_cmc N1 a b c rmod w=1u l=2u\n");
    try reported(&r1, .warning, "the Verilog-A module 'r3_cmc' is the plugin r3_cmc.so: run xyce with -plugin r3_cmc.so");
    try testing.expectEqual(0, r1.count(.@"error"));
    var r2: ir.Report = .init(a);
    const back = try readAs(a, "xyce", xy, &r2);
    try has(try jsonOf(a, &back), "{\"kind\":\"device\",\"line\":3,\"name\":\"N1\",\"nodes\":[\"a\",\"b\",\"c\"],\"master\":\"rmod\"");
    try testing.expect(std.mem.indexOf(u8, try jsonOf(a, &back), "\"module\"") == null);
    // A Y line whose model card is elsewhere keeps its module.
    var r3: ir.Report = .init(a);
    try has(try jsonOf(a, &try readAs(a, "xyce", "t\nYrlc rlc1 1 0 rmod R=1k\n.end\n", &r3)), "\"module\":\"rlc\"");
}

test "a Xyce plugin's Y line has no m, and its card no level" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const env: ir.Env = .{ .provided = &.{.{ "mosvar", "mosvar.so" }} };
    const src = "t\n.model cv mosvar level=1000 type=-1\nN1 g b w cv l=1u m=1\nN2 g b w cv l=1u m=2\nN3 g b w cv l=1u m={k}\n.op\n.end\n";
    var r: ir.Report = .init(a);
    var aw: std.Io.Writer.Allocating = .init(a);
    _ = try sprack.stream.translate(a, sprack.find("ngspice").?, sprack.find("xyce").?, src, &aw.writer, &r, &sprack.caps, .{ .env = &env });
    const xy = aw.written();
    // Xyce 7.10: `level=1000` is "no valid model card" for the plugin.
    try has(xy, ".model cv mosvar type=-1\n");
    try reported(&r, .warning, "model 'cv': level not written: xyce takes a plugin's card only at the plugin's own level");
    // m=1 is the same device; any other m has no form.
    try has(xy, "Ymosvar N1 g b w cv l=1u\n");
    try has(xy, "Ymosvar N2 g b w cv l=1u\n");
    try reported(&r, .@"error", "device: 'm=2' not written: a xyce plugin has no device multiplier ($mfactor), so the module 'mosvar' is simulated as one device");
    try reported(&r, .@"error", "device: 'm=k' not written");
    try testing.expectEqual(2, r.count(.@"error"));
}

test "a family a dialect has only as a module given to the translation" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    // ngspice's own `bsimcmg n = bsimcmg devtype=1 provided` line.
    const g = sprack.find("ngspice").?;
    const src = "t\n.model nmos_lvt nmos level=72 version=107\nm1 d g 0 0 nmos_lvt l=20n nfin=3\n.op\n.end\n";
    var r: ir.Report = .init(a);
    const nl = try readAs(a, "hspice", src, &r);
    // Nothing given: an error that names the option.
    var r1: ir.Report = .init(a);
    var w1: std.Io.Writer.Allocating = .init(a);
    try sprack.writeIn(a, g, &w1.writer, &nl, &r1, null);
    try reported(&r1, .@"error", "has no built-in bsimcmg; it runs one as a compiled module given to the translation: --provide bsimcmg=FILE");
    // Given: the card, the load line once with the file, one caveat.
    const env: ir.Env = .{ .provided = &.{.{ "bsimcmg", "/m/bsimcmg.osdi" }} };
    var r2: ir.Report = .init(a);
    var w2: std.Io.Writer.Allocating = .init(a);
    try sprack.writeIn(a, g, &w2.writer, &nl, &r2, &env);
    try has(w2.written(), ".control\npre_osdi /m/bsimcmg.osdi\n.endc\n");
    try has(w2.written(), ".model nmos_lvt bsimcmg devtype=1");
    try reported(&r2, .warning, "written for the module /m/bsimcmg.osdi given to the translation");
    try testing.expectEqual(0, r2.count(.@"error"));
}

test "a BSIM-CMG card into ngspice is an N device of the module given" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const src = "t\n.model pmos_rvt pmos level=72 version=107\nm1 d g 0 0 pmos_rvt l=20n nfin=3\n.op\n.end\n";
    var r: ir.Report = .init(a);
    const nl = try readAs(a, "hspice", src, &r);
    const env: ir.Env = .{ .provided = &.{.{ "bsimcmg", "/m/bsimcmg.osdi" }} };
    var r1: ir.Report = .init(a);
    var w1: std.Io.Writer.Allocating = .init(a);
    try sprack.writeIn(a, sprack.find("ngspice").?, &w1.writer, &nl, &r1, &env);
    // ngspice 45 ran this as `nm1` on BSIM-CMG 107.0.0: 98.6313428 uA.
    try has(w1.written(), ".model pmos_rvt bsimcmg devtype=0\n");
    try has(w1.written(), "nm1 d g 0 0 pmos_rvt l=20n nfin=3\n");
    try testing.expectEqual(0, r1.count(.@"error"));
}

test "a BSIM-CMG card into VACASK loads the module given" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const src = "t\n.model nmos_rvt nmos level=72 version=107\nVd d 0 0.7\nVg g 0 0.7\nm1 d g 0 0 nmos_rvt l=20n nfin=3\n.op\n.end\n";
    var r: ir.Report = .init(a);
    const nl = try readAs(a, "hspice", src, &r);
    const g = sprack.find("vacask").?;
    var r1: ir.Report = .init(a);
    var w1: std.Io.Writer.Allocating = .init(a);
    try sprack.writeIn(a, g, &w1.writer, &nl, &r1, null);
    try reported(&r1, .@"error", "vacask has no built-in bsimcmg; it runs one as a compiled module given to the translation: --provide bsimcmg=FILE");
    const env: ir.Env = .{ .provided = &.{.{ "bsimcmg", "/m/bsimcmg.osdi" }} };
    var r2: ir.Report = .init(a);
    var w2: std.Io.Writer.Allocating = .init(a);
    try sprack.writeIn(a, g, &w2.writer, &nl, &r2, &env);
    // VACASK b2c1551 ran this on BSIM-CMG 107.0.0: 113.550354 uA.
    try has(w2.written(), "load \"/m/bsimcmg.osdi\"\n");
    try has(w2.written(), "model nmos_rvt bsimcmg (devtype=1)\n");
    try has(w2.written(), "m1 (d g 0 0) nmos_rvt l=20n nfin=3\n");
    try testing.expectEqual(0, r2.count(.@"error"));
}

test "a BSIM-CMG card's version is dropped for the module given, and only 107 was measured" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const env: ir.Env = .{ .provided = &.{.{ "bsimcmg", "/m/bsimcmg.osdi" }} };
    for ([_][]const u8{ "ngspice", "vacask" }) |to| {
        for ([_]struct { []const u8, ir.Severity }{ .{ "107", .warning }, .{ "110", .@"error" } }) |case| {
            const src = try std.fmt.allocPrint(a, "t\n.model n1 nmos level=72 version={s}\nm1 d g 0 0 n1 l=20n nfin=3\n.op\n.end\n", .{case[0]});
            var r: ir.Report = .init(a);
            const nl = try readAs(a, "hspice", src, &r);
            var r1: ir.Report = .init(a);
            var w1: std.Io.Writer.Allocating = .init(a);
            try sprack.writeIn(a, sprack.find(to).?, &w1.writer, &nl, &r1, &env);
            try testing.expect(std.mem.indexOf(u8, w1.written(), "version") == null);
            try reported(&r1, case[1], "version not written: the module given has no version parameter");
        }
    }
}

test "ASAP7 into ngspice and VACASK: 24 errors, or with the module given 0 and one caveat a file" {
    const io = testing.io;
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const pdks = testing.environ.getAlloc(a, "SPRACK_TEST_PDKS") catch return error.SkipZigTest;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const base = try std.fmt.allocPrint(a, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    var tops: [3][]const u8 = undefined;
    for (&tops, [_][]const u8{ "TT", "FF", "SS" }) |*t, c| t.* = try std.fmt.allocPrint(a, "{s}/asap7/models/hspice/7nm_{s}.pm", .{ pdks, c });
    for ([_][]const u8{ "ngspice", "vacask" }) |to| {
        for ([_]bool{ false, true }) |given| {
            var log: std.Io.Writer.Allocating = .init(a);
            const sum = try sprack.project.run(io, testing.allocator, .{
                .from = sprack.find("hspice").?,
                .to = sprack.find(to).?,
                .tops = &tops,
                .out_dir = try std.fmt.allocPrint(a, "{s}/{s}{}", .{ base, to, given }),
                .library = true,
                .provided = if (given) &.{.{ "bsimcmg", "/m/bsimcmg.osdi" }} else &.{},
                .log = &log.writer,
            });
            // The writer kept the caveat's set in a statement's arena: the
            // second file crashed it (sprack project, 3 files, 4.43).
            try testing.expectEqual(@as(usize, if (given) 0 else 24), sum.errors);
            try testing.expectEqual(@as(usize, if (given) 3 else 0), std.mem.count(u8, log.written(), "written for the module /m/bsimcmg.osdi given to the translation"));
        }
    }
}

test "a needs line keeps a long file given whole" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    // ngspice 45 lowercased the continuation line of a wrapped pre_osdi and
    // could not open /tmp/.../-home-omare-Documents-.../bsimcmg108.osdi.
    const file = "/a/Long-Directory-Name/xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx/bsimcmg.osdi";
    const env: ir.Env = .{ .provided = &.{.{ "bsimcmg", file }} };
    const src = "t\n.model n1 nmos level=72\nm1 d g 0 0 n1 l=20n nfin=3\n.op\n.end\n";
    var r: ir.Report = .init(a);
    const nl = try readAs(a, "hspice", src, &r);
    var w1: std.Io.Writer.Allocating = .init(a);
    try sprack.writeIn(a, sprack.find("ngspice").?, &w1.writer, &nl, &r, &env);
    try has(w1.written(), "\npre_osdi " ++ file ++ "\n");
    var w2: std.Io.Writer.Allocating = .init(a);
    _ = try sprack.stream.translate(a, sprack.find("hspice").?, sprack.find("ngspice").?, src, &w2.writer, &r, &sprack.caps, .{ .env = &env });
    try has(w2.written(), "\npre_osdi " ++ file ++ "\n");
}

test "plugin: what a dialect tells and leaves out for a compiled module is its grammar's, in any dialect" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    // A dialect made up here: another tool, another flag, two parameters
    // of its own. Nothing of it is known to the writer.
    const tiny = tinyGrammar(
        \\dialect tiny
        \\lexer
        \\  title yes
        \\  scale k=3 u=-6
        \\end
        \\rule model  = ".model" name type {...params}
        \\rule device = module~"Z" name nodes+ master {...params}
        \\plugin
        \\  missing : compile it with zcc and pass --provide {module}=FILE
        \\  given : load {file} into {to} with -z
        \\  card version warning : a {to} module has one version
        \\  instance area=1 error : the module '{module}' has no area in {to}
        \\  instance trise=0 warning : {to} modules run at the circuit's temperature
        \\end
    );
    const src = "t\n.model cv mosvar version=2 type=-1\nN1 g b cv l=1u area=1\n" ++
        "N2 g b cv area=3 trise=5\n.end\n";
    var none: ir.Report = .init(a);
    const nl = try readAs(a, "ngspice", src, &none);
    var out: std.Io.Writer.Allocating = .init(a);
    try sprack.write(a, &tiny, &out.writer, &nl, &none);
    try reported(&none, .@"error", "model 'cv' is of the Verilog-A module 'mosvar': tiny takes it only from a plugin of the module; compile it with zcc and pass --provide mosvar=FILE");
    try reported(&none, .@"error", "device: tiny instantiates the Verilog-A module 'mosvar' only through a plugin of it: compile it with zcc and pass --provide mosvar=FILE");

    const env: ir.Env = .{ .provided = &.{.{ "mosvar", "mosvar.z" }} };
    var report: ir.Report = .init(a);
    var given: std.Io.Writer.Allocating = .init(a);
    try sprack.writeIn(a, &tiny, &given.writer, &nl, &report, &env);
    try reported(&report, .warning, "device: the Verilog-A module 'mosvar' is the plugin mosvar.z: load mosvar.z into tiny with -z");
    // The card's parameter goes whatever its value; an instance's at the
    // plugin's own value goes in silence, at another with its line's text.
    try has(given.written(), ".model cv mosvar type=-1\n");
    try reported(&report, .warning, "model 'cv': version not written: a tiny module has one version");
    try has(given.written(), "Zmosvar N1 g b cv l=1u\n");
    try has(given.written(), "Zmosvar N2 g b cv\n");
    try reported(&report, .@"error", "device: 'area=3' not written: the module 'mosvar' has no area in tiny");
    try reported(&report, .warning, "device: 'trise=5' not written: tiny modules run at the circuit's temperature");
    try testing.expectEqual(1, report.count(.@"error"));
}

test "plugin: a device rule that names the module and a plugin block go together" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const head = "dialect tiny\nlexer\n  title yes\nend\n";
    const rule = "rule device = module~\"Z\" name nodes+ master {...params}\n";
    const block = "plugin\n  missing : build it\n  given : load {file}\nend\n";
    for ([_][]const u8{
        head ++ rule,
        head ++ block,
        head ++ rule ++ "plugin\n  missing : build it\nend\n",
        head ++ rule ++ "plugin\n  missing : build it\n  given : load it\n  card level=1 warning : x\nend\n",
        head ++ rule ++ "plugin\n  missing : build it\n  given : load it\n  instance m=one error : x\nend\n",
        head ++ rule ++ "plugin\n  missing : build it\n  given : load it\n  instance m=1 fatal : x\nend\n",
        head ++ rule ++ block ++ block,
    }) |src| {
        var diag: sprack.grammar.Diag = .{};
        try testing.expectError(error.BadGrammar, sprack.grammar.compile(a, src, "f.spgrammar", &diag));
    }
    var diag: sprack.grammar.Diag = .{};
    _ = try sprack.grammar.compile(a, head ++ rule ++ block, "f.spgrammar", &diag);
}

test "verilog: d_cosim in ngspice, by direction, a card a model" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var report: ir.Report = .init(a);
    const out = try fromJson(a, "ngspice", dig_tb_json, &report);
    // A net in a vector is respelled in its whole scope; a net no vector
    // touches keeps its brackets.
    try has(out, "AUX [ q_0 ] [ qb ] dinv\nXB[0] d[0] q_0 dbuf\nXB[1] d[1] q[1] dbuf\n");
    try reported(&report, .info, "node 'q[0]' is written 'q_0' in ngspice");
    try has(out, ".subckt dbuf A Y\nAU1 [ A ] [ net_0w0001 ] dinv\n" ++
        "AU2 [ net_0w0001 ] [ Y ] dinv\n.ends dbuf\n");
    // Once a model, after the last statement, the compiled module its stem.
    try has(out, ".ends dbuf\n.model dinv d_cosim simulation=\"dinv.vvp\"\n.end\n");
    try testing.expectEqual(0, report.count(.@"error"));
    var r2: ir.Report = .init(a);
    const sar = try fromJson(a, "ngspice", sar_tb_json, &r2);
    try has(sar, "AU1 [ clk cmp ] [ d_1 d_0 eoc ] sar_m\n");
    // A respelled name another net has gets `_` until it is new; the
    // signals and initial values of the scope follow.
    var r5: ir.Report = .init(a);
    const bus = try fromJson(a, "ngspice",
        \\{"stmts":[{"kind":"verilog","name":"U1","nodes":["d[1]","d[0]","y"],"master":"dbus",
        \\"file":"dbus.v","dirs":["in","in","out"]},
        \\{"kind":"resistor","name":"R1","pos":"d[0]","neg":"0","r":"1k"},
        \\{"kind":"resistor","name":"R2","pos":"d_1","neg":"0","r":"1k"},
        \\{"kind":"save","signals":["v(d[1])"]},{"kind":"ic","values":{"d[0]":"0.5"}}]}
    , &r5);
    try has(bus, "AU1 [ d_1_ d_0 ] [ y ] dbus\nR1 d_0 0 1k\nR2 d_1 0 1k\n" ++
        ".save v(d_1_)\n.ic v(d_0)=0.5\n");
    try has(sar, ".model dbuf_m d_cosim simulation=\"sar.vvp\"\n" ++
        ".model sar_m d_cosim simulation=\"sar.vvp\"\n");
    try reported(&r2, .warning, "verilog.params: ngspice bridges a d_cosim port");
    // An inout port is a third vector; no direction is no form.
    var r3: ir.Report = .init(a);
    const io = try fromJson(a, "ngspice",
        \\{"stmts":[{"kind":"verilog","name":"A1","nodes":["a","b","c"],"master":"m",
        \\"file":"m.v","dirs":["in","inout","out"]},
        \\{"kind":"verilog","name":"A2","nodes":["a"],"master":"m","file":"m.v"}]}
    , &r3);
    try has(io, "A1 [ a ] [ c ] [ b ] m\n");
    try reported(&r3, .@"error", "verilog: no ngspice form of this statement can say a statement without 'dirs'");
    // Every dialect without Verilog says so, and who has it.
    var r4: ir.Report = .init(a);
    _ = try fromJson(a, "xyce", dig_tb_json, &r4);
    try reported(&r4, .@"error", "Xyce has no digital Verilog co-simulation in a netlist. " ++
        "Dialects that define it: ngspice");
}

test "verilog dialect: modules by named ports, the top level one of them" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var report: ir.Report = .init(a);
    // Schemify's dig_tb, as its spec writes it.
    try testing.expectEqualStrings(
        \\// dig_tb
        \\module dig_tb ();
        \\  wire \d[0] ;
        \\  wire \d[1] ;
        \\  wire \q[0] ;
        \\  wire \q[1] ;
        \\  wire qb;
        \\  dinv UX (.A(\q[0] ), .Y(qb));
        \\  dbuf \B[0]  (.A(\d[0] ), .Y(\q[0] ));
        \\  dbuf \B[1]  (.A(\d[1] ), .Y(\q[1] ));
        \\endmodule
        \\module dbuf (A, Y);
        \\  input A;
        \\  output Y;
        \\  wire net_0w0001;
        \\  dinv U1 (.A(A), .Y(net_0w0001));
        \\  dinv U2 (.A(net_0w0001), .Y(Y));
        \\endmodule
        \\module dinv(input A, output Y);
        \\  assign Y = ~A;
        \\endmodule
        \\
    , try fromJson(a, "verilog", dig_tb_json, &report));
    try testing.expectEqual(0, report.items.items.len);
    // A bus joined, its leaf named by its module; what is no structure a
    // note, a device with no form an error.
    var r2: ir.Report = .init(a);
    const sar = try fromJson(a, "verilog", sar_tb_json, &r2);
    try has(sar, "  sar U1 (.clk(clk), .cmp(cmp), .d({\\d[1] , \\d[0] }), .eoc(eoc));\n" ++
        "  dbuf U2 (.A(eoc), .Y(done));\nendmodule\n");
    try reported(&r2, .@"error", "device 'device' cannot be written for verilog");
    try reported(&r2, .info, "verilog: parameters are not written");
    try reported(&r2, .info, "model: not written: verilog is the circuit's structure");
    // A port's direction through two levels; one nothing drives is an inout.
    var r3: ir.Report = .init(a);
    const deep = try fromJson(a, "verilog",
        \\{"title":"t","stmts":[
        \\{"kind":"subckt","name":"outer","ports":["i","o","x"],"body":[
        \\ {"kind":"instance","name":"I1","nodes":["i","o"],"master":"dbuf"}]},
        \\{"kind":"subckt","name":"dbuf","ports":["A","Y"],"body":[
        \\ {"kind":"verilog","name":"U1","nodes":["A","Y"],"master":"dinv","file":"dinv.v",
        \\  "pins":["A","Y"],"dirs":["in","out"]}]},
        \\{"kind":"instance","name":"I2","nodes":["a","b"],"master":"nowhere"}]}
    , &r3);
    try has(deep, "module outer (i, o, x);\n  input i;\n  output o;\n  inout x;\n" ++
        "  dbuf I1 (.A(i), .Y(o));\nendmodule\n");
    try reported(&r3, .@"error", "instance 'I2' cannot be written for verilog: the subcircuit " ++
        "it instantiates is not in the netlist");
}

test "annotation: a line for a tool is written whole, with each dialect's mark, in its scope" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var top = try ir.newStmt(a, .annotation, 2);
    try top.set(a, schema.slot(.annotation, "text"), .{ .atom = "order m1 m2" });
    var inner = try ir.newStmt(a, .annotation, 4);
    try inner.set(a, schema.slot(.annotation, "text"), .{ .atom = "left a" });
    var sub = try ir.newStmt(a, .subckt, 3);
    try sub.set(a, schema.slot(.subckt, "name"), .{ .atom = "inv" });
    try sub.set(a, schema.slot(.subckt, "ports"), .{ .list = try a.dupe(ir.Value, &.{ .{ .atom = "a" }, .{ .atom = "y" } }) });
    sub.body = try a.dupe(ir.Stmt, &.{inner});
    const stmts = try a.dupe(ir.Stmt, &.{ top, sub });
    const nl: ir.Netlist = .{ .title = "t", .dialect = "sprack", .stmts = stmts };
    var report: ir.Report = .init(a);
    const ng = try writeAs(a, "ngspice", &nl, &report);
    try has(ng, "*@ order m1 m2\n.subckt inv a y\n*@ left a\n.ends inv\n");
    const sp = try writeAs(a, "spectre", &nl, &report);
    try has(sp, "// *@ order m1 m2\nsubckt inv (a y)\n// *@ left a\nends inv\n");
    try testing.expectEqual(0, report.items.items.len);
    // The JSON form holds it as it is.
    const json = try jsonOf(a, &nl);
    try has(json, "{\"kind\":\"annotation\",\"line\":2,\"text\":\"order m1 m2\"}");
}

test "annotation: read back in its scope, and named as the target names its devices" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const src =
        \\amp
        \\*@ order m1 m2
        \\.subckt inv a y vdd
        \\*@ left a
        \\*@ face m1.g left
        \\M1 y a vdd vdd pmos w=1u
        \\.ends
        \\X1 in out vdd inv
        \\.end
        \\
    ;
    var report: ir.Report = .init(a);
    const nl = try readAs(a, "ngspice", src, &report);
    try testing.expectEqual(.annotation, nl.stmts[0].kind);
    try testing.expectEqual(.annotation, nl.stmts[1].body[0].kind);
    // Through Spectre and back: every line where it was, as it was.
    const sp = try tr(a, "ngspice", "spectre", src, &report);
    try has(sp, "// *@ order m1 m2\nsubckt inv (a y vdd)\n// *@ left a\n// *@ face m1.g left\n");
    // Spectre reads M1 with no model card as an instance, which ngspice
    // names with an X: the line that names it in its scope does too, the
    // one at the top level, where no M1 is, does not, and `left` is a word.
    var r2: ir.Report = .init(a);
    const back = try tr(a, "spectre", "ngspice", sp, &r2);
    try has(back, "*@ order m1 m2\n.subckt inv a y vdd\n*@ left a\n*@ face XM1.g left\nXM1 y a vdd vdd pmos w=1u\n");
}

test "annotation: a stage named as a device keeps its name in every line of its scope" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    // Spectre reads M1 and M2 with no model card as instances: ngspice
    // writes XM1 and XM2. The stage M1 is no device, so `M1` stays.
    const sp =
        \\// t
        \\simulator lang=spectre
        \\subckt inv (a y vdd)
        \\// *@ stage M1 M2
        \\// *@ weak order M1 M2
        \\// *@ face M2 M2 left
        \\// *@ wire M2 at M2.d M1.d
        \\M1 (y a vdd vdd) pmos w=1u
        \\M2 (y a 0 0) nmos w=1u
        \\ends inv
        \\
    ;
    var report: ir.Report = .init(a);
    const back = try tr(a, "spectre", "ngspice", sp, &report);
    // `face <block> <port> <side>`: the block is a device, the port is not.
    // `wire <net> at <dev>.<pin> ...`: the net is not, the pins' devices are.
    try has(back, "*@ stage M1 XM2\n*@ weak order M1 XM2\n*@ face XM2 M2 left\n" ++
        "*@ wire M2 at XM2.d M1.d\nXM1 y a vdd vdd pmos w=1u\n");
}

test "annotation: a device keeps its name in a hint where the target keeps it" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    // ngspice writes a PSP103 MOSFET as an N device; a BSIM4 one stays M1,
    // and so does the hint that names it.
    var report: ir.Report = .init(a);
    const out = try tr(a, "spectre", "ngspice",
        \\simulator lang=spectre
        \\model nch bsim4 type=n
        \\// *@ order m1 m2
        \\M1 (d g 0 0) nch w=1u l=180n
        \\
    , &report);
    try has(out, "*@ order m1 m2\nM1 d g 0 0 nch");
}

test "a dialect says how it takes Verilog-A and Verilog, or is no dialect" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const base = "dialect t\nlexer\nend\n";
    for ([_][2][]const u8{
        .{ base, "does not say `verilog-a" },
        .{ base ++ "verilog-a none : no\n", "does not say `verilog modules" },
        .{ base ++ "verilog-a source : yes\nverilog none : no\n", "no rule writes `hdl`" },
        .{ base ++ "verilog-a none : no\nverilog modules : yes\n", "no rule writes `verilog`" },
        .{ base ++ "verilog-a plugin : yes\nverilog none : no\n", "there is no plugin block" },
        .{ base ++ "verilog-a modules : yes\n", "verilog-a is `verilog-a source|compiled|plugin|none" },
        .{ base ++ "verilog source : yes\n", "verilog is `verilog modules|none" },
        .{ base ++ "verilog-a none\n", "|none : how`" },
    }) |x| {
        var diag: sprack.grammar.Diag = .{};
        const g = sprack.grammar.compile(a, x[0], "", &diag);
        if (g) |*ok| try testing.expectError(error.BadGrammar, sprack.grammar.complete(a, ok, "", &diag)) else |_| {}
        testing.expect(std.mem.indexOf(u8, diag.msg, x[1]) != null) catch |e| {
            std.debug.print("{s}\nis not: {s}\n", .{ diag.msg, x[1] });
            return e;
        };
    }
    for (sprack.grammars) |*g| {
        try testing.expect(g.verilog_a.?.why.len > 0 and g.verilog.?.why.len > 0);
        // What it does not take is an error for that reason, and what it takes has a rule.
        if (g.verilog_a.?.how == .none and g.statementInert(.hdl) == null)
            try testing.expectEqualStrings(g.verilog_a.?.why, g.absentReason(.hdl).?);
        try testing.expectEqual(g.verilog.?.how == .modules, g.canWrite(.verilog));
    }
}

test "modules built into a simulator: the line that loads one is left out, and its card says what it needs" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    // Run in circuit-spice 2d149d05, whose reader has the resistor of IHP's kit as a type.
    var r: ir.Report = .init(a);
    const deck = "t\n.control\npre_osdi ./r3_cmc.osdi\n.endc\nN1 a b 0 rr w=1u l=10u\n.model rr r3_cmc rsh=100\n.op\n.end\n";
    const out = try tr(a, "ngspice", "espice", deck, &r);
    try has(out, "N1 a b 0 rr w=1u l=10u\n.model rr r3_cmc rsh=100\n");
    try testing.expect(std.mem.indexOf(u8, out, "osdi") == null);
    try testing.expectEqual(0, r.count(.@"error"));
    try reported(&r, .warning, "model 'rr' is of the Verilog-A module 'r3_cmc': ESpice runs the Verilog-A models compiled into it");
}

test "a netlist with both languages: the error names who takes the two together" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const both = "{\"stmts\":[{\"kind\":\"hdl\",\"path\":\"r.va\"},{\"kind\":\"verilog\",\"name\":\"U1\"," ++
        "\"nodes\":[\"a\",\"b\"],\"master\":\"inv\",\"module\":\"inv\",\"pins\":[\"A\",\"Y\"],\"dirs\":[\"in\",\"out\"]}]}";
    var r: ir.Report = .init(a);
    _ = try helpers.fromJson(a, "vacask", both, &r);
    try reported(&r, .@"error", "The netlist has Verilog-A and Verilog, which only ngspice takes together");
    var ok: ir.Report = .init(a);
    _ = try helpers.fromJson(a, "ngspice", both, &ok);
    try testing.expectEqual(0, ok.count(.@"error"));
}
