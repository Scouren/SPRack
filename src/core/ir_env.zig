//! What the other files of a project declare (`Env`), gathered from their
//! statements.

const std = @import("std");
const schema = @import("schema");
const ir = @import("ir.zig");
const Allocator = std.mem.Allocator;
const CaselessSet = ir.CaselessSet;
const Kind = ir.Kind;
const Stmt = ir.Stmt;
const binBase = ir.binBase;
const cloneStmt = ir.cloneStmt;

/// What the other files of a project declare. A PDK spreads its models,
/// subcircuits and functions over many files; a file is read correctly only
/// when the reader knows the names the others define.
pub const Env = struct {
    /// Names of models and subcircuits, as written and lower-cased.
    declared: std.StringHashMapUnmanaged(void) = .empty,
    /// Model name to the device kind its family belongs to.
    models: std.StringHashMapUnmanaged(Kind) = .empty,
    /// Parameter names that start with a name the target keeps for itself
    /// (`writer.collectReserved`): those to rename, and the names taken.
    params: CaselessSet = .empty,
    /// Model name to its family, for a writer's forms that depend on it.
    family_of: std.StringHashMapUnmanaged([]const u8) = .empty,
    /// Model name to the version its card gives.
    versions: std.StringHashMapUnmanaged(f64) = .empty,
    /// Names of subcircuits.
    subckts: CaselessSet = .empty,
    /// The parameters of the subcircuits, and of the top levels.
    scopes: ir.Scopes = .{},
    /// The functions the netlists define.
    funcs: Funcs = .empty,
    /// Statement kinds used anywhere in the project. The top netlist writes
    /// the boilerplate (`needs`) for all of them.
    used: [schema.kind_count]bool = @splat(false),
    /// Model families used anywhere in the project, by `schema.families` index.
    families: [schema.families.len]bool = @splat(false),
    /// The subcircuits that hold a conditional block, whole: where one is
    /// written once for each branch (`cond.split`), an instance in another
    /// file is written with the one its parameters select.
    // ponytail: the whole statement; only its parameters and blocks if a
    // PDK's are too many to hold.
    conditional: std.ArrayList(Stmt) = .empty,
    /// Files given to the translation by name (`--provide`): a Verilog-A
    /// module's Xyce plugin (`r3_cmc=r3_cmc.so`, loaded on Xyce's command
    /// line), or the compiled module of a family a dialect has no model of
    /// built in (`bsimcmg=bsimcmg.osdi`, a `provided` line of its models).
    provided: []const [2][]const u8 = &.{},
    /// Model name to the Verilog-A module its card names (a type no table
    /// lists), from every file of the project.
    modules: std.StringHashMapUnmanaged([]const u8) = .empty,

    /// The bins of each binned model, and the factor of lengths and widths
    /// (`.option scale`) where a file sets it.
    bins: ir.Bins = .empty,
    scale: f64 = 1,
    /// A file's `.option wnflag`: a bin is picked by the width of one finger.
    by_finger: ?bool = null,
    /// Subcircuit name to `fingeredModel`.
    fingered: std.StringHashMapUnmanaged([]const u8) = .empty,
    /// The parameters the top levels of the files set to a number, and in how
    /// many files; `same`: to one number in all of them.
    constants: std.HashMapUnmanaged(
        []const u8,
        Constant,
        ir.Caseless,
        std.hash_map.default_max_load_percentage,
    ) = .empty,
    files: u32 = 0,

    /// Everything is copied into `arena`, so `stmts` may be freed afterwards.
    pub fn absorb(env: *Env, arena: Allocator, stmts: []const Stmt) Allocator.Error!void {
        markFamilies(stmts, &env.families);
        try env.scopes.add(.{ .perm = arena, .src = "" }, stmts);
        try ir.collectBins(arena, stmts, &env.bins);
        env.scale = optionOf(stmts, "scale") orelse env.scale;
        if (optionOf(stmts, "wnflag")) |f| env.by_finger = f != 0;
        env.files += 1;
        try env.absorbConstants(arena, stmts);
        try env.absorbNames(arena, stmts);
    }

    // Recursion: bounded by the nesting of blocks, ir.max_depth
    fn absorbConstants(env: *Env, arena: Allocator, stmts: []const Stmt) Allocator.Error!void {
        for (stmts) |*s| {
            if (s.kind == .subckt) continue;
            try env.absorbConstants(arena, s.body);
            if (s.kind != .param or s.get("params") != .params) continue;
            for (s.get("params").params) |p| {
                const gop = try env.constants.getOrPut(arena, p.key);
                const text = if (p.val == .num) try p.val.num.text(arena) else "";
                if (!gop.found_existing) {
                    gop.key_ptr.* = try arena.dupe(u8, p.key);
                    // A number's text may be the statement's own, which goes away.
                    gop.value_ptr.* = .{ .text = try arena.dupe(u8, text), .file = env.files };
                    continue;
                }
                const c = gop.value_ptr;
                if (!std.mem.eql(u8, c.text, text)) c.text = "";
                if (c.file != env.files) c.repeated = true;
                c.file = env.files;
            }
        }
    }

    /// The number the parameter `name` is in every file, where several define
    /// it and no subcircuit has one of the name.
    pub fn repeated(env: *const Env, name: []const u8) ?[]const u8 {
        const c = env.constants.get(name) orelse return null;
        if (!c.repeated or c.text.len == 0) return null;
        var it = env.scopes.subs.valueIterator();
        while (it.next()) |sub| if (sub.*.own.contains(name)) return null;
        return c.text;
    }

    /// What each statement declares by its name, those in blocks too.
    // Recursion: bounded by the nesting of blocks, ir.max_depth
    fn absorbNames(env: *Env, arena: Allocator, stmts: []const Stmt) Allocator.Error!void {
        for (stmts) |*s| {
            env.used[@backingInt(s.kind)] = true;
            const name = s.get("name");
            if (s.kind == .subckt and holdsCond(s))
                try env.conditional.append(arena, try cloneStmt(.{ .perm = arena, .src = "" }, s));
            if (name == .atom and (s.kind == .model or s.kind == .subckt)) {
                const own = try arena.dupe(u8, name.atom);
                try env.declared.put(arena, own, {});
                try env.declared.put(arena, try std.ascii.allocLowerString(arena, own), {});
                if (s.kind == .subckt) try env.subckts.put(arena, own, {});
                if (fingeredModel(s)) |m| try env.fingered.put(arena, own, try arena.dupe(u8, m));
                if (s.kind == .model) try env.absorbModel(arena, s, own);
                std.debug.assert(env.declared.contains(own));
            }
            if (name == .atom and s.kind == .func) try putFunc(arena, s, &env.funcs);
            try env.absorbNames(arena, s.body);
        }
    }

    /// What a model card `own` declares beyond its name: its family, its
    /// module, its kind, and the base name of a binned card.
    fn absorbModel(
        env: *Env,
        arena: Allocator,
        s: *const Stmt,
        own: []const u8,
    ) Allocator.Error!void {
        const fam = s.get("family");
        const kind: ?Kind = if (fam == .atom)
            schema.familyKind(fam.atom)
        else if (s.get("type") == .atom) .device else null;
        const base = binBase(own);
        if (fam == .atom) {
            const family = try arena.dupe(u8, fam.atom);
            for ([_]?[]const u8{ own, base }) |n|
                if (n) |name| try env.family_of.put(arena, name, family);
        }
        if (ir.versionOf(s)) |v| for ([_]?[]const u8{ own, base }) |n|
            if (n) |name| try env.versions.put(arena, name, v);
        if (fam != .atom and s.get("type") == .atom)
            try env.modules.put(arena, own, try arena.dupe(u8, s.get("type").atom));
        const k = kind orelse return;
        try env.models.put(arena, own, k);
        const b = base orelse return;
        try env.models.put(arena, b, k);
        try env.declared.put(arena, b, {});
        try env.declared.put(arena, try std.ascii.allocLowerString(arena, b), {});
    }
};

/// A parameter of the top level: its number, "" where it is not one alone,
/// the file that set it last, and whether several do.
pub const Constant = struct { text: []const u8, file: u32, repeated: bool = false };

/// A function a netlist defines, `f(args) = body`; without a body where only
/// its name is known.
pub const Func = struct { args: []const []const u8 = &.{}, body: []const u8 = "" };

/// Functions by their names in lower case.
pub const Funcs = std.StringHashMapUnmanaged(Func);

/// The function the statement `s` defines, copied into `arena`.
pub fn putFunc(arena: Allocator, s: *const Stmt, out: *Funcs) Allocator.Error!void {
    std.debug.assert(s.kind == .func);
    const name = try std.ascii.allocLowerString(arena, s.get("name").atom);
    const args = s.get("args");
    const list: []const ir.Value = switch (args) {
        .list => |l| l,
        .none => &.{},
        else => &.{args},
    };
    const names = try arena.alloc([]const u8, list.len);
    for (list, names) |v, *n| n.* = if (v == .atom) try arena.dupe(u8, v.atom) else "";
    const body: []const u8 = switch (s.get("expr")) {
        .expr, .atom => |x| try arena.dupe(u8, x),
        .num => |n| try n.text(arena),
        else => "",
    };
    try out.put(arena, name, .{ .args = names, .body = body });
}

/// Note the model families that model cards in `stmts` (and their bodies) use.
// Recursion: bounded by the nesting of blocks, ir.max_depth
pub fn markFamilies(stmts: []const Stmt, out: *[schema.families.len]bool) void {
    for (stmts) |*s| {
        markFamilies(s.body, out);
        if (s.kind != .model) continue;
        const fam = s.get("family");
        if (fam != .atom) continue;
        for (schema.families, 0..) |f, i| {
            if (std.mem.eql(u8, f.name, fam.atom)) out[i] = true;
        }
    }
}

/// The number the options of `stmts` give `slot`: `scale`, the factor of
/// lengths and widths, or `wnflag`.
// Recursion: bounded by the nesting of blocks, ir.max_depth
pub fn optionOf(stmts: []const Stmt, comptime slot: []const u8) ?f64 {
    var found: ?f64 = null;
    for (stmts) |*s| {
        if (s.kind == .options and s.get(slot) == .num) found = s.get(slot).num.toFloat();
        found = optionOf(s.body, slot) orelse found;
    }
    return found;
}

/// The model of the device in the body of the subcircuit `st` whose number
/// of fingers is the subcircuit's to say.
pub fn fingeredModel(st: *const Stmt) ?[]const u8 {
    if (st.kind != .subckt) return null;
    for (st.body) |*s| {
        if (schema.info(s.kind).class != .device or s.kind == .instance) continue;
        if (s.get("master") != .atom or s.get("params") != .params) continue;
        for (s.get("params").params) |p|
            if (std.ascii.eqlIgnoreCase(p.key, "nf") and p.val != .num) return s.get("master").atom;
    }
    return null;
}

/// A conditional block stands in the subcircuit's body.
pub fn holdsCond(subckt: *const Stmt) bool {
    for (subckt.body) |*s| if (s.kind == .cond_if) return true;
    return false;
}
