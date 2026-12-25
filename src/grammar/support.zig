//! What a dialect says of whole kinds: `verilog-a` and `verilog`, how it
//! takes the two languages, which every dialect has to say; and the lines
//! `no *` and `inert *`, of every kind nothing else in the file is about.

const std = @import("std");
const schema = @import("schema");
const context = @import("context.zig");
const tables = @import("tables.zig");
const types = @import("types.zig");
const C = context.C;
const Error = context.Error;
const Grammar = tables.Grammar;
const Hdl = types.Hdl;
const Rest = types.Rest;

/// `verilog-a source|compiled|plugin|none : how` (`source compiled`: both)
/// and `verilog modules|none : how`.
pub fn hdl(c: *C, g: *Grammar, no: u32, head: []const u8, rest: []const u8) Error!void {
    const analog = std.mem.eql(u8, head, "verilog-a");
    const colon = std.mem.indexOf(u8, rest, " : ") orelse rest.len;
    const words = std.mem.trim(u8, rest[0..colon], " \t");
    const both = analog and std.mem.eql(u8, words, "source compiled");
    const how = std.meta.stringToEnum(Hdl.How, if (both) "source" else words);
    const known = how != null and (how == .none or analog != (how == .modules));
    if (!known or colon == rest.len) return c.fail(no, "{s} is `{s} {s}|none : how`", .{
        head, head, if (analog) "source|compiled|plugin" else "modules",
    });
    const said: Hdl = .{
        .how = how.?,
        .compiled = both or how.? == .compiled,
        .why = rest[colon + 3 ..],
    };
    if (analog) g.verilog_a = said else g.verilog = said;
}

/// `no *[class] : why`, `inert *[class] : why`, kept until every other line
/// is read; null where the line is not one.
pub fn restOf(c: *C, g: *Grammar, no: u32, inert: bool, rest: []const u8) Error!bool {
    if (rest[0] != '*') return false;
    const colon = std.mem.indexOf(u8, rest, " : ") orelse
        return c.fail(no, "expected `* : why` or `*class : why`", .{});
    const word = std.mem.trim(u8, rest[1..colon], " \t");
    const class = std.meta.stringToEnum(schema.Class, word);
    if (word.len > 0 and class == null) return c.fail(no, "'{s}' is no class of kinds", .{word});
    g.rests = try c.add(Rest, g.rests, .{
        .inert = inert,
        .class = class,
        .why = rest[colon + 3 ..],
    });
    return true;
}

/// The language it does not take, an absent kind for the reason it says;
/// then the `*` lines, for each kind the dialect says nothing else of.
pub fn settle(c: *C, g: *Grammar) Error!void {
    for ([_]?Hdl{ g.verilog_a, g.verilog }, [_]schema.Kind{ .hdl, .verilog }) |said, kind| {
        if (said == null or g.canWrite(kind) or g.statementInert(kind) != null) continue;
        g.absent = try c.add(types.Absent, g.absent, .{
            .kind = kind,
            .slot = types.no_slot,
            .reason = said.?.why,
        });
    }
    for (schema.table) |info| {
        const kind = info.kind;
        if (kind == .comment or kind == .annotation or kind == .@"opaque") continue;
        if (g.canWrite(kind)) continue;
        if (g.absentReason(kind) != null or g.statementInert(kind) != null) continue;
        if (g.movedTo(kind) != null) continue;
        const line = for (g.rests) |*r| {
            if (r.class == null or r.class.? == info.class) break r;
        } else continue;
        if (line.inert) {
            const in: types.Inert = .{ .kind = kind, .key = "", .text = line.why };
            g.inerts = try c.add(types.Inert, g.inerts, in);
        } else g.absent = try c.add(types.Absent, g.absent, .{
            .kind = kind,
            .slot = types.no_slot,
            .reason = line.why,
        });
    }
}

/// Does the grammar say how it takes Verilog-A and Verilog, and have the
/// rules it says so by? For a dialect that is used: a netlist with either
/// in it goes nowhere else.
pub fn complete(
    gpa: std.mem.Allocator,
    g: *const Grammar,
    file: []const u8,
    diag: *context.Diag,
) Error!void {
    var ctx: C = .{ .gpa = gpa, .diag = diag, .file = file, .name = g.name };
    const c = &ctx;
    const missing = "dialect '{s}' does not say `{s} {s}|none : how`";
    const a = g.verilog_a orelse
        return c.fail(1, missing, .{ g.name, "verilog-a", "source|compiled|plugin" });
    const d = g.verilog orelse
        // lint: dialect-name the directive, not the dialect
        return c.fail(1, missing, .{ g.name, "verilog", "modules" });
    if ((a.how == .source or a.how == .compiled) and !g.canWrite(.hdl))
        return c.fail(1, "`verilog-a {s}`, and no rule writes `hdl`", .{@tagName(a.how)});
    if (a.how == .plugin and g.plugin == null)
        return c.fail(1, "`verilog-a plugin`, and there is no plugin block", .{});
    if (d.how == .modules and !g.canWrite(.verilog))
        return c.fail(1, "`verilog modules`, and no rule writes `verilog`", .{});
}
