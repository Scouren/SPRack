//! What a script sees of its netlist: the nodes, the devices, the analyses
//! in the order the simulator runs them, the parameters handed to it.

const std = @import("std");
const schema = @import("schema");
const ir = @import("ir");
const Allocator = std.mem.Allocator;
const Kind = schema.Kind;
const Stmt = ir.Stmt;

pub fn NameMap(comptime T: type) type {
    const load = std.hash_map.default_max_load_percentage;
    return std.HashMapUnmanaged([]const u8, T, ir.Caseless, load);
}

pub const Net = struct {
    nodes: ir.CaselessSet = .empty,
    devices: NameMap(*const Stmt) = .empty,
    /// The analyses, as `run` runs them.
    analyses: std.ArrayList(*const Stmt) = .empty,
    /// `.csparam k={e}`: what a script reads as `k`.
    handed: NameMap(ir.Value) = .empty,
    /// The parameters, and the names of measurements.
    params: ir.CaselessSet = .empty,
    measures: ir.CaselessSet = .empty,
    /// The names of the netlist's own measurements.
    own: ir.CaselessSet = .empty,
    /// A value of it is drawn at random.
    random: bool = false,
    /// What `.save` lines name, and whether there is one.
    saved: ir.CaselessSet = .empty,
    saves: bool = false,
    /// It includes files, which may hold nodes of its own level.
    open: bool = false,

    pub fn of(a: Allocator, stmts: []const Stmt) Allocator.Error!Net {
        var net: Net = .{};
        for (stmts) |*st| {
            net.random = net.random or drawn(st);
            try net.nodesOf(a, st);
            const name = st.get("name");
            switch (st.kind) {
                .csparam, .param => if (st.get("params") == .params)
                    for (st.get("params").params) |p| if (st.kind == .param)
                        try net.params.put(a, p.key, {})
                    else
                        try net.handed.put(a, p.key, p.val),
                .measure => if (name == .atom) try net.measures.put(a, name.atom, {}),
                .save => try net.save(a, st),
                .include, .lib => net.open = true,
                else => if (schema.info(st.kind).class == .device and name == .atom)
                    try net.devices.put(a, name.atom, st),
            }
        }
        net.own = try net.measures.clone(a);
        // ngspice runs them by kind, whatever their order (measured, 47: of
        // .tran .ac .op .dc the last is the .tran).
        for ([_]Kind{ .ac, .dc, .op, .tran, .pz, .tf, .disto, .noise, .sens, .sp }) |k|
            for (stmts) |*st| if (st.kind == k) try net.analyses.append(a, st);
        return net;
    }

    pub fn save(net: *Net, a: Allocator, st: *const Stmt) Allocator.Error!void {
        std.debug.assert(st.kind == .save);
        net.saves = true;
        const v = st.get("signals");
        for (if (v == .list) v.list else &[_]ir.Value{v}) |s|
            if (s == .atom) try net.saved.put(a, s.atom, {});
    }

    /// Is `name` a voltage source of the top level?
    pub fn isSource(net: *const Net, name: []const u8) bool {
        const st = net.devices.get(name) orelse return false;
        return st.kind == .vsource;
    }

    /// A node of the top level, or one inside a call, which is not looked up.
    pub fn hasNode(net: *const Net, name: []const u8) bool {
        if (net.nodes.contains(name)) return true;
        const inside = std.mem.indexOfScalar(u8, name, '.') orelse return false;
        return net.devices.contains(name[0..inside]);
    }

    /// Does a value of `st`, or of what it holds, come from a random function?
    // Recursion: bounded by the nesting of blocks, ir.max_depth
    fn drawn(st: *const Stmt) bool {
        for (st.values()) |v| switch (v) {
            .expr => |e| if (isRandom(e)) return true,
            .params => |ps| for (ps) |p| if (p.val == .expr and isRandom(p.val.expr)) return true,
            else => {},
        };
        for (st.body) |*s| if (drawn(s)) return true;
        return false;
    }

    fn isRandom(text: []const u8) bool {
        for ([_][]const u8{ "agauss(", "gauss(", "aunif(", "unif(", "limit(" }) |f|
            if (std.mem.indexOf(u8, text, f) != null) return true;
        return false;
    }

    fn nodesOf(net: *Net, a: Allocator, st: *const Stmt) Allocator.Error!void {
        if (schema.info(st.kind).class != .device) return;
        for (schema.info(st.kind).slots, 0..) |sl, i| {
            if (sl.ty != .node) continue;
            const v = st.at(i);
            for (if (v == .list) v.list else &[_]ir.Value{v}) |n|
                if (n == .atom) try net.nodes.put(a, n.atom, {});
        }
    }
};
