const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;

pub const Kind = enum { quoted, multiline, raw, raw_multiline };

pub const Error = union(enum) {
    /// `\` theo sau bởi ký tự không nằm trong bảng escape.
    invalid_escape_character: usize,
    /// `\u` không có `{` theo sau.
    expected_lbrace: usize,
    /// Trong `\u{...}` có ký tự không phải hex digit và không phải `}`.
    expected_hex_digit_or_rbrace: usize,
    expected_rbrace: usize,
    /// `\u{}` rỗng.
    empty_unicode_escape_sequence: usize,
    /// Giá trị hex không phải Unicode Scalar Value (surrogate hoặc > 10FFFF),
    /// hoặc quá 6 hex digit.
    invalid_unicode_codepoint: usize,
    /// Multi-line string không bắt đầu bằng newline ngay sau `"""` mở.
    multiline_missing_leading_newline: usize,
    /// Dòng cuối (trước `"""` đóng) chứa ký tự không phải whitespace.
    multiline_trailing_content: usize,
    /// Một dòng bên trong không bắt đầu đúng bằng prefix của dòng cuối.
    multiline_bad_indent: usize,

    pub fn offset(self: Error) usize {
        return switch (self) {
            inline else => |n| n,
        };
    }

    pub fn message(self: Error) []const u8 {
        return switch (self) {
            .invalid_escape_character => "invalid escape character after '\\'",
            .expected_lbrace => "expected '{' after \\u",
            .expected_rbrace => "expected '}' in \\u{...}",
            .expected_hex_digit_or_rbrace => "expected hex digit or '}' in \\u{...}",
            .empty_unicode_escape_sequence => "empty \\u{} escape sequence",
            .invalid_unicode_codepoint => "\\u{...} does not encode a Unicode scalar value",
            .multiline_missing_leading_newline => "multi-line string must start with a newline right after the opening quotes",
            .multiline_trailing_content => "multi-line string's final line before the closing quotes must contain only whitespace",
            .multiline_bad_indent => "line does not start with the same whitespace prefix as the closing line",
        };
    }
};

pub const Result = union(enum) { success, failure: Error };

pub const DecodeError = error{InvalidLiteral};

// ───────────────────────── Whitespace/newline table ─────────────────────────
// Nguồn chân lý duy nhất cho bảng Whitespace/Newline của spec.md; Tokenizer
// cũng dùng chung để không duplicate policy về code point.

pub const CharClass = enum { space, newline, other };

pub fn classify(cp: u21) CharClass {
    return switch (cp) {
        0x09, // Tab
        0x20, // Space
        0xA0, // No-Break Space
        0x1680, // Ogham Space Mark
        0x2000...0x200A, // En Quad .. Hair Space
        0x202F, // Narrow No-Break Space
        0x205F, // Medium Mathematical Space
        0x3000, // Ideographic Space
        => .space,
        0x0A,
        0x0D,
        0x0B,
        0x0C, // LF CR VT FF
        0x85, // NEL
        0x2028, // LS
        0x2029, // PS
        => .newline,
        else => .other,
    };
}

const ClassifiedCp = struct { class: CharClass, len: usize };

pub const Cp = struct { len: usize, cp: u21, broken: bool = false };

/// Decode code point tại `bytes[i]`; byte invalid fallback an toàn về
/// (U+FFFD, 1 byte) thay vì panic (mark as broken để caller tự check nếu cần)
pub fn cpAt(bytes: []const u8, i: usize) Cp {
    const b = bytes[i];
    if (b < 0x80) return .{ .cp = b, .len = 1 };
    const len = std.unicode.utf8ByteSequenceLength(b) catch return .{ .cp = 0xFFFD, .len = 1, .broken = true };
    if (i + len > bytes.len) return .{ .cp = 0xFFFD, .len = 1, .broken = true };
    const cp = std.unicode.utf8Decode(bytes[i..][0..len]) catch return .{ .cp = 0xFFFD, .len = 1, .broken = true };
    return .{ .cp = cp, .len = len };
}

/// Phân loại code point bắt đầu tại `bytes[i]`. `bytes` chắc chắn là UTF-8
/// hợp lệ (token nguồn khác `.invalid`) nên không cần phòng thủ lỗi decode.
fn classifyAt(bytes: []const u8, i: usize) ClassifiedCp {
    const c = cpAt(bytes, i);
    return .{ .class = classify(c.cp), .len = c.len };
}

/// `bytes[i]` có phải chuỗi newline không? Trả về độ dài byte (CRLF tính là
/// MỘT newline dài 2), hoặc 0 nếu không phải.
fn newlineLenAt(bytes: []const u8, i: usize) usize {
    const c = classifyAt(bytes, i);
    if (c.class != .newline) return 0;
    if (bytes[i] == '\r' and i + 1 < bytes.len and bytes[i + 1] == '\n') return 2;
    return c.len;
}

fn isBlankLine(text: []const u8) bool {
    var i: usize = 0;
    while (i < text.len) {
        const c = classifyAt(text, i);
        if (c.class != .space) return false;
        i += c.len;
    }
    return true;
}

// ───────────────────────────── Raw String ─────────────────────────────

fn countLeadingHashes(token: []const u8) usize {
    var n: usize = 0;
    while (token[n] == '#') n += 1;
    return n;
}

/// Raw string single-line: không có escape; decode chỉ là bỏ delimiter.
/// Không allocate và không thể fail (Tokenizer đã đảm bảo grammar).
pub fn decodeRaw(token: []const u8) []const u8 {
    const hashes = countLeadingHashes(token);
    return token[hashes + 1 .. token.len - hashes - 1];
}

/// Raw string KDL v1: `r"..."` / `r#"..."#`.
pub fn decodeRawV1(token: []const u8) []const u8 {
    std.debug.assert(token.len >= 3 and token[0] == 'r');
    var hashes: usize = 0;
    while (token[1 + hashes] == '#') hashes += 1;
    return token[hashes + 2 .. token.len - hashes - 1];
}

// ──────────────────────── Escape dùng chung (Quoted + Multi-line pass 3) ────────────────────────

/// `buf[at..]` có phải run whitespace/newline literal ngay sau `\` không?
/// Trả về index sau khi consume hết run (>= 1 code point), không phải thì null.
fn wsEscapeRunEnd(buf: []const u8, at: usize) ?usize {
    const first = classifyAt(buf, at);
    if (first.class == .other) return null;
    var i = at + first.len;
    while (i < buf.len) {
        const c = classifyAt(buf, i);
        if (c.class == .other) break;
        i += c.len;
    }
    return i;
}

const EscapeResult = union(enum) { next: usize, failure: Error };

/// Resolve escape bắt đầu tại `buf[bs_at] == '\\'`. Ghi kết quả (nếu có) vào
/// `writer`, trả về `.next` = index đứng sau escape đã consume.
/// Trước khi gọi phải chắc `bs_at + 1 < buf.len` (token hợp lệ luôn có ký tự
/// sau `\`).
fn resolveEscapeAt(writer: *Writer, buf: []const u8, bs_at: usize) Writer.Error!EscapeResult {
    const at = bs_at + 1;
    if (wsEscapeRunEnd(buf, at)) |end| return .{ .next = end };
    // Bảng escape một ký tự (mục Escapes của spec.md); `\u{...}` và lỗi xử lý riêng.
    const literal: ?u8 = switch (buf[at]) {
        'n' => '\n',
        'r' => '\r',
        't' => '\t',
        '\\' => '\\',
        '"' => '"',
        'b' => 0x08,
        'f' => 0x0C,
        's' => ' ',
        else => null,
    };
    if (literal) |byte| {
        try writer.writeByte(byte);
        return .{ .next = at + 1 };
    }
    if (buf[at] == 'u') return decodeUnicodeEscape(writer, buf, at);
    return .{ .failure = .{ .invalid_escape_character = bs_at } };
}

/// `buf[u_at] == 'u'`. Decode `{(1-6 hex)}`; reject surrogate và giá trị vượt scalar tối đa.
fn decodeUnicodeEscape(writer: *Writer, buf: []const u8, u_at: usize) Writer.Error!EscapeResult {
    var i = u_at + 1;
    if (i >= buf.len or buf[i] != '{') return .{ .failure = .{ .expected_lbrace = i } };
    i += 1;
    const digits_start = i;
    var value: u32 = 0;
    var ndigits: usize = 0;
    while (i < buf.len) : (i += 1) {
        const d = buf[i];
        const dv: u32 = switch (d) {
            '0'...'9' => d - '0',
            'a'...'f' => d - 'a' + 10,
            'A'...'F' => d - 'A' + 10,
            '}' => {
                break;
            },
            else => return .{ .failure = .{ .expected_hex_digit_or_rbrace = i } },
        };
        ndigits += 1;
        if (ndigits > 6) return .{ .failure = .{ .invalid_unicode_codepoint = digits_start } };
        value = value * 16 + dv;
    } else return .{ .failure = .{ .expected_rbrace = i } };
    if (i >= buf.len) return .{ .failure = .{ .expected_hex_digit_or_rbrace = i } };
    if (ndigits == 0) return .{ .failure = .{ .empty_unicode_escape_sequence = i } };
    if (value > 0x10FFFF or (value >= 0xD800 and value <= 0xDFFF))
        return .{ .failure = .{ .invalid_unicode_codepoint = digits_start } };
    var buf4: [4]u8 = undefined;
    const len = std.unicode.utf8Encode(@intCast(value), &buf4) catch unreachable; // surrogate đã bị loại ở trên
    try writer.writeAll(buf4[0..len]);
    return .{ .next = i + 1 };
}

// ───────────────────────────── Quoted String ─────────────────────────────

/// `token` = `"..."` single-line, Tokenizer đã đảm bảo hợp lệ (quote khớp
/// nhau, không có newline trần ngoài ws-escape).
pub fn decodeQuotedWrite(writer: *Writer, token: []const u8) Writer.Error!Result {
    std.debug.assert(token.len >= 2 and token[0] == '"' and token[token.len - 1] == '"');
    var i: usize = 1;
    while (true) {
        const c = token[i];
        if (c == '"') return .success; // chắc chắn là quote đóng vì token hợp lệ
        if (c == '\\') {
            switch (try resolveEscapeAt(writer, token, i)) {
                .next => |n| {
                    i = n;
                    continue;
                },
                .failure => |e| return .{ .failure = e },
            }
        }
        try writer.writeByte(c);
        i += 1;
    }
}

/// Quoted string KDL v1 cho phép newline literal và `\/`, nhưng không có
/// `\s` hay escape nuốt whitespace của v2.
pub fn decodeQuotedV1Write(writer: *Writer, token: []const u8) Writer.Error!Result {
    std.debug.assert(token.len >= 2 and token[0] == '"' and token[token.len - 1] == '"');
    var i: usize = 1;
    while (i < token.len - 1) {
        if (token[i] != '\\') {
            try writer.writeByte(token[i]);
            i += 1;
            continue;
        }
        const at = i + 1;
        const literal: ?u8 = switch (token[at]) {
            'n' => '\n',
            'r' => '\r',
            't' => '\t',
            '\\' => '\\',
            '"' => '"',
            '/' => '/',
            'b' => 0x08,
            'f' => 0x0C,
            else => null,
        };
        if (literal) |byte| {
            try writer.writeByte(byte);
            i = at + 1;
        } else if (token[at] == 'u') {
            switch (try decodeUnicodeEscape(writer, token, at)) {
                .next => |next| i = next,
                .failure => |e| return .{ .failure = e },
            }
        } else return .{ .failure = .{ .invalid_escape_character = i } };
    }
    return .success;
}

pub fn decodeQuotedAlloc(gpa: Allocator, token: []const u8) (Allocator.Error || DecodeError)![]u8 {
    var aw: Writer.Allocating = .init(gpa);
    defer aw.deinit();
    const result = decodeQuotedWrite(&aw.writer, token) catch return error.OutOfMemory;
    return switch (result) {
        .success => aw.toOwnedSlice(),
        .failure => error.InvalidLiteral,
    };
}

// ─────────────────────────── Multi-line String ───────────────────────────

/// Buffer trung gian: mỗi byte output mang theo offset gốc trong `token` ban
/// đầu, để lỗi ở pass sau (dedent, resolve escape) vẫn báo đúng vị trí trong
/// token nguồn sau nhiều lần biến đổi.
const Scratch = struct {
    bytes: std.ArrayList(u8) = .empty,
    pos: std.ArrayList(usize) = .empty,

    fn push(self: *Scratch, gpa: Allocator, byte: u8, p: usize) Allocator.Error!void {
        try self.bytes.append(gpa, byte);
        try self.pos.append(gpa, p);
    }

    fn deinit(self: *Scratch, gpa: Allocator) void {
        self.bytes.deinit(gpa);
        self.pos.deinit(gpa);
    }
};

/// Pass 1: consume mọi ws-escape (`\` + run whitespace/newline literal), giữ
/// nguyên văn các escape khác (kể cả dấu `\`) để dedent nhìn "dòng trống"
/// chính xác (`\t` không tính là whitespace), rồi pass 3 mới resolve.
fn resolveWsEscapes(gpa: Allocator, body: []const u8, base: usize) Allocator.Error!Scratch {
    var out: Scratch = .{};
    errdefer out.deinit(gpa);
    var i: usize = 0;
    while (i < body.len) {
        const c = body[i];
        if (c == '\\') {
            if (wsEscapeRunEnd(body, i + 1)) |end| {
                i = end;
                continue;
            }
            // Escape thường (`\\`, `\n`, `\u{...}`...): giữ NGUYÊN cặp `\` +
            // code point kế tiếp để ký tự được escape không bị nhầm là mở đầu
            // một escape mới (`a\\ b`: space sau `\\` là literal, không phải
            // ws-escape).
            try out.push(gpa, c, base + i);
            i += 1;
            if (i < body.len) {
                const len = classifyAt(body, i).len;
                for (0..len) |k| try out.push(gpa, body[i + k], base + i + k);
                i += len;
            }
            continue;
        }
        try out.push(gpa, c, base + i);
        i += 1;
    }
    return out;
}

const Line = struct { start: usize, end: usize };

const DedentResult = union(enum) { success: Scratch, failure: Error };

fn dedent(gpa: Allocator, bytes: []const u8, positions: []const usize, base: usize) Allocator.Error!DedentResult {
    std.debug.assert(bytes.len == positions.len);

    var lines: std.ArrayList(Line) = .empty;
    defer lines.deinit(gpa);
    {
        var i: usize = 0;
        var line_start: usize = 0;
        while (i < bytes.len) {
            const nl = newlineLenAt(bytes, i);
            if (nl > 0) {
                try lines.append(gpa, .{ .start = line_start, .end = i });
                i += nl;
                line_start = i;
            } else {
                i += classifyAt(bytes, i).len;
            }
        }
        try lines.append(gpa, .{ .start = line_start, .end = bytes.len });
    }

    if (lines.items.len < 2 or lines.items[0].start != lines.items[0].end) {
        const at = if (bytes.len > 0) positions[0] else base;
        return .{ .failure = .{ .multiline_missing_leading_newline = at } };
    }

    const last = lines.items[lines.items.len - 1];
    const prefix = bytes[last.start..last.end];
    {
        var j = last.start;
        while (j < last.end) {
            const c = classifyAt(bytes, j);
            if (c.class != .space) return .{ .failure = .{ .multiline_trailing_content = positions[j] } };
            j += c.len;
        }
    }

    var out: Scratch = .{};
    errdefer out.deinit(gpa);
    var first = true;
    for (lines.items[1 .. lines.items.len - 1]) |line| {
        const text = bytes[line.start..line.end];
        const text_pos = positions[line.start..line.end];
        if (!first) try out.push(gpa, '\n', if (text_pos.len > 0) text_pos[0] else base);
        first = false;
        if (isBlankLine(text)) continue;
        if (!std.mem.startsWith(u8, text, prefix)) {
            out.deinit(gpa);
            return .{ .failure = .{ .multiline_bad_indent = if (text_pos.len > 0) text_pos[0] else base } };
        }
        var k: usize = prefix.len;
        while (k < text.len) : (k += 1) try out.push(gpa, text[k], text_pos[k]);
    }
    return .{ .success = out };
}

/// `token` = `"""` + newline + body + `"""`, Tokenizer đã đảm bảo hợp lệ
/// (quote khớp nhau).
pub fn decodeMultilineWrite(gpa: Allocator, writer: *Writer, token: []const u8) (Allocator.Error || Writer.Error)!Result {
    std.debug.assert(token.len >= 6 and std.mem.eql(u8, token[0..3], "\"\"\"") and std.mem.eql(u8, token[token.len - 3 ..], "\"\"\""));
    const body = token[3 .. token.len - 3];

    var pass1 = try resolveWsEscapes(gpa, body, 3);
    defer pass1.deinit(gpa);

    var dedent_result = try dedent(gpa, pass1.bytes.items, pass1.pos.items, 3);
    switch (dedent_result) {
        .failure => |e| return .{ .failure = e },
        .success => |*dedented| {
            defer dedented.deinit(gpa);
            return resolveEscapes(writer, dedented.bytes.items, dedented.pos.items);
        },
    }
}

pub fn decodeMultilineAlloc(gpa: Allocator, token: []const u8) (Allocator.Error || DecodeError)![]u8 {
    return allocFromWrite(gpa, decodeMultilineWrite, token);
}

/// Pass 3: resolve các escape còn lại (mọi `\` sống sót qua pass 1 chắc chắn
/// KHÔNG phải ws-escape, invariant do pass 1 đảm bảo).
fn resolveEscapes(writer: *Writer, buf: []const u8, positions: []const usize) Writer.Error!Result {
    var i: usize = 0;
    while (i < buf.len) {
        if (buf[i] == '\\') {
            switch (try resolveEscapeAt(writer, buf, i)) {
                .next => |n| i = n,
                .failure => |e| return .{ .failure = remapError(e, positions) },
            }
        } else {
            try writer.writeByte(buf[i]);
            i += 1;
        }
    }
    return .success;
}

/// `e` chứa offset cục bộ trong `buf` (tham số của `resolveEscapes`/
/// `resolveEscapeAt`); map về offset trong token gốc qua `positions`.
fn remapError(e: Error, positions: []const usize) Error {
    var copy = e;
    const local = e.offset();
    const mapped = if (local < positions.len)
        positions[local]
    else if (positions.len > 0)
        positions[positions.len - 1] + 1
    else
        local;
    switch (copy) {
        inline else => |*n| n.* = mapped,
    }
    return copy;
}

// ─────────────────────────── Raw Multi-line String ───────────────────────────

/// `token` = N `#` + `"""` + newline + body + `"""` + N `#`. Không có escape,
/// chỉ dedent (dùng chung với Multi-line String).
pub fn decodeRawMultilineWrite(gpa: Allocator, writer: *Writer, token: []const u8) (Allocator.Error || Writer.Error)!Result {
    const hashes = countLeadingHashes(token);
    const base = hashes + 3;
    const body = token[base .. token.len - base];

    const positions = try gpa.alloc(usize, body.len);
    defer gpa.free(positions);
    for (positions, 0..) |*p, i| p.* = base + i;

    var dedent_result = try dedent(gpa, body, positions, base);
    switch (dedent_result) {
        .failure => |e| return .{ .failure = e },
        .success => |*dedented| {
            defer dedented.deinit(gpa);
            try writer.writeAll(dedented.bytes.items);
            return .success;
        },
    }
}

pub fn decodeRawMultilineAlloc(gpa: Allocator, token: []const u8) (Allocator.Error || DecodeError)![]u8 {
    return allocFromWrite(gpa, decodeRawMultilineWrite, token);
}

/// Mọi `decode*Write` đều nhận `(gpa, writer, token)` và trả cùng error set
/// gom logic chung "ghi vào buffer allocate, lấy ownership, map lỗi" về một chỗ.
fn allocFromWrite(
    gpa: Allocator,
    comptime writeFn: fn (Allocator, *Writer, []const u8) (Allocator.Error || Writer.Error)!Result,
    token: []const u8,
) (Allocator.Error || DecodeError)![]u8 {
    var aw: Writer.Allocating = .init(gpa);
    defer aw.deinit();
    const result = writeFn(gpa, &aw.writer, token) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.WriteFailed => return error.OutOfMemory,
    };
    return switch (result) {
        .success => aw.toOwnedSlice(),
        .failure => error.InvalidLiteral,
    };
}

// ────────────────────────────── Dispatch chung ──────────────────────────────

pub fn decodeWrite(gpa: Allocator, writer: *Writer, kind: Kind, token: []const u8) (Allocator.Error || Writer.Error)!Result {
    return switch (kind) {
        .quoted => decodeQuotedWrite(writer, token),
        .multiline => decodeMultilineWrite(gpa, writer, token),
        .raw => {
            try writer.writeAll(decodeRaw(token));
            return .success;
        },
        .raw_multiline => decodeRawMultilineWrite(gpa, writer, token),
    };
}

pub fn decodeAlloc(gpa: Allocator, kind: Kind, token: []const u8) (Allocator.Error || DecodeError)![]u8 {
    return switch (kind) {
        .quoted => decodeQuotedAlloc(gpa, token),
        .multiline => decodeMultilineAlloc(gpa, token),
        .raw => gpa.dupe(u8, decodeRaw(token)),
        .raw_multiline => decodeRawMultilineAlloc(gpa, token),
    };
}

// ─────────────────────────── Encoder (emitter) ───────────────────────────
// Chiều ngược của decode: emitter (phase 4) chọn style render; các hàm này
// trả lời "nội dung này viết được dạng X không?" và cung cấp escape canonical
// tối thiểu cho dạng quoted/multiline.

/// Code point bị cấm viết literal theo spec (mục "Disallowed Literal
/// Code-Points"): C0 control (trừ whitespace/newline), DEL, ký tự điều khiển
/// hướng, và BOM/ZWNBSP nằm giữa text. Surrogate không xuất hiện trong UTF-8
/// hợp lệ nhưng vẫn liệt kê cho đủ.
pub fn isDisallowedLiteral(cp: u21) bool {
    return switch (cp) {
        0x00...0x08, 0x0E...0x1F, 0x7F => true,
        0x200E, 0x200F => true, // LTR/RTL mark
        0x202A...0x202E => true, // direction control
        0x2066...0x2069 => true, // direction control
        0xFEFF => true,
        0xD800...0xDFFF => true,
        else => false,
    };
}

/// `text` có viết được dạng Identifier String KDL v2 (không cần quote) không?
pub fn isIdentifierString(text: []const u8) bool {
    if (text.len == 0) return false;
    // Keyword phải viết dạng #true/#inf...; dạng bare là syntax error.
    for ([_][]const u8{ "true", "false", "null", "inf", "-inf", "nan" }) |kw| {
        if (std.mem.eql(u8, text, kw)) return false;
    }
    var i: usize = 0;
    if (text[0] == '+' or text[0] == '-') i = 1;
    if (i < text.len and text[i] == '.') i += 1;
    if (i < text.len and std.ascii.isDigit(text[i])) return false;

    i = 0;
    while (i < text.len) {
        const c = cpAt(text, i);
        if (c.broken) return false;
        switch (c.cp) {
            '(', ')', '{', '}', '[', ']', '/', '\\', '"', '#', ';', '=' => return false,
            else => {},
        }
        if (classify(c.cp) != .other or isDisallowedLiteral(c.cp)) return false;
        i += c.len;
    }
    return true;
}

/// Policy Bare Identifier của KDL v1. Khác v2: `#` là ký tự identifier bình
/// thường, còn `<`, `>` và dấu phẩy bị cấm.
pub fn isBareIdentifierV1(text: []const u8) bool {
    if (text.len == 0) return false;
    for ([_][]const u8{ "true", "false", "null" }) |kw| {
        if (std.mem.eql(u8, text, kw)) return false;
    }
    var first: usize = 0;
    if (text[0] == '+' or text[0] == '-') first = 1;
    if (first < text.len and std.ascii.isDigit(text[first])) return false;
    var i: usize = 0;
    while (i < text.len) {
        const c = cpAt(text, i);
        if (c.broken) return false;
        if (c.cp <= 0x20 or c.cp > 0x10FFFF) return false;
        switch (c.cp) {
            '\\', '(', ')', '{', '}', '<', '>', ';', '[', ']', '=', ',', '"' => return false,
            else => {},
        }
        i += c.len;
    }
    return true;
}

/// `"..."` single-line với escape canonical tối thiểu: chỉ escape ký tự bắt
/// buộc (`"`, `\`, newline, control); còn lại giữ nguyên literal.
pub fn encodeQuoted(w: *Writer, value: []const u8) Writer.Error!void {
    try w.writeByte('"');
    var i: usize = 0;
    while (i < value.len) {
        const c = cpAt(value, i);
        i += c.len;
        switch (c.cp) {
            '"' => try w.writeAll("\\\""),
            '\\' => try w.writeAll("\\\\"),
            '\n' => try w.writeAll("\\n"),
            '\r' => try w.writeAll("\\r"),
            '\t' => try w.writeAll("\\t"),
            0x08 => try w.writeAll("\\b"),
            0x0C => try w.writeAll("\\f"),
            else => if (classify(c.cp) == .newline or isDisallowedLiteral(c.cp))
                try w.print("\\u{{{x}}}", .{c.cp})
            else
                try w.writeAll(value[i - c.len .. i]),
        }
    }
    try w.writeByte('"');
}

pub fn encodeQuotedV1(w: *Writer, value: []const u8) Writer.Error!void {
    return encodeQuotedV1Policy(w, value, .preserve);
}

/// Dạng biểu diễn ổn định dùng cho bộ conformance v1 đã frozen.
pub fn encodeQuotedCanonicalV1(w: *Writer, value: []const u8) Writer.Error!void {
    return encodeQuotedV1Policy(w, value, .canonical);
}

const V1QuotePolicy = enum { preserve, canonical };

fn encodeQuotedV1Policy(w: *Writer, value: []const u8, policy: V1QuotePolicy) Writer.Error!void {
    try w.writeByte('"');
    var i: usize = 0;
    while (i < value.len) {
        const c = cpAt(value, i);
        i += c.len;
        switch (c.cp) {
            '"' => try w.writeAll("\\\""),
            '\\' => try w.writeAll("\\\\"),
            '/' => if (policy == .canonical) try w.writeAll("\\/") else try w.writeByte('/'),
            '\n' => if (policy == .canonical) try w.writeAll("\\n") else try w.writeByte('\n'),
            '\r' => try w.writeAll("\\r"),
            '\t' => try w.writeAll("\\t"),
            0x08 => try w.writeAll("\\b"),
            0x0C => try w.writeAll("\\f"),
            else => if ((policy == .canonical and classify(c.cp) == .newline) or isDisallowedLiteral(c.cp))
                try w.print("\\u{{{x}}}", .{c.cp})
            else
                try w.writeAll(value[i - c.len .. i]),
        }
    }
    try w.writeByte('"');
}

/// Dòng chỉ chứa ký tự loại space sẽ bị dedent coi là dòng trống (mất nội
/// dung) trừ khi có escape phá vỡ "độ trắng"; tab vốn đã được escape nên chỉ
/// cần xử lý khi mọi code point đều là space literal.
fn lineNeedsSpaceEscape(line: []const u8) bool {
    if (line.len == 0) return false;
    var i: usize = 0;
    while (i < line.len) {
        const c = cpAt(line, i);
        if (c.cp == '\t' or classify(c.cp) != .space) return false;
        i += c.len;
    }
    return true;
}

/// Một DÒNG (không chứa newline) trong body multi-line string. Giống quoted,
/// nhưng `"` chỉ escape khi tạo thành run 3 quote liên tiếp (thành `"""`),
/// và dòng toàn space mở đầu bằng `\s` để dedent không coi nó là dòng trống.
pub fn encodeMultilineLine(w: *Writer, line: []const u8) Writer.Error!void {
    var i: usize = 0;
    if (lineNeedsSpaceEscape(line)) {
        // Escape code point ĐẦU TIÊN để phá "độ trắng"; nó có thể là space
        // Unicode nhiều byte (NBSP...), space ASCII dùng \s, còn lại dùng \u{...}.
        const c = cpAt(line, 0);
        if (c.cp == ' ') try w.writeAll("\\s") else try w.print("\\u{{{x}}}", .{c.cp});
        i = c.len;
    }
    var quotes: usize = 0;
    while (i < line.len) {
        const c = cpAt(line, i);
        i += c.len;
        if (c.cp == '"') {
            quotes += 1;
            if (quotes == 3) {
                try w.writeAll("\\\"");
                quotes = 0;
            } else {
                try w.writeByte('"');
            }
            continue;
        }
        quotes = 0;
        switch (c.cp) {
            '\\' => try w.writeAll("\\\\"),
            '\r' => try w.writeAll("\\r"),
            '\t' => try w.writeAll("\\t"),
            0x08 => try w.writeAll("\\b"),
            0x0C => try w.writeAll("\\f"),
            else => if (classify(c.cp) == .newline or isDisallowedLiteral(c.cp))
                try w.print("\\u{{{x}}}", .{c.cp})
            else
                try w.writeAll(line[i - c.len .. i]),
        }
    }
}

/// Nội dung có viết được dạng raw string single-line `#"..."#` không? Trả về
/// số hash tối thiểu (≥ 1): mỗi `"` theo sau bởi k dấu `#` trong nội dung đòi
/// n ≥ k+1 để phần đóng thật (`"` + n hash) không bị cắt sớm.
pub fn rawHashCount(value: []const u8) ?usize {
    var need: usize = 1;
    var i: usize = 0;
    while (i < value.len) {
        const c = cpAt(value, i);
        if (c.broken) return null;
        if (classify(c.cp) == .newline or isDisallowedLiteral(c.cp)) return null;
        i += c.len;
        if (c.cp == '"') {
            var k: usize = 0;
            while (i + k < value.len and value[i + k] == '#') k += 1;
            need = @max(need, k + 1);
        }
    }
    return need;
}

/// Raw string KDL v1 được chứa newline literal và được dùng 0 hash.
pub fn rawHashCountV1(value: []const u8) ?usize {
    var need: usize = 0;
    var i: usize = 0;
    while (i < value.len) {
        const c = cpAt(value, i);
        if (c.broken) return null;
        if (isDisallowedLiteral(c.cp)) return null;
        i += c.len;
        if (c.cp == '"') {
            var hashes: usize = 0;
            while (i + hashes < value.len and value[i + hashes] == '#') hashes += 1;
            need = @max(need, hashes + 1);
        }
    }
    return need;
}

/// Nội dung có viết được dạng raw multi-line `#"""..."""#` không? Không được
/// khi chứa code point bị cấm, newline khác `\n` (reparse sẽ normalize làm vỡ
/// round-trip), hoặc dòng khác rỗng nhưng chỉ toàn space (dedent coi là dòng
/// trống, mà raw không có escape `\s`). Tokenizer chỉ thử đóng sau run ≥ 3
/// quote, nên chỉ những run đó theo sau bởi k hash mới đòi n ≥ k+1.
pub fn rawMultilineHashCount(value: []const u8) ?usize {
    var need: usize = 1;
    var it = std.mem.splitScalar(u8, value, '\n');
    while (it.next()) |line| {
        // Raw không có escape để cứu dòng toàn whitespace (tab literal cũng
        // tính là whitespace khi dedent).
        if (line.len > 0 and isBlankLine(line)) return null;
        var i: usize = 0;
        var quotes: usize = 0;
        while (i < line.len) {
            const c = cpAt(line, i);
            if (c.broken) return null;
            if (classify(c.cp) == .newline or isDisallowedLiteral(c.cp)) return null;
            i += c.len;
            if (c.cp == '"') {
                quotes += 1;
            } else {
                if (quotes >= 3 and c.cp == '#') {
                    var k: usize = 1;
                    while (i + k - 1 < line.len and line[i + k - 1] == '#') k += 1;
                    need = @max(need, k + 1);
                }
                quotes = 0;
            }
        }
    }
    return need;
}

// ─────────────────────────────── Tests ───────────────────────────────

const testing = std.testing;

fn expectQuoted(expected: []const u8, token: []const u8) !void {
    const got = try decodeQuotedAlloc(testing.allocator, token);
    defer testing.allocator.free(got);
    try testing.expectEqualStrings(expected, got);
}

fn expectQuotedErr(token: []const u8) !void {
    try testing.expectError(error.InvalidLiteral, decodeQuotedAlloc(testing.allocator, token));
}

test "quoted string: nội dung thường" {
    try expectQuoted("hello", "\"hello\"");
    try expectQuoted("", "\"\"");
}

test "quoted string: các escape đơn giản" {
    try expectQuoted("\n\r\t\\\"\x08\x0C ", "\"\\n\\r\\t\\\\\\\"\\b\\f\\s\"");
}

test "quoted string: escape Unicode" {
    try expectQuoted("A", "\"\\u{41}\"");
    try expectQuoted("💯", "\"\\u{1f4af}\"");
    try expectQuoted("\x00", "\"\\u{0}\"");
}

test "quoted string: escape Unicode invalid bao gồm surrogate, vượt range, rỗng hoặc thiếu ngoặc" {
    try expectQuotedErr("\"\\u{d800}\"");
    try expectQuotedErr("\"\\u{110000}\"");
    try expectQuotedErr("\"\\u{}\"");
    try expectQuotedErr("\"\\uFFFF\"");
    try expectQuotedErr("\"\\u{FFFFFFF}\"");
}

test "quoted string: escape invalid" {
    try expectQuotedErr("\"\\y\"");
    try expectQuotedErr("\"\\x41\"");
}

test "quoted string: escape whitespace nuốt whitespace literal và giữ phần còn lại" {
    try expectQuoted("Hello World", "\"Hello \\    World\"");
}

test "quoted string: escape whitespace không nuốt escape có tên" {
    try expectQuoted("Hello\nWorld", "\"Hello\\       \\nWorld\"");
    try expectQuoted("Hello\nWorld", "\"Hello\\n\\\n    World\"");
    try expectQuoted("Hello\nWorld", "\"Hello\\nWorld\"");
}

fn expectMultiline(expected: []const u8, token: []const u8) !void {
    const got = try decodeMultilineAlloc(testing.allocator, token);
    defer testing.allocator.free(got);
    try testing.expectEqualStrings(expected, got);
}

fn expectMultilineErr(token: []const u8) !void {
    try testing.expectError(error.InvalidLiteral, decodeMultilineAlloc(testing.allocator, token));
}

test "multiline string: empty" {
    try expectMultiline("", "\"\"\"\n\"\"\"");
}

test "multiline string: indentation" {
    try expectMultiline(
        "    foo\nThis is the base indentation\n        bar",
        "\"\"\"\n        foo\n    This is the base indentation\n            bar\n    \"\"\"",
    );
}

test "multiline string: shorter final-line indentation" {
    try expectMultiline(
        "      foo\n  This is no longer on the left edge\n          bar",
        "\"\"\"\n        foo\n    This is no longer on the left edge\n            bar\n  \"\"\"",
    );
}

test "multiline string: blank lines are preserved regardless of whitespace" {
    try expectMultiline(
        "Indented a bit\n\nA second indented paragraph.",
        "\"\"\"\n    Indented a bit\n\n    A second indented paragraph.\n    \"\"\"",
    );
}

test "multiline string: valid whitespace escape joins lines" {
    try expectMultiline(
        "foo bar\nbaz",
        "\"\"\"\n  foo \\\nbar\n  baz\n  \\   \"\"\"",
    );
}

test "multiline string: whitespace escape removes final newline and creates a content line" {
    try expectMultilineErr("\"\"\"\nfoo\nbar\\\n\"\"\"");
}

test "multiline string: does not start with a newline" {
    try expectMultilineErr("\"\"\"foo\n\"\"\"");
}

test "multiline string: line does not match prefix" {
    try expectMultilineErr("\"\"\"\n\ta\n  b\n\t\"\"\"");
}

test "multiline string: newline normalization" {
    // CRLF becomes LF and escaped newline is preserved
    try expectMultiline("\r\n\nfoo", "\"\"\"\n    \\r\\n\r\n    foo\r\n    \"\"\"");
}

test "multiline string: every line must exactly match the final-line prefix" {
    // spec.md "Syntax errors" section:
    //   multi-line """[\n]
    //   [tab]a[\n]
    //   [space][space]b[\n]
    //   [space][tab][\n]
    //   [tab]"""
    // the prefix (final line) is one tab; line "  b" begins with two spaces and
    // does not match, error on that line even though the preceding "\ta" matches.
    try expectMultilineErr("\"\"\"\n\ta\n  b\n \t\n\t\"\"\"");
}

test "raw string: single line" {
    const t1 = "#\"\\n will be literal\"#";
    try testing.expectEqualStrings("\\n will be literal", decodeRaw(t1));

    const t2 = "##\"hello\\n\\r\\asd\"#world\"##";
    try testing.expectEqualStrings("hello\\n\\r\\asd\"#world", decodeRaw(t2));
}

test "multiline raw string: strips indentation without escapes" {
    const got = try decodeRawMultilineAlloc(testing.allocator, "#\"\"\"\n    Here's a \"\"\"\n        multiline string\n        \"\"\"\n    without escapes.\n    \"\"\"#");
    defer testing.allocator.free(got);
    try testing.expectEqualStrings("Here's a \"\"\"\n    multiline string\n    \"\"\"\nwithout escapes.", got);
}

test "multiline raw string: newline normalization still applies" {
    const got = try decodeRawMultilineAlloc(testing.allocator, "#\"\"\"\r\n    foo\r\n    bar\r\n    \"\"\"#");
    defer testing.allocator.free(got);
    try testing.expectEqualStrings("foo\nbar", got);
}

test "shared decodeAlloc/decodeWrite dispatch matches specialized functions" {
    const got = try decodeAlloc(testing.allocator, .quoted, "\"hi\\nthere\"");
    defer testing.allocator.free(got);
    try testing.expectEqualStrings("hi\nthere", got);
}

test "isIdentifierString: recognizes valid and invalid cases" {
    try testing.expect(isIdentifierString("foo"));
    try testing.expect(isIdentifierString("foo-bar_baz"));
    try testing.expect(isIdentifierString("😁"));
    try testing.expect(isIdentifierString("noðe"));
    try testing.expect(isIdentifierString("-"));
    try testing.expect(isIdentifierString("+."));
    try testing.expect(isIdentifierString("true_id"));
    try testing.expect(isIdentifierString("happy!"));

    try testing.expect(!isIdentifierString(""));
    try testing.expect(!isIdentifierString("foo bar"));
    try testing.expect(!isIdentifierString("true"));
    try testing.expect(!isIdentifierString("-inf"));
    try testing.expect(!isIdentifierString("123"));
    try testing.expect(!isIdentifierString("10.0"));
    try testing.expect(!isIdentifierString("0prop"));
    try testing.expect(!isIdentifierString("-5"));
    try testing.expect(!isIdentifierString("-.5"));
    try testing.expect(!isIdentifierString(".5"));
    try testing.expect(!isIdentifierString("a=b"));
    try testing.expect(!isIdentifierString("a\"b"));
    try testing.expect(!isIdentifierString("a#b"));
    try testing.expect(!isIdentifierString("a\nb"));
    try testing.expect(!isIdentifierString("a\u{00A0}b")); // NBSP is whitespace
    try testing.expect(!isIdentifierString("a\u{FEFF}b")); // disallowed literal
    try testing.expect(!isIdentifierString("a\xffb")); // invalid UTF-8
}

fn expectEncodeQuoted(expected: []const u8, value: []const u8) !void {
    var aw: Writer.Allocating = .init(testing.allocator);
    defer aw.deinit();
    try encodeQuoted(&aw.writer, value);
    try testing.expectEqualStrings(expected, aw.writer.buffered());
}

test "encodeQuoted: uses minimal escapes and decodes correctly" {
    try expectEncodeQuoted("\"hello\"", "hello");
    try expectEncodeQuoted("\"a\\\"b\\\\c\"", "a\"b\\c");
    try expectEncodeQuoted("\"\\n\\r\\t\\b\\f\"", "\n\r\t\x08\x0C");
    try expectEncodeQuoted("\"\\u{1}\\u{7f}\"", "\x01\x7f");
    try expectEncodeQuoted("\"\\u{85}\\u{2028}\"", "\u{85}\u{2028}"); // non-ASCII newline
    try expectEncodeQuoted("\"ő😁\u{00A0}\"", "ő😁\u{00A0}"); // preserve literal

    // Round-trip: encode → decode must return the original value.
    const value = "x\"y\\z\n\t\u{85} ő";
    var aw: Writer.Allocating = .init(testing.allocator);
    defer aw.deinit();
    try encodeQuoted(&aw.writer, value);
    const decoded = try decodeQuotedAlloc(testing.allocator, aw.writer.buffered());
    defer testing.allocator.free(decoded);
    try testing.expectEqualStrings(value, decoded);
}

fn expectEncodeLine(expected: []const u8, line: []const u8) !void {
    var aw: Writer.Allocating = .init(testing.allocator);
    defer aw.deinit();
    try encodeMultilineLine(&aw.writer, line);
    try testing.expectEqualStrings(expected, aw.writer.buffered());
}

test "encodeMultilineLine: quote runs and whitespace-only lines" {
    try expectEncodeLine("say \"hi\"", "say \"hi\""); // preserve 1-2 quotes literally
    try expectEncodeLine("\"\"\\\"", "\"\"\""); // escape the third quote in the run
    try expectEncodeLine("\"\"\\\"\"", "\"\"\"\""); // run of 4: escape the third quote
    try expectEncodeLine("\\s  ", "   "); // all-space line: \s at the start
    try expectEncodeLine("a\\tb", "a\tb");
    try expectEncodeLine("\\t ", "\t "); // tab is already escaped → no \s needed
    // Unicode all-space line: do not split the multibyte first character.
    try expectEncodeLine("\\u{a0}\u{00A0}", "\u{00A0}\u{00A0}");
    try expectEncodeLine("\\u{a0} ", "\u{00A0} ");
}

test "rawHashCount and rawMultilineHashCount calculate correctly" {
    try testing.expectEqual(@as(?usize, 1), rawHashCount("hello"));
    try testing.expectEqual(@as(?usize, 1), rawHashCount("a\"b"));
    try testing.expectEqual(@as(?usize, 2), rawHashCount("a\"#b"));
    try testing.expectEqual(@as(?usize, 3), rawHashCount("\"##"));
    try testing.expectEqual(@as(?usize, null), rawHashCount("a\nb"));
    try testing.expectEqual(@as(?usize, null), rawHashCount("a\rb"));
    try testing.expectEqual(@as(?usize, null), rawHashCount("a\x01b"));
    try testing.expectEqual(@as(?usize, 1), rawHashCount("a\tb"));

    try testing.expectEqual(@as(?usize, 1), rawMultilineHashCount("a\n\nb"));
    try testing.expectEqual(@as(?usize, 1), rawMultilineHashCount("a\"\"b")); // run < 3
    try testing.expectEqual(@as(?usize, 1), rawMultilineHashCount("x\"\"\"y"));
    try testing.expectEqual(@as(?usize, 2), rawMultilineHashCount("x\"\"\"#y"));
    try testing.expectEqual(@as(?usize, 3), rawMultilineHashCount("x\"\"\"\"##y"));
    try testing.expectEqual(@as(?usize, null), rawMultilineHashCount("a\r\nb"));
    try testing.expectEqual(@as(?usize, null), rawMultilineHashCount("a\n  \nb")); // all-space line
    try testing.expectEqual(@as(?usize, null), rawMultilineHashCount("a\n\t\nb"));
    try testing.expectEqual(@as(?usize, null), rawMultilineHashCount("a\x7fb"));
}
