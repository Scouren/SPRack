//! `Grammar`: the tables `compile` makes of a `.spgrammar` file, and the
//! questions the reader and writer ask of them.

const std = @import("std");
const assert = std.debug.assert;
const schema = @import("schema");
const Kind = schema.Kind;
const index = @import("index.zig");
const types = @import("types.zig");
const ReadIndex = index.ReadIndex;
const anyWrites = index.anyWrites;
const Absent = types.Absent;
const Block = types.Block;
const Caveat = types.Caveat;
const Check = types.Check;
const Computes = types.Computes;
const Convert = types.Convert;
const Differs = types.Differs;
const Edge = types.Edge;
const EnumMap = types.EnumMap;
const Fill = types.Fill;
const Implied = types.Implied;
const Inert = types.Inert;
const LexCfg = types.LexCfg;
const Meaning = types.Meaning;
const Merge = types.Merge;
const ModelEntry = types.ModelEntry;
const ModelParamTable = types.ModelParamTable;
const Move = types.Move;
const Needs = types.Needs;
const Once = types.Once;
const Modules = types.Modules;
const Names = types.Names;
const Respell = types.Respell;
const NoFamily = types.NoFamily;
const NoParam = types.NoParam;
const Omitted = types.Omitted;
const Own = types.Own;
const ParamTable = types.ParamTable;
const Plugin = types.Plugin;
const RawBlock = types.RawBlock;
const Require = types.Require;
const Reserved = types.Reserved;
const Rewrite = types.Rewrite;
const Rule = types.Rule;
const SignalForm = types.SignalForm;
const Spellings = types.Spellings;
const Spread = types.Spread;
const Each = types.Each;
const Switch = types.Switch;
const Threshold = types.Threshold;
const Smooth = types.Smooth;
const Hdl = types.Hdl;
const Rest = types.Rest;
const StepCount = types.StepCount;
const WaveDc = types.WaveDc;
const Run = types.Run;
const Takes = types.Takes;
const Tolerance = types.Tolerance;
const Lookup = types.Lookup;
const Initial = types.Initial;
const Derived = types.Derived;
const UniqueAnalysis = types.UniqueAnalysis;
const Wrap = types.Wrap;
const no_slot = types.no_slot;

pub const Grammar = struct {
    name: []const u8,
    /// `format cdl` in a simulator's file: a netlist other tools take, not a
    /// simulator's dialect. It is written (and read) by name, and is none of
    /// the dialects a list or a message names.
    format: bool = false,
    lex: LexCfg,
    preamble: []const []const u8,
    /// `preamble unless global`: the preamble is left out when the netlist
    /// has a statement of this kind, which says the same (`global 0 vdd`).
    preamble_unless: ?Kind = null,
    /// Like the preamble, but written at the top of every file, included
    /// files too (`simulator lang=spectre`).
    header: []const []const u8 = &.{},
    /// `header folded`: the header instead, when the source folds case
    /// (`simulator lang=spectre insensitive=yes`). Read as the header too.
    header_folded: []const []const u8 = &.{},
    needs: []const Needs,
    onces: []const Once = &.{},
    wraps: []const Wrap,
    raws: []const RawBlock,
    owns: []const Own = &.{},
    no_families: []const NoFamily = &.{},
    blocks: []const Block,
    rules: []const Rule,
    models: []const ModelEntry,
    caveats: []const Caveat,
    implied: []const Implied = &.{},
    /// What the coefficients of a polynomial are here, if not SPICE's, the
    /// constant first. `poly products`: they take a product's inputs in every
    /// order, `x1*x2` and `x2*x1` apart. `poly slope`: one alone, of one
    /// input, is the slope.
    poly: enum { spice, products, slope } = .spice,
    /// `initial`: when a device's own initial value acts; null: not known.
    initial: ?Initial = null,
    /// `initial ic ...`: when a node's (`.ic`) does.
    initial_node: ?Initial = null,
    /// `lookup`: where a parameter is looked for; none: not known.
    lookups: []const Lookup = &.{},
    /// `multiplier declared [kind ...] : why`: an `m` on an instance of a
    /// subcircuit multiplies no device of these kinds by itself (none
    /// named: of any), but as a parameter the subcircuit hands on.
    multiplier_declared: []const u8 = "",
    multiplier_kinds: []const Kind = &.{},
    /// `multiplier replaces : why`: it takes the place of a device's own.
    multiplier_replaces: []const u8 = "",
    /// `states default : why`: an instance says a parameter it leaves out,
    /// where another's default names it and the netlist has one of the name.
    states_default: []const u8 = "",
    /// `derived`: how a parameter an instance may not set is given all the same.
    derived: ?Derived = null,
    /// `tolerances`: what the simulator holds errors to by itself. A netlist
    /// written for one that would hold one looser states it.
    tolerances: []const Tolerance = &.{},
    /// `takes`: the numbers it takes for a slot, where it refuses others.
    takes: []const Takes = &.{},
    /// `verilog-a`, `verilog`: null only in a grammar `complete` refuses.
    verilog_a: ?Hdl = null,
    verilog: ?Hdl = null,
    rests: []const Rest = &.{},
    step_counts: []const StepCount = &.{},
    /// `wavedc`; null: not known.
    wave_dc: ?WaveDc = null,
    /// `digitname letter : why`: a device whose name starts with a digit
    /// gets its letter before it.
    digit_letter: []const u8 = "",
    /// `run`: null for a dialect no simulator here runs.
    run: ?Run = null,
    /// `modulecard : why`: an instance names a model card, never a Verilog-A
    /// module itself, so one that does is given a card.
    module_card: []const u8 = "",
    /// `nobins : why`: no bin of a binned model is picked by an instance's
    /// size; the instance is written in a conditional block for each.
    no_bins: []const u8 = "",
    /// `bins finger`: a bin is picked by the width of one finger, W/NF, not
    /// the whole width; `named`: an instance may name a bin itself.
    by_finger: bool = false,
    bins_named: bool = false,
    bins_text: []const u8 = "",
    enums: []const EnumMap = &.{},
    moves: []const Move = &.{},
    merges: []const Merge = &.{},
    signals: []const SignalForm = &.{},
    functions: []const Spellings = &.{},
    variables: []const Spellings = &.{},
    /// What the commands, the variables, the functions and the constants of
    /// the control language are (`types.Command`, `Setting`, `VectorFunction`).
    commands: []const Spellings = &.{},
    settings: []const Spellings = &.{},
    vectors: []const Spellings = &.{},
    constants: []const Spellings = &.{},
    /// A script of another dialect is followed and written as this one's
    /// own lines (`script cards`).
    script_cards: bool = false,
    operators: []const Spellings = &.{},
    absent: []const Absent = &.{},
    converts: []const Convert = &.{},
    checks: []const Check = &.{},
    differs: []const Differs = &.{},
    means: []const Meaning = &.{},
    says: []const Meaning = &.{},
    /// `precedence`: how the operators bind here. Null: as in canonical text.
    bindings: ?schema.Bindings = null,
    thresholds: []const Threshold = &.{},
    smooths: []const Smooth = &.{},
    params: []const ParamTable = &.{},
    modelparams: []const ModelParamTable = &.{},
    fills: []const Fill = &.{},
    omitted: []const Omitted = &.{},
    /// `unique param : why`: a parameter defined twice in one scope is
    /// refused here. Empty: allowed.
    unique_param: []const u8 = "",
    /// `variation inline`: a parameter's variation is an entry of its own
    /// after it on the line that defines it (`p=1 dev/gauss=0.1`).
    variation_inline: bool = false,
    /// `unique master : why`: models and subcircuits share one name space
    /// here, so an instance of a name both define is ambiguous.
    unique_master: []const u8 = "",
    /// `libsections opened : why`: the simulator opens the includes of
    /// every section of a library file, not only those of the section a
    /// netlist asks for. Empty: only those.
    libsections_opened: []const u8 = "",
    /// `unique analysis kind... [beside kind] : why`: the statements that
    /// count as an analysis where the simulator refuses a netlist with more
    /// than one. Null: any number is taken.
    unique_analysis: ?UniqueAnalysis = null,
    /// `hoist param from dialect...`: an instance sets only what a
    /// subcircuit's header declares here, so a parameter statement inside a
    /// subcircuit read from one of these dialects, measured to take it per
    /// instance, is written on the header.
    hoist_param: []const []const u8 = &.{},
    /// `spread kind ["word"]`: a block kind this dialect says by adding the
    /// kind's rule to the end of each statement in its body (HSPICE
    /// `monte=`). With a word, only the rules that start with it are such
    /// endings, and the others are the kind's own lines (`.temp`).
    spreads: []const Spread = &.{},
    /// `each kind -> kind.slot analysis... : why`: a kind said once for
    /// each analysis the netlist runs, as another kind.
    eaches: []const Each = &.{},
    /// `rerun kind`: this dialect runs its analyses where they stand, so
    /// they are written again after each statement of the kind (Spectre's
    /// `altergroup`).
    reruns: []const Kind = &.{},
    aparts: []const types.Apart = &.{},
    reserved: []const Reserved = &.{},
    requires: []const Require = &.{},
    switches: []const Switch = &.{},
    noparams: []const NoParam = &.{},
    computes: []const Computes = &.{},
    edges: []const Edge = &.{},
    unscaled: []const types.Unscaled = &.{},
    inerts: []const Inert = &.{},
    rewrites: []const Rewrite = &.{},
    plugin: ?Plugin = null,
    /// `modules`: the netlist is written as modules, not statement by statement.
    modules: ?Modules = null,
    /// `names`: what a name may hold, and how another is escaped.
    names: ?Names = null,
    /// `respell`: the characters a node of a kind may not hold.
    respells: []const Respell = &.{},
    read_index: ReadIndex = .{},

    /// What the simulator holds the error of option `slot` to by itself.
    pub fn toleranceOf(g: *const Grammar, slot: u8) ?*const Tolerance {
        for (g.tolerances) |*t| if (t.slot == slot) return t;
        return null;
    }

    /// How the operators bind in this dialect's expressions.
    pub fn binds(g: *const Grammar) *const schema.Bindings {
        return if (g.bindings) |*b| b else &schema.canonical;
    }

    /// The rules that may read a line whose first token is a word of this
    /// text (`null`: the first token is not a word), as indices into `rules`.
    pub fn readCandidates(g: *const Grammar, first_word: ?[]const u8) []const u16 {
        const word = first_word orelse return g.read_index.all;
        if (word.len == 0) return g.read_index.all;
        return g.read_index.by_byte[word[0]];
    }

    /// Why `key` of a `kind` statement changes no result in this dialect
    /// (an `inert` line), case ignored; null where no line says so.
    /// Why a statement of `kind` changes nothing in this dialect (`inert
    /// kind : text`, with no parameter): it is left out, with a note.
    pub fn statementInert(g: *const Grammar, kind: Kind) ?[]const u8 {
        for (g.inerts) |in| {
            if (in.kind == kind and in.key.len == 0) return in.text;
        }
        return null;
    }

    /// Why the parameter (or command) `key` of a `kind` statement changes
    /// nothing here; a line that leaves the whole statement out is not
    /// one, whatever `key` is (a command with no word, a key "").
    pub fn inertReason(g: *const Grammar, kind: Kind, key: []const u8) ?[]const u8 {
        for (g.inerts) |in| {
            if (in.kind != kind or in.key.len == 0) continue;
            // `inert kind * : why`: whatever parameter of it no rule writes.
            if (std.mem.eql(u8, in.key, "*") or std.ascii.eqlIgnoreCase(in.key, key))
                return in.text;
        }
        return null;
    }

    /// Why the command `cmd args` of a control language has nothing to say
    /// outside it: the line that names the command, or (`"set color*"`) it
    /// and its first word, a `*` at the end of either standing for any rest.
    pub fn inertCommand(g: *const Grammar, cmd: []const u8, args: []const u8) ?[]const u8 {
        const first = args[0 .. std.mem.indexOfAny(u8, args, " \t=") orelse args.len];
        for (g.inerts) |in| {
            if (in.kind != .simctl or in.key.len == 0) continue;
            const two = std.mem.indexOfScalar(u8, in.key, ' ') orelse in.key.len;
            if (!isWord(in.key[0..two], cmd)) continue;
            if (two == in.key.len or isWord(in.key[two + 1 ..], first)) return in.text;
        }
        return null;
    }

    /// The word of `list` (`commands`, `settings`) that `word` is, a `*` at
    /// the end of a spelling standing for any rest.
    pub fn roleOf(comptime Role: type, list: []const Spellings, word: []const u8) ?Role {
        for (list) |e| for (e.spellings) |s|
            if (isWord(s, word)) return std.meta.stringToEnum(Role, e.canon);
        return null;
    }

    /// The same for `key` of another dialect's statement, which no slot
    /// holds: only a line that says `into` speaks of that.
    pub fn inertInto(g: *const Grammar, kind: Kind, key: []const u8) ?[]const u8 {
        for (g.inerts) |in| {
            if (in.into and in.kind == kind and std.ascii.eqlIgnoreCase(in.key, key))
                return in.text;
        }
        return null;
    }

    /// The rules of `kind`, read or write, as indices into `rules` in file order.
    pub fn rulesOf(g: *const Grammar, kind: Kind) []const u16 {
        return g.read_index.by_kind[@backingInt(kind)];
    }

    /// Does a rule this dialect writes `kind` by say `slot`?
    pub fn writesSlot(g: *const Grammar, kind: Kind, slot: u8) bool {
        return anyWrites(g.rules, kind, slot);
    }

    /// Does this dialect give the slot a meaning of its own when it is
    /// missing (an `invalid` line)? Then a missing value is not SPICE's
    /// default, and no `default` line fills it.
    pub fn checksSlot(g: *const Grammar, kind: Kind, slot: u8) bool {
        for (g.checks) |ck| if (ck.kind == kind and ck.slot == slot) return true;
        return false;
    }

    /// The region a statement of this kind is written as (`raw ... as kind`).
    pub fn rawOf(g: *const Grammar, kind: Kind) ?*const RawBlock {
        for (g.raws) |*r| if (r.kind != null and r.kind.? == kind) return r;
        return null;
    }

    /// Why a line of this dialect no kind holds has no form elsewhere
    /// (`own`), by its first word.
    pub fn ownReason(g: *const Grammar, line: []const u8) ?[]const u8 {
        const t = std.mem.trimStart(u8, line, " \t");
        const first = t[0 .. std.mem.indexOfAny(u8, t, " \t\n(=") orelse t.len];
        for (g.owns) |o| {
            if (o.model) continue;
            // `"S*"`: every word that starts so, but not the bare prefix.
            const wild = o.word.len > 1 and o.word[o.word.len - 1] == '*';
            const word = if (wild) o.word[0 .. o.word.len - 1] else o.word;
            const hit = if (wild)
                first.len > word.len and g.sameWord(first[0..word.len], word)
            else
                g.sameWord(first, word);
            if (hit) return o.reason;
        }
        return null;
    }

    /// Are two words the same, by this dialect's case rule?
    fn sameWord(g: *const Grammar, a: []const u8, b: []const u8) bool {
        if (g.lex.case_sensitive) return std.mem.eql(u8, a, b);
        return std.ascii.eqlIgnoreCase(a, b);
    }

    pub fn noFamilyReason(g: *const Grammar, family: []const u8) ?[]const u8 {
        for (g.no_families) |n| if (std.mem.eql(u8, n.family, family)) return n.reason;
        return null;
    }

    /// Why a model type of this dialect (`own model`) has no form elsewhere.
    pub fn ownModelReason(g: *const Grammar, ty: []const u8) ?[]const u8 {
        for (g.owns) |o| if (o.model and std.ascii.eqlIgnoreCase(o.word, ty)) return o.reason;
        return null;
    }

    pub fn paramsOf(g: *const Grammar, kind: Kind) ?[]const Spellings {
        for (g.params) |t| if (t.kind == kind) return t.names;
        return null;
    }

    pub fn modelParamsOf(g: *const Grammar, family: []const u8) ?[]const Spellings {
        for (g.modelparams) |t| if (std.mem.eql(u8, t.family, family)) return t.names;
        return null;
    }

    /// Does the family's `modelparams` table list every parameter its card
    /// takes here (`only`)?
    pub fn modelParamsOnly(g: *const Grammar, family: []const u8) bool {
        for (g.modelparams) |t| if (std.mem.eql(u8, t.family, family)) return t.only;
        return false;
    }

    /// The `edge` line for `family` that names `key`.
    pub fn edgeOf(g: *const Grammar, family: []const u8, key: []const u8) ?*const types.Edge {
        for (g.edges) |*e|
            if (!e.device and std.mem.eql(u8, e.family, family) and
                std.ascii.eqlIgnoreCase(e.key, key)) return e;
        return null;
    }

    /// The `edge` line for the instance parameter `key` of a device of
    /// `family`, whose card gives `version` (null: the newest).
    pub fn deviceEdge(
        g: *const Grammar,
        family: []const u8,
        version: ?f64,
        key: []const u8,
    ) ?*const types.Edge {
        for (g.edges) |*e| {
            if (!e.device or !std.mem.eql(u8, e.family, family)) continue;
            if (e.below) |n| if (version == null or version.? >= n) continue;
            if (std.ascii.eqlIgnoreCase(e.key, key)) return e;
        }
        return null;
    }

    /// How many times `options.scale` is missing from the instance parameter
    /// `key` of a device of `family` here: 0 where it multiplies it (or it is
    /// no size), 2 for an area. `version`: the model card's, null for none.
    pub fn unscaledPower(
        g: *const Grammar,
        family: []const u8,
        version: ?f64,
        key: []const u8,
    ) u2 {
        for (g.unscaled) |u| {
            if (!std.mem.eql(u8, u.family, family)) continue;
            if (version) |v| if (v < u.from) continue;
            for (u.keys) |k| if (std.ascii.eqlIgnoreCase(k.name, key)) return k.power;
        }
        return 0;
    }

    /// The formula of the `computes` line for `family` that names `key`.
    pub fn computesText(g: *const Grammar, family: []const u8, key: []const u8) ?[]const u8 {
        for (g.computes) |c| {
            if (!std.mem.eql(u8, c.family, family)) continue;
            for (c.keys) |k| if (std.ascii.eqlIgnoreCase(k, key)) return c.text;
        }
        return null;
    }

    pub fn isSpread(g: *const Grammar, kind: Kind) bool {
        for (g.spreads) |s| if (s.kind == kind) return true;
        return false;
    }

    /// The word that starts the kind's `spread` endings, if it has one.
    pub fn spreadWord(g: *const Grammar, kind: Kind) ?[]const u8 {
        for (g.spreads) |s| if (s.kind == kind and s.word.len > 0) return s.word;
        return null;
    }

    /// Is the rule one of its kind's `spread` endings (`sweep ...`)?
    pub fn isEnding(g: *const Grammar, rule: *const Rule) bool {
        _ = g;
        return rule.ending;
    }

    pub fn isRerun(g: *const Grammar, kind: Kind) bool {
        return std.mem.indexOfScalar(Kind, g.reruns, kind) != null;
    }

    /// Does the dialect have a model of `family` that is not given to it?
    pub fn ownModel(g: *const Grammar, family: []const u8) bool {
        for (g.models) |*m| if (std.mem.eql(u8, m.family, family) and !m.provided) return true;
        return false;
    }

    pub fn enumOf(g: *const Grammar, kind: Kind, slot: u8) ?*const EnumMap {
        for (g.enums) |*e| if (e.kind == kind and e.slot == slot) return e;
        return null;
    }

    pub fn impliedOf(g: *const Grammar, kind: Kind, slot: u8) ?[]const u8 {
        for (g.implied) |e| if (e.kind == kind and e.slot == slot) return e.text;
        return null;
    }

    pub fn absentReason(g: *const Grammar, kind: Kind) ?[]const u8 {
        return g.slotAbsentReason(kind, no_slot);
    }

    /// Why the simulator cannot say this slot of a kind it has.
    pub fn slotAbsentReason(g: *const Grammar, kind: Kind, slot: u8) ?[]const u8 {
        for (g.absent) |e| if (e.kind == kind and e.slot == slot) return e.reason;
        return null;
    }

    /// Is the rule one for a line where the writer or reader is (inside a
    /// block of kind `in`, or at none)? Inside a block with rules of its
    /// own, only those.
    pub fn ruleHere(g: *const Grammar, r: *const Rule, in: ?Kind) bool {
        if (r.within) |k| return in != null and in.? == k;
        if (in) |k| return g.read_index.own_rules & ReadIndex.kindBit(k) == 0;
        return true;
    }

    pub fn canWrite(g: *const Grammar, kind: Kind) bool {
        return g.read_index.writes & ReadIndex.kindBit(kind) != 0;
    }

    pub fn canWriteRule(g: *const Grammar, kind: Kind) bool {
        return g.read_index.write_rules & ReadIndex.kindBit(kind) != 0;
    }

    pub fn blockOf(g: *const Grammar, kind: Kind) ?*const Block {
        if (g.read_index.blocks & ReadIndex.kindBit(kind) == 0) return null;
        for (g.blocks) |*b| if (b.kind == kind) return b;
        unreachable; // the index says a block of the kind is there
    }

    pub fn canRead(g: *const Grammar, kind: Kind) bool {
        return g.read_index.reads & ReadIndex.kindBit(kind) != 0;
    }

    pub fn hasModel(g: *const Grammar, family: []const u8, polarity: []const u8) bool {
        for (g.models) |m| {
            if (std.mem.eql(u8, m.family, family) and std.mem.eql(u8, m.polarity, polarity))
                return true;
        }
        return false;
    }

    /// The statement this dialect carries a kind's values on, when it has
    /// no statement of its own for them (`move ic.values -> tran.ic`).
    pub fn movedTo(g: *const Grammar, kind: Kind) ?*const Move {
        for (g.moves) |*m| if (m.from == kind) return m;
        return null;
    }

    pub fn wrapOf(g: *const Grammar, kind: Kind) ?*const Wrap {
        for (g.wraps) |*w| for (w.kinds) |k| if (k == kind) return w;
        return null;
    }
};

// ---- private ----

/// Is `word` the one a key names, case ignored, or does it start as one
/// that ends in `*`?
fn isWord(key: []const u8, word: []const u8) bool {
    assert(key.len > 0);
    if (key[key.len - 1] != '*') return std.ascii.eqlIgnoreCase(key, word);
    return std.ascii.startsWithIgnoreCase(word, key[0 .. key.len - 1]);
}
