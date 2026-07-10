//! CLI `kdl`: validate, format, và select các node subtree trong KDL.
const std = @import("std");
const kdl = @import("kdl");
const from_json = @import("from_json.zig");

test {
    _ = from_json;
}

const usage =
    \\Usage:
    \\  kdl check <file|->      validate syntax; errors are printed to stderr as
    \\                          file:line:column with exit code 1
    \\  kdl fmt <file>          format (preserving comments) to stdout
    \\  kdl fmt --write <file>  format and overwrite the file
    \\  kdl fmt --stdin         read stdin and format to stdout
    \\  kdl fmt --to-v2 <file>  migrate the document to KDL v2 syntax
    \\  kdl fmt --canonical <file>
    \\                          remove comments/trivia and render canonically
    \\  kdl query <selector> <file>
    \\                          select and output nodes matching the selector
    \\  kdl query --stdin <selector>
    \\  kdl query --canonical <selector> <file>
    \\  kdl query --with-ancestors <selector> <file>
    \\  kdl from-json <file|->  render a JSON node tree (array of
    \\                          {name,args,props,children}) as canonical KDL
    \\  kdl from-json --version <1|2> <file|->
    \\                          pick the output syntax version (default 2)
    \\
;

pub fn main(init: std.process.Init) !u8 {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len < 2) {
        std.debug.print("{s}", .{usage});
        return 2;
    }
    const cmd = args[1];
    if (std.mem.eql(u8, cmd, "check")) return cmdCheck(init, args[2..]);
    if (std.mem.eql(u8, cmd, "fmt")) return cmdFmt(init, args[2..]);
    if (std.mem.eql(u8, cmd, "query")) return cmdQuery(init, args[2..]);
    if (std.mem.eql(u8, cmd, "from-json")) return cmdFromJson(init, args[2..]);
    std.debug.print("kdl: unknown command: {s}\n\n{s}", .{ cmd, usage });
    return 2;
}

fn cmdQuery(init: std.process.Init, args: []const [:0]const u8) !u8 {
    var use_stdin = false;
    var canonical = false;
    var with_ancestors = false;
    var selector: ?[]const u8 = null;
    var path: ?[:0]const u8 = null;
    for (args) |arg| {
        if (std.mem.eql(u8, arg, "--stdin")) {
            use_stdin = true;
        } else if (std.mem.eql(u8, arg, "--canonical")) {
            canonical = true;
        } else if (std.mem.eql(u8, arg, "--with-ancestors")) {
            with_ancestors = true;
        } else if (!std.mem.startsWith(u8, arg, "--") and selector == null) {
            selector = arg;
        } else if (!std.mem.startsWith(u8, arg, "--") and path == null) {
            path = arg;
        } else {
            std.debug.print("{s}", .{usage});
            return 2;
        }
    }
    if (selector == null or use_stdin == (path != null)) {
        std.debug.print("{s}", .{usage});
        return 2;
    }

    var query = kdl.Query.compile(init.gpa, selector.?) catch |err| switch (err) {
        error.InvalidQuery => {
            std.debug.print("kdl query: invalid selector: {s}\n", .{selector.?});
            return 2;
        },
        error.OutOfMemory => return error.OutOfMemory,
    };
    defer query.deinit();

    const input: [:0]const u8 = if (use_stdin) "-" else path.?;
    const source = readInput(init, input) catch |err| return inputError(input, err);
    defer init.gpa.free(source);
    var doc = parseReporting(init.gpa, source, displayName(input)) catch return 1;
    defer doc.deinit();
    var result = try query.execute(init.gpa, &doc);
    defer result.deinit();

    var buf: [4096]u8 = undefined;
    var stdout = std.Io.File.stdout().writer(init.io, &buf);
    try kdl.Emitter.emitSelection(
        &doc,
        &stdout.interface,
        .{ .mode = if (canonical) .canonical else .preserve },
        &result,
        with_ancestors,
    );
    try stdout.interface.flush();
    return 0;
}

fn cmdCheck(init: std.process.Init, args: []const [:0]const u8) !u8 {
    if (args.len != 1) {
        std.debug.print("{s}", .{usage});
        return 2;
    }
    const path = args[0];
    const source = readInput(init, path) catch |err| return inputError(path, err);
    defer init.gpa.free(source);

    var doc = parseReporting(init.gpa, source, displayName(path)) catch return 1;
    doc.deinit();
    return 0;
}

fn cmdFmt(init: std.process.Init, args: []const [:0]const u8) !u8 {
    var write_back = false;
    var use_stdin = false;
    var to_v2 = false;
    var canonical = false;
    var path: ?[:0]const u8 = null;
    for (args) |arg| {
        if (std.mem.eql(u8, arg, "--write")) {
            write_back = true;
        } else if (std.mem.eql(u8, arg, "--stdin")) {
            use_stdin = true;
        } else if (std.mem.eql(u8, arg, "--to-v2")) {
            to_v2 = true;
        } else if (std.mem.eql(u8, arg, "--canonical")) {
            canonical = true;
        } else if (path == null and !std.mem.startsWith(u8, arg, "--")) {
            path = arg;
        } else {
            std.debug.print("{s}", .{usage});
            return 2;
        }
    }
    // --stdin thì không nhận file hay overwrite gì cả; còn lại bắt buộc phải có file.
    if (use_stdin == (path != null) or (use_stdin and write_back)) {
        std.debug.print("{s}", .{usage});
        return 2;
    }

    const input: [:0]const u8 = if (use_stdin) "-" else path.?;
    const source = readInput(init, input) catch |err| return inputError(input, err);
    defer init.gpa.free(source);

    var doc = parseReporting(init.gpa, source, displayName(input)) catch return 1;
    defer doc.deinit();
    if (to_v2) doc.version = .v2;
    const out = try doc.formatAlloc(init.gpa, .{
        .mode = if (canonical) .canonical else .preserve,
    });
    defer init.gpa.free(out);

    if (write_back) {
        std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = path.?, .data = out }) catch |err| {
            std.debug.print("kdl: could not write {s}: {t}\n", .{ path.?, err });
            return 1;
        };
        return 0;
    }

    var buf: [4096]u8 = undefined;
    var stdout = std.Io.File.stdout().writer(init.io, &buf);
    try stdout.interface.writeAll(out);
    try stdout.interface.flush();
    return 0;
}

fn cmdFromJson(init: std.process.Init, args: []const [:0]const u8) !u8 {
    var version: kdl.Version = .v2;
    var path: ?[:0]const u8 = null;
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const arg = args[i];
        if (std.mem.eql(u8, arg, "--version")) {
            i += 1;
            if (i == args.len) {
                std.debug.print("{s}", .{usage});
                return 2;
            }
            if (std.mem.eql(u8, args[i], "1")) {
                version = .v1;
            } else if (std.mem.eql(u8, args[i], "2")) {
                version = .v2;
            } else {
                std.debug.print("kdl from-json: unsupported KDL version: {s}\n", .{args[i]});
                return 2;
            }
        } else if (path == null and (std.mem.eql(u8, arg, "-") or !std.mem.startsWith(u8, arg, "--"))) {
            path = arg;
        } else {
            std.debug.print("{s}", .{usage});
            return 2;
        }
    }
    if (path == null) {
        std.debug.print("{s}", .{usage});
        return 2;
    }

    const source = readInput(init, path.?) catch |err| return inputError(path.?, err);
    defer init.gpa.free(source);

    var diag: from_json.Diagnostics = .{};
    var doc = from_json.documentFromSlice(init.gpa, source, version, &diag) catch |err| switch (err) {
        error.InvalidIr => {
            std.debug.print("kdl from-json: {s}: {s}\n", .{ displayName(path.?), diag.message });
            return 1;
        },
        error.OutOfMemory => return error.OutOfMemory,
    };
    defer doc.deinit();

    const out = doc.formatAlloc(init.gpa, .{ .mode = .canonical }) catch |err| switch (err) {
        // JSON không biểu diễn được inf/nan nên nhánh này không xảy ra từ IR
        // hợp lệ, nhưng vẫn báo lỗi tử tế thay vì crash.
        error.UnrepresentableValue => {
            std.debug.print("kdl from-json: value not representable in KDL v1\n", .{});
            return 1;
        },
        error.OutOfMemory => return error.OutOfMemory,
    };
    defer init.gpa.free(out);

    var buf: [4096]u8 = undefined;
    var stdout = std.Io.File.stdout().writer(init.io, &buf);
    try stdout.interface.writeAll(out);
    try stdout.interface.flush();
    return 0;
}

fn readInput(init: std.process.Init, path: []const u8) ![]u8 {
    if (std.mem.eql(u8, path, "-")) {
        var buf: [4096]u8 = undefined;
        var stdin = std.Io.File.stdin().reader(init.io, &buf);
        return stdin.interface.allocRemaining(init.gpa, .unlimited);
    }
    return std.Io.Dir.cwd().readFileAlloc(init.io, path, init.gpa, .unlimited);
}

fn displayName(path: []const u8) []const u8 {
    return if (std.mem.eql(u8, path, "-")) "<stdin>" else path;
}

fn inputError(path: []const u8, err: anyerror) u8 {
    std.debug.print("kdl: could not read {s}: {t}\n", .{ displayName(path), err });
    return 1;
}

fn parseReporting(gpa: std.mem.Allocator, source: []const u8, name: []const u8) !kdl.Document {
    var diag: kdl.Diagnostics = .{};
    return kdl.parseFromSlice(gpa, source, .{ .diagnostics = &diag }) catch |err| {
        switch (err) {
            error.SyntaxError, error.InvalidUtf8 => std.debug.print(
                "{s}:{d}:{d}: error: {s}\n",
                .{ name, diag.line, diag.column, diag.message },
            ),
            else => {},
        }
        return err;
    };
}
