//! What is said once a file, after its last statement: the instance that
//! gives parameters to another file's subcircuit, the cards copied by name,
//! the lines kept as text, the parameters refused and the subcircuits whose
//! inner parameters were hoisted or kept.

const std = @import("std");
const statement = @import("statement.zig");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const Writer = statement.Writer;

/// After the last statement: an instance whose subcircuit may be
/// written once for each branch in its own file, said once.
pub fn foreignNote(w: *Writer) void {
    const x = w.foreign_inst orelse return;
    w.report.add(.warning, .ambiguous, x.line, "instance '{s}' gives parameters to " ++
        "subcircuit '{s}', which is not in this file; {s} has no conditional blocks, so a " ++
        "subcircuit that holds one is written once for each branch, and which one this " ++
        "instance names can only be told with the library: translate the two together " ++
        "(`sprack project`, or a PDK)", .{
        x.name, x.master, w.g.name,
    });
}

/// After the last statement: the lines written back as text, said once.
pub fn keptNote(w: *Writer) void {
    if (w.kept.n == 0) return;
    w.report.add(.info, .oneway, w.kept.line, "{d} statement{s} no {s} rule understood " ++
        "{s} written back as {s}, from this line on; {s} itself may refuse {s}, and they " ++
        "read back as text (`sprack audit` counts them)", .{
        w.kept.n,
        if (w.kept.n == 1)
            ""
        else
            "s",
        w.g.name,
        if (w.kept.n == 1) "is" else "are",
        if (w.kept.n == 1) "it was" else "they were",
        w.g.name,
        if (w.kept.n == 1) "it" else "them",
    });
}

/// After the last statement: the model cards whose parameters were
/// copied by name, said once, naming the first.
pub fn copiedNote(w: *Writer) void {
    const cp = w.copied;
    const g = w.g;
    if (cp.n == 1) {
        w.report.add(.warning, .caveat, cp.line, "model '{s}' ({s}): {s} and {s} ship " ++
            "different implementations and versions of this model; parameters were copied " ++
            "as written, check them against {s}", .{
            cp.name, cp.family, cp.source, g.name, g.name,
        });
    } else if (cp.n > 1) {
        w.report.add(.warning, .caveat, cp.line, "model '{s}' ({s}) and {d} more model " ++
            "cards: {s} and {s} ship different implementations and versions of these " ++
            "models; parameters were copied as written, check them against {s}", .{
            cp.name, cp.family, cp.n - 1, cp.source, g.name, g.name,
        });
    }
}

/// After the last statement: what `refused` gathered, one entry a rule.
/// A loss, so that the cards reading back without the parameter is explained.
pub fn refusals(w: *Writer) void {
    for (w.refused.keys(), w.refused.values()) |np, r| {
        // An entry is made by the first card refused under its rule.
        assert(r.n >= 1);
        if (r.n == 1) {
            w.report.add(
                .warning,
                .loss,
                r.line,
                "model '{s}': {s} not written: {s}",
                .{ r.name, np.key, np.text },
            );
        } else {
            w.report.add(
                .warning,
                .loss,
                r.line,
                "model '{s}' and {d} more card{s} in this file: {s} not written: {s}",
                .{ r.name, r.n - 1, if (r.n == 2) "" else "s", np.key, np.text },
            );
        }
    }
    hoistedNote(w);
    unhoistedNote(w);
}

/// After the last statement: the subcircuits that hand their multiplier on.
pub fn multiplierNote(w: *Writer) void {
    if (w.multiplied == 0) return;
    w.report.add(.info, .oneway, 0, "{d} subcircuit{s} in this file declare{s} the multiplier " ++
        "m and give it to each device: {s}", .{
        w.multiplied,
        if (w.multiplied == 1) "" else "s",
        if (w.multiplied == 1) "s" else "",
        w.g.multiplier_declared,
    });
}

/// After the last statement: what expressions were rewritten by, one entry
/// a line of a grammar.
pub fn meaningsNote(w: *Writer) Allocator.Error!void {
    for (w.meanings.seen.values()) |t| {
        assert(t.n >= 1);
        assert(t.note.kind != .differs);
        const what = if (t.n == 1)
            try w.perm.print("expression '{s}'", .{t.text})
        else
            try w.perm.print("expression '{s}' and {d} more in this file", .{ t.text, t.n - 1 });
        const name = w.g.name;
        const rule = t.note.rule.?;
        if (t.note.kind == .says) {
            w.report.add(.info, .oneway, t.line, "{s}: {s} is written {s} for {s}; it reads " ++
                "back in that form", .{ what, rule.lhs, rule.body, name });
        } else if (t.note.kept) {
            w.report.add(.info, .oneway, t.line, "{s}: {s} in {s} is {s}, and in {s} it is " ++
                "not; written as that; it reads back in that form", .{
                what, rule.lhs, t.source, rule.body, name,
            });
        } else w.report.add(.info, .oneway, t.line, "{s}: {s} has no {s}; written as what " ++
            "{s} means by it, {s}; it reads back in that form", .{
            what, name, rule.canon, t.source, rule.body,
        });
    }
}

// ---- private ----

/// The subcircuits whose inner parameters went to the header, said once.
fn hoistedNote(w: *Writer) void {
    const hs = w.hoisted;
    const hoisted = ": the parameters defined inside are written on the header, which " ++
        "reads back there; {s} gives an instance's value to that instance alone only for a " ++
        "parameter of the header";
    if (hs.n == 1)
        w.report.add(.info, .oneway, hs.line, "subckt '{s}'" ++ hoisted, .{ hs.name, w.g.name })
    else if (hs.n > 1)
        w.report.add(.info, .oneway, hs.line, "subckt '{s}' and {d} more in this file" ++
            hoisted, .{ hs.name, hs.n - 1, w.g.name });
}

/// The subcircuits whose inner parameters stayed inside, because their
/// dialect is not measured, said once.
fn unhoistedNote(w: *Writer) void {
    const us = w.unhoisted;
    const kept = ": the parameters defined inside are written as they were; {s} gives an " ++
        "instance's value to that instance alone only for a parameter of the header, and " ++
        "what {s} does with one defined inside is not measured";
    if (us.n == 1)
        w.report.add(.warning, .ambiguous, us.line, "subckt '{s}'" ++ kept, .{
            us.name, w.g.name, us.source,
        })
    else if (us.n > 1)
        w.report.add(.warning, .ambiguous, us.line, "subckt '{s}' and {d} more in this file" ++
            kept, .{ us.name, us.n - 1, w.g.name, us.source });
}
