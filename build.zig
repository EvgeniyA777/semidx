const std = @import("std");

/// The package manifest is the one place the product version is written.
const manifest = @import("build.zig.zon");
const translate_c_revision = std.mem.trim(u8, @embedFile("scripts/tree-sitter-translate-c.rev"), "\r\n");
const tree_sitter_header = "include/tree_sitter/api.h";
const tree_sitter_archive = "lib/libtree-sitter.a";

/// Local parser dependency locations resolved at configure time.
///
/// The slice keeps every parser dependency local and explicit: grammar C
/// sources come from a pinned local checkout produced by
/// `scripts/setup-tree-sitter-grammars.sh`, and the tree-sitter runtime comes
/// from a local install prefix. Nothing is fetched during a build or during
/// indexing.
const ParserDeps = struct {
    grammars_dir: []const u8,
    runtime_prefix: []const u8,
    translator_prefix: []const u8,
};

/// Grammar checkouts compiled into the full lane, by directory name under the
/// grammars directory. Each one is a pinned checkout from
/// `scripts/setup-tree-sitter-grammars.sh`.
const grammar_checkouts = [_][]const u8{ "tree-sitter-java", "tree-sitter-clojure", "tree-sitter-zig", "tree-sitter-python", "tree-sitter-elixir", "tree-sitter-kotlin", "tree-sitter-swift" };

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // `core` is the shared semantic model, the in-memory graph, the frontend
    // contract, and reconciliation. It must stay free of parser dependencies:
    // nothing below adds a C source file or include path to this module.
    const core = b.addModule("semidx_core", .{
        .root_source_file = b.path("src/core/root.zig"),
        .target = target,
        .optimize = optimize,
    });

    // The identity fixed vectors (Plan 016 Stage 0/6) are read from the
    // committed fixture directory rather than embedded, so the pinned test
    // vectors and the frozen fixture documentation can never quietly diverge.
    const working_copy_sync_fixtures_options = b.addOptions();
    working_copy_sync_fixtures_options.addOption([]const u8, "dir", pathFromRoot(b, "fixtures/working_copy_sync"));

    // Source discovery owns the only filesystem access in the ingestion path.
    // It reads `core/model` for value vocabulary and nothing else from the core,
    // and nothing in the core reads it back.
    const source = b.addModule("semidx_source", .{
        .root_source_file = b.path("src/source/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "semidx_core", .module = core },
            .{ .name = "semidx_working_copy_sync_fixtures", .module = working_copy_sync_fixtures_options.createModule() },
        },
    });

    const core_tests = b.addTest(.{ .root_module = core });
    const run_core_tests = b.addRunArtifact(core_tests);
    const source_tests = b.addTest(.{ .root_module = source });
    const run_source_tests = b.addRunArtifact(source_tests);

    const core_test_step = b.step("test-core", "Run every lane that needs no parser: shared core and source ingestion");
    core_test_step.dependOn(&run_core_tests.step);
    core_test_step.dependOn(&run_source_tests.step);

    const test_step = b.step("test", "Run the full test lane");
    test_step.dependOn(&run_core_tests.step);
    test_step.dependOn(&run_source_tests.step);

    const deps = resolveParserDeps(b) orelse {
        const fail = b.addFail(
            \\tree-sitter parser dependencies were not found locally.
            \\
            \\The full build needs:
            \\  1. pinned grammar sources and translate-c: run ./scripts/setup-tree-sitter-grammars.sh
            \\     (override the location with -Dgrammars-dir=<path> or
            \\      SEMIDX_TREE_SITTER_GRAMMARS_DIR)
            \\  2. tree_sitter/api.h and libtree-sitter.a from one tree-sitter install prefix
            \\     (override the prefix with -Dtree-sitter-prefix=<path> or
            \\      SEMIDX_TREE_SITTER_PREFIX)
            \\
            \\`zig build test-core` still runs without parser dependencies.
        );
        b.default_step.dependOn(&fail.step);
        test_step.dependOn(&fail.step);
        return;
    };

    // The tree-sitter adapter is the only module that sees the C ABI.
    const tree_sitter = b.addModule("semidx_tree_sitter", .{
        .root_source_file = b.path("src/frontend/tree_sitter.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    addParserDeps(b, tree_sitter, deps, target, optimize);

    const frontends = b.addModule("semidx_frontends", .{
        .root_source_file = b.path("src/frontends/root.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{
            .{ .name = "semidx_core", .module = core },
            .{ .name = "semidx_tree_sitter", .module = tree_sitter },
        },
    });

    const semidx = b.addModule("semidx", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{
            .{ .name = "semidx_core", .module = core },
            .{ .name = "semidx_tree_sitter", .module = tree_sitter },
            .{ .name = "semidx_frontends", .module = frontends },
            .{ .name = "semidx_source", .module = source },
        },
    });

    const ts_tests = b.addTest(.{ .root_module = tree_sitter });
    const run_ts_tests = b.addRunArtifact(ts_tests);
    test_step.dependOn(&run_ts_tests.step);

    const frontend_tests = b.addTest(.{ .root_module = frontends });
    const run_frontend_tests = b.addRunArtifact(frontend_tests);
    test_step.dependOn(&run_frontend_tests.step);

    // Fixture and reconciliation tests read source from the repository, so the
    // fixture root is passed in rather than discovered from the cwd.
    const options = b.addOptions();
    options.addOption([]const u8, "fixtures_dir", pathFromRoot(b, "fixtures/vertical-slice"));

    const slice_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/vertical_slice_test.zig"),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
            .imports = &.{
                .{ .name = "semidx", .module = semidx },
                .{ .name = "semidx_core", .module = core },
                .{ .name = "build_options", .module = options.createModule() },
            },
        }),
    });
    const run_slice_tests = b.addRunArtifact(slice_tests);
    test_step.dependOn(&run_slice_tests.step);

    // Developer-only inspection command. It is not a public contract and no
    // test asserts against its output.
    const exe = b.addExecutable(.{
        .name = "semidx-dev",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
            .imports = &.{
                .{ .name = "semidx", .module = semidx },
                .{ .name = "semidx_core", .module = core },
            },
        }),
    });
    b.installArtifact(exe);

    const run_exe = b.addRunArtifact(exe);
    run_exe.step.dependOn(b.getInstallStep());
    run_exe.addPassthruArgs();
    const run_step = b.step("run", "Run the developer-only graph inspection command");
    run_step.dependOn(&run_exe.step);

    // Developer-only measurement command. Like `run` above it is not a lane:
    // `test`, `test-mcp`, `dogfood` and `preview-gate` do not depend on it, and
    // no test asserts against its output.
    const claim_sample = b.addExecutable(.{
        .name = "semidx-claim-sample",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/claim_sample.zig"),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
            .imports = &.{
                .{ .name = "semidx", .module = semidx },
                .{ .name = "semidx_core", .module = core },
            },
        }),
    });
    b.installArtifact(claim_sample);

    const run_claim_sample = b.addRunArtifact(claim_sample);
    run_claim_sample.step.dependOn(b.getInstallStep());
    run_claim_sample.addPassthruArgs();
    const claim_sample_step = b.step("claim-sample", "Sample definitions and classify their outgoing claims (pass --root <dir>)");
    claim_sample_step.dependOn(&run_claim_sample.step);

    // Developer-only measurement command, on the same terms as the two above.
    const designator_shape = b.addExecutable(.{
        .name = "semidx-designator-shape",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/designator_shape.zig"),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
            .imports = &.{
                .{ .name = "semidx", .module = semidx },
                .{ .name = "semidx_core", .module = core },
            },
        }),
    });
    b.installArtifact(designator_shape);

    const run_designator_shape = b.addRunArtifact(designator_shape);
    run_designator_shape.step.dependOn(b.getInstallStep());
    run_designator_shape.addPassthruArgs();
    const designator_shape_step = b.step("designator-shape", "Report what designators hold and how the designator index buckets them (pass --root <dir>)");
    designator_shape_step.dependOn(&run_designator_shape.step);

    // Developer-only measurement command, on the same terms as the three above.
    const java_coverage = b.addExecutable(.{
        .name = "semidx-java-coverage",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/java_coverage.zig"),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
            .imports = &.{
                .{ .name = "semidx", .module = semidx },
                .{ .name = "semidx_core", .module = core },
            },
        }),
    });
    b.installArtifact(java_coverage);

    const run_java_coverage = b.addRunArtifact(java_coverage);
    run_java_coverage.step.dependOn(b.getInstallStep());
    run_java_coverage.addPassthruArgs();
    const java_coverage_step = b.step("java-coverage", "Price the Java supertype guard and value-receiver families against the declared hierarchy (pass --root <dir>)");
    java_coverage_step.dependOn(&run_java_coverage.step);

    // The local MCP stdio preview. A consumer of published snapshots: it
    // imports the assembled index and nothing below it.
    const version_options = b.addOptions();
    version_options.addOption([]const u8, "product_version", manifest.version);
    // Without a repository root the dogfood tests in the MCP module skip; only
    // `zig build dogfood` sets one.
    const dogfood_failure_points = b.option(
        usize,
        "dogfood-failure-points",
        "How many allocations `zig build dogfood` fails, spread over one refresh of this repository (default 32)",
    ) orelse 32;
    const no_dogfood_options = b.addOptions();
    no_dogfood_options.addOption(?[]const u8, "repo_root", null);
    no_dogfood_options.addOption(usize, "failure_points", dogfood_failure_points);
    // Plan 015 Stage 3: the Jev adapter's fixture-driven tests read the
    // committed protocol fixtures from the repository rather than
    // `@embedFile`, since they live outside `src/mcp/`'s package path.
    const jev_fixtures_options = b.addOptions();
    jev_fixtures_options.addOption([]const u8, "dir", pathFromRoot(b, "fixtures/jev"));
    const mcp = b.addModule("semidx_mcp", .{
        .root_source_file = b.path("src/mcp/root.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{
            .{ .name = "semidx", .module = semidx },
            .{ .name = "semidx_version", .module = version_options.createModule() },
            .{ .name = "semidx_dogfood", .module = no_dogfood_options.createModule() },
            .{ .name = "semidx_jev_fixtures", .module = jev_fixtures_options.createModule() },
        },
    });
    // Developer-only evaluation command for Plan 030, on the same terms as the
    // measurement commands above: no lane depends on it.
    const method_eval = b.addExecutable(.{
        .name = "semidx-method-eval",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/method_candidate_eval.zig"),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
            .imports = &.{
                .{ .name = "semidx", .module = semidx },
                .{ .name = "semidx_mcp", .module = mcp },
            },
        }),
    });
    b.installArtifact(method_eval);

    const run_method_eval = b.addRunArtifact(method_eval);
    run_method_eval.step.dependOn(b.getInstallStep());
    run_method_eval.addPassthruArgs();
    const method_eval_step = b.step("method-eval", "Measure same-name navigation effort for Python methods (see src/method_candidate_eval.zig)");
    method_eval_step.dependOn(&run_method_eval.step);

    // Developer-only measurement command for Plan 032 Stage 3, on the same
    // terms: no lane depends on it.
    const call_path_measure = b.addExecutable(.{
        .name = "semidx-call-path-measure",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/call_path_measure.zig"),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
            .imports = &.{
                .{ .name = "semidx", .module = semidx },
                .{ .name = "semidx_mcp", .module = mcp },
            },
        }),
    });
    b.installArtifact(call_path_measure);

    const run_call_path_measure = b.addRunArtifact(call_path_measure);
    run_call_path_measure.step.dependOn(b.getInstallStep());
    run_call_path_measure.addPassthruArgs();
    const call_path_measure_step = b.step("call-path-measure", "Measure semidx_call_path under candidate budgets (see src/call_path_measure.zig)");
    call_path_measure_step.dependOn(&run_call_path_measure.step);

    const mcp_tests = b.addTest(.{ .root_module = mcp });
    const run_mcp_tests = b.addRunArtifact(mcp_tests);
    test_step.dependOn(&run_mcp_tests.step);

    const mcp_exe = b.addExecutable(.{
        .name = "semidx-mcp",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/mcp/main.zig"),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
            .imports = &.{
                .{ .name = "semidx_mcp", .module = mcp },
            },
        }),
    });
    b.installArtifact(mcp_exe);

    const run_mcp = b.addRunArtifact(mcp_exe);
    run_mcp.addPassthruArgs();
    const mcp_step = b.step("mcp", "Run the local MCP stdio preview server (pass --root <dir>)");
    mcp_step.dependOn(&run_mcp.step);

    // The smoke test drives the built executable as a subprocess, so it
    // observes the real stdout, stderr, and exit status.
    const smoke_options = b.addOptions();
    smoke_options.addOptionPath("mcp_exe", mcp_exe.getEmittedBin());
    smoke_options.addOption([]const u8, "fixtures_dir", pathFromRoot(b, "fixtures/vertical-slice"));
    smoke_options.addOption([]const u8, "product_version", manifest.version);
    const mcp_smoke = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/mcp_smoke_test.zig"),
            .target = target,
            .optimize = optimize,
            // The smoke test polls the child's exit with `waitpid` so that a
            // hung server cannot hang the test.
            .link_libc = true,
            .imports = &.{
                .{ .name = "build_options", .module = smoke_options.createModule() },
            },
        }),
    });
    const run_mcp_smoke = b.addRunArtifact(mcp_smoke);
    test_step.dependOn(&run_mcp_smoke.step);

    // The call-path stdio proof (Plan 032 Stage 4) over fixtures/call_path.
    const call_path_options = b.addOptions();
    call_path_options.addOptionPath("mcp_exe", mcp_exe.getEmittedBin());
    call_path_options.addOption([]const u8, "fixtures_dir", pathFromRoot(b, "fixtures/call_path"));
    const mcp_call_path = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/mcp_call_path_test.zig"),
            .target = target,
            .optimize = optimize,
            // The stdio client polls the child's exit with `waitpid`.
            .link_libc = true,
            .imports = &.{
                .{ .name = "build_options", .module = call_path_options.createModule() },
            },
        }),
    });
    const run_mcp_call_path = b.addRunArtifact(mcp_call_path);
    // The fixtures are read at run time.
    run_mcp_call_path.has_side_effects = true;
    test_step.dependOn(&run_mcp_call_path.step);

    const mcp_test_step = b.step("test-mcp", "Run the MCP preview's unit tests and stdio smoke and call-path tests");
    mcp_test_step.dependOn(&run_mcp_tests.step);
    mcp_test_step.dependOn(&run_mcp_smoke.step);
    mcp_test_step.dependOn(&run_mcp_call_path.step);

    // Dogfood proofs over this repository. Both work on a temporary copy of
    // the source units a scan of the repository finds; neither edits the
    // repository. Not part of `test`: they index the whole repository many
    // times over.
    const dogfood_step = b.step("dogfood", "Prove the MCP preview on a copy of this repository: the stdio habit loop and refresh failure recovery");

    const dogfood_options = b.addOptions();
    dogfood_options.addOption(?[]const u8, "repo_root", pathFromRoot(b, "."));
    dogfood_options.addOption(usize, "failure_points", dogfood_failure_points);
    const mcp_dogfood_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/mcp/root.zig"),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
            .imports = &.{
                .{ .name = "semidx", .module = semidx },
                .{ .name = "semidx_version", .module = version_options.createModule() },
                .{ .name = "semidx_dogfood", .module = dogfood_options.createModule() },
            },
        }),
        .filters = &.{"dogfood:"},
    });
    const run_mcp_dogfood_tests = b.addRunArtifact(mcp_dogfood_tests);
    // The repository is read at run time, so its contents are an input no
    // build cache knows about.
    run_mcp_dogfood_tests.has_side_effects = true;
    dogfood_step.dependOn(&run_mcp_dogfood_tests.step);

    const stdio_dogfood_options = b.addOptions();
    stdio_dogfood_options.addOptionPath("mcp_exe", mcp_exe.getEmittedBin());
    stdio_dogfood_options.addOption([]const u8, "repo_root", pathFromRoot(b, "."));
    stdio_dogfood_options.addOption([]const u8, "product_version", manifest.version);
    const stdio_dogfood = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/mcp_dogfood_test.zig"),
            .target = target,
            .optimize = optimize,
            // The stdio client polls the child's exit with `waitpid`.
            .link_libc = true,
            .imports = &.{
                .{ .name = "build_options", .module = stdio_dogfood_options.createModule() },
                .{ .name = "semidx_source", .module = source },
            },
        }),
    });
    const run_stdio_dogfood = b.addRunArtifact(stdio_dogfood);
    run_stdio_dogfood.has_side_effects = true;
    dogfood_step.dependOn(&run_stdio_dogfood.step);

    // The habit loop gate (docs/mcp/habit_loop_gate.md): the dogfood proofs
    // are its repository-copy profile, and the fixture profile runs the same
    // loop over a small controlled root copied from fixtures/vertical-slice.
    const gate_step = b.step("preview-gate", "Run the habit loop gate: the repository-copy and fixture profiles of the MCP preview");
    gate_step.dependOn(dogfood_step);

    const fixture_gate_options = b.addOptions();
    fixture_gate_options.addOptionPath("mcp_exe", mcp_exe.getEmittedBin());
    fixture_gate_options.addOption([]const u8, "fixtures_dir", pathFromRoot(b, "fixtures/vertical-slice"));
    fixture_gate_options.addOption([]const u8, "product_version", manifest.version);
    const fixture_gate = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/mcp_fixture_gate_test.zig"),
            .target = target,
            .optimize = optimize,
            // The stdio client polls the child's exit with `waitpid`.
            .link_libc = true,
            .imports = &.{
                .{ .name = "build_options", .module = fixture_gate_options.createModule() },
            },
        }),
    });
    const run_fixture_gate = b.addRunArtifact(fixture_gate);
    // The fixtures are read at run time.
    run_fixture_gate.has_side_effects = true;
    gate_step.dependOn(&run_fixture_gate.step);

    // The sync-trust profile (Plan 016 Stage 5): the ADR 014 regression
    // sequence end to end, over the nine-unit fixture Stage 0 froze.
    const sync_gate_options = b.addOptions();
    sync_gate_options.addOptionPath("mcp_exe", mcp_exe.getEmittedBin());
    sync_gate_options.addOption([]const u8, "fixtures_dir", pathFromRoot(b, "fixtures/working_copy_sync"));
    sync_gate_options.addOption([]const u8, "product_version", manifest.version);
    const sync_gate = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/mcp_sync_gate_test.zig"),
            .target = target,
            .optimize = optimize,
            // The stdio client polls the child's exit with `waitpid`.
            .link_libc = true,
            .imports = &.{
                .{ .name = "build_options", .module = sync_gate_options.createModule() },
            },
        }),
    });
    const run_sync_gate = b.addRunArtifact(sync_gate);
    // The fixtures are read at run time.
    run_sync_gate.has_side_effects = true;
    gate_step.dependOn(&run_sync_gate.step);
}

fn addParserDeps(
    b: *std.Build,
    module: *std.Build.Module,
    deps: ParserDeps,
    target: std.Build.ResolvedTarget,
    optimize: std.lang.Optimize,
) void {
    const archive = b.pathJoin(&.{ deps.runtime_prefix, tree_sitter_archive });
    module.addObjectFile(b.graph.cwdRelativePath(archive));
    module.addIncludePath(b.graph.cwdRelativePath(b.pathJoin(&.{ deps.runtime_prefix, "include" })));

    // Translate the exact header paired with the linked archive in ADR 002.
    const tool = b.pathJoin(&.{ deps.translator_prefix, "bin", "translate-c" });
    const translate = b.addRunFile(b.graph.cwdRelativePath(tool));
    translate.setName("translate tree-sitter api.h");
    const bindings = translate.addPrefixedOutputFileArg("-o=", "tree_sitter_c.zig");
    translate.addPrefixedDirectoryArg("--zig-lib=", .zig_lib);
    translate.addArgs(&.{ "-lc", "-fmodule-libs" });
    if (!target.query.isNative()) {
        const triple = target.query.zigTriple(b.allocator) catch @panic("OOM");
        const cpu = target.query.serializeCpuAlloc(b.allocator) catch @panic("OOM");
        translate.addArg(b.fmt("--target={s}", .{triple}));
        translate.addArg(b.fmt("-mcpu={s}", .{cpu}));
    }
    translate.addArgs(&.{ "--", "-resource-dir" });
    translate.addDirectoryArg(b.graph.cwdRelativePath(deps.translator_prefix));
    const header = b.pathJoin(&.{ deps.runtime_prefix, tree_sitter_header });
    translate.addFileArg(b.graph.cwdRelativePath(header));
    translate.addArgs(&.{ "-MD", "-MV", "-MF" });
    _ = translate.addDepFileOutputArg("tree_sitter_c.d");

    const c = b.createModule(.{ .root_source_file = bindings, .target = target, .optimize = optimize });
    for ([_][]const u8{ "c_builtins", "helpers" }) |name| {
        c.addImport(name, b.createModule(.{
            .root_source_file = b.graph.cwdRelativePath(b.pathJoin(&.{
                deps.translator_prefix, "lib", b.fmt("{s}.zig", .{name}),
            })),
            .target = target,
            .optimize = optimize,
        }));
    }
    module.addImport("tree_sitter_c", c);

    for (grammar_checkouts) |grammar| {
        const src_dir = b.pathJoin(&.{ deps.grammars_dir, grammar, "src" });
        module.addIncludePath(b.graph.cwdRelativePath(src_dir));
        module.addCSourceFile(.{
            .file = b.graph.cwdRelativePath(b.pathJoin(&.{ src_dir, "parser.c" })),
            .flags = &.{ "-std=c11", "-fno-sanitize=undefined" },
        });
        // A grammar whose lexing needs state the generated tables cannot hold
        // (Python's indentation) ships an external scanner beside its parser.
        // The pinned checkout decides whether one exists, not this list.
        const scanner = b.pathJoin(&.{ src_dir, "scanner.c" });
        if (fileExists(b, scanner)) {
            module.addCSourceFile(.{
                .file = b.graph.cwdRelativePath(scanner),
                .flags = &.{ "-std=c11", "-fno-sanitize=undefined" },
            });
        }
    }
}

fn resolveParserDeps(b: *std.Build) ?ParserDeps {
    const grammars_dir = b.option(
        []const u8,
        "grammars-dir",
        "Directory holding pinned tree-sitter grammar checkouts",
    ) orelse b.graph.environ_map.get("SEMIDX_TREE_SITTER_GRAMMARS_DIR") orelse
        pathFromRoot(b, ".tree-sitter-grammars");

    const configured_prefix = b.option(
        []const u8,
        "tree-sitter-prefix",
        "Install prefix of the tree-sitter runtime (expects include/ and lib/)",
    ) orelse b.graph.environ_map.get("SEMIDX_TREE_SITTER_PREFIX");

    for (grammar_checkouts) |grammar| {
        if (!fileExists(b, b.pathJoin(&.{ grammars_dir, grammar, "src", "parser.c" }))) return null;
    }

    const translator_prefix = b.pathJoin(&.{
        grammars_dir, ".translate-c", manifest.minimum_zig_version, translate_c_revision,
    });
    for ([_][]const u8{ "bin/translate-c", "lib/c_builtins.zig", "lib/helpers.zig", "include/stdint.h" }) |file| {
        if (!fileExists(b, b.pathJoin(&.{ translator_prefix, file }))) return null;
    }

    const candidates: []const []const u8 = if (configured_prefix) |prefix|
        &.{prefix}
    else
        &.{ "/opt/homebrew/opt/tree-sitter", "/opt/homebrew", "/usr/local", "/usr" };

    for (candidates) |prefix| {
        const header = b.pathJoin(&.{ prefix, tree_sitter_header });
        const lib = b.pathJoin(&.{ prefix, tree_sitter_archive });
        if (fileExists(b, header) and fileExists(b, lib)) {
            return .{
                .grammars_dir = grammars_dir,
                .runtime_prefix = prefix,
                .translator_prefix = translator_prefix,
            };
        }
    }

    return null;
}

fn pathFromRoot(b: *std.Build, path: []const u8) []const u8 {
    return b.root.joinString(b.allocator, path) catch @panic("OOM");
}

fn fileExists(b: *std.Build, path: []const u8) bool {
    const cwd = std.Io.Dir.cwd();
    if (cwd.access(b.graph.io, path, .{})) |_| {
        b.dependOnFileMetadata(b.graph.cwdRelativePath(path));
        return true;
    } else |_| {
        // Zig 0.17 cannot cache metadata for an absent file. Its existing
        // parent still lets configuration notice a newly installed input.
        const parent = std.Io.Dir.path.dirname(path) orelse ".";
        if (cwd.access(b.graph.io, parent, .{})) |_| {
            b.dependOnDirectoryMetadata(b.graph.cwdRelativePath(parent));
        } else |_| {
            b.graph.poisonCache();
        }
        return false;
    }
}
