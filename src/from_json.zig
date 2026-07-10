//! `kdl from-json`: dựng Document từ JSON IR rồi để CLI emit canonical.
//!
//! IR là mảng node, mỗi node là object với các key tùy chọn ngoài `name`:
//!
//!     [{ "name": "server",
//!        "args": ["web-01"],
//!        "props": { "port": 8080 },
//!        "children": [ ... node lồng nhau ... ] }]
//!
//! `"children"` có mặt nghĩa là node CÓ block, kể cả khi mảng rỗng: `[]` cho ra
//! `a {}`, còn thiếu hẳn field cho ra `a`. KDL phân biệt hai dạng này (niri đọc
//! `default-column-width {}` khác `default-column-width`), nên IR cũng phải.
//!
//! IR là hợp đồng giữa generator bên ngoài (ví dụ nix/formats.nix) và CLI.
//! Mọi convention "cấu trúc người dùng → node" nằm ở phía generator; file này
//! chỉ deserialize trung thành và validate hình dạng làm lưới an toàn cuối.
const std = @import("std");
const kdl = @import("kdl");
const Allocator = std.mem.Allocator;

pub const Error = error{ InvalidIr, OutOfMemory };

pub const Diagnostics = struct {
    /// `<json path>: <mô tả>` (ví dụ `$[2].children[0].args[1]: expected
    /// scalar`) trỏ vào `buf`, chỉ valid khi documentFromSlice trả về
    /// error.InvalidIr.
    message: []const u8 = "",
    buf: [512]u8 = undefined,
};

/// Parse JSON IR thành Document với version đích. Caller sở hữu Document
/// (deinit khi xong); `diag` (tùy chọn) nhận mô tả lỗi khi InvalidIr.
pub fn documentFromSlice(
    gpa: Allocator,
    json_text: []const u8,
    version: kdl.Version,
    diag: ?*Diagnostics,
) Error!kdl.Document {
    const parsed = std.json.parseFromSlice(std.json.Value, gpa, json_text, .{}) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => {
            if (diag) |d| setMessage(d, "invalid JSON: {t}", .{err});
            return error.InvalidIr;
        },
    };
    defer parsed.deinit();

    var doc: kdl.Document = .init(gpa);
    errdefer doc.deinit();
    doc.version = version;

    var b: Builder = .{ .gpa = gpa, .doc = &doc, .diag = diag };
    defer b.path.deinit(gpa);
    try b.path.appendSlice(gpa, "$");
    try b.nodeList(null, parsed.value);
    return doc;
}

fn setMessage(d: *Diagnostics, comptime fmt: []const u8, args: anytype) void {
    var w: std.Io.Writer = .fixed(&d.buf);
    w.print(fmt, args) catch {}; // hết chỗ thì message bị cắt, vẫn dùng được
    d.message = w.buffered();
}

const Builder = struct {
    gpa: Allocator,
    doc: *kdl.Document,
    diag: ?*Diagnostics,
    /// JSON path tới vị trí đang xét, ví dụ `$[2].children[0]`.
    path: std.ArrayList(u8) = .empty,

    fn fail(b: *Builder, comptime fmt: []const u8, args: anytype) Error {
        if (b.diag) |d| setMessage(d, "{s}: " ++ fmt, .{b.path.items} ++ args);
        return error.InvalidIr;
    }

    fn pushSegment(b: *Builder, comptime fmt: []const u8, args: anytype) Allocator.Error!usize {
        const old_len = b.path.items.len;
        var seg_buf: [64]u8 = undefined;
        const seg = std.fmt.bufPrint(&seg_buf, fmt, args) catch unreachable;
        try b.path.appendSlice(b.gpa, seg);
        return old_len;
    }

    fn nodeList(b: *Builder, parent: ?*kdl.Node, v: std.json.Value) Error!void {
        const items = switch (v) {
            .array => |a| a.items,
            else => return b.fail("expected an array of nodes", .{}),
        };
        for (items, 0..) |item, i| {
            const mark = try b.pushSegment("[{d}]", .{i});
            defer b.path.shrinkRetainingCapacity(mark);
            try b.node(parent, item);
        }
    }

    fn node(b: *Builder, parent: ?*kdl.Node, v: std.json.Value) Error!void {
        const obj = switch (v) {
            .object => |o| o,
            else => return b.fail("expected a node object", .{}),
        };
        for (obj.keys()) |key| {
            if (!std.mem.eql(u8, key, "name") and !std.mem.eql(u8, key, "args") and
                !std.mem.eql(u8, key, "props") and !std.mem.eql(u8, key, "children"))
                return b.fail("unknown node key \"{s}\"", .{key});
        }
        const name = switch (obj.get("name") orelse return b.fail("missing \"name\"", .{})) {
            .string => |s| s,
            else => return b.fail("\"name\" must be a string", .{}),
        };
        // Con trỏ từ appendNode chỉ sống đến mutation kế tiếp trên cùng list,
        // nên tra node theo `list.items[index]` tại mỗi chỗ dùng thay vì giữ
        // pointer qua các lần append.
        _ = try b.doc.appendNode(parent, name);
        const list = if (parent) |p| &p.children.?.nodes else &b.doc.nodes;
        const index = list.items.len - 1;

        if (obj.get("args")) |args_v| {
            const args = switch (args_v) {
                .array => |a| a.items,
                else => return b.fail("\"args\" must be an array", .{}),
            };
            for (args, 0..) |arg_v, i| {
                const mark = try b.pushSegment(".args[{d}]", .{i});
                defer b.path.shrinkRetainingCapacity(mark);
                try b.doc.appendArg(&list.items[index], try b.scalar(arg_v));
            }
        }
        if (obj.get("props")) |props_v| {
            const props = switch (props_v) {
                .object => |o| o,
                else => return b.fail("\"props\" must be an object", .{}),
            };
            var it = props.iterator();
            while (it.next()) |entry| {
                const mark = try b.pushSegment(".props.{s}", .{entry.key_ptr.*});
                defer b.path.shrinkRetainingCapacity(mark);
                try b.doc.setProp(&list.items[index], entry.key_ptr.*, try b.scalar(entry.value_ptr.*));
            }
        }
        if (obj.get("children")) |children_v| {
            const mark = try b.pushSegment(".children", .{});
            defer b.path.shrinkRetainingCapacity(mark);
            // appendNode chỉ tạo block khi có node con, nên block rỗng phải tạo
            // ở đây: field có mặt là đủ để node mang `{}`.
            if (list.items[index].children == null) list.items[index].children = .{};
            try b.nodeList(&list.items[index], children_v);
        }
    }

    fn scalar(b: *Builder, v: std.json.Value) Error!kdl.Value {
        return switch (v) {
            .string => |s| .fromStr(s),
            .bool => |x| .fromBool(x),
            .null => .null,
            .integer => |x| .fromInt(x),
            .float => |x| .fromFloat(x),
            // Số vượt i64/f64: std.json giữ nguyên text chuyển về định dạng
            // Big của Document (không '_', giữ dấu/prefix).
            .number_string => |s| .{ .big = .{
                .text = s,
                .kind = if (std.mem.indexOfAny(u8, s, ".eE") != null) .decimal else .int,
            } },
            .array, .object => b.fail("expected a scalar value", .{}),
        };
    }
};

// ─────────────────────────────── Tests ───────────────────────────────

const testing = std.testing;

fn expectKdl(version: kdl.Version, json_text: []const u8, expected: []const u8) !void {
    var doc = try documentFromSlice(testing.allocator, json_text, version, null);
    defer doc.deinit();
    const out = try doc.formatAlloc(testing.allocator, .{ .mode = .canonical });
    defer testing.allocator.free(out);
    try testing.expectEqualStrings(expected, out);
}

fn expectInvalid(json_text: []const u8, expected_message: []const u8) !void {
    var diag: Diagnostics = .{};
    try testing.expectError(
        error.InvalidIr,
        documentFromSlice(testing.allocator, json_text, .v2, &diag),
    );
    try testing.expectEqualStrings(expected_message, diag.message);
}

test "node đơn giản: args, props, children" {
    try expectKdl(.v2,
        \\[{ "name": "server",
        \\   "args": ["web-01"],
        \\   "props": { "port": 8080, "active": true },
        \\   "children": [{ "name": "host", "args": ["a.example", 0.5] }] }]
    ,
        \\server web-01 active=#true port=8080 {
        \\    host a.example 0.5
        \\}
        \\
    );
}

test "document rỗng và node trần" {
    // Emitter canonical luôn kết thúc bằng newline, kể cả document rỗng.
    try expectKdl(.v2, "[]", "\n");
    try expectKdl(.v2,
        \\[{ "name": "prefer-no-csd" }]
    ,
        \\prefer-no-csd
        \\
    );
}

test "\"children\" rỗng vẫn là block" {
    const ir =
        \\[{ "name": "default-column-width", "children": [] }, { "name": "trần" }]
    ;
    // v1 phân biệt hai dạng — niri đọc `default-column-width {}` (window tự
    // chọn width) khác `default-column-width` (dùng mặc định).
    try expectKdl(.v1, ir, "default-column-width {\n}\ntrần\n");
    // v2 thì không: canonical form của spec bỏ block rỗng đi (xem
    // tests/upstream/test_cases/expected_kdl/empty_child.kdl), nên field có mặt
    // hay không cũng ra cùng một thứ.
    try expectKdl(.v2, ir, "default-column-width\ntrần\n");
}

test "node lặp cùng tên giữ nguyên thứ tự" {
    try expectKdl(.v2,
        \\[{ "name": "spawn-at-startup", "args": ["waybar"] },
        \\ { "name": "spawn-at-startup", "args": ["mako", "--config", "x"] }]
    ,
        \\spawn-at-startup waybar
        \\spawn-at-startup mako --config x
        \\
    );
}

test "keyword v2 vs v1: bool và null" {
    const ir =
        \\[{ "name": "n", "args": [true, false, null] }]
    ;
    try expectKdl(.v2, ir, "n #true #false #null\n");
    try expectKdl(.v1, ir, "n true false null\n");
}

test "string cần escape thì emit dạng quoted" {
    try expectKdl(.v2,
        \\[{ "name": "vi du", "args": ["có \"nháy\"", "xuống\ndòng", ""] }]
    ,
        \\"vi du" "có \"nháy\"" "xuống\ndòng" ""
        \\
    );
}

test "số vượt i64 giữ nguyên text (Big)" {
    try expectKdl(.v2,
        \\[{ "name": "n", "args": [170141183460469231731687303715884105728] }]
    ,
        \\n 170141183460469231731687303715884105728
        \\
    );
}

test "children lồng nhiều tầng" {
    try expectKdl(.v2,
        \\[{ "name": "a", "children": [
        \\   { "name": "b", "children": [{ "name": "c", "args": [1] }] }] }]
    ,
        \\a {
        \\    b {
        \\        c 1
        \\    }
        \\}
        \\
    );
}

test "lỗi IR: báo đúng JSON path" {
    try expectInvalid("{}", "$: expected an array of nodes");
    try expectInvalid("[1]", "$[0]: expected a node object");
    try expectInvalid(
        \\[{ "args": [1] }]
    , "$[0]: missing \"name\"");
    try expectInvalid(
        \\[{ "name": "n", "arg": [1] }]
    , "$[0]: unknown node key \"arg\"");
    try expectInvalid(
        \\[{ "name": "n", "args": [[1]] }]
    , "$[0].args[0]: expected a scalar value");
    try expectInvalid(
        \\[{ "name": "n", "props": { "k": {} } }]
    , "$[0].props.k: expected a scalar value");
    try expectInvalid(
        \\[{ "name": "n", "children": [{ "name": "m", "props": 5 }] }]
    , "$[0].children[0]: \"props\" must be an object");
    try expectInvalid("[{", "invalid JSON: UnexpectedEndOfInput");
}
