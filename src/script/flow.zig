//! The loops and the choices of a script, followed with the numbers it says
//! itself. One that hangs on a result is no card, and then nothing of the
//! script is one: half of it would be another answer.

const std = @import("std");
const ir = @import("ir");
const grammar = @import("grammar");
const value = @import("value.zig");
const commands = @import("commands.zig");
const changes = @import("changes.zig");
const run = @import("run.zig");
const assert = std.debug.assert;
const Command = grammar.Command;
const Stmt = ir.Stmt;
const Error = value.Error;
const Run = run.Run;

/// How many lines a script may come to, its loops written out.
const max_lines = 100_000;

/// The lines of a body, one after the other.
// Recursion: bounded by the nesting of the script, each call a shorter body
pub fn block(r: *Run, body: []const Stmt) Error!void {
    var i: usize = 0;
    while (i < body.len) : (i += 1) {
        const st = &body[i];
        r.lines += 1;
        if (r.lines > max_lines)
            return r.m.fail("it goes on for more than {d} lines", .{max_lines});
        const role = roleOf(r, st) orelse {
            try commands.statement(r, st);
            continue;
        };
        r.line = st.line;
        const args = run.commandOf(st)[1];
        switch (role) {
            .alter => try changes.alter(r, try commands.expanded(r, args)),
            .alterparam => try changes.alterparam(r, try commands.expanded(r, args)),
            .reset => try changes.reset(r),
            .foreach, .@"while", .dowhile, .repeat, .@"if" => {
                const to = try closing(r, body, i, false);
                try nested(r, role, args, body[i + 1 .. to], body, i);
                i = to;
            },
            .@"else", .end => return r.m.fail("an '{t}' stands alone", .{role}),
            else => try commands.statement(r, st),
        }
    }
}

// ---- private ----

fn roleOf(r: *const Run, st: *const Stmt) ?Command {
    if (st.kind != .simctl) return null;
    return grammar.Grammar.roleOf(Command, r.from.commands, run.commandOf(st)[0]);
}

/// Where the block that opens at `from` ends, or has its `else`.
fn closing(r: *Run, body: []const Stmt, from: usize, or_else: bool) Error!usize {
    var depth: usize = 0;
    for (body[from + 1 ..], from + 1..) |*st, i| switch (roleOf(r, st) orelse continue) {
        .foreach, .@"while", .dowhile, .repeat, .@"if" => depth += 1,
        .@"else" => if (depth == 0 and or_else) return i,
        .end => {
            if (depth == 0) return i;
            depth -= 1;
        },
        else => {},
    };
    return r.m.fail("a block has no end", .{});
}

// Recursion: bounded by the nesting of the script (`block`)
fn nested(
    r: *Run,
    role: Command,
    args: []const u8,
    inner: []const Stmt,
    body: []const Stmt,
    at: usize,
) Error!void {
    r.depth += 1;
    defer r.depth -= 1;
    switch (role) {
        .@"if" => {
            const other = try closing(r, body, at, true) - at - 1;
            const holds = (number(r, args) catch |e| {
                if (e != error.NoForm or !onlyShows(r, inner)) return e;
                return r.report.add(.info, .loss, r.line, "simctl: 'if {s}' is not written: it " ++
                    "hangs on a result, and what it chooses only shows something", .{args});
            }) != 0;
            if (holds) return block(r, inner[0..@min(other, inner.len)]);
            if (other < inner.len) return block(r, inner[other + 1 ..]);
        },
        // The line is read anew before each turn, for what it names moves.
        .@"while" => while (try number(r, args) != 0) try block(r, inner),
        .dowhile => while (true) {
            try block(r, inner);
            if (try number(r, args) == 0) break;
        },
        .repeat => {
            const turns = try number(r, if (args.len == 0) "1" else args);
            var n: f64 = 0;
            while (n < turns) : (n += 1) try block(r, inner);
        },
        .foreach => {
            var words = std.mem.tokenizeAny(u8, try commands.expanded(r, args), " \t");
            const name = words.next() orelse return r.m.fail("it names no variable", .{});
            while (words.next()) |word| {
                try r.vars.put(r.m.a, name, .{ .text = word, .kept = null });
                try block(r, inner);
            }
        },
        else => unreachable, // `block` gives those alone
    }
}

/// Is nothing in `body` of any weight for a result?
fn onlyShows(r: *const Run, body: []const Stmt) bool {
    for (body) |*st| {
        if (st.kind == .comment) continue;
        if (st.kind != .simctl) return false;
        if (roleOf(r, st)) |role| switch (role) {
            .@"if", .@"else", .end => continue,
            else => {},
        };
        const cmd, const args = run.commandOf(st);
        if (r.from.inertCommand(cmd, args) == null) return false;
    }
    return true;
}

/// What a condition or a count comes to: a number the script itself says.
fn number(r: *Run, text: []const u8) Error!f64 {
    const v = try r.eval(try commands.expanded(r, text), true);
    return v.re.num orelse r.m.fail("'{s}' hangs on a result", .{text});
}
