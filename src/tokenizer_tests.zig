const std = @import("std");
const testing = std.testing;
const Version = @import("Document.zig").Version;
const Tokenizer = @import("Tokenizer.zig");
const Tag = Tokenizer.Token.Tag;

fn expectTagsVersion(version: Version, source: [:0]const u8, expected: []const Tag) !void {
    var t: Tokenizer = .init(source, version);
    var i: usize = 0;
    for (expected) |tag| {
        try testing.expectEqual(tag, t.next().tag);
        i += 1;
    }
    const tag = t.next().tag;
    if (tag == .eof) {
        try testing.expectEqual(expected.len, i);
    } else {
        try testing.expectEqual(.eof, tag);
    }
}

fn expectTags(source: [:0]const u8, expected: []const Tag) !void {
    return expectTagsVersion(.v2, source, expected);
}

test "document rỗng" {
    try expectTags("", &.{});
}

test "whitespace: ASCII và multi-byte" {
    try expectTags(" ", &.{.whitespace});
    try expectTags(" \t ", &.{.whitespace});
    try expectTags("\u{00A0}\u{2001}\u{3000}", &.{.whitespace});
    try expectTags(" \u{202F}\t", &.{.whitespace});
}

test "newline: CRLF được gộp thành một token" {
    try expectTags("\n", &.{.newline});
    try expectTags("\r\n", &.{.newline});
    try expectTags("\r", &.{.newline});
    try expectTags("\r\n\n\r", &.{ .newline, .newline, .newline });
    try expectTags("\u{0085}\u{000B}\u{000C}\u{2028}\u{2029}", &.{
        .newline, .newline, .newline, .newline, .newline,
    });
}

test "xen kẽ whitespace và newline" {
    try expectTags("  \n  ", &.{ .whitespace, .newline, .whitespace });
}

test "single-line comment: kết thúc tại newline hoặc EOF" {
    try expectTags("// hello", &.{.single_line_comment});
    try expectTags("//", &.{.single_line_comment});
    try expectTags("// a\n// b", &.{ .single_line_comment, .newline, .single_line_comment });
}

test "block comment: cho phép nesting; comment chưa đóng là invalid" {
    try expectTags("/* a */", &.{.multi_line_comment});
    try expectTags("/**/", &.{.multi_line_comment});
    try expectTags("/* a /* nested comment */ c */", &.{.multi_line_comment});
    try expectTags("/* new\nline */ ", &.{ .multi_line_comment, .whitespace });
    try expectTags("/* unclosed", &.{.invalid});
    try expectTags("/* /* */", &.{.invalid});
}

test "slashdash" {
    try expectTags("/- ", &.{ .slashdash, .whitespace });
    try expectTags("/", &.{.invalid});
}

test "punctuation" {
    try expectTags("(){};=", &.{ .l_paren, .r_paren, .l_brace, .r_brace, .semicolon, .equal });
    try expectTags("[", &.{.invalid});
    try expectTags("]", &.{.invalid});
}

test "escline" {
    try expectTags("\\\n", &.{ .escline, .newline });
    try expectTags("\\ // c\n", &.{ .escline, .whitespace, .single_line_comment, .newline });
    try expectTags("\\", &.{.escline});
}

test "BOM ở offset 0" {
    try expectTags("\u{FEFF}", &.{.bom});
    try expectTags("\u{FEFF} ", &.{ .bom, .whitespace });
    try expectTags(" \u{FEFF}", &.{ .whitespace, .invalid });
}

test "code point bị disallowed literal" {
    try expectTags("\x00", &.{.invalid});
    try expectTags("\x1F", &.{.invalid});
    try expectTags("\x7F", &.{.invalid});
    try expectTags("\u{200E}", &.{.invalid}); // ký tự điều khiển hướng (direction control)
    try expectTags("\u{202A}", &.{.invalid});
    try expectTags("\u{2066}", &.{.invalid});
    try expectTags("\xFF", &.{.invalid}); // byte UTF-8 bị hỏng (broken)
}

test "code point bị disallowed literal bên trong comment" {
    try expectTags("// a\x00b", &.{.invalid});
    try expectTags("/* a\x00b */", &.{.invalid});
}

test "identifier string" {
    try expectTags("foo", &.{.identifier});
    try expectTags("foo-bar_baz", &.{.identifier});
    try expectTags("--this", &.{.identifier});
    try expectTags(".md", &.{.identifier});
    try expectTags("-", &.{.identifier});
    try expectTags("+", &.{.identifier});
    try expectTags("-.", &.{.identifier});
    try expectTags("+.f", &.{.identifier});
    try expectTags("_12", &.{.identifier}); // spec: parse thành identifier
    try expectTags("ноде", &.{.identifier}); // unicode scalar value
    try expectTags("foo123", &.{.identifier});
    try expectTags("+foo", &.{.identifier});
}

test "keyword hợp lệ (dạng #prefix)" {
    try expectTags("#true", &.{.kw_true});
    try expectTags("#false", &.{.kw_false});
    try expectTags("#null", &.{.kw_null});
    try expectTags("#inf", &.{.kw_inf});
    try expectTags("#-inf", &.{.kw_neg_inf});
    try expectTags("#nan", &.{.kw_nan});
    try expectTags("#true #false", &.{ .kw_true, .whitespace, .kw_false });
}

test "keyword phải bắt đầu với '#', bare string như v1 là lỗi" {
    try expectTags("true", &.{.invalid});
    try expectTags("false", &.{.invalid});
    try expectTags("null", &.{.invalid});
    try expectTags("inf", &.{.invalid});
    try expectTags("-inf", &.{.invalid});
    try expectTags("nan", &.{.invalid});
}

test "Decimal" {
    try expectTags("0", &.{.number});
    try expectTags("0_", &.{.number});
    try expectTags("0e3", &.{.number});
    try expectTags("0E-2", &.{.number});
    try expectTags("-0_", &.{.number});
    try expectTags("+0e3", &.{.number});
    try expectTags("123", &.{.number});
    try expectTags("-1", &.{.number});
    try expectTags("+1", &.{.number});
    try expectTags("1_000", &.{.number});
    try expectTags("12___", &.{.number});
    try expectTags("1.5", &.{.number});
    try expectTags("1.5e10", &.{.number});
    try expectTags("1.5E-10", &.{.number});
    try expectTags("1e+3", &.{.number});
    try expectTags("2e5", &.{.number});

    try expectTags("1e", &.{.invalid});
    try expectTags("1e+", &.{.invalid});
    try expectTags("1e-", &.{.invalid});
    try expectTags("1e_5", &.{.invalid});
    try expectTags("1e+_5", &.{.invalid});
    try expectTags("1e ", &.{ .invalid, .whitespace });
    try expectTags("1e+ ", &.{ .invalid, .whitespace });
    try expectTags("1e-;", &.{ .invalid, .semicolon });
    try expectTags("1e_5)", &.{ .invalid, .r_paren });
    try expectTags("1e+_5 ", &.{ .invalid, .whitespace });
    try expectTags("-.5", &.{.invalid});
    try expectTags("+.6", &.{.invalid});
    try expectTags("0a", &.{.invalid});
    try expectTags("1abc", &.{.invalid});
    try expectTags("1p5", &.{.invalid});
    try expectTags("1.0v2", &.{.invalid});
    try expectTags("1.", &.{.invalid});
    try expectTags("1. ", &.{ .invalid, .whitespace });
    try expectTags("1.5.5", &.{.invalid});
    try expectTags("1.e7", &.{.invalid});
    try expectTags("1._7", &.{.invalid});
    try expectTags("1.0.0e7", &.{.invalid});
    try expectTags("1.0E10e10", &.{.invalid});
    try expectTags(".1", &.{.invalid});
}

test "Hex" {
    try expectTags("0xFF", &.{.number});
    try expectTags("0xff_dd", &.{.number});
    try expectTags("-0x0a", &.{.number});
    try expectTags("0x", &.{.invalid});
    try expectTags("0xg", &.{.invalid});
    try expectTags("0XFF", &.{.invalid});
    try expectTags("0x_10", &.{.invalid});
    try expectTags("0xx10", &.{.invalid});
    try expectTags("0x10g10", &.{.invalid});
    try expectTags("0x1.5", &.{.invalid});
}

test "Octal" {
    try expectTags("0o777", &.{.number});
    try expectTags("0o8", &.{.invalid});
    try expectTags("0o45678", &.{.invalid});
}

test "Binary" {
    try expectTags("0b1010_0101", &.{.number});
    try expectTags("0b2", &.{.invalid});
    try expectTags("0bx01", &.{.invalid});
}

test "identifier string dừng đúng boundary" {
    try expectTags("foo bar", &.{ .identifier, .whitespace, .identifier });
    try expectTags("key=1", &.{ .identifier, .equal, .number });
    try expectTags("node;", &.{ .identifier, .semicolon });
    try expectTags("(u8)123", &.{ .l_paren, .identifier, .r_paren, .number });
}

test "hash không hợp lệ" {
    try expectTags("#", &.{.invalid});
    try expectTags("#tru", &.{.invalid});
    try expectTags("##true", &.{.invalid});
    try expectTags("#123", &.{.invalid});
}

test "raw string" {
    try expectTags(
        \\#"foo"#
    , &.{.raw_string});
    try expectTags(
        \\#"\n no escape"#
    , &.{.raw_string});
    // delimiter "## nghĩa là body có thể chứa "#
    try expectTags(
        \\##"hello\n\r\asd"#world"##
    , &.{.raw_string});
    // body kết thúc bằng quote: #"a""# → body là a"
    try expectTags(
        \\#"a""#
    , &.{.raw_string});
    // thiếu hash đóng → cả token invalid (EOF), thừa hash → sinh thêm token
    try expectTags(
        \\#"unclosed string
    , &.{.invalid});
    try expectTags(
        \\#"a"##
    , &.{ .raw_string, .invalid });
}

test "raw string không được chứa newline" {
    var t: Tokenizer = .init(
        \\#"a
        \\b"#
    , .v2);
    try testing.expectEqual(Tag.invalid, t.next().tag);
}

test "multiline raw string" {
    try expectTags("#\"\"\"\nfoo\n\"\"\"#", &.{.raw_multiline_string});
    // body chứa """ (không theo sau đủ hash)
    try expectTags("#\"\"\"\nHere's a \"\"\"\n    \"\"\"\nwithout escapes.\n\"\"\"#", &.{.raw_multiline_string});
    // run 4 dấu quote + hash: quote đầu thuộc về body; 3 quote cuối + hash mới close
    try expectTags("#\"\"\"\nx\"\"\"\"#", &.{.raw_multiline_string});
    try expectTags("#\"\"\"\nunclosed\n\"\"", &.{.invalid});
}

test "quoted string" {
    try expectTags(
        \\"foo"
    , &.{.quoted_string});
    try expectTags(
        \\""
    , &.{.quoted_string});
    try expectTags(
        \\"a\"b"
    , &.{.quoted_string});
    try expectTags(
        \\"Ends with backslash\\"
    , &.{.quoted_string});
    try expectTags(
        \\"tab\tand unicode\u{10FFF}"
    , &.{.quoted_string});
    try expectTags(
        \\"Hello \    World"
    , &.{.quoted_string});
    try expectTags(
        \\"Hello\n\
        \\    World"
    , &.{.quoted_string});
    try expectTags(
        \\"unclosed tag
    , &.{.invalid});
    try expectTags(
        \\"two" "string"
    , &.{ .quoted_string, .whitespace, .quoted_string });
}

test "quoted string: newline chỉ valid trong escaped whitespace" {
    try expectTags("\"Hello \\\n    World\"", &.{.quoted_string});
    // newline trần (bare) -> invalid; token kết thúc trước newline.
    var t: Tokenizer = .init("\"a\nb\"", .v2);
    try testing.expectEqual(Tag.invalid, t.next().tag);
    try testing.expectEqual(Tag.newline, t.next().tag);
}

test "multiline string" {
    try expectTags(
        \\"""
        \\foo
        \\"""
    , &.{.multiline_string});
    try expectTags(
        \\"""
        \\chứa " và "" bên trong
        \\"""
    , &.{.multiline_string});
    try expectTags(
        \\"""
        \\foo
        \\bar
        \\    """
    , &.{.multiline_string});
    // \"(escaped quote) không đóng string
    try expectTags(
        \\"""
        \\a\"\"\"x
        \\"""
    , &.{.multiline_string});
    try expectTags(
        \\"""
        \\un-closed
        \\""
    , &.{.invalid});
    try expectTags(
        \\"""
        \\x
        \\""""
    , &.{ .multiline_string, .invalid });
}

test "KDL document" {
    const source =
        \\/- kdl-version 2
        \\// Server settings
        \\server "web-01" port=8080 /*inline*/ active=#true {
        \\    hosts \
        \\        "a.example"
        \\    timeout (duration)30.5
        \\}
    ;
    try expectTags(source, &.{
        // zig fmt: off
        // version marker
        .slashdash, .whitespace, .identifier, .whitespace, .number, .newline,
        // comment
        .single_line_comment, .newline,
        // server node
        .identifier, .whitespace, .quoted_string, .whitespace,
        .identifier, .equal, .number, .whitespace, .multi_line_comment, .whitespace,
        .identifier, .equal, .kw_true, .whitespace, .l_brace, .newline,
            // child: hosts có escline
            .whitespace, .identifier, .whitespace, .escline, .newline,
            .whitespace, .quoted_string, .newline,
            // child: timeout có type annotation
            .whitespace, .identifier, .whitespace,
            .l_paren, .identifier, .r_paren, .number, .newline,
        .r_brace,
        // zig fmt: on
    });
}

test "token offset" {
    var t: Tokenizer = .init("  \r\n", .v2);
    const ws = t.next();
    try testing.expectEqual(Tag.whitespace, ws.tag);
    try testing.expectEqual(0, ws.start);
    try testing.expectEqual(2, ws.end);
    const nl = t.next();
    try testing.expectEqual(Tag.newline, nl.tag);
    try testing.expectEqual(2, nl.start);
    try testing.expectEqual(4, nl.end);
    try testing.expectEqual(Tag.eof, t.next().tag);
}

test "v1: space và newline theo character set đã frozen" {
    try expectTagsVersion(.v1, "\u{000B}", &.{.invalid});
    try expectTagsVersion(.v1, "\r\n\r\n\u{0085}\u{000C}\u{2028}\u{2029}", &.{
        .newline, .newline, .newline, .newline, .newline, .newline,
    });
    try expectTagsVersion(
        .v1,
        "\u{00A0}\u{1680}\u{2000}\u{202F}\u{205F}\u{3000}",
        &.{.whitespace},
    );
    try expectTagsVersion(
        .v1,
        "// VT is not a newline\u{000B}still comment\n",
        &.{ .single_line_comment, .newline },
    );
}

test "v1: các general token vẫn hoạt động" {
    try expectTagsVersion(.v1, "\u{FEFF}/- (type)node=0; /* a /* b */ c */ \\\n", &.{
        .bom,
        .slashdash,
        .whitespace,
        .l_paren,
        .identifier,
        .r_paren,
        .identifier,
        .equal,
        .number,
        .semicolon,
        .whitespace,
        .multi_line_comment,
        .whitespace,
        .escline,
        .newline,
    });
    try expectTagsVersion(.v1, "-12 +3.5e2 0xff 0o17 0b101", &.{
        .number,     .whitespace, .number,     .whitespace, .number,
        .whitespace, .number,     .whitespace, .number,
    });
}

test "v1: keyword hợp lệ" {
    try expectTagsVersion(.v1, "true false null", &.{
        .kw_true, .whitespace, .kw_false, .whitespace, .kw_null,
    });
}

test "v1: không có keyword inf/-inf/nan" {
    try expectTagsVersion(
        .v1,
        "inf -inf nan",
        &.{ .identifier, .whitespace, .identifier, .whitespace, .identifier },
    );
}

test "v1: '#' là ký tự identifier hợp lệ" {
    try expectTagsVersion(.v1, "name#fragment #true #false #null", &.{
        .identifier,
        .whitespace,
        .identifier,
        .whitespace,
        .identifier,
        .whitespace,
        .identifier,
    });
}

test "v1: sử dụng '<' '>' ',' làm ký tự cho identifier là invalid" {
    try expectTagsVersion(.v1, "< > ,", &.{
        .invalid,
        .whitespace,
        .invalid,
        .whitespace,
        .invalid,
    });
}

test "v1: slash là ký tự identifier hợp lệ" {
    try expectTagsVersion(.v1, "left/right", &.{.identifier});
}

test "v1: quoted string và raw string cho phép newline verbatim" {
    try expectTagsVersion(.v1, "\"first\nsecond\"", &.{.quoted_string});
    try expectTagsVersion(.v1, "r\"first\nsecond\"", &.{.raw_string});
    try expectTagsVersion(.v1, "r#\"a \" and # inside\"#", &.{.raw_string});
    try expectTagsVersion(.v1, "r##\"a \"# delimiter\"##", &.{.raw_string});
    try expectTagsVersion(.v1, "rname", &.{.identifier});
}
