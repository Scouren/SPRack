//! The canonical vocabulary every dialect grammar maps onto.
//!
//! A `.spgrammar` file may only name kinds and slots listed here; anything
//! else is a compile error. This is what makes any-to-any translation work:
//! two grammars that both bind `tran.stop` are talking about the same thing.

const std = @import("std");

pub const SlotType = enum {
    /// Instance or definition name.
    name,
    /// Circuit node.
    node,
    /// Model, subcircuit or type name. Never numeric.
    ident,
    /// The name of an instance elsewhere in the netlist (`.dc V1 ...`).
    ref,
    /// Number or expression.
    value,
    /// One word out of a closed set (`dec`, `pulse`, `yes`).
    atom,
    /// File path. Case is preserved even in case-folding dialects.
    path,
    /// The untouched remainder of a line.
    text,
    /// Open-ended `key=value` list.
    params,
    /// Something a simulator can record: `v(out)`, `v(a,b)`, `i(v1)`.
    /// Stored in that canonical spelling; each grammar's `signals` section
    /// says how the dialect writes it.
    signal,
};

/// What a name names. Where case is ignored, `Vdd`, `VDD` and `vdd` are one
/// name among those of one space, and a name of another space is another
/// name: a source `Vdd` on a node `vdd` is two.
pub const Space = enum {
    node,
    /// A device or an instance of a subcircuit.
    instance,
    /// A model, a subcircuit, an analysis, a library section, a table.
    definition,
    /// A parameter, or what an expression names as one: a measurement, a
    /// column of a table.
    param,
};

pub const Slot = struct {
    name: []const u8,
    ty: SlotType,
    list: bool,
    /// The space its names are in; null if it holds none.
    space: ?Space,
};

/// `control` statements steer the simulator (options, what to save, initial
/// conditions). Like analyses, their open-ended `params` belong to the
/// dialect that wrote them and are never copied into another one.
pub const Class = enum { device, structure, analysis, control, other };

pub const Kind = enum(u8) {
    resistor,
    capacitor,
    inductor,
    mutual,
    vsource,
    isource,
    bsource,
    vcvs,
    vccs,
    cccs,
    ccvs,
    diode,
    bjt,
    mosfet,
    jfet,
    mesfet,
    vswitch,
    cswitch,
    tline,
    device,
    xspice,
    instance,
    subckt,
    libsection,
    cond_if,
    cond_elif,
    cond_else,
    model,
    param,
    func,
    global,
    include,
    lib,
    hdl,
    options,
    save,
    print,
    ic,
    nodeset,
    measure,
    op,
    dc,
    ac,
    tran,
    noise,
    tf,
    pz,
    sens,
    disto,
    four,
    hb,
    sp,
    pss,
    stb,
    @"opaque",
    comment,
    // b3: analyses
    pac,
    pnoise,
    pxf,
    psp,
    xf,
    dcmatch,
    trannoise,
    phasenoise,
    envelope,
    qpss,
    // b4: devices, sources, outputs
    lossyline,
    ctlsrc,
    relay,
    simctl,
    // b1: sweeps
    step,
    data,
    // b2: statistics and structure
    statistics,
    statgroup,
    vary,
    correlate,
    montecarlo,
    library,
    // c2: alter
    alter,
    // A named bit pattern a pattern source refers to (HSPICE .PAT).
    pattern,
    // The spectrum of a signal of the transient run (HSPICE and Xyce .FFT).
    fft,
    // An optimization of the analyses in its body (HSPICE `sweep optimize=`).
    optimize,
    // A script of a simulator's own control language run after the netlist
    // is read (ngspice .control ... .endc): analyses, outputs and `simctl`
    // commands, in order.
    script,
    // A netlist parameter handed to the control language (ngspice .csparam).
    csparam,
    // A statement only one dialect has and no kind holds (an `own` line of
    // its grammar), as words: written back in that dialect, unsupported in
    // any other with the grammar's reason.
    native,
    // A file embedded in the netlist by name (VACASK `embed`).
    embed,
    // A line for a tool that reads the netlist (cktImg's `*@ order m1 m2`):
    // its text, written whole on a line of its own in every dialect.
    annotation,
    // An instance of a digital Verilog module, co-simulated or written as
    // structural Verilog.
    verilog,
    // The ports of the top level, where it is a module of its own.
    ports,
};

pub const KindInfo = struct { kind: Kind, class: Class, slots: []const Slot };

pub const kind_count = defs.len;

pub const max_slots = 48;

pub const table: [kind_count]KindInfo = blk: {
    @setEvalBranchQuota(100_000);
    var out: [kind_count]KindInfo = undefined;
    for (defs, 0..) |d, i| {
        if (@backingInt(d[0]) != i) @compileError("schema.defs must follow the order of Kind");
        var slots: []const Slot = &.{};
        var it = std.mem.tokenizeScalar(u8, d[2], ' ');
        while (it.next()) |word| {
            var w = word;
            const list = w[w.len - 1] == '*';
            if (list) w = w[0 .. w.len - 1];
            var ty: SlotType = .name;
            var nm = w;
            if (std.mem.indexOfScalar(u8, w, ':')) |c| {
                nm = w[0..c];
                ty = std.meta.stringToEnum(
                    SlotType,
                    w[c + 1 ..],
                ) orelse @compileError("schema: bad slot type in " ++ word);
            }
            slots = slots ++ &[_]Slot{.{
                .name = nm,
                .ty = ty,
                .list = list,
                .space = spaceOf(d[0], d[1], nm, ty),
            }};
        }
        if (slots.len > max_slots) @compileError("schema: too many slots");
        out[i] = .{ .kind = d[0], .class = d[1], .slots = slots };
    }
    break :blk out;
};

/// Model families the canonical IR knows, and the device kind each one is.
/// A grammar's `models` section may only name these.
pub const Family = struct { name: []const u8, kind: Kind };

pub const families = [_]Family{
    .{ .name = "resistor", .kind = .resistor },
    .{ .name = "capacitor", .kind = .capacitor },
    .{ .name = "inductor", .kind = .inductor },
    .{ .name = "vsource", .kind = .vsource },
    .{ .name = "isource", .kind = .isource },
    .{ .name = "diode", .kind = .diode },
    .{ .name = "bjt", .kind = .bjt },
    .{ .name = "vbic", .kind = .bjt },
    .{ .name = "hicum2", .kind = .bjt },
    .{ .name = "jfet", .kind = .jfet },
    .{ .name = "mesfet", .kind = .mesfet },
    .{ .name = "hfet", .kind = .mesfet },
    .{ .name = "mos1", .kind = .mosfet },
    .{ .name = "mos2", .kind = .mosfet },
    .{ .name = "mos3", .kind = .mosfet },
    .{ .name = "bsim3", .kind = .mosfet },
    .{ .name = "bsim4", .kind = .mosfet },
    .{ .name = "bsimsoi", .kind = .mosfet },
    .{ .name = "bsimcmg", .kind = .mosfet },
    .{ .name = "bsimbulk", .kind = .mosfet },
    .{ .name = "psp103", .kind = .mosfet },
    .{ .name = "hisim2", .kind = .mosfet },
    .{ .name = "hisimhv", .kind = .mosfet },
    .{ .name = "vdmos", .kind = .mosfet },
    // SPICE3's level 6 (Sakurai-Newton) and level 9 (a modified level 3),
    // BSIM1 and BSIM2, and BSIM3SOI 2.x in its three forms (fully depleted,
    // dynamically depleted, partially depleted), as ngspice has them.
    .{ .name = "mos6", .kind = .mosfet },
    .{ .name = "mos9", .kind = .mosfet },
    .{ .name = "bsim1", .kind = .mosfet },
    .{ .name = "bsim2", .kind = .mosfet },
    .{ .name = "b3soifd", .kind = .mosfet },
    .{ .name = "b3soidd", .kind = .mosfet },
    .{ .name = "b3soipd", .kind = .mosfet },
    // The MESA MESFET (ngspice nmf levels 2 to 4).
    .{ .name = "mesa", .kind = .mesfet },
    .{ .name = "vswitch", .kind = .vswitch },
    .{ .name = "cswitch", .kind = .cswitch },
    // b4: devices, sources, outputs
    .{ .name = "ltra", .kind = .lossyline },
    .{ .name = "txl", .kind = .lossyline },
    .{ .name = "cpl", .kind = .lossyline },
    .{ .name = "rlgc", .kind = .lossyline },
    // The uniform distributed RC line (ngspice U).
    .{ .name = "urc", .kind = .lossyline },
};

/// Functions an expression may call, by canonical name. A grammar's
/// `functions` section gives the dialect's spelling of each one it has.
pub const functions = [_][]const u8{
    "abs",   "sgn",   "sign2", "min",  "max",  "sqrt",  "sqr",    "exp",   "ln",    "log10",
    "pow",   "pwr",   "floor", "ceil", "int",  "nint",  "fmod",   "hypot", "db",    "sin",
    "cos",   "tan",   "asin",  "acos", "atan", "atan2", "sinh",   "cosh",  "tanh",  "asinh",
    "acosh", "atanh", "limit", "if",   "stp",  "uramp", "agauss", "gauss", "aunif", "unif",
    "table", "pwl",   "v",     "i",    "ddt",
};

/// Variables the simulator provides.
pub const variables = [_][]const u8{ "temper", "time", "hertz" };

/// The operators of an expression. In canonical text each is spelled as in
/// C, a power `**`, an exclusive-or `^^` and a whole-number division `\`
/// (`tree.spelling`); `sign` is a minus or a plus before its operand.
///
/// What each means in canonical text, whatever a dialect means by its own
/// (a grammar's `means` line says where it differs):
/// - all but the ones below work on real numbers: `1/2` is 0.5;
/// - `pow` keeps the sign of its base: `(-2)**3` is -8;
/// - `mod` is the remainder of the quotient cut towards zero, C's `fmod`;
/// - `idiv` is the quotient cut towards zero;
/// - a comparison and a logical operator give 1 or 0, and take any number
///   but 0 for true;
/// - `band`, `xor` and `bor` work on the bits of whole numbers.
pub const Op = enum {
    pow,
    sign,
    not,
    mul,
    div,
    mod,
    idiv,
    add,
    sub,
    lt,
    gt,
    le,
    ge,
    eq,
    ne,
    band,
    xor,
    bor,
    @"and",
    @"or",
    ternary,
};

/// How an operator binds: the higher the level, the tighter. `right`: of
/// two on one level the right one first. `alone`: how two of them in a row
/// bind is not relied on: a parenthesis is always written.
pub const Binding = struct { level: u8, right: bool = false, alone: bool = false };

pub const Bindings = std.enums.EnumArray(Op, Binding);

/// How the operators bind in canonical text: as in C, the power tightest,
/// from the right, and before a sign (`-2**2` is -4, `2**3**2` is 512).
pub const canonical: Bindings = .init(.{
    .pow = .{ .level = 12, .right = true },
    .sign = .{ .level = 11 },
    .not = .{ .level = 11 },
    .mul = .{ .level = 10 },
    .div = .{ .level = 10 },
    .mod = .{ .level = 10 },
    .idiv = .{ .level = 10 },
    .add = .{ .level = 9 },
    .sub = .{ .level = 9 },
    .lt = .{ .level = 8 },
    .gt = .{ .level = 8 },
    .le = .{ .level = 8 },
    .ge = .{ .level = 8 },
    .eq = .{ .level = 7 },
    .ne = .{ .level = 7 },
    .band = .{ .level = 6 },
    .xor = .{ .level = 5 },
    .bor = .{ .level = 4 },
    .@"and" = .{ .level = 3 },
    .@"or" = .{ .level = 2 },
    .ternary = .{ .level = 1, .right = true },
});

/// Where a name in a subcircuit's expression is looked for: among its own
/// parameters, those of the subcircuits it is called from, the netlist's.
pub const Place = enum { own, caller, top };

/// The names a grammar's `operators` section and its `differs` lines may
/// use: the operators; `else`, the `:` of a choice, listed by a dialect
/// that wants blanks around it; and `negpow`, which has no spelling and
/// names, for `differs`, a minus right after another operator before a
/// power (`1+-2**2`).
pub const operators = std.meta.fieldNames(Op).* ++ [_][]const u8{ "negpow", "else" };

/// Signal forms a `signals` section may spell.
pub const signal_forms = [_][]const u8{
    "v",     "vdiff", "i",     "vdb", "vm", "vp", "vr",   "vi", "all",
    // b4: devices, sources, outputs. A branch current in dB, magnitude,
    // phase, real and imaginary part; a terminal current (`M1:d`, two
    // names); `expr` writes an expression recorded as a signal (`-i(vc)`).
    "idb",   "im",    "ip",    "ir",  "ii", "ix", "expr",
    // A device's own parameter, `p(m1,gm)`: the device, then the parameter.
    "p",
    // `hier = ":"`: how a device's path through subcircuits is joined in `p`
    // and `ix`; `hierl` also puts the device's letter first (`m.x1.m1`).
     "hier",
    "hierl",
    // `col(onoise_total)`: a column that is neither a node's nor a device's.
    // `level = "%"`: what a measured signal is held against, where that reads
    // the circuit itself: a signal there, and no expression.
    "col",   "level",
};

const Def = struct { Kind, Class, []const u8 };

const source_spec = "name pos:node neg:node dc:value acmag:value acphase:value wave:atom " ++
    "val0:value val1:value delay:value rise:value fall:value width:value period:value " ++
    "sinedc:value ampl:value freq:value damp:value sphase:value " ++
    "td1:value tau1:value td2:value tau2:value mdi:value fsig:value pwl:value* " ++
    // Small-signal distortion inputs and the RF port a source may stand for.
    "distof1:value distof1ph:value distof2:value distof2ph:value portnum:value z0:value " ++
    // b4: a pulse train's count, the arguments of the noise and random
    // sources (trnoise, trrandom), a pattern's bit strings (PAT), and the
    // modulation phase of AM (the carrier's is sphase).
    // Spectre: the periodic AC magnitude (pac) and the fundamental a source
    // belongs to (pss, hb).
    "count:value wargs:value* bits:atom* mphase:value pacmag:value fundname:atom params:params " ++
    // A balanced (mixed-mode) RF port: pos and neg are its two legs and
    // `portref` the reference they are measured against (HSPICE `P1 a b 0`).
    "portref:node " ++
    // A PWL's repeat: the time it starts again from (SPICE `r=`); LTspice
    // has only the repeat from the first point (`REPEAT FOREVER`).
    "repeat:value " ++
    // LTspice: a voltage source's series resistance and parallel
    // capacitance, and a current source that is a load (`load`).
    "rser:value cpar:value load:atom";

const sweep_spec = "sweep:atom points:value fstart:value fstop:value";

/// Where a dialect says initial guesses on the analysis itself (VACASK
/// `nodeset=`), the reader moves them back to a `nodeset` statement.
const ns = " nodeset:params";

/// One line per kind: `slot[:type][*]`. A bare slot named `name` has type `name`.
const defs = [_]Def{
    .{ .resistor, .device, "name pos:node neg:node r:value master:ident params:params" },
    .{ .capacitor, .device, "name pos:node neg:node c:value master:ident params:params" },
    .{ .inductor, .device, "name pos:node neg:node l:value master:ident params:params" },
    .{ .mutual, .device, "name l1:ref l2:ref k:value" },
    .{ .vsource, .device, source_spec },
    .{ .isource, .device, source_spec },
    // Behavioural source: exactly one of `v` and `i` is an expression.
    .{ .bsource, .device, "name pos:node neg:node v:value i:value params:params" },
    .{ .vcvs, .device, "name pos:node neg:node cpos:node cneg:node gain:value params:params" },
    .{ .vccs, .device, "name pos:node neg:node cpos:node cneg:node gm:value params:params" },
    .{ .cccs, .device, "name pos:node neg:node vsrc:ref gain:value params:params" },
    .{ .ccvs, .device, "name pos:node neg:node vsrc:ref gain:value params:params" },
    .{ .diode, .device, "name pos:node neg:node master:ident area:value params:params" },
    .{
        .bjt,
        .device,
        "name c:node b:node e:node s:node tj:node master:ident area:value params:params",
    },
    .{ .mosfet, .device, "name d:node g:node s:node b:node master:ident params:params" },
    .{ .jfet, .device, "name d:node g:node s:node master:ident area:value params:params" },
    .{ .mesfet, .device, "name d:node g:node s:node master:ident area:value params:params" },
    .{ .vswitch, .device, "name pos:node neg:node cpos:node cneg:node master:ident state:atom" },
    .{ .cswitch, .device, "name pos:node neg:node vsrc:ref master:ident state:atom" },
    .{
        .tline,
        .device,
        "name p1:node n1:node p2:node n2:node z0:value td:value f:value nl:value params:params",
    },
    // An instance of a compact model that is not one of the families below,
    // typically a Verilog-A module. Any number of terminals.
    // `module`: the Verilog-A module, where a dialect names it on the
    // instance (Xyce `Y<module>`); elsewhere the model card's type says it.
    .{ .device, .device, "name nodes:node* master:ident params:params module:ident" },
    // An ngspice XSPICE code-model instance (`A1 [ a b ] y model`). A vector
    // port's `[` and `]` are items of `nodes` of their own.
    .{ .xspice, .device, "name nodes:node* master:ident params:params" },
    .{ .instance, .device, "name nodes:node* master:ident params:params" },
    // `dirs`: for each port, where given, its direction: `in`, `out` or
    // `inout` (structural Verilog, CDL's `*.PININFO`).
    .{ .subckt, .structure, "name ports:node* params:params inline:atom dirs:atom*" },
    .{ .libsection, .structure, "name" },
    // A conditional block. `cond_elif` and `cond_else` are markers inside
    // the body of a `cond_if`; what follows each belongs to that branch.
    .{ .cond_if, .structure, "cond:value" },
    .{ .cond_elif, .structure, "cond:value" },
    .{ .cond_else, .structure, "" },
    .{ .model, .structure, "name type:ident family:atom polarity:atom params:params base:ident" },
    .{ .param, .structure, "params:params" },
    .{ .func, .structure, "name args:atom* expr:value" },
    .{ .global, .structure, "nodes:node*" },
    .{ .include, .structure, "path:path" },
    .{ .lib, .structure, "path:path section:ident" },
    .{ .hdl, .structure, "path:path" },
    // `package` is for dialects that file options under headings (Xyce).
    // `gmin` acts in every analysis; `gmindc` in DC ones only (HSPICE GMINDC).
    // `gshunt` and `cshunt` load every node to ground; `delmax` caps the
    // transient step where `.tran` gives none; `search` is where an include
    // not found beside the file is looked up (HSPICE).
    .{
        .options, .control,
        "package:atom reltol:value abstol:value vntol:value gmin:value " ++
            "temp:value tnom:value " ++
            "scale:value method:atom maxord:value chgtol:value trtol:value params:params " ++
            "gshunt:value cshunt:value delmax:value search:path gmindc:value " ++
            // A bin of a model is picked by the width of one finger, W/NF, at 1.
            "wnflag:value",
    },
    .{ .save, .control, "signals:signal*" },
    // `style` tells a table (.print) from a plot (.plot) from a probe (.probe).
    .{ .print, .control, "style:atom analysis:atom signals:signal* params:params" },
    .{ .ic, .control, "values:params" },
    .{ .nodeset, .control, "values:params" },
    // `op` is trig (from trig, or from `at`, to targ), min_at/max_at (where
    // the least or the greatest of out is), find (out at `at` or when `when`
    // crosses whenval), when, avg/rms/max/min/pp/integ (of out, from..to),
    // deriv (of out, at or when) or param (expr). An edge is rise, fall or
    // cross; its count says which crossing. `spec` is the text of a
    // measurement none of these forms reads.
    .{ .measure, .control, "analysis:atom name op:atom out:signal at:value from:value to:value " ++
        "trig:signal trigval:value trigtd:value trigedge:atom trign:value " ++
        "targ:signal targval:value targtd:value targedge:atom targn:value " ++
        "when:signal whenval:value whentd:value whenedge:atom whenn:value expr:value " ++
        "spec:text params:params" },
    // `times`: HSPICE `.op 1n 5n`, the operating point at these times of a
    // transient run up to the last.
    .{ .op, .analysis, "name params:params" ++ ns ++ " times:value*" },
    // src2 is the outer loop of a nested sweep; src is swept for each of its values.
    // What is swept is an instance (`src`), a netlist parameter (`param`) or
    // the temperature (`var`); the outer loop likewise. `devparam` is the
    // instance parameter swept when it is not the instance's own value (a
    // source's dc, a resistor's r). Without `sweep` the range is start, stop
    // and step; with it `points` per decade or octave, or in all (`lin`).
    // `values` lists the points instead; `data` names a `data` table whose
    // rows are swept.
    .{ .dc, .analysis, "name src:ref var:atom start:value stop:value step:value " ++
        "src2:ref start2:value stop2:value step2:value params:params" ++ ns ++
        " param:ident devparam:atom sweep:atom points:value values:value* " ++
        "param2:ident var2:atom sweep2:atom points2:value data:ident" },
    // `values` holds the one frequency of a sweep whose start and stop are equal
    // where the dialect writes it so (a `convert`).
    .{ .ac, .analysis, "name " ++ sweep_spec ++ " params:params" ++ ns ++ " values:value*" },
    // `segments`: the step and stop pairs after the first of a multi-segment
    // HSPICE .TRAN; the reader folds them into step and stop, so no writer sees them.
    .{
        .tran,
        .analysis,
        "name step:value stop:value start:value maxstep:value skip_dc:atom method:atom " ++
            "params:params ic:params" ++ ns ++ " segments:value*",
    },
    // `interval`: a noise summary every this many frequency points.
    .{
        .noise,
        .analysis,
        "name out:node ref:node src:ref " ++ sweep_spec ++ " interval:value params:params" ++ ns ++
            " values:value*",
    },
    // `iout`: the voltage source whose current is the output (ngspice
    // `.tf i(vm) vin`), in place of the node pair `out` and `ref`.
    .{ .tf, .analysis, "name out:node ref:node src:ref params:params" ++ ns ++ " iout:ref" },
    // Either the input and output ports by node (SPICE), or an output
    // signal and the input source (HSPICE, Spectre).
    .{
        .pz,
        .analysis,
        "name in_pos:node in_neg:node out_pos:node out_neg:node transfer:atom find:atom " ++
            "out:signal src:ref params:params",
    },
    .{ .sens, .analysis, "name out:signal params:params" },
    .{ .disto, .analysis, "name " ++ sweep_spec ++ " f2overf1:value params:params" },
    // `harms`: how many harmonics it gives beside the mean; unset, the
    // simulator's own number.
    .{ .four, .analysis, "name freq:value signals:signal* params:params harms:value" },
    // `oscnode`: a node of an oscillator, whose frequency `freqs` guesses;
    // unset, the circuit is driven at `freqs`.
    .{ .hb, .analysis, "name freqs:value* harms:value* params:params" ++ ns ++ " oscnode:node" },
    // `values` lists the frequencies instead of a sweep (HSPICE POI).
    .{ .sp, .analysis, "name " ++ sweep_spec ++ " params:params" ++ ns ++ " values:value*" },
    // `period` and `tres`: HSPICE's other .SN form, the period and the time
    // resolution; the reader folds them into fund (1/period) and harms
    // (period/tres, rounded), so no writer sees them. `oscnode` as in `hb`.
    .{
        .pss,
        .analysis,
        "name fund:value harms:value tstab:value params:params ic:params" ++ ns ++
            " period:value tres:value oscnode:node",
    },
    .{ .stb, .analysis, "name " ++ sweep_spec ++ " probe:ref params:params" ++ ns },
    .{ .@"opaque", .other, "" },
    .{ .comment, .other, "" },
    // b3: analyses
    // Small-signal analyses around a periodic steady state. `engine` is `hb`
    // when that state is the harmonic balance one (Spectre hbac, HSPICE
    // .HBAC); unset, it is the shooting one (pss). Spectre and HSPICE take
    // the state from the pss or hb statement before; VACASK solves it on the
    // same statement, from `fund`, `harms` and `tstab`.
    .{
        .pac,
        .analysis,
        "name engine:atom " ++ sweep_spec ++ " fund:value harms:value tstab:value params:params",
    },
    // `band`: the input band the gain is referred to, a harmonic index and
    // a sideband sign (HSPICE `.snnoise ... 1 -1`); unset, the output band
    // itself (index 0, upper sideband).
    .{
        .pnoise,
        .analysis,
        "name engine:atom out:node ref:node src:ref " ++ sweep_spec ++
            " fund:value harms:value tstab:value params:params band:value*",
    },
    .{ .pxf, .analysis, "name engine:atom out:node ref:node " ++ sweep_spec ++ " params:params" },
    .{ .psp, .analysis, "name engine:atom " ++ sweep_spec ++ " params:params values:value*" },
    // The AC transfer function to one output from every source.
    .{ .xf, .analysis, "name out:node ref:node " ++ sweep_spec ++ " params:params" },
    // The DC output spread from device mismatch, from sensitivities.
    .{ .dcmatch, .analysis, "name out:node ref:node params:params" },
    // Device noise sampled during the transient analysis of the netlist.
    .{
        .trannoise,
        .analysis,
        "name out:node ref:node method:atom samples:value seed:value fmin:value fmax:value " ++
            "scale:value time:value params:params",
    },
    // Oscillator phase noise about an autonomous steady state.
    .{ .phasenoise, .analysis, "name out:node ref:node " ++ sweep_spec ++ " params:params" },
    // Envelope following: the carrier is named by its fundamental.
    .{ .envelope, .analysis, "name clock:atom stop:value params:params" },
    // Quasi-periodic steady state by shooting, the tones named by fundamental.
    .{ .qpss, .analysis, "name funds:atom* harms:value* params:params" },
    // b4: devices, sources, outputs
    // A lossy or coupled transmission line. With n conductors the nodes are
    // the n inputs and their reference, then the n outputs and theirs. The
    // model's family is the line model (ltra, txl, cpl, rlgc).
    .{ .lossyline, .device, "name nodes:node* master:ident params:params" },
    // A controlled source in a special form; the element letter of the name
    // says what it drives (E, G, F, H). `form` is poly (dim inputs,
    // coefficients), table (expr, xs to ys), laplace (coeffs over den, in
    // ascending powers of s), pole (gain and zeros zr+j*zi over gain2 and
    // poles pr+j*pi), vcr (a resistance of gain ohms per volt) or vccap (a
    // capacitance of gain farads per volt).
    .{ .ctlsrc, .device, "name pos:node neg:node form:atom dim:value cpos:node* cneg:node* " ++
        "vsrcs:ref* " ++
        "expr:value coeffs:value* den:value* xs:value* ys:value* gain:value zr:value* " ++
        "zi:value* gain2:value pr:value* pi:value* params:params" },
    // A switch whose contacts open and close on a control voltage
    // (Spectre's relay).
    .{ .relay, .device, "name pos:node neg:node cpos:node cneg:node params:params" },
    // A command of a simulator's own control language that is not a netlist
    // statement (VACASK print, postprocess, abort, elaborate).
    .{ .simctl, .control, "cmd:atom args:text" },
    // b1: sweeps
    // Every analysis in `body` is run once per point. What is swept and the
    // range are as for `dc`. Read from a dialect that writes the sweep as one
    // line for the whole netlist (`.step`), the body is every analysis beside it.
    .{ .step, .analysis, "name src:ref param:ident var:atom devparam:atom sweep:atom " ++
        "start:value stop:value step:value " ++
        "points:value values:value* data:ident params:params" },
    // A table of values, one column per name in `cols`, rows one after the
    // other in `values`; swept by `data=` on an analysis or a step.
    // Or the rows come from files (`files`, as written: each FILE= and the
    // column each parameter is in), laminated one after another (`join` =
    // lam) or merged side by side (mer); HSPICE's external data.
    .{ .data, .structure, "name cols:ident* values:value* join:atom files:text" },
    // b2: statistics and structure
    // Statistical variation: a block whose body holds `statgroup` blocks
    // (and `correlate` statements); each group holds `vary` statements.
    .{ .statistics, .structure, "params:params" },
    // `process` varies once per run (SPICE: agauss in a top-level .param),
    // `mismatch` once per instance (agauss inside a subcircuit).
    .{ .statgroup, .structure, "scope:atom" },
    // One varied parameter: `param`, or parameter `param` of model `model`
    // (whose type word is `mtype`). `std` is the standard deviation (`rel`
    // = yes: in percent of the nominal); `range` the half width of a
    // uniform distribution.
    .{
        .vary,
        .structure,
        "param:ident model:ident mtype:ident dist:atom std:value range:value rel:atom " ++
            "params:params",
    },
    .{ .correlate, .structure, "names:ident* cc:value params:params" },
    // A Monte Carlo run of the analyses in its body.
    // `trials`: the runs of the sequence to do, by number, instead of the
    // first `runs` of it (HSPICE `monte=list(3 7)`).
    .{
        .montecarlo,
        .analysis,
        "name runs:value seed:value variations:atom params:params trials:value*",
    },
    // A named group of library sections; nothing refers to the name.
    .{ .library, .structure, "name" },
    // c2: alter
    // A rerun of every analysis of the netlist with the edits in `body`
    // (parameters, models, instances, library sections, options), on top of
    // those of the alters before it. Alters come last, in order. Spectre's
    // one-change form reads into `dev`/`mod`, `param` and `value`; a dialect
    // that says parameters and the temperature only writes them flat, from
    // `keys`, `vals` and `temp`.
    .{
        .alter,
        .analysis,
        "name dev:ref mod:ident param:ident value:value keys:ident* vals:value* temp:value",
    },
    // `data`: the bits and the repeats after the name's `=`, as written
    // (`[b10 b01] r=1`); only HSPICE has pattern sources to use it.
    .{ .pattern, .structure, "name data:text" },
    // From `start` to `stop` of the transient run, `np` points (a power of
    // two), windowed by `window` (with `alfa` for gauss and kaiser), its
    // magnitudes normalized (`format` norm) or not (unorm); `freq` the
    // fundamental the harmonics are of, `fmin` to `fmax` what is printed.
    .{
        .fft,
        .control,
        "out:signal start:value stop:value np:value window:atom alfa:value format:atom " ++
            "freq:value fmin:value fmax:value params:params",
    },
    // `param` names the .PARAM group of parameters varied (opt1 in
    // `.param rx=opt1(1k, 100, 10k)`), `results` the measurements whose
    // goals are met, `model` the optimizer's .MODEL (type OPT).
    .{ .optimize, .analysis, "name param:ident results:ident* model:ident params:params" },
    .{ .script, .structure, "" },
    .{ .csparam, .control, "params:params" },
    // `word` is its first word (`.acmatch`), `args` the words after it in
    // order and `params` its `key=value` pairs, all as written.
    .{ .native, .structure, "of:atom word:atom args:atom* params:params" },
    .{ .embed, .structure, "path:path text:text" },
    .{ .annotation, .other, "text:text" },
    // `nodes`: one a bit, in the module's port order, a bus from its left
    // index (`d[7]` ... `d[0]`); the caller expands buses. `pins`: for each
    // node, the module port it is a bit of (a bus's name once a bit), and
    // `dirs` its direction: `in`, `out` or `inout`. `master`: the model the
    // instance names; `module`: the Verilog module (unset: the stem of
    // `file`), from the source at `file`, as written. `code`: the module's
    // text, where the caller has it, written once a module by a dialect
    // that holds modules (structural Verilog). `params`: those of the
    // bridges between the digital ports and the analog nets (vdd, vth, ...).
    .{ .verilog, .device, "name nodes:node* master:ident module:ident file:path pins:atom* " ++
        "dirs:atom* params:params code:text" },
    // `nodes`: the top level's ports, in order; `dirs`, where given, the
    // direction of each: `in`, `out` or `inout`. Written by a dialect that
    // makes the top level a module (structural Verilog); a SPICE netlist's
    // top level has no ports.
    .{ .ports, .structure, "nodes:node* dirs:atom*" },
};

/// Is it the same text? Most that are asked differ in length or in their
/// first byte, which costs no call: a grammar is matched by such questions.
pub inline fn eq(a: []const u8, b: []const u8) bool {
    if (a.len != b.len) return false;
    if (a.len == 0) return true;
    return a[0] == b[0] and std.mem.eql(u8, a, b);
}

pub fn info(kind: Kind) *const KindInfo {
    return &table[@backingInt(kind)];
}

/// The letter SPICE names a device of the kind by; "" for another kind.
pub fn letter(kind: Kind) []const u8 {
    return switch (kind) {
        .resistor => "r",
        .capacitor => "c",
        .inductor => "l",
        .mutual => "k",
        .vsource => "v",
        .isource => "i",
        .bsource => "b",
        .vcvs => "e",
        .vccs => "g",
        .cccs => "f",
        .ccvs => "h",
        .diode => "d",
        .bjt => "q",
        .mosfet => "m",
        .jfet => "j",
        .mesfet => "z",
        .vswitch => "s",
        .cswitch => "w",
        .tline => "t",
        .device => "n",
        .instance => "x",
        else => "",
    };
}

/// Is `kind` an analysis the simulator runs? Every kind of class analysis
/// but `alter`, which changes the circuit between two runs.
pub fn runs(kind: Kind) bool {
    return info(kind).class == .analysis and kind != .alter;
}

pub fn slotIndex(kind: Kind, name: []const u8) ?u8 {
    for (info(kind).slots, 0..) |s, i| if (std.mem.eql(u8, s.name, name)) return @intCast(i);
    return null;
}

/// The index of slot `name` of `kind`, both known when compiling: a
/// constant, and a compile error where the kind has no such slot.
pub inline fn slot(comptime kind: Kind, comptime name: []const u8) u8 {
    return comptime slotIndex(kind, name) orelse
        @compileError("schema: kind '" ++ @tagName(kind) ++ "' has no slot '" ++ name ++ "'");
}

/// The index of slot `name` in a kind known only when running: one load from
/// a table made for the name when compiling. Null where the kind has none.
pub fn slotOf(kind: Kind, comptime name: []const u8) ?u8 {
    const none = std.math.maxInt(u8);
    const by_kind: [kind_count]u8 = comptime blk: {
        @setEvalBranchQuota(1_000_000);
        var indices: [kind_count]u8 = undefined;
        for (&indices, table) |*index, row| index.* = slotIndex(row.kind, name) orelse none;
        break :blk indices;
    };
    const index = by_kind[@backingInt(kind)];
    return if (index == none) null else index;
}

pub fn kindFromName(name: []const u8) ?Kind {
    return std.meta.stringToEnum(Kind, name);
}

pub fn isFunction(name: []const u8) bool {
    return inList(&functions, name);
}

pub fn isVariable(name: []const u8) bool {
    return inList(&variables, name);
}

pub fn familyKind(name: []const u8) ?Kind {
    for (families) |f| if (std.mem.eql(u8, f.name, name)) return f.kind;
    return null;
}

// ---- private ----

/// A `ref` names an instance; a swept one that turns out to name a
/// parameter is moved to `param` (`ir.resolveSweeps`).
fn spaceOf(kind: Kind, class: Class, name: []const u8, ty: SlotType) ?Space {
    return switch (ty) {
        .node => .node,
        .ref => .instance,
        .name => if (class == .device) .instance else if (kind == .measure) .param else .definition,
        // A model's type word is a keyword of the dialect, not a name.
        .ident => if (kind == .model)
            null
        else if (inList(&.{ "param", "param2", "keys", "cols", "names" }, name))
            .param
        else
            .definition,
        else => null,
    };
}

fn inList(comptime list: []const []const u8, name: []const u8) bool {
    inline for (list) |f| if (std.mem.eql(u8, f, name)) return true;
    return false;
}

test "schema table" {
    try std.testing.expectEqual(Kind.tran, info(.tran).kind);
    try std.testing.expectEqual(@as(?u8, 2), slotIndex(.tran, "stop"));
    try std.testing.expectEqual(2, slot(.tran, "stop"));
    for (table) |row| {
        try std.testing.expectEqual(slotIndex(row.kind, "name"), slotOf(row.kind, "name"));
        try std.testing.expectEqual(slotIndex(row.kind, "params"), slotOf(row.kind, "params"));
        try std.testing.expectEqual(@as(?u8, null), slotOf(row.kind, "no_such_slot"));
    }
    try std.testing.expect(slotIndex(.tran, "tstop") == null);
    try std.testing.expect(info(.vsource).slots[slotIndex(.vsource, "pwl").?].list);
    try std.testing.expect(isFunction("ln") and !isFunction("log"));
}
