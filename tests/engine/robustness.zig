const std = @import("std");
const sprack = @import("sprack");
const testing = std.testing;
const ir = sprack.ir;
const Arena = std.heap.ArenaAllocator;
const helpers = @import("helpers.zig");
const dialects = helpers.dialects;
const core_ngspice = helpers.core_ngspice;
const core_spectre = helpers.core_spectre;
const core_vacask = helpers.core_vacask;
const sample = helpers.sample;
const readAs = helpers.readAs;
const writeAs = helpers.writeAs;
const has = helpers.has;
const reported = helpers.reported;
const anyInput = helpers.anyInput;
const translateOnce = helpers.translateOnce;
const fuzzOne = helpers.fuzzOne;
const tr0 = helpers.tr0;
const fuzzJson = helpers.fuzzJson;
const fuzzGrammar = helpers.fuzzGrammar;
const fuzzProject = helpers.fuzzProject;
const fuzzed_grammars = helpers.fuzzed_grammars;
const Counting = helpers.Counting;
const stream_deck = helpers.stream_deck;

test "out of memory at any allocation comes back as that: no crash, no leak" {
    // The large temporary tables too (`ir.big`), which are freed by hand.
    const big = ir.big;
    defer ir.big = big;
    // The samples are read whole (each has a sweep); `stream_deck` is
    // written as a stream, with the tables that keeps outside the arena.
    for ([_][3][]const u8{
        .{ "ngspice", "spectre", "" },          .{ "spectre", "vacask", "" },           .{ "vacask", "hspice", "" },           .{ "hspice", "xyce", "" },
        .{ "ngspice", "ltspice", stream_deck }, .{ "ngspice", "spectre", stream_deck }, .{ "ngspice", "vacask", stream_deck },
    }) |pair| {
        errdefer std.debug.print("{s} -> {s}\n", .{ pair[0], pair[1] });
        const src = if (pair[2].len > 0) pair[2] else sample(pair[0]);
        var failing: testing.FailingAllocator = .init(testing.allocator, .{});
        ir.big = failing.allocator();
        const entries = try translateOnce(failing.allocator(), pair[0], pair[1], src);
        const n = failing.alloc_index;
        try testing.expect(n > 10);
        for (0..n) |i| {
            failing = .init(testing.allocator, .{ .fail_index = i });
            ir.big = failing.allocator();
            // (What is not freed, `testing.allocator` reports when the test ends.)
            // (The output buffer running out is the writer's own error.)
            const got = translateOnce(failing.allocator(), pair[0], pair[1], src) catch |e| {
                try testing.expect(e == error.OutOfMemory or e == error.WriteFailed);
                continue;
            };
            // A run that comes back at all lost no report entry on the way.
            try testing.expectEqual(entries, got);
        }
    }
}

test "a report entry that finds no memory fails the reading or the writing, whatever else succeeded" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    // Each of these has something to report; the report alone is out of memory.
    var fba: std.heap.FixedBufferAllocator = .init(&.{});
    var r1: ir.Report = .init(fba.allocator());
    try testing.expectError(error.OutOfMemory, readAs(a, "spectre", "// t\nsubckt s (a b)\nr1 (a b) resistor r=1k\n", &r1));
    try testing.expect(r1.lost and r1.items.items.len == 0);

    var r2: ir.Report = .init(a);
    const nl = try readAs(a, "ngspice", "t\n.bogus 1\n.end\n", &r2);
    try testing.expectEqual(0, r2.items.items.len);
    var r3: ir.Report = .init(fba.allocator());
    try testing.expectError(error.OutOfMemory, writeAs(a, "xyce", &nl, &r3));

    var r4: ir.Report = .init(fba.allocator());
    try testing.expectError(error.OutOfMemory, sprack.json.parseNetlist(a, "{\"stmts\":[{\"kind\":\"zener\"}]}", &r4));

    // A netlist translated as a stream (null: it was).
    const ng = sprack.find("ngspice").?;
    const xy = sprack.find("xyce").?;
    var aw: std.Io.Writer.Allocating = .init(a);
    var r5: ir.Report = .init(a);
    try testing.expectEqual(null, try sprack.stream.translate(a, ng, xy, "t\n.bogus 1\n.end\n", &aw.writer, &r5, &sprack.caps, .{ .whole = false }));
    try testing.expect(r5.items.items.len > 0);
    var r6: ir.Report = .init(fba.allocator());
    try testing.expectError(error.OutOfMemory, sprack.stream.translate(a, ng, xy, "t\n.bogus 1\n.end\n", &aw.writer, &r6, &sprack.caps, .{ .whole = false }));
}

test "readers survive truncated and foreign input" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    for (dialects) |reader_name| {
        for (dialects) |sample_name| {
            const text = sample(sample_name);
            var n: usize = 0;
            while (n <= text.len) : (n += 3) {
                _ = arena_state.reset(.retain_capacity);
                var report: ir.Report = .init(a);
                const nl = try readAs(a, reader_name, text[0..n], &report);
                // Whatever was read can also be written, in every dialect.
                for (dialects) |to| _ = try writeAs(a, to, &nl, &report);
            }
        }
    }
}

test "a title with a comment in it outlives the reader" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var r: ir.Report = .init(a);
    const nl = try readAs(a, "vacask", "amp /* v2 */ stage\nr1 (a 0) resistor r=1k\n", &r);
    try testing.expectEqualStrings("amp  stage", nl.title);
    try has(try writeAs(a, "ngspice", &nl, &r), "amp  stage\n");
}

test "fuzz: any bytes in, no crash" {
    try testing.fuzz({}, fuzzOne, .{ .corpus = &.{ core_ngspice, core_spectre, core_vacask, "\x00+\\\n+ ( = = )\n{'\"[", ".ic v(a)=1 v(\n.print tran v(a,b) i(\n.func f(x,\n.options a b=\n" } });
}

test "fuzz: any bytes as JSON, no crash" {
    try testing.fuzz({}, fuzzJson, .{ .corpus = &.{
        "{\"title\":\"t\",\"dialect\":\"ngspice\",\"stmts\":[{\"kind\":\"resistor\",\"name\":\"R1\",\"pos\":\"a\",\"neg\":\"0\",\"r\":\"1e3\"},{\"kind\":\"tran\",\"step\":\"1e-9\",\"stop\":\"1e-6\"}]}",
        "{\"title\":\"t\",\"stmts\":[{\"kind\":\"subckt\",\"name\":\"s\",\"ports\":[\"a\"],\"body\":[{\"kind\":\"subckt\",\"name\":\"t\",\"body\":[]}]}]}",
        "{\"stmts\":[{\"kind\":\"param\",\"params\":{\"a\":\"1+\",\"b\":{\"str\":\"x\"}}}]}",
        "[]",
        "{\"stmts\":",
    } });
}

test "fuzz: any bytes as a grammar, no crash" {
    try testing.fuzz({}, fuzzGrammar, .{ .corpus = &.{
        "dialect f\nlexer\n  case insensitive\n  title yes\n  comment line \"*\"\nend\nrule resistor = name~\"R\" pos neg r\nrule op = \".op\"\n",
        "dialect f\nlexer\nend\nblock subckt\n  open \".subckt\" name ports*\n  close \".ends\"\nend\ndefine x = ( a | b )\n",
        "dialect f\nlexer\nend\nmodels\n  mos1 n = nmos level=1 | nmos !level\nend\n",
    } });
}

test "fuzz: any tree of includes, no crash" {
    try testing.fuzz({}, fuzzProject, .{ .corpus = &.{ "", "\x00\x01\x02", "\x81\xc2\x83\x04\x05\x06", "\x01\x01\x01\x01\x01\x01" } });
}

test "20,000 randomly damaged netlists, no crash" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    // A fixed seed in `zig build test`; the nightly job gives its own
    // (SPRACK_FUZZ_SEED), printed when the test fails.
    const seed: u64 = blk: {
        const v = testing.environ.getAlloc(a, "SPRACK_FUZZ_SEED") catch break :blk 0x5eed;
        break :blk std.fmt.parseInt(u64, v, 0) catch 0x5eed;
    };
    errdefer std.debug.print("20,000 damaged netlists: seed 0x{x}\n", .{seed});
    var prng: std.Random.DefaultPrng = .init(seed);
    const rnd = prng.random();
    const junk = "\n\n+\\ ()=={}'\"[],.$;*/ \t0123456789eEkKmMuU_abcXVR^?:";
    const extra = "\n.options reltol=1e-3 method=gear klu\n.ic v(out)=1\n.save v(out) i(V1)\n.print tran v(in,out)\n.func f(x) {x*2}\nB1 out 0 V={f(v(in))^2}\n.meas tran m1 max v(out)\n";
    var buf: [4096]u8 = undefined;
    for (0..20_000) |i| {
        _ = arena_state.reset(.retain_capacity);
        const from = dialects[i % dialects.len];
        const base = sample(dialects[rnd.uintLessThan(usize, dialects.len)]);
        @memcpy(buf[0..base.len], base);
        @memcpy(buf[base.len..][0..extra.len], extra);
        const len = base.len + extra.len;
        for (0..rnd.intRangeAtMost(usize, 1, 12)) |_| {
            buf[rnd.uintLessThan(usize, len)] = junk[rnd.uintLessThan(usize, junk.len)];
        }
        var report: ir.Report = .init(a);
        const nl = try readAs(a, from, buf[0..len], &report);
        const to = dialects[rnd.uintLessThan(usize, dialects.len)];
        const out = try writeAs(a, to, &nl, &report);
        // One in eight also keeps what holds for any input.
        errdefer std.debug.print("\niteration {d}, {s} -> {s}:\n{s}\n", .{ i, from, to, buf[0..len] });
        if (i % 8 == 0) _ = try anyInput(a, from, to, buf[0..len], out);
    }
}

test "fuzz: mutated grammars are refused with a diagnostic" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    for (fuzzed_grammars) |cs| {
        var diag: sprack.grammar.Diag = .{};
        try testing.expectError(error.BadGrammar, sprack.grammar.compile(arena_state.allocator(), cs.src, "f.spgrammar", &diag));
        try has(diag.msg, cs.msg);
    }
}

test "fuzz: deeply nested grammar groups are refused, not a stack overflow" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    // 5000 `[` overflowed the stack; a chain of defines recurses the same way.
    for (0..2) |case| {
        var src: std.ArrayList(u8) = .empty;
        try src.appendSlice(a, "dialect x\nlexer\nend\n");
        if (case == 0) {
            try src.appendSlice(a, "rule resistor = name pos neg r");
            for (0..5000) |_| try src.appendSlice(a, " [");
            try src.append(a, '\n');
        } else {
            try src.appendSlice(a, "define d0 = r\n");
            for (1..5000) |i| try src.print(a, "define d{d} = <d{d}>\n", .{ i, i - 1 });
            try src.appendSlice(a, "rule resistor = name pos neg <d4999>\n");
        }
        var diag: sprack.grammar.Diag = .{};
        try testing.expectError(error.BadGrammar, sprack.grammar.compile(a, src.items, "f.spgrammar", &diag));
        try has(diag.msg, "groups nested more than 100 deep");
    }
}

test "limits: blocks and JSON nested deeper than 100 are refused, not a stack overflow" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    // 30,000 nested .subckt overflowed the stack and 3,000 took 316 MiB;
    // 150 are enough to pass the limit. The same in Spectre and for .if.
    for ([_][3][]const u8{
        .{ "ngspice", ".subckt s{d} a\n", ".ends\n" },
        .{ "ngspice", ".if (1)\n", ".endif\n" },
        .{ "spectre", "subckt s{d} (a)\n", "ends\n" },
    }) |c| {
        var src: std.ArrayList(u8) = .empty;
        try src.appendSlice(a, if (std.mem.eql(u8, c[0], "spectre")) "simulator lang=spectre\n" else "t\n");
        for (0..150) |i| {
            if (std.mem.indexOf(u8, c[1], "{d}")) |at| try src.print(a, "{s}{d}{s}", .{ c[1][0..at], i, c[1][at + 3 ..] }) else try src.appendSlice(a, c[1]);
        }
        for (0..150) |_| try src.appendSlice(a, c[2]);
        var r: ir.Report = .init(a);
        _ = try readAs(a, c[0], src.items, &r);
        try reported(&r, .@"error", "blocks nested more than 100 deep");
        var r2: ir.Report = .init(a);
        _ = try sprack.translateAlloc(a, c[0], "xyce", src.items, &r2);
        try testing.expect(r2.hasErrors());
    }
    // A JSON body and a JSON list, 150 deep.
    var body: std.ArrayList(u8) = .empty;
    try body.appendSlice(a, "{\"title\":\"t\",\"dialect\":\"ngspice\",\"stmts\":[");
    for (0..150) |i| try body.print(a, "{{\"kind\":\"subckt\",\"name\":\"s{d}\",\"ports\":[\"a\"],\"body\":[", .{i});
    for (0..150) |_| try body.appendSlice(a, "]}");
    try body.appendSlice(a, "]}");
    var r3: ir.Report = .init(a);
    _ = try sprack.json.parseNetlist(a, body.items, &r3);
    try reported(&r3, .@"error", "nested more than 100 deep: what is deeper is not read");
    var list: std.ArrayList(u8) = .empty;
    try list.appendSlice(a, "{\"title\":\"t\",\"stmts\":[{\"kind\":\"param\",\"params\":{\"p\":");
    for (0..150) |_| try list.append(a, '[');
    try list.append(a, '1');
    for (0..150) |_| try list.append(a, ']');
    try list.appendSlice(a, "}}]}");
    var r4: ir.Report = .init(a);
    _ = try sprack.json.parseNetlist(a, list.items, &r4);
    try reported(&r4, .@"error", "nested more than 100 deep");
}

test "a define that doubles at each level is refused, not expanded" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    // 1 KB of grammar that asked for 2^40 nodes.
    var src: std.ArrayList(u8) = .empty;
    try src.appendSlice(a, "dialect x\nlexer\nend\ndefine d0 = r\n");
    for (1..41) |i| try src.print(a, "define d{d} = <d{d}> <d{d}>\n", .{ i, i - 1, i - 1 });
    try src.appendSlice(a, "rule resistor = name pos neg <d40>\n");
    var diag: sprack.grammar.Diag = .{};
    try testing.expectError(error.BadGrammar, sprack.grammar.compile(a, src.items, "f.spgrammar", &diag));
    try has(diag.msg, "f.spgrammar:45: more than 10000 nodes, defines expanded");
}

test "fuzz: a model or device without a name is reported, not written" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    // A mutated grammar whose model rule lost its name, and the same
    // statement from JSON, crashed every writer.
    var diag: sprack.grammar.Diag = .{};
    const g = try sprack.grammar.compile(a, "dialect x\nlexer\nend\nrule model = \".model\" type {...params?}\n", "f.spgrammar", &diag);
    var report: ir.Report = .init(a);
    const nl = try sprack.read(a, &g, "t\n.model nmos level=1\n", &report);
    const from_json = try sprack.json.parseNetlist(a, "{\"title\":\"t\",\"dialect\":\"ngspice\",\"stmts\":[{\"kind\":\"model\",\"type\":\"nmos\"},{\"kind\":\"mosfet\",\"master\":\"m\"}]}", &report);
    for (dialects) |to| {
        _ = try writeAs(a, to, &nl, &report);
        _ = try writeAs(a, to, &from_json, &report);
    }
    try reported(&report, .@"error", "model: a statement without a name cannot be written");
    try reported(&report, .@"error", "mosfet: a statement without a name cannot be written");
}

test "fuzz: a statement of thousands of repeated words does not overflow the stack" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    // `( freqs )+` recursed once per word: 3000 of them overflowed an 8 MB stack.
    var src: std.ArrayList(u8) = .empty;
    try src.appendSlice(a, "t\n.hb tones=");
    for (0..20_000) |_| try src.appendSlice(a, "1 ");
    try src.appendSlice(a, "\n.hb tones=1k 2k nharms=3 3\n.end\n");
    for (dialects) |from| {
        var report: ir.Report = .init(a);
        const nl = try readAs(a, from, src.items, &report);
        for (dialects) |to| _ = try writeAs(a, to, &nl, &report);
    }
    // The statement too long to match is kept as text; the next one still reads.
    var report: ir.Report = .init(a);
    const nl = try readAs(a, "hspice", src.items, &report);
    try testing.expectEqual(.@"opaque", nl.stmts[0].kind);
    try testing.expectEqual(.hb, nl.stmts[1].kind);
}

test "fuzz: long grammar lists compile in linear memory" {
    // A pattern of 3000 words, and 2000 function names on 100 lines, once
    // took O(n^2) memory: about 600 MB and 60 MB here.
    var src: std.ArrayList(u8) = .empty;
    defer src.deinit(testing.allocator);
    const buf = try testing.allocator.alloc(u8, 4 << 20);
    defer testing.allocator.free(buf);
    for (0..2) |case| {
        src.clearRetainingCapacity();
        try src.appendSlice(testing.allocator, "dialect x\nlexer\nend\n");
        if (case == 0) {
            try src.appendSlice(testing.allocator, "rule resistor = name~\"R\" pos neg r");
            for (0..3000) |_| try src.appendSlice(testing.allocator, " \"x\"");
        } else {
            try src.appendSlice(testing.allocator, "functions\n");
            for (0..100) |_| try src.appendSlice(testing.allocator, "  same abs min max sqrt exp pow pwr floor ceil int sgn sin cos tan asin acos atan sinh cosh tanh\n");
            try src.appendSlice(testing.allocator, "end\n");
        }
        var fba: std.heap.FixedBufferAllocator = .init(buf);
        var diag: sprack.grammar.Diag = .{};
        _ = try sprack.grammar.compile(fba.allocator(), src.items, "f.spgrammar", &diag);
    }
}

// A large netlist is mostly short device lines. The tokens of the whole
// file (5x its size), dense slot arrays and lower-cased copies of every
// name once made a translation take 16 times the size of its input.
test "translation memory stays a small multiple of the input" {
    var src: std.Io.Writer.Allocating = .init(testing.allocator);
    defer src.deinit();
    const w = &src.writer;
    try w.writeAll("* RC mesh\n.param rval=1k\nV1 n0_0 0 PULSE(0 1.8 0 10p 10p 1n 2n)\n");
    const n = 120;
    for (0..n) |i| for (0..n) |j| {
        if (j + 1 < n) try w.print("R{d}_{d}h n{d}_{d} n{d}_{d} {{rval*1.01}}\n", .{ i, j, i, j, i, j + 1 });
        if (i + 1 < n) try w.print("R{d}_{d}v n{d}_{d} n{d}_{d} 1.5k\n", .{ i, j, i, j, i + 1, j });
        try w.print("C{d}_{d} n{d}_{d} 0 1f $ cap\n", .{ i, j, i, j });
    };
    try w.writeAll(".tran 1p 10n\n.end\n");
    const input = src.written();

    for ([_][]const u8{ "spectre", "xyce" }) |to| {
        var count: Counting = .{ .child = std.heap.page_allocator };
        const saved = ir.big;
        ir.big = count.allocator();
        defer ir.big = saved;
        var arena_state: std.heap.ArenaAllocator = .init(count.allocator());
        defer arena_state.deinit();
        var report: ir.Report = .init(arena_state.allocator());
        var sink: std.Io.Writer.Discarding = .init(&.{});
        // As one of `stream_from` bytes or more is: a smaller one is read whole.
        const stream: sprack.stream.Options = .{ .whole = false };
        _ = try sprack.stream.translate(arena_state.allocator(), sprack.find("ngspice").?, sprack.find(to).?, input, &sink.writer, &report, &sprack.caps, stream);
        // Measured: 0.71x to Spectre and to Xyce, beside the input, which
        // is not counted here; it was 11.55x and 11.74x when the netlist
        // was read whole. This counts whole arena chunks, untouched pages
        // too; the peak RSS of a 111 MiB mesh is 1.5x, input included.
        if (count.peak * 10 > 8 * input.len) {
            std.debug.print("to {s}: peak {d} bytes for {d} of input\n", .{ to, count.peak, input.len });
            return error.TooMuchMemory;
        }
    }
}

test "a stream writes what the whole netlist does" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    for ([_][]const u8{ "spectre", "xyce", "hspice", "vacask", "ltspice" }) |to| {
        var out: [2][]const u8 = undefined;
        var rep: [2][]const ir.Diag = undefined;
        for ([_]bool{ true, false }, 0..) |whole, i| {
            var report: ir.Report = .init(a);
            var aw: std.Io.Writer.Allocating = .init(a);
            const why = try sprack.stream.translate(a, sprack.find("ngspice").?, sprack.find(to).?, stream_deck, &aw.writer, &report, &sprack.caps, .{ .whole = whole });
            if (!whole) try testing.expectEqual(null, why);
            out[i] = aw.written();
            rep[i] = report.items.items;
        }
        try testing.expectEqualStrings(out[0], out[1]);
        try testing.expect(rep[0].len > 0);
        try testing.expectEqual(rep[0].len, rep[1].len);
        for (rep[0], rep[1]) |x, y| {
            try testing.expectEqualStrings(x.msg, y.msg);
            try testing.expectEqual(x.line, y.line);
            try testing.expectEqual(x.sev, y.sev);
        }
    }
}

test "parentheses that do not pair are text, not a crash" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    // A `)` with nothing open: once a counter that went below zero (an
    // integer overflow in ReleaseSafe).
    var r1: ir.Report = .init(a);
    _ = try tr0(a, "ngspice", "xyce", "t\n.param a=1 b=2\n.if (a)) (b)\nr1 1 0 1k\n.endif\n.end\n", &r1);
    var r2: ir.Report = .init(a);
    _ = try tr0(a, "spectre", "ngspice", "simulator lang=spectre\nparameters x=(a[))]b)\nr1 (1 0) resistor r=x\n", &r2);
    // Two groups side by side are not one: `(a) (b)` keeps its parentheses.
    try testing.expectEqualStrings("(a) (b)", sprack.lexer.unwrapWhole("(a) (b)"));
    try testing.expectEqualStrings("a) (b", sprack.lexer.unwrapWhole("((a) (b))")[1..6]);
    try testing.expectEqualStrings("a+b", sprack.lexer.unwrapWhole("(a+b)"));
}
