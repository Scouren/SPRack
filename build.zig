const std = @import("std");
const cli = @import("tests/cli.zig");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // Every grammars/*.spgrammar file becomes a dialect. There is no list to
    // keep in sync: drop a file in the directory and rebuild.
    const io = b.graph.io;
    b.dependOnDirectoryContents(b.path("grammars"));
    var dir = b.root.openDir(
        io,
        "grammars",
        .{ .iterate = true },
    ) catch @panic("grammars/ directory not found");
    defer dir.close(io);
    var names: std.ArrayList([]const u8) = .empty;
    var it = dir.iterate();
    while (it.next(io) catch @panic("cannot list grammars/")) |entry| {
        if (entry.kind != .file or !std.mem.endsWith(u8, entry.name, ".spgrammar")) continue;
        names.append(b.allocator, b.dupe(entry.name)) catch @panic("OOM");
    }
    std.mem.sort([]const u8, names.items, {}, struct {
        fn lessThan(_: void, x: []const u8, y: []const u8) bool {
            return std.mem.lessThan(u8, x, y);
        }
    }.lessThan);

    // The grammars are compiled now, by the compiler a grammar file given by
    // path goes through at run time, and their tables written out as Zig
    // source: the `registry` module. A mistake in a file stops the build
    // here, with the file and the line.
    const grammar_gen = b.addRunArtifact(b.addExecutable(.{
        .name = "grammar-gen",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/grammar_gen.zig"),
            .target = b.graph.host,
            .imports = &.{.{ .name = "grammar", .module = grammarModule(b, b.graph.host, .Debug) }},
        }),
    }));
    const registry_source = grammar_gen.addOutputFileArg("registry.zig");
    for (names.items) |n| grammar_gen.addFileArg(b.path(b.fmt("grammars/{s}", .{n})));

    const modules = moduleGraph(b, registry_source, target, optimize);
    const test_step = b.step("test", "Run all tests");
    for (modules.keys(), modules.values()) |name, module| {
        if (std.mem.eql(u8, name, "registry")) continue;
        test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = module })).step);
    }
    // `-Dtsan`: every module watched by the thread sanitizer, which stops
    // the run at the first write two threads make to one place unguarded
    // (`sprack project` translates its files at once).
    const tsan = b.option(bool, "tsan", "Build with the thread sanitizer") orelse false;
    if (tsan) for (modules.values()) |module| {
        module.sanitize_thread = true;
    };
    const sprack = modules.get("sprack").?;
    b.modules.put(b.graph.arena, "sprack", sprack) catch @panic("OOM");

    // No binary and no test runs from a tree that breaks a rule of tools/lint.py.
    const lint_step = b.step("lint", "Check the formatting and the rules of tools/lint.py");
    const formatted = [_]std.Build.LazyPath{
        b.path("build.zig"), b.path("src"), b.path("tools"), b.path("tests"),
    };
    lint_step.dependOn(&b.addFmt(.{ .paths = &formatted, .check = true }).step);
    const rules = b.addSystemCommand(&.{ "python3", "-I" });
    rules.addFileArg(b.path("tools/lint.py"));
    rules.addArgs(&.{ "grammars", "src", "tools" });
    rules.setCwd(b.path("."));
    rules.has_side_effects = true; // the sources are not declared inputs: check on every build
    lint_step.dependOn(&rules.step);
    b.getInstallStep().dependOn(lint_step);
    test_step.dependOn(lint_step);

    const exe = b.addExecutable(.{
        .name = "sprack",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/host/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "sprack", .module = sprack }},
            .sanitize_thread = tsan,
        }),
    });
    b.installArtifact(exe);

    // C ABI for the Python package and any other host language.
    const lib = b.addLibrary(.{
        .name = "sprack",
        .linkage = .dynamic,
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/host/capi.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "sprack", .module = sprack }},
        }),
    });
    b.installArtifact(lib);

    // The core as a freestanding WebAssembly module (`zig build wasm`), for
    // a host with no CPython extension: Pyodide calls it through `js`.
    const wasm_target = b.resolveTargetQuery(.{ .cpu_arch = .wasm32, .os_tag = .freestanding });
    const wasm_modules = moduleGraph(b, registry_source, wasm_target, .ReleaseSmall);
    const wasm = b.addExecutable(.{
        .name = "sprack",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/host/wasm.zig"),
            .target = wasm_target,
            .optimize = .ReleaseSmall,
            .imports = &.{.{ .name = "sprack", .module = wasm_modules.get("sprack").? }},
        }),
    });
    wasm.entry = .disabled;
    wasm.rdynamic = true;
    const wasm_step = b.step("wasm", "Build the core as a freestanding WebAssembly module");
    wasm_step.dependOn(&b.addInstallArtifact(wasm, .{}).step);

    // The CPython extension module, `zig build py`. It is built against
    // the limited C API and resolves the interpreter's symbols when loaded,
    // so no Python headers or libraries are needed to build it.
    const pyext = b.addLibrary(.{
        .name = "_core",
        .linkage = .dynamic,
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/host/pyext.zig"),
            // Zig's own TLS is not set up in a dlopen'd library; glibc's is.
            .link_libc = true,
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "sprack", .module = sprack }},
        }),
    });
    pyext.linker_allow_shlib_undefined = true;
    if (target.result.os.tag == .windows) {
        // A PE file cannot leave symbols to the loading process: link an
        // import library for python3.dll, made here from src/host/python3.def.
        const machine = switch (target.result.cpu.arch) {
            .x86_64 => "i386:x86-64",
            .aarch64 => "arm64",
            else => @panic("Windows Python extension: x86_64 or aarch64 only"),
        };
        const dlltool = b.addSystemCommand(&.{ b.graph.zig_exe, "dlltool", "-m", machine, "-d" });
        dlltool.addFileArg(b.path("src/host/python3.def"));
        dlltool.addArg("-l");
        pyext.root_module.addObjectFile(dlltool.addOutputFileArg("python3.lib"));
    }
    const ext_name = if (target.result.os.tag == .windows) "_core.pyd" else "_core.abi3.so";
    // For a project that depends on SPRack: `dep.namedLazyPath("_core")`, beside `dep.path("python")`.
    b.addNamedLazyPath("_core", pyext.getEmittedBin());
    const install_py = b.addInstallFileWithDir(
        pyext.getEmittedBin(),
        .{ .custom = "../python" },
        ext_name,
    );
    // The same package as a self-contained directory to ship: zig-out/python
    // goes on PYTHONPATH and `import sprack` works, PDK manifests included.
    const bundle_pkg = b.addInstallDirectory(.{
        .source_dir = b.path("python"),
        .install_dir = .prefix,
        .install_subdir = "python/sprack",
        .include_extensions = &.{ ".py", ".json" },
    });
    const bundle_ext = b.addInstallFileWithDir(
        pyext.getEmittedBin(),
        .{ .custom = "python/sprack" },
        ext_name,
    );
    const py_step = b.step(
        "py",
        "Build the Python extension into python/, and the package to ship into " ++
            "zig-out/python/sprack/",
    );
    py_step.dependOn(&install_py.step);
    py_step.dependOn(&bundle_pkg.step);
    py_step.dependOn(&bundle_ext.step);
    // Only the shipped package, under the install prefix: what a sandboxed or
    // cross build (`-Dtarget=`, `--prefix`) runs, leaving python/ untouched.
    const bundle_step = b.step(
        "bundle",
        "Install only the package to ship, into <prefix>/python/sprack/",
    );
    bundle_step.dependOn(&bundle_pkg.step);
    bundle_step.dependOn(&bundle_ext.step);

    const run = b.addRunArtifact(exe);
    run.step.dependOn(b.getInstallStep());
    run.addPassthruArgs();
    b.step("run", "Run the sprack command line tool").dependOn(&run.step);

    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = lib.root_module })).step);
    const engine = b.addRunArtifact(b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("tests/engine.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "sprack", .module = sprack }},
    }) }));
    engine.setCwd(b.path("."));
    engine.has_side_effects = true; // it reads grammars/ and the PDKs
    test_step.dependOn(&engine.step);
    const cli_step = b.step(
        "test-cli",
        "Run the sprack command on small inputs: what it prints and how it exits",
    );
    cli.add(.{ .b = b, .step = cli_step, .exe = exe });
    test_step.dependOn(cli_step);
}

const ModuleSpec = struct { name: []const u8, path: []const u8, imports: []const []const u8 };

/// The modules of `src/` above `schema`, `tree`, `grammar` and `registry` (which
/// `build` makes itself), leaves first. A module may import only modules
/// listed above it.
const module_specs = [_]ModuleSpec{
    .{ .name = "ir", .path = "src/core/ir.zig", .imports = &.{ "schema", "tree" } },
    .{ .name = "dialects", .path = "src/core/dialects.zig", .imports = &.{ "grammar", "registry" } },
    .{ .name = "lexer", .path = "src/reader/lexer.zig", .imports = &.{ "schema", "grammar", "ir" } },
    .{
        .name = "expr",
        .path = "src/core/expr.zig",
        .imports = &.{ "schema", "tree", "grammar", "ir", "lexer" },
    },
    .{ .name = "cond", .path = "src/passes/cond.zig", .imports = &.{ "schema", "ir", "expr" } },
    .{ .name = "alter", .path = "src/passes/alter.zig", .imports = &.{ "schema", "grammar", "ir" } },
    .{ .name = "stats", .path = "src/passes/stats.zig", .imports = &.{ "schema", "grammar", "ir" } },
    .{ .name = "topology", .path = "src/passes/topology.zig", .imports = &.{ "schema", "grammar", "ir" } },
    .{
        .name = "reader",
        .path = "src/reader/root.zig",
        .imports = &.{ "schema", "grammar", "ir", "dialects", "lexer", "expr" },
    },
    .{
        .name = "script",
        .path = "src/script/root.zig",
        .imports = &.{ "schema", "tree", "grammar", "ir", "lexer", "reader" },
    },
    .{
        .name = "writer",
        .path = "src/writer/root.zig",
        .imports = &.{
            "schema",
            "tree",
            "grammar",
            "ir",
            "dialects",
            "lexer",
            "expr",
            "reader",
            "stats",
            "alter",
            "cond",
            "topology",
            "script",
        },
    },
    .{
        .name = "stream",
        .path = "src/translate/stream.zig",
        .imports = &.{ "schema", "grammar", "ir", "reader", "writer", "stats", "topology" },
    },
    .{
        .name = "results",
        .path = "src/translate/results.zig",
        .imports = &.{ "grammar", "reader" },
    },
    .{
        .name = "json",
        .path = "src/translate/json.zig",
        .imports = &.{ "schema", "grammar", "ir", "dialects", "lexer", "expr", "reader" },
    },
    .{
        .name = "project",
        .path = "src/translate/project.zig",
        .imports = &.{
            "schema",
            "grammar",
            "ir",
            "dialects",
            "reader",
            "writer",
            "stream",
            "json",
        },
    },
    .{
        .name = "sprack",
        .path = "src/root.zig",
        .imports = &.{
            "schema",
            "grammar",
            "ir",
            "dialects",
            "lexer",
            "expr",
            "alter",
            "stats",
            "reader",
            "writer",
            "stream",
            "json",
            "results",
            "project",
        },
    },
};

/// The `grammar` module (the `.spgrammar` compiler) over the `schema` module
/// (the canonical vocabulary), for the target or for the build host.
/// The module graph, leaves first, for one target: each module is handed
/// only modules defined above it, so an import cycle cannot be written.
fn moduleGraph(
    b: *std.Build,
    registry_source: std.Build.LazyPath,
    target: std.Build.ResolvedTarget,
    optimize: ?std.builtin.OptimizeMode,
) std.StringArrayHashMapUnmanaged(*std.Build.Module) {
    const grammar = grammarModule(b, target, optimize);
    const registry = b.createModule(.{
        .root_source_file = registry_source,
        .imports = &.{.{ .name = "grammar", .module = grammar }},
    });

    // The module graph, leaves first: each module is handed only modules
    // defined above it, so an import cycle cannot be written, and each has
    // a test binary of its own, compiled against only what it imports.
    var modules: std.StringArrayHashMapUnmanaged(*std.Build.Module) = .empty;
    modules.put(b.allocator, "schema", grammar.import_table.get("schema").?) catch @panic("OOM");
    modules.put(b.allocator, "tree", grammar.import_table.get("tree").?) catch @panic("OOM");
    modules.put(b.allocator, "grammar", grammar) catch @panic("OOM");
    modules.put(b.allocator, "registry", registry) catch @panic("OOM");
    for (module_specs) |spec| {
        const module = b.createModule(
            .{ .root_source_file = b.path(spec.path), .target = target, .optimize = optimize },
        );
        for (spec.imports) |dep| {
            const dep_module = modules.get(dep) orelse
                std.debug.panic(
                    "module '{s}' imports '{s}', which is not above it in module_specs",
                    .{ spec.name, dep },
                );
            module.addImport(dep, dep_module);
        }
        modules.put(b.allocator, spec.name, module) catch @panic("OOM");
    }
    return modules;
}

fn grammarModule(
    b: *std.Build,
    target: std.Build.ResolvedTarget,
    optimize: ?std.builtin.OptimizeMode,
) *std.Build.Module {
    const schema = b.createModule(
        .{ .root_source_file = b.path("src/core/schema.zig"), .target = target, .optimize = optimize },
    );
    const tree = b.createModule(.{
        .root_source_file = b.path("src/core/tree.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "schema", .module = schema }},
    });
    return b.createModule(.{
        .root_source_file = b.path("src/grammar/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "schema", .module = schema },
            .{ .name = "tree", .module = tree },
        },
    });
}
