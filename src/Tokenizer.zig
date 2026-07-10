const std = @import("std");
const Document = @import("Document.zig");
const string = @import("string.zig");

const Tokenizer = @This();

buffer: [:0]const u8,
index: usize = 0,
version: Document.Version,

pub fn init(buffer: [:0]const u8, version: Document.Version) Tokenizer {
    return .{ .buffer = buffer, .version = version };
}

pub const Token = struct {
    tag: Tag,
    start: usize,
    end: usize,

    pub const Tag = enum {
        invalid,
        eof,
        bom,
        whitespace,
        newline,
        single_line_comment,
        multi_line_comment,
        slashdash,
        escline,
        l_paren,
        r_paren,
        l_brace,
        r_brace,
        semicolon,
        equal,
        identifier,
        number,
        kw_true,
        kw_false,
        kw_null,
        kw_inf,
        kw_neg_inf,
        kw_nan,
        quoted_string,
        multiline_string,
        raw_string,
        raw_multiline_string,
    };
};

/// Keyword chỉ valid khi viết `#true`/`#-inf`...; dạng bare là syntax error.
pub const keywords = std.StaticStringMap(Token.Tag).initComptime(.{
    .{ "true", .kw_true },
    .{ "false", .kw_false },
    .{ "null", .kw_null },
    .{ "inf", .kw_inf },
    .{ "-inf", .kw_neg_inf },
    .{ "nan", .kw_nan },
});
pub const v1_keywords = std.StaticStringMap(Token.Tag).initComptime(.{
    .{ "true", .kw_true },
    .{ "false", .kw_false },
    .{ "null", .kw_null },
});

const State = union(enum) {
    start,
    whitespace,
    cr,
    slash,
    line_comment,
    block_comment: usize, // độ sâu nesting
    block_star: usize,
    block_slash: usize,
    ident,
    bare_end,
    minus,
    plus,
    dot,
    zero,
    saw_b,
    saw_o,
    saw_x,
    binary,
    octal,
    hex,
    int,
    int_exponent,
    int_period,
    float,
    float_exponent,
    exponent: bool, // đã thấy digit nào chưa
    number_end,
    legacy_r,
    legacy_r_hash: usize,
    hash: usize, // số ký tự '#' đã consume
    hash_ident: usize,
    hash_end: usize,
    quote1,
    quote2,
    quoted,
    quoted_escape,
    quoted_escape_ws,
    multiline,
    multiline_quote: u2, // số dấu '"' liên tiếp đã thấy (non-greedy: đủ 3 thì close)
    multiline_escape,
    raw_quote1: usize, // payload = số hash lúc mở
    raw_quote2: usize,
    raw: usize,
    raw_close: Close,
    raw_multi: usize,
    raw_multi_quote: RawQuote,
    raw_multi_close: Close,
    unicode: Unicode,

    const Close = struct { need: usize, left: usize };
    const RawQuote = struct { need: usize, quotes: u2 };

    /// Điểm decode UTF-8 duy nhất: state nào gặp byte >= 0x80 cũng chuyển
    /// qua `.unicode` kèm context để quay lại; `n` mang payload của context
    /// (comment depth / hash count) khi cần.
    const Unicode = struct { ctx: enum {
        start,
        whitespace,
        ident,
        hash_ident,
        line_comment,
        block_comment,
        quoted,
        quoted_escape,
        quoted_escape_ws,
        multiline,
        multiline_escape,
        raw,
        raw_multi,
    }, n: usize = 0 };
};

pub fn next(self: *Tokenizer) Token {
    var result: Token = .{ .tag = .eof, .start = self.index, .end = undefined };

    state: switch (@as(State, .start)) {
        .start => switch (self.buffer[self.index]) {
            0 => if (self.index == self.buffer.len) {
                // tag .eof đã được set sẵn rồi
            } else {
                self.index += 1;
                result.tag = .invalid; // NUL: thuộc nhóm disallowed literal code point
            },
            ' ', '\t' => {
                self.index += 1;
                result.tag = .whitespace;
                continue :state .whitespace;
            },
            '\n', 0x0C => {
                self.index += 1;
                result.tag = .newline;
            },
            0x0B => {
                self.index += 1;
                result.tag = switch (self.version) {
                    .v1 => .invalid,
                    .v2 => .newline,
                };
            },
            '\r' => {
                self.index += 1;
                result.tag = .newline;
                continue :state .cr;
            },
            '/' => {
                self.index += 1;
                continue :state .slash;
            },
            '\\' => {
                self.index += 1;
                result.tag = .escline;
            },
            '(' => {
                self.index += 1;
                result.tag = .l_paren;
            },
            ')' => {
                self.index += 1;
                result.tag = .r_paren;
            },
            '{' => {
                self.index += 1;
                result.tag = .l_brace;
            },
            '}' => {
                self.index += 1;
                result.tag = .r_brace;
            },
            ';' => {
                self.index += 1;
                result.tag = .semicolon;
            },
            '=' => {
                self.index += 1;
                result.tag = .equal;
            },
            '[', ']' => {
                self.index += 1;
                result.tag = .invalid;
            },
            '"' => {
                self.index += 1;
                result.tag = .quoted_string;
                continue :state .quote1;
            },
            '#' => {
                self.index += 1;
                switch (self.version) {
                    .v1 => continue :state .ident,
                    .v2 => continue :state .{ .hash = 1 },
                }
            },
            0x01...0x08, 0x0E...0x1F, 0x7F => { // ký tự control
                self.index += 1;
                result.tag = .invalid;
            },
            0x80...0xFF => continue :state .{ .unicode = .{ .ctx = .start } },
            '-' => {
                self.index += 1;
                continue :state .minus;
            },
            '+' => {
                self.index += 1;
                continue :state .plus;
            },
            '.' => {
                self.index += 1;
                continue :state .dot;
            },
            '0' => {
                self.index += 1;
                result.tag = .number;
                continue :state .zero;
            },
            '1'...'9' => {
                self.index += 1;
                result.tag = .number;
                continue :state .int;
            },
            'r' => {
                self.index += 1;
                switch (self.version) {
                    .v1 => continue :state .legacy_r,
                    .v2 => continue :state .ident,
                }
            },
            '<', '>', ',' => {
                self.index += 1;
                switch (self.version) {
                    .v1 => result.tag = .invalid,
                    .v2 => continue :state .ident,
                }
            },
            else => {
                self.index += 1;
                continue :state .ident;
            },
        },

        .whitespace => switch (self.buffer[self.index]) {
            ' ', '\t' => {
                self.index += 1;
                continue :state .whitespace;
            },
            0x80...0xFF => continue :state .{ .unicode = .{ .ctx = .whitespace } },
            else => {},
        },

        // CRLF tính là một newline.
        .cr => switch (self.buffer[self.index]) {
            '\n' => self.index += 1,
            else => {},
        },

        .slash => switch (self.buffer[self.index]) {
            '/' => {
                self.index += 1;
                result.tag = .single_line_comment;
                continue :state .line_comment;
            },
            '*' => {
                self.index += 1;
                result.tag = .multi_line_comment;
                continue :state .{ .block_comment = 1 };
            },
            '-' => {
                self.index += 1;
                result.tag = .slashdash;
            },
            else => switch (self.version) {
                .v1 => continue :state .ident,
                .v2 => result.tag = .invalid,
            },
        },

        // Code point bị broken/disallowed làm cả comment invalid,
        // nhưng vẫn scan tới hết dòng để tránh fragment token.
        .line_comment => switch (self.buffer[self.index]) {
            0 => if (self.index == self.buffer.len) {
                // Comment kết thúc ở EOF; giữ nguyên tag.
            } else {
                self.index += 1;
                result.tag = .invalid;
                continue :state .line_comment;
            },
            '\n', '\r', 0x0C => {},
            0x0B => switch (self.version) {
                .v1 => {
                    self.index += 1;
                    continue :state .line_comment;
                },
                .v2 => {},
            },
            0x01...0x08, 0x0E...0x1F, 0x7F => { // ký tự control
                self.index += 1;
                result.tag = .invalid;
                continue :state .line_comment;
            },
            0x80...0xFF => continue :state .{ .unicode = .{ .ctx = .line_comment } },
            else => {
                self.index += 1;
                continue :state .line_comment;
            },
        },

        .block_comment => |depth| switch (self.buffer[self.index]) {
            0 => if (self.index == self.buffer.len) {
                result.tag = .invalid; // EOF trước khi đóng hết nesting levels
            } else {
                self.index += 1;
                result.tag = .invalid;
                continue :state .{ .block_comment = depth };
            },
            '*' => {
                self.index += 1;
                continue :state .{ .block_star = depth };
            },
            '/' => {
                self.index += 1;
                continue :state .{ .block_slash = depth };
            },
            0x01...0x08, 0x0E...0x1F, 0x7F => { // ký tự control
                self.index += 1;
                result.tag = .invalid;
                continue :state .{ .block_comment = depth };
            },
            0x80...0xFF => continue :state .{ .unicode = .{ .ctx = .block_comment, .n = depth } },
            else => {
                self.index += 1;
                continue :state .{ .block_comment = depth };
            },
        },

        .block_star => |depth| switch (self.buffer[self.index]) {
            '/' => {
                self.index += 1;
                if (depth > 1) continue :state .{ .block_comment = depth - 1 };
                // Đã close hết level; giữ nguyên tag.
            },
            else => continue :state .{ .block_comment = depth },
        },

        .block_slash => |depth| switch (self.buffer[self.index]) {
            '*' => {
                self.index += 1;
                continue :state .{ .block_comment = depth + 1 };
            },
            else => continue :state .{ .block_comment = depth },
        },

        .ident => switch (self.buffer[self.index]) {
            // Không phải ký tự identifier: kết thúc run (byte 0 gồm cả EOF lẫn NUL).
            0, ' ', '\t', '\n', '\r', 0x0B, 0x0C => continue :state .bare_end,
            // ký tự control
            0x01...0x08, 0x0E...0x1F, 0x7F => continue :state .bare_end,
            '(', ')', '{', '}', '[', ']', '\\', '"', ';', '=' => continue :state .bare_end,
            '/' => switch (self.version) {
                .v1 => {
                    self.index += 1;
                    continue :state .ident;
                },
                .v2 => continue :state .bare_end,
            },
            '#' => switch (self.version) {
                .v1 => {
                    self.index += 1;
                    continue :state .ident;
                },
                .v2 => continue :state .bare_end,
            },
            '<', '>', ',' => switch (self.version) {
                .v1 => continue :state .bare_end,
                .v2 => {
                    self.index += 1;
                    continue :state .ident;
                },
            },
            0x80...0xFF => continue :state .{ .unicode = .{ .ctx = .ident } },
            else => {
                self.index += 1;
                continue :state .ident;
            },
        },

        .bare_end => {
            if (result.tag != .invalid) {
                const word = self.buffer[result.start..self.index];
                switch (self.version) {
                    .v1 => {
                        if (v1_keywords.get(word)) |kw| {
                            result.tag = kw;
                        } else result.tag = .identifier;
                    },
                    .v2 => {
                        if (keywords.get(word) != null) {
                            // Keyword phải viết dạng #true/#inf...; dạng bare là syntax error.
                            result.tag = .invalid;
                        } else {
                            result.tag = .identifier;
                        }
                    },
                }
            }
        },
        .legacy_r => switch (self.buffer[self.index]) {
            '"' => {
                self.index += 1;
                result.tag = .raw_string;
                continue :state .{ .raw = 0 };
            },
            '#' => {
                self.index += 1;
                continue :state .{ .legacy_r_hash = 1 };
            },
            else => continue :state .ident,
        },
        .legacy_r_hash => |n| switch (self.buffer[self.index]) {
            '#' => {
                self.index += 1;
                continue :state .{ .legacy_r_hash = n + 1 };
            },
            '"' => {
                self.index += 1;
                result.tag = .raw_string;
                continue :state .{ .raw = n };
            },
            else => continue :state .ident,
        },
        .minus => switch (self.buffer[self.index]) {
            '0' => {
                result.tag = .number;
                self.index += 1;
                continue :state .zero;
            },
            '1'...'9' => {
                result.tag = .number;
                self.index += 1;
                continue :state .int;
            },
            '.' => {
                self.index += 1;
                continue :state .dot;
            },
            else => continue :state .ident,
        },

        .plus => switch (self.buffer[self.index]) {
            '0' => {
                result.tag = .number;
                self.index += 1;
                continue :state .zero;
            },
            '1'...'9' => {
                result.tag = .number;
                self.index += 1;
                continue :state .int;
            },
            '.' => {
                self.index += 1;
                continue :state .dot;
            },
            else => continue :state .ident,
        },
        .dot => switch (self.buffer[self.index]) {
            '0'...'9' => {
                self.index += 1;
                result.tag = .invalid;
            },
            else => continue :state .ident,
        },
        .zero => switch (self.buffer[self.index]) {
            'b' => {
                self.index += 1;
                continue :state .saw_b;
            },
            'o' => {
                self.index += 1;
                continue :state .saw_o;
            },
            'x' => {
                self.index += 1;
                continue :state .saw_x;
            },
            '_', '0'...'9' => continue :state .int,
            '.' => continue :state .int_period,
            'e', 'E' => continue :state .int_exponent,
            else => continue :state .number_end,
        },
        .saw_b => switch (self.buffer[self.index]) {
            '0', '1' => {
                self.index += 1;
                continue :state .binary;
            },
            else => {
                result.tag = .invalid;
                continue :state .ident;
            },
        },
        .binary => switch (self.buffer[self.index]) {
            '_', '0', '1' => {
                self.index += 1;
                continue :state .binary;
            },
            else => continue :state .number_end,
        },
        .saw_o => switch (self.buffer[self.index]) {
            '0'...'7' => {
                self.index += 1;
                continue :state .octal;
            },
            else => {
                result.tag = .invalid;
                continue :state .ident;
            },
        },
        .octal => switch (self.buffer[self.index]) {
            '_', '0'...'7' => {
                self.index += 1;
                continue :state .octal;
            },
            else => continue :state .number_end,
        },
        .saw_x => switch (self.buffer[self.index]) {
            '0'...'9', 'A'...'F', 'a'...'f' => {
                self.index += 1;
                continue :state .hex;
            },
            else => {
                result.tag = .invalid;
                continue :state .ident;
            },
        },
        .hex => switch (self.buffer[self.index]) {
            '_', '0'...'9', 'A'...'F', 'a'...'f' => {
                self.index += 1;
                continue :state .hex;
            },
            else => continue :state .number_end,
        },

        .int => switch (self.buffer[self.index]) {
            '.' => continue :state .int_period,
            '_', '0'...'9' => {
                self.index += 1;
                continue :state .int;
            },
            'e', 'E' => {
                continue :state .int_exponent;
            },
            else => continue :state .number_end,
        },

        .int_exponent => {
            self.index += 1;
            switch (self.buffer[self.index]) {
                '-', '+' => {
                    self.index += 1;
                    continue :state .{ .exponent = false };
                },
                else => continue :state .{ .exponent = false },
            }
        },
        .int_period => {
            self.index += 1;
            switch (self.buffer[self.index]) {
                '0'...'9' => {
                    self.index += 1;
                    continue :state .float;
                },
                else => {
                    result.tag = .invalid;
                    continue :state .ident;
                },
            }
        },
        .float => switch (self.buffer[self.index]) {
            '_', '0'...'9' => {
                self.index += 1;
                continue :state .float;
            },
            'e', 'E' => {
                continue :state .float_exponent;
            },
            else => continue :state .number_end,
        },
        .float_exponent => {
            self.index += 1;
            switch (self.buffer[self.index]) {
                '-', '+' => {
                    self.index += 1;
                    continue :state .{ .exponent = false };
                },
                else => continue :state .{ .exponent = false },
            }
        },
        .exponent => |saw_digit| switch (self.buffer[self.index]) {
            '0'...'9' => {
                self.index += 1;
                continue :state .{ .exponent = true };
            },
            '_' => if (saw_digit) {
                self.index += 1;
                continue :state .{ .exponent = true };
            } else {
                result.tag = .invalid;
                continue :state .ident;
            },
            else => if (saw_digit) {
                continue :state .number_end;
            } else {
                result.tag = .invalid;
                continue :state .ident;
            },
        },

        .number_end => switch (self.buffer[self.index]) {
            0, ' ', '\t', '\n', '\r', 0x0B, 0x0C => {},
            0x01...0x08, 0x0E...0x1F, 0x7F => {},
            '(', ')', '{', '}', '[', ']', '\\', '"', ';', '=' => {},
            '/' => switch (self.version) {
                .v1 => {
                    result.tag = .invalid;
                    continue :state .ident;
                },
                .v2 => {},
            },
            '#' => switch (self.version) {
                .v1 => {
                    result.tag = .invalid;
                    continue :state .ident;
                },
                .v2 => {},
            },
            '<', '>', ',' => switch (self.version) {
                .v1 => {},
                .v2 => {
                    result.tag = .invalid;
                    continue :state .ident;
                },
            },
            else => {
                result.tag = .invalid;
                continue :state .ident;
            },
        },

        .hash => |n| switch (self.buffer[self.index]) {
            '#' => {
                self.index += 1;
                continue :state .{ .hash = n + 1 };
            },
            '"' => {
                self.index += 1;
                continue :state .{ .raw_quote1 = n };
            },
            0, ' ', '\t', '\n', '\r', 0x0B, 0x0C => result.tag = .invalid,
            // ký tự control
            0x01...0x08, 0x0E...0x1F, 0x7F => result.tag = .invalid,
            '(', ')', '{', '}', '[', ']', '/', '\\', ';', '=' => result.tag = .invalid,
            0x80...0xFF => continue :state .{ .unicode = .{ .ctx = .hash_ident, .n = n } },
            else => continue :state .{ .hash_ident = n },
        },

        .hash_ident => |n| switch (self.buffer[self.index]) {
            0, ' ', '\t', '\n', '\r', 0x0B, 0x0C => continue :state .{ .hash_end = n },
            // ký tự control
            0x01...0x08, 0x0E...0x1F, 0x7F => continue :state .{ .hash_end = n },
            '(', ')', '{', '}', '[', ']', '/', '\\', '"', '#', ';', '=' => continue :state .{ .hash_end = n },
            0x80...0xFF => continue :state .{ .unicode = .{ .ctx = .hash_ident, .n = n } },
            else => {
                self.index += 1;
                continue :state .{ .hash_ident = n };
            },
        },

        .hash_end => |hashes| {
            result.tag = .invalid;
            if (hashes == 1) {
                if (keywords.get(self.buffer[result.start + 1 .. self.index])) |tag|
                    result.tag = tag;
            }
        },

        .quote1 => switch (self.buffer[self.index]) {
            '"' => {
                switch (self.version) {
                    .v1 => continue :state .quoted,
                    .v2 => {
                        self.index += 1;
                        continue :state .quote2;
                    },
                }
            },
            else => continue :state .quoted,
        },

        .quote2 => switch (self.buffer[self.index]) {
            '"' => {
                self.index += 1;
                result.tag = .multiline_string;
                continue :state .multiline;
            },
            else => {}, // `""` (chuỗi rỗng; giữ nguyên tag .quoted_string)
        },

        .quoted => switch (self.buffer[self.index]) {
            0 => if (self.index == self.buffer.len) {
                result.tag = .invalid; // EOF bất ngờ
            } else {
                self.index += 1;
                result.tag = .invalid;
                continue :state .quoted;
            },
            '"' => self.index += 1, // đã đóng
            '\\' => {
                self.index += 1;
                continue :state .quoted_escape;
            },
            '\n', '\r', 0x0B, 0x0C => switch (self.version) {
                .v1 => {
                    self.index += 1;
                    continue :state .quoted;
                },
                .v2 => result.tag = .invalid,
            },
            0x01...0x08, 0x0E...0x1F, 0x7F => { // ký tự control
                self.index += 1;
                result.tag = .invalid;
                continue :state .quoted;
            },
            0x80...0xFF => continue :state .{ .unicode = .{ .ctx = .quoted } },
            else => {
                self.index += 1;
                continue :state .quoted;
            },
        },

        .quoted_escape => switch (self.buffer[self.index]) {
            0 => if (self.index == self.buffer.len) {
                result.tag = .invalid; // EOF bất ngờ
            } else {
                self.index += 1;
                continue :state .quoted;
            },
            // Escaped whitespace: `\` consume nguyên run whitespace/newline,
            // nên newline trong run này không kết thúc chuỗi single-line.
            ' ', '\t', '\n', '\r', 0x0B, 0x0C => switch (self.version) {
                .v1 => {
                    self.index += 1;
                    continue :state .quoted;
                },
                .v2 => {
                    self.index += 1;
                    continue :state .quoted_escape_ws;
                },
            },
            0x80...0xFF => continue :state .{ .unicode = .{ .ctx = .quoted_escape } },
            else => {
                self.index += 1;
                continue :state .quoted;
            },
        },

        .quoted_escape_ws => switch (self.buffer[self.index]) {
            ' ', '\t', '\n', '\r', 0x0B, 0x0C => {
                self.index += 1;
                continue :state .quoted_escape_ws;
            },
            0x80...0xFF => continue :state .{ .unicode = .{ .ctx = .quoted_escape_ws } },
            else => continue :state .quoted,
        },

        .multiline => switch (self.buffer[self.index]) {
            0 => if (self.index == self.buffer.len) {
                result.tag = .invalid; // EOF trước khi đóng
            } else {
                self.index += 1;
                result.tag = .invalid;
                continue :state .multiline;
            },
            '"' => {
                self.index += 1;
                continue :state .{ .multiline_quote = 1 };
            },
            '\\' => {
                self.index += 1;
                continue :state .multiline_escape;
            },
            0x01...0x08, 0x0E...0x1F, 0x7F => { // ký tự control
                self.index += 1;
                result.tag = .invalid;
                continue :state .multiline;
            },
            0x80...0xFF => continue :state .{ .unicode = .{ .ctx = .multiline } },
            else => {
                self.index += 1;
                continue :state .multiline;
            },
        },

        // Non-greedy: 3 dấu quote không-escape ĐẦU TIÊN sẽ close chuỗi;
        // run 1-2 dấu quote thuộc về body, quote dư ra thì thành token kế tiếp.
        .multiline_quote => |quotes| switch (self.buffer[self.index]) {
            '"' => {
                self.index += 1;
                if (quotes < 2) continue :state .{ .multiline_quote = quotes + 1 };
                // Gặp đủ 3 dấu quote: close; giữ nguyên tag.
            },
            else => continue :state .multiline,
        },

        .multiline_escape => switch (self.buffer[self.index]) {
            0 => if (self.index == self.buffer.len) {
                result.tag = .invalid; // `\` ngay trước EOF
            } else {
                self.index += 1;
                continue :state .multiline;
            },
            0x80...0xFF => continue :state .{ .unicode = .{ .ctx = .multiline_escape } },
            else => {
                self.index += 1;
                continue :state .multiline;
            },
        },

        // Raw string: không có escape. Multi-line nếu mở bằng `"""`, không thì single-line.
        .raw_quote1 => |n| switch (self.buffer[self.index]) {
            '"' => {
                self.index += 1;
                continue :state .{ .raw_quote2 = n };
            },
            else => {
                result.tag = .raw_string;
                continue :state .{ .raw = n };
            },
        },

        .raw_quote2 => |n| switch (self.buffer[self.index]) {
            '"' => {
                self.index += 1;
                result.tag = .raw_multiline_string;
                continue :state .{ .raw_multi = n };
            },
            // `#""...`: dấu quote thứ hai có thể là close quote cho body rỗng.
            else => {
                result.tag = .raw_string;
                continue :state .{ .raw_close = .{ .need = n, .left = n } };
            },
        },

        .raw => |n| switch (self.buffer[self.index]) {
            0 => if (self.index == self.buffer.len) {
                result.tag = .invalid; // EOF trước khi đóng
            } else {
                self.index += 1;
                result.tag = .invalid;
                continue :state .{ .raw = n };
            },
            '"' => {
                self.index += 1;
                continue :state .{ .raw_close = .{ .need = n, .left = n } };
            },
            // Raw string single-line thì không được chứa newline.
            '\n', '\r', 0x0B, 0x0C => switch (self.version) {
                .v1 => {
                    self.index += 1;
                    continue :state .{ .raw = n };
                },
                .v2 => result.tag = .invalid,
            },
            0x01...0x08, 0x0E...0x1F, 0x7F => { // ký tự control
                self.index += 1;
                result.tag = .invalid;
                continue :state .{ .raw = n };
            },
            0x80...0xFF => continue :state .{ .unicode = .{ .ctx = .raw, .n = n } },
            else => {
                self.index += 1;
                continue :state .{ .raw = n };
            },
        },

        // "Cut" semantics: dấu quote ĐẦU TIÊN theo sau bởi đủ hash sẽ kết thúc
        // string. Thiếu hash thì quote và hash vừa consume thuộc về body; scan tiếp.
        .raw_close => |c| if (c.need == 0) {
            // Legacy `r"..."` không có hash sau dấu quote đóng.
        } else switch (self.buffer[self.index]) {
            '#' => {
                self.index += 1;
                if (c.left > 1) continue :state .{ .raw_close = .{ .need = c.need, .left = c.left - 1 } };
                // Đủ hash: close; giữ nguyên tag.
            },
            else => continue :state .{ .raw = c.need },
        },

        .raw_multi => |n| switch (self.buffer[self.index]) {
            0 => if (self.index == self.buffer.len) {
                result.tag = .invalid; // EOF trước khi đóng
            } else {
                self.index += 1;
                result.tag = .invalid;
                continue :state .{ .raw_multi = n };
            },
            '"' => {
                self.index += 1;
                continue :state .{ .raw_multi_quote = .{ .need = n, .quotes = 1 } };
            },
            0x01...0x08, 0x0E...0x1F, 0x7F => { // ký tự control
                self.index += 1;
                result.tag = .invalid;
                continue :state .{ .raw_multi = n };
            },
            0x80...0xFF => continue :state .{ .unicode = .{ .ctx = .raw_multi, .n = n } },
            else => {
                self.index += 1;
                continue :state .{ .raw_multi = n };
            },
        },

        // Run >= 3 dấu quote: quote dư ra TRƯỚC 3 dấu cuối vẫn thuộc về
        // body (giữ quotes=3), sau đó thử consume hash để đóng.
        .raw_multi_quote => |rq| switch (self.buffer[self.index]) {
            '"' => {
                self.index += 1;
                continue :state .{ .raw_multi_quote = .{
                    .need = rq.need,
                    .quotes = if (rq.quotes < 3) rq.quotes + 1 else 3,
                } };
            },
            else => if (rq.quotes >= 3)
                continue :state .{ .raw_multi_close = .{ .need = rq.need, .left = rq.need } }
            else
                continue :state .{ .raw_multi = rq.need },
        },

        .raw_multi_close => |c| switch (self.buffer[self.index]) {
            '#' => {
                self.index += 1;
                if (c.left > 1) continue :state .{ .raw_multi_close = .{ .need = c.need, .left = c.left - 1 } };
                // Đủ hash: close; giữ nguyên tag.
            },
            else => continue :state .{ .raw_multi = c.need },
        },

        .unicode => |u| {
            // Điểm decode duy nhất. UTF-8 invalid (kể cả encoding surrogate/overlong)
            // fallback về 1 byte để các content context không bị loop mãi.
            const decoded = string.cpAt(self.buffer, self.index);
            const cp = decoded.cp;
            const step = decoded.len;

            // Bảng character của spec, dành cho ký tự non-ASCII (ASCII đã
            // handle trực tiếp trong từng branch state rồi). Whitespace / Newline /
            // Disallowed Literal Code Points; code point còn lại đều là ký tự identifier.
            const class: enum { bad, space, newline, disallowed, other } = if (decoded.broken)
                .bad
            else if (string.isDisallowedLiteral(cp))
                .disallowed
            else switch (string.classify(cp)) {
                .space => .space,
                .newline => .newline,
                .other => .other,
            };

            switch (u.ctx) {
                .start => switch (class) {
                    .bad => {
                        self.index += 1;
                        result.tag = .invalid;
                    },
                    .space => {
                        self.index += step;
                        result.tag = .whitespace;
                        continue :state .whitespace;
                    },
                    .newline => {
                        self.index += step;
                        result.tag = .newline;
                    },
                    .disallowed => {
                        self.index += step;
                        // BOM chỉ valid khi là code point đầu tiên của document.
                        result.tag = if (cp == 0xFEFF and result.start == 0) .bom else .invalid;
                    },
                    .other => {
                        self.index += step;
                        continue :state .ident;
                    },
                },
                .whitespace => switch (class) {
                    .space => {
                        self.index += step;
                        continue :state .whitespace;
                    },
                    else => {}, // Hết run; byte broken thì thành token kế tiếp.
                },
                .ident => switch (class) {
                    .other => {
                        self.index += step;
                        continue :state .ident;
                    },
                    else => continue :state .bare_end,
                },
                .hash_ident => switch (class) {
                    .other => {
                        self.index += step;
                        continue :state .{ .hash_ident = u.n };
                    },
                    else => continue :state .{ .hash_end = u.n },
                },
                .line_comment => switch (class) {
                    .newline => {},
                    .bad, .disallowed => {
                        self.index += step;
                        result.tag = .invalid;
                        continue :state .line_comment;
                    },
                    else => {
                        self.index += step;
                        continue :state .line_comment;
                    },
                },
                .block_comment => switch (class) {
                    .bad, .disallowed => {
                        self.index += step;
                        result.tag = .invalid;
                        continue :state .{ .block_comment = u.n };
                    },
                    else => {
                        self.index += step;
                        continue :state .{ .block_comment = u.n };
                    },
                },
                .quoted => switch (class) {
                    .newline => switch (self.version) {
                        .v1 => {
                            self.index += step;
                            continue :state .quoted;
                        },
                        .v2 => result.tag = .invalid,
                    },
                    .bad, .disallowed => {
                        self.index += step;
                        result.tag = .invalid;
                        continue :state .quoted;
                    },
                    else => {
                        self.index += step;
                        continue :state .quoted;
                    },
                },
                .quoted_escape => switch (class) {
                    .bad => {
                        self.index += 1;
                        result.tag = .invalid;
                        continue :state .quoted;
                    },
                    .space, .newline => switch (self.version) {
                        .v1 => {
                            self.index += step;
                            continue :state .quoted;
                        },
                        .v2 => {
                            self.index += step;
                            continue :state .quoted_escape_ws;
                        },
                    },
                    // Consume nguyên code point đã escape; phase 2 mới check valid.
                    else => {
                        self.index += step;
                        continue :state .quoted;
                    },
                },
                .quoted_escape_ws => switch (class) {
                    .space, .newline => {
                        self.index += step;
                        continue :state .quoted_escape_ws;
                    },
                    else => continue :state .quoted,
                },
                .multiline => switch (class) {
                    .bad, .disallowed => {
                        self.index += step;
                        result.tag = .invalid;
                        continue :state .multiline;
                    },
                    else => {
                        self.index += step;
                        continue :state .multiline;
                    },
                },
                .multiline_escape => switch (class) {
                    .bad => {
                        self.index += 1;
                        result.tag = .invalid;
                        continue :state .multiline;
                    },
                    else => {
                        self.index += step;
                        continue :state .multiline;
                    },
                },
                .raw => switch (class) {
                    .newline => switch (self.version) {
                        .v1 => {
                            self.index += step;
                            continue :state .{ .raw = u.n };
                        },
                        .v2 => result.tag = .invalid,
                    },
                    .bad, .disallowed => {
                        self.index += step;
                        result.tag = .invalid;
                        continue :state .{ .raw = u.n };
                    },
                    else => {
                        self.index += step;
                        continue :state .{ .raw = u.n };
                    },
                },
                .raw_multi => switch (class) {
                    .bad, .disallowed => {
                        self.index += step;
                        result.tag = .invalid;
                        continue :state .{ .raw_multi = u.n };
                    },
                    else => {
                        self.index += step;
                        continue :state .{ .raw_multi = u.n };
                    },
                },
            }
        },
    }

    result.end = self.index;
    return result;
}

test {
    _ = @import("tokenizer_tests.zig");
}
