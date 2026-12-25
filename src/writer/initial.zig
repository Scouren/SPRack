//! A device's own initial value (`ic=` on it), which one simulator starts
//! from in a transient that skips the operating point alone, and another at
//! every operating point (`initial` of the grammars): what the netlist's
//! simulator does with it in the analyses there are, the target must do.

const std = @import("std");
const grammar = @import("grammar");
const schema = @import("schema");
const ir = @import("ir");
const statement = @import("statement.zig");
const Allocator = std.mem.Allocator;
const Grammar = grammar.Grammar;
const Stmt = ir.Stmt;
const Writer = statement.Writer;
const assert = std.debug.assert;

/// What becomes of the initial values of a netlist's devices.
pub const Plan = struct {
    /// `leave`: as they are. `drop`: the netlist's simulator uses none, and
    /// the target would. `more`, `fewer`: the target uses them in more or in
    /// fewer of the analyses than the netlist's simulator does.
    do: enum { leave, drop, more, fewer } = .leave,
    source: []const u8 = "",
    target: []const u8 = "",
};

/// The analyses of a netlist, as far as an initial value is about them.
pub const Runs = struct {
    kinds: std.enums.EnumSet(ir.Kind) = .empty,
    /// A transient that skips the operating point, and one that does not.
    skips: bool = false,
    solves: bool = false,

    // Recursion: bounded by the nesting of blocks, ir.max_depth
    pub fn add(r: *Runs, stmts: []const Stmt) void {
        for (stmts) |*st| {
            if (st.kind == .subckt) continue;
            r.add(st.body);
            // A spectrum of a transient's result is no run of its own.
            if (!schema.runs(st.kind) or st.kind == .four or st.kind == .fft) continue;
            r.kinds.insert(st.kind);
            if (st.kind != .tran) continue;
            const v = st.get("skip_dc");
            if (v == .atom and std.mem.eql(u8, v.atom, "yes")) r.skips = true else r.solves = true;
        }
    }
};

const key = "ic";

/// What to do with the initial values of a netlist with these `runs`: its
/// devices' own, or (`node`) those of its `.ic` statements.
pub fn plan(source: ?*const Grammar, target: *const Grammar, runs: *const Runs, node: bool) Plan {
    const s = source orelse return .{};
    const from = (if (node) s.initial_node else s.initial) orelse return .{};
    const to = (if (node) target.initial_node else target.initial) orelse return .{};
    var used = false;
    var more = false;
    var fewer = false;
    var it = runs.kinds.iterator();
    while (it.next()) |kind| for ([_]bool{ false, true }) |skips| {
        const there = if (kind == .tran) (if (skips) runs.skips else runs.solves) else !skips;
        if (!there) continue;
        const was = from.acts(kind, skips);
        const is = to.acts(kind, skips);
        used = used or was;
        more = more or (is and !was);
        fewer = fewer or (was and !is);
    };
    assert(!fewer or used);
    return .{
        .do = if (fewer) .fewer else if (!more) .leave else if (used) .more else .drop,
        .source = from.why,
        .target = to.why,
    };
}

/// Device `st` without an initial value its simulator does not use, or null
/// where it stays; where the two use it in other analyses, a warning.
/// A `.ic` that is to be dropped comes back as a note's comment.
pub fn apply(w: *Writer, st: *const Stmt) Allocator.Error!?Stmt {
    if (st.kind == .ic) return statementOf(w, st);
    if (w.initial.do == .leave or schema.info(st.kind).class != .device) return null;
    // A subcircuit's parameter of the name is its own.
    if (st.kind == .instance or st.get("params") != .params) return null;
    const a = w.arena;
    const slot = schema.slotOf(st.kind, "params").?;
    assert(w.initial.source.len > 0);
    const given = st.at(slot).params;
    var ps: std.ArrayList(ir.Param) = try .initCapacity(a, given.len);
    for (given) |p| if (!std.ascii.eqlIgnoreCase(p.key, key)) ps.appendAssumeCapacity(p);
    if (ps.items.len == given.len or std.mem.eql(u8, w.sourceOf(st), w.g.name)) return null;
    const name = if (st.get("name") == .atom) st.get("name").atom else "";
    const kind = @tagName(st.kind);
    if (w.initial.do != .drop) {
        w.report.add(.warning, .caveat, st.line, "{s} '{s}': its ic= acts in {s} of this " ++
            "netlist's analyses than in {s}: {s}, where {s}", .{
            kind,
            name,
            if (w.initial.do == .more) "more" else "fewer",
            w.sourceOf(st),
            w.initial.target,
            w.initial.source,
        });
        return null;
    }
    w.report.add(.info, .loss, st.line, "{s} '{s}': ic= is not written: {s}, and this netlist " ++
        "has no such analysis; {s}", .{ kind, name, w.initial.source, w.initial.target });
    var c = st.*;
    try c.own(a);
    try c.set(a, slot, if (ps.items.len > 0) .{ .params = ps.items } else .none);
    return c;
}

// ---- private ----

/// The same for an `.ic` statement.
fn statementOf(w: *Writer, st: *const Stmt) Allocator.Error!?Stmt {
    const p = w.initial_node;
    if (p.do == .leave or std.mem.eql(u8, w.sourceOf(st), w.g.name)) return null;
    assert(p.source.len > 0);
    assert(p.target.len > 0);
    if (p.do != .drop) {
        w.report.add(.warning, .caveat, st.line, "ic: it acts in {s} of this netlist's " ++
            "analyses than in {s}: {s}, where {s}", .{
            if (p.do == .more) "more" else "fewer", w.sourceOf(st), p.target, p.source,
        });
        return null;
    }
    w.report.add(.info, .loss, st.line, "ic: it is not written: {s}, and this netlist has no " ++
        "such analysis; {s}", .{ p.source, p.target });
    return .{ .kind = .comment, .raw = "[sprack] not written: ic", .line = st.line };
}
