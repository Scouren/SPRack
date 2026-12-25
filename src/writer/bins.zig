//! Binned model cards: `nch.1`, `nch.2`, ... of a netlist → one model `nch`
//! whose body holds them, for a dialect that writes binned models as one
//! block (Spectre), and that block written: its header names the type,
//! each bin is a line.

const std = @import("std");
const schema = @import("schema");
const ir = @import("ir");
const blocks = @import("blocks.zig");
const output = @import("output.zig");
const cards = @import("cards.zig");
const statement = @import("statement.zig");

const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const Writer = statement.Writer;
const Error = Writer.Error;

/// Model cards `nch.1`, `nch.2`, ... grouped under `nch` by
/// `groupBins`: the block's header names the type, each bin is a line.
pub fn binnedModel(w: *Writer, st: *const ir.Stmt) Error!void {
    assert(st.kind == .model);
    const b = w.g.blockOf(.model).?;
    const a = w.arena;
    const ti = schema.slot(.model, "type");
    const ni = schema.slot(.model, "name");
    var bins: std.ArrayList(ir.Stmt) = .empty;
    var head = st.*;
    head.body = &.{};
    try head.own(a);
    for (st.body) |*child| {
        if (child.kind != .model) {
            try bins.append(a, child.*);
            continue;
        }
        const m = (cards.unmapModel(w, a, child) catch |err| switch (err) {
            error.Skip => continue,
            else => |e| return e,
        }) orelse continue;
        var bin = m;
        try bin.own(a);
        if (head.at(ti) == .none) try head.set(a, ti, m.at(ti));
        const full = child.get("name").atom;
        const dot = std.mem.lastIndexOfScalar(u8, full, '.').?;
        try bin.set(a, ni, .{ .atom = full[dot + 1 ..] });
        try bin.set(a, ti, .none);
        try bins.append(a, bin);
    }
    var e = w.emitter(a, &head);
    if (!try e.seq(b.open)) {
        w.report.add(
            .@"error",
            .invalid,
            st.line,
            "model: required values missing for the {s} form",
            .{w.g.name},
        );
        return;
    }
    try output.lineTail(w, e.buf.items, st.tail);
    for (bins.items) |*bin| try blocks.stmt(w, bin);
    e.buf.clearRetainingCapacity();
    if (try e.seq(b.close)) try output.line(w, e.buf.items);
}

/// For a dialect that writes binned models as one block (Spectre), the
/// model cards `nch.1`, `nch.2`, ... of a list become one model `nch`
/// whose body holds them, where the first of them stood.
// Recursion: bounded by the nesting of blocks, ir.max_depth
pub fn groupBins(arena: Allocator, stmts: []const ir.Stmt) Allocator.Error![]const ir.Stmt {
    var groups: std.StringArrayHashMapUnmanaged(std.ArrayList(ir.Stmt)) = .empty;
    for (stmts) |*s| {
        const base = binBase(s) orelse continue;
        const gop = try groups.getOrPut(arena, base);
        if (!gop.found_existing) gop.value_ptr.* = .empty;
        try gop.value_ptr.append(arena, s.*);
    }
    var any_body = false;
    for (stmts) |s| any_body = any_body or s.body.len > 0;
    if (groups.count() == 0 and !any_body) return stmts;
    var out: std.ArrayList(ir.Stmt) = .empty;
    var done: std.StringHashMapUnmanaged(void) = .empty;
    for (stmts) |*s| {
        if (binBase(s)) |base| {
            if ((try done.getOrPut(arena, base)).found_existing) continue;
            var parent = try ir.newStmt(arena, .model, s.line);
            try parent.set(arena, schema.slot(.model, "name"), .{ .atom = base });
            parent.body = groups.get(base).?.items;
            try out.append(arena, parent);
            continue;
        }
        var copy = s.*;
        if (s.body.len > 0) copy.body = @constCast(try groupBins(arena, s.body));
        try out.append(arena, copy);
    }
    assert(out.items.len <= stmts.len);
    return out.items;
}

/// An instance `st` of a binned model for a dialect that picks no bin
/// (`nobins`): of the bin its size is in where that is a number, else in a
/// conditional block with a branch for each. False: of no binned model.
///
/// A size is in a bin from its lower bound to below the upper one; the width
/// is the whole one or that of one finger, by the source's rule. A target that
/// picks the bin by the other (`bins`) is given the bin where the sizes are
/// numbers, and it is said where they are not.
// ponytail: a size given as a number is taken for one that stays; an analysis
// that sweeps the size of that very device would need the block.
pub fn chosen(w: *Writer, st: *const ir.Stmt) Error!bool {
    const picks = w.g.no_bins.len == 0;
    if (picks and !otherWidth(w)) return false;
    const mi = schema.slotOf(st.kind, "master") orelse return false;
    const pi = schema.slotOf(st.kind, "params") orelse return false;
    if (st.at(mi) != .atom) return false;
    const base = st.at(mi).atom;
    // A subcircuit may have the name of the model it holds (GF180).
    const called = w.subckts.contains(base) or (if (w.env) |e| e.subckts.contains(base) else false);
    if (st.kind == .instance and called) return false;
    const list = binsOf(w, base) orelse return false;
    assert(list.items.len > 0);
    if (picks and !manyFingers(st.at(pi))) return false;
    const a = w.arena;
    const scale = w.sizes();
    const over: ?[]const u8 = if (w.by_finger) "nf" else null;
    const l = (try size(a, st.at(pi), "l", null, scale)) orelse
        return !picks and without(w, st, base, "l");
    const wide = (try size(a, st.at(pi), "w", over, scale)) orelse
        return !picks and without(w, st, base, "w");
    if (picks) {
        if (try sameBin(a, list.items, st.at(pi), scale)) return false;
        if (l.value == null or wide.value == null or !w.g.bins_named) {
            sayWidth(w, st, base);
            return false;
        }
    }
    var one = st.*;
    if (l.value != null and wide.value != null) {
        const bin = for (list.items) |b| {
            if (inside(l.value.?, b.l) and inside(wide.value.?, b.w)) break b;
        } else {
            const of = if (over != null) ", the width of one finger" else "";
            w.report.add(.@"error", .invalid, st.line, "{s}: no bin of model '{s}' is for " ++
                "l={e} and w={e}{s}", .{ @tagName(st.kind), base, l.value.?, wide.value.?, of });
            return true;
        };
        if (picks) w.report.add(.info, .oneway, st.line, "{s}: '{s}' names the bin '{s}' of its " ++
            "model, which {s} would not pick for this NF", .{
            @tagName(st.kind), base, bin.name, w.g.name,
        });
        try one.own(a);
        try one.set(a, mi, .{ .atom = bin.name });
        try blocks.stmt(w, &one);
        return true;
    }
    if (!(try w.binned.getOrPut(w.perm, try w.perm.dupe(u8, base))).found_existing)
        w.report.add(.info, .oneway, st.line, "model '{s}': {s}; an instance is written once " ++
            "for each of its {d} bins, in a conditional block on l and w", .{
            base, w.g.no_bins, list.items.len,
        });
    var body: std.ArrayList(ir.Stmt) = .empty;
    var block = try ir.newStmt(a, .cond_if, st.line);
    for (list.items, 0..) |b, i| {
        const cond: ir.Value = .{ .expr = try std.fmt.allocPrint(
            a,
            "{0s}>={2e}&&{0s}<{3e}&&{1s}>={4e}&&{1s}<{5e}",
            .{ l.text, wide.text, b.l[0] - slack, b.l[1] - slack, b.w[0] - slack, b.w[1] - slack },
        ) };
        if (i == 0) try block.set(a, schema.slot(.cond_if, "cond"), cond) else {
            var elif = try ir.newStmt(a, .cond_elif, st.line);
            try elif.set(a, schema.slot(.cond_elif, "cond"), cond);
            try body.append(a, elif);
        }
        one = st.*;
        try one.own(a);
        try one.set(a, mi, .{ .atom = b.name });
        try body.append(a, one);
    }
    // A size of no bin stops the simulator at a model that is not there.
    try body.append(a, try ir.newStmt(a, .cond_else, st.line));
    one = st.*;
    try one.own(a);
    try one.set(a, mi, .{ .atom = try std.fmt.allocPrint(a, "{s}__no_bin", .{base}) });
    try body.append(a, one);
    block.body = body.items;
    // What the instance itself has to say is said once, not for every bin.
    one = body.items[0];
    const out = w.out;
    var nowhere: std.Io.Writer.Discarding = .init(&.{});
    w.out = &nowhere.writer;
    try blocks.stmt(w, &one);
    w.out = out;
    const mute = w.report.mute;
    w.report.mute = true;
    defer w.report.mute = mute;
    try blocks.stmt(w, &block);
    return true;
}

/// An instance of a subcircuit that hands its number of fingers to a device
/// of a binned model, for a target that picks the bin by the other width: said,
/// where the two widths are not seen to be in one bin.
pub fn wrapped(w: *Writer, st: *const ir.Stmt) Error!void {
    if (st.kind != .instance or w.g.no_bins.len > 0 or !otherWidth(w)) return;
    if (st.get("master") != .atom) return;
    const name = st.get("master").atom;
    const model = w.fingered.get(name) orelse
        (if (w.env) |e| e.fingered.get(name) else null) orelse return;
    const list = binsOf(w, model) orelse return;
    const params = st.get("params");
    if (!manyFingers(params)) return;
    // ponytail: the subcircuit is taken to hand its w and l on as they are.
    if (try sameBin(w.arena, list.items, params, w.sizes())) return;
    sayWidth(w, st, name);
}

/// The bins of the models `renames` gives another name, under that name.
pub fn renamed(w: *Writer, renames: anytype) Allocator.Error!void {
    if (w.g.no_bins.len == 0) return;
    var it = renames.iterator();
    while (it.next()) |r| {
        const old = r.key_ptr.*;
        const list = w.bins.get(old) orelse
            (if (w.env) |e| e.bins.get(old) else null) orelse continue;
        for (list.items) |b| {
            var own = b;
            own.name = try std.mem.concat(w.perm, u8, &.{ r.value_ptr.*, b.name[old.len..] });
            try ir.putBin(w.perm, &w.bins, r.value_ptr.*, own);
        }
    }
}

// ---- private ----

fn binsOf(w: *const Writer, model: []const u8) ?std.ArrayList(ir.Bin) {
    return w.bins.get(model) orelse if (w.env) |e| e.bins.get(model) else null;
}

/// The target picks a bin by the other width than the source, and has no
/// option to say so.
fn otherWidth(w: *const Writer) bool {
    return w.by_finger != w.g.by_finger and
        !w.g.writesSlot(.options, schema.slot(.options, "wnflag"));
}

/// `nf` is given, and is not the number 1: the two widths may differ.
fn manyFingers(params: ir.Value) bool {
    const nf = param(params, "nf") orelse return false;
    return nf != .num or nf.num.toFloat() > 1;
}

/// The whole width and that of one finger are in the same bin, where the
/// sizes are numbers.
fn sameBin(a: Allocator, list: []const ir.Bin, params: ir.Value, scale: f64) Allocator.Error!bool {
    const l = (try size(a, params, "l", null, scale) orelse return false).value orelse return false;
    const whole = (try size(a, params, "w", null, scale) orelse return false).value;
    const finger = (try size(a, params, "w", "nf", scale) orelse return false).value;
    if (whole == null or finger == null) return false;
    for (list) |b| if (inside(l, b.l) and inside(whole.?, b.w)) return inside(finger.?, b.w);
    return false;
}

fn sayWidth(w: *Writer, st: *const ir.Stmt, of: []const u8) void {
    w.report.add(.warning, .caveat, st.line, "{s} '{s}': with NF other than 1 the bin of its " ++
        "model may be another: {s}", .{ @tagName(st.kind), of, w.g.bins_text });
}

/// ngspice takes a size this near a bound for the bound (1e-15 m).
const slack = 1e-15;

/// A size of an instance in metres: as an expression, and its value where it
/// is made of numbers.
const Size = struct { text: []const u8, value: ?f64 };

fn size(
    a: Allocator,
    params: ir.Value,
    key: []const u8,
    over: ?[]const u8,
    scale: f64,
) Allocator.Error!?Size {
    const num = param(params, key) orelse return null;
    const den = if (over) |o| param(params, o) else null;
    var text = try std.fmt.allocPrint(a, "({s})", .{try valueOf(a, num)});
    if (scale != 1) text = try std.fmt.allocPrint(a, "{s}*{e}", .{ text, scale });
    if (den) |d| text = try std.fmt.allocPrint(a, "{s}/({s})", .{ text, try valueOf(a, d) });
    const known = num == .num and (den == null or den.? == .num);
    const n = if (known) num.num.toFloat() * scale else 0;
    if (!known) return .{ .text = text, .value = null };
    return .{ .text = text, .value = if (den) |d| n / d.num.toFloat() else n };
}

fn valueOf(a: Allocator, v: ir.Value) Allocator.Error![]const u8 {
    return switch (v) {
        .num => |n| n.text(a),
        .expr, .atom => |t| t,
        else => "0",
    };
}

fn param(params: ir.Value, key: []const u8) ?ir.Value {
    if (params != .params) return null;
    for (params.params) |p| if (std.ascii.eqlIgnoreCase(p.key, key)) return p.val;
    return null;
}

fn inside(x: f64, bounds: [2]f64) bool {
    return x >= bounds[0] - slack and x < bounds[1] - slack;
}

fn without(w: *Writer, st: *const ir.Stmt, base: []const u8, key: []const u8) bool {
    w.report.add(.@"error", .unsupported, st.line, "{s}: '{s}' has bins and {s}; the instance " ++
        "gives no {s} to pick one by", .{ @tagName(st.kind), base, w.g.no_bins, key });
    return true;
}

/// `nch` of the model card `nch.12`, or null.
fn binBase(st: *const ir.Stmt) ?[]const u8 {
    if (st.kind != .model or st.get("name") != .atom) return null;
    return ir.binBase(st.get("name").atom);
}
