const std = @import("std");
const Allocator = std.mem.Allocator;
const Document = @import("Document.zig");
const Value = Document.Value;
const Radix = Document.Integer.Radix;

/// `text` là span của một token `.number` hợp lệ. Chỉ allocate khi phải
/// fallback sang `.big` (text lúc đó đã bỏ `_` và do caller sở hữu).
pub fn decode(gpa: Allocator, text: []const u8) Allocator.Error!Value {
    var i: usize = 0;
    var neg = false;
    if (text[i] == '+' or text[i] == '-') {
        neg = text[i] == '-';
        i += 1;
    }
    if (i + 1 < text.len and text[i] == '0') {
        const radix: ?Radix = switch (text[i + 1]) {
            'x' => .hex,
            'o' => .octal,
            'b' => .binary,
            else => null,
        };
        if (radix) |r| return decodeRadix(gpa, text, i + 2, neg, r);
    }
    return decodeDecimal(gpa, text, i, neg);
}

inline fn digitValue(c: u8, radix: Radix) u128 {
    return switch (radix) {
        .binary => switch (c) {
            '0', '1' => c - '0',
            else => unreachable,
        },
        .octal => switch (c) {
            '0'...'7' => c - '0',
            else => unreachable,
        },
        .decimal => switch (c) {
            '0'...'9' => c - '0',
            else => unreachable,
        },
        .hex => switch (c) {
            '0'...'9' => c - '0',
            'a'...'f' => c - 'a' + 10,
            'A'...'F' => c - 'A' + 10,
            else => unreachable,
        },
    };
}

fn decodeRadix(gpa: Allocator, text: []const u8, start: usize, neg: bool, radix: Radix) Allocator.Error!Value {
    const base: u128 = switch (radix) {
        .hex => 16,
        .octal => 8,
        .binary => 2,
        .decimal => unreachable,
    };
    var mag: u128 = 0;
    var overflow = false;
    for (text[start..]) |c| {
        if (c == '_') continue;
        const d = digitValue(c, radix);
        if (!overflow) {
            const m = @mulWithOverflow(mag, base);
            const a = @addWithOverflow(m[0], d);
            if (m[1] != 0 or a[1] != 0) overflow = true else mag = a[0];
        }
    }
    return finishInt(gpa, text, mag, overflow, neg, radix);
}

fn decodeDecimal(gpa: Allocator, text: []const u8, start: usize, neg: bool) Allocator.Error!Value {
    std.debug.assert(std.ascii.isDigit(text[start])); // invariant về hình dạng number do Tokenizer đảm bảo
    var i = start;
    var is_float = false;
    var had_decimal_point = false;
    var had_exponent = false;
    while (i < text.len and (std.ascii.isDigit(text[i]) or text[i] == '_')) i += 1;
    if (i < text.len and text[i] == '.') {
        i += 1;
        is_float = true;
        had_decimal_point = true;
        while (i < text.len and (std.ascii.isDigit(text[i]) or text[i] == '_')) i += 1;
    }
    if (i < text.len and (text[i] == 'e' or text[i] == 'E')) {
        i += 1;
        had_exponent = true;
        if (i < text.len and (text[i] == '+' or text[i] == '-')) i += 1;
        is_float = true;
        while (i < text.len and (std.ascii.isDigit(text[i]) or text[i] == '_')) i += 1;
    }
    std.debug.assert(i == text.len);

    if (!is_float) {
        var mag: u128 = 0;
        var overflow = false;
        for (text[start..]) |c| {
            if (c == '_') continue;
            const m = @mulWithOverflow(mag, 10);
            const a = @addWithOverflow(m[0], @as(u128, c - '0'));
            if (m[1] != 0 or a[1] != 0) {
                overflow = true;
                break;
            }
            mag = a[0];
        }
        return finishInt(gpa, text, mag, overflow, neg, .decimal);
    }

    const stripped = try stripUnderscores(gpa, text);
    const f = std.fmt.parseFloat(f64, stripped) catch unreachable; // grammar đã check ở trên
    // Vượt range f64 theo cả hai hướng: overflow thành ±inf, còn underflow
    // về 0 dù mantissa khác 0 (vd `1e-999`). Mất độ chính xác TRONG range
    // (kể cả subnormal) vẫn là Float bình thường.
    if (std.math.isInf(f) or (f == 0 and !mantissaIsZero(stripped))) {
        return .{ .big = .{ .text = stripped, .kind = .decimal } };
    }
    gpa.free(stripped);
    return .{ .float = .{
        .value = f,
        .style = if (had_exponent and !had_decimal_point) .exponent_without_decimal else .decimal,
    } };
}

fn finishInt(gpa: Allocator, text: []const u8, mag: u128, overflow: bool, neg: bool, radix: Radix) Allocator.Error!Value {
    const limit: u128 = if (neg) 1 << 127 else (1 << 127) - 1;
    if (overflow or mag > limit) {
        return .{ .big = .{ .text = try stripUnderscores(gpa, text), .kind = .int } };
    }
    const v: i128 = if (neg)
        if (mag == 1 << 127) std.math.minInt(i128) else -@as(i128, @intCast(mag))
    else
        @intCast(mag);
    return .{ .integer = .{ .value = v, .radix = radix } };
}

/// Mantissa (phần trước exponent) có toàn số 0 không? Để phân biệt underflow
/// thật (`1e-999`) với số 0 được viết tường minh (`0.0e-999`).
fn mantissaIsZero(text: []const u8) bool {
    for (text) |c| switch (c) {
        'e', 'E' => return true,
        '1'...'9' => return false,
        else => {},
    };
    return true;
}

fn stripUnderscores(gpa: Allocator, text: []const u8) Allocator.Error![]u8 {
    const n = text.len - std.mem.count(u8, text, "_");
    const out = try gpa.alloc(u8, n);
    var i: usize = 0;
    for (text) |c| {
        if (c == '_') continue;
        out[i] = c;
        i += 1;
    }
    return out;
}

// ─────────────────────────────── Tests ───────────────────────────────

const testing = std.testing;

fn expectInt(expected: i128, radix: Radix, text: []const u8) !void {
    const r = try decode(testing.allocator, text);
    try testing.expectEqual(expected, r.integer.value);
    try testing.expectEqual(radix, r.integer.radix);
}

fn expectFloat(expected: f64, text: []const u8) !void {
    const r = try decode(testing.allocator, text);
    try testing.expectEqual(expected, r.float.value);
}

fn expectBig(expected_text: []const u8, kind: Document.Big.Kind, text: []const u8) !void {
    const r = try decode(testing.allocator, text);
    defer testing.allocator.free(r.big.text);
    try testing.expectEqualStrings(expected_text, r.big.text);
    try testing.expectEqual(kind, r.big.kind);
}

test "số nguyên thập phân: dấu và underscore" {
    try expectInt(0, .decimal, "0");
    try expectInt(123, .decimal, "123");
    try expectInt(-1, .decimal, "-1");
    try expectInt(1, .decimal, "+1");
    try expectInt(1000, .decimal, "1_000");
    try expectInt(12, .decimal, "1___2");
    try expectInt(12, .decimal, "12____");
    try expectInt(0, .decimal, "-0");
    try expectInt(std.math.maxInt(i128), .decimal, "170141183460469231731687303715884105727");
    try expectInt(std.math.minInt(i128), .decimal, "-170141183460469231731687303715884105728");
}

test "hex/octal/binary" {
    try expectInt(255, .hex, "0xFF");
    try expectInt(0xffdd, .hex, "0xff_dd");
    try expectInt(-10, .hex, "-0x0a");
    try expectInt(511, .octal, "0o777");
    try expectInt(0b1010_0101, .binary, "0b1010_0101");
    try expectInt(1, .binary, "+0b1");
}

test "float: thập phân và exponent" {
    try expectFloat(1.5, "1.5");
    try expectFloat(1.5e10, "1.5e10");
    try expectFloat(1.5e-10, "1.5E-10");
    try expectFloat(1e3, "1e+3");
    try expectFloat(2e5, "2e5");
    try expectFloat(-1.5, "-1.5");
    try expectFloat(1000.5, "1_0_00.5");
    try expectFloat(10, "1_e1"); // `_` sau chữ số là hợp lệ, kể cả đứng sát exponent
    try expectFloat(1.05, "1.0_5");
    // Mất độ chính xác TRONG range vẫn là Float bình thường.
    try expectFloat(0.1, "0.1");
    // Số 0 viết tường minh không tính là underflow.
    try expectFloat(0, "0.0e-999");
    try expectFloat(0, "0.0");
}

test "float: giữ metadata exponent khi không có dấu chấm thập phân" {
    const without_decimal = try decode(testing.allocator, "1e10");
    try testing.expectEqual(Document.Float.Style.exponent_without_decimal, without_decimal.float.style);

    const with_decimal = try decode(testing.allocator, "1.0e10");
    try testing.expectEqual(Document.Float.Style.decimal, with_decimal.float.style);
}

test "big: số nguyên vượt i128 và số thập phân vượt range f64" {
    // maxInt(i128) + 1
    try expectBig("170141183460469231731687303715884105728", .int, "170141183460469231731687303715884105728");
    try expectBig("0x100000000000000000000000000000000", .int, "0x1_00000000_00000000_00000000_00000000");
    try expectBig("-999999999999999999999999999999999999999", .int, "-999_999_999_999_999_999_999_999_999_999_999_999_999");
    try expectBig("1e400", .decimal, "1e400");
    try expectBig("-1.5e999", .decimal, "-1.5e999");
    // Underflow: giá trị khác 0 mà parse ra 0 cũng tính là vượt range.
    try expectBig("1e-999", .decimal, "1e-999");
    try expectBig("1.23E-1000", .decimal, "1.23E-1000");
}
