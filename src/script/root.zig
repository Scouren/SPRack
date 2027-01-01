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
    var r: run.Run = try .init(a, from, to, stmts, report);
    for (stmts) |*st| {
        if (!isScript(to, st)) continue;
        report.add(.info, .oneway, st.line, "script: {s} has no control script; the {s} " ++
            "script's analyses and outputs are written as the netlist's own, in order", .{
            to.name, from.name,
        });
        if (isProgram(from, st.body)) {
            try r.cards.appendSlice(a, st.body);
        } else for (st.body) |*c| try commands.statement(&r, c);
    }
    try commands.finish(&r);
    var out: std.ArrayList(Stmt) = .empty;
    for (stmts, 0..) |*st, i| {
        if (i == first) try out.appendSlice(a, r.cards.items);
        if (!isScript(to, st)) try out.append(a, try measures.ofNetlist(&r, st));
    }
    return out.items;
}

/// Does the script choose or repeat what it runs, or change the circuit
/// between two runs? Half of such a script is another answer.
fn isProgram(from: *const Grammar, body: []const Stmt) bool {
    for (body) |*st| {
        if (st.kind != .simctl or st.get("cmd") != .atom) continue;
        const word = st.get("cmd").atom;
        switch (Grammar.roleOf(grammar.Command, from.commands, word) orelse continue) {
            .alter, .alterparam, .foreach, .@"while", .dowhile => return true,
            .repeat, .@"if", .@"else", .end => return true,
            else => {},
        }
    }
    return false;
}

test {
    _ = @import("value.zig");
    _ = @import("formula.zig");
}
