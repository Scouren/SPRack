//! A control script of another dialect as lines of a netlist, for a
//! simulator that has none (`script cards` in its grammar).
//!
//! The script is followed line by line (`run.zig`, `commands.zig`) with
//! what the source's grammar says of its commands, its variables and the
//! functions of its formulas (`commands`, `settings`, `vectors`), and comes
//! out as the analyses, measurements and prints that give the same answers.
//! What has none is an error with its reason; no line goes without a word.

const std = @import("std");
const ir = @import("ir");
const grammar = @import("grammar");
const commands = @import("commands.zig");
const measures = @import("measures.zig");
const run = @import("run.zig");
const flow = @import("flow.zig");
const changes = @import("changes.zig");
const value = @import("value.zig");
const Allocator = std.mem.Allocator;
const Grammar = grammar.Grammar;
const Stmt = ir.Stmt;

/// Is `st` a script that `asCards` writes as lines of `to`'s own?
pub fn isScript(to: *const Grammar, st: *const Stmt) bool {
    if (!to.script_cards or st.kind != .script) return false;
    for (st.body) |c| if (c.kind != .comment) return true;
    return false;
}

/// `stmts` with each script's lines in its place, as `to` has them.
pub fn asCards(
    a: Allocator,
    from: *const Grammar,
    to: *const Grammar,
    stmts: []Stmt,
    report: *ir.Report,
) Allocator.Error![]Stmt {
    const first = for (stmts, 0..) |*st, i| {
        if (isScript(to, st)) break i;
    } else return stmts;
    if (from.commands.len == 0) return stmts;
    var body: std.ArrayList(Stmt) = .empty;
    for (stmts) |*st| if (isScript(to, st)) {
        report.add(.info, .oneway, st.line, "script: {s} has no control script; the {s} " ++
            "script's analyses and outputs are written as the netlist's own, in order", .{
            to.name, from.name,
        });
        try body.appendSlice(a, st.body);
    };
    // What a script that comes to nothing said on its way is not said.
    var said: ir.Report = .init(a);
    var r: run.Run = try .init(a, from, to, stmts, &said);
    const list = try a.dupe(Stmt, stmts);
    for (list) |*st| {
        st.* = try measures.ofNetlist(&r, st);
        st.* = try commands.ofNetlist(&r, st);
    }
    r.stmts = list;
    const out = followed(&r, list, body.items) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.NoForm => {
            report.add(.@"error", .unsupported, r.line, "script: {s} says no such script, and " ++
                "half of it would be another answer: {s}", .{ to.name, r.m.why });
            return placed(a, to, list, first, body.items);
        },
    };
    for (said.items.items, 0..) |d, i| {
        for (said.items.items[0..i]) |before| {
            if (d.line == before.line and std.mem.eql(u8, d.msg, before.msg)) break;
        } else report.add(d.sev, d.code, d.line, "{s}", .{d.msg});
    }
    return out;
}

// ---- private ----

fn followed(r: *run.Run, list: []Stmt, body: []const Stmt) value.Error![]Stmt {
    try flow.block(r, body);
    try commands.finish(r);
    return changes.settle(r, list);
}

/// The netlist with `body`, the lines of its scripts as they are, in the
/// place of the first.
fn placed(
    a: Allocator,
    to: *const Grammar,
    stmts: []const Stmt,
    first: usize,
    body: []const Stmt,
) Allocator.Error![]Stmt {
    var out: std.ArrayList(Stmt) = .empty;
    for (stmts, 0..) |*st, i| {
        if (i == first) try out.appendSlice(a, body);
        if (!isScript(to, st)) try out.append(a, st.*);
    }
    return out.items;
}

test {
    _ = @import("value.zig");
    _ = @import("formula.zig");
}
