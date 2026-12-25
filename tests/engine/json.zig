const std = @import("std");
const sprack = @import("sprack");
const testing = std.testing;
const ir = sprack.ir;
const schema = sprack.schema;
const Arena = std.heap.ArenaAllocator;
const helpers = @import("helpers.zig");
const dialects = helpers.dialects;
const readAs = helpers.readAs;
const writeAs = helpers.writeAs;
const has = helpers.has;
const reported = helpers.reported;
const clean = helpers.clean;
const tr = helpers.tr;
const jsonOf = helpers.jsonOf;
const loadedGrammar = helpers.loadedGrammar;
const countKind = helpers.countKind;
const sampleStmt = helpers.sampleStmt;
const viaJson = helpers.viaJson;

test "every kind, every slot, every dialect: written without a crash, and the JSON is the statement" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var count: usize = 0;
    var silent: usize = 0;
    for (schema.table) |info| {
        // Written as text by every dialect, as a comment is (an annotation
        // has a test of its own).
        if (info.kind == .@"opaque" or info.kind == .comment or info.kind == .annotation) continue;
        var only: ?usize = null;
        while (true) {
            _ = arena_state.reset(.retain_capacity);
            var stmts = [_]ir.Stmt{try sampleStmt(a, info.kind, only)};
            const nl: ir.Netlist = .{ .title = "t", .dialect = "sprack", .stmts = &stmts };
            errdefer std.debug.print("kind {s}, slot {?d}\n", .{ @tagName(info.kind), only });
            // The JSON form holds any statement of the vocabulary exactly.
            const json = try jsonOf(a, &nl);
            var rj: ir.Report = .init(a);
            const back = try sprack.json.parseNetlist(a, json, &rj);
            try testing.expectEqual(0, rj.items.items.len);
            try testing.expect(nl.eql(&back));
            try testing.expectEqualStrings(json, try jsonOf(a, &back));
            for (dialects) |to| {
                errdefer std.debug.print("to {s}\n", .{to});
                var r1: ir.Report = .init(a);
                const out = try writeAs(a, to, &nl, &r1);
                // Twice the same, from the JSON the same, and by the grammar
                // compiled at run time the same.
                var r2: ir.Report = .init(a);
                try testing.expectEqualStrings(out, try writeAs(a, to, &back, &r2));
                try testing.expectEqual(r1.items.items.len, r2.items.items.len);
                var r3: ir.Report = .init(a);
                var w: std.Io.Writer.Allocating = .init(a);
                try sprack.write(a, try loadedGrammar(to), &w.writer, &nl, &r3);
                try testing.expectEqualStrings(out, w.written());
                // A kind the dialect has no form for is an error that names
                // the kind; where the grammar says why, the reason is given.
                const g = sprack.find(to).?;
                // (A device with a model may be written as an instance of it: `inst` in `sprack caps`.)
                const as_instance = info.class == .device and g.canWrite(.instance) and schema.slotOf(info.kind, "master") != null;
                // Nothing to write is not a loss: an options statement that is
                // only a heading.
                const empty = info.kind == .options and only != null and std.mem.eql(u8, info.slots[only.?].name, "package");
                // A kind the grammar says changes nothing there (`inert`) is a note.
                // So is a function, which goes out as its body.
                const inert = g.statementInert(info.kind) != null or info.kind == .func;
                if (!g.canWrite(info.kind) and g.movedTo(info.kind) == null and !as_instance and !empty and !inert and r1.count(.@"error") == 0) {
                    std.debug.print("SILENT {s} slot {?d} to {s}\n", .{ @tagName(info.kind), only, to });
                    silent += 1;
                }
                // What it wrote, its own reader takes without a crash.
                var r4: ir.Report = .init(a);
                _ = try readAs(a, to, out, &r4);
                count += 1;
            }
            const next = if (only) |o| o + 1 else 0;
            if (next == info.slots.len) break;
            only = next;
        }
    }
    try testing.expectEqual(0, silent);
    try testing.expect(count > 4000);
}

test "Schemify decks: paths, scopes, control blocks and XSPICE survive the JSON trip" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();

    // Paths survive the JSON trip; pre_osdi, a .control command, stays bare.
    const ng =
        \\t
        \\.lib "models.lib" tt
        \\.include "extra.inc"
        \\AU1 [ clk rst cmp ] [ d_7 eoc ] sar_m
        \\AU2 [ A ] [ y ] dinv
        \\.model dinv d_cosim simulation="dinv.vvp"
        \\.control
        \\pre_osdi amp.osdi
        \\.endc
        \\.control
        \\run
        \\.endc
        \\.end
        \\
    ;
    var r1: ir.Report = .init(a);
    try testing.expectEqualStrings(ng, try viaJson(a, "ngspice", "ngspice", ng, &r1));
    try clean(&r1);
    // A bare relative file name is a path too.
    var r0: ir.Report = .init(a);
    try has(try viaJson(a, "ngspice", "xyce", "t\n.lib models.lib tt\n.include extra.inc\n.end\n", &r0), ".lib \"models.lib\" tt\n.include \"extra.inc\"\n");
    try clean(&r0);
    // XSPICE is ngspice's alone, and the reason says so.
    var r2: ir.Report = .init(a);
    _ = try viaJson(a, "ngspice", "xyce", ng, &r2);
    try reported(&r2, .@"error", "XSPICE code models are ngspice's");

    // Nets are local to a subcircuit: `IN` inside and `in` outside are
    // different nets, not a case collision. In one scope they still are.
    const sc =
        \\t
        \\.subckt inv IN OUT
        \\R1 IN OUT 1k
        \\.ends inv
        \\.subckt buf a y
        \\R1 a y 1k
        \\.ends buf
        \\X1 in out inv
        \\.end
        \\
    ;
    var r5: ir.Report = .init(a);
    const nl = try sprack.json.parseNetlist(a,
        \\{"title":"t","dialect":"sprack","stmts":[
        \\ {"kind":"subckt","name":"inv","ports":["IN","OUT"],"body":[{"kind":"resistor","name":"R1","pos":"IN","neg":"OUT","r":"1k"}]},
        \\ {"kind":"subckt","name":"buf","ports":["a","y"],"body":[{"kind":"resistor","name":"R1","pos":"a","neg":"y","r":"1k"}]},
        \\ {"kind":"instance","name":"X1","nodes":["in","out"],"master":"inv"}]}
    , &r5);
    try testing.expectEqualStrings(sc, try writeAs(a, "ngspice", &nl, &r5));
    try clean(&r5);
    var r6: ir.Report = .init(a);
    _ = try tr(a, "spectre", "ngspice", "// t\nr1 (in Out) resistor r=1k\nr2 (IN out) resistor r=1k\n", &r6);
    try reported(&r6, .@"error", "'in' and 'IN' are different names in the source but the same name in ngspice");
}

test "JSON is the netlist: what a plain string would not read back as is tagged" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    // `sprack read | sprack write` is `sprack translate`. Each of these once
    // came out different: the version as {3.3.0}, the print not written,
    // the model card not at all (a JSON object cannot hold toxref twice).
    const src =
        \\t
        \\.model n3 nmos level=49 version=3.3.0
        \\.model p1 pmos level=54 toxref=1.26n vsat=69000 toxref=1.3n
        \\.print dc -i(vc) vids#branch
        \\R1 a 0 {13}
        \\.end
        \\
    ;
    var r: ir.Report = .init(a);
    const nl = try readAs(a, "ngspice", src, &r);
    const json = try jsonOf(a, &nl);
    // A version and a signal are plain strings; only what would read
    // otherwise is tagged.
    try has(json, "\"params\":{\"version\":\"3.3.0\"}");
    try has(json, "\"params\":[[\"toxref\",\"1.26e-9\"],[\"vsat\",\"69000\"],[\"toxref\",\"1.3e-9\"]]");
    try has(json, "\"signals\":[\"-i(vc)\",\"i(vids)\"]");
    try has(json, "\"r\":{\"expr\":\"13\"}");
    var r2: ir.Report = .init(a);
    const back = try sprack.json.parseNetlist(a, json, &r2);
    try testing.expectEqual(0, r2.items.items.len);
    try testing.expect(nl.eql(&back));
    try testing.expectEqualStrings(try writeAs(a, "ngspice", &nl, &r), try writeAs(a, "ngspice", &back, &r2));
    try has(try writeAs(a, "ngspice", &back, &r2), "t\n.model n3 nmos level=8 version=3.3.0\n.model p1 pmos level=14 toxref=1.26n vsat=69000 toxref=1.3n\n.print dc -i(vc) i(vids)\nR1 a 0 {13}\n");

    // By hand, as the Python package writes it: the same forms, and the
    // tags where a plain string means something else.
    var r3: ir.Report = .init(a);
    const hand = try sprack.json.parseNetlist(a,
        \\{"title":"a \"quoted\" title\twith a tab","stmts":[
        \\ {"kind":"model","name":"m","family":"bsim3","polarity":"n","params":{"version":"3.2.4","word":{"raw":"a.b"},"file":{"str":"m.dat"},"k":{"expr":"13"},"on":true,"n":3,"x":2.5}},
        \\ {"kind":"print","style":"print","analysis":"dc","signals":["v(a)","-i(vc)",{"expr":"v(a)*2"},"all"]},
        \\ {"kind":"param","params":[["a",1],["dev/gauss","0.1"],["b","2"],["dev/gauss","0.2"]]},
        \\ {"kind":"comment","raw":"","blank":true},
        \\ {"kind":"resistor","name":"R1","pos":"a","neg":0,"r":"1k","tail":"back\\slash \u0007"}]}
    , &r3);
    try testing.expectEqual(0, r3.items.items.len);
    const ps = hand.stmts[0].get("params").params;
    try testing.expectEqualStrings("3.2.4", ps[0].val.atom);
    try testing.expectEqualStrings("a.b", ps[1].val.atom);
    try testing.expectEqualStrings("m.dat", ps[2].val.str);
    try testing.expectEqualStrings("13", ps[3].val.expr);
    try testing.expectEqualStrings("yes", ps[4].val.atom);
    try testing.expectEqualStrings("3", ps[5].val.num.digits());
    try testing.expectEqualStrings("2.5", ps[6].val.num.digits());
    const sig = hand.stmts[1].get("signals").list;
    try testing.expect(sig[0] == .atom and sig[1] == .expr and sig[2] == .expr and sig[3] == .atom);
    try testing.expectEqual(4, hand.stmts[2].get("params").params.len);
    // Quotes, backslashes and control characters survive the trip.
    const again = try jsonOf(a, &hand);
    try has(again, "{\"title\":\"a \\\"quoted\\\" title\\twith a tab\"");
    try has(again, "\"tail\":\"back\\\\slash \\u0007\"");
    var r4: ir.Report = .init(a);
    try testing.expectEqualStrings(again, try jsonOf(a, &try sprack.json.parseNetlist(a, again, &r4)));

    // What is wrong is reported with the statement's number, never fatal.
    const bad = [_][2][]const u8{
        .{ "[1,2]", "the top level must be an object with 'stmts'" },
        .{ "{\"stmts\":", "not valid JSON" },
        .{ "{\"stmts\":{}}", "'stmts' and 'body' must be arrays" },
        .{ "{\"stmts\":[7]}", "a statement must be an object" },
        .{ "{\"stmts\":[{\"kind\":\"resistor\",\"name\":[1]}]}", "'name' must be a name" },
        .{ "{\"stmts\":[{\"kind\":\"resistor\",\"params\":7}]}", "'params' must be an object of name: value pairs" },
        .{ "{\"stmts\":[{\"kind\":\"resistor\",\"params\":[[\"a\"]]}]}", "'params' as an array must hold [name, value] pairs" },
        .{ "{\"stmts\":[{\"kind\":\"capacitor\",\"c\":\"10PF\"}]}", "'10PF' is not a number" },
        .{ "{\"stmts\":[{\"kind\":\"subckt\",\"body\":3}]}", "'stmts' and 'body' must be arrays" },
    };
    for (bad) |cs| {
        var rb: ir.Report = .init(a);
        _ = try sprack.json.parseNetlist(a, cs[0], &rb);
        errdefer std.debug.print("{s}\n", .{cs[0]});
        try reported(&rb, .@"error", cs[1]);
    }
}

test "statement dialects are table indices; the JSON keeps the name" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    // Built-ins have fixed indices; a name is interned once, case ignored.
    try testing.expectEqualStrings(sprack.grammars[0].name, sprack.dialectName(1));
    try testing.expectEqual(@as(?u8, 1), try sprack.internDialect(sprack.grammars[0].name));
    const mine = (try sprack.internDialect("MyDialectForTest")).?;
    try testing.expectEqual(@as(?u8, mine), try sprack.internDialect("mydialectfortest"));
    try testing.expect(mine > sprack.dialect_count);
    // A grammar loaded at run time is registered; its statements keep their
    // name through JSON and are its own when written by it.
    var diag: sprack.grammar.Diag = .{};
    const g = try sprack.resolve(a, testing.io, "grammars/ngspice.spgrammar", &diag);
    const json = "{\"title\":\"t\",\"dialect\":\"sprack\",\"stmts\":[{\"kind\":\"options\",\"params\":{\"klu\":null},\"dialect\":\"MyDialectForTest\"}]}";
    var r: ir.Report = .init(a);
    const nl = try sprack.json.parseNetlist(a, json, &r);
    try testing.expectEqual(mine, nl.stmts[0].dialect);
    var j: std.Io.Writer.Allocating = .init(a);
    try sprack.json.writeNetlist(&j.writer, &nl);
    try has(j.written(), "\"dialect\":\"MyDialectForTest\"");
    var aw: std.Io.Writer.Allocating = .init(a);
    try sprack.write(a, g, &aw.writer, &nl, &r);
    try reported(&r, .@"error", "options: 'klu' has no spelling in ngspice");
    // The same statement marked as ngspice's is the loaded grammar's own.
    var r2: ir.Report = .init(a);
    const own = try sprack.json.parseNetlist(a, "{\"title\":\"t\",\"dialect\":\"sprack\",\"stmts\":[{\"kind\":\"options\",\"params\":{\"klu\":null},\"dialect\":\"ngspice\"}]}", &r2);
    var aw2: std.Io.Writer.Allocating = .init(a);
    try sprack.write(a, g, &aw2.writer, &own, &r2);
    try has(aw2.written(), ".options klu\n");
    try clean(&r2);
}

test "a byte that is not UTF-8 is written to JSON as its Latin-1 character" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var report: ir.Report = .init(a);
    // A Latin-1 micro sign, a lone continuation byte, an overlong '/', a
    // UTF-16 surrogate and a sequence cut short; then UTF-8 kept as it is.
    const nl = try readAs(a, "ngspice", "t \xb5 \x80 \xc0\xaf \xed\xa0\x80 \xe2\x82 \xc2\xb5\nR1 a 0 1k\n.end\n", &report);
    const json = try jsonOf(a, &nl);
    try has(json, "\"title\":\"t \\u00b5 \\u0080 \\u00c0\\u00af \\u00ed\\u00a0\\u0080 \\u00e2\\u0082 \xc2\xb5\"");
    var r2: ir.Report = .init(a);
    const back = try sprack.json.parseNetlist(a, json, &r2);
    try testing.expectEqual(0, r2.items.items.len);
    try testing.expectEqualStrings("t \xc2\xb5 \xc2\x80 \xc3\x80\xc2\xaf \xc3\xad\xc2\xa0\xc2\x80 \xc3\xa2\xc2\x82 \xc2\xb5", back.title);
    try testing.expectEqual(nl.stmts.len, back.stmts.len);
}

test "JSON that is not a document reads as nothing; a problem inside one leaves the rest" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var r: ir.Report = .init(a);
    try testing.expect(try sprack.json.parseDocument(a, "{\"stmts\":", &r) == null);
    try testing.expect(try sprack.json.parseDocument(a, "[]", &r) == null);
    try testing.expectEqual(2, r.count(.@"error"));
    const nl = (try sprack.json.parseDocument(a, "{\"stmts\":[{\"kind\":\"zener\"},{\"kind\":\"resistor\",\"name\":\"R1\",\"pos\":\"a\",\"neg\":\"0\",\"r\":\"1k\"}]}", &r)).?;
    try testing.expectEqual(3, r.count(.@"error"));
    try testing.expectEqual(1, countKind(nl, .resistor));
}

test "every field of Env is in its JSON form, and back (#71)" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var report: ir.Report = .init(a);
    const lib = try sprack.json.parseNetlist(a,
        \\{"stmts":[{"kind":"param","params":{"vt":"0.4"}},{"kind":"model","name":"nch","family":"bsim4","params":{"vth0":{"expr":"vt"}}},
        \\ {"kind":"model","name":"rpoly","type":"r3_cmc"},{"kind":"options","wnflag":"1"},
        \\ {"kind":"subckt","name":"cell","params":{"w":"1e-6","l":{"expr":"w*2"}},"body":[
        \\  {"kind":"instance","name":"X1","nodes":["a","b"],"master":"leaf","params":{"k":{"expr":"vt+l"}}},
        \\  {"kind":"isource","name":"I1","pos":"a","neg":"0","dc":"1"}]}]}
    , &report);
    var env: ir.Env = .{};
    try env.absorb(a, lib.stmts);
    for (sprack.grammars) |*g| try sprack.writer.collectReserved(a, g, lib.stmts, &env.params, null);
    try testing.expect(env.params.contains("vt"));
    try testing.expectEqualStrings("bsim4", env.family_of.get("nch").?);
    try testing.expectEqualStrings("r3_cmc", env.modules.get("rpoly").?);
    var listed: std.Io.Writer.Allocating = .init(a);
    try sprack.json.writeEnv(&listed.writer, &env);
    // `provided` is what the command line gives, not what a file declares;
    // `files` counts what was read.
    inline for (@typeInfo(ir.Env).@"struct".field_names) |name| {
        if (comptime std.mem.eql(u8, name, "provided") or std.mem.eql(u8, name, "files")) continue;
        if (std.mem.indexOf(u8, listed.written(), "\"" ++ name ++ "\":") == null) {
            std.debug.print("Env.{s} is not in its JSON form\n", .{name});
            return error.TestUnexpectedResult;
        }
    }
    var r: ir.Report = .init(a);
    const nl = try sprack.json.parseNetlist(a, try std.fmt.allocPrint(a, "{{\"stmts\":[],\"env\":{s}}}", .{listed.written()}), &r);
    var again: std.Io.Writer.Allocating = .init(a);
    try sprack.json.writeEnv(&again.writer, nl.env.?);
    try testing.expectEqualStrings(listed.written(), again.written());
    const cell = nl.env.?.scopes.sub(.{ .atom = "CELL" }).?;
    try testing.expect(cell.derived.contains("l") and cell.header.contains("l") and !cell.derived.contains("w"));
    try testing.expect(cell.used.contains("vt") and cell.calls.contains("leaf") and cell.kinds.contains(.isource));
}

test "a probe is no node, and a node may have a bracket in its name" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const doc = "{{\"stmts\":[{{\"kind\":\"tf\",\"out\":\"{s}\",\"src\":\"V1\"}}]}}";
    var r: ir.Report = .init(a);
    _ = try sprack.json.parseNetlist(a, try a.print(doc, .{"v(out)"}), &r);
    try reported(&r, .@"error", "'v(out)' is a signal, not a node: 'out' takes the node's name");
    var r2: ir.Report = .init(a);
    const nl = try sprack.json.parseNetlist(a, try a.print(doc, .{"ou("}), &r2);
    try testing.expectEqual(0, r2.items.items.len);
    try testing.expectEqualStrings("ou(", nl.stmts[0].get("out").atom);
}
