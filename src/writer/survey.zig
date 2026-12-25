//! What writing a netlist asks of all of it before its first statement,
//! gathered from the statements a few at a time (`Survey`).

const std = @import("std");
const dialects = @import("dialects");
const grammar = @import("grammar");
const schema = @import("schema");
const ir = @import("ir");
const topology = @import("topology");
const card_facts = @import("facts.zig");
const defaults = @import("defaults.zig");
const initial = @import("initial.zig");
const name_passes = @import("names.zig");
const Refs = @import("refs.zig").Refs;
const rewrite = @import("rewrite.zig");
const scope = @import("scope.zig");
const statement = @import("statement.zig");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const Grammar = grammar.Grammar;
const Kind = schema.Kind;
const Analysis = name_passes.Analysis;

/// What writing needs to know of the whole netlist before its first
/// statement. Names are in `perm` or the source.
pub const Survey = struct {
    title: []const u8 = "",
    dialect: []const u8,
    library: bool = false,
    folds_case: bool = false,
    declared: std.StringHashMapUnmanaged(void) = .empty,
    families: std.StringHashMapUnmanaged([]const u8) = .empty,
    versions: std.StringHashMapUnmanaged(f64) = .empty,
    modules: std.StringHashMapUnmanaged([]const u8) = .empty,
    funcs: ir.Funcs = .empty,
    used: [schema.kind_count]bool = @splat(false),
    fams: [schema.families.len]bool = @splat(false),
    models: ir.CaselessSet = .empty,
    subckts: ir.CaselessSet = .empty,
    /// One statement per `default` source the target's grammar names,
    /// holding the first value of it in the netlist.
    fill_from: std.ArrayList(ir.Stmt) = .empty,
    /// The top-level option statements, as a netlist read whole has them.
    options: []ir.Stmt = &.{},
    /// The subcircuits an instance names before their definitions come.
    early: std.ArrayList(ir.Stmt) = .empty,
    /// Top-level analyses.
    analyses: usize = 0,
    /// `names.collectAnalyses`.
    counted: std.ArrayList(Analysis) = .empty,
    /// Two names differing only by case may be in it: the check runs.
    check_case: bool = true,
    facts: topology.Facts = .{},
    globals: std.ArrayList([]const u8) = .empty,
    refs: Refs = .{},
    /// `names.collectReserved`.
    reserved: ir.CaselessSet = .empty,
    /// `rewrite.collectClashKeys`.
    clash_keys: ir.CaselessSet = .empty,
    /// `card_facts.collectTerminals`.
    terminals: card_facts.TerminalMap = .empty,
    /// The parameters of its subcircuits, where the target scopes them
    /// otherwise (`scope.wanted`); null until the first statements tell.
    scoped: ?bool = null,
    scopes: ir.Scopes = .{},
    runs: initial.Runs = .{},
    /// `name_passes.collectDotted`.
    dotted: ir.CaselessSet = .empty,
    /// The bins of its models, for a target that picks none itself, or by
    /// another width; `by_finger`: what its options say of that width.
    bins: ir.Bins = .empty,
    by_finger: ?bool = null,
    fingered: std.StringHashMapUnmanaged([]const u8) = .empty,
    /// The factor of sizes its options set.
    scale: ?f64 = null,

    /// Learn what `stmts`, the next top-level statements, hold: what the
    /// writing of any netlist asks.
    pub fn add(
        sv: *Survey,
        g: *const Grammar,
        k: ir.Keep,
        stmts: []const ir.Stmt,
    ) Allocator.Error!void {
        const a = k.perm;
        try name_passes.collectDeclared(a, stmts, &sv.declared);
        try ir.collectFamilies(a, stmts, &sv.families, k.src);
        try ir.collectVersions(a, stmts, &sv.versions, k.src);
        try card_facts.collectModules(a, stmts, &sv.modules);
        try name_passes.collectFuncs(a, stmts, &sv.funcs);
        statement.markUsed(stmts, &sv.used);
        rewrite.markUsed(g, sv.dialect, stmts, &sv.used);
        try rewrite.collectClashKeys(a, g, stmts, &sv.clash_keys, k.src);
        ir.markFamilies(stmts, &sv.fams);
        try name_passes.collectMasters(a, stmts, &sv.models, &sv.subckts, k.src);
        try card_facts.collectTerminals(a, stmts, &sv.terminals, k.src);
        try name_passes.collectReserved(a, g, stmts, &sv.reserved, k.src);
        try name_passes.collectAnalyses(a, g, stmts, &sv.counted);
        if (sv.scoped == null) sv.scoped = !std.mem.eql(u8, sv.dialect, g.name) and
            scope.wanted(dialects.find(sv.dialect), g);
        if (sv.scoped.?) try sv.scopes.add(k, stmts);
        sv.runs.add(stmts);
        try name_passes.collectDotted(k, stmts, &sv.dotted);
        if (!std.mem.eql(u8, sv.dialect, g.name)) {
            try ir.collectBins(a, stmts, &sv.bins);
            try ir.collectFingered(a, stmts, &sv.fingered);
        }
        sv.scale = ir.optionOf(stmts, "scale") orelse sv.scale;
        if (ir.optionOf(stmts, "wnflag")) |f| sv.by_finger = f != 0;
        assert(sv.scoped != null);
    }

    /// As `add`, with what only a netlist written a group at a time asks,
    /// since the statements that hold it are gone when it is wanted: the
    /// values a later statement is filled from, the count of analyses, the
    /// facts of the topology check and the names references point at.
    /// `gf`: the grammar the netlist is read with.
    pub fn addStreamed(
        sv: *Survey,
        g: *const Grammar,
        gf: *const Grammar,
        k: ir.Keep,
        stmts: []const ir.Stmt,
    ) Allocator.Error!void {
        try sv.add(g, k, stmts);
        for (g.fills) |f| try sv.takeFirst(k, stmts, f.from, f.from_slot);
        for (gf.omitted) |o| for (o.terms) |t| {
            if (t == .first) try sv.takeFirst(k, stmts, t.first.kind, t.first.slot);
        };
        sv.analyses += countRuns(stmts);
        sv.facts.add(stmts);
        try sv.addGlobals(k, stmts);
        try sv.refs.want(k, stmts);
    }

    /// Keeps the value of `slot` on the netlist's first statement of `kind`
    /// that has one, for `defaults.fill`.
    fn takeFirst(
        sv: *Survey,
        k: ir.Keep,
        stmts: []const ir.Stmt,
        kind: Kind,
        slot: u8,
    ) Allocator.Error!void {
        for (sv.fill_from.items) |*s| {
            if (s.kind == kind and s.at(slot) != .none) return;
        }
        const v = defaults.firstValue(stmts, kind, slot) orelse return;
        var st = try ir.newStmt(k.perm, kind, 0);
        try st.set(k.perm, slot, try ir.cloneValue(k, v));
        try sv.fill_from.append(k.perm, st);
    }

    // Recursion: bounded by the depth of blocks, ir.max_depth
    fn addGlobals(sv: *Survey, k: ir.Keep, stmts: []const ir.Stmt) Allocator.Error!void {
        for (stmts) |*s| {
            if (s.kind == .global and s.get("nodes") == .list) {
                for (s.get("nodes").list) |v|
                    if (v == .atom) try sv.globals.append(k.perm, try k.text(v.atom));
            }
            try sv.addGlobals(k, s.body);
        }
    }
};

/// How many of `stmts` are analyses the simulator runs.
pub fn countRuns(stmts: []const ir.Stmt) usize {
    var n: usize = 0;
    for (stmts) |*st| n += @intFromBool(schema.runs(st.kind));
    return n;
}
