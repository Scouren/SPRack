//! One line of a script, its variables written out, by the source's rules.

const std = @import("std");
const ir = @import("ir");
const reader = @import("reader");
const run = @import("run.zig");
const Stmt = ir.Stmt;
const Error = @import("value.zig").Error;
const Run = run.Run;

/// `cmd args` by the source's rules for a line of a script; null where it
/// is none of them, or not one line.
pub fn read(r: *Run, cmd: []const u8, args: []const u8) Error!?Stmt {
    const block = r.from.blockOf(.script) orelse return null;
    const src = try std.fmt.allocPrint(r.m.a, "\n{s}\n{s} {s}\n{s}\n", .{
        block.open[0].text, cmd, args, block.close[0].text,
    });
    const got = try readLine(r, src) orelse return null;
    if (got.body.len != 1) return null;
    var line = got.body[0];
    line.line = r.line;
    return line;
}

/// The one statement of `src`, a netlist behind its title.
pub fn readLine(r: *Run, src: []const u8) Error!?Stmt {
    var said: ir.Report = .init(r.m.a);
    const nl = try reader.read(r.from, r.m.a, src, &said, .{});
    return if (said.hasErrors() or nl.stmts.len != 1) null else nl.stmts[0];
}
