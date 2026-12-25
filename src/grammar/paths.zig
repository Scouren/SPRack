//! Names through subcircuits: `x1.n` is the node `n` in the instance `x1`,
//! whatever the dialect joins the two with (`X1:N`, `m.x1.m1`), and how a
//! name with characters the dialect's names have not is escaped.

const std = @import("std");
const tables = @import("tables.zig");
const Allocator = std.mem.Allocator;
const Grammar = tables.Grammar;

/// How a dialect joins a path, and whether the leaf's letter goes before a
/// device's (`hierl`).
pub const Hier = struct { sep: []const u8 = ".", letter: bool = false };

/// `hier`, `hierl` of the grammar's signals; `.` by default.
pub fn hierOf(g: *const Grammar) Hier {
    for (g.signals) |sf| {
        if (std.mem.eql(u8, sf.form, "hier")) return .{ .sep = sf.template };
        if (std.mem.eql(u8, sf.form, "hierl")) return .{ .sep = sf.template, .letter = true };
    }
    return .{};
}

/// The canonical `path` as `g` writes it. `device`: of a device, not of a
/// node. `flat`: a name with dots in it, not a path.
pub fn write(
    a: Allocator,
    g: *const Grammar,
    path: []const u8,
    device: bool,
    flat: bool,
) Allocator.Error![]const u8 {
    const plain = std.mem.indexOfScalar(u8, path, '.') == null;
    if (plain or flat) return if (g.names) |*n| n.escaped(a, path) else path;
    const h = hierOf(g);
    const last = path[std.mem.lastIndexOfScalar(u8, path, '.').? + 1 ..];
    // Already in the letter form (`m.x1.m1`, the way ngspice names it): left as it is.
    const lettered = path.len > 3 and path[1] == '.' and last.len > 0 and
        std.ascii.toLower(path[0]) == std.ascii.toLower(last[0]);
    var out: std.ArrayList(u8) = .empty;
    if (device and h.letter and last.len > 0 and !lettered) {
        try out.append(a, std.ascii.toLower(last[0]));
        try out.appendSlice(a, h.sep);
    }
    const whole = if (g.names) |n| !n.each else false;
    var it = std.mem.splitScalar(u8, path, '.');
    var first = true;
    while (it.next()) |seg| : (first = false) {
        if (!first) try out.appendSlice(a, h.sep);
        const each = if (g.names) |*n| n.each else false;
        try out.appendSlice(a, if (each) try g.names.?.escaped(a, seg) else seg);
    }
    // A mark around a name goes around the path: `'x1:n[0]'`.
    return if (whole) g.names.?.escaped(a, out.items) else out.items;
}

/// A path as `g` spells it, its escapes gone, as the canonical `x1.m1`.
pub fn canon(
    a: Allocator,
    g: *const Grammar,
    path: []const u8,
    device: bool,
) Allocator.Error![]const u8 {
    const h = hierOf(g);
    var s = path;
    if (h.letter and device) letter: {
        const last = std.mem.lastIndexOf(u8, s, h.sep) orelse break :letter;
        const first = std.mem.indexOf(u8, s, h.sep).?;
        const leaf = s[last + h.sep.len ..];
        if (first != 1 or last == first or leaf.len == 0) break :letter;
        if (std.ascii.toLower(s[0]) == std.ascii.toLower(leaf[0])) s = s[first + h.sep.len ..];
    }
    if (std.mem.eql(u8, h.sep, ".") or std.mem.indexOf(u8, s, h.sep) == null) return s;
    return std.mem.replaceOwned(u8, a, s, h.sep, ".");
}
