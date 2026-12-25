//! Directives of how a dialect's model of a family computes, by the
//! parameters of its card: `threshold`, `computes`, `edge`,
//! `unscaled` and `noparam`.

const std = @import("std");
const schema = @import("schema");
const context = @import("context.zig");
const tables = @import("tables.zig");
const types = @import("types.zig");
const C = context.C;
const Error = context.Error;
const args = context.args;
const Grammar = tables.Grammar;
const Computes = types.Computes;
const Edge = types.Edge;
const NoParam = types.NoParam;
const Threshold = types.Threshold;
const Unscaled = types.Unscaled;

/// `threshold family : on off = mid half`.
pub fn threshold(c: *C, g: *Grammar, no: u32, rest: []const u8) Error!void {
    const e = try args(c, no, rest);
    if (e.len != 7 or !std.mem.eql(u8, e[1], ":") or !std.mem.eql(u8, e[4], "="))
        return c.fail(no, "threshold is `threshold family : on off = mid half`", .{});
    if (schema.familyKind(e[0]) == null)
        return c.fail(no, "unknown model family '{s}'", .{e[0]});
    g.thresholds = try c.add(
        Threshold,
        g.thresholds,
        .{ .family = e[0], .on = e[2], .off = e[3], .mid = e[5], .half = e[6] },
    );
}

/// `computes family key... : formula`.
pub fn computes(c: *C, g: *Grammar, no: u32, rest: []const u8) Error!void {
    const colon = std.mem.indexOf(u8, rest, " : ") orelse return c.fail(
        no,
        "computes is `computes family key... : formula`",
        .{},
    );
    const e = try args(c, no, rest[0..colon]);
    if (e.len < 2) return c.fail(no, "computes needs a model family and a parameter", .{});
    if (schema.familyKind(e[0]) == null)
        return c.fail(no, "unknown model family '{s}'", .{e[0]});
    g.computes = try c.add(
        Computes,
        g.computes,
        .{ .family = e[0], .keys = e[1..], .text = rest[colon + 3 ..] },
    );
}

/// `edge family key [beside] : text`, and of a device's own parameters
/// `edge family device key... [when version<n] : text`.
pub fn edge(c: *C, g: *Grammar, no: u32, rest: []const u8) Error!void {
    const colon = std.mem.indexOf(u8, rest, " : ") orelse return c.fail(
        no,
        "edge is `edge family key [beside] : text`",
        .{},
    );
    var e = try args(c, no, rest[0..colon]);
    if (e.len > 0 and schema.familyKind(e[0]) == null)
        return c.fail(no, "unknown model family '{s}'", .{e[0]});
    var line: Edge = .{ .family = "", .key = "", .text = rest[colon + 3 ..] };
    if (e.len > 2 and std.mem.eql(u8, e[1], "device")) {
        line.device = true;
        if (e.len > 4 and std.mem.eql(u8, e[e.len - 2], "when")) {
            line.below = try versionBelow(c, no, e[e.len - 1]);
            e = e[0 .. e.len - 2];
        }
        line.family = e[0];
        for (e[2..]) |key| {
            line.key = key;
            g.edges = try c.add(Edge, g.edges, line);
        }
        return;
    }
    if (e.len != 2 and e.len != 3)
        return c.fail(no, "edge needs a model family and a parameter, or two of a card", .{});
    line.family = e[0];
    line.key = e[1];
    if (e.len == 3) line.beside = e[2];
    g.edges = try c.add(Edge, g.edges, line);
}

/// `bins total|finger [named] [: text]`, the text what a device whose bin
/// the source picks by the other width is told.
pub fn bins(c: *C, g: *Grammar, no: u32, rest: []const u8) Error!void {
    const colon = std.mem.indexOf(u8, rest, " : ") orelse rest.len;
    const e = try args(c, no, rest[0..colon]);
    const named = e.len == 2 and std.mem.eql(u8, e[1], "named");
    const finger = e.len > 0 and std.mem.eql(u8, e[0], "finger");
    if (e.len == 0 or !(finger or std.mem.eql(u8, e[0], "total")) or (e.len > 1 and !named))
        return c.fail(no, "bins is `bins total|finger [named] : text`", .{});
    g.by_finger = finger;
    g.bins_named = named;
    g.bins_text = if (colon < rest.len) rest[colon + 3 ..] else "";
}

/// The number of `version<n`, the one condition a line may have.
fn versionBelow(c: *C, no: u32, word: []const u8) Error!f64 {
    const below = "version<";
    if (std.mem.startsWith(u8, word, below)) {
        if (std.fmt.parseFloat(f64, word[below.len..])) |n| return n else |_| {}
    }
    return c.fail(no, "expected `version<n`, not '{s}'", .{word});
}

/// `unscaled family key... [unless version<n]`, a key an area with `^2`.
pub fn unscaled(c: *C, g: *Grammar, no: u32, rest: []const u8) Error!void {
    var e = try args(c, no, rest);
    if (e.len < 2 or schema.familyKind(e[0]) == null)
        return c.fail(no, "unscaled is `unscaled family key... [unless version<n]`", .{});
    var line: Unscaled = .{ .family = e[0], .keys = &.{} };
    if (e.len > 3 and std.mem.eql(u8, e[e.len - 2], "unless")) {
        line.from = try versionBelow(c, no, e[e.len - 1]);
        e = e[0 .. e.len - 2];
    }
    for (e[1..]) |key| {
        const area = std.mem.endsWith(u8, key, "^2");
        line.keys = try c.add(Unscaled.Key, line.keys, .{
            .name = if (area) key[0 .. key.len - 2] else key,
            .power = if (area) 2 else 1,
        });
    }
    g.unscaled = try c.add(Unscaled, g.unscaled, line);
}

/// `noparam family key[=value] warning|error : text`.
pub fn noparam(c: *C, g: *Grammar, no: u32, rest: []const u8) Error!void {
    const colon = std.mem.indexOf(u8, rest, " : ") orelse return c.fail(
        no,
        "noparam is `noparam family key[=value] warning|error : text`",
        .{},
    );
    const e = try args(c, no, rest[0..colon]);
    if (e.len != 3)
        return c.fail(no, "noparam needs a model family, a parameter and a severity", .{});
    if (!(std.mem.eql(u8, e[2], "error") or std.mem.eql(u8, e[2], "warning")))
        return c.fail(no, "noparam severity is warning or error, not '{s}'", .{e[2]});
    if (schema.familyKind(e[0]) == null)
        return c.fail(no, "unknown model family '{s}'", .{e[0]});
    const eq = std.mem.indexOfScalar(u8, e[1], '=') orelse e[1].len;
    // The key is the word before any '=' in it.
    std.debug.assert(eq <= e[1].len);
    if (eq < e[1].len)
        _ = std.fmt.parseFloat(f64, e[1][eq + 1 ..]) catch return c.fail(
            no,
            "noparam takes a plain number after '='",
            .{},
        );
    g.noparams = try c.add(NoParam, g.noparams, .{
        .family = e[0],
        .key = e[1][0..eq],
        .value = if (eq < e[1].len) e[1][eq + 1 ..] else "",
        .err = std.mem.eql(u8, e[2], "error"),
        .text = rest[colon + 3 ..],
    });
}
