//! `run <program> ... end`: how the simulator of a dialect is run, and what
//! its result file calls the things a netlist records.

const std = @import("std");
const context = @import("context.zig");
const tables = @import("tables.zig");
const types = @import("types.zig");
const C = context.C;
const Error = context.Error;
const Lines = context.Lines;
const args = context.args;
const Grammar = tables.Grammar;
const Run = types.Run;

const Word = enum {
    version,
    command,
    all,
    plugin,
    log,
    raw,
    format,
    option,
    save,
    sweep,
    case,
    alias,
    vector,
};

pub fn run(c: *C, g: *Grammar, lines: *Lines, program: []const u8) Error!void {
    if (program.len == 0) return c.fail(lines.no, "run names the program", .{});
    var r: Run = .{ .program = program };
    while (lines.next()) |line| {
        if (std.mem.eql(u8, line, "end")) {
            if (r.command.len == 0 or r.raws.len == 0 or r.vectors.len == 0)
                return c.fail(lines.no, "run needs command, raw and vector lines", .{});
            g.run = r;
            return;
        }
        const a = try args(c, lines.no, line);
        const word = std.meta.stringToEnum(Word, a[0]) orelse
            return c.fail(lines.no, "unknown line `{s}` in run", .{a[0]});
        if (a.len < 2) return c.fail(lines.no, "`{s}` says nothing", .{a[0]});
        switch (word) {
            .version => r.version = a[1],
            .command => r.command = a[1..],
            .all => r.all = a[1..],
            .plugin => r.plugin = a[1..],
            .log => r.log = a[1],
            .raw => for (a[1..]) |w| {
                const eq = std.mem.indexOfScalar(u8, w, '=') orelse
                    return c.fail(lines.no, "raw is `raw analysis=file ...`, `*` for any", .{});
                r.raws = try c.add([2][]const u8, r.raws, .{ w[0..eq], w[eq + 1 ..] });
            },
            .format => r.format = std.meta.stringToEnum(Run.Format, a[1]) orelse
                return c.fail(lines.no, "format is raw or post", .{}),
            .option => r.option = a[1..],
            .save => r.save = a[1..],
            .sweep => r.sweep = .{ a[1], if (a.len > 2) a[2] else a[1] },
            .case => r.case = std.meta.stringToEnum(Run.Case, a[1]) orelse
                return c.fail(lines.no, "case is keep, lower or upper", .{}),
            .alias => r.aliases = if (a.len < 4)
                return c.fail(lines.no, "alias is `alias parameter name family ...`", .{})
            else
                try c.add(Run.Alias, r.aliases, .{
                    .param = a[1],
                    .name = a[2],
                    .families = a[3..],
                }),
            .vector => r.vectors = if (a.len != 4 or !std.mem.eql(u8, a[2], "="))
                return c.fail(lines.no, "vector is `vector form = \"template\"`", .{})
            else
                try c.add(types.SignalForm, r.vectors, .{ .form = a[1], .template = a[3] }),
        }
    }
    return c.fail(lines.no, "run section is missing 'end'", .{});
}
