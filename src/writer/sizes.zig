//! What a device's model makes of an instance parameter in one of the two
//! dialects alone: `options.scale` multiplies a size (`unscaled` lines),
//! and a parameter works otherwise (`edge ... device` lines).

const std = @import("std");
const schema = @import("schema");
const expr = @import("expr");
const ir = @import("ir");
const tables = @import("tables.zig");
const statement = @import("statement.zig");
const Allocator = std.mem.Allocator;
const Writer = statement.Writer;

/// The parameters `given` to the device `st`: a size with the factor written
/// out where the target alone leaves it to the netlist, and taken out where
/// the source alone does. An `edge` of one of the two is said once a model.
/// `given` itself where nothing changes.
pub fn crossed(
    w: *Writer,
    a: Allocator,
    st: *const ir.Stmt,
    given: []const ir.Param,
) Allocator.Error![]const ir.Param {
    // An instance is no device: one that is written as an instance of its
    // model comes by twice, as the device first.
    if (st.kind == .instance or st.get("master") != .atom) return given;
    const model = st.get("master").atom;
    const family = w.familyOf(model);
    if (family.len == 0) return given;
    const version = w.versionOf(model);
    // Without a source grammar (a circuit built in Python) the factor
    // reaches every size, and every parameter works.
    const from = w.sourceGrammar(st);
    const spelled = if (from) |g| g.paramsOf(st.kind) else null;
    const scale = w.sizes();
    var out: []ir.Param = &.{};
    for (given, 0..) |p, i| {
        if (p.val == .none) continue;
        const key = if (spelled) |t| tables.spellingCanon(t, p.key) orelse p.key else p.key;
        const here = w.g.deviceEdge(family, version, key);
        const there = if (from) |g| g.deviceEdge(family, version, key) else null;
        const zero = p.val == .num and p.val.num.toFloat() == 0;
        if (!zero and (here == null) != (there == null)) {
            const text = (here orelse there.?).text;
            const about = try std.mem.concat(w.perm, u8, &.{ model, " ", text });
            if (!(try w.edges_said.getOrPut(w.perm, about)).found_existing)
                w.report.add(.warning, .caveat, st.line, "{s} '{s}': {s}: {s}", .{
                    @tagName(st.kind), model, p.key, text,
                });
        }
        if (scale == 1) continue;
        const missing = if (from) |g| g.unscaledPower(family, version, key) else 0;
        var times = @as(i8, w.g.unscaledPower(family, version, key)) - missing;
        if (times == 0) continue;
        if (out.len == 0) out = try a.dupe(ir.Param, given);
        const by: ir.Value = .{ .num = try .of(a, scale) };
        while (times > 0) : (times -= 1) out[i].val = try expr.arith(a, .mul, out[i].val, by);
        while (times < 0) : (times += 1) out[i].val = try expr.arith(a, .div, out[i].val, by);
    }
    if (out.len > 0) {
        var em = w.emitter(a, st);
        w.report.add(.info, .oneway, st.line, "{s}: {s}: options.scale does not multiply the " ++
            "same sizes in {s} and {s}, so the factor is in them", .{
            @tagName(st.kind),                      try em.describe(.{ .params = out }),
            if (from) |g| g.name else "the source", w.g.name,
        });
    }
    std.debug.assert(out.len == 0 or out.len == given.len);
    return if (out.len > 0) out else given;
}
