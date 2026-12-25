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
const tr = helpers.tr;
const dumpReport = helpers.dumpReport;
const topo = helpers.topo;

test "topology: capacitor islands, series capacitors and current cutsets have no DC path" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    // A node reached only by a capacitor to ground.
    var r = try topo(a, "vacask", "t\nV1 in 0 1\nR1 in 0 1k\nCm metal 0 1p\n.tran 1p 2n\n.end\n");
    try reported(&r, .@"error", "node 'metal' has no DC path to ground: only Cm reaches it");
    try testing.expectEqual(1, r.items.items.len);
    // A capacitive divider, and an island behind a 0 V source in series.
    r = try topo(a, "vacask", "t\nV1 in 0 1\nC1 in x 1p\nC2 x 0 1p\nC3 in m 1n\nVam m i 0\nC4 i 0 1n\n.tran 1n 10n\n.end\n");
    try reported(&r, .@"error", "node 'x' has no DC path to ground: only C1, C2 reach it");
    try reported(&r, .@"error", "nodes 'm', 'i' have no DC path to ground: only C3, C4 reach them");
    try testing.expectEqual(2, r.items.items.len);
    // Current sources into a node only a capacitor otherwise touches.
    r = try topo(a, "vacask", "t\nI1 0 a 1m\nI2 a b 1m\nR1 b 0 1k\nC1 a 0 1p\n.tran 1n 10n\n.end\n");
    try reported(&r, .@"error", "node 'a' has no DC path to ground: only I1, I2, C1 reach it, which conduct no DC there, and the currents of the sources into it must balance");
    // A MOSFET gate and a controlled source's input conduct nothing.
    r = try topo(a, "vacask", "t\nV1 d 0 1\nM1 d g 0 0 nm\nE1 o 0 g 0 2\nR1 o 0 1k\n.model nm nmos level=1\n.op\n.end\n");
    try reported(&r, .@"error", "node 'g' has no DC path to ground: only M1, E1 reach it");
    // Spectre solves such a node: a warning there.
    r = try topo(a, "spectre", "t\nV1 in 0 1\nC1 in x 1p\nC2 x 0 1p\n.tran 1n 10n\n.end\n");
    try reported(&r, .warning, "node 'x' has no DC path to ground");
    // Where every analysis skips the DC solve, nothing needs a path.
    r = try topo(a, "vacask", "t\nV1 in 0 1\nC1 in x 1p\nC2 x 0 1p\n.tran 1n 10n uic\n.end\n");
    try testing.expectEqual(0, r.items.items.len);
}

test "topology: loops of voltage sources and inductors" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    // An inductor across a source, coupled to another (kinduc_k_exact).
    var r = try topo(a, "vacask", "t\nV1 a 0 ac 1\nL1 a 0 1u\nL2 b 0 1u\nR2 b 0 1e12\nK1 L1 L2 0.3\n.ac lin 1 1meg 1meg\n.end\n");
    try reported(&r, .@"error", "V1, L1 form a loop of voltage sources and inductors through 'a' and '0'");
    try testing.expectEqual(1, r.items.items.len);
    // Sources in parallel, also through a controlled one; a loop of inductors.
    r = try topo(a, "vacask", "t\nV1 a 0 1\nV2 a b 0\nE1 b 0 c 0 1\nR1 c 0 1k\nVi in 0 1\nR3 in p 1k\nL1 p 0 1u\nL2 p q 1u\nL3 q 0 1u\n.op\n.end\n");
    try reported(&r, .@"error", "V1, V2, E1 form a loop of voltage sources through 'b' and '0'");
    try reported(&r, .@"error", "L1, L2, L3 form a loop of inductors through 'q' and '0'");
    try testing.expectEqual(2, r.items.items.len);
    // Each grammar states its own severity: an inductor-only loop is an
    // error in Spectre, a warning in Xyce and nothing in ngspice.
    const lloop = "t\nV1 in 0 1\nR1 in p 1k\nL1 p 0 1u\nL2 p 0 1u\n.op\n.end\n";
    try reported(&(try topo(a, "spectre", lloop)), .@"error", "L1, L2 form a loop of inductors");
    try reported(&(try topo(a, "xyce", lloop)), .warning, "L1, L2 form a loop of inductors");
    var hr: ir.Report = .init(a);
    _ = try tr(a, "hspice", "ngspice", lloop, &hr);
    try testing.expect(!hr.contains(.warning, "form a loop") and !hr.contains(.@"error", "form a loop"));
    // Only one branch of a conditional is in the circuit.
    r = try topo(a, "vacask", "t\n.param big=1\nV1 in 0 1\nR1 in p 1k\n.if (big > 0)\nL1 p 0 1u\n.else\nL1 p 0 1n\n.endif\n.op\n.end\n");
    try testing.expectEqual(0, r.items.items.len);
    // With UIC the transient integrates through the inductors; a loop of
    // sources stays singular.
    r = try topo(a, "vacask", "t\nV1 a 0 1\nL1 a 0 1u\nV2 b 0 1\nV3 b 0 1\nR1 b 0 1\n.tran 1n 10n uic\n.end\n");
    try reported(&r, .@"error", "V2, V3 form a loop of voltage sources");
    try testing.expectEqual(1, r.items.items.len);
}

test "topology: subcircuits carry their DC paths to the instance, and are checked on their own" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    // subckt_params: a and mid conduct, b is behind a capacitor. Between
    // the two instances mid1 has no path; through X3 (a resistor) out has.
    var r = try topo(a, "vacask",
        \\t
        \\.subckt rcf a b r=1k c=1n
        \\R1 a mid {r}
        \\C1 mid b {c}
        \\.ends
        \\.subckt rr a b
        \\R1 a b 1k
        \\.ends
        \\.subckt bad p
        \\R1 p 0 1k
        \\C1 p f 1p
        \\.ends
        \\X1 in mid1 rcf
        \\X2 mid1 out rcf
        \\X3 out 0 rr
        \\X4 in bad
        \\Xu in lost unknown_cell
        \\Vin in 0 1
        \\.tran 1u 0.2m
        \\.end
    );
    try reported(&r, .@"error", "node 'mid1' has no DC path to ground: only X1, X2 reach it");
    try reported(&r, .@"error", "subcircuit 'bad': node 'f' has no DC path to ground: only C1 reaches it");
    // An instance of a cell defined elsewhere joins its terminals.
    try testing.expectEqual(2, r.items.items.len);
    // A global node and ground inside a subcircuit are paths.
    r = try topo(a, "vacask", "t\n.global vdd\n.subckt inv i o\nM1 o i vdd vdd pm\nM2 o i 0 0 nm\n.ends\n.model nm nmos level=1\n.model pm pmos level=1\nX1 a b inv\nVa a 0 1\nVdd vdd 0 1\n.op\n.end\n");
    try testing.expectEqual(0, r.items.items.len);
}

test "topology: no alarm where the netlist does not say enough" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const cases = [_][]const u8{
        // A Verilog-A module may drive its one terminal against ground.
        "t\n.model pm v_pulse rout=1k\nN1 y pm\nC1 y 0 1p\n.tran 1n 10n\n.end\n",
        // A line no rule understood may be the device that gives the path.
        "t\nP1 b 0 port=2 z0=1k\nC2 b 0 1n\n.tran 1n 10n\n.end\n",
        // An RF port has its z0 in series: no loop with the inductor.
        "t\nVp out 0 DC 0 AC 1 portnum 1 z0 50\nL1 out 0 1m\n.ac dec 3 1k 1meg\n.end\n",
        // An .alter's redefinition replaces the source; it is not a second one.
        "t\nV1 a 0 1\nR1 a 0 1k\n.op\n.alter\nV1 a 0 2\n.end\n",
        // A subcircuit's path through a behavioural source, a Verilog-A
        // module or an unknown cell is no source path; nor one in a body
        // no rule understood.
        "t\n.subckt bs p n\nB1 p n V={1}\n.ends\n.subckt un p n\nXu p n elsewhere\n.ends\n.subckt op p n\n.foo bar\nV1 p n 1\n.ends\nV1 a 0 1\nX1 a 0 bs\nX2 a 0 un\nX3 a 0 op\n.op\n.end\n",
        // A source in series between two ports of a subcircuit, and a
        // source to ground behind a resistor: no loop with the parent's.
        "t\n.subckt sr p n\nV1 p m 0\nR1 m n 1k\nV2 k 0 1\nR2 k p 1k\n.ends\nV1 a 0 1\nX1 a 0 sr\n.op\n.end\n",
    };
    for (cases) |src| {
        const r = try topo(a, "vacask", src);
        if (r.items.items.len != 0) {
            dumpReport(&r);
            return error.TestUnexpectedReport;
        }
    }
}

test "topology: a loop through subcircuit instances, one and two levels down" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const lib =
        \\.subckt ref p n
        \\Vr p n 1
        \\.ends
        \\.subckt wrap a b
        \\X2 a b ref
        \\.ends
        \\.subckt ind a b
        \\L1 a m 1u
        \\Vm m b 0
        \\.ends
        \\.subckt choke a b
        \\L1 a b 1u
        \\.ends
        \\.subckt gref p
        \\Vg p 0 1
        \\.ends
        \\
    ;
    // A source in the parent, one in the subcircuit, one level down.
    var r = try topo(a, "vacask", "t\n" ++ lib ++ "V1 in 0 1\nX1 in 0 ref\n.op\n.end\n");
    try reported(&r, .@"error", "V1, X1(in,0) form a loop of voltage sources through 'in' and '0'");
    try testing.expectEqual(1, r.items.items.len);
    // Two levels down, between two parent sources.
    r = try topo(a, "vacask", "t\n" ++ lib ++ "V1 a 0 1\nXw a b wrap\nV2 b 0 1\n.op\n.end\n");
    try reported(&r, .@"error", "V1, Xw(a,b), V2 form a loop of voltage sources through 'b' and '0'");
    try testing.expectEqual(1, r.items.items.len);
    // A subcircuit's source to its ground.
    r = try topo(a, "vacask", "t\n" ++ lib ++ "V1 a 0 1\nXg a gref\n.op\n.end\n");
    try reported(&r, .@"error", "V1, Xg(a,0) form a loop of voltage sources");
    // A path of a source and an inductor; one of inductors only.
    r = try topo(a, "vacask", "t\n" ++ lib ++ "V1 a 0 1\nX1 a 0 ind\nV2 c 0 1\nR2 c p 1k\nL2 p 0 1u\nX2 p 0 choke\n.op\n.end\n");
    try reported(&r, .@"error", "V1, X1(a,0) form a loop of voltage sources and inductors through 'a' and '0'");
    try reported(&r, .@"error", "L2, X2(p,0) form a loop of inductors through 'p' and '0'");
    try testing.expectEqual(2, r.items.items.len);
    // ngspice has no inductor-loop rule; Xyce warns on it.
    const lsrc = "t\n" ++ lib ++ "V2 c 0 1\nR2 c p 1k\nL2 p 0 1u\nX2 p 0 choke\n.op\n.end\n";
    try testing.expectEqual(0, (try topo(a, "ngspice", lsrc)).items.items.len);
    try reported(&(try topo(a, "xyce", lsrc)), .warning, "form a loop of inductors");
    // A loop inside a subcircuit is reported there, not again at each instance.
    r = try topo(a, "vacask", "t\n.subckt dbl p n\nV1 p n 1\nV2 p n 1\n.ends\nX1 a 0 dbl\nR1 a 0 1k\nX2 b 0 dbl\nR2 b 0 1k\n.op\n.end\n");
    try reported(&r, .@"error", "subcircuit 'dbl': V1, V2 form a loop of voltage sources");
    try testing.expectEqual(1, r.items.items.len);
}

test "a deck with no analysis reports no topology; the analyses a rule lists gate it" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    // A cell netlisted on its own (Schemify's inv.shcomp): its input is
    // driven by whatever uses it, and nothing solves it as it stands.
    const inv = "t\n.global vdd!\nMMN Y A 0 0 nm\nMMP Y A vdd! vdd! pm\n.model nm nmos level=1\n.model pm pmos level=1\n";
    try testing.expectEqual(0, (try topo(a, "vacask", inv ++ ".end\n")).items.items.len);
    try testing.expectEqual(0, (try topo(a, "vacask", "t\nV1 a 0 1\nV2 a 0 1\nC1 a x 1p\n.end\n")).items.items.len);
    // An operating point fails on it in VACASK.
    try reported(&(try topo(a, "vacask", inv ++ ".op\n.end\n")), .@"error", "node 'A' has no DC path to ground: only MMN, MMP reach it");
    // VACASK's transient solves the operating point first, and fails on an
    // island.
    const island = "t\nV1 in 0 1\nC1 in x 1p\nC2 x 0 1p\n.tran 1n 10n\n.end\n";
    try reported(&(try topo(a, "vacask", island)), .@"error", "node 'x' has no DC path to ground");
    // LTspice logs an error on an unbalanced current cutset in every
    // analysis that solves an operating point: a transient without UIC too.
    try reported(&(try topo(a, "ltspice", "t\nI1 0 a 1m\nR1 b 0 1k\nC1 a b 1p\n.tran 1n 10n\n.end\n")), .@"error", "node 'a' has no DC path to ground");
    // A loop needs only some analysis.
    try reported(&(try topo(a, "xyce", "t\nV1 a 0 1\nV2 a 0 1\n.tran 1n 10n\n.end\n")), .@"error", "V1, V2 form a loop of voltage sources");
}

test "statements all read in the target's dialect are not translated: no topology report" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var report: ir.Report = .init(a);
    // As Python's `code(..., "xyce")` builds it: a netlist of no dialect,
    // each statement tagged with the one it was read in.
    var nl = try readAs(a, "xyce", "t\nV1 in 0 1\nC1 in x 1p\nC2 x 0 1p\n.op\n.end\n", &report);
    nl.dialect = "sprack";
    const xyce = (try sprack.internDialect("xyce")).?;
    for (nl.stmts) |*s| s.dialect = xyce;
    _ = try writeAs(a, "xyce", &nl, &report);
    try testing.expect(!report.contains(.warning, "DC path"));
    // One statement from another dialect makes it a translation.
    nl.stmts[1].dialect = (try sprack.internDialect("ngspice")).?;
    _ = try writeAs(a, "xyce", &nl, &report);
    try reported(&report, .warning, "node 'x' has no DC path to ground");
}

test "a current cutset follows its own requires line: not under a UIC transient" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const cut = "t\nI1 0 a 1m\nR1 b 0 1k\nC1 a b 1p\n";
    try testing.expectEqual(0, (try topo(a, "ltspice", cut ++ ".tran 1n 10n uic\n.end\n")).items.items.len);
    try reported(&(try topo(a, "ltspice", cut ++ ".op\n.end\n")), .@"error", "node 'a' has no DC path to ground: only I1, C1 reach it, which conduct no DC there, and the currents of the sources into it must balance; LTspice logs an error and solves on");
    try reported(&(try topo(a, "ltspice", cut ++ ".tran 1n 10n\n.end\n")), .@"error", "LTspice logs an error and solves on");
    // A UIC transient beside an operating point: the operating point reports it.
    try reported(&(try topo(a, "ltspice", cut ++ ".tran 1n 10n uic\n.op\n.end\n")), .@"error", "node 'a' has no DC path to ground");
    // A grammar with no cutset line reports it under its dc-path rule.
    try reported(&(try topo(a, "hspice", cut ++ ".tran 1n 10n\n.end\n")), .warning, "the currents of the sources into it must balance; HSPICE solves it");
}

test "a requires line with an analysis list checks only those analyses" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const io = testing.io;
    // The mini grammar of docs/adding-a-simulator.md, and one line.
    const mini = try std.Io.Dir.cwd().readFileAlloc(io, "docs/examples/mini.spgrammar", a, .unlimited);
    const src = try std.fmt.allocPrint(a, "{s}\nrequires dc-path error [op dc ac] : mini's operating point fails on a node with no DC path\n", .{mini});
    var diag: sprack.grammar.Diag = .{};
    const g = try sprack.grammar.compile(a, src, "mini.spgrammar", &diag);
    const island = "t\nV1 a 0 dc 1\nC1 a b 1u\nC2 b 0 1u\n";
    for ([_]struct { []const u8, bool }{ .{ ".tran 1n 1u\n", false }, .{ ".op\n", true } }) |case| {
        var r: ir.Report = .init(a);
        const nl = try sprack.read(a, sprack.find("ngspice").?, try std.fmt.allocPrint(a, "{s}{s}.end\n", .{ island, case[0] }), &r);
        var w: std.Io.Writer.Allocating = .init(a);
        try sprack.write(a, &g, &w.writer, &nl, &r);
        try testing.expectEqual(case[1], r.contains(.@"error", "mini's operating point fails on a node with no DC path"));
    }
}
