//! Test harness phase 5 (PLAN.md): run the official kdl-org test suite
//! (vendored at tests/upstream/test_cases) through the `canonical` emitter,
//! preserve round-trips (idempotent + semantically invariant), and parser fuzzing.
const std = @import("std");
const kdl = @import("kdl");
const build_options = @import("build_options");

const test_cases_dir = build_options.test_cases_dir;
const v1_test_cases_dir = build_options.v1_test_cases_dir;
const Dir = std.Io.Dir;

/// INTENTIONAL normalization difference from upstream expected_kdl (the suite
/// labels itself "NOT AUTHORITATIVE", see tests/upstream/README.md). We do not
/// retain number lexemes (PLAN.md section 2), so two lexemes with the same f64
/// value render identically; the suite expects different output depending on `.0`.
const overrides = std.StaticStringMap([]const u8).initComptime(.{
    // input `1e10`: the suite expects "1E+10"; we render "1.0E+10" like `1.0e10`.
    .{ "no_decimal_exponent.kdl", "node 1.0E+10\n" },
});

// The frozen v1 suite predates the final grammar and marks `1.0_2` invalid,
// while spec_v1.md's `integer := digit (digit | '_')*` makes it valid.
const v1_validity_overrides = std.StaticStringMap(bool).initComptime(.{
    .{ "underscore_in_fraction.kdl", true },
});

fn openCases(io: std.Io, comptime sub: []const u8) !Dir {
    return Dir.cwd().openDir(io, test_cases_dir ++ "/" ++ sub, .{ .iterate = true });
}

fn openV1Cases(io: std.Io, comptime sub: []const u8) !Dir {
    return Dir.cwd().openDir(io, v1_test_cases_dir ++ "/" ++ sub, .{ .iterate = true });
}

test "upstream v1: forced parser accepts valid cases and rejects invalid cases" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var input_dir = try openV1Cases(io, "input");
    defer input_dir.close(io);
    var expected_dir = try openV1Cases(io, "expected_kdl");
    defer expected_dir.close(io);

    var it = input_dir.iterate();
    var valid: usize = 0;
    var invalid: usize = 0;
    var failed: usize = 0;
    while (try it.next(io)) |entry| {
        if (entry.kind != .file) continue;
        const suite_should_parse = if (expected_dir.statFile(io, entry.name, .{})) |_| true else |err| switch (err) {
            error.FileNotFound => false,
            else => return err,
        };
        const should_parse = v1_validity_overrides.get(entry.name) orelse suite_should_parse;
        const src = try input_dir.readFileAlloc(io, entry.name, gpa, .unlimited);
        defer gpa.free(src);
        if (kdl.parseFromSlice(gpa, src, .{ .version = .v1 })) |doc_const| {
            var doc = doc_const;
            defer doc.deinit();
            if (!should_parse) {
                std.debug.print("v1 {s}: invalid fixture was accepted\n", .{entry.name});
                failed += 1;
            } else {
                valid += 1;
                if (doc.version != .v1) failed += 1;
            }
        } else |err| {
            if (should_parse) {
                std.debug.print("v1 {s}: valid fixture failed with {s}\n", .{ entry.name, @errorName(err) });
                failed += 1;
            } else invalid += 1;
        }
    }
    try std.testing.expect(valid >= 130);
    try std.testing.expect(invalid >= 20);
    try std.testing.expectEqual(@as(usize, 0), failed);
}

test "upstream v1: canonical output matches expected fixtures" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var input_dir = try openV1Cases(io, "input");
    defer input_dir.close(io);
    var expected_dir = try openV1Cases(io, "expected_kdl");
    defer expected_dir.close(io);
    var it = expected_dir.iterate();
    var checked: usize = 0;
    var failed: usize = 0;
    while (try it.next(io)) |entry| {
        if (entry.kind != .file) continue;
        const src = try input_dir.readFileAlloc(io, entry.name, gpa, .unlimited);
        defer gpa.free(src);
        var doc = try kdl.parseFromSlice(gpa, src, .{ .version = .v1 });
        defer doc.deinit();
        const got = try doc.formatAlloc(gpa, .{ .mode = .canonical });
        defer gpa.free(got);
        const expected = try expected_dir.readFileAlloc(io, entry.name, gpa, .unlimited);
        defer gpa.free(expected);
        if (!std.mem.eql(u8, got, expected)) {
            std.debug.print("v1 {s}: canonical mismatch\n--- expected ---\n{s}--- got ---\n{s}---\n", .{
                entry.name, expected, got,
            });
            failed += 1;
        }
        checked += 1;
    }
    try std.testing.expect(checked >= 130);
    try std.testing.expectEqual(@as(usize, 0), failed);
}

test "upstream: valid input produces canonical output matching expected_kdl" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var input_dir = try openCases(io, "input");
    defer input_dir.close(io);
    var expected_dir = try openCases(io, "expected_kdl");
    defer expected_dir.close(io);

    var it = input_dir.iterate();
    var checked: usize = 0;
    var failed: usize = 0;
    while (try it.next(io)) |entry| {
        if (entry.kind != .file) continue;
        if (std.mem.endsWith(u8, entry.name, "_fail.kdl")) continue;
        const src = try input_dir.readFileAlloc(io, entry.name, gpa, .unlimited);
        defer gpa.free(src);

        var diag: kdl.Diagnostics = .{};
        var doc = kdl.parseFromSlice(gpa, src, .{ .version = .v2, .diagnostics = &diag }) catch |err| {
            std.debug.print("{s}: parse thất bại {s}: {s} (dòng {d} cột {d})\n", .{
                entry.name, @errorName(err), diag.message, diag.line, diag.column,
            });
            failed += 1;
            continue;
        };
        defer doc.deinit();

        const got = try doc.formatAlloc(gpa, .{ .mode = .canonical });
        defer gpa.free(got);
        const expected = if (overrides.get(entry.name)) |o|
            try gpa.dupe(u8, o)
        else
            try expected_dir.readFileAlloc(io, entry.name, gpa, .unlimited);
        defer gpa.free(expected);

        if (!std.mem.eql(u8, got, expected)) {
            std.debug.print("{s}:\n--- expected ---\n{s}--- got ---\n{s}---\n", .{
                entry.name, expected, got,
            });
            failed += 1;
        }
        checked += 1;
    }
    // Guard: the suite must actually run (243 valid cases when vendored).
    try std.testing.expect(checked >= 240);
    try std.testing.expectEqual(@as(usize, 0), failed);
}

test "upstream: *_fail input is rejected" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var input_dir = try openCases(io, "input");
    defer input_dir.close(io);

    var it = input_dir.iterate();
    var checked: usize = 0;
    var failed: usize = 0;
    while (try it.next(io)) |entry| {
        if (entry.kind != .file) continue;
        if (!std.mem.endsWith(u8, entry.name, "_fail.kdl")) continue;
        const src = try input_dir.readFileAlloc(io, entry.name, gpa, .unlimited);
        defer gpa.free(src);
        if (kdl.parseFromSlice(gpa, src, .{ .version = .v2 })) |doc_const| {
            var doc = doc_const;
            doc.deinit();
            std.debug.print("{s}: lẽ ra phải bị từ chối\n", .{entry.name});
            failed += 1;
        } else |_| {}
        checked += 1;
    }
    try std.testing.expect(checked >= 90);
    try std.testing.expectEqual(@as(usize, 0), failed);
}

// ── DOM comparison (PLAN phase 5: parse → format → parse must yield equal DOMs).
// Ignore trivia (preserve normalizes it by design); compare styles by TAG because
// the raw hash payload may increase when required by the content.

fn eqDoc(a: *const kdl.Document, b: *const kdl.Document) bool {
    return a.version == b.version and eqNodes(a.nodes.items, b.nodes.items);
}

fn eqNodes(a: []const kdl.Node, b: []const kdl.Node) bool {
    if (a.len != b.len) return false;
    for (a, b) |*x, *y| if (!eqNode(x, y)) return false;
    return true;
}

fn eqNode(a: *const kdl.Node, b: *const kdl.Node) bool {
    if (!eqOptString(a.extras().type_annotation, b.extras().type_annotation)) return false;
    if (!eqString(a.name, b.name)) return false;
    if (a.entries.items.len != b.entries.items.len) return false;
    for (a.entries.items, b.entries.items) |*x, *y| {
        if (!eqOptString(x.key, y.key)) return false;
        if (!eqOptString(x.extras().type_annotation, y.extras().type_annotation)) return false;
        if (!eqValue(x.value, y.value)) return false;
    }
    if ((a.children == null) != (b.children == null)) return false;
    if (a.children) |ac| return eqNodes(ac.nodes.items, b.children.?.nodes.items);
    return true;
}

fn eqString(a: kdl.String, b: kdl.String) bool {
    return std.mem.eql(u8, a.value, b.value) and
        std.meta.activeTag(a.style) == std.meta.activeTag(b.style);
}

fn eqOptString(a: ?kdl.String, b: ?kdl.String) bool {
    if ((a == null) != (b == null)) return false;
    return a == null or eqString(a.?, b.?);
}

fn eqValue(a: kdl.Value, b: kdl.Value) bool {
    if (std.meta.activeTag(a) != std.meta.activeTag(b)) return false;
    return switch (a) {
        .string => |s| eqString(s, b.string),
        .integer => |i| i.value == b.integer.value and i.radix == b.integer.radix,
        .float => |f| f.value == b.float.value or
            (std.math.isNan(f.value) and std.math.isNan(b.float.value)),
        .big => |g| std.mem.eql(u8, g.text, b.big.text) and g.kind == b.big.kind,
        .boolean => |v| v == b.boolean,
        .null => true,
    };
}

test "upstream v1: preserve roundtrip retains semantics and is idempotent" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var input_dir = try openV1Cases(io, "input");
    defer input_dir.close(io);
    var expected_dir = try openV1Cases(io, "expected_kdl");
    defer expected_dir.close(io);
    var it = expected_dir.iterate();
    var checked: usize = 0;
    while (try it.next(io)) |entry| {
        if (entry.kind != .file) continue;
        const src = try input_dir.readFileAlloc(io, entry.name, gpa, .unlimited);
        defer gpa.free(src);
        var doc = try kdl.parseFromSlice(gpa, src, .{ .version = .v1 });
        defer doc.deinit();
        const out1 = try doc.formatAlloc(gpa, .{});
        defer gpa.free(out1);
        var doc2 = try kdl.parseFromSlice(gpa, out1, .{ .version = .v1 });
        defer doc2.deinit();
        const out2 = try doc2.formatAlloc(gpa, .{});
        defer gpa.free(out2);
        if (!std.mem.eql(u8, out1, out2) or !eqDoc(&doc, &doc2)) {
            std.debug.print("v1 {s}: preserve round-trip changed output or semantics (eq={})\n--- out1 ---\n{s}--- out2 ---\n{s}---\n", .{
                entry.name, eqDoc(&doc, &doc2), out1, out2,
            });
            return error.TestUnexpectedResult;
        }
        checked += 1;
    }
    try std.testing.expect(checked >= 130);
}

test "upstream: preserve roundtrip is idempotent and canonical output is stable" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var input_dir = try openCases(io, "input");
    defer input_dir.close(io);

    var it = input_dir.iterate();
    var failed: usize = 0;
    while (try it.next(io)) |entry| {
        if (entry.kind != .file) continue;
        if (std.mem.endsWith(u8, entry.name, "_fail.kdl")) continue;
        const src = try input_dir.readFileAlloc(io, entry.name, gpa, .unlimited);
        defer gpa.free(src);

        var doc = kdl.parseFromSlice(gpa, src, .{ .version = .v2 }) catch continue; // failure cases have separate tests
        defer doc.deinit();
        const out1 = try doc.formatAlloc(gpa, .{});
        defer gpa.free(out1);

        var diag: kdl.Diagnostics = .{};
        var doc2 = kdl.parseFromSlice(gpa, out1, .{ .version = .v2, .diagnostics = &diag }) catch |err| {
            std.debug.print("{s}: output preserve không parse lại được ({s}: {s} dòng {d} cột {d}):\n{s}---\n", .{
                entry.name, @errorName(err), diag.message, diag.line, diag.column, out1,
            });
            failed += 1;
            continue;
        };
        defer doc2.deinit();

        const out2 = try doc2.formatAlloc(gpa, .{});
        defer gpa.free(out2);
        if (!std.mem.eql(u8, out1, out2)) {
            std.debug.print("{s}: preserve không idempotent:\n--- lần 1 ---\n{s}--- lần 2 ---\n{s}---\n", .{
                entry.name, out1, out2,
            });
            failed += 1;
            continue;
        }

        if (!eqDoc(&doc, &doc2)) {
            std.debug.print("{s}: DOM đổi sau round-trip preserve\n", .{entry.name});
            failed += 1;
            continue;
        }

        const c1 = try doc.formatAlloc(gpa, .{ .mode = .canonical });
        defer gpa.free(c1);
        const c2 = try doc2.formatAlloc(gpa, .{ .mode = .canonical });
        defer gpa.free(c2);
        if (!std.mem.eql(u8, c1, c2)) {
            std.debug.print("{s}: preserve làm đổi ngữ nghĩa:\n--- gốc ---\n{s}--- sau round-trip ---\n{s}---\n", .{
                entry.name, c1, c2,
            });
            failed += 1;
        }
    }
    try std.testing.expectEqual(@as(usize, 0), failed);
}

fn fuzzParseMode(gpa: std.mem.Allocator, input: []const u8, options: kdl.Parser.ParseOptions) !void {
    var doc = kdl.parseFromSlice(gpa, input, options) catch return;
    defer doc.deinit();
    const out1 = doc.formatAlloc(gpa, .{}) catch |err| switch (err) {
        error.UnrepresentableValue => return,
        error.OutOfMemory => return error.OutOfMemory,
    };
    defer gpa.free(out1);
    const forced: kdl.ParseOptions = .{ .version = switch (doc.version) {
        .v1 => .v1,
        .v2 => .v2,
    } };
    var doc2 = try kdl.parseFromSlice(gpa, out1, forced);
    defer doc2.deinit();
    const out2 = try doc2.formatAlloc(gpa, .{});
    defer gpa.free(out2);
    try std.testing.expectEqualStrings(out1, out2);
}

fn fuzzOne(_: void, smith: *std.testing.Smith) anyerror!void {
    const gpa = std.testing.allocator;
    var buf: [4096]u8 = undefined;
    const input = buf[0..smith.sliceWithHash(&buf, 0x6b646c00)];
    try fuzzParseMode(gpa, input, .{ .version = .v2 });
    try fuzzParseMode(gpa, input, .{ .version = .v1 });
    try fuzzParseMode(gpa, input, .{});
}

test "fuzz: parsing does not crash or leak and emitter output can be parsed again" {
    try std.testing.fuzz({}, fuzzOne, .{});
}
