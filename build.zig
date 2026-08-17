const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{ .preferred_optimize_mode = .ReleaseFast });
    const test_filters = b.option(
        []const []const u8,
        "test-filter",
        "Skip tests that do not match any filter",
    ) orelse &[0][]const u8{};

    const mod = b.addModule("kdl", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
    });

    // CLI `kdl check` / `kdl fmt`.
    const exe = b.addExecutable(.{
        .name = "kdl",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "kdl", .module = mod },
            },
        }),
    });
    b.installArtifact(exe);

    const run_step = b.step("run", "Run the kdl CLI");
    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    if (b.args) |args| run_cmd.addArgs(args);
    run_step.dependOn(&run_cmd.step);

    // Unit tests alongside the code (root.zig pulls in all of src/) + CLI tests.
    const mod_tests = b.addTest(.{ .root_module = mod, .filters = test_filters });
    const exe_tests = b.addTest(.{ .root_module = exe.root_module, .filters = test_filters });

    // Harness phase 5: suite upstream (mode canonical) + round-trip + fuzz.
    // Pass the test-case path through build options because the cwd when tests
    // run is not guaranteed to be the repository root.
    const harness_options = b.addOptions();
    harness_options.addOption([]const u8, "test_cases_dir", b.pathFromRoot("tests/upstream/test_cases"));
    harness_options.addOption([]const u8, "v1_test_cases_dir", b.pathFromRoot("tests/upstream_v1"));
    const harness_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/harness.zig"),
            .target = target,
            .imports = &.{
                .{ .name = "kdl", .module = mod },
                .{ .name = "build_options", .module = harness_options.createModule() },
            },
        }),
        .filters = test_filters,
    });

    const test_step = b.step("test", "Run tests");
    test_step.dependOn(&b.addRunArtifact(mod_tests).step);
    test_step.dependOn(&b.addRunArtifact(exe_tests).step);
    test_step.dependOn(&b.addRunArtifact(harness_tests).step);
}
