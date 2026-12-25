//! The frame of a netlist: what the target has before its statements (the
//! title, its header, the boilerplate the kinds in use need, the options
//! the source assumes) and after them (the control blocks, the end marker,
//! the notes said once a file). Both drivers write it, so it is here once.

const std = @import("std");
const grammar = @import("grammar");
const schema = @import("schema");
const ir = @import("ir");
const dialects = @import("dialects");
const blocks = @import("blocks.zig");
const notes = @import("notes.zig");
const output = @import("output.zig");
const analysis_passes = @import("analyses.zig");
const statement = @import("statement.zig");

const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const Grammar = grammar.Grammar;
const Writer = statement.Writer;

/// What of the whole netlist the lines before its first statement depend on.
pub const Facts = struct {
    title: []const u8,
    /// The dialect the netlist was read in.
    dialect: []const u8,
    /// An included file: no title, no boilerplate, no end marker of its own.
    library: bool,
    /// The reader folded case (a file that says so, or a dialect that does).
    folds_case: bool,
    /// The kinds and the model families the netlist and its environment use.
    used: [schema.kind_count]bool,
    families: [schema.families.len]bool,
};

/// Is the header the one of a case-sensitive target told to fold case
/// (`header folded`)? Such a target merges names the way one that ignores
/// case does.
pub fn foldsHeader(g: *const Grammar, dialect: []const u8, folds_case: bool) bool {
    if (g.header_folded.len == 0) return false;
    if (folds_case) return true;
    const source = dialects.find(dialect) orelse return false;
    return !source.lex.case_sensitive;
}

/// The title, the header, and the boilerplate of the kinds and the model
/// families in use. An included file is not a netlist: it has no title of
/// its own and leaves the boilerplate to the top file.
pub fn open(w: *Writer, f: *const Facts) Writer.Error!void {
    const g = w.g;
    // Only the boilerplate below is written unwrapped.
    assert(!w.nowrap);
    if (g.lex.title and !f.library) {
        const title = if (f.title.len > 0) f.title else "untitled";
        try w.out.print("{s}{s}\n", .{ g.lex.title_prefix, title });
    }
    const folded = foldsHeader(g, f.dialect, f.folds_case);
    for (if (folded) g.header_folded else g.header) |l| try output.line(w, l);
    if (f.library) return;
    const said = if (g.preamble_unless) |k| f.used[@backingInt(k)] else false;
    if (!said) for (g.preamble) |l| try output.line(w, l);
    for (g.needs) |n| {
        if (!needed(f, n)) continue;
        // A needs line stays whole: ngspice lowercases a continuation
        // line inside .control, and so a path given with --provide.
        w.nowrap = true;
        defer w.nowrap = false;
        for (n.lines) |l| try output.line(w, try statement.needLine(w.arena, l, n.family, w.env));
    }
}

/// The options the source's dialect assumes where the target assumes
/// others, as the statement that says them, with the caveat that it is
/// written; null where the two assume the same. `nl`: the dialect and the
/// top-level option statements of the netlist.
pub fn assumedOptions(w: *Writer, nl: *const ir.Netlist) Allocator.Error!?ir.Stmt {
    const a = w.arena;
    // A netlist with no dialect of its own on a PDK (`defaults`)
    // assumes that PDK simulator's defaults.
    var as = nl.*;
    if (nl.defaults.len > 0) as.dialect = nl.defaults;
    var d = try analysis_passes.defaultOptions(a, w.g, &as);
    if (d) |*st| w.report.add(
        .warning,
        .caveat,
        0,
        "options: {s} assumes other defaults for {s} than {s} does; they are written out",
        .{ as.dialect, try setNames(a, st), w.g.name },
    );
    const t = try analysis_passes.tolerances(a, w.g, &as, &w.used) orelse return d;
    w.report.add(
        .info,
        .oneway,
        0,
        "options: {s} holds {s} looser than {s} does by itself, which is stated",
        .{ w.g.name, try setNames(a, &t), as.dialect },
    );
    if (d == null) return t;
    assert(d.?.kind == t.kind);
    for (0..schema.info(.options).slots.len) |i|
        if (t.at(i) != .none) try d.?.set(a, i, t.at(i));
    return d;
}

/// `st` is the netlist's only analysis: the one a kind with lines of its
/// own (`spread`, HSPICE `.temp`) may be written beside as such a line.
pub fn markSole(w: *Writer, st: *const ir.Stmt, analyses: usize) void {
    if (analyses == 1 and schema.runs(st.kind)) w.sole = st;
}

/// The statements of `stmts` the target writes inside a control block
/// (`wrap`), each block after everything else. A control block runs in
/// order (VACASK), so its settings come before every analysis (SPICE applies
/// them wherever they stand), and its commands stay where they stand.
pub fn wrapped(w: *Writer, stmts: []const ir.Stmt, analyses: usize) Writer.Error!void {
    const g = w.g;
    for (g.wraps) |*wr| {
        var any = false;
        for ([_]bool{ false, true }) |runs| for (stmts) |*st| {
            if (g.wrapOf(st.kind) != wr) continue;
            const placed = st.kind == .simctl or schema.info(st.kind).class == .analysis;
            if (placed != runs) continue;
            if (!any) try output.line(w, wr.open);
            any = true;
            markSole(w, st, analyses);
            try blocks.stmt(w, st);
        };
        if (any) try output.line(w, wr.close);
    }
}

/// The lines of the grammar's `once` directives, in the grammar's order,
/// each directive's sorted by the value they are for.
pub fn onceLines(w: *Writer) Writer.Error!void {
    const Line = Writer.OnceLine;
    const lines = w.onces.items;
    std.mem.sort(Line, lines, {}, struct {
        fn lt(_: void, x: Line, y: Line) bool {
            if (x.which != y.which) return x.which < y.which;
            return std.mem.lessThan(u8, x.key, y.key);
        }
    }.lt);
    for (lines) |l| try output.line(w, l.text);
}

/// The end marker, which an included file must not have (it would end the
/// simulation), and the notes said once a file.
pub fn close(w: *Writer, library: bool) Writer.Error!void {
    const g = w.g;
    if (g.lex.end_marker.len > 0 and !library) try output.line(w, g.lex.end_marker);
    try notes.meaningsNote(w);
    notes.multiplierNote(w);
    notes.refusals(w);
    notes.keptNote(w);
    notes.foreignNote(w);
    notes.copiedNote(w);
}

// ---- private ----

/// The names of the options `st` sets.
fn setNames(a: Allocator, st: *const ir.Stmt) Allocator.Error![]const u8 {
    assert(st.kind == .options);
    var names: std.ArrayList(u8) = .empty;
    for (schema.info(.options).slots, 0..) |sl, i| {
        if (st.at(i) == .none) continue;
        try names.print(a, "{s}{s}", .{ if (names.items.len > 0) ", " else "", sl.name });
    }
    assert(names.items.len > 0);
    return names.items;
}

/// Does the netlist use what the boilerplate `n` is for: a model family,
/// or a kind?
fn needed(f: *const Facts, n: grammar.Needs) bool {
    if (n.family.len == 0) return f.used[@backingInt(n.kind)];
    for (schema.families, f.families) |family, used| {
        if (std.mem.eql(u8, family.name, n.family)) return used;
    }
    unreachable; // the grammar compiler takes only families of the schema
}
