//! The command, on small inputs: what each subcommand prints and how it exits.
//! `zig build test-cli` runs them.

const std = @import("std");

/// One run of the built command per case. Standard output and standard
/// error are checked for what they must contain, the exit status exactly:
/// 0 nothing lost, 1 the report has an error, 2 the command line is wrong.
pub const Cli = struct {
    b: *std.Build,
    step: *std.Build.Step,
    exe: *std.Build.Step.Compile,

    /// `stdin` is "" for a case that exits before it reads its input (a
    /// wrong flag, a grammar it cannot read): bytes written to a process
    /// that is gone end the step in BrokenPipe now and then (#76).
    fn run(c: Cli, args: []const []const u8, stdin: []const u8, code: u8) *std.Build.Step.Run {
        const r = c.b.addRunArtifact(c.exe);
        r.addArgs(args);
        r.setStdIn(.{ .bytes = stdin });
        r.expectExitCode(code);
        c.step.dependOn(&r.step);
        return r;
    }

    fn file(c: Cli, lp: std.Build.LazyPath, matches: []const []const u8) void {
        c.step.dependOn(&c.b.addCheckFile(lp, .{ .expected_matches = matches }).step);
    }
};

pub fn add(c: Cli) void {
    const b = c.b;
    const deck = "t\nR1 a 0 1k\n.tran 1n 1u\n.end\n";
    const spectre = "// t\nsimulator lang=spectre insensitive=yes\nglobal 0\nR1 (a 0) " ++
        "resistor r=1k\ntran1 tran step=1n stop=1u\n";

    // What needs no input.
    c.run(&.{}, "", 2).expectStdErrMatch(
        "usage:\n  sprack translate --from <dialect> --to <dialect> [file] [-o out]",
    );
    c.run(&.{"dialects"}, "", 0).expectStdOutEqual(
        "espice\nhspice\nltspice\nngspice\npspice\nspectre\nvacask\nxyce\n",
    );
    c.run(&.{"info"}, "", 0).expectStdOutMatch(
        "{\"dialects\":[\"espice\",\"hspice\",\"ltspice\",\"ngspice\",\"pspice\",\"spectre\",\"vacask\",\"xyce\"]," ++
            "\"formats\":[\"cdl\",\"verilog\"],\"hdl\":{\"espice\":{\"verilog-a\":\"none\",\"compiled\":false,\"verilog\":\"none\"},",
    );
    const caps = c.run(&.{"caps"}, "", 0);
    caps.expectStdOutMatch(
        "            espice   hspice   ltspice  ngspice  pspice   spectre  vacask   xyce     \n" ++
            "verilog-a   none     source   none     compiled none     source   source   plugin   \n" ++
            "modules     none     none     none     yes      none     none     none     none     \n" ++
            "resistor    yes      yes      yes      yes      yes      yes      yes      yes      \n",
    );
    caps.expectStdOutMatch("\nnone: the simulator has no such thing; an error that says why.\n");

    // translate: standard input to standard output, the report to standard error.
    const ok = c.run(&.{ "translate", "--from", "ngspice", "--to", "spectre" }, deck, 0);
    ok.expectStdOutEqual(spectre);
    ok.expectStdErrEqual("");
    // An error in the report: the output is still written, and the status is 1.
    const lost = c.run(
        &.{ "translate", "--from", "ngspice", "--to", "xyce" },
        "t\n.pz a 0 b 0 vol pz\n.end\n",
        1,
    );
    lost.expectStdOutEqual("t\n* [sprack] not written: analysis 'pz' has no xyce form\n.end\n");
    lost.expectStdErrEqual(
        "error[unsupported]: line 2: analysis 'pz' cannot be written for xyce: Xyce has no " ++
            "pole-zero analysis. Dialects that define it: espice, hspice, ngspice, spectre\n",
    );
    // A warning alone is status 0.
    c.run(
        &.{ "translate", "--from", "ngspice", "--to", "vacask" },
        deck,
        0,
    ).expectStdErrMatch("warning[synthesized]: line 3: tran: vacask needs 'maxstep'");
    // To a file, and from one.
    const to_file = c.run(&.{ "translate", "--from", "ngspice", "--to", "spectre", "-o" }, deck, 0);
    c.file(to_file.addOutputFileArg("out.scs"), &.{spectre});
    to_file.expectStdOutEqual("");
    const wf = b.addWriteFiles();
    const from_file = c.run(&.{ "translate", "--to", "spectre", "--from", "ngspice" }, "", 0);
    from_file.addFileArg(wf.add("deck.sp", deck));
    from_file.expectStdOutEqual(spectre);
    // A dialect given as its grammar file is that dialect.
    const by_path = c.run(&.{ "translate", "--to", "spectre", "--from" }, deck, 0);
    by_path.addFileArg(b.path("grammars/ngspice.spgrammar"));
    by_path.expectStdOutEqual(spectre);
    const bad_grammar = c.run(&.{ "translate", "--to", "spectre", "--from" }, "", 2);
    bad_grammar.addFileArg(
        wf.add("bad.spgrammar", "dialect bad\nlexer\nend\nrule op = \".op\" zz\n"),
    );
    bad_grammar.expectStdErrMatch("bad.spgrammar:4: unknown slot 'zz' for kind 'op'");

    // read and write: the statements as JSON, and back.
    const json = "{\"title\":\"t\",\"dialect\":\"ngspice\",\"stmts\":[{\"kind\":\"resistor\",\"line\":2,\"name\":\"R1\",\"pos\":\"a\",\"neg\":\"0\",\"r\":\"1e3\"},\n{\"kind\":\"tran\",\"line\":3,\"step\":\"1e-9\",\"stop\":\"1e-6\"}]}\n";
    c.run(&.{ "read", "--from", "ngspice" }, deck, 0).expectStdOutEqual(json);
    c.run(&.{ "write", "--to", "spectre" }, json, 0).expectStdOutEqual(spectre);
    // JSON that is not a document: nothing was read, so nothing is written.
    const cut = c.run(&.{ "write", "--to", "ngspice" }, "{\"stmts\":", 1);
    cut.expectStdErrEqual("error[invalid]: not valid JSON: UnexpectedEndOfInput\n");
    cut.expectStdOutEqual("");
    const list = c.run(&.{ "write", "--to", "ngspice" }, "[]", 1);
    list.expectStdErrEqual("error[invalid]: the top level must be an object with 'stmts'\n");
    list.expectStdOutEqual("");
    // A problem inside a document: what could be understood is written.
    const inside = c.run(
        &.{ "write", "--to", "ngspice" },
        "{\"title\":\"t\",\"stmts\":[{\"kind\":\"zener\"}]}",
        1,
    );
    inside.expectStdErrEqual("error[invalid]: line 1: unknown statement kind 'zener'\n");
    inside.expectStdOutEqual("t\n.end\n");

    // audit: one TSV line; the circuit reads back the same (column 4).
    c.run(
        &.{ "audit", "--from", "ngspice", "--to", "spectre" },
        deck,
        0,
    ).expectStdOutEqual("-\t2\t0\t1\t0\t0\t0\t0\t0\t0\t0\t0\t0\t0\t0\t0\t\n");
    // A line no rule reads: counted, keyed by its first word, an error for another dialect.
    c.run(
        &.{ "audit", "--from", "ngspice", "--to", "xyce" },
        "t\n.bogus 1\n.end\n",
        0,
    ).expectStdOutEqual("-\t1\t1\t0\t1\t1\t0\t0\t0\t0\t0\t0\t0\t0\t0\t0\t.bogus:1\n");

    // A wrong command line: status 2 and what is wrong, nothing translated.
    c.run(
        &.{ "translate", "--from", "ngspice" },
        "",
        2,
    ).expectStdErrMatch("--to is required\nusage:");
    c.run(&.{ "translate", "--to", "xyce" }, "", 2).expectStdErrMatch("--from is required\nusage:");
    c.run(&.{ "translate", "--from", "zspice", "--to", "xyce" }, "", 2).expectStdErrEqual(
        "unknown dialect 'zspice'. Built in: espice hspice ltspice ngspice pspice spectre vacask xyce; the formats cdl verilog, " ++
            "or a path to a .spgrammar file\n",
    );
    c.run(
        &.{ "translate", "--frm", "ngspice" },
        "",
        2,
    ).expectStdErrMatch("unknown option '--frm'\nusage:");
    c.run(&.{"frobnicate"}, "", 2).expectStdErrMatch("unknown command 'frobnicate'\nusage:");
    c.run(
        &.{ "translate", "--from", "ngspice", "--to", "xyce", "/no/such.sp" },
        "",
        2,
    ).expectStdErrEqual("cannot read /no/such.sp: FileNotFound\n");
    c.run(
        &.{ "translate", "--from", "/no/such.spgrammar", "--to", "xyce" },
        "",
        2,
    ).expectStdErrEqual("cannot read /no/such.spgrammar: FileNotFound\n");
    c.run(
        &.{ "catalog", "--from", "ngspice", "-D", "PDK", "x.sp" },
        "",
        2,
    ).expectStdErrEqual("--define takes NAME=VALUE\n");
    c.run(
        &.{ "project", "--from", "ngspice", "--to", "xyce", "x.sp" },
        "",
        2,
    ).expectStdErrMatch("project needs --out <dir>\nusage:");
    c.run(
        &.{ "project", "--from", "ngspice", "--to", "xyce", "--out", "x" },
        "",
        2,
    ).expectStdErrMatch("project needs at least one file\nusage:");

    // project: a tree of files, its includes followed and rewritten.
    const top = wf.add(
        "tree/top.sp",
        "top\n.include \"inc/sub.sp\"\n.lib \"$PDK/corners.lib\" tt\nX1 a 0 rdiv\n.op\n.end\n",
    );
    const sub = wf.add("tree/inc/sub.sp", ".subckt rdiv a b\nR1 a b 1k\n.ends rdiv\n");
    _ = wf.add(
        "tree/pdk/corners.lib",
        ".lib tt\n.param rsh=10\n.endl tt\n.lib ff\n.param rsh=8\n.endl ff\n",
    );
    // (A path that starts with $PDK is the value's own path, from the
    // directory sprack runs in: here the tree's.)
    const tree = c.run(
        &.{
            "project",
            "--from",
            "ngspice",
            "--to",
            "spectre",
            "--section",
            "tt",
            "-D",
            "PDK=pdk",
            "--out",
        },
        "",
        0,
    );
    tree.setCwd(wf.getDirectory().path(b, "tree"));
    const out = tree.addOutputDirectoryArg("spectre-tree");
    tree.addFileArg(top);
    tree.expectStdErrMatch("pdk/corners.lib: info[cosmetic]: section 'ff' not followed");
    tree.expectStdErrMatch("3 files, 0 errors, 0 warnings\n");
    c.file(
        out.path(b, "top.sp"),
        &.{
            "include \"inc/sub.sp\"\ninclude \"pdk/corners.lib\" section=tt\nX1 (a 0) rdiv\n",
            "op1 dc\n",
        },
    );
    c.file(out.path(b, "inc/sub.sp"), &.{"subckt rdiv (a b)\nR1 (a b) resistor r=1k\nends rdiv\n"});
    c.file(out.path(b, "pdk/corners.lib"), &.{"section tt\nparameters rsh=10\nendsection tt\n"});
    // An include that is not there: an error, the count says so, status 1.
    const missing = c.run(&.{ "project", "--from", "ngspice", "--to", "xyce", "--out" }, "", 1);
    _ = missing.addOutputDirectoryArg("xyce-tree");
    missing.addFileArg(top);
    missing.expectStdErrMatch(
        "$PDK/corners.lib: error[invalid]: cannot open this file; it is included by the " ++
            "project\n2 files, 1 error, 0 warnings, 1 included file not found\n",
    );
    // A section asked for that no file defines: an error too.
    const nosec = c.run(
        &.{
            "project",
            "--from",
            "ngspice",
            "--to",
            "spectre",
            "--section",
            "typ",
            "-D",
            "PDK=pdk",
            "--out",
        },
        "",
        1,
    );
    nosec.setCwd(wf.getDirectory().path(b, "tree"));
    _ = nosec.addOutputDirectoryArg("nosec-tree");
    nosec.addFileArg(top);
    nosec.expectStdErrMatch(
        "top.sp: error[invalid]: section 'typ' is asked for, but no file read defines it\n",
    );
    nosec.expectStdErrMatch("3 files, 1 error, 0 warnings\n");
    // --lib: the file named is a library itself, no title line (#67).
    const lib = c.run(
        &.{
            "project",
            "--from",
            "ngspice",
            "--to",
            "spectre",
            "--lib",
            "--section",
            "tt",
            "--out",
        },
        "",
        0,
    );
    const lib_out = lib.addOutputDirectoryArg("lib-out");
    lib.addFileArg(
        wf.add(
            "libonly/corners.lib",
            ".lib tt\n.param rsh=10\n.endl tt\n.lib ff\n.param rsh=8\n.endl ff\n",
        ),
    );
    lib.expectStdErrMatch("section 'ff' not followed");
    lib.expectStdErrMatch("1 file, 0 errors, 0 warnings\n");
    c.file(lib_out.path(b, "corners.lib"), &.{"section tt\nparameters rsh=10\nendsection tt\n"});
    // -D NAME=relative/path: one place, whichever file names it (#54).
    const dtop = wf.add(
        "dtree/top.sp",
        "top\n.include \"$INC/sub.sp\"\n.include \"a/b/mid.sp\"\nX1 a 0 rdiv\n.op\n.end\n",
    );
    _ = wf.add("dtree/a/b/mid.sp", ".include \"$INC/sub.sp\"\n");
    _ = wf.add("dtree/common/sub.sp", ".subckt rdiv a b\nR1 a b 1k\n.ends rdiv\n");
    const dproj = c.run(
        &.{ "project", "--from", "ngspice", "--to", "spectre", "-D", "INC=common", "--out" },
        "",
        0,
    );
    dproj.setCwd(wf.getDirectory().path(b, "dtree"));
    _ = dproj.addOutputDirectoryArg("dtree-out");
    dproj.addFileArg(dtop);
    dproj.expectStdErrMatch("3 files, 0 errors, 0 warnings\n");
    // audit: status 1 for a circuit that reads back otherwise in silence
    // (a grammar that writes a resistor's nodes one way and reads them the
    // other), 0 where the report says why, 2 for a wrong flag.
    const swap = wf.add("swap.spgrammar", "dialect swap\nlexer\n  case insensitive\n  title " ++
        "yes\n  comment line \"*\"\nend\nverilog-a none : no\nverilog none : no\n" ++
        "write resistor = name~\"R\" pos neg r\nread resistor = name~\"R\" neg pos r\nrule op " ++
        "= \".op\"\n");
    const silent = c.run(
        &.{ "audit", "--from", "ngspice", "--to" },
        "t\nR1 a 0 1k\n.op\n.end\n",
        1,
    );
    silent.addFileArg(swap);
    silent.expectStdErrMatch(
        "the circuit read back from swap is not the one read, and the report does not say why\n",
    );
    c.run(
        &.{ "audit", "--from", "ngspice", "--to", "xyce", "--frm" },
        "",
        2,
    ).expectStdErrMatch("unknown option '--frm'");
    // catalog: what the files define, as JSON; the files named are libraries.
    const cat = c.run(&.{ "catalog", "--from", "ngspice" }, "", 0);
    cat.addFileArg(sub);
    cat.expectStdOutMatch("{\"devices\":[\n{\"name\":\"rdiv\",\"file\":\"");
    cat.expectStdOutMatch(
        "\"section\":\"\",\"kind\":\"subckt\",\"ports\":[\"a\",\"b\"],\"params\":{},\"prim\":{\"name\":\"R1\",\"kind\":\"resistor\",\"master\":\"\",\"nodes\":[\"a\",\"b\"],\"cards\":[]}}\n]",
    );
    cat.expectStdOutMatch("\"errors\":0,\"warnings\":0,\"missing\":0}\n");
    cat.expectStdErrEqual("1 file, 0 errors, 0 warnings\n");
}
