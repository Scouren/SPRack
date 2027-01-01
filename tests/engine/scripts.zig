//! An ngspice `.control` script into a simulator that has none.

const std = @import("std");
const sprack = @import("sprack");
const testing = std.testing;
const ir = sprack.ir;
const Arena = std.heap.ArenaAllocator;
const helpers = @import("helpers.zig");
const has = helpers.has;
const reported = helpers.reported;
const clean = helpers.clean;
const tr = helpers.tr;

/// A divider whose script is `body`, into ESpice.
fn divider(a: std.mem.Allocator, body: []const u8, report: *ir.Report) ![]const u8 {
    return tr(a, "ngspice", "espice", try std.mem.concat(a, u8, &.{
        "t\nv1 in 0 dc 1 ac 1\nr1 in out 1k\nr2 out 0 1k\n.control\n", body, ".endc\n.end\n",
    }), report);
}

test "a command that only shows something is a note; one that may change an answer is an error" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var r: ir.Report = .init(a);
    const out = try divider(a, "set color0 = white\nSET XBRUSHWIDTH=3\nset noaskquit\nop\n" ++
        "set curplottitle=\"a b\"\nplot v(out)\nhardcopy x.ps v(out)\nsettype decibel x\necho hello\n" ++
        "# a comment\nlisting\noption numdgt=7\nquit\n", &r);
    try clean(&r);
    try has(out, "r2 out 0 1k\n.op\n.end\n");
    try reported(&r, .info, "simctl: 'set color0 = white' is not written: it is how ngspice draws");
    try testing.expectEqual(12, r.countCode(.loss));
    // No analysis in it: the netlist's own are run, and there is nothing to refuse.
    var r2: ir.Report = .init(a);
    try has(try tr(a, "ngspice", "espice", "t\nv1 a 0 1\nr1 a 0 1k\n.op\n.control\nrun\nplot v(a)\n.endc\n.end\n", &r2), ".op\n.end\n");
    try clean(&r2);
    // A variable that may mean something, the way to the operating point (`optran 0 0 0 10n 1u 0`
    // moves a slow one), and a word ngspice does not know.
    for ([_][]const u8{ "set x=3", "optran 0 0 0 10n 1u 0", "colour red" }) |line| {
        var r3: ir.Report = .init(a);
        _ = try divider(a, try std.mem.concat(a, u8, &.{ line, "\nop\n" }), &r3);
        try testing.expectEqual(1, r3.count(.@"error"));
        try reported(&r3, .@"error", try std.mem.concat(a, u8, &.{ "simctl: '", line }));
    }
}

test "what a script prints or writes is asked for of the analysis before it" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var r: ir.Report = .init(a);
    const out = try divider(a, "set filetype=ascii\nset wr_singlescale\nsave all\nop\nprint v(out) in v(in)-v(out) > x.txt\n" ++
        "ac dec 10 1 1meg\nwrdata bode.txt vdb(out) ph(v(out))\nprint v(out)*2\nwrite all.raw\nquit\n", &r);
    try clean(&r);
    // The voltage between two nodes is a signal; a formula of a small signal has two parts.
    try has(out, ".save all\n.op\n.print op v(out) v(in) v(in,out)\n.ac dec 10 1 1meg\n" ++
        ".print ac vdb(out) vp(out)\n.print ac par('vr(out)*2') par('vi(out)*2')\n.end\n");
    // The layout of a file that is not written is a warning, and the file a note.
    try reported(&r, .warning, "simctl: 'set filetype=ascii' is not written: it is how a file the script writes is laid out");
    try reported(&r, .info, "the file 'bode.txt' is not written: espice writes its results to the one its command names");
    // The netlist's own, by `run`: of .tran .op ngspice 47 runs the .tran last, and that is looked at.
    var r2: ir.Report = .init(a);
    const own = try tr(a, "ngspice", "espice", "t\nv1 a 0 1\nr1 a 0 1k\n.tran 1n 1u\n.op\n.control\nrun\nprint v(a) v1#branch\nprint op1.v(a)\n.endc\n.end\n", &r2);
    try has(own, ".print tran v(a) i(v1)\n.print op v(a)\n");
    // Asked for twice with nothing between, an analysis is one card.
    var r3: ir.Report = .init(a);
    const once = try divider(a, "op\nprint v(in)\nop\nprint v(out)\n", &r3);
    try has(once, ".op\n.print op v(in)\n.print op v(out)\n.end\n");
    try reported(&r3, .info, "the script has this op before, with nothing changed since");
}

test "a value inside a device that a script prints is saved too" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const net = "t\nvd d 0 1\nvg g 0 1\nm1 d g 0 0 nn\n.model nn nmos level=54\n.control\n";
    // ngspice reads it from the device, save or no save (run, 47); ESpice only keeps what a .save names.
    var r: ir.Report = .init(a);
    const out = try tr(a, "ngspice", "espice", net ++ "op\nprint @m1[gm] @m1[id] @vd[i]\n.endc\n.end\n", &r);
    try clean(&r);
    try has(out, ".print op @m1[gm] @m1[id] i(vd)\n.save all @m1[id] @m1[gm]\n");
    // Beside a .save there is, nothing but the value.
    var r2: ir.Report = .init(a);
    const beside = try tr(a, "ngspice", "espice", net ++ "save g d @m1[id]\nop\nprint @m1[gm] @m1[id]\n.endc\n.end\n", &r2);
    try clean(&r2);
    try has(beside, ".save v(g) v(d) @m1[id]\n.op\n");
    try has(beside, ".save @m1[gm]\n");
}

test "in a script $x is a variable, and only `$ ` begins a comment" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const src = "t\nv1 in 0 dc 1 $comment\nr1 in 0 1k\n.control\nset top = 1meg\nac dec 10 1 $top $ up\nprint v(in);more\n.endc\n.end\n";
    var r: ir.Report = .init(a);
    try has(try tr(a, "ngspice", "ngspice", src, &r), "v1 in 0 dc 1 $ comment\nr1 in 0 1k\n.control\nset top = 1meg\nac dec 10 1 $top $ up\nprint v(in) $ more\n");
    var r2: ir.Report = .init(a);
    try has(try tr(a, "ngspice", "espice", src, &r2), ".ac dec 10 1 1meg\n.print ac v(in)\n");
    try clean(&r2);
    // One nobody set.
    var r3: ir.Report = .init(a);
    _ = try divider(a, "ac dec 10 1 $top\n", &r3);
    try reported(&r3, .@"error", "simctl: 'ac dec 10 1 $top' is not written for espice: the script sets no variable 'top'");
}

test "what no card says of a print is an error by its reason" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    for ([_][2][]const u8{
        .{ "print cph(v(out))", "'cph' goes on past half a turn, and no card says that" },
        .{ "print deriv(v(out))", "no card has the function 'deriv'" },
        .{ "print nowhere", "no vector is called 'nowhere'" },
        .{ "print ac1.v(out)+op1.v(out)", "it takes the results of two analyses together" },
        .{ "print frequency*2", "no card computes with the axis of a result" },
        .{ "wrdata x.txt", "it names nothing" },
    }) |c| {
        var r: ir.Report = .init(a);
        const out = try divider(a, try std.mem.concat(a, u8, &.{ "op\nac dec 10 1 1meg\n", c[0], "\n" }), &r);
        try testing.expectEqual(1, r.count(.@"error"));
        try reported(&r, .@"error", try std.mem.concat(a, u8, &.{ "simctl: '", c[0], "' is not written for espice: ", c[1] }));
        try has(out, try std.mem.concat(a, u8, &.{ "* [sprack] not written: ", c[0], "\n" }));
    }
}

test "a measurement of a script is a .meas card, with its signals, levels and words" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var r: ir.Report = .init(a);
    // Run in ngspice 47 and circuit-spice 3fbd031d with a 1 nF at out: the same numbers.
    const out = try divider(a, "tran 1u 1m\nmeas tran t1 trig v(in) val=0.5 rise=1 targ out val='0.5/2' fall=last\n" ++
        "meas tran pk MAX_AT v(out) from=0 to=1m\nmeas tran half when v(out)=v(in) cross=2\n" ++
        "ac dec 10 1 1meg\nmeas ac top max vdb(out)\nmeas ac f3 find frequency when vdb(out) = top-3 cross =last\n" ++
        "meas ac ph find vp(out) at=f3\nmeas ac m find vmag(out) at = 1k\n", &r);
    try clean(&r);
    try has(out, ".meas tran t1 trig v(in) val=0.5 rise=1 targ v(out) val=0.25 fall=last\n" ++
        ".meas tran pk max_at v(out) from=0 to=1m\n.meas tran half when v(out)=v(in) cross=2\n" ++
        ".ac dec 10 1 1meg\n.meas ac top max vdb(out)\n.meas ac f3 when vdb(out)={top-3} cross=last\n" ++
        ".meas ac ph find vp(out) at={f3}\n.meas ac m find vm(out) at=1k\n");
    // What the netlist's own card says so is no formula either; beside a script it is read as one's.
    var r2: ir.Report = .init(a);
    const own = try tr(a, "ngspice", "espice", "t\nv1 a 0 1\nr1 a b 1k\nr2 b 0 1k\n.tran 1u 1m\n.meas tran x when v(a)=v(b) rise=last\n" ++
        ".meas tran y trig at=1u targ v(b) val=0.5 rise=1 td=2u\n.control\nrun\n.endc\n.end\n", &r2);
    try clean(&r2);
    try has(own, ".meas tran x when v(a)=v(b) rise=last\n.meas tran y trig at=1u targ v(b) val=0.5 td=2u rise=1\n");
}

test "a name measured twice, an analysis there is twice, a result of another analysis" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    // circuit-spice computes with the first of two results of one name, ngspice with the last.
    var r: ir.Report = .init(a);
    const twice = try divider(a, "tran 1u 1m\nmeas tran x max v(in)\nmeas tran x min v(in)\nmeas tran t when v(in)=x/2 rise=1\n", &r);
    try clean(&r);
    try has(twice, ".meas tran x max v(in)\n.meas tran x__1 min v(in)\n.meas tran t when v(in)={x__1/2} rise=1\n");
    try reported(&r, .info, "measure: 'x' is measured before: this one is 'x__1'");
    var r2: ir.Report = .init(a);
    _ = try divider(a, "tran 1u 1m\nmeas tran x max v(in)\ntran 1u 2m\n", &r2);
    try reported(&r2, .@"error", "measure: 'x' is of one tran of the script, and espice measures each of the 2 there are");
    var r3: ir.Report = .init(a);
    _ = try divider(a, "tran 1u 1m\nmeas tran x max v(in)\nac dec 10 1 1k\nmeas ac y when vdb(out)=tran1.x\n", &r3);
    try reported(&r3, .@"error", "'x' was measured in another analysis");
}

test "a let is written out where a later line names it" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var r: ir.Report = .init(a);
    // Run in both programs: f3 1.58786e5, pm 135.07 with 1 nF at out and no r2.
    const out = try divider(a, "let w = 0.5\nac dec 10 1 1meg\nlet g = db(v(out)/v(in))\nlet p = 180/pi*ph(v(out))\nlet n = 2*w\n" ++
        "meas ac gain find g at=1k\nlet target = gain-3\nmeas ac f3 when g=target cross=$&n\nmeas ac ph find p at=f3\n" ++
        "let pm = 180 + ph\nprint pm f3 n\nlet top = vecmax(g)-3\nmeas ac f4 when g=$&top\nprint mag(v(in)-v(out)) g\nlet lost = deriv(g)\n" ++
        "plot lost\n", &r);
    try clean(&r);
    const g = "par('vdb(out)-vdb(in)')";
    try has(out, ".ac dec 10 1 1meg\n.meas ac gain find " ++ g ++ " at=1k\n.meas ac f3 when " ++ g ++ "={gain-3} cross=1\n" ++
        ".meas ac ph find par('57.2957795130823*vp(out)') at={f3}\n.meas ac pm param={180+ph}\n" ++
        ".meas ac max__1 max " ++ g ++ "\n.meas ac f4 when " ++ g ++ "={max__1-3}\n.print ac vm(in,out) " ++ g ++ "\n");
    try reported(&r, .info, "simctl: 'let g = db(v(out)/v(in))' is written out where a later line names it");
    try reported(&r, .info, "simctl: 'let lost = deriv(g)' is not written: no later line that is written asks for it");
    try reported(&r, .info, "simctl: 'n' is 1, whatever the simulation gives");
    // One with no form is an error where it is asked for: by its name, and by a file that holds all there is.
    for ([_][]const u8{ "print lost", "write x.raw" }) |line| {
        var r2: ir.Report = .init(a);
        _ = try divider(a, try std.mem.concat(a, u8, &.{ "op\nlet lost = deriv(v(out))\n", line, "\n" }), &r2);
        try testing.expectEqual(1, r2.count(.@"error"));
        try reported(&r2, .@"error", try std.mem.concat(a, u8, &.{ "simctl: '", line, "' is not written for espice: 'lost' is 'deriv(v(out))': no card has the function 'deriv'" }));
    }
}

test "the names of a script: its own, the netlist's, the constants', the angle's unit" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var r: ir.Report = .init(a);
    // A parameter by .csparam; a let of a result does not hide the constants; the last point of a transient.
    const out = try tr(a, "ngspice", "espice", "t\n.param vdd=2\n.csparam top = {vdd}\nv1 in 0 dc 1 ac 1\nr1 in out 1k\nr2 out 0 1k\n" ++
        ".control\nset units=degrees\nlet e = 3\ntran 1u 1m\nmeas tran half when v(out)=top/2 rise=1\nlet end = v(out)[length(v(out))-1]\n" ++
        "print end e time\nac dec 10 1 1k\nmeas ac ph find vp(out) at=100\ndc v1 0 2 0.5\nlet third = v(out)[2]*c\nprint third\n.endc\n.end\n", &r);
    try clean(&r);
    try has(out, ".meas tran half when v(out)={vdd/2} rise=1\n.meas tran at__1 find v(out) at=1m\n.meas tran end param={at__1}\n");
    try has(out, ".meas ac ph find par('vp(out)*57.2957795130823') at=100\n");
    try has(out, ".dc v1 0 2 0.5\n.meas dc at__2 find v(out) at=1\n.meas dc third param={at__2*2.99792458e8}\n");
}

test "a loop over one value is a step over its list, and loops in each other are steps in each other" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    // Run in both programs: v(out) is 0.5, 0.6667 and 0.75 (by hand: r2 over r1 + r2).
    for ([_][]const u8{
        "foreach r 1k 2k 3k\nalter r2 = $r\nop\nprint v(out)\nend\n",
        "let r = 1k\nwhile r le 3k\nalter r2 r\nop\nprint v(out)\nlet r = r + 1k\nend\n",
        "compose list start=1k stop=3k step=1k\nlet k = 0\ndowhile k < 3\nalter @r2[resistance] = list[k]\nop\nprint v(out)\nlet k = k + 1\nend\n",
        "let r = 0\nrepeat 3\nlet r = r + 1k\nalter r2 = $&r\nop\nprint v(out)\nend\n",
    }) |body| {
        var r: ir.Report = .init(a);
        const out = try divider(a, body, &r);
        try clean(&r);
        const thousands = std.mem.indexOf(u8, out, ".step r2 list 1k 2k 3k\n") != null;
        if (!thousands) try has(out, ".step r2 list 1k 2000 3000\n");
        try has(out, "\n.op\n.print op v(out)\n.end\n");
        try reported(&r, .info, "script: its 3 runs are espice's .step over the values it gives");
    }
    // The outer loop is the slower step; two sources that go together go by one parameter.
    var r: ir.Report = .init(a);
    const nested = try tr(a, "ngspice", "espice", "t\n.param k=3\nv1 in 0 dc 1\nv2 b 0 dc 1\nr1 in b {k}\n.control\nalterparam k=4\nreset\n" ++
        "foreach t -40 27\nforeach v 1 2 3\nset temp = $t\nalter v1 dc = $v\nalter v2 $v\nop\nprint i(v1)\nlet seen[3] = v(in)\nend\nend\nprint seen\n.endc\n.end\n", &r);
    try clean(&r);
    try has(nested, ".param k=4\nv1 in 0 dc {v1_dc}\nv2 b 0 dc {v1_dc}\nr1 in b {k}\n.param v1_dc=1\n" ++
        ".step temp list -40 27\n.step param v1_dc list 1 2 3\n.op\n.print op i(v1)\n.print op v(in)\n");
}

test "a change before the first run is the netlist's own value" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var r: ir.Report = .init(a);
    const out = try divider(a, "set temp=85\nalter v1 dc = 2V\nalter r2 3k\nop\n", &r);
    try clean(&r);
    try has(out, "v1 in 0 dc 2 ac 1\nr1 in out 1k\nr2 out 0 3k\n.temp 85\n.op\n.end\n");
    // A small signal's size is nothing to an operating point that ran before it was changed.
    var r2: ir.Report = .init(a);
    try has(try divider(a, "op\nalter v1 ac = 0.5\nac dec 1 1 10\n", &r2), "v1 in 0 dc 1 ac 0.5\nr1 in out 1k\nr2 out 0 1k\n.op\n.ac dec 1 1 10\n");
    try clean(&r2);
}

test "a step beside a waveform is over a parameter, and what one run alone asks is given by all" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    // `.step v1` would hold the source at its value, and ngspice's alter leaves the pulse.
    var r: ir.Report = .init(a);
    const src = "t\nv1 a 0 dc 0 pulse(0 1 1n 1n 1n 1u 2u)\nr1 a b 1k\nr2 b 0 1k\n.control\nforeach v 2 3\nalter v1 dc = $v\nop\ntran 1n 10n\nend\n.endc\n.end\n";
    try has(try tr(a, "ngspice", "espice", src, &r), "v1 a 0 dc {v1_dc} pulse(0 1 1n 1n 1n 1u 2u)\nr1 a b 1k\nr2 b 0 1k\n.param v1_dc=2\n.step param v1_dc list 2 3\n.op\n.tran 1n 10n\n.end\n");
    try clean(&r);
    // The netlist's own .op runs with the second value alone, by `run`.
    var r2: ir.Report = .init(a);
    const own = "t\nv1 a 0 1\nr1 a b 1k\nr2 b 0 1k\n.op\n.control\nalter r2 = 2k\ndc v1 0 1 1\nalter r2 = 3k\nrun\n.endc\n.end\n";
    try has(try tr(a, "ngspice", "espice", own, &r2), ".step r2 list 2k 3k\n.op\n.dc v1 0 1 1\n");
    try reported(&r2, .warning, "script: it does not ask the same of each of its 2 runs; espice gives all of it for each");
    try clean(&r2);
}

test "a result at even steps has the curves of the one it is made of" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var r: ir.Report = .init(a);
    const src = "t\nv1 a 0 sin(0 1 1k)\nr1 a b 1k\nr2 b 0 1k\n.control\ntran 10u 1m\nlet w = v(b)*2\nlinearize\nmeas tran m max w\nprint v(b)\n.endc\n.end\n";
    try has(try tr(a, "ngspice", "espice", src, &r), ".tran 10u 1m\n.meas tran m max par('v(b)*2')\n.print tran v(b)\n");
    try reported(&r, .warning, "simctl: 'linearize' is not written");
    try clean(&r);
}

test "runs that are no list are an .alter each, a reset between random numbers is a Monte Carlo" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var r: ir.Report = .init(a);
    const net = "t\nv1 a 0 dc 0\nv2 b 0 dc 0\nr1 a b 1k\n.control\n";
    const out = try tr(a, "ngspice", "espice", net ++ "op\nalter v1 1\nop\nalter v2 1\nop\nalter v1 0\nop\n.endc\n.end\n", &r);
    try clean(&r);
    try has(out, ".op\n.alter\nv1 a 0 dc 1\n.alter\nv2 b 0 dc 1\n.alter\nv1 a 0 dc 0\n.end\n");
    var r2: ir.Report = .init(a);
    const mc = try tr(a, "ngspice", "espice", "t\nv1 a 0 dc 1\nr1 a 0 {agauss(1k,100,3)}\n.control\nlet n = 0\ndowhile n < 50\nreset\nop\n" ++
        "print i(v1)\nlet n = n + 1\nend\n.endc\n.end\n", &r2);
    try clean(&r2);
    try has(mc, ".mc 50\n.op\n.print op i(v1)\n.end\n");
    try reported(&r2, .warning, "its 50 runs of one circuit, each after a reset, are a Monte Carlo of as many");
}

test "a script whose runs hang on a result, or are not one netlist's, is refused whole" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    for ([_][2][]const u8{
        .{ "op\nif v(out) > 0.4\nac dec 1 1 10\nend\n", "'gt' is of a value the script does not know" },
        .{ "tran 1u 1m\nmeas tran x max v(out)\nalter r2 2k\ntran 1u 1m\nmeas tran y max v(out)\n", "what it measures with one value is not what it measures with another" },
        .{ "op\nlet before = v(out)\nalter r2 2k\nop\nlet d = v(out)-before\nprint d\nalter xx 3\nop\n", "no element of the netlist itself is called 'xx'" },
        .{ "foreach x 1 2\nop\n", "a block has no end" },
        .{ "let k = 1\nwhile k > 0\nlet k = k + 1\nend\n", "it goes on for more than 100000 lines" },
    }) |c| {
        var r: ir.Report = .init(a);
        const out = try divider(a, c[0], &r);
        try reported(&r, .@"error", try std.mem.concat(a, u8, &.{ "script: espice says no such script, and half of it would be another answer: ", c[1] }));
        // Its lines are named and left as comments, as before.
        try has(out, "* [sprack] not written: ");
        try testing.expect(std.mem.indexOf(u8, out, ".step") == null);
    }
    // A difference between two runs is no column of either.
    var r: ir.Report = .init(a);
    _ = try divider(a, "op\nlet before = v(out)\nalter r2 2k\nop\nlet d = v(out)-op1.before\nprint d\n", &r);
    try reported(&r, .@"error", "'before' is of a run with other values");
    // A choice between two things to say is none.
    var r2: ir.Report = .init(a);
    try has(try divider(a, "op\nif v(out) > 0.4\necho good\nelse\necho bad\nend\n", &r2), ".op\n.end\n");
    try clean(&r2);
}

test "ngspice lines that were not read: a comment behind a ;, a parameter bare in a source, a path with a variable" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    // Each run in ngspice 47: it takes them, and the value is what stands here.
    var r: ir.Report = .init(a);
    const out = try tr(a, "ngspice", "espice", "t\n.param vdd=1.8 top=2\n.include $KIT/a.inc\n.lib $KIT/b.lib tt\n.temp=100\n" ++
        "v1 a 0 dc vdd;the supply\nv2 b 0 pulse(0 top 0 1n 1n 1u 2u)\nv3 c 0 SINE(0 1 1k) ac 1\nv5 e 0 sin(0 1 1k) ac 1 dc 0\n" ++
        "x1 a b 3bit\n.subckt 3bit a b\nr1 a b rm\n.model rm r(resistance=2k)\n.ends\nrc c 0 1k\nre e 0 1k\n.op\n.end\nrb b 0 1k\n", &r);
    try clean(&r);
    try has(out, "t\n.param vdd=1.8 top=2\n.include \"$KIT/a.inc\"\n.lib \"$KIT/b.lib\" tt\n.temp 100\n" ++
        "v1 a 0 dc {vdd} $ the supply\nv2 b 0 pulse(0 {top} 0 1n 1n 1u 2u)\nv3 c 0 ac 1 sin(0 1 1k)\nv5 e 0 dc 0 ac 1 sin(0 1 1k)\nx1 a b 3bit\n");
    // What stands behind .end is the netlist's too.
    try has(out, ".model rm r r=2k\n.ends 3bit\n");
    try has(out, ".op\nrb b 0 1k\n.end\n");
    // A file is read from the first line too, which is no title then.
    var r3: ir.Report = .init(a);
    try has(try tr(a, "ngspice", "espice", ".include models.inc\nv1 a 0 1\nr1 a 0 1k\n.op\n.end\n", &r3), "untitled\n.include \"models.inc\"\nv1 a 0 dc 1\n");
    // A word that is no parameter of the netlist is none.
    var r2: ir.Report = .init(a);
    _ = try tr(a, "ngspice", "espice", "t\nv1 a 0 dc vddd\nr1 a 0 1k\n.op\n.end\n", &r2);
    try testing.expectEqual(1, r2.countCode(.untranslated));
}

test "a script without its end, with an .end in it, and bare names in the netlist beside it" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    // ngspice 47 runs both scripts; a missing .endc is a warning there too.
    var r: ir.Report = .init(a);
    const out = try tr(a, "ngspice", "espice", "t\n.title The Name\nv1 in 0 dc=1 ac=2\nr1 in out 1k\nr2 out 0 1k\n.save all onoise_spectrum\n.print op out in\n.control\nop\n" ++
        "echo ==== done ====\nprint out\n.end\n.endc\n", &r);
    try clean(&r);
    try has(out, "* .title The Name\nv1 in 0 dc 1 ac 2\n");
    try has(out, ".save all onoise_spectrum\n.print op v(out) v(in)\n.op\n.print op v(out)\n.end\n");
    var r2: ir.Report = .init(a);
    try has(try tr(a, "ngspice", "espice", "t\nv1 in 0 1\nr1 in 0 1k\n.control\nop\nprint in\n.end\n", &r2), ".op\n.print op v(in)\n.end\n");
    try reported(&r2, .warning, "script block is not closed");
    try clean(&r2);
}

test "options that say how ngspice searches and prints are a note into ESpice, and one that ends a run is an error" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var r: ir.Report = .init(a);
    try has(try tr(a, "ngspice", "espice", "t\nv1 a 0 1\nr1 a 0 1k\n.options itl1=500 pivtol=1e-13 noinit seed=3 reltol=1e-4\n.op\n.end\n", &r), ".option reltol=1e-4\n");
    try clean(&r);
    try testing.expectEqual(4, r.countCode(.loss));
    var r2: ir.Report = .init(a);
    _ = try tr(a, "ngspice", "espice", "t\nv1 a 0 1\nr1 a 0 1k\n.options autostop savecurrents\n.op\n.end\n", &r2);
    try testing.expectEqual(2, r2.count(.@"error"));
}
