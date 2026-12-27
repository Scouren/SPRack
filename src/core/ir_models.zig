//! Devices and their models: the model a device names decides its kind, as
//! read (`resolveInstances`) and as written (`demoteToInstance`), and a
//! device whose model is of another kind is reported.

const std = @import("std");
const schema = @import("schema");
const ir = @import("ir.zig");
const Allocator = std.mem.Allocator;
const CaselessSet = ir.CaselessSet;
const Env = ir.Env;
const Kind = ir.Kind;
const Netlist = ir.Netlist;
const Param = ir.Param;
const Report = ir.Report;
const Stmt = ir.Stmt;
const Value = ir.Value;
const newStmt = ir.newStmt;
const putName = ir.putName;
const putValue = ir.putValue;

/// The family given to a model whose type the tables do not list, once a
/// lettered device (M, Q, D, ...) is seen to use it: such a model is one of
/// the simulator's own, not a Verilog-A module, and has no known name in
/// any other dialect.
pub const unlisted_builtin = "builtin";

/// A device whose model is declared in the same netlist as a different kind
/// of device (a D line on an NPN model) is a mistake in the source.
pub fn checkModelKinds(
    arena: Allocator,
    nl: *const Netlist,
    report: *Report,
    env: ?*const Env,
) Allocator.Error!void {
    var models: std.StringHashMapUnmanaged(Kind) = .empty;
    if (env) |e| {
        var it = e.models.iterator();
        while (it.next()) |kv| try models.put(arena, kv.key_ptr.*, kv.value_ptr.*);
    }
    var names: std.StringHashMapUnmanaged([]const u8) = .empty;
    var subckts: CaselessSet = .empty;
    try collectModels(arena, nl.stmts, &models, &subckts, null);
    try collectFamilies(arena, nl.stmts, &names, null);
    if (models.count() == 0) return;
    try checkKinds(nl.stmts, &models, &names, report);
}

/// Model name to family, a binned model's without its numbers too. With
/// `src`, a name not in it is copied.
// Recursion: bounded by the nesting of blocks, ir.max_depth
pub fn collectFamilies(
    arena: Allocator,
    stmts: []const Stmt,
    out: *std.StringHashMapUnmanaged([]const u8),
    src: ?[]const u8,
) Allocator.Error!void {
    for (stmts) |*s| {
        if (s.kind == .model and s.get("family") == .atom and s.get("name") == .atom) {
            const name = s.get("name").atom;
            try putValue(out, arena, src, name, s.get("family").atom);
            if (binBase(name)) |b| try putValue(out, arena, src, b, s.get("family").atom);
        }
        try collectFamilies(arena, s.body, out, src);
    }
}

/// Model name to the version its card gives, as `collectFamilies`.
// Recursion: bounded by the nesting of blocks, ir.max_depth
pub fn collectVersions(
    arena: Allocator,
    stmts: []const Stmt,
    out: *std.StringHashMapUnmanaged(f64),
    src: ?[]const u8,
) Allocator.Error!void {
    for (stmts) |*s| {
        if (versionOf(s)) |v| {
            const name = s.get("name").atom;
            try putValue(out, arena, src, name, v);
            if (binBase(name)) |b| try putValue(out, arena, src, b, v);
        }
        try collectVersions(arena, s.body, out, src);
    }
}

/// Subcircuit name to `ir.fingeredModel`, as `collectFamilies`.
// Recursion: bounded by the nesting of blocks, ir.max_depth
pub fn collectFingered(
    arena: Allocator,
    stmts: []const Stmt,
    out: *std.StringHashMapUnmanaged([]const u8),
) Allocator.Error!void {
    for (stmts) |*s| {
        if (s.get("name") == .atom) if (ir.fingeredModel(s)) |m|
            try out.put(arena, try arena.dupe(u8, s.get("name").atom), try arena.dupe(u8, m));
        try collectFingered(arena, s.body, out);
    }
}

/// The version a model card gives, 4.6 of `4.6.1`; null for none, and for
/// what is no card.
pub fn versionOf(s: *const Stmt) ?f64 {
    if (s.kind != .model or s.get("name") != .atom or s.get("params") != .params) return null;
    for (s.get("params").params) |p| if (std.ascii.eqlIgnoreCase(p.key, "version")) {
        const text = switch (p.val) {
            .num => |n| return n.toFloat(),
            .atom, .expr => |t| std.mem.trim(u8, t, " '\""),
            else => return null,
        };
        const dot = std.mem.indexOfScalar(u8, text, '.') orelse text.len;
        const end = std.mem.indexOfScalarPos(u8, text, @min(dot + 1, text.len), '.');
        return std.fmt.parseFloat(f64, text[0 .. end orelse text.len]) catch null;
    };
    return null;
}

// Recursion: bounded by the nesting of blocks, ir.max_depth
pub fn checkKinds(
    stmts: []const Stmt,
    models: *const std.StringHashMapUnmanaged(Kind),
    names: *const std.StringHashMapUnmanaged([]const u8),
    report: *Report,
) Allocator.Error!void {
    std.debug.assert(models.count() > 0);
    for (stmts) |*s| {
        try checkKinds(s.body, models, names, report);
        if (schema.info(s.kind).class != .device or s.kind == .instance) continue;
        const master = s.get("master");
        if (master != .atom) continue;
        const want = models.get(master.atom) orelse continue;
        if (want == s.kind or want == .device or s.kind == .device) continue;
        report.add(.warning, .invalid, s.line, "'{s}' is a {s} but its model '{s}' is " ++
            "declared as a {s} model", .{
            if (s.get("name") == .atom)
                s.get("name").atom
            else
                "?",
            @tagName(s.kind),
            master.atom,
            names.get(master.atom) orelse "?",
        });
    }
}

pub fn markUnlistedBuiltins(arena: Allocator, nl: *Netlist) Allocator.Error!void {
    var models: std.StringHashMapUnmanaged(*Stmt) = .empty;
    try collectUnlisted(arena, nl.stmts, &models);
    if (models.count() > 0) try markUsers(arena, nl.stmts, &models);
}

/// Readers that cannot tell a transistor from a subcircuit call by syntax
/// (Spectre, VACASK) produce `instance`. Where the master is a model declared
/// in the same netlist, retag the instance as the device that model is.
pub fn resolveInstances(arena: Allocator, nl: *Netlist, env: ?*const Env) Allocator.Error!void {
    var models: std.StringHashMapUnmanaged(Kind) = .empty;
    var subckts: CaselessSet = .empty;
    if (env) |e| {
        var it = e.models.iterator();
        while (it.next()) |kv| try models.put(arena, kv.key_ptr.*, kv.value_ptr.*);
        var si = e.subckts.keyIterator();
        while (si.next()) |k| try subckts.put(arena, k.*, {});
    }
    try collectModels(arena, nl.stmts, &models, &subckts, null);
    if (models.count() == 0) return;
    try retag(arena, nl.stmts, &models, &subckts);
}

/// A card of a binned model: the lengths and the widths it is for, in
/// metres, from the first of the two to below the second.
pub const Bin = struct { name: []const u8, l: [2]f64, w: [2]f64 };

/// The bins of each model, by its name without their numbers.
pub const Bins = std.StringHashMapUnmanaged(std.ArrayList(Bin));

/// The bins among `stmts` and what they hold, onto `out`. A card whose
/// sizes are not numbers is none.
// Recursion: bounded by the nesting of blocks, ir.max_depth
pub fn collectBins(arena: Allocator, stmts: []const Stmt, out: *Bins) Allocator.Error!void {
    for (stmts) |*s| {
        try collectBins(arena, s.body, out);
        if (s.kind != .model or s.get("name") != .atom) continue;
        const base = binBase(s.get("name").atom) orelse continue;
        var size: [4]?f64 = @splat(null);
        const keys = [_][]const u8{ "lmin", "lmax", "wmin", "wmax" };
        if (s.get("params") == .params) for (s.get("params").params) |p| {
            for (keys, &size) |k, *x| if (std.ascii.eqlIgnoreCase(p.key, k) and p.val == .num) {
                x.* = p.val.num.toFloat();
            };
        };
        try putBin(arena, out, base, .{
            .name = s.get("name").atom,
            .l = .{ size[0] orelse continue, size[1] orelse continue },
            .w = .{ size[2] orelse continue, size[3] orelse continue },
        });
    }
}

/// Another section of a library may give the same bin again (a corner).
pub fn putBin(arena: Allocator, out: *Bins, base: []const u8, bin: Bin) Allocator.Error!void {
    const gop = try out.getOrPut(arena, base);
    if (!gop.found_existing) {
        gop.key_ptr.* = try arena.dupe(u8, base);
        gop.value_ptr.* = .empty;
    }
    for (gop.value_ptr.items) |b| if (std.mem.eql(u8, b.name, bin.name)) return;
    var own = bin;
    own.name = try arena.dupe(u8, bin.name);
    try gop.value_ptr.append(arena, own);
}

/// `nch` of the model name `nch.12`: SPICE bins a model by numbered
/// cards, and an instance names the base.
pub fn binBase(name: []const u8) ?[]const u8 {
    const dot = std.mem.lastIndexOfScalar(u8, name, '.') orelse return null;
    if (dot == 0 or dot + 1 == name.len) return null;
    for (name[dot + 1 ..]) |c| if (!std.ascii.isDigit(c)) return null;
    return name[0..dot];
}

/// With `src`, a name not in it is copied (the statements go away).
// Recursion: bounded by the nesting of blocks, ir.max_depth
pub fn collectModels(
    arena: Allocator,
    stmts: []const Stmt,
    out: *std.StringHashMapUnmanaged(Kind),
    subckts: *CaselessSet,
    src: ?[]const u8,
) Allocator.Error!void {
    for (stmts) |*s| {
        if (s.kind == .subckt and s.get("name") == .atom)
            try putName(subckts, arena, src, s.get("name").atom);
        if (s.kind == .model) {
            const fam = s.get("family");
            const name = s.get("name");
            var kind: ?Kind = null;
            if (fam == .atom and name == .atom) {
                kind = schema.familyKind(fam.atom);
            } else if (name == .atom and s.get("type") == .atom) {
                // A model type the tables do not know, typically a Verilog-A module.
                kind = .device;
            }
            if (kind) |k| {
                std.debug.assert(name == .atom);
                try putValue(out, arena, src, name.atom, k);
                if (binBase(name.atom)) |base| try putValue(out, arena, src, base, k);
            }
        }
        try collectModels(arena, s.body, out, subckts, src);
    }
}

pub fn sameSlots(a: Kind, b: Kind) bool {
    const x = schema.info(a).slots;
    const y = schema.info(b).slots;
    if (x.len != y.len) return false;
    for (x, y) |p, q|
        if (!std.mem.eql(u8, p.name, q.name) or p.ty != q.ty or p.list != q.list) return false;
    return true;
}

// Recursion: bounded by the nesting of blocks, ir.max_depth
pub fn retag(
    arena: Allocator,
    stmts: []Stmt,
    models: *const std.StringHashMapUnmanaged(Kind),
    subckts: *const CaselessSet,
) Allocator.Error!void {
    std.debug.assert(models.count() > 0);
    for (stmts) |*s| {
        try retag(arena, s.body, models, subckts);
        // One element letter, two device kinds told apart by the model
        // (HSPICE writes a MESFET as a J element with a MESFET level).
        if (s.kind != .instance and s.kind != .device and schema.info(s.kind).class == .device) {
            const m = s.get("master");
            const want = if (m == .atom) models.get(m.atom) orelse continue else continue;
            if (want != s.kind and want != .device and sameSlots(s.kind, want)) s.kind = want;
            continue;
        }
        // An instance of a Verilog-A module (ngspice N) whose model is of a
        // family the tables know is that family's device, as an instance is.
        if (s.kind != .instance and s.kind != .device) continue;
        const master = s.get("master");
        // A subcircuit of the name wins over a model of it.
        if (master != .atom or subckts.contains(master.atom)) continue;
        const target = models.get(master.atom) orelse continue;
        if (target == .device) {
            s.kind = .device;
            continue;
        }
        s.* = try asDevice(arena, s, master, target) orelse continue;
    }
}

/// The reverse of `resolveInstances`, for writers whose dialect has no
/// dedicated statement for a device kind: spell it as a generic instance.
/// Returns null when that would lose a value (a resistor's `r`, say).
pub fn demoteToInstance(arena: Allocator, s: *const Stmt) Allocator.Error!?Stmt {
    if (schema.info(s.kind).class != .device or s.kind == .instance) return null;
    if (schema.slotOf(s.kind, "master") == null) return null;
    if (s.kind == .device) {
        var same = s.*;
        same.kind = .instance;
        return same;
    }
    var out = try newStmt(arena, .instance, s.line);
    out.tail = s.tail;
    var buf: [schema.max_slots]Value = @splat(.none);
    const vals = buf[0..schema.info(.instance).slots.len];
    var nodes: std.ArrayList(Value) = .empty;
    var params: std.ArrayList(Param) = .empty;
    var extra: usize = 0;
    for (schema.info(s.kind).slots, 0..) |sl, i| {
        const v = s.at(i);
        if (v == .none) continue;
        if (sl.ty == .node) {
            try nodes.append(arena, v);
        } else if (std.mem.eql(u8, sl.name, "name")) {
            vals[schema.slot(.instance, "name")] = v;
        } else if (std.mem.eql(u8, sl.name, "master")) {
            vals[schema.slot(.instance, "master")] = v;
        } else if (sl.ty == .params) {
            if (v == .params) try params.appendSlice(arena, v.params);
        } else if (sl.ty == .value) {
            // `D1 a k dmod 2` says area positionally; an instance says area=2.
            try params.insert(arena, extra, .{ .key = sl.name, .val = v });
            extra += 1;
        } else return null;
    }
    std.debug.assert(extra <= params.items.len);
    if (vals[schema.slot(.instance, "master")] == .none) return null;
    vals[schema.slot(.instance, "nodes")] = .{ .list = try nodes.toOwnedSlice(arena) };
    if (params.items.len > 0)
        vals[schema.slot(.instance, "params")] = .{ .params = try params.toOwnedSlice(arena) };
    try out.pack(arena, vals);
    return out;
}

// ---- private ----

/// The instance `s` of a model of the device kind `target`, as that
/// device; null when its nodes are too few or too many for one.
fn asDevice(arena: Allocator, s: *const Stmt, master: Value, target: Kind) Allocator.Error!?Stmt {
    std.debug.assert(target != .device);
    const nodes = s.get("nodes");
    if (nodes != .list) return null;
    const slots = schema.info(target).slots;
    var want: usize = 0;
    for (slots) |sl| want += @intFromBool(sl.ty == .node and !sl.list);
    // A BJT may leave its substrate node off.
    // The substrate, bulk and thermal terminals are optional.
    // A source's port reference is only a balanced port's.
    const least: usize = if (target == .bjt or target == .mosfet)
        3
    else if (target == .vsource or target == .isource) 2 else want;
    const ok = nodes.list.len >= least and nodes.list.len <= want;
    if (!ok) return null;
    var out = try newStmt(arena, target, s.line);
    out.tail = s.tail;
    var buf: [schema.max_slots]Value = @splat(.none);
    const vals = buf[0..slots.len];
    var n: usize = 0;
    for (slots, 0..) |sl, i| {
        if (sl.ty == .node and !sl.list) {
            if (n < nodes.list.len) vals[i] = nodes.list[n];
            n += 1;
        } else if (std.mem.eql(u8, sl.name, "name")) {
            vals[i] = s.get("name");
        } else if (std.mem.eql(u8, sl.name, "master")) {
            vals[i] = master;
        } else if (sl.ty == .params) {
            vals[i] = s.get("params");
        }
    }
    try namedToSlots(arena, target, vals);
    try out.pack(arena, vals);
    return out;
}

/// What a SPICE line says positionally (`D1 a k dmod 2`) an instance
/// line says by name (`area=2`): put it where the device kind keeps it.
fn namedToSlots(arena: Allocator, target: Kind, vals: []Value) Allocator.Error!void {
    const slots = schema.info(target).slots;
    std.debug.assert(vals.len == slots.len);
    const pi = schema.slotOf(target, "params") orelse return;
    if (vals[pi] != .params) return;
    var kept: std.ArrayList(Param) = .empty;
    for (vals[pi].params) |p| {
        const si = schema.slotIndex(target, p.key);
        if (si != null and slots[si.?].ty == .value and !slots[si.?].list and
            vals[si.?] == .none and p.val != .none)
        {
            vals[si.?] = p.val;
        } else try kept.append(arena, p);
    }
    vals[pi] = if (kept.items.len > 0)
        .{ .params = try kept.toOwnedSlice(arena) }
    else
        .none;
}

// Recursion: bounded by the nesting of blocks, ir.max_depth
fn collectUnlisted(
    arena: Allocator,
    stmts: []Stmt,
    out: *std.StringHashMapUnmanaged(*Stmt),
) Allocator.Error!void {
    for (stmts) |*s| {
        if (s.kind == .model and s.get("family") == .none and s.get("type") == .atom and
            s.get("name") == .atom)
        {
            try out.put(arena, s.get("name").atom, s);
        }
        try collectUnlisted(arena, s.body, out);
    }
}

// Recursion: bounded by the nesting of blocks, ir.max_depth
fn markUsers(
    arena: Allocator,
    stmts: []const Stmt,
    models: *const std.StringHashMapUnmanaged(*Stmt),
) Allocator.Error!void {
    for (stmts) |*s| {
        try markUsers(arena, s.body, models);
        if (schema.info(s.kind).class != .device or s.kind == .instance or s.kind == .device)
            continue;
        const master = s.get("master");
        if (master != .atom) continue;
        const m = models.get(master.atom) orelse continue;
        try m.set(arena, schema.slot(.model, "family"), .{ .atom = unlisted_builtin });
    }
}

// ---- a card that is a kind of another ----

/// Whether a card of `stmts` names another it is a kind of (`base`).
// Recursion: bounded by the nesting of blocks, ir.max_depth
pub fn anyKindOf(stmts: []const Stmt) bool {
    for (stmts) |*st| {
        if (st.kind == .model and st.get("base") != .none) return true;
        if (anyKindOf(st.body)) return true;
    }
    return false;
}

/// PSpice's `ako:`: every card that names a `base` gets what that one says
/// and it does not itself, and names it no more. A base that is itself such
/// a card is settled first. One that is not here is said, and stays named.
pub fn resolveKindsOf(
    arena: Allocator,
    nl: *ir.Netlist,
    report: *ir.Report,
) Allocator.Error!void {
    if (!anyKindOf(nl.stmts)) return;
    try kindsOf(arena, &.{ .stmts = nl.stmts, .outer = null }, report);
}

/// A block's statements and those of the blocks around it.
const Scope = struct { stmts: []Stmt, outer: ?*const Scope };

/// How many cards may stand behind one: a card that is a kind of itself ends here.
const max_kinds = 16;

// Recursion: bounded by the nesting of blocks, ir.max_depth
fn kindsOf(arena: Allocator, sc: *const Scope, report: *ir.Report) Allocator.Error!void {
    for (sc.stmts) |*st| {
        if (st.kind == .model) try kindOf(arena, sc, st, report, 0);
        if (st.body.len > 0) try kindsOf(arena, &.{ .stmts = st.body, .outer = sc }, report);
    }
}

// Recursion: `depth`, to max_kinds
fn kindOf(
    arena: Allocator,
    sc: *const Scope,
    st: *Stmt,
    report: *ir.Report,
    depth: u32,
) Allocator.Error!void {
    if (st.get("base") != .atom) return;
    // Read with the word that says it: `ako:q1`.
    const word = st.get("base").atom;
    const base = word[if (std.mem.indexOfScalar(u8, word, ':')) |at| at + 1 else 0..];
    const card = baseOf(sc, base, st) orelse {
        report.add(.@"error", .loss, st.line, "model '{s}' is a kind of '{s}', and no card of " ++
            "that name is here: what it says is missing", .{ st.get("name").atom, base });
        return;
    };
    if (depth == max_kinds) return;
    try kindOf(arena, sc, card, report, depth + 1);
    const own = paramsOf(st);
    const theirs = paramsOf(card);
    var all: std.ArrayList(ir.Param) = .empty;
    for (theirs) |p| {
        for (own) |o| {
            if (std.ascii.eqlIgnoreCase(o.key, p.key)) break;
        } else try all.append(arena, p);
    }
    try all.appendSlice(arena, own);
    try st.own(arena);
    if (all.items.len > 0)
        try st.set(arena, schema.slot(.model, "params"), .{ .params = all.items });
    // The level that chose the family may stand on the other card alone.
    inline for (.{ "family", "polarity" }) |slot| if (card.get(slot) == .atom)
        try st.set(arena, schema.slot(.model, slot), card.get(slot));
    try st.set(arena, schema.slot(.model, "base"), .none);
}

fn paramsOf(card: *const Stmt) []const ir.Param {
    return if (card.get("params") == .params) card.get("params").params else &.{};
}

/// The nearest card named `name` that is not `st` itself.
fn baseOf(sc: *const Scope, name: []const u8, st: *const Stmt) ?*Stmt {
    var at: ?*const Scope = sc;
    while (at) |s| : (at = s.outer) for (s.stmts) |*m| {
        if (m != st and m.kind == .model and m.get("name") == .atom and
            std.ascii.eqlIgnoreCase(m.get("name").atom, name)) return m;
    };
    return null;
}
