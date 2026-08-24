const std = @import("std");
const Allocator = std.mem.Allocator;

const Document = @This();

gpa: Allocator,
source: ?[:0]u8 = null,
arena: std.heap.ArenaAllocator.State = .{},
/// Đổi field này tức là migrate; emitter sẽ render theo version đích.
version: Version = .v2,
nodes: std.ArrayList(Node) = .empty,
/// Whitespace/comment ở hai biên của document.
comments: Comment = .{},

pub const Version = enum { v1, v2 };

/// Text gốc của comment/whitespace/escline/slashdash. Borrowed từ Document
/// (trỏ vào `source` hoặc `arena`), đọc trực tiếp, không free.
pub const Trivia = []const u8;

pub const Comment = struct {
    leading: Trivia = "",
    trailing: Trivia = "",
};

pub fn init(gpa: Allocator) Document {
    return .{ .gpa = gpa };
}

pub fn deinit(doc: *Document) void {
    for (doc.nodes.items) |*n| n.deinit(doc.gpa);
    doc.nodes.deinit(doc.gpa);
    if (doc.source) |source| doc.gpa.free(source);
    doc.arena.promote(doc.gpa).deinit();
    doc.* = undefined;
}

/// Dupe `text` vào arena để nó sống bằng đời Document. Arena không realloc
/// block cũ nên dupe từ slice trỏ vào chính arena (hoặc source) vẫn an toàn.
fn own(doc: *Document, text: []const u8) Allocator.Error![]const u8 {
    var arena = doc.arena.promote(doc.gpa);
    defer doc.arena = arena.state;
    return arena.allocator().dupe(u8, text);
}

/// Handle arena cho Parser: nó dựng cây trong một lượt nên promote một lần
/// rồi ghi state lại, thay vì promote cho từng chuỗi như `own`.
pub fn arenaAllocator(doc: *Document, holder: *std.heap.ArenaAllocator) Allocator {
    holder.* = doc.arena.promote(doc.gpa);
    return holder.allocator();
}

// ─────────────────────────────── Reading ───────────────────────────────

/// Node toplevel ĐẦU TIÊN có tên `name`. Pointer chỉ valid cho đến lần
/// mutation kế tiếp trên list node đó (ArrayList realloc).
pub fn node(doc: *Document, name: []const u8) ?*Node {
    return findByName(doc.nodes.items, name);
}

fn findByName(items: []Node, name: []const u8) ?*Node {
    for (items) |*n| {
        if (std.mem.eql(u8, n.name.value, name)) return n;
    }
    return null;
}

// ── Mutation: Document là factory và dupe mọi []const u8 truyền vào ──

/// Thêm một node rỗng tên `name` vào cuối `parent` (null = toplevel). Pointer
/// trả về chỉ valid cho đến lần mutation kế tiếp trên list đó.
pub fn appendNode(doc: *Document, parent: ?*Node, name: []const u8) Allocator.Error!*Node {
    const list = if (parent) |p| blk: {
        if (p.children == null) p.children = .{};
        break :blk &p.children.?.nodes;
    } else &doc.nodes;
    const owned = try doc.own(name);
    try list.append(doc.gpa, .{ .name = .{ .value = owned } });
    return &list.items[list.items.len - 1];
}

pub fn removeNode(doc: *Document, parent: ?*Node, index: usize) void {
    const list = if (parent) |p| &p.children.?.nodes else &doc.nodes;
    var removed = list.orderedRemove(index);
    removed.deinit(doc.gpa);
}

pub fn appendArg(doc: *Document, n: *Node, v: Value) Allocator.Error!void {
    const owned = try doc.dupeValue(v);
    try n.entries.append(doc.gpa, .{ .value = owned });
}

/// Key đã tồn tại (lấy cái CUỐI nếu trùng, khớp semantics "last wins"):
/// thay value tại chỗ. Chưa có thì append entry mới.
pub fn setProp(doc: *Document, n: *Node, key: []const u8, v: Value) Allocator.Error!void {
    var i = n.entries.items.len;
    while (i > 0) {
        i -= 1;
        const e = &n.entries.items[i];
        const k = e.key orelse continue;
        if (std.mem.eql(u8, k.value, key)) {
            // Value cũ nằm trong arena, bỏ lại đó cho tới khi Document chết.
            e.value = try doc.dupeValue(v);
            return;
        }
    }
    const owned_key = try doc.own(key);
    const owned = try doc.dupeValue(v);
    try n.entries.append(doc.gpa, .{ .key = .{ .value = owned_key }, .value = owned });
}

/// Xóa MỌI property tên `key` (input đã parse có thể chứa key trùng).
/// Trả về true nếu xóa được ít nhất một entry.
pub fn removeProp(doc: *Document, n: *Node, key: []const u8) bool {
    var removed = false;
    var i = n.entries.items.len;
    while (i > 0) {
        i -= 1;
        const k = n.entries.items[i].key orelse continue;
        if (std.mem.eql(u8, k.value, key)) {
            var e = n.entries.orderedRemove(i);
            e.deinit(doc.gpa);
            removed = true;
        }
    }
    return removed;
}

/// Thay leading trivia (comment đứng trước node). Truyền vào text gốc,
/// ví dụ "// comment\n".
pub fn setComment(doc: *Document, n: *Node, leading: []const u8) Allocator.Error!void {
    n.comments.leading = try doc.own(leading);
}

// ─────────────────────────────── Format ───────────────────────────────

pub const FormatOptions = struct {
    indent: Indent = .{ .spaces = 4 },
    /// .preserve: giữ trivia + style hint.
    /// .canonical: bỏ trivia, render tất cả từ value
    mode: Mode = .preserve,

    pub const Indent = union(enum) { spaces: u8, tab };
    pub const Mode = enum { preserve, canonical };
};

pub const FormatError = std.Io.Writer.Error || error{UnrepresentableValue};

pub fn format(doc: *const Document, w: *std.Io.Writer, options: FormatOptions) FormatError!void {
    return @import("Emitter.zig").emit(doc, w, options);
}

pub fn formatAlloc(doc: *const Document, gpa: Allocator, options: FormatOptions) (Allocator.Error || error{UnrepresentableValue})![]u8 {
    var aw: std.Io.Writer.Allocating = .init(gpa);
    defer aw.deinit();
    doc.format(&aw.writer, options) catch |err| switch (err) {
        error.UnrepresentableValue => return error.UnrepresentableValue,
        error.WriteFailed => return error.OutOfMemory,
    };
    return aw.toOwnedSlice();
}

fn dupeValue(doc: *Document, v: Value) Allocator.Error!Value {
    return switch (v) {
        .string => |s| .{ .string = .{ .value = try doc.own(s.value), .style = s.style } },
        .big => |b| .{ .big = .{ .text = try doc.own(b.text), .kind = b.kind } },
        else => v,
    };
}

// ─────────────────────────── Data tree ──────────────────────────

pub const Node = struct {
    name: String,
    entries: std.ArrayList(Entry) = .empty,
    children: ?Block = null,
    comments: Node.Comment = .{},
    /// Type annotation và trivia quanh nó, xem `Node.Extra`.
    extra: ?*Extra = null,

    /// Field hot inline (gần như node nào cũng có).
    pub const Comment = struct {
        leading: Trivia = "",
        before_children: Trivia = "",
        terminator: Trivia = "",
        trailing: Trivia = "",
    };

    /// Field hiếm nằm ngoài dòng để node thường không phải trả chỗ cho vị trí
    /// không dùng. `type_annotation` ở đây vì không file config nào trong
    /// tests/benchmark dùng tới, mà inline thì mọi node đều mất 40B.
    pub const Extra = struct {
        type_annotation: ?String = null,
        before_ty_name: Trivia = "",
        after_ty_name: Trivia = "",
        after_ty: Trivia = "",
        before_terminator: Trivia = "",
    };

    const empty_extra: Extra = .{};

    /// Chưa cấp phát trả về Extra rỗng static, mục đích là không cần check
    /// null khi đọc.
    pub fn extras(n: *const Node) *const Extra {
        return n.extra orelse &empty_extra;
    }

    pub fn deinit(n: *Node, gpa: Allocator) void {
        if (n.extra) |x| gpa.destroy(x);
        for (n.entries.items) |*e| e.deinit(gpa);
        n.entries.deinit(gpa);
        if (n.children) |*b| b.deinit(gpa);
        n.* = undefined;
    }

    /// Argument thứ `i`, bỏ qua các property xen giữa.
    pub fn arg(n: *const Node, i: usize) ?*const Value {
        var it = n.argIterator();
        var idx: usize = 0;
        while (it.next()) |v| : (idx += 1) {
            if (idx == i) return v;
        }
        return null;
    }

    /// Key trùng: cái CUỐI thắng (theo spec).
    pub fn prop(n: *const Node, key: []const u8) ?*const Value {
        var i = n.entries.items.len;
        while (i > 0) {
            i -= 1;
            const e = &n.entries.items[i];
            const k = e.key orelse continue;
            if (std.mem.eql(u8, k.value, key)) return &e.value;
        }
        return null;
    }

    /// Node con ĐẦU TIÊN có tên `name`.
    pub fn child(n: *Node, name: []const u8) ?*Node {
        const b = if (n.children) |*blk| blk else return null;
        return findByName(b.nodes.items, name);
    }

    pub fn argIterator(n: *const Node) ArgIterator {
        return .{ .entries = n.entries.items };
    }
};

pub const ArgIterator = struct {
    entries: []const Entry,
    index: usize = 0,

    pub fn next(it: *ArgIterator) ?*const Value {
        while (it.index < it.entries.len) {
            const e = &it.entries[it.index];
            it.index += 1;
            if (e.key == null) return &e.value;
        }
        return null;
    }
};

pub const Entry = struct {
    /// null = argument, khác null = property.
    key: ?String = null,
    value: Value,
    comments: Entry.Comment = .{},
    /// Type annotation và trivia hiếm, xem `Entry.Extra`.
    extra: ?*Extra = null,

    /// Chỉ `leading` (khoảng trắng ngăn cách entry) là hot.
    pub const Comment = struct {
        leading: Trivia = "",
    };

    /// Như Node.Extra: field hiếm nằm ngoài dòng.
    pub const Extra = struct {
        type_annotation: ?String = null,
        trailing: Trivia = "",
        after_ty: Trivia = "",
        before_ty_name: Trivia = "",
        after_ty_name: Trivia = "",
        after_key: Trivia = "",
        after_eq: Trivia = "",
    };

    const empty_extra: Extra = .{};

    /// Chưa cấp phát trả về Extra rỗng static.
    pub fn extras(e: *const Entry) *const Extra {
        return e.extra orelse &empty_extra;
    }

    pub fn deinit(e: *Entry, gpa: Allocator) void {
        if (e.extra) |x| gpa.destroy(x);
        e.* = undefined;
    }
};

pub const Block = struct {
    nodes: std.ArrayList(Node) = .empty,
    comments: Document.Comment = .{},

    pub fn deinit(b: *Block, gpa: Allocator) void {
        for (b.nodes.items) |*n| n.deinit(gpa);
        b.nodes.deinit(gpa);
        b.* = undefined;
    }
};

// ───────────── Value: eager, không giữ lexeme ─────────────

pub const Value = union(enum) {
    string: String,
    integer: Integer,
    float: Float,
    big: Big,
    boolean: bool,
    null,

    // Constructor KHÔNG cần allocator (Document dupe khi insert).
    pub fn fromStr(s: []const u8) Value {
        return .{ .string = .{ .value = s } };
    }

    pub fn fromInt(v: i128) Value {
        return .{ .integer = .{ .value = v } };
    }

    pub fn fromFloat(v: f64) Value {
        return .{ .float = .{ .value = v } };
    }

    pub fn fromBool(v: bool) Value {
        return .{ .boolean = v };
    }

    pub fn asInt(v: Value, comptime T: type) error{ NotANumber, Overflow, NotAnInteger }!T {
        switch (v) {
            .integer => |i| return std.math.cast(T, i.value) orelse error.Overflow,
            .float => |f| {
                if (!std.math.isFinite(f.value) or @floor(f.value) != f.value)
                    return error.NotAnInteger;
                // 2^127 > maxInt(i128); -2^127 == minInt(i128) vẫn biểu diễn
                // chính xác được bằng f64, nên chỉ reject giá trị ngoài range.
                if (f.value >= 0x1p127 or f.value < -0x1p127) return error.Overflow;
                const i: i128 = @trunc(f.value);
                return std.math.cast(T, i) orelse error.Overflow;
            },
            .big => |b| switch (b.kind) {
                // text giữ nguyên dấu, prefix(0x/0o/0b) và đã bỏ '_'
                // cho đúng dạng mà parseInt base 0 chấp nhận.
                .int => return std.fmt.parseInt(T, b.text, 0) catch |err| switch (err) {
                    error.Overflow => error.Overflow,
                    error.InvalidCharacter => unreachable,
                },
                .decimal => return error.NotAnInteger,
            },
            else => return error.NotANumber,
        }
    }

    /// Value integer/big cũng được convert (có thể mất độ chính xác).
    pub fn asFloat(v: Value, comptime T: type) error{NotANumber}!T {
        switch (v) {
            .integer => |i| return @floatFromInt(i.value),
            .float => |f| return @floatCast(f.value),
            .big => |b| return @floatCast(bigToF64(b.text)),
            else => return error.NotANumber,
        }
    }

    pub fn asString(v: Value) ?[]const u8 {
        return switch (v) {
            .string => |s| s.value,
            else => null,
        };
    }
};

/// `text` là số hợp lệ đã bỏ '_' (invariant của Big). Dạng thập phân dùng
/// parseFloat; dạng 0x/0o/0b cộng dồn thủ công vì parseFloat không nhận số nguyên hex.
fn bigToF64(text: []const u8) f64 {
    var i: usize = 0;
    var sign: f64 = 1;
    if (text[i] == '+' or text[i] == '-') {
        if (text[i] == '-') sign = -1;
        i += 1;
    }
    if (i + 1 < text.len and text[i] == '0') {
        const base: f64 = switch (text[i + 1]) {
            'x' => 16,
            'o' => 8,
            'b' => 2,
            else => 0,
        };
        if (base != 0) {
            var f: f64 = 0;
            for (text[i + 2 ..]) |c| {
                const d: f64 = switch (c) {
                    '0'...'9' => @floatFromInt(c - '0'),
                    'a'...'f' => @floatFromInt(c - 'a' + 10),
                    'A'...'F' => @floatFromInt(c - 'A' + 10),
                    else => unreachable,
                };
                f = f * base + d;
            }
            return sign * f;
        }
    }
    return std.fmt.parseFloat(f64, text) catch unreachable;
}

pub const String = struct {
    /// Đã decode. Borrowed từ Document giống `Trivia`: trỏ vào `source` khi
    /// text nguyên văn (94-100% chuỗi của config thật), vào `arena` khi phải
    /// decode escape. Đọc trực tiếp, không free.
    value: []const u8,
    style: Style = .auto,

    pub const Style = union(enum) {
        /// Formatter chọn Identifier String nếu hợp lệ, không thì quoted.
        auto,
        /// foo (edit xong mà invalid → tự fallback về quoted).
        identifier,
        /// "foo".
        quoted,
        /// #"foo"# (số dấu hash; tự tăng nếu nội dung xung đột). u32 là đủ:
        /// `Parser.ByteOffset` đã chặn document ở 4 GB nên không thể có
        /// chuỗi '#' dài hơn thế.
        raw: u32,
        /// """...""" (re-indent theo depth hiện tại).
        multiline,
        multiline_raw: u32,
    };
};

pub const Integer = struct {
    /// align(8) thay vì 16 mặc định của i128: align tự nhiên đẩy cả `Value`
    /// lên 32B payload + 16B đệm, mà số nguyên là variant hiếm nhất. Trên
    /// x86-64 load i128 ở align 8 chỉ là hai load 8B, không phạt gì.
    value: i128 align(8),
    radix: Radix = .decimal,

    pub const Radix = enum { decimal, hex, octal, binary };
};

pub const Float = struct {
    /// #inf/#-inf/#nan = inf/nan, formatter render keyword.
    value: f64,
    /// Metadata tối thiểu cho canonical KDL v1 để phân biệt `1e10` (`1E+10`)
    /// với `1.0e10` (`1.0E+10`) dù cùng giá trị f64.
    style: Style = .decimal,

    pub const Style = enum { decimal, exponent_without_decimal };
};

pub const Big = struct {
    /// Chuỗi số gốc (đã bỏ '_', giữ dấu + prefix). Borrowed như `String.value`.
    text: []const u8,
    /// .int: số nguyên (radix bất kỳ) vượt range i128.
    /// .decimal: số thập phân vượt RANGE f64 (overflow thành ±inf hoặc
    /// underflow về 0 dù mantissa khác 0).
    kind: Kind,

    pub const Kind = enum { int, decimal };
};

// ─────────────────────────────── Tests ───────────────────────────────

const testing = std.testing;

test "init rồi deinit document rỗng không leak" {
    var doc: Document = .init(testing.allocator);
    doc.deinit();
}

test "mutation API: dựng cây, đọc lại và deinit không leak" {
    var doc: Document = .init(testing.allocator);
    defer doc.deinit();

    const server = try doc.appendNode(null, "server");
    try doc.appendArg(server, .fromStr("web-01"));
    try doc.setProp(server, "port", .fromInt(8080));
    try doc.setProp(server, "active", .fromBool(true));

    const host = try doc.appendNode(server, "host");
    try doc.appendArg(host, .fromStr("a.example"));
    try doc.appendArg(host, .fromFloat(0.5));

    const found = doc.node("server").?;
    try testing.expectEqualStrings("web-01", found.arg(0).?.asString().?);
    try testing.expectEqual(@as(u16, 8080), try found.prop("port").?.asInt(u16));
    try testing.expect(found.prop("active").?.boolean);
    try testing.expect(doc.node("missing") == null);

    const c = found.child("host").?;
    try testing.expectEqual(@as(f64, 0.5), try c.arg(1).?.asFloat(f64));
    try testing.expect(c.child("nope") == null);
}

test "setProp: key trùng thì thay value cuối, không thêm entry mới" {
    var doc: Document = .init(testing.allocator);
    defer doc.deinit();

    const n = try doc.appendNode(null, "n");
    try doc.setProp(n, "a", .fromInt(1));
    try doc.setProp(n, "a", .fromInt(2));
    try testing.expectEqual(@as(usize, 1), n.entries.items.len);
    try testing.expectEqual(@as(i32, 2), try n.prop("a").?.asInt(i32));
}

test "removeProp xóa hết key trùng và removeNode free đệ quy" {
    var doc: Document = .init(testing.allocator);
    defer doc.deinit();

    const n = try doc.appendNode(null, "n");
    // Chèn key trùng thủ công (mutation API không tạo được key trùng).
    try n.entries.append(doc.gpa, .{
        .key = .{ .value = try doc.own("a") },
        .value = .fromInt(1),
    });
    try n.entries.append(doc.gpa, .{
        .key = .{ .value = try doc.own("a") },
        .value = .fromInt(2),
    });
    try doc.appendArg(n, .fromStr("giữa"));

    try testing.expect(doc.removeProp(n, "a"));
    try testing.expect(!doc.removeProp(n, "a"));
    try testing.expectEqual(@as(usize, 1), n.entries.items.len);
    try testing.expectEqualStrings("giữa", n.arg(0).?.asString().?);

    _ = try doc.appendNode(n, "con");
    doc.removeNode(null, 0);
    try testing.expectEqual(@as(usize, 0), doc.nodes.items.len);
}

test "argument bỏ qua property xen giữa và argIterator giữ đúng thứ tự" {
    var doc: Document = .init(testing.allocator);
    defer doc.deinit();

    const n = try doc.appendNode(null, "n");
    try doc.appendArg(n, .fromInt(1));
    try doc.setProp(n, "k", .fromStr("v"));
    try doc.appendArg(n, .fromInt(3));

    try testing.expectEqual(@as(i8, 1), try n.arg(0).?.asInt(i8));
    try testing.expectEqual(@as(i8, 3), try n.arg(1).?.asInt(i8));
    try testing.expect(n.arg(2) == null);

    var it = n.argIterator();
    try testing.expectEqual(@as(i128, 1), it.next().?.integer.value);
    try testing.expectEqual(@as(i128, 3), it.next().?.integer.value);
    try testing.expect(it.next() == null);
}

test "setComment thay leading trivia" {
    var doc: Document = .init(testing.allocator);
    defer doc.deinit();

    const n = try doc.appendNode(null, "n");
    try doc.setComment(n, "// chú thích\n");
    try doc.setComment(n, "// mới\n");
    try testing.expectEqualStrings("// mới\n", n.comments.leading);
    // Set lại bằng slice borrowed từ chính doc (arena) vẫn phải an toàn.
    try doc.setComment(n, n.comments.leading);
    try testing.expectEqualStrings("// mới\n", n.comments.leading);
    try testing.expect(n.extra == null); // hot field không cấp phát Extra
    try testing.expectEqualStrings("", n.comments.trailing);
}

test "asInt: convert float nguyên, báo lỗi với số lẻ, inf, NaN và overflow" {
    const v_ok: Value = .fromFloat(42);
    try testing.expectEqual(@as(u8, 42), try v_ok.asInt(u8));

    const v_frac: Value = .fromFloat(1.5);
    try testing.expectError(error.NotAnInteger, v_frac.asInt(i32));

    const v_inf: Value = .fromFloat(std.math.inf(f64));
    try testing.expectError(error.NotAnInteger, v_inf.asInt(i32));

    const v_over: Value = .fromFloat(300);
    try testing.expectError(error.Overflow, v_over.asInt(u8));

    const v_int_over: Value = .fromInt(300);
    try testing.expectError(error.Overflow, v_int_over.asInt(u8));

    const v_str: Value = .fromStr("x");
    try testing.expectError(error.NotANumber, v_str.asInt(u8));

    const v_huge: Value = .fromFloat(0x1p127);
    try testing.expectError(error.Overflow, v_huge.asInt(i128));
}

test "asInt và asFloat với big number" {
    // 2^127 vượt i128 nhưng vừa u128.
    const big_int: Value = .{ .big = .{ .text = "170141183460469231731687303715884105728", .kind = .int } };
    try testing.expectEqual(@as(u128, 170141183460469231731687303715884105728), try big_int.asInt(u128));
    try testing.expectError(error.Overflow, big_int.asInt(i128));

    const big_hex: Value = .{ .big = .{ .text = "0x100000000000000000000000000000000", .kind = .int } };
    try testing.expectError(error.Overflow, big_hex.asInt(i128));
    try testing.expectEqual(@as(f64, 0x1p128), try big_hex.asFloat(f64));

    const big_dec: Value = .{ .big = .{ .text = "1e400", .kind = .decimal } };
    try testing.expectError(error.NotAnInteger, big_dec.asInt(i32));
    try testing.expect(std.math.isInf(try big_dec.asFloat(f64)));

    const neg_hex: Value = .{ .big = .{ .text = "-0xFF", .kind = .int } };
    try testing.expectEqual(@as(f64, -255), try neg_hex.asFloat(f64));
}
