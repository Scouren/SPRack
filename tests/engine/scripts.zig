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
    // The temperature, the angle's unit, a variable read later, the way to the operating point
    // (`optran 0 0 0 10n 1u 0` moves a slow one), and a word ngspice does not know.
    for ([_][]const u8{ "set temp=85", "set units=degrees", "set x=3", "optran 0 0 0 10n 1u 0", "colour red" }) |line| {
        var r3: ir.Report = .init(a);
        _ = try divider(a, try std.mem.concat(a, u8, &.{ line, "\nop\n" }), &r3);
        try testing.expectEqual(1, r3.count(.@"error"));
        try reported(&r3, .@"error", try std.mem.concat(a, u8, &.{ "simctl: '", line }));
    }
}
