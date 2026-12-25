const std = @import("std");
const sprack = @import("sprack");
const testing = std.testing;
const Arena = std.heap.ArenaAllocator;

/// A raw file of `rows`, its doubles in `order`.
fn raw(a: std.mem.Allocator, head: []const u8, rows: []const f64, order: std.builtin.Endian) ![]const u8 {
    var w: std.Io.Writer.Allocating = .init(a);
    try w.writer.writeAll(head);
    for (rows) |x| try w.writer.writeInt(u64, @bitCast(x), order);
    return w.written();
}

const tran_head = "Title: t\nDate: today\nPlotname: Transient Analysis\nFlags: real\nNo. Variables: 3\n" ++
    "No. Points: 2\nVariables:\n\t0\ttime\ttime\n\t1\tV(X1:OUT)\tvoltage\n\t2\tN(X1:M1:GM)\tvoltage\nBinary:\n";

test "a raw file in either byte order, under the netlist's names" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    for ([_]std.builtin.Endian{ .little, .big }) |order| {
        const file = try raw(a, tran_head, &.{ 0, 1, 2e-3, 1e-9, 1.5, 3e-3 }, order);
        const plots = try sprack.results.read(a, sprack.find("xyce").?, file);
        try testing.expectEqual(1, plots.len);
        try testing.expectEqualStrings("tran", plots[0].kind);
        try testing.expectEqualStrings("time", plots[0].names[0]);
        try testing.expectEqualStrings("v(x1.out)", plots[0].names[1]);
        try testing.expectEqualStrings("p(x1.m1,gm)", plots[0].names[2]);
        try testing.expectEqualSlices(f64, &.{ 0, 1e-9, 1, 1.5, 2e-3, 3e-3 }, plots[0].data);
    }
}

test "what each simulator calls a node, a current and a device's parameter" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const asked = [_][]const u8{ "v(x1.n)", "i(vd)", "p(x1.m1,gm)" };
    inline for (.{
        .{ "ngspice", [_][]const u8{ "v(x1.n)", "i(vd)", "@m.x1.m1[gm]" } },
        .{ "espice", [_][]const u8{ "v(x1.n)", "i(vd)", "@x1.m1[gm]" } },
        .{ "xyce", [_][]const u8{ "V(X1:N)", "I(VD)", "N(X1:M1:GM)" } },
        .{ "vacask", [_][]const u8{ "x1:n", "vd:flow(br)", "x1:m1.gm" } },
        .{ "spectre", [_][]const u8{ "x1.n", "vd:p", "x1.m1:gm" } },
        .{ "hspice", [_][]const u8{ "v(x1.n)", "i(vd)", "lx7(x1.m1)" } },
    }) |row| for (asked, row[1]) |signal, want|
        try testing.expectEqualStrings(want, (try sprack.results.vectorName(a, sprack.find(row[0]).?, signal)).?);
    try testing.expectEqual(null, try sprack.results.vectorName(a, sprack.find("cdl").?, "v(a)"));
}

test "an AC as text, two plots of one file, and a second with no title" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const file = "Title: t\nPlotname: AC Analysis `ac1'\nFlags: complex\nNo. Variables: 2\nNo. Points: 2\n" ++
        "Variables:\t0\tfreq\tHz\n\t\t1\tout\tV\nValues:\n 0\t1e3,0\n\t0.5,-0.25\n 1\t2e3,0\n\t0.25,-0.5\n" ++
        "Plotname: Operating Point\nFlags: real\nNo. Variables: 1\nNo. Points: 1\nVariables:\n\t0\tout\tV\nValues:\n 0\t0.75\n";
    const plots = try sprack.results.read(a, sprack.find("spectre").?, file);
    try testing.expectEqual(2, plots.len);
    try testing.expectEqualStrings("ac", plots[0].kind);
    try testing.expectEqualStrings("frequency", plots[0].names[0]);
    // The real parts of a column, then its imaginary ones.
    try testing.expectEqualSlices(f64, &.{ 1e3, 2e3, 0, 0, 0.5, 0.25, -0.25, -0.5 }, plots[0].data);
    try testing.expectEqualStrings("op", plots[1].kind);
    try testing.expectEqualStrings("v(out)", plots[1].names[0]);
}

test "ngspice's sweep of a resistor is a dc plot by its title" {
    // ngspice names the axis after what is swept: `.dc r1 1k 3k 2k` gives res-sweep.
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    inline for (.{ .{ "espice", "rload" }, .{ "ngspice", "res-sweep" } }) |row| {
        const file = "Title: t\nPlotname: DC transfer characteristic\nFlags: real\nNo. Variables: 2\nNo. Points: 2\n" ++
            "Variables:\n\t0\t" ++ row[1] ++ "\tvoltage\n\t1\tv(b)\tvoltage\nValues:\n 0\t1e3\n\t0.5\n 1\t3e3\n\t0.75\n";
        const plots = try sprack.results.read(a, sprack.find(row[0]).?, file);
        try testing.expectEqualStrings("dc", plots[0].kind);
        try testing.expectEqualStrings("sweep", plots[0].names[0]);
        try testing.expectEqualSlices(f64, &.{ 1e3, 3e3, 0.5, 0.75 }, plots[0].data);
    }
}

test "HSPICE's POST file: an outer sweep is a plot for each of its values" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var w: std.Io.Writer.Allocating = .init(a);
    const head = "0002000000010000000020010000 a title of words 0 1 1 VOLTS v(d lx7(x1.m1 0:vd $&%#";
    // Two variables, one probe beside the axis; the second a parameter.
    const text = try std.mem.concat(a, u8, &.{ "00020001000100000000", "2001", head[28 .. head.len - 0] });
    try block(&w.writer, text);
    const rows = [_]f64{ 0.5, 0, 1, 7, 0.1, 2, 8, 1e30, 0.6, 0, 3, 9, 0.1, 4, 10, 1e30, 1e30 };
    try block(&w.writer, std.mem.sliceAsBytes(&rows));
    const plots = try sprack.results.read(a, sprack.find("hspice").?, w.written());
    try testing.expectEqual(2, plots.len);
    try testing.expectEqualStrings("dc", plots[0].kind);
    try testing.expectEqualStrings("v(d)", plots[0].names[1]);
    try testing.expectEqualStrings("p(x1.m1,gm)", plots[0].names[2]);
    try testing.expectEqualSlices(f64, &.{ 0, 0.1, 3, 4, 9, 10 }, plots[1].data);
    // As a raw file, and read again by a dialect whose results are one.
    var again: std.Io.Writer.Allocating = .init(a);
    try sprack.results.writeRaw(&again.writer, plots);
    const back = try sprack.results.read(a, sprack.find("ngspice").?, again.written());
    try testing.expectEqualSlices(f64, plots[1].data, back[1].data);
}

fn block(w: *std.Io.Writer, data: []const u8) !void {
    for ([_]u32{ 4, @intCast(data.len / 4), 4, @intCast(data.len) }) |x| try w.writeInt(u32, x, .little);
    try w.writeAll(data);
    try w.writeInt(u32, @intCast(data.len), .little);
}

test "a damaged result file is an error, whatever is cut or changed" {
    var arena_state: Arena = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const file = try raw(a, tran_head, &.{ 0, 1, 2, 3, 4, 5 }, .little);
    var random: std.Random.DefaultPrng = .init(7);
    for ([_][]const u8{ "ngspice", "hspice" }) |d| {
        for (0..file.len) |n| _ = sprack.results.read(a, sprack.find(d).?, file[0..n]) catch continue;
        for (0..2000) |_| {
            const bad = try a.dupe(u8, file);
            for (0..3) |_| bad[random.random().uintLessThan(usize, bad.len)] = random.random().int(u8);
            _ = sprack.results.read(a, sprack.find(d).?, bad) catch continue;
        }
    }
    try testing.expectError(error.Malformed, sprack.results.read(a, sprack.find("ngspice").?, ""));
    try testing.expectError(error.Malformed, sprack.results.read(a, sprack.find("cdl").?, file));
}
